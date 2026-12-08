import SwiftUI
import Translation

extension View {
    /// Translates each `draft` that's set, on device, into the person's language, then calls
    /// `onTranslated` (or `onFailure` with a message) and clears `draft`. Does nothing before
    /// iOS 18, where in-app translation isn't available.
    @ViewBuilder
    func translatingNotes(
        _ draft: Binding<TranslationDraft?>,
        onTranslated: @escaping (TranslationDraft, String) -> Void,
        onFailure: @escaping (String?) -> Void
    ) -> some View {
        if #available(iOS 18.0, *) {
            modifier(NoteTranslator(draft: draft, onTranslated: onTranslated, onFailure: onFailure))
        } else {
            self
        }
    }
}

/// Whether the app can translate selected text itself (the Translation framework's in-app API).
var canTranslateNotes: Bool {
    if #available(iOS 18.0, *) { true } else { false }
}

@available(iOS 18.0, *)
private struct NoteTranslator: ViewModifier {
    @Binding var draft: TranslationDraft?
    let onTranslated: (TranslationDraft, String) -> Void
    /// Called with a message to show, or `nil` if the person cancelled (e.g. declined a language download).
    let onFailure: (String?) -> Void

    @State private var configuration: TranslationSession.Configuration?

    func body(content: Content) -> some View {
        content
            // A new session runs each time the configuration is created or invalidated. The source
            // language is detected from the text; the target is the person's preferred language.
            .translationTask(configuration) { session in
                guard let pending = draft else { return }
                do {
                    let response = try await session.translate(pending.text)
                    onTranslated(pending, response.targetText)
                } catch let error as CocoaError where error.code == .userCancelled {
                    onFailure(nil)
                } catch {
                    onFailure(error.localizedDescription)
                }
                draft = nil
            }
            .onChange(of: draft?.id) { _, id in
                guard id != nil else { return }
                if configuration == nil {
                    configuration = TranslationSession.Configuration(source: nil, target: nil)
                } else {
                    configuration?.invalidate()
                }
            }
    }
}
