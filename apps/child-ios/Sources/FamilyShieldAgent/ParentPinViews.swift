#if os(iOS)
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Set at pairing on the phone, as on Android (ADR-0037): the parent holds the phone then, and no PIN or hash
/// ever reaches the server. A phone paired before this build is asked once, on its next open.
public struct PinSetupView: View {
    @State private var pin = ""
    @State private var confirm = ""
    @State private var error: String?
    var onDone: () -> Void

    public init(onDone: @escaping () -> Void) {
        self.onDone = onDone
    }

    public var body: some View {
        SetupPage(stage: .childPhone, title: L10n.tr("pin_set_title")) {
            // U11 (#696): the screen cannot be skipped, so it says why first.
            Text(L10n.tr("pin_set_reason"))
                .foregroundStyle(BrandColors.muted)
                .accessibilityIdentifier(A11yID.pinSetReason)
            SecureField(L10n.tr("pin_new_field"), text: $pin,
                        prompt: Text(L10n.tr("pin_new_field")).foregroundColor(BrandColors.muted)).keyboardType(.numberPad)
                .accessibilityIdentifier(A11yID.pinNew)
                .setupField()
            SecureField(L10n.tr("pin_repeat_field"), text: $confirm,
                        prompt: Text(L10n.tr("pin_repeat_field")).foregroundColor(BrandColors.muted)).keyboardType(.numberPad)
                .accessibilityIdentifier(A11yID.pinRepeat)
                .setupField()
            if let error { Text(error).foregroundStyle(.red).accessibilityIdentifier(A11yID.pinSetError) }
            Text(L10n.tr("pin_set_footer"))
                .font(.footnote)
                .foregroundStyle(BrandColors.muted)
        } actions: {
            Button(L10n.tr("pin_save")) { save() }
                .buttonStyle(SetupPrimaryButtonStyle())
                .accessibilityIdentifier(A11yID.pinSave)
        }
    }

    private func save() {
        if let reason = ParentPin.validationError(pin) {
            error = reason
        } else if SupportedDigits.normalize(pin) != SupportedDigits.normalize(confirm) {
            error = L10n.tr("pin_mismatch")
        } else if !ParentPinStore.set(pin) {
            error = L10n.tr("pin_save_failed")
        } else {
            error = nil
            onDone()
        }
        confirm = ""
    }
}

/// The whole title of a parent page, as a line that may wrap. iOS cuts a long title in the bar with "…", in Arabic
/// already at the normal text size, so the bar keeps only the small one (UI/UX Bureau, 31 Dec 2026).
struct PageTitle: View {
    let text: String

    var body: some View {
        Section {
            Text(text)
                .font(.title2.bold())
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
        }
    }
}

/// Asks for the parent PIN; after five wrong PINs it locks with a growing delay and wipes nothing.
public struct PinGateView: View {
    @State private var internalPin = ""
    @State private var internalMessage: String?
    @Binding private var externalPin: String
    @Binding private var externalMessage: String?
    @Environment(\.colorScheme) private var colorScheme
    /// Nil when the form is embedded in a screen that already says why the PIN is wanted (the ring screen): a bar
    /// name there is a second title, and at the largest text size it is cut mid-word (Arabic Bureau, #760).
    let title: String?
    var onUnlock: () -> Void
    var showsButtons: Bool
    private let usesExternalState: Bool

    public init(title: String? = nil, onUnlock: @escaping () -> Void) {
        self.title = title
        self.onUnlock = onUnlock
        self._externalPin = .constant("")
        self._externalMessage = .constant(nil)
        self.showsButtons = true
        self.usesExternalState = false
    }

    public init(title: String? = nil, pin: Binding<String>, message: Binding<String?>, onUnlock: @escaping () -> Void, showsButtons: Bool = false) {
        self.title = title
        self.onUnlock = onUnlock
        self._externalPin = pin
        self._externalMessage = message
        self.showsButtons = showsButtons
        self.usesExternalState = true
    }

    private var pin: Binding<String> { usesExternalState ? $externalPin : $internalPin }
    private var message: Binding<String?> { usesExternalState ? $externalMessage : $internalMessage }

    private var continueButtonColor: Color {
        // UI/UX Bureau (#760): brand teal in light, matching light blue in dark.
        colorScheme == .dark
            ? Color(red: 125 / 255, green: 180 / 255, blue: 255 / 255)
            : Color(red: 11 / 255, green: 93 / 255, blue: 87 / 255)
    }

    public var body: some View {
        // The bar name is applied only when the caller gives one: an embedded form inside a screen that already
        // explains itself must not add a second title, which is what got cut at the largest text size (#760).
        if let title {
            form.navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        } else {
            form
        }
    }

    private var form: some View {
        Form {
            if let title { PageTitle(text: title) }
            Section {
                SecureField(L10n.tr("pin_parent"), text: pin).keyboardType(.numberPad)
                    .accessibilityIdentifier(A11yID.pinGate)
                if let message = message.wrappedValue { Text(message).foregroundStyle(.red).accessibilityIdentifier(A11yID.pinGateMessage) }
                if showsButtons {
                    Button(L10n.tr("pin_continue")) { check() }
                        .accessibilityIdentifier(A11yID.pinContinue)
                }
            } footer: {
                Text(L10n.tr("pin_parents_only"))
            }
        }
        .toolbar {
            if showsButtons {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button(L10n.tr("pin_continue")) { check() }
                        .foregroundStyle(continueButtonColor)
                        // #760: this is the keyboard's twin of the button above, so it must not answer to the
                        // same identifier — `app.buttons["pin.continue"]` found two matches and the escape suite
                        // went red (PinRulesSeededTests:90, :167) until they were told apart.
                        .accessibilityIdentifier(A11yID.pinContinueKeyboard)
                }
            }
        }
    }

    private func check() {
        let result = ParentPinStore.check(pin.wrappedValue)
        pin.wrappedValue = ""
        message.wrappedValue = PinGateMessage.text(for: result)
        if result == .ok { onUnlock() }
    }

}
#endif
