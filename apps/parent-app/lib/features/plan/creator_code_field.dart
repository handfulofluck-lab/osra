import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/permission_errors.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart' show apiClientProvider;
import '../../theme/app_tokens.dart';

/// #2484: the code a parent heard from a YouTuber. We only remember which one the family used, so the field says that it
/// doesn't change the price. It appears only while the server has codes.
class CreatorCodeField extends StatelessWidget {
  const CreatorCodeField({super.key, required this.controller, this.error, this.enabled = true, this.action, this.onChanged, this.onDone});

  final TextEditingController controller;
  final String? error;
  final bool enabled;
  final TextInputAction? action;
  final VoidCallback? onChanged;
  final VoidCallback? onDone;

  @override
  Widget build(BuildContext context) => TextField(
        key: const ValueKey('creatorCode'),
        controller: controller,
        enabled: enabled,
        autocorrect: false,
        enableSuggestions: false,
        textCapitalization: TextCapitalization.characters,
        textInputAction: action,
        inputFormatters: [LengthLimitingTextInputFormatter(40)],
        onChanged: (_) => onChanged?.call(),
        onSubmitted: onDone == null ? null : (_) => onDone!(),
        decoration: InputDecoration(
          labelText: context.l10n.creatorCodeLabel,
          helperText: context.l10n.creatorCodeHint,
          errorText: error,
          helperMaxLines: 3,
          errorMaxLines: 3,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
        ),
      );
}

/// On Family plan, for a family that hasn't entered one yet.
class CreatorCodeCard extends ConsumerStatefulWidget {
  const CreatorCodeCard({super.key});

  @override
  ConsumerState<CreatorCodeCard> createState() => _CreatorCodeCardState();
}

class _CreatorCodeCardState extends ConsumerState<CreatorCodeCard> {
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  /// What stands here once nothing more can be entered.
  String? _done;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || _code.text.trim().isEmpty) return;
    final l10n = context.l10n;
    setState(() {
      _busy = true;
      _error = null;
    });
    String? done, error;
    try {
      await ref.read(apiClientProvider).raw.post('/v1/family/creator-code', data: {'code': _code.text.trim()});
      done = l10n.creatorCodeSaved;
    } catch (e) {
      final body = e is DioException ? e.response?.data : null;
      switch (body is Map ? body['error'] : null) {
        case 'unknown_code':
          error = l10n.creatorCodeUnknown;
        case 'code_already_used':
          done = l10n.creatorCodeUsed;
        default:
          error = friendlyErrorText(l10n, e, () => l10n.saveFailed);
      }
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _done = done;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_done case final done?) {
      return Semantics(liveRegion: true, child: Text(done, key: const ValueKey('creatorCodeDone')));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CreatorCodeField(
          controller: _code,
          error: _error,
          enabled: !_busy,
          action: TextInputAction.done,
          onChanged: () => setState(() => _error = null),
          onDone: _save,
        ),
        const SizedBox(height: AppSpace.sm),
        OutlinedButton(
          key: const ValueKey('creatorCodeSave'),
          onPressed: _busy || _code.text.trim().isEmpty ? null : _save,
          child: Text(context.l10n.save, textAlign: TextAlign.center),
        ),
      ],
    );
  }
}
