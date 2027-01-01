import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/children/phone_setup_section.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// ADR-0034 decision 3 — the parent's "Phone setup" block.
///
/// Three rules this suite exists to keep: an **absent** feature key renders nothing (the phone did not say,
/// which is not the same as "not available"); `not_supported` is the *server's* word and reads as "not in this
/// version" rather than as a fault of the phone; and a device that never reported says so instead of showing an
/// empty row of failures.
String _readShared(String relative) {
  var dir = Directory.current.absolute;
  while (true) {
    final candidate = File('${dir.path}/$relative');
    if (candidate.existsSync()) return candidate.readAsStringSync();
    final parent = dir.parent;
    if (parent.path == dir.path) throw StateError('could not find $relative');
    dir = parent;
  }
}

void main() {
  Device device({
    Map<String, String>? features,
    List<String> missing = const [],
    bool stale = false,
    int? others,
    List<String> kinds = const [],
    bool withSetup = true,
    DateTime? setupCompletedAt,
    bool includeSetupCompletedAt = true,
    String platform = 'android',
    String? notificationsOffSince,
    String? childAccount,
  }) =>
      Device.fromJson({
        'id': 'dev-1',
        'childId': 'child-1',
        'platform': platform,
        'model': 'Pixel 7a',
        'osVersion': '15',
        'status': 'online',
        'batteryPct': 80,
        if (includeSetupCompletedAt)
          'setupCompletedAt': setupCompletedAt?.toIso8601String(),
        if (withSetup)
          'setup': {
            'reportedAt': '2026-11-10T09:15:00.000Z',
            'stale': stale,
            'features': features ?? <String, String>{},
            'missing': missing,
            if (notificationsOffSince != null)
              'notificationsOffSince': notificationsOffSince,
            if (childAccount != null) 'childAccount': childAccount,
            'profiles':
                others == null ? null : {'others': others, 'kinds': kinds},
          },
      });

  Future<void> pump(WidgetTester tester, Device d,
      {Locale locale = const Locale('en'), String? childName, DateTime? now}) async {
    await tester.pumpWidget(MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
          body: SingleChildScrollView(
              child: PhoneSetupSection(
                  device: d, childName: childName, now: now))),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('notifications off stays on the page with the time it started',
      (tester) async {
    await pump(
        tester,
        device(
            missing: ['notifications'],
            notificationsOffSince: '2026-11-10T08:00:00.000Z'));
    // In the phone's own clock, which is 12 hours here.
    final line = tester.widget<Text>(find.textContaining('OSRA Kids notifications')).data!;
    expect(
        line.replaceAll(RegExp('[\u2066-\u2069]'), ''),
        matches(RegExp(
            r'^• OSRA Kids notifications\nOff since Nov \d+, 2026 \d+:00\u00A0[AP]M$')));

    // A phone that did not say when still shows the problem, without a made-up time.
    await pump(tester, device(missing: ['notifications']));
    expect(find.text('• OSRA Kids notifications'), findsOneWidget);
    expect(find.textContaining('Off since'), findsNothing);
  });

  group('an iPhone whose stored rules are not in force', () {
    const limited = {'app_blocking': 'degraded', 'screen_time': 'degraded'};
    const sentence =
        'Your latest rules are not active on this iPhone yet. Open OSRA Kids on it while it is online, and it will try again.';

    testWidgets('says so, and is not called protected', (tester) async {
      await pump(
          tester,
          device(
              platform: 'ios',
              features: limited,
              setupCompletedAt: DateTime.utc(2026, 12, 24)));
      expect(find.text(sentence), findsOneWidget);
      expect(find.text('This phone is protected.'), findsNothing);
    });

    // The report in `device()` came in at 09:15 UTC.
    testWidgets('waits 15 minutes, but never says protected meanwhile',
        (tester) async {
      final d = device(
          platform: 'ios',
          features: limited,
          setupCompletedAt: DateTime.utc(2026, 11, 10));
      await pump(tester, d, now: DateTime.utc(2026, 11, 10, 9, 29, 59));
      expect(find.text(sentence), findsNothing);
      expect(find.text('This phone is protected.'), findsNothing);
      await pump(tester, d, now: DateTime.utc(2026, 11, 10, 9, 30));
      expect(find.text(sentence), findsOneWidget);
    });

    testWidgets('no sentence once the rules are in force', (tester) async {
      await pump(
          tester,
          device(
              platform: 'ios',
              features: {'app_blocking': 'ready', 'screen_time': 'ready'}));
      expect(find.text(sentence), findsNothing);
    });

    testWidgets('no sentence for another platform or the web filter alone',
        (tester) async {
      await pump(tester, device(features: limited));
      expect(find.text(sentence), findsNothing);
      await pump(tester,
          device(platform: 'ios', features: {'web_filter': 'degraded'}));
      expect(find.text(sentence), findsNothing);
    });

    testWidgets('fits in every language with large text', (tester) async {
      for (final locale in AppLocalizations.supportedLocales) {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await pump(tester, device(platform: 'ios', features: limited),
            locale: locale);
        expect(
            find.text(
                lookupAppLocalizations(locale).phoneSetupRulesNotActive),
            findsOneWidget,
            reason: '$locale');
        expect(tester.takeException(), isNull, reason: '$locale');
      }
    });
  });

  // Mutants: drop the "all in place" guard, keep the red chip beside the open step, use the warning colour for it.
  group("the child's account on a Windows computer", () {
    const title = "Your child's account";
    const choose =
        'Choose the Windows account your child uses on this computer.';
    const noAnswer =
        "OSRA Kids can't check your child's account on this computer. Restart the computer.";
    const allInPlace = 'Every permission this computer needs is in place.';
    const unavailable = {'child_account_admin': 'unavailable'};

    testWidgets('none chosen: an open step without a warning, and no chip',
        (tester) async {
      await pump(
          tester,
          device(
              platform: 'windows',
              features: {'web_filter': 'ready', ...unavailable},
              childAccount: 'not_named'));
      expect(find.text(title), findsOneWidget);
      expect(find.text(choose), findsOneWidget);
      expect(find.byIcon(Icons.priority_high), findsNothing);
      expect(find.text('Web filter · Ready'), findsOneWidget);
      expect(find.textContaining('Standard account'), findsNothing);
      expect(find.text(allInPlace), findsNothing);
      expect(find.text(noAnswer), findsNothing);
    });

    testWidgets('chosen without an answer: the sentence, and never "ready"',
        (tester) async {
      await pump(
          tester,
          device(
              platform: 'windows',
              features: unavailable,
              childAccount: 'no_answer'));
      expect(find.text(noAnswer), findsOneWidget);
      expect(find.byIcon(Icons.priority_high), findsOneWidget);
      expect(find.textContaining('Standard account'), findsNothing);
      expect(find.text(title), findsNothing);
      expect(find.text(allInPlace), findsNothing);
    });

    testWidgets('the first day without an answer is not "all in place" either',
        (tester) async {
      await pump(tester, device(platform: 'windows', features: unavailable));
      expect(find.text(allInPlace), findsNothing);
      expect(find.textContaining('Standard account'), findsNothing);
      expect(find.text(noAnswer), findsNothing);
    });

    testWidgets('gone with the answer, and nothing new when nothing is said',
        (tester) async {
      for (final state in ['ready', 'degraded']) {
        await pump(
            tester,
            device(
                platform: 'windows', features: {'child_account_admin': state}));
        expect(find.text(title), findsNothing);
        expect(find.text(noAnswer), findsNothing);
        expect(find.text(allInPlace), findsOneWidget);
      }
      // A value this build does not know is no reason to say something false.
      await pump(tester,
          device(platform: 'windows', childAccount: 'something_new'));
      expect(find.text(title), findsNothing);
      expect(find.text(noAnswer), findsNothing);
    });

    testWidgets('the block is called "Computer setup" on a computer only',
        (tester) async {
      for (final (platform, heading, other) in [
        ('windows', 'Computer setup', 'Phone setup'),
        ('macos', 'Computer setup', 'Phone setup'),
        ('android', 'Phone setup', 'Computer setup'),
        ('ios', 'Phone setup', 'Computer setup'),
      ]) {
        await pump(tester, device(platform: platform));
        expect(find.text(heading), findsOneWidget, reason: platform);
        expect(find.text(other), findsNothing, reason: platform);
      }
    });

    testWidgets('a missing permission is still listed beside it',
        (tester) async {
      await pump(
          tester,
          device(
              platform: 'windows',
              missing: ['web_filter'],
              childAccount: 'not_named'));
      expect(find.text(title), findsOneWidget);
      expect(find.textContaining('• '), findsOneWidget);
    });

    testWidgets('fits in every language with large text', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      for (final locale in AppLocalizations.supportedLocales) {
        final l10n = lookupAppLocalizations(locale);
        for (final (state, text) in [
          ('not_named', l10n.phoneSetupChildAccountChoose),
          ('no_answer', l10n.phoneSetupChildAccountNoAnswer),
        ]) {
          await pump(tester,
              device(platform: 'windows', childAccount: state),
              locale: locale);
          expect(find.text(text), findsOneWidget, reason: '$locale $state');
          expect(tester.takeException(), isNull, reason: '$locale $state');
        }
      }
    });
  });

  testWidgets('a phone that never reported says so, and shows no failures',
      (tester) async {
    await pump(tester, device(withSetup: false));
    expect(find.text('This phone has not reported what it can do yet.'),
        findsOneWidget);
    expect(find.byKey(const ValueKey('phoneSetupSection')), findsNothing);
    expect(find.text('Ready'), findsNothing);
  });

  testWidgets(
      'the four states read as the product says, and an absent key renders nothing',
      (tester) async {
    await pump(
      tester,
      device(features: {
        'lock_screen': 'ready',
        'web_filter': 'degraded',
        'pause_internet': 'unavailable',
        'notification_scan': 'not_supported',
      }),
    );
    expect(find.text('Lock screen · Ready'), findsOneWidget);
    expect(find.text('Web filter · Limited'), findsOneWidget);
    expect(find.text('Pause internet · Not available'), findsOneWidget);
    // The server's word, not a fault of the phone: the Play artefact cannot do it at all.
    expect(
        find.text('Notification scan · Not in this version'), findsOneWidget);
    // `call_sms_log` was never reported: no chip, and certainly not "Not available".
    expect(find.textContaining('Calls and texts'), findsNothing);
  });

  testWidgets(
      'Windows and Mac administrator accounts show the weak-protection warning',
      (tester) async {
    for (final platform in ['windows', 'macos']) {
      await pump(
          tester,
          device(
              platform: platform,
              features: {'child_account_admin': 'degraded'}),
          childName: 'Alex');
      expect(find.textContaining('Alex'), findsOneWidget);
      expect(
          find.textContaining('account on this computer is an administrator'),
          findsOneWidget);
      expect(find.textContaining('Use a standard account for full protection.'),
          findsOneWidget);
      expect(find.text('Standard account · Limited'), findsOneWidget);
      expect(find.textContaining('child_account_admin'), findsNothing,
          reason:
              'the feature chip must use the Bureau label, not the wire key');
    }
    await pump(tester, device(features: {'child_account_admin': 'degraded'}));
    expect(find.textContaining('account on this computer is an administrator'),
        findsNothing);
  });

  testWidgets('the fix list names the grants a parent can act on',
      (tester) async {
    await pump(
      tester,
      device(missing: ['accessibility', 'location']),
    );
    expect(find.text('Setting up this phone: 2 steps left'), findsOneWidget);
    expect(find.text('What to fix on the phone'), findsNothing);
    expect(find.text('• Accessibility service'), findsOneWidget);
    expect(find.text('• Location (allow all the time)'), findsOneWidget);
    expect(find.text('Every permission this phone needs is in place.'),
        findsNothing);
  });

  testWidgets(
      'an incomplete setup names its remaining step count and keeps the grant labels',
      (tester) async {
    await pump(tester, device(missing: ['accessibility', 'location']));
    expect(find.text('Setting up this phone: 2 steps left'), findsOneWidget);
    expect(find.text('What to fix on the phone'), findsNothing);
    expect(find.text('• Accessibility service'), findsOneWidget);
    expect(find.text('• Location (allow all the time)'), findsOneWidget);
  });

  testWidgets(
      'a completed setup is protected, while a later missing grant still needs repair',
      (tester) async {
    final completed = DateTime.parse('2026-11-26T01:00:00.000Z');
    await pump(tester, device(setupCompletedAt: completed));
    expect(find.text('This phone is protected.'), findsOneWidget);
    expect(find.text('Every permission this phone needs is in place.'),
        findsNothing);

    await pump(
        tester, device(setupCompletedAt: completed, missing: ['overlay']));
    expect(find.text('What to fix on the phone'), findsOneWidget);
    expect(find.textContaining('steps left'), findsNothing);
    expect(find.text('• Display over other apps'), findsOneWidget);
  });

  testWidgets('nothing missing is said plainly, not left blank',
      (tester) async {
    await pump(tester, device(features: {'lock_screen': 'ready'}));
    expect(find.text('Every permission this phone needs is in place.'),
        findsOneWidget);
    expect(find.text('What to fix on the phone'), findsNothing);
  });

  testWidgets('a second space is named, and zero spaces says nothing at all',
      (tester) async {
    await pump(tester, device(others: 1, kinds: ['clone']));
    expect(find.textContaining('cloned apps'), findsOneWidget);

    await pump(tester, device(others: 0));
    expect(find.textContaining('another space'), findsNothing);
    expect(find.textContaining('cloned apps'), findsNothing);
  });

  testWidgets('a stale report says so, with the age', (tester) async {
    await pump(tester, device(stale: true, features: {'lock_screen': 'ready'}));
    expect(find.textContaining('may not have caught up'), findsOneWidget);
  });

  testWidgets(
      'the Arabic copy renders, so the block is not English-only on an Arabic phone',
      (tester) async {
    await pump(
      tester,
      device(features: {'lock_screen': 'ready'}, missing: ['accessibility']),
      locale: const Locale('ar'),
    );
    expect(find.text('إعداد الهاتف'), findsOneWidget);
    expect(find.text('شاشة القفل · جاهز'), findsOneWidget);
    expect(find.text('• خدمة إمكانية الوصول (تسهيل الاستخدام)'), findsOneWidget);
  });

  testWidgets('Arabic setup counts use the right plural forms', (tester) async {
    final cases = <int, List<String>>{
      1: ['accessibility'],
      2: ['accessibility', 'location'],
      3: ['accessibility', 'location', 'overlay'],
      11: [
        'accessibility',
        'location',
        'overlay',
        'battery',
        'usb_debugging',
        'notification_listener',
        'web_filter',
        'private_dns',
        'device_admin',
        'usage_access',
        'family_controls'
      ],
    };
    final expected = <int, String>{
      1: 'إعداد هذا الهاتف: تبقى خطوة واحدة',
      2: 'إعداد هذا الهاتف: تبقى خطوتان',
      3: 'إعداد هذا الهاتف: تبقى 3 خطوات',
      11: 'إعداد هذا الهاتف: تبقى 11 خطوة',
    };
    for (final entry in cases.entries) {
      await pump(tester, device(missing: entry.value),
          locale: const Locale('ar'));
      expect(find.text(expected[entry.key]!), findsOneWidget,
          reason: 'Arabic count ${entry.key}');
    }
  });

  testWidgets(
      'all grant keys get a human label, and the list matches the shared vocabulary',
      (tester) async {
    // #552 review, point 1: three keys (full_screen_intent, family_controls, background_refresh) reached the
    // screen as raw wire names. Looping the whole vocabulary is what makes a *future* grant fail here instead.
    final source = _readShared('packages/shared-types/src/capabilities.ts');
    final block =
        RegExp(r'export const GRANT_KEYS = \[([^\]]*)\]', dotAll: true)
            .firstMatch(source)!
            .group(1)!;
    final shared = RegExp("\"([a-z_]+)\"")
        .allMatches(block)
        .map((m) => m.group(1)!)
        .toList();
    expect(shared.length, 16,
        reason:
            'the vocabulary grew or shrank; update the widget and this row together');
    expect(PhoneSetupSection.grantKeys, shared,
        reason:
            'the widget must carry the same order and the same keys as the server');

    await pump(tester, device(missing: PhoneSetupSection.grantKeys));
    for (final key in PhoneSetupSection.grantKeys) {
      expect(find.text('• $key'), findsNothing,
          reason: '$key has no human label');
    }
    // And each one is present as *something* meant for a parent, not silently dropped.
    expect(find.textContaining('• '), findsNWidgets(shared.length));
  });

  testWidgets('another space with no named kind still says there is one',
      (tester) async {
    // #552 review, point 2: `others: 1` with empty or unknown kinds showed nothing at all.
    await pump(tester, device(others: 1, kinds: const []));
    expect(find.textContaining('another space'), findsOneWidget);

    await pump(
        tester, device(others: 2, kinds: const ['a_kind_from_the_future']));
    expect(find.textContaining('another space'), findsOneWidget);
  });

  testWidgets(
      '#1454 item 5: retired pause_screen feature is hidden even when reported by an older child APK',
      (tester) async {
    await pump(
      tester,
      device(features: {
        'lock_screen': 'ready',
        'pause_screen': 'unavailable',
        'pause_internet': 'ready',
      }),
    );
    expect(find.textContaining('Lock screen'), findsOneWidget);
    expect(find.textContaining('Pause internet'), findsOneWidget);
    expect(find.textContaining('Pause screen'), findsNothing);
    expect(find.textContaining('pause_screen'), findsNothing);
  });

  testWidgets(
      'a reported iOS device keeps repair copy instead of first-setup counts',
      (tester) async {
    await pump(tester, device(platform: 'ios', missing: ['family_controls']));
    expect(find.text('What to fix on the phone'), findsOneWidget);
    expect(find.textContaining('steps left'), findsNothing);
  });

  testWidgets(
      'a legacy Android response without the completion field keeps repair copy',
      (tester) async {
    await pump(
        tester,
        device(
            includeSetupCompletedAt: false,
            missing: ['accessibility', 'location']));
    expect(find.text('What to fix on the phone'), findsOneWidget);
    expect(find.textContaining('steps left'), findsNothing);
  });
}
