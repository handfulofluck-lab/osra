import AppKit
import OSRAMacMenuLink
import SwiftUI
import XCTest
@testable import OSRAMacMenu

/// The pairing window. Each names its mutant.
@MainActor
final class PairingTests: XCTestCase {
    private static let sara = PairingState.Account(name: "sara", fullName: "Sara", isAdministrator: false)
    private static let mona = PairingState.Account(name: "mona", fullName: "Mona", isAdministrator: true)
    private static let open = PairingState(.notPaired, accounts: [mona, sara], likelyChild: "sara")

    // Mutant: digits of an Arabic or Urdu keyboard refused, or a letter, a keycap or a seventh digit let through.
    func testACodeIsSixDigitsFromAnyKeyboard() {
        XCTAssertEqual(PairingCode.digits("012345"), "012345")
        XCTAssertEqual(PairingCode.digits("٠١٢٣٤٥"), "012345")
        XCTAssertEqual(PairingCode.digits("۰۱۲۳۴۵"), "012345")
        XCTAssertEqual(PairingCode.digits("12"), "12")
        for typed in ["1234567", "12a", "12 34", "1️⃣", "①"] { XCTAssertNil(PairingCode.digits(typed), typed) }
    }

    // Mutant: a wrong key clearing the code, or a long paste cut to a code nobody was given.
    func testAWrongCharacterChangesNothing() {
        let model = PairingModel(ask: { nil }, pair: { _, _ in nil })
        model.code = "12"
        model.code = "12x"
        XCTAssertEqual(model.code, "12")
        model.code = "1234567"
        XCTAssertEqual(model.code, "12")
    }

    // Mutant: pairing without a full code or without the child's account, or with another one than the parent chose.
    func testItPairsWithTheCodeAndTheChosenAccount() async {
        var sent: [String] = []
        let model = PairingModel(ask: { Self.open }, pair: { sent.append("\($0) \($1)"); return PairingState(.waiting) })
        await model.refresh()
        XCTAssertEqual(model.childUser, "sara")
        await model.start()
        model.code = "123456"
        model.childUser = nil
        await model.start()
        XCTAssertEqual(sent, [])
        model.childUser = "mona"
        await model.refresh()
        await model.start()
        XCTAssertEqual(sent, ["123456 mona"])
        XCTAssertEqual(model.state?.phase, .waiting)
        await model.start()
        XCTAssertEqual(sent.count, 1, "one try at a time")
    }

    // Mutant: Return reaches the field and the button, and the one-time code goes out twice.
    func testASecondPressBeforeTheAnswerSendsNothing() async {
        var sent = 0
        var again: () async -> Void = {}
        let model = PairingModel(ask: { Self.open }, pair: { _, _ in
            sent += 1
            await again()
            return PairingState(.waiting)
        })
        await model.refresh()
        model.code = "123456"
        again = { if sent < 5 { await model.start() } }
        await model.start()
        XCTAssertEqual(sent, 1)
    }

    // Mutant: the used code kept, the reason lost, or the window emptied because the daemon was silent once.
    func testARefusalAsksForANewCode() async {
        var answer: PairingState? = Self.open
        let model = PairingModel(ask: { answer }, pair: { _, _ in PairingState(.waiting) })
        await model.refresh()
        model.code = "123456"
        await model.start()
        answer = nil
        await model.refresh()
        XCTAssertEqual(model.state?.phase, .waiting)
        answer = PairingState(.notPaired, problem: .declined, accounts: [Self.sara], likelyChild: "sara")
        await model.refresh()
        XCTAssertEqual(model.code, "")
        XCTAssertEqual(model.state?.problem, .declined)
        XCTAssertEqual(model.childUser, "sara")
    }

    // Mutant: the parent's own choice replaced by the likely one after a refusal.
    func testTheChosenAccountSurvivesARefusal() async {
        var answer = Self.open
        let model = PairingModel(ask: { answer }, pair: { _, _ in PairingState(.waiting) })
        await model.refresh()
        model.code = "123456"
        model.childUser = "mona"
        await model.start()
        answer.problem = .expired
        await model.refresh()
        XCTAssertEqual(model.childUser, "mona")
    }

    // Mutant: a reason without words, the administrator's name missing, or a waiting line drawn as its key.
    func testEveryLanguageHasTheWords() {
        for language in MenuText.languages {
            let text = MenuText(language: language)
            for key in ["pair_title", "pair_code_field", "pair_button", "pair_button_busy", "pair_parent_hint", "pair_parent_waiting", "pair_account_question", "status_paired",
                        "setup_finish", "pair_paired_next", "pair_first_advice"] {
                XCTAssertNotNil(text.line(key), "\(language) \(key)")
            }
            XCTAssertTrue(text.line("pair_account_admin")?.contains("%@") ?? false, language)
            for problem in PairingState.Problem.allCases {
                XCTAssertNotNil(text.problem(problem), "\(language) \(problem)")
            }
        }
    }

    private func panel(_ model: PairingModel, _ phase: SosStatus.Phase = .idle, _ language: String = "en") -> MenuPanel {
        MenuPanel(status: SosStatus(phase), wasCancelled: false, isNeeded: model.isNeeded, isNobodys: model.isNobodys,
                  text: MenuText(language: language), pair: {}, act: { _ in })
    }

    // Mutant: no SOS on a Mac that is paired, being paired or can't be read, or while an SOS is on its way; or the SOS
    // that nobody would get still offered on a Mac that surely belongs to no family.
    func testTheSosIsLeftOutOnlyOnAMacThatSurelyHasNoFamily() async {
        var answer: PairingState? = PairingState(.notPaired, isCertain: true)
        let model = PairingModel(ask: { answer }, pair: { _, _ in nil })
        XCTAssertNil(panel(model).advice, "before the first answer")
        await model.refresh()
        XCTAssertNotNil(panel(model).advice)
        for phase in SosStatus.Phase.allCases where phase != .idle {
            XCTAssertNil(panel(model, phase).advice, "\(phase)")
        }
        for other in [nil, PairingState(.notPaired, isCertain: false), PairingState(.notPaired), PairingState(.waiting),
                      PairingState(.paired)] {
            answer = PairingState(.notPaired, isCertain: true)
            await model.refresh()
            answer = other
            await model.refresh()
            XCTAssertNil(panel(model).advice, "\(String(describing: other))")
        }
    }

    // Mutant: a language that has lost the advice and the SOS with it.
    func testWithoutTheAdviceTheSosStays() async {
        let model = PairingModel(ask: { PairingState(.notPaired, isCertain: true) }, pair: { _, _ in nil })
        await model.refresh()
        for language in MenuText.languages {
            let hasLine = MenuText(language: language).line("pair_first_advice") != nil
            XCTAssertEqual(panel(model, .idle, language).advice != nil, hasLine, language)
        }
    }

    // Mutant: asking once at login, so the window stays away when the daemon starts a little later.
    func testTheFirstAnswerIsWaitedFor() async {
        var answers: [PairingState?] = [nil, nil, Self.open]
        let model = PairingModel(ask: { answers.isEmpty ? nil : answers.removeFirst() }, pair: { _, _ in nil })
        var naps = 0
        await model.firstAnswer { naps += 1 }
        XCTAssertTrue(model.isNeeded)
        XCTAssertEqual(naps, 2)
    }

    // Mutant: the window on a Mac that belongs to a family, where a Lock or a bedtime may be on.
    func testAPairedMacNeverOpensTheWindow() async {
        for answer in [PairingState(.paired), PairingState(.waiting), nil] {
            let model = PairingModel(ask: { answer }, pair: { _, _ in nil })
            await model.refresh()
            PairingWindow.shared.open(model, text: MenuText(language: "en"))
            XCTAssertFalse(PairingWindow.shared.isOpen)
        }
    }

    /// Every state in every language is laid out, and saved for the Bureaus when CI names a folder. The text field and
    /// the choice are the system's own, which only a real window draws.
    func testTheWindowCanBeDrawn() async throws {
        let folder = ProcessInfo.processInfo.environment["OSRA_MENU_PICTURES"].map { URL(fileURLWithPath: $0) }
        if let folder { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        var states = [("open", Self.open), ("waiting", PairingState(.waiting)), ("paired", PairingState(.paired)),
                      ("admin", PairingState(.notPaired, accounts: [Self.mona], likelyChild: "mona"))]
        for problem in PairingState.Problem.allCases {
            states.append(("problem-\(problem.rawValue)", PairingState(.notPaired, problem: problem, accounts: [Self.mona, Self.sara], likelyChild: "sara")))
        }
        for language in MenuText.languages {
            let sizes: [CGFloat] = ["en", "fr", "ar"].contains(language) ? [1, 2] : [1]
            for size in sizes {
                for (name, state) in states {
                    let picture = try await drawn(state, language: language, textScale: size)
                    guard let folder else { continue }
                    let png = try XCTUnwrap(picture.representation(using: .png, properties: [:]))
                    let file = "pairing-\(name)-\(language)\(size == 1 ? "" : "-large-text").png"
                    try png.write(to: folder.appendingPathComponent(file))
                }
            }
        }
    }

    private func drawn(_ state: PairingState, language: String, textScale: CGFloat) async throws -> NSBitmapImageRep {
        let model = PairingModel(ask: { state }, pair: { _, _ in nil })
        await model.refresh()
        let panel = PairingPanel(model: model, text: MenuText(language: language), textScale: textScale) {}
        let view = NSHostingView(rootView: panel.background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.fittingSize.width, PairingPanel.width(textScale), language)
        let picture = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds), language)
        view.cacheDisplay(in: view.bounds, to: picture)
        return picture
    }

    // Mutant: a hint that is cut, with normal or with large text.
    func testTheHintFitsIntoTheCodeField() throws {
        for language in MenuText.languages {
            let hint = try XCTUnwrap(MenuText(language: language).line("pair_code_field"), language)
            for size: CGFloat in [1, 2] {
                let font = NSFont.monospacedDigitSystemFont(ofSize: PairingPanel.codeSize * size, weight: .regular)
                let needed = (hint as NSString).size(withAttributes: [.font: font]).width
                // The field's own margins are a few points on each side.
                XCTAssertLessThan(needed, PairingPanel.width(size) - 2 * PairingPanel.margin - 20, "\(language) \(size)")
            }
        }
    }

    // Mutant: a button that keeps its size while the text around it grows.
    func testTheButtonGrowsWithTheText() {
        func height(_ size: CGFloat) -> CGFloat {
            let button = Button("OSRA") {}.buttonStyle(PairingButton(isMain: true, textScale: size))
            return NSHostingView(rootView: button).fittingSize.height
        }
        XCTAssertGreaterThan(height(2), 1.8 * height(1))
    }
}
