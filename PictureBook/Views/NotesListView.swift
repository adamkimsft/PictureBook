import SwiftUI

/// One note, wherever it appears: the same words (see `TranslationNote.matchKey`) with the same
/// note text. Used by the Notes list and the quiz.
struct NoteEntry: Identifiable {
    let sourceText: String
    let translatedText: String
    /// Page indexes it's on, in order, each listed once.
    let pages: [Int]
    /// Every note it stands for (one per place it appears).
    let noteIDs: [UUID]
    /// The words and the note; also the key for its quiz history.
    let id: String

    /// A book's notes, in reading order: by first page, then top to bottom and left to right.
    @MainActor
    static func inReadingOrder(_ notes: [TranslationNote], in content: BookContent) -> [NoteEntry] {
        let placed = notes.compactMap { note in
            content.index(ofAssetID: note.assetID).map { (index: $0, note: note) }
        }
        .sorted { ($0.index, $0.note.rect.minY, $0.note.rect.minX) < ($1.index, $1.note.rect.minY, $1.note.rect.minX) }

        var order: [String] = []
        var groups: [String: [(index: Int, note: TranslationNote)]] = [:]
        for item in placed {
            let key = TranslationNote.matchKey(item.note.sourceText) + "\n" + item.note.translatedText
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(item)
        }
        return order.compactMap { key in
            guard let items = groups[key], let first = items.first else { return nil }
            var seen = Set<Int>()
            return NoteEntry(
                sourceText: first.note.sourceText,
                translatedText: first.note.translatedText,
                pages: items.map(\.index).filter { seen.insert($0).inserted }.sorted(),
                noteIDs: items.map(\.note.id),
                id: key
            )
        }
    }
}

/// Lists a book's translation notes, each with the text it's attached to and the pages it's on.
/// The same note on the same words (reused across pages) is listed once. Tapping one turns to its
/// page, or, if it's on several, offers a choice of page.
struct NotesListView: View {
    let bookID: String
    let content: BookContent
    let onSelect: (Int) -> Void

    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage("notesSortOrder") private var sortOrder: SortOrder = .page

    enum SortOrder: String, CaseIterable, Identifiable {
        /// Reading order: by first page, then top to bottom and left to right.
        case page
        /// Alphabetically by the text the note is attached to.
        case text

        var id: Self { self }

        var title: String {
            switch self {
            case .page: "Page"
            case .text: "Text"
            }
        }
    }

    /// The notes, in `sortOrder`.
    private var entries: [NoteEntry] {
        let byPage = NoteEntry.inReadingOrder(store.book(withID: bookID)?.translationNotes ?? [], in: content)
        switch sortOrder {
        case .page:
            return byPage
        case .text:
            // Ties (the same words with different notes) keep reading order.
            return byPage.enumerated().sorted { a, b in
                switch a.element.sourceText.localizedStandardCompare(b.element.sourceText) {
                case .orderedAscending: true
                case .orderedDescending: false
                case .orderedSame: a.offset < b.offset
                }
            }
            .map(\.element)
        }
    }

    var body: some View {
        NavigationStack {
            let items = entries
            Group {
                if items.isEmpty {
                    ContentUnavailableView(
                        "No Notes",
                        systemImage: "character.bubble",
                        description: Text("Select text with Live Text, then tap Translate Here to add a note.")
                    )
                } else {
                    List {
                        ForEach(items) { entry in
                            row(for: entry)
                        }
                        .onDelete { offsets in
                            for noteID in offsets.flatMap({ items[$0].noteIDs }) {
                                store.apply(.delete(noteID), in: bookID)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Notes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                if !items.isEmpty {
                    ToolbarItem(placement: .topBarLeading) { EditButton() }
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Picker("Sort By", selection: $sortOrder) {
                                ForEach(SortOrder.allCases) { order in
                                    Text(order.title).tag(order)
                                }
                            }
                        } label: {
                            Label("Sort By", systemImage: "arrow.up.arrow.down")
                        }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// A note on one page turns straight to it; on several, a menu asks which page. Either way,
    /// the text and the note can be copied (from that menu, or by touching and holding).
    @ViewBuilder
    private func row(for entry: NoteEntry) -> some View {
        if entry.pages.count > 1 {
            Menu {
                Section {
                    ForEach(entry.pages, id: \.self) { index in
                        Button("Go to Page \(index + 1)") { onSelect(index) }
                    }
                }
                copyButtons(for: entry)
                quizButton(for: entry)
            } label: {
                label(for: entry)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the pages it's on, and options to copy")
        } else if let index = entry.pages.first {
            Button {
                onSelect(index)
            } label: {
                label(for: entry)
            }
            .buttonStyle(.plain)
            .contextMenu {
                copyButtons(for: entry)
                quizButton(for: entry)
            }
            .accessibilityHint("Turns to page \(index + 1)")
        }
    }

    private func copyButtons(for entry: NoteEntry) -> some View {
        Section {
            Button {
                UIPasteboard.general.string = entry.sourceText
            } label: {
                Label("Copy Text", systemImage: "doc.on.doc")
            }
            Button {
                UIPasteboard.general.string = entry.translatedText
            } label: {
                Label("Copy Note", systemImage: "character.bubble")
            }
        }
    }

    private func isExcludedFromQuiz(_ entry: NoteEntry) -> Bool {
        store.book(withID: bookID)?.quizRecords[entry.id]?.excluded ?? false
    }

    /// Leaves the note out of quizzes (or brings it back), for notes that aren't translations.
    private func quizButton(for entry: NoteEntry) -> some View {
        let excluded = isExcludedFromQuiz(entry)
        return Button {
            store.setQuizExcluded(!excluded, for: entry.id, in: bookID)
        } label: {
            Label(excluded ? "Include in Quizzes" : "Leave Out of Quizzes",
                  systemImage: excluded ? "checkmark.circle" : "nosign")
        }
    }

    private func label(for entry: NoteEntry) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.sourceText)
                    .font(.system(.body, design: .serif))
                Text(entry.translatedText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if isExcludedFromQuiz(entry) {
                    Text("Not in quizzes")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer()
            Text(pagesLabel(entry.pages))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// "Page 3" or "Pages 3, 7, 12".
    private func pagesLabel(_ pages: [Int]) -> String {
        let numbers = pages.map { String($0 + 1) }.joined(separator: ", ")
        return pages.count == 1 ? "Page \(numbers)" : "Pages \(numbers)"
    }
}
