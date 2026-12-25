import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';
import '../plan/family_plan.dart';
import '../us_consent/us_consent.dart';
import '../us_consent/us_consent_screen.dart';

/// #1372: shown instead of a pairing code when the server keeps this child closed. The parent did nothing wrong, so
/// the text is not red, and there is no retry, because a new code can never work here.
///
/// #1477: where the server offers the consent step for this child, the parent is led to it instead.
class ChildNotAvailableNotice extends ConsumerWidget {
  final String childId;
  final String text;

  /// Null leaves the screen the way the back arrow does.
  final VoidCallback? onBack;

  /// The parent's consent is complete, so a code can be made now.
  final VoidCallback onConsented;

  const ChildNotAvailableNotice({
    super.key,
    required this.childId,
    required this.text,
    required this.onConsented,
    this.onBack,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final offered = ref.watch(usConsentStatusProvider(childId)).valueOrNull?.available ?? false;
    // Until we know who is asking, the neutral sentence stays.
    final owner = offered ? ref.watch(familyPlanProvider).valueOrNull?.isOwner : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          liveRegion: true,
          child: Text(
            switch (owner) { true => l10n.usConsentAsk, false => l10n.usConsentOwnerOnly, null => text },
            style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: context.tokens.onSurface),
          ),
        ),
        const SizedBox(height: AppSpace.md),
        if (owner ?? false) ...[
          FilledButton(
            key: const ValueKey('usConsentStart'),
            onPressed: () => _start(context, ref),
            style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
            child: Text(l10n.usConsentStart, textAlign: TextAlign.center),
          ),
          const SizedBox(height: AppSpace.sm),
        ],
        OutlinedButton(
          key: const ValueKey('childNotAvailableBack'),
          onPressed: onBack ?? () => Navigator.of(context).maybePop(),
          style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
          child: Text(MaterialLocalizations.of(context).backButtonTooltip),
        ),
      ],
    );
  }

  Future<void> _start(BuildContext context, WidgetRef ref) async {
    final done = await Navigator.of(context)
        .push(MaterialPageRoute<bool>(builder: (_) => UsConsentScreen(childId: childId)));
    if (!context.mounted) return;
    if (done ?? false) {
      onConsented();
    } else {
      ref.invalidate(usConsentStatusProvider(childId));
    }
  }
}
