import Foundation
import Photos

/// A book on the shelf. Each book is backed by one album in the user's photo library.
/// Only identifiers are stored; the photos themselves always come live from PhotoKit.
struct BookRecord: Codable, Identifiable, Hashable {
    var id: String { albumID }

    /// `PHAssetCollection.localIdentifier` of the album.
    let albumID: String
    /// Cached album title so the shelf can show something even if the album disappears.
    var title: String
    /// `PHAsset.localIdentifier` of the last page the user looked at.
    var lastViewedAssetID: String?
    var bookmarks: [Bookmark]
    var dateAdded: Date
    /// How far the reader is zoomed into this book's pages; `nil` when not zoomed.
    var zoom: ZoomState? = nil
    /// "Focus on Text": show only each page's text area, without the hands holding the book.
    /// Optional so books saved before this setting existed still load (as off).
    var textFocus: Bool? = nil
    /// Translations the reader added on top of the text in this book's photos.
    /// Optional (like the settings below) so books saved before this existed still load.
    var notes: [TranslationNote]? = nil
    /// Whether translation notes are hidden (they're shown by default).
    var notesHidden: Bool? = nil
    /// Quiz history for this book's notes, keyed by `NoteEntry.id` (the words and their note).
    var quiz: [String: QuizRecord]? = nil

    var isTextFocusOn: Bool { textFocus ?? false }
    var translationNotes: [TranslationNote] { notes ?? [] }
    var showsNotes: Bool { !(notesHidden ?? false) }
    var quizRecords: [String: QuizRecord] { quiz ?? [:] }
}

/// How the reader has done when quizzed on one note.
struct QuizRecord: Codable, Hashable {
    /// The latest answers, oldest first (`true` when answered correctly), at most `historyLength`.
    var results: [Bool] = []
    /// Left out of quizzes, for a note that isn't a translation.
    /// Optional so records saved before this existed still load.
    var isExcluded: Bool? = nil

    /// How many recent answers are kept.
    static let historyLength = 10

    var excluded: Bool { isExcluded ?? false }

    /// The share of recent answers that were correct, or `nil` if never asked.
    var correctShare: Double? {
        results.isEmpty ? nil : Double(results.filter { $0 }.count) / Double(results.count)
    }
}

/// A translation shown on a photo just above the text it translates.
struct TranslationNote: Codable, Identifiable, Hashable {
    var id = UUID()
    /// `PHAsset.localIdentifier` of the photo the note is on.
    let assetID: String
    /// Where the translated text is: the first line of the selection, as fractions of the
    /// full photo (top-left origin). Independent of cropping and zoom, so it always lines up.
    let rect: CGRect
    let sourceText: String
    /// The note's text: the translation, or whatever the reader edited it to.
    var translatedText: String
    let dateAdded: Date
    /// Collapsed to a small marker (tap it to show the translation again).
    /// Optional so notes saved before this existed still load.
    var isHidden: Bool? = nil

    var isCollapsed: Bool { isHidden ?? false }

    /// Notes are kept short: at most this many characters.
    static let maxLength = 40

    /// `text` cut to `maxLength` characters, ending in "…" if it was shortened.
    static func limited(_ text: String) -> String {
        text.count <= maxLength ? text : String(text.prefix(maxLength - 1)) + "…"
    }

    /// A form of some selected text for recognizing the same words elsewhere: ignores case,
    /// spacing, and punctuation at either end ("Gatsby?" and "gatsby" match).
    static func matchKey(_ text: String) -> String {
        text.lowercased()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.symbols).union(.whitespaces))
    }
}

extension BookRecord {
    /// The different note texts already used in this book for the same words as `text`,
    /// newest first, each listed once.
    func existingNoteTexts(forSameWordsAs text: String) -> [String] {
        let key = TranslationNote.matchKey(text)
        guard !key.isEmpty else { return [] }
        var seen = Set<String>()
        return translationNotes
            .filter { TranslationNote.matchKey($0.sourceText) == key }
            .sorted { $0.dateAdded > $1.dateAdded }
            .map(\.translatedText)
            .filter { seen.insert($0).inserted }
    }
}

/// Something the reader did to a note on the page.
enum NoteAction {
    case delete(UUID)
    case setHidden(UUID, Bool)
    /// Asks to edit the note's text (the reader shows an editor, then saves with `updateNoteText`).
    case edit(UUID)
}

/// A zoomed-in view of a page. Saved per book and applied to every page of that book,
/// so pages that share a layout (scans, for example) stay framed the same way as you turn them.
struct ZoomState: Codable, Hashable {
    /// Magnification relative to the photo fitting the whole reader area (1 = fits).
    var scale: Double
    /// The point of the photo at the center of the view, as fractions (0–1) of its width and height.
    var centerX: Double
    var centerY: Double
}

struct Bookmark: Codable, Identifiable, Hashable {
    var id: String { assetID }
    let assetID: String
    let dateAdded: Date
}

/// How pages are laid out in the reader.
enum LayoutMode: String, CaseIterable, Identifiable {
    /// Two-page spread in landscape, single page in portrait.
    case automatic
    /// Always one photo (page) at a time.
    case single
    /// Always an open book with two pages side by side.
    case spread

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .single: "Single Page"
        case .spread: "Two-Page Spread"
        }
    }

    var symbol: String {
        switch self {
        case .automatic: "rectangle.on.rectangle"
        case .single: "rectangle.portrait"
        case .spread: "book"
        }
    }
}

/// An album as listed in the album picker. Only cheap-to-read properties live here;
/// the photo count and cover are loaded lazily as `AlbumDetails`.
struct AlbumInfo: Identifiable {
    let id: String
    let title: String
    let collection: PHAssetCollection
}

/// The slower-to-compute facts about an album, loaded per row and cached by `PhotoLibraryService`.
struct AlbumDetails {
    let photoCount: Int
    let keyAsset: PHAsset?
}

/// A folder of albums as the user arranged it in the Photos app. Folders can nest.
struct AlbumFolder: Identifiable, Hashable {
    let id: String
    let title: String
    let children: [AlbumNode]

    /// Every album in this folder, including those in subfolders.
    var allAlbums: [AlbumInfo] { children.flatMap(\.allAlbums) }

    static func == (lhs: AlbumFolder, rhs: AlbumFolder) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// One entry in the album picker: either an album or a folder of albums.
enum AlbumNode: Identifiable {
    case album(AlbumInfo)
    case folder(AlbumFolder)

    var id: String {
        switch self {
        case .album(let album): album.id
        case .folder(let folder): folder.id
        }
    }

    var allAlbums: [AlbumInfo] {
        switch self {
        case .album(let album): [album]
        case .folder(let folder): folder.allAlbums
        }
    }
}

/// The albums offered in the picker, grouped the way the Photos app shows them.
struct AlbumLibrary {
    /// The user's albums and folders, in the order they arranged them in Photos.
    var myAlbums: [AlbumNode] = []

    var isEmpty: Bool { myAlbums.isEmpty }
    var allAlbums: [AlbumInfo] { myAlbums.flatMap(\.allAlbums) }
}
