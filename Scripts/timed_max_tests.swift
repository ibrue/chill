import Foundation

/// Offline checks for Timed Max and alert timing. No fans or notifications.
@main
struct TimedMaxTests {
    static let start = Date()

    static func main() {
        testReturn()
        testBoost()
        testRules()
        testExpiry()
        testAlerts()
        testFailures()
    }

    static func testReturn() {
        let engine = ProfileEngine()
        engine.switchProfile(.performance)
        engine.startTimedMax(minutes: 10, at: start)
        precondition(engine.activeProfile == .maximum && engine.selectedProfile == .performance)
        precondition(engine.profileAfterTimedMax == .performance)
        engine.endTimedMaxIfDue(at: start.addingTimeInterval(599))
        precondition(engine.activeProfile == .maximum)
        engine.startTimedMax(minutes: 30, at: start)
        precondition(engine.timedMax?.ends == start.addingTimeInterval(1800))
        engine.endTimedMaxIfDue(at: start.addingTimeInterval(1800))
        precondition(engine.activeProfile == .performance && engine.timedMax == nil)

        // Any selection cancels the timer, including keeping Max.
        engine.startTimedMax(minutes: 10, at: start)
        engine.switchProfile(.maximum)
        precondition(engine.timedMax == nil && engine.activeProfile == .maximum)
        engine.endTimedMaxIfDue(at: start.addingTimeInterval(9999))
        precondition(engine.activeProfile == .maximum)
        // Timing a Max that was already selected ends on Stock.
        engine.startTimedMax(minutes: 10, at: start)
        engine.endTimedMax()
        precondition(engine.activeProfile == .auto)
        engine.startTimedMax(minutes: 0, at: start)
        precondition(engine.timedMax == nil)
        print("Timed Max return and cancellation passed")
    }

    static func testBoost() {
        let engine = ProfileEngine()
        engine.switchProfile(.adaptive)
        engine.setBoostEnabled(true)
        engine.startTimedMax(minutes: 10, at: start)
        precondition(engine.boost == .off)
        engine.startTimedMax(minutes: 30, at: start)
        engine.endTimedMax()
        precondition(engine.activeProfile == .adaptive && engine.boost == .armed)
        engine.startTimedMax(minutes: 10, at: start)
        engine.suspendBoostForSleep()
        engine.endTimedMax()
        precondition(engine.activeProfile == .adaptive && engine.boost == .off)
        engine.startTimedMax(minutes: 10, at: start)
        engine.endTimedMax()
        precondition(engine.boost == .off, "A boost that was off must stay off")
        print("Timed Max boost restoration passed")
    }

    static func testRules() {
        let engine = ProfileEngine()
        engine.hasEnabledRules = true
        engine.applyRuleOverride(.performance, appName: "Editor")
        engine.startTimedMax(minutes: 10, at: start)
        precondition(engine.activeProfile == .maximum && engine.ruleOverrideProfile == nil)
        precondition(!engine.rulesPaused && engine.profileAfterTimedMax == .performance)
        engine.applyRuleOverride(nil)
        precondition(engine.activeProfile == .maximum)
        engine.applyRuleOverride(.chill4, appName: "Other")
        engine.endTimedMax()
        precondition(engine.activeProfile == .chill4 && engine.ruleDescription == "App rule · Other")
        print("Timed Max and app rules passed")
    }

    static func testExpiry() {
        let engine = ProfileEngine()
        var changes = 0
        let token = NotificationCenter.default.addObserver(
            forName: .chillActiveProfileDidChange, object: engine, queue: nil) { _ in changes += 1 }
        defer { NotificationCenter.default.removeObserver(token) }
        engine.startTimedMax(minutes: 1, at: start)
        precondition(changes == 1)
        engine.endTimedMax()
        precondition(changes == 2)
        engine.endTimedMax()
        precondition(changes == 2 && engine.activeProfile == .auto)
        print("Timed Max notifications passed")
    }

    static func testAlerts() {
        var policy = AlertPolicy()
        func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }
        var sent: [Double] = []
        for second in stride(from: 0.0, through: 700, by: 2) where policy.recordCPU(95, at: at(second)) {
            sent.append(second)
        }
        precondition(sent == [30, 630], "\(sent)")

        policy = AlertPolicy()
        for second in stride(from: 0.0, through: 28, by: 2) { precondition(!policy.recordCPU(99, at: at(second))) }
        precondition(!policy.recordCPU(94.9, at: at(30)))
        for second in stride(from: 32.0, through: 60, by: 2) { precondition(!policy.recordCPU(99, at: at(second))) }
        precondition(policy.recordCPU(99, at: at(62)))

        // A missing reading or a gap restarts the count.
        policy = AlertPolicy()
        precondition(!policy.recordCPU(99, at: at(0)))
        precondition(!policy.recordCPU(99, at: at(40)))
        precondition(!policy.recordCPU(nil, at: at(42)))
        precondition(!policy.recordCPU(99, at: at(44)))

        policy = AlertPolicy()
        precondition(policy.claim(.fanControl, at: at(0)) && !policy.claim(.fanControl, at: at(599)))
        precondition(policy.claim(.highTemperature, at: at(1)))
        precondition(policy.claim(.fanControl, at: at(600)))
        print("Alert timing passed")
    }

    static func testFailures() {
        let engine = ProfileEngine()
        var reasons: [String] = []
        let token = NotificationCenter.default.addObserver(
            forName: .chillFanControlFailed, object: engine, queue: nil) { note in
            // The profile must already be safe when the alert is sent.
            precondition(engine.activeProfile.usesAutomaticFanControl)
            reasons.append(note.userInfo?["reason"] as? String ?? "")
        }
        defer { NotificationCenter.default.removeObserver(token) }
        engine.startTimedMax(minutes: 10, at: start)
        engine.rejectManualProfile(fan: 0)
        precondition(engine.timedMax == nil && engine.activeProfile == .auto)
        engine.rejectManualProfile(fan: 0)
        engine.switchProfile(.adaptive)
        engine.setBoostEnabled(true)
        engine.updateBoost(.failed, failure: "Helper disconnected")
        precondition(reasons == ["Fan 0 control unconfirmed · returned to Stock",
                                 "Auto Boost stopped · Helper disconnected"], "\(reasons)")
        print("Fan failure reports passed")
    }
}
