import Foundation

/// Pure counter and battery fixtures. No IOReport subscription or SMC connection.
@main
struct PowerTests {
    static func main() {
        typealias Sample = ComponentEnergy
        precondition(ComponentMeter.supports(bundle: "com.apple.driver.AppleT6041CLPC", major: 27))
        precondition(!ComponentMeter.supports(bundle: "com.apple.driver.AppleT6041CLPC", major: 26))
        precondition(!ComponentMeter.supports(bundle: "com.apple.driver.AppleT6041CLPC", major: 28))
        precondition(!ComponentMeter.supports(bundle: "com.apple.driver.AppleT6041CLPC2", major: 27))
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
        print("Power tests passed for stalled, reset and missing counters, provider isolation, totals and stale battery data")
    }
}
