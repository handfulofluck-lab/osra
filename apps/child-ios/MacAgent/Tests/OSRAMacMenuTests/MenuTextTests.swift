import AppKit
import OSRAMacMenuLink
import SwiftUI
import XCTest
@testable import OSRAMacMenu

/// Each test names the mutant that would break it.
final class MenuTextTests: XCTestCase {
    private static let everyStatus = SosStatus.Phase.allCases.map { SosStatus($0, secondsLeft: 5) }

    // Mutant: a title missing in one language, or a key shown to a child.
    func testEveryStateHasATitleInEveryLanguage() {
        for language in MenuText.languages {
            let text = MenuText(language: language)
            for status in Self.everyStatus {
                let title = text.title(status)
                XCTAssertFalse(title.isEmpty, "\(language) \(status.phase)")
                XCTAssertFalse(title.contains("sos_") || title.contains("%@"), "\(language) \(status.phase): \(title)")
            }
            for key in ["menu_name", "sos_button", "sos_cancel", "sos_cancelled", "sos_close"] {
                XCTAssertNotNil(text.line(key), "\(language) \(key)")
            }
        }
    }

    // Mutant: a refused SOS without the advice what to do now, in any language.
    func testARefusedSosAlwaysSaysWhatToDo() {
        for language in MenuText.languages {
            XCTAssertNotNil(MenuText(language: language).detail(SosStatus(.refused)), language)
        }
    }

    // Mutant: a line that waits for its Bureau drawn as its key; or a finished language losing one of its lines.
    func testOnlyTheTwoWaitingLanguagesLackLines() {
        for language in MenuText.languages {
            let text = MenuText(language: language)
            for phase in [SosStatus.Phase.sent, .waiting, .expired] {
                let detail = text.detail(SosStatus(phase))
                XCTAssertEqual(detail == nil, ["id", "ms"].contains(language), "\(language) \(phase)")
            }
        }
    }

    // Mutant: "Alert sent" for a state the server has not confirmed.
    func testOnlyAConfirmedSosReadsAsSent() {
        for language in MenuText.languages {
            let text = MenuText(language: language)
            for status in Self.everyStatus where status.phase != .sent {
                XCTAssertNotEqual(text.title(status), text.title(SosStatus(.sent)), "\(language) \(status.phase)")
            }
        }
    }

    // Mutant: the seconds drawn in Arabic digits, or left out.
    func testTheCountdownShowsWesternDigits() {
        for language in MenuText.languages {
            XCTAssertTrue(MenuText(language: language).title(SosStatus(.counting, secondsLeft: 4)).contains("4"), language)
        }
    }

    // Mutant: Return, Enter or Space stopping a frightened child's SOS; or Escape and the mouse no longer doing so.
    func testOnlyEscapeAndAClickCancel() throws {
        func key(_ code: UInt16, _ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                           context: nil, characters: "", charactersIgnoringModifiers: "",
                                           isARepeat: false, keyCode: code))
        }
        for code: UInt16 in [36, 49, 76] {
            XCTAssertFalse(CancelKeys.allow(try key(code, .keyDown)), "\(code)")
            XCTAssertFalse(CancelKeys.allow(try key(code, .keyUp)), "\(code)")
        }
        XCTAssertTrue(CancelKeys.allow(try key(53, .keyDown)))
        XCTAssertTrue(CancelKeys.allow(nil))
    }

    func testArabicAndUrduRunFromTheRight() {
        XCTAssertEqual(MenuText.languages.filter { MenuText(language: $0).isRightToLeft }, ["ar", "ur"])
    }

    // Mutant: a line that begins with "SOS" laid out from the left in Arabic or Urdu.
    func testEveryRightToLeftLineSaysSoFirst() {
        for language in MenuText.languages {
            let text = MenuText(language: language)
            for line in Self.everyStatus.flatMap({ [text.title($0), text.detail($0)] }).compactMap({ $0 }) {
                XCTAssertEqual(line.unicodeScalars.first == "\u{200F}", text.isRightToLeft, "\(language): \(line)")
            }
        }
    }

    // Mutant: a symbol name this macOS does not know, which leaves the menu bar empty.
    func testEveryMenuBarIconExists() {
        for phase in SosStatus.Phase.allCases {
            XCTAssertNotNil(NSImage(systemSymbolName: MenuIcon.name(for: phase), accessibilityDescription: nil), "\(phase)")
        }
    }

    /// Every state in every language is drawn, and saved for the Bureaus when CI names a folder.
    @MainActor
    func testEveryStateCanBeDrawn() throws {
        let folder = ProcessInfo.processInfo.environment["OSRA_MENU_PICTURES"].map { URL(fileURLWithPath: $0) }
        if let folder { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        for language in MenuText.languages {
            for (status, canCancel) in Self.everyStatus.map({ ($0, false) }) + [(SosStatus(.sending), true)] {
                let panel = SosPanel(status: status, wasCancelled: false, canCancel: canCancel,
                                     text: MenuText(language: language)) { _ in }
                let renderer = ImageRenderer(content: panel)
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.cgImage, "\(language) \(status.phase)")
                XCTAssertEqual(image.width, 640, "\(language) \(status.phase)")
                guard let folder else { continue }
                let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                let name = "sos-\(status.phase.rawValue)\(canCancel ? "-cancel" : "")-\(language).png"
                try png.write(to: folder.appendingPathComponent(name))
            }
        }
    }
}
