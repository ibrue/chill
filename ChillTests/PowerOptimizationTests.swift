import XCTest

final class PowerOptimizationTests: XCTestCase {
    func testRepeatedManualCommandReappliesFanReclaimedByMacOS() async {
        let hardware = MockSMCBridge()
        let daemon = ChillHelperDaemon(smc: SMCBridgeHelper(smc: hardware))

        let first = await setFan(daemon, manual: true, fanIndex: 0, target: 3_000)
        XCTAssertTrue(first)
        hardware.reclaim(SMCKey.fanMode0)

        let second = await setFan(daemon, manual: true, fanIndex: 0, target: 3_000)
        XCTAssertTrue(second)
        XCTAssertEqual(hardware.writeCount(for: SMCKey.fanMode0), 2)
        XCTAssertEqual(hardware.uint8Values[SMCKey.fanMode0], 1)
        _ = await setAuto(daemon)
    }

    func testMaintainLoopReappliesFanReclaimedByMacOS() async throws {
        let hardware = MockSMCBridge()
        let daemon = ChillHelperDaemon(smc: SMCBridgeHelper(smc: hardware))

        let ok = await setFan(daemon, manual: true, fanIndex: 0, target: 3_000)
        XCTAssertTrue(ok)
        hardware.reclaim(SMCKey.fanMode0)

        // The loop verifies mode readback roughly once per second.
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertEqual(hardware.uint8Values[SMCKey.fanMode0], 1)
        _ = await setAuto(daemon)
    }

    func testRepeatedManualCommandSkipsModeAndTargetWrites() async {
        let hardware = MockSMCBridge()
        let daemon = ChillHelperDaemon(smc: SMCBridgeHelper(smc: hardware))

        let initialCommandSucceeded = await setFan(daemon, manual: true, fanIndex: 0, target: 3_000)
        XCTAssertTrue(initialCommandSucceeded)
        XCTAssertEqual(hardware.writeCount(for: SMCKey.fanMode0), 1)
        XCTAssertEqual(hardware.writeCount(for: SMCKey.fanTarget0), 1)

        let duplicateCommandSucceeded = await setFan(daemon, manual: true, fanIndex: 0, target: 3_000.5)
        XCTAssertTrue(duplicateCommandSucceeded)
        XCTAssertEqual(hardware.writeCount(for: SMCKey.fanMode0), 1)
        XCTAssertEqual(hardware.writeCount(for: SMCKey.fanTarget0), 1)

        let updatedCommandSucceeded = await setFan(daemon, manual: true, fanIndex: 0, target: 3_100)
        XCTAssertTrue(updatedCommandSucceeded)
        XCTAssertEqual(hardware.writeCount(for: SMCKey.fanMode0), 1)
        XCTAssertEqual(hardware.writeCount(for: SMCKey.fanTarget0), 2)

        _ = await setAuto(daemon)
    }

    func testMaintainLoopRefreshesOnlyUnlockKey() async throws {
        let hardware = MockSMCBridge()
        let daemon = ChillHelperDaemon(smc: SMCBridgeHelper(smc: hardware))

        let initialCommandSucceeded = await setFan(daemon, manual: true, fanIndex: 0, target: 3_000)
        XCTAssertTrue(initialCommandSucceeded)
        try await Task.sleep(nanoseconds: 650_000_000)

        XCTAssertGreaterThanOrEqual(hardware.writeCount(for: SMCKey.ftst), 4)
        XCTAssertEqual(hardware.writeCount(for: SMCKey.fanMode0), 1)
        XCTAssertEqual(hardware.writeCount(for: SMCKey.fanTarget0), 1)
        _ = await setAuto(daemon)
    }

    func testDuplicateDisconnectDoesNotReleaseAnotherClientControl() async {
        let hardware = MockSMCBridge()
        let daemon = ChillHelperDaemon(smc: SMCBridgeHelper(smc: hardware))
        let firstClient = UUID()
        let secondClient = UUID()
        daemon.clientConnected(firstClient)
        daemon.clientConnected(secondClient)

        let initialCommandSucceeded = await setFan(daemon, manual: true, fanIndex: 0, target: 3_000)
        XCTAssertTrue(initialCommandSucceeded)
        daemon.clientDisconnected(firstClient)
        daemon.clientDisconnected(firstClient)
        let updatedCommandSucceeded = await setFan(daemon, manual: true, fanIndex: 0, target: 3_100)
        XCTAssertTrue(updatedCommandSucceeded)

        XCTAssertEqual(hardware.writeCount(for: SMCKey.fanMode0), 1)
        XCTAssertEqual(hardware.writeCount(for: SMCKey.fanTarget0), 2)
        daemon.clientDisconnected(secondClient)
        _ = await setAuto(daemon)
    }

    func testUnlockMaintenanceReportsFailureAndRecovery() {
        let hardware = MockSMCBridge()
        hardware.results[SMCKey.ftst] = [false, true]
        let helper = SMCBridgeHelper(smc: hardware)

        if case .failed = helper.maintainUnlock() {
            // Expected.
        } else {
            XCTFail("First failed write must report an unlock failure")
        }

        if case .recovered = helper.maintainUnlock() {
            // Expected.
        } else {
            XCTFail("The first success after failure must report recovery")
        }
    }

    func testMaximumProfileIsAbovePerformanceAndAlwaysReturnsHardwareMaximum() {
        XCTAssertEqual(FanProfile.allBuiltIn.last?.id, FanProfile.maximum.id)
        XCTAssertEqual(FanProfile.allBuiltIn.last?.name, "Max")

        let engine = ProfileEngine()
        XCTAssertEqual(engine.computeTargetRPM(for: 25, maxRPM: 7_200, profile: .maximum), 7_200)
        XCTAssertEqual(engine.computeTargetRPM(for: 65, maxRPM: 7_200, profile: .maximum), 7_200)
        XCTAssertEqual(engine.computeTargetRPM(for: 105, maxRPM: 7_200, profile: .maximum), 7_200)
    }

    func testHelperReportsPerFanHardwareMaximums() async {
        let hardware = MockSMCBridge()
        hardware.readValues[SMCKey.fanMax0] = 7_200
        hardware.readValues[SMCKey.fanMax1] = 6_800
        let daemon = ChillHelperDaemon(smc: SMCBridgeHelper(smc: hardware))

        let readings: [String: Float] = await withCheckedContinuation { continuation in
            daemon.readSensors { continuation.resume(returning: $0) }
        }

        XCTAssertEqual(readings[SMCKey.fanMax0], 7_200)
        XCTAssertEqual(readings[SMCKey.fanMax1], 6_800)
    }

    @MainActor
    func testProfileApplierAccumulatesSmallTargetChanges() {
        let sensors = SensorManager()
        sensors.cpuTemp = 50
        sensors.fanCount = 1
        sensors.lastUpdate = Date()

        let engine = ProfileEngine()
        let controller = MockFanController()
        let applier = ProfileApplier(
            sensorManager: sensors,
            profileEngine: engine,
            fanController: controller
        )

        applier.start()
        engine.switchProfile(.chill4)
        XCTAssertEqual(controller.targets.count, 1)

        sensors.cpuTemp += 0.1
        NotificationCenter.default.post(name: .chillSensorReadingsDidUpdate, object: sensors)
        XCTAssertEqual(controller.targets.count, 1)

        sensors.cpuTemp += 5
        NotificationCenter.default.post(name: .chillSensorReadingsDidUpdate, object: sensors)
        XCTAssertEqual(controller.targets.count, 2)

        engine.switchProfile(.auto)
        XCTAssertEqual(controller.autoModeCount, 2)
        applier.stop()
    }

    @MainActor
    func testMaximumProfileUsesEachFansHardwareLimit() {
        let sensors = SensorManager()
        sensors.cpuTemp = 50
        sensors.fanCount = 2
        sensors.fan0MaxRPM = 7_200
        sensors.fan1MaxRPM = 6_800
        sensors.lastUpdate = Date()

        let engine = ProfileEngine()
        let controller = MockFanController()
        let applier = ProfileApplier(
            sensorManager: sensors,
            profileEngine: engine,
            fanController: controller
        )

        applier.start()
        engine.switchProfile(.maximum)

        XCTAssertEqual(controller.targetsByFan[0]?.last, 7_200)
        XCTAssertEqual(controller.targetsByFan[1]?.last, 6_800)

        engine.switchProfile(.auto)
        applier.stop()
    }

    private func setFan(
        _ daemon: ChillHelperDaemon,
        manual: Bool,
        fanIndex: Int,
        target: Float
    ) async -> Bool {
        await withCheckedContinuation { continuation in
            daemon.setFanMode(manual: manual, fanIndex: fanIndex, targetRPM: target) {
                continuation.resume(returning: $0)
            }
        }
    }

    private func setAuto(_ daemon: ChillHelperDaemon) async -> Bool {
        await withCheckedContinuation { continuation in
            daemon.setAutoMode { continuation.resume(returning: $0) }
        }
    }
}

private final class MockSMCBridge: SMCBridgeAccess {
    private let lock = NSLock()
    private var writes: [String: Int] = [:]
    var results: [String: [Bool]] = [:]
    var readValues: [String: Float] = [:]
    private var registers: [String: UInt8] = ["FNum": 2, "Ftst": 0, "F0Md": 0, "F1Md": 0]
    var uint8Values: [String: UInt8] { lock.withLock { registers } }

    func readFloat(key: String) -> Float? { lock.withLock { readValues[key] } }
    func readUInt8(key: String) -> UInt8? { lock.withLock { registers[key] } }

    func writeFloat(key: String, value: Float) -> Bool {
        let ok = recordWrite(key)
        if ok { lock.withLock { readValues[key] = value } }
        return ok
    }

    func writeUInt8(key: String, value: UInt8) -> Bool {
        let ok = recordWrite(key)
        if ok { lock.withLock { registers[key] = value } }
        return ok
    }

    /// Simulates thermalmonitord silently dropping a fan back to auto.
    func reclaim(_ key: String) {
        lock.withLock { registers[key] = 0 }
    }

    func writeCount(for key: String) -> Int {
        lock.withLock { writes[key, default: 0] }
    }

    private func recordWrite(_ key: String) -> Bool {
        lock.withLock {
            writes[key, default: 0] += 1
            guard var queued = results[key], !queued.isEmpty else { return true }
            let result = queued.removeFirst()
            results[key] = queued
            return result
        }
    }
}

private final class MockFanController: FanControlling {
    var hasAutoAcknowledgement = true
    var isHelperConnected = true
    var activeProfileName = "Auto"
    var targets: [Float] = []
    var targetsByFan: [Int: [Float]] = [:]
    var autoModeCount = 0

    func setFanMode(
        manual: Bool,
        fanIndex: Int,
        targetRPM: Float,
        completion: @escaping (Bool) -> Void
    ) {
        targets.append(targetRPM)
        targetsByFan[fanIndex, default: []].append(targetRPM)
        completion(true)
    }

    func setAutoMode(completion: @escaping (Bool) -> Void) {
        autoModeCount += 1
        completion(true)
    }
}
