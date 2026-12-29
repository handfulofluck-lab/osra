import Foundation

/// #669: stable accessibility identifiers for the OSRA Kids screens. The test bed's XCUITest driver taps by these
/// instead of by label, so one script runs in English and in Arabic. Nobody reads them and they are never
/// translated. The block screen is drawn by iOS from `ShieldConfiguration` and takes no identifiers.
public enum A11yID {
    // Pairing
    public static let pairServer = "pair.server"
    public static let pairCode = "pair.code"
    public static let pairName = "pair.name"
    public static let pairError = "pair.error"
    public static let pairButton = "pair.button"
    public static let pairTechnicalDetails = "pair.technicalDetails"

    // Setup, one permission at a time
    public static let setupAction = "setup.action"
    public static let setupSkip = "setup.skip"
    public static let setupFinish = "setup.finish"

    /// The button that turns on, from the last page, what is still off.
    public static func setupFix(_ step: SetupStep) -> String { "setup.fix.\(step.rawValue)" }

    // Status
    public static let statusPaired = "status.paired"
    public static let statusChildName = "status.childName"
    public static let statusServer = "status.server"
    public static let statusLastSynced = "status.lastSynced"
    public static let statusSyncNow = "status.syncNow"
    public static let statusSyncFailed = "status.syncFailed"
    public static let statusScreenTime = "status.screenTime"
    public static let statusScreenTimeButton = "status.screenTime.button"
    /// #880: the ringing permission row and its one button.
    public static let statusAlarmRinging = "status.alarmRinging"
    public static let statusAlarmRingingButton = "status.alarmRinging.button"
    public static let statusLocation = "status.location"
    public static let statusLocationButton = "status.location.button"
    public static let statusParentSettings = "status.parentSettings"
    public static let statusGroups = "status.groups"
    public static let statusAlwaysOpen = "status.alwaysOpen"
    public static let statusRepair = "status.repair"
    public static let statusTechnicalDetails = "status.technicalDetails"

    // Parent PIN (set after pairing, and the gate that asks the parent)
    public static let pinSetReason = "pin.setReason"
    public static let pinNew = "pin.new"
    public static let pinRepeat = "pin.repeat"
    public static let pinSetError = "pin.setError"
    public static let pinSave = "pin.save"
    public static let pinGate = "pin.gate"
    public static let pinGateMessage = "pin.gateMessage"
    public static let pinContinue = "pin.continue"
    /// The row that ends a Lock with the PIN (#2024).
    public static let pinUnlock = "pin.unlock"
    public static let pinClose = "pin.close"
    /// #760: the keyboard's twin of `pin.continue`. It must be a different identifier: two elements answering
    /// to `pin.continue` make every `app.buttons["pin.continue"]` tap ambiguous (escape suite, 24 Nov).
    public static let pinContinueKeyboard = "pin.continue.keyboard"
    // How long the PIN opens the phone (#2248)
    public static let pinOpenTitle = "pin.open.title"
    static func pinOpen(_ length: OpenLength) -> String { "pin.open.\(length.rawValue)" }
    public static let ringView = "ring.view"

    // SOS (#2030)
    public static let sosOpen = "sos.open"
    public static let sosHomeStatus = "sos.homeStatus"
    public static let sosTitle = "sos.title"
    public static let sosStart = "sos.start"
    public static let sosCancel = "sos.cancel"
    public static let sosRetry = "sos.retry"
    public static let sosClose = "sos.close"

    // Ask for help (#2031)
    public static let helpOpen = "help.open"
    public static let helpMessage = "help.message"
    public static let helpNext = "help.next"
    public static let helpSend = "help.send"
    public static let helpChange = "help.change"
    public static let helpSent = "help.sent"
    public static let helpProblem = "help.problem"
    public static let helpRetry = "help.retry"
    public static let helpSos = "help.sos"
    public static let helpTakeBack = "help.takeBack"
    public static let helpTakeBackConfirm = "help.takeBack.confirm"
    public static let helpTakeBackCancel = "help.takeBack.cancel"
    public static let helpClose = "help.close"

    // App groups
    public static let groupsNewName = "groups.new.name"
    public static let groupsNewChoose = "groups.new.choose"
    public static let groupsNewChosen = "groups.new.chosen"
    public static let groupsNewAdd = "groups.new.add"
    public static let groupsError = "groups.error"

    // Always-open apps (#1627)
    public static let alwaysOpenChosen = "alwaysOpen.chosen"
    public static let alwaysOpenChoose = "alwaysOpen.choose"
    public static let alwaysOpenRemove = "alwaysOpen.remove"
    public static let alwaysOpenError = "alwaysOpen.error"

    /// A control in one group's section, keyed by the group's id so a script can find a group it created.
    public static func group(_ id: String, _ part: GroupPart) -> String { "groups.\(id).\(part.rawValue)" }

    public enum GroupPart: String, CaseIterable {
        case blocked, chosen, change, delete
    }

    /// Every fixed identifier, for the uniqueness test.
    public static let all: [String] = [
        pairServer, pairCode, pairName, pairError, pairButton, pairTechnicalDetails,
        setupAction, setupSkip, setupFinish,
        statusPaired, statusChildName, statusServer, statusLastSynced, statusSyncNow, statusSyncFailed,
        statusScreenTime, statusScreenTimeButton, statusLocation, statusLocationButton, statusParentSettings,
        statusGroups, statusRepair,
        statusTechnicalDetails,
        pinSetReason, pinNew, pinRepeat, pinSetError, pinSave, pinGate, pinGateMessage, pinContinue, pinUnlock, pinClose, pinOpenTitle,
        ringView,
        sosOpen, sosHomeStatus, sosTitle, sosStart, sosCancel, sosRetry, sosClose,
        helpOpen, helpMessage, helpNext, helpSend, helpChange, helpSent, helpProblem, helpRetry, helpSos, helpTakeBack,
        helpTakeBackConfirm, helpTakeBackCancel, helpClose,
        groupsNewName, groupsNewChoose, groupsNewChosen, groupsNewAdd, groupsError,
        statusAlwaysOpen, alwaysOpenChosen, alwaysOpenChoose, alwaysOpenRemove, alwaysOpenError,
    ]
}
