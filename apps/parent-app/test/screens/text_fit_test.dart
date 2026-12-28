import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'screen_harness.dart';
import 'text_fit.dart';

/// Each row plants one way text gets cut off and names the change to `text_fit.dart` that would miss it.
void main() {
  setUpAll(loadGalleryFonts);

  const screen = Size(320, 640);
  const long = 'Turn on the filter for every phone in the family';

  Future<List<CutText>> faults(WidgetTester t, Widget body) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = screen;
    addTearDown(t.view.reset);
    final report = FlutterError.onError;
    FlutterError.onError = (details) {
      if (!details.exceptionAsString().contains('overflowed by')) report?.call(details);
    };
    try {
      await t.pumpWidget(RepaintBoundary(
        key: const ValueKey('root'),
        child: MaterialApp(
          theme: galleryTheme(ThemeData.light(), 'en'),
          home: Scaffold(body: Align(alignment: Alignment.topLeft, child: body)),
        ),
      ));
    } finally {
      FlutterError.onError = report;
    }
    return findCutText(t.renderObject(find.byKey(const ValueKey('root'))), screen);
  }

  void fault(String name, CutKind kind, Widget body) => testWidgets('finds $name', (t) async {
        final found = await faults(t, body);
        expect(found.map((f) => f.kind), [kind], reason: '$found');
      });

  void fine(String name, Widget body) =>
      testWidgets('leaves alone $name', (t) async => expect(await faults(t, body), isEmpty));

  // Mutant: drop the didExceedMaxLines check.
  fault('text ended with dots', CutKind.shortened,
      const SizedBox(width: 120, child: Text(long, maxLines: 1, overflow: TextOverflow.ellipsis)));
  fault('text that silently loses its last lines', CutKind.shortened,
      const SizedBox(width: 120, child: Text(long, maxLines: 2)));

  // Mutant: measure only the width.
  fault('a box lower than its text', CutKind.boxTooSmall,
      const SizedBox(width: 120, height: 30, child: Text(long)));
  // Mutant: measure only the height.
  fault('one line wider than its box', CutKind.boxTooSmall,
      const SizedBox(width: 120, child: Text(long, softWrap: false)));

  // Mutant: drop the longest-word check.
  fault('a word broken in the middle', CutKind.wordBroken,
      const SizedBox(width: 60, child: Text('Benachrichtigung')));

  // Mutant: stop at the text's own box and never look at what is around it.
  fault('text under the edge of a clipped box', CutKind.hidden,
      const SizedBox(width: 200, height: 20, child: ClipRect(child: OverflowBox(alignment: Alignment.topLeft, maxHeight: 200, child: Text(long)))));

  // Mutant: drop the comparison with the screen.
  fault('text pushed off the screen', CutKind.offScreen,
      Transform.translate(offset: const Offset(250, 0), child: const Text('Save the changes')));

  // Mutant: drop the OVERFLOWING check.
  fault('a row too small for its children', CutKind.overflow,
      const SizedBox(width: 100, child: Row(children: [Text('One'), SizedBox(width: 90)])));

  // Mutant: skip everything screen readers skip. The text is painted, so a parent sees it cut.
  fault('cut text that screen readers are told to skip', CutKind.shortened,
      const ExcludeSemantics(child: SizedBox(width: 120, child: Text(long, maxLines: 1))));

  fine('text that fits', const SizedBox(width: 300, child: Text(long)));
  // Mutant: treat a scroll view like any other clip.
  fine('text further down a list',
      SizedBox(height: 100, child: ListView(children: [for (var i = 0; i < 9; i++) Text('Row $i')])));
  fine('text further along a sideways scroll view',
      SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(children: [for (var i = 0; i < 30; i++) Text('Tab $i ')])));
  // Mutant: walk children that are not painted.
  fine('text that is not shown',
      const Offstage(child: SizedBox(width: 60, child: Text(long, maxLines: 1))));
  // Mutant: drop the exception for initials.
  fine('a whole letter in a small circle',
      const CircleAvatar(radius: 14, child: Text('M', style: TextStyle(fontSize: 24, height: 1.5))));
  fine('an e-mail address that has to break',
      const SizedBox(width: 90, child: Text('second.parent@example.com')));

  // Mutant: drop the exception for hyphens.
  fine('a code that breaks only after its hyphens',
      const SizedBox(width: 90, child: Text('XXXX-XXXX-XXXX-XXXX')));
  // Mutant: leave alone every text with a hyphen in it.
  fault('a word broken in the middle beside a hyphen', CutKind.wordBroken,
      const SizedBox(width: 60, child: Text('E-Mail-Benachrichtigung')));

  // Mutant: check a scroll view's other direction as if it scrolled too.
  fault('a list row cut at the side', CutKind.hidden,
      SizedBox(width: 100, height: 100, child: ListView(children: const [
        OverflowBoxRow(),
      ])));
}

class OverflowBoxRow extends StatelessWidget {
  const OverflowBoxRow({super.key});

  @override
  Widget build(BuildContext context) => const SizedBox(
        height: 30,
        child: OverflowBox(alignment: Alignment.topLeft, maxWidth: 400, child: Text(long, softWrap: false)),
      );

  static const long = 'Turn on the filter for every phone';
}
