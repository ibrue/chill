import Foundation
import Observation

/// Lives across transient popovers so closing one during a change neither
/// forgets the result nor issues a second request.
@Observable
final class EnergyController {
    private let queue = DispatchQueue(label: "com.chill.energy", qos: .utility)
    private(set) var settings = EnergySettings()
    private(set) var busy = false
    private(set) var message: String?

    func refresh() {
        guard !busy else { return }
        busy = true
        load()
    }

    func apply(_ choice: EnergySettings.Choice, using fans: FanController) {
        guard !busy, settings.modes[choice.source] != choice.mode,
              settings.arguments(for: choice) != nil else { return }
        busy = true
        message = nil
        fans.setEnergyMode(choice) { [weak self] saved in
            guard let self else { return }
            if !saved {
                self.message = fans.isHelperConnected
                    ? "Change unconfirmed. Check Battery settings."
                    : "Helper offline. Energy mode not changed."
            }
            self.load()
        }
    }

    private func load() {
        queue.async {
            let settings = EnergySettings.current()
            DispatchQueue.main.async {
                self.settings = settings
                self.busy = false
            }
        }
    }
}
