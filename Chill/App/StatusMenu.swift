import AppKit

/// The menu shown by right-clicking or Control-clicking the menu bar icon.
/// Built fresh each time so its checkmarks and time left are current.
final class StatusMenu: NSObject {
    private let profileEngine: ProfileEngine
    private let settingsStore: ChillSettingsStore
    private let sensorManager: SensorManager
    private let openSettings: () -> Void

    init(profileEngine: ProfileEngine, settingsStore: ChillSettingsStore, sensorManager: SensorManager,
         openSettings: @escaping () -> Void) {
        self.profileEngine = profileEngine
        self.settingsStore = settingsStore
        self.sensorManager = sensorManager
        self.openSettings = openSettings
    }

    func make() -> NSMenu {
        let menu = NSMenu()
        if !sensorManager.isFanless {
            addProfiles(to: menu)
            menu.addItem(.separator())
            addTimedMax(to: menu)
            if profileEngine.rulesPaused {
                menu.addItem(item("Resume App Rules", #selector(resumeRules)))
            }
            menu.addItem(.separator())
        }
        menu.addItem(item("Settings…", #selector(showSettings), key: ","))
        menu.addItem(item("Quit Chill", #selector(quit), key: "q"))
        return menu
    }

    private func addProfiles(to menu: NSMenu) {
        for profile in settingsStore.allProfiles {
            let entry = item(profile.name, #selector(selectProfile(_:)))
            entry.representedObject = profile.id
            entry.state = profileEngine.timedMax == nil && profile.id == profileEngine.activeProfile.id ? .on : .off
            menu.addItem(entry)
        }
    }

    private func addTimedMax(to menu: NSMenu) {
        let timers = NSMenu()
        for minutes in ProfileEngine.timedMaxMinutes {
            let entry = item("\(minutes) Minutes", #selector(startTimedMax(_:)))
            entry.tag = minutes
            timers.addItem(entry)
        }
        let parent = NSMenuItem(title: "Max For", action: nil, keyEquivalent: "")
        parent.submenu = timers
        menu.addItem(parent)
        if let timer = profileEngine.timedMax {
            parent.state = .on
            let minutes = max(1, Int((timer.ends.timeIntervalSinceNow / 60).rounded(.up)))
            menu.addItem(item("End Timed Max (\(minutes) min left)", #selector(endTimedMax)))
        }
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
        entry.target = self
        return entry
    }

    @objc private func selectProfile(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID, let profile = settingsStore.profile(withID: id) else { return }
        profileEngine.switchProfile(profile)
    }

    @objc private func startTimedMax(_ sender: NSMenuItem) { profileEngine.startTimedMax(minutes: sender.tag) }
    @objc private func endTimedMax() { profileEngine.endTimedMax() }
    @objc private func resumeRules() { profileEngine.resumeRules() }
    @objc private func showSettings() { openSettings() }
    @objc private func quit() { NSApplication.shared.terminate(nil) }
}
