import Foundation
import IOKit

/// All IOKit and helper responses are fixtures. No service is opened.
@main
struct DeveloperTestTests {
    @MainActor static func main() async {
        let context = DeveloperTest.Context(
            profile: "Adaptive", boost: "failed", controlStatus: "Auto unconfirmed",
            lastBoostFailure: (Date(timeIntervalSince1970: 0), "Helper disconnected"),
            manualFailure: "Fan 1 control unconfirmed"
        )
        var queries: [String: [UInt8]] = [:]
        let size = MemoryLayout<SMCParamStruct>.size
        let direct = DeveloperTest.collect { request in
            let key = withUnsafeBytes(of: request.key.bigEndian) { String(decoding: $0, as: UTF8.self) }
            precondition(request.data8 == 9 || request.data8 == 5)
            precondition(request.getBytesArray().allSatisfy { $0 == 0 })
            queries[key, default: []].append(request.data8)
            var reply = SMCParamStruct()
            switch key {
            case "FNum", "F0md", "F1md":
                reply.keyInfo = SMCKeyInfoData(dataSize: 1, dataType: 0x75693820, dataAttributes: 7)
                reply.setBytesArray([key == "FNum" ? 2 : 0])
            case "F0Tg", "F1Tg", "F0Ac", "F1Ac", "F0Mx", "F1Mx", "Tp0j", "Tp0X":
                reply.keyInfo = SMCKeyInfoData(dataSize: 4, dataType: 0x666c7420)
                if request.data8 == 5 {
                    precondition(request.keyInfo.dataSize == 4)
                    if key == "F0Tg" { reply.result = 130 }
                    if key == "F1Tg" { return (KERN_FAILURE, size, reply) }
                    if key == "Tp0j" { reply.setBytesArray(smcBytesFromFloat(.nan)) }
                    if key == "Tp0X" { reply.setBytesArray(smcBytesFromFloat(38.5)) }
                    if key.hasSuffix("Mx") { reply.setBytesArray(smcBytesFromFloat(7826)) }
                }
            case "Tg0j", "Tg0U", "Tg0X":
                reply.keyInfo = SMCKeyInfoData(dataSize: 2, dataType: 0x73703738)
                reply.setBytesArray([42, 128])
                if key == "Tg0X" || (key == "Tg0U" && request.data8 == 5) {
                    return (KERN_SUCCESS, size - 1, reply)
                }
            case "TB1T":
                reply.keyInfo.dataSize = 33
            case "TA0P":
                reply.keyInfo = SMCKeyInfoData(dataSize: 1, dataType: 0x3f3f3f3f)
            default:
                reply.result = 132
            }
            return (KERN_SUCCESS, size, reply)
        }
        precondition(queries.count == DeveloperTest.keys.count && queries.count == direct.lines.count)
        precondition(queries.values.allSatisfy { $0 == [9] || $0 == [9, 5] })
        precondition(queries["F0Md"] == [9] && queries["F1Md"] == [9] && queries["Ftst"] == [9])
        precondition(queries["Tg0X"] == [9] && queries["TB1T"] == [9])
        precondition(direct.values == ["FNum": 2, "F0Ac": 0, "F1Ac": 0, "F0Mx": 7826, "F1Mx": 7826,
                                       "F0md": 0, "F1md": 0, "Tp0X": 38.5, "Tg0j": 42.5])
        // A zero float for the one-byte mode or count must never appear as Auto or fanless.
        let wrongType = DeveloperTest.collect { _ in
            var reply = SMCParamStruct()
            reply.keyInfo = SMCKeyInfoData(dataSize: 4, dataType: 0x666c7420)
            return (KERN_SUCCESS, size, reply)
        }
        precondition(wrongType.values["FNum"] == nil && wrongType.values["F0Md"] == nil)
        precondition(wrongType.values["F0Ac"] == 0)
        let helper: [String: Float] = ["FNum": 2, "F0Ac": 0, "F1Ac": 0, "F0Mx": 7826, "F1Mx": 7826,
                                       "Tp09": 38.5, "Tg0j": 42.5, "PSTR": .infinity, "PrivateKey": 5]
        let result = await DeveloperTest.run(context: context, readHelper: { $0(helper) }, readDirect: { direct })
        for line in ["Fan 0 Auto, Fan 1 Auto", "Fan speeds available", "GPU Tg0j is display only", "F0Ac 0.0",
                     "F0md 'ui8 ' size=1 attributes=7 raw=00 value=0.0", "result=132", "result=130",
                     "Helper disconnected", "Fan 1 control unconfirmed", "Auto unconfirmed", "PSTR invalid",
                     "Write support and physical response untested"] {
            precondition(result.text.contains(line), line)
        }
        precondition(!result.text.contains("PrivateKey"))
        precondition(result.text.contains("Helper privileges • unknown"))
        for flag: Float in [0, 1] {
            let flags = [ChillConstants.helperRoot: flag, ChillConstants.helperResetPending: 1 - flag]
            let reply = helper.merging(flags) { _, new in new }
            let report = DeveloperTest.report(context, helper: reply, direct: direct)
            precondition(report.text.contains(flag == 1 ? "privileges • running as root" : "privileges • not running as root"))
            precondition(report.text.contains("Manual commands blocked") == (flag == 0))
            precondition(ChillConstants.sensorValues(flags).isEmpty)
            precondition(ChillConstants.sensorValues(reply) == helper)
        }
        precondition(!result.text.contains("Power readings"))
        let powered = await DeveloperTest.run(context: context, readHelper: { $0(helper) }, readDirect: { direct },
                                              readPower: { ["Chip driver • test"] })
        precondition(powered.text.contains("Power readings\nChip driver • test"))
        let stuck = await DeveloperTest.run(context: context, readHelper: { $0(helper) }, readDirect: { direct },
                                            readPower: { try? await Task.sleep(for: .seconds(1)); return [] }, timeout: 0.2)
        precondition(stuck.text.contains("Power readings\nTimed out") && stuck.text.contains("F0Ac 0.0"))
        let failed = DeveloperTest.report(context, helper: helper.merging([ChillConstants.helperLastFailure: 3]) { $1 }, direct: direct)
        precondition(failed.text.contains("Last fan failure • manual mode was not accepted in time"))
        let missing = await DeveloperTest.run(context: context, readHelper: { $0([:]) },
                                              readDirect: { .init(error: "AppleSMC open failed") })
        precondition(missing.summary == "No helper readings · AppleSMC open failed")
        let noReply = await DeveloperTest.run(context: context, readHelper: { _ in },
                                              readDirect: { direct }, timeout: 0.2)
        precondition(noReply.summary.contains("timed out") && noReply.text.contains("Tp0X 'flt '"))
        let slowDriver = await DeveloperTest.run(context: context, readHelper: { $0(helper) },
                                                readDirect: {
                                                    Thread.sleep(forTimeInterval: 0.3)
                                                    return direct
                                                }, timeout: 0.05)
        precondition(slowDriver.text.contains("F0Ac 0.0") && slowDriver.text.contains("Timed out"))
        func summary(_ values: [String: Float]) -> String {
            DeveloperTest.report(context, helper: helper, direct: .init(values: values)).summary
        }
        precondition(summary(["FNum": 0]).contains("No fans reported"))
        precondition(summary(["FNum": 1, "F0Md": 0]).hasSuffix("Fan 0 Auto"))
        precondition(summary(["FNum": 2, "F0Md": 0, "F1Md": 1]).hasSuffix("Fan 0 Auto, Fan 1 Manual"))
        precondition(summary(["FNum": 2, "F0Md": 3, "F1Md": 3]).hasSuffix("Fan 0 System (3), Fan 1 System (3)"))
        precondition(summary(["FNum": 1, "F0md": 1]).hasSuffix("Fan 0 Manual"))
        precondition(summary(["FNum": 1, "F0Md": 2]).contains("unknown mode"))
        precondition(summary(["FNum": 2, "F0Md": 0]).contains("Fan 1 unavailable"))
        precondition(summary(["FNum": .nan]).contains("Fan count unavailable"))
        print("Developer Test passed (simulated reads, missing values, timeouts and report privacy)")
    }
}
