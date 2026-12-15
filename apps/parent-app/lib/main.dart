import 'dart:async';

import 'package:flutter/material.dart';

import 'app.dart';
import 'api/session_token_store.dart';
import 'core/date_formatting.dart';
import 'core/session_persistence.dart';
import 'core/session_scope.dart';
import 'features/onboarding/startup_screen.dart';
import 'l10n/l10n.dart';
import 'push/foreground_push.dart';
import 'push/local_notifier.dart';
import 'push/notification_tap.dart';
import 'theme/app_theme.dart';
import 'widgets/error_retry_view.dart';

Future<void> restoreStartupSession(
  SessionTokenStore store, {
  Future<void> Function()? clearAccountState,
  Future<void> Function()? cancelNotifications,
  NotificationTapController? notificationTaps,
}) {
  return store.restoreForStartup(cleanup: () async {
    final clear = clearAccountState ?? () => clearDifferentIdentityState();
    await clear();
    final taps = notificationTaps ?? notificationTapController;
    taps.clear();
    if (taps.pendingDestination != null) {
      throw StateError('session_recovery_navigation_cleanup_failed');
    }
    final cancel = cancelNotifications ?? FlutterLocalNotifier.cancelAll;
    await cancel();
  });
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await configureDateFormatting();
  final sessionController = SessionScopeController();
  // #972: capture cold-start and warm notification taps so GoRouter opens `/alerts/:id`
  // after authentication finishes.
  unawaited(FlutterLocalNotifier.registerTapHandlers());
  runApp(ParentStartup(
    controller: sessionController,
    restore: () => restoreStartupSession(sessionController.tokenStore),
    onReady: () {
      // Registered before the first session frame so a wake that arrives while
      // the app is starting or open in the foreground still has a handler
      // (#360, #1028). Startup recovery must succeed before push can work.
      unawaited(enablePushAlerts(
        readSessionGeneration: () => sessionController.tokenStore.generation,
      ));
    },
  ));
}

class ParentStartup extends StatefulWidget {
  const ParentStartup({
    super.key,
    required this.controller,
    required this.restore,
    this.onReady,
    this.child = const FamilyShieldApp(),
  });

  final SessionScopeController controller;
  final Future<void> Function() restore;
  final void Function()? onReady;
  final Widget child;

  @override
  State<ParentStartup> createState() => _ParentStartupState();
}

class _ParentStartupState extends State<ParentStartup> {
  bool _ready = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_restore());
  }

  Future<void> _restore() async {
    try {
      await widget.restore();
      widget.onReady?.call();
      if (!mounted) return;
      setState(() {
        _ready = true;
        _failed = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _failed = true);
    }
  }

  void _retry() {
    setState(() => _failed = false);
    unawaited(_restore());
  }

  @override
  Widget build(BuildContext context) {
    if (_ready) {
      return SessionScope(
        controller: widget.controller,
        child: widget.child,
      );
    }
    return MaterialApp(
      title: 'OSRA',
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(builder: (context) {
        if (_failed) {
          return Scaffold(
            body: ErrorRetryView(
              message: context.l10n.authSignInFailed,
              onRetry: _retry,
              icon: Icons.shield_outlined,
            ),
          );
        }
        return const StartupScreen();
      }),
    );
  }
}
