import XCTest
@testable import OSRAMacAgentCore

/// The daemon's own steps against the real `launchctl`, in the session of the build machine. `ios-ci.yml` puts the start
/// file and a stand-in for OSRA's app in place first; no other Mac is touched.
final class MenuStartTests: XCTestCase {
    private static let app = "/Applications/OSRAMacHost.app/Contents/MacOS/OSRAMacHost"
    private static let other = "/bin/sleep"
    private let domain = "gui/\(getuid())"
    private var service: String { "\(domain)/\(MenuWatch.label)" }
    private let file = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/LaunchAgents/\(MenuWatch.label).plist")

    override func setUpWithError() throws {
        guard ProcessInfo.processInfo.environment["OSRA_MENU_START_ROW"] == "1" else {
            throw XCTSkip("Only on the build machine, in its own step of ios-ci.yml")
        }
    }

    override func tearDown() {
        guard ProcessInfo.processInfo.environment["OSRA_MENU_START_ROW"] == "1" else { return }
        launchctl("enable", service)
        launchctl("bootout", service)
        try? FileManager.default.removeItem(at: file)
    }

    @discardableResult
    private func launchctl(_ arguments: String...) -> (status: Int32, output: String) {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        guard (try? process.run()) != nil else { return (-1, "") }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        if arguments[0] != "print" { print("launchctl \(arguments.joined(separator: " ")): \(process.terminationStatus) \(output)") }
        return (process.terminationStatus, output)
    }

    /// The program that runs under the menu's name, or nil after ten seconds without one.
    private func runningProgram() -> String? {
        for _ in 0..<20 {
            let lines = launchctl("print", service).output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            if lines.contains("state = running"), let line = lines.first(where: { $0.hasPrefix("program = ") }) {
                return String(line.dropFirst("program = ".count))
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return nil
    }

    private func loadTheOtherFile() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let job: [String: Any] = ["Label": MenuWatch.label, "ProgramArguments": [Self.other, "600"], "RunAtLoad": true]
        try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0).write(to: file)
        launchctl("bootout", service)
        XCTAssertEqual(launchctl("bootstrap", domain, file.path).status, 0, "this session can't show the case")
        XCTAssertEqual(runningProgram(), Self.other)
    }

    // Mutant: `kickstart`, which starts whatever is loaded. It is run here first, and must leave the other program.
    func testTheInstalledFileIsTheOneThatRuns() async throws {
        try loadTheOtherFile()
        XCTAssertEqual(launchctl("kickstart", "-k", service).status, 0)
        XCTAssertEqual(runningProgram(), Self.other, "the control: the old step doesn't bring the menu back")

        let isStarted = await MenuWatch.Environment.live().start(getuid())
        XCTAssertTrue(isStarted)
        XCTAssertEqual(runningProgram(), Self.app)
    }

    // Mutant: no `enable`, so a menu that was switched off can't be loaded.
    func testAMenuThatWasSwitchedOffRunsAgain() async {
        launchctl("bootout", service)
        XCTAssertEqual(launchctl("disable", service).status, 0)
        XCTAssertNotEqual(launchctl("bootstrap", domain, MenuWatch.plist).status, 0, "the control: loading alone is refused")

        let isStarted = await MenuWatch.Environment.live().start(getuid())
        XCTAssertTrue(isStarted)
        XCTAssertEqual(runningProgram(), Self.app)
    }
}
