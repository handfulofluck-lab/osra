import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../api/models.dart';
import '../../api/permission_errors.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart' show apiClientProvider, authProvider;
import '../../providers/family_provider.dart';
import '../../theme/app_tokens.dart';
import '../plan/family_plan.dart';
import '../plan/plan_screen.dart' show planStoreName;
import 'authenticator_needed.dart';
import 'reauth_dialog.dart';

/// What the two deletions mean, so the sentence the parent reads is the sentence that happens.
///
/// The owner's request removes **the whole family** — every child, every device and every other
/// parent — through `DELETE /v1/family`. Anyone else removes **only their own account** through
/// `DELETE /v1/me`, and the family carries on without them. Both routes already exist (#464); this
/// screen is the only thing that was missing, and Play requires it to be reachable in the app.
enum DeleteScope { family, self }

/// The scope for this parent, or null while the overview has not loaded.
///
/// `owner` is the only role that can delete the family; the API answers `owner_role_required` or
/// `owner_must_delete_family` for the other direction, so deciding here keeps a parent from being
/// shown an action that can only fail.
DeleteScope? deleteScopeFor(Parent overviewParent) =>
    overviewParent.role == 'owner' ? DeleteScope.family : DeleteScope.self;

/// Roadmap 5.2 / #442 PR 2: the in-app half of account deletion.
///
/// Deliberately slow, like the consent withdrawal: the copy states what stops and what is deleted, and
/// the button stays disabled until the parent types their own email. Deletion has no undo, and an
/// "undo" would mean keeping a child's data we told the parent we had deleted.
class DeleteAccountScreen extends ConsumerStatefulWidget {
  const DeleteAccountScreen({super.key});

  @override
  ConsumerState<DeleteAccountScreen> createState() => _DeleteAccountScreenState();
}

class _DeleteAccountScreenState extends ConsumerState<DeleteAccountScreen> {
  final _confirm = TextEditingController();
  bool _busy = false;
  String? _error;

  /// The server said there is no authenticator, although the status had not told us.
  bool _reenroll = false;

  @override
  void dispose() {
    _confirm.dispose();
    super.dispose();
  }

  /// The account the deletion applies to, from the same overview that gives the role — one source for
  /// both, so the email the parent is asked to type is the email the server holds.
  String get _email => ref.read(familyProvider).valueOrNull?.parent.email ?? '';

  /// Normalised on both sides, as `/login` and #467 are: `Karim@…` against `karim@…` must not leave the
  /// button dead (#442 PR 2 review).
  bool get _matches {
    final email = _email.trim().toLowerCase();
    return email.isNotEmpty && _confirm.text.trim().toLowerCase() == email;
  }

  Future<void> _submit(DeleteScope scope) async {
    if (_busy || !_matches) return;
    final l10n = context.l10n;
    final proof = await showReauthDialog(context);
    if (proof == null || !mounted) return;
    // `#464`'s ReauthSchema takes `password` (required) and an optional `mfaCode`; the shared dialog
    // allows a code alone for other calls, so the password is required here rather than letting the
    // server answer a 401 the parent cannot read as "you left the password blank".
    if (proof.password.trim().isEmpty) {
      setState(() => _error = l10n.deleteAccountPasswordRequired);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(apiClientProvider).raw.delete(
            scope == DeleteScope.family ? '/v1/family' : '/v1/me',
            data: {
              'password': proof.password,
              if (proof.code.trim().isNotEmpty) 'mfaCode': proof.code.trim(),
            },
          );
      // The account the token belongs to is gone: drop the local session and go back to sign-in.
      // The navigation is guarded on purpose — a failure to route must not be reported as "the account
      // was not deleted", which is what fell through to the generic catch before (#469 review).
      await ref.read(authProvider.notifier).logout();
      ref.invalidate(familyProvider);
      if (mounted) {
        try {
          context.go('/login');
        } catch (_) {
          // Deliberately swallowed: a screen that cannot route must not report the deletion as failed.
        }
      }
    } on DioException catch (e) {
      if (!mounted) return;
      logParentError(e);
      setState(() {
        _busy = false;
        _reenroll = isMfaReenrollRequired(e);
        _error = _reenroll ? null : deleteAccountError(l10n, e);
      });
    } catch (e) {
      if (!mounted) return;
      logParentError(e);
      setState(() {
        _busy = false;
        _error = isNetworkOrPlainFailure(l10n, e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final family = ref.watch(familyProvider);
    final overview = family.valueOrNull;
    final parent = overview?.parent;
    final scope = parent == null ? null : deleteScopeFor(parent);
    final isOwner = scope == DeleteScope.family;
    final noAuthenticator = _reenroll || hasNoAuthenticator(ref, mfaEnabled: parent?.mfaEnabled == true);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.deleteAccountTitle)),
      body: OverviewNotLoaded(
        overview: overview,
        error: family.hasError ? friendlyErrorText(l10n, family.error!, () => l10n.familyLoadFailed) : null,
        onRetry: () => ref.invalidate(familyProvider),
        child: ListView(
        // #1427: keep destructive delete/cancel buttons above Android's 3-button nav bar.
        padding: EdgeInsetsDirectional.fromSTEB(
          AppSpace.lg,
          AppSpace.lg,
          AppSpace.lg,
          AppSpace.lg + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          Card(
            color: context.tokens.surfaceVariant,
            child: Padding(
              padding: const EdgeInsets.all(AppSpace.md),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.warning_amber_rounded, color: context.tokens.danger),
                  const SizedBox(width: AppSpace.sm),
                  Expanded(
                    child: Text(
                      isOwner ? l10n.deleteAccountFamilyWarning : l10n.deleteAccountSelfWarning,
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppSpace.lg),
          _SectionTitle(isOwner ? l10n.deleteAccountFamilyStopsTitle : l10n.deleteAccountSelfStopsTitle),
          for (final line in isOwner ? _familyStops(l10n) : _selfStops(l10n)) _Bullet(line),
          if (isOwner && ref.watch(planEnabledProvider)) const _StillBilledNotice(),
          const SizedBox(height: AppSpace.lg),
          if (noAuthenticator) ...[
            const AuthenticatorNeededText(),
            const SizedBox(height: AppSpace.lg),
            SetUpAuthenticatorButton(onReturn: () => setState(() => _reenroll = false)),
          ] else ...[
            // Above the field, not as its label: a label is cut to one line, and this one names the address to type.
            // Screen readers get the same sentence as the field's name, once.
            ExcludeSemantics(
              child: Text(
                // Between right-to-left words the @ at the end of a line is easy to misread, so there the address
                // gets its own line.
                l10n.deleteAccountTypeEmail(
                    '${Directionality.of(context) == TextDirection.rtl ? '\n' : ''}${ltrIsolateEmail(_email)}'),
                key: const ValueKey('deleteAccountTypeEmail'),
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
            const SizedBox(height: AppSpace.sm),
            MergeSemantics(
              child: Semantics(
                label: l10n.deleteAccountTypeEmail(_email),
                child: TextField(
                  key: const ValueKey('deleteAccountConfirm'),
                  controller: _confirm,
                  enabled: !_busy,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                    helperText: l10n.deleteAccountTypeHint,
                    helperMaxLines: 3,
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: AppSpace.sm),
              Text(
                _error!,
                key: const ValueKey('deleteAccountError'),
                style: TextStyle(color: context.tokens.danger),
              ),
            ],
            const SizedBox(height: AppSpace.lg),
            FilledButton(
              key: const ValueKey('deleteAccountSubmit'),
              style: FilledButton.styleFrom(
                backgroundColor: context.tokens.danger,
                foregroundColor: context.tokens.onDanger,
                minimumSize: const Size.fromHeight(52),
              ),
              onPressed: (_busy || !_matches || scope == null) ? null : () => _submit(scope),
              child: Text(_busy ? l10n.deleteAccountBusy : l10n.deleteAccountSubmit),
            ),
          ],
          const SizedBox(height: AppSpace.xs),
          TextButton(
            key: const ValueKey('deleteAccountCancel'),
            onPressed: _busy ? null : () => context.pop(),
            child: Text(l10n.cancel),
          ),
        ],
      )),
    );
  }
}

/// Deleting the family does not stop the store from charging, and only the parent can cancel there. The notice never
/// blocks the deletion: if the plan cannot be read it says so and offers to try again.
class _StillBilledNotice extends ConsumerWidget {
  const _StillBilledNotice();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final state = ref.watch(familyPlanProvider);
    final plan = state.valueOrNull;
    if (plan == null && !state.hasError) return const SizedBox.shrink();
    if (plan != null && !plan.stillBilled) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: AppSpace.lg),
      child: Card(
        key: const ValueKey('deleteAccountStillBilled'),
        color: context.tokens.surfaceVariant,
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.md),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.warning_amber_rounded, color: context.tokens.danger),
              const SizedBox(width: AppSpace.sm),
              Expanded(
                child: Text(
                  plan == null ? l10n.planLoadFailed : l10n.deleteAccountStillBilled(planStoreName(l10n, plan.manageOn!)),
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
              if (plan == null)
                TextButton(
                  key: const ValueKey('deleteAccountPlanRetry'),
                  onPressed: () => ref.invalidate(familyPlanProvider),
                  child: Text(l10n.retry),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

List<String> _familyStops(AppLocalizations l10n) => [
      l10n.deleteAccountFamilyStopsData,
      l10n.deleteAccountFamilyStopsDevices,
      l10n.deleteAccountFamilyStopsParents,
    ];

List<String> _selfStops(AppLocalizations l10n) => [
      l10n.deleteAccountSelfStopsAccount,
      l10n.deleteAccountSelfStopsFamilyKept,
    ];

/// The one sentence for a refusal, so a `409` or a `428` never reaches the parent as a code.
String deleteAccountError(AppLocalizations l10n, DioException e) {
  final body = e.response?.data;
  final code = body is Map ? body['error'] : null;
  return switch (code) {
    'reauth_failed' => l10n.deleteAccountReauthFailed,
    'mfa_reenroll_required' => l10n.authenticatorNeeded,
    'consent_records_held' => l10n.deleteAccountConsentHeld,
    'owner_role_required' => l10n.deleteAccountOnlyOwner,
    'owner_must_delete_family' => l10n.deleteAccountOwnerMustUseFamily,
    _ => friendlyErrorText(l10n, e, () => l10n.deleteAccountFailed),
  };
}

String isNetworkOrPlainFailure(AppLocalizations l10n, Object error) =>
    friendlyErrorText(l10n, error, () => l10n.deleteAccountFailed);

/// A `null` overview is "not loaded yet", not "no account": showing either copy while the role is
/// unknown would offer the wrong deletion, so this never falls back to one.
///
/// And it does not spin forever: `GET /v1/family/me` failing leaves the role unknown, which is exactly
/// the state where guessing is wrong — so the error is shown with a Retry instead (#442 PR 2 review).
class OverviewNotLoaded extends StatelessWidget {
  const OverviewNotLoaded({
    super.key,
    required this.overview,
    required this.child,
    this.error,
    this.onRetry,
  });

  final FamilyOverview? overview;
  final Widget child;
  final String? error;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    if (overview != null) return child;
    if (error != null && onRetry != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off, size: 32),
              const SizedBox(height: AppSpace.sm),
              Text(context.l10n.deleteAccountLoadFailed, textAlign: TextAlign.center),
              const SizedBox(height: AppSpace.xs),
              Text(error!, textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: AppSpace.md),
              OutlinedButton(
                key: const ValueKey('deleteAccountRetry'),
                onPressed: onRetry,
                child: Text(context.l10n.retry),
              ),
            ],
          ),
        ),
      );
    }
    return const Center(child: CircularProgressIndicator());
  }
}

class _SectionTitle extends StatelessWidget {
  final String text;
  const _SectionTitle(this.text);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: AppSpace.xs),
        child: Text(text, style: Theme.of(context).textTheme.titleSmall),
      );
}

class _Bullet extends StatelessWidget {
  final String text;
  const _Bullet(this.text);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.only(bottom: AppSpace.xs),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: AppSpace.xxs),
              child: Icon(Icons.circle, size: 6, color: context.tokens.onSurfaceVariant),
            ),
            const SizedBox(width: AppSpace.sm),
            Expanded(child: Text(text, style: Theme.of(context).textTheme.bodyMedium)),
          ],
        ),
      );
}
