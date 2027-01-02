import 'dart:io';

import 'package:familyshield_parent/api/parent_secure_storage.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

/// osra#633, row 7: how the sign-in is kept on an iPhone. The package picks its iPhone options on an iPhone only, so
/// these rows read the options and the sources; the behaviour itself is row S6 of the combined-build test plan.
void main() {
  // Mutants: another setting, a synchronised one.
  test('what is stored stays on this iPhone and can be read while it is locked', () {
    final options = parentSecureStorage.iOptions.toMap();
    expect(options['accessibility'], 'first_unlock_this_device');
    expect(options['synchronizable'], 'false');
  });

  // Mutant: deleting with the setting of the new build leaves what an earlier build stored.
  test('deleting finds an entry whatever setting it was stored with', () {
    final options = ParentSecureStorage.deleteOptions.toMap();
    expect(options.containsKey('accessibility'), isFalse);
    expect(options['accountName'], parentSecureStorage.iOptions.toMap()['accountName'], reason: 'the same entries');
    expect(options['synchronizable'], 'false');
    expect(File('lib/api/parent_secure_storage.dart').readAsStringSync(),
        contains('iOptions: iOptions ?? deleteOptions,'));
  });

  // Mutant: one of the files makes its own storage object again.
  test('no other place in the app makes a storage object or names an iPhone setting', () {
    final own = [
      for (final file in Directory('lib').listSync(recursive: true).whereType<File>())
        if (file.path.endsWith('.dart') &&
            RegExp(r'(?<!Parent|class )\bFlutterSecureStorage\(|IOSOptions\(').hasMatch(file.readAsStringSync()))
          file.path.replaceAll(r'\', '/'),
    ];
    expect(own, ['lib/api/parent_secure_storage.dart']);
    for (final path in ['lib/api/session_token_store.dart', 'lib/api/mfa_reset_store.dart', 'lib/push/background_push.dart']) {
      expect(File(path).readAsStringSync(), contains('parentSecureStorage'), reason: path);
    }
  });

  test('it stores, reads and deletes like the storage it replaces', () async {
    FlutterSecureStorage.setMockInitialValues({'jwt': 'made up'});
    expect(await parentSecureStorage.read(key: 'jwt'), 'made up');
    await parentSecureStorage.write(key: 'refresh', value: 'made up too');
    await parentSecureStorage.delete(key: 'jwt');
    expect(await const FlutterSecureStorage().readAll(), {'refresh': 'made up too'});
  });
}
