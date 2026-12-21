import Foundation

/// SMC key constants for Apple Silicon Macs
enum SMCKey {
    // MARK: - Fan Control

    /// Unlock flag for fan control (Ftst=1 suppresses thermalmonitord)
    static let ftst = "Ftst"

    // Fan 0 (primary/larger)
    static let fanMode0 = "F0Md"
    /// M5 and later spell the mode key with a lowercase m and drop Ftst.
    static let fanMode0Alt = "F0md"
    static let fanTarget0 = "F0Tg"
    static let fanActual0 = "F0Ac"
    static let fanMin0 = "F0Mn"
    static let fanMax0 = "F0Mx"

    // Fan 1 (secondary/smaller)
    static let fanMode1 = "F1Md"
    static let fanMode1Alt = "F1md"
    static let fanTarget1 = "F1Tg"
    static let fanActual1 = "F1Ac"
    static let fanMin1 = "F1Mn"
    static let fanMax1 = "F1Mx"

    /// Number of fans
    static let fanCount = "FNum"

    // MARK: - Temperature Sensors
    //
    // Keys vary by Mac generation. The primaries below target current
    // Apple Silicon (M-series); the *Alt fallbacks cover older M1/Intel keys.
    // The helper tries primary first, then *Alt, and reports the result under
    // the primary key name.

    /// Keyboard / palm rest temperature
    static let keyboardTemp    = "Ts0P"
    static let keyboardTempAlt = "Ts0S"

    /// CPU temperature (perf core on Apple Silicon, complex on Intel)
    static let cpuComplex      = "Tp09"
    static let cpuComplexAlt   = "TCXC"

    /// Apple Silicon exposes one temp sensor per CPU core. A single core swings
    /// wildly (~40C idle to ~60C active) as it sleeps and wakes, which makes a
    /// one-sensor reading jump around. We sample the whole cluster and report the
    /// hottest core - that's the thermally meaningful number and stays stable.
    static let cpuCoreSensors = [
        "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0T",
        "Tp0X", "Tp0b", "Tp0f", "Tp0j", "Tp0n", "Tp0r", "Tp0v", "Tp0z",
        "Tp1h", "Tp1t", "Tp1p", "Tp1l", "TCXC",
    ]

    /// Additional M6 cores. The same letters name different sensors on older
    /// chips, so these are only read on Mac18 models.
    static let m6CPUCoreSensors = ["Tp07", "Tp0E", "Tp0G", "Tp0I", "Tp0d", "Tp0g", "Tp0m"]

    static func cpuCoreSensors(model: String) -> [String] {
        model.hasPrefix("Mac18,") ? cpuCoreSensors + m6CPUCoreSensors : cpuCoreSensors
    }

    /// CPU proximity sensor
    static let cpuProximity    = "TC0D"

    /// GPU die temperature
    static let gpuDie          = "Tg05"
    static let gpuDieAlt       = "TG0D"

    /// Battery temperature
    static let batteryTemp     = "TB1T"

    /// Ambient temperature
    static let ambientTemp     = "TA0P"

    // MARK: - Power

    /// System power draw in watts
    static let systemWatts = "PSTR"

    // MARK: - Helpers

    /// Sensors the helper should read on each poll, paired with optional fallback.
    /// The reported value comes back under the primary key.
    static var temperatureSensors: [(primary: String, fallback: String?)] {
        [
            (keyboardTemp, keyboardTempAlt),
            (cpuComplex,   cpuComplexAlt),
            (cpuProximity, nil),
            (gpuDie,       gpuDieAlt),
            (batteryTemp,  nil),
            (ambientTemp,  nil),
        ]
    }

    /// Just the primary key names - for UI pickers and profile editors that
    /// don't need to know about fallbacks.
    static var primaryTemperatureKeys: [String] {
        temperatureSensors.map { $0.primary }
    }

    static func displayName(for key: String) -> String {
        switch key {
        case keyboardTemp, keyboardTempAlt: return "Keyboard"
        case cpuComplex, cpuComplexAlt:     return "CPU"
        case cpuProximity:                  return "CPU Proximity"
        case gpuDie, gpuDieAlt:             return "GPU"
        case batteryTemp:                   return "Battery"
        case ambientTemp:                   return "Ambient"
        default: return "Unknown"
        }
    }
}

/// Supplemental monitoring only. Keep these keys out of the profile sensor
/// picker and never alias them to the GPU key used for fan control.
struct SupplementalGPUReader {
    private static let m5Keys = ["Tg0j", "Tg0U", "Tg0X", "Tg0d", "Tg0g", "Tg1Y", "Tg1c", "Tg1g"]
    private static let m6Keys = ["Tg1e", "Tg0d", "Tg0c", "Tg0b", "Tg1c", "Tg1d", "Tg07", "Tg1f",
                                 "Tg09", "Tg0a", "Tg1g", "Tg1h"]
    static let candidates = m5Keys + m6Keys.filter { !m5Keys.contains($0) }
    private let keys: [String]
    private var selected: String?
    private var retryAfter: TimeInterval = 0

    init(model: String) {
        if model.hasPrefix("Mac18,") {
            keys = Self.m6Keys
        } else {
            keys = model == "Mac17,9" || model == "Mac17,8" ? Self.m5Keys : []
        }
    }

    static func machineModel() -> String {
        var size = 256
        var model = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &model, &size, nil, 0) == 0,
              size > 0, size <= model.count, model[size - 1] == 0 else { return "" }
        return String(cString: model)
    }

    mutating func read(at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime,
                       using fetch: (String) -> Float?) -> (key: String, value: Float)? {
        guard !keys.isEmpty, uptime >= retryAfter else { return nil }
        if let selected, let value = fetch(selected), (10...125).contains(value) {
            return (selected, value)
        }
        for key in keys where key != selected {
            if let value = fetch(key), (10...125).contains(value) {
                selected = key
                return (key, value)
            }
        }
        selected = nil
        retryAfter = uptime + 30
        return nil
    }
}
