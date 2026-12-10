import Foundation
import Observation

/// Persists the bookshelf (which albums are books), bookmarks and reading position.
@MainActor
@Observable
final class LibraryStore {
    private(set) var books: [BookRecord] = []

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let storageKey = "PictureBook.books.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    // MARK: Queries

    func book(withID id: String) -> BookRecord? {
        books.first { $0.id == id }
    }

    func contains(albumID: String) -> Bool {
        books.contains { $0.albumID == albumID }
    }

    func bookmarkedIDs(in bookID: String) -> Set<String> {
        Set(book(withID: bookID)?.bookmarks.map(\.assetID) ?? [])
    }

    func isBookmarked(_ assetID: String, in bookID: String) -> Bool {
        book(withID: bookID)?.bookmarks.contains { $0.assetID == assetID } ?? false
    }

    // MARK: Shelf

    func addBooks(from albums: [AlbumInfo]) {
        let new = albums
            .filter { !contains(albumID: $0.id) }
            .map { BookRecord(albumID: $0.id, title: $0.title, lastViewedAssetID: nil, bookmarks: [], dateAdded: .now) }
        guard !new.isEmpty else { return }
        books.append(contentsOf: new)
        save()
    }

    func removeBook(_ bookID: String) {
        books.removeAll { $0.id == bookID }
        save()
    }

    func updateTitle(_ title: String, for bookID: String) {
        guard book(withID: bookID)?.title != title else { return }
        update(bookID) { $0.title = title }
    }

    // MARK: Reading position

    func setLastViewed(_ assetID: String, for bookID: String) {
        guard book(withID: bookID)?.lastViewedAssetID != assetID else { return }
        update(bookID) { $0.lastViewedAssetID = assetID }
    }

    /// After a page's photo is replaced, moves its bookmark and reading position to the new photo.
    func replaceAsset(_ oldAssetID: String, with newAssetID: String, in bookID: String) {
        update(bookID) { book in
            if book.lastViewedAssetID == oldAssetID { book.lastViewedAssetID = newAssetID }
            if let index = book.bookmarks.firstIndex(where: { $0.assetID == oldAssetID }) {
                book.bookmarks[index] = Bookmark(assetID: newAssetID, dateAdded: book.bookmarks[index].dateAdded)
            }
        }
    }

    // MARK: Focus on Text

    func setTextFocus(_ isOn: Bool, for bookID: String) {
        guard book(withID: bookID)?.isTextFocusOn != isOn else { return }
        update(bookID) { $0.textFocus = isOn }
    }

    // MARK: Translation notes

    func addNote(_ note: TranslationNote, to bookID: String) {
        update(bookID) { book in
            book.notes = (book.notes ?? []) + [note]
            book.notesHidden = false // show the note just added
        }
    }

    func removeNote(_ noteID: UUID, from bookID: String) {
        update(bookID) { $0.notes?.removeAll { $0.id == noteID } }
    }

    func setNoteHidden(_ hidden: Bool, noteID: UUID, in bookID: String) {
        update(bookID) { book in
            guard let index = book.notes?.firstIndex(where: { $0.id == noteID }) else { return }
            book.notes?[index].isHidden = hidden
        }
    }

    func updateNoteText(_ text: String, noteID: UUID, in bookID: String) {
        update(bookID) { book in
            guard let index = book.notes?.firstIndex(where: { $0.id == noteID }) else { return }
            book.notes?[index].translatedText = text
        }
    }

    /// Applies a note change made on the page. (`.edit` needs the reader's editor first, so the
    /// reader handles it and saves with `updateNoteText`.)
    func apply(_ action: NoteAction, in bookID: String) {
        switch action {
        case .delete(let noteID): removeNote(noteID, from: bookID)
        case .setHidden(let noteID, let hidden): setNoteHidden(hidden, noteID: noteID, in: bookID)
        case .edit: break
        }
    }

    func setShowsNotes(_ shows: Bool, for bookID: String) {
        guard book(withID: bookID)?.showsNotes != shows else { return }
        update(bookID) { $0.notesHidden = !shows }
    }

    // MARK: Quiz

    /// Adds an answer to a note's quiz history, keeping the latest `QuizRecord.historyLength`.
    func recordQuizAnswer(correct: Bool, for key: String, in bookID: String) {
        updateQuizRecord(key, in: bookID) { record in
            record.results.append(correct)
            record.results = Array(record.results.suffix(QuizRecord.historyLength))
        }
    }

    func setQuizExcluded(_ excluded: Bool, for key: String, in bookID: String) {
        updateQuizRecord(key, in: bookID) { $0.isExcluded = excluded }
    }

    private func updateQuizRecord(_ key: String, in bookID: String, _ mutate: (inout QuizRecord) -> Void) {
        update(bookID) { book in
            var records = book.quiz ?? [:]
            mutate(&records[key, default: QuizRecord()])
            book.quiz = records
        }
    }

    // MARK: Zoom

    func setZoom(_ zoom: ZoomState?, for bookID: String) {
        guard book(withID: bookID)?.zoom != zoom else { return }
        update(bookID) { $0.zoom = zoom }
    }

    // MARK: Bookmarks

    func toggleBookmark(_ assetID: String, in bookID: String) {
        update(bookID) { book in
            if let index = book.bookmarks.firstIndex(where: { $0.assetID == assetID }) {
                book.bookmarks.remove(at: index)
            } else {
                book.bookmarks.append(Bookmark(assetID: assetID, dateAdded: .now))
            }
        }
    }

    func removeBookmarks(_ assetIDs: [String], in bookID: String) {
        let ids = Set(assetIDs)
        update(bookID) { $0.bookmarks.removeAll { ids.contains($0.assetID) } }
    }

    // MARK: Persistence

    private func update(_ bookID: String, _ mutate: (inout BookRecord) -> Void) {
        guard let index = books.firstIndex(where: { $0.id == bookID }) else { return }
        mutate(&books[index])
        save()
    }

    private func load() {
        guard let data = defaults.data(forKey: storageKey) else { return }
        books = (try? JSONDecoder().decode([BookRecord].self, from: data)) ?? []
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(books) else { return }
        defaults.set(data, forKey: storageKey)
    }
}
