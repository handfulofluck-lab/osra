import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' hide Family;

import '../../api/client.dart';
import '../../api/models.dart';
import '../../api/permission_errors.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/family_provider.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/error_retry_view.dart';
import 'timezone_catalog.dart';
import 'timezone_picker_sheet.dart';

/// #1372: saves the family's time zone. A zone that ends OSRA for a child is refused by the server the first time;
/// the owner is then asked, and only their confirmation sends it again. False when nothing was saved.
Future<bool> saveFamilyTimeZone(BuildContext context, ApiClient api, String zone) async {
  try {
    await api.raw.patch('/v1/family/me', data: {'timezone': zone});
    return true;
  } on DioException catch (e) {
    final body = e.response?.data;
    final question = body is Map && body['error'] == 'timezone_closes_child' ? TimeZoneQuestion.fromJson(body) : null;
    if (question == null) rethrow;
    if (!context.mounted) return false;
    final confirmed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheet) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(AppSpace.lg, 0, AppSpace.lg, AppSpace.lg),
        child: TimeZoneQuestionView(
          zone: zone,
          question: question,
          onBack: () => Navigator.of(sheet).pop(false),
          onConfirm: () => Navigator.of(sheet).pop(true),
        ),
      ),
    );
    if (confirmed != true) return false;
    await _confirmZone(api, zone);
    return true;
  }
}

Future<void> _confirmZone(ApiClient api, String zone) =>
    api.raw.patch('/v1/family/me', data: {'timezone': zone, 'confirmEndsProtection': true});

/// The question itself. Going back is the main button.
class TimeZoneQuestionView extends StatelessWidget {
  final String zone;
  final TimeZoneQuestion question;
  final VoidCallback? onBack;
  final VoidCallback? onConfirm;

  const TimeZoneQuestionView(
      {super.key, required this.zone, required this.question, required this.onBack, required this.onConfirm});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final names = question.children.map(firstStrongIsolate).toList();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          liveRegion: true,
          header: true,
          child: Text(l10n.endOsraZoneTitle, key: const ValueKey('endOsraZoneQuestion'), style: theme.textTheme.titleLarge),
        ),
        const SizedBox(height: AppSpace.sm),
        Text(
          l10n.endOsraZoneBody(
            firstStrongIsolate(formatTimezoneLabel(zone, languageCode: Localizations.localeOf(context).languageCode)),
            l10n.nameList(names),
          ),
          style: theme.textTheme.bodyMedium,
        ),
        if (question.otherParents) ...[
          const SizedBox(height: AppSpace.sm),
          Text(l10n.endOsraOthersTold, style: theme.textTheme.bodyMedium),
        ],
        const SizedBox(height: AppSpace.xxl),
        FilledButton(
          key: const ValueKey('endOsraZoneBack'),
          onPressed: onBack,
          child: Text(l10n.goBack, textAlign: TextAlign.center),
        ),
        const SizedBox(height: AppSpace.sm),
        TextButton(
          key: const ValueKey('endOsraZoneConfirm'),
          style: TextButton.styleFrom(foregroundColor: theme.colorScheme.error),
          onPressed: onConfirm,
          child: Text(
            names.length == 1 ? l10n.endOsraConfirmChild(names.single) : l10n.endOsraConfirmChildren,
            textAlign: TextAlign.center,
          ),
        ),
      ],
    );
  }
}

/// The same question on Home, for a zone the server filled from the owner's phone. OSRA has already stopped for these
/// children, so the card stays until the owner answers. "Go back" opens the list of time zones.
class TimeZoneQuestionCard extends ConsumerStatefulWidget {
  final Family family;
  final EdgeInsetsGeometry margin;
  const TimeZoneQuestionCard({super.key, required this.family, required this.margin});

  @override
  ConsumerState<TimeZoneQuestionCard> createState() => _TimeZoneQuestionCardState();
}

class _TimeZoneQuestionCardState extends ConsumerState<TimeZoneQuestionCard> {
  bool _busy = false;

  Future<void> _run(Future<bool> Function(ApiClient api) save) async {
    setState(() => _busy = true);
    final container = ProviderScope.containerOf(context, listen: false);
    try {
      if (await save(container.read(apiClientProvider))) container.invalidate(familyProvider);
    } catch (e) {
      if (mounted) {
        showErrorSnackBar(context, friendlyErrorText(context.l10n, e, () => context.l10n.digestPrefsTimezoneFailed),
            onRetry: () => _run(save));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickAnother(String current) async {
    final l10n = context.l10n;
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => TimezonePickerSheet(
        title: l10n.digestPrefsTimezonePickerTitle,
        searchHint: l10n.digestPrefsTimezoneSearchHint,
        emptyText: l10n.digestPrefsTimezoneEmpty,
        currentId: current,
        searchKey: const ValueKey('homeTimezoneSearch'),
        options: orderedTimezones(current),
      ),
    );
    if (picked == null || picked == current || !mounted) return;
    await _run((api) => saveFamilyTimeZone(context, api, picked));
  }

  @override
  Widget build(BuildContext context) {
    final question = widget.family.timezoneQuestion;
    final zone = widget.family.timezone;
    if (question == null || zone == null) return const SizedBox.shrink();
    return Card(
      key: const ValueKey('timeZoneQuestionCard'),
      margin: widget.margin,
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.lg),
        child: TimeZoneQuestionView(
          zone: zone,
          question: question,
          onBack: _busy ? null : () => _pickAnother(zone),
          onConfirm: _busy
              ? null
              : () => _run((api) async {
                    await _confirmZone(api, zone);
                    return true;
                  }),
        ),
      ),
    );
  }
}
