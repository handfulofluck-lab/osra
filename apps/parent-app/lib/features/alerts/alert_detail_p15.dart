import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../api/models.dart';
import '../../api/permission_errors.dart';
import '../../core/digits.dart';
import '../../core/ltr_isolate.dart';
import '../children/rename_device_sheet.dart' show formatChildDeviceHeader;
import '../../l10n/l10n.dart';
import '../social/social_direction.dart';
import '../../providers/auth_provider.dart';
import '../../providers/family_provider.dart';
import '../../providers/social_provider.dart';
import '../../theme/app_tokens.dart';
import '../coach/coach_card_section.dart';
import '../coach/coach_content.dart';
import '../social/chat_identity_uncertainty.dart';
import '../social/social_context_thread.dart';
import '../social/social_screen.dart' show socialAppIcon, socialAppLabel;
import '../social/social_vote_controls.dart';
import 'alert_acknowledge_button.dart';
import 'alert_safety_notes.dart';
import 'alert_review.dart';
import 'seen_lines.dart';
import 'alert_detail_screen.dart'
    show
        PreviewRetryCard,
        PreviewUnavailableCard,
        SocialPreviewAvailability,
        answerableEventId,
        formatAlertLocalTime,
        resolveSocialPreviewAvailability;
import 'message_time.dart';

/// Build-time switch for UX Final Decisions P-15 Alert detail (#1179).
/// Defaults to `false` so legacy `_SocialAlertDetailBody` remains the fallback.
const bool kP15AlertDetailDefault = bool.fromEnvironment(
  'OSRA_UX_P15',
  defaultValue: bool.fromEnvironment('OSRA_UX_FINAL', defaultValue: false),
);

/// Feature switch for P-15 Alert detail (#1179).
final p15AlertDetailEnabledProvider = Provider<bool>((ref) => kP15AlertDetailDefault);

/// P-15 Alert detail body (#1179, Fix 2, #1065, #1059):
/// - Flagged part + "Possible concern — automatic checks can be wrong."
/// - Sender (#1059) + iPhone "Not yet available" state (Fix 8).
/// - Calm guidance (`CoachCardSection`).
/// - 4 action tiles including "Help {child} block {contact}" (Fix 2; no Call as primary).
/// - Footer = #1065 "Was OSRA right to flag this?" Concerning / Not concerning
///   (no separate "Mark reviewed" button; no machine labels; no "encrypted on device" banner).
class AlertDetailP15Body extends ConsumerStatefulWidget {
  final Alert alert;
  final bool showAllAlertsButton;
  final DateTime Function()? nowProvider;

  const AlertDetailP15Body({
    super.key,
    required this.alert,
    required this.showAllAlertsButton,
    this.nowProvider,
  });

  @override
  ConsumerState<AlertDetailP15Body> createState() => _AlertDetailP15BodyState();
}

class _AlertDetailP15BodyState extends ConsumerState<AlertDetailP15Body> {
  final _coachKey = GlobalKey();
  final _newestMessageKey = GlobalKey();
  // #1430: show grouped messages together on one combined screen (newest first, older below).
  bool _subMessagesExpanded = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ref.read(alertsSeenProvider.notifier).markAlertOpened(widget.alert);
      }
    });
  }

  /// ADR-0088 (#1139): the ten-minute summary skips these lines for this parent. It is not a review, and nothing is
  /// shown or tried again when it fails: then the summary simply comes.
  Future<void> _reportSeen(String alertId, List<String> eventIds) async {
    try {
      await ref.read(apiClientProvider).raw.post(
        '/v1/alerts/${Uri.encodeComponent(alertId)}/seen-lines',
        data: {'eventIds': eventIds},
      );
    } catch (_) {}
  }

  List<String> _concernTypesOf(Alert a) {
    final raw = a.metadata['concernTypes'];
    if (raw is List) {
      return [for (final t in raw) '$t'.trim()].where((s) => s.isNotEmpty).toList();
    }
    return const [];
  }

  Future<void> _showHelpBlockDialog(
    BuildContext context, {
    required String childDisplay,
    required String contactDisplay,
    required String appDisplay,
  }) async {
    final l10n = context.l10n;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(l10n.p15HelpChildBlockContact(childDisplay, contactDisplay)),
        content: Text(l10n.p15HelpBlockGuideBody(childDisplay, appDisplay, contactDisplay)),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(l10n.dismiss),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final alert = widget.alert;
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final l10n = context.l10n;
    final isEnglish = context.localeName.startsWith('en');

    final overview = ref.watch(familyProvider).valueOrNull;
    final renameOverrides = ref.watch(deviceDisplayNameOverridesProvider);
    final child = overview?.children.where((c) => c.id == alert.childId).firstOrNull;
    final childDevices = overview?.devicesFor(alert.childId) ?? const <Device>[];
    final isIphoneOnly =
        childDevices.isNotEmpty && childDevices.every((d) => d.platform.toLowerCase() == 'ios');
    final rawDevice = alert.deviceId != null
        ? overview?.devices.where((d) => d.id == alert.deviceId).firstOrNull
        : null;
    final device = rawDevice == null
        ? null
        : resolveDeviceDisplayName(rawDevice, renameOverrides);

    final childName = (child != null && child.displayName.isNotEmpty)
        ? firstStrongIsolate(child.displayName)
        : l10n.childFallback;
    final appKey = alert.metadata['app']?.toString().trim().toLowerCase() ?? '';
    final isSecondCopy = alert.metadata['secondCopy'] == true;
    final appLabel =
        appKey.isEmpty ? null : socialAppLabel(appKey, l10n, isSecondCopy);
    final appDisplay = appLabel != null ? ltrIsolate(appLabel) : l10n.tabSocial;
    final concernTypes = _concernTypesOf(alert);
    final title = alert.hasSocialCountSummary && appLabel != null
        ? l10n.socialAlertCountTitleFor(
            alert,
            count: alert.socialMessageCount,
            appLabel: ltrIsolate(appLabel),
          )
        : l10n.alertTitleFor(
            alert.category,
            alert.title,
            isEnglish: isEnglish,
            tamperType: alert.metadata['type']?.toString(),
          );

    final sourceIds = alert.socialSourceEventIds;
    final newestId = alert.newestSocialEventId ?? '';
    final eventsProvider = sourceIds.isEmpty || isIphoneOnly
        ? null
        : socialConcernGroupProvider(
            (childId: alert.childId, eventIdsKey: sourceIds.join(',')),
          );
    final eventsAsync = eventsProvider == null
        ? const AsyncData<List<SocialConcernEvent>>([])
        : ref.watch(eventsProvider);
    final retainedEvents = eventsAsync.hasError ? null : eventsAsync.valueOrNull;
    final resolvedEvents = retainedEvents ?? const <SocialConcernEvent>[];
    final indexById = <String, int>{
      for (var i = 0; i < sourceIds.length; i++) sourceIds[i]: i,
    };
    final groupEvents =
        resolvedEvents.where((event) => sourceIds.contains(event.id)).toList();
    final linkedEvents = groupEvents
        .where((event) => event.preview.isNotEmpty)
        .toList()
      ..sort((a, b) {
        final aTime = a.createdAt;
        final bTime = b.createdAt;
        if (aTime != null && bTime != null) {
          final cmp = bTime.compareTo(aTime);
          if (cmp != 0) return cmp;
        }
        return (indexById[b.id] ?? -1).compareTo(indexById[a.id] ?? -1);
      });
    // #1430: open on the newest flagged message, with older messages ordered newest-first below. When
    // that message cannot be shown, its place says so: an older one there would pass for the newest.
    final exactEvent = newestId.isEmpty
        ? linkedEvents.firstOrNull
        : linkedEvents.where((event) => event.id == newestId).firstOrNull;
    final additionalEvents = linkedEvents
        .where((event) => event.id != exactEvent?.id)
        .toList();
    final concernId = exactEvent?.id ?? newestId;
    final contactUncertain =
        alert.contactUncertain || (exactEvent?.contactUncertain ?? false);
    final contactName = contactUncertain ? null : alert.socialContactName;
    final contactDisplay =
        contactName != null ? firstStrongIsolate(contactName) : l10n.socialAlertUnknownContact;
    // #1735: header, coaching card and the block action follow who wrote the flagged line. Until the
    // message is loaded, when the phone could not tell, or when the alert's flagged messages do not all
    // have the same direction, that is "not known" and the header and card are neutral.
    // A message without a readable text still counts here, and so does a newest one that is missing.
    final newestIsMissing = groupEvents.isNotEmpty &&
        newestId.isNotEmpty &&
        !groupEvents.any((event) => event.id == newestId);
    final flaggedDirection = newestIsMissing
        ? null
        : alertFlaggedDirection(alert, null, groupEvents);
    final senderLine = alert.isContentSocialAlert
        ? (contactName != null ? firstStrongIsolate(contactName) : null)
        : socialContactHeaderLine(l10n, flaggedDirection, contactDisplay);
    final showHelpBlock = !alert.isContentSocialAlert &&
        showsHelpBlockAction(
          flaggedDirection: flaggedDirection,
          category: alert.category,
          concernTypes: concernTypes,
        );

    final latestAt = alert.effectiveTimestamp;
    final latestClock = latestAt == null
        ? ''
        : ltrIsolate(normalizeDigits(DateFormat('HH:mm', 'en').format(latestAt.toLocal())));
    final newestMessage = alert.newestMessage;
    // The header has the time of the newest message. The line below it can be older, or newer when it was only shown.
    final headerAt = newestMessage?.at ?? latestAt;
    final ownTime = exactEvent?.createdAt != null &&
        headerAt != null &&
        headerAt.difference(exactEvent!.createdAt!).abs() > const Duration(minutes: 1);
    final timeLine = newestMessage != null
        ? [
            formatMessageTime(
              newestMessage,
              l10n: l10n,
              localeName: context.localeName,
              now: widget.nowProvider?.call(),
            ),
            if (!ownTime)
              messageReadLine(
                exactEvent,
                l10n: l10n,
                localeName: context.localeName,
                now: widget.nowProvider?.call(),
              ),
          ].nonNulls.join('\n')
        : alert.hasSocialCountSummary && latestClock.isNotEmpty
        ? l10n.socialAlertLatestAtFor(alert, latestClock)
        : (alert.createdAt != null
            ? formatAlertLocalTime(
                alert.createdAt!,
                l10n: l10n,
                localeName: context.localeName,
                now: widget.nowProvider?.call(),
              )
            : null);

    final sevDot = tokens.severityDot(alert.severity);
    final availability =
        resolveSocialPreviewAvailability(alert, eventsAsync, exactConcernId: concernId);
    final voteEventId = answerableEventId(alert, eventsAsync);
    final footerReady = !eventsAsync.isLoading || eventsAsync.hasValue;
    final hasReviewNotice = ref.watch(
        alertReviewProvider(alert.id).select((review) => review.outcome != null));
    final coachCard = coachCardFor(alert.category, concernTypes, flaggedDirection);

    return SeenLinesScope(
      key: ValueKey('p15SeenLines-${alert.id}'),
      onSeen: (ids) => unawaited(_reportSeen(alert.id, ids)),
      child: ListView(
      key: const ValueKey('p15AlertDetailScroll'),
      padding: const EdgeInsets.all(AppSpace.lg),
      children: [
        // 1. Header: title, child/device, app, sender (#1059), time.
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Icon(Icons.flag_rounded, color: sevDot, size: 24),
            ),
            const SizedBox(width: AppSpace.sm),
            Expanded(
              child: Text(
                title,
                key: const ValueKey('p15Title'),
                style: theme.textTheme.titleLarge?.copyWith(
                  color: tokens.onSurface,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpace.sm),
        Wrap(
          spacing: AppSpace.sm,
          runSpacing: AppSpace.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              formatChildDeviceHeader(childName, device),
              key: const ValueKey('p15ChildDevice'),
              style: theme.textTheme.titleSmall?.copyWith(
                color: tokens.onSurface,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (appLabel != null)
              Chip(
                key: const ValueKey('p15AppChip'),
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                avatar: Icon(socialAppIcon(appKey), size: 16),
                label: Text(ltrIsolate(appLabel)),
              ),
          ],
        ),
        if (senderLine != null || (!alert.isContentSocialAlert && contactUncertain)) ...[
          const SizedBox(height: AppSpace.xs),
          Row(
            children: [
              if (senderLine != null)
                Flexible(
                  child: Text(
                    senderLine,
                    key: const ValueKey('p15Sender'),
                    style: theme.textTheme.bodyMedium?.copyWith(color: tokens.onSurfaceVariant),
                  ),
                ),
              if (!alert.isContentSocialAlert && contactUncertain)
                const ChatIdentityUncertaintyMarker(),
            ],
          ),
        ],
        if (timeLine != null) ...[
          const SizedBox(height: 2),
          Text(
            timeLine,
            key: const ValueKey('p15Time'),
            style: theme.textTheme.bodySmall?.copyWith(color: tokens.onSurfaceVariant),
          ),
        ],
        if (isIphoneOnly) ...[
          const SizedBox(height: AppSpace.md),
          Card(
            key: const ValueKey('p15IphoneNotYet'),
            color: tokens.surfaceContainer,
            child: ListTile(
              leading: Icon(Icons.info_outline, color: tokens.onSurfaceVariant),
              title: Text(
                l10n.p15IphoneNotYet,
                style: theme.textTheme.bodyMedium?.copyWith(color: tokens.onSurface),
              ),
            ),
          ),
        ],
        const SizedBox(height: AppSpace.md),
        if (isUrgentAlert(alert.severity, alert.category,
            [...concernTypes, ...latestMessageConcerns(alert, eventsAsync.valueOrNull)])) ...[
          const UrgentHelpNote(),
          const SizedBox(height: AppSpace.md),
        ],

        // 2. Flagged part + "Possible concern — automatic checks can be wrong."
        Card(
          key: const ValueKey('p15FlaggedCard'),
          color: tokens.surfaceContainer,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            side: BorderSide(color: tokens.border),
          ),
          child: Padding(
            padding: const EdgeInsets.all(AppSpace.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (appLabel != null) ...[
                  Text(
                    l10n.socialAlertFlaggedInApp(ltrIsolate(appLabel)),
                    style: theme.textTheme.bodyLarge?.copyWith(color: tokens.onSurface),
                  ),
                  const SizedBox(height: AppSpace.xs),
                ],
                AlertLimitsNote(hasExcerpt: !isIphoneOnly && exactEvent != null),
                if (!isIphoneOnly) ...[
                  const SizedBox(height: AppSpace.md),
                  if (ownTime)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Text(
                        formatEventTime(
                          exactEvent,
                          l10n: l10n,
                          localeName: context.localeName,
                          now: widget.nowProvider?.call(),
                        ),
                        key: const ValueKey('p15NewestReadAt'),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: tokens.onSurfaceVariant,
                        ),
                      ),
                    ),
                  Semantics(
                    key: _newestMessageKey,
                    container: true,
                    child: eventsAsync.isLoading && !eventsAsync.hasValue
                        ? const Center(child: CircularProgressIndicator())
                        : exactEvent != null
                        ? SocialContextThread(
                          flaggedEventId: exactEvent.id,
                          flaggedText: exactEvent.preview,
                          severity: exactEvent.severity,
                          flaggedDirection: exactEvent.flaggedDirection,
                          isContent: alert.isContentSocialAlert,
                          // Flip4, 11 Dec (ADR-0053): the server stores context only for a scope the phone could isolate
                          // (a verified open chat, or one closed-chat notification thread), so whatever arrived is shown.
                          // An uncertain sender still hides the name and shows the uncertainty marker; hiding the lines
                          // too left every closed-chat alert without its context.
                          before: exactEvent.contextBefore.take(3).toList(),
                          after: exactEvent.contextAfter.take(3).toList(),
                        )
                        : eventsProvider != null &&
                          availability == SocialPreviewAvailability.transientError
                        ? PreviewRetryCard(
                          message: friendlyErrorText(
                            l10n,
                            eventsAsync.error ?? Exception('preview_unavailable'),
                            () => l10n.p15PreviewLoadFailed,
                          ),
                          onRetry: () => ref.invalidate(eventsProvider),
                        )
                        : PreviewUnavailableCard(
                          availability: availability,
                        ),
                  ),
                  if (exactEvent != null && alert.mayAlreadyBeTold(exactEvent.id))
                    MaybeToldNote(eventId: exactEvent.id),
                  if (additionalEvents.isNotEmpty) ...[
                    const SizedBox(height: AppSpace.sm),
                    Divider(height: 1, color: tokens.border),
                    const SizedBox(height: AppSpace.xs),
                    InkWell(
                      key: const ValueKey('p15GroupedSubMessagesToggle'),
                      borderRadius: BorderRadius.circular(AppRadius.sm),
                      onTap: () => setState(
                        () => _subMessagesExpanded = !_subMessagesExpanded,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: AppSpace.xs,
                          horizontal: AppSpace.xs,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                l10n.socialAlertCountTitleFor(
                                  alert,
                                  count: additionalEvents.length,
                                  appLabel: appDisplay,
                                ),
                                style: theme.textTheme.labelLarge?.copyWith(
                                  color: tokens.onSurface,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            Icon(
                              _subMessagesExpanded
                                  ? Icons.expand_less
                                  : Icons.expand_more,
                              color: tokens.onSurfaceVariant,
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (_subMessagesExpanded)
                      Column(
                        key: const ValueKey('p15GroupedSubMessagesList'),
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final sub in additionalEvents) ...[
                            const SizedBox(height: AppSpace.sm),
                            if (sub.createdAt != null)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 2),
                                child: Text(
                                  formatEventTime(
                                    sub,
                                    l10n: l10n,
                                    localeName: context.localeName,
                                    now: widget.nowProvider?.call(),
                                  ),
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: tokens.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            SocialContextThread(
                              key: ValueKey('p15Line-${sub.id}'),
                              flaggedEventId: sub.id,
                              flaggedText: sub.preview,
                              severity: sub.severity,
                              flaggedDirection: sub.flaggedDirection,
                              isContent: alert.isContentSocialAlert,
                              // Flip4, 11 Dec (ADR-0053): the server stores context only for a scope the phone could isolate
                              // (a verified open chat, or one closed-chat notification thread), so whatever arrived is shown.
                              // An uncertain sender still hides the name and shows the uncertainty marker; hiding the lines
                              // too left every closed-chat alert without its context.
                              before: sub.contextBefore.take(3).toList(),
                              after: sub.contextAfter.take(3).toList(),
                            ),
                            if (alert.mayAlreadyBeTold(sub.id)) MaybeToldNote(eventId: sub.id),
                          ],
                        ],
                      ),
                  ],
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: AppSpace.lg),

        // 3. Calm guidance.
        Container(
          key: _coachKey,
          child: CoachCardSection(card: coachCard),
        ),
        const SizedBox(height: AppSpace.lg),

        // 4. Four calm action tiles (Fix 2: "Help {child} block {contact}", no Call as primary).
        Text(
          l10n.p15ActionsHeader,
          style: theme.textTheme.titleMedium?.copyWith(
            color: tokens.onSurface,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: AppSpace.sm),
        _ActionTile(
          tileKey: const ValueKey('p15Action-talk'),
          icon: Icons.chat_bubble_outline,
          title: l10n.p15TalkWithChild(childName),
          onTap: () {
            final ctx = _coachKey.currentContext;
            if (ctx != null) {
              Scrollable.ensureVisible(ctx, duration: const Duration(milliseconds: 250));
            }
          },
        ),
        if (showHelpBlock) ...[
          const SizedBox(height: AppSpace.xs),
          _ActionTile(
            tileKey: const ValueKey('p15Action-helpBlock'),
            icon: Icons.person_off_outlined,
            title: l10n.p15HelpChildBlockContact(childName, contactDisplay),
            onTap: () => _showHelpBlockDialog(
              context,
              childDisplay: childName,
              contactDisplay: contactDisplay,
              appDisplay: appDisplay,
            ),
          ),
        ],
        const SizedBox(height: AppSpace.xs),
        _ActionTile(
          tileKey: const ValueKey('p15Action-limits'),
          icon: Icons.timer_outlined,
          title: l10n.p15AdjustLimits,
          onTap: () => context.push('/child/${alert.childId}/rules'),
        ),
        const SizedBox(height: AppSpace.xs),
        _ActionTile(
          tileKey: const ValueKey('p15Action-apps'),
          icon: Icons.apps_outlined,
          title: l10n.p15ReviewAppRules,
          onTap: () => context.push('/child/${alert.childId}/rules?tab=apps'),
        ),

        // 5. Footer: social alerts with a source event keep #1065 Concerning / Not concerning;
        // alerts without a vote footer get a clear "Mark as reviewed" button (#1292, #1515).
        // Neither shows until the message has loaded or failed to load. A notice stays meanwhile.
        if (footerReady || hasReviewNotice) ...[
          const SizedBox(height: AppSpace.lg),
          const Divider(),
          const SizedBox(height: AppSpace.sm),
          AlertReviewFooter(
            alert: alert,
            newestMessageKey: _newestMessageKey,
            ready: footerReady,
            builder: (_, reviewing) => voteEventId != null
                ? KeyedSubtree(
                    key: const ValueKey('p15VoteFooter'),
                    child: SocialVoteControls(
                      eventId: voteEventId,
                      reviewAlert: alert,
                      reviewing: reviewing,
                    ),
                  )
                : AlertAcknowledgeButton(
                    buttonKey: const ValueKey('p15MarkReviewed'),
                    alert: alert,
                    fullWidth: true,
                    reviewing: reviewing,
                  ),
          ),
        ],

        if (widget.showAllAlertsButton) ...[
          const SizedBox(height: AppSpace.lg),
          OutlinedButton(
            key: const ValueKey('p15AllAlerts'),
            style: OutlinedButton.styleFrom(minimumSize: const Size(double.infinity, 48)),
            onPressed: () => context.go('/alerts'),
            child: Text(l10n.socialAlertViewAll),
          ),
        ],
      ],
      ),
    );
  }
}

class _ActionTile extends StatelessWidget {
  final Key tileKey;
  final IconData icon;
  final String title;
  final VoidCallback onTap;

  const _ActionTile({
    required this.tileKey,
    required this.icon,
    required this.title,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Card(
      key: tileKey,
      color: tokens.surfaceContainer,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        side: BorderSide(color: tokens.border),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.md),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpace.md, vertical: AppSpace.sm),
            child: Row(
              children: [
                Icon(icon, color: tokens.primary),
                const SizedBox(width: AppSpace.md),
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                          color: tokens.onSurface,
                        ),
                  ),
                ),
                Icon(Icons.chevron_right, color: tokens.onSurfaceVariant),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// ADR-0096: under a line that may be a message the parent was told about before.
class MaybeToldNote extends StatelessWidget {
  const MaybeToldNote({super.key, required this.eventId});

  final String eventId;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: AppSpace.xs),
      child: Text(
        context.l10n.p15MaybeTold,
        key: ValueKey('p15MaybeTold-$eventId'),
        style: theme.textTheme.bodySmall?.copyWith(color: context.tokens.onSurfaceVariant),
      ),
    );
  }
}
