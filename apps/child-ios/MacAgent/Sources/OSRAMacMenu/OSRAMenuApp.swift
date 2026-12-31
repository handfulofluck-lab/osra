import OSRAMacMenuLink
import SwiftUI

/// The OSRA menu in the Mac's menu bar (roadmap 5.9, step (iv)). It holds the SOS (#2032) and covers the child's
/// screen when the parent locks the Mac or at bedtime, says why an app was closed, tells the daemon which program is in
/// front, and pairs a Mac that belongs to no family (#628). The app that carries the filter starts it when it is opened without a command (`Host/main.swift`).
public struct OSRAMenuApp: App {
    @StateObject private var sos: SosModel
    @StateObject private var pairing: PairingModel
    private let text = MenuText()

    public init() {
        let daemon = DaemonLink()
        let words = text
        let model = SosModel(ask: { await daemon.ask($0) })
        _sos = StateObject(wrappedValue: model)
        // An SOS from before a restart must show in the menu bar without the menu being opened.
        Task { @MainActor in await model.start() }
        let pair = PairingModel(ask: { await daemon.pairing() }, pair: { await daemon.pair(code: $0, childUser: $1) })
        _pairing = StateObject(wrappedValue: pair)
        Task { @MainActor in
            await pair.firstAnswer()
            if pair.isNeeded { PairingWindow.shared.open(pair, text: words) }
            await pair.follow(while: { true }, nap: { try? await Task.sleep(nanoseconds: 2_000_000_000) })
        }
        let screen = ScreenModel(cover: ScreenCover(sos: model, text: text)) { await daemon.screen(showing: $0) }
        Task { @MainActor in await screen.run() }
        let closed = ClosedAppModel(show: ClosedAppWindow(text: text).show, ask: { await daemon.closedApp(after: $0) })
        Task { @MainActor in await closed.run() }
        Task { @MainActor in
            await MenuDoor.leaveWhenClosed(ask: { await daemon.isOtherAccount() },
                                           isSosOpen: {
                                               await model.refresh()
                                               return model.status.phase != .idle || PairingWindow.shared.isOpen
                                           })
        }
        Task { @MainActor in await FrontApp.run { await daemon.inFront(pid: $0) } }
    }

    public var body: some Scene {
        MenuBarExtra {
            MenuPanel(status: sos.status, wasCancelled: sos.wasCancelled, canCancel: sos.canCancel,
                      isNeeded: pairing.isNeeded, isNobodys: pairing.isNobodys, text: text,
                      pair: { PairingWindow.shared.open(pairing, text: text) }, act: { sos.act($0) })
            .environment(\.colorScheme, .dark)
            .onAppear {
                Task { await sos.refresh() }
                Task { await pairing.refresh() }
            }
        } label: {
            Image(systemName: MenuIcon.name(for: sos.status.phase))
                .accessibilityLabel(text.line("menu_name") ?? "")
        }
        .menuBarExtraStyle(.window)
    }
}

/// What the open menu shows: the SOS, and on a Mac without a family the way to pair it.
struct MenuPanel: View {
    let status: SosStatus
    let wasCancelled: Bool
    var canCancel = false
    let isNeeded: Bool
    let isNobodys: Bool
    let text: MenuText
    let pair: () -> Void
    let act: (SosModel.Question) -> Void

    /// On a Mac that surely belongs to no family nobody would get the SOS, so advice takes its place (UI/UX Bureau,
    /// Ahmed, 31 Dec). In every doubt, with an SOS under way, or without the advice in this language, the SOS stays.
    var advice: String? { isNobodys && status.phase == .idle ? text.line("pair_first_advice") : nil }

    var body: some View {
        VStack(spacing: 0) {
            if let advice {
                VStack(spacing: 16) {
                    Button(action: pair) { OutlinedLabel(text: text.line("pair_button") ?? "") }
                        .buttonStyle(.plain)
                    Text(advice)
                        .font(.system(size: 13))
                        .foregroundStyle(SosPanel.muted)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(24)
                .frame(width: 320)
                .environment(\.layoutDirection, text.isRightToLeft ? .rightToLeft : .leftToRight)
            } else {
                SosPanel(status: status, wasCancelled: wasCancelled, canCancel: canCancel, text: text, act: act)
                if isNeeded {
                    Button(text.line("pair_button") ?? "", action: pair)
                        .padding(.bottom, 24)
                }
            }
        }
        .background(SosPanel.background)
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
