import 'dart:async';

import 'package:familyshield_parent/features/onboarding/setup_monitoring_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:familyshield_parent/features/social/social_screen.dart'
    show kSocialApps;
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'social_app_fixtures.dart';

/// Play decision 14 A — the monitored-apps step in setup.
///
/// The three facts this suite exists for: **installed apps start ticked, with Select all for the full catalog**,
/// **the list is the same one the rules screen edits** (no second source of truth), and **the
/// consent numbers are on screen** (90-day excerpts, 12-month alerts), because a parent cannot consent to
/// something the screen does not say.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);

  Future<void> pump(
    WidgetTester tester, {
    String? childId = 'child-1',
    Locale locale = const Locale('en'),
    Set<String>? installedKeys,
    double? textScale,
    bool frameBoundary = false,
    bool withIcons = false,
    Map<String, bool>? socialMonitoring,
    Future<Object?>? deferredRules,
  }) async {
    tester.view.physicalSize =
        textScale == null ? const Size(1200, 2400) : const Size(320, 1400);
    tester.view.devicePixelRatio = 1.0;
    if (textScale != null)
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) {
        if (deferredRules != null) return FakeDeferred(deferredRules);
        return ruleSetPayload('child-1', socialMonitoring: socialMonitoring);
      },
      'GET /v1/devices/dev-1/apps': (_) =>
          installedAppsPayload(apps: socialInventory(installedKeys, withIcons)),
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: MaterialApp(
        theme: withFrameFonts(AppTheme.light),
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: frameBoundary
            ? RepaintBoundary(
                key: const ValueKey('frameRoot'),
                child: SetupMonitoringScreen(childId: childId),
              )
            : SetupMonitoringScreen(childId: childId),
      ),
    ));
    if (deferredRules == null) {
      await tester.pumpAndSettle();
    } else {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }
  }

  testWidgets('every supported app is offered, and every one starts ticked',
      (tester) async {
    await pump(tester);
    for (final app in kSocialApps) {
      final tile = tester.widget<CheckboxListTile>(
        find.byKey(ValueKey('setupMonitoring_${app.appKey}')),
      );
      expect(tile.value, isTrue,
          reason: '${app.appKey} must start ON, the product default');
    }
    expect(find.byType(CheckboxListTile), findsNWidgets(kSocialApps.length));
  });

  testWidgets('the list is the rules screen\'s list, not a copy',
      (tester) async {
    // `kSocialApps` is imported by both screens; a copy here would drift the moment an app is added there.
    expect(kSocialApps.map((a) => a.appKey).toList(), [
      'whatsapp',
      'instagram',
      'tiktok',
      'snapchat',
      'twitter',
      'discord',
      'roblox',
      'line',
      'youtube',
      'telegram',
      'reddit',
      'messenger',
      'facebook',
      'facebook_lite'
    ]);
  });

  testWidgets(
      'a new child with no stored X choice preselects installed apps only',
      (tester) async {
    await pump(tester, installedKeys: {'whatsapp', 'youtube'});
    await tester.tap(find.text('Not on Alex\'s phone (12)'));
    await tester.pumpAndSettle();
    for (final app in kSocialApps
        .where((app) => !{'whatsapp', 'youtube'}.contains(app.appKey))) {
      expect(
        tester
            .widget<CheckboxListTile>(
                find.byKey(ValueKey('setupMonitoring_${app.appKey}')))
            .value,
        isFalse,
        reason:
            '${app.appKey} is not installed and has no explicit stored choice',
      );
    }
  });

  testWidgets(
      'the uniform all-ON server default does not force uninstalled X (#1142)',
      (tester) async {
    // Mutant: applying twitter=true from the server default selects an app that is not installed,
    // undoing Play decision 14 A's installed-app preselection.
    await pump(
      tester,
      installedKeys: {'whatsapp', 'youtube'},
      socialMonitoring: {for (final app in kSocialApps) app.appKey: true},
    );
    await tester.tap(find.text('Not on Alex\'s phone (12)'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<CheckboxListTile>(
              find.byKey(const ValueKey('setupMonitoring_twitter')))
          .value,
      isFalse,
    );
    expect(
      tester
          .widget<CheckboxListTile>(
              find.byKey(const ValueKey('setupMonitoring_whatsapp')))
          .value,
      isTrue,
    );

    // #1470: a map stored under the 13-key catalog (Facebook Lite absent) is still the uniform
    // default, so the new app's absence must not become an explicit X choice.
    await pump(
      tester,
      installedKeys: {'whatsapp', 'youtube'},
      socialMonitoring: {
        for (final app in kSocialApps)
          if (app.appKey != 'facebook_lite') app.appKey: true,
      },
    );
    await tester.tap(find.text('Not on Alex\'s phone (12)'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<CheckboxListTile>(
              find.byKey(const ValueKey('setupMonitoring_twitter')))
          .value,
      isFalse,
      reason:
          'the legacy 13-key all-ON default stays uniform after #1470 added the 14th app',
    );

    // #1470 / Kimi's verification: a sparse `{twitter: true}` is an explicit parental choice, not the
    // uniform default. It must survive even though X is not installed.
    await pump(
      tester,
      installedKeys: {'whatsapp', 'youtube'},
      socialMonitoring: {'twitter': true},
    );
    await tester.tap(find.text('Not on Alex\'s phone (12)'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<CheckboxListTile>(
              find.byKey(const ValueKey('setupMonitoring_twitter')))
          .value,
      isTrue,
      reason: 'a sparse all-true map is the parent\'s explicit X choice, not the server default',
    );
  });

  for (final selectAll in [false, true]) {
    testWidgets(
        'late rules cannot overwrite ${selectAll ? 'Select all' : 'an explicit X choice'}',
        (tester) async {
      final rules = Completer<Object?>();
      await pump(
        tester,
        installedKeys: {'whatsapp', 'youtube'},
        deferredRules: rules.future,
      );
      await tester.tap(find.text('Not on Alex\'s phone (12)'));
      await tester.pumpAndSettle();
      if (selectAll) {
        await tester.tap(find.text('Select all'));
      } else {
        await tester.tap(find.byKey(const ValueKey('setupMonitoring_twitter')));
      }
      await tester.pumpAndSettle();
      expect(
          tester
              .widget<CheckboxListTile>(
                  find.byKey(const ValueKey('setupMonitoring_twitter')))
              .value,
          isTrue);

      rules.complete(
          ruleSetPayload('child-1', socialMonitoring: {'twitter': false}));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<CheckboxListTile>(
                find.byKey(const ValueKey('setupMonitoring_twitter')))
            .value,
        isTrue,
        reason: 'the parent acted before the server response arrived',
      );
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets(
      'only installed apps are preselected and Select all selects the whole catalog',
      (tester) async {
    await pump(tester, installedKeys: {'whatsapp', 'youtube'});
    expect(
        tester
            .widget<CheckboxListTile>(
                find.byKey(const ValueKey('setupMonitoring_whatsapp')))
            .value,
        isTrue);
    expect(tester.widget<Text>(find.text('WhatsApp')).maxLines, 1);
    expect(tester.widget<Text>(find.text('WhatsApp')).overflow,
        TextOverflow.ellipsis);
    expect(
        tester
            .widget<CheckboxListTile>(
                find.byKey(const ValueKey('setupMonitoring_youtube')))
            .value,
        isTrue);
    expect(
        find.byKey(const ValueKey('setupMonitoring_instagram')), findsNothing);
    expect(find.text('Not on Alex\'s phone (12)'), findsOneWidget);

    await tester.tap(find.text('Select all'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Not on Alex\'s phone (12)'));
    await tester.pumpAndSettle();
    for (final app in kSocialApps) {
      final tile = tester.widget<CheckboxListTile>(
          find.byKey(ValueKey('setupMonitoring_${app.appKey}')));
      expect(tile.value, isTrue,
          reason: '${app.appKey} must be selected by Select all');
    }

    await tester.tap(find.byKey(const ValueKey('setupMonitoring_reddit')));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<CheckboxListTile>(
                find.byKey(const ValueKey('setupMonitoring_reddit')))
            .value,
        isFalse);
  });

  testWidgets(
      'onboarding honors canonical twitter before legacy x and legacy x when canonical is absent',
      (tester) async {
    final cases = <({Map<String, bool> monitoring, bool expected})>[
      (monitoring: {'twitter': false, 'x': true}, expected: false),
      (monitoring: {'twitter': true, 'x': false}, expected: true),
      (monitoring: {'x': false}, expected: false),
    ];
    for (final entry in cases) {
      await pump(tester, socialMonitoring: entry.monitoring);
      expect(
        tester
            .widget<CheckboxListTile>(
                find.byKey(const ValueKey('setupMonitoring_twitter')))
            .value,
        entry.expected,
        reason: 'rule map ${entry.monitoring} must control X in onboarding',
      );
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('the consent sentence carries the retention numbers',
      (tester) async {
    await pump(tester);
    expect(find.textContaining('90 days'), findsOneWidget);
    expect(find.textContaining('12 months'), findsOneWidget);
  });

  testWidgets('unticking one leaves the others ticked', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const ValueKey('setupMonitoring_whatsapp')));
    await tester.pumpAndSettle();
    final whatsapp = tester.widget<CheckboxListTile>(
        find.byKey(const ValueKey('setupMonitoring_whatsapp')));
    final instagram = tester.widget<CheckboxListTile>(
        find.byKey(const ValueKey('setupMonitoring_instagram')));
    expect(whatsapp.value, isFalse);
    expect(instagram.value, isTrue,
        reason: 'unticking one app must not clear the rest');
  });

  testWidgets(
      'it PATCHes only socialMonitoring, so nothing else the child has is replaced (#587 review)',
      (tester) async {
    // The bug this row exists for: a PUT of a locally-built `RuleSet` wiped the server's 13 default blocked
    // web categories and the 300-minute weekend limit, because a child paired one screen ago has no loaded
    // ruleset and `const RuleSet()` was sent in its place.
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/devices/dev-1/apps': (_) =>
          installedAppsPayload(apps: socialInventory()),
      'PATCH /v1/rules/child-1': (req) => {'ok': true},
    });
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const SetupMonitoringScreen(childId: 'child-1'),
      ),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('setupMonitoring_instagram')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('setupMonitoringContinue')));
    await tester.pumpAndSettle();

    final rules = api.requests
        .where((r) => r.path.contains('/v1/rules/') && r.method != 'GET')
        .toList();
    expect(rules, hasLength(1));
    expect(rules.single.method, 'PATCH',
        reason: 'a PUT replaces fields this screen never read');
    final body = rules.single.body;
    expect(body.keys, ['socialMonitoring'],
        reason: 'only the key this screen owns may travel');
    final map = Map<String, dynamic>.from(body['socialMonitoring'] as Map);
    expect(map['instagram'], isFalse, reason: 'the app the parent unticked');
    expect(map['whatsapp'], isTrue, reason: 'the apps the parent left ticked');
    expect(map, hasLength(kSocialApps.length),
        reason: 'the server replaces the whole map');
  });

  testWidgets(
      'the Arabic copy renders, so the step is not English-only on an Arabic phone',
      (tester) async {
    await pump(tester, locale: const Locale('ar'));
    // Karim's approved copy, 2026-11-12 09:26Z (Arabic Language Bureau, #604).
    expect(
        find.text('أي التطبيقات تريد أن يراقبها تطبيق أسرة؟'), findsOneWidget);
    expect(find.text('متابعة'), findsOneWidget);
  });

  for (final locale in [const Locale('en'), const Locale('ar')]) {
    testWidgets(
        'the full question wraps in the body below a short app bar in ${locale.languageCode}',
        (tester) async {
      await pump(tester, locale: locale, textScale: 2.0);
      final appBar = tester.widget<AppBar>(find.byType(AppBar));
      final title = appBar.title! as Text;
      expect(title.data,
          locale.languageCode == 'ar' ? 'تطبيقات التواصل' : 'Social apps');
      expect(
        find.descendant(
          of: find.byType(ListView),
          matching: find.text(locale.languageCode == 'ar'
              ? 'أي التطبيقات تريد أن يراقبها تطبيق أسرة؟'
              : 'Which apps should OSRA watch for you?'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }

  for (final locale in [const Locale('en'), const Locale('ar')]) {
    testWidgets(
        'onboarding monitoring fits 320 px at 200% text in ${locale.languageCode}',
        (tester) async {
      await pump(
        tester,
        locale: locale,
        installedKeys: {'whatsapp', 'youtube'},
        textScale: 2.0,
        frameBoundary: true,
        withIcons: true,
      );
      final selectAllText =
          locale.languageCode == 'ar' ? 'تحديد الكل' : 'Select all';
      await tester.scrollUntilVisible(find.text(selectAllText), 200);
      await tester.pumpAndSettle();
      expect(find.text(selectAllText), findsOneWidget);
      for (final appKey in ['whatsapp', 'youtube']) {
        final image = tester.widget<Image>(find.descendant(
          of: find.byKey(ValueKey('setupMonitoring_$appKey')),
          matching: find.byType(Image),
        ));
        expect(image.image, isA<MemoryImage>(),
            reason: '$appKey must render its reported launcher icon');
      }
      if (locale.languageCode == 'ar') {
        expect(find.textContaining('غير مثبّتة على هاتف'), findsOneWidget);
        expect(find.text('التعليقات والمحادثات'), findsOneWidget);
      } else {
        expect(find.text('Not on Alex\'s phone (12)'), findsOneWidget);
        expect(find.text('Comments and chats'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
      await maybeCaptureFrame(
          tester, 'onboarding-${locale.languageCode}-320-200.png');
    });
  }

  testWidgets(
      'with no child id the step still lets the parent through, rather than blocking setup',
      (tester) async {
    // Onboarding must not dead-end on a missing parameter: the step is a choice, not a gate.
    await pump(tester, childId: null);
    expect(
        find.byKey(const ValueKey('setupMonitoringContinue')), findsOneWidget);
  });

  testWidgets(
      'when a newly paired phone has not uploaded an app inventory yet, defaults stay ON and can be toggled off (#1156)',
      (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => ruleSetPayload('child-1'),
      'GET /v1/devices/dev-1/apps': (_) => {'apps': [], 'version': 1},
      'PATCH /v1/rules/child-1': (_) => {'ok': true},
    });
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: MaterialApp(
        theme: withFrameFonts(AppTheme.light),
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const SetupMonitoringScreen(childId: 'child-1'),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('setupMonitoringNotInstalledGroup')),
        findsNothing);
    for (final app in kSocialApps) {
      expect(
        tester
            .widget<CheckboxListTile>(
                find.byKey(ValueKey('setupMonitoring_${app.appKey}')))
            .value,
        isTrue,
        reason: '${app.appKey} must stay ON by default before inventory arrives',
      );
    }

    await tester.tap(find.byKey(const ValueKey('setupMonitoring_tiktok')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('setupMonitoringContinue')));
    await tester.pumpAndSettle();

    final patches = api.calls('PATCH', '/v1/rules/child-1');
    expect(patches, hasLength(1));
    final map =
        Map<String, dynamic>.from(patches.single.body['socialMonitoring'] as Map);
    expect(map['tiktok'], isFalse);
    expect(map['whatsapp'], isTrue);
  });

  testWidgets(
      'F1: Continue stays disabled while installed apps are loading or errored so an empty map is never PATCHed (#1591)',
      (tester) async {
    // Mutant: leaving Continue enabled while inventory is pending lets a quick tap PATCH all 14 apps = false.
    final deferredApps = Completer<Object?>();
    final loadingApi = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => ruleSetPayload('child-1'),
      'GET /v1/devices/dev-1/apps': (_) => FakeDeferred(deferredApps.future),
      'PATCH /v1/rules/child-1': (_) => {'ok': true},
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(loadingApi)],
      child: MaterialApp(
        theme: withFrameFonts(AppTheme.light),
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const SetupMonitoringScreen(childId: 'child-1'),
      ),
    ));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    final btnLoading = tester.widget<FilledButton>(
        find.byKey(const ValueKey('setupMonitoringContinue')));
    expect(btnLoading.onPressed, isNull,
        reason: 'Continue must stay disabled while inventory is loading');
    expect(loadingApi.calls('PATCH', '/v1/rules/child-1'), isEmpty);

    // Error state must also keep Continue disabled.
    final errorApi = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => ruleSetPayload('child-1'),
      'GET /v1/devices/dev-1/apps': (_) => FakeHttpError(500, {'error': 'boom'}),
      'PATCH /v1/rules/child-1': (_) => {'ok': true},
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(errorApi)],
      child: MaterialApp(
        theme: withFrameFonts(AppTheme.light),
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const SetupMonitoringScreen(childId: 'child-1'),
      ),
    ));
    await tester.pumpAndSettle();
    final btnError = tester.widget<FilledButton>(
        find.byKey(const ValueKey('setupMonitoringContinue')));
    expect(btnError.onPressed, isNull,
        reason: 'Continue must stay disabled when inventory fails to load');
    expect(errorApi.calls('PATCH', '/v1/rules/child-1'), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'F2: late rulesProvider arrival when inventory is empty does not overwrite an early non-Twitter opt-out (#1591)',
      (tester) async {
    // Mutant: tracking only twitter in _xChoiceInitialized lets late rulesProvider re-tick instagram.
    final deferredRules = Completer<Object?>();
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => FakeDeferred(deferredRules.future),
      'GET /v1/devices/dev-1/apps': (_) => {'apps': [], 'version': 1},
    });
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: MaterialApp(
        theme: withFrameFonts(AppTheme.light),
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const SetupMonitoringScreen(childId: 'child-1'),
      ),
    ));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    await tester.tap(find.byKey(const ValueKey('setupMonitoring_instagram')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<CheckboxListTile>(
              find.byKey(const ValueKey('setupMonitoring_instagram')))
          .value,
      isFalse,
    );

    deferredRules.complete(ruleSetPayload('child-1', socialMonitoring: {
      for (final a in kSocialApps) a.appKey: true,
    }));
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<CheckboxListTile>(
              find.byKey(const ValueKey('setupMonitoring_instagram')))
          .value,
      isFalse,
      reason: 'the parent already opted out of Instagram before rules arrived',
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'F3: SetupMonitoringScreen(childId: null) resolving persisted childId preselects installed apps only (#1591)',
      (tester) async {
    // Mutant: pre-seeding all 14 apps whenever widget.childId == null leaves uninstalled apps ticked.
    SharedPreferences.setMockInitialValues({
      kOnboardingCompleteKey: false,
      kOnboardingStepKey: 'monitoring',
      kOnboardingChildIdKey: 'child-1',
    });
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => ruleSetPayload('child-1'),
      'GET /v1/devices/dev-1/apps': (_) =>
          installedAppsPayload(apps: socialInventory({'whatsapp'})),
    });
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: MaterialApp(
        theme: withFrameFonts(AppTheme.light),
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const SetupMonitoringScreen(childId: null),
      ),
    ));
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<CheckboxListTile>(
              find.byKey(const ValueKey('setupMonitoring_whatsapp')))
          .value,
      isTrue,
    );
    await tester.tap(find.text('Not on Alex\'s phone (13)'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<CheckboxListTile>(
              find.byKey(const ValueKey('setupMonitoring_instagram')))
          .value,
      isFalse,
      reason: 'uninstalled apps must remain unticked when childId resolves from onboardingProvider',
    );
  });

  testWidgets(
      'empty inventory: unticking X before late stored rules arrive still preserves stored Instagram opt-out (#1591)',
      (tester) async {
    // Mutant: sharing _xChoiceInitialized across the no-inventory branch lets
    // _setSelected('twitter', false) skip stored pre-inventory rules and turn Instagram back ON.
    final deferredRules = Completer<Object?>();
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => FakeDeferred(deferredRules.future),
      'GET /v1/devices/dev-1/apps': (_) => {'apps': [], 'version': 1},
      'PATCH /v1/rules/child-1': (_) => {'ok': true},
    });
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: MaterialApp(
        theme: withFrameFonts(AppTheme.light),
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const SetupMonitoringScreen(childId: 'child-1'),
      ),
    ));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    await tester.tap(find.byKey(const ValueKey('setupMonitoring_twitter')));
    await tester.pumpAndSettle();

    deferredRules.complete(ruleSetPayload('child-1', socialMonitoring: {
      for (final a in kSocialApps) a.appKey: a.appKey != 'instagram',
    }));
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<CheckboxListTile>(
              find.byKey(const ValueKey('setupMonitoring_twitter')))
          .value,
      isFalse,
    );
    expect(
      tester
          .widget<CheckboxListTile>(
              find.byKey(const ValueKey('setupMonitoring_instagram')))
          .value,
      isFalse,
      reason: 'stored Instagram opt-out must apply even after X was toggled early',
    );

    await tester.tap(find.byKey(const ValueKey('setupMonitoringContinue')));
    await tester.pumpAndSettle();

    final patches = api.calls('PATCH', '/v1/rules/child-1');
    expect(patches, hasLength(1));
    final sm = (patches.single.body as Map)['socialMonitoring'] as Map;
    expect(sm['twitter'], isFalse);
    expect(sm['instagram'], isFalse);
    expect(sm['whatsapp'], isTrue);
    await tester.pumpWidget(const SizedBox());
  });
}
