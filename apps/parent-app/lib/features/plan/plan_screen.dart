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
import 'creator_code_field.dart';
import 'family_plan.dart';
import 'plan_controller.dart';
import 'store_billing.dart';

/// How a store is named inside a sentence. Google Play is the same everywhere; each language has its own form
/// for Apple's store.
String planStoreName(AppLocalizations l10n, PlanStore store) => switch (store) {
      PlanStore.googlePlay => ltrIsolate('Google Play'),
      PlanStore.appStore => l10n.planAppStoreName,
    };

String _planDate(BuildContext context, DateTime date) =>
    normalizeDigits(DateFormat.yMMMMd(context.localeName).format(date.toLocal()));

/// The same words on Home and on the plan screen. Null when there is nothing to warn about.
String? planWarningText(BuildContext context, FamilyPlan plan, PlanStore fallback) {
  final l10n = context.l10n;
  final store = planStoreName(l10n, plan.manageOn ?? fallback);
  return switch (plan.status) {
    PlanStatus.grace => plan.isOwner ? l10n.planGrace(store) : l10n.planGraceCoParent,
    PlanStatus.onHold => plan.isOwner ? l10n.planOnHold(store) : l10n.planOnHoldCoParent,
    PlanStatus.paused => plan.isOwner ? l10n.planPaused(store) : l10n.planPausedCoParent,
    PlanStatus.pending => l10n.planPending(store),
    PlanStatus.ended => l10n.planEnded,
    PlanStatus.none when plan.trialEnded(DateTime.now()) => l10n.trialEnded,
    PlanStatus.active when plan.onTrial && plan.endsSoon(DateTime.now()) =>
      l10n.trialEnding(_planDate(context, plan.until!)),
    PlanStatus.active when plan.endsSoon(DateTime.now()) => l10n.planEnding(_planDate(context, plan.until!)),
    _ => null,
  };
}

/// Settings → Family plan (ADR-0041 D3): what the family has, and the store's own sheet to buy or manage it.
class PlanScreen extends ConsumerWidget {
  const PlanScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Off: nothing is asked of the server or the store, however the screen was opened.
    if (!ref.watch(planEnabledProvider)) return const SizedBox.shrink();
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
    // The answer stands above the prices and "Restore" below them, so a tap down there has to lead back up.
    ref.listen(planControllerProvider.select((activity) => activity.notice), (_, notice) {
      final scroll = PrimaryScrollController.maybeOf(context);
      if (notice == PlanNotice.none || scroll == null || !scroll.hasClients) return;
      scroll.animateTo(0, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
    });
    final notice = _noticeText(l10n, activity.notice, here);
    final manageOn = plan.manageOn;
    // Paid, or being paid: "no plan yet" and the prices would invite a second payment.
    final waiting = plan.canBuy && activity.paymentOpen;
    final days = plan.trialDaysLeft(DateTime.now());
    // During the trial the lines below the headline already say when it ends and what stops then.
    final warning = waiting || days > 0 ? null : planWarningText(context, plan, here);
    final headline = _headline(l10n);
    final date = days > 0
        ? l10n.trialDaysLeft(days, _planDate(context, plan.trialUntil!))
        : warning == null
            ? _dateLine(context)
            : null;
    const gap = SizedBox(height: AppSpace.lg);

    return ListView(
      key: const ValueKey('planList'),
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(AppSpace.lg),
      children: [
        if (!waiting && headline != null)
          Text(headline, key: const ValueKey('planStatus'), style: text.titleMedium),
        if (date != null) ...[
          const SizedBox(height: AppSpace.xs),
          Text(date, key: const ValueKey('planDate'), style: text.bodyMedium),
        ],
        if (days > 0) ...[
          const SizedBox(height: AppSpace.xs),
          Text(l10n.trialNoCharge, key: const ValueKey('trialNoCharge'), style: text.bodyMedium),
        ],
        if (warning != null) ...[
          if (headline != null) const SizedBox(height: AppSpace.sm),
          _WarningCard(key: const ValueKey('planWarning'), text: warning),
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
          Text(l10n.planOtherStore(planStoreName(l10n, manageOn)), key: const ValueKey('planOtherStore')),
        ] else if (manageOn != null) ...[
          gap,
          if (plan.paymentFailed)
            FilledButton(
              key: const ValueKey('planUpdatePayment'),
              onPressed: () => ref.read(storeBillingProvider).manage(),
              child: Text(l10n.planUpdatePayment, textAlign: TextAlign.center),
            )
          else
            FilledButton.tonal(
              key: const ValueKey('planManage'),
              onPressed: () => ref.read(storeBillingProvider).manage(),
              child: Text(l10n.planManage(planStoreName(l10n, manageOn)), textAlign: TextAlign.center),
            ),
        ],
        if (plan.canBuy && !waiting) ...[gap, _Offers(ended: plan.status == PlanStatus.ended, freeDaysLost: days)],
        if (plan.canBuy && !waiting && plan.creatorCodeOpen) ...[gap, const CreatorCodeCard()],
        // "Check again" does the same while a payment is being confirmed.
        if (plan.isOwner &&
            (manageOn == null || manageOn == here) &&
            activity.notice != PlanNotice.confirming) ...[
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

  /// Null for a status whose warning says it all.
  String? _headline(AppLocalizations l10n) => switch (plan.status) {
        PlanStatus.active when plan.onTrial => l10n.trialActive,
        PlanStatus.none when plan.trialUntil != null => null,
        PlanStatus.active => l10n.planActive,
        PlanStatus.none => l10n.planNone,
        PlanStatus.unknown => l10n.planUnknown,
        _ => null,
      };

  String? _dateLine(BuildContext context) {
    final until = plan.until;
    if (plan.status != PlanStatus.active || until == null) return null;
    final date = _planDate(context, until);
    return plan.autoRenews ? context.l10n.planRenewsOn(date) : context.l10n.planEndsOn(date);
  }

  String? _noticeText(AppLocalizations l10n, PlanNotice notice, PlanStore here) => switch (notice) {
        PlanNotice.none => null,
        PlanNotice.confirmEmail => l10n.planConfirmEmail,
        PlanNotice.failed => l10n.planPurchaseFailed(planStoreName(l10n, here)),
        PlanNotice.waitingForStore => l10n.planPending(planStoreName(l10n, here)),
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
  const _Offers({required this.ended, required this.freeDaysLost});

  final bool ended;

  /// A purchase ends the free days that are left (Karim, 28 December 2026). Said above the prices, before any tap.
  final int freeDaysLost;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final store = planStoreName(l10n, ref.watch(storeBillingProvider).store);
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
                    if (freeDaysLost > 0) ...[
                      Text(l10n.trialLostDays(freeDaysLost), key: const ValueKey('trialLostDays')),
                      const SizedBox(height: AppSpace.md),
                    ],
                    for (final offer in offers) _offer(context, ref, offer, blocked),
                    Text(l10n.planFinalPrice(store),
                        key: const ValueKey('planFinalPrice'), style: Theme.of(context).textTheme.bodySmall),
                    const SizedBox(height: AppSpace.xs),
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
            const SizedBox(height: AppSpace.xs),
            Text(l10n.planRenewsOn(_planDate(context, offer.period.firstRenewal(DateTime.now()))),
                key: ValueKey('planRenews-${offer.period.name}'), style: text.bodyMedium),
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

class _WarningCard extends StatelessWidget {
  const _WarningCard({super.key, required this.text, this.margin = EdgeInsets.zero, this.action});

  final String text;
  final EdgeInsetsGeometry margin;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final warn = context.tokens.warn;
    return Card(
      margin: margin,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        side: BorderSide(color: warn),
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.warning_amber_rounded, color: warn),
                const SizedBox(width: AppSpace.sm),
                Expanded(child: Text(text)),
              ],
            ),
            if (action case final button?) ...[const SizedBox(height: AppSpace.sm), button],
          ],
        ),
      ),
    );
  }
}

/// Home: tells every parent when the children are not protected, or soon will not be (Karim, 23 December 2026).
/// It also keeps [PlanController] listening for purchases from the first screen on.
class PlanBanner extends ConsumerWidget {
  const PlanBanner({super.key, this.margin = const EdgeInsetsDirectional.only(bottom: AppSpace.md)});

  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(planEnabledProvider)) return const SizedBox.shrink();
    final activity = ref.watch(planControllerProvider);
    final plan = ref.watch(familyPlanProvider).valueOrNull;
    if (plan == null || (plan.canBuy && activity.paymentOpen)) return const SizedBox.shrink();
    final here = ref.watch(storeBillingProvider).store;
    final message = planWarningText(context, plan, here);
    if (message == null) return const SizedBox.shrink();
    final l10n = context.l10n;
    final label = switch (plan) {
      // Only where the plan screen can open the store that bills the family.
      _ when plan.isOwner && plan.paymentFailed && plan.manageOn == here => l10n.planUpdatePayment,
      _ when plan.canBuy && plan.status == PlanStatus.ended => l10n.planResubscribe,
      _ when plan.canBuy => l10n.planSubscribe,
      _ => l10n.planTitle,
    };
    return _WarningCard(
      key: const ValueKey('planBanner'),
      margin: margin,
      text: message,
      action: FilledButton.tonal(
        key: const ValueKey('planBannerOpen'),
        onPressed: () => context.push('/settings/plan'),
        child: Text(label, textAlign: TextAlign.center),
      ),
    );
  }
}
