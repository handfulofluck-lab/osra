// Throwaway (verify/alerts-after-long-pause, never merged): notices on a real Android. The server is a fake.
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/date_formatting.dart';
import 'providers/locale_provider.dart' show kAppLocaleKey;
import 'providers/server_provider.dart' show kServerUrlKey;
import 'push/background_push.dart';
import 'push/local_notifier.dart';

class Fake implements HttpClientAdapter {
  Fake(this.status, this.items);
  final int status;
  final List<Object> items;
  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? s, Future<void>? c) async =>
      ResponseBody.fromString(
          jsonEncode(status == 200 && o.path == '/v1/alerts' ? items : {'error': 'unauthorized'}),
          o.path == '/v1/alerts' ? status : 404,
          headers: {Headers.contentTypeHeader: ['application/json']});
  @override
  void close({bool force = false}) {}
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await configureDateFormatting();
  await FlutterLocalNotifier.registerTapHandlers();
  runApp(const MaterialApp(home: Scaffold(body: Center(child: Text('test')))));
  await const FlutterSecureStorage().write(key: 'jwt', value: 'expired');
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(kServerUrlKey, 'http://127.0.0.1:9');
  final now = DateTime.now();
  final late = {
    'id': 'late', 'severity': 'critical', 'category': 'tamper', 'title': 'x', 'body': 'x',
    'metadata': {'type': 'app_uninstalled'}, 'acknowledged': false,
    'createdAt': DateTime(now.year, now.month, now.day - 1, 15, 52).toUtc().toIso8601String(),
  };
  Future<void> step(String name, HttpClientAdapter? a, List<bool> pushes) async {
    for (final sos in pushes) {
      final w = Stopwatch()..start();
      final wake = await buildWake(httpClientAdapter: a);
      final outcome = await wake.run(sos: sos);
      debugPrint('RUN $name sos=$sos outcome=${outcome.name} ms=${w.elapsedMilliseconds}');
      debugPrint('PUSHED $name');
      await Future<void>.delayed(const Duration(seconds: 8));
    }
    debugPrint('SHOT $name');
    await Future<void>.delayed(const Duration(seconds: 40));
  }

  for (final lang in ['en', 'ar']) {
    await prefs.setString(kAppLocaleKey, lang);
    await step('$lang-sos', Fake(401, const []), [true]);
    await FlutterLocalNotifier.cancelAll();
    await step('$lang-removal', Fake(401, const []), [false, false]);
    await step('$lang-both', Fake(401, const []), [true]);
    // The alerts are read: the real one is shown and both notices go.
    await step('$lang-late', Fake(200, [late]), [false]);
    await FlutterLocalNotifier.cancelAll();
    for (final k in await SharedPreferencesAsync().getKeys()) {
      if (k.startsWith('push.presented.')) await SharedPreferencesAsync().remove(k);
    }
  }
  // Nothing listens on this port: a real failed connection.
  await prefs.setString(kAppLocaleKey, 'en');
  await step('en-offline', null, [true]);
  await FlutterLocalNotifier.dismissUnreadNotices();
  await step('en-opened', null, const []);
  await FlutterLocalNotifier.cancelAll();
  await const FlutterSecureStorage().deleteAll();
  await step('en-signedout', Fake(401, const []), [true]);
}
