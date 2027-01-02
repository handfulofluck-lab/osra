import 'package:dio/dio.dart';

import 'client.dart';
import 'models.dart';

/// #1305 item 13 / ADR-0052: the parent's phone number and text-message codes, from `GET /v1/auth/mfa/status`.
/// The server never sends the raw number; [maskedPhone] is the ending only (for example `***23`).
class PhoneMfaStatus {
  final bool mfaEnabled;
  final bool totpEnabled;
  final bool smsEnabled;
  final bool phoneVerified;
  final String? maskedPhone;
  /// #1645: active OTP delivery channel (`'whatsapp'` | `'sms'`), defaulting to `'sms'` to match the server default.
  final String otpChannel;

  const PhoneMfaStatus({
    this.mfaEnabled = false,
    this.totpEnabled = false,
    this.smsEnabled = false,
    this.phoneVerified = false,
    this.maskedPhone,
    this.otpChannel = 'sms',
  });

  bool get isWhatsApp => otpChannel == 'whatsapp';

  factory PhoneMfaStatus.fromJson(Map<String, dynamic> json) => PhoneMfaStatus(
        mfaEnabled: json['mfaEnabled'] == true,
        totpEnabled: json['totpEnabled'] == true,
        smsEnabled: json['mfaSmsEnabled'] == true,
        phoneVerified: json['phoneVerified'] == true,
        maskedPhone: json['maskedPhone'] is String ? json['maskedPhone'] as String : null,
        otpChannel: json['otpChannel'] == 'whatsapp' ? 'whatsapp' : 'sms',
      );
}

/// A sent code waiting for the parent: `POST /phone/start` or a login that answered `mfa_sms_required`.
class PhoneChallenge {
  final String challengeId;
  final String? maskedPhone;
  final DateTime? expiresAt;
  final String channel;
  final int resendAfterSeconds;

  const PhoneChallenge({
    required this.challengeId,
    this.maskedPhone,
    this.expiresAt,
    this.channel = 'sms',
    this.resendAfterSeconds = 60,
  });

  bool get isWhatsApp => channel == 'whatsapp';

  static PhoneChallenge? fromJson(Map<dynamic, dynamic> json) {
    final id = json['challengeId'];
    if (id is! String || id.isEmpty) return null;
    final masked = json['maskedPhone'];
    final expires = json['expiresAt'];
    final channel = json['channel'] == 'whatsapp' ? 'whatsapp' : 'sms';
    final resendRaw = json['resendAfterSeconds'];
    final resend = resendRaw is int && resendRaw >= 0
        ? resendRaw
        : (resendRaw is num && resendRaw >= 0 ? resendRaw.toInt() : 60);
    return PhoneChallenge(
      challengeId: id,
      maskedPhone: masked is String ? masked : null,
      expiresAt: expires is String ? DateTime.tryParse(expires) : null,
      channel: channel,
      resendAfterSeconds: resend,
    );
  }
}

/// What `POST /mfa/change-code` reports: where the code for a new authenticator or new recovery codes went (#894).
class ChangeCodeSent {
  final String? maskedPhone;
  final String channel;
  final int resendAfterSeconds;
  const ChangeCodeSent({this.maskedPhone, this.channel = 'sms', this.resendAfterSeconds = 60});

  bool get isWhatsApp => channel == 'whatsapp';
}

/// What `POST /phone/confirm` reports. When [sessionsRevoked] is true (a changed number), every session ended,
/// this one included, and the app signs the parent out.
class PhoneConfirmResult {
  final String? maskedPhone;
  final bool sessionsRevoked;
  const PhoneConfirmResult({this.maskedPhone, this.sessionsRevoked = false});
}

/// What `POST /mfa/sms/enable` reports. Turning codes on ends every session; [recoveryCodes] is set only when
/// the account did not already hold a live batch, and it is the only time those codes exist in plain text.
class SmsEnableResult {
  final RecoveryCodeBatch recoveryCodes;
  const SmsEnableResult(this.recoveryCodes);
}

/// A failure from the phone/SMS routes. [code] is the API's own error code (`invalid_phone_number`,
/// `sms_cooldown_active`, …) or `network` / `request_failed`; screens map it to a sentence and never show it.
class PhoneMfaFailure implements Exception {
  final String code;
  final int? statusCode;
  final String? channel;
  const PhoneMfaFailure(this.code, {this.statusCode, this.channel});

  @override
  String toString() => 'PhoneMfaFailure($code, status: $statusCode)';
}

/// Thin client over the ADR-0052 routes merged in #1323.
class PhoneMfaApi {
  PhoneMfaApi(this._client);

  final ApiClient _client;

  Future<PhoneMfaStatus> status() async {
    try {
      final res = await _client.raw.get('/v1/auth/mfa/status');
      final data = res.data;
      if (data is Map) return PhoneMfaStatus.fromJson(Map<String, dynamic>.from(data));
      throw const PhoneMfaFailure('request_failed');
    } on DioException catch (e) {
      throw failureOf(e);
    }
  }

  /// Sends a code to [phoneNumber]. Changing a verified number needs the proof (`password`, or the current
  /// authenticator `code` when one is set up); the first number does not.
  Future<PhoneChallenge> startPhone(String phoneNumber, {String? password, String? code}) async {
    final data = await _post('/v1/auth/phone/start', {
      'phoneNumber': phoneNumber,
      if (password != null && password.isNotEmpty) 'password': password,
      if (code != null && code.isNotEmpty) 'code': code,
    });
    final challenge = PhoneChallenge.fromJson(data);
    if (challenge == null) throw const PhoneMfaFailure('request_failed');
    return challenge;
  }

  Future<PhoneConfirmResult> confirmPhone(String challengeId, String code) async {
    final data = await _post('/v1/auth/phone/confirm', {'challengeId': challengeId, 'code': code});
    if (data['phoneVerified'] != true) throw const PhoneMfaFailure('request_failed');
    return PhoneConfirmResult(
      maskedPhone: data['maskedPhone'] is String ? data['maskedPhone'] as String : null,
      sessionsRevoked: data['sessionsRevoked'] == true,
    );
  }

  /// Sends the code that a new authenticator and new recovery codes ask for when the account has no authenticator.
  Future<ChangeCodeSent> sendChangeCode(String password) async {
    final data = await _post('/v1/auth/mfa/change-code', {'password': password});
    final resend = data['resendAfterSeconds'];
    return ChangeCodeSent(
      maskedPhone: data['maskedPhone'] is String ? data['maskedPhone'] as String : null,
      channel: data['channel'] == 'whatsapp' ? 'whatsapp' : 'sms',
      resendAfterSeconds: resend is int && resend >= 0 ? resend : 60,
    );
  }

  Future<SmsEnableResult> enableSms({String? password, String? code}) async {
    final data = await _post('/v1/auth/mfa/sms/enable', {
      if (password != null && password.isNotEmpty) 'password': password,
      if (code != null && code.isNotEmpty) 'code': code,
    });
    if (data['mfaSmsEnabled'] != true) throw const PhoneMfaFailure('request_failed');
    return SmsEnableResult(RecoveryCodeBatch.fromJson(data));
  }

  Future<void> disableSms({String? password, String? code}) async {
    await _post('/v1/auth/mfa/sms/disable', {
      if (password != null && password.isNotEmpty) 'password': password,
      if (code != null && code.isNotEmpty) 'code': code,
    });
  }

  Future<Map<String, dynamic>> _post(String path, Map<String, dynamic> body) async {
    try {
      final res = await _client.raw.post(path, data: body);
      final data = res.data;
      if (data is Map) return Map<String, dynamic>.from(data);
      throw const PhoneMfaFailure('request_failed');
    } on DioException catch (e) {
      throw failureOf(e);
    }
  }

  /// The API's error code, or `network` when the request never reached it.
  static PhoneMfaFailure failureOf(DioException e) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.connectionError:
        return const PhoneMfaFailure('network');
      default:
        break;
    }
    final status = e.response?.statusCode;
    final data = e.response?.data;
    final error = data is Map ? data['error'] : null;
    final channel = data is Map && (data['channel'] == 'whatsapp' || data['channel'] == 'sms')
        ? data['channel'] as String
        : null;
    if (error is String && error.isNotEmpty) {
      return PhoneMfaFailure(error, statusCode: status, channel: channel);
    }
    if (status == 400) return PhoneMfaFailure('invalid_phone_number', statusCode: status, channel: channel);
    if (status == 429) return PhoneMfaFailure('too_many_attempts', statusCode: status, channel: channel);
    return PhoneMfaFailure('request_failed', statusCode: status, channel: channel);
  }
}
