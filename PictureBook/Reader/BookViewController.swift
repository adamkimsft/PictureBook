import UIKit
import Photos

/// Hosts a page-curl `UIPageViewController` and switches between a single page and a
/// two-page spread (spine in the middle, like an open book).
///
/// The spine location of a `UIPageViewController` is fixed when it is created, so changing
/// layout rebuilds the page controller while keeping the reader on the same photo.
final class BookViewController: UIViewController, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    private(set) var content: BookContent
    private let imageManager: PHImageManager

    /// Called with the indices of the photos currently on screen (one or two).
    var onVisiblePagesChange: (([Int]) -> Void)?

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

    private var pageController: UIPageViewController?
    private var isSpread = false
    /// The photo the reader is "on". In a spread, this is the left-hand page after a turn.
    private var anchorIndex: Int

    init(content: BookContent, startIndex: Int, imageManager: PHImageManager) {
        self.content = content
        self.imageManager = imageManager
        self.anchorIndex = max(0, min(startIndex, content.count - 1))
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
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
        let currentFirst = visiblePages.first?.pageIndex ?? anchorIndex
        let targetFirst = isSpread ? target - target % 2 : target
        anchorIndex = targetFirst
        guard targetFirst != currentFirst else { return }

        let direction: UIPageViewController.NavigationDirection = targetFirst > currentFirst ? .forward : .reverse
        pageController.setViewControllers(pages(forAnchor: targetFirst), direction: direction, animated: animated, completion: nil)
        applyLiveTextMode()
        notifyVisiblePages()
    }

    func replaceContent(_ newContent: BookContent) {
        guard newContent !== content else { return }
        let currentAssetID = content.assetID(at: anchorIndex)
        content = newContent
        anchorIndex = currentAssetID.flatMap { newContent.index(ofAssetID: $0) }
            ?? max(0, min(anchorIndex, newContent.count - 1))
        rebuildIfNeeded(force: true)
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
        pvc.view.frame = view.bounds.inset(by: UIEdgeInsets(top: 6, left: 10, bottom: 6, right: 10))
        pvc.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(pvc.view)
        pvc.didMove(toParent: self)

        if let old {
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
        }
        pageController = pvc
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
        let page = PageViewController(pageIndex: index, asset: asset, side: side, pageCount: content.count, imageManager: imageManager)
        page.isBookmarked = asset.map { bookmarkedAssetIDs.contains($0.localIdentifier) } ?? false
        page.isLiveTextHighlighted = isLiveTextMode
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
    }

    private func refreshBookmarks() {
        for page in visiblePages {
            page.isBookmarked = page.asset.map { bookmarkedAssetIDs.contains($0.localIdentifier) } ?? false
        }
    }

    private func notifyVisiblePages() {
        let indices = visiblePages.map(\.pageIndex).filter { $0 < content.count }
        // Deliver asynchronously so SwiftUI state isn't modified during a view update.
        DispatchQueue.main.async { [weak self] in
            self?.onVisiblePagesChange?(indices)
        }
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
