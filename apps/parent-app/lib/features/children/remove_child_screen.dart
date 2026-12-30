import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../api/models.dart';
import '../../api/permission_errors.dart';
import '../../core/digits.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart' show apiClientProvider;
import '../../providers/family_provider.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/fitting_text.dart';
import '../settings/authenticator_needed.dart';

/// Resolves the inline error sentence for `DELETE /v1/family/children/:id` (#1129).
String removeChildErrorText(
  AppLocalizations l10n,
  Object error, {
  required String isolatedChildName,
}) {
  final notConfirmed = ownerPresenceErrorText(l10n, error);
  if (notConfirmed != null) return notConfirmed;
  if (error is DioException) {
    final status = error.response?.statusCode;
    final data = error.response?.data;
    final code = data is Map ? data['error'] : null;
    if (code == 'mfa_reenroll_required') return l10n.authenticatorNeeded;
    if (status == 401 || code == 'reauth_failed') {
      return l10n.deleteChildWrongProof;
    }
    if (status == 429) {
      return l10n.deleteChildRateLimited;
    }
  }
  return waitAfterResetText(l10n, error) ?? l10n.deleteChildFailed(isolatedChildName);
}

/// #1129: full-screen confirmation + re-authentication route (`/child/:id/remove`)
/// for permanently removing a child and unpairing all of their phones.
///
/// Order per UI/UX Bureau (7168391355): title, body, password field, optional TOTP code field
/// (only when MFA is enabled), inline error, then Cancel + destructive error-colour button.
class RemoveChildScreen extends ConsumerStatefulWidget {
  final String childId;
  final String? initialChildName;

  const RemoveChildScreen({
    super.key,
    required this.childId,
    this.initialChildName,
  });

  @override
  ConsumerState<RemoveChildScreen> createState() => _RemoveChildScreenState();
}

class _RemoveChildScreenState extends ConsumerState<RemoveChildScreen> {
  final _passwordController = TextEditingController();
  final _codeController = TextEditingController();
  bool _saving = false;
  String? _error;

  /// The server said there is no authenticator, although the status had not told us.
  bool _reenroll = false;

  @override
  void dispose() {
    _passwordController.dispose();
    _codeController.dispose();
    super.dispose();
  }

  String _resolvedChildName(FamilyOverview? overview, AppLocalizations l10n) {
    final fromOverview =
        overview?.children.where((c) => c.id == widget.childId).firstOrNull?.displayName.trim();
    if (fromOverview != null && fromOverview.isNotEmpty) return fromOverview;
    final initial = widget.initialChildName?.trim();
    if (initial != null && initial.isNotEmpty) return initial;
    return l10n.childFallback;
  }

  Future<void> _submit({
    required String isolatedChildName,
    required bool mfaEnabled,
  }) async {
    if (_saving || _passwordController.text.isEmpty) return;
    final l10n = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final code = normalizeDigits(_codeController.text.trim());
      await ref.read(apiClientProvider).raw.delete(
        '/v1/family/children/${widget.childId}',
        data: {
          'password': _passwordController.text,
          if (mfaEnabled && code.isNotEmpty) 'mfaCode': code,
        },
      );
      ref.invalidate(familyProvider);
      if (!mounted) return;
      final doneText = l10n.deleteChildDone(isolatedChildName);
      try {
        context.go('/');
      } catch (_) {
        Navigator.of(context).popUntil((route) => route.isFirst);
      }
      messenger?.showSnackBar(SnackBar(content: Text(doneText)));
    } catch (e) {
      if (!mounted) return;
      logParentError(e);
      if (isMfaReenrollRequired(e)) {
        _passwordController.clear();
        _codeController.clear();
        setState(() {
          _saving = false;
          _reenroll = true;
        });
        return;
      }
      setState(() {
        _saving = false;
        _error = removeChildErrorText(
          l10n,
          e,
          isolatedChildName: isolatedChildName,
        );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final overview = ref.watch(familyProvider).valueOrNull;
    final rawChildName = _resolvedChildName(overview, l10n);
    final isolatedName = firstStrongIsolate(rawChildName);
    final mfaEnabled = overview?.parent.mfaEnabled == true;
    final noAuthenticator = _reenroll || hasNoAuthenticator(ref, mfaEnabled: mfaEnabled);
    final canSubmit = !_saving && _passwordController.text.isNotEmpty;

    final cancelButton = TextButton(
      key: const ValueKey('removeChildCancelButton'),
      style: TextButton.styleFrom(minimumSize: const Size(0, 48)),
      onPressed: _saving
          ? null
          : () {
              final router = GoRouter.maybeOf(context);
              if (router != null && router.canPop()) {
                router.pop();
              } else {
                Navigator.of(context).maybePop();
              }
            },
      child: Text(l10n.cancel),
    );

    final Widget confirmButton = noAuthenticator
        ? SetUpAuthenticatorButton(onReturn: () => setState(() => _reenroll = false))
        : FilledButton(
            key: const ValueKey('removeChildConfirmButton'),
            style: FilledButton.styleFrom(
              backgroundColor: theme.colorScheme.error,
              foregroundColor: theme.colorScheme.onError,
              minimumSize: const Size(0, 48),
            ),
            onPressed: canSubmit
                ? () => _submit(
                      isolatedChildName: isolatedName,
                      mfaEnabled: mfaEnabled,
                    )
                : null,
            child: _saving
                ? SizedBox(
                    key: const ValueKey('removeChildSavingSpinner'),
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: theme.colorScheme.onError,
                    ),
                  )
                : Text(l10n.deleteChildConfirm, textAlign: TextAlign.center),
          );

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const BackButtonIcon(),
          tooltip: MaterialLocalizations.of(context).backButtonTooltip,
          onPressed: _saving ? null : () => Navigator.of(context).maybePop(),
        ),
      ),
      body: SafeArea(
        child: ListView(
          key: const ValueKey('removeChildScroll'),
          padding: const EdgeInsets.all(AppSpace.lg),
          children: [
            Text(
              l10n.deleteChildTitle(isolatedName),
              key: const ValueKey('removeChildTitle'),
              style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: AppSpace.md),
            Text(
              l10n.deleteChildBody(isolatedName),
              key: const ValueKey('removeChildBody'),
              style: theme.textTheme.bodyLarge,
            ),
            const SizedBox(height: AppSpace.xl),
            if (noAuthenticator)
              const AuthenticatorNeededText()
            else ...[
              FittingLabel(
                label: l10n.accountPasswordLabel,
                builder: (context, labelInField) => TextField(
                  key: const ValueKey('removeChildPasswordField'),
                  controller: _passwordController,
                  readOnly: _saving,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  textInputAction: mfaEnabled ? TextInputAction.next : TextInputAction.done,
                  decoration: InputDecoration(
                    labelText: labelInField,
                    helperText: _error != null ? null : l10n.accountPasswordNotPin,
                    helperMaxLines: 2,
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (_) => setState(() {
                    if (_error != null) _error = null;
                  }),
                ),
              ),
              if (mfaEnabled) ...[
                const SizedBox(height: AppSpace.md),
                TextField(
                  key: const ValueKey('removeChildCodeField'),
                  controller: _codeController,
                  readOnly: _saving,
                  keyboardType: TextInputType.number,
                  autocorrect: false,
                  enableSuggestions: false,
                  textInputAction: TextInputAction.done,
                  decoration: InputDecoration(
                    labelText: l10n.mfaReauthCode,
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (_) => setState(() {
                    if (_error != null) _error = null;
                  }),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: AppSpace.md),
                Text(
                  _error!,
                  key: const ValueKey('removeChildError'),
                  style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.error),
                ),
              ],
            ],
            const SizedBox(height: AppSpace.xl),
            LayoutBuilder(
              builder: (context, constraints) {
                final textScale = MediaQuery.textScalerOf(context).scale(1);
                final stackButtons = constraints.maxWidth < 360 || textScale >= 1.5;
                if (stackButtons) {
                  return Column(
                    key: const ValueKey('removeChildStackedButtons'),
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      cancelButton,
                      const SizedBox(height: AppSpace.sm),
                      confirmButton,
                    ],
                  );
                }
                return Row(
                  key: const ValueKey('removeChildRowButtons'),
                  children: [
                    Expanded(child: cancelButton),
                    const SizedBox(width: AppSpace.sm),
                    Expanded(child: confirmButton),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
