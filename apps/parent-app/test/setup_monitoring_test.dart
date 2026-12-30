import 'dart:async';

import 'package:familyshield_parent/features/onboarding/setup_monitoring_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:familyshield_parent/features/social/social_screen.dart'
    show kSocialApps;
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:familyshield_parent/widgets/fitting_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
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

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets('app names are whole on a small phone at 200 % text ($locale)',
        (tester) async {
      await pump(tester, locale: locale, textScale: 2);
      for (final app in kSocialApps) {
        // Not the app's letter tile, which also reads "X" for X (#2563).
        final name = find.descendant(
          of: find.descendant(
            of: find.byKey(ValueKey('setupMonitoring_${app.appKey}')),
            matching: find.byType(WholeWordText),
          ),
          matching: find.text(app.label),
        );
        await tester.scrollUntilVisible(name, 200,
            scrollable: find.byType(Scrollable).first);
        final text = tester.renderObject<RenderParagraph>(
            find.descendant(of: name, matching: find.byType(RichText)));
        expect(text.didExceedMaxLines, isFalse, reason: '${app.label} ends in "…"');
        expect(text.overflow, isNot(TextOverflow.ellipsis), reason: app.label);
        // No word is broken: every word stands in one box.
        for (final word in RegExp(r'[^ ]+').allMatches(app.label)) {
          final tops = text
              .getBoxesForSelection(TextSelection(
                  baseOffset: word.start, extentOffset: word.end))
              .map((box) => box.top.round())
              .toSet();
          expect(tops, hasLength(1), reason: '"${word[0]}" is split');
        }
      }
    });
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
    // A name is never cut off, it goes on to a second line.
    expect(tester.widget<Text>(find.text('WhatsApp')).maxLines, isNull);
    expect(tester.widget<Text>(find.text('WhatsApp')).overflow, isNull);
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
    expect(body.keys, ['socialMonitoring', 'expectedRulesVersion', 'socialMonitoringSelection'],
        reason: 'only the key this screen owns may travel, with the version it was made on');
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

  group('#1856 / #1882: Parent setup in_app_search disclosure', () {
    /// Real 14-key API map shape from `services/api/src/lib/defaultRules.ts` (includes `sms` and
    /// `in_app_search`; omits `facebook` and `facebook_lite`, per #1882#7700893926).
    Map<String, bool> apiSocialMap({bool? inAppSearch}) => {
          'sms': true,
          'whatsapp': true,
          'instagram': true,
          'snapchat': true,
          'tiktok': true,
          'discord': true,
          'youtube': true,
          'telegram': true,
          'messenger': true,
          'twitter': true,
          'reddit': true,
          'roblox': true,
          'line': true,
          if (inAppSearch != null) 'in_app_search': inAppSearch,
        };

    testWidgets(
        'new child profile (in_app_search=true) shows disclosure above app list and keeps PATCH unchanged',
        (tester) async {
      // Mutant: hiding the disclosure card, placing it below the app list, or adding `in_app_search`
      // to the PATCH body fails this test.
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/rules/child-1': (_) => ruleSetPayload(
              'child-1',
              socialMonitoring: apiSocialMap(inAppSearch: true),
            ),
        'GET /v1/devices/dev-1/apps': (_) =>
            installedAppsPayload(apps: socialInventory({'whatsapp', 'youtube'}, false)),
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

      final disclosure =
          find.byKey(const ValueKey('setupMonitoringInAppSearchDisclosure'));
      expect(disclosure, findsOneWidget);
      expect(find.text('Searches in other apps'), findsOneWidget);
      expect(
        find.text(
            'Check searches in apps like games, video and shopping apps. Maps, banking, health and helpline apps are never checked.'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<Text>(
                find.byKey(const ValueKey('setupMonitoringInAppSearchState')))
            .data,
        'Checking',
      );
      expect(
        find.text(
            'On for this profile. You can change this any time in Social monitoring.'),
        findsOneWidget,
      );
      // Must appear ABOVE the social app selection controls.
      expect(
        tester.getTopLeft(disclosure).dy,
        lessThan(tester
            .getTopLeft(find.byKey(const ValueKey('setupMonitoringSelectAll')))
            .dy),
      );
      // Strictly separate from app selection controls (no checkbox or switch inside the disclosure card).
      expect(
        find.descendant(of: disclosure, matching: find.byType(CheckboxListTile)),
        findsNothing,
      );
      expect(
        find.descendant(of: disclosure, matching: find.byType(Switch)),
        findsNothing,
      );

      await tester.tap(find.byKey(const ValueKey('setupMonitoringSelectAll')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('setupMonitoringContinue')));
      await tester.pumpAndSettle();

      final patches = api.calls('PATCH', '/v1/rules/child-1');
      expect(patches, hasLength(1));
      final sm = Map<String, dynamic>.from(
          (patches.single.body as Map)['socialMonitoring'] as Map);
      expect(sm.containsKey('in_app_search'), isFalse,
          reason: 'PATCH contract must remain the 14 kSocialApps keys only');
      expect(sm.keys.toSet(), kSocialApps.map((a) => a.appKey).toSet());
    });

    for (final entry in <String, ({Map<String, bool> map, bool expectedOn})>{
      'existing explicit ON': (
        map: apiSocialMap(inAppSearch: true),
        expectedOn: true,
      ),
      'existing explicit OFF': (
        map: apiSocialMap(inAppSearch: false),
        expectedOn: false,
      ),
      'missing legacy key': (
        map: apiSocialMap(inAppSearch: null),
        expectedOn: false,
      ),
    }.entries) {
      testWidgets('${entry.key} shows exact loaded state without inferring ON',
          (tester) async {
        // Mutant: defaulting missing `in_app_search` to true fails the missing-legacy-key case.
        await pump(
          tester,
          installedKeys: {'whatsapp', 'youtube'},
          socialMonitoring: entry.value.map,
        );
        expect(
          tester
              .widget<Text>(
                  find.byKey(const ValueKey('setupMonitoringInAppSearchState')))
              .data,
          entry.value.expectedOn ? 'Checking' : 'Off',
        );
        expect(
          find.text(entry.value.expectedOn
              ? 'On for this profile. You can change this any time in Social monitoring.'
              : 'Off for this profile. You can change this any time in Social monitoring.'),
          findsOneWidget,
        );
      });
    }

    testWidgets(
        'pending rules keep Continue disabled against quick tap while app selection stays editable',
        (tester) async {
      // Mutant: leaving Continue enabled when inventory resolves before rules lets a quick tap
      // submit without ever disclosing the loaded in_app_search setting (#1882#7700893926).
      final deferredRules = Completer<Object?>();
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/rules/child-1': (_) => FakeDeferred(deferredRules.future),
        'GET /v1/devices/dev-1/apps': (_) =>
            installedAppsPayload(apps: socialInventory({'whatsapp', 'youtube'}, false)),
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

      // Inventory has loaded, rules are still pending: neutral loading state, NEVER infer ON.
      expect(find.byKey(const ValueKey('setupMonitoringInAppSearchLoading')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('setupMonitoringInAppSearchState')),
          findsNothing);
      expect(
        tester
            .widget<FilledButton>(
                find.byKey(const ValueKey('setupMonitoringContinue')))
            .onPressed,
        isNull,
        reason: 'Continue must stay disabled while rules are pending',
      );
      // Quick tap must not submit.
      await tester.tap(find.byKey(const ValueKey('setupMonitoringContinue')),
          warnIfMissed: false);
      await tester.pump();
      expect(api.calls('PATCH', '/v1/rules/child-1'), isEmpty);

      // App selections stay editable while waiting for rules.
      await tester.tap(find.byKey(const ValueKey('setupMonitoring_whatsapp')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<CheckboxListTile>(
                find.byKey(const ValueKey('setupMonitoring_whatsapp')))
            .value,
        isFalse,
      );

      // Once rules arrive, disclosure shows exact state and Continue enables.
      deferredRules.complete(ruleSetPayload('child-1',
          socialMonitoring: apiSocialMap(inAppSearch: true)));
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<Text>(
                find.byKey(const ValueKey('setupMonitoringInAppSearchState')))
            .data,
        'Checking',
      );
      expect(
        tester
            .widget<FilledButton>(
                find.byKey(const ValueKey('setupMonitoringContinue')))
            .onPressed,
        isNotNull,
      );

      await tester.tap(find.byKey(const ValueKey('setupMonitoringContinue')));
      await tester.pumpAndSettle();
      final patches = api.calls('PATCH', '/v1/rules/child-1');
      expect(patches, hasLength(1));
      final sm = Map<String, dynamic>.from(
          (patches.single.body as Map)['socialMonitoring'] as Map);
      expect(sm['whatsapp'], isFalse);
      expect(sm.containsKey('in_app_search'), isFalse);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
        'rules load error blocks Continue and recovers cleanly via Retry',
        (tester) async {
      // Mutant: ignoring rules error lets Continue proceed without disclosure or leaves no recovery path.
      var failRules = true;
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/rules/child-1': (_) {
          if (failRules) return FakeHttpError(500, {'error': 'rules_down'});
          return ruleSetPayload('child-1',
              socialMonitoring: apiSocialMap(inAppSearch: false));
        },
        'GET /v1/devices/dev-1/apps': (_) =>
            installedAppsPayload(apps: socialInventory({'whatsapp'}, false)),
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

      expect(find.byKey(const ValueKey('setupMonitoringInAppSearchError')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('setupMonitoringInAppSearchRetry')),
          findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
                find.byKey(const ValueKey('setupMonitoringContinue')))
            .onPressed,
        isNull,
      );

      failRules = false;
      await tester
          .tap(find.byKey(const ValueKey('setupMonitoringInAppSearchRetry')));
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<Text>(
                find.byKey(const ValueKey('setupMonitoringInAppSearchState')))
            .data,
        'Off',
      );
      expect(
        tester
            .widget<FilledButton>(
                find.byKey(const ValueKey('setupMonitoringContinue')))
            .onPressed,
        isNotNull,
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
        'refresh with stale rules disables Continue and hides stale ON until fresh rules arrive',
        (tester) async {
      // Mutant: checking only `rules.hasValue` without `!rules.isRefreshing && !rules.isLoading`
      // keeps Continue enabled and shows stale ON during refresh.
      var requestCount = 0;
      final secondLoad = Completer<Object?>();
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/rules/child-1': (_) {
          requestCount += 1;
          if (requestCount == 1) {
            return ruleSetPayload('child-1',
                socialMonitoring: apiSocialMap(inAppSearch: true));
          }
          return FakeDeferred(secondLoad.future);
        },
        'GET /v1/devices/dev-1/apps': (_) =>
            installedAppsPayload(apps: socialInventory({'whatsapp'}, false)),
      });
      final container = ProviderContainer(
        overrides: [apiClientProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: withFrameFonts(AppTheme.light),
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const SetupMonitoringScreen(childId: 'child-1'),
        ),
      ));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Text>(
                find.byKey(const ValueKey('setupMonitoringInAppSearchState')))
            .data,
        'Checking',
      );

      // Invalidate rulesProvider while screen is visible (stale AsyncData carried while refreshing).
      container.invalidate(rulesProvider('child-1'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byKey(const ValueKey('setupMonitoringInAppSearchLoading')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('setupMonitoringInAppSearchState')),
          findsNothing);
      expect(
        tester
            .widget<FilledButton>(
                find.byKey(const ValueKey('setupMonitoringContinue')))
            .onPressed,
        isNull,
        reason: 'stale data during refresh must not enable Continue',
      );

      secondLoad.complete(ruleSetPayload('child-1',
          socialMonitoring: apiSocialMap(inAppSearch: false)));
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<Text>(
                find.byKey(const ValueKey('setupMonitoringInAppSearchState')))
            .data,
        'Off',
      );
      expect(
        tester
            .widget<FilledButton>(
                find.byKey(const ValueKey('setupMonitoringContinue')))
            .onPressed,
        isNotNull,
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
        'switching children resets disclosure and blocks Continue until the new child rules load',
        (tester) async {
      // Mutant: reusing child-1's ON state when switching to child-2 leaks stale state across profiles.
      final child2Rules = Completer<Object?>();
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/rules/child-1': (_) => ruleSetPayload('child-1',
            socialMonitoring: apiSocialMap(inAppSearch: true)),
        'GET /v1/rules/child-2': (_) => FakeDeferred(child2Rules.future),
        'GET /v1/devices/dev-1/apps': (_) =>
            installedAppsPayload(apps: socialInventory({'whatsapp'}, false)),
        'GET /v1/devices/dev-2/apps': (_) =>
            installedAppsPayload(apps: socialInventory({'youtube'}, false)),
      });
      final activeChild = ValueNotifier<String>('child-1');
      addTearDown(activeChild.dispose);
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
          home: ValueListenableBuilder<String>(
            valueListenable: activeChild,
            builder: (_, id, __) => SetupMonitoringScreen(childId: id),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Text>(
                find.byKey(const ValueKey('setupMonitoringInAppSearchState')))
            .data,
        'Checking',
      );

      activeChild.value = 'child-2';
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.byKey(const ValueKey('setupMonitoringInAppSearchLoading')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('setupMonitoringInAppSearchState')),
          findsNothing);
      expect(
        tester
            .widget<FilledButton>(
                find.byKey(const ValueKey('setupMonitoringContinue')))
            .onPressed,
        isNull,
      );

      child2Rules.complete(ruleSetPayload('child-2',
          socialMonitoring: apiSocialMap(inAppSearch: false)));
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<Text>(
                find.byKey(const ValueKey('setupMonitoringInAppSearchState')))
            .data,
        'Off',
      );
      expect(
        tester
            .widget<FilledButton>(
                find.byKey(const ValueKey('setupMonitoringContinue')))
            .onPressed,
        isNotNull,
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
        'no-child path omits search disclosure, never infers ON, and keeps Continue enabled',
        (tester) async {
      // Mutant: showing an inferred ON disclosure or disabling Continue when childId is null breaks the fallback path.
      await pump(tester, childId: null);
      expect(find.byKey(const ValueKey('setupMonitoringInAppSearchDisclosure')),
          findsNothing);
      expect(
        tester
            .widget<FilledButton>(
                find.byKey(const ValueKey('setupMonitoringContinue')))
            .onPressed,
        isNotNull,
      );
    });

    for (final invalidCase in <String, Map<String, dynamic>>{
      'missing childId': {
        'id': 'rs-bad',
        'screenTime': {
          'dailyLimitMinutes': 120,
          'schoolDayLimitMinutes': 120,
          'weekendLimitMinutes': 300,
          'schoolDays': [1, 2, 3, 4, 5],
        },
        'webFilter': {
          'blockedCategories': <String>[],
          'blockedDomains': <String>[],
          'allowedDomains': <String>[],
          'safeSearch': true,
        },
        'appRules': <Object>[],
        'routines': <Object>[],
        'socialMonitoring': apiSocialMap(inAppSearch: true),
        'contactAllowlist': <String>[],
        'alwaysAllowedApps': <String>[],
        'updatedAt': '2026-12-14T10:00:00.000Z',
      },
      'empty childId': {
        ...ruleSetPayload('child-1',
            socialMonitoring: apiSocialMap(inAppSearch: true)),
        'childId': '',
      },
      'mismatched childId': ruleSetPayload('child-999',
          socialMonitoring: apiSocialMap(inAppSearch: true)),
    }.entries) {
      testWidgets(
          'delayed rules response with ${invalidCase.key} routes to error+Retry, preserves checkbox edits, and recovers on Retry (#1903#7701771547)',
          (tester) async {
        // Mutant: accepting missing/empty childId as fresh, or leaving mismatched childId stuck in
        // loading without Retry, fails this test.
        var attempt = 0;
        final firstLoad = Completer<Object?>();
        final api = FakeApiClient({
          ...standardRoutes(),
          'GET /v1/rules/child-1': (_) {
            attempt += 1;
            if (attempt == 1) return FakeDeferred(firstLoad.future);
            return ruleSetPayload('child-1',
                socialMonitoring: apiSocialMap(inAppSearch: false));
          },
          'GET /v1/devices/dev-1/apps': (_) =>
              installedAppsPayload(apps: socialInventory({'whatsapp', 'youtube'}, false)),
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
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }

        // Parent edits checkbox while rules are still in flight.
        await tester.tap(find.byKey(const ValueKey('setupMonitoring_whatsapp')));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<CheckboxListTile>(
                  find.byKey(const ValueKey('setupMonitoring_whatsapp')))
              .value,
          isFalse,
        );

        // Settled invalid response arrives: must show error + Retry (NOT status, NOT eternal loading),
        // keep Continue disabled, and emit zero PATCHes on tap.
        firstLoad.complete(invalidCase.value);
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('setupMonitoringInAppSearchState')),
            findsNothing,
            reason: '${invalidCase.key} must never render an ON/OFF status');
        expect(find.byKey(const ValueKey('setupMonitoringInAppSearchLoading')),
            findsNothing,
            reason: '${invalidCase.key} must not stay stuck in loading');
        expect(find.byKey(const ValueKey('setupMonitoringInAppSearchError')),
            findsOneWidget);
        expect(find.byKey(const ValueKey('setupMonitoringInAppSearchRetry')),
            findsOneWidget);
        expect(
          tester
              .widget<FilledButton>(
                  find.byKey(const ValueKey('setupMonitoringContinue')))
              .onPressed,
          isNull,
          reason: '${invalidCase.key} must keep Continue disabled',
        );
        await tester.tap(find.byKey(const ValueKey('setupMonitoringContinue')),
            warnIfMissed: false);
        await tester.pump();
        expect(api.calls('PATCH', '/v1/rules/child-1'), isEmpty);

        // Retry fetches matching child-1 profile, preserves parent's checkbox choice, and enables Continue.
        await tester
            .tap(find.byKey(const ValueKey('setupMonitoringInAppSearchRetry')));
        await tester.pumpAndSettle();

        expect(
          tester
              .widget<Text>(
                  find.byKey(const ValueKey('setupMonitoringInAppSearchState')))
              .data,
          'Off',
        );
        expect(
          tester
              .widget<CheckboxListTile>(
                  find.byKey(const ValueKey('setupMonitoring_whatsapp')))
              .value,
          isFalse,
          reason: 'parent checkbox choice must survive Retry',
        );
        expect(
          tester
              .widget<FilledButton>(
                  find.byKey(const ValueKey('setupMonitoringContinue')))
              .onPressed,
          isNotNull,
        );

        await tester.tap(find.byKey(const ValueKey('setupMonitoringContinue')));
        await tester.pumpAndSettle();
        final patches = api.calls('PATCH', '/v1/rules/child-1');
        expect(patches, hasLength(1));
        final sm = Map<String, dynamic>.from(
            (patches.single.body as Map)['socialMonitoring'] as Map);
        expect(sm['whatsapp'], isFalse);
        expect(sm.containsKey('in_app_search'), isFalse);
        await tester.pumpWidget(const SizedBox());
      });
    }
  });
}
