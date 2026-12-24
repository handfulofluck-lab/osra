import AppKit
import OSRAMacMenuLink
import SwiftUI

/// Tells the child once why an app was closed.
@MainActor
final class ClosedAppModel {
    private let show: (ClosedApp) -> Void
    private let quit: (pid_t) -> Void
    private let ask: () async -> ClosedApp?
    /// Nil until the first answer: an app closed before the menu started is old news.
    private var lastShown: Int?

    init(show: @escaping (ClosedApp) -> Void,
         quit: @escaping (pid_t) -> Void = { NSRunningApplication(processIdentifier: $0)?.terminate() },
         ask: @escaping () async -> ClosedApp?) {
        self.show = show
        self.quit = quit
        self.ask = ask
    }

    func run() async {
        while !Task.isCancelled {
            await step()
            try? await Task.sleep(nanoseconds: UInt64(ScreenModel.gap * 1_000_000_000))
        }
    }

    func step() async {
        guard let app = await ask() else { return }
        let before = lastShown
        lastShown = app.number
        guard app.number > 0, let before, app.number != before else { return }
        // An app that was open already gets the chance to save; the daemon ends it a little later.
        quit(app.pid)
        show(app)
    }
}

/// A small window that goes away by itself and never takes the keyboard. It is at the top of the screen, because the app
/// asks "Save?" in the middle.
@MainActor
final class ClosedAppWindow {
    static let time: TimeInterval = 10
    /// Also for an app that never closes.
    static let longest: TimeInterval = 40

    private let text: MenuText
    private var panel: NSPanel?

    init(text: MenuText) { self.text = text }

    func show(_ app: ClosedApp) {
        panel?.orderOut(nil)
        let next = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        next.level = .floating
        next.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        next.backgroundColor = .clear
        next.isOpaque = false
        next.contentView = NSHostingView(rootView: ClosedAppPanel(app: app, text: text) { [weak next] in next?.orderOut(nil) })
        next.setContentSize(next.contentView?.fittingSize ?? .zero)
        if let area = NSScreen.main?.visibleFrame { next.setFrameOrigin(Self.origin(of: next.frame.size, in: area)) }
        next.orderFrontRegardless()
        panel = next
        Task { @MainActor [weak next] in
            let start = Date()
            while !Self.isOver(app, after: Date().timeIntervalSince(start), isRunning: Self.isRunning(app.pid)) {
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            next?.orderOut(nil)
        }
        let words = [app.name + ".", text.reason(app), text.saveNow(app)].compactMap { $0 }
        AccessibilityNotification.Announcement(words.joined(separator: " ")).post()
    }

    /// A little below the menu bar, which `area` leaves out.
    static func origin(of size: NSSize, in area: NSRect) -> NSPoint {
        NSPoint(x: area.midX - size.width / 2, y: area.maxY - 12 - size.height)
    }

    /// The words "closes in a few seconds" stay as long as they are true.
    static func isOver(_ app: ClosedApp, after age: TimeInterval, isRunning: Bool) -> Bool {
        age >= longest || (age >= time && !(app.wasOpen && isRunning))
    }

    private static func isRunning(_ pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid).map { !$0.isTerminated } ?? false
    }
}

struct ClosedAppPanel: View {
    let app: ClosedApp
    let text: MenuText
    let close: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 28))
                .accessibilityHidden(true) // the text says it
            Text(app.name)
                .font(.title2.bold())
                .lineLimit(2)
                .accessibilityAddTraits(.isHeader)
            Text(text.reason(app))
                .fixedSize(horizontal: false, vertical: true)
            if let saveNow = text.saveNow(app) {
                Text(saveNow)
                    .bold()
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(text.line("sos_close") ?? "", action: close)
                .padding(.top, 8)
        }
        .foregroundStyle(.white)
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(width: 320)
        .background(SosPanel.background, in: RoundedRectangle(cornerRadius: 16))
        .environment(\.layoutDirection, text.isRightToLeft ? .rightToLeft : .leftToRight)
        .environment(\.colorScheme, .dark)
    }
}
