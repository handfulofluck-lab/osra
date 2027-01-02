import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FilteringTextInputFormatter, MaxLengthEnforcement;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/digits.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/mfa_provider.dart';
import '../../providers/onboarding_provider.dart';
import '../../providers/server_provider.dart';
import '../../theme/app_tokens.dart';
import '../onboarding/onboarding_messages.dart';
import 'auth_messages.dart';
import 'create_account_screen.dart';
import 'forgot_password_screen.dart';
import 'mfa_recovery_screen.dart';
import '../../api/phone_mfa_api.dart';
import '../../widgets/fitting_text.dart';
import '../settings/phone_mfa_messages.dart';
import '../settings/phone_verify_screen.dart' show kCodeFieldErrors, phoneEnding;

/// Sign-in screen with an expandable registration form. Navigation after a
/// successful login/register is handled by the router's auth redirect.
///
/// [onboarding] is the first-run wizard's account step: it adds a back route
/// to Welcome and names the causes a non-engineer can fix (wrong password,
/// unreachable server) instead of showing the API's raw code.
/// #1259: exactly six Western digits, after `normalizeDigits`.
final RegExp _sixDigits = RegExp(r'^[0-9]{6}$');

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key, this.onboarding = false, this.debug, this.builtIn});

  final bool onboarding;

  /// Test seam: overrides [kDebugMode] for the server-field visibility check. Production leaves it null.
  final bool? debug;

  /// Test seam: overrides [kDefaultServerUrl] for the server-field lock/visibility check. Production
  /// leaves it null. [_LoginScreenState._saveServer] does not read it: the effective server is never
  /// driven by the widget.
  final String? builtIn;

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _server = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _code = TextEditingController();
  final _smsCode = TextEditingController();
  final _codeFocus = FocusNode();

  /// #1259: the server asked for the authenticator code, so the form is swapped for the code step.
  /// The email and password stay in their controllers (memory only) and are resent with the code.
  bool _mfaStep = false;

  /// #1259: the last code sent was not accepted; shown as the code field's own error.
  bool _mfaCodeWrong = false;

  /// osra-security#168: a short or overlong texted code, shown as the field's own error and never sent.
  bool _smsCodeWrong = false;
  bool _obscured = true;
  bool _serverTouched = false;
  String? _serverError;

  @override
  void initState() {
    super.initState();
    _server.text = ref.read(serverUrlProvider);
  }

  @override
  void dispose() {
    _server.dispose();
    _email.dispose();
    _password.dispose();
    _code.dispose();
    _smsCode.dispose();
    _codeFocus.dispose();
    super.dispose();
  }

  /// Validates and persists the server URL; null → inline error, abort submit.
  Future<String?> _saveServer() async {
    // osra-security#8 F3: a build with the server built in uses it; the field is locked and never read.
    final builtIn = builtInServerUrl();
    if (builtIn != null) return builtIn;
    final url = normalizeServerUrl(_server.text);
    setState(() => _serverError = url == null ? context.l10n.invalidServer : null);
    if (url == null) return null;
    try {
      await ref.read(serverUrlProvider.notifier).setServerUrl(url);
    } catch (_) {
      if (!mounted) return null;
      setState(() => _serverError = context.l10n.saveFailedServer);
      return null;
    }
    return url;
  }

  /// What the parent reads for [AuthState.error]: localized sentences on both
  /// the onboarding wizard and plain sign-in, never raw server codes or exceptions.
  String? _authErrorText(AppLocalizations l10n, String? raw, {String channel = 'whatsapp'}) {
    if (raw == null) return null;
    if (raw.startsWith(kValidationFailedPrefix)) return authFieldError(l10n, raw);
    // #1305 item 13 / #1645: phone-code sign-in failures carry the API code; each maps to one plain sentence.
    if (raw.startsWith('sms:')) {
      return phoneMfaErrorText(l10n, raw.substring(4), atLogin: true, channel: channel);
    }
    if (raw == 'email_taken') return l10n.registerEmailTaken;
    return onboardingAuthError(l10n, raw);
  }

  Future<void> _submit(Future<void> Function() action) async {
    // #1173: mark onboarding in progress before auth flips to authenticated so
    // P-01 Welcome -> /sign-in never fires (and aborts/burns) the notification
    // permission prompt before the parent finishes first-run setup.
    if (widget.onboarding) {
      final onboarding = ref.read(onboardingProvider);
      if (!onboarding.complete && !onboarding.inProgress) {
        await ref.read(onboardingProvider.notifier).begin();
      }
    }
    await action();
    if (mounted && ref.read(authProvider).isAuthenticated) {
      if (widget.onboarding) {
        // Save the next step before navigating so a kill here resumes at the
        // child step rather than replaying sign-in.
        ref.read(onboardingProvider.notifier).signedIn();
      }
      ref.read(loginNoticeProvider.notifier).state = null;
      context.go('/');
    }
  }

  bool _titleFitsInAppBar(BuildContext context, String title, {required bool canGoBack}) {
    final availableWidth = (MediaQuery.sizeOf(context).width - (canGoBack ? 72 : 32) - 16)
        .clamp(0.0, double.infinity);
    final painter = TextPainter(
      text: TextSpan(
        text: title,
        style: Theme.of(context).appBarTheme.titleTextStyle ?? Theme.of(context).textTheme.titleLarge,
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 2,
    )..layout(maxWidth: availableWidth);
    return !painter.didExceedMaxLines;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final auth = ref.watch(authProvider);
    final serverUrl = ref.watch(serverUrlProvider);
    final notice = ref.watch(loginNoticeProvider);
    final showMfaNotice = notice == kLoginNoticeMfaSessionEnded;
    final showSecurityNotice = notice == kLoginNoticeSecurityChanged;
    final l10n = context.l10n;
    final onboarding = ref.watch(onboardingProvider);
    final canGoBack = widget.onboarding &&
        (onboarding.step == OnboardingStep.signIn || onboarding.step == OnboardingStep.welcome);
    final titleInAppBar = widget.onboarding &&
        _titleFitsInAppBar(context, l10n.onboardingSignInTitle, canGoBack: canGoBack);
    final backButton = canGoBack
        ? BackButton(onPressed: () {
            ref.read(onboardingProvider.notifier).backToWelcome();
            context.go('/welcome');
          })
        : null;
    // Keep the field in sync with the persisted URL until the user edits it.
    if (!_serverTouched && _server.text != serverUrl) {
      _server.text = serverUrl;
    }
    final errorText = _authErrorText(l10n, auth.error, channel: auth.smsChallenge?.channel ?? 'sms');
    final builtIn = widget.builtIn ?? kDefaultServerUrl;
    final locked = isServerLocked(builtIn);
    final showServer = showServerField(debug: widget.debug ?? kDebugMode, builtIn: builtIn);
    return Scaffold(
      appBar: widget.onboarding
          ? (titleInAppBar && isLargeText(context)
              ? fittingAppBar(context, title: l10n.onboardingSignInTitle, leading: backButton)
              : titleInAppBar
              ? AppBar(
                  toolbarHeight: MediaQuery.textScalerOf(context).scale(kToolbarHeight + AppSpace.sm),
                  title: Text(
                    l10n.onboardingSignInTitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  leading: backButton,
                )
              : AppBar(leading: backButton))
          : null,
      body: auth.smsChallenge != null
          ? _smsStep(context, auth.smsChallenge!, errorText, auth.loading)
          : _mfaStep
              ? _mfaCodeStep(context, errorText, auth.loading)
              : Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpace.xl),
          child: ConstrainedBox(
            // 420 px is the form's reading width, not a gap on the scale.
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Icon(Icons.shield_outlined, size: 72),
                const SizedBox(height: AppSpace.sm),
                Text(l10n.appName, textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineMedium),
                const SizedBox(height: AppSpace.xs),
                Text(l10n.appTagline,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: tokens.onSurfaceVariant)),
                if (widget.onboarding) ...[
                  if (!titleInAppBar) ...[
                    const SizedBox(height: AppSpace.md),
                    Semantics(
                      header: true,
                      child: Text(
                        l10n.onboardingSignInTitle,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                  ],
                  const SizedBox(height: AppSpace.sm),
                  Text(
                    l10n.onboardingSignInBody,
                    key: const ValueKey('onboardingSignInBody'),
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ],
                if (showServerCaption(serverUrl)) ...[
                  Text(l10n.serverShown(serverUrl),
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: tokens.onSurfaceVariant)),
                  const SizedBox(height: AppSpace.xl),
                ] else
                  const SizedBox(height: AppSpace.xl),
                if (showServer) ...[
                  TextField(
                    key: const ValueKey('loginServerField'),
                    controller: _server,
                    // osra-security#8 F3: hidden in locked (store) builds; debug keeps it visible and locked.
                    readOnly: locked,
                    enabled: !locked,
                    keyboardType: TextInputType.url,
                    autofillHints: const [AutofillHints.url],
                    onChanged: (_) => _serverTouched = true,
                    decoration: InputDecoration(
                      labelText: l10n.serverLabel,
                      hintText: l10n.serverHint,
                      errorText: _serverError,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
                    ),
                  ),
                  const SizedBox(height: AppSpace.md),
                ],
                if (showSecurityNotice) ...[
                  Text(
                    l10n.securitySignedOutNotice,
                    key: const ValueKey('loginSecurityNotice'),
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: tokens.onSurfaceVariant),
                  ),
                  const SizedBox(height: AppSpace.md),
                ],
                if (showMfaNotice) ...[
                  Text(
                    l10n.mfaSessionNotice,
                    key: const ValueKey('loginMfaNotice'),
                    textAlign: TextAlign.center,
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: tokens.onSurfaceVariant),
                  ),
                  const SizedBox(height: AppSpace.md),
                ],
                FittingLabel(
                  label: l10n.emailLabel,
                  form: [(l10n.passwordLabel, 1)],
                  builder: (context, label) => TextField(
                    controller: _email,
                    keyboardType: TextInputType.emailAddress,
                    autofillHints: const [AutofillHints.email],
                    decoration: InputDecoration(
                      labelText: label,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
                    ),
                  ),
                ),
                const SizedBox(height: AppSpace.md),
                FittingLabel(
                  label: l10n.passwordLabel,
                  iconsInField: 1,
                  form: [(l10n.emailLabel, 0)],
                  builder: (context, label) => TextField(
                    controller: _password,
                    obscureText: _obscured,
                    autofillHints: const [AutofillHints.password],
                    decoration: InputDecoration(
                      labelText: label,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
                      suffixIcon: IconButton(
                        key: const ValueKey('togglePassword'),
                        tooltip: _obscured ? l10n.showPassword : l10n.hidePassword,
                        icon: Icon(_obscured ? Icons.visibility : Icons.visibility_off),
                        onPressed: () => setState(() => _obscured = !_obscured),
                      ),
                    ),
                  ),
                ),
                // #1259: no authenticator field here. The code is asked for on its own step, and only when
                // the server answers `mfa_required`.
                if (errorText != null) ...[
                  const SizedBox(height: AppSpace.md),
                  Semantics(
                    liveRegion: true,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Icon(
                            Icons.error_outline,
                            key: const ValueKey('loginErrorIcon'),
                            size: 18,
                            color: tokens.danger,
                          ),
                        ),
                        const SizedBox(width: AppSpace.xs),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                errorText,
                                key: const ValueKey('loginError'),
                                style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: tokens.danger),
                              ),
                              if (showServer && auth.error == 'network_error') ...[
                                const SizedBox(height: AppSpace.xs),
                                Text(
                                  l10n.errorCheckServerAddress,
                                  key: const ValueKey('loginServerHintError'),
                                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: tokens.danger),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: AppSpace.lg),
                FilledButton.icon(
                  onPressed: auth.loading
                      ? null
                      : () async {
                          if (await _saveServer() == null) return;
                          await _submit(() => ref.read(authProvider.notifier).login(_email.text.trim(), _password.text));
                          if (!mounted) return;
                          // #1259: the password was right and two-step verification is on.
                          if (ref.read(authProvider).error == kAuthMfaRequired) {
                            ref.read(authProvider.notifier).clearError();
                            _code.clear();
                            setState(() {
                              _mfaStep = true;
                              _mfaCodeWrong = false;
                            });
                          }
                        },
                  icon: auth.loading ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.login),
                  label: Text(l10n.signIn),
                ),
                const SizedBox(height: AppSpace.xs),
                // #1443: a parent without a password they know (or who forgot it) is never stranded here.
                TextButton(
                  key: const ValueKey('forgotPassword'),
                  onPressed: () async {
                    // Same rule as Create account: the request must go to the chosen server.
                    if (await _saveServer() == null) return;
                    if (!context.mounted) return;
                    await Navigator.of(context).push<void>(MaterialPageRoute(
                      builder: (_) => ForgotPasswordScreen(initialEmail: _email.text.trim()),
                    ));
                  },
                  child: Text(l10n.forgotPasswordLink),
                ),
                TextButton(
                  key: const ValueKey('lostAuthenticator'),
                  onPressed: () => Navigator.of(context).push<void>(MaterialPageRoute(
                    builder: (_) => const MfaRecoveryScreen(),
                  )),
                  child: Text(l10n.mfaRecoveryLink),
                ),
                const SizedBox(height: AppSpace.sm),
                TextButton(
                  key: const ValueKey('openCreateAccount'),
                  // ADR-0043 D6 (UI/UX Bureau): sign-up is its own page, opened from one line here,
                  // not an expansion tile that also holds someone else's sign-in error.
                  onPressed: () async {
                    // The server is applied before the page opens, exactly as Sign in does: the page's
                    // consent read must not go to an empty base URL on an unlocked build.
                    if (await _saveServer() == null) return;
                    if (!context.mounted) return;
                    await Navigator.of(context).push<void>(MaterialPageRoute(
                      builder: (_) => CreateAccountScreen(onboarding: widget.onboarding),
                    ));
                  },
                  child: Text(l10n.createAccount),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// #1259 (UI/UX Bureau): the authenticator-code step. It replaces the form on the same route when the
  /// server answers the password with `mfa_required`; the email and password are resent with the code.
  Future<void> _verifyMfaCode() async {
    final code = normalizeDigits(_code.text.trim());
    // Codex (#1670 claim 4): six digits, not six characters. The field filters what is typed or pasted,
    // and this guard holds whatever reaches the controller.
    if (ref.read(authProvider).loading) return;
    // osra-security#168: the field no longer truncates a long paste, so this guard sees the real length.
    // A short or overlong code is never sent; the field shows the existing wrong-code line instead.
    if (!_sixDigits.hasMatch(code)) {
      setState(() => _mfaCodeWrong = true);
      return;
    }
    await _submit(() => ref.read(authProvider.notifier).login(_email.text.trim(), _password.text, code));
    if (!mounted) return;
    final error = ref.read(authProvider).error;
    // The server answers a wrong or expired code with `mfa_required` again (or `invalid_code`).
    if (error == kAuthMfaRequired || error == 'Invalid authentication code') {
      ref.read(authProvider.notifier).clearError();
      _code.clear();
      setState(() => _mfaCodeWrong = true);
      _codeFocus.requestFocus();
    }
  }

  /// "Use a different account": the code and the in-memory password go, the email stays.
  void _leaveMfaStep() {
    _code.clear();
    _password.clear();
    ref.read(authProvider.notifier).clearError();
    setState(() {
      _mfaStep = false;
      _mfaCodeWrong = false;
    });
  }

  Widget _mfaCodeStep(BuildContext context, String? errorText, bool loading) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpace.xl),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            key: const ValueKey('mfaLoginStep'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Icon(Icons.verified_user_outlined, size: 56),
              const SizedBox(height: AppSpace.md),
              Semantics(
                header: true,
                child: Text(
                  l10n.mfaLoginStepTitle,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleLarge,
                ),
              ),
              const SizedBox(height: AppSpace.sm),
              Text(
                l10n.mfaLoginStepBody,
                key: const ValueKey('mfaLoginBody'),
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium,
              ),
              // At large text the field's name on its frame would touch the sentence above.
              SizedBox(height: isLargeText(context) ? AppSpace.xl : AppSpace.lg),
              TextField(
                key: const ValueKey('mfaLoginCode'),
                controller: _code,
                focusNode: _codeFocus,
                autofocus: true,
                keyboardType: TextInputType.number,
                // A numeric keyboard does not restrict paste; Western, Arabic-Indic and Persian digits pass.
                inputFormatters: [FilteringTextInputFormatter.allow(anyDigitPattern)],
                autofillHints: const [AutofillHints.oneTimeCode],
                maxLength: 6,
                // osra-security#168: keep the cap for the counter, but let the exact-length checks see a
                // longer paste rather than silently trimming it to six digits and submitting that.
                maxLengthEnforcement: MaxLengthEnforcement.none,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(
                  labelText: l10n.mfaCodeFieldLabel,
                  counterText: '',
                  errorText: _mfaCodeWrong ? l10n.mfaLoginCodeWrong : null,
                  // UI/UX Bureau (#1670): at 320 px and 200% text the line must wrap, never end in "…".
                  errorMaxLines: 5,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
                ),
                onChanged: (value) {
                  if (_mfaCodeWrong) setState(() => _mfaCodeWrong = false);
                  // The sixth digit submits; the button below does the same.
                  if (_sixDigits.hasMatch(normalizeDigits(value.trim()))) _verifyMfaCode();
                },
                onSubmitted: loading ? null : (_) => _verifyMfaCode(),
              ),
              if (errorText != null) ...[
                const SizedBox(height: AppSpace.sm),
                Semantics(
                  liveRegion: true,
                  child: Text(errorText,
                      key: const ValueKey('loginError'),
                      style: theme.textTheme.bodyMedium?.copyWith(color: context.tokens.danger)),
                ),
              ],
              const SizedBox(height: AppSpace.md),
              FilledButton.icon(
                key: const ValueKey('mfaLoginVerify'),
                onPressed: loading ? null : _verifyMfaCode,
                icon: loading
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.login),
                label: Text(l10n.mfaLoginVerify),
              ),
              const SizedBox(height: AppSpace.xs),
              TextButton(
                key: const ValueKey('lostAuthenticator'),
                onPressed: () => Navigator.of(context).push<void>(MaterialPageRoute(
                  builder: (_) => const MfaRecoveryScreen(),
                )),
                child: Text(l10n.mfaRecoveryLink, textAlign: TextAlign.center),
              ),
              TextButton(
                key: const ValueKey('mfaLoginBack'),
                onPressed: loading ? null : _leaveMfaStep,
                child: Text(l10n.mfaLoginBack, textAlign: TextAlign.center),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// #1305 item 13 / ADR-0052: the texted-code step of an SMS sign-in. The password was right; the server
  /// sent a 6-digit code to the verified phone and answered with its masked ending.
  Widget _smsStep(BuildContext context, PhoneChallenge challenge, String? errorText, bool loading) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    // A wrong, expired or locked code is the code field's own error (UI/UX Bureau 7259617761 item 3).
    final raw = ref.read(authProvider).error;
    final onField = raw != null && raw.startsWith('sms:') && kCodeFieldErrors.contains(raw.substring(4));
    Future<void> verify() async {
      final code = normalizeDigits(_smsCode.text.trim());
      if (ref.read(authProvider).loading) return;
      // osra-security#168: a short or overlong code is never sent; the field says so.
      if (!_sixDigits.hasMatch(code)) {
        setState(() => _smsCodeWrong = true);
        return;
      }
      if (_smsCodeWrong) setState(() => _smsCodeWrong = false);
      await _submit(() => ref.read(authProvider.notifier).verifySmsLogin(code));
    }
    final isWhatsApp = challenge.isWhatsApp;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpace.xl),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            key: const ValueKey('smsLoginStep'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Icon(isWhatsApp ? Icons.chat_outlined : Icons.sms_outlined, size: 56),
              const SizedBox(height: AppSpace.md),
              Semantics(
                header: true,
                child: Text(
                  isWhatsApp ? l10n.whatsappLoginTitle : l10n.smsLoginTitle,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleLarge,
                ),
              ),
              const SizedBox(height: AppSpace.sm),
              Text(
                isWhatsApp
                    ? l10n.whatsappLoginBody(phoneEnding(challenge.maskedPhone))
                    : l10n.smsLoginBody(phoneEnding(challenge.maskedPhone)),
                key: const ValueKey('smsLoginBody'),
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: AppSpace.lg),
              TextField(
                key: const ValueKey('smsLoginCode'),
                controller: _smsCode,
                keyboardType: TextInputType.number,
                autofillHints: const [AutofillHints.oneTimeCode],
                maxLength: 6,
                // osra-security#168: keep the cap for the counter, but let the exact-length checks see a
                // longer paste rather than silently trimming it to six digits and submitting that.
                maxLengthEnforcement: MaxLengthEnforcement.none,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(
                  labelText: l10n.phoneCodeLabel,
                  counterText: '',
                  errorText: onField
                      ? errorText
                      : _smsCodeWrong
                          ? phoneMfaErrorText(l10n, 'invalid_code', atLogin: true, channel: challenge.channel)
                          : null,
                  errorMaxLines: 3,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
                ),
                onChanged: (_) {
                  if (_smsCodeWrong) setState(() => _smsCodeWrong = false);
                },
                onSubmitted: loading ? null : (_) => verify(),
              ),
              if (errorText != null && !onField) ...[
                const SizedBox(height: AppSpace.sm),
                Text(errorText,
                    key: const ValueKey('loginError'),
                    style: theme.textTheme.bodyMedium?.copyWith(color: context.tokens.danger)),
              ],
              const SizedBox(height: AppSpace.md),
              FilledButton.icon(
                key: const ValueKey('smsLoginVerify'),
                onPressed: loading ? null : verify,
                icon: loading
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.login),
                label: Text(l10n.smsLoginVerify),
              ),
              const SizedBox(height: AppSpace.xs),
              TextButton(
                key: const ValueKey('smsLoginRecovery'),
                onPressed: () => Navigator.of(context).push<void>(MaterialPageRoute(
                  builder: (_) => const MfaRecoveryScreen(),
                )),
                child: Text(l10n.smsLoginCantGetCode, textAlign: TextAlign.center),
              ),
              TextButton(
                key: const ValueKey('smsLoginStartOver'),
                onPressed: () {
                  _smsCode.clear();
                  if (_smsCodeWrong) setState(() => _smsCodeWrong = false);
                  ref.read(authProvider.notifier).cancelSmsLogin();
                },
                child: Text(l10n.smsLoginStartOver),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
