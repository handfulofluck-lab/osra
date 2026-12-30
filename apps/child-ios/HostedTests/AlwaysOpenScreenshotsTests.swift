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

        // The questions before something is deleted, and the PIN page with the longest title.
        let store = AppGroupStore<FamilyActivitySelection>()
        let before = store.load()
        defer { store.save(before) }
        var games = FamilyActivitySelection()
        games.applicationTokens = three
        var list = AppGroupList<FamilyActivitySelection>()
        let added = list.add(label: language == "ar" ? "ألعاب" : "Games", selection: games, blocked: true)
        let id = try XCTUnwrap(added)
        store.save(list)
        let gate = NavigationStack { PinGateView(title: L10n.tr("always_open")) {} }
        for (look, large) in [("", false), ("-large-text", true)] {
            let path = "\(directory)/apps-\(language)"
            let size: DynamicTypeSize = large ? .accessibility3 : .large
            try await capture(gate.environment(\.dynamicTypeSize, size), to: "\(path)-pin\(look).png")
            try await capture(NavigationStack { AppGroupsView() }.environment(\.dynamicTypeSize, size), to: "\(path)-groups\(look).png")
            // The question is open from the start, so there is nothing to tap; `asking` waits for it.
            try await capture(NavigationStack { AppGroupsView(askingToDelete: id) }, largeSystemText: large, asking: {},
                              to: "\(path)-ask-delete\(look).png")
            try await capture(NavigationStack { AlwaysOpenView(saved: three, askingToRemove: true) }, largeSystemText: large, asking: {},
                              to: "\(path)-ask-remove\(look).png")
        }
    }

    private func token(_ byte: UInt8) throws -> ApplicationToken {
        let data = Data(repeating: byte, count: 128).base64EncodedString()
        return try JSONDecoder().decode(ApplicationToken.self, from: Data(#"{"data":"\#(data)"}"#.utf8))
    }
}
