import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart' show LaunchMode, launchUrl;

import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/mfa_provider.dart';
import '../../providers/onboarding_provider.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/fitting_text.dart';
import 'auth_messages.dart';
import 'consent_copy.dart';
import 'free_trial_card.dart';

/// ADR-0043 D6, part B: the sign-up page with its one required consent choice.
///
/// The page exists on its own because a parent should see what they agree to on a page made for it, not
/// inside a fold that also holds someone else's sign-in error (UI/UX Bureau). The consent sentence and its
/// links come from `GET /v1/consent-copy`; this file carries no legal text. The two links are buttons under
/// the row, so a tap meant for a link can never tick the box.
class CreateAccountScreen extends ConsumerStatefulWidget {
  const CreateAccountScreen({super.key, this.onboarding = false});

  /// Opened from the first-run wizard's account step: after a successful register the wizard advances to
  /// its child step, exactly as LoginScreen does for sign-in.
  final bool onboarding;

  @override
  ConsumerState<CreateAccountScreen> createState() => _CreateAccountScreenState();
}

class _CreateAccountScreenState extends ConsumerState<CreateAccountScreen> {
  final _familyName = TextEditingController();
  final _displayName = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _consentTileKey = GlobalKey();
  final _consentFocus = FocusNode();

  /// Where IME `Next` lands from the password field. Without it the next focusable is the eye button
  /// inside the password field's own suffix, which is not a place a parent expects the cursor to go (#862
  /// Antigravity). The button keeps its tap target and its screen-reader label.
  final _familyNameFocus = FocusNode();

  String _region = 'US';
  bool _accepted = false;

  /// F1 (#1305): the separate, unticked AI-training opt-in. Not required, and only rendered when the
  /// server serves the box and the build was compiled with the flag on.
  bool _consentMissing = false;
  bool _submitting = false;
  bool _obscured = true;
  String? _formError;

  @override
  void initState() {
    super.initState();
    // R-ID-1: a failed sign-in on the previous screen must not render here before this form has asked.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(authProvider.notifier).clearError();
    });
  }

  @override
  void dispose() {
    _consentFocus.dispose();
    _familyNameFocus.dispose();
    _familyName.dispose();
    _displayName.dispose();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _openLink(String url) async {
    final uri = Uri.tryParse(url);
    // Only https: a response cannot steer the app into intent:, file: or cleartext.
    if (uri == null || uri.scheme != 'https' || !uri.hasAuthority) return;
    await launchUrl(uri, mode: LaunchMode.inAppBrowserView);
  }

  Future<void> _submit(ConsentCopy copy) async {
    // The keyboard's Done reaches this method directly, past the button's own guard, so the guard lives
    // here too: a second submit while one is in flight would register twice (#862 Antigravity).
    if (_submitting || ref.read(authProvider).loading) return;
    final l10n = context.l10n;
    final problem = registerFormProblem(
      l10n,
      email: _email.text.trim(),
      password: _password.text,
      displayName: _displayName.text.trim(),
      familyName: _familyName.text.trim(),
    );
    setState(() {
      _formError = problem;
      _consentMissing = !_accepted;
    });
    if (problem != null) return;
    if (_consentMissing) {
      // The error is a line under the box and focus lands on the box: no dialog, no snackbar. The node is
      // owned by this state and attached to the tile, so the focus actually moves (WCAG 3.3.1).
      _consentFocus.requestFocus();
      final tile = _consentTileKey.currentContext;
      if (tile != null) Scrollable.ensureVisible(tile);
      return;
    }
    setState(() => _submitting = true);
    // #1173: mark onboarding in progress before registration authenticates so
    // P-01 Welcome -> /create-account never fires the notification permission
    // prompt before email verification and family setup finish.
    if (widget.onboarding) {
      final onboarding = ref.read(onboardingProvider);
      if (!onboarding.complete && !onboarding.inProgress) {
        await ref.read(onboardingProvider.notifier).begin();
      }
    }
    await ref.read(authProvider.notifier).register(
          email: _email.text.trim(),
          password: _password.text,
          displayName: _displayName.text.trim(),
          familyName: _familyName.text.trim(),
          region: _region,
          // Approval 1 carries its own approved pack version; the legacy row keeps its own.
          consentTextVersion: (copy.approval1?.textVersion.isNotEmpty ?? false)
              ? copy.approval1!.textVersion
              : copy.textVersion,
          // Approval 1 records the locale of the copy that was actually served, not the phone's UI
          // locale, so the ledger cannot claim a wording the parent never saw (Codex on #1390).
          consentLocale: (copy.approval1?.locale.isNotEmpty ?? false)
              ? copy.approval1!.locale
              : Localizations.localeOf(context).languageCode,
        );
    if (!mounted) return;
    final error = ref.read(authProvider).error;
    if (error == 'consent_text_outdated') {
      // The wording changed under us. Untick, drop the cached copy and ask again against the new version;
      // the server's code is never shown (R-ID-1).
      ref.read(authProvider.notifier).clearError();
      ref.invalidate(consentCopyProvider(Localizations.localeOf(context).languageCode));
      setState(() {
        _submitting = false;
        _accepted = false;
        _consentMissing = true;
      });
      return;
    }
    if (ref.read(authProvider).isAuthenticated) {
      if (widget.onboarding) ref.read(onboardingProvider.notifier).signedIn();
      ref.read(loginNoticeProvider.notifier).state = null;
    }
    setState(() => _submitting = false);
  }

  /// UI/UX item 2 on #846: a 48 dp target, brand primary, underlined — a link a parent can see is a link.
  static ButtonStyle consentLinkStyle(BuildContext context) {
    final tokens = context.tokens;
    final label = Theme.of(context).textTheme.labelLarge;
    return TextButton.styleFrom(
      minimumSize: const Size(48, 48),
      foregroundColor: tokens.primary,
      // #862 UI/UX addendum: these are buttons. An underline breaks at every word gap in Arabic and
      // reads like underscores at large text, so the link colour carries the affordance instead.
      // The theme's font, as on every other button; a style of its own would drop it.
      textStyle: TextStyle(
        fontFamily: label?.fontFamily,
        fontFamilyFallback: label?.fontFamilyFallback,
        decoration: TextDecoration.none,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final auth = ref.watch(authProvider);
    final locale = Localizations.localeOf(context).languageCode;
    final copy = ref.watch(consentCopyProvider(locale));
    final providerError = authErrorText(l10n, auth.error);
    final shownError = _formError ?? providerError;
    final form = [
      (l10n.yourNameLabel, 0),
      (l10n.emailLabel, 0),
      (l10n.passwordLabel, 1),
      (l10n.familyNameLabel, 0),
      (l10n.regionLabel, 1),
    ];

    return Scaffold(
      appBar: AppBar(title: Text(l10n.createAccount)),
      body: SafeArea(
        child: copy.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, __) => Center(
            child: Padding(
              padding: const EdgeInsets.all(AppSpace.xl),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(l10n.onboardingNoNetwork, textAlign: TextAlign.center),
                  const SizedBox(height: AppSpace.md),
                  TextButton(
                    key: const ValueKey('consentRetry'),
                    onPressed: () => ref.invalidate(consentCopyProvider(locale)),
                    child: Text(l10n.retry),
                  ),
                ],
              ),
            ),
          ),
          data: (data) {
            final approval1 = data.approval1;
            final purpose = data.termsPrivacy;
            // A block that is present but incomplete is an error, not the legacy row: accepting it would
            // record a version the app could not show (Codex on #1390).
            if (data.approval1Invalid) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(AppSpace.xl),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(l10n.onboardingNoNetwork, textAlign: TextAlign.center),
                      const SizedBox(height: AppSpace.md),
                      TextButton(
                        key: const ValueKey('approval1Retry'),
                        onPressed: () => ref.invalidate(consentCopyProvider(locale)),
                        child: Text(l10n.retry),
                      ),
                    ],
                  ),
                ),
              );
            }
            // #1371: with an approved Approval 1 pack the screen renders that instead - and only when
            // the server serves the whole block. A copy with neither is not something a parent can
            // accept.
            // F1 (#1305) is withheld, not merely off: the server refuses a saved
            // `ai_improvement` grant at sign-up (`consent_purpose_not_offered`) because no build has
            // shown approved wording yet, so rendering the box would offer a consent that fails
            // account creation. The box and its gate come back with the server half (#1322) and the
            // lawyer-approved text; the pure gate keeps its tests meanwhile.
            if (approval1 == null && purpose == null) {
              // A copy without the required purpose is not something a parent can accept: say so and let
              // them retry, never a permission sentence that means nothing on this screen.
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(AppSpace.xl),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(l10n.onboardingNoNetwork, textAlign: TextAlign.center),
                      const SizedBox(height: AppSpace.md),
                      TextButton(
                        onPressed: () => ref.invalidate(consentCopyProvider(locale)),
                        child: Text(l10n.retry),
                      ),
                    ],
                  ),
                ),
              );
            }
            return SingleChildScrollView(
              // #862 condition 1: at the largest text the scroll has to end below the button, not at it —
              // the Create account button keeps the safe-area inset plus 24 of air under it.
              padding: EdgeInsets.fromLTRB(
                AppSpace.xl,
                AppSpace.lg,
                AppSpace.xl,
                AppSpace.xl + MediaQuery.paddingOf(context).bottom + MediaQuery.viewInsetsOf(context).bottom,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // UI/UX: identity first, then the family — the order a parent expects to type in. The
                  // keyboard walks down with Next and Done submits; autofill names each field for the
                  // phone's password manager.
                  FittingLabel(
                    label: l10n.yourNameLabel,
                    form: form,
                    builder: (context, labelInField) => TextField(
                      controller: _displayName,
                      autofillHints: const [AutofillHints.name],
                      textInputAction: TextInputAction.next,
                      decoration: InputDecoration(
                        labelText: labelInField,
                        // B6 (#862 condition 2): a helper or an error is a sentence, and a sentence is
                        // never cut with an ellipsis at 320 px / 200 % text.
                        helperMaxLines: 3,
                        errorMaxLines: 3,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpace.md),
                  FittingLabel(
                    label: l10n.emailLabel,
                    form: form,
                    builder: (context, labelInField) => TextField(
                      controller: _email,
                      keyboardType: TextInputType.emailAddress,
                      autofillHints: const [AutofillHints.email],
                      textInputAction: TextInputAction.next,
                      decoration: InputDecoration(
                        labelText: labelInField,
                        // B6 (#862 condition 2): a helper or an error is a sentence, and a sentence is
                        // never cut with an ellipsis at 320 px / 200 % text.
                        helperMaxLines: 3,
                        errorMaxLines: 3,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpace.md),
                  FittingLabel(
                    label: l10n.passwordLabel,
                    iconsInField: 1,
                    form: form,
                    builder: (context, labelInField) => TextField(
                      controller: _password,
                      obscureText: _obscured,
                      autofillHints: const [AutofillHints.newPassword],
                      textInputAction: TextInputAction.next,
                      onSubmitted: (_) => _familyNameFocus.requestFocus(),
                      decoration: InputDecoration(
                        labelText: labelInField,
                        // The rule is stated before the error, not only after it (UI/UX item 2).
                        helperText: l10n.passwordMinHint,
                        suffixIcon: IconButton(
                          key: const ValueKey('togglePassword'),
                          tooltip: _obscured ? l10n.showPassword : l10n.hidePassword,
                          icon: Icon(_obscured ? Icons.visibility : Icons.visibility_off),
                          onPressed: () => setState(() => _obscured = !_obscured),
                        ),
                        // B6 (#862 condition 2): a helper or an error is a sentence, and a sentence is
                        // never cut with an ellipsis at 320 px / 200 % text.
                        helperMaxLines: 3,
                        errorMaxLines: 3,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpace.md),
                  FittingLabel(
                    label: l10n.familyNameLabel,
                    form: form,
                    builder: (context, labelInField) => TextField(
                      controller: _familyName,
                      focusNode: _familyNameFocus,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => _submit(data),
                      decoration: InputDecoration(
                        labelText: labelInField,
                        // Co-parents see this name, so the field says so (UI/UX recommendation).
                        helperText: l10n.familyNameHelper,
                        // B6 (#862 condition 2): a helper or an error is a sentence, and a sentence is
                        // never cut with an ellipsis at 320 px / 200 % text.
                        helperMaxLines: 3,
                        errorMaxLines: 3,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpace.md),
                  FittingLabel(
                    label: l10n.regionLabel,
                    iconsInField: 1,
                    form: form,
                    builder: (context, labelInField) => FittingDropdown<String>(
                      label: labelInField,
                      value: _region,
                      items: [
                        DropdownMenuItem(value: 'US', child: Text(l10n.regionUS)),
                        DropdownMenuItem(value: 'EU', child: Text(l10n.regionEU)),
                        DropdownMenuItem(value: 'UK', child: Text(l10n.regionUK)),
                        DropdownMenuItem(value: 'OTHER', child: Text(l10n.regionOther)),
                      ],
                      onChanged: (v) => setState(() => _region = v ?? 'US'),
                    ),
                  ),
                  const SizedBox(height: AppSpace.lg),
                  if (data.freeTrialDays > 0) ...[
                    FreeTrialCard(days: data.freeTrialDays),
                    const SizedBox(height: AppSpace.lg),
                  ],
                  if (approval1 != null) ...[
                    // #1371 Approval 1 (Schedule 3.3): every string below is the server's, rendered
                    // verbatim. The app carries no legal copy, and a document the notice does not name
                    // gets no button rather than an invented label.
                    Text(
                      approval1.title,
                      key: const ValueKey('approval1Title'),
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: AppSpace.sm),
                    Text(
                      approval1.plainNotice,
                      key: const ValueKey('approval1Notice'),
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                    const SizedBox(height: AppSpace.sm),
                    // Claude's order on #1371: notice, then the unticked box, then the links and the
                    // billing addendum. The box comes before the links so a parent reads the acceptance
                    // before tapping a document.
                    CheckboxListTile(
                      key: _consentTileKey,
                      focusNode: _consentFocus,
                      value: _accepted,
                      controlAffinity: ListTileControlAffinity.leading,
                      contentPadding: EdgeInsets.zero,
                      // With large text the sentence takes many lines; the box belongs beside the first.
                      titleAlignment: isLargeText(context) ? ListTileTitleAlignment.top : null,
                      onChanged: (v) => setState(() {
                        _accepted = v ?? false;
                        if (_accepted) _consentMissing = false;
                      }),
                      title: Text(
                        approval1.checkboxLabel,
                        key: const ValueKey('approval1CheckboxLabel'),
                      ),
                    ),
                    Wrap(
                      spacing: AppSpace.md,
                      children: [
                        for (final entry in approval1.documents.entries)
                          if (approval1.labelFor(entry.key) case final label?)
                            TextButton(
                              key: ValueKey('approval1Link-${entry.key}'),
                              style: consentLinkStyle(context),
                              onPressed: () => _openLink(entry.value.href),
                              child: Text(label),
                            ),
                      ],
                    ),
                    if (approval1.billingAddendum case final addendum?) ...[
                      Text(
                        addendum,
                        key: const ValueKey('approval1BillingAddendum'),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: AppSpace.sm),
                    ],
                  ] else ...[
                    CheckboxListTile(
                      key: _consentTileKey,
                      focusNode: _consentFocus,
                      value: _accepted,
                      controlAffinity: ListTileControlAffinity.leading,
                      contentPadding: EdgeInsets.zero,
                      // With large text the sentence takes many lines; the box belongs beside the first.
                      titleAlignment: isLargeText(context) ? ListTileTitleAlignment.top : null,
                      onChanged: (v) => setState(() {
                        _accepted = v ?? false;
                        if (_accepted) _consentMissing = false;
                      }),
                      title: Text(purpose!.plainText, key: const ValueKey('consentTermsText')),
                    ),
                    // The links sit under the row, not inside it: a tap meant for a link must never tick
                    // the box (UI/UX Bureau). Their words come from the copy's own markdown, so no legal
                    // or Arabic string is authored here.
                    Wrap(
                      spacing: AppSpace.md,
                      children: [
                        if (purpose.termsLabel.isNotEmpty)
                          TextButton(
                            key: const ValueKey('consentTermsLink'),
                            style: consentLinkStyle(context),
                            onPressed: () => _openLink(purpose.termsUrl),
                            child: Text(purpose.termsLabel),
                          ),
                        if (purpose.privacyLabel.isNotEmpty)
                          TextButton(
                            key: const ValueKey('consentPrivacyLink'),
                            style: consentLinkStyle(context),
                            onPressed: () => _openLink(purpose.privacyUrl),
                            child: Text(purpose.privacyLabel),
                          ),
                      ],
                    ),
                  ],
                  if (_consentMissing)
                    Semantics(
                      liveRegion: true,
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: AppSpace.sm),
                        child: Row(
                          children: [
                            Icon(Icons.error_outline, size: 18, color: tokens.danger),
                            const SizedBox(width: AppSpace.sm),
                            Expanded(
                              child: Text(
                                l10n.consentRequired,
                                key: const ValueKey('consentError'),
                                style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: tokens.danger),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (shownError != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: AppSpace.sm),
                      child: Text(
                        shownError,
                        key: const ValueKey('registerError'),
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: tokens.danger),
                      ),
                    ),
                  const SizedBox(height: AppSpace.md),
                  // #862 UI/UX addendum: a fixed 52 cut the label inside the button at AX5 ("Create", and
                  // the Arabic cut at the bottom). The height is a minimum, so the button grows to two
                  // lines instead; the label is centred and never truncated.
                  ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 52),
                    child: FilledButton(
                      key: const ValueKey('createAccountButton'),
                      // Approval 1: the acceptance action stays inactive until the box is ticked (its
                      // label is the server's acceptLabel). The legacy row keeps the older rule - the
                      // box's error is the answer, not a disabled button.
                      onPressed: auth.loading || _submitting || (approval1 != null && !_accepted)
                          ? null
                          : () => _submit(data),
                      child: Text(
                        (approval1?.acceptLabel.isNotEmpty ?? false)
                            ? approval1!.acceptLabel
                            : l10n.createAccount,
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
