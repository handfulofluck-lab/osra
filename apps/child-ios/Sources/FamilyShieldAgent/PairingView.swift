#if os(iOS)
import OSLog
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Pairing form (spec §14.2 iOS flow): server URL + 6-digit parent-issued code,
/// mirroring the Android agent's `PairingActivity`. On success the identity is
/// persisted to the shared app group so the Screen Time extensions and
/// `AlertReporter` can use it.
public struct PairingView: View {
    @State private var serverInput: String
    /// #634 G1: the store build's own server, if any; the field is then locked to it.
    private let builtInServer: URL?
    @State private var code: String = ""
    @State private var deviceName: String = ""
    @State private var errorMessage: String?
    @State private var pairing = false
    @State private var identity: AgentIdentity?
    /// A store build has its own server, so a parent never needs this; a test build has to be told one.
    @State private var showServer: Bool
    /// Called after a successful save so the host app can refresh its root state.
    var onPaired: (AgentIdentity) -> Void = { _ in }

    public init(defaultServer: String = "", builtInServer: URL? = PairingServerField.builtIn(),
                onPaired: @escaping (AgentIdentity) -> Void = { _ in }) {
        // Pre-fill with the previously used server (if any) so re-pairing is fast; a store build shows its own.
        // Pictures for the help videos (osra#2658): "code|name|text id|busy". Never merged.
        let pic = ProcessInfo.processInfo.environment["OSRA_PIC"]?.components(separatedBy: "|")
        let ownServer = pic == nil ? builtInServer : URL(string: "https://example.invalid")
        if let pic, pic.count == 4 {
            _code = State(initialValue: pic[0])
            _deviceName = State(initialValue: pic[1])
            _errorMessage = State(initialValue: pic[2].isEmpty ? nil : L10n.tr(pic[2]))
            _pairing = State(initialValue: pic[3] == "1")
        }
        self.builtInServer = ownServer
        _serverInput = State(initialValue: PairingServerField.field(builtIn: ownServer, previous: defaultServer).value)
        _showServer = State(initialValue: ownServer == nil)
        self.onPaired = onPaired
    }

    public var body: some View {
        SetupPage(stage: .childPhone, title: L10n.tr("setup_connect_title")) {
            // Plan 2.7: after the claim, nothing is paired until the parent taps Allow on their phone.
            Text(pairing ? L10n.tr("pair_waiting") : L10n.tr("pair_hint"))
                .foregroundStyle(BrandColors.muted)
            // Placeholder follows the layout direction (right in Arabic); typed digits stay
            // visibly LTR ASCII inside the UIKit field.
            ZStack(alignment: .leading) {
                if code.isEmpty {
                    Text(L10n.tr("pair_code_field"))
                        .foregroundStyle(BrandColors.muted)
                        .allowsHitTesting(false)
                }
                PairingCodeField(
                    text: code,
                    onAccept: { value in
                        code = value
                        errorMessage = nil
                    },
                    onReject: {
                        errorMessage = PairingClient.message(for: PairingError.invalidCode)
                    }
                )
                .fixedSize(horizontal: false, vertical: true)
            }
            .setupField()
            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier(A11yID.pairError)
            }
            TextField(L10n.tr("pair_name_field"), text: $deviceName,
                      prompt: Text(L10n.tr("pair_name_field")).foregroundColor(BrandColors.muted))
                .textInputAutocapitalization(.words)
                .accessibilityIdentifier(A11yID.pairName)
                .setupField()
            DisclosureGroup(L10n.tr("status_technical_details"), isExpanded: $showServer) {
                serverField
            }
            .accessibilityIdentifier(A11yID.pairTechnicalDetails)
        } actions: {
            Button(pairing ? L10n.tr("pair_button_busy") : L10n.tr("setup_connect_button")) {
                Task { await pair() }
            }
            .buttonStyle(SetupPrimaryButtonStyle())
            .disabled(pairing || !PairingCodeInput.isValidForSubmit(code))
            .accessibilityIdentifier(A11yID.pairButton)
        }
    }

    private var serverField: some View {
        TextField(L10n.tr("pair_server_field"), text: $serverInput)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .disableAutocorrection(true)
            .disabled(builtInServer != nil)
            .accessibilityIdentifier(A11yID.pairServer)
            .setupField()
    }

    /// Validates input, claims the code, persists the identity and reports success.
    private func pair() async {
        guard let baseURL = PairingServerField.serverToPair(builtIn: builtInServer, typed: serverInput) else {
            errorMessage = PairingClient.message(for: PairingError.invalidServerURL)
            return
        }
        guard PairingCodeInput.isValidForSubmit(code) else {
            errorMessage = PairingClient.message(for: PairingError.invalidCode)
            return
        }
        pairing = true
        errorMessage = nil
        defer { pairing = false }
        do {
            let client = PairingClient()
            let claimed = try await client.claim(baseURL: baseURL, code: code, deviceName: deviceName)
            guard AgentIdentityStore.saveNewPairing(claimed) else {
                // The family reads a plain sentence; the technical cause goes to the log (Bureau review, 12 Nov).
                Logger(subsystem: "com.osratech.child", category: "pairing")
                    .error("Failed to persist identity: shared app group is unavailable. Verify app group provisioning.")
                errorMessage = L10n.tr("pair_error_save")
                return
            }
            identity = claimed
            onPaired(claimed)
        } catch {
            errorMessage = PairingClient.message(for: error)
        }
    }
}

/// Root switch for the host app: status + re-pair when already paired,
/// the pairing form otherwise.
public struct AgentRootView: View {
    @State private var identity: AgentIdentity?
    @State private var showRepair = false
    @State private var pinConfigured = ParentPinStore.isConfigured
    @State private var askingRepairPin = false
    /// #2024: something is on that the parent PIN can end.
    @State private var pinUnlockOffered = PinUnlock.isOffered
    @State private var askingUnlockPin = false
    /// Between pairing and the last setup page: the permissions are asked one at a time.
    @State private var settingUp = false
    /// The app was opened on a phone that is already connected, so the child may be alone with it.
    @State private var reopened = false
    @State private var locationGrant: LocationGrant = .noAccess
    @State private var locationAction: LocationPermissionAction = .hidden
    /// #602: when the rules were last synced, and the Sync now button's state.
    @State private var syncedAt: Date? = Date()
    @State private var syncing = false
    /// When the app last drained and synced, so a resume right after a launch does not do it twice.
    @State private var lastRefresh: Date = .distantPast
    @State private var syncFailed = false
    /// What a parent needs sits closed at the bottom, so the page is the child's.
    @State private var showParentSettings = false
    @StateObject private var ring = RingController.shared
    /// #2030: the child's SOS. Its screen covers whatever this view shows, so a ring cannot take Cancel away.
    @StateObject private var sos = SosController.shared
    @State private var showSos = false
    /// #2031: hidden until the server says it is on.
    @StateObject private var help = HelpRequestController.shared
    /// #880: the ringing permission, asked here rather than cold at the first ring.
    @StateObject private var alarmPermission = AlarmRingingPermission(authorizer: AlarmRingingAuthorizer.alarmKit())
    #if canImport(ManagedSettings) && canImport(FamilyControls) && canImport(DeviceActivity)
    @StateObject private var screenTime = ScreenTimePermission(authorizer: FamilyControlsAuthorizer())
    #endif

    public init() {}

    public var body: some View {
        Group {
            if ring.requiresPin {
                // #760 device row: reopening the app during an active alarm must show the ring/PIN
                // screen, not the Status screen behind a full-screen cover that may not re-present.
                RingView(controller: ring)
            } else {
                NavigationStack {
                    if identity != nil, !showRepair, !pinConfigured {
                        // ADR-0037: a parent PIN is set right after pairing, and once on a phone paired before this build.
                        PinSetupView { pinConfigured = true }
                            .environment(\.setupSos, setupSos)
                    } else if identity != nil, !showRepair, settingUp {
                        SetupStepsView(state: setupState, copy: setupCopy, onAction: allow) {
                            SetupProgress.finish()
                            settingUp = false
                        }
                        .environment(\.setupSos, setupSos)
                    } else if let identity, !showRepair {
                        Form {
                            SosHomeSection(sos: sos) {
                                sos.start()
                                showSos = true
                            }
                            if pinUnlockOffered { PinUnlockSection { askingUnlockPin = true } }
                            HelpHomeSection(help: help) { help.isOpen = true }
                            Section {
                                TimelineView(.periodic(from: .now, by: 60)) { context in
                                    PairedCard(state: SyncStatus.state(syncedAt: syncedAt, now: context.date),
                                               now: context.date, syncing: syncing, syncFailed: syncFailed) {
                                        Task {
                                            await syncNow()
                                            await confirmRemovalWhileOpen()
                                        }
                                    }
                                }
                            }
                            #if canImport(ManagedSettings) && canImport(FamilyControls) && canImport(DeviceActivity)
                            Section {
                                ScreenTimeGrantRows(row: screenTime.row) {
                                    Task {
                                        // Approved: fetch and apply the parent's rules now, not at the next open.
                                        if await screenTime.request() { _ = await RuleSyncer.syncNow() }
                                        await LocationController.shared.reportGrant()
                                    }
                                }
                                if let error = screenTime.errorMessage {
                                    Text(error).foregroundStyle(.red)
                                }
                            }
                            #endif
                            // #880: the ringing permission, next to Screen Time and before any ring. A child who
                            // closes the system prompt gets nothing when a parent rings, and the parent believes
                            // the phone is ringing — so the ask is here, in words that say why, and a refusal
                            // leaves this row with the one route that fixes it.
                            if let alarmRow = alarmPermission.row {
                                Section {
                                    Text(alarmRow.body)
                                        .accessibilityIdentifier(A11yID.statusAlarmRinging)
                                    Button(alarmRow.buttonTitle) {
                                        Task {
                                            switch alarmRow.action {
                                            case .ask:
                                                if !(await alarmPermission.request()) { Self.openSettings() }
                                            case .openSettings:
                                                Self.openSettings()
                                            }
                                        }
                                    }
                                    .accessibilityIdentifier(A11yID.statusAlarmRingingButton)
                                }
                            }
                            Section {
                                LocationGrantRows(grant: locationGrant, action: locationAction) {
                                    LocationController.shared.requestPermission()
                                    locationAction = LocationController.shared.permissionAction
                                }
                            }
                            // ADR-0037, as on Android: re-pairing needs the parent PIN.
                            ParentSettingsSection(identity: identity, isOpen: $showParentSettings) { askingRepairPin = true }
                        }
                        .navigationTitle(L10n.tr("pair_section_title"))
                        .toolbar { OsraMarkToolbarItem() }
                        .modifier(PinUnlockHost(offered: $pinUnlockOffered, asking: $askingUnlockPin))
                        .sheet(isPresented: $askingRepairPin) {
                            NavigationStack {
                                PinGateView(title: L10n.tr("repair_title")) {
                                    askingRepairPin = false
                                    showParentSettings = false
                                    showRepair = true
                                }
                            }
                        }
                    } else {
                        PairingView(
                            defaultServer: identity?.apiBaseURL.absoluteString ?? "",
                            onPaired: { newIdentity in
                                identity = newIdentity
                                reopened = false
                                showRepair = false
                                SetupProgress.begin(deviceId: newIdentity.deviceId)
                                settingUp = true
                                pinConfigured = ParentPinStore.isConfigured
                                Task {
                                    // Ask for notification authorization at pairing. Without this, a background
                                    // ring push is silently dropped because OSRA Kids has no Notifications row
                                    // in Settings (#760 device row).
                                    await RingNotifier.requestPermission()
                                    let synced = await RuleSyncer.syncNow()
                                    await LocationController.shared.apply(synced)
                                    await LocationController.shared.reportGrant()
                                }
                                // A new device id: ask iOS for the token again so it is uploaded for this pairing.
                                UIApplication.shared.registerForRemoteNotifications()
                            }
                        )
                    }
                }
            }
        }
        .fullScreenCover(isPresented: $showSos) {
            SosView(sos: sos) { showSos = false }
        }
        .sheet(isPresented: $help.isOpen) {
            HelpRequestView(help: help, sos: sos) { help.isOpen = false }
        }
        .onAppear {
            identity = AgentIdentityStore.load()
            reopened = false
            pinConfigured = ParentPinStore.isConfigured
            settingUp = SetupProgress.isPending(deviceId: identity?.deviceId)
            locationGrant = LocationController.shared.grant
            locationAction = LocationController.shared.permissionAction
            #if canImport(UIKit)
            LocationController.shared.openSettings = {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            #endif
        }
        // On open: drain the command queue, then fetch the rules (5.5 PR C, D). A failed sync keeps the last
        // stored rules in force. A wake push drains the queue the same way (`OSRAAgentAppDelegate`).
        .task {
            lastRefresh = Date()
            let drained = await CommandDrainer.drainNow()
            if drained.consentWithdrawn { await LocationController.shared.stopForConsent() }
            let synced = await RuleSyncer.syncNow()
            await LocationController.shared.apply(synced)
            await LocationController.shared.flush()
            // ADR-0034 A6: each app open also sends the capability report.
            await LocationController.shared.reportGrant()
            leaveIfUnpaired()
            Task { await refreshHelp() } // its own task: the line below can wait a minute
            await confirmRemovalWhileOpen()
        }
        // The grant changes in Settings or at the prompt; the controller reports it, the screen shows it.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            locationGrant = LocationController.shared.grant
            locationAction = LocationController.shared.permissionAction
            #if canImport(ManagedSettings) && canImport(FamilyControls) && canImport(DeviceActivity)
            screenTime.refresh()
            #endif
            // #880: the child may have turned the Alarms permission on (or off) in Settings while we were away.
            alarmPermission.refresh()
            sos.resume() // #2030: an SOS that is still waiting goes first
            // #690: iOS keeps a backgrounded app alive for hours, so the revocation check runs on resume too.
            Task { await refreshAfterResume() }
            Task { await refreshHelp() }
        }
    }

    /// Coming back to the front does what an app open does: drain, sync, and leave if the parent removed this
    /// phone (`device_revoked` unpairs it, then `leaveIfUnpaired` shows pairing).
    private func refreshAfterResume() async {
        guard ResumeRefresh.shouldRefresh(paired: identity != nil, syncing: syncing, last: lastRefresh, now: Date()) else { return }
        lastRefresh = Date()
        await syncNow()
        await confirmRemovalWhileOpen()
    }

    /// A first "removed" answer needs a second one a minute later (`DeviceRevocation`).
    private func confirmRemovalWhileOpen() async {
        await DeviceRevocation.confirmWhileOpen()
        leaveIfUnpaired()
    }

    /// #2031: this answer can be the first one that says "removed", so it leads to the pairing screen too.
    private func refreshHelp() async {
        await help.refreshWhileOpen()
        leaveIfUnpaired()
    }

    /// #602 item 4: what an app open does, on demand (a push wake can take minutes in the background).
    private func syncNow() async {
        // Pictures for the help videos (osra#2658): no server here, so the page of a synced phone. Never merged.
        if ProcessInfo.processInfo.environment["OSRA_PIC_ON"] != nil { syncedAt = Date(); syncFailed = false; return }
        syncing = true
        syncFailed = false
        defer { syncing = false }
        let drained = await CommandDrainer.drainNow()
        if drained.consentWithdrawn { await LocationController.shared.stopForConsent() }
        let synced = await RuleSyncer.syncNow()
        await LocationController.shared.apply(synced)
        await LocationController.shared.reportGrant()
        syncFailed = !SyncStatus.succeeded(synced)
        syncedAt = RuleStore.syncedAt()
        leaveIfUnpaired()
    }

    /// #690: the parent removed this phone during a drain or sync, so the pairing is gone; show pairing.
    private func leaveIfUnpaired() {
        guard identity != nil, AgentIdentityStore.load() == nil else { return }
        identity = nil
        syncFailed = false
        pinConfigured = ParentPinStore.isConfigured
        help.forget() // #2031: nothing of the old family waits for the next one
        SetupProgress.finish()
        settingUp = false
    }

    private var setupSos: SetupSos? {
        guard reopened else { return nil }
        return SetupSos(phase: sos.homePhase) {
            sos.start()
            showSos = true
        }
    }

    private var setupState: SetupState {
        var screenTimeOn = false
        #if canImport(ManagedSettings) && canImport(FamilyControls) && canImport(DeviceActivity)
        screenTimeOn = screenTime.status == .approved
        #endif
        return SetupState(screenTimeOn: screenTimeOn,
                          locationAlways: locationAction == .hidden,
                          ringingOn: alarmPermission.available ? alarmPermission.status == .approved : nil)
    }

    /// The words are those of the status page, so each permission is explained in one way only.
    private func setupCopy(_ step: SetupStep) -> SetupStepCopy {
        switch step {
        case .screenTime:
            var row = ScreenTimeRow.of(.notDetermined)
            var error: String?
            #if canImport(ManagedSettings) && canImport(FamilyControls) && canImport(DeviceActivity)
            row = screenTime.row
            error = screenTime.errorMessage
            #endif
            return SetupStepCopy(title: ScreenTimeRow.buttonTitle, body: row.footer,
                                 button: ScreenTimeRow.buttonTitle, error: error)
        case .location:
            return SetupStepCopy(title: L10n.tr("location_allow"), body: L10n.tr(locationAction.explanationKey),
                                 button: locationAction.buttonTitle ?? L10n.tr("location_allow"))
        case .ringing:
            let row = alarmPermission.row
            return SetupStepCopy(title: L10n.tr("alarm_setup_button"), body: row?.body ?? L10n.tr("alarm_setup_body"),
                                 button: row?.buttonTitle ?? L10n.tr("alarm_setup_button"))
        }
    }

    private func allow(_ step: SetupStep) {
        switch step {
        case .screenTime:
            #if canImport(ManagedSettings) && canImport(FamilyControls) && canImport(DeviceActivity)
            Task {
                // Approved: fetch and apply the parent's rules now, not at the next open.
                if await screenTime.request() { _ = await RuleSyncer.syncNow() }
                await LocationController.shared.reportGrant()
            }
            #endif
        case .location:
            LocationController.shared.requestPermission()
            locationAction = LocationController.shared.permissionAction
        case .ringing:
            if alarmPermission.row?.action == .openSettings {
                Self.openSettings()
            } else {
                Task { await alarmPermission.request() }
            }
        }
    }

    /// #880: the only route back from a refusal. Nothing else in the app may re-ask once iOS has been told no.
    private static func openSettings() {
        #if os(iOS)
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
        #endif
    }
}

/// The home page's one big answer: this phone is paired, and when it last heard from OSRA (#602).
struct PairedCard: View {
    let state: SyncStatus.State
    let now: Date
    let syncing: Bool
    let syncFailed: Bool
    let onSync: () -> Void
    @ScaledMetric(relativeTo: .title2) private var tickSize: CGFloat = 76

    /// A tick must not say "all fine" on a phone that has heard nothing for a while.
    private var stale: Bool {
        if case .stale = state { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: stale ? "exclamationmark" : "checkmark")
                .font(.system(size: min(tickSize, 110) * 0.5, weight: .bold))
                .foregroundStyle(stale ? Color.black : BrandColors.onPrimary)
                .frame(width: min(tickSize, 110), height: min(tickSize, 110))
                .background(stale ? Color.orange : BrandColors.primary, in: Circle())
                .accessibilityHidden(true) // the two lines below say it
            Text(L10n.tr("status_paired"))
                .font(.title2.bold())
                .accessibilityIdentifier(A11yID.statusPaired)
            Text(SyncStatus.text(state, now: now))
                .font(.subheadline)
                .foregroundStyle(stale ? Color.primary : Color.secondary)
                .accessibilityIdentifier(A11yID.statusLastSynced)
            Button(action: onSync) {
                Label(syncing ? L10n.tr("status_syncing") : L10n.tr("status_sync_now"),
                      systemImage: "arrow.triangle.2.circlepath")
                    .frame(minHeight: 44)
            }
            .buttonStyle(.borderless) // otherwise the whole card is the button
            .disabled(syncing)
            .accessibilityIdentifier(A11yID.statusSyncNow)
            if syncFailed {
                Text(L10n.tr("status_sync_failed")).foregroundStyle(.red)
                    .accessibilityIdentifier(A11yID.statusSyncFailed)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }
}

/// Screen Time on the home page: the line and, while iOS has not allowed it, the button that asks.
/// The design pictures draw this same view, so they show the button a child sees.
struct ScreenTimeGrantRows: View {
    let row: ScreenTimeRow
    let onTurnOn: () -> Void

    var body: some View {
        GrantLine(title: L10n.tr("screen_time"), value: row.value, icon: "hourglass",
                  fix: row.showsButton ? row.footer : nil)
            .accessibilityIdentifier(A11yID.statusScreenTime)
        if row.showsButton {
            Button(ScreenTimeRow.buttonTitle, action: onTurnOn)
                .accessibilityIdentifier(A11yID.statusScreenTimeButton)
        }
    }
}

/// Location on the home page, the same way.
struct LocationGrantRows: View {
    let grant: LocationGrant
    let action: LocationPermissionAction
    let onFix: () -> Void

    var body: some View {
        GrantLine(title: L10n.tr("location"), value: value, icon: "location",
                  fix: grant == .background ? nil : L10n.tr(action.explanationKey))
            .accessibilityIdentifier(A11yID.statusLocation)
        if let title = action.buttonTitle {
            Button(title, action: onFix)
                .accessibilityIdentifier(A11yID.statusLocationButton)
        }
    }

    private var value: String {
        switch grant {
        case .background: return L10n.tr("location_always")
        case .whileInUse: return L10n.tr("location_while_in_use")
        case .noAccess: return L10n.tr("location_off")
        }
    }
}

/// One permission on one line. The explanation is there only while something needs fixing.
struct GrantLine: View {
    let title: String
    let value: String
    let icon: String
    let fix: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent {
                Text(value)
            } label: {
                Label(title, systemImage: icon)
            }
            if let fix {
                Text(fix).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// App groups, pairing again and the support details, closed until a parent opens them. Opening shows; it changes
/// nothing: the groups and pairing again still ask for the parent PIN (ADR-0037).
struct ParentSettingsSection: View {
    let identity: AgentIdentity
    @Binding var isOpen: Bool
    let onRepair: () -> Void
    /// #661: the server address is for support, so it sits closed at the bottom of the screen.
    @State private var showTechnicalDetails = false

    var body: some View {
        Section {
            Button { isOpen.toggle() } label: {
                HStack {
                    Label(L10n.tr("status_parent_settings"), systemImage: "gearshape")
                    Spacer()
                    Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .foregroundStyle(.primary)
            .accessibilityIdentifier(A11yID.statusParentSettings)
            if isOpen {
                // #602: the child's name, never a raw id; the device id is not shown at all.
                if let name = identity.childName {
                    LabeledContent(L10n.tr("status_child_name"), value: name)
                        .accessibilityIdentifier(A11yID.statusChildName)
                }
                #if canImport(ManagedSettings) && canImport(FamilyControls) && canImport(DeviceActivity)
                NavigationLink(L10n.tr("groups")) {
                    PinProtectedPage(title: L10n.tr("groups")) { AppGroupsView() }
                }
                .accessibilityIdentifier(A11yID.statusGroups)
                NavigationLink(L10n.tr("always_open")) {
                    PinProtectedPage(title: L10n.tr("always_open")) { AlwaysOpenView() }
                }
                .accessibilityIdentifier(A11yID.statusAlwaysOpen)
                #endif
                Button(L10n.tr("repair_button"), action: onRepair)
                    .accessibilityIdentifier(A11yID.statusRepair)
                DisclosureGroup(L10n.tr("status_technical_details"), isExpanded: $showTechnicalDetails) {
                    LabeledContent(L10n.tr("status_server"), value: identity.apiBaseURL.absoluteString)
                        .accessibilityIdentifier(A11yID.statusServer)
                }
                .accessibilityIdentifier(A11yID.statusTechnicalDetails)
            }
        } footer: {
            // The longer explanations, which the child's part of the page no longer repeats.
            if isOpen {
                VStack(alignment: .leading, spacing: 8) {
                    #if canImport(ManagedSettings) && canImport(FamilyControls) && canImport(DeviceActivity)
                    Text(L10n.tr("groups_status_footer"))
                    Text(L10n.tr("always_open_status_footer"))
                    #endif
                    Text(L10n.tr("location_footer"))
                    Text(L10n.tr("status_sync_note"))
                }
            }
        }
    }
}

#if canImport(ManagedSettings) && canImport(FamilyControls) && canImport(DeviceActivity)
/// The PIN first, then the parent's page (ADR-0037): the app groups, and the always-open apps (#1627).
struct PinProtectedPage<Page: View>: View {
    let title: String
    @ViewBuilder let page: () -> Page
    @State private var unlocked = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if unlocked {
                page()
            } else {
                PinGateView(title: title) { unlocked = true }
            }
        }
        // Relocks when the app leaves the screen, so a parent cannot leave the page open by accident.
        .onChange(of: scenePhase) { phase in
            if phase == .background { unlocked = false }
        }
    }
}
#endif
#endif
