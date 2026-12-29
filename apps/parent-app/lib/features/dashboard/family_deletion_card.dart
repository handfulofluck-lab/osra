import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../api/permission_errors.dart';
import '../../core/digits.dart';
import '../../core/ltr_isolate.dart';
import '../../core/phone_clock.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/family_deletion_provider.dart';
import '../../theme/app_tokens.dart';

const _supportEmail = 'support@osratech.com';

enum _Answer { cancelled, cancelledMine, tooLate }

/// #2400: at the top of the home page as long as the family waits for its deletion. Every parent sees it, and one tap
/// cancels, without a password. Afterwards it says what happened until the page is opened again.
class FamilyDeletionCard extends ConsumerStatefulWidget {
  final EdgeInsetsGeometry margin;

  /// Higher than this it scrolls by itself, for a place that doesn't scroll.
  final double? maxHeight;

  const FamilyDeletionCard({
    super.key,
    this.margin = const EdgeInsetsDirectional.only(bottom: AppSpace.md),
    this.maxHeight,
  });

  @override
  ConsumerState<FamilyDeletionCard> createState() => _FamilyDeletionCardState();
}

class _FamilyDeletionCardState extends ConsumerState<FamilyDeletionCard> {
  late final AppLifecycleListener _lifecycle;
  bool _busy = false;
  Object? _error;
  _Answer? _answer;

  @override
  void initState() {
    super.initState();
    // The push says "open the app to see when": then it must not be the page from yesterday.
    _lifecycle = AppLifecycleListener(onResume: () => ref.invalidate(familyDeletionProvider));
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _cancel(FamilyDeletion deletion) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    _Answer? answer;
    Object? error;
    try {
      await ref.read(apiClientProvider).raw.post('/v1/family/deletion/cancel', data: {'id': deletion.id});
      answer = deletion.byMe ? _Answer.cancelledMine : _Answer.cancelled;
    } on DioException catch (e) {
      if (e.response?.statusCode == 409) {
        answer = _Answer.tooLate;
      } else if (e.response?.statusCode == 403) {
        // Only the owner can cancel this one: the card says so once it is read again.
        ref.invalidate(familyDeletionProvider);
      } else {
        error = e;
      }
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _answer = answer;
      _error = error;
    });
    if (answer != null) ref.invalidate(familyDeletionProvider);
  }

  Future<void> _dismiss(String id) async {
    await dismissEndedFamilyDeletion(id);
    if (mounted) ref.invalidate(familyDeletionProvider);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // A new request counts more than the answer about the last one.
    ref.listen(familyDeletionProvider, (before, now) {
      final id = now.valueOrNull?.id;
      if (id != null && before?.valueOrNull?.id != id && _answer != null) setState(() => _answer = null);
    });
    final deletion = ref.watch(familyDeletionProvider).valueOrNull;
    final deleteAt = deletion?.deleteAt;
    final (String, String)? words = switch (_answer) {
      _Answer.cancelledMine => (l10n.familyDeletionCancelled, l10n.familyDeletionCancelledMine),
      _Answer.cancelled => (l10n.familyDeletionCancelled, l10n.familyDeletionNothingDeleted),
      _Answer.tooLate => (l10n.familyDeletionTooLate, l10n.familyDeletionTooLateBody),
      null when deletion != null && deleteAt != null => (
          l10n.familyDeletionTitle(firstStrongIsolate(_time(l10n, deleteAt))),
          deletion.byMe
              ? l10n.familyDeletionMine
              : deletion.canCancel
                  ? l10n.familyDeletionByOwner
                  : l10n.familyDeletionOwnerOnly(ltrIsolateEmail(_supportEmail)),
        ),
      null when deletion != null => (
          l10n.familyDeletionEnded,
          switch (deletion.reason) {
            _ when !deletion.byMe => l10n.familyDeletionNothingDeleted,
            'ended_changed' => l10n.familyDeletionEndedChanged,
            'ended_used' => l10n.familyDeletionEndedUsed,
            'ended_family' => l10n.familyDeletionEndedFamily,
            _ => l10n.familyDeletionEndedBody,
          },
        ),
      null => null,
    };
    if (words == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final waiting = _answer == null && deleteAt != null;
    final onColor = waiting ? theme.colorScheme.onErrorContainer : null;
    final card = Padding(
      padding: widget.margin,
      child: Card(
        key: const ValueKey('familyDeletionCard'),
        margin: EdgeInsets.zero,
        color: waiting ? theme.colorScheme.errorContainer : null,
        child: Padding(
          padding: const EdgeInsetsDirectional.all(AppSpace.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                liveRegion: true,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(words.$1, style: theme.textTheme.titleMedium?.copyWith(color: onColor)),
                    const SizedBox(height: AppSpace.xs),
                    Text(words.$2, style: theme.textTheme.bodyMedium?.copyWith(color: onColor)),
                  ],
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: AppSpace.sm),
                Text(
                  friendlyErrorText(l10n, _error!, () => l10n.errorSomethingWentWrong),
                  key: const ValueKey('familyDeletionError'),
                  style: theme.textTheme.bodyMedium?.copyWith(color: onColor),
                ),
              ],
              if (waiting && deletion != null && deletion.canCancel) ...[
                const SizedBox(height: AppSpace.md),
                FilledButton(
                  key: const ValueKey('familyDeletionCancel'),
                  onPressed: _busy ? null : () => _cancel(deletion),
                  child: Text(l10n.familyDeletionCancel, textAlign: TextAlign.center),
                ),
              ],
              if (_answer == null && deletion != null && deleteAt == null) ...[
                const SizedBox(height: AppSpace.sm),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: TextButton(
                    key: const ValueKey('familyDeletionDismiss'),
                    style: TextButton.styleFrom(minimumSize: const Size(kMinInteractiveDimension, 48)),
                    onPressed: () => _dismiss(deletion.id),
                    child: Text(l10n.dismiss),
                  ),
                ),
              ],
              if (_answer == _Answer.cancelledMine) ...[
                const SizedBox(height: AppSpace.md),
                FilledButton(
                  key: const ValueKey('familyDeletionChangePassword'),
                  onPressed: () => context.push('/settings/password'),
                  child: Text(l10n.changePasswordMenu, textAlign: TextAlign.center),
                ),
              ],
            ],
          ),
        ),
      ),
    );
    final maxHeight = widget.maxHeight;
    if (maxHeight == null) return card;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SingleChildScrollView(child: card),
    );
  }
}

/// These languages have the word "at" between the day and the hour, or the hour reads like a part of the date.
String _time(AppLocalizations l10n, DateTime when) {
  final local = when.toLocal();
  final day = normalizeDigits(DateFormat.yMMMd(l10n.localeName).format(local));
  final clock = phoneClockText(local, localeName: l10n.localeName, use24Hour: phoneUses24HourNow());
  final at = switch (l10n.localeName.split('_').first) { 'ar' => 'في', 'en' => 'at', 'id' => 'pukul', 'ms' => 'jam', _ => null };
  return [day, if (at != null) at, clock].join(' ');
}
