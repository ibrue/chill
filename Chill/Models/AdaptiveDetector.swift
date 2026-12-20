import Foundation

/// Advisory only. No fan targets, profile changes, timers or notifications.
struct AdaptiveDetector {
    enum Source { case unknown, battery, charging, ac }

    enum State: Equatable {
        case unavailable, learning, steady, sustained

        func message(lowPower: Bool) -> String {
            switch self {
            case .unavailable: return "Waiting for power, CPU and fan readings."
            case .learning: return "Learning typical power use."
            case .steady: return "No sustained rise in power and temperature."
            case .sustained:
                if lowPower { return "Sustained load detected. Battery Saver is on." }
                return "Sustained load detected. Consider Performance for extra cooling."
            }
        }
    }

    private struct Sample {
        let date: Date
        let watts: Double
        let cpu: Double
    }

    // These are conservative suggestion heuristics, never control thresholds.
    private var window: [Sample] = []
    private var source: Source = .unknown
    private var fanCount: Int?
    private var reference: (watts: Double, cpu: Double)?
    private var elevatedSince: Date?
    private var coolingSince: Date?
    private(set) var state: State = .unavailable

    mutating func record(_ snapshot: MonitorSnapshot, source: Source, at date: Date) {
        guard source != .unknown, let watts = snapshot.watts, let cpu = snapshot.cpu,
              snapshot.count == 1 || snapshot.count == 2,
              snapshot.fan0 != nil, snapshot.count == 1 || snapshot.fan1 != nil else {
            self = AdaptiveDetector()
            return
        }

        let interval = window.last.map { date.timeIntervalSince($0.date) } ?? 0
        if source != self.source || snapshot.count != fanCount || !(0..<6).contains(interval) {
            self = AdaptiveDetector()
            self.source = source
            fanCount = snapshot.count
        }
        if window.last?.date == date { return }
        window.append(Sample(date: date, watts: Double(watts), cpu: Double(cpu)))
        window.removeAll { date.timeIntervalSince($0.date) > 120 }

        // Compare the last ten seconds against an independent, longer baseline.
        let recent = window.drop { date.timeIntervalSince($0.date) > 10 }
        let past = window[..<recent.startIndex]
        guard past.count >= 12, recent.count >= 4, let first = past.first,
              date.timeIntervalSince(first.date) >= 40 else {
            state = .learning
            reference = nil
            elevatedSince = nil
            coolingSince = nil
            return
        }
        let power = recent.reduce(0) { $0 + $1.watts } / Double(recent.count)
        let temperature = Self.medianCPU(recent)
        // Freeze the baseline for the entire episode, including long exports.
        let base = reference ?? (watts: past.reduce(0) { $0 + $1.watts } / Double(past.count),
                                 cpu: Self.medianCPU(past))
        let rise = max(8, 0.5 * base.watts)
        let low = base.watts + rise * 0.5

        if state == .sustained {
            if power < low || temperature < base.cpu + 2 {
                if let start = coolingSince {
                    if date.timeIntervalSince(start) >= 60 {
                        state = .steady
                        reference = nil
                        elevatedSince = nil
                        coolingSince = nil
                    }
                } else {
                    coolingSince = date
                }
            } else {
                coolingSince = nil
            }
            return
        }

        state = .steady
        guard power >= base.watts + rise, recent.allSatisfy({ $0.watts >= low }) else {
            reference = nil
            elevatedSince = nil
            return
        }
        if elevatedSince == nil {
            reference = base
            elevatedSince = date
        }
        // A lone CPU spike, a brighter display or a short build is insufficient.
        // Compare two separate windows so an already falling CPU stays quiet.
        guard let start = elevatedSince, date.timeIntervalSince(start) >= 20,
              temperature >= base.cpu + 5 else { return }
        let earlier = past.filter { (20...30).contains(date.timeIntervalSince($0.date)) }
        if earlier.count >= 3, temperature >= Self.medianCPU(earlier[...]) + 2 {
            state = .sustained
        }
    }

    private static func medianCPU(_ samples: ArraySlice<Sample>) -> Double {
        let sorted = samples.map(\.cpu).sorted()
        return sorted[sorted.count / 2]
    }
}
