// Offline only. See Scripts/test_monitoring.sh for the compiler invocation.
import Foundation

private final class FakeController: FanControlling {
    var hasAutoAcknowledgement = true
    var isHelperConnected = true
    var isManualMode = false
    var activeProfileName = ""
    var targets: [Float] = []
    var releases = 0
    var deferReplies = false
    var replies: [(Bool) -> Void] = []
    func setFanMode(manual: Bool, fanIndex: Int, targetRPM: Float, completion: @escaping (Bool) -> Void) {
        precondition(manual)
        targets.append(targetRPM)
        let reply: (Bool) -> Void = { accepted in
            if accepted { self.isManualMode = true }
            completion(accepted)
        }
        if deferReplies { replies.append(reply) } else { reply(true) }
    }

    func setAutoMode(completion: @escaping (Bool) -> Void) {
        releases += 1
        isManualMode = false
        completion(true)
    }
}

private final class FakeSensorReader: SensorReadingProvider {
    var times: [TimeInterval] = []
    var delayNext = false
    var reply: (([String: Float]) -> Void)?

    func readSensors(completion: @escaping ([String: Float]) -> Void) {
        precondition(reply == nil, "Overlapping sensor requests")
        times.append(ProcessInfo.processInfo.systemUptime)
        if delayNext {
            delayNext = false
            reply = completion
            return
        }
        let preview = times.count == 2
        completion(["Tp09": preview ? 107 : 50, "FNum": 1, "F0Ac": Float(times.count), "F0Mx": 6000])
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
        testPolling()
        testPreferences()
        testDetector()
        testMacBaseline()
        testCachedTelemetry()
        testComponents()
        testAppEnergy()
        testSupplementalGPU()
        testProfiles()
        testRejectedManualControl()
        testHeatResponse()
        testBoostRamp()
        testRampReplies()
        testBoost()
        testBoostTimeouts()
        testFreshness()
        testEnergy()
        print("Adaptive, profiles, preferences, power flow and energy mode tests passed")
    }

    static func testPolling() {
        var clock = SensorCadence(start: 8)
        precondition(clock.nextDelay(at: 8, popupVisible: false) == 2)
        for i in 0...1 {
            let now = 8 + Double(i)
            precondition(!clock.takeControlPoll(at: now))
            precondition(clock.nextDelay(at: now, popupVisible: true) == 1)
        }
        precondition(clock.nextDelay(at: 9.75, popupVisible: false) == 0.25)
        precondition(clock.takeControlPoll(at: 10) && clock.controlDue == 12)
        precondition(clock.takeControlPoll(at: 100) && clock.controlDue == 102)

        // Run the production timer against a fake reader. Only the
        // intermediate reads are hot. They must not change the control loop.
        let sensors = SensorManager()
        let reader = FakeSensorReader()
        let engine = ProfileEngine()
        let controller = FakeController()
        let applier = ProfileApplier(sensorManager: sensors, profileEngine: engine, fanController: controller)
        applier.start()
        defer { applier.stop() }
        engine.switchProfile(.adaptive)
        engine.setBoostEnabled(true)
        let start = Date()
        var componentReads: [Bool] = []
        sensors.attach(fanController: reader, readFlow: { componentReads.append($0); return nil }, powerSource: { .ac })
        sensors.setUIUpdatesEnabled(true, popupVisible: true)
        sensors.setUIUpdatesEnabled(true, popupVisible: true)
        RunLoop.main.run(until: start.addingTimeInterval(1.75))
        precondition(reader.times.count == 2 && sensors.monitor.fan0 == 2)
        precondition(sensors.displayedCPU > 60 && sensors.cpuTemp == 50)
        precondition(sensors.history.samples.count == 1 && !sensors.adaptiveHeat.active)
        precondition(controller.targets.isEmpty && engine.boost == .armed)
        RunLoop.main.run(until: start.addingTimeInterval(2.25))
        precondition(reader.times.count == 3 && sensors.history.samples.count == 2)
        precondition(sensors.cpuTemp == 50 && controller.targets.isEmpty)
        // Settings remains visible. A late popup reply must be discarded.
        reader.delayNext = true
        RunLoop.main.run(until: start.addingTimeInterval(3.25))
        precondition(reader.times.count == 4 && reader.reply != nil)
        sensors.setUIUpdatesEnabled(true, popupVisible: false)
        reader.reply?(["Tp09": 115, "F0Ac": 9999])
        reader.reply = nil
        precondition(sensors.displayedCPU == 50 && sensors.monitor.fan0 == 3)
        RunLoop.main.run(until: start.addingTimeInterval(4.4))
        precondition(reader.times.count == 5 && sensors.monitor.fan0 == 5)
        sensors.setUIUpdatesEnabled(false)
        let revision = sensors.sensorRevision
        RunLoop.main.run(until: start.addingTimeInterval(6.4))
        precondition(reader.times.count == 6 && sensors.sensorRevision == revision)
        precondition(sensors.history.samples.count == 4 && controller.targets.isEmpty)
        // The costly component counters are for the open popup only.
        precondition(componentReads.first == true && componentReads.suffix(2) == [false, false])
        let offsets = reader.times.map { String(format: "%.2f", $0 - reader.times[0]) }
        print("Popup, Settings and background poll times in seconds", offsets)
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

        let manual = ProfileEngine(defaults: defaults)
        manual.switchProfile(.adaptive)
        precondition(manual.boost == .off)
        manual.setBoostEnabled(true)
        for other in [FanProfile.performance, .auto, .maximum] {
            manual.switchProfile(other)
            precondition(manual.boost == .off)
            manual.switchProfile(.adaptive)
            precondition(manual.boost == .armed)
        }
        manual.updateBoost(.active)
        manual.switchProfile(.adaptive)
        precondition(manual.boost == .active)
        manual.suspendBoostForSleep()
        precondition(manual.boost == .off)
        let restart = ProfileEngine(defaults: defaults)
        precondition(restart.boost == .off && restart.activeProfile == .auto)
        restart.applyRuleOverride(.adaptive)
        precondition(restart.boost == .off)
        restart.switchProfile(.adaptive)
        precondition(restart.boost == .armed)
        restart.updateBoost(.failed)
        restart.switchProfile(.auto)
        restart.switchProfile(.adaptive)
        precondition(restart.boost == .off)
        let recovered = ProfileEngine(defaults: defaults)
        recovered.switchProfile(.adaptive)
        precondition(recovered.boost == .off)
        recovered.setBoostEnabled(true)
        recovered.setBoostEnabled(false)
        recovered.switchProfile(.auto)
        recovered.switchProfile(.adaptive)
        precondition(recovered.boost == .off)
        print("Boost preference, manual return, rule, sleep, relaunch and failure tests passed")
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
        precondition(!work.detector.message(lowPower: true).contains("Performance"))
        precondition(work.detector.message(lowPower: false).contains("Performance"))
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
        print("Power trend tests passed for idle, bursts, flat heat, brightness and sustained work")
    }

    static func testMacBaseline() {
        let suite = "chill.tests.\(UUID())"
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        var detector = AdaptiveDetector(defaults: preferences)
        var time = Date(timeIntervalSince1970: 1_700_000_000)
        func poll(_ mW: Int, cpu: Float = 58, source: AdaptiveDetector.Source = .charging,
                  charge: Int = 30700, gap: Double = 2) {
            let telemetry = ["SystemPowerIn": mW + charge, "BatteryPower": charge, "SystemLoad": mW]
            let flow = PowerFlow(telemetry: telemetry, external: source != .battery)!
            let raw: [String: Float] = [SMCKey.fanCount: 2, SMCKey.fanActual0: 0, SMCKey.fanActual1: 0,
                                       SMCKey.cpuComplex: cpu, SMCKey.systemWatts: 26.9]
            time.addTimeInterval(gap)
            detector.record(MonitorSnapshot(raw), source: source, at: time, flow: flow)
        }
        poll(18900)
        precondition(detector.averageWatts == 18.9 && detector.baselineWatts == 10)
        precondition(detector.comparison?.contains("estimated") == true)
        for _ in 0..<100 { poll(18900) }
        precondition(detector.state == .elevated && !detector.hasLearnedBaseline)
        precondition(!detector.message(lowPower: false).contains("Performance"))

        // Charging power can move sharply even while the Mac idles.
        for i in 0..<45 { poll(7000, cpu: 41, charge: i.isMultiple(of: 2) ? 5000 : 42000) }
        precondition(detector.hasLearnedBaseline && detector.baselineWatts == 7)
        precondition(detector.state == .steady && detector.averageWatts == 7)
        for i in 1...22 { poll(31000, cpu: 41 + Float(i)) }
        precondition(detector.state == .sustained && detector.baselineWatts == 7)
        precondition(!detector.message(lowPower: true).contains("Performance"))
        detector = AdaptiveDetector(defaults: preferences)
        poll(25000)
        precondition(detector.hasLearnedBaseline && detector.baselineWatts == 7 && detector.state == .learning)
        for _ in 0..<45 { poll(25000) }
        precondition(detector.state == .elevated && detector.baselineWatts == 7)
        poll(5000, source: .battery)
        precondition(!detector.hasLearnedBaseline && detector.baselineWatts == 10)
        for _ in 0..<32 { poll(5000, source: .battery) }
        precondition(detector.baselineWatts == 5)
        poll(9000, source: .ac, charge: 0)
        precondition(detector.baselineWatts == 10 && !detector.hasLearnedBaseline)
        for _ in 0..<32 { poll(9000, source: .ac, charge: 0) }
        precondition(detector.baselineWatts == 9)
        poll(12000)
        precondition(detector.baselineWatts == 7 && detector.state == .learning)
        poll(12000, gap: 7)
        precondition(detector.baselineWatts == 7 && detector.state == .learning)
        let fallback = MonitorSnapshot([SMCKey.cpuComplex: 52, SMCKey.fanActual0: 0, SMCKey.fanActual1: 0,
                                        SMCKey.systemWatts: 22])
        detector.record(fallback, source: .charging, at: time.addingTimeInterval(1))
        precondition(detector.meter == .smc && detector.baselineWatts == nil)
        poll(12000)
        precondition(detector.baselineWatts == 7)
        poll(12000, gap: 31 * 86400)
        precondition(!detector.hasLearnedBaseline && detector.baselineWatts == 10)
        for _ in 0..<60 { poll(12000, cpu: 80) }
        precondition(!detector.hasLearnedBaseline)
        detector.record(MonitorSnapshot(), source: .battery, at: time,
                        flow: PowerFlow(telemetry: ["SystemLoad": 30000], external: false))
        precondition(detector.state == .unavailable && detector.comparison == nil)
        print("Mac power replay passed for startup under load, charging, quiet learning, relaunch, source changes and expiry")
    }

    static func testCachedTelemetry() {
        let manager = SensorManager()
        var time = Date(timeIntervalSince1970: 1_700_000_000)
        func poll(_ counter: UInt64, _ load: Int, cpu: Float = 42) {
            let raw: [String: Float] = [SMCKey.cpuComplex: cpu, SMCKey.fanActual0: 0]
            let flow = PowerFlow(telemetry: ["SystemLoad": load, "SystemLoadAccumulatorCount": counter],
                                 external: false)!
            time.addTimeInterval(2)
            manager.recordMonitoring(raw, source: .battery, at: time, flow: flow)
            precondition(manager.powerFlow?.system == Double(load) / 1000)
        }
        for _ in 0..<50 { poll(1, 6000) }
        precondition(!manager.adaptive.hasLearnedBaseline)
        for _ in 0..<30 { poll(2, 6000) }
        precondition(!manager.adaptive.hasLearnedBaseline)
        poll(3, 6000)
        precondition(manager.adaptive.baselineWatts == 6)
        for i in 0..<30 { poll(4, 32000, cpu: 42 + Float(i)) }
        precondition(manager.adaptive.state == .steady)
        poll(5, 32000, cpu: 72)
        precondition(manager.adaptive.state == .sustained)
        manager.didWake()
        precondition(manager.powerFlow == nil && manager.adaptive.state == .unavailable)
        let flow = PowerFlow(telemetry: ["SystemLoad": 25000], external: false)
        manager.recordMonitoring([SMCKey.cpuComplex: 62, SMCKey.fanActual0: 0],
                                 source: .charging, at: time, flow: flow)
        precondition(manager.adaptive.state == .unavailable)
    }

    static func testComponents() {
        precondition(ComponentEnergy.joules(1000, unit: "mJ") == 1)
        precondition(ComponentEnergy.joules(1000000, unit: "uJ") == 1)
        precondition(ComponentEnergy.joules(1000000000, unit: "nJ") == 1)
        precondition(ComponentEnergy.joules(-1, unit: "mJ") == nil)
        precondition(ComponentEnergy.joules(20, unit: "watts") == nil)
        let before = ComponentEnergy(uptime: 100, cpu: 70, gpu: 10)
        let fast = ComponentEnergy(uptime: 100.5, cpu: 71, gpu: 10.5)
        precondition(fast.estimate(since: before, system: 9) == .init(cpu: 2, gpu: 1, other: 6))
        let now = ComponentEnergy(uptime: 102, cpu: 80, gpu: 12)
        precondition(now.estimate(since: before, system: 19) == .init(cpu: 5, gpu: 1, other: 13))
        precondition(now.estimate(since: before, system: 5) == nil)
        precondition(now.estimate(since: before, system: .nan) == nil)
        precondition(now.estimate(since: now, system: 30) == nil)
        let flat = ComponentEnergy(uptime: 102, cpu: 70, gpu: 12)
        precondition(flat.estimate(since: before, system: 20) == .init(cpu: nil, gpu: 1, other: 19))
        let reset = ComponentEnergy(uptime: 102, cpu: 1, gpu: nil)
        precondition(reset.estimate(since: before, system: 20) == nil)
        let stale = ComponentEnergy(uptime: 106, cpu: 90, gpu: 12)
        precondition(stale.estimate(since: before, system: 20) == nil)

        var history = ComponentHistory()
        let date = Date()
        let flow = PowerFlow(telemetry: ["SystemLoad": 19000], external: false, updatedAt: date)!
        precondition(history.sample(flow, at: date) { before }.snapshot == flow)
        let matched = history.sample(flow, at: date.addingTimeInterval(2)) { now }.snapshot
        precondition(matched?.components?.other == 13)
        let reused = history.sample(flow, at: date.addingTimeInterval(30)) { nil }.snapshot
        precondition(reused == matched)
        let old = history.sample(flow, at: date.addingTimeInterval(91)) { nil }.snapshot
        precondition(old == nil)
        let missed = history.sample(flow, at: date.addingTimeInterval(30)) { nil }.snapshot
        precondition(missed == flow)
        let ac = PowerFlow(telemetry: ["SystemPowerIn": 22000, "BatteryPower": 3000, "SystemLoad": 19000],
                           external: true, updatedAt: date)!
        precondition(history.sample(flow, at: date) { before }.snapshot == flow)
        precondition(history.sample(ac, at: date.addingTimeInterval(2)) { now }.snapshot == ac)
    }

    static func testAppEnergy() {
        typealias App = AppEnergy.Application
        typealias Counter = AppEnergy.Counter
        let url = URL(fileURLWithPath: "/Applications/Editor.app")
        let apps = [
            App(pid: 1, bundleID: "editor", bundleURL: url, regular: true, launched: nil),
            App(pid: 4, bundleID: "browser", bundleURL: nil, regular: true, launched: nil),
            App(pid: 9, bundleID: "editor", bundleURL: url, regular: true, launched: nil),
            App(pid: 10, bundleID: "helper", bundleURL: url.appendingPathComponent("Contents/Helpers/Other.app"),
                regular: false, launched: nil),
            App(pid: 11, bundleID: "editor.helper", bundleURL: URL(fileURLWithPath: "/Applications/Editor.app2"),
                regular: false, launched: nil)
        ]
        let roots = AppEnergy.roots(apps.reversed())
        precondition(roots == [1: 1, 4: 4, 9: 1, 10: 1])
        let parents: [pid_t: pid_t] = [1: 0, 2: 1, 3: 2, 4: 3, 5: 4, 6: 7, 7: 6, 8: 0, 12: 10]
        precondition(AppEnergy.owners(parents: parents, roots: roots) ==
                     [1: 1, 2: 1, 3: 1, 4: 4, 5: 4, 9: 1, 10: 1, 12: 1])
        var monitor = AppEnergy()
        var now = Date(timeIntervalSince1970: 1_700_000_000)
        func counters(_ tick: UInt64, _ start: UInt64 = 1) -> [pid_t: Counter] {
            [1: Counter(app: 1, start: start, nanojoules: tick * 1_000_000_000),
             2: Counter(app: 1, start: 2, nanojoules: tick * 2_000_000_000),
             4: Counter(app: 4, start: 4, nanojoules: tick * 500_000_000)]
        }
        func poll(_ readings: [pid_t: Counter], gap: Double = 2) -> AppEnergy.State {
            now.addTimeInterval(gap)
            return monitor.record(readings, at: now)
        }
        precondition(poll([:]) == .unavailable)
        precondition(poll(counters(1)) == .measuring)
        precondition(poll(counters(2)) == .ready([.init(id: 1, watts: 1.5), .init(id: 4, watts: 0.25)]))
        precondition(poll(counters(3, 9)) == .ready([.init(id: 4, watts: 0.25)])) // owner PID reused
        precondition(poll(counters(4, 9), gap: 10) == .measuring)
        precondition(poll(counters(1, 9)) == .measuring) // reset
        precondition(poll(counters(1, 9)) == .ready([])) // valid, idle
        func many(_ tick: UInt64) -> [pid_t: Counter] {
            var result: [pid_t: Counter] = [:]
            for pid: pid_t in 20...26 {
                result[pid] = Counter(app: pid, start: 1, nanojoules: UInt64(min(pid - 19, 6)) * tick * 2_000_000_000)
            }
            return result
        }
        _ = poll(many(1))
        precondition(poll(many(2)) == .ready([.init(id: 25, watts: 6), .init(id: 26, watts: 6),
            .init(id: 24, watts: 5), .init(id: 23, watts: 4), .init(id: 22, watts: 3)]))
        precondition(AppEnergy.Reading(id: 1, watts: 0.002).formatted == "<0.01 W")
        let launch = now.addingTimeInterval(-90)
        func helper(_ tick: UInt64, launched: Date) -> [pid_t: Counter] {
            [2: Counter(app: 1, start: 2, nanojoules: tick * 250_000_000, ownerLaunch: launched)]
        }
        _ = poll(helper(1, launched: launch))
        precondition(poll(helper(2, launched: launch), gap: 0.5) == .ready([.init(id: 1, watts: 0.5)]))
        precondition(poll(helper(3, launched: now), gap: 0.5) == .measuring)
        var popup = AppEnergy()
        for tick in 0...12 {
            now.addTimeInterval(0.5)
            let counter = Counter(app: 1, start: 1, nanojoules: UInt64(tick + 1) * 1_000_000_000)
            let state = popup.record([1: counter], at: now)
            precondition(state == (tick == 0 ? .measuring : .ready([.init(id: 1, watts: 2)])))
        }
        precondition(popup.record(counters(12), at: now.addingTimeInterval(6)) == .measuring)
        precondition(popup.record([:], at: now.addingTimeInterval(6.5)) == .unavailable)
        // A new app's first half-second must not be averaged over the older
        // app's two seconds. A gap resets its window, a measured zero does not.
        monitor = AppEnergy()
        func worker(_ tick: UInt64?) -> AppEnergy.State {
            var readings = [pid_t(1): counters(1)[1]!]
            if let tick {
                readings[5] = Counter(app: 5, start: 5, nanojoules: tick * 1_000_000_000)
            }
            return poll(readings, gap: 0.5)
        }
        for _ in 0..<4 { _ = worker(nil) }
        precondition(worker(1) == .ready([]))
        precondition(worker(3) == .ready([.init(id: 5, watts: 4)]))
        precondition(worker(3) == .ready([.init(id: 5, watts: 2)]))
        precondition(worker(nil) == .ready([]))
        precondition(worker(6) == .ready([]))
        precondition(worker(9) == .ready([.init(id: 5, watts: 6)]))
        // A short-lived worker contributes while in the window, then expires.
        monitor = AppEnergy()
        _ = poll(counters(1))
        _ = poll(counters(2), gap: 0.5)
        let idle = [pid_t(1): counters(2)[1]!]
        precondition(poll(idle, gap: 0.5) == .ready([.init(id: 1, watts: 3)]))
        precondition(poll(idle, gap: 2) == .ready([]))
        print("Top apps passed for grouping, missing parents, low power, idle, short jobs, PID reuse and ranking")
    }

    static func testSupplementalGPU() {
        let sensors = SensorManager()
        let engine = ProfileEngine()
        let controller = FakeController()
        let applier = ProfileApplier(sensorManager: sensors, profileEngine: engine, fanController: controller)
        applier.start()
        defer { applier.stop() }
        engine.switchProfile(.adaptive)
        engine.setBoostEnabled(true)
        let now = Date()
        let data: [String: Float] = ["Tg0j": 105, "Tp09": 39, "FNum": 2, "F0Ac": 0, "F1Ac": 0,
                                     "F0Mx": 7826, "F1Mx": 7826, "Ts0P": 31, "TB1T": 30]
        sensors.cpuTemp = 39
        sensors.keyboardTemp = 31
        for i in 0...3 {
            sensors.recordMonitoring(data, source: .ac, at: now.addingTimeInterval(Double(i * 2)))
            NotificationCenter.default.post(name: .chillSensorReadingsDidUpdate, object: sensors)
        }
        precondition(sensors.displayedGPU == 105 && sensors.monitor.temperatures.count == 4)
        precondition(sensors.monitor.gpu == nil && sensors.currentReading().gpuTemp == 0)
        precondition(!sensors.adaptiveHeat.active && controller.targets.isEmpty && engine.boost == .armed)
        precondition(sensors.history.samples.last?.values[.gpu] == 105)
        precondition(sensors.curveTemperature(for: "Tg05") == 0)
        precondition(sensors.curveTemperature(for: "Ts0P") == 31)
        precondition(sensors.curveTemperature(for: "Tp09") == 39)
        sensors.recordMonitoring(["Tg0j": .nan], source: .ac, at: now.addingTimeInterval(8))
        precondition(sensors.displayedGPU == 0 && sensors.history.samples.last?.values[.gpu] == nil)
        precondition(sensors.curveTemperature(for: "Tp09") == 0)
        let legacy = MonitorSnapshot(["Tg05": 60, "Tg0j": 120])
        precondition(legacy.gpu == 60 && legacy.displayGPU == 60 && legacy.supplementalGPU == nil)
        print("Supplemental GPU history, unavailability, curve input and boost isolation passed")
    }

    static func testProfiles() {
        var full = FanProfile.maximum
        precondition(full.suggestedPoint?.tempCelsius == 104 && full.suggestedPoint?.rpmPercent == 1)
        full.curve = (25...105).map { TempCurvePoint(temp: Float($0), rpmPercent: 1) }
        precondition(full.suggestedPoint == nil)
        full.curve = [TempCurvePoint(temp: 25, rpmPercent: 0.2), TempCurvePoint(temp: 105, rpmPercent: 1)]
        precondition(abs(full.suggestedPoint!.rpmPercent - 0.99) < 0.001)
        precondition(PowerMonitor.percentage(current: 0, maximum: 100) == 0)
        precondition(PowerMonitor.percentage(current: 45, maximum: 90) == 50)
        precondition(PowerMonitor.percentage(current: 101, maximum: 100) == nil)
        precondition(PowerMonitor.percentage(current: 40, maximum: 0) == nil)
        precondition(PowerMonitor.chargeTime(minutes: 129) == "2h 9m until fully charged")
        precondition(PowerMonitor.chargeTime(minutes: 120) == "2h until fully charged")
        precondition(PowerMonitor.chargeTime(minutes: 45) == "45m until fully charged")
        for unknown in [nil, -1, 0] { precondition(PowerMonitor.chargeTime(minutes: unknown) == nil) }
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

    static func testRejectedManualControl() {
        let engine = ProfileEngine()
        let controller = FakeController()
        let sensors = SensorManager()
        sensors.cpuTemp = 50
        sensors.fanCount = 2
        let apply = ProfileApplier(sensorManager: sensors, profileEngine: engine, fanController: controller)
        apply.start()
        defer { apply.stop() }
        controller.deferReplies = true
        engine.switchProfile(.performance)
        precondition(controller.replies.count == 2)
        controller.replies.removeFirst()(true)
        controller.replies.removeFirst()(false)
        precondition(engine.activeProfile == .auto && engine.manualFailure?.contains("Fan 1") == true)
        precondition(controller.releases == 2)
        NotificationCenter.default.post(name: .chillSensorReadingsDidUpdate, object: sensors)
        precondition(controller.targets.count == 2)
        engine.switchProfile(.chill4)
        engine.switchProfile(.adaptive)
        controller.replies.removeFirst()(false)
        controller.replies.removeFirst()(true)
        precondition(engine.activeProfile.isAdaptive && engine.manualFailure == nil)
        precondition(controller.releases == 3)
        engine.switchProfile(.maximum)
        controller.replies.removeFirst()(false)
        precondition(engine.activeProfile == .auto && controller.releases == 4)
        controller.replies.removeFirst()(true)
        precondition(engine.activeProfile == .auto && controller.releases == 4)
        print("Manual rejection returns to Stock, ignores stale replies and never retries on a new poll")
    }

    static func testHeatResponse() {
        let sensors = SensorManager()
        var now = Date(timeIntervalSince1970: 0)
        func sample(_ cpu: Float?, _ gpu: Float? = nil, gap: Double = 2) -> Bool {
            var raw: [String: Float] = [:]
            raw[SMCKey.cpuComplex] = cpu
            raw[SMCKey.gpuDie] = gpu
            now.addTimeInterval(gap)
            sensors.recordMonitoring(raw, source: .unknown, at: now)
            return sensors.adaptiveHeat.active
        }
        precondition(!sample(94) && !sample(70))
        precondition(!sample(85) && !sample(85) && sample(85))
        precondition(sensors.adaptive.state == .unavailable) // No wattage needed
        for _ in 0..<10 { precondition(sample(77)) }
        precondition(sample(78) && sample(77)) // cool period interrupted
        for _ in 0..<9 { precondition(sample(77)) }
        precondition(!sample(77))
        precondition(sample(95))
        for _ in 0...22 { precondition(sample(80)) }
        precondition(!sample(80)) // warm plateau ends the boost too
        precondition(!sample(81) && !sample(81) && !sample(80))
        precondition(!sample(81) && !sample(81) && sample(81))
        precondition(sample(107, 98))
        precondition(!sample(.nan, 126))
        precondition(sample(55, 95))
        precondition(!sample(85, gap: 6))
        precondition(!sample(85, gap: 0) && !sample(85))
        precondition(sample(85))
        sensors.didWake()
        precondition(!sensors.adaptiveHeat.active && !sample(nil, nil))
        precondition(sample(nil, 100)) // advice even without CPU
        precondition(!sample(65, gap: -1))
    }

    static func testBoostRamp() {
        let sensors = SensorManager()
        let engine = ProfileEngine()
        let controller = FakeController()
        let applier = ProfileApplier(sensorManager: sensors, profileEngine: engine, fanController: controller)
        applier.start()
        defer { applier.stop() }
        engine.switchProfile(.adaptive)
        engine.setBoostEnabled(true)
        var now = Date(timeIntervalSince1970: 0)
        func poll(_ cpu: Float, gpu: Float = 55, speed: Float = 2400) {
            now.addTimeInterval(2)
            sensors.recordMonitoring(["FNum": 1, "F0Mx": 6000, "F0Ac": speed, "Tp09": cpu, "Tg05": gpu],
                                     source: .unknown, at: now)
            NotificationCenter.default.post(name: .chillSensorReadingsDidUpdate, object: sensors)
        }
        poll(85)
        poll(85)
        precondition(controller.targets.isEmpty)
        poll(85)
        poll(85)
        poll(85)
        precondition(controller.targets == [2700, 3000, 3300])
        for cpu: Float in [85, 86, 84, 85, 84, 86, 85] { poll(cpu) }
        precondition(controller.targets.count == 3) // no hunting near the trigger
        poll(90)
        poll(90)
        precondition(controller.targets.suffix(2) == [3900, 4500])
        poll(90, gpu: 95)
        precondition(controller.targets.last == 6000)
        poll(85)
        poll(85)
        poll(85)
        precondition(controller.targets.last == 6000)
        poll(85)
        precondition(controller.targets.last == 5760)
        poll(107)
        precondition(controller.targets.last == 6000)
        for _ in 0...10 { poll(74) }
        precondition(engine.boost == .armed && controller.releases == 2)
        // A new session starts at the new tachometer speed, not a stale maximum.
        for _ in 0..<3 { poll(85, speed: 4200) }
        precondition(controller.targets.last == 4500)
        engine.setBoostEnabled(false)
        precondition(controller.releases == 3)

        let pair = MonitorSnapshot(["FNum": 2, "F0Mx": 7200, "F1Mx": 6000, "F0Ac": 0, "F1Ac": 5100])
        var ramp = AdaptiveBoostRamp(snapshot: pair)!
        ramp.advance(temperature: 85, at: now)
        precondition(ramp.targets == [2880, 5400])
        for temperature: Float in [88, 90, 92, 94, 95, 91, 85, 79, 72, 70, 69, 66] {
            now.addTimeInterval(2)
            ramp.advance(temperature: temperature, at: now)
            precondition((2880...7200).contains(ramp.targets[0]))
            precondition((5100...6000).contains(ramp.targets[1]))
            if temperature == 95 { precondition(ramp.targets == [7200, 6000]) }
        }
        precondition(AdaptiveBoostRamp(snapshot: MonitorSnapshot(["FNum": 1, "F0Ac": 0])) == nil)
        var nearLimit = AdaptiveBoostRamp(snapshot: MonitorSnapshot([
            "FNum": 1, "F0Mx": 6000.75, "F0Ac": 6000.6
        ]))!
        nearLimit.advance(temperature: 85, at: now)
        precondition(nearLimit.targets == [6000.75])
        var early = AdaptiveBoostRamp(snapshot: MonitorSnapshot([
            "FNum": 1, "F0Mx": 6000, "F0Ac": 0
        ]))!
        early.advance(temperature: 81, at: now)
        precondition(early.targets == [2400])
        early.advance(temperature: 81, at: now.addingTimeInterval(2))
        precondition(abs(early.targets[0] - 2700) < 0.01)
        early.advance(temperature: 95, at: now.addingTimeInterval(4))
        precondition(early.targets == [6000])
        print("Auto Boost ramp passed for sustained heat, jitter, spikes, cooldown, restart and unequal fan limits")
    }

    static func testRampReplies() {
        let sensors = SensorManager()
        let engine = ProfileEngine()
        let controller = FakeController()
        let applier = ProfileApplier(sensorManager: sensors, profileEngine: engine, fanController: controller)
        applier.start()
        defer { applier.stop() }
        engine.switchProfile(.adaptive)
        engine.setBoostEnabled(true)
        var now = Date(timeIntervalSince1970: 0)
        func poll(_ cpu: Float) {
            now.addTimeInterval(2)
            sensors.recordMonitoring(["FNum": 2, "F0Mx": 6000, "F1Mx": 8000, "F0Ac": 2400, "F1Ac": 3200,
                                      "Tp09": cpu], source: .unknown, at: now)
            NotificationCenter.default.post(name: .chillSensorReadingsDidUpdate, object: sensors)
        }
        for _ in 0..<3 { poll(85) }
        controller.deferReplies = true
        poll(85)
        poll(90)
        precondition(controller.targets == [2700, 3600, 3000, 4000])
        poll(95) // urgent targets go through even if the previous replies are late
        poll(95)
        precondition(controller.targets == [2700, 3600, 3000, 4000, 6000, 8000])
        controller.replies.removeLast()(true)
        controller.replies.removeFirst()(false)
        // It worked before, so it stays armed and waits before trying again.
        precondition(engine.boost == .armed && controller.releases == 2)
        controller.replies.forEach { $0(true) }
        poll(107)
        precondition(controller.targets.count == 6 && engine.boost == .armed)
    }

    static func testBoost() {
        let sensors = SensorManager()
        let engine = ProfileEngine()
        let controller = FakeController()
        let applier = ProfileApplier(sensorManager: sensors, profileEngine: engine, fanController: controller)
        applier.start()
        let hot: [String: Float] = ["Tp09": 107, "Tg05": 98, "FNum": 2, "F0Ac": 4100,
                                    "F1Ac": 4428, "F0Mx": 7200, "F1Mx": 6800]
        var now = Date(timeIntervalSince1970: 0)
        func poll(_ raw: [String: Float]) {
            now.addTimeInterval(2)
            sensors.recordMonitoring(raw, source: .unknown, at: now)
            NotificationCenter.default.post(name: .chillSensorReadingsDidUpdate, object: sensors)
        }
        poll(hot)
        engine.switchProfile(.adaptive)
        poll(hot)
        precondition(controller.targets.isEmpty && controller.releases == 1)
        engine.setBoostEnabled(true)
        precondition(controller.targets.isEmpty) // wait for a fresh poll
        for key in ["FNum", "F0Ac", "F1Ac", "F0Mx", "F1Mx", "Tp09"] {
            var missing = hot
            missing[key] = nil
            poll(missing)
        }
        for (key, value): (String, Float) in [("FNum", 0), ("FNum", 1), ("FNum", 3), ("FNum", 1.5),
                                              ("F0Mx", .nan), ("F1Mx", 0), ("F0Ac", -1), ("F1Ac", 9000)] {
            var invalid = hot
            invalid[key] = value
            poll(invalid)
        }
        controller.hasAutoAcknowledgement = false
        poll(hot)
        controller.hasAutoAcknowledgement = true
        precondition(controller.targets.isEmpty)
        poll(hot)
        poll(hot)
        precondition(controller.targets == [7200, 6800] && engine.boost == .active)
        var cool = hot
        cool["Tp09"] = 65
        cool["Tg05"] = 66
        for _ in 0..<10 { poll(cool) }
        precondition(controller.releases == 1)
        poll(cool)
        precondition(engine.boost == .armed && controller.releases == 2)
        precondition(controller.targets.count > 2 && controller.targets.last! < 6800)
        controller.targets.removeAll() // start counting again after the cooldown steps
        var gpu = cool
        gpu["Tg05"] = 96
        poll(gpu)
        gpu["Tg05"] = nil
        poll(gpu)
        precondition(engine.boost == .failed && controller.releases == 3)
        precondition(engine.lastBoostFailure?.reason == "GPU temperature unavailable")
        poll(hot)
        precondition(controller.targets == [7200, 6800]) // no retry after dropout
        engine.setBoostEnabled(true)
        poll(hot)
        engine.setBoostEnabled(false)
        precondition(engine.boost == .off && controller.releases == 4)
        controller.deferReplies = true
        engine.setBoostEnabled(true)
        poll(hot)
        precondition(engine.boost == .starting)
        controller.replies.removeFirst()(false)
        precondition(engine.boost == .failed && controller.releases == 5)
        precondition(engine.lastBoostFailure?.reason == "Fan 0 command failed")
        controller.replies.removeFirst()(true)
        poll(hot)
        precondition(controller.targets.count == 6 && engine.boost == .failed)
        engine.setBoostEnabled(true)
        poll(hot)
        engine.switchProfile(.auto)
        controller.replies.forEach { $0(true) }
        poll(hot)
        precondition(engine.boost == .off && controller.releases == 6 && controller.targets.count == 8)
        controller.deferReplies = false
        engine.switchProfile(.adaptive)
        precondition(engine.boost == .armed && controller.targets.count == 8)
        controller.hasAutoAcknowledgement = false
        poll(hot)
        precondition(controller.targets.count == 8)
        controller.hasAutoAcknowledgement = true
        poll(["Tp09": 99, "FNum": 1, "F0Ac": 0, "F0Mx": 5600])
        precondition(controller.targets.last == 5600 && engine.boost == .active)
        func enableAgain() {
            engine.setBoostEnabled(false)
            engine.setBoostEnabled(true)
        }
        sensors.didWake()
        precondition(engine.boost == .armed && controller.releases == 7)
        enableAgain()
        poll(hot)
        controller.isHelperConnected = false
        poll(hot)
        precondition(engine.boost == .armed && controller.releases == 8)
        precondition(engine.lastBoostFailure?.reason == "Helper disconnected")
        controller.isHelperConnected = true
        enableAgain()
        poll(hot)
        var changed = hot
        changed["F1Mx"] = 7000
        poll(changed)
        precondition(controller.releases == 9 && engine.boost == .failed)
        precondition(engine.lastBoostFailure?.reason == "Fan limits changed")
        engine.setBoostEnabled(true)
        poll(hot)
        sensors.invalidateMonitoring(at: now)
        precondition(controller.releases == 10 && engine.boost == .armed)
        precondition(engine.lastBoostFailure?.reason == "Sensor readings lost or stale")
        enableAgain()
        for _ in 0..<2 { poll(["Tp09": 86, "FNum": 1, "F0Ac": 0, "F0Mx": 5600]) }
        precondition(engine.boost == .armed)
        poll(["Tp09": 86, "FNum": 1, "F0Ac": 0, "F0Mx": 5600])
        precondition(engine.boost == .active)
        applier.stop()
        precondition(controller.releases == 11)
        print("Adaptive heat and opt-in boost tests passed using a fake controller")
    }

    static func testBoostTimeouts() {
        // Let the real main-queue deadlines run. No sensor timers or XPC.
        let stalled = FakeController(), silent = FakeController()
        silent.deferReplies = true
        let appliers = [stalled, silent].map { controller in
            let sensors = SensorManager()
            let engine = ProfileEngine()
            let applier = ProfileApplier(sensorManager: sensors, profileEngine: engine, fanController: controller,
                                         commandLimit: 9)
            applier.start()
            engine.switchProfile(.adaptive)
            engine.setBoostEnabled(true)
            sensors.recordMonitoring(["Tp09": 107, "FNum": 1, "F0Ac": 0, "F0Mx": 6000],
                                     source: .unknown, at: Date())
            NotificationCenter.default.post(name: .chillSensorReadingsDidUpdate, object: sensors)
            precondition(engine.boost == (controller.deferReplies ? .starting : .active))
            return (applier, engine)
        }
        let manual = FakeController(), manualEngine = ProfileEngine(), manualSensors = SensorManager()
        manual.deferReplies = true
        manualSensors.cpuTemp = 50
        manualSensors.fanCount = 2
        let apply = ProfileApplier(sensorManager: manualSensors, profileEngine: manualEngine, fanController: manual,
                                   commandLimit: 9)
        apply.start()
        manualEngine.switchProfile(.maximum)
        manual.replies.removeFirst()(true)
        RunLoop.main.run(until: Date().addingTimeInterval(6.5))
        // Polls may be six seconds apart. A command gets longer.
        precondition(ChillConstants.fanCommandDeadline > 22)
        precondition(appliers[0].1.boost == .armed && appliers[1].1.boost == .starting)
        precondition(manualEngine.activeProfile == .maximum)
        RunLoop.main.run(until: Date().addingTimeInterval(3.5))
        precondition(manualEngine.activeProfile == .auto && manual.releases == 2)
        precondition(manualEngine.manualFailure?.contains("timed out") == true)
        manual.replies.removeFirst()(true)
        precondition(manualEngine.activeProfile == .auto && manual.releases == 2)
        apply.stop()
        silent.replies.removeFirst()(true)
        precondition(appliers[0].1.boost == .armed && appliers[1].1.boost == .failed)
        appliers.forEach { $0.0.stop() }
        precondition(stalled.releases == 2 && silent.releases == 2)
        precondition(appliers[0].1.lastBoostFailure?.reason == "Sensor poll timed out")
        precondition(appliers[1].1.lastBoostFailure?.reason == "Fan command timed out")
        print("Boost released on stalled polling and missing command acknowledgement")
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
        precondition(manager.monitor.cpu == nil && manager.adaptive.state == .unavailable)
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
        precondition(settings.arguments(for: .init(source: .battery, mode: .adaptive)) == ["-b", "powermode", "0"])
        let request = EnergySettings.Choice(source: .adapter, mode: .full)
        let saved = EnergySettings(custom: "Battery Power:\n powermode 1\nAC Power:\n powermode 2",
                                   capabilities: "highpowermode")
        var current = settings
        precondition(EnergySettings.change(to: request, read: { current }) { arguments in
            precondition(arguments == ["-c", "powermode", "2"])
            current = saved
            return true
        })
        precondition(current.modes[.battery] == .saver)
        // Already saved needs no write. A failed or unverified write is never success.
        precondition(EnergySettings.change(to: request, read: { current }) { _ in fatalError("Unneeded write") })
        precondition(!EnergySettings.change(to: request, read: { settings }) { _ in false })
        precondition(!EnergySettings.change(to: request, read: { settings }) { _ in true })
        precondition(!EnergySettings.change(to: request, read: { EnergySettings() }) { _ in fatalError("Unsupported") })
        let legacy = EnergySettings(custom: "AC Power:\n lowpowermode 0\nUPS Power:\n powermode 2")
        precondition(legacy.options(for: .battery).isEmpty)
        precondition(legacy.displayModes(for: .battery).isEmpty)
        precondition(legacy.displayModes(for: .adapter).map(\.shortName) == ["Low", "Auto"])
        precondition(settings.displayModes(for: .adapter).map(\.shortName) == ["Low", "Auto", "High"])
        let missingCap = EnergySettings(custom: "AC Power:\n powermode 2")
        precondition(missingCap.displayModes(for: .adapter).last == .full)
        precondition(!missingCap.options(for: .adapter).contains(.full))
        precondition(legacy.arguments(for: .init(source: .adapter, mode: .full)) == nil)
        precondition(legacy.arguments(for: .init(source: .adapter, mode: .saver)) == ["-c", "lowpowermode", "1"])
        precondition(EnergySettings(custom: "AC Power:\n powermode 0;bad").modes.isEmpty)
    }
}
