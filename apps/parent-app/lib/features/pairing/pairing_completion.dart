import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../providers/family_provider.dart';

/// #1134: standalone pairing completion. Refreshes the family and returns to the
/// page that opened pairing, or to the paired child's details when pairing was
/// opened directly with no page beneath it.
void completeStandalonePairing(BuildContext context, String childId) {
  ProviderScope.containerOf(context, listen: false).invalidate(familyProvider);
  final router = GoRouter.maybeOf(context);
  if (router != null) {
    if (router.canPop()) {
      router.pop();
    } else {
      router.go('/child/$childId');
    }
    return;
  }
  final navigator = Navigator.maybeOf(context);
  if (navigator != null && navigator.canPop()) navigator.pop();
}
