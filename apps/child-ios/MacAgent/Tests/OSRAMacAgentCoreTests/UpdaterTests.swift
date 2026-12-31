import CryptoKit
import XCTest
@testable import OSRAMacAgentCore

/// The rows of ADR-0041's amendment (claims 6 and 7) that need no signed package. Each names its mutant.
/// The keys are made anew in every run; no key of ours exists yet.
final class UpdaterTests: XCTestCase {
    private let key = Curve25519.Signing.PrivateKey()
    private var clock = Date(timeIntervalSince1970: 1_798_804_800)
    private var folder: UpdateFolder!

    override func setUp() {
        folder = UpdateFolder(url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder.url) }

    private var channel: UpdateChannel { UpdateChannel(keys: ["t1": key.publicKey.rawRepresentation.hex], folder: "/mac/") }

    private func json(_ changes: [String: Any?] = [:]) -> Data {
        let time = ISO8601DateFormatter()
        var fields: [String: Any] = [
            "schema": 1, "platform": "macos", "keyId": "t1", "version": "0.2.0", "build": 2,
            "url": "https://osratech.com/mac/OSRA-0.2.0-2.pkg", "size": 5, "sha256": String(repeating: "a", count: 64),
            "urgent": false, "releasedAt": time.string(from: clock), "expiresAt": time.string(from: clock + 60 * 86_400),
        ]
        for (name, value) in changes { fields[name] = value }
        return try! JSONSerialization.data(withJSONObject: fields)
    }

    private func sign(_ json: Data, with key: Curve25519.Signing.PrivateKey? = nil) -> Data {
        Data((try! (key ?? self.key).signature(for: json).base64EncodedString() + "\n").utf8)
    }

    private func read(_ json: Data, signature: Data? = nil) throws -> UpdateManifest {
        try UpdateManifest.read(json, signature: signature ?? sign(json), channel: channel, now: clock)
    }

    private func refusal(_ json: Data, signature: Data? = nil) -> UpdateProblem? {
        do { _ = try read(json, signature: signature) } catch { return error as? UpdateProblem }
        return nil
    }

    // MARK: - The manifest

    // Mutant: a key in a build before the maintainer has decided on the keys.
    func testUpdatesAreOffInThisBuild() async {
        XCTAssertTrue(UpdateChannel.builtIn.keys.isEmpty)
        XCTAssertFalse(UpdateChannel.builtIn.isOn)
        let mac = FakeMac()
        let updater = makeUpdater(mac, channel: UpdateChannel(keys: [:], folder: "/mac/"))
        clock += Updater.restAfterStart
        await updater.look()
        XCTAssertEqual(mac.calls, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.url.path))
    }

    // Mutant: reading the manifest without the signature, or with a signature over anything but its bytes.
    func testOneChangedByteIsRefused() throws {
        let good = json()
        XCTAssertEqual(try read(good).build, 2)
        var bad = good
        bad[bad.count - 1] = UInt8(ascii: " ")
        XCTAssertEqual(refusal(bad, signature: sign(good)), .badSignature)
        XCTAssertEqual(refusal(good, signature: sign(good, with: Curve25519.Signing.PrivateKey())), .badSignature)
        XCTAssertEqual(refusal(good, signature: Data("not base64".utf8)), .badSignature)
        // Signed by one key and naming another.
        XCTAssertEqual(refusal(json(["keyId": "t2"])), .badSignature)
    }

    // Mutant: `platform` not asked, or asked only when it is there.
    func testAManifestForAnotherPlatformIsRefused() {
        XCTAssertEqual(refusal(json(["platform": "windows"])), .wrongPlatform)
        XCTAssertEqual(refusal(json(["platform": Optional<Any>.none])), .wrongPlatform)
        XCTAssertEqual(refusal(Data(#"{"schema":1,"packageName":"com.osratech.child.full","keyId":"t1"}"#.utf8)), .wrongPlatform)
    }

    // Mutant: any one of these fields taken as it comes.
    func testAManifestThatIsNotWholeIsRefused() {
        let broken: [[String: Any?]] = [["build": 0], ["size": 0], ["size": UpdateManifest.largest + 1], ["sha256": "abc"],
                                       ["version": "0.2"], ["schema": 2], ["urgent": Optional<Any>.none],
                                       ["expiresAt": "soon"]]
        for changes in broken {
            XCTAssertEqual(refusal(json(changes)), .badManifest, "\(changes)")
        }
        XCTAssertEqual(refusal(json(["expiresAt": ISO8601DateFormatter().string(from: clock)])), .expired)
        XCTAssertNil(refusal(json(["expiresAt": "2099-01-01T00:00:00.000Z"])))
        // Mutant: a release date of next year, which would then refuse everything released before it.
        let time = ISO8601DateFormatter()
        XCTAssertNil(refusal(json(["releasedAt": time.string(from: clock + UpdateManifest.clockGap)])))
        XCTAssertEqual(refusal(json(["releasedAt": time.string(from: clock + UpdateManifest.clockGap + 1)])), .badManifest)
        // Mutant: a release after its own end.
        XCTAssertEqual(refusal(json(["releasedAt": time.string(from: clock + 3600), "expiresAt": time.string(from: clock + 1800)])),
                       .badManifest)
    }

    // Mutant: comparing how the address begins, or only its host.
    func testOnlyOurOwnFolderIsTaken() {
        XCTAssertTrue(channel.acceptsPackage("https://osratech.com/mac/OSRA-1.0.0-7.pkg"))
        for address in ["http://osratech.com/mac/a.pkg", "https://osratech.com.example.org/mac/a.pkg",
                        "https://osratech.com@example.org/mac/a.pkg", "https://osratech.com:8443/mac/a.pkg",
                        "https://osratech.com/mac/../a.pkg", "https://osratech.com/mac/%2e%2e/a.pkg",
                        "https://osratech.com/mac/staging/a.pkg", "https://osratech.com/windows/a.pkg",
                        "https://osratech.com/mac/a.pkg?x=1", "https://osratech.com/mac/a.pkg#x",
                        "https://osratech.com/mac/a.dmg", "https://osratech.com/mac/.pkg", ""] {
            XCTAssertFalse(channel.acceptsPackage(address), address)
        }
    }

    // Mutant: an older manifest accepted because it is signed; the wait starting anew with every manifest.
    func testAnOlderManifestIsRefused() throws {
        var memory = UpdateMemory()
        let first = try read(json())
        try memory.take(first, now: clock)
        memory.failed(.wrongFile, now: clock)
        memory.failed(.wrongFile, now: clock)
        XCTAssertNoThrow(try memory.take(first, now: clock + 60))
        XCTAssertEqual(memory.tries, 2)
        XCTAssertFalse(UpdatePolicy.mayTry(memory, now: clock + 60))
        XCTAssertEqual(memory.firstSeen, clock)

        var repaired = first
        repaired.releasedAt += 60
        try memory.take(repaired, now: clock + 120)
        XCTAssertEqual(memory.tries, 0)
        XCTAssertEqual(memory.firstSeen, clock)
        // Mutant: a repaired file that waits a day for the broken one.
        XCTAssertTrue(UpdatePolicy.mayTry(memory, now: clock + 120))
        XCTAssertThrowsError(try memory.take(first, now: clock + 180))
        var older = repaired
        older.build = 1
        older.releasedAt += 60
        XCTAssertThrowsError(try memory.take(older, now: clock + 180))
    }

    // MARK: - When

    // Mutant: a deadline that also ends the wait for an SOS or a Lock; bedtime or use that waits for ever.
    func testWhatHoldsAnUpdate() {
        let day = UpdatePolicy.day
        func hold(sos: Bool = false, lock: Bool = false, bed: Bool = false, idle: TimeInterval = 300,
                  after: TimeInterval = 0, urgent: Bool = false) -> UpdatePolicy.Hold? {
            UpdatePolicy.hold(UpdatePolicy.Moment(isSosOpen: sos, isLocked: lock, isBedtime: bed, idleFor: idle),
                              firstSeen: clock, urgent: urgent, now: clock + after)
        }
        XCTAssertNil(hold())
        XCTAssertEqual(hold(sos: true, after: 30 * day, urgent: true), .sos)
        XCTAssertEqual(hold(lock: true, after: 30 * day, urgent: true), .lock)
        XCTAssertEqual(hold(bed: true, after: 7 * day - 1), .bedtime)
        XCTAssertNil(hold(bed: true, after: 7 * day))
        XCTAssertEqual(hold(idle: 299, after: 7 * day - 1), .inUse)
        XCTAssertNil(hold(idle: 0, after: 7 * day))
        XCTAssertEqual(hold(bed: true, after: day - 1, urgent: true), .bedtime)
        XCTAssertNil(hold(bed: true, idle: 0, after: day, urgent: true))
    }

    // Mutant: trying again at once, or for ever.
    func testThreeTriesADayApart() {
        var memory = UpdateMemory()
        for number in 0..<3 {
            XCTAssertTrue(UpdatePolicy.mayTry(memory, now: clock), "\(number)")
            memory.failed(.installerFailed, now: clock)
            XCTAssertFalse(UpdatePolicy.mayTry(memory, now: clock + UpdatePolicy.day - 1))
            clock += UpdatePolicy.day
        }
        XCTAssertFalse(UpdatePolicy.mayTry(memory, now: clock + 365 * UpdatePolicy.day))
    }

    // Mutant: a word the server doesn't know (it would store `other`), or a report while updates are off, which a server
    // without #2200 refuses whole.
    func testTheReportSpeaksTheServersWords() async throws {
        // `UPDATE_FAILURE_CODES` in packages/shared-types.
        XCTAssertEqual(Set(UpdateProblem.allCases.map(\.rawValue)), [
            "bad_signature", "bad_manifest", "wrong_platform", "expired_manifest", "stale_manifest", "bad_url", "download",
            "bad_hash", "no_team", "wrong_signer", "not_notarised", "gatekeeper_off", "wrong_package",
            "wrong_contents", "installer_failed", "not_started", "interrupted",
        ])
        var report = MacCapabilityReport()
        XCTAssertNil(report.json["update"])
        report.update = UpdateReport(at: clock, result: .failed, problem: .wrongSigner, build: 2)
        let update = try XCTUnwrap(report.json["update"] as? [String: Any])
        XCTAssertEqual(update as NSDictionary, ["channel": "stable", "lastCheckAt": "2027-01-01T12:00:00Z",
                                                "lastResult": "failed", "failureCode": "wrong_signer", "build": 2])

        var memory = UpdateMemory()
        memory.last = report.update
        try folder.prepare()
        try folder.save(memory)
        let off = await makeUpdater(FakeMac(), channel: UpdateChannel(keys: [:], folder: "/mac/")).report()
        XCTAssertNil(off)
        let on = await makeUpdater(FakeMac()).report()
        XCTAssertEqual(on, report.update)
    }

    // MARK: - The whole way

    private final class FakeMac {
        var answer: (json: Data, signature: Data)?
        var download: UpdateProblem?
        var check: UpdateProblem?
        /// One for each question; the last one stays.
        var moments = [UpdatePolicy.Moment(isSosOpen: false, isLocked: false, isBedtime: false, idleFor: 600)]
        var launches = true
        var installing = false
        var calls: [String] = []
    }

    private func makeUpdater(_ mac: FakeMac, channel: UpdateChannel? = nil, build: Int = 1) -> Updater {
        Updater(Updater.Environment(
            channel: channel ?? self.channel, build: build, folder: folder, now: { [unowned self] in self.clock },
            fetch: { mac.calls.append("ask"); return mac.answer },
            download: { _ in mac.calls.append("download"); return mac.download },
            isWhole: { _ in false },
            check: { _ in mac.calls.append("check"); return mac.check },
            moment: { mac.moments.count > 1 ? mac.moments.removeFirst() : mac.moments[0] },
            launch: { mac.calls.append("install"); return mac.launches },
            isInstalling: { mac.installing }, log: { _ in }))
    }

    private func offer(_ mac: FakeMac, _ changes: [String: Any?] = [:]) {
        let json = self.json(changes)
        mac.answer = (json, sign(json))
        clock += Updater.restAfterStart
    }

    // Mutant: installing without the check, or a second time while the job is at work.
    func testItAsksDownloadsChecksAndInstallsOnce() async {
        let mac = FakeMac()
        let updater = makeUpdater(mac)
        await updater.look()
        XCTAssertEqual(mac.calls, [])
        offer(mac)
        await updater.look()
        XCTAssertEqual(mac.calls, ["ask", "download", "check", "install"])
        XCTAssertEqual(folder.loadMemory().installing?.build, 2)
        XCTAssertEqual(folder.loadMemory().last, UpdateReport(at: clock, result: .downloaded, build: 2))
        clock += 60
        await updater.look()
        XCTAssertEqual(mac.calls.count, 4)
        let mode = try? FileManager.default.attributesOfItem(atPath: folder.url.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o700)
    }

    // Mutant: `>=` for the build: every Mac installing its own version again.
    func testTheSameOrAnOlderBuildIsLeft() async {
        let mac = FakeMac()
        let updater = makeUpdater(mac, build: 2)
        offer(mac)
        await updater.look()
        XCTAssertEqual(mac.calls, ["ask"])
        let report = await updater.report()
        XCTAssertEqual(report, UpdateReport(at: clock, result: .upToDate))
    }

    // Mutant: an old manifest that hides how the update on its way stands, or one that is never reported.
    func testAnOldManifestChangesNothingWhileANewerVersionWaits() async {
        let mac = FakeMac()
        mac.moments[0].isBedtime = true
        let updater = makeUpdater(mac)
        offer(mac)
        await updater.look()
        let waiting = await updater.report()
        XCTAssertEqual(waiting?.result, .downloaded)

        let older = json(["build": 1])
        mac.answer = (older, sign(older))
        clock += Updater.askEvery
        await updater.look()
        XCTAssertEqual(mac.calls, ["ask", "download", "ask"])
        var report = await updater.report()
        XCTAssertEqual(report, waiting)

        // The daemon started again and knows no newer manifest.
        let restarted = makeUpdater(mac)
        clock += Updater.restAfterStart
        await restarted.look()
        report = await restarted.report()
        XCTAssertEqual(report?.problem, .older)
    }

    // Mutant: asking for the moment only before the checks, so an SOS pressed during them meets a restart.
    func testAnSosDuringTheChecksStopsTheInstall() async {
        let mac = FakeMac()
        let updater = makeUpdater(mac)
        let free = mac.moments[0]
        var sos = free
        sos.isSosOpen = true
        mac.moments = [free, sos, free]
        offer(mac)
        await updater.look()
        XCTAssertEqual(mac.calls, ["ask", "download", "check"])
        await updater.look()
        XCTAssertEqual(mac.calls, ["ask", "download", "check", "check", "install"])
    }

    // Mutant: a refused package counted like a lost connection, or the other way round.
    func testALostConnectionUsesUpNoTry() async {
        let mac = FakeMac()
        mac.download = .cutOff
        let updater = makeUpdater(mac)
        offer(mac)
        await updater.look()
        await updater.look()
        XCTAssertEqual(mac.calls, ["ask", "download"])
        XCTAssertEqual(folder.loadMemory().tries, 0)
        mac.download = nil
        mac.check = .wrongSigner
        clock += 60 * 60
        await updater.look()
        XCTAssertEqual(mac.calls, ["ask", "download", "download", "check"])
        XCTAssertEqual(folder.loadMemory().tries, 1)
        let report = await updater.report()
        XCTAssertEqual(report, UpdateReport(at: clock, result: .failed, problem: .wrongSigner, build: 2))
    }

    // Mutant: a date that was once years ahead, believed for the last try, the first sight, the next question
    // or the next download.
    func testADateThatWasOnceWrongBlocksNothing() async throws {
        let day = UpdatePolicy.day
        let today = clock
        let mac = FakeMac()
        mac.moments[0].isBedtime = true
        let updater = makeUpdater(mac)
        offer(mac, ["expiresAt": "2099-01-01T00:00:00Z"])
        clock += 1000 * day
        mac.download = .cutOff
        await updater.look()
        XCTAssertEqual(mac.calls, ["ask", "download"])

        clock = today
        await updater.look()
        XCTAssertEqual(mac.calls.count, 2)
        XCTAssertEqual(folder.loadMemory().firstSeen, today)
        mac.download = nil
        clock = today + 60 * 60
        await updater.look()
        XCTAssertEqual(mac.calls, ["ask", "download", "download"], "the next download")
        clock = today + 6 * 60 * 60
        await updater.look()
        XCTAssertEqual(mac.calls, ["ask", "download", "download", "ask"], "the next question")
        clock = today + 7 * day
        await updater.look()
        XCTAssertEqual(mac.calls.suffix(2), ["check", "install"], "the first sight")

        var memory = UpdateMemory()
        memory.failed(.wrongFile, now: today + 1000 * day)
        memory.correct(now: today)
        XCTAssertFalse(UpdatePolicy.mayTry(memory, now: today + day - 1))
        XCTAssertTrue(UpdatePolicy.mayTry(memory, now: today + day))
    }

    // Mutant: a daemon that never strikes the entry out, so its own job calls it dead.
    func testTheNewDaemonReportsItself() async throws {
        var memory = UpdateMemory()
        memory.installing = UpdateMemory.Installing(build: 2, sha256: "a", startedAt: clock)
        try folder.prepare()
        try folder.save(memory)
        await makeUpdater(FakeMac(), build: 1).started()
        XCTAssertNotNil(folder.loadMemory().installing)
        await makeUpdater(FakeMac(), build: 2).started()
        XCTAssertNil(folder.loadMemory().installing)
        XCTAssertEqual(folder.loadMemory().last, UpdateReport(at: clock, result: .installed, build: 2))
    }

    // Mutant: an entry struck out only in memory, so the job and the next start still find it on disk.
    func testADiskThatRefusesOnceIsAskedAgain() async throws {
        var memory = UpdateMemory()
        memory.installing = UpdateMemory.Installing(build: 2, sha256: "a", startedAt: clock)
        try folder.prepare()
        try folder.save(memory)
        let mac = FakeMac()
        let updater = makeUpdater(mac, build: 2)
        // A folder in the file's place can't be written over.
        let file = folder.url.appendingPathComponent("memory.json")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file.appendingPathComponent("x"), withIntermediateDirectories: true)
        await updater.started()
        clock += UpdatePolicy.longestInstall
        await updater.look()
        var report = await updater.report()
        // Mutant: the version that runs reported as one that was cut off.
        XCTAssertNil(report)
        XCTAssertEqual(mac.calls, [])
        try FileManager.default.removeItem(at: file)
        await updater.look()
        report = await updater.report()
        XCTAssertEqual(report?.result, .installed)
        XCTAssertNotNil(folder.loadMemory().last)
        XCTAssertNil(folder.loadMemory().installing)
    }

    // Mutant: waiting for ever for a job that a power cut has ended.
    func testAnInstallThatWasCutOffIsTriedAgain() async throws {
        var memory = UpdateMemory()
        memory.installing = UpdateMemory.Installing(build: 2, sha256: "a", startedAt: clock)
        try folder.prepare()
        try folder.save(memory)
        let mac = FakeMac()
        let updater = makeUpdater(mac)
        clock += UpdatePolicy.longestInstall - 1
        await updater.look()
        XCTAssertNotNil(folder.loadMemory().installing)
        clock += 1
        // Mutant: a job that slept with the Mac called dead, and its package taken away under it.
        mac.installing = true
        await updater.look()
        XCTAssertNotNil(folder.loadMemory().installing)
        mac.installing = false
        await updater.look()
        XCTAssertNil(folder.loadMemory().installing)
        XCTAssertEqual(folder.loadMemory().last?.problem, .interrupted)
        XCTAssertEqual(folder.loadMemory().tries, 1)
    }

    // MARK: - The job

    private func installs(_ status: Int32, newDaemonStarts: Bool) async throws -> (calls: [String], code: Int32) {
        try folder.prepare()
        try Data("hello".utf8).write(to: folder.package)
        var memory = UpdateMemory()
        memory.installing = UpdateMemory.Installing(build: 2, sha256: Data(SHA256.hash(data: Data("hello".utf8))).hex, startedAt: clock)
        try folder.save(memory)
        var calls: [String] = []
        let folder = self.folder!
        let job = UpdateJob(folder: folder, run: { program, arguments in
            calls.append(([(program as NSString).lastPathComponent] + arguments.prefix(1)).joined(separator: " "))
            return Command.Result(status: program == "/usr/sbin/installer" ? status : 0, output: "")
        }, sleep: { _ in
            guard newDaemonStarts else { return }
            memory.installing = nil
            try? folder.save(memory)
        }, log: { _ in })
        let code = await job.install()
        return (calls, code)
    }

    // Mutant: a failed install that leaves the Mac without a daemon, or says nothing.
    func testAfterAFailureWhatIsInstalledRuns() async throws {
        let failed = try await installs(1, newDaemonStarts: false)
        XCTAssertEqual(failed.calls, ["installer -pkg", "launchctl bootstrap", "launchctl kickstart"])
        XCTAssertEqual(folder.loadResult(), UpdateFolder.Result(build: 2, problem: .installerFailed))
        let silent = try await installs(0, newDaemonStarts: false)
        XCTAssertEqual(silent.calls, ["installer -pkg", "launchctl bootstrap", "launchctl kickstart"])
        XCTAssertEqual(folder.loadResult()?.problem, .notStarted)
        let good = try await installs(0, newDaemonStarts: true)
        XCTAssertEqual(good.calls, ["installer -pkg"])
        XCTAssertEqual(good.code, AgentCLI.Exit.ok)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.package.path))
    }

    // Mutant: a job that is only loaded counted as one at work, so a failed update would never be tried again.
    func testOnlyARunningJobIsAtWork() {
        func isRunning(_ status: Int32, _ output: String) -> Bool {
            UpdateJob(folder: folder, run: { _, _ in Command.Result(status: status, output: output) }).isRunning()
        }
        XCTAssertTrue(isRunning(0, "system/com.osratech.agent.update = {\n\tstate = running\n}"))
        XCTAssertFalse(isRunning(0, "system/com.osratech.agent.update = {\n\tstate = not running\n}"))
        XCTAssertFalse(isRunning(113, "Could not find service"))
    }

    // Mutant: the job installing whatever lies in the folder.
    func testTheJobTakesOnlyTheCheckedFile() async throws {
        let job = UpdateJob(folder: folder, run: { _, _ in XCTFail("ran"); return Command.Result(status: 0, output: "") }, log: { _ in })
        var code = await job.install()
        XCTAssertEqual(code, AgentCLI.Exit.failed)
        try folder.prepare()
        var memory = UpdateMemory()
        memory.installing = UpdateMemory.Installing(build: 2, sha256: String(repeating: "a", count: 64), startedAt: clock)
        try folder.save(memory)
        try Data("other".utf8).write(to: folder.package)
        code = await job.install()
        XCTAssertEqual(code, AgentCLI.Exit.failed)
        XCTAssertEqual(folder.loadResult()?.problem, .wrongFile)

        // Mutant: a link followed because the file behind it has the right hash.
        let elsewhere = folder.url.appendingPathComponent("elsewhere")
        try Data("hello".utf8).write(to: elsewhere)
        memory.installing?.sha256 = Data(SHA256.hash(data: Data("hello".utf8))).hex
        try folder.save(memory)
        try FileManager.default.createSymbolicLink(at: folder.package, withDestinationURL: elsewhere)
        XCTAssertTrue(UpdateDownload.isWhole(folder.package, sha256: memory.installing!.sha256))
        code = await job.install()
        XCTAssertEqual(code, AgentCLI.Exit.failed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: elsewhere.path))
    }

    // MARK: - The download

    /// Sends pieces of 16 KiB until it is stopped.
    private final class Pieces: URLProtocol {
        static let size = 16 * 1024
        static var most = 0
        static var sent = 0
        static var status = 200
        private let lock = NSLock()
        private var isStopped = false

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() { lock.withLock { isStopped = true } }

        override func startLoading() {
            let answer = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: answer, cacheStoragePolicy: .notAllowed)
            Thread.detachNewThread { [self] in
                for number in 0..<Self.most {
                    if lock.withLock({ isStopped }) { return }
                    client?.urlProtocol(self, didLoad: Data(count: Self.size))
                    Self.sent = number + 1
                    Thread.sleep(forTimeInterval: 0.005)
                }
                client?.urlProtocolDidFinishLoading(self)
            }
        }
    }

    private func fetch(pieces: Int, status: Int = 200) async -> Data? {
        Pieces.most = pieces
        Pieces.sent = 0
        Pieces.status = status
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Pieces.self]
        return await UpdateDownload.small(channel.manifestURL, configuration: configuration)
    }

    // Mutant: the whole answer taken into memory first and measured afterwards.
    func testAnAnswerThatDoesNotEndIsCutOff() async {
        let whole = await fetch(pieces: 4)
        XCTAssertEqual(whole?.count, UpdateDownload.mostSmall)
        let tooMuch = await fetch(pieces: 400)
        XCTAssertNil(tooMuch)
        XCTAssertLessThan(Pieces.sent, 400)
        let missing = await fetch(pieces: 1, status: 404)
        XCTAssertNil(missing)
    }

    // Mutant: a link in place of the folder followed to where a child can write.
    func testALinkInPlaceOfTheFolderIsRefused() throws {
        let elsewhere = folder.url.appendingPathExtension("elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: elsewhere) }
        try FileManager.default.createSymbolicLink(at: folder.url, withDestinationURL: elsewhere)
        XCTAssertThrowsError(try folder.prepare())
    }
}
