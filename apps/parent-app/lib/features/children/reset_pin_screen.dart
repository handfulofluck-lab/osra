import 'dart:async';
import 'dart:io' show HttpDate;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/models.dart';
import '../../core/digits.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/family_provider.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/fitting_text.dart';
import '../../widgets/time_entry.dart' show phoneDayAndClock;
import '../settings/authenticator_needed.dart';
import 'child_detail_screen.dart' show sendDeviceCommand;
import 'command_messages.dart';

/// #1108: a child's phone can take a reset, a computer can't yet; the server refuses the others the same way.
bool canResetPin(Device device) => const {'android', 'ios'}.contains(device.platform);

const _weakPins = {'1234', '0000', '1111', '1212', '12345', '123456', '111111', '654321'};

/// The phone's own PIN rules, checked here so the parent hears about a weak PIN before sending a password.
/// The server checks again.
String? resetPinProblem(AppLocalizations l10n, String pin) {
  final normalized = normalizeDigits(pin);
  if (!RegExp(r'^[0-9]{4,8}$').hasMatch(normalized)) return l10n.resetPinRule;
  if (normalized.split('').toSet().length == 1 || _weakPins.contains(normalized)) return l10n.resetPinWeak;
  return null;
}

/// Why the server did not take the reset. What only this route answers is mapped here; the rest (permission,
/// consent, no network) reads as it does for every other command.
String resetPinErrorText(
  AppLocalizations l10n,
  String deviceName,
  Object error, {
  required String Function(DateTime at) formatTime,
  DateTime? now,
}) {
  final response = error is DioException ? error.response : null;
  final body = response?.data;
  final data = body is Map ? body : const <String, dynamic>{};
  final retryAt = DateTime.tryParse('${data['retryAt']}');
  final retryAfter = data['retryAfterSeconds'];
  return switch (data['error']) {
    'reauth_failed' || 'reauth_required' => l10n.resetPinWrongProof,
    'mfa_reenroll_required' => l10n.authenticatorNeeded,
    'command_not_supported' => l10n.resetPinNotSupported,
    'capability_unknown' => l10n.resetPinCannotCheck,
    'device_not_paired' => l10n.resetPinNotPaired,
    'recent_account_change' when retryAt != null => l10n.resetPinRecentChange(formatTime(retryAt)),
    'pin_reset_limit' when retryAfter is num => l10n.resetPinLimit(
        formatTime((now ?? DateTime.now()).add(Duration(seconds: retryAfter.ceil())))),
    'pin_too_short' || 'pin_too_long' || 'pin_not_digits' => l10n.resetPinRule,
    'pin_weak' => l10n.resetPinWeak,
    _ => commandErrorText(l10n, resetPinCommand, firstStrongIsolate(deviceName), error),
  };
}

Future<void> openResetPin(BuildContext context, Device device) => Navigator.of(context).push<void>(
      MaterialPageRoute(fullscreenDialog: true, builder: (_) => ResetPinScreen(device: device)),
    );

/// #1108: the parent types a new PIN for a child's phone here, and sees what became of that one request.
///
/// The old PIN is never shown, here or anywhere: the server cannot read it. The request is followed **by its own
/// id**. The recent list stops at 100 commands, so a row missing from it settles nothing, and no timer ever does:
/// only the server's answer moves this screen, and a check that fails says so and offers "Check again".
class ResetPinScreen extends ConsumerStatefulWidget {
  final Device device;
  const ResetPinScreen({super.key, required this.device});

  /// The same bounded polling as `PendingCommandWatcher`: 15 checks in the first minute.
  static const pollEvery = Duration(seconds: 4);
  static const maxPolls = 15;

  /// After the request ends, wait this long before the one final check, so the server has passed the line too.
  static const expiryMargin = Duration(seconds: 2);

  @override
  ConsumerState<ResetPinScreen> createState() => _ResetPinScreenState();
}

class _ResetPinScreenState extends ConsumerState<ResetPinScreen> with WidgetsBindingObserver {
  final _pin = TextEditingController();
  final _repeat = TextEditingController();
  final _password = TextEditingController();
  final _code = TextEditingController();
  final _pinFocus = FocusNode();
  final _repeatFocus = FocusNode();
  bool _pinObscured = true;
  bool _passwordObscured = true;
  bool _sending = false;

  /// The server said there is no authenticator, although the status had not told us.
  bool _reenroll = false;

  /// What is wrong with a PIN field, shown under that field. [_error] is only what the server answered.
  String? _pinError;
  String? _repeatError;
  String? _error;

  /// The request being followed; null while the form is shown.
  DeviceCommand? _command;
  bool _checkFailed = false;
  bool _checking = false;

  /// The final check has been made; if the request is still open after it, only the parent asks again.
  bool _pastExpiry = false;
  Timer? _poll;
  Timer? _expiry;

  /// The PIN was changed while the phone was still open from an unlock with the old one. Decided when the change is
  /// confirmed, and over for good once that opening ends: a later unlock is one with the new PIN.
  bool _openWithOldPin = false;
  Timer? _openingEnds;

  /// How far the server's clock is ahead of this phone's, by its last answer to this screen.
  Duration _serverAhead = Duration.zero;

  /// True until the parent has touched the form or sent a request: only then may an open request be picked up.
  bool _mayAdopt = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopTimers();
    _openingEnds?.cancel();
    // The typed PIN and password must not outlive the screen.
    for (final c in [_pin, _repeat, _password, _code]) {
      c.clear();
      c.dispose();
    }
    _pinFocus.dispose();
    _repeatFocus.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check();
  }

  bool get _open => switch (_command) {
        final c? => resetPinStateOf(c) == ResetPinState.waiting,
        null => false,
      };

  void _stopTimers() {
    _poll?.cancel();
    _expiry?.cancel();
    _poll = null;
    _expiry = null;
  }

  void _follow(DeviceCommand command, {DateTime? serverNow}) {
    _stopTimers();
    _mayAdopt = false;
    _pastExpiry = false;
    _checkFailed = false;
    _command = command;
    if (!_open) return;
    var polls = 0;
    _poll = Timer.periodic(ResetPinScreen.pollEvery, (timer) {
      polls += 1;
      if (polls >= ResetPinScreen.maxPolls) timer.cancel();
      _check();
    });
    final expiresAt = command.expiresAt;
    if (expiresAt == null) return;
    // Measured on the server's clock when it gave one: this phone's own clock may be wrong.
    final left = expiresAt.difference(serverNow ?? DateTime.now());
    _expiry = Timer((left.isNegative ? Duration.zero : left) + ResetPinScreen.expiryMargin, () async {
      await _check();
      if (mounted) setState(() => _pastExpiry = true);
    });
  }

  void _settle(DeviceCommand next) {
    setState(() {
      _command = next;
      _checkFailed = false;
      if (!_open) _stopTimers();
    });
    if (resetPinStateOf(next) == ResetPinState.changed) _lookForOpening();
  }

  /// Whether the phone counts as open with the old PIN: opened before it confirmed the new one, and not over yet, all
  /// by the server's clock. No end means until a parent locks it.
  bool _openNow() {
    final device = ref.read(familyProvider).valueOrNull?.devicesFor(widget.device.childId)
        .where((d) => d.id == widget.device.id).firstOrNull;
    final opening = device == null || device.awaitingRestart ? null : device.pinOpening;
    _openingEnds?.cancel();
    if (opening == null || opening.lockedAgainAt != null) return false;
    final openedAt = opening.openedAt, changedAt = _command?.ackedAt;
    if (openedAt == null || changedAt == null || !openedAt.isBefore(changedAt)) return false;
    final until = opening.openUntil;
    if (until == null) return true;
    final left = until.difference(DateTime.now().add(_serverAhead));
    if (left <= Duration.zero) return false;
    _openingEnds = Timer(left, () {
      if (mounted) setState(() => _openWithOldPin = false);
    });
    return true;
  }

  Future<void> _lookForOpening() async {
    try {
      ref.invalidate(familyProvider);
      await ref.read(familyProvider.future);
    } catch (_) {
      // What the app last knew decides.
    }
    if (mounted) setState(() => _openWithOldPin = _openNow());
  }

  /// Reads this request's own receipt. A failed read, "not found" included, leaves the outcome unknown.
  Future<void> _check() async {
    final id = _command?.id;
    if (id == null || !_open || _checking || !mounted) return;
    setState(() => _checking = true);
    DeviceCommand? receipt;
    try {
      final res = await ref.read(apiClientProvider).raw.get('/v1/devices/${widget.device.id}/commands/$id');
      _noteServerTime(res.headers);
      final raw = res.data is Map ? (res.data as Map)['command'] : null;
      if (raw is Map && raw['id'] == id) {
        receipt = DeviceCommand.fromJson({
          ...Map<String, dynamic>.from(raw),
          'deviceId': widget.device.id,
          if (raw['reason'] != null) 'result': {'reason': raw['reason']},
        });
      }
    } catch (_) {
      // Shown as unknown below; the parent can check again.
    }
    if (!mounted) return;
    _checking = false;
    // The parent may have moved on, or the live channel may have settled it, while this read was in flight.
    if (_command?.id != id || !_open) {
      setState(() {});
      return;
    }
    if (receipt == null) {
      setState(() => _checkFailed = true);
      return;
    }
    _settle(receipt);
    if (!_open) ref.invalidate(deviceCommandHistoryProvider(widget.device.id));
  }

  /// The live channel refreshes the recent list. A row for this request settles it at once; a missing one means nothing.
  void _onHistory(List<DeviceCommand> commands) {
    final current = _command;
    if (current == null) {
      if (!_mayAdopt || _sending) return;
      // Reopened while a request is still open: show it, rather than inviting a second one.
      final latest = commands.where((c) => c.type == resetPinCommand).firstOrNull;
      if (latest != null && resetPinStateOf(latest) == ResetPinState.waiting) setState(() => _follow(latest));
      return;
    }
    if (!_open) return;
    final row = commands.where((c) => c.id == current.id).firstOrNull;
    if (row != null && resetPinStateOf(row) != ResetPinState.waiting) _settle(row);
  }

  Future<void> _submit({required bool mfaEnabled}) async {
    if (_sending) return;
    final l10n = context.l10n;
    final pinError = resetPinProblem(l10n, _pin.text);
    final repeatError = pinError == null && normalizeDigits(_pin.text) != normalizeDigits(_repeat.text)
        ? l10n.resetPinMismatch
        : null;
    if (pinError != null || repeatError != null) {
      setState(() {
        _pinError = pinError;
        _repeatError = repeatError;
        _error = null;
      });
      // Focus also scrolls the field into view, which matters at large text sizes.
      (pinError != null ? _pinFocus : _repeatFocus).requestFocus();
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    final code = normalizeDigits(_code.text.trim());
    try {
      final res = await ref.read(apiClientProvider).raw.post('/v1/devices/${widget.device.id}/reset-pin', data: {
        'pin': normalizeDigits(_pin.text),
        'password': _password.text,
        if (mfaEnabled && code.isNotEmpty) 'mfaCode': code,
      });
      if (!mounted) return;
      _noteServerTime(res.headers);
      final command = Map<String, dynamic>.from((res.data as Map)['command'] as Map);
      for (final c in [_pin, _repeat, _password, _code]) {
        c.clear();
      }
      setState(() {
        _sending = false;
        _pinObscured = true;
        _passwordObscured = true;
        _follow(
          DeviceCommand.fromJson({...command, 'deviceId': widget.device.id, 'type': resetPinCommand}),
          serverNow: _serverTime(res.headers),
        );
      });
      ref.invalidate(deviceCommandHistoryProvider(widget.device.id));
    } catch (e) {
      if (!mounted) return;
      _code.clear(); // a code works once
      if (isMfaReenrollRequired(e)) {
        for (final c in [_pin, _repeat, _password]) {
          c.clear();
        }
        setState(() {
          _sending = false;
          _reenroll = true;
        });
        return;
      }
      setState(() {
        _sending = false;
        _error = resetPinErrorText(l10n, widget.device.effectiveName, e, formatTime: _formatTime);
      });
    }
  }

  void _noteServerTime(Headers headers) {
    final server = _serverTime(headers);
    if (server != null) _serverAhead = server.difference(DateTime.now());
  }

  static DateTime? _serverTime(Headers headers) {
    final value = headers.value('date');
    if (value == null) return null;
    try {
      return HttpDate.parse(value);
    } catch (_) {
      return null;
    }
  }

  String _formatTime(DateTime at) => phoneDayAndClock(context, at);

  void _tryAgain() {
    _stopTimers();
    setState(() {
      _command = null;
      _error = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    ref.watch(wsProvider);
    final supported = canResetPin(widget.device);
    if (supported) {
      ref.listen(deviceCommandHistoryProvider(widget.device.id), (_, next) {
        // While it reloads, the provider still carries the previous list, which may predate this request.
        if (next.isLoading) return;
        if (next.valueOrNull case final commands?) _onHistory(commands);
      });
    }
    ref.listen(familyProvider, (_, next) {
      if (_openWithOldPin && !next.isLoading) setState(() => _openWithOldPin = _openNow());
    });
    final mfaEnabled = ref.watch(familyProvider).valueOrNull?.parent.mfaEnabled == true;
    final noAuthenticator = supported && (_reenroll || hasNoAuthenticator(ref, mfaEnabled: mfaEnabled));
    return PopScope(
      canPop: !_sending,
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            key: const ValueKey('resetPinClose'),
            icon: const Icon(Icons.close),
            tooltip: l10n.close,
            onPressed: _sending ? null : () => Navigator.of(context).pop(),
          ),
        ),
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsetsDirectional.fromSTEB(AppSpace.lg, AppSpace.sm, AppSpace.lg, AppSpace.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  l10n.resetPinTitle(firstStrongIsolate(widget.device.effectiveName)),
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: AppSpace.md),
                if (!supported)
                  Text(l10n.resetPinNotSupported, key: const ValueKey('resetPinNotSupported'))
                else if (_command case final command?)
                  ..._status(context, command)
                else if (noAuthenticator) ...[
                  AuthenticatorNeededText(detail: l10n.resetPinAfterAuthenticator),
                  const SizedBox(height: AppSpace.lg),
                  SetUpAuthenticatorButton(onReturn: () => setState(() => _reenroll = false)),
                ] else
                  ..._form(context, mfaEnabled),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _status(BuildContext context, DeviceCommand command) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final state = resetPinStateOf(command);
    final unknown = state == ResetPinState.waiting && (_checkFailed || _pastExpiry);
    final detail = unknown
        ? null
        : switch (state) {
            ResetPinState.waiting => l10n.resetPinWaitingDetail,
            ResetPinState.notDelivered => l10n.resetPinNotDeliveredDetail,
            ResetPinState.unconfirmed => l10n.resetPinUnconfirmedDetail,
            ResetPinState.failed => commandRefusalText(
                l10n, resetPinCommand, firstStrongIsolate(widget.device.effectiveName), command.refusalReason,
                devicePlatform: widget.device.platform),
            ResetPinState.changed || ResetPinState.replaced => null,
          };
    final title = theme.textTheme.titleMedium!;
    final scaler = MediaQuery.textScalerOf(context);
    final canRetry = switch (state) {
      ResetPinState.failed || ResetPinState.notDelivered => true,
      _ => false,
    };
    return [
      Semantics(
        liveRegion: true,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // As tall as the title's first line, so the icon is centered on it and grows with the text.
            SizedBox(
              key: const ValueKey('resetPinIcon'),
              height: scaler.scale(title.fontSize!) * (title.height ?? 1.5),
              child: Center(
                child: Icon(
                  unknown ? Icons.help_outline : commandIcon(command),
                  size: scaler.scale(20),
                  color: unknown ? context.tokens.warn : commandColor(context, command),
                ),
              ),
            ),
            const SizedBox(width: AppSpace.sm),
            Expanded(
              child: Text(
                unknown ? l10n.resetPinUnknown : commandStatusText(l10n, command),
                key: const ValueKey('resetPinStatus'),
                style: title,
              ),
            ),
          ],
        ),
      ),
      if (detail != null) ...[
        const SizedBox(height: AppSpace.sm),
        Text(detail, key: const ValueKey('resetPinDetail')),
      ],
      if (_openWithOldPin) ..._stillOpen(context),
      const SizedBox(height: AppSpace.lg),
      if (unknown)
        FilledButton(
          key: const ValueKey('resetPinCheckAgain'),
          style: _wide,
          onPressed: _checking ? null : _check,
          child: Text(l10n.resetPinCheckAgain),
        )
      else if (state == ResetPinState.unconfirmed)
        // The text above says to try the new PIN on the phone first, so this is not called "Try again".
        OutlinedButton(
          key: const ValueKey('resetPinTryAgain'),
          style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
          onPressed: _tryAgain,
          child: Text(l10n.commandResetPin, textAlign: TextAlign.center),
        )
      else if (canRetry)
        FilledButton(
          key: const ValueKey('resetPinTryAgain'),
          style: _wide,
          onPressed: _tryAgain,
          child: Text(l10n.tryAgain),
        )
      else
        TextButton(
          style: TextButton.styleFrom(minimumSize: const Size.fromHeight(48)),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.close),
        ),
    ];
  }

  /// The normal Lock, with its normal answer in the bar below. The words go when the phone confirms it.
  List<Widget> _stillOpen(BuildContext context) {
    final l10n = context.l10n;
    final name = ref.watch(familyProvider).valueOrNull?.children
        .where((c) => c.id == widget.device.childId).firstOrNull?.displayName;
    if (name == null) return const [];
    return [
      const SizedBox(height: AppSpace.lg),
      Semantics(
        liveRegion: true,
        child: Text(l10n.resetPinStillOpen(firstStrongIsolate(name)), key: const ValueKey('resetPinStillOpen')),
      ),
      const SizedBox(height: AppSpace.md),
      FilledButton.icon(
        key: const ValueKey('resetPinLockNow'),
        style: _wide,
        onPressed: () => sendDeviceCommand(context, ref, widget.device, 'lock'),
        icon: const Icon(Icons.lock),
        label: Text(l10n.resetPinLockNow, textAlign: TextAlign.center),
      ),
    ];
  }

  static final _wide = FilledButton.styleFrom(minimumSize: const Size.fromHeight(48));

  List<Widget> _form(BuildContext context, bool mfaEnabled) {
    final l10n = context.l10n;
    final ready = !_sending &&
        _pin.text.isNotEmpty &&
        _repeat.text.isNotEmpty &&
        _password.text.isNotEmpty &&
        (!mfaEnabled || _code.text.trim().isNotEmpty);

    // The label stands on the field's border, so half of it reaches into the space above.
    final labelOverhang = MediaQuery.textScalerOf(context).scale(12) / 2;

    Widget field(
      String key,
      TextEditingController controller,
      String label, {
      String? helper,
      FocusNode? focusNode,
      String? error,
      bool secret = true,
      Widget? toggle,
      bool digits = false,
      int? maxLength,
      bool last = false,
      bool fitLabel = false,
      double gap = AppSpace.lg,
    }) {
      Widget buildInput(String? labelInField) => TextField(
            key: ValueKey(key),
            controller: controller,
            focusNode: focusNode,
            readOnly: _sending,
            obscureText: secret,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: digits ? TextInputType.number : null,
            inputFormatters: maxLength == null ? null : [LengthLimitingTextInputFormatter(maxLength)],
            textInputAction: last ? TextInputAction.done : TextInputAction.next,
            onSubmitted: last && ready ? (_) => _submit(mfaEnabled: mfaEnabled) : null,
            decoration: InputDecoration(
              labelText: labelInField,
              // Inside the empty field, "Repeat the new PIN" is cut off at 320 px and 200% text.
              floatingLabelBehavior: fitLabel ? FloatingLabelBehavior.auto : FloatingLabelBehavior.always,
              helperText: helper,
              helperMaxLines: 3,
              errorText: error,
              errorMaxLines: 3,
              suffixIcon: toggle,
              border: const OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() {
              _mayAdopt = false;
              _pinError = null;
              _repeatError = null;
              _error = null;
            }),
          );
      return Padding(
        padding: EdgeInsets.only(top: gap + labelOverhang),
        child: fitLabel
            ? FittingLabel(
                label: label,
                iconsInField: toggle != null ? 1 : 0,
                builder: (_, labelInField) => buildInput(labelInField),
              )
            : buildInput(label),
      );
    }

    return [
      Text(l10n.resetPinIntro),
      field(
        'resetPinNew',
        _pin,
        l10n.resetPinNew,
        gap: AppSpace.xl,
        focusNode: _pinFocus,
        helper: l10n.resetPinRule,
        error: _pinError,
        secret: _pinObscured,
        toggle: IconButton(
          key: const ValueKey('resetPinToggle'),
          tooltip: _pinObscured ? l10n.showPin : l10n.hidePin,
          icon: Icon(_pinObscured ? Icons.visibility : Icons.visibility_off),
          onPressed: () => setState(() => _pinObscured = !_pinObscured),
        ),
        digits: true,
        maxLength: 8,
      ),
      field(
        'resetPinRepeat',
        _repeat,
        l10n.resetPinRepeat,
        focusNode: _repeatFocus,
        error: _repeatError,
        digits: true,
        maxLength: 8,
      ),
      const SizedBox(height: AppSpace.lg),
      Text(l10n.resetPinProof, style: Theme.of(context).textTheme.titleSmall),
      field(
        'resetPinPassword',
        _password,
        l10n.accountPasswordLabel,
        helper: _error != null ? null : l10n.accountPasswordNotPin,
        fitLabel: true,
        secret: _passwordObscured,
        toggle: IconButton(
          key: const ValueKey('resetPinTogglePassword'),
          tooltip: _passwordObscured ? l10n.showPassword : l10n.hidePassword,
          icon: Icon(_passwordObscured ? Icons.visibility : Icons.visibility_off),
          onPressed: () => setState(() => _passwordObscured = !_passwordObscured),
        ),
        last: !mfaEnabled,
      ),
      if (mfaEnabled) field('resetPinCode', _code, l10n.mfaReauthCode, secret: false, digits: true, last: true),
      if (_error case final error?) ...[
        const SizedBox(height: AppSpace.md),
        Semantics(
          liveRegion: true,
          child: Text(error, key: const ValueKey('resetPinError'), style: TextStyle(color: context.tokens.danger)),
        ),
      ],
      // iOS may hold a push back until the app is opened, and the request ends after 15 minutes.
      if (widget.device.platform == 'ios') ...[
        const SizedBox(height: AppSpace.lg),
        Text(l10n.resetPinOpenIphone(l10n.commandResetPin), key: const ValueKey('resetPinOpenIphone')),
      ],
      const SizedBox(height: AppSpace.lg),
      FilledButton(
        key: const ValueKey('resetPinSend'),
        style: _wide,
        onPressed: ready ? () => _submit(mfaEnabled: mfaEnabled) : null,
        child: _sending
            ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
            : Text(l10n.commandResetPin, textAlign: TextAlign.center),
      ),
    ];
  }
}
