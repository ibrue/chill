import Foundation
import Observation
import Sparkle

@Observable
final class UpdateController: NSObject {
    /// True only when Sparkle is properly configured - i.e. the bundle carries a
    /// real EdDSA public key (`SUPublicEDKey`). Local and unsigned builds ship an
    /// empty key; starting Sparkle then fails with "The updater failed to start."
    /// every launch. When disabled, updates are off and the UI hides the control.
    let isUpdaterEnabled: Bool
    var canCheckForUpdates = false
    var lastCheckDate: Date?

    @ObservationIgnored
    private var updaterController: SPUStandardUpdaterController?

    @ObservationIgnored
    private var observations: [NSKeyValueObservation] = []

    private(set) var automaticChecks = false
    private(set) var automaticDownloads = false

    func setAutomaticChecks(_ enabled: Bool) {
        updaterController?.updater.automaticallyChecksForUpdates = enabled
    }

    func setAutomaticDownloads(_ enabled: Bool) {
        updaterController?.updater.automaticallyDownloadsUpdates = enabled
    }

    // Sparkle also updates these preferences from its own update window.
    private func refreshSettings() {
        guard let updater = updaterController?.updater else { return }
        canCheckForUpdates = updater.canCheckForUpdates
        automaticChecks = updater.automaticallyChecksForUpdates
        automaticDownloads = updater.automaticallyDownloadsUpdates
    }

    override init() {
        let edKey = (Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String) ?? ""
        isUpdaterEnabled = !edKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        super.init()

        // Don't start Sparkle without a signing key - it would throw at startup
        // and pop a "failed to start" alert on every launch.
        guard isUpdaterEnabled else { return }

        let controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        updaterController = controller

        refreshSettings()
        let properties: [KeyPath<SPUUpdater, Bool>] = [
            \.canCheckForUpdates, \.automaticallyChecksForUpdates, \.automaticallyDownloadsUpdates
        ]
        observations = properties.map { property in
            controller.updater.observe(property, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async { self?.refreshSettings() }
            }
        }
    }

    func checkForUpdates() {
        guard let updaterController else { return }
        lastCheckDate = Date()
        updaterController.checkForUpdates(nil)
    }
}
