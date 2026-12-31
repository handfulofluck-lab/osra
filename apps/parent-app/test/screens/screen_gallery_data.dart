import '../fake_api_client.dart';
import '../social_app_fixtures.dart';

/// One made-up family for the screen pictures. Nobody in it is real: the addresses end in `example.com`,
/// the phone numbers are masked, and every message, search and place was written for this file.
///
/// Times are relative to [now] so "10 minutes ago" stays true whenever the pictures are made.
class GalleryFamily {
  GalleryFamily(this.now);

  final DateTime now;

  String at(Duration ago) => now.subtract(ago).toUtc().toIso8601String();
  String ahead(Duration d) => now.add(d).toUtc().toIso8601String();

  String _day(int daysAgo) {
    final d = DateTime(now.year, now.month, now.day - daysAgo);
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  Map<String, dynamic> parent({String role = 'owner', bool mfa = false, bool verified = true}) => {
        'id': 'par-1',
        'familyId': 'fam-1',
        'email': 'parent@example.com',
        'displayName': 'Nadia Rahman',
        'role': role,
        'mfaEnabled': mfa,
        'emailVerified': verified,
        'emailVerificationRequired': !verified,
        'permissions': ['alerts', 'location', 'social', 'rules', 'reports'],
      };

  Map<String, dynamic> get family => {
        'id': 'fam-1',
        'name': 'Rahman family',
        'region': 'AE',
        'createdAt': at(const Duration(days: 90)),
        'timezone': 'Asia/Dubai',
        'timezoneSource': 'parent',
        'utcOffsetMinutes': now.timeZoneOffset.inMinutes,
      };

  static const _ready = {
    'lock_screen': 'ready',
    'pause_screen': 'ready',
    'app_blocking': 'ready',
    'screen_time': 'ready',
    'web_filter': 'ready',
    'pause_internet': 'ready',
    'location': 'ready',
    'uninstall_guard': 'ready',
    'notification_scan': 'ready',
    'call_sms_log': 'ready',
  };

  static const _grants = {
    'accessibility': 'granted',
    'usage_access': 'granted',
    'overlay': 'granted',
    'device_admin': 'granted',
    'web_filter': 'granted',
    'private_dns': 'granted',
    'notification_listener': 'granted',
    'location': 'granted',
    'battery': 'granted',
  };

  /// Maya's phone works fully. It is the "everything is fine" phone.
  Map<String, dynamic> get mayaPhone => {
        'id': 'dev-1',
        'childId': 'child-1',
        'platform': 'android',
        'model': 'Galaxy A54',
        'osVersion': '15',
        'status': 'online',
        'batteryPct': 64,
        'lastSeen': at(const Duration(minutes: 1)),
        'setupCompletedAt': at(const Duration(days: 60)),
        'clientApp': 'child-android',
        'clientVersion': '1.8.0',
        'clientBuild': 412,
        'clientFlavour': 'full',
        'capabilities': {
          'client': {'app': 'child-android', 'flavour': 'full'},
          'grants': _grants,
        },
        'setup': {
          'reportedAt': at(const Duration(minutes: 2)),
          'stale': false,
          'features': _ready,
          'missing': <String>[],
          'profiles': {'others': 0, 'kinds': <String>[]},
        },
      };

  /// Maya's computer, whose clock was changed. Two long names, so a text that is cut shows.
  Map<String, dynamic> mayaComputer({bool kept = false}) => {
        'id': 'dev-1',
        'childId': 'child-1',
        'platform': 'windows',
        'model': 'Home laptop',
        'osVersion': 'Microsoft Windows NT 10.0.26200.0',
        'status': 'online',
        'lastSeen': at(const Duration(minutes: 1)),
        'setupCompletedAt': at(const Duration(days: 60)),
        'clientApp': 'child-windows',
        'timeZoneQuestion': {
          'asked': 'Asia/Ho_Chi_Minh',
          'now': 'Asia/Ho_Chi_Minh',
          'follows': 'America/Argentina/Buenos_Aires',
          'nowOffset': 420,
          'followsOffset': -180,
          if (kept) 'kept': true,
        },
      };

  Map<String, dynamic> get childRemovedAlert => {
        ...alert('al-child-removed', 'warning', 'child_deleted', const Duration(hours: 1), title: 'Child removed', metadata: {
          'bodyKey': 'alertBodyChildDeletedNoName',
          'bodyParams': {'who': 'Nadia'},
        }),
        'childId': null,
        'deviceId': null,
      };

  /// #2325: the phone reported an arrival later, once today and once another day.
  Map<String, dynamic> lateArrival(Duration ago) => alert('al-late-arrival', 'info', 'geofence', const Duration(minutes: 20), metadata: {
        'bodyKey': 'alertBodyGeofenceEnter',
        'bodyParams': {'label': 'School'},
        'crossedAt': at(ago),
      });

  Map<String, dynamic> get afterRestoreAlert => {
        ...alert('al-after-restore', 'warning', 'after_restore', const Duration(hours: 1), metadata: {
          'bodyKey': 'alertBodyAfterRestoreCheckSettings',
          'bodyParams': {
            'from': at(const Duration(hours: 14)),
            'to': at(const Duration(hours: 3)),
            'timeZone': 'Asia/Dubai',
            'notifications': true,
            'datesOfBirth': true,
          },
        }),
        'childId': null,
        'deviceId': null,
      };

  /// The server knows a kind of alert that this app has no text for.
  Map<String, dynamic> get newerAlert => alert('al-newer', 'warning', 'child_deleted', const Duration(hours: 1),
      body: "Maya's profile was moved to another family (a made-up text). Ask the other parent about it.",
      metadata: {'bodyKey': 'alertBodyFromALaterVersion'});

  Map<String, dynamic> get computerZoneAlert =>
      alert('al-computer-zone', 'warning', 'tamper', const Duration(minutes: 4), metadata: {
        'type': 'computer_zone_changed',
        'bodyKey': 'alertBodyComputerZone',
        'bodyParams': {
          'newZone': 'Asia/Ho_Chi_Minh',
          'oldZone': 'America/Argentina/Buenos_Aires',
          'newOffset': 420,
          'oldOffset': -180,
        },
      });

  /// Omar's tablet needs attention: two steps are missing, it has a second user, an update waits.
  Map<String, dynamic> get omarTablet => {
        'id': 'dev-2',
        'childId': 'child-2',
        'platform': 'android',
        'model': 'Redmi Pad SE',
        'displayName': 'Living room tablet',
        'osVersion': '14',
        'status': 'offline',
        'batteryPct': 9,
        'lastSeen': at(const Duration(hours: 3)),
        'setupCompletedAt': at(const Duration(days: 20)),
        'clientApp': 'child-android',
        'clientVersion': '1.7.2',
        'clientBuild': 398,
        'clientFlavour': 'play',
        'capabilities': {
          'client': {'app': 'child-android', 'flavour': 'play'},
          'grants': {..._grants, 'accessibility': 'missing', 'battery': 'missing'},
        },
        'setup': {
          'reportedAt': at(const Duration(hours: 3)),
          'stale': false,
          'features': {
            ..._ready,
            'app_blocking': 'degraded',
            'screen_time': 'degraded',
            'location': 'unavailable',
            'call_sms_log': 'not_supported',
          },
          'missing': ['accessibility', 'battery'],
          'profiles': {
            'others': 2,
            'kinds': ['clone', 'work'],
          },
          'pendingUpdate': {
            'currentBuild': 398,
            'readyBuild': 412,
            'detectedAt': at(const Duration(hours: 5)),
          },
        },
      };

  /// Omar's iPhone, for the sentences that only an iPhone gets.
  Map<String, dynamic> get omarIphone => {
        'id': 'dev-3',
        'childId': 'child-2',
        'platform': 'ios',
        'model': 'iPhone 13',
        'osVersion': '18.2',
        'status': 'online',
        'batteryPct': 41,
        'lastSeen': at(const Duration(minutes: 4)),
        'setupCompletedAt': at(const Duration(days: 18)),
        'clientApp': 'child-ios',
        'clientVersion': '1.8.0',
        'clientBuild': 77,
        'setup': {
          'reportedAt': at(const Duration(minutes: 5)),
          'stale': false,
          'features': {
            'app_blocking': 'ready',
            'screen_time': 'ready',
            // What every iPhone says: one category only (#2288).
            'web_filter': 'degraded',
            'location': 'degraded',
          },
          'missing': <String>[],
          'webFilter': {'adultFilter': true, 'maxBlockedSites': 50, 'maxAllowedSites': 27},
          'groups': [
            {'id': 'g1', 'label': 'Games', 'apps': 4, 'categories': 1, 'sites': 0},
          ],
        },
      };

  List<Map<String, dynamic>> get children => [
        {
          'id': 'child-1',
          'familyId': 'fam-1',
          'displayName': 'Maya',
          'birthYear': now.year - 12,
          'birthDate': '${now.year - 12}-06-15',
          'screenTimeTodayMinutes': 85,
          'screenTimeUsageDay': _day(0),
          'rulesVersion': 7,
          'appliedRulesVersion': 7,
        },
        {
          'id': 'child-2',
          'familyId': 'fam-1',
          'displayName': 'Omar',
          'birthYear': now.year - 9,
          'birthDate': '${now.year - 9}-03-04',
          'screenTimeTodayMinutes': 130,
          'screenTimeUsageDay': _day(0),
          'rulesVersion': 5,
          'appliedRulesVersion': 4,
        },
      ];

  Map<String, dynamic> me({
    List<Map<String, dynamic>>? children,
    List<Map<String, dynamic>>? devices,
    Map<String, dynamic>? parent,
  }) =>
      {
        'family': family,
        'parent': parent ?? this.parent(),
        'children': children ?? this.children,
        'devices': devices ?? [mayaPhone, omarTablet, omarIphone],
      };

  Map<String, dynamic> alert(
    String id,
    String severity,
    String category,
    Duration ago, {
    String child = 'child-1',
    String device = 'dev-1',
    String title = 'Alert',
    String body = 'Alert text from the phone',
    Map<String, dynamic> metadata = const {},
    bool acknowledged = false,
    Map<String, dynamic> extra = const {},
  }) =>
      {
        'id': id,
        'childId': child,
        'deviceId': device,
        'severity': severity,
        'category': category,
        'title': title,
        'body': body,
        'metadata': metadata,
        'createdAt': at(ago),
        'acknowledged': acknowledged,
        ...extra,
      };

  /// A parent withdrew consent for the child. Without a name it is "the family owner".
  Map<String, dynamic> consentWithdrawn(String? who) => alert('al-consent', 'critical', 'tamper', const Duration(minutes: 20), metadata: {
        'type': 'consent_withdrawn',
        'bodyKey': who == null ? 'alertBodyConsentWithdrawnNoName' : 'alertBodyConsentWithdrawn',
        'bodyParams': {if (who != null) 'who': who, 'childName': 'Maya'},
      });

  Map<String, dynamic> get sosAlert => alert('al-sos', 'critical', 'sos', const Duration(minutes: 6), metadata: {
        'bodyKey': 'alertBodySos',
        'lat': '25.2048',
        'lng': '55.2708',
        'accuracyM': '18',
        'takenAt': at(const Duration(minutes: 6)),
      });

  Map<String, dynamic> get socialAlert =>
      alert('al-social', 'critical', 'social_concern', const Duration(minutes: 20), metadata: {
        'app': 'whatsapp',
        'contact': 'Unknown number',
        'concernTypes': ['cyberbullying', 'grooming'],
        'primarySocialEventId': 'soc-1',
        'latestSourceEventId': 'soc-1',
        'socialMessageCount': 7,
        'flaggedCount': 2,
      });

  Map<String, dynamic> get searchAlert =>
      alert('al-search', 'critical', 'self_harm', const Duration(minutes: 35), metadata: {
        'bodyKey': 'alertBodySearchFlagged',
        'bodyParams': {'engine': 'google'},
      });

  Map<String, dynamic> get timeRequest => alert('al-time', 'warning', 'app_blocked', const Duration(minutes: 9),
      child: 'child-2',
      device: 'dev-2',
      metadata: {'requestType': 'time', 'reason': 'daily_limit', 'minutes': '30'},
      extra: {'timeRequestDay': _day(0)});

  Map<String, dynamic> get accessRequest => alert('al-access', 'warning', 'app_blocked', const Duration(minutes: 14),
      metadata: {'requestType': 'access', 'packageId': 'com.roblox.client', 'appName': 'Roblox'});

  Map<String, dynamic> get updateOverdue =>
      alert('al-update', 'warning', 'update_declined', const Duration(hours: 5), child: 'child-2', device: 'dev-2', metadata: {
        'bodyKey': 'alertBodyUpdateOverdue',
        'bodyParams': {'childName': 'Omar'},
      });

  /// #2517: a blocked app opened four times in one window (first try 18 min ago, latest 12 min ago).
  /// #2544: an app that was just installed. The gallery's rules block Roblox and not Snapchat.
  Map<String, dynamic> newApp({bool blocked = false}) => alert(
        'al-new-app',
        'info',
        'install_request',
        const Duration(minutes: 9),
        title: 'New app installed',
        metadata: {
          'packageId': blocked ? 'com.roblox.client' : 'com.snapchat.android',
          'appName': blocked ? 'Roblox' : 'Snapchat',
          'bodyKey': 'alertBodyAppInstalled',
          'bodyParams': {'app': blocked ? 'Roblox' : 'Snapchat'},
        },
      );

  Map<String, dynamic> get blockedAppGrouped => alert(
        'al-app-grouped',
        'info',
        'app_blocked',
        const Duration(minutes: 18),
        title: 'YouTube was blocked',
        body: 'Maya tried to open YouTube.',
        metadata: {
          'packageId': 'com.google.android.youtube',
          'appName': 'YouTube',
          'bodyKey': 'alertBodyAppBlocked',
          'latestAt': at(const Duration(minutes: 12)),
        },
        extra: {
          'attemptCount': 4,
          'lastActivityAt': at(const Duration(minutes: 12)),
          'updatedAt': at(const Duration(minutes: 5)),
        },
      );

  /// #2517: a blocked site opened four times in one window (first try 24 min ago, latest 15 min ago).
  Map<String, dynamic> get blockedSiteGrouped => alert(
        'al-web-grouped',
        'warning',
        'web_threat',
        const Duration(minutes: 24),
        title: 'Blocked site opened',
        body: 'Your child tried to open a blocked site.',
        metadata: {
          'domain': 'casino.example.com',
          'bodyKey': 'alertBodyWebThreat',
          'latestAt': at(const Duration(minutes: 15)),
        },
        extra: {
          'attemptCount': 4,
          'lastActivityAt': at(const Duration(minutes: 15)),
          'updatedAt': at(const Duration(minutes: 4)),
        },
      );

  /// #2519 (UI/UX 8182778483): a blocked site tried three times with a visible canonical site name.
  Map<String, dynamic> get blockedSiteThreeTries => alert(
        'al-web-three',
        'warning',
        'web_threat',
        const Duration(minutes: 24),
        title: 'Blocked site',
        body: 'This device tried to connect to a blocked site, and OSRA stopped it.',
        metadata: {
          'domain': 'youtube.com',
          'bodyKey': 'alertBodyWebThreat',
          'latestAt': at(const Duration(minutes: 15)),
        },
        extra: {
          'attemptCount': 3,
          'lastActivityAt': at(const Duration(minutes: 15)),
          'updatedAt': at(const Duration(minutes: 4)),
        },
      );

  List<Map<String, dynamic>> get alerts => [
        sosAlert,
        timeRequest,
        accessRequest,
        socialAlert,
        searchAlert,
        alert('al-web', 'warning', 'web_threat', const Duration(minutes: 50),
            body: 'A blocked site was opened.',
            metadata: {'bodyKey': 'alertBodyWebThreat'}),
        alert('al-setup', 'warning', 'tamper', const Duration(hours: 3), child: 'child-2', device: 'dev-2', metadata: {
          'type': 'setup_incomplete',
          'bodyKey': 'alertBodySetupIncomplete',
          'bodyParams': {'childName': 'Omar', 'count': 2},
          'missing': ['accessibility', 'battery'],
        }),
        updateOverdue,
        alert('al-install', 'info', 'install_request', const Duration(hours: 26), acknowledged: true, metadata: {
          'packageId': 'com.snapchat.android',
          'appName': 'Snapchat',
          'bodyKey': 'alertBodyAppInstalled',
          'bodyParams': {'app': 'Snapchat'},
        }),
        alert('al-first', 'info', 'app_first_used', const Duration(hours: 27), acknowledged: true, metadata: {
          'packageId': 'com.discord',
          'appName': 'Discord',
          'bodyKey': 'alertBodyAppFirstUsed',
          'bodyParams': {'app': 'Discord'},
        }),
        alert('al-limit', 'info', 'screen_time_exceeded', const Duration(hours: 28),
            acknowledged: true, metadata: {'bodyKey': 'alertBodyScreenTimeExceeded'}),
        alert('al-vpn', 'warning', 'vpn_detected', const Duration(hours: 50),
            acknowledged: true, metadata: {'bodyKey': 'alertBodyVpnDetected'}),
        alert('al-place', 'info', 'geofence', const Duration(hours: 52),
            acknowledged: true, metadata: {'bodyKey': 'alertBodyGeofenceGeneric'}),
        alert('al-help', 'info', 'helpline_visit', const Duration(hours: 53),
            acknowledged: true, metadata: {'bodyKey': 'alertBodyHelplineVisitNoName'}),
      ];

  Map<String, dynamic> _app(String packageId, String name, String category, int minutes, int today, [int? limit]) => {
        'packageId': packageId,
        'name': name,
        'category': category,
        'minutes': minutes,
        'todayMinutes': today,
        'dailyLimitMinutes': limit,
      };

  Map<String, dynamic> insights(String childId) {
    final video = _app('com.google.android.youtube', 'YouTube', 'video', 270, 35, 60);
    final games = _app('com.roblox.client', 'Roblox', 'games', 185, 15, 45);
    final social = _app('com.instagram.android', 'Instagram', 'social', 128, 32, 30);
    final learning = _app('org.khanacademy.android', 'Khan Academy', 'learning', 85, 2);
    final chat = _app('com.whatsapp', 'WhatsApp', 'communication', 42, 1);
    Map<String, dynamic> group(String category, int share, Map<String, dynamic> app) => {
          'category': category,
          'minutes': app['minutes'],
          'sharePct': share,
          'appCount': 1,
          'apps': [app],
        };
    Map<String, dynamic> ring(Map<String, dynamic> app) => {
          'packageId': app['packageId'],
          'name': app['name'],
          'category': app['category'],
          'usedMinutes': app['todayMinutes'],
          'limitMinutes': app['dailyLimitMinutes'],
        };
    return {
      'childId': childId,
      'days': 7,
      'totalAppMinutes': 710,
      'avgDailyMinutes': 101,
      'categories': [
        group('video', 38, video),
        group('games', 26, games),
        group('social', 18, social),
        group('learning', 12, learning),
        group('communication', 6, chat),
      ],
      'apps': [video, games, social, learning, chat],
      'trend': [
        for (final (i, m) in const [65, 90, 75, 135, 110, 150, 85].indexed)
          {'day': _day(6 - i), 'minutes': m, 'limitMinutes': 120},
      ],
      'limitRings': {
        'daily': {'usedMinutes': 85, 'limitMinutes': 120, 'bonusMinutes': 15, 'effectiveLimitMinutes': 135},
        'apps': [ring(video), ring(games), ring(social)],
      },
      'timeline': [
        {'id': 't1', 'kind': 'app_usage', 'category': 'video', 'title': 'YouTube', 'minutes': 20, 'ts': at(const Duration(minutes: 40))},
        {'id': 't2', 'kind': 'web', 'category': 'browsing', 'title': 'wikipedia.org', 'ts': at(const Duration(minutes: 70))},
      ],
      'summary': summary,
    };
  }

  Map<String, dynamic> get summary => {
        'totalAppMinutes': 710,
        'topApps': [
          {'packageId': 'com.google.android.youtube', 'appName': 'YouTube', 'app': 'YouTube', 'minutes': 270},
          {'packageId': 'com.roblox.client', 'appName': 'Roblox', 'app': 'Roblox', 'minutes': 185},
        ],
        'urlVisits': 48,
        'topBlockedDomains': [
          {'domain': 'bad-site.example.com', 'count': 3},
          {'domain': 'casino.example.com', 'count': 1},
        ],
        'socialConcerns': 2,
        'calls': 6,
        'sms': 11,
      };

  Map<String, dynamic> usage(String childId, int days) => {
        'childId': childId,
        'days': days,
        'totalMinutes': 710,
        'series': [
          // The day, then YouTube, Instagram and Roblox: each adds up to its week on Insights.
          for (final (i, (m, video, social, games)) in const [
            (65, 24, 10, 18),
            (90, 34, 14, 24),
            (75, 28, 12, 20),
            (135, 51, 20, 37),
            (110, 41, 17, 30),
            (150, 57, 23, 41),
            (85, 35, 32, 15),
          ].indexed)
            {
              'day': _day(6 - i),
              'minutes': m,
              // The server names an app by its package.
              'apps': [
                {'app': 'com.google.android.youtube', 'minutes': video},
                {'app': 'com.instagram.android', 'minutes': social},
                {'app': 'com.roblox.client', 'minutes': games},
              ],
            },
        ],
      };

  Map<String, dynamic> social(String id, String app, String contact, String severity, Duration ago) => {
        'id': id,
        'app': app,
        'contact': contact,
        'contactUncertain': false,
        'severity': severity,
        'preview': 'nobody likes you, do not come to school tomorrow',
        'direction': 'inbound',
        'contextBefore': [
          {'text': 'are you coming to the match?', 'direction': 'inbound'},
          {'text': 'yes, after class', 'direction': 'outbound'},
        ],
        'contextAfter': [
          {'text': 'why are you saying that', 'direction': 'outbound'},
        ],
        'concernTypes': ['cyberbullying'],
        'createdAt': at(ago),
      };

  /// Made up, like every message here.
  Map<String, dynamic> get arabicMessage => {
        ...social('soc-1', 'whatsapp', 'رقم غير معروف', 'critical', const Duration(minutes: 20)),
        'preview': 'لا أحد يحبك، لا تأتِ إلى المدرسة غدًا',
        'contextBefore': [
          {'text': 'هل ستأتي إلى المباراة؟', 'direction': 'inbound'},
          {'text': 'نعم، بعد الدرس', 'direction': 'outbound'},
        ],
        'contextAfter': [
          {'text': 'لماذا تقول ذلك؟', 'direction': 'outbound'},
        ],
      };

  List<Map<String, dynamic>> get searches => [
        {
          'id': 'se-1',
          'engine': 'google',
          'query': 'made-up search about feeling very sad',
          'severity': 'critical',
          'concernTypes': ['self_harm'],
          'createdAt': at(const Duration(minutes: 35)),
        },
        {
          'id': 'se-2',
          'engine': 'youtube',
          'query': 'made-up search about a fight',
          'severity': 'warning',
          'concernTypes': ['violence'],
          'createdAt': at(const Duration(hours: 28)),
        },
      ];

  Map<String, dynamic> ping(String device, double lat, double lng, Duration ago) => {
        'deviceId': device,
        'lat': lat,
        'lng': lng,
        'accuracyM': 18,
        'timestamp': at(ago),
      };

  Map<String, dynamic> rules(String childId) => ruleSetPayload(
        childId,
        blockedCategories: const ['pornography', 'gambling', 'violence'],
        socialMonitoring: const {'whatsapp': true, 'instagram': true, 'tiktok': false},
        contactAllowlist: const ['Grandma', 'Dad'],
        alwaysAllowedApps: const ['org.khanacademy.android'],
      )
        ..['appRules'] = [
          {'packageId': 'com.google.android.youtube', 'appName': 'YouTube', 'action': 'time_limit', 'dailyLimitMinutes': 60},
          {'packageId': 'com.roblox.client', 'appName': 'Roblox', 'action': 'block'},
        ]
        ..['webFilter'] = {
          'blockedCategories': ['pornography', 'gambling', 'violence'],
          'allowedDomains': ['khanacademy.org', 'wikipedia.org'],
          'blockedDomains': ['casino.example.com'],
          'safeSearchEnforced': true,
          'youtubeRestrictedMode': 'strict',
        };

  List<Map<String, dynamic>> commands(String device) => [
        commandJson('c1-$device', 'lock', 'acked', now.subtract(const Duration(minutes: 30)),
            deviceId: device, ackedAt: now.subtract(const Duration(minutes: 29))),
        if (device == 'dev-1')
          commandJson('c5-$device', 'bonus_time', 'acked', now.subtract(const Duration(minutes: 50)),
              deviceId: device, ackedAt: now.subtract(const Duration(minutes: 49)))
            ..['payload'] = const {'minutes': 15},
        commandJson('c2-$device', 'ring', 'pending', now.subtract(const Duration(minutes: 3)), deviceId: device),
        commandJson('c3-$device', 'locate_now', 'failed', now.subtract(const Duration(hours: 2)),
            deviceId: device, result: const {'reason': 'background_location_missing'}),
        commandJson('c4-$device', 'pause_internet', 'expired', now.subtract(const Duration(hours: 26)),
            deviceId: device),
      ];

  static const enrollSecret = 'MADEUPSECRETFORPICTURESONLY22222';

  static const recoveryCodes = [
    'aaaa-1111-made', 'bbbb-2222-made', 'cccc-3333-made', 'dddd-4444-made', 'eeee-5555-made', //
    'ffff-6666-made', 'gggg-7777-made', 'hhhh-8888-made', 'jjjj-9999-made', 'kkkk-0000-made',
  ];

  /// A phone that asks to join, waiting for the parent's yes.
  Map<String, dynamic> claim(String status) => {
        'status': status,
        'claimId': 'claim-1',
        'platform': 'android',
        'model': 'Galaxy A54',
        'deviceName': "Maya's phone",
        'osVersion': '15',
      };

  Map<String, dynamic> resetRequest(String state) => {
        'requestId': 'reset-1',
        'requesterName': 'Sami Rahman',
        'requesterRole': 'co-parent',
        'state': state,
        if (state == 'window') 'windowEndsAt': ahead(const Duration(hours: 70)),
      };

  /// Every answer the screens ask the server for. A case can replace single routes.
  Map<String, FakeRoute> routes(
      {Map<String, dynamic>? me, List<Map<String, dynamic>>? alerts, List<Map<String, dynamic>>? socialEvents}) {
    final family = me ?? this.me();
    final feed = alerts ?? this.alerts;
    final apps = [
      ...socialInventory(null, true),
      installedAppJson('org.khanacademy.android', 'Khan Academy'),
      installedAppJson('com.duolingo', 'Duolingo'),
      installedAppJson('com.android.settings', 'Settings', isSystem: true),
    ];
    return {
      ...standardRoutes(familyMe: family),
      'GET /v1/alerts': (req) {
        final open = [for (final a in feed) if (a['acknowledged'] != true) a];
        final child = req.query['childId'];
        final items = [
          for (final a in req.query['ack'] == 'false' ? open : feed)
            if (child == null || a['childId'] == child) a,
        ];
        return {
          'items': items,
          'total': items.length,
          'page': 1,
          'limit': 50,
          'meta': {'total': items.length, 'page': 1, 'limit': 50},
        };
      },
      for (final a in feed) ...{
        'GET /v1/alerts/${a['id']}': (_) => a,
        'GET /v1/alerts/${a['id']}/searches': (_) => {'items': [searches.first]},
        'POST /v1/alerts/${a['id']}/ack': (_) => {'ok': true},
        'POST /v1/alerts/${a['id']}/seen-lines': (_) => const <String, dynamic>{},
      },
      for (final child in ['child-1', 'child-2']) ...{
        'GET /v1/rules/$child': (_) => rules(child),
        'GET /v1/controls/children/$child/status': (_) => {
              'paused': child == 'child-2',
              'internetRequest': {
                'action': child == 'child-2' ? 'pause' : 'resume',
                'devices': [
                  {'deviceId': child == 'child-2' ? 'dev-2' : 'dev-1', 'commandId': 'c1', 'status': 'acked'},
                ],
              },
            },
        'GET /v1/reports/wellbeing/$child': (_) => {
              'childId': child,
              'week': _day(6),
              'score': 78,
              'breakdown': {'usage': 70, 'social': 85, 'safety': 80},
            },
        'GET /v1/location/geofences/$child': (_) => {
              'geofences': [
                {
                  'id': 'g-$child',
                  'childId': child,
                  'label': 'School',
                  'lat': 25.2110,
                  'lng': 55.2790,
                  'radiusM': 200,
                  'notifyOnEnter': true,
                  'notifyOnExit': true,
                },
              ],
            },
        'GET /v1/location/$child/history': (_) => {
              'pings': [
                for (final h in [1, 2, 3]) ping('dev-1', 25.2048 + h / 100, 55.2708, Duration(hours: h)),
              ],
            },
      },
      'GET /v1/location/child-1/latest': (_) =>
          {'latest': ping('dev-1', 25.2048, 55.2708, const Duration(minutes: 4))},
      'GET /v1/location/child-2/latest': (_) =>
          {'latest': ping('dev-3', 25.1972, 55.2744, const Duration(hours: 3))},
      for (final device in ['dev-1', 'dev-2', 'dev-3']) ...{
        'GET /v1/devices/$device/apps': (_) => device == 'dev-3'
            ? installedAppsPayload(apps: const [], reportedAt: null)
            : installedAppsPayload(apps: apps, reportedAt: at(const Duration(minutes: 12))),
        'GET /v1/devices/$device/commands/history': (_) => {'items': commands(device)},
      },
      'GET /v1/reports/insights': (req) => insights('${req.query['childId'] ?? 'child-1'}'),
      'GET /v1/reports/summary': (_) => summary,
      'GET /v1/reports/usage': (req) => usage('${req.query['childId'] ?? 'child-1'}', 7),
      'GET /v1/reports/web': (_) => {
            'items': [
              {'id': 'w1', 'domain': 'wikipedia.org', 'url': 'https://wikipedia.org/', 'category': 'education', 'blocked': false, 'ts': at(const Duration(minutes: 70))},
              {'id': 'w2', 'domain': 'casino.example.com', 'url': 'https://casino.example.com/', 'category': 'gambling', 'blocked': true, 'ts': at(const Duration(hours: 3))},
              {'id': 'w3', 'domain': 'bad-site.example.com', 'url': 'https://bad-site.example.com/', 'category': 'pornography', 'blocked': true, 'ts': at(const Duration(hours: 27))},
            ],
          },
      'GET /v1/reports/activity': (_) => {
            'items': [
              {'id': 'ac1', 'type': 'call', 'payload': {'number': 'Grandma', 'direction': 'inbound', 'durationSec': 240}, 'ts': at(const Duration(hours: 1))},
              {'id': 'ac2', 'type': 'sms', 'payload': {'number': 'Dad', 'direction': 'outbound'}, 'ts': at(const Duration(hours: 2))},
            ],
            'meta': {'total': 2},
          },
      'GET /v1/social/events': (_) => {
            'items': [
              ...?socialEvents,
              if (socialEvents == null) ...[
                social('soc-1', 'whatsapp', 'Unknown number', 'critical', const Duration(minutes: 20)),
                social('soc-2', 'instagram', 'Class group', 'warning', const Duration(hours: 5)),
              ],
            ],
            'meta': {'total': 2},
          },
      'GET /v1/content/searches': (_) => {'items': searches},
      'GET /v1/insights/apps': (req) => {
            'packageId': '${req.query['packageId'] ?? 'com.roblox.client'}',
            'appName': 'Roblox',
            'ageRating': '9+',
            'risks': ['chat_with_strangers', 'in_app_purchases'],
            'alternatives': ['Minecraft Education'],
          },
      'GET /v1/me/notification-levels': (_) => {
            'categories': <String>[],
            'levels': {'web_threat': 'quiet', 'install_request': 'app_only'},
            'familyPushMuted': false,
            'receivesAlerts': true,
          },
      'GET /v1/digests/prefs': (_) => {
            'dailyEmail': true,
            'weeklyEmail': true,
            'pushEnabled': true,
            'emails': ['parent@example.com', 'second.parent@example.com'],
            'recipients': [
              {'email': 'parent@example.com', 'status': 'confirmed'},
              {'email': 'second.parent@example.com', 'status': 'pending'},
            ],
          },
      'GET /v1/family/privacy': (_) => {
            'retention': {'messageExcerptDays': 30, 'alertDays': 90, 'locationDays': 30},
            'storage': {'area': 'eu', 'location': 'frankfurt'},
            'policyUrls': {
              'privacy': 'https://example.com/privacy',
              'terms': 'https://example.com/terms',
            },
          },
      'GET /v1/family/invites': (_) => {
            'items': [
              {'id': 'inv-1', 'email': 'second.parent@example.com', 'role': 'co-parent', 'status': 'pending', 'permissions': ['alerts', 'location', 'social']},
            ],
          },
      'GET /v1/auth/mfa/status': (_) => {
            'mfaEnabled': false,
            'totpEnabled': false,
            'mfaSmsEnabled': false,
            'phoneVerified': false,
            'maskedPhone': null,
            'otpChannel': 'sms',
          },
      'POST /v1/auth/mfa/enroll': (_) => {
            'secret': enrollSecret,
            'otpauthUrl': 'otpauth://totp/OSRA:parent@example.com?secret=$enrollSecret&issuer=OSRA',
          },
      'GET /v1/consent-copy': (_) => {
            'textVersion': 'pictures-v1',
            'purposes': [
              {
                'key': 'terms_privacy',
                'required': true,
                'text': 'I am an adult and the parent, legal guardian or other person legally allowed to care for each '
                    'child I add to OSRA. I accept the OSRA [Terms of Use](https://example.com/terms) and I have read '
                    'the [Privacy Policy](https://example.com/privacy).',
                'textHash': 'made-up',
                'links': {'terms': 'https://example.com/terms', 'privacy': 'https://example.com/privacy'},
              },
            ],
          },
      'GET /v1/auth/mfa/reset/pending': (_) => {'requests': <dynamic>[]},
      'GET /v1/family/deletion': (_) => {'deletion': null, 'ended': null},
      'GET /v1/devices/pair/482916/claim': (_) => {'status': 'waiting'},
      'POST /v1/devices/pair': (_) => {'code': '482916', 'expiresAt': ahead(const Duration(minutes: 9, seconds: 40))},
    };
  }
}
