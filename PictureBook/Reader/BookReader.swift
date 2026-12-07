import SwiftUI
import Photos

/// A request to turn to a specific page. Each request has a unique id so the same page
/// can be requested twice in a row.
struct JumpRequest: Equatable {
    let id = UUID()
    let index: Int
    var animated: Bool = true
}

/// SwiftUI wrapper around `BookViewController`.
struct BookReader: UIViewControllerRepresentable {
    let content: BookContent
    let startIndex: Int
    /// The zoom to restore when the book opens. Only read when the reader is created.
    let initialZoom: ZoomState?
    let layoutMode: LayoutMode
    let isLiveTextMode: Bool
    let isTextFocusOn: Bool
    let bookmarkedAssetIDs: Set<String>
    let jumpRequest: JumpRequest?
    let imageManager: PHImageManager
    let onVisiblePagesChange: ([Int]) -> Void
    let onZoomChange: (ZoomState?) -> Void

    final class Coordinator {
        var lastJumpID: UUID?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> BookViewController {
        let controller = BookViewController(content: content, startIndex: startIndex, initialZoom: initialZoom, imageManager: imageManager)
        context.coordinator.lastJumpID = jumpRequest?.id
        configure(controller)
        return controller
    }

    func updateUIViewController(_ controller: BookViewController, context: Context) {
        controller.replaceContent(content)
        configure(controller)
        if let jumpRequest, jumpRequest.id != context.coordinator.lastJumpID {
            context.coordinator.lastJumpID = jumpRequest.id
            controller.go(to: jumpRequest.index, animated: jumpRequest.animated)
        }
    }

    private func configure(_ controller: BookViewController) {
        controller.onVisiblePagesChange = onVisiblePagesChange
        controller.onZoomChange = onZoomChange
        controller.layoutMode = layoutMode
        controller.isLiveTextMode = isLiveTextMode
        controller.isTextFocusOn = isTextFocusOn
        controller.bookmarkedAssetIDs = bookmarkedAssetIDs
    }
}
