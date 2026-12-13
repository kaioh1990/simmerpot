import Foundation

/// One rendered block of a manual chapter.
enum ManualBlock: Equatable, Hashable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case bullet(String)
    case numbered(number: Int, text: String)
    case tip(String)
    case warning(String)
}

enum ManualParserError: Error, Equatable, CustomStringConvertible {
    case unexpectedLine(Int, String)
    case emptyHeading(Int)
    case badBullet(Int, String)

    var description: String {
        switch self {
        case .unexpectedLine(let line, let text):
            return "Line \(line) can't be parsed: \(text)"
        case .emptyHeading(let line):
            return "Line \(line): a heading has no text."
        case .badBullet(let line, let text):
            return "Line \(line): a list item must start with \"- \" or a number and \". \" — \(text)"
        }
    }
}

/// A small strict parser for the bundled manual. It understands exactly the
/// subset of Markdown the manual uses and throws on anything else, so a typo
/// in a chapter fails the tests instead of rendering oddly.
///
/// Supported constructs, one per line:
/// - `# Title` and `## Section` (levels 1 and 2 only)
/// - blank lines separate paragraphs; consecutive text lines join into one
/// - `- bullet`
/// - `1. numbered` (any digits, the number is preserved for display)
/// - `> Tip: text` and `> Warning: text` (nothing else after `> ` is allowed)
enum ManualParser {
    static func parse(_ text: String) throws -> [ManualBlock] {
        var blocks: [ManualBlock] = []
        var paragraph: [String] = []
        var lineNumber = 0

        func flushParagraph() {
            if !paragraph.isEmpty {
                blocks.append(.paragraph(paragraph.joined(separator: " ")))
                paragraph.removeAll()
            }
        }

        for line in text.components(separatedBy: .newlines) {
            lineNumber += 1
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                flushParagraph()
                continue
            }

            if trimmed.hasPrefix("#") {
                flushParagraph()
                blocks.append(try heading(trimmed, line: lineNumber))
                continue
            }

            if trimmed.hasPrefix("-") {
                flushParagraph()
                guard trimmed.hasPrefix("- ") else {
                    throw ManualParserError.badBullet(lineNumber, trimmed)
                }
                let text = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else {
                    throw ManualParserError.badBullet(lineNumber, trimmed)
                }
                blocks.append(.bullet(text))
                continue
            }

            if let item = orderedItem(trimmed) {
                flushParagraph()
                blocks.append(.numbered(number: item.number, text: item.text))
                continue
            }

            if trimmed.hasPrefix(">") {
                flushParagraph()
                blocks.append(try callout(trimmed, line: lineNumber))
                continue
            }

            paragraph.append(trimmed)
        }
        flushParagraph()
        return blocks
    }

    private static func heading(_ trimmed: String, line: Int) throws -> ManualBlock {
        if trimmed.hasPrefix("## ") {
            let text = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { throw ManualParserError.emptyHeading(line) }
            return .heading(level: 2, text: text)
        }
        if trimmed.hasPrefix("# ") {
            let text = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { throw ManualParserError.emptyHeading(line) }
            return .heading(level: 1, text: text)
        }
        throw ManualParserError.unexpectedLine(line, trimmed)
    }

    private static func orderedItem(_ trimmed: String) -> (number: Int, text: String)? {
        // "digits" + ". " prefix.
        guard let dot = trimmed.firstIndex(of: "."),
              trimmed.distance(from: trimmed.startIndex, to: dot) > 0,
              trimmed[trimmed.startIndex..<dot].allSatisfy(\.isNumber) else {
            return nil
        }
        let afterDot = trimmed.index(after: dot)
        guard afterDot < trimmed.endIndex, trimmed[afterDot] == " " else { return nil }
        guard let number = Int(trimmed[trimmed.startIndex..<dot]) else { return nil }
        let text = trimmed[trimmed.index(after: afterDot)...]
            .trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return (number, String(text))
    }

    private static func callout(_ trimmed: String, line: Int) throws -> ManualBlock {
        guard trimmed.hasPrefix("> ") else {
            throw ManualParserError.unexpectedLine(line, trimmed)
        }
        let content = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        if content.hasPrefix("Tip:") {
            let text = String(content.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { throw ManualParserError.unexpectedLine(line, trimmed) }
            return .tip(text)
        }
        if content.hasPrefix("Warning:") {
            let text = String(content.dropFirst(8)).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { throw ManualParserError.unexpectedLine(line, trimmed) }
            return .warning(text)
        }
        throw ManualParserError.unexpectedLine(line, trimmed)
    }
}
