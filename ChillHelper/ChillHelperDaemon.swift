import Foundation
import OSLog
import Security

/// Main daemon class that sets up the XPC listener and manages SMC fan control.
///
/// Concurrency model: every method that touches SMC state or the fan-mode flags
/// runs on a single serial queue (`controlQueue`). XPC handlers, the 150ms
/// maintain loop (a DispatchSourceTimer on that queue), the sleep/wake handler,
/// and the termination signal handlers all hop onto it. That makes the whole
/// fan-control state machine race-free without any locks, and guarantees the
/// maintain timer actually fires (a run-loop Timer started from an XPC delivery
/// thread would not).
///
/// Never maintain Ftst in Auto. On Mac16,8 a manual request can also have
/// one bounded, cancellable handoff before either fan is put in manual.
class ChillHelperDaemon: NSObject {
    private static let logger = Logger(subsystem: ChillConstants.helperBundleID, category: "Daemon")
    private let smc: SMCBridgeHelper
    private let controlQueue = DispatchQueue(label: "com.chill.helper.control")
    private var listener: NSXPCListener?

    private var currentFan0Mode: Bool = false  // true = manual
    private var currentFan0Target: Float = 4000
    private var currentFan1Mode: Bool = false
    private var currentFan1Target: Float = 4000

    private var selectedTemperatureSources: [String: String] = [:]
    private var temperatureMissCounts: [String: Int] = [:]
    private var availableCPUCoreSensors: [String]?
    private var cpuCoreMissCount = 0
    private var nextCPUDiscovery = Date.distantPast
    private var gpuMonitor: M5ProGPUReader
    private let verifyFanCommands: Bool
    private let usesSystemMode: Bool
    private var awaitingAutoReset = false

    private struct ManualRequest {
        let index: Int
        let target: Float
        let reply: (Bool) -> Void
    }
    private struct Handoff {
        let id = UUID()
        let deadline: ContinuousClock.Instant
        var requests: [ManualRequest]
    }
    private var handoff: Handoff?
    private let handoffTimeout: Duration

    private var maintainTimer: DispatchSourceTimer?
    private var maintainTicks = 0
    private var reclaimLogged: Set<Int> = []
    private var connectedClients: Set<UUID> = []
    private var terminationSources: [DispatchSourceSignal] = []

    /// True while any fan is under manual control. All access is on controlQueue.
    private var needsControl: Bool { currentFan0Mode || currentFan1Mode }
    private var shouldHoldUnlock: Bool { needsControl }

    override convenience init() {
        self.init(smc: SMCBridgeHelper(), model: M5ProGPUReader.machineModel())
    }

    init(smc: SMCBridgeHelper, model: String = "", handoffTimeout: Duration = .seconds(5)) {
        self.smc = smc
        gpuMonitor = M5ProGPUReader(model: model)
        usesSystemMode = model == "Mac16,8"
        verifyFanCommands = usesSystemMode || model == "Mac17,9" || model == "Mac17,8"
        self.handoffTimeout = min(handoffTimeout, .seconds(5))
        super.init()
    }

    func start() {
        Self.logger.info("Starting daemon")
        // Clear any leftover manual/suppression state from a previous run (or a
        // crashed helper, or an interrupted diagnostic) so the fans are under
        // normal macOS control until a client explicitly takes over.
        controlQueue.sync { _ = self.returnToAuto() }
        setupTerminationHandler()
        listener = NSXPCListener(machServiceName: ChillConstants.helperMachServiceName)
        listener?.setConnectionCodeSigningRequirement(Self.clientRequirement())
        listener?.delegate = self
        listener?.resume()
        Self.logger.info("XPC listener started")
        setupSleepWakeNotifications()
    }

    /// Restore automatic fan control when the daemon is told to quit (e.g.
    /// `launchctl bootout` during an upgrade sends SIGTERM). Without this, a
    /// helper killed mid-control would leave Ftst=1 / a fan pinned and the fans
    /// stuck. Runs on controlQueue so it serializes against the maintain loop and
    /// is safe to call into SMC/IOKit.
    private func setupTerminationHandler() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: controlQueue)
            source.setEventHandler { [weak self] in
                Self.logger.info("Caught termination signal; restoring automatic fan control")
                if let self {
                    _ = self.usesSystemMode ? self.returnToAuto() : self.smc.setAutoMode()
                }
                exit(0)
            }
            source.resume()
            terminationSources.append(source)
        }
    }

    // MARK: - Connection bookkeeping

    func clientConnected(_ clientID: UUID) {
        controlQueue.async {
            self.connectedClients.insert(clientID)
            Self.logger.info("Client connected (active=\(self.connectedClients.count))")
            // Do NOT unlock or start the maintain loop here. We only suppress
            // macOS's thermal control once a manual fan command actually arrives;
            // until then the system manages the fans normally (see setFanMode).
        }
    }

    func clientDisconnected(_ clientID: UUID) {
        controlQueue.async {
            guard self.connectedClients.remove(clientID) != nil else { return }
            Self.logger.info("Client disconnected (active=\(self.connectedClients.count))")
            if self.handoff != nil {
                _ = self.stopHandoff()
                self.awaitingAutoReset = true
                return
            }
            guard self.connectedClients.isEmpty else { return }
            if self.needsControl {
                Self.logger.info("No clients remain; returning fans to auto")
            }
            if self.usesSystemMode {
                _ = self.returnToAuto()
            } else {
                self.currentFan0Mode = false
                self.currentFan1Mode = false
                _ = self.smc.setAutoMode()
                self.stopMaintainLoop()
            }
        }
    }

    // MARK: - Sleep/Wake Handling

    private func setupSleepWakeNotifications() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterAddObserver(
            center,
            Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, _, _ in
                guard let observer else { return }
                let daemon = Unmanaged<ChillHelperDaemon>.fromOpaque(observer).takeUnretainedValue()
                daemon.systemPowerStateChanged()
            },
            "com.apple.powermanagement.systempowerstate" as CFString,
            nil,
            .deliverImmediately
        )
    }

    private func systemPowerStateChanged() {
        controlQueue.async {
            if self.handoff != nil {
                _ = self.stopHandoff()
                self.awaitingAutoReset = true
                return
            }
            guard self.shouldHoldUnlock else { return }
            Self.logger.info("Power state changed; re-establishing control")
            self.stopMaintainLoop()
            self.controlQueue.asyncAfter(deadline: .now() + 2.0) {
                guard self.shouldHoldUnlock else { return }
                guard self.smc.unlock() else { return }
                self.reapplyCurrentManualState()
                self.startMaintainLoop()
            }
        }
    }

    // MARK: - Maintain Loop (always on controlQueue)

    private func startMaintainLoop() {
        guard maintainTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: controlQueue)
        timer.schedule(deadline: .now() + 0.15, repeating: 0.15, leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in self?.maintain() }
        timer.resume()
        maintainTimer = timer
    }

    private func stopMaintainLoop() {
        maintainTimer?.cancel()
        maintainTimer = nil
    }

    private func maintain() {
        guard shouldHoldUnlock else {
            stopMaintainLoop()
            return
        }
        if case .recovered = smc.maintainUnlock() {
            // A failed Ftst window may let thermalmonitord reclaim fan state.
            // Reapply once when the unlock recovers, not on every 150ms tick.
            reapplyCurrentManualState()
        }

        // thermalmonitord can also drop a fan back to auto while Ftst still
        // reads 1 (seen after power-state changes on macOS 27). Verify the
        // mode readback about once a second and reapply if it drifted.
        maintainTicks += 1
        if maintainTicks % 7 == 0 {
            verifyManualState()
        }
    }

    private func verifyManualState() {
        let fans = [(0, currentFan0Mode, currentFan0Target), (1, currentFan1Mode, currentFan1Target)]
        for (index, wantManual, target) in fans where wantManual {
            guard smc.isManual(fanIndex: index) == false else {
                reclaimLogged.remove(index)
                continue
            }
            if reclaimLogged.insert(index).inserted {
                Self.logger.info("Fan \(index) was reclaimed by macOS; reapplying manual mode")
            }
            _ = smc.reapplyManual(fanIndex: index, targetRPM: target)
        }
    }

    private func reapplyCurrentManualState() {
        if currentFan0Mode {
            _ = smc.reapplyManual(fanIndex: 0, targetRPM: currentFan0Target)
        }
        if currentFan1Mode {
            _ = smc.reapplyManual(fanIndex: 1, targetRPM: currentFan1Target)
        }
    }

    // MARK: - Fan Control Methods (XPC entry points, serialized on controlQueue)

    /// A fresh, complete system-owned reading needs no reset. On Mac16,8
    /// attempting to write 0 over system mode 3 returns SMC 130 and used to
    /// latch every subsequent profile request out at daemon startup.
    private func returnToAuto() -> Bool {
        if handoff != nil {
            let released = stopHandoff()
            awaitingAutoReset = !released
            return released
        }
        let alreadyAutomatic = verifyFanCommands && !needsControl
            && (usesSystemMode || !awaitingAutoReset) && confirmedAutoState
        currentFan0Mode = false
        currentFan1Mode = false
        stopMaintainLoop()
        let ok = alreadyAutomatic || (smc.setAutoMode() && confirmedAutoState)
        awaitingAutoReset = !ok
        return ok
    }

    private var confirmedAutoState: Bool {
        guard verifyFanCommands else { return true }
        return automaticModes != nil && smc.readUInt8(key: SMCKey.ftst) == 0
    }

    /// Mode 3 is a read-only observation on this M4 Pro. Unknown modes,
    /// missing registers and manual overrides never qualify as Auto.
    private var automaticModes: (UInt8, UInt8)? {
        guard smc.readUInt8(key: SMCKey.fanCount) == 2,
              let a = smc.readUInt8(key: SMCKey.fanMode0), a == 0 || (usesSystemMode && a == 3),
              let b = smc.readUInt8(key: SMCKey.fanMode1), b == 0 || (usesSystemMode && b == 3)
        else { return nil }
        return (a, b)
    }

    /// Only the existing unlock has been attempted at this point. Release it
    /// immediately and verify both modes. Fall back to full recovery if needed.
    private func stopHandoff() -> Bool {
        guard let pending = handoff else { return false }
        handoff = nil
        let released = smc.releaseControl() && confirmedAutoState
        let ok = released || (smc.setAutoMode() && confirmedAutoState)
        for request in pending.requests { request.reply(false) }
        return ok
    }

    /// Wait for macOS to yield both modes before writing either fan. No
    /// repeated unlocks, no mode writes while protected, no blocking XPC,
    /// sensor reads or Auto. Finish before the app's six-second deadline.
    private func pollHandoff(_ id: UUID) {
        guard let pending = handoff, pending.id == id else { return }
        guard ContinuousClock.now < pending.deadline,
              smc.readUInt8(key: SMCKey.ftst) == 1, let modes = automaticModes else {
            Self.logger.error("Fan handoff expired or lost a required reading")
            _ = stopHandoff()
            awaitingAutoReset = true
            return
        }
        guard modes == (0, 0) else {
            controlQueue.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self] in
                self?.pollHandoff(id)
            }
            return
        }
        handoff = nil
        for request in pending.requests {
            if awaitingAutoReset { request.reply(false); continue }
            applyManual(request)
        }
    }

    /// Check the target register. Physical fan speed lags the command.
    private func confirmedManualMode(index: Int, target: Float) -> Bool {
        guard verifyFanCommands else { return true }
        let key = index == 0 ? SMCKey.fanTarget0 : SMCKey.fanTarget1
        guard (!usesSystemMode || smc.readUInt8(key: SMCKey.ftst) == 1),
              smc.isManual(fanIndex: index) == true,
              let saved = smc.readFloat(key: key), abs(saved - target) < 1 else {
            Self.logger.error("Fan \(index) manual mode or target readback did not match")
            return false
        }
        return true
    }

    private func restoreAfterFailure() {
        // Commands for both fans may already be queued. A successful recovery
        // must not allow the next queued command to take one fan back over.
        awaitingAutoReset = true
        currentFan0Mode = false
        currentFan1Mode = false
        stopMaintainLoop()
        if !smc.setAutoMode() || !confirmedAutoState {
            Self.logger.error("Auto recovery after a rejected fan request is unconfirmed")
        }
    }

    /// The existing unlock has succeeded. A failed sibling always cancels
    /// the batch before another target can be sent.
    private func applyManual(_ request: ManualRequest) {
        let index = request.index
        let alreadyManual = index == 0 ? currentFan0Mode : currentFan1Mode
        let success = alreadyManual && smc.isManual(fanIndex: index) != false
            ? smc.updateTarget(fanIndex: index, targetRPM: request.target)
            : smc.setManualMode(fanIndex: index, targetRPM: request.target)
        guard success && confirmedManualMode(index: index, target: request.target) else {
            restoreAfterFailure()
            request.reply(false)
            return
        }
        let takingControl = !needsControl
        if index == 0 {
            currentFan0Mode = true
            currentFan0Target = request.target
        } else {
            currentFan1Mode = true
            currentFan1Target = request.target
        }
        if takingControl { startMaintainLoop() }
        request.reply(true)
    }

    func setFanMode(manual: Bool, fanIndex: Int, targetRPM: Float, reply: @escaping (Bool) -> Void) {
        controlQueue.async {
            guard (0...1).contains(fanIndex) else {
                reply(false)
                return
            }

            if manual {
                guard !self.awaitingAutoReset, targetRPM.isFinite, targetRPM > 0 else {
                    reply(false)
                    return
                }
                let request = ManualRequest(index: fanIndex, target: targetRPM, reply: reply)
                if let pending = self.handoff {
                    // A two-fan batch and at most one emergency escalation.
                    // Additional requests cannot extend the deadline.
                    guard pending.requests.count < 4 else {
                        _ = self.stopHandoff()
                        self.awaitingAutoReset = true
                        reply(false)
                        return
                    }
                    self.handoff?.requests.append(request)
                    return
                }
                let alreadyManual = fanIndex == 0 ? self.currentFan0Mode : self.currentFan1Mode
                let currentTarget = fanIndex == 0 ? self.currentFan0Target : self.currentFan1Target

                // Repeated sub-RPM requests are observational noise and require
                // no XPC-to-SMC work at all.
                if alreadyManual && abs(currentTarget - targetRPM) < 1
                    && self.smc.isManual(fanIndex: fanIndex) != false {
                    let confirmed = self.confirmedManualMode(index: fanIndex, target: currentTarget)
                    if !confirmed { self.restoreAfterFailure() }
                    reply(confirmed)
                    return
                }

                let takingControl = !self.needsControl
                // Unknown modes and alternate spellings stay probe-only.
                if takingControl && !self.confirmedAutoState {
                    self.awaitingAutoReset = true
                    Self.logger.error("Fan mode or unlock state unavailable or not automatic")
                    reply(false)
                    return
                }
                if takingControl && !self.smc.unlock() {
                    self.awaitingAutoReset = true
                    // A truncated reply can leave the actual unlock state uncertain.
                    _ = self.smc.releaseControl()
                    reply(false)
                    return
                }

                if takingControl && self.usesSystemMode {
                    let pending = Handoff(deadline: .now + self.handoffTimeout, requests: [request])
                    self.handoff = pending
                    self.pollHandoff(pending.id)
                } else {
                    self.applyManual(request)
                }
                return
            }

            // Switching this fan back to auto.
            if self.handoff != nil {
                reply(self.returnToAuto())
                return
            }
            if fanIndex == 0 { self.currentFan0Mode = false }
            if fanIndex == 1 { self.currentFan1Mode = false }

            let success: Bool
            if self.needsControl {
                // Another fan is still manual, so Ftst stays held by the loop;
                // just drop this one fan to auto.
                success = self.smc.setAutoMode(fanIndex: fanIndex)
            } else {
                // Last override gone: full robust restore (ensures Ftst=1 before
                // the F*Md=0 writes, then releases Ftst) and stop the loop.
                success = self.smc.setAutoMode()
                self.stopMaintainLoop()
            }
            reply(success)
        }
    }

    func setAutoMode(reply: @escaping (Bool) -> Void) {
        controlQueue.async {
            Self.logger.info("Returning all fans to auto mode")
            reply(self.returnToAuto())
        }
    }

    func readSensors(reply: @escaping ([String: Float]) -> Void) {
        controlQueue.async {
            var readings: [String: Float] = [:]
            for sensor in SMCKey.temperatureSensors {
                if let value = self.readTemperature(sensor) {
                    readings[sensor.primary] = value
                }
            }
            if readings[SMCKey.gpuDie] == nil,
               let gpu = self.gpuMonitor.read(using: self.smc.readFloat(key:)) {
                readings[gpu.key] = gpu.value
            }
            if let fan0 = self.smc.readFloat(key: SMCKey.fanActual0) {
                readings[SMCKey.fanActual0] = fan0
            }
            if let fan1 = self.smc.readFloat(key: SMCKey.fanActual1) {
                readings[SMCKey.fanActual1] = fan1
            }
            if let fan0Max = self.smc.readFloat(key: SMCKey.fanMax0), fan0Max > 0 {
                readings[SMCKey.fanMax0] = fan0Max
            }
            if let fan1Max = self.smc.readFloat(key: SMCKey.fanMax1), fan1Max > 0 {
                readings[SMCKey.fanMax1] = fan1Max
            }
            // Report the fan count (FNum) so the app can adapt to the model: 0 on a
            // fanless MacBook Air, 1 on a Mac mini / 13" MacBook Pro, 2 on a 14"/16".
            if let fanCount = self.smc.readUInt8(key: SMCKey.fanCount) {
                readings[SMCKey.fanCount] = Float(fanCount)
            }
            if let watts = self.smc.readFloat(key: SMCKey.systemWatts), watts > 0 {
                readings[SMCKey.systemWatts] = watts
            }
            // Preserve empty and supplemental-only replies even for older
            // clients. Neither diagnostic flag grants access to fan control.
            if readings.keys.contains(where: { !M5ProGPUReader.candidates.contains($0) }) {
                readings[ChillConstants.helperRoot] = geteuid() == 0 ? 1 : 0
                readings[ChillConstants.helperResetPending] = self.awaitingAutoReset ? 1 : 0
            }
            reply(readings)
        }
    }

    private func readTemperature(_ sensor: (primary: String, fallback: String?)) -> Float? {
        if sensor.primary == SMCKey.cpuComplex, sensor.fallback == SMCKey.cpuComplexAlt {
            return readAveragedCPUTemperature(sensor)
        }

        if let selectedKey = selectedTemperatureSources[sensor.primary] {
            if let value = smc.readFloat(key: selectedKey), isPlausibleTemperature(value, for: selectedKey) {
                temperatureMissCounts[sensor.primary] = 0
                return value
            }

            let misses = (temperatureMissCounts[sensor.primary] ?? 0) + 1
            temperatureMissCounts[sensor.primary] = misses
            if misses < 3 {
                return nil
            }
        }

        for key in temperatureCandidates(for: sensor) {
            if let value = smc.readFloat(key: key), isPlausibleTemperature(value, for: key) {
                if selectedTemperatureSources[sensor.primary] != key {
                    Self.logger.info("\(SMCKey.displayName(for: sensor.primary), privacy: .public) sensor source: \(key, privacy: .public)")
                }
                selectedTemperatureSources[sensor.primary] = key
                temperatureMissCounts[sensor.primary] = 0
                return value
            }
        }

        return nil
    }

    private func readAveragedCPUTemperature(_ sensor: (primary: String, fallback: String?)) -> Float? {
        // Discover core keys once, then read only keys proven to exist. The key
        // set is hardware-static, so rescanning all candidates every 2 seconds
        // only burns IOKit calls on unsupported keys.
        var hottest: Float = 0
        var workingKeys: [String] = []
        let candidates: [String]
        if let availableCPUCoreSensors {
            candidates = availableCPUCoreSensors
        } else if Date() >= nextCPUDiscovery {
            candidates = SMCKey.cpuCoreSensors
        } else {
            candidates = []
        }

        for key in candidates {
            if let value = smc.readFloat(key: key), isPlausibleTemperature(value, for: key) {
                workingKeys.append(key)
                hottest = max(hottest, value)
            }
        }

        if hottest > 0 {
            if availableCPUCoreSensors == nil {
                availableCPUCoreSensors = workingKeys
            }
            if selectedTemperatureSources[sensor.primary] != "cluster-max" {
                Self.logger.info("CPU sensor source: hottest of \(workingKeys.count) available core sensors")
            }
            selectedTemperatureSources[sensor.primary] = "cluster-max"
            temperatureMissCounts[sensor.primary] = 0
            cpuCoreMissCount = 0
            return hottest
        }

        if availableCPUCoreSensors != nil {
            cpuCoreMissCount += 1
            if cpuCoreMissCount >= 3 {
                availableCPUCoreSensors = nil
                nextCPUDiscovery = Date().addingTimeInterval(60)
                cpuCoreMissCount = 0
            }
        } else if !candidates.isEmpty {
            availableCPUCoreSensors = []
            nextCPUDiscovery = Date().addingTimeInterval(60)
        }

        // Fall back to the primary/fallback single sensors if no core sensor
        // responded on this Mac.
        let single = plausibleTemperature(for: sensor.primary)
            ?? (sensor.fallback.flatMap { plausibleTemperature(for: $0) })
        guard let single else {
            temperatureMissCounts[sensor.primary] = (temperatureMissCounts[sensor.primary] ?? 0) + 1
            return nil
        }
        selectedTemperatureSources[sensor.primary] = "single"
        return single
    }

    private func plausibleTemperature(for key: String) -> Float? {
        guard let value = smc.readFloat(key: key), isPlausibleTemperature(value, for: key) else {
            return nil
        }
        return value
    }

    private func temperatureCandidates(for sensor: (primary: String, fallback: String?)) -> [String] {
        if let fallback = sensor.fallback {
            return [sensor.primary, fallback]
        }
        return [sensor.primary]
    }

    private func isPlausibleTemperature(_ value: Float, for key: String) -> Bool {
        guard value.isFinite else { return false }
        if key == SMCKey.ambientTemp {
            return (-20...80).contains(value)
        }
        return (10...125).contains(value)
    }

    func getStatus(reply: @escaping (Bool, Float, Float) -> Void) {
        controlQueue.async {
            let fan0RPM = self.smc.readFloat(key: SMCKey.fanActual0) ?? 0
            let fan1RPM = self.smc.readFloat(key: SMCKey.fanActual1) ?? 0
            reply(self.needsControl, fan0RPM, fan1RPM)
        }
    }
}

// MARK: - XPC Listener Delegate

extension ChillHelperDaemon: NSXPCListenerDelegate {
    // Match the shipping app's Developer ID requirement before XPC hands
    // the connection to the delegate, including connection bookkeeping.
    static let releaseClient = #"identifier "com.chill.app" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "3M3WQWGUZF""#

    static func clientRequirement() -> String {
        // Local source installations can have an ad-hoc helper. Only such a
        // helper may pin the exact installed app instead of the release team.
        var code: SecCode?
        var helper: SecStaticCode?
        var info: CFDictionary?
        let signing = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &helper) == errSecSuccess, let helper,
              SecCodeCopySigningInformation(helper, signing, &info) == errSecSuccess,
              let flags = (info as NSDictionary?)?[kSecCodeInfoFlags] as? UInt32,
              SecCodeSignatureFlags(rawValue: flags).contains(.adhoc) else { return releaseClient }
        var app: SecStaticCode?
        let url = URL(fileURLWithPath: "/Applications/Chill.app") as CFURL
        guard SecStaticCodeCreateWithPath(url, [], &app) == errSecSuccess, let app,
              SecCodeCopySigningInformation(app, signing, &info) == errSecSuccess,
              let hash = (info as NSDictionary?)?[kSecCodeInfoUnique] as? Data, hash.count == 20 else {
            return releaseClient
        }
        return #"identifier "com.chill.app" and cdhash H"\#(hash.map { String(format: "%02x", $0) }.joined())""#
    }

    func listener(
        _ listener: NSXPCListener,
        shouldAcceptNewConnection newConnection: NSXPCConnection
    ) -> Bool {
        Self.logger.info("New XPC connection from pid=\(newConnection.processIdentifier)")
        let clientID = UUID()
        newConnection.exportedInterface = NSXPCInterface(with: ChillXPCProtocol.self)
        newConnection.exportedObject = ChillHelperXPCHandler(daemon: self)
        clientConnected(clientID)
        newConnection.invalidationHandler = { [weak self] in
            self?.clientDisconnected(clientID)
        }
        newConnection.interruptionHandler = { [weak self] in
            self?.clientDisconnected(clientID)
        }
        newConnection.resume()
        return true
    }
}

// MARK: - XPC Protocol Handler

class ChillHelperXPCHandler: NSObject, ChillXPCProtocol {
    private let daemon: ChillHelperDaemon

    init(daemon: ChillHelperDaemon) {
        self.daemon = daemon
    }

    func setFanMode(manual: Bool, fanIndex: Int, targetRPM: Float, reply: @escaping (Bool) -> Void) {
        daemon.setFanMode(manual: manual, fanIndex: fanIndex, targetRPM: targetRPM, reply: reply)
    }

    func setAutoMode(reply: @escaping (Bool) -> Void) {
        daemon.setAutoMode(reply: reply)
    }

    func readSensors(reply: @escaping ([String: Float]) -> Void) {
        daemon.readSensors(reply: reply)
    }

    func getStatus(reply: @escaping (Bool, Float, Float) -> Void) {
        daemon.getStatus(reply: reply)
    }
}
