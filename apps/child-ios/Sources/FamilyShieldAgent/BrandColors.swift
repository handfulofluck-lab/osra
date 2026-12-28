#if canImport(UIKit)
import SwiftUI
import UIKit

/// OSRA brand colours (approved UX final, OSRA-UX-Final-Decisions p. ii; Karim, 28 Nov 2026: every screen
/// uses them). Light primary #096A62; dark uses the lighter teal #7FD6CB from docs/design/tokens.json so the
/// accent keeps its contrast on a dark background. The iPhone child app otherwise uses system colours, so
/// the brand reaches it as the app-wide tint. The block screen's button uses the fixed pair in `ShieldPalette` instead.
public enum BrandColors {
    public static let primaryUIColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0x7F / 255.0, green: 0xD6 / 255.0, blue: 0xCB / 255.0, alpha: 1)
            : UIColor(red: 0x09 / 255.0, green: 0x6A / 255.0, blue: 0x62 / 255.0, alpha: 1)
    }

    public static let primary = Color(primaryUIColor)

    /// Text and icons on `primary` (`onPrimary` in docs/design/tokens.json).
    public static let onPrimaryUIColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0x0E / 255.0, green: 0x14 / 255.0, blue: 0x17 / 255.0, alpha: 1)
            : .white
    }

    public static let onPrimary = Color(onPrimaryUIColor)
}
#endif
