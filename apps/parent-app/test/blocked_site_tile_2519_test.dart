import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/date_formatting.dart';
import 'package:familyshield_parent/core/ltr_isolate.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// #2519: AlertTile shows the canonical blocked site name under the title when the parent has a
/// visible site name, and hides it completely when site names are withheld, deleted, or off.
///
/// Mutants:
/// - Remove `visibleBlockedSiteForTile` from `AlertTile`: the visible-site rows fail.
/// - Drop the `siteNameWithheld` or `siteNameDeleted` guard: the privacy-guard rows fail.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await configureDateFormatting();
  });

  Alert webAlert(Map<String, dynamic> metadata, {String id = 'web-1'}) => Alert(
        id: id,
        childId: 'child-1',
        deviceId: 'dev-1',
        severity: 'info',
        category: 'web_threat',
        title: 'Blocked site',
        body: 'This device tried to connect to a blocked site, and OSRA stopped it.',
        metadata: metadata,
        createdAt: DateTime.utc(2026, 12, 29, 8, 15),
      );

  Widget wrap(
    Alert alert, {
    Locale locale = const Locale('en'),
    double textScale = 1.0,
  }) =>
      ProviderScope(
        child: MaterialApp(
          locale: locale,
          theme: AppTheme.light,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: Scaffold(body: AlertTile(alert: alert)),
        ),
      );

  test('visibleBlockedSiteForTile isolates visible domains and respects withheld/deleted flags', () {
    expect(visibleBlockedSiteForTile(webAlert(const {'domain': 'youtube.com'})), ltrIsolateHost('youtube.com'));
    expect(visibleBlockedSiteForTile(webAlert(const {'host': 'media.example.com'})), ltrIsolateHost('media.example.com'));
    expect(visibleBlockedSiteForTile(webAlert(const {})), isNull);
    expect(visibleBlockedSiteForTile(webAlert(const {'domain': 'youtube.com', 'siteNameWithheld': true})), isNull);
    expect(visibleBlockedSiteForTile(webAlert(const {'domain': 'youtube.com', 'siteNameDeleted': true})), isNull);
  });

  for (final locale in const [Locale('en'), Locale('ar')]) {
    testWidgets('#2519 (${locale.languageCode}) AlertTile shows canonical site at 320px/200% with no overflow',
        (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final alert = webAlert(const {'domain': 'youtube.com'});
      await tester.pumpWidget(wrap(alert, locale: locale, textScale: 2.0));
      await tester.pumpAndSettle();

      final siteFinder = find.byKey(const ValueKey('alert-blocked-site-web-1'));
      expect(siteFinder, findsOneWidget);
      expect(tester.widget<Text>(siteFinder).data, ltrIsolateHost('youtube.com'));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('#2519 AlertTile hides site when withheld, deleted, or absent (privacy guard)', (tester) async {
    for (final meta in const [
      <String, dynamic>{},
      {'domain': 'youtube.com', 'siteNameWithheld': true},
      {'domain': 'youtube.com', 'siteNameDeleted': true},
    ]) {
      await tester.pumpWidget(wrap(webAlert(meta)));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('alert-blocked-site-web-1')), findsNothing);
      expect(find.textContaining('youtube'), findsNothing);
    }
  });
}
