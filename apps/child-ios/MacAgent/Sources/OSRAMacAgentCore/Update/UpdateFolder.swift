import Foundation

/// The updater's own folder. Only root can open it, so the file that was checked is the file that is installed (U2).
struct UpdateFolder {
    var url = URL(fileURLWithPath: "/Library/Application Support/OSRA/updates")

    var package: URL { url.appendingPathComponent("OSRA.pkg") }
    var scratch: URL { url.appendingPathComponent("expanded") }
    var job: URL { url.appendingPathComponent("job.plist") }
    private var memory: URL { url.appendingPathComponent("memory.json") }
    private var result: URL { url.appendingPathComponent("result.json") }

    /// How a try ended when the new version did not start. The job writes it, the daemon reads it: each of the two
    /// files has one writer.
    struct Result: Codable, Equatable {
        var build: Int
        var problem: UpdateProblem
    }

    /// Made, or made private again. A link or somebody else's folder is refused.
    func prepare() throws {
        let files = FileManager.default
        try files.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Asks about the link itself and not about what it leads to.
        let found = try files.attributesOfItem(atPath: url.path)
        guard found[.type] as? FileAttributeType == .typeDirectory,
              (found[.ownerAccountID] as? NSNumber)?.uint32Value == geteuid() else { throw CocoaError(.fileWriteNoPermission) }
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    /// The package is a file of our own, and no link to one that somebody else could change.
    func holdsOwnPackage() -> Bool {
        let found = try? FileManager.default.attributesOfItem(atPath: package.path)
        return found?[.type] as? FileAttributeType == .typeRegular
            && (found?[.ownerAccountID] as? NSNumber)?.uint32Value == geteuid()
    }

    /// A broken file counts as none: the build that runs is still the lowest one that is refused.
    func loadMemory() -> UpdateMemory { read(memory) ?? UpdateMemory() }
    func save(_ value: UpdateMemory) throws { try PrivateFile.write(JSONEncoder().encode(value), to: memory) }

    func loadResult() -> Result? { read(result) }
    func save(_ value: Result) throws { try PrivateFile.write(JSONEncoder().encode(value), to: result) }
    func removeResult() { try? PrivateFile.remove(result) }

    func removePackage() { try? FileManager.default.removeItem(at: package) }

    private func read<Value: Decodable>(_ file: URL) -> Value? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }
}
