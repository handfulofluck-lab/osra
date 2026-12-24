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
            let text = MenuText(language: language)
            let locked = text.title(ScreenNotice(.locked))
            XCTAssertFalse(locked.isEmpty || locked.contains("_"), language)
            XCTAssertNotNil(text.detail(ScreenNotice(.locked)), language)
            let bedtime = text.title(ScreenNotice(.bedtime, until: "07:00"))
            XCTAssertTrue(bedtime.contains("07:00"), "\(language): \(bedtime)")
            XCTAssertFalse(bedtime.contains("%"), "\(language): \(bedtime)")
        }
    }

    /// The lock screen in every language, saved for the Bureaus when CI names a folder.
    func testTheLockScreenCanBeDrawn() throws {
        let folder = ProcessInfo.processInfo.environment["OSRA_MENU_PICTURES"].map { URL(fileURLWithPath: $0) }
        if let folder { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        for language in MenuText.languages {
            for notice in [ScreenNotice(.locked), ScreenNotice(.bedtime, until: "07:00")] {
                let panel = LockPanel(notice: notice, status: .idle, wasCancelled: false,
                                      text: MenuText(language: language)) { _ in }
                    .frame(width: 1280, height: 800)
                    .background(SosPanel.background)
                let image = try XCTUnwrap(ImageRenderer(content: panel).cgImage, language)
                XCTAssertEqual(image.width, 1280)
                guard let folder else { continue }
                let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                try png.write(to: folder.appendingPathComponent("lock-\(notice.reason.rawValue)-\(language).png"))
            }
        }
    }
}
