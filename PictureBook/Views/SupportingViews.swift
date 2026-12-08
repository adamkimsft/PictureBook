import SwiftUI
import Photos

/// Loads and shows a photo thumbnail sized to the space it's given.
struct AssetThumbnail: View {
    let asset: PHAsset?
    /// For book covers: show the Focus on Text version of the photo (without the hands holding
    /// the book) and, if it's a two-page spread, only its left page.
    var isBookCover = false

    @Environment(PhotoLibraryService.self) private var photos
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    private struct LoadKey: Equatable {
        let assetID: String?
        let size: CGSize
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Rectangle().fill(Color.paper)
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                } else {
                    Image(systemName: "photo")
                        .foregroundStyle(.tertiary)
                }
            }
            .task(id: LoadKey(assetID: asset?.localIdentifier, size: proxy.size)) {
                await load(size: proxy.size)
            }
        }
    }

    private func load(size: CGSize) async {
        guard let asset, size.width > 0, size.height > 0 else {
            image = nil
            return
        }
        var target = CGSize(width: size.width * displayScale, height: size.height * displayScale)
        if isBookCover, !TextFocusLoader.shared.hasAnalysis(for: asset) {
            // Finding the text needs more detail than a cover-sized image has (the result is
            // saved, so this only happens the first time).
            let boost = max(1, 1200 / min(target.width, target.height))
            target = CGSize(width: target.width * boost, height: target.height * boost)
        }
        // Show a quick low-quality image first, then sharpen when the full-quality one arrives.
        var latest: UIImage?
        for await next in photos.thumbnails(for: asset, targetSize: target) {
            latest = next
            // Covers: a quick left-page crop now; the cleaned-up version follows below.
            image = isBookCover ? next.leftPageIfSpread() : next
        }
        if isBookCover, let latest, !Task.isCancelled {
            let cover = await TextFocusLoader.shared.coverImage(latest, for: asset)
            if !Task.isCancelled { image = cover }
        }
    }
}

/// First-run screen that explains why PictureBook needs photo access.
struct PermissionView: View {
    @Environment(PhotoLibraryService.self) private var photos
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            Image(systemName: "book.pages.fill")
                .font(.system(size: 72))
                .foregroundStyle(.tint)
            Text("PictureBook")
                .font(.system(.largeTitle, design: .serif).bold())
            Text("Turn your photo albums into books you can page through, bookmark, and read text from.")
                .font(.body)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 32)
            Spacer()
            if photos.authorization == .notDetermined {
                Button {
                    Task { await photos.requestAccess() }
                } label: {
                    Text("Allow Photo Access").frame(maxWidth: 320)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            } else {
                Text("PictureBook doesn't have access to your photos. You can turn it on in Settings.")
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 32)
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                } label: {
                    Text("Open Settings").frame(maxWidth: 320)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            Spacer().frame(height: 24)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.paper.ignoresSafeArea())
    }
}
