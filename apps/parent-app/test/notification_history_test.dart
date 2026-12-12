import 'package:familyshield_parent/push/notification_history.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class MemoryEntries implements SharedPreferencesAsync {
  final entries = <String>{};

  @override
  Future<Set<String>> getKeys({Set<String>? allowList}) async =>
      entries.intersection(allowList ?? entries);

  @override
  Future<void> setBool(String key, bool value) async {
    expect(value, isTrue);
    entries.add(key);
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
}
