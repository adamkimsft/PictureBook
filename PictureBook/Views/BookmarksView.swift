import SwiftUI
import Photos

/// Lists a book's bookmarks; tapping one turns to that page.
struct BookmarksView: View {
    let bookID: String
    let content: BookContent
    let onSelect: (Int) -> Void

    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    private struct Entry: Identifiable {
        let assetID: String
        let index: Int
        let asset: PHAsset
        let dateAdded: Date
        var id: String { assetID }
    }

    private var entries: [Entry] {
        let bookmarks = store.book(withID: bookID)?.bookmarks ?? []
        return bookmarks.compactMap { bookmark -> Entry? in
            guard let index = content.index(ofAssetID: bookmark.assetID), let asset = content.asset(at: index) else { return nil }
            return Entry(assetID: bookmark.assetID, index: index, asset: asset, dateAdded: bookmark.dateAdded)
        }
        .sorted { $0.index < $1.index }
    }

    var body: some View {
        NavigationStack {
            let items = entries
            Group {
                if items.isEmpty {
                    ContentUnavailableView(
                        "No Bookmarks",
                        systemImage: "bookmark",
                        description: Text("Tap the bookmark button while reading to mark a page.")
                    )
                } else {
                    List {
                        ForEach(items) { entry in
                            Button {
                                onSelect(entry.index)
                            } label: {
                                HStack(spacing: 14) {
                                    AssetThumbnail(asset: entry.asset)
                                        .frame(width: 60, height: 60)
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Page \(entry.index + 1)")
                                            .font(.system(.headline, design: .serif))
                                        if let date = entry.asset.creationDate {
                                            Text(date, format: .dateTime.year().month().day())
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: "bookmark.fill").foregroundStyle(.red)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        .onDelete { offsets in
                            store.removeBookmarks(offsets.map { items[$0].assetID }, in: bookID)
                        }
                    }
                }
            }
            .navigationTitle("Bookmarks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                if !items.isEmpty {
                    ToolbarItem(placement: .topBarLeading) { EditButton() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
