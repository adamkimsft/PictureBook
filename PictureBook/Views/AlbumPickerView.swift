import SwiftUI
import Photos

/// Lets the user choose which albums become books.
/// Albums are organized like the Photos app: folders can be opened to reach the albums inside.
struct AlbumPickerView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(PhotoLibraryService.self) private var photos
    @Environment(\.dismiss) private var dismiss

    @State private var library = AlbumLibrary()
    @State private var selection = Set<String>()
    @State private var isLoaded = false

    var body: some View {
        NavigationStack {
            AlbumListView(nodes: library.myAlbums, showsSectionHeader: true, selection: $selection)
                .overlay {
                    if !isLoaded {
                        ProgressView()
                    } else if library.isEmpty {
                        ContentUnavailableView("No Albums", systemImage: "rectangle.stack", description: Text("Create an album in the Photos app, then come back to add it."))
                    }
                }
                .navigationTitle("Choose Albums")
                .navigationBarTitleDisplayMode(.inline)
                .navigationDestination(for: AlbumFolder.self) { folder in
                    AlbumListView(nodes: folder.children, selection: $selection)
                        .navigationTitle(folder.title)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) { addButton }
                        }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) { addButton }
                }
                .task {
                    guard !isLoaded else { return }
                    library = await photos.fetchAlbums()
                    isLoaded = true
                }
        }
    }

    /// Shown on every level so albums picked inside different folders can be added together.
    private var addButton: some View {
        Button(selection.isEmpty ? "Add" : "Add (\(selection.count))") {
            store.addBooks(from: library.allAlbums.filter { selection.contains($0.id) })
            dismiss()
        }
        .disabled(selection.isEmpty)
    }
}

/// One level of the album hierarchy: albums are selectable, folders open into their own list.
private struct AlbumListView: View {
    let nodes: [AlbumNode]
    var showsSectionHeader = false
    @Binding var selection: Set<String>

    var body: some View {
        List {
            if !nodes.isEmpty {
                Section {
                    ForEach(nodes) { node in
                        switch node {
                        case .album(let album):
                            AlbumRow(album: album, selection: $selection)
                        case .folder(let folder):
                            NavigationLink(value: folder) {
                                FolderRow(folder: folder, selection: selection)
                            }
                        }
                    }
                } header: {
                    if showsSectionHeader { Text("My Albums") }
                }
            }
        }
    }
}

/// An album the user can select. Its photo count and cover load when the row appears
/// (or come straight from the cache), so the list itself can show immediately.
private struct AlbumRow: View {
    let album: AlbumInfo
    @Binding var selection: Set<String>
    @Environment(LibraryStore.self) private var store
    @Environment(PhotoLibraryService.self) private var photos
    @State private var loadedDetails: AlbumDetails?

    var body: some View {
        let details = loadedDetails ?? photos.cachedDetails(for: album.id)
        let alreadyAdded = store.contains(albumID: album.id)
        let hasNoPhotos = details?.photoCount == 0
        let isSelected = selection.contains(album.id)
        Button {
            if isSelected { selection.remove(album.id) } else { selection.insert(album.id) }
        } label: {
            HStack(spacing: 14) {
                AssetThumbnail(asset: details?.keyAsset)
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(album.title).foregroundStyle(hasNoPhotos ? .secondary : .primary)
                    Text(subtitle(details: details, alreadyAdded: alreadyAdded))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: alreadyAdded || isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(alreadyAdded ? AnyShapeStyle(.secondary) : isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(alreadyAdded || hasNoPhotos)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        // Reloads after photo library changes; unchanged albums are served from the cache.
        .task(id: photos.changeCount) {
            loadedDetails = await photos.details(for: album)
        }
    }

    private func subtitle(details: AlbumDetails?, alreadyAdded: Bool) -> String {
        if alreadyAdded { return "On your bookshelf" }
        guard let details else { return " " } // keeps the row height steady while loading
        switch details.photoCount {
        case 0: return "No photos"
        case 1: return "1 photo"
        default: return "\(details.photoCount) photos"
        }
    }
}

private struct FolderRow: View {
    let folder: AlbumFolder
    let selection: Set<String>

    var body: some View {
        let albums = folder.allAlbums
        let selectedCount = albums.filter { selection.contains($0.id) }.count
        HStack(spacing: 14) {
            Image(systemName: "folder.fill")
                .font(.title)
                .foregroundStyle(.tint)
                .frame(width: 56, height: 56)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(folder.title).foregroundStyle(.primary)
                Text(selectedCount > 0 ? "\(selectedCount) of \(albums.count) selected" : albums.count == 1 ? "1 album" : "\(albums.count) albums")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
