import Cocoa
import SwiftUI

class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem?
    private var sizedMode: MenuBarDisplayMode?
    private var popover: NSPopover?
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var localEventMonitor: Any?
    private var globalEventMonitor: Any?
    private var statusObservers: [NSObjectProtocol] = []
    private lazy var statusImage: NSImage? = {
        // Standalone builds may package the app without an asset catalog.
        let image = NSImage(named: "MenuBarIcon")
            ?? NSImage(systemSymbolName: "snowflake", accessibilityDescription: nil)
        image?.isTemplate = true
        image?.accessibilityDescription = "Chill"
        return image
    }()

    // Core objects owned by AppDelegate - injected into SwiftUI environment
    let settingsStore = ChillSettingsStore()
    let sensorManager = SensorManager(defaults: UserDefaults(suiteName: ChillConstants.suiteName) ?? .standard)
    let fanController = FanController()
    let profileEngine = ProfileEngine(defaults: UserDefaults(suiteName: ChillConstants.suiteName) ?? .standard)
    let powerMonitor = PowerMonitor()
    let energyController = EnergyController()
    let updateController = UpdateController()
    private(set) lazy var appMonitor = AppMonitor(
        settingsStore: settingsStore,
        profileEngine: profileEngine
    )
    private(set) lazy var profileApplier = ProfileApplier(
        sensorManager: sensorManager,
        profileEngine: profileEngine,
        fanController: fanController
    )
    private(set) lazy var alertCenter = AlertCenter(
        settingsStore: settingsStore,
        sensorManager: sensorManager,
        profileEngine: profileEngine
    )
    private lazy var statusMenu = StatusMenu(
        profileEngine: profileEngine,
        settingsStore: settingsStore,
        sensorManager: sensorManager,
        openSettings: { [weak self] in self?.showSettingsWindow() }
    )

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        setupMenuBar()
        _ = appMonitor

        // Wire sensor reads through the helper, and start the profile->fan loop.
        let powerReader = PowerFlowReader()
        sensorManager.attach(fanController: fanController, readFlow: { await powerReader.read(components: $0) }) { [weak powerMonitor] in
            powerMonitor?.source ?? .unknown
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil
        )
        profileApplier.start()
        alertCenter.onOpen = { [weak self] in
            guard let self, self.popover?.isShown != true else { return }
            self.togglePopover(nil)
        }
        alertCenter.start()
        startStatusUpdates()

        if !settingsStore.hasCompletedOnboarding {
            showOnboardingWindow()
        }
    }

    @objc private func willSleep(_ notification: Notification) {
        profileEngine.suspendBoostForSleep()
    }

    @objc private func didWake(_ notification: Notification) {
        sensorManager.didWake()
        profileEngine.endTimedMaxIfDue()
    }

    func applicationWillTerminate(_ notification: Notification) {
        let center = NotificationCenter.default
        statusObservers.forEach(center.removeObserver)
        statusObservers.removeAll()
        // Release fan control on quit so the helper doesn't pin manual mode.
        profileApplier.stop(releasingOnQuit: true)
        let group = DispatchGroup()
        group.enter()
        fanController.setAutoMode { _ in group.leave() }
        _ = group.wait(timeout: .now() + 1.0)
    }

    // MARK: - Menu Bar Setup

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = statusItem?.button {
            button.image = statusImage
            button.action = #selector(statusItemClicked(_:))
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        updateStatusItem()
    }

    /// Build the SwiftUI hierarchy only while the popover is visible. Keeping an
    /// NSHostingController alive after the popover closes makes Observation
    /// continue rendering every sensor update, even though no pixels are on
    /// screen.
    private func makePopover() -> NSPopover {
        let popover = NSPopover()
        let screen = statusItem?.button?.window?.screen ?? NSScreen.main
        let maxHeight = max(320, (screen?.visibleFrame.height ?? 900) - 28)
        let popoverView = PopoverView(maxHeight: maxHeight, onOpenSettings: { [weak self] in
            self?.showSettingsWindow()
        })
            .environment(settingsStore)
            .environment(sensorManager)
            .environment(fanController)
            .environment(profileEngine)
            .environment(powerMonitor)
            .environment(energyController)
            .environment(updateController)
            // An existing popover keeps its initial size when the profile
            // changes. Fit the new content without clipping the power controls.
            .onGeometryChange(for: CGSize.self) { $0.size } action: { [weak popover] size in
                guard size.width > 0, size.height > 0, popover?.contentSize != size else { return }
                popover?.contentSize = size
            }

        popover.behavior = .transient
        popover.delegate = self
        // Type-erase the root so popoverDidClose can replace it with EmptyView,
        // explicitly severing every Observation subscription before AppKit
        // caches or releases its transient popover window.
        let host = NSHostingController(rootView: AnyView(popoverView))
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        popover.contentSize = host.view.fittingSize
        self.popover = popover
        return popover
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        let event = NSApplication.shared.currentEvent
        let wantsMenu = event?.type == .rightMouseUp
            || (event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true)
        guard wantsMenu, let statusItem else {
            togglePopover(sender)
            return
        }
        closePopover(sender)
        // Attach the menu only while it is open so a left click still opens the popover.
        statusItem.menu = statusMenu.make()
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc func togglePopover(_ sender: Any?) {
        guard let button = statusItem?.button else { return }

        if popover?.isShown == true {
            closePopover(sender)
        } else {
            let popover = popover ?? makePopover()
            NSApplication.shared.activate()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            refreshSensorUIState()
            startEventMonitoring()
        }
    }

    @objc private func showSettingsWindow() {
        closePopover(nil)
        NSApplication.shared.activate()

        if let settingsWindow {
            settingsWindow.makeKeyAndOrderFront(nil)
            refreshSensorUIState()
            return
        }

        let settingsView = SettingsView()
            .environment(settingsStore)
            .environment(sensorManager)
            .environment(fanController)
            .environment(profileEngine)
            .environment(powerMonitor)
            .environment(appMonitor)
            .environment(updateController)
            .environment(alertCenter)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Chill Settings"
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        // AppKit owns the resizable window. Sensor values and tab contents
        // must not renegotiate its size after the window has been centered.
        let host = NSHostingController(rootView: settingsView)
        host.sizingOptions = []
        host.view.frame = NSRect(x: 0, y: 0, width: 860, height: 620)
        window.contentViewController = host
        window.contentMinSize = NSSize(width: 820, height: 560)
        window.setContentSize(host.view.frame.size)
        window.center()
        window.delegate = self
        settingsWindow = window
        window.makeKeyAndOrderFront(nil)
        refreshSensorUIState()
    }

    // MARK: - Onboarding

    private func showOnboardingWindow() {
        if let onboardingWindow {
            NSApplication.shared.activate()
            onboardingWindow.makeKeyAndOrderFront(nil)
            return
        }

        let onboardingView = OnboardingView(onFinish: { [weak self] in
            self?.completeOnboarding()
        })
            .environment(sensorManager)
            .environment(settingsStore)
            .environment(profileEngine)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 460),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: onboardingView)
        window.center()
        window.delegate = self
        onboardingWindow = window

        // An .accessory (menu-bar-only) app can't bring a real window to the
        // front; switch to .regular for the walkthrough and revert on close.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate()
        window.makeKeyAndOrderFront(nil)
        refreshSensorUIState()
    }

    private func completeOnboarding() {
        settingsStore.hasCompletedOnboarding = true
        onboardingWindow?.close() // windowWillClose reverts the activation policy
        // Point the user at the menu bar by popping the popover open.
        DispatchQueue.main.async { [weak self] in
            self?.togglePopover(nil)
        }
    }

    private func closePopover(_ sender: Any?) {
        popover?.performClose(sender)
        stopEventMonitoring()
    }

    private func startEventMonitoring() {
        stopEventMonitoring()

        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let popover = self.popover, popover.isShown else { return event }

            if event.window == popover.contentViewController?.view.window ||
                event.window == self.statusItem?.button?.window {
                return event
            }

            self.closePopover(event)
            return event
        }

        globalEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.popover?.isShown == true else { return }
            DispatchQueue.main.async { [weak self] in
                self?.closePopover(event)
            }
        }
    }

    private func stopEventMonitoring() {
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }

        if let globalEventMonitor {
            NSEvent.removeMonitor(globalEventMonitor)
            self.globalEventMonitor = nil
        }
    }

    func popoverDidShow(_ notification: Notification) {
        refreshSensorUIState()
    }

    func popoverDidClose(_ notification: Notification) {
        stopEventMonitoring()
        guard let closedPopover = notification.object as? NSPopover else { return }
        // Tear down the hosting graph so hidden views stop observing the
        // sensor stream and scheduling SwiftUI animations.
        if let hostingController = closedPopover.contentViewController as? NSHostingController<AnyView> {
            hostingController.rootView = AnyView(EmptyView())
            hostingController.view.removeFromSuperview()
            hostingController.view = NSView()
        }
        closedPopover.contentViewController = nil
        closedPopover.delegate = nil
        if popover === closedPopover {
            popover = nil
        }
        refreshSensorUIState()
    }

    func windowWillClose(_ notification: Notification) {
        let closing = notification.object as? NSWindow
        if closing === settingsWindow {
            settingsWindow = nil
        }
        if closing === onboardingWindow {
            // Closing the walkthrough (via Get Started or the close button)
            // counts as done; revert to menu-bar-only mode.
            settingsStore.hasCompletedOnboarding = true
            onboardingWindow = nil
            NSApplication.shared.setActivationPolicy(.accessory)
        }
        refreshSensorUIState()
    }

    private func refreshSensorUIState() {
        let hasVisibleUI = popover?.isShown == true
            || settingsWindow?.isVisible == true
            || onboardingWindow?.isVisible == true
        sensorManager.setUIUpdatesEnabled(hasVisibleUI, popupVisible: popover?.isShown == true)
    }

    private func startStatusUpdates() {
        guard statusObservers.isEmpty else { return }
        let center = NotificationCenter.default
        let notifications: [Notification.Name] = [
            .chillMonitorUnavailable, .chillSensorReadingsDidUpdate, .chillDisplayReadingsDidUpdate
        ]
        statusObservers = notifications.map { name in
            center.addObserver(forName: name, object: sensorManager, queue: .main) { [weak self] _ in
                guard let self, self.settingsStore.menuBarDisplayMode != .iconOnly else { return }
                self.updateStatusItem()
            }
        }
        statusObservers.append(center.addObserver(forName: .chillMenuBarDisplayModeDidChange,
                                                   object: settingsStore, queue: .main) { [weak self] _ in
            self?.updateStatusItem()
        })
        updateStatusItem()
    }

    // Match the sensor cadence, only relayout the menu bar when its text changes.
    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let imagePosition: NSControl.ImagePosition = settingsStore.menuBarDisplayMode == .iconOnly ? .imageOnly : .imageLeft
        if button.imagePosition != imagePosition {
            button.imagePosition = imagePosition
        }

        let title: String
        switch settingsStore.menuBarDisplayMode {
        case .iconOnly:
            title = ""
        case .temperature:
            title = sensorManager.displayedCPU > 0 ? "\(Int(sensorManager.displayedCPU.rounded()))°" : "-°"
        case .rpm:
            title = sensorManager.monitor.fan0.map(String.init) ?? "-"
        case .temperatureAndRPM:
            let temp = sensorManager.displayedCPU > 0 ? "\(Int(sensorManager.displayedCPU.rounded()))°" : "-°"
            let rpm = sensorManager.monitor.fan0.map(String.init) ?? "-"
            title = "\(temp) \(rpm)"
        }
        let mode = settingsStore.menuBarDisplayMode
        if sizedMode != mode {
            // Reserve the widest reading for this mode so 99° → 100° and
            // stopped fans cannot shift the menu item or its popup anchor.
            let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            button.font = font
            let sample: String
            switch mode {
            case .iconOnly: sample = ""
            case .temperature: sample = "125°"
            case .rpm: sample = "20000"
            case .temperatureAndRPM: sample = "125° 20000"
            }
            let width = (sample as NSString).size(withAttributes: [.font: font]).width
            statusItem?.length = sample.isEmpty ? NSStatusItem.squareLength
                : ceil(width + (button.image?.size.width ?? 0) + 18)
            sizedMode = mode
        }
        if button.title != title {
            button.title = title
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        togglePopover(nil)
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }
}
