import 'dart:async';

import 'package:familyshield_parent/api/mfa_reset_store.dart';
import 'package:familyshield_parent/api/session_token_store.dart';
import 'package:familyshield_parent/core/session_persistence.dart';
import 'package:familyshield_parent/push/notification_history.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'notification_history_test.dart' show MemoryEntries;

class NoopMfaStore extends MfaResetStore {
  const NoopMfaStore();

  @override
  Future<void> clear() async {}
}

class NoClearEntries extends MemoryEntries {
  @override
  Future<void> clear({Set<String>? allowList}) async {}
}

class GatedGetKeysEntries extends MemoryEntries {
  final readStarted = Completer<void>();
  final resumeRead = Completer<void>();

  @override
  Future<Set<String>> getKeys({Set<String>? allowList}) async {
    if (!readStarted.isCompleted) {
      readStarted.complete();
      await resumeRead.future;
    }
    return super.getKeys(allowList: allowList);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('different-identity cleanup removes account state and keeps device preferences', () async {
    SharedPreferences.setMockInitialValues({
      'onboarding_complete': true,
      'onboarding_step': 'monitoring',
      'onboarding_child_id': 'child-a',
      'pairing_pending': true,
      'setup_routine_card:child-a': true,
      'setup_routine_owed:child-a': true,
      'alerts_bulk_state_v1': '{}',
      'alerts_seen_state_v1': '{}',
      'notify.levels': '{}',
      'push.shownAlertIds': ['alert-a'],
      'server_url': 'http://testserver',
      'theme_mode': 'dark',
      'app_locale': 'ar',
      'push_permission_prompted_v1': true,
      'social_new_apps_banner_dismissed_v1': true,
    });
    FlutterSecureStorage.setMockInitialValues({
      'mfa_reset_request_id': 'request-a',
      'mfa_reset_email': 'a@example.test',
      'jwt': 'token-b',
      'refresh': 'refresh-b',
    });
    final entries = MemoryEntries();
    entries.entries['push.presented.alert-a'] = 1;
    entries.entries['parent_session_generation_v1'] = 7;

    await clearDifferentIdentityState(
      history: NotificationHistory(storage: entries),
    );

    final prefs = await SharedPreferences.getInstance();
    for (final key in [
      'onboarding_complete',
      'onboarding_step',
      'onboarding_child_id',
      'pairing_pending',
      'setup_routine_card:child-a',
      'setup_routine_owed:child-a',
      'alerts_bulk_state_v1',
      'alerts_seen_state_v1',
      'notify.levels',
      'push.shownAlertIds',
    ]) {
      expect(prefs.containsKey(key), isFalse, reason: key);
    }
    expect(prefs.getString('server_url'), 'http://testserver');
    expect(prefs.getString('theme_mode'), 'dark');
    expect(prefs.getString('app_locale'), 'ar');
    expect(prefs.getBool('push_permission_prompted_v1'), isTrue);
    expect(prefs.getBool('social_new_apps_banner_dismissed_v1'), isTrue);
    expect(entries.entries['parent_session_generation_v1'], 7);
    expect(entries.entries.keys.where((key) => key.startsWith('push.presented.')), isEmpty);
    expect(await const MfaResetStore().read(), isNull);
    expect(await const FlutterSecureStorage().read(key: 'jwt'), 'token-b');
    expect(await const FlutterSecureStorage().read(key: 'refresh'), 'refresh-b');
  });

  test('last identity distinguishes same-account continuation from a different identity', () async {
    SharedPreferences.setMockInitialValues({});
    const a = 'server-a|parent-a|family-a';
    const b = 'server-a|parent-b|family-b';
    await recordLastSessionIdentity(a);
    expect(await isDifferentSessionIdentity(a), isFalse);
    expect(await isDifferentSessionIdentity(b), isTrue);
    expect(await readLastSessionIdentity(), a);
    await recordLastSessionIdentity(b);
    expect(await isDifferentSessionIdentity(b), isFalse);
  });

  test('split legacy MFA fields never combine into a resume suggestion', () async {
    FlutterSecureStorage.setMockInitialValues({
      MfaResetStore.requestIdKey: 'request-b',
      MfaResetStore.emailKey: 'a@example.test',
    });
    expect(await const MfaResetStore().read(), isNull);
  });

  test('unmarked split MFA fields count as account-owned state', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({
      MfaResetStore.requestIdKey: 'request-a',
      MfaResetStore.emailKey: 'a@example.test',
    });

    expect(await isDifferentSessionIdentity('server-a|parent-a|family-a'),
        isTrue);
  });

  test('an unmarked malformed MFA record still counts as account-owned state',
      () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({
      MfaResetStore.recordKey: '{not-json',
    });

    expect(await isDifferentSessionIdentity('server-a|parent-a|family-a'),
        isTrue);
  });

  test('unmarked current notification history counts as account-owned state',
      () async {
    SharedPreferences.setMockInitialValues({'push.presented.alert-a': 1});
    FlutterSecureStorage.setMockInitialValues({});

    expect(await isDifferentSessionIdentity('server-a|parent-a|family-a'),
        isTrue);
  });

  test('a late MFA save remains bound to its originating generation', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final store = SessionTokenStore();
    final resume = MfaResetStore.withSession(store);
    store.advanceGeneration();
    await resume.save(requestId: 'request-a', email: 'a@example.test');
    expect(await resume.read(), isNull);
  });

  test('strict cleanup rejects a surviving MFA record', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({
      MfaResetStore.recordKey: '{"requestId":"request-a","email":"a@example.test"}',
    });
    await expectLater(
      clearDifferentIdentityState(mfaResetStore: const NoopMfaStore()),
      throwsStateError,
    );
  });

  test('strict cleanup rejects surviving notification history', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final entries = NoClearEntries();
    entries.entries['push.presented.alert-a'] = 1;
    await expectLater(
      clearDifferentIdentityState(
          history: NotificationHistory(storage: entries)),
      throwsStateError,
    );
  });

  test('stale history cleanup cannot delete a successor entry after getKeys',
      () async {
    // Mutant: checking liveness only around clearAndVerify lets the resumed A
    // cleanup include and remove B's entry in its getKeys snapshot.
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final entries = GatedGetKeysEntries();
    entries.entries['push.presented.g1.a'] = 1;
    var current = true;
    final cleanup = clearDifferentIdentityState(
      history: NotificationHistory(storage: entries),
      mfaResetStore: const NoopMfaStore(),
      isCurrent: () => current,
    );
    await entries.readStarted.future;

    current = false;
    entries.entries['push.presented.g2.b'] = 2;
    entries.resumeRead.complete();
    await cleanup;

    expect(entries.entries['push.presented.g2.b'], 2);
  });
}
