import Foundation

struct MonitorHistory {
    enum Metric: String, CaseIterable {
        case cpu = "CPU", gpu = "GPU", keyboard = "Keyboard", battery = "Battery"
        case fan0 = "Fan 0", fan1 = "Fan 1", power = "Power"

        var unit: String {
            switch self {
            case .fan0, .fan1: return "RPM"
            case .power: return "W"
            default: return "°C"
            }
        }
    }

    struct Sample {
        let date: Date
        let values: [Metric: Double]
    }

    private(set) var samples: [Sample] = []
    private(set) var peaks: [Metric: Double] = [:]
    private(set) var lastReading: Date?

    mutating func record(_ readings: [String: Float], snapshot: MonitorSnapshot, at date: Date) {
        var values: [Metric: Double] = [:]
        values[.gpu] = snapshot.displayGPU.map(Double.init)
        let keys: [Metric: String] = [.cpu: SMCKey.cpuComplex,
                                      .keyboard: SMCKey.keyboardTemp, .battery: SMCKey.batteryTemp]
        for (metric, key) in keys where snapshot.temperatures.contains(key) {
            values[metric] = readings[key].map(Double.init)
        }
        values[.fan0] = snapshot.fan0.map(Double.init)
        values[.fan1] = snapshot.fan1.map(Double.init)
        if !values.isEmpty { lastReading = date }
        // Power alone must not mask loss of temperature and fan telemetry.
        values[.power] = snapshot.watts.map(Double.init)
        for (metric, value) in values { peaks[metric] = max(peaks[metric] ?? value, value) }
        samples.append(Sample(date: date, values: values))
        while samples.count > 301 || date.timeIntervalSince(samples[0].date) > 600 {
            samples.removeFirst()
        }
    }

    mutating func resetPeaks() { peaks.removeAll() }

    func stale(at now: Date) -> Bool {
        guard let date = lastReading ?? samples.first?.date else { return false }
        return now.timeIntervalSince(date) >= 10
    }

    func csv(since cutoff: Date) -> String {
        let metrics = Metric.allCases
        var rows = ["UTC," + metrics.map { "\($0.rawValue) (\($0.unit))" }.joined(separator: ",")]
        let format = ISO8601DateFormatter()
        for sample in samples where sample.date >= cutoff {
            let fields = metrics.map { metric in sample.values[metric].map { String($0) } ?? "" }
            rows.append(format.string(from: sample.date) + "," + fields.joined(separator: ","))
        }
        return rows.joined(separator: "\n") + "\n"
    }
}

extension MonitorHistory {
    struct Point {
        let date: Date
        let value: Double
        let segment: Int
    }

    static func points(_ samples: [Sample], metric: Metric) -> [Point] {
        var result: [Point] = []
        var segment = 0
        for sample in samples {
            guard let value = sample.values[metric] else { segment += 1; continue }
            if let previous = result.last, sample.date.timeIntervalSince(previous.date) > 5 {
                segment += 1
            }
            result.append(Point(date: sample.date, value: value, segment: segment))
        }
        return result
    }
}
