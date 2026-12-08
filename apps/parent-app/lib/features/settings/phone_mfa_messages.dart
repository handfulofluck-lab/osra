import '../../l10n/l10n.dart';
import 'phone_verify_screen.dart' show isolateLtr, kPhoneExample;

/// #1305 item 13 (UI/UX Bureau 7256353423): one plain sentence for every error code the ADR-0052 routes
/// answer. No raw code ever reaches the screen; anything unknown reads as "That did not work. Try again."
String phoneMfaErrorText(AppLocalizations l10n, String code, {bool atLogin = false}) {
  switch (code) {
    case 'invalid_phone_number':
      return l10n.phoneErrInvalidNumber(isolateLtr(kPhoneExample));
    case 'phone_country_not_allowed':
      return l10n.phoneErrCountry;
    case 'reauth_required':
      return l10n.mfaReauthFailed;
    case 'totp_reauth_required':
      return l10n.phoneErrAuthenticatorNeeded;
    case 'sms_cooldown_active':
      return l10n.phoneErrCooldown;
    case 'sms_daily_limit_reached':
      return l10n.phoneErrDailyLimit;
    case 'sms_global_limit_reached':
    case 'sms_temporarily_unavailable':
      return l10n.phoneErrSmsUnavailable;
    case 'sms_disabled':
      return l10n.phoneErrSmsDisabled;
    case 'sms_delivery_failed':
      return l10n.phoneErrDeliveryFailed;
    case 'invalid_code':
      return l10n.phoneErrWrongCode;
    case 'invalid_or_expired_challenge':
      return l10n.phoneErrExpired;
    case 'too_many_attempts':
    case 'challenge_locked':
      return l10n.phoneErrTooManyWrong;
    case 'phone_not_verified':
      return l10n.phoneErrNotVerified;
    case 'mfa_sms_unavailable':
      return l10n.smsErrUnavailableAtLogin;
    case 'mfa_required':
      return atLogin ? l10n.smsErrUseAuthenticator : l10n.phoneErrAuthenticatorNeeded;
    case 'mfa_reenroll_required':
      return l10n.authMfaReenrollRequired;
    case 'unauthorized':
    case 'session_revoked':
      return l10n.mfaSessionError;
    case 'network':
    case 'network_error':
      return l10n.mfaNetworkError;
    default:
      return l10n.mfaRequestFailed;
  }
}

/// The error codes [phoneMfaErrorText] maps, so a test can prove none of them falls through to the default.
const kPhoneMfaErrorCodes = <String>[
  'invalid_phone_number',
  'phone_country_not_allowed',
  'reauth_required',
  'totp_reauth_required',
  'sms_cooldown_active',
  'sms_daily_limit_reached',
  'sms_global_limit_reached',
  'sms_temporarily_unavailable',
  'sms_disabled',
  'sms_delivery_failed',
  'invalid_code',
  'invalid_or_expired_challenge',
  'too_many_attempts',
  'challenge_locked',
  'phone_not_verified',
  'mfa_sms_unavailable',
  'mfa_required',
  'mfa_reenroll_required',
];
