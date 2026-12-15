import XCTest
@testable import SlowCooker

@MainActor
final class DirectConnectionTests: XCTestCase {

    private func makeModel(directConnectionEnabled: Bool = true) -> CookerModel {
        let model = CookerModel()
        model.readBackDelay = .milliseconds(5)
        model.directConnectionEnabled = directConnectionEnabled
        return model
    }

    private func directEndpoint() -> CookerEndpoint {
        CookerEndpoint(host: WiFiSetupProtocol.setupHost, port: 49153, udn: "uuid:direct", name: "Direct cooker")
    }

    // MARK: - connectDirect

    func testConnectDirectFound() async {
        let endpoint = directEndpoint()
        let discovery = MockDiscovery()
        discovery.setProbeResult(endpoint)
        let model = makeModel()
        model.attachForTesting(MockCookerClient(), discovery: discovery)

        let ok = await model.connectDirect()

        XCTAssertTrue(ok)
        XCTAssertEqual(model.endpoint, endpoint)
        XCTAssertTrue(model.isDirectConnection)
        XCTAssertEqual(model.phase, .connected)
    }

    func testConnectDirectNotFoundKeepsKnownCookerAndOff() async {
        let discovery = MockDiscovery()
        discovery.setProbeResult(nil)
        let mock = MockCookerClient(mode: .high, minutesLeft: 90)
        let model = makeModel()
        model.attachForTesting(mock, discovery: discovery)
        await model.refresh()

        let ok = await model.connectDirect()

        XCTAssertFalse(ok)
        XCTAssertNotNil(model.errorText)
        XCTAssertEqual(model.phase, .connected)
        XCTAssertEqual(model.state?.mode, .high)
        XCTAssertTrue(model.hasKnownCooker)
        await model.applyMode(.off, timerMinutes: nil)
        XCTAssertEqual(model.state?.mode, .off)
    }

    func testConnectDirectNotFoundWithoutACooker() async {
        let discovery = MockDiscovery()
        discovery.setProbeResult(nil)
        let model = makeModel()
        model.attachForTesting(MockCookerClient(), discovery: discovery)
        model.forgetCooker()

        let ok = await model.connectDirect()

        XCTAssertFalse(ok)
        XCTAssertEqual(model.phase, .notFound)
        XCTAssertNotNil(model.errorText)
    }

    func testConnectDirectSupersededByDemo() async {
        let endpoint = directEndpoint()
        let discovery = MockDiscovery()
        discovery.setProbeResult(endpoint)
        let gate = Gate()
        discovery.setProbeGate(gate)
        let model = makeModel()
        model.attachForTesting(MockCookerClient(), discovery: discovery)

        let direct = Task { await model.connectDirect() }
        try? await Task.sleep(for: .milliseconds(50))
        model.enterDemo()
        await gate.open()
        let result = await direct.value

        XCTAssertFalse(result, "A superseded direct probe must not apply its result")
        XCTAssertTrue(model.isDemo)
        XCTAssertNil(model.endpoint)
    }

    // MARK: - Disabled direct connection

    func testDisabledLaunchDiscoveryNeverProbesSetupHost() async {
        let discovery = MockDiscovery()
        discovery.setProbeResult(directEndpoint())
        let model = makeModel(directConnectionEnabled: false)
        model.attachForTesting(MockCookerClient(), discovery: discovery)

        // `exitDemo` re-enters discovery with the saved-cooker (launch) path.
        model.enterDemo()
        model.exitDemo()
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(discovery.setupHostProbeCallCount, 0)
        XCTAssertNil(model.endpoint)
        XCTAssertEqual(model.phase, .notFound)
    }

    func testEnabledLaunchDiscoveryProbesSetupHost() async {
        let discovery = MockDiscovery()
        discovery.setProbeResult(nil)
        let model = makeModel(directConnectionEnabled: true)
        model.attachForTesting(MockCookerClient(), discovery: discovery)

        model.enterDemo()
        model.exitDemo()
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(discovery.setupHostProbeCallCount, 1)
    }

    func testConnectDirectReturnsFalseWhenDisabled() async {
        let discovery = MockDiscovery()
        discovery.setProbeResult(directEndpoint())
        let model = makeModel(directConnectionEnabled: false)
        model.attachForTesting(MockCookerClient(), discovery: discovery)
        model.forgetCooker()

        let ok = await model.connectDirect()

        XCTAssertFalse(ok)
        XCTAssertNil(model.endpoint)
        XCTAssertEqual(model.phase, .notFound)
        XCTAssertNil(model.errorText)
        XCTAssertEqual(discovery.setupHostProbeCallCount, 0)
    }

    // MARK: - The saved home cooker is never overwritten

    func testDirectEndpointIsNotPersisted() {
        let discovery = CookerDiscovery()
        UserDefaults.standard.removeObject(forKey: "SavedCookerEndpoint")
        defer { UserDefaults.standard.removeObject(forKey: "SavedCookerEndpoint") }

        discovery.save(directEndpoint())

        XCTAssertNil(discovery.savedEndpoint())
    }

    func testSavingDirectEndpointDoesNotOverwriteSavedHome() {
        let discovery = CookerDiscovery()
        UserDefaults.standard.removeObject(forKey: "SavedCookerEndpoint")
        defer { UserDefaults.standard.removeObject(forKey: "SavedCookerEndpoint") }

        let home = CookerEndpoint(host: "192.168.1.50", port: 49153, udn: "uuid:home", name: "Home cooker")
        discovery.save(home)
        discovery.save(directEndpoint())

        XCTAssertEqual(discovery.savedEndpoint(), home)
    }

    // MARK: - Forget sends nothing to the cooker

    func testForgetSendsNothingToCooker() async {
        let mock = MockCookerClient(mode: .warm, minutesLeft: 30)
        let model = makeModel()
        model.attachForTesting(mock, discovery: MockDiscovery())
        await model.refresh()
        XCTAssertEqual(model.state?.mode, .warm)

        model.forgetCooker()

        let modes = await mock.setModes
        XCTAssertTrue(modes.isEmpty, "Forgetting must never send a set command to the cooker")
        XCTAssertNil(model.endpoint)
        XCTAssertEqual(model.phase, .notFound)
    }
}
