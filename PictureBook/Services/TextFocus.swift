import CoreGraphics
import Foundation
import Vision

/// "Focus on Text": shows just the text area of a photographed page, leaving out the hands
/// holding the book, the background, and the page edges.
///
/// People hold books by the margins, so the block of text is almost always free of fingers.
/// The photo's left and right sides are cropped to that block (plus a small border); its full
/// height is kept. Anything left in the side margins
/// that doesn't look like paper (the tip of a thumb, say) is painted over with the paper's color.
/// Text is never touched. Photos with little text (a full-page illustration) are left as they are.
enum TextFocus {
    /// Where the text is in a photo. Stored as fractions of the image size (top-left origin),
    /// so one analysis works at any resolution.
    struct Analysis: Codable, Sendable {
        /// The area to show.
        var crop: CGRect
        /// The detected lines of text.
        var lines: [CGRect]
    }

    /// Border kept beside the text block, as a fraction of the image width.
    static let border = 0.015
    /// The most the text area's sides bend inward at the middle (for warped pages), as a
    /// fraction of the focused image's width.
    static let maximumBend = 0.05
    /// Fewer lines than this, and the photo isn't treated as a page of text.
    static let minimumLines = 5
    /// The text block must cover at least this fraction of the photo.
    static let minimumTextArea = 0.1

    // MARK: Analysis

    /// Longest side of the copy that's analyzed. A fixed size gives the same answer however large
    /// the image being displayed is (detail at higher resolutions, such as skin creases, can be
    /// mistaken for text), and keeps analysis fast.
    static let analysisSize = 1600

    /// Finds the block of text in a photo, or returns `nil` if there isn't enough text to focus on.
    ///
    /// Uses Vision's text *detection* (not recognition): it only needs to know where text is,
    /// works for any script, and takes a few hundredths of a second.
    static func analyze(_ image: CGImage) -> Analysis? {
        let request = VNDetectTextRectanglesRequest()
        do {
            try VNImageRequestHandler(cgImage: downscaled(image, longestSide: analysisSize), orientation: .up).perform([request])
        } catch {
            return nil
        }
        // Vision uses a bottom-left origin; flip to top-left like the rest of UIKit.
        var lines = (request.results ?? []).map { observation in
            let box = observation.boundingBox
            return CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
        }
        guard lines.count >= minimumLines else { return nil }

        // Ignore anything much taller than a typical line: shapes in a picture, not text.
        let heights = lines.map(\.height).sorted()
        let typicalHeight = heights[heights.count / 2]
        lines.removeAll { $0.height > typicalHeight * 3 }

        // Real lines of text set the block's extent. Short boxes (a page number, a lone word, or
        // something mistaken for text, like creases on a thumb) only count if they're within or
        // right beside it, so a stray detection out in the margin can't widen the crop.
        let longLines = lines.filter { $0.width >= $0.height * 4 }
        guard longLines.count >= minimumLines, let firstLong = longLines.first else { return nil }
        let core = longLines.dropFirst().reduce(firstLong) { $0.union($1) }.insetBy(dx: -0.03, dy: -0.03)
        lines.removeAll { $0.width < $0.height * 4 && !core.contains($0) }
        guard let first = lines.first else { return nil }

        let block = lines.dropFirst().reduce(first) { $0.union($1) }
        guard block.width * block.height >= minimumTextArea else { return nil }

        // Crop the sides only, keeping the photo's full height: hands come in from the sides,
        // and the top and bottom of the page stay as photographed.
        let left = max(0, block.minX - border), right = min(1, block.maxX + border)
        let crop = CGRect(x: left, y: 0, width: right - left, height: 1)
        return Analysis(crop: crop, lines: lines)
    }

    // MARK: Rendering

    /// Just the crop, without cleaning the margins. Cheap enough for quick preview images.
    static func crop(_ image: CGImage, to analysis: Analysis) -> CGImage? {
        image.cropping(to: pixelRect(analysis.crop, in: image))
    }

    /// The focused page: sides cropped to the text, with fingers in the side margins painted over.
    static func render(_ image: CGImage, with analysis: Analysis) -> CGImage? {
        let cropRect = pixelRect(analysis.crop, in: image)
        guard let cropped = image.cropping(to: cropRect) else { return nil }
        let width = cropped.width, height = cropped.height
        guard width > 16, height > 16,
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ),
              let data = context.data
        else { return cropped }
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))

        // Text lines in the cropped image's pixels.
        let scaleX = Double(image.width), scaleY = Double(image.height)
        let lines = analysis.lines.map { line in
            CGRect(x: line.minX * scaleX - Double(cropRect.minX), y: line.minY * scaleY - Double(cropRect.minY),
                   width: line.width * scaleX, height: line.height * scaleY)
        }
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        cleanMargins(pixels, width: width, height: height, lines: lines)
        return context.makeImage() ?? cropped
    }

    /// A copy no larger than `longestSide` on its long side (or the image itself if already smaller).
    private static func downscaled(_ image: CGImage, longestSide: Int) -> CGImage {
        let scale = Double(longestSide) / Double(max(image.width, image.height))
        guard scale < 1 else { return image }
        let width = Int(Double(image.width) * scale), height = Int(Double(image.height) * scale)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    private static func pixelRect(_ unit: CGRect, in image: CGImage) -> CGRect {
        let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        return CGRect(x: unit.minX * full.width, y: unit.minY * full.height,
                      width: unit.width * full.width, height: unit.height * full.height).integral.intersection(full)
    }


    // MARK: Margin cleanup

    /// Paints over fingers in the strips between each side edge and the text.
    ///
    /// The strips stop at the sides of the text area: the text block, with its sides bent in at
    /// the middle to follow a warped page. A thumb that reaches into the text area is painted out
    /// only up to its edge; the part inside is left as photographed, so nothing within the text
    /// area (letters, pictures) is ever covered.
    private static func cleanMargins(_ pixels: UnsafeMutablePointer<UInt8>, width: Int, height: Int, lines: [CGRect]) {
        guard let first = lines.first else { return }
        let lineHeight = lines.map(\.height).sorted()[lines.count / 2]
        let padding = max(3, Int(lineHeight * 0.3))
        let stripWidth = Int(Double(width) * 0.08)
        guard stripWidth >= 4, height >= 4 else { return }
        let block = lines.dropFirst().reduce(first) { $0.union($1) }

        // The text area: the block, but with each side bent inward at the middle, since warped
        // pages bow the text toward the fold halfway down. Each side runs straight from its top
        // corner to a middle point and on to its bottom corner. The middle point moves in as far
        // as the text allows (every line stays inside), up to `maximumBend` of the width.
        let midY = block.midY, halfHeight = max(1, block.height / 2)
        /// How much of the bend applies at row `y`: all of it halfway down, none at the top and bottom.
        func bendShare(_ y: Double) -> Double { max(0, 1 - abs(y - midY) / halfHeight) }
        var leftBend = Double(width) * maximumBend, rightBend = leftBend
        for line in lines {
            // The line's row nearest the middle, where the bent side comes closest to it.
            let share = bendShare(min(max(midY, line.minY), line.maxY))
            guard share > 0 else { continue }
            leftBend = min(leftBend, (line.minX - block.minX) / share)
            rightBend = min(rightBend, (block.maxX - line.maxX) / share)
        }

        // How far the strips reach in from the edges: up to the sides of the text area.
        let leftReach = (0..<height).map { y in
            min(stripWidth, max(0, Int(block.minX + leftBend * bendShare(Double(y)))))
        }
        let rightReach = (0..<height).map { y in
            max(width - stripWidth, min(width, Int((block.maxX - rightBend * bendShare(Double(y))).rounded(.up))))
        }

        let canvas = Canvas(pixels: pixels, width: width, height: height)
        cleanStrip(canvas, leftSide: true, reach: leftReach, stripWidth: stripWidth, padding: padding)
        cleanStrip(canvas, leftSide: false, reach: rightReach, stripWidth: stripWidth, padding: padding)
    }

    private struct Canvas {
        let pixels: UnsafeMutablePointer<UInt8>
        let width: Int
        let height: Int
    }

    /// Cleans one side. Works on a grid `stripWidth` columns wide whose column 0 is the photo's
    /// outer edge on that side.
    ///
    /// A finger is found as pixels that (1) lie between the edge and the text block, (2) are clearly
    /// redder than the paper, (3) aren't part of anything with crisp edges, and (4) connect to the
    /// photo's edge through pixels that also qualify. Fingers pass all four; letters (sharp), page
    /// shadows and gray boxes (not redder than paper), and marks within the margin (not connected
    /// to the edge) don't. Painting fades in through a soft mask, so there's no hard edge, except
    /// at the text block's side, where it stops sharply.
    private static func cleanStrip(_ canvas: Canvas, leftSide: Bool, reach: [Int], stripWidth: Int, padding: Int) {
        let pixels = canvas.pixels, width = canvas.width, height = canvas.height
        // A few columns beyond the strip, for carrying the finger mask past the text block's side.
        let columns = min(width / 2, stripWidth + max(2, padding) + 1)
        /// The photo column for grid column `c`.
        func photoX(_ c: Int) -> Int { leftSide ? c : width - 1 - c }
        /// Whether grid cell (c, y) lies between the edge and the row's text.
        func isMargin(_ c: Int, _ y: Int) -> Bool { leftSide ? c < reach[y] : width - 1 - c >= reach[y] }

        // The paper's color on this side, in horizontal bands (pages are shaded unevenly).
        // Sampled from just inside the text area, between the lines, where fingers never are.
        let bandCount = 8
        let sampleWidth = Int(Double(width) * 0.2)
        let sampleColumns = leftSide
            ? stripWidth..<min(width, stripWidth + sampleWidth)
            : max(0, width - stripWidth - sampleWidth)..<(width - stripWidth)
        var bands = [(r: Double, g: Double, b: Double)?](repeating: nil, count: bandCount)
        for band in 0..<bandCount {
            // A brightness histogram (with color sums) instead of sorting every sample.
            var counts = [Int](repeating: 0, count: 256)
            var sums = [(r: Double, g: Double, b: Double)](repeating: (0, 0, 0), count: 256)
            var total = 0
            for y in stride(from: band * height / bandCount, to: (band + 1) * height / bandCount, by: 2) {
                for x in stride(from: sampleColumns.lowerBound, to: sampleColumns.upperBound, by: 2) {
                    let i = (y * width + x) * 4
                    let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2])
                    let luma = (299 * r + 587 * g + 114 * b) / 1000
                    counts[luma] += 1
                    sums[luma].r += Double(r)
                    sums[luma].g += Double(g)
                    sums[luma].b += Double(b)
                    total += 1
                }
            }
            guard total >= 20 else { continue }
            // Paper is the bright majority between dark text: average the 60th–90th percentile
            // by brightness, which skips the text and any glare.
            let low = total * 6 / 10, high = total * 9 / 10
            var seen = 0, n = 0.0, color = (r: 0.0, g: 0.0, b: 0.0)
            for level in 0..<256 where counts[level] > 0 {
                let start = seen
                seen += counts[level]
                let overlap = min(seen, high) - max(start, low)
                guard overlap > 0 else { continue }
                let share = Double(overlap) / Double(counts[level])
                n += Double(overlap)
                color.r += sums[level].r * share
                color.g += sums[level].g * share
                color.b += sums[level].b * share
            }
            if n > 0 { bands[band] = (color.r / n, color.g / n, color.b / n) }
        }
        // Bands without enough samples borrow from the nearest band that has them.
        let known = bands.enumerated().compactMap { index, color in color.map { (index, $0) } }
        guard !known.isEmpty else { return }
        let paperBands = bands.indices.map { i in
            bands[i] ?? known.min { abs($0.0 - i) < abs($1.0 - i) }!.1
        }
        /// Paper color at row `y`, blended smoothly between band centers.
        func paper(at y: Int) -> (r: Double, g: Double, b: Double) {
            let position = (Double(y) / Double(height)) * Double(bandCount) - 0.5
            let lower = max(0, min(bandCount - 1, Int(position.rounded(.down))))
            let upper = min(bandCount - 1, lower + 1)
            let t = max(0, min(1, position - Double(lower)))
            let a = paperBands[lower], b = paperBands[upper]
            return (a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t)
        }

        func luma(_ x: Int, _ y: Int) -> Int {
            let i = (y * width + x) * 4
            return (299 * Int(pixels[i]) + 587 * Int(pixels[i + 1]) + 114 * Int(pixels[i + 2])) / 1000
        }

        // (3) Protect anything with crisp edges: printed letters (including any the text detector
        // missed) have sharp outlines, while a finger this close to the camera is soft and blurred.
        let sharpness = 60
        var edges = [Float](repeating: 0, count: columns * height)
        for y in 1..<(height - 1) {
            for c in 0..<columns where isMargin(c, y) {
                let x = photoX(c)
                guard x > 0, x < width - 1 else { continue }
                let gradient = max(abs(luma(x + 1, y) - luma(x - 1, y)), abs(luma(x, y + 1) - luma(x, y - 1)))
                if gradient > sharpness { edges[y * columns + c] = 1 }
            }
        }
        let nearEdge = windowSums(edges, width: columns, height: height, radius: 2)

        // (2) Clearly redder than the paper. Hue, not brightness, tells a finger apart: page
        // shadows are just darker paper, and gray boxes or dark marks are no redder than it.
        // In a sample photo under warm light, thumbs measured 0.22–0.30 on this scale and paper
        // 0.05–0.07 (0.13 at its warmest).
        func redness(_ r: Double, _ g: Double, _ b: Double) -> Double { (r - b) / max(1, r + g + b) }
        let rednessMargin = 0.10
        var candidate = [Bool](repeating: false, count: columns * height)
        for y in 0..<height {
            let color = paper(at: y)
            let limit = redness(color.r, color.g, color.b) + rednessMargin
            for c in 0..<columns where isMargin(c, y) && nearEdge[y * columns + c] < 0.5 {
                let i = (y * width + photoX(c)) * 4
                candidate[y * columns + c] = redness(Double(pixels[i]), Double(pixels[i + 1]), Double(pixels[i + 2])) > limit
            }
        }

        // (4) Connected to the photo's edge (grid column 0): a finger always enters from the edge.
        var mask = [Float](repeating: 0, count: columns * height)
        var stack = (0..<height).map { $0 * columns }.filter { candidate[$0] }
        var marked = 0
        while let p = stack.popLast() {
            guard candidate[p], mask[p] == 0 else { continue }
            mask[p] = 1
            marked += 1
            let c = p % columns, y = p / columns
            if c > 0 { stack.append(p - 1) }
            if c < columns - 1 { stack.append(p + 1) }
            if y > 0 { stack.append(p - columns) }
            if y < height - 1 { stack.append(p + columns) }
        }
        guard marked > 0 else { return }

        // Where a finger reaches the text block's side, carry the mask on past it, so the
        // feathering below doesn't fade out just before the block: the finger is painted out
        // fully right up to the block's edge (painting itself still stops there).
        let radius = max(2, padding)
        for y in 0..<height {
            let limit = leftSide ? reach[y] : width - reach[y] // Margin cells in this row.
            guard limit > 0, limit < columns,
                  (max(0, limit - radius)..<limit).contains(where: { mask[y * columns + $0] == 1 })
            else { continue }
            for c in limit..<min(columns, limit + radius + 1) { mask[y * columns + c] = 1 }
        }

        // Grow the mask a little (to cover the finger's soft edges), then feather it.
        let grown = windowSums(mask, width: columns, height: height, radius: radius).map { $0 > 0.5 ? Float(1) : 0 }
        let feathered = windowSums(grown, width: columns, height: height, radius: radius)
        func windowCount(_ i: Int, _ n: Int) -> Float { Float(min(i + radius, n - 1) - max(i - radius, 0) + 1) }

        for y in 0..<height {
            let color = paper(at: y)
            let rows = windowCount(y, height)
            // Crisp details on the finger (a nail's rim, its outline) are painted too: only the
            // margin outside the text block is touched, so no text is at risk.
            for c in 0..<columns where isMargin(c, y) {
                let alpha = Double(feathered[y * columns + c] / (rows * windowCount(c, columns)))
                guard alpha > 0.001 else { continue }
                let i = (y * width + photoX(c)) * 4
                pixels[i] = UInt8(Double(pixels[i]) * (1 - alpha) + color.r * alpha)
                pixels[i + 1] = UInt8(Double(pixels[i + 1]) * (1 - alpha) + color.g * alpha)
                pixels[i + 2] = UInt8(Double(pixels[i + 2]) * (1 - alpha) + color.b * alpha)
            }
        }
    }

    /// The sum over each cell's (2·radius+1)² neighborhood, clipped at the grid's edges.
    /// Uses running sums, so the cost doesn't grow with the radius.
    private static func windowSums(_ values: [Float], width: Int, height: Int, radius: Int) -> [Float] {
        var horizontal = [Float](repeating: 0, count: values.count)
        var output = [Float](repeating: 0, count: values.count)
        values.withUnsafeBufferPointer { input in
            horizontal.withUnsafeMutableBufferPointer { across in
                for y in 0..<height {
                    let row = y * width
                    var sum: Float = 0
                    for x in 0..<min(radius, width) { sum += input[row + x] }
                    for x in 0..<width {
                        if x + radius < width { sum += input[row + x + radius] }
                        if x - radius - 1 >= 0 { sum -= input[row + x - radius - 1] }
                        across[row + x] = sum
                    }
                }
            }
        }
        horizontal.withUnsafeBufferPointer { across in
            output.withUnsafeMutableBufferPointer { result in
                for x in 0..<width {
                    var sum: Float = 0
                    for y in 0..<min(radius, height) { sum += across[y * width + x] }
                    for y in 0..<height {
                        if y + radius < height { sum += across[(y + radius) * width + x] }
                        if y - radius - 1 >= 0 { sum -= across[(y - radius - 1) * width + x] }
                        result[y * width + x] = sum
                    }
                }
            }
        }
        return output
    }
}
