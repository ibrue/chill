import Foundation

/// Optional, read-only IOReport support. Resolve at runtime because macOS
/// doesn't guarantee this interface. The main graph has no dependency on it.
final class ComponentMeter {
    private typealias Channels = @convention(c) (CFString, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFDictionary>?
    private typealias Subscribe = @convention(c) (CFTypeRef?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?) -> Unmanaged<CFTypeRef>?
    private typealias Samples = @convention(c) (CFTypeRef, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias Label = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    private typealias Value = @convention(c) (CFDictionary, Int32) -> Int64

    // Keep the system library loaded for the lifetime of its CF objects.
    private static let library = dlopen("/usr/lib/libIOReport.dylib", RTLD_LOCAL | RTLD_LAZY)
    private let subscription: CFTypeRef
    private let active: CFDictionary
    private let samples: Samples
    private let channelName: Label
    private let unit: Label
    private let value: Value

    init?() {
        guard let library = Self.library else { return nil }
        func symbol<T>(_ name: String, _ type: T.Type) -> T? {
            guard let address = dlsym(library, name) else { return nil }
            return unsafeBitCast(address, to: type)
        }
        guard let channels = symbol("IOReportCopyChannelsInGroup", Channels.self),
              let subscribe = symbol("IOReportCreateSubscription", Subscribe.self),
              let samples = symbol("IOReportCreateSamples", Samples.self),
              let name = symbol("IOReportChannelGetChannelName", Label.self),
              let unit = symbol("IOReportChannelGetUnitLabel", Label.self),
              let value = symbol("IOReportSimpleGetIntegerValue", Value.self),
              let group = channels("Energy Model" as CFString, nil, 0, 0, 0)?.takeRetainedValue(),
              let requested = CFDictionaryCreateMutableCopy(nil, 0, group) else { return nil }
        var output: Unmanaged<CFMutableDictionary>?
        let sub = subscribe(nil, requested, &output, 0, nil)
        let active = output?.takeRetainedValue()
        guard let sub else { return nil }
        subscription = sub.takeRetainedValue()
        self.active = active ?? requested
        self.samples = samples
        self.channelName = name
        self.unit = unit
        self.value = value
    }

    func read() -> ComponentEnergy? {
        guard let data = samples(subscription, active, nil)?.takeRetainedValue() as NSDictionary?,
              let channels = data["IOReportChannels"] as? [NSDictionary] else { return nil }
        var readings: [String: Double] = [:]
        for channel in channels {
            guard let name = channelName(channel)?.takeUnretainedValue() as String?,
                  name == "CPU Energy" || name == "GPU Energy",
                  let label = unit(channel)?.takeUnretainedValue() as String? else { continue }
            guard readings[name] == nil else { return nil }
            readings[name] = ComponentEnergy.joules(value(channel, 0), unit: label)
        }
        return ComponentEnergy(uptime: ProcessInfo.processInfo.systemUptime,
                               cpu: readings["CPU Energy"], gpu: readings["GPU Energy"])
    }
}
