import Foundation
import OSLog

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
/// Ftst policy: the Ftst suppression flag is held ONLY while a fan is actually
/// in manual mode. Holding it in Auto would suppress macOS's own thermal control
/// and leave the fans stuck off, since nothing else commands them.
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

    private var maintainTimer: DispatchSourceTimer?
    private var maintainTicks = 0
    private var reclaimLogged: Set<Int> = []
    private var connectedClients: Set<UUID> = []
    private var terminationSources: [DispatchSourceSignal] = []

    /// True while any fan is under manual control. All access is on controlQueue.
    private var needsControl: Bool { currentFan0Mode || currentFan1Mode }
    private var shouldHoldUnlock: Bool { needsControl }

    override init() {
        smc = SMCBridgeHelper()
        gpuMonitor = M5ProGPUReader(model: M5ProGPUReader.machineModel())
        super.init()
    }

    init(smc: SMCBridgeHelper, model: String = "") {
        self.smc = smc
        gpuMonitor = M5ProGPUReader(model: model)
        super.init()
    }

    func start() {
        Self.logger.info("Starting daemon")
        // Clear any leftover manual/suppression state from a previous run (or a
        // crashed helper, or an interrupted diagnostic) so the fans are under
        // normal macOS control until a client explicitly takes over.
        controlQueue.sync { _ = self.smc.setAutoMode() }
        setupTerminationHandler()
        listener = NSXPCListener(machServiceName: ChillConstants.helperMachServiceName)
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
                _ = self?.smc.setAutoMode()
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
            guard self.connectedClients.isEmpty else { return }
            if self.needsControl {
                Self.logger.info("No clients remain; returning fans to auto")
            }
            self.currentFan0Mode = false
            self.currentFan1Mode = false
            _ = self.smc.setAutoMode()
            self.stopMaintainLoop()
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

    func setFanMode(manual: Bool, fanIndex: Int, targetRPM: Float, reply: @escaping (Bool) -> Void) {
        controlQueue.async {
            guard (0...1).contains(fanIndex) else {
                reply(false)
                return
            }

            if manual {
                guard targetRPM.isFinite, targetRPM > 0 else {
                    reply(false)
                    return
                }
                let alreadyManual = fanIndex == 0 ? self.currentFan0Mode : self.currentFan1Mode
                let currentTarget = fanIndex == 0 ? self.currentFan0Target : self.currentFan1Target

                // Repeated sub-RPM requests are observational noise and require
                // no XPC-to-SMC work at all.
                if alreadyManual && abs(currentTarget - targetRPM) < 1
                    && self.smc.isManual(fanIndex: fanIndex) != false {
                    reply(true)
                    return
                }

                let takingControl = !self.needsControl
                if takingControl && !self.smc.unlock() {
                    reply(false)
                    return
                }

                let success = alreadyManual && self.smc.isManual(fanIndex: fanIndex) != false
                    ? self.smc.updateTarget(fanIndex: fanIndex, targetRPM: targetRPM)
                    : self.smc.setManualMode(fanIndex: fanIndex, targetRPM: targetRPM)
                if success {
                    if fanIndex == 0 {
                        self.currentFan0Mode = true
                        self.currentFan0Target = targetRPM
                    } else {
                        self.currentFan1Mode = true
                        self.currentFan1Target = targetRPM
                    }
                    if takingControl {
                        self.startMaintainLoop()
                    }
                } else if takingControl {
                    _ = self.smc.releaseControl()
                }
                reply(success)
                return
            }

            // Switching this fan back to auto.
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
            // Return both fans to auto and fully release so macOS resumes normal
            // fan control. smc.setAutoMode() unlocks first (F*Md=0 needs Ftst=1),
            // sets both fans to auto, then clears Ftst with retries.
            self.currentFan0Mode = false
            self.currentFan1Mode = false
            let ok = self.smc.setAutoMode()
            self.stopMaintainLoop()
            reply(ok)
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
