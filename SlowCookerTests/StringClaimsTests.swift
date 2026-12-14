import XCTest
@testable import SlowCooker

/// Guards against the honesty rule leaking into user-facing strings: nothing
/// may claim the cooker finished or turned itself off when its timer ended.
final class StringClaimsTests: XCTestCase {
    private func catalogKeys(_ relativePath: String) -> [String] {
        let folder = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent()
        let url = folder.appendingPathComponent(relativePath)
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let strings = json["strings"] as? [String: Any] else {
            return []
        }
        return Array(strings.keys)
    }

    func testNoUserFacingStringClaimsCookerFinished() {
        let banned = [
            "finished",
            "turned itself off",
            "turns itself off",
            "turns off automatically",
            "turned off automatically",
            "automatically turns off",
            "shuts itself off",
            "switches itself off",
            "auto off",
            "auto-off",
        ]

        let files = [
            "SlowCooker/Localizable.xcstrings",
            "SimmerpotWidgets/Localizable.xcstrings",
            "SimmerpotWatch/Localizable.xcstrings",
        ]
        let keys = files.flatMap(catalogKeys)
        XCTAssertFalse(keys.isEmpty, "String catalogs should be found and non-empty")

        for key in keys {
            let lowered = key.lowercased()
            for phrase in banned {
                XCTAssertFalse(lowered.contains(phrase), "String '\(key)' claims '\(phrase)'")
            }
        }
    }
}
