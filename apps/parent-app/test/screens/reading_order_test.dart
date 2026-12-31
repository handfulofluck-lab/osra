import 'dart:ui' show Tristate;

import 'package:flutter/painting.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_app.dart';
import 'screen_catalog.dart';
import 'screen_harness.dart';

/// The order in which TalkBack and VoiceOver read a page: from top to bottom, and in one row from the side where
/// the language starts. Also: a switch is read once, together with its name.
void main() {
  installNoopLocalNotifications();
  setUpAll(loadGalleryFonts);

  const pages = ['settings', 'settings.sign-out-everywhere-dialog', 'settings-notifications', 'settings-digests'];
  for (final id in pages) {
    final page = screenCatalog.singleWhere((c) => c.id == id);
    for (final language in ['en', 'ar', 'ur']) {
      for (final size in ScreenSize.all) {
        testWidgets('$id, $language, ${size.name}', (tester) async {
          final handle = tester.ensureSemantics();
          late List<({String name, Rect place, bool isSwitch, bool isButton})> read;
          await runScreenCase(
            tester,
            ScreenCase(
              id,
              route: page.route,
              extra: page.extra,
              screen: page.screen,
              routes: page.routes,
              prefs: page.prefs,
              secure: page.secure,
              auth: page.auth,
              overrides: page.overrides,
              open: (driver) async {
                await page.open?.call(driver);
                read = [
                  // The merged data is what a screen reader gets, e.g. a switch together with its name.
                  for (final (node, data) in [
                    for (final node in tester.semantics.simulatedAccessibilityTraversal()) (node, node.getSemanticsData())
                  ])
                    (
                      name: data.label.isEmpty ? data.tooltip : data.label,
                      place: _onScreen(node),
                      isSwitch: data.flagsCollection.isToggled != Tristate.none,
                      isButton: data.flagsCollection.isButton,
                    ),
                ];
              },
            ),
            language: language,
            size: size,
          );
          handle.dispose();

          expect(read.length, greaterThan(2), reason: 'nothing to read');
          final rightToLeft = language != 'en';
          for (var i = 1; i < read.length; i++) {
            final (before, now) = (read[i - 1], read[i]);
            final below = now.place.top >= before.place.bottom - 1;
            final overlap = now.place.top < before.place.bottom - 1 && before.place.top < now.place.bottom - 1;
            final beside = overlap &&
                (rightToLeft ? now.place.center.dx <= before.place.center.dx : now.place.center.dx >= before.place.center.dx);
            // A button inside a line of text comes after that text.
            final inside = before.place.contains(now.place.center);
            expect(below || beside || inside, isTrue, reason: '"${now.name}" at ${now.place} is read after "${before.name}" at ${before.place}');
          }
          final switches = read.where((r) => r.isSwitch).toList();
          expect(switches.where((s) => s.name.trim().isEmpty), isEmpty, reason: 'a switch without its name');
          if (id == 'settings-digests') expect(switches, isNotEmpty);
          for (final s in switches) {
            final name = s.name.split('\n').first;
            final others = read.where((r) => r != s && r.name.contains('\n') && r.name.split('\n').contains(name));
            expect(others, isEmpty, reason: '"$name" is also read inside a longer text');
            expect(switches.where((r) => r.name.split('\n').first == name), hasLength(1), reason: '"$name" is read twice');
          }
          final buttons = [for (final r in read) if (r.isButton) r.name];
          // "Sound" and "Silent" repeat; their group carries the name of the alert.
          if (id != 'settings-notifications') {
            expect(buttons.toSet(), hasLength(buttons.length), reason: 'two buttons with the same name: $buttons');
          }
        });
      }
    }
  }
}

Rect _onScreen(SemanticsNode node) {
  var place = node.rect;
  for (SemanticsNode? n = node; n != null; n = n.parent) {
    final transform = n.transform;
    if (transform != null) place = MatrixUtils.transformRect(transform, place);
  }
  return place;
}
