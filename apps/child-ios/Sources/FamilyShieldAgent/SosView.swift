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
        case .idle, .sending, .queued, .failed: return nil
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

/// The row on the home screen: calm, never red (Karim, 26 Nov, for the same row on Android).
struct SosHomeSection: View {
    @ObservedObject var sos: SosController
    let open: () -> Void

    var body: some View {
        Section {
            Button(action: open) {
                Text(L10n.tr("sos_button"))
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .foregroundStyle(.primary)
            .accessibilityIdentifier(A11yID.sosOpen)
            // The separator follows the row's text, so a centred label would start it in the middle.
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            if let line = SosText.home(sos.homePhase) {
                Text(line)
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
    private static let red = Color(red: 0xD3 / 255, green: 0x2F / 255, blue: 0x2F / 255)

    var body: some View {
        GeometryReader { screen in
            ScrollView {
                VStack(spacing: 24) {
                    Text(SosText.title(sos.phase))
                        .font(.title.bold())
                        .foregroundStyle(isResult ? Self.result : .white)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier(A11yID.sosTitle)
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

    private var isResult: Bool {
        switch sos.phase {
        case .sending, .queued, .delivered, .failed: return true
        case .idle, .counting, .cancelled: return false
        }
    }

    @ViewBuilder private var actions: some View {
        switch sos.phase {
        case .counting:
            Button { sos.cancel() } label: { plain(L10n.tr("sos_cancel")) }
                .accessibilityIdentifier(A11yID.sosCancel)
        case .idle, .cancelled:
            Button { sos.start() } label: {
                Text(L10n.tr("sos_button"))
                    .font(.largeTitle.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 40)
                    .padding(.vertical, 16)
                    .background(Self.red, in: Capsule())
            }
            .accessibilityIdentifier(A11yID.sosStart)
            closeButton
        case .failed:
            Button { sos.retry() } label: { plain(L10n.tr("sos_retry")) }
                .accessibilityIdentifier(A11yID.sosRetry)
            closeButton
        case .sending, .queued, .delivered:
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
