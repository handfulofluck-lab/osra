// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appName => 'OSRA';

  @override
  String get deleteAccountTitle => 'Delete account';

  @override
  String get deleteAccountFamilyWarning =>
      'This deletes your whole family: every child, every device and every other parent. It cannot be undone.';

  @override
  String get deleteAccountSelfWarning =>
      'This deletes your account and signs you out. The family and its children stay.';

  @override
  String get deleteAccountFamilyStopsTitle => 'What is deleted';

  @override
  String get deleteAccountFamilyStopsData =>
      'Every child\'s data: location history, app and web activity, and chat scans.';

  @override
  String get deleteAccountFamilyStopsDevices =>
      'Every paired device is unlinked, and OSRA Kids stops monitoring.';

  @override
  String get deleteAccountFamilyStopsParents =>
      'Every parent\'s account, including yours.';

  @override
  String get deleteAccountSelfStopsTitle => 'What is deleted';

  @override
  String get deleteAccountSelfStopsAccount =>
      'Your account and your sign-in. The family keeps working without you.';

  @override
  String get deleteAccountSelfStopsFamilyKept =>
      'The children stay monitored by the rest of the family.';

  @override
  String deleteAccountTypeEmail(String email) {
    return 'Type your email to confirm: $email';
  }

  @override
  String get deleteAccountTypeHint => 'Deletion has no undo.';

  @override
  String get deleteAccountSubmit => 'Delete account';

  @override
  String get deleteAccountBusy => 'Deleting…';

  @override
  String get deleteAccountPasswordRequired =>
      'Enter your password. A code alone cannot delete an account.';

  @override
  String get deleteAccountReauthFailed =>
      'That password or code was not accepted. Nothing was deleted.';

  @override
  String get deleteAccountConsentHeld =>
      'You hold consent records for a child in another family, so this account cannot be deleted yet.';

  @override
  String get deleteAccountOnlyOwner =>
      'Only the family owner can delete the family.';

  @override
  String get deleteAccountOwnerMustUseFamily =>
      'This account owns the family, so use the family deletion instead.';

  @override
  String get deleteAccountLoadFailed =>
      'Could not load your family. Check your connection and try again.';

  @override
  String get deleteAccountFailed =>
      'Couldn\'t delete your account. Check your connection and try again.';

  @override
  String get cancel => 'Cancel';

  @override
  String get save => 'Save';

  @override
  String get add => 'Add';

  @override
  String get continueLabel => 'Continue';

  @override
  String get close => 'Close';

  @override
  String get tryAgain => 'Try again';

  @override
  String get retry => 'Retry';

  @override
  String get dismiss => 'Dismiss';

  @override
  String get system => 'System';

  @override
  String get light => 'Light';

  @override
  String get dark => 'Dark';

  @override
  String get english => 'English';

  @override
  String get arabic => 'العربية';

  @override
  String get unknown => 'Unknown';

  @override
  String get never => 'never';

  @override
  String get timeUnknown => 'time unknown';

  @override
  String get saving => 'Saving…';

  @override
  String minutesShort(int minutes) {
    return '$minutes min';
  }

  @override
  String get appTagline => 'OSRA — parental control for your family';

  @override
  String get serverLabel => 'Server';

  @override
  String get serverHint => 'http://host:port';

  @override
  String serverShown(String url) {
    return 'Server: $url';
  }

  @override
  String get invalidServer =>
      'Enter a valid server, e.g. http://192.168.1.5:3000';

  @override
  String get emailLabel => 'Email';

  @override
  String get passwordLabel => 'Password';

  @override
  String get accountPasswordLabel => 'OSRA account password';

  @override
  String get accountPasswordNotPin => 'Not the parent PIN.';

  @override
  String get mfaLoginStepTitle => 'Enter your 6-digit code';

  @override
  String get mfaLoginStepBody =>
      'Two-step verification is on for this account. Open your authenticator app and enter the code it shows for OSRA.';

  @override
  String get mfaLoginVerify => 'Verify';

  @override
  String get mfaLoginBack => 'Use a different account';

  @override
  String get mfaLoginCodeWrong =>
      'That code didn\'t work. Enter the newest code from your app.';

  @override
  String get signIn => 'Sign in';

  @override
  String get createAccount => 'Create account';

  @override
  String get consentRequired => 'To create an account, please tick this box.';

  @override
  String get familyNameLabel => 'Family name';

  @override
  String get yourNameLabel => 'Your name';

  @override
  String get regionLabel => 'Region';

  @override
  String get regionUS => 'United States';

  @override
  String get regionEU => 'European Union';

  @override
  String get regionUK => 'United Kingdom';

  @override
  String get regionOther => 'Other';

  @override
  String get register => 'Register';

  @override
  String get registerFieldsHint =>
      'Uses the email and password above. The password needs at least 12 characters.';

  @override
  String get registerPasswordTooShort =>
      'The password is too short. Use at least 12 characters.';

  @override
  String get registerNamesRequired => 'Enter your name and a family name.';

  @override
  String get registerEmailTaken =>
      'An account with this email already exists. Sign in instead, or use another email.';

  @override
  String get authEmailInvalid => 'Enter a valid email address.';

  @override
  String get authFieldsInvalid =>
      'Some details were not accepted. Check the form and try again.';

  @override
  String get familyMapTooltip => 'Family map';

  @override
  String get alertsTooltip => 'Alerts';

  @override
  String get familyMembersMenu => 'Family members';

  @override
  String get appearanceMenu => 'Appearance';

  @override
  String get digestPreferencesMenu => 'Digest preferences';

  @override
  String get settingsTitle => 'Settings';

  @override
  String get settingsGroupLanguage => 'Language and appearance';

  @override
  String get settingsGroupSecurity => 'Security';

  @override
  String get settingsGroupAccount => 'Account';

  @override
  String get settingsSignOut => 'Sign out';

  @override
  String get settingsSignOutAll => 'Sign out of all devices';

  @override
  String get settingsValueOn => 'On';

  @override
  String get settingsValueOff => 'Off';

  @override
  String get settingsSignOutAllTitle => 'Sign out of all devices?';

  @override
  String get settingsSignOutAllBody =>
      'You will have to sign in again on every device that uses your account, including this one.';

  @override
  String get settingsSignOutAllConfirm => 'Sign out everywhere';

  @override
  String get settingsSecurityCardTitle => 'Finish securing your account';

  @override
  String get settingsSecurityCardLine => 'Two-step verification is off';

  @override
  String get settingsSecurityCardButton => 'Turn on';

  @override
  String get settingsTimeZone => 'Time zone';

  @override
  String get signOutTooltip => 'Sign out';

  @override
  String get familyLoadFailed =>
      'Couldn\'t load your family. Check your connection and try again.';

  @override
  String get noChildrenYet => 'No children yet — tap \"Add child\"';

  @override
  String get addChild => 'Add child';

  @override
  String get statusOnline => 'online';

  @override
  String get statusOffline => 'offline';

  @override
  String get noLocationYet => 'No location yet';

  @override
  String childLocationAtPlace(String place) {
    return 'At $place';
  }

  @override
  String childLocationNearPlace(String place) {
    return 'Near $place';
  }

  @override
  String get screenTime => 'Screen time';

  @override
  String screenTimeValue(int minutes, int limit) {
    String _temp0 = intl.Intl.pluralLogic(
      limit,
      locale: localeName,
      other: '$limit min',
      zero: '— min',
    );
    return '$minutes / $_temp0';
  }

  @override
  String liveActivityToday(String app, int minutes) {
    return '$app · ${minutes}m today';
  }

  @override
  String wellbeingScore(int score) {
    return 'Wellbeing $score/100';
  }

  @override
  String get wellbeingUsage => 'usage';

  @override
  String get wellbeingSocial => 'social';

  @override
  String get wellbeingSafety => 'safety';

  @override
  String get paused => 'Paused';

  @override
  String get internet => 'Internet';

  @override
  String get internetPausing => 'Pausing internet…';

  @override
  String get internetResuming => 'Resuming internet…';

  @override
  String get internetPauseConfirmed => 'Internet paused';

  @override
  String get internetResumeConfirmed => 'Internet resumed';

  @override
  String get internetPausePartial => 'Paused on some devices';

  @override
  String get internetResumePartial => 'Resumed on some devices';

  @override
  String get internetPauseUnconfirmed => 'Pause not confirmed';

  @override
  String get internetResumeUnconfirmed => 'Resume not confirmed';

  @override
  String get internetConfirmAll => 'Confirmed on all devices';

  @override
  String internetConfirmCount(int done, int total) {
    return 'Confirmed on $done of $total devices';
  }

  @override
  String internetExcluded(String device) {
    return '$device is not included';
  }

  @override
  String internetUnavailable(String device) {
    return '$device has not confirmed yet';
  }

  @override
  String internetWaitingOn(String device) {
    return 'Waiting for $device to confirm';
  }

  @override
  String internetNotConfirmed(String device) {
    return '$device did not confirm';
  }

  @override
  String pauseInternetTitle(String name) {
    return 'Pause internet for $name?';
  }

  @override
  String resumeInternetTitle(String name) {
    return 'Resume internet for $name?';
  }

  @override
  String get pauseInternetBody =>
      'Websites and apps that need the internet stop working until you resume. On phones and tablets, apps on your “Always allowed” list keep working. On iPhone and iPad, all other apps except Phone close too.';

  @override
  String get internetRetryPause => 'Send pause to all devices again';

  @override
  String get internetRetryResume => 'Send resume to all devices again';

  @override
  String get internetRetryPauseSentence => 'Send pause to all devices again.';

  @override
  String get internetRetryResumeSentence => 'Send resume to all devices again.';

  @override
  String get resumeInternetBody => 'Saved app and website rules still apply.';

  @override
  String get pause => 'Pause';

  @override
  String get resume => 'Resume';

  @override
  String get internetChangeFailed =>
      'Couldn\'t change internet access. Check your connection and try again.';

  @override
  String get parentalConsent => 'Parental consent';

  @override
  String get childDetails => 'Child details';

  @override
  String get consentNotice =>
      'Before you add a child, we need to confirm that you are their parent or guardian.';

  @override
  String get consentMethodLabel => 'Consent method';

  @override
  String get jurisdictionLabel => 'Where does your family live?';

  @override
  String get childNameLabel => 'Child name';

  @override
  String get birthDateLabel => 'Date of birth';

  @override
  String get birthDateHelp => 'OSRA\'s age rules use this date.';

  @override
  String get birthDateRequired =>
      'Choose your child\'s date of birth. OSRA is for children under 18.';

  @override
  String get birthDateMissing => 'Date of birth missing';

  @override
  String get childFallback => 'Child';

  @override
  String get tabOverview => 'Overview';

  @override
  String get tabApps => 'Apps';

  @override
  String get tabSocial => 'Social';

  @override
  String get tabLocation => 'Location';

  @override
  String get tabAlerts => 'Alerts';

  @override
  String get reportsTooltip => 'Reports';

  @override
  String get searchSafetyTooltip => 'Search & web safety';

  @override
  String get editRules => 'Edit rules';

  @override
  String bornOn(String date) {
    return 'Born $date';
  }

  @override
  String get socialMonitoringTitle => 'Social monitoring';

  @override
  String get devices => 'Devices';

  @override
  String get pairADevice => 'Pair a device';

  @override
  String get noDevicesRegistered => 'No devices registered';

  @override
  String get renameDevice => 'Rename device';

  @override
  String get renameDeviceTitle => 'Rename device';

  @override
  String get deviceNameLabel => 'Device name';

  @override
  String get deviceNameHint => 'e.g. School phone';

  @override
  String get deviceNameHelper => 'Only you and your co-parent see this name.';

  @override
  String deviceNameUseModel(String model) {
    return 'Use model name ($model)';
  }

  @override
  String get deviceNameEmpty => 'Enter a name for the device.';

  @override
  String deviceNameTooLong(int max) {
    return 'Use up to $max characters.';
  }

  @override
  String get renameDeviceSuccess => 'Device renamed';

  @override
  String get renameDeviceFailed =>
      'Couldn\'t rename the device. Check your internet connection and try again.';

  @override
  String get removeDevice => 'Remove device';

  @override
  String removeDeviceConfirmTitle(String device) {
    return 'Remove $device?';
  }

  @override
  String get removeDeviceConfirmBody =>
      'This phone will stop being protected. To use it again, you must pair it again.';

  @override
  String removeDeviceSuccess(String device) {
    return '$device was removed.';
  }

  @override
  String get removeDeviceFailed =>
      'Couldn\'t remove the device. Check your connection and try again.';

  @override
  String lastSeenLabel(String time) {
    return 'Last seen: $time';
  }

  @override
  String get deliveryStatus => 'Delivery status';

  @override
  String get ring => 'Ring';

  @override
  String get lock => 'Lock';

  @override
  String get unlock => 'Unlock';

  @override
  String get pauseNet => 'Pause net';

  @override
  String get resumeNet => 'Resume net';

  @override
  String get checkingCommandDelivery => 'Checking command delivery…';

  @override
  String get commandDeliveryUnavailable => 'Command delivery unavailable';

  @override
  String get noCommandsYet => 'No commands yet';

  @override
  String latestCommand(String type, String status, String time) {
    return 'Latest: $type · $status · $time';
  }

  @override
  String get bonusTime => 'Bonus time';

  @override
  String get extraScreenTimeToday => 'Extra screen time today only';

  @override
  String bonusGranted(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '+$minutes extra minutes granted today',
      one: '+1 extra minute granted today',
    );
    return '$_temp0';
  }

  @override
  String get bonusFailed =>
      'Couldn\'t add bonus time. Check your connection and try again.';

  @override
  String get windDown => 'Wind down';

  @override
  String get windDownBody =>
      'The device shows a soft bedtime warning, then locks.';

  @override
  String get windDownSubtitle => 'Soft warning, then the screen locks';

  @override
  String windDownConfirm(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: 'Screen will lock in $minutes minutes on the device',
      one: 'Screen will lock in 1 minute on the device',
    );
    return '$_temp0';
  }

  @override
  String get windDownFailed =>
      'Couldn\'t start wind-down. Check your connection and try again.';

  @override
  String commandQueued(String command, String device) {
    return '$command queued for $device — the device has not confirmed it yet.';
  }

  @override
  String netQueued(String action, String device) {
    return '$action queued for $device — the device has not confirmed it yet.';
  }

  @override
  String get commandFailed =>
      'Couldn\'t send the command. Check your connection and try again.';

  @override
  String commandErrorForbidden(String command, String device) {
    return 'You don\'t have permission to send $command to $device. Your family owner can give you access.';
  }

  @override
  String commandErrorRateLimited(String command, String device) {
    return '$command was not sent to $device: too many requests right now. Try again in a minute.';
  }

  @override
  String commandErrorConsentWithdrawn(String command, String device) {
    return '$command was not sent to $device: this child has no active consent, so monitoring is paused. Open Parental consent on the child\'s page to see why.';
  }

  @override
  String commandErrorJurisdictionMismatch(String command, String device) {
    return '$command was not sent to $device: this child\'s consent was given for a different region than your family\'s, so monitoring is paused. Open Parental consent on the child\'s page for details.';
  }

  @override
  String commandRefusedBackgroundLocation(String command, String device) {
    return '$command was not sent to $device. Location there isn\'t set to “Allow all the time”. Open OSRA Kids on $device and allow it, so Locate and place alerts work.';
  }

  @override
  String commandRefusedLocationPermission(String command, String device) {
    return '$command was not sent to $device: the device has no location permission. Ask your child to open OSRA Kids and grant location.';
  }

  @override
  String get commandRefusedLockScreen =>
      'The lock can\'t hold on your child\'s device: turn on OSRA Kids\' accessibility service there.';

  @override
  String get commandRefusedLockScreenIos =>
      'Open OSRA Kids on your child\'s iPhone and allow access to Screen Time.';

  @override
  String get commandRefusedLockScreenUnknownDevice =>
      'Open OSRA Kids on your child\'s device and finish the permission steps.';

  @override
  String get commandRefusedWebFilter =>
      'The web filter is not set up on your child\'s device, so the internet was not paused.';

  @override
  String get commandRefusedWebFilterStart =>
      'The internet pause couldn\'t start on your child\'s device. Open OSRA Kids there and try again.';

  @override
  String get commandRefusedUnsupportedCommand =>
      'This command needs a newer OSRA Kids on your child\'s device.';

  @override
  String commandRefusedNotSupported(String command, String device) {
    return '$command isn\'t available on $device: this device or app version cannot do it, so nothing was sent.';
  }

  @override
  String get commandRefusedInvalidPayload =>
      'The device rejected this command\'s settings.';

  @override
  String get rulesBehindHint => 'The phone hasn\'t picked this change up yet.';

  @override
  String get rulesWaitingFirstApply => 'Waiting for the phone to apply rules.';

  @override
  String get rulesLoadFailed =>
      'Couldn\'t load rules. Check your connection and try again.';

  @override
  String get noPerAppRules => 'No per-app rules';

  @override
  String get appActionBlock => 'Block';

  @override
  String get appActionTimeLimit => 'Time limit';

  @override
  String get appActionAllow => 'Allow';

  @override
  String get locationLoadFailed =>
      'Couldn\'t load location. Check your connection and try again.';

  @override
  String get noLocationReported => 'No location reported yet';

  @override
  String accuracyLabel(int meters, String time) {
    return 'Accuracy ±$meters m · $time';
  }

  @override
  String accuracyShort(int meters) {
    return '±$meters m';
  }

  @override
  String get mapPreview => 'Map preview';

  @override
  String get mapLoadFailed => 'Couldn\'t load the map.';

  @override
  String get locationHistoryLoadFailed =>
      'Couldn\'t load location history. Check your connection and try again.';

  @override
  String get noLocationHistoryToday => 'No location history for today';

  @override
  String get todaysRoute => 'Today\'s route';

  @override
  String get back15Tooltip => 'Back 15 min';

  @override
  String get forward15Tooltip => 'Forward 15 min';

  @override
  String get accuracyUnknown => 'accuracy unknown';

  @override
  String get readPermissionRequired =>
      'Your family owner can give you access to this.';

  @override
  String get readErrorConsentMissing =>
      'This change was not saved: this child has no active consent, so monitoring is paused. Open Parental consent on the child\'s page to see why.';

  @override
  String get readErrorConsentRegion =>
      'This change was not saved: this child\'s consent was given for a different region than your family\'s. Open Parental consent on the child\'s page for details.';

  @override
  String addChildConsentRegion(String region) {
    return 'The consent region must match your family\'s region ($region). Choose $region and try again.';
  }

  @override
  String get p04WhatWeCollect => 'What we collect';

  @override
  String get p04GuardianConfirm =>
      'I\'m this child\'s parent or legal guardian.';

  @override
  String get p04GuardianRequired =>
      'Tick the box to confirm you\'re this child\'s parent or guardian.';

  @override
  String get editBirthDateTitle => 'Correct date of birth';

  @override
  String get editBirthDateNote =>
      'OSRA\'s age rules use this date, so a change can turn features on or off. OSRA keeps a record of the change.';

  @override
  String editBirthDateLocked(String email) {
    return 'This date of birth can\'t be changed here. Write to $email for help.';
  }

  @override
  String get editBirthDateWouldEnd =>
      'This date would end OSRA for this child, so it wasn\'t saved. Check the date. Only the family owner can confirm it.';

  @override
  String get endOsraTitle => 'Is this date right?';

  @override
  String endOsraBody(String date, String child) {
    return 'With the birth date $date, OSRA ends for $child. Rules, Lock, location, alerts and SOS all stop. You can\'t change the date back in the app.';
  }

  @override
  String get endOsraZoneTitle => 'Is this time zone right?';

  @override
  String endOsraZoneBody(String zone, String children) {
    return 'With the time zone $zone, OSRA ends for $children. Rules, Lock, location, alerts and SOS all stop.';
  }

  @override
  String endOsraConfirmChild(String child) {
    return 'End OSRA for $child';
  }

  @override
  String get endOsraConfirmChildren => 'End OSRA for these children';

  @override
  String get alertTitleTimeZoneCheck => 'Check the family\'s time zone';

  @override
  String get alertTitleProtectionOnAgain => 'OSRA protection is on again';

  @override
  String alertBodyProtectionOnAgain(String child) {
    return 'The family\'s time zone was changed, and OSRA works for $child again. Check that each device is protected.';
  }

  @override
  String get awaitingRestartIphone =>
      'OSRA doesn\'t protect this iPhone yet. Open OSRA Kids on it and allow Screen Time again.';

  @override
  String get awaitingRestartDevice =>
      'OSRA doesn\'t protect this device yet. Open OSRA Kids on it and check that it is connected to the internet.';

  @override
  String alertBodyTimeZoneCheckOwner(String zone, String child) {
    return 'With the time zone $zone, OSRA has stopped for $child. Is this time zone right? Open the OSRA app to answer.';
  }

  @override
  String alertBodyTimeZoneCheck(String child) {
    return 'With the family\'s time zone, OSRA has stopped for $child. The family owner is asked to check it.';
  }

  @override
  String alertBodyTimeZoneEnded(String child) {
    return 'With the family\'s time zone, OSRA ends for $child. Rules, Lock, location, alerts and SOS no longer work on $child\'s devices.';
  }

  @override
  String get endOsraOthersTold => 'The other parents are told.';

  @override
  String get endOsraConfirm => 'End OSRA for this child';

  @override
  String get goBack => 'Go back';

  @override
  String get alertTitleProtectionEnded => 'OSRA protection has ended';

  @override
  String alertBodyProtectionEnded(String who, String child) {
    return '$who confirmed a date of birth that ends OSRA for $child. Rules, Lock, location, alerts and SOS no longer work on $child\'s devices.';
  }

  @override
  String alertTitleConsentWithdrawn(String child) {
    return 'OSRA has stopped for $child';
  }

  @override
  String alertBodyConsentWithdrawn(String who, String child) {
    return '$who withdrew consent for $child. SOS, alerts, location, rules and Lock stop working on $child\'s devices. OSRA collects no new data about $child. Data collected before isn\'t deleted by this. $who can give consent again in the OSRA app, and then OSRA starts again.';
  }

  @override
  String alertBodyConsentWithdrawnNoName(String child) {
    return 'The family owner withdrew consent for $child. SOS, alerts, location, rules and Lock stop working on $child\'s devices. OSRA collects no new data about $child. Data collected before isn\'t deleted by this. The family owner can give consent again in the OSRA app, and then OSRA starts again.';
  }

  @override
  String get p04AddTitle => 'Add a child';

  @override
  String get familyDone => 'Done';

  @override
  String get familyMembersTitle => 'Family members';

  @override
  String get familyParentsHeading => 'Parents';

  @override
  String get familyNoParents => 'No parents found';

  @override
  String get familyInviteMember => 'Invite member';

  @override
  String get familyPendingInvites => 'Pending invites';

  @override
  String get familyInvitesLoadFailed =>
      'Couldn\'t load invites. Check your connection and try again.';

  @override
  String get familyNoPendingInvites => 'No pending invites';

  @override
  String get familyRevokeInvite => 'Revoke invite';

  @override
  String familyInviteRevoked(String email) {
    return 'Invite to $email revoked';
  }

  @override
  String get familyRevokeFailed =>
      'Couldn\'t revoke invite. Check your connection and try again.';

  @override
  String get familyEnterEmail => 'Enter an email address';

  @override
  String get familyInviteSent => 'Invite sent';

  @override
  String get familyEmailLabel => 'Email';

  @override
  String get familyRoleLabel => 'Role';

  @override
  String get familyRoleCoParent => 'Co-parent';

  @override
  String get familyRoleGuardian => 'Guardian';

  @override
  String get familyPermissions => 'Permissions';

  @override
  String get listSeparator => ', ';

  @override
  String familyInviteSentTo(String email) {
    return 'Invite sent to $email.';
  }

  @override
  String get familyTokenExplanation =>
      '(test build: share this token — the invited parent registers, then POSTs accept with it)';

  @override
  String get familySendInvite => 'Send invite';

  @override
  String get familyCopyToken => 'Copy token';

  @override
  String get familyTokenCopied => 'Token copied';

  @override
  String get familyPermRules => 'Rules';

  @override
  String get familyPermLocation => 'Location';

  @override
  String get familyPermAlerts => 'Alerts';

  @override
  String get familyPermSocial => 'Social';

  @override
  String get familyMapTitle => 'Family map';

  @override
  String get familyMapAddGeofence => 'Add place';

  @override
  String familyMapLastUpdate(String time) {
    return 'Last update: $time';
  }

  @override
  String get familyMapLastUpdateUnknown => 'unknown';

  @override
  String familyMapBattery(int pct) {
    return 'Battery: $pct%';
  }

  @override
  String get familyMapRing => 'Ring device';

  @override
  String get familyMapLock => 'Lock device';

  @override
  String familyMapRingQueued(String model) {
    return 'Ring queued for $model — the device has not confirmed it yet.';
  }

  @override
  String familyMapLockQueued(String model) {
    return 'Lock queued for $model — the device has not confirmed it yet.';
  }

  @override
  String get familyMapCommandFailed =>
      'Couldn\'t send the command. Check your connection and try again.';

  @override
  String get familyMapNoChildren => 'No children to show';

  @override
  String get familyMapEnterLabel => 'Enter a label';

  @override
  String familyMapGeofenceAdded(String name) {
    return 'Place \"$name\" added';
  }

  @override
  String get familyMapChild => 'Child';

  @override
  String get familyMapLabelField => 'Label (e.g. School)';

  @override
  String familyMapRadius(int meters) {
    return 'Radius: $meters m';
  }

  @override
  String familyMapMeters(int meters) {
    return '$meters m';
  }

  @override
  String get familyMapCreate => 'Create';

  @override
  String get alertsLoadFailed =>
      'Couldn\'t load alerts. Check your connection and try again.';

  @override
  String get noRecentAlerts => 'No recent alerts';

  @override
  String get acknowledgeTooltip => 'Acknowledge';

  @override
  String ageRating(String rating) {
    return 'Age rating: $rating';
  }

  @override
  String get risks => 'Risks';

  @override
  String get saferAlternatives => 'Safer alternatives';

  @override
  String get noInsightsYet => 'No insights for this app yet';

  @override
  String get insightsLoadFailed =>
      'Couldn\'t load app insights. Check your connection and try again.';

  @override
  String get commandLock => 'Lock';

  @override
  String get commandUnlock => 'Unlock';

  @override
  String get commandRing => 'Ring';

  @override
  String get commandStopRing => 'Stop ringing';

  @override
  String get commandClearSos => 'Clear SOS';

  @override
  String get commandPauseDevice => 'Pause device';

  @override
  String get commandResumeDevice => 'Resume device';

  @override
  String get commandPausingDevice => 'Pausing…';

  @override
  String get commandResumingDevice => 'Resuming…';

  @override
  String get commandPauseInternet => 'Pause internet';

  @override
  String get commandResumeInternet => 'Resume internet';

  @override
  String get scopeThisDevice => 'This device';

  @override
  String get scopeAllDevices => 'All paired devices';

  @override
  String get deviceControlPending => 'Waiting for this device';

  @override
  String get deviceControlFailed => 'This device couldn\'t apply the change';

  @override
  String get commandBonusTime => 'Bonus time';

  @override
  String get commandWindDown => 'Wind down';

  @override
  String get commandLocateNow => 'Locate now';

  @override
  String get commandRulesUpdated => 'Rules update';

  @override
  String get commandConsentGranted => 'Consent granted';

  @override
  String get commandConsentRevoked => 'Consent revoked';

  @override
  String get statusConfirmed => 'Confirmed by device';

  @override
  String get statusDelivered => 'Delivered — awaiting device confirmation';

  @override
  String get statusFailed => 'Couldn\'t run on device';

  @override
  String get statusExpired => 'Expired before delivery';

  @override
  String get statusPending => 'Pending — waiting for the device';

  @override
  String get alertsTitle => 'Alerts';

  @override
  String get noAlertsYet => 'No alerts yet';

  @override
  String get alertsMarkAllRead => 'Mark all as read';

  @override
  String alertsMarkAllReadFor(String name) {
    return 'Mark all as read for $name';
  }

  @override
  String get alertsDismissAll => 'Dismiss all';

  @override
  String alertsDismissAllFor(String name) {
    return 'Dismiss all for $name';
  }

  @override
  String alertsMarkedRead(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count alerts marked as read',
      one: '1 alert marked as read',
      zero: 'No alerts marked as read',
    );
    return '$_temp0';
  }

  @override
  String alertsDismissed(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count alerts dismissed',
      one: '1 alert dismissed',
      zero: 'No alerts dismissed',
    );
    return '$_temp0';
  }

  @override
  String get loadMore => 'Load more';

  @override
  String get acknowledgeFailed =>
      'Couldn\'t dismiss alert. Check your connection and try again.';

  @override
  String categoryLabel(String category) {
    return 'Category: $category';
  }

  @override
  String severityLabel(String severity) {
    return 'Severity: $severity';
  }

  @override
  String timeLabel(String time) {
    return 'Time: $time';
  }

  @override
  String get allowAction => 'Allow';

  @override
  String get blockThisApp => 'Block this app';

  @override
  String get appBlockedSnack => 'App blocked';

  @override
  String get blockFailed =>
      'Couldn\'t block app. Check your connection and try again.';

  @override
  String get severityCritical => 'Critical';

  @override
  String get severityWarning => 'Warning';

  @override
  String get severityInfo => 'Info';

  @override
  String get alertCategoryWebThreat => 'Blocked site';

  @override
  String get alertCategoryAppBlocked => 'Blocked app';

  @override
  String get alertCategoryScreenTime => 'Screen time';

  @override
  String get alertCategoryGeofence => 'Places';

  @override
  String get alertCategorySos => 'SOS';

  @override
  String get alertCategoryAiConcern => 'Concerning content';

  @override
  String get alertCategoryCyberbullying => 'Bullying';

  @override
  String get alertCategorySelfHarm => 'Self-harm';

  @override
  String get alertCategoryGrooming => 'Grooming';

  @override
  String get alertCategoryTamper => 'Protection';

  @override
  String get alertCategoryVpnDetected => 'VPN';

  @override
  String get alertCategoryInstallRequest => 'New app installed';

  @override
  String get alertCategoryUnknownContact => 'Unknown contact';

  @override
  String get tabScreenTime => 'Screen time';

  @override
  String get tabWebFilter => 'Web filter';

  @override
  String get tabRoutines => 'Routines';

  @override
  String dailyLimit(int minutes) {
    return 'Daily limit: $minutes min';
  }

  @override
  String weekendLimit(int minutes) {
    return 'Weekend limit: $minutes min';
  }

  @override
  String get bedtime => 'Bedtime';

  @override
  String get starts => 'Starts';

  @override
  String get ends => 'Ends';

  @override
  String get schoolHours => 'School hours';

  @override
  String blockedNowBy(String reason, String time) {
    return 'Blocked now by $reason (until $time)';
  }

  @override
  String get weekdayMon => 'Mon';

  @override
  String get weekdayTue => 'Tue';

  @override
  String get weekdayWed => 'Wed';

  @override
  String get weekdayThu => 'Thu';

  @override
  String get weekdayFri => 'Fri';

  @override
  String get weekdaySat => 'Sat';

  @override
  String get weekdaySun => 'Sun';

  @override
  String get recommendedProtection => 'Recommended protection';

  @override
  String get recommendedProtectionSubtitle =>
      'Block all 13 recommended categories';

  @override
  String get disablingRecommended =>
      'Disabling recommended categories reduces protection. Continue?';

  @override
  String get blockedCategories => 'Blocked categories';

  @override
  String get categoryPornography => 'Pornography';

  @override
  String get categoryGambling => 'Gambling';

  @override
  String get categoryDrugs => 'Drugs';

  @override
  String get categoryViolence => 'Violence';

  @override
  String get categoryWeapons => 'Weapons';

  @override
  String get categoryHate => 'Hate speech';

  @override
  String get categorySelfHarm => 'Self-harm';

  @override
  String get categoryDating => 'Dating';

  @override
  String get categorySocialMediaNsfw => 'Adult social media';

  @override
  String get categoryChatRandom => 'Random chat';

  @override
  String get categoryProxiesVpn => 'Proxies & VPN';

  @override
  String get categoryWarez => 'Piracy';

  @override
  String get categoryAiChatbots => 'AI chatbots';

  @override
  String get categoryLgbt => 'LGBT';

  @override
  String get categorySocialMedia => 'Social media';

  @override
  String get categoryChat => 'Chat';

  @override
  String get allowedDomainsLabel => 'Allowed domains (comma-separated)';

  @override
  String get blockedDomainsLabel => 'Blocked domains (comma-separated)';

  @override
  String get enforceSafeSearch => 'Enforce SafeSearch';

  @override
  String get youtubeRestrictedMode => 'YouTube Restricted Mode';

  @override
  String get youtubeRestrictedDesc =>
      'Hides most mature videos. YouTube\'s own filter misses some, so to be sure, block YouTube or set a time limit in Apps.';

  @override
  String get strict => 'Strict';

  @override
  String get moderate => 'Moderate';

  @override
  String get off => 'Off';

  @override
  String get alwaysAllowed => 'Always allowed';

  @override
  String get alwaysAllowedDesc =>
      'These apps stay open during bedtime, school time, pause and routines.';

  @override
  String get addPaymentApp => 'Add a payment app';

  @override
  String get bedtimeBlocksPayments =>
      'Bedtime also blocks payment apps such as Samsung Pay or Google Wallet. If your family needs one at night, add it to Always allowed below.';

  @override
  String get noAlwaysAllowedApps => 'No always-allowed apps yet';

  @override
  String get addApp => 'Add app';

  @override
  String get addAppRule => 'Add app rule';

  @override
  String get chooseInstalledApp => 'Choose from child\'s apps';

  @override
  String get installedAppsTitle => 'Installed apps';

  @override
  String get searchApps => 'Search apps';

  @override
  String get showSystemApps => 'Show system apps';

  @override
  String get alreadyRuled => 'Already ruled';

  @override
  String get essentialAppRow => 'Always allowed (needed for calls and safety)';

  @override
  String get installedAppsEmpty => 'No apps reported yet';

  @override
  String get installedAppsEmptyHint =>
      'The list appears after the child device\'s next check-in (up to 15 minutes).';

  @override
  String get appInfoOffTitle => 'Not receiving apps and screen time';

  @override
  String get appInfoOffBody =>
      'Your child\'s phone isn\'t sending them. To turn them on, open OSRA Kids on that phone and finish the setup. You need the parent PIN. The rules you set still work.';

  @override
  String get appInfoOffOlderList =>
      'The apps shown here are from the last time the list was sent, so it may be out of date.';

  @override
  String get appPickerIosEmptyTitle => 'No apps chosen yet';

  @override
  String appPickerIosEmptyBody(Object child) {
    return 'Open OSRA Kids on $child\'s iPhone and choose the apps you want to manage. They\'ll appear here.';
  }

  @override
  String get installedAppsNoMatch => 'No apps match your search.';

  @override
  String get installedAppsLoadFailed =>
      'Couldn\'t load installed apps. Check your connection and try again.';

  @override
  String get appNoLongerInstalled => 'App no longer installed';

  @override
  String get appNoLongerInstalledRemove => 'App no longer installed. Remove';

  @override
  String get appNamePending => 'Name not available yet';

  @override
  String get appNamePendingRemove => 'Name not available yet. Remove';

  @override
  String installedAppsTruncated(int count) {
    return 'Showing the first $count apps.';
  }

  @override
  String get addAlwaysAllowedTitle => 'Add always-allowed app';

  @override
  String get appNameLabel => 'App name';

  @override
  String get packageIdLabel => 'Package ID (e.g. com.example.app)';

  @override
  String get limitPerDayLabel => 'Limit (minutes/day)';

  @override
  String get addRoutine => 'Add routine';

  @override
  String get editRoutine => 'Edit routine';

  @override
  String get nameLabel => 'Name';

  @override
  String startTimeButton(String time) {
    return 'Start $time';
  }

  @override
  String endTimeButton(String time) {
    return 'End $time';
  }

  @override
  String get blockedAppsLabel => 'Blocked apps (comma-separated)';

  @override
  String get allowedAppsLabel => 'Allowed apps (comma-separated)';

  @override
  String get rulesSaved => 'Rules saved';

  @override
  String get reportsTitle => 'Reports';

  @override
  String get screenTimeWebHistoryTooltip => 'Screen time & web history';

  @override
  String get sevenDays => '7 days';

  @override
  String get thirtyDays => '30 days';

  @override
  String get reportLoadFailed =>
      'Couldn\'t load report. Check your connection and try again.';

  @override
  String noActivityDays(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'No activity recorded in the last $days days',
      one: 'No activity recorded in the last day',
    );
    return '$_temp0';
  }

  @override
  String get appUsage => 'App usage';

  @override
  String totalAverage(int total, int avg) {
    return 'Total $total min · avg $avg min/day';
  }

  @override
  String chartLegendRow(String app, int minutes) {
    return '$app: $minutes min';
  }

  @override
  String get noAppUsage => 'No app usage recorded';

  @override
  String get noPerAppBreakdown => 'Per-app usage is unavailable';

  @override
  String get webSection => 'Web';

  @override
  String urlVisits(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count URL visits',
      one: '1 URL visit',
      zero: 'No URL visits',
    );
    return '$_temp0';
  }

  @override
  String get noBlockedDomains => 'No blocked domains';

  @override
  String blockedTimes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count× blocked',
      one: 'blocked once',
    );
    return '$_temp0';
  }

  @override
  String get safeSearchForced => 'YouTube search is forced to SafeSearch';

  @override
  String get restrictedModeNote =>
      'Restricted Mode needs HTTPS inspection on the child PC (see guide)';

  @override
  String get socialAndCommunication => 'Social & communication';

  @override
  String socialConcerns(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count social concerns',
      one: '1 social concern',
      zero: 'No social concerns',
    );
    return '$_temp0';
  }

  @override
  String callsCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count calls',
      one: '1 call',
      zero: 'No calls',
    );
    return '$_temp0';
  }

  @override
  String smsCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count SMS',
      one: '1 SMS',
      zero: 'No SMS',
    );
    return '$_temp0';
  }

  @override
  String get screenTimeWebTitle => 'Screen time & web';

  @override
  String daysShort(int days) {
    return '${days}d';
  }

  @override
  String get couldNotLoadScreenTime =>
      'Could not load screen time. Check your connection and try again.';

  @override
  String noScreenTimeData(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'No screen time data in the last $days days',
      one: 'No screen time data in the last day',
    );
    return '$_temp0';
  }

  @override
  String noScreenTimeRecorded(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'No screen time recorded in the last $days days',
      one: 'No screen time recorded in the last day',
    );
    return '$_temp0';
  }

  @override
  String totalOverDays(int total, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count days',
      one: '1 day',
    );
    return 'Total $total min over $_temp0';
  }

  @override
  String fewerDaysReturned(int returned, int requested) {
    return 'Only $returned of the $requested requested days were returned; showing those days as-is.';
  }

  @override
  String get dayByDay => 'Day by day';

  @override
  String get browsingHistory => 'Browsing history';

  @override
  String get blockedOnly => 'Blocked only';

  @override
  String get showLabel => 'Show';

  @override
  String get couldNotLoadBrowsing =>
      'Could not load browsing history. Check your connection and try again.';

  @override
  String noBlockedSites(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'No blocked sites in the last $days days',
      one: 'No blocked sites in the last day',
    );
    return '$_temp0';
  }

  @override
  String noBrowsingHistory(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'No browsing history in the last $days days',
      one: 'No browsing history in the last day',
    );
    return '$_temp0';
  }

  @override
  String showingLatestVisits(int limit) {
    return 'Showing the latest $limit visits — raise the limit to see more.';
  }

  @override
  String get blocked => 'Blocked';

  @override
  String get allowed => 'Allowed';

  @override
  String dayTooltip(String date, int minutes) {
    return '$date: $minutes min';
  }

  @override
  String get scanQr => 'Scan this QR code with OSRA Kids.';

  @override
  String get typeSixDigit =>
      'If the camera cannot scan it, type the 6-digit code below on the child device.';

  @override
  String get codeExpired => 'Code expired';

  @override
  String get generateNewCode => 'Generate a new code to keep pairing.';

  @override
  String pairingQrSemantics(String code) {
    return 'Pairing QR code for $code';
  }

  @override
  String expiresIn(String time) {
    return 'Expires in $time';
  }

  @override
  String get regenerate => 'Regenerate';

  @override
  String get copyCode => 'Copy code';

  @override
  String get codeCopied => 'Code copied';

  @override
  String codeWorksOnce(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: 'The code works once and expires after $minutes minutes.',
      one: 'The code works once and expires after 1 minute.',
    );
    return '$_temp0';
  }

  @override
  String get pairCodeError =>
      'The server did not return a usable pairing code. Try Regenerate.';

  @override
  String get pairCreateError =>
      'Could not create a pairing code. Check the connection and try again.';

  @override
  String get pairConsentError =>
      'The server needs parental consent for this child before it can create a pairing code. Go back and add the child again, then retry.';

  @override
  String get pairClaimTitle => 'A device is asking to join';

  @override
  String pairClaimBody(String device) {
    return '$device wants to be paired. Allow it only if it is the device in front of you.';
  }

  @override
  String get pairClaimDeny => 'Deny';

  @override
  String get pairClaimAllowed => 'Allowed. The phone is finishing pairing…';

  @override
  String pairClaimPaired(String device) {
    return '$device is paired.';
  }

  @override
  String get pairClaimDenied => 'Declined. Make a new code to pair a phone.';

  @override
  String get pairClaimError => 'That did not go through. Try again.';

  @override
  String get pairClaimDataCleared =>
      'OSRA Kids\' data was cleared on this phone, so it lost its protection. Allow it only if you expected this.';

  @override
  String get appearanceTitle => 'Appearance';

  @override
  String get themeLabel => 'Theme';

  @override
  String get appearanceDesc =>
      'System follows this device. Light or Dark overrides it for OSRA only.';

  @override
  String followingDevice(String mode) {
    return 'Following the device (currently $mode).';
  }

  @override
  String get lightAlwaysOn => 'Light theme is always on.';

  @override
  String get darkAlwaysOn => 'Dark theme is always on.';

  @override
  String get languageLabel => 'Language';

  @override
  String get languageDesc =>
      'System follows this device. Choose a language to change it in OSRA only.';

  @override
  String followingLanguage(String language) {
    return 'Following the device (currently $language).';
  }

  @override
  String get englishAlwaysOn => 'English is always on.';

  @override
  String get arabicAlwaysOn => 'Arabic is always on.';

  @override
  String get monitoring => 'Monitoring';

  @override
  String get monitoringSaved => 'Monitoring saved';

  @override
  String get saveFailed =>
      'Couldn\'t save changes. Check your connection and try again.';

  @override
  String get saveFailedServer =>
      'Couldn\'t save your changes. Your changes are still here — try again.';

  @override
  String unsentChildPause(String child) {
    return 'Couldn\'t pause the internet for $child.';
  }

  @override
  String unsentChildResume(String child) {
    return 'Couldn\'t resume the internet for $child.';
  }

  @override
  String unsavedChildChange(String child) {
    return 'Couldn\'t save your change for $child.';
  }

  @override
  String get unsavedChildChangeOpen => 'Open';

  @override
  String get saveMonitoring => 'Save monitoring';

  @override
  String get concerns => 'Concerns';

  @override
  String get flagVoteQuestion => 'Was OSRA right to flag this?';

  @override
  String get flagVoteConcerning => 'Concerning';

  @override
  String get flagVoteNotConcerning => 'Not concerning';

  @override
  String get flagVoteHelp => 'Your answer helps OSRA check messages better.';

  @override
  String get ownerPresenceBody =>
      'Unlock to save changes to your family\'s settings.';

  @override
  String get ownerPresenceCancelled =>
      'Nothing was changed. Confirm it\'s you to save.';

  @override
  String get ownerPresenceNoLockTitle => 'Set a screen lock first';

  @override
  String get ownerPresenceNoLockBody =>
      'To keep your family\'s settings safe, OSRA only saves changes after you unlock this phone. Add a PIN, pattern, fingerprint or face unlock in Settings, then come back.';

  @override
  String get flagVoteThanks => 'Thanks, noted';

  @override
  String get socialMuteSenderMuted =>
      'Repeat text message alerts from this sender are muted.';

  @override
  String get socialMuteTemplateSuppressed =>
      'Alerts for messages matching this one from this sender are muted for 7 days.';

  @override
  String get socialMuteNone =>
      'Thanks, your answer was saved. No alerts were muted.';

  @override
  String flagVoteBy(String name, String vote) {
    return '$name: $vote';
  }

  @override
  String get flagVoteA11yConcerning => 'Mark as concerning';

  @override
  String get flagVoteA11yNotConcerning => 'Mark as not concerning';

  @override
  String get flagVoteClear => 'Clear vote';

  @override
  String get flagVoteCleared => 'Vote cleared';

  @override
  String get flagVoteA11yClear => 'Clear your vote on this message';

  @override
  String get vaultTrustCopy =>
      'Excerpts travel over an encrypted connection and are stored encrypted on OSRA\'s servers.';

  @override
  String get noConcernsDetected => 'No concerns detected';

  @override
  String get unknownContact => 'Unknown contact';

  @override
  String get unknownApp => 'Unknown app';

  @override
  String get noPreviewAvailable => 'No preview available';

  @override
  String get viewInDecryptionVault => 'See details';

  @override
  String get socialMessage => 'Social message';

  @override
  String get callsAndTexts => 'Phone calls & texts';

  @override
  String get iosNoCallMonitoring =>
      'iOS does not support phone-call or text monitoring.';

  @override
  String get noCallsOrTexts => 'No phone calls or texts yet';

  @override
  String get activityLockRow => 'Device locked';

  @override
  String activityLockRowDetail(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'The lock screen came up $count times',
      one: 'The lock screen came up once',
      zero: 'The lock screen did not come up',
    );
    return '$_temp0';
  }

  @override
  String get unknownNumber => 'Unknown number';

  @override
  String get trustedContacts => 'Trusted contacts';

  @override
  String get trustedContactsDesc => 'Numbers here never raise social concerns.';

  @override
  String get phoneNumberLabel => 'Phone number';

  @override
  String get saveAllowlist => 'Save allowlist';

  @override
  String get allowlistSaved => 'Allowlist saved';

  @override
  String get relativeJustNow => 'just now';

  @override
  String relativeMinutesAgo(int count) {
    return '${count}m ago';
  }

  @override
  String relativeHoursAgo(int count) {
    return '${count}h ago';
  }

  @override
  String alertChildLabel(String name) {
    return 'Child: $name';
  }

  @override
  String relativeOverHoursAgo(int count) {
    return 'more than ${count}h ago';
  }

  @override
  String relativeDaysAgo(int count) {
    return '${count}d ago';
  }

  @override
  String get decryptedVaultContent => 'Message';

  @override
  String get encryptedFamilyVault => 'Stored encrypted';

  @override
  String get decryptedContent => 'Excerpt';

  @override
  String get copy => 'Copy';

  @override
  String get contentCopied => 'Content copied to clipboard';

  @override
  String get noPreviewContent => 'No preview content available';

  @override
  String get detectedConcernTypes => 'Detected concern types';

  @override
  String get commandDeliveryTitle => 'Command delivery';

  @override
  String get couldNotLoadChild => 'Could not load this child';

  @override
  String get noDevicesForChild => 'No devices registered for this child';

  @override
  String get deliveryExplanation =>
      'A command is confirmed only when the child device reports back. Delivered means the device collected it; it has not confirmed it ran.';

  @override
  String get couldNotLoadCommandHistory =>
      'Could not load command history. Check your connection and try again.';

  @override
  String createdEvent(String time) {
    return 'Created $time';
  }

  @override
  String deliveredEvent(String time) {
    return 'Delivered $time';
  }

  @override
  String confirmedEvent(String time) {
    return 'Confirmed $time';
  }

  @override
  String get mfaMenu => 'Two-step verification';

  @override
  String get mfaSettingsTitle => 'Two-step verification';

  @override
  String get mfaStatusOn => 'On';

  @override
  String get mfaStatusOff => 'Off';

  @override
  String get mfaSettingsStatusOn => 'Two-step verification is on.';

  @override
  String get mfaSettingsStatusOff => 'Two-step verification is off.';

  @override
  String get mfaSettingsExplanation =>
      'When it is on, signing in needs a code from your authenticator app as well as your password.';

  @override
  String get mfaSetupAuthenticator => 'Set up authenticator';

  @override
  String get mfaReplaceAuthenticator => 'Replace authenticator';

  @override
  String get mfaRecoveryCodesTitle => 'Recovery codes';

  @override
  String get mfaRecoveryCodesExplanation =>
      'Ten single-use codes. Each one lets you sign in once if you lose your authenticator.';

  @override
  String get mfaRegenerateCodes => 'Generate new recovery codes';

  @override
  String get mfaRegenerateWarning =>
      'Generating new codes replaces the old ones. The old codes stop working immediately.';

  @override
  String get mfaSessionNotice =>
      'Your session ended when two-step verification was turned on. Sign in again with your new authenticator.';

  @override
  String get forgotPasswordLink => 'Forgot password?';

  @override
  String get forgotPasswordTitle => 'Reset your password';

  @override
  String get forgotPasswordIntro =>
      'Enter the email for your account. We\'ll send you a link to choose a new password. The link works for 15 minutes.';

  @override
  String get forgotPasswordSubmit => 'Send link';

  @override
  String get forgotPasswordSent =>
      'If an account uses this email, a link to choose a new password is on its way. Check your inbox and spam folder.';

  @override
  String get forgotPasswordBackToSignIn => 'Back to sign in';

  @override
  String get forgotPasswordEmailRequired => 'Enter your email.';

  @override
  String get forgotPasswordInvalidEmail =>
      'Check the email address and try again.';

  @override
  String get forgotPasswordUnavailable =>
      'We couldn\'t send the link right now. Try again in a minute.';

  @override
  String get forgotPasswordNetwork =>
      'Couldn\'t reach OSRA. Check your connection and try again.';

  @override
  String get mfaEnabledOtherDevicesSignedOut =>
      'Two-step verification is on. Your other devices were signed out.';

  @override
  String get mfaReauthTitle => 'Confirm it is you';

  @override
  String get mfaReauthCode => 'Authenticator code';

  @override
  String get mfaReauthRequired =>
      'Enter your password or a current authenticator code.';

  @override
  String get mfaReauthFailed => 'That password or code was not accepted.';

  @override
  String get mfaReauthBoth =>
      'Enter your password and a current authenticator code.';

  @override
  String get mfaReauthPasswordExplanation =>
      'Enter your account password to create new recovery codes.';

  @override
  String get mfaReauthPasswordRequired => 'Enter your password.';

  @override
  String get mfaReauthPasswordFailed => 'That password was not accepted.';

  @override
  String get mfaEnrollTitle => 'Set up two-step verification';

  @override
  String get mfaEnrollIntro =>
      'Scan this code with an authenticator app, then enter the six-digit code it shows.';

  @override
  String get mfaEnrollManual => 'Cannot scan? Enter this key in the app:';

  @override
  String get mfaSecretCopied => 'Key copied';

  @override
  String get mfaSecretSemantics => 'Authenticator setup key';

  @override
  String get mfaEnrollAfterRecovery =>
      'Set up a new authenticator for this account. Until you verify it, two-step verification stays off.';

  @override
  String get mfaCodeFieldLabel => 'Six-digit code';

  @override
  String get mfaVerify => 'Turn on two-step verification';

  @override
  String get mfaVerifying => 'Checking…';

  @override
  String get mfaInvalidCode =>
      'That code was not accepted. Check the clock on your phone and try the next code.';

  @override
  String get mfaNotEnrolled => 'This setup no longer works. Start again.';

  @override
  String get mfaSessionError => 'Your session ended. Sign in again and retry.';

  @override
  String get mfaRecoveryExpired =>
      'This recovery session has ended. Start recovery again.';

  @override
  String get mfaTooManyAttempts =>
      'Too many attempts. Wait a minute and try again.';

  @override
  String get mfaNetworkError =>
      'Can\'t reach OSRA. Check your internet connection and try again.';

  @override
  String get mfaRequestFailed => 'That did not work. Try again.';

  @override
  String get mfaEnrollError =>
      'Could not create an authenticator key. Try again.';

  @override
  String get mfaNoRecoveryCodes =>
      'The server did not return recovery codes. Try again before leaving this screen.';

  @override
  String get mfaCodesTitle => 'Save your recovery codes';

  @override
  String get mfaCodesIntro =>
      'These ten codes will not be shown again. Write them down or copy them somewhere safe.';

  @override
  String get mfaCopyAllCodes => 'Copy all codes';

  @override
  String get mfaCodesCopied => 'Recovery codes copied';

  @override
  String get mfaCodesSavedCheckbox => 'I have saved these codes';

  @override
  String get mfaCodesConfirm => 'I have saved these codes';

  @override
  String get mfaCodesLeaveTitle => 'Leave without saving?';

  @override
  String get mfaCodesLeaveBody =>
      'These codes cannot be shown again. If you leave now, you will have to generate a new batch from settings.';

  @override
  String get mfaCodesStay => 'Stay';

  @override
  String get mfaCodesLeave => 'Leave anyway';

  @override
  String mfaCodesIssuedAt(String date) {
    return 'Created $date';
  }

  @override
  String mfaRecoveryCodeSemantics(int index) {
    return 'Recovery code $index';
  }

  @override
  String get mfaRecoveryLink => 'Lost your authenticator?';

  @override
  String get mfaRecoveryTitle => 'Recover your account';

  @override
  String get mfaRecoveryIntro =>
      'Enter the email, password and one unused recovery code for this account. This turns off two-step verification so you can set it up again.';

  @override
  String get mfaRecoveryCodeLabel => 'Recovery code';

  @override
  String get mfaRecoveryCodeHint => 'XXXX-XXXX-XXXX-XXXX';

  @override
  String get mfaRecoverySubmit => 'Recover account';

  @override
  String get mfaRecoveryInvalid =>
      'The email, password or recovery code is incorrect.';

  @override
  String get mfaRecoveryNoToken =>
      'The server did not return a recovery session. Try again.';

  @override
  String get mfaFieldsRequired => 'Fill in email, password and recovery code.';

  @override
  String get onboardingWelcomeTitle => 'Welcome to OSRA';

  @override
  String get onboardingWelcomeBody =>
      'Set up protection for your child in three short steps. It takes about five minutes.';

  @override
  String get onboardingGetStarted => 'Get started';

  @override
  String get onboardingSignInTitle => 'Sign in or create an account';

  @override
  String get onboardingSignInBody =>
      'This account controls your child\'s protection. Sign in, or create your family account below.';

  @override
  String get onboardingWrongPassword =>
      'The email or password is incorrect. Check it and try again.';

  @override
  String get onboardingInvalidMfaCode =>
      'That authentication code was not accepted. Check the code and try again.';

  @override
  String get onboardingNoNetwork =>
      'Can\'t reach OSRA. Check your internet connection and try again.';

  @override
  String get onboardingChildTitle => 'Add your child';

  @override
  String get onboardingChildIntro =>
      'Enter your child\'s name and date of birth. Choose how you gave parental consent — the server requires consent before a child can be added.';

  @override
  String get onboardingChildNameRequired => 'Enter your child\'s name.';

  @override
  String get onboardingAddChildContinue => 'Add child and continue';

  @override
  String get onboardingChildPrivacy =>
      'Your child\'s name and date of birth are stored on OSRA\'s servers. The name is used only for protection and reports. The date of birth is used only to apply age rules and to end protection when your child becomes an adult.';

  @override
  String get onboardingExistingChildren =>
      'Your account already has children. Continue to pair a device.';

  @override
  String get onboardingConsentRequired =>
      'The server needs parental consent for this child. Check the consent details and try again.';

  @override
  String get onboardingOwnerOnly =>
      'Only the family owner can add a child. Sign in with the owner account or ask the owner to add this child.';

  @override
  String get onboardingChildInvalid =>
      'The server could not add this child. Check the name and date of birth, then try again.';

  @override
  String get onboardingChildFailed =>
      'Could not add your child. Check your connection and try again.';

  @override
  String get onboardingLeaveTitle => 'Go back to sign in?';

  @override
  String get onboardingLeaveBody =>
      'You will be signed out. Anything you have already added stays on your account.';

  @override
  String get onboardingLeaveStay => 'Stay';

  @override
  String get onboardingLeaveConfirm => 'Sign out';

  @override
  String get onboardingPairTitle => 'Pair their device';

  @override
  String onboardingPairIntro(String childName) {
    return 'Open OSRA Kids on $childName\'s phone and choose Pair with a code.';
  }

  @override
  String get onboardingPairSteps =>
      'Scan this QR code, or type the six digits below if the camera cannot scan it. You do not need to give your password to the person holding the phone.';

  @override
  String get onboardingPairConfirm => 'My child has finished pairing';

  @override
  String get onboardingPairWaiting =>
      'Not paired yet. Ask your child to finish on their phone, then tap again.';

  @override
  String get onboardingPairCheckFailed =>
      'Could not check the pairing yet. Check your connection and tap again.';

  @override
  String get onboardingPairLater => 'Set up later';

  @override
  String get onboardingPairLaterNote =>
      'You can pair from the dashboard whenever the phone is ready. Protection starts after pairing.';

  @override
  String pairingCodeSemantics(String code) {
    return 'Pairing code $code';
  }

  @override
  String get onboardingDoneStepTitle => 'Setup';

  @override
  String get onboardingDoneTitle => 'You\'re all set';

  @override
  String get onboardingDoneBody =>
      'Your child is added and their device is paired. Open the dashboard to see their status.';

  @override
  String get onboardingDonePendingTitle => 'One step left';

  @override
  String get onboardingDonePendingBody =>
      'Your child is added, but their phone is not paired yet. You can pair it any time from the dashboard.';

  @override
  String get onboardingGoToDashboard => 'Go to dashboard';

  @override
  String p06ProgressTitle(String childName) {
    return 'Finish setting up $childName\'s device';
  }

  @override
  String p06ProgressCount(String confirmed, String total) {
    return '$confirmed of $total confirmed';
  }

  @override
  String get p06ConfirmedOnPhone => 'Confirmed';

  @override
  String get p06WaitingForPhone => 'Waiting';

  @override
  String get p06ShowMeHow => 'Show me how';

  @override
  String p06GuideTitle(String childName) {
    return 'Finish these steps on $childName\'s device';
  }

  @override
  String p06GuideBody(String childName) {
    return 'Open OSRA Kids on $childName\'s device and allow each item there. This screen updates by itself as each one is confirmed.';
  }

  @override
  String get p06BatteryWarning =>
      'This phone may stop OSRA Kids to save battery. Allow OSRA Kids to run in the background.';

  @override
  String p06AdminWarning(String childName) {
    return '$childName\'s account on this computer is an administrator, so it can turn OSRA off. Use a standard account for full protection.';
  }

  @override
  String get p06NotYetIphone => 'Not yet available on iPhone';

  @override
  String get onboardingFinishSetupTitle => 'Finish setting up';

  @override
  String onboardingFinishSetupBody(String childName) {
    return 'Pair $childName\'s phone to start protection.';
  }

  @override
  String get onboardingPairNow => 'Pair now';

  @override
  String get consentRecordSummary => 'Method, dates and withdrawal';

  @override
  String consentStatusSubtitle(String childName) {
    return 'What the server has on record for $childName.';
  }

  @override
  String get consentStateActive => 'Active';

  @override
  String get consentStateExpiring => 'Expiring soon';

  @override
  String get consentStateExpired => 'Expired';

  @override
  String get consentStateRevoked => 'Withdrawn';

  @override
  String get consentStateMismatch => 'Wrong region';

  @override
  String get consentStateNone => 'No consent record';

  @override
  String get consentStateActiveDetail =>
      'Monitoring and data collection are allowed under this record.';

  @override
  String consentStateExpiringDetail(String date) {
    return 'This record expires on $date. Collection and alerts stop after that date unless consent is granted again.';
  }

  @override
  String consentStateExpiredDetail(String date) {
    return 'This record expired on $date. Monitoring and data collection are stopped until consent is granted again.';
  }

  @override
  String consentStateRevokedDetail(String date) {
    return 'Consent was withdrawn on $date. Monitoring and data collection are stopped until consent is granted again.';
  }

  @override
  String consentStateMismatchDetail(String record, String family) {
    return 'The record\'s jurisdiction ($record) does not match your family region ($family), so it cannot authorise monitoring.';
  }

  @override
  String get consentStateNoneDetail =>
      'No parental consent is on record for this child. Monitoring and data collection require an active record.';

  @override
  String get consentJurisdictionLabel => 'Jurisdiction';

  @override
  String get consentGrantedLabel => 'Granted';

  @override
  String get consentExpiryLabel => 'Expires';

  @override
  String get consentNoExpiry => 'No expiry';

  @override
  String get consentThirdPartyLabel => 'Third-party sharing';

  @override
  String get consentSharingOn => 'On';

  @override
  String get consentSharingOff => 'Off';

  @override
  String get consentRevokedLabel => 'Withdrawn';

  @override
  String get consentNotRevoked => 'Not withdrawn';

  @override
  String get consentCurrentRecord => 'Current record';

  @override
  String get consentHistorySection => 'Earlier records';

  @override
  String consentHistoryGranted(String method, String date) {
    return '$method · granted $date';
  }

  @override
  String consentHistoryRevoked(String date) {
    return 'withdrawn $date';
  }

  @override
  String consentHistoryExpired(String date) {
    return 'expired $date';
  }

  @override
  String get consentHistoryActive => 'active';

  @override
  String get consentLoadFailed =>
      'Could not load the consent record. Check your connection and try again.';

  @override
  String get consentGrantTitle => 'Give consent again';

  @override
  String get consentGrantAction => 'Grant consent';

  @override
  String get consentGrantNote =>
      'Monitoring stays stopped until a new consent record exists. Granting consent again resumes collection on this child\'s devices.';

  @override
  String consentGrantRegion(String region) {
    return 'Recorded with your family\'s region ($region). A record from another region cannot authorise monitoring.';
  }

  @override
  String get consentGrantDone =>
      'Consent recorded. Monitoring resumes on this child\'s devices.';

  @override
  String get consentGrantFailed =>
      'Consent was not recorded. Check your connection and try again.';

  @override
  String get consentGrantForbidden =>
      'Only the family owner can grant consent.';

  @override
  String get consentGrantBusy => 'Saving…';

  @override
  String get consentRenewTitle => 'Renew consent';

  @override
  String get consentRenewNote =>
      'Consent ends soon. Renewing now keeps monitoring running without a gap.';

  @override
  String get consentRegrantNotice =>
      'Confirm that you are this child\'s parent or guardian.';

  @override
  String get consentWithdrawAction => 'Withdraw consent';

  @override
  String get consentWithdrawOnlyOwner =>
      'Only the family owner can withdraw consent.';

  @override
  String get consentWithdrawUnavailable =>
      'There is no active consent record to withdraw.';

  @override
  String get consentWithdrawNote =>
      'Withdrawing consent stops monitoring. It does not delete data that was already collected.';

  @override
  String get consentRevokeTitle => 'Withdraw consent?';

  @override
  String consentRevokeWarning(String childName) {
    return 'This stops monitoring for $childName. The device stays paired, and consent can be granted again later.';
  }

  @override
  String get consentRevokeStopsTitle => 'What stops immediately';

  @override
  String get consentRevokeStopsCollection =>
      'New data collection stops: location, app and web activity, and chat scans.';

  @override
  String get consentRevokeStopsAlerts =>
      'Safety alerts stop, including SOS, screen-time and blocked-site alerts.';

  @override
  String get consentRevokeStopsRules =>
      'Monitoring pauses on every device. Saved rules stay, but are not enforced until consent is granted again.';

  @override
  String get consentRevokeKeepsSafe =>
      'Unlocking and resuming your child\'s device still work while consent is withdrawn.';

  @override
  String get consentRevokeDataTitle => 'What happens to data already collected';

  @override
  String get consentRevokeDataRetained =>
      'Nothing is deleted or anonymised now. Reports, alerts and location history already collected stay in your family account until the periods below end.';

  @override
  String get consentRevokeDataRetention =>
      'Location history, and any location sent with an SOS, is deleted after 30 days. App and website activity, searches and message excerpts are deleted after 90 days. Alerts and daily app-use totals are deleted after 12 months. If you delete your child\'s profile or your family account, this data is deleted earlier.';

  @override
  String get consentRevokeDataErase =>
      'Deleting your child\'s profile is a separate action that removes their data from your family account immediately. Encrypted backups expire after 14 days. This deletion is not part of withdrawing consent.';

  @override
  String consentRevokeTypePrompt(String childName) {
    return 'Type $childName to confirm';
  }

  @override
  String get consentRevokeTypeHint => 'The name must match.';

  @override
  String consentRevokeMismatch(String childName) {
    return 'This does not match $childName.';
  }

  @override
  String get consentRevokeSubmit => 'Withdraw consent now';

  @override
  String get consentRevokeCancel => 'Keep consent';

  @override
  String get consentRevokeBusy => 'Withdrawing…';

  @override
  String get consentRevokeFailed =>
      'Could not withdraw consent. Nothing was changed. Check your connection and try again.';

  @override
  String get consentRevokeForbidden =>
      'Only the family owner can withdraw consent. Nothing was changed.';

  @override
  String get consentRevokeDone => 'Consent withdrawn. Monitoring is paused.';

  @override
  String get consentRevokeNoActive =>
      'There was no active consent record. Nothing changed.';

  @override
  String consentRevokeDevices(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Pause signal queued for $count devices.',
      one: 'Pause signal queued for 1 device.',
      zero: 'No device was connected.',
    );
    return '$_temp0';
  }

  @override
  String get consentChildNameMissing =>
      'Could not load your child\'s name. Go back and try again.';

  @override
  String get refresh => 'Refresh';

  @override
  String get searchSafetyTitle => 'Search safety';

  @override
  String get searchSafetyLoadFailed =>
      'Couldn\'t load search activity. Check your connection and try again.';

  @override
  String get searchSafetyEmptyTitle => 'No flagged searches detected';

  @override
  String get searchSafetyEmptyBody =>
      'SafeSearch enforcement and content inspection are active across all supported browsers and apps.';

  @override
  String get searchSafetyVaultNotice =>
      'OSRA checks searches for signs of danger and stores them encrypted.';

  @override
  String searchSafetyFlaggedCount(int count) {
    return 'Flagged searches ($count)';
  }

  @override
  String get searchSafetyEngineFallback => 'Search';

  @override
  String get searchSafetyEmptyQuery => '(Empty query)';

  @override
  String get searchSafetyViewVault => 'See details';

  @override
  String searchSafetyVaultTitle(String query) {
    return 'Search: \"$query\"';
  }

  @override
  String get digestPrefsTitle => 'Digest preferences';

  @override
  String get digestPrefsLoadFailed =>
      'Couldn\'t load digest settings. Check your connection and try again.';

  @override
  String get digestPrefsDailyTitle => 'Daily email digest';

  @override
  String get digestPrefsDailyBody => 'A short summary every evening';

  @override
  String get digestPrefsWeeklyTitle => 'Weekly email digest';

  @override
  String get digestPrefsWeeklyBody => 'A deeper summary once a week';

  @override
  String get digestPrefsPushTitle => 'Push notifications';

  @override
  String get digestPrefsPushBody => 'Critical alerts as push messages';

  @override
  String get digestPrefsEmailsLabel => 'Digest emails';

  @override
  String get digestPrefsEmailsHelper => 'For the digest summary';

  @override
  String get digestPrefsAddEmail => 'Add email';

  @override
  String get digestPrefsConfirmationSent =>
      'Confirmation sent — this address gets no digest until it is confirmed';

  @override
  String get digestPrefsNotSent => 'Not sent. Save again to retry.';

  @override
  String get digestPrefsConfirmationLimited =>
      'Not sent yet: too many confirmations are waiting. Try again tomorrow.';

  @override
  String get digestPrefsTimezoneTitle => 'Digest timezone (local send hour)';

  @override
  String get digestPrefsTimezoneLabel => 'Timezone';

  @override
  String get digestPrefsTimezoneLoading => 'Loading…';

  @override
  String get digestPrefsSendHour =>
      'The digest is sent at the hour shown below, in your local time zone.';

  @override
  String get digestPrefsSavingSuffix => 'saving…';

  @override
  String get digestPrefsSaving => 'Saving…';

  @override
  String get digestPrefsSave => 'Save preferences';

  @override
  String get digestPrefsRendering => 'Rendering…';

  @override
  String get digestPrefsSendNow => 'Send test digest now';

  @override
  String get digestPrefsSaved => 'Digest preferences saved';

  @override
  String get digestPrefsSaveFailed =>
      'Couldn\'t save digest settings. Check your connection and try again.';

  @override
  String digestPrefsTimezoneSet(String zone) {
    return 'Digest timezone set to $zone';
  }

  @override
  String get digestPrefsTimezoneFailed =>
      'Couldn\'t update time zone. Check your connection and try again.';

  @override
  String get digestPrefsTestTitle => 'Test digest';

  @override
  String get digestPrefsClose => 'Close';

  @override
  String get digestPrefsSendFailed =>
      'Couldn\'t send test digest. Check your connection and try again.';

  @override
  String get digestPrefsNoDigests => 'No digests generated';

  @override
  String get digestPrefsChildFallback => 'Child';

  @override
  String get mfaResetTitle => 'Reset two-step verification';

  @override
  String get mfaResetIntro =>
      'Use this only if you have lost your authenticator and every recovery code. You will need your account password and access to this account\'s email, and one of these: a code shown on your child\'s phone, or another owner or co-parent who approves from their app. Then there is a 72-hour wait before two-step verification is reset.';

  @override
  String get mfaResetSubmit => 'Request a reset';

  @override
  String get mfaResetFieldsRequired => 'Fill in your email and password.';

  @override
  String get mfaResetInvalidCredentials =>
      'The email or password is incorrect.';

  @override
  String get mfaResetMfaNotEnabled =>
      'Two-step verification is off for this account, so there is nothing to reset. Sign in with your password.';

  @override
  String get mfaResetNoWitness =>
      'This account has no family witness: no paired child device and no other owner or co-parent. Without one, two-step verification cannot be reset. If the child\'s phone is no longer paired, you can create a new account with another email address.';

  @override
  String get mfaResetAlreadyPending =>
      'A reset for this account is already in its 72-hour wait and cannot be replaced. Finish that one, or cancel it with the link in its email.';

  @override
  String get mfaResetLimitReached =>
      'You can request at most three resets in 30 days. This account has used them all for now.';

  @override
  String get mfaResetLinkExpired =>
      'That link has expired or was already used.';

  @override
  String get mfaResetEntry => 'No recovery code left? Request a reset';

  @override
  String get mfaResetSettingsEntry =>
      'Lost your authenticator and recovery codes?';

  @override
  String get mfaResetSetupNote =>
      'If you lose your sign-in method and all of these codes, you can only get back in with the help of your family: a code on a paired child\'s phone, or another owner or co-parent who approves it.';

  @override
  String get mfaResetWaitingTitle => 'Reset in progress';

  @override
  String get mfaResetStageMailboxTitle => 'Check your email';

  @override
  String get mfaResetStageMailboxBody =>
      'Open the reset link sent to this account\'s email within 30 minutes. Opening the link puts an 8-digit code on your child\'s phone. If another parent is going to approve instead, they must do it from their app.';

  @override
  String mfaResetMailboxExpires(String time) {
    return 'The link is valid until $time.';
  }

  @override
  String mfaResetMailboxLinkGrace(String time) {
    return 'The link expired at $time. If you opened it before then, enter the code now: it works for 10 minutes after the link was opened.';
  }

  @override
  String get mfaResetCancelHint =>
      'To stop this request, open the cancel link in any email about it. Signing in with your authenticator also cancels it.';

  @override
  String get mfaResetStageWitnessTitle =>
      'Enter the code from your child\'s phone';

  @override
  String get mfaResetStageWitnessBody =>
      'The code is 8 digits and is valid for 10 minutes.';

  @override
  String mfaResetCodeExpires(String time) {
    return 'The code is valid until $time.';
  }

  @override
  String mfaResetAwaitingCoParent(String time) {
    return 'Waiting for another parent in your family to approve, by $time.';
  }

  @override
  String get mfaResetHaveCode => 'I have the code';

  @override
  String get mfaResetEnterCode => 'Enter the code';

  @override
  String get mfaResetStageWindowTitle => 'The 72-hour wait has started';

  @override
  String get mfaResetStageWindowBody =>
      'Two-step verification will be reset when the wait ends, unless the request is cancelled before then.';

  @override
  String mfaResetWindowEndsAt(String time) {
    return 'The wait ends at $time.';
  }

  @override
  String get mfaResetWindowDue =>
      'The wait is over. You can finish the reset now.';

  @override
  String get mfaResetDeadlinePassed =>
      'This link or code has run out. A new request replaces this one.';

  @override
  String get mfaResetFinish => 'Finish the reset';

  @override
  String get mfaResetCancelKeep => 'Keep waiting';

  @override
  String get mfaResetRequestNotFound => 'That request no longer exists.';

  @override
  String get mfaResetRequestNotOpen =>
      'This request is no longer open. Start again from the beginning.';

  @override
  String get mfaResetRequestExpired =>
      'This request has expired. Start again from the beginning.';

  @override
  String get mfaResetRequestCompleted =>
      'This request has already been completed.';

  @override
  String get mfaResetRequestCancelled => 'This request was cancelled.';

  @override
  String get mfaResetWitnessRequired =>
      'The witness step has not been completed yet.';

  @override
  String get mfaResetWindowOpen =>
      'The wait is not over yet. Nothing has changed.';

  @override
  String get mfaResetWitnessDispatchFailed =>
      'The code could not be sent to your child\'s phone. Request a reset again in a moment.';

  @override
  String get mfaResetUnavailable =>
      'The reset service is unavailable right now. Try again in a moment.';

  @override
  String get mfaResetFinishTitle => 'Finish the reset';

  @override
  String get mfaResetFinishBody =>
      'Enter this account\'s email and password. Two-step verification will be cleared and you will set up a new authenticator.';

  @override
  String get mfaResetFinishSubmit => 'Reset two-step verification';

  @override
  String get mfaResetWitnessTitle => 'Enter the reset code';

  @override
  String get mfaResetWitnessIntro =>
      'Type the 8-digit code shown on your child\'s phone. It is valid for 10 minutes, and five wrong codes end this request.';

  @override
  String get mfaResetWitnessLabel => '8-digit code';

  @override
  String get mfaResetWitnessSubmit => 'Check code';

  @override
  String get mfaResetWitnessEnterCode => 'Enter the 8-digit code.';

  @override
  String get mfaResetWitnessInvalid =>
      'That code was not accepted or has expired. Check the code on your child\'s phone and try again.';

  @override
  String mfaResetWitnessAttemptsLeft(int count) {
    return 'That code was not accepted. Attempts left: $count.';
  }

  @override
  String get mfaResetWitnessTooMany =>
      'Too many wrong codes. This request has ended; start again from the beginning.';

  @override
  String get mfaResetApproveTitle => 'Approve a reset request';

  @override
  String get mfaResetApproveIntro =>
      'Another parent in your family asked to reset their two-step verification after losing their authenticator and recovery codes. Approving starts a 72-hour wait. A sign-in by that parent during the wait cancels the request.';

  @override
  String get mfaResetApproveAction => 'Approve';

  @override
  String get mfaResetDeclineAction => 'Decline';

  @override
  String get mfaResetDeclineTitle => 'Decline this request?';

  @override
  String get mfaResetDeclineBody =>
      'The reset will not happen and two-step verification stays as it is.';

  @override
  String get mfaResetDeclineConfirm => 'Decline request';

  @override
  String get mfaResetApproved => 'Approved. The 72-hour wait has started.';

  @override
  String get mfaResetDeclined => 'Declined. The request was cancelled.';

  @override
  String get mfaResetApproveRole =>
      'Only an owner or co-parent can approve or decline a reset request.';

  @override
  String get mfaResetApproveForbidden =>
      'You cannot approve or decline this request.';

  @override
  String get mfaResetApproveNeedsId =>
      'Open this screen from the notification about the request.';

  @override
  String mfaResetApproveIntroNamed(String name, String role) {
    return '$name ($role) asked to reset their two-step verification after losing their authenticator and recovery codes. Approving starts a 72-hour wait. A sign-in by $name during the wait cancels the request.';
  }

  @override
  String get mfaResetApproveAlready =>
      'This request already has its witness. The 72-hour wait is running; you can still decline it to cancel.';

  @override
  String get mfaResetRoleOwner => 'owner';

  @override
  String get mfaResetRoleCoParent => 'co-parent';

  @override
  String get mfaResetRoleGuardian => 'guardian';

  @override
  String get mfaResetRoleFamilyMember => 'family member';

  @override
  String get mfaResetPendingSectionTitle => 'Reset requests waiting for you';

  @override
  String mfaResetPendingBanner(String name, String role) {
    return '$name ($role) asked to reset their two-step verification.';
  }

  @override
  String get mfaResetPendingReview => 'Review';

  @override
  String mfaResetPendingMore(int count) {
    return 'and $count more';
  }

  @override
  String mfaResetPendingAlreadyWaiting(String role) {
    return '$role — witness passed, the 72-hour wait is running';
  }

  @override
  String get mfaResetResumeTitle => 'Continue your reset';

  @override
  String get mfaResetResumeBody =>
      'A reset request from this phone is still on file. Enter your account password to see where it stands. The password is used only for this check and is not saved.';

  @override
  String get mfaResetResumePasswordRequired =>
      'Enter your password to continue.';

  @override
  String get mfaResetResumeSubmit => 'Continue';

  @override
  String get mfaResetResumeNone =>
      'There is no saved reset request on this phone.';

  @override
  String get mfaResetStartNewRequest => 'Start a new request';

  @override
  String get mfaResetTerminalTitle => 'This reset request has ended';

  @override
  String get mfaResetTerminalSigninCancelled =>
      'A successful sign-in cancels a reset request, so nothing was changed. If you still need to reset two-step verification, start a new request.';

  @override
  String get mfaResetTerminalCancelled =>
      'This request was cancelled, so nothing was changed. If you still need to reset two-step verification, start a new request.';

  @override
  String get mfaResetTerminalExpired =>
      'This request expired before it finished, so nothing was changed. Start a new request when you are ready.';

  @override
  String get mfaResetTerminalTooManyAttempts =>
      'Five wrong codes ended this request, so nothing was changed. Have the child whose phone shows the code with you, then start a new request.';

  @override
  String get mfaResetTerminalCompleted =>
      'This reset was completed. Sign in with your new authenticator; if you have not set it up yet, do that first.';

  @override
  String get mfaResetTerminalNotFound =>
      'This request no longer exists, so nothing was changed. Start again from the beginning.';

  @override
  String get mfaResetTerminalUnknown =>
      'This request cannot continue, and nothing was changed. Start a new request.';

  @override
  String get mfaResetStageWitnessTitleResumed => 'Waiting for the witness step';

  @override
  String get mfaResetStageWitnessBodyResumed =>
      'If an 8-digit code is shown on your child\'s phone, enter it below. If another owner or co-parent is approving instead, they must do it from their app; this request moves on when that happens.';

  @override
  String get digestPrefsSendHourLabel => 'Send hour';

  @override
  String get alertTitleSos => 'SOS pressed';

  @override
  String get alertTitleBlockedSite => 'Blocked site';

  @override
  String get alertTitleSuggestiveSite =>
      'Visited a website that may not suit their age';

  @override
  String alertBodySuggestiveSite(String childName, String site) {
    return '$childName opened $site.';
  }

  @override
  String get alertActionBlockSite => 'Block this site';

  @override
  String alertActionBlockSiteDone(String childName) {
    return 'Blocked for $childName';
  }

  @override
  String get alertActionBlockSiteFailed =>
      'Couldn\'t block this site. Try again.';

  @override
  String get blockedSiteNamesNotCollected =>
      'Site names aren\'t collected yet, so only the block is shown.';

  @override
  String get blockedSiteNameDeleted =>
      'The site\'s name is deleted after 90 days.';

  @override
  String get blockedSiteNameWithheld =>
      'Your family owner can give you access to site names.';

  @override
  String alertBodySuggestiveSiteNoName(String childName) {
    return '$childName opened a site that may not suit their age.';
  }

  @override
  String get alertTitleDailyLimit => 'Daily limit reached';

  @override
  String get alertTitleAppBlocked => 'App blocked';

  @override
  String get alertTitleTimeRequest => 'Request for more time';

  @override
  String get alertTitleGeofence => 'Place alert';

  @override
  String get alertTitleAiConcern => 'Concerning content';

  @override
  String get alertTitleCyberbullying => 'Possible cyberbullying';

  @override
  String get alertTitleSelfHarm => 'Possible self-harm risk';

  @override
  String get alertTitleGrooming => 'Possible grooming';

  @override
  String get alertTitleTamper => 'Protection tampered with';

  @override
  String get alertTitleBlockBypass => 'An app got around the block';

  @override
  String get alertCallBypassNote =>
      'The call app was blocked, but its call kept going under the block screen. OSRA can\'t end another app\'s call, so the screen stays blocked until the call ends.';

  @override
  String get alertTitleDataCleared => 'OSRA Kids\' data was cleared on a phone';

  @override
  String get alertTitleAppUninstalled => 'OSRA Kids was uninstalled';

  @override
  String get alertTitleLockScreenMissing => 'The lock screen isn\'t showing';

  @override
  String get alertTitleProtectionRemovedForUninstall =>
      'OSRA protection turned off';

  @override
  String get alertTitleVpnDetected => 'VPN detected';

  @override
  String get alertTitleInstallRequest => 'New app installed';

  @override
  String get alertTitleAppFirstUsed => 'New app used for the first time';

  @override
  String get alertTitleUnknownContact => 'Unknown contact';

  @override
  String get alertTitleGeneric => 'Alert';

  @override
  String get alertPushTitleGeneric => 'OSRA alert';

  @override
  String get alertPushBodyGeneric =>
      'Open OSRA to see the details.\nProtecting your family at all times.';

  @override
  String alertSosWhereMinutes(int n, String coords) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: 'Last location: $coords, $n min ago',
      one: 'Last location: $coords, 1 min ago',
    );
    return '$_temp0';
  }

  @override
  String alertSosWhereHours(int n, String coords) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: 'Last location: $coords, more than $n hours ago',
      one: 'Last location: $coords, more than 1 hour ago',
    );
    return '$_temp0';
  }

  @override
  String alertSosBannerToday(String time) {
    return 'At $time.';
  }

  @override
  String alertSosBannerTodayLate(String time) {
    return 'At $time. Arrived late.';
  }

  @override
  String alertSosBannerYesterday(String time) {
    return 'Yesterday at $time.';
  }

  @override
  String alertSosBannerYesterdayLate(String time) {
    return 'Yesterday at $time. Arrived late.';
  }

  @override
  String alertSosBannerDate(String date, String time) {
    return '$date at $time.';
  }

  @override
  String alertSosBannerDateLate(String date, String time) {
    return '$date at $time. Arrived late.';
  }

  @override
  String alertSosReceivedToday(String time) {
    return 'Received at $time.';
  }

  @override
  String alertSosReceivedYesterday(String time) {
    return 'Received yesterday at $time.';
  }

  @override
  String alertSosReceivedDate(String date, String time) {
    return 'Received $date at $time.';
  }

  @override
  String alertSosReceivedWhen(String when) {
    return 'SOS received $when.';
  }

  @override
  String get alertSosLocationNoTime =>
      'The time of this position is not known. Tap to see it on the map.';

  @override
  String alertSosWhereNoTime(String coords) {
    return 'Last location: $coords. The time of this position is not known.';
  }

  @override
  String alertSosPressedWhen(String when) {
    return 'SOS pressed $when.';
  }

  @override
  String alertSosPressedLate(String when) {
    return 'SOS pressed $when. It arrived late.';
  }

  @override
  String alertSosLocationMinutes(int n) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: 'Location from $n min ago. Tap to see it on the map.',
      one: 'Location from 1 min ago. Tap to see it on the map.',
    );
    return '$_temp0';
  }

  @override
  String alertSosLocationHours(int n) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: 'Location from more than $n hours ago. Tap to see it on the map.',
      one: 'Location from more than 1 hour ago. Tap to see it on the map.',
    );
    return '$_temp0';
  }

  @override
  String alertLocationAccuracy(int m) {
    return 'accurate to about $m m';
  }

  @override
  String get alertCopyCoordinates => 'Copy coordinates';

  @override
  String get alertCoordinatesCopied => 'Coordinates copied';

  @override
  String get alertOpenInMaps => 'Open in Maps';

  @override
  String get alertShowOnMap => 'Show on map';

  @override
  String get riskSelfHarm => 'Self-harm';

  @override
  String get riskSubstanceUse => 'Substance use';

  @override
  String get riskSubstanceAbuse => 'Substance abuse';

  @override
  String get riskAdultContent => 'Adult content';

  @override
  String get riskSexualContent => 'Sexual content';

  @override
  String get riskCyberbullying => 'Cyberbullying';

  @override
  String get riskGrooming => 'Grooming';

  @override
  String get riskViolence => 'Violence';

  @override
  String get riskHateSpeech => 'Hate speech';

  @override
  String get riskAiConcern => 'Concerning content';

  @override
  String get riskLateNight => 'Late at night';

  @override
  String get phoneSetupOtherSpaceClone =>
      'This phone has another secure space that may run cloned apps (more than one copy of the same app). OSRA may not be able to monitor it until it is turned off in the phone\'s Settings.';

  @override
  String get phoneSetupOtherSpaceWork => 'This phone has a work profile.';

  @override
  String get phoneSetupOtherSpaceOther =>
      'This phone has another space. OSRA may not reach the apps inside it.';

  @override
  String get phoneSetupTitle => 'Phone setup';

  @override
  String get phoneSetupNeverReported =>
      'This phone has not reported what it can do yet.';

  @override
  String phoneSetupReported(Object age) {
    return 'Reported $age';
  }

  @override
  String phoneSetupStale(Object age) {
    return 'Last reported $age — the phone may not have caught up yet.';
  }

  @override
  String get phoneSetupFixList => 'What to fix on the phone';

  @override
  String get phoneSetupNothingMissing =>
      'Every permission this phone needs is in place.';

  @override
  String phoneSetupOtherSpaces(Object count) {
    return 'Other spaces on this phone: $count';
  }

  @override
  String get phoneSetupFeatureLockScreen => 'Lock screen';

  @override
  String get phoneSetupFeaturePauseScreen => 'Pause screen';

  @override
  String get phoneSetupFeatureAppBlocking => 'App blocking';

  @override
  String get phoneSetupFeatureScreenTime => 'Screen time';

  @override
  String get phoneSetupFeatureWebFilter => 'Web filter';

  @override
  String get phoneSetupFeaturePauseInternet => 'Pause internet';

  @override
  String get phoneSetupFeatureLocation => 'Location';

  @override
  String get phoneSetupFeatureUninstallGuard => 'Uninstall protection';

  @override
  String get phoneSetupFeatureNotificationScan => 'Notification scan';

  @override
  String get phoneSetupFeatureCallSmsLog => 'Calls and texts';

  @override
  String get phoneSetupFeatureChildAccountAdmin => 'Standard account';

  @override
  String get phoneSetupStateReady => 'Ready';

  @override
  String get phoneSetupStateDegraded => 'Limited';

  @override
  String get phoneSetupStateUnavailable => 'Not available';

  @override
  String get phoneSetupStateNotSupported => 'Not in this version';

  @override
  String get grantAccessibility => 'Accessibility service';

  @override
  String get grantUsageAccess => 'Usage access';

  @override
  String get grantOverlay => 'Display over other apps';

  @override
  String get grantDeviceAdmin => 'Device admin';

  @override
  String get grantWebFilter => 'Web filter';

  @override
  String get grantLocation => 'Location (allow all the time)';

  @override
  String get grantPrivateDns => 'Private DNS';

  @override
  String get grantBattery => 'Battery: unrestricted';

  @override
  String get grantUsbDebugging => 'USB debugging off';

  @override
  String get grantInstallUpdates => 'Allow OSRA Kids to install its updates';

  @override
  String get phoneSetupUpdateStale =>
      'This phone could not check for the latest OSRA Kids update.';

  @override
  String get updateWindowsFirstTitle => 'Update Windows first';

  @override
  String get updateWindowsFirstBody =>
      'OSRA Kids can\'t update on this computer until Windows has all its updates.';

  @override
  String get phoneSetupRulesNotActive =>
      'Your latest rules are not active on this iPhone yet. Open OSRA Kids on it while it is online, and it will try again.';

  @override
  String get grantNotificationListener => 'Notification access';

  @override
  String get grantNotifications => 'OSRA Kids notifications';

  @override
  String phoneSetupOffSince(String time) {
    return 'Off since $time';
  }

  @override
  String get grantFullScreenIntent => 'Full-screen alerts';

  @override
  String get grantMiuiPopup => 'Background pop-up windows';

  @override
  String get grantFamilyControls => 'Screen Time (Family Controls)';

  @override
  String get grantBackgroundRefresh => 'Background app refresh';

  @override
  String get appGroupsTitle => 'App groups on this iPhone';

  @override
  String get appsTabAndroidHeading => 'Android apps';

  @override
  String get appsTabIphoneHeading => 'iPhone apps';

  @override
  String get appGroupsEditorNote =>
      'Manage iPhone apps from the Apps tab. The rules on this screen apply to Android apps only.';

  @override
  String get appGroupsBlockOnlyAdds =>
      'Turning this switch off doesn\'t lift a block set on the iPhone itself.';

  @override
  String appGroupsCounts(Object apps, Object categories, Object sites) {
    return 'Apps $apps · Categories $categories · Websites $sites';
  }

  @override
  String get appGroupsBlock => 'Block';

  @override
  String get appGroupsSaveFailed => 'Could not save the change. Try again.';

  @override
  String get setupMonitoringTitle => 'Which apps should OSRA watch for you?';

  @override
  String get setupMonitoringAppBarTitle => 'Social apps';

  @override
  String get setupMonitoringIntro =>
      'OSRA checks messages in these apps for signs of bullying, grooming or self-harm, and tells you when it finds something. Tick the apps you want; you can change this any time in the rules.';

  @override
  String get setupMonitoringConsent =>
      'A flagged message excerpt is kept for 90 days and an alert for 12 months. Nothing is read from an app you untick.';

  @override
  String get setupMonitoringContinue => 'Continue';

  @override
  String get appRuleHiddenOnIphone =>
      'On the iPhone, this app is hidden instead of showing the OSRA Kids screen.';

  @override
  String get alertTitleRing => 'Phone ring';

  @override
  String alertBodyRingChildDismissed(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          'The ring alert was dismissed on the phone $countString times. It is still ringing.',
      one: 'The ring alert was dismissed on the phone. It is ringing again.',
    );
    return '$_temp0';
  }

  @override
  String get alertBodyRingPinStopped =>
      'The ring was stopped on the phone with the parent PIN.';

  @override
  String get alertBodyRingParentStopped =>
      'A parent stopped the ring from the OSRA app.';

  @override
  String get alertBodyRingTimedOut =>
      'The ring ended by itself after 5 minutes.';

  @override
  String get alertBodyRingAfterRestart =>
      'The ring ended after the phone was restarted.';

  @override
  String get commandRefusedRingUnsupportedOs =>
      'This iPhone cannot ring yet. It needs iOS 26 or later.';

  @override
  String commandRefusedRingAlarmPermission(String device) {
    return '$device didn\'t ring: ringing is off on that device. Ask your child to open OSRA Kids there and turn ringing on in Settings.';
  }

  @override
  String get webSiteNamesOnlyNote =>
      'Names of sites and online services this phone connected to, not the pages opened. Kept for 90 days.';

  @override
  String webSiteVisits(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Visited $count times',
      one: 'Visited once',
    );
    return '$_temp0';
  }

  @override
  String webSiteSeenRange(String first, String last) {
    return '$first to $last';
  }

  @override
  String webSitesSummary(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count sites visited',
      one: '1 site visited',
      zero: 'No sites visited',
    );
    return '$_temp0';
  }

  @override
  String get showPassword => 'Show password';

  @override
  String get hidePassword => 'Hide password';

  @override
  String get passwordMinHint => 'At least 12 characters.';

  @override
  String get familyNameHelper => 'Other parents you invite will see this.';

  @override
  String get errorNoConnection =>
      'Can\'t reach OSRA. Check your internet connection and try again.';

  @override
  String get errorCheckServerAddress =>
      'If you set a server address, check it too.';

  @override
  String get errorServerUnavailable =>
      'OSRA is not responding right now. Try again in a few minutes.';

  @override
  String get errorSomethingWentWrong => 'Something went wrong. Try again.';

  @override
  String get authSignInFailed => 'Something went wrong. Try again.';

  @override
  String get authMfaReenrollRequired =>
      'Your two-step verification was reset, but the new authenticator isn\'t set up yet. Tap \"Lost your authenticator?\" and request a reset again.';

  @override
  String get familyInviteFailed =>
      'Couldn\'t send invite. Check the email and try again.';

  @override
  String get digestPrefsTimezonePickerTitle => 'Choose time zone';

  @override
  String get digestPrefsTimezoneSearchHint =>
      'Search city or offset (for example Dubai, +4)';

  @override
  String get digestPrefsTimezoneEmpty => 'No matching time zones';

  @override
  String get alertDeviceRestartedTitle => 'Device restarted';

  @override
  String get alertCategoryDeviceRestarted => 'Device restart';

  @override
  String alertAtTime(String time) {
    return 'at $time';
  }

  @override
  String alertYesterdayAtTime(String time) {
    return 'yesterday at $time';
  }

  @override
  String alertOnDateAtTime(String date, String time) {
    return 'on $date at $time';
  }

  @override
  String alertDetailSent(String when) {
    return 'Sent $when';
  }

  @override
  String alertDetailRecorded(String when) {
    return 'Recorded by OSRA $when';
  }

  @override
  String alertDeviceRestartedBodyMinutes(
      String device, String when, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: 'after $minutes minutes',
      one: 'after 1 minute',
      zero: 'in less than a minute',
    );
    return '$device restarted $when and was back $_temp0.';
  }

  @override
  String alertDeviceRestartedBodyHours(String device, String when, int hours) {
    String _temp0 = intl.Intl.pluralLogic(
      hours,
      locale: localeName,
      other: '$hours hours',
      one: '1 hour',
    );
    return '$device restarted $when and was back after about $_temp0.';
  }

  @override
  String get alertTitleSocialConcern => 'Social safety alert';

  @override
  String get alertTitleGamingChat => 'Gaming chat alert';

  @override
  String get alertCategorySocialConcern => 'Social safety';

  @override
  String get alertCategoryGamingChat => 'Gaming chat';

  @override
  String socialAlertFlaggedInApp(String app) {
    return 'Flagged for review in $app';
  }

  @override
  String get socialAlertOpenActivity => 'Open Social activity';

  @override
  String get socialAlertPreviewNoPermissionTitle =>
      'Preview unavailable for your account';

  @override
  String get socialAlertPreviewNoPermissionBody =>
      'Ask the family owner to enable Social access to view the encrypted preview. Alert details and the conversation guide remain available here.';

  @override
  String get socialAlertPreviewExpiredTitle => 'Preview no longer available';

  @override
  String get socialAlertPreviewExpiredBody =>
      'The encrypted preview has expired or was not stored for this alert. Alert details and the conversation guide remain saved here.';

  @override
  String get socialAlertUnavailableTitle => 'Alert unavailable';

  @override
  String get socialAlertUnavailableBody =>
      'This alert could not be found. Open Alerts to review recent activity.';

  @override
  String get socialAlertViewAll => 'All alerts';

  @override
  String get locationUpdatedJustNow => 'Updated just now';

  @override
  String locationUpdatedMinutes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Updated $count min ago',
      one: 'Updated 1 min ago',
    );
    return '$_temp0';
  }

  @override
  String locationUpdatedHours(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Updated $count hours ago',
      one: 'Updated 1 hour ago',
    );
    return '$_temp0';
  }

  @override
  String locationUpdatedDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Updated $count days ago',
      one: 'Updated 1 day ago',
    );
    return '$_temp0';
  }

  @override
  String get locationUpdatedUnknown => 'Update time unknown';

  @override
  String get locationFindingAddress => 'Finding address…';

  @override
  String get locationAddressUnavailable => 'Address not available';

  @override
  String locationMapSemantics(String name) {
    return 'Map showing where $name is';
  }

  @override
  String get locationRecentre => 'Centre on the latest location';

  @override
  String get undo => 'Undo';

  @override
  String hoursShort(int hours) {
    return '$hours h';
  }

  @override
  String get appStateAllowed => 'Allowed';

  @override
  String get appStateBlocked => 'Blocked';

  @override
  String appStateLimit(String limit) {
    return 'Limit $limit a day';
  }

  @override
  String appAllowedSnack(String app) {
    return '$app allowed';
  }

  @override
  String appLimitSnack(String app, String limit) {
    return '$app limited to $limit a day';
  }

  @override
  String appsFilterAll(int count) {
    return 'All ($count)';
  }

  @override
  String appsFilterBlocked(int count) {
    return 'Blocked ($count)';
  }

  @override
  String appsFilterLimited(int count) {
    return 'Time limits ($count)';
  }

  @override
  String get appsNoMatch => 'No apps match';

  @override
  String get appsSentToPhone => 'Sent to phone';

  @override
  String get appsNotYetOnIphone => 'Not yet available on iPhone';

  @override
  String iphoneAppDetailsTitle(String child) {
    return 'App details stay on $child\'s iPhone';
  }

  @override
  String iphoneAppDetailsBody(String child) {
    return 'Apple doesn\'t share the list of apps or minutes used with other apps. You can still block apps and set limits from $child\'s iPhone.';
  }

  @override
  String get iphoneAppDetailsHowItWorks => 'How it works';

  @override
  String screenTimeShownOnIphone(String child) {
    return 'Screen time: shown on $child\'s iPhone';
  }

  @override
  String get iphoneHowItWorksTitle => 'How app control works on iPhone';

  @override
  String iphoneHowItWorksStep1(String child) {
    return 'Open OSRA Kids on $child\'s iPhone and group the apps you want to manage.';
  }

  @override
  String get iphoneHowItWorksStep2 =>
      'Each app group appears in OSRA on your phone so you can block or allow it anytime.';

  @override
  String iphoneHowItWorksStep3(String child) {
    return 'To check minutes used per app, open Settings > Screen Time on $child\'s iPhone.';
  }

  @override
  String get appAboutThisApp => 'About this app';

  @override
  String appBlockedNamedSnack(String app) {
    return '$app blocked';
  }

  @override
  String get socialCheckMessagesIn => 'Check messages in';

  @override
  String socialNotOnChildPhone(String child, int count) {
    return 'Not on $child\'s phone ($count)';
  }

  @override
  String get socialChecking => 'Checking';

  @override
  String get socialOff => 'Off';

  @override
  String get socialCommentsAndChats => 'Comments and chats';

  @override
  String socialSearchedRow(String query) {
    return 'Searched: “$query”';
  }

  @override
  String get socialNewAppsBanner =>
      'You can now choose YouTube, Telegram, Reddit and Messenger too.';

  @override
  String get socialPrivacyLine =>
      'OSRA only flags concerning messages. It never shows you every chat.';

  @override
  String get socialInAppSearchTitle => 'Searches in other apps';

  @override
  String get socialInAppSearchDesc =>
      'Check searches in apps like games, video and shopping apps. Maps, banking, health and helpline apps are never checked.';

  @override
  String get selectAll => 'Select all';

  @override
  String socialAlertCountTitle(int count, String app) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count concerning messages on $app',
      one: '1 concerning message on $app',
    );
    return '$_temp0';
  }

  @override
  String socialAlertFromContactOnly(String contact) {
    return 'From $contact';
  }

  @override
  String socialAlertLatestAt(String time) {
    return 'Latest $time';
  }

  @override
  String get socialAlertUnknownContact => 'an unknown contact';

  @override
  String socialAlertMorePush(int count, String child, String app) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count more concerning messages for $child on $app',
      one: '1 more concerning message for $child on $app',
    );
    return '$_temp0';
  }

  @override
  String socialAlertNewSince(int count) {
    return '+$count new';
  }

  @override
  String phoneSetupStepsLeftThisPhone(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count steps',
      one: '1 step',
    );
    return 'Setting up this phone: $_temp0 left';
  }

  @override
  String get phoneSetupProtected => 'This phone is protected.';

  @override
  String phoneSetupStepsLeft(String childName, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count steps',
      one: '1 step',
    );
    return 'Setting up $childName\'s phone: $_temp0 left';
  }

  @override
  String get alertTitleSetupComplete => 'Phone is protected';

  @override
  String get alertTitleSetupIncomplete => 'Phone setup needs attention';

  @override
  String alertBodySetupCompleted(String childName) {
    return '$childName\'s phone is protected.';
  }

  @override
  String alertBodySetupIncomplete(String childName, int count, String steps) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count setup steps',
      one: '1 setup step',
    );
    return '$childName\'s phone still has $_temp0 left after 30 minutes$steps.';
  }

  @override
  String alertBodySetupIncompleteGeneric(String childName) {
    return '$childName\'s phone setup is still incomplete after 30 minutes.';
  }

  @override
  String alertBodyDataCleared(String model) {
    return 'OSRA Kids was reinstalled on $model. Its protection was off until it was paired again.';
  }

  @override
  String alertBodyAppUninstalled(String childName, String model) {
    return 'OSRA Kids was uninstalled from $childName\'s $model.';
  }

  @override
  String alertBodyLockScreenMissing(String model) {
    return 'OSRA can\'t show the lock screen on $model right now and keeps trying. An error can cause this too. Please check the computer yourself.';
  }

  @override
  String get alertBodyProtectionRemovedForUninstall =>
      'The parent PIN was used to turn off OSRA\'s protection on your child\'s device, so the app can now be uninstalled. If you or another parent didn\'t do this, check the device.';

  @override
  String accessRequestTitle(String child, String app) {
    return '$child asks to use $app';
  }

  @override
  String accessRequestBlockedTitle(String app, String child) {
    return '$app was blocked on $child\'s phone';
  }

  @override
  String accessRequestBody(String child) {
    return '$child tapped \"Request access\" on the block screen.';
  }

  @override
  String accessRequestBlockedBody(String child) {
    return '$child tried to open it. Nothing for you to do.';
  }

  @override
  String get accessRequestAllow => 'Allow';

  @override
  String get accessRequestAllowing => 'Allowing…';

  @override
  String get accessRequestKeepBlocked => 'Keep blocked';

  @override
  String accessRequestDisclosure(String app) {
    return '$app will be allowed from now on. Bedtime, school time and Pause still apply.';
  }

  @override
  String accessRequestAllowFailed(String app) {
    return 'Couldn\'t allow $app. Check your connection and try again.';
  }

  @override
  String accessRequestReadOnly(String owner) {
    return 'Only $owner can answer this request. Ask them to open OSRA.';
  }

  @override
  String accessRequestAllowedBy(String actor, String app, String timeSuffix) {
    return '$actor allowed $app$timeSuffix';
  }

  @override
  String accessRequestKeptBlockedBy(
      String actor, String app, String timeSuffix) {
    return '$actor kept $app blocked$timeSuffix';
  }

  @override
  String accessRequestAllowedByYou(String app, String timeSuffix) {
    return 'You allowed $app$timeSuffix';
  }

  @override
  String accessRequestKeptBlockedByYou(String app, String timeSuffix) {
    return 'You kept $app blocked$timeSuffix';
  }

  @override
  String get accessRequestHandled => 'This request was handled';

  @override
  String accessRequestAllowedSnack(String app) {
    return 'You allowed $app';
  }

  @override
  String accessRequestKeptBlockedSnack(String app) {
    return 'You kept $app blocked';
  }

  @override
  String accessRequestAllowLabel(String app) {
    return 'Allow $app';
  }

  @override
  String accessRequestKeepBlockedLabel(String app) {
    return 'Keep $app blocked';
  }

  @override
  String get alertsOffBannerBody =>
      'Alerts are off. You won\'t hear about urgent messages.';

  @override
  String get alertsOffTurnOnAction => 'Turn on alerts';

  @override
  String pairP05Title(String child) {
    return 'Connect $child\'s phone';
  }

  @override
  String get pairP05TitleGeneric => 'Connect your child\'s phone';

  @override
  String pairP05Subtitle(String child) {
    return 'On $child\'s phone, install OSRA Kids, then scan this.';
  }

  @override
  String get pairP05SubtitleGeneric =>
      'Install OSRA Kids on the child\'s phone, then scan this.';

  @override
  String get pairP05OrTypeCode => 'Or type this code';

  @override
  String pairP05ValidFor(String time) {
    return 'Valid for $time';
  }

  @override
  String get pairP05CodeExpired => 'Code expired';

  @override
  String get pairP05NewCode => 'New code';

  @override
  String pairP05WaitingFor(String child) {
    return 'Waiting for $child\'s phone…';
  }

  @override
  String get pairP05WaitingGeneric => 'Waiting for the child\'s phone…';

  @override
  String get pairP05Connected => 'Phone connected.';

  @override
  String get pairP05SendInstallLink => 'Send install link';

  @override
  String get pairP05InstallLinkCopied => 'Install link copied to share.';

  @override
  String get pairP05InstallShareText =>
      'Open this link on the child\'s device to install OSRA Kids.';

  @override
  String get pairP05SkipForNow => 'Skip for now';

  @override
  String timeRequestTitle(String child, int minutes) {
    return '$child asked for $minutes more minutes today';
  }

  @override
  String timeRequestTitleOnDate(String child, int minutes, String date) {
    return '$child asked for $minutes more minutes on $date';
  }

  @override
  String extraScreenTimeForDate(String date) {
    return 'Extra screen time for $date';
  }

  @override
  String get extraScreenTimeExpired =>
      'Extra screen time request from an earlier day';

  @override
  String timeRequestExpiredOnDate(String date) {
    return 'Expired — this request was for $date';
  }

  @override
  String get timeRequestExpired => 'This request has expired';

  @override
  String timeRequestGrant(String minutes) {
    return '+$minutes min';
  }

  @override
  String get timeRequestDecline => 'Not today';

  @override
  String timeRequestGrantedBy(String actor, int minutes) {
    return '$actor already gave $minutes minutes today';
  }

  @override
  String timeRequestGrantedByYou(int minutes) {
    return 'You already gave $minutes minutes today';
  }

  @override
  String timeRequestGrantedEarlierBy(String actor, int minutes) {
    return '$actor gave $minutes minutes';
  }

  @override
  String timeRequestGrantedEarlierByYou(int minutes) {
    return 'You gave $minutes minutes';
  }

  @override
  String timeRequestDeclinedBy(String actor) {
    return '$actor already declined this request';
  }

  @override
  String get timeRequestDeclinedByYou => 'You already declined this request';

  @override
  String timeRequestDecidedAt(String time) {
    return 'Decided $time';
  }

  @override
  String homeTimeRequestGrantedSnack(String child, int minutes) {
    return 'Gave $child $minutes more minutes';
  }

  @override
  String homeTimeRequestDeclinedSnack(String child) {
    return 'Declined $child\'s request';
  }

  @override
  String get alertExcerptLimit =>
      'You see a short excerpt, not the whole conversation.';

  @override
  String get p15CanBeWrong =>
      'Possible concern — automatic checks can be wrong.';

  @override
  String get p15PreviewLoadFailed =>
      'Couldn\'t load the preview. Check your connection and try again.';

  @override
  String get p15ActionsHeader => 'What you can do';

  @override
  String p15TalkWithChild(String child) {
    return 'Talk with $child';
  }

  @override
  String p15HelpChildBlockContact(String child, String contact) {
    return 'Help $child block $contact';
  }

  @override
  String p15HelpBlockGuideBody(String child, String app, String contact) {
    return 'Sit with $child and open $app together to block $contact and mute their messages.';
  }

  @override
  String get p15AdjustLimits => 'Adjust screen time & bedtime';

  @override
  String get p15ReviewAppRules => 'Review app rules';

  @override
  String get p15IphoneNotYet => 'Not yet available on iPhone';

  @override
  String get p14LevelUrgent => 'Urgent';

  @override
  String get p14LevelCheckSoon => 'Check soon';

  @override
  String get p14LevelInfo => 'Info';

  @override
  String get p14FilterAll => 'All';

  @override
  String p14GroupedCount(int count, String time) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count times · last $time',
      one: '1 time · last $time',
    );
    return '$_temp0';
  }

  @override
  String webCategoryNotBlockedOn(String device) {
    return 'Not blocked on $device';
  }

  @override
  String webFilterIphoneCan(String device) {
    return 'On $device, OSRA can only block adult websites and the sites you add.';
  }

  @override
  String get webCategoryNotOnIphone => 'Not on iPhone';

  @override
  String webSitesFirstOnly(int count, String device) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    return 'On $device, only the first $countString sites in this list count.';
  }

  @override
  String get webFilterIphoneBrowsers =>
      'On iPhone, this works in Safari and other browsers. SafeSearch and YouTube Restricted Mode aren\'t available on iPhone yet.';

  @override
  String get p12NotBlockingYet => 'Not blocking yet';

  @override
  String get p12IphoneBlockedSitesOnly =>
      'On iPhone, the sites you block are blocked in Safari and other browsers. Categories and SafeSearch aren\'t available on iPhone yet.';

  @override
  String get p12AllowSite => 'Allow site';

  @override
  String get p12RecentlyBlocked => 'Recently blocked';

  @override
  String get p12BlockSiteTitle => 'Block a site';

  @override
  String get p12AllowSiteTitle => 'Allow a site';

  @override
  String get privacyMenu => 'Privacy and data';

  @override
  String get privacyTitle => 'Privacy and data';

  @override
  String get privacyKeptHeader => 'Kept, then deleted automatically';

  @override
  String get privacyFullDetails => 'Full details';

  @override
  String get privacyRowExcerpts => 'Flagged message parts';

  @override
  String get privacyRowAlerts => 'Alerts';

  @override
  String get privacyRowLocation => 'Location history';

  @override
  String get privacyRowStoredIn => 'Stored in';

  @override
  String get privacyStorageFrankfurt => 'European Union (Frankfurt, Germany)';

  @override
  String get privacyStorageStockholm => 'European Union (Stockholm, Sweden)';

  @override
  String get privacyStorageIreland => 'European Union (Ireland)';

  @override
  String reportWindowDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count days',
      one: '1 day',
    );
    return '$_temp0';
  }

  @override
  String privacyDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count days',
      one: '1 day',
    );
    return '$_temp0';
  }

  @override
  String privacyMonths(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count months',
      one: '1 month',
    );
    return '$_temp0';
  }

  @override
  String get privacyWhoCanSee => 'Who can see data';

  @override
  String get privacyWhoCanSeeDesc =>
      'Adults in the family and what each can see';

  @override
  String get privacyManage => 'Manage';

  @override
  String get privacyCopyTitle => 'Get a copy of your family data';

  @override
  String get privacyCopyDesc =>
      'Email us from the address you sign in with. We answer within one month.';

  @override
  String get privacyCopyAction => 'Email';

  @override
  String get privacyConsentTitle => 'Consent for each child';

  @override
  String get privacyConsentDesc => 'Review or withdraw, child by child';

  @override
  String get privacyOpen => 'Open';

  @override
  String get privacyChooseChild => 'Choose a child';

  @override
  String get privacyNoChildren => 'No children added yet.';

  @override
  String get privacyDeleteFamilyTitle => 'Delete family account';

  @override
  String get privacyDeleteFamilyDesc =>
      'Deletes the whole family, including the data of every child, at once. Asks for your password.';

  @override
  String get privacyDeleteSelfTitle => 'Delete my account';

  @override
  String get privacyDeleteSelfDesc =>
      'Deletes only your own account. The family carries on.';

  @override
  String get privacyDeleteAction => 'Delete…';

  @override
  String get privacyLoadFailed =>
      'Could not load what is kept. Check your connection and try again.';

  @override
  String get privacyLoadFailedServer =>
      'Couldn\'t load this right now. Try again in a moment.';

  @override
  String get privacyRetry => 'Try again';

  @override
  String get homeTabHome => 'Home';

  @override
  String get homeTabFamily => 'Parents';

  @override
  String get homeTabSettings => 'Settings';

  @override
  String get homeFilterAll => 'All';

  @override
  String get homeNeedsYou => 'Needs you';

  @override
  String homeSafetyAlertsToReview(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count safety alerts to review',
      one: '1 safety alert to review',
    );
    return '$_temp0';
  }

  @override
  String homeDurationHoursMinutes(String hours, String minutes) {
    return '$hours $minutes';
  }

  @override
  String homeRecordedOfLimit(String used, String limit) {
    return '$used recorded · Limit $limit';
  }

  @override
  String homeRecordedOnly(Object used) {
    return '$used recorded';
  }

  @override
  String homeLimitOnly(Object limit) {
    return 'Limit $limit';
  }

  @override
  String homeRecordedNoLimit(Object used) {
    return '$used recorded · No limit today';
  }

  @override
  String get homeNoLimitToday => 'No limit today';

  @override
  String get homeRecordedUnavailable =>
      'Today\'s recorded time isn\'t available yet.';

  @override
  String get homeNoDailyLimitSet => 'No daily limit set';

  @override
  String get homeLimitUnavailable => 'Limit not available right now';

  @override
  String homeTimeLeft(String duration) {
    return '$duration left';
  }

  @override
  String homeOfLimit(String limit) {
    return 'of $limit';
  }

  @override
  String get homeSeenJustNow => 'Seen just now';

  @override
  String homeSeenAgo(String duration) {
    return 'Seen $duration ago';
  }

  @override
  String homeOfflineFor(String duration) {
    return 'Offline for $duration';
  }

  @override
  String get homeStateAtSchool => 'At school';

  @override
  String get homeStateBedtime => 'Bedtime';

  @override
  String get homeStateFreeTime => 'Free time';

  @override
  String get homeStateHomework => 'Homework';

  @override
  String get homeStatePaused => 'Paused';

  @override
  String homeBatteryPct(String pct) {
    return 'Battery $pct';
  }

  @override
  String get homeBonusPlus15 => '+15 min';

  @override
  String get homeBonusPlus30 => '+30 min';

  @override
  String get homeBonusPlus1h => '+1 h';

  @override
  String get homeBonusPlus2h => '+2 h';

  @override
  String get homeBonusRestOfToday => 'Rest of today';

  @override
  String get homeBonusRestOfTodayGranted => 'No limit for the rest of today.';

  @override
  String get homePauseInternet => 'Pause internet';

  @override
  String get homeResumeInternet => 'Resume internet';

  @override
  String get homeLockAllDevices => 'Lock';

  @override
  String get homeUnlockAllDevices => 'Unlock';

  @override
  String get homeNotYetAvailable => 'Not yet available';

  @override
  String get homeNotYetOnIphone => 'Not yet available on iPhone';

  @override
  String get homeIosExtraTimeNotYet =>
      'Extra time isn\'t available on iPhone yet.';

  @override
  String get homeIosAutoLiftNote =>
      'On iPhone, Lock and Pause end by themselves after 24 hours. Lock again if you need longer.';

  @override
  String get homeKeepBlocked => 'Keep blocked';

  @override
  String get homeNotToday => 'Not today';

  @override
  String homeTimeRequestTitle(String child, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$child asked for $minutes more minutes of screen time',
      one: '$child asked for 1 more minute of screen time',
    );
    return '$_temp0';
  }

  @override
  String homeAccessRequestTitle(String child, String app) {
    return '$child asked to open $app';
  }

  @override
  String get homeSentToPhone => 'Sent to phone';

  @override
  String homeSendingBonusSnack(String duration) {
    return 'Adding $duration for today';
  }

  @override
  String get homeExampleBadge => 'Example';

  @override
  String get p01WelcomeSubtitle =>
      'A clearer view of your family\'s digital day.';

  @override
  String get p01ExampleBadge => 'Example';

  @override
  String get p01NoAdsLine => 'No ads. Your family\'s data is never sold.';

  @override
  String get p01PreviewScreenTimeValue => '1 h 20 min left';

  @override
  String get p01PreviewBedtimeValue => '21:30 → 07:00';

  @override
  String get p01PreviewAppsValue => '2 blocked';

  @override
  String get p01PreviewLocationValue => 'At school';

  @override
  String appsFilterAllowed(Object count) {
    return 'Allowed ($count)';
  }

  @override
  String appsLimitSheetTitle(Object app) {
    return 'Daily limit for $app';
  }

  @override
  String get appsNoLimit => 'No limit';

  @override
  String get appsIphoneNoAppList =>
      'The iPhone doesn\'t send its app list yet.';

  @override
  String get p14DayToday => 'Today';

  @override
  String get p14DayYesterday => 'Yesterday';

  @override
  String get locationP13AllChildren => 'All';

  @override
  String get locationP13Refresh => 'Refresh';

  @override
  String get locationP13Refreshing => 'Checking…';

  @override
  String get locationP13Directions => 'Directions';

  @override
  String get locationP13EarlierToday => 'Earlier today';

  @override
  String get locationP13EarlierTodayEmpty =>
      'No earlier places recorded today.';

  @override
  String get locationP13SavedPlacesTitle => 'Saved places';

  @override
  String get locationP13AddPlace => 'Add place';

  @override
  String get locationP13AlertsEnterLeave => 'Arrive & leave alerts';

  @override
  String get locationP13AlertsEnterOnly => 'Arrive alert';

  @override
  String get locationP13AlertsLeaveOnly => 'Leave alert';

  @override
  String get locationP13AlertsOff => 'Alerts off';

  @override
  String get locationP13NoLocationYet => 'No location reported yet.';

  @override
  String get locationP13RingNotYetOnIphone => 'Not yet available on iPhone';

  @override
  String locationP13RadiusMeters(String meters) {
    return '$meters m radius';
  }

  @override
  String hoursMinutesShort(int hours, int minutes) {
    return '$hours h $minutes min';
  }

  @override
  String get insightsNoDailyLimit => 'No daily limit';

  @override
  String insightsBonusIncluded(String minutes) {
    return '+$minutes bonus';
  }

  @override
  String insightsRingUsedOfLimit(String used, String limit) {
    return '$used of $limit';
  }

  @override
  String insightsRingOverLimit(String minutes) {
    return 'Over by $minutes';
  }

  @override
  String insightsRingLeft(String minutes) {
    return '$minutes left';
  }

  @override
  String get insightsRecordedScreenTime => 'Recorded screen time';

  @override
  String get insightsRecordedMayBeIncomplete =>
      'Recorded time may be incomplete or change later.';

  @override
  String insightsRingRecordedOnly(String used) {
    return '$used recorded';
  }

  @override
  String insightsRingLimitOnly(String limit) {
    return 'Limit $limit';
  }

  @override
  String get insightsAttributedToApps => 'Time attributed to apps';

  @override
  String get insightsAttributedCenterCaption => 'across apps';

  @override
  String get insightsAppTimesMayDiffer =>
      'App times can add up to more or less than the recorded total.';

  @override
  String get insightsAppBreakdownUnavailable =>
      'App breakdown unavailable for this period';

  @override
  String insightsBreakdownHeaderA11y(String basis, String total) {
    return '$basis, $total';
  }

  @override
  String insightsAppShareA11y(String app, String amount, int pct) {
    return '$app, $amount, $pct percent';
  }

  @override
  String insightsTrendRecordedPeakAndAvg(String peak, String avg) {
    return 'Recorded time · Highest $peak · Average $avg a day';
  }

  @override
  String get insightsTrendDayList => 'Recorded time by day';

  @override
  String insightsTrendDayPointA11y(String date, String amount) {
    return '$date, $amount recorded';
  }

  @override
  String get insightsCategoriesTitle => 'Time by category';

  @override
  String get insightsAllCategories => 'All';

  @override
  String get insightsCategorySocial => 'Social';

  @override
  String get insightsCategoryVideo => 'Video & audio';

  @override
  String get insightsCategoryGames => 'Games';

  @override
  String get insightsCategoryBrowsing => 'Browsing';

  @override
  String get insightsCategoryLearning => 'Learning';

  @override
  String get insightsCategoryCommunication => 'Messaging';

  @override
  String get insightsCategoryOther => 'Other';

  @override
  String get insightsAppsTitle => 'Apps';

  @override
  String get insightsSortTime => 'By time';

  @override
  String get insightsSortCategory => 'By category';

  @override
  String get insightsTrendTitle => 'Daily trend';

  @override
  String get insightsTrendLimitLine => 'Daily limit';

  @override
  String insightsTrendPeakAndAvg(String peak, String avg) {
    return 'Highest $peak · Average $avg a day';
  }

  @override
  String get insightsTimelineTitle => 'Activity timeline';

  @override
  String get insightsTimelineEmpty => 'No recent activity in this period';

  @override
  String insightsTimelineShowAll(int count) {
    return 'Show all ($count)';
  }

  @override
  String get insightsTimelineShowLess => 'Show less';

  @override
  String get insightsTimelineBlockedSite => 'Blocked site';

  @override
  String get insightsTimelineVisitedSite => 'Visited site';

  @override
  String get insightsTimelineSocialConcern => 'Message to check';

  @override
  String get insightsTimelineCall => 'Phone call';

  @override
  String get insightsTimelineSms => 'Text message';

  @override
  String get insightsTimelineLocked => 'Device locked';

  @override
  String insightsSharePercent(int pct) {
    return '$pct%';
  }

  @override
  String get registerCheckInbox => 'Check your email inbox to continue.';

  @override
  String get verifyEmailTitle => 'Confirm your email';

  @override
  String verifyEmailBody(String email) {
    return 'We sent a link to $email. Open it to finish setting up OSRA. You can open it on any device.';
  }

  @override
  String get verifyEmailCheckButton => 'I\'ve confirmed it';

  @override
  String get verifyEmailNotYet =>
      'Not confirmed yet. Open the link in the email first, then try again.';

  @override
  String get verifyEmailCheckFailed =>
      'Couldn\'t check your email confirmation. Try again.';

  @override
  String get verifyEmailResend => 'Send a new link';

  @override
  String get verifyEmailResent =>
      'If the email didn\'t arrive, a new link is on its way. Check your spam folder too.';

  @override
  String get verifyEmailResendFailed =>
      'Couldn\'t send that. Check your connection and try again.';

  @override
  String verifyEmailSendFailed(String email) {
    return 'We couldn\'t send the email to $email. Try again in a few minutes.';
  }

  @override
  String get phoneSectionTitle => 'Text-message codes';

  @override
  String get phoneSectionBody =>
      'Get a 6-digit sign-in code by text message. If you also set up an authenticator app, OSRA asks for its code instead.';

  @override
  String get phoneStatusNone => 'No phone number added';

  @override
  String phoneStatusVerified(String masked) {
    return 'Phone number ending in $masked';
  }

  @override
  String get smsStatusOn => 'Text-message codes are on';

  @override
  String get smsStatusOff => 'Text-message codes are off';

  @override
  String get phoneAddButton => 'Add phone number';

  @override
  String get phoneChangeButton => 'Change phone number';

  @override
  String get smsTurnOnButton => 'Turn on text-message codes';

  @override
  String get smsTurnOffButton => 'Turn off text-message codes';

  @override
  String get smsSignOutNote =>
      'Turning codes on or off, or changing your number, signs you out on every device, including this one.';

  @override
  String get phoneStatusLoadFailed =>
      'Couldn\'t load your phone settings. Try again.';

  @override
  String get phoneVerifyTitle => 'Verify your phone number';

  @override
  String get phoneChangeTitle => 'Change your phone number';

  @override
  String phoneNumberHelper(String example) {
    return 'Include the country code, for example $example.';
  }

  @override
  String get phoneSendCode => 'Send code';

  @override
  String phoneCodeSent(String masked) {
    return 'We sent a 6-digit code to the number ending in $masked.';
  }

  @override
  String get phoneCodeLabel => 'Code';

  @override
  String get phoneConfirmButton => 'Confirm';

  @override
  String get phoneResend => 'Send a new code';

  @override
  String phoneVerifiedDone(String masked) {
    return 'The number ending in $masked is verified.';
  }

  @override
  String get smsLoginTitle => 'Enter the code from your text message';

  @override
  String smsLoginBody(String masked) {
    return 'We sent a 6-digit code to the phone ending in $masked. It expires in 5 minutes.';
  }

  @override
  String get smsLoginVerify => 'Verify and sign in';

  @override
  String get smsLoginCantGetCode => 'Can\'t get the code? Use a recovery code';

  @override
  String get smsLoginStartOver => 'Start again';

  @override
  String get securitySignedOutNotice =>
      'Your sign-in settings changed, so you were signed out on every device. Sign in again.';

  @override
  String phoneErrInvalidNumber(String example) {
    return 'Enter the full number with the country code, for example $example.';
  }

  @override
  String get phoneErrCountry =>
      'Text-message codes aren\'t available for numbers in that country yet.';

  @override
  String get phoneErrAuthenticatorNeeded =>
      'Enter the current code from your authenticator app to confirm it\'s you.';

  @override
  String get phoneErrCooldown =>
      'We just sent a code. Wait a minute before asking for another.';

  @override
  String get phoneErrDailyLimit =>
      'You\'ve asked for too many codes today. Try again tomorrow, or use a recovery code.';

  @override
  String get phoneErrSmsUnavailable =>
      'We can\'t send text messages right now. Try again in a few minutes.';

  @override
  String get phoneErrSmsDisabled =>
      'Text-message codes are switched off for now.';

  @override
  String get phoneErrDeliveryFailed =>
      'We couldn\'t send a text to that number. Check it and try again.';

  @override
  String get phoneErrWrongCode =>
      'That code isn\'t right. Check the text message and try again.';

  @override
  String get phoneErrExpired => 'That code has expired. Ask for a new one.';

  @override
  String get phoneErrTooManyWrong =>
      'Too many wrong codes. Ask for a new code, or use a recovery code.';

  @override
  String get phoneErrNotVerified => 'Add and confirm a phone number first.';

  @override
  String get smsErrUnavailableAtLogin =>
      'We couldn\'t send a code to your phone. Use a recovery code, or reset two-step verification.';

  @override
  String get smsErrUseAuthenticator =>
      'Use the code from your authenticator app to sign in.';

  @override
  String get socialContextBeforeLabel => 'Earlier messages';

  @override
  String get socialContextFlaggedLabel => 'Flagged message';

  @override
  String get socialContextAfterLabel => 'Later messages';

  @override
  String get socialContextDirectionInbound => 'Received';

  @override
  String get socialContextDirectionOutbound => 'Sent';

  @override
  String socialAlertSentToContact(String contact) {
    return 'Sent to $contact';
  }

  @override
  String socialAlertChatWithContact(String contact) {
    return 'Chat with $contact';
  }

  @override
  String get socialContextDirectionUnknown => 'Sender not confirmed';

  @override
  String get chatNameUncertainTitle => 'Chat name not certain';

  @override
  String get chatNameUncertainBody =>
      'We couldn\'t tell for sure which chat this message came from. If the message worries you, talk with your child and look at their phone together.';

  @override
  String get chatNameUncertainButton => 'Got it';

  @override
  String deleteChildButton(String child) {
    return 'Remove $child from OSRA';
  }

  @override
  String deleteChildTitle(String child) {
    return 'Remove $child?';
  }

  @override
  String deleteChildBody(String child) {
    return 'This permanently deletes $child\'s rules, alerts, activity and location history, and unpairs their phones. Those phones will no longer be protected. This can\'t be undone.';
  }

  @override
  String get deleteChildConfirm => 'Remove permanently';

  @override
  String get deleteChildWrongProof =>
      'That password or code is not right. Nothing was removed.';

  @override
  String get deleteChildRateLimited =>
      'Too many attempts. Wait a few minutes and try again. Nothing was removed.';

  @override
  String deleteChildFailed(String child) {
    return 'We couldn\'t confirm whether $child was removed. Check your family list before trying again.';
  }

  @override
  String deleteChildDone(String child) {
    return '$child was removed. Their phones are no longer protected.';
  }

  @override
  String get alertCategoryChildDeleted => 'Child removed';

  @override
  String alertTitleChildDeleted(String child) {
    return '$child was removed';
  }

  @override
  String alertBodyChildDeleted(String who, String child) {
    return '$who removed $child from your family on OSRA. $child\'s data was deleted and their phones are no longer protected. If this was a mistake, $who can add $child again and pair their phones.';
  }

  @override
  String alertBodyChildDeletedNoName(String who) {
    return '$who removed a child from your family on OSRA. The child\'s data was deleted, and their devices are no longer protected. Your family list shows who is still there. If this was a mistake, $who can add the child again and pair their devices.';
  }

  @override
  String get alertTitleLocationDisabled => 'Location turned off';

  @override
  String get alertBodyLocationDisabled =>
      'Location services were turned off on this device. Other apps are blocked until location is turned back on.';

  @override
  String get alertTitleLocationRestored => 'Location turned back on';

  @override
  String get alertBodyLocationRestored =>
      'Location is back on for this device. Normal use has resumed.';

  @override
  String get alertTitleAccessibilityRestored => 'Accessibility turned back on';

  @override
  String get alertBodyAccessibilityRestored =>
      'Accessibility is back on for this device. Protection has resumed.';

  @override
  String commandRefusedLocationServicesDisabled(String command, String device) {
    return '$command couldn\'t run because Location is turned off on $device. Turn Location on in the device\'s settings and try again.';
  }

  @override
  String get homeAddPhoneTitle => 'Add your phone number';

  @override
  String get homeAddPhoneBody =>
      'Add a verified phone number so your child can reach you when they tap Call a parent.';

  @override
  String get alertMarkReviewed => 'Mark as reviewed';

  @override
  String get alertMarkAllReviewed => 'Mark all as reviewed';

  @override
  String get alertReviewed => 'Reviewed';

  @override
  String durationMinutes(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes minutes',
      one: '1 minute',
    );
    return '$_temp0';
  }

  @override
  String durationHours(int hours) {
    String _temp0 = intl.Intl.pluralLogic(
      hours,
      locale: localeName,
      other: '$hours hours',
      one: '1 hour',
    );
    return '$_temp0';
  }

  @override
  String durationHoursMinutes(int hours, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      hours,
      locale: localeName,
      other: '$hours hours',
      one: '1 hour',
    );
    String _temp1 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes minutes',
      one: '1 minute',
    );
    return '$_temp0 and $_temp1';
  }

  @override
  String dailyLimitDuration(String duration) {
    return 'Daily limit: $duration';
  }

  @override
  String weekendLimitDuration(String duration) {
    return 'Weekend limit: $duration';
  }

  @override
  String screenTimeTodayBadge(String day, String limitName, String duration) {
    return 'Today ($day): $limitName limit, $duration';
  }

  @override
  String screenTimeDaysRange(String firstDay, String lastDay) {
    return '$firstDay–$lastDay';
  }

  @override
  String screenTimeNotTodayNote(String days, String otherLimit) {
    return 'This limit applies $days. Today uses the $otherLimit limit.';
  }

  @override
  String get screenTimeAlsoChangeToday => 'Change today\'s limit too';

  @override
  String screenTimeTodayChanged(String duration) {
    return 'Today\'s limit is now $duration.';
  }

  @override
  String get screenTimeTodayChip => 'Today';

  @override
  String get screenTimeLimitDaily => 'Daily';

  @override
  String get screenTimeLimitWeekend => 'Weekend';

  @override
  String alertBodySearchFlagged(String engine) {
    return 'A concerning search was made on $engine.';
  }

  @override
  String get alertBodySearchFlaggedInApp =>
      'A concerning search was made inside an app.';

  @override
  String get alertBodySearchFlaggedGoogleApp =>
      'A concerning search was made in the Google app.';

  @override
  String get alertBodySearchFlaggedBrowser =>
      'A concerning search was made in the browser.';

  @override
  String get searchSourceGoogleApp => 'Google app';

  @override
  String get searchSourceInApp => 'In-app search';

  @override
  String get searchSourceBrowser => 'Browser';

  @override
  String get searchAlertSearchedLabel => 'Searched';

  @override
  String searchAlertMoreSearches(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count more searches in this window',
      one: '1 more search in this window',
    );
    return '$_temp0';
  }

  @override
  String get searchAlertWordsUnavailable =>
      'The search words are no longer available.';

  @override
  String scheduleOverlapSchool(String days) {
    return 'This overlaps with School hours on $days. Change one of them.';
  }

  @override
  String get weekdayAllDays => 'all days';

  @override
  String get notifyLevelsTitle => 'Notifications';

  @override
  String get notifyLevelsRowLabel => 'Alert notifications';

  @override
  String get notifyLevelsIntro =>
      'Choose how this phone tells you about each kind of alert. Every alert is still saved in Alerts, whatever you choose.';

  @override
  String get notifyLevelsGroupSafety => 'Safety';

  @override
  String get notifyLevelsGroupActivity => 'Activity';

  @override
  String get notifyLevelAlert => 'Sound';

  @override
  String get notifyLevelQuiet => 'Silent';

  @override
  String get notifyLevelAlertHint => 'With sound, on the lock screen';

  @override
  String get notifyLevelQuietHint => 'No sound; still in your notifications';

  @override
  String get notifyLevelAppOnlyHint => 'No notification. Shown in Alerts only';

  @override
  String get notifyLevelLocked => 'Always on, for your child\'s safety';

  @override
  String notifyLevelsOffConfirmTitle(String category) {
    return 'Turn off notifications for $category?';
  }

  @override
  String get notifyLevelsOffConfirmBody =>
      'You won\'t get a notification for these alerts. They will still appear in Alerts.';

  @override
  String get notifyLevelsOffConfirm => 'Turn off';

  @override
  String get notifyLevelsLoadFailed =>
      'Couldn\'t load notification settings. Check your connection and try again.';

  @override
  String get notifyLevelsSummaryDefault => 'All on';

  @override
  String get notifyLevelsSummaryCustom => 'Custom';

  @override
  String notifyLevelsQuietConfirmTitle(String category) {
    return 'Make $category silent?';
  }

  @override
  String get notifyLevelsQuietConfirmBody =>
      'These alerts will arrive with no sound, so you may not notice them straight away. They will still appear in Alerts.';

  @override
  String get notifyLevelsQuietConfirm => 'Make silent';

  @override
  String get notifyLevelsFamilyMuted =>
      'Push notifications are off for the whole family in Digest preferences. Only SOS and protection alerts reach this phone until they are turned back on.';

  @override
  String get notifyLevelsNoAlertAccess =>
      'Your role in this family does not include alerts, so this phone gets no alert notifications. The family owner can change this.';

  @override
  String get alertTitleAgentUpdated => 'OSRA Kids was updated on a phone';

  @override
  String get alertTitleDeviceSilent => 'A device stopped reporting';

  @override
  String get alertTitleProtectionOff => 'OSRA\'s protection was turned off';

  @override
  String get alertTitleAdminRemoved => 'Uninstall protection was turned off';

  @override
  String get alertTitleRemovalAttempt => 'Someone tried to remove protection';

  @override
  String get alertTitlePinLocked => 'Too many wrong parent PIN tries';

  @override
  String get alertTitleFilterOff => 'The web filter was disconnected';

  @override
  String get alertTitleFilterBypassed => 'The web filter was bypassed';

  @override
  String get alertTitleOverlayRevoked =>
      'The block screen permission was removed';

  @override
  String alertBodyDeviceRestarted(String model) {
    return '$model restarted.';
  }

  @override
  String get alertBodyWebThreat =>
      'This device tried to connect to a blocked site, and OSRA stopped it. This can happen in the background, even if nobody opened the page.';

  @override
  String alertBodyWebThreatNamed(String site) {
    return 'This device tried to connect to $site, and OSRA stopped it. This can happen in the background, even if nobody opened the page.';
  }

  @override
  String get alertBodyAppBlocked => 'Your child tried to open a blocked app.';

  @override
  String get alertBodyScreenTimeExceeded =>
      'Your child reached their screen-time limit.';

  @override
  String get alertBodyGeofenceGeneric =>
      'Your child\'s location changed around a saved place.';

  @override
  String get alertBodySos =>
      'Your child sent an SOS alert. Open OSRA to check on them.';

  @override
  String get alertBodyAiConcern =>
      'Concerning content was detected. Open OSRA to review it.';

  @override
  String get alertBodyCyberbullying =>
      'Possible cyberbullying was detected. Open OSRA to review it.';

  @override
  String get alertBodySelfHarm =>
      'Possible self-harm risk was detected. Open OSRA to review it.';

  @override
  String get alertBodyGrooming =>
      'Possible grooming was detected. Open OSRA to review it.';

  @override
  String get alertBodyTamper =>
      'OSRA\'s protection needs attention. Open OSRA to review what happened.';

  @override
  String get alertBodyAgentUpdated => 'OSRA Kids was updated on a phone.';

  @override
  String alertBodyAgentUpdatedVersioned(String build) {
    return 'OSRA Kids was updated to build $build on a phone.';
  }

  @override
  String alertBodyDeviceReplaced(String newModel) {
    return '$newModel was connected to OSRA again, and its older entry was removed. If you didn\'t do this, check your child\'s devices.';
  }

  @override
  String get alertBodyVpnDetected =>
      'A VPN that may bypass OSRA\'s protection was detected.';

  @override
  String alertBodyAppFirstUsed(String app, String child) {
    return '$app was opened for the first time on $child\'s phone.';
  }

  @override
  String get alertBodyAppFirstUsedNoName =>
      'A new app was opened for the first time on your child\'s phone.';

  @override
  String alertBodyAppInstalled(String app, String child) {
    return '$app was installed on $child\'s phone.';
  }

  @override
  String get alertBodyInstallNoName =>
      'A new app was installed on your child\'s phone.';

  @override
  String get alertBodyUnknownContact =>
      'Your child was contacted by an unknown person.';

  @override
  String get alertBodyRingGeneric => 'There is an update about a phone ring.';

  @override
  String get alertBodyGeneric => 'Open OSRA to review this alert.';

  @override
  String get alertOnlyInEnglish =>
      'This alert isn\'t in your language yet, so you see it in English. An update of the OSRA app may change that.';

  @override
  String alertBodyDeviceSilent(String model, int minutes) {
    return '$model has not reported for $minutes minutes.';
  }

  @override
  String alertBodyGeofenceEnter(String label) {
    return 'Your child entered $label.';
  }

  @override
  String alertBodyGeofenceExit(String label) {
    return 'Your child left $label.';
  }

  @override
  String alertCrossingWasAt(String time) {
    return 'This was at $time.';
  }

  @override
  String alertCrossingWasOn(String date, String time) {
    return 'This was on $date at $time.';
  }

  @override
  String alertBodySocialConcern(String app) {
    return 'A safety concern was detected in $app.';
  }

  @override
  String get alertBodyYouTubeFlagged => 'A flagged YouTube video was watched.';

  @override
  String get phoneWhatsAppIntro =>
      'We\'ll send a 6-digit code to this number on WhatsApp.';

  @override
  String phoneWhatsAppCodeSent(String masked) {
    return 'We sent a 6-digit code on WhatsApp to the number ending in $masked.';
  }

  @override
  String phoneResendIn(int seconds) {
    return 'Send a new code in ${seconds}s';
  }

  @override
  String get phoneWhatsAppFallback => 'Can\'t get it? Try again later.';

  @override
  String get whatsappLoginTitle => 'Enter the code from WhatsApp';

  @override
  String whatsappLoginBody(String masked) {
    return 'We sent a 6-digit code on WhatsApp to the phone ending in $masked. It expires in 5 minutes.';
  }

  @override
  String get whatsappSectionTitle => 'WhatsApp codes';

  @override
  String get whatsappSectionBody =>
      'Get a 6-digit sign-in code on WhatsApp. If you also set up an authenticator app, OSRA asks for its code instead.';

  @override
  String get whatsappStatusOn => 'WhatsApp codes are on';

  @override
  String get whatsappStatusOff => 'WhatsApp codes are off';

  @override
  String get whatsappTurnOnButton => 'Turn on WhatsApp codes';

  @override
  String get whatsappTurnOffButton => 'Turn off WhatsApp codes';

  @override
  String get whatsappErrCountry =>
      'WhatsApp codes aren\'t available for numbers in that country yet.';

  @override
  String get whatsappErrUnavailable =>
      'We can\'t send WhatsApp codes right now. Try again in a few minutes.';

  @override
  String get whatsappErrDisabled => 'WhatsApp codes are switched off for now.';

  @override
  String get whatsappErrDeliveryFailed =>
      'We couldn\'t send a WhatsApp code to that number. Check it and try again.';

  @override
  String get whatsappErrWrongCode =>
      'That code isn\'t right. Check WhatsApp and try again.';

  @override
  String get alertCategoryUpdateDeclined => 'OSRA Kids update';

  @override
  String get alertTitleUpdateDeclined => 'OSRA Kids update not installed';

  @override
  String get alertTitleUpdateOverdue => 'OSRA Kids is on an old version';

  @override
  String alertBodyUpdateDeclined(String childName) {
    return '$childName didn\'t install the OSRA Kids update. Their phone stays on the old version until it\'s installed.';
  }

  @override
  String alertBodyUpdateOverdue(String childName) {
    return '$childName\'s phone is on an old OSRA Kids version. The old version keeps protecting meanwhile.';
  }

  @override
  String alertTitleUpdateBlocked(String child) {
    return 'OSRA Kids update needed on $child\'s phone';
  }

  @override
  String get alertTitleUpdateBlockedGeneric =>
      'OSRA Kids update needed on your child\'s phone';

  @override
  String get alertBodyUpdateBlocked =>
      'The phone could not update OSRA Kids automatically. Open OSRA Kids on that phone and follow the update instructions.';

  @override
  String alertBodyUpdateBlockedVersioned(String build) {
    return 'The phone couldn\'t install OSRA Kids build $build on its own. Open OSRA Kids on that phone and tap Continue to install.';
  }

  @override
  String get alertBodyUpdateNotificationsBlocked =>
      'Notifications for OSRA Kids are off on that phone. Open OSRA Kids there to continue the update.';

  @override
  String alertBodyUpdateNotificationsBlockedVersioned(String build) {
    return 'Notifications for OSRA Kids are off on that phone, so build $build is waiting. Open OSRA Kids there and tap Continue to install.';
  }

  @override
  String get alertBodyUpdateVerificationRefused =>
      'Android blocked the OSRA Kids update during verification. Open OSRA Kids on that phone to check the update.';

  @override
  String get playProtectPairingCardTitle => 'If Google Play Protect asks';

  @override
  String get playProtectPairingCardBody =>
      'Google checks apps installed outside the Play Store. OSRA Kids is safe; tap Install anyway during install or updates.';

  @override
  String playProtectUpdateWaitingTitle(String childName) {
    return 'An update needs one tap on $childName\'s phone';
  }

  @override
  String get playProtectUpdateGuideBody =>
      'Google checks apps installed outside the Play Store. OSRA Kids is safe; tap Install anyway.';

  @override
  String playProtectCurrentVersion(String version) {
    return 'On phone: #$version';
  }

  @override
  String playProtectReadyVersion(String version) {
    return 'Ready: #$version';
  }

  @override
  String get playProtectStepScan => 'Google Play Protect scans the update';

  @override
  String get playProtectStepInstallAnyway => 'Tap Install anyway';

  @override
  String get playProtectStepDone => 'Update finishes automatically';

  @override
  String get playProtectAnimScan => 'Play Protect scan';

  @override
  String get playProtectAnimInstallAnyway => 'Install anyway';

  @override
  String get playProtectAnimDone => 'Updated';

  @override
  String get alertTitleUnlockedByParentPin => 'Unlocked with the parent PIN';

  @override
  String alertBodyUnlockedByParentPin(String device) {
    return '$device was unlocked with the parent PIN. If no parent did this, change the PIN.';
  }

  @override
  String get alertTitleParentPinSet => 'A parent PIN was set';

  @override
  String alertBodyParentPinSet(String childName) {
    return 'A parent PIN was set in OSRA Kids on $childName\'s phone. If no parent did this, change the PIN.';
  }

  @override
  String get alertTitleUnpairedByParentPin => 'Phone disconnected';

  @override
  String alertBodyUnpairedByParentPin(String childName) {
    return '$childName\'s phone was disconnected. Lock, Ring and alerts won\'t reach it until you connect it again.';
  }

  @override
  String socialAppSecondCopy(String app) {
    return '$app (second copy)';
  }

  @override
  String get setupRoutineTitle => 'Daily routine';

  @override
  String setupRoutineBody(String child) {
    return 'Choose what applies to $child. You can change these any time.';
  }

  @override
  String get setupRoutineDailyLimit => 'Daily screen time';

  @override
  String get setupRoutineSkip => 'Skip for now';

  @override
  String setupRoutineCardTitle(String child) {
    return 'Set up $child\'s routine';
  }

  @override
  String get setupRoutineCardBody =>
      'No screen time limit, bedtime or school hours yet.';

  @override
  String get setupRoutineCardAction => 'Set up';

  @override
  String get consentDeclaredByParent => 'Declared by parent';

  @override
  String get screenTimeOpenDesc => 'Limits, extra time and today\'s use';

  @override
  String get stAddTimeHeader => 'Add time · today only';

  @override
  String get stEveryWeekHeader => 'Every week';

  @override
  String stHoursMinutes(String hours, String minutes) {
    return '$hours $minutes';
  }

  @override
  String get stIphoneNotYet =>
      'Not yet available on iPhone: time used and daily limits work on Android phones only.';

  @override
  String stLeftToday(String left) {
    return '$left left today';
  }

  @override
  String stLess(String label) {
    return 'Less time on $label';
  }

  @override
  String get stLoadFailed => 'Couldn\'t load screen time.';

  @override
  String stMore(String label) {
    return 'More time on $label';
  }

  @override
  String get stNeverCounted => 'Never counted';

  @override
  String stNeverCountedCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count apps are always allowed',
      one: '1 app is always allowed',
    );
    return '$_temp0';
  }

  @override
  String get stNeverCountedNone => 'No apps are always allowed yet';

  @override
  String get stNoLimit => 'No limit';

  @override
  String get stNoLimitSet => 'No daily limit is set';

  @override
  String get stNoUseYet => 'No app use reported yet today';

  @override
  String stOverLimit(String over) {
    return '$over over today\'s limit';
  }

  @override
  String get stRestOfTodayHint => 'Bedtime and blocked apps still apply.';

  @override
  String get stRestOfTodayHold => 'Removing the limit for the rest of today';

  @override
  String get stRestOfTodayLabel =>
      'Remove the screen time limit for the rest of today';

  @override
  String get stSameAsSchoolDays => 'Same as school days';

  @override
  String get stSaveFailed => 'Couldn\'t save the limit.';

  @override
  String get stSaved => 'Saved. The phone picks it up when it next checks in.';

  @override
  String get stSchoolDays => 'School days';

  @override
  String stUsedOf(String used, String limit) {
    return '$used used of $limit';
  }

  @override
  String stUsedToday(String used) {
    return '$used used today';
  }

  @override
  String get stView => 'View';

  @override
  String get stWeekend => 'Weekend';

  @override
  String get stWhereTimeWent => 'Where today\'s time went';

  @override
  String get aboutDeviceMenu => 'About this device';

  @override
  String get aboutDeviceRowApp => 'OSRA app';

  @override
  String get aboutDeviceRowVersion => 'Version';

  @override
  String get aboutDeviceRowEdition => 'Edition';

  @override
  String get aboutDeviceEditionFull => 'Full';

  @override
  String get aboutDeviceEditionStore => 'Store';

  @override
  String get aboutDeviceRowSystem => 'System';

  @override
  String aboutDeviceAppUpdated(String date) {
    return 'App updated $date';
  }

  @override
  String get aboutDeviceNotReported =>
      'Not reported yet. It shows after this device next connects.';

  @override
  String get aboutDeviceAppKids => 'OSRA Kids';

  @override
  String get alertTitleNotificationsOff => 'OSRA Kids notifications are off';

  @override
  String get alertBodyNotificationsOff =>
      'OSRA Kids can\'t show its notice on your child\'s phone, because its notifications are off. On that phone, open OSRA Kids and turn them on.';

  @override
  String get alertTitlePreciseLocationOff =>
      'Precise location was switched off';

  @override
  String alertBodyPreciseLocationOff(String childName) {
    return '$childName\'s phone now shares only a rough location. You may not get alerts when $childName arrives or leaves. On that phone, turn on precise location for OSRA Kids.';
  }

  @override
  String get alertTitleBatteryExemptionLost =>
      'Battery setting needs attention';

  @override
  String get alertBodyBatteryExemptionLost =>
      'This phone is not letting OSRA Kids run in the background, so protection may stop. On the phone, open OSRA Kids and set battery to \"No restrictions\".';

  @override
  String get alertBodyBatteryExemptionLostSteps =>
      'OSRA Kids can\'t keep running in the background on this phone, so protection may stop. On the phone, open OSRA Kids, tap Finish setup and enter your parent PIN. The app shows you the steps.';

  @override
  String get alertTitleBatterySettingOpened =>
      'OSRA\'s battery setting was opened';

  @override
  String get alertBodyBatterySettingOpened =>
      'The parent PIN was used on your child\'s device to change OSRA\'s battery setting. Device admin, which protects OSRA from being removed, is off until the last step is done. If you or another parent didn\'t do this, check the device.';

  @override
  String get alertBodyBatterySettingOpenedAdminOn =>
      'The parent PIN was used on your child\'s device to change OSRA\'s battery setting. Device admin is on again. If you or another parent didn\'t do this, check the device.';

  @override
  String get alertTitlePermissionMissing => 'A permission is missing';

  @override
  String alertBodyPermissionMissing(String childName, String steps) {
    return 'OSRA needs this on $childName\'s phone: $steps. Open OSRA Kids on that phone to allow it.';
  }

  @override
  String get alertTitlePhoneBlockedScreen => 'The phone blocked an OSRA screen';

  @override
  String get alertBodyPhoneBlockedScreen =>
      'Your child\'s phone stopped an OSRA screen from opening, so OSRA covered the screen in another way. On that phone, open the settings for OSRA Kids and allow \"Display pop-up windows while running in the background\".';

  @override
  String get alertTitleDeviceReplaced => 'A device was connected again';

  @override
  String get alertTitleComputerPartNotStarted =>
      'Part of OSRA couldn\'t start on the computer';

  @override
  String get alertBodyComputerPartNotStarted =>
      'Part of OSRA could not start on the computer. If a lock or limit is active and this continues, OSRA will lock the computer to keep it protected.';

  @override
  String get alertTitleComputerLocked => 'OSRA locked the computer';

  @override
  String get alertBodyComputerLocked =>
      'Part of OSRA stopped running on the computer while a lock or limit was active, so OSRA locked the computer. This can happen by itself or if someone closed it.';

  @override
  String get alertTitleRestrictionNotSaved =>
      'A lock or limit couldn\'t be saved on the computer';

  @override
  String get alertBodyRestrictionNotSaved =>
      'OSRA could not save the current lock or limit on the computer. It is still applied, and OSRA keeps trying to save it.';

  @override
  String get changePasswordMenu => 'Change password';

  @override
  String get cpIntro =>
      'Changing your password signs you out on every other device. This phone stays signed in.';

  @override
  String get cpCurrent => 'Current password';

  @override
  String get cpNew => 'New password';

  @override
  String get cpNewHint => 'Use at least 12 characters.';

  @override
  String get cpConfirm => 'Type the new password again';

  @override
  String get cpCode => 'Authenticator code or recovery code';

  @override
  String get cpCodeHint =>
      'Two-step verification is on, so a code is needed too.';

  @override
  String get cpBusy => 'Changing…';

  @override
  String get cpMismatch => 'The two new passwords don\'t match.';

  @override
  String get cpWrongCurrent => 'Your current password isn\'t right.';

  @override
  String get cpCodeNeeded =>
      'Enter a current code from your authenticator app, or an unused recovery code.';

  @override
  String get cpSame =>
      'Choose a password that\'s different from your current one.';

  @override
  String get cpRateLimited =>
      'Too many tries. Wait a few minutes, then try again.';

  @override
  String get cpFailed =>
      'Your password wasn\'t changed. Check your connection and try again.';

  @override
  String get cpDone => 'Password changed. Your other devices are signed out.';

  @override
  String get cpRecoveryCodeNeeded =>
      'Your sign-in codes are sent to your phone number, and none is sent for a password change. Enter one of your recovery codes. If you have none left, open Two-step verification and create new recovery codes first.';

  @override
  String get coachSectionHeading => 'How to talk about this';

  @override
  String get helpEmergencyUnknown => 'call your country\'s emergency number';

  @override
  String helpEmergencyWithNumber(String dial) {
    return 'call emergency services on $dial';
  }

  @override
  String get helpCrisisUnknown => 'call the crisis line in your country';

  @override
  String helpCrisisWithNumber(String dial) {
    return 'call the crisis line on $dial';
  }

  @override
  String get helpChildProtectionUnknown =>
      'contact your country\'s child-protection service';

  @override
  String helpChildProtectionWithNumber(String dial) {
    return 'call the child-protection line on $dial';
  }

  @override
  String get helpStepQaCrisis => 'and choose option 4';

  @override
  String get helpHoursOpen24h => '(open 24 hours)';

  @override
  String get helpHoursAeCrisis =>
      '(open daily 08:00–20:00; in Ramadan noon to midnight)';

  @override
  String get helpHoursSaChildProtection => '(open daily 07:00–23:00)';

  @override
  String get helpHoursSaCrisis => '(open 08:00–20:00; Saturdays 13:00–20:00)';

  @override
  String get helpHoursQaCrisis => '(open Saturday to Thursday 08:00–18:00)';

  @override
  String get helpHoursJoChildProtection =>
      '(open Sunday to Thursday 08:00–20:00, Friday and Saturday 09:00–17:00)';

  @override
  String get helpHoursGbChildProtection =>
      '(open Monday to Friday 10:00–16:00)';

  @override
  String get coachSelfHarmTitle => 'If your child may be hurting themselves';

  @override
  String coachSelfHarmBody(String crisis, String emergency) {
    return 'Take every sign seriously — mentions of self-harm are rarely \"just for attention\". Stay calm, choose a quiet moment, and ask directly: \"Are you thinking about hurting yourself?\" Asking openly does not plant the idea; it shows your child they can talk to you. Believe them, take their feelings seriously, and involve a mental-health professional as soon as possible. In a crisis, $crisis. If there is immediate danger, $emergency.';
  }

  @override
  String get coachSelfHarmTip1 => 'Stay calm and pick a quiet, private moment.';

  @override
  String get coachSelfHarmTip2 =>
      'Ask directly — open questions invite honesty.';

  @override
  String get coachSelfHarmTip3 =>
      'Listen without judging or minimizing their feelings.';

  @override
  String coachSelfHarmTip4(String emergency) {
    return 'If there is immediate danger, stay with them and $emergency.';
  }

  @override
  String get coachSelfHarmTip5 =>
      'Follow up with a counselor or doctor within days, not weeks.';

  @override
  String get coachGroomingTitle => 'When an adult may be grooming your child';

  @override
  String coachGroomingBody(String childProtection, String emergency) {
    return 'Online groomers build trust slowly: compliments, gifts, \"jokes\", then secrets and moving the chat to private channels. Your child is a victim, not at fault — never blame them for the contact. Keep the evidence: take screenshots and do not delete the conversation. Report and block the account; if there were threats or sexual requests, $childProtection or contact the police. If there is immediate danger, $emergency.';
  }

  @override
  String get coachGroomingTip1 =>
      'Reassure your child: \"You are not in trouble — I am glad you told me.\"';

  @override
  String get coachGroomingTip2 =>
      'Save screenshots; do not delete chats or block before preserving evidence.';

  @override
  String get coachGroomingTip3 =>
      'Report the account to the platform and block it.';

  @override
  String get coachGroomingTip4 =>
      'Watch for secrecy, gifts, and requests to move to private apps.';

  @override
  String coachGroomingTip5(String childProtection, String emergency) {
    return 'If requests were sexual or threatening, $childProtection or contact the police. If there is immediate danger, $emergency.';
  }

  @override
  String get coachCyberbullyingTitle => 'If your child is being bullied online';

  @override
  String get coachCyberbullyingBody =>
      'Listen first. Confiscating the phone as a first response punishes the child and closes the conversation — the bullying is not their fault. Let them tell the whole story, write down what happened with dates and screenshots, then block and report the bully together. If classmates are involved, contact the school; persistent threats should go to the platform and, if serious, to the police.';

  @override
  String get coachCyberbullyingTip1 =>
      'Listen without interrupting; thank them for telling you.';

  @override
  String get coachCyberbullyingTip2 =>
      'Do not remove their device as the first step — it isolates them further.';

  @override
  String get coachCyberbullyingTip3 =>
      'Document everything: screenshots, dates, usernames.';

  @override
  String get coachCyberbullyingTip4 =>
      'Block and report the bully on the platform.';

  @override
  String get coachCyberbullyingTip5 =>
      'Involve the school when classmates are part of it.';

  @override
  String get coachCyberbullyingOutboundTitle =>
      'If your child sent a hurtful message';

  @override
  String get coachCyberbullyingOutboundBody =>
      'Start by asking, not accusing. A message can look worse out of context: it may be a joke between friends, a reply to being hurt first, or real unkindness. Read the chat together and let your child explain what happened before it. If the words were meant to hurt, say clearly that this is not OK, help them see how it felt for the other person, and agree how to put it right: an apology, deleting the message, or stepping back from the chat. Taking the phone away as the first step teaches hiding, not kindness.';

  @override
  String get coachCyberbullyingOutboundTip1 =>
      'Choose a calm, private moment; do not confront them in front of others.';

  @override
  String get coachCyberbullyingOutboundTip2 =>
      'Ask what happened before the message and listen to the whole story.';

  @override
  String get coachCyberbullyingOutboundTip3 =>
      'Name the behaviour, not the child: \"that message was hurtful\", not \"you are a bully\".';

  @override
  String get coachCyberbullyingOutboundTip4 =>
      'Help them put it right: apologise, delete it, or leave the group for a while.';

  @override
  String get coachCyberbullyingOutboundTip5 =>
      'If it keeps happening or classmates are involved, talk to the school.';

  @override
  String get coachCyberbullyingUnknownTitle =>
      'A hurtful message in your child\'s chat';

  @override
  String get coachCyberbullyingUnknownBody =>
      'OSRA could not confirm who wrote this message, so do not assume. Open the chat with your child and ask what happened. If your child received it, listen first and remind them it is not their fault; save screenshots, then block and report together. If your child wrote it, ask what led to it, say clearly that hurtful words are not OK, and help them put it right. Either way, stay calm: taking the phone away as the first step closes the conversation.';

  @override
  String get coachCyberbullyingUnknownTip1 =>
      'Look at the chat together before deciding anything.';

  @override
  String get coachCyberbullyingUnknownTip2 =>
      'Ask open questions: \"What was going on here?\"';

  @override
  String get coachCyberbullyingUnknownTip3 =>
      'If they received it: listen, save screenshots, then block and report.';

  @override
  String get coachCyberbullyingUnknownTip4 =>
      'If they sent it: name the behaviour, not the child, and help them put it right.';

  @override
  String get coachCyberbullyingUnknownTip5 =>
      'Involve the school when classmates are part of it.';

  @override
  String get coachSexualContentTitle => 'Talking about sexual content';

  @override
  String get coachSexualContentBody =>
      'Answer with age-appropriate honesty — children who get answers at home ask the internet less. Frame the issue as safety, not shame: their body, their privacy, and never sharing images of themselves. If they received something unwanted, stay calm and focus on who sent it and blocking it, not on punishing them for seeing it.';

  @override
  String get coachSexualContentTip1 =>
      'Use correct, calm words — shame silences children.';

  @override
  String get coachSexualContentTip2 =>
      'Explain that private images are never to be sent or requested.';

  @override
  String get coachSexualContentTip3 =>
      'Agree on a no-questions-asked rule for reporting weird messages.';

  @override
  String get coachSexualContentTip4 =>
      'Check privacy settings and block unknown contacts together.';

  @override
  String get coachViolenceTitle =>
      'If your child sees or shares violent content';

  @override
  String get coachViolenceBody =>
      'Stay curious, not angry. Ask what they saw and how it made them feel; repeated or excited consumption of violent content is a signal worth understanding, not just blocking. Explain the difference between fiction and real harm, set clear expectations, and talk to the school if it involves classmates or fights.';

  @override
  String get coachViolenceTip1 => 'Ask what they saw before reacting.';

  @override
  String get coachViolenceTip2 =>
      'Name the feelings — fear, excitement, curiosity.';

  @override
  String get coachViolenceTip3 =>
      'Set clear rules about sharing violent material.';

  @override
  String get coachViolenceTip4 =>
      'Loop in the school if other children are involved.';

  @override
  String get coachHateSpeechTitle => 'When your child encounters hate speech';

  @override
  String get coachHateSpeechBody =>
      'Treat slurs and hate memes as a teaching moment, whatever the target. Ask what they think the words mean and who they hurt, and explain your family\'s values in simple terms. Children often repeat what earns laughs online — praise them for questioning it, and re-check the communities they spend time in.';

  @override
  String get coachHateSpeechTip1 => 'Ask what the words mean to them first.';

  @override
  String get coachHateSpeechTip2 =>
      'Explain impact: real people are hurt by \"jokes\".';

  @override
  String get coachHateSpeechTip3 =>
      'State your family values plainly and consistently.';

  @override
  String get coachHateSpeechTip4 =>
      'Review the groups and channels they follow.';

  @override
  String get coachSocialConcernTitle => 'A worrying message — how to respond';

  @override
  String get coachSocialConcernBody =>
      'Start from curiosity, not accusation. Pick a calm moment, mention what you noticed without quoting it word for word, and ask open questions: \"How do you know this person?\" Regular, short check-ins work better than one big confrontation.';

  @override
  String get coachSocialConcernTip1 =>
      'Choose a calm moment, not the heat of the moment.';

  @override
  String get coachSocialConcernTip2 =>
      'Describe what you noticed, not verdicts about their friends.';

  @override
  String get coachSocialConcernTip3 =>
      'Ask open questions and let them finish.';

  @override
  String get coachSocialConcernTip4 =>
      'Keep checking in regularly — small talks beat big talks.';

  @override
  String get coachScreenTimeTitle => 'Agreeing on screen-time limits together';

  @override
  String get coachScreenTimeBody =>
      'Frame limits as collaboration, not punishment: limits protect sleep, homework, and family time — they are not a verdict on the apps your child loves. Agree on the rules together, write them down, and model them yourself. When the limit is hit, offer choices (\"homework first, then games?\") instead of abrupt shutdowns, and use bonus minutes as encouragement, not currency.';

  @override
  String get coachScreenTimeTip1 =>
      'Set limits with your child, not just for them.';

  @override
  String get coachScreenTimeTip2 =>
      'Explain the why: sleep, school, mood, family time.';

  @override
  String get coachScreenTimeTip3 =>
      'Warn before time is up — abrupt cuts breed conflict.';

  @override
  String get coachScreenTimeTip4 =>
      'Model healthy habits with your own screen use.';

  @override
  String get coachScreenTimeTip5 =>
      'Review the limits together every few weeks.';

  @override
  String get coachGamingChatTitle => 'Staying safe in gaming chats';

  @override
  String get coachGamingChatBody =>
      'Gaming is social — teammates become \"friends\" fast, and not all of them are children. Talk about the same rules as everywhere online: no personal details, no moving to private chats with strangers, and suspicion of anyone offering gifts or cheats. Play together sometimes; being a fellow player keeps the conversation open.';

  @override
  String get coachGamingChatTip1 => 'Ask who they play with and how they met.';

  @override
  String get coachGamingChatTip2 =>
      'Agree: no real name, address, school, or photos in chats.';

  @override
  String get coachGamingChatTip3 =>
      'Treat gift-offers and cheat-links as red flags.';

  @override
  String get coachGamingChatTip4 => 'Join a game with them now and then.';

  @override
  String get coachDefaultTitle => 'A calm first conversation';

  @override
  String get coachDefaultBody =>
      'Whatever the alert is about, the first conversation sets the tone. Stay calm, be honest that you are looking out for them, and ask open questions about how they feel and what happened. The goal is a child who tells you things — not a child who hides them better.';

  @override
  String get coachDefaultTip1 =>
      'Take a breath before you start — calm is contagious.';

  @override
  String get coachDefaultTip2 => 'Say why you care, not just what the rule is.';

  @override
  String get coachDefaultTip3 =>
      'Ask open questions: what happened, how do you feel.';

  @override
  String get coachDefaultTip4 => 'End with a plan you agree on together.';

  @override
  String languageAlwaysOn(String name) {
    return '$name is always on.';
  }

  @override
  String get p01PreviewChild1Name => 'Layla';

  @override
  String get p01PreviewChild1Initial => 'L';

  @override
  String get p01PreviewChild2Name => 'Omar';

  @override
  String get p01PreviewChild2Initial => 'O';

  @override
  String get p01PreviewChild3Name => 'Maya';

  @override
  String get p01PreviewChild3Initial => 'M';

  @override
  String get p01PreviewChild4Name => 'Zaid';

  @override
  String get p01PreviewChild4Initial => 'Z';

  @override
  String get notificationChannelAlertsName => 'OSRA alerts';

  @override
  String get notificationChannelAlertsDesc =>
      'Lock screen, screen time and safety alerts from your family';

  @override
  String get notificationChannelQuietName => 'OSRA silent alerts';

  @override
  String get notificationChannelQuietDesc =>
      'Alerts you chose to receive silently';

  @override
  String get privacyCopyEmailSubject => 'Data copy request';

  @override
  String get tzCityUtc => 'UTC';

  @override
  String get tzCityDubai => 'Dubai';

  @override
  String get tzCityRiyadh => 'Riyadh';

  @override
  String get tzCityKuwait => 'Kuwait';

  @override
  String get tzCityDoha => 'Doha';

  @override
  String get tzCityManama => 'Manama';

  @override
  String get tzCityMuscat => 'Muscat';

  @override
  String get tzCityAmman => 'Amman';

  @override
  String get tzCityCairo => 'Cairo';

  @override
  String get tzCityLondon => 'London';

  @override
  String get tzCityBerlin => 'Berlin';

  @override
  String get tzCityParis => 'Paris';

  @override
  String get tzCityIstanbul => 'Istanbul';

  @override
  String get tzCityKarachi => 'Karachi';

  @override
  String get tzCityMumbai => 'Mumbai';

  @override
  String get tzCityJakarta => 'Jakarta';

  @override
  String get tzCityKualaLumpur => 'Kuala Lumpur';

  @override
  String get tzCitySingapore => 'Singapore';

  @override
  String get tzCityTokyo => 'Tokyo';

  @override
  String get tzCityNewYork => 'New York';

  @override
  String get tzCityChicago => 'Chicago';

  @override
  String get tzCityLosAngeles => 'Los Angeles';

  @override
  String get tzCityBuenosAires => 'Buenos Aires';

  @override
  String socialAlertContentCountTitle(int count, String app) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Concerning content on $app',
      one: 'Concerning content on $app',
    );
    return '$_temp0';
  }

  @override
  String socialAlertMoreContentPush(int count, String child, String app) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'More concerning content for $child on $app ($count)',
      one: 'More concerning content for $child on $app',
    );
    return '$_temp0';
  }

  @override
  String socialAlertLatestContentAt(String time) {
    return 'Latest $time';
  }

  @override
  String get socialContextFlaggedContentLabel => 'Flagged content';

  @override
  String get alertCategoryHelplineVisit => 'Help and crisis services';

  @override
  String get alertTitleHelplineVisit =>
      'Connection to a help or crisis service';

  @override
  String alertBodyHelplineVisit(String service) {
    return 'This device tried to connect to $service. This can happen in the background, even if nobody opened the page. This service always stays open.';
  }

  @override
  String get alertBodyHelplineVisitNoName =>
      'This device tried to connect to a help or crisis service. This can happen in the background, even if nobody opened the page. This service always stays open.';

  @override
  String get usageArchiveTailLabel => 'Before time zone update';

  @override
  String get setupMonitoringInAppSearchOnNote =>
      'On for this profile. You can change this any time in Social monitoring.';

  @override
  String get setupMonitoringInAppSearchOffNote =>
      'Off for this profile. You can change this any time in Social monitoring.';

  @override
  String get setupMonitoringInAppSearchLoading => 'Checking current setting…';

  @override
  String get setupMonitoringInAppSearchLoadFailed =>
      'Could not load the current search setting.';

  @override
  String get planTitle => 'Family plan';

  @override
  String get planIntro =>
      'One plan covers every child and device in your family.';

  @override
  String get planActive => 'Your family plan is active.';

  @override
  String planRenewsOn(String date) {
    return 'Renews on $date';
  }

  @override
  String planEndsOn(String date) {
    return 'Ends on $date';
  }

  @override
  String get planAppStoreName => 'the App Store';

  @override
  String planGrace(String store) {
    return 'Your last payment didn’t go through. Update your payment method in $store soon, or OSRA will pause and stop protecting your children’s devices.';
  }

  @override
  String get planGraceCoParent =>
      'The last payment for your family plan didn’t go through. Ask the family owner to update the payment method soon, or OSRA will pause and stop protecting your children’s devices.';

  @override
  String planOnHold(String store) {
    return 'OSRA is paused because your payment didn’t go through. Your children’s devices are not protected. Update your payment method in $store to start again. The devices stay paired.';
  }

  @override
  String get planOnHoldCoParent =>
      'OSRA is paused because a payment didn’t go through. Your children’s devices are not protected. Ask the family owner to update the payment method. The devices stay paired.';

  @override
  String planPaused(String store) {
    return 'OSRA is paused because the subscription is paused in $store. Your children’s devices are not protected. Resume the subscription there to start again.';
  }

  @override
  String get planPausedCoParent =>
      'OSRA is paused because the subscription is paused. Your children’s devices are not protected. Ask the family owner to resume it.';

  @override
  String planPending(String store) {
    return 'Your payment is still being processed by $store. The plan starts when it goes through.';
  }

  @override
  String planEnding(String date) {
    return 'Your family plan ends on $date. After that, OSRA stops protecting your children’s devices.';
  }

  @override
  String get planEnded =>
      'Your family plan has ended. Your children’s devices are not protected.';

  @override
  String get planNone => 'Your family does not have a plan yet.';

  @override
  String get planUnknown =>
      'This version of the app can’t show your plan. Update the OSRA app.';

  @override
  String get planMonthly => 'Monthly';

  @override
  String get planYearly => 'Yearly';

  @override
  String planPricePerMonth(String price) {
    return '$price per month';
  }

  @override
  String planPricePerYear(String price) {
    return '$price per year';
  }

  @override
  String get planSubscribe => 'Subscribe';

  @override
  String get planResubscribe => 'Subscribe again';

  @override
  String planAutoRenewNote(String store) {
    return 'The subscription renews automatically until you cancel. You can cancel at any time in $store.';
  }

  @override
  String get planTermsLink => 'Terms of use';

  @override
  String get planPrivacyLink => 'Privacy policy';

  @override
  String get planRestore => 'Restore purchases';

  @override
  String get planRestoreNone => 'No purchase was found for this store account.';

  @override
  String planManage(String store) {
    return 'Manage in $store';
  }

  @override
  String get planUpdatePayment => 'Update payment';

  @override
  String planOtherStore(String store) {
    return 'This plan was bought in $store and is managed there.';
  }

  @override
  String get planOwnerOnly =>
      'Only the family owner can subscribe or change the plan.';

  @override
  String get planConfirmEmail =>
      'Confirm your email address first, then subscribe. You have not been charged.';

  @override
  String planStoreUnavailable(String store) {
    return 'We can’t reach $store right now. Try again later.';
  }

  @override
  String planPurchaseFailed(String store) {
    return 'That didn’t work. If you see a payment in $store, tap Restore purchases.';
  }

  @override
  String get planConfirming =>
      'Your payment went through and we are still confirming it. Do not pay again.';

  @override
  String get planCheckAgain => 'Check again';

  @override
  String get planOtherFamily =>
      'This purchase belongs to another family account.';

  @override
  String get planLoadFailed => 'Couldn’t load your plan.';

  @override
  String get commandResetPin => 'Reset PIN';

  @override
  String get statusUnconfirmed => 'Not confirmed by the device';

  @override
  String resetPinTitle(String device) {
    return 'Reset the PIN on $device';
  }

  @override
  String get resetPinIntro =>
      'Choose a new parent PIN for your child\'s phone. Your child will be told that the PIN was reset, but won\'t see it.';

  @override
  String get resetPinNew => 'New PIN';

  @override
  String get showPin => 'Show PIN';

  @override
  String get hidePin => 'Hide PIN';

  @override
  String get resetPinRepeat => 'Repeat the new PIN';

  @override
  String get resetPinRule => 'Use 4 to 8 digits.';

  @override
  String get resetPinWeak =>
      'This PIN is too easy to guess. Choose another one.';

  @override
  String get resetPinMismatch => 'The two PINs don\'t match.';

  @override
  String resetPinOpenIphone(String button) {
    return 'Open OSRA Kids on your child\'s iPhone, then tap \"$button\" here.';
  }

  @override
  String get resetPinProof => 'Confirm it\'s you';

  @override
  String get resetPinWrongProof =>
      'That password or code isn\'t right. The PIN wasn\'t changed.';

  @override
  String get resetPinWaiting => 'Sent. Waiting for your child\'s phone';

  @override
  String get resetPinWaitingDetail =>
      'The phone needs to be on and online. The request ends after 15 minutes.';

  @override
  String get resetPinChanged => 'PIN changed';

  @override
  String resetPinStillOpen(String name) {
    return '$name\'s phone was opened with the old PIN and may still be open. You can lock it now.';
  }

  @override
  String get resetPinLockNow => 'Lock now';

  @override
  String get resetPinNotDelivered => 'Not delivered';

  @override
  String get resetPinNotDeliveredDetail =>
      'Your child\'s phone didn\'t receive the new PIN in time. The old PIN still works.';

  @override
  String get resetPinUnconfirmed => 'Couldn\'t confirm whether the PIN changed';

  @override
  String get resetPinUnconfirmedDetail =>
      'Your child\'s phone received the request but didn\'t answer. Try the new PIN on it first. If it doesn\'t work, use the old one.';

  @override
  String get resetPinReplaced => 'Replaced by a newer reset';

  @override
  String get resetPinUnknown => 'Couldn\'t check what happened';

  @override
  String get resetPinCheckAgain => 'Check again';

  @override
  String get resetPinNotSupported => 'Not supported on this device yet';

  @override
  String get resetPinCannotCheck =>
      'Couldn\'t check your child\'s phone. Open OSRA Kids on it and try again.';

  @override
  String get resetPinNotPaired =>
      'Your child\'s phone is no longer connected. Pair it again first.';

  @override
  String waitAfterReset(String time) {
    return 'Two-step verification was reset on your account. To protect your family, you can do this after $time.';
  }

  @override
  String familyDeletionTitle(String time) {
    return 'Your family will be deleted on $time';
  }

  @override
  String get familyDeletionMine =>
      'Somebody with your password asked for this on the web. If you don\'t want it, cancel it here.';

  @override
  String get familyDeletionByOwner =>
      'The owner asked for this on the web. If it surprises you, talk to the owner or cancel it here.';

  @override
  String familyDeletionOwnerOnly(String email) {
    return 'The owner asked for this again on the web. This time only the owner can cancel. If you think the owner didn\'t ask for it, write to $email.';
  }

  @override
  String get familyDeletionCancel => 'Cancel the deletion';

  @override
  String get familyDeletionCancelled => 'The deletion is cancelled';

  @override
  String get familyDeletionCancelledMine =>
      'Nothing was deleted. If you didn\'t ask for it, somebody knows your password. Choose a new one now.';

  @override
  String get familyDeletionNothingDeleted => 'Nothing was deleted.';

  @override
  String get familyDeletionTooLate => 'This can\'t be cancelled any more';

  @override
  String get familyDeletionTooLateBody =>
      'The deletion has started or is already finished.';

  @override
  String get familyDeletionEnded => 'Deletion stopped';

  @override
  String get familyDeletionEndedBody =>
      'Nothing was deleted. If you still want to delete the family, ask for a new link.';

  @override
  String get familyDeletionEndedChanged =>
      'Your password or a way to sign in was changed, so we stopped it. Nothing was deleted. If you still want to delete the family, ask for a new link.';

  @override
  String get familyDeletionEndedUsed =>
      'Somebody used your account in the OSRA app, so we stopped it. Nothing was deleted. If you still want to delete the family, ask for a new link.';

  @override
  String get familyDeletionEndedFamily =>
      'Something in the family changed, so we stopped it. Nothing was deleted. If you still want to delete the family, ask for a new link.';

  @override
  String resetPinRecentChange(String time) {
    return 'Your password or sign-in codes changed recently. To protect your family, you can reset a PIN after $time.';
  }

  @override
  String resetPinLimit(String time) {
    return 'Too many PIN resets on this device. Try again after $time.';
  }

  @override
  String get commandRefusedPinNotChanged =>
      'The PIN on your child\'s phone wasn\'t changed. The current PIN still works.';

  @override
  String get commandRefusedPinExpired =>
      'The PIN wasn\'t changed. Check the date and time on your child\'s phone, then try again.';

  @override
  String get alertTitleDevicePinReset => 'PIN reset sent';

  @override
  String get alertTitleDevicePinResetRefused => 'PIN reset refused';

  @override
  String alertBodyDevicePinReset(String who, String device) {
    return '$who sent a new PIN to $device. The old PIN stops working when the phone receives it.';
  }

  @override
  String alertBodyDevicePinResetRefused(String who, String device) {
    return '$who tried to reset the PIN on $device. OSRA refused because the password or sign-in codes on that account changed in the last 24 hours.';
  }

  @override
  String get childNotAvailableYet =>
      'OSRA isn\'t available for this child yet.';

  @override
  String get childNoLongerAvailable =>
      'OSRA is no longer available for this child.';

  @override
  String rulesDaysValue(String days, String value) {
    return '$days: $value';
  }

  @override
  String rulesTimeRange(String start, String end) {
    return '$start to $end';
  }

  @override
  String rulesNameAndTime(String name, String time) {
    return '$name, $time';
  }

  @override
  String get rulesNoSchoolDays => 'No school days chosen';

  @override
  String rulesCategoriesBlocked(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count categories blocked',
      one: '1 category blocked',
      zero: 'No categories blocked',
    );
    return '$_temp0';
  }

  @override
  String get rulesSafeSearchOn => 'SafeSearch on';

  @override
  String get rulesSafeSearchOff => 'SafeSearch off';

  @override
  String rulesAppsBlocked(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count apps blocked',
      one: '1 app blocked',
    );
    return '$_temp0';
  }

  @override
  String rulesAppsLimited(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count apps with a time limit',
      one: '1 app with a time limit',
    );
    return '$_temp0';
  }

  @override
  String rulesAppsAlwaysAllowed(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count apps always allowed',
      one: '1 app always allowed',
    );
    return '$_temp0';
  }

  @override
  String get rulesAppsNone => 'No apps blocked or limited';

  @override
  String get rulesRoutinesNone => 'No routines yet';

  @override
  String rulesRoutinesMore(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count more',
      one: '1 more',
    );
    return '$_temp0';
  }

  @override
  String get alertsNeedsYou => 'Needs you';

  @override
  String get alertsNothingNeedsYou => 'Nothing needs you right now';

  @override
  String alertsCountAtLeast(String count) {
    return '$count+';
  }

  @override
  String alertsDayAndTime(String day, String time) {
    return '$day, $time';
  }

  @override
  String get alertReviewPending => 'Marking as reviewed…';

  @override
  String get alertReviewNewMessage =>
      'Another message was flagged. Review it to clear this alert.';

  @override
  String get alertReviewSeeMessage => 'See message';

  @override
  String get alertReviewUpdated =>
      'This alert was updated. Check it again before marking it as reviewed.';

  @override
  String get alertReviewNotAllowed =>
      'Your answer was saved. Ask your family owner to let you mark alerts as reviewed.';

  @override
  String get alertReviewOffline =>
      'Couldn\'t mark as reviewed. Check your connection and try again.';

  @override
  String get alertReviewRateLimited =>
      'Too many requests right now. Wait a little and try again.';

  @override
  String get alertReviewFailed => 'Couldn\'t mark as reviewed. Try again.';

  @override
  String get alertReviewFailedAnswerSaved =>
      'Your answer was saved. We couldn\'t mark this alert as reviewed. Try again.';

  @override
  String get noConnectionStaysSignedIn =>
      'This phone stays signed in. OSRA keeps trying to connect.';

  @override
  String get signOutFailed =>
      'Couldn\'t sign out. Check your connection and try again.';

  @override
  String get insightsTimeByAppTitle => 'Time by app and category';

  @override
  String insightsLatest(String item) {
    return 'Latest: $item';
  }

  @override
  String insightsItemWithKind(String item, String kind) {
    return '$item ($kind)';
  }

  @override
  String insightsMostUsed(String app, String time) {
    return 'Most used: $app, $time';
  }

  @override
  String insightsCallsAndTextsCount(String calls, String texts) {
    return '$calls, $texts';
  }

  @override
  String get insightsHistoryRowNote => 'Day by day, with the sites visited';

  @override
  String removeNamedItem(String name) {
    return 'Remove $name';
  }

  @override
  String insightsLastDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Last $count days',
      one: 'Last day',
    );
    return '$_temp0';
  }

  @override
  String get quotedMaskDate => '[date]';

  @override
  String get quotedMaskNumber => '[number]';

  @override
  String get quotedMaskPhone => '[phone number]';

  @override
  String get quotedMaskEmail => '[email address]';

  @override
  String pinOpenUntil(String time) {
    return 'Open until $time';
  }

  @override
  String get pinOpenUntilParentLocks => 'Open until a parent locks it again';

  @override
  String get pinOpenedWithPin => 'Opened with the parent PIN';

  @override
  String pinLockedAgainAt(String time) {
    return 'Locked again at $time';
  }

  @override
  String pinLockNotConfirmed(String time) {
    return 'Should be locked again since $time. Not confirmed yet.';
  }

  @override
  String get alertTitleComputerZone =>
      'The time zone on this computer was changed';

  @override
  String alertBodyComputerZone(String newZone, String oldZone) {
    return 'The computer now says $newZone. Bedtime and time limits still follow $oldZone. If you\'ve moved or are traveling, use the new time zone. If not, keep the old one.';
  }

  @override
  String alertTitleUpdateNotConfirmed(String computer) {
    return 'Update not confirmed on $computer';
  }

  @override
  String get alertTitleUpdateNotConfirmedGeneric => 'Update not confirmed';

  @override
  String alertBodyUpdateNotConfirmed(String computer) {
    return 'OSRA Kids is being updated on $computer and hasn\'t reported back yet. Until it does, Lock, the web filter and SOS may not work there. If this message stays, restart the computer.';
  }

  @override
  String computerZoneUse(String zone) {
    return 'Use $zone';
  }

  @override
  String computerZoneKeep(String zone) {
    return 'Keep $zone';
  }

  @override
  String computerZoneKept(String newZone, String oldZone) {
    return 'This computer\'s clock says $newZone. Bedtime and time limits follow $oldZone.';
  }

  @override
  String get alertTitlePinPaused => 'The parent PIN is paused on this computer';

  @override
  String get alertBodyPinPaused =>
      'OSRA Kids couldn\'t read its count of PIN tries. To be safe, the parent PIN works again in 1 hour. You can unlock the computer from your phone at any time.';

  @override
  String get authenticatorNeeded =>
      'For this step you need an authenticator app. Set it up once, then come back here.';

  @override
  String get resetPinAfterAuthenticator =>
      'You can reset a PIN 24 hours after you set up the authenticator app.';

  @override
  String get alertTitleAfterRestore => 'Please check your family\'s settings';

  @override
  String alertBodyAfterRestoreCheckSettings(String from, String to) {
    return 'We had to restore OSRA from a backup. Changes made between $from and $to may be missing. Please look at these once:';
  }

  @override
  String get alertAfterRestoreRules =>
      'Rules, time limits and blocked sites: is everything as you set it?';

  @override
  String get alertAfterRestoreNotifications =>
      'Notifications and message checks: are the right people and alerts switched on?';

  @override
  String get alertAfterRestoreBirthDates =>
      'Dates of birth: are they still right for each child?';

  @override
  String get alertAfterRestoreDevices =>
      'Devices: if you connected a device in that time, connect it again. Open your child\'s page and tap Pair a device.';

  @override
  String alertAfterRestoreTime(String time, String zone) {
    return '$time ($zone)';
  }

  @override
  String get alertAfterRestoreButton => 'Check settings';

  @override
  String deleteAccountStillBilled(String store) {
    return 'Deleting your account doesn’t cancel your subscription. Cancel it in $store first, or you’ll keep being charged.';
  }

  @override
  String trialSignupTitle(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: '$days days free',
      one: '1 day free',
    );
    return '$_temp0';
  }

  @override
  String get trialSignupStart =>
      'Your free days start when you confirm your email address. You don\'t need a payment method, and nothing is charged automatically. You can subscribe at any time.';

  @override
  String trialSignupPrice(String month, String year) {
    return 'After the free days, a subscription costs $month per month or $year per year.';
  }

  @override
  String trialSignupPriceLater(String store) {
    return 'Before you subscribe, $store shows you the price.';
  }

  @override
  String get trialSignupEnd =>
      'If you don\'t subscribe, OSRA pauses after the free days and stops protecting your children\'s devices.';

  @override
  String get trialActive => 'Your free trial is running.';

  @override
  String trialDaysLeft(int days, String date) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: '$days days left. The free trial ends on $date.',
      one: '1 day left. The free trial ends on $date.',
    );
    return '$_temp0';
  }

  @override
  String get trialNoCharge =>
      'Nothing is charged automatically. Without a subscription, OSRA pauses after the free trial and stops protecting your children\'s devices.';

  @override
  String trialLostDays(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other:
          'If you subscribe now, you pay today and lose the $days free days you have left.',
      one: 'If you subscribe now, you pay today and lose your last free day.',
    );
    return '$_temp0';
  }

  @override
  String trialEnding(String date) {
    return 'Your free trial ends on $date. Without a subscription, OSRA then stops protecting your children\'s devices.';
  }

  @override
  String get trialEnded =>
      'Your free trial has ended. OSRA needs a subscription to protect your children\'s devices.';

  @override
  String get pairNeedsPlan =>
      'To connect your first device, your family needs a subscription.';

  @override
  String planFinalPrice(String store) {
    return 'Before you pay, $store shows the final price with any tax.';
  }
}
