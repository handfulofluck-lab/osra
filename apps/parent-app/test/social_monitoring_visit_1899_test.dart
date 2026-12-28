import 'dart:async';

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
import 'social_app_fixtures.dart';

const socialDefaults = <String, bool>{
  'whatsapp': true,
  'instagram': true,
  'tiktok': true,
  'snapchat': true,
  'twitter': true,
  'discord': true,
  'roblox': true,
  'line': true,
  'youtube': true,
  'telegram': true,
  'reddit': true,
  'messenger': true,
  'sms': true,
  'in_app_search': false,
};

enum DeferredStage { get, put, retry }

void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(
        {'social_new_apps_banner_dismissed_v1': true});
  });

  Future<void> largeViewport(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  }

  Map<String, dynamic> rules(String childId, int version) => {
        ...ruleSetPayload(childId, socialMonitoring: socialDefaults),
        'socialMonitoringOrigin': 'submitted',
        'rulesVersion': version,
      };

  FakeApiClient api({
    required List<Map<String, dynamic>> aWrites,
    required List<Map<String, dynamic>> bWrites,
    DeferredStage? deferredStage,
    Completer<Object?>? gate,
    int? terminalFailureStatus,
  }) {
    var aRules = rules('child-1', 4);
    var aGets = 0;
    return FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) {
        aGets++;
        if (deferredStage == DeferredStage.get && aGets == 2) {
          return FakeDeferred(gate!.future);
        }
        return aRules;
      },
      'GET /v1/rules/child-2': (_) => rules('child-2', 7),
      'GET /v1/devices/dev-1/apps': (_) => installedAppsPayload(
            apps: socialInventory({'whatsapp', 'youtube'}),
            reportedAt: '2026-12-14T00:00:00.000Z',
          ),
      'GET /v1/devices/dev-2/apps': (_) => installedAppsPayload(
            apps: socialInventory({'whatsapp', 'youtube'}),
            reportedAt: '2026-12-14T00:00:00.000Z',
          ),
      'PUT /v1/rules/child-1': (req) {
        aWrites.add(req.body);
        if (deferredStage == DeferredStage.put && aWrites.length == 1) {
          return FakeDeferred(gate!.future);
        }
        if (deferredStage == DeferredStage.retry) {
          if (aWrites.length == 1) {
            return const FakeHttpError(409,
                {'error': 'rules_version_conflict', 'currentRulesVersion': 5});
          }
          if (aWrites.length == 2) return FakeDeferred(gate!.future);
        }
        if (terminalFailureStatus != null) {
          return FakeHttpError(terminalFailureStatus, {
            'error': terminalFailureStatus == 409
                ? 'rules_version_conflict'
                : 'rate_limited',
            if (terminalFailureStatus == 409) 'currentRulesVersion': 5,
          });
        }
        aRules = {
          ...req.body,
          'socialMonitoringOrigin': 'submitted',
          'rulesVersion': 5
        };
        return aRules;
      },
      'PUT /v1/rules/child-2': (req) {
        bWrites.add(req.body);
        return {
          ...req.body,
          'socialMonitoringOrigin': 'submitted',
          'rulesVersion': 8
        };
      },
    });
  }

  Widget harness(ProviderContainer container, String childId) {
    return UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.light,
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: MonitoringTogglesSection(childId: childId),
          ),
        ),
      ),
    );
  }

  Future<void> tapRow(WidgetTester tester, String key) async {
    final row = find.byKey(ValueKey('socialAppRow-$key'));
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pumpAndSettle();
  }

  Future<void> tapSave(WidgetTester tester, {bool settle = true}) async {
    final save = find.byKey(const ValueKey('socialSaveMonitoring'));
    await tester.ensureVisible(save);
    await tester.tap(save);
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  for (final returnToA in [false, true]) {
    testWidgets(
        'retained Social retry cannot write after child switch returnToA=$returnToA',
        (tester) async {
      await largeViewport(tester);
      final aWrites = <Map<String, dynamic>>[];
      final bWrites = <Map<String, dynamic>>[];
      final fake =
          api(aWrites: aWrites, bWrites: bWrites, terminalFailureStatus: 409);
      final container = ProviderContainer(
          overrides: [apiClientProvider.overrideWithValue(fake)]);
      addTearDown(container.dispose);
      await tester.pumpWidget(harness(container, 'child-1'));
      await tester.pumpAndSettle();
      await tapRow(tester, 'whatsapp');
      await tapSave(tester);
      expect(aWrites, hasLength(2));
      final staleRetry =
          tester.widget<SnackBarAction>(find.byType(SnackBarAction)).onPressed;

      await tester.pumpWidget(harness(container, 'child-2'));
      await tester.pumpAndSettle();
      if (returnToA) {
        await tester.pumpWidget(harness(container, 'child-1'));
        await tester.pumpAndSettle();
      }
      staleRetry();
      await tester.pumpAndSettle();
      expect(aWrites, hasLength(2));
      expect(bWrites, isEmpty);
    });
  }

  for (final stage in DeferredStage.values) {
    testWidgets('late Social $stage completion cannot affect the next child',
        (tester) async {
      await largeViewport(tester);
      final gate = Completer<Object?>();
      final aWrites = <Map<String, dynamic>>[];
      final bWrites = <Map<String, dynamic>>[];
      final fake = api(
          aWrites: aWrites, bWrites: bWrites, deferredStage: stage, gate: gate);
      final container = ProviderContainer(
          overrides: [apiClientProvider.overrideWithValue(fake)]);
      addTearDown(container.dispose);
      await tester.pumpWidget(harness(container, 'child-1'));
      await tester.pumpAndSettle();
      await tapRow(tester, 'whatsapp');
      await tapSave(tester, settle: false);
      final expectedAWrites = switch (stage) {
        DeferredStage.get => 0,
        DeferredStage.put => 1,
        DeferredStage.retry => 2,
      };
      expect(aWrites, hasLength(expectedAWrites));

      await tester.pumpWidget(harness(container, 'child-2'));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tapRow(tester, 'youtube');
      gate.complete({...rules('child-1', 5)});
      await tester.pumpAndSettle();
      expect(aWrites, hasLength(expectedAWrites));
      expect(bWrites, isEmpty);
      expect(
        tester
            .widget<SwitchListTile>(
                find.byKey(const ValueKey('socialAppRow-youtube')))
            .value,
        isFalse,
      );
      final en = lookupAppLocalizations(const Locale('en'));
      expect(find.text(en.monitoringSaved), findsNothing);
    });
  }

  for (final status in [409, 429]) {
    testWidgets(
        'Social second failure $status uses the existing specific wording',
        (tester) async {
      await largeViewport(tester);
      final aWrites = <Map<String, dynamic>>[];
      final bWrites = <Map<String, dynamic>>[];
      final fake = api(
          aWrites: aWrites, bWrites: bWrites, terminalFailureStatus: status);
      final container = ProviderContainer(
          overrides: [apiClientProvider.overrideWithValue(fake)]);
      addTearDown(container.dispose);
      await tester.pumpWidget(harness(container, 'child-1'));
      await tester.pumpAndSettle();
      await tapRow(tester, 'whatsapp');
      await tapSave(tester);
      expect(aWrites, hasLength(status == 409 ? 2 : 1));
      final en = lookupAppLocalizations(const Locale('en'));
      expect(
        find.text(status == 429 ? en.mfaTooManyAttempts : en.saveFailedServer),
        findsOneWidget,
      );
      if (status == 409) expect(find.text(en.saveFailed), findsNothing);
    });
  }
}
