import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/features/rules/rules_editor_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';

Future<void> _loadFonts() async {
  final sep = Platform.pathSeparator;
  for (final rel in ['test${sep}fonts', 'apps${sep}parent-app${sep}test${sep}fonts']) {
    final d = Directory(rel);
    if (!d.existsSync()) continue;
    final loader = FontLoader('Roboto');
    for (final name in ['roboto-regular.ttf', 'roboto-medium.ttf', 'roboto-bold.ttf']) {
      final f = File('${d.path}$sep$name');
      if (f.existsSync()) {
        loader.addFont(Future.value(ByteData.sublistView(await f.readAsBytes())));
      }
    }
    await loader.load();
    // Material icons render as tofu boxes without their font; the Bureau is reviewing a real screen.
    // Arabic has no glyphs in Roboto and the test host supplies no fallback, so the Arabic frames would render
    // as tofu. Load a system Arabic face under the same family name the theme requests.
    for (final arabic in ['/System/Library/Fonts/SFArabic.ttf', '/System/Library/Fonts/GeezaPro.ttc']) {
      final face = File(arabic);
      if (!face.existsSync()) continue;
      final arabicLoader = FontLoader('ArabicFace')..addFont(Future.value(ByteData.sublistView(await face.readAsBytes())));
      await arabicLoader.load();
      break;
    }
    final icons = File('/opt/homebrew/share/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
    if (icons.existsSync()) {
      final iconLoader = FontLoader('MaterialIcons')
        ..addFont(Future.value(ByteData.sublistView(await icons.readAsBytes())));
      await iconLoader.load();
    }
    return;
  }
}

/// Roboto has no Arabic glyphs and the test host offers no system fallback, so the Arabic frames render as
/// tofu unless a face that covers the script is named as a fallback family.
ThemeData _theme(ThemeData base) => base.copyWith(
      textTheme: base.textTheme.apply(fontFamilyFallback: const ['ArabicFace']),
      primaryTextTheme: base.primaryTextTheme.apply(fontFamilyFallback: const ['ArabicFace']),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_loadFonts);
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  for (final locale in [const Locale('en'), const Locale('ar')]) {
    for (final dark in [false, true]) {
      for (final spec in [
        (w: 390.0, h: 844.0, scale: 1.0, tag: '390-100'),
        (w: 320.0, h: 568.0, scale: 2.0, tag: '320-200'),
      ]) {
        testWidgets('frames ${locale.languageCode} ${dark ? 'dark' : 'light'} ${spec.tag}', (tester) async {
          tester.view.devicePixelRatio = 1.0;
          tester.view.physicalSize = Size(spec.w, spec.h);
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final api = FakeApiClient({
            ...standardRoutes(),
            'GET /v1/rules/child-1': (_) => ruleSetPayload('child-1'),
            'PATCH /v1/rules/child-1': (_) => FakeHttpError(400, {
                  'error': 'schedule_overlap',
                  'windows': {
                    'bedtime': {'start': '21:00', 'end': '07:00'},
                    'schoolHours': {'start': '07:00', 'end': '14:00', 'days': [1, 2, 3, 4, 5]},
                  },
                }),
          });

          await tester.pumpWidget(ProviderScope(
            overrides: [apiClientProvider.overrideWithValue(api)],
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              locale: locale,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: _theme(AppTheme.light),
              darkTheme: _theme(AppTheme.dark),
              themeMode: dark ? ThemeMode.dark : ThemeMode.light,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(spec.scale)),
                child: child!,
              ),
              home: const RulesEditorScreen(childId: 'child-1'),
            ),
          ));
          await tester.pumpAndSettle();

          await tester.tap(find.byKey(const ValueKey('rules-save-button')));
          await tester.pumpAndSettle();

          await expectLater(
            find.byType(MaterialApp),
            matchesGoldenFile('frames/pr1519/${locale.languageCode}-${dark ? 'dark' : 'light'}-${spec.tag}.png'),
          );
        });
      }
    }
  }
}
