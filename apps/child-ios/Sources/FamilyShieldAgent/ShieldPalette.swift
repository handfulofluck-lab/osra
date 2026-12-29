import Foundation

/// The block screen's main button: one fixed colour pair, the same in light and dark (#650 U14, from #724).
///
/// iOS draws this screen itself. On a real iPhone 13 (13 Nov 2026) it followed a background colour that changes with
/// dark mode, but drew the words white whatever colour they were given. The app's own dark teal would then sit behind
/// white words, 1.7:1. So never use a colour here that changes with dark mode.
public enum ShieldPalette {
    /// An sRGB colour as 0xRRGGBB.
    public struct RGB: Equatable {
        public let hex: UInt32
        public init(_ hex: UInt32) { self.hex = hex }
        public var red: Double { Double((hex >> 16) & 0xFF) / 255 }
        public var green: Double { Double((hex >> 8) & 0xFF) / 255 }
        public var blue: Double { Double(hex & 0xFF) / 255 }
    }

    /// `primary`, light, in docs/design/tokens.json.
    public static let buttonBackground = RGB(0x096A62)
    /// `onPrimary`, light.
    public static let buttonLabel = RGB(0xFFFFFF)

    /// WCAG 2 contrast ratio between two colours, from 1 to 21.
    public static func contrast(_ a: RGB, _ b: RGB) -> Double {
        let first = luminance(a), second = luminance(b)
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }

    private static func luminance(_ color: RGB) -> Double {
        func channel(_ value: Double) -> Double { value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        return 0.2126 * channel(color.red) + 0.7152 * channel(color.green) + 0.0722 * channel(color.blue)
    }
}
