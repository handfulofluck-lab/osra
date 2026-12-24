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
/// parent's Lock, Pause and paused internet, and the bedtime of this night. Limits, blocked apps, routines and the web
/// filter stay. Apple's own block screen can't take a PIN, so the button is in OSRA Kids, which no shield covers.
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

    static var clearBedtime: () -> Void = {
        #if os(iOS)
        ManagedSettingsStore(named: ManagedSettingsStore.Name(bedtimeStore)).clearAllSettings()
        #endif
    }

    /// Nothing to end or no PIN set: no button.
    public static var isOffered: Bool {
        ParentPinStore.isConfigured
            && (ShieldSet.allCases.map(\.rawValue) + [bedtimeStore]).contains(where: isShielded)
    }

    /// Called after the right PIN, through `PinUnlockAttempt`. False when a store kept its shield.
    static func unlock(shield: DeviceShielding = LiveDeviceShield(), now: Date = Date(),
                       calendar: Calendar = .current) async -> Bool {
        var cleared = true
        for set in ShieldSet.allCases where isShielded(set.rawValue) {
            if await shield.unshield(set) != .cleared { cleared = false }
        }
        if isShielded(bedtimeStore) {
            // Remembered first: a rule sync registers the bedtime again, and iOS then starts its interval at once.
            RuleStore.skipBedtime(from: now, calendar: calendar)
            clearBedtime()
            if isShielded(bedtimeStore) { cleared = false }
        }
        return cleared
    }
}

/// One open PIN page: one report, also after several tries. The server hears of it when the phone is open or the page
/// is closed, so the Parent app doesn't show an open phone that is still locked.
@MainActor
final class PinUnlockAttempt: ObservableObject {
    private let unlock: () async -> Bool
    private let tellServer: () -> Void
    private var reported = false

    init(unlock: @escaping () async -> Bool = { await PinUnlock.unlock() },
         tellServer: @escaping () -> Void = { Task { _ = await CommandDrainer.drainNow() } }) {
        self.unlock = unlock
        self.tellServer = tellServer
    }

    /// Returns the line to show, or nil when the phone is open.
    func rightPin() async -> String? {
        PinReports.holdsUnlocks = true
        if !reported {
            reported = true
            PinReports.add() // before the unlock: an app that is closed now must still tell the parents
        }
        guard await unlock() else { return L10n.tr("sos_retry") }
        end()
        return nil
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
            Button(L10n.tr("pin_parent"), action: open)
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

/// The PIN screen over the home screen. "Close" gives the child SOS back; a swipe alone is easy to miss.
struct PinUnlockPage: View {
    @State private var pin = ""
    @State private var message: String?
    @StateObject private var attempt = PinUnlockAttempt()
    private let close: () -> Void

    init(message: String? = nil, close: @escaping () -> Void) {
        _message = State(initialValue: message)
        self.close = close
    }

    var body: some View {
        NavigationStack {
            PinGateView(title: L10n.tr("pin_parent"), pin: $pin, message: $message, onUnlock: {
                Task {
                    message = await attempt.rightPin()
                    if message == nil { close() }
                }
            }, showsButtons: true)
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
        }
    }
}
#endif
