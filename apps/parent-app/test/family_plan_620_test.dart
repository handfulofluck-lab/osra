import 'dart:async';

import 'package:familyshield_parent/app.dart' show appRoutes;
import 'package:familyshield_parent/features/plan/family_plan.dart';
import 'package:familyshield_parent/features/plan/plan_controller.dart';
import 'package:familyshield_parent/features/plan/plan_screen.dart';
import 'package:familyshield_parent/features/plan/store_billing.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'test_app.dart';

/// #620 / #621, ADR-0041 D3: the family plan screen. The store is a fake, so no row can open a purchase sheet
/// or charge anyone; `buys` counts every time the app would have.
const _account = '0123456789abcdef0123456789abcdef';

class FakeStore implements StoreBilling {
  FakeStore(this.store);

  @override
  final PlanStore store;
  final _out = StreamController<List<StorePurchase>>.broadcast();
  final List<(PlanPeriod, String)> buys = [];
  final List<String> finished = [];
  int restores = 0;
  int offersAsked = 0;
  int managed = 0;

  /// What this store account already owns: `restore` hands it over.
  List<StorePurchase> owned = const [];
  List<PlanOffer> onSale = const [
    PlanOffer(period: PlanPeriod.monthly, price: r'$1.23'),
    PlanOffer(period: PlanPeriod.yearly, price: r'$12.34'),
  ];
  Object? buyError;

  void report(StorePurchaseStatus status, {String proof = 'proof-1'}) => _out.add([
        StorePurchase(status: status, productId: PlanPeriod.monthly.productId, proof: proof),
      ]);

  @override
  Stream<List<StorePurchase>> get purchases => _out.stream;
  @override
  Future<List<PlanOffer>> offers() async {
    offersAsked++;
    return onSale;
  }

  @override
  Future<bool> buy(PlanOffer offer, {required String accountId}) async {
    buys.add((offer.period, accountId));
    if (buyError case final error?) throw error;
    return true;
  }

  @override
  Future<void> restore() async {
    restores++;
    _out.add(owned);
  }

  @override
  Future<void> finish(StorePurchase purchase) async => finished.add(purchase.proof);
  @override
  Future<bool> manage() async {
    managed++;
    return true;
  }
}

Map<String, dynamic> _plan(String status,
        {String? on, bool owner = true, bool renews = false, String until = '2099-01-12T09:00:00.000Z'}) =>
    {
      'plan': status == 'active' || status == 'grace' ? 'family' : null,
      'status': status,
      'until': status == 'active' ? until : null,
      'auto_renews': renews,
      'source': on,
      'manage_on': on,
      if (owner) 'store_account_id': _account,
    };

/// A plan that will not renew and has this many days left.
Map<String, dynamic> _ending(int days, {bool owner = true, bool renews = false}) => _plan('active',
    on: 'google_play',
    owner: owner,
    renews: renews,
    until: DateTime.now().add(Duration(days: days, hours: -1)).toUtc().toIso8601String());

/// #2484: OSRA's own free trial with this many days left; zero or less when it is over.
Map<String, dynamic> _trial(int days, {bool owner = true}) {
  final end = DateTime.now().add(Duration(days: days, hours: -1)).toUtc().toIso8601String();
  return {
    ..._plan(days > 0 ? 'active' : 'none', owner: owner, until: end),
    'source': days > 0 ? 'trial' : null,
    'trial_until': end,
  };
}

class _Rig {
  _Rig({this.store = PlanStore.googlePlay, required Map<String, dynamic> plan, this.emailVerified = true})
      : serverPlan = plan;

  final PlanStore store;
  Map<String, dynamic> serverPlan;
  bool emailVerified;
  Object? Function()? verify;
  late final billing = FakeStore(store);
  late final api = FakeApiClient({
    'GET /v1/family/entitlement': (_) => serverPlan,
    'GET /v1/family/me': (_) => {
          'family': {'id': 'f', 'name': 'F', 'region': 'AE'},
          'parent': {'id': 'p', 'email': 'p@example.com', 'emailVerified': emailVerified},
        },
    'POST /v1/billing/google/verify': (_) => _verified(),
    'POST /v1/billing/apple/verify': (_) => _verified(),
  });

  Object? _verified() {
    if (verify case final answer?) return answer();
    serverPlan = _plan('active', on: store.wire, renews: true);
    return {'state': 'active'};
  }

  List<RecordedRequest> get reports => [
        for (final r in api.requests)
          if (r.method == 'POST') r
      ];

  Future<void> pump(WidgetTester tester,
      {Widget home = const PlanScreen(),
      Locale locale = const Locale('en'),
      bool enabled = true,
      bool frame = false}) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        storeBillingProvider.overrideWithValue(billing),
        planEnabledProvider.overrideWithValue(enabled),
      ],
      child: RepaintBoundary(
        key: const ValueKey('frameRoot'),
        child: localizedTestApp(home,
            locale: locale, theme: frame ? withFrameFonts(AppTheme.light) : AppTheme.light),
      ),
    ));
    await _settle(tester);
  }
}

Finder _key(String key) => find.byKey(ValueKey(key));
final _buy = _key('planBuy-monthly');
AppLocalizations _l10n(WidgetTester tester) => AppLocalizations.of(tester.element(find.byType(PlanScreen)));
bool _enabled(WidgetTester tester, Finder finder) =>
    tester.widget<ButtonStyleButton>(finder).onPressed != null;

/// The fake server answers on a timer, which a settled screen does not wait for.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  if (finder.evaluate().isEmpty) {
    await tester.scrollUntilVisible(finder, 100, scrollable: find.byType(Scrollable).first);
  }
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await _settle(tester);
}

void main() {
  group('who may buy', () {
    testWidgets('an owner with no plan sees both prices as the store writes them, and the terms',
        (tester) async {
      final rig = _Rig(plan: _plan('none'));
      await rig.pump(tester);
      expect(find.textContaining(r'$1.23'), findsOneWidget);
      expect(find.textContaining(r'$12.34'), findsOneWidget);
      expect(find.text(_l10n(tester).planSubscribe), findsNWidgets(2));
      expect(_key('planLink-terms'), findsOneWidget);
      expect(_key('planLink-privacy'), findsOneWidget);
    });

    testWidgets('a family whose plan ended is asked to subscribe again', (tester) async {
      final rig = _Rig(plan: _plan('ended'));
      await rig.pump(tester);
      expect(find.text(_l10n(tester).planResubscribe), findsNWidgets(2));
    });

    for (final (status, on) in [
      ('active', 'google_play'),
      ('active', 'app_store'),
      ('active', null),
      ('grace', 'google_play'),
      ('on_hold', 'google_play'),
      ('on_hold', 'app_store'),
      ('paused', 'google_play'),
      ('pending', 'google_play'),
      ('something_new', null),
    ]) {
      testWidgets('nothing can be bought while the plan is $status on ${on ?? 'no store'}', (tester) async {
        final rig = _Rig(plan: _plan(status, on: on));
        await rig.pump(tester);
        expect(_buy, findsNothing);
        final failed = status == 'grace' || status == 'on_hold';
        expect(_key('planManage'), on == 'google_play' && !failed ? findsOneWidget : findsNothing);
        expect(_key('planUpdatePayment'), on == 'google_play' && failed ? findsOneWidget : findsNothing);
        expect(_key('planOtherStore'), on == 'app_store' ? findsOneWidget : findsNothing);
        expect(rig.billing.buys, isEmpty);
      });
    }

    testWidgets('a parent who is not the owner sees the plan and no way to buy or restore', (tester) async {
      final rig = _Rig(plan: _plan('none', owner: false))
        ..billing.owned = const [StorePurchase(status: StorePurchaseStatus.restored, proof: 'theirs')];
      await rig.pump(tester);
      expect(_key('planOwnerOnly'), findsOneWidget);
      expect(_buy, findsNothing);
      expect(_key('planRestore'), findsNothing);
      rig.billing.report(StorePurchaseStatus.paid);
      await _settle(tester);
      expect(rig.reports, isEmpty);
    });

    testWidgets('a store that sells nothing says so', (tester) async {
      final rig = _Rig(plan: _plan('none'))..billing.onSale = const [];
      await rig.pump(tester);
      expect(_key('planStoreUnavailable'), findsOneWidget);
    });
  });

  // Mutants: count 30 days; let 31 January run into March; forget that a year can lose 29 February.
  test('the first renewal is one month or one year later, never past the end of a shorter month', () {
    for (final (period, day, renews) in [
      (PlanPeriod.monthly, DateTime(2026, 12, 29), DateTime(2027, 1, 29)),
      (PlanPeriod.monthly, DateTime(2027, 1, 31), DateTime(2027, 2, 28)),
      (PlanPeriod.monthly, DateTime(2028, 1, 30), DateTime(2028, 2, 29)),
      (PlanPeriod.monthly, DateTime(2027, 2, 28), DateTime(2027, 3, 28)),
      (PlanPeriod.yearly, DateTime(2026, 12, 29, 23, 59), DateTime(2027, 12, 29)),
      (PlanPeriod.yearly, DateTime(2028, 2, 29), DateTime(2029, 2, 28)),
    ]) {
      expect(period.firstRenewal(day), renews, reason: '$period $day');
    }
  });

  testWidgets('each price names its first renewal, and the store is named for the final price with tax', (tester) async {
    tester.view
      ..physicalSize = const Size(390, 1600)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final plan in [_plan('none'), _trial(14), _trial(0), _plan('ended')]) {
      await _Rig(plan: plan).pump(tester);
      final t = _l10n(tester);
      for (final period in PlanPeriod.values) {
        final line = tester.widget<Text>(_key('planRenews-${period.name}')).data!;
        final day = period.firstRenewal(DateTime.now());
        expect(line, allOf(startsWith('Renews on '), contains('${day.day}'), contains('${day.year}')));
      }
      expect(find.text(t.planFinalPrice(planStoreName(t, PlanStore.googlePlay))), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    }
    await (_Rig(plan: _plan('none'))..billing.onSale = const []).pump(tester);
    expect(_key('planRenews-monthly'), findsNothing);
    expect(_key('planFinalPrice'), findsNothing);
  });

  // Mutant: leave the parent at the bottom, next to the button they tapped.
  testWidgets('the answer to a tap at the bottom comes into view on a small phone', (tester) async {
    tester.view
      ..physicalSize = const Size(320, 568)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _Rig(plan: _plan('none')).pump(tester);
    await _tap(tester, _key('planRestore'));
    await tester.pumpAndSettle();
    expect(_key('planNotice').hitTestable(), findsOneWidget);
  });

  group('free trial (#2484)', () {
    // Mutants: leave the trial out of canBuy; drop the sentence about the lost days; count the days one short.
    testWidgets('on the first day an owner sees the days, the end, both prices and what a purchase ends',
        (tester) async {
      final rig = _Rig(plan: _trial(14));
      await rig.pump(tester);
      final t = _l10n(tester);
      expect(find.text(t.trialActive), findsOneWidget);
      expect(find.textContaining('14 days left'), findsOneWidget);
      expect(find.text(t.trialNoCharge), findsOneWidget);
      expect(find.textContaining(r'$1.23'), findsOneWidget);
      expect(find.text(t.planSubscribe), findsNWidgets(2));
      final lost = find.text(t.trialLostDays(14));
      expect(lost, findsOneWidget);
      expect(tester.getTopLeft(lost).dy, lessThan(tester.getTopLeft(_buy).dy));
      await _tap(tester, _buy);
      expect(rig.billing.buys, [(PlanPeriod.monthly, _account)]);
    });

    testWidgets('a parent who is not the owner sees the days and no way to buy', (tester) async {
      await _Rig(plan: _trial(14, owner: false)).pump(tester);
      expect(find.textContaining('14 days left'), findsOneWidget);
      expect(_key('trialLostDays'), findsNothing);
      expect(_buy, findsNothing);
    });

    testWidgets('in the last days the end is said once on the plan screen', (tester) async {
      await _Rig(plan: _trial(3)).pump(tester);
      expect(find.textContaining('free trial ends on'), findsOneWidget);
      expect(_key('planWarning'), findsNothing);
    });

    // Mutant: keep "subscribe again" or "you have no plan" for a family that never subscribed.
    testWidgets('after the trial it says so and offers to subscribe, not to subscribe again', (tester) async {
      await _Rig(plan: _trial(0)).pump(tester);
      final t = _l10n(tester);
      expect(find.text(t.trialEnded), findsOneWidget);
      expect(find.text(t.planNone), findsNothing);
      expect(find.text(t.planSubscribe), findsNWidgets(2));
      expect(_key('trialLostDays'), findsNothing);
    });

    // Hydrogen and Biso, 31 Dec. Mutant: ask this phone's clock whether the trial is over.
    testWidgets('a phone whose clock is slow still says that the trial has ended', (tester) async {
      final end = DateTime.now().add(const Duration(minutes: 1)).toUtc().toIso8601String();
      final plan = {..._trial(0), 'trial_until': end};
      await _Rig(plan: plan).pump(tester);
      final t = _l10n(tester);
      expect(find.text(t.trialEnded), findsOneWidget);
      expect(find.text(t.trialActive), findsNothing);
      expect(find.text(t.trialNoCharge), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await _Rig(plan: plan).pump(tester, home: const Scaffold(body: PlanBanner()));
      expect(find.textContaining(t.trialEnded), findsOneWidget);
    });

    testWidgets('a subscription after the trial shows nothing about free days', (tester) async {
      await _Rig(plan: _plan('active', on: 'google_play', renews: true)).pump(tester);
      expect(find.text(_l10n(tester).planActive), findsOneWidget);
      expect(_key('trialNoCharge'), findsNothing);
      expect(_buy, findsNothing);
    });

    testWidgets('Home is silent at first, warns every parent in the last 7 days and after the end',
        (tester) async {
      for (final (days, owner, shown) in [
        (14, true, false),
        (8, true, false),
        (7, true, true),
        (1, false, true),
        (0, true, true),
        (0, false, true),
      ]) {
        await _Rig(plan: _trial(days, owner: owner)).pump(tester, home: const Scaffold(body: PlanBanner()));
        expect(_key('planBanner'), shown ? findsOneWidget : findsNothing, reason: '$days days, owner $owner');
        if (shown) {
          final t = AppLocalizations.of(tester.element(find.byType(PlanBanner)));
          expect(find.textContaining('free trial'), findsOneWidget);
          expect(find.text(owner ? t.planSubscribe : t.planTitle), findsOneWidget);
        }
        await tester.pumpWidget(const SizedBox());
      }
    });
  });

  group('buying', () {
    testWidgets('on Android: the family id goes to Play, the token to our server, and the plan shows',
        (tester) async {
      final rig = _Rig(plan: _plan('none'));
      await rig.pump(tester);
      await _tap(tester, _buy);
      expect(rig.billing.buys, [(PlanPeriod.monthly, _account)]);
      expect(_enabled(tester, _buy), isFalse);

      rig.billing.report(StorePurchaseStatus.paid);
      await _settle(tester);
      expect(rig.reports.single.path, '/v1/billing/google/verify');
      expect(
          rig.reports.single.body, {'purchaseToken': 'proof-1', 'productId': 'com.osratech.family.monthly'});
      expect(rig.billing.finished, ['proof-1']);
      expect(find.text(_l10n(tester).planActive), findsOneWidget);
      expect(find.text(_l10n(tester).planRenewsOn('January 12, 2099')), findsOneWidget);
      expect(_buy, findsNothing);
    });

    testWidgets('on iPhone: the signed transaction goes to the Apple route', (tester) async {
      final rig = _Rig(store: PlanStore.appStore, plan: _plan('none'));
      await rig.pump(tester);
      rig.billing.report(StorePurchaseStatus.paid);
      await _settle(tester);
      expect(rig.reports.single.path, '/v1/billing/apple/verify');
      expect(rig.reports.single.body, {'signedTransaction': 'proof-1'});
    });

    testWidgets('stops when another phone has bought it since the screen opened', (tester) async {
      final rig = _Rig(plan: _plan('none'));
      await rig.pump(tester);
      rig.serverPlan = _plan('active', on: 'app_store');
      await _tap(tester, _buy);
      expect(rig.billing.buys, isEmpty);
      expect(_key('planOtherStore'), findsOneWidget);
    });

    testWidgets('asks for a confirmed email before any money, not after', (tester) async {
      final rig = _Rig(plan: _plan('none'), emailVerified: false);
      await rig.pump(tester);
      await _tap(tester, _buy);
      expect(rig.billing.buys, isEmpty);
      expect(find.text(_l10n(tester).planConfirmEmail), findsOneWidget);
    });

    testWidgets('a cancelled sheet leaves the screen as it was', (tester) async {
      final rig = _Rig(plan: _plan('none'));
      await rig.pump(tester);
      await _tap(tester, _buy);
      rig.billing.report(StorePurchaseStatus.cancelled);
      await _settle(tester);
      expect(_key('planNotice'), findsNothing);
      expect(_enabled(tester, _buy), isTrue);
      expect(rig.reports, isEmpty);
    });

    testWidgets('a payment that has not cleared cannot be paid twice', (tester) async {
      final rig = _Rig(plan: _plan('none'));
      await rig.pump(tester);
      await _tap(tester, _buy);
      rig.billing.report(StorePurchaseStatus.pending);
      await _settle(tester);
      expect(_key('planNotice'), findsOneWidget);
      expect(_buy, findsNothing);
      expect(rig.reports, isEmpty);
    });

    testWidgets(
        'paid but not confirmed: stays open in the store, blocks a second payment, and can be retried',
        (tester) async {
      final rig = _Rig(plan: _plan('none'))..verify = () => const FakeHttpError(503);
      await rig.pump(tester);
      await _tap(tester, _buy);
      rig.billing.report(StorePurchaseStatus.paid);
      await _settle(tester);
      expect(find.text(_l10n(tester).planConfirming), findsOneWidget);
      expect(_key('planRestore'), findsNothing);
      expect(rig.billing.finished, isEmpty);
      expect(_buy, findsNothing);

      rig
        ..verify = null
        ..billing.owned = const [StorePurchase(status: StorePurchaseStatus.restored, proof: 'proof-1')];
      await _tap(tester, _key('planCheckAgain'));
      expect(rig.billing.finished, ['proof-1']);
      expect(find.text(_l10n(tester).planActive), findsOneWidget);
      expect(rig.billing.buys, hasLength(1));
    });

    testWidgets('a store that refuses because of an unfinished purchase is asked for it, not paid again',
        (tester) async {
      final rig = _Rig(plan: _plan('none'));
      await rig.pump(tester);
      rig.billing
        ..buyError = StateError('duplicate')
        ..owned = const [StorePurchase(status: StorePurchaseStatus.restored, proof: 'earlier')];
      await _tap(tester, _buy);
      expect(rig.reports.single.body['purchaseToken'], 'earlier');
      expect(find.text(_l10n(tester).planActive), findsOneWidget);
    });
  });

  group('restoring', () {
    testWidgets('a purchase the server never heard about comes back by itself', (tester) async {
      final rig = _Rig(plan: _plan('none'))
        ..billing.owned = const [StorePurchase(status: StorePurchaseStatus.restored, proof: 'lost')];
      await rig.pump(tester);
      expect(rig.reports.single.body['purchaseToken'], 'lost');
      expect(find.text(_l10n(tester).planActive), findsOneWidget);
      expect(rig.billing.buys, isEmpty);
    });

    // #2500: paid during the free days, and the store's message never reached the server. Mutant: ask only without a trial.
    for (final days in [9, 0]) {
      testWidgets('Home alone reports it, ${days > 0 ? 'during' : 'after'} the free trial', (tester) async {
        final rig = _Rig(plan: _trial(days))
          ..billing.owned = const [StorePurchase(status: StorePurchaseStatus.restored, proof: 'lost')];
        await rig.pump(tester, home: const Scaffold(body: PlanBanner()));
        expect(rig.reports.single.body['purchaseToken'], 'lost');
        expect(rig.billing.buys, isEmpty);
      });
    }

    testWidgets('while the server has not answered about a restored purchase, nothing can be bought',
        (tester) async {
      final answer = Completer<Object?>();
      final rig = _Rig(plan: _plan('none'))
        ..verify = (() => FakeDeferred(answer.future))
        ..billing.owned = const [
          StorePurchase(status: StorePurchaseStatus.restored, proof: 'first'),
          StorePurchase(status: StorePurchaseStatus.restored, proof: 'second'),
        ];
      await rig.pump(tester);
      expect(rig.reports, hasLength(1));
      expect(_enabled(tester, _buy), isFalse);
      expect(_enabled(tester, _key('planBuy-yearly')), isFalse);
      await tester.tap(_buy, warnIfMissed: false);
      await _settle(tester);
      expect(rig.billing.buys, isEmpty);

      // Refused for good, both of them: now the family may buy.
      rig.verify = () => const FakeHttpError(400);
      answer.complete(const FakeHttpError(400));
      await _settle(tester);
      expect(rig.reports, hasLength(2));
      expect(_enabled(tester, _buy), isTrue);
      await _tap(tester, _buy);
      expect(rig.billing.buys, hasLength(1));
    });

    testWidgets('an earlier payment that turns up after the tap stops the new purchase', (tester) async {
      final answer = Completer<Object?>();
      final rig = _Rig(plan: _plan('none'))..verify = () => FakeDeferred(answer.future);
      await rig.pump(tester);
      await tester.ensureVisible(_buy);
      await tester.tap(_buy);
      rig.billing.report(StorePurchaseStatus.restored, proof: 'earlier');
      await _settle(tester);
      expect(rig.reports.single.body['purchaseToken'], 'earlier');
      expect(rig.billing.buys, isEmpty);
      expect(_enabled(tester, _buy), isFalse);

      rig.serverPlan = _plan('active', on: 'google_play', renews: true);
      answer.complete({'state': 'active'});
      await _settle(tester);
      expect(find.text(_l10n(tester).planActive), findsOneWidget);
      expect(rig.billing.buys, isEmpty);
    });

    testWidgets('finds nothing, says so, and never opens a purchase', (tester) async {
      final rig = _Rig(plan: _plan('none'));
      await rig.pump(tester);
      await _tap(tester, _key('planRestore'));
      expect(find.text(_l10n(tester).planRestoreNone), findsOneWidget);
      expect(rig.billing.buys, isEmpty);
    });

    testWidgets('a purchase of another family is refused in words', (tester) async {
      final rig = _Rig(plan: _plan('none'))
        ..verify = (() => const FakeHttpError(403, {'error': 'purchase_owned_by_another_family'}))
        ..billing.owned = const [StorePurchase(status: StorePurchaseStatus.restored, proof: 'other')];
      await rig.pump(tester);
      await _tap(tester, _key('planRestore'));
      expect(find.text(_l10n(tester).planOtherFamily), findsOneWidget);
    });
  });

  testWidgets('restoring for a family that has a plan never says that nothing was found', (tester) async {
    final rig = _Rig(plan: _plan('grace', on: 'google_play'))
      ..verify = (() => {'state': 'expired'})
      ..billing.owned = const [StorePurchase(status: StorePurchaseStatus.restored, proof: 'same')];
    await rig.pump(tester);
    await _tap(tester, _key('planRestore'));
    expect(rig.reports, hasLength(1));
    expect(_key('planNotice'), findsNothing);
  });

  testWidgets('an old purchase the server refuses does not stop a new one', (tester) async {
    final rig = _Rig(plan: _plan('none'))
      ..verify = (() => const FakeHttpError(400, {'error': 'purchase_rejected'}))
      ..billing.owned = const [StorePurchase(status: StorePurchaseStatus.restored, proof: 'old')];
    await rig.pump(tester);
    expect(rig.reports, hasLength(1));
    expect(_enabled(tester, _buy), isTrue);
  });

  testWidgets('a paid purchase the server refuses still warns against paying again', (tester) async {
    final rig = _Rig(plan: _plan('none'))
      ..verify = (() => const FakeHttpError(400, {'error': 'purchase_rejected'}));
    await rig.pump(tester);
    rig.billing.report(StorePurchaseStatus.paid);
    await _settle(tester);
    expect(find.text(_l10n(tester).planConfirming), findsOneWidget);
    expect(_buy, findsNothing);
  });

  testWidgets('signing out while the server is answering is quiet', (tester) async {
    final rig = _Rig(plan: _plan('none'));
    await rig.pump(tester);
    rig.billing.report(StorePurchaseStatus.paid);
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
  });

  group('the notice on Home', () {
    const banner = Scaffold(body: SingleChildScrollView(child: PlanBanner()));

    AppLocalizations l10n(WidgetTester tester) =>
        AppLocalizations.of(tester.element(find.byType(PlanBanner)));
    String button(WidgetTester tester) =>
        tester.widget<Text>(find.descendant(of: _key('planBannerOpen'), matching: find.byType(Text))).data!;

    for (final status in ['grace', 'on_hold', 'paused', 'pending', 'ended']) {
      testWidgets('shows for $status, and sends a co-parent to the owner, not to a store', (tester) async {
        await _Rig(plan: _plan(status, on: 'google_play', owner: false)).pump(tester, home: banner);
        final t = l10n(tester);
        expect(_key('planBanner'), findsOneWidget);
        expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
        expect(button(tester), t.planTitle);
        final words = switch (status) {
          'grace' => t.planGraceCoParent,
          'on_hold' => t.planOnHoldCoParent,
          'paused' => t.planPausedCoParent,
          'ended' => t.planEnded,
          _ => null,
        };
        if (words != null) expect(find.text(words), findsOneWidget);
      });
    }

    for (final status in ['active', 'none', 'something_new']) {
      testWidgets('is silent for $status', (tester) async {
        await _Rig(plan: _plan(status)).pump(tester, home: banner);
        expect(_key('planBanner'), findsNothing);
      });
    }

    testWidgets('offers the owner the one thing that helps', (tester) async {
      Future<String> label(Map<String, dynamic> plan) async {
        await _Rig(plan: plan).pump(tester, home: banner);
        final text = button(tester);
        await tester.pumpWidget(const SizedBox());
        return text;
      }

      expect(await label(_plan('on_hold', on: 'google_play')), 'Update payment');
      expect(await label(_plan('ended')), 'Subscribe again');
      // Billed by the other store: this phone cannot open its payment page.
      expect(await label(_plan('on_hold', on: 'app_store')), 'Family plan');
    });

    testWidgets('warns every parent in the last 7 days of a plan that will not renew', (tester) async {
      for (final (plan, shown) in [
        (_ending(7), true),
        (_ending(1, owner: false), true),
        (_ending(9), false),
        (_ending(3, renews: true), false),
        (_ending(-1), false),
      ]) {
        await _Rig(plan: plan).pump(tester, home: banner);
        expect(_key('planBanner'), shown ? findsOneWidget : findsNothing, reason: '$plan');
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('does not say the plan ended while a new payment is being confirmed', (tester) async {
      final rig = _Rig(plan: _plan('ended'))..verify = () => const FakeHttpError(503);
      await rig.pump(tester, home: banner);
      expect(_key('planBanner'), findsOneWidget);
      rig.billing.report(StorePurchaseStatus.paid);
      await _settle(tester);
      expect(_key('planBanner'), findsNothing);
    });

    testWidgets('with the feature off nothing is asked of the server or the store', (tester) async {
      final rig = _Rig(plan: _plan('on_hold', on: 'google_play'));
      await rig.pump(tester, home: banner, enabled: false);
      expect(_key('planBanner'), findsNothing);
      expect(rig.api.requests, isEmpty);
      expect(rig.billing.restores, 0);
    });

    testWidgets('with the feature off the plan screen asks for nothing and sells nothing', (tester) async {
      final rig = _Rig(plan: _plan('none'));
      await rig.pump(tester, enabled: false);
      expect(_buy, findsNothing);
      final scope = ProviderScope.containerOf(tester.element(find.byType(PlanScreen)));
      final controller = scope.read(planControllerProvider.notifier);
      await controller.buy(rig.billing.onSale.first);
      await controller.restore();
      await _settle(tester);
      expect(rig.api.requests, isEmpty);
      expect(rig.billing.offersAsked, 0);
      expect(rig.billing.restores, 0);
      expect(rig.billing.buys, isEmpty);
    });

    testWidgets('a link to the plan screen opens Settings while the feature is off', (tester) async {
      for (final enabled in [false, true]) {
        final route = appRoutes.whereType<GoRoute>().singleWhere((route) => route.path == '/settings/plan');
        final router = GoRouter(initialLocation: '/settings/plan', routes: [
          route,
          GoRoute(path: '/settings', builder: (_, __) => const Text('settings', key: ValueKey('settingsStub'))),
        ]);
        addTearDown(router.dispose);
        final rig = _Rig(plan: _plan('none'));
        await tester.pumpWidget(ProviderScope(
          key: UniqueKey(),
          overrides: [
            apiClientProvider.overrideWithValue(rig.api),
            storeBillingProvider.overrideWithValue(rig.billing),
            planEnabledProvider.overrideWithValue(enabled),
          ],
          child: MaterialApp.router(
            routerConfig: router,
            theme: AppTheme.light,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
          ),
        ));
        await _settle(tester);
        expect(_key('settingsStub'), enabled ? findsNothing : findsOneWidget);
        expect(_buy, enabled ? findsOneWidget : findsNothing);
        expect(rig.api.requests, enabled ? isNotEmpty : isEmpty);
      }
    });
  });

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets('fits a small phone with large text in $locale', (tester) async {
      tester.view
        ..physicalSize = const Size(320, 568)
        ..devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      for (final plan in [
        _plan('none'),
        _plan('on_hold', on: 'google_play'),
        _plan('on_hold', on: 'google_play', owner: false),
        _plan('active', on: 'app_store'),
        _plan('ended'),
        _ending(3),
        _trial(14),
        _trial(3),
        _trial(0),
      ]) {
        await _Rig(plan: plan).pump(tester, locale: locale);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      }
    });
  }

  group('review frames', () {
    const home = Scaffold(
      body: SafeArea(child: SingleChildScrollView(padding: EdgeInsets.all(16), child: PlanBanner())),
    );
    final frames = <String, (Map<String, dynamic>, Widget, Future<void> Function(WidgetTester, _Rig)?)>{
      'choose': (_plan('none'), const PlanScreen(), null),
      'active': (_plan('active', on: 'google_play', renews: true), const PlanScreen(), null),
      'grace': (_plan('grace', on: 'google_play'), const PlanScreen(), null),
      'on_hold': (_plan('on_hold', on: 'google_play'), const PlanScreen(), null),
      'on_hold_co_parent': (_plan('on_hold', on: 'google_play', owner: false), const PlanScreen(), null),
      'ending': (_ending(5), const PlanScreen(), null),
      'ended': (_plan('ended'), const PlanScreen(), null),
      'other_store': (_plan('active', on: 'app_store'), const PlanScreen(), null),
      'not_owner': (_plan('none', owner: false), const PlanScreen(), null),
      'confirming': (
        _plan('none'),
        const PlanScreen(),
        (tester, rig) async {
          rig.verify = () => const FakeHttpError(503);
          rig.billing.report(StorePurchaseStatus.paid);
          await _settle(tester);
        },
      ),
      'trial_first_day': (_trial(14), const PlanScreen(), null),
      'trial_last_days': (_trial(3), const PlanScreen(), null),
      'trial_ended': (_trial(0), const PlanScreen(), null),
      'home_trial_ending': (_trial(3), home, null),
      'home_trial_ended': (_trial(0), home, null),
      'home_grace': (_plan('grace', on: 'google_play'), home, null),
      'home_on_hold': (_plan('on_hold', on: 'google_play'), home, null),
      'home_ended': (_plan('ended'), home, null),
      'large_text': (_plan('on_hold', on: 'google_play'), const PlanScreen(), null),
    };
    setUpAll(loadFrameFonts);

    for (final locale in const [Locale('en'), Locale('ar')]) {
      for (final MapEntry(key: name, value: (plan, screen, act)) in frames.entries) {
        testWidgets('$name in $locale', (tester) async {
          tester.view
            ..physicalSize = name == 'large_text' ? const Size(320, 760) : const Size(390, 760)
            ..devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          if (name == 'large_text') {
            tester.platformDispatcher.textScaleFactorTestValue = 2;
            addTearDown(tester.platformDispatcher.clearAllTestValues);
          }
          final rig = _Rig(plan: plan);
          await rig.pump(tester, home: screen, locale: locale, frame: true);
          await act?.call(tester, rig);
          expect(tester.takeException(), isNull);
          await maybeCaptureFrame(tester, 'plan-${locale.languageCode}-$name.png');
        });
      }
    }
  });

  test('the App Store gets the family id as a UUID, with the same digits the server compares', () {
    expect(appAccountToken(_account), '01234567-89ab-cdef-0123-456789abcdef');
    expect(appAccountToken(_account).replaceAll('-', ''), _account);
  });
}
