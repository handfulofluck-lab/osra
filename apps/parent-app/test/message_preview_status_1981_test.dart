import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/children/phone_setup_section.dart';
import 'package:familyshield_parent/features/social/message_preview_status.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'test_app.dart';

/// ADR-0090 (#1981): the line that says whether a child's phone checks incoming message previews.
void main() {
  const words = ['running', 'needs_notice', 'needs_access', 'not_confirmed', 'not_available'];

  Device phone(Object? word,
          {bool awaitingRestart = false, String id = 'dev-1', Map<String, String> features = const {'lock_screen': 'ready'}}) => Device.fromJson({
        'id': id,
        'childId': 'child-1',
        'platform': 'android',
        'model': 'Pixel 7a',
        'osVersion': '15',
        'status': 'online',
        'batteryPct': 80,
        'awaitingRestart': awaitingRestart,
        'messagePreviews': word,
        'setup': {
          'reportedAt': '2026-12-25T09:15:00.000Z',
          'features': features,
          'missing': <String>[],
        },
      });

  Future<void> pump(WidgetTester tester, Widget child, {Locale locale = const Locale('en')}) async {
    await tester.pumpWidget(localizedTestApp(
      Scaffold(body: SingleChildScrollView(child: child)),
      locale: locale,
      theme: AppTheme.light,
    ));
    await tester.pumpAndSettle();
  }

  final line = find.byKey(const ValueKey('messagePreviews-dev-1'));

  testWidgets('each word has its own text, and only "running" says that it checks', (tester) async {
    final seen = <String>{};
    for (final word in words) {
      await pump(tester, MessagePreviewStatusLine(device: phone(word)));
      final texts = tester
          .widgetList<Text>(find.descendant(of: line, matching: find.byType(Text)))
          .map((t) => t.data!)
          .toList();
      expect(texts.first, 'Incoming message previews');
      expect(seen.add(texts.last), isTrue, reason: word);
      expect(texts.last.startsWith('OSRA checks'), word == 'running', reason: word);
    }
  });

  testWidgets('a word from a newer server never reads as running', (tester) async {
    // Mutant: a default branch that falls back to "running".
    await pump(tester, MessagePreviewStatusLine(device: phone('a_word_from_the_future')));
    expect(find.textContaining("hasn't confirmed"), findsOneWidget);
  });

  testWidgets('the steps name the place and the button on the child\'s phone', (tester) async {
    await pump(tester, MessagePreviewStatusLine(device: phone('needs_notice')));
    expect(find.textContaining('open the parent settings and tap “Incoming message previews”'), findsOneWidget);
    await pump(tester, MessagePreviewStatusLine(device: phone('needs_access')));
    expect(find.textContaining('notification access is off. Open OSRA Kids there'), findsOneWidget);
  });

  testWidgets('nothing is shown without a word, or while protection is starting again', (tester) async {
    // Mutant: showing "not confirmed" for a missing word puts the line on every phone while previews are off.
    for (final device in [phone(null), phone(''), phone('running', awaitingRestart: true)]) {
      await pump(tester, MessagePreviewStatusLine(device: device));
      expect(line, findsNothing);
    }
  });

  testWidgets('"Phone setup" shows it too', (tester) async {
    await pump(tester, PhoneSetupSection(device: phone('needs_notice')));
    expect(line, findsOneWidget);
    await pump(tester, PhoneSetupSection(device: phone(null)));
    expect(line, findsNothing);
  });

  testWidgets('the line about the country stands once, without a phone\'s name', (tester) async {
    // Mutants: one line per phone; "Phone setup", which stands once per phone, repeats it.
    await pump(
        tester,
        Column(children: MessagePreviewStatusLine.forDevices(
            [phone('not_available', id: 'a'), phone('not_available', id: 'b')])));
    expect(find.textContaining('Not available in the United States'), findsOneWidget);
    expect(find.textContaining('Pixel'), findsNothing);
    await pump(tester, PhoneSetupSection(device: phone('not_available')));
    expect(line, findsNothing);
  });

  test('"Ready" needs the screen and the notifications, and nothing is said about a phone without a word', () {
    // Mutants: "ready" from previews alone, from the screen alone, or while protection is starting again.
    const screen = {'app_blocking': 'ready', 'notification_scan': 'not_supported'};
    const none = {'app_blocking': 'unavailable', 'notification_scan': 'not_supported'};
    String? state(Device d) => MessagePreviewStatusLine.chatCheckState(d);
    expect(state(phone('running', features: screen)), 'ready');
    expect(state(phone('running', features: none)), 'degraded');
    expect(state(phone('running', features: screen, awaitingRestart: true)), 'degraded');
    for (final word in words.skip(1)) {
      // Mutant: "Limited" for a family whose country closes every chat check.
      final onScreen = word == 'not_available' ? 'unavailable' : 'degraded';
      expect(state(phone(word, features: screen)), onScreen, reason: word);
      expect(state(phone(word, features: none)), 'unavailable', reason: word);
    }
    expect(state(phone(null, features: screen)), isNull);
  });

  testWidgets('"Phone setup" doesn\'t also call the check "Not in this version"', (tester) async {
    const features = {'notification_scan': 'not_supported'};
    await pump(tester, PhoneSetupSection(device: phone('running', features: features)));
    expect(find.textContaining('Not in this version'), findsNothing);
    await pump(tester, PhoneSetupSection(device: phone(null, features: features)));
    expect(find.textContaining('Not in this version'), findsOneWidget);
  });

  test('a renamed phone keeps its word and its restart state', () {
    final renamed = phone('running', awaitingRestart: true).withDisplayName('School phone');
    expect(renamed.messagePreviews, 'running');
    expect(renamed.awaitingRestart, isTrue);
  });

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets('fits 320 px at 200 % text in ${locale.languageCode}', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      for (final word in words) {
        await pump(tester, MessagePreviewStatusLine(device: phone(word), deviceName: 'Living room tablet'),
            locale: locale);
        expect(tester.takeException(), isNull, reason: word);
      }
    });
  }
}
