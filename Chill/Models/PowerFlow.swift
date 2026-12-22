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

    enum Component: CaseIterable {
        case cpu, gpu, memory, controller, neural, backlight
    }

    struct Draw: Equatable {
        let component: Component
        let watts: Double
    }

    struct Split: Equatable {
        let cpu: Double?
        let gpu: Double?
        let other: Double  // everything except CPU and GPU
        var memory: Double?
        var controller: Double?
        var neural: Double?
        var chipRemainder: Double?
        var backlight: Double?
        var chipOnly = false

        var total: Double { (cpu ?? 0) + (gpu ?? 0) + other }

        /// Blends every part equally, so the parts still add up to the total.
        /// A part missing from one side is power that side counted as other.
        func blended(with next: Split, weight: Double) -> Split {
            guard chipOnly == next.chipOnly else { return next }
            func mix(_ a: Double?, _ b: Double?) -> Double? {
                a == nil && b == nil ? nil : (a ?? 0) + weight * ((b ?? 0) - (a ?? 0))
            }
            return Split(cpu: mix(cpu, next.cpu), gpu: mix(gpu, next.gpu),
                         other: other + weight * (next.other - other),
                         memory: mix(memory, next.memory), controller: mix(controller, next.controller),
                         neural: mix(neural, next.neural), chipRemainder: mix(chipRemainder, next.chipRemainder),
                         backlight: mix(backlight, next.backlight), chipOnly: chipOnly)
        }

        func watts(_ component: Component) -> Double? {
            switch component {
            case .cpu: return cpu
            case .gpu: return gpu
            case .memory: return memory
            case .controller: return controller
            case .neural: return neural
            case .backlight: return backlight
            }
        }

        /// The largest identified draws, in a fixed order so branches don't
        /// trade places between updates. Remainders aren't devices,
        /// so they stay in `rest`, which always completes the total.
        func topDraws(_ limit: Int = 5) -> (draws: [Draw], rest: Double) {
            let known = Component.allCases.compactMap { component in
                watts(component).flatMap { $0 > 0 ? Draw(component: component, watts: $0) : nil }
            }
            let top = known.sorted { $0.watts > $1.watts }.prefix(limit)
            let draws = known.filter { top.contains($0) }
            return (draws, max(0, total - draws.reduce(0) { $0 + $1.watts }))
        }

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

    /// For Developer Test. Tells a frozen counter from a missing one.
    func report(since previous: Self) -> [String] {
        func line(_ name: String, _ parts: [(String, Double?, Double?)]) -> String {
            name + " • " + parts.map { label, value, prior in
                let rate = watts(value, prior, since: previous).map { String(format: "%.2f W", $0) }
                return "\(label) \(rate ?? (value == nil ? "missing" : value == prior ? "not moving" : "invalid"))"
            }.joined(separator: ", ")
        }
        var lines = [line("macOS counters", [
            ("CPU", cpu, previous.cpu), ("GPU", gpu, previous.gpu), ("DRAM", memory, previous.memory),
            ("DCS", controller, previous.controller), ("ANE", neural, previous.neural)
        ])]
        if let chip {
            let prior = previous.chip
            lines.append(line("Chip counters", [
                ("Package", chip.package, prior?.package), ("CPU", chip.cpu, prior?.cpu),
                ("GPU", chip.gpu, prior?.gpu), ("DRAM", chip.memory, prior?.memory),
                ("DCS", chip.controller, prior?.controller), ("ANE", chip.neural, prior?.neural)
            ]))
        } else {
            lines.append("Chip counters • missing")
        }
        func reading(_ value: Double?) -> String { value.map { String(format: "%.2f W", $0) } ?? "missing" }
        lines.append("SMC • Mac \(reading(systemEstimate)), backlight \(reading(backlight))")
        lines.append("Graph • " + (liveEstimate(since: previous).map {
            String(format: "%@ %.2f W, %d parts", $0.chipOnly ? "chip only" : "live Mac", $0.total, $0.topDraws().draws.count)
        } ?? "no live split"))
        return lines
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

/// What the popup shows. Smooths out sampling jitter between the system and
/// chip readings, and keeps the last value on screen while reopening.
struct PowerDisplay {
    static let lifetime: TimeInterval = 3
    static let openingGrace: TimeInterval = 1.5
    private static let weight = 0.4

    private(set) var split: ComponentEnergy.Split?
    private var updatedAt: Date?
    private var openedAt: Date?

    mutating func open(at now: Date) { openedAt = now }
    mutating func close() { openedAt = nil }
    mutating func clear() { split = nil; updatedAt = nil }

    mutating func record(_ sample: PowerSample?, at now: Date) {
        guard let next = sample?.liveReading(at: now) else { return }
        let recent = updatedAt.map { (0..<Self.lifetime).contains(now.timeIntervalSince($0)) } ?? false
        // One system reading below the chip total must not redraw the graph
        // as chip only. Switch once that lasts.
        if recent, next.chipOnly, split?.chipOnly == false { return }
        split = recent ? split?.blended(with: next, weight: Self.weight) ?? next : next
        updatedAt = now
    }

    func isLive(at now: Date) -> Bool {
        updatedAt.map { (0..<Self.lifetime).contains(now.timeIntervalSince($0)) } ?? false
    }

    /// True before the first update after opening, when `reading` may be old.
    func isOpening(at now: Date) -> Bool {
        guard let openedAt else { return true }
        return updatedAt.map { $0 < openedAt } ?? true && now.timeIntervalSince(openedAt) < Self.openingGrace
    }

    func reading(at now: Date) -> ComponentEnergy.Split? {
        isLive(at: now) || isOpening(at: now) ? split : nil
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
