import Foundation

enum ChillConstants {
    static let helperMachServiceName = "com.chill.helper"
    static let appBundleID = "com.chill.app"
    static let helperBundleID = "com.chill.helper"
    static let suiteName = "com.chill.shared"

    // Diagnostic flags in the existing XPC reply, never hardware keys.
    static let helperRoot = "chill.helper.runningAsRoot"
    static let helperResetPending = "chill.helper.awaitingAutoReset"

    static func sensorValues(_ reply: [String: Float]) -> [String: Float] {
        var sensors = reply
        sensors.removeValue(forKey: helperRoot)
        sensors.removeValue(forKey: helperResetPending)
        return sensors
    }

    // SMC constants
    static let smcServiceName = "AppleSMC"
    static let ftbgRetries = 10
    static let ftbgTimeout: UInt32 = 1000 // milliseconds
}
