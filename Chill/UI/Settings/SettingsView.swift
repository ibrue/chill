import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(ChillSettingsStore.self) private var settingsStore
    @Environment(SensorManager.self) private var sensorManager
    @Environment(FanController.self) private var fanController
    @Environment(ProfileEngine.self) private var profileEngine
    @Environment(PowerMonitor.self) private var powerMonitor
    @Environment(AppMonitor.self) private var appMonitor

    @State private var selectedTab: SettingsTab = .overview

    enum SettingsTab: String, CaseIterable, Hashable {
        case overview = "Overview"
        case history = "History"
        case general = "General"
        case profiles = "Profiles"
        case appRules = "App Rules"
        case diagnostics = "Diagnostics"

        var icon: String {
            switch self {
            case .overview: return "gauge.with.dots.needle.67percent"
            case .history: return "chart.xyaxis.line"
            case .general: return "slider.horizontal.3"
            case .profiles: return "fan.fill"
            case .appRules: return "app.connected.to.app.below.fill"
            case .diagnostics: return "info.circle.fill"
            }
        }
    }

    var body: some View {
        ZStack {
            SettingsBackground()
            HStack(spacing: 0) {
                sidebar
                detail
            }
        }
        .fontDesign(.rounded)
        .frame(minWidth: 820, minHeight: 560)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 18) {
            BrandMark()
                .padding(.top, 18)
                .padding(.horizontal, 18)

            VStack(spacing: 6) {
                ForEach(SettingsTab.allCases, id: \.self) { tab in
                    SettingsTabButton(
                        tab: tab,
                        isSelected: selectedTab == tab,
                        action: { selectedTab = tab }
                    )
                }
            }
            .padding(.horizontal, 10)

            Spacer()

            GlassCard {
                VStack(alignment: .leading, spacing: 8) {
                    Label(fanController.isHelperConnected ? "Helper online" : "Helper offline", systemImage: fanController.isHelperConnected ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(fanController.isHelperConnected ? Brand.calmText : Brand.warmText)
                    Text(profileEngine.activeProfile.name)
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                    Text(profileEngine.ruleDescription)
                        .font(Brand.labelFont)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 14)
        }
        .frame(width: 196)
        .frame(maxHeight: .infinity)
        .background { GlassSurface(cornerRadius: 16) }
        .padding(8)
    }

    @ViewBuilder
    private var detail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                pageHeader
                switch selectedTab {
                case .overview:
                    OverviewSettingsPage()
                case .history:
                    MonitorHistoryView()
                case .general:
                    GeneralSettingsPage()
                case .profiles:
                    ProfilesSettingsPage()
                case .appRules:
                    AppRulesSettingsPage()
                case .diagnostics:
                    DiagnosticsSettingsPage()
                }
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var pageHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(selectedTab.rawValue, systemImage: selectedTab.icon)
                .font(.system(size: 24, weight: .semibold, design: .rounded))
            Text(headerSubtitle)
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
        }
    }

    private var headerSubtitle: String {
        switch selectedTab {
        case .overview: return "Live thermal state and quick profile switching."
        case .history: return "Raw readings from the past ten minutes. History stays in memory until you export it."
        case .general: return "Menu bar behavior, startup, and everyday preferences."
        case .profiles: return "Preview built-ins and tune custom fan curves."
        case .appRules: return "Automatically switch profiles when specific apps are active."
        case .diagnostics: return "Build, helper, and recovery controls."
        }
    }
}

private struct SettingsTabButton: View {
    let tab: SettingsView.SettingsTab
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: tab.icon)
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 18)
                Text(tab.rawValue)
                    .font(Brand.cardTitleFont)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? Brand.selectionFill : .clear)
            )
            .foregroundStyle(isSelected ? Brand.coolText : .primary)
        }
        .buttonStyle(.plain)
    }
}

private struct OverviewSettingsPage: View {
    @Environment(SensorManager.self) private var sensorManager
    @Environment(FanController.self) private var fanController
    @Environment(ProfileEngine.self) private var profileEngine
    @Environment(PowerMonitor.self) private var powerMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                StatusMetricCard(title: "CPU", value: temp(sensorManager.displayedCPU), icon: "cpu", tint: Brand.tierTextColor(for: sensorManager.displayedCPU))
                StatusMetricCard(title: "GPU", value: temp(sensorManager.displayedGPU), icon: "memorychip", tint: Brand.tierTextColor(for: sensorManager.displayedGPU))
                StatusMetricCard(title: "Keyboard", value: temp(sensorManager.displayedKeyboard), icon: "keyboard", tint: Brand.tierTextColor(for: sensorManager.displayedKeyboard))
                StatusMetricCard(title: "Battery", value: temp(sensorManager.displayedBattery), icon: "battery.75", tint: Brand.tierTextColor(for: sensorManager.displayedBattery))
                StatusMetricCard(title: sensorManager.isFanless ? "Fans" : "Fans · RPM", value: sensorManager.monitor.fanSummary, icon: "fan", tint: fanController.isManualMode ? Brand.warmText : Brand.coolText)
                StatusMetricCard(title: "Est. power", value: watts(sensorManager.systemWatts), icon: "bolt.fill", tint: Brand.warmText)
            }

            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("Active Profile", systemImage: profileEngine.activeProfile.sfSymbol)
                            .font(Brand.cardTitleFont)
                        Spacer()
                        Text(profileEngine.ruleDescription)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                    }

                    ActiveProfileStatus()
                    if !sensorManager.isFanless && !profileEngine.activeProfile.usesAutomaticFanControl {
                        FanCurveChart(curve: profileEngine.activeProfile.curve,
                                      currentTemp: sensorManager.curveTemperature(for: profileEngine.activeProfile.primarySensor))
                    }

                    if sensorManager.isFanless {
                        ProfilePill(profile: .auto, isSelected: profileEngine.activeProfile == .auto,
                                    action: { profileEngine.switchProfile(.auto) })
                    } else {
                        ProfilePillRow(profileEngine: profileEngine)
                    }
                }
            }

            HStack(spacing: 12) {
                StatusMetricCard(title: "Helper", value: fanController.isHelperConnected ? "Online" : "Offline", icon: fanController.isHelperConnected ? "checkmark.circle.fill" : "exclamationmark.triangle.fill", tint: fanController.isHelperConnected ? Brand.calmText : Brand.hotText)
                StatusMetricCard(title: "Power Source", value: powerMonitor.sourceLabel, icon: powerMonitor.isOnAC ? "powerplug.fill" : "battery.75", tint: powerMonitor.isOnAC ? Brand.coolText : Brand.calmText)
            }
        }
    }

    private func temp(_ value: Float) -> String {
        value > 0 ? "\(Int(value.rounded()))°C" : "-"
    }


    private func watts(_ value: Float?) -> String {
        value.map { String(format: "%.1f W", $0) } ?? "-"
    }
}

private struct GeneralSettingsPage: View {
    @Environment(UpdateController.self) private var updates
    @Environment(ChillSettingsStore.self) private var settingsStore
    @Environment(AlertCenter.self) private var alerts
    @State private var launchAtLoginEnabled = false
    @State private var launchStatusText = "Checking..."
    @State private var launchError: String?

    var body: some View {
        let store = settingsStore

        VStack(alignment: .leading, spacing: 14) {
            GlassCard {
                VStack(alignment: .leading, spacing: 14) {
                    SettingsSectionTitle(icon: "power", title: "Startup", detail: launchStatusText)

                    Toggle("Launch Chill at login", isOn: Binding(
                        get: { launchAtLoginEnabled },
                        set: { setLaunchAtLogin($0) }
                    ))
                    .toggleStyle(.switch)

                    if let launchError {
                        Text(launchError)
                            .font(Brand.labelFont)
                            .foregroundStyle(Brand.hotText)
                    }
                }
            }

            GlassCard {
                VStack(alignment: .leading, spacing: 14) {
                    SettingsSectionTitle(icon: "menubar.rectangle", title: "Menu Bar", detail: "Choose what Chill shows next to the tray icon.")

                    Picker("Menu bar display", selection: Bindable(store).menuBarDisplayMode) {
                        ForEach(MenuBarDisplayMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }

            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    SettingsSectionTitle(icon: "bell", title: "Alerts",
                                         detail: "At most one of each kind every ten minutes.")
                    Toggle("Fan control stops working", isOn: alertBinding(\.alertsOnFanFailure))
                    Toggle("CPU stays at 95°C or above for 30 seconds", isOn: alertBinding(\.alertsOnHighTemperature))
                    if alerts.isBlocked && (store.alertsOnFanFailure || store.alertsOnHighTemperature) {
                        HStack {
                            Text("Notifications for Chill are off in System Settings.")
                                .font(Brand.labelFont)
                                .foregroundStyle(Brand.warmText)
                            Button("Open System Settings", action: alerts.openNotificationSettings)
                                .buttonStyle(.link)
                        }
                    }
                }
                .toggleStyle(.switch)
            }

            if updates.isUpdaterEnabled {
                GlassCard {
                    VStack(alignment: .leading, spacing: 12) {
                        SettingsSectionTitle(icon: "arrow.down.circle", title: "Updates",
                                             detail: "Installing a helper update requires administrator approval.")
                        Toggle("Check for updates automatically", isOn: Binding(
                            get: { updates.automaticChecks }, set: updates.setAutomaticChecks))
                        Toggle("Download updates automatically", isOn: Binding(
                            get: { updates.automaticChecks && updates.automaticDownloads },
                            set: updates.setAutomaticDownloads))
                            .disabled(!updates.automaticChecks)
                        Button("Check for Updates…", action: updates.checkForUpdates)
                            .disabled(!updates.canCheckForUpdates)
                    }
                    .toggleStyle(.switch)
                }
            }
        }
        .onAppear {
            refreshLaunchAtLogin()
            alerts.refreshPermission()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            alerts.refreshPermission()
        }
    }

    private func alertBinding(_ key: ReferenceWritableKeyPath<ChillSettingsStore, Bool>) -> Binding<Bool> {
        Binding(get: { settingsStore[keyPath: key] }, set: { enabled in
            settingsStore[keyPath: key] = enabled
            if enabled { alerts.requestPermission() }
        })
    }

    private func refreshLaunchAtLogin() {
        let status = SMAppService.mainApp.status
        launchAtLoginEnabled = status == .enabled
        switch status {
        case .enabled:
            launchStatusText = "Enabled"
        case .requiresApproval:
            launchStatusText = "Requires approval in System Settings"
        case .notRegistered:
            launchStatusText = "Not enabled"
        case .notFound:
            launchStatusText = "App service not found"
        @unknown default:
            launchStatusText = "Unknown"
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchError = nil
        } catch {
            launchError = error.localizedDescription
        }
        refreshLaunchAtLogin()
    }
}

private struct ProfilesSettingsPage: View {
    @Environment(ChillSettingsStore.self) private var settingsStore
    @Environment(ProfileEngine.self) private var profileEngine
    @Environment(AppMonitor.self) private var appMonitor

    @State private var editingProfile: FanProfile?
    @State private var previewProfile: FanProfile?
    @State private var isCreatingProfile = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Built-ins")
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                Spacer()
                Button(action: { isCreatingProfile = true }) {
                    Label("New Profile", systemImage: "plus")
                }
            }

            Text("Stock leaves cooling to macOS. Adaptive watches CPU and GPU temperatures and power use. Auto Boost ramps up after four seconds at 81°C and requests full speed at 95°C.")
                .font(.callout).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 12)], spacing: 12) {
                ForEach(FanProfile.allBuiltIn.filter { !$0.usesAutomaticFanControl }) { profile in
                    ProfileCard(
                        profile: profile,
                        isActive: profileEngine.activeProfile.id == profile.id,
                        badge: "Built-in",
                        primaryActionTitle: "Preview",
                        primaryAction: { previewProfile = profile },
                        secondaryActionTitle: "Duplicate",
                        secondaryAction: {
                            editingProfile = settingsStore.duplicateProfile(profile)
                            appMonitor.reloadRulesAndEvaluate()
                        }
                    )
                }
            }

            Text("Custom")
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .padding(.top, 4)

            if settingsStore.customProfiles.isEmpty {
                EmptyStateCard(icon: "slider.horizontal.below.fan", title: "No custom profiles yet", detail: "Duplicate a built-in profile or create a new curve.")
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 12)], spacing: 12) {
                    ForEach(settingsStore.customProfiles) { profile in
                        ProfileCard(
                            profile: profile,
                            isActive: profileEngine.activeProfile.id == profile.id,
                            badge: "Custom",
                            primaryActionTitle: "Edit",
                            primaryAction: { editingProfile = profile },
                            secondaryActionTitle: "Duplicate",
                            secondaryAction: {
                                editingProfile = settingsStore.duplicateProfile(profile)
                                appMonitor.reloadRulesAndEvaluate()
                            },
                            destructiveActionTitle: "Delete",
                            destructiveAction: {
                                settingsStore.deleteProfile(profile)
                                if profileEngine.selectedProfile.id == profile.id {
                                    profileEngine.switchProfile(.auto)
                                }
                                appMonitor.reloadRulesAndEvaluate()
                            }
                        )
                    }
                }
            }
        }
        .sheet(item: $editingProfile) { profile in
            ProfileEditorView(profile: profile) { saved in
                _ = settingsStore.saveProfile(saved)
                appMonitor.reloadRulesAndEvaluate()
            }
        }
        .sheet(item: $previewProfile) { profile in
            ProfileEditorView(profile: profile, isReadOnly: true)
        }
        .sheet(isPresented: $isCreatingProfile) {
            NewProfileView { saved in
                _ = settingsStore.saveProfile(saved)
                appMonitor.reloadRulesAndEvaluate()
            }
        }
    }
}

private struct AppRulesSettingsPage: View {
    @Environment(ProfileEngine.self) private var profileEngine
    @Environment(SensorManager.self) private var sensors
    @Environment(ChillSettingsStore.self) private var settingsStore
    @Environment(AppMonitor.self) private var appMonitor

    @State private var editingRule: AppRule?
    @State private var isAddingRule = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Rules")
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                Spacer()
                if profileEngine.rulesPaused {
                    Text("Rules paused").foregroundStyle(.secondary)
                    Button("Resume rules") { profileEngine.resumeRules() }
                }
                Button(action: { isAddingRule = true }) {
                    Label("Add Rule", systemImage: "plus")
                }
            }

            if settingsStore.appRules.isEmpty {
                EmptyStateCard(icon: "app.badge", title: "No app rules yet", detail: "Add an app to make Chill switch profiles automatically while that app is active.")
            } else {
                VStack(spacing: 10) {
                    ForEach(settingsStore.appRules) { rule in
                        AppRuleRow(
                            rule: rule,
                            profile: settingsStore.profile(withID: rule.profileID),
                            onToggle: { enabled in
                                settingsStore.setRule(rule, enabled: enabled)
                                appMonitor.reloadRulesAndEvaluate()
                            },
                            onEdit: { editingRule = rule },
                            onDelete: {
                                settingsStore.deleteRule(rule)
                                appMonitor.reloadRulesAndEvaluate()
                            }
                        )
                    }
                }
            }
        }
        .sheet(isPresented: $isAddingRule) {
            NewAppRuleView(
                profiles: sensors.isFanless ? [.auto] : settingsStore.allProfiles,
                existingRules: settingsStore.appRules,
                onSave: saveRule
            )
        }
        .sheet(item: $editingRule) { rule in
            NewAppRuleView(
                existingRule: rule,
                profiles: sensors.isFanless ? [.auto] : settingsStore.allProfiles,
                existingRules: settingsStore.appRules,
                onSave: saveRule
            )
        }
    }

    private func saveRule(_ rule: AppRule) {
        _ = settingsStore.saveRule(rule)
        appMonitor.reloadRulesAndEvaluate()
    }
}

private struct DeveloperTestCard: View {
    @Environment(FanController.self) private var fanController
    @Environment(ProfileEngine.self) private var profileEngine
    @State private var running: Task<Void, Never>?
    @State private var report: DeveloperTest.Report?
    @State private var copied = false
    @State private var expanded = false

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 16) {
                    SettingsSectionTitle(
                        icon: "stethoscope", title: "Developer Test",
                        detail: "Checks the helper, fans and temperatures. No fan changes or uploads."
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button(action: runTest) {
                        Label("Run & Copy Report", systemImage: "doc.on.doc")
                            .opacity(running == nil ? 1 : 0)
                            .overlay {
                                if running != nil {
                                    HStack {
                                        ProgressView().controlSize(.small)
                                        Text("Checking…")
                                    }
                                }
                            }
                    }
                    .buttonStyle(.borderedProminent)
                    .fixedSize()
                    .disabled(running != nil)
                    .accessibilityLabel(running == nil ? "Run and copy report" : "Checking sensors")
                }
                if let report {
                    Divider()
                    DisclosureGroup(isExpanded: $expanded) {
                        ScrollView {
                            Text(verbatim: report.text)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                        }
                        .frame(height: 180)
                        .background(Brand.raisedFill, in: RoundedRectangle(cornerRadius: 8))
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Label(copied ? "Report copied" : "Report ready · select the text to copy",
                                  systemImage: copied ? "checkmark.circle" : "doc.text")
                            Text(report.summary)
                                .font(Brand.labelFont)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .onDisappear {
            running?.cancel()
            running = nil
        }
    }

    @MainActor private func runTest() {
        guard running == nil else { return }
        let context = DeveloperTest.Context(
            profile: FanProfile.allBuiltIn.first { $0.id == profileEngine.activeProfile.id }?.name ?? "Custom",
            boost: String(describing: profileEngine.boost),
            controlStatus: fanController.controlStatus,
            lastBoostFailure: profileEngine.lastBoostFailure,
            manualFailure: profileEngine.manualFailure
        )
        let previousChange = NSPasteboard.general.changeCount
        report = nil
        copied = false
        expanded = false
        running = Task { @MainActor in
            let result = await DeveloperTest.run(context: context, readHelper: fanController.readDiagnosticSnapshot(completion:),
                                                 readPower: { await PowerFlowReader.diagnose() })
            guard !Task.isCancelled else { return }
            running = nil
            report = result
            // Don't overwrite something the user copied while waiting for the helper.
            let clipboard = NSPasteboard.general
            if clipboard.changeCount == previousChange {
                clipboard.prepareForNewContents(with: .currentHostOnly)
                copied = clipboard.setString(result.text, forType: .string)
            }
            expanded = !copied
        }
    }
}

private struct DiagnosticsSettingsPage: View {
    @Environment(SensorManager.self) private var sensors
    @Environment(FanController.self) private var fanController
    @Environment(ProfileEngine.self) private var profileEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DeveloperTestCard()

            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    SettingsSectionTitle(icon: "info.circle.fill", title: "About Chill", detail: Brand.tagline)
                    InfoRow(label: "Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0")
                    InfoRow(label: "Build", value: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "Debug")
                    InfoRow(label: "Temperatures", value: sensors.monitor.temperatures.isEmpty ? "Unavailable" : "\(sensors.monitor.temperatures.count) of 4")
                    if let gpu = sensors.monitor.supplementalGPU {
                        InfoRow(label: "GPU sensor", value: "\(gpu.key) · experimental, display only")
                    }
                    InfoRow(label: "Fan speeds", value: sensors.monitor.fanStatus)
                    if let issue = sensors.monitor.fanControlIssue, !sensors.isFanless {
                        InfoRow(label: "Auto Boost input", value: issue)
                    }
                    if let failure = profileEngine.lastBoostFailure {
                        InfoRow(label: "Last boost stop", value: "\(failure.date.formatted(date: .omitted, time: .standard)) · \(failure.reason)")
                    }
                    if let failure = profileEngine.manualFailure {
                        InfoRow(label: "Manual control", value: failure)
                    }
                    InfoRow(label: "Bundle", value: Bundle.main.bundleIdentifier ?? ChillConstants.appBundleID)
                }
            }

            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    SettingsSectionTitle(icon: "wrench.and.screwdriver.fill", title: "Recovery", detail: fanController.isHelperConnected ? "Helper is connected." : "Helper is not connected.")

                    HStack(spacing: 10) {
                        Button {
                            let alreadyAutomatic = profileEngine.activeProfile.usesAutomaticFanControl && !profileEngine.boost.controlling
                            profileEngine.switchProfile(.auto)
                            // The applier handles manual → Stock. Allow an explicit
                            // recovery retry even if Stock was already selected.
                            if alreadyAutomatic { fanController.setAutoMode { _ in } }
                        } label: {
                            Label("Reset Fans to Auto", systemImage: "arrow.counterclockwise")
                        }

                        if let diagnosticsURL {
                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([diagnosticsURL])
                            } label: {
                                Label("Reveal Diagnostics", systemImage: "doc.text.magnifyingglass")
                            }
                        }
                    }

                    Text(fanController.controlStatus)
                        .font(Brand.labelFont)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var diagnosticsURL: URL? {
        let candidates = [
            URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/Chill"),
            URL(fileURLWithPath: "/tmp/chill-release-smoke.log"),
            URL(fileURLWithPath: "/tmp/chill-icon-smoke.log"),
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

private struct ProfileCard: View {
    let profile: FanProfile
    let isActive: Bool
    let badge: String
    let primaryActionTitle: String
    let primaryAction: () -> Void
    let secondaryActionTitle: String
    let secondaryAction: () -> Void
    var destructiveActionTitle: String?
    var destructiveAction: (() -> Void)?

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(profile.name, systemImage: profile.sfSymbol)
                        .font(Brand.cardTitleFont)
                    Spacer()
                    Text(isActive ? "Active" : badge)
                        .font(Brand.labelFont)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(isActive ? Brand.selectionFill : Brand.raisedFill, in: Capsule())
                }

                FanCurveChart(curve: profile.curve, currentTemp: 0, height: 92)

                HStack(spacing: 8) {
                    Button(primaryActionTitle, action: primaryAction)
                    Button(secondaryActionTitle, action: secondaryAction)
                    Spacer()
                    if let destructiveActionTitle, let destructiveAction {
                        Button(destructiveActionTitle, role: .destructive, action: destructiveAction)
                    }
                }
                .buttonStyle(.borderless)
            }
        }
    }
}

private struct AppRuleRow: View {
    let rule: AppRule
    let profile: FanProfile?
    let onToggle: (Bool) -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        GlassCard {
            HStack(spacing: 12) {
                Image(nsImage: appIcon)
                    .resizable()
                    .frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(rule.appName)
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                    Text(rule.bundleID)
                        .font(Brand.labelFont)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if let profile {
                    Label(profile.name, systemImage: profile.sfSymbol)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(Brand.coolText)
                } else {
                    Text("Missing profile")
                        .font(Brand.labelFont)
                        .foregroundStyle(Brand.hotText)
                }

                Toggle("", isOn: Binding(get: { rule.enabled }, set: onToggle))
                    .toggleStyle(.switch)
                    .labelsHidden()

                Button(action: onEdit) {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.borderless)
                .help("Edit rule")

                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Delete rule")
            }
        }
    }

    private var appIcon: NSImage {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: rule.bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSWorkspace.shared.icon(for: UTType.applicationBundle)
    }
}

private struct StatusMetricCard: View {
    let title: String
    let value: String
    let icon: String
    let tint: Color

    var body: some View {
        GlassCard {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 24, height: 24)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(Brand.labelFont)
                        .foregroundStyle(.secondary)
                    Text(value)
                        .foregroundStyle(tint)
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
            }
        }
    }
}

private struct SettingsSectionTitle: View {
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Brand.coolText)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Brand.cardTitleFont)
                Text(detail)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct EmptyStateCard: View {
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        GlassCard(padding: 18) {
            VStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Brand.coolText)
                Text(title)
                    .font(Brand.cardTitleFont)
                Text(detail)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

private struct InfoRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .textSelection(.enabled)
        }
        .font(.system(size: 12, weight: .medium, design: .rounded))
    }
}

#Preview {
    SettingsView()
        .environment(ChillSettingsStore())
        .environment(SensorManager())
        .environment(FanController())
        .environment(ProfileEngine())
        .environment(PowerMonitor())
        .environment(UpdateController())
        .environment(AppMonitor(settingsStore: ChillSettingsStore(), profileEngine: ProfileEngine()))
}
