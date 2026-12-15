import 'dart:async';

import 'package:flutter/material.dart';

import 'app.dart';
import 'core/date_formatting.dart';
import 'core/session_scope.dart';
import 'push/foreground_push.dart';
import 'push/local_notifier.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await configureDateFormatting();
  final sessionController = SessionScopeController();
  await sessionController.tokenStore.restore();
  // Registered before the first frame so a wake that arrives while the app is
  // starting or open in the foreground still has a handler (#360, #1028). Not
  // awaited: on a build with no Firebase config this skips silently by design
  // (#317), and startup must not wait for it.
  unawaited(enablePushAlerts(
    readSessionGeneration: () => sessionController.tokenStore.generation,
  ));
  // #972: capture cold-start and warm notification taps so GoRouter opens `/alerts/:id`
  // after authentication finishes.
  unawaited(FlutterLocalNotifier.registerTapHandlers());
  runApp(SessionScope(
    controller: sessionController,
    child: const FamilyShieldApp(),
  ));
}
