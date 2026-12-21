import Foundation

/// Run with bash Scripts/power_probe.sh. No helper, fan or process access.
@main
struct PowerProbe {
    private static func watts(_ value: Double?) -> String {
        value.map { String(format: "%.2f W", $0) } ?? "—"
    }

    private static func describe(_ split: ComponentEnergy.Split) -> String {
        var parts = ["CPU \(watts(split.cpu))", "GPU \(watts(split.gpu))",
                     "Memory \(watts(split.memory))", "Memory controller \(watts(split.controller))",
                     "Neural Engine \(watts(split.neural))", "Other chip \(watts(split.chipRemainder))"]
        if let rest = split.remainder {
            parts.append("Backlight \(watts(split.backlight))")
            parts.append("Unattributed \(watts(rest))")
        }
        return parts.joined(separator: " | ")
    }

    static func main() async throws {
        let wait = CommandLine.arguments.contains("--wait")
        guard CommandLine.arguments.count == (wait ? 2 : 1) else {
            print("Usage: bash Scripts/power_probe.sh [--wait]")
            exit(2)
        }
        let reader = PowerFlowReader()
        print("Chill power test · \(ProcessInfo.processInfo.operatingSystemVersionString)")
        print(wait ? "Waiting up to 75 seconds for a matched Mac breakdown." : "Sampling for 10 seconds.")
        print("Values are estimates. A dash means unavailable.")
        var printed: PowerFlow?
        var sawCounters = false
        for second in 0...(wait ? 75 : 10) {
            if second > 0 { try await Task.sleep(for: .seconds(1)) }
            let sample = await reader.read()
            if let flow = sample.snapshot, flow.sampleCount == nil || flow.sampleCount != printed?.sampleCount || flow.components != printed?.components {
                let age = flow.updatedAt.map { " · \(max(0, Int(-$0.timeIntervalSinceNow)))s old" } ?? ""
                print("[\(second)s] Mac \(watts(flow.system))\(age)")
                if let split = flow.components {
                    print("  Matched system breakdown · \(describe(split))")
                    sawCounters = true
                }
                printed = flow
            }
            if sample.snapshot == nil {
                printed = nil
                if second.isMultiple(of: 10) { print("[\(second)s] Battery telemetry unavailable") }
            }
            if let live = sample.livePower, !wait || second <= 2 || second.isMultiple(of: 10) {
                let label = live.chipOnly ? "Chip only" : "Live Mac (SMC)"
                print("[\(second)s] \(label) \(watts(live.total)) · \(describe(live))")
                sawCounters = true
            }
            if wait && sample.snapshot?.components != nil { break }
        }
        if !sawCounters { print("No usable component interval.") }
        if printed?.components == nil {
            print(wait ? "A matched system total was unavailable." : "For a fresh system total, run again with --wait.")
        }
        print("Live readings and the battery snapshot have different timing. Do not add the totals.")
    }
}
