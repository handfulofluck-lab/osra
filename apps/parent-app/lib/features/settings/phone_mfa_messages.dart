import '../../api/phone_mfa_api.dart';
import '../../l10n/l10n.dart';

/// Maps every ADR-0052 phone-verification and SMS 2FA failure kind to a plain
/// localized sentence so raw server error codes never reach the parent screen
/// (UI/UX Bureau `#1323` note 3).
String phoneMfaFailureText(AppLocalizations l10n, PhoneMfaFailureKind kind) {
  switch (kind) {
    case PhoneMfaFailureKind.unauthorized:
      return l10n.mfaSessionError;
    case PhoneMfaFailureKind.reauthRequired:
      return l10n.mfaReauthFailed;
    case PhoneMfaFailureKind.invalidPhoneNumber:
      return l10n.phoneMfaInvalidNumber;
    case PhoneMfaFailureKind.countryNotAllowed:
      return l10n.phoneMfaCountryNotAllowed;
    case PhoneMfaFailureKind.phoneNotVerified:
      return l10n.phoneMfaVerifyFirst;
    case PhoneMfaFailureKind.invalidCode:
      return l10n.phoneMfaInvalidCode;
    case PhoneMfaFailureKind.invalidOrExpiredChallenge:
      return l10n.phoneMfaChallengeExpired;
    case PhoneMfaFailureKind.challengeLocked:
      return l10n.phoneMfaChallengeLocked;
    case PhoneMfaFailureKind.tooManyAttempts:
      return l10n.phoneMfaTooManyAttempts;
    case PhoneMfaFailureKind.cooldownActive:
      return l10n.phoneMfaCooldownActive;
    case PhoneMfaFailureKind.dailyLimitReached:
      return l10n.phoneMfaDailyLimitReached;
    case PhoneMfaFailureKind.globalLimitReached:
      return l10n.phoneMfaServiceBusy;
    case PhoneMfaFailureKind.smsTemporarilyUnavailable:
      return l10n.phoneMfaTemporarilyUnavailable;
    case PhoneMfaFailureKind.smsDisabled:
      return l10n.phoneMfaDisabled;
    case PhoneMfaFailureKind.smsDeliveryFailed:
      return l10n.phoneMfaDeliveryFailed;
    case PhoneMfaFailureKind.mfaSmsUnavailable:
      return l10n.phoneMfaLoginUnavailable;
    case PhoneMfaFailureKind.rateLimited:
      return l10n.mfaTooManyAttempts;
    case PhoneMfaFailureKind.network:
      return l10n.mfaNetworkError;
    case PhoneMfaFailureKind.malformed:
    case PhoneMfaFailureKind.unknown:
      return l10n.mfaRequestFailed;
  }
}
