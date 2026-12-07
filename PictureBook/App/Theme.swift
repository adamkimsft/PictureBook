import SwiftUI
import UIKit

extension UIColor {
    /// The colour of a book page: warm off-white in light mode, soft charcoal in dark mode.
    static let pagePaper = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.12, alpha: 1)
            : UIColor(red: 0.99, green: 0.97, blue: 0.93, alpha: 1)
    }

    /// The "desk" the open book rests on.
    static let bookDesk = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.04, alpha: 1)
            : UIColor(red: 0.89, green: 0.86, blue: 0.81, alpha: 1)
    }
}

extension Color {
    static let desk = Color(uiColor: .bookDesk)
    static let paper = Color(uiColor: .pagePaper)
}

extension UIFont {
    static func serif(_ style: UIFont.TextStyle, italic: Bool = false) -> UIFont {
        var descriptor = UIFontDescriptor.preferredFontDescriptor(withTextStyle: style)
        descriptor = descriptor.withDesign(.serif) ?? descriptor
        if italic, let italicDescriptor = descriptor.withSymbolicTraits(.traitItalic) {
            descriptor = italicDescriptor
        }
        return UIFont(descriptor: descriptor, size: 0)
    }
}
