import XCTest
@testable import SlowCooker

/// The pure phone↔watch bridge logic, exercised on macOS without any
/// WatchConnectivity dependency.
final class WatchMessagesTests: XCTestCase {

    // MARK: - Request decoding

    func testDecodeStateRequest() {
        XCTAssertEqual(WatchMessages.decodeRequest(["op": "state"]), .state)
    }

    func testDecodeSetRequestWithoutMinutes() {
        XCTAssertEqual(WatchMessages.decodeRequest(["op": "set", "mode": 51]), .set(mode: 51, minutes: nil))
    }

    func testDecodeSetRequestWithMinutes() {
        XCTAssertEqual(WatchMessages.decodeRequest(["op": "set", "mode": 52, "minutes": 90]), .set(mode: 52, minutes: 90))
    }

    func testDecodeRejectsIdleMode() {
        XCTAssertNil(WatchMessages.decodeRequest(["op": "set", "mode": 1]))
    }

    func testDecodeRejectsUnknownMode() {
        XCTAssertNil(WatchMessages.decodeRequest(["op": "set", "mode": 99]))
    }

    func testDecodeRejectsUnknownOp() {
        XCTAssertNil(WatchMessages.decodeRequest(["op": "explode"]))
    }

    func testDecodeRejectsMissingOp() {
        XCTAssertNil(WatchMessages.decodeRequest(["mode": 51]))
    }

    func testDecodeRejectsOutOfRangeMinutes() {
        XCTAssertNil(WatchMessages.decodeRequest(["op": "set", "mode": 51, "minutes": 0]))
        XCTAssertNil(WatchMessages.decodeRequest(["op": "set", "mode": 51, "minutes": 1426]))
    }

    // MARK: - Request encoding

    func testEncodeStateRequest() {
        XCTAssertEqual(WatchMessages.encodeRequest(.state)["op"] as? String, "state")
    }

    func testEncodeSetRequestOmitsAbsentMinutes() {
        let encoded = WatchMessages.encodeRequest(.set(mode: 50, minutes: nil))
        XCTAssertEqual(encoded["op"] as? String, "set")
        XCTAssertEqual(encoded["mode"] as? Int, 50)
        XCTAssertNil(encoded["minutes"])
    }

    func testEncodeSetRequestIncludesMinutes() {
        let encoded = WatchMessages.encodeRequest(.set(mode: 51, minutes: 60))
        XCTAssertEqual(encoded["minutes"] as? Int, 60)
    }

    // MARK: - Reply building and parsing

    func testReplyDictionaryRoundTrip() {
        let reply = WatchReply(ok: true, mode: 51, minutesLeft: 120, confirmed: true, message: nil)
        XCTAssertEqual(WatchReply(dictionary: reply.dictionary), reply)
    }

    func testReplyWithoutModeOrMinutes() {
        let reply = WatchReply(ok: false, mode: nil, minutesLeft: nil, confirmed: false, message: "nope")
        XCTAssertEqual(WatchReply(dictionary: reply.dictionary), reply)
        XCTAssertNil(reply.dictionary["mode"])
        XCTAssertNil(reply.dictionary["minutesLeft"])
    }

    func testReplyParsingRequiresOk() {
        XCTAssertNil(WatchReply(dictionary: ["mode": 51]))
    }

    func testReplyParsingDefaultsConfirmedToFalse() {
        XCTAssertEqual(WatchReply(dictionary: ["ok": true])?.confirmed, false)
    }

    // MARK: - Timer choices

    func testTimerOptionsAre30MinuteStepsTo23h30() {
        let options = WatchMessages.timerOptions
        XCTAssertEqual(options.first, 30)
        XCTAssertEqual(options.last, 1410)
        XCTAssertEqual(options.count, 47)
        for option in options {
            XCTAssertEqual(option % 30, 0)
        }
        XCTAssertFalse(options.contains(0))
        XCTAssertFalse(options.contains(1500))
    }

    // MARK: - Timer ended decision

    func testTimerHasEndedUsesReadDatePlusMinutes() {
        let readDate = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertTrue(WatchMessages.timerHasEnded(minutesLeft: 60, readDate: readDate, now: readDate.addingTimeInterval(60 * 60)))
        XCTAssertFalse(WatchMessages.timerHasEnded(minutesLeft: 60, readDate: readDate, now: readDate.addingTimeInterval(59 * 60)))
    }

    func testNoTimerNeverHasEnded() {
        let readDate = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertFalse(WatchMessages.timerHasEnded(minutesLeft: nil, readDate: readDate, now: readDate.addingTimeInterval(10 * 60)))
    }
}
