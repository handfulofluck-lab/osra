import 'dart:async';

import 'package:flutter/material.dart';

/// The one messenger the app shows snackbars through, so a layer with no `BuildContext` — the owner-presence
/// gate answering a refused prompt — can speak without inventing its own overlay (#742).
final GlobalKey<ScaffoldMessengerState> appMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

/// How long an Undo snackbar stays when the caller gives no duration.
const Duration kUndoSnackBarDuration = Duration(seconds: 4);

/// The Undo snackbars that are on screen now, by the messenger showing them.
final Map<ScaffoldMessengerState, ScaffoldFeatureController<SnackBar, SnackBarClosedReason>>
    _openUndoSnackBars = {};

/// Shows a snackbar with the app's Undo action (#1714). An Undo snackbar belongs to one action on one
/// screen and shows once:
///
/// - it **times out** after [duration]. Since Flutter 3.47 a snackbar with an action stays until it is
///   dismissed unless `persist` is false, which is how "Device renamed · Undo" was still on screen long
///   after the rename;
/// - it **replaces** whatever the messenger is showing or has queued, so several actions in a row
///   (reviewing five alerts) do not play five snackbars one after another on later screens;
/// - it **leaves with its screen**: [UndoSnackBarRouteObserver] removes it when a page is opened or
///   closed. The app has one messenger above every screen, so without this the snackbar was re-hosted
///   on the next screen and sat over its buttons.
///
/// The returned controller's `closed` completes with [SnackBarClosedReason.action] only when Undo was
/// tapped; a timeout, a replacement and a screen change are all "not undone".
///
/// [accessibleWindow] is for a caller that **waits** for `closed` before it does the work (#1738, UI/UX
/// Bureau): "Mark as reviewed" tells the server only once the snackbar is gone. Such a caller must not wait
/// for ever, and must not lose the work when the app is put away:
///
/// - with TalkBack or VoiceOver on, the snackbar stays for [accessibleWindow] and then **leaves the screen**
///   as a timeout. An Undo that is still shown must still work, so the window ending closes it;
/// - in either mode, when the app goes to the background (`paused` or `detached`) the snackbar is closed at
///   once as "not undone", so what the screen already shows as done is really done.
///
/// A caller that acts first and offers Undo afterwards passes nothing and keeps the behaviour above.
///
/// [leavesWithPage] false keeps the snackbar on the next page: extra time that is still held goes on being held
/// there, so its Undo has to stay in reach (#1899).
ScaffoldFeatureController<SnackBar, SnackBarClosedReason> showUndoSnackBar(
  ScaffoldMessengerState messenger, {
  required String message,
  required String undoLabel,
  required VoidCallback onUndo,
  Duration duration = kUndoSnackBarDuration,
  Duration? accessibleWindow,
  bool leavesWithPage = true,
  Key? key,
}) {
  // #1733 (UI/UX Bureau): four seconds is not enough to reach "Undo" with TalkBack or VoiceOver, so in that
  // mode the snackbar stays until the parent acts on it or leaves the page — the route observer still takes it
  // away on a page change. Everything else keeps the four-second window.
  final accessible = MediaQuery.maybeOf(messenger.context)?.accessibleNavigation ?? false;
  // Drop what is queued, then take the current one off without its exit animation, so this snackbar is
  // the one on screen from the next frame.
  messenger
    ..clearSnackBars()
    ..removeCurrentSnackBar();
  final controller = messenger.showSnackBar(SnackBar(
    key: key,
    duration: duration,
    persist: accessible,
    content: Text(message),
    action: SnackBarAction(label: undoLabel, onPressed: onUndo),
  ));
  if (leavesWithPage) _openUndoSnackBars[messenger] = controller;
  assert(leavesWithPage || accessibleWindow == null, 'a hold ends by its own timer');
  Timer? windowEnd;
  AppLifecycleListener? lifecycle;
  if (accessibleWindow != null) {
    // Only this snackbar: a later one replaces it in the map, and it has closed by then anyway.
    void close(SnackBarClosedReason reason) {
      if (!identical(_openUndoSnackBars[messenger], controller) || !messenger.mounted) return;
      messenger.removeCurrentSnackBar(reason: reason);
    }

    if (accessible) windowEnd = Timer(accessibleWindow, () => close(SnackBarClosedReason.timeout));
    lifecycle = AppLifecycleListener(onStateChange: (state) {
      if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
        close(SnackBarClosedReason.remove);
      }
    });
  }
  unawaited(controller.closed.whenComplete(() {
    windowEnd?.cancel();
    lifecycle?.dispose();
    if (identical(_openUndoSnackBars[messenger], controller)) _openUndoSnackBars.remove(messenger);
  }));
  return controller;
}

/// Removes every Undo snackbar that is on screen. Each one closes as "not undone".
void closeUndoSnackBars() {
  final open = Map.of(_openUndoSnackBars);
  _openUndoSnackBars.clear();
  for (final messenger in open.keys) {
    if (messenger.mounted) messenger.removeCurrentSnackBar();
  }
}

/// Leaves nothing of the previous sign-in on screen: Undo snackbars close as "not undone", then every other notice
/// in the app's messenger goes, shown or still waiting.
void clearSessionSnackBars() {
  closeUndoSnackBars();
  final messenger = appMessengerKey.currentState;
  if (messenger == null || !messenger.mounted) return;
  messenger
    ..clearSnackBars()
    ..removeCurrentSnackBar();
}

/// Takes Undo snackbars off the screen when the parent moves to another page (#1714). Menus, dialogs and
/// sheets are not pages and leave the snackbar alone.
class UndoSnackBarRouteObserver extends NavigatorObserver {
  void _pageChanged(Route<dynamic>? route) {
    if (route is! PageRoute || _openUndoSnackBars.isEmpty) return;
    // Observers are told during the navigator's build; the messenger may only change after it.
    scheduleMicrotask(closeUndoSnackBars);
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _pageChanged(route);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _pageChanged(route);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => _pageChanged(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) => _pageChanged(newRoute);
}
