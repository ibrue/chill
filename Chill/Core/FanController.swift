import Foundation
import Observation
import OSLog

/// Manages XPC connection to ChillHelper for fan control
@Observable
final class FanController: NSObject {
    private static let logger = Logger(subsystem: ChillConstants.appBundleID, category: "XPC")
    private var connection: NSXPCConnection?
    private var reconnectWorkItem: DispatchWorkItem?
    private var reconnectDelay: TimeInterval = 3
    private var isShuttingDown = false

    var isHelperConnected: Bool = false
    var isManualMode: Bool = false
    var activeProfileName: String = "Stock"
    private var commandGeneration: UInt64 = 0
    private var autoRequested = false
    private var autoAcknowledged = false
    private var requestingManual = false

    var hasAutoAcknowledgement: Bool {
        isHelperConnected && autoRequested && autoAcknowledged && !isManualMode
    }

    var controlStatus: String {
        guard isHelperConnected else { return "Helper offline · control unconfirmed" }
        if requestingManual && !isManualMode { return "Requesting control…" }
        if autoRequested {
            return hasAutoAcknowledgement
                ? "macOS Auto · helper acknowledged" : "Auto unconfirmed · check Diagnostics"
        }
        return isManualMode ? "Manual control" : "Manual control unconfirmed"
    }

    // MARK: - Lifecycle

    override init() {
        super.init()
        connect()
    }

    deinit {
        disconnect()
    }

    // MARK: - Connection Management

    func connect() {
        isShuttingDown = false
        establishConnection()
    }

    private func establishConnection() {
        guard connection == nil else { return }
        let connection = NSXPCConnection(machServiceName: ChillConstants.helperMachServiceName, options: [])

        connection.remoteObjectInterface = NSXPCInterface(with: ChillXPCProtocol.self)

        connection.invalidationHandler = { [weak self, weak connection] in
            guard let connection else { return }
            self?.connectionFailed(connection)
        }

        connection.interruptionHandler = { [weak self, weak connection] in
            guard let connection else { return }
            self?.connectionFailed(connection)
        }

        self.connection = connection
        connection.resume()

        // Resuming an NSXPCConnection does not prove the Mach service exists.
        // Mark it connected only after a real round-trip succeeds.
        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ [weak self] error in
            Self.logger.error("XPC handshake failed: \(error.localizedDescription, privacy: .public)")
            self?.connectionFailed(connection)
        }) as? ChillXPCProtocol else {
            connectionFailed(connection)
            return
        }
        let generation = commandGeneration
        proxy.getStatus { [weak self] isManual, _, _ in
            DispatchQueue.main.async {
                guard let self, self.connection === connection else { return }
                self.isHelperConnected = true
                if generation == self.commandGeneration { self.isManualMode = isManual }
                self.reconnectDelay = 3
            }
        }
    }

    func disconnect() {
        isShuttingDown = true
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        connection?.invalidate()
        connection = nil
        isHelperConnected = false
        autoAcknowledged = false
    }

    private func connectionFailed(_ failedConnection: NSXPCConnection) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.connection === failedConnection else { return }
            self.connection = nil
            self.isHelperConnected = false
            self.autoAcknowledged = false
            failedConnection.invalidationHandler = nil
            failedConnection.interruptionHandler = nil
            failedConnection.invalidate()
            self.scheduleReconnect()
        }
    }

    private func scheduleReconnect() {
        guard !isShuttingDown, reconnectWorkItem == nil else { return }
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.reconnectWorkItem = nil
            self.establishConnection()
        }
        reconnectWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + reconnectDelay, execute: workItem)
        reconnectDelay = min(reconnectDelay * 2, 30)
    }

    // MARK: - Fan Control

    /// Set manual fan mode with target RPM
    func setFanMode(manual: Bool, fanIndex: Int = 0, targetRPM: Float, completion: @escaping (Bool) -> Void) {
        commandGeneration &+= 1
        let generation = commandGeneration
        requestingManual = manual
        let finish: (Bool) -> Void = { [weak self] accepted in
            if self?.commandGeneration == generation { self?.requestingManual = false }
            completion(accepted)
        }
        autoRequested = false
        autoAcknowledged = false
        let currentConnection = connection
        guard let proxy = connection?.remoteObjectProxyWithErrorHandler({ error in
            Self.logger.error("XPC fan command failed: \(error.localizedDescription, privacy: .public)")
            DispatchQueue.main.async { finish(false) }
        }) as? ChillXPCProtocol else {
            DispatchQueue.main.async { finish(false) }
            return
        }

        proxy.setFanMode(manual: manual, fanIndex: fanIndex, targetRPM: targetRPM) { success in
            DispatchQueue.main.async {
                let accepted = success && currentConnection === self.connection && !self.autoRequested
                if accepted {
                    self.isManualMode = manual
                }
                finish(accepted)
            }
        }
    }

    /// Main is blocked while the app quits, so never wait for it here.
    func releaseOnQuit(timeout: TimeInterval) {
        let done = DispatchSemaphore(value: 0)
        guard let proxy = connection?.remoteObjectProxyWithErrorHandler({ _ in done.signal() })
                as? ChillXPCProtocol else { return }
        proxy.setAutoMode { _ in done.signal() }
        _ = done.wait(timeout: .now() + timeout)
    }

    /// Return to auto mode
    func setAutoMode(completion: @escaping (Bool) -> Void) {
        commandGeneration &+= 1
        requestingManual = false
        let generation = commandGeneration
        autoRequested = true
        autoAcknowledged = false
        let currentConnection = connection
        guard let proxy = connection?.remoteObjectProxyWithErrorHandler({ error in
            Self.logger.error("XPC auto-mode command failed: \(error.localizedDescription, privacy: .public)")
            DispatchQueue.main.async { completion(false) }
        }) as? ChillXPCProtocol else {
            DispatchQueue.main.async { completion(false) }
            return
        }

        proxy.setAutoMode { success in
            DispatchQueue.main.async {
                if success, generation == self.commandGeneration, currentConnection === self.connection {
                    self.isManualMode = false
                    self.autoAcknowledged = true
                }
                completion(success)
            }
        }
    }

    /// Read sensor values from helper
    func readSensors(completion: @escaping ([String: Float]) -> Void) {
        readDiagnosticSnapshot { completion(ChillConstants.sensorValues($0)) }
    }

    func readDiagnosticSnapshot(completion: @escaping ([String: Float]) -> Void) {
        guard let proxy = connection?.remoteObjectProxyWithErrorHandler({ error in
            Self.logger.error("XPC sensor read failed: \(error.localizedDescription, privacy: .public)")
            DispatchQueue.main.async { completion([:]) }
        }) as? ChillXPCProtocol else {
            DispatchQueue.main.async { completion([:]) }
            return
        }

        let generation = commandGeneration
        let currentConnection = connection
        proxy.readSensors { readings in
            DispatchQueue.main.async {
                // The helper can release the fans on its own. Notice that, so
                // the profile takes control again.
                if readings[ChillConstants.helperManual] == 0, self.isManualMode, !self.requestingManual,
                   generation == self.commandGeneration, currentConnection === self.connection {
                    self.isManualMode = false
                }
                completion(readings)
            }
        }
    }

    /// The helper already runs as root, so this needs no password.
    func setEnergyMode(_ choice: EnergySettings.Choice, completion: @escaping (Bool) -> Void) {
        guard let proxy = connection?.remoteObjectProxyWithErrorHandler({ error in
            Self.logger.error("XPC energy mode change failed: \(error.localizedDescription, privacy: .public)")
            DispatchQueue.main.async { completion(false) }
        }) as? ChillXPCProtocol else {
            DispatchQueue.main.async { completion(false) }
            return
        }

        proxy.setEnergyMode(battery: choice.source == .battery, mode: choice.mode.rawValue) { saved in
            DispatchQueue.main.async { completion(saved) }
        }
    }

    /// Get current fan status
    func getStatus(completion: @escaping (Bool, Float, Float) -> Void) {
        guard let proxy = connection?.remoteObjectProxyWithErrorHandler({ error in
            Self.logger.error("XPC status read failed: \(error.localizedDescription, privacy: .public)")
            DispatchQueue.main.async { completion(false, 0, 0) }
        }) as? ChillXPCProtocol else {
            DispatchQueue.main.async { completion(false, 0, 0) }
            return
        }

        proxy.getStatus { isManual, fan0RPM, fan1RPM in
            DispatchQueue.main.async {
                self.isManualMode = isManual
                completion(isManual, fan0RPM, fan1RPM)
            }
        }
    }
}
