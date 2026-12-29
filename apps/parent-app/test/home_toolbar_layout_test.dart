import 'dart:ui' show SemanticsAction;

import 'package:familyshield_parent/api/models.dart' as models;
import 'package:familyshield_parent/features/children/add_child_p04_screen.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

class _SignedIn extends AuthNotifier {
  _SignedIn(FakeApiClient api) : super(api) {
    state = AuthState(
        isAuthenticated: true,
        family: models.Family.fromJson(
          {'id': 'family', 'name': 'QA', 'region': 'UK'},
        ));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);

  // #1922. An unconstrained action can hide the title. A fixed bar height
  // clips the label vertically even when neither paragraph reports ellipsis.
  for (final locale in AppLocalizations.supportedLocales) {
    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      testWidgets('Home toolbar • $locale • $platform', (t) async {
        FlutterSecureStorage.setMockInitialValues({});
        SharedPreferences.setMockInitialValues({kOnboardingCompleteKey: true});
        final api = FakeApiClient({
          ...standardRoutes(),
          'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
          'GET /v1/controls/children/child-2/status': (_) => {'paused': false},
        });
        final p04 = platform == TargetPlatform.iOS;
        final scale = ValueNotifier<double>(1);
        addTearDown(scale.dispose);
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = const Size(410, 710);
        addTearDown(t.view.reset);
        const padding = EdgeInsets.fromLTRB(12, 22, 8, 0);
        await t.pumpWidget(ProviderScope(
          overrides: [
            apiClientProvider.overrideWithValue(api),
            authProvider.overrideWith((_) => _SignedIn(api)),
            p04AddChildEnabledProvider.overrideWithValue(p04),
          ],
          child: MaterialApp(
            locale: locale,
            theme: withFrameFonts(AppTheme.light.copyWith(platform: platform)),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const HomeP07Screen(),
            builder: (context, child) => ValueListenableBuilder<double>(
              valueListenable: scale,
              builder: (context, value, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                    textScaler: TextScaler.linear(value),
                    boldText: value > 2,
                    padding: padding,
                    viewPadding: padding),
                child: child!,
              ),
              child: child,
            ),
          ),
        ));
        await t.pumpAndSettle();
        final home = t.state(find.byType(HomeP07Screen));
        final action = find.byKey(const ValueKey('homeAddChildButton'));
        final strings = AppLocalizations.of(t.element(action));
        final title = find.descendant(
            of: find.byType(AppBar), matching: find.text(strings.appName));
        final label =
            find.descendant(of: action, matching: find.text(strings.addChild));
        for (final (width, factor) in [
          (340.0, 2.0),
          (340.0, 2.5),
          (380.0, 2.0),
          (410.0, 1.0)
        ]) {
          t.view.physicalSize = Size(width, 710);
          scale.value = factor;
          await t.pumpAndSettle();
          expect(t.state(find.byType(HomeP07Screen)), same(home));
          expect(t.takeException(), isNull);
          expect(label.hitTestable(), findsOneWidget);
          expect(t.getRect(title).overlaps(t.getRect(action)), isFalse);
          expect(t.getSize(action).height, greaterThanOrEqualTo(48));
          for (final f in [title, label]) {
            final text = t.renderObject<RenderParagraph>(
                find.descendant(of: f, matching: find.byType(RichText)));
            expect(text.didExceedMaxLines, isFalse,
                reason: '$locale at $factor×, width $width, $f');
            expect(
                text.size.height,
                greaterThanOrEqualTo(
                    text.getMaxIntrinsicHeight(text.size.width) - 0.01));
            final rect = t.getRect(f);
            expect(rect.left, greaterThanOrEqualTo(padding.left));
            expect(rect.right, lessThanOrEqualTo(width - padding.right));
            expect(rect.top, greaterThanOrEqualTo(padding.top));
            expect(rect.bottom,
                lessThanOrEqualTo(t.getRect(find.byType(AppBar)).bottom));
          }
          // A wrapped Urdu label can fit its box while the ink of the
          // final stroke hits the plus or gets clipped by the toolbar.
          // Remove either allowance independently to trip these guards.
          if (locale.languageCode == 'ur' && width == 340 && factor == 2.5) {
            final icon =
                find.descendant(of: action, matching: find.byIcon(Icons.add));
            final rect = t.getRect(label);
            expect(t.getRect(icon).left - rect.right, greaterThanOrEqualTo(12));
            expect(t.getRect(find.byType(AppBar)).bottom - rect.bottom,
                greaterThanOrEqualTo(11.99));
          }
          final sem = t.getSemantics(action);
          expect(sem.label, contains(strings.addChild));
          expect(sem.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
        }
        await t.tap(action);
        await t.pumpAndSettle();
        expect(find.byType(p04 ? AddChildP04Screen : AddChildDialog),
            findsOneWidget);
        expect(t.takeException(), isNull);
      });
    }
  }
}
