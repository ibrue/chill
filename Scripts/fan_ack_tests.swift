// Memory-only. The helper is never started and all I/O goes to this fixture.
import Foundation
import Security

private final class Registers: SMCBridgeAccess {
    var bytes: [String: UInt8] = ["FNum": 2, "Ftst": 0, "F0Md": 0, "F1Md": 0]
    var targets: [String: Float] = [:]
    var ignore: String?
    var readsUntilYield: Int?
    var protectedWrites = 0
    var rejectRelease = false
    var calls = [String]()

    func readFloat(key: String) -> Float? { targets[key] }
    func readUInt8(key: String) -> UInt8? {
        if key == "F0Md", bytes["Ftst"] == 1, let reads = readsUntilYield {
            if reads == 0 {
                bytes["F0Md"] = 0
                bytes["F1Md"] = 0
                readsUntilYield = nil
            } else {
                readsUntilYield = reads - 1
            }
        }
        return bytes[key]
    }
    func writeFloat(key: String, value: Float) -> Bool {
        calls.append(key)
        if ignore != key { targets[key] = value }
        return true
    }
    func writeUInt8(key: String, value: UInt8) -> Bool {
        calls.append(key)
        if key == "Ftst", value == 0, rejectRelease { return false }
        if key.hasSuffix("Md"), bytes[key] == 3 {
            protectedWrites += 1
            return false // SMC 130
        }
        guard bytes[key] != nil else { return false }
        if ignore != key { bytes[key] = value }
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
        for key in ["FNum", "Ftst", "F0Md", "F1Md"] {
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
        func systemFans() -> Registers {
            let r = Registers()
            r.bytes["F0Md"] = 3
            r.bytes["F1Md"] = 3
            return r
        }
        do {
            let r = systemFans()
            let daemon = ChillHelperDaemon(smc: SMCBridgeHelper(smc: r), model: "Mac16,8")
            precondition(send(daemon, nil) && send(daemon, nil) && r.calls.isEmpty)
            r.readsUntilYield = 2
            let done = DispatchSemaphore(value: 0)
            daemon.setFanMode(manual: true, fanIndex: 0, targetRPM: 3800) { ok in
                precondition(ok)
                done.signal()
            }
            precondition(send(daemon, 1))
            precondition(done.wait(timeout: .now() + 1) == .success)
            precondition(r.protectedWrites == 0 && r.targets == ["F0Tg": 3800, "F1Tg": 4000])
            precondition(send(daemon, nil) && r.bytes["Ftst"] == 0)
            r.ignore = "F0Tg"
            precondition(!send(daemon, 0, 4500) && !send(daemon, 1))
            precondition(r.bytes["Ftst"] == 0 && send(daemon, nil))
        }
        do {
            let r = systemFans()
            let daemon = ChillHelperDaemon(smc: SMCBridgeHelper(smc: r), model: "Mac16,8",
                                            handoffTimeout: .milliseconds(50))
            precondition(!send(daemon, 0) && !send(daemon, 1))
            precondition(r.calls == ["Ftst", "Ftst"] && r.bytes["Ftst"] == 0)
            precondition(send(daemon, nil))
            r.readsUntilYield = 0
            precondition(send(daemon, 0) && send(daemon, nil))
        }
        for disconnect in [false, true] {
            let r = systemFans()
            let daemon = ChillHelperDaemon(smc: SMCBridgeHelper(smc: r), model: "Mac16,8")
            let client = UUID()
            daemon.clientConnected(client)
            let done = DispatchGroup()
            for index in 0...1 {
                done.enter()
                daemon.setFanMode(manual: true, fanIndex: index, targetRPM: 4100) { ok in
                    precondition(!ok)
                    done.leave()
                }
            }
            if disconnect { daemon.clientDisconnected(client) } else { precondition(send(daemon, nil)) }
            precondition(done.wait(timeout: .now() + 1) == .success)
            Thread.sleep(forTimeInterval: 0.15)
            precondition(r.bytes["Ftst"] == 0 && r.calls == ["Ftst", "Ftst"] && r.targets.isEmpty)
        }
        for key in ["FNum", "Ftst", "F0Md", "F1Md"] {
            let r = systemFans()
            r.bytes[key] = nil
            let daemon = ChillHelperDaemon(smc: SMCBridgeHelper(smc: r), model: "Mac16,8")
            precondition(!send(daemon, 0) && r.calls.isEmpty)
        }
        for model in ["Mac17,9", "Mac17,8"] {
            do {
                let r = systemFans()
                let daemon = ChillHelperDaemon(smc: SMCBridgeHelper(smc: r), model: model)
                precondition(!send(daemon, 0) && r.calls.isEmpty)
            }
            do {
                let r = Registers()
                let daemon = ChillHelperDaemon(smc: SMCBridgeHelper(smc: r), model: model)
                precondition(send(daemon, nil) && r.calls.isEmpty)
                r.ignore = "F0Tg"
                precondition(!send(daemon, 0))
                let afterRecovery = r.calls
                precondition(!send(daemon, 1) && r.calls == afterRecovery)
                precondition(r.bytes["Ftst"] == 0 && r.bytes["F0Md"] == 0 && r.bytes["F1Md"] == 0)
                r.ignore = nil
                precondition(send(daemon, nil))
                precondition(send(daemon, 0) && send(daemon, 1) && send(daemon, nil))
            }
            for missing in ["Ftst", "F0Md", "F1Md", "FNum"] {
                let r = Registers()
                r.bytes[missing] = nil
                r.bytes["F0md"] = 0
                r.bytes["F1md"] = 0
                let daemon = ChillHelperDaemon(smc: SMCBridgeHelper(smc: r), model: model)
                precondition(!send(daemon, 0) && r.calls.isEmpty)
            }
            for key in ["F1Md", "F1Tg"] {
                let r = Registers()
                r.ignore = key
                let daemon = ChillHelperDaemon(smc: SMCBridgeHelper(smc: r), model: model)
                precondition(send(daemon, 0))
                precondition(!send(daemon, 1))
                precondition(r.bytes["F0Md"] == 0 && r.bytes["F1Md"] == 0 && r.bytes["Ftst"] == 0)
            }
            let r = Registers()
            let daemon = ChillHelperDaemon(smc: SMCBridgeHelper(smc: r), model: model)
            precondition(send(daemon, 0) && send(daemon, 1))
            precondition(send(daemon, 1, 4100))
            precondition(send(daemon, nil))
            precondition(Set(r.calls).isSubset(of: ["Ftst", "F0Md", "F1Md", "F0Tg", "F1Tg"]))
            r.bytes["F1Md"] = 1
            r.ignore = "F1Md"
            precondition(!send(daemon, nil))
        }
        let r = Registers()
        r.rejectRelease = true
        let helper = SMCBridgeHelper(smc: r)
        precondition(!helper.setAutoMode())
        precondition(r.bytes["F0Md"] == 0 && r.bytes["F1Md"] == 0)
        r.rejectRelease = false
        r.bytes["FNum"] = 1
        r.bytes["F1Md"] = nil
        precondition(helper.setAutoMode())
        print("Simulated mode and target readback, missing keys, partial failure and Auto release passed")
    }
}
