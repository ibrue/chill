import Foundation
import Observation

protocol FanControlling: AnyObject {
    var activeProfileName: String { get set }
    var hasAutoAcknowledgement: Bool { get }
    var isHelperConnected: Bool { get }
    var isManualMode: Bool { get }
    func setFanMode(manual: Bool, fanIndex: Int, targetRPM: Float, completion: @escaping (Bool) -> Void)
    func setAutoMode(completion: @escaping (Bool) -> Void)
}

extension FanController: FanControlling {}

/// Limits automatic retries, so a Mac that keeps refusing control settles on
/// macOS Auto instead of switching back and forth.
struct RecoveryBudget {
    static let limit = 3
    static let window: TimeInterval = 600
    private var recent: [TimeInterval] = []

    mutating func claim(at uptime: TimeInterval) -> Bool {
        recent.removeAll { uptime - $0 >= Self.window }
        guard recent.count < Self.limit else { return false }
        recent.append(uptime)
        return true
    }
}

/// Bridges sensor readings + active profile to fan writes via the helper.
///
/// Reacts to sensor and profile changes. When the user selects Auto, releases
/// control once and stays idle.
@Observable
final class ProfileApplier {
    private let sensorManager: SensorManager
    private let profileEngine: ProfileEngine
    private let fanController: FanControlling

    private var observers: [NSObjectProtocol] = []
    private var lastComputedRPM: Float?
    private var lastSentTargets: [Float]?
    private var lastObservedProfileID: UUID?
    private var wasAutomatic = false
    private var commandInFlight = false
    private var profileGeneration: UInt64 = 0
    private var manualDeadline: DispatchWorkItem?
    /// True from the first manual request until Auto is requested.
    private var holdsManual = false
    /// Control has worked since this profile was selected. Only then is a
    /// later failure worth retrying.
    private var manualConfirmed = false
    private var manualRecovery = RecoveryBudget()
    private var manualRetry: DispatchWorkItem?
    private var temperatureDeadline: DispatchWorkItem?
    private var activity: NSObjectProtocol?
    private var pendingTargets: [Float]?
    private var boostRamp: AdaptiveBoostRamp?
    private var outstandingBoostCommands = 0
    private var boostUsesGPU = false
    private var boostGeneration: UInt64 = 0
    private var boostDeadline: DispatchWorkItem?
    private var boostConfirmed = false
    private var boostRecovery = RecoveryBudget()
    private var boostRetryAt: TimeInterval = 0
    private let recoveryDelay: TimeInterval
    private let commandLimit: TimeInterval
    private let temperatureLimit: TimeInterval

    /// Small curve movements accumulate until they are meaningful to the fan.
    private let minimumTargetChange: Float = 50

    init(sensorManager: SensorManager, profileEngine: ProfileEngine, fanController: FanControlling,
         recoveryDelay: TimeInterval = 30, commandLimit: TimeInterval = ChillConstants.fanCommandDeadline,
         temperatureLimit: TimeInterval = ChillConstants.temperatureDeadline) {
        self.sensorManager = sensorManager
        self.profileEngine = profileEngine
        self.fanController = fanController
        self.recoveryDelay = recoveryDelay
        self.commandLimit = commandLimit
        self.temperatureLimit = temperatureLimit
    }

    func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: .chillSensorReadingsDidUpdate, object: sensorManager, queue: .main) { [weak self] _ in
                self?.applyCurrentReading(force: false)
            },
            center.addObserver(forName: .chillActiveProfileDidChange, object: profileEngine, queue: .main) { [weak self] _ in
                self?.activeProfileChanged()
            },
            center.addObserver(forName: .chillMonitorUnavailable, object: sensorManager, queue: .main) { [weak self] _ in
                self?.endBoost(.failed, failure: "Sensor readings lost or stale", recoverable: true)
            },
            center.addObserver(forName: .chillBoostDisabled, object: profileEngine, queue: .main) { [weak self] _ in
                self?.endBoost(.off)
            },
        ]
        activeProfileChanged()
    }

    func stop(releasingOnQuit: Bool = false) {
        cancelManualCommands()
        holdsManual = false
        manualRetry?.cancel()
        manualRetry = nil
        let center = NotificationCenter.default
        observers.forEach(center.removeObserver)
        observers.removeAll()
        // AppDelegate already performs a synchronous Auto request on quit.
        endBoost(.off, release: !releasingOnQuit)
        updateActivity()
    }

    /// macOS slows the timers of idle background apps. That would delay sensor
    /// polls while Chill is the one controlling the fans.
    private func updateActivity() {
        let needed = holdsManual || boostRamp != nil
        if needed, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "Controlling the fans")
        } else if !needed, let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }

    private func cancelManualCommands() {
        profileGeneration &+= 1
        manualDeadline?.cancel()
        temperatureDeadline?.cancel()
        commandInFlight = false
        pendingTargets = nil
        lastSentTargets = nil
        lastComputedRPM = nil
    }

    /// Hand the fans to macOS but keep the profile selected.
    private func pauseManual(_ reason: String) {
        cancelManualCommands()
        holdsManual = false
        updateActivity()
        profileEngine.pauseControl(reason)
        fanController.setAutoMode { _ in }
    }

    /// Control that worked before usually comes back, for example after sleep.
    /// A profile that never took control goes straight to Stock.
    private func manualFailed(fan: Int?) {
        guard manualConfirmed, manualRecovery.claim(at: ProcessInfo.processInfo.systemUptime) else {
            profileEngine.rejectManualProfile(fan: fan)
            return
        }
        pauseManual((fan.map { "Fan \($0) control unconfirmed" } ?? "Fan command timed out") + " · trying again")
        let retry = DispatchWorkItem { [weak self] in
            self?.manualRetry = nil
            self?.applyCurrentReading(force: true)
        }
        manualRetry = retry
        DispatchQueue.main.asyncAfter(deadline: .now() + recoveryDelay, execute: retry)
    }

    /// Never hold a fan at an old speed without a temperature to justify it.
    private func refreshTemperatureDeadline() {
        temperatureDeadline?.cancel()
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.holdsManual, !self.profileEngine.activeProfile.usesMaximumFanSpeed else { return }
            self.pauseManual("Waiting for temperature readings")
        }
        temperatureDeadline = task
        DispatchQueue.main.asyncAfter(deadline: .now() + temperatureLimit, execute: task)
    }

    private func activeProfileChanged() {
        let profile = profileEngine.activeProfile
        guard lastObservedProfileID != profile.id else { return }
        cancelManualCommands()
        manualRetry?.cancel()
        manualRetry = nil
        manualConfirmed = false
        manualRecovery = RecoveryBudget()
        profileEngine.pauseControl(nil)
        endBoost(.off)
        let needsRelease = !wasAutomatic
        wasAutomatic = profile.usesAutomaticFanControl
        lastObservedProfileID = profile.id
        fanController.activeProfileName = profile.name
        if profile.usesAutomaticFanControl {
            holdsManual = false
            updateActivity()
            // Preserve the initial release and every transition out of manual.
            // With no boost, Stock ↔ Adaptive requires no hardware activity.
            if needsRelease { fanController.setAutoMode { _ in } }
            return
        }
        applyCurrentReading(force: true)
    }

    private func applyCurrentReading(force: Bool) {
        let profile = profileEngine.activeProfile
        if profile.isAdaptive, profileEngine.boost.enabled {
            applyAdaptiveBoost()
            return
        }
        guard !profile.usesAutomaticFanControl, manualRetry == nil else { return }

        // The helper let go, for example after a restart. Send the targets again.
        if lastSentTargets != nil, !commandInFlight, !fanController.isManualMode { lastSentTargets = nil }

        let reading = sensorManager.currentReading(lastComputedRPM: lastComputedRPM)
        // Skip if we have no real sensor data yet; the helper readSensors
        // populates these on the first XPC round-trip.
        guard reading.controlTemperature(for: profile.primarySensor) != nil else { return }

        fanController.activeProfileName = profile.name

        // Fanless Macs (e.g. MacBook Air) report 0 fans: there is nothing to
        // drive, so Chill just monitors temperatures. Don't issue fan writes.
        guard sensorManager.fanCount > 0 else { return }

        refreshTemperatureDeadline()

        let count = min(max(sensorManager.fanCount, 1), 2)
        let fan0Max = sensorManager.fan0MaxRPM
        let fan0Target = profileEngine.evaluate(sensors: reading, fanMax: fan0Max)
        lastComputedRPM = fan0Target

        // Preserve the curve percentage while respecting each fan's individual
        // hardware maximum. This matters most for Max because the two fans in a
        // MacBook Pro often have different F0Mx/F1Mx values.
        let targetFraction = fan0Max > 0 ? min(1, max(0, fan0Target / fan0Max)) : 1
        var targets = [fan0Target]
        if count > 1 {
            targets.append(sensorManager.fan1MaxRPM * targetFraction)
        }

        if !force, let lastSentTargets, !targetsDifferMeaningfully(targets, from: lastSentTargets) {
            return
        }

        sendTargets(targets)
    }

    /// Only called on a new sensor poll. Never enqueue a boost behind a manual
    /// command or use a smoothed temperature, power estimate or fallback RPM.
    private func applyAdaptiveBoost() {
        let heat = sensorManager.adaptiveHeat
        let snapshot = sensorManager.monitor
        guard fanController.isHelperConnected else {
            endBoost(.failed, failure: "Helper disconnected", recoverable: true)
            return
        }
        guard snapshot.cpu != nil, let temperature = heat.temperature, let sampleDate = heat.lastPoll else {
            endBoost(.failed, failure: "CPU temperature unavailable")
            return
        }
        guard !boostUsesGPU || snapshot.gpu != nil else {
            endBoost(.failed, failure: "GPU temperature unavailable")
            return
        }
        guard let limits = snapshot.confirmedFanLimits else {
            endBoost(.failed, failure: snapshot.fanControlIssue)
            return
        }
        if let ramp = boostRamp {
            guard limits == ramp.limits else { endBoost(.failed, failure: "Fan limits changed"); return }
            guard outstandingBoostCommands > 0 || fanController.isManualMode else {
                endBoost(.failed, failure: "Helper returned the fans to macOS", recoverable: true)
                return
            }
            guard heat.active else { endBoost(.armed); return }
            if snapshot.gpu != nil { boostUsesGPU = true }
            // Never queue ordinary steps behind slow replies. A new heat
            // spike can supersede a lower target on the helper's serial queue.
            if outstandingBoostCommands > 0 {
                guard temperature >= AdaptiveHeat.fullSpeedTemperature, ramp.targets != limits else { return }
            }
        } else {
            guard ProcessInfo.processInfo.systemUptime >= boostRetryAt,
                  heat.active, !heat.cooling, fanController.hasAutoAcknowledgement,
                  !commandInFlight, let ramp = AdaptiveBoostRamp(snapshot: snapshot) else { return }
            boostRamp = ramp
            updateActivity()
            boostUsesGPU = snapshot.gpu != nil
            profileEngine.updateBoost(.starting)
        }

        // Only acknowledged batches can extend the deadline.
        if outstandingBoostCommands == 0 { refreshBoostDeadline() }
        let previous = boostRamp?.targets ?? []
        boostRamp?.advance(temperature: temperature, at: sampleDate)
        guard let targets = boostRamp?.targets else { return }
        let changed = targets.indices.filter { previous.isEmpty || targets[$0] != previous[$0] }
        let wasIdle = outstandingBoostCommands == 0
        outstandingBoostCommands += changed.count
        if wasIdle, !changed.isEmpty { refreshBoostDeadline() }
        let generation = boostGeneration
        for index in changed {
            guard boostGeneration == generation else { return }
            fanController.setFanMode(manual: true, fanIndex: index, targetRPM: targets[index]) { [weak self] success in
                guard let self, self.boostGeneration == generation else { return }
                guard success, self.fanController.isHelperConnected else {
                    self.endBoost(.failed, failure: self.fanController.isHelperConnected
                                  ? "Fan \(index) command failed" : "Helper disconnected", recoverable: true)
                    return
                }
                self.outstandingBoostCommands -= 1
                if self.outstandingBoostCommands == 0 {
                    self.boostConfirmed = true
                    if self.profileEngine.boost == .starting { self.profileEngine.updateBoost(.active) }
                    self.refreshBoostDeadline()
                }
            }
        }
    }

    // Independent of the polling timer. Relinquish control if the helper
    // never answers the command or fresh polls stop arriving.
    private func refreshBoostDeadline() {
        boostDeadline?.cancel()
        let generation = boostGeneration
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.boostGeneration == generation else { return }
            self.endBoost(.failed, failure: self.outstandingBoostCommands > 0
                          ? "Fan command timed out" : "Sensor poll timed out", recoverable: true)
        }
        boostDeadline = task
        let limit = outstandingBoostCommands > 0 ? commandLimit : ChillConstants.boostPollDeadline
        DispatchQueue.main.asyncAfter(deadline: .now() + limit, execute: task)
    }

    private func endBoost(_ requested: ProfileEngine.BoostState, release: Bool = true, failure: String? = nil,
                          recoverable: Bool = false) {
        var state = requested
        if state == .failed, recoverable, boostRamp != nil, boostConfirmed {
            let now = ProcessInfo.processInfo.systemUptime
            if boostRecovery.claim(at: now) {
                state = .armed
                boostRetryAt = now + recoveryDelay
                profileEngine.noteBoostInterruption(failure ?? "Control unconfirmed")
            }
        }
        if state == .off || (state == .failed && boostRamp != nil) {
            boostConfirmed = false
            boostRecovery = RecoveryBudget()
            boostRetryAt = 0
        }
        guard boostRamp != nil else { return }
        boostGeneration &+= 1
        boostDeadline?.cancel()
        boostDeadline = nil
        boostRamp = nil
        outstandingBoostCommands = 0
        boostUsesGPU = false
        updateActivity()
        profileEngine.updateBoost(state, failure: failure)
        if release { fanController.setAutoMode { _ in } }
    }

    private func targetsDifferMeaningfully(_ targets: [Float], from previous: [Float]) -> Bool {
        guard targets.count == previous.count else { return true }
        return zip(targets, previous).contains { pair in
            abs(pair.0 - pair.1) >= minimumTargetChange
        }
    }

    private func sendTargets(_ targets: [Float]) {
        if commandInFlight {
            pendingTargets = targets
            return
        }

        commandInFlight = true
        holdsManual = true
        updateActivity()
        profileGeneration &+= 1
        let generation = profileGeneration
        var remaining = targets.count
        // A lost reply must not block all later profiles or leave one fan
        // under manual control. Only this batch can trip its deadline.
        let deadline = DispatchWorkItem { [weak self] in
            guard let self, self.profileGeneration == generation, self.commandInFlight else { return }
            self.manualFailed(fan: nil)
        }
        manualDeadline = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + commandLimit, execute: deadline)

        let completion: (Int, Bool) -> Void = { [weak self] fan, success in
            guard let self, self.profileGeneration == generation, self.commandInFlight else { return }
            guard success else {
                self.manualFailed(fan: fan)
                return
            }
            remaining -= 1
            guard remaining == 0 else { return }

            self.manualDeadline?.cancel()
            self.commandInFlight = false
            self.lastSentTargets = targets
            self.manualConfirmed = true
            self.profileEngine.pauseControl(nil)

            if let pending = self.pendingTargets {
                self.pendingTargets = nil
                if self.targetsDifferMeaningfully(pending, from: targets) {
                    self.sendTargets(pending)
                }
            }
        }

        for (fanIndex, target) in targets.enumerated() {
            guard generation == profileGeneration else { break }
            fanController.setFanMode(manual: true, fanIndex: fanIndex, targetRPM: target) { success in
                completion(fanIndex, success)
            }
        }
    }
}
