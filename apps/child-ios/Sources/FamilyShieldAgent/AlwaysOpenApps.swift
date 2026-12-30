import Foundation
#if os(iOS)
import DeviceActivity
import FamilyControls
import ManagedSettings
import SwiftUI
#endif

/// #1627: the apps a parent keeps open on this iPhone during a Lock or Pause, bedtime, school hours, a routine and after
/// the daily limit. iOS gives a usable token only for an app picked on the phone itself, so the parent picks them here,
/// behind the parent PIN. The tokens stay on the phone; the server learns only how many there are.
///
/// Generic over the token, so the tests never touch FamilyControls.
public struct AlwaysOpenChoice<Token: Codable & Hashable>: Codable, Equatable {
    /// Karim's decision, 25 Dec 2026.
    public static var maxApps: Int { 20 }

    public let apps: Set<Token>
    /// New with every saved choice, so the server also sees a change that keeps the count.
    public let revision: UUID

    /// Why a picked selection is refused. A category or a website would open far more than the parent sees.
    public enum Problem: Error, Equatable {
        case onlySingleApps
        case tooMany
    }

    public static func make(apps: Set<Token>, categories: Int, sites: Int) -> Result<AlwaysOpenChoice, Problem> {
        if categories > 0 || sites > 0 { return .failure(.onlySingleApps) }
        if apps.count > maxApps { return .failure(.tooMany) }
        return .success(AlwaysOpenChoice(apps: apps, revision: UUID()))
    }
}

/// The choice in the app group's defaults, where the monitor extension reads it too.
public enum AlwaysOpenStore {
    public static let key = "alwaysOpen.v1"

    /// Nil when nothing was ever chosen or the saved choice can't be read. Every shield then keeps only its built-in
    /// exceptions, and the report leaves the field out.
    public static func load<Token: Codable & Hashable>(_ type: Token.Type, defaults: UserDefaults? = suite) -> AlwaysOpenChoice<Token>? {
        guard let data = defaults?.data(forKey: key) else { return nil }
        return try? PropertyListDecoder().decode(AlwaysOpenChoice<Token>.self, from: data)
    }

    @discardableResult
    public static func save<Token: Codable & Hashable>(_ choice: AlwaysOpenChoice<Token>, defaults: UserDefaults? = suite) -> Bool {
        guard let defaults, let data = try? PropertyListEncoder().encode(choice) else { return false }
        defaults.set(data, forKey: key)
        return true
    }

    /// The choice belongs to the family that made it: it goes when the phone leaves, and before a new pairing.
    public static func clear(defaults: UserDefaults? = suite) {
        defaults?.removeObject(forKey: key)
    }

    public static var suite: UserDefaults? { UserDefaults(suiteName: AgentIdentityStore.suiteName) }
}

extension CapabilityReport.AlwaysOpen {
    /// What the server learns about the saved choice. A parent who went back to no apps is reported as 0; only a phone
    /// where nobody ever chose, or an unreadable choice, leaves the field out.
    static func saved<Token: Codable & Hashable>(_ type: Token.Type, defaults: UserDefaults? = AlwaysOpenStore.suite) -> Self? {
        AlwaysOpenStore.load(type, defaults: defaults).map { Self(apps: $0.apps.count, revision: $0.revision) }
    }
}

#if os(iOS)
/// The exceptions the parent's choice adds to a shield that covers every app. A blocked group has a store and a shield of
/// its own, and shields add up, so an app that is both chosen here and in a blocked group stays blocked.
enum AlwaysOpenApps {
    static func tokens() -> Set<ApplicationToken> {
        AlwaysOpenStore.load(ApplicationToken.self)?.apps ?? []
    }

    /// Puts a changed choice into the shields that are up right now; the next ones read it when they start. "Pause
    /// internet" is not among them: an app that stays open there would still be online.
    static func updateRunningShields(previous: Set<ApplicationToken>) {
        let builtIn = TokenResolver.applicationTokens(forBundleIdentifiers: ShieldSet.alwaysAllowedBundleIdentifiers)
        var names = [ShieldSet.lock.rawValue]
        names += DeviceActivityCenter().activities.map(\.rawValue).filter { $0 != ShieldSet.internet.rawValue }
        for name in Set(names) {
            let store = ManagedSettingsStore(named: ManagedSettingsStore.Name(name))
            guard case .all(except: let exceptions)? = store.shield.applicationCategories else { continue }
            store.shield.applicationCategories = .all(except: exceptions.subtracting(previous).union(builtIn).union(tokens()))
        }
    }
}

/// The page behind the parent PIN.
public struct AlwaysOpenView: View {
    @State private var saved: Set<ApplicationToken>
    /// What Apple's list shows as ticked. A refused choice stays here, so the parent only unticks what was refused.
    @State private var selection: FamilyActivitySelection
    @State private var picking = false
    @State private var askingToRemove: Bool
    @State private var error: String?

    public init() {
        self.init(saved: AlwaysOpenApps.tokens())
    }

    /// Also for the pictures of the page.
    init(saved: Set<ApplicationToken>, error: String? = nil, askingToRemove: Bool = false) {
        _saved = State(initialValue: saved)
        _selection = State(initialValue: Self.selection(of: saved))
        _error = State(initialValue: error)
        _askingToRemove = State(initialValue: askingToRemove)
    }

    public var body: some View {
        Form {
            PageTitle(text: L10n.tr("always_open"))
            Section {
                LabeledContent(L10n.tr("groups_chosen"),
                               value: L10n.tr("always_open_count", saved.count, AlwaysOpenChoice<ApplicationToken>.maxApps))
                    .accessibilityIdentifier(A11yID.alwaysOpenChosen)
                Button(L10n.tr("groups_choose")) { picking = true }
                    .accessibilityIdentifier(A11yID.alwaysOpenChoose)
                if let error {
                    Text(error).foregroundStyle(.red).accessibilityIdentifier(A11yID.alwaysOpenError)
                }
                if !saved.isEmpty {
                    Button(L10n.tr("always_open_remove"), role: .destructive) { askingToRemove = true }
                        .accessibilityIdentifier(A11yID.alwaysOpenRemove)
                }
            } footer: {
                Text(L10n.tr("always_open_footer"))
            }
            Section {
                ForEach(Array(saved), id: \.self) { Label($0) }
            }
        }
        .navigationTitle(L10n.tr("always_open"))
        .navigationBarTitleDisplayMode(.inline)
        .alert(L10n.tr("always_open_remove_ask"), isPresented: $askingToRemove) {
            Button(L10n.tr("always_open_remove"), role: .destructive) { save(FamilyActivitySelection()) }
                .accessibilityIdentifier(A11yID.alwaysOpenRemoveConfirm)
            Button(L10n.tr("sos_cancel"), role: .cancel) {}
                .accessibilityIdentifier(A11yID.alwaysOpenRemoveCancel)
        }
        .familyActivityPicker(isPresented: $picking, selection: $selection)
        .onChange(of: picking) { stillPicking in
            if !stillPicking { save(selection) }
        }
    }

    private static func selection(of apps: Set<ApplicationToken>) -> FamilyActivitySelection {
        var selection = FamilyActivitySelection()
        selection.applicationTokens = apps
        return selection
    }

    /// Saves for the extensions, then updates the shields at once. After a refused selection the saved one stays in force.
    private func save(_ picked: FamilyActivitySelection) {
        let previous = saved
        guard picked.applicationTokens != previous || !picked.categoryTokens.isEmpty || !picked.webDomainTokens.isEmpty
        else {
            error = nil
            return
        }
        switch AlwaysOpenChoice.make(apps: picked.applicationTokens, categories: picked.categoryTokens.count,
                                     sites: picked.webDomainTokens.count) {
        case .failure(.onlySingleApps):
            error = L10n.tr("always_open_error_single")
        case .failure(.tooMany):
            error = L10n.tr("always_open_error_max", AlwaysOpenChoice<ApplicationToken>.maxApps)
        case .success(let choice):
            guard AlwaysOpenStore.save(choice) else {
                error = L10n.tr("always_open_error_save")
                return
            }
            error = nil
            saved = choice.apps
            selection = Self.selection(of: saved)
            AlwaysOpenApps.updateRunningShields(previous: previous)
            // The parent sees the new number without waiting for the next open.
            Task { await LocationController.shared.reportGrant() }
        }
    }
}
#endif
