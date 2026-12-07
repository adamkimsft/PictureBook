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
            AlbumListView(nodes: library.myAlbums, sharedAlbums: library.sharedAlbums, showsSectionHeaders: true, selection: $selection)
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
    var sharedAlbums: [AlbumInfo] = []
    var showsSectionHeaders = false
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
                    if showsSectionHeaders { Text("My Albums") }
                }
            }
            if !sharedAlbums.isEmpty {
                Section("Shared Albums") {
                    ForEach(sharedAlbums) { AlbumRow(album: $0, selection: $selection) }
                }
            }
        }
    }
}

private struct AlbumRow: View {
    let album: AlbumInfo
    @Binding var selection: Set<String>
    @Environment(LibraryStore.self) private var store

    var body: some View {
        let alreadyAdded = store.contains(albumID: album.id)
        let isSelected = selection.contains(album.id)
        Button {
            if isSelected { selection.remove(album.id) } else { selection.insert(album.id) }
        } label: {
            HStack(spacing: 14) {
                AssetThumbnail(asset: album.keyAsset)
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(album.title).foregroundStyle(.primary)
                    Text(alreadyAdded ? "On your bookshelf" : "\(album.photoCount) photos")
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
        .disabled(alreadyAdded)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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
