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

/// A small window in the middle of the screen that goes away by itself and never takes the keyboard.
@MainActor
final class ClosedAppWindow {
    static let time: TimeInterval = 10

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
        next.center()
        next.orderFrontRegardless()
        panel = next
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.time) { [weak next] in next?.orderOut(nil) }
        AccessibilityNotification.Announcement("\(app.name). \(text.reason(app))").post()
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
