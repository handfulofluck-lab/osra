import Foundation
#if os(iOS)
import ManagedSettings
import SwiftUI
#endif

/// #2024: a parent standing next to a locked iPhone opens it with the parent PIN, also without internet. It ends the
/// parent's Lock, Pause and paused internet, and the bedtime of this night. Limits, blocked apps, routines and the web
/// filter stay. Apple's own block screen can't take a PIN, so the button is in OSRA Kids, which no shield covers.
public enum PinUnlock {
    /// `ScreenTimeController.scheduleBedtime` names the activity, and the monitor extension its store, like this.
    static let bedtimeStore = "bedtime.bedtime"

    /// Whether this Screen Time store blocks the apps now. The package tests replace both.
    static var isShielded: (String) -> Bool = { name in
        #if os(iOS)
        return ManagedSettingsStore(named: ManagedSettingsStore.Name(name)).shield.applicationCategories != nil
        #else
        return false
        #endif
    }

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

    /// Called after the right PIN. False when a store kept its shield.
    static func unlock(shield: DeviceShielding = LiveDeviceShield(), now: Date = Date(),
                       calendar: Calendar = .current) async -> Bool {
        PinReports.add() // first: an app that is closed now must still tell the parents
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
                PinUnlockPage(unlock: {
                    let done = await PinUnlock.unlock()
                    offered = PinUnlock.isOffered
                    Task { _ = await CommandDrainer.drainNow() } // tells the server, when there is a connection
                    return done
                }, close: { asking = false })
            }
    }
}

/// The PIN screen over the home screen. "Close" gives the child SOS back; a swipe alone is easy to miss.
struct PinUnlockPage: View {
    @State private var pin = ""
    @State private var message: String?
    /// False when something stayed locked after the right PIN.
    private let unlock: @MainActor () async -> Bool
    private let close: () -> Void

    init(message: String? = nil, unlock: @escaping @MainActor () async -> Bool, close: @escaping () -> Void) {
        _message = State(initialValue: message)
        self.unlock = unlock
        self.close = close
    }

    var body: some View {
        NavigationStack {
            PinGateView(title: L10n.tr("pin_parent"), pin: $pin, message: $message, onUnlock: {
                Task {
                    if await unlock() { close() } else { message = L10n.tr("sos_retry") }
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
    }
}
#endif
