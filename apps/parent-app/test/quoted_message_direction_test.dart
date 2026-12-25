import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/seen_lines.dart';
import 'package:familyshield_parent/features/content/snippet_vault_modal.dart';
import 'package:familyshield_parent/features/social/quoted_message_text.dart';
import 'package:familyshield_parent/features/social/social_context_thread.dart';
import 'package:familyshield_parent/features/social/social_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'frame_capture.dart';

// Made-up messages, nobody's real words.
const _arabic = 'نلتقي يوم [date] الساعة الخامسة أمام المدرسة ولا تخبر أحدًا';
const _arabicMaskFirst = '[phone] هذا رقمي الجديد';
const _english = 'Meet me on [date] behind the school, call [phone] and tell no one!';
const _elongated = '[date] ـمرحبا نلتقي غدًا';
const _urdu = 'کل [date] کو اسکول کے پیچھے ملو';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);

  Future<AppLocalizations> l10nFor(String code) => AppLocalizations.delegate.load(Locale(code));

  Widget app(String code, Widget child, {double textScale = 1}) => ProviderScope(
        child: RepaintBoundary(
          key: const ValueKey('frameRoot'),
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            locale: Locale(code),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: withFrameFonts(AppTheme.light),
            builder: (context, inner) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
              child: inner!,
            ),
            home: Scaffold(body: SingleChildScrollView(padding: const EdgeInsets.all(16), child: child)),
          ),
        ),
      );

  void phone(WidgetTester tester, {Size size = const Size(390, 640)}) {
    tester.view.physicalSize = size * 2;
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
  }

  Finder quoted(String text) => find.byWidgetPredicate((w) => w is QuotedMessageText && w.text == text);

  /// The direction the message is really laid out in, and whether its first line starts at that side of the bubble.
  (TextDirection, bool) layoutOf(WidgetTester tester, String text) {
    final editable = find.descendant(of: quoted(text), matching: find.byType(EditableText));
    if (editable.evaluate().isNotEmpty) {
      final render = tester.state<EditableTextState>(editable).renderEditable;
      return (render.textDirection, true);
    }
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(of: quoted(text), matching: find.byType(RichText)),
    );
    final line = paragraph.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: paragraph.text.toPlainText().length),
    );
    final top = line.map((b) => b.top).reduce((a, b) => a < b ? a : b);
    final first = line.where((b) => (b.top - top).abs() < 6);
    final rtl = paragraph.textDirection == TextDirection.rtl;
    final atEdge = rtl
        ? (first.map((b) => b.right).reduce((a, b) => a > b ? a : b) - paragraph.size.width).abs() < 2
        : first.map((b) => b.left).reduce((a, b) => a < b ? a : b).abs() < 2;
    final column = tester.getSize(find.ancestor(of: quoted(text), matching: find.byType(IntrinsicWidth)).first).width;
    return (paragraph.textDirection, atEdge && (paragraph.size.width - column).abs() < 1);
  }

  group('the direction comes from the message', () {
    test('letters decide, masks and digits do not', () {
      expect(quotedMessageDirection(_arabic), TextDirection.rtl);
      expect(quotedMessageDirection(_urdu), TextDirection.rtl);
      expect(quotedMessageDirection(_english), TextDirection.ltr);
      // Mutant: the mask's own Latin letters count.
      expect(quotedMessageDirection(_arabicMaskFirst), TextDirection.rtl);
      expect(quotedMessageDirection('[email] [num] شكرًا'), TextDirection.rtl);
      // Mutant: only the scripts themselves, so a leading elongation mark counts as a Latin letter.
      for (final text in ['ـمرحبا', _elongated, '۱۲۳ ـسلام']) {
        expect(quotedMessageDirection(text), TextDirection.rtl, reason: text);
      }
      expect(quotedMessageDirection('[email] 123 Hello'), TextDirection.ltr);
      // Digits, Arabic digits, emoji and a mask alone have no direction. Mutant: Arabic digits count as letters.
      for (final text in ['2026 10:30', '٢٠٢٦', '😀 !!', '[date]', '']) {
        expect(quotedMessageDirection(text), isNull, reason: text);
      }
    });

    for (final (code, text, want) in [
      ('en', _arabic, TextDirection.rtl),
      ('en', _arabicMaskFirst, TextDirection.rtl),
      ('en', _elongated, TextDirection.rtl),
      ('en', _urdu, TextDirection.rtl),
      ('ar', _english, TextDirection.ltr),
      ('ur', _english, TextDirection.ltr),
      ('en', '12 34', TextDirection.ltr),
      ('ar', '12 34', TextDirection.rtl),
    ]) {
      // Mutant: a plain Text in the thread takes the app's direction.
      testWidgets('$code app, "$text": flagged message and the lines around it', (tester) async {
        phone(tester);
        await tester.pumpWidget(app(
          code,
          SocialContextThread(
            flaggedText: text,
            severity: 'critical',
            flaggedDirection: 'inbound',
            before: [SocialContextLine(direction: 'outbound', text: '$text .')],
            after: [SocialContextLine(direction: 'unknown', text: '$text ..')],
          ),
        ));
        await tester.pumpAndSettle();
        for (final shown in [text, '$text .', '$text ..']) {
          expect(layoutOf(tester, shown), (want, true), reason: shown);
        }
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('a hidden detail is a word in the app\'s language', () {
    test('every mask in every language, only the exact tokens', () async {
      for (final locale in AppLocalizations.supportedLocales) {
        final l10n = await l10nFor(locale.languageCode);
        final words = {l10n.quotedMaskDate, l10n.quotedMaskNumber, l10n.quotedMaskPhone, l10n.quotedMaskEmail};
        expect(words, hasLength(4), reason: '$locale');
        for (final word in words) {
          expect(word, allOf(startsWith('['), endsWith(']')), reason: '$locale');
        }
        final shown = quotedMessageWords(l10n, '[date] [num] [phone] [email]');
        for (final word in words) {
          expect(shown, contains('\u2068$word\u2069'), reason: '$locale');
        }
        // Mutant: a mask matched in any spelling changes what the child wrote.
        expect(quotedMessageWords(l10n, '[Date] [dates] date [ num ]'), '[Date] [dates] date [ num ]');
      }
    });

    testWidgets('the vault shows and copies the words, without the invisible marks', (tester) async {
      phone(tester, size: const Size(390, 900));
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
        return null;
      });
      final l10n = await l10nFor('ar');
      await tester.pumpWidget(app(
        'ar',
        const SizedBox(
          height: 800,
          child: SnippetVaultModal(
            title: 'Sam',
            snippet: _english,
            severity: 'critical',
            contextBefore: [SocialContextLine(direction: 'inbound', text: _urdu)],
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(layoutOf(tester, _english).$1, TextDirection.ltr);
      expect(layoutOf(tester, _urdu).$1, TextDirection.rtl);
      await tester.tap(find.text(l10n.copy));
      await tester.pump();
      // Mutant: copying the text with the marks, or with English tokens the parent never saw.
      expect(copied, _english.replaceAll('[date]', l10n.quotedMaskDate).replaceAll('[phone]', l10n.quotedMaskPhone));
      await tester.pumpAndSettle(const Duration(seconds: 5));
    });

    test('in a sentence of the app, a search keeps its own direction even when a mask comes first', () async {
      final l10n = await l10nFor('en');
      expect(searchRowText(l10n, 'minecraft', breakLine: false), contains('\u2068minecraft\u2069'));
      // Mutant: a first-strong mark takes the mask's language.
      final row = searchRowText(l10n, _arabicMaskFirst, breakLine: true);
      expect(row, contains('\u2067\u2068[phone number]\u2069'));
      expect(row, contains('\n'));
    });
  });

  // ADR-0088 (#1139) and the direction meet in the flagged message. Mutants: the message is no longer watched; the
  // messages around it are watched; a selectable message is watched; the watched one loses its direction or its words.
  for (final selectable in [false, true]) {
    testWidgets('a hidden detail in an Arabic message, double size: right direction, and seen only when it was '
        '(selectable: $selectable)', (tester) async {
      phone(tester, size: const Size(320, 640));
      final seen = <String>[];
      await tester.pumpWidget(app(
        'en',
        SeenLinesScope(
          onSeen: seen.addAll,
          child: Column(
            children: [
              const SizedBox(height: 700),
              SocialContextThread(
                flaggedEventId: 'flagged',
                flaggedText: _arabicMaskFirst,
                severity: 'critical',
                selectable: selectable,
                after: const [SocialContextLine(direction: 'inbound', text: 'ok')],
              ),
              const SizedBox(height: 700),
            ],
          ),
        ),
        textScale: 2,
      ));
      Future<void> check() => tester.pump(SeenLinesScope.checkEvery);
      for (var i = 0; i < 3; i++) {
        await check();
      }
      expect(seen, isEmpty, reason: 'still below the edge');
      expect(find.byType(SeenLine), selectable ? findsNothing : findsOneWidget);

      await tester.ensureVisible(quoted(_arabicMaskFirst));
      expect(layoutOf(tester, _arabicMaskFirst), (TextDirection.rtl, true));
      expect(find.textContaining('phone number', findRichText: true), findsOneWidget);
      await check();
      expect(seen, isEmpty, reason: 'one check is not enough');
      for (var i = 0; i < 3; i++) {
        await check();
      }
      expect(seen, selectable ? isEmpty : ['flagged']);
    });
  }

  for (final (name, code, text, before, after) in [
    ('arabic-in-english', 'en', _arabic, 'مرحبًا، كيف حالك؟', _arabicMaskFirst),
    ('english-in-arabic', 'ar', _english, 'Hi, how are you?', 'My mail is [email] ok?'),
    ('urdu-in-english', 'en', _urdu, 'کیا حال ہے؟', '[num]'),
  ]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('picture: $name at ${scale.toInt()}00 %', (tester) async {
        phone(tester, size: scale == 1 ? const Size(390, 420) : const Size(320, 900));
        await tester.pumpWidget(app(
          code,
          SocialContextThread(
            flaggedText: text,
            severity: 'critical',
            flaggedDirection: 'inbound',
            before: [SocialContextLine(direction: 'outbound', text: before)],
            after: [SocialContextLine(direction: 'inbound', text: after)],
          ),
          textScale: scale,
        ));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await maybeCaptureFrame(tester, 'quoted-$name-${scale.toInt()}00.png');
      });
    }
  }
}
