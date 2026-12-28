import Foundation
import XCTest
@testable import FamilyShieldAgent

@MainActor
final class AlarmKitRingBackendTests: XCTestCase {
    private let commandID = UUID(uuidString: "6F1C2B8E-3D4A-4E5F-9A0B-1C2D3E4F5A6B")!
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "test.ring.alarmkit.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removeObject(forKey: AlarmKitRingBackend.activeAlarmIDsKey)
    }

    override func tearDown() {
        defaults.removeObject(forKey: AlarmKitRingBackend.activeAlarmIDsKey)
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func backend(leadTime: TimeInterval = 5, chainInterval: TimeInterval = 6,
                         now: @escaping () -> Date = Date.init) -> AlarmKitRingBackend {
        AlarmKitRingBackend(leadTime: leadTime, chainInterval: chainInterval, now: now, defaults: defaults)
    }

    func testSentinelIDPreservesCommandPrefixAndIsDeterministic() {
        let backend = backend()
        let sentinel = backend.sentinelID(for: commandID, index: 1)
        let again = backend.sentinelID(for: commandID, index: 1)
        XCTAssertEqual(sentinel, again)
        XCTAssertEqual(sentinel.uuidString.prefix(24), commandID.uuidString.prefix(24))
        XCTAssertEqual(sentinel.uuidString.suffix(12), "000000000001")
        XCTAssertNotEqual(sentinel, commandID)
    }

    /// #1806. Mutants: keep the number of a refused alarm; drop the number of one that is there, or may be.
    func testARefusedAlarmLeavesNoNumberBehind() {
        let first = backend()
        first.activeAlarmIDs = [commandID]
        first.forget(commandID, existing: nil)
        first.forget(commandID, existing: [commandID])
        XCTAssertEqual(first.activeAlarmIDs, [commandID])
        first.forget(commandID, existing: [])
        XCTAssertTrue(first.activeAlarmIDs.isEmpty)
        XCTAssertTrue(backend().activeAlarmIDs.isEmpty, "also after the app was closed")
    }

    func testWithoutARingEveryAlarmIsLeftOver() {
        let other = UUID()
        XCTAssertEqual(backend().strayIDs(in: [commandID, other], for: nil), [commandID, other])
    }

    func testSentinelIDsAreUniqueAcrossIndexes() {
        let backend = backend()
        let ids = Set((1...50).map { backend.sentinelID(for: commandID, index: $0) })
        XCTAssertEqual(ids.count, 50, "each sentinel index must produce a distinct UUID")
    }

    func testSentinelCountMatchesDuration() {
        let backend = backend()
        XCTAssertEqual(backend.sentinelCount(), 49)
    }

    func testChainDatesStartAtLeadTimeAndCoverDuration() {
        let backend = backend()
        let dates = backend.chainDates()
        XCTAssertEqual(dates.first, 5)
        XCTAssertEqual(dates.last, 299)
        XCTAssertEqual(dates.count, 50)
        for index in 1..<dates.count {
            XCTAssertEqual(dates[index] - dates[index - 1], 6, accuracy: 0.001)
        }
    }

    /// iOS doesn't give the list of alarms at the first or at the second look of a Stop.
    /// Mutants: read a missing list as an empty one; drop the number of an alarm that nobody could look for.
    func testAStopIsNeverConfirmedWhenIOSDidNotGiveTheList() async {
        for (failing, cancelsAtFirst) in [(1, 0), (2, 1)] {
            var alarms: Set<UUID> = [commandID], reads = 0
            var cancelled: [UUID] = []
            let backend = AlarmKitRingBackend(defaults: defaults, system: RingAlarmSystem(
                ids: {
                    reads += 1
                    if reads == failing { throw URLError(.unknown) }
                    return alarms
                },
                cancel: { cancelled.append($0); alarms.remove($0) }))
            backend.activeAlarmIDs = [commandID]
            let store = InMemoryRingStore()
            store.save(RingState(commandId: commandID, startedAt: Date(), endAt: Date().addingTimeInterval(300),
                                 monotonicStart: ProcessInfo.processInfo.systemUptime, bootSession: 1))
            let controller = RingController(backend: backend, store: store, history: InMemoryRingHistory(),
                                            reporter: RecordingRingReporter(), audioPlayer: FakeRingAudioPlayer(),
                                            bootSession: { 1 })
            let first = await controller.stop(.parentCommand, commandId: commandID)
            XCTAssertEqual(first, .stopFailed, "look \(failing)")
            XCTAssertEqual(cancelled.count, cancelsAtFirst, "look \(failing)")
            XCTAssertEqual(backend.activeAlarmIDs, alarms, "look \(failing)")

            let second = await controller.stop(.parentCommand, commandId: commandID)
            XCTAssertNil(second, "look \(failing)")
            XCTAssertEqual(cancelled, [commandID], "look \(failing)")
            XCTAssertTrue(alarms.isEmpty)
        }
    }

    func testSentinelIDsForCommandMatchChainDates() {
        let backend = backend()
        let sentinels = backend.sentinelIDs(for: commandID)
        XCTAssertEqual(sentinels.count, backend.chainDates().count - 1)
        XCTAssertEqual(sentinels.first, backend.sentinelID(for: commandID, index: 1))
        XCTAssertEqual(sentinels.last, backend.sentinelID(for: commandID, index: 49))
    }

    func testDifferentCommandsProduceDifferentSentinelSets() {
        let other = UUID(uuidString: "A1B2C3D4-E5F6-7890-1234-567890ABCDEF")!
        let backend = backend()
        let first = Set(backend.sentinelIDs(for: commandID))
        let second = Set(backend.sentinelIDs(for: other))
        XCTAssertTrue(first.isDisjoint(with: second), "sentinel sets for different commands must not overlap")
        // #1806: what an earlier ring left behind goes before a new alarm is asked for; this ring's own stays.
        let own = backend.alarmIDs(for: commandID)
        XCTAssertEqual(backend.strayIDs(in: own.union(second).union([other]), for: commandID), second.union([other]))
        XCTAssertTrue(backend.strayIDs(in: own, for: commandID).isEmpty)
    }

    func testInitRestoresPersistedActiveAlarmIDs() {
        defaults.set([commandID.uuidString], forKey: AlarmKitRingBackend.activeAlarmIDsKey)
        let restored = backend()
        XCTAssertTrue(restored.activeAlarmIDs.contains(commandID))
    }

    func testSentinelIDsAreEmptyWhenRemainingTimeIsShort() {
        let fixed = Date(timeIntervalSince1970: 1_000)
        let backend = backend(now: { fixed })
        XCTAssertEqual(backend.sentinelCount(until: fixed.addingTimeInterval(10)), 0)
        XCTAssertTrue(backend.sentinelIDs(for: commandID, until: fixed.addingTimeInterval(10)).isEmpty)
    }

    func testChainDatesAreCappedAtRemainingTime() {
        let fixed = Date(timeIntervalSince1970: 1_000)
        let backend = backend(now: { fixed })
        let dates = backend.chainDates(until: fixed.addingTimeInterval(100))
        XCTAssertEqual(dates.first, 5)
        XCTAssertLessThanOrEqual(dates.last!, 100)
        XCTAssertEqual(dates.count, backend.sentinelCount(until: fixed.addingTimeInterval(100)) + 1)
        for offset in dates {
            XCTAssertLessThanOrEqual(offset, 100)
        }
    }
}
