import Foundation
import Observation
import AppKit

/// Monitors active app and triggers profiles based on rules
@Observable
final class AppMonitor {
    private let settingsStore: ChillSettingsStore
    private let profileEngine: ProfileEngine
    private var appRules: [AppRule] = []
    /// The app the user is working in. Opening Chill does not change it.
    private var currentApp: String?
    private let ownBundleID: String

    init(settingsStore: ChillSettingsStore, profileEngine: ProfileEngine,
         ownBundleID: String = Bundle.main.bundleIdentifier ?? ChillConstants.appBundleID,
         frontmostApp: String? = NSWorkspace.shared.frontmostApplication?.bundleIdentifier) {
        self.ownBundleID = ownBundleID
        self.settingsStore = settingsStore
        self.profileEngine = profileEngine
        setupNotifications()
        if frontmostApp != ownBundleID { currentApp = frontmostApp }
        reloadRulesAndEvaluate()
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    // MARK: - Setup

    private func setupNotifications() {
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(appDidActivate),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )

        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(appDidDeactivate),
            name: NSWorkspace.didDeactivateApplicationNotification,
            object: nil
        )

        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(appDidTerminate),
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil
        )
    }

    // MARK: - Rule Management

    func reloadRules() {
        appRules = settingsStore.appRules
        profileEngine.hasEnabledRules = appRules.contains(where: \.enabled)
    }

    func reloadRulesAndEvaluate() {
        reloadRules()
        if let currentApp {
            checkAndApplyRules(for: currentApp)
        } else {
            clearRuleOverride()
        }
    }

    func saveAppRules(_ rules: [AppRule]) {
        for rule in rules {
            _ = settingsStore.saveRule(rule)
        }
        reloadRulesAndEvaluate()
    }

    // MARK: - App Monitoring

    @objc private func appDidActivate(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
            return
        }

        activated(app.bundleIdentifier ?? "")
    }

    func activated(_ bundleID: String) {
        guard bundleID != ownBundleID else { return }
        currentApp = bundleID
        checkAndApplyRules(for: bundleID)
    }

    /// The app can quit while Chill is in front, with no other app activating.
    @objc private func appDidTerminate(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        if let bundleID = app?.bundleIdentifier { terminated(bundleID) }
    }

    func terminated(_ bundleID: String) {
        guard bundleID == currentApp,
              NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).allSatisfy(\.isTerminated)
        else { return }
        currentApp = nil
        clearRuleOverride()
    }

    @objc private func appDidDeactivate(_ notification: Notification) {
        if NSWorkspace.shared.frontmostApplication == nil {
            currentApp = nil
            clearRuleOverride()
        }
    }

    private func checkAndApplyRules(for bundleID: String) {
        // Find matching rule
        for rule in appRules {
            if rule.enabled && rule.bundleID == bundleID {
                // Load the profile by ID
                if let profile = settingsStore.profile(withID: rule.profileID) ?? FanProfile.load(withID: rule.profileID) {
                    profileEngine.applyRuleOverride(profile, appName: rule.appName)
                    return
                }
            }
        }

        clearRuleOverride()
    }

    private func clearRuleOverride() {
        profileEngine.applyRuleOverride(nil)
    }
}
