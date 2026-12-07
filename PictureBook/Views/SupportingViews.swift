import SwiftUI
import Photos

/// Loads and shows a photo thumbnail sized to the space it's given.
struct AssetThumbnail: View {
    let asset: PHAsset?
    /// For book covers: if the photo is an open book's two-page spread, show only the left page.
    var showsLeftPageOfSpread = false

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
        let target = CGSize(width: size.width * displayScale, height: size.height * displayScale)
        // Show a quick low-quality image first, then sharpen when the full-quality one arrives.
        for await next in photos.thumbnails(for: asset, targetSize: target) {
            image = showsLeftPageOfSpread ? next.leftPageIfSpread() : next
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
