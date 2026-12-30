import Foundation

/// Writes a file only root can read, whole or not at all: beside the real one, then renamed over it.
enum PrivateFile {
    static func write(_ data: Data, to url: URL) throws {
        let files = FileManager.default
        let directory = url.deletingLastPathComponent()
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        let temporary = directory.appendingPathComponent(url.lastPathComponent + ".tmp")
        try? files.removeItem(at: temporary)
        guard files.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]),
              rename(temporary.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    static func remove(_ url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }
}
