import XCTest
@testable import SlowCooker

@MainActor
private final class SpyStatusObserver: CookerStatusObserving {
    private(set) var reads: [CookerStatus] = []
    private(set) var forgotten = 0

    func cookerDidRead(_ status: CookerStatus) {
        reads.append(status)
    }

    func cookerForgotten() {
        forgotten += 1
    }
}

@MainActor
final class StatusObserverTests: XCTestCase {
    private func makeModel() -> CookerModel {
        let model = CookerModel()
        model.readBackDelay = .milliseconds(5)
        return model
    }

    func testPollReadsRealCookerAreReported() async {
        let mock = MockCookerClient(mode: .warm, minutesLeft: 30)
        let spy = SpyStatusObserver()
        let model = makeModel()
        model.statusObserver = spy
        model.attachForTesting(mock)

        await model.refresh()

        XCTAssertEqual(spy.reads.count, 1)
        XCTAssertEqual(spy.reads.first?.mode, CookMode.warm.rawValue)
        XCTAssertEqual(spy.reads.first?.modeName, "Warm")
        XCTAssertEqual(spy.reads.first?.timerEnd, model.lastReadDate?.addingTimeInterval(30 * 60))
    }

    func testDemoReadsAreNotReported() async {
        let spy = SpyStatusObserver()
        let model = makeModel()
        model.statusObserver = spy
        model.enterDemo()

        await model.refresh()

        XCTAssertTrue(spy.reads.isEmpty)
    }

    func testFailedReadsAreNotReported() async {
        let mock = MockCookerClient()
        await mock.enqueueState(.error(CookerProtocolError.malformedResponse))
        let spy = SpyStatusObserver()
        let model = makeModel()
        model.statusObserver = spy
        model.attachForTesting(mock)

        await model.refresh()

        XCTAssertTrue(spy.reads.isEmpty)
    }

    func testConfirmedCommandIsReported() async {
        let mock = MockCookerClient()
        let spy = SpyStatusObserver()
        let model = makeModel()
        model.statusObserver = spy
        model.attachForTesting(mock)

        await model.applyMode(.low, timerMinutes: 90)

        XCTAssertEqual(model.state?.mode, .low)
        XCTAssertEqual(spy.reads.count, 1, "The confirming read is reported exactly once")
        XCTAssertEqual(spy.reads.last?.mode, CookMode.low.rawValue)
    }

    func testUnconfirmedCommandReportsOnlyTheRealReading() async {
        let mock = MockCookerClient()
        await mock.enqueueSet(.init(appliesMode: false, appliesTimer: false))
        let spy = SpyStatusObserver()
        let model = makeModel()
        model.statusObserver = spy
        model.attachForTesting(mock)

        await model.applyMode(.warm, timerMinutes: 30)

        XCTAssertEqual(model.state?.mode, .off, "The cooker's real state is shown")
        XCTAssertEqual(spy.reads.map(\.mode), [CookMode.off.rawValue], "Only the real reading, never the requested mode")
    }

    func testForgetReportsForgotten() {
        let spy = SpyStatusObserver()
        let model = makeModel()
        model.statusObserver = spy
        model.attachForTesting(MockCookerClient())

        model.forgetCooker()

        XCTAssertEqual(spy.forgotten, 1)
    }
}
