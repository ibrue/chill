/// Availability is per poll. Keep display state independent of curve smoothing.
struct MonitorSnapshot {
    let fan0: Int?
    let fan1: Int?
    let count: Int?
    let watts: Float?
    let cpu: Float?
    let gpu: Float?
    let supplementalGPU: (key: String, value: Float)?
    var displayGPU: Float? { gpu ?? supplementalGPU?.value }
    let confirmedFanLimits: [Float]?
    let temperatures: Set<String>

    init(_ readings: [String: Float] = [:]) {
        func rpm(_ key: String) -> Int? {
            guard let value = readings[key], (0...20_000).contains(value) else { return nil }
            return Int(value.rounded())
        }
        fan0 = rpm(SMCKey.fanActual0)
        fan1 = rpm(SMCKey.fanActual1)
        if let n = readings[SMCKey.fanCount], (0...8).contains(n), n.rounded() == n {
            count = Int(n)
        } else {
            count = fan1 != nil ? 2 : fan0 != nil ? 1 : nil
        }
        let power = readings[SMCKey.systemWatts]
        watts = power.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        cpu = readings[SMCKey.cpuComplex].flatMap { (10...125).contains($0) ? $0 : nil }
        gpu = readings[SMCKey.gpuDie].flatMap { (10...125).contains($0) ? $0 : nil }
        supplementalGPU = gpu == nil ? M5ProGPUReader.candidates.lazy.compactMap { key -> (String, Float)? in
            guard let value = readings[key], (10...125).contains(value) else { return nil }
            return (key, value)
        }.first : nil
        // An inferred fan count or cached/default maximum is fine for display,
        // but never authorize an automatic takeover with either.
        func limit(actual: String, maxKey: String) -> Float? {
            guard let value = readings[maxKey], (1_000...20_000).contains(value),
                  let speed = readings[actual], (0...value).contains(speed) else { return nil }
            return value
        }
        let first = limit(actual: SMCKey.fanActual0, maxKey: SMCKey.fanMax0)
        let second = limit(actual: SMCKey.fanActual1, maxKey: SMCKey.fanMax1)
        if readings[SMCKey.fanCount] == 2, let first, let second {
            confirmedFanLimits = [first, second]
        } else if readings[SMCKey.fanCount] == 1, let first,
                  readings[SMCKey.fanActual1] == nil, readings[SMCKey.fanMax1] == nil {
            confirmedFanLimits = [first]
        } else {
            confirmedFanLimits = nil
        }
        var valid = Set([SMCKey.cpuComplex, SMCKey.gpuDie, SMCKey.keyboardTemp, SMCKey.batteryTemp]
            .filter { key in readings[key].map { (10...125).contains($0) } ?? false })
        if let supplementalGPU { valid.insert(supplementalGPU.key) }
        temperatures = valid
    }

    var fanStatus: String {
        if count == 0 { return "No fans reported" }
        if fan0 == nil && fan1 == nil { return "Unavailable" }
        if fan0 == nil || (count == 2 && fan1 == nil) || (count ?? 0) > 2 { return "Partial" }
        return "Available"
    }

    var fanSummary: String {
        if count == 0 { return "Fanless" }
        let first = fan0.map(String.init) ?? "—"
        guard count == 2 else { return first }
        return first + " / " + (fan1.map(String.init) ?? "—")
    }
}
