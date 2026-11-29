import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import 'client.dart';
import 'models.dart';

/// Typed failures produced by the Item 13 (ADR-0052) phone-verification and
/// phone-code (SMS) 2FA routes. Screens translate [kind] into plain localized
/// sentences — never showing raw server error codes on screen.
enum PhoneMfaFailureKind {
  /// 401 `unauthorized` / `session_revoked`.
  unauthorized,

  /// 401 `reauth_required` — password or TOTP code required or did not match.
  reauthRequired,

  /// 400 `invalid_phone_number` — malformed E.164 number.
  invalidPhoneNumber,

  /// 400 `phone_country_not_allowed` — country prefix outside the allow-list.
  countryNotAllowed,

  /// 400 `phone_not_verified` — tried to enable SMS 2FA before verifying a phone.
  phoneNotVerified,

  /// 401 `invalid_code` — six-digit code did not match.
  invalidCode,

  /// 401 `invalid_or_expired_challenge` — expired, spent, or replaced code.
  invalidOrExpiredChallenge,

  /// 429 `challenge_locked` — five wrong guesses locked this code.
  challengeLocked,

  /// 429 `too_many_attempts` — account-wide verification attempt budget spent.
  tooManyAttempts,

  /// 429 `sms_cooldown_active` — 60-second resend cooldown still active.
  cooldownActive,

  /// 429 `sms_daily_limit_reached` — per-parent daily SMS quota spent.
  dailyLimitReached,

  /// 429 `sms_global_limit_reached` — service-wide daily SMS cap reached.
  globalLimitReached,

  /// 503 `sms_temporarily_unavailable` — transient SMS delivery error.
  smsTemporarilyUnavailable,

  /// 503 `sms_disabled` — SMS provider is disabled on this environment.
  smsDisabled,

  /// 422 `sms_delivery_failed` — permanent SMS delivery refusal for this number.
  smsDeliveryFailed,

  /// 401 `mfa_sms_unavailable` — SMS sign-in code could not be delivered.
  mfaSmsUnavailable,

  /// Generic 429 rate limit.
  rateLimited,

  /// Request never reached the server.
  network,

  /// Response body did not match the API contract.
  malformed,

  /// Anything else.
  unknown,
}

class PhoneMfaFailure implements Exception {
  final PhoneMfaFailureKind kind;
  final int? statusCode;

  const PhoneMfaFailure(this.kind, {this.statusCode});

  @override
  String toString() => 'PhoneMfaFailure(${kind.name}, status: $statusCode)';
}

/// Result of `GET /v1/auth/mfa/status`.
@immutable
class PhoneMfaStatus {
  final bool mfaEnabled;
  final bool totpEnabled;
  final bool mfaSmsEnabled;
  final bool phoneVerified;
  final String? maskedPhone;

  const PhoneMfaStatus({
    this.mfaEnabled = false,
    this.totpEnabled = false,
    this.mfaSmsEnabled = false,
    this.phoneVerified = false,
    this.maskedPhone,
  });

  factory PhoneMfaStatus.fromJson(Map<String, dynamic> json) {
    final masked = json['maskedPhone'];
    return PhoneMfaStatus(
      mfaEnabled: json['mfaEnabled'] == true,
      totpEnabled: json['totpEnabled'] == true,
      mfaSmsEnabled: json['mfaSmsEnabled'] == true,
      phoneVerified: json['phoneVerified'] == true,
      maskedPhone: masked is String && masked.trim().isNotEmpty ? masked.trim() : null,
    );
  }
}

/// Result of `POST /v1/auth/phone/start`.
@immutable
class PhoneStartResult {
  final String challengeId;
  final String purpose;
  final String maskedPhone;
  final DateTime? expiresAt;

  const PhoneStartResult({
    required this.challengeId,
    required this.purpose,
    required this.maskedPhone,
    this.expiresAt,
  });

  factory PhoneStartResult.fromJson(Map<String, dynamic> json) {
    final id = json['challengeId'];
    if (id is! String || id.isEmpty) {
      throw const PhoneMfaFailure(PhoneMfaFailureKind.malformed);
    }
    final expiresRaw = json['expiresAt'];
    return PhoneStartResult(
      challengeId: id,
      purpose: json['purpose'] is String ? json['purpose'] as String : 'link_phone',
      maskedPhone: json['maskedPhone'] is String ? json['maskedPhone'] as String : '***',
      expiresAt: expiresRaw is String ? DateTime.tryParse(expiresRaw) : null,
    );
  }
}

/// Result of `POST /v1/auth/phone/confirm`.
@immutable
class PhoneConfirmResult {
  final bool phoneVerified;
  final String maskedPhone;
  final bool sessionsRevoked;

  const PhoneConfirmResult({
    required this.phoneVerified,
    required this.maskedPhone,
    required this.sessionsRevoked,
  });

  factory PhoneConfirmResult.fromJson(Map<String, dynamic> json) {
    return PhoneConfirmResult(
      phoneVerified: json['phoneVerified'] == true,
      maskedPhone: json['maskedPhone'] is String ? json['maskedPhone'] as String : '***',
      sessionsRevoked: json['sessionsRevoked'] == true,
    );
  }
}

/// Result of `POST /v1/auth/mfa/sms/enable`.
@immutable
class SmsMfaEnableResult {
  final bool mfaEnabled;
  final bool mfaSmsEnabled;
  final String? maskedPhone;
  final RecoveryCodeBatch? recoveryBatch;

  const SmsMfaEnableResult({
    required this.mfaEnabled,
    required this.mfaSmsEnabled,
    this.maskedPhone,
    this.recoveryBatch,
  });

  factory SmsMfaEnableResult.fromJson(Map<String, dynamic> json) {
    final batch = json['recoveryCodes'] is List ? RecoveryCodeBatch.fromJson(json) : null;
    final masked = json['maskedPhone'];
    return SmsMfaEnableResult(
      mfaEnabled: json['mfaEnabled'] == true,
      mfaSmsEnabled: json['mfaSmsEnabled'] == true,
      maskedPhone: masked is String && masked.trim().isNotEmpty ? masked.trim() : null,
      recoveryBatch: batch != null && !batch.isEmpty ? batch : null,
    );
  }
}

/// Result of `POST /v1/auth/mfa/sms/disable`.
@immutable
class SmsMfaDisableResult {
  final bool mfaEnabled;
  final bool mfaSmsEnabled;

  const SmsMfaDisableResult({
    required this.mfaEnabled,
    required this.mfaSmsEnabled,
  });

  factory SmsMfaDisableResult.fromJson(Map<String, dynamic> json) {
    return SmsMfaDisableResult(
      mfaEnabled: json['mfaEnabled'] == true,
      mfaSmsEnabled: json['mfaSmsEnabled'] == true,
    );
  }
}

/// Pending SMS 2FA challenge returned by `POST /v1/auth/login` (`401 mfa_sms_required`).
@immutable
class SmsLoginChallenge {
  final String challengeId;
  final String maskedPhone;
  final DateTime? expiresAt;
  final List<String> recoveryOptions;

  const SmsLoginChallenge({
    required this.challengeId,
    required this.maskedPhone,
    this.expiresAt,
    this.recoveryOptions = const ['recovery_code', 'mfa_reset'],
  });
}

/// Thin client over the ADR-0052 (`#1323`) parent phone verification and SMS 2FA routes.
class PhoneMfaApi {
  PhoneMfaApi(this._client);

  final ApiClient _client;

  Future<PhoneMfaStatus> getStatus() async {
    try {
      final res = await _client.raw.get('/v1/auth/mfa/status');
      final data = res.data;
      if (data is Map) return PhoneMfaStatus.fromJson(Map<String, dynamic>.from(data));
      throw const PhoneMfaFailure(PhoneMfaFailureKind.malformed);
    } on DioException catch (e) {
      throw failureFromDio(e);
    }
  }

  Future<PhoneStartResult> startPhoneVerification({
    required String phoneNumber,
    String? password,
    String? code,
  }) async {
    final data = await _post('/v1/auth/phone/start', {
      'phoneNumber': phoneNumber,
      if (password != null && password.isNotEmpty) 'password': password,
      if (code != null && code.isNotEmpty) 'code': code,
    });
    return PhoneStartResult.fromJson(data);
  }

  Future<PhoneConfirmResult> confirmPhoneVerification({
    required String challengeId,
    required String code,
  }) async {
    final data = await _post('/v1/auth/phone/confirm', {
      'challengeId': challengeId,
      'code': code,
    });
    return PhoneConfirmResult.fromJson(data);
  }

  Future<SmsMfaEnableResult> enableSmsMfa({String? password, String? code}) async {
    final data = await _post('/v1/auth/mfa/sms/enable', {
      if (password != null && password.isNotEmpty) 'password': password,
      if (code != null && code.isNotEmpty) 'code': code,
    });
    return SmsMfaEnableResult.fromJson(data);
  }

  Future<SmsMfaDisableResult> disableSmsMfa({String? password, String? code}) async {
    final data = await _post('/v1/auth/mfa/sms/disable', {
      if (password != null && password.isNotEmpty) 'password': password,
      if (code != null && code.isNotEmpty) 'code': code,
    });
    return SmsMfaDisableResult.fromJson(data);
  }

  Future<Map<String, dynamic>> _post(String path, Map<String, dynamic> body) async {
    try {
      final res = await _client.raw.post(path, data: body);
      final data = res.data;
      if (data is Map) return Map<String, dynamic>.from(data);
      throw const PhoneMfaFailure(PhoneMfaFailureKind.malformed);
    } on DioException catch (e) {
      throw failureFromDio(e);
    }
  }

  static PhoneMfaFailure failureFromDio(DioException e) {
    final status = e.response?.statusCode;
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.connectionError:
        return const PhoneMfaFailure(PhoneMfaFailureKind.network);
      default:
        break;
    }
    final error = e.response?.data is Map ? (e.response!.data as Map)['error'] : null;
    final mapped = failureKindFromCode(error is String ? error : null, statusCode: status);
    return PhoneMfaFailure(mapped, statusCode: status);
  }

  static PhoneMfaFailureKind failureKindFromCode(String? code, {int? statusCode}) {
    switch (code) {
      case 'invalid_phone_number':
        return PhoneMfaFailureKind.invalidPhoneNumber;
      case 'phone_country_not_allowed':
        return PhoneMfaFailureKind.countryNotAllowed;
      case 'reauth_required':
        return PhoneMfaFailureKind.reauthRequired;
      case 'phone_not_verified':
        return PhoneMfaFailureKind.phoneNotVerified;
      case 'invalid_code':
        return PhoneMfaFailureKind.invalidCode;
      case 'invalid_or_expired_challenge':
        return PhoneMfaFailureKind.invalidOrExpiredChallenge;
      case 'challenge_locked':
        return PhoneMfaFailureKind.challengeLocked;
      case 'too_many_attempts':
        return PhoneMfaFailureKind.tooManyAttempts;
      case 'sms_cooldown_active':
        return PhoneMfaFailureKind.cooldownActive;
      case 'sms_daily_limit_reached':
        return PhoneMfaFailureKind.dailyLimitReached;
      case 'sms_global_limit_reached':
        return PhoneMfaFailureKind.globalLimitReached;
      case 'sms_temporarily_unavailable':
        return PhoneMfaFailureKind.smsTemporarilyUnavailable;
      case 'sms_disabled':
        return PhoneMfaFailureKind.smsDisabled;
      case 'sms_delivery_failed':
        return PhoneMfaFailureKind.smsDeliveryFailed;
      case 'mfa_sms_unavailable':
        return PhoneMfaFailureKind.mfaSmsUnavailable;
      case 'unauthorized':
      case 'session_revoked':
        return PhoneMfaFailureKind.unauthorized;
    }
    if (statusCode == 429) return PhoneMfaFailureKind.rateLimited;
    return PhoneMfaFailureKind.unknown;
  }
}
