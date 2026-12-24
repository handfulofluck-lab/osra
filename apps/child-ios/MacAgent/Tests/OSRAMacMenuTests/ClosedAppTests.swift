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
        let model = ClosedAppModel(show: { shown.append($0.number) }, quit: { quit.append($0) }, ask: { answer })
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
