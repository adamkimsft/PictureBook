import UIKit

/// Recognizes photos of an open book (two pages side by side), so a cover can show just the left page.
enum SpreadDetector {
    /// If `image` looks like a two-page spread, returns where the gutter between the pages is,
    /// as a fraction (0–1) of the image's width. Returns `nil` for anything else.
    ///
    /// A spread is landscape, roughly two pages wide, and has a narrow vertical band near the
    /// middle that's darker than the strips just beside it (the gutter's shadow), running down
    /// the whole image. Requiring a narrow line, consistent from top to bottom, is what keeps
    /// ordinary landscape photos (a dark tree in the middle of a scene, say) from counting.
    ///
    /// The comparison is local, not against the pages as a whole, because pages full of text
    /// can average darker than a soft gutter shadow.
    static func gutterPosition(in image: CGImage) -> Double? {
        let aspect = Double(image.width) / Double(image.height)
        guard (1.15...2.1).contains(aspect) else { return nil }

        // Work on a small grayscale copy: plenty for finding a gutter, and fast.
        let width = 192
        let height = max(48, Int((Double(width) / aspect).rounded()))
        guard let gray = grayscalePixels(of: image, width: width, height: height) else { return nil }

        // Column brightness in horizontal bands (top to bottom), ignoring the outer 10% where a
        // photographed book often shows the table behind it. Averaging within a band smooths
        // out lines of text, which run horizontally and darken neighboring columns alike.
        let top = Int(Double(height) * 0.1), bottom = Int(Double(height) * 0.9)
        let bandCount = 4
        let bands: [[Double]] = (0..<bandCount).map { band in
            let rows = (top + (bottom - top) * band / bandCount)..<(top + (bottom - top) * (band + 1) / bandCount)
            var columns = [Double](repeating: 0, count: width)
            for y in rows {
                for x in 0..<width { columns[x] += Double(gray[y * width + x]) }
            }
            return columns.map { $0 / Double(max(rows.count, 1)) }
        }
        let overall = (0..<width).map { x in bands.map { $0[x] }.reduce(0, +) / Double(bandCount) }

        // The gutter: the column in the middle fifth that stands out most from its surroundings.
        let middle = Int(Double(width) * 0.4)...Int(Double(width) * 0.6)
        guard let (strongest, contrast) = middle.map({ ($0, localContrast(overall, at: $0)) }).max(by: { $0.1 < $1.1 })
        else { return nil }
        let threshold = max(8, surroundingBrightness(of: strongest, in: overall) * 0.06)
        guard contrast >= threshold else { return nil }
        // Settle on the darkest point of the shadow, so the crop lands on the fold itself.
        let nearby = max(0, strongest - nearOffset)...min(width - 1, strongest + nearOffset)
        let gutter = nearby.min(by: { overall[$0] < overall[$1] }) ?? strongest

        // It must run down the image: in nearly every band, the same column stands out.
        let consistentBands = bands.filter { band in
            guard let (bandGutter, bandContrast) = middle.map({ ($0, localContrast(band, at: $0)) }).max(by: { $0.1 < $1.1 })
            else { return false }
            return abs(bandGutter - gutter) <= 3 && bandContrast >= threshold / 2
        }
        guard consistentBands.count >= bandCount - 1 else { return nil }

        return (Double(gutter) + 0.5) / Double(width)
    }

    /// The strips beside a column, from 1% to 6% of the image width away on each side.
    private static let nearOffset = 2, farOffset = 12

    /// How much darker column `x` is than the brightest point on each side of it nearby.
    /// Using the brightest point finds the blank paper beside a real gutter, rather than
    /// averaging in lines of text.
    private static func localContrast(_ columns: [Double], at x: Int) -> Double {
        neighborhood(of: x, in: columns).map { min($0.left, $0.right) - columns[x] } ?? 0
    }

    /// Brightness of the surroundings, used to scale the contrast threshold.
    private static func surroundingBrightness(of x: Int, in columns: [Double]) -> Double {
        neighborhood(of: x, in: columns).map { ($0.left + $0.right) / 2 } ?? 0
    }

    private static func neighborhood(of x: Int, in columns: [Double]) -> (left: Double, right: Double)? {
        guard x - farOffset >= 0, x + farOffset < columns.count else { return nil }
        let left = columns[(x - farOffset)...(x - nearOffset)].max() ?? 0
        let right = columns[(x + nearOffset)...(x + farOffset)].max() ?? 0
        return (left, right)
    }

    private static func grayscalePixels(of image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? pixels : nil
    }
}

extension UIImage {
    /// The left page of a two-page spread, or the image unchanged if it isn't one.
    func leftPageIfSpread() -> UIImage {
        // Cropping works on the raw pixels, so only handle images that are already upright.
        guard imageOrientation == .up, let cgImage, cgImage.width >= 48,
              let gutter = SpreadDetector.gutterPosition(in: cgImage) else { return self }
        let crop = CGRect(x: 0, y: 0, width: Int(Double(cgImage.width) * gutter), height: cgImage.height)
        guard let left = cgImage.cropping(to: crop) else { return self }
        return UIImage(cgImage: left, scale: scale, orientation: .up)
    }
}
