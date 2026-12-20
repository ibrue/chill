// swiftc Shared/SMCKeys.swift Chill/Models/MonitorSnapshot.swift Scripts/monitor_tests.swift -o /tmp/chill-monitor-tests && /tmp/chill-monitor-tests
import Foundation

@main
struct MonitoringTests {
    static func main() {
        let dual = MonitorSnapshot(["FNum":2, "F0Ac":0, "F1Ac":3686.598, "Tp09":55])
        precondition(dual.fan0 == 0 && dual.fan1 == 3687 && dual.temperatures == ["Tp09"])
        precondition(MonitorSnapshot(["FNum":0]).count == 0)
        precondition(MonitorSnapshot(["F0Ac":0]).count == 1)
        precondition(MonitorSnapshot(["F1Ac":3000]).count == 2)
        precondition(MonitorSnapshot(["FNum":2,"F0Ac":0]).fanStatus == "Partial")
        for sample: [String:Float] in [[:], ["PSTR":12], ["Tp09":55], ["FNum":0.5,"F0Ac":-1,"F1Ac":.infinity], ["F0Ac":.nan]] {
            let state = MonitorSnapshot(sample)
            precondition(state.count == nil && state.fan0 == nil && state.fan1 == nil)
        }
        precondition(MonitorSnapshot(["Tp09":.nan,"Tg05":0]).temperatures.isEmpty)
        print("Monitoring tests passed")
    }
}
