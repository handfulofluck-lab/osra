import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/models.dart';
import '../core/session_scope.dart';
import '../widgets/unsaved_child_notice.dart';
import 'auth_provider.dart';
import 'family_provider.dart';

/// Sends extra time for today and refreshes what shows it. It takes the container, so it also works when the page
/// it was tapped on has gone.
Future<void> sendExtraTime(ProviderContainer container, String childId, int minutes) async {
  await container.read(apiClientProvider).raw.post(
    '/v1/controls/children/$childId/bonus',
    data: {'minutes': minutes},
  );
  final devices = container.read(familyProvider).valueOrNull?.devicesFor(childId) ?? const <Device>[];
  container.invalidate(rulesProvider(childId));
  container.invalidate(familyProvider);
  // The ring reads today's grants from the command history (computeHomeTimeSummary), so that provider has to be
  // refreshed too or the number cannot move until the screen is left.
  for (final device in devices) {
    container.invalidate(deviceCommandHistoryProvider(device.id));
  }
}

class _Hold {
  _Hold(this.minutes, this.timer, {required this.release, required this.sendQuietly});

  final int minutes;
  final Timer timer;

  /// Tells the page, if it is still there, that nothing is held any more.
  final VoidCallback release;
  final VoidCallback sendQuietly;
}

/// One hold per child for the whole app: Home and Screen time offer the same extra time.
final Map<String, _Hold> _holds = {};

/// Holds [minutes] for [childId] for [hold], so the parent can tap Undo, then sends them (#1899).
///
/// Leaving the page is not an Undo, so the hold outlives it. Only [cancelExtraTimeHold] or a sign-out stops it.
///
/// While the page is still there ([onPage] is asked with `State.mounted`), [send] does it, with the page's own words.
/// Once it has gone, the time is sent from here, [undoBar] is closed because Undo has nothing left to stop, and a
/// failure names the child.
///
/// A second tap for the same child, after coming back or on another page, starts the hold over, and [onReplaced]
/// tells the first page that its hold is gone. If it is for another amount, the first
/// amount is sent at once: nobody tapped Undo on it, and its Undo has just left the screen.
void holdExtraTime(
  BuildContext context, {
  required String childId,
  required int minutes,
  required Duration hold,
  required ScaffoldFeatureController<SnackBar, SnackBarClosedReason> undoBar,
  required bool Function() onPage,
  required VoidCallback send,
  required VoidCallback onReplaced,
}) {
  final container = ProviderScope.containerOf(context, listen: false);
  final session = container.read(sessionScopeControllerProvider);
  final generation = session.generation;
  final unsaved = UnsavedChildNotice.of(context, childId: childId, page: 'screen-time');
  final messenger = ScaffoldMessenger.of(context);
  var barShown = true;
  unawaited(undoBar.closed.whenComplete(() => barShown = false));

  Future<void> sendWithoutPage() async {
    if (generation != session.generation) return;
    try {
      await sendExtraTime(container, childId, minutes);
    } catch (_) {
      unsaved.show();
    }
  }

  final earlier = _holds.remove(childId);
  if (earlier != null) {
    earlier.timer.cancel();
    earlier.release();
    if (earlier.minutes != minutes) earlier.sendQuietly();
  }
  late final _Hold mine;
  mine = _Hold(
    minutes,
    Timer(hold, () {
      if (identical(_holds[childId], mine)) _holds.remove(childId);
      if (generation != session.generation) return;
      if (onPage()) {
        send();
        return;
      }
      if (barShown && messenger.mounted) undoBar.close();
      unawaited(sendWithoutPage());
    }),
    release: () {
      if (onPage()) onReplaced();
    },
    sendQuietly: () => unawaited(sendWithoutPage()),
  );
  _holds[childId] = mine;
}

/// Undo: the time held for [childId] is not sent.
void cancelExtraTimeHold(String childId) => _holds.remove(childId)?.timer.cancel();
