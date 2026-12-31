import Foundation

/// The four stages of setting up a child's phone, numbered as in the Parent app and on Android. The first two happen
/// on the parent's phone, so this app shows only the last two.
public enum SetupStage: Int {
    case childPhone = 3
    case finish = 4

    public static let total = 4

    public var name: String {
        switch self {
        case .childPhone: return L10n.tr("setup_stage_child_phone")
        case .finish: return L10n.tr("setup_stage_finish")
        }
    }

    public var line: String { L10n.tr("setup_stage_line", String(rawValue), String(Self.total), name) }
}

/// What a parent has to allow after the parent PIN, in the order it is asked. Screen Time comes first: without it
/// no limit and no block works on an iPhone.
public enum SetupStep: String, CaseIterable {
    case screenTime, location, ringing
}

public struct SetupState: Equatable {
    public var screenTimeOn: Bool
    /// Only "Always" counts: with less, the parents' map stops when the app is closed.
    public var locationAlways: Bool
    /// Nil on a phone that cannot ring (no AlarmKit): it is then neither asked nor listed.
    public var ringingOn: Bool?

    public init(screenTimeOn: Bool, locationAlways: Bool, ringingOn: Bool?) {
        self.screenTimeOn = screenTimeOn
        self.locationAlways = locationAlways
        self.ringingOn = ringingOn
    }

    /// Nil when the phone has no such permission.
    public func isOn(_ step: SetupStep) -> Bool? {
        switch step {
        case .screenTime: return screenTimeOn
        case .location: return locationAlways
        case .ringing: return ringingOn
        }
    }

    public var steps: [SetupStep] { SetupStep.allCases.filter { isOn($0) != nil } }

    public var missing: [SetupStep] { steps.filter { isOn($0) == false } }

    /// The step to ask now, or nil for the last page.
    public func next(skipped: Set<SetupStep>) -> SetupStep? { missing.first { !skipped.contains($0) } }
}

/// Which pairing is still being set up. It starts at pairing and ends on the last page, so a phone paired before
/// this build keeps opening on its status page, and one closed halfway continues where it was.
public enum SetupProgress {
    static let key = "setup.pendingDevice"

    public static func begin(deviceId: String, defaults: UserDefaults = .standard) {
        defaults.set(deviceId, forKey: key)
    }

    public static func isPending(deviceId: String?, defaults: UserDefaults = .standard) -> Bool {
        guard let deviceId, !deviceId.isEmpty else { return false }
        return defaults.string(forKey: key) == deviceId
    }

    public static func finish(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
    }
}
