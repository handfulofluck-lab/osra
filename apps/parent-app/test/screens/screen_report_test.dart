import 'package:flutter_test/flutter_test.dart';

import '../../tool/screen_report.dart';

/// Decides whether a pull request may pass, so each row says what a wrong report would let through.
void main() {
  ScreenResult result(String language, {List<String> cut = const [], List<String> broken = const [], int pictures = 2, List<String> shown = const ['HomeScreen']}) =>
      ScreenResult(
        language: language,
        screen: 'home',
        size: '320-200',
        pictures: [for (var i = 0; i < pictures; i++) '$language/home.${i == 0 ? 'light' : 'dark'}.320-200.png'],
        broken: broken,
        shown: shown,
        cut: [for (final text in cut) (kind: 'shortened', text: text, detail: '1 px')],
      );

  ScreenReport report({ScreenResult? turkish, Set<String> known = const {}, Set<String> classes = const {'HomeScreen'}}) => ScreenReport(
        [for (final l in languages) if (l == 'tr' && turkish != null) turkish else result(l)],
        known: known,
        classesInApp: {...classes, ...withoutPicture.keys},
      );

  const line = 'tr | 320-200 | home | shortened | Kaydet';

  test('passes when nothing is cut off', () => expect(report().passed, isTrue));

  // Mutant: only print new faults.
  test('fails on a text that was fine before', () {
    final r = report(turkish: result('tr', cut: ['Kaydet']));
    expect(r.passed, isFalse);
    expect(r.fresh, {line});
    expect(r.markdown(), contains(line));
  });

  // Mutant: ignore the known list. Then today's faults would stop every pull request.
  test('passes a fault everybody knows', () =>
      expect(report(turkish: result('tr', cut: ['Kaydet']), known: {line}).passed, isTrue));

  // Mutant: compare without the language or the screen.
  test('a fault known in one language is new in another', () =>
      expect(report(turkish: result('tr', cut: ['Kaydet']), known: {line.replaceFirst('tr', 'fr')}).passed, isFalse));

  // Mutant: fail on a fixed fault; then every repair would need this list too.
  test('a repaired text passes and is named', () {
    final r = report(known: {line});
    expect(r.passed, isTrue);
    expect(r.fixed, {line});
  });

  // Mutants: count a crashed screen, a missing picture or a missing language as "no text cut off".
  test('fails when a screen broke', () => expect(report(turkish: result('tr', broken: ['error: x'])).passed, isFalse));
  test('fails without a dark picture', () => expect(report(turkish: result('tr', pictures: 1)).passed, isFalse));
  test('fails when a language did not run', () {
    final r = ScreenReport([for (final l in languages.skip(1)) result(l)], known: const {}, classesInApp: withoutPicture.keys.toSet());
    expect(r.passed, isFalse);
  });
  test('fails without any result', () =>
      expect(ScreenReport(const [], known: const {}, classesInApp: withoutPicture.keys.toSet()).passed, isFalse));

  // Mutant: trust the hand-written list instead of what was on screen.
  test('fails when a screen of the app is in no picture', () {
    final r = report(classes: {'HomeScreen', 'NewDialog'});
    expect(r.passed, isFalse);
    expect(r.problems.single, contains('NewDialog'));
  });

  test('the list of known faults reads back as it was written', () => expect(parseKnown(renderKnown({line, 'b'})), {line, 'b'}));

  // Mutant: put the texts into the page as they are.
  test('a text cannot break out of the page', () {
    final page = report(turkish: result('tr', cut: ['</script><b>x'])).html('tr');
    expect('</script>'.allMatches(page).length, 1);
    expect(page, contains(r'\u003c/script>'));
  });
}
