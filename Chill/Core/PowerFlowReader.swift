import Foundation
import IOKit

/// Share a matched system estimate and separate live chip readings.
actor PowerFlowReader {
    private lazy var meter = ComponentMeter()
    private var history = ComponentHistory()

    /// The component counters cost far more than the battery reading and only
    /// feed the popup. Fan control and Adaptive never need them.
    func read(components: Bool = true) -> PowerSample {
        history.sample(Self.snapshot(), at: Date()) { components ? meter?.read() : nil }
    }

    /// Two reads a second apart, for Developer Test. Read-only.
    static func diagnose() async -> [String] {
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        var lines = ["Chip driver • " + (ComponentMeter.chipDriver().map {
            "\($0.bundle) (\(ComponentMeter.reports(bundle: $0.bundle, major: major) == nil ? "not supported" : "supported"))"
        } ?? "missing")]
        let battery = snapshot()
        let age = battery?.updatedAt.map { ", \(max(0, Int(-$0.timeIntervalSinceNow)))s old" } ?? ""
        lines.append("Battery reading • " + (battery.map { String(format: "Mac %.2f W", $0.system) + age } ?? "unavailable"))
        guard let meter = ComponentMeter(), let first = meter.read() else { return lines + ["Energy counters unavailable"] }
        try? await Task.sleep(for: .seconds(1))
        guard let second = meter.read() else { return lines + ["Energy counters stopped responding"] }
        return lines + second.report(since: first)
    }

    private static func snapshot() -> PowerFlow? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        func value(_ key: String) -> Any? {
            IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }
        // Copying the whole battery dictionary costs four times as much. Retry
        // once if macOS published a new snapshot between these reads.
        var time = value("UpdateTime") as? TimeInterval
        for _ in 0..<2 {
            guard let telemetry = value("PowerTelemetryData") as? [String: Any],
                  let external = value("ExternalConnected") as? Bool else { return nil }
            let after = value("UpdateTime") as? TimeInterval
            if after == time {
                return PowerFlow(telemetry: telemetry, external: external,
                                 updatedAt: time.map(Date.init(timeIntervalSince1970:)))
            }
            time = after
        }
        return nil
    }
}
