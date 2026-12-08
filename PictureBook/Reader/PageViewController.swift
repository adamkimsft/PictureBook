import UIKit
import Photos
import VisionKit

enum PageSide {
    case single, left, right
}

/// One page of the book: a photo on paper, with Live Text (text selection) support.
final class PageViewController: UIViewController {
    let pageIndex: Int
    let asset: PHAsset?
    let side: PageSide
    private let pageCount: Int
    private let imageManager: PHImageManager
    /// "Focus on Text": show only the page's text area, without the hands holding the book.
    private let focusOnText: Bool

    /// Shows the red ribbon in the page's outer top corner.
    var isBookmarked = false {
        didSet { ribbonView.isHidden = !isBookmarked }
    }

    /// When true, all detected text on the page is highlighted (like tapping the Live Text button in Photos).
    var isLiveTextHighlighted = false {
        didSet { updateHighlight() }
    }

    /// In landscape the photo runs to the bottom of the page, without the space for the printed
    /// page number (hidden then; the reader's bottom strip shows the page number instead).
    var fillsToBottom = false {
        didSet { if oldValue != fillsToBottom { updateBottomSpace() } }
    }

    /// Space below the photo for the page number, when it's shown.
    private static let pageNumberSpace: CGFloat = 40

    /// Translation notes on this page's photo.
    var notes: [TranslationNote] = [] {
        didSet { notesOverlay.notes = notes }
    }

    var showsNotes = true {
        didSet { notesOverlay.isHidden = !showsNotes }
    }

    /// Called when the Live Text selection on this page changes.
    var onSelectionChange: (() -> Void)?
    /// Called when the reader hides, shows, or deletes a translation note.
    var onNoteAction: ((NoteAction) -> Void)?

    var hasTextSelection: Bool { interaction?.hasActiveTextSelection ?? false }

    private let notesOverlay = NotesOverlayView()
    private let touchRecorder = TouchRecorder(target: nil, action: nil)

    private let imageView = UIImageView()
    private var imageBottomConstraint: NSLayoutConstraint?
    private let ribbonView = BookmarkRibbonView()
    private let pageNumberLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let spineShadow = CAGradientLayer()
    private var interaction: ImageAnalysisInteraction?

    private var requestID: PHImageRequestID = PHInvalidImageRequestID
    private var hasFinalImage = false
    private var loadedTargetSize: CGSize = .zero
    private var analysisTask: Task<Void, Never>?
    private var focusTask: Task<Void, Never>?

    private static let analyzer = ImageAnalyzer()

    init(pageIndex: Int, asset: PHAsset?, side: PageSide, pageCount: Int, imageManager: PHImageManager, focusOnText: Bool = false) {
        self.pageIndex = pageIndex
        self.asset = asset
        self.side = side
        self.pageCount = pageCount
        self.imageManager = imageManager
        self.focusOnText = focusOnText
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The photo currently shown on the page, if it has loaded.
    var displayedImage: UIImage? {
        guard asset != nil, imageView.contentMode == .scaleAspectFit else { return nil } // not the error icon
        return imageView.image
    }

    /// Where the photo itself (not the surrounding paper) appears, in `target`'s coordinates.
    func photoFrame(in target: UIView) -> CGRect {
        guard let asset, asset.pixelWidth > 0, asset.pixelHeight > 0 else { return .zero }
        let box = imageView.bounds
        // The shown image's shape, which differs from the photo's when Focus on Text crops it.
        let shape = displayedImage?.size ?? CGSize(width: asset.pixelWidth, height: asset.pixelHeight)
        let size = shape.aspectFit(in: box.size)
        let rect = CGRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height)
        return imageView.convert(rect, to: target)
    }

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .pagePaper
        view.clipsToBounds = true

        configureImageView()
        configurePageNumber()
        configureRibbon()
        configureSpineShadow()
        updateBottomSpace()

        if asset == nil {
            showEndOfBook()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        loadImageIfNeeded()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutSpineShadow()
        layoutRibbon()
        interaction?.setContentsRectNeedsUpdate()
        loadImageIfNeeded()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Page view controllers are created on demand, so free work for pages that leave the screen.
        if requestID != PHInvalidImageRequestID {
            imageManager.cancelImageRequest(requestID)
            requestID = PHInvalidImageRequestID
        }
        analysisTask?.cancel()
        analysisTask = nil
        if focusTask != nil {
            // The focused image never arrived; load again if the page comes back.
            focusTask?.cancel()
            focusTask = nil
            hasFinalImage = false
        }
    }

    // MARK: Setup

    private func configureImageView() {
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.isUserInteractionEnabled = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.accessibilityLabel = "Photo, page \(pageIndex + 1)"
        view.addSubview(imageView)

        let outer: CGFloat = 22, inner: CGFloat = 14, top: CGFloat = 22
        let leading = side == .right ? inner : outer
        let trailing = side == .left ? inner : outer
        let guide = view.safeAreaLayoutGuide
        let bottomConstraint = imageView.bottomAnchor.constraint(equalTo: guide.bottomAnchor)
        imageBottomConstraint = bottomConstraint
        NSLayoutConstraint.activate([
            // The page's own top, not the safe area's: in landscape the reader extends under the
            // (transparent) navigation bar, and the photo should use that space too.
            imageView.topAnchor.constraint(equalTo: view.topAnchor, constant: top),
            bottomConstraint,
            imageView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: leading),
            imageView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -trailing),
        ])

        spinner.hidesWhenStopped = true
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: imageView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: imageView.centerYAnchor),
        ])

        // Live Text: lets the user select, copy, look up and translate text in the photo.
        if asset != nil, ImageAnalyzer.isSupported {
            let interaction = ImageAnalysisInteraction()
            interaction.preferredInteractionTypes = .automatic
            interaction.delegate = self
            imageView.addInteraction(interaction)
            self.interaction = interaction
        }

        // Translation notes sit on the photo; the recorder notes where a selection was touched.
        notesOverlay.frame = imageView.bounds
        notesOverlay.notes = notes
        notesOverlay.isHidden = !showsNotes
        notesOverlay.onAction = { [weak self] action in self?.onNoteAction?(action) }
        imageView.addSubview(notesOverlay)
        imageView.addGestureRecognizer(touchRecorder)
    }

    /// Where the selected text is and what it says, ready to translate. `nil` if nothing's selected
    /// or the selection couldn't be found on the photo.
    func captureSelection() async -> TranslationDraft? {
        guard let asset, let interaction, interaction.hasActiveTextSelection,
              let image = displayedImage, let cgImage = image.cgImage else { return nil }
        let text = interaction.selectedText
        guard let found = await TextLocator.locate(text, in: cgImage, near: touchedPoint(in: image.size)) else { return nil }
        // From the displayed image (which may be cropped) to the full photo.
        let crop = notesOverlay.crop
        let rect = CGRect(x: crop.minX + found.minX * crop.width, y: crop.minY + found.minY * crop.height,
                          width: found.width * crop.width, height: found.height * crop.height)
        return TranslationDraft(assetID: asset.localIdentifier, rect: rect, text: text)
    }

    func resetTextSelection() {
        interaction?.resetTextSelection()
    }

    /// Where the selection was last touched, as fractions of the displayed image.
    private func touchedPoint(in imageSize: CGSize) -> CGPoint? {
        guard let location = touchRecorder.lastLocation else { return nil }
        let fitted = imageSize.aspectFit(in: imageView.bounds.size)
        guard fitted.width > 0, fitted.height > 0 else { return nil }
        let origin = CGPoint(x: (imageView.bounds.width - fitted.width) / 2, y: (imageView.bounds.height - fitted.height) / 2)
        return CGPoint(x: (location.x - origin.x) / fitted.width, y: (location.y - origin.y) / fitted.height)
    }

    private func configurePageNumber() {
        guard asset != nil else { return }
        pageNumberLabel.text = "\(pageIndex + 1)"
        pageNumberLabel.font = .serif(.footnote)
        pageNumberLabel.textColor = .secondaryLabel
        pageNumberLabel.adjustsFontForContentSizeCategory = true
        pageNumberLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pageNumberLabel)

        let guide = view.safeAreaLayoutGuide
        var constraints = [pageNumberLabel.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -12)]
        switch side {
        case .single: constraints.append(pageNumberLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor))
        case .left: constraints.append(pageNumberLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24))
        case .right: constraints.append(pageNumberLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24))
        }
        NSLayoutConstraint.activate(constraints)
    }

    private func updateBottomSpace() {
        imageBottomConstraint?.constant = fillsToBottom ? 0 : -Self.pageNumberSpace
        pageNumberLabel.isHidden = fillsToBottom
    }

    private func configureRibbon() {
        ribbonView.isHidden = !isBookmarked
        view.addSubview(ribbonView)
    }

    private func layoutRibbon() {
        let size = CGSize(width: 22, height: 40)
        let x = side == .left ? 18 : view.bounds.width - size.width - 18
        ribbonView.frame = CGRect(origin: CGPoint(x: x, y: 0), size: size)
    }

    private func configureSpineShadow() {
        guard side != .single else { return }
        let dark = UIColor.black.withAlphaComponent(0.16).cgColor
        let clear = UIColor.black.withAlphaComponent(0).cgColor
        spineShadow.colors = side == .left ? [clear, dark] : [dark, clear]
        spineShadow.startPoint = CGPoint(x: 0, y: 0.5)
        spineShadow.endPoint = CGPoint(x: 1, y: 0.5)
        view.layer.addSublayer(spineShadow)
    }

    private func layoutSpineShadow() {
        guard side != .single else { return }
        let width: CGFloat = 28
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let x = side == .left ? view.bounds.width - width : 0
        spineShadow.frame = CGRect(x: x, y: 0, width: width, height: view.bounds.height)
        CATransaction.commit()
    }

    private func showEndOfBook() {
        // Blank filler page that completes the last spread of a book with an odd number of photos.
        let label = UILabel()
        label.text = "The End"
        label.font = .serif(.title2, italic: true)
        label.textColor = .tertiaryLabel
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
    }

    // MARK: Image loading

    private func loadImageIfNeeded() {
        guard let asset, requestID == PHInvalidImageRequestID else { return }
        let size = imageView.bounds.size
        guard size.width > 1, size.height > 1 else { return }

        // Focus on Text shows only part of the photo, so ask for more pixels to keep it sharp
        // (and to give text detection enough detail).
        let scale = (view.window?.screen.scale ?? traitCollection.displayScale) * (focusOnText ? 1.5 : 1)
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        if hasFinalImage, target.width <= loadedTargetSize.width + 1, target.height <= loadedTargetSize.height + 1 {
            if interaction?.analysis == nil, focusTask == nil, let image = imageView.image { analyze(image) }
            return
        }

        if imageView.image == nil { spinner.startAnimating() }

        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic // a fast preview first, then full quality
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true // download from iCloud if needed

        requestID = imageManager.requestImage(for: asset, targetSize: target, contentMode: .aspectFit, options: options) { [weak self] image, info in
            let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
            let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
            // Hop to the next main-queue turn so `requestID` is assigned before we handle the result.
            DispatchQueue.main.async {
                self?.handleImage(image, isDegraded: isDegraded, isCancelled: isCancelled, target: target)
            }
        }
    }

    private func handleImage(_ image: UIImage?, isDegraded: Bool, isCancelled: Bool, target: CGSize) {
        guard !isCancelled else { return }
        if let image {
            if !focusOnText {
                show(image)
            } else if isDegraded, let asset, let quick = TextFocusLoader.shared.quickFocusedImage(image, for: asset) {
                // Already analyzed: show the cropped preview. (If not, keep waiting rather than
                // show the whole photo, which would jump when the focused image arrives.)
                show(quick)
            }
        }
        guard !isDegraded else { return } // more (better) results are on the way

        requestID = PHInvalidImageRequestID
        if let image {
            hasFinalImage = true
            loadedTargetSize = target
            if focusOnText, let asset {
                if imageView.image == nil { spinner.startAnimating() }
                focusTask?.cancel()
                focusTask = Task { [weak self] in
                    let focused = await TextFocusLoader.shared.focusedImage(image, for: asset)
                    guard !Task.isCancelled, let self else { return }
                    self.focusTask = nil
                    self.show(focused)
                    self.analyze(focused)
                }
            } else {
                spinner.stopAnimating()
                analyze(image)
            }
        } else if imageView.image == nil {
            spinner.stopAnimating()
            imageView.image = UIImage(systemName: "exclamationmark.triangle")
            imageView.tintColor = .tertiaryLabel
            imageView.contentMode = .center
        }
    }

    private func show(_ image: UIImage) {
        imageView.image = image
        interaction?.setContentsRectNeedsUpdate()
        spinner.stopAnimating()
        // Notes are placed relative to the full photo; tell the overlay which part is shown.
        notesOverlay.imageSize = image.size
        notesOverlay.crop = (focusOnText ? asset.flatMap { TextFocusLoader.shared.focusCrop(for: $0) } : nil)
            ?? CGRect(x: 0, y: 0, width: 1, height: 1)
    }

    // MARK: Live Text

    private func analyze(_ image: UIImage) {
        guard let interaction else { return }
        analysisTask?.cancel()
        interaction.analysis = nil
        analysisTask = Task { [weak self] in
            let configuration = ImageAnalyzer.Configuration([.text, .machineReadableCode])
            guard let analysis = try? await PageViewController.analyzer.analyze(image, configuration: configuration),
                  !Task.isCancelled, let self else { return }
            self.interaction?.analysis = analysis
            self.interaction?.preferredInteractionTypes = .automatic
            self.updateHighlight()
        }
    }

    private func updateHighlight() {
        guard let interaction else { return }
        interaction.selectableItemsHighlighted = isLiveTextHighlighted && interaction.analysis != nil
    }
}

extension PageViewController: ImageAnalysisInteractionDelegate {
    func textSelectionDidChange(_ interaction: ImageAnalysisInteraction) {
        onSelectionChange?()
    }
}

/// The red bookmark ribbon that hangs from the top of a bookmarked page.
final class BookmarkRibbonView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 2
        layer.shadowOffset = CGSize(width: 0, height: 1)
        accessibilityLabel = "Bookmarked"
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ rect: CGRect) {
        let path = UIBezierPath()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - rect.width * 0.45))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.close()
        UIColor.systemRed.setFill()
        path.fill()
    }
}
