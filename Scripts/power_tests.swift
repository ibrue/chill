import Foundation

/// Pure counter and battery fixtures. No IOReport subscription or SMC connection.
@main
struct PowerTests {
    static func main() {
        typealias Sample = ComponentEnergy
        // Full report IDs per driver. Unknown drivers and other versions get none.
        let driver = "com.apple.driver.AppleT60"
        for (chip, ids) in [("41", [0x10_263cf1f0, 0x19_22e4cf59, 0x18_7849fb5c, 0x1a_fe932624, 0x1b_8fc8575c, 0x09_f70848a3]),
                            ("50", [0x10_d3ab60bb, 0x19_27cd4ce5, 0x18_8c0f1c59, 0x1a_f3c81737, 0x1b_3d89affa, 0x09_958cfda5])]
            as [(String, [UInt64])] {
            let bundle = driver + chip + "CLPC"
            let expected = Dictionary(uniqueKeysWithValues: zip(ids, ComponentMeter.Rail.allCases))
            precondition(ComponentMeter.reports(bundle: bundle, major: 27) == expected)
            for (name, major) in [(bundle, 26), (bundle, 28), (bundle + "2", 27), (String(bundle.dropFirst(17)), 27)] {
                precondition(ComponentMeter.reports(bundle: name, major: major) == nil)
            }
        }
        let zero = Sample(uptime: 100, cpu: 600, gpu: 70,
                          chip: .init(cpu: 100, gpu: 20, memory: 10, controller: 20, neural: 5, package: 200))
        func reading(_ time: Double, cpu: Double = 108, package: Double = 216,
                     watts: Double? = 24, backlight: Double? = 3) -> Sample {
            Sample(uptime: time, cpu: 600, gpu: 71,
                   chip: .init(cpu: cpu, gpu: 22, memory: 11, controller: 22, neural: 6, package: package),
                   systemEstimate: watts, backlight: backlight)
        }
        let one = reading(101)
        // The named CPU is stalled. The second provider independently
        // measures a complete interval, including the GPU exactly once.
        let chip = one.chipEstimate(since: zero)!
        precondition(chip.total == 16 && chip.chipOnly && chip.remainder == nil && chip.backlight == nil)
        let live = one.liveEstimate(since: zero)!
        let full = one.estimate(since: zero, system: 28)!
        for split in [live, full] {
            precondition(split.cpu == 8 && split.gpu == 2 && split.memory == 1)
            precondition(split.controller == 2 && split.neural == 1 && split.chipRemainder == 2)
            precondition(split.backlight == 3 && !split.chipOnly)
            let components = [split.cpu, split.gpu, split.memory, split.controller, split.neural,
                              split.chipRemainder, split.backlight, split.remainder]
            precondition(components.compactMap { $0 }.reduce(0, +) == split.total)
        }
        // The diagnostic tells a frozen counter from a missing one.
        precondition(one.report(since: zero) == [
            "macOS counters • CPU not moving, GPU 1.00 W, DRAM missing, DCS missing, ANE missing",
            "Chip counters • Package 16.00 W, CPU 8.00 W, GPU 2.00 W, DRAM 1.00 W, DCS 2.00 W, ANE 1.00 W",
            "SMC • Mac 24.00 W, backlight 3.00 W", "Graph • live Mac 24.00 W, 5 parts"
        ])
        let bare = Sample(uptime: 100, cpu: 5, gpu: nil)
        precondition(Sample(uptime: 101, cpu: 5, gpu: nil).report(since: bare).suffix(3) == [
            "Chip counters • missing", "SMC • Mac missing, backlight missing", "Graph • no live split"
        ])
        // Five named draws in a fixed order. The smallest joins the remainders.
        let ranked = Sample.Split(cpu: 3.87, gpu: 1.45, other: 20.19, memory: 0.91, controller: 2.37,
                                  neural: 0.99, chipRemainder: 2.09, backlight: 7.05)
        let top = ranked.topDraws()
        precondition(top.draws.map(\.component) == [.cpu, .gpu, .controller, .neural, .backlight])
        precondition(abs(top.rest - 9.78) < 1e-9)
        precondition(ranked.topDraws(2).draws.map(\.component) == [.cpu, .backlight])
        for split in [live, full, chip, ranked] {
            let (draws, rest) = split.topDraws()
            precondition(draws.count == 5 && abs(draws.reduce(rest) { $0 + $1.watts } - split.total) < 1e-9)
        }
        let sparse = Sample.Split(cpu: nil, gpu: 1, other: 13, backlight: 0).topDraws()
        precondition(sparse.draws.map(\.component) == [.gpu] && sparse.rest == 13)
        precondition(full.total == 28 && full.other == 18 && full.remainder == 9)
        precondition(live.total == 24 && live.remainder == 5)
        precondition(reading(100.5).chipEstimate(since: zero)?.total == 32)
        precondition(reading(102).chipEstimate(since: zero)?.total == 8)
        precondition(reading(101, watts: 12).liveEstimate(since: zero) == chip)
        precondition(reading(101, watts: nil).liveEstimate(since: zero) == chip)
        for invalid: Double in [-1, .nan, .infinity, 15] {
            let bad = reading(101, backlight: invalid).liveEstimate(since: zero)!
            precondition(bad.backlight == nil && bad.remainder == 8)
        }
        for bad in [reading(100), reading(106), reading(101, cpu: 100), reading(101, cpu: 1),
                    reading(101, package: 202), reading(101, package: .nan), reading(101, cpu: .infinity)] {
            precondition(bad.liveEstimate(since: zero) == nil)
        }
        let fallback = reading(101, cpu: 100).estimate(since: zero, system: 14)!
        precondition(fallback.cpu == nil && fallback.gpu == 1 && fallback.other == 13)
        let named = Sample(uptime: 100, cpu: 0, gpu: 10, memory: 15, controller: 2, neural: 0)
        let next = Sample(uptime: 101, cpu: 3, gpu: 11, memory: 16, controller: 4, neural: 0)
        let standard = next.estimate(since: named, system: 10)!
        var liveNamed = next
        liveNamed.systemEstimate = 10
        precondition(liveNamed.liveEstimate(since: named) == standard)
        precondition(standard.cpu == 3 && standard.memory == 1 && standard.controller == 2)
        precondition(standard.neural == nil && standard.remainder == 3)
        precondition(next.estimate(since: named, system: 4)?.memory == nil)
        precondition(next.estimate(since: named, system: 3) == nil)

        let now = Date()
        let battery = PowerFlow(telemetry: ["SystemLoad": 28000], external: false, updatedAt: now)!
        var history = ComponentHistory()
        func tick(_ time: TimeInterval, _ sample: Sample?) -> PowerSample {
            history.sample(battery, at: now.addingTimeInterval(time)) { sample }
        }
        precondition(tick(0, zero).snapshot?.components == nil)
        let paired = tick(1, one)
        precondition(paired.snapshot?.components == full && paired.livePower == live)
        precondition(paired.liveReading(at: now.addingTimeInterval(1)) == live)
        precondition(paired.liveReading(at: now.addingTimeInterval(4)) == nil)
        let later = tick(2, reading(102, cpu: 110, package: 221, watts: 12))
        precondition(later.snapshot?.components == full && later.livePower?.cpu == 2 && later.livePower?.total == 12)
        let missing = tick(3, nil)
        precondition(missing.snapshot?.components == full && missing.livePower == nil)
        precondition(tick(91, nil).snapshot == nil)
        // Opening on a stale snapshot must not hide the independent live estimate.
        precondition(tick(30, zero).snapshot?.components == nil)
        let stale = tick(31, one)
        precondition(stale.snapshot?.components == nil && stale.livePower == live)
        let plugged = PowerFlow(telemetry: ["SystemPowerIn": 38000, "BatteryPower": 10000, "SystemLoad": 28000],
                                external: true, updatedAt: now.addingTimeInterval(32))!
        let switched = history.sample(plugged, at: now.addingTimeInterval(32)) {
            reading(102, cpu: 110, package: 221)
        }
        precondition(switched.snapshot?.components == nil && switched.livePower == nil)
        // Reproduce the probe starting with a four-second-old Mac load.
        // Repeated snapshots cannot become "matched" as new samples arrive.
        history = ComponentHistory()
        precondition(tick(4, zero).snapshot?.components == nil)
        let first = tick(5, one)
        precondition(first.snapshot?.components == nil && first.livePower == live)
        for index in 1...12 {
            let power = Double(20 + index)
            let second = Double(index) * 0.5
            let current = reading(101 + second, cpu: 108 + second * 3, package: 216 + second * 4, watts: power)
            let step = tick(5 + second, current)
            precondition(step.snapshot?.components == nil && step.liveReading(at: now.addingTimeInterval(5 + second))?.total == power)
        }
        let fresh = PowerFlow(telemetry: ["SystemLoad": 24000], external: false, updatedAt: now.addingTimeInterval(11))!
        let newPair = history.sample(fresh, at: now.addingTimeInterval(11.5)) {
            reading(107.5, cpu: 128, package: 244, watts: 22)
        }
        precondition(newPair.snapshot?.components?.total == 24 && newPair.livePower?.total == 22)
        // No usable battery/charger split for consecutive polls. Live
        // data must survive missing, inconsistent and expired snapshots.
        for unavailable in [nil, battery] {
            history = ComponentHistory()
            let start = now.addingTimeInterval(100)
            let baseline = history.sample(unavailable, at: start) { zero }
            precondition(baseline.snapshot == nil && baseline.livePower == nil)
            let nowLive = history.sample(unavailable, at: start.addingTimeInterval(1)) { one }
            precondition(nowLive.snapshot == nil && nowLive.livePower == live)
            let resumed = history.sample(fresh, at: start.addingTimeInterval(2)) {
                reading(102, cpu: 111, package: 222)
            }
            precondition(resumed.livePower?.cpu == 3 && resumed.snapshot?.components == nil)
        }
        testDisplay(live: live, chip: chip, at: now)
        print("Power tests passed for stalled, reset and missing counters, provider isolation, totals and stale battery data")
    }
    /// Reopening keeps the last graph, brief dropouts don't change its shape
    /// and smoothed parts still add up.
    static func testDisplay(live: ComponentEnergy.Split, chip: ComponentEnergy.Split, at now: Date) {
        func at(_ offset: Double) -> Date { now.addingTimeInterval(offset) }
        func sample(_ split: ComponentEnergy.Split?, _ offset: Double) -> PowerSample {
            PowerSample(livePower: split, liveUpdatedAt: at(offset))
        }
        var display = PowerDisplay()
        precondition(display.isOpening(at: now) && display.reading(at: now) == nil)
        display.record(sample(live, 0), at: at(0))
        display.open(at: at(600))
        precondition(display.reading(at: at(600)) == live && !display.isLive(at: at(600)))
        precondition(display.reading(at: at(602)) == nil && !display.isOpening(at: at(602)))
        // Never blend with a reading from before the popup was closed.
        let busy = ComponentEnergy.Split(cpu: 28, gpu: 2, other: 14, memory: 1, controller: 2, neural: 1,
                                         chipRemainder: 2, backlight: nil)
        display.record(sample(busy, 600.4), at: at(600.4))
        precondition(display.split == busy && !display.isOpening(at: at(600.4)))
        display.record(sample(live, 601.4), at: at(601.4))
        let mixed = display.split!
        precondition(abs(mixed.cpu! - 20) < 1e-9 && abs(mixed.backlight! - 1.2) < 1e-9)
        precondition(abs(mixed.total - (busy.total * 0.6 + live.total * 0.4)) < 1e-9)
        let parts = [mixed.cpu, mixed.gpu, mixed.memory, mixed.controller, mixed.neural,
                     mixed.chipRemainder, mixed.backlight, mixed.remainder].compactMap { $0 }
        precondition(abs(parts.reduce(0, +) - mixed.total) < 1e-9)
        display.record(sample(chip, 602.4), at: at(602.4))
        display.record(sample(nil, 603), at: at(603))
        display.record(nil, at: at(603))
        precondition(display.reading(at: at(603)) == mixed)
        precondition(display.reading(at: at(604.5)) == nil)
        display.record(sample(chip, 604.5), at: at(604.5))
        precondition(display.reading(at: at(604.5)) == chip)
        display.clear()
        precondition(display.reading(at: at(604.5)) == nil)
    }
}
