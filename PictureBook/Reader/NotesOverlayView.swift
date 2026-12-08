import UIKit

/// Draws translation notes over a photo, each just above the text it translates, in type 0.35× as
/// tall as that text. Add it as a subview of the image view (filling its bounds) so the notes move
/// and zoom with the photo. Tapping a note offers to hide or delete it. A hidden note collapses to
/// a small marker in the same place; tapping that offers to show it again.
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
            button.imageView?.contentScaleFactor = scale // the hidden-note marker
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

            // Type 0.35× as tall as the selected text (half, made 30% smaller), wrapped to the
            // selection's width (but never narrower than a few words, nor wider than the photo).
            // The note's padding, corners, and gap above the text all scale with it.
            let fontSize = max(2, selection.height * 0.35)
            let font = UIFont.systemFont(ofSize: fontSize)
            let inset = fontSize * 0.2

            if note.isCollapsed {
                // Hidden: a small speech-bubble marker where the note would be.
                var configuration = UIButton.Configuration.plain()
                configuration.image = UIImage(systemName: "character.bubble.fill")
                configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: fontSize)
                configuration.baseForegroundColor = UIColor(red: 0.55, green: 0.45, blue: 0.1, alpha: 1)
                configuration.contentInsets = NSDirectionalEdgeInsets(top: inset, leading: inset, bottom: inset, trailing: inset)
                configuration.background.backgroundColor = UIColor(red: 1, green: 0.96, blue: 0.7, alpha: 0.92)
                configuration.background.cornerRadius = max(2, fontSize * 0.4)
                button.configuration = configuration
                let side = fontSize * 1.3 + inset * 2
                let x = min(max(selection.minX, image.minX), image.maxX - side)
                button.frame = CGRect(x: x, y: selection.minY - side - fontSize * 0.1, width: side, height: side)
                continue
            }

            let maxWidth = min(image.width, max(selection.width, fontSize * 8)) - inset * 2
            let text = NSAttributedString(string: note.translatedText, attributes: [.font: font])
            let measured = text.boundingRect(with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
                                             options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).integral

            var configuration = UIButton.Configuration.plain()
            var title = AttributedString(note.translatedText)
            title.font = font
            title.foregroundColor = .black
            configuration.attributedTitle = title
            configuration.titleLineBreakMode = .byWordWrapping
            configuration.contentInsets = NSDirectionalEdgeInsets(top: inset * 0.5, leading: inset, bottom: inset * 0.5, trailing: inset)
            configuration.background.backgroundColor = UIColor(red: 1, green: 0.96, blue: 0.7, alpha: 0.92)
            configuration.background.cornerRadius = max(2, fontSize * 0.25)
            button.configuration = configuration

            let size = CGSize(width: measured.width + inset * 2, height: measured.height + inset)
            // Just above the selection, kept within the photo horizontally.
            var x = selection.minX
            x = min(max(x, image.minX), image.maxX - size.width)
            button.frame = CGRect(x: x, y: selection.minY - size.height - fontSize * 0.1, width: size.width, height: size.height)
        }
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
