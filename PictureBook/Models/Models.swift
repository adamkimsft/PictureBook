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

/// An album as listed in the album picker.
struct AlbumInfo: Identifiable {
    let id: String
    let title: String
    let photoCount: Int
    let keyAsset: PHAsset?
    let isSmartAlbum: Bool
}
