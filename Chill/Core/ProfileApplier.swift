import Foundation
import Observation

protocol FanControlling: AnyObject {
    var activeProfileName: String { get set }
    var hasAutoAcknowledgement: Bool { get }
    var isHelperConnected: Bool { get }
    func setFanMode(manual: Bool, fanIndex: Int, targetRPM: Float, completion: @escaping (Bool) -> Void)
    func setAutoMode(completion: @escaping (Bool) -> Void)
}

extension FanController: FanControlling {}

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
    private var pendingTargets: [Float]?
    private var boostLimits: [Float]?
    private var boostUsesGPU = false
    private var boostGeneration: UInt64 = 0
    private var boostDeadline: DispatchWorkItem?

    /// Small curve movements accumulate until they are meaningful to the fan.
    private let minimumTargetChange: Float = 50

    init(sensorManager: SensorManager, profileEngine: ProfileEngine, fanController: FanControlling) {
        self.sensorManager = sensorManager
        self.profileEngine = profileEngine
        self.fanController = fanController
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
                self?.endBoost(.failed)
            },
            center.addObserver(forName: .chillBoostDisabled, object: profileEngine, queue: .main) { [weak self] _ in
                self?.endBoost(.off)
            },
        ]
        activeProfileChanged()
    }

    func stop(releasingOnQuit: Bool = false) {
        let center = NotificationCenter.default
        observers.forEach(center.removeObserver)
        observers.removeAll()
        pendingTargets = nil
        // AppDelegate already performs a synchronous Auto request on quit.
        endBoost(.off, release: !releasingOnQuit)
    }

    private func activeProfileChanged() {
        let profile = profileEngine.activeProfile
        guard lastObservedProfileID != profile.id else { return }
        endBoost(.off)
        let needsRelease = !wasAutomatic
        wasAutomatic = profile.usesAutomaticFanControl
        lastObservedProfileID = profile.id
        lastComputedRPM = nil
        lastSentTargets = nil
        pendingTargets = nil
        fanController.activeProfileName = profile.name
        if profile.usesAutomaticFanControl {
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
        guard !profile.usesAutomaticFanControl else { return }

        let reading = sensorManager.currentReading(lastComputedRPM: lastComputedRPM)
        // Skip if we have no real sensor data yet; the helper readSensors
        // populates these on the first XPC round-trip.
        if reading.cpuTemp == 0 && reading.gpuTemp == 0 && reading.keyboardTemp == 0 {
            return
        }

        fanController.activeProfileName = profile.name

        // Fanless Macs (e.g. MacBook Air) report 0 fans: there is nothing to
        // drive, so Chill just monitors temperatures. Don't issue fan writes.
        guard sensorManager.fanCount > 0 else { return }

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
        guard fanController.isHelperConnected, snapshot.cpu != nil,
              let limits = snapshot.confirmedFanLimits,
              !boostUsesGPU || snapshot.gpu != nil else {
            endBoost(.failed)
            return
        }
        if let boostLimits {
            guard limits == boostLimits else { endBoost(.failed); return }
            guard heat.active else { endBoost(.armed); return }
            if snapshot.gpu != nil { boostUsesGPU = true }
            // New samples cannot extend the initial acknowledgement deadline.
            if profileEngine.boost == .active { refreshBoostDeadline() }
            return
        }
        guard heat.active, !heat.cooling, let temperature = heat.temperature,
              fanController.hasAutoAcknowledgement, !commandInFlight else { return }

        // At 85°C and above Performance requests the verified maximum on
        // each fan. Hold that target through cooldown, then relinquish control.
        let targets = limits.map {
            profileEngine.computeTargetRPM(for: temperature, maxRPM: $0, profile: .performance)
        }
        guard targets == limits else { return }
        boostLimits = limits
        boostUsesGPU = snapshot.gpu != nil
        profileEngine.updateBoost(.starting)
        let generation = boostGeneration
        refreshBoostDeadline()
        var remaining = targets.count
        for (index, target) in targets.enumerated() {
            guard boostGeneration == generation else { return }
            fanController.setFanMode(manual: true, fanIndex: index, targetRPM: target) { [weak self] success in
                guard let self, self.boostGeneration == generation else { return }
                guard success, self.fanController.isHelperConnected else {
                    self.endBoost(.failed)
                    return
                }
                remaining -= 1
                if remaining == 0 { self.profileEngine.updateBoost(.active) }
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
            self.endBoost(.failed)
        }
        boostDeadline = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: task)
    }

    private func endBoost(_ state: ProfileEngine.BoostState, release: Bool = true) {
        guard boostLimits != nil else { return }
        boostGeneration &+= 1
        boostDeadline?.cancel()
        boostDeadline = nil
        boostLimits = nil
        boostUsesGPU = false
        profileEngine.updateBoost(state)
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
        var remaining = targets.count
        var allSucceeded = true

        let completion: (Bool) -> Void = { [weak self] success in
            guard let self else { return }
            allSucceeded = allSucceeded && success
            remaining -= 1
            guard remaining == 0 else { return }

            self.commandInFlight = false
            if allSucceeded {
                self.lastSentTargets = targets
            }

            if let pending = self.pendingTargets {
                self.pendingTargets = nil
                if self.lastSentTargets == nil || self.targetsDifferMeaningfully(pending, from: self.lastSentTargets ?? []) {
                    self.sendTargets(pending)
                }
            }
        }

        for (fanIndex, target) in targets.enumerated() {
            fanController.setFanMode(manual: true, fanIndex: fanIndex, targetRPM: target, completion: completion)
        }
    }
}
