import Foundation
import IOKit

/// Optional, read-only IOReport support. Resolve at runtime because macOS
/// doesn't guarantee this interface. The main graph has no dependency on it.
final class ComponentMeter {
    private typealias Channels = @convention(c) (CFString, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFDictionary>?
    private typealias Subscribe = @convention(c) (CFTypeRef?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?) -> Unmanaged<CFTypeRef>?
    private typealias Samples = @convention(c) (CFTypeRef, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias Label = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    private typealias Value = @convention(c) (CFDictionary, Int32) -> Int64
    private typealias Identifier = @convention(c) (CFDictionary) -> UInt64

    // Keep the system library loaded for the lifetime of its CF objects.
    private static let library = dlopen("/usr/lib/libIOReport.dylib", RTLD_LOCAL | RTLD_LAZY)
    private let subscription: CFTypeRef
    private let active: CFDictionary
    private let samples: Samples
    private let channelName: Label
    private let unit: Label
    private let value: Value
    private let channelID: Identifier?
    private let driverID: Identifier?
    private let chipDriver: UInt64?
    private lazy var power = SMCBridge()

    // Aggregate energy IDs for this specific macOS 27 driver, in nJ.
    // Reference: https://github.com/vladkens/macmon/blob/main/src/clpc.rs
    // Keep the bundle check exact. Never extrapolate IDs from a Mac model.
    private enum Rail: UInt64, CaseIterable {
        case cpu = 0x10_263cf1f0, gpu = 0x19_22e4cf59, neural = 0x18_7849fb5c
        case memory = 0x1a_fe932624, controller = 0x1b_8fc8575c, package = 0x09_f70848a3
    }

    static func supports(bundle: String, major: Int) -> Bool {
        major == 27 && bundle == "com.apple.driver.AppleT6041CLPC"
    }

    private static func chipProvider() -> UInt64? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleCLPC"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        var id: UInt64 = 0
        guard let bundle = IORegistryEntryCreateCFProperty(service, "CFBundleIdentifier" as CFString,
                                                            nil, 0)?.takeRetainedValue() as? String,
              supports(bundle: bundle, major: ProcessInfo.processInfo.operatingSystemVersion.majorVersion),
              IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS, id != 0 else { return nil }
        return id
    }

    private static func chipChannels(driver: UInt64) -> [NSMutableDictionary] {
        // IOReportTypes.h simple integer, power category, one element, nJ.
        // The getters cache fields, so each channel description must be mutable.
        Rail.allCases.map { rail in
            let legend: [Any] = [NSNumber(value: rail.rawValue), NSNumber(value: Int64(0x100020001)),
                                 String(describing: rail)]
            return NSMutableDictionary(dictionary: [
                "DriverID": NSNumber(value: driver), "DriverName": "AppleCLPC",
                "IOReportGroupName": "CLPC", "IOReportSubGroupName": "Energy Counters",
                "IOReportChannelInfo": ["IOReportChannelUnit": NSNumber(value: Int64(0x0300007600000000))],
                "LegendChannel": legend
            ])
        }
    }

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
              let group = channels("Energy Model" as CFString, nil, 0, 0, 0)?.takeRetainedValue() as NSDictionary?,
              let list = group["IOReportChannels"] as? [NSDictionary] else { return nil }
        let channelID = symbol("IOReportChannelGetChannelID", Identifier.self)
        let driverID = symbol("IOReportChannelGetDriverID", Identifier.self)
        let wanted = Set(["CPU Energy", "GPU Energy", "DRAM", "DCS", "ANE"])
        let named = list.filter { wanted.contains(name($0)?.takeUnretainedValue() as String? ?? "") }
        func open(_ extra: [NSMutableDictionary]) -> (CFTypeRef, CFDictionary)? {
            guard !named.isEmpty || !extra.isEmpty,
                  let request = group.mutableCopy() as? NSMutableDictionary else { return nil }
            let entries = NSMutableArray(array: named)
            entries.addObjects(from: extra)
            request["IOReportChannels"] = entries
            var output: Unmanaged<CFMutableDictionary>?
            let sub = subscribe(nil, request as CFMutableDictionary, &output, 0, nil)
            let active = output?.takeRetainedValue()
            guard let sub else { return nil }
            return (sub.takeRetainedValue(), active ?? (request as CFMutableDictionary))
        }
        if channelID != nil, driverID != nil, let driver = Self.chipProvider(),
           let pair = open(Self.chipChannels(driver: driver)) {
            (subscription, active) = pair
            chipDriver = driver
        } else {
            guard let pair = open([]) else { return nil }
            (subscription, active) = pair
            chipDriver = nil
        }
        self.channelID = channelID
        self.driverID = driverID
        self.samples = samples
        self.channelName = name
        self.unit = unit
        self.value = value
    }

    func read() -> ComponentEnergy? {
        guard let data = samples(subscription, active, nil)?.takeRetainedValue() as NSDictionary?,
              let channels = data["IOReportChannels"] as? [NSDictionary] else { return nil }
        var readings: [String: Double] = [:]
        var rails: [Rail: Double] = [:]
        var seen = Set<String>()
        for channel in channels {
            if let chipDriver, driverID?(channel) == chipDriver {
                guard let id = channelID?(channel), let rail = Rail(rawValue: id),
                      unit(channel)?.takeUnretainedValue() as String? == "nJ",
                      rails[rail] == nil else { continue }
                rails[rail] = ComponentEnergy.joules(value(channel, 0), unit: "nJ")
                continue
            }
            guard let name = channelName(channel)?.takeUnretainedValue() as String?,
                  let label = unit(channel)?.takeUnretainedValue() as String? else { continue }
            readings[name] = seen.insert(name).inserted ? ComponentEnergy.joules(value(channel, 0), unit: label) : nil
        }
        var energy = ComponentEnergy(uptime: ProcessInfo.processInfo.systemUptime,
                                     cpu: readings["CPU Energy"], gpu: readings["GPU Energy"],
                                     memory: readings["DRAM"], controller: readings["DCS"], neural: readings["ANE"])
        if let cpu = rails[.cpu], let gpu = rails[.gpu], let neural = rails[.neural],
           let memory = rails[.memory], let controller = rails[.controller], let package = rails[.package] {
            energy.chip = .init(cpu: cpu, gpu: gpu, memory: memory, controller: controller,
                                neural: neural, package: package)
        }
        let current = power.readPowerRails()
        energy.systemEstimate = current.system
        energy.backlight = current.backlight
        return energy
    }
}
