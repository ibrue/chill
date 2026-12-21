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
    let fanControlIssue: String?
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
        supplementalGPU = gpu == nil ? SupplementalGPUReader.candidates.lazy.compactMap { key -> (String, Float)? in
            guard let value = readings[key], (10...125).contains(value) else { return nil }
            return (key, value)
        }.first : nil
        // An inferred fan count or cached/default maximum is fine for display,
        // but never authorize an automatic takeover with either.
        func validateFans() -> ([Float]?, String?) {
            guard let count = readings[SMCKey.fanCount], count == 1 || count == 2 else {
                return (nil, "Fan count unavailable or unsupported")
            }
            if count == 1, readings[SMCKey.fanActual1] != nil || readings[SMCKey.fanMax1] != nil {
                return (nil, "Conflicting fan count")
            }
            var limits: [Float] = []
            for index in 0..<Int(count) {
                let actual = index == 0 ? SMCKey.fanActual0 : SMCKey.fanActual1
                let maximum = index == 0 ? SMCKey.fanMax0 : SMCKey.fanMax1
                guard let limit = readings[maximum], (1_000...20_000).contains(limit) else {
                    return (nil, "Fan \(index) maximum unavailable")
                }
                guard let speed = readings[actual], speed.isFinite, speed >= 0 else {
                    return (nil, "Fan \(index) RPM unavailable")
                }
                guard speed <= limit else {
                    return (nil, "Fan \(index) exceeded its reported maximum (\(speed) > \(limit) RPM)")
                }
                limits.append(limit)
            }
            return (limits, nil)
        }
        (confirmedFanLimits, fanControlIssue) = validateFans()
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
