import Foundation
import Observation
import OSLog

extension Notification.Name {
    static let chillMonitorUnavailable = Notification.Name("com.chill.monitor-unavailable")
    static let chillSensorReadingsDidUpdate = Notification.Name("com.chill.sensor-readings-did-update")
}

/// Manages real-time SMC sensor readings.
///
/// Monitoring uses the helper's XPC connection.
@Observable
final class SensorManager {
    private static let logger = Logger(subsystem: ChillConstants.appBundleID, category: "Sensors")
    private weak var fanController: FanController?
    private var timer: Timer?
    @ObservationIgnored private var readInFlight = false
    @ObservationIgnored private var wakeGeneration: UInt64 = 0
    @ObservationIgnored private var lastSample: Date?
    @ObservationIgnored private var powerSource: () -> AdaptiveDetector.Source = { .unknown }
    @ObservationIgnored private var detector: AdaptiveDetector
    @ObservationIgnored private var heat = AdaptiveHeat()
    @ObservationIgnored private var readFlow: (() async -> PowerFlow?)?
    @ObservationIgnored private var flowTask: Task<Void, Never>?
    @ObservationIgnored private var currentFlow: PowerFlow?
    @ObservationIgnored private var uiUpdatesEnabled = false

    // MARK: - Published Values

    /// All sensor getters depend on one revision, so a completed poll causes at
    /// most one SwiftUI update. The raw values keep changing while UI is hidden;
    /// the revision only advances while a popover/window is actually visible.
    private(set) var sensorRevision: UInt64 = 0

    @ObservationIgnored private var rawFan0RPM: Float = 0
    @ObservationIgnored private var rawFan1RPM: Float = 0
    @ObservationIgnored private var rawFan0MaxRPM: Float = 6500
    @ObservationIgnored private var rawFan1MaxRPM: Float = 6500
    @ObservationIgnored private var rawKeyboardTemp: Float = 0
    @ObservationIgnored private var rawCPUTemp: Float = 0
    @ObservationIgnored private var rawGPUTemp: Float = 0
    @ObservationIgnored private var rawBatteryTemp: Float = 0
    @ObservationIgnored private var rawFanCount: Int = 2
    @ObservationIgnored private var rawIsThrottling: Bool = false
    @ObservationIgnored private var rawLastUpdate: Date?

    var fan0RPM: Float {
        get { observeRevision(); return rawFan0RPM }
        set { rawFan0RPM = newValue; publishRevision() }
    }
    var fan1RPM: Float {
        get { observeRevision(); return rawFan1RPM }
        set { rawFan1RPM = newValue; publishRevision() }
    }
    var fan0MaxRPM: Float {
        get { observeRevision(); return rawFan0MaxRPM }
        set { rawFan0MaxRPM = newValue; publishRevision() }
    }
    var fan1MaxRPM: Float {
        get { observeRevision(); return rawFan1MaxRPM }
        set { rawFan1MaxRPM = newValue; publishRevision() }
    }
    var keyboardTemp: Float {
        get { observeRevision(); return rawKeyboardTemp }
        set { rawKeyboardTemp = newValue; publishRevision() }
    }
    var cpuTemp: Float {
        get { observeRevision(); return rawCPUTemp }
        set { rawCPUTemp = newValue; publishRevision() }
    }
    var gpuTemp: Float {
        get { observeRevision(); return rawGPUTemp }
        set { rawGPUTemp = newValue; publishRevision() }
    }
    var batteryTemp: Float {
        get { observeRevision(); return rawBatteryTemp }
        set { rawBatteryTemp = newValue; publishRevision() }
    }
    var systemWatts: Float? { monitor.watts }
    private(set) var powerRevision: UInt64 = 0
    var adaptive: AdaptiveDetector { _ = powerRevision; return detector }
    var adaptiveHeat: AdaptiveHeat { observeRevision(); return heat }
    var powerFlow: PowerFlow? { _ = powerRevision; return currentFlow }
    var fanCount: Int {
        get { observeRevision(); return rawFanCount }
        set { rawFanCount = newValue; publishRevision() }
    }
    var isThrottling: Bool {
        get { observeRevision(); return rawIsThrottling }
        set { rawIsThrottling = newValue; publishRevision() }
    }
    var lastUpdate: Date? {
        get { observeRevision(); return rawLastUpdate }
        set { rawLastUpdate = newValue; publishRevision() }
    }

    @ObservationIgnored private var snapshot = MonitorSnapshot()
    @ObservationIgnored private var recent = MonitorHistory()
    var history: MonitorHistory { observeRevision(); return recent }
    func resetPeaks() {
        recent.resetPeaks()
        publishRevision()
    }

    var monitor: MonitorSnapshot { observeRevision(); return snapshot }
    var isFanless: Bool { monitor.count == 0 }
    var displayedCPU: Float { monitor.temperatures.contains(SMCKey.cpuComplex) ? cpuTemp : 0 }
    var displayedGPU: Float { monitor.temperatures.contains(SMCKey.gpuDie) ? gpuTemp : 0 }
    var displayedKeyboard: Float { monitor.temperatures.contains(SMCKey.keyboardTemp) ? keyboardTemp : 0 }
    var displayedBattery: Float { monitor.temperatures.contains(SMCKey.batteryTemp) ? batteryTemp : 0 }

    // MARK: - Lifecycle

    init(defaults: UserDefaults? = nil) {
        detector = AdaptiveDetector(defaults: defaults)
    }

    deinit {
        flowTask?.cancel()
        stopPolling()
    }

    /// Inject the FanController used for XPC-mediated SMC reads.
    /// Must be called once at startup before polling produces values.
    func attach(fanController: FanController, readFlow: @escaping () async -> PowerFlow?,
                powerSource: @escaping () -> AdaptiveDetector.Source) {
        self.readFlow = readFlow
        self.powerSource = powerSource
        self.fanController = fanController
        if timer == nil {
            startPolling()
        }
    }

    /// Keep control/monitoring data fresh at all times, but only invalidate the
    /// SwiftUI hierarchy while there are visible Chill pixels to redraw.
    func setUIUpdatesEnabled(_ enabled: Bool) {
        guard uiUpdatesEnabled != enabled else { return }
        uiUpdatesEnabled = enabled
        Self.logger.info("SwiftUI sensor updates \(enabled ? "enabled" : "disabled")")
        if enabled {
            powerRevision &+= 1
            publishRevision()
        }
    }

    // MARK: - Polling

    private func startPolling() {
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.updateReadings()
        }
        timer?.tolerance = 0.25
        updateReadings()
    }

    private func stopPolling() {
        timer?.invalidate()
        timer = nil
    }

    func recordMonitoring(_ readings: [String: Float], source: AdaptiveDetector.Source, at date: Date,
                          flow: PowerFlow? = nil) {
        snapshot = MonitorSnapshot(readings)
        heat.record(snapshot, at: date)
        recent.record(readings, snapshot: snapshot, at: date)
        lastSample = date
        if readFlow != nil {
            refreshPower(source: source, at: date)
        } else {
            recordPower(flow, source: source, at: date)
        }
    }

    private func recordPower(_ flow: PowerFlow?, source: AdaptiveDetector.Source, at date: Date) {
        currentFlow = flow
        detector.record(snapshot, source: source, at: date, flow: flow)
        if uiUpdatesEnabled { powerRevision &+= 1 }
    }

    /// Invalidate stale readings and cancel any boost without evaluating a curve.
    func didWake() {
        wakeGeneration &+= 1
        invalidateMonitoring()
    }

    func invalidateMonitoring(at date: Date = Date()) {
        flowTask?.cancel()
        snapshot = MonitorSnapshot()
        heat = AdaptiveHeat()
        recent.record([:], snapshot: snapshot, at: date)
        lastSample = nil
        recordPower(nil, source: .unknown, at: date)
        if uiUpdatesEnabled { publishRevision() }
        NotificationCenter.default.post(name: .chillMonitorUnavailable, object: self)
    }

    private func updateReadings() {
        let started = Date()
        if let sample = lastSample, started.timeIntervalSince(sample) >= 6 {
            invalidateMonitoring(at: started)
        } else if lastSample == nil, readInFlight, uiUpdatesEnabled {
            // Battery telemetry is still available when helper reads stall.
            refreshPower(source: powerSource(), at: started)
        }
        // Keep one outstanding XPC read even when the display goes stale.
        guard let fanController, !readInFlight else { return }
        readInFlight = true
        let generation = wakeGeneration
        let source = powerSource()
        fanController.readSensors { [weak self] readings in
            guard let self else { return }
            self.readInFlight = false
            guard generation == self.wakeGeneration else { return }
            let now = Date()
            guard (0..<6).contains(now.timeIntervalSince(started)) else {
                self.invalidateMonitoring(at: now)
                return
            }
            self.recordMonitoring(readings, source: source, at: now)
            if let v = readings[SMCKey.fanActual0] { self.rawFan0RPM = v }
            if let v = readings[SMCKey.fanActual1] { self.rawFan1RPM = v }
            if let v = readings[SMCKey.fanMax0], v.isFinite, (1_000...20_000).contains(v) {
                self.rawFan0MaxRPM = v
            }
            if let v = readings[SMCKey.fanMax1], v.isFinite, (1_000...20_000).contains(v) {
                self.rawFan1MaxRPM = v
            }
            self.rawKeyboardTemp = self.acceptedTemperature(readings[SMCKey.keyboardTemp], current: self.rawKeyboardTemp)
            self.rawCPUTemp = self.acceptedTemperature(readings[SMCKey.cpuComplex], current: self.rawCPUTemp)
            self.rawGPUTemp = self.acceptedTemperature(readings[SMCKey.gpuDie], current: self.rawGPUTemp)
            self.rawBatteryTemp = self.acceptedTemperature(readings[SMCKey.batteryTemp], current: self.rawBatteryTemp)
            self.updateFanCount(from: readings)
            self.rawIsThrottling = self.rawCPUTemp > 95
            if readings.isEmpty {
                if self.uiUpdatesEnabled { self.publishRevision() }
                NotificationCenter.default.post(name: .chillMonitorUnavailable, object: self)
            } else {
                self.rawLastUpdate = Date()
                if self.uiUpdatesEnabled {
                    self.publishRevision()
                }
                NotificationCenter.default.post(name: .chillSensorReadingsDidUpdate, object: self)
            }
        }
    }

    /// Read the Mac branch once per sensor poll and share it with the graph.
    /// The fan loop never waits for battery telemetry.
    private func refreshPower(source: AdaptiveDetector.Source, at date: Date) {
        flowTask?.cancel()
        flowTask = Task { @MainActor [weak self, readFlow] in
            let flow = await readFlow?()
            guard !Task.isCancelled, let self else { return }
            let fresh = (0..<6).contains(Date().timeIntervalSince(date)) && source == self.powerSource()
            self.recordPower(fresh ? flow : nil, source: fresh ? source : .unknown, at: date)
        }
    }

    /// Resolve how many fans this Mac actually has. Prefer the SMC `FNum` value
    /// the helper reports; if it's unavailable, infer from which fan RPM keys
    /// responded. This keeps Chill correct across the whole Apple Silicon line -
    /// fanless (0), single-fan (1), and dual-fan (2) machines alike.
    private func updateFanCount(from readings: [String: Float]) {
        guard !readings.isEmpty else { return }
        if let reported = readings[SMCKey.fanCount], reported.isFinite, (0...8).contains(reported) {
            rawFanCount = Int(reported)
        } else {
            rawFanCount = (readings[SMCKey.fanActual0] != nil ? 1 : 0)
                        + (readings[SMCKey.fanActual1] != nil ? 1 : 0)
        }
    }

    private func observeRevision() {
        _ = sensorRevision
    }

    private func publishRevision() {
        sensorRevision &+= 1
    }

    private func acceptedTemperature(_ candidate: Float?, current: Float) -> Float {
        guard let candidate, candidate.isFinite, (10...125).contains(candidate) else {
            return current
        }
        // First valid reading: adopt it directly. Otherwise exponentially smooth.
        // Apple Silicon core temps swing fast (tens of degrees in a second or two)
        // as cores burst and idle; feeding that raw into the fan curve makes the
        // fan hunt up and down. Smoothing tracks the real trend and steadies both
        // the readout and the fan. Rises are weighted a little heavier than falls
        // so Chill still ramps up promptly when things actually get hot.
        guard current > 0 else { return candidate }
        let alpha: Float = candidate > current ? 0.4 : 0.2
        return current + alpha * (candidate - current)
    }

    /// Build a SensorReading snapshot.
    func currentReading(lastComputedRPM: Float? = nil) -> SensorReading {
        SensorReading(
            timestamp: lastUpdate ?? Date(),
            fan0RPM: fan0RPM,
            fan1RPM: fan1RPM,
            keyboardTemp: keyboardTemp,
            cpuTemp: cpuTemp,
            gpuTemp: gpuTemp,
            batteryTemp: batteryTemp,
            lastComputedRPM: lastComputedRPM
        )
    }
}
