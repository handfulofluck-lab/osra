import SwiftUI

/// The words of each state, from the string files only. "Alert sent" means our server has it, nothing more.
enum SosText {
    static func title(_ phase: SosController.Phase) -> String {
        switch phase {
        case .idle, .cancelled: return L10n.tr("sos_need_help")
        // The seconds go in as text: iOS would draw a number in Arabic digits, and OSRA uses 0 to 9 everywhere.
        case .counting(let left): return L10n.tr("sos_sending", String(left))
        case .sending: return L10n.tr("sos_sending_title")
        case .queued: return L10n.tr("sos_queued_title")
        case .delivered: return L10n.tr("sos_sent_title")
        case .failed: return L10n.tr("sos_failed_title")
        }
    }

    static func detail(_ phase: SosController.Phase) -> String? {
        switch phase {
        case .counting: return L10n.tr("sos_stay_calm")
        case .cancelled: return L10n.tr("sos_cancelled")
        case .delivered: return L10n.tr("sos_sent_body")
        case .queued: return L10n.tr("sos_queued_body")
        case .failed: return L10n.tr("sos_failed_body")
        case .idle, .sending: return nil
        }
    }

    /// A sent alert and one that failed must differ by more than their colour (UI/UX Bureau, 23 Dec).
    static func icon(_ phase: SosController.Phase) -> String? {
        switch phase {
        case .idle, .counting, .cancelled: return nil
        case .sending: return "paperplane"
        case .queued: return "clock"
        case .delivered: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    /// The line under the button on the home screen; nil when there is nothing to report.
    static func home(_ phase: SosController.Phase) -> String? {
        switch phase {
        case .sending, .queued, .delivered, .failed: return title(phase)
        case .idle, .counting, .cancelled: return nil
        }
    }
}

#if os(iOS)
import UIKit

/// An outline and an icon make a home row look like a button without a strong colour.
struct HomeButtonLabel: View {
    let text: String
    let icon: String

    var body: some View {
        Label(text, systemImage: icon)
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 44)
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary, lineWidth: 1.5))
            .contentShape(Rectangle())
    }
}

/// The row on the home screen: calm, never red (Karim, 26 Nov, for the same row on Android).
struct SosHomeSection: View {
    @ObservedObject var sos: SosController
    let open: () -> Void

    var body: some View {
        Section {
            Button(action: open) {
                HomeButtonLabel(text: L10n.tr("sos_button"), icon: "light.beacon.max")
            }
            .foregroundStyle(.primary)
            .accessibilityIdentifier(A11yID.sosOpen)
            // The separator follows the row's text, so a centred label would start it in the middle.
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            if let line = SosText.home(sos.homePhase) {
                Label(line, systemImage: SosText.icon(sos.homePhase) ?? "clock")
                    .foregroundStyle(.primary)
                    .accessibilityIdentifier(A11yID.sosHomeStatus)
            }
        } header: {
            Text(L10n.tr("sos_need_help"))
        }
    }
}

/// The full-screen SOS, with Android's states, words and colours (`SosActivity.kt`).
struct SosView: View {
    @ObservedObject var sos: SosController
    let onClose: () -> Void

    private static let background = Color(red: 0x13 / 255, green: 0x13 / 255, blue: 0x18 / 255)
    private static let muted = Color(red: 0xAE / 255, green: 0xB0 / 255, blue: 0xB8 / 255)
    private static let result = Color(red: 0xEF / 255, green: 0x9A / 255, blue: 0x9A / 255)
    private static let sent = Color(red: 0xA5 / 255, green: 0xD6 / 255, blue: 0xA7 / 255)
    private static let red = Color(red: 0xD3 / 255, green: 0x2F / 255, blue: 0x2F / 255)

    var body: some View {
        GeometryReader { screen in
            ScrollView {
                VStack(spacing: 24) {
                    if let icon = SosText.icon(sos.phase) {
                        Image(systemName: icon)
                            .font(.largeTitle)
                            .foregroundStyle(titleColor)
                            .accessibilityHidden(true) // the title says it
                    }
                    Text(SosText.title(sos.phase))
                        .font(.title.bold())
                        .foregroundStyle(titleColor)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier(A11yID.sosTitle)
                    // Above the text, so a child sees it without scrolling at every text size (UI/UX Bureau, 31 Dec 2026).
                    if sos.phase == .failed {
                        Button { sos.retry() } label: { redButton(L10n.tr("sos_retry"), font: .title) }
                            .accessibilityIdentifier(A11yID.sosRetry)
                    }
                    if let detail = SosText.detail(sos.phase) {
                        Text(detail)
                            .foregroundStyle(Self.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    actions
                }
                .multilineTextAlignment(.center)
                .padding(32)
                .frame(maxWidth: .infinity, minHeight: screen.size.height)
            }
        }
        .background(Self.background.ignoresSafeArea())
        .onChange(of: sos.phase) { phase in announce(phase) }
    }

    /// Only a failure has the warning colour.
    private var titleColor: Color {
        switch sos.phase {
        case .failed: return Self.result
        case .delivered: return Self.sent
        case .idle, .counting, .cancelled, .sending, .queued: return .white
        }
    }

    @ViewBuilder private var actions: some View {
        switch sos.phase {
        case .counting:
            Button { sos.cancel() } label: {
                Text(L10n.tr("sos_cancel"))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Self.background)
                    .padding(8)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(.white, in: Capsule())
                    .contentShape(Capsule())
            }
                .accessibilityIdentifier(A11yID.sosCancel)
        case .idle, .cancelled:
            Button { sos.start() } label: { redButton(L10n.tr("sos_button"), font: .largeTitle) }
                .accessibilityIdentifier(A11yID.sosStart)
            closeButton
        case .sending, .queued, .delivered, .failed:
            closeButton
        }
    }

    private var closeButton: some View {
        Button {
            sos.close()
            onClose()
        } label: { plain(L10n.tr("sos_close")) }
        .accessibilityIdentifier(A11yID.sosClose)
    }

    private func redButton(_ text: String, font: Font) -> some View {
        Text(text)
            .font(font.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, 40)
            .padding(.vertical, 16)
            .background(Self.red, in: Capsule())
    }

    private func plain(_ text: String) -> some View {
        Text(text)
            .font(.title3.weight(.semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 52)
            .contentShape(Rectangle())
    }

    /// VoiceOver hears each new state, but not every second of the countdown.
    private func announce(_ phase: SosController.Phase) {
        if case .counting(let left) = phase, left != SosDeliveryPolicy.countdownSeconds { return }
        UIAccessibility.post(notification: .announcement, argument: SosText.title(phase))
    }
}
#endif
