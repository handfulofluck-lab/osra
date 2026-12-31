import XCTest
@testable import OSRAMacAgentCore

/// The menu that must keep running. Each names its mutant.
final class MenuWatchTests: XCTestCase {
    private var clock = Date(timeIntervalSince1970: 1_798_804_800)
    private var child: UInt32? = 501
    private var starts: [UInt32] = []
    private var startTakes: UInt64 = 0

    private func makeWatch() -> MenuWatch {
        MenuWatch(MenuWatch.Environment(childOnScreen: { [unowned self] in self.child },
                                        start: { [unowned self] user in
                                            try? await Task.sleep(nanoseconds: self.startTakes)
                                            self.starts.append(user)
                                            return true
                                        },
                                        now: { [unowned self] in self.clock }, log: { _ in }))
    }

    /// Looks every five seconds; the menu speaks each time when `answers`.
    private func pass(_ seconds: Int, _ watch: MenuWatch, answers: Bool = false) async {
        for _ in 0..<(seconds / 5) {
            clock += 5
            if answers { await watch.heard(from: 501) }
            await watch.look()
            if startTakes == 0 { await watch.starting?.value }
        }
    }

    // Mutant: a menu that works started anew, or one that is silent left alone.
    func testASilentMenuIsStartedAfterThirtySeconds() async {
        let watch = makeWatch()
        await watch.look()
        await pass(300, watch, answers: true)
        XCTAssertEqual(starts, [])
        await pass(25, watch)
        XCTAssertEqual(starts, [])
        await pass(5, watch)
        XCTAssertEqual(starts, [501])
        await pass(25, watch)
        XCTAssertEqual(starts, [501], "it gets time to start")
        await pass(5, watch)
        XCTAssertEqual(starts, [501, 501])
    }

    // Mutant: the report saying that all is well while the menu is gone, or staying bad after it came back.
    func testTheReportSaysSoAfterTwoMinutes() async {
        let watch = makeWatch()
        await watch.look()
        await pass(115, watch)
        var silent = await watch.isSilent
        XCTAssertFalse(silent)
        await pass(5, watch)
        silent = await watch.isSilent
        XCTAssertTrue(silent)
        await watch.heard(from: 502)
        silent = await watch.isSilent
        XCTAssertTrue(silent, "another account's menu says nothing about the child's")
        await watch.heard(from: 501)
        silent = await watch.isSilent
        XCTAssertFalse(silent)
    }

    // Mutant: the watch waiting for a start that hangs, or asking for a second one meanwhile.
    func testAStartThatHangsStopsNothing() async {
        let watch = makeWatch()
        startTakes = 1_000_000_000
        await watch.look()
        await pass(120, watch)
        let silent = await watch.isSilent
        XCTAssertTrue(silent)
        XCTAssertEqual(starts, [], "the start still hangs")
        await watch.starting?.value
        XCTAssertEqual(starts, [501])
    }

    // Mutant: no limit, or a program that was ended taken for one that worked.
    func testLaunchctlIsNotWaitedForWithoutEnd() async {
        typealias Live = MenuWatch.Environment
        let begin = Date()
        let hung = await Live.launchctl(["30"], program: "/bin/sleep", limit: 0.5)
        XCTAssertFalse(hung)
        XCTAssertLessThan(Date().timeIntervalSince(begin), 10)
        let worked = await Live.launchctl([], program: "/usr/bin/true")
        XCTAssertTrue(worked)
        let failed = await Live.launchctl([], program: "/usr/bin/false")
        XCTAssertFalse(failed)
        let missing = await Live.launchctl([], program: "/nowhere")
        XCTAssertFalse(missing)
    }

    // Mutant: a good menu ended after every sleep of the Mac; or one looked for with nobody or a parent at the screen.
    func testASleepOrAnotherAccountIsNotSilence() async {
        let watch = makeWatch()
        await watch.look()
        clock += 3600
        await watch.look()
        await pass(25, watch)
        child = nil
        await pass(300, watch)
        child = 501
        await pass(30, watch)
        XCTAssertEqual(starts, [])
        let silent = await watch.isSilent
        XCTAssertFalse(silent)
    }

    // Mutant: only starting what is loaded already, which need not be the file that OSRA installed.
    func testItIsAlwaysLoadedFromTheInstalledFile() {
        let steps = MenuWatch.startSteps(for: 501)
        XCTAssertEqual(steps.map(\.first), ["enable", "bootout", "bootstrap"])
        XCTAssertEqual(steps.last, ["bootstrap", "gui/501", "/Library/LaunchAgents/com.osratech.agent.menu.plist"])
    }

    // Mutant: the file macOS reads and the name the daemon asks for growing apart, or a menu that is not started again.
    func testTheFileForMacOSFitsTheDaemon() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("launchd/\(MenuWatch.label).plist")
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any])
        XCTAssertEqual(plist["Label"] as? String, MenuWatch.label)
        XCTAssertEqual(URL(fileURLWithPath: MenuWatch.plist).lastPathComponent, file.lastPathComponent)
        XCTAssertEqual(plist["KeepAlive"] as? Bool, true)
        XCTAssertEqual(plist["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(plist["LimitLoadToSessionType"] as? String, "Aqua")
        XCTAssertEqual((plist["ProgramArguments"] as? [String])?.count, 1, "with a command it would not be the menu")
    }
}
