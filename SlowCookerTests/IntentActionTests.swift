import XCTest
@testable import SlowCooker

@MainActor
final class IntentActionTests: XCTestCase {
    private func makeModel() -> CookerModel {
        let model = CookerModel()
        model.readBackDelay = .milliseconds(5)
        return model
    }

    // MARK: - Check

    func testCheckConnectedReportsModeAndTimeLeft() async {
        let mock = MockCookerClient(mode: .low, minutesLeft: 150)
        let model = makeModel()
        model.attachForTesting(mock)

        let result = await CookerIntentActions.check(model: model)

        XCTAssertEqual(result, "The slow cooker is on Low, 2 h 30 min left.")
    }

    func testCheckOffReportsOff() async {
        let mock = MockCookerClient(mode: .off, minutesLeft: nil)
        let model = makeModel()
        model.attachForTesting(mock)

        let result = await CookerIntentActions.check(model: model)

        XCTAssertEqual(result, "The slow cooker is off.")
    }

    // MARK: - Turn off

    func testTurnOffConfirmedReportsSuccess() async {
        let mock = MockCookerClient(mode: .warm, minutesLeft: 90)
        let model = makeModel()
        model.attachForTesting(mock)
        await model.refresh()

        let result = await CookerIntentActions.turnOff(model: model)

        XCTAssertEqual(result, "The slow cooker is off.")
        XCTAssertEqual(model.state?.mode, .off)
    }

    func testTurnOffUnconfirmedReportsFailure() async {
        let mock = MockCookerClient(mode: .warm, minutesLeft: 90)
        // The cooker ignores the Off set, so the reads keep reporting warm.
        await mock.enqueueSet(.init(appliesMode: false, appliesTimer: false))
        let model = makeModel()
        model.attachForTesting(mock)
        await model.refresh()

        let result = await CookerIntentActions.turnOff(model: model)

        XCTAssertEqual(result, "I couldn't confirm it's off. Check the cooker itself.")
        XCTAssertEqual(model.state?.mode, .warm, "The real reading is shown, not the request")
    }

    func testTurnOffSupersedesInFlightHeat() async {
        let mock = MockCookerClient()
        await mock.enqueueSet(.init(delay: .seconds(1)))
        let model = makeModel()
        model.attachForTesting(mock)

        let heat = Task { await model.applyMode(.warm, timerMinutes: 60) }
        try? await Task.sleep(for: .milliseconds(50))

        let result = await CookerIntentActions.turnOff(model: model)
        await heat.value

        XCTAssertEqual(result, "The slow cooker is off.")
        let modes = await mock.setModes
        XCTAssertEqual(modes.filter { $0 == .warm }.count, 1, "A heat command must never be sent twice")
        XCTAssertEqual(modes.last, .off)
        XCTAssertEqual(model.state?.mode, .off)
    }

    // MARK: - No saved cooker

    func testNoSavedCookerSaysOpenSimmerpot() async {
        let model = makeModel()
        model.attachForTesting(MockCookerClient(), discovery: MockDiscovery())
        model.forgetCooker()

        let result = await CookerIntentActions.check(model: model)

        XCTAssertEqual(result, "Open Simmerpot to connect your slow cooker first.")
    }

    // MARK: - Demo mode acts on the real cooker

    func testDemoModeReportsRealCookerNotDemo() async {
        let home = CookerEndpoint(host: "192.168.1.50", port: 49153, udn: "uuid:home", name: "Home cooker")
        let discovery = MockDiscovery()
        discovery.setSaved(home)
        discovery.setVerifyResult(home)

        let real = MockCookerClient(mode: .off, minutesLeft: nil)
        let model = makeModel()
        model.attachForTesting(MockCookerClient(), discovery: discovery)
        model.makeClient = { _ in real }

        // Demo mode is on and the demo cooker is "heating".
        model.enterDemo()
        await model.applyMode(.warm, timerMinutes: 60)
        XCTAssertTrue(model.isDemo)
        XCTAssertEqual(model.state?.mode, .warm)

        let result = await CookerIntentActions.check(model: model)

        XCTAssertEqual(result, "The slow cooker is off.", "The real cooker is off; the demo state must be ignored")
    }

    // MARK: - Never presenting an old reading as current

    func testCheckDoesNotRepeatAnOldReadingWhenTheReadFails() async {
        let mock = MockCookerClient(mode: .off)
        let model = makeModel()
        model.attachForTesting(mock)
        await model.refresh()
        await mock.enqueueState(.error(CookerProtocolError.malformedResponse))

        let result = await CookerIntentActions.check(model: model)

        XCTAssertEqual(result, "I couldn't read the slow cooker. Check the cooker itself.")
    }

    func testTurnOffIsNotConfirmedByAnOldOffReading() async {
        let mock = MockCookerClient(mode: .off)
        let model = makeModel()
        model.attachForTesting(mock)
        await model.refresh()
        for _ in 0..<3 { await mock.enqueueState(.error(CookerProtocolError.malformedResponse)) }

        let result = await CookerIntentActions.turnOff(model: model)

        XCTAssertEqual(result, "I couldn't confirm it's off. Check the cooker itself.")
    }

    func testUnreachableSavedCookerIsNotCalledMissing() async {
        let discovery = MockDiscovery()
        let model = makeModel()
        model.attachForTesting(MockCookerClient(), discovery: discovery)
        model.forgetCooker()
        discovery.setSaved(CookerEndpoint(host: "192.168.1.50", port: 49153, udn: "uuid:home", name: "Home cooker"))

        let result = await CookerIntentActions.turnOff(model: model)

        XCTAssertEqual(result, "I couldn't reach the slow cooker. It may still be on. Check the cooker itself.")
    }
}
