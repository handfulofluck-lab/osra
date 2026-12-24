import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/models.dart';
import '../../api/permission_errors.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/family_provider.dart';
import '../../providers/social_provider.dart';
import '../../theme/app_tokens.dart';

/// The server did not mark the alert as reviewed for this parent, because it is not the version they
/// were looking at (#1905). [grew] is true when more messages were flagged since.
class AlertChangedException implements Exception {
  const AlertChangedException({required this.grew});

  final bool grew;

  @override
  String toString() => 'AlertChangedException(grew: $grew)';
}

/// Calls `POST /v1/alerts/:id/ack` and invalidates every alert/home cache on
/// [container] so every parent's Home card and detail view clears immediately
/// (#1515, #1292).
///
/// A social or gaming group is reviewed at the count the parent saw. Throws [AlertChangedException]
/// when the group has another version by now; nothing is recorded as reviewed on this phone then.
Future<void> acknowledgeAlertOnServer(
  ProviderContainer container,
  Alert alert, {
  bool Function()? isCurrent,
}) async {
  await postAlertReview(container, alert, isCurrent: isCurrent);
  if (isCurrent?.call() == false) return;
  refreshAlertCaches(container, alert.id);
}

/// [acknowledgeAlertOnServer] without the refresh, for a caller that reviews several alerts and
/// refreshes once at the end.
Future<void> postAlertReview(
  ProviderContainer container,
  Alert alert, {
  bool Function()? isCurrent,
}) async {
  final Response<dynamic> response;
  try {
    response = await container.read(apiClientProvider).raw.post(
          '/v1/alerts/${alert.id}/ack',
          data: alert.isSocialAlert ? {'seenCount': alert.attemptCount} : null,
        );
  } on DioException catch (e) {
    if (alert.isSocialAlert && e.response?.statusCode == 409) {
      if (isCurrent?.call() != false) _refreshChanged(container, alert);
      final count = _attemptCountIn(e.response?.data);
      throw AlertChangedException(
          grew: count != null && count > alert.attemptCount);
    }
    rethrow;
  }
  // A sign-out during the write must not publish the old parent's response
  // to the next session's caches.
  if (isCurrent?.call() == false) return;
  if (alert.isSocialAlert) {
    final confirmed = _attemptCountIn(response.data);
    if (confirmed != null && confirmed > alert.attemptCount) {
      // Another parent reviewed a newer version. This parent has not seen it.
      _refreshChanged(container, alert);
      throw const AlertChangedException(grew: true);
    }
  }
  container.read(lastAcknowledgedAlertProvider.notifier).update(
        (prev) => (
          alertId: alert.id,
          attemptCount: alert.attemptCount,
          seq: (prev?.seq ?? 0) + 1,
        ),
      );
  unawaited(container
      .read(alertsSeenProvider.notifier)
      .markAcknowledged(alert.id, reviewed: alert));
}

int? _attemptCountIn(Object? body) {
  final alert = body is Map ? body['alert'] : null;
  final count = alert is Map ? alert['attemptCount'] : null;
  return count is num ? count.toInt() : null;
}

/// #1905: a newer line needs review. Refresh without recording any local clearance.
void _refreshChanged(ProviderContainer container, Alert alert) {
  container.invalidate(socialEventsProvider(alert.childId));
  refreshAlertCaches(container, alert.id);
}

void refreshAlertCaches(ProviderContainer container, String alertId) {
  container.invalidate(alertByIdProvider(alertId));
  container.invalidate(unacknowledgedAlertsProvider);
  container.invalidate(unacknowledgedCountProvider);
  container.invalidate(alertsProvider);
  container.invalidate(familyProvider);
}

/// What became of one "Mark as reviewed" (#1908).
enum AlertReviewOutcome {
  confirmed,

  /// More messages were flagged since the parent opened the alert.
  newMessage,

  /// The alert changed in another way.
  updated,
  notAllowed,
  offline,
  rateLimited,
  failed,

  /// The alert is gone. The refreshed screen says so itself.
  gone,

  /// The parent signed out, or changed or cleared the answer that asked for the review.
  dropped;

  bool get canRetry =>
      this == offline || this == rateLimited || this == failed;
}

AlertReviewOutcome alertReviewOutcomeOf(Object error, Alert alert) {
  if (error is AlertChangedException) {
    // "Another message" would be wrong for a video or a search.
    return error.grew && !alert.isContentSocialAlert
        ? AlertReviewOutcome.newMessage
        : AlertReviewOutcome.updated;
  }
  if (error is! DioException) return AlertReviewOutcome.failed;
  return switch (error.response?.statusCode) {
    403 => AlertReviewOutcome.notAllowed,
    404 => AlertReviewOutcome.gone,
    429 => AlertReviewOutcome.rateLimited,
    null => AlertReviewOutcome.offline,
    _ => AlertReviewOutcome.failed,
  };
}

/// The sentence for [outcome], or null when there is nothing to say. [answerSaved] is for a review that
/// follows a saved "Was OSRA right to flag this?" answer, while its screen is still open.
String? alertReviewText(
  AppLocalizations l10n,
  AlertReviewOutcome outcome, {
  bool answerSaved = false,
}) =>
    switch (outcome) {
      AlertReviewOutcome.newMessage => l10n.alertReviewNewMessage,
      AlertReviewOutcome.updated => l10n.alertReviewUpdated,
      AlertReviewOutcome.notAllowed => answerSaved
          ? l10n.alertReviewNotAllowed
          : l10n.readPermissionRequired,
      AlertReviewOutcome.offline => l10n.alertReviewOffline,
      AlertReviewOutcome.rateLimited => l10n.alertReviewRateLimited,
      AlertReviewOutcome.failed => answerSaved
          ? l10n.alertReviewFailedAnswerSaved
          : l10n.alertReviewFailed,
      AlertReviewOutcome.confirmed ||
      AlertReviewOutcome.gone ||
      AlertReviewOutcome.dropped =>
        null,
    };

/// The sentence for a failed review outside an alert's own screen: a list, a card, Home.
String alertReviewErrorText(AppLocalizations l10n, Object error, Alert alert) {
  final consent = consentWriteError(l10n, error);
  if (consent != null) return consent;
  logParentError(error);
  return alertReviewText(l10n, alertReviewOutcomeOf(error, alert)) ??
      l10n.alertReviewFailed;
}

@immutable
class AlertReviewState {
  const AlertReviewState({
    this.pending = false,
    this.outcome,
    this.alert,
    this.answerSaved = false,
  });

  final bool pending;
  final AlertReviewOutcome? outcome;

  /// The version the parent reviewed.
  final Alert? alert;
  final bool answerSaved;
}

/// One review at a time for one alert, whichever button on its screen started it (#1908).
class AlertReviewController extends StateNotifier<AlertReviewState> {
  AlertReviewController(this._keepAlive) : super(const AlertReviewState());

  final KeepAliveLink Function() _keepAlive;
  Future<AlertReviewOutcome>? _inFlight;
  bool Function()? _isCurrent;
  bool Function()? _slotIsOnScreen;

  /// True while the alert's own screen is there to show the outcome.
  bool get isOnScreen => _slotIsOnScreen?.call() ?? false;

  Future<AlertReviewOutcome> submit(
    ProviderContainer container,
    Alert alert, {
    bool answerSaved = false,
    bool Function()? isCurrent,
  }) =>
      _inFlight ??= _submit(container, alert, answerSaved, isCurrent)
          .whenComplete(() => _inFlight = null);

  Future<AlertReviewOutcome> _submit(
    ProviderContainer container,
    Alert alert,
    bool answerSaved,
    bool Function()? isCurrent,
  ) async {
    // The answer must arrive even when the parent has left the screen.
    final link = _keepAlive();
    _isCurrent = isCurrent;
    state = AlertReviewState(
        pending: true, alert: alert, answerSaved: answerSaved);
    AlertReviewOutcome outcome;
    try {
      await acknowledgeAlertOnServer(container, alert, isCurrent: isCurrent);
      outcome = AlertReviewOutcome.confirmed;
    } catch (error) {
      outcome = alertReviewOutcomeOf(error, alert);
      if (outcome == AlertReviewOutcome.gone && isCurrent?.call() != false) {
        refreshAlertCaches(container, alert.id);
      }
      logParentError(error);
    }
    if (isCurrent?.call() == false) outcome = AlertReviewOutcome.dropped;
    if (mounted) {
      state = outcome == AlertReviewOutcome.dropped
          ? const AlertReviewState()
          : AlertReviewState(
              outcome: outcome, alert: alert, answerSaved: answerSaved);
    }
    link.close();
    return outcome;
  }

  /// Sends the same review again. It never repeats the answer.
  Future<void> retry(ProviderContainer container) async {
    final alert = state.alert;
    if (alert == null) return;
    await submit(container, alert,
        answerSaved: state.answerSaved, isCurrent: _isCurrent);
  }

  /// Removes a finished notice: the parent answered again.
  void clearNotice() {
    if (mounted && !state.pending) state = const AlertReviewState();
  }
}

final alertReviewProvider = StateNotifierProvider.autoDispose
    .family<AlertReviewController, AlertReviewState, String>(
        (ref, alertId) => AlertReviewController(ref.keepAlive));

/// Reviews [alert] and, when its screen is already closed, says so if the review can be sent again.
Future<AlertReviewOutcome> reviewAlert(
  ProviderContainer container,
  ScaffoldMessengerState? messenger,
  AppLocalizations l10n,
  Alert alert, {
  bool answerSaved = false,
  bool Function()? isCurrent,
}) async {
  final controller = container.read(alertReviewProvider(alert.id).notifier);
  final outcome = await controller.submit(container, alert,
      answerSaved: answerSaved, isCurrent: isCurrent);
  if (!outcome.canRetry ||
      controller.isOnScreen ||
      messenger == null ||
      !messenger.mounted) {
    return outcome;
  }
  messenger.showSnackBar(SnackBar(
    content: Text(alertReviewText(l10n, outcome)!),
    action: SnackBarAction(
      label: l10n.retry,
      onPressed: () => unawaited(reviewAlert(
          container, messenger, l10n, alert,
          answerSaved: answerSaved, isCurrent: isCurrent)),
    ),
  ));
  return outcome;
}

/// The bottom of an alert's screen: what became of the review, above the buttons that ask for it.
/// [builder] gets `true` while a review is on its way, so no second one can start.
class AlertReviewFooter extends ConsumerStatefulWidget {
  const AlertReviewFooter({
    super.key,
    required this.alert,
    this.newestMessageKey,
    this.ready = true,
    required this.builder,
  });

  final Alert alert;

  /// The place of the newest flagged message, when this screen shows it. The notice about another
  /// message then has a button that goes there.
  final GlobalKey? newestMessageKey;

  /// False while the message is loading again: the notice stays, the buttons wait.
  final bool ready;
  final Widget Function(BuildContext context, bool reviewing) builder;

  @override
  ConsumerState<AlertReviewFooter> createState() => _AlertReviewFooterState();
}

class _AlertReviewFooterState extends ConsumerState<AlertReviewFooter> {
  final _slotKey = GlobalKey();

  bool _isOnScreen() =>
      mounted && (ModalRoute.of(context)?.isActive ?? true);

  @override
  void didUpdateWidget(covariant AlertReviewFooter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ready != widget.ready ||
        oldWidget.alert.attemptCount != widget.alert.attemptCount) {
      _keepNoticeInView();
    }
  }

  /// The notice appears above the buttons, and the page above it changes length when a new message
  /// arrives. A parent who is at the buttons must still see it. One who has scrolled away stays there.
  void _keepNoticeInView() {
    final footer = context.findRenderObject();
    final page = Scrollable.maybeOf(context)?.context.findRenderObject();
    if (footer is! RenderBox || !footer.hasSize || page is! RenderBox) return;
    final top = footer.localToGlobal(Offset.zero, ancestor: page).dy;
    if (top + footer.size.height <= 0 || top >= page.size.height) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final slot = _slotKey.currentContext?.findRenderObject();
      if (slot is RenderBox && slot.hasSize && !slot.size.isEmpty) {
        slot.showOnScreen(duration: const Duration(milliseconds: 200));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final provider = alertReviewProvider(widget.alert.id);
    final review = ref.watch(provider);
    ref.listen(provider.select((review) => review.outcome),
        (_, outcome) => outcome == null ? null : _keepNoticeInView());
    ref.read(provider.notifier)._slotIsOnScreen = _isOnScreen;
    final notice = _notice(context, review);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Always there, so a screen reader hears the text change.
        Semantics(
          key: _slotKey,
          container: true,
          liveRegion: true,
          child: notice ?? const SizedBox.shrink(),
        ),
        if (notice != null) const SizedBox(height: AppSpace.md),
        if (widget.ready) widget.builder(context, review.pending),
      ],
    );
  }

  /// Goes to the message, also for a screen reader.
  Future<void> _showMessage(BuildContext context, GlobalKey key) async {
    final position = Scrollable.of(context).position;
    if (key.currentContext == null) {
      // A long list does not keep what is far above. The message is near the top.
      position.jumpTo(position.minScrollExtent);
      await WidgetsBinding.instance.endOfFrame;
    }
    final target = key.currentContext;
    if (target == null || !target.mounted) return;
    await Scrollable.ensureVisible(target,
        duration: const Duration(milliseconds: 250));
    if (target.mounted) {
      target.findRenderObject()?.sendSemanticsEvent(const FocusSemanticEvent());
    }
  }

  Widget? _notice(BuildContext context, AlertReviewState review) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final outcome = review.outcome;
    Widget line(Widget leading, String text) => Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: 20, height: 20, child: Center(child: leading)),
            const SizedBox(width: AppSpace.sm),
            Expanded(
              child: Text(
                text,
                style: theme.textTheme.bodyMedium
                    ?.copyWith(color: tokens.onSurface),
              ),
            ),
          ],
        );
    // Without an answer the button below shows both of these states itself.
    if (review.pending) {
      if (!review.answerSaved) return null;
      return KeyedSubtree(
        key: const ValueKey('alertReviewPending'),
        child: line(
          const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          l10n.alertReviewPending,
        ),
      );
    }
    if (outcome == AlertReviewOutcome.confirmed) {
      if (!review.answerSaved) return null;
      // The version on the screen can already be a newer one.
      if (widget.alert.attemptCount > review.alert!.attemptCount) return null;
      return KeyedSubtree(
        key: const ValueKey('alertReviewConfirmed'),
        child: line(
          Icon(Icons.check_circle_outline,
              size: 20, color: tokens.onSurfaceVariant),
          l10n.alertReviewed,
        ),
      );
    }
    final text = outcome == null
        ? null
        : alertReviewText(l10n, outcome, answerSaved: review.answerSaved);
    if (text == null) return null;
    final container = ProviderScope.containerOf(context, listen: false);
    final controller = ref.read(alertReviewProvider(widget.alert.id).notifier);
    final (String, VoidCallback)? action = outcome!.canRetry
        ? (l10n.retry, () => unawaited(controller.retry(container)))
        : outcome == AlertReviewOutcome.updated && !widget.alert.acknowledged
            ? (
                l10n.alertMarkReviewed,
                () => unawaited(controller.submit(container, widget.alert,
                    answerSaved: review.answerSaved,
                    isCurrent: controller._isCurrent)),
              )
            // Only once the new message has arrived: before that, the place still holds the old one.
            : outcome == AlertReviewOutcome.newMessage &&
                    widget.newestMessageKey != null &&
                    widget.alert.attemptCount > review.alert!.attemptCount
                ? (
                    l10n.alertReviewSeeMessage,
                    () => unawaited(
                        _showMessage(context, widget.newestMessageKey!)),
                  )
                : null;
    return Container(
      key: const ValueKey('alertReviewNotice'),
      padding: const EdgeInsets.all(AppSpace.md),
      decoration: BoxDecoration(
        color: tokens.surfaceVariant,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: tokens.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          line(
            Icon(
              outcome.canRetry ? Icons.error_outline : Icons.info_outline,
              size: 20,
              color: tokens.onSurfaceVariant,
            ),
            text,
          ),
          if (action != null)
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton(
                key: const ValueKey('alertReviewAction'),
                style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: action.$2,
                child: Text(action.$1),
              ),
            ),
        ],
      ),
    );
  }
}
