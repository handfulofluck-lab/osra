import XCTest
@testable import FamilyShieldAgent

/// The block screen's main button must be readable in light and in dark (#650 U14, first written in #724).
///
/// Mutants:
/// - M1: put the dark teal #7FD6CB behind the words -> `testTheMainButtonIsReadable` and `testThePairIsTheBrand...` fail.
/// - M2: give the button `BrandColors.primaryUIColor` or `onPrimaryUIColor` again -> `testTheBlockScreenUses...` fails.
/// - M3: make "Close app" grey again -> `testTheBlockScreenUses...` fails.
final class ShieldPaletteTests: XCTestCase {

    private var packageFolder: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    func testTheMainButtonIsReadable() {
        XCTAssertEqual(ShieldPalette.contrast(.init(0x000000), .init(0xFFFFFF)), 21, accuracy: 0.01)
        XCTAssertEqual(ShieldPalette.contrast(.init(0x777777), .init(0xFFFFFF)), 4.48, accuracy: 0.02)
        XCTAssertLessThan(ShieldPalette.contrast(.init(0x7FD6CB), .init(0xFFFFFF)), 2, "why the dark teal can't be used")
        XCTAssertGreaterThanOrEqual(ShieldPalette.contrast(ShieldPalette.buttonLabel, ShieldPalette.buttonBackground), 4.5)
    }

    func testThePairIsTheBrandsLightPair() throws {
        let tokens = packageFolder.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/design/tokens.json")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: tokens)) as? [String: Any])
        let color = try XCTUnwrap(root["color"] as? [String: Any])
        func light(_ name: String) throws -> UInt32 {
            let value = try XCTUnwrap((color[name] as? [String: Any])?["light"] as? String)
            return try XCTUnwrap(UInt32(value.dropFirst(), radix: 16))
        }
        XCTAssertEqual(ShieldPalette.buttonBackground.hex, try light("primary"))
        XCTAssertEqual(ShieldPalette.buttonLabel.hex, try light("onPrimary"))
    }

    func testTheBlockScreenUsesTheFixedPairOnly() throws {
        let file = packageFolder.appendingPathComponent("Sources/FamilyShieldAgent/ShieldConfiguration.swift")
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains("ShieldConfiguration.Label(text: primaryButton, color: Self.color(ShieldPalette.buttonLabel))"))
        XCTAssertTrue(text.contains("primaryButtonBackgroundColor: Self.color(ShieldPalette.buttonBackground)"))
        XCTAssertTrue(text.contains("ShieldConfiguration.Label(text: text.secondaryButton, color: .label)"))
        for changing in ["BrandColors", "UIColor { ", "dynamicProvider", "userInterfaceStyle"] {
            XCTAssertFalse(text.contains(changing), "\(changing) changes with dark mode")
        }
    }
}
