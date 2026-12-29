#if os(iOS)
import SwiftUI

/// Four bars and one line of words, so the stage is never told by colour alone.
struct SetupStageLine: View {
    let stage: SetupStage

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                ForEach(1...SetupStage.total, id: \.self) { number in
                    Capsule()
                        .fill(number <= stage.rawValue ? BrandColors.primary : Color(.systemGray4))
                        .frame(height: 5)
                }
            }
            .accessibilityHidden(true)
            Text(stage.line)
                .font(.footnote)
                .foregroundStyle(BrandColors.muted)
        }
    }
}

/// The child's SOS during a setup that was closed halfway. The child may open the app alone then, and must not have to
/// pass the PIN or the permissions to call for help (UI/UX Bureau, 25 Dec).
struct SetupSos {
    let phase: SosController.Phase
    let open: () -> Void
}

private struct SetupSosKey: EnvironmentKey {
    static var defaultValue: SetupSos? { nil }
}

extension EnvironmentValues {
    /// Nil in a first setup: a parent holds the phone.
    var setupSos: SetupSos? {
        get { self[SetupSosKey.self] }
        set { self[SetupSosKey.self] = newValue }
    }
}

/// The frame of every setup page. The buttons stay at the bottom, above the keyboard. At the accessibility text sizes
/// they would cover most of the page, so there they scroll with it.
struct SetupPage<Content: View, Actions: View>: View {
    let stage: SetupStage
    let title: String
    @ViewBuilder let content: () -> Content
    @ViewBuilder let actions: () -> Actions
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.setupSos) private var sos

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                Text(title)
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                content()
                if typeSize.isAccessibilitySize { buttons }
            }
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(20)
        }
        .safeAreaInset(edge: .bottom) {
            if !typeSize.isAccessibilitySize {
                buttons
                    .frame(maxWidth: 560)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(Color(.systemGroupedBackground))
            }
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }

    /// SOS sits at the top, away from the setup's own buttons. The largest text sizes need the full width for the stage.
    @ViewBuilder private var header: some View {
        if let sos {
            let line = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 12)) : AnyLayout(HStackLayout(spacing: 16))
            line {
                SetupStageLine(stage: stage)
                Button(action: sos.open) {
                    Label(L10n.tr("sos_button"), systemImage: "light.beacon.max")
                        .font(.body.weight(.semibold))
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary, lineWidth: 1.5))
                        .contentShape(Rectangle())
                }
                .foregroundStyle(.primary)
                .fixedSize()
                .accessibilityIdentifier(A11yID.sosOpen)
            }
            if let status = SosText.home(sos.phase) {
                Label(status, systemImage: SosText.icon(sos.phase) ?? "clock")
                    .accessibilityIdentifier(A11yID.sosHomeStatus)
            }
        } else {
            SetupStageLine(stage: stage)
        }
    }

    private var buttons: some View { VStack(spacing: 8) { actions() } }
}

struct SetupPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .foregroundStyle(BrandColors.onPrimary)
            .padding(.vertical, 14)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(BrandColors.primary, in: RoundedRectangle(cornerRadius: 12))
            .opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.8 : 1)
    }
}

extension View {
    /// The box of a text field on a setup page.
    func setupField() -> some View {
        padding(14)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(.systemGray3)))
    }
}

/// What one step says, and its button.
struct SetupStepCopy: Equatable {
    let title: String
    let body: String
    let button: String
    var error: String?
}

/// Screen Time, location and ringing, one page each, then the page that says how the phone stands. The views keep no
/// permission state: the root reads it from iOS, so a permission changed in Settings moves this on too.
struct SetupStepsView: View {
    let state: SetupState
    let copy: (SetupStep) -> SetupStepCopy
    let onAction: (SetupStep) -> Void
    let onFinish: () -> Void
    @State private var skipped: Set<SetupStep> = []

    init(state: SetupState, copy: @escaping (SetupStep) -> SetupStepCopy, onAction: @escaping (SetupStep) -> Void,
         onFinish: @escaping () -> Void) {
        self.state = state
        self.copy = copy
        self.onAction = onAction
        self.onFinish = onFinish
    }

    var body: some View {
        if let step = state.next(skipped: skipped) {
            stepPage(step).id(step)
        } else {
            SetupDoneView(state: state, copy: copy, onAction: onAction, onFinish: onFinish)
        }
    }

    private func stepPage(_ step: SetupStep) -> some View {
        let text = copy(step)
        return SetupPage(stage: .childPhone, title: text.title) {
            Text(text.body).foregroundStyle(BrandColors.muted)
            if let error = text.error {
                Text(error).foregroundStyle(.red)
            }
        } actions: {
            Button(text.button) { onAction(step) }
                .buttonStyle(SetupPrimaryButtonStyle())
                .accessibilityIdentifier(A11yID.setupAction)
            // Nothing here was compulsory on the status page either. The last page lists what was passed over.
            Button(L10n.tr("setup_skip")) { skipped.insert(step) }
                .frame(minHeight: 44)
                .accessibilityIdentifier(A11yID.setupSkip)
        }
    }
}

struct SetupDoneView: View {
    let state: SetupState
    let copy: (SetupStep) -> SetupStepCopy
    let onAction: (SetupStep) -> Void
    let onFinish: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    init(state: SetupState, copy: @escaping (SetupStep) -> SetupStepCopy, onAction: @escaping (SetupStep) -> Void,
         onFinish: @escaping () -> Void) {
        self.state = state
        self.copy = copy
        self.onAction = onAction
        self.onFinish = onFinish
    }

    var body: some View {
        let done = state.missing.isEmpty
        SetupPage(stage: .finish, title: L10n.tr(done ? "setup_done_title" : "setup_done_missing")) {
            Image(systemName: done ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 56))
                .foregroundStyle(done ? BrandColors.primary : Color.orange)
                .frame(maxWidth: .infinity)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(state.steps, id: \.self) { step in
                    if step != state.steps.first { Divider() }
                    row(step)
                }
            }
            .padding(.horizontal, 14)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        } actions: {
            Button(L10n.tr("setup_finish")) { onFinish() }
                .buttonStyle(SetupPrimaryButtonStyle())
                .accessibilityIdentifier(A11yID.setupFinish)
        }
    }

    private func row(_ step: SetupStep) -> some View {
        let isOn = state.isOn(step) == true
        return VStack(alignment: .leading, spacing: 4) {
            // Side by side, the largest text sizes break both words in the middle.
            let line = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
            line {
                Text(Self.name(step)).frame(maxWidth: .infinity, alignment: .leading)
                Text(L10n.tr(isOn ? "screen_time_on" : "screen_time_off")).foregroundStyle(BrandColors.muted)
            }
            .accessibilityElement(children: .combine)
            if !isOn {
                Button(copy(step).button) { onAction(step) }
                    .multilineTextAlignment(.leading)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier(A11yID.setupFix(step))
            }
        }
        .padding(.vertical, 12)
    }

    private static func name(_ step: SetupStep) -> String {
        switch step {
        case .screenTime: return L10n.tr("screen_time")
        case .location: return L10n.tr("location")
        case .ringing: return L10n.tr("setup_ringing")
        }
    }
}
#endif
