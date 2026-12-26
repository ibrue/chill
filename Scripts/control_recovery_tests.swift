// Memory-only. Runs the real helper and profile logic together on simulated
// fans. No XPC, no SMC and no daemon start.
import AppKit

/// An M4 Pro. macOS holds mode 3 until some seconds after the unlock.
private final class Fans: SMCBridgeAccess {
    private let lock = NSLock()
    private var bytes: [String: UInt8] = ["FNum": 2, "Ftst": 0, "F0Md": 3, "F1Md": 3]
    private var floats: [String: Float] = ["F0Mn": 2317, "F0Mx": 7826, "F1Mn": 2317, "F1Mx": 7826, "Tp09": 55]
    private var unlockedAt: Date?
    var yieldDelay: TimeInterval

    init(yieldDelay: TimeInterval) { self.yieldDelay = yieldDelay }

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
    func readFloat(key: String) -> Float? { locked { floats[key] } }
    func readUInt8(key: String) -> UInt8? { locked { bytes[key] } }
    func writeFloat(key: String, value: Float) -> Bool { locked { floats[key] = value; return true } }
    func writeUInt8(key: String, value: UInt8) -> Bool {
        locked {
            guard let old = bytes[key] else { return false }
            if key.hasSuffix("Md"), old == 3 {
                guard let unlockedAt, Date().timeIntervalSince(unlockedAt) >= yieldDelay else { return false }
            }
            bytes[key] = value
            if key == "Ftst", value == 1, old == 0 { unlockedAt = Date() }
            if key == "Ftst", value == 0 { reclaim() }
            return true
        }
    }
    private func reclaim() {
        unlockedAt = nil
        bytes["Ftst"] = 0
        bytes["F0Md"] = 3
        bytes["F1Md"] = 3
    }
    /// Firmware clears the unlock during sleep and macOS takes the fans.
    func sleepAndWake() { locked { reclaim() } }
    var manual: Bool { locked { bytes["F0Md"] == 1 && bytes["F1Md"] == 1 } }
    var system: Bool { locked { bytes["F0Md"] == 3 && bytes["F1Md"] == 3 && bytes["Ftst"] == 0 } }
}

/// FanController without XPC.
private final class Link: FanControlling {
    let daemon: ChillHelperDaemon
    var activeProfileName = ""
    var hasAutoAcknowledgement = false
    var isHelperConnected = true
    var isManualMode = false
    init(_ daemon: ChillHelperDaemon) { self.daemon = daemon }
    func setFanMode(manual: Bool, fanIndex: Int, targetRPM: Float, completion: @escaping (Bool) -> Void) {
        hasAutoAcknowledgement = false
        daemon.setFanMode(manual: manual, fanIndex: fanIndex, targetRPM: targetRPM) { ok in
            DispatchQueue.main.async { if ok { self.isManualMode = true }; completion(ok) }
        }
    }
    /// The part of a sensor poll that reports whether the helper still has the fans.
    func poll() {
        daemon.readSensors { readings in
            DispatchQueue.main.async { if readings[ChillConstants.helperManual] == 0 { self.isManualMode = false } }
        }
    }
    func setAutoMode(completion: @escaping (Bool) -> Void) {
        daemon.setAutoMode { ok in
            DispatchQueue.main.async {
                if ok { self.isManualMode = false; self.hasAutoAcknowledgement = true }
                completion(ok)
            }
        }
    }
}

@main
struct ControlRecoveryTests {
    static func run(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    static func main() {
        // Each part has its own fans and can run on its own.
        let parts = ["wake": testWake, "freeze": testFreeze, "retry": testRetry,
                     "sensors": testSensors, "settings": testSettings]
        if let name = CommandLine.arguments.dropFirst().first { parts[name]!() } else { parts.values.forEach { $0() } }
        print("Fan control recovery tests passed")
    }

    fileprivate final class Rig {
        let sensors = SensorManager(), engine = ProfileEngine(), link: Link
        let applier: ProfileApplier
        let fans: Fans
        let daemon: ChillHelperDaemon
        init(_ fans: Fans, handoff: Duration = .seconds(20), silence: Duration = .seconds(20),
                         retry: TimeInterval = 1, temperatures: TimeInterval = 10) {
            self.fans = fans
            daemon = ChillHelperDaemon(smc: SMCBridgeHelper(smc: fans), handoffTimeout: handoff, appSilenceTimeout: silence)
            link = Link(daemon)
            applier = ProfileApplier(sensorManager: sensors, profileEngine: engine, fanController: link,
                                     recoveryDelay: retry, temperatureLimit: temperatures)
            sensors.fanCount = 2
            sensors.cpuTemp = 55
            applier.start()
        }
        func tick(_ cpu: Float? = nil) {
            if let cpu { sensors.cpuTemp = cpu }
            NotificationCenter.default.post(name: .chillSensorReadingsDidUpdate, object: sensors)
        }
    }

    /// The app hangs with its connection open.
    static func testFreeze() {
        let rig = Rig(Fans(yieldDelay: 0.2), silence: .seconds(1))
        rig.engine.switchProfile(.performance)
        run(0.8)
        precondition(rig.fans.manual)
        for _ in 0..<4 { // normal polling keeps control
            rig.daemon.readSensors { _ in }
            run(0.4)
        }
        precondition(rig.fans.manual)
        run(1.5)
        precondition(rig.fans.system, "A frozen app must not hold the fans")
        // The app recovers. Its next poll reports the loss and takes control.
        rig.link.poll()
        run(0.1)
        rig.tick()
        run(0.8)
        precondition(rig.fans.manual && rig.engine.activeProfile == .performance)
        rig.applier.stop()
        print("Helper releases the fans of a frozen app, and the app takes them back")
    }

    static func testRetry() {
        // Refused after it had worked. Try again, then succeed.
        let rig = Rig(Fans(yieldDelay: 0.2), handoff: .milliseconds(600))
        rig.engine.switchProfile(.performance)
        run(0.8)
        precondition(rig.fans.manual)
        rig.fans.yieldDelay = 60
        rig.fans.sleepAndWake()
        rig.tick(82)
        run(1.1)
        precondition(rig.fans.system && rig.engine.activeProfile == .performance && rig.engine.controlPause != nil)
        rig.fans.yieldDelay = 0.2
        run(1.4)
        precondition(rig.fans.manual && rig.engine.controlPause == nil)
        // Refused for good. Stop after three more tries.
        rig.fans.yieldDelay = 60
        rig.fans.sleepAndWake()
        for _ in 0..<48 where rig.engine.activeProfile != .auto {
            rig.link.poll()
            run(0.25)
            rig.tick(55) // a reading older than six seconds would stop the retries
        }
        run(0.2)
        precondition(rig.fans.system && rig.engine.activeProfile == .auto && rig.engine.manualFailure != nil, "auto \(rig.fans.system) manual \(rig.fans.manual) profile \(rig.engine.activeProfile.name) pause \(rig.engine.controlPause ?? "none") failure \(rig.engine.manualFailure ?? "none")")
        rig.applier.stop()

        // Never worked. Go straight to Stock.
        let refused = Rig(Fans(yieldDelay: 60), handoff: .milliseconds(400))
        refused.engine.switchProfile(.performance)
        run(0.9)
        precondition(refused.engine.activeProfile == .auto && refused.fans.system)
        refused.applier.stop()

        var budget = RecoveryBudget()
        precondition((0..<3).allSatisfy { budget.claim(at: Double($0)) } && !budget.claim(at: 599))
        precondition(budget.claim(at: 601))
        print("Interrupted control retries up to three times, then returns to Stock")
    }

    static func testSensors() {
        let rig = Rig(Fans(yieldDelay: 0.1), temperatures: 1), held = Rig(Fans(yieldDelay: 0.1), temperatures: 1)
        rig.engine.switchProfile(.performance)
        held.engine.switchProfile(.maximum)
        run(0.6)
        precondition(rig.fans.manual && held.fans.manual)
        run(1)
        // Readings stopped. Only Max, which needs no temperature, holds on.
        precondition(rig.fans.system && rig.engine.activeProfile == .performance && rig.engine.controlPause != nil)
        precondition(held.fans.manual)
        rig.tick(60)
        run(0.6)
        precondition(rig.fans.manual && rig.engine.controlPause == nil)
        rig.applier.stop()
        held.applier.stop()

        let engine = ProfileEngine(), sensors = SensorManager()
        let flat = [TempCurvePoint(temp: 30, rpmPercent: 0.2), TempCurvePoint(temp: 105, rpmPercent: 0.2)]
        engine.switchProfile(FanProfile(name: "Quiet", sfSymbol: "fan", curve: flat))
        var now = Date()
        func poll(_ cpu: Float, _ gpu: Float? = nil) -> Float {
            now.addTimeInterval(2)
            var raw = [SMCKey.cpuComplex: cpu]
            raw[SMCKey.gpuDie] = gpu
            sensors.recordMonitoring(raw, source: .unknown, at: now)
            sensors.cpuTemp = cpu
            return engine.evaluate(sensors: sensors.currentReading(), fanMax: 6000)
        }
        precondition(poll(97) == 1200 && poll(94) == 1200) // one spike
        precondition(poll(95) == 1200 && poll(95) == 6000 && poll(92) == 6000)
        precondition(poll(89) == 1200 && poll(60, 96) == 1200 && poll(60, 96) == 6000)

        // A missing GPU sensor is not a cold GPU.
        engine.switchProfile(FanProfile(name: "GPU", sfSymbol: "fan", primarySensor: SMCKey.gpuDie,
                                        curve: FanProfile.performance.curve))
        let reading = SensorReading(cpuTemp: 85)
        precondition(engine.evaluate(sensors: reading, fanMax: 6000) == 6000)
        precondition(SensorReading(keyboardTemp: 30).controlTemperature(for: SMCKey.gpuDie) == nil)
        // An old value stops counting.
        sensors.gpuTemp = 70
        precondition(sensors.currentReading().gpuTemp == 70)
        run(SensorManager.temperatureLifetime + 0.2)
        precondition(sensors.currentReading().gpuTemp == 0 && sensors.currentReading().cpuTemp == 0)
        print("Lost sensors and 95°C are handled safely")
    }

    static func testSettings() {
        let name = "chill.tests.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let store = ChillSettingsStore(defaults: defaults), engine = ProfileEngine()
        let profile = store.saveProfile(FanProfile(name: "Mine", sfSymbol: "fan", curve: FanProfile.chill4.curve))
        engine.switchProfile(profile)
        var edited = profile
        precondition(edited.hasSameSettings(as: profile))
        edited.curve[0].rpmPercent = 0.9
        precondition(edited == profile && !edited.hasSameSettings(as: profile))
        engine.profileSaved(store.saveProfile(edited))
        precondition(engine.activeProfile.curve[0].rpmPercent == 0.9)
        precondition(engine.evaluate(sensors: SensorReading(cpuTemp: 20), fanMax: 1000) == 900)

        let copy = store.copyOfProfile(edited)
        precondition(copy.id != edited.id && copy.name == "Mine Copy" && store.customProfiles.count == 1)
        store.saveProfile(copy)
        precondition(ChillSettingsStore(defaults: defaults).customProfiles.count == 2)

        // One bad entry. Keep the others, and a copy of the original data.
        var saved = try! JSONSerialization.jsonObject(with: defaults.data(forKey: "customProfiles")!) as! [Any]
        saved.insert(["name": "Broken"], at: 1)
        let damaged = try! JSONSerialization.data(withJSONObject: saved)
        defaults.set(damaged, forKey: "customProfiles")
        let reloaded = ChillSettingsStore(defaults: defaults)
        precondition(reloaded.customProfiles.map(\.name) == ["Mine", "Mine Copy"])
        reloaded.saveProfile(copy)
        precondition(defaults.data(forKey: "customProfiles.unreadable") == damaged)

        // Rules apply at launch and survive opening Chill.
        _ = store.saveRule(AppRule(appName: "Render", bundleID: "test.render", profileID: FanProfile.performance.id))
        let rules = ProfileEngine()
        let monitor = AppMonitor(settingsStore: store, profileEngine: rules, ownBundleID: "com.chill.app",
                                 frontmostApp: "test.render")
        precondition(rules.activeProfile == .performance)
        monitor.activated("com.chill.app")
        monitor.reloadRulesAndEvaluate()
        precondition(rules.activeProfile == .performance)
        monitor.activated("test.other")
        precondition(rules.activeProfile == .auto)
        monitor.activated("test.render")
        monitor.activated("com.chill.app")
        monitor.terminated("test.render")
        precondition(rules.activeProfile == .auto)

        let menu = MainMenu.make(target: engine, settings: #selector(NSText.copy(_:)))
        let keys = menu.items.flatMap { $0.submenu!.items }.map(\.keyEquivalent)
        precondition(Set(["c", "v", "x", "a", "w", "q", ","]).isSubset(of: keys))
        print("Profile edits, copies, damaged data, app rules and keyboard shortcuts passed")
    }

    /// Regression: the lid closes, macOS takes the fans, and the next curve
    /// change needs a full handoff. The app must wait for the helper.
    static func testWake() {
        let fans = Fans(yieldDelay: 7.5)
        let daemon = ChillHelperDaemon(smc: SMCBridgeHelper(smc: fans))
        let sensors = SensorManager(), engine = ProfileEngine(), link = Link(daemon)
        let applier = ProfileApplier(sensorManager: sensors, profileEngine: engine, fanController: link)
        func tick(_ cpu: Float) {
            sensors.cpuTemp = cpu
            NotificationCenter.default.post(name: .chillSensorReadingsDidUpdate, object: sensors)
        }
        sensors.fanCount = 2
        sensors.cpuTemp = 55
        applier.start()
        defer { applier.stop() }
        engine.switchProfile(.performance)
        run(9)
        precondition(fans.manual && link.isManualMode, "First takeover")
        fans.sleepAndWake()
        daemon.systemPowerStateChanged()
        run(0.5)
        for i in 0..<6 { tick(80 + Float(i)); run(2) }
        precondition(engine.activeProfile == .performance, "Dropped to Stock: \(engine.manualFailure ?? "")")
        precondition(fans.manual, "Control was not regained")
        print("Control survives sleep and wake with a slow handoff")
    }
}
