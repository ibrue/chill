import Foundation

// MARK: - Curve Point

struct TempCurvePoint: Codable, Identifiable, Hashable {
    var id = UUID()
    var tempCelsius: Float
    var rpmPercent: Float  // 0.0 to 1.0

    init(temp: Float, rpmPercent: Float) {
        self.tempCelsius = temp
        self.rpmPercent = min(1.0, max(0.0, rpmPercent))
    }
}

// MARK: - Fan Profile

struct FanProfile: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var sfSymbol: String
    var primarySensor: String    // SMC key (default: Ts0S)
    var fallbackSensors: [String]
    var curve: [TempCurvePoint]
    var hysteresisDegrees: Float  // Time in seconds before RPM drops
    var appTriggers: [String]    // Bundle IDs
    var isBuiltIn: Bool

    init(
        id: UUID = UUID(),
        name: String,
        sfSymbol: String,
        primarySensor: String = SMCKey.cpuComplex,
        fallbackSensors: [String] = [],
        curve: [TempCurvePoint],
        hysteresisDegrees: Float = 3.0,
        appTriggers: [String] = [],
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.sfSymbol = sfSymbol
        self.primarySensor = primarySensor
        self.fallbackSensors = fallbackSensors
        self.curve = curve
        self.hysteresisDegrees = hysteresisDegrees
        self.appTriggers = appTriggers
        self.isBuiltIn = isBuiltIn
    }

    /// Equality only compares IDs. This compares what the editor can change.
    func hasSameSettings(as other: FanProfile) -> Bool {
        name == other.name && sfSymbol == other.sfSymbol && primarySensor == other.primarySensor
            && curve == other.curve && hysteresisDegrees == other.hysteresisDegrees
    }

    // MARK: - Built-in Profiles

    private enum BuiltInID {
        static let auto = UUID(uuidString: "10000000-0000-0000-0000-000000000001")!
        static let adaptive = UUID(uuidString: "10000000-0000-0000-0000-000000000002")!
        static let chill4 = UUID(uuidString: "10000000-0000-0000-0000-000000000004")!
        static let chill8 = UUID(uuidString: "10000000-0000-0000-0000-000000000008")!
        static let performance = UUID(uuidString: "10000000-0000-0000-0000-0000000000FF")!
        static let maximum = UUID(uuidString: "10000000-0000-0000-0000-0000000000AA")!
    }

    private static let autoCurve = [
        TempCurvePoint(temp: 30, rpmPercent: 0.2),
        TempCurvePoint(temp: 50, rpmPercent: 0.3),
        TempCurvePoint(temp: 70, rpmPercent: 0.6),
        TempCurvePoint(temp: 90, rpmPercent: 1.0),
    ]

    private static let performanceCurve = [
        TempCurvePoint(temp: 30, rpmPercent: 0.40),
        TempCurvePoint(temp: 45, rpmPercent: 0.60),
        TempCurvePoint(temp: 60, rpmPercent: 0.80),
        TempCurvePoint(temp: 75, rpmPercent: 0.95),
        TempCurvePoint(temp: 85, rpmPercent: 1.00),
    ]

    /// A flat 100% curve. ProfileApplier scales this against each fan's own
    /// F*Mx value, so dual-fan Macs can run both fans at their real maxima even
    /// when those maxima differ.
    private static let maximumCurve = [
        TempCurvePoint(temp: 25, rpmPercent: 1.0),
        TempCurvePoint(temp: 105, rpmPercent: 1.0),
    ]

    private static func shifted(_ base: [TempCurvePoint], by offsetC: Float) -> [TempCurvePoint] {
        base.map { TempCurvePoint(temp: $0.tempCelsius - offsetC, rpmPercent: $0.rpmPercent) }
    }

    /// Auto mode - let thermalmonitord handle it
    static var auto: FanProfile {
        FanProfile(
            id: BuiltInID.auto,
            name: "Stock",
            sfSymbol: "leaf.fill",
            primarySensor: SMCKey.cpuComplex,
            curve: autoCurve,
            isBuiltIn: true
        )
    }

    /// Starts in system control. Temporary cooling requires explicit opt-in.
    static var adaptive: FanProfile {
        FanProfile(id: BuiltInID.adaptive, name: "Adaptive", sfSymbol: "waveform.path.ecg",
                   curve: [], isBuiltIn: true)
    }

    /// Chill 4° - Apple-default curve shifted 4°C earlier
    static var chill4: FanProfile {
        FanProfile(
            id: BuiltInID.chill4,
            name: "Chill 4°",
            sfSymbol: "snowflake",
            primarySensor: SMCKey.cpuComplex,
            curve: shifted(autoCurve, by: 4),
            isBuiltIn: true
        )
    }

    /// Chill 8° - Apple-default curve shifted 8°C earlier
    static var chill8: FanProfile {
        FanProfile(
            id: BuiltInID.chill8,
            name: "Chill 8°",
            sfSymbol: "snowflake.circle.fill",
            primarySensor: SMCKey.cpuComplex,
            curve: shifted(autoCurve, by: 8),
            isBuiltIn: true
        )
    }

    /// Performance - maximum cooling for sustained loads
    static var performance: FanProfile {
        FanProfile(
            id: BuiltInID.performance,
            name: "Performance",
            sfSymbol: "bolt.fill",
            primarySensor: SMCKey.cpuComplex,
            curve: performanceCurve,
            isBuiltIn: true
        )
    }

    /// Max - pin every available fan to its hardware-reported maximum RPM.
    static var maximum: FanProfile {
        FanProfile(
            id: BuiltInID.maximum,
            name: "Max",
            sfSymbol: "fan.fill",
            primarySensor: SMCKey.cpuComplex,
            curve: maximumCurve,
            hysteresisDegrees: 0,
            isBuiltIn: true
        )
    }

    var isAdaptive: Bool { id == BuiltInID.adaptive }
    var usesAutomaticFanControl: Bool { id == BuiltInID.auto || isAdaptive }
    var usesMaximumFanSpeed: Bool { id == BuiltInID.maximum }

    /// Suggest a free whole degree without changing the curve's shape.
    var suggestedPoint: TempCurvePoint? {
        let sorted = curve.sorted { $0.tempCelsius < $1.tempCelsius }
        let taken = Set(sorted.map { Int($0.tempCelsius.rounded()) })
        let preferred = min((taken.max() ?? 80) + 5, 105)
        guard let degree = (25...105).reversed().first(where: { $0 <= preferred && !taken.contains($0) })
        else { return nil }
        let t = Float(degree)
        guard let low = sorted.last(where: { $0.tempCelsius < t }) else {
            return TempCurvePoint(temp: t, rpmPercent: sorted.first?.rpmPercent ?? 0.55)
        }
        guard let high = sorted.first(where: { $0.tempCelsius > t }) else {
            return TempCurvePoint(temp: t, rpmPercent: low.rpmPercent)
        }
        let fraction = (t - low.tempCelsius) / (high.tempCelsius - low.tempCelsius)
        return TempCurvePoint(temp: t, rpmPercent: low.rpmPercent + fraction * (high.rpmPercent - low.rpmPercent))
    }

    // MARK: - Persistence

    static var quickProfiles: [FanProfile] {
        [.auto, .adaptive, .performance, .maximum]
    }

    /// Load all built-in profiles
    static var allBuiltIn: [FanProfile] {
        [.auto, .adaptive, .chill4, .chill8, .performance, .maximum]
    }

    /// Load a profile by ID
    static func load(withID id: UUID) -> FanProfile? {
        // Check built-in profiles first
        if let builtin = allBuiltIn.first(where: { $0.id == id }) {
            return builtin
        }

        // Check custom profiles in UserDefaults
        if let profile = allCustom().first(where: { $0.id == id }) {
            return profile
        }

        if let data = UserDefaults(suiteName: ChillConstants.suiteName)?.data(forKey: "profile_\(id)") {
            if let profile = try? JSONDecoder().decode(FanProfile.self, from: data) {
                return profile
            }
        }

        return nil
    }

    /// Save a custom profile
    func save() {
        if !isBuiltIn {
            let defaults = UserDefaults(suiteName: ChillConstants.suiteName)
            var profiles = Self.allCustom()
            if let index = profiles.firstIndex(where: { $0.id == id }) {
                profiles[index] = self
            } else {
                profiles.append(self)
            }

            if let encodedProfiles = try? JSONEncoder().encode(profiles) {
                defaults?.set(encodedProfiles, forKey: "customProfiles")
            }

            if let encodedProfile = try? JSONEncoder().encode(self) {
                defaults?.set(encodedProfile, forKey: "profile_\(id)")
            }
        }
    }

    /// Delete a profile
    static func delete(withID id: UUID) {
        let defaults = UserDefaults(suiteName: ChillConstants.suiteName)
        defaults?.removeObject(forKey: "profile_\(id)")
        let profiles = allCustom().filter { $0.id != id }
        if let encoded = try? JSONEncoder().encode(profiles) {
            defaults?.set(encoded, forKey: "customProfiles")
        }
    }

    /// Get all custom profiles
    static func allCustom() -> [FanProfile] {
        let data = UserDefaults(suiteName: ChillConstants.suiteName)?.data(forKey: "customProfiles")
        return data.map { SavedList<FanProfile>.decode($0).items } ?? []
    }
}

// MARK: - Hashing and Equatable

extension FanProfile {
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    static func == (lhs: FanProfile, rhs: FanProfile) -> Bool {
        lhs.id == rhs.id
    }
}
