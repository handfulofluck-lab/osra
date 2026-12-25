import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:familyshield_parent/widgets/fitting_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'frame_capture.dart';
import 'screens/text_fit.dart';

/// The shared parts that show a text whole. Each test names the change to `fitting_text.dart` that breaks it.
void main() {
  setUpAll(loadFrameFonts);

  const root = ValueKey('root');

  Future<void> show(
    WidgetTester tester,
    Widget Function(BuildContext) page, {
    double width = 390,
    double scale = 1,
    bool pushed = false,
    TextDirection direction = TextDirection.ltr,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 800);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(MaterialApp(
      theme: withFrameFonts(AppTheme.light),
      builder: (_, child) => Directionality(textDirection: direction, child: RepaintBoundary(key: root, child: child)),
      home: pushed ? const Scaffold() : Builder(builder: page),
    ));
    if (pushed) {
      tester.state<NavigatorState>(find.byType(Navigator)).push(MaterialPageRoute<void>(builder: page));
      await tester.pumpAndSettle();
    }
  }

  List<CutText> cut(WidgetTester tester) => findCutText(tester.renderObject(find.byKey(root)), tester.view.physicalSize);

  Scaffold field(BuildContext context, String label, {int icons = 0}) => Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: FittingLabel(
            label: label,
            iconsInField: icons,
            builder: (_, inField) => TextField(
              decoration: InputDecoration(
                labelText: inField,
                border: const OutlineInputBorder(),
                suffixIcon: icons == 0 ? null : IconButton(onPressed: () {}, icon: const Icon(Icons.visibility)),
              ),
            ),
          ),
        ),
      );

  group('fittingAppBar', () {
    const short = 'Family';
    const long = 'Réinitialiser la vérification en deux étapes';

    testWidgets('a short title keeps the usual bar', (tester) async {
      await show(tester, (c) => Scaffold(appBar: fittingAppBar(c, title: short)));
      // Breaks when every title gets the room of a long one.
      expect(tester.getSize(find.byType(AppBar)).height, kToolbarHeight);
    });

    for (final (width, scale) in [(390.0, 1.0), (320.0, 2.0)]) {
      testWidgets('a long title is whole at $width px and $scale× text, with Back and an action', (tester) async {
        await show(
          tester,
          (c) => Scaffold(
            appBar: fittingAppBar(c, title: long, actions: [IconButton(onPressed: () {}, icon: const Icon(Icons.refresh))]),
          ),
          width: width,
          scale: scale,
          pushed: true,
        );
        expect(find.byType(BackButton), findsOneWidget);
        // Breaks when the title is one line again, or when the bar keeps its fixed height.
        expect(cut(tester), isEmpty);
        final title = tester.getRect(find.text(long));
        expect(title.height, greaterThan(28));
        expect(title.top, greaterThanOrEqualTo(0));
        expect(title.bottom, lessThanOrEqualTo(tester.getRect(find.byType(AppBar)).bottom));
      });
    }

    testWidgets('a title that fits alone goes to a second line beside Back', (tester) async {
      const title = 'Luluskan permintaan penetapan';
      await show(tester, (c) => Scaffold(appBar: fittingAppBar(c, title: title)), width: 350);
      expect(tester.getSize(find.byType(AppBar)).height, kToolbarHeight);
      await show(tester, (c) => Scaffold(appBar: fittingAppBar(c, title: title)), width: 350, pushed: true);
      // Breaks when `hasLeading` is always false.
      expect(tester.getSize(find.byType(AppBar)).height, greaterThan(kToolbarHeight));
      expect(cut(tester), isEmpty);
    });

    testWidgets('a title that fits alone goes to a second line beside an action', (tester) async {
      const title = 'Luluskan permintaan penetapan';
      final action = IconButton(onPressed: () {}, icon: const Icon(Icons.refresh));
      await show(tester, (c) => Scaffold(appBar: fittingAppBar(c, title: title, actions: [action])), width: 350);
      // Breaks when `actions` are not counted.
      expect(tester.getSize(find.byType(AppBar)).height, greaterThan(kToolbarHeight));
      expect(cut(tester), isEmpty);
    });
  });

  group('FittingLabel', () {
    const long = 'Saisissez à nouveau le nouveau mot de passe s’il vous plaît';

    testWidgets('a label that fits stays in the field', (tester) async {
      await show(tester, (c) => field(c, 'Password'));
      // Breaks when the label always stands above.
      expect(tester.widget<TextField>(find.byType(TextField)).decoration!.labelText, 'Password');
      expect(find.text('Password'), findsOneWidget);
    });

    testWidgets('a label that does not fit stands above, whole', (tester) async {
      await show(tester, (c) => field(c, long));
      // Breaks when the label always stays in the field.
      expect(tester.widget<TextField>(find.byType(TextField)).decoration!.labelText, isNull);
      expect(tester.getRect(find.text(long)).bottom, lessThanOrEqualTo(tester.getRect(find.byType(TextField)).top));
      expect(cut(tester), isEmpty);
    });

    testWidgets('an icon in the field takes room from the label', (tester) async {
      const label = 'Type the new password once again now';
      await show(tester, (c) => field(c, label), width: 360);
      expect(tester.widget<TextField>(find.byType(TextField)).decoration!.labelText, label);
      await show(tester, (c) => field(c, label, icons: 1), width: 360);
      // Breaks when `iconsInField` is not counted.
      expect(tester.widget<TextField>(find.byType(TextField)).decoration!.labelText, isNull);
      expect(cut(tester), isEmpty);
    });

    testWidgets('a screen reader hears the label once, on the field, wherever it stands', (tester) async {
      final semantics = tester.ensureSemantics();
      for (final label in ['Password', long]) {
        await show(tester, (c) => field(c, label));
        final named = <SemanticsData>[];
        bool visit(SemanticsNode node) {
          final data = node.getSemanticsData();
          if (data.label.contains(label)) named.add(data);
          node.visitChildren(visit);
          return true;
        }

        tester.binding.rootPipelineOwner.semanticsOwner?.rootSemanticsNode?.visitChildren(visit);
        tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!.visitChildren(visit);
        // Breaks when the text above is not hidden from screen readers (two), or the field gets no name (none).
        expect(named, hasLength(1), reason: label);
        expect(named.single.flagsCollection.isTextField, isTrue, reason: label);
      }
      semantics.dispose();
    });

    testWidgets('typed text and focus stay when the text size changes', (tester) async {
      const label = 'Type the new password once again';
      await show(tester, (c) => field(c, label));
      await tester.enterText(find.byType(TextField), 'abc');
      final state = tester.state<EditableTextState>(find.byType(EditableText));
      expect(state.widget.focusNode.hasFocus, isTrue);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(find.byType(TextField)).decoration!.labelText, isNull);
      // Breaks without the key around the field: a new field, empty and without the keyboard.
      expect(tester.state<EditableTextState>(find.byType(EditableText)), same(state));
      expect(find.text('abc'), findsOneWidget);
    });

    testWidgets('the width for a dialog is the width a field really gets there', (tester) async {
      for (final width in [320.0, 390.0, 900.0]) {
        late double expected;
        await show(tester, (c) {
          expected = FittingLabel.dialogFieldWidth(c);
          return const Scaffold();
        }, width: width);
        showDialog<void>(
          context: tester.element(find.byType(Scaffold)),
          builder: (_) => const AlertDialog(content: SizedBox(width: 5000, child: TextField())),
        );
        await tester.pumpAndSettle();
        // Breaks when the margins in `dialogFieldWidth` differ from Flutter's.
        expect(tester.getSize(find.byType(TextField)).width, expected, reason: '$width px');
        Navigator.of(tester.element(find.byType(TextField))).pop();
        await tester.pumpAndSettle();
      }
    });
  });

  group('FittingDropdown', () {
    Widget page(String value, {bool flutter = false}) => Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: flutter
                ? DropdownButtonFormField<String>(
                    initialValue: value,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Role', border: OutlineInputBorder()),
                    items: [DropdownMenuItem(value: value, child: Text(value))],
                    onChanged: (_) {},
                  )
                : FittingDropdown<String>(
                    label: 'Role',
                    value: value,
                    items: [DropdownMenuItem(value: value, child: Text(value))],
                    onChanged: (_) {},
                  ),
          ),
        );

    testWidgets("is as tall as Flutter's at normal text", (tester) async {
      await show(tester, (_) => page('Guardian', flutter: true));
      final usual = tester.getSize(find.byType(DropdownButtonFormField<String>)).height;
      await show(tester, (_) => page('Guardian'));
      // Breaks when the margin no longer makes up for the 48 a value takes.
      expect(tester.getSize(find.byType(DropdownButtonFormField<String>)).height, usual);
    });

    for (final (value, width, scale) in [
      ('الولايات المتحدة', 390.0, 1.0),
      ('Amerika Birleşik Devletleri', 320.0, 2.0),
    ]) {
      testWidgets('shows "$value" whole', (tester) async {
        final direction = value.startsWith('A') ? TextDirection.ltr : TextDirection.rtl;
        await show(tester, (_) => page(value), width: width, scale: scale, direction: direction);
        // Breaks with `isDense: true` or a fixed `itemHeight`.
        expect(cut(tester), isEmpty);
      });
    }
  });

  group('WholeWordText', () {
    const bold = TextStyle(fontSize: 22, fontWeight: FontWeight.w700);
    const inner = ValueKey('inner');
    Widget page(String text) => Scaffold(
          body: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: WholeWordText(text, textKey: inner, style: bold),
          ),
        );
    double? size(WidgetTester tester) => tester.widget<Text>(find.byKey(inner)).style?.fontSize;

    testWidgets('keeps the size of a long text whose words fit', (tester) async {
      await show(tester, (_) => page('Visited a website that may not suit their age'), width: 320, scale: 2);
      // Breaks when the whole text is measured instead of its words.
      expect(size(tester), 22);
    });

    for (final text in [
      'Mengunjungi situs web yang mungkin tidak sesuai usianya',
      'Yaşına uygun olmayabilecek bir web sitesini ziyaret etti',
      // Breaks when a no-break space counts as the end of a word.
      'Uygulamada 12\u00A0endişelendirici mesaj',
    ]) {
      testWidgets('breaks no word of "$text"', (tester) async {
        await show(tester, (_) => page(text), width: 320, scale: 2);
        // Breaks with a plain Text, or when the reader's text size is not measured.
        expect(cut(tester), isEmpty);
        expect(size(tester), inInclusiveRange(15, 21.9));
      });
    }
  });
}
