import Foundation
import Security

/// Everything that must hold for a downloaded package before macOS's installer gets it (U2). It runs on the file that is
/// then installed, in a folder only root can open.
struct PackageCheck {
    /// The team that signed the running daemon. Nil refuses every package: two missing teams are not the same team.
    var team: String?
    var run: (_ program: String, _ arguments: [String]) -> Command.Result = { Command.run($0, $1) }
    var hasTicket: (URL) -> Bool = { PackageCheck.isStapled($0) }
    var isOurs: (_ code: URL, _ identifier: String, _ team: String) -> Bool = {
        PackageCheck.isSigned($0, identifier: $1, team: $2)
    }

    static let packageIdentifier = "com.osratech.agent.pkg"
    static let component = "OSRA-component.pkg"

    func problem(of package: URL, manifest: UpdateManifest, scratch: URL) -> UpdateProblem? {
        guard let team, team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil else { return .noTeam }

        let signature = run("/usr/sbin/pkgutil", ["--check-signature", package.path])
        guard signature.status == 0, Self.installerTeam(signature.output) == team else { return .wrongSigner }

        // Gatekeeper's own answer, and the ticket in the file: then the answer doesn't depend on Apple being reachable.
        let gate = run("/usr/sbin/spctl", ["--assess", "--type", "install", "--verbose=2", package.path])
        // With Gatekeeper switched off macOS accepts everything and judges nothing. That is not the package's fault.
        guard !gate.output.contains("security disabled") else { return .gatekeeperOff }
        guard gate.status == 0, gate.output.contains("source=Notarized Developer ID"), hasTicket(package)
        else { return .notNotarised }

        try? FileManager.default.removeItem(at: scratch)
        defer { try? FileManager.default.removeItem(at: scratch) }
        guard run("/usr/sbin/pkgutil", ["--expand-full", package.path, scratch.path]).status == 0 else { return .wrongPackage }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: scratch.path)) ?? []
        let part = scratch.appendingPathComponent(Self.component)
        guard Set(names).subtracting(["Resources"]) == ["Distribution", Self.component],
              let info = try? Data(contentsOf: part.appendingPathComponent("PackageInfo")),
              Self.package(info) == Package(identifier: Self.packageIdentifier, version: "\(manifest.version).\(manifest.build)")
        else { return .wrongPackage }
        return problem(inside: part.appendingPathComponent("Payload"), manifest: manifest, team: team)
    }

    /// The version a package gives itself is only its own word, so the programs in it are asked too.
    private func problem(inside files: URL, manifest: UpdateManifest, team: String) -> UpdateProblem? {
        let app = files.appendingPathComponent("Applications/OSRAMacHost.app")
        let filter = app.appendingPathComponent("Contents/Library/SystemExtensions/com.osratech.agent.filter.systemextension")
        let daemon = files.appendingPathComponent("Library/PrivilegedHelperTools/com.osratech.agent")
        for (code, identifier) in [(app, "com.osratech.agent.host"), (filter, "com.osratech.agent.filter"),
                                   (daemon, "com.osratech.agent")] {
            guard isOurs(code, identifier, team) else { return .wrongContents }
        }
        for bundle in [app, filter] {
            let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Contents/Info.plist"))
            guard info?["CFBundleShortVersionString"] as? String == manifest.version,
                  info?["CFBundleVersion"] as? String == String(manifest.build) else { return .wrongContents }
        }
        // Its signature holds, so it is our own program that is asked here.
        let words = run(daemon.path, ["version"])
        // Test builds carry our signature too. A family's Mac stays with its own server and never takes a planted fault.
        guard words.status == 0, words.output.hasPrefix("agent-macos/\(manifest.version)+\(manifest.build) "),
              words.output.split(separator: "\n").contains("server: \(MacAgentServer.host)"),
              !words.output.contains("PLANTED")
        else { return .wrongContents }
        return nil
    }

    /// The team in `pkgutil --check-signature`: the first certificate of a chain that ends at Apple.
    static func installerTeam(_ output: String) -> String? {
        guard output.contains("Status: signed by a developer certificate issued by Apple for distribution") else { return nil }
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        // The end of the line counts: a company's name may have brackets of its own.
        guard let first = lines.first(where: { $0.hasPrefix("1. ") }), first.hasPrefix("1. Developer ID Installer: "),
              let end = first.range(of: #" \([A-Z0-9]{10}\)$"#, options: .regularExpression) else { return nil }
        return String(first[end].dropFirst(2).dropLast())
    }

    /// A stapled package ends with a trailer: "t8lr", the version, the kind and the length. Kind 2 is Apple's ticket, and
    /// kind 1 stands at the start of the trailers, right behind the package.
    static func isStapled(_ package: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: package), let end = try? file.seekToEnd(), end >= 16 else { return false }
        defer { try? file.close() }
        guard (try? file.seek(toOffset: end - 16)) != nil, let trailer = try? file.read(upToCount: 16), trailer.count == 16
        else { return false }
        let bytes = [UInt8](trailer)
        let kind = UInt16(bytes[6]) | UInt16(bytes[7]) << 8
        return bytes.prefix(4).elementsEqual("t8lr".utf8) && kind == 2
    }

    /// The team in the signature of the running program: it is part of the build, and a build that is not signed with a
    /// Developer ID has none. It is read here so that no team id stands in the public repository.
    static func ownTeam() -> String? {
        var running: SecCode?
        var program: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
              SecCodeCopyStaticCode(running, [], &program) == errSecSuccess, let program,
              SecCodeCopySigningInformation(program, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let team = (information as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
        else { return nil }
        // The signature only claims a team until it is checked.
        var requirement: SecRequirement?
        let rule = developerID(identifier: "com.osratech.agent", team: team)
        guard SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              SecCodeCheckValidity(running, [], requirement) == errSecSuccess else { return nil }
        return team
    }

    private static func developerID(identifier: String, team: String) -> String {
        "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
            + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
    }

    struct Package: Equatable {
        var identifier: String
        var version: String
    }

    static func package(_ info: Data) -> Package? {
        guard let root = try? XMLDocument(data: info).rootElement(), root.name == "pkg-info",
              let identifier = root.attribute(forName: "identifier")?.stringValue,
              let version = root.attribute(forName: "version")?.stringValue else { return nil }
        return Package(identifier: identifier, version: version)
    }

    /// Signed with our Developer ID, whole, and with every program inside it whole as well.
    static func isSigned(_ code: URL, identifier: String, team: String) -> Bool {
        let rule = developerID(identifier: identifier, team: team)
        var requirement: SecRequirement?
        var program: SecStaticCode?
        guard SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              SecStaticCodeCreateWithPath(code as CFURL, [], &program) == errSecSuccess, let program else { return false }
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidity(program, flags, requirement) == errSecSuccess
    }
}

/// Runs one of macOS's own tools and reads what it says, in English whatever the Mac's language.
enum Command {
    struct Result: Equatable {
        var status: Int32
        var output: String
    }

    static func run(_ program: String, _ arguments: [String]) -> Result {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C", "LC_ALL": "C"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return Result(status: -1, output: "") }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Result(status: process.terminationStatus, output: String(decoding: output, as: UTF8.self))
    }
}
