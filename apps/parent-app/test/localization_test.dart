import 'dart:convert';
import 'dart:io';

import 'package:familyshield_parent/features/rules/rules_overview_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/alerts/alerts_screen.dart';
import 'package:familyshield_parent/features/auth/login_screen.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/children/consent_screen.dart';
import 'package:familyshield_parent/features/content/search_safety_screen.dart';
import 'package:familyshield_parent/features/map/family_map_screen.dart';
import 'package:familyshield_parent/features/settings/digest_prefs_screen.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/features/pairing/pair_qr_screen.dart';
import 'package:familyshield_parent/features/reports/reports_screen.dart';
import 'package:familyshield_parent/features/reports/usage_history_screen.dart';
import 'package:familyshield_parent/features/rules/rules_editor_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/features/settings/appearance_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/locale_provider.dart';

import 'fake_api_client.dart';
import 'test_app.dart';
import 'rules_sections.dart';
import 'package:familyshield_parent/features/family/family_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  /// Drains every exception recorded by the test binding (layout overflows
  /// surface here); callers assert the list is empty.
  List<Object> drainExceptions(WidgetTester tester) {
    final exceptions = <Object>[];
    while (true) {
      final e = tester.takeException();
      if (e == null) return exceptions;
      exceptions.add(e);
    }
  }

  Map<String, dynamic> usagePayload(int days) => {
        'childId': 'child-1',
        'days': days,
        'totalMinutes': days * 10,
        'series': [
          for (var i = 0; i < days; i++)
            {
              'day': DateTime.utc(2026, 9, 1).add(Duration(days: i)).toIso8601String().substring(0, 10),
              'minutes': 10,
              'apps': const <Map<String, dynamic>>[],
            },
        ],
      };

  /// Routes the nine screens need, on top of the standard fixture.
  FakeApiClient arabicApi() => FakeApiClient({
        ...standardRoutes(),
        'GET /v1/reports/summary': (_) => {
              'totalAppMinutes': 300,
              'topApps': [
                {'name': 'YouTube', 'minutes': 120},
                {'name': 'TikTok', 'minutes': 90},
              ],
              'urlVisits': 42,
              'topBlockedDomains': [
                {'domain': 'tiktok.com', 'count': 12},
              ],
              'socialConcerns': 2,
              'calls': 7,
              'sms': 15,
            },
        'GET /v1/reports/usage': (req) => usagePayload(req.query['days'] as int),
        'GET /v1/reports/web': (_) => {
              'childId': 'child-1',
              'days': 7,
              'items': [
                {
                  'id': 'v1',
                  'childId': 'child-1',
                  'deviceId': 'dev-1',
                  'domain': 'tiktok.com',
                  'url': 'https://tiktok.com/page',
                  'blocked': true,
                  'category': 'social',
                  'ts': DateTime.now().toUtc().toIso8601String(),
                },
              ],
            },
      });

  /// Pumps [home] in Arabic, RTL, at 320x568 — the narrowest supported width.
  Future<void> pumpArabic(WidgetTester tester, Widget home, FakeApiClient api, {bool settle = true}) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(
        home,
        locale: const Locale('ar'),
        textDirection: TextDirection.rtl,
      ),
    ));
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      // Screens with a live timer (pairing countdown) cannot settle.
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }
  }

  void expectRtlAndNoOverflow(WidgetTester tester) {
    final scaffold = find.byType(Scaffold);
    expect(scaffold, findsWidgets);
    expect(Directionality.of(tester.element(scaffold.first)), TextDirection.rtl);
    final exceptions = drainExceptions(tester);
    expect(
      exceptions,
      isEmpty,
      reason: exceptions.map((e) => e is FlutterError ? e.toStringDeep() : '$e').join('\n'),
    );
  }

  group('Arabic + RTL at 320x568 (no overflow)', () {
    testWidgets('login', (tester) async {
      await pumpArabic(tester, const LoginScreen(), arabicApi());
      expect(find.text('تسجيل الدخول'), findsOneWidget);
      expectRtlAndNoOverflow(tester);
    });

    testWidgets('dashboard', (tester) async {
      await pumpArabic(tester, const DashboardScreen(), arabicApi());
      expect(find.text('إضافة طفل'), findsOneWidget);
      expectRtlAndNoOverflow(tester);
    });

    testWidgets('child detail', (tester) async {
      await pumpArabic(tester, const ChildDetailScreen(childId: 'child-1'), arabicApi());
      expect(find.text('نظرة عامة'), findsOneWidget);
      expectRtlAndNoOverflow(tester);
    });

    testWidgets('consent status', (tester) async {
      await pumpArabic(tester, const ConsentScreen(childId: 'child-1'), arabicApi());
      expect(find.text('موافقة الوالدين'), findsOneWidget);
      expectRtlAndNoOverflow(tester);
    });

    testWidgets('consent withdrawal', (tester) async {
      await pumpArabic(
        tester,
        const ConsentRevokeScreen(childId: 'child-1', childName: 'أليكس'),
        arabicApi(),
      );
      expect(find.text('سحب الموافقة؟'), findsOneWidget);
      expectRtlAndNoOverflow(tester);
    });

    testWidgets('alerts', (tester) async {
      await pumpArabic(tester, const AlertsScreen(), arabicApi());
      expect(find.text('التنبيهات'), findsWidgets);
      expectRtlAndNoOverflow(tester);
    });

    testWidgets('rules editor', (tester) async {
      await pumpArabic(tester, const RulesEditorScreen(childId: 'child-1'), arabicApi());
      expect(find.text('الحد اليومي'), findsOneWidget);
      expectRtlAndNoOverflow(tester);
      await openRule(tester, RulesSection.limits);
      expect(find.text('الحد اليومي: ساعتان'), findsOneWidget);
      expectRtlAndNoOverflow(tester);
    });

    testWidgets('reports', (tester) async {
      await pumpArabic(tester, const ReportsScreen(childId: 'child-1'), arabicApi());
      expect(find.text('التقارير'), findsOneWidget);
      // #841 (Arabic Language Bureau, 22:22Z): at 320 px the total and the average do not share a line, so
      // they are drawn as two lines with **no** separator — a «·» left at the end of an RTL line reads as a
      // stray mark. Both halves are asserted, so a regression that drops one cannot pass as "split".
      expect(find.text('الإجمالي: 300 دقيقة'), findsOneWidget);
      expect(find.text('المتوسط: 43 دقيقة يوميًا'), findsOneWidget);
      expect(find.textContaining('·'), findsNothing);
      expectRtlAndNoOverflow(tester);
    });

    testWidgets('family members', (tester) async {
      // 3.1 remainder / #419: the family screen was the last untranslated one, so these two assertions are
      // the first time its Arabic has been rendered at all.
      await pumpArabic(tester, const FamilyScreen(), arabicApi());
      expect(find.text('أفراد العائلة'), findsOneWidget);
      // Longer role and permission labels (Bureau sweep, 16 Nov) push this heading below the 320x568 fold.
      expect(find.text('الدعوات المعلّقة', skipOffstage: false), findsOneWidget);
      expectRtlAndNoOverflow(tester);
    });

    testWidgets('family map', (tester) async {
      // #419 second half: the map screen was the last parent-app screen written in English. The
      // title is the app bar's, so this row fails if the screen falls back to its English literal.
      await pumpArabic(tester, const FamilyMapScreen(), arabicApi());
      expect(find.text('خريطة العائلة'), findsOneWidget);
      expectRtlAndNoOverflow(tester);
    });

    testWidgets('usage history', (tester) async {
      await pumpArabic(tester, const UsageHistoryScreen(childId: 'child-1'), arabicApi());
      expect(find.text('وقت الشاشة والويب'), findsOneWidget);
      expect(find.text('7 أيام'), findsOneWidget);
      expect(find.text('14 يومًا'), findsOneWidget);
      expect(find.text('30 يومًا'), findsOneWidget);
      expectRtlAndNoOverflow(tester);
    });

    testWidgets('pairing QR', (tester) async {
      await pumpArabic(tester, const PairingQrScreen(childId: 'child-1'), arabicApi(), settle: false);
      expect(find.text('إقران جهاز'), findsOneWidget);
      expectRtlAndNoOverflow(tester);
      // Dispose the 1 s countdown timer.
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });

    testWidgets('appearance', (tester) async {
      await pumpArabic(tester, const AppearanceScreen(), arabicApi());
      expect(find.text('المظهر'), findsOneWidget);
      expect(find.text('اللغة'), findsOneWidget);
      expectRtlAndNoOverflow(tester);
    });
  });

  testWidgets('the locale override persists across a tree rebuild', (tester) async {
    final api = arabicApi();
    Widget app() => ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(api)],
          child: Consumer(
            builder: (context, ref, _) {
              final locale = ref.watch(localeProvider);
              return localizedTestApp(
                const AppearanceScreen(),
                locale: locale ?? const Locale('en'),
                textDirection: locale?.languageCode == 'ar' ? TextDirection.rtl : null,
              );
            },
          ),
        );

    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(find.text('Appearance'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('localeSelector')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('العربية').last);
    await tester.pumpAndSettle();
    expect(find.text('المظهر'), findsOneWidget);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(kAppLocaleKey), 'ar');

    // A rebuilt tree means a new ProviderScope/container: the only way it can
    // come back Arabic is the persisted preference.
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(find.text('المظهر'), findsOneWidget);
    expect(find.text('اللغة'), findsOneWidget);
  });

  group('ARB completeness', () {
    Map<String, dynamic> readArb(String name) =>
        jsonDecode(File('lib/l10n/$name').readAsStringSync()) as Map<String, dynamic>;

    Set<String> messageKeys(Map<String, dynamic> arb) =>
        {for (final k in arb.keys) if (!k.startsWith('@')) k};

    // Arabic Bureau ruling on #1758 (12 Dec): the role is «مدير العائلة» everywhere; «مالك العائلة» must not
    // come back in any line, and Latin "OSRA" stays out of running Arabic text.
    test('the Arabic catalogue never says «مالك العائلة» and keeps Latin OSRA to its two ruled places', () {
      final ar = readArb('app_ar.arb');
      final owner = [
        for (final key in messageKeys(ar))
          if ((ar[key] as String).contains('مالك العائلة')) key,
      ];
      expect(owner, isEmpty, reason: 'use «مدير العائلة»');
      final latin = [
        for (final key in messageKeys(ar))
          if ((ar[key] as String).contains('OSRA')) key,
      ];
      expect(latin, unorderedEquals(['appName', 'mfaLoginStepBody']));
      expect(ar['mfaLoginStepBody'], contains('«OSRA»'));
    });

    test('every English message has a non-empty Arabic translation', () {
      final en = readArb('app_en.arb');
      final ar = readArb('app_ar.arb');
      final missing = <String>[];
      final empty = <String>[];
      for (final key in messageKeys(en)) {
        if (!ar.containsKey(key)) {
          missing.add(key);
        } else if ((ar[key] as String?)?.trim().isEmpty ?? true) {
          empty.add(key);
        }
      }
      expect(missing, isEmpty, reason: 'app_ar.arb is missing: ${missing.join(', ')}');
      expect(empty, isEmpty, reason: 'app_ar.arb has empty values: ${empty.join(', ')}');
      expect(messageKeys(ar).difference(messageKeys(en)), isEmpty,
          reason: 'app_ar.arb has keys that app_en.arb does not');
    });

    test('no key is defined twice in either file', () {
      // jsonDecode keeps the LAST duplicate and says nothing, so the two tests above cannot see a
      // repeated key — they read the file through the parser that hides it. Two keys shipped twice
      // (#423): one identical (`familyLoadFailed`), one with two different sentences under one name
      // (`mfaResetWitnessRequired`), where the shadowed definition was the correct failure message.
      final definition = RegExp(r'^  "([^"]+)":', multiLine: true);
      for (final name in ['app_en.arb', 'app_ar.arb']) {
        final seen = <String, int>{};
        for (final m in definition.allMatches(File('lib/l10n/$name').readAsStringSync())) {
          seen.update(m.group(1)!, (n) => n + 1, ifAbsent: () => 1);
        }
        final twice = [for (final e in seen.entries) if (e.value > 1) e.key];
        expect(twice, isEmpty, reason: '$name defines these keys more than once: ${twice.join(', ')}');
      }
    });

    // French puts a space before : ; ? ! » and after «. It must be a no-break space (U+00A0), or the mark can stand
    // alone at the start of a line. Mutants: a normal space in one text; no space before one of them.
    test('French punctuation never starts a line', () {
      final wrong = [
        for (final MapEntry(:key, :value) in readArb('app_fr.arb').entries)
          if (!key.startsWith('@') &&
              value is String &&
              (RegExp('[^\u00a0][;?!»]|«[^\u00a0]').hasMatch(value) || RegExp(r'[^\u00a0]:(?=\s|$)').hasMatch(value)))
            key,
      ];
      expect(wrong, isEmpty);
    });

    test('placeholders match between English and Arabic', () {
      final en = readArb('app_en.arb');
      final ar = readArb('app_ar.arb');
      final placeholder = RegExp(r'\{([A-Za-z][A-Za-z0-9_]*)[,}]');
      for (final key in messageKeys(en)) {
        final enNames = {
          for (final m in placeholder.allMatches(en[key] as String)) m.group(1)!,
        };
        final arNames = {
          for (final m in placeholder.allMatches((ar[key] as String?) ?? '')) m.group(1)!,
        };
        expect(arNames, enNames, reason: 'placeholder mismatch for "$key"');
      }
    });

    test('ring dismissal count uses locale-aware decimal formatting', () {
      final en = readArb('app_en.arb');
      final enMeta = en['@alertBodyRingChildDismissed'] as Map<String, dynamic>;
      final enPlaceholders = enMeta['placeholders'] as Map<String, dynamic>;
      expect(
        enPlaceholders['count']?['format'],
        'decimalPattern',
        reason: 'alertBodyRingChildDismissed count must use decimalPattern so rows never mix digit sets',
      );
      final ar = readArb('app_ar.arb');
      final arMeta = ar['@alertBodyRingChildDismissed'] as Map<String, dynamic>?;
      final arPlaceholders = arMeta?['placeholders'] as Map<String, dynamic>?;
      expect(
        arPlaceholders?['count']?['format'],
        'decimalPattern',
        reason: 'Arabic ring dismissal count must also use decimalPattern',
      );
    });

    test('the four alert-title keys are present and non-empty in both locales', () {
      final en = readArb('app_en.arb');
      final ar = readArb('app_ar.arb');
      const titles = [
        'alertTitleSos',
        'alertTitleBlockedSite',
        'alertTitleDailyLimit',
        'alertTitleGeneric',
      ];
      for (final key in titles) {
        expect(en.containsKey(key), isTrue, reason: 'app_en.arb is missing $key');
        expect(ar.containsKey(key), isTrue, reason: 'app_ar.arb is missing $key');
        expect((en[key] as String).trim(), isNotEmpty, reason: 'app_en.arb $key is empty');
        expect((ar[key] as String).trim(), isNotEmpty, reason: 'app_ar.arb $key is empty');
      }
    });
  });

  /// The fake HTTP layer resolves on a microtask after the first frame, so a provider-backed screen
  /// needs a few pumps before its data is on screen. `coach_test.dart` has the same helper privately.
  Future<void> flushFakeHttp(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// The alerts feed with every category the server can send, so the maintainer
  /// reviews the new Arabic titles in one render instead of taking the mapping's
  /// word for it. Each title is asserted as the feed is scrolled, and the frame
  /// is the same 320×568 RTL one as the other screens.
  group('Alert titles, all 13 server categories (Arabic, 320×568)', () {
    FakeApiClient allCategoriesApi() {
      final now = DateTime.now();
      return FakeApiClient({
        ...standardRoutes(
          // Newest first in the feed, so the scroll below walks
          // [serverAlertCategories] in order. All on one day, so the feed groups
          // them into a single column and every tile is laid out.
          alerts: [
            for (var i = 0; i < serverAlertCategories.length; i++)
              if (serverAlertCategories[i] == 'ring')
                {
                  ...alertJson(
                    'all-$i',
                    'warning',
                    'ring',
                    'SERVER TITLE ring',
                    now.subtract(Duration(minutes: 5 * i)),
                  ),
                  'body': 'The ring ended by itself after 5 minutes.',
                  'metadata': {
                    'state': 'timed_out',
                    'ringId': 'ring-1',
                    'bodyKey': 'alertBodyRingTimedOut',
                    'bodyParams': {'ringId': 'ring-1'},
                  },
                }
              else
                alertJson(
                  'all-$i',
                  serverAlertCategories[i] == 'sos' ? 'critical' : 'warning',
                  serverAlertCategories[i],
                  'SERVER TITLE ${serverAlertCategories[i]}',
                  now.subtract(Duration(minutes: 5 * i)),
                ),
          ],
          unacked: serverAlertCategories.length,
        ),
      });
    }

    testWidgets('every category renders its own Arabic title and label', (tester) async {
      await pumpArabic(tester, const AlertsScreen(), allCategoriesApi());
      await flushFakeHttp(tester);
      await tester.pumpAndSettle();

      final ar = await AppLocalizations.delegate.load(const Locale('ar'));
      var inFrame = 0;
      for (final category in serverAlertCategories) {
        final title = ar.alertTitleFor(category, 'SERVER TITLE $category', isEnglish: false);
        expect(title, isNot(ar.alertTitleGeneric), reason: '"$category" fell through to the generic title');
        // The line under the title is the short label, through the same mapping
        // as the dialog -- render 03's finding was these 11 raw keys.
        // UI/UX Bureau (#760): ring alerts show their localized body sentence in
        // the subtitle instead of the category label.
        final label = ar.alertCategory(category);
        expect(label, isNot(category), reason: '"$category" still renders the raw key');
        if (category == 'ring') {
          expect(
            find.textContaining(ar.alertBodyRingTimedOut),
            findsWidgets,
            reason: '"$category" shows no localized body sentence under its title',
          );
        } else if (category == 'install_request') {
          // Arabic Bureau (#2564): the kind of alert is a name, the title is news.
          expect(label, 'تثبيت تطبيق جديد');
          expect(title, 'تم تثبيت تطبيق جديد');
          // UI/UX Bureau (#2168): the label says the same as the title, so the child's name stands there.
          expect(
            find.textContaining(RegExp('^\u2068[^\u2069]+\u2069 · ')),
            findsWidgets,
            reason: '"$category" shows no name under its title',
          );
        } else {
          expect(
            find.textContaining(RegExp('^${RegExp.escape(label)} · ')),
            findsWidgets,
            reason: '"$category" shows no "$label" label under its title',
          );
        }
        // Every tile is laid out in the feed's single day column, so the finder
        // sees all 13; a frame of 568 px holds only the first five, hence the
        // scroll before the geometry check. That is what makes this the render
        // the maintainer reviews: each title is actually on screen.
        final finder = find.text(title);
        expect(finder, findsOneWidget, reason: '"$category" is missing from the Arabic feed');
        await tester.ensureVisible(finder);
        await tester.pumpAndSettle();
        final rect = tester.getRect(finder);
        expect(rect.top, greaterThanOrEqualTo(0), reason: '"$category" scrolled above the frame');
        expect(rect.bottom, lessThanOrEqualTo(568), reason: '"$category" is not inside the 320x568 frame');
        inFrame++;
      }
      expect(inFrame, serverAlertCategories.length);
      // The server's English title is never what an Arabic parent reads.
      expect(find.textContaining('SERVER TITLE'), findsNothing);
      expectRtlAndNoOverflow(tester);
    });
  });

  /// Search safety was the last screen with hardcoded English (#275). This holds its Arabic form: RTL,
  /// no overflow at 320 px, and the two strings a parent actually reads first.
  group('Search safety in Arabic (#275)', () {
    FakeApiClient searchApi() => FakeApiClient({
          ...standardRoutes(),
          'GET /v1/content/searches': (_) => {
                'items': [
                  {
                    'id': 's-1',
                    'engine': 'google',
                    'query': 'كيف أشتري فيب',
                    'severity': 'warning',
                    'concernTypes': ['substance_use'],
                    'createdAt': DateTime.now().subtract(const Duration(hours: 2)).toIso8601String(),
                  },
                ],
              },
        });

    testWidgets('renders the flagged query in Arabic, RTL, no overflow', (tester) async {
      await pumpArabic(tester, const SearchSafetyScreen(childId: 'child-1'), searchApi());
      await flushFakeHttp(tester);
      await tester.pumpAndSettle();

      expect(find.text('أمان البحث'), findsOneWidget);
      expect(find.text('كيف أشتري فيب'), findsOneWidget);
      // The severity chip is translated rather than an English enum in Latin capitals.
      expect(find.text('تحذير'), findsOneWidget);
      // The engine name stays a brand, but the relative time is translated.
      expect(find.text('Google · قبل ساعتين'), findsOneWidget);
      expect(find.text('عرض التفاصيل'), findsOneWidget);
      expectRtlAndNoOverflow(tester);
    });

    testWidgets('the empty state is translated too', (tester) async {
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/content/searches': (_) => {'items': []},
      });
      await pumpArabic(tester, const SearchSafetyScreen(childId: 'child-1'), api);
      await flushFakeHttp(tester);
      await tester.pumpAndSettle();

      expect(find.text('لم يتم رصد أي عمليات بحث تستدعي الإبلاغ عنها'), findsOneWidget);
      expectRtlAndNoOverflow(tester);
    });
  });

  /// Digest preferences was the next screen still written in English (#277).
  group('Digest preferences in Arabic (#277)', () {
    FakeApiClient digestApi() => FakeApiClient({
          ...standardRoutes(),
          'GET /v1/digests/prefs': (_) => {
                'dailyEmail': true,
                'weeklyEmail': false,
                'pushEnabled': true,
                'emails': ['parent@example.com'],
              },
          'GET /v1/family/me': (_) => {
                'family': {'id': 'fam-1', 'name': 'Demo Family', 'timezone': 'Asia/Dubai', 'timezoneSource': 'parent'},
              },
        });

    testWidgets('renders the switches and labels in Arabic, RTL, no overflow', (tester) async {
      await pumpArabic(tester, const DigestPrefsScreen(), digestApi());
      await flushFakeHttp(tester);
      await tester.pumpAndSettle();

      expect(find.text('تفضيلات الملخّص'), findsOneWidget);
      expect(find.text('ملخّص يومي بالبريد الإلكتروني'), findsOneWidget);
      expect(find.text('الإشعارات الفورية'), findsOneWidget);
      // The buttons sit below the fold at 320x568 and a ListView builds lazily, so they are reached by
      // scrolling -- an assertion that fails without it is testing the viewport, not the copy.
      await tester.scrollUntilVisible(find.text('حفظ التفضيلات'), 150, scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      expect(find.text('حفظ التفضيلات'), findsOneWidget);
      // The send hour and timezone are separate fields, not one run-on line.
      await tester.scrollUntilVisible(find.text('ساعة الإرسال'), -150, scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      expect(find.text('ساعة الإرسال'), findsOneWidget);
      expect(find.text('18:00'), findsOneWidget);
      expectRtlAndNoOverflow(tester);
    });

    testWidgets('a pending digest recipient says the confirmation was sent (roadmap 2.7)', (tester) async {
      // Roadmap 2.7 (osra-security#2): the pending state needs Arabic copy too, and the row must not
      // overflow at 320 px with an email address in it.
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/digests/prefs': (_) => {
              'dailyEmail': true,
              'weeklyEmail': false,
              'pushEnabled': true,
              'emails': ['parent@example.com', 'grandma@example.com'],
              'recipients': [
                {'email': 'parent@example.com', 'status': 'confirmed'},
                {'email': 'grandma@example.com', 'status': 'pending'},
              ],
            },
        'GET /v1/family/me': (_) => {
              'family': {'id': 'fam-1', 'name': 'Demo Family', 'timezone': 'Asia/Dubai', 'timezoneSource': 'parent'},
            },
      });
      await pumpArabic(tester, const DigestPrefsScreen(), api);
      await flushFakeHttp(tester);
      await tester.pumpAndSettle();

      // The rows sit under the switches and the email field, and a ListView builds lazily at 320x568.
      await tester.scrollUntilVisible(
        find.text('أرسلنا رابط التأكيد. لن يصل الملخّص إلى هذا العنوان قبل تأكيده.'),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('أرسلنا رابط التأكيد. لن يصل الملخّص إلى هذا العنوان قبل تأكيده.'), findsOneWidget);
      expect(find.byKey(const ValueKey('digestRecipient-grandma@example.com')), findsOneWidget);
      expectRtlAndNoOverflow(tester);
    });

    testWidgets('a limited Arabic recipient says nothing was sent (#354 review)', (tester) async {
      // The family is at the confirmation cap, so this save mailed nothing. The Arabic row has to say
      // that, not repeat the "confirmation sent" line. Mutant: drop the `isLimited` branch.
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/digests/prefs': (_) => {
              'dailyEmail': true,
              'weeklyEmail': false,
              'pushEnabled': true,
              'emails': ['grandma@example.com'],
              'recipients': [
                {'email': 'grandma@example.com', 'status': 'pending', 'limited': true},
              ],
            },
        'GET /v1/family/me': (_) => {
              'family': {'id': 'fam-1', 'name': 'Demo Family', 'timezone': 'Asia/Dubai', 'timezoneSource': 'parent'},
            },
      });
      await pumpArabic(tester, const DigestPrefsScreen(), api);
      await flushFakeHttp(tester);
      await tester.pumpAndSettle();

      // The Bureau's longer switch titles (#857) push the row further down at 320x568, so scroll to it
      // instead of dragging a fixed distance; the ListView builds lazily.
      await tester.scrollUntilVisible(
        find.text('لم يُرسَل بعد: هناك تأكيدات كثيرة بانتظار الردّ. حاول مرة أخرى غدًا.'),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(
        find.text('لم يُرسَل بعد: هناك تأكيدات كثيرة بانتظار الردّ. حاول مرة أخرى غدًا.'),
        findsOneWidget,
      );
      expect(find.textContaining('أرسلنا رابط التأكيد'), findsNothing);
      expectRtlAndNoOverflow(tester);
    });
  });

  group('Arabic wording approved in #604', () {
    final ar = lookupAppLocalizations(const Locale('ar'));

    test('appName stays OSRA', () {
      expect(ar.appName, 'OSRA');
    });

    test('commandRefusedBackgroundLocation', () {
      expect(
        ar.commandRefusedBackgroundLocation('رن', 'Pixel 7'),
        'لم يُرسل «رن» إلى Pixel 7. إذن الموقع على هذا الجهاز ليس مضبوطًا على «السماح طوال الوقت». افتح تطبيق أسرة للأطفال على Pixel 7 وامنح هذا الإذن ليعمل تحديد الموقع وتنبيهات الأماكن.',
      );
    });

    test('commandRefusedLocationPermission', () {
      expect(
        ar.commandRefusedLocationPermission('رن', 'Pixel 7'),
        'لم يُرسل «رن» إلى Pixel 7: لا يوجد إذن موقع على الجهاز. اطلب من طفلك فتح تطبيق أسرة للأطفال ومنح إذن الموقع.',
      );
    });

    test('commandRefusedLockScreen', () {
      expect(
        ar.commandRefusedLockScreen,
        'لا يمكن تثبيت القفل على جهاز طفلك: فعّل خدمة إمكانية الوصول لتطبيق أسرة للأطفال على ذلك الجهاز.',
      );
    });

    test('commandRefusedWebFilterStart', () {
      expect(
        ar.commandRefusedWebFilterStart,
        'تعذّر بدء إيقاف الإنترنت على جهاز طفلك. افتح تطبيق أسرة للأطفال على ذلك الجهاز وحاول مرة أخرى.',
      );
    });

    test('commandRefusedWebFilter', () {
      expect(ar.commandRefusedWebFilter, 'تصفية الويب غير مُعدّة على جهاز طفلك، لذا لم يتوقف الإنترنت.');
    });

    test('commandRefusedUnsupportedCommand', () {
      expect(ar.commandRefusedUnsupportedCommand, 'يحتاج هذا الأمر إلى إصدار أحدث من تطبيق أسرة للأطفال على جهاز طفلك.');
    });

    test('scanQr', () {
      expect(ar.scanQr, 'امسح رمز QR باستخدام تطبيق أسرة للأطفال على جهاز الطفل.');
    });

    test('pairClaimDataCleared', () {
      expect(
        ar.pairClaimDataCleared,
        'مُسحت بيانات تطبيق أسرة للأطفال على هذا الهاتف، لذلك فقد حمايته. اسمح به فقط إذا كنت تتوقع ذلك.',
      );
    });

    test('appearanceDesc', () {
      expect(ar.appearanceDesc, 'يتبع هذا الجهاز إعدادات النظام. يُطبَّق الوضع الفاتح أو الداكن على تطبيق أسرة فقط.');
    });

    test('languageDesc', () {
      expect(ar.languageDesc, 'يتبع خيار «النظام» لغة هذا الجهاز. اختر لغة لتغييرها في تطبيق أسرة فقط.');
    });

    test('onboardingWelcomeTitle', () {
      expect(ar.onboardingWelcomeTitle, 'مرحبًا بك في تطبيق أسرة');
    });

    test('onboardingPairIntro', () {
      expect(ar.onboardingPairIntro('Alex'), 'افتح تطبيق أسرة للأطفال على هاتف Alex واختر الإقران برمز.');
    });

    test('alertCallBypassNote', () {
      expect(
        ar.alertCallBypassNote,
        'تم حظر تطبيق المكالمات، لكن المكالمة استمرت خلف شاشة الحظر. لا يستطيع تطبيق أسرة للأطفال إنهاء مكالمة تطبيق آخر، لذا تبقى الشاشة محظورة حتى تنتهي المكالمة.',
      );
    });

    test('alertTitleDataCleared', () {
      expect(ar.alertTitleDataCleared, 'مُسحت بيانات تطبيق أسرة للأطفال على أحد الهواتف');
    });

    test('phoneSetupOtherSpaceOther', () {
      expect(ar.phoneSetupOtherSpaceOther, 'في هذا الهاتف مساحة أخرى، وقد لا يصل تطبيق أسرة للأطفال إلى التطبيقات داخلها.');
    });
  });

  /// Pure copy checks for the native-speaker review of the Arabic screen
  /// strings: the changed values, the plural period selectors, and the
  /// alert-title mapping that never falls back to the server's English.
  group('Arabic copy (review of #330)', () {
    Future<AppLocalizations> arabic() => AppLocalizations.delegate.load(const Locale('ar'));

    test('changed values read as the native reviewer approved', () async {
      final ar = await arabic();
      expect(ar.serverLabel, 'الخادم (السيرفر)');
      expect(ar.totalAverage(300, 43), 'الإجمالي: 300 دقيقة · المتوسط: 43 دقيقة يوميًا');
      expect(ar.digestPrefsPushBody, 'إرسال التنبيهات الحرجة كإشعارات فورية');
      // #570: Karim's clone-space sentence (2026-11-11), pinned in both locales.
      expect(
        ar.phoneSetupOtherSpaceClone,
        'هذا الهاتف يحتوي على مساحة أخرى مؤمنة، ربما تتيح هذه المساحة تشغيل أكثر من نسخة من نفس التطبيق، وقد لا يتمكن هذا التطبيق من مراقبتها طالما لم يتم إلغاء هذه الخاصية من قسم الإعدادات الخاصة بالهاتف.',
      );
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      expect(
        en.phoneSetupOtherSpaceClone,
        'This phone has another secure space that may run cloned apps (more than one copy of the same app). OSRA may not be able to monitor it until it is turned off in the phone\'s Settings.',
      );
    });

    test('the screen-time value reads used-then-limit', () async {
      final ar = await arabic();
      expect(ar.screenTimeValue(120, 180), '120 من 180 دقيقة');
    });

    // Mutant: "alerts are kept until the child's data is erased" back in one language. The server deletes them.
    test('the page for withdrawing consent gives the same periods in every language', () {
      for (final locale in AppLocalizations.supportedLocales) {
        final text = lookupAppLocalizations(locale).consentRevokeDataRetention;
        expect(RegExp(r'\d+').allMatches(text).map((m) => m[0]), ['30', '90', '12'], reason: locale.languageCode);
        expect(lookupAppLocalizations(locale).consentRevokeDataErase, contains('14'), reason: locale.languageCode);
      }
    });

    test('the consent warning names the child instead of a dangling لـ', () async {
      final ar = await arabic();
      expect(ar.consentRevokeWarning('أليكس'), startsWith('سيؤدي هذا إلى إيقاف مراقبة أليكس.'));
    });

    test('the digest email field is a short label plus a helper line', () async {
      final ar = await arabic();
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      expect(ar.digestPrefsEmailsLabel, 'عناوين البريد الإلكتروني');
      expect(ar.digestPrefsEmailsHelper, 'يُرسَل الملخّص إلى هذه العناوين.');
      expect(ar.digestPrefsAddEmail, 'إضافة عنوان بريد إلكتروني');
      expect(en.digestPrefsEmailsLabel, 'Digest emails');
      expect(en.digestPrefsEmailsHelper, isNotEmpty);
    });

    test('the period selectors use full Arabic words', () async {
      final ar = await arabic();
      expect(ar.daysShort(7), '7 أيام');
      expect(ar.daysShort(14), '14 يومًا');
      expect(ar.daysShort(30), '30 يومًا');
    });

    /// Arabic plural categories, pinned on the numbers the review named: 3 and
    /// 10 are `few` (دقائق), 11 is `many` and 100 is `other` (both دقيقة).
    test('minutes are pluralized in Arabic, not printed as a fixed noun', () async {
      final ar = await arabic();
      expect(ar.minutesShort(3), '3 دقائق');
      expect(ar.minutesShort(10), '10 دقائق');
      expect(ar.minutesShort(11), '11 دقيقة');
      expect(ar.minutesShort(100), '100 دقيقة');
      expect(ar.minutesShort(1), 'دقيقة واحدة');
      expect(ar.minutesShort(2), 'دقيقتان');
      expect(ar.screenTimeValue(3, 10), '3 من 10 دقائق');
      expect(ar.screenTimeValue(45, 120), '45 من 120 دقيقة');
      expect(ar.liveActivityToday('YouTube', 10), 'YouTube · 10 دقائق اليوم');
      expect(ar.dailyLimit(3), 'الحد اليومي: 3 دقائق');
      expect(ar.weekendLimit(10), 'الحد الأقصى لوقت الشاشة في عطلة نهاية الأسبوع: 10 دقائق');
      expect(ar.totalAverage(11, 100), 'الإجمالي: 11 دقيقة · المتوسط: 100 دقيقة يوميًا');
      expect(ar.totalAverage(3, 10), 'الإجمالي: 3 دقائق · المتوسط: 10 دقائق يوميًا');
      expect(ar.totalOverDays(3, 7), 'الإجمالي: 3 دقائق خلال 7 أيام');
      expect(ar.totalOverDays(11, 30), 'الإجمالي: 11 دقيقة خلال 30 يومًا');
      expect(ar.dayTooltip('2026-10-24', 10), '2026-10-24: 10 دقائق');
      expect(ar.dayTooltip('2026-10-24', 100), '2026-10-24: 100 دقيقة');
    });

    test('alert titles come from the category, never the server text', () async {
      final ar = await arabic();
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      expect(ar.alertTitleFor('sos', 'SOS pressed', isEnglish: false), 'تم الضغط على زر الاستغاثة');
      expect(ar.alertTitleFor('web_threat', 'Blocked site', isEnglish: false), 'موقع محظور');
      expect(ar.alertTitleFor('screen_time_exceeded', 'Daily limit reached', isEnglish: false), 'تم بلوغ الحد اليومي');
      // An unknown category: English keeps the server's own title (it is already
      // English and says more than "Alert"), any other locale shows the generic one.
      expect(ar.alertTitleFor('unknown_category', 'SERVER ENGLISH TITLE', isEnglish: false), 'تنبيه');
      expect(en.alertTitleFor('unknown_category', 'SERVER ENGLISH TITLE', isEnglish: true), 'SERVER ENGLISH TITLE');
      expect(ar.alertTitleGeneric, 'تنبيه');
    });

    test('a tamper alert is titled by its metadata.type: block bypass and data cleared, else the generic one', () async {
      final ar = await arabic();
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      expect(en.alertTitleFor('tamper', 'x', isEnglish: true, tamperType: 'block_bypass'), 'An app got around the block');
      expect(en.alertTitleFor('tamper', 'x', isEnglish: true, tamperType: 'agent_data_cleared'), "OSRA Kids' data was cleared on a phone");
      expect(en.alertTitleFor('tamper', 'x', isEnglish: true, tamperType: 'protection_screen_opened'), en.alertTitleRemovalAttempt);
      expect(en.alertTitleFor('tamper', 'x', isEnglish: true, tamperType: 'some_future_type'), en.alertTitleTamper);
      expect(en.alertTitleFor('tamper', 'x', isEnglish: true), en.alertTitleTamper);
      expect(ar.alertTitleFor('tamper', 'x', isEnglish: false, tamperType: 'block_bypass'), ar.alertTitleBlockBypass);
      expect(ar.alertTitleBlockBypass, isNot(en.alertTitleBlockBypass));
      // The type only refines a tamper alert; another category ignores it.
      expect(en.alertTitleFor('sos', 'x', isEnglish: true, tamperType: 'block_bypass'), en.alertTitleSos);
    });

    // Karim, 23 Nov (#1010): every tamper type an agent or the server sends has its own title in all 7 locales.
    test('every tamper type the agents and the server send has its own title in EN and AR', () async {
      final ar = await arabic();
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      const types = <String>[
        'block_bypass',
        'agent_data_cleared',
        'app_uninstalled',
        'lock_screen_missing',
        'protection_removed_for_uninstall',
        'protection_ended',
        'consent_withdrawn',
        'setup_complete',
        'setup_incomplete',
        'setup_incomplete_permissions',
        'permission_missing',
        'miui_launch_blocked',
        'device_replaced',
        'tray_pipe_create_failed',
        'tray_offline_fallback',
        'restriction_store_write_failed',
        'computer_zone_changed',
        'location_disabled',
        'location_restored',
        'accessibility_restored',
        'battery_exemption_lost',
        'battery_setting_opened',
        'notifications_off',
        'precise_location_off',
        'replaced',
        'device_silent',
        'accessibility',
        'accessibility_off',
        'device_admin_removed',
        'protection_screen_opened',
        'parent_pin_locked',
        'parent_pin_set',
        'parent_pin_count_reset',
        'unlocked_by_parent_pin',
        'content_filter_disconnected',
        'proxy_failed',
        'private_dns_bypass',
        'proxy_disabled',
        'overlay_revoked',
      ];
      for (final t in types) {
        expect(en.alertTitleFor('tamper', 'x', isEnglish: true, tamperType: t), isNot(en.alertTitleTamper), reason: t);
        expect(ar.alertTitleFor('tamper', 'x', isEnglish: false, tamperType: t), isNot(ar.alertTitleTamper), reason: t);
      }
      // #2167: a parent who was finishing the setup read "Protection tampered with". Mutant: the type without a title.
      for (final l10n in [en, ar]) {
        expect(
          l10n.alertTitleFor('tamper', 'x', isEnglish: l10n == en, tamperType: 'setup_incomplete_permissions'),
          l10n.alertTitleSetupIncomplete,
        );
      }
      expect(en.alertTitleFor('tamper', 'Agent updated', isEnglish: true, tamperType: 'replaced'), 'OSRA Kids was updated on a phone');
      expect(ar.alertTitleFor('tamper', 'Agent updated', isEnglish: false, tamperType: 'replaced'), 'تم تحديث تطبيق أسرة للأطفال على أحد الهواتف');
      expect(en.alertTitleFor('tamper', 'x', isEnglish: true, tamperType: 'device_silent'), 'A device stopped reporting');
    });

    // Mutants: rename the list in one language and leave the old name in this sentence; bring back a promise about
    // "educational apps", which no device keeps.
    test('the pause question names the "Always allowed" list as the app does, in every language', () {
      for (final locale in AppLocalizations.supportedLocales) {
        final l10n = lookupAppLocalizations(locale);
        expect(l10n.pauseInternetBody, contains(l10n.alwaysAllowed), reason: locale.languageCode);
      }
      expect(lookupAppLocalizations(const Locale('en')).pauseInternetBody, isNot(contains('Educational')));
    });

    /// The drift guard for the blocking finding: the fixture, the mapping and
    /// the screenshot all use the server's categories, and a category the app
    /// stops mapping renders the generic title — which fails here.
    test('every server alert category has its own title in both locales', () async {
      final ar = await arabic();
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      for (final category in serverAlertCategories) {
        expect(
          en.alertTitleFor(category, 'SERVER TITLE', isEnglish: true),
          isNot(en.alertTitleGeneric),
          reason: 'en "$category" fell through to the generic title',
        );
        final arTitle = ar.alertTitleFor(category, 'SERVER TITLE', isEnglish: false);
        expect(arTitle, isNot(ar.alertTitleGeneric), reason: 'ar "$category" fell through to the generic title');
        expect(arTitle, isNot('SERVER TITLE'), reason: 'ar "$category" leaked the server English title');
      }
      // #1066 parts B+E: app_first_used joins the server enum, so the count moves with it; so do
      // #1646's update_declined and #1811's helpline_visit.
      expect(serverAlertCategories, hasLength(17));
    });

    /// `serverAlertCategories` is a copy of the server's enum, so it is checked
    /// against the server rather than trusted — and every category it names must
    /// reach its own copy twice over: the title above and the short label below
    /// (the review found 11 of 13 labels still printing the raw key). A case
    /// dropped from `alertCategory` or `alertTitleFor` fails here in both
    /// locales before it reaches a screen.
    test('the category list matches InternalAlertSchema', () async {
      final ar = await arabic();
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      final source = File('../../services/api/src/routes/alerts.ts').readAsStringSync();
      final enumBody = RegExp(r'category: z\.enum\(\[(.*?)\]\)', dotAll: true).firstMatch(source);
      expect(enumBody, isNotNull, reason: 'InternalAlertSchema category enum moved or changed shape');
      final fromServer = RegExp(r'"([a-z_]+)"')
          .allMatches(enumBody!.group(1)!)
          .map((m) => m.group(1)!)
          .toList();
      expect(fromServer, serverAlertCategories);
      for (final category in fromServer) {
        expect(en.alertCategory(category), isNot(category), reason: 'en label "$category" fell back to the raw key');
        expect(ar.alertCategory(category), isNot(category), reason: 'ar label "$category" fell back to the raw key');
        expect(
          en.alertTitleFor(category, 'SERVER TITLE', isEnglish: true),
          isNot(category),
          reason: 'en title "$category" fell back to the raw key',
        );
        expect(
          ar.alertTitleFor(category, 'SERVER TITLE', isEnglish: false),
          isNot(category),
          reason: 'ar title "$category" fell back to the raw key',
        );
      }
      // The fallback is still the raw key, so a category newer than the app
      // reads as itself instead of an empty label.
      expect(en.alertCategory('not_a_category'), 'not_a_category');
      expect(ar.alertCategory('not_a_category'), 'not_a_category');

      // #889: device_restarted is emitted by the telemetry route rather than InternalAlertSchema,
      // and must still translate both its chip label and alert title cleanly in EN & AR.
      expect(en.alertCategory('device_restarted'), en.alertCategoryDeviceRestarted);
      expect(ar.alertCategory('device_restarted'), ar.alertCategoryDeviceRestarted);
      expect(ar.alertCategory('device_restarted'), isNot('device_restarted'));
      expect(en.alertTitleFor('device_restarted', 'SERVER', isEnglish: true), en.alertDeviceRestartedTitle);
      expect(ar.alertTitleFor('device_restarted', 'SERVER', isEnglish: false), ar.alertDeviceRestartedTitle);
      expect(ar.alertTitleFor('device_restarted', 'SERVER', isEnglish: false), isNot('SERVER'));
    });

    test('search risk tags are localized, with the raw key only as a fallback', () async {
      final ar = await arabic();
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      expect(ar.searchRiskCategory('substance_use'), 'تعاطي المواد المخدّرة');
      expect(ar.searchRiskCategory('self_harm'), 'إيذاء النفس');
      expect(ar.searchRiskCategory('grooming_risk'), 'استدراج');
      expect(ar.searchRiskCategory('late_night'), 'في وقت متأخر ليلًا');
      expect(en.searchRiskCategory('substance_use'), 'Substance use');
      expect(en.searchRiskCategory('late_night'), 'Late at night');
      expect(en.searchRiskCategory('future_tag'), 'future_tag');
      expect(ar.searchRiskCategory('future_tag'), 'future_tag');
    });

    test('#1637 gambling search risk tag is localized across all 7 OSRA locales', () async {
      final expected = <String, String>{
        'en': 'Gambling',
        'ar': 'المقامرة',
        'fr': 'Jeux d’argent',
        'id': 'Perjudian',
        'ms': 'Perjudian',
        'tr': 'Kumar',
        'ur': 'جوا',
      };
      for (final entry in expected.entries) {
        final loc = await AppLocalizations.delegate.load(Locale(entry.key));
        expect(loc.searchRiskCategory('gambling'), entry.value, reason: 'locale=${entry.key}');
        expect(loc.searchRiskCategory(' GAMBLING '), entry.value, reason: 'trimmed locale=${entry.key}');
      }
    });
  });

  /// Review render 03: at 320px the child-detail app bar clipped "تعديل القواعد"
  /// at the left edge. The action is the same route at every width; only its
  /// shape changes, so this group taps it and lands on the rules editor.
  group('child detail app bar — the rules action at narrow widths', () {
    Future<void> pumpChildDetail(WidgetTester tester, double width) async {
      tester.view.physicalSize = Size(width, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final router = GoRouter(
        initialLocation: '/child/child-1',
        routes: [
          GoRoute(path: '/child/:id', builder: (_, s) => ChildDetailScreen(childId: s.pathParameters['id']!)),
          GoRoute(
            path: '/child/:id/rules',
            builder: (_, s) => RulesEditorScreen(childId: s.pathParameters['id']!),
          ),
        ],
      );
      await tester.pumpWidget(ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(arabicApi())],
        child: MaterialApp.router(
          routerConfig: router,
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => Directionality(textDirection: TextDirection.rtl, child: child!),
        ),
      ));
      await flushFakeHttp(tester);
      await tester.pumpAndSettle();
    }

    /// The action is painted inside the bar, not clipped by its edge.
    void expectInsideAppBar(WidgetTester tester, Finder action) {
      final rect = tester.getRect(action);
      final bar = tester.getRect(find.byType(AppBar).first);
      expect(rect.left, greaterThanOrEqualTo(bar.left), reason: 'the rules action is clipped at the left edge');
      expect(rect.right, lessThanOrEqualTo(bar.right), reason: 'the rules action is clipped at the right edge');
      expect(rect.width, greaterThan(0));
    }

    for (final width in <double>[320, 360, 375, 411]) {
      testWidgets('${width.toInt()}px: the rules button shows its name and opens the rules editor', (tester) async {
        await pumpChildDetail(tester, width);
        // The test font's square letters are wider than real ones, so narrow widths get the menu form here.
        final menu = find.byKey(const ValueKey('childActionsMenu'));
        final compact = menu.evaluate().isNotEmpty;
        if (compact) {
          expectInsideAppBar(tester, menu);
          await tester.tap(menu);
          await tester.pumpAndSettle();
        }
        final action = compact
            ? find.byWidgetPredicate((w) => w is PopupMenuItem<String> && w.value == 'rules')
            : find.byKey(const ValueKey('editRulesButton'));
        expect(action, findsOneWidget);
        expect(find.descendant(of: action, matching: find.text('تعديل القواعد')), findsOneWidget);
        if (!compact) expectInsideAppBar(tester, action);
        expect(drainExceptions(tester), isEmpty);

        await tester.tap(action);
        await tester.pumpAndSettle();
        expect(find.byType(RulesEditorScreen), findsOneWidget);
      });
    }
  });
}
