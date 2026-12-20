/// Availability is per poll. Keep display state independent of curve smoothing.
struct MonitorSnapshot {
    let fan0: Int?
    let fan1: Int?
    let count: Int?
    let watts: Float?
    let cpu: Float?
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
        temperatures = Set([SMCKey.cpuComplex, SMCKey.gpuDie, SMCKey.keyboardTemp, SMCKey.batteryTemp]
            .filter { key in readings[key].map { (10...125).contains($0) } ?? false })
    }

    var fanStatus: String {
        if count == 0 { return "No fans reported" }
        if fan0 == nil && fan1 == nil { return "Unavailable" }
        if fan0 == nil || (count == 2 && fan1 == nil) { return "Partial" }
        return "Available"
    }
}
