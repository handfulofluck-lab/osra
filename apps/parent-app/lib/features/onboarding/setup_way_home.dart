import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../l10n/l10n.dart';
import '../../providers/family_provider.dart';
import '../../providers/onboarding_provider.dart';
import '../../theme/app_tokens.dart';

/// osra#2355: the way out of the first setup for a family that already has a connected device, e.g. when the other
/// parent connected one in the meantime. Shows nothing for a family that has none yet.
class SetupWayHome extends ConsumerWidget {
  const SetupWayHome({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!(ref.watch(familyProvider).valueOrNull?.hasConnectedDevice ?? false)) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: AppSpace.sm),
      child: OutlinedButton(
        key: const ValueKey('setupWayHome'),
        style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        onPressed: () {
          ref.read(onboardingProvider.notifier).completeSetup();
          context.go('/');
        },
        child: Text(context.l10n.onboardingGoToDashboard, textAlign: TextAlign.center),
      ),
    );
  }
}
