import SwiftUI
import Photos
import PhotosUI
import VisionKit

/// The open book: page-curl reader with bookmarks, Live Text, layout options and a page scrubber.
struct ReaderView: View {
    let bookID: String

    @Environment(LibraryStore.self) private var store
    @Environment(PhotoLibraryService.self) private var photos
    @AppStorage("readerLayoutMode") private var layoutMode: LayoutMode = .automatic

    @State private var content: BookContent?
    @State private var isUnavailable = false
    @State private var startIndex = 0
    @State private var initialZoom: ZoomState?
    @State private var visiblePages: [Int] = []
    @State private var isLiveTextMode = false
    @State private var showingBookmarks = false
    @State private var showingNotes = false
    @State private var showingQuiz = false
    @State private var jumpRequest: JumpRequest?
    @State private var mirrorRequest: UUID?
    @State private var diagonalMirrorRequest: UUID?
    @State private var scrubValue: Double = 0
    @State private var isScrubbing = false
    /// In landscape the book uses the full height: no title, and the top controls float over it.
    @State private var isLandscape = false
    /// In landscape, the top controls can be hidden for an unobstructed page. Always shown in portrait.
    @State private var showsTopControls = true

    // Translation notes: select text with Live Text, tap Translate Here, and the translation is
    // added above the text (located on the page, then translated on device).
    @State private var hasTextSelection = false
    @State private var translateRequest: UUID?
    @State private var translationDraft: TranslationDraft?
    @State private var isTranslating = false
    @State private var noteError: String?
    /// The note being edited (touch and hold a note → Edit Note), and the text being typed.
    @State private var editingNoteID: UUID?
    @State private var editingNoteText = ""
    /// A selection whose words already have notes elsewhere in the book: asks whether to reuse
    /// one of them or translate again.
    @State private var noteChoice: NoteChoice?

    private struct NoteChoice {
        let draft: TranslationDraft
        /// The book's different note texts for these words, newest first.
        let existing: [String]
    }

    // Replacing a page's photo: pick the page, pick the new photo, confirm, then update the album.
    @State private var pageToReplace: VisiblePage?
    @State private var showingPhotoPicker = false
    @State private var pickedPhoto: PhotosPickerItem?
    @State private var pendingReplacement: PendingReplacement?
    @State private var replaceError: String?

    var body: some View {
        withNoteHandling(readerScreen)
            .task { loadIfNeeded() }
            .onChange(of: photos.changeCount) { applyLibraryChange() }
            .onChange(of: visiblePages) { _, pages in pagesChanged(pages) }
    }

    /// The reader with its bars, sheets, and photo-replacement dialogs. (Split from `body`, with
    /// `withNoteHandling`, so the compiler can type-check the long modifier chain in time.)
    private var readerScreen: some View {
        VStack(spacing: 0) {
            readerContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // Landscape: extend the book up under the navigation bar to the top of the screen.
                .ignoresSafeArea(.container, edges: isLandscape ? .top : [])
            // Landscape: the bottom strip sits directly under the book, at the very bottom of the
            // screen (in the home indicator's area; the indicator is hidden, see below).
            if isLandscape { bottomBar }
        }
        .ignoresSafeArea(.container, edges: isLandscape ? .bottom : [])
        .background(Color.desk.ignoresSafeArea())
        .onGeometryChange(for: Bool.self) { $0.size.width > $0.size.height } action: { isLandscape = $0 }
        .navigationTitle(isLandscape ? "" : title)
        .navigationBarTitleDisplayMode(.inline)
        // Landscape: no bar background, so the back button and top controls float over the page.
        .toolbarBackground(isLandscape ? .hidden : .automatic, for: .navigationBar)
        .toolbar(isLandscape && !showsTopControls ? .hidden : .visible, for: .navigationBar)
        .toolbar { toolbarContent }
        // Portrait: the bottom strip is attached above the home indicator. (Landscape places it
        // in the stack above; no spacing then, since the default adds about 8 points.)
        .safeAreaInset(edge: .bottom, spacing: isLandscape ? 0 : nil) {
            if !isLandscape { bottomBar }
        }
        // Don't resize for the keyboard (shown while editing a note): resizing re-fits the zoomed
        // photo, losing the zoom and position. The Edit Note alert floats above the reader anyway.
        .ignoresSafeArea(.keyboard)
        // Landscape: hide the home indicator while reading (as video players do), since the
        // bottom strip sits in its area. A first swipe up then only reveals the indicator,
        // so dragging the slider near the edge doesn't send you home.
        .persistentSystemOverlays(isLandscape ? .hidden : .automatic)
        .sheet(isPresented: $showingBookmarks) {
            if let content {
                BookmarksView(bookID: bookID, content: content) { index in
                    showingBookmarks = false
                    isLiveTextMode = false
                    jumpRequest = JumpRequest(index: index)
                }
            }
        }
        .sheet(isPresented: $showingNotes) {
            if let content {
                NotesListView(bookID: bookID, content: content) { index in
                    showingNotes = false
                    isLiveTextMode = false
                    jumpRequest = JumpRequest(index: index)
                }
            }
        }
        .sheet(isPresented: $showingQuiz) {
            if let content {
                QuizView(bookID: bookID, content: content, currentPage: visiblePages.first ?? startIndex)
            }
        }
        .photosPicker(isPresented: $showingPhotoPicker, selection: $pickedPhoto, matching: .images, photoLibrary: .shared())
        .onChange(of: pickedPhoto) { _, item in photoPicked(item) }
        .confirmationDialog(
            "Replace Photo?",
            isPresented: Binding(get: { pendingReplacement != nil }, set: { if !$0 { pendingReplacement = nil } }),
            titleVisibility: .visible,
            presenting: pendingReplacement
        ) { replacement in
            Button("Replace Photo", role: .destructive) {
                Task { await replacePhoto(replacement) }
            }
        } message: { replacement in
            Text("Page \(replacement.page.index + 1) will show the photo you chose, in the same place in the “\(title)” album. The current photo is removed from the album but stays in your photo library.")
        }
        .alert(
            "Couldn't Replace Photo",
            isPresented: Binding(get: { replaceError != nil }, set: { if !$0 { replaceError = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(replaceError ?? "")
        }
    }

    /// Adds translation notes' handling: translating a selection, editing a note, and errors.
    private func withNoteHandling(_ content: some View) -> some View {
        content
            .translatingNotes($translationDraft) { draft, translation in
                addNote(translation, for: draft)
                isTranslating = false
            } onFailure: { message in
                isTranslating = false
                noteError = message // nil if the person cancelled, so nothing to show
            }
            .alert(
                "Edit Note",
                isPresented: Binding(get: { editingNoteID != nil }, set: { if !$0 { editingNoteID = nil } })
            ) {
                TextField("Note", text: $editingNoteText)
                Button("Cancel", role: .cancel) {}
                Button("Save") {
                    if let noteID = editingNoteID {
                        store.updateNoteText(editingNoteText.trimmingCharacters(in: .whitespacesAndNewlines), noteID: noteID, in: bookID)
                    }
                }
                .disabled(editingNoteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } message: {
                let source = editingNoteID.flatMap { noteID in
                    store.book(withID: bookID)?.translationNotes.first { $0.id == noteID }?.sourceText
                }
                Text((source.map { "\($0)\n\n" } ?? "") + "Up to \(TranslationNote.maxLength) characters.")
            }
            // Keep the note being edited within the length limit as it's typed.
            .onChange(of: editingNoteText) { _, text in
                if text.count > TranslationNote.maxLength {
                    editingNoteText = String(text.prefix(TranslationNote.maxLength))
                }
            }
            .alert(
                "Couldn't Translate",
                isPresented: Binding(get: { noteError != nil }, set: { if !$0 { noteError = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(noteError ?? "")
            }
            .confirmationDialog(
                "Use an Existing Note?",
                isPresented: Binding(get: { noteChoice != nil }, set: { if !$0 { noteChoice = nil } }),
                titleVisibility: .visible,
                presenting: noteChoice
            ) { choice in
                ForEach(choice.existing, id: \.self) { text in
                    Button(text) { addNote(text, for: choice.draft) }
                }
                Button("Translate Again") {
                    isTranslating = true
                    translationDraft = choice.draft // translated by .translatingNotes above
                }
                Button("Cancel", role: .cancel) {}
            } message: { choice in
                Text("“\(choice.draft.text)” already has \(choice.existing.count == 1 ? "a note" : "notes") elsewhere in this book.")
            }
    }

    /// Adds a note for a located selection.
    private func addNote(_ text: String, for draft: TranslationDraft) {
        store.addNote(TranslationNote(assetID: draft.assetID, rect: draft.rect, sourceText: draft.text,
                                      translatedText: TranslationNote.limited(text), dateAdded: .now), to: bookID)
    }

    // MARK: Content

    @ViewBuilder
    private var readerContent: some View {
        if isUnavailable {
            ContentUnavailableView(
                "Album Unavailable",
                systemImage: "photo.on.rectangle.angled",
                description: Text("This album may have been deleted, or PictureBook no longer has access to it.")
            )
        } else if let content {
            if content.count == 0 {
                ContentUnavailableView("No Photos", systemImage: "photo", description: Text("This album doesn't contain any photos."))
            } else {
                BookReader(
                    content: content,
                    startIndex: startIndex,
                    initialZoom: initialZoom,
                    layoutMode: layoutMode,
                    isLiveTextMode: isLiveTextMode,
                    isTextFocusOn: store.book(withID: bookID)?.isTextFocusOn ?? false,
                    fillsToBottom: isLandscape,
                    bookmarkedAssetIDs: store.bookmarkedIDs(in: bookID),
                    jumpRequest: jumpRequest,
                    mirrorRequest: mirrorRequest,
                    diagonalMirrorRequest: diagonalMirrorRequest,
                    translateRequest: translateRequest,
                    notes: store.book(withID: bookID)?.translationNotes ?? [],
                    showsNotes: store.book(withID: bookID)?.showsNotes ?? true,
                    imageManager: photos.imageManager,
                    onVisiblePagesChange: { pages in
                        visiblePages = pages
                    },
                    onZoomChange: { zoom in
                        store.setZoom(zoom, for: bookID)
                    },
                    onSelectionChange: { hasSelection in
                        hasTextSelection = hasSelection
                    },
                    onSelectionCaptured: { draft in
                        if let draft {
                            let existing = store.book(withID: bookID)?.existingNoteTexts(forSameWordsAs: draft.text) ?? []
                            if existing.isEmpty {
                                translationDraft = draft // translated by .translatingNotes below
                            } else {
                                // Ask first: reuse a note from elsewhere in the book, or translate again.
                                isTranslating = false
                                noteChoice = NoteChoice(draft: draft, existing: existing)
                            }
                        } else {
                            isTranslating = false
                            noteError = "Couldn't find the selected text on the page. Try selecting it again."
                        }
                    },
                    onNoteAction: { action in
                        if case .edit(let noteID) = action {
                            editingNoteText = store.book(withID: bookID)?.translationNotes
                                .first { $0.id == noteID }?.translatedText ?? ""
                            editingNoteID = noteID
                        } else {
                            store.apply(action, in: bookID)
                        }
                    }
                )
            }
        } else {
            ProgressView()
        }
    }

    private var title: String {
        content?.title ?? store.book(withID: bookID)?.title ?? ""
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if let content, content.count > 0 {
                Toggle(isOn: $isLiveTextMode) {
                    Label("Live Text", systemImage: "text.viewfinder")
                }
                .toggleStyle(.button)
                .disabled(!ImageAnalyzer.isSupported)
                .help("Highlight and select text in the photos")

                bookmarkControl

                Menu {
                    Picker("Page Layout", selection: $layoutMode) {
                        ForEach(LayoutMode.allCases) { mode in
                            Label(mode.title, systemImage: mode.symbol).tag(mode)
                        }
                    }
                    Toggle(isOn: Binding(
                        get: { store.book(withID: bookID)?.isTextFocusOn ?? false },
                        set: { store.setTextFocus($0, for: bookID) }
                    )) {
                        Label("Focus on Text", systemImage: "crop")
                        Text("Hide hands and edges around the text")
                    }
                    if !(store.book(withID: bookID)?.translationNotes.isEmpty ?? true) {
                        Toggle(isOn: Binding(
                            get: { store.book(withID: bookID)?.showsNotes ?? true },
                            set: { store.setShowsNotes($0, for: bookID) }
                        )) {
                            Label("Show Notes", systemImage: "character.bubble")
                        }
                    }
                    Button {
                        rotate(toLandscape: !isLandscape)
                    } label: {
                        Label(isLandscape ? "Rotate to Portrait" : "Rotate to Landscape",
                              systemImage: isLandscape ? "rectangle.portrait.rotate" : "rectangle.landscape.rotate")
                    }
                    Divider()
                    Button {
                        showingBookmarks = true
                    } label: {
                        Label("Bookmarks", systemImage: "list.bullet")
                    }
                    Button {
                        showingNotes = true
                    } label: {
                        Label("Notes", systemImage: "character.bubble")
                    }
                    if !(store.book(withID: bookID)?.translationNotes.isEmpty ?? true) {
                        Button {
                            showingQuiz = true
                        } label: {
                            Label("Quiz Me", systemImage: "questionmark.bubble")
                        }
                    }
                    Button {
                        isLiveTextMode = false
                        jumpRequest = JumpRequest(index: 0)
                    } label: {
                        Label("Go to First Page", systemImage: "backward.end")
                    }
                    if photos.canReplacePhotos(in: content.collection) {
                        Divider()
                        let pages = visiblePageInfo
                        ForEach(pages) { page in
                            Button {
                                pageToReplace = page
                                showingPhotoPicker = true
                            } label: {
                                Label(pages.count > 1 ? "Replace Page \(page.index + 1) Photo…" : "Replace Photo…",
                                      systemImage: "photo.badge.arrow.down")
                            }
                        }
                    }
                } label: {
                    Label("Options", systemImage: "ellipsis.circle")
                }
            }
        }
    }

    private struct VisiblePage: Identifiable {
        let index: Int
        let assetID: String
        var id: Int { index }
    }

    private struct PendingReplacement {
        let page: VisiblePage
        let newAssetID: String
    }

    private var visiblePageInfo: [VisiblePage] {
        guard let content else { return [] }
        return visiblePages.compactMap { index in
            content.assetID(at: index).map { VisiblePage(index: index, assetID: $0) }
        }
    }

    /// One page on screen: a simple toggle. Two pages (spread): a menu to pick which page.
    @ViewBuilder
    private var bookmarkControl: some View {
        let pages = visiblePageInfo
        let marked = store.bookmarkedIDs(in: bookID)
        if pages.count > 1 {
            Menu {
                ForEach(pages) { page in
                    let isMarked = marked.contains(page.assetID)
                    Button {
                        store.toggleBookmark(page.assetID, in: bookID)
                    } label: {
                        Label(
                            isMarked ? "Remove Bookmark from Page \(page.index + 1)" : "Bookmark Page \(page.index + 1)",
                            systemImage: isMarked ? "bookmark.slash" : "bookmark"
                        )
                    }
                }
            } label: {
                Label("Bookmark", systemImage: pages.contains { marked.contains($0.assetID) } ? "bookmark.fill" : "bookmark")
            }
        } else if let page = pages.first {
            let isMarked = marked.contains(page.assetID)
            Button {
                store.toggleBookmark(page.assetID, in: bookID)
            } label: {
                Label(isMarked ? "Remove Bookmark" : "Add Bookmark", systemImage: isMarked ? "bookmark.fill" : "bookmark")
            }
        }
    }

    // MARK: Bottom bar

    @ViewBuilder
    private var bottomBar: some View {
        if let content, content.count > 0 {
            VStack(spacing: 8) {
                if isLiveTextMode {
                    Label("Live Text is on. Touch and hold text to select it. Page turning is paused.", systemImage: "text.viewfinder")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                HStack(spacing: 12) {
                    if content.count > 1 {
                        Button {
                            turnPage(by: -1)
                        } label: {
                            Label("Previous Page", systemImage: "chevron.backward")
                                .labelStyle(.iconOnly)
                        }
                        .disabled(isLiveTextMode || (visiblePages.first ?? 0) <= 0)

                        Slider(value: $scrubValue, in: 0...Double(content.count - 1), step: 1, onEditingChanged: { editing in
                            isScrubbing = editing
                            if !editing {
                                jumpRequest = JumpRequest(index: Int(scrubValue.rounded()), animated: false)
                            }
                        })
                        .disabled(isLiveTextMode)
                        .accessibilityLabel("Page")

                        Button {
                            turnPage(by: 1)
                        } label: {
                            Label("Next Page", systemImage: "chevron.forward")
                                .labelStyle(.iconOnly)
                        }
                        .disabled(isLiveTextMode || (visiblePages.last ?? 0) >= content.count - 1)
                    }
                    // Shown while text is selected: adds the selection's translation above it.
                    if canTranslateNotes, hasTextSelection || isTranslating {
                        Button {
                            isTranslating = true
                            translateRequest = UUID()
                        } label: {
                            if isTranslating {
                                ProgressView()
                            } else {
                                Label("Translate Here", systemImage: "character.bubble")
                                    .labelStyle(.iconOnly)
                            }
                        }
                        .disabled(isTranslating)
                        .help("Show the translation above the selected text")
                        .accessibilityLabel(isTranslating ? "Translating" : "Translate Here")
                    }
                    Text(pageLabel(total: content.count))
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .accessibilityLabel(pageLabel(total: content.count, showsTotal: true))
                    if isLandscape {
                        Button {
                            withAnimation { showsTopControls.toggle() }
                        } label: {
                            Label(showsTopControls ? "Hide Controls" : "Show Controls",
                                  systemImage: showsTopControls ? "chevron.up.circle" : "chevron.down.circle")
                                .labelStyle(.iconOnly)
                        }
                        .help(showsTopControls ? "Hide the controls at the top" : "Show the controls at the top")
                    }
                    // While zoomed: continue reading across the spread, mirrored left↔right and
                    // top↔bottom (moving to the next or previous photo where needed).
                    Button {
                        diagonalMirrorRequest = UUID()
                    } label: {
                        Label("Mirror Zoom Diagonally", systemImage: "arrow.up.and.down.and.arrow.left.and.right")
                            .labelStyle(.iconOnly)
                    }
                    .disabled(store.book(withID: bookID)?.zoom == nil)
                    .help("Zoom into the mirrored place on the facing page, flipped top to bottom")
                    .accessibilityHint("Moves the zoom to the facing page and the opposite half, going to the next or previous photo when needed")
                    // While zoomed: jump to the same spot on the facing page (mirrored across the photo).
                    Button {
                        mirrorRequest = UUID()
                    } label: {
                        Label("Mirror Zoom", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                            .labelStyle(.iconOnly)
                    }
                    .disabled(store.book(withID: bookID)?.zoom == nil)
                    .help("Zoom into the same place on the facing page")
                    .accessibilityHint("Moves the zoom to the same place on the other side of the photo")
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, isLandscape ? 6 : 10)
            // Landscape: 9 points more below, to keep the slider's thumb clear of the home
            // indicator's touch area at the bottom center.
            .padding(.bottom, isLandscape ? 6 + 9 : 10)
            .background(.bar)
        }
    }

    /// Turns one page (or one spread) forward or back, with the page-curl animation.
    /// Stepping from the last visible page also works for spreads and the zoomed view,
    /// since the reader snaps the target to the spread containing it.
    private func turnPage(by step: Int) {
        guard let first = visiblePages.first, let last = visiblePages.last else { return }
        jumpRequest = JumpRequest(index: step > 0 ? last + 1 : first - 1)
    }

    /// Turns the screen to landscape or portrait without turning the phone, for when it's lying
    /// nearly flat and doesn't notice being turned. Not a lock: holding the phone upright in
    /// the other orientation still rotates the screen as usual.
    private func rotate(toLandscape: Bool) {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        scene?.requestGeometryUpdate(.iOS(interfaceOrientations: toLandscape ? .landscape : .portrait)) { error in
            AppLog.log("Couldn't rotate the screen: \(error.localizedDescription)")
        }
    }

    /// The page number(s) shown in the bottom bar. In portrait, where the bar is narrow, the
    /// total is left out unless `showsTotal` asks for it (as for VoiceOver).
    private func pageLabel(total: Int, showsTotal: Bool = false) -> String {
        let ofTotal = isLandscape || showsTotal ? " of \(total)" : ""
        if isScrubbing { return "Page \(Int(scrubValue.rounded()) + 1)\(ofTotal)" }
        guard let first = visiblePages.first, let last = visiblePages.last else { return " " }
        return first == last ? "Page \(first + 1)\(ofTotal)" : "Pages \(first + 1)–\(last + 1)\(ofTotal)"
    }

    // MARK: Loading & persistence

    private func loadIfNeeded() {
        guard content == nil, !isUnavailable else { return }
        guard let collection = photos.collection(withID: bookID) else {
            isUnavailable = true
            return
        }
        let loaded = BookContent(collection: collection, assets: photos.assets(in: collection))
        // Reopen the book where the reader left off, zoomed in as they left it.
        if let lastID = store.book(withID: bookID)?.lastViewedAssetID, let index = loaded.index(ofAssetID: lastID) {
            startIndex = index
            scrubValue = Double(index)
        }
        initialZoom = store.book(withID: bookID)?.zoom
        store.updateTitle(loaded.title, for: bookID)
        content = loaded
    }

    private func pagesChanged(_ pages: [Int]) {
        guard let first = pages.first, let content, let assetID = content.assetID(at: first) else { return }
        store.setLastViewed(assetID, for: bookID)
        if !isScrubbing { scrubValue = Double(first) }
    }

    // MARK: Replacing a photo

    private func photoPicked(_ item: PhotosPickerItem?) {
        guard let item else { return }
        pickedPhoto = nil // so picking the same photo again still registers
        guard let page = pageToReplace else { return }
        pageToReplace = nil
        guard let newAssetID = item.itemIdentifier else {
            replaceError = PhotoLibraryService.ReplacePhotoError.newPhotoNotFound.localizedDescription
            return
        }
        guard newAssetID != page.assetID else { return } // picked the same photo: nothing to do
        pendingReplacement = PendingReplacement(page: page, newAssetID: newAssetID)
    }

    private func replacePhoto(_ replacement: PendingReplacement) async {
        guard let content else { return }
        do {
            try await photos.replacePhoto(replacement.page.assetID, with: replacement.newAssetID, in: content.collection)
            // The reader picks up the new photo through the photo library change notification.
            store.replaceAsset(replacement.page.assetID, with: replacement.newAssetID, in: bookID)
        } catch {
            replaceError = error.localizedDescription
        }
    }

    private func applyLibraryChange() {
        guard let content, let change = photos.lastChange else { return }
        if let details = change.changeDetails(for: content.collection), details.objectWasDeleted {
            self.content = nil
            isUnavailable = true
            return
        }
        if let details = change.changeDetails(for: content.assets) {
            self.content = BookContent(collection: content.collection, assets: details.fetchResultAfterChanges)
        }
    }
}
