/// One week of a child's Insights, used by the review pictures and the page tests.
Map<String, dynamic> frameInsightsPayload() {
  final now = DateTime.utc(2026, 11, 29, 10, 0);
  return {
    'childId': 'child-1',
    'days': 7,
    'totalAppMinutes': 555,
    'avgDailyMinutes': 79,
    'categories': [
      {
        'category': 'video',
        'minutes': 195,
        'sharePct': 35,
        'appCount': 1,
        'apps': [
          {
            'packageId': 'com.google.android.youtube',
            'name': 'YouTube',
            'category': 'video',
            'minutes': 195,
            'todayMinutes': 95,
            'dailyLimitMinutes': 60,
          },
        ],
      },
      {
        'category': 'games',
        'minutes': 135,
        'sharePct': 24,
        'appCount': 1,
        'apps': [
          {
            'packageId': 'com.roblox.client',
            'name': 'Roblox',
            'category': 'games',
            'minutes': 135,
            'todayMinutes': 45,
            'dailyLimitMinutes': 45,
          },
        ],
      },
      {
        'category': 'social',
        'minutes': 90,
        'sharePct': 16,
        'appCount': 1,
        'apps': [
          {
            'packageId': 'com.instagram.android',
            'name': 'Instagram',
            'category': 'social',
            'minutes': 90,
            'todayMinutes': 65,
            'dailyLimitMinutes': 60,
          },
        ],
      },
      {
        'category': 'learning',
        'minutes': 60,
        'sharePct': 11,
        'appCount': 1,
        'apps': [
          {
            'packageId': 'org.khanacademy.android',
            'name': 'Khan Academy',
            'category': 'learning',
            'minutes': 60,
            'todayMinutes': 30,
            'dailyLimitMinutes': null,
          },
        ],
      },
      {
        'category': 'browsing',
        'minutes': 45,
        'sharePct': 8,
        'appCount': 1,
        'apps': [
          {
            'packageId': 'com.android.chrome',
            'name': 'Chrome',
            'category': 'browsing',
            'minutes': 45,
            'todayMinutes': 30,
            'dailyLimitMinutes': null,
          },
        ],
      },
      {
        'category': 'communication',
        'minutes': 30,
        'sharePct': 6,
        'appCount': 1,
        'apps': [
          {
            'packageId': 'com.whatsapp',
            'name': 'WhatsApp',
            'category': 'communication',
            'minutes': 30,
            'todayMinutes': 20,
            'dailyLimitMinutes': null,
          },
        ],
      },
    ],
    'apps': [
      {
        'packageId': 'com.google.android.youtube',
        'name': 'YouTube',
        'category': 'video',
        'minutes': 195,
        'todayMinutes': 95,
        'dailyLimitMinutes': 60,
      },
      {
        'packageId': 'com.roblox.client',
        'name': 'Roblox',
        'category': 'games',
        'minutes': 135,
        'todayMinutes': 45,
        'dailyLimitMinutes': 45,
      },
      {
        'packageId': 'com.instagram.android',
        'name': 'Instagram',
        'category': 'social',
        'minutes': 90,
        'todayMinutes': 65,
        'dailyLimitMinutes': 60,
      },
      {
        'packageId': 'org.khanacademy.android',
        'name': 'Khan Academy',
        'category': 'learning',
        'minutes': 60,
        'todayMinutes': 30,
        'dailyLimitMinutes': null,
      },
    ],
    'trend': [
      {'day': '2026-11-23', 'minutes': 65, 'limitMinutes': 120},
      {'day': '2026-11-24', 'minutes': 90, 'limitMinutes': 120},
      {'day': '2026-11-25', 'minutes': 75, 'limitMinutes': 120},
      {'day': '2026-11-26', 'minutes': 135, 'limitMinutes': 120},
      {'day': '2026-11-27', 'minutes': 110, 'limitMinutes': 180},
      {'day': '2026-11-28', 'minutes': 150, 'limitMinutes': 180},
      {'day': '2026-11-29', 'minutes': 285, 'limitMinutes': 120},
    ],
    // Today's daily ring is 285 min recorded against a 120 min effective limit
    // (105 + 15 bonus); #1058 shows recorded and limit without left/over-by.
    'limitRings': {
      'daily': {
        'usedMinutes': 285,
        'limitMinutes': 105,
        'bonusMinutes': 15,
        'effectiveLimitMinutes': 120,
      },
      'apps': [
        {
          'packageId': 'com.google.android.youtube',
          'name': 'YouTube',
          'category': 'video',
          'usedMinutes': 95,
          'limitMinutes': 60,
        },
        {
          'packageId': 'com.instagram.android',
          'name': 'Instagram',
          'category': 'social',
          'usedMinutes': 65,
          'limitMinutes': 60,
        },
      ],
    },
    'timeline': [
      {
        'id': 'soc-c-1',
        'ts': now.subtract(const Duration(minutes: 6)).toIso8601String(),
        'kind': 'social',
        'category': 'social',
        'title': 'Instagram',
        'minutes': null,
        'blocked': false,
        'severity': 'warning',
      },
      {
        'id': 'call-1',
        'ts': now.subtract(const Duration(minutes: 18)).toIso8601String(),
        'kind': 'call',
        'category': 'communication',
        'title': 'call',
        'minutes': 14,
        'blocked': false,
        'severity': null,
      },
      {
        'id': 'web-1',
        'ts': now.subtract(const Duration(minutes: 32)).toIso8601String(),
        'kind': 'blocked_web',
        'category': 'browsing',
        'title': 'blocked-site.example.com',
        'minutes': null,
        'blocked': true,
        'severity': null,
      },
      {
        'id': 'app-1',
        'ts': now.subtract(const Duration(minutes: 55)).toIso8601String(),
        'kind': 'app_usage',
        'category': 'video',
        'title': 'YouTube',
        'minutes': 95,
        'blocked': false,
        'severity': null,
      },
    ],
    'summary': {
      'totalAppMinutes': 555,
      'urlVisits': 14,
      'topBlockedDomains': [
        {'domain': 'blocked-site.example.com', 'count': 3},
      ],
      'socialConcerns': 1,
      'calls': 2,
      'sms': 4,
    },
  };
}
