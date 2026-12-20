// Offline only. See Scripts/test_monitoring.sh for the compiler invocation.
import Foundation

private final class FakeController: FanControlling {
    var activeProfileName = ""
    var targets: [Float] = []
    var releases = 0
    var deferReplies = false
    var replies: [(Bool) -> Void] = []
    func setFanMode(manual: Bool, fanIndex: Int, targetRPM: Float, completion: @escaping (Bool) -> Void) {
        precondition(manual)
        targets.append(targetRPM)
        if deferReplies { replies.append(completion) } else { completion(true) }
    }

    func setAutoMode(completion: @escaping (Bool) -> Void) {
        releases += 1
        completion(true)
    }
}

private struct Replay {
    var detector = AdaptiveDetector()
    var now = Date(timeIntervalSince1970: 0)
    var source = AdaptiveDetector.Source.battery
    var suggestions = 0

    mutating func sample(_ watts: Float?, _ cpu: Float?, rpm: Float? = 0, gap: Double = 2) {
        var raw = [SMCKey.fanCount: Float(1)]
        raw[SMCKey.systemWatts] = watts
        raw[SMCKey.cpuComplex] = cpu
        raw[SMCKey.fanActual0] = rpm
        now.addTimeInterval(gap)
        let wasHigh = detector.state == .sustained
        detector.record(MonitorSnapshot(raw), source: source, at: now)
        if !wasHigh && detector.state == .sustained { suggestions += 1 }
    }

    mutating func idle(_ count: Int = 60) {
        for _ in 0..<count { sample(8, 40) }
    }

    mutating func build() {
        for i in 1...22 { sample(39, 40 + Float(i)) }
    }
}

@main
struct AdaptiveTests {
    static func main() {
        testPreferences()
        testDetector()
        testProfiles()
        testFreshness()
        testEnergy()
        print("Adaptive, profiles, preferences, power flow and energy mode tests passed")
    }

    static func testPreferences() {
        let name = "chill.tests.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        precondition(ChillSettingsStore(defaults: defaults).menuBarDisplayMode == .temperature)
        defaults.set("bad", forKey: "menuBarDisplayMode")
        precondition(ChillSettingsStore(defaults: defaults).menuBarDisplayMode == .temperature)
        for mode in MenuBarDisplayMode.allCases {
            let store = ChillSettingsStore(defaults: defaults)
            store.menuBarDisplayMode = mode
            precondition(ChillSettingsStore(defaults: defaults).menuBarDisplayMode == mode)
        }
        let engine = ProfileEngine(defaults: defaults)
        engine.hasEnabledRules = true
        engine.switchProfile(.auto)
        let relaunched = ProfileEngine(defaults: defaults)
        relaunched.applyRuleOverride(.maximum)
        precondition(relaunched.rulesPaused && relaunched.activeProfile == .auto)
        relaunched.resumeRules()
        precondition(!ProfileEngine(defaults: defaults).rulesPaused)
    }

    static func testDetector() {
        var idle = Replay()
        idle.idle()
        precondition(idle.detector.state == .steady)
        var bursts = idle
        for _ in 0..<10 {
            for _ in 0..<8 { bursts.sample(60, 86) }
            bursts.idle(15)
        }
        precondition(bursts.suggestions == 0)
        var display = idle
        for i in 0..<180 { display.sample(28, i % 13 == 0 ? 86 : 41) }
        precondition(display.suggestions == 0)
        var thermalOnly = idle
        for i in 0..<50 { thermalOnly.sample(8, 40 + Float(i)) }
        precondition(thermalOnly.suggestions == 0)
        var flat = idle
        for _ in 0..<100 { flat.sample(41, 60) }
        precondition(flat.suggestions == 0)
        var work = idle
        work.build()
        precondition(work.detector.state == .sustained && work.suggestions == 1)
        precondition(!work.detector.state.message(lowPower: true).contains("Performance"))
        precondition(work.detector.state.message(lowPower: false).contains("Performance"))
        for _ in 0..<200 { work.sample(39, 69) }
        for _ in 0..<5 {
            work.idle(16)
            for _ in 0..<10 { work.sample(38, 65) }
        }
        precondition(work.detector.state == .sustained && work.suggestions == 1)
        var cooled = work
        cooled.idle(28)
        precondition(cooled.detector.state == .sustained)
        cooled.idle(12)
        precondition(cooled.detector.state == .steady)
        for source in [AdaptiveDetector.Source.ac, .charging, .unknown] {
            var moved = work
            moved.source = source
            moved.sample(43, 71)
            precondition(moved.detector.state == (source == .unknown ? .unavailable : .learning))
            moved.source = .battery
            moved.sample(8, 42)
            precondition(moved.detector.state == .learning)
        }
        var gap = work
        gap.sample(40, 70, gap: 6)
        precondition(gap.detector.state == .learning)
        for missing: (Float?, Float?, Float?) in [(nil, 70, 0), (32, nil, 0), (32, 70, nil),
                                                  (.nan, 70, 0), (0, 70, 0), (32, 130, 0)] {
            var lost = work
            lost.sample(missing.0, missing.1, rpm: missing.2)
            precondition(lost.detector.state == .unavailable)
            lost.sample(38, 70)
            precondition(lost.detector.state == .learning)
        }
        print("Replay: 0 suggestions for idle, bursts, brightness, temperature alone or flat heat. 1 for a build with a long export and brief pauses.")
    }

    static func testProfiles() {
        precondition(FanProfile.auto.id.uuidString == "10000000-0000-0000-0000-000000000001")
        precondition(FanProfile.quickProfiles == [.auto, .adaptive, .performance, .maximum])
        precondition(FanProfile.allBuiltIn.last == .maximum)
        for profile in FanProfile.allBuiltIn { precondition(FanProfile.load(withID: profile.id) == profile) }
        let engine = ProfileEngine()
        let controller = FakeController()
        let sensors = SensorManager()
        sensors.cpuTemp = 50
        sensors.fanCount = 2
        sensors.fan0MaxRPM = 7200
        sensors.fan1MaxRPM = 6800
        let apply = ProfileApplier(sensorManager: sensors, profileEngine: engine, fanController: controller)
        apply.start()
        defer { apply.stop() }
        func tick() { NotificationCenter.default.post(name: .chillSensorReadingsDidUpdate, object: sensors) }
        engine.switchProfile(.adaptive)
        tick()
        engine.switchProfile(.auto)
        tick()
        precondition(controller.targets.isEmpty && controller.releases == 1)
        engine.applyRuleOverride(.maximum, appName: "Editor")
        precondition(engine.ruleDescription.contains("Editor"))
        precondition(controller.targets == [7200, 6800])
        engine.switchProfile(.auto)
        precondition(controller.releases == 2 && engine.rulesPaused)
        engine.applyRuleOverride(.performance)
        tick()
        precondition(controller.targets.count == 2 && engine.activeProfile == .auto)
        engine.resumeRules()
        precondition(engine.activeProfile == .performance && controller.targets.count == 4)
        engine.switchProfile(.adaptive)
        precondition(engine.rulesPaused && controller.releases == 3)
        engine.applyRuleOverride(nil)
        engine.resumeRules()
        tick()
        precondition(controller.targets.count == 4 && engine.activeProfile == .adaptive)

        // Pending manual targets must not survive a return to system control.
        controller.deferReplies = true
        engine.switchProfile(.chill4)
        sensors.cpuTemp = 85
        tick()
        engine.switchProfile(.adaptive)
        controller.replies.forEach { $0(true) }
        tick()
        precondition(controller.targets.count == 6 && controller.releases == 4)
        sensors.fanCount = 0
        engine.switchProfile(.maximum)
        tick()
        precondition(controller.targets.count == 6)
    }

    static func testFreshness() {
        let manager = SensorManager()
        let start = Date(timeIntervalSince1970: 0)
        manager.recordMonitoring([SMCKey.systemWatts: 23, SMCKey.fanActual0: 0, SMCKey.cpuComplex: 43],
                                 source: .battery, at: start)
        precondition(manager.systemWatts == 23 && manager.monitor.fan0 == 0)
        manager.recordMonitoring([SMCKey.cpuComplex: 42], source: .battery, at: start.addingTimeInterval(2))
        precondition(manager.systemWatts == nil && manager.monitor.fan0 == nil)
        manager.invalidateMonitoring(at: start.addingTimeInterval(8))
        precondition(manager.monitor.cpu == nil && manager.adaptiveState == .unavailable)
        manager.recordMonitoring([SMCKey.systemWatts: 20], source: .battery, at: start.addingTimeInterval(12))
        precondition(manager.history.stale(at: start.addingTimeInterval(12)))
        precondition(manager.history.peaks[.power] == 23)
        let points = MonitorHistory.points(manager.history.samples, metric: .power)
        precondition(points.count == 2 && points[0].segment != points[1].segment)
        let rows = manager.history.csv(since: start).split(separator: "\n")
        precondition(rows[0].hasSuffix("Power (W)") && rows[1].hasSuffix(",23.0") && rows[2].hasSuffix(","))
        for value: Float in [0, -5, .nan, .infinity] {
            precondition(MonitorSnapshot([SMCKey.systemWatts: value]).watts == nil)
        }
    }

    static func testEnergy() {
        precondition(PowerFlow(telemetry: ["SystemLoad": true], external: false) == nil)
        precondition(PowerFlow(telemetry: ["SystemLoad": Double.infinity], external: false) == nil)
        let readings = ["SystemPowerIn": 66894, "BatteryPower": 30451, "SystemLoad": 36443]
        let split = PowerFlow(telemetry: readings, external: true)!
        precondition(split.input == 66.894 && split.battery == 30.451 && split.system == 36.443)
        let off = PowerFlow(telemetry: ["SystemLoad": 8100], external: false)!
        precondition(off.battery == -8.1 && off.input == 0)
        let assisted = PowerFlow(telemetry: ["SystemPowerIn": 7000, "BatteryPower": -1100,
                                              "SystemLoad": 8100], external: true)
        precondition(assisted?.battery == -1.1)
        precondition(PowerFlow(telemetry: ["SystemLoad": 8100], external: true) == nil)
        precondition(PowerFlow(telemetry: ["SystemPowerIn": 30000, "BatteryPower": 14000,
                                           "SystemLoad": 8100], external: true) == nil)
        let settings = EnergySettings(custom: "Battery Power:\n powermode  1\nAC Power:\n powermode   0\n",
                                      capabilities: "lowpowermode\n highpowermode\n")
        precondition(settings.modes == [.battery: .saver, .adapter: .adaptive])
        precondition(settings.command(for: .init(source: .battery, mode: .adaptive)) == "/usr/bin/pmset -b powermode 0")
        precondition(settings.command(for: .init(source: .adapter, mode: .full)) == "/usr/bin/pmset -c powermode 2")
        precondition(settings.command(for: .init(source: .battery, mode: .saver)) == nil)
        let request = EnergySettings.Choice(source: .adapter, mode: .full)
        let saved = EnergySettings(custom: "Battery Power:\n powermode 1\nAC Power:\n powermode 2",
                                   capabilities: "highpowermode")
        var current = settings
        let confirmed = settings.applying(request, read: { current }) { command in
            precondition(command == "/usr/bin/pmset -c powermode 2")
            current = saved
            return true
        }
        precondition(confirmed.confirmed && confirmed.settings.modes[.battery] == .saver)
        let stale = settings.applying(request, read: { current }) { _ in fatalError("Stale approval") }
        precondition(!stale.confirmed)
        precondition(!settings.applying(request, read: { settings }, authorize: { _ in false }).confirmed)
        precondition(!settings.applying(request, read: { settings }, authorize: { _ in true }).confirmed)
        let legacy = EnergySettings(custom: "AC Power:\n lowpowermode 0\nUPS Power:\n powermode 2")
        precondition(legacy.options(for: .battery).isEmpty)
        precondition(legacy.command(for: .init(source: .adapter, mode: .full)) == nil)
        precondition(legacy.command(for: .init(source: .adapter, mode: .saver)) == "/usr/bin/pmset -c lowpowermode 1")
        precondition(EnergySettings(custom: "AC Power:\n powermode 0;bad").modes.isEmpty)
    }
}
