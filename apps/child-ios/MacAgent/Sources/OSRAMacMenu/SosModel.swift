import Combine
import Foundation
import OSRAMacMenuLink

/// When the child pressed SOS and the daemon hasn't answered yet. On disk, because an update restarts the daemon and the
/// menu one after the other. A press that already reads as not sent is kept as `givenUp`.
struct UnansweredPress {
    var load: () -> Date?
    var save: (Date?) -> Void

    static let givenUp = Date.distantPast

    static let live = UnansweredPress(load: { UserDefaults.standard.object(forKey: UnansweredPress.key) as? Date }, save: { date in
        // Nil removes it.
        UserDefaults.standard.set(date, forKey: UnansweredPress.key)
    })
    private static let key = "sos.unansweredPress"
}

/// What the menu knows about the child's SOS. The daemon owns the SOS; this asks it and repeats the answer.
@MainActor
public final class SosModel: ObservableObject {
    public enum Question: CaseIterable, Sendable { case press, cancel, status, close }

    @Published public private(set) var status = SosStatus.idle
    /// The child stopped the last countdown.
    @Published public private(set) var wasCancelled = false

    /// Set until the daemon answers a press, or the child cancels or closes it. The daemon knows nothing about this
    /// press, so its "idle" must not wipe it from the screen.
    @Published private var unanswered: Date?
    /// The press is still being tried, so it can be taken back.
    public var canCancel: Bool { unanswered != nil && status.phase == .sending }

    /// A press is tried this long before the child reads that it wasn't sent.
    static let tryFor: TimeInterval = 20
    /// A menu that has just started takes up a press this young; an older one reads as not sent.
    static let takeUpFor: TimeInterval = 120

    /// Nil when the daemon does not answer.
    private let ask: (Question) async -> SosStatus?
    private let sleep: (TimeInterval) async throws -> Void
    private let store: UnansweredPress
    private let now: () -> Date
    /// Seconds that only go forward. The Mac's clock can be set in the middle of a try.
    private let uptime: () -> TimeInterval
    /// Raised by everything the child does, so an older answer that arrives late is not shown.
    private var turn = 0
    private var lastQuestion = Question.status
    private var watch: Task<Void, Never>?

    init(ask: @escaping (Question) async -> SosStatus?, store: UnansweredPress = .live,
         now: @escaping () -> Date = { Date() },
         uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                sleep: @escaping (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }) {
        self.ask = ask
        self.store = store
        self.now = now
        self.uptime = uptime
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

    /// When the menu starts: a press that the last menu couldn't hand over is tried again.
    public func start() async {
        guard let pressedAt = store.load() else { return await refresh() }
        unanswered = pressedAt
        // A date ahead means that the clock was set back. Such a press counts as fresh: better late than lost.
        guard now().timeIntervalSince(pressedAt) < Self.takeUpFor else {
            store.save(UnansweredPress.givenUp)
            status = SosStatus(.refused)
            return
        }
        await handOver()
    }

    public func press() async {
        wasCancelled = false
        keep(now())
        await handOver()
    }

    public func cancel() async {
        let wasUnanswered = unanswered != nil
        keep(nil)
        // Without an answer to either question there is no SOS that anybody knows of.
        if wasUnanswered { status = .idle }
        await put(.cancel)
        wasCancelled = status.phase == .idle
    }

    public func close() async {
        wasCancelled = false
        keep(nil)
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

    /// Asks until the daemon takes the press. To the daemon a repeated press is the same SOS.
    private func handOver() async {
        turn += 1
        lastQuestion = .press
        let mine = turn
        let start = uptime()
        while true {
            let answer = await ask(.press)
            guard mine == turn else {
                // The child cancelled while the daemon was taking the press.
                if answer != nil, lastQuestion == .cancel { await cancel() }
                return
            }
            if let answer {
                // A status asked before this answer is out of date.
                turn += 1
                keep(nil)
                status = answer
                return watchWhileOpen()
            }
            status = SosStatus(.sending)
            guard uptime() - start < Self.tryFor, (try? await sleep(1)) != nil else { break }
            guard mine == turn else { return }
        }
        // Nobody was told. Never leave that looking like a sent SOS. What the child reads stays true: the next menu shows
        // the same words and doesn't send this press on its own.
        store.save(UnansweredPress.givenUp)
        status = SosStatus(.refused)
    }

    private func keep(_ press: Date?) {
        unanswered = press
        store.save(press)
    }

    private func put(_ question: Question) async {
        turn += 1
        lastQuestion = question
        let mine = turn
        let answer = await ask(question)
        guard mine == turn else { return }
        show(answer, to: question)
        watchWhileOpen()
    }

    private func show(_ answer: SosStatus?, to question: Question) {
        if unanswered != nil { return }
        guard let answer else {
            switch question {
            case .close:
                if [.sent, .refused, .expired].contains(status.phase) { status = .idle }
            case .cancel, .status, .press:
                // The daemon has the SOS on disk and goes on when launchd has started it again.
                if [.counting, .sending].contains(status.phase) { status = SosStatus(.waiting) }
            }
            return
        }
        status = answer
    }

    /// Asks again while the SOS is on its way, so the menu's icon and words follow also when the menu is closed.
    private func watchWhileOpen() {
        watch?.cancel()
        // `handOver` asks already.
        guard unanswered == nil else { return }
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
