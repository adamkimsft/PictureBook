import UIKit
import Photos
import VisionKit

/// A zoomable photo that fills the whole reader area, shown on top of the book while zoomed in.
///
/// Zoom scale 1 means the photo fits the view. Panning past the left or right edge asks to
/// turn the page; pinching below fit (or double-tapping while zoomed) asks to leave zoom.
final class ZoomedPageView: UIView, UIScrollViewDelegate {
    enum Direction { case previous, next }

    var onZoomChange: ((ZoomState) -> Void)?
    var onRequestExit: (() -> Void)?
    var onRequestTurn: ((Direction) -> Void)?

    var isLiveTextHighlighted = false {
        didSet { updateHighlight() }
    }

    /// "Focus on Text": show only the page's text area. Takes effect at the next `show(asset:…)`.
    var focusOnText = false

    private(set) var asset: PHAsset?
    private let imageManager: PHImageManager
    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private var interaction: ImageAnalysisInteraction?

    private var requestID = PHInvalidImageRequestID
    private var needsImageRequest = false
    private var analysisTask: Task<Void, Never>?
    private var focusTask: Task<Void, Never>?

    /// Translation notes on the shown photo. They're drawn inside the image view, so they zoom with it.
    var notes: [TranslationNote] = [] {
        didSet { notesOverlay.notes = notes; updateNotesRenderScale() }
    }

    var showsNotes = true {
        didSet { notesOverlay.isHidden = !showsNotes }
    }

    /// Called when the Live Text selection changes.
    var onSelectionChange: (() -> Void)?
    /// Called when the reader hides, shows, or deletes a translation note.
    var onNoteAction: ((NoteAction) -> Void)?

    var hasTextSelection: Bool { interaction?.hasActiveTextSelection ?? false }

    private let notesOverlay = NotesOverlayView()
    private let touchRecorder = TouchRecorder(target: nil, action: nil)

    /// Applied at the next layout, once the view has a size.
    private var pendingState: ZoomState?
    private var layoutSize: CGSize = .zero
    private var wasAtLeadingEdge = false
    private var wasAtTrailingEdge = false

    static let maxScale: CGFloat = 8
    /// How far past an edge (in points) a drag must go to turn the page.
    private static let turnPullDistance: CGFloat = 50

    init(imageManager: PHImageManager) {
        self.imageManager = imageManager
        super.init(frame: .zero)
        backgroundColor = .pagePaper
        clipsToBounds = true

        scrollView.delegate = self
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = Self.maxScale
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = true // lets the user pull past an edge to turn the page
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.decelerationRate = .fast
        scrollView.frame = bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(scrollView)

        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        scrollView.addSubview(imageView)

        if ImageAnalyzer.isSupported {
            let interaction = ImageAnalysisInteraction()
            interaction.preferredInteractionTypes = .automatic
            interaction.delegate = self
            imageView.addInteraction(interaction)
            self.interaction = interaction
        }

        notesOverlay.frame = imageView.bounds
        notesOverlay.onAction = { [weak self] action in self?.onNoteAction?(action) }
        imageView.addSubview(notesOverlay)
        imageView.addGestureRecognizer(touchRecorder)

        scrollView.pinchGestureRecognizer?.addTarget(self, action: #selector(handlePinch(_:)))
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        isAccessibilityElement = true
        accessibilityTraits = .image
        accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "Next Page") { [weak self] _ in self?.onRequestTurn?(.next); return true },
            UIAccessibilityCustomAction(name: "Previous Page") { [weak self] _ in self?.onRequestTurn?(.previous); return true },
            UIAccessibilityCustomAction(name: "Exit Zoom") { [weak self] _ in self?.onRequestExit?(); return true },
        ]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit {
        if requestID != PHInvalidImageRequestID { imageManager.cancelImageRequest(requestID) }
        analysisTask?.cancel()
    }

    // MARK: Showing a page

    /// Shows a photo at the given zoom (or fitted, if `nil`). `placeholder` is shown until the
    /// sharper image arrives. `transition` slides the new page in from that side.
    func show(asset: PHAsset, pageNumber: Int, placeholder: UIImage?, state: ZoomState?, transition: Direction? = nil) {
        if let transition {
            let animation = CATransition()
            animation.type = .push
            animation.subtype = transition == .next ? .fromRight : .fromLeft
            animation.duration = 0.25
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(animation, forKey: "turn")
        }

        cancelImageWork()
        self.asset = asset
        imageView.image = placeholder
        updateNotesPlacement()
        interaction?.analysis = nil
        accessibilityLabel = "Zoomed photo, page \(pageNumber)"

        pendingState = state ?? ZoomState(scale: 1, centerX: 0.5, centerY: 0.5)
        layoutSize = .zero // force the photo to be fitted again for the new aspect ratio
        needsImageRequest = true
        setNeedsLayout()
        layoutIfNeeded()
    }

    /// The current zoom, in a form that can be saved and applied to other pages.
    var zoomState: ZoomState {
        // Measured against the current content (not `fitSize`), so it stays correct mid-resize.
        let content = scrollView.contentSize
        guard content.width > 0, content.height > 0 else { return pendingState ?? ZoomState(scale: 1, centerX: 0.5, centerY: 0.5) }
        let center = CGPoint(
            x: scrollView.contentOffset.x + scrollView.bounds.width / 2,
            y: scrollView.contentOffset.y + scrollView.bounds.height / 2
        )
        return ZoomState(
            scale: Double(scrollView.zoomScale),
            centerX: Double(min(max(center.x / content.width, 0), 1)),
            centerY: Double(min(max(center.y / content.height, 0), 1))
        )
    }

    var zoomScale: CGFloat { scrollView.zoomScale }

    /// The size of the photo when it fits the view (zoom scale 1).
    var fitSize: CGSize {
        guard let asset, asset.pixelWidth > 0, asset.pixelHeight > 0 else { return bounds.size }
        // With Focus on Text the photo is cropped, so use the shown image's shape (or the crop's,
        // if it's known before the image arrives).
        let shape = focusOnText
            ? imageView.image?.size ?? TextFocusLoader.shared.focusedPixelSize(of: asset)
            : CGSize(width: asset.pixelWidth, height: asset.pixelHeight)
        return shape.aspectFit(in: bounds.size)
    }

    // MARK: Interactive entry

    /// While the reader is pinching into a page, the zoom may go below fit so the photo can
    /// grow smoothly from its size on the page.
    var allowsZoomBelowFit = false {
        didSet { scrollView.minimumZoomScale = allowsZoomBelowFit ? 0.1 : 1 }
    }

    /// Zooms to `scale` while keeping the photo point `unitPoint` (fractions of its size) under `location`.
    func setZoom(_ scale: CGFloat, keeping unitPoint: CGPoint, at location: CGPoint) {
        layoutIfNeeded()
        scrollView.zoomScale = scale
        centerContent()
        let content = scrollView.contentSize
        setClampedOffset(CGPoint(x: unitPoint.x * content.width - location.x, y: unitPoint.y * content.height - location.y))
    }

    /// Ends an interactive entry, settling at fit if the pinch stopped below it.
    func settleAfterEntry() {
        allowsZoomBelowFit = false
        if scrollView.zoomScale < 1 { apply(ZoomState(scale: 1, centerX: 0.5, centerY: 0.5)) }
        onZoomChange?(zoomState)
    }

    /// Moves to the mirror-image spot across the photo: same zoom, same height, and the same
    /// distance from the opposite side edge. On a two-page spread that's the matching place on
    /// the facing page. Doing it twice returns to where you were.
    func mirrorHorizontally() {
        let state = zoomState
        move(to: ZoomState(scale: state.scale, centerX: 1 - state.centerX, centerY: state.centerY))
    }

    /// Animates to another spot on the same photo, and reports the new zoom.
    func move(to state: ZoomState) {
        UIView.animate(withDuration: 0.3, delay: 0, options: .curveEaseInOut) {
            self.apply(state)
        }
        onZoomChange?(zoomState)
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }
        if bounds.size != layoutSize {
            // Keep the same part of the photo in view across rotations and size changes.
            let state = pendingState ?? (layoutSize == .zero ? nil : zoomState)
            layoutSize = bounds.size
            scrollView.zoomScale = 1
            imageView.frame = CGRect(origin: .zero, size: fitSize)
            scrollView.contentSize = fitSize
            apply(state ?? ZoomState(scale: 1, centerX: 0.5, centerY: 0.5))
            pendingState = nil
            interaction?.setContentsRectNeedsUpdate()
            updateNotesRenderScale()
        }
        if needsImageRequest { requestImage() }
    }

    private func apply(_ state: ZoomState) {
        let scale = min(max(CGFloat(state.scale), scrollView.minimumZoomScale), scrollView.maximumZoomScale)
        scrollView.zoomScale = scale
        centerContent()
        let content = scrollView.contentSize
        setClampedOffset(CGPoint(
            x: CGFloat(state.centerX) * content.width - scrollView.bounds.width / 2,
            y: CGFloat(state.centerY) * content.height - scrollView.bounds.height / 2
        ))
    }

    /// Centers the photo when it's smaller than the view in either direction.
    private func centerContent() {
        let bounds = scrollView.bounds.size
        let content = scrollView.contentSize
        let horizontal = max(0, (bounds.width - content.width) / 2)
        let vertical = max(0, (bounds.height - content.height) / 2)
        scrollView.contentInset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
    }

    private var offsetRange: (x: ClosedRange<CGFloat>, y: ClosedRange<CGFloat>) {
        let inset = scrollView.contentInset
        let content = scrollView.contentSize
        let bounds = scrollView.bounds.size
        let minX = -inset.left, maxX = max(minX, content.width - bounds.width + inset.right)
        let minY = -inset.top, maxY = max(minY, content.height - bounds.height + inset.bottom)
        return (minX...maxX, minY...maxY)
    }

    private func setClampedOffset(_ offset: CGPoint) {
        let range = offsetRange
        scrollView.contentOffset = CGPoint(
            x: min(max(offset.x, range.x.lowerBound), range.x.upperBound),
            y: min(max(offset.y, range.y.lowerBound), range.y.upperBound)
        )
    }

    // MARK: Gestures

    @objc private func handlePinch(_ pinch: UIPinchGestureRecognizer) {
        // Pinching well below fit leaves zoom, like closing a photo in Photos.
        if pinch.state == .ended, scrollView.zoomScale < scrollView.minimumZoomScale * 0.85 {
            onRequestExit?()
        }
    }

    @objc private func handleDoubleTap(_ tap: UITapGestureRecognizer) {
        if scrollView.zoomScale > 1.01 {
            onRequestExit?()
            return
        }
        // At fit: zoom in on the tapped point.
        let point = tap.location(in: imageView)
        let scale: CGFloat = 2.5
        let size = CGSize(width: scrollView.bounds.width / scale, height: scrollView.bounds.height / scale)
        scrollView.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }

    // MARK: UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerContent()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        if !allowsZoomBelowFit { onZoomChange?(zoomState) }
        updateNotesRenderScale()
    }

    // MARK: Translation notes

    /// Where the selected text is and what it says, ready to translate. `nil` if nothing's selected
    /// or the selection couldn't be found on the photo.
    func captureSelection() async -> TranslationDraft? {
        guard let asset, let interaction, interaction.hasActiveTextSelection,
              let image = imageView.image, let cgImage = image.cgImage else { return nil }
        let text = interaction.selectedText
        // The image fills the image view exactly (no letterboxing), so a touch maps directly.
        let bounds = imageView.bounds.size
        let touched = touchRecorder.lastLocation.flatMap { location in
            bounds.width > 0 && bounds.height > 0 ? CGPoint(x: location.x / bounds.width, y: location.y / bounds.height) : nil
        }
        guard let found = await TextLocator.locate(text, in: cgImage, near: touched) else { return nil }
        let crop = notesOverlay.crop
        let rect = CGRect(x: crop.minX + found.minX * crop.width, y: crop.minY + found.minY * crop.height,
                          width: found.width * crop.width, height: found.height * crop.height)
        return TranslationDraft(assetID: asset.localIdentifier, rect: rect, text: text)
    }

    func resetTextSelection() {
        interaction?.resetTextSelection()
    }

    /// Tells the notes which part of the photo is shown and its shape, after the image changes.
    private func updateNotesPlacement() {
        notesOverlay.imageSize = imageView.image?.size ?? fitSize
        notesOverlay.crop = (focusOnText ? asset.flatMap { TextFocusLoader.shared.focusCrop(for: $0) } : nil)
            ?? CGRect(x: 0, y: 0, width: 1, height: 1)
    }

    /// Zooming scales the notes up rather than redrawing them, so re-render them sharply.
    private func updateNotesRenderScale() {
        let screenScale = window?.screen.scale ?? traitCollection.displayScale
        notesOverlay.setRenderScale(max(1, scrollView.zoomScale) * screenScale)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        let range = offsetRange.x
        wasAtLeadingEdge = scrollView.contentOffset.x <= range.lowerBound + 1
        wasAtTrailingEdge = scrollView.contentOffset.x >= range.upperBound - 1
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        // Turn the page only if the drag started at an edge and pulled past it.
        let range = offsetRange.x
        let x = scrollView.contentOffset.x
        let pulledBack = x < range.lowerBound - Self.turnPullDistance || (x < range.lowerBound && velocity.x < -0.5)
        let pulledForward = x > range.upperBound + Self.turnPullDistance || (x > range.upperBound && velocity.x > 0.5)
        let direction: Direction? = wasAtLeadingEdge && pulledBack ? .previous : wasAtTrailingEdge && pulledForward ? .next : nil
        guard let direction else { return }
        DispatchQueue.main.async { [weak self] in self?.onRequestTurn?(direction) }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { onZoomChange?(zoomState) }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        onZoomChange?(zoomState)
    }

    // MARK: Image loading

    private func requestImage() {
        guard let asset, bounds.width > 0 else { return }
        needsImageRequest = false
        // Enough pixels to stay sharp when zoomed in, but no more than the original has.
        let screenScale = window?.screen.scale ?? traitCollection.displayScale
        let fit = fitSize
        var target = CGSize(width: fit.width * screenScale * 4, height: fit.height * screenScale * 4)
        if focusOnText {
            // Only the cropped part is shown, so scale up for it to get those pixels, but cap the
            // size worked on: the margin cleanup holds a few full-size buffers in memory.
            let focused = TextFocusLoader.shared.focusedPixelSize(of: asset)
            target.width *= CGFloat(asset.pixelWidth) / max(focused.width, 1)
            target.height *= CGFloat(asset.pixelHeight) / max(focused.height, 1)
            let cap = 3000 / max(target.width, target.height)
            if cap < 1 { target = CGSize(width: target.width * cap, height: target.height * cap) }
        }
        target = CGSize(width: min(CGFloat(asset.pixelWidth), target.width), height: min(CGFloat(asset.pixelHeight), target.height))

        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true

        let assetID = asset.localIdentifier
        requestID = imageManager.requestImage(for: asset, targetSize: target, contentMode: .aspectFit, options: options) { [weak self] image, info in
            let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
            DispatchQueue.main.async {
                guard let self, self.asset?.localIdentifier == assetID else { return }
                if !isDegraded { self.requestID = PHInvalidImageRequestID }
                guard let image else { return }
                if self.focusOnText {
                    self.handleForFocus(image, isDegraded: isDegraded, of: asset)
                    return
                }
                // Keep the placeholder (often sharper) rather than a blurry first pass.
                if !(isDegraded && self.imageView.image != nil) {
                    self.imageView.image = image
                    self.interaction?.setContentsRectNeedsUpdate()
                    self.updateNotesPlacement()
                }
                if !isDegraded { self.analyze(image) }
            }
        }
    }

    /// With Focus on Text: crops (and cleans) each delivered image before showing it.
    private func handleForFocus(_ image: UIImage, isDegraded: Bool, of asset: PHAsset) {
        if isDegraded {
            // Only a quick crop, and only if nothing better is showing yet.
            if imageView.image == nil, let quick = TextFocusLoader.shared.quickFocusedImage(image, for: asset) {
                showRefitting(quick)
            }
            return
        }
        focusTask?.cancel()
        focusTask = Task { [weak self] in
            let focused = await TextFocusLoader.shared.focusedImage(image, for: asset)
            guard !Task.isCancelled, let self, self.asset?.localIdentifier == asset.localIdentifier else { return }
            self.focusTask = nil
            self.showRefitting(focused)
            self.analyze(focused)
        }
    }

    /// Shows an image, re-fitting the layout (keeping the zoom) if its shape differs from what's
    /// laid out, as happens when a photo's crop wasn't known until its image arrived.
    private func showRefitting(_ image: UIImage) {
        let laidOut = imageView.bounds.size
        imageView.image = image
        interaction?.setContentsRectNeedsUpdate()
        updateNotesPlacement()
        guard laidOut.width > 0, laidOut.height > 0, image.size.height > 0 else { return }
        let change = abs(image.size.width / image.size.height - laidOut.width / laidOut.height) / (laidOut.width / laidOut.height)
        if change > 0.01 {
            pendingState = zoomState
            layoutSize = .zero
            setNeedsLayout()
        }
    }

    private func cancelImageWork() {
        if requestID != PHInvalidImageRequestID {
            imageManager.cancelImageRequest(requestID)
            requestID = PHInvalidImageRequestID
        }
        analysisTask?.cancel()
        analysisTask = nil
        focusTask?.cancel()
        focusTask = nil
    }

    // MARK: Live Text

    private func analyze(_ image: UIImage) {
        guard let interaction else { return }
        analysisTask?.cancel()
        analysisTask = Task { [weak self] in
            let configuration = ImageAnalyzer.Configuration([.text, .machineReadableCode])
            guard let analysis = try? await ZoomedPageView.analyzer.analyze(image, configuration: configuration),
                  !Task.isCancelled, let self else { return }
            interaction.analysis = analysis
            self.updateHighlight()
        }
    }

    private func updateHighlight() {
        guard let interaction else { return }
        interaction.selectableItemsHighlighted = isLiveTextHighlighted && interaction.analysis != nil
    }

    private static let analyzer = ImageAnalyzer()
}

extension ZoomedPageView: ImageAnalysisInteractionDelegate {
    func textSelectionDidChange(_ interaction: ImageAnalysisInteraction) {
        onSelectionChange?()
    }
}

extension CGSize {
    /// This size scaled to fit inside `bounds`, keeping its aspect ratio.
    func aspectFit(in bounds: CGSize) -> CGSize {
        guard width > 0, height > 0 else { return .zero }
        let scale = min(bounds.width / width, bounds.height / height)
        return CGSize(width: width * scale, height: height * scale)
    }
}
