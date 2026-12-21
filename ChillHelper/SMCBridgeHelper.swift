import Foundation
import IOKit
import OSLog

protocol SMCBridgeAccess: AnyObject {
    func readFloat(key: String) -> Float?
    func writeFloat(key: String, value: Float) -> Bool
    func readUInt8(key: String) -> UInt8?
    func writeUInt8(key: String, value: UInt8) -> Bool
}

extension SMCBridge: SMCBridgeAccess {}

enum UnlockMaintenanceResult {
    case maintained
    case recovered
    case failed
}

/// Helper wrapper around SMCBridge for privileged operations (runs as root).
/// Handles fan control state machine and Ftst maintenance.
///
/// Logging policy: every state transition is logged, but the 150ms maintain
/// loop is silent (it only logs when a write fails). This keeps the helper log
/// at a sane size - the previous version produced ~13M lines of repeated
/// "SMC unlocked" output.
class SMCBridgeHelper {
    private static let logger = Logger(subsystem: ChillConstants.helperBundleID, category: "FanControl")
    private let smc: SMCBridgeAccess
    private var unlockedLogged = false
    private var unlockFailureLogged = false

    init(smc: SMCBridgeAccess = SMCBridge()) {
        self.smc = smc
    }

    // MARK: - Unlock Management

    /// Initial unlock, logged on transition. SMC writes are flaky cold -
    /// retry a handful of times with a small backoff before giving up.
    @discardableResult
    func unlock() -> Bool {
        var success = false
        for attempt in 0..<8 {
            if smc.writeUInt8(key: SMCKey.ftst, value: 1) {
                success = true
                break
            }
            if attempt < 7 {
                usleep(20_000) // 20 ms
            }
        }
        if success {
            if !unlockedLogged {
                Self.logger.info("SMC unlocked (Ftst=1)")
                unlockedLogged = true
            }
            unlockFailureLogged = false
        } else {
            if !unlockFailureLogged {
                Self.logger.error("Failed to unlock SMC after retries")
                unlockFailureLogged = true
            }
            unlockedLogged = false
        }
        return success
    }

    /// Repeated unlock from the maintain loop. Silent on success, logs once
    /// per failure transition. This is what the 150ms timer calls.
    func maintainUnlock() -> UnlockMaintenanceResult {
        let wasFailing = unlockFailureLogged
        let success = smc.writeUInt8(key: SMCKey.ftst, value: 1)
        if success {
            if wasFailing {
                Self.logger.info("SMC unlock recovered")
            }
            unlockedLogged = true
            unlockFailureLogged = false
            return wasFailing ? .recovered : .maintained
        } else {
            if !unlockFailureLogged {
                Self.logger.error("Failed to maintain SMC unlock")
                unlockFailureLogged = true
            }
            return .failed
        }
    }

    /// Release SMC control and let the system take over. Clearing Ftst is the
    /// step that hands cooling back to macOS, so retry it (SMC writes are flaky)
    /// rather than risk leaving the fans suppressed on a single failed write.
    @discardableResult
    func releaseControl() -> Bool {
        var success = false
        for attempt in 0..<8 {
            if smc.writeUInt8(key: SMCKey.ftst, value: 0) {
                success = true
                break
            }
            if attempt < 7 {
                usleep(20_000) // 20 ms
            }
        }
        if success {
            Self.logger.info("SMC control released (Ftst=0)")
            unlockedLogged = false
        } else {
            Self.logger.fault("Failed to release SMC control (Ftst=0) after retries")
        }
        return success
    }

    // MARK: - Fan Control

    /// Set a fan to manual mode with target RPM. Logs on each call (called
    /// only on real state transitions, not from the maintain loop).
    func setManualMode(fanIndex: Int, targetRPM: Float) -> Bool {
        let modeKey = fanIndex == 0 ? SMCKey.fanMode0 : SMCKey.fanMode1
        let targetKey = fanIndex == 0 ? SMCKey.fanTarget0 : SMCKey.fanTarget1

        guard smc.writeUInt8(key: modeKey, value: 1) else {
            Self.logger.error("Failed to set fan \(fanIndex) mode")
            return false
        }
        guard smc.writeFloat(key: targetKey, value: targetRPM) else {
            Self.logger.error("Failed to set fan \(fanIndex) target RPM")
            return false
        }
        Self.logger.info("Fan \(fanIndex) entered manual mode")
        return true
    }

    /// Update an already-manual fan without redundantly writing its mode key.
    func updateTarget(fanIndex: Int, targetRPM: Float) -> Bool {
        let targetKey = fanIndex == 0 ? SMCKey.fanTarget0 : SMCKey.fanTarget1
        guard smc.writeFloat(key: targetKey, value: targetRPM) else {
            Self.logger.error("Failed to update fan \(fanIndex) target RPM")
            return false
        }
        return true
    }

    /// Re-apply manual fan target from the maintain loop. Silent on success.
    func reapplyManual(fanIndex: Int, targetRPM: Float) -> Bool {
        let modeKey = fanIndex == 0 ? SMCKey.fanMode0 : SMCKey.fanMode1
        let targetKey = fanIndex == 0 ? SMCKey.fanTarget0 : SMCKey.fanTarget1
        guard smc.writeUInt8(key: modeKey, value: 1) else { return false }
        return smc.writeFloat(key: targetKey, value: targetRPM)
    }

    /// Whether the SMC currently reports this fan in manual mode. A write can
    /// return KERN_SUCCESS without sticking, and thermalmonitord can reclaim a
    /// fan at any time, so the readback is the only trustworthy signal.
    func isManual(fanIndex: Int) -> Bool? {
        let modeKey = fanIndex == 0 ? SMCKey.fanMode0 : SMCKey.fanMode1
        guard let mode = smc.readUInt8(key: modeKey), mode <= 1 else { return nil }
        return mode == 1
    }

    /// Return a single fan to auto mode.
    @discardableResult
    func setAutoMode(fanIndex: Int) -> Bool {
        let modeKey = fanIndex == 0 ? SMCKey.fanMode0 : SMCKey.fanMode1
        guard smc.writeUInt8(key: modeKey, value: 0) else {
            Self.logger.error("Failed to set fan \(fanIndex) to auto")
            return false
        }
        Self.logger.info("Fan \(fanIndex) returned to auto mode")
        return true
    }

    /// Return both fans to auto and release the unlock flag.
    /// Must unlock first because F*Md writes require Ftst=1.
    @discardableResult
    func setAutoMode() -> Bool {
        let unlocked = unlock()
        let s0 = setAutoMode(fanIndex: 0)
        let s1 = setAutoMode(fanIndex: 1)
        // Attempt every recovery step even if an earlier one failed. A
        // failed Ftst release must never be acknowledged as system Auto.
        let released = releaseControl()
        let single = smc.readUInt8(key: SMCKey.fanCount) == 1
        return unlocked && s0 && (single || s1) && released
    }

    // MARK: - Sensor Reads

    func readFloat(key: String) -> Float? { smc.readFloat(key: key) }
    func readUInt8(key: String) -> UInt8? { smc.readUInt8(key: key) }
}
