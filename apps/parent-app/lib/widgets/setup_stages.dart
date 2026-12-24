import 'package:flutter/material.dart';

import '../core/ltr_isolate.dart';
import '../l10n/l10n.dart';
import '../theme/app_tokens.dart';

/// The four stages of setting up a child's phone. OSRA Kids shows the same four, so a parent with two phones
/// in hand sees one path.
enum SetupStage { account, child, phone, finish }

/// Puts the stage line above a setup page. The line says nothing the bars alone would say by colour.
class SetupStages extends StatelessWidget {
  const SetupStages({super.key, required this.stage, required this.child});

  final SetupStage stage;
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [SetupStageLine(stage: stage), Expanded(child: child)],
      );
}

class SetupStageLine extends StatelessWidget {
  const SetupStageLine({super.key, required this.stage});

  final SetupStage stage;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final name = switch (stage) {
      SetupStage.account => l10n.setupStageAccount,
      SetupStage.child => l10n.setupStageChild,
      SetupStage.phone => l10n.setupStagePhone,
      SetupStage.finish => l10n.setupStageFinish,
    };
    return Padding(
      key: ValueKey('setupStage-${stage.name}'),
      padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.sm, AppSpace.lg, AppSpace.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ExcludeSemantics(
            child: Row(
              children: [
                for (final s in SetupStage.values) ...[
                  if (s.index > 0) const SizedBox(width: AppSpace.xs),
                  Expanded(
                    child: Container(
                      height: 5,
                      decoration: BoxDecoration(
                        color: s.index <= stage.index ? tokens.primary : tokens.border,
                        borderRadius: BorderRadius.circular(AppRadius.xs),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: AppSpace.xs),
          Text(
            l10n.setupStageLine(ltrIsolate('${stage.index + 1}'), ltrIsolate('${SetupStage.values.length}'), name),
            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: tokens.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
