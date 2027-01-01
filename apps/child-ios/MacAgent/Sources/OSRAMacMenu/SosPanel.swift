import AppKit
import OSRAMacMenuLink
import SwiftUI

/// The SOS in the OSRA menu: the iPhone's states, words and colours (`SosView.swift`, #2030).
struct SosPanel: View {
    let status: SosStatus
    let wasCancelled: Bool
    /// The daemon hasn't taken the SOS yet.
    var canCancel = false
    let text: MenuText
    /// 1 in the menu; more on the lock screen, which is read from an arm's length.
    var scale: CGFloat = 1
    let act: (SosModel.Question) -> Void

    static let background = Color(red: 0x13 / 255, green: 0x13 / 255, blue: 0x18 / 255)
    static let muted = Color(red: 0xAE / 255, green: 0xB0 / 255, blue: 0xB8 / 255)
    private static let failed = Color(red: 0xEF / 255, green: 0x9A / 255, blue: 0x9A / 255)
    private static let sent = Color(red: 0xA5 / 255, green: 0xD6 / 255, blue: 0xA7 / 255)
    private static let red = Color(red: 0xD3 / 255, green: 0x2F / 255, blue: 0x2F / 255)

    var body: some View {
        VStack(spacing: 16) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 28 * scale))
                    .foregroundStyle(titleColor)
                    .accessibilityHidden(true) // the title says it
            }
            Text(text.title(status))
                .font(.system(size: 17 * scale, weight: .bold))
                .foregroundStyle(titleColor)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let detail {
                Text(detail)
                    .font(.system(size: 13 * scale))
                    .foregroundStyle(Self.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            buttons
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(width: 320 * scale)
        .background(Self.background)
        .environment(\.layoutDirection, text.isRightToLeft ? .rightToLeft : .leftToRight)
        .onChange(of: status) { _, new in announce(new) }
    }

    private var detail: String? {
        status.phase == .idle && wasCancelled ? text.line("sos_cancelled") : text.detail(status)
    }

    /// A sent alert and one that failed differ by more than their colour (UI/UX Bureau, 23 Dec).
    private var icon: String? {
        switch status.phase {
        case .idle, .counting: return nil
        case .sending: return "paperplane"
        case .waiting: return "clock"
        case .sent: return "checkmark.circle.fill"
        case .refused, .expired: return "exclamationmark.triangle.fill"
        }
    }

    private var titleColor: Color {
        switch status.phase {
        case .refused, .expired: return Self.failed
        case .sent: return Self.sent
        case .idle, .counting, .sending, .waiting: return .white
        }
    }

    @ViewBuilder private var buttons: some View {
        switch status.phase {
        case .idle:
            // Calm words before anything is pressed, as on the phone; red only when an alert has not got through.
            plain("sos_send_row", .press)
        case .counting:
            cancelButton
        case .sending:
            if canCancel { cancelButton }
        case .waiting:
            // After a minute a new press is a second alert; before that it changes nothing (#2032).
            sosButton
        case .sent:
            plain("sos_close", .close)
        case .refused, .expired:
            sosButton
            plain("sos_close", .close)
        }
    }

    private var cancelButton: some View {
        Button {
            if CancelKeys.allow(NSApp?.currentEvent) { act(.cancel) }
        } label: { plainLabel("sos_cancel") }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .focusable(false) // never preselected; VoiceOver still reaches it
    }

    private var sosButton: some View {
        Button { act(.press) } label: {
            Text(text.line("sos_button") ?? "")
                .font(.system(size: 22 * scale, weight: .bold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 56 * scale)
                .background(Self.red, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func plain(_ key: String, _ question: SosModel.Question) -> some View {
        Button { act(question) } label: { plainLabel(key) }
            .buttonStyle(.plain)
    }

    private func plainLabel(_ key: String) -> some View { OutlinedLabel(text: text.line(key) ?? "", scale: scale) }

    /// VoiceOver hears each new state, but not every second of the countdown.
    private func announce(_ status: SosStatus) {
        if status.phase == .counting, status.secondsLeft != 5 { return }
        AccessibilityNotification.Announcement(text.title(status)).post()
    }
}

/// A calm button: an outline and no fill (UI/UX Bureau, 25 and 31 Dec).
struct OutlinedLabel: View {
    let text: String
    var scale: CGFloat = 1

    var body: some View {
        Text(text)
            .font(.system(size: 15 * scale, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 48 * scale)
            // Not a stroked `Capsule`: it was drawn with a thin upright line at both ends.
            .overlay {
                RoundedRectangle(cornerRadius: 24 * scale, style: .circular).inset(by: 0.5)
                    .stroke(.white.opacity(0.7), lineWidth: 1)
            }
            .contentShape(Capsule())
    }
}

/// A frightened child hits keys. Escape cancels an SOS; Return and Space, the keys that press a selected button, never
/// do, whatever macOS has selected (lead, UI/UX Bureau, 24 Dec).
enum CancelKeys {
    private static let `return`: UInt16 = 36
    private static let space: UInt16 = 49
    private static let enter: UInt16 = 76

    static func allow(_ event: NSEvent?) -> Bool {
        guard let event, event.type == .keyDown || event.type == .keyUp else { return true }
        return ![`return`, space, enter].contains(event.keyCode)
    }
}
