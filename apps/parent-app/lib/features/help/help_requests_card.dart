import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../providers/help_requests_provider.dart';
import '../../theme/app_tokens.dart';

String helpRequestTitle(AppLocalizations l10n, HelpRequestSummary item) => l10n.helpRequestFrom(
    firstStrongIsolate(item.childName.isEmpty ? l10n.childFallback : item.childName));

void _open(BuildContext context, List<HelpRequestSummary> items) => context.push(
    items.length == 1 ? '/help-requests/${Uri.encodeComponent(items.first.id)}' : '/help-requests');

/// Home > Needs you: messages not opened on this phone. It says who wrote, never what.
class HelpRequestsNewCard extends StatelessWidget {
  final List<HelpRequestSummary> items;
  const HelpRequestsNewCard({super.key, required this.items});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return Card(
      key: const ValueKey('homeHelpRequestsCard'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsetsDirectional.all(AppSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.chat_bubble_outline, size: 20),
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: Text(
                    items.length == 1
                        ? helpRequestTitle(l10n, items.first)
                        : l10n.helpRequestsCount(items.length),
                    style: theme.textTheme.titleSmall,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpace.sm),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: FilledButton.tonal(
                key: const ValueKey('homeHelpRequestsOpenButton'),
                style: FilledButton.styleFrom(minimumSize: const Size(kMinInteractiveDimension, 48)),
                onPressed: () => _open(context, items),
                child: Text(items.length == 1 ? l10n.helpRequestRead : l10n.helpRequestsRead),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The quiet way back to messages that were opened and not deleted yet.
class HelpRequestsTile extends ConsumerWidget {
  const HelpRequestsTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = ref.watch(helpRequestsProvider).valueOrNull ?? const <HelpRequestSummary>[];
    if (items.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: AppSpace.md),
      child: Card(
        margin: EdgeInsets.zero,
        child: ListTile(
          key: const ValueKey('homeHelpRequestsTile'),
          leading: const Icon(Icons.chat_bubble_outline),
          title: Text(context.l10n.helpRequestsCount(items.length)),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => context.push('/help-requests'),
        ),
      ),
    );
  }
}
