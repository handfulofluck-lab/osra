import FamilyShieldAgent
import XCTest
@testable import OSRAMacAgentCore

/// Usage per app, for the parent's report and the daily limits. Each names its mutant.
final class AppUsageTests: XCTestCase {
    private static let child: UInt32 = 501
    /// Friday 1 January 2027, 12:00 UTC.
    private let noon = Date(timeIntervalSince1970: 1_798_804_800)
    private lazy var clock = noon
    private var zone = TimeZone(identifier: "UTC")!
    private var isAllowed = true
    private var store: AppUsageStore!

    override func setUp() {
        store = AppUsageStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("osra-usage-\(UUID().uuidString)").appendingPathComponent("app-usage.json"))
    }

    override func tearDown() { try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent()) }

    /// Program 10 is a game, 11 a paint app; 12 is not the child's.
    private func makeUsage() -> AppUsage {
        AppUsage(AppUsage.Environment(
            isAllowed: { [unowned self] in self.isAllowed }, isChild: { $0 == Self.child },
            app: { [unowned self] pid, user in
                guard let name = [10: "com.example.Game", 11: "com.example.Paint"][pid] else { return nil }
                return AppProcess(pid: pid, user: user, startedAt: self.noon, identifiers: [name, "Signed-\(pid)"],
                                  name: "NAME-MARKER", bundleIdentifier: name)
            },
            store: store, now: { [unowned self] in self.clock }, timeZone: { [unowned self] in self.zone }, log: { _ in }))
    }

    /// The menu's word every five seconds, for so many minutes.
    private func use(_ pid: pid_t, _ usage: AppUsage, minutes: Double, user: UInt32 = AppUsageTests.child) async {
        await usage.inFront(pid: pid, user: user)
        for _ in 0..<Int(minutes * 12) {
            clock += 5
            await usage.inFront(pid: pid, user: user)
        }
    }

    // Mutant: whole minutes only, so that short stretches are lost; or the rest of a minute sent twice.
    func testMinutesAddUpPerAppAndTheRestIsKept() async {
        let usage = makeUsage()
        await use(10, usage, minutes: 2.5)
        await use(11, usage, minutes: 1)
        let first = await usage.toSend(deviceId: "D")
        XCTAssertEqual(first.map(\.minutes), [["com.example.Game": 2, "com.example.Paint": 1]])
        XCTAssertEqual(first.first?.day, "2027-01-01")
        XCTAssertEqual(first.first?.startedAt, noon)
        await usage.sent(first)
        await use(10, usage, minutes: 0.5)
        let second = await usage.toSend(deviceId: "D")
        XCTAssertEqual(second.map(\.minutes), [["com.example.Game": 1]])
        XCTAssertGreaterThanOrEqual(second[0].startedAt, first[0].endedAt, "the server drops a window that overlaps")
    }

    // Mutant: a locked screen, a sleeping Mac, a parent's account or an unknown program counted as use.
    func testOnlyWhatTheChildCanSeeCounts() async {
        let usage = makeUsage()
        await use(0, usage, minutes: 3)
        await use(12, usage, minutes: 3)
        await use(10, usage, minutes: 3, user: 502)
        await usage.inFront(pid: 10, user: Self.child)
        clock += 3600
        await usage.inFront(pid: 10, user: Self.child)
        let used = await usage.usedToday()
        XCTAssertLessThan(used.values.reduce(0, +), 6)
    }

    // Mutant: a window over midnight, which would put yesterday's minutes on today; or yesterday's use against today's limit.
    func testADayEndsAtMidnightOnThisMac() async {
        zone = TimeZone(identifier: "Asia/Dubai")!
        clock = noon + 7 * 3600 + 58 * 60 // 23:58 in Dubai
        let usage = makeUsage()
        await use(10, usage, minutes: 4)
        let windows = await usage.toSend(deviceId: "D")
        XCTAssertEqual(windows.map(\.day), ["2027-01-01", "2027-01-02"].prefix(windows.count).map { $0 })
        let midnight = noon + 8 * 3600
        XCTAssertLessThanOrEqual(windows[0].endedAt, midnight)
        let today = await usage.usedToday()
        XCTAssertEqual(today["com.example.game"] ?? 0, 120, accuracy: 5)

        await usage.sent(windows)
        let rest = await usage.toSend(deviceId: "D")
        for window in windows.dropFirst() + rest { XCTAssertGreaterThanOrEqual(window.startedAt, midnight) }
    }

    // Mutant: a new id for each try, so the server counts a window twice; or minutes lost while offline.
    func testAnUnconfirmedWindowComesBackUnchanged() async {
        let usage = makeUsage()
        await use(10, usage, minutes: 2)
        let first = await usage.toSend(deviceId: "D")
        await use(10, usage, minutes: 3)
        let again = await usage.toSend(deviceId: "D")
        XCTAssertEqual(again, first)
        await usage.sent(again)
        let next = await usage.toSend(deviceId: "D")
        XCTAssertEqual(next.map(\.minutes), [["com.example.Game": 3]])
    }

    // Mutant: a restart that gives the child a fresh day.
    func testARestartKeepsTheCount() async throws {
        let usage = makeUsage()
        await use(10, usage, minutes: 10)
        _ = await usage.toSend(deviceId: "D")
        let after = await makeUsage().usedToday()
        XCTAssertEqual(after["com.example.game"], 600)
        XCTAssertEqual(after["signed-10"], 600, "a renamed copy keeps the identifier it was signed with")
        let mode = try FileManager.default.attributesOfItem(atPath: store.url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        XCTAssertFalse(try String(contentsOf: store.url, encoding: .utf8).contains("NAME-MARKER"))
    }

    // Mutant: counting, or keeping what was counted, after the consent or the pairing ended.
    func testNothingIsKeptWithoutConsentOrForAnotherPairing() async {
        let usage = makeUsage()
        await use(10, usage, minutes: 3)
        _ = await usage.toSend(deviceId: "D")
        let other = await usage.toSend(deviceId: "OTHER")
        XCTAssertEqual(other, [])

        await use(10, usage, minutes: 3)
        isAllowed = false
        await usage.inFront(pid: 10, user: Self.child)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url.path))
        isAllowed = true
        let used = await usage.usedToday()
        XCTAssertEqual(used, [:])

        await use(10, usage, minutes: 3)
        await usage.forgetUnlessAllowed()
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.url.path), "paired: the count stays")
        isAllowed = false
        await usage.forgetUnlessAllowed()
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url.path), "also when no menu calls")
    }

    // Mutant: a window the server refuses for its age or its date, which would hold back all the others.
    func testWindowsTheServerWouldRefuseAreLeftOut() async {
        let usage = makeUsage()
        await use(10, usage, minutes: 2)
        _ = await usage.toSend(deviceId: "D")
        clock = noon + 31 * 86_400
        await use(10, usage, minutes: 2)
        let late = await usage.toSend(deviceId: "D")
        XCTAssertFalse(late.contains { $0.startedAt < noon + 86_400 })
        clock = noon // the date was wrong and is corrected
        let early = await usage.toSend(deviceId: "D")
        XCTAssertEqual(early, [])
    }

    // Mutant: a field the server's schema refuses (`TelemetrySchema`, services/api/src/routes/devices.ts).
    func testTheWindowIsTheOneTheServerReads() throws {
        let window = UsageWindow(id: "W", day: "2027-01-01", startedAt: noon, endedAt: noon + 600,
                                 minutes: ["a.b": 3, "c.d": 7])
        let json = window.json
        XCTAssertEqual(Set(json.keys), ["windowId", "childLocalDate", "startedAt", "endedAt", "totalMinutes", "appUsage"])
        XCTAssertEqual(json["startedAt"] as? String, "2027-01-01T12:00:00Z")
        XCTAssertEqual(json["totalMinutes"] as? Int, 10)
        let apps = try XCTUnwrap(json["appUsage"] as? [[String: Any]])
        XCTAssertEqual(apps.map { $0["packageId"] as? String }, ["c.d", "a.b"])
        XCTAssertEqual(apps.map { $0["minutes"] as? Int }, [7, 3])
        let body = HeartbeatClient.body(report: MacCapabilityReport(), usage: [window])
        XCTAssertEqual(Set(body.keys), ["capabilities", "usageWindows"])
        XCTAssertTrue(JSONSerialization.isValidJSONObject(body))
    }

    private func window(_ id: String) -> UsageWindow {
        UsageWindow(id: id, day: "2027-01-01", startedAt: noon, endedAt: noon + 600, minutes: ["a.b": 3])
    }

    /// One heartbeat to a server that answers `status`, or refuses every upload that holds the window "bad".
    private func upload(_ ids: [String], status: Int = 202) async -> (answer: Int, stored: [String], refused: [String], sent: [[String]]) {
        var stored: [String] = [], refused: [String] = [], sent: [[String]] = []
        let answer = await UsageHeartbeat.send(windows: ids.map(window), confirm: { stored += $0.map(\.id) },
                                               refuse: { refused.append($0.id) }) {
            sent.append($0.map(\.id))
            if $0.contains(where: { $0.id == "early" }) { return HeartbeatClient.clockAhead }
            return $0.contains { $0.id == "bad" } ? 400 : status
        }
        return (answer, stored, refused, sent)
    }

    // Mutant: windows let go before the server has stored them.
    func testWindowsAreLetGoOnlyWhenStored() async {
        for (status, stored) in [(202, ["a", "b"]), (503, []), (0, [])] {
            let result = await upload(["a", "b"], status: status)
            XCTAssertEqual(result.answer, status)
            XCTAssertEqual(result.stored, stored, "\(status)")
            XCTAssertEqual(result.sent, [["a", "b"]], "\(status)")
        }
    }

    // Mutant: one bad window holding up the good ones around it; or a refused count making the Mac look switched off.
    func testABadWindowDoesNotHoldUpTheOthers() async {
        let result = await upload(["a", "bad", "b"])
        XCTAssertEqual(result.answer, 202)
        XCTAssertEqual(result.stored, ["a", "b"])
        XCTAssertEqual(result.refused, ["bad"])
        let alone = await upload(["bad"])
        XCTAssertEqual(alone.answer, 202)
        XCTAssertEqual(alone.refused, ["bad"])
        XCTAssertEqual(alone.sent, [["bad"], []])
    }

    // Mutant: minutes thrown away because this Mac's clock was ahead for a while; or the Mac looking switched off then.
    func testAWindowFromAClockThatIsAheadIsKept() async {
        let result = await upload(["a", "early", "b"])
        XCTAssertEqual(result.answer, 202)
        XCTAssertEqual(result.stored, ["a", "b"])
        XCTAssertEqual(result.refused, [])
        let alone = await upload(["early"])
        XCTAssertEqual(alone.answer, 202)
        XCTAssertEqual(alone.refused, [])

        func isAhead(_ status: Int, _ reason: String) -> Bool {
            HeartbeatClient.isClockAhead(status: status, body: Data(#"{"error":"invalid_usage_window","reason":"\#(reason)"}"#.utf8))
        }
        XCTAssertTrue(isAhead(400, "future_window_timestamp"))
        XCTAssertFalse(isAhead(400, "overlapping_window"))
        XCTAssertFalse(isAhead(500, "future_window_timestamp"))
        XCTAssertFalse(HeartbeatClient.isClockAhead(status: 400, body: Data()))
    }

    // Mutant: a refused window kept for good, dropped at once, or stopping the next one from being made.
    func testAWindowRefusedThreeTimesIsLetGo() async {
        let usage = makeUsage()
        await use(10, usage, minutes: 2)
        let bad = await usage.toSend(deviceId: "D")
        await usage.refused(bad[0])
        await use(10, usage, minutes: 3)
        let next = await usage.toSend(deviceId: "D")
        XCTAssertEqual(next.map(\.minutes), [["com.example.Game": 2], ["com.example.Game": 3]])
        await usage.refused(bad[0])
        await usage.refused(bad[0])
        let left = await usage.toSend(deviceId: "D")
        XCTAssertEqual(left.map(\.id), [next[1].id])
    }
}
