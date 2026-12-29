import SwiftUI
import XCTest
@testable import FamilyShieldAgent

/// Pictures of the setup pages for the UI/UX and Language Bureaus. Runs only in the manual screenshot job.
@MainActor
final class SetupScreenshotsTests: XCTestCase {

    func testCaptureTheSetupPages() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let directory = environment["OSRA_SETUP_SCREENSHOT_DIR"] else {
            throw XCTSkip("Manual screenshot capture only")
        }
        let language = try XCTUnwrap(environment["OSRA_SETUP_SCREENSHOT_LANGUAGE"])
        XCTAssertEqual(L10n.tr("setup_connect_title"), L10n.tr("setup_connect_title", language: language),
                       "The -testLanguage launch must select the requested resource bundle")
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)

        let off = SetupState(screenTimeOn: false, locationAlways: false, ringingOn: false)
        let on = SetupState(screenTimeOn: true, locationAlways: true, ringingOn: true)
        let copy: (SetupStep) -> SetupStepCopy = { step in
            switch step {
            case .screenTime:
                return SetupStepCopy(title: ScreenTimeRow.buttonTitle, body: ScreenTimeRow.of(.notDetermined).footer,
                                     button: ScreenTimeRow.buttonTitle)
            case .location:
                return SetupStepCopy(title: L10n.tr("location_allow"), body: L10n.tr("location_footer"),
                                     button: L10n.tr("location_allow"))
            case .ringing:
                return SetupStepCopy(title: L10n.tr("alarm_setup_button"), body: L10n.tr("alarm_setup_body"),
                                     button: L10n.tr("alarm_setup_button"))
            }
        }
        let steps: (SetupState) -> AnyView = {
            AnyView(SetupStepsView(state: $0, copy: copy, onAction: { _ in }, onFinish: {}))
        }
        var offExceptScreenTime = off
        offExceptScreenTime.screenTimeOn = true
        var offExceptRinging = on
        offExceptRinging.ringingOn = false
        let pages: [(String, AnyView)] = [
            ("1-connect", AnyView(PairingView(builtInServer: URL(string: "https://example.invalid")))),
            ("2-pin", AnyView(PinSetupView {})),
            ("3-screen-time", steps(off)),
            ("4-location", steps(offExceptScreenTime)),
            ("5-still-off", AnyView(SetupDoneView(state: offExceptScreenTime, copy: copy, onAction: { _ in }, onFinish: {}))),
            ("6-protected", steps(on)),
            ("7-ringing", steps(offExceptRinging)),
            ("8-reopened", AnyView(steps(off).environment(\.setupSos, SetupSos(phase: .idle, open: {})))),
            ("9-reopened-pin", AnyView(PinSetupView {}.environment(\.setupSos, SetupSos(phase: .delivered, open: {})))),
            ("10-repair", AnyView(PairingView(builtInServer: URL(string: "https://example.invalid"), onCancel: {}))),
        ]
        for (name, page) in pages {
            try await capture(page, to: "\(directory)/setup-\(language)-\(name)-light.png", style: .light, size: .large)
            try await capture(page, to: "\(directory)/setup-\(language)-\(name)-dark-largest.png", style: .dark,
                              size: .accessibility5)
        }
    }

    private func capture(_ page: AnyView, to path: String, style: UIUserInterfaceStyle, size: DynamicTypeSize) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        let host = UIHostingController(rootView: NavigationStack { page }.tint(BrandColors.primary).environment(\.dynamicTypeSize, size))
        host.overrideUserInterfaceStyle = style
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(nanoseconds: 400_000_000)
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let data = try XCTUnwrap(image.pngData())
        try data.write(to: URL(fileURLWithPath: path))
        XCTAssertGreaterThan(data.count, 10_000, path)
    }
}
