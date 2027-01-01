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

    testWidgets('a subtitle keeps the usual bar at normal text and stands whole at large text', (tester) async {
      Widget page(BuildContext c) => Scaffold(appBar: fittingAppBar(c, title: short, subtitle: 'Maya'));
      await show(tester, page);
      expect(tester.getSize(find.byType(AppBar)).height, kToolbarHeight);
      await show(tester, page, width: 320, scale: 2);
      // Breaks when the height of the subtitle is not counted.
      expect(cut(tester), isEmpty);
      expect(tester.getSize(find.byType(AppBar)).height, greaterThan(kToolbarHeight));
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

  // Mutants: leave `form` out of `inside`; leave the icons of the other fields out.
  for (final (name, icons, above) in [('Password', 1, false), ('Mot de passe OSRA', 0, false), ('Mot de passe OSRA', 1, true)]) {
    testWidgets('a form with "$name", $icons icon(s): every name ${above ? 'above' : 'inside'}', (tester) async {
      final form = [('Email', 0), (name, icons)];
      await show(
        tester,
        (c) => Scaffold(
          body: Column(children: [
            for (final (label, icons) in form)
              FittingLabel(
                label: label,
                iconsInField: icons,
                form: form,
                builder: (_, inField) => TextField(decoration: InputDecoration(labelText: inField)),
              ),
          ]),
        ),
        width: 320,
        scale: 2,
      );
      final inField = [for (final f in tester.widgetList<TextField>(find.byType(TextField))) f.decoration!.labelText];
      expect(inField, above ? [null, null] : ['Email', name]);
    });
  }

  // Mutant: take `selectedItemBuilder` out, and the field stays as tall as its longest choice.
  testWidgets('a FittingDropdown is as tall as the chosen value, not as the longest choice', (tester) async {
    var value = 'short';
    late StateSetter set;
    await show(
      tester,
      (c) => Scaffold(
        body: StatefulBuilder(builder: (_, setState) {
          set = setState;
          return Column(children: [
            const SizedBox(height: 24),
            FittingDropdown<String>(
              label: 'Region',
              value: value,
              items: const [
                DropdownMenuItem(value: 'short', child: Text('Other')),
                DropdownMenuItem(value: 'long', child: Text('United States of America')),
              ],
              onChanged: (v) => set(() => value = v!),
            ),
          ]);
        }),
      ),
      width: 320,
      scale: 2,
    );
    final field = find.byType(FittingDropdown<String>);
    final low = tester.getSize(field).height;
    await tester.tap(field);
    await tester.pumpAndSettle();
    await tester.tap(find.text('United States of America').last);
    await tester.pumpAndSettle();
    expect(value, 'long');
    expect(tester.getSize(field).height, greaterThan(low + 40));
    expect(cut(tester), isEmpty);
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

  group('LargeTextTheme', () {
    Future<(double, double)> dialogWidths(WidgetTester tester, double scale) async {
      late double field;
      await show(
        tester,
        (c) => LargeTextTheme(
          child: Builder(builder: (c) {
            field = FittingLabel.dialogFieldWidth(c);
            return const Scaffold(body: AlertDialog(content: SizedBox(width: 5000, child: TextField())));
          }),
        ),
        width: 320,
        scale: scale,
      );
      return (tester.getSize(find.byType(TextField)).width, field);
    }

    testWidgets('large text gives a dialog more width, and a field there knows it', (tester) async {
      final (width, field) = await dialogWidths(tester, 2);
      // Breaks when the dialog keeps its usual margins.
      expect(width, 320 - 2 * 12 - 2 * 8);
      // Breaks when `dialogFieldWidth` counts Flutter's margins instead of the theme's, or the padding of normal text.
      expect(field, width);
    });

    testWidgets('a dialog with a short title is as wide as the others at large text', (tester) async {
      await show(
        tester,
        (c) => const LargeTextTheme(
          child: Scaffold(body: AlertDialog(title: Text('Hi'), content: SizedBox(width: 10, height: 10))),
        ),
        width: 320,
        scale: 2,
      );
      final sheet = find.descendant(of: find.byType(AlertDialog), matching: find.byType(Material)).first;
      // Breaks when the theme leaves Flutter's own least width of 280: field names are cut then.
      expect(tester.getSize(sheet).width, 320 - 2 * 12);
    });

    testWidgets('normal text keeps the usual margins', (tester) async {
      // Breaks when every text size gets the wide dialog.
      expect(await dialogWidths(tester, 1), (192.0, 192.0));
    });

    for (final (scale, room) in [(1.0, 0.0), (2.0, 8.0)]) {
      testWidgets('a button with several lines has $room above and below them at $scale× text', (tester) async {
        await show(
          tester,
          (c) => LargeTextTheme(
            child: Scaffold(
              body: Column(children: [
                FilledButton(onPressed: () {}, child: const Text('A long name for a button that needs several lines')),
                OutlinedButton(onPressed: () {}, child: const Text('A long name for a button that needs several lines')),
                ElevatedButton(onPressed: () {}, child: const Text('A long name for a button that needs several lines')),
              ]),
            ),
          ),
          width: 180,
          scale: scale,
        );
        for (final type in [FilledButton, OutlinedButton, ElevatedButton]) {
          final shape = find.descendant(of: find.byType(type), matching: find.byType(Material));
          final text = find.descendant(of: find.byType(type), matching: find.byType(Text));
          // Breaks when one of the three kinds is left out of the theme, or when normal text gets the room too.
          expect(tester.getSize(shape).height, tester.getSize(text).height + 2 * room, reason: '$type');
        }
      });
    }

    testWidgets("a message's button stands below its words at large text", (tester) async {
      await show(
        tester,
        (c) => LargeTextTheme(
          child: Scaffold(
            body: Builder(
              builder: (c) => TextButton(
                onPressed: () => ScaffoldMessenger.of(c).showSnackBar(
                  SnackBar(content: const Text('Disemak'), action: SnackBarAction(label: 'Buat', onPressed: () {})),
                ),
                child: const Text('Show'),
              ),
            ),
          ),
        ),
        width: 320,
        scale: 2,
      );
      await tester.tap(find.text('Show'));
      await tester.pumpAndSettle();
      // Breaks when the theme leaves Flutter's own limit, which measures the button without the large text.
      expect(tester.getTopLeft(find.text('Buat')).dy, greaterThan(tester.getBottomLeft(find.text('Disemak')).dy));
    });
  });

  testWidgets('a FittingChip holds its whole name at every width, at 200 %', (tester) async {
    for (var width = 100.0; width <= 160; width += 4) {
      await show(
        tester,
        (c) => Scaffold(body: Align(child: SizedBox(width: width, child: const Wrap(children: [FittingChip('Two words')])))),
        width: 320,
        scale: 2,
      );
      // Breaks when the margins go back to the chip: where only they no longer fit, the second line is cut off.
      expect(cut(tester), isEmpty, reason: 'width $width');
    }
  });

  // Mutant: Flutter's half circles at the ends; the first and last word then stand at the curve.
  testWidgets('choices beside each other have flat ends at large text', (tester) async {
    await show(
      tester,
      (c) => LargeTextTheme(
        child: Scaffold(
          body: SegmentedButton<int>(
            segments: const [ButtonSegment(value: 7, label: Text('7')), ButtonSegment(value: 30, label: Text('30'))],
            selected: const {7},
            onSelectionChanged: (_) {},
          ),
        ),
      ),
      width: 320,
      scale: 2,
    );
    final style = SegmentedButtonTheme.of(tester.element(find.byType(SegmentedButton<int>))).style!;
    expect(style.shape!.resolve({}), isA<RoundedRectangleBorder>());
  });

  // Mutants: half circles again; the lines of a long name at the left edge.
  for (final (scale, wraps) in [(1.0, false), (2.0, true)]) {
    testWidgets('buttons with a long name, at $scale× text', (tester) async {
      await show(
        tester,
        (c) => LargeTextTheme(
          child: Scaffold(
            body: Column(children: [
              FilledButton(onPressed: () {}, child: const Text('Withdraw consent from now on')),
              TextButton(onPressed: () {}, child: const Text('Keep the consent as it is now')),
            ]),
          ),
        ),
        width: 320,
        scale: scale,
      );
      final button = find.byType(FilledButton);
      final shape = tester.widget<Material>(find.descendant(of: button, matching: find.byType(Material))).shape;
      expect(shape, wraps ? isA<RoundedRectangleBorder>() : isA<StadiumBorder>());
      final name = tester.widget<RichText>(find.descendant(of: button, matching: find.byType(RichText)));
      expect(name.textAlign, wraps ? TextAlign.center : TextAlign.start);
      final text = tester.widget<RichText>(find.descendant(of: find.byType(TextButton), matching: find.byType(RichText)));
      expect(text.textAlign, wraps ? TextAlign.center : TextAlign.start);
    });
  }

  for (final selected in [false, true]) {
    testWidgets('a FittingChoiceChip holds its whole name at 200 %, selected: $selected', (tester) async {
      for (var width = 130.0; width <= 260; width += 10) {
        await show(
          tester,
          (c) => Scaffold(
            body: Align(
              child: SizedBox(
                width: width,
                child: Wrap(children: [FittingChoiceChip('Two words', selected: selected, onSelected: (_) {})]),
              ),
            ),
          ),
          width: 320,
          scale: 2,
        );
        // Breaks when the check mark or the margins go back to the chip: the second line is then cut off.
        expect(cut(tester), isEmpty, reason: 'width $width');
      }
      // Breaks when the chosen chip differs from the others by its colour only.
      expect(find.byIcon(Icons.check), selected ? findsOneWidget : findsNothing);
      // Breaks when a screen reader no longer hears which one is chosen.
      expect(tester.getSemantics(find.byType(ChoiceChip)).flagsCollection.isSelected.toBoolOrNull(), selected);
    });
  }

  for (final (scale, above) in [(1.0, false), (2.0, true)]) {
    testWidgets('FittingSwitchTile at $scale× text: one switch for a screen reader, that works', (tester) async {
      var on = false;
      await show(
        tester,
        (c) => Scaffold(
          body: FittingSwitchTile(
            title: 'Résumé hebdomadaire',
            subtitle: const Text('Un résumé'),
            value: false,
            onChanged: (v) => on = v,
          ),
        ),
        width: 320,
        scale: scale,
      );
      // Breaks when the name stays beside the switch at large text, or leaves it at normal text.
      expect(tester.getRect(find.text('Résumé hebdomadaire')).bottom <= tester.getRect(find.byType(Switch)).top, above);
      // Breaks when the name that stands above is no longer read with its switch.
      expect(tester.getSemantics(find.byType(Switch)).label, contains('Résumé hebdomadaire'));
      expect(cut(tester), isEmpty);
      await tester.tap(find.byType(Switch));
      expect(on, isTrue);
    });
  }

  // Mutants: the margins or the icon left out of the sum; the usual chip for every name; the other chip for every name.
  for (final scale in [1.0, 1.4, 2.0]) {
    for (final direction in TextDirection.values) {
      testWidgets('a WholeNameChip is Flutter\'s chip where the name fits, and whole where not, at $scale ${direction.name}',
          (tester) async {
        var usual = 0, wrapped = 0;
        for (final icon in [null, Icons.chat]) {
          for (final style in [null, AppTheme.light.textTheme.labelMedium]) {
            for (var width = 120.0 * scale; width <= 190 * scale; width += 3) {
              Future<Size> size(Widget chip) async {
                await show(tester, (c) => Scaffold(body: Align(child: SizedBox(width: width, child: Wrap(children: [chip])))),
                    width: 600, scale: scale, direction: direction);
                return tester.getSize(find.byType(Chip));
              }

              const name = 'WhatsApp (copy)';
              final flutters = await size(Chip(
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                avatar: icon == null ? null : Icon(icon, size: 16),
                label: Text(name, style: style),
              ));
              // As wide as its room, it may already be squeezed by less than a pixel.
              final fits = cut(tester).isEmpty && flutters.width < width;
              final ours = await size(WholeNameChip(name, icon: icon, style: style));
              final why = 'width $width, icon $icon, style $style';
              expect(cut(tester), isEmpty, reason: why);
              if (fits) {
                usual++;
                expect(ours, flutters, reason: why);
              } else {
                wrapped++;
              }
            }
          }
        }
        expect(usual, greaterThan(10));
        expect(wrapped, greaterThan(10));
      });
    }
  }

  // Mutant: the usual spaces inside the brackets.
  testWidgets('a WholeNameChip breaks its name before a bracket, not inside it', (tester) async {
    await show(
      tester,
      (c) => const Scaffold(
        body: Align(child: SizedBox(width: 280, child: Wrap(children: [WholeNameChip('WhatsApp (النسخة الثانية)', icon: Icons.chat)]))),
      ),
      width: 320,
      scale: 2,
      direction: TextDirection.rtl,
    );
    final name = tester.renderObject<RenderParagraph>(
        find.descendant(of: find.byType(Chip), matching: find.textContaining('WhatsApp', findRichText: true)).last);
    final text = name.text.toPlainText();
    double top(String part) {
      final at = text.indexOf(part);
      return name.getBoxesForSelection(TextSelection(baseOffset: at, extentOffset: at + 1)).first.top;
    }

    expect(top('('), greaterThan(top('W')));
    expect(top(')'), top('('));
  });
}
