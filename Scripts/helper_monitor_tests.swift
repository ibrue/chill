import Foundation

private final class ReadOnlyBridge: SMCBridgeAccess {
    var readings: [String: Float] = [:]
    var queries: [String] = []
    func readFloat(key: String) -> Float? {
        queries.append(key)
        return readings[key]
    }
    func readUInt8(key: String) -> UInt8? { key == "FNum" ? 2 : nil }
    func writeFloat(key: String, value: Float) -> Bool { fatalError("Unexpected write") }
    func writeUInt8(key: String, value: UInt8) -> Bool { fatalError("Unexpected write") }
}

@main
struct HelperMonitorTests {
    static func main() {
        // Exercise only readSensors against an injected fake. No daemon start or XPC.
        let bridge = ReadOnlyBridge()
        func poll(_ model: String, _ readings: [String: Float]) -> [String: Float] {
            bridge.readings = readings
            bridge.queries = []
            let daemon = ChillHelperDaemon(smc: SMCBridgeHelper(smc: bridge), model: model)
            let done = DispatchSemaphore(value: 0)
            var result: [String: Float] = [:]
            daemon.readSensors { result = $0; done.signal() }
            precondition(done.wait(timeout: .now() + 2) == .success)
            return result
        }
        for model in ["MacBookPro18,3", "Mac14,9", "Mac15,6", "Mac16,8", ""] {
            let values = poll(model, ["Tg0j": 101, "TG0D": 49, "Tp09": 55])
            precondition(values["Tg05"] == 49 && values["Tg0j"] == nil)
            precondition(Set(bridge.queries).isDisjoint(with: SupplementalGPUReader.candidates))
        }
        for model in ["Mac17,9", "Mac17,8"] {
            let values = poll(model, ["Tp0j": 39, "Tg0j": 101, "F0Ac": 0, "F1Ac": 0])
            precondition(values["Tp09"] == 39 && values["Tg0j"] == 101 && values["Tg05"] == nil)
            precondition(values["FNum"] == 2 && values["F1Ac"] == 0)
            precondition(values[ChillConstants.helperRoot] == (geteuid() == 0 ? 1 : 0))
            precondition(values[ChillConstants.helperResetPending] == 0)
            precondition(poll(model, ["Tp0j": 44])["Tg0j"] == nil)
            precondition(poll(model, ["Tg05": 53, "Tg0j": 102])["Tg05"] == 53)
            precondition(!bridge.queries.contains("Tg0j"))
        }
        // Unknown energy modes are refused before pmset can run.
        for mode in [-1, 3, 99] {
            let done = DispatchSemaphore(value: 0)
            var saved = true
            ChillHelperDaemon(smc: SMCBridgeHelper(smc: bridge)).setEnergyMode(battery: true, mode: mode) {
                saved = $0
                done.signal()
            }
            precondition(done.wait(timeout: .now() + 2) == .success && !saved)
        }
        var param = SMCParamStruct()
        precondition(SMCBridge.accepted(0, param))
        precondition(!SMCBridge.accepted(-1, param))
        param.keyInfo.dataSize = 4
        param.keyInfo.dataType = 0x666c7420
        param.setBytesArray(smcBytesFromFloat(55.25))
        precondition(SMCBridge.gpuTemperature(param) == 55.25)
        param.result = 132
        precondition(!SMCBridge.accepted(0, param))
        param.result = 130
        precondition(!SMCBridge.accepted(0, param))
        precondition(SMCBridge.gpuTemperature(param) == nil)
        param.result = 0
        param.keyInfo.dataSize = 2
        precondition(SMCBridge.gpuTemperature(param) == nil)
        param.keyInfo.dataType = 0x73703738
        param.setBytesArray([42, 128])
        precondition(SMCBridge.gpuTemperature(param) == 42.5)
        // M6 reads its extra cores and GPU sensors. The GPU stays display only.
        for model in ["Mac18,1", "Mac18,5"] {
            let values = poll(model, ["Tp0m": 71, "Tp09": 55, "Tg1e": 64])
            precondition(values["Tp09"] == 71 && values["Tg1e"] == 64 && values["Tg05"] == nil)
        }
        precondition(poll("Mac16,8", ["Tp0m": 71, "Tp09": 55])["Tp09"] == 55)
        var reader = SupplementalGPUReader(model: "Mac17,9")
        precondition(reader.read(at: 0) { $0 == "Tg1Y" ? 48 : .nan }?.key == "Tg1Y")
        precondition(reader.read(at: 1) { $0 == "Tg1Y" ? 49 : 72 }?.value == 49)
        precondition(reader.read(at: 2) { $0 == "Tg0U" ? 50 : 126 }?.key == "Tg0U")
        precondition(reader.read(at: 3) { _ in 0 } == nil)
        precondition(reader.read(at: 4) { _ in fatalError("Retried too soon") } == nil)
        precondition(reader.read(at: 33) { _ in 51 }?.value == 51)
        print("Read-only helper fixtures passed for legacy models, M5 Pro discovery, errors and recovery")
    }
}
