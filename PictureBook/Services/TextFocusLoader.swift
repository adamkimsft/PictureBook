import UIKit
import Photos

/// Applies "Focus on Text" (`TextFocus`) to page images.
///
/// Each photo's text analysis is worked out once and kept in memory and in the Caches folder,
/// keyed by the photo and its last edit, so it's redone only if the photo is edited. Only the
/// analysis is stored; the photos in the library are never changed.
final class TextFocusLoader: @unchecked Sendable {
    static let shared = TextFocusLoader()

    /// A stored result. `analysis == nil` means the photo was checked and isn't a page of text.
    private struct Entry: Codable {
        let analysis: TextFocus.Analysis?
    }

    private let lock = NSLock()
    private var memory: [String: Entry] = [:]
    private let directory: URL
    /// Finished images, so turning back to a page doesn't redo the work. Kept in memory only;
    /// the system empties it when memory runs low.
    private let renderedImages: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 120 * 1024 * 1024 // bytes
        return cache
    }()

    private init() {
        directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "TextFocus", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    // MARK: Images

    /// The page image to show: sides cropped to the text, with fingers in the side margins painted out.
    /// Returns `image` unchanged if the photo isn't mostly text. Runs off the main thread.
    @concurrent
    func focusedImage(_ image: UIImage, for asset: PHAsset) async -> UIImage {
        // Cropping works on raw pixels, so only handle images that are already upright.
        guard image.imageOrientation == .up, let cgImage = image.cgImage else { return image }
        let renderedKey = "\(key(for: asset))|\(cgImage.width)x\(cgImage.height)" as NSString
        if let rendered = renderedImages.object(forKey: renderedKey) { return rendered }
        let analysis: TextFocus.Analysis?
        if let known = lookUp(asset) {
            analysis = known.analysis
        } else {
            let start = Date.now
            analysis = TextFocus.analyze(cgImage)
            store(Entry(analysis: analysis), for: asset)
            let milliseconds = Int(Date.now.timeIntervalSince(start) * 1000)
            if let analysis {
                AppLog.log("Focus on Text: found \(analysis.lines.count) lines of text, showing the middle \(Int(analysis.crop.width * 100))% of the photo's width (\(milliseconds) ms)")
            } else {
                AppLog.log("Focus on Text: not enough text in a photo, showing it unchanged (\(milliseconds) ms)")
            }
        }
        guard let analysis, !Task.isCancelled, let rendered = TextFocus.render(cgImage, with: analysis) else { return image }
        let focused = UIImage(cgImage: rendered, scale: image.scale, orientation: .up)
        renderedImages.setObject(focused, forKey: renderedKey, cost: rendered.bytesPerRow * rendered.height)
        return focused
    }

    /// A book cover: the Focus on Text version of the photo, then just its left page if the
    /// photo is a two-page spread (otherwise the whole page). Runs off the main thread.
    @concurrent
    func coverImage(_ image: UIImage, for asset: PHAsset) async -> UIImage {
        guard image.imageOrientation == .up, let cgImage = image.cgImage else { return image }
        // Find the fold on the original photo: once its sides are cropped it's no longer
        // two pages wide, so it wouldn't be recognized as a spread.
        let gutter = SpreadDetector.gutterPosition(in: cgImage)
        let focused = await focusedImage(image, for: asset)
        guard var gutter, let focusedImage = focused.cgImage else { return focused }

        // Where the fold falls in the cropped image.
        if let crop = lookUp(asset)?.analysis?.crop, crop.width > 0 {
            gutter = (gutter - crop.minX) / crop.width
        }
        guard (0.2...0.8).contains(gutter),
              let left = focusedImage.cropping(to: CGRect(x: 0, y: 0, width: Int(Double(focusedImage.width) * gutter), height: focusedImage.height))
        else { return focused }
        return UIImage(cgImage: left, scale: focused.scale, orientation: .up)
    }

    /// The part of the photo shown with Focus on Text (fractions of the full photo), if known.
    func focusCrop(for asset: PHAsset) -> CGRect? {
        lookUp(asset)?.analysis?.crop
    }

    /// Whether a photo already has a saved analysis, so a small image is enough to show it focused.
    func hasAnalysis(for asset: PHAsset) -> Bool {
        lookUp(asset) != nil
    }

    /// A quick stand-in while the full result is prepared: cropped only, no margin cleanup.
    /// `nil` if the photo hasn't been analyzed yet, so the caller can wait rather than show
    /// an uncropped image that would jump when the focused one arrives.
    func quickFocusedImage(_ image: UIImage, for asset: PHAsset) -> UIImage? {
        guard let known = lookUp(asset) else { return nil }
        guard let analysis = known.analysis, image.imageOrientation == .up, let cgImage = image.cgImage,
              let cropped = TextFocus.crop(cgImage, to: analysis) else { return image }
        return UIImage(cgImage: cropped, scale: image.scale, orientation: .up)
    }

    /// The pixel size the photo will have once focused, if that's known yet; otherwise its full size.
    func focusedPixelSize(of asset: PHAsset) -> CGSize {
        let full = CGSize(width: asset.pixelWidth, height: asset.pixelHeight)
        guard let crop = lookUp(asset)?.analysis?.crop else { return full }
        return CGSize(width: full.width * crop.width, height: full.height * crop.height)
    }

    // MARK: Cache

    private func key(for asset: PHAsset) -> String {
        "\(Self.analysisVersion)|\(asset.localIdentifier)|\(asset.modificationDate?.timeIntervalSince1970 ?? 0)"
    }

    /// Bump when `TextFocus.analyze` changes what it produces, so saved results are redone.
    /// (2: crops the sides only, keeping the full height.)
    private static let analysisVersion = 2

    private func fileURL(for key: String) -> URL {
        // Local identifiers contain "/", so make a safe file name.
        let name = key.map { $0.isLetter || $0.isNumber ? String($0) : "_" }.joined()
        return directory.appending(path: name + ".json")
    }

    private func lookUp(_ asset: PHAsset) -> Entry? {
        let key = key(for: asset)
        lock.lock()
        let cached = memory[key]
        lock.unlock()
        if let cached { return cached }
        guard let data = try? Data(contentsOf: fileURL(for: key)),
              let entry = try? JSONDecoder().decode(Entry.self, from: data) else { return nil }
        lock.lock()
        memory[key] = entry
        lock.unlock()
        return entry
    }

    private func store(_ entry: Entry, for asset: PHAsset) {
        let key = key(for: asset)
        lock.lock()
        memory[key] = entry
        lock.unlock()
        if let data = try? JSONEncoder().encode(entry) {
            try? data.write(to: fileURL(for: key), options: .atomic)
        }
    }
}
