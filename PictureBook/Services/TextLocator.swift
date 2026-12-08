import CoreGraphics
import Foundation
import Vision

/// A selection the reader asked to translate, before the translation arrives.
struct TranslationDraft: Identifiable, Equatable {
    let id = UUID()
    let assetID: String
    /// The selected text's first line, as fractions of the full photo (top-left origin).
    let rect: CGRect
    let text: String
}

/// Finds where a piece of selected text is on a photo.
///
/// Live Text tells the app what text is selected but not where it is, so this recognizes the
/// photo's text with Vision and matches the selection's first line against it.
enum TextLocator {
    /// The box around the first line of `text` in `image`, as fractions of the image (top-left
    /// origin). If the words appear more than once, picks the copy nearest `point` (also fractions).
    @concurrent
    static func locate(_ text: String, in image: CGImage, near point: CGPoint?) async -> CGRect? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.automaticallyDetectsLanguage = true
        do {
            try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
        } catch {
            return nil
        }

        // Match on the selection's first line, ignoring differences in spacing.
        guard let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init).map(collapsingSpaces),
              !firstLine.isEmpty else { return nil }

        var matches: [CGRect] = []
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let line = candidate.string
            var lineMatches = ranges(of: firstLine, in: line, options: [])
            if lineMatches.isEmpty { lineMatches = ranges(of: firstLine, in: line, options: [.caseInsensitive]) }
            if lineMatches.isEmpty, collapsingSpaces(line).count >= 3, firstLine.contains(collapsingSpaces(line)) {
                // The selection's first line runs across this whole recognized line.
                lineMatches = [line.startIndex..<line.endIndex]
            }
            for range in lineMatches {
                guard let box = try? candidate.boundingBox(for: range)?.boundingBox else { continue }
                // Vision uses a bottom-left origin; flip to top-left.
                matches.append(CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height))
            }
        }
        guard let point else { return matches.first }
        return matches.min { distance($0, point) < distance($1, point) }
    }

    private static func collapsingSpaces(_ string: String) -> String {
        string.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func ranges(of target: String, in line: String, options: String.CompareOptions) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = []
        var searchStart = line.startIndex
        while searchStart < line.endIndex,
              let range = line.range(of: target, options: options, range: searchStart..<line.endIndex) {
            found.append(range)
            searchStart = range.upperBound
        }
        return found
    }

    private static func distance(_ rect: CGRect, _ point: CGPoint) -> CGFloat {
        hypot(rect.midX - point.x, rect.midY - point.y)
    }
}
