import Foundation

/// A new app process reads the Screen Time permission as undetermined until iOS has answered (#1805). Rules and a
/// Lock that arrive in that time would be refused although the phone has the permission, so a command drain waits for
/// the answer first, and rules refused earlier are applied when the permission arrives later.
@MainActor
public final class ScreenTimeStart {
    /// Well under `CommandDrainer.wakeDeadlineSeconds`, which a woken drain shares with its requests.
    nonisolated static let longestWaitSeconds: Double = 5
    nonisolated static let stepSeconds: Double = 0.1

    private let status: () -> ScreenTimeStatus
    private let sleep: (Double) async throws -> Void
    private var waited = false

    public init(status: @escaping () -> ScreenTimeStatus,
                sleep: @escaping (Double) async throws -> Void = {
                    try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000))
                }) {
        self.status = status
        self.sleep = sleep
    }

    /// Returns once iOS has answered, or after the longest wait, which a process spends at most once. A phone that
    /// never put rules in force has no permission to wait for.
    public func settle() async {
        guard !waited, RuleStore.appliedRulesVersion() != nil else { return }
        await waitForAnswer()
    }

    /// iOS reported a new status. Rules that could not be applied before are fetched and applied now.
    public func statusChanged(to new: ScreenTimeStatus, sync: () async -> Void) async {
        guard new == .approved, RuleStore.applyOwed(), AgentIdentityStore.load() != nil else { return }
        // The publisher speaks before the property has the new value.
        await waitForAnswer()
        await sync()
    }

    private func waitForAnswer() async {
        for _ in 0..<Int((Self.longestWaitSeconds / Self.stepSeconds).rounded()) {
            if status() != .notDetermined { break }
            do { try await sleep(Self.stepSeconds) } catch { return } // cancelled: the next drain waits again
        }
        waited = true
    }
}
