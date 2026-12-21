import AppKit
import Observation
import UserNotifications

/// Sends optional notifications. Never reads sensors or changes a profile.
@Observable
final class AlertCenter: NSObject, UNUserNotificationCenterDelegate {
    private let settingsStore: ChillSettingsStore
    private let sensorManager: SensorManager
    private let profileEngine: ProfileEngine
    @ObservationIgnored private var policy = AlertPolicy()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored var onOpen: () -> Void = {}

    /// True when macOS is blocking Chill's notifications.
    private(set) var isBlocked = false

    init(settingsStore: ChillSettingsStore, sensorManager: SensorManager, profileEngine: ProfileEngine) {
        self.settingsStore = settingsStore
        self.sensorManager = sensorManager
        self.profileEngine = profileEngine
        super.init()
    }

    func start() {
        guard observers.isEmpty else { return }
        UNUserNotificationCenter.current().delegate = self
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: .chillFanControlFailed, object: profileEngine, queue: .main) { [weak self] note in
                self?.fanControlFailed(note.userInfo?["reason"] as? String ?? "Fan control stopped")
            },
            center.addObserver(forName: .chillSensorReadingsDidUpdate, object: sensorManager, queue: .main) { [weak self] _ in
                self?.checkTemperature()
            },
            center.addObserver(forName: .chillMonitorUnavailable, object: sensorManager, queue: .main) { [weak self] _ in
                self?.policy.resetTemperature()
            },
        ]
    }

    /// Ask only when the user turns an alert on.
    func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] _, _ in
            self?.refreshPermission()
        }
    }

    func refreshPermission() {
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let blocked = settings.authorizationStatus == .denied
            DispatchQueue.main.async { self?.isBlocked = blocked }
        }
    }

    func openNotificationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    private func fanControlFailed(_ reason: String) {
        guard settingsStore.alertsOnFanFailure, policy.claim(.fanControl, at: Date()) else { return }
        send(id: "fan-control", title: "Fan control stopped",
             body: "\(reason). Chill asked macOS to take over the fans.")
    }

    private func checkTemperature() {
        guard settingsStore.alertsOnHighTemperature else {
            policy.resetTemperature()
            return
        }
        let cpu = sensorManager.monitor.cpu
        guard policy.recordCPU(cpu, at: Date()), let cpu else { return }
        send(id: "high-temperature", title: "CPU at \(Int(cpu.rounded()))°C",
             body: "It has stayed at \(Int(AlertPolicy.highTemperature))°C or above for \(Int(AlertPolicy.sustainedSeconds)) seconds.")
    }

    private func send(id: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        DispatchQueue.main.async { [weak self] in
            self?.onOpen()
            completionHandler()
        }
    }
}
