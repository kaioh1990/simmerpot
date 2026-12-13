import SwiftUI

/// The in-app manual: a searchable chapter list next to a reader. Uses a
/// `NavigationSplitView` when the window is wide and a stacked
/// `NavigationStack` when it is narrow, decided purely from container size.
struct ManualScreen: View {
    let chapters: [ManualChapter]
    let isWide: Bool
    let onClose: () -> Void

    @State private var selectedID: String?
    @State private var searchText = ""

    init(chapters: [ManualChapter], initialChapterID: String?, isWide: Bool, onClose: @escaping () -> Void) {
        self.chapters = chapters
        self.isWide = isWide
        self.onClose = onClose
        _selectedID = State(initialValue: initialChapterID)
    }

    var body: some View {
        if isWide {
            NavigationSplitView {
                chapterList
            } detail: {
                detailContent
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            doneButton
                        }
                    }
            }
        } else {
            NavigationStack(path: narrowPath) {
                chapterList
                    .navigationDestination(for: String.self) { id in
                        if let chapter = ManualChapter.chapter(id: id, in: chapters) {
                            ChapterReaderView(chapter: chapter)
                        }
                    }
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            doneButton
                        }
                    }
            }
        }
    }

    /// Mirrors the selection, so "Learn more" opens its chapter and folding or
    /// unfolding the phone keeps the same page.
    private var narrowPath: Binding<[String]> {
        Binding(
            get: { selectedID.map { [$0] } ?? [] },
            set: { selectedID = $0.last }
        )
    }

    @ViewBuilder
    private var detailContent: some View {
        if let chapter = selectedChapter {
            ChapterReaderView(chapter: chapter)
        } else {
            ContentUnavailableView("Choose a chapter", systemImage: "book")
        }
    }

    private var doneButton: some View {
        Button("Done", action: onClose)
    }

    private var filteredChapters: [ManualChapter] {
        guard !searchText.isEmpty else { return chapters }
        let query = searchText.lowercased()
        return chapters.filter { $0.searchText.lowercased().contains(query) }
    }

    private var selectedChapter: ManualChapter? {
        guard let selectedID else { return nil }
        return ManualChapter.chapter(id: selectedID, in: chapters)
    }

    private var chapterList: some View {
        List(filteredChapters) { chapter in
            if isWide {
                Button {
                    selectedID = chapter.id
                } label: {
                    ChapterRow(chapter: chapter)
                }
                .buttonStyle(.plain)
            } else {
                NavigationLink(value: chapter.id) {
                    ChapterRow(chapter: chapter)
                }
            }
        }
        .searchable(text: $searchText, prompt: "Search the manual")
        .navigationTitle("Manual")
    }
}

private struct ChapterRow: View {
    let chapter: ManualChapter

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(chapter.title)
                .font(.headline)
            if let snippet {
                Text(snippet)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    private var snippet: String? {
        for block in chapter.blocks {
            if case .paragraph(let text) = block { return text }
        }
        return nil
    }
}

struct ChapterReaderView: View {
    let chapter: ManualChapter

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(Array(chapter.blocks.enumerated()), id: \.offset) { _, block in
                    blockView(block)
                }
            }
            .padding()
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(chapter.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func blockView(_ block: ManualBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            if level <= 1 {
                Text(text)
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
            } else {
                Text(text)
                    .font(.title2.bold())
                    .padding(.top, 8)
                    .accessibilityAddTraits(.isHeader)
            }
        case .paragraph(let text):
            Text(text)
                .font(.body)
        case .bullet(let text):
            listRow(bullet: "•", text: text)
        case .numbered(let number, let text):
            listRow(bullet: "\(number).", text: text)
        case .tip(let text):
            CalloutView(kind: .tip, text: text)
        case .warning(let text):
            CalloutView(kind: .warning, text: text)
        }
    }

    private func listRow(bullet: String, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(bullet)
                .foregroundStyle(.secondary)
            Text(text)
                .font(.body)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A tip or warning callout. The word "Tip" or "Warning" is always shown in
/// text as well as in colour, so the meaning never depends on colour alone.
private struct CalloutView: View {
    enum Kind {
        case tip
        case warning

        var title: String { self == .tip ? String(localized: "Tip") : String(localized: "Warning") }
        var systemImage: String { self == .tip ? "lightbulb" : "exclamationmark.triangle" }
        var tint: Color { self == .tip ? .green : .orange }
    }

    let kind: Kind
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: kind.systemImage)
                .foregroundStyle(kind.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title)
                    .font(.subheadline.bold())
                    .foregroundStyle(kind.tint)
                Text(text)
                    .font(.body)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(kind.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(kind.title): \(text)")
    }
}
