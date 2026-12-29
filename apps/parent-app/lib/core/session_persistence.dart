import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/mfa_reset_store.dart';
import '../push/notification_history.dart';

const kLastSessionIdentityPreferenceKey = 'parent_last_session_identity_v1';

final sessionPreferencesProvider =
    Provider<Future<SharedPreferences> Function()>(
  (ref) => SharedPreferences.getInstance,
);

const _accountPreferenceKeys = {
  'onboarding_complete',
  'onboarding_step',
  'onboarding_child_id',
  'pairing_pending',
  'alerts_bulk_state_v1',
  'alerts_seen_state_v1',
  'notify.levels',
  'push.shownAlertIds',
};

const _accountPreferencePrefixes = [
  'setup_routine_card:',
  'setup_routine_owed:',
];

Future<void> clearDifferentIdentityState({
  NotificationHistory? history,
  MfaResetStore? mfaResetStore,
  SharedPreferences? preferences,
  bool Function()? isCurrent,
}) async {
  bool current() => isCurrent?.call() ?? true;
  final prefs = preferences ?? await SharedPreferences.getInstance();
  if (!current()) return;
  await prefs.reload();
  if (!current()) return;
  Future<void> remove(String key) async {
    if (!current()) return;
    final removed = await prefs.remove(key);
    if (!removed && current()) throw StateError('session_cleanup_failed');
  }

  for (final key in _accountPreferenceKeys) {
    if (!current()) return;
    await remove(key);
  }
  for (final key in prefs.getKeys()) {
    if (!current()) return;
    if (_accountPreferencePrefixes.any((prefix) => key.startsWith(prefix))) {
      await remove(key);
    }
  }
  if (!current()) return;
  await prefs.reload();
  if (!current()) return;
  final remaining = prefs.getKeys().where(
        (key) =>
            _accountPreferenceKeys.contains(key) ||
            _accountPreferencePrefixes.any((prefix) => key.startsWith(prefix)),
      );
  if (remaining.isNotEmpty) throw StateError('session_cleanup_failed');
  await (mfaResetStore ?? const MfaResetStore()).clearAndVerify();
  if (!current()) return;
  await (history ?? NotificationHistory()).clearAndVerify(isCurrent: current);
}

Future<String?> readLastSessionIdentity({SharedPreferences? preferences}) async {
  final prefs = preferences ?? await SharedPreferences.getInstance();
  await prefs.reload();
  return prefs.getString(kLastSessionIdentityPreferenceKey);
}

Future<void> recordLastSessionIdentity(
  String identity, {
  SharedPreferences? preferences,
}) async {
  final prefs = preferences ?? await SharedPreferences.getInstance();
  if (!await prefs.setString(kLastSessionIdentityPreferenceKey, identity)) {
    throw StateError('session_identity_write_failed');
  }
  await prefs.reload();
  if (prefs.getString(kLastSessionIdentityPreferenceKey) != identity) {
    throw StateError('session_identity_write_failed');
  }
}

Future<bool> isDifferentSessionIdentity(
  String identity, {
  SharedPreferences? preferences,
}) async {
  final prefs = preferences ?? await SharedPreferences.getInstance();
  final previous = await readLastSessionIdentity(preferences: prefs);
  if (previous != null) return previous != identity;

  if (prefs.getBool('onboarding_complete') == true) return true;
  if ((prefs.getString('onboarding_child_id') ?? '').isNotEmpty) return true;
  final step = prefs.getString('onboarding_step');
  if (step != null && step != 'welcome' && step != 'sign_in') return true;
  if (prefs.getBool('pairing_pending') == true) return true;
  const accountKeys = {
    'alerts_bulk_state_v1',
    'alerts_seen_state_v1',
    'notify.levels',
    'push.shownAlertIds',
  };
  if (accountKeys.any(prefs.containsKey)) return true;
  if (prefs.getKeys().any((key) =>
      key.startsWith('setup_routine_card:') ||
      key.startsWith('setup_routine_owed:') ||
      key.startsWith('push.presented.'))) {
    return true;
  }
  if (await const MfaResetStore().hasAnyStoredState()) return true;
  return NotificationHistory().hasAnyStoredState();
}
