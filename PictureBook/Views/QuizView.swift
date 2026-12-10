import Photos
import SwiftUI

/// Chooses which notes to quiz on.
///
/// Each note gets a weight: 30% from how close it is to the current page and 70% from how much
/// it needs practice (the share of its last 10 answers that were wrong; all of it if never asked).
/// Notes are then drawn at random in proportion to their weights, without repeats.
enum QuizPicker {
    static let questionCount = 10
    static let closenessWeight = 0.3
    static let needWeight = 0.7
    /// How many pages away a note is when its closeness has fallen to half.
    static let halfClosenessDistance = 10.0

    static func weight(of entry: NoteEntry, record: QuizRecord?, currentPage: Int) -> Double {
        let distance = entry.pages.map { abs($0 - currentPage) }.min() ?? 0
        let closeness = 1 / (1 + Double(distance) / halfClosenessDistance)
        let need = 1 - (record?.correctShare ?? 0)
        return closenessWeight * closeness + needWeight * need
    }

    static func pick(from entries: [NoteEntry], records: [String: QuizRecord], currentPage: Int,
                     count: Int = questionCount) -> [NoteEntry] {
        var pool = entries
            .filter { !(records[$0.id]?.excluded ?? false) }
            .map { (entry: $0, weight: weight(of: $0, record: records[$0.id], currentPage: currentPage)) }
        var picked: [NoteEntry] = []
        while picked.count < count, !pool.isEmpty {
            // Every weight is above zero (closeness never reaches zero), so each note has a chance.
            let total = pool.reduce(0) { $0 + $1.weight }
            var target = Double.random(in: 0..<total)
            var chosen = pool.count - 1
            for (index, item) in pool.enumerated() {
                target -= item.weight
                if target < 0 {
                    chosen = index
                    break
                }
            }
            picked.append(pool.remove(at: chosen).entry)
        }
        return picked
    }
}

/// Quizzes the reader on a book's notes: shows the text a note is attached to, and the note
/// when tapped. The reader then marks whether they knew it, or leaves the note out of quizzes
/// (for a note that isn't a translation).
struct QuizView: View {
    let bookID: String
    let content: BookContent
    /// The page being read, so notes near it are more likely to come up.
    let currentPage: Int

    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var questions: [NoteEntry] = []
    @State private var position = 0
    @State private var isRevealed = false
    @State private var answeredCount = 0
    @State private var correctCount = 0
    @State private var hasStarted = false

    var body: some View {
        NavigationStack {
            Group {
                if !hasStarted {
                    Color.clear
                } else if questions.isEmpty {
                    ContentUnavailableView(
                        "Nothing to Quiz",
                        systemImage: "character.bubble",
                        description: Text("Add notes to this book, or include notes you left out of quizzes, from the Notes list.")
                    )
                } else if position < questions.count {
                    question(questions[position])
                } else {
                    summary
                }
            }
            .navigationTitle("Quiz")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task {
            if !hasStarted { start() }
        }
    }

    private func question(_ entry: NoteEntry) -> some View {
        VStack(spacing: 20) {
            Text("\(position + 1) of \(questions.count)")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)

            // A tap anywhere on the card shows the note. (A tap gesture rather than a button, so
            // the hint inside can be slid sideways.)
            VStack(spacing: 16) {
                Text(entry.sourceText)
                    .font(.system(.title, design: .serif))
                if let note = hintNote(for: entry) {
                    QuizHintView(assetID: note.assetID, wordRect: note.rect)
                        .id(note.id) // a fresh hint (and load) for each question
                        .padding(.horizontal, -24) // edge to edge, for more of the strip
                }
                if isRevealed {
                    Divider()
                    Text(entry.translatedText)
                        .font(.title2)
                } else {
                    Text("Tap to show the note")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
            .padding(24)
            .frame(maxWidth: .infinity, minHeight: 200)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16))
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .contentShape(RoundedRectangle(cornerRadius: 16))
            .onTapGesture { withAnimation { isRevealed = true } }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isRevealed ? [] : .isButton)
            .accessibilityHint(isRevealed ? "" : "Shows the note")
            .accessibilityAction { withAnimation { isRevealed = true } }

            Text(pagesLabel(entry.pages))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)

            if isRevealed {
                HStack(spacing: 12) {
                    Button {
                        answer(entry, correct: false)
                    } label: {
                        Label("Incorrect", systemImage: "xmark")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    Button {
                        answer(entry, correct: true)
                    } label: {
                        Label("Correct", systemImage: "checkmark")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                }
                .controlSize(.large)

                Button("Don't Quiz This Note") {
                    store.setQuizExcluded(true, for: entry.id, in: bookID)
                    next()
                }
                .font(.subheadline)
            }
            Spacer()
        }
        .padding()
    }

    private var summary: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.seal")
                .font(.system(size: 48))
                .foregroundStyle(.tint)
            Text(answeredCount == 0 ? "Quiz Finished" : "\(correctCount) of \(answeredCount) Correct")
                .font(.title2.bold())
            Button("Quiz Again") { start() }
                .buttonStyle(.borderedProminent)
        }
        .padding()
    }

    /// Picks a new set of questions, using the latest answers.
    private func start() {
        let book = store.book(withID: bookID)
        let entries = NoteEntry.inReadingOrder(book?.translationNotes ?? [], in: content)
        questions = QuizPicker.pick(from: entries, records: book?.quizRecords ?? [:], currentPage: currentPage)
        position = 0
        answeredCount = 0
        correctCount = 0
        isRevealed = false
        hasStarted = true
    }

    private func answer(_ entry: NoteEntry, correct: Bool) {
        store.recordQuizAnswer(correct: correct, for: entry.id, in: bookID)
        answeredCount += 1
        if correct { correctCount += 1 }
        next()
    }

    private func next() {
        isRevealed = false
        position += 1
    }

    /// The note whose place on the page is used for the hint (the first place the words appear).
    private func hintNote(for entry: NoteEntry) -> TranslationNote? {
        let notes = store.book(withID: bookID)?.translationNotes ?? []
        return entry.noteIDs.lazy.compactMap { id in notes.first { $0.id == id } }.first
    }

    /// "Page 3" or "Pages 3, 7, 12".
    private func pagesLabel(_ pages: [Int]) -> String {
        let numbers = pages.map { String($0 + 1) }.joined(separator: ", ")
        return pages.count == 1 ? "Page \(numbers)" : "Pages \(numbers)"
    }
}

/// A hint for a quiz question: a strip of the photo around the note's words, about half the
/// line they're on, with the words lightly highlighted. It's cut from the photo itself, so the
/// note (drawn over the page by the reader) never shows in it.
struct QuizHintView: View {
    let assetID: String
    /// Where the words are, as fractions of the photo (top-left origin).
    let wordRect: CGRect

    @Environment(PhotoLibraryService.self) private var photos
    @State private var image: UIImage?
    @State private var isUnavailable = false
    /// Where the words' middle is across the strip (0 = left edge, 1 = right edge).
    @State private var wordPosition = 0.5

    /// The strip's height on screen, in points.
    static let height = 58.0

    var body: some View {
        if !isUnavailable {
            Group {
                if let image {
                    let width = Self.height * image.size.width / max(image.size.height, 1)
                    let picture = Image(uiImage: image)
                        .resizable()
                        .frame(width: width, height: Self.height)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .accessibilityLabel("Hint: the words in their line on the page")
                        .padding(.horizontal, 24)
                    // The whole strip if it fits; otherwise slide it sideways, starting with
                    // the words in view.
                    ViewThatFits(in: .horizontal) {
                        picture
                        ScrollView(.horizontal, showsIndicators: false) { picture }
                            .defaultScrollAnchor(UnitPoint(x: wordPosition, y: 0.5))
                    }
                } else {
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: Self.height)
            .task(id: assetID) { await load() }
        }
    }

    /// Shows a quick, rough strip first, then the sharp one once the full photo arrives.
    private func load() async {
        image = nil
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject else {
            isUnavailable = true
            return
        }
        let aspect = Double(asset.pixelWidth) / Double(max(1, asset.pixelHeight))
        let textArea = TextFocusLoader.shared.focusCrop(for: asset)
        var strip: CGRect?
        for await photo in photos.thumbnails(for: asset, targetSize: CGSize(width: 2400, height: 2400)) {
            // A quick preview can come in a different shape than the photo (a square crop, say);
            // the strip's position would be wrong in it, so wait for one of the right shape.
            guard photo.size.height > 0, abs(photo.size.width / photo.size.height - aspect) < aspect * 0.02 else { continue }
            // Worked out once, from the first usable image: where the fold is, if it's a spread.
            let area = strip ?? Self.stripRect(
                around: wordRect, photoAspect: aspect, textArea: textArea,
                fold: photo.imageOrientation == .up ? photo.cgImage.flatMap(SpreadDetector.gutterPosition) : nil
            )
            strip = area
            wordPosition = area.width > 0 ? (wordRect.midX - area.minX) / area.width : 0.5
            image = Self.crop(photo, to: area, highlighting: wordRect)
        }
        if strip == nil { isUnavailable = true }
    }

    /// How wide the strip is, in heights of the words' line: about half a printed line.
    static let stripWidthInLineHeights = 14.0
    /// The least the strip shows on each side of the words, in line heights.
    static let minimumContextInLineHeights = 3.0

    /// The part of the photo to show, as fractions of it: the words' line, a little taller, and
    /// about half a printed line wide, centered on the words. Sized from the height of the words'
    /// line, so it's the same amount of text however the photo was taken. Kept within the
    /// page's text area when that's known (so no hand shows), on the words' side of the fold
    /// of a two-page spread (`fold`, a fraction of the width), and within the photo.
    static func stripRect(around word: CGRect, photoAspect: Double, textArea: CGRect?, fold: Double? = nil) -> CGRect {
        // The line's height as a fraction of the photo's width.
        let lineHeight = word.height / max(photoAspect, 0.01)
        let width = min(1, max(lineHeight * stripWidthInLineHeights,
                               word.width + 2 * lineHeight * minimumContextInLineHeights))
        var left = 0.0, right = 1.0
        if let textArea, textArea.minX <= word.minX, textArea.maxX >= word.maxX {
            left = textArea.minX
            right = textArea.maxX
        }
        if let fold {
            if word.maxX <= fold { right = min(right, fold) } else if word.minX >= fold { left = max(left, fold) }
        }
        // Too narrow a space for the strip (a word right beside the fold, say): ignore the limits.
        if right - left < width {
            left = 0
            right = 1
        }
        let x = max(left, min(word.midX - width / 2, right - width))
        let padding = word.height * 0.35
        let top = max(0, word.minY - padding), bottom = min(1, word.maxY + padding)
        return CGRect(x: x, y: top, width: width, height: bottom - top)
    }

    /// Cuts `strip` (fractions) out of the photo, with a light highlight over the words.
    static func crop(_ photo: UIImage, to strip: CGRect, highlighting word: CGRect) -> UIImage {
        let size = photo.size
        func scaled(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX * size.width, y: rect.minY * size.height,
                   width: rect.width * size.width, height: rect.height * size.height)
        }
        let area = scaled(strip)
        let format = UIGraphicsImageRendererFormat()
        format.scale = photo.scale
        return UIGraphicsImageRenderer(size: area.size, format: format).image { context in
            photo.draw(at: CGPoint(x: -area.minX, y: -area.minY))
            UIColor.systemYellow.withAlphaComponent(0.35).setFill()
            context.fill(scaled(word).offsetBy(dx: -area.minX, dy: -area.minY), blendMode: .multiply)
        }
    }
}
