import 'package:dio/dio.dart' show DioException;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../api/permission_errors.dart' show friendlyErrorText, saveErrorText;
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart' show apiClientProvider, authProvider;
import '../../theme/app_tokens.dart';

const aiLearningRoute = '/settings/privacy/ai-learning';

/// The signed words of Approval 2 (legal pack, Schedule 3, section 3.4), as the server sends them. The app carries
/// none of them and never changes one. A copy with a missing part can't be shown or agreed to.
class AiLearningCopy {
  const AiLearningCopy({
    required this.noticeVersion,
    required this.locale,
    required this.title,
    required this.paragraphs,
    required this.checkbox,
    required this.consentButton,
    required this.declineButton,
    required this.withdrawalRoute,
  });

  final String noticeVersion;
  final String locale;
  final String title;
  final List<String> paragraphs;
  final String checkbox;
  final String consentButton;
  final String declineButton;
  final String withdrawalRoute;

  static const _paragraphKeys = [
    'expandedNotice',
    'trainingContent',
    'purposes',
    'processingAndProviders',
    'deIdentification',
    'retentionAndModels',
    'otherPeopleAndLimitations',
  ];

  factory AiLearningCopy.fromJson(Map<String, dynamic> json) {
    String part(String key) {
      final value = json[key];
      if (value is String && value.trim().isNotEmpty) return value;
      throw FormatException('approval 2 copy without $key');
    }

    return AiLearningCopy(
      noticeVersion: part('noticeVersion'),
      locale: part('locale'),
      title: part('screenTitle'),
      paragraphs: [for (final key in _paragraphKeys) part(key)],
      checkbox: part('checkboxWording'),
      consentButton: part('consentButton'),
      declineButton: part('declineButton'),
      withdrawalRoute: part('withdrawalRoute'),
    );
  }

  TextDirection get direction => const {'ar', 'ur'}.contains(locale) ? TextDirection.rtl : TextDirection.ltr;
}

/// `GET /v1/me/consents/approval2`. [state] is null until the parent has made a choice.
class AiLearning {
  const AiLearning({
    required this.offered,
    required this.state,
    required this.copy,
    this.collecting = false,
    this.revision,
    this.earlierYes,
  });

  final bool offered;

  /// Whether the server has opened message collection for AI learning. Defaults fail-safe `false` so a saved
  /// yes is shown as waiting rather than active collection until the server explicitly reports `true`.
  final bool collecting;
  final String? state;
  final AiLearningCopy copy;

  /// The server's revision token for this parent's newest choice. Sent back on `consent` so a late yes cannot
  /// overwrite a newer choice (server answers `409 approval2_changed`).
  final String? revision;

  /// The text version of a yes to the retired short box, or null. It is no yes to [copy]: it can only be turned off.
  final String? earlierYes;

  /// A yes that is in force, or waits for a further check. Both can be taken back at any time.
  bool get active => state == 'consented' || state == 'pending_verification';

  /// The row in Settings. An active yes stays reachable after the offer has ended.
  bool get visible => offered || canTurnOff;

  bool get canTurnOff => active || earlierYes != null;

  /// The one automatic question, at the end of the setup.
  bool get shouldAsk => offered && state == null && earlierYes == null;

  factory AiLearning.fromJson(Map<String, dynamic> json) {
    final current = json['current'];
    final state = current is Map ? current['effectiveState'] : null;
    final earlier = json['earlierYes'];
    final earlierVersion = earlier is Map ? earlier['textVersion'] : null;
    final revision = json['revision'];
    return AiLearning(
      offered: json['offered'] == true,
      collecting: json['collecting'] == true,
      state: state is String ? state : null,
      copy: AiLearningCopy.fromJson(Map<String, dynamic>.from(json['copy'] as Map)),
      revision: revision is String && revision.isNotEmpty ? revision : null,
      earlierYes: earlierVersion is String ? earlierVersion : null,
    );
  }
}

final aiLearningProvider = FutureProvider.autoDispose.family<AiLearning, String>((ref, locale) async {
  final res = await ref.read(apiClientProvider).raw.get('/v1/me/consents/approval2', queryParameters: {'locale': locale});
  final data = res.data;
  if (data is! Map || data['copy'] is! Map) throw const FormatException('approval 2 answer without its copy');
  return AiLearning.fromJson(Map<String, dynamic>.from(data));
});

String aiLearningLocale(BuildContext context) => Localizations.localeOf(context).languageCode;

/// Settings → Privacy → AI Model Learning, and once at the end of the setup. A separate screen after Approval 1: the
/// box starts unticked, both buttons look the same, and a parent may leave without a choice.
class AiLearningScreen extends ConsumerStatefulWidget {
  const AiLearningScreen({super.key, this.fromSetup = false});

  final bool fromSetup;

  @override
  ConsumerState<AiLearningScreen> createState() => _AiLearningScreenState();
}

class _AiLearningScreenState extends ConsumerState<AiLearningScreen> {
  bool _ticked = false;
  bool _tickMissing = false;
  bool _saving = false;
  String? _error;
  final _tickLine = GlobalKey();

  /// At a large text size the button is a screen or more below the box, so the line has to come to the parent.
  void _showTickLine() {
    setState(() => _tickMissing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final line = _tickLine.currentContext;
      if (line == null || !line.mounted) return;
      Scrollable.ensureVisible(
        line,
        duration: MediaQuery.of(line).disableAnimations ? Duration.zero : const Duration(milliseconds: 250),
      );
    });
  }

  Future<void> _choose(AiLearning data, String action) async {
    final l10n = context.l10n;
    if (_saving) return;
    if (action == 'consent' && !_ticked) {
      _showTickLine();
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final provider = aiLearningProvider(aiLearningLocale(context));
    final locale = aiLearningLocale(context);
    final api = ref.read(apiClientProvider).raw;
    try {
      if (action == 'withdraw') {
        // One atomic route ends Approval 2 (account + children) and any retired-box yes together, and works
        // even on an older app (426) or before the email address is confirmed (ADR-0100 rule 9).
        await api.post('/v1/me/consents/approval2/withdraw', data: {'locale': locale});
      } else {
        await api.post('/v1/me/consents/approval2', data: {
          'action': action,
          'noticeVersion': data.copy.noticeVersion,
          if (action == 'consent' && data.revision != null) 'revision': data.revision,
          'locale': data.copy.locale,
          'checkboxChecked': action == 'consent',
          'surface': widget.fromSetup ? 'post_approval1' : 'settings_privacy_ai_learning',
        });
      }
      ref.invalidate(provider);
      if (!mounted) return;
      final savedMessage =
          action == 'consent' && !data.collecting ? l10n.aiLearningSavedWaiting : l10n.aiLearningSaved;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(savedMessage)));
      if (context.canPop()) {
        context.pop();
      } else {
        context.go('/');
      }
    } catch (error) {
      if (!mounted) return;
      final body = error is DioException ? error.response?.data : null;
      final code = body is Map ? body['error'] : null;
      if (code == 'approval2_notice_outdated' ||
          code == 'approval2_not_offered' ||
          code == 'approval2_changed') {
        // The words, the offer, or the saved choice changed while the screen was open. Read them again; a new
        // state needs a fresh tick.
        ref.invalidate(provider);
        _ticked = false;
      } else if (action == 'withdraw') {
        ref.invalidate(provider);
      }
      setState(() {
        _saving = false;
        _error = saveErrorText(l10n, error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final provider = aiLearningProvider(aiLearningLocale(context));
    final needsVerification = ref.watch(authProvider.select((a) => a.parent?.needsEmailVerification ?? false));
    return Scaffold(
      appBar: AppBar(
        // Whole at every text size: a long title gets smaller instead of losing its end.
        title: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerStart,
          child: Text(l10n.aiLearningTitle),
        ),
      ),
      body: SafeArea(
        child: ref.watch(provider).when(
              skipLoadingOnRefresh: false,
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) => ListView(
                key: const ValueKey('aiLearningLoadFailed'),
                padding: const EdgeInsets.all(AppSpace.lg),
                children: [
                  Text(friendlyErrorText(l10n, error, () => l10n.privacyLoadFailedServer)),
                  const SizedBox(height: AppSpace.sm),
                  OutlinedButton(onPressed: () => ref.invalidate(provider), child: Text(l10n.privacyRetry)),
                ],
              ),
              // An unconfirmed email address may reach this page only to take an active yes back, never to give a new one.
              data: (data) => data.visible && (!needsVerification || data.canTurnOff)
                  ? _body(context, data)
                  : ListView(
                      padding: const EdgeInsets.all(AppSpace.lg),
                      children: [Text(l10n.aiLearningUnavailable, key: const ValueKey('aiLearningUnavailable'))],
                    ),
            ),
      ),
    );
  }

  Widget _body(BuildContext context, AiLearning data) {
    final l10n = context.l10n;
    final text = Theme.of(context).textTheme;
    final copy = data.copy;
    final locale = Locale(copy.locale);
    Widget served(String value, {String? key, TextStyle? style, TextAlign? align}) => Text(
          value,
          key: key == null ? null : ValueKey(key),
          style: style ?? text.bodyMedium,
          locale: locale,
          textDirection: copy.direction,
          textAlign: align,
        );
    final earlierOnly = data.earlierYes != null && !data.active;
    // Room for a second line inside the outline when the text is large.
    final buttonStyle = OutlinedButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.md),
    );
    final errorStyle = text.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.error);

    // Built whole, not as it scrolls in: the message about a missing tick has to be read out wherever the page stands.
    return SingleChildScrollView(
      padding: const EdgeInsets.all(AppSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (data.canTurnOff) ...[
            Text(aiLearningStateText(l10n, data), key: const ValueKey('aiLearningState'), style: text.titleSmall),
            const SizedBox(height: AppSpace.md),
          ],
          // Only the text the parent said yes to, or may say yes to. The old short box had another one.
          if (!earlierOnly) ...[
            if (copy.locale != aiLearningLocale(context)) ...[
              Text(l10n.aiLearningEnglishOnly, key: const ValueKey('aiLearningEnglishOnly'), style: text.bodyMedium),
              const SizedBox(height: AppSpace.md),
            ],
            Semantics(header: true, child: served(copy.title, key: 'aiLearningNoticeTitle', style: text.titleLarge)),
            for (final paragraph in copy.paragraphs) ...[
              const SizedBox(height: AppSpace.md),
              served(paragraph),
            ],
            const SizedBox(height: AppSpace.lg),
          ],
          if (!data.canTurnOff) ...[
            if (_tickMissing)
              Semantics(
                key: _tickLine,
                liveRegion: true,
                child: Text(l10n.aiLearningTickFirst, key: const ValueKey('aiLearningTickFirst'), style: errorStyle),
              ),
            Directionality(
              textDirection: copy.direction,
              child: CheckboxListTile(
                key: const ValueKey('aiLearningCheckbox'),
                value: _ticked,
                controlAffinity: ListTileControlAffinity.leading,
                titleAlignment: ListTileTitleAlignment.top,
                contentPadding: EdgeInsets.zero,
                onChanged: _saving
                    ? null
                    : (value) => setState(() {
                          _ticked = value ?? false;
                          if (_ticked) _tickMissing = false;
                        }),
                title: served(copy.checkbox),
              ),
            ),
            const SizedBox(height: AppSpace.md),
          ],
          if (!earlierOnly) ...[
            served(copy.withdrawalRoute),
            const SizedBox(height: AppSpace.lg),
          ],
          if (_error case final error?) ...[
            Semantics(liveRegion: true, child: Text(error, key: const ValueKey('aiLearningError'), style: errorStyle)),
            const SizedBox(height: AppSpace.md),
          ],
          if (data.canTurnOff)
            // Our own word: the signed text names no button for a yes that is already there.
            OutlinedButton(
              key: const ValueKey('aiLearningTurnOff'),
              style: buttonStyle,
              onPressed: _saving ? null : () => _choose(data, 'withdraw'),
              child: Text(l10n.aiLearningTurnOff, textAlign: TextAlign.center),
            )
          else ...[
            // Same kind, same width, one under the other: neither answer is pushed.
            OutlinedButton(
              key: const ValueKey('aiLearningConsent'),
              style: buttonStyle,
              onPressed: _saving ? null : () => _choose(data, 'consent'),
              child: served(copy.consentButton, style: const TextStyle(), align: TextAlign.center),
            ),
            const SizedBox(height: AppSpace.sm),
            OutlinedButton(
              key: const ValueKey('aiLearningDecline'),
              style: buttonStyle,
              onPressed: _saving ? null : () => _choose(data, 'decline'),
              child: served(copy.declineButton, style: const TextStyle(), align: TextAlign.center),
            ),
          ],
        ],
      ),
    );
  }
}

String aiLearningStateText(AppLocalizations l10n, AiLearning data) => switch (data.state) {
      'pending_verification' => l10n.aiLearningPending,
      'consented' when !data.collecting => l10n.aiLearningWaiting,
      'consented' => l10n.aiLearningOn,
      _ when data.earlierYes != null => l10n.aiLearningOn,
      _ => l10n.aiLearningOff,
    };
