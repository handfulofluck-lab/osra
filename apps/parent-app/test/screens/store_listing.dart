import 'dart:io';

import 'package:familyshield_parent/features/map/child_location_view.dart';
import 'package:familyshield_parent/api/models.dart' show kRecommendedCategories;
import 'package:flutter_test/flutter_test.dart';
import 'package:geocoding/geocoding.dart';
import 'package:go_router/go_router.dart';

import '../fake_api_client.dart';
import '../test_app.dart';
import 'screen_gallery_data.dart';
import 'screen_harness.dart';

/// The five pictures of OSRA Parent for the Google listing, from the app itself, with a calm made-up family.
/// Google takes 1236 x 2472 (412 x 824 at 3x). `tool/store_listing_pictures.sh` runs this and puts the files in
/// `docs/store/play/images/`.
const _names = {
  'en': (girl: 'Maya', boy: 'Omar', routine: 'Homework', area: 'Al Safa', city: 'Dubai'),
  'ar': (girl: 'مايا', boy: 'عمر', routine: 'الواجبات المدرسية', area: 'الصفا', city: 'دبي'),
};

const _size = ScreenSize('store', 412, 824, 1, 3, wholePage: false);

/// No other company's app in our own listing, and no name of a visited site: a store build doesn't get one.
Object? _ours(Object? json) => switch (json) {
      final Map<dynamic, dynamic> map => <String, dynamic>{
          for (final MapEntry(:key, :value) in map.entries)
            if (key != 'topBlockedDomains') key as String: _ours(value),
        },
      final List<dynamic> list => [for (final item in list) _ours(item)],
      final String text =>
        text.replaceAll('com.roblox.client', 'com.example.skyrunner').replaceAll('Roblox', 'Sky Runner'),
      _ => json,
    };

Map<String, FakeRoute> _calm(GalleryFamily f, String language) =>
    _family(f, language).map((path, answer) => MapEntry(path, (request) => _ours(answer(request))));

Map<String, FakeRoute> _family(GalleryFamily f, String language) {
  final n = _names[language]!;
  // Both children have a phone with OSRA Kids from Google Play that works and is online.
  Map<String, dynamic> phone(String id, String child, String model, int battery) => {
        ...f.mayaPhone,
        'id': id,
        'childId': child,
        'model': model,
        'batteryPct': battery,
        'clientFlavour': 'play',
        'capabilities': {
          ...f.mayaPhone['capabilities'] as Map<String, dynamic>,
          'client': {'app': 'child-android', 'flavour': 'play'},
        },
        'setup': {
          ...f.mayaPhone['setup'] as Map<String, dynamic>,
          'features': {
            ...(f.mayaPhone['setup'] as Map<String, dynamic>)['features'] as Map<String, dynamic>,
            'call_sms_log': 'not_supported',
          },
        },
      };
  final children = [
    {...f.children[0], 'displayName': n.girl},
    {...f.children[1], 'displayName': n.boy, 'screenTimeTodayMinutes': 50, 'appliedRulesVersion': 5},
  ];
  Map<String, dynamic> rules(String child) {
    final all = f.rules(child);
    return {
      ...all,
      'blockedCategories': [...kRecommendedCategories],
      'webFilter': {
        ...all['webFilter'] as Map<String, dynamic>,
        'blockedCategories': [...kRecommendedCategories],
      },
      if (all['routines'] case final List<dynamic> routines)
        'routines': [
          for (final r in routines) {...r as Map<String, dynamic>, 'name': n.routine},
        ],
    };
  }

  final blockedSite = f.alert('al-web', 'warning', 'web_threat', const Duration(minutes: 50),
      metadata: {'bodyKey': 'alertBodyWebThreat'});
  return {
    ...f.routes(
      me: f.me(children: children, devices: [
        phone('dev-1', 'child-1', 'Galaxy A54', 64),
        phone('dev-2', 'child-2', 'Redmi 15C', 81),
      ]),
      alerts: [f.accessRequest, blockedSite],
    ),
    'GET /v1/auth/mfa/status': (_) => {
          'mfaEnabled': true,
          'totpEnabled': true,
          'mfaSmsEnabled': false,
          'phoneVerified': true,
          'maskedPhone': '+971 ** *** **00',
          'otpChannel': 'sms',
        },
    for (final child in ['child-1', 'child-2']) ...{
      'GET /v1/rules/$child': (_) => rules(child),
      'GET /v1/controls/children/$child/status': (_) => {'paused': false, 'internetRequest': null},
      'GET /v1/location/$child/latest': (_) => {
            'latest': f.ping(child == 'child-1' ? 'dev-1' : 'dev-2', 25.1880, 55.2450, const Duration(minutes: 4)),
          },
    },
    for (final device in ['dev-1', 'dev-2'])
      'GET /v1/devices/$device/commands/history': (_) => {
            'items': [
              commandJson('c5-$device', 'bonus_time', 'acked', f.now.subtract(const Duration(minutes: 50)),
                  deviceId: device, ackedAt: f.now.subtract(const Duration(minutes: 49)))
                ..['payload'] = const {'minutes': 15},
            ],
          },
  };
}

void main() {
  final out = Platform.environment['OSRA_SCREENS_DIR'] ?? 'build/store-listing';
  installNoopLocalNotifications();
  setUpAll(loadGalleryFonts);

  for (final language in _names.keys) {
    final n = _names[language]!;
    for (final (id, page) in const [
      ('1-home', null),
      ('2-child', '/child/child-1'),
      ('3-edit-rules', '/child/child-1/rules'),
      ('4-screen-time', '/child/child-1/screen-time'),
      ('5-web-filter', '/child/child-1/web-filter'),
    ]) {
      testWidgets('$language $id', (tester) async {
        final result = await runScreenCase(
          tester,
          ScreenCase(
            id,
            route: '/',
            routes: (f) => _calm(f, language),
            overrides: [
              placemarkLookupProvider
                  .overrideWithValue((_, __, ___) async => [Placemark(subLocality: n.area, locality: n.city)]),
            ],
            // Opened from Home, as a parent does, so the page has its Back arrow.
            open: page == null
                ? null
                : (d) async {
                    GoRouter.of(d.context).push(page);
                    await d.settle();
                  },
          ),
          language: language,
          size: _size,
          pictureDir: out,
        );
        // The address is kept for a while; let that time pass before the test ends.
        await tester.pump(const Duration(days: 1));
        expect(result.broken, isEmpty);
        expect(result.faults, isEmpty);
      });
    }
  }
}
