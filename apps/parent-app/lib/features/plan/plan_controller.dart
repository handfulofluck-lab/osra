import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/auth_provider.dart';
import '../../providers/family_provider.dart';
import 'family_plan.dart';
import 'store_billing.dart';

enum PlanNotice { none, confirmEmail, failed, waitingForStore, confirming, otherFamily, nothingToRestore }

@immutable
class PlanActivity {
  const PlanActivity({this.busy = false, this.notice = PlanNotice.none});

  final bool busy;
  final PlanNotice notice;

  /// Nothing may be bought while a purchase is open, or paid and not yet confirmed by our server.
  bool get blocksBuying => busy || paymentOpen;

  /// Paid, or being paid, and the plan is not on yet. "No plan" and "ended" would invite a second payment.
  bool get paymentOpen => notice == PlanNotice.confirming || notice == PlanNotice.waitingForStore;
}

/// Carries purchases from the store to the server (ADR-0041 D3).
///
/// The store takes the money and the server decides the plan; this only reports. It listens for as long as the
/// parent is signed in, because a payment can clear, or an interrupted one come back, on any screen.
class PlanController extends Notifier<PlanActivity> {
  final Set<String> _reporting = {};
  bool _checkedOnce = false;
  int _recorded = 0;
  bool _signedOut = false;

  @override
  PlanActivity build() {
    _signedOut = false;
    ref.onDispose(() => _signedOut = true);
    if (!ref.watch(planEnabledProvider)) return const PlanActivity();
    final listening = ref.watch(storeBillingProvider).purchases.listen(_onPurchases, onError: (Object _) {
      _show(const PlanActivity(notice: PlanNotice.failed));
    });
    ref.onDispose(listening.cancel);
    ref.listen(familyPlanProvider, (_, next) {
      final plan = next.valueOrNull;
      if (plan == null || _checkedOnce || !plan.isOwner) return;
      _checkedOnce = true;
      // Paid, but the phone died before the server heard: the store still knows.
      if (plan.canBuy) unawaited(_askStore().catchError((Object _) {}));
    }, fireImmediately: true);
    return const PlanActivity();
  }

  /// The parent may sign out while the store or the server is answering.
  void _show(PlanActivity next) {
    if (!_signedOut) state = next;
  }

  Future<void> _askStore() async {
    await ref.read(storeBillingProvider).restore();
    // The store's answer is on the stream before this returns; let it be delivered.
    await Future<void>.delayed(Duration.zero);
  }

  Future<void> buy(PlanOffer offer) async {
    if (state.blocksBuying) return;
    _show(const PlanActivity(busy: true));
    try {
      // Read again right before the sheet opens: another phone or the other store may have paid since.
      final plan = await ref.refresh(familyPlanProvider.future);
      if (_signedOut) return;
      if (!plan.canBuy) {
        _show(const PlanActivity());
        return;
      }
      // The server records a purchase only for a confirmed address, so ask before taking money, not after.
      final overview = await ref.refresh(familyProvider.future);
      if (_signedOut) return;
      if (!overview.parent.emailVerified) {
        _show(const PlanActivity(notice: PlanNotice.confirmEmail));
        return;
      }
      final opened = await ref.read(storeBillingProvider).buy(offer, accountId: plan.storeAccountId!);
      if (!opened) _show(const PlanActivity(notice: PlanNotice.failed));
    } catch (_) {
      if (_signedOut) return;
      // An earlier purchase the store has not closed also lands here. Ask for it instead of selling again.
      _show(const PlanActivity(notice: PlanNotice.failed));
      try {
        await _askStore();
      } catch (_) {}
    }
  }

  Future<void> restore() async {
    if (state.busy) return;
    _show(const PlanActivity(busy: true));
    final before = _recorded;
    try {
      await _askStore();
      while (_reporting.isNotEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      if (_signedOut || state.notice != PlanNotice.none) return;
      // A family that has a plan already sees it; only one without is told that nothing was found.
      final found = _recorded != before || !(await ref.read(familyPlanProvider.future)).canBuy;
      _show(PlanActivity(notice: found ? PlanNotice.none : PlanNotice.nothingToRestore));
    } catch (_) {
      _show(const PlanActivity(notice: PlanNotice.failed));
    }
  }

  Future<void> _onPurchases(List<StorePurchase> purchases) async {
    for (final purchase in purchases) {
      switch (purchase.status) {
        case StorePurchaseStatus.cancelled:
          _show(const PlanActivity());
        case StorePurchaseStatus.failed:
          _show(const PlanActivity(notice: PlanNotice.failed));
        case StorePurchaseStatus.pending:
          _show(const PlanActivity(notice: PlanNotice.waitingForStore));
        case StorePurchaseStatus.paid || StorePurchaseStatus.restored:
          await _report(purchase);
      }
    }
  }

  Future<void> _report(StorePurchase purchase) async {
    if (!_reporting.add(purchase.proof)) return;
    final billing = ref.read(storeBillingProvider);
    try {
      final plan = await ref.read(familyPlanProvider.future);
      if (_signedOut) return;
      // Another parent's phone can own a store account with its own purchases. Only the owner's count here.
      if (!plan.isOwner) return;
      final apple = billing.store == PlanStore.appStore;
      final res = await ref.read(apiClientProvider).raw.post<Object?>(
            apple ? '/v1/billing/apple/verify' : '/v1/billing/google/verify',
            data: apple
                ? {'signedTransaction': purchase.proof}
                : {'purchaseToken': purchase.proof, 'productId': purchase.productId},
          );
      if (_signedOut) return;
      final body = res.data;
      if (body is Map && const {'active', 'grace', 'pending', 'on_hold', 'paused'}.contains(body['state'])) {
        _recorded++;
      }
      _show(const PlanActivity());
      ref.invalidate(familyPlanProvider);
      await _finish(billing, purchase);
    } catch (error) {
      if (_signedOut) return;
      final answer = error is DioException ? error.response : null;
      final body = answer?.data;
      if (body is Map && body['error'] == 'purchase_owned_by_another_family') {
        _show(const PlanActivity(notice: PlanNotice.otherFamily));
        await _finish(billing, purchase);
        return;
      }
      // An old purchase the server refuses for good must not stop the family from buying a new one.
      if (answer?.statusCode == 400 && purchase.status == StorePurchaseStatus.restored) {
        _show(const PlanActivity());
        return;
      }
      // Paid and not confirmed. The store keeps it and hands it over again, so it is left open on purpose.
      _show(const PlanActivity(notice: PlanNotice.confirming));
    } finally {
      _reporting.remove(purchase.proof);
    }
  }

  /// Our server has it, so a store that cannot close it now changes nothing: it hands it over again later.
  Future<void> _finish(StoreBilling billing, StorePurchase purchase) async {
    try {
      await billing.finish(purchase);
    } catch (_) {}
  }
}

final planControllerProvider = NotifierProvider<PlanController, PlanActivity>(PlanController.new);
