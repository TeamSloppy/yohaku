import SwiftUI
import UIKit

/// Prefer Japanese glyph forms regardless of the interface language.
enum StudyTypography {
    private static let japanese = CharacterSet(charactersIn: "\u{3000}"..."\u{30ff}")
        .union(CharacterSet(charactersIn: "\u{3400}"..."\u{9fff}"))

    static func usesJapanese(_ text: String) -> Bool {
        text.rangeOfCharacter(from: japanese) != nil
    }

    static func font(for text: String, size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        if usesJapanese(text), let font = UIFont(name: weight.rawValue >= UIFont.Weight.medium.rawValue ? "HiraginoSans-W6" : "HiraginoSans-W3", size: size) {
            return font
        }
        return UIFont.systemFont(ofSize: size, weight: weight)
    }

    static func label(_ text: String, size: CGFloat = 17) -> Text {
        guard usesJapanese(text) else { return Text(text) }
        return Text(text).font(.custom("HiraginoSans-W3", size: size))
    }
}
