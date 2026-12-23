import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../api/permission_errors.dart';
import '../../core/digits.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/error_retry_view.dart';
import 'family_plan.dart';
import 'plan_controller.dart';
import 'store_billing.dart';

/// Brand names, the same in every language; isolated so they read correctly inside right-to-left text.
String planStoreName(PlanStore store) => ltrIsolate(switch (store) {
      PlanStore.googlePlay => 'Google Play',
      PlanStore.appStore => 'App Store',
    });

/// Null when there is nothing to warn about.
String? planAttentionText(AppLocalizations l10n, FamilyPlan plan, PlanStore fallback) {
  final store = planStoreName(plan.manageOn ?? fallback);
  return switch (plan.status) {
    PlanStatus.grace => l10n.planGrace(store),
    PlanStatus.onHold => l10n.planOnHold(store),
    PlanStatus.paused => l10n.planPaused(store),
    PlanStatus.pending => l10n.planPending(store),
    _ => null,
  };
}

/// Settings → Family plan (ADR-0041 D3): what the family has, and the store's own sheet to buy or manage it.
class PlanScreen extends ConsumerWidget {
  const PlanScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.planTitle)),
      body: SafeArea(
        child: ref.watch(familyPlanProvider).when(
              skipLoadingOnRefresh: true,
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) => ErrorRetryView(
                message: friendlyErrorText(l10n, error, () => l10n.planLoadFailed),
                onRetry: () => ref.invalidate(familyPlanProvider),
              ),
              data: (plan) => RefreshIndicator(
                onRefresh: () => ref.refresh(familyPlanProvider.future),
                child: _PlanBody(plan),
              ),
            ),
      ),
    );
  }
}

class _PlanBody extends ConsumerWidget {
  const _PlanBody(this.plan);

  final FamilyPlan plan;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final text = Theme.of(context).textTheme;
    final here = ref.watch(storeBillingProvider).store;
    final activity = ref.watch(planControllerProvider);
    final notice = _noticeText(l10n, activity.notice, here);
    final manageOn = plan.manageOn;
    // Paid, or being paid: "no plan yet" and the prices would invite a second payment.
    final waiting = plan.canBuy &&
        (activity.notice == PlanNotice.confirming || activity.notice == PlanNotice.waitingForStore);
    const gap = SizedBox(height: AppSpace.lg);

    return ListView(
      key: const ValueKey('planList'),
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(AppSpace.lg),
      children: [
        if (!waiting) Text(_headline(l10n, here), key: const ValueKey('planStatus'), style: text.titleMedium),
        if (_dateLine(context) case final line?) ...[
          const SizedBox(height: AppSpace.xs),
          Text(line, key: const ValueKey('planDate'), style: text.bodyMedium),
        ],
        const SizedBox(height: AppSpace.sm),
        Text(l10n.planIntro, style: text.bodyMedium),
        if (notice != null) ...[
          gap,
          _Notice(text: notice, confirming: activity.notice == PlanNotice.confirming),
        ],
        if (!plan.isOwner) ...[
          gap,
          Text(l10n.planOwnerOnly, key: const ValueKey('planOwnerOnly'), style: text.bodyMedium),
        ] else if (manageOn != null && manageOn != here) ...[
          gap,
          Text(l10n.planOtherStore(planStoreName(manageOn)), key: const ValueKey('planOtherStore')),
        ] else if (manageOn != null) ...[
          gap,
          FilledButton.tonal(
            key: const ValueKey('planManage'),
            onPressed: () => ref.read(storeBillingProvider).manage(),
            child: Text(l10n.planManage(planStoreName(manageOn)), textAlign: TextAlign.center),
          ),
        ],
        if (plan.canBuy && !waiting) ...[gap, _Offers(ended: plan.status == PlanStatus.ended)],
        if (plan.isOwner && (manageOn == null || manageOn == here)) ...[
          const SizedBox(height: AppSpace.sm),
          TextButton(
            key: const ValueKey('planRestore'),
            onPressed: activity.busy ? null : () => ref.read(planControllerProvider.notifier).restore(),
            child: Text(l10n.planRestore, textAlign: TextAlign.center),
          ),
        ],
      ],
    );
  }

  String _headline(AppLocalizations l10n, PlanStore here) =>
      planAttentionText(l10n, plan, here) ??
      switch (plan.status) {
        PlanStatus.active => l10n.planActive,
        PlanStatus.ended => l10n.planEnded,
        PlanStatus.none => l10n.planNone,
        _ => l10n.planUnknown,
      };

  String? _dateLine(BuildContext context) {
    final until = plan.until;
    if (plan.status != PlanStatus.active || until == null) return null;
    final date = normalizeDigits(DateFormat.yMMMMd(context.localeName).format(until.toLocal()));
    return plan.autoRenews ? context.l10n.planRenewsOn(date) : context.l10n.planEndsOn(date);
  }

  String? _noticeText(AppLocalizations l10n, PlanNotice notice, PlanStore here) => switch (notice) {
        PlanNotice.none => null,
        PlanNotice.confirmEmail => l10n.planConfirmEmail,
        PlanNotice.failed => l10n.planPurchaseFailed(planStoreName(here)),
        PlanNotice.waitingForStore => l10n.planPending(planStoreName(here)),
        PlanNotice.confirming => l10n.planConfirming,
        PlanNotice.otherFamily => l10n.planOtherFamily,
        PlanNotice.nothingToRestore => l10n.planRestoreNone,
      };
}

class _Notice extends ConsumerWidget {
  const _Notice({required this.text, required this.confirming});

  final String text;
  final bool confirming;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Semantics(
        liveRegion: true,
        child: Card(
          key: const ValueKey('planNotice'),
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(AppSpace.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(text),
                if (confirming)
                  TextButton(
                    key: const ValueKey('planCheckAgain'),
                    onPressed: () => ref.read(planControllerProvider.notifier).restore(),
                    child: Text(context.l10n.planCheckAgain),
                  ),
              ],
            ),
          ),
        ),
      );
}

class _Offers extends ConsumerWidget {
  const _Offers({required this.ended});

  final bool ended;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final store = planStoreName(ref.watch(storeBillingProvider).store);
    final blocked = ref.watch(planControllerProvider.select((activity) => activity.blocksBuying));
    final unavailable = ErrorRetryView(
      key: const ValueKey('planStoreUnavailable'),
      message: l10n.planStoreUnavailable(store),
      onRetry: () => ref.invalidate(planOffersProvider),
    );
    return ref.watch(planOffersProvider).when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, __) => unavailable,
          data: (offers) => offers.isEmpty
              ? unavailable
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final offer in offers) _offer(context, ref, offer, blocked),
                    Text(l10n.planAutoRenewNote(store), style: Theme.of(context).textTheme.bodySmall),
                    Wrap(children: [
                      _link(l10n.planTermsLink, 'terms'),
                      _link(l10n.planPrivacyLink, 'privacy'),
                    ]),
                  ],
                ),
        );
  }

  Widget _offer(BuildContext context, WidgetRef ref, PlanOffer offer, bool blocked) {
    final l10n = context.l10n;
    final text = Theme.of(context).textTheme;
    final price = ltrIsolate(offer.price);
    final (name, line) = switch (offer.period) {
      PlanPeriod.monthly => (l10n.planMonthly, l10n.planPricePerMonth(price)),
      PlanPeriod.yearly => (l10n.planYearly, l10n.planPricePerYear(price)),
    };
    return Card(
      margin: const EdgeInsets.only(bottom: AppSpace.md),
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(name, style: text.titleSmall),
            const SizedBox(height: AppSpace.xs),
            Text(line, style: text.titleMedium),
            const SizedBox(height: AppSpace.md),
            FilledButton(
              key: ValueKey('planBuy-${offer.period.name}'),
              onPressed: blocked ? null : () => ref.read(planControllerProvider.notifier).buy(offer),
              child: Text(ended ? l10n.planResubscribe : l10n.planSubscribe, textAlign: TextAlign.center),
            ),
          ],
        ),
      ),
    );
  }

  Widget _link(String label, String page) => TextButton(
        key: ValueKey('planLink-$page'),
        onPressed: () => launchUrl(Uri.https('osratech.com', '/$page'), mode: LaunchMode.externalApplication),
        child: Text(label),
      );
}

/// Home: tells every parent when a payment needs attention, before and while the service is paused (Karim,
/// 23 December 2026). It also keeps [PlanController] listening for purchases from the first screen on.
class PlanBanner extends ConsumerWidget {
  const PlanBanner({super.key, this.margin = const EdgeInsetsDirectional.only(bottom: AppSpace.md)});

  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(planEnabledProvider)) return const SizedBox.shrink();
    ref.watch(planControllerProvider);
    final plan = ref.watch(familyPlanProvider).valueOrNull;
    if (plan == null) return const SizedBox.shrink();
    final l10n = context.l10n;
    final message = planAttentionText(l10n, plan, ref.watch(storeBillingProvider).store);
    if (message == null) return const SizedBox.shrink();
    final tokens = context.tokens;
    return Card(
      key: const ValueKey('planBanner'),
      margin: margin,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        side: BorderSide(color: tokens.warn),
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(message),
            const SizedBox(height: AppSpace.sm),
            FilledButton.tonal(
              key: const ValueKey('planBannerOpen'),
              onPressed: () => context.push('/settings/plan'),
              child: Text(
                plan.isOwner && (plan.status == PlanStatus.grace || plan.status == PlanStatus.onHold)
                    ? l10n.planUpdatePayment
                    : l10n.planTitle,
                textAlign: TextAlign.center,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
