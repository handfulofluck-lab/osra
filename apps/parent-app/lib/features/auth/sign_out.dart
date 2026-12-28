import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';

/// "Sign out" on any page: signs out, or says that it needs a connection and leaves the parent signed in
/// (osra-security#110). True when the parent is signed out.
Future<bool> signOutOrExplain(BuildContext context, WidgetRef ref) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final message = context.l10n.signOutFailed;
  if (await ref.read(authProvider.notifier).signOut()) return true;
  if (messenger == null || !messenger.mounted) return false;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(key: const ValueKey('signOutFailed'), content: Text(message)));
  return false;
}
