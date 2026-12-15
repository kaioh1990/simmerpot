import Foundation

/// A bundled manual chapter, already parsed into blocks.
struct ManualChapter: Identifiable, Hashable {
    let id: String
    let title: String
    let blocks: [ManualBlock]

    /// The full searchable text of the chapter (title plus body).
    var searchText: String {
        let body = blocks.map { block in
            switch block {
            case .heading(_, let text), .paragraph(let text), .bullet(let text),
                 .numbered(_, let text), .tip(let text), .warning(let text):
                return text
            }
        }.joined(separator: " ")
        return "\(title) \(body)"
    }

    /// Loads every `NN-title.md` chapter bundled with the app, in filename
    /// order. Chapters that can't be read or parsed are skipped, so a broken
    /// file can never crash the manual screen.
    static func loadAll(
        bundle: Bundle = .main,
        includeDirectConnection: Bool = Features.directConnection
    ) -> [ManualChapter] {
        load(from: filteredChapterURLs(
            chapterURLs(bundle: bundle),
            includeDirectConnection: includeDirectConnection
        ))
    }

    /// Drops the "Using it without Wi-Fi" chapter when the direct connection
    /// feature is hidden. The chapter file stays in the bundle.
    static func filteredChapterURLs(
        _ urls: [URL],
        includeDirectConnection: Bool
    ) -> [URL] {
        guard !includeDirectConnection else { return urls }
        return urls.filter {
            $0.deletingPathExtension().lastPathComponent != "05-using-it-without-wifi"
        }
    }

    static func load(from urls: [URL]) -> [ManualChapter] {
        var chapters: [ManualChapter] = []
        var seen = Set<String>()

        for url in urls {
            let id = url.deletingPathExtension().lastPathComponent
            guard isChapterFilename(id), !seen.contains(id) else { continue }
            seen.insert(id)

            guard let text = try? String(contentsOf: url, encoding: .utf8),
                  let blocks = try? ManualParser.parse(text) else { continue }

            let title = firstHeading(blocks) ?? titleFromFilename(id)
            chapters.append(ManualChapter(id: id, title: title, blocks: blocks))
        }

        return chapters.sorted { $0.id < $1.id }
    }

    /// Chapter files are named `NN-slug.md`. This keeps them in reading order
    /// and lets the loader ignore any other `.md` file that ends up bundled.
    static func isChapterFilename(_ filename: String) -> Bool {
        guard filename.count >= 4 else { return false }
        let prefix = filename.prefix(2)
        guard prefix.allSatisfy(\.isNumber) else { return false }
        let third = filename[filename.index(filename.startIndex, offsetBy: 2)]
        return third == "-"
    }

    static func chapter(id: String, in chapters: [ManualChapter]) -> ManualChapter? {
        chapters.first { $0.id == id }
    }

    private static func chapterURLs(bundle: Bundle) -> [URL] {
        let inSubdirectory = bundle.urls(forResourcesWithExtension: "md", subdirectory: "Manual") ?? []
        if !inSubdirectory.isEmpty { return inSubdirectory }
        return bundle.urls(forResourcesWithExtension: "md", subdirectory: nil) ?? []
    }

    private static func firstHeading(_ blocks: [ManualBlock]) -> String? {
        for block in blocks {
            if case .heading(level: 1, let text) = block { return text }
        }
        return nil
    }

    private static func titleFromFilename(_ id: String) -> String {
        id.split(separator: "-").dropFirst().joined(separator: " ").capitalized
    }
}
