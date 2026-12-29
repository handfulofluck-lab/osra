import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/auth_provider.dart';
import '../../providers/world_class_provider.dart';
import '../../api/models.dart' show DigestRecipientStatus;
import '../../api/permission_errors.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/error_retry_view.dart';
import '../../widgets/field_question.dart';
import '../../widgets/leave_unsaved.dart';
import 'timezone_catalog.dart';
import 'timezone_picker_sheet.dart';
import 'timezone_question.dart';

/// Feature #5: digest notification preferences — daily/weekly email and push
/// switches, removable recipient email chips (R-ID-10), plus a dev 'send now'
/// button that renders the digest in-app (the test build has no SMTP — see SPEC).
///
/// Roadmap 2.7 (osra-security#2): a recipient that is not a parent of the family
/// receives nothing until it uses the confirmation link mailed to it, so the
/// screen marks each address `confirmed` or `pending` and says when a
/// confirmation was sent.
class DigestPrefsScreen extends ConsumerStatefulWidget {
  const DigestPrefsScreen({super.key});

  @override
  ConsumerState<DigestPrefsScreen> createState() => _DigestPrefsScreenState();
}

class _DigestPrefsScreenState extends ConsumerState<DigestPrefsScreen> {
  bool _daily = false;
  bool _weekly = false;
  bool _push = true;
  final _emailInput = TextEditingController();
  List<String> _emailsList = [];
  String? _emailError;
  bool _initialized = false;

  /// What the server holds: the choices as loaded, or as the last save answered them.
  _DigestChoices? _saved;
  bool _saving = false;
  bool _sending = false;
  /// Per-address confirmation state from the server (roadmap 2.7): a pending address
  /// receives no digest until its link is used.
  List<DigestRecipientStatus> _recipients = const [];
  // ADR-0020 / #101: the family's timezone decides the local hour the digest is sent at.
  String? _timezone;
  bool _timezoneSaving = false;

  static final RegExp _emailPattern = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

  /// The fixed local send hour (see `digestPrefsSendHour`); shown as its own
  /// field so the explanation and this value are no longer one run-on line.
  static const _sendHour = '18:00';

  @override
  void dispose() {
    _emailInput.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _loadTimezone();
  }

  Future<void> _loadTimezone() async {
    try {
      final res = await ref.read(apiClientProvider).raw.get('/v1/family/me');
      final family = (res.data is Map ? res.data['family'] : null);
      final tz = family is Map ? family['timezone']?.toString() : null;
      if (mounted) {
        setState(() => _timezone = (tz != null && tz.isNotEmpty) ? tz : defaultDeviceTimezone());
      }
    } catch (e) {
      logParentError(e);
      if (mounted && _timezone == null) {
        setState(() => _timezone = defaultDeviceTimezone());
      }
    }
  }

  Future<void> _saveTimezone(String tz) async {
    final previous = _timezone;
    setState(() {
      _timezone = tz;
      _timezoneSaving = true;
    });
    try {
      final saved = await saveFamilyTimeZone(context, ref.read(apiClientProvider), tz);
      if (!saved) {
        if (mounted) setState(() => _timezone = previous);
      } else if (mounted) {
        final lang = Localizations.localeOf(context).languageCode;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.l10n.digestPrefsTimezoneSet(formatTimezoneLabel(tz, languageCode: lang)))),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _timezone = previous);
        showErrorSnackBar(
          context,
          friendlyErrorText(context.l10n, e, () => context.l10n.digestPrefsTimezoneFailed),
          onRetry: () => _saveTimezone(tz),
        );
      }
    } finally {
      if (mounted) setState(() => _timezoneSaving = false);
    }
  }

  Future<void> _pickTimezone() async {
    final l10n = context.l10n;
    final options = orderedTimezones(_timezone ?? defaultDeviceTimezone());
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => TimezonePickerSheet(
        title: l10n.digestPrefsTimezonePickerTitle,
        searchHint: l10n.digestPrefsTimezoneSearchHint,
        emptyText: l10n.digestPrefsTimezoneEmpty,
        currentId: _timezone,
        options: options,
      ),
    );
    if (picked != null && picked != _timezone && mounted) {
      await _saveTimezone(picked);
    }
  }

  _DigestChoices get _chosen => _DigestChoices(_daily, _weekly, _push, _emailsList);

  /// #2550: leaving now would lose a switch, an address, or an address that is still in the field.
  bool get _unsaved {
    final saved = _saved;
    return saved != null && (!_chosen.sameAs(saved) || _emailInput.text.trim().isNotEmpty);
  }

  void _discard() {
    final saved = _saved!;
    setState(() {
      _daily = saved.daily;
      _weekly = saved.weekly;
      _push = saved.push;
      _emailsList = saved.emails;
      _emailInput.clear();
      _emailError = null;
    });
  }

  bool _addPendingEmail() {
    final candidate = _emailInput.text.trim();
    if (candidate.isEmpty) {
      if (_emailError != null) setState(() => _emailError = null);
      return true;
    }
    if (!_emailPattern.hasMatch(candidate)) {
      setState(() => _emailError = context.l10n.authEmailInvalid);
      return false;
    }
    final lower = candidate.toLowerCase();
    setState(() {
      if (!_emailsList.any((e) => e.toLowerCase() == lower)) {
        _emailsList = [..._emailsList, candidate];
      }
      _emailInput.clear();
      _emailError = null;
    });
    return true;
  }

  Future<void> _save() async {
    if (!_addPendingEmail()) return;
    final sent = _chosen;
    setState(() => _saving = true);
    try {
      final res = await ref.read(apiClientProvider).raw.put('/v1/digests/prefs', data: {
        'dailyEmail': sent.daily,
        'weeklyEmail': sent.weekly,
        'pushEnabled': sent.push,
        'emails': sent.emails,
      });
      // The PUT answers each address `confirmed` or `pending` (roadmap 2.7); take that answer, so a
      // freshly added address shows that its confirmation was sent without a reload.
      final data = res.data is Map ? Map<String, dynamic>.from(res.data as Map) : const <String, dynamic>{};
      final recipients = [
        for (final r in (data['recipients'] is List ? data['recipients'] as List : const []))
          if (r is Map) DigestRecipientStatus.fromJson(Map<String, dynamic>.from(r)),
      ];
      if (mounted && recipients.isNotEmpty) setState(() => _recipients = recipients);
      if (!mounted) return;
      ref.invalidate(digestPrefsProvider);
      if (!sent.isHeldBy(data)) {
        // #2550: the server took the request but holds another value, so nothing may say "saved".
        showErrorSnackBar(context, context.l10n.saveFailedServer, onRetry: _save);
      } else {
        _saved = sent;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.l10n.digestPrefsSaved)));
      }
    } catch (e) {
      if (mounted) {
        showErrorSnackBar(
          context,
          friendlyErrorText(context.l10n, e, () => context.l10n.digestPrefsSaveFailed),
          onRetry: _save,
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _sendNow() async {
    setState(() => _sending = true);
    try {
      final res = await ref.read(apiClientProvider).raw.post('/v1/digests/send-now');
      final data = res.data is Map ? Map<String, dynamic>.from(res.data as Map) : const <String, dynamic>{};
      final digests = data['digests'] is List ? data['digests'] as List : const [];
      final buffer = StringBuffer();
      for (final d in digests) {
        if (d is! Map) continue;
        final name = d['displayName']?.toString() ?? context.l10n.digestPrefsChildFallback;
        buffer.writeln('# $name');
        buffer.writeln(d['markdown']?.toString() ?? '');
        buffer.writeln();
      }
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text(context.l10n.digestPrefsTestTitle),
          content: SelectableText(
            buffer.toString().trim().isEmpty ? ctx.l10n.digestPrefsNoDigests : buffer.toString().trim(),
            key: const ValueKey('digestMarkdown'),
          ),
          actions: [TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(ctx.l10n.digestPrefsClose))],
        ),
      );
    } on DioException catch (e) {
      if (mounted) {
        showErrorSnackBar(
          context,
          friendlyErrorText(context.l10n, e, () => context.l10n.digestPrefsSendFailed),
          onRetry: _sendNow,
        );
      }
    } catch (e) {
      if (mounted) {
        showErrorSnackBar(
          context,
          friendlyErrorText(context.l10n, e, () => context.l10n.digestPrefsSendFailed),
          onRetry: _sendNow,
        );
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(digestPrefsProvider);
    final l10n = context.l10n;
    return LeaveUnsavedGuard(
      unsaved: _unsaved && !_saving,
      onDiscard: _discard,
      child: Scaffold(
      appBar: AppBar(title: Text(context.l10n.digestPrefsTitle)),
      body: prefs.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorRetryView(
          message: friendlyErrorText(l10n, e, () => l10n.digestPrefsLoadFailed),
          onRetry: () => ref.invalidate(digestPrefsProvider),
        ),
        data: (data) {
          // NOTE: copy server state into the editors once, then edit locally.
          if (!_initialized) {
            _daily = data.dailyEmail;
            _weekly = data.weeklyEmail;
            _push = data.pushEnabled;
            _emailsList = List<String>.from(data.emails);
            _recipients = data.recipients;
            _saved = _chosen;
            _initialized = true;
          }
          return ListView(
            padding: const EdgeInsets.all(AppSpace.lg),
            children: [
              SwitchListTile(
                title: Text(l10n.digestPrefsDailyTitle),
                subtitle: Text(l10n.digestPrefsDailyBody),
                value: _daily,
                onChanged: (v) => setState(() => _daily = v),
              ),
              SwitchListTile(
                title: Text(l10n.digestPrefsWeeklyTitle),
                subtitle: Text(l10n.digestPrefsWeeklyBody),
                value: _weekly,
                onChanged: (v) => setState(() => _weekly = v),
              ),
              SwitchListTile(
                title: Text(l10n.digestPrefsPushTitle),
                subtitle: Text(l10n.digestPrefsPushBody),
                value: _push,
                onChanged: (v) => setState(() => _push = v),
              ),
              const SizedBox(height: AppSpace.md),
              Text(l10n.digestPrefsEmailsLabel, style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: AppSpace.xs),
              Text(l10n.digestPrefsEmailsHelper, style: Theme.of(context).textTheme.bodySmall),
              if (_emailsList.isNotEmpty) ...[
                const SizedBox(height: AppSpace.sm),
                Wrap(
                  key: const ValueKey('digestEmailChips'),
                  spacing: AppSpace.sm,
                  runSpacing: AppSpace.xs,
                  children: [
                    for (final email in _emailsList)
                      _DigestEmailChip(
                        key: ValueKey('digestEmailChip-$email'),
                        email: email,
                        onDeleted: () => setState(() {
                          _emailsList = _emailsList.where((e) => e != email).toList();
                        }),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: AppSpace.sm),
              FieldQuestion(
                text: l10n.familyEnterEmail,
                child: TextField(
                  key: const ValueKey('digestEmailAddInput'),
                  controller: _emailInput,
                  keyboardType: TextInputType.emailAddress,
                  textInputAction: TextInputAction.done,
                  // Typing an address is a change too, so Save wakes up.
                  onChanged: (_) => setState(() => _emailError = null),
                  onSubmitted: (_) => _addPendingEmail(),
                  decoration: InputDecoration(
                    errorText: _emailError,
                    errorMaxLines: 2,
                    border: const OutlineInputBorder(),
                    suffixIcon: IconButton(
                      key: const ValueKey('digestEmailAddButton'),
                      icon: const Icon(Icons.add),
                      tooltip: l10n.digestPrefsAddEmail,
                      onPressed: _addPendingEmail,
                    ),
                  ),
                ),
              ),
              // Roadmap 2.7: an address that is not a parent of the family is not a recipient yet.
              // A pending one says the confirmation went out; an `unsent` one says it did not and to save
              // again — so neither ever looks like an address that will actually be mailed.
              if (_recipients.isNotEmpty) ...[
                const SizedBox(height: AppSpace.sm),
                for (final r in _recipients)
                  Padding(
                    key: ValueKey('digestRecipient-${r.email}'),
                    padding: const EdgeInsets.symmetric(vertical: AppSpace.xs),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          r.isConfirmed
                              ? Icons.check_circle
                              : (r.isUnsent ? Icons.error_outline : Icons.schedule),
                          size: 18,
                          color: r.isConfirmed
                              ? context.tokens.ok
                              : (r.isUnsent ? context.tokens.danger : context.tokens.warn),
                        ),
                        const SizedBox(width: AppSpace.sm),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(ltrIsolateEmail(r.email), style: Theme.of(context).textTheme.bodyMedium),
                              if (r.isUnsent)
                                Text(
                                  l10n.digestPrefsNotSent,
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodySmall
                                      ?.copyWith(color: context.tokens.danger),
                                )
                              else if (r.isLimited)
                                Text(
                                  l10n.digestPrefsConfirmationLimited,
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodySmall
                                      ?.copyWith(color: context.tokens.warn),
                                )
                              else if (r.isPending)
                                Text(
                                  l10n.digestPrefsConfirmationSent,
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodySmall
                                      ?.copyWith(color: context.tokens.warn),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
              const SizedBox(height: AppSpace.lg),
              // ADR-0020: the family's local hour. A parent who picks a zone here owns it: the API marks
              // the source as `parent`, and no device login can move it again (#101, #105).
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(AppSpace.md),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(l10n.digestPrefsTimezoneTitle, style: Theme.of(context).textTheme.titleSmall),
                      const SizedBox(height: AppSpace.xs),
                      // The explanation, the fixed send hour and the zone are
                      // three separate fields — the old single line crammed
                      // "18:00" and the saving suffix into the explanation.
                      Text(l10n.digestPrefsSendHour, style: Theme.of(context).textTheme.bodySmall),
                      const SizedBox(height: AppSpace.sm),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Text(l10n.digestPrefsSendHourLabel, style: Theme.of(context).textTheme.bodySmall),
                          ),
                          const SizedBox(width: AppSpace.md),
                          Expanded(
                            child: Text(
                              _sendHour,
                              style: Theme.of(context).textTheme.bodyMedium,
                              textAlign: TextAlign.end,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: AppSpace.sm),
                      if (_timezone == null) ...[
                        Text(l10n.digestPrefsTimezoneLoading, style: Theme.of(context).textTheme.bodySmall),
                        const SizedBox(height: AppSpace.sm),
                      ],
                      InkWell(
                        key: const ValueKey('digestTimezone'),
                        onTap: _timezoneSaving ? null : _pickTimezone,
                        borderRadius: BorderRadius.circular(4),
                        child: InputDecorator(
                          decoration: InputDecoration(
                            border: const OutlineInputBorder(),
                            labelText: l10n.digestPrefsTimezoneLabel,
                            suffixIcon: const Icon(Icons.arrow_drop_down),
                          ),
                          child: Text(
                            formatTimezoneLabel(
                              _timezone ?? defaultDeviceTimezone(),
                              languageCode: Localizations.localeOf(context).languageCode,
                            ),
                            maxLines: 2,
                          ),
                        ),
                      ),
                      if (_timezoneSaving) ...[
                        const SizedBox(height: AppSpace.xs),
                        Text(l10n.digestPrefsSavingSuffix, style: Theme.of(context).textTheme.bodySmall),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: AppSpace.lg),
              FilledButton.icon(
                // An address that got no mail says "save again", so Save stays there for it.
                onPressed: _saving || !(_unsaved || _recipients.any((r) => r.isUnsent)) ? null : _save,
                icon: const Icon(Icons.save),
                label: Text(_saving ? l10n.digestPrefsSaving : l10n.digestPrefsSave),
              ),
              const SizedBox(height: AppSpace.sm),
              OutlinedButton.icon(
                onPressed: _sending ? null : _sendNow,
                icon: const Icon(Icons.send),
                label: Text(_sending ? l10n.digestPrefsRendering : l10n.digestPrefsSendNow),
              ),
            ],
          );
        },
      ),
      ),
    );
  }
}

/// The choices that Save sends.
@immutable
class _DigestChoices {
  _DigestChoices(this.daily, this.weekly, this.push, List<String> emails) : emails = List.unmodifiable(emails);

  final bool daily;
  final bool weekly;
  final bool push;
  final List<String> emails;

  bool sameAs(_DigestChoices other) =>
      daily == other.daily && weekly == other.weekly && push == other.push && setEquals(_addresses, other._addresses);

  Set<String> get _addresses => {for (final e in emails) e.toLowerCase()};

  /// Whether the server's answer to the save holds these choices.
  bool isHeldBy(Map<String, dynamic> answer) =>
      answer['dailyEmail'] == daily &&
      answer['weeklyEmail'] == weekly &&
      answer['pushEnabled'] == push &&
      setEquals({
        for (final e in answer['emails'] is List ? answer['emails'] as List : const []) '$e'.toLowerCase(),
      }, _addresses);
}

/// A removable email chip whose address wraps across lines at 320 px / 200 %
/// text scale (`#902` Arabic Language Bureau finding: Material `InputChip` locks
/// its label to one line and clips the address mid-word).
class _DigestEmailChip extends StatelessWidget {
  const _DigestEmailChip({
    super.key,
    required this.email,
    required this.onDeleted,
  });

  final String email;
  final VoidCallback onDeleted;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Material(
      color: tokens.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.sm),
        side: BorderSide(color: tokens.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(AppSpace.sm, AppSpace.xs, 0, AppSpace.xs),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                ltrIsolateEmail(email),
                softWrap: true,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
            IconButton(
              key: ValueKey('digestEmailRemove-$email'),
              icon: const Icon(Icons.close, size: 18),
              tooltip: MaterialLocalizations.of(context).deleteButtonTooltip,
              onPressed: onDeleted,
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
      ),
    );
  }
}
