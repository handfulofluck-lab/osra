import AppKit
import OSRAMacMenuLink
import SwiftUI
import XCTest
@testable import OSRAMacMenu

/// The menu's side of a Lock. Each names its mutant.
@MainActor
final class ScreenModelTests: XCTestCase {
    private final class Cover: ScreenCovering {
        var showing = ScreenNotice.Reason.open
        var shown: [ScreenNotice] = []
        var works = true

        func show(_ notice: ScreenNotice) {
            shown.append(notice)
            if works { showing = notice.reason }
        }

        func hide() { showing = .open }
    }

    private let cover = Cover()
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)
    private var answer: ScreenNotice?
    private var reported: [ScreenNotice.Reason] = []

    private func makeModel() -> ScreenModel {
        ScreenModel(cover: cover, now: { [unowned self] in self.clock }) { [unowned self] showing in
            self.reported.append(showing)
            return self.answer
        }
    }

    // Mutant: reporting what was asked for and not what is on the screen.
    func testItReportsWhatIsReallyShown() async {
        let model = makeModel()
        cover.works = false
        answer = ScreenNotice(.locked)
        _ = await model.step()
        _ = await model.step()
        XCTAssertEqual(reported, [.open, .open])
        cover.works = true
        let changed = await model.step()
        XCTAssertTrue(changed)
        _ = await model.step()
        XCTAssertEqual(reported.last, .locked)
    }

    // Mutant: covering once and never looking again, so a new display stays free.
    func testAnOpenLockIsPutUpAgainEveryTime() async {
        let model = makeModel()
        answer = ScreenNotice(.locked)
        for _ in 0..<3 { _ = await model.step() }
        XCTAssertEqual(cover.shown.count, 3)
    }

    // Mutant: a child ending the lock by a short silence of the daemon, or shut out for good by a long one.
    func testASilentDaemonLiftsTheLockOnlyAfterTenMinutes() async {
        let model = makeModel()
        answer = ScreenNotice(.locked)
        _ = await model.step()
        answer = nil
        clock += ScreenModel.patience
        _ = await model.step()
        XCTAssertEqual(cover.showing, .locked)
        clock += 1
        _ = await model.step()
        XCTAssertEqual(cover.showing, .open)
    }

    // Mutant: a missing word, or a bedtime without its end, in one of the languages.
    func testEveryLanguageSaysWhyTheScreenIsCovered() {
        for language in MenuText.languages {
            let text = MenuText(language: language, hours: .zeroToTwentyThree)
            let locked = text.title(ScreenNotice(.locked))
            XCTAssertFalse(locked.isEmpty || locked.contains("_"), language)
            XCTAssertNotNil(text.detail(ScreenNotice(.locked)), language)
            let bedtime = text.title(ScreenNotice(.bedtime, until: "07:00"))
            XCTAssertFalse(bedtime.isEmpty, language)
            let all = bedtime + (text.detail(ScreenNotice(.bedtime, until: "07:00")) ?? "")
            XCTAssertTrue(all.contains("07:00"), "\(language): \(all)")
            XCTAssertFalse(all.contains("%"), "\(language): \(all)")
        }
    }

    // Mutant: a 24-hour time on a Mac with a 12-hour clock, or Arabic digits.
    func testTheTimeFollowsTheMacsClock() {
        for language in MenuText.languages {
            XCTAssertEqual(MenuText(language: language, hours: .zeroToTwentyThree).clock("19:30"), "19:30", language)
            let twelve = MenuText(language: language, hours: .oneToTwelve).clock("19:30")
            XCTAssertTrue(twelve.contains(language == "id" ? "7.30" : "7:30") && !twelve.contains("19"), "\(language): \(twelve)")
            XCTAssertNotEqual(twelve, MenuText(language: language, hours: .oneToTwelve).clock("07:30"), language)
        }
    }

    // Mutant: a lock screen that is taller than a small display, so the SOS or its advice is cut off.
    func testEveryStateFitsASmallDisplay() {
        for language in MenuText.languages {
            for phase in SosStatus.Phase.allCases {
                let panel = LockPanel(notice: ScreenNotice(.locked), status: SosStatus(phase, secondsLeft: 5),
                                      wasCancelled: false, text: MenuText(language: language)) { _ in }
                    .frame(width: 1280)
                let height = NSHostingView(rootView: panel).fittingSize.height
                XCTAssertLessThanOrEqual(height, 800, "\(language) \(phase)")
            }
        }
    }

    /// The lock screen in every language, saved for the Bureaus when CI names a folder.
    func testTheLockScreenCanBeDrawn() throws {
        let folder = ProcessInfo.processInfo.environment["OSRA_MENU_PICTURES"].map { URL(fileURLWithPath: $0) }
        if let folder { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        for language in MenuText.languages {
            for (name, notice, status) in [("locked", ScreenNotice(.locked), SosStatus.idle),
                                           ("bedtime", ScreenNotice(.bedtime, until: "07:00"), .idle),
                                           ("bedtime-12-hours", ScreenNotice(.bedtime, until: "07:00"), .idle),
                                           ("locked-sos-waiting", ScreenNotice(.locked), SosStatus(.waiting))] {
                let panel = LockPanel(notice: notice, status: status, wasCancelled: false,
                                      text: MenuText(language: language,
                                                     hours: name == "bedtime-12-hours" ? .oneToTwelve : .zeroToTwentyThree)) { _ in }
                    .frame(width: 1280, height: 800)
                    .background(SosPanel.background)
                let image = try XCTUnwrap(ImageRenderer(content: panel).cgImage, language)
                XCTAssertEqual(image.width, 1280)
                guard let folder else { continue }
                let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                try png.write(to: folder.appendingPathComponent("lock-\(name)-\(language).png"))
            }
        }
    }
}
