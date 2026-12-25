import Foundation

/// App groups (ADR-0037, #372 PR A). On iOS the OSRA shield appears only for apps chosen in Apple's
/// `FamilyActivityPicker`, which hands back opaque tokens: the app can neither name them nor send them anywhere.
/// So the parent makes groups on the child phone, behind the parent PIN. Each group has a phone-made UUID, a
/// label the parent types, and the picker's selection, and is kept in the app group for the extensions.
///
/// This PR keeps the groups on the phone: blocking happens on the phone and nothing is reported. PR B adds them
/// to the server's strict capability schema first, then the phone field, so an early report cannot be refused.
///
/// The model is generic over the selection, so the tests use a plain Codable stand-in and never touch
/// FamilyControls; the app uses `FamilyActivitySelection`.

/// What a selection holds, as counts only: the most the server will ever learn about a group (PR B).
public struct AppGroupCounts: Codable, Equatable {
    public var apps: Int
    public var categories: Int
    public var sites: Int

    public init(apps: Int, categories: Int, sites: Int) {
        self.apps = apps
        self.categories = categories
        self.sites = sites
    }

    public var isEmpty: Bool { apps == 0 && categories == 0 && sites == 0 }

    /// The three counts for the groups screen, zeros included (the parent app's line, so no Arabic plural is
    /// needed); "Nothing chosen" when the tokens are gone (a Screen Time reset).
    public var summary: String {
        isEmpty ? L10n.tr("groups_nothing") : L10n.tr("groups_counts", apps, categories, sites)
    }
}

public protocol AppGroupSelection: Codable {
    var counts: AppGroupCounts { get }
}

/// The label is typed on the child phone, so it is cleaned here and again on the server (PR B), which never logs it.
public enum AppGroupLabel {
    public static let maxLength = 40

    /// Unicode direction controls (marks, embeddings, overrides, isolates): dropped, as the server refuses them,
    /// so a label can never flip how the text after it reads on the parent's screen.
    static let directionControls: Set<UInt32> = [0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
                                                 0x2066, 0x2067, 0x2068, 0x2069]

    /// Trims, drops control characters, folds runs of whitespace to one space and caps the length; nil if nothing
    /// is left.
    public static func sanitize(_ raw: String) -> String? {
        // Line breaks and tabs are spacing, so they become spaces before other control characters are dropped
        // ("Home\n\twork" is "Home work", not "Homework").
        var visible = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                visible.append(" ")
            } else if !CharacterSet.controlCharacters.contains(scalar), !Self.directionControls.contains(scalar.value) {
                visible.append(scalar)
            }
        }
        let folded = String(visible)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        let capped = String(folded.prefix(maxLength)).trimmingCharacters(in: .whitespaces)
        return capped.isEmpty ? nil : capped
    }
}

public struct AppGroupRecord<Selection: AppGroupSelection>: Codable {
    public let id: String
    public var label: String
    public var blocked: Bool
    public var selection: Selection

    public var counts: AppGroupCounts { selection.counts }
}

/// The groups and the edits the screen makes, kept pure.
public struct AppGroupList<Selection: AppGroupSelection>: Codable {
    public private(set) var groups: [AppGroupRecord<Selection>] = []

    public static var maxGroups: Int { 20 }

    public init(groups: [AppGroupRecord<Selection>] = []) {
        self.groups = groups
    }

    /// Adds a group with a fresh random id; nil when the label is empty after cleaning or the list is full.
    @discardableResult
    public mutating func add(label: String, selection: Selection, blocked: Bool = false,
                             id: UUID = UUID()) -> String? {
        guard let clean = AppGroupLabel.sanitize(label), groups.count < Self.maxGroups else { return nil }
        let record = AppGroupRecord(id: id.uuidString, label: clean, blocked: blocked, selection: selection)
        groups.append(record)
        return record.id
    }

    public mutating func setBlocked(_ blocked: Bool, id: String) {
        guard let i = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[i].blocked = blocked
    }

    public mutating func setSelection(_ selection: Selection, id: String) {
        guard let i = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[i].selection = selection
    }

    @discardableResult
    public mutating func rename(_ label: String, id: String) -> Bool {
        guard let i = groups.firstIndex(where: { $0.id == id }), let clean = AppGroupLabel.sanitize(label) else { return false }
        groups[i].label = clean
        return true
    }

    public mutating func remove(id: String) {
        groups.removeAll { $0.id == id }
    }

    /// The selections the shield must cover: those of the blocked groups only, never every picked token
    /// (the old `TokenResolver` returned every picked token for any rule).
    public var blockedSelections: [Selection] { blockedSelections(alsoBlocked: []) }

    /// ADR-0037 PR B3: the groups blocked on the phone **plus** those the parent blocked from the parent app
    /// ([serverBlocked], lowercased ids). The two add up: the phone's toggle still works offline, and the server
    /// can only add a block, never lift one set on the phone. #2024: while the plan is paused no group is blocked, the
    /// phone's own included; the toggles stay as they are and hold again when the plan runs.
    public func blockedSelections(alsoBlocked serverBlocked: Set<String>) -> [Selection] {
        guard !RuleStore.servicePaused() else { return [] }
        return groups.filter { $0.blocked || serverBlocked.contains($0.id.lowercased()) }.map(\.selection)
    }

    /// Whether the parent app blocks this group ([blockedSelections(alsoBlocked:)]).
    public func isBlockedByParentApp(id: String, serverBlocked: Set<String>) -> Bool {
        serverBlocked.contains(id.lowercased())
    }
}

/// The groups in the app group's defaults, where the shield extensions can read them.
public struct AppGroupStore<Selection: AppGroupSelection> {
    public static var key: String { "appGroups.v1" }

    let defaults: UserDefaults?

    public init(defaults: UserDefaults? = UserDefaults(suiteName: AgentIdentityStore.suiteName)) {
        self.defaults = defaults
    }

    /// For the screen and the shield: the groups, or none when they cannot be read.
    public func load() -> AppGroupList<Selection> {
        loadIfReadable() ?? AppGroupList()
    }

    /// For the capability report: an empty list only when there truly are no groups (the key is absent). Nil when
    /// the app group cannot be opened or the saved groups do not decode (for example a future selection format),
    /// so the report leaves `groups` out and the server keeps the last ones instead of erasing them.
    public func loadIfReadable() -> AppGroupList<Selection>? {
        guard let defaults else { return nil }
        guard let data = defaults.data(forKey: Self.key) else {
            return defaults.object(forKey: Self.key) == nil ? AppGroupList() : nil
        }
        return try? PropertyListDecoder().decode(AppGroupList<Selection>.self, from: data)
    }

    @discardableResult
    public func save(_ list: AppGroupList<Selection>) -> Bool {
        guard let defaults, let data = try? PropertyListEncoder().encode(list) else { return false }
        defaults.set(data, forKey: Self.key)
        return true
    }

    public func clear() {
        defaults?.removeObject(forKey: Self.key)
    }
}
