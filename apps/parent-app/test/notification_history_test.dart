import 'package:familyshield_parent/api/session_token_store.dart';
import 'package:familyshield_parent/push/notification_history.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

class ControlledRemovalStore extends InMemorySharedPreferencesStore {
  ControlledRemovalStore.withData(
    super.data, {
    required this.acknowledgeRemoval,
    required this.persistRemoval,
  }) : super.withData();

  final bool acknowledgeRemoval;
  final bool persistRemoval;

  @override
  Future<bool> remove(String key) async {
    if (persistRemoval) await super.remove(key);
    return acknowledgeRemoval;
  }
}

void installRemovalStore(
  Map<String, Object> values, {
  required bool acknowledgeRemoval,
  required bool persistRemoval,
}) {
  SharedPreferencesStorePlatform.instance = ControlledRemovalStore.withData(
    {for (final entry in values.entries) 'flutter.${entry.key}': entry.value},
    acknowledgeRemoval: acknowledgeRemoval,
    persistRemoval: persistRemoval,
  );
  SharedPreferences.resetStatic();
}

class MemoryEntries implements SharedPreferencesAsync {
  MemoryEntries({this.throwOnRead = false});

  final entries = <String, Object?>{};
  final bool throwOnRead;

  @override
  Future<Set<String>> getKeys({Set<String>? allowList}) async {
    if (throwOnRead) throw StateError('unreadable preferences');
    final keys = entries.keys.toSet();
    return allowList == null ? keys : keys.intersection(allowList);
  }

  @override
  Future<Map<String, Object?>> getAll({Set<String>? allowList}) async => {
        for (final key in await getKeys(allowList: allowList))
          key: entries[key],
      };

  @override
  Future<void> setBool(String key, bool value) async => entries[key] = value;

  @override
  Future<void> setInt(String key, int value) async => entries[key] = value;

  @override
  Future<void> clear({Set<String>? allowList}) async {
    expect(allowList, isNotNull);
    entries.removeWhere((key, _) => allowList!.contains(key));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('history keeps old entries and only reads current candidates', () async {
    SharedPreferences.setMockInitialValues({});
    final entries = MemoryEntries();
    final foreground = NotificationHistory(storage: entries);
    await foreground.record({'old-unread'});
    final background = NotificationHistory(storage: entries);
    await Future.wait([
      background.record({for (var i = 0; i < 51; i++) 'new-$i'}),
      foreground.record({'native-after-old'}),
    ]);

    final restarted = NotificationHistory(storage: entries);
    expect(await restarted.read({'old-unread', 'native-after-old', 'fresh'}),
        {'old-unread', 'native-after-old'});
    expect(entries.entries, hasLength(53));
  });

  test('history reads delivery progress persisted by older app versions',
      () async {
    SharedPreferences.setMockInitialValues({
      'push.shownAlertIds': ['legacy-alert', 'delivery-seq:4,2:group'],
    });
    final history = NotificationHistory(storage: MemoryEntries());
    await history.record({'delivery-seq:5:group'});

    expect(await history.read({'legacy-alert', 'delivery-seq:5:group'}),
        {'legacy-alert', 'delivery-seq:4,2:group', 'delivery-seq:5:group'});
  });

  test('history prunes old delivery keys and leaves other preferences intact',
      () async {
    // Mutant: omit pruning, which leaves 514 history keys after this write.
    SharedPreferences.setMockInitialValues({});
    final entries = MemoryEntries();
    entries.entries['unrelated'] = 'keep';
    for (var i = 0; i <= 512; i++) {
      entries.entries['push.presented.old-$i'] = i + 1;
    }
    final history = NotificationHistory(storage: entries);
    await history.record({'new'});

    expect(
        entries.entries.keys.where((key) => key.startsWith('push.presented.')),
        hasLength(512));
    expect(await history.read({'old-0', 'old-1', 'old-2', 'new'}),
        {'old-2', 'new'});
    expect(entries.entries['unrelated'], 'keep');
  });

  test('corrupt legacy and current values do not hide undelivered alerts',
      () async {
    // Mutants: trust the presence of any current key or let a legacy type error escape.
    SharedPreferences.setMockInitialValues({'push.shownAlertIds': 7});
    final entries = MemoryEntries();
    entries.entries['push.presented.bad'] = 'wrong type';
    entries.entries['push.presented.old-valid'] = true;
    final history = NotificationHistory(storage: entries);

    expect(await history.read({'bad', 'old-valid', 'fresh'}), {'old-valid'});
  });

  test('a current-store read failure preserves readable legacy history',
      () async {
    SharedPreferences.setMockInitialValues({
      'push.shownAlertIds': ['legacy']
    });
    final entries = MemoryEntries(throwOnRead: true);
    final history = NotificationHistory(storage: entries);

    expect(await history.read({'legacy', 'fresh'}), {'legacy'});
  });

  test(
      'identity cleanup clears notification history but preserves device preferences',
      () async {
    SharedPreferences.setMockInitialValues({
      'push.shownAlertIds': ['legacy'],
      'theme_mode': 'dark',
    });
    final entries = MemoryEntries();
    entries.entries['push.presented.a'] = 1;
    entries.entries['push.presented.b'] = 2;
    entries.entries['parent_session_generation_v1'] = 4;
    await NotificationHistory(storage: entries).clear();

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('push.shownAlertIds'), isNull);
    expect(prefs.getString('theme_mode'), 'dark');
    expect(
        entries.entries.keys.where((key) => key.startsWith('push.presented.')),
        isEmpty);
    expect(entries.entries['parent_session_generation_v1'], 4);
  });

  for (final key in ['push.shownAlertIds', 'push.presented.a']) {
    for (final acknowledged in [false, true]) {
      test(
          'strict cleanup rejects ${acknowledged ? 'cache-only' : 'false'} removal for $key',
          () async {
        // Mutants: swallowing a false legacy removal or verifying the legacy cache without reload.
        installRemovalStore(
          {
            key: key == 'push.shownAlertIds' ? ['legacy'] : 1
          },
          acknowledgeRemoval: acknowledged,
          persistRemoval: false,
        );

        await expectLater(
          NotificationHistory().clearAndVerify(),
          throwsA(isA<StateError>()),
        );
      });
    }
  }

  test('default storage strictly clears history without an async platform',
      () async {
    // Mutant: constructing SharedPreferencesAsync without this adapter throws
    // before cleanup and leaves both presentation keys behind.
    SharedPreferences.setMockInitialValues({
      'push.presented.a': 1,
      'push.presented.b': 2,
      'parent_session_generation_v1': 4,
    });

    await NotificationHistory().clearAndVerify();

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getKeys().where((key) => key.startsWith('push.presented.')),
        isEmpty);
    expect(prefs.getInt('parent_session_generation_v1'), 4);
  });

  group('unbound history with split legacy and async stores', () {
    tearDown(() {
      SharedPreferencesAsyncPlatform.instance = null;
    });

    for (final staleAsyncGeneration in <int?>[null, 7]) {
      test(
          'unbound history uses writer generation 1 (stale async=$staleAsyncGeneration)',
          () async {
        SharedPreferences.setMockInitialValues({});
        SharedPreferencesAsyncPlatform.instance = staleAsyncGeneration == null
            ? InMemorySharedPreferencesAsync.empty()
            : InMemorySharedPreferencesAsync.withData({
                kSessionGenerationPreferenceKey: staleAsyncGeneration,
              });
        final writer = SessionTokenStore();
        await writer.restore();
        await writer.advanceGeneration();
        final history = NotificationHistory();

        await history.record({'native-a'});

        expect(await history.read({'native-a'}), {'native-a'});
        final keys = await SharedPreferencesAsync().getKeys();
        expect(keys, contains('push.presented.g1.native-a'));
        expect(keys, isNot(contains('push.presented.g7.native-a')));
      });
    }

    test('unbound history rejects pending-only generation state', () async {
      SharedPreferences.setMockInitialValues({
        kSessionGenerationPendingPreferenceKey: 1,
      });
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      final history = NotificationHistory();

      await expectLater(history.record({'uncommitted-a'}), throwsStateError);
      expect(await history.read({'uncommitted-a'}), isEmpty);
      expect(
        (await SharedPreferencesAsync().getKeys())
            .where((key) => key.startsWith('push.presented.')),
        isEmpty,
      );
    });
  });
}
