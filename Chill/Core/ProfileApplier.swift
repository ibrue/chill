import Foundation
import Observation

protocol FanControlling: AnyObject {
    var activeProfileName: String { get set }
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
        ]
        activeProfileChanged()
    }

    func stop() {
        let center = NotificationCenter.default
        observers.forEach(center.removeObserver)
        observers.removeAll()
        pendingTargets = nil
    }

    private func activeProfileChanged() {
        let profile = profileEngine.activeProfile
        guard lastObservedProfileID != profile.id else { return }
        let needsRelease = !wasAutomatic
        wasAutomatic = profile.usesAutomaticFanControl
        lastObservedProfileID = profile.id
        lastComputedRPM = nil
        lastSentTargets = nil
        pendingTargets = nil
        fanController.activeProfileName = profile.name
        if profile.usesAutomaticFanControl {
            // Preserve the initial release and every transition out of manual.
            // Stock ↔ Adaptive alone must not cause hardware activity.
            if needsRelease { fanController.setAutoMode { _ in } }
            return
        }
        applyCurrentReading(force: true)
    }

    private func applyCurrentReading(force: Bool) {
        let profile = profileEngine.activeProfile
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
