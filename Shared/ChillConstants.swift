import Foundation

/// Why the helper last refused or abandoned manual control. Diagnostics only.
enum FanFailure: Int {
    case notAutomatic = 1, unlockRejected, modeRejected, targetRejected, cancelled, appSilent

    var description: String {
        switch self {
        case .notAutomatic: return "fans were not under macOS control, or a mode key was unreadable"
        case .unlockRejected: return "Ftst unlock rejected"
        case .modeRejected: return "manual mode was not accepted in time"
        case .targetRejected: return "target RPM did not read back"
        case .cancelled: return "request cancelled before macOS released the fans"
        case .appSilent: return "the app stopped responding"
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
    /// 1 while the helper is holding any fan in manual mode.
    static let helperManual = "chill.helper.manualControl"

    /// An M4 Pro usually yields its fans 6 to 8 seconds after the unlock, but
    /// has taken over 10 when macOS had only just got them back.
    static let fanHandoffTimeout: Duration = .seconds(20)
    /// The firmware acknowledges a target before the register shows it.
    static let fanTargetTimeout: Duration = .seconds(2)
    /// The app must outwait both helper limits before calling a reply lost.
    /// Any command can need a full handoff, because macOS takes the fans back
    /// during sleep.
    static let fanCommandDeadline: Double = 24
    /// Longest gap between sensor polls while a boost is running.
    static let boostPollDeadline: Double = 6
    /// Release manual control when no usable temperature arrives for this long.
    static let temperatureDeadline: Double = 10
    /// The app polls every two seconds. A longer silence means it has frozen.
    static let appSilenceTimeout: Duration = .seconds(20)

    static func sensorValues(_ reply: [String: Float]) -> [String: Float] {
        var sensors = reply
        sensors.removeValue(forKey: helperRoot)
        sensors.removeValue(forKey: helperResetPending)
        sensors.removeValue(forKey: helperLastFailure)
        sensors.removeValue(forKey: helperManual)
        return sensors
    }

    // SMC constants
    static let smcServiceName = "AppleSMC"
    static let ftbgRetries = 10
    static let ftbgTimeout: UInt32 = 1000 // milliseconds
}
