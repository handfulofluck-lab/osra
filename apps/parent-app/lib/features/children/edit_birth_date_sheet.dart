import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/models.dart';
import '../../api/permission_errors.dart';
import '../../core/date_formatting.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/family_provider.dart';
import '../../theme/app_tokens.dart';
import 'birth_date_field.dart';

/// #1372: lets a parent correct a child's date of birth. The server decides whether the change is allowed.
Future<void> showEditBirthDateSheet(BuildContext context, Child child) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => EditBirthDateSheet(child: child),
    );

class EditBirthDateSheet extends ConsumerStatefulWidget {
  final Child child;
  const EditBirthDateSheet({super.key, required this.child});

  @override
  ConsumerState<EditBirthDateSheet> createState() => _EditBirthDateSheetState();
}

class _EditBirthDateSheetState extends ConsumerState<EditBirthDateSheet> {
  late DateTime? _date = widget.child.birthDate;

  /// Shown under the field when no date is chosen.
  String? _error;

  /// Why the save was refused; shown across the sheet, so the support address fits on one line.
  String? _refusal;
  bool _busy = false;

  Future<void> _save() async {
    final l10n = context.l10n;
    final date = _date;
    if (date == null) {
      setState(() {
        _error = l10n.birthDateRequired;
        _refusal = null;
      });
      return;
    }
    if (date == widget.child.birthDate) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _refusal = null;
    });
    try {
      await ref.read(apiClientProvider).raw.patch('/v1/family/children/${widget.child.id}', data: {'birthDate': dayKey(date)});
      ref.invalidate(familyProvider);
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _refusal = birthDateSaveError(l10n, e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
          AppSpace.lg, 0, AppSpace.lg, AppSpace.lg + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l10n.editBirthDateTitle, style: theme.textTheme.titleLarge),
          const SizedBox(height: AppSpace.sm),
          Text(l10n.editBirthDateNote, style: theme.textTheme.bodyMedium),
          const SizedBox(height: AppSpace.xxl),
          BirthDateField(
            key: const ValueKey('editBirthDateField'),
            value: _date,
            enabled: !_busy,
            showHelp: false,
            errorText: _error,
            onChanged: (date) => setState(() {
              _date = date;
              _error = null;
              _refusal = null;
            }),
          ),
          if (_refusal case final refusal?) ...[
            const SizedBox(height: AppSpace.md),
            Semantics(
              liveRegion: true,
              child: SelectableText(
                refusal,
                key: const ValueKey('editBirthDateRefusal'),
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
              ),
            ),
          ],
          const SizedBox(height: AppSpace.lg),
          FilledButton(
            key: const ValueKey('editBirthDateSave'),
            onPressed: _busy ? null : _save,
            child: Text(l10n.save),
          ),
          const SizedBox(height: AppSpace.sm),
          TextButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: Text(l10n.cancel),
          ),
        ],
      ),
    );
  }
}

const _supportEmail = 'support@osratech.com';

/// The sentence for a refused change. It never says which age rule applies.
String birthDateSaveError(AppLocalizations l10n, Object error) {
  final body = error is DioException ? error.response?.data : null;
  if (body is Map && body['error'] == 'birth_date_locked') return l10n.editBirthDateLocked(ltrIsolate(_supportEmail));
  if (body is Map && body['error'] == 'birth_date_closes_child') return l10n.editBirthDateWouldEnd;
  // The gate that runs before the edit answers for the same child.
  if (childNotAvailableText(l10n, error) != null) return l10n.editBirthDateLocked(ltrIsolate(_supportEmail));
  return friendlyErrorText(l10n, error, () => l10n.saveFailed);
}
