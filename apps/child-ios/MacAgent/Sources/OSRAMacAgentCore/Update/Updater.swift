import Foundation
import IOKit

/// The Mac updates itself (ADR-0041 D4, amendment of 2026-12-25). Only the signed manifest starts an update: no command
/// from the server, no request from the menu and no file on the Mac does.
///
/// Off while the build knows no manifest key (`UpdateChannel.builtIn`): then it asks nobody and writes nothing.
public actor Updater {
    struct Environment {
        var channel: UpdateChannel
        var build: Int
        var folder: UpdateFolder
        var now: () -> Date
        var fetch: () async -> (json: Data, signature: Data)?
        var download: (UpdateManifest) async -> UpdateProblem?
        var isWhole: (UpdateManifest) async -> Bool
        var check: (UpdateManifest) async -> UpdateProblem?
        var moment: () async -> UpdatePolicy.Moment
        var launch: () async -> Bool
        var isInstalling: () async -> Bool
        var log: (String) -> Void
    }

    static let askEvery: TimeInterval = 6 * 60 * 60
    /// The install that just restarted the daemon gets time to end, and a Mac that just started gets its network.
    static let restAfterStart: TimeInterval = 10 * 60
    private static let downloadAgainAfter: TimeInterval = 60 * 60
    private static let cycle: TimeInterval = 60

    private let environment: Environment
    private var memory: UpdateMemory
    private var wanted: UpdateManifest?
    private var nextQuestion: Date
    private var nextDownload = Date.distantPast
    /// The SHA-256 of the package in the folder, so a wait of days does not read the file every minute.
    private var held: String?
    private var lastHold: UpdatePolicy.Hold?

    init(_ environment: Environment) {
        self.environment = environment
        memory = environment.folder.loadMemory()
        nextQuestion = environment.now().addingTimeInterval(Self.restAfterStart)
    }

    public func run() async {
        started()
        guard environment.channel.isOn else { return environment.log("event=updates_off") }
        while true {
            await look()
            try? await Task.sleep(nanoseconds: UInt64(Self.cycle * 1_000_000_000))
        }
    }

    /// First, so the job that installed this version learns that it runs.
    func started() {
        guard hasArrived else { return }
        let before = memory
        memory.installing = nil
        memory.last = UpdateReport(at: environment.now(), result: .installed, build: environment.build)
        // The job reads the file. While the entry stands there, it stands here too, and `look` tries again.
        guard save() else { return memory = before }
        environment.log("event=updated build=\(environment.build)")
    }

    /// The version that was being installed is the one that runs, and the entry about it still stands.
    private var hasArrived: Bool { memory.installing.map { $0.build <= environment.build } ?? false }

    func look() async {
        guard environment.channel.isOn else { return }
        started()
        guard !hasArrived else { return }
        let now = environment.now()
        let before = memory
        memory.correct(now: now)
        if memory != before { save() }
        nextQuestion = min(nextQuestion, now.addingTimeInterval(Self.askEvery))
        nextDownload = min(nextDownload, now.addingTimeInterval(Self.downloadAgainAfter))
        if let installing = memory.installing {
            guard let problem = await ended(installing, now: now) else { return }
            environment.folder.removeResult()
            memory.installing = nil
            removePackage()
            fail(problem)
        }
        if now >= nextQuestion {
            nextQuestion = now.addingTimeInterval(Self.askEvery)
            await ask()
        }
        guard let wanted, wanted.build > environment.build, now < wanted.expiresAt,
              UpdatePolicy.mayTry(memory, now: now) else { return }

        if held != wanted.sha256 {
            if await !environment.isWhole(wanted) {
                guard now >= nextDownload else { return }
                if let problem = await environment.download(wanted) { return downloadFailed(problem, now: now) }
            }
            held = wanted.sha256
            memory.last = UpdateReport(at: now, result: .downloaded, build: wanted.build)
            save()
        }
        guard await mayStart(wanted) else { return }
        if let problem = await environment.check(wanted) {
            removePackage()
            return fail(problem)
        }
        // The checks take a while. The question that counts is the last one.
        guard await mayStart(wanted) else { return }
        await install(wanted)
    }

    /// For the normal report; nil while updates are off.
    func report() -> UpdateReport? { environment.channel.isOn ? memory.last : nil }

    private func ask() async {
        guard let answer = await environment.fetch() else { return }
        let now = environment.now()
        do {
            let manifest = try UpdateManifest.read(answer.json, signature: answer.signature,
                                                   channel: environment.channel, now: now)
            let before = memory
            try memory.take(manifest, now: now)
            if manifest.build <= environment.build { memory.last = UpdateReport(at: now, result: .upToDate) }
            // What can't be remembered isn't used: an older manifest could follow it.
            guard memory == before || save() else {
                memory = before
                return
            }
            if wanted != manifest { nextDownload = .distantPast }
            wanted = manifest
        } catch {
            // What was wanted before is still signed and still the newest.
            let problem = error as? UpdateProblem ?? .badManifest
            // An old copy of the manifest stops nothing while a newer version is on its way.
            if problem == .older, let wanted, wanted.build > environment.build {
                return environment.log("event=update_refused reason=\(problem.rawValue)")
            }
            memory.last = UpdateReport(at: now, result: .failed, problem: problem)
            save()
            environment.log("event=update_refused reason=\(problem.rawValue)")
        }
    }

    private func mayStart(_ manifest: UpdateManifest) async -> Bool {
        let hold = UpdatePolicy.hold(await environment.moment(), firstSeen: memory.firstSeen, urgent: manifest.urgent,
                                     now: environment.now())
        if hold != lastHold, let hold { environment.log("event=update_waits reason=\(hold.rawValue)") }
        lastHold = hold
        return hold == nil
    }

    private func install(_ manifest: UpdateManifest) async {
        environment.folder.removeResult()
        memory.installing = UpdateMemory.Installing(build: manifest.build, sha256: manifest.sha256, startedAt: environment.now())
        // Without this entry a version that never starts would be installed again and again.
        guard save() else {
            memory.installing = nil
            return
        }
        if await environment.launch() { return }
        memory.installing = nil
        removePackage()
        fail(.installerFailed)
    }

    /// Nil while the job may still be at work. After a power cut nobody is left to say how it ended.
    private func ended(_ installing: UpdateMemory.Installing, now: Date) async -> UpdateProblem? {
        if let result = environment.folder.loadResult(), result.build == installing.build { return result.problem }
        // A date before the start means that the clock was set back.
        let age = now.timeIntervalSince(installing.startedAt)
        if (0..<UpdatePolicy.longestInstall).contains(age) { return nil }
        // The clock also runs while the Mac sleeps, and the job does not. Its package must stay until it has ended.
        return await environment.isInstalling() ? nil : .interrupted
    }

    private func downloadFailed(_ problem: UpdateProblem, now: Date) {
        removePackage()
        guard problem == .cutOff else { return fail(problem) }
        // A bad connection says nothing about the package, so it uses up no try.
        nextDownload = now.addingTimeInterval(Self.downloadAgainAfter)
        memory.last = UpdateReport(at: now, result: .failed, problem: problem, build: memory.newestBuild)
        save()
        environment.log("event=update_failed reason=\(problem.rawValue)")
    }

    private func removePackage() {
        held = nil
        environment.folder.removePackage()
    }

    private func fail(_ problem: UpdateProblem) {
        memory.failed(problem, now: environment.now())
        save()
        environment.log("event=update_failed reason=\(problem.rawValue) tries=\(memory.tries)")
    }

    @discardableResult
    private func save() -> Bool {
        do {
            try environment.folder.prepare()
            try environment.folder.save(memory)
            return true
        } catch {
            environment.log("event=update_save_failed")
            return false
        }
    }
}

extension Updater {
    public static func live(sos: SosDesk, screen: ScreenDesk) -> Updater {
        let channel = UpdateChannel.builtIn
        let folder = UpdateFolder()
        return Updater(Environment(
            channel: channel,
            build: MacCapabilityReport().build,
            folder: folder,
            now: { Date() },
            fetch: {
                guard let json = await UpdateDownload.small(channel.manifestURL),
                      let signature = await UpdateDownload.small(channel.signatureURL) else { return nil }
                return (json, signature)
            },
            download: {
                guard (try? folder.prepare()) != nil else { return .cutOff }
                return await UpdateDownload.package($0, to: folder.package)
            },
            isWhole: { manifest in await apart { UpdateDownload.isWhole(folder.package, sha256: manifest.sha256) } },
            check: { manifest in
                await apart {
                    PackageCheck(team: PackageCheck.ownTeam())
                        .problem(of: folder.package, manifest: manifest, scratch: folder.scratch)
                }
            },
            moment: {
                let reason = await screen.reason()
                return UpdatePolicy.Moment(isSosOpen: await !sos.isSettledOnDisk(), isLocked: reason == .locked,
                                           isBedtime: reason == .bedtime, idleFor: secondsSinceInput())
            },
            launch: { await UpdateJob(folder: folder).launch() },
            isInstalling: { UpdateJob(folder: folder).isRunning() },
            log: AgentLog.write
        ))
    }

    /// Long work on a thread of its own: Swift's few shared threads also carry an SOS.
    private static func apart<Value>(_ work: @escaping () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { continuation.resume(returning: work()) }
        }
    }

    /// Since the last key or mouse movement of anybody. Zero, "in use", when macOS does not say.
    private static func secondsSinceInput() -> TimeInterval {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != 0 else { return 0 }
        defer { IOObjectRelease(service) }
        let value = IORegistryEntryCreateCFProperty(service, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)
        return ((value?.takeRetainedValue() as? NSNumber)?.doubleValue ?? 0) / 1_000_000_000
    }
}
