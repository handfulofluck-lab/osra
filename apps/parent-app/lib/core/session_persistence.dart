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
  SharedPreferences? preferences,
}) async {
  final prefs = preferences ?? await SharedPreferences.getInstance();
  await prefs.reload();
  Future<void> remove(String key) async {
    if (!await prefs.remove(key)) throw StateError('session_cleanup_failed');
  }
  for (final key in _accountPreferenceKeys) {
    await remove(key);
  }
  for (final key in prefs.getKeys()) {
    if (_accountPreferencePrefixes.any((prefix) => key.startsWith(prefix))) {
      await remove(key);
    }
  }
  await prefs.reload();
  final remaining = prefs.getKeys().where(
        (key) =>
            _accountPreferenceKeys.contains(key) ||
            _accountPreferencePrefixes.any((prefix) => key.startsWith(prefix)),
      );
  if (remaining.isNotEmpty) throw StateError('session_cleanup_failed');
  await const MfaResetStore().clear();
  await (history ?? NotificationHistory()).clear();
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
  final previous = await readLastSessionIdentity(preferences: preferences);
  return previous != null && previous != identity;
}
