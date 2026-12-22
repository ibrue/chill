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
    private let reports: [UInt64: Rail]
    private lazy var power = SMCBridge()

    // Aggregate energy reports of the macOS 27 chip drivers, in nJ. Its named
    // CPU, memory and Neural Engine counters stay frozen for ordinary apps.
    // Reference: https://github.com/vladkens/macmon/blob/main/src/clpc.rs
    // Raw values are the report table index, shared by every driver.
    enum Rail: UInt64, CaseIterable {
        case cpu = 16, gpu = 25, neural = 24, memory = 26, controller = 27, package = 9
    }

    // Keys in Rail order. Match the driver exactly and never extrapolate from
    // a Mac model, because a wrong ID reads an unrelated counter.
    private static let railKeys: [String: [UInt64]] = [
        "AppleT6000CLPCv3": [0x4747_9059, 0x4519_bf1e, 0x9aaa_17f8, 0xd6ca_0cfb, 0x05ca_c729, 0x3c7a_f4b5],
        "AppleT6002CLPC": [0xb501_816b, 0x9e2c_3e8b, 0x14d5_a574, 0x7670_4b08, 0x2d7b_7fb2, 0xe16c_1380],
        "AppleT6020CLPC": [0xe301_cd75, 0x8f34_cc7a, 0x7415_fb0f, 0x2624_4bb6, 0x5f31_a20f, 0x9877_104c],
        "AppleT6022CLPC": [0x76f5_fd21, 0x9062_4499, 0x3c09_7307, 0xe8f2_ddf9, 0xfa86_5a91, 0xef56_ddf3],
        "AppleT6030CLPC": [0xbe03_a01a, 0x472d_6c9c, 0xb899_0c38, 0x2380_9c0f, 0xb594_4c6a, 0xd9ac_8450],
        "AppleT6031CLPC": [0xd81e_0084, 0x1085_f98b, 0x313a_3be1, 0x65ff_699d, 0x10cb_1f6a, 0xfc3f_ce99],
        "AppleT6032CLPC": [0xf4a2_1308, 0x85e8_0513, 0x63dc_8e25, 0x63dc_aae5, 0x8cc1_3c13, 0xfaa8_ecc3],
        "AppleT6041CLPC": [0x263c_f1f0, 0x22e4_cf59, 0x7849_fb5c, 0xfe93_2624, 0x8fc8_575c, 0xf708_48a3],  // M4 Pro, M4 Max
        "AppleT6050CLPC": [0xd3ab_60bb, 0x27cd_4ce5, 0x8c0f_1c59, 0xf3c8_1737, 0x3d89_affa, 0x958c_fda5],  // M5 Pro, M5 Max
        "AppleT6050dCLPC": [0x18b3_010e, 0xedec_a11a, 0x188b_d883, 0xa331_96f9, 0x0b3c_717e, 0x9ee7_9a95],
        "AppleT8103CLPCv3": [0x2cdd_31f2, 0x21be_cf42, 0x0667_fb81, 0xc0c2_0839, 0x31d3_e1e7, 0xd685_8d06],
        "AppleT8112CLPC": [0xb543_5137, 0x638d_9d52, 0xea08_9c36, 0x8b6e_0faa, 0x9a6e_145a, 0x824b_cad4],
        "AppleT8122CLPC": [0x54b5_1c99, 0xce2d_d9dc, 0x960a_fe2f, 0x0b96_41d3, 0x0d80_2b66, 0x9709_cb31],
        "AppleT8132CLPC": [0x4a85_4d94, 0x3b3e_3b79, 0x1ff4_a9ec, 0x9a44_d225, 0xe340_48d2, 0x6ab9_90d0],
        "AppleT8140CLPC": [0x9bf5_4436, 0xef70_589c, 0x569d_941b, 0x035f_5005, 0x5344_2391, 0x7f14_616c],
        "AppleT8142CLPC": [0x4370_8744, 0x6a01_0933, 0xbc5e_fdf0, 0xe136_33aa, 0x2b8d_7fec, 0xa65a_b9a8],  // M5
        "AppleT8152CLPC": [0x485d_4bfc, 0x1178_4654, 0x9380_c6bb, 0xe17c_13bf, 0x4e80_dc41, 0xf6ed_063b],  // M6
    ]

    /// Nil for an unknown driver or macOS version.
    static func reports(bundle: String, major: Int) -> [UInt64: Rail]? {
        let prefix = "com.apple.driver."
        guard major == 27, bundle.hasPrefix(prefix),
              let keys = railKeys[String(bundle.dropFirst(prefix.count))] else { return nil }
        return Dictionary(uniqueKeysWithValues: zip(Rail.allCases, keys).map { ($0.rawValue << 32 | $1, $0) })
    }

    /// The driver's name is available even when its counters aren't supported.
    static func chipDriver() -> (bundle: String, id: UInt64)? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleCLPC"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        var id: UInt64 = 0
        guard let bundle = IORegistryEntryCreateCFProperty(service, "CFBundleIdentifier" as CFString,
                                                            nil, 0)?.takeRetainedValue() as? String,
              IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS, id != 0 else { return nil }
        return (bundle, id)
    }

    private static func chipChannels(driver: UInt64, reports: [UInt64: Rail]) -> [NSMutableDictionary] {
        // IOReportTypes.h simple integer, power category, one element, nJ.
        // The getters cache fields, so each channel description must be mutable.
        reports.map { id, rail in
            let legend: [Any] = [NSNumber(value: id), NSNumber(value: Int64(0x100020001)),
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
        if channelID != nil, driverID != nil, let driver = Self.chipDriver(),
           let reports = Self.reports(bundle: driver.bundle,
                                      major: ProcessInfo.processInfo.operatingSystemVersion.majorVersion),
           let pair = open(Self.chipChannels(driver: driver.id, reports: reports)) {
            (subscription, active) = pair
            chipDriver = driver.id
            self.reports = reports
        } else {
            guard let pair = open([]) else { return nil }
            (subscription, active) = pair
            chipDriver = nil
            reports = [:]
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
                guard let id = channelID?(channel), let rail = reports[id],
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
