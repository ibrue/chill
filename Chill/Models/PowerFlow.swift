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
    var memory: Double?
    var controller: Double?
    var neural: Double?
    var chip: ChipCounters?
    var systemEstimate: Double?
    var backlight: Double?

    /// One provider, cumulative joules. Never switch providers mid-delta.
    struct ChipCounters {
        let cpu, gpu, memory, controller, neural, package: Double
    }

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
        let other: Double  // combined branch in the compact graph
        var memory: Double?
        var controller: Double?
        var neural: Double?
        var chipRemainder: Double?
        var backlight: Double?
        var chipOnly = false

        var total: Double { (cpu ?? 0) + (gpu ?? 0) + other }
        var remainder: Double? {
            guard !chipOnly else { return nil }
            let attributed = (memory ?? 0) + (controller ?? 0) + (neural ?? 0)
            return max(0, other - attributed - (chipRemainder ?? 0) - (backlight ?? 0))
        }
    }

    private func watts(_ value: Double?, _ prior: Double?, since previous: Self) -> Double? {
        let elapsed = uptime - previous.uptime
        guard (0.25..<6).contains(elapsed), let value, let prior, value.isFinite,
              value > prior, prior >= 0 else { return nil }
        let result = (value - prior) / elapsed
        return result.isFinite && result <= 500 ? result : nil
    }

    func chipEstimate(since previous: Self) -> Split? {
        guard let chip, let prior = previous.chip,
              let package = watts(chip.package, prior.package, since: previous),
              let processor = watts(chip.cpu, prior.cpu, since: previous) else { return nil }
        let graphics = watts(chip.gpu, prior.gpu, since: previous)
        let ram = watts(chip.memory, prior.memory, since: previous)
        let dcs = watts(chip.controller, prior.controller, since: previous)
        let ane = watts(chip.neural, prior.neural, since: previous)
        let rest = package - processor - (graphics ?? 0)
        let attributed = (ram ?? 0) + (dcs ?? 0) + (ane ?? 0)
        guard rest >= attributed else { return nil }
        return Split(cpu: processor, gpu: graphics, other: rest, memory: ram,
                     controller: dcs, neural: ane, chipRemainder: rest - attributed, chipOnly: true)
    }

    private func includingSystem(_ system: Double, chip: Split) -> Split? {
        guard system.isFinite, system >= chip.total, system <= 500 else { return nil }
        let outside = system - chip.total
        let display = backlight.flatMap { (0...outside).contains($0) ? $0 : nil }
        return Split(cpu: chip.cpu, gpu: chip.gpu, other: chip.other + outside,
                     memory: chip.memory, controller: chip.controller, neural: chip.neural,
                     chipRemainder: chip.chipRemainder, backlight: display)
    }

    func liveEstimate(since previous: Self) -> Split? {
        if chip == nil && previous.chip == nil {
            guard let systemEstimate, systemEstimate <= 500 else { return nil }
            return estimate(since: previous, system: systemEstimate)
        }
        guard let chip = chipEstimate(since: previous) else { return nil }
        // No battery data in this estimate. If the system sample doesn't
        // cover the measured chip, report the chip by itself.
        return systemEstimate.flatMap { includingSystem($0, chip: chip) } ?? chip
    }

    func estimate(since previous: Self, system: Double) -> Split? {
        guard system.isFinite, system > 0 else { return nil }
        if let detail = chipEstimate(since: previous), let split = includingSystem(system, chip: detail) {
            return split
        }
        let processor = watts(cpu, previous.cpu, since: previous)
        let graphics = watts(gpu, previous.gpu, since: previous)
        let ram = watts(memory, previous.memory, since: previous)
        let dcs = watts(controller, previous.controller, since: previous)
        let ane = watts(neural, previous.neural, since: previous)
        let core = (processor ?? 0) + (graphics ?? 0)
        let attributed = (ram ?? 0) + (dcs ?? 0) + (ane ?? 0)
        // The Mac total is instantaneous, while the counters span two polls.
        // Never make up a negative remainder or scale the readings to fit.
        guard core > 0, core <= system else { return nil }
        guard attributed <= system - core else {
            return Split(cpu: processor, gpu: graphics, other: system - core)
        }
        return Split(cpu: processor, gpu: graphics, other: system - core,
                     memory: ram, controller: dcs, neural: ane)
    }
}

/// Display data is deliberately separate. Only snapshot can reach Adaptive.
struct PowerSample: Equatable {
    var snapshot: PowerFlow?
    // Independent of a cached battery snapshot. Never combine these totals.
    var livePower: ComponentEnergy.Split?
    var liveUpdatedAt: Date?

    /// A stalled poll must not leave a frozen chart labelled live.
    func liveReading(at now: Date) -> ComponentEnergy.Split? {
        guard let liveUpdatedAt, (0..<3).contains(now.timeIntervalSince(liveUpdatedAt)) else { return nil }
        return livePower
    }
}

/// Pair a component interval only with an overlapping system snapshot.
/// Losing battery telemetry must not reset independent chip counters.
struct ComponentHistory {
    private var cached: (snapshot: PowerFlow, result: PowerFlow)?
    private var last: (energy: ComponentEnergy, external: Bool?, date: Date, count: UInt64?)?

    mutating func sample(_ input: PowerFlow?, at now: Date, read: () -> ComponentEnergy?) -> PowerSample {
        let age = input?.updatedAt.map { now.timeIntervalSince($0) } ?? 0
        let snapshot = (-2...90).contains(age) ? input : nil
        let matched = cached?.snapshot == snapshot && snapshot?.sampleCount != nil
        if !matched { cached = nil }
        var result = PowerSample(snapshot: cached?.result ?? snapshot)
        guard let energy = read() else {
            last = nil
            return result
        }
        let external = snapshot.map { $0.input > 0 }
        defer { last = (energy, external, now, snapshot?.sampleCount) }
        guard let last, (0..<6).contains(now.timeIntervalSince(last.date)) else { return result }
        if let external, let prior = last.external, external != prior { return result }
        if let current = energy.liveEstimate(since: last.energy) {
            result.livePower = current
            result.liveUpdatedAt = now
        }
        guard !matched, let snapshot, last.external == external else { return result }
        // Timestamps have one-second resolution. Reject samples older than
        // this interval, even during the first few seconds after opening.
        let overlaps = snapshot.updatedAt.map {
            $0 <= now && $0.timeIntervalSince(last.date) > -1
        } ?? (snapshot.sampleCount != nil && last.count != nil && snapshot.sampleCount != last.count)
        if overlaps, let split = energy.estimate(since: last.energy, system: snapshot.system) {
            var paired = snapshot
            paired.components = split
            result.snapshot = paired
            cached = (snapshot, paired)
        }
        return result
    }
}
