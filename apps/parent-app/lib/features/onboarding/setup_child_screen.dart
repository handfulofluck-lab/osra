import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/session_scope.dart';
import '../../api/models.dart';
import '../../l10n/l10n.dart';
import '../../widgets/field_question.dart';
import '../auth/sign_out.dart';
import '../children/add_child_p04_screen.dart';
import '../../providers/auth_provider.dart';
import '../../providers/family_provider.dart';
import '../../providers/onboarding_provider.dart';
import '../../theme/app_tokens.dart';
import 'onboarding_messages.dart';
import 'setup_routine_screen.dart';
import 'setup_way_home.dart';
import '../children/birth_date_field.dart';
import '../../core/date_formatting.dart';
import '../children/consent_step.dart';

/// Wizard step 2: add the child with the consent the API requires. The legacy
/// form and P-04 both ask for the name and the full date of birth. Existing
/// children are listed for pairing instead of asking for a duplicate.
class SetupChildScreen extends ConsumerStatefulWidget {
  const SetupChildScreen({super.key});

  @override
  ConsumerState<SetupChildScreen> createState() => _SetupChildScreenState();
}

class _SetupChildScreenState extends ConsumerState<SetupChildScreen> {
  final _name = TextEditingController();
  DateTime? _birthDate;
  String? _birthDateError;
  final _consentFocus = FocusNode();
  final _consentTileKey = GlobalKey();
  final _childAgreedFocus = FocusNode();
  final _childAgreedTileKey = GlobalKey();
  late String _jurisdiction;
  bool _affirmed = false;
  bool _childAgreed = false;
  String? _childAgreedError;
  String? _consentError;
  bool _busy = false;
  String? _error;

  /// The child picked on this page when the account already has several.
  String? _pickedChildId;

  @override
  void initState() {
    super.initState();
    _jurisdiction = ref.read(authProvider).family?.region ?? 'US';
  }

  @override
  void dispose() {
    _name.dispose();
    _consentFocus.dispose();
    _childAgreedFocus.dispose();
    super.dispose();
  }

  /// #1290 (Codex on #1672): a child that already existed keeps its rules, so it goes straight to
  /// pairing. Only a child created on this phone whose routine step was left unfinished returns to it.
  ///
  /// The first tap counts: until the next page is open, neither another tap nor another child is taken.
  Future<void> _continueWithExisting(String childId) async {
    if (_busy) return;
    setState(() => _busy = true);
    var leaving = false;
    try {
      final owed = await isSetupRoutineOwed(childId);
      if (!mounted) return;
      if (owed) {
        await ref.read(onboardingProvider.notifier).childAdded(childId);
      } else {
        await ref.read(onboardingProvider.notifier).existingChildChosen(childId);
      }
      if (!mounted) return;
      leaving = true;
      context.go(owed ? '/setup/routine' : '/setup/pair');
    } finally {
      if (mounted && !leaving) setState(() => _busy = false);
    }
  }

  Future<void> _createChild() async {
    final l10n = context.l10n;
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = l10n.onboardingChildNameRequired);
      return;
    }
    final birthDate = _birthDate;
    if (birthDate == null) {
      setState(() {
        _error = null;
        _birthDateError = l10n.birthDateRequired;
      });
      return;
    }
    if (!_affirmed) {
      setState(() => _consentError = l10n.p04GuardianRequired);
      _consentFocus.requestFocus();
      final tile = _consentTileKey.currentContext;
      if (tile != null) Scrollable.ensureVisible(tile);
      return;
    }
    if (!_childAgreed) {
      setState(() => _childAgreedError = l10n.childAgreedRequired);
      _childAgreedFocus.requestFocus();
      final tile = _childAgreedTileKey.currentContext;
      if (tile != null) Scrollable.ensureVisible(tile);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final tokenStore = ref.read(sessionScopeControllerProvider).tokenStore;
    final generation = tokenStore.generation;
    try {
      final res = await ref.read(apiClientProvider).raw.post('/v1/family/children', data: {
        'displayName': name,
        'birthDate': dayKey(birthDate),
        // F2 (#1305, Ahmed's review): the wizard is the path a new parent takes for their first
        // child, so it attests the same way P-04 does — the guardian checkbox is the attestation
        // and no method picker can name a check that never ran (#1291).
        'consent': consentPayload(_jurisdiction),
      });
      final data = res.data is Map ? Map<String, dynamic>.from(res.data as Map) : const <String, dynamic>{};
      final child = data['child'] is Map ? Map<String, dynamic>.from(data['child'] as Map) : const <String, dynamic>{};
      final childId = (child['id'] ?? data['id'])?.toString() ?? '';
      ref.invalidate(familyProvider);
      await setSetupRoutineOwed(
        childId,
        true,
        tokenStore: tokenStore,
        generation: generation,
      );
      if (!mounted) return;
      ref.read(onboardingProvider.notifier).childAdded(childId);
      context.go('/setup/routine');
    } on DioException catch (e) {
      if (mounted) setState(() => _error = onboardingChildError(l10n, e));
    } catch (_) {
      if (mounted) setState(() => _error = l10n.onboardingChildFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // #1363 (Hydrogen's B1): Back must never end the session. The router deliberately keeps a
  // half-set-up account inside the wizard (`app.dart`, "a half-set-up account must not be left on the
  // dashboard"), so the only exits the design allows are finishing it or signing out. The back arrow
  // and the system gesture are therefore inert on this step; signing out is its own explicit button,
  // requested by Claude on #1365 so a parent can still switch accounts.

  /// A way out without a dead end: sign out and return to the sign-in step, behind the existing
  /// confirm dialog. Progress already saved on the server stays on the account.
  Future<void> _leaveSetup() async {
    final l10n = context.l10n;
    final leave = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('onboardingLeaveDialog'),
        scrollable: true,
        title: Text(l10n.onboardingLeaveTitle),
        content: Text(l10n.onboardingLeaveBody),
        actions: [
          TextButton(
            key: const ValueKey('onboardingLeaveStay'),
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n.onboardingLeaveStay),
          ),
          FilledButton(
            key: const ValueKey('onboardingLeaveConfirm'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(l10n.onboardingLeaveConfirm),
          ),
        ],
      ),
    );
    if (leave != true || !mounted) return;
    setState(() => _busy = true);
    final signedOut = await signOutOrExplain(context, ref);
    if (mounted) setState(() => _busy = false);
    if (!signedOut) return;
    await ref.read(onboardingProvider.notifier).backToSignIn();
    if (mounted) context.go('/sign-in');
  }

  Widget _signOutButton(AppLocalizations l10n) {
    // No Center/Expanded here: in a Scaffold's bottomNavigationBar the height constraint is bounded, so an
    // Align/Center would expand to the whole screen and leave the body zero pixels tall (#1365, seen in CI).
    return TextButton.icon(
      key: const ValueKey('onboardingSignOut'),
      onPressed: _busy ? null : _leaveSetup,
      icon: const Icon(Icons.logout),
      label: Text(l10n.settingsSignOut),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final family = ref.watch(familyProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.onboardingChildTitle),
        // #1363: no Back action, so the arrow is not shown rather than shown-and-dead.
        automaticallyImplyLeading: false,
      ),
      body: PopScope(
        // #1363: the hardware/gesture back must not leave a half-set-up account with nowhere to go.
        canPop: false,
        child: SafeArea(
        child: family.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, __) => _LoadFailed(
            message: l10n.onboardingNoNetwork,
            onRetry: () => ref.invalidate(familyProvider),
          ),
          data: (overview) {
            if (overview.children.isNotEmpty) {
              return _buildExisting(context, l10n, overview.children);
            }
            if (ref.watch(p04AddChildEnabledProvider)) {
              return AddChildP04Form(
                jurisdiction: overview.family.region,
                onCreated: _continueWithExisting,
              );
            }
            return _buildForm(context, l10n);
          },
        ),
        ),
      ),
      // #1365 (Claude): the back arrow never signs out, so the switch-account path is this explicit
      // button — the existing Sign out string and the existing confirm dialog, outside the scroll body
      // so the P-04 form and the legacy form both show it.
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.only(bottom: AppSpace.xs),
          child: Align(
            alignment: Alignment.center,
            heightFactor: 1,
            child: _signOutButton(l10n),
          ),
        ),
      ),
    );
  }

  /// With one child there is nothing to choose. With several, the parent picks the child this phone is for: the next
  /// page makes a code for exactly that child. Coming back, the child picked before is still marked.
  Widget _buildExisting(BuildContext context, AppLocalizations l10n, List<Child> children) {
    final several = children.length > 1;
    final wanted = _pickedChildId ?? ref.watch(onboardingProvider).childId;
    final picked = several ? children.where((child) => child.id == wanted).firstOrNull : children.first;
    return ListView(
      padding: const EdgeInsets.all(AppSpace.lg),
      children: [
        Text(l10n.onboardingExistingChildren, style: Theme.of(context).textTheme.bodyLarge),
        const SizedBox(height: AppSpace.md),
        if (several) ...[
          Text(l10n.privacyChooseChild, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: AppSpace.sm),
          RadioGroup<String>(
            groupValue: picked?.id,
            onChanged: (id) {
              if (!_busy) setState(() => _pickedChildId = id);
            },
            child: Column(
              children: [
                for (final child in children)
                  Card(
                    clipBehavior: Clip.antiAlias,
                    child: RadioListTile<String>(
                      key: ValueKey('onboardingExistingChild-${child.id}'),
                      value: child.id,
                      secondary: CircleAvatar(child: Text(child.initials)),
                      title: Text(child.displayName),
                      subtitle: Text(childBornText(context, child)),
                    ),
                  ),
              ],
            ),
          ),
        ] else
          Card(
            child: ListTile(
              leading: CircleAvatar(child: Text(children.first.initials)),
              title: Text(children.first.displayName),
              subtitle: Text(childBornText(context, children.first)),
            ),
          ),
        const SizedBox(height: AppSpace.lg),
        FilledButton.icon(
          key: const ValueKey('onboardingExistingContinue'),
          onPressed: picked == null || _busy ? null : () => _continueWithExisting(picked.id),
          icon: const Icon(Icons.arrow_forward),
          label: Text(l10n.continueLabel),
        ),
        const SetupWayHome(),
      ],
    );
  }

  Widget _buildForm(BuildContext context, AppLocalizations l10n) {
    final tokens = context.tokens;
    return ListView(
      padding: const EdgeInsets.all(AppSpace.lg),
      children: [
        Text(
          l10n.onboardingChildIntro,
          key: const ValueKey('onboardingChildIntro'),
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: AppSpace.lg),
        TextField(
          key: const ValueKey('onboardingChildName'),
          controller: _name,
          textInputAction: TextInputAction.next,
          decoration: InputDecoration(
            labelText: l10n.childNameLabel,
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: AppSpace.md),
        BirthDateField(
          key: const ValueKey('onboardingBirthDate'),
          value: _birthDate,
          enabled: !_busy,
          errorText: _birthDateError,
          onChanged: (date) => setState(() {
            _birthDate = date;
            _birthDateError = null;
          }),
        ),
        const SizedBox(height: AppSpace.xl),
        Text(l10n.parentalConsent, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: AppSpace.xs),
        // TODO(#159): legal consent wording needs a product/legal decision
        // before it can be translated; it stays English, as on the dashboard.
        Text(l10n.consentNotice, style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: AppSpace.md),
        // F2 (#1305, Ahmed's review): the wizard attests like P-04 — guardian checkbox only, and no
        // method picker that could name a check that never ran (#1291).
        StatementBox(
          boxKey: _consentTileKey,
          focusNode: _consentFocus,
          value: _affirmed,
          onChanged: _busy
              ? null
              : (value) => setState(() {
                    _affirmed = value;
                    if (_affirmed) _consentError = null;
                  }),
          text: l10n.p04GuardianConfirm,
        ),
        if (_consentError != null)
          Semantics(
            liveRegion: true,
            child: Padding(
              padding: const EdgeInsets.only(bottom: AppSpace.sm),
              child: Text(
                _consentError!,
                key: const ValueKey('onboardingConsentError'),
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: tokens.danger),
              ),
            ),
          ),
        ChildAgreementCheck(
          key: _childAgreedTileKey,
          focusNode: _childAgreedFocus,
          agreed: _childAgreed,
          errorText: _childAgreedError,
          onChanged: _busy
              ? null
              : (value) => setState(() {
                    _childAgreed = value;
                    if (value) _childAgreedError = null;
                  }),
        ),
        const SizedBox(height: AppSpace.md),
        FieldQuestion(
          text: l10n.jurisdictionLabel,
          child: DropdownButtonFormField<String>(
          key: const ValueKey('onboardingJurisdiction'),
          initialValue: _jurisdiction,
          isExpanded: true,
          isDense: false,
          decoration: const InputDecoration(border: OutlineInputBorder()),
          items: [
            DropdownMenuItem(value: 'US', child: Text(l10n.regionUS)),
            DropdownMenuItem(value: 'EU', child: Text(l10n.regionEU)),
            DropdownMenuItem(value: 'UK', child: Text(l10n.regionUK)),
            DropdownMenuItem(value: 'OTHER', child: Text(l10n.regionOther)),
          ],
          onChanged: _busy ? null : (v) => setState(() => _jurisdiction = v ?? 'US'),
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: AppSpace.md),
          Text(
            _error!,
            key: const ValueKey('onboardingChildError'),
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: tokens.danger),
          ),
        ],
        const SizedBox(height: AppSpace.lg),
        FilledButton(
          key: const ValueKey('onboardingAddChild'),
          // #874 B6 (UI/UX Bureau): at the largest text the wrapped label ran into the rounded edge. The
          // #862 pattern — a full-width button with a 52 px floor and a centred label — gives it the room.
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          onPressed: _busy ? null : _createChild,
          child: _busy
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : Text(l10n.onboardingAddChildContinue, textAlign: TextAlign.center),
        ),
        const SizedBox(height: AppSpace.md),
        Text(
          l10n.onboardingChildPrivacy,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: tokens.onSurfaceVariant),
        ),
      ],
    );
  }
}

class _LoadFailed extends StatelessWidget {
  const _LoadFailed({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_off, size: 40, color: context.tokens.danger),
            const SizedBox(height: AppSpace.md),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: AppSpace.md),
            FilledButton.tonal(onPressed: onRetry, child: Text(context.l10n.tryAgain)),
          ],
        ),
      ),
    );
  }
}
