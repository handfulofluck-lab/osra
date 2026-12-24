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

    /// #2024: the home screen of a locked phone with the "Parent PIN" button, and the page it opens.
    func testCaptureTheParentPinOnALockedPhone() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let directory = environment["OSRA_RING_SCREENSHOT_DIR"] else {
            throw XCTSkip("Manual screenshot capture only")
        }
        let language = try XCTUnwrap(environment["OSRA_RING_SCREENSHOT_LANGUAGE"])
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let platform = PinUnlock.isShielded
        PinUnlock.isShielded = { $0 == ShieldSet.lock.rawValue }
        XCTAssertTrue(ParentPinStore.set("4729"))
        defer {
            PinUnlock.isShielded = platform
            ParentPinStore.clear()
        }
        XCTAssertTrue(PinUnlock.isOffered)
        let home = NavigationStack {
            Form {
                SosHomeSection(sos: SosController()) {}
                PinUnlockSection {}
                Section(header: Text(L10n.tr("pair_section_title"))) {
                    Label(L10n.tr("status_paired"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
            .navigationTitle(L10n.tr("status_title"))
        }
        func page(_ message: String?) -> AnyView {
            AnyView(NavigationStack {
                PinGateView(title: L10n.tr("pin_parent"), pin: .constant(""), message: .constant(message), onUnlock: {},
                            showsButtons: true)
                    .navigationBarTitleDisplayMode(.inline)
            })
        }
        let views = [("home", AnyView(home)), ("page", page(nil)),
                     ("wrong", page(PinGateMessage.text(for: .wrong(attemptsLeft: 4)))),
                     ("waiting", page(PinGateMessage.text(for: .locked(seconds: 30))))]
        for (name, view) in views {
            let path = "\(directory)/pin-\(language)-\(name)"
            try await capture(view, to: "\(path)-light.png", style: .light)
            try await capture(view, to: "\(path)-dark.png", style: .dark)
            try await capture(view.environment(\.dynamicTypeSize, .accessibility5), to: "\(path)-largest-text.png", style: .light)
        }
    }

    private func capture<Content: View>(_ view: Content, to path: String,
                                        style: UIUserInterfaceStyle = .unspecified) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.overrideUserInterfaceStyle = style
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
