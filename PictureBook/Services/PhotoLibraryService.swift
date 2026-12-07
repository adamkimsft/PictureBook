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
            self.lastChange = changeInstance
            self.changeCount &+= 1
        }
    }

    // MARK: Albums

    /// The albums the user can turn into books: their own albums plus a few useful smart albums.
    /// Runs on a background thread: counting the photos in every album hits the Photos
    /// database once or twice per album, which is too slow for the main thread.
    @concurrent
    nonisolated func fetchAlbums() async -> [AlbumInfo] {
        var albums: [AlbumInfo] = []

        let userAlbums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        userAlbums.enumerateObjects { collection, _, _ in
            if let info = self.albumInfo(for: collection, isSmart: false) { albums.append(info) }
        }
        albums.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }

        let smartSubtypes: [PHAssetCollectionSubtype] = [
            .smartAlbumUserLibrary, .smartAlbumFavorites, .smartAlbumRecentlyAdded,
            .smartAlbumSelfPortraits, .smartAlbumPanoramas, .smartAlbumScreenshots,
        ]
        for subtype in smartSubtypes {
            let result = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: subtype, options: nil)
            result.enumerateObjects { collection, _, _ in
                if let info = self.albumInfo(for: collection, isSmart: true) { albums.append(info) }
            }
        }
        return albums
    }

    private nonisolated func albumInfo(for collection: PHAssetCollection, isSmart: Bool) -> AlbumInfo? {
        let assets = self.assets(in: collection)
        guard assets.count > 0 else { return nil }
        return AlbumInfo(
            id: collection.localIdentifier,
            title: collection.localizedTitle ?? "Untitled Album",
            photoCount: assets.count,
            keyAsset: coverAsset(in: collection, assets: assets),
            isSmartAlbum: isSmart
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

    func thumbnail(for asset: PHAsset, targetSize: CGSize) async -> UIImage? {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat // one callback only
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        return await withCheckedContinuation { continuation in
            imageManager.requestImage(for: asset, targetSize: targetSize, contentMode: .aspectFill, options: options) { image, _ in
                continuation.resume(returning: image)
            }
        }
    }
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
