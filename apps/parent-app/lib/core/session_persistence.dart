import 'package:shared_preferences/shared_preferences.dart';

import '../api/mfa_reset_store.dart';
import '../push/notification_history.dart';

const kLastSessionIdentityPreferenceKey = 'parent_last_session_identity_v1';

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

Future<void> clearDifferentIdentityState({NotificationHistory? history}) async {
  final prefs = await SharedPreferences.getInstance();
  for (final key in _accountPreferenceKeys) {
    await prefs.remove(key);
  }
  for (final key in prefs.getKeys()) {
    if (_accountPreferencePrefixes.any((prefix) => key.startsWith(prefix))) {
      await prefs.remove(key);
    }
  }
  await const MfaResetStore().clear();
  await (history ?? NotificationHistory()).clear();
}

Future<String?> readLastSessionIdentity() async {
  final prefs = await SharedPreferences.getInstance();
  return prefs.getString(kLastSessionIdentityPreferenceKey);
}

Future<void> recordLastSessionIdentity(String identity) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(kLastSessionIdentityPreferenceKey, identity);
}

Future<bool> isDifferentSessionIdentity(String identity) async {
  final previous = await readLastSessionIdentity();
  return previous != null && previous != identity;
}
