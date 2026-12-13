import XCTest
@testable import SlowCooker

@MainActor
final class CookerModelTests: XCTestCase {

    private func makeModel() -> CookerModel {
        let model = CookerModel()
        model.readBackDelay = .milliseconds(5)
        return model
    }

    // MARK: - Off supersedes an in-flight heat command

    func testLateHeatCompletionAfterOffSendsOffLast() async {
        let mock = MockCookerClient()
        await mock.enqueueSet(.init(delay: .seconds(1)))
        let model = makeModel()
        model.attachForTesting(mock)

        let heatTask = Task { await model.applyMode(.warm, timerMinutes: 60) }
        try? await Task.sleep(for: .milliseconds(50))
        await model.applyMode(.off, timerMinutes: nil)
        await heatTask.value

        let modes = await mock.setModes
        XCTAssertEqual(modes.first, .warm, "The heat command should be the first thing the mock received")
        XCTAssertEqual(modes.filter { $0 == .warm }.count, 1, "A heat command must never be sent twice")
        XCTAssertEqual(modes.last, .off, "The final command received by the mock must be Off")
        XCTAssertTrue(modes.dropFirst().allSatisfy { $0 == .off })
        XCTAssertEqual(model.state?.mode, .off)
        XCTAssertNil(model.pendingCommand)
    }

    func testOffSupersedesPendingCommand() async {
        let mock = MockCookerClient()
        await mock.enqueueSet(.init(delay: .seconds(1)))
        let model = makeModel()
        model.attachForTesting(mock)

        let heatTask = Task { await model.applyMode(.warm, timerMinutes: 60) }
        try? await Task.sleep(for: .milliseconds(50))
        await model.applyMode(.off, timerMinutes: nil)
        await heatTask.value

        XCTAssertEqual(model.state?.mode, .off, "Off must win and late warm results must be ignored")
        let modes = await mock.setModes
        XCTAssertEqual(modes.filter { $0 == .warm }.count, 1)
        XCTAssertEqual(modes.last, .off)
        XCTAssertNil(model.pendingCommand)
    }

    /// The cooker applies the heat command after it has already handled Off.
    private func checkLateHeat(offPresses: Int) async {
        let mock = MockCookerClient()
        let gate = Gate()
        await mock.enqueueSet(.init(gate: gate))
        let model = makeModel()
        model.attachForTesting(mock)

        let heat = Task { await model.applyMode(.high, timerMinutes: nil) }
        while await mock.setModes.count < 1 { await Task.yield() }

        var offs: [Task<Void, Never>] = []
        for press in 1...offPresses {
            offs.append(Task { await model.applyMode(.off, timerMinutes: nil) })
            while await mock.setModes.count < 1 + press { await Task.yield() }
        }
        let sentBeforeLateHeat = await mock.setModes.count

        await gate.open()
        await heat.value
        for off in offs { await off.value }

        let modes = await mock.setModes
        let cookerMode = await mock.mode
        XCTAssertGreaterThan(modes.count, sentBeforeLateHeat, "Off must be sent again after the late heat command")
        XCTAssertEqual(modes.filter { $0 == .high }.count, 1)
        XCTAssertEqual(cookerMode, .off, "The cooker itself must end up off")
        XCTAssertEqual(model.state?.mode, .off)
        XCTAssertNil(model.pendingCommand)
    }

    func testHeatAppliedLateIsTurnedOffAgain() async {
        await checkLateHeat(offPresses: 1)
    }

    func testHeatAppliedLateIsTurnedOffAgainAfterRepeatedOff() async {
        await checkLateHeat(offPresses: 3)
    }

    // MARK: - Ambiguous set outcomes

    func testLostReplyButAppliedIsConfirmed() async {
        let mock = MockCookerClient()
        await mock.enqueueSet(.init(error: CookerProtocolError.malformedResponse))
        let model = makeModel()
        model.attachForTesting(mock)

        await model.applyMode(.low, timerMinutes: 90)

        XCTAssertEqual(model.state?.mode, .low, "A set that was applied despite a lost reply must be confirmed by the reads")
        XCTAssertEqual(model.state?.minutesLeft, 90)
        XCTAssertNil(model.commandErrorText)
        XCTAssertNil(model.pendingCommand)
        let modes = await mock.setModes
        XCTAssertEqual(modes, [.low])
    }

    func testIgnoredSetIsNotConfirmed() async {
        let mock = MockCookerClient()
        await mock.enqueueSet(.init(appliesMode: false, appliesTimer: false))
        let model = makeModel()
        model.attachForTesting(mock)

        await model.applyMode(.warm, timerMinutes: 30)

        XCTAssertEqual(model.state?.mode, .off, "The cooker's real state (off) must be shown")
        XCTAssertEqual(model.commandErrorText, "The cooker didn't confirm the change. Please check the cooker itself.")
        XCTAssertNil(model.pendingCommand)
        let modes = await mock.setModes
        XCTAssertEqual(modes, [.warm])
    }

    func testTimerIgnoredReportsTimerError() async {
        let mock = MockCookerClient()
        await mock.enqueueSet(.init(appliesMode: true, appliesTimer: false))
        let model = makeModel()
        model.attachForTesting(mock)

        await model.applyMode(.warm, timerMinutes: 60)

        XCTAssertEqual(model.state?.mode, .warm, "The mode applied, so it is a real reading")
        XCTAssertNil(model.state?.minutesLeft)
        XCTAssertEqual(model.commandErrorText, "The cooker is on Warm, but the timer wasn't confirmed. Please check it.")
        XCTAssertNil(model.pendingCommand)
    }

    func testTimerWithinToleranceConfirms() async {
        let mock = MockCookerClient()
        await mock.enqueueState(.value(CookerState(mode: .warm, minutesLeft: 58, cookedTime: 0)))
        let model = makeModel()
        model.attachForTesting(mock)

        await model.applyMode(.warm, timerMinutes: 60)

        XCTAssertEqual(model.state?.mode, .warm)
        XCTAssertEqual(model.state?.minutesLeft, 58)
        XCTAssertNil(model.commandErrorText)
    }

    func testTimerTooFarNotConfirmed() async {
        let mock = MockCookerClient()
        let tooFar = CookerState(mode: .warm, minutesLeft: 57, cookedTime: 0)
        for _ in 0..<3 {
            await mock.enqueueState(.value(tooFar))
        }
        let model = makeModel()
        model.attachForTesting(mock)

        await model.applyMode(.warm, timerMinutes: 60)

        XCTAssertEqual(model.state?.mode, .warm)
        XCTAssertEqual(model.state?.minutesLeft, 57)
        XCTAssertEqual(model.commandErrorText, "The cooker is on Warm, but the timer wasn't confirmed. Please check it.")
    }

    func testHeatNeverSentTwiceWhenSetAndReadsFail() async {
        let mock = MockCookerClient()
        await mock.enqueueSet(.init(error: CookerProtocolError.malformedResponse))
        for _ in 0..<3 {
            await mock.enqueueState(.error(CookerProtocolError.malformedResponse))
        }
        let model = makeModel()
        model.attachForTesting(mock)

        await model.applyMode(.high, timerMinutes: 60)

        let modes = await mock.setModes
        XCTAssertEqual(modes, [.high], "A heat set must be sent exactly once, never resent")
        XCTAssertNil(model.state)
        XCTAssertEqual(model.phase, .unreachable)
        XCTAssertEqual(model.commandErrorText, "The cooker didn't confirm the change. Please check the cooker itself.")
        XCTAssertNil(model.pendingCommand)
    }

    func testOffReportedIdleIsShownAsIdleNotConfirmed() async {
        let mock = MockCookerClient(mode: .warm, minutesLeft: 90)
        let model = makeModel()
        model.attachForTesting(mock)
        await model.refresh()
        for _ in 0..<3 {
            await mock.enqueueState(.value(CookerState(mode: .idle, minutesLeft: nil, cookedTime: 0)))
        }

        await model.applyMode(.off, timerMinutes: nil)

        XCTAssertEqual(model.state?.mode, .idle, "Idle is a real reading and must be displayed")
        XCTAssertEqual(model.commandErrorText, "The cooker didn't confirm the change. Please check the cooker itself.")
        XCTAssertNil(model.pendingCommand)
    }

    // MARK: - Stale reads

    func testStalePollDiscardedAfterDemoMode() async {
        let mock = MockCookerClient(mode: .warm, minutesLeft: 30)
        let model = makeModel()
        model.attachForTesting(mock)
        await model.refresh()
        XCTAssertEqual(model.state?.mode, .warm)

        let gate = Gate()
        await mock.enqueueState(.gated(gate, CookerState(mode: .high, minutesLeft: 60, cookedTime: 0)))

        let poll = Task { await model.refresh() }
        try? await Task.sleep(for: .milliseconds(50))

        model.enterDemo()
        await model.refresh()

        await gate.open()
        await poll.value

        XCTAssertEqual(model.state?.mode, .off, "A stale poll must never overwrite a newer state")
        XCTAssertTrue(model.isDemo)
    }

    // MARK: - Command errors survive later polls

    func testCommandErrorNotErasedBySuccessfulPoll() async {
        let mock = MockCookerClient()
        await mock.enqueueSet(.init(appliesMode: false, appliesTimer: false))
        let model = makeModel()
        model.attachForTesting(mock)

        await model.applyMode(.warm, timerMinutes: 30)
        XCTAssertEqual(model.commandErrorText, "The cooker didn't confirm the change. Please check the cooker itself.")

        await model.refresh()
        XCTAssertEqual(model.commandErrorText, "The cooker didn't confirm the change. Please check the cooker itself.",
                       "A successful poll must not erase a command error")

        model.dismissCommandError()
        XCTAssertNil(model.commandErrorText)

        await model.applyMode(.warm, timerMinutes: 30)
        XCTAssertNil(model.commandErrorText, "The next command clears the previous command error")
        XCTAssertEqual(model.state?.mode, .warm)
    }

    // MARK: - Discovery races

    func testDiscoveryResultIgnoredAfterDemoMode() async {
        let endpoint = CookerEndpoint(host: "192.168.1.50", port: 49153, udn: "uuid:fake", name: "Fake")
        let discovery = MockDiscovery()
        discovery.setScanResult(endpoint)
        let gate = Gate()
        discovery.setScanGate(gate)

        let model = makeModel()
        model.attachForTesting(MockCookerClient(), discovery: discovery)
        model.rescan()

        try? await Task.sleep(for: .milliseconds(50))
        model.enterDemo()
        await gate.open()
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertTrue(model.isDemo, "Demo mode must win over a late discovery result")
        XCTAssertNil(model.endpoint)
        XCTAssertEqual(model.phase, .connected)
    }

    func testManualProbeIgnoredAfterDemoMode() async {
        let endpoint = CookerEndpoint(host: "192.168.1.50", port: 49153, udn: "uuid:fake", name: "Fake")
        let discovery = MockDiscovery()
        discovery.setProbeResult(endpoint)
        let gate = Gate()
        discovery.setProbeGate(gate)

        let model = makeModel()
        model.attachForTesting(MockCookerClient(), discovery: discovery)

        let manual = Task { await model.connectManual(address: "192.168.1.50") }
        try? await Task.sleep(for: .milliseconds(50))
        model.enterDemo()
        await gate.open()
        let result = await manual.value

        XCTAssertFalse(result, "A superseded manual probe must not apply its result")
        XCTAssertTrue(model.isDemo)
        XCTAssertNil(model.endpoint)
    }

    // MARK: - Confirmation before heat

    func testNeedsConfirmationBeforeHeat() {
        let idle = CookerState(mode: .idle, minutesLeft: nil, cookedTime: 0)
        let off = CookerState(mode: .off, minutesLeft: nil, cookedTime: 0)
        let warm = CookerState(mode: .warm, minutesLeft: nil, cookedTime: 0)
        let high = CookerState(mode: .high, minutesLeft: 30, cookedTime: 0)

        XCTAssertTrue(CookerModel.needsConfirmationBeforeHeat(state: nil, isStale: false))
        XCTAssertTrue(CookerModel.needsConfirmationBeforeHeat(state: off, isStale: false))
        XCTAssertTrue(CookerModel.needsConfirmationBeforeHeat(state: idle, isStale: false))
        XCTAssertTrue(CookerModel.needsConfirmationBeforeHeat(state: warm, isStale: true))
        XCTAssertFalse(CookerModel.needsConfirmationBeforeHeat(state: warm, isStale: false))
        XCTAssertFalse(CookerModel.needsConfirmationBeforeHeat(state: high, isStale: false))
    }

    // MARK: - Successful sets and Off timing

    func testSuccessfulSetShowsModeOnlyAfterConfirmation() async {
        let mock = MockCookerClient()
        let model = makeModel()
        model.attachForTesting(mock)

        await model.applyMode(.low, timerMinutes: 90)

        XCTAssertEqual(model.state?.mode, .low)
        XCTAssertEqual(model.state?.minutesLeft, 90)
        XCTAssertNil(model.pendingCommand)
        XCTAssertNil(model.commandErrorText)
        let times = await mock.setTimes
        XCTAssertEqual(times, [90])
    }

    func testOffUsesOffTimeRule() async {
        let mock = MockCookerClient(mode: .warm, minutesLeft: 90)
        let model = makeModel()
        model.attachForTesting(mock)
        await model.refresh()

        await model.applyMode(.off, timerMinutes: nil)

        let times = await mock.setTimes
        XCTAssertEqual(times, [0], "Off with a live timer must send time 0")
        XCTAssertEqual(model.state?.mode, .off)
    }

    func testOffWithoutLiveTimerSends1500() async {
        let mock = MockCookerClient(mode: .warm, minutesLeft: nil)
        let model = makeModel()
        model.attachForTesting(mock)
        await model.refresh()

        await model.applyMode(.off, timerMinutes: nil)

        let times = await mock.setTimes
        XCTAssertEqual(times, [1500], "Off with no live timer must send 1500")
    }

    // MARK: - Demo client

    func testDemoClientCountsDown() async throws {
        let demo = DemoCookerClient()
        try await demo.set(mode: .low, minutes: 60)
        let first = try await demo.state()
        XCTAssertEqual(first.mode, .low)
        XCTAssertEqual(first.minutesLeft, 60)

        try await demo.set(mode: .off, minutes: 1500)
        let off = try await demo.state()
        XCTAssertEqual(off.mode, .off)
        XCTAssertNil(off.minutesLeft)
    }

    func testDemoClientSentinelLeavesTimerUnchanged() async throws {
        let demo = DemoCookerClient()
        try await demo.set(mode: .low, minutes: 60)
        try await demo.set(mode: .high, minutes: 1500)
        let state = try await demo.state()
        XCTAssertEqual(state.mode, .high)
        XCTAssertEqual(state.minutesLeft, 60, "1500 must leave a running timer unchanged between heat modes")
    }

    func testDemoClientStartingFromOffWith1500HasNoTimer() async throws {
        let demo = DemoCookerClient()
        try await demo.set(mode: .warm, minutes: 1500)
        let state = try await demo.state()
        XCTAssertEqual(state.mode, .warm)
        XCTAssertNil(state.minutesLeft, "Starting from Off, 1500 must mean no timer")
    }
}
