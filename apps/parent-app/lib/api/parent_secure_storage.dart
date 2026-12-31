import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// The one place that says how the app keeps the sign-in on the phone (osra#633, row 7). Everything that stores or
/// reads it uses this object, never a `FlutterSecureStorage` of its own.
///
/// On an iPhone what is stored stays on that phone, also when a backup is restored on another one. It can be read
/// while the phone is locked, once it was unlocked after a restart, so an alert that arrives then can be fetched.
const parentSecureStorage = ParentSecureStorage();

class ParentSecureStorage extends FlutterSecureStorage {
  const ParentSecureStorage()
      : super(iOptions: const IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device));

  /// The package deletes only what was stored with the same setting, and reads whatever is there. So deleting names no
  /// setting: signing out also removes what an earlier build stored.
  static const deleteOptions = IOSOptions(accessibility: null);

  @override
  Future<void> delete({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) =>
      super.delete(
        key: key,
        iOptions: iOptions ?? deleteOptions,
        aOptions: aOptions,
        lOptions: lOptions,
        webOptions: webOptions,
        mOptions: mOptions,
        wOptions: wOptions,
      );
}
