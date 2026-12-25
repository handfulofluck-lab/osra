import 'dart:async';

import 'package:flutter/widgets.dart';

import '../api/models.dart';
import 'local_notifier.dart';
import 'notification_history.dart';

/// osra#2088: what the open app tells the push side once it has the alerts itself. Both do nothing while the app
/// is in the background, where a realtime frame can still load a list that nobody is looking at.
bool get _appIsOpen {
  try {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null || state == AppLifecycleState.resumed;
  } catch (_) {
    return false; // No binding: nothing is on a screen.
  }
}

/// The app has read the alerts, so the notices that said "open OSRA" are answered.
void noteAlertsRead() {
  if (_appIsOpen) unawaited(FlutterLocalNotifier.dismissUnreadNotices());
}

/// The parent has [alerts] on the screen: a later wake does not ring for them again.
void noteAlertsSeen(Iterable<Alert> alerts) {
  if (_appIsOpen) unawaited(NotificationHistory().recordSeenInApp(alerts));
}
