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

    // Mutant: windows let go before the server has stored them; or a refused count making the Mac look switched off.
    func testWindowsAreLetGoOnlyWhenStored() async {
        let window = UsageWindow(id: "W", day: "2027-01-01", startedAt: noon, endedAt: noon + 600, minutes: ["a.b": 3])
        for (status, confirmed, uploads) in [(202, 1, [1]), (503, 0, [1]), (0, 0, [1]), (400, 0, [1, 0])] {
            var stored = 0
            var sent: [Int] = []
            let answer = await UsageHeartbeat.send(windows: [window], confirm: { stored += $0.count }, log: { _ in }) {
                sent.append($0.count)
                return $0.isEmpty ? 202 : status
            }
            XCTAssertEqual(stored, confirmed, "\(status)")
            XCTAssertEqual(sent, uploads, "\(status)")
            XCTAssertEqual(answer, status == 400 ? 202 : status)
        }
    }
}
