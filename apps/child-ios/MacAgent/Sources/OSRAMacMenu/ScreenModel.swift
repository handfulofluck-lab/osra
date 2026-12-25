import Foundation
import OSRAMacMenuLink

/// Covers and uncovers the screen. The app's is `ScreenCover`; the tests have their own.
@MainActor
public protocol ScreenCovering: AnyObject {
    /// What is on the screen, read from the windows.
    var showing: ScreenNotice.Reason { get }
    func show(_ notice: ScreenNotice)
    func hide()
}

/// Keeps the child's screen as the daemon wants it.
@MainActor
public final class ScreenModel {
    static let gap: TimeInterval = 2
    /// The daemon is started again within seconds when it ends. One that is silent this long is broken, and a child
    /// must not be shut out of the Mac by that.
    static let patience: TimeInterval = 10 * 60

    private let ask: (ScreenNotice.Reason) async -> ScreenNotice?
    private let cover: ScreenCovering
    private let now: () -> Date
    private var lastHeard: Date

    public init(cover: ScreenCovering, now: @escaping () -> Date = { Date() },
                ask: @escaping (ScreenNotice.Reason) async -> ScreenNotice?) {
        self.cover = cover
        self.now = now
        self.ask = ask
        lastHeard = now()
    }

    public func run() async {
        while !Task.isCancelled {
            // Something changed: tell the daemon at once, the parent is waiting for that answer.
            if await step() { _ = await step() }
            try? await Task.sleep(nanoseconds: UInt64(Self.gap * 1_000_000_000))
        }
    }

    /// One question and what follows from the answer. True when the screen changed.
    func step() async -> Bool {
        let before = cover.showing
        guard let notice = await ask(before) else {
            if now().timeIntervalSince(lastHeard) > Self.patience { cover.hide() }
            return cover.showing != before
        }
        lastHeard = now()
        // Also when it is covered already: a display may have been added, or another app may have come forward.
        if notice.reason == .open { cover.hide() } else { cover.show(notice) }
        return cover.showing != before
    }
}
