import XCTest
@testable import SlowCooker

final class StatusStoreTests: XCTestCase {
    private func makeSuiteDefaults() -> UserDefaults {
        let suite = "StatusStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suite)
        }
        return defaults
    }

    func testSaveLoadRoundTrip() throws {
        let defaults = makeSuiteDefaults()
        let store = StatusStore(defaults: defaults)
        XCTAssertNil(store.load())

        let status = CookerStatus(
            mode: 50,
            timerEnd: Date(timeIntervalSince1970: 2000),
            readDate: Date(timeIntervalSince1970: 1000),
            cookerName: "Crock-Pot"
        )
        store.save(status)
        XCTAssertEqual(store.load(), status)
    }

    func testClearRemovesStatus() throws {
        let defaults = makeSuiteDefaults()
        let store = StatusStore(defaults: defaults)
        store.save(CookerStatus(mode: 51, timerEnd: nil, readDate: .now, cookerName: "x"))
        store.clear()
        XCTAssertNil(store.load())
    }

    func testUnavailableGroupFailsQuietly() {
        // A nil defaults object stands in for an unsigned build without the App
        // Group: everything must no-op without crashing.
        let store = StatusStore(defaults: nil)
        store.save(CookerStatus(mode: 51, timerEnd: nil, readDate: .now, cookerName: "x"))
        XCTAssertNil(store.load())
        store.clear()
    }
}
