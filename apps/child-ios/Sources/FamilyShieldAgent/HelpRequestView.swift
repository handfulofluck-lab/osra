import SwiftUI

/// The words of each problem, and the date of a sent message, from the string files only.
enum HelpText {
    static func problem(_ problem: HelpRequestController.Problem) -> String {
        switch problem {
        case .notSent: return L10n.tr("help_not_sent")
        case .recipientsChanged: return L10n.tr("help_changed")
        case .tooMany: return L10n.tr("help_too_many")
        case .refused: return L10n.tr("help_refused")
        case .notDeleted: return L10n.tr("help_not_deleted")
        }
    }

    /// "Dec 23, 2026 17:22" as in the Parent app: the month as a word, 24 hours and digits 0 to 9. Only the language
    /// of the phone counts: its region, calendar and 12-hour setting could turn it into "12/23/26, 5:22 PM".
    static func date(_ date: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let language = locale.identifier.split(whereSeparator: { "_-@".contains($0) }).first ?? "en"
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "\(language)@numbers=latn")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate("yMMMd")
        return "\(formatter.string(from: date)) \(ShieldText.clockTime(date, timeZone: timeZone))"
    }
}

#if os(iOS)
import UIKit

/// The row on the home screen, below SOS. It is not there at all until the server has said that the feature is on.
struct HelpHomeSection: View {
    @ObservedObject var help: HelpRequestController
    let open: () -> Void

    var body: some View {
        if help.isOffered {
            Section {
                Button(action: open) {
                    HomeButtonLabel(text: L10n.tr("help_title"), icon: "bubble.left")
                }
                .foregroundStyle(.primary)
                .accessibilityIdentifier(A11yID.helpOpen)
            }
        }
    }
}

/// The colour is on the icon only: green or red words are too pale to read on white.
private struct HelpStatusLabel: View {
    let text: String
    let icon: String
    let color: Color

    var body: some View {
        Label {
            Text(text).foregroundStyle(.primary)
        } icon: {
            Image(systemName: icon).foregroundStyle(color)
        }
    }
}

/// Write, then check, then send. The second screen shows exactly what goes out and to whom.
struct HelpRequestView: View {
    @ObservedObject var help: HelpRequestController
    @ObservedObject var sos: SosController
    let onClose: () -> Void
    @State private var checking: Bool
    @State private var showSos = false

    /// `checking` opens on the second step, for the pictures only.
    init(help: HelpRequestController, sos: SosController, checking: Bool = false, onClose: @escaping () -> Void) {
        self.help = help
        self.sos = sos
        self.onClose = onClose
        _checking = State(initialValue: checking)
    }

    var body: some View {
        NavigationStack {
            Form {
                notAnEmergency
                switch help.phase {
                case .loading:
                    ProgressView().frame(maxWidth: .infinity)
                case .unavailable:
                    unavailable
                case .writing, .sending:
                    if checking { check } else { write }
                case .sent:
                    sent
                }
                if !checking { earlier }
            }
            .navigationTitle(checking && help.phase != .sent ? L10n.tr("help_check") : L10n.tr("help_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("sos_close")) {
                        help.close()
                        onClose()
                    }
                    .disabled(help.phase == .sending)
                    .accessibilityIdentifier(A11yID.helpClose)
                }
            }
        }
        .interactiveDismissDisabled(help.phase == .sending)
        .task { await help.refresh() }
        .alert(L10n.tr("help_take_back_note"), isPresented: Binding(
            get: { help.askingToTakeBack != nil }, set: { if !$0 { help.keepMessage() } }
        ), presenting: help.askingToTakeBack) { sent in
            Button(L10n.tr("help_take_back"), role: .destructive) { Task { await help.takeBack(sent) } }
                .accessibilityIdentifier(A11yID.helpTakeBackConfirm)
            Button(L10n.tr("sos_cancel"), role: .cancel) {}
                .accessibilityIdentifier(A11yID.helpTakeBackCancel)
        }
        .fullScreenCover(isPresented: $showSos) {
            SosView(sos: sos) { showSos = false }
        }
        .onChange(of: help.phase) { phase in
            if phase == .sent {
                checking = false
                UIAccessibility.post(notification: .announcement, argument: L10n.tr("help_sent"))
            }
        }
        .onChange(of: help.problem) { problem in
            if let problem { UIAccessibility.post(notification: .announcement, argument: HelpText.problem(problem)) }
        }
    }

    private var notAnEmergency: some View {
        Section {
            Text(L10n.tr("help_not_emergency"))
            Button {
                sos.start()
                showSos = true
            } label: {
                HomeButtonLabel(text: L10n.tr("sos_button"), icon: "light.beacon.max")
            }
            .foregroundStyle(.primary)
            .accessibilityIdentifier(A11yID.helpSos)
        }
    }

    private var readers: some View {
        Section {
            ForEach(Array(help.names.enumerated()), id: \.offset) { _, name in
                Text(name)
            }
        } header: {
            Text(L10n.tr("help_readers"))
        } footer: {
            Text(L10n.tr("help_about_reader"))
        }
    }

    @ViewBuilder private var write: some View {
        readers
        Section {
            TextEditor(text: $help.message)
                .frame(minHeight: 140)
                .accessibilityLabel(L10n.tr("help_message"))
                .accessibilityIdentifier(A11yID.helpMessage)
        } header: {
            Text(L10n.tr("help_message"))
        } footer: {
            Text(verbatim: "\(help.length) / \(help.maxLength)")
                .foregroundStyle(help.length > help.maxLength ? Color.red : Color.secondary)
                .environment(\.layoutDirection, .leftToRight)
        }
        Section {
            Button(L10n.tr("help_next")) { checking = true }
                .frame(maxWidth: .infinity, minHeight: 44)
                .disabled(!help.canSend)
                .accessibilityIdentifier(A11yID.helpNext)
        }
        problem
    }

    @ViewBuilder private var check: some View {
        Section(header: Text(L10n.tr("help_message"))) {
            Text(verbatim: HelpRequestPolicy.trimmed(help.message))
        }
        readers
        problem
        Section {
            Button(help.phase == .sending ? L10n.tr("help_sending") : L10n.tr("help_send")) {
                Task { await help.send() }
            }
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 44)
            .disabled(!help.canSend)
            .accessibilityIdentifier(A11yID.helpSend)
            .listRowSeparator(.hidden)
            Button(L10n.tr("help_change")) { checking = false }
                .frame(maxWidth: .infinity, minHeight: 44)
                .disabled(help.phase == .sending)
                .accessibilityIdentifier(A11yID.helpChange)
                .listRowSeparator(.hidden)
        }
    }

    private var sent: some View {
        Section {
            HelpStatusLabel(text: L10n.tr("help_sent"), icon: "checkmark.circle.fill", color: .green)
                .accessibilityIdentifier(A11yID.helpSent)
            Text(L10n.tr("help_sent_body"))
        }
    }

    @ViewBuilder private var unavailable: some View {
        Section {
            Text(L10n.tr("help_unavailable"))
            Button(L10n.tr("sos_retry")) { Task { await help.refresh() } }
                .accessibilityIdentifier(A11yID.helpRetry)
        }
        problem
    }

    @ViewBuilder private var problem: some View {
        if let problem = help.problem, problem != .notDeleted {
            Section { problemLabel(problem) }
        }
    }

    private func problemLabel(_ problem: HelpRequestController.Problem) -> some View {
        HelpStatusLabel(text: HelpText.problem(problem), icon: "exclamationmark.triangle.fill", color: .red)
            .accessibilityIdentifier(A11yID.helpProblem)
    }

    @ViewBuilder private var earlier: some View {
        if !help.sentMessages.isEmpty {
            Section {
                // Beside the buttons that failed, on every step that shows them.
                if help.problem == .notDeleted { problemLabel(.notDeleted) }
                ForEach(help.sentMessages) { sent in
                    HStack {
                        Text(HelpText.date(sent.sentAt))
                        Spacer()
                        Button(L10n.tr("help_take_back"), role: .destructive) { help.askToTakeBack(sent) }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier(A11yID.helpTakeBack)
                    }
                }
            } header: {
                Text(L10n.tr("help_earlier"))
            } footer: {
                Text(L10n.tr("help_take_back_note"))
            }
        }
    }
}
#endif
