import Foundation
import Observation
import IOKit.ps

/// Monitors power state without selecting a fan profile.
@Observable
final class PowerMonitor {
    private var notificationSource: CFRunLoopSource?

    var isOnAC: Bool = false
    private(set) var batteryPercent: Int?
    var sourceLabel: String {
        switch source {
        case .unknown: return "—"
        case .ac, .charging: return "AC"
        case .battery: return batteryPercent.map { "\($0)%" } ?? "Battery"
        }
    }

    static func percentage(current: Int, maximum: Int) -> Int? {
        guard maximum > 0, current >= 0, current <= maximum else { return nil }
        return Int(Double(current) * 100 / Double(maximum))
    }
    var isCharging: Bool = false
    /// Minutes until fully charged. Nil while macOS is still estimating.
    private(set) var minutesToFull: Int?

    var sourceDescription: String? {
        switch source {
        case .unknown: return nil
        case .ac, .charging: return "Power Source: Power Adapter"
        case .battery: return "Power Source: Battery"
        }
    }

    /// macOS reports -1 until it has an estimate.
    static func chargeTime(minutes: Int?) -> String? {
        guard let minutes, minutes > 0 else { return nil }
        let (hours, rest) = minutes.quotientAndRemainder(dividingBy: 60)
        let time = [hours > 0 ? "\(hours)h" : nil, rest > 0 ? "\(rest)m" : nil].compactMap { $0 }
        return "\(time.joined(separator: " ")) until fully charged"
    }

    private(set) var source: AdaptiveDetector.Source = .unknown
    private let statusQueue = DispatchQueue(label: "com.chill.power-status", qos: .utility)

    // MARK: - Lifecycle

    init() {
        startMonitoring()
    }

    deinit {
        stopMonitoring()
    }

    // MARK: - Event monitoring

    private func startMonitoring() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let unmanagedSource = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(context).takeUnretainedValue()
            monitor.updatePowerStatus()
        }, context) {
            let source = unmanagedSource.takeRetainedValue()
            notificationSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }

        updatePowerStatus()
    }

    private func stopMonitoring() {
        guard let notificationSource else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), notificationSource, .commonModes)
        self.notificationSource = nil
    }

    private func updatePowerStatus() {
        statusQueue.async { [weak self] in
            guard let self else { return }

            guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
                  let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef],
                  let provider = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() as String? else {
                DispatchQueue.main.async {
                    self.source = .unknown
                    self.batteryPercent = nil
                    self.minutesToFull = nil
                    self.isOnAC = false
                    self.isCharging = false
                }
                return
            }

            let onAC = provider == kIOPSACPowerValue as String
            let onBattery = provider == kIOPSBatteryPowerValue as String
            var percent: Int?
            var charging = false
            var minutesToFull: Int?

            for source in sources {
                guard let info = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any] else {
                    continue
                }

                if let powerType = info[kIOPSTransportTypeKey as String] as? String,
                   powerType == kIOPSInternalType as String {
                    // Internal battery source
                    if let currentCapacity = info[kIOPSCurrentCapacityKey as String] as? Int,
                       let maxCapacity = info[kIOPSMaxCapacityKey as String] as? Int,
                       maxCapacity > 0
                    {
                        percent = Self.percentage(current: currentCapacity, maximum: maxCapacity)
                    }

                    if let isChargingVal = info[kIOPSIsChargingKey as String] as? Bool {
                        charging = isChargingVal
                    }
                    minutesToFull = info[kIOPSTimeToFullChargeKey as String] as? Int
                }
            }

            DispatchQueue.main.async {
                self.isOnAC = onAC
                self.batteryPercent = percent
                self.isCharging = charging
                self.minutesToFull = charging ? minutesToFull : nil

                self.source = onAC ? (charging ? .charging : .ac) : (onBattery ? .battery : .unknown)
            }
        }
    }
}
