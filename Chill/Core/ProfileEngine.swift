import Foundation
import Observation
import OSLog

extension Notification.Name {
    static let chillActiveProfileDidChange = Notification.Name("com.chill.active-profile-did-change")
    static let chillBoostDisabled = Notification.Name("com.chill.boost-disabled")
    /// Posted after Chill gives up control. `userInfo["reason"]` holds the text.
    static let chillFanControlFailed = Notification.Name("com.chill.fan-control-failed")
}

/// Manages fan profiles and target RPM computation
@Observable
final class ProfileEngine {
    enum BoostState {
        case off, armed, starting, active, failed
        var enabled: Bool { self == .armed || self == .starting || self == .active }
        var controlling: Bool { self == .starting || self == .active }
    }

    // Remember only the user's choice, never an active session or RPM target.
    private static let boostKey = "adaptiveAutoBoostEnabled"
    private var prefersBoost: Bool {
        didSet { defaults?.set(prefersBoost, forKey: Self.boostKey) }
    }
    private(set) var boost: BoostState = .off
    private(set) var lastBoostFailure: (date: Date, reason: String)?
    private(set) var manualFailure: String?
    /// Why the selected profile is not driving the fans at the moment.
    private(set) var controlPause: String?

    func pauseControl(_ reason: String?) {
        guard controlPause != reason else { return }
        controlPause = reason
        guard let reason else { return }
        Logger(subsystem: ChillConstants.appBundleID, category: "FanControl")
            .error("Fan control paused. \(reason, privacy: .public)")
    }

    /// Records a boost that will be tried again, without clearing the choice.
    func noteBoostInterruption(_ reason: String) {
        lastBoostFailure = (Date(), reason)
        Logger(subsystem: ChillConstants.appBundleID, category: "AutoBoost")
            .error("Auto Boost interrupted, will retry. \(reason, privacy: .public)")
    }

    /// Edits to the selected profile apply from the next sensor poll.
    func profileSaved(_ profile: FanProfile) {
        if selectedProfile.id == profile.id { selectedProfile = profile }
    }

    func rejectManualProfile(fan: Int?) {
        guard !activeProfile.usesAutomaticFanControl else { return }
        let reason = fan.map { "Fan \($0) control unconfirmed" } ?? "Fan command timed out"
        let message = "\(reason) · returned to Stock"
        switchProfile(.auto)
        manualFailure = message
        Logger(subsystem: ChillConstants.appBundleID, category: "FanControl")
            .error("\(message, privacy: .public)")
        reportFailure(message)
    }

    private func reportFailure(_ reason: String) {
        NotificationCenter.default.post(name: .chillFanControlFailed, object: self, userInfo: ["reason": reason])
    }

    func setBoostEnabled(_ enabled: Bool) {
        guard activeProfile.isAdaptive, enabled != boost.enabled else { return }
        prefersBoost = enabled
        boost = enabled ? .armed : .off
        if !enabled { NotificationCenter.default.post(name: .chillBoostDisabled, object: self) }
    }

    func suspendBoostForSleep() {
        timedMax?.restoresBoost = false
        guard boost.enabled else { return }
        boost = .off
        NotificationCenter.default.post(name: .chillBoostDisabled, object: self)
    }

    func updateBoost(_ state: BoostState, failure: String? = nil) {
        guard activeProfile.isAdaptive, boost.enabled else { return }
        if state == .failed {
            let reason = failure ?? "Control unconfirmed"
            lastBoostFailure = (Date(), reason)
            Logger(subsystem: ChillConstants.appBundleID, category: "AutoBoost")
                .error("Auto Boost stopped. Requesting macOS Auto. \(reason, privacy: .public)")
            prefersBoost = false
        }
        boost = state
        if state == .failed {
            reportFailure("Auto Boost stopped · \(lastBoostFailure?.reason ?? "Control unconfirmed")")
        }
    }

    // MARK: - Timed Max

    /// Runs over the selected profile and app rules without changing either,
    /// so whatever applies when it ends takes over again.
    struct TimedMax: Equatable {
        let started: Date
        let ends: Date
        fileprivate(set) var restoresBoost: Bool
    }

    static let timedMaxMinutes = [10, 30, 60]
    private(set) var timedMax: TimedMax?
    @ObservationIgnored private var timedMaxExpiry: DispatchWorkItem?

    /// The profile that returns when the timer ends.
    var profileAfterTimedMax: FanProfile { appRuleProfile ?? selectedProfile }

    func startTimedMax(minutes: Int, at now: Date = Date()) {
        guard minutes > 0 else { return }
        let previousID = activeProfile.id
        manualFailure = nil
        // Going back to an untimed Max would make the timer pointless.
        if selectedProfile.usesMaximumFanSpeed { selectedProfile = .auto }
        let ends = now.addingTimeInterval(Double(minutes) * 60)
        timedMax = TimedMax(started: now, ends: ends,
                            restoresBoost: timedMax?.restoresBoost ?? boost.enabled)
        lastRPMDecreaseTime = Date()
        scheduleTimedMaxExpiry(after: ends.timeIntervalSince(now))
        notifyIfActiveProfileChanged(from: previousID)
    }

    func endTimedMax() {
        guard let ending = timedMax else { return }
        let previousID = activeProfile.id
        clearTimedMax()
        lastRPMDecreaseTime = Date()
        notifyIfActiveProfileChanged(from: previousID)
        // Restore only a boost that this timer interrupted. Sleep clears it.
        if ending.restoresBoost, prefersBoost, activeProfile.isAdaptive, boost == .off {
            boost = .armed
        }
    }

    /// Also called on wake, in case the timer ran out during sleep.
    func endTimedMaxIfDue(at now: Date = Date()) {
        guard let timedMax, now >= timedMax.ends else { return }
        endTimedMax()
    }

    private func clearTimedMax() {
        timedMaxExpiry?.cancel()
        timedMaxExpiry = nil
        timedMax = nil
    }

    private func scheduleTimedMaxExpiry(after delay: TimeInterval) {
        timedMaxExpiry?.cancel()
        let task = DispatchWorkItem { [weak self] in self?.endTimedMax() }
        timedMaxExpiry = task
        // Wall time keeps counting while the Mac sleeps.
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + delay, execute: task)
    }

    private(set) var selectedProfile: FanProfile = .auto
    private var matchingProfile: FanProfile?
    private var matchingApp: String?
    private let defaults: UserDefaults?
    var hasEnabledRules = false
    private(set) var rulesPaused: Bool {
        didSet { defaults?.set(rulesPaused, forKey: "appRulesPaused") }
    }
    private var appRuleProfile: FanProfile? { rulesPaused ? nil : matchingProfile }
    var ruleOverrideProfile: FanProfile? { timedMax == nil ? appRuleProfile : nil }
    var ruleDescription: String {
        if timedMax != nil { return "Timed Max" }
        if rulesPaused { return "Rules paused" }
        guard ruleOverrideProfile != nil else { return "User selected" }
        return matchingApp.map { "App rule · \($0)" } ?? "App rule active"
    }

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        prefersBoost = defaults?.bool(forKey: Self.boostKey) ?? false
        rulesPaused = defaults?.bool(forKey: "appRulesPaused") ?? false
    }

    private var lastRPMDecreaseTime: Date = Date()

    var activeProfile: FanProfile {
        timedMax == nil ? ruleOverrideProfile ?? selectedProfile : .maximum
    }

    // MARK: - Profile Evaluation

    /// Compute target RPM for a given temperature using linear interpolation
    /// - Parameters:
    ///   - temp: Current temperature in Celsius
    ///   - maxRPM: Maximum RPM supported by this fan
    ///   - profile: The profile to use for the curve
    /// - Returns: Target RPM value
    func computeTargetRPM(for temp: Float, maxRPM: Float = 8000, profile: FanProfile) -> Float {
        let curve = profile.curve.sorted { $0.tempCelsius < $1.tempCelsius }

        guard !curve.isEmpty else { return maxRPM * 0.3 }

        // Below minimum temp: minimum RPM
        if temp <= curve[0].tempCelsius {
            return maxRPM * curve[0].rpmPercent
        }

        // Above maximum temp: maximum RPM
        if temp >= curve[curve.count - 1].tempCelsius {
            return maxRPM * curve[curve.count - 1].rpmPercent
        }

        // Find surrounding points and interpolate
        for i in 0..<(curve.count - 1) {
            let current = curve[i]
            let next = curve[i + 1]

            if temp >= current.tempCelsius && temp < next.tempCelsius {
                let ratio = (temp - current.tempCelsius) / (next.tempCelsius - current.tempCelsius)
                let rpmPercent = current.rpmPercent + ratio * (next.rpmPercent - current.rpmPercent)
                return maxRPM * rpmPercent
            }
        }

        return maxRPM * 0.5
    }

    /// Evaluate sensors and apply hysteresis
    /// - Parameters:
    ///   - sensors: Current sensor readings
    ///   - fanMax: Maximum RPM for the fan
    /// - Returns: Recommended target RPM
    func evaluate(sensors: SensorReading, fanMax: Float) -> Float {
        let profile = activeProfile

        // Pick primary sensor value
        let temp = sensors.controlTemperature(for: profile.primarySensor) ?? 0

        // No curve may hold the fans back once the Mac is this hot.
        var targetRPM = sensors.overheated ? fanMax
            : computeTargetRPM(for: temp, maxRPM: fanMax, profile: profile)

        // Apply hysteresis: only allow RPM increases immediately,
        // but delay decreases by checking elapsed time
        let now = Date()
        let timeSinceLastDecrease = now.timeIntervalSince(lastRPMDecreaseTime)

        if targetRPM < (sensors.lastComputedRPM ?? targetRPM) {
            // We want to decrease RPM
            if timeSinceLastDecrease > Double(profile.hysteresisDegrees) {
                // Enough time has passed; allow the decrease
                lastRPMDecreaseTime = now
            } else {
                // Maintain previous RPM
                targetRPM = sensors.lastComputedRPM ?? targetRPM
            }
        } else {
            // Increase: apply immediately
            lastRPMDecreaseTime = now
        }

        return targetRPM
    }

    /// Switch active profile
    func switchProfile(_ profile: FanProfile) {
        manualFailure = nil
        let previousID = activeProfile.id
        clearTimedMax()
        // Commit selection and override policy together. Do not briefly apply
        // the previous manual selection when returning from an app rule.
        if profile.usesAutomaticFanControl && (hasEnabledRules || matchingProfile != nil) {
            rulesPaused = true
        }
        selectedProfile = profile
        lastRPMDecreaseTime = Date()
        notifyIfActiveProfileChanged(from: previousID, userSelected: true)
    }

    func resumeRules() {
        let previousID = activeProfile.id
        rulesPaused = false
        lastRPMDecreaseTime = Date()
        notifyIfActiveProfileChanged(from: previousID)
    }

    func applyRuleOverride(_ profile: FanProfile?, appName: String? = nil) {
        let previousID = activeProfile.id
        matchingProfile = profile
        matchingApp = appName
        guard !rulesPaused else { return }
        lastRPMDecreaseTime = Date()
        notifyIfActiveProfileChanged(from: previousID)
    }

    private func notifyIfActiveProfileChanged(from previousID: UUID, userSelected: Bool = false) {
        let changed = activeProfile.id != previousID
        if changed { boost = .off }
        // App rules and wake events never re-arm cooling. A manual selection
        // still waits for a fresh control poll and confirmed Auto.
        if userSelected, activeProfile.isAdaptive, prefersBoost, boost == .off {
            boost = .armed
        }
        guard changed else { return }
        NotificationCenter.default.post(name: .chillActiveProfileDidChange, object: self)
    }
}
