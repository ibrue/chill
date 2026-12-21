import Foundation

/// A separate signal from the power trend. Battery data can be a minute old.
/// These are Chill's responsiveness settings, not hardware limits.
struct AdaptiveHeat {
    // Begin the gentle part of the ramp four degrees before the original
    // 85°C response. Leave the faster ramp and full-speed threshold alone.
    static let startTemperature: Float = 81
    static let fullSpeedTemperature: Float = 95
    private(set) var lastPoll: Date?
    private var hotSince: Date?
    private var hotPolls = 0
    private var belowTriggerSince: Date?
    private var coolSince: Date?
    private(set) var active = false
    private(set) var temperature: Float?

    var cooling: Bool { active && (temperature ?? 0) < Self.startTemperature }

    mutating func record(_ sample: MonitorSnapshot, at now: Date) {
        guard let hottest = [sample.cpu, sample.gpu].compactMap({ $0 }).max() else {
            self = AdaptiveHeat()
            return
        }
        if let lastPoll {
            let elapsed = now.timeIntervalSince(lastPoll)
            if elapsed == 0 { return }
            if elapsed < 0 || elapsed >= 6 { self = AdaptiveHeat() }
        }
        lastPoll = now
        temperature = hottest
        if hottest >= Self.startTemperature {
            coolSince = nil
            belowTriggerSince = nil
            if hotSince == nil { hotSince = now }
            hotPolls += 1
            if hottest >= Self.fullSpeedTemperature || (hotPolls >= 3 && now.timeIntervalSince(hotSince ?? now) >= 4) {
                active = true
            }
        } else {
            hotSince = nil
            hotPolls = 0
            guard active else { return }
            // Don't hold a boost indefinitely on a warm plateau.
            if belowTriggerSince == nil { belowTriggerSince = now }
            if hottest >= 78 { coolSince = nil }
            else if coolSince == nil { coolSince = now }
            if now.timeIntervalSince(coolSince ?? now) >= 20 ||
                now.timeIntervalSince(belowTriggerSince ?? now) >= 45 { active = false }
        }
    }
}
