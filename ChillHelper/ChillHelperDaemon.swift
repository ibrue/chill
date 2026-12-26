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
/// Never maintain Ftst in Auto. Every manual command runs as one bounded,
/// cancellable takeover that retries until the mode and target read back.
/// Fan keys and the need for an unlock are probed, never inferred from the model.
class ChillHelperDaemon: NSObject {
    private static let logger = Logger(subsystem: ChillConstants.helperBundleID, category: "Daemon")
    private let smc: SMCBridgeHelper
    private let controlQueue = DispatchQueue(label: "com.chill.helper.control")
    // pmset runs as a separate process, so keep it off the fan queue.
    private let energyQueue = DispatchQueue(label: "com.chill.helper.energy")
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
    private var gpuMonitor: SupplementalGPUReader
    private let cpuCandidates: [String]
    private var awaitingAutoReset = false
    private var lastFailure: FanFailure?

    private struct Takeover {
        let id = UUID()
        // Time asleep must not use up the handoff.
        var deadline: SuspendingClock.Instant
        var targets: [Int: Float] = [:]
        /// Set when a target is first written. Cleared if the mode is lost.
        var targetDeadlines: [Int: SuspendingClock.Instant] = [:]
        var replies: [(Bool) -> Void] = []
    }
    private var takeover: Takeover?
    private let handoffTimeout: Duration
    private let targetTimeout: Duration
    private let appSilenceTimeout: Duration
    private var lastAppContact = SuspendingClock.now

    private var maintainTimer: DispatchSourceTimer?
    private var maintainTicks = 0
    private var holdsUnlock = false
    private var reclaimLogged: Set<Int> = []
    /// When macOS took a fan that should be manual.
    private var reclaimedSince: SuspendingClock.Instant?
    private var connectedClients: Set<UUID> = []
    private var terminationSources: [DispatchSourceSignal] = []

    /// True while any fan is under manual control. All access is on controlQueue.
    private var needsControl: Bool { currentFan0Mode || currentFan1Mode }
    private var shouldHoldUnlock: Bool { needsControl }

    override convenience init() {
        self.init(smc: SMCBridgeHelper(), model: SupplementalGPUReader.machineModel())
    }

    init(smc: SMCBridgeHelper, model: String = "",
         handoffTimeout: Duration = ChillConstants.fanHandoffTimeout,
         targetTimeout: Duration = ChillConstants.fanTargetTimeout,
         appSilenceTimeout: Duration = ChillConstants.appSilenceTimeout) {
        self.smc = smc
        gpuMonitor = SupplementalGPUReader(model: model)
        cpuCandidates = SMCKey.cpuCoreSensors(model: model)
        self.handoffTimeout = handoffTimeout
        self.targetTimeout = targetTimeout
        self.appSilenceTimeout = appSilenceTimeout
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
                _ = self?.returnToAuto()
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
            if self.takeover != nil {
                self.abandonTakeover(.cancelled)
                return
            }
            guard self.connectedClients.isEmpty else { return }
            if self.needsControl {
                Self.logger.info("No clients remain; returning fans to auto")
            }
            _ = self.returnToAuto()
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

    func systemPowerStateChanged() {
        controlQueue.async {
            if self.takeover != nil {
                // Firmware may have cleared the unlock. The poll sets it again,
                // so give macOS a full handoff from here.
                Self.logger.info("Power state changed during a fan handoff; restarting its timer")
                self.takeover?.deadline = .now + self.handoffTimeout
                return
            }
            guard self.shouldHoldUnlock else { return }
            Self.logger.info("Power state changed; re-establishing control")
            self.stopMaintainLoop()
            self.controlQueue.asyncAfter(deadline: .now() + 2.0) {
                guard self.shouldHoldUnlock else { return }
                // The maintain loop keeps retrying whatever fails here.
                if self.smc.needsUnlock { self.smc.unlock() }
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
        holdsUnlock = smc.needsUnlock
    }

    private func stopMaintainLoop() {
        maintainTimer?.cancel()
        maintainTimer = nil
        reclaimedSince = nil
    }

    private func maintain() {
        guard shouldHoldUnlock else {
            stopMaintainLoop()
            return
        }
        // A frozen app keeps its connection open, so its fans would stay at
        // the last speed however hot the Mac gets.
        guard SuspendingClock.now - lastAppContact < appSilenceTimeout else {
            Self.logger.error("The app stopped responding; returning fans to macOS")
            _ = returnToAuto()
            lastFailure = .appSilent
            return
        }
        if holdsUnlock, case .recovered = smc.maintainUnlock() {
            // A failed Ftst window may let thermalmonitord reclaim fan state.
            // Reapply once when the unlock recovers, not on every 150ms tick.
            reapplyCurrentManualState()
        }

        // thermalmonitord can also drop a fan back to auto while Ftst still
        // reads 1 (seen after power-state changes on macOS 27). Verify the
        // mode readback about once a second and reapply if it drifted.
        maintainTicks += 1
        if maintainTicks % 7 == 0, takeover == nil {
            verifyManualState()
        }
    }

    private func verifyManualState() {
        let fans = [(0, currentFan0Mode, currentFan0Target), (1, currentFan1Mode, currentFan1Target)]
        var reclaimed = false
        for (index, wantManual, target) in fans where wantManual {
            guard smc.isManual(fanIndex: index) == false else {
                reclaimLogged.remove(index)
                continue
            }
            reclaimed = true
            if reclaimLogged.insert(index).inserted {
                Self.logger.info("Fan \(index) was reclaimed by macOS; reapplying manual mode")
            }
            _ = smc.reapplyManual(fanIndex: index, targetRPM: target)
        }
        guard reclaimed else {
            reclaimedSince = nil
            return
        }
        // Holding the unlock without the fans leaves neither side in charge.
        // Let go, and the app sees that on its next poll.
        let since = reclaimedSince ?? .now
        reclaimedSince = since
        if SuspendingClock.now - since >= handoffTimeout {
            Self.logger.error("macOS kept the fans; giving up manual control")
            _ = returnToAuto()
            lastFailure = .modeRejected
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

    /// Fans already under system control need no reset. On M4, writing 0 over
    /// system mode 3 returns SMC 130.
    private func returnToAuto() -> Bool {
        let alreadyAutomatic = takeover == nil && !needsControl && !awaitingAutoReset && smc.isAutomatic
        finishTakeover(false)
        currentFan0Mode = false
        currentFan1Mode = false
        stopMaintainLoop()
        let ok = alreadyAutomatic || smc.setAutoMode()
        awaitingAutoReset = !ok
        return ok
    }

    private func finishTakeover(_ accepted: Bool) {
        guard let pending = takeover else { return }
        takeover = nil
        for reply in pending.replies { reply(accepted) }
    }

    /// Commands for both fans may already be queued. Keep refusing them until
    /// the client asks for Auto, so a failure can't leave one fan manual.
    private func abandonTakeover(_ reason: FanFailure) {
        lastFailure = reason
        Self.logger.error("Manual fan control stopped: \(reason.description, privacy: .public)")
        let pending = takeover
        takeover = nil
        currentFan0Mode = false
        currentFan1Mode = false
        stopMaintainLoop()
        if !smc.setAutoMode() {
            Self.logger.error("Auto recovery after a rejected fan request is unconfirmed")
        }
        awaitingAutoReset = true
        for reply in pending?.replies ?? [] { reply(false) }
    }

    /// Retry manual mode until macOS yields, then confirm each target. Writes
    /// during the wait are rejected harmlessly. Never blocks the queue, so
    /// sensor reads and Auto requests still get through.
    private func pollTakeover(_ id: UUID) {
        guard var pending = takeover, pending.id == id else { return }
        let now = SuspendingClock.now
        if smc.needsUnlock, !smc.isUnlocked { _ = smc.maintainUnlock() }
        var waiting = false
        for (index, target) in pending.targets.sorted(by: { $0.key < $1.key }) {
            if smc.isManual(fanIndex: index) != true { smc.claim(fanIndex: index) }
            guard smc.isManual(fanIndex: index) == true else {
                guard now < pending.deadline else { abandonTakeover(.modeRejected); return }
                pending.targetDeadlines[index] = nil
                waiting = true
                continue
            }
            // Always write a new target once, even if the old one is close.
            let limit = pending.targetDeadlines[index]
            if limit != nil, smc.targetMatches(fanIndex: index, targetRPM: target) { continue }
            let accepted = smc.writeTarget(fanIndex: index, targetRPM: target)
            pending.targetDeadlines[index] = limit ?? now + targetTimeout
            if accepted, smc.targetMatches(fanIndex: index, targetRPM: target) { continue }
            guard now < limit ?? .now + targetTimeout else { abandonTakeover(.targetRejected); return }
            waiting = true
        }
        guard waiting else {
            let takingControl = !needsControl
            for (index, target) in pending.targets { recordManual(index, target) }
            if takingControl { startMaintainLoop() }
            lastFailure = nil
            finishTakeover(true)
            return
        }
        takeover = pending
        controlQueue.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self] in
            self?.pollTakeover(id)
        }
    }

    private func recordManual(_ index: Int, _ target: Float) {
        if index == 0 {
            currentFan0Mode = true
            currentFan0Target = target
        } else {
            currentFan1Mode = true
            currentFan1Target = target
        }
    }

    func setFanMode(manual: Bool, fanIndex: Int, targetRPM: Float, reply: @escaping (Bool) -> Void) {
        controlQueue.async {
            self.lastAppContact = .now
            guard (0...1).contains(fanIndex) else {
                reply(false)
                return
            }
            if manual {
                self.requestManual(fanIndex, targetRPM, reply)
                return
            }

            // Switching this fan back to auto.
            let otherIsManual = fanIndex == 0 ? self.currentFan1Mode : self.currentFan0Mode
            guard self.takeover == nil, otherIsManual else {
                reply(self.returnToAuto())
                return
            }
            // Another fan is still manual, so Ftst stays held by the loop;
            // just drop this one fan to auto.
            if fanIndex == 0 { self.currentFan0Mode = false } else { self.currentFan1Mode = false }
            reply(self.smc.setAutoMode(fanIndex: fanIndex))
        }
    }

    private func requestManual(_ index: Int, _ requested: Float, _ reply: @escaping (Bool) -> Void) {
        guard !awaitingAutoReset, requested.isFinite, requested > 0 else {
            reply(false)
            return
        }
        let target = smc.clamp(requested, fanIndex: index)
        if let pending = takeover {
            // A two-fan batch and at most one emergency escalation. A new
            // target replaces the old one but cannot extend the deadline.
            guard pending.replies.count < 4, index < smc.fanCount ?? 2 else {
                abandonTakeover(.cancelled)
                reply(false)
                return
            }
            takeover?.targets[index] = target
            takeover?.targetDeadlines[index] = nil
            takeover?.replies.append(reply)
            return
        }

        // Repeated sub-RPM requests are observational noise and require no write.
        let alreadyManual = index == 0 ? currentFan0Mode : currentFan1Mode
        let currentTarget = index == 0 ? currentFan0Target : currentFan1Target
        if alreadyManual, abs(currentTarget - target) < 1, smc.isManual(fanIndex: index) == true {
            reply(true)
            return
        }

        if !needsControl {
            // Another fan tool or an unknown mode. Never take over silently.
            guard smc.isAutomatic, let count = smc.fanCount, index < count else {
                awaitingAutoReset = true
                lastFailure = .notAutomatic
                Self.logger.error("Fan mode or unlock state unavailable or not automatic")
                reply(false)
                return
            }
            if smc.needsUnlock, !smc.unlock() {
                abandonTakeover(.unlockRejected)
                reply(false)
                return
            }
        }
        let pending = Takeover(deadline: .now + handoffTimeout, targets: [index: target], replies: [reply])
        takeover = pending
        pollTakeover(pending.id)
    }

    func setAutoMode(reply: @escaping (Bool) -> Void) {
        controlQueue.async {
            Self.logger.info("Returning all fans to auto mode")
            reply(self.returnToAuto())
        }
    }

    func readSensors(reply: @escaping ([String: Float]) -> Void) {
        controlQueue.async {
            self.lastAppContact = .now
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
            if readings.keys.contains(where: { !SupplementalGPUReader.candidates.contains($0) }) {
                readings[ChillConstants.helperRoot] = geteuid() == 0 ? 1 : 0
                readings[ChillConstants.helperResetPending] = self.awaitingAutoReset ? 1 : 0
                readings[ChillConstants.helperManual] = self.needsControl ? 1 : 0
                readings[ChillConstants.helperLastFailure] = self.lastFailure.map { Float($0.rawValue) }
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
            candidates = cpuCandidates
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

    func setEnergyMode(battery: Bool, mode: Int, reply: @escaping (Bool) -> Void) {
        guard let mode = EnergySettings.Mode(rawValue: mode) else {
            reply(false)
            return
        }
        energyQueue.async {
            let saved = EnergySettings.change(to: .init(source: battery ? .battery : .adapter, mode: mode))
            Self.logger.info("Energy mode change \(saved ? "saved" : "failed", privacy: .public)")
            reply(saved)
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

    func setEnergyMode(battery: Bool, mode: Int, reply: @escaping (Bool) -> Void) {
        daemon.setEnergyMode(battery: battery, mode: mode, reply: reply)
    }
}
