import 'dart:io' show HttpDate;

import 'package:dio/dio.dart';

import 'package:familyshield_parent/api/client.dart';
import 'package:familyshield_parent/api/session_token_store.dart';
import 'package:familyshield_parent/core/owner_presence.dart';

/// One HTTP request recorded by [FakeApiClient].
class RecordedRequest {
  final String method;
  final String path;
  final dynamic data;
  final Map<String, dynamic> query;
  final Map<String, dynamic> headers;

  RecordedRequest({
    required this.method,
    required this.path,
    this.data,
    Map<String, dynamic>? query,
    Map<String, dynamic>? headers,
  })  : query = query ?? const {},
        headers = headers ?? const {};

  /// Request body as a map (empty map for non-map bodies).
  Map<String, dynamic> get body =>
      data is Map ? Map<String, dynamic>.from(data as Map) : const {};
}

/// Non-2xx canned response a route can return.
class FakeHttpError {
  final int status;
  final Object? body;
  const FakeHttpError(this.status, [this.body = const {'error': 'boom'}]);
}

/// A transport failure (no response), for the "cannot reach the server" paths.
class FakeNetworkError {
  const FakeNetworkError();
}

/// An answer with a `Date` header, for what is judged by the server's clock.
class FakeDated {
  final Object? body;
  final DateTime date;
  const FakeDated(this.body, this.date);
}

/// The phone's own unlock window was closed or is missing, so the app held the request back (#742).
class FakeNotConfirmed {
  final OwnerPresence result;
  const FakeNotConfirmed(this.result);
}

/// A response that arrives when the row says so, for "still loading" rows. Complete [result] before
/// the row ends, so no request is left in flight when the tree is disposed (#469 review).
class FakeDeferred {
  final Future<Object?> result;
  const FakeDeferred(this.result);
}

/// Handler for one fake route; return the JSON body or a [FakeHttpError].
typedef FakeRoute = Object? Function(RecordedRequest request);

/// Network-free [ApiClient]: the Dio interceptor short-circuits every request
/// against a route table keyed `'METHOD /path'` and records it in [requests].
class FakeApiClient extends ApiClient {
  FakeApiClient(Map<String, FakeRoute> routes, {SessionTokenStore? tokenStore})
      : _routes = Map.of(routes),
        super(sessionTokenStore: tokenStore);

  final Map<String, FakeRoute> _routes;
  final List<RecordedRequest> requests = [];

  /// Whether somebody wrote an answer for this request; without one it fails as `no_fake_route`.
  bool hasRoute(String method, String path) => _routes.containsKey('$method $path');

  late final Dio _dio = _buildDio();

  Dio _buildDio() {
    final dio = Dio(BaseOptions(baseUrl: 'http://testserver'));
    dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
      final record = RecordedRequest(
        method: options.method,
        path: options.path,
        data: options.data,
        query: Map<String, dynamic>.from(options.queryParameters),
        headers: Map<String, dynamic>.from(options.headers),
      );
      requests.add(record);
      final route = _routes['${options.method} ${options.path}'];
      if (route == null) {
        handler.reject(DioException(
          requestOptions: options,
          response: Response(
              requestOptions: options,
              statusCode: 404,
              data: {'error': 'no_fake_route'}),
          type: DioExceptionType.badResponse,
        ));
        return;
      }
      final result = route(record);
      if (result is FakeDeferred) {
        result.result.then((data) {
          // A deferred FakeHttpError answers late as the same error (osra-security#106 delayed-failure test).
          if (data is FakeHttpError) {
            handler.reject(DioException(
              requestOptions: options,
              response: Response(requestOptions: options, statusCode: data.status, data: data.body),
              type: DioExceptionType.badResponse,
            ));
          } else {
            handler.resolve(Response(requestOptions: options, data: data));
          }
        });
        return;
      }
      if (result is FakeHttpError) {
        handler.reject(DioException(
          requestOptions: options,
          response: Response(
              requestOptions: options,
              statusCode: result.status,
              data: result.body),
          type: DioExceptionType.badResponse,
        ));
      } else if (result is FakeNotConfirmed) {
        handler.reject(DioException(
          requestOptions: options,
          type: DioExceptionType.cancel,
          error: OwnerPresenceRequired(result.result),
        ));
      } else if (result is FakeNetworkError) {
        handler.reject(DioException(
          requestOptions: options,
          type: DioExceptionType.connectionError,
          error: 'connection refused',
          message: 'The connection errored: Connection refused',
        ));
      } else if (result is FakeDated) {
        handler.resolve(Response(
          requestOptions: options,
          data: result.body,
          headers: Headers.fromMap({'date': [HttpDate.format(result.date)]}),
        ));
      } else {
        handler.resolve(Response(requestOptions: options, data: result));
      }
    }));
    return dio;
  }

  @override
  Dio get raw => _dio;

  /// Recorded requests matching [method] + [path], in call order.
  List<RecordedRequest> calls(String method, String path) => [
        for (final r in requests)
          if (r.method == method && r.path == path) r
      ];
}

/// Canned GET /v1/family/me with two children: Alex's device is online at 55%
/// battery (lastSeen now); Sam's device is at 0% with a stale lastSeen (2h by
/// default) while the server still calls it `online` — the shape of issue #601,
/// where the app's own 15-minute window disagreed with the API.
/// #643 review: a child with an iPhone **and** an Android tablet. The picker and the Android payment
/// sentence still apply to the tablet, and the iPhone sentence applies to the phone — both, not either.
/// Written out rather than derived, so the two platforms cannot be a copy-paste accident.
Map<String, dynamic> familyMeMixedDevices() {
  final base = familyMeTwoChildren();
  final now = DateTime.now().toUtc();
  Map<String, dynamic> device(String id, String platform, String model) => {
        'id': id,
        'childId': 'child-1',
        'platform': platform,
        'model': model,
        'osVersion': '14',
        'status': 'online',
        'batteryPct': 55,
        'lastSeen': now.toIso8601String(),
      };
  final rest = (base['devices'] as List)
      .cast<Map<String, dynamic>>()
      .where((d) => d['childId'] != 'child-1')
      .toList();
  return {
    ...base,
    'devices': [
      device('dev-1', 'ios', 'iPhone 13'),
      device('dev-3', 'android', 'Galaxy Tab'),
      ...rest,
    ],
  };
}

Map<String, dynamic> familyMeTwoChildren({
  String alexName = 'Alex',
  String alexModel = 'Pixel 7a',
  // #643: an iOS child never reports an app list, so a screen that offers the Android picker is a dead end.
  String alexPlatform = 'android',
  Duration samLastSeen = const Duration(hours: 2),
  // #442: what Alex's phone says about its app list and screen time; null is a phone that never said.
  bool? alexAppInfoShared,
}) {
  final now = DateTime.now().toUtc();
  return {
    'family': {
      'id': 'fam-1',
      'name': 'QA Family',
      'region': 'US',
      'createdAt': now.toIso8601String()
    },
    'parent': {
      'id': 'par-1',
      'familyId': 'fam-1',
      'email': 'qa@osratech.com',
      'displayName': 'QA Parent',
      'role': 'owner',
      'mfaEnabled': false,
    },
    'children': [
      {
        'id': 'child-1',
        'familyId': 'fam-1',
        'displayName': alexName,
        'birthDate': '2013-06-15',
        'screenTimeTodayMinutes': 45
      },
      {
        'id': 'child-2',
        'familyId': 'fam-1',
        'displayName': 'Sam',
        'birthDate': '2016-06-15',
        'screenTimeTodayMinutes': 10
      },
    ],
    'devices': [
      {
        'id': 'dev-1',
        'childId': 'child-1',
        'platform': alexPlatform,
        'model': alexModel,
        if (alexAppInfoShared != null) 'appInfoShared': alexAppInfoShared,
        'osVersion': '14',
        'status': 'online',
        'batteryPct': 55,
        'lastSeen': now.toIso8601String(),
      },
      {
        'id': 'dev-2',
        'childId': 'child-2',
        'platform': 'android',
        'model': 'Galaxy A14',
        'osVersion': '13',
        'status': 'online',
        'batteryPct': 0,
        'lastSeen': now.subtract(samLastSeen).toIso8601String(),
      },
    ],
  };
}

/// What the server answers to a rules save: [rules] with the fields of [change], where screen time and the web filter
/// are taken field by field, and the next version.
Map<String, dynamic> savedRules(Map<String, dynamic> rules, Map<String, dynamic> change) => {
      ...rules,
      ...change,
      for (final part in ['screenTime', 'webFilter'])
        if (rules[part] is Map && change[part] is Map) part: {...rules[part] as Map, ...change[part] as Map},
      'rulesVersion': (rules['rulesVersion'] as int? ?? 0) + 1,
    }..remove('expectedRulesVersion');

/// Canned GET /v1/rules/:childId (daily limit 120, SafeSearch on, one app rule).
/// [blockedCategories] overrides the web-filter categories (default is the
/// partial single-category fixture); [socialMonitoring] and [contactAllowlist]
/// feed the Feature #2 sections (both default to absent/empty).
Map<String, dynamic> ruleSetPayload(
  String childId, {
  List<String>? blockedCategories,
  Map<String, bool>? socialMonitoring,
  List<String>? contactAllowlist,
  List<String>? alwaysAllowedApps,
  Map<String, dynamic>? webFilter,
}) =>
    {
      'id': 'rules-$childId',
      'childId': childId,
      'rulesVersion': 1,
      'screenTime': {
        'dailyLimitMinutes': 120,
        'weekendLimitMinutes': 240,
        'bedtimeStart': '21:00',
        'bedtimeEnd': '07:00',
        'schoolHours': {
          'start': '08:00',
          'end': '15:00',
          'days': [1, 2, 3, 4, 5],
        },
      },
      'webFilter': webFilter ??
          {
            'blockedCategories': blockedCategories ?? ['pornography'],
            'allowedDomains': ['khanacademy.org'],
            'blockedDomains': <String>[],
            'safeSearchEnforced': true,
            'youtubeRestrictedMode': 'strict',
          },
      'appRules': [
        {
          'packageId': 'com.example.game',
          'appName': 'Game',
          'action': 'time_limit',
          'dailyLimitMinutes': 60
        },
      ],
      'routines': [
        {
          'id': 'r1',
          'name': 'Homework',
          'startTime': '17:00',
          'endTime': '19:00',
          'days': [1, 2, 3],
          'blockedApps': ['com.example.game'],
          'allowedApps': <String>[],
        },
      ],
      if (socialMonitoring != null) 'socialMonitoring': socialMonitoring,
      if (contactAllowlist != null) 'contactAllowlist': contactAllowlist,
      if (alwaysAllowedApps != null) 'alwaysAllowedApps': alwaysAllowedApps,
    };

/// One ConsentRecord JSON object (`GET /v1/family/children/:id/consent`).
/// [grantedAt] defaults to a fixed instant so date assertions do not drift
/// with the clock; tests that care about expiry pass their own values.
Map<String, dynamic> consentRecordJson({
  String id = 'consent-1',
  String childId = 'child-1',
  String method = 'sms_plus',
  String jurisdiction = 'US',
  DateTime? grantedAt,
  DateTime? expiresAt,
  DateTime? revokedAt,
  bool thirdPartySharing = false,
}) =>
    {
      'id': id,
      'childId': childId,
      'parentId': 'par-1',
      'method': method,
      'jurisdiction': jurisdiction,
      'grantedAt': (grantedAt ?? DateTime.utc(2026, 9, 1)).toIso8601String(),
      'expiresAt': expiresAt?.toUtc().toIso8601String(),
      'revokedAt': revokedAt?.toUtc().toIso8601String(),
      'thirdPartySharing': thirdPartySharing,
    };

/// `GET /v1/family/children/:id/consent` body: [active] plus the raw history.
/// An active status echoes the newest record in `consent`, exactly as the API
/// does; a revoked one leaves `consent` absent and only `records` carries the
/// truth.
Map<String, dynamic> consentStatusPayload({
  bool active = true,
  String? reason,
  String jurisdiction = 'US',
  List<Map<String, dynamic>> records = const [],
}) =>
    {
      'active': active,
      if (reason != null) 'reason': reason,
      'jurisdiction': jurisdiction,
      if (active && records.isNotEmpty) 'consent': records.first,
      'records': records,
    };

/// One installed-app JSON object (`GET /v1/devices/:id/apps`, roadmap 3.4).
Map<String, dynamic> installedAppJson(
  String packageId,
  String label, {
  bool isSystem = false,
  String? iconUrl,
}) =>
    {
      'packageId': packageId,
      'label': label,
      'isSystem': isSystem,
      if (iconUrl != null) 'iconUrl': iconUrl,
    };

/// The default inventory used by the Rules-editor picker tests: one app that
/// already has a rule (`com.example.game`), two free user apps, and a system
/// app that the picker hides until "Show system apps" is on.
List<Map<String, dynamic>> defaultInstalledApps() => [
      installedAppJson('com.example.game', 'Game'),
      installedAppJson('com.example.video', 'Video'),
      installedAppJson('org.example.reader', 'Reader'),
      installedAppJson('com.android.settings', 'Settings', isSystem: true),
    ];

/// A `GET /v1/devices/:id/apps` response body.
Map<String, dynamic> installedAppsPayload({
  List<Map<String, dynamic>>? apps,
  bool truncated = false,
  String? reportedAt = '2026-10-19T08:30:00.000Z',
}) {
  final list = apps ?? defaultInstalledApps();
  return {
    'deviceId': 'dev-1',
    'version': 1,
    'reportedAt': reportedAt,
    'count': list.length,
    'truncated': truncated,
    'apps': list,
  };
}

/// One alert JSON object.
Map<String, dynamic> alertJson(String id, String severity, String category,
        String title, DateTime at) =>
    {
      'id': id,
      'childId': 'child-1',
      'deviceId': 'dev-1',
      'severity': severity,
      'category': category,
      'title': title,
      'body': '$title body',
      'metadata': <String, dynamic>{},
      'createdAt': at.toUtc().toIso8601String(),
      'acknowledged': false,
    };

/// One durable device command JSON object (`GET /v1/devices/:id/commands/history`).
/// [status] is pending / delivered / acked / failed / expired.
Map<String, dynamic> commandJson(
  String id,
  String type,
  String status,
  DateTime createdAt, {
  String deviceId = 'dev-1',
  DateTime? deliveredAt,
  DateTime? ackedAt,
  int attempts = 1,
  Map<String, dynamic>? result,
}) =>
    {
      'id': id,
      'deviceId': deviceId,
      'type': type,
      'payload': <String, dynamic>{},
      'status': status,
      'requestedBy': 'par-1',
      'attempts': attempts,
      'createdAt': createdAt.toUtc().toIso8601String(),
      'expiresAt':
          createdAt.add(const Duration(hours: 1)).toUtc().toIso8601String(),
      if (deliveredAt != null)
        'deliveredAt': deliveredAt.toUtc().toIso8601String(),
      if (ackedAt != null) 'ackedAt': ackedAt.toUtc().toIso8601String(),
      if (result != null) 'result': result,
    };

/// Default alert feed: one critical + one warning today, one info yesterday.
/// Deltas chosen so the day split survives midnight runs (time-bomb fix).
/// Categories are the ones `InternalAlertSchema` accepts
/// (`services/api/src/routes/alerts.ts`); `web_filter`/`screen_time` are not
/// among them (#344 review).
List<Map<String, dynamic>> defaultAlerts() {
  final now = DateTime.now();
  return [
    alertJson('a3', 'critical', 'sos', 'SOS pressed',
        now.subtract(const Duration(minutes: 30))),
    alertJson('a2', 'warning', 'web_threat', 'Blocked site visited',
        now.subtract(const Duration(minutes: 10))),
    alertJson('a1', 'info', 'screen_time_exceeded', 'Daily limit reached',
        now.subtract(const Duration(days: 1, hours: 2))),
  ];
}

/// Full route table for the two-child fixture. Covers auth, family, rules,
/// location, alerts (feed + ack=false count + acks), device commands, pairing
/// and child creation. Login succeeds with password 'good-password'.
Map<String, FakeRoute> standardRoutes({
  Map<String, dynamic>? familyMe,
  List<Map<String, dynamic>>? alerts,
  int unacked = 3,
  List<String>? blockedCategories,
}) {
  final alertItems = alerts ?? defaultAlerts();
  return {
    'POST /v1/auth/login': (req) => req.body['password'] == 'good-password'
        ? {'token': 'jwt-token'}
        : const FakeHttpError(401, {'error': 'invalid_credentials'}),
    'POST /v1/auth/register': (_) => {'token': 'jwt-token'},
    'GET /v1/family/me': (_) => familyMe ?? familyMeTwoChildren(),
    'POST /v1/family/children': (req) => {'child': req.body, 'id': 'child-new'},
    'GET /v1/rules/child-1': (_) =>
        ruleSetPayload('child-1', blockedCategories: blockedCategories),
    'GET /v1/rules/child-2': (_) =>
        ruleSetPayload('child-2', blockedCategories: blockedCategories),
    // The server answers a save with the rules it holds then.
    'PUT /v1/rules/child-1': (req) => {...ruleSetPayload('child-1'), ...req.body},
    'PUT /v1/rules/child-2': (req) => {...ruleSetPayload('child-2'), ...req.body},
    'PATCH /v1/rules/child-1': (req) => savedRules(ruleSetPayload('child-1'), req.body),
    'PATCH /v1/rules/child-2': (req) => savedRules(ruleSetPayload('child-2'), req.body),
    // Roadmap 3.4: the Rules-editor app picker reads the child's device inventories.
    'GET /v1/devices/dev-1/apps': (_) => installedAppsPayload(),
    'GET /v1/devices/dev-2/apps': (_) => installedAppsPayload(
        apps: [installedAppJson('com.example.game', 'Game')]),
    'GET /v1/location/child-1/latest': (_) => {'latest': null},
    'GET /v1/location/child-2/latest': (_) => {'latest': null},
    'GET /v1/alerts': (req) => req.query['ack'] == 'false'
        ? {
            'items': <dynamic>[],
            'meta': {'total': unacked, 'page': 1, 'limit': 1},
          }
        : {
            'items': alertItems,
            'total': alertItems.length,
            'page': 1,
            'limit': 20
          },
    'POST /v1/alerts/a1/ack': (_) => {'ok': true},
    'POST /v1/alerts/a2/ack': (_) => {'ok': true},
    'POST /v1/alerts/a3/ack': (_) => {'ok': true},
    'POST /v1/devices/dev-1/command': (_) => {'ok': true},
    'POST /v1/devices/dev-2/command': (_) => {'ok': true},
    // ADR-0031: no family reset request needs a witness unless a test says so.
    'GET /v1/auth/mfa/reset/pending': (_) => {'requests': <dynamic>[]},
    // Plan 3.6: device cards read the durable queue; default to no commands.
    'GET /v1/devices/dev-1/commands/history': (_) => {'items': <dynamic>[]},
    'GET /v1/devices/dev-2/commands/history': (_) => {'items': <dynamic>[]},
    // Plan 3.7: an active consent record for both fixture children.
    'GET /v1/family/children/child-1/consent': (_) =>
        consentStatusPayload(records: [consentRecordJson()]),
    'GET /v1/family/children/child-2/consent': (_) => consentStatusPayload(
        records: [consentRecordJson(id: 'consent-2', childId: 'child-2')]),
    'POST /v1/family/children/child-1/consent/revoke': (_) => {
          'revoked': true,
          'childId': 'child-1',
          'count': 1,
          'devicesNotified': 1,
          'revokedAt': DateTime.now().toUtc().toIso8601String(),
        },
    'POST /v1/family/children/child-2/consent/revoke': (_) => {
          'revoked': true,
          'childId': 'child-2',
          'count': 1,
          'devicesNotified': 0,
          'revokedAt': DateTime.now().toUtc().toIso8601String(),
        },
    'POST /v1/devices/pair': (_) => {
          'code': '482916',
          'expiresAt': DateTime.now()
              .toUtc()
              .add(const Duration(minutes: 10))
              .toIso8601String(),
        },
    // Feature #2/#24 + #6: default to empty feeds so the child-detail Social
    // tab renders its empty states instead of error text.
    'GET /v1/social/events': (_) => {
          'items': <dynamic>[],
          'meta': {'total': 0},
        },
    'GET /v1/reports/activity': (_) => {
          'items': <dynamic>[],
          'meta': {'total': 0},
        },
  };
}
