import AppKit
import OSRAMacMenuLink
import SwiftUI
import XCTest
@testable import OSRAMacMenu

/// The menu's word on a closed app. Each names its mutant.
@MainActor
final class ClosedAppTests: XCTestCase {
    // Mutant: telling the child again every two seconds, about an app from before the login, or never.
    func testEachClosedAppIsShownOnceAndAskedToQuit() async {
        var answer: ClosedApp? = ClosedApp(number: 3, pid: 30, name: "Old")
        var shown: [Int] = []
        var quit: [pid_t] = []
        let model = ClosedAppModel(show: { shown.append($0.number) }, quit: { quit.append($0) }, ask: { _ in answer })
        await model.step()
        XCTAssertEqual(shown, [], "closed before this menu started")
        answer = nil
        await model.step()
        answer = ClosedApp(number: 4, pid: 40, name: "Game")
        await model.step()
        await model.step()
        XCTAssertEqual(shown, [4])
        XCTAssertEqual(quit, [40])
        answer = ClosedApp(number: 1, pid: 50, name: "Game")
        await model.step()
        XCTAssertEqual(shown, [4, 1], "the daemon was restarted and counts from one")
    }

    // Mutant: only the last of several apps told and asked to quit, so the others lose their work without a word.
    func testAppsClosedTogetherAreEachShownAndAskedToQuit() async {
        var apps = [ClosedApp(number: 1, pid: 10, name: "Old")]
        var quit: [pid_t] = []
        let model = ClosedAppModel(show: { _ in }, quit: { quit.append($0) }, ask: { number in
            number < 0 ? apps.last : apps.first { $0.number > number } ?? apps.last
        })
        await model.step()
        apps += [ClosedApp(number: 2, pid: 20, name: "Chess"), ClosedApp(number: 3, pid: 30, name: "Game")]
        await model.step()
        await model.step()
        XCTAssertEqual(quit, [20, 30])
    }

    // Mutant: a second window over the first, or a new place each time the same app is opened.
    func testSeveralWindowsStandSideBySide() {
        XCTAssertEqual(ClosedAppWindow.place(for: "A", showing: [:]), 0)
        XCTAssertEqual(ClosedAppWindow.place(for: "B", showing: [0: "A"]), 1)
        XCTAssertEqual(ClosedAppWindow.place(for: "B", showing: [0: "A", 1: "B"]), 1)
        XCTAssertEqual(ClosedAppWindow.place(for: "C", showing: [1: "B"]), 0)
        XCTAssertEqual(ClosedAppWindow.place(for: "D", showing: [0: "A", 1: "B", 2: "C"]), 0)
        let area = NSRect(x: 0, y: 0, width: 1280, height: 700)
        let frames = (0..<3).map {
            NSRect(origin: ClosedAppWindow.origin(of: NSSize(width: 320, height: 200), in: area, place: $0),
                   size: NSSize(width: 320, height: 200))
        }
        XCTAssertTrue(frames.allSatisfy(area.contains))
        XCTAssertFalse(frames[0].intersects(frames[1]) || frames[0].intersects(frames[2]) || frames[1].intersects(frames[2]))
    }

    // Mutant: "closes in a few seconds" gone before the app is, staying for ever, or said of an app that closed at once.
    func testAnAppThatWasOpenKeepsItsWarningUntilItIsClosed() {
        let open = ClosedApp(number: 1, pid: 1, name: "Chess", wasOpen: true)
        let again = ClosedApp(number: 1, pid: 1, name: "Chess")
        XCTAssertFalse(ClosedAppWindow.isOver(open, after: 9, isRunning: false))
        XCTAssertFalse(ClosedAppWindow.isOver(open, after: 25, isRunning: true))
        XCTAssertTrue(ClosedAppWindow.isOver(open, after: 25, isRunning: false))
        XCTAssertTrue(ClosedAppWindow.isOver(open, after: 40, isRunning: true))
        XCTAssertTrue(ClosedAppWindow.isOver(again, after: 10, isRunning: true))
        XCTAssertNotNil(MenuText(language: "en").saveNow(open))
        XCTAssertNil(MenuText(language: "en").saveNow(again))
    }

    // Mutant: the window over the app's own question in the middle, or under the menu bar.
    func testTheWindowIsAtTheTopOfTheScreen() {
        let origin = ClosedAppWindow.origin(of: NSSize(width: 320, height: 200), in: NSRect(x: 1280, y: 70, width: 1280, height: 700))
        XCTAssertEqual(origin, NSPoint(x: 1760, y: 558))
    }

    // Mutant: a language without the words, or a routine without its name and end.
    func testEveryLanguageSaysWhyAndCanBeDrawn() throws {
        let folder = ProcessInfo.processInfo.environment["OSRA_MENU_PICTURES"].map { URL(fileURLWithPath: $0) }
        if let folder { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        for language in MenuText.languages {
            let text = MenuText(language: language, hours: .zeroToTwentyThree)
            let parent = ClosedApp(number: 1, pid: 1, name: "Chess")
            let open = ClosedApp(number: 1, pid: 1, name: "Chess", wasOpen: true)
            let routine = ClosedApp(number: 2, pid: 2, name: "Chess", routine: "Homework", until: "18:00")
            let limit = ClosedApp(number: 3, pid: 3, name: "Chess", wasOpen: true, isLimit: true)
            XCTAssertFalse(text.reason(parent).isEmpty, language)
            XCTAssertTrue(text.reason(limit).contains("Chess"), "\(language): one app's limit, not the whole day's")
            XCTAssertNotNil(text.saveNow(open), language)
            XCTAssertNotNil(text.line("ring_alert_ok"), language)
            XCTAssertTrue(text.reason(routine).contains("Homework") && text.reason(routine).contains("18:00"), language)
            for (name, app) in [("parent", parent), ("parent-was-open", open), ("routine", routine), ("limit", limit)] {
                let renderer = ImageRenderer(content: ClosedAppPanel(app: app, text: text) {})
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.cgImage, language)
                guard let folder else { continue }
                let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                try png.write(to: folder.appendingPathComponent("closed-app-\(name)-\(language).png"))
            }
        }
    }
}
