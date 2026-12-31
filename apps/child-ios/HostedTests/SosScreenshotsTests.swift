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
        let phases: [(String, SosController.Phase, Bool)] = [
            ("countdown", .counting(secondsLeft: 5), false), ("cancelled", .cancelled, false),
            ("sending", .sending, false), ("sent", .delivered, false),
            ("not-sent-yet-no-internet", .queued, true), ("not-sent-yet-no-answer", .queued, false),
            ("not-sent-no-internet", .failed, true), ("not-sent", .failed, false),
        ]
        for (name, phase, offline) in phases {
            let sos = SosController()
            sos.isConnected = !offline
            sos.failedOffline = offline
            sos.phase = phase
            try await capture(SosView(sos: sos) {}, to: "\(directory)/sos-\(language)-\(name).png")
            try await capture(SosView(sos: sos) {}.environment(\.dynamicTypeSize, .accessibility3),
                              to: "\(directory)/sos-\(language)-\(name)-large-text.png")
            guard phase == .queued || phase == .failed else { continue }
            try await capture(SosView(sos: sos) {}.environment(\.dynamicTypeSize, .accessibility3), scrolledToEnd: true,
                              to: "\(directory)/sos-\(language)-\(name)-large-text-end.png")
        }
        let waiting = SosController()
        waiting.phase = .queued
        let home = NavigationStack { Form { SosHomeSection(sos: waiting) {} }.navigationTitle(L10n.tr("pair_section_title")) }
        try await captureLooks(home, to: "\(directory)/sos-\(language)-home")
    }

    /// #2024: the home screen of a locked phone with the "Parent PIN" button, and the page it opens.
    func testCaptureTheParentPinOnALockedPhone() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let directory = environment["OSRA_RING_SCREENSHOT_DIR"] else {
            throw XCTSkip("Manual screenshot capture only")
        }
        let language = try XCTUnwrap(environment["OSRA_RING_SCREENSHOT_LANGUAGE"])
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let platform = PinUnlock.parts
        PinUnlock.parts = { $0 == ShieldSet.lock.rawValue ? .apps : [] }
        XCTAssertTrue(ParentPinStore.set("4729"))
        defer {
            PinUnlock.parts = platform
            ParentPinStore.clear()
        }
        XCTAssertTrue(PinUnlock.isOffered)
        let now = Date()
        let home = NavigationStack {
            Form {
                SosHomeSection(sos: SosController()) {}
                PinUnlockSection {}
                Section {
                    PairedCard(state: SyncStatus.state(syncedAt: now, now: now), now: now, syncing: false, syncFailed: false) {}
                }
            }
            .navigationTitle(L10n.tr("pair_section_title"))
        }
        func page(_ message: String?) -> AnyView {
            AnyView(PinUnlockPage(message: message) {})
        }
        // At the largest text the row is below the edge of the home picture.
        let views = [("home", AnyView(home)), ("row", AnyView(Form { PinUnlockSection {} })), ("page", page(nil)),
                     ("wrong", page(PinGateMessage.text(for: .wrong(attemptsLeft: 4)))),
                     ("waiting", page(PinGateMessage.text(for: .locked(seconds: 30)))),
                     ("failed", page(L10n.tr("sos_retry"))),
                     ("choices", AnyView(PinUnlockPage(choices: OpenLength.allCases) {}.tint(BrandColors.primary)))]
        for (name, view) in views {
            let path = "\(directory)/pin-\(language)-\(name)"
            try await capture(view, to: "\(path)-light.png")
            try await capture(view, dark: true, to: "\(path)-dark.png")
            try await capture(view.environment(\.dynamicTypeSize, .accessibility5), to: "\(path)-largest-text.png")
        }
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
        let sentBefore = HelpSentStore.load(now: Date())
        defer { HelpSentStore.save(sentBefore) }
        let steps: [(String, HelpRequestController.Phase, HelpRequestController.Problem?, Bool)] = [
            ("write", .writing, nil, false), ("check", .writing, nil, true), ("not-sent", .writing, .notSent, true),
            ("changed", .writing, .recipientsChanged, true), ("too-many", .writing, .tooMany, true),
            ("refused", .writing, .refused, true), ("sending", .sending, nil, true), ("sent", .sent, nil, false),
            ("not-deleted", .sent, .notDeleted, false), ("unavailable", .unavailable, nil, false),
        ]
        let offered = HelpRequestController()
        offered.isOffered = true
        try await captureLooks(NavigationStack {
            Form {
                SosHomeSection(sos: SosController()) {}
                HelpHomeSection(help: offered) {}
            }.navigationTitle(L10n.tr("pair_section_title"))
        }, to: "\(directory)/help-\(language)-home")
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
            // `refresh()` reads this store, so the message that can be taken back has to be in it.
            HelpSentStore.save(phase == .sent ? [HelpSentMessage(id: "example", sentAt: Date())] : [])
            let help = HelpRequestController(environment: environment)
            help.isOffered = true
            help.names = language == "ar" ? ["سارة", "عمر"] : ["Sara", "Omar"]
            help.maxLength = 500
            help.message = phase == .sent ? "" : text
            help.problem = problem
            help.phase = phase
            let view = HelpRequestView(help: help, sos: SosController(), checking: checking) {}
            try await captureLooks(view, to: "\(directory)/help-\(language)-\(name)")
            try await capture(view.environment(\.dynamicTypeSize, .accessibility3), scrolledToEnd: true,
                              to: "\(directory)/help-\(language)-\(name)-large-text-end.png")
            guard name == "sent" else { continue }
            let ask = { help.askToTakeBack(HelpSentMessage(id: "example", sentAt: Date())) }
            for (look, dark, large) in [("", false, false), ("-dark", true, false), ("-large-text", false, true)] {
                try await capture(view, dark: dark, largeSystemText: large, asking: ask,
                                  to: "\(directory)/help-\(language)-take-back\(look).png")
                help.keepMessage()
            }
        }
    }

    /// The home page's own pieces: all well, something to fix, and Parent settings open. The name is an example.
    func testCaptureTheHomePage() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let directory = environment["OSRA_RING_SCREENSHOT_DIR"] else {
            throw XCTSkip("Manual screenshot capture only")
        }
        let language = try XCTUnwrap(environment["OSRA_RING_SCREENSHOT_LANGUAGE"])
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let now = Date()
        let identity = AgentIdentity(apiBaseURL: URL(string: "https://api.example.invalid")!, deviceToken: "t", deviceId: "d",
                                     childId: "c", familyId: "f", hmacSecret: "h", childName: language == "ar" ? "سارة" : "Sara")
        for (name, well, open) in [("well", true, false), ("fix", false, false), ("parent", true, true)] {
            let synced = now.addingTimeInterval(well ? -300 : -7200)
            let page = NavigationStack {
                Form {
                    SosHomeSection(sos: SosController()) {}
                    Section {
                        PairedCard(state: SyncStatus.state(syncedAt: synced, now: now), now: now,
                                   syncing: false, syncFailed: !well) {}
                    }
                    Section {
                        ScreenTimeGrantRows(row: ScreenTimeRow.of(well ? .approved : .denied)) {}
                    }
                    Section {
                        LocationGrantRows(grant: well ? .background : .noAccess, action: well ? .hidden : .openSettings) {}
                    }
                    ParentSettingsSection(identity: identity, isOpen: .constant(open)) {}
                }
                .navigationTitle(L10n.tr("pair_section_title"))
                .toolbar { OsraMarkToolbarItem() }
            }
            let path = "\(directory)/kids-\(language)-home-\(name)"
            try await captureLooks(page.tint(BrandColors.primary), to: path)
            // The rest of the page, at both sizes.
            guard name != "well" else { continue }
            try await capture(page.tint(BrandColors.primary), scrolledToEnd: true, to: "\(path)-end.png")
            try await capture(page.tint(BrandColors.primary).environment(\.dynamicTypeSize, .accessibility3),
                              scrolledToEnd: true, to: "\(path)-large-text-end.png")
        }
    }

    /// Light, dark and large text.
    private func captureLooks<Content: View>(_ view: Content, to path: String) async throws {
        try await capture(view, to: "\(path).png")
        try await capture(view, dark: true, to: "\(path)-dark.png")
        try await capture(view.environment(\.dynamicTypeSize, .accessibility3), to: "\(path)-large-text.png")
    }
}

@MainActor
extension XCTestCase {
    /// The list of a form, or else the page's own scroll view.
    private func scrollView(in view: UIView) -> UIScrollView? {
        find(UICollectionView.self, in: view) ?? find(UIScrollView.self, in: view)
    }

    private func find<Found: UIView>(_ type: Found.Type, in view: UIView) -> Found? {
        if let found = view as? Found { return found }
        return view.subviews.lazy.compactMap { self.find(type, in: $0) }.first
    }

    func capture<Content: View>(_ view: Content, dark: Bool = false, scrolledToEnd: Bool = false,
                                largeSystemText: Bool = false, asking: (() -> Void)? = nil,
                                to path: String) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.rootViewController = UIHostingController(rootView: view)
        // An alert is drawn by iOS, which reads the size from the window and not from the SwiftUI view.
        if largeSystemText, #available(iOS 17.0, *) {
            window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
        }
        window.makeKeyAndVisible()
        try await Task.sleep(nanoseconds: 200_000_000)
        if let asking {
            asking()
            try await Task.sleep(nanoseconds: 1_500_000_000)
            XCTAssertNotNil(window.rootViewController?.presentedViewController, "no question on the screen: \(path)")
        }
        if scrolledToEnd {
            let list = try XCTUnwrap(scrollView(in: window), path)
            // Rows below the edge get their real height only once they were on the screen, so until it stays put.
            var last: CGFloat = -1
            for _ in 0..<8 {
                let end = list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height
                guard end != last else { break }
                last = end
                list.setContentOffset(CGPoint(x: 0, y: max(end, -list.adjustedContentInset.top)), animated: false)
                try await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        window.isHidden = true
        let data = try XCTUnwrap(image.pngData())
        XCTAssertGreaterThan(data.count, 1_000, path)
        try data.write(to: URL(fileURLWithPath: path))
    }
}
