import Cocoa
import SwiftUI

class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var localEventMonitor: Any?
    private var globalEventMonitor: Any?
    private var statusObservers: [NSObjectProtocol] = []
    private var statusUpdateWorkItem: DispatchWorkItem?
    private var lastStatusUpdate = Date.distantPast
    private let statusUpdateInterval: TimeInterval = 10
    private lazy var statusImage = NSImage(
        systemSymbolName: "thermometer.snowflake",
        accessibilityDescription: "Chill"
    )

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

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        setupMenuBar()
        _ = appMonitor

        // Wire sensor reads through the helper, and start the profile->fan loop.
        let powerReader = PowerFlowReader()
        sensorManager.attach(fanController: fanController, readFlow: { await powerReader.read() }) { [weak powerMonitor] in
            powerMonitor?.source ?? .unknown
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil
        )
        profileApplier.start()
        startStatusUpdates()

        if !settingsStore.hasCompletedOnboarding {
            showOnboardingWindow()
        }
    }

    @objc private func willSleep(_ notification: Notification) {
        if profileEngine.boost.enabled { profileEngine.setBoostEnabled(false) }
    }

    @objc private func didWake(_ notification: Notification) {
        sensorManager.didWake()
    }

    func applicationWillTerminate(_ notification: Notification) {
        let center = NotificationCenter.default
        statusObservers.forEach(center.removeObserver)
        statusObservers.removeAll()
        statusUpdateWorkItem?.cancel()
        statusUpdateWorkItem = nil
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
            button.action = #selector(togglePopover(_:))
            button.target = self
        }
        updateStatusItem()
    }

    /// Build the SwiftUI hierarchy only while the popover is visible. Keeping an
    /// NSHostingController alive after the popover closes makes Observation
    /// continue rendering every sensor update, even though no pixels are on
    /// screen.
    private func makePopover() -> NSPopover {
        let popover = NSPopover()
        let popoverView = PopoverView(onOpenSettings: { [weak self] in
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

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Chill Settings"
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: settingsView)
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

    func popoverDidClose(_ notification: Notification) {
        stopEventMonitoring()
        guard let closedPopover = notification.object as? NSPopover else { return }
        // Tear down the hosting graph so hidden views stop observing the
        // two-second sensor stream and scheduling SwiftUI animations.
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
        sensorManager.setUIUpdatesEnabled(hasVisibleUI)
    }

    private func startStatusUpdates() {
        guard statusObservers.isEmpty else { return }
        let center = NotificationCenter.default
        statusObservers = [
            center.addObserver(forName: .chillMonitorUnavailable, object: sensorManager, queue: .main) { [weak self] _ in
                self?.scheduleStatusItemUpdate()
            },
            center.addObserver(forName: .chillSensorReadingsDidUpdate, object: sensorManager, queue: .main) { [weak self] _ in
                self?.scheduleStatusItemUpdate()
            },
            center.addObserver(forName: .chillMenuBarDisplayModeDidChange, object: settingsStore, queue: .main) { [weak self] _ in
                self?.updateStatusItem()
            },
        ]
        updateStatusItem()
    }

    /// Menu-bar text does not need to relayout the system status bar at the
    /// two-second control cadence. Coalesce it independently while retaining
    /// the faster sensor stream for fan safety and visible Chill windows.
    private func scheduleStatusItemUpdate() {
        guard settingsStore.menuBarDisplayMode != .iconOnly else { return }
        // Show first readings and loss immediately. Coalesce numeric changes.
        if lastAvailability != statusAvailability {
            updateStatusItem()
            return
        }
        let delay = statusUpdateInterval - Date().timeIntervalSince(lastStatusUpdate)
        guard delay > 0 else {
            updateStatusItem()
            return
        }
        guard statusUpdateWorkItem == nil else { return }
        let workItem = DispatchWorkItem { [weak self] in
            self?.statusUpdateWorkItem = nil
            self?.updateStatusItem()
        }
        statusUpdateWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private var lastAvailability: [Bool] = []
    private var statusAvailability: [Bool] {
        switch settingsStore.menuBarDisplayMode {
        case .iconOnly: return []
        case .temperature: return [sensorManager.displayedCPU > 0]
        case .rpm: return [sensorManager.monitor.fan0 != nil]
        case .temperatureAndRPM: return [sensorManager.displayedCPU > 0, sensorManager.monitor.fan0 != nil]
        }
    }

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        statusUpdateWorkItem?.cancel()
        statusUpdateWorkItem = nil
        lastStatusUpdate = Date()
        lastAvailability = statusAvailability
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
