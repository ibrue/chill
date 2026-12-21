// Memory-only. The helper is never started and all I/O goes to this fixture.
import Foundation
import Security

private final class Registers: SMCBridgeAccess {
    var bytes: [String: UInt8] = ["FNum": 2, "Ftst": 0, "F0Md": 0, "F1Md": 0]
    var floats: [String: Float] = ["F0Mn": 2317, "F0Mx": 7826, "F1Mn": 2317, "F1Mx": 7826]
    var ignore: String?
    /// Seconds after the unlock before the firmware accepts a mode write.
    var yieldDelay: TimeInterval?
    private var unlockedAt: Date?
    /// The firmware replies before the register changes.
    var targetLag: TimeInterval = 0
    private var landing: [String: (value: Float, at: Date)] = [:]
    var rejectRelease = false
    var calls = [String]()
    var targets: [String: Float] { floats.filter { $0.key.hasSuffix("Tg") } }

    func readFloat(key: String) -> Float? {
        if let next = landing[key], Date() >= next.at {
            floats[key] = next.value
            landing[key] = nil
        }
        return floats[key]
    }
    func readUInt8(key: String) -> UInt8? { bytes[key] }
    func writeFloat(key: String, value: Float) -> Bool {
        calls.append(key)
        if ignore == key { return true }
        if targetLag == 0 {
            floats[key] = value
        } else if landing[key]?.value != value {
            landing[key] = (value, Date().addingTimeInterval(targetLag))
        }
        return true
    }
    func writeUInt8(key: String, value: UInt8) -> Bool {
        guard let old = bytes[key] else { return false }
        if key == "Ftst", value == 0, rejectRelease { return false }
        if key.lowercased().hasSuffix("md"), old == 3, let yieldDelay {
            guard let unlockedAt, Date().timeIntervalSince(unlockedAt) >= yieldDelay else { return false } // SMC 130
        }
        calls.append(key)
        if ignore == key { return true }
        bytes[key] = value
        if key == "Ftst" {
            if value == 1, old == 0 { unlockedAt = Date() }
            if value == 0 {
                unlockedAt = nil
                // thermalmonitord takes the fans straight back
                if yieldDelay != nil { for fan in ["F0Md", "F1Md"] where bytes[fan] == 0 { bytes[fan] = 3 } }
            }
        }
        return true
    }
}

@main
struct FanAcknowledgementTests {
    static func main() {
        var requirement: SecRequirement?
        precondition(SecRequirementCreateWithString(ChillHelperDaemon.releaseClient as CFString, [],
                                                   &requirement) == errSecSuccess)
        NSXPCListener.anonymous().setConnectionCodeSigningRequirement(ChillHelperDaemon.releaseClient)
        let byte = SMCKeyInfoData(dataSize: 1, dataType: 0x75693820)
        let float = SMCKeyInfoData(dataSize: 4, dataType: 0x666c7420)
        for key in ["FNum", "Ftst", "F0Md", "F1Md", "F0md", "F1md"] {
            precondition(SMCBridge.validFanFormat(key, byte) && !SMCBridge.validFanFormat(key, float))
        }
        for key in ["F0Tg", "F1Tg", "F0Ac", "F1Ac", "F0Mx", "F1Mx"] {
            precondition(SMCBridge.validFanFormat(key, float) && !SMCBridge.validFanFormat(key, byte))
            precondition(!SMCBridge.validFanFormat(key, SMCKeyInfoData(dataSize: 4, dataType: 0)))
        }
        func send(_ daemon: ChillHelperDaemon, _ index: Int?, _ target: Float = 4000) -> Bool {
            let done = DispatchSemaphore(value: 0)
            var ok = false
            let reply: (Bool) -> Void = { value in ok = value; done.signal() }
            if let index {
                daemon.setFanMode(manual: true, fanIndex: index, targetRPM: target, reply: reply)
            } else {
                daemon.setAutoMode(reply: reply)
            }
            precondition(done.wait(timeout: .now() + 2) == .success)
            return ok
        }
        func pair(_ daemon: ChillHelperDaemon, _ a: Float, _ b: Float, timeout: TimeInterval = 14) -> [Bool] {
            let done = DispatchGroup()
            var results = [false, false]
            for (index, target) in [a, b].enumerated() {
                done.enter()
                daemon.setFanMode(manual: true, fanIndex: index, targetRPM: target) { results[index] = $0; done.leave() }
            }
            precondition(done.wait(timeout: .now() + timeout) == .success)
            return results
        }
        func daemon(_ r: Registers, handoff: Duration = .milliseconds(600)) -> ChillHelperDaemon {
            ChillHelperDaemon(smc: SMCBridgeHelper(smc: r), handoffTimeout: handoff, targetTimeout: .milliseconds(400))
        }
        /// M3 and M4: system mode 3 until thermalmonitord yields to Ftst.
        func m4(yield: TimeInterval) -> Registers {
            let r = Registers()
            r.bytes["F0Md"] = 3
            r.bytes["F1Md"] = 3
            r.yieldDelay = yield
            return r
        }
        /// M5 and M6: lowercase mode key and no Ftst.
        func direct(fans: UInt8, mode: UInt8) -> Registers {
            let r = Registers()
            r.bytes = ["FNum": fans, "F0md": mode]
            if fans == 2 { r.bytes["F1md"] = mode }
            return r
        }

        do {
            // Regression: an M4 Pro takes 6 to 8 seconds, with a late target
            // register. Uses the shipping timeouts for every M4 model.
            let r = m4(yield: 7)
            r.targetLag = 0.2
            let d = ChillHelperDaemon(smc: SMCBridgeHelper(smc: r))
            precondition(send(d, nil) && r.calls.isEmpty)
            precondition(pair(d, 3800, 4000) == [true, true])
            precondition(r.targets == ["F0Tg": 3800, "F1Tg": 4000] && r.bytes["Ftst"] == 1)
            // A small change is still written, and lands after the reply.
            precondition(send(d, 0, 3810))
            Thread.sleep(forTimeInterval: 0.3)
            precondition(r.readFloat(key: "F0Tg") == 3810)
            precondition(send(d, nil) && r.bytes["Ftst"] == 0 && r.bytes["F0Md"] == 3 && r.bytes["F1Md"] == 3)
        }
        do {
            // macOS never yields. Release, refuse the sibling, then recover.
            let r = m4(yield: 60)
            let d = daemon(r)
            precondition(pair(d, 3800, 4000) == [false, false] && !send(d, 1))
            precondition(r.calls == ["Ftst", "Ftst"] && r.bytes["Ftst"] == 0 && r.targets.isEmpty)
            precondition(send(d, nil))
            r.yieldDelay = 0.1
            precondition(send(d, 0) && send(d, nil))
        }
        for disconnect in [false, true] {
            let r = m4(yield: 60)
            let d = daemon(r, handoff: .seconds(5))
            let client = UUID()
            d.clientConnected(client)
            let done = DispatchGroup()
            for index in 0...1 {
                done.enter()
                d.setFanMode(manual: true, fanIndex: index, targetRPM: 4100) { ok in
                    precondition(!ok)
                    done.leave()
                }
            }
            if disconnect { d.clientDisconnected(client) } else { precondition(send(d, nil)) }
            precondition(done.wait(timeout: .now() + 1) == .success)
            Thread.sleep(forTimeInterval: 0.15)
            precondition(r.bytes["Ftst"] == 0 && r.calls == ["Ftst", "Ftst"] && r.targets.isEmpty)
        }
        for fans: UInt8 in [1, 2] {
            for mode: UInt8 in [0, 3] {
                let r = direct(fans: fans, mode: mode)
                r.targetLag = 0.15
                let d = daemon(r)
                precondition(send(d, nil) && r.calls.isEmpty)
                precondition(send(d, 0) && r.bytes["F0md"] == 1 && r.floats["F0Tg"] == 4000)
                // The firmware clamps out-of-range targets.
                precondition(send(d, 0, 9000) && r.floats["F0Tg"] == 7826)
                precondition(send(d, 0, 100) && r.floats["F0Tg"] == 2317)
                if fans == 2 { precondition(send(d, 1) && r.bytes["F1md"] == 1) }
                precondition(send(d, nil) && r.bytes["F0md"] == 0 && r.bytes["F1md"] ?? 0 == 0)
                precondition(Set(r.calls).isSubset(of: ["F0md", "F1md", "F0Tg", "F1Tg"]))
                if fans == 1 { precondition(!send(d, 1) && send(d, nil)) }
            }
        }
        do {
            // M1 and M2 without Ftst use the uppercase key directly.
            let r = Registers()
            r.bytes["Ftst"] = nil
            let d = daemon(r)
            precondition(pair(d, 3000, 3000) == [true, true] && send(d, nil))
            precondition(!r.calls.contains("Ftst") && r.bytes["F0Md"] == 0 && r.bytes["F1Md"] == 0)
        }
        // Unreadable state, or another tool in control. No takeover, no writes.
        for (key, value) in [("FNum", nil), ("F0Md", nil), ("F1Md", nil), ("F0Md", 2), ("F1Md", 1), ("Ftst", 1)] as [(String, UInt8?)] {
            let r = Registers()
            r.bytes[key] = value
            precondition(!send(daemon(r), 0) && r.calls.isEmpty)
        }
        for key in ["F0Md", "F1Md", "F0Tg", "F1Tg"] {
            let r = Registers()
            r.ignore = key
            let d = daemon(r)
            // Fan 0 may already be confirmed when fan 1 fails. Both are released.
            precondition(!pair(d, 4000, 4000)[1])
            let afterRecovery = r.calls
            precondition(!send(d, 0) && !send(d, 1) && r.calls == afterRecovery)
            precondition(r.bytes["Ftst"] == 0 && r.bytes["F0Md"] == 0 && r.bytes["F1Md"] == 0)
            r.ignore = nil
            precondition(send(d, nil) && pair(d, 4000, 4000) == [true, true])
            // A fan stuck in manual is never acknowledged as Auto.
            r.ignore = "F1Md"
            precondition(!send(d, nil))
        }
        let r = Registers()
        // Leftovers from a crashed helper
        for key in ["Ftst", "F0Md", "F1Md"] { r.bytes[key] = 1 }
        r.rejectRelease = true
        let helper = SMCBridgeHelper(smc: r)
        precondition(!helper.setAutoMode())
        precondition(r.bytes["F0Md"] == 0 && r.bytes["F1Md"] == 0)
        r.rejectRelease = false
        r.bytes["FNum"] = 1
        r.bytes["F1Md"] = nil
        precondition(helper.setAutoMode())
        print("Simulated M4 Pro handoff, M5 and M6 direct control, missing keys, partial failure and Auto release passed")
    }
}
