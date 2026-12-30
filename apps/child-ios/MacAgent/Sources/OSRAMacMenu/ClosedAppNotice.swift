import AppKit
import OSRAMacMenuLink
import SwiftUI

/// Tells the child once for each app why it was closed.
@MainActor
final class ClosedAppModel {
    private let show: (ClosedApp) -> Void
    private let quit: (pid_t) -> Void
    /// The app after that number.
    private let ask: (Int) async -> ClosedApp?
    /// Nil until the first answer: an app closed before the menu started is old news.
    private var lastShown: Int?

    init(show: @escaping (ClosedApp) -> Void,
         quit: @escaping (pid_t) -> Void = { NSRunningApplication(processIdentifier: $0)?.terminate() },
         ask: @escaping (Int) async -> ClosedApp?) {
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
        // A routine can close several apps at once, and each of them may hold unsaved work.
        while let app = await ask(lastShown ?? -1), app.number != lastShown {
            let isNews = lastShown != nil && app.number > 0
            lastShown = app.number
            guard isNews else { continue }
            // An app that was open already gets the chance to save; the daemon ends it a little later.
            quit(app.pid)
            show(app)
        }
    }
}

/// A small window for each app, which goes away by itself and never takes the keyboard. It is at the top of the screen,
/// because the app asks "Save?" in the middle; up to three stand side by side. The screen is the one the child works on.
@MainActor
final class ClosedAppWindow {
    static let time: TimeInterval = 10
    /// Also for an app that never closes.
    static let longest: TimeInterval = 40

    private let text: MenuText
    private var panels: [Int: (name: String, panel: NSPanel)] = [:]

    init(text: MenuText) { self.text = text }

    func show(_ app: ClosedApp) {
        let place = Self.place(for: app.name, showing: panels.filter { $0.value.panel.isVisible }.mapValues { $0.name })
        panels[place]?.panel.orderOut(nil)
        let next = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        next.level = .floating
        next.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        next.backgroundColor = .clear
        next.isOpaque = false
        next.contentView = NSHostingView(rootView: ClosedAppPanel(app: app, text: text) { [weak next] in next?.orderOut(nil) })
        next.setContentSize(next.contentView?.fittingSize ?? .zero)
        if let area = NSScreen.main?.visibleFrame { next.setFrameOrigin(Self.origin(of: next.frame.size, in: area, place: place)) }
        next.orderFrontRegardless()
        panels[place] = (app.name, next)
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

    /// 0 is the middle, 1 right of it, 2 left of it. An app that is opened again and again keeps its place.
    static func place(for name: String, showing: [Int: String]) -> Int {
        showing.first { $0.value == name }?.key ?? (0..<3).first { showing[$0] == nil } ?? 0
    }

    /// A little below the menu bar, which `area` leaves out.
    static func origin(of size: NSSize, in area: NSRect, place: Int = 0) -> NSPoint {
        let aside: CGFloat = [0, 1, -1][place] * (size.width + 12)
        return NSPoint(x: area.midX - size.width / 2 + aside, y: area.maxY - 12 - size.height)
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
            Button(text.line("ring_alert_ok") ?? "", action: close)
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
