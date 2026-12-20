// swiftc Shared/SMCKeys.swift Chill/Models/Monitor{History,Snapshot}.swift Scripts/history_tests.swift -o /tmp/history-tests && /tmp/history-tests
import Foundation

@main
struct HistoryTests {
    static func main() {
        var history = MonitorHistory()
        let start = Date(timeIntervalSince1970: 0)
        func add(_ seconds: Double, _ readings: [String: Float]) {
            history.record(readings, snapshot: MonitorSnapshot(readings), at: start.addingTimeInterval(seconds))
        }
        add(0, ["Tp09":80,"F0Ac":0])
        add(2, ["Tp09":.nan,"F0Ac":-1])
        add(4, ["Tp09":45,"F0Ac":1300])
        add(6, [:])
        precondition(history.peaks[.cpu] == 80 && history.peaks[.fan0] == 1300)
        precondition(!history.stale(at: start.addingTimeInterval(13)))
        precondition(history.stale(at: start.addingTimeInterval(14)))
        let points = MonitorHistory.points(history.samples, metric: .cpu)
        precondition(points.count == 2 && points[0].segment != points[1].segment)
        let csv = history.csv(since: start)
        precondition(csv.contains("80.0,,,,0.0,") && !csv.contains("nan"))
        precondition(history.csv(since: start.addingTimeInterval(7)).split(separator: "\n").count == 1)
        history.resetPeaks()
        precondition(history.samples.count == 4 && history.peaks.isEmpty)
        for i in 7...1000 { add(Double(i), ["Tp09":40]) }
        precondition(history.samples.count == 301 && history.peaks[.cpu] == 40)
        add(2000, [:])
        precondition(history.samples.count == 1)
        print("History tests passed")
    }
}
