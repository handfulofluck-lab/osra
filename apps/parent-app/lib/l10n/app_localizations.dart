import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_ar.dart';
import 'app_localizations_en.dart';
import 'app_localizations_fr.dart';
import 'app_localizations_id.dart';
import 'app_localizations_ms.dart';
import 'app_localizations_tr.dart';
import 'app_localizations_ur.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
      : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
    delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
  ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('ar'),
    Locale('en'),
    Locale('fr'),
    Locale('id'),
    Locale('ms'),
    Locale('tr'),
    Locale('ur')
  ];

  /// No description provided for @appName.
  ///
  /// In en, this message translates to:
  /// **'OSRA'**
  String get appName;

  /// No description provided for @deleteAccountTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete account'**
  String get deleteAccountTitle;

  /// No description provided for @deleteAccountFamilyWarning.
  ///
  /// In en, this message translates to:
  /// **'This deletes your whole family: every child, every device and every other parent. It cannot be undone.'**
  String get deleteAccountFamilyWarning;

  /// No description provided for @deleteAccountSelfWarning.
  ///
  /// In en, this message translates to:
  /// **'This deletes your account and signs you out. The family and its children stay.'**
  String get deleteAccountSelfWarning;

  /// No description provided for @deleteAccountFamilyStopsTitle.
  ///
  /// In en, this message translates to:
  /// **'What is deleted'**
  String get deleteAccountFamilyStopsTitle;

  /// No description provided for @deleteAccountFamilyStopsData.
  ///
  /// In en, this message translates to:
  /// **'Every child\'s data: location history, app and web activity, and chat scans.'**
  String get deleteAccountFamilyStopsData;

  /// No description provided for @deleteAccountFamilyStopsDevices.
  ///
  /// In en, this message translates to:
  /// **'Every paired device is unlinked, and OSRA Kids stops monitoring.'**
  String get deleteAccountFamilyStopsDevices;

  /// No description provided for @deleteAccountFamilyStopsParents.
  ///
  /// In en, this message translates to:
  /// **'Every parent\'s account, including yours.'**
  String get deleteAccountFamilyStopsParents;

  /// No description provided for @deleteAccountSelfStopsTitle.
  ///
  /// In en, this message translates to:
  /// **'What is deleted'**
  String get deleteAccountSelfStopsTitle;

  /// No description provided for @deleteAccountSelfStopsAccount.
  ///
  /// In en, this message translates to:
  /// **'Your account and your sign-in. The family keeps working without you.'**
  String get deleteAccountSelfStopsAccount;

  /// No description provided for @deleteAccountSelfStopsFamilyKept.
  ///
  /// In en, this message translates to:
  /// **'The children stay monitored by the rest of the family.'**
  String get deleteAccountSelfStopsFamilyKept;

  /// No description provided for @deleteAccountTypeEmail.
  ///
  /// In en, this message translates to:
  /// **'Type your email to confirm: {email}'**
  String deleteAccountTypeEmail(String email);

  /// No description provided for @deleteAccountTypeHint.
  ///
  /// In en, this message translates to:
  /// **'Deletion has no undo.'**
  String get deleteAccountTypeHint;

  /// No description provided for @deleteAccountSubmit.
  ///
  /// In en, this message translates to:
  /// **'Delete account'**
  String get deleteAccountSubmit;

  /// No description provided for @deleteAccountBusy.
  ///
  /// In en, this message translates to:
  /// **'Deleting…'**
  String get deleteAccountBusy;

  /// No description provided for @deleteAccountPasswordRequired.
  ///
  /// In en, this message translates to:
  /// **'Enter your password. A code alone cannot delete an account.'**
  String get deleteAccountPasswordRequired;

  /// No description provided for @deleteAccountReauthFailed.
  ///
  /// In en, this message translates to:
  /// **'That password or code was not accepted. Nothing was deleted.'**
  String get deleteAccountReauthFailed;

  /// No description provided for @deleteAccountConsentHeld.
  ///
  /// In en, this message translates to:
  /// **'You hold consent records for a child in another family, so this account cannot be deleted yet.'**
  String get deleteAccountConsentHeld;

  /// No description provided for @deleteAccountOnlyOwner.
  ///
  /// In en, this message translates to:
  /// **'Only the family owner can delete the family.'**
  String get deleteAccountOnlyOwner;

  /// No description provided for @deleteAccountOwnerMustUseFamily.
  ///
  /// In en, this message translates to:
  /// **'This account owns the family, so use the family deletion instead.'**
  String get deleteAccountOwnerMustUseFamily;

  /// No description provided for @deleteAccountLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not load your family. Check your connection and try again.'**
  String get deleteAccountLoadFailed;

  /// No description provided for @deleteAccountFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t delete your account. Check your connection and try again.'**
  String get deleteAccountFailed;

  /// No description provided for @cancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get cancel;

  /// No description provided for @save.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get save;

  /// No description provided for @add.
  ///
  /// In en, this message translates to:
  /// **'Add'**
  String get add;

  /// No description provided for @continueLabel.
  ///
  /// In en, this message translates to:
  /// **'Continue'**
  String get continueLabel;

  /// No description provided for @close.
  ///
  /// In en, this message translates to:
  /// **'Close'**
  String get close;

  /// No description provided for @tryAgain.
  ///
  /// In en, this message translates to:
  /// **'Try again'**
  String get tryAgain;

  /// No description provided for @retry.
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get retry;

  /// No description provided for @dismiss.
  ///
  /// In en, this message translates to:
  /// **'Dismiss'**
  String get dismiss;

  /// No description provided for @system.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get system;

  /// No description provided for @light.
  ///
  /// In en, this message translates to:
  /// **'Light'**
  String get light;

  /// No description provided for @dark.
  ///
  /// In en, this message translates to:
  /// **'Dark'**
  String get dark;

  /// No description provided for @english.
  ///
  /// In en, this message translates to:
  /// **'English'**
  String get english;

  /// No description provided for @arabic.
  ///
  /// In en, this message translates to:
  /// **'العربية'**
  String get arabic;

  /// No description provided for @unknown.
  ///
  /// In en, this message translates to:
  /// **'Unknown'**
  String get unknown;

  /// No description provided for @never.
  ///
  /// In en, this message translates to:
  /// **'never'**
  String get never;

  /// No description provided for @timeUnknown.
  ///
  /// In en, this message translates to:
  /// **'time unknown'**
  String get timeUnknown;

  /// No description provided for @saving.
  ///
  /// In en, this message translates to:
  /// **'Saving…'**
  String get saving;

  /// No description provided for @minutesShort.
  ///
  /// In en, this message translates to:
  /// **'{minutes} min'**
  String minutesShort(int minutes);

  /// No description provided for @appTagline.
  ///
  /// In en, this message translates to:
  /// **'OSRA — parental control for your family'**
  String get appTagline;

  /// No description provided for @serverLabel.
  ///
  /// In en, this message translates to:
  /// **'Server'**
  String get serverLabel;

  /// No description provided for @serverHint.
  ///
  /// In en, this message translates to:
  /// **'http://host:port'**
  String get serverHint;

  /// No description provided for @serverShown.
  ///
  /// In en, this message translates to:
  /// **'Server: {url}'**
  String serverShown(String url);

  /// No description provided for @invalidServer.
  ///
  /// In en, this message translates to:
  /// **'Enter a valid server, e.g. http://192.168.1.5:3000'**
  String get invalidServer;

  /// No description provided for @emailLabel.
  ///
  /// In en, this message translates to:
  /// **'Email'**
  String get emailLabel;

  /// No description provided for @passwordLabel.
  ///
  /// In en, this message translates to:
  /// **'Password'**
  String get passwordLabel;

  /// No description provided for @accountPasswordLabel.
  ///
  /// In en, this message translates to:
  /// **'OSRA account password'**
  String get accountPasswordLabel;

  /// No description provided for @accountPasswordNotPin.
  ///
  /// In en, this message translates to:
  /// **'Not the parent PIN.'**
  String get accountPasswordNotPin;

  /// No description provided for @mfaLoginStepTitle.
  ///
  /// In en, this message translates to:
  /// **'Enter your 6-digit code'**
  String get mfaLoginStepTitle;

  /// No description provided for @mfaLoginStepBody.
  ///
  /// In en, this message translates to:
  /// **'Two-step verification is on for this account. Open your authenticator app and enter the code it shows for OSRA.'**
  String get mfaLoginStepBody;

  /// No description provided for @mfaLoginVerify.
  ///
  /// In en, this message translates to:
  /// **'Verify'**
  String get mfaLoginVerify;

  /// No description provided for @mfaLoginBack.
  ///
  /// In en, this message translates to:
  /// **'Use a different account'**
  String get mfaLoginBack;

  /// No description provided for @mfaLoginCodeWrong.
  ///
  /// In en, this message translates to:
  /// **'That code didn\'t work. Enter the newest code from your app.'**
  String get mfaLoginCodeWrong;

  /// No description provided for @signIn.
  ///
  /// In en, this message translates to:
  /// **'Sign in'**
  String get signIn;

  /// No description provided for @createAccount.
  ///
  /// In en, this message translates to:
  /// **'Create account'**
  String get createAccount;

  /// No description provided for @consentRequired.
  ///
  /// In en, this message translates to:
  /// **'To create an account, please tick this box.'**
  String get consentRequired;

  /// No description provided for @familyNameLabel.
  ///
  /// In en, this message translates to:
  /// **'Family name'**
  String get familyNameLabel;

  /// No description provided for @yourNameLabel.
  ///
  /// In en, this message translates to:
  /// **'Your name'**
  String get yourNameLabel;

  /// No description provided for @regionLabel.
  ///
  /// In en, this message translates to:
  /// **'Region'**
  String get regionLabel;

  /// No description provided for @regionUS.
  ///
  /// In en, this message translates to:
  /// **'United States'**
  String get regionUS;

  /// No description provided for @regionEU.
  ///
  /// In en, this message translates to:
  /// **'European Union'**
  String get regionEU;

  /// No description provided for @regionUK.
  ///
  /// In en, this message translates to:
  /// **'United Kingdom'**
  String get regionUK;

  /// No description provided for @regionOther.
  ///
  /// In en, this message translates to:
  /// **'Other'**
  String get regionOther;

  /// No description provided for @register.
  ///
  /// In en, this message translates to:
  /// **'Register'**
  String get register;

  /// No description provided for @registerFieldsHint.
  ///
  /// In en, this message translates to:
  /// **'Uses the email and password above. The password needs at least 12 characters.'**
  String get registerFieldsHint;

  /// No description provided for @registerPasswordTooShort.
  ///
  /// In en, this message translates to:
  /// **'The password is too short. Use at least 12 characters.'**
  String get registerPasswordTooShort;

  /// No description provided for @registerNamesRequired.
  ///
  /// In en, this message translates to:
  /// **'Enter your name and a family name.'**
  String get registerNamesRequired;

  /// No description provided for @registerEmailTaken.
  ///
  /// In en, this message translates to:
  /// **'An account with this email already exists. Sign in instead, or use another email.'**
  String get registerEmailTaken;

  /// No description provided for @authEmailInvalid.
  ///
  /// In en, this message translates to:
  /// **'Enter a valid email address.'**
  String get authEmailInvalid;

  /// No description provided for @authFieldsInvalid.
  ///
  /// In en, this message translates to:
  /// **'Some details were not accepted. Check the form and try again.'**
  String get authFieldsInvalid;

  /// No description provided for @familyMapTooltip.
  ///
  /// In en, this message translates to:
  /// **'Family map'**
  String get familyMapTooltip;

  /// No description provided for @alertsTooltip.
  ///
  /// In en, this message translates to:
  /// **'Alerts'**
  String get alertsTooltip;

  /// No description provided for @familyMembersMenu.
  ///
  /// In en, this message translates to:
  /// **'Family members'**
  String get familyMembersMenu;

  /// No description provided for @appearanceMenu.
  ///
  /// In en, this message translates to:
  /// **'Appearance'**
  String get appearanceMenu;

  /// No description provided for @digestPreferencesMenu.
  ///
  /// In en, this message translates to:
  /// **'Digest preferences'**
  String get digestPreferencesMenu;

  /// No description provided for @settingsTitle.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get settingsTitle;

  /// No description provided for @settingsGroupLanguage.
  ///
  /// In en, this message translates to:
  /// **'Language and appearance'**
  String get settingsGroupLanguage;

  /// No description provided for @settingsGroupSecurity.
  ///
  /// In en, this message translates to:
  /// **'Security'**
  String get settingsGroupSecurity;

  /// No description provided for @settingsGroupAccount.
  ///
  /// In en, this message translates to:
  /// **'Account'**
  String get settingsGroupAccount;

  /// No description provided for @settingsSignOut.
  ///
  /// In en, this message translates to:
  /// **'Sign out'**
  String get settingsSignOut;

  /// No description provided for @settingsSignOutAll.
  ///
  /// In en, this message translates to:
  /// **'Sign out of all devices'**
  String get settingsSignOutAll;

  /// No description provided for @settingsValueOn.
  ///
  /// In en, this message translates to:
  /// **'On'**
  String get settingsValueOn;

  /// No description provided for @settingsValueOff.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get settingsValueOff;

  /// No description provided for @settingsSignOutAllTitle.
  ///
  /// In en, this message translates to:
  /// **'Sign out of all devices?'**
  String get settingsSignOutAllTitle;

  /// No description provided for @settingsSignOutAllBody.
  ///
  /// In en, this message translates to:
  /// **'You will have to sign in again on every device that uses your account, including this one.'**
  String get settingsSignOutAllBody;

  /// No description provided for @settingsSignOutAllConfirm.
  ///
  /// In en, this message translates to:
  /// **'Sign out everywhere'**
  String get settingsSignOutAllConfirm;

  /// No description provided for @settingsSecurityCardTitle.
  ///
  /// In en, this message translates to:
  /// **'Finish securing your account'**
  String get settingsSecurityCardTitle;

  /// No description provided for @settingsSecurityCardLine.
  ///
  /// In en, this message translates to:
  /// **'Two-step verification is off'**
  String get settingsSecurityCardLine;

  /// No description provided for @settingsSecurityCardButton.
  ///
  /// In en, this message translates to:
  /// **'Turn on'**
  String get settingsSecurityCardButton;

  /// No description provided for @settingsTimeZone.
  ///
  /// In en, this message translates to:
  /// **'Time zone'**
  String get settingsTimeZone;

  /// No description provided for @signOutTooltip.
  ///
  /// In en, this message translates to:
  /// **'Sign out'**
  String get signOutTooltip;

  /// No description provided for @familyLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load your family. Check your connection and try again.'**
  String get familyLoadFailed;

  /// No description provided for @noChildrenYet.
  ///
  /// In en, this message translates to:
  /// **'No children yet — tap \"Add child\"'**
  String get noChildrenYet;

  /// No description provided for @addChild.
  ///
  /// In en, this message translates to:
  /// **'Add child'**
  String get addChild;

  /// No description provided for @statusOnline.
  ///
  /// In en, this message translates to:
  /// **'online'**
  String get statusOnline;

  /// No description provided for @statusOffline.
  ///
  /// In en, this message translates to:
  /// **'offline'**
  String get statusOffline;

  /// No description provided for @noLocationYet.
  ///
  /// In en, this message translates to:
  /// **'No location yet'**
  String get noLocationYet;

  /// Child dashboard: the latest location fix is inside a parent-named saved place.
  ///
  /// In en, this message translates to:
  /// **'At {place}'**
  String childLocationAtPlace(String place);

  /// Child dashboard: the latest location fix is close to a parent-named saved place.
  ///
  /// In en, this message translates to:
  /// **'Near {place}'**
  String childLocationNearPlace(String place);

  /// No description provided for @screenTime.
  ///
  /// In en, this message translates to:
  /// **'Screen time'**
  String get screenTime;

  /// No description provided for @screenTimeValue.
  ///
  /// In en, this message translates to:
  /// **'{minutes} / {limit, plural, =0{— min} other{{limit} min}}'**
  String screenTimeValue(int minutes, int limit);

  /// No description provided for @liveActivityToday.
  ///
  /// In en, this message translates to:
  /// **'{app} · {minutes}m today'**
  String liveActivityToday(String app, int minutes);

  /// No description provided for @wellbeingScore.
  ///
  /// In en, this message translates to:
  /// **'Wellbeing {score}/100'**
  String wellbeingScore(int score);

  /// No description provided for @wellbeingUsage.
  ///
  /// In en, this message translates to:
  /// **'usage'**
  String get wellbeingUsage;

  /// No description provided for @wellbeingSocial.
  ///
  /// In en, this message translates to:
  /// **'social'**
  String get wellbeingSocial;

  /// No description provided for @wellbeingSafety.
  ///
  /// In en, this message translates to:
  /// **'safety'**
  String get wellbeingSafety;

  /// No description provided for @paused.
  ///
  /// In en, this message translates to:
  /// **'Paused'**
  String get paused;

  /// No description provided for @internet.
  ///
  /// In en, this message translates to:
  /// **'Internet'**
  String get internet;

  /// No description provided for @internetPausing.
  ///
  /// In en, this message translates to:
  /// **'Pausing internet…'**
  String get internetPausing;

  /// No description provided for @internetResuming.
  ///
  /// In en, this message translates to:
  /// **'Resuming internet…'**
  String get internetResuming;

  /// No description provided for @internetPauseConfirmed.
  ///
  /// In en, this message translates to:
  /// **'Internet paused'**
  String get internetPauseConfirmed;

  /// No description provided for @internetResumeConfirmed.
  ///
  /// In en, this message translates to:
  /// **'Internet resumed'**
  String get internetResumeConfirmed;

  /// No description provided for @internetPausePartial.
  ///
  /// In en, this message translates to:
  /// **'Paused on some devices'**
  String get internetPausePartial;

  /// No description provided for @internetResumePartial.
  ///
  /// In en, this message translates to:
  /// **'Resumed on some devices'**
  String get internetResumePartial;

  /// No description provided for @internetPauseUnconfirmed.
  ///
  /// In en, this message translates to:
  /// **'Pause not confirmed'**
  String get internetPauseUnconfirmed;

  /// No description provided for @internetResumeUnconfirmed.
  ///
  /// In en, this message translates to:
  /// **'Resume not confirmed'**
  String get internetResumeUnconfirmed;

  /// No description provided for @internetConfirmAll.
  ///
  /// In en, this message translates to:
  /// **'Confirmed on all devices'**
  String get internetConfirmAll;

  /// No description provided for @internetConfirmCount.
  ///
  /// In en, this message translates to:
  /// **'Confirmed on {done} of {total} devices'**
  String internetConfirmCount(int done, int total);

  /// No description provided for @internetExcluded.
  ///
  /// In en, this message translates to:
  /// **'{device} is not included'**
  String internetExcluded(String device);

  /// No description provided for @internetUnavailable.
  ///
  /// In en, this message translates to:
  /// **'{device} has not confirmed yet'**
  String internetUnavailable(String device);

  /// No description provided for @internetWaitingOn.
  ///
  /// In en, this message translates to:
  /// **'Waiting for {device} to confirm'**
  String internetWaitingOn(String device);

  /// No description provided for @internetNotConfirmed.
  ///
  /// In en, this message translates to:
  /// **'{device} did not confirm'**
  String internetNotConfirmed(String device);

  /// No description provided for @pauseInternetTitle.
  ///
  /// In en, this message translates to:
  /// **'Pause internet for {name}?'**
  String pauseInternetTitle(String name);

  /// No description provided for @resumeInternetTitle.
  ///
  /// In en, this message translates to:
  /// **'Resume internet for {name}?'**
  String resumeInternetTitle(String name);

  /// No description provided for @pauseInternetBody.
  ///
  /// In en, this message translates to:
  /// **'Websites and apps that need the internet stop working until you resume. On phones and tablets, apps on your “Always allowed” list keep working. On iPhone and iPad, all other apps except Phone close too.'**
  String get pauseInternetBody;

  /// No description provided for @internetRetryPause.
  ///
  /// In en, this message translates to:
  /// **'Send pause to all devices again'**
  String get internetRetryPause;

  /// No description provided for @internetRetryResume.
  ///
  /// In en, this message translates to:
  /// **'Send resume to all devices again'**
  String get internetRetryResume;

  /// No description provided for @internetRetryPauseSentence.
  ///
  /// In en, this message translates to:
  /// **'Send pause to all devices again.'**
  String get internetRetryPauseSentence;

  /// No description provided for @internetRetryResumeSentence.
  ///
  /// In en, this message translates to:
  /// **'Send resume to all devices again.'**
  String get internetRetryResumeSentence;

  /// No description provided for @resumeInternetBody.
  ///
  /// In en, this message translates to:
  /// **'Saved app and website rules still apply.'**
  String get resumeInternetBody;

  /// No description provided for @pause.
  ///
  /// In en, this message translates to:
  /// **'Pause'**
  String get pause;

  /// No description provided for @resume.
  ///
  /// In en, this message translates to:
  /// **'Resume'**
  String get resume;

  /// No description provided for @internetChangeFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t change internet access. Check your connection and try again.'**
  String get internetChangeFailed;

  /// No description provided for @parentalConsent.
  ///
  /// In en, this message translates to:
  /// **'Parental consent'**
  String get parentalConsent;

  /// No description provided for @childDetails.
  ///
  /// In en, this message translates to:
  /// **'Child details'**
  String get childDetails;

  /// No description provided for @consentNotice.
  ///
  /// In en, this message translates to:
  /// **'Before you add a child, we need to confirm that you are their parent or guardian.'**
  String get consentNotice;

  /// No description provided for @consentMethodLabel.
  ///
  /// In en, this message translates to:
  /// **'Consent method'**
  String get consentMethodLabel;

  /// No description provided for @jurisdictionLabel.
  ///
  /// In en, this message translates to:
  /// **'Where does your family live?'**
  String get jurisdictionLabel;

  /// No description provided for @childNameLabel.
  ///
  /// In en, this message translates to:
  /// **'Child name'**
  String get childNameLabel;

  /// No description provided for @birthDateLabel.
  ///
  /// In en, this message translates to:
  /// **'Date of birth'**
  String get birthDateLabel;

  /// No description provided for @birthDateHelp.
  ///
  /// In en, this message translates to:
  /// **'OSRA\'s age rules use this date.'**
  String get birthDateHelp;

  /// No description provided for @birthDateRequired.
  ///
  /// In en, this message translates to:
  /// **'Choose your child\'s date of birth. OSRA is for children under 18.'**
  String get birthDateRequired;

  /// No description provided for @birthDateMissing.
  ///
  /// In en, this message translates to:
  /// **'Date of birth missing'**
  String get birthDateMissing;

  /// No description provided for @childFallback.
  ///
  /// In en, this message translates to:
  /// **'Child'**
  String get childFallback;

  /// No description provided for @tabOverview.
  ///
  /// In en, this message translates to:
  /// **'Overview'**
  String get tabOverview;

  /// No description provided for @tabApps.
  ///
  /// In en, this message translates to:
  /// **'Apps'**
  String get tabApps;

  /// No description provided for @tabSocial.
  ///
  /// In en, this message translates to:
  /// **'Social'**
  String get tabSocial;

  /// No description provided for @tabLocation.
  ///
  /// In en, this message translates to:
  /// **'Location'**
  String get tabLocation;

  /// No description provided for @tabAlerts.
  ///
  /// In en, this message translates to:
  /// **'Alerts'**
  String get tabAlerts;

  /// No description provided for @reportsTooltip.
  ///
  /// In en, this message translates to:
  /// **'Reports'**
  String get reportsTooltip;

  /// No description provided for @searchSafetyTooltip.
  ///
  /// In en, this message translates to:
  /// **'Search & web safety'**
  String get searchSafetyTooltip;

  /// No description provided for @editRules.
  ///
  /// In en, this message translates to:
  /// **'Edit rules'**
  String get editRules;

  /// No description provided for @bornOn.
  ///
  /// In en, this message translates to:
  /// **'Born {date}'**
  String bornOn(String date);

  /// No description provided for @socialMonitoringTitle.
  ///
  /// In en, this message translates to:
  /// **'Social monitoring'**
  String get socialMonitoringTitle;

  /// No description provided for @devices.
  ///
  /// In en, this message translates to:
  /// **'Devices'**
  String get devices;

  /// No description provided for @pairADevice.
  ///
  /// In en, this message translates to:
  /// **'Pair a device'**
  String get pairADevice;

  /// No description provided for @noDevicesRegistered.
  ///
  /// In en, this message translates to:
  /// **'No devices registered'**
  String get noDevicesRegistered;

  /// No description provided for @renameDevice.
  ///
  /// In en, this message translates to:
  /// **'Rename device'**
  String get renameDevice;

  /// No description provided for @renameDeviceTitle.
  ///
  /// In en, this message translates to:
  /// **'Rename device'**
  String get renameDeviceTitle;

  /// No description provided for @deviceNameLabel.
  ///
  /// In en, this message translates to:
  /// **'Device name'**
  String get deviceNameLabel;

  /// No description provided for @deviceNameHint.
  ///
  /// In en, this message translates to:
  /// **'e.g. School phone'**
  String get deviceNameHint;

  /// No description provided for @deviceNameHelper.
  ///
  /// In en, this message translates to:
  /// **'Only you and your co-parent see this name.'**
  String get deviceNameHelper;

  /// No description provided for @deviceNameUseModel.
  ///
  /// In en, this message translates to:
  /// **'Use model name ({model})'**
  String deviceNameUseModel(String model);

  /// No description provided for @deviceNameEmpty.
  ///
  /// In en, this message translates to:
  /// **'Enter a name for the device.'**
  String get deviceNameEmpty;

  /// No description provided for @deviceNameTooLong.
  ///
  /// In en, this message translates to:
  /// **'Use up to {max} characters.'**
  String deviceNameTooLong(int max);

  /// No description provided for @renameDeviceSuccess.
  ///
  /// In en, this message translates to:
  /// **'Device renamed'**
  String get renameDeviceSuccess;

  /// No description provided for @renameDeviceFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t rename the device. Check your internet connection and try again.'**
  String get renameDeviceFailed;

  /// No description provided for @removeDevice.
  ///
  /// In en, this message translates to:
  /// **'Remove device'**
  String get removeDevice;

  /// No description provided for @removeDeviceConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Remove {device}?'**
  String removeDeviceConfirmTitle(String device);

  /// No description provided for @removeDeviceConfirmBody.
  ///
  /// In en, this message translates to:
  /// **'This phone will stop being protected. To use it again, you must pair it again.'**
  String get removeDeviceConfirmBody;

  /// No description provided for @removeDeviceSuccess.
  ///
  /// In en, this message translates to:
  /// **'{device} was removed.'**
  String removeDeviceSuccess(String device);

  /// No description provided for @removeDeviceFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t remove the device. Check your connection and try again.'**
  String get removeDeviceFailed;

  /// No description provided for @lastSeenLabel.
  ///
  /// In en, this message translates to:
  /// **'Last seen: {time}'**
  String lastSeenLabel(String time);

  /// No description provided for @deliveryStatus.
  ///
  /// In en, this message translates to:
  /// **'Delivery status'**
  String get deliveryStatus;

  /// No description provided for @ring.
  ///
  /// In en, this message translates to:
  /// **'Ring'**
  String get ring;

  /// No description provided for @lock.
  ///
  /// In en, this message translates to:
  /// **'Lock'**
  String get lock;

  /// No description provided for @unlock.
  ///
  /// In en, this message translates to:
  /// **'Unlock'**
  String get unlock;

  /// No description provided for @pauseNet.
  ///
  /// In en, this message translates to:
  /// **'Pause net'**
  String get pauseNet;

  /// No description provided for @resumeNet.
  ///
  /// In en, this message translates to:
  /// **'Resume net'**
  String get resumeNet;

  /// No description provided for @checkingCommandDelivery.
  ///
  /// In en, this message translates to:
  /// **'Checking command delivery…'**
  String get checkingCommandDelivery;

  /// No description provided for @commandDeliveryUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Command delivery unavailable'**
  String get commandDeliveryUnavailable;

  /// No description provided for @noCommandsYet.
  ///
  /// In en, this message translates to:
  /// **'No commands yet'**
  String get noCommandsYet;

  /// No description provided for @latestCommand.
  ///
  /// In en, this message translates to:
  /// **'Latest: {type} · {status} · {time}'**
  String latestCommand(String type, String status, String time);

  /// No description provided for @bonusTime.
  ///
  /// In en, this message translates to:
  /// **'Bonus time'**
  String get bonusTime;

  /// No description provided for @extraScreenTimeToday.
  ///
  /// In en, this message translates to:
  /// **'Extra screen time today only'**
  String get extraScreenTimeToday;

  /// No description provided for @bonusGranted.
  ///
  /// In en, this message translates to:
  /// **'{minutes, plural, =1{+1 extra minute granted today} other{+{minutes} extra minutes granted today}}'**
  String bonusGranted(int minutes);

  /// No description provided for @bonusFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t add bonus time. Check your connection and try again.'**
  String get bonusFailed;

  /// No description provided for @windDown.
  ///
  /// In en, this message translates to:
  /// **'Wind down'**
  String get windDown;

  /// No description provided for @windDownBody.
  ///
  /// In en, this message translates to:
  /// **'The device shows a soft bedtime warning, then locks.'**
  String get windDownBody;

  /// No description provided for @windDownSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Soft warning, then the screen locks'**
  String get windDownSubtitle;

  /// No description provided for @windDownConfirm.
  ///
  /// In en, this message translates to:
  /// **'{minutes, plural, =1{Screen will lock in 1 minute on the device} other{Screen will lock in {minutes} minutes on the device}}'**
  String windDownConfirm(int minutes);

  /// No description provided for @windDownFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t start wind-down. Check your connection and try again.'**
  String get windDownFailed;

  /// No description provided for @commandQueued.
  ///
  /// In en, this message translates to:
  /// **'{command} queued for {device} — the device has not confirmed it yet.'**
  String commandQueued(String command, String device);

  /// No description provided for @netQueued.
  ///
  /// In en, this message translates to:
  /// **'{action} queued for {device} — the device has not confirmed it yet.'**
  String netQueued(String action, String device);

  /// No description provided for @commandFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t send the command. Check your connection and try again.'**
  String get commandFailed;

  /// No description provided for @commandErrorForbidden.
  ///
  /// In en, this message translates to:
  /// **'You don\'t have permission to send {command} to {device}. Your family owner can give you access.'**
  String commandErrorForbidden(String command, String device);

  /// No description provided for @commandErrorRateLimited.
  ///
  /// In en, this message translates to:
  /// **'{command} was not sent to {device}: too many requests right now. Try again in a minute.'**
  String commandErrorRateLimited(String command, String device);

  /// No description provided for @commandErrorConsentWithdrawn.
  ///
  /// In en, this message translates to:
  /// **'{command} was not sent to {device}: this child has no active consent, so monitoring is paused. Open Parental consent on the child\'s page to see why.'**
  String commandErrorConsentWithdrawn(String command, String device);

  /// No description provided for @commandErrorJurisdictionMismatch.
  ///
  /// In en, this message translates to:
  /// **'{command} was not sent to {device}: this child\'s consent was given for a different region than your family\'s, so monitoring is paused. Open Parental consent on the child\'s page for details.'**
  String commandErrorJurisdictionMismatch(String command, String device);

  /// No description provided for @commandRefusedBackgroundLocation.
  ///
  /// In en, this message translates to:
  /// **'{command} was not sent to {device}. Location there isn\'t set to “Allow all the time”. Open OSRA Kids on {device} and allow it, so Locate and place alerts work.'**
  String commandRefusedBackgroundLocation(String command, String device);

  /// No description provided for @commandRefusedLocationPermission.
  ///
  /// In en, this message translates to:
  /// **'{command} was not sent to {device}: the device has no location permission. Ask your child to open OSRA Kids and grant location.'**
  String commandRefusedLocationPermission(String command, String device);

  /// No description provided for @commandRefusedLockScreen.
  ///
  /// In en, this message translates to:
  /// **'The lock can\'t hold on your child\'s device: turn on OSRA Kids\' accessibility service there.'**
  String get commandRefusedLockScreen;

  /// No description provided for @commandRefusedLockScreenIos.
  ///
  /// In en, this message translates to:
  /// **'Open OSRA Kids on your child\'s iPhone and allow access to Screen Time.'**
  String get commandRefusedLockScreenIos;

  /// No description provided for @commandRefusedLockScreenUnknownDevice.
  ///
  /// In en, this message translates to:
  /// **'Open OSRA Kids on your child\'s device and finish the permission steps.'**
  String get commandRefusedLockScreenUnknownDevice;

  /// No description provided for @commandRefusedWebFilter.
  ///
  /// In en, this message translates to:
  /// **'The web filter is not set up on your child\'s device, so the internet was not paused.'**
  String get commandRefusedWebFilter;

  /// No description provided for @commandRefusedWebFilterStart.
  ///
  /// In en, this message translates to:
  /// **'The internet pause couldn\'t start on your child\'s device. Open OSRA Kids there and try again.'**
  String get commandRefusedWebFilterStart;

  /// No description provided for @commandRefusedUnsupportedCommand.
  ///
  /// In en, this message translates to:
  /// **'This command needs a newer OSRA Kids on your child\'s device.'**
  String get commandRefusedUnsupportedCommand;

  /// No description provided for @commandRefusedNotSupported.
  ///
  /// In en, this message translates to:
  /// **'{command} isn\'t available on {device}: this device or app version cannot do it, so nothing was sent.'**
  String commandRefusedNotSupported(String command, String device);

  /// No description provided for @commandRefusedInvalidPayload.
  ///
  /// In en, this message translates to:
  /// **'The device rejected this command\'s settings.'**
  String get commandRefusedInvalidPayload;

  /// No description provided for @rulesBehindHint.
  ///
  /// In en, this message translates to:
  /// **'The phone hasn\'t picked this change up yet.'**
  String get rulesBehindHint;

  /// No description provided for @rulesWaitingFirstApply.
  ///
  /// In en, this message translates to:
  /// **'Waiting for the phone to apply rules.'**
  String get rulesWaitingFirstApply;

  /// No description provided for @rulesLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load rules. Check your connection and try again.'**
  String get rulesLoadFailed;

  /// No description provided for @noPerAppRules.
  ///
  /// In en, this message translates to:
  /// **'No per-app rules'**
  String get noPerAppRules;

  /// No description provided for @appActionBlock.
  ///
  /// In en, this message translates to:
  /// **'Block'**
  String get appActionBlock;

  /// No description provided for @appActionTimeLimit.
  ///
  /// In en, this message translates to:
  /// **'Time limit'**
  String get appActionTimeLimit;

  /// No description provided for @appActionAllow.
  ///
  /// In en, this message translates to:
  /// **'Allow'**
  String get appActionAllow;

  /// No description provided for @locationLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load location. Check your connection and try again.'**
  String get locationLoadFailed;

  /// No description provided for @noLocationReported.
  ///
  /// In en, this message translates to:
  /// **'No location reported yet'**
  String get noLocationReported;

  /// No description provided for @accuracyLabel.
  ///
  /// In en, this message translates to:
  /// **'Accuracy ±{meters} m · {time}'**
  String accuracyLabel(int meters, String time);

  /// No description provided for @accuracyShort.
  ///
  /// In en, this message translates to:
  /// **'±{meters} m'**
  String accuracyShort(int meters);

  /// No description provided for @mapPreview.
  ///
  /// In en, this message translates to:
  /// **'Map preview'**
  String get mapPreview;

  /// No description provided for @mapLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load the map.'**
  String get mapLoadFailed;

  /// No description provided for @locationHistoryLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load location history. Check your connection and try again.'**
  String get locationHistoryLoadFailed;

  /// No description provided for @noLocationHistoryToday.
  ///
  /// In en, this message translates to:
  /// **'No location history for today'**
  String get noLocationHistoryToday;

  /// No description provided for @todaysRoute.
  ///
  /// In en, this message translates to:
  /// **'Today\'s route'**
  String get todaysRoute;

  /// No description provided for @back15Tooltip.
  ///
  /// In en, this message translates to:
  /// **'Back 15 min'**
  String get back15Tooltip;

  /// No description provided for @forward15Tooltip.
  ///
  /// In en, this message translates to:
  /// **'Forward 15 min'**
  String get forward15Tooltip;

  /// No description provided for @accuracyUnknown.
  ///
  /// In en, this message translates to:
  /// **'accuracy unknown'**
  String get accuracyUnknown;

  /// No description provided for @readPermissionRequired.
  ///
  /// In en, this message translates to:
  /// **'Your family owner can give you access to this.'**
  String get readPermissionRequired;

  /// No description provided for @readErrorConsentMissing.
  ///
  /// In en, this message translates to:
  /// **'This change was not saved: this child has no active consent, so monitoring is paused. Open Parental consent on the child\'s page to see why.'**
  String get readErrorConsentMissing;

  /// No description provided for @readErrorConsentRegion.
  ///
  /// In en, this message translates to:
  /// **'This change was not saved: this child\'s consent was given for a different region than your family\'s. Open Parental consent on the child\'s page for details.'**
  String get readErrorConsentRegion;

  /// No description provided for @addChildConsentRegion.
  ///
  /// In en, this message translates to:
  /// **'The consent region must match your family\'s region ({region}). Choose {region} and try again.'**
  String addChildConsentRegion(String region);

  /// No description provided for @p04WhatWeCollect.
  ///
  /// In en, this message translates to:
  /// **'What we collect'**
  String get p04WhatWeCollect;

  /// No description provided for @p04GuardianConfirm.
  ///
  /// In en, this message translates to:
  /// **'I\'m this child\'s parent or legal guardian.'**
  String get p04GuardianConfirm;

  /// No description provided for @p04GuardianRequired.
  ///
  /// In en, this message translates to:
  /// **'Tick the box to confirm you\'re this child\'s parent or guardian.'**
  String get p04GuardianRequired;

  /// No description provided for @editBirthDateTitle.
  ///
  /// In en, this message translates to:
  /// **'Correct date of birth'**
  String get editBirthDateTitle;

  /// No description provided for @editBirthDateNote.
  ///
  /// In en, this message translates to:
  /// **'OSRA\'s age rules use this date, so a change can turn features on or off. OSRA keeps a record of the change.'**
  String get editBirthDateNote;

  /// No description provided for @editBirthDateLocked.
  ///
  /// In en, this message translates to:
  /// **'This date of birth can\'t be changed here. Write to {email} for help.'**
  String editBirthDateLocked(String email);

  /// No description provided for @editBirthDateWouldEnd.
  ///
  /// In en, this message translates to:
  /// **'This date would end OSRA for this child, so it wasn\'t saved. Check the date. Only the family owner can confirm it.'**
  String get editBirthDateWouldEnd;

  /// No description provided for @endOsraTitle.
  ///
  /// In en, this message translates to:
  /// **'Is this date right?'**
  String get endOsraTitle;

  /// No description provided for @endOsraBody.
  ///
  /// In en, this message translates to:
  /// **'With the birth date {date}, OSRA ends for {child}. Rules, Lock, location, alerts and SOS all stop. You can\'t change the date back in the app.'**
  String endOsraBody(String date, String child);

  /// No description provided for @endOsraZoneTitle.
  ///
  /// In en, this message translates to:
  /// **'Is this time zone right?'**
  String get endOsraZoneTitle;

  /// #1372
  ///
  /// In en, this message translates to:
  /// **'With the time zone {zone}, OSRA ends for {children}. Rules, Lock, location, alerts and SOS all stop.'**
  String endOsraZoneBody(String zone, String children);

  /// #1372
  ///
  /// In en, this message translates to:
  /// **'End OSRA for {child}'**
  String endOsraConfirmChild(String child);

  /// No description provided for @endOsraConfirmChildren.
  ///
  /// In en, this message translates to:
  /// **'End OSRA for these children'**
  String get endOsraConfirmChildren;

  /// No description provided for @alertTitleTimeZoneCheck.
  ///
  /// In en, this message translates to:
  /// **'Check the family\'s time zone'**
  String get alertTitleTimeZoneCheck;

  /// #1372: the owner put the time zone right and protection started again
  ///
  /// In en, this message translates to:
  /// **'OSRA protection is on again'**
  String get alertTitleProtectionOnAgain;

  /// #1372
  ///
  /// In en, this message translates to:
  /// **'The family\'s time zone was changed, and OSRA works for {child} again. Check that each device is protected.'**
  String alertBodyProtectionOnAgain(String child);

  /// #1372: protection is on again, but this iPhone has not come back. Screen Time is Apple's name.
  ///
  /// In en, this message translates to:
  /// **'OSRA doesn\'t protect this iPhone yet. Open OSRA Kids on it and allow Screen Time again.'**
  String get awaitingRestartIphone;

  /// #1372: the same for an Android phone or a Windows computer
  ///
  /// In en, this message translates to:
  /// **'OSRA doesn\'t protect this device yet. Open OSRA Kids on it and check that it is connected to the internet.'**
  String get awaitingRestartDevice;

  /// #1372
  ///
  /// In en, this message translates to:
  /// **'With the time zone {zone}, OSRA has stopped for {child}. Is this time zone right? Open the OSRA app to answer.'**
  String alertBodyTimeZoneCheckOwner(String zone, String child);

  /// #1372
  ///
  /// In en, this message translates to:
  /// **'With the family\'s time zone, OSRA has stopped for {child}. The family owner is asked to check it.'**
  String alertBodyTimeZoneCheck(String child);

  /// #1372
  ///
  /// In en, this message translates to:
  /// **'With the family\'s time zone, OSRA ends for {child}. Rules, Lock, location, alerts and SOS no longer work on {child}\'s devices.'**
  String alertBodyTimeZoneEnded(String child);

  /// No description provided for @endOsraOthersTold.
  ///
  /// In en, this message translates to:
  /// **'The other parents are told.'**
  String get endOsraOthersTold;

  /// No description provided for @endOsraConfirm.
  ///
  /// In en, this message translates to:
  /// **'End OSRA for this child'**
  String get endOsraConfirm;

  /// No description provided for @goBack.
  ///
  /// In en, this message translates to:
  /// **'Go back'**
  String get goBack;

  /// No description provided for @alertTitleProtectionEnded.
  ///
  /// In en, this message translates to:
  /// **'OSRA protection has ended'**
  String get alertTitleProtectionEnded;

  /// No description provided for @alertBodyProtectionEnded.
  ///
  /// In en, this message translates to:
  /// **'{who} confirmed a date of birth that ends OSRA for {child}. Rules, Lock, location, alerts and SOS no longer work on {child}\'s devices.'**
  String alertBodyProtectionEnded(String who, String child);

  /// No description provided for @alertTitleConsentWithdrawn.
  ///
  /// In en, this message translates to:
  /// **'OSRA has stopped for {child}'**
  String alertTitleConsentWithdrawn(String child);

  /// No description provided for @alertBodyConsentWithdrawn.
  ///
  /// In en, this message translates to:
  /// **'{who} withdrew consent for {child}. SOS, alerts, location, rules and Lock stop working on {child}\'s devices. OSRA collects no new data about {child}. Data collected before isn\'t deleted by this. {who} can give consent again in the OSRA app, and then OSRA starts again.'**
  String alertBodyConsentWithdrawn(String who, String child);

  /// No description provided for @alertBodyConsentWithdrawnNoName.
  ///
  /// In en, this message translates to:
  /// **'The family owner withdrew consent for {child}. SOS, alerts, location, rules and Lock stop working on {child}\'s devices. OSRA collects no new data about {child}. Data collected before isn\'t deleted by this. The family owner can give consent again in the OSRA app, and then OSRA starts again.'**
  String alertBodyConsentWithdrawnNoName(String child);

  /// No description provided for @p04AddTitle.
  ///
  /// In en, this message translates to:
  /// **'Add a child'**
  String get p04AddTitle;

  /// No description provided for @familyDone.
  ///
  /// In en, this message translates to:
  /// **'Done'**
  String get familyDone;

  /// No description provided for @familyMembersTitle.
  ///
  /// In en, this message translates to:
  /// **'Family members'**
  String get familyMembersTitle;

  /// No description provided for @familyParentsHeading.
  ///
  /// In en, this message translates to:
  /// **'Parents'**
  String get familyParentsHeading;

  /// No description provided for @familyNoParents.
  ///
  /// In en, this message translates to:
  /// **'No parents found'**
  String get familyNoParents;

  /// No description provided for @familyInviteMember.
  ///
  /// In en, this message translates to:
  /// **'Invite member'**
  String get familyInviteMember;

  /// No description provided for @familyPendingInvites.
  ///
  /// In en, this message translates to:
  /// **'Pending invites'**
  String get familyPendingInvites;

  /// No description provided for @familyInvitesLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load invites. Check your connection and try again.'**
  String get familyInvitesLoadFailed;

  /// No description provided for @familyNoPendingInvites.
  ///
  /// In en, this message translates to:
  /// **'No pending invites'**
  String get familyNoPendingInvites;

  /// No description provided for @familyRevokeInvite.
  ///
  /// In en, this message translates to:
  /// **'Revoke invite'**
  String get familyRevokeInvite;

  /// No description provided for @familyInviteRevoked.
  ///
  /// In en, this message translates to:
  /// **'Invite to {email} revoked'**
  String familyInviteRevoked(String email);

  /// No description provided for @familyRevokeFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t revoke invite. Check your connection and try again.'**
  String get familyRevokeFailed;

  /// No description provided for @familyEnterEmail.
  ///
  /// In en, this message translates to:
  /// **'Enter an email address'**
  String get familyEnterEmail;

  /// No description provided for @familyInviteSent.
  ///
  /// In en, this message translates to:
  /// **'Invite sent'**
  String get familyInviteSent;

  /// No description provided for @familyEmailLabel.
  ///
  /// In en, this message translates to:
  /// **'Email'**
  String get familyEmailLabel;

  /// No description provided for @familyRoleLabel.
  ///
  /// In en, this message translates to:
  /// **'Role'**
  String get familyRoleLabel;

  /// No description provided for @familyRoleCoParent.
  ///
  /// In en, this message translates to:
  /// **'Co-parent'**
  String get familyRoleCoParent;

  /// No description provided for @familyRoleGuardian.
  ///
  /// In en, this message translates to:
  /// **'Guardian'**
  String get familyRoleGuardian;

  /// No description provided for @familyPermissions.
  ///
  /// In en, this message translates to:
  /// **'Permissions'**
  String get familyPermissions;

  /// Joins the items of a short inline list, such as an invite's permissions. Arabic uses the Arabic comma.
  ///
  /// In en, this message translates to:
  /// **', '**
  String get listSeparator;

  /// No description provided for @familyInviteSentTo.
  ///
  /// In en, this message translates to:
  /// **'Invite sent to {email}.'**
  String familyInviteSentTo(String email);

  /// No description provided for @familyTokenExplanation.
  ///
  /// In en, this message translates to:
  /// **'(test build: share this token — the invited parent registers, then POSTs accept with it)'**
  String get familyTokenExplanation;

  /// No description provided for @familySendInvite.
  ///
  /// In en, this message translates to:
  /// **'Send invite'**
  String get familySendInvite;

  /// No description provided for @familyCopyToken.
  ///
  /// In en, this message translates to:
  /// **'Copy token'**
  String get familyCopyToken;

  /// No description provided for @familyTokenCopied.
  ///
  /// In en, this message translates to:
  /// **'Token copied'**
  String get familyTokenCopied;

  /// No description provided for @familyPermRules.
  ///
  /// In en, this message translates to:
  /// **'Rules'**
  String get familyPermRules;

  /// No description provided for @familyPermLocation.
  ///
  /// In en, this message translates to:
  /// **'Location'**
  String get familyPermLocation;

  /// No description provided for @familyPermAlerts.
  ///
  /// In en, this message translates to:
  /// **'Alerts'**
  String get familyPermAlerts;

  /// No description provided for @familyPermSocial.
  ///
  /// In en, this message translates to:
  /// **'Social'**
  String get familyPermSocial;

  /// No description provided for @familyMapTitle.
  ///
  /// In en, this message translates to:
  /// **'Family map'**
  String get familyMapTitle;

  /// No description provided for @familyMapAddGeofence.
  ///
  /// In en, this message translates to:
  /// **'Add place'**
  String get familyMapAddGeofence;

  /// No description provided for @familyMapLastUpdate.
  ///
  /// In en, this message translates to:
  /// **'Last update: {time}'**
  String familyMapLastUpdate(String time);

  /// No description provided for @familyMapLastUpdateUnknown.
  ///
  /// In en, this message translates to:
  /// **'unknown'**
  String get familyMapLastUpdateUnknown;

  /// No description provided for @familyMapBattery.
  ///
  /// In en, this message translates to:
  /// **'Battery: {pct}%'**
  String familyMapBattery(int pct);

  /// No description provided for @familyMapRing.
  ///
  /// In en, this message translates to:
  /// **'Ring device'**
  String get familyMapRing;

  /// No description provided for @familyMapLock.
  ///
  /// In en, this message translates to:
  /// **'Lock device'**
  String get familyMapLock;

  /// No description provided for @familyMapRingQueued.
  ///
  /// In en, this message translates to:
  /// **'Ring queued for {model} — the device has not confirmed it yet.'**
  String familyMapRingQueued(String model);

  /// No description provided for @familyMapLockQueued.
  ///
  /// In en, this message translates to:
  /// **'Lock queued for {model} — the device has not confirmed it yet.'**
  String familyMapLockQueued(String model);

  /// No description provided for @familyMapCommandFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t send the command. Check your connection and try again.'**
  String get familyMapCommandFailed;

  /// No description provided for @familyMapNoChildren.
  ///
  /// In en, this message translates to:
  /// **'No children to show'**
  String get familyMapNoChildren;

  /// No description provided for @familyMapEnterLabel.
  ///
  /// In en, this message translates to:
  /// **'Enter a label'**
  String get familyMapEnterLabel;

  /// No description provided for @familyMapGeofenceAdded.
  ///
  /// In en, this message translates to:
  /// **'Place \"{name}\" added'**
  String familyMapGeofenceAdded(String name);

  /// No description provided for @familyMapChild.
  ///
  /// In en, this message translates to:
  /// **'Child'**
  String get familyMapChild;

  /// No description provided for @familyMapLabelField.
  ///
  /// In en, this message translates to:
  /// **'Label (e.g. School)'**
  String get familyMapLabelField;

  /// No description provided for @familyMapRadius.
  ///
  /// In en, this message translates to:
  /// **'Radius: {meters} m'**
  String familyMapRadius(int meters);

  /// No description provided for @familyMapMeters.
  ///
  /// In en, this message translates to:
  /// **'{meters} m'**
  String familyMapMeters(int meters);

  /// No description provided for @familyMapCreate.
  ///
  /// In en, this message translates to:
  /// **'Create'**
  String get familyMapCreate;

  /// No description provided for @alertsLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load alerts. Check your connection and try again.'**
  String get alertsLoadFailed;

  /// No description provided for @noRecentAlerts.
  ///
  /// In en, this message translates to:
  /// **'No recent alerts'**
  String get noRecentAlerts;

  /// No description provided for @acknowledgeTooltip.
  ///
  /// In en, this message translates to:
  /// **'Acknowledge'**
  String get acknowledgeTooltip;

  /// No description provided for @ageRating.
  ///
  /// In en, this message translates to:
  /// **'Age rating: {rating}'**
  String ageRating(String rating);

  /// No description provided for @risks.
  ///
  /// In en, this message translates to:
  /// **'Risks'**
  String get risks;

  /// No description provided for @saferAlternatives.
  ///
  /// In en, this message translates to:
  /// **'Safer alternatives'**
  String get saferAlternatives;

  /// No description provided for @noInsightsYet.
  ///
  /// In en, this message translates to:
  /// **'No insights for this app yet'**
  String get noInsightsYet;

  /// No description provided for @insightsLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load app insights. Check your connection and try again.'**
  String get insightsLoadFailed;

  /// No description provided for @commandLock.
  ///
  /// In en, this message translates to:
  /// **'Lock'**
  String get commandLock;

  /// No description provided for @commandUnlock.
  ///
  /// In en, this message translates to:
  /// **'Unlock'**
  String get commandUnlock;

  /// No description provided for @commandRing.
  ///
  /// In en, this message translates to:
  /// **'Ring'**
  String get commandRing;

  /// No description provided for @commandStopRing.
  ///
  /// In en, this message translates to:
  /// **'Stop ringing'**
  String get commandStopRing;

  /// No description provided for @commandClearSos.
  ///
  /// In en, this message translates to:
  /// **'Clear SOS'**
  String get commandClearSos;

  /// No description provided for @commandPauseDevice.
  ///
  /// In en, this message translates to:
  /// **'Pause device'**
  String get commandPauseDevice;

  /// No description provided for @commandResumeDevice.
  ///
  /// In en, this message translates to:
  /// **'Resume device'**
  String get commandResumeDevice;

  /// No description provided for @commandPausingDevice.
  ///
  /// In en, this message translates to:
  /// **'Pausing…'**
  String get commandPausingDevice;

  /// No description provided for @commandResumingDevice.
  ///
  /// In en, this message translates to:
  /// **'Resuming…'**
  String get commandResumingDevice;

  /// No description provided for @commandPauseInternet.
  ///
  /// In en, this message translates to:
  /// **'Pause internet'**
  String get commandPauseInternet;

  /// No description provided for @commandResumeInternet.
  ///
  /// In en, this message translates to:
  /// **'Resume internet'**
  String get commandResumeInternet;

  /// No description provided for @scopeThisDevice.
  ///
  /// In en, this message translates to:
  /// **'This device'**
  String get scopeThisDevice;

  /// No description provided for @scopeAllDevices.
  ///
  /// In en, this message translates to:
  /// **'All paired devices'**
  String get scopeAllDevices;

  /// No description provided for @deviceControlPending.
  ///
  /// In en, this message translates to:
  /// **'Waiting for this device'**
  String get deviceControlPending;

  /// No description provided for @deviceControlFailed.
  ///
  /// In en, this message translates to:
  /// **'This device couldn\'t apply the change'**
  String get deviceControlFailed;

  /// No description provided for @commandBonusTime.
  ///
  /// In en, this message translates to:
  /// **'Bonus time'**
  String get commandBonusTime;

  /// No description provided for @commandWindDown.
  ///
  /// In en, this message translates to:
  /// **'Wind down'**
  String get commandWindDown;

  /// No description provided for @commandLocateNow.
  ///
  /// In en, this message translates to:
  /// **'Locate now'**
  String get commandLocateNow;

  /// No description provided for @commandRulesUpdated.
  ///
  /// In en, this message translates to:
  /// **'Rules update'**
  String get commandRulesUpdated;

  /// No description provided for @commandConsentGranted.
  ///
  /// In en, this message translates to:
  /// **'Consent granted'**
  String get commandConsentGranted;

  /// No description provided for @commandConsentRevoked.
  ///
  /// In en, this message translates to:
  /// **'Consent revoked'**
  String get commandConsentRevoked;

  /// No description provided for @statusConfirmed.
  ///
  /// In en, this message translates to:
  /// **'Confirmed by device'**
  String get statusConfirmed;

  /// No description provided for @statusDelivered.
  ///
  /// In en, this message translates to:
  /// **'Delivered — awaiting device confirmation'**
  String get statusDelivered;

  /// No description provided for @statusFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t run on device'**
  String get statusFailed;

  /// No description provided for @statusExpired.
  ///
  /// In en, this message translates to:
  /// **'Expired before delivery'**
  String get statusExpired;

  /// No description provided for @statusPending.
  ///
  /// In en, this message translates to:
  /// **'Pending — waiting for the device'**
  String get statusPending;

  /// No description provided for @alertsTitle.
  ///
  /// In en, this message translates to:
  /// **'Alerts'**
  String get alertsTitle;

  /// No description provided for @noAlertsYet.
  ///
  /// In en, this message translates to:
  /// **'No alerts yet'**
  String get noAlertsYet;

  /// No description provided for @alertsMarkAllRead.
  ///
  /// In en, this message translates to:
  /// **'Mark all as read'**
  String get alertsMarkAllRead;

  /// No description provided for @alertsMarkAllReadFor.
  ///
  /// In en, this message translates to:
  /// **'Mark all as read for {name}'**
  String alertsMarkAllReadFor(String name);

  /// No description provided for @alertsDismissAll.
  ///
  /// In en, this message translates to:
  /// **'Dismiss all'**
  String get alertsDismissAll;

  /// No description provided for @alertsDismissAllFor.
  ///
  /// In en, this message translates to:
  /// **'Dismiss all for {name}'**
  String alertsDismissAllFor(String name);

  /// No description provided for @alertsMarkedRead.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No alerts marked as read} =1{1 alert marked as read} other{{count} alerts marked as read}}'**
  String alertsMarkedRead(int count);

  /// No description provided for @alertsDismissed.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No alerts dismissed} =1{1 alert dismissed} other{{count} alerts dismissed}}'**
  String alertsDismissed(int count);

  /// No description provided for @loadMore.
  ///
  /// In en, this message translates to:
  /// **'Load more'**
  String get loadMore;

  /// No description provided for @acknowledgeFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t dismiss alert. Check your connection and try again.'**
  String get acknowledgeFailed;

  /// No description provided for @categoryLabel.
  ///
  /// In en, this message translates to:
  /// **'Category: {category}'**
  String categoryLabel(String category);

  /// No description provided for @severityLabel.
  ///
  /// In en, this message translates to:
  /// **'Severity: {severity}'**
  String severityLabel(String severity);

  /// No description provided for @timeLabel.
  ///
  /// In en, this message translates to:
  /// **'Time: {time}'**
  String timeLabel(String time);

  /// No description provided for @allowAction.
  ///
  /// In en, this message translates to:
  /// **'Allow'**
  String get allowAction;

  /// No description provided for @blockThisApp.
  ///
  /// In en, this message translates to:
  /// **'Block this app'**
  String get blockThisApp;

  /// No description provided for @appBlockedSnack.
  ///
  /// In en, this message translates to:
  /// **'App blocked'**
  String get appBlockedSnack;

  /// No description provided for @blockFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t block app. Check your connection and try again.'**
  String get blockFailed;

  /// No description provided for @severityCritical.
  ///
  /// In en, this message translates to:
  /// **'Critical'**
  String get severityCritical;

  /// No description provided for @severityWarning.
  ///
  /// In en, this message translates to:
  /// **'Warning'**
  String get severityWarning;

  /// No description provided for @severityInfo.
  ///
  /// In en, this message translates to:
  /// **'Info'**
  String get severityInfo;

  /// No description provided for @alertCategoryWebThreat.
  ///
  /// In en, this message translates to:
  /// **'Blocked site'**
  String get alertCategoryWebThreat;

  /// No description provided for @alertCategoryAppBlocked.
  ///
  /// In en, this message translates to:
  /// **'Blocked app'**
  String get alertCategoryAppBlocked;

  /// No description provided for @alertCategoryScreenTime.
  ///
  /// In en, this message translates to:
  /// **'Screen time'**
  String get alertCategoryScreenTime;

  /// No description provided for @alertCategoryGeofence.
  ///
  /// In en, this message translates to:
  /// **'Places'**
  String get alertCategoryGeofence;

  /// No description provided for @alertCategorySos.
  ///
  /// In en, this message translates to:
  /// **'SOS'**
  String get alertCategorySos;

  /// No description provided for @alertCategoryAiConcern.
  ///
  /// In en, this message translates to:
  /// **'Concerning content'**
  String get alertCategoryAiConcern;

  /// No description provided for @alertCategoryCyberbullying.
  ///
  /// In en, this message translates to:
  /// **'Bullying'**
  String get alertCategoryCyberbullying;

  /// No description provided for @alertCategorySelfHarm.
  ///
  /// In en, this message translates to:
  /// **'Self-harm'**
  String get alertCategorySelfHarm;

  /// No description provided for @alertCategoryGrooming.
  ///
  /// In en, this message translates to:
  /// **'Grooming'**
  String get alertCategoryGrooming;

  /// No description provided for @alertCategoryTamper.
  ///
  /// In en, this message translates to:
  /// **'Protection'**
  String get alertCategoryTamper;

  /// No description provided for @alertCategoryVpnDetected.
  ///
  /// In en, this message translates to:
  /// **'VPN'**
  String get alertCategoryVpnDetected;

  /// No description provided for @alertCategoryInstallRequest.
  ///
  /// In en, this message translates to:
  /// **'New app installed'**
  String get alertCategoryInstallRequest;

  /// No description provided for @alertCategoryUnknownContact.
  ///
  /// In en, this message translates to:
  /// **'Unknown contact'**
  String get alertCategoryUnknownContact;

  /// No description provided for @tabScreenTime.
  ///
  /// In en, this message translates to:
  /// **'Screen time'**
  String get tabScreenTime;

  /// No description provided for @tabWebFilter.
  ///
  /// In en, this message translates to:
  /// **'Web filter'**
  String get tabWebFilter;

  /// No description provided for @tabRoutines.
  ///
  /// In en, this message translates to:
  /// **'Routines'**
  String get tabRoutines;

  /// No description provided for @dailyLimit.
  ///
  /// In en, this message translates to:
  /// **'Daily limit: {minutes} min'**
  String dailyLimit(int minutes);

  /// No description provided for @weekendLimit.
  ///
  /// In en, this message translates to:
  /// **'Weekend limit: {minutes} min'**
  String weekendLimit(int minutes);

  /// No description provided for @bedtime.
  ///
  /// In en, this message translates to:
  /// **'Bedtime'**
  String get bedtime;

  /// No description provided for @starts.
  ///
  /// In en, this message translates to:
  /// **'Starts'**
  String get starts;

  /// No description provided for @ends.
  ///
  /// In en, this message translates to:
  /// **'Ends'**
  String get ends;

  /// No description provided for @schoolHours.
  ///
  /// In en, this message translates to:
  /// **'School hours'**
  String get schoolHours;

  /// #456: why an app the parent allowed is refused right now. {reason} is a localised window name (School hours, Bedtime) or the family's own routine name.
  ///
  /// In en, this message translates to:
  /// **'Blocked now by {reason} (until {time})'**
  String blockedNowBy(String reason, String time);

  /// No description provided for @weekdayMon.
  ///
  /// In en, this message translates to:
  /// **'Mon'**
  String get weekdayMon;

  /// No description provided for @weekdayTue.
  ///
  /// In en, this message translates to:
  /// **'Tue'**
  String get weekdayTue;

  /// No description provided for @weekdayWed.
  ///
  /// In en, this message translates to:
  /// **'Wed'**
  String get weekdayWed;

  /// No description provided for @weekdayThu.
  ///
  /// In en, this message translates to:
  /// **'Thu'**
  String get weekdayThu;

  /// No description provided for @weekdayFri.
  ///
  /// In en, this message translates to:
  /// **'Fri'**
  String get weekdayFri;

  /// No description provided for @weekdaySat.
  ///
  /// In en, this message translates to:
  /// **'Sat'**
  String get weekdaySat;

  /// No description provided for @weekdaySun.
  ///
  /// In en, this message translates to:
  /// **'Sun'**
  String get weekdaySun;

  /// No description provided for @recommendedProtection.
  ///
  /// In en, this message translates to:
  /// **'Recommended protection'**
  String get recommendedProtection;

  /// No description provided for @recommendedProtectionSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Block all 13 recommended categories'**
  String get recommendedProtectionSubtitle;

  /// No description provided for @disablingRecommended.
  ///
  /// In en, this message translates to:
  /// **'Disabling recommended categories reduces protection. Continue?'**
  String get disablingRecommended;

  /// No description provided for @blockedCategories.
  ///
  /// In en, this message translates to:
  /// **'Blocked categories'**
  String get blockedCategories;

  /// No description provided for @categoryPornography.
  ///
  /// In en, this message translates to:
  /// **'Pornography'**
  String get categoryPornography;

  /// No description provided for @categoryGambling.
  ///
  /// In en, this message translates to:
  /// **'Gambling'**
  String get categoryGambling;

  /// No description provided for @categoryDrugs.
  ///
  /// In en, this message translates to:
  /// **'Drugs'**
  String get categoryDrugs;

  /// No description provided for @categoryViolence.
  ///
  /// In en, this message translates to:
  /// **'Violence'**
  String get categoryViolence;

  /// No description provided for @categoryWeapons.
  ///
  /// In en, this message translates to:
  /// **'Weapons'**
  String get categoryWeapons;

  /// No description provided for @categoryHate.
  ///
  /// In en, this message translates to:
  /// **'Hate speech'**
  String get categoryHate;

  /// No description provided for @categorySelfHarm.
  ///
  /// In en, this message translates to:
  /// **'Self-harm'**
  String get categorySelfHarm;

  /// No description provided for @categoryDating.
  ///
  /// In en, this message translates to:
  /// **'Dating'**
  String get categoryDating;

  /// No description provided for @categorySocialMediaNsfw.
  ///
  /// In en, this message translates to:
  /// **'Adult social media'**
  String get categorySocialMediaNsfw;

  /// No description provided for @categoryChatRandom.
  ///
  /// In en, this message translates to:
  /// **'Random chat'**
  String get categoryChatRandom;

  /// No description provided for @categoryProxiesVpn.
  ///
  /// In en, this message translates to:
  /// **'Proxies & VPN'**
  String get categoryProxiesVpn;

  /// No description provided for @categoryWarez.
  ///
  /// In en, this message translates to:
  /// **'Piracy'**
  String get categoryWarez;

  /// No description provided for @categoryAiChatbots.
  ///
  /// In en, this message translates to:
  /// **'AI chatbots'**
  String get categoryAiChatbots;

  /// No description provided for @categoryLgbt.
  ///
  /// In en, this message translates to:
  /// **'LGBT'**
  String get categoryLgbt;

  /// No description provided for @categorySocialMedia.
  ///
  /// In en, this message translates to:
  /// **'Social media'**
  String get categorySocialMedia;

  /// No description provided for @categoryChat.
  ///
  /// In en, this message translates to:
  /// **'Chat'**
  String get categoryChat;

  /// No description provided for @allowedDomainsLabel.
  ///
  /// In en, this message translates to:
  /// **'Allowed domains (comma-separated)'**
  String get allowedDomainsLabel;

  /// No description provided for @blockedDomainsLabel.
  ///
  /// In en, this message translates to:
  /// **'Blocked domains (comma-separated)'**
  String get blockedDomainsLabel;

  /// No description provided for @enforceSafeSearch.
  ///
  /// In en, this message translates to:
  /// **'Enforce SafeSearch'**
  String get enforceSafeSearch;

  /// No description provided for @youtubeRestrictedMode.
  ///
  /// In en, this message translates to:
  /// **'YouTube Restricted Mode'**
  String get youtubeRestrictedMode;

  /// No description provided for @youtubeRestrictedDesc.
  ///
  /// In en, this message translates to:
  /// **'Hides most mature videos. YouTube\'s own filter misses some, so to be sure, block YouTube or set a time limit in Apps.'**
  String get youtubeRestrictedDesc;

  /// No description provided for @strict.
  ///
  /// In en, this message translates to:
  /// **'Strict'**
  String get strict;

  /// No description provided for @moderate.
  ///
  /// In en, this message translates to:
  /// **'Moderate'**
  String get moderate;

  /// No description provided for @off.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get off;

  /// No description provided for @alwaysAllowed.
  ///
  /// In en, this message translates to:
  /// **'Always allowed'**
  String get alwaysAllowed;

  /// No description provided for @alwaysAllowedDesc.
  ///
  /// In en, this message translates to:
  /// **'These apps stay open during bedtime, school time, pause and routines.'**
  String get alwaysAllowedDesc;

  /// No description provided for @addPaymentApp.
  ///
  /// In en, this message translates to:
  /// **'Add a payment app'**
  String get addPaymentApp;

  /// #172: the decision is that OS payment surfaces stay blocked during bedtime (ADR-0035). This is the sentence that makes the decision visible, beside the control that fixes it.
  ///
  /// In en, this message translates to:
  /// **'Bedtime also blocks payment apps such as Samsung Pay or Google Wallet. If your family needs one at night, add it to Always allowed below.'**
  String get bedtimeBlocksPayments;

  /// No description provided for @noAlwaysAllowedApps.
  ///
  /// In en, this message translates to:
  /// **'No always-allowed apps yet'**
  String get noAlwaysAllowedApps;

  /// No description provided for @addApp.
  ///
  /// In en, this message translates to:
  /// **'Add app'**
  String get addApp;

  /// No description provided for @addAppRule.
  ///
  /// In en, this message translates to:
  /// **'Add app rule'**
  String get addAppRule;

  /// No description provided for @chooseInstalledApp.
  ///
  /// In en, this message translates to:
  /// **'Choose from child\'s apps'**
  String get chooseInstalledApp;

  /// No description provided for @installedAppsTitle.
  ///
  /// In en, this message translates to:
  /// **'Installed apps'**
  String get installedAppsTitle;

  /// No description provided for @searchApps.
  ///
  /// In en, this message translates to:
  /// **'Search apps'**
  String get searchApps;

  /// No description provided for @showSystemApps.
  ///
  /// In en, this message translates to:
  /// **'Show system apps'**
  String get showSystemApps;

  /// No description provided for @alreadyRuled.
  ///
  /// In en, this message translates to:
  /// **'Already ruled'**
  String get alreadyRuled;

  /// No description provided for @essentialAppRow.
  ///
  /// In en, this message translates to:
  /// **'Always allowed (needed for calls and safety)'**
  String get essentialAppRow;

  /// No description provided for @installedAppsEmpty.
  ///
  /// In en, this message translates to:
  /// **'No apps reported yet'**
  String get installedAppsEmpty;

  /// No description provided for @installedAppsEmptyHint.
  ///
  /// In en, this message translates to:
  /// **'The list appears after the child device\'s next check-in (up to 15 minutes).'**
  String get installedAppsEmptyHint;

  /// #442: shown where the app list or screen time would be, when nobody has chosen Agree in OSRA Kids on the child's phone.
  ///
  /// In en, this message translates to:
  /// **'Not receiving apps and screen time'**
  String get appInfoOffTitle;

  /// #442: 'finish the setup' stands for the buttons Finish setup and Finish protection in OSRA Kids; use the same verb as they do in this language.
  ///
  /// In en, this message translates to:
  /// **'Your child\'s phone isn\'t sending them. To turn them on, open OSRA Kids on that phone and finish the setup. You need the parent PIN. The rules you set still work.'**
  String get appInfoOffBody;

  /// #442: added under appInfoOffBody when an earlier list is still shown.
  ///
  /// In en, this message translates to:
  /// **'The apps shown here are from the last time the list was sent, so it may be out of date.'**
  String get appInfoOffOlderList;

  /// No description provided for @appPickerIosEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'No apps chosen yet'**
  String get appPickerIosEmptyTitle;

  /// No description provided for @appPickerIosEmptyBody.
  ///
  /// In en, this message translates to:
  /// **'Open OSRA Kids on {child}\'s iPhone and choose the apps you want to manage. They\'ll appear here.'**
  String appPickerIosEmptyBody(Object child);

  /// No description provided for @installedAppsNoMatch.
  ///
  /// In en, this message translates to:
  /// **'No apps match your search.'**
  String get installedAppsNoMatch;

  /// No description provided for @installedAppsLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load installed apps. Check your connection and try again.'**
  String get installedAppsLoadFailed;

  /// No description provided for @appNoLongerInstalled.
  ///
  /// In en, this message translates to:
  /// **'App no longer installed'**
  String get appNoLongerInstalled;

  /// No description provided for @appNoLongerInstalledRemove.
  ///
  /// In en, this message translates to:
  /// **'App no longer installed. Remove'**
  String get appNoLongerInstalledRemove;

  /// No description provided for @appNamePending.
  ///
  /// In en, this message translates to:
  /// **'Name not available yet'**
  String get appNamePending;

  /// No description provided for @appNamePendingRemove.
  ///
  /// In en, this message translates to:
  /// **'Name not available yet. Remove'**
  String get appNamePendingRemove;

  /// No description provided for @installedAppsTruncated.
  ///
  /// In en, this message translates to:
  /// **'Showing the first {count} apps.'**
  String installedAppsTruncated(int count);

  /// No description provided for @addAlwaysAllowedTitle.
  ///
  /// In en, this message translates to:
  /// **'Add always-allowed app'**
  String get addAlwaysAllowedTitle;

  /// No description provided for @appNameLabel.
  ///
  /// In en, this message translates to:
  /// **'App name'**
  String get appNameLabel;

  /// No description provided for @packageIdLabel.
  ///
  /// In en, this message translates to:
  /// **'Package ID (e.g. com.example.app)'**
  String get packageIdLabel;

  /// No description provided for @limitPerDayLabel.
  ///
  /// In en, this message translates to:
  /// **'Limit (minutes/day)'**
  String get limitPerDayLabel;

  /// No description provided for @addRoutine.
  ///
  /// In en, this message translates to:
  /// **'Add routine'**
  String get addRoutine;

  /// No description provided for @editRoutine.
  ///
  /// In en, this message translates to:
  /// **'Edit routine'**
  String get editRoutine;

  /// No description provided for @nameLabel.
  ///
  /// In en, this message translates to:
  /// **'Name'**
  String get nameLabel;

  /// No description provided for @startTimeButton.
  ///
  /// In en, this message translates to:
  /// **'Start {time}'**
  String startTimeButton(String time);

  /// No description provided for @endTimeButton.
  ///
  /// In en, this message translates to:
  /// **'End {time}'**
  String endTimeButton(String time);

  /// No description provided for @blockedAppsLabel.
  ///
  /// In en, this message translates to:
  /// **'Blocked apps (comma-separated)'**
  String get blockedAppsLabel;

  /// No description provided for @allowedAppsLabel.
  ///
  /// In en, this message translates to:
  /// **'Allowed apps (comma-separated)'**
  String get allowedAppsLabel;

  /// No description provided for @rulesSaved.
  ///
  /// In en, this message translates to:
  /// **'Rules saved'**
  String get rulesSaved;

  /// No description provided for @reportsTitle.
  ///
  /// In en, this message translates to:
  /// **'Reports'**
  String get reportsTitle;

  /// No description provided for @screenTimeWebHistoryTooltip.
  ///
  /// In en, this message translates to:
  /// **'Screen time & web history'**
  String get screenTimeWebHistoryTooltip;

  /// No description provided for @sevenDays.
  ///
  /// In en, this message translates to:
  /// **'7 days'**
  String get sevenDays;

  /// No description provided for @thirtyDays.
  ///
  /// In en, this message translates to:
  /// **'30 days'**
  String get thirtyDays;

  /// No description provided for @reportLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load report. Check your connection and try again.'**
  String get reportLoadFailed;

  /// No description provided for @noActivityDays.
  ///
  /// In en, this message translates to:
  /// **'{days, plural, =1{No activity recorded in the last day} other{No activity recorded in the last {days} days}}'**
  String noActivityDays(int days);

  /// No description provided for @appUsage.
  ///
  /// In en, this message translates to:
  /// **'App usage'**
  String get appUsage;

  /// No description provided for @totalAverage.
  ///
  /// In en, this message translates to:
  /// **'Total {total} min · avg {avg} min/day'**
  String totalAverage(int total, int avg);

  /// No description provided for @chartLegendRow.
  ///
  /// In en, this message translates to:
  /// **'{app}: {minutes} min'**
  String chartLegendRow(String app, int minutes);

  /// No description provided for @noAppUsage.
  ///
  /// In en, this message translates to:
  /// **'No app usage recorded'**
  String get noAppUsage;

  /// No description provided for @noPerAppBreakdown.
  ///
  /// In en, this message translates to:
  /// **'Per-app usage is unavailable'**
  String get noPerAppBreakdown;

  /// No description provided for @webSection.
  ///
  /// In en, this message translates to:
  /// **'Web'**
  String get webSection;

  /// No description provided for @urlVisits.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No URL visits} =1{1 URL visit} other{{count} URL visits}}'**
  String urlVisits(int count);

  /// No description provided for @noBlockedDomains.
  ///
  /// In en, this message translates to:
  /// **'No blocked domains'**
  String get noBlockedDomains;

  /// No description provided for @blockedTimes.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{blocked once} other{{count}× blocked}}'**
  String blockedTimes(int count);

  /// No description provided for @safeSearchForced.
  ///
  /// In en, this message translates to:
  /// **'YouTube search is forced to SafeSearch'**
  String get safeSearchForced;

  /// No description provided for @restrictedModeNote.
  ///
  /// In en, this message translates to:
  /// **'Restricted Mode needs HTTPS inspection on the child PC (see guide)'**
  String get restrictedModeNote;

  /// No description provided for @socialAndCommunication.
  ///
  /// In en, this message translates to:
  /// **'Social & communication'**
  String get socialAndCommunication;

  /// No description provided for @socialConcerns.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No social concerns} =1{1 social concern} other{{count} social concerns}}'**
  String socialConcerns(int count);

  /// No description provided for @callsCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No calls} =1{1 call} other{{count} calls}}'**
  String callsCount(int count);

  /// No description provided for @smsCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No SMS} =1{1 SMS} other{{count} SMS}}'**
  String smsCount(int count);

  /// No description provided for @screenTimeWebTitle.
  ///
  /// In en, this message translates to:
  /// **'Screen time & web'**
  String get screenTimeWebTitle;

  /// No description provided for @daysShort.
  ///
  /// In en, this message translates to:
  /// **'{days}d'**
  String daysShort(int days);

  /// No description provided for @couldNotLoadScreenTime.
  ///
  /// In en, this message translates to:
  /// **'Could not load screen time. Check your connection and try again.'**
  String get couldNotLoadScreenTime;

  /// No description provided for @noScreenTimeData.
  ///
  /// In en, this message translates to:
  /// **'{days, plural, =1{No screen time data in the last day} other{No screen time data in the last {days} days}}'**
  String noScreenTimeData(int days);

  /// No description provided for @noScreenTimeRecorded.
  ///
  /// In en, this message translates to:
  /// **'{days, plural, =1{No screen time recorded in the last day} other{No screen time recorded in the last {days} days}}'**
  String noScreenTimeRecorded(int days);

  /// No description provided for @totalOverDays.
  ///
  /// In en, this message translates to:
  /// **'Total {total} min over {count, plural, =1{1 day} other{{count} days}}'**
  String totalOverDays(int total, int count);

  /// No description provided for @fewerDaysReturned.
  ///
  /// In en, this message translates to:
  /// **'Only {returned} of the {requested} requested days were returned; showing those days as-is.'**
  String fewerDaysReturned(int returned, int requested);

  /// No description provided for @dayByDay.
  ///
  /// In en, this message translates to:
  /// **'Day by day'**
  String get dayByDay;

  /// No description provided for @browsingHistory.
  ///
  /// In en, this message translates to:
  /// **'Browsing history'**
  String get browsingHistory;

  /// No description provided for @blockedOnly.
  ///
  /// In en, this message translates to:
  /// **'Blocked only'**
  String get blockedOnly;

  /// No description provided for @showLabel.
  ///
  /// In en, this message translates to:
  /// **'Show'**
  String get showLabel;

  /// No description provided for @couldNotLoadBrowsing.
  ///
  /// In en, this message translates to:
  /// **'Could not load browsing history. Check your connection and try again.'**
  String get couldNotLoadBrowsing;

  /// No description provided for @noBlockedSites.
  ///
  /// In en, this message translates to:
  /// **'{days, plural, =1{No blocked sites in the last day} other{No blocked sites in the last {days} days}}'**
  String noBlockedSites(int days);

  /// No description provided for @noBrowsingHistory.
  ///
  /// In en, this message translates to:
  /// **'{days, plural, =1{No browsing history in the last day} other{No browsing history in the last {days} days}}'**
  String noBrowsingHistory(int days);

  /// No description provided for @showingLatestVisits.
  ///
  /// In en, this message translates to:
  /// **'Showing the latest {limit} visits — raise the limit to see more.'**
  String showingLatestVisits(int limit);

  /// No description provided for @blocked.
  ///
  /// In en, this message translates to:
  /// **'Blocked'**
  String get blocked;

  /// No description provided for @allowed.
  ///
  /// In en, this message translates to:
  /// **'Allowed'**
  String get allowed;

  /// No description provided for @dayTooltip.
  ///
  /// In en, this message translates to:
  /// **'{date}: {minutes} min'**
  String dayTooltip(String date, int minutes);

  /// No description provided for @scanQr.
  ///
  /// In en, this message translates to:
  /// **'Scan this QR code with OSRA Kids.'**
  String get scanQr;

  /// No description provided for @typeSixDigit.
  ///
  /// In en, this message translates to:
  /// **'If the camera cannot scan it, type the 6-digit code below on the child device.'**
  String get typeSixDigit;

  /// No description provided for @codeExpired.
  ///
  /// In en, this message translates to:
  /// **'Code expired'**
  String get codeExpired;

  /// No description provided for @generateNewCode.
  ///
  /// In en, this message translates to:
  /// **'Generate a new code to keep pairing.'**
  String get generateNewCode;

  /// No description provided for @pairingQrSemantics.
  ///
  /// In en, this message translates to:
  /// **'Pairing QR code for {code}'**
  String pairingQrSemantics(String code);

  /// No description provided for @expiresIn.
  ///
  /// In en, this message translates to:
  /// **'Expires in {time}'**
  String expiresIn(String time);

  /// No description provided for @regenerate.
  ///
  /// In en, this message translates to:
  /// **'Regenerate'**
  String get regenerate;

  /// No description provided for @copyCode.
  ///
  /// In en, this message translates to:
  /// **'Copy code'**
  String get copyCode;

  /// No description provided for @codeCopied.
  ///
  /// In en, this message translates to:
  /// **'Code copied'**
  String get codeCopied;

  /// No description provided for @codeWorksOnce.
  ///
  /// In en, this message translates to:
  /// **'{minutes, plural, =1{The code works once and expires after 1 minute.} other{The code works once and expires after {minutes} minutes.}}'**
  String codeWorksOnce(int minutes);

  /// No description provided for @pairCodeError.
  ///
  /// In en, this message translates to:
  /// **'The server did not return a usable pairing code. Try Regenerate.'**
  String get pairCodeError;

  /// No description provided for @pairCreateError.
  ///
  /// In en, this message translates to:
  /// **'Could not create a pairing code. Check the connection and try again.'**
  String get pairCreateError;

  /// No description provided for @pairConsentError.
  ///
  /// In en, this message translates to:
  /// **'The server needs parental consent for this child before it can create a pairing code. Go back and add the child again, then retry.'**
  String get pairConsentError;

  /// No description provided for @pairClaimTitle.
  ///
  /// In en, this message translates to:
  /// **'A device is asking to join'**
  String get pairClaimTitle;

  /// No description provided for @pairClaimBody.
  ///
  /// In en, this message translates to:
  /// **'{device} wants to be paired. Allow it only if it is the device in front of you.'**
  String pairClaimBody(String device);

  /// No description provided for @pairClaimDeny.
  ///
  /// In en, this message translates to:
  /// **'Deny'**
  String get pairClaimDeny;

  /// No description provided for @pairClaimAllowed.
  ///
  /// In en, this message translates to:
  /// **'Allowed. The phone is finishing pairing…'**
  String get pairClaimAllowed;

  /// No description provided for @pairClaimPaired.
  ///
  /// In en, this message translates to:
  /// **'{device} is paired.'**
  String pairClaimPaired(String device);

  /// No description provided for @pairClaimDenied.
  ///
  /// In en, this message translates to:
  /// **'Declined. Make a new code to pair a phone.'**
  String get pairClaimDenied;

  /// No description provided for @pairClaimError.
  ///
  /// In en, this message translates to:
  /// **'That did not go through. Try again.'**
  String get pairClaimError;

  /// No description provided for @pairClaimDataCleared.
  ///
  /// In en, this message translates to:
  /// **'OSRA Kids\' data was cleared on this phone, so it lost its protection. Allow it only if you expected this.'**
  String get pairClaimDataCleared;

  /// No description provided for @appearanceTitle.
  ///
  /// In en, this message translates to:
  /// **'Appearance'**
  String get appearanceTitle;

  /// No description provided for @themeLabel.
  ///
  /// In en, this message translates to:
  /// **'Theme'**
  String get themeLabel;

  /// No description provided for @appearanceDesc.
  ///
  /// In en, this message translates to:
  /// **'System follows this device. Light or Dark overrides it for OSRA only.'**
  String get appearanceDesc;

  /// No description provided for @followingDevice.
  ///
  /// In en, this message translates to:
  /// **'Following the device (currently {mode}).'**
  String followingDevice(String mode);

  /// No description provided for @lightAlwaysOn.
  ///
  /// In en, this message translates to:
  /// **'Light theme is always on.'**
  String get lightAlwaysOn;

  /// No description provided for @darkAlwaysOn.
  ///
  /// In en, this message translates to:
  /// **'Dark theme is always on.'**
  String get darkAlwaysOn;

  /// No description provided for @languageLabel.
  ///
  /// In en, this message translates to:
  /// **'Language'**
  String get languageLabel;

  /// No description provided for @languageDesc.
  ///
  /// In en, this message translates to:
  /// **'System follows this device. Choose a language to change it in OSRA only.'**
  String get languageDesc;

  /// No description provided for @followingLanguage.
  ///
  /// In en, this message translates to:
  /// **'Following the device (currently {language}).'**
  String followingLanguage(String language);

  /// No description provided for @englishAlwaysOn.
  ///
  /// In en, this message translates to:
  /// **'English is always on.'**
  String get englishAlwaysOn;

  /// No description provided for @arabicAlwaysOn.
  ///
  /// In en, this message translates to:
  /// **'Arabic is always on.'**
  String get arabicAlwaysOn;

  /// No description provided for @monitoring.
  ///
  /// In en, this message translates to:
  /// **'Monitoring'**
  String get monitoring;

  /// No description provided for @monitoringSaved.
  ///
  /// In en, this message translates to:
  /// **'Monitoring saved'**
  String get monitoringSaved;

  /// No description provided for @saveFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t save changes. Check your connection and try again.'**
  String get saveFailed;

  /// No description provided for @saveFailedServer.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t save your changes. Your changes are still here — try again.'**
  String get saveFailedServer;

  /// Shown on another page after the request to pause the internet for {child} failed. The button beside it is unsavedChildChangeOpen.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t pause the internet for {child}.'**
  String unsentChildPause(String child);

  /// Shown on another page after the request to resume the internet for {child} failed. The button beside it is unsavedChildChangeOpen.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t resume the internet for {child}.'**
  String unsentChildResume(String child);

  /// Shown on another page after a save for {child} failed. {child} is the child's name.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t save your change for {child}.'**
  String unsavedChildChange(String child);

  /// Button beside unsavedChildChange. Opens that child's page.
  ///
  /// In en, this message translates to:
  /// **'Open'**
  String get unsavedChildChangeOpen;

  /// No description provided for @saveMonitoring.
  ///
  /// In en, this message translates to:
  /// **'Save monitoring'**
  String get saveMonitoring;

  /// No description provided for @concerns.
  ///
  /// In en, this message translates to:
  /// **'Concerns'**
  String get concerns;

  /// No description provided for @flagVoteQuestion.
  ///
  /// In en, this message translates to:
  /// **'Was OSRA right to flag this?'**
  String get flagVoteQuestion;

  /// No description provided for @flagVoteConcerning.
  ///
  /// In en, this message translates to:
  /// **'Concerning'**
  String get flagVoteConcerning;

  /// No description provided for @flagVoteNotConcerning.
  ///
  /// In en, this message translates to:
  /// **'Not concerning'**
  String get flagVoteNotConcerning;

  /// No description provided for @flagVoteHelp.
  ///
  /// In en, this message translates to:
  /// **'Your answer helps OSRA check messages better.'**
  String get flagVoteHelp;

  /// No description provided for @ownerPresenceBody.
  ///
  /// In en, this message translates to:
  /// **'Unlock to save changes to your family\'s settings.'**
  String get ownerPresenceBody;

  /// No description provided for @ownerPresenceCancelled.
  ///
  /// In en, this message translates to:
  /// **'Nothing was changed. Confirm it\'s you to save.'**
  String get ownerPresenceCancelled;

  /// No description provided for @ownerPresenceNoLockTitle.
  ///
  /// In en, this message translates to:
  /// **'Set a screen lock first'**
  String get ownerPresenceNoLockTitle;

  /// No description provided for @ownerPresenceNoLockBody.
  ///
  /// In en, this message translates to:
  /// **'To keep your family\'s settings safe, OSRA only saves changes after you unlock this phone. Add a PIN, pattern, fingerprint or face unlock in Settings, then come back.'**
  String get ownerPresenceNoLockBody;

  /// No description provided for @flagVoteThanks.
  ///
  /// In en, this message translates to:
  /// **'Thanks, noted'**
  String get flagVoteThanks;

  /// No description provided for @socialMuteSenderMuted.
  ///
  /// In en, this message translates to:
  /// **'Repeat text message alerts from this sender are muted.'**
  String get socialMuteSenderMuted;

  /// No description provided for @socialMuteTemplateSuppressed.
  ///
  /// In en, this message translates to:
  /// **'Alerts for messages matching this one from this sender are muted for 7 days.'**
  String get socialMuteTemplateSuppressed;

  /// No description provided for @socialMuteNone.
  ///
  /// In en, this message translates to:
  /// **'Thanks, your answer was saved. No alerts were muted.'**
  String get socialMuteNone;

  /// No description provided for @flagVoteBy.
  ///
  /// In en, this message translates to:
  /// **'{name}: {vote}'**
  String flagVoteBy(String name, String vote);

  /// No description provided for @flagVoteA11yConcerning.
  ///
  /// In en, this message translates to:
  /// **'Mark as concerning'**
  String get flagVoteA11yConcerning;

  /// No description provided for @flagVoteA11yNotConcerning.
  ///
  /// In en, this message translates to:
  /// **'Mark as not concerning'**
  String get flagVoteA11yNotConcerning;

  /// No description provided for @flagVoteClear.
  ///
  /// In en, this message translates to:
  /// **'Clear vote'**
  String get flagVoteClear;

  /// No description provided for @flagVoteCleared.
  ///
  /// In en, this message translates to:
  /// **'Vote cleared'**
  String get flagVoteCleared;

  /// No description provided for @flagVoteA11yClear.
  ///
  /// In en, this message translates to:
  /// **'Clear your vote on this message'**
  String get flagVoteA11yClear;

  /// No description provided for @vaultTrustCopy.
  ///
  /// In en, this message translates to:
  /// **'Excerpts travel over an encrypted connection and are stored encrypted on OSRA\'s servers.'**
  String get vaultTrustCopy;

  /// No description provided for @noConcernsDetected.
  ///
  /// In en, this message translates to:
  /// **'No concerns detected'**
  String get noConcernsDetected;

  /// No description provided for @unknownContact.
  ///
  /// In en, this message translates to:
  /// **'Unknown contact'**
  String get unknownContact;

  /// No description provided for @unknownApp.
  ///
  /// In en, this message translates to:
  /// **'Unknown app'**
  String get unknownApp;

  /// No description provided for @noPreviewAvailable.
  ///
  /// In en, this message translates to:
  /// **'No preview available'**
  String get noPreviewAvailable;

  /// No description provided for @viewInDecryptionVault.
  ///
  /// In en, this message translates to:
  /// **'See details'**
  String get viewInDecryptionVault;

  /// No description provided for @socialMessage.
  ///
  /// In en, this message translates to:
  /// **'Social message'**
  String get socialMessage;

  /// No description provided for @callsAndTexts.
  ///
  /// In en, this message translates to:
  /// **'Phone calls & texts'**
  String get callsAndTexts;

  /// No description provided for @iosNoCallMonitoring.
  ///
  /// In en, this message translates to:
  /// **'iOS does not support phone-call or text monitoring.'**
  String get iosNoCallMonitoring;

  /// No description provided for @noCallsOrTexts.
  ///
  /// In en, this message translates to:
  /// **'No phone calls or texts yet'**
  String get noCallsOrTexts;

  /// No description provided for @activityLockRow.
  ///
  /// In en, this message translates to:
  /// **'Device locked'**
  String get activityLockRow;

  /// No description provided for @activityLockRowDetail.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{The lock screen did not come up} =1{The lock screen came up once} other{The lock screen came up {count} times}}'**
  String activityLockRowDetail(int count);

  /// No description provided for @unknownNumber.
  ///
  /// In en, this message translates to:
  /// **'Unknown number'**
  String get unknownNumber;

  /// No description provided for @trustedContacts.
  ///
  /// In en, this message translates to:
  /// **'Trusted contacts'**
  String get trustedContacts;

  /// No description provided for @trustedContactsDesc.
  ///
  /// In en, this message translates to:
  /// **'Numbers here never raise social concerns.'**
  String get trustedContactsDesc;

  /// No description provided for @phoneNumberLabel.
  ///
  /// In en, this message translates to:
  /// **'Phone number'**
  String get phoneNumberLabel;

  /// No description provided for @saveAllowlist.
  ///
  /// In en, this message translates to:
  /// **'Save allowlist'**
  String get saveAllowlist;

  /// No description provided for @allowlistSaved.
  ///
  /// In en, this message translates to:
  /// **'Allowlist saved'**
  String get allowlistSaved;

  /// No description provided for @relativeJustNow.
  ///
  /// In en, this message translates to:
  /// **'just now'**
  String get relativeJustNow;

  /// No description provided for @relativeMinutesAgo.
  ///
  /// In en, this message translates to:
  /// **'{count}m ago'**
  String relativeMinutesAgo(int count);

  /// No description provided for @relativeHoursAgo.
  ///
  /// In en, this message translates to:
  /// **'{count}h ago'**
  String relativeHoursAgo(int count);

  /// No description provided for @alertChildLabel.
  ///
  /// In en, this message translates to:
  /// **'Child: {name}'**
  String alertChildLabel(String name);

  /// No description provided for @relativeOverHoursAgo.
  ///
  /// In en, this message translates to:
  /// **'more than {count}h ago'**
  String relativeOverHoursAgo(int count);

  /// No description provided for @relativeDaysAgo.
  ///
  /// In en, this message translates to:
  /// **'{count}d ago'**
  String relativeDaysAgo(int count);

  /// No description provided for @decryptedVaultContent.
  ///
  /// In en, this message translates to:
  /// **'Message'**
  String get decryptedVaultContent;

  /// No description provided for @encryptedFamilyVault.
  ///
  /// In en, this message translates to:
  /// **'Stored encrypted'**
  String get encryptedFamilyVault;

  /// No description provided for @decryptedContent.
  ///
  /// In en, this message translates to:
  /// **'Excerpt'**
  String get decryptedContent;

  /// No description provided for @copy.
  ///
  /// In en, this message translates to:
  /// **'Copy'**
  String get copy;

  /// No description provided for @contentCopied.
  ///
  /// In en, this message translates to:
  /// **'Content copied to clipboard'**
  String get contentCopied;

  /// No description provided for @noPreviewContent.
  ///
  /// In en, this message translates to:
  /// **'No preview content available'**
  String get noPreviewContent;

  /// No description provided for @detectedConcernTypes.
  ///
  /// In en, this message translates to:
  /// **'Detected concern types'**
  String get detectedConcernTypes;

  /// No description provided for @commandDeliveryTitle.
  ///
  /// In en, this message translates to:
  /// **'Command delivery'**
  String get commandDeliveryTitle;

  /// No description provided for @couldNotLoadChild.
  ///
  /// In en, this message translates to:
  /// **'Could not load this child'**
  String get couldNotLoadChild;

  /// No description provided for @noDevicesForChild.
  ///
  /// In en, this message translates to:
  /// **'No devices registered for this child'**
  String get noDevicesForChild;

  /// No description provided for @deliveryExplanation.
  ///
  /// In en, this message translates to:
  /// **'A command is confirmed only when the child device reports back. Delivered means the device collected it; it has not confirmed it ran.'**
  String get deliveryExplanation;

  /// No description provided for @couldNotLoadCommandHistory.
  ///
  /// In en, this message translates to:
  /// **'Could not load command history. Check your connection and try again.'**
  String get couldNotLoadCommandHistory;

  /// No description provided for @createdEvent.
  ///
  /// In en, this message translates to:
  /// **'Created {time}'**
  String createdEvent(String time);

  /// No description provided for @deliveredEvent.
  ///
  /// In en, this message translates to:
  /// **'Delivered {time}'**
  String deliveredEvent(String time);

  /// No description provided for @confirmedEvent.
  ///
  /// In en, this message translates to:
  /// **'Confirmed {time}'**
  String confirmedEvent(String time);

  /// No description provided for @mfaMenu.
  ///
  /// In en, this message translates to:
  /// **'Two-step verification'**
  String get mfaMenu;

  /// No description provided for @mfaSettingsTitle.
  ///
  /// In en, this message translates to:
  /// **'Two-step verification'**
  String get mfaSettingsTitle;

  /// No description provided for @mfaStatusOn.
  ///
  /// In en, this message translates to:
  /// **'On'**
  String get mfaStatusOn;

  /// No description provided for @mfaStatusOff.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get mfaStatusOff;

  /// No description provided for @mfaSettingsStatusOn.
  ///
  /// In en, this message translates to:
  /// **'Two-step verification is on.'**
  String get mfaSettingsStatusOn;

  /// No description provided for @mfaSettingsStatusOff.
  ///
  /// In en, this message translates to:
  /// **'Two-step verification is off.'**
  String get mfaSettingsStatusOff;

  /// No description provided for @mfaSettingsExplanation.
  ///
  /// In en, this message translates to:
  /// **'When it is on, signing in needs a code from your authenticator app as well as your password.'**
  String get mfaSettingsExplanation;

  /// No description provided for @mfaSetupAuthenticator.
  ///
  /// In en, this message translates to:
  /// **'Set up authenticator'**
  String get mfaSetupAuthenticator;

  /// No description provided for @mfaReplaceAuthenticator.
  ///
  /// In en, this message translates to:
  /// **'Replace authenticator'**
  String get mfaReplaceAuthenticator;

  /// No description provided for @mfaRecoveryCodesTitle.
  ///
  /// In en, this message translates to:
  /// **'Recovery codes'**
  String get mfaRecoveryCodesTitle;

  /// No description provided for @mfaRecoveryCodesExplanation.
  ///
  /// In en, this message translates to:
  /// **'Ten single-use codes. Each one lets you sign in once if you lose your authenticator.'**
  String get mfaRecoveryCodesExplanation;

  /// No description provided for @mfaRegenerateCodes.
  ///
  /// In en, this message translates to:
  /// **'Generate new recovery codes'**
  String get mfaRegenerateCodes;

  /// No description provided for @mfaRegenerateWarning.
  ///
  /// In en, this message translates to:
  /// **'Generating new codes replaces the old ones. The old codes stop working immediately.'**
  String get mfaRegenerateWarning;

  /// No description provided for @mfaSessionNotice.
  ///
  /// In en, this message translates to:
  /// **'Your session ended when two-step verification was turned on. Sign in again with your new authenticator.'**
  String get mfaSessionNotice;

  /// No description provided for @forgotPasswordLink.
  ///
  /// In en, this message translates to:
  /// **'Forgot password?'**
  String get forgotPasswordLink;

  /// No description provided for @forgotPasswordTitle.
  ///
  /// In en, this message translates to:
  /// **'Reset your password'**
  String get forgotPasswordTitle;

  /// No description provided for @forgotPasswordIntro.
  ///
  /// In en, this message translates to:
  /// **'Enter the email for your account. We\'ll send you a link to choose a new password. The link works for 15 minutes.'**
  String get forgotPasswordIntro;

  /// No description provided for @forgotPasswordSubmit.
  ///
  /// In en, this message translates to:
  /// **'Send link'**
  String get forgotPasswordSubmit;

  /// No description provided for @forgotPasswordSent.
  ///
  /// In en, this message translates to:
  /// **'If an account uses this email, a link to choose a new password is on its way. Check your inbox and spam folder.'**
  String get forgotPasswordSent;

  /// No description provided for @forgotPasswordBackToSignIn.
  ///
  /// In en, this message translates to:
  /// **'Back to sign in'**
  String get forgotPasswordBackToSignIn;

  /// No description provided for @forgotPasswordEmailRequired.
  ///
  /// In en, this message translates to:
  /// **'Enter your email.'**
  String get forgotPasswordEmailRequired;

  /// No description provided for @forgotPasswordInvalidEmail.
  ///
  /// In en, this message translates to:
  /// **'Check the email address and try again.'**
  String get forgotPasswordInvalidEmail;

  /// No description provided for @forgotPasswordUnavailable.
  ///
  /// In en, this message translates to:
  /// **'We couldn\'t send the link right now. Try again in a minute.'**
  String get forgotPasswordUnavailable;

  /// No description provided for @forgotPasswordNetwork.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t reach OSRA. Check your connection and try again.'**
  String get forgotPasswordNetwork;

  /// No description provided for @mfaEnabledOtherDevicesSignedOut.
  ///
  /// In en, this message translates to:
  /// **'Two-step verification is on. Your other devices were signed out.'**
  String get mfaEnabledOtherDevicesSignedOut;

  /// No description provided for @mfaReauthTitle.
  ///
  /// In en, this message translates to:
  /// **'Confirm it is you'**
  String get mfaReauthTitle;

  /// No description provided for @mfaReauthCode.
  ///
  /// In en, this message translates to:
  /// **'Authenticator code'**
  String get mfaReauthCode;

  /// No description provided for @mfaReauthRequired.
  ///
  /// In en, this message translates to:
  /// **'Enter your password or a current authenticator code.'**
  String get mfaReauthRequired;

  /// No description provided for @mfaReauthFailed.
  ///
  /// In en, this message translates to:
  /// **'That password or code was not accepted.'**
  String get mfaReauthFailed;

  /// No description provided for @mfaReauthBoth.
  ///
  /// In en, this message translates to:
  /// **'Enter your password and a current authenticator code.'**
  String get mfaReauthBoth;

  /// Re-authentication dialog before new recovery codes, for a parent with no authenticator app: only the account password is asked (osra-security#150 hardening).
  ///
  /// In en, this message translates to:
  /// **'Enter your account password to create new recovery codes.'**
  String get mfaReauthPasswordExplanation;

  /// No description provided for @mfaReauthPasswordRequired.
  ///
  /// In en, this message translates to:
  /// **'Enter your password.'**
  String get mfaReauthPasswordRequired;

  /// No description provided for @mfaReauthPasswordFailed.
  ///
  /// In en, this message translates to:
  /// **'That password was not accepted.'**
  String get mfaReauthPasswordFailed;

  /// No description provided for @mfaEnrollTitle.
  ///
  /// In en, this message translates to:
  /// **'Set up two-step verification'**
  String get mfaEnrollTitle;

  /// No description provided for @mfaEnrollIntro.
  ///
  /// In en, this message translates to:
  /// **'Scan this code with an authenticator app, then enter the six-digit code it shows.'**
  String get mfaEnrollIntro;

  /// No description provided for @mfaEnrollManual.
  ///
  /// In en, this message translates to:
  /// **'Cannot scan? Enter this key in the app:'**
  String get mfaEnrollManual;

  /// No description provided for @mfaSecretCopied.
  ///
  /// In en, this message translates to:
  /// **'Key copied'**
  String get mfaSecretCopied;

  /// No description provided for @mfaSecretSemantics.
  ///
  /// In en, this message translates to:
  /// **'Authenticator setup key'**
  String get mfaSecretSemantics;

  /// No description provided for @mfaEnrollAfterRecovery.
  ///
  /// In en, this message translates to:
  /// **'Set up a new authenticator for this account. Until you verify it, two-step verification stays off.'**
  String get mfaEnrollAfterRecovery;

  /// No description provided for @mfaCodeFieldLabel.
  ///
  /// In en, this message translates to:
  /// **'Six-digit code'**
  String get mfaCodeFieldLabel;

  /// No description provided for @mfaVerify.
  ///
  /// In en, this message translates to:
  /// **'Turn on two-step verification'**
  String get mfaVerify;

  /// No description provided for @mfaVerifying.
  ///
  /// In en, this message translates to:
  /// **'Checking…'**
  String get mfaVerifying;

  /// No description provided for @mfaInvalidCode.
  ///
  /// In en, this message translates to:
  /// **'That code was not accepted. Check the clock on your phone and try the next code.'**
  String get mfaInvalidCode;

  /// No description provided for @mfaNotEnrolled.
  ///
  /// In en, this message translates to:
  /// **'This setup no longer works. Start again.'**
  String get mfaNotEnrolled;

  /// No description provided for @mfaSessionError.
  ///
  /// In en, this message translates to:
  /// **'Your session ended. Sign in again and retry.'**
  String get mfaSessionError;

  /// No description provided for @mfaRecoveryExpired.
  ///
  /// In en, this message translates to:
  /// **'This recovery session has ended. Start recovery again.'**
  String get mfaRecoveryExpired;

  /// No description provided for @mfaTooManyAttempts.
  ///
  /// In en, this message translates to:
  /// **'Too many attempts. Wait a minute and try again.'**
  String get mfaTooManyAttempts;

  /// No description provided for @mfaNetworkError.
  ///
  /// In en, this message translates to:
  /// **'Can\'t reach OSRA. Check your internet connection and try again.'**
  String get mfaNetworkError;

  /// No description provided for @mfaRequestFailed.
  ///
  /// In en, this message translates to:
  /// **'That did not work. Try again.'**
  String get mfaRequestFailed;

  /// No description provided for @mfaEnrollError.
  ///
  /// In en, this message translates to:
  /// **'Could not create an authenticator key. Try again.'**
  String get mfaEnrollError;

  /// No description provided for @mfaNoRecoveryCodes.
  ///
  /// In en, this message translates to:
  /// **'The server did not return recovery codes. Try again before leaving this screen.'**
  String get mfaNoRecoveryCodes;

  /// No description provided for @mfaCodesTitle.
  ///
  /// In en, this message translates to:
  /// **'Save your recovery codes'**
  String get mfaCodesTitle;

  /// No description provided for @mfaCodesIntro.
  ///
  /// In en, this message translates to:
  /// **'These ten codes will not be shown again. Write them down or copy them somewhere safe.'**
  String get mfaCodesIntro;

  /// No description provided for @mfaCopyAllCodes.
  ///
  /// In en, this message translates to:
  /// **'Copy all codes'**
  String get mfaCopyAllCodes;

  /// No description provided for @mfaCodesCopied.
  ///
  /// In en, this message translates to:
  /// **'Recovery codes copied'**
  String get mfaCodesCopied;

  /// No description provided for @mfaCodesSavedCheckbox.
  ///
  /// In en, this message translates to:
  /// **'I have saved these codes'**
  String get mfaCodesSavedCheckbox;

  /// No description provided for @mfaCodesConfirm.
  ///
  /// In en, this message translates to:
  /// **'I have saved these codes'**
  String get mfaCodesConfirm;

  /// No description provided for @mfaCodesLeaveTitle.
  ///
  /// In en, this message translates to:
  /// **'Leave without saving?'**
  String get mfaCodesLeaveTitle;

  /// No description provided for @mfaCodesLeaveBody.
  ///
  /// In en, this message translates to:
  /// **'These codes cannot be shown again. If you leave now, you will have to generate a new batch from settings.'**
  String get mfaCodesLeaveBody;

  /// No description provided for @mfaCodesStay.
  ///
  /// In en, this message translates to:
  /// **'Stay'**
  String get mfaCodesStay;

  /// No description provided for @mfaCodesLeave.
  ///
  /// In en, this message translates to:
  /// **'Leave anyway'**
  String get mfaCodesLeave;

  /// No description provided for @mfaCodesIssuedAt.
  ///
  /// In en, this message translates to:
  /// **'Created {date}'**
  String mfaCodesIssuedAt(String date);

  /// No description provided for @mfaRecoveryCodeSemantics.
  ///
  /// In en, this message translates to:
  /// **'Recovery code {index}'**
  String mfaRecoveryCodeSemantics(int index);

  /// No description provided for @mfaRecoveryLink.
  ///
  /// In en, this message translates to:
  /// **'Lost your authenticator?'**
  String get mfaRecoveryLink;

  /// No description provided for @mfaRecoveryTitle.
  ///
  /// In en, this message translates to:
  /// **'Recover your account'**
  String get mfaRecoveryTitle;

  /// No description provided for @mfaRecoveryIntro.
  ///
  /// In en, this message translates to:
  /// **'Enter the email, password and one unused recovery code for this account. This turns off two-step verification so you can set it up again.'**
  String get mfaRecoveryIntro;

  /// No description provided for @mfaRecoveryCodeLabel.
  ///
  /// In en, this message translates to:
  /// **'Recovery code'**
  String get mfaRecoveryCodeLabel;

  /// No description provided for @mfaRecoveryCodeHint.
  ///
  /// In en, this message translates to:
  /// **'XXXX-XXXX-XXXX-XXXX'**
  String get mfaRecoveryCodeHint;

  /// No description provided for @mfaRecoverySubmit.
  ///
  /// In en, this message translates to:
  /// **'Recover account'**
  String get mfaRecoverySubmit;

  /// No description provided for @mfaRecoveryInvalid.
  ///
  /// In en, this message translates to:
  /// **'The email, password or recovery code is incorrect.'**
  String get mfaRecoveryInvalid;

  /// No description provided for @mfaRecoveryNoToken.
  ///
  /// In en, this message translates to:
  /// **'The server did not return a recovery session. Try again.'**
  String get mfaRecoveryNoToken;

  /// No description provided for @mfaFieldsRequired.
  ///
  /// In en, this message translates to:
  /// **'Fill in email, password and recovery code.'**
  String get mfaFieldsRequired;

  /// No description provided for @onboardingWelcomeTitle.
  ///
  /// In en, this message translates to:
  /// **'Welcome to OSRA'**
  String get onboardingWelcomeTitle;

  /// No description provided for @onboardingWelcomeBody.
  ///
  /// In en, this message translates to:
  /// **'Set up protection for your child in three short steps. It takes about five minutes.'**
  String get onboardingWelcomeBody;

  /// No description provided for @onboardingGetStarted.
  ///
  /// In en, this message translates to:
  /// **'Get started'**
  String get onboardingGetStarted;

  /// No description provided for @onboardingSignInTitle.
  ///
  /// In en, this message translates to:
  /// **'Sign in or create an account'**
  String get onboardingSignInTitle;

  /// No description provided for @onboardingSignInBody.
  ///
  /// In en, this message translates to:
  /// **'This account controls your child\'s protection. Sign in, or create your family account below.'**
  String get onboardingSignInBody;

  /// No description provided for @onboardingWrongPassword.
  ///
  /// In en, this message translates to:
  /// **'The email or password is incorrect. Check it and try again.'**
  String get onboardingWrongPassword;

  /// No description provided for @onboardingInvalidMfaCode.
  ///
  /// In en, this message translates to:
  /// **'That authentication code was not accepted. Check the code and try again.'**
  String get onboardingInvalidMfaCode;

  /// No description provided for @onboardingNoNetwork.
  ///
  /// In en, this message translates to:
  /// **'Can\'t reach OSRA. Check your internet connection and try again.'**
  String get onboardingNoNetwork;

  /// No description provided for @onboardingChildTitle.
  ///
  /// In en, this message translates to:
  /// **'Add your child'**
  String get onboardingChildTitle;

  /// No description provided for @onboardingChildIntro.
  ///
  /// In en, this message translates to:
  /// **'Enter your child\'s name and date of birth. Choose how you gave parental consent — the server requires consent before a child can be added.'**
  String get onboardingChildIntro;

  /// No description provided for @onboardingChildNameRequired.
  ///
  /// In en, this message translates to:
  /// **'Enter your child\'s name.'**
  String get onboardingChildNameRequired;

  /// No description provided for @onboardingAddChildContinue.
  ///
  /// In en, this message translates to:
  /// **'Add child and continue'**
  String get onboardingAddChildContinue;

  /// No description provided for @onboardingChildPrivacy.
  ///
  /// In en, this message translates to:
  /// **'Your child\'s name and date of birth are stored on OSRA\'s servers. The name is used only for protection and reports. The date of birth is used only to apply age rules and to end protection when your child becomes an adult.'**
  String get onboardingChildPrivacy;

  /// No description provided for @onboardingExistingChildren.
  ///
  /// In en, this message translates to:
  /// **'Your account already has children. Continue to pair a device.'**
  String get onboardingExistingChildren;

  /// No description provided for @onboardingConsentRequired.
  ///
  /// In en, this message translates to:
  /// **'The server needs parental consent for this child. Check the consent details and try again.'**
  String get onboardingConsentRequired;

  /// No description provided for @onboardingOwnerOnly.
  ///
  /// In en, this message translates to:
  /// **'Only the family owner can add a child. Sign in with the owner account or ask the owner to add this child.'**
  String get onboardingOwnerOnly;

  /// No description provided for @onboardingChildInvalid.
  ///
  /// In en, this message translates to:
  /// **'The server could not add this child. Check the name and date of birth, then try again.'**
  String get onboardingChildInvalid;

  /// No description provided for @onboardingChildFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not add your child. Check your connection and try again.'**
  String get onboardingChildFailed;

  /// No description provided for @onboardingLeaveTitle.
  ///
  /// In en, this message translates to:
  /// **'Go back to sign in?'**
  String get onboardingLeaveTitle;

  /// No description provided for @onboardingLeaveBody.
  ///
  /// In en, this message translates to:
  /// **'You will be signed out. Anything you have already added stays on your account.'**
  String get onboardingLeaveBody;

  /// No description provided for @onboardingLeaveStay.
  ///
  /// In en, this message translates to:
  /// **'Stay'**
  String get onboardingLeaveStay;

  /// No description provided for @onboardingLeaveConfirm.
  ///
  /// In en, this message translates to:
  /// **'Sign out'**
  String get onboardingLeaveConfirm;

  /// No description provided for @onboardingPairTitle.
  ///
  /// In en, this message translates to:
  /// **'Pair their device'**
  String get onboardingPairTitle;

  /// No description provided for @onboardingPairIntro.
  ///
  /// In en, this message translates to:
  /// **'Open OSRA Kids on {childName}\'s phone and choose Pair with a code.'**
  String onboardingPairIntro(String childName);

  /// No description provided for @onboardingPairSteps.
  ///
  /// In en, this message translates to:
  /// **'Scan this QR code, or type the six digits below if the camera cannot scan it. You do not need to give your password to the person holding the phone.'**
  String get onboardingPairSteps;

  /// No description provided for @onboardingPairConfirm.
  ///
  /// In en, this message translates to:
  /// **'My child has finished pairing'**
  String get onboardingPairConfirm;

  /// No description provided for @onboardingPairWaiting.
  ///
  /// In en, this message translates to:
  /// **'Not paired yet. Ask your child to finish on their phone, then tap again.'**
  String get onboardingPairWaiting;

  /// No description provided for @onboardingPairCheckFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not check the pairing yet. Check your connection and tap again.'**
  String get onboardingPairCheckFailed;

  /// No description provided for @onboardingPairLater.
  ///
  /// In en, this message translates to:
  /// **'Set up later'**
  String get onboardingPairLater;

  /// No description provided for @onboardingPairLaterNote.
  ///
  /// In en, this message translates to:
  /// **'You can pair from the dashboard whenever the phone is ready. Protection starts after pairing.'**
  String get onboardingPairLaterNote;

  /// No description provided for @pairingCodeSemantics.
  ///
  /// In en, this message translates to:
  /// **'Pairing code {code}'**
  String pairingCodeSemantics(String code);

  /// No description provided for @onboardingDoneStepTitle.
  ///
  /// In en, this message translates to:
  /// **'Setup'**
  String get onboardingDoneStepTitle;

  /// No description provided for @onboardingDoneTitle.
  ///
  /// In en, this message translates to:
  /// **'You\'re all set'**
  String get onboardingDoneTitle;

  /// No description provided for @onboardingDoneBody.
  ///
  /// In en, this message translates to:
  /// **'Your child is added and their device is paired. Open the dashboard to see their status.'**
  String get onboardingDoneBody;

  /// No description provided for @onboardingDonePendingTitle.
  ///
  /// In en, this message translates to:
  /// **'One step left'**
  String get onboardingDonePendingTitle;

  /// No description provided for @onboardingDonePendingBody.
  ///
  /// In en, this message translates to:
  /// **'Your child is added, but their phone is not paired yet. You can pair it any time from the dashboard.'**
  String get onboardingDonePendingBody;

  /// No description provided for @onboardingGoToDashboard.
  ///
  /// In en, this message translates to:
  /// **'Go to dashboard'**
  String get onboardingGoToDashboard;

  /// No description provided for @p06ProgressTitle.
  ///
  /// In en, this message translates to:
  /// **'Finish setting up {childName}\'s device'**
  String p06ProgressTitle(String childName);

  /// No description provided for @p06ProgressCount.
  ///
  /// In en, this message translates to:
  /// **'{confirmed} of {total} confirmed'**
  String p06ProgressCount(String confirmed, String total);

  /// No description provided for @p06ConfirmedOnPhone.
  ///
  /// In en, this message translates to:
  /// **'Confirmed'**
  String get p06ConfirmedOnPhone;

  /// No description provided for @p06WaitingForPhone.
  ///
  /// In en, this message translates to:
  /// **'Waiting'**
  String get p06WaitingForPhone;

  /// No description provided for @p06ShowMeHow.
  ///
  /// In en, this message translates to:
  /// **'Show me how'**
  String get p06ShowMeHow;

  /// No description provided for @p06GuideTitle.
  ///
  /// In en, this message translates to:
  /// **'Finish these steps on {childName}\'s device'**
  String p06GuideTitle(String childName);

  /// No description provided for @p06GuideBody.
  ///
  /// In en, this message translates to:
  /// **'Open OSRA Kids on {childName}\'s device and allow each item there. This screen updates by itself as each one is confirmed.'**
  String p06GuideBody(String childName);

  /// No description provided for @p06BatteryWarning.
  ///
  /// In en, this message translates to:
  /// **'This phone may stop OSRA Kids to save battery. Allow OSRA Kids to run in the background.'**
  String get p06BatteryWarning;

  /// No description provided for @p06AdminWarning.
  ///
  /// In en, this message translates to:
  /// **'{childName}\'s account on this computer is an administrator, so it can turn OSRA off. Use a standard account for full protection.'**
  String p06AdminWarning(String childName);

  /// No description provided for @p06NotYetIphone.
  ///
  /// In en, this message translates to:
  /// **'Not yet available on iPhone'**
  String get p06NotYetIphone;

  /// No description provided for @onboardingFinishSetupTitle.
  ///
  /// In en, this message translates to:
  /// **'Finish setting up'**
  String get onboardingFinishSetupTitle;

  /// No description provided for @onboardingFinishSetupBody.
  ///
  /// In en, this message translates to:
  /// **'Pair {childName}\'s phone to start protection.'**
  String onboardingFinishSetupBody(String childName);

  /// No description provided for @onboardingPairNow.
  ///
  /// In en, this message translates to:
  /// **'Pair now'**
  String get onboardingPairNow;

  /// No description provided for @consentRecordSummary.
  ///
  /// In en, this message translates to:
  /// **'Method, dates and withdrawal'**
  String get consentRecordSummary;

  /// No description provided for @consentStatusSubtitle.
  ///
  /// In en, this message translates to:
  /// **'What the server has on record for {childName}.'**
  String consentStatusSubtitle(String childName);

  /// No description provided for @consentStateActive.
  ///
  /// In en, this message translates to:
  /// **'Active'**
  String get consentStateActive;

  /// No description provided for @consentStateExpiring.
  ///
  /// In en, this message translates to:
  /// **'Expiring soon'**
  String get consentStateExpiring;

  /// No description provided for @consentStateExpired.
  ///
  /// In en, this message translates to:
  /// **'Expired'**
  String get consentStateExpired;

  /// No description provided for @consentStateRevoked.
  ///
  /// In en, this message translates to:
  /// **'Withdrawn'**
  String get consentStateRevoked;

  /// No description provided for @consentStateMismatch.
  ///
  /// In en, this message translates to:
  /// **'Wrong region'**
  String get consentStateMismatch;

  /// No description provided for @consentStateNone.
  ///
  /// In en, this message translates to:
  /// **'No consent record'**
  String get consentStateNone;

  /// No description provided for @consentStateActiveDetail.
  ///
  /// In en, this message translates to:
  /// **'Monitoring and data collection are allowed under this record.'**
  String get consentStateActiveDetail;

  /// No description provided for @consentStateExpiringDetail.
  ///
  /// In en, this message translates to:
  /// **'This record expires on {date}. Collection and alerts stop after that date unless consent is granted again.'**
  String consentStateExpiringDetail(String date);

  /// No description provided for @consentStateExpiredDetail.
  ///
  /// In en, this message translates to:
  /// **'This record expired on {date}. Monitoring and data collection are stopped until consent is granted again.'**
  String consentStateExpiredDetail(String date);

  /// No description provided for @consentStateRevokedDetail.
  ///
  /// In en, this message translates to:
  /// **'Consent was withdrawn on {date}. Monitoring and data collection are stopped until consent is granted again.'**
  String consentStateRevokedDetail(String date);

  /// No description provided for @consentStateMismatchDetail.
  ///
  /// In en, this message translates to:
  /// **'The record\'s jurisdiction ({record}) does not match your family region ({family}), so it cannot authorise monitoring.'**
  String consentStateMismatchDetail(String record, String family);

  /// No description provided for @consentStateNoneDetail.
  ///
  /// In en, this message translates to:
  /// **'No parental consent is on record for this child. Monitoring and data collection require an active record.'**
  String get consentStateNoneDetail;

  /// No description provided for @consentJurisdictionLabel.
  ///
  /// In en, this message translates to:
  /// **'Jurisdiction'**
  String get consentJurisdictionLabel;

  /// No description provided for @consentGrantedLabel.
  ///
  /// In en, this message translates to:
  /// **'Granted'**
  String get consentGrantedLabel;

  /// No description provided for @consentExpiryLabel.
  ///
  /// In en, this message translates to:
  /// **'Expires'**
  String get consentExpiryLabel;

  /// No description provided for @consentNoExpiry.
  ///
  /// In en, this message translates to:
  /// **'No expiry'**
  String get consentNoExpiry;

  /// No description provided for @consentThirdPartyLabel.
  ///
  /// In en, this message translates to:
  /// **'Third-party sharing'**
  String get consentThirdPartyLabel;

  /// No description provided for @consentSharingOn.
  ///
  /// In en, this message translates to:
  /// **'On'**
  String get consentSharingOn;

  /// No description provided for @consentSharingOff.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get consentSharingOff;

  /// No description provided for @consentRevokedLabel.
  ///
  /// In en, this message translates to:
  /// **'Withdrawn'**
  String get consentRevokedLabel;

  /// No description provided for @consentNotRevoked.
  ///
  /// In en, this message translates to:
  /// **'Not withdrawn'**
  String get consentNotRevoked;

  /// No description provided for @consentCurrentRecord.
  ///
  /// In en, this message translates to:
  /// **'Current record'**
  String get consentCurrentRecord;

  /// No description provided for @consentHistorySection.
  ///
  /// In en, this message translates to:
  /// **'Earlier records'**
  String get consentHistorySection;

  /// No description provided for @consentHistoryGranted.
  ///
  /// In en, this message translates to:
  /// **'{method} · granted {date}'**
  String consentHistoryGranted(String method, String date);

  /// No description provided for @consentHistoryRevoked.
  ///
  /// In en, this message translates to:
  /// **'withdrawn {date}'**
  String consentHistoryRevoked(String date);

  /// No description provided for @consentHistoryExpired.
  ///
  /// In en, this message translates to:
  /// **'expired {date}'**
  String consentHistoryExpired(String date);

  /// No description provided for @consentHistoryActive.
  ///
  /// In en, this message translates to:
  /// **'active'**
  String get consentHistoryActive;

  /// No description provided for @consentLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not load the consent record. Check your connection and try again.'**
  String get consentLoadFailed;

  /// No description provided for @consentGrantTitle.
  ///
  /// In en, this message translates to:
  /// **'Give consent again'**
  String get consentGrantTitle;

  /// No description provided for @consentGrantAction.
  ///
  /// In en, this message translates to:
  /// **'Grant consent'**
  String get consentGrantAction;

  /// No description provided for @consentGrantNote.
  ///
  /// In en, this message translates to:
  /// **'Monitoring stays stopped until a new consent record exists. Granting consent again resumes collection on this child\'s devices.'**
  String get consentGrantNote;

  /// No description provided for @consentGrantRegion.
  ///
  /// In en, this message translates to:
  /// **'Recorded with your family\'s region ({region}). A record from another region cannot authorise monitoring.'**
  String consentGrantRegion(String region);

  /// No description provided for @consentGrantDone.
  ///
  /// In en, this message translates to:
  /// **'Consent recorded. Monitoring resumes on this child\'s devices.'**
  String get consentGrantDone;

  /// No description provided for @consentGrantFailed.
  ///
  /// In en, this message translates to:
  /// **'Consent was not recorded. Check your connection and try again.'**
  String get consentGrantFailed;

  /// No description provided for @consentGrantForbidden.
  ///
  /// In en, this message translates to:
  /// **'Only the family owner can grant consent.'**
  String get consentGrantForbidden;

  /// No description provided for @consentGrantBusy.
  ///
  /// In en, this message translates to:
  /// **'Saving…'**
  String get consentGrantBusy;

  /// No description provided for @consentRenewTitle.
  ///
  /// In en, this message translates to:
  /// **'Renew consent'**
  String get consentRenewTitle;

  /// No description provided for @consentRenewNote.
  ///
  /// In en, this message translates to:
  /// **'Consent ends soon. Renewing now keeps monitoring running without a gap.'**
  String get consentRenewNote;

  /// No description provided for @consentRegrantNotice.
  ///
  /// In en, this message translates to:
  /// **'Confirm that you are this child\'s parent or guardian.'**
  String get consentRegrantNotice;

  /// No description provided for @consentWithdrawAction.
  ///
  /// In en, this message translates to:
  /// **'Withdraw consent'**
  String get consentWithdrawAction;

  /// No description provided for @consentWithdrawOnlyOwner.
  ///
  /// In en, this message translates to:
  /// **'Only the family owner can withdraw consent.'**
  String get consentWithdrawOnlyOwner;

  /// No description provided for @consentWithdrawUnavailable.
  ///
  /// In en, this message translates to:
  /// **'There is no active consent record to withdraw.'**
  String get consentWithdrawUnavailable;

  /// No description provided for @consentWithdrawNote.
  ///
  /// In en, this message translates to:
  /// **'Withdrawing consent stops monitoring. It does not delete data that was already collected.'**
  String get consentWithdrawNote;

  /// No description provided for @consentRevokeTitle.
  ///
  /// In en, this message translates to:
  /// **'Withdraw consent?'**
  String get consentRevokeTitle;

  /// No description provided for @consentRevokeWarning.
  ///
  /// In en, this message translates to:
  /// **'This stops monitoring for {childName}. The device stays paired, and consent can be granted again later.'**
  String consentRevokeWarning(String childName);

  /// No description provided for @consentRevokeStopsTitle.
  ///
  /// In en, this message translates to:
  /// **'What stops immediately'**
  String get consentRevokeStopsTitle;

  /// No description provided for @consentRevokeStopsCollection.
  ///
  /// In en, this message translates to:
  /// **'New data collection stops: location, app and web activity, and chat scans.'**
  String get consentRevokeStopsCollection;

  /// No description provided for @consentRevokeStopsAlerts.
  ///
  /// In en, this message translates to:
  /// **'Safety alerts stop, including SOS, screen-time and blocked-site alerts.'**
  String get consentRevokeStopsAlerts;

  /// No description provided for @consentRevokeStopsRules.
  ///
  /// In en, this message translates to:
  /// **'Monitoring pauses on every device. Saved rules stay, but are not enforced until consent is granted again.'**
  String get consentRevokeStopsRules;

  /// No description provided for @consentRevokeKeepsSafe.
  ///
  /// In en, this message translates to:
  /// **'Unlocking and resuming your child\'s device still work while consent is withdrawn.'**
  String get consentRevokeKeepsSafe;

  /// No description provided for @consentRevokeDataTitle.
  ///
  /// In en, this message translates to:
  /// **'What happens to data already collected'**
  String get consentRevokeDataTitle;

  /// No description provided for @consentRevokeDataRetained.
  ///
  /// In en, this message translates to:
  /// **'Nothing is deleted or anonymised now. Reports, alerts and location history already collected stay in your family account until the periods below end.'**
  String get consentRevokeDataRetained;

  /// No description provided for @consentRevokeDataRetention.
  ///
  /// In en, this message translates to:
  /// **'Location history, and any location sent with an SOS, is deleted after 30 days. App and website activity, searches and message excerpts are deleted after 90 days. Alerts and daily app-use totals are deleted after 12 months. If you delete your child\'s profile or your family account, this data is deleted earlier.'**
  String get consentRevokeDataRetention;

  /// No description provided for @consentRevokeDataErase.
  ///
  /// In en, this message translates to:
  /// **'Deleting your child\'s profile is a separate action that removes their data from your family account immediately. Encrypted backups expire after 14 days. This deletion is not part of withdrawing consent.'**
  String get consentRevokeDataErase;

  /// No description provided for @consentRevokeTypePrompt.
  ///
  /// In en, this message translates to:
  /// **'Type {childName} to confirm'**
  String consentRevokeTypePrompt(String childName);

  /// No description provided for @consentRevokeTypeHint.
  ///
  /// In en, this message translates to:
  /// **'The name must match.'**
  String get consentRevokeTypeHint;

  /// No description provided for @consentRevokeMismatch.
  ///
  /// In en, this message translates to:
  /// **'This does not match {childName}.'**
  String consentRevokeMismatch(String childName);

  /// No description provided for @consentRevokeSubmit.
  ///
  /// In en, this message translates to:
  /// **'Withdraw consent now'**
  String get consentRevokeSubmit;

  /// No description provided for @consentRevokeCancel.
  ///
  /// In en, this message translates to:
  /// **'Keep consent'**
  String get consentRevokeCancel;

  /// No description provided for @consentRevokeBusy.
  ///
  /// In en, this message translates to:
  /// **'Withdrawing…'**
  String get consentRevokeBusy;

  /// No description provided for @consentRevokeFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not withdraw consent. Nothing was changed. Check your connection and try again.'**
  String get consentRevokeFailed;

  /// No description provided for @consentRevokeForbidden.
  ///
  /// In en, this message translates to:
  /// **'Only the family owner can withdraw consent. Nothing was changed.'**
  String get consentRevokeForbidden;

  /// No description provided for @consentRevokeDone.
  ///
  /// In en, this message translates to:
  /// **'Consent withdrawn. Monitoring is paused.'**
  String get consentRevokeDone;

  /// No description provided for @consentRevokeNoActive.
  ///
  /// In en, this message translates to:
  /// **'There was no active consent record. Nothing changed.'**
  String get consentRevokeNoActive;

  /// No description provided for @consentRevokeDevices.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No device was connected.} =1{Pause signal queued for 1 device.} other{Pause signal queued for {count} devices.}}'**
  String consentRevokeDevices(int count);

  /// No description provided for @consentChildNameMissing.
  ///
  /// In en, this message translates to:
  /// **'Could not load your child\'s name. Go back and try again.'**
  String get consentChildNameMissing;

  /// No description provided for @refresh.
  ///
  /// In en, this message translates to:
  /// **'Refresh'**
  String get refresh;

  /// No description provided for @searchSafetyTitle.
  ///
  /// In en, this message translates to:
  /// **'Search safety'**
  String get searchSafetyTitle;

  /// No description provided for @searchSafetyLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load search activity. Check your connection and try again.'**
  String get searchSafetyLoadFailed;

  /// No description provided for @searchSafetyEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'No flagged searches detected'**
  String get searchSafetyEmptyTitle;

  /// No description provided for @searchSafetyEmptyBody.
  ///
  /// In en, this message translates to:
  /// **'SafeSearch enforcement and content inspection are active across all supported browsers and apps.'**
  String get searchSafetyEmptyBody;

  /// No description provided for @searchSafetyVaultNotice.
  ///
  /// In en, this message translates to:
  /// **'OSRA checks searches for signs of danger and stores them encrypted.'**
  String get searchSafetyVaultNotice;

  /// No description provided for @searchSafetyFlaggedCount.
  ///
  /// In en, this message translates to:
  /// **'Flagged searches ({count})'**
  String searchSafetyFlaggedCount(int count);

  /// No description provided for @searchSafetyEngineFallback.
  ///
  /// In en, this message translates to:
  /// **'Search'**
  String get searchSafetyEngineFallback;

  /// No description provided for @searchSafetyEmptyQuery.
  ///
  /// In en, this message translates to:
  /// **'(Empty query)'**
  String get searchSafetyEmptyQuery;

  /// No description provided for @searchSafetyViewVault.
  ///
  /// In en, this message translates to:
  /// **'See details'**
  String get searchSafetyViewVault;

  /// No description provided for @searchSafetyVaultTitle.
  ///
  /// In en, this message translates to:
  /// **'Search: \"{query}\"'**
  String searchSafetyVaultTitle(String query);

  /// No description provided for @digestPrefsTitle.
  ///
  /// In en, this message translates to:
  /// **'Digest preferences'**
  String get digestPrefsTitle;

  /// No description provided for @digestPrefsLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load digest settings. Check your connection and try again.'**
  String get digestPrefsLoadFailed;

  /// No description provided for @digestPrefsDailyTitle.
  ///
  /// In en, this message translates to:
  /// **'Daily email digest'**
  String get digestPrefsDailyTitle;

  /// No description provided for @digestPrefsDailyBody.
  ///
  /// In en, this message translates to:
  /// **'A short summary every evening'**
  String get digestPrefsDailyBody;

  /// No description provided for @digestPrefsWeeklyTitle.
  ///
  /// In en, this message translates to:
  /// **'Weekly email digest'**
  String get digestPrefsWeeklyTitle;

  /// No description provided for @digestPrefsWeeklyBody.
  ///
  /// In en, this message translates to:
  /// **'A deeper summary once a week'**
  String get digestPrefsWeeklyBody;

  /// No description provided for @digestPrefsPushTitle.
  ///
  /// In en, this message translates to:
  /// **'Push notifications'**
  String get digestPrefsPushTitle;

  /// No description provided for @digestPrefsPushBody.
  ///
  /// In en, this message translates to:
  /// **'Critical alerts as push messages'**
  String get digestPrefsPushBody;

  /// No description provided for @digestPrefsEmailsLabel.
  ///
  /// In en, this message translates to:
  /// **'Digest emails'**
  String get digestPrefsEmailsLabel;

  /// No description provided for @digestPrefsEmailsHelper.
  ///
  /// In en, this message translates to:
  /// **'For the digest summary'**
  String get digestPrefsEmailsHelper;

  /// No description provided for @digestPrefsAddEmail.
  ///
  /// In en, this message translates to:
  /// **'Add email'**
  String get digestPrefsAddEmail;

  /// No description provided for @digestPrefsConfirmationSent.
  ///
  /// In en, this message translates to:
  /// **'Confirmation sent — this address gets no digest until it is confirmed'**
  String get digestPrefsConfirmationSent;

  /// No description provided for @digestPrefsNotSent.
  ///
  /// In en, this message translates to:
  /// **'Not sent. Save again to retry.'**
  String get digestPrefsNotSent;

  /// No description provided for @digestPrefsConfirmationLimited.
  ///
  /// In en, this message translates to:
  /// **'Not sent yet: too many confirmations are waiting. Try again tomorrow.'**
  String get digestPrefsConfirmationLimited;

  /// No description provided for @digestPrefsTimezoneTitle.
  ///
  /// In en, this message translates to:
  /// **'Digest timezone (local send hour)'**
  String get digestPrefsTimezoneTitle;

  /// No description provided for @digestPrefsTimezoneLabel.
  ///
  /// In en, this message translates to:
  /// **'Timezone'**
  String get digestPrefsTimezoneLabel;

  /// No description provided for @digestPrefsTimezoneLoading.
  ///
  /// In en, this message translates to:
  /// **'Loading…'**
  String get digestPrefsTimezoneLoading;

  /// No description provided for @digestPrefsSendHour.
  ///
  /// In en, this message translates to:
  /// **'The digest is sent at the hour shown below, in your local time zone.'**
  String get digestPrefsSendHour;

  /// No description provided for @digestPrefsSavingSuffix.
  ///
  /// In en, this message translates to:
  /// **'saving…'**
  String get digestPrefsSavingSuffix;

  /// No description provided for @digestPrefsSaving.
  ///
  /// In en, this message translates to:
  /// **'Saving…'**
  String get digestPrefsSaving;

  /// No description provided for @digestPrefsSave.
  ///
  /// In en, this message translates to:
  /// **'Save preferences'**
  String get digestPrefsSave;

  /// No description provided for @digestPrefsRendering.
  ///
  /// In en, this message translates to:
  /// **'Rendering…'**
  String get digestPrefsRendering;

  /// No description provided for @digestPrefsSendNow.
  ///
  /// In en, this message translates to:
  /// **'Send test digest now'**
  String get digestPrefsSendNow;

  /// No description provided for @digestPrefsSaved.
  ///
  /// In en, this message translates to:
  /// **'Digest preferences saved'**
  String get digestPrefsSaved;

  /// No description provided for @digestPrefsSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t save digest settings. Check your connection and try again.'**
  String get digestPrefsSaveFailed;

  /// No description provided for @digestPrefsTimezoneSet.
  ///
  /// In en, this message translates to:
  /// **'Digest timezone set to {zone}'**
  String digestPrefsTimezoneSet(String zone);

  /// No description provided for @digestPrefsTimezoneFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t update time zone. Check your connection and try again.'**
  String get digestPrefsTimezoneFailed;

  /// No description provided for @digestPrefsTestTitle.
  ///
  /// In en, this message translates to:
  /// **'Test digest'**
  String get digestPrefsTestTitle;

  /// No description provided for @digestPrefsClose.
  ///
  /// In en, this message translates to:
  /// **'Close'**
  String get digestPrefsClose;

  /// No description provided for @digestPrefsSendFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t send test digest. Check your connection and try again.'**
  String get digestPrefsSendFailed;

  /// No description provided for @digestPrefsNoDigests.
  ///
  /// In en, this message translates to:
  /// **'No digests generated'**
  String get digestPrefsNoDigests;

  /// No description provided for @digestPrefsChildFallback.
  ///
  /// In en, this message translates to:
  /// **'Child'**
  String get digestPrefsChildFallback;

  /// No description provided for @mfaResetTitle.
  ///
  /// In en, this message translates to:
  /// **'Reset two-step verification'**
  String get mfaResetTitle;

  /// No description provided for @mfaResetIntro.
  ///
  /// In en, this message translates to:
  /// **'Use this only if you have lost your authenticator and every recovery code. You will need your account password and access to this account\'s email, and one of these: a code shown on your child\'s phone, or another owner or co-parent who approves from their app. Then there is a 72-hour wait before two-step verification is reset.'**
  String get mfaResetIntro;

  /// No description provided for @mfaResetSubmit.
  ///
  /// In en, this message translates to:
  /// **'Request a reset'**
  String get mfaResetSubmit;

  /// No description provided for @mfaResetFieldsRequired.
  ///
  /// In en, this message translates to:
  /// **'Fill in your email and password.'**
  String get mfaResetFieldsRequired;

  /// No description provided for @mfaResetInvalidCredentials.
  ///
  /// In en, this message translates to:
  /// **'The email or password is incorrect.'**
  String get mfaResetInvalidCredentials;

  /// No description provided for @mfaResetMfaNotEnabled.
  ///
  /// In en, this message translates to:
  /// **'Two-step verification is off for this account, so there is nothing to reset. Sign in with your password.'**
  String get mfaResetMfaNotEnabled;

  /// No description provided for @mfaResetNoWitness.
  ///
  /// In en, this message translates to:
  /// **'This account has no family witness: no paired child device and no other owner or co-parent. Without one, two-step verification cannot be reset. If the child\'s phone is no longer paired, you can create a new account with another email address.'**
  String get mfaResetNoWitness;

  /// No description provided for @mfaResetAlreadyPending.
  ///
  /// In en, this message translates to:
  /// **'A reset for this account is already in its 72-hour wait and cannot be replaced. Finish that one, or cancel it with the link in its email.'**
  String get mfaResetAlreadyPending;

  /// No description provided for @mfaResetLimitReached.
  ///
  /// In en, this message translates to:
  /// **'You can request at most three resets in 30 days. This account has used them all for now.'**
  String get mfaResetLimitReached;

  /// No description provided for @mfaResetLinkExpired.
  ///
  /// In en, this message translates to:
  /// **'That link has expired or was already used.'**
  String get mfaResetLinkExpired;

  /// No description provided for @mfaResetEntry.
  ///
  /// In en, this message translates to:
  /// **'No recovery code left? Request a reset'**
  String get mfaResetEntry;

  /// No description provided for @mfaResetSettingsEntry.
  ///
  /// In en, this message translates to:
  /// **'Lost your authenticator and recovery codes?'**
  String get mfaResetSettingsEntry;

  /// No description provided for @mfaResetSetupNote.
  ///
  /// In en, this message translates to:
  /// **'If you lose your sign-in method and all of these codes, you can only get back in with the help of your family: a code on a paired child\'s phone, or another owner or co-parent who approves it.'**
  String get mfaResetSetupNote;

  /// No description provided for @mfaResetWaitingTitle.
  ///
  /// In en, this message translates to:
  /// **'Reset in progress'**
  String get mfaResetWaitingTitle;

  /// No description provided for @mfaResetStageMailboxTitle.
  ///
  /// In en, this message translates to:
  /// **'Check your email'**
  String get mfaResetStageMailboxTitle;

  /// No description provided for @mfaResetStageMailboxBody.
  ///
  /// In en, this message translates to:
  /// **'Open the reset link sent to this account\'s email within 30 minutes. Opening the link puts an 8-digit code on your child\'s phone. If another parent is going to approve instead, they must do it from their app.'**
  String get mfaResetStageMailboxBody;

  /// No description provided for @mfaResetMailboxExpires.
  ///
  /// In en, this message translates to:
  /// **'The link is valid until {time}.'**
  String mfaResetMailboxExpires(String time);

  /// No description provided for @mfaResetMailboxLinkGrace.
  ///
  /// In en, this message translates to:
  /// **'The link expired at {time}. If you opened it before then, enter the code now: it works for 10 minutes after the link was opened.'**
  String mfaResetMailboxLinkGrace(String time);

  /// No description provided for @mfaResetCancelHint.
  ///
  /// In en, this message translates to:
  /// **'To stop this request, open the cancel link in any email about it. Signing in with your authenticator also cancels it.'**
  String get mfaResetCancelHint;

  /// No description provided for @mfaResetStageWitnessTitle.
  ///
  /// In en, this message translates to:
  /// **'Enter the code from your child\'s phone'**
  String get mfaResetStageWitnessTitle;

  /// No description provided for @mfaResetStageWitnessBody.
  ///
  /// In en, this message translates to:
  /// **'The code is 8 digits and is valid for 10 minutes.'**
  String get mfaResetStageWitnessBody;

  /// No description provided for @mfaResetCodeExpires.
  ///
  /// In en, this message translates to:
  /// **'The code is valid until {time}.'**
  String mfaResetCodeExpires(String time);

  /// No description provided for @mfaResetAwaitingCoParent.
  ///
  /// In en, this message translates to:
  /// **'Waiting for another parent in your family to approve, by {time}.'**
  String mfaResetAwaitingCoParent(String time);

  /// No description provided for @mfaResetHaveCode.
  ///
  /// In en, this message translates to:
  /// **'I have the code'**
  String get mfaResetHaveCode;

  /// No description provided for @mfaResetEnterCode.
  ///
  /// In en, this message translates to:
  /// **'Enter the code'**
  String get mfaResetEnterCode;

  /// No description provided for @mfaResetStageWindowTitle.
  ///
  /// In en, this message translates to:
  /// **'The 72-hour wait has started'**
  String get mfaResetStageWindowTitle;

  /// No description provided for @mfaResetStageWindowBody.
  ///
  /// In en, this message translates to:
  /// **'Two-step verification will be reset when the wait ends, unless the request is cancelled before then.'**
  String get mfaResetStageWindowBody;

  /// No description provided for @mfaResetWindowEndsAt.
  ///
  /// In en, this message translates to:
  /// **'The wait ends at {time}.'**
  String mfaResetWindowEndsAt(String time);

  /// No description provided for @mfaResetWindowDue.
  ///
  /// In en, this message translates to:
  /// **'The wait is over. You can finish the reset now.'**
  String get mfaResetWindowDue;

  /// No description provided for @mfaResetDeadlinePassed.
  ///
  /// In en, this message translates to:
  /// **'This link or code has run out. A new request replaces this one.'**
  String get mfaResetDeadlinePassed;

  /// No description provided for @mfaResetFinish.
  ///
  /// In en, this message translates to:
  /// **'Finish the reset'**
  String get mfaResetFinish;

  /// No description provided for @mfaResetCancelKeep.
  ///
  /// In en, this message translates to:
  /// **'Keep waiting'**
  String get mfaResetCancelKeep;

  /// No description provided for @mfaResetRequestNotFound.
  ///
  /// In en, this message translates to:
  /// **'That request no longer exists.'**
  String get mfaResetRequestNotFound;

  /// No description provided for @mfaResetRequestNotOpen.
  ///
  /// In en, this message translates to:
  /// **'This request is no longer open. Start again from the beginning.'**
  String get mfaResetRequestNotOpen;

  /// No description provided for @mfaResetRequestExpired.
  ///
  /// In en, this message translates to:
  /// **'This request has expired. Start again from the beginning.'**
  String get mfaResetRequestExpired;

  /// No description provided for @mfaResetRequestCompleted.
  ///
  /// In en, this message translates to:
  /// **'This request has already been completed.'**
  String get mfaResetRequestCompleted;

  /// No description provided for @mfaResetRequestCancelled.
  ///
  /// In en, this message translates to:
  /// **'This request was cancelled.'**
  String get mfaResetRequestCancelled;

  /// No description provided for @mfaResetWitnessRequired.
  ///
  /// In en, this message translates to:
  /// **'The witness step has not been completed yet.'**
  String get mfaResetWitnessRequired;

  /// No description provided for @mfaResetWindowOpen.
  ///
  /// In en, this message translates to:
  /// **'The wait is not over yet. Nothing has changed.'**
  String get mfaResetWindowOpen;

  /// No description provided for @mfaResetWitnessDispatchFailed.
  ///
  /// In en, this message translates to:
  /// **'The code could not be sent to your child\'s phone. Request a reset again in a moment.'**
  String get mfaResetWitnessDispatchFailed;

  /// No description provided for @mfaResetUnavailable.
  ///
  /// In en, this message translates to:
  /// **'The reset service is unavailable right now. Try again in a moment.'**
  String get mfaResetUnavailable;

  /// No description provided for @mfaResetFinishTitle.
  ///
  /// In en, this message translates to:
  /// **'Finish the reset'**
  String get mfaResetFinishTitle;

  /// No description provided for @mfaResetFinishBody.
  ///
  /// In en, this message translates to:
  /// **'Enter this account\'s email and password. Two-step verification will be cleared and you will set up a new authenticator.'**
  String get mfaResetFinishBody;

  /// No description provided for @mfaResetFinishSubmit.
  ///
  /// In en, this message translates to:
  /// **'Reset two-step verification'**
  String get mfaResetFinishSubmit;

  /// No description provided for @mfaResetWitnessTitle.
  ///
  /// In en, this message translates to:
  /// **'Enter the reset code'**
  String get mfaResetWitnessTitle;

  /// No description provided for @mfaResetWitnessIntro.
  ///
  /// In en, this message translates to:
  /// **'Type the 8-digit code shown on your child\'s phone. It is valid for 10 minutes, and five wrong codes end this request.'**
  String get mfaResetWitnessIntro;

  /// No description provided for @mfaResetWitnessLabel.
  ///
  /// In en, this message translates to:
  /// **'8-digit code'**
  String get mfaResetWitnessLabel;

  /// No description provided for @mfaResetWitnessSubmit.
  ///
  /// In en, this message translates to:
  /// **'Check code'**
  String get mfaResetWitnessSubmit;

  /// No description provided for @mfaResetWitnessEnterCode.
  ///
  /// In en, this message translates to:
  /// **'Enter the 8-digit code.'**
  String get mfaResetWitnessEnterCode;

  /// No description provided for @mfaResetWitnessInvalid.
  ///
  /// In en, this message translates to:
  /// **'That code was not accepted or has expired. Check the code on your child\'s phone and try again.'**
  String get mfaResetWitnessInvalid;

  /// No description provided for @mfaResetWitnessAttemptsLeft.
  ///
  /// In en, this message translates to:
  /// **'That code was not accepted. Attempts left: {count}.'**
  String mfaResetWitnessAttemptsLeft(int count);

  /// No description provided for @mfaResetWitnessTooMany.
  ///
  /// In en, this message translates to:
  /// **'Too many wrong codes. This request has ended; start again from the beginning.'**
  String get mfaResetWitnessTooMany;

  /// No description provided for @mfaResetApproveTitle.
  ///
  /// In en, this message translates to:
  /// **'Approve a reset request'**
  String get mfaResetApproveTitle;

  /// No description provided for @mfaResetApproveIntro.
  ///
  /// In en, this message translates to:
  /// **'Another parent in your family asked to reset their two-step verification after losing their authenticator and recovery codes. Approving starts a 72-hour wait. A sign-in by that parent during the wait cancels the request.'**
  String get mfaResetApproveIntro;

  /// No description provided for @mfaResetApproveAction.
  ///
  /// In en, this message translates to:
  /// **'Approve'**
  String get mfaResetApproveAction;

  /// No description provided for @mfaResetDeclineAction.
  ///
  /// In en, this message translates to:
  /// **'Decline'**
  String get mfaResetDeclineAction;

  /// No description provided for @mfaResetDeclineTitle.
  ///
  /// In en, this message translates to:
  /// **'Decline this request?'**
  String get mfaResetDeclineTitle;

  /// No description provided for @mfaResetDeclineBody.
  ///
  /// In en, this message translates to:
  /// **'The reset will not happen and two-step verification stays as it is.'**
  String get mfaResetDeclineBody;

  /// No description provided for @mfaResetDeclineConfirm.
  ///
  /// In en, this message translates to:
  /// **'Decline request'**
  String get mfaResetDeclineConfirm;

  /// No description provided for @mfaResetApproved.
  ///
  /// In en, this message translates to:
  /// **'Approved. The 72-hour wait has started.'**
  String get mfaResetApproved;

  /// No description provided for @mfaResetDeclined.
  ///
  /// In en, this message translates to:
  /// **'Declined. The request was cancelled.'**
  String get mfaResetDeclined;

  /// No description provided for @mfaResetApproveRole.
  ///
  /// In en, this message translates to:
  /// **'Only an owner or co-parent can approve or decline a reset request.'**
  String get mfaResetApproveRole;

  /// No description provided for @mfaResetApproveForbidden.
  ///
  /// In en, this message translates to:
  /// **'You cannot approve or decline this request.'**
  String get mfaResetApproveForbidden;

  /// No description provided for @mfaResetApproveNeedsId.
  ///
  /// In en, this message translates to:
  /// **'Open this screen from the notification about the request.'**
  String get mfaResetApproveNeedsId;

  /// No description provided for @mfaResetApproveIntroNamed.
  ///
  /// In en, this message translates to:
  /// **'{name} ({role}) asked to reset their two-step verification after losing their authenticator and recovery codes. Approving starts a 72-hour wait. A sign-in by {name} during the wait cancels the request.'**
  String mfaResetApproveIntroNamed(String name, String role);

  /// No description provided for @mfaResetApproveAlready.
  ///
  /// In en, this message translates to:
  /// **'This request already has its witness. The 72-hour wait is running; you can still decline it to cancel.'**
  String get mfaResetApproveAlready;

  /// No description provided for @mfaResetRoleOwner.
  ///
  /// In en, this message translates to:
  /// **'owner'**
  String get mfaResetRoleOwner;

  /// No description provided for @mfaResetRoleCoParent.
  ///
  /// In en, this message translates to:
  /// **'co-parent'**
  String get mfaResetRoleCoParent;

  /// No description provided for @mfaResetRoleGuardian.
  ///
  /// In en, this message translates to:
  /// **'guardian'**
  String get mfaResetRoleGuardian;

  /// No description provided for @mfaResetRoleFamilyMember.
  ///
  /// In en, this message translates to:
  /// **'family member'**
  String get mfaResetRoleFamilyMember;

  /// No description provided for @mfaResetPendingSectionTitle.
  ///
  /// In en, this message translates to:
  /// **'Reset requests waiting for you'**
  String get mfaResetPendingSectionTitle;

  /// No description provided for @mfaResetPendingBanner.
  ///
  /// In en, this message translates to:
  /// **'{name} ({role}) asked to reset their two-step verification.'**
  String mfaResetPendingBanner(String name, String role);

  /// No description provided for @mfaResetPendingReview.
  ///
  /// In en, this message translates to:
  /// **'Review'**
  String get mfaResetPendingReview;

  /// No description provided for @mfaResetPendingMore.
  ///
  /// In en, this message translates to:
  /// **'and {count} more'**
  String mfaResetPendingMore(int count);

  /// No description provided for @mfaResetPendingAlreadyWaiting.
  ///
  /// In en, this message translates to:
  /// **'{role} — witness passed, the 72-hour wait is running'**
  String mfaResetPendingAlreadyWaiting(String role);

  /// No description provided for @mfaResetResumeTitle.
  ///
  /// In en, this message translates to:
  /// **'Continue your reset'**
  String get mfaResetResumeTitle;

  /// No description provided for @mfaResetResumeBody.
  ///
  /// In en, this message translates to:
  /// **'A reset request from this phone is still on file. Enter your account password to see where it stands. The password is used only for this check and is not saved.'**
  String get mfaResetResumeBody;

  /// No description provided for @mfaResetResumePasswordRequired.
  ///
  /// In en, this message translates to:
  /// **'Enter your password to continue.'**
  String get mfaResetResumePasswordRequired;

  /// No description provided for @mfaResetResumeSubmit.
  ///
  /// In en, this message translates to:
  /// **'Continue'**
  String get mfaResetResumeSubmit;

  /// No description provided for @mfaResetResumeNone.
  ///
  /// In en, this message translates to:
  /// **'There is no saved reset request on this phone.'**
  String get mfaResetResumeNone;

  /// No description provided for @mfaResetStartNewRequest.
  ///
  /// In en, this message translates to:
  /// **'Start a new request'**
  String get mfaResetStartNewRequest;

  /// No description provided for @mfaResetTerminalTitle.
  ///
  /// In en, this message translates to:
  /// **'This reset request has ended'**
  String get mfaResetTerminalTitle;

  /// No description provided for @mfaResetTerminalSigninCancelled.
  ///
  /// In en, this message translates to:
  /// **'A successful sign-in cancels a reset request, so nothing was changed. If you still need to reset two-step verification, start a new request.'**
  String get mfaResetTerminalSigninCancelled;

  /// No description provided for @mfaResetTerminalCancelled.
  ///
  /// In en, this message translates to:
  /// **'This request was cancelled, so nothing was changed. If you still need to reset two-step verification, start a new request.'**
  String get mfaResetTerminalCancelled;

  /// No description provided for @mfaResetTerminalExpired.
  ///
  /// In en, this message translates to:
  /// **'This request expired before it finished, so nothing was changed. Start a new request when you are ready.'**
  String get mfaResetTerminalExpired;

  /// No description provided for @mfaResetTerminalTooManyAttempts.
  ///
  /// In en, this message translates to:
  /// **'Five wrong codes ended this request, so nothing was changed. Have the child whose phone shows the code with you, then start a new request.'**
  String get mfaResetTerminalTooManyAttempts;

  /// No description provided for @mfaResetTerminalCompleted.
  ///
  /// In en, this message translates to:
  /// **'This reset was completed. Sign in with your new authenticator; if you have not set it up yet, do that first.'**
  String get mfaResetTerminalCompleted;

  /// No description provided for @mfaResetTerminalNotFound.
  ///
  /// In en, this message translates to:
  /// **'This request no longer exists, so nothing was changed. Start again from the beginning.'**
  String get mfaResetTerminalNotFound;

  /// No description provided for @mfaResetTerminalUnknown.
  ///
  /// In en, this message translates to:
  /// **'This request cannot continue, and nothing was changed. Start a new request.'**
  String get mfaResetTerminalUnknown;

  /// No description provided for @mfaResetStageWitnessTitleResumed.
  ///
  /// In en, this message translates to:
  /// **'Waiting for the witness step'**
  String get mfaResetStageWitnessTitleResumed;

  /// No description provided for @mfaResetStageWitnessBodyResumed.
  ///
  /// In en, this message translates to:
  /// **'If an 8-digit code is shown on your child\'s phone, enter it below. If another owner or co-parent is approving instead, they must do it from their app; this request moves on when that happens.'**
  String get mfaResetStageWitnessBodyResumed;

  /// No description provided for @digestPrefsSendHourLabel.
  ///
  /// In en, this message translates to:
  /// **'Send hour'**
  String get digestPrefsSendHourLabel;

  /// No description provided for @alertTitleSos.
  ///
  /// In en, this message translates to:
  /// **'SOS pressed'**
  String get alertTitleSos;

  /// No description provided for @alertTitleBlockedSite.
  ///
  /// In en, this message translates to:
  /// **'Blocked site'**
  String get alertTitleBlockedSite;

  /// No description provided for @alertTitleSuggestiveSite.
  ///
  /// In en, this message translates to:
  /// **'Visited a website that may not suit their age'**
  String get alertTitleSuggestiveSite;

  /// In-app alert body for an age-inappropriate site visit. The site is a hostname.
  ///
  /// In en, this message translates to:
  /// **'{childName} opened {site}.'**
  String alertBodySuggestiveSite(String childName, String site);

  /// No description provided for @alertActionBlockSite.
  ///
  /// In en, this message translates to:
  /// **'Block this site'**
  String get alertActionBlockSite;

  /// Disabled action after the site is present in the child blocked-site rules.
  ///
  /// In en, this message translates to:
  /// **'Blocked for {childName}'**
  String alertActionBlockSiteDone(String childName);

  /// No description provided for @alertActionBlockSiteFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t block this site. Try again.'**
  String get alertActionBlockSiteFailed;

  /// No description provided for @blockedSiteNamesNotCollected.
  ///
  /// In en, this message translates to:
  /// **'Site names aren\'t collected yet, so only the block is shown.'**
  String get blockedSiteNamesNotCollected;

  /// No description provided for @blockedSiteNameDeleted.
  ///
  /// In en, this message translates to:
  /// **'The site\'s name is deleted after 90 days.'**
  String get blockedSiteNameDeleted;

  /// No description provided for @blockedSiteNameWithheld.
  ///
  /// In en, this message translates to:
  /// **'Your family owner can give you access to site names.'**
  String get blockedSiteNameWithheld;

  /// No description provided for @alertBodySuggestiveSiteNoName.
  ///
  /// In en, this message translates to:
  /// **'{childName} opened a site that may not suit their age.'**
  String alertBodySuggestiveSiteNoName(String childName);

  /// No description provided for @alertTitleDailyLimit.
  ///
  /// In en, this message translates to:
  /// **'Daily limit reached'**
  String get alertTitleDailyLimit;

  /// No description provided for @alertTitleAppBlocked.
  ///
  /// In en, this message translates to:
  /// **'App blocked'**
  String get alertTitleAppBlocked;

  /// Generic lock-screen and notification title for a child's request for more screen time (no child name or details).
  ///
  /// In en, this message translates to:
  /// **'Request for more time'**
  String get alertTitleTimeRequest;

  /// No description provided for @alertTitleGeofence.
  ///
  /// In en, this message translates to:
  /// **'Place alert'**
  String get alertTitleGeofence;

  /// No description provided for @alertTitleAiConcern.
  ///
  /// In en, this message translates to:
  /// **'Concerning content'**
  String get alertTitleAiConcern;

  /// No description provided for @alertTitleCyberbullying.
  ///
  /// In en, this message translates to:
  /// **'Possible cyberbullying'**
  String get alertTitleCyberbullying;

  /// No description provided for @alertTitleSelfHarm.
  ///
  /// In en, this message translates to:
  /// **'Possible self-harm risk'**
  String get alertTitleSelfHarm;

  /// No description provided for @alertTitleGrooming.
  ///
  /// In en, this message translates to:
  /// **'Possible grooming'**
  String get alertTitleGrooming;

  /// No description provided for @alertTitleTamper.
  ///
  /// In en, this message translates to:
  /// **'Protection tampered with'**
  String get alertTitleTamper;

  /// No description provided for @alertTitleBlockBypass.
  ///
  /// In en, this message translates to:
  /// **'An app got around the block'**
  String get alertTitleBlockBypass;

  /// #444: shown in the alert dialog when a block_bypass alert carries metadata.layout = call. The agent cannot end another app's VoIP call; this says so rather than promising silence.
  ///
  /// In en, this message translates to:
  /// **'The call app was blocked, but its call kept going under the block screen. OSRA can\'t end another app\'s call, so the screen stays blocked until the call ends.'**
  String get alertCallBypassNote;

  /// No description provided for @alertTitleDataCleared.
  ///
  /// In en, this message translates to:
  /// **'OSRA Kids\' data was cleared on a phone'**
  String get alertTitleDataCleared;

  /// No description provided for @alertTitleAppUninstalled.
  ///
  /// In en, this message translates to:
  /// **'OSRA Kids was uninstalled'**
  String get alertTitleAppUninstalled;

  /// No description provided for @alertTitleLockScreenMissing.
  ///
  /// In en, this message translates to:
  /// **'The lock screen isn\'t showing'**
  String get alertTitleLockScreenMissing;

  /// No description provided for @alertTitleProtectionRemovedForUninstall.
  ///
  /// In en, this message translates to:
  /// **'OSRA protection turned off'**
  String get alertTitleProtectionRemovedForUninstall;

  /// No description provided for @alertTitleVpnDetected.
  ///
  /// In en, this message translates to:
  /// **'VPN detected'**
  String get alertTitleVpnDetected;

  /// No description provided for @alertTitleInstallRequest.
  ///
  /// In en, this message translates to:
  /// **'New app installed'**
  String get alertTitleInstallRequest;

  /// No description provided for @alertTitleAppFirstUsed.
  ///
  /// In en, this message translates to:
  /// **'New app used for the first time'**
  String get alertTitleAppFirstUsed;

  /// No description provided for @alertTitleUnknownContact.
  ///
  /// In en, this message translates to:
  /// **'Unknown contact'**
  String get alertTitleUnknownContact;

  /// No description provided for @alertTitleGeneric.
  ///
  /// In en, this message translates to:
  /// **'Alert'**
  String get alertTitleGeneric;

  /// No description provided for @alertPushTitleGeneric.
  ///
  /// In en, this message translates to:
  /// **'OSRA alert'**
  String get alertPushTitleGeneric;

  /// No description provided for @alertPushBodyGeneric.
  ///
  /// In en, this message translates to:
  /// **'Open OSRA to see the details.\nProtecting your family at all times.'**
  String get alertPushBodyGeneric;

  /// #672: the SOS fix named with its coordinates and its age, one whole line per plural case (Arabic Language Bureau rule). The app wraps {coords} in LRI/PDI so the pair keeps its order in a right-to-left line.
  ///
  /// In en, this message translates to:
  /// **'{n, plural, =1{Last location: {coords}, 1 min ago} other{Last location: {coords}, {n} min ago}}'**
  String alertSosWhereMinutes(int n, String coords);

  /// #672: the same line for a fix an hour or more old; hours round down and the line says «more than».
  ///
  /// In en, this message translates to:
  /// **'{n, plural, =1{Last location: {coords}, more than 1 hour ago} other{Last location: {coords}, more than {n} hours ago}}'**
  String alertSosWhereHours(int n, String coords);

  /// #2027: start of the SOS notification below its title 'SOS pressed', when the SOS was pressed today. Short, because a closed notification shows one line. A text of its own, not built from alertSosPressedWhen.
  ///
  /// In en, this message translates to:
  /// **'At {time}.'**
  String alertSosBannerToday(String time);

  /// #2027: start of the SOS notification below its title 'SOS pressed', when the SOS was pressed today and it reached OSRA late. Short, because a closed notification shows one line. A text of its own, not built from alertSosPressedWhen.
  ///
  /// In en, this message translates to:
  /// **'At {time}. Arrived late.'**
  String alertSosBannerTodayLate(String time);

  /// #2027: start of the SOS notification below its title 'SOS pressed', when the SOS was pressed yesterday. Short, because a closed notification shows one line. A text of its own, not built from alertSosPressedWhen.
  ///
  /// In en, this message translates to:
  /// **'Yesterday at {time}.'**
  String alertSosBannerYesterday(String time);

  /// #2027: start of the SOS notification below its title 'SOS pressed', when the SOS was pressed yesterday and it reached OSRA late. Short, because a closed notification shows one line. A text of its own, not built from alertSosPressedWhen.
  ///
  /// In en, this message translates to:
  /// **'Yesterday at {time}. Arrived late.'**
  String alertSosBannerYesterdayLate(String time);

  /// #2027: start of the SOS notification below its title 'SOS pressed', when the SOS was pressed on an earlier day. Short, because a closed notification shows one line. A text of its own, not built from alertSosPressedWhen.
  ///
  /// In en, this message translates to:
  /// **'{date} at {time}.'**
  String alertSosBannerDate(String date, String time);

  /// #2027: start of the SOS notification below its title 'SOS pressed', when the SOS was pressed on an earlier day and it reached OSRA late. Short, because a closed notification shows one line. A text of its own, not built from alertSosPressedWhen.
  ///
  /// In en, this message translates to:
  /// **'{date} at {time}. Arrived late.'**
  String alertSosBannerDateLate(String date, String time);

  /// #2027: as alertSosBannerToday, when only the arrival of the SOS is known. Never 'pressed', and no 'late'.
  ///
  /// In en, this message translates to:
  /// **'Received at {time}.'**
  String alertSosReceivedToday(String time);

  /// #2027: as alertSosBannerYesterday, when only the arrival of the SOS is known. Never 'pressed', and no 'late'.
  ///
  /// In en, this message translates to:
  /// **'Received yesterday at {time}.'**
  String alertSosReceivedYesterday(String time);

  /// #2027: as alertSosBannerDate, when only the arrival of the SOS is known. Never 'pressed', and no 'late'.
  ///
  /// In en, this message translates to:
  /// **'Received {date} at {time}.'**
  String alertSosReceivedDate(String date, String time);

  /// #2027: the open alert, when only the arrival of an SOS is known, for example because the phone was restarted while it waited. Never 'pressed'. {when} as in alertSosPressedWhen.
  ///
  /// In en, this message translates to:
  /// **'SOS received {when}.'**
  String alertSosReceivedWhen(String when);

  /// No description provided for @alertSosLocationNoTime.
  ///
  /// In en, this message translates to:
  /// **'The time of this position is not known. Tap to see it on the map.'**
  String get alertSosLocationNoTime;

  /// No description provided for @alertSosWhereNoTime.
  ///
  /// In en, this message translates to:
  /// **'Last location: {coords}. The time of this position is not known.'**
  String alertSosWhereNoTime(String coords);

  /// #2027: first sentence of the SOS notification, so that a late or repeated one is not taken for a new SOS. {when} is alertAtTime, alertYesterdayAtTime or alertOnDateAtTime.
  ///
  /// In en, this message translates to:
  /// **'SOS pressed {when}.'**
  String alertSosPressedWhen(String when);

  /// #2027: as alertSosPressedWhen, for an SOS that reached OSRA more than 2 minutes after it was pressed, for example because the phone was offline.
  ///
  /// In en, this message translates to:
  /// **'SOS pressed {when}. It arrived late.'**
  String alertSosPressedLate(String when);

  /// #672, UI/UX Bureau: the notification body. A location exists and is this old — no coordinates on a lock screen; a tap opens the alert.
  ///
  /// In en, this message translates to:
  /// **'{n, plural, =1{Location from 1 min ago. Tap to see it on the map.} other{Location from {n} min ago. Tap to see it on the map.}}'**
  String alertSosLocationMinutes(int n);

  /// #672: the notification body for a fix an hour or more old; hours round down and the line says «more than».
  ///
  /// In en, this message translates to:
  /// **'{n, plural, =1{Location from more than 1 hour ago. Tap to see it on the map.} other{Location from more than {n} hours ago. Tap to see it on the map.}}'**
  String alertSosLocationHours(int n);

  /// #672, UI/UX Bureau: the detail line's accuracy clause, shown only when the fix carries one.
  ///
  /// In en, this message translates to:
  /// **'accurate to about {m} m'**
  String alertLocationAccuracy(int m);

  /// #672, UI/UX Bureau: quiet action in the SOS alert's detail; copies five decimals, left to right.
  ///
  /// In en, this message translates to:
  /// **'Copy coordinates'**
  String get alertCopyCoordinates;

  /// #672: short confirmation after Copy coordinates.
  ///
  /// In en, this message translates to:
  /// **'Coordinates copied'**
  String get alertCoordinatesCopied;

  /// #672, UI/UX Bureau: hands the fix to the phone's own maps app, for a build whose in-app map cannot draw.
  ///
  /// In en, this message translates to:
  /// **'Open in Maps'**
  String get alertOpenInMaps;

  /// #672: the SOS alert's action that opens the family map on its fix.
  ///
  /// In en, this message translates to:
  /// **'Show on map'**
  String get alertShowOnMap;

  /// No description provided for @riskSelfHarm.
  ///
  /// In en, this message translates to:
  /// **'Self-harm'**
  String get riskSelfHarm;

  /// No description provided for @riskSubstanceUse.
  ///
  /// In en, this message translates to:
  /// **'Substance use'**
  String get riskSubstanceUse;

  /// No description provided for @riskSubstanceAbuse.
  ///
  /// In en, this message translates to:
  /// **'Substance abuse'**
  String get riskSubstanceAbuse;

  /// No description provided for @riskAdultContent.
  ///
  /// In en, this message translates to:
  /// **'Adult content'**
  String get riskAdultContent;

  /// No description provided for @riskSexualContent.
  ///
  /// In en, this message translates to:
  /// **'Sexual content'**
  String get riskSexualContent;

  /// No description provided for @riskCyberbullying.
  ///
  /// In en, this message translates to:
  /// **'Cyberbullying'**
  String get riskCyberbullying;

  /// No description provided for @riskGrooming.
  ///
  /// In en, this message translates to:
  /// **'Grooming'**
  String get riskGrooming;

  /// No description provided for @riskViolence.
  ///
  /// In en, this message translates to:
  /// **'Violence'**
  String get riskViolence;

  /// No description provided for @riskHateSpeech.
  ///
  /// In en, this message translates to:
  /// **'Hate speech'**
  String get riskHateSpeech;

  /// No description provided for @riskAiConcern.
  ///
  /// In en, this message translates to:
  /// **'Concerning content'**
  String get riskAiConcern;

  /// #1138: timing tag on a Social concern card.
  ///
  /// In en, this message translates to:
  /// **'Late at night'**
  String get riskLateNight;

  /// Phone setup row (osra-security#6): the capability report's profiles.kinds holds clone. Arabic wording by Karim (2026-11-11).
  ///
  /// In en, this message translates to:
  /// **'This phone has another secure space that may run cloned apps (more than one copy of the same app). OSRA may not be able to monitor it until it is turned off in the phone\'s Settings.'**
  String get phoneSetupOtherSpaceClone;

  /// Phone setup row (osra-security#6): profiles.kinds holds work. Arabic approved by Karim.
  ///
  /// In en, this message translates to:
  /// **'This phone has a work profile.'**
  String get phoneSetupOtherSpaceWork;

  /// Phone setup row (osra-security#6): profiles.kinds holds other or secure_folder. Arabic approved by Karim.
  ///
  /// In en, this message translates to:
  /// **'This phone has another space. OSRA may not reach the apps inside it.'**
  String get phoneSetupOtherSpaceOther;

  /// No description provided for @phoneSetupTitle.
  ///
  /// In en, this message translates to:
  /// **'Phone setup'**
  String get phoneSetupTitle;

  /// phoneSetupTitle, for a Windows computer or a Mac.
  ///
  /// In en, this message translates to:
  /// **'Computer setup'**
  String get computerSetupTitle;

  /// No description provided for @phoneSetupNeverReported.
  ///
  /// In en, this message translates to:
  /// **'This phone has not reported what it can do yet.'**
  String get phoneSetupNeverReported;

  /// No description provided for @phoneSetupReported.
  ///
  /// In en, this message translates to:
  /// **'Reported {age}'**
  String phoneSetupReported(Object age);

  /// No description provided for @phoneSetupStale.
  ///
  /// In en, this message translates to:
  /// **'Last reported {age} — the phone may not have caught up yet.'**
  String phoneSetupStale(Object age);

  /// No description provided for @phoneSetupFixList.
  ///
  /// In en, this message translates to:
  /// **'What to fix on the phone'**
  String get phoneSetupFixList;

  /// No description provided for @phoneSetupNothingMissing.
  ///
  /// In en, this message translates to:
  /// **'Every permission this phone needs is in place.'**
  String get phoneSetupNothingMissing;

  /// No description provided for @phoneSetupOtherSpaces.
  ///
  /// In en, this message translates to:
  /// **'Other spaces on this phone: {count}'**
  String phoneSetupOtherSpaces(Object count);

  /// No description provided for @phoneSetupFeatureLockScreen.
  ///
  /// In en, this message translates to:
  /// **'Lock screen'**
  String get phoneSetupFeatureLockScreen;

  /// No description provided for @phoneSetupFeaturePauseScreen.
  ///
  /// In en, this message translates to:
  /// **'Pause screen'**
  String get phoneSetupFeaturePauseScreen;

  /// No description provided for @phoneSetupFeatureAppBlocking.
  ///
  /// In en, this message translates to:
  /// **'App blocking'**
  String get phoneSetupFeatureAppBlocking;

  /// No description provided for @phoneSetupFeatureScreenTime.
  ///
  /// In en, this message translates to:
  /// **'Screen time'**
  String get phoneSetupFeatureScreenTime;

  /// No description provided for @phoneSetupFeatureWebFilter.
  ///
  /// In en, this message translates to:
  /// **'Web filter'**
  String get phoneSetupFeatureWebFilter;

  /// No description provided for @phoneSetupFeaturePauseInternet.
  ///
  /// In en, this message translates to:
  /// **'Pause internet'**
  String get phoneSetupFeaturePauseInternet;

  /// No description provided for @phoneSetupFeatureLocation.
  ///
  /// In en, this message translates to:
  /// **'Location'**
  String get phoneSetupFeatureLocation;

  /// No description provided for @phoneSetupFeatureUninstallGuard.
  ///
  /// In en, this message translates to:
  /// **'Uninstall protection'**
  String get phoneSetupFeatureUninstallGuard;

  /// No description provided for @phoneSetupFeatureNotificationScan.
  ///
  /// In en, this message translates to:
  /// **'Notification scan'**
  String get phoneSetupFeatureNotificationScan;

  /// No description provided for @phoneSetupFeatureCallSmsLog.
  ///
  /// In en, this message translates to:
  /// **'Calls and texts'**
  String get phoneSetupFeatureCallSmsLog;

  /// No description provided for @phoneSetupFeatureChildAccountAdmin.
  ///
  /// In en, this message translates to:
  /// **'Standard account'**
  String get phoneSetupFeatureChildAccountAdmin;

  /// No description provided for @phoneSetupStateReady.
  ///
  /// In en, this message translates to:
  /// **'Ready'**
  String get phoneSetupStateReady;

  /// No description provided for @phoneSetupStateDegraded.
  ///
  /// In en, this message translates to:
  /// **'Limited'**
  String get phoneSetupStateDegraded;

  /// No description provided for @phoneSetupStateUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Not available'**
  String get phoneSetupStateUnavailable;

  /// No description provided for @phoneSetupStateNotSupported.
  ///
  /// In en, this message translates to:
  /// **'Not in this version'**
  String get phoneSetupStateNotSupported;

  /// No description provided for @grantAccessibility.
  ///
  /// In en, this message translates to:
  /// **'Accessibility service'**
  String get grantAccessibility;

  /// No description provided for @grantUsageAccess.
  ///
  /// In en, this message translates to:
  /// **'Usage access'**
  String get grantUsageAccess;

  /// No description provided for @grantOverlay.
  ///
  /// In en, this message translates to:
  /// **'Display over other apps'**
  String get grantOverlay;

  /// No description provided for @grantDeviceAdmin.
  ///
  /// In en, this message translates to:
  /// **'Device admin'**
  String get grantDeviceAdmin;

  /// No description provided for @grantWebFilter.
  ///
  /// In en, this message translates to:
  /// **'Web filter'**
  String get grantWebFilter;

  /// No description provided for @grantLocation.
  ///
  /// In en, this message translates to:
  /// **'Location (allow all the time)'**
  String get grantLocation;

  /// No description provided for @grantPrivateDns.
  ///
  /// In en, this message translates to:
  /// **'Private DNS'**
  String get grantPrivateDns;

  /// No description provided for @grantBattery.
  ///
  /// In en, this message translates to:
  /// **'Battery: unrestricted'**
  String get grantBattery;

  /// No description provided for @grantUsbDebugging.
  ///
  /// In en, this message translates to:
  /// **'USB debugging off'**
  String get grantUsbDebugging;

  /// No description provided for @grantInstallUpdates.
  ///
  /// In en, this message translates to:
  /// **'Allow OSRA Kids to install its updates'**
  String get grantInstallUpdates;

  /// No description provided for @phoneSetupUpdateStale.
  ///
  /// In en, this message translates to:
  /// **'This phone could not check for the latest OSRA Kids update.'**
  String get phoneSetupUpdateStale;

  /// No description provided for @updateWindowsFirstTitle.
  ///
  /// In en, this message translates to:
  /// **'Update Windows first'**
  String get updateWindowsFirstTitle;

  /// No description provided for @updateWindowsFirstBody.
  ///
  /// In en, this message translates to:
  /// **'OSRA Kids can\'t update on this computer until Windows has all its updates.'**
  String get updateWindowsFirstBody;

  /// No description provided for @phoneSetupRulesNotActive.
  ///
  /// In en, this message translates to:
  /// **'Your latest rules are not active on this iPhone yet. Open OSRA Kids on it while it is online, and it will try again.'**
  String get phoneSetupRulesNotActive;

  /// Setup list of a Windows computer: title of the open step while no Windows account is chosen for the child.
  ///
  /// In en, this message translates to:
  /// **'Your child\'s account'**
  String get phoneSetupChildAccountTitle;

  /// The text under phoneSetupChildAccountTitle. The parent does this on the computer, in OSRA Kids.
  ///
  /// In en, this message translates to:
  /// **'Choose the Windows account your child uses on this computer.'**
  String get phoneSetupChildAccountChoose;

  /// Setup list of a Windows computer: an account is chosen, but for more than a day the computer could not check whether it is a standard account.
  ///
  /// In en, this message translates to:
  /// **'OSRA Kids can\'t check your child\'s account on this computer. Restart the computer.'**
  String get phoneSetupChildAccountNoAnswer;

  /// No description provided for @grantNotificationListener.
  ///
  /// In en, this message translates to:
  /// **'Notification access'**
  String get grantNotificationListener;

  /// The child phone can show OSRA Kids' own notices. Not grantNotificationListener, which reads other apps' notifications.
  ///
  /// In en, this message translates to:
  /// **'OSRA Kids notifications'**
  String get grantNotifications;

  /// No description provided for @phoneSetupOffSince.
  ///
  /// In en, this message translates to:
  /// **'Off since {time}'**
  String phoneSetupOffSince(String time);

  /// No description provided for @grantFullScreenIntent.
  ///
  /// In en, this message translates to:
  /// **'Full-screen alerts'**
  String get grantFullScreenIntent;

  /// No description provided for @grantMiuiPopup.
  ///
  /// In en, this message translates to:
  /// **'Background pop-up windows'**
  String get grantMiuiPopup;

  /// No description provided for @grantFamilyControls.
  ///
  /// In en, this message translates to:
  /// **'Screen Time (Family Controls)'**
  String get grantFamilyControls;

  /// No description provided for @grantBackgroundRefresh.
  ///
  /// In en, this message translates to:
  /// **'Background app refresh'**
  String get grantBackgroundRefresh;

  /// ADR-0037: heading over the iPhone's app groups on the child screen. Arabic is a draft pending Karim's review.
  ///
  /// In en, this message translates to:
  /// **'App groups on this iPhone'**
  String get appGroupsTitle;

  /// No description provided for @appsTabAndroidHeading.
  ///
  /// In en, this message translates to:
  /// **'Android apps'**
  String get appsTabAndroidHeading;

  /// No description provided for @appsTabIphoneHeading.
  ///
  /// In en, this message translates to:
  /// **'iPhone apps'**
  String get appsTabIphoneHeading;

  /// No description provided for @appGroupsEditorNote.
  ///
  /// In en, this message translates to:
  /// **'Manage iPhone apps from the Apps tab. The rules on this screen apply to Android apps only.'**
  String get appGroupsEditorNote;

  /// No description provided for @appGroupsBlockOnlyAdds.
  ///
  /// In en, this message translates to:
  /// **'Turning this switch off doesn\'t lift a block set on the iPhone itself.'**
  String get appGroupsBlockOnlyAdds;

  /// ADR-0037: what one group holds, as counts only (the parent app never learns which apps). Arabic is a draft pending Karim's review.
  ///
  /// In en, this message translates to:
  /// **'Apps {apps} · Categories {categories} · Websites {sites}'**
  String appGroupsCounts(Object apps, Object categories, Object sites);

  /// ADR-0037: label of the switch that blocks one app group. Arabic is a draft pending Karim's review.
  ///
  /// In en, this message translates to:
  /// **'Block'**
  String get appGroupsBlock;

  /// ADR-0037: snackbar when blocking or unblocking a group fails. Arabic is a draft pending Karim's review.
  ///
  /// In en, this message translates to:
  /// **'Could not save the change. Try again.'**
  String get appGroupsSaveFailed;

  /// No description provided for @setupMonitoringTitle.
  ///
  /// In en, this message translates to:
  /// **'Which apps should OSRA watch for you?'**
  String get setupMonitoringTitle;

  /// No description provided for @setupMonitoringAppBarTitle.
  ///
  /// In en, this message translates to:
  /// **'Social apps'**
  String get setupMonitoringAppBarTitle;

  /// No description provided for @setupMonitoringIntro.
  ///
  /// In en, this message translates to:
  /// **'OSRA checks messages in these apps for signs of bullying, grooming or self-harm, and tells you when it finds something. Tick the apps you want; you can change this any time in the rules.'**
  String get setupMonitoringIntro;

  /// No description provided for @setupMonitoringConsent.
  ///
  /// In en, this message translates to:
  /// **'A flagged message excerpt is kept for 90 days and an alert for 12 months. Nothing is read from an app you untick.'**
  String get setupMonitoringConsent;

  /// No description provided for @setupMonitoringContinue.
  ///
  /// In en, this message translates to:
  /// **'Continue'**
  String get setupMonitoringContinue;

  /// ADR-0037 decision 3: under a blocked app rule when the child has an iPhone, where a blocked app id is hidden rather than shielded. Arabic is a draft pending Karim's review.
  ///
  /// In en, this message translates to:
  /// **'On the iPhone, this app is hidden instead of showing the OSRA Kids screen.'**
  String get appRuleHiddenOnIphone;

  /// No description provided for @alertTitleRing.
  ///
  /// In en, this message translates to:
  /// **'Phone ring'**
  String get alertTitleRing;

  /// No description provided for @alertBodyRingChildDismissed.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{The ring alert was dismissed on the phone. It is ringing again.} other{The ring alert was dismissed on the phone {count} times. It is still ringing.}}'**
  String alertBodyRingChildDismissed(int count);

  /// No description provided for @alertBodyRingPinStopped.
  ///
  /// In en, this message translates to:
  /// **'The ring was stopped on the phone with the parent PIN.'**
  String get alertBodyRingPinStopped;

  /// No description provided for @alertBodyRingParentStopped.
  ///
  /// In en, this message translates to:
  /// **'A parent stopped the ring from the OSRA app.'**
  String get alertBodyRingParentStopped;

  /// No description provided for @alertBodyRingTimedOut.
  ///
  /// In en, this message translates to:
  /// **'The ring ended by itself after 5 minutes.'**
  String get alertBodyRingTimedOut;

  /// No description provided for @alertBodyRingAfterRestart.
  ///
  /// In en, this message translates to:
  /// **'The ring ended after the phone was restarted.'**
  String get alertBodyRingAfterRestart;

  /// No description provided for @commandRefusedRingUnsupportedOs.
  ///
  /// In en, this message translates to:
  /// **'This iPhone cannot ring yet. It needs iOS 26 or later.'**
  String get commandRefusedRingUnsupportedOs;

  /// No description provided for @commandRefusedRingAlarmPermission.
  ///
  /// In en, this message translates to:
  /// **'{device} didn\'t ring: ringing is off on that device. Ask your child to open OSRA Kids there and turn ringing on in Settings.'**
  String commandRefusedRingAlarmPermission(String device);

  /// No description provided for @webSiteNamesOnlyNote.
  ///
  /// In en, this message translates to:
  /// **'Names of sites and online services this phone connected to, not the pages opened. Kept for 90 days.'**
  String get webSiteNamesOnlyNote;

  /// No description provided for @webSiteVisits.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Visited once} other{Visited {count} times}}'**
  String webSiteVisits(int count);

  /// No description provided for @webSiteSeenRange.
  ///
  /// In en, this message translates to:
  /// **'{first} to {last}'**
  String webSiteSeenRange(String first, String last);

  /// No description provided for @webSitesSummary.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No sites visited} =1{1 site visited} other{{count} sites visited}}'**
  String webSitesSummary(int count);

  /// No description provided for @showPassword.
  ///
  /// In en, this message translates to:
  /// **'Show password'**
  String get showPassword;

  /// No description provided for @hidePassword.
  ///
  /// In en, this message translates to:
  /// **'Hide password'**
  String get hidePassword;

  /// No description provided for @passwordMinHint.
  ///
  /// In en, this message translates to:
  /// **'At least 12 characters.'**
  String get passwordMinHint;

  /// No description provided for @familyNameHelper.
  ///
  /// In en, this message translates to:
  /// **'Other parents you invite will see this.'**
  String get familyNameHelper;

  /// No description provided for @errorNoConnection.
  ///
  /// In en, this message translates to:
  /// **'Can\'t reach OSRA. Check your internet connection and try again.'**
  String get errorNoConnection;

  /// No description provided for @errorCheckServerAddress.
  ///
  /// In en, this message translates to:
  /// **'If you set a server address, check it too.'**
  String get errorCheckServerAddress;

  /// No description provided for @errorServerUnavailable.
  ///
  /// In en, this message translates to:
  /// **'OSRA is not responding right now. Try again in a few minutes.'**
  String get errorServerUnavailable;

  /// No description provided for @errorSomethingWentWrong.
  ///
  /// In en, this message translates to:
  /// **'Something went wrong. Try again.'**
  String get errorSomethingWentWrong;

  /// No description provided for @authSignInFailed.
  ///
  /// In en, this message translates to:
  /// **'Something went wrong. Try again.'**
  String get authSignInFailed;

  /// No description provided for @authMfaReenrollRequired.
  ///
  /// In en, this message translates to:
  /// **'Your two-step verification was reset, but the new authenticator isn\'t set up yet. Tap \"Lost your authenticator?\" and request a reset again.'**
  String get authMfaReenrollRequired;

  /// No description provided for @familyInviteFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t send invite. Check the email and try again.'**
  String get familyInviteFailed;

  /// No description provided for @digestPrefsTimezonePickerTitle.
  ///
  /// In en, this message translates to:
  /// **'Choose time zone'**
  String get digestPrefsTimezonePickerTitle;

  /// No description provided for @digestPrefsTimezoneSearchHint.
  ///
  /// In en, this message translates to:
  /// **'Search city or offset (for example Dubai, +4)'**
  String get digestPrefsTimezoneSearchHint;

  /// No description provided for @digestPrefsTimezoneEmpty.
  ///
  /// In en, this message translates to:
  /// **'No matching time zones'**
  String get digestPrefsTimezoneEmpty;

  /// No description provided for @alertDeviceRestartedTitle.
  ///
  /// In en, this message translates to:
  /// **'Device restarted'**
  String get alertDeviceRestartedTitle;

  /// No description provided for @alertCategoryDeviceRestarted.
  ///
  /// In en, this message translates to:
  /// **'Device restart'**
  String get alertCategoryDeviceRestarted;

  /// No description provided for @alertAtTime.
  ///
  /// In en, this message translates to:
  /// **'at {time}'**
  String alertAtTime(String time);

  /// No description provided for @alertYesterdayAtTime.
  ///
  /// In en, this message translates to:
  /// **'yesterday at {time}'**
  String alertYesterdayAtTime(String time);

  /// No description provided for @alertOnDateAtTime.
  ///
  /// In en, this message translates to:
  /// **'on {date} at {time}'**
  String alertOnDateAtTime(String date, String time);

  /// No description provided for @alertDetailSent.
  ///
  /// In en, this message translates to:
  /// **'Sent {when}'**
  String alertDetailSent(String when);

  /// Timestamp label for OSRA-recorded alerts, flagged messages, and searches where the timestamp is server recording time rather than original send time (#1575).
  ///
  /// In en, this message translates to:
  /// **'Recorded by OSRA {when}'**
  String alertDetailRecorded(String when);

  /// No description provided for @alertDeviceRestartedBodyMinutes.
  ///
  /// In en, this message translates to:
  /// **'{device} restarted {when} and was back {minutes, plural, =0{in less than a minute} =1{after 1 minute} other{after {minutes} minutes}}.'**
  String alertDeviceRestartedBodyMinutes(
      String device, String when, int minutes);

  /// No description provided for @alertDeviceRestartedBodyHours.
  ///
  /// In en, this message translates to:
  /// **'{device} restarted {when} and was back after about {hours, plural, =1{1 hour} other{{hours} hours}}.'**
  String alertDeviceRestartedBodyHours(String device, String when, int hours);

  /// No description provided for @alertTitleSocialConcern.
  ///
  /// In en, this message translates to:
  /// **'Social safety alert'**
  String get alertTitleSocialConcern;

  /// No description provided for @alertTitleGamingChat.
  ///
  /// In en, this message translates to:
  /// **'Gaming chat alert'**
  String get alertTitleGamingChat;

  /// No description provided for @alertCategorySocialConcern.
  ///
  /// In en, this message translates to:
  /// **'Social safety'**
  String get alertCategorySocialConcern;

  /// No description provided for @alertCategoryGamingChat.
  ///
  /// In en, this message translates to:
  /// **'Gaming chat'**
  String get alertCategoryGamingChat;

  /// No description provided for @socialAlertFlaggedInApp.
  ///
  /// In en, this message translates to:
  /// **'Flagged for review in {app}'**
  String socialAlertFlaggedInApp(String app);

  /// No description provided for @socialAlertOpenActivity.
  ///
  /// In en, this message translates to:
  /// **'Open Social activity'**
  String get socialAlertOpenActivity;

  /// No description provided for @socialAlertPreviewNoPermissionTitle.
  ///
  /// In en, this message translates to:
  /// **'Preview unavailable for your account'**
  String get socialAlertPreviewNoPermissionTitle;

  /// No description provided for @socialAlertPreviewNoPermissionBody.
  ///
  /// In en, this message translates to:
  /// **'Ask the family owner to enable Social access to view the encrypted preview. Alert details and the conversation guide remain available here.'**
  String get socialAlertPreviewNoPermissionBody;

  /// No description provided for @socialAlertPreviewExpiredTitle.
  ///
  /// In en, this message translates to:
  /// **'Preview no longer available'**
  String get socialAlertPreviewExpiredTitle;

  /// No description provided for @socialAlertPreviewExpiredBody.
  ///
  /// In en, this message translates to:
  /// **'The encrypted preview has expired or was not stored for this alert. Alert details and the conversation guide remain saved here.'**
  String get socialAlertPreviewExpiredBody;

  /// No description provided for @socialAlertUnavailableTitle.
  ///
  /// In en, this message translates to:
  /// **'Alert unavailable'**
  String get socialAlertUnavailableTitle;

  /// No description provided for @socialAlertUnavailableBody.
  ///
  /// In en, this message translates to:
  /// **'This alert could not be found. Open Alerts to review recent activity.'**
  String get socialAlertUnavailableBody;

  /// No description provided for @socialAlertViewAll.
  ///
  /// In en, this message translates to:
  /// **'All alerts'**
  String get socialAlertViewAll;

  /// No description provided for @locationUpdatedJustNow.
  ///
  /// In en, this message translates to:
  /// **'Updated just now'**
  String get locationUpdatedJustNow;

  /// No description provided for @locationUpdatedMinutes.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Updated 1 min ago} other{Updated {count} min ago}}'**
  String locationUpdatedMinutes(int count);

  /// No description provided for @locationUpdatedHours.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Updated 1 hour ago} other{Updated {count} hours ago}}'**
  String locationUpdatedHours(int count);

  /// No description provided for @locationUpdatedDays.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Updated 1 day ago} other{Updated {count} days ago}}'**
  String locationUpdatedDays(int count);

  /// No description provided for @locationUpdatedUnknown.
  ///
  /// In en, this message translates to:
  /// **'Update time unknown'**
  String get locationUpdatedUnknown;

  /// No description provided for @locationFindingAddress.
  ///
  /// In en, this message translates to:
  /// **'Finding address…'**
  String get locationFindingAddress;

  /// No description provided for @locationAddressUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Address not available'**
  String get locationAddressUnavailable;

  /// No description provided for @locationMapSemantics.
  ///
  /// In en, this message translates to:
  /// **'Map showing where {name} is'**
  String locationMapSemantics(String name);

  /// No description provided for @locationRecentre.
  ///
  /// In en, this message translates to:
  /// **'Centre on the latest location'**
  String get locationRecentre;

  /// No description provided for @undo.
  ///
  /// In en, this message translates to:
  /// **'Undo'**
  String get undo;

  /// No description provided for @hoursShort.
  ///
  /// In en, this message translates to:
  /// **'{hours} h'**
  String hoursShort(int hours);

  /// No description provided for @appStateAllowed.
  ///
  /// In en, this message translates to:
  /// **'Allowed'**
  String get appStateAllowed;

  /// No description provided for @appStateBlocked.
  ///
  /// In en, this message translates to:
  /// **'Blocked'**
  String get appStateBlocked;

  /// No description provided for @appStateLimit.
  ///
  /// In en, this message translates to:
  /// **'Limit {limit} a day'**
  String appStateLimit(String limit);

  /// No description provided for @appAllowedSnack.
  ///
  /// In en, this message translates to:
  /// **'{app} allowed'**
  String appAllowedSnack(String app);

  /// No description provided for @appLimitSnack.
  ///
  /// In en, this message translates to:
  /// **'{app} limited to {limit} a day'**
  String appLimitSnack(String app, String limit);

  /// No description provided for @appsFilterAll.
  ///
  /// In en, this message translates to:
  /// **'All ({count})'**
  String appsFilterAll(int count);

  /// No description provided for @appsFilterBlocked.
  ///
  /// In en, this message translates to:
  /// **'Blocked ({count})'**
  String appsFilterBlocked(int count);

  /// No description provided for @appsFilterLimited.
  ///
  /// In en, this message translates to:
  /// **'Time limits ({count})'**
  String appsFilterLimited(int count);

  /// No description provided for @appsNoMatch.
  ///
  /// In en, this message translates to:
  /// **'No apps match'**
  String get appsNoMatch;

  /// No description provided for @appsSentToPhone.
  ///
  /// In en, this message translates to:
  /// **'Sent to phone'**
  String get appsSentToPhone;

  /// P-12 (#1182 pair): browser coverage for an iPhone-only child.
  ///
  /// In en, this message translates to:
  /// **'Not yet available on iPhone'**
  String get appsNotYetOnIphone;

  /// #1046, UI/UX Bureau 7120870405: neutral empty-state card title for iPhone children on Apps and Reports.
  ///
  /// In en, this message translates to:
  /// **'App details stay on {child}\'s iPhone'**
  String iphoneAppDetailsTitle(String child);

  /// #1046, UI/UX Bureau 7120870405: neutral empty-state card body for iPhone children on Apps and Reports.
  ///
  /// In en, this message translates to:
  /// **'Apple doesn\'t share the list of apps or minutes used with other apps. You can still block apps and set limits from {child}\'s iPhone.'**
  String iphoneAppDetailsBody(String child);

  /// #1046, UI/UX Bureau 7120870405: button opening the 3-step iPhone app control explanation sheet.
  ///
  /// In en, this message translates to:
  /// **'How it works'**
  String get iphoneAppDetailsHowItWorks;

  /// #1046, UI/UX Bureau 7120870405: replaces the screen-time bar on Dashboard and child profile for iPhone-only children.
  ///
  /// In en, this message translates to:
  /// **'Screen time: shown on {child}\'s iPhone'**
  String screenTimeShownOnIphone(String child);

  /// #1046: title of the 3-step sheet opened by How it works.
  ///
  /// In en, this message translates to:
  /// **'How app control works on iPhone'**
  String get iphoneHowItWorksTitle;

  /// #1046: step 1 in the How it works sheet.
  ///
  /// In en, this message translates to:
  /// **'Open OSRA Kids on {child}\'s iPhone and group the apps you want to manage.'**
  String iphoneHowItWorksStep1(String child);

  /// #1046: step 2 in the How it works sheet.
  ///
  /// In en, this message translates to:
  /// **'Each app group appears in OSRA on your phone so you can block or allow it anytime.'**
  String get iphoneHowItWorksStep2;

  /// #1046: step 3 in the How it works sheet.
  ///
  /// In en, this message translates to:
  /// **'To check minutes used per app, open Settings > Screen Time on {child}\'s iPhone.'**
  String iphoneHowItWorksStep3(String child);

  /// No description provided for @appAboutThisApp.
  ///
  /// In en, this message translates to:
  /// **'About this app'**
  String get appAboutThisApp;

  /// No description provided for @appBlockedNamedSnack.
  ///
  /// In en, this message translates to:
  /// **'{app} blocked'**
  String appBlockedNamedSnack(String app);

  /// No description provided for @socialCheckMessagesIn.
  ///
  /// In en, this message translates to:
  /// **'Check messages in'**
  String get socialCheckMessagesIn;

  /// No description provided for @socialNotOnChildPhone.
  ///
  /// In en, this message translates to:
  /// **'Not on {child}\'s phone ({count})'**
  String socialNotOnChildPhone(String child, int count);

  /// No description provided for @socialChecking.
  ///
  /// In en, this message translates to:
  /// **'Checking'**
  String get socialChecking;

  /// No description provided for @socialOff.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get socialOff;

  /// No description provided for @socialCommentsAndChats.
  ///
  /// In en, this message translates to:
  /// **'Comments and chats'**
  String get socialCommentsAndChats;

  /// #1305 item 4: Social tab row title for one YouTube search the child made.
  ///
  /// In en, this message translates to:
  /// **'Searched: “{query}”'**
  String socialSearchedRow(String query);

  /// No description provided for @socialNewAppsBanner.
  ///
  /// In en, this message translates to:
  /// **'You can now choose YouTube, Telegram, Reddit and Messenger too.'**
  String get socialNewAppsBanner;

  /// No description provided for @socialPrivacyLine.
  ///
  /// In en, this message translates to:
  /// **'OSRA only flags concerning messages. It never shows you every chat.'**
  String get socialPrivacyLine;

  /// #1856: parent switch title for checking searches in other supported apps (in_app_search).
  ///
  /// In en, this message translates to:
  /// **'Searches in other apps'**
  String get socialInAppSearchTitle;

  /// #1856: parent switch description for in_app_search naming the four excluded sensitive kinds.
  ///
  /// In en, this message translates to:
  /// **'Check searches in apps like games, video and shopping apps. Maps, banking, health and helpline apps are never checked.'**
  String get socialInAppSearchDesc;

  /// No description provided for @selectAll.
  ///
  /// In en, this message translates to:
  /// **'Select all'**
  String get selectAll;

  /// No description provided for @socialAlertCountTitle.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 concerning message on {app}} other{{count} concerning messages on {app}}}'**
  String socialAlertCountTitle(int count, String app);

  /// No description provided for @socialAlertFromContactOnly.
  ///
  /// In en, this message translates to:
  /// **'From {contact}'**
  String socialAlertFromContactOnly(String contact);

  /// No description provided for @socialAlertLatestAt.
  ///
  /// In en, this message translates to:
  /// **'Latest {time}'**
  String socialAlertLatestAt(String time);

  /// No description provided for @socialAlertUnknownContact.
  ///
  /// In en, this message translates to:
  /// **'an unknown contact'**
  String get socialAlertUnknownContact;

  /// No description provided for @socialAlertMorePush.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 more concerning message for {child} on {app}} other{{count} more concerning messages for {child} on {app}}}'**
  String socialAlertMorePush(int count, String child, String app);

  /// No description provided for @socialAlertNewSince.
  ///
  /// In en, this message translates to:
  /// **'+{count} new'**
  String socialAlertNewSince(int count);

  /// No description provided for @phoneSetupStepsLeftThisPhone.
  ///
  /// In en, this message translates to:
  /// **'Setting up this phone: {count, plural, =1{1 step} other{{count} steps}} left'**
  String phoneSetupStepsLeftThisPhone(int count);

  /// No description provided for @phoneSetupProtected.
  ///
  /// In en, this message translates to:
  /// **'This phone is protected.'**
  String get phoneSetupProtected;

  /// No description provided for @phoneSetupStepsLeft.
  ///
  /// In en, this message translates to:
  /// **'Setting up {childName}\'s phone: {count, plural, =1{1 step} other{{count} steps}} left'**
  String phoneSetupStepsLeft(String childName, int count);

  /// No description provided for @alertTitleSetupComplete.
  ///
  /// In en, this message translates to:
  /// **'Phone is protected'**
  String get alertTitleSetupComplete;

  /// No description provided for @alertTitleSetupIncomplete.
  ///
  /// In en, this message translates to:
  /// **'Phone setup needs attention'**
  String get alertTitleSetupIncomplete;

  /// No description provided for @alertBodySetupCompleted.
  ///
  /// In en, this message translates to:
  /// **'{childName}\'s phone is protected.'**
  String alertBodySetupCompleted(String childName);

  /// No description provided for @alertBodySetupIncomplete.
  ///
  /// In en, this message translates to:
  /// **'{childName}\'s phone still has {count, plural, =1{1 setup step} other{{count} setup steps}} left after 30 minutes{steps}.'**
  String alertBodySetupIncomplete(String childName, int count, String steps);

  /// No description provided for @alertBodySetupIncompleteGeneric.
  ///
  /// In en, this message translates to:
  /// **'{childName}\'s phone setup is still incomplete after 30 minutes.'**
  String alertBodySetupIncompleteGeneric(String childName);

  /// No description provided for @alertBodyDataCleared.
  ///
  /// In en, this message translates to:
  /// **'OSRA Kids was reinstalled on {model}. Its protection was off until it was paired again.'**
  String alertBodyDataCleared(String model);

  /// No description provided for @alertBodyAppUninstalled.
  ///
  /// In en, this message translates to:
  /// **'OSRA Kids was uninstalled from {childName}\'s {model}.'**
  String alertBodyAppUninstalled(String childName, String model);

  /// No description provided for @alertBodyLockScreenMissing.
  ///
  /// In en, this message translates to:
  /// **'OSRA can\'t show the lock screen on {model} right now and keeps trying. An error can cause this too. Please check the computer yourself.'**
  String alertBodyLockScreenMissing(String model);

  /// No description provided for @alertBodyProtectionRemovedForUninstall.
  ///
  /// In en, this message translates to:
  /// **'The parent PIN was used to turn off OSRA\'s protection on your child\'s device, so the app can now be uninstalled. If you or another parent didn\'t do this, check the device.'**
  String get alertBodyProtectionRemovedForUninstall;

  /// No description provided for @accessRequestTitle.
  ///
  /// In en, this message translates to:
  /// **'{child} asks to use {app}'**
  String accessRequestTitle(String child, String app);

  /// No description provided for @accessRequestBlockedTitle.
  ///
  /// In en, this message translates to:
  /// **'{app} was blocked on {child}\'s phone'**
  String accessRequestBlockedTitle(String app, String child);

  /// No description provided for @accessRequestBody.
  ///
  /// In en, this message translates to:
  /// **'{child} tapped \"Request access\" on the block screen.'**
  String accessRequestBody(String child);

  /// No description provided for @accessRequestBlockedBody.
  ///
  /// In en, this message translates to:
  /// **'{child} tried to open it. Nothing for you to do.'**
  String accessRequestBlockedBody(String child);

  /// No description provided for @accessRequestAllow.
  ///
  /// In en, this message translates to:
  /// **'Allow'**
  String get accessRequestAllow;

  /// No description provided for @accessRequestAllowing.
  ///
  /// In en, this message translates to:
  /// **'Allowing…'**
  String get accessRequestAllowing;

  /// No description provided for @accessRequestKeepBlocked.
  ///
  /// In en, this message translates to:
  /// **'Keep blocked'**
  String get accessRequestKeepBlocked;

  /// No description provided for @accessRequestDisclosure.
  ///
  /// In en, this message translates to:
  /// **'{app} will be allowed from now on. Bedtime, school time and Pause still apply.'**
  String accessRequestDisclosure(String app);

  /// No description provided for @accessRequestAllowFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t allow {app}. Check your connection and try again.'**
  String accessRequestAllowFailed(String app);

  /// No description provided for @accessRequestReadOnly.
  ///
  /// In en, this message translates to:
  /// **'Only {owner} can answer this request. Ask them to open OSRA.'**
  String accessRequestReadOnly(String owner);

  /// No description provided for @accessRequestAllowedBy.
  ///
  /// In en, this message translates to:
  /// **'{actor} allowed {app}{timeSuffix}'**
  String accessRequestAllowedBy(String actor, String app, String timeSuffix);

  /// No description provided for @accessRequestKeptBlockedBy.
  ///
  /// In en, this message translates to:
  /// **'{actor} kept {app} blocked{timeSuffix}'**
  String accessRequestKeptBlockedBy(
      String actor, String app, String timeSuffix);

  /// No description provided for @accessRequestAllowedByYou.
  ///
  /// In en, this message translates to:
  /// **'You allowed {app}{timeSuffix}'**
  String accessRequestAllowedByYou(String app, String timeSuffix);

  /// No description provided for @accessRequestKeptBlockedByYou.
  ///
  /// In en, this message translates to:
  /// **'You kept {app} blocked{timeSuffix}'**
  String accessRequestKeptBlockedByYou(String app, String timeSuffix);

  /// No description provided for @accessRequestHandled.
  ///
  /// In en, this message translates to:
  /// **'This request was handled'**
  String get accessRequestHandled;

  /// No description provided for @accessRequestAllowedSnack.
  ///
  /// In en, this message translates to:
  /// **'You allowed {app}'**
  String accessRequestAllowedSnack(String app);

  /// No description provided for @accessRequestKeptBlockedSnack.
  ///
  /// In en, this message translates to:
  /// **'You kept {app} blocked'**
  String accessRequestKeptBlockedSnack(String app);

  /// No description provided for @accessRequestAllowLabel.
  ///
  /// In en, this message translates to:
  /// **'Allow {app}'**
  String accessRequestAllowLabel(String app);

  /// No description provided for @accessRequestKeepBlockedLabel.
  ///
  /// In en, this message translates to:
  /// **'Keep {app} blocked'**
  String accessRequestKeepBlockedLabel(String app);

  /// No description provided for @alertsOffBannerBody.
  ///
  /// In en, this message translates to:
  /// **'Alerts are off. You won\'t hear about urgent messages.'**
  String get alertsOffBannerBody;

  /// No description provided for @alertsOffTurnOnAction.
  ///
  /// In en, this message translates to:
  /// **'Turn on alerts'**
  String get alertsOffTurnOnAction;

  /// No description provided for @pairP05Title.
  ///
  /// In en, this message translates to:
  /// **'Connect {child}\'s phone'**
  String pairP05Title(String child);

  /// No description provided for @pairP05TitleGeneric.
  ///
  /// In en, this message translates to:
  /// **'Connect your child\'s phone'**
  String get pairP05TitleGeneric;

  /// No description provided for @pairP05Subtitle.
  ///
  /// In en, this message translates to:
  /// **'On {child}\'s phone, install OSRA Kids, then scan this.'**
  String pairP05Subtitle(String child);

  /// No description provided for @pairP05SubtitleGeneric.
  ///
  /// In en, this message translates to:
  /// **'Install OSRA Kids on the child\'s phone, then scan this.'**
  String get pairP05SubtitleGeneric;

  /// No description provided for @pairP05OrTypeCode.
  ///
  /// In en, this message translates to:
  /// **'Or type this code'**
  String get pairP05OrTypeCode;

  /// No description provided for @pairP05ValidFor.
  ///
  /// In en, this message translates to:
  /// **'Valid for {time}'**
  String pairP05ValidFor(String time);

  /// No description provided for @pairP05CodeExpired.
  ///
  /// In en, this message translates to:
  /// **'Code expired'**
  String get pairP05CodeExpired;

  /// No description provided for @pairP05NewCode.
  ///
  /// In en, this message translates to:
  /// **'New code'**
  String get pairP05NewCode;

  /// No description provided for @pairP05WaitingFor.
  ///
  /// In en, this message translates to:
  /// **'Waiting for {child}\'s phone…'**
  String pairP05WaitingFor(String child);

  /// No description provided for @pairP05WaitingGeneric.
  ///
  /// In en, this message translates to:
  /// **'Waiting for the child\'s phone…'**
  String get pairP05WaitingGeneric;

  /// No description provided for @pairP05Connected.
  ///
  /// In en, this message translates to:
  /// **'Phone connected.'**
  String get pairP05Connected;

  /// No description provided for @pairP05SendInstallLink.
  ///
  /// In en, this message translates to:
  /// **'Send install link'**
  String get pairP05SendInstallLink;

  /// No description provided for @pairP05InstallLinkCopied.
  ///
  /// In en, this message translates to:
  /// **'Install link copied to share.'**
  String get pairP05InstallLinkCopied;

  /// No description provided for @pairP05InstallShareText.
  ///
  /// In en, this message translates to:
  /// **'Open this link on the child\'s device to install OSRA Kids.'**
  String get pairP05InstallShareText;

  /// No description provided for @pairP05SkipForNow.
  ///
  /// In en, this message translates to:
  /// **'Skip for now'**
  String get pairP05SkipForNow;

  /// No description provided for @timeRequestTitle.
  ///
  /// In en, this message translates to:
  /// **'{child} asked for {minutes} more minutes today'**
  String timeRequestTitle(String child, int minutes);

  /// Historical extra-time request title in Alerts using the server-supplied family-local date (#1602).
  ///
  /// In en, this message translates to:
  /// **'{child} asked for {minutes} more minutes on {date}'**
  String timeRequestTitleOnDate(String child, int minutes, String date);

  /// Body subtitle for a prior-day extra-time request using the server-supplied family-local date (#1602).
  ///
  /// In en, this message translates to:
  /// **'Extra screen time for {date}'**
  String extraScreenTimeForDate(String date);

  /// No description provided for @extraScreenTimeExpired.
  ///
  /// In en, this message translates to:
  /// **'Extra screen time request from an earlier day'**
  String get extraScreenTimeExpired;

  /// Shown in place of Grant/Decline when an unresolved extra-time request's family day has passed (#1602).
  ///
  /// In en, this message translates to:
  /// **'Expired — this request was for {date}'**
  String timeRequestExpiredOnDate(String date);

  /// No description provided for @timeRequestExpired.
  ///
  /// In en, this message translates to:
  /// **'This request has expired'**
  String get timeRequestExpired;

  /// No description provided for @timeRequestGrant.
  ///
  /// In en, this message translates to:
  /// **'+{minutes} min'**
  String timeRequestGrant(String minutes);

  /// No description provided for @timeRequestDecline.
  ///
  /// In en, this message translates to:
  /// **'Not today'**
  String get timeRequestDecline;

  /// No description provided for @timeRequestGrantedBy.
  ///
  /// In en, this message translates to:
  /// **'{actor} already gave {minutes} minutes today'**
  String timeRequestGrantedBy(String actor, int minutes);

  /// No description provided for @timeRequestGrantedByYou.
  ///
  /// In en, this message translates to:
  /// **'You already gave {minutes} minutes today'**
  String timeRequestGrantedByYou(int minutes);

  /// Receipt text for an answered extra-time request from an earlier family day (#1602).
  ///
  /// In en, this message translates to:
  /// **'{actor} gave {minutes} minutes'**
  String timeRequestGrantedEarlierBy(String actor, int minutes);

  /// Receipt text for an answered extra-time request decided by this parent on an earlier family day (#1602).
  ///
  /// In en, this message translates to:
  /// **'You gave {minutes} minutes'**
  String timeRequestGrantedEarlierByYou(int minutes);

  /// No description provided for @timeRequestDeclinedBy.
  ///
  /// In en, this message translates to:
  /// **'{actor} already declined this request'**
  String timeRequestDeclinedBy(String actor);

  /// No description provided for @timeRequestDeclinedByYou.
  ///
  /// In en, this message translates to:
  /// **'You already declined this request'**
  String get timeRequestDeclinedByYou;

  /// No description provided for @timeRequestDecidedAt.
  ///
  /// In en, this message translates to:
  /// **'Decided {time}'**
  String timeRequestDecidedAt(String time);

  /// Home snackbar right after THIS parent grants an extra-time request (#1573). Not used for another caregiver's answer.
  ///
  /// In en, this message translates to:
  /// **'Gave {child} {minutes} more minutes'**
  String homeTimeRequestGrantedSnack(String child, int minutes);

  /// Home snackbar right after THIS parent declines (Not today) an extra-time request (#1573).
  ///
  /// In en, this message translates to:
  /// **'Declined {child}\'s request'**
  String homeTimeRequestDeclinedSnack(String child);

  /// No description provided for @alertExcerptLimit.
  ///
  /// In en, this message translates to:
  /// **'You see a short excerpt, not the whole conversation.'**
  String get alertExcerptLimit;

  /// No description provided for @p15CanBeWrong.
  ///
  /// In en, this message translates to:
  /// **'Possible concern — automatic checks can be wrong.'**
  String get p15CanBeWrong;

  /// No description provided for @p15PreviewLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load the preview. Check your connection and try again.'**
  String get p15PreviewLoadFailed;

  /// No description provided for @p15ActionsHeader.
  ///
  /// In en, this message translates to:
  /// **'What you can do'**
  String get p15ActionsHeader;

  /// No description provided for @p15TalkWithChild.
  ///
  /// In en, this message translates to:
  /// **'Talk with {child}'**
  String p15TalkWithChild(String child);

  /// No description provided for @p15HelpChildBlockContact.
  ///
  /// In en, this message translates to:
  /// **'Help {child} block {contact}'**
  String p15HelpChildBlockContact(String child, String contact);

  /// No description provided for @p15HelpBlockGuideBody.
  ///
  /// In en, this message translates to:
  /// **'Sit with {child} and open {app} together to block {contact} and mute their messages.'**
  String p15HelpBlockGuideBody(String child, String app, String contact);

  /// No description provided for @p15AdjustLimits.
  ///
  /// In en, this message translates to:
  /// **'Adjust screen time & bedtime'**
  String get p15AdjustLimits;

  /// No description provided for @p15ReviewAppRules.
  ///
  /// In en, this message translates to:
  /// **'Review app rules'**
  String get p15ReviewAppRules;

  /// No description provided for @p15IphoneNotYet.
  ///
  /// In en, this message translates to:
  /// **'Not yet available on iPhone'**
  String get p15IphoneNotYet;

  /// No description provided for @p14LevelUrgent.
  ///
  /// In en, this message translates to:
  /// **'Urgent'**
  String get p14LevelUrgent;

  /// No description provided for @p14LevelCheckSoon.
  ///
  /// In en, this message translates to:
  /// **'Check soon'**
  String get p14LevelCheckSoon;

  /// No description provided for @p14LevelInfo.
  ///
  /// In en, this message translates to:
  /// **'Info'**
  String get p14LevelInfo;

  /// No description provided for @p14FilterAll.
  ///
  /// In en, this message translates to:
  /// **'All'**
  String get p14FilterAll;

  /// No description provided for @p14GroupedCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 time · last {time}} other{{count} times · last {time}}}'**
  String p14GroupedCount(int count, String time);

  /// Under a web-filter category that is switched on, when one of the child's phones can't block it. {device} is the phone's name. Never name another version of the app here.
  ///
  /// In en, this message translates to:
  /// **'Not blocked on {device}'**
  String webCategoryNotBlockedOn(String device);

  /// #2288: above the web-filter categories, for each of the child's iPhones whose OSRA Kids blocks adult websites. {device} is the phone's name. It stands there whether the adult category is on or off, so it says what the phone can do.
  ///
  /// In en, this message translates to:
  /// **'On {device}, OSRA can only block adult websites and the sites you add.'**
  String webFilterIphoneCan(String device);

  /// #2288: in place of "Blocked" on a web-filter category that is switched on, when the child has only iPhones and no iPhone can block it. Short: it stands beside the category's name.
  ///
  /// In en, this message translates to:
  /// **'Not on iPhone'**
  String get webCategoryNotOnIphone;

  /// #2288: above a list of blocked or allowed sites that is longer than an iPhone takes. The sites after the first {count} have no effect on that phone. {device} is the phone's name.
  ///
  /// In en, this message translates to:
  /// **'On {device}, only the first {count} sites in this list count.'**
  String webSitesFirstOnly(int count, String device);

  /// #2288: browsers card, when all of the child's iPhones block adult websites. Replaces p12IphoneBlockedSitesOnly there.
  ///
  /// In en, this message translates to:
  /// **'On iPhone, this works in Safari and other browsers. SafeSearch and YouTube Restricted Mode aren\'t available on iPhone yet.'**
  String get webFilterIphoneBrowsers;

  /// P-12: pill on the enforcement banner when the filter is not applied on a device (UI/UX Bureau 7204314039).
  ///
  /// In en, this message translates to:
  /// **'Not blocking yet'**
  String get p12NotBlockingYet;

  /// P-12 browsers card for an iPhone child whose phone has reported the web filter (ready or degraded). Blocked sites apply through WebContentSettings (WebKit browsers only); categories and SafeSearch don't exist on iPhone yet. UI/UX Bureau 7224921514 on #1280.
  ///
  /// In en, this message translates to:
  /// **'On iPhone, the sites you block are blocked in Safari and other browsers. Categories and SafeSearch aren\'t available on iPhone yet.'**
  String get p12IphoneBlockedSitesOnly;

  /// P-12: button on one recently blocked site; opens the prefilled Allow a site dialog.
  ///
  /// In en, this message translates to:
  /// **'Allow site'**
  String get p12AllowSite;

  /// P-12: card title over the recent blocks (hidden whole when the server withholds host names).
  ///
  /// In en, this message translates to:
  /// **'Recently blocked'**
  String get p12RecentlyBlocked;

  /// P-12: dialog title when adding a site to always block.
  ///
  /// In en, this message translates to:
  /// **'Block a site'**
  String get p12BlockSiteTitle;

  /// P-12: dialog title when adding a site to always allow, including from Allow site.
  ///
  /// In en, this message translates to:
  /// **'Allow a site'**
  String get p12AllowSiteTitle;

  /// No description provided for @privacyMenu.
  ///
  /// In en, this message translates to:
  /// **'Privacy and data'**
  String get privacyMenu;

  /// No description provided for @privacyTitle.
  ///
  /// In en, this message translates to:
  /// **'Privacy and data'**
  String get privacyTitle;

  /// No description provided for @privacyKeptHeader.
  ///
  /// In en, this message translates to:
  /// **'Kept, then deleted automatically'**
  String get privacyKeptHeader;

  /// No description provided for @privacyFullDetails.
  ///
  /// In en, this message translates to:
  /// **'Full details'**
  String get privacyFullDetails;

  /// No description provided for @privacyRowExcerpts.
  ///
  /// In en, this message translates to:
  /// **'Flagged message parts'**
  String get privacyRowExcerpts;

  /// No description provided for @privacyRowAlerts.
  ///
  /// In en, this message translates to:
  /// **'Alerts'**
  String get privacyRowAlerts;

  /// No description provided for @privacyRowLocation.
  ///
  /// In en, this message translates to:
  /// **'Location history'**
  String get privacyRowLocation;

  /// No description provided for @privacyRowStoredIn.
  ///
  /// In en, this message translates to:
  /// **'Stored in'**
  String get privacyRowStoredIn;

  /// No description provided for @privacyStorageFrankfurt.
  ///
  /// In en, this message translates to:
  /// **'European Union (Frankfurt, Germany)'**
  String get privacyStorageFrankfurt;

  /// No description provided for @privacyStorageStockholm.
  ///
  /// In en, this message translates to:
  /// **'European Union (Stockholm, Sweden)'**
  String get privacyStorageStockholm;

  /// No description provided for @privacyStorageIreland.
  ///
  /// In en, this message translates to:
  /// **'European Union (Ireland)'**
  String get privacyStorageIreland;

  /// No description provided for @reportWindowDays.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 day} other{{count} days}}'**
  String reportWindowDays(int count);

  /// No description provided for @privacyDays.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 day} other{{count} days}}'**
  String privacyDays(int count);

  /// No description provided for @privacyMonths.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 month} other{{count} months}}'**
  String privacyMonths(int count);

  /// No description provided for @privacyWhoCanSee.
  ///
  /// In en, this message translates to:
  /// **'Who can see data'**
  String get privacyWhoCanSee;

  /// No description provided for @privacyWhoCanSeeDesc.
  ///
  /// In en, this message translates to:
  /// **'Adults in the family and what each can see'**
  String get privacyWhoCanSeeDesc;

  /// No description provided for @privacyManage.
  ///
  /// In en, this message translates to:
  /// **'Manage'**
  String get privacyManage;

  /// No description provided for @privacyCopyTitle.
  ///
  /// In en, this message translates to:
  /// **'Get a copy of your family data'**
  String get privacyCopyTitle;

  /// No description provided for @privacyCopyDesc.
  ///
  /// In en, this message translates to:
  /// **'Email us from the address you sign in with. We answer within one month.'**
  String get privacyCopyDesc;

  /// No description provided for @privacyCopyAction.
  ///
  /// In en, this message translates to:
  /// **'Email'**
  String get privacyCopyAction;

  /// No description provided for @privacyConsentTitle.
  ///
  /// In en, this message translates to:
  /// **'Consent for each child'**
  String get privacyConsentTitle;

  /// No description provided for @privacyConsentDesc.
  ///
  /// In en, this message translates to:
  /// **'Review or withdraw, child by child'**
  String get privacyConsentDesc;

  /// No description provided for @privacyOpen.
  ///
  /// In en, this message translates to:
  /// **'Open'**
  String get privacyOpen;

  /// No description provided for @privacyChooseChild.
  ///
  /// In en, this message translates to:
  /// **'Choose a child'**
  String get privacyChooseChild;

  /// No description provided for @privacyNoChildren.
  ///
  /// In en, this message translates to:
  /// **'No children added yet.'**
  String get privacyNoChildren;

  /// No description provided for @privacyDeleteFamilyTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete family account'**
  String get privacyDeleteFamilyTitle;

  /// No description provided for @privacyDeleteFamilyDesc.
  ///
  /// In en, this message translates to:
  /// **'Deletes the whole family, including the data of every child, at once. Asks for your password.'**
  String get privacyDeleteFamilyDesc;

  /// No description provided for @privacyDeleteSelfTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete my account'**
  String get privacyDeleteSelfTitle;

  /// No description provided for @privacyDeleteSelfDesc.
  ///
  /// In en, this message translates to:
  /// **'Deletes only your own account. The family carries on.'**
  String get privacyDeleteSelfDesc;

  /// No description provided for @privacyDeleteAction.
  ///
  /// In en, this message translates to:
  /// **'Delete…'**
  String get privacyDeleteAction;

  /// No description provided for @privacyLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not load what is kept. Check your connection and try again.'**
  String get privacyLoadFailed;

  /// P-23: the retention summary failed on the server side (not the parent's connection).
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load this right now. Try again in a moment.'**
  String get privacyLoadFailedServer;

  /// No description provided for @privacyRetry.
  ///
  /// In en, this message translates to:
  /// **'Try again'**
  String get privacyRetry;

  /// No description provided for @homeTabHome.
  ///
  /// In en, this message translates to:
  /// **'Home'**
  String get homeTabHome;

  /// No description provided for @homeTabFamily.
  ///
  /// In en, this message translates to:
  /// **'Parents'**
  String get homeTabFamily;

  /// No description provided for @homeTabSettings.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get homeTabSettings;

  /// No description provided for @homeFilterAll.
  ///
  /// In en, this message translates to:
  /// **'All'**
  String get homeFilterAll;

  /// No description provided for @homeNeedsYou.
  ///
  /// In en, this message translates to:
  /// **'Needs you'**
  String get homeNeedsYou;

  /// No description provided for @homeSafetyAlertsToReview.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 safety alert to review} other{{count} safety alerts to review}}'**
  String homeSafetyAlertsToReview(int count);

  /// No description provided for @homeDurationHoursMinutes.
  ///
  /// In en, this message translates to:
  /// **'{hours} {minutes}'**
  String homeDurationHoursMinutes(String hours, String minutes);

  /// No description provided for @homeRecordedOfLimit.
  ///
  /// In en, this message translates to:
  /// **'{used} recorded · Limit {limit}'**
  String homeRecordedOfLimit(String used, String limit);

  /// No description provided for @homeRecordedOnly.
  ///
  /// In en, this message translates to:
  /// **'{used} recorded'**
  String homeRecordedOnly(Object used);

  /// No description provided for @homeLimitOnly.
  ///
  /// In en, this message translates to:
  /// **'Limit {limit}'**
  String homeLimitOnly(Object limit);

  /// No description provided for @homeRecordedNoLimit.
  ///
  /// In en, this message translates to:
  /// **'{used} recorded · No limit today'**
  String homeRecordedNoLimit(Object used);

  /// No description provided for @homeNoLimitToday.
  ///
  /// In en, this message translates to:
  /// **'No limit today'**
  String get homeNoLimitToday;

  /// No description provided for @homeRecordedUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Today\'s recorded time isn\'t available yet.'**
  String get homeRecordedUnavailable;

  /// No description provided for @homeNoDailyLimitSet.
  ///
  /// In en, this message translates to:
  /// **'No daily limit set'**
  String get homeNoDailyLimitSet;

  /// No description provided for @homeLimitUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Limit not available right now'**
  String get homeLimitUnavailable;

  /// No description provided for @homeTimeLeft.
  ///
  /// In en, this message translates to:
  /// **'{duration} left'**
  String homeTimeLeft(String duration);

  /// No description provided for @homeOfLimit.
  ///
  /// In en, this message translates to:
  /// **'of {limit}'**
  String homeOfLimit(String limit);

  /// No description provided for @homeSeenJustNow.
  ///
  /// In en, this message translates to:
  /// **'Seen just now'**
  String get homeSeenJustNow;

  /// No description provided for @homeSeenAgo.
  ///
  /// In en, this message translates to:
  /// **'Seen {duration} ago'**
  String homeSeenAgo(String duration);

  /// No description provided for @homeOfflineFor.
  ///
  /// In en, this message translates to:
  /// **'Offline for {duration}'**
  String homeOfflineFor(String duration);

  /// No description provided for @homeStateAtSchool.
  ///
  /// In en, this message translates to:
  /// **'At school'**
  String get homeStateAtSchool;

  /// No description provided for @homeStateBedtime.
  ///
  /// In en, this message translates to:
  /// **'Bedtime'**
  String get homeStateBedtime;

  /// No description provided for @homeStateFreeTime.
  ///
  /// In en, this message translates to:
  /// **'Free time'**
  String get homeStateFreeTime;

  /// No description provided for @homeStateHomework.
  ///
  /// In en, this message translates to:
  /// **'Homework'**
  String get homeStateHomework;

  /// No description provided for @homeStatePaused.
  ///
  /// In en, this message translates to:
  /// **'Paused'**
  String get homeStatePaused;

  /// No description provided for @homeBatteryPct.
  ///
  /// In en, this message translates to:
  /// **'Battery {pct}'**
  String homeBatteryPct(String pct);

  /// No description provided for @homeBonusPlus15.
  ///
  /// In en, this message translates to:
  /// **'+15 min'**
  String get homeBonusPlus15;

  /// No description provided for @homeBonusPlus30.
  ///
  /// In en, this message translates to:
  /// **'+30 min'**
  String get homeBonusPlus30;

  /// No description provided for @homeBonusPlus1h.
  ///
  /// In en, this message translates to:
  /// **'+1 h'**
  String get homeBonusPlus1h;

  /// No description provided for @homeBonusPlus2h.
  ///
  /// In en, this message translates to:
  /// **'+2 h'**
  String get homeBonusPlus2h;

  /// No description provided for @homeBonusRestOfToday.
  ///
  /// In en, this message translates to:
  /// **'Rest of today'**
  String get homeBonusRestOfToday;

  /// No description provided for @homeBonusRestOfTodayGranted.
  ///
  /// In en, this message translates to:
  /// **'No limit for the rest of today.'**
  String get homeBonusRestOfTodayGranted;

  /// No description provided for @homePauseInternet.
  ///
  /// In en, this message translates to:
  /// **'Pause internet'**
  String get homePauseInternet;

  /// No description provided for @homeResumeInternet.
  ///
  /// In en, this message translates to:
  /// **'Resume internet'**
  String get homeResumeInternet;

  /// No description provided for @homeLockAllDevices.
  ///
  /// In en, this message translates to:
  /// **'Lock'**
  String get homeLockAllDevices;

  /// No description provided for @homeUnlockAllDevices.
  ///
  /// In en, this message translates to:
  /// **'Unlock'**
  String get homeUnlockAllDevices;

  /// No description provided for @homeNotYetAvailable.
  ///
  /// In en, this message translates to:
  /// **'Not yet available'**
  String get homeNotYetAvailable;

  /// No description provided for @homeNotYetOnIphone.
  ///
  /// In en, this message translates to:
  /// **'Not yet available on iPhone'**
  String get homeNotYetOnIphone;

  /// No description provided for @homeIosExtraTimeNotYet.
  ///
  /// In en, this message translates to:
  /// **'Extra time isn\'t available on iPhone yet.'**
  String get homeIosExtraTimeNotYet;

  /// No description provided for @homeIosAutoLiftNote.
  ///
  /// In en, this message translates to:
  /// **'On iPhone, Lock and Pause end by themselves after 24 hours. Lock again if you need longer.'**
  String get homeIosAutoLiftNote;

  /// No description provided for @homeKeepBlocked.
  ///
  /// In en, this message translates to:
  /// **'Keep blocked'**
  String get homeKeepBlocked;

  /// No description provided for @homeNotToday.
  ///
  /// In en, this message translates to:
  /// **'Not today'**
  String get homeNotToday;

  /// No description provided for @homeTimeRequestTitle.
  ///
  /// In en, this message translates to:
  /// **'{minutes, plural, =1{{child} asked for 1 more minute of screen time} other{{child} asked for {minutes} more minutes of screen time}}'**
  String homeTimeRequestTitle(String child, int minutes);

  /// No description provided for @homeAccessRequestTitle.
  ///
  /// In en, this message translates to:
  /// **'{child} asked to open {app}'**
  String homeAccessRequestTitle(String child, String app);

  /// No description provided for @homeSentToPhone.
  ///
  /// In en, this message translates to:
  /// **'Sent to phone'**
  String get homeSentToPhone;

  /// No description provided for @homeSendingBonusSnack.
  ///
  /// In en, this message translates to:
  /// **'Adding {duration} for today'**
  String homeSendingBonusSnack(String duration);

  /// No description provided for @homeExampleBadge.
  ///
  /// In en, this message translates to:
  /// **'Example'**
  String get homeExampleBadge;

  /// No description provided for @p01WelcomeSubtitle.
  ///
  /// In en, this message translates to:
  /// **'A clearer view of your family\'s digital day.'**
  String get p01WelcomeSubtitle;

  /// No description provided for @p01ExampleBadge.
  ///
  /// In en, this message translates to:
  /// **'Example'**
  String get p01ExampleBadge;

  /// No description provided for @p01NoAdsLine.
  ///
  /// In en, this message translates to:
  /// **'No ads. Your family\'s data is never sold.'**
  String get p01NoAdsLine;

  /// No description provided for @p01PreviewScreenTimeValue.
  ///
  /// In en, this message translates to:
  /// **'1 h 20 min left'**
  String get p01PreviewScreenTimeValue;

  /// No description provided for @p01PreviewBedtimeValue.
  ///
  /// In en, this message translates to:
  /// **'21:30 → 07:00'**
  String get p01PreviewBedtimeValue;

  /// No description provided for @p01PreviewAppsValue.
  ///
  /// In en, this message translates to:
  /// **'2 blocked'**
  String get p01PreviewAppsValue;

  /// No description provided for @p01PreviewLocationValue.
  ///
  /// In en, this message translates to:
  /// **'At school'**
  String get p01PreviewLocationValue;

  /// No description provided for @appsFilterAllowed.
  ///
  /// In en, this message translates to:
  /// **'Allowed ({count})'**
  String appsFilterAllowed(Object count);

  /// No description provided for @appsLimitSheetTitle.
  ///
  /// In en, this message translates to:
  /// **'Daily limit for {app}'**
  String appsLimitSheetTitle(Object app);

  /// No description provided for @appsNoLimit.
  ///
  /// In en, this message translates to:
  /// **'No limit'**
  String get appsNoLimit;

  /// No description provided for @appsIphoneNoAppList.
  ///
  /// In en, this message translates to:
  /// **'The iPhone doesn\'t send its app list yet.'**
  String get appsIphoneNoAppList;

  /// No description provided for @p14DayToday.
  ///
  /// In en, this message translates to:
  /// **'Today'**
  String get p14DayToday;

  /// No description provided for @p14DayYesterday.
  ///
  /// In en, this message translates to:
  /// **'Yesterday'**
  String get p14DayYesterday;

  /// No description provided for @locationP13AllChildren.
  ///
  /// In en, this message translates to:
  /// **'All'**
  String get locationP13AllChildren;

  /// No description provided for @locationP13Refresh.
  ///
  /// In en, this message translates to:
  /// **'Refresh'**
  String get locationP13Refresh;

  /// No description provided for @locationP13Refreshing.
  ///
  /// In en, this message translates to:
  /// **'Checking…'**
  String get locationP13Refreshing;

  /// No description provided for @locationP13Directions.
  ///
  /// In en, this message translates to:
  /// **'Directions'**
  String get locationP13Directions;

  /// No description provided for @locationP13EarlierToday.
  ///
  /// In en, this message translates to:
  /// **'Earlier today'**
  String get locationP13EarlierToday;

  /// No description provided for @locationP13EarlierTodayEmpty.
  ///
  /// In en, this message translates to:
  /// **'No earlier places recorded today.'**
  String get locationP13EarlierTodayEmpty;

  /// No description provided for @locationP13SavedPlacesTitle.
  ///
  /// In en, this message translates to:
  /// **'Saved places'**
  String get locationP13SavedPlacesTitle;

  /// No description provided for @locationP13AddPlace.
  ///
  /// In en, this message translates to:
  /// **'Add place'**
  String get locationP13AddPlace;

  /// No description provided for @locationP13AlertsEnterLeave.
  ///
  /// In en, this message translates to:
  /// **'Arrive & leave alerts'**
  String get locationP13AlertsEnterLeave;

  /// No description provided for @locationP13AlertsEnterOnly.
  ///
  /// In en, this message translates to:
  /// **'Arrive alert'**
  String get locationP13AlertsEnterOnly;

  /// No description provided for @locationP13AlertsLeaveOnly.
  ///
  /// In en, this message translates to:
  /// **'Leave alert'**
  String get locationP13AlertsLeaveOnly;

  /// No description provided for @locationP13AlertsOff.
  ///
  /// In en, this message translates to:
  /// **'Alerts off'**
  String get locationP13AlertsOff;

  /// No description provided for @locationP13NoLocationYet.
  ///
  /// In en, this message translates to:
  /// **'No location reported yet.'**
  String get locationP13NoLocationYet;

  /// No description provided for @locationP13RingNotYetOnIphone.
  ///
  /// In en, this message translates to:
  /// **'Not yet available on iPhone'**
  String get locationP13RingNotYetOnIphone;

  /// No description provided for @locationP13RadiusMeters.
  ///
  /// In en, this message translates to:
  /// **'{meters} m radius'**
  String locationP13RadiusMeters(String meters);

  /// No description provided for @hoursMinutesShort.
  ///
  /// In en, this message translates to:
  /// **'{hours} h {minutes} min'**
  String hoursMinutesShort(int hours, int minutes);

  /// No description provided for @insightsNoDailyLimit.
  ///
  /// In en, this message translates to:
  /// **'No daily limit'**
  String get insightsNoDailyLimit;

  /// No description provided for @insightsBonusIncluded.
  ///
  /// In en, this message translates to:
  /// **'+{minutes} bonus'**
  String insightsBonusIncluded(String minutes);

  /// No description provided for @insightsRingUsedOfLimit.
  ///
  /// In en, this message translates to:
  /// **'{used} of {limit}'**
  String insightsRingUsedOfLimit(String used, String limit);

  /// No description provided for @insightsRingOverLimit.
  ///
  /// In en, this message translates to:
  /// **'Over by {minutes}'**
  String insightsRingOverLimit(String minutes);

  /// No description provided for @insightsRingLeft.
  ///
  /// In en, this message translates to:
  /// **'{minutes} left'**
  String insightsRingLeft(String minutes);

  /// No description provided for @insightsRecordedScreenTime.
  ///
  /// In en, this message translates to:
  /// **'Recorded screen time'**
  String get insightsRecordedScreenTime;

  /// No description provided for @insightsRecordedMayBeIncomplete.
  ///
  /// In en, this message translates to:
  /// **'Recorded time may be incomplete or change later.'**
  String get insightsRecordedMayBeIncomplete;

  /// No description provided for @insightsRingRecordedOnly.
  ///
  /// In en, this message translates to:
  /// **'{used} recorded'**
  String insightsRingRecordedOnly(String used);

  /// No description provided for @insightsRingLimitOnly.
  ///
  /// In en, this message translates to:
  /// **'Limit {limit}'**
  String insightsRingLimitOnly(String limit);

  /// No description provided for @insightsAttributedToApps.
  ///
  /// In en, this message translates to:
  /// **'Time attributed to apps'**
  String get insightsAttributedToApps;

  /// No description provided for @insightsAttributedCenterCaption.
  ///
  /// In en, this message translates to:
  /// **'across apps'**
  String get insightsAttributedCenterCaption;

  /// No description provided for @insightsAppTimesMayDiffer.
  ///
  /// In en, this message translates to:
  /// **'App times can add up to more or less than the recorded total.'**
  String get insightsAppTimesMayDiffer;

  /// No description provided for @insightsAppBreakdownUnavailable.
  ///
  /// In en, this message translates to:
  /// **'App breakdown unavailable for this period'**
  String get insightsAppBreakdownUnavailable;

  /// No description provided for @insightsBreakdownHeaderA11y.
  ///
  /// In en, this message translates to:
  /// **'{basis}, {total}'**
  String insightsBreakdownHeaderA11y(String basis, String total);

  /// No description provided for @insightsAppShareA11y.
  ///
  /// In en, this message translates to:
  /// **'{app}, {amount}, {pct} percent'**
  String insightsAppShareA11y(String app, String amount, int pct);

  /// No description provided for @insightsTrendRecordedPeakAndAvg.
  ///
  /// In en, this message translates to:
  /// **'Recorded time · Highest {peak} · Average {avg} a day'**
  String insightsTrendRecordedPeakAndAvg(String peak, String avg);

  /// No description provided for @insightsTrendDayList.
  ///
  /// In en, this message translates to:
  /// **'Recorded time by day'**
  String get insightsTrendDayList;

  /// No description provided for @insightsTrendDayPointA11y.
  ///
  /// In en, this message translates to:
  /// **'{date}, {amount} recorded'**
  String insightsTrendDayPointA11y(String date, String amount);

  /// No description provided for @insightsCategoriesTitle.
  ///
  /// In en, this message translates to:
  /// **'Time by category'**
  String get insightsCategoriesTitle;

  /// No description provided for @insightsAllCategories.
  ///
  /// In en, this message translates to:
  /// **'All'**
  String get insightsAllCategories;

  /// No description provided for @insightsCategorySocial.
  ///
  /// In en, this message translates to:
  /// **'Social'**
  String get insightsCategorySocial;

  /// No description provided for @insightsCategoryVideo.
  ///
  /// In en, this message translates to:
  /// **'Video & audio'**
  String get insightsCategoryVideo;

  /// No description provided for @insightsCategoryGames.
  ///
  /// In en, this message translates to:
  /// **'Games'**
  String get insightsCategoryGames;

  /// No description provided for @insightsCategoryBrowsing.
  ///
  /// In en, this message translates to:
  /// **'Browsing'**
  String get insightsCategoryBrowsing;

  /// No description provided for @insightsCategoryLearning.
  ///
  /// In en, this message translates to:
  /// **'Learning'**
  String get insightsCategoryLearning;

  /// No description provided for @insightsCategoryCommunication.
  ///
  /// In en, this message translates to:
  /// **'Messaging'**
  String get insightsCategoryCommunication;

  /// No description provided for @insightsCategoryOther.
  ///
  /// In en, this message translates to:
  /// **'Other'**
  String get insightsCategoryOther;

  /// No description provided for @insightsAppsTitle.
  ///
  /// In en, this message translates to:
  /// **'Apps'**
  String get insightsAppsTitle;

  /// No description provided for @insightsSortTime.
  ///
  /// In en, this message translates to:
  /// **'By time'**
  String get insightsSortTime;

  /// No description provided for @insightsSortCategory.
  ///
  /// In en, this message translates to:
  /// **'By category'**
  String get insightsSortCategory;

  /// No description provided for @insightsTrendTitle.
  ///
  /// In en, this message translates to:
  /// **'Daily trend'**
  String get insightsTrendTitle;

  /// No description provided for @insightsTrendLimitLine.
  ///
  /// In en, this message translates to:
  /// **'Daily limit'**
  String get insightsTrendLimitLine;

  /// No description provided for @insightsTrendPeakAndAvg.
  ///
  /// In en, this message translates to:
  /// **'Highest {peak} · Average {avg} a day'**
  String insightsTrendPeakAndAvg(String peak, String avg);

  /// No description provided for @insightsTimelineTitle.
  ///
  /// In en, this message translates to:
  /// **'Activity timeline'**
  String get insightsTimelineTitle;

  /// No description provided for @insightsTimelineEmpty.
  ///
  /// In en, this message translates to:
  /// **'No recent activity in this period'**
  String get insightsTimelineEmpty;

  /// No description provided for @insightsTimelineShowAll.
  ///
  /// In en, this message translates to:
  /// **'Show all ({count})'**
  String insightsTimelineShowAll(int count);

  /// No description provided for @insightsTimelineShowLess.
  ///
  /// In en, this message translates to:
  /// **'Show less'**
  String get insightsTimelineShowLess;

  /// No description provided for @insightsTimelineBlockedSite.
  ///
  /// In en, this message translates to:
  /// **'Blocked site'**
  String get insightsTimelineBlockedSite;

  /// No description provided for @insightsTimelineVisitedSite.
  ///
  /// In en, this message translates to:
  /// **'Visited site'**
  String get insightsTimelineVisitedSite;

  /// No description provided for @insightsTimelineSocialConcern.
  ///
  /// In en, this message translates to:
  /// **'Message to check'**
  String get insightsTimelineSocialConcern;

  /// No description provided for @insightsTimelineCall.
  ///
  /// In en, this message translates to:
  /// **'Phone call'**
  String get insightsTimelineCall;

  /// No description provided for @insightsTimelineSms.
  ///
  /// In en, this message translates to:
  /// **'Text message'**
  String get insightsTimelineSms;

  /// No description provided for @insightsTimelineLocked.
  ///
  /// In en, this message translates to:
  /// **'Device locked'**
  String get insightsTimelineLocked;

  /// No description provided for @insightsSharePercent.
  ///
  /// In en, this message translates to:
  /// **'{pct}%'**
  String insightsSharePercent(int pct);

  /// #1305 item 12: registration accepted but the typed details cannot sign in; never says whether the address is taken.
  ///
  /// In en, this message translates to:
  /// **'Check your email inbox to continue.'**
  String get registerCheckInbox;

  /// #1305 item 12: title of the confirm-email step for a new parent.
  ///
  /// In en, this message translates to:
  /// **'Confirm your email'**
  String get verifyEmailTitle;

  /// #1305 item 12: body of the confirm-email step.
  ///
  /// In en, this message translates to:
  /// **'We sent a link to {email}. Open it to finish setting up OSRA. You can open it on any device.'**
  String verifyEmailBody(String email);

  /// #1305 item 12: re-checks with the server after the parent opened the link.
  ///
  /// In en, this message translates to:
  /// **'I\'ve confirmed it'**
  String get verifyEmailCheckButton;

  /// #1305 item 12: the server still says unverified.
  ///
  /// In en, this message translates to:
  /// **'Not confirmed yet. Open the link in the email first, then try again.'**
  String get verifyEmailNotYet;

  /// No description provided for @verifyEmailCheckFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t check your email confirmation. Try again.'**
  String get verifyEmailCheckFailed;

  /// #1305 item 12: asks for a fresh verification link.
  ///
  /// In en, this message translates to:
  /// **'Send a new link'**
  String get verifyEmailResend;

  /// #1305 item 12: shown after resend; never says whether an email was actually sent.
  ///
  /// In en, this message translates to:
  /// **'If the email didn\'t arrive, a new link is on its way. Check your spam folder too.'**
  String get verifyEmailResent;

  /// #1305 item 12: the resend request itself failed (network).
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t send that. Check your connection and try again.'**
  String get verifyEmailResendFailed;

  /// #2251: our server could not send the confirmation email. The address stands in the sentence.
  ///
  /// In en, this message translates to:
  /// **'We couldn\'t send the email to {email}. Try again in a few minutes.'**
  String verifyEmailSendFailed(String email);

  /// No description provided for @phoneSectionTitle.
  ///
  /// In en, this message translates to:
  /// **'Text-message codes'**
  String get phoneSectionTitle;

  /// No description provided for @phoneSectionBody.
  ///
  /// In en, this message translates to:
  /// **'Get a 6-digit sign-in code by text message. If you also set up an authenticator app, OSRA asks for its code instead.'**
  String get phoneSectionBody;

  /// No description provided for @phoneStatusNone.
  ///
  /// In en, this message translates to:
  /// **'No phone number added'**
  String get phoneStatusNone;

  /// No description provided for @phoneStatusVerified.
  ///
  /// In en, this message translates to:
  /// **'Phone number ending in {masked}'**
  String phoneStatusVerified(String masked);

  /// No description provided for @smsStatusOn.
  ///
  /// In en, this message translates to:
  /// **'Text-message codes are on'**
  String get smsStatusOn;

  /// No description provided for @smsStatusOff.
  ///
  /// In en, this message translates to:
  /// **'Text-message codes are off'**
  String get smsStatusOff;

  /// No description provided for @phoneAddButton.
  ///
  /// In en, this message translates to:
  /// **'Add phone number'**
  String get phoneAddButton;

  /// No description provided for @phoneChangeButton.
  ///
  /// In en, this message translates to:
  /// **'Change phone number'**
  String get phoneChangeButton;

  /// No description provided for @smsTurnOnButton.
  ///
  /// In en, this message translates to:
  /// **'Turn on text-message codes'**
  String get smsTurnOnButton;

  /// No description provided for @smsTurnOffButton.
  ///
  /// In en, this message translates to:
  /// **'Turn off text-message codes'**
  String get smsTurnOffButton;

  /// No description provided for @smsSignOutNote.
  ///
  /// In en, this message translates to:
  /// **'Turning codes on or off, or changing your number, signs you out on every device, including this one.'**
  String get smsSignOutNote;

  /// No description provided for @phoneStatusLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load your phone settings. Try again.'**
  String get phoneStatusLoadFailed;

  /// No description provided for @phoneVerifyTitle.
  ///
  /// In en, this message translates to:
  /// **'Verify your phone number'**
  String get phoneVerifyTitle;

  /// No description provided for @phoneChangeTitle.
  ///
  /// In en, this message translates to:
  /// **'Change your phone number'**
  String get phoneChangeTitle;

  /// No description provided for @phoneNumberHelper.
  ///
  /// In en, this message translates to:
  /// **'Include the country code, for example {example}.'**
  String phoneNumberHelper(String example);

  /// No description provided for @phoneSendCode.
  ///
  /// In en, this message translates to:
  /// **'Send code'**
  String get phoneSendCode;

  /// No description provided for @phoneCodeSent.
  ///
  /// In en, this message translates to:
  /// **'We sent a 6-digit code to the number ending in {masked}.'**
  String phoneCodeSent(String masked);

  /// No description provided for @phoneCodeLabel.
  ///
  /// In en, this message translates to:
  /// **'Code'**
  String get phoneCodeLabel;

  /// No description provided for @phoneConfirmButton.
  ///
  /// In en, this message translates to:
  /// **'Confirm'**
  String get phoneConfirmButton;

  /// No description provided for @phoneResend.
  ///
  /// In en, this message translates to:
  /// **'Send a new code'**
  String get phoneResend;

  /// No description provided for @phoneVerifiedDone.
  ///
  /// In en, this message translates to:
  /// **'The number ending in {masked} is verified.'**
  String phoneVerifiedDone(String masked);

  /// No description provided for @smsLoginTitle.
  ///
  /// In en, this message translates to:
  /// **'Enter the code from your text message'**
  String get smsLoginTitle;

  /// No description provided for @smsLoginBody.
  ///
  /// In en, this message translates to:
  /// **'We sent a 6-digit code to the phone ending in {masked}. It expires in 5 minutes.'**
  String smsLoginBody(String masked);

  /// No description provided for @smsLoginVerify.
  ///
  /// In en, this message translates to:
  /// **'Verify and sign in'**
  String get smsLoginVerify;

  /// No description provided for @smsLoginCantGetCode.
  ///
  /// In en, this message translates to:
  /// **'Can\'t get the code? Use a recovery code'**
  String get smsLoginCantGetCode;

  /// No description provided for @smsLoginStartOver.
  ///
  /// In en, this message translates to:
  /// **'Start again'**
  String get smsLoginStartOver;

  /// No description provided for @securitySignedOutNotice.
  ///
  /// In en, this message translates to:
  /// **'Your sign-in settings changed, so you were signed out on every device. Sign in again.'**
  String get securitySignedOutNotice;

  /// No description provided for @phoneErrInvalidNumber.
  ///
  /// In en, this message translates to:
  /// **'Enter the full number with the country code, for example {example}.'**
  String phoneErrInvalidNumber(String example);

  /// No description provided for @phoneErrCountry.
  ///
  /// In en, this message translates to:
  /// **'Text-message codes aren\'t available for numbers in that country yet.'**
  String get phoneErrCountry;

  /// No description provided for @phoneErrAuthenticatorNeeded.
  ///
  /// In en, this message translates to:
  /// **'Enter the current code from your authenticator app to confirm it\'s you.'**
  String get phoneErrAuthenticatorNeeded;

  /// No description provided for @phoneErrCooldown.
  ///
  /// In en, this message translates to:
  /// **'We just sent a code. Wait a minute before asking for another.'**
  String get phoneErrCooldown;

  /// No description provided for @phoneErrDailyLimit.
  ///
  /// In en, this message translates to:
  /// **'You\'ve asked for too many codes today. Try again tomorrow, or use a recovery code.'**
  String get phoneErrDailyLimit;

  /// No description provided for @phoneErrSmsUnavailable.
  ///
  /// In en, this message translates to:
  /// **'We can\'t send text messages right now. Try again in a few minutes.'**
  String get phoneErrSmsUnavailable;

  /// No description provided for @phoneErrSmsDisabled.
  ///
  /// In en, this message translates to:
  /// **'Text-message codes are switched off for now.'**
  String get phoneErrSmsDisabled;

  /// No description provided for @phoneErrDeliveryFailed.
  ///
  /// In en, this message translates to:
  /// **'We couldn\'t send a text to that number. Check it and try again.'**
  String get phoneErrDeliveryFailed;

  /// No description provided for @phoneErrWrongCode.
  ///
  /// In en, this message translates to:
  /// **'That code isn\'t right. Check the text message and try again.'**
  String get phoneErrWrongCode;

  /// No description provided for @phoneErrExpired.
  ///
  /// In en, this message translates to:
  /// **'That code has expired. Ask for a new one.'**
  String get phoneErrExpired;

  /// No description provided for @phoneErrTooManyWrong.
  ///
  /// In en, this message translates to:
  /// **'Too many wrong codes. Ask for a new code, or use a recovery code.'**
  String get phoneErrTooManyWrong;

  /// No description provided for @phoneErrNotVerified.
  ///
  /// In en, this message translates to:
  /// **'Add and confirm a phone number first.'**
  String get phoneErrNotVerified;

  /// No description provided for @smsErrUnavailableAtLogin.
  ///
  /// In en, this message translates to:
  /// **'We couldn\'t send a code to your phone. Use a recovery code, or reset two-step verification.'**
  String get smsErrUnavailableAtLogin;

  /// No description provided for @smsErrUseAuthenticator.
  ///
  /// In en, this message translates to:
  /// **'Use the code from your authenticator app to sign in.'**
  String get smsErrUseAuthenticator;

  /// No description provided for @socialContextBeforeLabel.
  ///
  /// In en, this message translates to:
  /// **'Earlier messages'**
  String get socialContextBeforeLabel;

  /// No description provided for @socialContextFlaggedLabel.
  ///
  /// In en, this message translates to:
  /// **'Flagged message'**
  String get socialContextFlaggedLabel;

  /// No description provided for @socialContextAfterLabel.
  ///
  /// In en, this message translates to:
  /// **'Later messages'**
  String get socialContextAfterLabel;

  /// No description provided for @socialContextDirectionInbound.
  ///
  /// In en, this message translates to:
  /// **'Received'**
  String get socialContextDirectionInbound;

  /// No description provided for @socialContextDirectionOutbound.
  ///
  /// In en, this message translates to:
  /// **'Sent'**
  String get socialContextDirectionOutbound;

  /// No description provided for @socialAlertSentToContact.
  ///
  /// In en, this message translates to:
  /// **'Sent to {contact}'**
  String socialAlertSentToContact(String contact);

  /// No description provided for @socialAlertChatWithContact.
  ///
  /// In en, this message translates to:
  /// **'Chat with {contact}'**
  String socialAlertChatWithContact(String contact);

  /// No description provided for @socialContextDirectionUnknown.
  ///
  /// In en, this message translates to:
  /// **'Sender not confirmed'**
  String get socialContextDirectionUnknown;

  /// No description provided for @chatNameUncertainTitle.
  ///
  /// In en, this message translates to:
  /// **'Chat name not certain'**
  String get chatNameUncertainTitle;

  /// No description provided for @chatNameUncertainBody.
  ///
  /// In en, this message translates to:
  /// **'We couldn\'t tell for sure which chat this message came from. If the message worries you, talk with your child and look at their phone together.'**
  String get chatNameUncertainBody;

  /// No description provided for @chatNameUncertainButton.
  ///
  /// In en, this message translates to:
  /// **'Got it'**
  String get chatNameUncertainButton;

  /// No description provided for @deleteChildButton.
  ///
  /// In en, this message translates to:
  /// **'Remove {child} from OSRA'**
  String deleteChildButton(String child);

  /// No description provided for @deleteChildTitle.
  ///
  /// In en, this message translates to:
  /// **'Remove {child}?'**
  String deleteChildTitle(String child);

  /// No description provided for @deleteChildBody.
  ///
  /// In en, this message translates to:
  /// **'This permanently deletes {child}\'s rules, alerts, activity and location history, and unpairs their phones. Those phones will no longer be protected. This can\'t be undone.'**
  String deleteChildBody(String child);

  /// No description provided for @deleteChildConfirm.
  ///
  /// In en, this message translates to:
  /// **'Remove permanently'**
  String get deleteChildConfirm;

  /// No description provided for @deleteChildWrongProof.
  ///
  /// In en, this message translates to:
  /// **'That password or code is not right. Nothing was removed.'**
  String get deleteChildWrongProof;

  /// No description provided for @deleteChildRateLimited.
  ///
  /// In en, this message translates to:
  /// **'Too many attempts. Wait a few minutes and try again. Nothing was removed.'**
  String get deleteChildRateLimited;

  /// No description provided for @deleteChildFailed.
  ///
  /// In en, this message translates to:
  /// **'We couldn\'t confirm whether {child} was removed. Check your family list before trying again.'**
  String deleteChildFailed(String child);

  /// No description provided for @deleteChildDone.
  ///
  /// In en, this message translates to:
  /// **'{child} was removed. Their phones are no longer protected.'**
  String deleteChildDone(String child);

  /// No description provided for @alertCategoryChildDeleted.
  ///
  /// In en, this message translates to:
  /// **'Child removed'**
  String get alertCategoryChildDeleted;

  /// No description provided for @alertTitleChildDeleted.
  ///
  /// In en, this message translates to:
  /// **'{child} was removed'**
  String alertTitleChildDeleted(String child);

  /// No description provided for @alertBodyChildDeleted.
  ///
  /// In en, this message translates to:
  /// **'{who} removed {child} from your family on OSRA. {child}\'s data was deleted and their phones are no longer protected. If this was a mistake, {who} can add {child} again and pair their phones.'**
  String alertBodyChildDeleted(String who, String child);

  /// No description provided for @alertBodyChildDeletedNoName.
  ///
  /// In en, this message translates to:
  /// **'{who} removed a child from your family on OSRA. The child\'s data was deleted, and their devices are no longer protected. Your family list shows who is still there. If this was a mistake, {who} can add the child again and pair their devices.'**
  String alertBodyChildDeletedNoName(String who);

  /// No description provided for @alertTitleLocationDisabled.
  ///
  /// In en, this message translates to:
  /// **'Location turned off'**
  String get alertTitleLocationDisabled;

  /// No description provided for @alertBodyLocationDisabled.
  ///
  /// In en, this message translates to:
  /// **'Location services were turned off on this device. Other apps are blocked until location is turned back on.'**
  String get alertBodyLocationDisabled;

  /// No description provided for @alertTitleLocationRestored.
  ///
  /// In en, this message translates to:
  /// **'Location turned back on'**
  String get alertTitleLocationRestored;

  /// No description provided for @alertBodyLocationRestored.
  ///
  /// In en, this message translates to:
  /// **'Location is back on for this device. Normal use has resumed.'**
  String get alertBodyLocationRestored;

  /// No description provided for @alertTitleAccessibilityRestored.
  ///
  /// In en, this message translates to:
  /// **'Accessibility turned back on'**
  String get alertTitleAccessibilityRestored;

  /// No description provided for @alertBodyAccessibilityRestored.
  ///
  /// In en, this message translates to:
  /// **'Accessibility is back on for this device. Protection has resumed.'**
  String get alertBodyAccessibilityRestored;

  /// No description provided for @commandRefusedLocationServicesDisabled.
  ///
  /// In en, this message translates to:
  /// **'{command} couldn\'t run because Location is turned off on {device}. Turn Location on in the device\'s settings and try again.'**
  String commandRefusedLocationServicesDisabled(String command, String device);

  /// No description provided for @homeAddPhoneTitle.
  ///
  /// In en, this message translates to:
  /// **'Add your phone number'**
  String get homeAddPhoneTitle;

  /// No description provided for @homeAddPhoneBody.
  ///
  /// In en, this message translates to:
  /// **'Add a verified phone number so your child can reach you when they tap Call a parent.'**
  String get homeAddPhoneBody;

  /// No description provided for @alertMarkReviewed.
  ///
  /// In en, this message translates to:
  /// **'Mark as reviewed'**
  String get alertMarkReviewed;

  /// No description provided for @alertMarkAllReviewed.
  ///
  /// In en, this message translates to:
  /// **'Mark all as reviewed'**
  String get alertMarkAllReviewed;

  /// No description provided for @alertReviewed.
  ///
  /// In en, this message translates to:
  /// **'Reviewed'**
  String get alertReviewed;

  /// A time limit in full words, under one hour (#1557, Karim 5 Dec: "6 hours and 10 minutes").
  ///
  /// In en, this message translates to:
  /// **'{minutes, plural, =1{1 minute} other{{minutes} minutes}}'**
  String durationMinutes(int minutes);

  /// A time limit in whole hours, full words (#1557).
  ///
  /// In en, this message translates to:
  /// **'{hours, plural, =1{1 hour} other{{hours} hours}}'**
  String durationHours(int hours);

  /// A time limit in hours and minutes, full words, e.g. 6 hours and 10 minutes (#1557).
  ///
  /// In en, this message translates to:
  /// **'{hours, plural, =1{1 hour} other{{hours} hours}} and {minutes, plural, =1{1 minute} other{{minutes} minutes}}'**
  String durationHoursMinutes(int hours, int minutes);

  /// Screen-time Daily limit title; duration is durationMinutes/Hours/HoursMinutes (#1557).
  ///
  /// In en, this message translates to:
  /// **'Daily limit: {duration}'**
  String dailyLimitDuration(String duration);

  /// Screen-time Weekend limit title; duration is durationMinutes/Hours/HoursMinutes (#1557).
  ///
  /// In en, this message translates to:
  /// **'Weekend limit: {duration}'**
  String weekendLimitDuration(String duration);

  /// #1552: which screen-time limit applies today. day = full weekday in the family's zone; limitName = screenTimeLimitDaily/Weekend; duration = #1565 full-words format.
  ///
  /// In en, this message translates to:
  /// **'Today ({day}): {limitName} limit, {duration}'**
  String screenTimeTodayBadge(String day, String limitName, String duration);

  /// #1552: a run of weekdays for a limit, e.g. Sun–Thu. En dash, not a hyphen.
  ///
  /// In en, this message translates to:
  /// **'{firstDay}–{lastDay}'**
  String screenTimeDaysRange(String firstDay, String lastDay);

  /// #1552: shown inline after the parent edits the limit that is not in force today.
  ///
  /// In en, this message translates to:
  /// **'This limit applies {days}. Today uses the {otherLimit} limit.'**
  String screenTimeNotTodayNote(String days, String otherLimit);

  /// #1552: one-tap action next to the note above.
  ///
  /// In en, this message translates to:
  /// **'Change today\'s limit too'**
  String get screenTimeAlsoChangeToday;

  /// #1552: snackbar after the one-tap action, with an Undo action.
  ///
  /// In en, this message translates to:
  /// **'Today\'s limit is now {duration}.'**
  String screenTimeTodayChanged(String duration);

  /// #1552: short chip on the card of the limit in force today.
  ///
  /// In en, this message translates to:
  /// **'Today'**
  String get screenTimeTodayChip;

  /// #1552: the limit's name for the badge and note; carries no duration.
  ///
  /// In en, this message translates to:
  /// **'Daily'**
  String get screenTimeLimitDaily;

  /// #1552: the limit's name for the badge and note; carries no duration.
  ///
  /// In en, this message translates to:
  /// **'Weekend'**
  String get screenTimeLimitWeekend;

  /// No description provided for @alertBodySearchFlagged.
  ///
  /// In en, this message translates to:
  /// **'A concerning search was made on {engine}.'**
  String alertBodySearchFlagged(String engine);

  /// #1815: flagged-search alert body when the source is generic in-app search (never exposes a raw package name).
  ///
  /// In en, this message translates to:
  /// **'A concerning search was made inside an app.'**
  String get alertBodySearchFlaggedInApp;

  /// #1815: flagged-search alert body when the source is the Google Android app.
  ///
  /// In en, this message translates to:
  /// **'A concerning search was made in the Google app.'**
  String get alertBodySearchFlaggedGoogleApp;

  /// #1858: flagged-search alert body when the search came from a browser with no known engine (engine == web).
  ///
  /// In en, this message translates to:
  /// **'A concerning search was made in the browser.'**
  String get alertBodySearchFlaggedBrowser;

  /// #1815: label for searches made in the Google Android app or home-screen Google search bar.
  ///
  /// In en, this message translates to:
  /// **'Google app'**
  String get searchSourceGoogleApp;

  /// #1815: label for searches made inside a third-party app without a dedicated named source key.
  ///
  /// In en, this message translates to:
  /// **'In-app search'**
  String get searchSourceInApp;

  /// #1858: source label for searches made in a browser with no known engine (engine == web).
  ///
  /// In en, this message translates to:
  /// **'Browser'**
  String get searchSourceBrowser;

  /// No description provided for @searchAlertSearchedLabel.
  ///
  /// In en, this message translates to:
  /// **'Searched'**
  String get searchAlertSearchedLabel;

  /// No description provided for @searchAlertMoreSearches.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 more search in this window} other{{count} more searches in this window}}'**
  String searchAlertMoreSearches(int count);

  /// No description provided for @searchAlertWordsUnavailable.
  ///
  /// In en, this message translates to:
  /// **'The search words are no longer available.'**
  String get searchAlertWordsUnavailable;

  /// No description provided for @scheduleOverlapSchool.
  ///
  /// In en, this message translates to:
  /// **'This overlaps with School hours on {days}. Change one of them.'**
  String scheduleOverlapSchool(String days);

  /// No description provided for @weekdayAllDays.
  ///
  /// In en, this message translates to:
  /// **'all days'**
  String get weekdayAllDays;

  /// No description provided for @notifyLevelsTitle.
  ///
  /// In en, this message translates to:
  /// **'Notifications'**
  String get notifyLevelsTitle;

  /// No description provided for @notifyLevelsRowLabel.
  ///
  /// In en, this message translates to:
  /// **'Alert notifications'**
  String get notifyLevelsRowLabel;

  /// No description provided for @notifyLevelsIntro.
  ///
  /// In en, this message translates to:
  /// **'Choose how this phone tells you about each kind of alert. Every alert is still saved in Alerts, whatever you choose.'**
  String get notifyLevelsIntro;

  /// No description provided for @notifyLevelsGroupSafety.
  ///
  /// In en, this message translates to:
  /// **'Safety'**
  String get notifyLevelsGroupSafety;

  /// No description provided for @notifyLevelsGroupActivity.
  ///
  /// In en, this message translates to:
  /// **'Activity'**
  String get notifyLevelsGroupActivity;

  /// No description provided for @notifyLevelAlert.
  ///
  /// In en, this message translates to:
  /// **'Sound'**
  String get notifyLevelAlert;

  /// No description provided for @notifyLevelQuiet.
  ///
  /// In en, this message translates to:
  /// **'Silent'**
  String get notifyLevelQuiet;

  /// No description provided for @notifyLevelAlertHint.
  ///
  /// In en, this message translates to:
  /// **'With sound, on the lock screen'**
  String get notifyLevelAlertHint;

  /// No description provided for @notifyLevelQuietHint.
  ///
  /// In en, this message translates to:
  /// **'No sound; still in your notifications'**
  String get notifyLevelQuietHint;

  /// No description provided for @notifyLevelAppOnlyHint.
  ///
  /// In en, this message translates to:
  /// **'No notification. Shown in Alerts only'**
  String get notifyLevelAppOnlyHint;

  /// No description provided for @notifyLevelLocked.
  ///
  /// In en, this message translates to:
  /// **'Always on, for your child\'s safety'**
  String get notifyLevelLocked;

  /// No description provided for @notifyLevelsOffConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Turn off notifications for {category}?'**
  String notifyLevelsOffConfirmTitle(String category);

  /// No description provided for @notifyLevelsOffConfirmBody.
  ///
  /// In en, this message translates to:
  /// **'You won\'t get a notification for these alerts. They will still appear in Alerts.'**
  String get notifyLevelsOffConfirmBody;

  /// No description provided for @notifyLevelsOffConfirm.
  ///
  /// In en, this message translates to:
  /// **'Turn off'**
  String get notifyLevelsOffConfirm;

  /// No description provided for @notifyLevelsLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load notification settings. Check your connection and try again.'**
  String get notifyLevelsLoadFailed;

  /// No description provided for @notifyLevelsSummaryDefault.
  ///
  /// In en, this message translates to:
  /// **'All on'**
  String get notifyLevelsSummaryDefault;

  /// No description provided for @notifyLevelsSummaryCustom.
  ///
  /// In en, this message translates to:
  /// **'Custom'**
  String get notifyLevelsSummaryCustom;

  /// No description provided for @notifyLevelsQuietConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Make {category} silent?'**
  String notifyLevelsQuietConfirmTitle(String category);

  /// No description provided for @notifyLevelsQuietConfirmBody.
  ///
  /// In en, this message translates to:
  /// **'These alerts will arrive with no sound, so you may not notice them straight away. They will still appear in Alerts.'**
  String get notifyLevelsQuietConfirmBody;

  /// No description provided for @notifyLevelsQuietConfirm.
  ///
  /// In en, this message translates to:
  /// **'Make silent'**
  String get notifyLevelsQuietConfirm;

  /// No description provided for @notifyLevelsFamilyMuted.
  ///
  /// In en, this message translates to:
  /// **'Push notifications are off for the whole family in Digest preferences. Only SOS and protection alerts reach this phone until they are turned back on.'**
  String get notifyLevelsFamilyMuted;

  /// No description provided for @notifyLevelsNoAlertAccess.
  ///
  /// In en, this message translates to:
  /// **'Your role in this family does not include alerts, so this phone gets no alert notifications. The family owner can change this.'**
  String get notifyLevelsNoAlertAccess;

  /// Tamper alert metadata.type 'replaced': the OSRA agent was reinstalled or updated. Informational, not an attack (Karim, 23 Nov).
  ///
  /// In en, this message translates to:
  /// **'OSRA Kids was updated on a phone'**
  String get alertTitleAgentUpdated;

  /// Tamper alert metadata.type 'device_silent': the phone, tablet or computer has not checked in for a while (off, offline, or OSRA removed).
  ///
  /// In en, this message translates to:
  /// **'A device stopped reporting'**
  String get alertTitleDeviceSilent;

  /// Tamper alert metadata.type 'accessibility_off': OSRA's accessibility service was turned off on the child's phone.
  ///
  /// In en, this message translates to:
  /// **'OSRA\'s protection was turned off'**
  String get alertTitleProtectionOff;

  /// Tamper alert metadata.type 'device_admin_removed': OSRA's device-admin right was removed, so uninstall is no longer blocked.
  ///
  /// In en, this message translates to:
  /// **'Uninstall protection was turned off'**
  String get alertTitleAdminRemoved;

  /// Tamper alert metadata.type 'protection_screen_opened': a protection-removal screen was opened and the PIN was asked for.
  ///
  /// In en, this message translates to:
  /// **'Someone tried to remove protection'**
  String get alertTitleRemovalAttempt;

  /// Tamper alert metadata.type 'parent_pin_locked': the parent PIN was locked after repeated wrong tries on the child's phone.
  ///
  /// In en, this message translates to:
  /// **'Too many wrong parent PIN tries'**
  String get alertTitlePinLocked;

  /// Tamper alert metadata.type 'content_filter_disconnected' (Android VPN) or 'proxy_failed' (computer): web filtering is off until it reconnects.
  ///
  /// In en, this message translates to:
  /// **'The web filter was disconnected'**
  String get alertTitleFilterOff;

  /// Tamper alert metadata.type 'private_dns_bypass' (Android Private DNS) or 'proxy_disabled' (computer).
  ///
  /// In en, this message translates to:
  /// **'The web filter was bypassed'**
  String get alertTitleFilterBypassed;

  /// Tamper alert metadata.type 'overlay_revoked': 'Display over other apps' was turned off, so lock and pause screens can't show.
  ///
  /// In en, this message translates to:
  /// **'The block screen permission was removed'**
  String get alertTitleOverlayRevoked;

  /// Fallback localized body for device_restarted when detailed boot/gap params are unavailable; RestartAlertText remains the primary renderer.
  ///
  /// In en, this message translates to:
  /// **'{model} restarted.'**
  String alertBodyDeviceRestarted(String model);

  /// No description provided for @alertBodyWebThreat.
  ///
  /// In en, this message translates to:
  /// **'This device tried to connect to a blocked site, and OSRA stopped it. This can happen in the background, even if nobody opened the page.'**
  String get alertBodyWebThreat;

  /// Blocked site alert when site names are on. The filter sees that the device asked for the address, never whether a person opened the page. site is a bare domain.
  ///
  /// In en, this message translates to:
  /// **'This device tried to connect to {site}, and OSRA stopped it. This can happen in the background, even if nobody opened the page.'**
  String alertBodyWebThreatNamed(String site);

  /// No description provided for @alertBodyAppBlocked.
  ///
  /// In en, this message translates to:
  /// **'Your child tried to open a blocked app.'**
  String get alertBodyAppBlocked;

  /// No description provided for @alertBodyScreenTimeExceeded.
  ///
  /// In en, this message translates to:
  /// **'Your child reached their screen-time limit.'**
  String get alertBodyScreenTimeExceeded;

  /// No description provided for @alertBodyGeofenceGeneric.
  ///
  /// In en, this message translates to:
  /// **'Your child\'s location changed around a saved place.'**
  String get alertBodyGeofenceGeneric;

  /// No description provided for @alertBodySos.
  ///
  /// In en, this message translates to:
  /// **'Your child sent an SOS alert. Open OSRA to check on them.'**
  String get alertBodySos;

  /// No description provided for @alertBodyAiConcern.
  ///
  /// In en, this message translates to:
  /// **'Concerning content was detected. Open OSRA to review it.'**
  String get alertBodyAiConcern;

  /// No description provided for @alertBodyCyberbullying.
  ///
  /// In en, this message translates to:
  /// **'Possible cyberbullying was detected. Open OSRA to review it.'**
  String get alertBodyCyberbullying;

  /// No description provided for @alertBodySelfHarm.
  ///
  /// In en, this message translates to:
  /// **'Possible self-harm risk was detected. Open OSRA to review it.'**
  String get alertBodySelfHarm;

  /// No description provided for @alertBodyGrooming.
  ///
  /// In en, this message translates to:
  /// **'Possible grooming was detected. Open OSRA to review it.'**
  String get alertBodyGrooming;

  /// No description provided for @alertBodyTamper.
  ///
  /// In en, this message translates to:
  /// **'OSRA\'s protection needs attention. Open OSRA to review what happened.'**
  String get alertBodyTamper;

  /// No description provided for @alertBodyAgentUpdated.
  ///
  /// In en, this message translates to:
  /// **'OSRA Kids was updated on a phone.'**
  String get alertBodyAgentUpdated;

  /// Information row after OSRA Kids was updated; {build} is the installed build in Western digits (#1799).
  ///
  /// In en, this message translates to:
  /// **'OSRA Kids was updated to build {build} on a phone.'**
  String alertBodyAgentUpdatedVersioned(String build);

  /// No description provided for @alertBodyDeviceReplaced.
  ///
  /// In en, this message translates to:
  /// **'{newModel} was connected to OSRA again, and its older entry was removed. If you didn\'t do this, check your child\'s devices.'**
  String alertBodyDeviceReplaced(String newModel);

  /// No description provided for @alertBodyVpnDetected.
  ///
  /// In en, this message translates to:
  /// **'A VPN that may bypass OSRA\'s protection was detected.'**
  String get alertBodyVpnDetected;

  /// No description provided for @alertBodyAppFirstUsed.
  ///
  /// In en, this message translates to:
  /// **'{app} was opened for the first time on {child}\'s phone.'**
  String alertBodyAppFirstUsed(String app, String child);

  /// No description provided for @alertBodyAppFirstUsedNoName.
  ///
  /// In en, this message translates to:
  /// **'A new app was opened for the first time on your child\'s phone.'**
  String get alertBodyAppFirstUsedNoName;

  /// No description provided for @alertBodyAppInstalled.
  ///
  /// In en, this message translates to:
  /// **'{app} was installed on {child}\'s phone.'**
  String alertBodyAppInstalled(String app, String child);

  /// No description provided for @alertBodyInstallNoName.
  ///
  /// In en, this message translates to:
  /// **'A new app was installed on your child\'s phone.'**
  String get alertBodyInstallNoName;

  /// No description provided for @alertBodyUnknownContact.
  ///
  /// In en, this message translates to:
  /// **'Your child was contacted by an unknown person.'**
  String get alertBodyUnknownContact;

  /// No description provided for @alertBodyRingGeneric.
  ///
  /// In en, this message translates to:
  /// **'There is an update about a phone ring.'**
  String get alertBodyRingGeneric;

  /// No description provided for @alertBodyGeneric.
  ///
  /// In en, this message translates to:
  /// **'Open OSRA to review this alert.'**
  String get alertBodyGeneric;

  /// No description provided for @alertOnlyInEnglish.
  ///
  /// In en, this message translates to:
  /// **'This alert isn\'t in your language yet, so you see it in English. An update of the OSRA app may change that.'**
  String get alertOnlyInEnglish;

  /// No description provided for @alertBodyDeviceSilent.
  ///
  /// In en, this message translates to:
  /// **'{model} has not reported for {minutes} minutes.'**
  String alertBodyDeviceSilent(String model, int minutes);

  /// No description provided for @alertBodyGeofenceEnter.
  ///
  /// In en, this message translates to:
  /// **'Your child entered {label}.'**
  String alertBodyGeofenceEnter(String label);

  /// No description provided for @alertBodyGeofenceExit.
  ///
  /// In en, this message translates to:
  /// **'Your child left {label}.'**
  String alertBodyGeofenceExit(String label);

  /// Second sentence after 'Your child entered/left ...' when the notice came late, and it happened today.
  ///
  /// In en, this message translates to:
  /// **'This was at {time}.'**
  String alertCrossingWasAt(String time);

  /// The same as alertCrossingWasAt for any other day.
  ///
  /// In en, this message translates to:
  /// **'This was on {date} at {time}.'**
  String alertCrossingWasOn(String date, String time);

  /// No description provided for @alertBodySocialConcern.
  ///
  /// In en, this message translates to:
  /// **'A safety concern was detected in {app}.'**
  String alertBodySocialConcern(String app);

  /// No description provided for @alertBodyYouTubeFlagged.
  ///
  /// In en, this message translates to:
  /// **'A flagged YouTube video was watched.'**
  String get alertBodyYouTubeFlagged;

  /// No description provided for @phoneWhatsAppIntro.
  ///
  /// In en, this message translates to:
  /// **'We\'ll send a 6-digit code to this number on WhatsApp.'**
  String get phoneWhatsAppIntro;

  /// No description provided for @phoneWhatsAppCodeSent.
  ///
  /// In en, this message translates to:
  /// **'We sent a 6-digit code on WhatsApp to the number ending in {masked}.'**
  String phoneWhatsAppCodeSent(String masked);

  /// No description provided for @phoneResendIn.
  ///
  /// In en, this message translates to:
  /// **'Send a new code in {seconds}s'**
  String phoneResendIn(int seconds);

  /// No description provided for @phoneWhatsAppFallback.
  ///
  /// In en, this message translates to:
  /// **'Can\'t get it? Try again later.'**
  String get phoneWhatsAppFallback;

  /// No description provided for @whatsappLoginTitle.
  ///
  /// In en, this message translates to:
  /// **'Enter the code from WhatsApp'**
  String get whatsappLoginTitle;

  /// No description provided for @whatsappLoginBody.
  ///
  /// In en, this message translates to:
  /// **'We sent a 6-digit code on WhatsApp to the phone ending in {masked}. It expires in 5 minutes.'**
  String whatsappLoginBody(String masked);

  /// No description provided for @whatsappSectionTitle.
  ///
  /// In en, this message translates to:
  /// **'WhatsApp codes'**
  String get whatsappSectionTitle;

  /// No description provided for @whatsappSectionBody.
  ///
  /// In en, this message translates to:
  /// **'Get a 6-digit sign-in code on WhatsApp. If you also set up an authenticator app, OSRA asks for its code instead.'**
  String get whatsappSectionBody;

  /// No description provided for @whatsappStatusOn.
  ///
  /// In en, this message translates to:
  /// **'WhatsApp codes are on'**
  String get whatsappStatusOn;

  /// No description provided for @whatsappStatusOff.
  ///
  /// In en, this message translates to:
  /// **'WhatsApp codes are off'**
  String get whatsappStatusOff;

  /// No description provided for @whatsappTurnOnButton.
  ///
  /// In en, this message translates to:
  /// **'Turn on WhatsApp codes'**
  String get whatsappTurnOnButton;

  /// No description provided for @whatsappTurnOffButton.
  ///
  /// In en, this message translates to:
  /// **'Turn off WhatsApp codes'**
  String get whatsappTurnOffButton;

  /// No description provided for @whatsappErrCountry.
  ///
  /// In en, this message translates to:
  /// **'WhatsApp codes aren\'t available for numbers in that country yet.'**
  String get whatsappErrCountry;

  /// No description provided for @whatsappErrUnavailable.
  ///
  /// In en, this message translates to:
  /// **'We can\'t send WhatsApp codes right now. Try again in a few minutes.'**
  String get whatsappErrUnavailable;

  /// No description provided for @whatsappErrDisabled.
  ///
  /// In en, this message translates to:
  /// **'WhatsApp codes are switched off for now.'**
  String get whatsappErrDisabled;

  /// No description provided for @whatsappErrDeliveryFailed.
  ///
  /// In en, this message translates to:
  /// **'We couldn\'t send a WhatsApp code to that number. Check it and try again.'**
  String get whatsappErrDeliveryFailed;

  /// No description provided for @whatsappErrWrongCode.
  ///
  /// In en, this message translates to:
  /// **'That code isn\'t right. Check WhatsApp and try again.'**
  String get whatsappErrWrongCode;

  /// No description provided for @alertCategoryUpdateDeclined.
  ///
  /// In en, this message translates to:
  /// **'OSRA Kids update'**
  String get alertCategoryUpdateDeclined;

  /// No description provided for @alertTitleUpdateDeclined.
  ///
  /// In en, this message translates to:
  /// **'OSRA Kids update not installed'**
  String get alertTitleUpdateDeclined;

  /// No description provided for @alertTitleUpdateOverdue.
  ///
  /// In en, this message translates to:
  /// **'OSRA Kids is on an old version'**
  String get alertTitleUpdateOverdue;

  /// Immediate alert body when a child declines or cancels a Child Full update (#1646).
  ///
  /// In en, this message translates to:
  /// **'{childName} didn\'t install the OSRA Kids update. Their phone stays on the old version until it\'s installed.'**
  String alertBodyUpdateDeclined(String childName);

  /// 24-hour old-version backstop alert body when a Child Full update is still waiting (#1646).
  ///
  /// In en, this message translates to:
  /// **'{childName}\'s phone is on an old OSRA Kids version. The old version keeps protecting meanwhile.'**
  String alertBodyUpdateOverdue(String childName);

  /// Immediate alert title when a phone blocks Child Full auto-update (#1704).
  ///
  /// In en, this message translates to:
  /// **'OSRA Kids update needed on {child}\'s phone'**
  String alertTitleUpdateBlocked(String child);

  /// No description provided for @alertTitleUpdateBlockedGeneric.
  ///
  /// In en, this message translates to:
  /// **'OSRA Kids update needed on your child\'s phone'**
  String get alertTitleUpdateBlockedGeneric;

  /// No description provided for @alertBodyUpdateBlocked.
  ///
  /// In en, this message translates to:
  /// **'The phone could not update OSRA Kids automatically. Open OSRA Kids on that phone and follow the update instructions.'**
  String get alertBodyUpdateBlocked;

  /// Alert body when the phone refused to install a Child Full update by itself; {build} is the waiting build in Western digits (#1799). The last words are the button on the child phone, full_update_guide_continue.
  ///
  /// In en, this message translates to:
  /// **'The phone couldn\'t install OSRA Kids build {build} on its own. Open OSRA Kids on that phone and tap Continue to install.'**
  String alertBodyUpdateBlockedVersioned(String build);

  /// No description provided for @alertBodyUpdateNotificationsBlocked.
  ///
  /// In en, this message translates to:
  /// **'Notifications for OSRA Kids are off on that phone. Open OSRA Kids there to continue the update.'**
  String get alertBodyUpdateNotificationsBlocked;

  /// Same as alertBodyUpdateBlockedVersioned when OSRA Kids notifications are off on the child phone (#1799).
  ///
  /// In en, this message translates to:
  /// **'Notifications for OSRA Kids are off on that phone, so build {build} is waiting. Open OSRA Kids there and tap Continue to install.'**
  String alertBodyUpdateNotificationsBlockedVersioned(String build);

  /// No description provided for @alertBodyUpdateVerificationRefused.
  ///
  /// In en, this message translates to:
  /// **'Android blocked the OSRA Kids update during verification. Open OSRA Kids on that phone to check the update.'**
  String get alertBodyUpdateVerificationRefused;

  /// No description provided for @playProtectPairingCardTitle.
  ///
  /// In en, this message translates to:
  /// **'If Google Play Protect asks'**
  String get playProtectPairingCardTitle;

  /// No description provided for @playProtectPairingCardBody.
  ///
  /// In en, this message translates to:
  /// **'Google checks apps installed outside the Play Store. OSRA Kids is safe; tap Install anyway during install or updates.'**
  String get playProtectPairingCardBody;

  /// Card title when a Child Full update needs one tap on the child phone (#1646).
  ///
  /// In en, this message translates to:
  /// **'An update needs one tap on {childName}\'s phone'**
  String playProtectUpdateWaitingTitle(String childName);

  /// No description provided for @playProtectUpdateGuideBody.
  ///
  /// In en, this message translates to:
  /// **'Google checks apps installed outside the Play Store. OSRA Kids is safe; tap Install anyway.'**
  String get playProtectUpdateGuideBody;

  /// Installed build badge on the update-waiting card (#1646).
  ///
  /// In en, this message translates to:
  /// **'On phone: #{version}'**
  String playProtectCurrentVersion(String version);

  /// Ready-to-install build badge on the update-waiting card (#1646).
  ///
  /// In en, this message translates to:
  /// **'Ready: #{version}'**
  String playProtectReadyVersion(String version);

  /// No description provided for @playProtectStepScan.
  ///
  /// In en, this message translates to:
  /// **'Google Play Protect scans the update'**
  String get playProtectStepScan;

  /// No description provided for @playProtectStepInstallAnyway.
  ///
  /// In en, this message translates to:
  /// **'Tap Install anyway'**
  String get playProtectStepInstallAnyway;

  /// No description provided for @playProtectStepDone.
  ///
  /// In en, this message translates to:
  /// **'Update finishes automatically'**
  String get playProtectStepDone;

  /// No description provided for @playProtectAnimScan.
  ///
  /// In en, this message translates to:
  /// **'Play Protect scan'**
  String get playProtectAnimScan;

  /// No description provided for @playProtectAnimInstallAnyway.
  ///
  /// In en, this message translates to:
  /// **'Install anyway'**
  String get playProtectAnimInstallAnyway;

  /// No description provided for @playProtectAnimDone.
  ///
  /// In en, this message translates to:
  /// **'Updated'**
  String get playProtectAnimDone;

  /// No description provided for @alertTitleUnlockedByParentPin.
  ///
  /// In en, this message translates to:
  /// **'Unlocked with the parent PIN'**
  String get alertTitleUnlockedByParentPin;

  /// Alert body when somebody opened a locked child phone with the parent PIN, perhaps earlier and offline (#2024). Every parent reads it, also the one who did it.
  ///
  /// In en, this message translates to:
  /// **'{device} was unlocked with the parent PIN. If no parent did this, change the PIN.'**
  String alertBodyUnlockedByParentPin(String device);

  /// No description provided for @alertTitleParentPinSet.
  ///
  /// In en, this message translates to:
  /// **'A parent PIN was set'**
  String get alertTitleParentPinSet;

  /// Alert body when the first parent PIN was set on a child phone that was connected before. Every parent reads it, also the one who did it.
  ///
  /// In en, this message translates to:
  /// **'A parent PIN was set in OSRA Kids on {childName}\'s phone. If no parent did this, change the PIN.'**
  String alertBodyParentPinSet(String childName);

  /// No description provided for @alertTitleUnpairedByParentPin.
  ///
  /// In en, this message translates to:
  /// **'Phone disconnected'**
  String get alertTitleUnpairedByParentPin;

  /// Immediate parent alert body when the child phone clears pairing via the parent PIN (#1647 Part 2).
  ///
  /// In en, this message translates to:
  /// **'{childName}\'s phone was disconnected. Lock, Ring and alerts won\'t reach it until you connect it again.'**
  String alertBodyUnpairedByParentPin(String childName);

  /// App label when a social alert came from a Dual Messenger / Dual Apps clone profile (#1642).
  ///
  /// In en, this message translates to:
  /// **'{app} (second copy)'**
  String socialAppSecondCopy(String app);

  /// No description provided for @setupRoutineTitle.
  ///
  /// In en, this message translates to:
  /// **'Daily routine'**
  String get setupRoutineTitle;

  /// #1290 setup routine step; child is the child's display name, isolated by the caller.
  ///
  /// In en, this message translates to:
  /// **'Choose what applies to {child}. You can change these any time.'**
  String setupRoutineBody(String child);

  /// No description provided for @setupRoutineDailyLimit.
  ///
  /// In en, this message translates to:
  /// **'Daily screen time'**
  String get setupRoutineDailyLimit;

  /// No description provided for @setupRoutineSkip.
  ///
  /// In en, this message translates to:
  /// **'Skip for now'**
  String get setupRoutineSkip;

  /// #1290 setup routine step; child is the child's display name, isolated by the caller.
  ///
  /// In en, this message translates to:
  /// **'Set up {child}\'s routine'**
  String setupRoutineCardTitle(String child);

  /// No description provided for @setupRoutineCardBody.
  ///
  /// In en, this message translates to:
  /// **'No screen time limit, bedtime or school hours yet.'**
  String get setupRoutineCardBody;

  /// No description provided for @setupRoutineCardAction.
  ///
  /// In en, this message translates to:
  /// **'Set up'**
  String get setupRoutineCardAction;

  /// No description provided for @consentDeclaredByParent.
  ///
  /// In en, this message translates to:
  /// **'Declared by parent'**
  String get consentDeclaredByParent;

  /// No description provided for @screenTimeOpenDesc.
  ///
  /// In en, this message translates to:
  /// **'Limits, extra time and today\'s use'**
  String get screenTimeOpenDesc;

  /// No description provided for @stAddTimeHeader.
  ///
  /// In en, this message translates to:
  /// **'Add time · today only'**
  String get stAddTimeHeader;

  /// No description provided for @stEveryWeekHeader.
  ///
  /// In en, this message translates to:
  /// **'Every week'**
  String get stEveryWeekHeader;

  /// No description provided for @stHoursMinutes.
  ///
  /// In en, this message translates to:
  /// **'{hours} {minutes}'**
  String stHoursMinutes(String hours, String minutes);

  /// No description provided for @stIphoneNotYet.
  ///
  /// In en, this message translates to:
  /// **'Not yet available on iPhone: time used and daily limits work on Android phones only.'**
  String get stIphoneNotYet;

  /// No description provided for @stLeftToday.
  ///
  /// In en, this message translates to:
  /// **'{left} left today'**
  String stLeftToday(String left);

  /// No description provided for @stLess.
  ///
  /// In en, this message translates to:
  /// **'Less time on {label}'**
  String stLess(String label);

  /// No description provided for @stLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t load screen time.'**
  String get stLoadFailed;

  /// No description provided for @stMore.
  ///
  /// In en, this message translates to:
  /// **'More time on {label}'**
  String stMore(String label);

  /// No description provided for @stNeverCounted.
  ///
  /// In en, this message translates to:
  /// **'Never counted'**
  String get stNeverCounted;

  /// No description provided for @stNeverCountedCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 app is always allowed} other{{count} apps are always allowed}}'**
  String stNeverCountedCount(int count);

  /// No description provided for @stNeverCountedNone.
  ///
  /// In en, this message translates to:
  /// **'No apps are always allowed yet'**
  String get stNeverCountedNone;

  /// No description provided for @stNoLimit.
  ///
  /// In en, this message translates to:
  /// **'No limit'**
  String get stNoLimit;

  /// No description provided for @stNoLimitSet.
  ///
  /// In en, this message translates to:
  /// **'No daily limit is set'**
  String get stNoLimitSet;

  /// No description provided for @stNoUseYet.
  ///
  /// In en, this message translates to:
  /// **'No app use reported yet today'**
  String get stNoUseYet;

  /// No description provided for @stOverLimit.
  ///
  /// In en, this message translates to:
  /// **'{over} over today\'s limit'**
  String stOverLimit(String over);

  /// No description provided for @stRestOfTodayHint.
  ///
  /// In en, this message translates to:
  /// **'Bedtime and blocked apps still apply.'**
  String get stRestOfTodayHint;

  /// No description provided for @stRestOfTodayHold.
  ///
  /// In en, this message translates to:
  /// **'Removing the limit for the rest of today'**
  String get stRestOfTodayHold;

  /// No description provided for @stRestOfTodayLabel.
  ///
  /// In en, this message translates to:
  /// **'Remove the screen time limit for the rest of today'**
  String get stRestOfTodayLabel;

  /// No description provided for @stSameAsSchoolDays.
  ///
  /// In en, this message translates to:
  /// **'Same as school days'**
  String get stSameAsSchoolDays;

  /// No description provided for @stSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t save the limit.'**
  String get stSaveFailed;

  /// No description provided for @stSaved.
  ///
  /// In en, this message translates to:
  /// **'Saved. The phone picks it up when it next checks in.'**
  String get stSaved;

  /// No description provided for @stSchoolDays.
  ///
  /// In en, this message translates to:
  /// **'School days'**
  String get stSchoolDays;

  /// No description provided for @stUsedOf.
  ///
  /// In en, this message translates to:
  /// **'{used} used of {limit}'**
  String stUsedOf(String used, String limit);

  /// No description provided for @stUsedToday.
  ///
  /// In en, this message translates to:
  /// **'{used} used today'**
  String stUsedToday(String used);

  /// No description provided for @stView.
  ///
  /// In en, this message translates to:
  /// **'View'**
  String get stView;

  /// No description provided for @stWeekend.
  ///
  /// In en, this message translates to:
  /// **'Weekend'**
  String get stWeekend;

  /// No description provided for @stWhereTimeWent.
  ///
  /// In en, this message translates to:
  /// **'Where today\'s time went'**
  String get stWhereTimeWent;

  /// No description provided for @aboutDeviceMenu.
  ///
  /// In en, this message translates to:
  /// **'About this device'**
  String get aboutDeviceMenu;

  /// No description provided for @aboutDeviceRowApp.
  ///
  /// In en, this message translates to:
  /// **'OSRA app'**
  String get aboutDeviceRowApp;

  /// No description provided for @aboutDeviceRowVersion.
  ///
  /// In en, this message translates to:
  /// **'Version'**
  String get aboutDeviceRowVersion;

  /// No description provided for @aboutDeviceRowEdition.
  ///
  /// In en, this message translates to:
  /// **'Edition'**
  String get aboutDeviceRowEdition;

  /// No description provided for @aboutDeviceEditionFull.
  ///
  /// In en, this message translates to:
  /// **'Full'**
  String get aboutDeviceEditionFull;

  /// No description provided for @aboutDeviceEditionStore.
  ///
  /// In en, this message translates to:
  /// **'Store'**
  String get aboutDeviceEditionStore;

  /// No description provided for @aboutDeviceRowSystem.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get aboutDeviceRowSystem;

  /// No description provided for @aboutDeviceAppUpdated.
  ///
  /// In en, this message translates to:
  /// **'App updated {date}'**
  String aboutDeviceAppUpdated(String date);

  /// No description provided for @aboutDeviceNotReported.
  ///
  /// In en, this message translates to:
  /// **'Not reported yet. It shows after this device next connects.'**
  String get aboutDeviceNotReported;

  /// No description provided for @aboutDeviceAppKids.
  ///
  /// In en, this message translates to:
  /// **'OSRA Kids'**
  String get aboutDeviceAppKids;

  /// No description provided for @alertTitleNotificationsOff.
  ///
  /// In en, this message translates to:
  /// **'OSRA Kids notifications are off'**
  String get alertTitleNotificationsOff;

  /// No description provided for @alertBodyNotificationsOff.
  ///
  /// In en, this message translates to:
  /// **'OSRA Kids can\'t show its notice on your child\'s phone, because its notifications are off. On that phone, open OSRA Kids and turn them on.'**
  String get alertBodyNotificationsOff;

  /// No description provided for @alertTitlePreciseLocationOff.
  ///
  /// In en, this message translates to:
  /// **'Precise location was switched off'**
  String get alertTitlePreciseLocationOff;

  /// Alert body when the exact location was switched off on the child's phone after the setup.
  ///
  /// In en, this message translates to:
  /// **'{childName}\'s phone now shares only a rough location. You may not get alerts when {childName} arrives or leaves. On that phone, turn on precise location for OSRA Kids.'**
  String alertBodyPreciseLocationOff(String childName);

  /// No description provided for @alertTitleBatteryExemptionLost.
  ///
  /// In en, this message translates to:
  /// **'Battery setting needs attention'**
  String get alertTitleBatteryExemptionLost;

  /// No description provided for @alertBodyBatteryExemptionLost.
  ///
  /// In en, this message translates to:
  /// **'This phone is not letting OSRA Kids run in the background, so protection may stop. On the phone, open OSRA Kids and set battery to \"No restrictions\".'**
  String get alertBodyBatteryExemptionLost;

  /// No description provided for @alertBodyBatteryExemptionLostSteps.
  ///
  /// In en, this message translates to:
  /// **'OSRA Kids can\'t keep running in the background on this phone, so protection may stop. On the phone, open OSRA Kids, tap Finish setup and enter your parent PIN. The app shows you the steps.'**
  String get alertBodyBatteryExemptionLostSteps;

  /// No description provided for @alertTitleBatterySettingOpened.
  ///
  /// In en, this message translates to:
  /// **'OSRA\'s battery setting was opened'**
  String get alertTitleBatterySettingOpened;

  /// No description provided for @alertBodyBatterySettingOpened.
  ///
  /// In en, this message translates to:
  /// **'The parent PIN was used on your child\'s device to change OSRA\'s battery setting. Device admin, which protects OSRA from being removed, is off until the last step is done. If you or another parent didn\'t do this, check the device.'**
  String get alertBodyBatterySettingOpened;

  /// No description provided for @alertBodyBatterySettingOpenedAdminOn.
  ///
  /// In en, this message translates to:
  /// **'The parent PIN was used on your child\'s device to change OSRA\'s battery setting. Device admin is on again. If you or another parent didn\'t do this, check the device.'**
  String get alertBodyBatterySettingOpenedAdminOn;

  /// Tamper alert metadata.type 'permission_missing': setup was completed before, and a permission is now off or was added by an update.
  ///
  /// In en, this message translates to:
  /// **'A permission is missing'**
  String get alertTitlePermissionMissing;

  /// steps is one or more permission names, separated as in a list.
  ///
  /// In en, this message translates to:
  /// **'OSRA needs this on {childName}\'s phone: {steps}. Open OSRA Kids on that phone to allow it.'**
  String alertBodyPermissionMissing(String childName, String steps);

  /// Tamper alert metadata.type 'miui_launch_blocked': a Xiaomi, Redmi or POCO phone did not open an OSRA screen.
  ///
  /// In en, this message translates to:
  /// **'The phone blocked an OSRA screen'**
  String get alertTitlePhoneBlockedScreen;

  /// The quoted setting is the one Xiaomi phones show, in the same words as miui_popup_off in OSRA Kids.
  ///
  /// In en, this message translates to:
  /// **'Your child\'s phone stopped an OSRA screen from opening, so OSRA covered the screen in another way. On that phone, open the settings for OSRA Kids and allow \"Display pop-up windows while running in the background\".'**
  String get alertBodyPhoneBlockedScreen;

  /// Tamper alert metadata.type 'device_replaced': the same device was paired again. It is not a new device.
  ///
  /// In en, this message translates to:
  /// **'A device was connected again'**
  String get alertTitleDeviceReplaced;

  /// Tamper alert metadata.type 'tray_pipe_create_failed' (Windows). Nothing is locked yet.
  ///
  /// In en, this message translates to:
  /// **'Part of OSRA couldn\'t start on the computer'**
  String get alertTitleComputerPartNotStarted;

  /// No description provided for @alertBodyComputerPartNotStarted.
  ///
  /// In en, this message translates to:
  /// **'Part of OSRA could not start on the computer. If a lock or limit is active and this continues, OSRA will lock the computer to keep it protected.'**
  String get alertBodyComputerPartNotStarted;

  /// Tamper alert metadata.type 'tray_offline_fallback' (Windows): OSRA already locked the computer.
  ///
  /// In en, this message translates to:
  /// **'OSRA locked the computer'**
  String get alertTitleComputerLocked;

  /// No description provided for @alertBodyComputerLocked.
  ///
  /// In en, this message translates to:
  /// **'Part of OSRA stopped running on the computer while a lock or limit was active, so OSRA locked the computer. This can happen by itself or if someone closed it.'**
  String get alertBodyComputerLocked;

  /// Tamper alert metadata.type 'restriction_store_write_failed' (Windows). The lock or limit still applies.
  ///
  /// In en, this message translates to:
  /// **'A lock or limit couldn\'t be saved on the computer'**
  String get alertTitleRestrictionNotSaved;

  /// No description provided for @alertBodyRestrictionNotSaved.
  ///
  /// In en, this message translates to:
  /// **'OSRA could not save the current lock or limit on the computer. It is still applied, and OSRA keeps trying to save it.'**
  String get alertBodyRestrictionNotSaved;

  /// No description provided for @changePasswordMenu.
  ///
  /// In en, this message translates to:
  /// **'Change password'**
  String get changePasswordMenu;

  /// No description provided for @cpIntro.
  ///
  /// In en, this message translates to:
  /// **'Changing your password signs you out on every other device. This phone stays signed in.'**
  String get cpIntro;

  /// No description provided for @cpCurrent.
  ///
  /// In en, this message translates to:
  /// **'Current password'**
  String get cpCurrent;

  /// No description provided for @cpNew.
  ///
  /// In en, this message translates to:
  /// **'New password'**
  String get cpNew;

  /// No description provided for @cpNewHint.
  ///
  /// In en, this message translates to:
  /// **'Use at least 12 characters.'**
  String get cpNewHint;

  /// No description provided for @cpConfirm.
  ///
  /// In en, this message translates to:
  /// **'Type the new password again'**
  String get cpConfirm;

  /// No description provided for @cpCode.
  ///
  /// In en, this message translates to:
  /// **'Authenticator code or recovery code'**
  String get cpCode;

  /// No description provided for @cpCodeHint.
  ///
  /// In en, this message translates to:
  /// **'Two-step verification is on, so a code is needed too.'**
  String get cpCodeHint;

  /// No description provided for @cpBusy.
  ///
  /// In en, this message translates to:
  /// **'Changing…'**
  String get cpBusy;

  /// No description provided for @cpMismatch.
  ///
  /// In en, this message translates to:
  /// **'The two new passwords don\'t match.'**
  String get cpMismatch;

  /// No description provided for @cpWrongCurrent.
  ///
  /// In en, this message translates to:
  /// **'Your current password isn\'t right.'**
  String get cpWrongCurrent;

  /// No description provided for @cpCodeNeeded.
  ///
  /// In en, this message translates to:
  /// **'Enter a current code from your authenticator app, or an unused recovery code.'**
  String get cpCodeNeeded;

  /// No description provided for @cpSame.
  ///
  /// In en, this message translates to:
  /// **'Choose a password that\'s different from your current one.'**
  String get cpSame;

  /// No description provided for @cpRateLimited.
  ///
  /// In en, this message translates to:
  /// **'Too many tries. Wait a few minutes, then try again.'**
  String get cpRateLimited;

  /// No description provided for @cpFailed.
  ///
  /// In en, this message translates to:
  /// **'Your password wasn\'t changed. Check your connection and try again.'**
  String get cpFailed;

  /// No description provided for @cpDone.
  ///
  /// In en, this message translates to:
  /// **'Password changed. Your other devices are signed out.'**
  String get cpDone;

  /// No description provided for @cpRecoveryCodeNeeded.
  ///
  /// In en, this message translates to:
  /// **'Your sign-in codes are sent to your phone number, and none is sent for a password change. Enter one of your recovery codes. If you have none left, open Two-step verification and create new recovery codes first.'**
  String get cpRecoveryCodeNeeded;

  /// No description provided for @coachSectionHeading.
  ///
  /// In en, this message translates to:
  /// **'How to talk about this'**
  String get coachSectionHeading;

  /// No description provided for @helpEmergencyUnknown.
  ///
  /// In en, this message translates to:
  /// **'call your country\'s emergency number'**
  String get helpEmergencyUnknown;

  /// No description provided for @helpEmergencyWithNumber.
  ///
  /// In en, this message translates to:
  /// **'call emergency services on {dial}'**
  String helpEmergencyWithNumber(String dial);

  /// No description provided for @helpCrisisUnknown.
  ///
  /// In en, this message translates to:
  /// **'call the crisis line in your country'**
  String get helpCrisisUnknown;

  /// No description provided for @helpCrisisWithNumber.
  ///
  /// In en, this message translates to:
  /// **'call the crisis line on {dial}'**
  String helpCrisisWithNumber(String dial);

  /// No description provided for @helpChildProtectionUnknown.
  ///
  /// In en, this message translates to:
  /// **'contact your country\'s child-protection service'**
  String get helpChildProtectionUnknown;

  /// No description provided for @helpChildProtectionWithNumber.
  ///
  /// In en, this message translates to:
  /// **'call the child-protection line on {dial}'**
  String helpChildProtectionWithNumber(String dial);

  /// No description provided for @helpStepQaCrisis.
  ///
  /// In en, this message translates to:
  /// **'and choose option 4'**
  String get helpStepQaCrisis;

  /// No description provided for @helpHoursOpen24h.
  ///
  /// In en, this message translates to:
  /// **'(open 24 hours)'**
  String get helpHoursOpen24h;

  /// No description provided for @helpHoursAeCrisis.
  ///
  /// In en, this message translates to:
  /// **'(open daily 08:00–20:00; in Ramadan noon to midnight)'**
  String get helpHoursAeCrisis;

  /// No description provided for @helpHoursSaChildProtection.
  ///
  /// In en, this message translates to:
  /// **'(open daily 07:00–23:00)'**
  String get helpHoursSaChildProtection;

  /// No description provided for @helpHoursSaCrisis.
  ///
  /// In en, this message translates to:
  /// **'(open 08:00–20:00; Saturdays 13:00–20:00)'**
  String get helpHoursSaCrisis;

  /// No description provided for @helpHoursQaCrisis.
  ///
  /// In en, this message translates to:
  /// **'(open Saturday to Thursday 08:00–18:00)'**
  String get helpHoursQaCrisis;

  /// No description provided for @helpHoursJoChildProtection.
  ///
  /// In en, this message translates to:
  /// **'(open Sunday to Thursday 08:00–20:00, Friday and Saturday 09:00–17:00)'**
  String get helpHoursJoChildProtection;

  /// No description provided for @helpHoursGbChildProtection.
  ///
  /// In en, this message translates to:
  /// **'(open Monday to Friday 10:00–16:00)'**
  String get helpHoursGbChildProtection;

  /// No description provided for @coachSelfHarmTitle.
  ///
  /// In en, this message translates to:
  /// **'If your child may be hurting themselves'**
  String get coachSelfHarmTitle;

  /// No description provided for @coachSelfHarmBody.
  ///
  /// In en, this message translates to:
  /// **'Take every sign seriously — mentions of self-harm are rarely \"just for attention\". Stay calm, choose a quiet moment, and ask directly: \"Are you thinking about hurting yourself?\" Asking openly does not plant the idea; it shows your child they can talk to you. Believe them, take their feelings seriously, and involve a mental-health professional as soon as possible. In a crisis, {crisis}. If there is immediate danger, {emergency}.'**
  String coachSelfHarmBody(String crisis, String emergency);

  /// No description provided for @coachSelfHarmTip1.
  ///
  /// In en, this message translates to:
  /// **'Stay calm and pick a quiet, private moment.'**
  String get coachSelfHarmTip1;

  /// No description provided for @coachSelfHarmTip2.
  ///
  /// In en, this message translates to:
  /// **'Ask directly — open questions invite honesty.'**
  String get coachSelfHarmTip2;

  /// No description provided for @coachSelfHarmTip3.
  ///
  /// In en, this message translates to:
  /// **'Listen without judging or minimizing their feelings.'**
  String get coachSelfHarmTip3;

  /// No description provided for @coachSelfHarmTip4.
  ///
  /// In en, this message translates to:
  /// **'If there is immediate danger, stay with them and {emergency}.'**
  String coachSelfHarmTip4(String emergency);

  /// No description provided for @coachSelfHarmTip5.
  ///
  /// In en, this message translates to:
  /// **'Follow up with a counselor or doctor within days, not weeks.'**
  String get coachSelfHarmTip5;

  /// No description provided for @coachGroomingTitle.
  ///
  /// In en, this message translates to:
  /// **'When an adult may be grooming your child'**
  String get coachGroomingTitle;

  /// No description provided for @coachGroomingBody.
  ///
  /// In en, this message translates to:
  /// **'Online groomers build trust slowly: compliments, gifts, \"jokes\", then secrets and moving the chat to private channels. Your child is a victim, not at fault — never blame them for the contact. Keep the evidence: take screenshots and do not delete the conversation. Report and block the account; if there were threats or sexual requests, {childProtection} or contact the police. If there is immediate danger, {emergency}.'**
  String coachGroomingBody(String childProtection, String emergency);

  /// No description provided for @coachGroomingTip1.
  ///
  /// In en, this message translates to:
  /// **'Reassure your child: \"You are not in trouble — I am glad you told me.\"'**
  String get coachGroomingTip1;

  /// No description provided for @coachGroomingTip2.
  ///
  /// In en, this message translates to:
  /// **'Save screenshots; do not delete chats or block before preserving evidence.'**
  String get coachGroomingTip2;

  /// No description provided for @coachGroomingTip3.
  ///
  /// In en, this message translates to:
  /// **'Report the account to the platform and block it.'**
  String get coachGroomingTip3;

  /// No description provided for @coachGroomingTip4.
  ///
  /// In en, this message translates to:
  /// **'Watch for secrecy, gifts, and requests to move to private apps.'**
  String get coachGroomingTip4;

  /// No description provided for @coachGroomingTip5.
  ///
  /// In en, this message translates to:
  /// **'If requests were sexual or threatening, {childProtection} or contact the police. If there is immediate danger, {emergency}.'**
  String coachGroomingTip5(String childProtection, String emergency);

  /// No description provided for @coachCyberbullyingTitle.
  ///
  /// In en, this message translates to:
  /// **'If your child is being bullied online'**
  String get coachCyberbullyingTitle;

  /// No description provided for @coachCyberbullyingBody.
  ///
  /// In en, this message translates to:
  /// **'Listen first. Confiscating the phone as a first response punishes the child and closes the conversation — the bullying is not their fault. Let them tell the whole story, write down what happened with dates and screenshots, then block and report the bully together. If classmates are involved, contact the school; persistent threats should go to the platform and, if serious, to the police.'**
  String get coachCyberbullyingBody;

  /// No description provided for @coachCyberbullyingTip1.
  ///
  /// In en, this message translates to:
  /// **'Listen without interrupting; thank them for telling you.'**
  String get coachCyberbullyingTip1;

  /// No description provided for @coachCyberbullyingTip2.
  ///
  /// In en, this message translates to:
  /// **'Do not remove their device as the first step — it isolates them further.'**
  String get coachCyberbullyingTip2;

  /// No description provided for @coachCyberbullyingTip3.
  ///
  /// In en, this message translates to:
  /// **'Document everything: screenshots, dates, usernames.'**
  String get coachCyberbullyingTip3;

  /// No description provided for @coachCyberbullyingTip4.
  ///
  /// In en, this message translates to:
  /// **'Block and report the bully on the platform.'**
  String get coachCyberbullyingTip4;

  /// No description provided for @coachCyberbullyingTip5.
  ///
  /// In en, this message translates to:
  /// **'Involve the school when classmates are part of it.'**
  String get coachCyberbullyingTip5;

  /// No description provided for @coachCyberbullyingOutboundTitle.
  ///
  /// In en, this message translates to:
  /// **'If your child sent a hurtful message'**
  String get coachCyberbullyingOutboundTitle;

  /// No description provided for @coachCyberbullyingOutboundBody.
  ///
  /// In en, this message translates to:
  /// **'Start by asking, not accusing. A message can look worse out of context: it may be a joke between friends, a reply to being hurt first, or real unkindness. Read the chat together and let your child explain what happened before it. If the words were meant to hurt, say clearly that this is not OK, help them see how it felt for the other person, and agree how to put it right: an apology, deleting the message, or stepping back from the chat. Taking the phone away as the first step teaches hiding, not kindness.'**
  String get coachCyberbullyingOutboundBody;

  /// No description provided for @coachCyberbullyingOutboundTip1.
  ///
  /// In en, this message translates to:
  /// **'Choose a calm, private moment; do not confront them in front of others.'**
  String get coachCyberbullyingOutboundTip1;

  /// No description provided for @coachCyberbullyingOutboundTip2.
  ///
  /// In en, this message translates to:
  /// **'Ask what happened before the message and listen to the whole story.'**
  String get coachCyberbullyingOutboundTip2;

  /// No description provided for @coachCyberbullyingOutboundTip3.
  ///
  /// In en, this message translates to:
  /// **'Name the behaviour, not the child: \"that message was hurtful\", not \"you are a bully\".'**
  String get coachCyberbullyingOutboundTip3;

  /// No description provided for @coachCyberbullyingOutboundTip4.
  ///
  /// In en, this message translates to:
  /// **'Help them put it right: apologise, delete it, or leave the group for a while.'**
  String get coachCyberbullyingOutboundTip4;

  /// No description provided for @coachCyberbullyingOutboundTip5.
  ///
  /// In en, this message translates to:
  /// **'If it keeps happening or classmates are involved, talk to the school.'**
  String get coachCyberbullyingOutboundTip5;

  /// No description provided for @coachCyberbullyingUnknownTitle.
  ///
  /// In en, this message translates to:
  /// **'A hurtful message in your child\'s chat'**
  String get coachCyberbullyingUnknownTitle;

  /// No description provided for @coachCyberbullyingUnknownBody.
  ///
  /// In en, this message translates to:
  /// **'OSRA could not confirm who wrote this message, so do not assume. Open the chat with your child and ask what happened. If your child received it, listen first and remind them it is not their fault; save screenshots, then block and report together. If your child wrote it, ask what led to it, say clearly that hurtful words are not OK, and help them put it right. Either way, stay calm: taking the phone away as the first step closes the conversation.'**
  String get coachCyberbullyingUnknownBody;

  /// No description provided for @coachCyberbullyingUnknownTip1.
  ///
  /// In en, this message translates to:
  /// **'Look at the chat together before deciding anything.'**
  String get coachCyberbullyingUnknownTip1;

  /// No description provided for @coachCyberbullyingUnknownTip2.
  ///
  /// In en, this message translates to:
  /// **'Ask open questions: \"What was going on here?\"'**
  String get coachCyberbullyingUnknownTip2;

  /// No description provided for @coachCyberbullyingUnknownTip3.
  ///
  /// In en, this message translates to:
  /// **'If they received it: listen, save screenshots, then block and report.'**
  String get coachCyberbullyingUnknownTip3;

  /// No description provided for @coachCyberbullyingUnknownTip4.
  ///
  /// In en, this message translates to:
  /// **'If they sent it: name the behaviour, not the child, and help them put it right.'**
  String get coachCyberbullyingUnknownTip4;

  /// No description provided for @coachCyberbullyingUnknownTip5.
  ///
  /// In en, this message translates to:
  /// **'Involve the school when classmates are part of it.'**
  String get coachCyberbullyingUnknownTip5;

  /// No description provided for @coachSexualContentTitle.
  ///
  /// In en, this message translates to:
  /// **'Talking about sexual content'**
  String get coachSexualContentTitle;

  /// No description provided for @coachSexualContentBody.
  ///
  /// In en, this message translates to:
  /// **'Answer with age-appropriate honesty — children who get answers at home ask the internet less. Frame the issue as safety, not shame: their body, their privacy, and never sharing images of themselves. If they received something unwanted, stay calm and focus on who sent it and blocking it, not on punishing them for seeing it.'**
  String get coachSexualContentBody;

  /// No description provided for @coachSexualContentTip1.
  ///
  /// In en, this message translates to:
  /// **'Use correct, calm words — shame silences children.'**
  String get coachSexualContentTip1;

  /// No description provided for @coachSexualContentTip2.
  ///
  /// In en, this message translates to:
  /// **'Explain that private images are never to be sent or requested.'**
  String get coachSexualContentTip2;

  /// No description provided for @coachSexualContentTip3.
  ///
  /// In en, this message translates to:
  /// **'Agree on a no-questions-asked rule for reporting weird messages.'**
  String get coachSexualContentTip3;

  /// No description provided for @coachSexualContentTip4.
  ///
  /// In en, this message translates to:
  /// **'Check privacy settings and block unknown contacts together.'**
  String get coachSexualContentTip4;

  /// No description provided for @coachViolenceTitle.
  ///
  /// In en, this message translates to:
  /// **'If your child sees or shares violent content'**
  String get coachViolenceTitle;

  /// No description provided for @coachViolenceBody.
  ///
  /// In en, this message translates to:
  /// **'Stay curious, not angry. Ask what they saw and how it made them feel; repeated or excited consumption of violent content is a signal worth understanding, not just blocking. Explain the difference between fiction and real harm, set clear expectations, and talk to the school if it involves classmates or fights.'**
  String get coachViolenceBody;

  /// No description provided for @coachViolenceTip1.
  ///
  /// In en, this message translates to:
  /// **'Ask what they saw before reacting.'**
  String get coachViolenceTip1;

  /// No description provided for @coachViolenceTip2.
  ///
  /// In en, this message translates to:
  /// **'Name the feelings — fear, excitement, curiosity.'**
  String get coachViolenceTip2;

  /// No description provided for @coachViolenceTip3.
  ///
  /// In en, this message translates to:
  /// **'Set clear rules about sharing violent material.'**
  String get coachViolenceTip3;

  /// No description provided for @coachViolenceTip4.
  ///
  /// In en, this message translates to:
  /// **'Loop in the school if other children are involved.'**
  String get coachViolenceTip4;

  /// No description provided for @coachHateSpeechTitle.
  ///
  /// In en, this message translates to:
  /// **'When your child encounters hate speech'**
  String get coachHateSpeechTitle;

  /// No description provided for @coachHateSpeechBody.
  ///
  /// In en, this message translates to:
  /// **'Treat slurs and hate memes as a teaching moment, whatever the target. Ask what they think the words mean and who they hurt, and explain your family\'s values in simple terms. Children often repeat what earns laughs online — praise them for questioning it, and re-check the communities they spend time in.'**
  String get coachHateSpeechBody;

  /// No description provided for @coachHateSpeechTip1.
  ///
  /// In en, this message translates to:
  /// **'Ask what the words mean to them first.'**
  String get coachHateSpeechTip1;

  /// No description provided for @coachHateSpeechTip2.
  ///
  /// In en, this message translates to:
  /// **'Explain impact: real people are hurt by \"jokes\".'**
  String get coachHateSpeechTip2;

  /// No description provided for @coachHateSpeechTip3.
  ///
  /// In en, this message translates to:
  /// **'State your family values plainly and consistently.'**
  String get coachHateSpeechTip3;

  /// No description provided for @coachHateSpeechTip4.
  ///
  /// In en, this message translates to:
  /// **'Review the groups and channels they follow.'**
  String get coachHateSpeechTip4;

  /// No description provided for @coachSocialConcernTitle.
  ///
  /// In en, this message translates to:
  /// **'A worrying message — how to respond'**
  String get coachSocialConcernTitle;

  /// No description provided for @coachSocialConcernBody.
  ///
  /// In en, this message translates to:
  /// **'Start from curiosity, not accusation. Pick a calm moment, mention what you noticed without quoting it word for word, and ask open questions: \"How do you know this person?\" Regular, short check-ins work better than one big confrontation.'**
  String get coachSocialConcernBody;

  /// No description provided for @coachSocialConcernTip1.
  ///
  /// In en, this message translates to:
  /// **'Choose a calm moment, not the heat of the moment.'**
  String get coachSocialConcernTip1;

  /// No description provided for @coachSocialConcernTip2.
  ///
  /// In en, this message translates to:
  /// **'Describe what you noticed, not verdicts about their friends.'**
  String get coachSocialConcernTip2;

  /// No description provided for @coachSocialConcernTip3.
  ///
  /// In en, this message translates to:
  /// **'Ask open questions and let them finish.'**
  String get coachSocialConcernTip3;

  /// No description provided for @coachSocialConcernTip4.
  ///
  /// In en, this message translates to:
  /// **'Keep checking in regularly — small talks beat big talks.'**
  String get coachSocialConcernTip4;

  /// No description provided for @coachScreenTimeTitle.
  ///
  /// In en, this message translates to:
  /// **'Agreeing on screen-time limits together'**
  String get coachScreenTimeTitle;

  /// No description provided for @coachScreenTimeBody.
  ///
  /// In en, this message translates to:
  /// **'Frame limits as collaboration, not punishment: limits protect sleep, homework, and family time — they are not a verdict on the apps your child loves. Agree on the rules together, write them down, and model them yourself. When the limit is hit, offer choices (\"homework first, then games?\") instead of abrupt shutdowns, and use bonus minutes as encouragement, not currency.'**
  String get coachScreenTimeBody;

  /// No description provided for @coachScreenTimeTip1.
  ///
  /// In en, this message translates to:
  /// **'Set limits with your child, not just for them.'**
  String get coachScreenTimeTip1;

  /// No description provided for @coachScreenTimeTip2.
  ///
  /// In en, this message translates to:
  /// **'Explain the why: sleep, school, mood, family time.'**
  String get coachScreenTimeTip2;

  /// No description provided for @coachScreenTimeTip3.
  ///
  /// In en, this message translates to:
  /// **'Warn before time is up — abrupt cuts breed conflict.'**
  String get coachScreenTimeTip3;

  /// No description provided for @coachScreenTimeTip4.
  ///
  /// In en, this message translates to:
  /// **'Model healthy habits with your own screen use.'**
  String get coachScreenTimeTip4;

  /// No description provided for @coachScreenTimeTip5.
  ///
  /// In en, this message translates to:
  /// **'Review the limits together every few weeks.'**
  String get coachScreenTimeTip5;

  /// No description provided for @coachGamingChatTitle.
  ///
  /// In en, this message translates to:
  /// **'Staying safe in gaming chats'**
  String get coachGamingChatTitle;

  /// No description provided for @coachGamingChatBody.
  ///
  /// In en, this message translates to:
  /// **'Gaming is social — teammates become \"friends\" fast, and not all of them are children. Talk about the same rules as everywhere online: no personal details, no moving to private chats with strangers, and suspicion of anyone offering gifts or cheats. Play together sometimes; being a fellow player keeps the conversation open.'**
  String get coachGamingChatBody;

  /// No description provided for @coachGamingChatTip1.
  ///
  /// In en, this message translates to:
  /// **'Ask who they play with and how they met.'**
  String get coachGamingChatTip1;

  /// No description provided for @coachGamingChatTip2.
  ///
  /// In en, this message translates to:
  /// **'Agree: no real name, address, school, or photos in chats.'**
  String get coachGamingChatTip2;

  /// No description provided for @coachGamingChatTip3.
  ///
  /// In en, this message translates to:
  /// **'Treat gift-offers and cheat-links as red flags.'**
  String get coachGamingChatTip3;

  /// No description provided for @coachGamingChatTip4.
  ///
  /// In en, this message translates to:
  /// **'Join a game with them now and then.'**
  String get coachGamingChatTip4;

  /// No description provided for @coachDefaultTitle.
  ///
  /// In en, this message translates to:
  /// **'A calm first conversation'**
  String get coachDefaultTitle;

  /// No description provided for @coachDefaultBody.
  ///
  /// In en, this message translates to:
  /// **'Whatever the alert is about, the first conversation sets the tone. Stay calm, be honest that you are looking out for them, and ask open questions about how they feel and what happened. The goal is a child who tells you things — not a child who hides them better.'**
  String get coachDefaultBody;

  /// No description provided for @coachDefaultTip1.
  ///
  /// In en, this message translates to:
  /// **'Take a breath before you start — calm is contagious.'**
  String get coachDefaultTip1;

  /// No description provided for @coachDefaultTip2.
  ///
  /// In en, this message translates to:
  /// **'Say why you care, not just what the rule is.'**
  String get coachDefaultTip2;

  /// No description provided for @coachDefaultTip3.
  ///
  /// In en, this message translates to:
  /// **'Ask open questions: what happened, how do you feel.'**
  String get coachDefaultTip3;

  /// No description provided for @coachDefaultTip4.
  ///
  /// In en, this message translates to:
  /// **'End with a plan you agree on together.'**
  String get coachDefaultTip4;

  /// Status line in Settings > Appearance when a specific app language is pinned.
  ///
  /// In en, this message translates to:
  /// **'{name} is always on.'**
  String languageAlwaysOn(String name);

  /// First example child name shown on the P-01 Welcome preview card.
  ///
  /// In en, this message translates to:
  /// **'Layla'**
  String get p01PreviewChild1Name;

  /// Avatar initial for the first example child on P-01 Welcome.
  ///
  /// In en, this message translates to:
  /// **'L'**
  String get p01PreviewChild1Initial;

  /// Second example child name shown on the P-01 Welcome preview card.
  ///
  /// In en, this message translates to:
  /// **'Omar'**
  String get p01PreviewChild2Name;

  /// Avatar initial for the second example child on P-01 Welcome.
  ///
  /// In en, this message translates to:
  /// **'O'**
  String get p01PreviewChild2Initial;

  /// Third example child name shown on the P-01 Welcome preview card.
  ///
  /// In en, this message translates to:
  /// **'Maya'**
  String get p01PreviewChild3Name;

  /// Avatar initial for the third example child on P-01 Welcome.
  ///
  /// In en, this message translates to:
  /// **'M'**
  String get p01PreviewChild3Initial;

  /// Fourth example child name shown on the P-01 Welcome preview card.
  ///
  /// In en, this message translates to:
  /// **'Zaid'**
  String get p01PreviewChild4Name;

  /// Avatar initial for the fourth example child on P-01 Welcome.
  ///
  /// In en, this message translates to:
  /// **'Z'**
  String get p01PreviewChild4Initial;

  /// Android notification channel name for standard OSRA family alerts.
  ///
  /// In en, this message translates to:
  /// **'OSRA alerts'**
  String get notificationChannelAlertsName;

  /// Android notification channel description for standard OSRA family alerts.
  ///
  /// In en, this message translates to:
  /// **'Lock screen, screen time and safety alerts from your family'**
  String get notificationChannelAlertsDesc;

  /// Android notification channel name for silent OSRA alerts.
  ///
  /// In en, this message translates to:
  /// **'OSRA silent alerts'**
  String get notificationChannelQuietName;

  /// Android notification channel description for silent OSRA alerts.
  ///
  /// In en, this message translates to:
  /// **'Alerts you chose to receive silently'**
  String get notificationChannelQuietDesc;

  /// Email subject line prefilled when requesting a copy of family data.
  ///
  /// In en, this message translates to:
  /// **'Data copy request'**
  String get privacyCopyEmailSubject;

  /// No description provided for @tzCityUtc.
  ///
  /// In en, this message translates to:
  /// **'UTC'**
  String get tzCityUtc;

  /// No description provided for @tzCityDubai.
  ///
  /// In en, this message translates to:
  /// **'Dubai'**
  String get tzCityDubai;

  /// No description provided for @tzCityRiyadh.
  ///
  /// In en, this message translates to:
  /// **'Riyadh'**
  String get tzCityRiyadh;

  /// No description provided for @tzCityKuwait.
  ///
  /// In en, this message translates to:
  /// **'Kuwait'**
  String get tzCityKuwait;

  /// No description provided for @tzCityDoha.
  ///
  /// In en, this message translates to:
  /// **'Doha'**
  String get tzCityDoha;

  /// No description provided for @tzCityManama.
  ///
  /// In en, this message translates to:
  /// **'Manama'**
  String get tzCityManama;

  /// No description provided for @tzCityMuscat.
  ///
  /// In en, this message translates to:
  /// **'Muscat'**
  String get tzCityMuscat;

  /// No description provided for @tzCityAmman.
  ///
  /// In en, this message translates to:
  /// **'Amman'**
  String get tzCityAmman;

  /// No description provided for @tzCityCairo.
  ///
  /// In en, this message translates to:
  /// **'Cairo'**
  String get tzCityCairo;

  /// No description provided for @tzCityLondon.
  ///
  /// In en, this message translates to:
  /// **'London'**
  String get tzCityLondon;

  /// No description provided for @tzCityBerlin.
  ///
  /// In en, this message translates to:
  /// **'Berlin'**
  String get tzCityBerlin;

  /// No description provided for @tzCityParis.
  ///
  /// In en, this message translates to:
  /// **'Paris'**
  String get tzCityParis;

  /// No description provided for @tzCityIstanbul.
  ///
  /// In en, this message translates to:
  /// **'Istanbul'**
  String get tzCityIstanbul;

  /// No description provided for @tzCityKarachi.
  ///
  /// In en, this message translates to:
  /// **'Karachi'**
  String get tzCityKarachi;

  /// No description provided for @tzCityMumbai.
  ///
  /// In en, this message translates to:
  /// **'Mumbai'**
  String get tzCityMumbai;

  /// No description provided for @tzCityJakarta.
  ///
  /// In en, this message translates to:
  /// **'Jakarta'**
  String get tzCityJakarta;

  /// No description provided for @tzCityKualaLumpur.
  ///
  /// In en, this message translates to:
  /// **'Kuala Lumpur'**
  String get tzCityKualaLumpur;

  /// No description provided for @tzCitySingapore.
  ///
  /// In en, this message translates to:
  /// **'Singapore'**
  String get tzCitySingapore;

  /// No description provided for @tzCityTokyo.
  ///
  /// In en, this message translates to:
  /// **'Tokyo'**
  String get tzCityTokyo;

  /// No description provided for @tzCityNewYork.
  ///
  /// In en, this message translates to:
  /// **'New York'**
  String get tzCityNewYork;

  /// No description provided for @tzCityChicago.
  ///
  /// In en, this message translates to:
  /// **'Chicago'**
  String get tzCityChicago;

  /// No description provided for @tzCityLosAngeles.
  ///
  /// In en, this message translates to:
  /// **'Los Angeles'**
  String get tzCityLosAngeles;

  /// No description provided for @tzCityBuenosAires.
  ///
  /// In en, this message translates to:
  /// **'Buenos Aires'**
  String get tzCityBuenosAires;

  /// Alert title for flagged video/watch/browse content items such as YouTube (#1798).
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Concerning content on {app}} other{Concerning content on {app}}}'**
  String socialAlertContentCountTitle(int count, String app);

  /// Follow-up summary wording for additional flagged video/watch/browse content items (#1798).
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{More concerning content for {child} on {app}} other{More concerning content for {child} on {app} ({count})}}'**
  String socialAlertMoreContentPush(int count, String child, String app);

  /// Timestamp label for the latest flagged content item on a content app (#1798).
  ///
  /// In en, this message translates to:
  /// **'Latest {time}'**
  String socialAlertLatestContentAt(String time);

  /// Header label inside the alert detail preview box for flagged video/watch content (#1798).
  ///
  /// In en, this message translates to:
  /// **'Flagged content'**
  String get socialContextFlaggedContentLabel;

  /// No description provided for @alertCategoryHelplineVisit.
  ///
  /// In en, this message translates to:
  /// **'Help and crisis services'**
  String get alertCategoryHelplineVisit;

  /// No description provided for @alertTitleHelplineVisit.
  ///
  /// In en, this message translates to:
  /// **'Connection to a help or crisis service'**
  String get alertTitleHelplineVisit;

  /// Alert body when a child's device looks up a crisis or support service (#1811). It must not say that the child visited it: apps can look it up in the background.
  ///
  /// In en, this message translates to:
  /// **'This device tried to connect to {service}. This can happen in the background, even if nobody opened the page. This service always stays open.'**
  String alertBodyHelplineVisit(String service);

  /// No description provided for @alertBodyHelplineVisitNoName.
  ///
  /// In en, this message translates to:
  /// **'This device tried to connect to a help or crisis service. This can happen in the background, even if nobody opened the page. This service always stays open.'**
  String get alertBodyHelplineVisitNoName;

  /// Subtitle on the separate pre-cutover partial UTC day row in Usage History (#1842).
  ///
  /// In en, this message translates to:
  /// **'Before time zone update'**
  String get usageArchiveTailLabel;

  /// Setup disclosure state line when socialMonitoring.in_app_search is ON for the loaded child profile (#1856 / #1882).
  ///
  /// In en, this message translates to:
  /// **'On for this profile. You can change this any time in Social monitoring.'**
  String get setupMonitoringInAppSearchOnNote;

  /// Setup disclosure state line when socialMonitoring.in_app_search is OFF or unset for the loaded child profile (#1856 / #1882).
  ///
  /// In en, this message translates to:
  /// **'Off for this profile. You can change this any time in Social monitoring.'**
  String get setupMonitoringInAppSearchOffNote;

  /// Neutral loading line on the setup search disclosure while the child's ruleset is loading or refreshing (#1856 / #1882).
  ///
  /// In en, this message translates to:
  /// **'Checking current setting…'**
  String get setupMonitoringInAppSearchLoading;

  /// Recoverable error line on the setup search disclosure when the child's ruleset fails to load (#1856 / #1882).
  ///
  /// In en, this message translates to:
  /// **'Could not load the current search setting.'**
  String get setupMonitoringInAppSearchLoadFailed;

  /// Settings row and title of the family plan screen.
  ///
  /// In en, this message translates to:
  /// **'Family plan'**
  String get planTitle;

  /// What the plan covers.
  ///
  /// In en, this message translates to:
  /// **'One plan covers every child and device in your family.'**
  String get planIntro;

  /// The plan is running.
  ///
  /// In en, this message translates to:
  /// **'Your family plan is active.'**
  String get planActive;

  /// Next automatic payment.
  ///
  /// In en, this message translates to:
  /// **'Renews on {date}'**
  String planRenewsOn(String date);

  /// The plan will not renew.
  ///
  /// In en, this message translates to:
  /// **'Ends on {date}'**
  String planEndsOn(String date);

  /// Apple’s store as it reads inside a sentence ("in the App Store"). It fills {store} in the other plan strings. Keep the brand App Store in Latin letters.
  ///
  /// In en, this message translates to:
  /// **'the App Store'**
  String get planAppStoreName;

  /// Renewal payment failed; service still runs for a short time. Warning before a pause.
  ///
  /// In en, this message translates to:
  /// **'Your last payment didn’t go through. Update your payment method in {store} soon, or OSRA will pause and stop protecting your children’s devices.'**
  String planGrace(String store);

  /// Same moment as planGrace, for a parent who is not the family owner and cannot change the payment.
  ///
  /// In en, this message translates to:
  /// **'The last payment for your family plan didn’t go through. Ask the family owner to update the payment method soon, or OSRA will pause and stop protecting your children’s devices.'**
  String get planGraceCoParent;

  /// Service is paused because the renewal payment failed. Nothing is unpaired.
  ///
  /// In en, this message translates to:
  /// **'OSRA is paused because your payment didn’t go through. Your children’s devices are not protected. Update your payment method in {store} to start again. The devices stay paired.'**
  String planOnHold(String store);

  /// Same moment as planOnHold, for a parent who is not the family owner.
  ///
  /// In en, this message translates to:
  /// **'OSRA is paused because a payment didn’t go through. Your children’s devices are not protected. Ask the family owner to update the payment method. The devices stay paired.'**
  String get planOnHoldCoParent;

  /// The parent paused the subscription in the store.
  ///
  /// In en, this message translates to:
  /// **'OSRA is paused because the subscription is paused in {store}. Your children’s devices are not protected. Resume the subscription there to start again.'**
  String planPaused(String store);

  /// Same moment as planPaused, for a parent who is not the family owner.
  ///
  /// In en, this message translates to:
  /// **'OSRA is paused because the subscription is paused. Your children’s devices are not protected. Ask the family owner to resume it.'**
  String get planPausedCoParent;

  /// First payment has not cleared yet.
  ///
  /// In en, this message translates to:
  /// **'Your payment is still being processed by {store}. The plan starts when it goes through.'**
  String planPending(String store);

  /// Warning in the last 7 days of a plan that will not renew.
  ///
  /// In en, this message translates to:
  /// **'Your family plan ends on {date}. After that, OSRA stops protecting your children’s devices.'**
  String planEnding(String date);

  /// The family had a plan and it ended.
  ///
  /// In en, this message translates to:
  /// **'Your family plan has ended. Your children’s devices are not protected.'**
  String get planEnded;

  /// The family never had a plan.
  ///
  /// In en, this message translates to:
  /// **'Your family does not have a plan yet.'**
  String get planNone;

  /// The app cannot read the plan status, usually because it is out of date.
  ///
  /// In en, this message translates to:
  /// **'This version of the app can’t show your plan. Update the OSRA app.'**
  String get planUnknown;

  /// Name of the monthly choice.
  ///
  /// In en, this message translates to:
  /// **'Monthly'**
  String get planMonthly;

  /// Name of the yearly choice.
  ///
  /// In en, this message translates to:
  /// **'Yearly'**
  String get planYearly;

  /// Price as the store formats it, per month.
  ///
  /// In en, this message translates to:
  /// **'{price} per month'**
  String planPricePerMonth(String price);

  /// Price as the store formats it, per year.
  ///
  /// In en, this message translates to:
  /// **'{price} per year'**
  String planPricePerYear(String price);

  /// Button that opens the store purchase sheet.
  ///
  /// In en, this message translates to:
  /// **'Subscribe'**
  String get planSubscribe;

  /// Same button for a family whose plan ended.
  ///
  /// In en, this message translates to:
  /// **'Subscribe again'**
  String get planResubscribe;

  /// Renewal terms next to the price. Both stores require this.
  ///
  /// In en, this message translates to:
  /// **'The subscription renews automatically until you cancel. You can cancel at any time in {store}.'**
  String planAutoRenewNote(String store);

  /// Link to the terms of use.
  ///
  /// In en, this message translates to:
  /// **'Terms of use'**
  String get planTermsLink;

  /// Link to the privacy policy.
  ///
  /// In en, this message translates to:
  /// **'Privacy policy'**
  String get planPrivacyLink;

  /// Button that looks for a purchase already made. Never charges.
  ///
  /// In en, this message translates to:
  /// **'Restore purchases'**
  String get planRestore;

  /// Restore found nothing.
  ///
  /// In en, this message translates to:
  /// **'No purchase was found for this store account.'**
  String get planRestoreNone;

  /// Button that opens the subscription page of the store.
  ///
  /// In en, this message translates to:
  /// **'Manage in {store}'**
  String planManage(String store);

  /// Button on the warning that a payment failed.
  ///
  /// In en, this message translates to:
  /// **'Update payment'**
  String get planUpdatePayment;

  /// Bought on the other kind of phone. No link to a payment page.
  ///
  /// In en, this message translates to:
  /// **'This plan was bought in {store} and is managed there.'**
  String planOtherStore(String store);

  /// Shown to a parent who is not the family owner.
  ///
  /// In en, this message translates to:
  /// **'Only the family owner can subscribe or change the plan.'**
  String get planOwnerOnly;

  /// Asked before any money is taken.
  ///
  /// In en, this message translates to:
  /// **'Confirm your email address first, then subscribe. You have not been charged.'**
  String get planConfirmEmail;

  /// The store cannot sell right now.
  ///
  /// In en, this message translates to:
  /// **'We can’t reach {store} right now. Try again later.'**
  String planStoreUnavailable(String store);

  /// The store reported a failed purchase or restore.
  ///
  /// In en, this message translates to:
  /// **'That didn’t work. If you see a payment in {store}, tap Restore purchases.'**
  String planPurchaseFailed(String store);

  /// Paid in the store, not yet confirmed by our server.
  ///
  /// In en, this message translates to:
  /// **'Your payment went through and we are still confirming it. Do not pay again.'**
  String get planConfirming;

  /// Button beside planConfirming.
  ///
  /// In en, this message translates to:
  /// **'Check again'**
  String get planCheckAgain;

  /// The store account already pays for a different family.
  ///
  /// In en, this message translates to:
  /// **'This purchase belongs to another family account.'**
  String get planOtherFamily;

  /// The plan could not be read from the server.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t load your plan.'**
  String get planLoadFailed;

  /// No description provided for @commandResetPin.
  ///
  /// In en, this message translates to:
  /// **'Reset PIN'**
  String get commandResetPin;

  /// No description provided for @statusUnconfirmed.
  ///
  /// In en, this message translates to:
  /// **'Not confirmed by the device'**
  String get statusUnconfirmed;

  /// No description provided for @resetPinTitle.
  ///
  /// In en, this message translates to:
  /// **'Reset the PIN on {device}'**
  String resetPinTitle(String device);

  /// No description provided for @resetPinIntro.
  ///
  /// In en, this message translates to:
  /// **'Choose a new parent PIN for your child\'s phone. Your child will be told that the PIN was reset, but won\'t see it.'**
  String get resetPinIntro;

  /// No description provided for @resetPinNew.
  ///
  /// In en, this message translates to:
  /// **'New PIN'**
  String get resetPinNew;

  /// No description provided for @showPin.
  ///
  /// In en, this message translates to:
  /// **'Show PIN'**
  String get showPin;

  /// No description provided for @hidePin.
  ///
  /// In en, this message translates to:
  /// **'Hide PIN'**
  String get hidePin;

  /// No description provided for @resetPinRepeat.
  ///
  /// In en, this message translates to:
  /// **'Repeat the new PIN'**
  String get resetPinRepeat;

  /// No description provided for @resetPinRule.
  ///
  /// In en, this message translates to:
  /// **'Use 4 to 8 digits.'**
  String get resetPinRule;

  /// No description provided for @resetPinWeak.
  ///
  /// In en, this message translates to:
  /// **'This PIN is too easy to guess. Choose another one.'**
  String get resetPinWeak;

  /// No description provided for @resetPinMismatch.
  ///
  /// In en, this message translates to:
  /// **'The two PINs don\'t match.'**
  String get resetPinMismatch;

  /// On Reset PIN for an iPhone, just above the button. button is the text of that button (commandResetPin).
  ///
  /// In en, this message translates to:
  /// **'Open OSRA Kids on your child\'s iPhone, then tap \"{button}\" here.'**
  String resetPinOpenIphone(String button);

  /// No description provided for @resetPinProof.
  ///
  /// In en, this message translates to:
  /// **'Confirm it\'s you'**
  String get resetPinProof;

  /// No description provided for @resetPinWrongProof.
  ///
  /// In en, this message translates to:
  /// **'That password or code isn\'t right. The PIN wasn\'t changed.'**
  String get resetPinWrongProof;

  /// No description provided for @resetPinWaiting.
  ///
  /// In en, this message translates to:
  /// **'Sent. Waiting for your child\'s phone'**
  String get resetPinWaiting;

  /// No description provided for @resetPinWaitingDetail.
  ///
  /// In en, this message translates to:
  /// **'The phone needs to be on and online. The request ends after 15 minutes.'**
  String get resetPinWaitingDetail;

  /// No description provided for @resetPinChanged.
  ///
  /// In en, this message translates to:
  /// **'PIN changed'**
  String get resetPinChanged;

  /// On the page after a PIN reset, only while the phone is still open from an unlock with the parent PIN. {name} is the child.
  ///
  /// In en, this message translates to:
  /// **'{name}\'s phone was opened with the old PIN and may still be open. You can lock it now.'**
  String resetPinStillOpen(String name);

  /// No description provided for @resetPinLockNow.
  ///
  /// In en, this message translates to:
  /// **'Lock now'**
  String get resetPinLockNow;

  /// No description provided for @resetPinNotDelivered.
  ///
  /// In en, this message translates to:
  /// **'Not delivered'**
  String get resetPinNotDelivered;

  /// No description provided for @resetPinNotDeliveredDetail.
  ///
  /// In en, this message translates to:
  /// **'Your child\'s phone didn\'t receive the new PIN in time. The old PIN still works.'**
  String get resetPinNotDeliveredDetail;

  /// No description provided for @resetPinUnconfirmed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t confirm whether the PIN changed'**
  String get resetPinUnconfirmed;

  /// No description provided for @resetPinUnconfirmedDetail.
  ///
  /// In en, this message translates to:
  /// **'Your child\'s phone received the request but didn\'t answer. Try the new PIN on it first. If it doesn\'t work, use the old one.'**
  String get resetPinUnconfirmedDetail;

  /// No description provided for @resetPinReplaced.
  ///
  /// In en, this message translates to:
  /// **'Replaced by a newer reset'**
  String get resetPinReplaced;

  /// No description provided for @resetPinUnknown.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t check what happened'**
  String get resetPinUnknown;

  /// No description provided for @resetPinCheckAgain.
  ///
  /// In en, this message translates to:
  /// **'Check again'**
  String get resetPinCheckAgain;

  /// No description provided for @resetPinNotSupported.
  ///
  /// In en, this message translates to:
  /// **'Not supported on this device yet'**
  String get resetPinNotSupported;

  /// No description provided for @resetPinCannotCheck.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t check your child\'s phone. Open OSRA Kids on it and try again.'**
  String get resetPinCannotCheck;

  /// No description provided for @resetPinNotPaired.
  ///
  /// In en, this message translates to:
  /// **'Your child\'s phone is no longer connected. Pair it again first.'**
  String get resetPinNotPaired;

  /// In place of the error when a parent removes a device or a child, or deletes the account, within 24 hours of a completed reset of two-step verification.
  ///
  /// In en, this message translates to:
  /// **'Two-step verification was reset on your account. To protect your family, you can do this after {time}.'**
  String waitAfterReset(String time);

  /// Home page, while a family waits seven days for its deletion (#2400).
  ///
  /// In en, this message translates to:
  /// **'Your family will be deleted on {time}'**
  String familyDeletionTitle(String time);

  /// No description provided for @familyDeletionMine.
  ///
  /// In en, this message translates to:
  /// **'Somebody with your password asked for this on the web. If you don\'t want it, cancel it here.'**
  String get familyDeletionMine;

  /// No description provided for @familyDeletionByOwner.
  ///
  /// In en, this message translates to:
  /// **'The owner asked for this on the web. If it surprises you, talk to the owner or cancel it here.'**
  String get familyDeletionByOwner;

  /// No description provided for @familyDeletionOwnerOnly.
  ///
  /// In en, this message translates to:
  /// **'The owner asked for this again on the web. This time only the owner can cancel. If you think the owner didn\'t ask for it, write to {email}.'**
  String familyDeletionOwnerOnly(String email);

  /// No description provided for @familyDeletionCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel the deletion'**
  String get familyDeletionCancel;

  /// No description provided for @familyDeletionCancelled.
  ///
  /// In en, this message translates to:
  /// **'The deletion is cancelled'**
  String get familyDeletionCancelled;

  /// No description provided for @familyDeletionCancelledMine.
  ///
  /// In en, this message translates to:
  /// **'Nothing was deleted. If you didn\'t ask for it, somebody knows your password. Choose a new one now.'**
  String get familyDeletionCancelledMine;

  /// No description provided for @familyDeletionNothingDeleted.
  ///
  /// In en, this message translates to:
  /// **'Nothing was deleted.'**
  String get familyDeletionNothingDeleted;

  /// No description provided for @familyDeletionTooLate.
  ///
  /// In en, this message translates to:
  /// **'This can\'t be cancelled any more'**
  String get familyDeletionTooLate;

  /// No description provided for @familyDeletionTooLateBody.
  ///
  /// In en, this message translates to:
  /// **'The deletion has started or is already finished.'**
  String get familyDeletionTooLateBody;

  /// No description provided for @familyDeletionEnded.
  ///
  /// In en, this message translates to:
  /// **'Deletion stopped'**
  String get familyDeletionEnded;

  /// No description provided for @familyDeletionEndedBody.
  ///
  /// In en, this message translates to:
  /// **'Nothing was deleted. If you still want to delete the family, ask for a new link.'**
  String get familyDeletionEndedBody;

  /// No description provided for @familyDeletionEndedChanged.
  ///
  /// In en, this message translates to:
  /// **'Your password or a way to sign in was changed, so we stopped it. Nothing was deleted. If you still want to delete the family, ask for a new link.'**
  String get familyDeletionEndedChanged;

  /// No description provided for @familyDeletionEndedUsed.
  ///
  /// In en, this message translates to:
  /// **'Somebody used your account in the OSRA app, so we stopped it. Nothing was deleted. If you still want to delete the family, ask for a new link.'**
  String get familyDeletionEndedUsed;

  /// No description provided for @familyDeletionEndedFamily.
  ///
  /// In en, this message translates to:
  /// **'Something in the family changed, so we stopped it. Nothing was deleted. If you still want to delete the family, ask for a new link.'**
  String get familyDeletionEndedFamily;

  /// No description provided for @resetPinRecentChange.
  ///
  /// In en, this message translates to:
  /// **'Your password or sign-in codes changed recently. To protect your family, you can reset a PIN after {time}.'**
  String resetPinRecentChange(String time);

  /// No description provided for @resetPinLimit.
  ///
  /// In en, this message translates to:
  /// **'Too many PIN resets on this device. Try again after {time}.'**
  String resetPinLimit(String time);

  /// No description provided for @commandRefusedPinNotChanged.
  ///
  /// In en, this message translates to:
  /// **'The PIN on your child\'s phone wasn\'t changed. The current PIN still works.'**
  String get commandRefusedPinNotChanged;

  /// No description provided for @commandRefusedPinExpired.
  ///
  /// In en, this message translates to:
  /// **'The PIN wasn\'t changed. Check the date and time on your child\'s phone, then try again.'**
  String get commandRefusedPinExpired;

  /// No description provided for @alertTitleDevicePinReset.
  ///
  /// In en, this message translates to:
  /// **'PIN reset sent'**
  String get alertTitleDevicePinReset;

  /// No description provided for @alertTitleDevicePinResetRefused.
  ///
  /// In en, this message translates to:
  /// **'PIN reset refused'**
  String get alertTitleDevicePinResetRefused;

  /// No description provided for @alertBodyDevicePinReset.
  ///
  /// In en, this message translates to:
  /// **'{who} sent a new PIN to {device}. The old PIN stops working when the phone receives it.'**
  String alertBodyDevicePinReset(String who, String device);

  /// No description provided for @alertBodyDevicePinResetRefused.
  ///
  /// In en, this message translates to:
  /// **'{who} tried to reset the PIN on {device}. OSRA refused because the password or sign-in codes on that account changed in the last 24 hours.'**
  String alertBodyDevicePinResetRefused(String who, String device);

  /// No description provided for @childNotAvailableYet.
  ///
  /// In en, this message translates to:
  /// **'OSRA isn\'t available for this child yet.'**
  String get childNotAvailableYet;

  /// No description provided for @childNoLongerAvailable.
  ///
  /// In en, this message translates to:
  /// **'OSRA is no longer available for this child.'**
  String get childNoLongerAvailable;

  /// Edit rules list: which days a limit covers and the limit, e.g. "Mon–Fri: 2 hours".
  ///
  /// In en, this message translates to:
  /// **'{days}: {value}'**
  String rulesDaysValue(String days, String value);

  /// Edit rules list: a rule's start and end time, e.g. "9:00 PM to 7:00 AM".
  ///
  /// In en, this message translates to:
  /// **'{start} to {end}'**
  String rulesTimeRange(String start, String end);

  /// Edit rules list: school days or a routine name, then its time range from rulesTimeRange.
  ///
  /// In en, this message translates to:
  /// **'{name}, {time}'**
  String rulesNameAndTime(String name, String time);

  /// Edit rules list: school hours are on but no weekday is selected, so they never apply.
  ///
  /// In en, this message translates to:
  /// **'No school days chosen'**
  String get rulesNoSchoolDays;

  /// Edit rules list: how many website categories the web filter blocks.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No categories blocked} =1{1 category blocked} other{{count} categories blocked}}'**
  String rulesCategoriesBlocked(int count);

  /// Edit rules list: SafeSearch is enforced.
  ///
  /// In en, this message translates to:
  /// **'SafeSearch on'**
  String get rulesSafeSearchOn;

  /// Edit rules list: SafeSearch is not enforced.
  ///
  /// In en, this message translates to:
  /// **'SafeSearch off'**
  String get rulesSafeSearchOff;

  /// Edit rules list: how many apps are blocked. Shown only when above zero.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 app blocked} other{{count} apps blocked}}'**
  String rulesAppsBlocked(int count);

  /// Edit rules list: how many apps have their own time limit. Shown only when above zero.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 app with a time limit} other{{count} apps with a time limit}}'**
  String rulesAppsLimited(int count);

  /// Edit rules list: how many apps stay open at bedtime and in school hours. Shown only when above zero.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 app always allowed} other{{count} apps always allowed}}'**
  String rulesAppsAlwaysAllowed(int count);

  /// Edit rules list: no app is blocked, limited or always allowed.
  ///
  /// In en, this message translates to:
  /// **'No apps blocked or limited'**
  String get rulesAppsNone;

  /// Edit rules list: the child has no routines.
  ///
  /// In en, this message translates to:
  /// **'No routines yet'**
  String get rulesRoutinesNone;

  /// Edit rules list: routines beyond the two named above.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 more} other{{count} more}}'**
  String rulesRoutinesMore(int count);

  /// Alerts page: heading of the group of alerts and requests that still wait for the parent.
  ///
  /// In en, this message translates to:
  /// **'Needs you'**
  String get alertsNeedsYou;

  /// Alerts page: shown above the history when no alert or request waits for the parent.
  ///
  /// In en, this message translates to:
  /// **'Nothing needs you right now'**
  String get alertsNothingNeedsYou;

  /// Alerts page: count next to "Needs you" when more may wait than the app has loaded, e.g. "50+".
  ///
  /// In en, this message translates to:
  /// **'{count}+'**
  String alertsCountAtLeast(String count);

  /// Alerts page: an alert from an earlier day in the "Needs you" group, day then time, e.g. "Yesterday, 14:05".
  ///
  /// In en, this message translates to:
  /// **'{day}, {time}'**
  String alertsDayAndTime(String day, String time);

  /// While the server is asked to mark an alert as reviewed (#1908).
  ///
  /// In en, this message translates to:
  /// **'Marking as reviewed…'**
  String get alertReviewPending;

  /// The review was refused because one more message was flagged in the same alert (#1908).
  ///
  /// In en, this message translates to:
  /// **'Another message was flagged. Review it to clear this alert.'**
  String get alertReviewNewMessage;

  /// Button in the notice about another flagged message. Scrolls up to that message (#1908).
  ///
  /// In en, this message translates to:
  /// **'See message'**
  String get alertReviewSeeMessage;

  /// The review was refused because the alert changed, with no new message (#1908).
  ///
  /// In en, this message translates to:
  /// **'This alert was updated. Check it again before marking it as reviewed.'**
  String get alertReviewUpdated;

  /// This guardian may answer but may not mark alerts as reviewed (#1908).
  ///
  /// In en, this message translates to:
  /// **'Your answer was saved. Ask your family owner to let you mark alerts as reviewed.'**
  String get alertReviewNotAllowed;

  /// The review could not be sent: no connection (#1908).
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t mark as reviewed. Check your connection and try again.'**
  String get alertReviewOffline;

  /// The server refused the review because of too many requests (#1908).
  ///
  /// In en, this message translates to:
  /// **'Too many requests right now. Wait a little and try again.'**
  String get alertReviewRateLimited;

  /// The server failed to mark the alert as reviewed (#1908).
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t mark as reviewed. Try again.'**
  String get alertReviewFailed;

  /// The answer to 'Was OSRA right to flag this?' was saved, the review after it failed (#1908).
  ///
  /// In en, this message translates to:
  /// **'Your answer was saved. We couldn\'t mark this alert as reviewed. Try again.'**
  String get alertReviewFailedAnswerSaved;

  /// osra#2243: page shown when the app opens with a saved sign-in but cannot reach OSRA. Under the sentence that says why; above the Try again and Sign out buttons.
  ///
  /// In en, this message translates to:
  /// **'This phone stays signed in. OSRA keeps trying to connect.'**
  String get noConnectionStaysSignedIn;

  /// Shown for a moment when the parent taps Sign out and the server cannot be reached. The parent is still signed in.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t sign out. Check your connection and try again.'**
  String get signOutFailed;

  /// Insights: name of the row that opens the time per app and per category.
  ///
  /// In en, this message translates to:
  /// **'Time by app and category'**
  String get insightsTimeByAppTitle;

  /// Insights, under the Activity timeline row: the newest item, e.g. "Latest: YouTube".
  ///
  /// In en, this message translates to:
  /// **'Latest: {item}'**
  String insightsLatest(String item);

  /// Insights: a timeline item and what it was, e.g. "example.com (Blocked site)".
  ///
  /// In en, this message translates to:
  /// **'{item} ({kind})'**
  String insightsItemWithKind(String item, String kind);

  /// Insights, under the "Time by app and category" row: the app with the most time and that time.
  ///
  /// In en, this message translates to:
  /// **'Most used: {app}, {time}'**
  String insightsMostUsed(String app, String time);

  /// Insights, under the "Phone calls & texts" row: number of calls, then number of texts, e.g. "2 calls, 4 SMS".
  ///
  /// In en, this message translates to:
  /// **'{calls}, {texts}'**
  String insightsCallsAndTextsCount(String calls, String texts);

  /// Insights, under the "Screen time & web history" row, which opens a page with the time of each day and the visited sites.
  ///
  /// In en, this message translates to:
  /// **'Day by day, with the sites visited'**
  String get insightsHistoryRowNote;

  /// Screen reader name of a delete button next to an app rule or a routine. {name} is the app or routine name.
  ///
  /// In en, this message translates to:
  /// **'Remove {name}'**
  String removeNamedItem(String name);

  /// Insights, under the recorded screen time: the days that the total covers.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Last day} other{Last {count} days}}'**
  String insightsLastDays(int count);

  /// Stands in a quoted message of the child where OSRA hides a full date. Keep the square brackets.
  ///
  /// In en, this message translates to:
  /// **'[date]'**
  String get quotedMaskDate;

  /// Stands in a quoted message of the child where OSRA hides a long number. Keep the square brackets.
  ///
  /// In en, this message translates to:
  /// **'[number]'**
  String get quotedMaskNumber;

  /// Stands in a quoted message of the child where OSRA hides a phone number. Keep the square brackets.
  ///
  /// In en, this message translates to:
  /// **'[phone number]'**
  String get quotedMaskPhone;

  /// Stands in a quoted message of the child where OSRA hides an email address. Keep the square brackets.
  ///
  /// In en, this message translates to:
  /// **'[email address]'**
  String get quotedMaskEmail;

  /// Child's phone was opened with the parent PIN for a chosen time (#2248). {time} is a clock time.
  ///
  /// In en, this message translates to:
  /// **'Open until {time}'**
  String pinOpenUntil(String time);

  /// Opened with the parent PIN without an end time (#2248).
  ///
  /// In en, this message translates to:
  /// **'Open until a parent locks it again'**
  String get pinOpenUntilParentLocks;

  /// Small line below 'Open until …' (#2248).
  ///
  /// In en, this message translates to:
  /// **'Opened with the parent PIN'**
  String get pinOpenedWithPin;

  /// The phone locked again by itself when the chosen time was over (#2248).
  ///
  /// In en, this message translates to:
  /// **'Locked again at {time}'**
  String pinLockedAgainAt(String time);

  /// The chosen time is over and the phone hasn't reported that it is locked (#2248).
  ///
  /// In en, this message translates to:
  /// **'Should be locked again since {time}. Not confirmed yet.'**
  String pinLockNotConfirmed(String time);

  /// Tamper alert metadata.type 'computer_zone_changed' (Windows), and the title of the question on the child's page (#1133).
  ///
  /// In en, this message translates to:
  /// **'The time zone on this computer was changed'**
  String get alertTitleComputerZone;

  /// The sentence below alertTitleComputerZone. {newZone} is what the computer says now, {oldZone} what its rules follow, both as in settingsTimeZone (#1133).
  ///
  /// In en, this message translates to:
  /// **'The computer now says {newZone}. Bedtime and time limits still follow {oldZone}. If you\'ve moved or are traveling, use the new time zone. If not, keep the old one.'**
  String alertBodyComputerZone(String newZone, String oldZone);

  /// Button: the computer's bedtime and time limits follow this new zone (#1133).
  ///
  /// In en, this message translates to:
  /// **'Use {zone}'**
  String computerZoneUse(String zone);

  /// Button: they go on following this old zone (#1133).
  ///
  /// In en, this message translates to:
  /// **'Keep {zone}'**
  String computerZoneKeep(String zone);

  /// A quiet line on the child's page after a parent chose computerZoneKeep, while the two clocks differ. Below it computerZoneUse (#1133).
  ///
  /// In en, this message translates to:
  /// **'This computer\'s clock says {newZone}. Bedtime and time limits follow {oldZone}.'**
  String computerZoneKept(String newZone, String oldZone);

  /// Tamper alert metadata.type 'parent_pin_count_reset' (Windows): the parent PIN is paused for an hour.
  ///
  /// In en, this message translates to:
  /// **'The parent PIN is paused on this computer'**
  String get alertTitlePinPaused;

  /// The sentence below alertTitlePinPaused.
  ///
  /// In en, this message translates to:
  /// **'OSRA Kids couldn\'t read its count of PIN tries. To be safe, the parent PIN works again in 1 hour. You can unlock the computer from your phone at any time.'**
  String get alertBodyPinPaused;

  /// Shown instead of the password and code fields on Remove device, Delete child and Reset PIN, to a parent who uses text-message codes and has no authenticator app. Button below: mfaSetupAuthenticator.
  ///
  /// In en, this message translates to:
  /// **'For this step you need an authenticator app. Set it up once, then come back here.'**
  String get authenticatorNeeded;

  /// Only on Reset PIN, below authenticatorNeeded: a new authenticator starts a 24-hour wait.
  ///
  /// In en, this message translates to:
  /// **'You can reset a PIN 24 hours after you set up the authenticator app.'**
  String get resetPinAfterAuthenticator;

  /// An alert to every parent, once after a restore from a backup. The words are the email's (services/api/data/email-l10n).
  ///
  /// In en, this message translates to:
  /// **'Please check your family\'s settings'**
  String get alertTitleAfterRestore;

  /// Then the lines alertAfterRestoreRules, …Notifications, …BirthDates and …Devices.
  ///
  /// In en, this message translates to:
  /// **'We had to restore OSRA from a backup. Changes made between {from} and {to} may be missing. Please look at these once:'**
  String alertBodyAfterRestoreCheckSettings(String from, String to);

  /// No description provided for @alertAfterRestoreRules.
  ///
  /// In en, this message translates to:
  /// **'Rules, time limits and blocked sites: is everything as you set it?'**
  String get alertAfterRestoreRules;

  /// No description provided for @alertAfterRestoreNotifications.
  ///
  /// In en, this message translates to:
  /// **'Notifications and message checks: are the right people and alerts switched on?'**
  String get alertAfterRestoreNotifications;

  /// No description provided for @alertAfterRestoreBirthDates.
  ///
  /// In en, this message translates to:
  /// **'Dates of birth: are they still right for each child?'**
  String get alertAfterRestoreBirthDates;

  /// No description provided for @alertAfterRestoreDevices.
  ///
  /// In en, this message translates to:
  /// **'Devices: if you connected a device in that time, connect it again. Open your child\'s page and tap Pair a device.'**
  String get alertAfterRestoreDevices;

  /// {from} and {to} of alertBodyAfterRestoreCheckSettings: date and time, then the family's time zone, like the email.
  ///
  /// In en, this message translates to:
  /// **'{time} ({zone})'**
  String alertAfterRestoreTime(String time, String zone);

  /// Below the alert. Opens Settings.
  ///
  /// In en, this message translates to:
  /// **'Check settings'**
  String get alertAfterRestoreButton;

  /// On the delete account screen, before the final confirmation. Shown to the family owner while a store bills the family.
  ///
  /// In en, this message translates to:
  /// **'Deleting your account doesn’t cancel your subscription. Cancel it in {store} first, or you’ll keep being charged.'**
  String deleteAccountStillBilled(String store);

  /// Button on a child's page and title of the pages it opens (#627).
  ///
  /// In en, this message translates to:
  /// **'Add a computer'**
  String get addComputer;

  /// No description provided for @addComputerWhich.
  ///
  /// In en, this message translates to:
  /// **'Which computer does your child use?'**
  String get addComputerWhich;

  /// No description provided for @addComputerWindows.
  ///
  /// In en, this message translates to:
  /// **'Windows'**
  String get addComputerWindows;

  /// No description provided for @addComputerMac.
  ///
  /// In en, this message translates to:
  /// **'Mac'**
  String get addComputerMac;

  /// Every parent reads this before the pairing code, for Windows and Mac (#627).
  ///
  /// In en, this message translates to:
  /// **'Your child needs a standard account on this computer. An administrator can turn OSRA off.'**
  String get addComputerStandardAccount;

  /// Heading above the steps in addComputerMakeStandardWindows or ...Mac.
  ///
  /// In en, this message translates to:
  /// **'If your child is an administrator today'**
  String get addComputerIfAdministrator;

  /// One step on each line (\n). Names in Windows 11 as Windows itself shows them in this language: Settings > Accounts > Other users > Change account type > Standard User.
  ///
  /// In en, this message translates to:
  /// **'Sign in to the computer with your own administrator account. If you don\'t have one, add one first. Your child shouldn\'t know its password.\nOpen Settings, then Accounts, then Other users.\nSelect your child\'s account, then “Change account type”.\nChoose “Standard User”, then “OK”. Then restart the computer.'**
  String get addComputerMakeStandardWindows;

  /// One step on each line (\n). Names in macOS 27 as the Mac itself shows them in this language: System Settings > Users & Groups > info button > Allow this user to administer this computer.
  ///
  /// In en, this message translates to:
  /// **'Sign in to the Mac with your own administrator account. If you don\'t have one, add one first. Your child shouldn\'t know its password.\nOpen System Settings, then Users & Groups.\nClick the info button next to your child\'s account.\nTurn off “Allow this user to administer this computer”, then restart the Mac.'**
  String get addComputerMakeStandardMac;

  /// No description provided for @addComputerShowCode.
  ///
  /// In en, this message translates to:
  /// **'Show the code'**
  String get addComputerShowCode;

  /// Stands under the pairing code and the download address, such as osratech.com/windows.
  ///
  /// In en, this message translates to:
  /// **'On the computer, open this address and install OSRA Kids. Then type the code there.'**
  String get addComputerInstallThenType;

  /// No description provided for @addComputerWaiting.
  ///
  /// In en, this message translates to:
  /// **'Waiting for the computer…'**
  String get addComputerWaiting;

  /// No description provided for @addComputerAllowed.
  ///
  /// In en, this message translates to:
  /// **'Allowed. The computer is finishing pairing…'**
  String get addComputerAllowed;

  /// No description provided for @addComputerDenied.
  ///
  /// In en, this message translates to:
  /// **'Declined. Make a new code to pair a computer.'**
  String get addComputerDenied;

  /// No description provided for @addComputerConnected.
  ///
  /// In en, this message translates to:
  /// **'Computer connected.'**
  String get addComputerConnected;

  /// No description provided for @computerSetupNeverReported.
  ///
  /// In en, this message translates to:
  /// **'This computer has not reported what it can do yet.'**
  String get computerSetupNeverReported;

  /// No description provided for @computerSetupStale.
  ///
  /// In en, this message translates to:
  /// **'Last reported {age} — the computer may not have caught up yet.'**
  String computerSetupStale(String age);

  /// No description provided for @computerSetupFixList.
  ///
  /// In en, this message translates to:
  /// **'What to fix on the computer'**
  String get computerSetupFixList;

  /// No description provided for @computerSetupNothingMissing.
  ///
  /// In en, this message translates to:
  /// **'Every permission this computer needs is in place.'**
  String get computerSetupNothingMissing;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) => <String>[
        'ar',
        'en',
        'fr',
        'id',
        'ms',
        'tr',
        'ur'
      ].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'ar':
      return AppLocalizationsAr();
    case 'en':
      return AppLocalizationsEn();
    case 'fr':
      return AppLocalizationsFr();
    case 'id':
      return AppLocalizationsId();
    case 'ms':
      return AppLocalizationsMs();
    case 'tr':
      return AppLocalizationsTr();
    case 'ur':
      return AppLocalizationsUr();
  }

  throw FlutterError(
      'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
      'an issue with the localizations generation tool. Please file an issue '
      'on GitHub with a reproducible sample app and the gen-l10n configuration '
      'that was used.');
}
