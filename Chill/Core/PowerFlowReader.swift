import Foundation
import IOKit

enum PowerFlowReader {
    static func read() async -> PowerFlow? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let values = properties?.takeRetainedValue() as? [String: Any],
              let telemetry = values["PowerTelemetryData"] as? [String: Any],
              let external = values["ExternalConnected"] as? Bool else { return nil }
        return PowerFlow(telemetry: telemetry, external: external)
    }
}
