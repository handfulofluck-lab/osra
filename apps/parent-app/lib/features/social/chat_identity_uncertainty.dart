import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';

class ChatIdentityUncertaintyMarker extends StatelessWidget {
  const ChatIdentityUncertaintyMarker({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return IconButton(
      key: const ValueKey('chat-name-uncertain'),
      tooltip: l10n.chatNameUncertainTitle,
      onPressed: () => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => const ChatIdentityUncertaintySheet(),
      ),
      iconSize: 18,
      padding: const EdgeInsets.all(15),
      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      color: Theme.of(context).colorScheme.onSurfaceVariant,
      icon: const Icon(Icons.error_outline),
    );
  }
}

class ChatIdentityUncertaintySheet extends StatelessWidget {
  const ChatIdentityUncertaintySheet({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsetsDirectional.fromSTEB(
          AppSpace.lg, AppSpace.sm, AppSpace.lg, AppSpace.xl,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 32,
                height: 4,
                margin: const EdgeInsets.only(bottom: AppSpace.lg),
                decoration: BoxDecoration(
                  color: theme.colorScheme.outlineVariant,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Row(
              children: [
                Icon(
                  Icons.error_outline,
                  color: theme.colorScheme.onSurfaceVariant,
                  size: 24,
                ),
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: Text(
                    l10n.chatNameUncertainTitle,
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpace.md),
            Text(l10n.chatNameUncertainBody, style: theme.textTheme.bodyLarge),
            const SizedBox(height: AppSpace.lg),
            FilledButton(
              key: const ValueKey('chat-name-uncertain-dismiss'),
              onPressed: () => Navigator.of(context).pop(),
              child: Text(l10n.chatNameUncertainButton),
            ),
          ],
        ),
      ),
    );
  }
}
