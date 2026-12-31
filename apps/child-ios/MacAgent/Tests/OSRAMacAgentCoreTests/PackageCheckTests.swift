import XCTest
@testable import OSRAMacAgentCore

/// What a downloaded package must be before it is installed. Each names its mutant. The answers of macOS's tools are
/// written here; the rows on the test Mac get them from a real package.
final class PackageCheckTests: XCTestCase {
    private static let team = "ABCDE12345"
    private var scratch: URL!
    private var manifest: UpdateManifest!

    private var signature = """
        Package "OSRA.pkg":
           Status: signed by a developer certificate issued by Apple for distribution
           Certificate Chain:
            1. Developer ID Installer: Some (Made Up) Name (ABCDE12345)
            2. Developer ID Certification Authority
            3. Apple Root CA
        """
    private var gate = "OSRA.pkg: accepted\nsource=Notarized Developer ID"
    private var identifier = "com.osratech.agent.pkg"
    private var packageVersion = "0.2.0.2"
    private var appBuild = "2"
    private var filterBuild = "2"
    private var daemon = "agent-macos/0.2.0+2 (dev)\nserver: \(MacAgentServer.host)"
    private var hasTicket = true
    private var foreign: String?

    override func setUp() {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        manifest = UpdateManifest(schema: 1, platform: "macos", keyId: "t1", version: "0.2.0", build: 2, url: "", size: 1,
                                  sha256: "", urgent: false, releasedAt: Date(), expiresAt: Date())
    }

    private func problem(team: String? = PackageCheckTests.team) -> UpdateProblem? {
        let check = PackageCheck(team: team, run: { [unowned self] program, arguments in
            switch (program as NSString).lastPathComponent {
            case "pkgutil" where arguments[0] == "--check-signature": return Command.Result(status: 0, output: self.signature)
            case "spctl": return Command.Result(status: 0, output: self.gate)
            case "pkgutil":
                self.unpack(to: URL(fileURLWithPath: arguments[2]))
                return Command.Result(status: 0, output: "")
            default: return Command.Result(status: 0, output: self.daemon)
            }
        }, hasTicket: { [unowned self] _ in self.hasTicket },
           isOurs: { [unowned self] _, identifier, team in identifier != self.foreign && team == Self.team })
        return check.problem(of: URL(fileURLWithPath: "/OSRA.pkg"), manifest: manifest, scratch: scratch)
    }

    private func unpack(to folder: URL) {
        let part = folder.appendingPathComponent("OSRA-component.pkg")
        let app = part.appendingPathComponent("Payload/Applications/OSRAMacHost.app/Contents")
        let filter = app.appendingPathComponent("Library/SystemExtensions/com.osratech.agent.filter.systemextension/Contents")
        try! FileManager.default.createDirectory(at: filter, withIntermediateDirectories: true)
        try! Data().write(to: folder.appendingPathComponent("Distribution"))
        try! Data("<pkg-info identifier=\"\(identifier)\" version=\"\(packageVersion)\"/>".utf8)
            .write(to: part.appendingPathComponent("PackageInfo"))
        for (place, build) in [(app, appBuild), (filter, filterBuild)] {
            let info: NSDictionary = ["CFBundleShortVersionString": "0.2.0", "CFBundleVersion": build]
            try! info.write(to: place.appendingPathComponent("Info.plist"))
        }
    }

    // Mutant: a check that refuses everything would pass all rows below.
    func testOurOwnPackageIsTaken() {
        XCTAssertNil(problem())
        XCTAssertFalse(FileManager.default.fileExists(atPath: scratch.path))
    }

    // Mutant: comparing two missing teams with each other.
    func testABuildWithoutATeamTakesNothing() {
        signature = "Status: no signature"
        XCTAssertEqual(problem(team: nil), .noTeam)
        XCTAssertEqual(problem(team: ""), .noTeam)
        XCTAssertEqual(problem(), .wrongSigner)
    }

    // Mutant: looking for the team anywhere in the text: a company can carry our team id in its name.
    func testAnotherTeamIsRefused() {
        signature = signature.replacingOccurrences(of: "Some (Made Up) Name (ABCDE12345)", with: "Trick (ABCDE12345) (ZZZZZ99999)")
        XCTAssertEqual(problem(), .wrongSigner)
    }

    // Mutant: "accepted" is enough, or the ticket is not asked for.
    func testAPackageWithoutNotarisationIsRefused() {
        gate = "OSRA.pkg: accepted\nsource=Developer ID"
        XCTAssertEqual(problem(), .notNotarised)
        gate = "OSRA.pkg: accepted\nsource=Notarized Developer ID"
        hasTicket = false
        XCTAssertEqual(problem(), .notNotarised)
    }

    // Mutant: a Mac that judges nothing taken for one that accepts us, or for a package that isn't notarised.
    func testAMacWithoutGatekeeperTakesNoUpdate() {
        gate = "OSRA.pkg: accepted\nsource=Notarized Developer ID\noverride=security disabled"
        XCTAssertEqual(problem(), .gatekeeperOff)
    }

    // Mutant: reading the trailer of a file that was never stapled.
    func testTheTicketIsReadFromTheEndOfTheFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        func trailer(_ kind: UInt8) -> Data { Data("t8lr".utf8) + Data([1, 0, kind, 0, 9, 0, 0, 0, 0, 0, 0, 0]) }
        let archive = Data("xar!".utf8)
        let stapled: Data = archive + trailer(1) + Data(count: 9) + trailer(2)
        let cases: [(Data, Bool)] = [(stapled, true), (archive + trailer(1), false), (Data(count: 100), false), (Data(), false)]
        for (data, expected) in cases {
            try data.write(to: file)
            XCTAssertEqual(PackageCheck.isStapled(file), expected)
        }
    }

    // Mutant: the identifier or the package's version not compared.
    func testAnotherPackageOfOursIsRefused() {
        identifier = "com.osratech.other.pkg"
        XCTAssertEqual(problem(), .wrongPackage)
        identifier = "com.osratech.agent.pkg"
        packageVersion = "0.1.0.1"
        XCTAssertEqual(problem(), .wrongPackage)
    }

    // Mutant: believing the package's own version, so an old program comes back in a new package.
    func testOldOrForeignProgramsInsideAreRefused() {
        appBuild = "1"
        XCTAssertEqual(problem(), .wrongContents)
        appBuild = "2"
        filterBuild = "1"
        XCTAssertEqual(problem(), .wrongContents)
        filterBuild = "2"
        daemon = "agent-macos/0.2.0+1 (dev)\nserver: \(MacAgentServer.host)"
        XCTAssertEqual(problem(), .wrongContents)
        daemon = "agent-macos/0.2.0+2 (dev)\nserver: \(MacAgentServer.host)"
        for part in ["com.osratech.agent", "com.osratech.agent.host", "com.osratech.agent.filter"] {
            foreign = part
            XCTAssertEqual(problem(), .wrongContents, part)
        }
    }

    // Mutant: our signature and the version are enough, so a test build reaches a family.
    func testABuildForAnotherServerIsRefused() {
        let good = daemon
        let other = MacAgentServer.host == MacAgentServer.productionHost ? MacAgentServer.stagingHost : MacAgentServer.productionHost
        for server in ["server: \(other)", "server: \(MacAgentServer.host).example.org", ""] {
            daemon = "agent-macos/0.2.0+2 (dev)\n\(server)\n"
            XCTAssertEqual(problem(), .wrongContents, server)
        }
        daemon = good + "\nPLANTED FAULT: wrong_hmac_key (test build, never pairs)"
        XCTAssertEqual(problem(), .wrongContents)
    }
}
