import Foundation

/// Why the helper last refused or abandoned manual control. Diagnostics only.
enum FanFailure: Int {
    case notAutomatic = 1, unlockRejected, modeRejected, targetRejected, cancelled

    var description: String {
        switch self {
        case .notAutomatic: return "fans were not under macOS control, or a mode key was unreadable"
        case .unlockRejected: return "Ftst unlock rejected"
        case .modeRejected: return "manual mode was not accepted in time"
        case .targetRejected: return "target RPM did not read back"
        case .cancelled: return "request cancelled before macOS released the fans"
        }
    }
}

enum ChillConstants {
    static let helperMachServiceName = "com.chill.helper"
    static let appBundleID = "com.chill.app"
    static let helperBundleID = "com.chill.helper"
    static let suiteName = "com.chill.shared"

    // Diagnostic flags in the existing XPC reply, never hardware keys.
    static let helperRoot = "chill.helper.runningAsRoot"
    static let helperResetPending = "chill.helper.awaitingAutoReset"

    static let helperLastFailure = "chill.helper.lastFanFailure"

    /// An M4 Pro takes 6 to 8 seconds to yield its fans after the unlock.
    static let fanHandoffTimeout: Duration = .seconds(10)
    /// The firmware acknowledges a target before the register shows it.
    static let fanTargetTimeout: Duration = .seconds(2)
    /// The app must outwait both helper limits before calling a reply lost.
    static let fanTakeoverDeadline: Double = 14
    static let fanCommandDeadline: Double = 6

    static func sensorValues(_ reply: [String: Float]) -> [String: Float] {
        var sensors = reply
        sensors.removeValue(forKey: helperRoot)
        sensors.removeValue(forKey: helperResetPending)
        sensors.removeValue(forKey: helperLastFailure)
        return sensors
    }

    // SMC constants
    static let smcServiceName = "AppleSMC"
    static let ftbgRetries = 10
    static let ftbgTimeout: UInt32 = 1000 // milliseconds
}
