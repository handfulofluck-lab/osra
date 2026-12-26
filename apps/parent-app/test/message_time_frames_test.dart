import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_p15.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// Pictures for UI/UX and the Bureaus (ADR-0096): a normal alert, a message that waited on the phone, and a line that may
/// have been told before. The texts and names are made up.
void main() {
  setUpAll(loadFrameFonts);
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  final now = DateTime(2026, 12, 26, 12, 30);
  String at(int day, int hour, int minute) => DateTime(2026, 12, day, hour, minute).toUtc().toIso8601String();

  final scenes = <String, (String newest, List<(String, String?, String)>, List<String>)>{
    // id, written, read
    'normal': (at(26, 12, 4), [('ev-1', at(26, 12, 4), at(26, 12, 4))], const []),
    'waited': (at(25, 12, 0), [('ev-1', at(25, 12, 0), at(26, 12, 0))], const []),
    'maybe-told': (at(26, 10, 0), [('ev-1', at(26, 10, 0), at(26, 10, 0)), ('ev-2', null, at(26, 12, 4))], const ['ev-2']),
  };

  for (final MapEntry(key: name, value: (newest, events, told)) in scenes.entries) {
    for (final lang in const ['en', 'ar']) {
      for (final large in const [false, true]) {
        testWidgets('frame $name $lang ${large ? '320 at 200%, dark' : '390'}', (tester) async {
          tester.view.physicalSize = large ? const Size(320, 1500) : const Size(390, 844);
          tester.view.devicePixelRatio = 1;
          tester.platformDispatcher.textScaleFactorTestValue = large ? 2 : 1;
          addTearDown(() {
            tester.view.reset();
            tester.platformDispatcher.clearTextScaleFactorTestValue();
          });
          final alert = Alert(
            id: 'alert-1',
            childId: 'child-1',
            deviceId: 'dev-1',
            severity: 'warning',
            category: 'social_concern',
            title: 'Social concern in WhatsApp',
            body: '1 concerning message on WhatsApp',
            createdAt: DateTime.parse(at(26, 10, 0)),
            metadata: {
              'app': 'whatsapp',
              'contact': 'Lina',
              'concernTypes': const ['cyberbullying'],
              'latestAt': at(26, 12, 5),
              'flaggedCount': events.length,
              'newestMessage': {'at': newest, 'kind': 'written'},
              'primarySocialEventId': 'ev-1',
              'latestSourceEventId': events.last.$1,
              'sourceEventIds': [for (final e in events) e.$1],
              'maybeRepeatEventIds': told,
            },
          );
          final api = FakeApiClient({
            ...standardRoutes(),
            'GET /v1/social/events': (_) => {
                  'items': [
                    for (final (id, written, read) in events)
                      {
                        'id': id, 'childId': 'child-1', 'app': 'whatsapp', 'contact': 'Lina', 'severity': 'warning',
                        'preview': lang == 'ar' ? 'لا أحد يحبك' : 'nobody likes you',
                        'direction': 'inbound', 'createdAt': at(26, 12, 5), 'writtenAt': written, 'capturedAt': read,
                      },
                  ],
                },
          });
          await tester.pumpWidget(ProviderScope(
            overrides: [
              apiClientProvider.overrideWithValue(api),
              p15AlertDetailEnabledProvider.overrideWithValue(true),
            ],
            child: RepaintBoundary(
              key: const ValueKey('frameRoot'),
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                locale: Locale(lang),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                theme: withFrameFonts(AppTheme.light),
                darkTheme: withFrameFonts(AppTheme.dark),
                themeMode: large ? ThemeMode.dark : ThemeMode.light,
                home: AlertDetailScreen(alertId: alert.id, initialAlert: alert, nowProvider: () => now),
              ),
            ),
          ));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('p15NewestReadAt')), told.isEmpty ? findsNothing : findsOneWidget);
          await maybeCaptureFrame(tester, 'message-time-$name-$lang-${large ? '320-2x' : '390'}.png');
          expect(tester.takeException(), isNull);
        });
      }
    }
  }
}
