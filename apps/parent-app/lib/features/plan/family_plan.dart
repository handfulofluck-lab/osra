import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/auth_provider.dart';

/// Whether this build shows the family plan and can sell it (ADR-0041 D3). Off until the products exist in both
/// stores: `--dart-define=OSRA_PLAN=true`, or override [planEnabledProvider] in tests.
const bool kEnablePlan = bool.fromEnvironment('OSRA_PLAN', defaultValue: false);

final planEnabledProvider = Provider<bool>((ref) => kEnablePlan);

enum PlanStore {
  googlePlay('google_play'),
  appStore('app_store');

  const PlanStore(this.wire);
  final String wire;

  static PlanStore? parse(Object? value) {
    for (final store in values) {
      if (store.wire == value) return store;
    }
    return null;
  }
}

/// What the server says about the family's plan (`GET /v1/family/entitlement`, SPEC §15).
enum PlanStatus {
  active,
  grace,
  pending,
  onHold,
  paused,
  ended,
  none,

  /// A status this build does not know. Nothing can be bought while it stands: a second payment is worse
  /// than a missing button.
  unknown;

  static PlanStatus parse(Object? value) => switch (value) {
        'active' => active,
        'grace' => grace,
        'pending' => pending,
        'on_hold' => onHold,
        'paused' => paused,
        'ended' => ended,
        'none' => none,
        _ => unknown,
      };
}

@immutable
class FamilyPlan {
  const FamilyPlan({
    required this.status,
    this.until,
    this.autoRenews = false,
    this.manageOn,
    this.storeAccountId,
    this.trialUntil,
    this.onTrial = false,
  });

  final PlanStatus status;
  final DateTime? until;
  final bool autoRenews;

  /// The store that bills the family, or null when no store does.
  final PlanStore? manageOn;

  /// The opaque id a purchase must carry. The server gives it to the family owner only.
  final String? storeAccountId;

  /// When the 14 free days end or ended (#2484). Null without a trial, and once a purchase has ended it.
  final DateTime? trialUntil;

  /// The free days are what covers the family now, not a subscription.
  final bool onTrial;

  bool get isOwner => storeAccountId != null;

  /// Only the owner, and only when no store is already billing or trying to bill the family. The free days don't
  /// stop a parent from subscribing (Karim, 28 December 2026).
  bool get canBuy => isOwner && (status == PlanStatus.none || status == PlanStatus.ended || onTrial);

  /// Free days left, the running one included. Zero without a running trial.
  int trialDaysLeft(DateTime now) {
    final end = trialUntil;
    if (!onTrial || end == null || !end.isAfter(now)) return 0;
    return (end.difference(now).inMinutes / Duration.minutesPerDay).ceil().clamp(1, 1000);
  }

  /// The free days are over and nobody has subscribed.
  bool trialEnded(DateTime now) {
    final end = trialUntil;
    return status == PlanStatus.none && end != null && !end.isAfter(now);
  }

  /// The store could not take a payment, so what helps is a new payment method.
  bool get paymentFailed => status == PlanStatus.grace || status == PlanStatus.onHold;

  /// A store goes on charging, or trying to, until the subscription is cancelled there. Deleting the account does
  /// not cancel it. A plan already cancelled in the store only runs out.
  bool get stillBilled => manageOn != null && (autoRenews || status != PlanStatus.active);

  /// The last 7 days of a plan that will not renew.
  bool endsSoon(DateTime now) {
    final end = until;
    return status == PlanStatus.active &&
        !autoRenews &&
        end != null &&
        end.isAfter(now) &&
        !end.isAfter(now.add(const Duration(days: 7)));
  }

  factory FamilyPlan.fromJson(Map<String, dynamic> json) {
    final id = json['store_account_id'];
    return FamilyPlan(
      status: PlanStatus.parse(json['status']),
      until: DateTime.tryParse('${json['until']}')?.toLocal(),
      autoRenews: json['auto_renews'] == true,
      manageOn: PlanStore.parse(json['manage_on']),
      storeAccountId: id is String && id.isNotEmpty ? id : null,
      trialUntil: DateTime.tryParse('${json['trial_until']}')?.toLocal(),
      onTrial: json['source'] == 'trial' && json['status'] == 'active',
    );
  }
}

/// Refresh with `ref.invalidate(familyPlanProvider)`.
final familyPlanProvider = FutureProvider<FamilyPlan>((ref) async {
  final res = await ref.watch(apiClientProvider).raw.get('/v1/family/entitlement');
  return FamilyPlan.fromJson(Map<String, dynamic>.from(res.data as Map));
});
