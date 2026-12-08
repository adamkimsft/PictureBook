import UIKit

/// Draws translation notes over a photo, each on one line just above the text it translates, in
/// type 0.245× as tall as that text. Add it as a subview of the image view (filling its bounds) so
/// the notes move and zoom with the photo. Tapping a note offers to hide or delete it. A hidden
/// note becomes a thin pencil lying over the words; tapping that offers to show it again.
final class NotesOverlayView: UIView {
    var onAction: ((NoteAction) -> Void)?

    var notes: [TranslationNote] = [] {
        didSet { if oldValue != notes { rebuild() } }
    }

    /// The part of the full photo that's displayed (Focus on Text crops the sides), as fractions.
    var crop = CGRect(x: 0, y: 0, width: 1, height: 1) {
        didSet { if oldValue != crop { setNeedsLayout() } }
    }

    /// The displayed image's size, to work out where it sits in this view (it's aspect-fitted).
    var imageSize: CGSize = .zero {
        didSet { if oldValue != imageSize { setNeedsLayout() } }
    }

    private var noteViews: [UUID: UIButton] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Only the notes take touches; everywhere else, touches go to the photo (Live Text, page turns).
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }

    /// Re-renders the text sharply at the given scale (call when zoomed, since zooming scales the
    /// view up rather than redrawing it).
    func setRenderScale(_ scale: CGFloat) {
        for button in noteViews.values {
            button.contentScaleFactor = scale
            button.titleLabel?.contentScaleFactor = scale
            button.titleLabel?.layer.contentsScale = scale
            button.titleLabel?.setNeedsDisplay()
            for pencil in button.subviews.compactMap({ $0 as? PencilView }) { // a hidden note
                pencil.contentScaleFactor = scale
                pencil.setNeedsDisplay()
            }
        }
    }

    private func rebuild() {
        noteViews.values.forEach { $0.removeFromSuperview() }
        noteViews = [:]
        for note in notes {
            let button = UIButton(configuration: .plain())
            button.layer.shadowColor = UIColor.black.cgColor
            button.layer.shadowOpacity = 0.2
            button.layer.shadowRadius = 1
            button.layer.shadowOffset = CGSize(width: 0, height: 0.5)
            let toggle = note.isCollapsed
                ? UIAction(title: "Show Translation", image: UIImage(systemName: "eye")) { [weak self] _ in
                    self?.onAction?(.setHidden(note.id, false))
                }
                : UIAction(title: "Hide Translation", image: UIImage(systemName: "eye.slash")) { [weak self] _ in
                    self?.onAction?(.setHidden(note.id, true))
                }
            let delete = UIAction(title: "Delete Translation", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.onAction?(.delete(note.id))
            }
            // A hidden note's menu title includes the translation, so it can be read without showing it.
            let title = note.isCollapsed ? "\(note.sourceText)\n→ \(note.translatedText)" : note.sourceText
            button.menu = UIMenu(title: title, children: [toggle, delete])
            button.accessibilityLabel = note.isCollapsed ? "Hidden translation" : "Translation: \(note.translatedText)"
            button.accessibilityHint = note.isCollapsed
                ? "Shows options to show or delete this translation"
                : "Shows options to hide or delete this translation"
            button.showsMenuAsPrimaryAction = true
            if note.isCollapsed {
                // Hidden: drawn as a thin pencil lying over the words (see layoutSubviews).
                let pencil = PencilView()
                pencil.isUserInteractionEnabled = false
                button.addSubview(pencil)
            }
            addSubview(button)
            noteViews[note.id] = button
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard imageSize.width > 0, imageSize.height > 0, crop.width > 0, crop.height > 0 else {
            noteViews.values.forEach { $0.isHidden = true }
            return
        }
        // Where the image sits within this view.
        let fitted = imageSize.aspectFit(in: bounds.size)
        let image = CGRect(x: (bounds.width - fitted.width) / 2, y: (bounds.height - fitted.height) / 2,
                           width: fitted.width, height: fitted.height)

        for note in notes {
            guard let button = noteViews[note.id] else { continue }
            // The selection in the displayed image (accounting for any crop), then in this view.
            let shown = CGRect(x: (note.rect.minX - crop.minX) / crop.width, y: (note.rect.minY - crop.minY) / crop.height,
                               width: note.rect.width / crop.width, height: note.rect.height / crop.height)
            guard shown.maxX > 0, shown.minX < 1 else {
                button.isHidden = true // cropped out of view
                continue
            }
            button.isHidden = false
            let selection = CGRect(x: image.minX + shown.minX * image.width, y: image.minY + shown.minY * image.height,
                                   width: shown.width * image.width, height: shown.height * image.height)

            // Vision's box around a line includes a little space above the letters; notes sit
            // slightly into it, so they're close to the line they translate.
            let lineTop = selection.minY + selection.height * 0.12

            if note.isCollapsed {
                // Hidden: a thin pencil as long as the translated words, lying just above them.
                // The button is taller than the pencil so it's still easy to tap.
                let thickness = max(1.5, selection.height * 0.16)
                let tapHeight = thickness * 3
                button.configuration = .plain()
                button.frame = CGRect(x: selection.minX, y: lineTop - tapHeight * 0.5 - thickness * 0.5,
                                      width: max(selection.width, thickness * 6), height: tapHeight)
                if let pencil = button.subviews.compactMap({ $0 as? PencilView }).first {
                    pencil.frame = CGRect(x: 0, y: (tapHeight - thickness) / 2, width: button.bounds.width, height: thickness)
                }
                continue
            }

            // Type 0.245× as tall as the selected text (half, made 30% smaller twice), always on
            // one line. If a long translation wouldn't fit across the photo, the type shrinks to fit.
            // The note's padding and corners scale with the type.
            var fontSize = max(2, selection.height * 0.245)
            var inset = fontSize * 0.2
            let available = image.width - inset * 2
            let naturalWidth = NSAttributedString(string: note.translatedText,
                                                  attributes: [.font: UIFont.systemFont(ofSize: fontSize)]).size().width
            if naturalWidth > available, naturalWidth > 0 {
                fontSize = max(1, fontSize * available / naturalWidth)
                inset = fontSize * 0.2
            }
            let font = UIFont.systemFont(ofSize: fontSize)
            let textSize = NSAttributedString(string: note.translatedText, attributes: [.font: font]).size()

            var configuration = UIButton.Configuration.plain()
            var title = AttributedString(note.translatedText)
            title.font = font
            title.foregroundColor = .black
            configuration.attributedTitle = title
            configuration.titleLineBreakMode = .byClipping
            configuration.contentInsets = NSDirectionalEdgeInsets(top: inset * 0.5, leading: inset, bottom: inset * 0.5, trailing: inset)
            configuration.background.backgroundColor = UIColor(red: 1, green: 0.96, blue: 0.7, alpha: 0.92)
            configuration.background.cornerRadius = max(1.5, fontSize * 0.25)
            button.configuration = configuration
            button.titleLabel?.numberOfLines = 1

            let size = CGSize(width: ceil(textSize.width) + inset * 2 + 1, height: ceil(textSize.height) + inset)
            // Just above the line, kept within the photo horizontally.
            let x = min(max(selection.minX, image.minX), image.maxX - size.width)
            button.frame = CGRect(x: x, y: lineTop - size.height, width: size.width, height: size.height)
        }
    }
}

/// A thin horizontal pencil, drawn to fill its bounds: eraser and metal band on the left, yellow
/// body, and a sharpened wooden tip with graphite on the right. Marks a hidden translation.
final class PencilView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ rect: CGRect) {
        let width = bounds.width, height = bounds.height
        guard width > 0, height > 0 else { return }
        // Proportions of a real pencil, shortened for very short words.
        let eraser = min(height * 1.4, width * 0.12)
        let band = min(height * 0.7, width * 0.06)
        let tip = min(height * 2.2, width * 0.2)
        let bodyStart = eraser + band, bodyEnd = width - tip

        // Eraser, rounded at the end.
        UIColor(red: 0.95, green: 0.55, blue: 0.6, alpha: 1).setFill()
        UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: eraser + height * 0.3, height: height),
                     byRoundingCorners: [.topLeft, .bottomLeft], cornerRadii: CGSize(width: height * 0.4, height: height * 0.4)).fill()
        // Metal band.
        UIColor(white: 0.72, alpha: 1).setFill()
        UIBezierPath(rect: CGRect(x: eraser, y: 0, width: band, height: height)).fill()
        UIColor(white: 0.55, alpha: 1).setFill()
        UIBezierPath(rect: CGRect(x: eraser + band * 0.45, y: 0, width: max(0.5, band * 0.1), height: height)).fill()
        // Yellow body, with a lighter stripe along it.
        UIColor(red: 0.98, green: 0.78, blue: 0.15, alpha: 1).setFill()
        UIBezierPath(rect: CGRect(x: bodyStart, y: 0, width: bodyEnd - bodyStart, height: height)).fill()
        UIColor(red: 1, green: 0.88, blue: 0.45, alpha: 1).setFill()
        UIBezierPath(rect: CGRect(x: bodyStart, y: height * 0.2, width: bodyEnd - bodyStart, height: height * 0.22)).fill()
        // Sharpened wood.
        let wood = UIBezierPath()
        wood.move(to: CGPoint(x: bodyEnd, y: 0))
        wood.addLine(to: CGPoint(x: width, y: height / 2))
        wood.addLine(to: CGPoint(x: bodyEnd, y: height))
        wood.close()
        UIColor(red: 0.93, green: 0.8, blue: 0.62, alpha: 1).setFill()
        wood.fill()
        // Graphite point: the last third of the tip.
        let graphiteStart = width - tip * 0.35
        let half = height / 2 * 0.35
        let graphite = UIBezierPath()
        graphite.move(to: CGPoint(x: graphiteStart, y: height / 2 - half))
        graphite.addLine(to: CGPoint(x: width, y: height / 2))
        graphite.addLine(to: CGPoint(x: graphiteStart, y: height / 2 + half))
        graphite.close()
        UIColor(white: 0.25, alpha: 1).setFill()
        graphite.fill()
    }
}

/// Records where a touch begins on a view, without taking part in gesture handling: it fails
/// immediately, so Live Text, page turns, and scrolling work exactly as before.
final class TouchRecorder: UIGestureRecognizer {
    private(set) var lastLocation: CGPoint?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if let view, let touch = touches.first { lastLocation = touch.location(in: view) }
        state = .failed
    }
}
