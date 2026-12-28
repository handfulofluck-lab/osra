import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../api/permission_errors.dart';
import '../../core/digits.dart';
import '../../api/models.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/family_provider.dart';
import '../../providers/pairing_session_provider.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/play_protect_update_card.dart';
import 'child_not_available_notice.dart';
import 'pair_p05_screen.dart';
import 'pair_qr_payload.dart';
import 'pairing_completion.dart';

/// Full-screen first-run pairing view: the six-digit code as a scannable QR,
/// the same code in large type for the child app's keyboard, a countdown to the
/// server's `expiresAt`, and a Regenerate action.
///
/// The QR payload is [PairQrPayload]'s documented `osra://` format; the child
/// app scans it, and the typed six-digit code remains the fallback (roadmap
/// item 3.2). In [onboarding] mode the same screen is the wizard's pairing step.
class PairingQrScreen extends ConsumerStatefulWidget {
  const PairingQrScreen({
    super.key,
    required this.childId,
    this.clock,
    this.onboarding = false,
    this.childName,
    this.onBack,
    this.onContinue,
    this.onSkip,
  });

  final String childId;

  /// Test seam: the screen's source of "now". Defaults to [DateTime.now].
  final DateTime Function()? clock;

  /// Wizard mode: an explanation of what to do on the child's phone, one
  /// primary action that verifies the pairing with the server, and an honest
  /// "set up later" exit. The standalone screen keeps its existing copy.
  final bool onboarding;
  final String? childName;
  final VoidCallback? onBack;
  final VoidCallback? onContinue;
  final VoidCallback? onSkip;

  @override
  ConsumerState<PairingQrScreen> createState() => _PairingQrScreenState();
}

class _PairingQrScreenState extends ConsumerState<PairingQrScreen> {
  int _generation = 0;
  int _claimReadSeq = 0;
  int _latestAppliedClaimReadSeq = 0;
  String? _code;
  String? _payload;
  DateTime? _expiresAt;

  /// `format` when the response had no usable code, `network` otherwise.
  /// Storing the kind (not a translated string) lets the copy follow a locale
  /// change while the screen is open.
  String? _errorKind;
  String? _unavailableText;
  bool _loading = true;
  Timer? _timer;

  /// Plan 2.7: the parent approves each new device. The phone's claim on [_code] as the server reports it
  /// (`GET /v1/devices/pair/:code/claim`), read every two seconds while the code is shown.
  Map<String, dynamic>? _claim;
  Timer? _claimTimer;
  /// The QR generation whose claim read is open, or null. Keyed by generation rather than a plain flag: a read
  /// still pending for a code the parent has replaced must not silence the poll for the code now on screen
  /// (Codex, #1149). One read at a time per code, so a server slower than the two-second tick is slow rather
  /// than silent, and an older answer can never land after a newer one for that code.
  int? _claimReadGeneration;
  bool _deciding = false;
  bool _decisionFailed = false;

  /// Wizard-only: the result of the last "my child has finished" check.
  bool _checking = false;
  bool _notPairedYet = false;
  bool _checkFailed = false;

  DateTime get _now => (widget.clock ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    if (!ref.read(p05PairEnabledProvider)) {
      _generate();
    }
  }

  @override
  void dispose() {
    _generation += 1;
    _timer?.cancel();
    _claimTimer?.cancel();
    super.dispose();
  }

  static int _claimStatusRank(Object? status) => switch (status) {
        'paired' || 'denied' => 3,
        'approved' => 2,
        'pending' => 1,
        _ => 0,
      };

  Future<void> _generate() async {
    final generation = ++_generation;
    _claimReadSeq = 0;
    _latestAppliedClaimReadSeq = 0;
    _timer?.cancel();
    _claimTimer?.cancel();
    setState(() {
      _loading = true;
      _code = null;
      _payload = null;
      _expiresAt = null;
      _errorKind = null;
      _unavailableText = null;
      _checking = false;
      _notPairedYet = false;
      _checkFailed = false;
      _claim = null;
      _deciding = false;
      _decisionFailed = false;
    });
    try {
      final res = await ref.read(apiClientProvider).raw.post(
        '/v1/devices/pair',
        data: {'childId': widget.childId},
      );
      if (!mounted || generation != _generation) return;
      final data = Map<String, dynamic>.from(res.data as Map);
      final rawCode = data['code'];
      final code = rawCode is String ? normalizeDigits(rawCode) : null;
      final expiresAt = DateTime.tryParse(data['expiresAt'] as String? ?? '') ??
          _now.add(kPairCodeTtl);
      if (code == null || !RegExp(r'^\d{6}$').hasMatch(code)) {
        throw const FormatException('pair response missing a six-digit code');
      }
      // Build the payload here, not in build(): a blank or malformed API base
      // URL must surface as an actionable error, not a render-time exception.
      final payload = PairQrPayload(
        code: code,
        apiBaseUrl: ref.read(apiClientProvider).raw.options.baseUrl,
      ).encode();
      if (!mounted || generation != _generation) return;
      setState(() {
        _code = code;
        _payload = payload;
        _expiresAt = expiresAt;
        _claim = null;
        _deciding = false;
        _decisionFailed = false;
        _loading = false;
      });
      ref.read(activePairingSessionProvider.notifier).state = ActivePairingSession(code: code, childId: widget.childId, expiresAt: expiresAt);
      _startCountdown(generation);
      _startClaimWatch(generation);
    } on DioException catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _unavailableText = childNotAvailableText(context.l10n, e);
        _errorKind = e.response?.statusCode == 428 ? 'consent' : 'network';
      });
    } on FormatException {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _errorKind = 'format';
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _errorKind = 'network';
      });
    }
  }

  void _startCountdown(int generation) {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || generation != _generation) return;
      if (_remaining == Duration.zero) _timer?.cancel();
      setState(() {});
    });
  }

  void _startClaimWatch(int generation) {
    _claimTimer?.cancel();
    _claimTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => _readClaim(expectedGeneration: generation),
    );
  }

  /// One read of the claim on the shown code. A failed read (including the 404 of an expired or used
  /// code) is a missed tick, not an answer; the next tick tries again.
  Future<void> _readClaim({int? expectedGeneration}) async {
    final generation = expectedGeneration ?? _generation;
    if (generation != _generation) return;
    final code = _code;
    final status = _claim?['status'];
    if (code == null || _expired || _deciding) return;
    if (status == 'paired' || status == 'denied') {
      _claimTimer?.cancel();
      return;
    }
    if (_claimReadGeneration == generation) return;
    _claimReadGeneration = generation;
    final readSeq = ++_claimReadSeq;
    try {
      final res = await ref
          .read(apiClientProvider)
          .raw
          .get('/v1/devices/pair/$code/claim');
      if (!mounted ||
          generation != _generation ||
          code != _code ||
          _deciding ||
          readSeq < _latestAppliedClaimReadSeq) {
        return;
      }
      final currentStatus = _claim?['status'];
      if (currentStatus == 'paired' || currentStatus == 'denied') {
        _claimTimer?.cancel();
        return;
      }
      final data = Map<String, dynamic>.from(res.data as Map);
      final incomingStatus = data['status'];
      // Pairing is final for this code: once the phone has its token the QR is spent, and nothing that arrives
      // afterwards may bring the code back on screen (Codex, #1149 `7184806902`).
      if (_claimStatusRank(incomingStatus) < _claimStatusRank(currentStatus)) {
        return;
      }
      _latestAppliedClaimReadSeq = readSeq;
      setState(() => _claim = data);
      if (incomingStatus == 'paired') {
        _claimTimer?.cancel();
        if (mounted && generation == _generation) {
          if (ref.read(activePairingSessionProvider)?.code == code) {
            ref.read(activePairingSessionProvider.notifier).state = null;
          }
          ref.invalidate(familyProvider);
        }
      }
    } catch (_) {
      // Missed tick.
    } finally {
      if (_claimReadGeneration == generation) _claimReadGeneration = null;
    }
  }

  /// Allow or Deny the pending claim. Only after Allow does the phone get its device token.
  Future<void> _decide({required bool allow}) async {
    final generation = _generation;
    final code = _code;
    final claimId = _claim?['claimId'] as String?;
    if (code == null || claimId == null || _expired) return;
    setState(() {
      _deciding = true;
      _decisionFailed = false;
    });
    try {
      await ref
          .read(apiClientProvider)
          .raw
          .post('/v1/devices/pair/claims/$claimId/${allow ? 'approve' : 'deny'}');
      if (!mounted ||
          generation != _generation ||
          code != _code ||
          _claim?['claimId'] != claimId) {
        return;
      }
      setState(() {
        _deciding = false;
        _claim = {...?_claim, 'status': allow ? 'approved' : 'denied'};
      });
      if (!allow) {
        _claimTimer?.cancel();
        if (ref.read(activePairingSessionProvider)?.code == _code) {
          ref.read(activePairingSessionProvider.notifier).state = null;
        }
      }
    } catch (_) {
      if (!mounted ||
          generation != _generation ||
          code != _code ||
          _claim?['claimId'] != claimId) {
        return;
      }
      setState(() {
        _deciding = false;
        _decisionFailed = true;
      });
    }
  }

  /// Time left until the server-side expiry, clamped at zero.
  Duration get _remaining {
    final expiresAt = _expiresAt;
    if (expiresAt == null) return Duration.zero;
    final diff = expiresAt.difference(_now);
    return diff.isNegative ? Duration.zero : diff;
  }

  bool get _expired =>
      _code != null && _expiresAt != null && _remaining == Duration.zero;

  Future<void> _copyCode() async {
    final code = _code;
    if (code == null || _expired) return;
    await Clipboard.setData(ClipboardData(text: code));
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(context.l10n.codeCopied)));
    }
  }

  /// Wizard-only: ask the server whether a device exists for [childId] now.
  /// Advancing only on a confirmed device is what keeps the Done step honest.
  Future<void> _checkPairing() async {
    final generation = _generation;
    setState(() {
      _checking = true;
      _notPairedYet = false;
      _checkFailed = false;
    });
    try {
      ref.invalidate(familyProvider);
      final overview = await ref.read(familyProvider.future);
      if (!mounted || generation != _generation) return;
      setState(() => _checking = false);
      if (overview.devicesFor(widget.childId).isNotEmpty) {
        widget.onContinue?.call();
      } else {
        setState(() => _notPairedYet = true);
      }
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _checking = false;
        _checkFailed = true;
      });
    }
  }

  bool _paired(FamilyOverview? overview) =>
      overview?.devicesFor(widget.childId).isNotEmpty ?? false;

  /// #1134: a standalone screen — opened from the child card or `/child/:id/pair` — has no wizard step to
  /// advance to, so a confirmed pairing left the parent on the scan instructions with nothing to press. The
  /// claim watch already knows the phone has its token; this is where that becomes a screen that ends.
  Widget _pairedScaffold(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.pairADevice)),
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(AppSpace.lg),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.check_circle_outline, size: 56, color: Theme.of(context).colorScheme.primary),
                const SizedBox(height: AppSpace.md),
                Text(
                  l10n.pairClaimPaired(pairClaimDeviceLabel(_claim!)),
                  key: const ValueKey('pairPairedTitle'),
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: AppSpace.lg),
                FilledButton(
                  key: const ValueKey('pairPairedDone'),
                  onPressed: () => Navigator.of(context).maybePop(),
                  child: Text(l10n.close),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // #1179 P-05 Pair behind switch (legacy PairingQrScreen stays as fallback).
    if (ref.watch(p05PairEnabledProvider)) {
      return PairP05Screen(
        childId: widget.childId,
        clock: widget.clock,
        childName: widget.childName,
        onBack: widget.onBack,
        onContinue: widget.onContinue ??
            (widget.onboarding
                ? null
                : () => completeStandalonePairing(context, widget.childId)),
        onSkip: widget.onSkip,
      );
    }
    final l10n = context.l10n;
    final overview = ref.watch(familyProvider).valueOrNull;
    final paired = widget.onboarding && _paired(overview);
    // Standalone only: the wizard keeps its own Continue flow below (#1134).
    if (!widget.onboarding && _claim?['status'] == 'paired') {
      return _pairedScaffold(context);
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.pairADevice),
        leading: widget.onboarding && widget.onBack != null
            ? BackButton(onPressed: widget.onBack)
            : null,
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(AppSpace.lg),
          children: [
            // A closed child (#1372) has nothing to install or scan.
            if (_unavailableText != null)
              const SizedBox.shrink()
            else if (widget.onboarding) ...[
              Text(
                l10n.onboardingPairIntro(widget.childName ?? l10n.childFallback),
                key: const ValueKey('onboardingPairIntro'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: AppSpace.xs),
              Text(
                l10n.onboardingPairSteps,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ] else ...[
              Text(
                l10n.scanQr,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: AppSpace.xs),
              Text(
                l10n.typeSixDigit,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ],
            const SizedBox(height: AppSpace.lg),
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(AppSpace.xxl),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_unavailableText case final text?)
              ChildNotAvailableNotice(text: text, onBack: widget.onboarding ? widget.onBack : null)
            else if (_errorKind != null) ...[
              Text(
                switch (_errorKind) {
                  'format' => l10n.pairCodeError,
                  'consent' => l10n.pairConsentError,
                  _ => l10n.pairCreateError,
                },
                style: Theme.of(context)
                    .textTheme
                    .bodyMedium
                    ?.copyWith(color: context.tokens.danger),
              ),
              const SizedBox(height: AppSpace.md),
              FilledButton.tonal(
                  onPressed: _generate, child: Text(l10n.tryAgain)),
            ] else
              _buildCode(context),
            if (widget.onboarding && !_loading) ...[
              const SizedBox(height: AppSpace.lg),
              if (_notPairedYet)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpace.sm),
                  child: Text(
                    l10n.onboardingPairWaiting,
                    key: const ValueKey('onboardingPairWaiting'),
                    textAlign: TextAlign.center,
                    style: Theme.of(context)
                        .textTheme
                        .bodyMedium
                        ?.copyWith(color: context.tokens.warn),
                  ),
                ),
              if (_checkFailed)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpace.sm),
                  child: Text(
                    l10n.onboardingPairCheckFailed,
                    key: const ValueKey('onboardingPairCheckFailed'),
                    textAlign: TextAlign.center,
                    style: Theme.of(context)
                        .textTheme
                        .bodyMedium
                        ?.copyWith(color: context.tokens.danger),
                  ),
                ),
              if (_unavailableText == null)
              FilledButton(
                key: const ValueKey('onboardingPairDone'),
                onPressed: (_checking || _expired || _errorKind != null) ? null : _checkPairing,
                child: _checking
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(paired ? l10n.continueLabel : l10n.onboardingPairConfirm),
              ),
              TextButton(
                key: const ValueKey('onboardingPairSkip'),
                onPressed: _checking ? null : widget.onSkip,
                child: Text(l10n.onboardingPairLater),
              ),
              Text(
                l10n.onboardingPairLaterNote,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if (showsFullChildHelp && !_loading && _unavailableText == null) ...[
              const SizedBox(height: AppSpace.lg),
              PlayProtectUpdateCard.pairing(childName: widget.childName),
            ],
          ],
        ),
      ),
    );
  }

  /// Plan 2.7: the claim card above the code. Pending: who is asking, with Allow and Deny. Then what
  /// the parent decided, and finally that the phone is paired.
  Widget _buildClaim(BuildContext context) {
    final l10n = context.l10n;
    final claim = _claim!;
    final device = pairClaimDeviceLabel(claim);
    final Widget? content = switch (claim['status']) {
      'pending' => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l10n.pairClaimTitle,
              key: const ValueKey('pairClaimTitle'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: AppSpace.xs),
            Text(l10n.pairClaimBody(device),
                key: const ValueKey('pairClaimBody')),
            // Issue #81: the phone detected that OSRA's data was cleared on it (`pm clear`).
            if (claim['dataCleared'] == true) ...[
              const SizedBox(height: AppSpace.xs),
              Text(
                l10n.pairClaimDataCleared,
                key: const ValueKey('pairClaimDataCleared'),
                style: TextStyle(color: context.tokens.danger),
              ),
            ],
            if (_decisionFailed) ...[
              const SizedBox(height: AppSpace.xs),
              Text(
                l10n.pairClaimError,
                key: const ValueKey('pairClaimError'),
                style: TextStyle(color: context.tokens.danger),
              ),
            ],
            const SizedBox(height: AppSpace.md),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: AppSpace.sm,
              runSpacing: AppSpace.sm,
              children: [
                OutlinedButton(
                  key: const ValueKey('pairClaimDeny'),
                  onPressed: _deciding ? null : () => _decide(allow: false),
                  child: Text(l10n.pairClaimDeny),
                ),
                FilledButton(
                  key: const ValueKey('pairClaimAllow'),
                  onPressed: _deciding ? null : () => _decide(allow: true),
                  child: Text(l10n.allowAction),
                ),
              ],
            ),
          ],
        ),
      'approved' =>
        Text(l10n.pairClaimAllowed, key: const ValueKey('pairClaimAllowed')),
      'paired' => Text(l10n.pairClaimPaired(device),
          key: const ValueKey('pairClaimPaired')),
      // A stranger's claim on this code costs the parent one tap: a new code, right here.
      'denied' => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l10n.pairClaimDenied,
                key: const ValueKey('pairClaimDenied')),
            const SizedBox(height: AppSpace.sm),
            FilledButton.tonalIcon(
              key: const ValueKey('pairClaimNewCode'),
              onPressed: _loading ? null : _generate,
              icon: const Icon(Icons.refresh),
              label: Text(l10n.regenerate),
            ),
          ],
        ),
      _ => null,
    };
    if (content == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.md),
      child: Card(
        key: const ValueKey('pairClaimCard'),
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.md),
          child: content,
        ),
      ),
    );
  }

  Widget _buildCode(BuildContext context) {
    final l10n = context.l10n;
    final code = _code!;
    final payload = _payload!;
    final remaining = _remaining;
    final mm = remaining.inMinutes.toString().padLeft(2, '0');
    final ss = (remaining.inSeconds % 60).toString().padLeft(2, '0');
    // #433 review (a): Deny burns the code on the server, so its QR, digits and countdown are dead. Once
    // the claim is declined the screen shows only the Declined card, whose button makes a new code.
    if (_claim?['status'] == 'denied') {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [_buildClaim(context)],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_claim != null) _buildClaim(context),
        if (_expired)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(AppSpace.xl),
              child: Column(
                children: [
                  Icon(Icons.timer_off, size: 48, color: context.tokens.danger),
                  const SizedBox(height: AppSpace.sm),
                  Text(
                    l10n.codeExpired,
                    key: const ValueKey('pairingExpired'),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: AppSpace.xs),
                  Text(l10n.generateNewCode),
                ],
              ),
            ),
          )
        else ...[
          Center(
            child: Card(
              // A QR on a dark surface does not scan: keep the symbol itself
              // black on white in both themes.
              color: Colors.white,
              child: Padding(
                padding: const EdgeInsets.all(AppSpace.md),
                child: PairingQr(
                  key: const ValueKey('pairingQr'),
                  data: payload,
                  semanticsLabel: l10n.pairingQrSemantics(code),
                ),
              ),
            ),
          ),
          const SizedBox(height: AppSpace.lg),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Semantics(
              label: l10n.pairingCodeSemantics(code),
              excludeSemantics: true,
              child: Text(
                code,
                key: const ValueKey('pairingCode'),
                style:
                    AppType.pairingCode.copyWith(color: context.tokens.onSurface),
              ),
            ),
          ),
        ],
        const SizedBox(height: AppSpace.md),
        Text(
          l10n.expiresIn('$mm:$ss'),
          key: const ValueKey('pairingCountdown'),
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: AppSpace.lg),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: AppSpace.sm,
          runSpacing: AppSpace.sm,
          children: [
            FilledButton.tonalIcon(
              key: const ValueKey('pairingRegenerate'),
              onPressed: _loading ? null : _generate,
              icon: const Icon(Icons.refresh),
              label: Text(l10n.regenerate),
            ),
            OutlinedButton.icon(
              key: const ValueKey('pairingCopy'),
              onPressed: _expired ? null : _copyCode,
              icon: const Icon(Icons.copy),
              label: Text(l10n.copyCode),
            ),
          ],
        ),
        const SizedBox(height: AppSpace.md),
        Text(
          l10n.codeWorksOnce(kPairCodeTtl.inMinutes),
          style: Theme.of(context).textTheme.bodySmall,
          textAlign: TextAlign.center,
        ),
      ],
    );
  }
}

/// What the phone that claimed the code says it is: its name if it gave one, its model otherwise.
String pairClaimDeviceLabel(Map<String, dynamic> claim) {
  final name = claim['deviceName'] as String?;
  if (name != null && name.trim().isNotEmpty) return name.trim();
  return (claim['model'] as String?) ?? '';
}

/// The QR symbol itself, split out so tests can read the encoded [data] (the
/// package's [QrImageView] keeps its own copy private).
class PairingQr extends StatelessWidget {
  const PairingQr({super.key, required this.data, this.semanticsLabel});

  final String data;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: semanticsLabel,
      child: QrImageView(
        data: data,
        version: QrVersions.auto,
        size: 220,
        backgroundColor: Colors.white,
        eyeStyle:
            const QrEyeStyle(eyeShape: QrEyeShape.square, color: Colors.black),
        dataModuleStyle: const QrDataModuleStyle(
          dataModuleShape: QrDataModuleShape.square,
          color: Colors.black,
        ),
      ),
    );
  }
}
