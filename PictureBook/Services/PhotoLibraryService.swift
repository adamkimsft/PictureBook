import Photos
import UIKit
import Observation

/// Wraps PhotoKit: authorization, album discovery, asset fetching, thumbnails and change notifications.
@MainActor
@Observable
final class PhotoLibraryService: NSObject, PHPhotoLibraryChangeObserver {
    private(set) var authorization: PHAuthorizationStatus = .notDetermined
    /// Incremented every time the photo library changes. Views observe this to refresh.
    private(set) var changeCount = 0

    @ObservationIgnored private(set) var lastChange: PHChange?
    @ObservationIgnored private var isObserving = false
    @ObservationIgnored let imageManager = PHCachingImageManager()
    /// Photo counts and covers for albums shown in the picker, keyed by album ID.
    /// Kept for the life of the app; entries are dropped when their album changes.
    @ObservationIgnored private var albumDetailsCache: [String: CachedAlbumDetails] = [:]

    override init() {
        super.init()
        authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        startObservingIfPossible()
    }

    var hasAccess: Bool {
        authorization == .authorized || authorization == .limited
    }

    // MARK: Authorization

    func requestAccess() async {
        authorization = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        startObservingIfPossible()
    }

    func refreshAuthorization() {
        authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        startObservingIfPossible()
    }

    private func startObservingIfPossible() {
        // Registering before authorization can trigger the permission prompt, so wait.
        guard hasAccess, !isObserving else { return }
        PHPhotoLibrary.shared().register(self)
        isObserving = true
    }

    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor in
            // Forget cached details only for albums whose photos or metadata changed.
            self.albumDetailsCache = self.albumDetailsCache.filter { _, entry in
                changeInstance.changeDetails(for: entry.assets) == nil
                    && changeInstance.changeDetails(for: entry.collection) == nil
            }
            self.lastChange = changeInstance
            self.changeCount &+= 1
        }
    }

    // MARK: Albums

    /// The albums the user can turn into books, organized like the Photos app: their own albums
    /// and folders in the order they arranged them. Smart albums and shared albums are excluded.
    /// Only reads the album/folder structure, which is fast; each row loads its own
    /// photo count and cover through `details(for:)` when it appears.
    @concurrent
    nonisolated func fetchAlbums() async -> AlbumLibrary {
        let start = Date.now
        var library = AlbumLibrary()
        library.myAlbums = nodes(in: PHCollection.fetchTopLevelUserCollections(with: nil))

        func folderCount(_ nodes: [AlbumNode]) -> Int {
            nodes.reduce(0) { count, node in
                guard case .folder(let folder) = node else { return count }
                return count + 1 + folderCount(folder.children)
            }
        }
        let elapsed = Date.now.timeIntervalSince(start).formatted(.number.precision(.fractionLength(2)))
        AppLog.log("""
            Choose Albums loaded in \(elapsed)s
            Folders: \(folderCount(library.myAlbums))
            Albums: \(library.allAlbums.count)
            """)
        return library
    }

    /// Walks a level of the user's album/folder hierarchy, recursing into folders.
    /// Folders without any albums are left out.
    private nonisolated func nodes(in collections: PHFetchResult<PHCollection>) -> [AlbumNode] {
        var nodes: [AlbumNode] = []
        collections.enumerateObjects { collection, _, _ in
            if let album = collection as? PHAssetCollection, album.assetCollectionType == .album,
               album.assetCollectionSubtype != .albumCloudShared {
                nodes.append(.album(self.albumInfo(for: album)))
            } else if let list = collection as? PHCollectionList, list.collectionListType == .folder {
                let children = self.nodes(in: PHCollection.fetchCollections(in: list, options: nil))
                if !children.isEmpty {
                    let folder = AlbumFolder(id: list.localIdentifier, title: list.localizedTitle ?? "Untitled Folder", children: children)
                    nodes.append(.folder(folder))
                }
            }
        }
        return nodes
    }

    private nonisolated func albumInfo(for collection: PHAssetCollection) -> AlbumInfo {
        AlbumInfo(id: collection.localIdentifier, title: collection.localizedTitle ?? "Untitled Album", collection: collection)
    }

    /// Details already loaded for an album, if any. Lets rows show cached values immediately.
    func cachedDetails(for albumID: String) -> AlbumDetails? {
        albumDetailsCache[albumID]?.details
    }

    /// An album's photo count and cover. Loaded off the main thread the first time,
    /// then served from the cache until the album changes.
    func details(for album: AlbumInfo) async -> AlbumDetails {
        if let cached = albumDetailsCache[album.id] { return cached.details }
        let changeCountAtStart = changeCount
        let entry = await loadDetails(for: album.collection)
        // If the library changed mid-load, the result may already be stale, so don't keep it.
        if changeCount == changeCountAtStart {
            albumDetailsCache[album.id] = entry
        }
        if entry.details.photoCount == 0 {
            AppLog.shared.add("Album without photos: \(album.title)")
        }
        return entry.details
    }

    @concurrent
    private nonisolated func loadDetails(for collection: PHAssetCollection) async -> CachedAlbumDetails {
        let assets = self.assets(in: collection)
        let keyAsset = assets.count > 0 ? coverAsset(in: collection, assets: assets) : nil
        return CachedAlbumDetails(
            details: AlbumDetails(photoCount: assets.count, keyAsset: keyAsset),
            assets: assets,
            collection: collection
        )
    }

    func collection(withID id: String) -> PHAssetCollection? {
        PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject
    }

    /// The photos in an album, in page order. User albums keep the order the user arranged;
    /// smart albums (which have no custom order) are sorted oldest to newest.
    nonisolated func assets(in collection: PHAssetCollection) -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        if collection.assetCollectionType == .smartAlbum {
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        }
        return PHAsset.fetchAssets(in: collection, options: options)
    }

    nonisolated func coverAsset(in collection: PHAssetCollection, assets: PHFetchResult<PHAsset>) -> PHAsset? {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        return PHAsset.fetchKeyAssets(in: collection, options: options)?.firstObject ?? assets.firstObject
    }

    // MARK: Images

    /// Thumbnail images for an asset, best last: a quick low-quality image first when one is
    /// available, then the full-quality one (which may need downloading from iCloud).
    /// Ending the stream's iteration cancels the request.
    func thumbnails(for asset: PHAsset, targetSize: CGSize) -> AsyncStream<UIImage> {
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        let manager = imageManager
        return AsyncStream { continuation in
            let requestID = manager.requestImage(for: asset, targetSize: targetSize, contentMode: .aspectFill, options: options) { image, info in
                if let image { continuation.yield(image) }
                // The final callback is the one not marked degraded (including failures and cancellation).
                let isDegraded = info?[PHImageResultIsDegradedKey] as? Bool ?? false
                if !isDegraded { continuation.finish() }
            }
            continuation.onTermination = { _ in manager.cancelImageRequest(requestID) }
        }
    }
}

/// A cache entry for `AlbumDetails`, holding the fetch result and collection
/// so photo library changes can be matched to the albums they affect.
private struct CachedAlbumDetails {
    let details: AlbumDetails
    let assets: PHFetchResult<PHAsset>
    let collection: PHAssetCollection
}

/// A snapshot of one album's photos, used as the pages of an open book.
@MainActor
final class BookContent {
    let collection: PHAssetCollection
    let assets: PHFetchResult<PHAsset>

    init(collection: PHAssetCollection, assets: PHFetchResult<PHAsset>) {
        self.collection = collection
        self.assets = assets
    }

    var count: Int { assets.count }
    var title: String { collection.localizedTitle ?? "Untitled Album" }

    func asset(at index: Int) -> PHAsset? {
        guard index >= 0, index < assets.count else { return nil }
        return assets.object(at: index)
    }

    func assetID(at index: Int) -> String? {
        asset(at: index)?.localIdentifier
    }

    func index(ofAssetID id: String) -> Int? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        let index = assets.index(of: asset)
        return index == NSNotFound ? nil : index
    }
}
