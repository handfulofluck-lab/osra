import Foundation

/// The menu is the child's. macOS starts it in every account, and in the parent's own an SOS would reach the family as
/// the child's, so there it stays away (lead, 25 Dec 2026).
///
/// It stays away only when the daemon says that the child's account is known and this is another one. Without an answer
/// it is shown: a missing SOS is worse than one from the wrong account.
public enum MenuDoor {
    static let gap: TimeInterval = 30

    /// Returns when the menu belongs in this account. Until then nothing is drawn.
    public static func wait() {
        let daemon = DaemonLink()
        let isOpen = DispatchSemaphore(value: 0)
        Task.detached {
            await wait(ask: { await daemon.isOtherAccount() }, nap: nap)
            isOpen.signal()
        }
        isOpen.wait()
    }

    static func wait(ask: () async -> Bool?, nap: () async -> Void) async {
        while await ask() == true { await nap() }
    }

    /// Ends the menu when the parent names another account. macOS starts it again, and then it waits.
    static func leaveWhenClosed(ask: () async -> Bool?, isSosOpen: () async -> Bool,
                                nap: () async -> Void = MenuDoor.nap, leave: () -> Void = { exit(0) }) async {
        while !Task.isCancelled {
            await nap()
            guard await ask() == true else { continue }
            if await !isSosOpen() { return leave() }
        }
    }

    @Sendable static func nap() async { try? await Task.sleep(nanoseconds: UInt64(gap * 1_000_000_000)) }
}
