import Foundation

/// Advisory only. No fan targets, profile changes, timers or notifications.
struct AdaptiveDetector {
    enum Source: String { case unknown, battery, charging, ac }
    enum Meter: String { case mac, smc }
    enum State: Equatable { case unavailable, learning, steady, elevated, sustained }

    private struct Sample {
        let date: Date
        let watts: Double
        let cpu: Double
        let count: UInt64?
        let newPower: Bool
    }

    private struct Baseline: Codable {
        let watts: Double
        let cpu: Double
        let date: Date
    }

    private let defaults: UserDefaults?
    private var window: [Sample] = []
    private var source: Source = .unknown
    private var fanCount: Int?
    private var learned: Baseline?
    private var elevatedSince: Date?
    private var coolingSince: Date?
    private var comparisonCPU: Double?
    private var initialCount: UInt64?
    private(set) var meter: Meter = .smc
    private(set) var state: State = .unavailable
    private(set) var averageWatts: Double?
    private(set) var baselineWatts: Double?
    var hasLearnedBaseline: Bool { learned != nil }

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
    }

    // A provisional light-use comparison for MacBooks, never a measured
    // value or a fan threshold. Desktops keep their session-based comparison.
    private static let starterWatts = 10.0

    var comparison: String? {
        guard let averageWatts, let baselineWatts else { return nil }
        let label = hasLearnedBaseline ? "learned" : meter == .mac ? "estimated" : "session"
        let name = meter == .mac ? "Mac" : "SMC"
        return String(format: "%@ %.1f W · %.1f W %@ baseline", name, averageWatts, baselineWatts, label)
    }

    func message(lowPower: Bool) -> String {
        switch state {
        case .unavailable: return "Waiting for power, CPU and fan readings."
        case .learning: return "Measuring power use…"
        case .steady:
            guard let averageWatts, let baselineWatts else { return "Measuring power use…" }
            let delta = averageWatts - baselineWatts
            if abs(delta) < 1 { return "Near baseline." }
            return String(format: "%.1f W %@ baseline.", abs(delta), delta > 0 ? "above" : "below")
        case .elevated: return "Sustained power above baseline."
        case .sustained:
            if coolingSince != nil { return "Load easing. Watching for changes." }
            if lowPower { return "Sustained load. Battery Saver is on." }
            return "Sustained load. Consider Performance for extra cooling."
        }
    }

    mutating func record(_ snapshot: MonitorSnapshot, source: Source, at date: Date,
                         flow: PowerFlow? = nil) {
        // SystemLoad is the graph's Mac branch. Never use adapter input or
        // charging watts. A meter change always starts a fresh sample window.
        let nextMeter: Meter = flow == nil ? .smc : .mac
        guard source != .unknown, flow.map({ ($0.input == 0) == (source == .battery) }) ?? true,
              let watts = flow?.system ?? snapshot.watts.map(Double.init),
              let cpu = snapshot.cpu, snapshot.count == 1 || snapshot.count == 2,
              snapshot.fan0 != nil, snapshot.count == 1 || snapshot.fan1 != nil else {
            resetWindow()
            return
        }

        let interval = window.last.map { date.timeIntervalSince($0.date) } ?? 0
        if source != self.source || nextMeter != meter || snapshot.count != fanCount || !(0..<6).contains(interval) {
            resetWindow()
            self.source = source
            meter = nextMeter
            fanCount = snapshot.count
            if meter == .mac { loadBaseline(at: date) }
        }
        if window.last?.date == date { return }
        let count = flow?.sampleCount
        let newPower = count == nil || count != window.last?.count
        window.append(Sample(date: date, watts: watts, cpu: Double(cpu), count: count, newPower: newPower))
        window.removeAll { date.timeIntervalSince($0.date) > (meter == .mac ? 180 : 120) }
        let recent = window.drop { date.timeIntervalSince($0.date) > 10 }
        let past = window[..<recent.startIndex]
        let samples = recent.filter(\.newPower)
        averageWatts = samples.isEmpty ? watts : samples.reduce(0) { $0 + $1.watts } / Double(samples.count)
        if meter == .mac {
            learnQuietBaseline(at: date)
            baselineWatts = learned?.watts ?? Self.starterWatts
        } else if elevatedSince == nil, past.count >= 12 {
            baselineWatts = past.reduce(0) { $0 + $1.watts } / Double(past.count)
        }

        guard let power = averageWatts, let base = baselineWatts, recent.count >= 4,
              let first = window.first, date.timeIntervalSince(first.date) >= (meter == .mac ? 10 : 40) else {
            state = .learning
            elevatedSince = nil
            coolingSince = nil
            comparisonCPU = nil
            return
        }
        let temperature = Self.medianCPU(recent)
        let rise = max(8, 0.5 * base)
        let low = base + rise * 0.5

        // Keep a cooling recommendation stable across short pauses. Suppress
        // the suggestion itself while cooling down.
        if state == .sustained {
            if power < low || temperature < (comparisonCPU ?? temperature) + 2 {
                if coolingSince == nil { coolingSince = date }
                if let start = coolingSince, date.timeIntervalSince(start) >= 60 {
                    state = .steady
                    elevatedSince = nil
                    coolingSince = nil
                    comparisonCPU = nil
                }
            } else {
                coolingSince = nil
            }
            return
        }

        // High draw and a need for extra cooling are different observations.
        // A long, flat workload still registers, even if it began before launch.
        let threshold = state == .elevated ? low : base + rise
        guard power >= threshold, state == .elevated || recent.allSatisfy({ $0.watts >= low }) else {
            state = .steady
            elevatedSince = nil
            comparisonCPU = nil
            return
        }
        if elevatedSince == nil {
            elevatedSince = date
            initialCount = count
            comparisonCPU = learned?.cpu ?? (past.isEmpty ? temperature : Self.medianCPU(past))
        }
        guard let start = elevatedSince, date.timeIntervalSince(start) >= 20,
              count == nil || count != initialCount else {
            state = .steady
            return
        }
        state = .elevated
        guard newPower, let comparisonCPU, temperature >= comparisonCPU + 5, power >= base + rise else { return }
        let earlier = past.filter { (20...30).contains(date.timeIntervalSince($0.date)) }
        if earlier.count >= 3, temperature >= Self.medianCPU(earlier[...]) + 2 {
            state = .sustained
        }
    }

    private var storageKey: String { "adaptive.quiet.v1.\(source.rawValue)" }

    private mutating func resetWindow() {
        // A source change or wake invalidates the trend, not the local calibration.
        self = AdaptiveDetector(defaults: defaults)
    }

    private mutating func loadBaseline(at date: Date) {
        learned = nil
        guard let data = defaults?.data(forKey: storageKey),
              let saved = try? JSONDecoder().decode(Baseline.self, from: data),
              (1...15).contains(saved.watts), (10...65).contains(saved.cpu),
              (0...2_592_000).contains(date.timeIntervalSince(saved.date)) else { return }
        learned = saved
    }

    private mutating func learnQuietBaseline(at date: Date) {
        guard elevatedSince == nil, let first = window.first, date.timeIntervalSince(first.date) >= 60,
              learned.map({ date.timeIntervalSince($0.date) >= 900 }) ?? true else { return }
        let quiet = window.drop { date.timeIntervalSince($0.date) > 60 }
        guard quiet.count >= 24, window.last?.newPower == true else { return }
        // Some Macs update battery telemetry only once a minute. In that
        // case require three distinct snapshots instead of counting polls.
        let recentPower = quiet.filter(\.newPower)
        let distinct = recentPower.count >= 24 ? recentPower : window.filter(\.newPower)
        guard distinct.count >= 3, let firstPower = distinct.first,
              date.timeIntervalSince(firstPower.date) >= 55 else { return }
        let power = distinct.map(\.watts).sorted()
        let cpu = quiet.map(\.cpu).sorted()
        let median = power[power.count / 2]
        let temperature = cpu[cpu.count / 2]
        // Reject noisy windows, high plateaus and the tail of a warm workload.
        guard (1...15).contains(median), temperature <= 65,
              power[power.count * 9 / 10] <= min(15, median + 3),
              median - power[power.count / 10] <= 3,
              cpu[cpu.count * 9 / 10] - cpu[cpu.count / 10] <= 5 else { return }
        let weight = learned.map { median > $0.watts ? 0.1 : 0.5 } ?? 1
        let saved = Baseline(watts: median * weight + (learned?.watts ?? 0) * (1 - weight),
                             cpu: temperature * weight + (learned?.cpu ?? 0) * (1 - weight), date: date)
        learned = saved
        if let data = try? JSONEncoder().encode(saved) { defaults?.set(data, forKey: storageKey) }
    }

    private static func medianCPU(_ samples: ArraySlice<Sample>) -> Double {
        let sorted = samples.map(\.cpu).sorted()
        return sorted[sorted.count / 2]
    }
}
