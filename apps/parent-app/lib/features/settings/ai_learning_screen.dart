import 'package:dio/dio.dart' show DioException;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../api/permission_errors.dart' show friendlyErrorText, saveErrorText;
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart' show apiClientProvider;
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
  const AiLearning({required this.offered, required this.state, required this.copy});

  final bool offered;
  final String? state;
  final AiLearningCopy copy;

  /// A yes that is in force, or waits for a further check. Both can be taken back at any time.
  bool get active => state == 'consented' || state == 'pending_verification';

  /// The row in Settings. An active yes stays reachable after the offer has ended.
  bool get visible => offered || active;

  /// The one automatic question, at the end of the setup.
  bool get shouldAsk => offered && state == null;

  factory AiLearning.fromJson(Map<String, dynamic> json) {
    final current = json['current'];
    final state = current is Map ? current['effectiveState'] : null;
    return AiLearning(
      offered: json['offered'] == true,
      state: state is String ? state : null,
      copy: AiLearningCopy.fromJson(Map<String, dynamic>.from(json['copy'] as Map)),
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

  Future<void> _choose(AiLearning data, String action) async {
    final l10n = context.l10n;
    if (_saving) return;
    if (action == 'consent' && !_ticked) {
      setState(() => _tickMissing = true);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final provider = aiLearningProvider(aiLearningLocale(context));
    try {
      await ref.read(apiClientProvider).raw.post('/v1/me/consents/approval2', data: {
        'action': action,
        'noticeVersion': data.copy.noticeVersion,
        'locale': data.copy.locale,
        'checkboxChecked': action == 'consent',
        'surface': widget.fromSetup ? 'post_approval1' : 'settings_privacy_ai_learning',
      });
      ref.invalidate(provider);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l10n.aiLearningSaved)));
      if (context.canPop()) {
        context.pop();
      } else {
        context.go('/');
      }
    } catch (error) {
      if (!mounted) return;
      final body = error is DioException ? error.response?.data : null;
      final code = body is Map ? body['error'] : null;
      if (code == 'approval2_notice_outdated' || code == 'approval2_not_offered') {
        // The words or the offer changed while the screen was open. Read them again; a new text needs a new tick.
        ref.invalidate(provider);
        _ticked = false;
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
              data: (data) => data.visible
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
          Semantics(header: true, child: served(copy.title, key: 'aiLearningNoticeTitle', style: text.titleLarge)),
          if (data.active) ...[
            const SizedBox(height: AppSpace.sm),
            Text(aiLearningStateText(l10n, data), key: const ValueKey('aiLearningState'), style: text.titleSmall),
          ],
          for (final paragraph in copy.paragraphs) ...[
            const SizedBox(height: AppSpace.md),
            served(paragraph),
          ],
          const SizedBox(height: AppSpace.lg),
          if (!data.active) ...[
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
            if (_tickMissing)
              Semantics(
                liveRegion: true,
                child: Text(l10n.aiLearningTickFirst, key: const ValueKey('aiLearningTickFirst'), style: errorStyle),
              ),
            const SizedBox(height: AppSpace.md),
          ],
          served(copy.withdrawalRoute),
          const SizedBox(height: AppSpace.lg),
          if (_error case final error?) ...[
            Semantics(liveRegion: true, child: Text(error, key: const ValueKey('aiLearningError'), style: errorStyle)),
            const SizedBox(height: AppSpace.md),
          ],
          // Same kind, same width, one under the other: neither answer is pushed.
          if (!data.active) ...[
            OutlinedButton(
              key: const ValueKey('aiLearningConsent'),
              style: buttonStyle,
              onPressed: _saving ? null : () => _choose(data, 'consent'),
              child: served(copy.consentButton, style: const TextStyle(), align: TextAlign.center),
            ),
            const SizedBox(height: AppSpace.sm),
          ],
          OutlinedButton(
            key: const ValueKey('aiLearningDecline'),
            style: buttonStyle,
            onPressed: _saving ? null : () => _choose(data, data.active ? 'withdraw' : 'decline'),
            child: served(copy.declineButton, style: const TextStyle(), align: TextAlign.center),
          ),
        ],
      ),
    );
  }
}

String aiLearningStateText(AppLocalizations l10n, AiLearning data) => switch (data.state) {
      'consented' => l10n.aiLearningOn,
      'pending_verification' => l10n.aiLearningPending,
      _ => l10n.aiLearningOff,
    };
