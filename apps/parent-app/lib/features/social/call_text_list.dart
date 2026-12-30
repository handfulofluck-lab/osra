import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/models.dart';
import '../../api/permission_errors.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/child_visit.dart';
import '../../providers/family_provider.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/close_own_route.dart';
import '../../widgets/fitting_text.dart';
import '../../widgets/unsaved_child_notice.dart';
import '../rules/rules_behind_banner.dart';
import 'social_app_catalog.dart';

/// #1372, OSRA Kids Full: whether the parent sees a list of calls and texts. A missing key means "not answered yet",
/// and that is off. Texts are also checked for signs of danger; that has its own switch, [kTextMessagesKey].
const kCallTextListKey = 'call_text_list';

bool hasFullEdition(Iterable<Device> devices) => devices.any((d) => d.hasFullEdition);

/// The question is asked only for a phone with OSRA Kids Full, and only where the server says the list exists.
bool showsCallTextList(RuleSet rules, Iterable<Device> devices) =>
    rules.callTextListAvailable && hasFullEdition(devices);

/// The row "Text messages": also only where Chat Check is open.
bool showsTextMessages(RuleSet rules, Iterable<Device> devices) =>
    rules.textCheckAvailable && hasFullEdition(devices);

/// Null: nobody has answered yet, or the answer can't be read.
bool? callTextListAnswer(RuleSet rules) =>
    rules.unreadableSwitches.contains(kCallTextListKey) ? null : rules.socialMonitoring[kCallTextListKey];

/// Saves the answer. The server changes this key only for a save that names the current rules, so an older app can't
/// change it by accident. Another parent's change in between is read again once.
Future<void> saveCallTextList(Dio api, String childId, {required bool show}) async {
  for (var attempt = 0;; attempt++) {
    final res = await api.get('/v1/rules/$childId');
    final latest = RuleSet.fromJson(Map<String, dynamic>.from(res.data as Map));
    try {
      await api.put('/v1/rules/$childId', data: {
        ...latest.toJson(),
        'socialMonitoring': {...latest.socialMonitoring, kCallTextListKey: show},
        if (socialMonitoringSelectionVersion(latest) case final version?) 'expectedRulesVersion': version,
      });
      return;
    } on DioException catch (e) {
      if (e.response?.statusCode != 409 || attempt > 0) rethrow;
    }
  }
}

/// The question with its two answers. [show] is null until the parent chooses.
class CallTextListQuestion extends StatelessWidget {
  final bool? show;
  final bool textCheckAvailable;
  final ValueChanged<bool>? onChanged;
  const CallTextListQuestion({super.key, required this.show, required this.textCheckAvailable, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final text = Theme.of(context).textTheme;
    Widget answer(bool value, String key, String label) => RadioListTile<bool>(
          key: ValueKey(key),
          contentPadding: EdgeInsets.zero,
          title: Text(label),
          value: value,
          enabled: onChanged != null,
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(header: true, child: Text(l10n.callTextListQuestion, style: text.titleMedium)),
        const SizedBox(height: AppSpace.sm),
        Text(l10n.callTextListBody, style: text.bodyMedium),
        if (textCheckAvailable) ...[
          const SizedBox(height: AppSpace.sm),
          Text(l10n.callTextListCheckNote, key: const ValueKey('callTextListCheckNote'), style: text.bodyMedium),
        ],
        RadioGroup<bool>(
          groupValue: show,
          onChanged: (v) {
            if (v != null) onChanged?.call(v);
          },
          child: Column(children: [
            answer(true, 'callTextListShow', l10n.callTextListShow),
            answer(false, 'callTextListDontShow', l10n.callTextListDontShow),
          ]),
        ),
      ],
    );
  }
}

/// The child's Overview: "Phone calls & texts" with its value. Nothing where the list doesn't exist.
class CallTextListCard extends ConsumerWidget {
  final String childId;
  const CallTextListCard({super.key, required this.childId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final overview = ref.watch(familyProvider).valueOrNull;
    // Asked only for a phone that can have the list, so other families cause no extra request.
    if (overview == null || !hasFullEdition(overview.devicesFor(childId))) return const SizedBox.shrink();
    final state = ref.watch(rulesProvider(childId));
    final rules = state.valueOrNull;
    if (state.hasError || rules == null || !rules.callTextListAvailable) return const SizedBox.shrink();
    final unreadable = rules.unreadableSwitches.contains(kCallTextListKey);
    final on = callTextListAnswer(rules) ?? false;
    final large = isLargeText(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.sm),
      child: Card(
        child: ListTile(
          key: const ValueKey('callTextListTile'),
          leading: large ? null : const Icon(Icons.phone_outlined),
          contentPadding: large ? const EdgeInsets.symmetric(horizontal: AppSpace.md) : null,
          horizontalTitleGap: large ? AppSpace.sm : null,
          title: Text(l10n.callsAndTexts),
          subtitle: Text(unreadable ? l10n.unknown : on ? l10n.callTextListOn : l10n.callTextListOff),
          trailing: overview.parent.mayChangeRules ? const Icon(Icons.chevron_right) : null,
          onTap: overview.parent.mayChangeRules
              ? () => showModalBottomSheet<void>(
                    context: context,
                    isScrollControlled: true,
                    useSafeArea: true,
                    showDragHandle: true,
                    builder: (_) => CallTextListSheet(childId: childId, rules: rules),
                  )
              : null,
        ),
      ),
    );
  }
}

class CallTextListSheet extends ConsumerStatefulWidget {
  final String childId;
  final RuleSet rules;
  const CallTextListSheet({super.key, required this.childId, required this.rules});

  @override
  ConsumerState<CallTextListSheet> createState() => _CallTextListSheetState();
}

class _CallTextListSheetState extends ConsumerState<CallTextListSheet> with ChildVisitGuard {
  /// Null when nobody has answered yet: then nothing is chosen here either.
  late final bool? _saved = callTextListAnswer(widget.rules);
  late bool? _show = _saved;
  bool _saving = false;
  String? _error;

  Future<void> _save() async {
    final l10n = context.l10n;
    final visit = visitFor(widget.childId);
    final refresh = savedRulesRefresher(visit);
    final unsaved = UnsavedChildNotice.of(context, childId: widget.childId);
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await saveCallTextList(ref.read(apiClientProvider).raw, widget.childId, show: _show!);
      refresh();
      if (mounted) closeOwnRoute(context);
    } catch (e) {
      // In the sheet: a snack bar would be behind it.
      if (mounted) {
        setState(() {
          _saving = false;
          _error = saveErrorText(l10n, e);
        });
      } else {
        unsaved.show();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final text = Theme.of(context).textTheme;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(AppSpace.lg, 0, AppSpace.lg, AppSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          RulesBehindBanner(childId: widget.childId),
          CallTextListQuestion(
            show: _show,
            textCheckAvailable: widget.rules.textCheckAvailable,
            onChanged: _saving ? null : (v) => setState(() => _show = v),
          ),
          if (_saved == true && _show == false) ...[
            const SizedBox(height: AppSpace.sm),
            Semantics(
              liveRegion: true,
              child: Text(l10n.callTextListOffNote, key: const ValueKey('callTextListOffNote'), style: text.bodyMedium),
            ),
          ],
          if (_error case final error?) ...[
            const SizedBox(height: AppSpace.sm),
            Semantics(
              liveRegion: true,
              child: Text(error,
                  key: const ValueKey('callTextListError'),
                  style: text.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.error)),
            ),
          ],
          const SizedBox(height: AppSpace.md),
          FilledButton(
            key: const ValueKey('callTextListSave'),
            onPressed: _saving || _show == null || _show == _saved ? null : _save,
            child: Text(_saving ? l10n.saving : l10n.save),
          ),
        ],
      ),
    );
  }
}
