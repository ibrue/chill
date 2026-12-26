import Foundation
import Observation
import OSLog

extension Notification.Name {
    static let chillMonitorUnavailable = Notification.Name("com.chill.monitor-unavailable")
    static let chillSensorReadingsDidUpdate = Notification.Name("com.chill.sensor-readings-did-update")
    static let chillDisplayReadingsDidUpdate = Notification.Name("com.chill.display-readings-did-update")
}

protocol SensorReadingProvider: AnyObject {
    func readSensors(completion: @escaping ([String: Float]) -> Void)
}

extension FanController: SensorReadingProvider {}

/// The two-second control deadline is independent of popup visibility.
/// Insert display-only reads between deadlines without moving the next one.
struct SensorCadence {
    static let popup: TimeInterval = 1
    static let background: TimeInterval = 2
    private(set) var controlDue: TimeInterval

    init(start: TimeInterval) { controlDue = start + Self.background }

    func nextDelay(at now: TimeInterval, popupVisible: Bool) -> TimeInterval {
        var delay = controlDue - now
        if popupVisible {
            while delay > Self.popup { delay -= Self.popup }
        }
        return max(0, delay)
    }

    mutating func takeControlPoll(at now: TimeInterval) -> Bool {
        guard now >= controlDue else { return false }
        controlDue += Self.background
        if controlDue <= now { controlDue = now + Self.background }
        return true
    }
}

/// Manages real-time SMC sensor readings.
///
/// Monitoring uses the helper's XPC connection.
@Observable
final class SensorManager {
    private enum Poll { case control, display }
    private static let logger = Logger(subsystem: ChillConstants.appBundleID, category: "Sensors")
    @ObservationIgnored private weak var fanController: SensorReadingProvider?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var cadence = SensorCadence(start: 0)
    @ObservationIgnored private var popupVisible = false
    @ObservationIgnored private var popupTemps: [String: Float] = [:]
    @ObservationIgnored private var pendingControlRead = false
    @ObservationIgnored private var readInFlight: Poll?
    @ObservationIgnored private var wakeGeneration: UInt64 = 0
    @ObservationIgnored private var lastSample: Date?
    @ObservationIgnored private var powerSource: () -> AdaptiveDetector.Source = { .unknown }
    @ObservationIgnored private var detector: AdaptiveDetector
    @ObservationIgnored private var heat = AdaptiveHeat()
    @ObservationIgnored private var readFlow: ((_ components: Bool) async -> PowerSample?)?
    @ObservationIgnored private var flowTask: Task<Void, Never>?
    @ObservationIgnored private var currentFlow: PowerSample?
    @ObservationIgnored private var display = PowerDisplay()
    /// Measure once at launch so the first popup opens with a complete graph.
    @ObservationIgnored private var warmupReads = 2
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
    /// When each temperature last read correctly, in time awake.
    @ObservationIgnored private var validSince: [String: TimeInterval] = [:]
    /// Three missed control polls. After that a sensor counts as missing.
    static let temperatureLifetime: TimeInterval = 6
    @ObservationIgnored private var overheatPolls = 0
    @ObservationIgnored private var overheated = false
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
        set { rawKeyboardTemp = newValue; markValid(SMCKey.keyboardTemp); publishRevision() }
    }
    var cpuTemp: Float {
        get { observeRevision(); return rawCPUTemp }
        set { rawCPUTemp = newValue; markValid(SMCKey.cpuComplex); publishRevision() }
    }
    var gpuTemp: Float {
        get { observeRevision(); return rawGPUTemp }
        set { rawGPUTemp = newValue; markValid(SMCKey.gpuDie); publishRevision() }
    }
    var batteryTemp: Float {
        get { observeRevision(); return rawBatteryTemp }
        set { rawBatteryTemp = newValue; markValid(SMCKey.batteryTemp); publishRevision() }
    }
    var systemWatts: Float? { monitor.watts }
    private(set) var powerRevision: UInt64 = 0
    var adaptive: AdaptiveDetector { _ = powerRevision; return detector }
    var adaptiveHeat: AdaptiveHeat { observeRevision(); return heat }
    var powerSample: PowerSample? { _ = powerRevision; return currentFlow }
    var powerDisplay: PowerDisplay { _ = powerRevision; return display }
    var powerFlow: PowerFlow? { powerSample?.snapshot }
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
    var displayedCPU: Float { displayedTemperature(SMCKey.cpuComplex, fallback: cpuTemp) }
    var displayedGPU: Float { monitor.supplementalGPU?.value ?? displayedTemperature(SMCKey.gpuDie, fallback: gpuTemp) }

    /// Chart the same smoothed input as the curve. A stale control value or
    /// an experimental display-only GPU sensor must not create a live marker.
    func curveTemperature(for key: String) -> Float {
        let standard: String
        switch key {
        case SMCKey.gpuDie, SMCKey.keyboardTemp, SMCKey.batteryTemp: standard = key
        default: standard = SMCKey.cpuComplex
        }
        return monitor.temperatures.contains(standard) ? currentReading().value(for: standard) : 0
    }
    var displayedKeyboard: Float { displayedTemperature(SMCKey.keyboardTemp, fallback: keyboardTemp) }
    var displayedBattery: Float { displayedTemperature(SMCKey.batteryTemp, fallback: batteryTemp) }

    private func displayedTemperature(_ key: String, fallback: Float) -> Float {
        monitor.temperatures.contains(key) ? (popupTemps[key] ?? fallback) : 0
    }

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
    func attach(fanController: SensorReadingProvider, readFlow: @escaping (_ components: Bool) async -> PowerSample?,
                powerSource: @escaping () -> AdaptiveDetector.Source) {
        self.readFlow = readFlow
        self.powerSource = powerSource
        self.fanController = fanController
        if timer == nil {
            cadence = SensorCadence(start: ProcessInfo.processInfo.systemUptime)
            schedulePoll()
            updateReadings(control: true)
        }
    }

    /// Keep control/monitoring data fresh at all times, but only invalidate the
    /// SwiftUI hierarchy while there are visible Chill pixels to redraw.
    func setUIUpdatesEnabled(_ enabled: Bool, popupVisible: Bool = false) {
        if self.popupVisible != popupVisible {
            self.popupVisible = popupVisible
            if popupVisible {
                popupTemps = [SMCKey.cpuComplex: cpuTemp, SMCKey.gpuDie: gpuTemp,
                              SMCKey.keyboardTemp: keyboardTemp, SMCKey.batteryTemp: batteryTemp]
                display.open(at: Date())
            } else {
                popupTemps.removeAll()
                display.close()
            }
            if timer != nil {
                schedulePoll()
                if popupVisible { startLivePower() }
            }
        }
        guard uiUpdatesEnabled != enabled else { return }
        uiUpdatesEnabled = enabled
        Self.logger.info("SwiftUI sensor updates \(enabled ? "enabled" : "disabled")")
        if enabled {
            powerRevision &+= 1
            publishRevision()
        }
    }

    /// The counters need two readings. Take them right after opening instead
    /// of waiting for the next two polls.
    private func startLivePower() {
        refreshPower(source: powerSource(), at: Date(), displayOnly: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.popupVisible else { return }
            self.refreshPower(source: self.powerSource(), at: Date(), displayOnly: true)
        }
    }

    // MARK: - Polling

    private func schedulePoll() {
        timer?.invalidate()
        let delay = cadence.nextDelay(at: ProcessInfo.processInfo.systemUptime, popupVisible: popupVisible)
        let next = Timer(fire: Date().addingTimeInterval(delay), interval: 0, repeats: false) { [weak self] _ in
            guard let self else { return }
            let control = self.cadence.takeControlPoll(at: ProcessInfo.processInfo.systemUptime)
            self.schedulePoll()
            if control || self.popupVisible { self.updateReadings(control: control) }
        }
        next.tolerance = popupVisible ? 0.02 : 0.15
        timer = next
        RunLoop.main.add(next, forMode: .common)
    }

    private func stopPolling() {
        timer?.invalidate()
        timer = nil
    }

    func recordMonitoring(_ readings: [String: Float], source: AdaptiveDetector.Source, at date: Date,
                          flow: PowerFlow? = nil) {
        snapshot = MonitorSnapshot(readings)
        heat.record(snapshot, at: date)
        recordOverheating()
        recent.record(readings, snapshot: snapshot, at: date)
        lastSample = date
        if readFlow != nil {
            refreshPower(source: source, at: date)
        } else {
            recordPower(PowerSample(snapshot: flow), source: source, at: date)
        }
    }

    private func recordPower(_ flow: PowerSample?, source: AdaptiveDetector.Source, at date: Date,
                             controlSample: MonitorSnapshot? = nil) {
        currentFlow = flow
        display.record(flow, at: Date())
        detector.record(controlSample ?? snapshot, source: source, at: date, flow: flow?.snapshot)
        if uiUpdatesEnabled { powerRevision &+= 1 }
    }

    /// Invalidate stale readings and cancel any boost without evaluating a curve.
    func didWake() {
        wakeGeneration &+= 1
        invalidateMonitoring()
    }

    func invalidateMonitoring(at date: Date = Date()) {
        flowTask?.cancel()
        flowTask = nil
        popupTemps.removeAll()
        snapshot = MonitorSnapshot()
        heat = AdaptiveHeat()
        recordOverheating()
        recent.record([:], snapshot: snapshot, at: date)
        lastSample = nil
        display.clear()
        recordPower(nil, source: .unknown, at: date)
        if uiUpdatesEnabled { publishRevision() }
        NotificationCenter.default.post(name: .chillMonitorUnavailable, object: self)
    }

    private func updateReadings(control: Bool) {
        let started = Date()
        if let sample = lastSample, started.timeIntervalSince(sample) >= 6 {
            invalidateMonitoring(at: started)
        } else if lastSample == nil, readInFlight != nil, uiUpdatesEnabled {
            // Battery telemetry is still available when helper reads stall.
            refreshPower(source: powerSource(), at: started, displayOnly: !control)
        }
        // Keep one outstanding XPC read even when the display goes stale.
        guard let fanController else { return }
        if let readInFlight {
            // A slow display read must not crowd out a control poll. Never
            // queue more control work behind an existing control request.
            if control && readInFlight == .display { pendingControlRead = true }
            return
        }
        readInFlight = control ? .control : .display
        let generation = wakeGeneration
        let source = powerSource()
        fanController.readSensors { [weak self] readings in
            guard let self else { return }
            self.readInFlight = nil
            defer {
                if self.pendingControlRead {
                    self.pendingControlRead = false
                    self.updateReadings(control: true)
                }
            }
            guard generation == self.wakeGeneration else { return }
            guard control || self.popupVisible else { return }
            let now = Date()
            guard (0..<6).contains(now.timeIntervalSince(started)) else {
                self.invalidateMonitoring(at: now)
                return
            }
            // Supplemental telemetry must never turn an otherwise empty
            // control poll into a successful reading or affect fan count.
            let hasStandardReadings = readings.keys.contains { !SupplementalGPUReader.candidates.contains($0) }
            if self.popupVisible {
                for key in [SMCKey.cpuComplex, SMCKey.gpuDie, SMCKey.keyboardTemp, SMCKey.batteryTemp] {
                    self.popupTemps[key] = self.acceptedTemperature(readings[key], current: self.popupTemps[key] ?? 0)
                }
            }
            // Only the regular poll advances curve smoothing, Adaptive, history
            // and fan-control notifications. Never hide an unavailable helper.
            if !control {
                self.snapshot = MonitorSnapshot(readings)
                self.refreshPower(source: source, at: now, displayOnly: true)
                self.publishRevision()
                NotificationCenter.default.post(name: hasStandardReadings ? .chillDisplayReadingsDidUpdate : .chillMonitorUnavailable, object: self)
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
            self.acceptControlTemperatures(readings)
            if hasStandardReadings { self.updateFanCount(from: readings) }
            self.rawIsThrottling = self.rawCPUTemp > 95
            if !hasStandardReadings {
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
    private func refreshPower(source: AdaptiveDetector.Source, at date: Date, displayOnly: Bool = false) {
        if displayOnly && flowTask != nil { return }
        flowTask?.cancel()
        let sample = snapshot
        let components = popupVisible || warmupReads > 0
        if warmupReads > 0 { warmupReads -= 1 }
        flowTask = Task { @MainActor [weak self, readFlow] in
            let flow = await readFlow?(components)
            guard !Task.isCancelled, let self else { return }
            self.flowTask = nil
            let fresh = (0..<6).contains(Date().timeIntervalSince(date)) && source == self.powerSource()
            if displayOnly {
                guard self.popupVisible else { return }
                self.currentFlow = fresh ? flow : nil
                self.display.record(self.currentFlow, at: Date())
                self.powerRevision &+= 1
            } else {
                self.recordPower(fresh ? flow : nil, source: fresh ? source : .unknown, at: date, controlSample: sample)
            }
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

    private func markValid(_ key: String) {
        validSince[key] = ProcessInfo.processInfo.systemUptime
    }

    private func acceptControlTemperatures(_ readings: [String: Float]) {
        for key in [SMCKey.keyboardTemp, SMCKey.cpuComplex, SMCKey.gpuDie, SMCKey.batteryTemp]
        where snapshot.temperatures.contains(key) { markValid(key) }
        rawKeyboardTemp = acceptedTemperature(readings[SMCKey.keyboardTemp], current: rawKeyboardTemp)
        rawCPUTemp = acceptedTemperature(readings[SMCKey.cpuComplex], current: rawCPUTemp)
        rawGPUTemp = acceptedTemperature(readings[SMCKey.gpuDie], current: rawGPUTemp)
        rawBatteryTemp = acceptedTemperature(readings[SMCKey.batteryTemp], current: rawBatteryTemp)
    }

    /// Two polls in a row, so one short spike does not reach full speed.
    private func recordOverheating() {
        guard let hottest = [snapshot.cpu, snapshot.gpu].compactMap({ $0 }).max() else {
            overheatPolls = 0
            overheated = false
            return
        }
        overheatPolls = hottest >= AdaptiveHeat.fullSpeedTemperature ? overheatPolls + 1 : 0
        if overheatPolls >= 2 { overheated = true } else if hottest < 90 { overheated = false }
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
        let now = ProcessInfo.processInfo.systemUptime
        func fresh(_ key: String, _ value: Float) -> Float {
            guard let seen = validSince[key], now - seen < Self.temperatureLifetime else { return 0 }
            return value
        }
        return SensorReading(
            timestamp: lastUpdate ?? Date(),
            fan0RPM: fan0RPM,
            fan1RPM: fan1RPM,
            keyboardTemp: fresh(SMCKey.keyboardTemp, keyboardTemp),
            cpuTemp: fresh(SMCKey.cpuComplex, cpuTemp),
            gpuTemp: fresh(SMCKey.gpuDie, gpuTemp),
            batteryTemp: fresh(SMCKey.batteryTemp, batteryTemp),
            lastComputedRPM: lastComputedRPM,
            overheated: overheated
        )
    }
}
