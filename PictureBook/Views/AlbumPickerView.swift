import SwiftUI
import Photos

/// Lets the user choose which albums become books.
struct AlbumPickerView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(PhotoLibraryService.self) private var photos
    @Environment(\.dismiss) private var dismiss

    @State private var albums: [AlbumInfo] = []
    @State private var selection = Set<String>()
    @State private var isLoaded = false

    var body: some View {
        NavigationStack {
            List {
                let userAlbums = albums.filter { !$0.isSmartAlbum }
                let smartAlbums = albums.filter(\.isSmartAlbum)
                if !userAlbums.isEmpty {
                    Section("My Albums") {
                        ForEach(userAlbums) { row(for: $0) }
                    }
                }
                if !smartAlbums.isEmpty {
                    Section("Library") {
                        ForEach(smartAlbums) { row(for: $0) }
                    }
                }
            }
            .overlay {
                if !isLoaded {
                    ProgressView()
                } else if albums.isEmpty {
                    ContentUnavailableView("No Albums", systemImage: "rectangle.stack", description: Text("Create an album in the Photos app, then come back to add it."))
                }
            }
            .navigationTitle("Choose Albums")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(selection.isEmpty ? "Add" : "Add (\(selection.count))") {
                        store.addBooks(from: albums.filter { selection.contains($0.id) })
                        dismiss()
                    }
                    .disabled(selection.isEmpty)
                }
            }
            .task {
                guard !isLoaded else { return }
                albums = await photos.fetchAlbums()
                isLoaded = true
            }
        }
    }

    private func row(for album: AlbumInfo) -> some View {
        let alreadyAdded = store.contains(albumID: album.id)
        let isSelected = selection.contains(album.id)
        return Button {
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
