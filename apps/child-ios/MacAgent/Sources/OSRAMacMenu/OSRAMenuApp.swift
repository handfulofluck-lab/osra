import OSRAMacMenuLink
import SwiftUI

/// The OSRA menu in the Mac's menu bar (roadmap 5.9, step (iv); #2032). For now it holds the SOS. The app that
/// carries the filter starts it when it is opened without a command (`Host/main.swift`).
public struct OSRAMenuApp: App {
    @StateObject private var sos: SosModel
    private let text = MenuText()

    public init() {
        let daemon = DaemonLink()
        let model = SosModel(ask: { await daemon.ask($0) })
        _sos = StateObject(wrappedValue: model)
        // An SOS from before a restart must show in the menu bar without the menu being opened.
        Task { @MainActor in await model.refresh() }
    }

    public var body: some Scene {
        MenuBarExtra {
            SosPanel(status: sos.status, wasCancelled: sos.wasCancelled, text: text) { question in
                Task {
                    switch question {
                    case .press: await sos.press()
                    case .cancel: await sos.cancel()
                    case .close: await sos.close()
                    case .status: await sos.refresh()
                    }
                }
            }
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
