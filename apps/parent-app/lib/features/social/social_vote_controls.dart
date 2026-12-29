import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/models.dart';
import '../../app_messenger.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../providers/social_vote_provider.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/fitting_text.dart';
import '../alerts/alert_acknowledge_button.dart';
import '../alerts/alert_review.dart';

double _measureVoteButtonWidth(BuildContext context, String label) {
  final painter = TextPainter(
    text: TextSpan(
      text: label,
      style: Theme.of(context).textTheme.labelLarge,
    ),
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: 1,
  )..layout();
  return painter.width + 18 + 8 + 24;
}

/// The compact buttons have 12 at each side; the detail ones keep Flutter's 16 and 24.
const double _detailButtonExtraPadding = 16;

EdgeInsets _compactPadding(BuildContext context) => isLargeText(context)
    ? const EdgeInsets.symmetric(horizontal: 10, vertical: AppSpace.sm)
    : const EdgeInsets.symmetric(horizontal: 12);

double measureCompactVoteControlWidth(BuildContext context, String? verdict) {
  final l10n = context.l10n;
  if (verdict == null) {
    return _measureVoteButtonWidth(context, l10n.flagVoteConcerning) +
        AppSpace.sm +
        _measureVoteButtonWidth(context, l10n.flagVoteNotConcerning);
  }
  final label = verdict == 'concerning'
      ? l10n.flagVoteConcerning
      : l10n.flagVoteNotConcerning;
  return _measureVoteButtonWidth(context, label);
}

class SocialVoteControls extends ConsumerStatefulWidget {
  final String eventId;

  /// Only a vote cast from an alert detail can review that alert (#1905).
  final Alert? reviewAlert;

  /// The review is on its way: the answer behind it cannot change now (#1908).
  final bool reviewing;
  final bool compact;
  final bool? editing;
  final ValueChanged<bool>? onEditingChanged;

  const SocialVoteControls({
    super.key,
    required this.eventId,
    this.reviewAlert,
    this.reviewing = false,
    this.compact = false,
    this.editing,
    this.onEditingChanged,
  });

  @override
  ConsumerState<SocialVoteControls> createState() => _SocialVoteControlsState();
}

class _SocialVoteControlsState extends ConsumerState<SocialVoteControls> {
  bool _editing = false;

  bool get _isEditing => widget.editing ?? _editing;

  void _setEditing(bool value) {
    if (widget.editing == null) {
      setState(() => _editing = value);
    }
    widget.onEditingChanged?.call(value);
  }

  @override
  void didUpdateWidget(covariant SocialVoteControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.eventId != widget.eventId) _editing = false;
  }

  String _label(AppLocalizations l10n, String verdict) =>
      verdict == 'concerning'
          ? l10n.flagVoteConcerning
          : l10n.flagVoteNotConcerning;

  void _cast(String verdict) {
    final controller = ref.read(socialVoteProvider(widget.eventId).notifier);
    if (ref.read(socialVoteProvider(widget.eventId)).ownVerdict == verdict) {
      return;
    }
    _setEditing(false);
    _clearReviewNotice();
    unawaited(_castAndConfirm(verdict, controller));
  }

  /// The notice under an earlier answer does not belong to the next one.
  void _clearReviewNotice() {
    final alert = widget.reviewAlert;
    if (alert == null) return;
    ref.read(alertReviewProvider(alert.id).notifier).clearNotice();
  }

  /// #1531: the confirmation names what the vote did, so it waits for the response that carries
  /// the outcome. A failed save shows nothing — the existing retry path already tells the parent
  /// the vote did not land, and a "thanks" there would claim a mute that does not exist.
  Future<void> _castAndConfirm(
    String verdict,
    SocialVoteController controller, {
    bool retry = false,
  }) async {
    // Bind the confirmation to the vote that started it: the event id and the controller revision are
    // captured before awaiting, and a superseding vote moves the revision, so the older response can
    // never show a line for a vote the parent has already replaced (Codex review, 19:32).
    final eventId = widget.eventId;
    final alert = widget.reviewAlert;
    final scope = ProviderScope.containerOf(context, listen: false);
    final messenger = ScaffoldMessenger.of(context);
    final l10n = context.l10n;
    final pending = retry ? controller.retry() : controller.vote(verdict);
    final revision = controller.revision;
    await pending;
    if (!controller.isCurrent(revision)) return;
    final vote = scope.read(socialVoteProvider(eventId));
    if (vote.needsRetry || vote.isUnavailable || vote.ownVerdict != verdict) {
      return;
    }
    if (!mounted || widget.eventId != eventId) {
      if (alert != null && !alert.acknowledged) {
        await _review(scope, messenger, alert, controller, revision, l10n);
      }
      return;
    }
    final line = switch (vote.muteKind) {
      'sender_muted' => l10n.socialMuteSenderMuted,
      'template_suppressed' => l10n.socialMuteTemplateSuppressed,
      // #1531 Arabic Bureau 8 Dec: no_mute is the server's default case and must say that nothing
      // was muted, not reuse the generic thanks.
      'no_mute' => l10n.socialMuteNone,
      _ => l10n.flagVoteThanks,
    };
    final undo = showUndoSnackBar(
      messenger,
      message: line,
      undoLabel: l10n.undo,
      onUndo: () => unawaited(controller.undo()),
      accessibleWindow: alert == null ? null : kAckAccessibleUndoWindow,
    );
    if (alert == null || alert.acknowledged) return;
    if (await undo.closed == SnackBarClosedReason.action) return;
    await _review(scope, messenger, alert, controller, revision, l10n);
  }

  // Capture the original alert and revision. A retry must never re-submit
  // feedback or acknowledge the latest version of a changed conversation.
  static Future<void> _review(
    ProviderContainer scope,
    ScaffoldMessengerState messenger,
    Alert alert,
    SocialVoteController controller,
    int revision,
    AppLocalizations l10n,
  ) async {
    bool isCurrent() => controller.isCurrent(revision);
    if (!isCurrent()) return;
    await reviewAlert(scope, messenger, l10n, alert,
        answerSaved: true, isCurrent: isCurrent);
  }

  void _clear() {
    _clearReviewNotice();
    final controller = ref.read(socialVoteProvider(widget.eventId).notifier);
    _setEditing(false);
    unawaited(controller.withdraw());
    final l10n = context.l10n;
    showUndoSnackBar(
      ScaffoldMessenger.of(context),
      message: l10n.flagVoteCleared,
      undoLabel: l10n.undo,
      onUndo: () => unawaited(controller.undo()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final vote = ref.watch(socialVoteProvider(widget.eventId));
    if (vote.isUnavailable) {
      final alert = widget.reviewAlert;
      return alert == null
          ? const SizedBox.shrink()
          : AlertAcknowledgeButton(
              alert: alert,
              fullWidth: true,
              reviewing: widget.reviewing,
            );
    }
    final l10n = context.l10n;
    final latestVerdict = vote.verdict;
    final voterLine = vote.parentDisplayName == null || latestVerdict == null
        ? null
        : l10n.flagVoteBy(
            firstStrongIsolate(vote.parentDisplayName!),
            _label(l10n, latestVerdict),
          );

    final content = widget.compact
        ? _buildCompact(vote, voterLine)
        : _buildDetail(vote, voterLine);
    if (!vote.isSaving && !vote.needsRetry) return content;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        content,
        const SizedBox(height: AppSpace.xs),
        Wrap(
          spacing: AppSpace.sm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (vote.isSaving)
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            Text(l10n.saving, style: Theme.of(context).textTheme.bodySmall),
            if (vote.needsRetry)
              TextButton(
                onPressed: () {
                  final controller =
                      ref.read(socialVoteProvider(widget.eventId).notifier);
                  final verdict = vote.ownVerdict;
                  if (widget.reviewAlert == null || verdict == null) {
                    unawaited(controller.retry());
                  } else {
                    unawaited(
                        _castAndConfirm(verdict, controller, retry: true));
                  }
                },
                child: Text(l10n.retry),
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildDetail(SocialVoteState vote, String? voterLine) {
    final l10n = context.l10n;
    return LayoutBuilder(builder: (context, constraints) {
      // Side by side only while both labels fit whole: "Tidak mengkhawatirkan" broke in the middle of a word.
      final half = (constraints.maxWidth - AppSpace.sm) / 2;
      final vertical = constraints.maxWidth < 340 ||
          MediaQuery.textScalerOf(context).scale(14) > 21 ||
          [l10n.flagVoteConcerning, l10n.flagVoteNotConcerning].any((label) =>
              _measureVoteButtonWidth(context, label) + _detailButtonExtraPadding > half);
      final choices = [
        _detailChoice('concerning', vote.ownVerdict),
        _detailChoice('not_concerning', vote.ownVerdict),
      ];
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l10n.flagVoteQuestion,
              style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: AppSpace.md),
          if (vertical)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                choices[0],
                const SizedBox(height: AppSpace.sm),
                choices[1],
              ],
            )
          else
            Row(
              children: [
                Expanded(child: choices[0]),
                const SizedBox(width: AppSpace.sm),
                Expanded(child: choices[1]),
              ],
            ),
          if (vote.ownVerdict != null) ...[
            const SizedBox(height: AppSpace.sm),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Semantics(
                label: l10n.flagVoteA11yClear,
                button: true,
                child: TextButton(
                  onPressed: widget.reviewing ? null : _clear,
                  style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                  child: Text(l10n.flagVoteClear),
                ),
              ),
            ),
          ],
          const SizedBox(height: AppSpace.sm),
          Text(
            l10n.flagVoteHelp,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: context.tokens.onSurfaceVariant,
                ),
          ),
          if (voterLine != null) ...[
            const SizedBox(height: AppSpace.xs),
            Text(voterLine, style: Theme.of(context).textTheme.bodySmall),
          ],
        ],
      );
    });
  }

  Widget _detailChoice(String verdict, String? selectedVerdict) {
    final l10n = context.l10n;
    final selected = selectedVerdict == verdict;
    final label = _label(l10n, verdict);
    final icon = verdict == 'concerning' ? Icons.flag : Icons.check_circle;
    if (!selected) {
      return OutlinedButton.icon(
        onPressed: widget.reviewing ? null : () => _cast(verdict),
        icon: Icon(icon, size: 18),
        label: Text(label),
        style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
      );
    }
    final tokens = context.tokens;
    final concerning = verdict == 'concerning';
    return MergeSemantics(
      child: Semantics(
        selected: true,
        button: true,
        enabled: true,
        child: FilledButton.tonalIcon(
          onPressed: () {},
          icon: const Icon(Icons.check, size: 18),
          label: Text(label),
          style: FilledButton.styleFrom(
            minimumSize: const Size(48, 48),
            backgroundColor: concerning
                ? tokens.severityWarning.withValues(alpha: 0.24)
                : tokens.surfaceVariant,
            foregroundColor:
                concerning ? tokens.severityWarningText : tokens.onSurface,
          ),
        ),
      ),
    );
  }

  Widget _buildCompact(SocialVoteState vote, String? voterLine) {
    final verdict = vote.ownVerdict;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (verdict != null && !_isEditing)
          _selectedPill(verdict)
        else
          Wrap(
            spacing: AppSpace.sm,
            runSpacing: AppSpace.xs,
            children: [
              _compactChoice('concerning', verdict),
              _compactChoice('not_concerning', verdict),
            ],
          ),
        if (voterLine != null) ...[
          const SizedBox(height: AppSpace.xs),
          Text(voterLine, style: Theme.of(context).textTheme.bodySmall),
        ],
      ],
    );
  }

  Widget _compactChoice(String verdict, String? selectedVerdict) {
    final l10n = context.l10n;
    final concerning = verdict == 'concerning';
    final selected = selectedVerdict == verdict;
    final tokens = context.tokens;
    final a11yLabel = concerning
        ? l10n.flagVoteA11yConcerning
        : l10n.flagVoteA11yNotConcerning;
    final label = _label(l10n, verdict);
    // The words need the icon's room at large text.
    final icon = isLargeText(context) ? null : Icon(concerning ? Icons.flag : Icons.check_circle, size: 18);
    final Widget button;
    if (selected) {
      final bg = concerning
          ? tokens.severityWarning.withValues(alpha: 0.24)
          : tokens.surfaceVariant;
      final fg =
          concerning ? tokens.severityWarningText : tokens.onSurfaceVariant;
      button = FilledButton.tonalIcon(
        onPressed: null,
        icon: icon,
        label: Text(label),
        style: FilledButton.styleFrom(
          minimumSize: const Size(48, 48),
          padding: _compactPadding(context),
          backgroundColor: bg,
          foregroundColor: fg,
          disabledBackgroundColor: bg,
          disabledForegroundColor: fg,
          side: BorderSide(color: tokens.border),
        ),
      );
    } else {
      button = OutlinedButton.icon(
        onPressed: () => _cast(verdict),
        icon: icon,
        label: Text(label),
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(48, 48),
          padding: _compactPadding(context),
          side: BorderSide(color: tokens.border),
        ),
      );
    }
    return Tooltip(
      message: a11yLabel,
      excludeFromSemantics: true,
      child: Semantics(
        label: a11yLabel,
        button: true,
        selected: selected,
        enabled: !selected,
        child: button,
      ),
    );
  }

  Widget _selectedPill(String verdict) {
    final l10n = context.l10n;
    final concerning = verdict == 'concerning';
    final tokens = context.tokens;
    return FilledButton.tonalIcon(
      onPressed: () => _setEditing(true),
      icon: const Icon(Icons.check, size: 18),
      label: Text(_label(l10n, verdict)),
      style: FilledButton.styleFrom(
        minimumSize: const Size(48, 48),
        padding: _compactPadding(context),
        backgroundColor: concerning
            ? tokens.severityWarning.withValues(alpha: 0.24)
            : tokens.surfaceVariant,
        foregroundColor:
            concerning ? tokens.severityWarningText : tokens.onSurfaceVariant,
        shape: const StadiumBorder(),
      ),
    );
  }
}
