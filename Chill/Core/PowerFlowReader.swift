import Foundation
import IOKit

/// Share a time-matched estimate between popup openings. When macOS holds
/// the same battery snapshot for a minute we need just two counter samples.
actor PowerFlowReader {
    private lazy var meter = ComponentMeter()
    private var history = ComponentHistory()

    func read() -> PowerFlow? {
        history.record(Self.snapshot(), at: Date()) { meter?.read() }
    }

    private static func snapshot() -> PowerFlow? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let values = properties?.takeRetainedValue() as? [String: Any],
              let telemetry = values["PowerTelemetryData"] as? [String: Any],
              let external = values["ExternalConnected"] as? Bool else { return nil }
        let updated = (values["UpdateTime"] as? TimeInterval).map(Date.init(timeIntervalSince1970:))
        return PowerFlow(telemetry: telemetry, external: external, updatedAt: updated)
    }
}
