import XCTest
@testable import FamilyShieldAgent

/// #2030: what iOS was given for a waiting SOS, with the real background session of the simulator app. The upload may
/// start in an hour at the earliest and its server does not exist, so nothing leaves the simulator.
@MainActor
final class SosUploadSweepTests: XCTestCase {
    private let uploader = SosBackgroundUploader.shared
    private var appHook: (() -> Void)?

    override func setUp() async throws {
        try await super.setUp()
        appHook = SosPendingStore.onCleared
        AgentIdentityStore.clear()
        XCTAssertTrue(AgentIdentityStore.save(AgentIdentity(
            apiBaseURL: URL(string: "https://api.example.invalid")!, deviceToken: "device-jwt", deviceId: "dev-1",
            childId: "child-1", familyId: "fam-1", hmacSecret: "hmac")))
    }

    override func tearDown() async throws {
        SosPendingStore.onCleared = appHook
        AgentIdentityStore.clear()
        uploader.sweep()
        try await super.tearDown()
    }

    /// One waiting SOS, saved and given to iOS.
    private func giveToIos(pressedAt: Date) async throws -> (key: String, file: URL) {
        let record = SosRecord(identity: try XCTUnwrap(AgentIdentityStore.load()), deviceModel: "iPhone",
                               pressedAt: pressedAt, fix: nil)
        SosPendingStore.save(SosPendingStore.load() + [record])
        uploader.schedule(record, after: 3600)
        await wait("given to iOS") { await self.uploader.waitingKeys().contains(record.dedupeKey) }
        let file = try XCTUnwrap(SosUploadFiles.app.url(record.dedupeKey))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        return (record.dedupeKey, file)
    }

    private func wait(_ what: String, line: UInt = #line, until condition: () async -> Bool) async {
        for _ in 0..<200 {
            if await condition() { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("timed out: \(what)", line: line)
    }

    /// Ahmed's case: SOS waiting, unpaired, app closed before it could clean up, started again.
    func testAfterUnpairingTheNextLaunchLeavesNoUploadAndNoFile() async throws {
        let (key, file) = try await giveToIos(pressedAt: Date())
        SosPendingStore.onCleared = nil // the app was closed
        AgentIdentityStore.clear()
        let before = await uploader.waitingKeys()
        XCTAssertTrue(before.contains(key), "unpairing alone leaves the upload")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        SosBackgroundUploader.install()
        await wait("no upload") { await self.uploader.waitingKeys().isEmpty }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testUnpairingWhileTheAppRunsTakesTheUploadBack() async throws {
        let (_, file) = try await giveToIos(pressedAt: Date())
        AgentIdentityStore.clear()
        await wait("no upload") { await self.uploader.waitingKeys().isEmpty }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testASavedSosKeepsItsUpload() async throws {
        let kept = try await giveToIos(pressedAt: Date())
        let gone = try await giveToIos(pressedAt: Date().addingTimeInterval(-60))
        SosPendingStore.save(SosPendingStore.load().filter { $0.dedupeKey == kept.key })
        uploader.sweep()
        await wait("one upload") { await self.uploader.waitingKeys() == [kept.key] }
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.file.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: gone.file.path))
    }
}
