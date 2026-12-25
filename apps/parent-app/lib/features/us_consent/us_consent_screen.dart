import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../../api/permission_errors.dart';
import '../../core/digits.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/error_retry_view.dart';
import '../plan/plan_screen.dart';
import 'us_consent.dart';

/// The owner's consent for a US child under 13 (#1477): the notice, the payment, and the wait for our email.
/// Closes with `true` once the server says it is complete.
class UsConsentScreen extends ConsumerStatefulWidget {
  const UsConsentScreen({super.key, required this.childId});

  final String childId;

  @override
  ConsumerState<UsConsentScreen> createState() => _UsConsentScreenState();
}

class _UsConsentScreenState extends ConsumerState<UsConsentScreen> {
  UsConsentStatus? _status;
  UsConsentNotice? _notice;
  Object? _loadError;
  String? _message;
  bool _changed = false;
  bool _ticked = false;
  bool _busy = false;
  Timer? _poll;

  Dio get _api => ref.read(apiClientProvider).raw;
  String get _path => usConsentPath(widget.childId);

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    // The payment is made on another screen, and the server confirms it on its own time.
    _poll = Timer.periodic(const Duration(seconds: 5), (_) {
      final state = _status?.state;
      if (state == UsConsentState.waitingForPayment || state == UsConsentState.confirming) unawaited(_refresh());
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loadError = null;
      _notice = null;
      _ticked = false;
    });
    try {
      final status = UsConsentStatus.fromJson((await _api.get<Object?>(_path)).data);
      final reading = status.state == UsConsentState.notStarted || status.state == UsConsentState.opened;
      final notice = reading ? UsConsentNotice.fromJson((await _api.post<Object?>(_path)).data) : null;
      if (status.state == null) throw const FormatException('us consent state');
      if (!mounted) return;
      setState(() {
        _status = status;
        _notice = notice;
      });
    } catch (error) {
      if (mounted) setState(() => _loadError = error);
    }
  }

  /// A failed read changes nothing on the screen: the next one comes in seconds.
  Future<void> _refresh() async {
    try {
      final status = UsConsentStatus.fromJson((await _api.get<Object?>(_path)).data);
      if (mounted && status.state != null && _notice == null) setState(() => _status = status);
    } catch (_) {}
  }

  Future<void> _agree(UsConsentNotice notice) async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final res = await _api.post<Object?>('$_path/agree', data: {'noticeHash': notice.hash, 'agreed': true});
      final status = UsConsentStatus.fromJson(res.data);
      if (!mounted) return;
      setState(() {
        _status = status;
        _notice = null;
        _busy = false;
      });
      if (status.state == UsConsentState.waitingForPayment) await _openPlan();
    } catch (error) {
      if (!mounted) return;
      final changed = _codeOf(error) == 'notice_changed';
      setState(() {
        _busy = false;
        _message = _errorText(error);
        _changed = changed;
      });
      if (changed) await _load();
    }
  }

  Future<void> _openPlan() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const PlanScreen()));
    await _refresh();
  }

  static String? _codeOf(Object error) {
    final body = error is DioException ? error.response?.data : null;
    return body is Map && body['error'] is String ? body['error'] as String : null;
  }

  String _errorText(Object error) {
    final l10n = context.l10n;
    return switch (_codeOf(error)) {
      'notice_changed' => l10n.usConsentChanged,
      'notice_email_failed' => l10n.usConsentEmailFailed,
      'email_verification_required' => l10n.usConsentConfirmEmail,
      'owner_role_required' => l10n.usConsentOwnerOnly,
      'consent_step_unavailable' => l10n.childNotAvailableYet,
      _ => friendlyErrorText(l10n, error, () => l10n.usConsentLoadFailed),
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final notice = _notice;
    final status = _status;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.usConsentTitle)),
      body: SafeArea(
        child: switch (_loadError) {
          final error? => ErrorRetryView(
              key: const ValueKey('usConsentError'),
              message: _errorText(error),
              onRetry: () => unawaited(_load()),
            ),
          null when notice != null => _NoticeView(
              notice: notice,
              message: _message,
              changed: _changed,
              ticked: _ticked,
              busy: _busy,
              onTick: (value) => setState(() => _ticked = value),
              onAgree: () => unawaited(_agree(notice)),
            ),
          null when status != null => _step(status),
          null => const Center(child: CircularProgressIndicator()),
        },
      ),
    );
  }

  Widget _step(UsConsentStatus status) {
    final l10n = context.l10n;
    final next = status.nextPaymentAt;
    final text = switch (status.state) {
      UsConsentState.waitingForPayment => l10n.usConsentPay,
      UsConsentState.waitingForNextPayment when next != null =>
        l10n.usConsentNextPayment(normalizeDigits(DateFormat.yMMMMd(context.localeName).format(next))),
      UsConsentState.waitingForNextPayment => l10n.usConsentNextPaymentNoDate,
      UsConsentState.complete => l10n.usConsentDone,
      _ => l10n.usConsentConfirming,
    };
    return ListView(
      padding: const EdgeInsets.all(AppSpace.lg),
      children: [
        if (status.state == UsConsentState.confirming) ...[
          const Center(child: CircularProgressIndicator()),
          const SizedBox(height: AppSpace.lg),
        ],
        Semantics(
          liveRegion: true,
          child: Text(text, key: const ValueKey('usConsentStep'), style: Theme.of(context).textTheme.bodyLarge),
        ),
        const SizedBox(height: AppSpace.lg),
        if (status.state == UsConsentState.waitingForPayment)
          FilledButton(
            key: const ValueKey('usConsentPay'),
            onPressed: () => unawaited(_openPlan()),
            child: Text(l10n.usConsentPayButton, textAlign: TextAlign.center),
          ),
        if (status.state == UsConsentState.complete)
          FilledButton(
            key: const ValueKey('usConsentPair'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.usConsentPair, textAlign: TextAlign.center),
          ),
      ],
    );
  }
}

/// The notice as signed. It is English in every language of the app, so it always reads left to right.
class _NoticeView extends StatelessWidget {
  const _NoticeView({
    required this.notice,
    required this.message,
    required this.changed,
    required this.ticked,
    required this.busy,
    required this.onTick,
    required this.onAgree,
  });

  final UsConsentNotice notice;
  final String? message;

  /// The text is a new one, so [message] stands above it. Any other message stands by the button that failed.
  final bool changed;
  final bool ticked;
  final bool busy;
  final ValueChanged<bool> onTick;
  final VoidCallback onAgree;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final error = message;
    return ListView(
      key: const ValueKey('usConsentNotice'),
      padding: const EdgeInsets.all(AppSpace.lg),
      children: [
        if (error != null && changed) ...[_Message(error), const SizedBox(height: AppSpace.lg)],
        _english(context, [
          Semantics(header: true, child: Text(notice.title, style: text.titleLarge)),
          const SizedBox(height: AppSpace.md),
          for (final block in notice.blocks) ..._block(context, block),
          const SizedBox(height: AppSpace.sm),
          CheckboxListTile(
            key: const ValueKey('usConsentTick'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: ticked,
            onChanged: busy ? null : (value) => onTick(value ?? false),
            title: Text(notice.tick),
          ),
        ]),
        if (error != null && !changed) ...[const SizedBox(height: AppSpace.sm), _Message(error)],
        const SizedBox(height: AppSpace.md),
        _english(context, [
          FilledButton(
            key: const ValueKey('usConsentAgree'),
            onPressed: ticked && !busy ? onAgree : null,
            child: Text(notice.agree, textAlign: TextAlign.center),
          ),
          const SizedBox(height: AppSpace.sm),
          OutlinedButton(
            key: const ValueKey('usConsentDecline'),
            onPressed: busy ? null : () => Navigator.of(context).pop(false),
            child: Text(notice.decline, textAlign: TextAlign.center),
          ),
        ]),
      ],
    );
  }

  static Widget _english(BuildContext context, List<Widget> children) => Localizations.override(
        context: context,
        locale: const Locale('en'),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
        ),
      );

  List<Widget> _block(BuildContext context, NoticeBlock block) {
    final text = Theme.of(context).textTheme;
    const gap = SizedBox(height: AppSpace.md);
    return switch (block) {
      NoticeHeading() => [
          const SizedBox(height: AppSpace.sm),
          Semantics(header: true, child: Text(block.text, style: text.titleMedium)),
          const SizedBox(height: AppSpace.xs),
        ],
      NoticeParagraph() => [Text(block.text, style: text.bodyMedium), gap],
      NoticeList() => [
          for (final (i, item) in block.items.indexed)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpace.xs),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(block.ordered ? '${i + 1}.' : '•', style: text.bodyMedium),
                  const SizedBox(width: AppSpace.sm),
                  Expanded(child: Text(item, style: text.bodyMedium)),
                ],
              ),
            ),
          gap,
        ],
      // Three columns don't fit a phone with large letters, so each row is a card of its own.
      NoticeTable() => [
          for (final row in block.rows)
            Card(
              margin: const EdgeInsets.only(bottom: AppSpace.sm),
              child: Padding(
                padding: const EdgeInsets.all(AppSpace.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (i, cell) in row.indexed)
                      Padding(
                        padding: EdgeInsets.only(top: i == 0 ? 0 : AppSpace.xs),
                        child: i == 0
                            ? Text(cell, style: text.titleSmall)
                            : Text.rich(TextSpan(children: [
                                if (i < block.columns.length)
                                  TextSpan(text: '${block.columns[i]}: ', style: text.labelLarge),
                                TextSpan(text: cell),
                              ]), style: text.bodyMedium),
                      ),
                  ],
                ),
              ),
            ),
          gap,
        ],
    };
  }
}

class _Message extends StatelessWidget {
  const _Message(this.message);

  final String message;

  @override
  Widget build(BuildContext context) => Semantics(
        liveRegion: true,
        child: Text(message, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: context.tokens.danger)),
      );
}
