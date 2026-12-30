import FamilyControls
import ManagedSettings
import SwiftUI
import XCTest
@testable import FamilyShieldAgent

/// Every page of OSRA Kids for the UI/UX Bureau: light and dark, normal and largest text, and every page scrolled to
/// its end. Runs only by hand, once per language. The page the child sees is never changed for the picture.
/// Not here, because iOS draws them: the block screens, Apple's app list and the permission questions.
@MainActor
final class EveryPageScreenshotsTests: XCTestCase {
    private struct Page {
        let name: String
        let view: () -> AnyView
        /// For a question that iOS draws over the page.
        var ask: (() -> Void)?
        var afterwards: (() -> Void)?

        init<Content: View>(_ name: String, ask: (() -> Void)? = nil, afterwards: (() -> Void)? = nil,
                            _ view: @escaping () -> Content) {
            self.name = name
            self.view = { AnyView(view()) }
            self.ask = ask
            self.afterwards = afterwards
        }
    }

    private var directory = ""
    private var language = ""
    private var index: [String] = []

    func testCaptureEveryPage() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let directory = environment["OSRA_PAGES_DIR"] else {
            throw XCTSkip("Manual screenshot capture only")
        }
        guard #available(iOS 17.0, *) else { throw XCTSkip("The largest text size needs an iOS 17 simulator") }
        self.directory = directory
        language = try XCTUnwrap(environment["OSRA_PAGES_LANGUAGE"])
        XCTAssertEqual(L10n.tr("sos_need_help"), L10n.tr("sos_need_help", language: language),
                       "The -testLanguage launch must select the requested resource bundle")
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)

        let sentBefore = HelpSentStore.load(now: Date())
        let groups = AppGroupStore<FamilyActivitySelection>()
        let groupsBefore = groups.load()
        defer {
            HelpSentStore.save(sentBefore)
            groups.save(groupsBefore)
        }

        var number = 0
        for page in try setupPages() + homePages() + sosPages() + parentPages() {
            number += 1
            try await capture(page, number: number)
        }
        // These read what is saved on the phone, so each is saved right before its pictures.
        groups.save(AppGroupList())
        number += 1
        try await capture(Page("parent-groups-empty") { NavigationStack { AppGroupsView() } }, number: number)
        groups.save(try exampleGroups())
        XCTAssertEqual(groups.load().groups.count, 2, "the example groups were not saved")
        number += 1
        try await capture(Page("parent-groups-two") { NavigationStack { AppGroupsView() } }, number: number)
        for page in helpPages() {
            number += 1
            HelpSentStore.save(page.sent ? [HelpSentMessage(id: "example", sentAt: Date())] : [])
            try await capture(page.page, number: number)
        }
        try index.joined(separator: "\n").write(toFile: "\(directory)/pages-\(language).txt", atomically: true, encoding: .utf8)
    }

    // MARK: - The pages

    private func setupPages() -> [Page] {
        let copy: (SetupStep) -> SetupStepCopy = { step in
            switch step {
            case .screenTime:
                return SetupStepCopy(title: ScreenTimeRow.buttonTitle, body: ScreenTimeRow.of(.notDetermined).footer,
                                     button: ScreenTimeRow.buttonTitle)
            case .location:
                return SetupStepCopy(title: L10n.tr("location_allow"),
                                     body: L10n.tr(LocationPermissionAction.askWhenInUse.explanationKey),
                                     button: L10n.tr("location_allow"))
            case .ringing:
                return SetupStepCopy(title: L10n.tr("alarm_setup_button"), body: L10n.tr("alarm_setup_body"),
                                     button: L10n.tr("alarm_setup_button"))
            }
        }
        // Location was refused before, so only the Settings app can change it.
        let settingsCopy: (SetupStep) -> SetupStepCopy = { _ in
            let action = LocationPermissionAction.openSettings
            return SetupStepCopy(title: L10n.tr("location_allow"), body: L10n.tr(action.explanationKey),
                                 button: action.buttonTitle ?? "")
        }
        func steps(_ screenTime: Bool, _ location: Bool, _ ringing: Bool,
                   _ copy: @escaping (SetupStep) -> SetupStepCopy) -> some View {
            NavigationStack {
                SetupStepsView(state: SetupState(screenTimeOn: screenTime, locationAlways: location, ringingOn: ringing),
                               copy: copy, onAction: { _ in }, onFinish: {})
            }
        }
        return [
            Page("setup-connect") {
                NavigationStack { PairingView(builtInServer: URL(string: "https://example.invalid")) }
            },
            Page("setup-pin") { NavigationStack { PinSetupView {} } },
            Page("setup-screen-time") { steps(false, false, false, copy) },
            Page("setup-location") { steps(true, false, false, copy) },
            Page("setup-location-refused") { steps(true, false, false, settingsCopy) },
            Page("setup-ringing") { steps(true, true, false, copy) },
            Page("setup-still-off") {
                NavigationStack {
                    SetupDoneView(state: SetupState(screenTimeOn: true, locationAlways: false, ringingOn: false),
                                  copy: copy, onAction: { _ in }, onFinish: {})
                }
            },
            Page("setup-protected") { steps(true, true, true, copy) },
            Page("setup-reopened-pin") {
                NavigationStack { PinSetupView {} }.environment(\.setupSos, SetupSos(phase: .delivered, open: {}))
            },
            Page("setup-reopened-screen-time") {
                steps(false, false, false, copy).environment(\.setupSos, SetupSos(phase: .idle, open: {}))
            },
        ]
    }

    /// The same pieces, in the same order, as `AgentRootView`. The child's name is an example.
    private func home(sos: SosController.Phase = .idle, help: Bool = false, syncedAgo: TimeInterval = 300,
                      screenTime: ScreenTimeStatus = .approved, ringing: AlarmRingingStatus = .approved,
                      location: LocationGrant = .background, action: LocationPermissionAction = .hidden,
                      parent: Bool = false) -> some View {
        let now = Date()
        let identity = AgentIdentity(apiBaseURL: URL(string: "https://api.example.invalid")!, deviceToken: "t",
                                     deviceId: "d", childId: "c", familyId: "f", hmacSecret: "h",
                                     childName: language == "ar" ? "سارة" : "Sara")
        let sosController = SosController()
        sosController.phase = sos
        let helpController = HelpRequestController()
        helpController.isOffered = help
        let stale = syncedAgo > 3600
        return NavigationStack {
            Form {
                SosHomeSection(sos: sosController) {}
                HelpHomeSection(help: helpController) {}
                Section {
                    PairedCard(state: SyncStatus.state(syncedAt: now.addingTimeInterval(-syncedAgo), now: now), now: now,
                               syncing: false, syncFailed: stale) {}
                }
                Section { ScreenTimeGrantRows(row: ScreenTimeRow.of(screenTime)) {} }
                if let row = AlarmRingingRow.of(ringing) {
                    Section {
                        Text(row.body)
                        Button(row.buttonTitle) {}
                    }
                }
                Section { LocationGrantRows(grant: location, action: action) {} }
                ParentSettingsSection(identity: identity, isOpen: .constant(parent)) {}
            }
            .navigationTitle(L10n.tr("pair_section_title"))
            .toolbar { OsraMarkToolbarItem() }
        }
    }

    private func homePages() -> [Page] {
        [
            Page("home-all-well") { self.home() },
            Page("home-with-ask-for-help") { self.home(help: true) },
            Page("home-sos-waiting") { self.home(sos: .queued) },
            Page("home-not-allowed-yet") {
                self.home(screenTime: .notDetermined, ringing: .notDetermined, location: .noAccess, action: .askWhenInUse)
            },
            Page("home-to-fix") {
                self.home(syncedAgo: 7200, screenTime: .denied, ringing: .denied, location: .noAccess,
                          action: .openSettings)
            },
            Page("home-parent-settings-open") { self.home(parent: true) },
        ]
    }

    private func sosPages() -> [Page] {
        let phases: [(String, SosController.Phase)] = [
            ("countdown", .counting(secondsLeft: 5)), ("cancelled", .cancelled), ("sending", .sending),
            ("queued", .queued), ("sent", .delivered), ("failed", .failed),
        ]
        return phases.map { name, phase in
            let sos = SosController()
            sos.phase = phase
            return Page("sos-\(name)") { SosView(sos: sos) {} }
        }
    }

    private func parentPages() throws -> [Page] {
        let three = try Set((1...3).map { try token(UInt8($0)) })
        func gate(_ message: String?) -> some View {
            NavigationStack {
                PinGateView(title: L10n.tr("groups"), pin: .constant(""), message: .constant(message), onUnlock: {},
                            showsButtons: true)
            }
        }
        return [
            Page("ring") { RingView(controller: RingController.shared) },
            Page("parent-pin") { gate(nil) },
            Page("parent-pin-wrong") { gate(PinGateMessage.text(for: .wrong(attemptsLeft: 3))) },
            Page("parent-pin-locked") { gate(PinGateMessage.text(for: .locked(seconds: 60))) },
            Page("parent-always-open-empty") { NavigationStack { AlwaysOpenView(saved: []) } },
            Page("parent-always-open-three") { NavigationStack { AlwaysOpenView(saved: three) } },
            Page("parent-always-open-refused") {
                NavigationStack { AlwaysOpenView(saved: three, error: L10n.tr("always_open_error_single")) }
            },
        ]
    }

    private func helpPages() -> [(page: Page, sent: Bool)] {
        let text = language == "ar" ? "هل يمكننا التحدث الليلة؟" : "Can we talk tonight?"
        let steps: [(String, HelpRequestController.Phase, HelpRequestController.Problem?, Bool)] = [
            ("write", .writing, nil, false), ("check", .writing, nil, true), ("not-sent", .writing, .notSent, true),
            ("changed", .writing, .recipientsChanged, true), ("too-many", .writing, .tooMany, true),
            ("refused", .writing, .refused, true), ("sending", .sending, nil, true), ("sent", .sent, nil, false),
            ("not-deleted", .sent, .notDeleted, false), ("unavailable", .unavailable, nil, false),
        ]
        var pages: [(page: Page, sent: Bool)] = []
        for (name, phase, problem, checking) in steps {
            // A server that never answers: `refresh()` must not replace the state that is being drawn.
            var environment = HelpRequestEnvironment()
            environment.perform = { _ in
                try await Task.sleep(nanoseconds: 600_000_000_000)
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
            let view = { HelpRequestView(help: help, sos: SosController(), checking: checking) {} }
            pages.append((Page("help-\(name)", view), phase == .sent))
            if name == "sent" {
                pages.append((Page("help-take-back", ask: {
                    help.askToTakeBack(HelpSentMessage(id: "example", sentAt: Date()))
                }, afterwards: { help.keepMessage() }, view), true))
            }
        }
        return pages
    }

    private func exampleGroups() throws -> AppGroupList<FamilyActivitySelection> {
        var games = FamilyActivitySelection()
        games.applicationTokens = try Set((1...3).map { try token(UInt8($0)) })
        var videos = FamilyActivitySelection()
        videos.applicationTokens = [try token(4)]
        var list = AppGroupList<FamilyActivitySelection>()
        list.add(label: language == "ar" ? "ألعاب" : "Games", selection: games, blocked: true)
        list.add(label: language == "ar" ? "فيديو" : "Videos", selection: videos)
        return list
    }

    /// The simulator has no real app tokens, so the rows show no app name or icon.
    private func token(_ byte: UInt8) throws -> ApplicationToken {
        let data = Data(repeating: byte, count: 128).base64EncodedString()
        return try JSONDecoder().decode(ApplicationToken.self, from: Data(#"{"data":"\#(data)"}"#.utf8))
    }

    // MARK: - The pictures

    @available(iOS 17.0, *)
    private func capture(_ page: Page, number: Int) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for dark in [false, true] {
            for largest in [false, true] {
                let window = UIWindow(windowScene: scene)
                window.frame = scene.screen.bounds
                window.overrideUserInterfaceStyle = dark ? .dark : .light
                // On the window, as a setting of the phone would be: bars and iOS's own questions follow it too.
                window.traitOverrides.preferredContentSizeCategory =
                    largest ? .accessibilityExtraExtraExtraLarge : .large
                window.rootViewController = UIHostingController(rootView: page.view().tint(BrandColors.primary))
                window.makeKeyAndVisible()
                try await Task.sleep(nanoseconds: 400_000_000)
                let name = String(format: "%02d", number) + "-\(page.name)-\(language)-\(dark ? "dark" : "light")-"
                    + (largest ? "largest" : "normal")
                if let ask = page.ask {
                    ask()
                    try await Task.sleep(nanoseconds: 1_500_000_000)
                    XCTAssertNotNil(window.rootViewController?.presentedViewController, "no question: \(name)")
                    try save(window, name)
                    page.afterwards?()
                } else {
                    try await saveToTheEnd(window, name)
                }
                window.isHidden = true
            }
        }
    }

    /// One picture per screenful, with a little overlap, until the page ends.
    private func saveToTheEnd(_ window: UIWindow, _ name: String) async throws {
        try save(window, name)
        guard let list = scrollView(in: window) else { return }
        for part in 2...20 {
            let end = list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height
            guard end - list.contentOffset.y > 8 else { return }
            let seen = list.bounds.height - list.adjustedContentInset.top - list.adjustedContentInset.bottom
            let next = min(end, list.contentOffset.y + max(seen - 60, 100))
            list.setContentOffset(CGPoint(x: list.contentOffset.x, y: next), animated: false)
            try await Task.sleep(nanoseconds: 300_000_000)
            try save(window, "\(name)-part\(part)")
        }
        XCTFail("the page did not end after 20 pictures: \(name)")
    }

    private func save(_ window: UIWindow, _ name: String) throws {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let data = try XCTUnwrap(image.pngData())
        XCTAssertGreaterThan(data.count, 10_000, name)
        try data.write(to: URL(fileURLWithPath: "\(directory)/\(name).png"))
        index.append("\(name).png")
    }

    /// The outermost list of the page. A text box scrolls too, but it is not the page.
    private func scrollView(in view: UIView) -> UIScrollView? {
        if let found = view as? UIScrollView, !(view is UITextView) { return found }
        return view.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
    }
}
