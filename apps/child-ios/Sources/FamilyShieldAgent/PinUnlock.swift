import Foundation
#if os(iOS)
import ManagedSettings
import SwiftUI
#endif

/// What a Screen Time store still blocks.
struct ShieldParts: OptionSet {
    let rawValue: Int
    static let apps = ShieldParts(rawValue: 1)
    static let websites = ShieldParts(rawValue: 2)
    static let webFilter = ShieldParts(rawValue: 4)
}

/// #2024: a parent standing next to a locked iPhone opens it with the parent PIN, also without internet. It ends the
/// parent's Lock, Pause and paused internet, the bedtime of this night, and the school hours and routines that hold the
/// whole phone at this moment. Limits, blocked apps and the web filter stay. Apple's own block screen can't take a PIN, so the button is in OSRA Kids, which no shield covers.
public enum PinUnlock {
    /// `ScreenTimeController.scheduleBedtime` names the activity, and the monitor extension its store, like this.
    static let bedtimeStore = "bedtime.bedtime"

    /// The package tests replace both.
    static var parts: (String) -> ShieldParts = { name in
        var parts: ShieldParts = []
        #if os(iOS)
        let store = ManagedSettingsStore(named: ManagedSettingsStore.Name(name))
        if store.shield.applicationCategories != nil { parts.insert(.apps) }
        if store.shield.webDomainCategories != nil { parts.insert(.websites) }
        if store.webContent.blockedByFilter != nil { parts.insert(.webFilter) }
        #endif
        return parts
    }

    /// Any part counts: after a clear that took only the apps, the next try must not call the phone open.
    static func isShielded(_ name: String) -> Bool { !parts(name).isEmpty }

    /// Ends a bedtime or a routine.
    static var clearWindow: (String) -> Void = { name in
        #if os(iOS)
        ManagedSettingsStore(named: ManagedSettingsStore.Name(name)).clearAllSettings()
        #endif
    }

    /// The routines, school hours among them, that hold the whole phone. One that blocks single apps doesn't count.
    static var shieldedRoutines: [String] {
        RoutinePlan.activityNames(for: RuleStore.routineSchedules()).filter(isShielded)
    }

    /// Nothing to end or no PIN set: no button.
    public static var isOffered: Bool {
        ParentPinStore.isConfigured
            && ((ShieldSet.allCases.map(\.rawValue) + [bedtimeStore]).contains(where: isShielded) || !shieldedRoutines.isEmpty)
    }

    enum Result { case open, partlyOpen, refused }

    /// Called after the right PIN and the parent's choice, through `PinUnlockAttempt`. `partlyOpen` when a store kept
    /// its shield, `refused` when nothing changed because the return could not be stored or scheduled (#2248).
    static func unlock(for minutes: Int? = nil, id: UUID = UUID(), shield: DeviceShielding = LiveDeviceShield(),
                       now: Date = Date(), clock: SosClock? = .now(), calendar: Calendar = .current) async -> Result {
        let bedtimeAwaited = PinReturn.awaits(bedtimeStore)
        let routinesAwaited = PinReturn.awaits(PinReturn.routines)
        if let minutes {
            guard PinReturn.prepare(id: id, minutes: minutes, now: now, clock: clock, calendar: calendar) else {
                return .refused
            }
        }
        var cleared = true
        for set in ShieldSet.allCases where isShielded(set.rawValue) {
            if await shield.unshield(set) != .cleared { cleared = false }
        }
        if bedtimeAwaited || isShielded(bedtimeStore) {
            // Remembered first: a rule sync registers the bedtime again, and iOS then starts its interval at once.
            RuleStore.skipBedtime(from: now, minutes: minutes, calendar: calendar)
            clearWindow(bedtimeStore)
            if isShielded(bedtimeStore) { cleared = false }
        }
        let routines = shieldedRoutines
        if routinesAwaited || !routines.isEmpty {
            RoutineSkip.begin(from: now, minutes: minutes)
            routines.forEach(clearWindow)
            if !shieldedRoutines.isEmpty { cleared = false }
        }
        // Not before: the end of a Lock that came back is scheduled there, and it is the way out of one that stays.
        if cleared, minutes == nil { PinReturn.clear() }
        return cleared ? .open : .partlyOpen
    }
}

/// One open PIN page: one report, also after several tries. The server hears of it when the phone is open or the page
/// is closed, so the Parent app doesn't show an open phone that is still locked.
@MainActor
final class PinUnlockAttempt: ObservableObject {
    private let id = UUID()
    private let unlock: (Int?, UUID) async -> PinUnlock.Result
    private let tellServer: () -> Void
    private var changed = false

    init(unlock: @escaping (Int?, UUID) async -> PinUnlock.Result = { await PinUnlock.unlock(for: $0, id: $1) },
         tellServer: @escaping () -> Void = { Task { _ = await CommandDrainer.drainNow() } }) {
        self.unlock = unlock
        self.tellServer = tellServer
    }

    /// After the right PIN, with the time the parent tapped. Returns the line to show, or nil when the phone is open.
    func open(for length: OpenLength) async -> String? {
        PinReports.holdsUnlocks = true
        // Before the unlock: an app that is closed now must still tell the parents.
        PinReports.addUnlock(id: id, openMinutes: length.minutes)
        switch await unlock(length.minutes, id) {
        case .open:
            end()
            return nil
        case .partlyOpen:
            changed = true
            return L10n.tr("sos_retry")
        case .refused:
            // Nothing changed now: the report says what an earlier try did, if there was one.
            if changed {
                PinReports.addUnlock(id: id, openMinutes: PinReturn.load()?.minutes)
            } else {
                PinReports.remove(id: id)
            }
            return L10n.tr("sos_retry")
        }
    }

    /// The phone is open, the page is closed, or the app leaves the screen.
    func end() {
        guard PinReports.holdsUnlocks else { return }
        PinReports.holdsUnlocks = false
        tellServer()
    }
}

#if os(iOS)
/// The quiet row below SOS.
struct PinUnlockSection: View {
    let open: () -> Void

    var body: some View {
        Section {
            Button(L10n.tr("pin_unlock"), action: open)
                .accessibilityIdentifier(A11yID.pinUnlock)
        }
    }
}

/// Keeps `offered` right and opens the PIN screen. It sits on the whole form: SwiftUI runs no task for a section
/// without rows, so the row could never bring itself back.
struct PinUnlockHost: ViewModifier {
    @Binding var offered: Bool
    @Binding var asking: Bool

    func body(content: Content) -> some View {
        content
            // A Lock can start or end while this screen is open.
            .task {
                while !Task.isCancelled {
                    PinReturn.check()
                    offered = PinUnlock.isOffered
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                }
            }
            .sheet(isPresented: $asking) {
                PinUnlockPage {
                    offered = PinUnlock.isOffered
                    asking = false
                }
            }
    }
}

/// #2248: the page after the right PIN. Nothing is chosen beforehand, and the open end is the last choice (Ahmed).
struct OpenLengthView: View {
    let choices: [OpenLength]
    let message: String?
    let choose: (OpenLength) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(L10n.tr("pin_open_title"))
                    .font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(A11yID.pinOpenTitle)
                if choices.contains(where: { $0.minutes != nil }) {
                    Text(L10n.tr("pin_open_note"))
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 12)
                }
                if let message {
                    Text(message).foregroundStyle(.red).accessibilityIdentifier(A11yID.pinGateMessage)
                }
                ForEach(choices) { length in
                    Button { choose(length) } label: { label(length) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier(A11yID.pinOpen(length))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(18)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
    }

    private func label(_ length: OpenLength) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18)
        let filled = length != .untilLocked
        return Text(Self.title(length))
            .font(.title3.weight(.semibold))
            .multilineTextAlignment(.center)
            // White on the dark teal, black on the light teal of the dark mode.
            .foregroundStyle(filled ? Color(uiColor: .systemBackground) : BrandColors.primary)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 72)
            .background(filled ? BrandColors.primary : Color(uiColor: .secondarySystemGroupedBackground), in: shape)
            .overlay(shape.strokeBorder(BrandColors.primary, lineWidth: 2))
            .contentShape(shape)
    }

    static func title(_ length: OpenLength) -> String {
        switch length {
        case .quarterHour: return L10n.tr("pin_open_15_minutes")
        case .hour: return L10n.tr("pin_open_1_hour")
        case .untilLocked: return L10n.tr("pin_open_until_locked")
        }
    }
}

/// The PIN screen over the home screen. "Close" gives the child SOS back; a swipe alone is easy to miss.
struct PinUnlockPage: View {
    @State private var pin = ""
    @State private var message: String?
    /// Empty until the right PIN.
    @State private var choices: [OpenLength]
    @State private var opening = false
    @StateObject private var attempt = PinUnlockAttempt()
    private let close: () -> Void

    init(message: String? = nil, choices: [OpenLength] = [], close: @escaping () -> Void) {
        _message = State(initialValue: message)
        _choices = State(initialValue: choices)
        self.close = close
    }

    var body: some View {
        NavigationStack {
            Group {
                if choices.isEmpty {
                    PinGateView(title: L10n.tr("pin_parent"), pin: $pin, message: $message,
                                onUnlock: { choices = PinReturn.choices() }, showsButtons: true)
                } else {
                    OpenLengthView(choices: choices, message: message, choose: open)
                }
            }
                // A large title is cut in Arabic at the largest text size.
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L10n.tr("sos_close"), action: close)
                            .accessibilityIdentifier(A11yID.pinClose)
                    }
                }
        }
        // Also after a swipe. In the background the app may be asleep before the page is closed.
        .onDisappear { attempt.end() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            attempt.end()
            // A choice left on the screen would let the child choose.
            choices = []
            message = nil
        }
    }

    private func open(_ length: OpenLength) {
        guard !opening else { return } // a second tap while the first one works
        opening = true
        Task {
            message = await attempt.open(for: length)
            opening = false
            if message == nil { close() }
        }
    }
}
#endif
