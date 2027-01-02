import 'package:familyshield_parent/features/family/family_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'test_app.dart';

/// The invite window says that the invitation was sent, with the answer a server with e-mail gives: no accept token.
///
/// Mutants: show the confirmation only with a token; ignore `emailed: false`; read the invitations again only after "Done".
void main() {
  setUpAll(loadFrameFonts);

  Map<String, dynamic> answer({bool emailed = true, String? token}) => {
        'invite': {'id': 'inv-2', 'email': 'nana@example.com'},
        'emailed': emailed,
        if (token != null) 'acceptToken': token,
      };

  Future<FakeApiClient> send(WidgetTester tester, Map<String, dynamic> reply,
      {String language = 'en', double width = 400, double scale = 1}) async {
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(() {
      tester.view.reset();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family/invites': (_) => {'items': <dynamic>[]},
      'POST /v1/family/invites': (_) => reply,
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: RepaintBoundary(
        key: const ValueKey('frameRoot'),
        child: localizedTestApp(const FamilyScreen(),
            theme: withFrameFonts(AppTheme.light),
            locale: Locale(language), textDirection: language == 'ar' ? TextDirection.rtl : TextDirection.ltr),
      ),
    ));
    await tester.pumpAndSettle();
    final l10n = lookupAppLocalizations(Locale(language));
    await tester.ensureVisible(find.text(l10n.familyInviteMember));
    await tester.tap(find.text(l10n.familyInviteMember));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'nana@example.com');
    await tester.ensureVisible(find.text(l10n.familySendInvite));
    await tester.tap(find.text(l10n.familySendInvite));
    await tester.pumpAndSettle();
    return api;
  }

  int reads(FakeApiClient api) => api.calls('GET', '/v1/family/invites').length;
  final en = lookupAppLocalizations(const Locale('en'));

  for (final language in AppLocalizations.supportedLocales.map((l) => l.languageCode)) {
    testWidgets('$language: the window says where the invitation went, and closes with one button', (tester) async {
      final l10n = lookupAppLocalizations(Locale(language));
      final api = await send(tester, answer(), language: language);
      expect(find.text(l10n.familyInviteSent), findsOneWidget);
      expect(find.text(l10n.familyInviteSentTo('nana@example.com')), findsOneWidget);
      expect(find.text(l10n.familySendInvite), findsNothing);
      expect(find.text(l10n.familyCopyToken), findsNothing);
      expect(find.text(l10n.familyTokenExplanation), findsNothing);
      await maybeCaptureFrame(tester, 'invite-sent-$language.png');
      final before = reads(api);
      await tester.tap(find.text(l10n.familyDone));
      await tester.pumpAndSettle();
      expect(find.byType(InviteMemberDialog), findsNothing);
      expect(reads(api), before + 1);
    });

    testWidgets('$language: it fits a narrow phone with large text', (tester) async {
      await send(tester, answer(), language: language, width: 320, scale: 2);
      expect(tester.takeException(), isNull);
      await maybeCaptureFrame(tester, 'invite-sent-$language-320.png');
    });
  }

  testWidgets('an invitation whose e-mail did not go out reads as failed, and the list is read again', (tester) async {
    final api = await send(tester, answer(emailed: false));
    expect(find.text(en.familyInviteFailed), findsOneWidget);
    expect(find.text(en.familyInviteSent), findsNothing);
    final before = reads(api);
    await tester.tap(find.text(en.cancel));
    await tester.pumpAndSettle();
    expect(reads(api), before + 1);
  });

  testWidgets('a test server without e-mail still shows its token', (tester) async {
    await send(tester, answer(emailed: false, token: 'tok-123'));
    expect(find.text('tok-123'), findsOneWidget);
    expect(find.text(en.familyCopyToken), findsOneWidget);
  });
}
