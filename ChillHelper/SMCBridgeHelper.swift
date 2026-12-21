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
    private var modeKeys: [Int: String] = [:]
    private var hasFtst = false
    /// Fans with an accepted manual write. The mode register can lag, so one
    /// that still reads automatic must be written back too.
    private var claimed: Set<Int> = []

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

    // MARK: - Hardware Detection

    /// Uppercase through M4, lowercase from M5. Probe instead of trusting a
    /// model list. A failed probe is not cached, so it can recover.
    func modeKey(_ fanIndex: Int) -> String? {
        if let key = modeKeys[fanIndex] { return key }
        let keys = fanIndex == 0 ? [SMCKey.fanMode0, SMCKey.fanMode0Alt] : [SMCKey.fanMode1, SMCKey.fanMode1Alt]
        guard let key = keys.first(where: { smc.readUInt8(key: $0) != nil }) else { return nil }
        modeKeys[fanIndex] = key
        Self.logger.info("Fan \(fanIndex) mode key: \(key, privacy: .public)")
        return key
    }

    /// Fans this helper can drive, or nil if the count is unreadable or zero.
    var fanCount: Int? {
        guard let count = smc.readUInt8(key: SMCKey.fanCount), count > 0 else { return nil }
        return min(Int(count), 2)
    }

    private func readFtst() -> UInt8? {
        let value = smc.readUInt8(key: SMCKey.ftst)
        if value != nil { hasFtst = true }
        return value
    }

    /// Macs with the lowercase key accept manual mode directly.
    var needsUnlock: Bool {
        guard modeKey(0) != SMCKey.fanMode0Alt else { return false }
        return readFtst() != nil || hasFtst
    }

    var isUnlocked: Bool { readFtst() == 1 }

    // MARK: - Fan Control

    func mode(fanIndex: Int) -> UInt8? {
        modeKey(fanIndex).flatMap { smc.readUInt8(key: $0) }
    }

    /// Whether the SMC currently reports this fan in manual mode. A write can
    /// return KERN_SUCCESS without sticking, and thermalmonitord can reclaim a
    /// fan at any time, so the readback is the only trustworthy signal.
    func isManual(fanIndex: Int) -> Bool? {
        mode(fanIndex: fanIndex).map { $0 == 1 }
    }

    /// Mode 0 is Auto and 3 is system managed. Unknown modes never qualify.
    private func isAutomatic(fanIndex: Int) -> Bool {
        let value = mode(fanIndex: fanIndex)
        return value == 0 || value == 3
    }

    /// Every fan is system owned and the unlock flag, if this Mac has one, is clear.
    var isAutomatic: Bool {
        guard let count = fanCount, (0..<count).allSatisfy(isAutomatic(fanIndex:)) else { return false }
        let ftst = readFtst()
        return ftst == 0 || (ftst == nil && !hasFtst)
    }

    /// Ask for manual mode once. Rejections are normal until macOS yields.
    @discardableResult
    func claim(fanIndex: Int) -> Bool {
        guard let key = modeKey(fanIndex), smc.writeUInt8(key: key, value: 1) else { return false }
        claimed.insert(fanIndex)
        return true
    }

    @discardableResult
    func writeTarget(fanIndex: Int, targetRPM: Float) -> Bool {
        smc.writeFloat(key: fanIndex == 0 ? SMCKey.fanTarget0 : SMCKey.fanTarget1, value: targetRPM)
    }

    func targetMatches(fanIndex: Int, targetRPM: Float) -> Bool {
        guard let saved = smc.readFloat(key: fanIndex == 0 ? SMCKey.fanTarget0 : SMCKey.fanTarget1) else { return false }
        return abs(saved - targetRPM) < 25
    }

    /// The firmware clamps to the reported range. Do the same first, so the
    /// readback can match.
    func clamp(_ target: Float, fanIndex: Int) -> Float {
        let low = smc.readFloat(key: fanIndex == 0 ? SMCKey.fanMin0 : SMCKey.fanMin1) ?? 0
        let high = smc.readFloat(key: fanIndex == 0 ? SMCKey.fanMax0 : SMCKey.fanMax1) ?? 0
        guard low.isFinite, high.isFinite, low >= 0, high > low else { return target }
        return min(max(target, low), high)
    }

    /// Re-apply manual fan target from the maintain loop. Silent on success.
    @discardableResult
    func reapplyManual(fanIndex: Int, targetRPM: Float) -> Bool {
        claim(fanIndex: fanIndex) && writeTarget(fanIndex: fanIndex, targetRPM: targetRPM)
    }

    /// Return a single fan to auto mode.
    @discardableResult
    func setAutoMode(fanIndex: Int) -> Bool {
        guard let key = modeKey(fanIndex), smc.writeUInt8(key: key, value: 0) else {
            Self.logger.error("Failed to set fan \(fanIndex) to auto")
            return false
        }
        claimed.remove(fanIndex)
        Self.logger.info("Fan \(fanIndex) returned to auto mode")
        return true
    }

    /// Return every fan to auto and release the unlock flag, then wait for
    /// the registers to agree. Clearing Ftst takes up to 0.4s to show on M4.
    /// Success is the hardware state, never the write replies.
    @discardableResult
    func setAutoMode() -> Bool {
        for index in 0..<(fanCount ?? 2) where claimed.contains(index) || !isAutomatic(fanIndex: index) {
            if setAutoMode(fanIndex: index) || isAutomatic(fanIndex: index) { continue }
            // Older Macs can refuse mode writes without the unlock.
            if needsUnlock, unlock() { setAutoMode(fanIndex: index) }
        }
        // Attempt the release even if a mode write failed.
        if readFtst() != 0, hasFtst { releaseControl() }
        for attempt in 0..<30 {
            if isAutomatic {
                claimed.removeAll()
                return true
            }
            if attempt < 29 { usleep(50_000) }
        }
        return false
    }

    // MARK: - Sensor Reads

    func readFloat(key: String) -> Float? { smc.readFloat(key: key) }
    func readUInt8(key: String) -> UInt8? { smc.readUInt8(key: key) }
}
