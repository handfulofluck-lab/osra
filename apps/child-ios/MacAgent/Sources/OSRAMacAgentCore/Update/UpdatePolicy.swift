import Foundation

/// What the updater remembers between starts of the daemon.
struct UpdateMemory: Codable, Equatable {
    /// The newest manifest this Mac ever took. An older one is refused, also when it is signed.
    var newestBuild = 0
    var newestRelease = Date.distantPast
    /// When this Mac first saw `newestBuild`: the wait for a good moment is counted from here.
    var firstSeen = Date.distantPast
    /// Tries that ended with a refused package or a failed install, for the newest manifest only.
    var tries = 0
    var lastTry = Date.distantPast
    /// What the server hears.
    var last: UpdateReport?
    /// The job that installs is at work, or was when the Mac was switched off.
    var installing: Installing?

    struct Installing: Codable, Equatable {
        var build: Int
        var sha256: String
        var startedAt: Date
    }

    mutating func take(_ manifest: UpdateManifest, now: Date) throws {
        guard manifest.build >= newestBuild, manifest.releasedAt >= newestRelease else { throw UpdateProblem.older }
        if manifest.build > newestBuild {
            newestBuild = manifest.build
            firstSeen = now
            lastTry = .distantPast
        }
        // A newer manifest may name a repaired file for the same version, and that one need not wait for a day.
        if manifest.releasedAt > newestRelease {
            tries = 0
            lastTry = .distantPast
        }
        newestRelease = manifest.releasedAt
    }

    /// A stored time that lies ahead means that the Mac's date was wrong and is right now. It counts from now, or an
    /// update could wait for years.
    mutating func correct(now: Date) {
        firstSeen = min(firstSeen, now)
        lastTry = min(lastTry, now)
    }

    mutating func failed(_ problem: UpdateProblem, now: Date) {
        tries += 1
        lastTry = now
        last = UpdateReport(at: now, result: .failed, problem: problem, build: newestBuild)
    }
}

/// When a version may be installed (U3).
enum UpdatePolicy {
    static let day: TimeInterval = 24 * 60 * 60
    static let mostTries = 3
    static let idle: TimeInterval = 5 * 60
    /// The installer's own five minutes for the new daemon, and room for a slow disk.
    static let longestInstall: TimeInterval = 20 * 60

    enum Hold: String, Equatable { case sos, lock, bedtime, inUse = "in_use" }

    struct Moment: Equatable {
        /// Any SOS that is not settled, or whose file could not be read back.
        var isSosOpen: Bool
        var isLocked: Bool
        var isBedtime: Bool
        var idleFor: TimeInterval
    }

    /// Nil when it may start now. Bedtime and a Mac in use hold an update only for a time: a Mac that is only switched
    /// on then would never get one. An SOS and a Lock end by themselves within a day.
    static func hold(_ moment: Moment, firstSeen: Date, urgent: Bool, now: Date) -> Hold? {
        if moment.isSosOpen { return .sos }
        if moment.isLocked { return .lock }
        if now.timeIntervalSince(firstSeen) >= (urgent ? day : 7 * day) { return nil }
        if moment.isBedtime { return .bedtime }
        return moment.idleFor < idle ? .inUse : nil
    }

    static func mayTry(_ memory: UpdateMemory, now: Date) -> Bool {
        memory.tries < mostTries && now.timeIntervalSince(memory.lastTry) >= day
    }
}
