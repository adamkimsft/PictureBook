import SwiftUI
import Photos

/// Home screen: every selected album appears as a book on the shelf.
struct BookshelfView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(PhotoLibraryService.self) private var photos
    @State private var showingPicker = false

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 24)]

    var body: some View {
        NavigationStack {
            Group {
                if store.books.isEmpty {
                    ContentUnavailableView {
                        Label("Your Bookshelf Is Empty", systemImage: "books.vertical")
                    } description: {
                        Text("Choose albums from your photo library and PictureBook will turn each one into a book.")
                    } actions: {
                        Button("Choose Albums") { showingPicker = true }
                            .buttonStyle(.borderedProminent)
                    }
                    .safeAreaInset(edge: .bottom) {
                        AppVersionLabel()
                    }
                } else {
                    ScrollView {
                        if photos.authorization == .limited {
                            LimitedAccessBanner()
                                .padding(.horizontal)
                        }
                        LazyVGrid(columns: columns, spacing: 28) {
                            ForEach(store.books) { book in
                                NavigationLink(value: book.id) {
                                    BookCoverView(book: book)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) {
                                        store.removeBook(book.id)
                                    } label: {
                                        Label("Remove from Bookshelf", systemImage: "trash")
                                    }
                                }
                            }
                        }
                        .padding()

                        AppVersionLabel()
                    }
                }
            }
            .background(Color.desk.opacity(0.35).ignoresSafeArea())
            .navigationTitle("Bookshelf")
            .navigationDestination(for: String.self) { bookID in
                ReaderView(bookID: bookID)
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showingPicker = true
                    } label: {
                        Label("Add Albums", systemImage: "plus")
                    }
                }
            }
            .sheet(isPresented: $showingPicker) {
                AlbumPickerView()
            }
        }
    }
}

/// A book cover made from the album's key photo, with a spine, title and reading progress.
struct BookCoverView: View {
    let book: BookRecord

    @Environment(PhotoLibraryService.self) private var photos
    @Environment(LibraryStore.self) private var store
    @State private var cover: PHAsset?
    @State private var pageCount: Int?
    @State private var currentPage: Int?
    @State private var isAvailable = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.clear
                .aspectRatio(3 / 4, contentMode: .fit)
                .overlay { AssetThumbnail(asset: cover, showsLeftPageOfSpread: true) }
                .overlay(alignment: .leading) {
                    LinearGradient(
                        colors: [.black.opacity(0.35), .white.opacity(0.18), .black.opacity(0.1), .clear],
                        startPoint: .leading, endPoint: .trailing
                    )
                    .frame(width: 16)
                }
                .overlay(alignment: .topTrailing) {
                    if !book.bookmarks.isEmpty {
                        Image(systemName: "bookmark.fill")
                            .font(.title3)
                            .foregroundStyle(.red)
                            .shadow(radius: 1)
                            .padding(.trailing, 12)
                            .offset(y: -3)
                    }
                }
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 3, bottomLeadingRadius: 3, bottomTrailingRadius: 10, topTrailingRadius: 10))
                .shadow(color: .black.opacity(0.25), radius: 6, x: 2, y: 4)
                .opacity(isAvailable ? 1 : 0.4)

            Text(book.title)
                .font(.system(.headline, design: .serif))
                .lineLimit(2)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .task(id: "\(photos.changeCount)|\(book.lastViewedAssetID ?? "")") { refresh() }
    }

    private var subtitle: String {
        guard isAvailable else { return "Album unavailable" }
        guard let pageCount else { return " " }
        var parts = [pageCount == 1 ? "1 page" : "\(pageCount) pages"]
        if let currentPage, currentPage > 1 { parts.append("on page \(currentPage)") }
        if !book.bookmarks.isEmpty { parts.append("\(book.bookmarks.count) 🔖") }
        return parts.joined(separator: " · ")
    }

    private func refresh() {
        guard let collection = photos.collection(withID: book.albumID) else {
            isAvailable = false
            return
        }
        let assets = photos.assets(in: collection)
        isAvailable = true
        pageCount = assets.count
        cover = photos.coverAsset(in: collection, assets: assets)
        if let lastID = book.lastViewedAssetID {
            let content = BookContent(collection: collection, assets: assets)
            currentPage = content.index(ofAssetID: lastID).map { $0 + 1 }
        }
        if let title = collection.localizedTitle {
            store.updateTitle(title, for: book.id)
        }
    }
}

/// Small footer showing the app's version, read from the bundle (MARKETING_VERSION).
/// Tapping it opens the diagnostic log.
private struct AppVersionLabel: View {
    @State private var showingLog = false

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    var body: some View {
        Button("Version \(version)") { showingLog = true }
            .buttonStyle(.plain)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 8)
            .accessibilityHint("Shows the diagnostic log")
            .sheet(isPresented: $showingLog) {
                LogView()
            }
    }
}

private struct LimitedAccessBanner: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "photo.badge.exclamationmark")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("Limited photo access").font(.subheadline.bold())
                Text("Books only show photos you've allowed PictureBook to see.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Change in Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .font(.footnote)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}
