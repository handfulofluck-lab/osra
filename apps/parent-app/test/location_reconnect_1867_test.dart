import 'dart:async';
import 'dart:io';

import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

  test('a connection that died without a word is noticed, and the position is read again', () async {
    // Mutant: no pingInterval. The app then waits on the dead connection forever and shows the old position.
    final real = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    real.transform(WebSocketTransformer()).listen((socket) => socket.listen((_) {}));
    addTearDown(() => real.close(force: true));
    // Stands between the two. It lets the greeting through and then nothing more, and never closes, as when the
    // network is gone.
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final accepted = <Socket>[];
    server.listen((app) async {
      accepted.add(app);
      final onward = await Socket.connect(real.address, real.port);
      accepted.add(onward);
      var greeted = false;
      app.listen((bytes) => greeted ? null : onward.add(bytes), onError: (_) {});
      onward.listen((bytes) {
        if (!greeted) app.add(bytes);
        greeted = true;
      }, onError: (_) {});
    });
    addTearDown(() async {
      await server.close();
      for (final socket in accepted) {
        socket.destroy();
      }
    });
    var tickets = 0;
    var fix = DateTime.utc(2026, 12, 25, 10);
    final later = fix.add(const Duration(minutes: 5));
    final api = FakeApiClient({
      'POST /v1/ws-ticket': (_) => {'ticket': 'fixture-${++tickets}'},
      'GET /v1/location/child/latest': (_) => {
            'latest': {'timestamp': fix.toIso8601String()}
          },
    });
    api.raw.options.baseUrl = 'http://${server.address.address}:${server.port}';
    final container = ProviderContainer(overrides: [
      apiClientProvider.overrideWithValue(api),
      wsPingEveryProvider.overrideWithValue(const Duration(milliseconds: 200)),
    ]);
    addTearDown(container.dispose);
    final latest = locationProvider('child');
    final newer = Completer<void>();
    container.listen(latest, (_, next) {
      if (next.valueOrNull?.timestamp == later && !newer.isCompleted) newer.complete();
    });
    await container.read(latest.future);
    container.listen(wsProvider, (_, __) {});
    await (await container.read(wsProvider.future))!.ready;
    expect(tickets, 1);
    fix = later;
    await newer.future.timeout(const Duration(seconds: 15));
    expect(tickets, 2);
  });

  test('a live connection answers and stays', () async {
    // Mutant: close by the clock instead of by a missing answer.
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final sockets = <WebSocket>[];
    server.transform(WebSocketTransformer()).listen((socket) {
      sockets.add(socket);
      socket.listen((_) {});
    });
    addTearDown(() => server.close(force: true));
    final api = FakeApiClient({'POST /v1/ws-ticket': (_) => {'ticket': 'fixture'}});
    api.raw.options.baseUrl = 'http://${server.address.address}:${server.port}';
    final container = ProviderContainer(overrides: [
      apiClientProvider.overrideWithValue(api),
      wsPingEveryProvider.overrideWithValue(const Duration(milliseconds: 100)),
    ]);
    addTearDown(container.dispose);
    container.listen(wsProvider, (_, __) {});
    await (await container.read(wsProvider.future))!.ready;
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(sockets, hasLength(1));
    expect(container.read(wsRetryCountProvider), 0);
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

  test('the first frame after a retry catches up once, and never for a session that ended',
      () async {
    // Mutants: reset the count on the first frame without the refresh; drop the current-session check (#1913).
    SharedPreferences.setMockInitialValues({});
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final accepted = Completer<WebSocket>();
    server.transform(WebSocketTransformer()).listen(accepted.complete);
    addTearDown(() => server.close(force: true));
    var reads = 0;
    final api = FakeApiClient({
      'POST /v1/ws-ticket': (_) => {'ticket': 'fixture'},
      'GET /v1/location/child/latest': (_) {
        reads++;
        return {'latest': null};
      },
    });
    api.raw.options.baseUrl = 'http://${server.address.address}:${server.port}';
    final container = ProviderContainer(
        overrides: [apiClientProvider.overrideWithValue(api)]);
    addTearDown(container.dispose);
    container.listen(locationProvider('child'), (_, __) {});
    await container.read(locationProvider('child').future);
    container.listen(wsProvider, (_, __) {});
    final channel = await container.read(wsProvider.future);
    await channel!.ready;
    final socket = await accepted.future.timeout(const Duration(seconds: 3));
    addTearDown(socket.close);
    await container.pump();
    expect(reads, 1);

    Future<void> frame() async {
      socket.add('{"type":"fixture"}');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await container.pump();
    }

    container.read(wsRetryCountProvider.notifier).state = 1;
    await frame();
    await frame();
    expect(container.read(wsRetryCountProvider), 0);
    expect(reads, 2);

    container.read(wsRetryCountProvider.notifier).state = 1;
    await api.sessionTokenStore.advanceGeneration();
    await frame();
    expect(container.read(wsRetryCountProvider), 1);
    expect(reads, 2);
  });

  testWidgets('after ten failed tries it keeps trying once a minute, but not while the app is hidden',
      (tester) async {
    // Mutants: stop after the tenth try (an open map stays without live updates); keep trying in the background.
    var visible = true;
    final api = FakeApiClient({
      'POST /v1/ws-ticket': (_) => const FakeNetworkError(),
    });
    final container = ProviderContainer(overrides: [
      apiClientProvider.overrideWithValue(api),
      appVisibleProvider.overrideWithValue(() => visible),
    ]);
    container.read(wsRetryCountProvider.notifier).state = kWsFastTries - 1;
    container.listen(wsProvider, (_, __) {});
    Future<void> after(Duration time) async {
      await tester.pump(time);
      await tester.pump();
      await tester.pump();
    }

    int tries() => api.requests.where((r) => r.path == '/v1/ws-ticket').length;
    await after(Duration.zero);
    expect(tries(), 1);
    await after(const Duration(seconds: 30)); // the tenth fast try's own pause
    expect(tries(), 2);
    await after(const Duration(seconds: 59));
    expect(tries(), 2);
    await after(const Duration(seconds: 1));
    expect(tries(), 3);
    await after(kWsSlowRetryEvery);
    expect(tries(), 4);

    visible = false;
    await after(kWsSlowRetryEvery);
    await after(kWsSlowRetryEvery * 5);
    expect(tries(), 4);
    expect(container.read(wsRetryCountProvider), isNot(0), reason: 'so that coming back starts a new try');
    container.dispose();
  });
}
