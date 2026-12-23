import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/models.dart';
import '../../api/permission_errors.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/clock_provider.dart';
import '../../providers/family_provider.dart';
import '../../theme/app_tokens.dart';
import 'add_child_p04_screen.dart' show birthYearExampleText, childBirthYearError, parseBirthYear;

/// #1372: lets a parent correct a child's birth year. The server decides whether the change is allowed.
Future<void> showEditBirthYearSheet(BuildContext context, Child child) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => EditBirthYearSheet(child: child),
    );

class EditBirthYearSheet extends ConsumerStatefulWidget {
  final Child child;
  const EditBirthYearSheet({super.key, required this.child});

  @override
  ConsumerState<EditBirthYearSheet> createState() => _EditBirthYearSheetState();
}

class _EditBirthYearSheetState extends ConsumerState<EditBirthYearSheet> {
  late final _year = TextEditingController(text: '${widget.child.birthYear}');
  /// What is wrong with the typed year; shown under the field.
  String? _error;

  /// Why the save was refused; shown across the sheet, so the support address fits on one line.
  String? _refusal;
  bool _busy = false;

  @override
  void dispose() {
    _year.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final l10n = context.l10n;
    final invalid = childBirthYearError(l10n, _year.text, ref.read(clockProvider)());
    if (invalid != null) {
      setState(() {
        _error = invalid;
        _refusal = null;
      });
      return;
    }
    final year = parseBirthYear(_year.text)!;
    if (year == widget.child.birthYear) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _refusal = null;
    });
    try {
      await ref.read(apiClientProvider).raw.patch('/v1/family/children/${widget.child.id}', data: {'birthYear': year});
      ref.invalidate(familyProvider);
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _refusal = birthYearSaveError(l10n, e);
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
          Text(l10n.editBirthYearTitle, style: theme.textTheme.titleLarge),
          const SizedBox(height: AppSpace.sm),
          Text(l10n.editBirthYearNote, style: theme.textTheme.bodyMedium),
          const SizedBox(height: AppSpace.lg),
          TextField(
            key: const ValueKey('editBirthYearField'),
            controller: _year,
            enabled: !_busy,
            keyboardType: TextInputType.number,
            onSubmitted: (_) => _save(),
            decoration: InputDecoration(
              labelText: l10n.birthYearLabel,
              helperText: birthYearExampleText(l10n, ref.read(clockProvider)()),
              helperMaxLines: 3,
              errorText: _error,
              errorMaxLines: 4,
              border: const OutlineInputBorder(),
            ),
          ),
          if (_refusal case final refusal?) ...[
            const SizedBox(height: AppSpace.md),
            Semantics(
              liveRegion: true,
              child: SelectableText(
                refusal,
                key: const ValueKey('editBirthYearRefusal'),
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
              ),
            ),
          ],
          const SizedBox(height: AppSpace.lg),
          FilledButton(
            key: const ValueKey('editBirthYearSave'),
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
String birthYearSaveError(AppLocalizations l10n, Object error) {
  final body = error is DioException ? error.response?.data : null;
  if (body is Map && body['error'] == 'birth_year_locked') return l10n.editBirthYearLocked(ltrIsolate(_supportEmail));
  // The gate that runs before the edit answers for the same child.
  if (childNotAvailableText(l10n, error) != null) return l10n.editBirthYearLocked(ltrIsolate(_supportEmail));
  return friendlyErrorText(l10n, error, () => l10n.saveFailed);
}
