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

            Button {
                withAnimation { isRevealed = true }
            } label: {
                VStack(spacing: 16) {
                    Text(entry.sourceText)
                        .font(.system(.title, design: .serif))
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
                .contentShape(RoundedRectangle(cornerRadius: 16))
            }
            .buttonStyle(.plain)
            .accessibilityHint(isRevealed ? "" : "Shows the note")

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

    /// "Page 3" or "Pages 3, 7, 12".
    private func pagesLabel(_ pages: [Int]) -> String {
        let numbers = pages.map { String($0 + 1) }.joined(separator: ", ")
        return pages.count == 1 ? "Page \(numbers)" : "Pages \(numbers)"
    }
}
