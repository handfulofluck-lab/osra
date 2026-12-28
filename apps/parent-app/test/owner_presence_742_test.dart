import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/core/owner_presence.dart';

/// #742 (Karim, 26 Nov "only risky actions"): the phone's owner is asked **only** before the actions
/// that cannot be undone through the app — unpairing a device and deleting a child (the child-PIN reset
/// row joins when the #894 route lands). Everything else, including rule saves and pause/lock/ring,
/// stays one tap.
///
/// Mutants: adding a path allowlist that misses an exact match, or gating every mutation again, fails a
/// row below in one direction or the other.
void main() {
  // A plain `test` still needs the binding before it may touch a method channel; with it, the absent
  // local_auth plugin answers exactly as it would on a platform that skipped registration.
  TestWidgetsFlutterBinding.ensureInitialized();

  group('OwnerPresencePolicy — exactly the irreversible actions', () {
    test('unpairing a device needs the owner', () {
      expect(OwnerPresencePolicy.requiresPresence('DELETE', '/v1/devices/dev-1'), isTrue);
      expect(OwnerPresencePolicy.requiresPresence('delete', '/v1/devices/dev-1'), isTrue);
    });

    test('deleting a child needs the owner', () {
      expect(
        OwnerPresencePolicy.requiresPresence('DELETE', '/v1/family/children/child-1'),
        isTrue,
      );
    });

    test('ordinary settings changes stay one tap', () {
      for (final (method, path) in [
        ('POST', '/v1/rules/child-1'),
        ('PATCH', '/v1/rules/child-1'),
        ('POST', '/v1/controls/children/child-1/pause'),
        ('POST', '/v1/controls/children/child-1/bonus'),
        ('POST', '/v1/devices/dev-1/command'),
        ('DELETE', '/v1/alerts/alert-1/feedback'),
      ]) {
        expect(
          OwnerPresencePolicy.requiresPresence(method, path),
          isFalse,
          reason: '$method $path must not prompt',
        );
      }
    });

    test('a similar-looking route does not inherit the prompt', () {
      expect(OwnerPresencePolicy.requiresPresence('POST', '/v1/devices/dev-1'), isFalse);
      expect(OwnerPresencePolicy.requiresPresence('DELETE', '/v1/devices'), isFalse);
      expect(OwnerPresencePolicy.requiresPresence('DELETE', '/v1/devices/a/b'), isFalse);
      expect(OwnerPresencePolicy.requiresPresence('DELETE', '/v1/family/children'), isFalse);
      expect(OwnerPresencePolicy.requiresPresence('DELETE', '/v1/family/children/a/extra'), isFalse);
    });
  });

  group('OwnerPresenceGate — three answers, never a fallback', () {
    OwnerPresenceGate gate({
      required bool supported,
      required bool approved,
    }) =>
        OwnerPresenceGate.forTest(
          isSupported: () async => supported,
          authenticate: (_) async => approved,
        );

    test('the OS approval is authorised', () async {
      expect(await gate(supported: true, approved: true).authorise('Unlock'),
          OwnerPresence.authorised);
    });

    test('a dismissed prompt is cancelled, not allowed', () async {
      expect(await gate(supported: true, approved: false).authorise('Unlock'),
          OwnerPresence.cancelled);
    });

    test('a phone with nothing to ask for is unavailable, never allowed', () async {
      expect(await gate(supported: false, approved: true).authorise('Unlock'),
          OwnerPresence.unavailable);
    });

    test('a build with no local_auth plugin refuses instead of throwing', () async {
      // `flutter test` registers no plugin, which is the same shape as a platform that skipped it: the
      // gate must answer "nothing to ask" and let the caller refuse, never leak a MissingPluginException
      // into the request path.
      expect(await OwnerPresenceGate().authorise('Unlock'), OwnerPresence.unavailable);
    });
  });

  group('guardRiskyAction', () {
    test('a refused prompt throws and the caller sends nothing', () async {
      var asked = 0;
      await expectLater(
        guardRiskyAction(
          method: 'DELETE',
          path: '/v1/devices/dev-1',
          askOwner: (_) async {
            asked++;
            return OwnerPresence.cancelled;
          },
          reason: 'Unlock',
        ),
        throwsA(isA<OwnerPresenceRequired>()),
      );
      expect(asked, 1);
    });

    test('an ordinary mutation never asks', () async {
      var asked = 0;
      await guardRiskyAction(
        method: 'POST',
        path: '/v1/rules/child-1',
        askOwner: (_) async {
          asked++;
          return OwnerPresence.authorised;
        },
        reason: 'Unlock',
      );
      expect(asked, 0);
    });

    test('each approved action gets its own prompt', () async {
      var asked = 0;
      for (var i = 0; i < 2; i++) {
        await guardRiskyAction(
          method: 'DELETE',
          path: '/v1/family/children/child-1',
          askOwner: (_) async {
            asked++;
            return OwnerPresence.authorised;
          },
          reason: 'Unlock',
        );
      }
      expect(asked, 2, reason: 'no caching across actions (Ahmed, #742 condition 4)');
    });
  });
}
