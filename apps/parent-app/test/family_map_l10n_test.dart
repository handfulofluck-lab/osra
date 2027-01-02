import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart' as fm;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/map/family_map_screen.dart';
import 'package:familyshield_parent/features/children/command_messages.dart';
import 'package:familyshield_parent/api/permission_errors.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/core/ltr_isolate.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// #419 / #424: the map's marker sheet and geofence dialog in Arabic. The screen row in
/// localization_test.dart renders the app bar only; these render the strings a parent reads after
/// tapping a marker or "add".

const child = Child(id: 'child-1', familyId: 'fam-1', displayName: 'Alex');
const device = Device(
  id: 'dev-1',
  childId: 'child-1',
  platform: 'android',
  model: 'Pixel 7',
  osVersion: '14',
  status: 'online',
  batteryPct: 80,
);

void main() {
  final ar = lookupAppLocalizations(const Locale('ar'));
  final en = lookupAppLocalizations(const Locale('en'));

  Future<FakeApiClient> pumpArabic(WidgetTester tester, Widget body) async {
    final api = FakeApiClient(standardRoutes());
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(Scaffold(body: body), locale: const Locale('ar'), textDirection: TextDirection.rtl),
    ));
    await tester.pumpAndSettle();
    return api;
  }

  testWidgets('the focused OpenStreetMap of a test build keeps the named pin visible at 200%', (tester) async {
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(pathProvider, (_) async => Directory.systemTemp.path);
    addTearDown(() => messenger.setMockMethodCallHandler(pathProvider, null));
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(() {
      tester.view.reset();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    const ping = LocationPing(deviceId: 'dev-1', lat: 25.1121357, lng: 55.1921357, accuracyM: 14);
    final latestPing = StateProvider<LocationPing>((_) => ping);
    final api = FakeApiClient(standardRoutes());
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        osmTestMapsProvider.overrideWithValue(true),
        locationProvider('child-1').overrideWith((ref) => ref.watch(latestPing)),
        geofencesProvider('child-1').overrideWith((_) => []),
        geofencesProvider('child-2').overrideWith((_) => []),
      ],
      child: localizedTestApp(
        FamilyMapScreen(focus: MapFocus.fromPing(ping, childId: 'child-1', label: 'Gate 3')),
        locale: const Locale('ar'),
        theme: ThemeData(platform: TargetPlatform.iOS),
      ),
    ));
    await tester.pumpAndSettle();
    final namedPin = find.byKey(const ValueKey('osmPin-child-1'));
    expect(namedPin, findsOneWidget);
    final glyph = find.descendant(of: namedPin, matching: find.byIcon(Icons.location_on));
    // Top-aligning the marker contents moves the tip away from the reported fix.
    final map = tester.getRect(find.byType(fm.FlutterMap));
    final glyphBox = tester.getRect(glyph);
    expect(glyphBox.center.dx, closeTo(map.center.dx, 1));
    expect(glyphBox.bottom, closeTo(map.center.dy, 1));
    // A fixed-height 72 dp marker overflows when the name and pin are stacked at 200%.
    expect(tester.takeException(), isNull);
    final layer = find.byType(fm.MarkerLayer);
    List<fm.Marker> pins() => tester.widget<fm.MarkerLayer>(layer).markers;
    // The current marker stands in for the focus only while both fixes match.
    expect(pins(), hasLength(1));
    final container = ProviderScope.containerOf(tester.element(layer), listen: false);
    container.read(latestPing.notifier).state =
        const LocationPing(deviceId: 'dev-1', lat: 25.114, lng: 55.193, accuracyM: 14);
    await tester.pumpAndSettle();
    expect(pins(), hasLength(2));
    expect(pins().where((marker) => marker.point.latitude == ping.lat &&
        marker.point.longitude == ping.lng), hasLength(1));
  });

  testWidgets('the marker sheet reads in Arabic, its date included', (tester) async {
    final ping = LocationPing(deviceId: 'dev-1', lat: 25.3, lng: 51.5, timestamp: DateTime.utc(2026, 10, 27, 9, 30));
    await pumpArabic(tester, ChildMapSheet(child: child, ping: ping, device: device));
    expect(find.text(ar.familyMapRing), findsOneWidget);
    expect(find.text(ar.familyMapLock), findsOneWidget);
    expect(find.text('البطارية: ${ltrIsolate('80%')}'), findsOneWidget);
    // The date is formatted in the parent's language like every other screen's (context.localeName),
    // not in English inside an Arabic sentence.
    expect(find.textContaining('أكتوبر'), findsOneWidget);
    expect(find.textContaining('Oct'), findsNothing);
  });

  testWidgets('a ping with no time says unknown in Arabic', (tester) async {
    const ping = LocationPing(deviceId: 'dev-1', lat: 25.3, lng: 51.5);
    await pumpArabic(tester, const ChildMapSheet(child: child, ping: ping, device: device));
    expect(find.text(ar.familyMapLastUpdate(ar.familyMapLastUpdateUnknown)), findsOneWidget);
  });

  for (final (command, label) in [('ring', 'رنين الجهاز'), ('lock', 'قفل الجهاز')]) {
    testWidgets('$command: the button sends $command and the snackbar names the same command', (tester) async {
      const ping = LocationPing(deviceId: 'dev-1', lat: 25.3, lng: 51.5);
      final api = await pumpArabic(tester, const ChildMapSheet(child: child, ping: ping, device: device));
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(api.requests.where((r) => r.method == 'POST').map((r) => (r.data as Map)['command']), [command]);
      final queued = command == 'lock' ? ar.familyMapLockQueued('Pixel 7') : ar.familyMapRingQueued('Pixel 7');
      expect(find.text(queued), findsOneWidget);
    });
  }

  // ADR-0034 decision 3 / #221: the server refuses up front when the phone's own report says the
  // feature is not_supported. The map used to answer "queued" to those, so a parent whose ring was
  // refused was told it had been sent. The literal is pinned, not the getter: a row comparing the
  // screen to the value that feeds it passes whatever the ARB says (#429).
  testWidgets('a not_supported refusal reads as unavailable, never as queued', (tester) async {
    const ping = LocationPing(deviceId: 'dev-1', lat: 25.3, lng: 51.5);
    final routes = standardRoutes()
      ..['POST /v1/devices/dev-1/command'] = (_) => {'status': 'failed', 'reason': 'not_supported'};
    final api = FakeApiClient(routes);
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(
        const Scaffold(body: ChildMapSheet(child: child, ping: ping, device: device)),
        locale: const Locale('ar'),
        textDirection: TextDirection.rtl,
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('رنين الجهاز'));
    await tester.pumpAndSettle();
    expect(api.requests.where((r) => r.method == 'POST').length, 1);
    expect(
      find.text('«رنين» غير متاح على Pixel 7: لا يستطيع هذا الجهاز أو إصدار التطبيق تنفيذه، لذلك لم يُرسل شيء.'),
      findsOneWidget,
      reason: 'the refusal must be the mapped sentence, not the raw reason or a "queued" claim',
    );
    // A second SnackBar waits in the queue behind the first, so let the refusal time out before
    // asking whether a "queued" message followed it. Without this, F4 (refusal shown but no
    // `return`, so both are queued) survives the row — Claude's planted fault, 7/7 green.
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(find.text('أُرسل أمر الرنين إلى Pixel 7 — ولم يؤكّده الجهاز بعد.'), findsNothing,
        reason: 'a refused command is not queued');
  });

  test('commandRefusalText maps not_supported and hides unknown raw codes (R-ID-1)', () {
    expect(commandRefusalText(ar, 'ring', 'Pixel 7', 'not_supported'),
        '«رنين» غير متاح على Pixel 7: لا يستطيع هذا الجهاز أو إصدار التطبيق تنفيذه، لذلك لم يُرسل شيء.');
    expect(commandRefusalText(ar, 'ring', 'Pixel 7', 'something_new'), isNot(contains('something_new')),
        reason: 'R-ID-1: raw internal reason codes must never reach the screen');
    expect(commandRefusalText(en, 'ring', 'Pixel 7', 'something_new'), en.commandFailed);
  });

  // #234: the pause could not start although the filter is consented and prepared — a different
  // instruction from "consent is missing", so a different sentence. Mutant: delete the
  // `web_filter_start_failed` branch in `command_messages.dart` and this reads the raw code.
  test('commandRefusalText explains a pause that never started', () {
    expect(
      commandRefusalText(ar, 'pause_internet', 'Pixel 7', 'web_filter_start_failed'),
      'تعذّر بدء إيقاف الإنترنت على جهاز طفلك. افتح تطبيق أسرة للأطفال على ذلك الجهاز وحاول مرة أخرى.',
    );
    expect(
      commandRefusalText(en, 'pause_internet', 'Pixel 7', 'web_filter_start_failed'),
      "The internet pause couldn't start on your child's device. Open OSRA Kids there and try again.",
    );
    // The neighbouring refusal keeps its own sentence: the two are not interchangeable.
    expect(commandRefusalText(en, 'pause_internet', 'Pixel 7', 'web_filter_not_set_up'),
        isNot(contains('couldn\'t start')));
  });

  // #434: an HTTP error is a different vocabulary from a `reason`. A known cause becomes a sentence
  // the parent can act on; an unknown one stays verbatim, because hiding it is the "queued" mistake
  // in another costume. Literals again, not getters (#429).
  testWidgets('a 403 on ring reads as a permission sentence, not the raw code', (tester) async {
    const ping = LocationPing(deviceId: 'dev-1', lat: 25.3, lng: 51.5);
    final routes = standardRoutes()
      ..['POST /v1/devices/dev-1/command'] =
          (_) => const FakeHttpError(403, {'error': 'permission_required', 'permission': 'devices'});
    final api = FakeApiClient(routes);
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(
        const Scaffold(body: ChildMapSheet(child: child, ping: ping, device: device)),
        locale: const Locale('ar'),
        textDirection: TextDirection.rtl,
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('رنين الجهاز'));
    await tester.pumpAndSettle();
    expect(find.text('لا تملك صلاحية إرسال «رنين» إلى Pixel 7. يمكن لمدير العائلة منحك حق الوصول.'),
        findsOneWidget);
    expect(find.textContaining('permission_required'), findsNothing,
        reason: 'a mapped cause is not shown as a code');
  });

  test('commandErrorText keys on the shapes the routes send, and never leaks raw codes (R-ID-1)', () {
    final options = RequestOptions(path: '/v1/devices/dev-1/command');
    DioException http(int status, Map<String, dynamic> body) => DioException(
          requestOptions: options,
          response: Response(requestOptions: options, statusCode: status, data: body),
          type: DioExceptionType.badResponse,
        );

    // the guard's real body: 403 permission_required, permission named on the wire, not in the sentence
    expect(
      commandErrorText(ar, 'ring', 'Pixel 7',
          http(403, {'error': 'permission_required', 'permission': 'devices'})),
      'لا تملك صلاحية إرسال «رنين» إلى Pixel 7. يمكن لمدير العائلة منحك حق الوصول.',
    );
    // @fastify/rate-limit's own body — keyed on the status, not on a string it never sends
    expect(
      commandErrorText(ar, 'ring', 'Pixel 7',
          http(429, {'statusCode': 429, 'error': 'Too Many Requests', 'message': 'Rate limit exceeded, retry in 1 minute'})),
      'لم يُرسل «رنين» إلى Pixel 7: طلبات كثيرة الآن. حاول مرة أخرى بعد دقيقة.',
    );
    // a reason the agent would have used keeps the same sentence as a 200 refusal
    expect(commandErrorText(ar, 'ring', 'Pixel 7', 'not_supported'),
        '«رنين» غير متاح على Pixel 7: لا يستطيع هذا الجهاز أو إصدار التطبيق تنفيذه، لذلك لم يُرسل شيء.');
    // the two 428 shapes, keyed on the body's `error`; a bare 428 with no code stays verbatim
    expect(
      commandErrorText(ar, 'lock', 'Pixel 7',
          http(428, {'error': 'parental_consent_required', 'childId': 'child-1'})),
      'لم يُرسل «قفل» إلى Pixel 7: لا توجد موافقة سارية لهذا الطفل، لذلك المراقبة متوقفة. افتح «موافقة الوالدين» في صفحة الطفل لمعرفة السبب.',
    );
    expect(
      commandErrorText(ar, 'lock', 'Pixel 7',
          http(428, {'error': 'consent_jurisdiction_mismatch', 'childId': 'child-1'})),
      'لم يُرسل «قفل» إلى Pixel 7: أُعطيت موافقة هذا الطفل لمنطقة غير منطقة عائلتك، لذلك المراقبة متوقفة. افتح «موافقة الوالدين» في صفحة الطفل للتفاصيل.',
    );
    expect(commandErrorText(ar, 'lock', 'Pixel 7', http(428, {'error': 'something_else'})),
        isNot(contains('something_else')),
        reason: 'R-ID-1: unmapped 428 codes do not leak onto screen');
    expect(commandErrorText(ar, 'ring', 'Pixel 7', 'some_new_code'), isNot(contains('some_new_code')),
        reason: 'R-ID-1: unknown codes stay behind the localized failure sentence');
  });

  testWidgets('a 429 on lock reads as "try again in a minute", not as Too Many Requests', (tester) async {
    const ping = LocationPing(deviceId: 'dev-1', lat: 25.3, lng: 51.5);
    final routes = standardRoutes()
      ..['POST /v1/devices/dev-1/command'] = (_) => const FakeHttpError(
          429, {'statusCode': 429, 'error': 'Too Many Requests', 'message': 'Rate limit exceeded, retry in 1 minute'});
    final api = FakeApiClient(routes);
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(
        const Scaffold(body: ChildMapSheet(child: child, ping: ping, device: device)),
        locale: const Locale('ar'),
        textDirection: TextDirection.rtl,
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('قفل الجهاز'));
    await tester.pumpAndSettle();
    expect(find.text('لم يُرسل «قفل» إلى Pixel 7: طلبات كثيرة الآن. حاول مرة أخرى بعد دقيقة.'), findsOneWidget);
    expect(find.textContaining('Too Many Requests'), findsNothing);
  });

  testWidgets('a refused geofence reads as the owner sentence, not permission_required', (tester) async {
    final routes = standardRoutes()
      ..['POST /v1/location/geofences'] =
          (_) => const FakeHttpError(403, {'error': 'permission_required', 'permission': 'location'});
    final api = FakeApiClient(routes);
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(
        const Scaffold(body: GeofenceCreateDialog(children: [child], initialCenter: LatLng(25.3, 51.5))),
        locale: const Locale('ar'),
        textDirection: TextDirection.rtl,
      ),
    ));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'المدرسة');
    await tester.tap(find.text(ar.familyMapCreate));
    await tester.pumpAndSettle();
    expect(find.text('يمكن لمدير العائلة منحك حق الوصول إلى هذا.'), findsOneWidget);
    expect(find.textContaining('permission_required'), findsNothing);
  });

  // #437 part A: a write refused for consent is not a command refusal — the sentence must not name a
  // command, and it must send the parent to the page that can explain it. Literals again (#429).
  testWidgets('a geofence write refused for consent says why, not the raw 428', (tester) async {
    final routes = standardRoutes()
      ..['POST /v1/location/geofences'] =
          (_) => const FakeHttpError(428, {'error': 'parental_consent_required', 'childId': 'child-1'});
    final api = FakeApiClient(routes);
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(
        const Scaffold(body: GeofenceCreateDialog(children: [child], initialCenter: LatLng(25.3, 51.5))),
        locale: const Locale('ar'),
        textDirection: TextDirection.rtl,
      ),
    ));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'المدرسة');
    await tester.tap(find.text(ar.familyMapCreate));
    await tester.pumpAndSettle();
    expect(
        find.text(
            'لم يُحفظ هذا التغيير: لا توجد موافقة سارية لهذا الطفل، لذلك المراقبة متوقفة. افتح «موافقة الوالدين» في صفحة الطفل لمعرفة السبب.'),
        findsOneWidget);
    expect(find.textContaining('parental_consent_required'), findsNothing);
  });

  // #434 follow-up: an enforcement command is refused with 428 when consent is gone. The body's `error`
  // decides which of the two sentences, because "give consent again" and "the regions do not match" send a
  // parent to different places. Literals again (#429).
  testWidgets('a 428 on lock says the consent is withdrawn, not the raw code', (tester) async {
    const ping = LocationPing(deviceId: 'dev-1', lat: 25.3, lng: 51.5);
    final routes = standardRoutes()
      ..['POST /v1/devices/dev-1/command'] =
          (_) => const FakeHttpError(428, {'error': 'parental_consent_required', 'childId': 'child-1'});
    final api = FakeApiClient(routes);
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(
        const Scaffold(body: ChildMapSheet(child: child, ping: ping, device: device)),
        locale: const Locale('ar'),
        textDirection: TextDirection.rtl,
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('قفل الجهاز'));
    await tester.pumpAndSettle();
    expect(find.text('لم يُرسل «قفل» إلى Pixel 7: لا توجد موافقة سارية لهذا الطفل، لذلك المراقبة متوقفة. افتح «موافقة الوالدين» في صفحة الطفل لمعرفة السبب.'),
        findsOneWidget);
    expect(find.textContaining('parental_consent_required'), findsNothing);
  });

  test('readErrorText maps both consent codes and leaves a bare 428 to the screen', () {
    final options = RequestOptions(path: '/v1/rules/child-1');
    DioException http(int status, Map<String, dynamic> body) => DioException(
          requestOptions: options,
          response: Response(requestOptions: options, statusCode: status, data: body),
          type: DioExceptionType.badResponse,
        );

    expect(
        readErrorText(ar, http(428, {'error': 'parental_consent_required', 'childId': 'child-1'}), () => 'fallback'),
        'لم يُحفظ هذا التغيير: لا توجد موافقة سارية لهذا الطفل، لذلك المراقبة متوقفة. افتح «موافقة الوالدين» في صفحة الطفل لمعرفة السبب.');
    expect(
        readErrorText(ar, http(428, {'error': 'consent_jurisdiction_mismatch'}), () => 'fallback'),
        'لم يُحفظ هذا التغيير: أُعطيت موافقة هذا الطفل لمنطقة غير منطقة عائلتك. افتح «موافقة الوالدين» في صفحة الطفل للتفاصيل.');
    expect(readErrorText(ar, http(428, {'error': 'something_else'}), () => 'fallback'), 'fallback',
        reason: "a bare 428 with an unknown code stays the screen's message, not an invented sentence");
  });

  testWidgets('the add-geofence dialog reads in Arabic and asks for a label in Arabic', (tester) async {
    await pumpArabic(
      tester,
      const GeofenceCreateDialog(children: [child], initialCenter: LatLng(25.3, 51.5)),
    );
    expect(find.text(ar.familyMapAddGeofence), findsOneWidget);
    expect(find.text(ar.familyMapLabelField), findsOneWidget);
    expect(find.text(ar.familyMapRadius(250)), findsOneWidget);
    expect(find.text(ar.cancel), findsOneWidget);
    await tester.tap(find.text(ar.familyMapCreate));
    await tester.pumpAndSettle();
    expect(find.text(ar.familyMapEnterLabel), findsOneWidget);
  });
}
