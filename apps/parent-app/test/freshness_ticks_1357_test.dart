import 'package:familyshield_parent/features/map/child_location_view.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_app.dart';

/// #1357 / #1867: a parent leaves the map open. When no new position arrives nothing else rebuilds the
/// screen, so the line itself has to grow old. A line that stays at "Updated just now" is a false statement.
void main() {
  const fresh = ValueKey('freshness-fresh');
  const stale = ValueKey('freshness-stale');

  Future<void> show(WidgetTester tester, DateTime? timestamp, {DateTime Function()? clock}) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [clockProvider.overrideWithValue(clock ?? tester.binding.clock.now)],
      child: localizedTestApp(Scaffold(body: FreshnessLine(timestamp: timestamp))),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('an open screen counts the minutes and turns stale after 30, with no new data', (tester) async {
    // Mutants: no timer (stays "just now"); one timer that is not renewed (stops at 1 min).
    await show(tester, tester.binding.clock.now());
    expect(find.text('Updated just now'), findsOneWidget);

    await tester.pump(const Duration(minutes: 1, seconds: 1));
    expect(find.text('Updated 1 min ago'), findsOneWidget);

    for (var minute = 2; minute <= 29; minute++) {
      await tester.pump(const Duration(minutes: 1));
    }
    expect(find.text('Updated 29 min ago'), findsOneWidget);
    expect(find.byKey(fresh), findsOneWidget);

    await tester.pump(const Duration(minutes: 1));
    expect(find.text('Updated 30 min ago'), findsOneWidget);
    expect(find.byKey(stale), findsOneWidget);
  });

  testWidgets('hours and days keep moving too', (tester) async {
    // Mutant: stop renewing the timer once the text is in hours.
    await show(tester, tester.binding.clock.now().subtract(const Duration(minutes: 59)));
    expect(find.text('Updated 59 min ago'), findsOneWidget);
    await tester.pump(const Duration(minutes: 1, seconds: 1));
    expect(find.text('Updated 1 hour ago'), findsOneWidget);
    await tester.pump(const Duration(hours: 1));
    expect(find.text('Updated 2 hours ago'), findsOneWidget);
    for (var hour = 3; hour <= 24; hour++) {
      await tester.pump(const Duration(hours: 1));
    }
    expect(find.text('Updated 1 day ago'), findsOneWidget);
  });

  testWidgets('a newer position restarts the count from its own time', (tester) async {
    // Mutant: keep the timer of the old position; it fires hours later and the new line stands still.
    await show(tester, tester.binding.clock.now().subtract(const Duration(hours: 5)));
    expect(find.byKey(stale), findsOneWidget);
    await show(tester, tester.binding.clock.now());
    expect(find.text('Updated just now'), findsOneWidget);
    await tester.pump(const Duration(minutes: 1, seconds: 1));
    expect(find.text('Updated 1 min ago'), findsOneWidget);
  });

  testWidgets('back from the background it reads the clock at once', (tester) async {
    // The phone slept: wall time moved, the app's timers did not. Mutant: no resume listener.
    var now = DateTime(2026, 12, 24, 12);
    await show(tester, now, clock: () => now);
    expect(find.text('Updated just now'), findsOneWidget);
    for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    now = now.add(const Duration(minutes: 45));
    for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump();
    expect(find.text('Updated 45 min ago'), findsOneWidget);
    expect(find.byKey(stale), findsOneWidget);
  });

  testWidgets('an unknown time runs no timer, and leaving the screen leaves none behind', (tester) async {
    // The test binding fails the test on a timer that outlives the tree. Mutant: no cancel in dispose.
    await show(tester, null);
    expect(find.byKey(stale), findsOneWidget);
    await show(tester, tester.binding.clock.now());
    await tester.pumpWidget(const SizedBox());
  });

  test('the next change is the next minute, hour or day of age', () {
    // Mutant: tick exactly on the boundary. At 30:00.000 a fix is not yet "older than 30 minutes", so the
    // warning would wait one more minute.
    final now = DateTime(2026, 12, 24, 12);
    Duration next(Duration age) => untilFreshnessChanges(now.subtract(age), now)!;
    const slack = Duration(milliseconds: 1);
    expect(next(Duration.zero), const Duration(minutes: 1) + slack);
    expect(next(const Duration(minutes: 4, seconds: 50)), const Duration(seconds: 10) + slack);
    expect(next(const Duration(minutes: 90)), const Duration(minutes: 30) + slack);
    expect(next(const Duration(hours: 30)), const Duration(hours: 18) + slack);
    // The child's clock runs two minutes ahead: "just now" lasts until the fix is a minute old here.
    expect(next(const Duration(minutes: -2)), const Duration(minutes: 3) + slack);
    expect(untilFreshnessChanges(null, now), isNull);
  });
}
