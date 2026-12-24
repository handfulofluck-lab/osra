// ADR-0076 (#1981): the Parent switches for incoming message previews. The fake server below applies the same
// version rules as the API (osra#1993), so a wrong or missing version is refused here too.
// The rules follow the cases Kimi-Mac wrote for this screen (T6, T15a to T15e, T17 to T19).
import 'dart:async';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/social/incoming_previews.dart';
import 'package:familyshield_parent/features/social/social_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

class _Server {
  _Server({this.family = false, this.familyVersion = 0, Map<String, dynamic>? map, this.role = 'owner', this.flavour = 'play', this.setup})
      : map = map ?? <String, dynamic>{};

  Object? family;
  int familyVersion;
  int rules = 7;
  Map<String, dynamic> map;
  Map<String, dynamic> social = {'whatsapp': true, 'tiktok': true};
  final String role;
  final String? flavour;
  final Map<String, dynamic>? setup;
  bool failReads = false;
  bool failFamilyReads = false;

  /// Holds the next answers to a rules read until the test completes it.
  Completer<void>? holdRules;
  bool failFamilyPatch = false;

  /// Runs once, between the save's fresh read and its write: another adult gets there first.
  void Function()? beforePut;
  void Function()? beforePatch;

  Map<String, dynamic> _familyState() => {'incomingPreviewsEnabled': family, 'incomingPreviewsVersion': familyVersion};

  late final FakeApiClient api = FakeApiClient({
    ...standardRoutes(),
    'GET /v1/family/me': (_) {
      final base = familyMeTwoChildren();
      return {
        ...base,
        'parent': {...base['parent'] as Map<String, dynamic>, 'role': role},
        'devices': [
          for (final d in (base['devices'] as List).cast<Map<String, dynamic>>())
            d['childId'] == 'child-1' ? {...d, 'clientFlavour': flavour, 'setup': setup} : d,
        ],
      };
    },
    'GET /v1/devices/dev-1/apps': (_) => {
          'reportedAt': '2026-12-20T10:00:00Z',
          'apps': [
            for (final (id, label) in [('com.whatsapp', 'WhatsApp'), ('com.reddit.frontpage', 'Reddit'), ('org.telegram.messenger', 'Telegram')])
              {'packageId': id, 'label': label, 'isSystem': false},
          ],
        },
    'GET /v1/family/incoming-previews': (_) => failReads || failFamilyReads ? const FakeHttpError(500) : _familyState(),
    'PATCH /v1/family/incoming-previews': (req) {
      beforePatch?.call();
      beforePatch = null;
      if (failFamilyPatch) return const FakeHttpError(500);
      if (req.body['incomingPreviewsVersion'] != familyVersion) {
        return FakeHttpError(409, {'error': 'incoming_previews_version_conflict', ..._familyState()});
      }
      family = req.body['incomingPreviewsEnabled'] as bool;
      familyVersion++;
      return _familyState();
    },
    'GET /v1/rules/child-1': (_) {
      if (failReads) return const FakeHttpError(500);
      final answer = {...ruleSetPayload('child-1'), 'socialMonitoring': social, 'incomingPreviews': map, 'rulesVersion': rules};
      final hold = holdRules;
      return hold == null ? answer : FakeDeferred(hold.future.then((_) => answer));
    },
    'PUT /v1/rules/child-1': (req) {
      beforePut?.call();
      beforePut = null;
      final body = req.body;
      final sent = body['incomingPreviews'] as Map?;
      if (body['expectedRulesVersion'] != null && body['expectedRulesVersion'] != rules) {
        return FakeHttpError(409, {'error': 'rules_version_conflict', 'currentRulesVersion': rules});
      }
      final on = sent?.entries.where((e) => e.value == true && map[e.key] != true) ?? const [];
      if (sent != null && body['expectedRulesVersion'] == null) {
        return const FakeHttpError(400, {'error': 'rules_version_required'});
      }
      if (on.isNotEmpty) {
        if (body['expectedIncomingPreviewsVersion'] == null) {
          return const FakeHttpError(400, {'error': 'incoming_previews_version_required'});
        }
        if (body['expectedIncomingPreviewsVersion'] != familyVersion || family != true) {
          return FakeHttpError(409, {'error': 'incoming_previews_version_conflict', ..._familyState()});
        }
      }
      map = {...map, ...?sent?.cast<String, dynamic>()};
      social = Map<String, dynamic>.from(body['socialMonitoring'] as Map);
      rules++;
      return {...body, 'rulesVersion': rules};
    },
  });

  List<RecordedRequest> sent(String method, String path) =>
      api.requests.where((r) => r.method == method && r.path == path).toList();
  List<RecordedRequest> get puts => sent('PUT', '/v1/rules/child-1');
  List<RecordedRequest> get patches => sent('PATCH', '/v1/family/incoming-previews');
}

Map<String, dynamic> _setup(String? scan, {List<String> missing = const [], bool stale = false}) => {
      'reportedAt': '2026-12-23T08:00:00Z',
      'stale': stale,
      'features': {if (scan != null) 'notification_scan': scan},
      'missing': missing,
    };

final _familySwitch = find.byKey(const ValueKey('previewsFamilySwitch'));
Finder _app(String key) => find.byKey(ValueKey('previewAppSwitch-$key'));
Finder _note(String key) => find.byKey(ValueKey(key));

void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'social_new_apps_banner_dismissed_v1': true});
  });

  Future<void> open(WidgetTester tester, _Server server, {bool visible = true, bool p17 = false}) async {
    tester.view.physicalSize = const Size(1200, 6000);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(server.api),
        incomingPreviewsVisibleProvider.overrideWithValue(visible),
        p17SocialEnabledProvider.overrideWithValue(p17),
      ],
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.light,
        home: const Scaffold(body: SingleChildScrollView(child: MonitoringTogglesSection(childId: 'child-1'))),
      ),
    ));
    await tester.pumpAndSettle();
  }

  bool value(WidgetTester tester, Finder f) => tester.widget<SwitchListTile>(f).value;
  bool enabled(WidgetTester tester, Finder f) => tester.widget<SwitchListTile>(f).onChanged != null;
  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  Future<void> save(WidgetTester tester) => tap(tester, find.byKey(const ValueKey('socialSaveMonitoring')));

  test('the feature is hidden unless a build turns it on', () {
    // Mutant: a true default, or following OSRA_UX_FINAL, shows parents a switch no phone obeys yet.
    final container = ProviderContainer();
    addTearDown(container.dispose);
    expect(container.read(incomingPreviewsVisibleProvider), isFalse);
  });

  group('model', () {
    test('only a literal true is on, and no save of the whole ruleset carries the map', () {
      // Mutant: putting the map in toJson makes every other screen send a stale copy.
      final rules = RuleSet.fromJson({'incomingPreviews': {'whatsapp': true, 'reddit': 'true', 'tiktok': 1, 'line': null}});
      expect(rules.incomingPreviews.entries.where((e) => e.value).map((e) => e.key), ['whatsapp']);
      expect(rules.toJson().containsKey('incomingPreviews'), isFalse);
      expect(rules.copyWith().incomingPreviews, rules.incomingPreviews);
      for (final bad in [null, 'on', <dynamic>[]]) {
        expect(RuleSet.fromJson({'incomingPreviews': bad}).incomingPreviews, isEmpty);
      }
    });

    test('a family answer without a real version is an error, never version zero', () {
      expect(FamilyPreviews.fromJson({'incomingPreviewsEnabled': 'true', 'incomingPreviewsVersion': 2}).enabled, isFalse);
      for (final bad in [null, '1', -1]) {
        expect(() => FamilyPreviews.fromJson({'incomingPreviewsEnabled': true, 'incomingPreviewsVersion': bad}), throwsFormatException);
      }
    });
  });

  group('what is shown', () {
    testWidgets('nothing, and no request, while the build switch is off', (tester) async {
      final server = _Server(family: true);
      await open(tester, server, visible: false);
      expect(_familySwitch, findsNothing);
      expect(_app('whatsapp'), findsNothing);
      expect(server.sent('GET', '/v1/family/incoming-previews'), isEmpty);
    });

    for (final flavour in ['full', null]) {
      testWidgets('no switches for a child whose phone reports edition $flavour', (tester) async {
        // Mutant: showing them for Full suggests its own notification checks need this switch.
        await open(tester, _Server(flavour: flavour));
        expect(_familySwitch, findsNothing);
        expect(_app('whatsapp'), findsNothing);
      });
    }

    testWidgets('a Full child still offers the way off while the family switch is on', (tester) async {
      await open(tester, _Server(flavour: 'full', family: true, familyVersion: 1));
      expect(value(tester, _familySwitch), isTrue);
      expect(_app('whatsapp'), findsNothing);
    });

    for (final p17 in [false, true]) {
      testWidgets('everything starts off, with every app covered (P-17 $p17)', (tester) async {
        // Mutant: reading the preview map with socialMonitoringEnabled makes an absent app on.
        await open(tester, _Server(), p17: p17);
        expect(value(tester, _familySwitch), isFalse);
        await tap(tester, find.byKey(const ValueKey('socialNotInstalledGroup')));
        for (final app in kSocialApps) {
          expect(value(tester, _app(app.appKey)), isFalse, reason: app.appKey);
          expect(enabled(tester, _app(app.appKey)), isFalse, reason: app.appKey);
        }
      });
    }

    testWidgets('a stored app choice reads off and is locked while the family switch is off', (tester) async {
      await open(tester, _Server(map: {'reddit': true}));
      expect(value(tester, _app('reddit')), isFalse);
      expect(enabled(tester, _app('reddit')), isFalse);
    });

    for (final role in ['guardian', 'co-parent']) {
      testWidgets('a $role sees the family switch but cannot change it', (tester) async {
        final server = _Server(role: role, family: true, familyVersion: 2);
        await open(tester, server);
        expect(value(tester, _familySwitch), isTrue);
        expect(enabled(tester, _familySwitch), isFalse);
        expect(_note('previewsOwnerOnly'), findsOneWidget);
        expect(enabled(tester, _app('reddit')), isTrue);
      });
    }

    for (final (name, setup, note) in [
      ('ready', _setup('ready'), null),
      ('no notification access', _setup('unavailable', missing: ['notification_listener']), 'previewsMissingPermission'),
      ('an edition without the feature', _setup('not_supported'), 'previewsNeedsUpdate'),
      ('an old report', _setup('ready', stale: true), 'previewsNotConfirmed'),
      ('an unknown word', _setup('something_new'), 'previewsNotConfirmed'),
      ('unavailable for another reason', _setup('unavailable'), 'previewsNotConfirmed'),
      ('no report', null, 'previewsNotConfirmed'),
    ]) {
      testWidgets('phone state: $name', (tester) async {
        // Mutant: ignoring `stale`, or a default of ready, claims checks nobody confirmed.
        await open(tester, _Server(family: true, familyVersion: 1, setup: setup));
        expect(_note('previewsLimits'), findsOneWidget);
        for (final key in ['previewsMissingPermission', 'previewsNeedsUpdate', 'previewsNotConfirmed']) {
          expect(_note(key), key == note ? findsOneWidget : findsNothing, reason: key);
        }
      });
    }

    testWidgets('a failed load locks everything until Retry works', (tester) async {
      final server = _Server(family: true, familyVersion: 1);
      server.api; // built lazily
      await open(tester, server);
      final container = ProviderScope.containerOf(tester.element(_familySwitch));
      server.failReads = true;
      container.invalidate(familyPreviewsProvider);
      await tester.pumpAndSettle();
      // Mutant: `valueOrNull` alone keeps the old value usable after a failed refresh.
      expect(_note('previewsLoadError'), findsOneWidget);
      // Mutant: a greyed switch still shows a position nobody has confirmed.
      expect(_familySwitch, findsNothing);
      expect(_app('reddit'), findsNothing);
      server.failReads = false;
      await tap(tester, find.text('Retry').first);
      expect(enabled(tester, _familySwitch), isTrue);
      expect(enabled(tester, _app('reddit')), isTrue);
    });
  });

  group('family switch', () {
    testWidgets('sends only the family change, with the version on screen', (tester) async {
      final server = _Server();
      await open(tester, server);
      await tap(tester, _familySwitch);
      await tap(tester, _familySwitch);
      expect(server.patches.map((r) => r.data), [
        {'incomingPreviewsEnabled': true, 'incomingPreviewsVersion': 0},
        {'incomingPreviewsEnabled': false, 'incomingPreviewsVersion': 1},
      ]);
      expect(server.puts, isEmpty);
      expect(value(tester, _familySwitch), isFalse);
    });

    testWidgets('a stale version is not sent again; the current choice shows and needs a new tap', (tester) async {
      final server = _Server(family: false, familyVersion: 1);
      await open(tester, server);
      server.beforePatch = () => server.familyVersion = 3;
      await tap(tester, _familySwitch);
      // Mutant: a retry with the fresh version turns the feature on over the other change.
      expect(server.patches, hasLength(1));
      expect(value(tester, _familySwitch), isFalse);
      expect(_note('previewsChanged'), findsOneWidget);
      await tap(tester, _familySwitch);
      expect(server.patches.last.body['incomingPreviewsVersion'], 3);
      expect(value(tester, _familySwitch), isTrue);
      expect(_note('previewsChanged'), findsNothing);
    });

    testWidgets('a failed change shows what the server holds, not the tap', (tester) async {
      final server = _Server()..failFamilyPatch = true;
      await open(tester, server);
      await tap(tester, _familySwitch);
      expect(server.patches, hasLength(1));
      expect(value(tester, _familySwitch), isFalse);
      expect(find.byType(SnackBar), findsOneWidget);
    });

    testWidgets('changing it forgets an app switch-on that was not saved', (tester) async {
      final server = _Server(family: true, familyVersion: 1);
      await open(tester, server);
      await tap(tester, _app('reddit'));
      await tap(tester, _familySwitch);
      await tap(tester, _familySwitch);
      expect(value(tester, _app('reddit')), isFalse);
    });
  });

  group('app switches', () {
    testWidgets('turning one on sends only that app and both versions', (tester) async {
      final server = _Server(family: true, familyVersion: 4, map: {'telegram': true});
      await open(tester, server);
      await tap(tester, _app('reddit'));
      expect(server.puts, isEmpty);
      await save(tester);
      final body = server.puts.single.body;
      expect(body['incomingPreviews'], {'reddit': true});
      expect(body['expectedRulesVersion'], 7);
      expect(body['expectedIncomingPreviewsVersion'], 4);
      expect(server.map, {'telegram': true, 'reddit': true});
      expect(server.patches, isEmpty);
      // The next switch-on uses the new rules version.
      await tap(tester, _app('whatsapp'));
      await save(tester);
      expect(server.puts, hasLength(2));
      expect(server.puts.last.body['expectedRulesVersion'], 8);
      expect(value(tester, _app('whatsapp')), isTrue);
    });

    testWidgets('a save that touches no preview switch does not mention them', (tester) async {
      final server = _Server(family: true, familyVersion: 1, map: {'reddit': true});
      await open(tester, server);
      await tap(tester, find.byKey(const ValueKey('socialAppRow-whatsapp')));
      await save(tester);
      expect(server.puts.single.body.keys, isNot(contains('incomingPreviews')));
      expect(server.puts.single.body.keys, isNot(contains('expectedIncomingPreviewsVersion')));
      expect(server.map, {'reddit': true});
    });

    testWidgets('a switch-on is not sent again after a conflict on the write', (tester) async {
      final server = _Server(family: true, familyVersion: 1);
      await open(tester, server);
      await tap(tester, _app('telegram'));
      server.beforePut = () {
        server.rules = 8;
        server.map = {'reddit': true};
      };
      await save(tester);
      // Mutant: falling into the generic 409 retry turns the app on with a version the parent never saw.
      expect(server.puts, hasLength(1));
      expect(value(tester, _app('telegram')), isFalse);
      expect(value(tester, _app('reddit')), isTrue);
      expect(_note('previewsChanged'), findsOneWidget);
      expect(find.text('Monitoring saved'), findsNothing);
    });

    testWidgets('a switch-on made on old rules is stopped before the write, and other edits stay', (tester) async {
      final server = _Server(family: true, familyVersion: 1);
      await open(tester, server);
      await tap(tester, find.byKey(const ValueKey('socialAppRow-whatsapp')));
      await tap(tester, _app('telegram'));
      server.rules = 9;
      await save(tester);
      // Mutant: sending the freshly read version hides that the parent acted on an old screen.
      expect(server.puts, isEmpty);
      expect(_note('previewsChanged'), findsOneWidget);
      await save(tester);
      expect(server.puts.single.body.keys, isNot(contains('incomingPreviews')));
      expect(server.social['whatsapp'], isFalse);
    });

    testWidgets('switched off and on again elsewhere: the old tap does not count', (tester) async {
      final server = _Server(family: true, familyVersion: 3);
      await open(tester, server);
      await tap(tester, _app('reddit'));
      server.familyVersion = 5;
      await save(tester);
      // Mutant: checking only that the switch is on now lets this save through.
      expect(server.map, isEmpty);
      expect(value(tester, _app('reddit')), isFalse);
      await tap(tester, _app('reddit'));
      await save(tester);
      expect(server.puts.last.body['expectedIncomingPreviewsVersion'], 5);
      expect(server.map, {'reddit': true});
    });

    testWidgets('a switch-off and other edits are applied once more over a newer version', (tester) async {
      final server = _Server(family: true, familyVersion: 1, map: {'telegram': true});
      await open(tester, server);
      await tap(tester, _app('telegram'));
      await tap(tester, find.byKey(const ValueKey('socialAppRow-whatsapp')));
      server.beforePut = () {
        server.rules = 8;
        server.map = {'telegram': true, 'reddit': true};
        server.social = {'whatsapp': true, 'tiktok': false};
      };
      await save(tester);
      expect(server.puts, hasLength(2));
      expect(server.puts.last.body['expectedRulesVersion'], 8);
      expect(server.puts.last.body.keys, isNot(contains('expectedIncomingPreviewsVersion')));
      expect(server.map, {'telegram': false, 'reddit': true});
      expect(server.social['tiktok'], isFalse);
      expect(server.social['whatsapp'], isFalse);
      expect(server.patches, isEmpty);
    });

    testWidgets('a conflict whose reload fails says so, stays locked, and Retry recovers', (tester) async {
      final server = _Server(family: true, familyVersion: 1);
      await open(tester, server);
      await tap(tester, _app('reddit'));
      server.beforePut = () {
        server.rules = 8;
        server.failReads = true;
      };
      await save(tester);
      expect(server.puts, hasLength(1));
      expect(find.text('Monitoring saved'), findsNothing);
      expect(server.map, isEmpty);
      server.failReads = false;
      await tap(tester, find.text('Retry').first);
      expect(value(tester, _app('reddit')), isFalse);
      expect(enabled(tester, _app('reddit')), isTrue);
      expect(server.puts, hasLength(1));
    });
  });

  testWidgets('a conflict whose family reload fails is not shown as reviewed', (tester) async {
    final server = _Server(family: true, familyVersion: 1);
    await open(tester, server);
    server.beforePatch = () {
      server.familyVersion = 3;
      server.failFamilyReads = true;
    };
    await tap(tester, _familySwitch);
    // Mutant: always saying "review the latest choice" points at a choice that was never loaded.
    expect(_note('previewsChangedUnconfirmed'), findsOneWidget);
    expect(_note('previewsChanged'), findsNothing);
    expect(_familySwitch, findsNothing);
    expect(_app('reddit'), findsNothing);
    expect(find.text('Check incoming message previews'), findsOneWidget);
    expect(_note('previewsLimits'), findsOneWidget);
    server.failFamilyReads = false;
    await tap(tester, _note('previewsRetry'));
    expect(_note('previewsChanged'), findsOneWidget);
    expect(enabled(tester, _familySwitch), isTrue);
    expect(server.patches, hasLength(1));
  });

  testWidgets('after a save the app switches stay locked until the new version is loaded', (tester) async {
    final server = _Server(family: true, familyVersion: 1);
    await open(tester, server);
    await tap(tester, _app('reddit'));
    final hold = Completer<void>();
    server.beforePut = () => server.holdRules = hold;
    await tester.tap(find.byKey(const ValueKey('socialSaveMonitoring')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(server.puts, hasLength(1));
    // Mutant: unlocking at once lets the next switch-on name the version before this save.
    expect(enabled(tester, _app('telegram')), isFalse);
    hold.complete();
    await tester.pumpAndSettle();
    expect(enabled(tester, _app('telegram')), isTrue);
    expect(value(tester, _app('reddit')), isTrue);
  });

  testWidgets('the limits show before the switch is on, and the family block stands above the app list', (tester) async {
    await open(tester, _Server());
    final limits = tester.getTopLeft(_note('previewsLimits')).dy;
    final heading = tester.getTopLeft(find.text('Check messages in')).dy;
    expect(tester.getTopLeft(_familySwitch).dy, lessThan(limits));
    expect(limits, lessThan(heading));
    expect(heading, lessThan(tester.getTopLeft(_app('reddit')).dy));
  });

  testWidgets('earlier app choices are mentioned only to the owner, and only while the switch is off', (tester) async {
    for (final (role, on, shown) in [('owner', false, true), ('owner', true, false), ('guardian', false, false)]) {
      await tester.pumpWidget(const SizedBox());
      await open(tester, _Server(role: role, family: on, familyVersion: on ? 1 : 0));
      expect(_note('previewsEarlierChoices'), shown ? findsOneWidget : findsNothing, reason: '$role, on: $on');
    }
  });

  testWidgets('each app switch names its app to a screen reader', (tester) async {
    final handle = tester.ensureSemantics();
    await open(tester, _Server(family: true, familyVersion: 1));
    expect(find.bySemanticsLabel(RegExp(r'^WhatsApp\. Incoming message previews')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp(r'^Reddit\. Incoming message previews')), findsOneWidget);
    handle.dispose();
  });

  testWidgets('no overflow at 320 px with 200% text', (tester) async {
    await open(tester, _Server(family: true, familyVersion: 1, setup: _setup('not_supported')));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 6000);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  // The frames the Bureaus review. Set OSRA_FRAME_DIR to write them; without it each still proves the layout holds.
  group('review frames', () {
    setUpAll(loadFrameFonts);

    final states = <String, _Server Function()>{
      'off': _Server.new,
      'on': () => _Server(family: true, familyVersion: 1, map: {'whatsapp': true}, setup: _setup('ready')),
      'locked': () => _Server(family: true, familyVersion: 1, map: {'whatsapp': true}),
      'non-owner': () => _Server(role: 'guardian', family: true, familyVersion: 1, map: {'whatsapp': true}, setup: _setup('ready')),
    };
    for (final locale in ['en', 'ar', 'fr']) {
      for (final (size, width, scale) in [('normal', 390.0, 1.0), ('320-large-text', 320.0, 2.0)]) {
        for (final state in states.keys) {
          testWidgets('$state, $locale, $size', (tester) async {
            final server = states[state]!();
            tester.view.devicePixelRatio = 1.0;
            tester.view.physicalSize = Size(width, scale == 1.0 ? 1900 : 5200);
            tester.platformDispatcher.textScaleFactorTestValue = scale;
            addTearDown(tester.view.reset);
            addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
            await tester.pumpWidget(ProviderScope(
              overrides: [
                apiClientProvider.overrideWithValue(server.api),
                incomingPreviewsVisibleProvider.overrideWithValue(true),
              ],
              child: RepaintBoundary(
                key: const ValueKey('frameRoot'),
                child: MaterialApp(
                  debugShowCheckedModeBanner: false,
                  locale: Locale(locale),
                  localizationsDelegates: AppLocalizations.localizationsDelegates,
                  supportedLocales: AppLocalizations.supportedLocales,
                  theme: withFrameFonts(AppTheme.light),
                  home: const Scaffold(
                    body: SingleChildScrollView(
                      padding: EdgeInsets.all(16),
                      child: MonitoringTogglesSection(childId: 'child-1'),
                    ),
                  ),
                ),
              ),
            ));
            await tester.pumpAndSettle();
            if (state == 'locked') {
              server.beforePatch = () {
                server.familyVersion = 3;
                server.failFamilyReads = true;
              };
              await tap(tester, _familySwitch);
              expect(_note('previewsChangedUnconfirmed'), findsOneWidget);
            }
            expect(tester.takeException(), isNull);
            await maybeCaptureFrame(tester, '$state-$locale-$size.png', pixelRatio: 2);
          });
        }
      }
    }
  });
}
