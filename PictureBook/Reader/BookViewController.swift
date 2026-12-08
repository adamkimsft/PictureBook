import UIKit
import Photos

/// Hosts a page-curl `UIPageViewController` and switches between a single page and a
/// two-page spread (spine in the middle, like an open book).
///
/// The spine location of a `UIPageViewController` is fixed when it is created, so changing
/// layout rebuilds the page controller while keeping the reader on the same photo.
///
/// Pinching a page zooms in: the photo is shown in a `ZoomedPageView` that fills this whole
/// view (hiding the book) until the reader zooms back out.
final class BookViewController: UIViewController, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    private(set) var content: BookContent
    private let imageManager: PHImageManager

    /// Called with the indices of the photos currently on screen (one or two).
    var onVisiblePagesChange: (([Int]) -> Void)?

    /// Called when the reader zooms, pans, or leaves zoom (`nil`), so the state can be saved.
    var onZoomChange: ((ZoomState?) -> Void)?

    private var zoomView: ZoomedPageView?
    /// The page shown while zoomed.
    private var zoomIndex = 0
    /// The zoom applied to every page while zoomed; also restored when the book reopens.
    private var zoomState: ZoomState?
    private var pinchGesture: UIPinchGestureRecognizer?
    /// While pinching into a page: the photo point under the fingers and the photo's width on the page.
    private var pinchEntry: (unitPoint: CGPoint, pageWidth: CGFloat)?

    var layoutMode: LayoutMode = .automatic {
        didSet { if oldValue != layoutMode { rebuildIfNeeded(force: false) } }
    }

    /// Live Text mode highlights text on the visible pages and pauses page turning so
    /// touches go to text selection instead of the page curl.
    var isLiveTextMode = false {
        didSet { if oldValue != isLiveTextMode { applyLiveTextMode() } }
    }

    var bookmarkedAssetIDs: Set<String> = [] {
        didSet { if oldValue != bookmarkedAssetIDs { refreshBookmarks() } }
    }

    /// "Focus on Text": show only each page's text area, without the hands holding the book.
    /// The book's translation notes (each page shows the ones on its photo).
    var notes: [TranslationNote] = [] {
        didSet { if oldValue != notes { refreshNotes() } }
    }

    var showsNotes = true {
        didSet { if oldValue != showsNotes { refreshNotes() } }
    }

    /// Called with whether any text is selected (with Live Text) on the visible pages.
    var onSelectionChange: ((Bool) -> Void)?
    /// Called when the reader hides, shows, or deletes a translation note.
    var onNoteAction: ((NoteAction) -> Void)?

    /// In landscape the book reaches all the way down to the reader's bottom strip.
    var fillsToBottom = false {
        didSet {
            guard oldValue != fillsToBottom else { return }
            pageController?.view.frame = pageFrame
            visiblePages.forEach { $0.fillsToBottom = fillsToBottom }
        }
    }

    /// Where the page-curl view sits: a small margin around the book, except at the bottom in landscape.
    private var pageFrame: CGRect {
        view.bounds.inset(by: UIEdgeInsets(top: 6, left: 10, bottom: fillsToBottom ? 0 : 6, right: 10))
    }

    var isTextFocusOn = false {
        didSet { if oldValue != isTextFocusOn { applyTextFocus() } }
    }

    private var pageController: UIPageViewController?
    private var isSpread = false
    /// The photo the reader is "on". In a spread, this is the left-hand page after a turn.
    private var anchorIndex: Int

    init(content: BookContent, startIndex: Int, initialZoom: ZoomState?, imageManager: PHImageManager) {
        self.content = content
        self.imageManager = imageManager
        self.anchorIndex = max(0, min(startIndex, content.count - 1))
        self.zoomState = initialZoom
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        view.addGestureRecognizer(pinch)
        pinchGesture = pinch
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Covers first layout and rotation (automatic mode flips between single and spread).
        rebuildIfNeeded(force: false)
    }

    // MARK: Public API

    func go(to index: Int, animated: Bool) {
        guard content.count > 0, let pageController else { return }
        let target = max(0, min(index, content.count - 1))
        if let zoomView {
            // Stay zoomed, showing the new page with the same zoom.
            guard target != zoomIndex, let asset = content.asset(at: target) else { return }
            let direction: ZoomedPageView.Direction = target > zoomIndex ? .next : .previous
            zoomIndex = target
            anchorIndex = target
            zoomView.show(asset: asset, pageNumber: target + 1, placeholder: nil, state: zoomState, transition: animated ? direction : nil)
            refreshNotes() // the zoomed photo changed
            notifyVisiblePages()
            return
        }
        let currentFirst = visiblePages.first?.pageIndex ?? anchorIndex
        let targetFirst = isSpread ? target - target % 2 : target
        anchorIndex = targetFirst
        guard targetFirst != currentFirst else { return }

        let direction: UIPageViewController.NavigationDirection = targetFirst > currentFirst ? .forward : .reverse
        pageController.setViewControllers(pages(forAnchor: targetFirst), direction: direction, animated: animated, completion: nil)
        applyLiveTextMode()
        notifyVisiblePages()
    }

    /// While zoomed: jumps to the mirror-image spot on the photo (see `ZoomedPageView.mirrorHorizontally`).
    func mirrorZoom() {
        zoomView?.mirrorHorizontally()
    }

    /// While zoomed: moves half a column along the reading order, mirrored top to bottom.
    ///
    /// The book reads as a sequence of columns, each with a top and bottom half: a two-page spread
    /// (a landscape photo) has a left and a right column; a single page (portrait photo) has one;
    /// and a spread zoomed near its center counts as one column too. From a bottom half this goes
    /// to the top of the next column; from a top half, to the bottom of the previous one. So on a
    /// spread: left-bottom → right-top and right-top → left-bottom on the same photo, right-bottom →
    /// the next photo's top, left-top → the previous photo's bottom.
    ///
    /// The vertical position is mirrored. Between photos of the same shape, the zoom stays the same
    /// and the horizontal position is kept relative to the column's outer edge (as with Mirror Zoom).
    /// Between a single page and a spread, the same fraction of the page's width stays in view,
    /// centered on the page. Does nothing past the first or last photo.
    func mirrorZoomDiagonally() {
        guard let zoomView, let asset = content.asset(at: zoomIndex) else { return }
        let state = zoomView.zoomState
        let column = readingColumn(of: asset, atX: state.centerX)
        let goingForward = state.centerY >= 0.5 // from the bottom half, on to the next column's top

        // Where to go: the other column of this spread, or the nearest column of the next or previous photo.
        let targetIndex: Int
        let targetColumn: ReadingColumn
        switch (column, goingForward) {
        case (.left, true):
            (targetIndex, targetColumn) = (zoomIndex, .right)
        case (.right, false):
            (targetIndex, targetColumn) = (zoomIndex, .left)
        default:
            targetIndex = zoomIndex + (goingForward ? 1 : -1)
            guard targetIndex >= 0, targetIndex < content.count, let next = content.asset(at: targetIndex) else { return }
            if !isSpread(next) || (column == .whole && isSpread(asset)) {
                // A single page; or, from a spread viewed centered, stay centered on the next one.
                targetColumn = .whole
            } else {
                targetColumn = goingForward ? .left : .right
            }
        }
        guard let targetAsset = content.asset(at: targetIndex) else { return }

        let target: ZoomState
        if isSpread(asset) == isSpread(targetAsset) {
            // Same shape of photo: the same zoom, mirrored top to bottom, and at the same place
            // across the column (measured from its outer edge).
            target = ZoomState(
                scale: state.scale,
                centerX: targetColumn.centerX(across: column.positionAcross(state.centerX)),
                centerY: 1 - state.centerY
            )
        } else {
            // Between a single page and a spread: show the same fraction of the page's width,
            // centered on the page. E.g. seeing 90% of a portrait page's width → 90% of the left
            // page of the next spread (45% of the whole photo), centered on that page.
            let viewWidth = zoomView.bounds.width
            let shownWidth = fittedWidth(of: asset) * CGFloat(state.scale) * column.widthFraction
            let shownFraction = shownWidth > 0 ? min(1, viewWidth / shownWidth) : 1
            let targetColumnWidth = fittedWidth(of: targetAsset) * targetColumn.widthFraction
            let scale = targetColumnWidth > 0 ? viewWidth / (targetColumnWidth * shownFraction) : CGFloat(state.scale)
            target = ZoomState(
                scale: Double(min(max(scale, 1), ZoomedPageView.maxScale)),
                centerX: targetColumn.centerX(across: 0.5),
                centerY: 1 - state.centerY
            )
        }

        if targetIndex == zoomIndex {
            zoomView.move(to: target)
        } else {
            zoomState = target // `go(to:)` shows the new photo with this zoom
            onZoomChange?(target)
            go(to: targetIndex, animated: true)
        }
    }

    /// A column of reading on a photo: one page of a spread, or the whole photo.
    private enum ReadingColumn {
        case left, right, whole

        /// The column's width as a fraction of the photo's.
        var widthFraction: CGFloat { self == .whole ? 1 : 0.5 }

        /// Where `x` (a fraction of the photo's width) lies across the column, from its outer
        /// edge (0) to its inner edge (1), so 0.5 is the column's middle. For the whole photo,
        /// from its left edge.
        func positionAcross(_ x: Double) -> Double {
            switch self {
            case .left: x / 0.5
            case .right: (1 - x) / 0.5
            case .whole: x
            }
        }

        /// The photo x for a position across the column (the inverse of `positionAcross`).
        func centerX(across position: Double) -> Double {
            let position = min(max(position, 0), 1)
            switch self {
            case .left: return position * 0.5
            case .right: return 1 - position * 0.5
            case .whole: return position
            }
        }
    }

    /// Whether a photo shows two pages side by side (an open book), judged by its shape.
    private func isSpread(_ asset: PHAsset) -> Bool {
        asset.pixelWidth > asset.pixelHeight
    }

    /// Which column `x` (a fraction of the photo's width) is in. Near the middle of a spread,
    /// the view takes in both pages, so it counts as one column.
    private func readingColumn(of asset: PHAsset, atX x: Double) -> ReadingColumn {
        guard isSpread(asset), abs(x - 0.5) >= 0.1 else { return .whole }
        return x < 0.5 ? .left : .right
    }

    /// The photo's width when fitted in the zoomed view (as shown, including any Focus on Text crop).
    private func fittedWidth(of asset: PHAsset) -> CGFloat {
        let shape = isTextFocusOn
            ? TextFocusLoader.shared.focusedPixelSize(of: asset)
            : CGSize(width: asset.pixelWidth, height: asset.pixelHeight)
        return shape.aspectFit(in: zoomView?.bounds.size ?? view.bounds.size).width
    }

    func replaceContent(_ newContent: BookContent) {
        guard newContent !== content else { return }
        let currentAssetID = content.assetID(at: zoomView != nil ? zoomIndex : anchorIndex)
        content = newContent
        anchorIndex = currentAssetID.flatMap { newContent.index(ofAssetID: $0) }
            ?? max(0, min(anchorIndex, newContent.count - 1))
        rebuildIfNeeded(force: true)
        if let zoomView {
            // Keep zooming on the same photo if it's still in the album.
            if let asset = newContent.asset(at: anchorIndex) {
                zoomIndex = anchorIndex
                if asset.localIdentifier != zoomView.asset?.localIdentifier {
                    zoomView.show(asset: asset, pageNumber: zoomIndex + 1, placeholder: nil, state: zoomState)
                    refreshNotes() // the zoomed photo changed
                }
                notifyVisiblePages()
            } else {
                exitZoom(animated: false)
            }
        }
    }

    // MARK: Building

    private func wantsSpread(for size: CGSize) -> Bool {
        guard content.count > 1 else { return false }
        switch layoutMode {
        case .single: return false
        case .spread: return true
        case .automatic: return size.width > size.height
        }
    }

    private func rebuildIfNeeded(force: Bool) {
        guard isViewLoaded, view.bounds.width > 0, view.bounds.height > 0 else { return }
        let spread = wantsSpread(for: view.bounds.size)
        guard force || pageController == nil || spread != isSpread else { return }
        isSpread = spread
        buildPageController()
    }

    private func buildPageController() {
        let spine: UIPageViewController.SpineLocation = isSpread ? .mid : .min
        let pvc = UIPageViewController(
            transitionStyle: .pageCurl,
            navigationOrientation: .horizontal,
            options: [.spineLocation: NSNumber(value: spine.rawValue)]
        )
        pvc.isDoubleSided = isSpread // required for a mid spine
        pvc.dataSource = self
        pvc.delegate = self
        pvc.view.backgroundColor = .clear
        pvc.setViewControllers(pages(forAnchor: anchorIndex), direction: .forward, animated: false, completion: nil)

        let old = pageController
        addChild(pvc)
        pvc.view.frame = pageFrame
        pvc.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(pvc.view)
        pvc.didMove(toParent: self)

        if let old {
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
        }
        pageController = pvc

        if let zoomView {
            // Rebuilt (e.g. on rotation) while zoomed: keep the zoomed photo on top.
            pvc.view.isHidden = true
            view.bringSubviewToFront(zoomView)
        } else if old == nil, let zoomState {
            // First build: the book was zoomed when it was last closed.
            enterZoom(at: anchorIndex, state: zoomState, placeholder: nil)
        }
        applyLiveTextMode()
        notifyVisiblePages()
    }

    /// In a spread the left page always has an even index: (0,1), (2,3), …
    private func pages(forAnchor anchor: Int) -> [UIViewController] {
        let index = max(0, min(anchor, max(content.count - 1, 0)))
        if isSpread {
            let left = index - index % 2
            return [makePage(left), makePage(left + 1)]
        }
        return [makePage(index)]
    }

    private func makePage(_ index: Int) -> PageViewController {
        let side: PageSide = isSpread ? (index % 2 == 0 ? .left : .right) : .single
        let asset = content.asset(at: index) // nil for the blank page that ends an odd-length book
        let page = PageViewController(pageIndex: index, asset: asset, side: side, pageCount: content.count,
                                      imageManager: imageManager, focusOnText: isTextFocusOn)
        page.isBookmarked = asset.map { bookmarkedAssetIDs.contains($0.localIdentifier) } ?? false
        page.isLiveTextHighlighted = isLiveTextMode
        page.fillsToBottom = fillsToBottom
        page.notes = asset.map { notes(on: $0) } ?? []
        page.showsNotes = showsNotes
        page.onSelectionChange = { [weak self] in self?.selectionChanged() }
        page.onNoteAction = { [weak self] action in self?.onNoteAction?(action) }
        return page
    }

    /// A spread needs an even number of pages, so odd-length books get one blank page at the end.
    private var pageLimit: Int {
        isSpread ? content.count + content.count % 2 : content.count
    }

    private var visiblePages: [PageViewController] {
        pageController?.viewControllers?.compactMap { $0 as? PageViewController } ?? []
    }

    // MARK: State updates

    private func applyLiveTextMode() {
        pageController?.gestureRecognizers.forEach { $0.isEnabled = !isLiveTextMode }
        visiblePages.forEach { $0.isLiveTextHighlighted = isLiveTextMode }
        zoomView?.isLiveTextHighlighted = isLiveTextMode
    }

    /// Pages are built with the setting, so rebuild them (and re-show the zoomed photo).
    private func applyTextFocus() {
        rebuildIfNeeded(force: true)
        if let zoomView, let asset = content.asset(at: zoomIndex) {
            zoomView.focusOnText = isTextFocusOn
            zoomView.show(asset: asset, pageNumber: zoomIndex + 1, placeholder: nil, state: zoomState)
            refreshNotes() // the zoomed photo changed
        }
    }

    // MARK: Translation notes

    private func notes(on asset: PHAsset) -> [TranslationNote] {
        notes.filter { $0.assetID == asset.localIdentifier }
    }

    private func refreshNotes() {
        for page in visiblePages {
            page.notes = page.asset.map { notes(on: $0) } ?? []
            page.showsNotes = showsNotes
        }
        if let zoomView {
            zoomView.notes = zoomView.asset.map { notes(on: $0) } ?? []
            zoomView.showsNotes = showsNotes
        }
    }

    private func selectionChanged() {
        let hasSelection = zoomView?.hasTextSelection ?? visiblePages.contains { $0.hasTextSelection }
        // Deliver asynchronously so SwiftUI state isn't modified during a view update.
        DispatchQueue.main.async { [weak self] in
            self?.onSelectionChange?(hasSelection)
        }
    }

    /// The current Live Text selection, located on its photo and ready to translate, or `nil` if
    /// there's no selection or it couldn't be found. Clears the selection once captured.
    func captureSelection() async -> TranslationDraft? {
        if let zoomView {
            let draft = await zoomView.captureSelection()
            if draft != nil { zoomView.resetTextSelection() }
            return draft
        }
        guard let page = visiblePages.first(where: \.hasTextSelection) else { return nil }
        let draft = await page.captureSelection()
        if draft != nil { page.resetTextSelection() }
        return draft
    }

    private func refreshBookmarks() {
        for page in visiblePages {
            page.isBookmarked = page.asset.map { bookmarkedAssetIDs.contains($0.localIdentifier) } ?? false
        }
    }

    private func notifyVisiblePages() {
        selectionChanged() // a selection doesn't survive a page turn or zoom change
        let indices = zoomView != nil ? [zoomIndex] : visiblePages.map(\.pageIndex).filter { $0 < content.count }
        // Deliver asynchronously so SwiftUI state isn't modified during a view update.
        DispatchQueue.main.async { [weak self] in
            self?.onVisiblePagesChange?(indices)
        }
    }

    // MARK: Zoom

    /// Pinching a page zooms into it, growing the photo smoothly from its size on the page.
    @objc private func handlePinch(_ pinch: UIPinchGestureRecognizer) {
        let location = pinch.location(in: view)
        switch pinch.state {
        case .began:
            guard zoomView == nil, pinch.scale > 1,
                  let page = visiblePages.first(where: { $0.view.convert($0.view.bounds, to: view).contains(location) }),
                  page.asset != nil else {
                return
            }
            let frame = page.photoFrame(in: view)
            guard frame.width > 0, frame.height > 0 else { return }
            // Stop the page curl from reacting to the same touches.
            pageController?.gestureRecognizers.forEach { $0.isEnabled = false }
            pinchEntry = (
                CGPoint(x: min(max((location.x - frame.minX) / frame.width, 0), 1),
                        y: min(max((location.y - frame.minY) / frame.height, 0), 1)),
                frame.width
            )
            enterZoom(at: page.pageIndex, state: nil, placeholder: page.displayedImage)
            zoomView?.allowsZoomBelowFit = true
            zoomView?.alpha = 0
            fallthrough
        case .changed:
            guard let entry = pinchEntry, let zoomView else { return }
            let fitWidth = zoomView.fitSize.width
            guard fitWidth > 0 else { return }
            let scale = entry.pageWidth * pinch.scale / fitWidth
            zoomView.setZoom(scale, keeping: entry.unitPoint, at: location)
            // Fade the full-area view in as the photo grows past its size on the page.
            zoomView.alpha = min(1, max(0, (pinch.scale - 1) * 4))
        case .ended, .cancelled, .failed:
            guard pinchEntry != nil, let zoomView else { return }
            pinchEntry = nil
            if pinch.state != .ended || zoomView.zoomScale < 1 {
                // Didn't pinch far enough to fill the reader: go back to the book.
                exitZoom(animated: true)
            } else {
                UIView.animate(withDuration: 0.15) { zoomView.alpha = 1 }
                zoomView.settleAfterEntry()
                pinchGesture?.isEnabled = false
                applyLiveTextMode()
            }
        default:
            break
        }
    }

    private func enterZoom(at index: Int, state: ZoomState?, placeholder: UIImage?) {
        guard zoomView == nil, let asset = content.asset(at: index) else { return }
        let zoomView = ZoomedPageView(imageManager: imageManager)
        zoomView.frame = view.bounds
        zoomView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        zoomView.onZoomChange = { [weak self] state in
            self?.zoomState = state
            self?.onZoomChange?(state)
        }
        zoomView.onRequestExit = { [weak self] in self?.exitZoom(animated: true) }
        zoomView.onRequestTurn = { [weak self] direction in
            guard let self else { return }
            self.go(to: self.zoomIndex + (direction == .next ? 1 : -1), animated: true)
        }
        zoomView.isLiveTextHighlighted = isLiveTextMode
        zoomView.focusOnText = isTextFocusOn
        zoomView.showsNotes = showsNotes
        zoomView.onSelectionChange = { [weak self] in self?.selectionChanged() }
        zoomView.onNoteAction = { [weak self] action in self?.onNoteAction?(action) }
        view.addSubview(zoomView)
        self.zoomView = zoomView
        zoomIndex = index
        anchorIndex = index
        zoomView.show(asset: asset, pageNumber: index + 1, placeholder: placeholder, state: state)
        refreshNotes() // the zoomed photo changed
        pageController?.view.isHidden = true
        // From here the zoomed view handles pinches itself. During a pinch-to-enter, wait until
        // it ends: disabling the recognizer now would cancel the pinch driving the zoom.
        if pinchEntry == nil { pinchGesture?.isEnabled = false }
        notifyVisiblePages()
    }

    private func exitZoom(animated: Bool) {
        guard let zoomView else { return }
        self.zoomView = nil
        pinchEntry = nil
        zoomState = nil
        onZoomChange?(nil)

        // Return the book to the page that was zoomed.
        if let pageController {
            let shown = visiblePages.map(\.pageIndex)
            if !shown.contains(zoomIndex) {
                anchorIndex = zoomIndex
                pageController.setViewControllers(pages(forAnchor: zoomIndex), direction: .forward, animated: false, completion: nil)
            }
            pageController.view.isHidden = false
        }
        pinchGesture?.isEnabled = true
        applyLiveTextMode()
        notifyVisiblePages()

        UIView.animate(withDuration: animated ? 0.2 : 0, animations: {
            zoomView.alpha = 0
        }, completion: { _ in
            zoomView.removeFromSuperview()
        })
    }

    // MARK: UIPageViewControllerDataSource

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
        guard let page = viewController as? PageViewController, page.pageIndex > 0 else { return nil }
        return makePage(page.pageIndex - 1)
    }

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
        guard let page = viewController as? PageViewController else { return nil }
        let next = page.pageIndex + 1
        return next < pageLimit ? makePage(next) : nil
    }

    // MARK: UIPageViewControllerDelegate

    func pageViewController(_ pageViewController: UIPageViewController, didFinishAnimating finished: Bool, previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
        guard completed else { return }
        if let first = visiblePages.first?.pageIndex { anchorIndex = min(first, max(content.count - 1, 0)) }
        notifyVisiblePages()
    }
}
