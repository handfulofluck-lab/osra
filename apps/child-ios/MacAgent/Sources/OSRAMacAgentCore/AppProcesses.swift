import Darwin
import Foundation
import Security

/// One running program: enough to recognise it and to end exactly this one.
struct AppProcess: Equatable {
    var pid: pid_t
    var user: uid_t
    var startedAt: Date
    /// The app's bundle identifier and the identifier it was signed with. A renamed or moved app keeps both.
    var identifiers: Set<String>
    /// The name on the app in the Finder.
    var name: String
    /// The one identifier the parent knows the app by: the bundle's, as in the list of apps.
    var bundleIdentifier: String?
    /// The file it runs from. It is read at every look: when it changes, the rest is read again.
    var path = ""

    /// What usage is reported under; nil when the server would not take it.
    var reportedIdentifier: String? {
        (bundleIdentifier ?? identifiers.min()).flatMap { $0.isEmpty || $0.count > 200 ? nil : $0 }
    }
}

/// The programs running on this Mac, from the kernel's own list, so nothing in the child's session is needed.
final class AppProcesses {
    private struct Key: Hashable {
        var pid: pid_t
        var startedAt: Date
    }

    /// Reading a signature costs time, so it is read once for each program and file.
    private var known: [Key: AppProcess] = [:]

    /// The programs of the accounts that `covers` names. macOS's own parts are left out: they are never closed.
    func running(covers: (uid_t) -> Bool) -> [AppProcess] {
        var next: [Key: AppProcess] = [:]
        var accounts: [uid_t: Bool] = [:]
        for pid in Self.pids() {
            guard let (user, startedAt) = Self.owner(of: pid) else { continue }
            let isCovered = accounts[user] ?? covers(user)
            accounts[user] = isCovered
            guard isCovered else { continue }
            let key = Key(pid: pid, startedAt: startedAt)
            next[key] = Self.process(pid: pid, user: user, startedAt: startedAt, last: known[key])
        }
        known = next
        return next.values.filter { !$0.identifiers.isEmpty }
    }

    /// One program; `last` saves reading the same one again. macOS's own parts have no identifiers.
    static func process(pid: pid_t, last: AppProcess?) -> AppProcess? {
        guard let (user, startedAt) = owner(of: pid) else { return nil }
        let isSame = last?.pid == pid && last?.startedAt == startedAt
        return process(pid: pid, user: user, startedAt: startedAt, last: isSame ? last : nil)
    }

    private static func process(pid: pid_t, user: uid_t, startedAt: Date, last: AppProcess?) -> AppProcess? {
        guard let path = Self.path(of: pid), !path.isEmpty else {
            // No path at this look: an app that was recognised before stays the app it was.
            return last.flatMap { $0.identifiers.isEmpty ? nil : $0 }
        }
        if let last, last.path == path { return last }
        let inBundle = bundle(path: path).flatMap { Bundle(url: $0)?.bundleIdentifier }
        let identifiers = isPartOfMacOS(path) ? [] : Set([inBundle, signingIdentifier(of: pid)].compactMap { $0 })
        return AppProcess(pid: pid, user: user, startedAt: startedAt, identifiers: identifiers, name: name(path: path),
                          bundleIdentifier: inBundle, path: path)
    }

    /// Ends a program, but only while that number still belongs to it.
    static func end(_ process: AppProcess) -> Bool {
        guard let (_, startedAt) = owner(of: process.pid), startedAt == process.startedAt else { return true }
        return kill(process.pid, SIGKILL) == 0
    }

    // MARK: - From the kernel

    private static func pids() -> [pid_t] {
        let size = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard size > 0 else { return [] }
        // Room for the programs that start between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(size) / MemoryLayout<pid_t>.stride + 64)
        let filled = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        return pids.prefix(max(0, Int(filled)) / MemoryLayout<pid_t>.stride).filter { $0 > 0 }
    }

    static func owner(of pid: pid_t) -> (user: uid_t, startedAt: Date)? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let seconds = TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000
        return (info.pbi_uid, Date(timeIntervalSince1970: seconds))
    }

    static func path(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
    }

    // MARK: - What it is

    /// The Finder, the Dock, the login window: a standard account cannot write there. Apple's apps, such as Safari
    /// and Chess, are elsewhere and can be blocked. `/usr/local/` holds what people install themselves.
    static func isPartOfMacOS(_ path: String) -> Bool {
        let parts = ["/System/Library/", "/usr/", "/bin/", "/sbin/", "/Library/Apple/"]
        return !path.hasPrefix("/usr/local/") && parts.contains { path.hasPrefix($0) }
    }

    /// The app whose main program this is; nil for a helper inside an app and for a program outside one.
    static func bundle(path: String) -> URL? {
        let program = URL(fileURLWithPath: path)
        let app = program.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let isMain = program.deletingLastPathComponent().path == app.path + "/Contents/MacOS"
        let isInner = app.deletingLastPathComponent().path.contains(".app/")
        return isMain && !isInner && app.pathExtension.lowercased() == "app" ? app : nil
    }

    private static func name(path: String) -> String {
        guard let app = bundle(path: path) else { return URL(fileURLWithPath: path).lastPathComponent }
        return AppInventory.label(of: app)
    }

    static func signingIdentifier(of pid: pid_t) -> String? {
        var code: SecCode?
        let attributes = [kSecGuestAttributePid: pid] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else { return nil }
        var onDisk: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &onDisk) == errSecSuccess, let onDisk else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(onDisk, [], &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoIdentifier as String] as? String
    }
}
