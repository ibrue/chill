import Foundation
import IOKit

/// An independent read-only connection, so the report still works when the
/// helper is unreachable. Neither the control loop nor its snapshots are used.
enum DeveloperTest {
    struct Context {
        let profile: String
        let boost: String
        let controlStatus: String
        let lastBoostFailure: (date: Date, reason: String)?
        let manualFailure: String?
    }

    struct Report {
        let summary: String
        let text: String
    }

    struct Probe {
        var values: [String: Float] = [:]
        var lines: [String] = []
        var error: String?
    }

    static let fanKeys = [
        SMCKey.fanCount, SMCKey.ftst,
        SMCKey.fanMode0, SMCKey.fanMode0Alt, SMCKey.fanTarget0, SMCKey.fanActual0, SMCKey.fanMin0, SMCKey.fanMax0,
        SMCKey.fanMode1, SMCKey.fanMode1Alt, SMCKey.fanTarget1, SMCKey.fanActual1, SMCKey.fanMin1, SMCKey.fanMax1
    ]
    static let gpuKeys = [SMCKey.gpuDie, SMCKey.gpuDieAlt] + SupplementalGPUReader.candidates
    static let keys = fanKeys + gpuKeys + SMCKey.cpuCoreSensors + SMCKey.m6CPUCoreSensors + [
        SMCKey.cpuProximity, SMCKey.keyboardTemp, SMCKey.keyboardTempAlt,
        SMCKey.batteryTemp, SMCKey.ambientTemp, SMCKey.systemWatts
    ]

    private enum Event {
        case helper([String: Float]), direct(Probe), power([String]), timeout
    }

    /// Use a single deadline for every source. A missing XPC reply or a slow
    /// driver must not hang Settings or discard the other sources' results.
    @MainActor
    static func run(context: Context, readHelper: (@escaping ([String: Float]) -> Void) -> Void,
                    readDirect: @escaping @Sendable () -> Probe = { probe() },
                    readPower: @escaping @Sendable () async -> [String] = { [] },
                    timeout: TimeInterval = 4) async -> Report {
        let (events, sink) = AsyncStream<Event>.makeStream()
        defer { sink.finish() }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { _ = sink.yield(.timeout) }
        DispatchQueue.global(qos: .utility).async { _ = sink.yield(.direct(readDirect())) }
        Task.detached(priority: .utility) { _ = sink.yield(.power(await readPower())) }
        readHelper { _ = sink.yield(.helper($0)) }
        var helper: [String: Float]?
        var direct: Probe?
        var power: [String]?
        loop: for await event in events {
            switch event {
            case .helper(let sample): helper = sample
            case .direct(let sample): direct = sample
            case .power(let sample): power = sample
            case .timeout: break loop
            }
            if helper != nil && direct != nil && power != nil { break }
        }
        return report(context, helper: helper, direct: direct ?? Probe(error: "Timed out"),
                      power: power ?? ["Timed out"])
    }

    static func probe() -> Probe {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(ChillConstants.smcServiceName))
        guard service != IO_OBJECT_NULL else { return Probe(error: "AppleSMC service missing") }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        let result = IOServiceOpen(service, mach_task_self_, 0, &connection)
        guard result == KERN_SUCCESS else { return Probe(error: "AppleSMC open failed (\(result))") }
        defer { IOServiceClose(connection) }
        return collect { input in
            var request = input
            var response = SMCParamStruct()
            let size = MemoryLayout<SMCParamStruct>.size
            var length = size
            let kr = IOConnectCallStructMethod(connection, 2, &request, size, &response, &length)
            return (kr, length, response)
        }
    }

    static func collect(query: (SMCParamStruct) -> (kern_return_t, Int, SMCParamStruct)) -> Probe {
        var result = Probe()
        for key in keys {
            var request = SMCParamStruct()
            request.key = key.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
            request.data8 = 9 // get key info
            let (kr, length, info) = query(request)
            let size = info.keyInfo.dataSize
            let expected = MemoryLayout<SMCParamStruct>.size
            guard kr == KERN_SUCCESS, length == expected, info.result == 0, (1...32).contains(size) else {
                result.lines.append("\(key) info IOKit=\(kr) length=\(length) result=\(info.result) status=\(info.status) size=\(size)")
                continue
            }
            let type = withUnsafeBytes(of: info.keyInfo.dataType.bigEndian) {
                $0.allSatisfy { (32...126).contains($0) } ? String(decoding: $0, as: UTF8.self) : "????"
            }
            let metadata = "\(key) '\(type)' size=\(size) attributes=\(info.keyInfo.dataAttributes)"
            request.data8 = 5 // read key
            request.keyInfo = info.keyInfo
            let (readKR, readLength, response) = query(request)
            guard readKR == KERN_SUCCESS, readLength == expected, response.result == 0 else {
                result.lines.append("\(metadata) read IOKit=\(readKR) length=\(readLength) result=\(response.result) status=\(response.status)")
                continue
            }
            let bytes = Array(response.getBytesArray().prefix(Int(size)))
            let value: Float?
            switch (type, bytes.count) {
            case ("flt ", 4): value = floatFromSMCBytes(bytes)
            case ("sp78", 2): value = Float(Int16(bitPattern: uint16FromSMCBytes(bytes))) / 256
            case ("ui8 ", 1): value = Float(bytes[0])
            default: value = nil
            }
            // A numeric payload with the wrong type isn't a valid mode or count.
            let valid = value.flatMap { $0.isFinite && SMCBridge.validFanFormat(key, info.keyInfo) ? $0 : nil }
            result.values[key] = valid
            let raw = bytes.map { String(format: "%02x", $0) }.joined()
            result.lines.append("\(metadata) raw=\(raw) value=\(valid.map { String($0) } ?? "unsupported or invalid")")
        }
        return result
    }

    static func report(_ context: Context, helper: [String: Float]?, direct: Probe,
                       power: [String] = []) -> Report {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "development"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
        let date = ISO8601DateFormatter()
        let helperStatus = helper.map { $0.isEmpty ? "No helper readings" : "Helper responded" } ?? "Helper timed out"
        let sample = MonitorSnapshot(ChillConstants.sensorValues(helper ?? [:]))
        let raw = direct.values
        let detail: String
        if let error = direct.error {
            detail = error
        } else if raw[SMCKey.fanCount] == 0 {
            detail = "No fans reported"
        } else if let count = raw[SMCKey.fanCount], count == 1 || count == 2 {
            let modes = (0..<Int(count)).map { index -> String in
                let standard = index == 0 ? SMCKey.fanMode0 : SMCKey.fanMode1
                let alternative = index == 0 ? SMCKey.fanMode0Alt : SMCKey.fanMode1Alt
                // M5 and later only have the lowercase key. Never infer
                // control state from a target RPM.
                switch raw[standard] ?? raw[alternative] {
                case 0: return "Fan \(index) Auto"
                case 1: return "Fan \(index) Manual"
                case 3:
                    return "Fan \(index) System (3)"
                case .some: return "Fan \(index) unknown mode"
                case nil: return "Fan \(index) unavailable"
                }
            }
            detail = "Mode readings · " + modes.joined(separator: ", ")
        } else {
            detail = "Fan count unavailable"
        }
        let summary = "\(helperStatus) · \(detail)"
        var lines = [
            "Chill \(version) (\(build)) developer test • \(date.string(from: Date()))",
            "Model \(SupplementalGPUReader.machineModel()) • \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Read-only. No fan commands sent.",
            "Write support and physical response untested.",
            "Profile \(context.profile) • Auto Boost \(context.boost) • \(context.controlStatus)",
            summary
        ]
        switch helper?[ChillConstants.helperRoot] {
        case 1: lines.append("Helper privileges • running as root")
        case 0: lines.append("Helper privileges • not running as root")
        default: lines.append("Helper privileges • unknown")
        }
        if helper?[ChillConstants.helperResetPending] == 1 {
            lines.append("Manual commands blocked • helper awaiting Auto reset")
        }
        if let code = helper?[ChillConstants.helperLastFailure], let failure = FanFailure(rawValue: Int(code)) {
            lines.append("Last fan failure • \(failure.description)")
        }
        if let failure = context.lastBoostFailure {
            lines.append("Last boost stop \(date.string(from: failure.date)) • \(failure.reason)")
        }
        if let failure = context.manualFailure { lines.append(failure) }
        if let helper, !helper.isEmpty {
            lines += ["", "Helper snapshot • Fan speeds \(sample.fanStatus.lowercased())",
                      "CPU \(sample.cpu.map { "\($0) °C" } ?? "unavailable") • GPU \(sample.displayGPU.map { "\($0) °C" } ?? "unavailable")"]
            if let issue = sample.fanControlIssue, sample.count != 0 { lines.append(issue) }
            if let count = helper[SMCKey.fanCount], let directCount = raw[SMCKey.fanCount], count != directCount {
                lines.append("Fan counts disagree • helper \(count) • direct \(directCount)")
            }
            if let gpu = sample.supplementalGPU { lines.append("GPU \(gpu.key) is display only") }
            // CPU and GPU primary keys here may be aliases for fallback sensors.
            lines.append("Helper values (includes sensor aliases)")
            for key in keys {
                if let value = helper[key] { lines.append("\(key) \(value.isFinite ? String(value) : "invalid")") }
            }
        }
        if !power.isEmpty { lines += ["", "Power readings"] + power }
        lines += ["", "Direct AppleSMC readings"]
        if let error = direct.error { lines.append(error) }
        lines += direct.lines
        return Report(summary: summary, text: lines.joined(separator: "\n"))
    }
}
