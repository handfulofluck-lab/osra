import SwiftUI
import XCTest
@testable import FamilyShieldAgent

/// #2030: pictures of every SOS state for the UI/UX and Arabic Bureaus, by the same manual job as the ring view.
@MainActor
final class SosScreenshotsTests: XCTestCase {
    func testCaptureEverySosState() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let directory = environment["OSRA_RING_SCREENSHOT_DIR"] else {
            throw XCTSkip("Manual screenshot capture only")
        }
        let language = try XCTUnwrap(environment["OSRA_RING_SCREENSHOT_LANGUAGE"])
        XCTAssertEqual(L10n.tr("sos_need_help"), L10n.tr("sos_need_help", language: language))
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let phases: [(String, SosController.Phase)] = [
            ("countdown", .counting(secondsLeft: 5)), ("cancelled", .cancelled), ("sending", .sending),
            ("queued", .queued), ("sent", .delivered), ("failed", .failed),
        ]
        for (name, phase) in phases {
            let sos = SosController()
            sos.phase = phase
            try await capture(SosView(sos: sos) {}, to: "\(directory)/sos-\(language)-\(name).png")
            try await capture(SosView(sos: sos) {}.environment(\.dynamicTypeSize, .accessibility3),
                              to: "\(directory)/sos-\(language)-\(name)-large-text.png")
        }
        let waiting = SosController()
        waiting.phase = .queued
        try await capture(NavigationStack { Form { SosHomeSection(sos: waiting) {} }.navigationTitle(L10n.tr("status_title")) },
                          to: "\(directory)/sos-\(language)-home.png")
    }
}

@MainActor
extension XCTestCase {
    func capture<Content: View>(_ view: Content, to path: String) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        try await Task.sleep(nanoseconds: 200_000_000)
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        window.isHidden = true
        let data = try XCTUnwrap(image.pngData())
        XCTAssertGreaterThan(data.count, 1_000, path)
        try data.write(to: URL(fileURLWithPath: path))
    }
}
