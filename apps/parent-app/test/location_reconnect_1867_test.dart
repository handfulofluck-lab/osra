import 'dart:async';
import 'dart:io';

import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_api_client.dart';

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({'jwt': 'fixture'}));
  tearDown(() => FlutterSecureStorage.setMockInitialValues({}));
  test('a dropped channel catches the map up exactly once without a new frame',
      () async {
    // #1867 mutant: only reset the retry counter. A missed fix then stays cached
    // until the next location event. Unconditional refresh also fails on first open.

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final sockets = <WebSocket>[];
    final firstAccepted = Completer<void>();
    server.transform(WebSocketTransformer()).listen((socket) {
      sockets.add(socket);
      if (!firstAccepted.isCompleted) firstAccepted.complete();
    });
    addTearDown(() async {
      await server.close(force: true);
      for (final socket in sockets) {
        await socket.close();
      }
    });

    var tickets = 0;
    var reads = 0;
    var fix = DateTime.utc(2026, 12, 14, 10);
    final api = FakeApiClient({
      'POST /v1/ws-ticket': (_) => {'ticket': 'fixture-${++tickets}'},
      'GET /v1/location/child/latest': (_) {
        reads++;
        return {
          'latest': {'timestamp': fix.toIso8601String()}
        };
      },
    });
    api.raw.options.baseUrl = 'http://${server.address.address}:${server.port}';
    final container = ProviderContainer(
        overrides: [apiClientProvider.overrideWithValue(api)]);
    addTearDown(container.dispose);
    final latest = locationProvider('child');
    container.listen(latest, (_, __) {});
    // An unwatched cache entry must not cause a background request.
    await container.read(locationProvider('inactive').future);
    final before = api.requests.length;
    expect((await container.read(latest.future))?.timestamp, fix);
    final recovered = Completer<void>();
    container.listen(wsRetryCountProvider, (prev, next) {
      if (prev != 0 && next == 0 && !recovered.isCompleted) {
        recovered.complete();
      }
    });
    container.listen(wsProvider, (_, __) {});
    final first = await container.read(wsProvider.future);
    await first!.ready;
    // On Windows the client's handshake can finish before the server callback.
    await firstAccepted.future.timeout(const Duration(seconds: 3));
    await container.pump();
    expect(tickets, 1);
    expect(reads, 1);
    expect(sockets, hasLength(1));

    await sockets.single.close();
    fix = fix.add(const Duration(minutes: 5));
    // The server never sends the missed position over either channel.
    await recovered.future.timeout(const Duration(seconds: 8));
    await container.pump();
    expect(tickets, 2);
    expect((await container.read(latest.future))?.timestamp, fix);
    expect(reads, 2);
    expect(
        api.requests.skip(before).where((r) => r.path.contains('/inactive/')),
        isEmpty);
    expect(api.requests.where((r) => r.path.endsWith('/command')), isEmpty);
  });

  test('a failed retry does not read the map or reset backoff', () async {
    // Mutant: catch up when retry starts instead of after the socket connects.
    final api = FakeApiClient({
      'POST /v1/ws-ticket': (_) => const FakeNetworkError(),
      'GET /v1/location/child/latest': (_) => const {'latest': null},
    });
    final container = ProviderContainer(
        overrides: [apiClientProvider.overrideWithValue(api)]);
    addTearDown(container.dispose);
    final latest = locationProvider('child');
    container.listen(latest, (_, __) {});
    await container.read(latest.future);
    container.read(wsRetryCountProvider.notifier).state = 1;
    expect(await container.read(wsProvider.future), isNull);
    await container.pump();
    expect(container.read(wsRetryCountProvider), 2);
    expect(api.requests.map((r) => r.path), [
      '/v1/location/child/latest',
      '/v1/ws-ticket',
    ]);
  });
}
