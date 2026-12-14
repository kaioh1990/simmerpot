import XCTest
@testable import SlowCooker

final class CookerStatusTests: XCTestCase {
    private func makeStatus(
        mode: Int = 51,
        timerEnd: Date? = nil,
        readDate: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> CookerStatus {
        CookerStatus(mode: mode, timerEnd: timerEnd, readDate: readDate, cookerName: "Crock-Pot")
    }

    // MARK: - Timer end

    func testTimerHasEndedWhenNowIsPastTimerEnd() {
        let end = Date(timeIntervalSince1970: 1000)
        let status = makeStatus(timerEnd: end)
        XCTAssertFalse(status.timerHasEnded(at: end.addingTimeInterval(-1)))
        XCTAssertTrue(status.timerHasEnded(at: end))
        XCTAssertTrue(status.timerHasEnded(at: end.addingTimeInterval(1)))
    }

    func testTimerHasEndedIsFalseWithoutTimer() {
        XCTAssertFalse(makeStatus(timerEnd: nil).timerHasEnded(at: .now))
    }

    // MARK: - Reading age

    func testReadingIsOldAfterSixtyMinutes() {
        let read = Date(timeIntervalSince1970: 1000)
        let status = makeStatus(readDate: read)
        XCTAssertFalse(status.isReadingOld(at: read.addingTimeInterval(59 * 60)))
        XCTAssertTrue(status.isReadingOld(at: read.addingTimeInterval(60 * 60)))
        XCTAssertTrue(status.isReadingOld(at: read.addingTimeInterval(61 * 60)))
    }

    // MARK: - Mode helpers

    func testModeNameAndHeat() {
        XCTAssertEqual(makeStatus(mode: 0).modeName, "Off")
        XCTAssertEqual(makeStatus(mode: 1).modeName, "Idle")
        XCTAssertEqual(makeStatus(mode: 50).modeName, "Warm")
        XCTAssertEqual(makeStatus(mode: 51).modeName, "Low")
        XCTAssertEqual(makeStatus(mode: 52).modeName, "High")
        XCTAssertTrue(makeStatus(mode: 50).isHeat)
        XCTAssertTrue(makeStatus(mode: 51).isHeat)
        XCTAssertTrue(makeStatus(mode: 52).isHeat)
        XCTAssertFalse(makeStatus(mode: 0).isHeat)
        XCTAssertFalse(makeStatus(mode: 1).isHeat)
        XCTAssertTrue(makeStatus(mode: 0).isOffOrIdle)
        XCTAssertTrue(makeStatus(mode: 1).isOffOrIdle)
        XCTAssertFalse(makeStatus(mode: 51).isOffOrIdle)
    }

    // MARK: - Codable round trip

    func testCodableRoundTrip() throws {
        let status = makeStatus(mode: 50, timerEnd: Date(timeIntervalSince1970: 12345))
        let data = try JSONEncoder().encode(status)
        let decoded = try JSONDecoder().decode(CookerStatus.self, from: data)
        XCTAssertEqual(decoded, status)
    }

    // MARK: - Significant update threshold

    func testNeedsSignificantUpdateFromNil() {
        XCTAssertTrue(makeStatus().needsSignificantUpdate(from: nil))
    }

    func testModeChangeIsSignificant() {
        let old = makeStatus(mode: 51)
        let new = makeStatus(mode: 52)
        XCTAssertTrue(new.needsSignificantUpdate(from: old))
    }

    func testTimerAppearingOrDisappearingIsSignificant() {
        let withTimer = makeStatus(mode: 51, timerEnd: Date(timeIntervalSince1970: 2000))
        let withoutTimer = makeStatus(mode: 51, timerEnd: nil)
        XCTAssertTrue(withTimer.needsSignificantUpdate(from: withoutTimer))
        XCTAssertTrue(withoutTimer.needsSignificantUpdate(from: withTimer))
    }

    func testTimerMoveWithinTwoMinutesIsNotSignificant() {
        let old = makeStatus(mode: 51, timerEnd: Date(timeIntervalSince1970: 2000))
        let new = makeStatus(mode: 51, timerEnd: Date(timeIntervalSince1970: 2000 + 2 * 60))
        XCTAssertFalse(new.needsSignificantUpdate(from: old), "Two minutes of timer jitter is ordinary poll noise")
    }

    func testTimerMoveBeyondTwoMinutesIsSignificant() {
        let old = makeStatus(mode: 51, timerEnd: Date(timeIntervalSince1970: 2000))
        let new = makeStatus(mode: 51, timerEnd: Date(timeIntervalSince1970: 2000 + 2 * 60 + 1))
        XCTAssertTrue(new.needsSignificantUpdate(from: old))
    }
}
