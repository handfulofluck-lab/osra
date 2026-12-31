import AppKit
import OSRAMacMenuLink
import SwiftUI

/// The pairing window's side of the conversation with the daemon.
@MainActor
final class PairingModel: ObservableObject {
    @Published private(set) var state: PairingState?
    @Published var code = "" {
        didSet {
            // A wrong character or a seventh digit changes nothing, so a paste never becomes another code.
            let digits = PairingCode.digits(code) ?? oldValue
            if digits != code { code = digits }
        }
    }
    @Published var childUser: String?
    /// The Mac surely belongs to no family, by the daemon's last answer. No answer is no certainty.
    @Published private(set) var isNobodys = false

    private var isAsking = false
    private let ask: () async -> PairingState?
    private let pair: (String, String) async -> PairingState?

    init(ask: @escaping () async -> PairingState?, pair: @escaping (String, String) async -> PairingState?) {
        self.ask = ask
        self.pair = pair
    }

    var isNeeded: Bool { state?.phase == .notPaired }
    var isReady: Bool { isNeeded && code.count == PairingCode.length && childUser != nil }
    var childAccount: PairingState.Account? { state?.accounts.first { $0.name == childUser } }

    func refresh() async { take(await ask()) }

    func start() async {
        // Return in the code field can reach both the field and the button.
        guard isReady, !isAsking, let childUser else { return }
        isAsking = true
        defer { isAsking = false }
        take(await pair(code, childUser))
    }

    /// At login the daemon may start later than the menu.
    func firstAnswer(nap: () async -> Void = { try? await Task.sleep(nanoseconds: 1_000_000_000) }) async {
        await refresh()
        while state == nil, !Task.isCancelled {
            await nap()
            await refresh()
        }
    }

    /// Follows the daemon: the parent answers on the phone, and the SOS is back in the menu as soon as the Mac is paired.
    func follow(while isOpen: @MainActor () -> Bool,
                nap: () async -> Void = { try? await Task.sleep(nanoseconds: 1_000_000_000) }) async {
        while isOpen(), !Task.isCancelled {
            await refresh()
            await nap()
        }
    }

    /// No answer changes nothing: the daemon may be starting.
    private func take(_ next: PairingState?) {
        let free = next?.phase == .notPaired && next?.isCertain == true
        if free != isNobodys { isNobodys = free }
        guard let next, next != state else { return }
        // A code that was refused is used up.
        if state?.phase == .waiting, next.phase == .notPaired { code = "" }
        state = next
        if next.phase == .notPaired, childAccount == nil { childUser = next.likelyChild }
    }
}

/// One ordinary window. It opens by itself on a Mac that belongs to no family, and from the menu. A Mac with a family
/// never opens it, so it can't come up during a Lock or bedtime either.
@MainActor
final class PairingWindow {
    static let shared = PairingWindow()
    private var window: NSWindow?

    var isOpen: Bool { window?.isVisible ?? false }

    func open(_ model: PairingModel, text: MenuText) {
        guard model.isNeeded || isOpen else { return }
        if !isOpen {
            let next = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            next.isReleasedWhenClosed = false
            next.title = text.line("menu_name") ?? ""
            next.contentViewController = NSHostingController(rootView: PairingPanel(model: model, text: text) { [weak next] in
                next?.close()
            })
            next.center()
            window = next
            Task { await model.follow(while: { [weak self] in self?.isOpen ?? false }) }
        }
        // The app has no Dock icon, so nothing else brings its window to the front.
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct PairingPanel: View {
    @ObservedObject var model: PairingModel
    let text: MenuText
    /// 1 in the window; 2 for the Bureaus' picture with large text.
    var textScale: CGFloat = 1
    let close: () -> Void

    static let margin: CGFloat = 24
    static let codeSize: CGFloat = 15
    /// Wider with large text, so that the hint in the code field fits in every language.
    static func width(_ textScale: CGFloat) -> CGFloat { 420 + 240 * (textScale - 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch model.state?.phase {
            case .paired: paired
            case .waiting: waiting
            case .notPaired, nil: form
            }
        }
        .font(.system(size: 13 * textScale))
        .padding(Self.margin)
        .frame(width: Self.width(textScale), alignment: .leading)
        .environment(\.layoutDirection, text.isRightToLeft ? .rightToLeft : .leftToRight)
        .onChange(of: model.state) { old, new in announce(old, new) }
    }

    @ViewBuilder private var form: some View {
        title("pair_title")
        words(text.line("pair_parent_hint"))
        TextField(text.line("pair_code_field") ?? "", text: $model.code)
            .textFieldStyle(.roundedBorder)
            .font(.system(size: Self.codeSize * textScale).monospacedDigit())
            // The digits run from the left in every language. In a language that runs from the right the hint and the
            // digits stand on the right, and macOS doesn't do that by itself here.
            .multilineTextAlignment(text.isRightToLeft ? .trailing : .leading)
            .environment(\.layoutDirection, .leftToRight)
            .onSubmit(start)
        if let accounts = model.state?.accounts, !accounts.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                words(text.line("pair_account_question"))
                Picker(text.line("pair_account_question") ?? "", selection: $model.childUser) {
                    ForEach(accounts, id: \.name) { Text($0.fullName).tag(Optional($0.name)) }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
            }
        }
        if let account = model.childAccount, account.isAdministrator {
            note(text.line("pair_account_admin").map { String(format: $0, account.fullName) }, "exclamationmark.shield")
        }
        if let problem = model.state?.problem {
            note(text.problem(problem), "exclamationmark.triangle.fill")
        }
        Button(text.line("pair_button") ?? "", action: start)
            .buttonStyle(PairingButton(isMain: true, textScale: textScale))
            .focusEffectDisabled() // the style draws the ring
            .keyboardShortcut(.defaultAction)
            .disabled(!model.isReady)
    }

    @ViewBuilder private var waiting: some View {
        title("pair_button_busy")
        ProgressView()
            .controlSize(.small)
            .accessibilityHidden(true) // the text says it
        words(text.line("pair_parent_waiting"))
    }

    @ViewBuilder private var paired: some View {
        Label(text.line("status_paired") ?? "", systemImage: "checkmark.circle.fill")
            .font(.system(size: 17 * textScale, weight: .bold))
        words(text.line("pair_paired_next"))
        Button(text.line("setup_finish") ?? "", action: close)
            .buttonStyle(PairingButton(isMain: false, textScale: textScale))
            .focusEffectDisabled()
            .keyboardShortcut(.defaultAction)
    }

    private func start() { Task { await model.start() } }

    private func title(_ key: String) -> some View {
        Text(text.line(key) ?? "")
            .font(.system(size: 17 * textScale, weight: .bold))
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func words(_ line: String?) -> some View {
        if let line { Text(line).fixedSize(horizontal: false, vertical: true) }
    }

    @ViewBuilder private func note(_ line: String?, _ icon: String) -> some View {
        if let line {
            Label { Text(line).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: icon) }
        }
    }

    private func announce(_ old: PairingState?, _ new: PairingState?) {
        guard let new, new.phase != old?.phase || new.problem != old?.problem else { return }
        let line: String?
        switch new.phase {
        case .waiting: line = text.line("pair_parent_waiting")
        case .paired: line = [text.line("status_paired"), text.line("pair_paired_next")].compactMap { $0 }.joined(separator: ". ")
        case .notPaired: line = new.problem.flatMap(text.problem)
        }
        if let line { AccessibilityNotification.Announcement(line).post() }
    }
}

/// macOS's own button keeps its height when its text grows. The colours are macOS's pairs, so the words can be read with
/// every accent colour.
struct PairingButton: ButtonStyle {
    let isMain: Bool
    let textScale: CGFloat
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6 * textScale)
        return configuration.label
            .font(.system(size: 13 * textScale, weight: isMain ? .semibold : .regular))
            .foregroundStyle(Color(nsColor: isMain ? .alternateSelectedControlTextColor : .controlTextColor))
            .padding(.horizontal, 14 * textScale)
            .padding(.vertical, 6 * textScale)
            .background(Color(nsColor: isMain ? .selectedContentBackgroundColor : .controlColor), in: shape)
            .overlay(shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: isMain ? 0 : 1))
            .overlay {
                // Where the keyboard is. macOS doesn't promise its own ring for a button that is drawn here.
                if isFocused {
                    shape.inset(by: -3).stroke(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3)
                }
            }
            .contentShape(shape)
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.5)
    }
}
