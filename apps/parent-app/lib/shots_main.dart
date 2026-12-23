// Throwaway (verify/2061-late-sos, never merged): pictures of a late SOS. Nothing is sent, the server is a fake.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'api/models.dart';
import 'core/date_formatting.dart';
import 'features/alerts/alert_detail_screen.dart';
import 'l10n/l10n.dart';
import 'providers/auth_provider.dart';
import 'push/local_notifier.dart';
import 'shots_fake.dart';
import 'theme/app_theme.dart';

Map<String, dynamic> alertJson(Duration ago) {
  final now = DateTime.now().toUtc();
  final pressed = now.subtract(ago);
  return {
    'id': 'a-${ago.inMinutes}',
    'childId': 'child-1',
    'deviceId': 'dev-1',
    'severity': 'critical',
    'category': 'sos',
    'title': 'SOS from Pixel 7a',
    'body': 'Your child pressed the SOS button',
    'createdAt': now.toIso8601String(),
    'metadata': {
      'deviceId': 'dev-1',
      'lat': 25.2769,
      'lng': 51.5211,
      'accuracyM': 20.0,
      'takenAt': pressed.subtract(const Duration(minutes: 2)).toIso8601String(),
      'ageSeconds': 120,
      'sosPressedAt': pressed.toIso8601String(),
      'sosArrivedLate': true,
    },
  };
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await configureDateFormatting();
  await FlutterLocalNotifier.registerTapHandlers();
  for (final lang in ['en', 'ar']) {
    for (final (name, ago) in [
      ('today', const Duration(minutes: 90)),
      ('yesterday', const Duration(hours: 20)),
    ]) {
      final json = alertJson(ago);
      final alert = Alert.fromJson(json);
      final locale = Locale(lang);
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/alerts': (_) =>
            {'items': [json], 'total': 1, 'page': 1, 'limit': 20},
      });
      runApp(ProviderScope(
        key: ValueKey('$lang-$name'),
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: MaterialApp.router(
          debugShowCheckedModeBanner: false,
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.light,
          routerConfig: GoRouter(routes: [
            GoRoute(
              path: '/',
              builder: (_, __) =>
                  AlertDetailScreen(alertId: alert.id, initialAlert: alert),
            ),
          ]),
        ),
      ));
      await Future<void>.delayed(const Duration(seconds: 8));
      await FlutterLocalNotifier(sessionGeneration: 0).show(VisibleAlert.from(
          alert,
          l10n: lookupAppLocalizations(locale),
          isEnglish: lang == 'en'));
      debugPrint('SHOT $lang-$name');
      await Future<void>.delayed(const Duration(seconds: 60));
      await FlutterLocalNotifier.cancelAll();
    }
  }
}
