import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/features/settings/reauth_dialog.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'frame_capture.dart';

/// Review frames for the password-only "Confirm it is you" dialog shown before new recovery codes when the
/// parent has no authenticator app (osra-security#150 hardening): open, and after an empty submit, light and
/// dark, English and Arabic, plus the 320-wide 200 % worst case. Set `OSRA_FRAME_DIR` to write the PNG files.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);

  const variants = <(String, double, double, double)>[
    ('open', 390, 844, 1),
    ('empty-submit', 390, 844, 1),
    ('empty-submit', 320, 1400, 2),
  ];
  for (final (state, width, height, scale) in variants) {
    for (final dark in [false, true]) {
      for (final locale in const [Locale('en'), Locale('ar')]) {
        final size = scale == 1 ? '' : '-${width.toInt()}-${(scale * 100).toInt()}';
        final name = 'reauth-password-only-$state$size-${locale.languageCode}-${dark ? 'dark' : 'light'}.png';
        testWidgets('frame $name', (tester) async {
          tester.view.physicalSize = Size(width, height);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          await tester.pumpWidget(RepaintBoundary(
            key: const ValueKey('frameRoot'),
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              locale: locale,
              theme: withFrameFonts(dark ? AppTheme.dark : AppTheme.light),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, inner) => MediaQuery(
                data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
                child: inner!,
              ),
              home: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: TextButton(
                      key: const ValueKey('open'),
                      onPressed: () => showReauthDialog(context,
                          ask: ReauthAsk.password, explanation: context.l10n.mfaReauthPasswordExplanation),
                      child: const Text('open'),
                    ),
                  ),
                ),
              ),
            ),
          ));
          await tester.tap(find.byKey(const ValueKey('open')));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('reauthCode')), findsNothing);
          if (state == 'empty-submit') {
            await tester.tap(find.byKey(const ValueKey('reauthConfirm')));
            await tester.pumpAndSettle();
            expect(find.byKey(const ValueKey('reauthError')), findsOneWidget);
          }
          expect(tester.takeException(), isNull);
          await maybeCaptureFrame(tester, name);
        });
      }
    }
  }
}
