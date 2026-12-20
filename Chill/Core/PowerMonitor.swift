import Foundation
import Observation
import IOKit.ps

/// Monitors power state without selecting a fan profile.
@Observable
final class PowerMonitor {
    private var notificationSource: CFRunLoopSource?

    var isOnAC: Bool = false
    var batteryPercent: Int = 100
    var isCharging: Bool = false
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
                DispatchQueue.main.async { self.source = .unknown }
                return
            }

            let onAC = provider == kIOPSACPowerValue as String
            let onBattery = provider == kIOPSBatteryPowerValue as String
            var percent = 100
            var charging = false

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
                        percent = (currentCapacity * 100) / maxCapacity
                    }

                    if let isChargingVal = info[kIOPSIsChargingKey as String] as? Bool {
                        charging = isChargingVal
                    }
                }
            }

            DispatchQueue.main.async {
                self.isOnAC = onAC
                self.batteryPercent = percent
                self.isCharging = charging

                self.source = onAC ? (charging ? .charging : .ac) : (onBattery ? .battery : .unknown)
            }
        }
    }
}
