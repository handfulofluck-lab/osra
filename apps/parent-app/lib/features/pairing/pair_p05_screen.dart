import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../api/permission_errors.dart';
import '../../core/digits.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/family_provider.dart';
import '../../providers/pairing_session_provider.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/setup_stages.dart';
import '../../widgets/play_protect_update_card.dart';
import 'child_not_available_notice.dart';
import 'install_link_sharer.dart';
import 'pair_qr_payload.dart';
import 'pair_qr_screen.dart' show pairClaimDeviceLabel;

/// Feature switch for UX Final Decisions P-05 Pair (#1179, ★0).
///
/// Enable via `--dart-define=OSRA_UX_P05=true` or override
/// [p05PairEnabledProvider] in tests. When `false`, `PairingQrScreen`
/// falls back to the legacy pairing screen.
const bool kEnableUxP05Pair = bool.fromEnvironment(
  'OSRA_UX_P05',
  defaultValue: bool.fromEnvironment('OSRA_UX_FINAL', defaultValue: false),
);

final p05PairEnabledProvider = Provider<bool>((ref) => kEnableUxP05Pair);

/// Public download link shared by "Send install link" (never exposes internal
/// server addresses or device IDs).
const String kInstallShareUrl = 'https://osratech.com/install';

/// How many codes one stay on the pairing page may use before the parent has to tap New code: about an hour.
const int kPairCodesInARow = 6;

/// UX Final Decisions **P-05 Pair device** (#1179, ★0, A10):
/// - QR + typed 6-digit code on one screen from the same pairing session.
/// - Live waiting line + expiry timer + "New code".
/// - Confirm the claiming device's name (`pairClaimDeviceLabel`) before linking
///   (A10), including the `dataCleared` warning when present.
/// - `approved` acknowledges approval and keeps polling until `paired`; only
///   `paired` shows the connected card / Continue.
/// - `denied` hides the burned QR and offers a fresh code.
/// - A code that runs out while the page is open and no phone has asked yet is replaced by itself: the
///   child's phone needs its permissions before it can use a code, which can take longer than one code
///   lives. Each code keeps its 10 minutes. A code the server refused early is never replaced by itself.
///   The old code is read once more first, so a phone that asked in the last moment is shown instead, and
///   after [kPairCodesInARow] codes the page stops at "Code expired" (Ahmed, #2107).
/// - During setup "Phone connected" goes on by itself after a moment; Continue stays for whoever taps first.
/// - "Send install link" opens the system share sheet with the localized share
///   line and the public URL, falling back to copying the link when sharing is
///   unavailable or fails; "Skip for now" when `onSkip != null`.
/// - No copy-code button, never shows device IDs or server URLs.
class PairP05Screen extends ConsumerStatefulWidget {
  final String childId;
  final DateTime Function()? clock;
  final String? childName;
  final VoidCallback? onBack;
  final VoidCallback? onContinue;
  final VoidCallback? onSkip;

  /// Part of setting up a child's phone: the page shows the stage line, says which phone to pick up, and
  /// "Phone connected" opens the next step after a moment. Outside setup the parent leaves with Continue.
  final bool inSetup;

  const PairP05Screen({
    super.key,
    required this.childId,
    this.clock,
    this.childName,
    this.onBack,
    this.onContinue,
    this.onSkip,
    this.inSetup = false,
  });

  @override
  ConsumerState<PairP05Screen> createState() => _PairP05ScreenState();
}

class _PairP05ScreenState extends ConsumerState<PairP05Screen> {
  int _generation = 0;
  int _claimReadSeq = 0;
  int _latestAppliedClaimReadSeq = 0;
  String? _code;
  String? _payload;
  DateTime? _expiresAt;
  String? _errorKind;
  String? _unavailableText;
  bool _loading = true;
  Timer? _timer;
  Timer? _claimTimer;
  Map<String, dynamic>? _claim;
  bool _deciding = false;
  bool _completed = false;
  bool _continueAccepted = false;
  bool _sharingInstallLink = false;
  Object? _decisionError;
  Object? _pollError;

  /// #1288: the server answered 404/410 for this code, so it is dead whatever the local clock says.
  bool _codeDead = false;

  /// The refusal came at the end of the code's life (a small clock difference), not in the middle of it.
  bool _diedOfAge = false;

  /// The first news of a phone came when the code had just run out here. The server still knows the
  /// request, so the parent can answer it; from now on only the server says when it is over.
  bool _askedAtEnd = false;

  /// The last read of a code that ran out is on its way.
  bool _lookingOnceMore = false;

  /// Codes shown since the parent opened the page or last tapped New code.
  int _codesInARow = 1;

  DateTime? _shownAt;

  Timer? _continueTimer;
  late final AppLifecycleListener _lifecycle;

  /// A phone whose clock runs fast sees every code end early. Without this floor it would ask the server
  /// for one code after another; with it the parent gets today's "Code expired" and New code.
  static const _minLifeToRenew = Duration(minutes: 5);
  static const _clockSlack = Duration(seconds: 30);
  static const _connectedPause = Duration(seconds: 2);

  DateTime get _now => (widget.clock ?? DateTime.now)();

  Duration get _remaining {
    final exp = _expiresAt;
    if (exp == null) return Duration.zero;
    final diff = exp.difference(_now);
    return diff.isNegative ? Duration.zero : diff;
  }

  /// The code itself is over: nobody can start with it any more.
  bool get _ranOut =>
      _code != null &&
      (_codeDead || (_expiresAt != null && _remaining == Duration.zero));

  /// The code is over and no request on it is left to answer.
  bool get _expired => _ranOut && (_codeDead || !_askedAtEnd);

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _renewIfRunOut);
    _generate();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Runs again when a page on top of this one is closed: the app never left the foreground, so
    // [_lifecycle] stays silent.
    if (ModalRoute.of(context)?.isCurrent ?? true) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _renewIfRunOut());
    }
  }

  @override
  void dispose() {
    _generation += 1;
    _timer?.cancel();
    _claimTimer?.cancel();
    _continueTimer?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  /// Replaces a code that ran out, only while the parent has this page in front of them and only when no
  /// phone has asked to join with it. A pending, approved or declined phone keeps today's states.
  void _renewIfRunOut({bool looked = false}) {
    if (!mounted || _loading || _completed || !_expired) return;
    if (_codeDead && !_diedOfAge) return;
    final shownAt = _shownAt;
    if (shownAt == null || _now.difference(shownAt) < _minLifeToRenew) return;
    final status = _claim?['status'];
    if (status != null && status != 'waiting') return;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
    if (!_isCurrentRoute()) return;
    if (!_codeDead && !looked) {
      _lookOnceMore();
      return;
    }
    if (_codesInARow >= kPairCodesInARow) return;
    _codesInARow += 1;
    _generate();
  }

  /// The polls stop when the code runs out, so a phone that asked after the last one would be lost behind
  /// the new code. Only an answer that no phone has asked lets the new code come.
  Future<void> _lookOnceMore() async {
    if (_lookingOnceMore) return;
    final generation = _generation;
    _lookingOnceMore = true;
    final answered = await _readClaim(expectedGeneration: generation, afterEnd: true);
    if (!mounted || generation != _generation) return;
    _lookingOnceMore = false;
    if (answered) _renewIfRunOut(looked: true);
  }

  void _newCode() {
    _codesInARow = 1;
    _generate();
  }

  void _goOn() {
    if (_continueAccepted) return;
    _continueTimer?.cancel();
    setState(() => _continueAccepted = true);
    widget.onContinue?.call();
  }

  void _goOnAfterPause() {
    if (!widget.inSetup || widget.onContinue == null) return;
    _continueTimer?.cancel();
    _continueTimer = Timer(_connectedPause, () {
      if (mounted && _completed && _isCurrentRoute()) _goOn();
    });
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
    _continueTimer?.cancel();
    setState(() {
      _loading = true;
      _code = null;
      _payload = null;
      _expiresAt = null;
      _errorKind = null;
      _unavailableText = null;
      _claim = null;
      _deciding = false;
      _completed = false;
      _continueAccepted = false;
      _decisionError = null;
      _pollError = null;
      _codeDead = false;
      _diedOfAge = false;
      _askedAtEnd = false;
      _lookingOnceMore = false;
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
        throw const FormatException('pair response missing six-digit code');
      }
      final payload = PairQrPayload(
        code: code,
        apiBaseUrl: ref.read(apiClientProvider).raw.options.baseUrl,
      ).encode();
      if (!mounted || generation != _generation) return;
      setState(() {
        _code = code;
        _payload = payload;
        _expiresAt = expiresAt;
        _shownAt = _now;
        _claim = null;
        _deciding = false;
        _decisionError = null;
        _pollError = null;
        _loading = false;
      });
      // A10: Home's "a phone wants to join" card reads this session, so a parent who backs out of P-05
      // while the phone is claiming still has something to approve (mirrors PairingQrScreen).
      ref.read(activePairingSessionProvider.notifier).state =
          ActivePairingSession(code: code, childId: widget.childId, expiresAt: expiresAt);
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted || generation != _generation) return;
        if (_remaining == Duration.zero) _timer?.cancel();
        setState(() {});
        _renewIfRunOut();
      });
      _claimTimer = Timer.periodic(
        const Duration(seconds: 2),
        (_) => _readClaim(expectedGeneration: generation),
      );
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

  /// True when the server's answer about this code was taken over.
  Future<bool> _readClaim({int? expectedGeneration, bool afterEnd = false}) async {
    final generation = expectedGeneration ?? _generation;
    if (generation != _generation) return false;
    final code = _code;
    final status = _claim?['status'];
    if (code == null || (_expired && !afterEnd) || _deciding) return false;
    if (status == 'paired' || status == 'denied') {
      _claimTimer?.cancel();
      return false;
    }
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
        return false;
      }
      final currentStatus = _claim?['status'];
      if (currentStatus == 'paired' || currentStatus == 'denied') {
        _claimTimer?.cancel();
        return false;
      }
      final data = Map<String, dynamic>.from(res.data as Map);
      final claimCode = data['code'];
      if (claimCode is String && normalizeDigits(claimCode) != code) {
        return false;
      }
      final incomingStatus = data['status'];
      if (_claimStatusRank(incomingStatus) < _claimStatusRank(currentStatus)) {
        return false;
      }
      _latestAppliedClaimReadSeq = readSeq;
      final firstNews = _claimStatusRank(currentStatus) == 0;
      setState(() {
        if (_ranOut && firstNews && (incomingStatus == 'pending' || incomingStatus == 'approved')) {
          _askedAtEnd = true;
        }
        _claim = data;
        _pollError = null;
      });
      if (incomingStatus == 'paired') {
        _claimTimer?.cancel();
        _timer?.cancel();
        if (mounted && generation == _generation) {
          _clearActiveSession(code);
          ref.invalidate(familyProvider);
          setState(() {
            _completed = true;
            _claim = null;
            _code = null;
            _payload = null;
            _expiresAt = null;
            _pollError = null;
            _decisionError = null;
            _deciding = false;
          });
          _goOnAfterPause();
        }
      } else if (incomingStatus == 'denied') {
        _claimTimer?.cancel();
        _clearActiveSession(code);
      }
      return true;
    } catch (e) {
      if (!mounted ||
          generation != _generation ||
          code != _code ||
          readSeq < _latestAppliedClaimReadSeq) {
        return false;
      }
      final currentStatus = _claim?['status'];
      if (currentStatus == 'paired' || currentStatus == 'denied') {
        _claimTimer?.cancel();
        return false;
      }
      _latestAppliedClaimReadSeq = readSeq;
      // #1288: a 404/410 for this code means the code itself is gone (expired or used up), not that the
      // parent is offline. Show the "Code expired / New code" state and stop polling; an error card with a
      // Retry that cannot run would only mislead.
      final statusCode = e is DioException ? e.response?.statusCode : null;
      if (statusCode == 404 || statusCode == 410) {
        _claimTimer?.cancel();
        _clearActiveSession(code);
        setState(() {
          _codeDead = true;
          _diedOfAge = _remaining <= _clockSlack;
          _pollError = null;
        });
        _renewIfRunOut();
        return false;
      }
      // An answer that raced the local expiry is not worth a card either: `_readClaim` cannot run again.
      if (_expired) return false;
      setState(() => _pollError = e);
      return false;
    }
  }

  /// Clears Home's pairing session only when it is still this screen's [code], so a newer code from
  /// another screen is never wiped (same guard as PairingQrScreen).
  void _clearActiveSession(String code) {
    if (ref.read(activePairingSessionProvider)?.code == code) {
      ref.read(activePairingSessionProvider.notifier).state = null;
    }
  }

  Future<void> _decide({required bool allow}) async {
    final generation = _generation;
    final code = _code;
    final claimId = _claim?['claimId'] as String?;
    if (code == null || claimId == null || _expired) return;
    setState(() {
      _deciding = true;
      _decisionError = null;
    });
    try {
      await ref.read(apiClientProvider).raw.post(
        '/v1/devices/pair/claims/$claimId/${allow ? 'approve' : 'deny'}',
      );
      if (!mounted ||
          generation != _generation ||
          code != _code ||
          _claim?['claimId'] != claimId) {
        return;
      }
      setState(() {
        _deciding = false;
        _pollError = null;
        _claim = {...?_claim, 'status': allow ? 'approved' : 'denied'};
      });
      if (allow) {
        if (mounted && generation == _generation) {
          ref.invalidate(familyProvider);
        }
      } else {
        _claimTimer?.cancel();
        _clearActiveSession(code);
      }
    } catch (e) {
      if (!mounted ||
          generation != _generation ||
          code != _code ||
          _claim?['claimId'] != claimId) {
        return;
      }
      setState(() {
        _deciding = false;
        _decisionError = e;
      });
    }
  }

  String _decisionErrorMessage(AppLocalizations l10n, Object error) {
    if (error is DioException) {
      final code = error.response?.statusCode;
      if (code == 409 || code == 410 || code == 404) {
        return l10n.pairClaimError;
      }
      return friendlyErrorText(l10n, error, () => l10n.pairClaimError);
    }
    return l10n.pairClaimError;
  }

  bool _isCurrentRoute() {
    if (!mounted) return false;
    final route = ModalRoute.of(context);
    return route == null || route.isCurrent;
  }

  Future<void> _sendInstallLink(BuildContext buttonContext) async {
    if (_sharingInstallLink) return;
    setState(() => _sharingInstallLink = true);
    final message = '${context.l10n.pairP05InstallShareText}\n$kInstallShareUrl';
    Rect? origin;
    final box = buttonContext.findRenderObject();
    if (box is RenderBox && box.hasSize) {
      origin = box.localToGlobal(Offset.zero) & box.size;
    }
    InstallLinkShareOutcome outcome;
    try {
      outcome = await ref
          .read(installLinkSharerProvider)
          .share(message, origin: origin);
    } catch (_) {
      outcome = InstallLinkShareOutcome.failed;
    }
    if (!mounted) return;
    if (!_isCurrentRoute()) {
      setState(() => _sharingInstallLink = false);
      return;
    }
    if (outcome != InstallLinkShareOutcome.unavailable &&
        outcome != InstallLinkShareOutcome.failed) {
      setState(() => _sharingInstallLink = false);
      return;
    }
    var copied = false;
    try {
      await Clipboard.setData(const ClipboardData(text: kInstallShareUrl));
      copied = true;
    } catch (_) {
      copied = false;
    }
    if (!mounted) return;
    setState(() => _sharingInstallLink = false);
    if (!copied || !_isCurrentRoute()) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(context.l10n.pairP05InstallLinkCopied)),
    );
  }

  String _formatCode(String code) =>
      ltrIsolate('${code.substring(0, 3)} · ${code.substring(3)}');

  String _formatCountdown(Duration d) {
    final mins = d.inMinutes.toString().padLeft(2, '0');
    final secs = (d.inSeconds % 60).toString().padLeft(2, '0');
    return ltrIsolate('$mins:$secs');
  }

  Widget _withStage(Widget page) =>
      widget.inSetup ? SetupStages(stage: SetupStage.phone, child: page) : page;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final textTheme = Theme.of(context).textTheme;
    final overview = ref.watch(familyProvider).valueOrNull;
    final childName = widget.childName ??
        overview?.children.where((c) => c.id == widget.childId).firstOrNull?.displayName;
    final safeChild = childName != null && childName.trim().isNotEmpty
        ? firstStrongIsolate(childName.trim())
        : null;

    final claimStatus = _completed ? 'paired' : _claim?['status']?.toString();
    final rawLabel = _claim != null ? pairClaimDeviceLabel(_claim!) : '';
    final claimDeviceLabel = rawLabel.isNotEmpty
        ? rawLabel
        : (_claim?['deviceModel']?.toString() ?? '');
    final isDenied = claimStatus == 'denied';

    return Scaffold(
      appBar: AppBar(
        leading: widget.onBack != null ? BackButton(onPressed: widget.onBack) : null,
        title: Text(
          safeChild != null ? l10n.pairP05Title(safeChild) : l10n.pairP05TitleGeneric,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: SafeArea(
        child: _withStage(SingleChildScrollView(
          key: const ValueKey('p05ScrollView'),
          padding: const EdgeInsetsDirectional.fromSTEB(
            AppSpace.lg,
            AppSpace.md,
            AppSpace.lg,
            AppSpace.xl,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // A closed child (#1372) has nothing to install or scan.
              if (claimStatus != 'paired' && _unavailableText == null && widget.inSetup) ...[
                _PickUpPhone(child: safeChild),
                const SizedBox(height: AppSpace.lg),
              ] else if (claimStatus != 'paired' && _unavailableText == null) ...[
                Text(
                  safeChild != null
                      ? l10n.pairP05Subtitle(safeChild)
                      : l10n.pairP05SubtitleGeneric,
                  style: textTheme.bodyLarge?.copyWith(color: tokens.onSurfaceVariant),
                ),
                const SizedBox(height: AppSpace.lg),
              ],
              if (_loading)
                const Padding(
                  padding: EdgeInsets.all(AppSpace.xxl),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (_errorKind != null)
                Card(
                  color: tokens.surfaceContainer,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    side: BorderSide(color: tokens.border),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpace.lg),
                    child: switch (_unavailableText) {
                      final text? => ChildNotAvailableNotice(text: text, onBack: widget.onBack),
                      null => Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              _errorKind == 'consent' ? l10n.pairConsentError : l10n.errorNoConnection,
                              style: textTheme.bodyMedium?.copyWith(color: tokens.danger),
                            ),
                            const SizedBox(height: AppSpace.md),
                            FilledButton(
                              key: const ValueKey('p05RetryButton'),
                              onPressed: _newCode,
                              style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
                              child: Text(l10n.pairP05NewCode),
                            ),
                          ],
                        ),
                    },
                  ),
                )
              else if (isDenied)
                // B3: Deny burns the pairing code on the server — hide the dead QR/waiting line
                // and show the approved Declined + New code card.
                Card(
                  key: const ValueKey('p05DeniedCard'),
                  color: tokens.surfaceContainer,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    side: BorderSide(color: tokens.border),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpace.lg),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          l10n.pairClaimDenied,
                          key: const ValueKey('pairClaimDenied'),
                          style: textTheme.bodyLarge?.copyWith(color: tokens.onSurface),
                        ),
                        const SizedBox(height: AppSpace.md),
                        FilledButton.tonalIcon(
                          key: const ValueKey('p05DeniedNewCodeButton'),
                          onPressed: _newCode,
                          style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
                          icon: const Icon(Icons.refresh, size: 18),
                          label: Text(l10n.pairP05NewCode),
                        ),
                      ],
                    ),
                  ),
                )
              else ...[
                if (claimStatus != 'paired') ...[
                // QR + typed code card
                Card(
                  key: const ValueKey('p05QrCodeCard'),
                  color: tokens.surfaceContainer,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    side: BorderSide(color: tokens.border),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpace.lg),
                    child: Column(
                      children: [
                        if (_payload != null && !_ranOut)
                          Container(
                            padding: const EdgeInsets.all(AppSpace.md),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(AppRadius.md),
                            ),
                            child: QrImageView(
                              key: const ValueKey('p05QrImage'),
                              data: _payload!,
                              version: QrVersions.auto,
                              size: 180,
                              backgroundColor: Colors.white,
                            ),
                          ),
                        const SizedBox(height: AppSpace.md),
                        Text(
                          l10n.pairP05OrTypeCode,
                          style: textTheme.bodyMedium?.copyWith(
                            color: tokens.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: AppSpace.xs),
                        if (_code != null)
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              _formatCode(_code!),
                              key: const ValueKey('p05CodeText'),
                              textAlign: TextAlign.center,
                              style: textTheme.headlineMedium?.copyWith(
                                color: _ranOut ? tokens.onSurfaceVariant : tokens.onSurface,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 3,
                              ),
                            ),
                          ),
                        const SizedBox(height: AppSpace.md),
                        Wrap(
                          alignment: WrapAlignment.center,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: AppSpace.sm,
                          runSpacing: AppSpace.xs,
                          children: [
                            Container(
                              key: const ValueKey('p05ExpiryPill'),
                              padding: const EdgeInsets.symmetric(
                                horizontal: AppSpace.md,
                                vertical: AppSpace.xs,
                              ),
                              decoration: BoxDecoration(
                                color: _ranOut
                                    ? tokens.danger.withValues(alpha: 0.14)
                                    : tokens.primaryContainer,
                                borderRadius: BorderRadius.circular(AppRadius.sm),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.schedule,
                                    size: 16,
                                    color: _ranOut ? tokens.danger : tokens.onPrimaryContainer,
                                  ),
                                  const SizedBox(width: AppSpace.xs),
                                  Flexible(
                                    child: Text(
                                      _ranOut
                                          ? l10n.pairP05CodeExpired
                                          : l10n.pairP05ValidFor(_formatCountdown(_remaining)),
                                      style: textTheme.labelMedium?.copyWith(
                                        color: _ranOut ? tokens.danger : tokens.onPrimaryContainer,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            TextButton.icon(
                              key: const ValueKey('p05NewCodeButton'),
                              onPressed: _newCode,
                              style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                              icon: const Icon(Icons.refresh, size: 18),
                              label: Text(l10n.pairP05NewCode),
                            ),
                          ],
                        ),
                        if (!_expired)
                          Text(
                            l10n.setupCodeRenews,
                            key: const ValueKey('p05CodeRenews'),
                            textAlign: TextAlign.center,
                            style: textTheme.bodySmall?.copyWith(color: tokens.onSurfaceVariant),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: AppSpace.md),
                ],
                // A10 + B2 + B4: Confirm device name (preferring deviceName) + dataCleared warning
                if (claimStatus == 'pending' &&
                    claimDeviceLabel.isNotEmpty &&
                    !_expired)
                  Card(
                    key: const ValueKey('p05ConfirmDeviceCard'),
                    color: tokens.primaryContainer,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      side: BorderSide(color: tokens.primary),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(AppSpace.lg),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            l10n.pairP05ConfirmDeviceTitle,
                            style: textTheme.titleMedium?.copyWith(
                              color: tokens.onPrimaryContainer,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: AppSpace.xs),
                          Text(
                            l10n.pairP05ConfirmDeviceBody(firstStrongIsolate(claimDeviceLabel)),
                            style: textTheme.bodyMedium?.copyWith(
                              color: tokens.onPrimaryContainer,
                            ),
                          ),
                          if (_claim?['dataCleared'] == true) ...[
                            const SizedBox(height: AppSpace.xs),
                            Text(
                              l10n.pairClaimDataCleared,
                              key: const ValueKey('pairClaimDataCleared'),
                              style: textTheme.bodySmall?.copyWith(color: tokens.danger),
                            ),
                          ],
                          if (_decisionError != null) ...[
                            const SizedBox(height: AppSpace.xs),
                            Text(
                              _decisionErrorMessage(l10n, _decisionError!),
                              key: const ValueKey('p05DecisionError'),
                              style: textTheme.bodySmall?.copyWith(color: tokens.danger),
                            ),
                          ],
                          const SizedBox(height: AppSpace.md),
                          Wrap(
                            spacing: AppSpace.sm,
                            runSpacing: AppSpace.sm,
                            children: [
                              FilledButton(
                                key: const ValueKey('p05ConfirmLinkButton'),
                                onPressed: _deciding ? null : () => _decide(allow: true),
                                style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
                                child: Text(l10n.pairP05ConfirmLink),
                              ),
                              OutlinedButton(
                                key: const ValueKey('p05DeclineButton'),
                                onPressed: _deciding ? null : () => _decide(allow: false),
                                style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
                                child: Text(l10n.pairP05Decline),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  )
                else if (claimStatus == 'paired')
                  // B1: Only `paired` shows Phone connected / Continue.
                  Card(
                    key: const ValueKey('p05ConnectedCard'),
                    color: tokens.surfaceContainer,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      side: BorderSide(color: tokens.ok),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(AppSpace.lg),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.check_circle, color: tokens.ok),
                              const SizedBox(width: AppSpace.sm),
                              Expanded(
                                child: Text(
                                  l10n.pairP05Connected,
                                  style: textTheme.titleMedium?.copyWith(color: tokens.ok),
                                ),
                              ),
                            ],
                          ),
                          if (widget.inSetup && widget.onContinue != null) ...[
                            const SizedBox(height: AppSpace.xs),
                            Text(
                              l10n.setupOpeningNext,
                              style: textTheme.bodyMedium?.copyWith(color: tokens.onSurfaceVariant),
                            ),
                          ],
                          if (widget.onContinue != null) ...[
                            const SizedBox(height: AppSpace.md),
                            FilledButton(
                              key: const ValueKey('p05ContinueButton'),
                              onPressed: _continueAccepted
                                  ? null
                                  : _goOn,
                              style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
                              child: Text(l10n.setupMonitoringContinue),
                            ),
                          ],
                        ],
                      ),
                    ),
                  )
                else if (_pollError != null && !_expired)
                  // #1288: never under an expired code, where Retry cannot run and New code is the way out.
                  // B5 + #1190 Retry fix: polling error takes priority over `approved` spinner
                  // so a status-poll failure after approval surfaces Retry instead of hanging.
                  Card(
                    key: const ValueKey('p05PollErrorCard'),
                    color: tokens.surfaceContainer,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      side: BorderSide(color: tokens.danger),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(AppSpace.md),
                      child: Row(
                        children: [
                          Icon(Icons.cloud_off_outlined, color: tokens.danger, size: 20),
                          const SizedBox(width: AppSpace.sm),
                          Expanded(
                            child: Text(
                              // #1288: only a real transport failure says "check your connection"
                              // (friendlyErrorText maps those itself); any other failure stays neutral.
                              friendlyErrorText(l10n, _pollError!, () => l10n.errorSomethingWentWrong),
                              style: textTheme.bodySmall?.copyWith(color: tokens.danger),
                            ),
                          ),
                          TextButton(
                            key: const ValueKey('p05PollRetryButton'),
                            onPressed: () => _readClaim(expectedGeneration: _generation),
                            child: Text(l10n.retry),
                          ),
                        ],
                      ),
                    ),
                  )
                else if (claimStatus == 'approved' && !_expired)
                  // B1: Approved means waiting for the phone to fetch its token; not connected yet.
                  Card(
                    key: const ValueKey('p05ApprovedCard'),
                    color: tokens.surfaceContainer,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      side: BorderSide(color: tokens.primary),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(AppSpace.lg),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: tokens.primary,
                            ),
                          ),
                          const SizedBox(width: AppSpace.sm),
                          Expanded(
                            child: Text(
                              l10n.pairClaimAllowed,
                              key: const ValueKey('pairClaimAllowed'),
                              style: textTheme.bodyMedium?.copyWith(color: tokens.onSurface),
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                else if (!_expired)
                  // Live waiting line
                  Padding(
                    key: const ValueKey('p05WaitingLine'),
                    padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: tokens.primary,
                          ),
                        ),
                        const SizedBox(width: AppSpace.sm),
                        Flexible(
                          child: Text(
                            safeChild != null
                                ? l10n.pairP05WaitingFor(safeChild)
                                : l10n.pairP05WaitingGeneric,
                            style: textTheme.bodyMedium?.copyWith(
                              color: tokens.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
              if (_unavailableText == null) ...[
                const SizedBox(height: AppSpace.lg),
                PlayProtectUpdateCard.pairing(childName: childName),
              ],
              if (claimStatus != 'paired' && _unavailableText == null) ...[
                const SizedBox(height: AppSpace.md),
                Builder(
                  builder: (buttonContext) => OutlinedButton.icon(
                    key: const ValueKey('p05SendInstallLinkButton'),
                    onPressed: _sharingInstallLink
                        ? null
                        : () => _sendInstallLink(buttonContext),
                    style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
                    icon: const Icon(Icons.share_outlined, size: 18),
                    label: Text(l10n.pairP05SendInstallLink),
                  ),
                ),
              ],
              if (widget.onSkip != null && claimStatus != 'paired') ...[
                const SizedBox(height: AppSpace.sm),
                TextButton(
                  key: const ValueKey('p05SkipButton'),
                  onPressed: widget.onSkip,
                  style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                  child: Text(l10n.pairP05SkipForNow),
                ),
              ],
            ],
          ),
        )),
      ),
    );
  }
}

/// During setup the parent now works on the other phone: which one, and the three things to do there.
class _PickUpPhone extends StatelessWidget {
  const _PickUpPhone({required this.child});

  final String? child;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final textTheme = Theme.of(context).textTheme;
    final steps = [l10n.setupPhoneStep1, l10n.setupPhoneStep2, l10n.setupPhoneStep3];
    return Column(
      key: const ValueKey('p05PickUpPhone'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(
            child != null ? l10n.setupPickUpPhone(child!) : l10n.setupPickUpPhoneGeneric,
            style: textTheme.titleLarge,
          ),
        ),
        const SizedBox(height: AppSpace.sm),
        for (var i = 0; i < steps.length; i++)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpace.xxs),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${ltrIsolate('${i + 1}')}. ', style: textTheme.bodyLarge),
                Expanded(child: Text(steps[i], style: textTheme.bodyLarge)),
              ],
            ),
          ),
      ],
    );
  }
}
