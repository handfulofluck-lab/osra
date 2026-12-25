import FamilyControls
import ManagedSettings
import SwiftUI
import XCTest
@testable import FamilyShieldAgent

/// #1627: pictures of the always-open page for the UI/UX and Arabic Bureaus, by the same manual job as the ring view.
/// The simulator has no real app tokens, so the three rows show no app name or icon.
@MainActor
final class AlwaysOpenScreenshotsTests: XCTestCase {
    func testCaptureTheAlwaysOpenPage() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let directory = environment["OSRA_RING_SCREENSHOT_DIR"] else {
            throw XCTSkip("Manual screenshot capture only")
        }
        let language = try XCTUnwrap(environment["OSRA_RING_SCREENSHOT_LANGUAGE"])
        XCTAssertEqual(L10n.tr("always_open"), L10n.tr("always_open", language: language))
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let three = try Set((1...3).map { try token(UInt8($0)) })
        let pages: [(String, Set<ApplicationToken>, String?)] = [
            ("empty", [], nil), ("three", three, nil), ("refused", three, L10n.tr("always_open_error_single")),
        ]
        for (name, apps, error) in pages {
            let page = NavigationStack { AlwaysOpenView(saved: apps, error: error) }
            try await capture(page, to: "\(directory)/apps-\(language)-\(name).png")
            try await capture(page.environment(\.dynamicTypeSize, .accessibility3),
                              to: "\(directory)/apps-\(language)-\(name)-large-text.png")
        }
    }

    private func token(_ byte: UInt8) throws -> ApplicationToken {
        let data = Data(repeating: byte, count: 128).base64EncodedString()
        return try JSONDecoder().decode(ApplicationToken.self, from: Data(#"{"data":"\#(data)"}"#.utf8))
    }
}
