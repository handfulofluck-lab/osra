import Combine
import Foundation
import OSRAMacMenuLink

/// What the menu knows about the child's SOS. The daemon owns the SOS; this asks it and repeats the answer.
@MainActor
public final class SosModel: ObservableObject {
    public enum Question: CaseIterable, Sendable { case press, cancel, status, close }

    @Published public private(set) var status = SosStatus.idle
    /// The child stopped the last countdown.
    @Published public private(set) var wasCancelled = false

    /// Nil when the daemon does not answer.
    private let ask: (Question) async -> SosStatus?
    private let sleep: (TimeInterval) async throws -> Void
    /// The press never reached the daemon. It knows nothing about it, so its "idle" must not wipe the warning.
    private var pressWasLost = false
    /// Raised by everything the child does, so an older answer that arrives late is not shown.
    private var turn = 0
    private var watch: Task<Void, Never>?

    public init(ask: @escaping (Question) async -> SosStatus?,
                sleep: @escaping (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }) {
        self.ask = ask
        self.sleep = sleep
    }

    /// A button was pressed.
    func act(_ question: Question) {
        Task {
            switch question {
            case .press: await press()
            case .cancel: await cancel()
            case .close: await close()
            case .status: await refresh()
            }
        }
    }

    public func press() async {
        wasCancelled = false
        await put(.press)
    }

    public func cancel() async {
        await put(.cancel)
        wasCancelled = status.phase == .idle
    }

    public func close() async {
        wasCancelled = false
        await put(.close)
    }

    /// When the menu opens, and at start: an SOS from before a restart may still be waiting.
    public func refresh() async {
        let mine = turn
        let answer = await ask(.status)
        guard mine == turn else { return }
        show(answer, to: .status)
        watchWhileOpen()
    }

    private func put(_ question: Question) async {
        turn += 1
        let mine = turn
        let answer = await ask(question)
        guard mine == turn else { return }
        show(answer, to: question)
        watchWhileOpen()
    }

    private func show(_ answer: SosStatus?, to question: Question) {
        guard let answer else {
            switch question {
            case .press:
                // Nobody was told, and nothing will tell them later. Never leave that looking like a sent SOS.
                pressWasLost = true
                status = SosStatus(.refused)
            case .close:
                pressWasLost = false
                if [.sent, .refused, .expired].contains(status.phase) { status = .idle }
            case .cancel, .status:
                // The daemon has the SOS on disk and goes on when launchd has started it again.
                if [.counting, .sending].contains(status.phase) { status = SosStatus(.waiting) }
            }
            return
        }
        if question == .status, pressWasLost { return }
        pressWasLost = false
        status = answer
    }

    /// Asks again while the SOS is on its way, so the menu's icon and words follow also when the menu is closed.
    private func watchWhileOpen() {
        watch?.cancel()
        let gap: TimeInterval
        switch status.phase {
        case .counting, .sending: gap = 0.5
        case .waiting: gap = 5
        case .idle, .sent, .refused, .expired: return
        }
        watch = Task { [weak self, sleep] in
            guard (try? await sleep(gap)) != nil, !Task.isCancelled else { return }
            await self?.refresh()
        }
    }
}
