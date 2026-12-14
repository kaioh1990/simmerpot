import XCTest
@testable import SlowCooker

final class TimerEndReminderTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 2000)

    func testPastEndCancels() {
        XCTAssertEqual(
            TimerEndReminder.action(for: status(mode: 51, timerEnd: Date(timeIntervalSince1970: 1500)), isEnabled: true, now: now),
            .cancel
        )
    }

    private func status(mode: Int, timerEnd: Date?) -> CookerStatus {
        CookerStatus(mode: mode, timerEnd: timerEnd, readDate: Date(timeIntervalSince1970: 1000), cookerName: "x")
    }

    func testEnabledHeatWithTimerSchedules() {
        let end = Date(timeIntervalSince1970: 5000)
        XCTAssertEqual(
            TimerEndReminder.action(for: status(mode: 51, timerEnd: end), isEnabled: true, now: now),
            .schedule(end)
        )
    }

    func testDisabledCancelsEvenWithTimer() {
        let end = Date(timeIntervalSince1970: 5000)
        XCTAssertEqual(
            TimerEndReminder.action(for: status(mode: 51, timerEnd: end), isEnabled: false),
            .cancel
        )
    }

    func testOffAndIdleCancel() {
        XCTAssertEqual(
            TimerEndReminder.action(for: status(mode: 0, timerEnd: Date(timeIntervalSince1970: 5000)), isEnabled: true, now: now),
            .cancel
        )
        XCTAssertEqual(
            TimerEndReminder.action(for: status(mode: 1, timerEnd: nil), isEnabled: true, now: now),
            .cancel
        )
    }

    func testHeatWithoutTimerCancels() {
        XCTAssertEqual(
            TimerEndReminder.action(for: status(mode: 52, timerEnd: nil), isEnabled: true, now: now),
            .cancel
        )
    }

    func testNoStatusCancels() {
        XCTAssertEqual(TimerEndReminder.action(for: nil, isEnabled: true, now: now), .cancel)
    }
}
