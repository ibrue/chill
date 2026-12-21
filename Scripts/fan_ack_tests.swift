// Memory-only. The helper is never started and all I/O goes to this fixture.
import Foundation
import Security

private final class Registers: SMCBridgeAccess {
    var bytes: [String: UInt8] = ["FNum": 2, "Ftst": 0, "F0Md": 0, "F1Md": 0]
    var targets: [String: Float] = [:]
    var ignore: String?
    var rejectRelease = false
    var calls = [String]()

    func readFloat(key: String) -> Float? { targets[key] }
    func readUInt8(key: String) -> UInt8? { bytes[key] }
    func writeFloat(key: String, value: Float) -> Bool {
        calls.append(key)
        if ignore != key { targets[key] = value }
        return true
    }
    func writeUInt8(key: String, value: UInt8) -> Bool {
        calls.append(key)
        if key == "Ftst", value == 0, rejectRelease { return false }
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
        for model in ["Mac17,9", "Mac17,8"] {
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
