import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';
import '../plan/family_plan.dart';
import '../plan/plan_screen.dart';
import '../plan/store_billing.dart';

/// #2484: what a parent has to know before the free days start, and before the box below it is ticked, because the
/// Terms ask to accept the "disclosed billing terms" there. The days come from the server, the prices from the store.
class FreeTrialCard extends ConsumerWidget {
  const FreeTrialCard({super.key, required this.days});

  final int days;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final text = Theme.of(context).textTheme;
    return Card(
      key: const ValueKey('freeTrialCard'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.trialSignupTitle(days), style: text.titleMedium),
            const SizedBox(height: AppSpace.sm),
            Text(l10n.trialSignupStart, style: text.bodyMedium),
            if (ref.watch(planEnabledProvider)) ...[
              const SizedBox(height: AppSpace.sm),
              Text(_price(l10n, ref), key: const ValueKey('freeTrialPrice'), style: text.bodyMedium),
            ],
            const SizedBox(height: AppSpace.sm),
            Text(l10n.trialSignupEnd, style: text.bodyMedium),
          ],
        ),
      ),
    );
  }

  String _price(AppLocalizations l10n, WidgetRef ref) {
    final offers = ref.watch(planOffersProvider).valueOrNull ?? const <PlanOffer>[];
    String? of(PlanPeriod period) => offers.where((offer) => offer.period == period).firstOrNull?.price;
    final month = of(PlanPeriod.monthly);
    final year = of(PlanPeriod.yearly);
    if (month == null || year == null) {
      return l10n.trialSignupPriceLater(planStoreName(l10n, ref.watch(storeBillingProvider).store));
    }
    return l10n.trialSignupPrice(ltrIsolate(month), ltrIsolate(year));
  }
}
