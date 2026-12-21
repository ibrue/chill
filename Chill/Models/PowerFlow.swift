import Foundation

/// All branches come from a single AppleSmartBattery snapshot in milliwatts.
/// Never combine PSTR, charger nameplate capacity or a previous poll with it.
struct PowerFlow: Equatable {
    let input: Double
    let battery: Double  // positive charging, negative discharging
    let system: Double

    /// AppleSmartBattery may return the same snapshot for many sensor polls.
    let sampleCount: UInt64?
    let updatedAt: Date?
    var components: ComponentEnergy.Split?

    init?(telemetry: [String: Any], external: Bool, updatedAt: Date? = nil) {
        self.updatedAt = updatedAt
        sampleCount = telemetry["SystemLoadAccumulatorCount"] as? UInt64
            ?? updatedAt.map { $0.timeIntervalSince1970.bitPattern }
        func watts(_ key: String) -> Double? {
            guard let number = telemetry[key] as? NSNumber else { return nil }
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            let value = number.doubleValue / 1000
            guard value.isFinite, abs(value) <= 500 else { return nil }
            return value
        }
        guard let load = watts("SystemLoad"), load > 0 else { return nil }
        if external {
            guard let adapter = watts("SystemPowerIn"), adapter > 0,
                  let charge = watts("BatteryPower"),
                  abs(adapter - load - charge) <= max(0.5, adapter * 0.02) else { return nil }
            input = adapter
            battery = charge
        } else {
            // On battery the adapter/charging fields can remain latched.
            // The Mac's measured load has a single source.
            input = 0
            battery = -load
        }
        system = load
    }
}

/// Optional attribution for the graph only. Energy counters are cumulative
/// joules. A stalled counter cannot distinguish an idle device from missing data.
struct ComponentEnergy {
    let uptime: TimeInterval
    let cpu: Double?
    let gpu: Double?

    static func joules(_ value: Int64, unit: String) -> Double? {
        guard value >= 0 else { return nil }
        switch unit {
        case "J": return Double(value)
        case "mJ": return Double(value) / 1e3
        case "uJ", "µJ": return Double(value) / 1e6
        case "nJ": return Double(value) / 1e9
        default: return nil
        }
    }

    struct Split: Equatable {
        let cpu: Double?
        let gpu: Double?
        let other: Double
    }

    func estimate(since previous: Self, system: Double) -> Split? {
        let elapsed = uptime - previous.uptime
        // Allow half-second popup samples with some polling jitter.
        guard (0.25..<6).contains(elapsed), system.isFinite, system > 0 else { return nil }
        func watts(_ value: Double?, _ prior: Double?) -> Double? {
            guard let value, let prior, value > prior, prior >= 0 else { return nil }
            return (value - prior) / elapsed
        }
        let processor = watts(cpu, previous.cpu)
        let graphics = watts(gpu, previous.gpu)
        let accounted = (processor ?? 0) + (graphics ?? 0)
        // The Mac total is instantaneous, while the counters span two polls.
        // Never make up a negative remainder or scale the readings to fit.
        guard accounted > 0, accounted <= system else { return nil }
        return Split(cpu: processor, gpu: graphics, other: system - accounted)
    }
}

/// Reuse estimates only for their original snapshot. On slow-refresh
/// machines, skip extra counter reads until fresh telemetry arrives.
struct ComponentHistory {
    private var cached: (snapshot: PowerFlow, result: PowerFlow)?
    private var last: (energy: ComponentEnergy, external: Bool)?

    mutating func record(_ snapshot: PowerFlow?, at now: Date,
                         read: () -> ComponentEnergy?) -> PowerFlow? {
        guard let snapshot else {
            self = ComponentHistory()
            return nil
        }
        let age = snapshot.updatedAt.map { now.timeIntervalSince($0) } ?? 0
        guard (-2...90).contains(age) else {
            self = ComponentHistory()
            return nil
        }
        if let cached, cached.snapshot == snapshot,
           snapshot.sampleCount != nil || snapshot.updatedAt != nil { return cached.result }
        cached = nil
        guard age <= 6, let energy = read() else {
            last = nil
            return snapshot
        }
        let external = snapshot.input > 0
        defer { last = (energy, external) }
        guard let last, last.external == external,
              let split = energy.estimate(since: last.energy, system: snapshot.system) else { return snapshot }
        var result = snapshot
        result.components = split
        cached = (snapshot, result)
        return result
    }
}
