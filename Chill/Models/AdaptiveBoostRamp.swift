import Foundation

/// One boost session. Use the RPM at handoff as a floor, then move from
/// the last request, so tachometer lag and noise cannot amplify the ramp.
struct AdaptiveBoostRamp {
    let limits: [Float]
    private let entry: [Float]
    private(set) var targets: [Float] = []
    private var lowerSince: Date?

    init?(snapshot: MonitorSnapshot) {
        guard let limits = snapshot.confirmedFanLimits else { return nil }
        let speeds = [snapshot.fan0, snapshot.fan1].compactMap { $0 }.map(Float.init)
        guard speeds.count == limits.count else { return nil }
        self.limits = limits
        // The readout rounds to whole RPM. A fractional hardware limit
        // can be slightly lower than that rounded value.
        self.entry = limits.indices.map { min(speeds[$0], limits[$0]) }
    }

    /// Called once per fresh two-second control sample. All percentages
    /// refer to the individual fan's measured maximum.
    mutating func advance(temperature: Float, at now: Date) {
        if temperature >= AdaptiveHeat.fullSpeedTemperature {
            lowerSince = nil
            targets = limits
            return
        }

        // 45% at 81°C, 55% at 85°C, 75% at 90°C, 91% at 94°C. Give fans that were
        // already spinning faster a small lift when taking control.
        let degrees = temperature - AdaptiveHeat.startTemperature
        let slope: Float = temperature < 85 ? 0.025 : 0.04
        let fraction = max(0.40, 0.55 + slope * (temperature - 85))
        let goals = limits.indices.map { i in
            let floor = entry[i] + (degrees >= 0 ? 0.05 * limits[i] : 0)
            return min(limits[i], max(floor, fraction * limits[i]))
        }
        let first = targets.isEmpty
        let previous = first ? entry : targets
        // Ignore roughly a degree of jitter. Demand must stay lower for
        // six seconds before easing down, even after a full-speed override.
        let falling = limits.indices.contains { previous[$0] - goals[$0] >= 0.045 * limits[$0] }
        if !falling { lowerSince = nil }
        else if lowerSince == nil { lowerSince = now }
        let canDecrease = now.timeIntervalSince(lowerSince ?? now) >= 6
        let step: Float = temperature >= 90 ? 0.10 : 0.05
        targets = limits.indices.map { i in
            let delta = goals[i] - previous[i]
            if !first && abs(delta) < 0.045 * limits[i] { return previous[i] }
            if delta < 0 {
                return canDecrease ? max(goals[i], previous[i] - 0.04 * limits[i]) : previous[i]
            }
            // A stopped fan needs a usable initial target, not a tiny RPM.
            let next = max(0.40 * limits[i], previous[i] + step * limits[i])
            return min(goals[i], next)
        }
    }
}
