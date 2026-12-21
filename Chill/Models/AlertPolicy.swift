import Foundation

/// Decides when an alert is worth sending. Delivery lives in AlertCenter.
struct AlertPolicy {
    enum Kind: Hashable { case fanControl, highTemperature }

    static let highTemperature: Float = 95
    static let sustainedSeconds: TimeInterval = 30
    static let repeatInterval: TimeInterval = 600
    /// Readings this far apart cannot show that the heat was continuous.
    static let maximumGap: TimeInterval = 6

    private var hotSince: Date?
    private var lastReading: Date?
    private var lastSent: [Kind: Date] = [:]

    /// Returns true once the CPU has stayed hot long enough to alert.
    mutating func recordCPU(_ temperature: Float?, at now: Date) -> Bool {
        if let lastReading, !(0..<Self.maximumGap).contains(now.timeIntervalSince(lastReading)) {
            hotSince = nil
        }
        lastReading = now
        guard let temperature, temperature >= Self.highTemperature else {
            hotSince = nil
            return false
        }
        let since = hotSince ?? now
        hotSince = since
        guard now.timeIntervalSince(since) >= Self.sustainedSeconds else { return false }
        return claim(.highTemperature, at: now)
    }

    /// Allows one alert of each kind per repeat interval.
    mutating func claim(_ kind: Kind, at now: Date) -> Bool {
        if let last = lastSent[kind], (0..<Self.repeatInterval).contains(now.timeIntervalSince(last)) {
            return false
        }
        lastSent[kind] = now
        return true
    }

    /// Forget the current streak when readings stop or the alert is turned off.
    mutating func resetTemperature() {
        hotSince = nil
        lastReading = nil
    }
}
