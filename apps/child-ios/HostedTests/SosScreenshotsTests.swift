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

    /// #2031: every step of "Ask for help". The names are examples.
    func testCaptureAskForHelp() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let directory = environment["OSRA_RING_SCREENSHOT_DIR"] else {
            throw XCTSkip("Manual screenshot capture only")
        }
        let language = try XCTUnwrap(environment["OSRA_RING_SCREENSHOT_LANGUAGE"])
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let text = language == "ar" ? "هل يمكننا التحدث الليلة؟" : "Can we talk tonight?"
        let steps: [(String, HelpRequestController.Phase, HelpRequestController.Problem?, Bool)] = [
            ("write", .writing, nil, false), ("check", .writing, nil, true), ("not-sent", .writing, .notSent, true),
            ("changed", .writing, .recipientsChanged, true), ("sent", .sent, nil, false), ("unavailable", .unavailable, nil, false),
        ]
        let offered = HelpRequestController()
        offered.isOffered = true
        try await capture(NavigationStack {
            Form {
                SosHomeSection(sos: SosController()) {}
                HelpHomeSection(help: offered) {}
            }.navigationTitle(L10n.tr("status_title"))
        }, to: "\(directory)/help-\(language)-home.png")
        for (name, phase, problem, checking) in steps {
            // A server that never answers: `refresh()` must not replace the state that is being drawn.
            var environment = HelpRequestEnvironment()
            environment.perform = { _ in
                try await Task.sleep(nanoseconds: 60_000_000_000)
                throw URLError(.cancelled)
            }
            environment.identity = {
                AgentIdentity(apiBaseURL: URL(string: "https://api.example.invalid")!, deviceToken: "t", deviceId: "d",
                              childId: "c", familyId: "f", hmacSecret: "h")
            }
            let help = HelpRequestController(environment: environment)
            help.isOffered = true
            help.names = language == "ar" ? ["سارة", "عمر"] : ["Sara", "Omar"]
            help.maxLength = 500
            help.message = phase == .sent ? "" : text
            help.problem = problem
            help.phase = phase
            let view = HelpRequestView(help: help, sos: SosController(), checking: checking) {}
            try await capture(view, to: "\(directory)/help-\(language)-\(name).png")
            try await capture(view.environment(\.dynamicTypeSize, .accessibility3), to: "\(directory)/help-\(language)-\(name)-large-text.png")
        }
    }

    private func capture<Content: View>(_ view: Content, to path: String) async throws {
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
