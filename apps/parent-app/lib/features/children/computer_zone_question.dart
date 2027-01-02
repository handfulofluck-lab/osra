import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/models.dart';
import '../../api/permission_errors.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/family_provider.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/error_retry_view.dart';
import '../settings/timezone_catalog.dart';

/// Windows can be set to a fixed offset, such as "UTC-11". Its zone name has the sign turned round: `Etc/GMT+11`.
final _fixedOffset = RegExp(r'^Etc/GMT([+-])(\d{1,2})$');

/// The zone of a computer, as the Parent app shows time zones everywhere. For a zone outside the app's own list the
/// server says the [offset] in minutes: a parent who has to choose needs it most there.
String computerZoneName(String zone, String languageCode, [int? offset]) {
  final fixed = _fixedOffset.firstMatch(zone);
  if (fixed != null) return firstStrongIsolate('GMT${fixed[1] == '+' ? '-' : '+'}${fixed[2]}');
  final label = formatTimezoneLabel(zone, languageCode: languageCode);
  return firstStrongIsolate(offset == null || findKnownTimezone(zone) != null ? label : '$label (${formatGmtOffset(offset)})');
}

/// #1133: the time zone on this computer was changed. A parent who may change this child's rules says which one its
/// bedtime and time limits follow. After "keep", the child's page has a quiet line with the way to change it while the two
/// clocks differ. Shows nothing while they agree, and to a parent who may not answer.
class ComputerZoneQuestion extends ConsumerStatefulWidget {
  const ComputerZoneQuestion({super.key, required this.device, this.shownAbove, this.padding = EdgeInsets.zero});

  final Device device;

  /// The alert above this, whose own sentence isn't repeated while it is about the same two zones.
  final Alert? shownAbove;
  final EdgeInsetsGeometry padding;

  @override
  ConsumerState<ComputerZoneQuestion> createState() => _ComputerZoneQuestionState();
}

class _ComputerZoneQuestionState extends ConsumerState<ComputerZoneQuestion> {
  bool _busy = false;

  /// The answer names the zone it is about, so a computer that was changed again meanwhile doesn't take it.
  Future<void> _answer(String answer, String zone) async {
    if (_busy) return;
    final container = ProviderScope.containerOf(context, listen: false);
    final id = Uri.encodeComponent(widget.device.id);
    setState(() => _busy = true);
    try {
      await container.read(apiClientProvider).raw.post(
        '/v1/devices/$id/time-zone-answer',
        data: {'answer': answer, 'zone': zone},
      );
      container.invalidate(familyProvider);
      container.invalidate(alertsProvider);
      container.invalidate(unacknowledgedAlertsProvider);
      container.invalidate(unacknowledgedCountProvider);
    } on DioException catch (e) {
      final body = e.response?.data;
      if (e.response?.statusCode == 409 && body is Map && body['error'] == 'computer_zone_changed') {
        // The computer says another zone by now: read the question again.
        container.invalidate(familyProvider);
      } else if (mounted) {
        showErrorSnackBar(
          context,
          friendlyErrorText(context.l10n, e, () => context.l10n.digestPrefsTimezoneFailed),
          onRetry: () => _answer(answer, zone),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final question = widget.device.timeZoneQuestion;
    final parent = ref.watch(familyProvider).valueOrNull?.parent;
    final mayAnswer = parent != null && (parent.role == 'owner' || parent.permissions.contains('rules'));
    if (question == null || !mayAnswer || (question.kept && widget.shownAbove != null)) return const SizedBox.shrink();

    final l10n = context.l10n;
    final tokens = context.tokens;
    final text = Theme.of(context).textTheme;
    final language = Localizations.localeOf(context).languageCode;
    final now = computerZoneName(question.now, language, question.nowOffset);
    final follows = computerZoneName(question.follows, language, question.followsOffset);
    final params = widget.shownAbove?.metadata['bodyParams'];
    final said = params is Map && params['newZone'] == question.now && params['oldZone'] == question.follows;
    const buttonSize = ButtonStyle(minimumSize: WidgetStatePropertyAll(Size(48, 48)));
    if (question.kept) {
      return Padding(
        padding: widget.padding,
        child: Column(
          key: ValueKey('computerZoneKept-${widget.device.id}'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.computerZoneKept(now, follows), style: text.bodyMedium?.copyWith(color: tokens.onSurfaceVariant)),
            TextButton(
              key: ValueKey('computerZoneUse-${widget.device.id}'),
              // Its words begin where the sentence above begins.
              style: buttonSize.copyWith(
                padding: const WidgetStatePropertyAll(EdgeInsetsDirectional.only(end: AppSpace.sm)),
                alignment: AlignmentDirectional.centerStart,
              ),
              onPressed: _busy ? null : () => _answer('use', question.asked),
              child: Text(l10n.computerZoneUse(now), textAlign: TextAlign.start),
            ),
          ],
        ),
      );
    }
    // The child may have changed the clock, so neither answer is pushed: the same look, the same width, "Keep" first.
    final buttons = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OutlinedButton(
          key: ValueKey('computerZoneKeep-${widget.device.id}'),
          style: buttonSize,
          onPressed: _busy ? null : () => _answer('keep', question.asked),
          child: Text(l10n.computerZoneKeep(follows), textAlign: TextAlign.center),
        ),
        const SizedBox(height: AppSpace.sm),
        OutlinedButton(
          key: ValueKey('computerZoneUse-${widget.device.id}'),
          style: buttonSize,
          onPressed: _busy ? null : () => _answer('use', question.asked),
          child: Text(l10n.computerZoneUse(now), textAlign: TextAlign.center),
        ),
      ],
    );
    final sentence = l10n.alertBodyComputerZone(now, follows);
    return Padding(
      padding: widget.padding,
      child: Semantics(
        key: ValueKey('computerZone-${widget.device.id}'),
        container: true,
        liveRegion: true,
        child: widget.shownAbove != null
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (!said) ...[
                    Text(sentence, style: text.bodyLarge),
                    const SizedBox(height: AppSpace.md),
                  ],
                  buttons,
                ],
              )
            : Container(
                width: double.infinity,
                padding: const EdgeInsets.all(AppSpace.md),
                decoration: BoxDecoration(
                  color: tokens.severityWarning.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  border: Border.all(color: tokens.warn),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(l10n.alertTitleComputerZone, style: text.titleMedium?.copyWith(color: tokens.onSurface)),
                    const SizedBox(height: AppSpace.xs),
                    Text(sentence, style: text.bodyMedium?.copyWith(color: tokens.onSurface)),
                    const SizedBox(height: AppSpace.sm),
                    buttons,
                  ],
                ),
              ),
      ),
    );
  }
}
