import OSRAMacMenuLink
import SwiftUI

/// The OSRA menu in the Mac's menu bar (roadmap 5.9, step (iv)). It holds the SOS (#2032) and covers the child's
/// screen when the parent locks the Mac or at bedtime, says why an app was closed, and tells the daemon which program is
/// in front (#628). The app that carries the filter starts it when it is opened without a command (`Host/main.swift`).
public struct OSRAMenuApp: App {
    @StateObject private var sos: SosModel
    private let text = MenuText()

    public init() {
        let daemon = DaemonLink()
        let model = SosModel(ask: { await daemon.ask($0) })
        _sos = StateObject(wrappedValue: model)
        // An SOS from before a restart must show in the menu bar without the menu being opened.
        Task { @MainActor in await model.refresh() }
        let screen = ScreenModel(cover: ScreenCover(sos: model, text: text)) { await daemon.screen(showing: $0) }
        Task { @MainActor in await screen.run() }
        let closed = ClosedAppModel(show: ClosedAppWindow(text: text).show, ask: { await daemon.closedApp(after: $0) })
        Task { @MainActor in await closed.run() }
        Task { @MainActor in
            await MenuDoor.leaveWhenClosed(ask: { await daemon.isOtherAccount() },
                                           isSosOpen: { await model.refresh(); return model.status.phase != .idle })
        }
        Task { @MainActor in await FrontApp.run { await daemon.inFront(pid: $0) } }
    }

    public var body: some Scene {
        MenuBarExtra {
            SosPanel(status: sos.status, wasCancelled: sos.wasCancelled, text: text) { sos.act($0) }
                .onAppear { Task { await sos.refresh() } }
        } label: {
            Image(systemName: MenuIcon.name(for: sos.status.phase))
                .accessibilityLabel(text.line("menu_name") ?? "")
        }
        .menuBarExtraStyle(.window)
    }
}

/// The menu bar tells the child, with the menu closed, that an SOS has not got through.
enum MenuIcon {
    static func name(for phase: SosStatus.Phase) -> String {
        switch phase {
        case .idle, .sent: return "sos.circle"
        case .counting, .sending: return "sos.circle.fill"
        case .waiting, .refused, .expired: return "exclamationmark.triangle.fill"
        }
    }
}
