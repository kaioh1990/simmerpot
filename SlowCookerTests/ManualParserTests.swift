import XCTest
@testable import SlowCooker

final class ManualParserTests: XCTestCase {

    // MARK: - Parsing

    func testParsesDocument() throws {
        let document = """
        # Title

        First paragraph.

        ## Section

        - bullet one
        - bullet two

        1. first
        2. second

        > Tip: do this
        > Warning: don't do that
        """
        let blocks = try ManualParser.parse(document)
        XCTAssertEqual(blocks, [
            .heading(level: 1, text: "Title"),
            .paragraph("First paragraph."),
            .heading(level: 2, text: "Section"),
            .bullet("bullet one"),
            .bullet("bullet two"),
            .numbered(number: 1, text: "first"),
            .numbered(number: 2, text: "second"),
            .tip("do this"),
            .warning("don't do that"),
        ])
    }

    func testConsecutiveLinesJoinIntoOneParagraph() throws {
        let blocks = try ManualParser.parse("Hello\nworld\n")
        XCTAssertEqual(blocks, [.paragraph("Hello world")])
    }

    func testNumberedItemsKeepTheirNumber() throws {
        let blocks = try ManualParser.parse("10. tenth\n11. eleventh\n")
        XCTAssertEqual(blocks, [
            .numbered(number: 10, text: "tenth"),
            .numbered(number: 11, text: "eleventh"),
        ])
    }

    // MARK: - Strictness

    func testUnknownCalloutThrows() {
        XCTAssertThrowsError(try ManualParser.parse("> Note: hi"))
    }

    func testLevelThreeHeadingThrows() {
        XCTAssertThrowsError(try ManualParser.parse("### Too deep"))
    }

    func testBadBulletThrows() {
        XCTAssertThrowsError(try ManualParser.parse("-no space"))
    }

    func testEmptyHeadingThrows() {
        XCTAssertThrowsError(try ManualParser.parse("# "))
    }

    // MARK: - Chapters

    /// Reads the real chapter files from the source folder.
    private func sourceChapterURLs() -> [URL] {
        let folder = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("SlowCooker/Manual")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "md" }
    }

    private func sourceChapters() -> [ManualChapter] {
        ManualChapter.load(from: sourceChapterURLs())
    }

    func testFilteringDropsDirectConnectionChapterWhenDisabled() {
        let urls = ManualChapter.filteredChapterURLs(sourceChapterURLs(), includeDirectConnection: false)
        let chapters = ManualChapter.load(from: urls)

        XCTAssertEqual(chapters.count, 12)
        XCTAssertNil(ManualChapter.chapter(id: "05-using-it-without-wifi", in: chapters))
    }

    func testFilteringKeepsAllChaptersWhenDirectConnectionIncluded() {
        let urls = ManualChapter.filteredChapterURLs(sourceChapterURLs(), includeDirectConnection: true)
        let chapters = ManualChapter.load(from: urls)

        XCTAssertEqual(chapters.count, 13)
        XCTAssertNotNil(ManualChapter.chapter(id: "05-using-it-without-wifi", in: chapters))
    }

    func testEveryChapterLoads() {
        let chapters = sourceChapters()
        XCTAssertEqual(chapters.count, 13, "All thirteen bundled chapters must load")

        let titles = Set(chapters.map(\.title))
        XCTAssertEqual(titles, Set([
            "Getting started",
            "Connecting to Wi-Fi",
            "Cooking",
            "The timer",
            "Using it without Wi-Fi",
            "If it can't find your cooker",
            "What \"Last known\" means",
            "Controlling it away from home",
            "Demo mode",
            "Safety",
            "Privacy",
            "Widget, Lock Screen and Siri",
            "Apple Watch",
        ]))
    }

    // MARK: - Banned timer-end claims

    func testNoManualTextMatchesBannedTimerEndClaims() {
        let chapters = sourceChapters()
        XCTAssertFalse(chapters.isEmpty)

        // Claims the app must never make about what the cooker does when its
        // timer ends. All are checked case-insensitively against the whole
        // chapter text (title and body).
        let banned = [
            "turns itself off",
            "turns off",
            "turns off automatically",
            "automatically turns off",
            "shuts off",
            "shuts itself off",
            "switches off",
            "switches itself off",
            "switches to warm",
            "turns to warm",
            "drops to warm",
            "goes to warm",
            "keeps warm",
            "stay warm",
            "auto off",
            "auto-off",
        ]

        for chapter in chapters {
            let text = chapter.searchText.lowercased()
            for phrase in banned {
                XCTAssertFalse(text.contains(phrase), "\(chapter.id) mentions '\(phrase)'")
            }
        }
    }
}
