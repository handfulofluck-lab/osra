import 'package:dio/dio.dart';
import 'package:familyshield_parent/api/models.dart' as models;
import 'package:familyshield_parent/api/phone_mfa_api.dart';
import 'package:familyshield_parent/core/owner_presence.dart';
import 'package:familyshield_parent/features/alerts/alerts_p14_screen.dart' show p14AlertsEnabledProvider;
import 'package:familyshield_parent/features/auth/forgot_password_screen.dart';
import 'package:familyshield_parent/features/auth/login_screen.dart';
import 'package:familyshield_parent/features/auth/mfa_recovery_screen.dart';
import 'package:familyshield_parent/features/auth/mfa_reset_approval_screen.dart';
import 'package:familyshield_parent/features/auth/mfa_reset_request_screen.dart';
import 'package:familyshield_parent/features/auth/mfa_reset_waiting_screen.dart';
import 'package:familyshield_parent/features/auth/mfa_reset_witness_screen.dart';
import 'package:familyshield_parent/features/children/add_child_p04_screen.dart';
import 'package:familyshield_parent/features/children/birth_date_field.dart';
import 'package:familyshield_parent/features/coach/coach_card_section.dart';
import 'package:familyshield_parent/features/coach/coach_content.dart';
import 'package:familyshield_parent/features/content/snippet_vault_modal.dart';
import 'package:familyshield_parent/features/family/family_screen.dart';
import 'package:familyshield_parent/features/map/family_map_screen.dart';
import 'package:familyshield_parent/features/pairing/add_computer_screen.dart';
import 'package:familyshield_parent/features/pairing/computer_target.dart';
import 'package:familyshield_parent/features/pairing/pair_p05_screen.dart';
import 'package:familyshield_parent/features/plan/family_plan.dart';
import 'package:familyshield_parent/features/plan/store_billing.dart';
import 'package:familyshield_parent/features/rules/app_picker.dart';
import 'package:familyshield_parent/features/settings/mfa_enroll_screen.dart';
import 'package:familyshield_parent/features/settings/phone_verify_screen.dart';
import 'package:familyshield_parent/features/settings/mfa_settings_screen.dart';
import 'package:familyshield_parent/features/settings/reauth_dialog.dart';
import 'package:familyshield_parent/features/settings/recovery_codes_screen.dart';
import 'package:familyshield_parent/features/settings/timezone_picker_sheet.dart';
import 'package:familyshield_parent/features/social/chat_identity_uncertainty.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' show LatLng;

import '../fake_api_client.dart';
import 'screen_gallery_data.dart';
import 'screen_harness.dart';

/// Every picture. A new screen, sheet or dialog in `lib/` needs a line here (or a reason in
/// `complete.dart`), otherwise the picture job fails.
final List<ScreenCase> screenCatalog = [
  ..._signIn,
  ..._setup,
  ..._home,
  ..._alerts,
  ..._child,
  ..._rules,
  ..._places,
  ..._settings,
  ..._twoStep,
];

AuthState _signedOut(GalleryFamily _) => const AuthState();

AuthState _unverified(GalleryFamily f) => AuthState(
      isAuthenticated: true,
      parent: models.Parent.fromJson(f.parent(verified: false)),
      family: models.Family.fromJson(f.family),
    );

AuthState _confirmationNotSent(GalleryFamily f) => AuthState(
      isAuthenticated: true,
      parent: models.Parent.fromJson({...f.parent(verified: false), 'emailVerificationSent': false}),
      family: models.Family.fromJson(f.family),
    );

Widget _login(BuildContext _) => const LoginScreen(debug: false);

Future<void> _submitLogin(ScreenDriver d) async {
  final fields = find.byType(TextField);
  await d.tester.enterText(fields.at(fields.evaluate().length - 2), 'parent@example.com');
  await d.tester.enterText(fields.last, 'a-made-up-password');
  await d.settle();
  await d.tapOn(find.widgetWithText(FilledButton, d.l10n.signIn));
}

final _signIn = [
  const ScreenCase('starting', route: '/starting', auth: _signedOut),
  ScreenCase('no-connection',
      route: '/no-connection', auth: (_) => const AuthState(waiting: SessionWait.noConnection)),
  ScreenCase('no-connection.server-unavailable',
      route: '/no-connection', auth: (_) => const AuthState(waiting: SessionWait.serverUnavailable)),
  const ScreenCase('verify-email', route: '/verify-email', auth: _unverified),
  const ScreenCase('verify-email.not-sent', route: '/verify-email', auth: _confirmationNotSent),
  const ScreenCase('welcome', route: '/welcome', auth: _signedOut),
  // A debug build also shows the server address; parents get the store build, which does not.
  ScreenCase('sign-in', screen: (_) => const LoginScreen(onboarding: true, debug: false), auth: _signedOut),
  const ScreenCase('create-account', route: '/create-account', auth: _signedOut),
  ScreenCase('create-account.empty-form',
      route: '/create-account', auth: _signedOut, open: (d) => d.tap('createAccountButton')),
  ScreenCase('login', screen: _login, auth: _signedOut),
  ScreenCase('login.wrong-password',
      screen: _login,
      auth: _signedOut,
      routes: (_) => {'POST /v1/auth/login': (_) => const FakeHttpError(401, {'error': 'invalid_credentials'})},
      open: _submitLogin),
  ScreenCase('login.offline',
      screen: _login,
      auth: _signedOut,
      routes: (_) => {'POST /v1/auth/login': (_) => const FakeNetworkError()},
      open: _submitLogin),
  ScreenCase('login.authenticator-code',
      screen: _login,
      auth: _signedOut,
      routes: (_) => {'POST /v1/auth/login': (_) => const FakeHttpError(401, {'error': 'mfa_required'})},
      open: _submitLogin),
  ScreenCase('login.text-message-code',
      screen: _login,
      auth: (f) => AuthState(
              smsChallenge: PhoneChallenge(
            challengeId: 'challenge-1',
            maskedPhone: '+971 •• ••• ••12',
            expiresAt: f.now.add(const Duration(minutes: 9)),
          ))),
  ScreenCase('forgot-password',
      screen: (_) => const ForgotPasswordScreen(initialEmail: 'parent@example.com'), auth: _signedOut),
  ScreenCase('forgot-password.sent',
      screen: (_) => const ForgotPasswordScreen(initialEmail: 'parent@example.com'),
      auth: _signedOut,
      routes: (_) => {'POST /v1/auth/reset/request': (_) => {'ok': true}},
      open: (d) => d.tap('forgotPasswordSubmit')),
];

Map<String, dynamic> _noDevices(GalleryFamily f) => f.me(devices: []);

final _setup = [
  ScreenCase('setup-child',
      route: '/setup/child', routes: (f) => f.routes(me: f.me(children: [], devices: []))),
  const ScreenCase('setup-child.already-has-children', route: '/setup/child'),
  ScreenCase('setup-child.leave-dialog', route: '/setup/child', open: (d) => d.tap('onboardingSignOut')),
  const ScreenCase('setup-routine', route: '/setup/routine', prefs: {'onboarding_child_id': 'child-1'}),
  ScreenCase('setup-routine.limit-sheet',
      route: '/setup/routine',
      prefs: const {'onboarding_child_id': 'child-1'},
      open: (d) => d.tap('setupRoutineLimitSummary')),
  const ScreenCase('setup-pair', route: '/setup/pair', prefs: {'onboarding_child_id': 'child-1'}),
  for (final (state, code) in [('not-yet-available', 'not_yet_available'), ('no-longer-available', 'monitoring_ended')])
    ScreenCase('setup-pair.$state',
        route: '/setup/pair',
        prefs: const {'onboarding_child_id': 'child-1'},
        routes: (_) => {'POST /v1/devices/pair': (_) => FakeHttpError(428, {'error': code})}),
  for (final status in ['pending', 'paired'])
    ScreenCase('setup-pair.$status',
        route: '/setup/pair',
        prefs: const {'onboarding_child_id': 'child-1'},
        routes: (f) => {'GET /v1/devices/pair/482916/claim': (_) => f.claim(status)}),
  const ScreenCase('setup-monitoring',
      route: '/setup/monitoring?childId=child-1', prefs: {'onboarding_child_id': 'child-1'}),
  const ScreenCase('setup-done', route: '/setup/done', prefs: {'onboarding_child_id': 'child-1'}),
  ScreenCase('setup-done.steps-left',
      route: '/setup/done',
      prefs: const {'onboarding_child_id': 'child-2'},
      routes: (f) => f.routes(me: f.me(devices: [f.omarTablet]))),
  ScreenCase('setup-done.how-dialog',
      route: '/setup/done',
      prefs: const {'onboarding_child_id': 'child-1'},
      open: (d) => d.tapText(d.l10n.p06ShowMeHow)),
  ScreenCase('setup-done.not-paired',
      route: '/setup/done',
      prefs: const {'onboarding_child_id': 'child-1', 'pairing_pending': true},
      routes: (f) => f.routes(me: _noDevices(f))),
  ScreenCase('add-child', screen: (_) => const AddChildP04Screen(jurisdiction: 'AE')),
  ScreenCase('add-child.birth-date-years',
      screen: (_) => const AddChildP04Screen(jurisdiction: 'AE'), open: (d) => d.tapOn(find.byType(BirthDateField))),
  ScreenCase('add-child.what-is-collected',
      screen: (_) => const AddChildP04Screen(jurisdiction: 'AE'), open: (d) => d.tap('p04CollectedLink')),
];

final _home = [
  const ScreenCase('home', route: '/'),
  ScreenCase('home.no-children', route: '/', routes: (f) => f.routes(me: f.me(children: [], devices: []), alerts: [])),
  ScreenCase('home.phone-not-paired',
      route: '/', prefs: const {'pairing_pending': true}, routes: (f) => f.routes(me: _noDevices(f), alerts: [])),
  // A computer that can neither lock nor pause the internet has neither button (#627).
  ScreenCase('home.computer-only',
      route: '/',
      routes: (f) => {
            ...f.routes(
          me: f.me(devices: [
            {...f.omarTablet, 'childId': 'child-1', 'platform': 'macos', 'model': 'MacBook Air', 'displayName': 'MacBook Air', 'clientApp': 'child-mac', 'status': 'online', 'setup': null},
          ]),
          alerts: []),
            'GET /v1/devices/dev-2/commands/history': (_) => {'items': []},
            'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
          }),
  ScreenCase('home.lock-refused',
      route: '/',
      routes: (f) => {
            ...f.routes(alerts: []),
            'GET /v1/devices/dev-1/commands/history': (_) => {'items': []},
            'POST /v1/devices/dev-1/command': (_) => {'status': 'failed', 'reason': 'lock_screen_unavailable'},
          },
      open: (d) => d.tap('homeActionLock-child-1')),
  // Home pauses at once; the question comes when a pause that did not reach every device is tried again.
  ScreenCase('home.pause-again-dialog',
      route: '/',
      routes: (f) => {
            ...f.routes(alerts: []),
            'GET /v1/controls/children/child-2/status': (_) => {
                  'paused': true,
                  'internetRequest': {
                    'id': 'request-1',
                    'action': 'pause',
                    'devices': [
                      {'deviceId': 'dev-2', 'commandId': 'c1', 'status': 'acked'},
                    ],
                  },
                },
          },
      open: (d) => d.tap('retryInternet-child-2')),
  ScreenCase('home.lock-refused-later',
      route: '/',
      routes: (f) => {
            ...f.routes(
          me: f.me(devices: [
            for (final d in f.me()['devices'] as List) {...(d as Map<String, dynamic>), 'childId': 'child-1', 'status': 'online'},
          ]),
          alerts: []),
            'GET /v1/devices/dev-2/commands/history': (_) => {
                  'items': [
                    commandJson('late', 'lock', 'failed', f.now.subtract(const Duration(minutes: 5)),
                        deviceId: 'dev-2', result: const {'reason': 'lock_screen_unavailable'}),
                  ],
                },
          }),
  ScreenCase('home.offline', route: '/', routes: (_) => {'GET /v1/family/me': (_) => const FakeNetworkError()}),
  ScreenCase('home.reset-request',
      route: '/',
      routes: (f) => {
            'GET /v1/auth/mfa/reset/pending': (_) => {
                  'requests': [f.resetRequest('mailbox_confirmed')],
                },
          }),
  // #2400: seven days before the family is deleted.
  ScreenCase('home.family-deletion', route: '/', routes: (f) => _familyDeletion(f)),
  ScreenCase('home.family-deletion-guardian', route: '/', routes: (f) => _familyDeletion(f, byMe: false)),
  ScreenCase('home.family-deletion-owner-only',
      route: '/', routes: (f) => _familyDeletion(f, byMe: false, canCancel: false)),
  ScreenCase('home.family-deletion-cancelled',
      route: '/', routes: (f) => _familyDeletion(f), open: (d) => d.tap('familyDeletionCancel')),
  ScreenCase('home.family-deletion-cancelled-guardian',
      route: '/', routes: (f) => _familyDeletion(f, byMe: false), open: (d) => d.tap('familyDeletionCancel')),
  ScreenCase('home.family-deletion-ended', route: '/', routes: (f) => _familyDeletionEnded(f, reason: 'ended_changed')),
  ScreenCase('home.family-deletion-ended-used', route: '/', routes: (f) => _familyDeletionEnded(f, reason: 'ended_used')),
  ScreenCase('home.family-deletion-ended-family', route: '/', routes: (f) => _familyDeletionEnded(f, reason: 'ended_family')),
  ScreenCase('home.family-deletion-ended-guardian', route: '/', routes: (f) => _familyDeletionEnded(f)),
  ScreenCase('home.family-deletion-too-late',
      route: '/', routes: (f) => _familyDeletion(f, tooLate: true), open: (d) => d.tap('familyDeletionCancel')),
  ScreenCase('home.time-zone-question',
      route: '/',
      routes: (f) => f.routes(me: {
            ...f.me(),
            'family': {...f.family, 'timezoneQuestion': _endsForMaya},
          })),
  for (final tab in ['alerts', 'family', 'settings'])
    ScreenCase('home.$tab-tab', route: '/', open: (d) => d.tap('p07Tab-$tab')),
  const ScreenCase('family', route: '/family'),
  ScreenCase('family.invite-dialog',
      route: '/family', open: (d) => d.show((c) => showDialog(context: c, builder: (_) => const InviteMemberDialog()))),
];

final _alerts = [
  const ScreenCase('alerts', route: '/alerts'),
  const ScreenCase('alerts-requests', route: '/alerts?segment=requests'),
  ScreenCase('alerts.none', route: '/alerts', routes: (f) => f.routes(alerts: [])),
  // The family has more alerts than the app has loaded: the count reads "2+", also right to left.
  ScreenCase('alerts.many', route: '/alerts', routes: (f) {
    final first = f.routes()['GET /v1/alerts']!;
    return {
      ...f.routes(),
      'GET /v1/alerts': (req) => {...first(req) as Map<String, dynamic>, 'total': 90, 'meta': {'total': 90, 'page': 1, 'limit': 50}},
    };
  }),
  ScreenCase('alerts.menu', route: '/alerts', open: (d) => d.tap('alerts-overflow-menu')),
  for (final id in ['sos', 'social', 'search', 'time', 'access', 'update', 'setup', 'web'])
    ScreenCase('alert-$id', route: '/alerts/al-$id'),
  // The longest app name: the second WhatsApp on a phone.
  ScreenCase('alert-social.second-copy',
      route: '/alerts/al-social',
      routes: (f) => f.routes(alerts: [
            {...f.socialAlert, 'metadata': {...f.socialAlert['metadata'] as Map, 'secondCopy': true}},
          ])),
  // The server had the site's name and deleted it after 90 days.
  ScreenCase('alert-web.name-deleted',
      route: '/alerts/al-web',
      routes: (f) => f.routes(alerts: [
            f.alert('al-web', 'warning', 'web_threat', const Duration(days: 95),
                body: 'A blocked site was opened.', metadata: {'siteNameDeleted': true}),
          ])),
  // The server left the site's name out, because this parent's access doesn't include it.
  ScreenCase('alert-web.name-withheld',
      route: '/alerts/al-web',
      routes: (f) => f.routes(alerts: [
            f.alert('al-web', 'warning', 'web_threat', const Duration(minutes: 50),
                body: 'A blocked site was opened.', metadata: {'siteNameWithheld': true}),
          ])),
  ScreenCase('alert-suggestive.name-withheld',
      route: '/alerts/al-suggestive',
      routes: (f) => f.routes(alerts: [
            f.alert('al-suggestive', 'warning', 'suggestive_site', const Duration(minutes: 50), metadata: {
              'siteNameWithheld': true,
              'bodyKey': 'alertBodySuggestiveSite',
              'bodyParams': {'childName': 'Omar'},
            }),
          ])),
  ScreenCase('alert-social.block-dialog', route: '/alerts/al-social', open: (d) => d.tap('p15Action-helpBlock')),
  ScreenCase('alert-search.reviewed', route: '/alerts/al-search', open: (d) => d.tapText(d.l10n.alertMarkReviewed)),
  // The answer is saved, but marking the alert as reviewed failed.
  ScreenCase('alert-social.review-not-saved',
      route: '/alerts/al-social',
      routes: (_) => {
            'POST /v1/social/events/soc-1/feedback': (_) => {
                  'feedback': {'verdict': 'concerning', 'parentDisplayName': 'Nadia Rahman'},
                },
            'POST /v1/alerts/al-social/ack': (_) => const FakeHttpError(503),
          },
      open: (d) async {
        await d.tapText(d.l10n.flagVoteConcerning);
        // The review is sent when the time for Undo is over.
        await d.tester.pump(const Duration(seconds: 15));
        await d.settle();
      }),
  // #1133: the time zone on a computer was changed.
  ScreenCase('alert-computer-zone',
      route: '/alerts/al-computer-zone',
      routes: (f) => f.routes(me: f.me(devices: [f.mayaComputer()]), alerts: [f.computerZoneAlert])),
  ScreenCase('alert-consent-withdrawn',
      route: '/alerts/al-consent', routes: (f) => f.routes(alerts: [f.consentWithdrawn('Omar')])),
  ScreenCase('alert-consent-withdrawn.no-name',
      route: '/alerts/al-consent', routes: (f) => f.routes(alerts: [f.consentWithdrawn(null)])),
  ScreenCase('alerts.consent-withdrawn', route: '/alerts', routes: (f) => f.routes(alerts: [f.consentWithdrawn('Omar')])),
  ScreenCase('alert-child-removed',
      route: '/alerts/al-child-removed', routes: (f) => f.routes(alerts: [f.childRemovedAlert])),
  ScreenCase('alert-late-arrival',
      route: '/alerts/al-late-arrival', routes: (f) => f.routes(alerts: [f.lateArrival(const Duration(hours: 2))])),
  ScreenCase('alert-late-arrival.other-day',
      route: '/alerts/al-late-arrival', routes: (f) => f.routes(alerts: [f.lateArrival(const Duration(hours: 50))])),
  ScreenCase('alerts.late-arrival',
      route: '/alerts', routes: (f) => f.routes(alerts: [f.lateArrival(const Duration(hours: 50))])),
  ScreenCase('alert-after-restore',
      route: '/alerts/al-after-restore', routes: (f) => f.routes(alerts: [f.afterRestoreAlert])),
  ScreenCase('alert-newer', route: '/alerts/al-newer', routes: (f) => f.routes(alerts: [f.newerAlert])),
  ScreenCase('alerts.newer', route: '/alerts', routes: (f) => f.routes(alerts: [f.newerAlert])),
  // #2544: a newly installed app, not blocked and blocked, and the same alert in the list.
  ScreenCase('alert-new-app', route: '/alerts/al-new-app', routes: (f) => f.routes(alerts: [f.newApp()])),
  ScreenCase('alert-new-app.blocked',
      route: '/alerts/al-new-app', routes: (f) => f.routes(alerts: [f.newApp(blocked: true)])),
  ScreenCase('alerts.new-app', route: '/alerts', routes: (f) => f.routes(alerts: [f.newApp()])),
  // #2517: repeated blocked app and blocked site attempts in P-14 list, legacy list, detail pages, and legacy dialog.
  ScreenCase('alerts.blocked-grouped',
      route: '/alerts', routes: (f) => f.routes(alerts: [f.blockedAppGrouped, f.blockedSiteGrouped])),
  // #2519 (UI/UX 8182778483): P-14 Alerts list showing a blocked site with a visible site name and 3 tries.
  ScreenCase('alerts.web-site-three-tries',
      route: '/alerts', routes: (f) => f.routes(alerts: [f.blockedSiteThreeTries])),
  ScreenCase('alerts.blocked-grouped-legacy',
      route: '/alerts',
      overrides: [p14AlertsEnabledProvider.overrideWithValue(false)],
      routes: (f) => f.routes(alerts: [f.blockedAppGrouped, f.blockedSiteGrouped])),
  ScreenCase('alert-app-blocked.grouped',
      route: '/alerts/al-app-grouped', routes: (f) => f.routes(alerts: [f.blockedAppGrouped])),
  ScreenCase('alert-web.grouped',
      route: '/alerts/al-web-grouped', routes: (f) => f.routes(alerts: [f.blockedSiteGrouped])),
  ScreenCase('alerts.web-grouped-dialog',
      route: '/alerts',
      overrides: [p14AlertsEnabledProvider.overrideWithValue(false)],
      routes: (f) => f.routes(alerts: [f.blockedSiteGrouped]),
      open: (d) => d.tap('alert-card-al-web-grouped')),
  const ScreenCase('alert-missing', route: '/alerts/al-unknown'),
  // The advice for parents, one card after another as they look once opened.
  for (final (part, cards) in [CoachCardId.values.take(6), CoachCardId.values.skip(6)].indexed)
    ScreenCase('advice-cards-${part + 1}',
        screen: (_) => Scaffold(
              body: ListView(children: [
                for (final id in cards) CoachCardSection(card: CoachCard(id: id), region: 'AE'),
              ]),
            ),
        open: (d) async {
          for (var i = cards.length - 1; i >= 0; i--) {
            await d.tapOn(find.descendant(of: find.byType(CoachCardSection).at(i), matching: find.byType(ListTile)));
          }
        }),
];

/// The server's answer in the 24 hours after a completed reset of two-step verification.
Map<String, FakeRoute> _familyDeletionEnded(GalleryFamily f, {String? reason}) => {
      ...f.routes(),
      'GET /v1/family/deletion': (_) => {
            'deletion': null,
            'ended': {'id': 'fd-1', 'byMe': reason != null, if (reason != null) 'reason': reason},
          },
    };

Map<String, FakeRoute> _familyDeletion(GalleryFamily f, {bool byMe = true, bool tooLate = false, bool canCancel = true}) => {
      ...f.routes(),
      'GET /v1/family/deletion': (_) => {
            'deletion': {
              'id': 'fd-1',
              'deleteAt': f.now.add(const Duration(days: 7)).toUtc().toIso8601String(),
              'byMe': byMe,
              'canCancel': canCancel,
            },
          },
      'POST /v1/family/deletion/cancel': (_) =>
          tooLate ? const FakeHttpError(409, {'error': 'deletion_not_waiting'}) : {'ok': true},
    };

Map<String, FakeRoute> _waitAfterReset(GalleryFamily f) {
  Object wait(RecordedRequest _) => FakeHttpError(409, {
        'error': 'recent_two_step_reset',
        'retryAt': f.now.add(const Duration(hours: 23)).toUtc().toIso8601String(),
      });
  return {
    ...f.routes(),
    'DELETE /v1/devices/dev-1': wait,
    'DELETE /v1/family/children/child-1': wait,
    'DELETE /v1/family': wait,
  };
}

// A computer whose Windows is too old for the waiting update (#2287).
Map<String, FakeRoute> _oldWindows(GalleryFamily f) => f.routes(
        me: f.me(devices: [
      {
        ...f.mayaPhone,
        'platform': 'windows',
        'model': 'Windows 10',
        'displayName': 'Maya’s laptop',
        'osVersion': '10.0.19045',
        'clientApp': 'agent-desktop',
        'clientFlavour': null,
        'setup': {...f.mayaPhone['setup'] as Map<String, dynamic>, 'updateStatus': 'windows_too_old'},
      },
    ]));

Map<String, FakeRoute> _iphoneOnly(GalleryFamily f) => f.routes(me: f.me(devices: [f.mayaPhone, f.omarIphone]));

const _notConfirmed = [
  ('unlock-closed', OwnerPresence.cancelled),
  ('no-screen-lock', OwnerPresence.unavailable),
];

/// The pairing page asks the server about the code every two seconds.
Future<void> _nextClaimRead(ScreenDriver d) async {
  await d.tester.pump(const Duration(seconds: 2));
  await d.settle();
}

Future<void> _deviceMenu(ScreenDriver d, String item) async {
  await d.tap('deviceActionsMenu-dev-1');
  await d.tap('${item}DeviceMenuItem-dev-1');
}

Widget _addComputer(BuildContext _) => const AddComputerScreen(childId: 'child-1', computers: ComputerTarget.values);

Future<void> _computerCode(ScreenDriver d, ComputerTarget target) async {
  await d.tap('addComputer-${target.path}');
  await d.tap('addComputerShowCode');
}

/// A Windows computer the child uses as an administrator.
Map<String, dynamic> _computer(GalleryFamily f) => {
      ...f.mayaPhone,
      'platform': 'windows',
      'model': 'Maya-PC',
      'osVersion': '11',
      'setup': {
        'reportedAt': f.now.subtract(const Duration(minutes: 5)).toUtc().toIso8601String(),
        'stale': false,
        'features': {
          'lock_screen': 'ready',
          'pause_internet': 'degraded',
          'web_filter': 'ready',
          'screen_time': 'ready',
          'child_account_admin': 'degraded',
        },
        'missing': <String>[],
      },
    };

final _child = [
  const ScreenCase('child', route: '/child/child-1'),
  const ScreenCase('child.needs-attention', route: '/child/child-2'),
  ScreenCase('child.birth-date-missing',
      route: '/child/child-1',
      routes: (f) => f.routes(me: f.me(children: [for (final c in f.children) {...c, 'birthDate': null}]))),
  ScreenCase('child.birth-date-sheet', route: '/child/child-1', open: (d) => d.tap('editBirthDate')),
  ScreenCase('child.birth-date-calendar', route: '/child/child-1', open: (d) async {
    await d.tap('editBirthDate');
    await d.tap('editBirthDateField');
  }),
  // The new date would end OSRA for the child, so the server asks first.
  ScreenCase('child.birth-date-ends-osra',
      route: '/child/child-1',
      routes: (_) => {
            'PATCH /v1/family/children/child-1': (_) =>
                const FakeHttpError(409, {'error': 'birth_date_closes_child', 'otherParents': true}),
          },
      open: (d) async {
        await d.tap('editBirthDate');
        await d.tap('editBirthDateField');
        await d.tapOn(find.descendant(of: find.byType(CalendarDatePicker), matching: find.text('10')));
        await d.tapText(MaterialLocalizations.of(d.tester.element(find.byType(CalendarDatePicker))).okButtonLabel);
        await d.tap('editBirthDateSave');
      }),
  ScreenCase('child.computer-zone',
      route: '/child/child-1', routes: (f) => f.routes(me: f.me(devices: [f.mayaComputer()]))),
  ScreenCase('child.computer-zone-kept',
      route: '/child/child-1', routes: (f) => f.routes(me: f.me(devices: [f.mayaComputer(kept: true)]))),
  ScreenCase('child.device-menu', route: '/child/child-1', open: (d) => d.tap('deviceActionsMenu-dev-1')),
  ScreenCase('child.about-device-sheet', route: '/child/child-1', open: (d) => _deviceMenu(d, 'about')),
  ScreenCase('child.rename-device-sheet', route: '/child/child-1', open: (d) => _deviceMenu(d, 'rename')),
  ScreenCase('child.reset-pin', route: '/child/child-1', open: (d) async {
    await d.tap('deviceActionsMenu-dev-1');
    await d.tap('resetPinMenuItem-dev-1');
  }),
  ScreenCase('child.reset-pin-iphone', route: '/child/child-2', routes: _iphoneOnly, open: (d) async {
    await d.tap('deviceActionsMenu-dev-3');
    await d.tap('resetPinMenuItem-dev-3');
  }),
  // #2375: this parent has no authenticator, so the page says what to do instead of asking for a code.
  ScreenCase('child.reset-pin-text-codes-only', route: '/child/child-1', routes: _textCodesOnly, open: (d) async {
    await d.tap('deviceActionsMenu-dev-1');
    await d.tap('resetPinMenuItem-dev-1');
  }),
  ScreenCase('child.remove-device-dialog', route: '/child/child-1', open: (d) => _deviceMenu(d, 'remove')),
  ScreenCase('child.remove-device-dialog-wait', route: '/child/child-1', routes: _waitAfterReset, open: (d) async {
    await _deviceMenu(d, 'remove');
    await d.type('removeDevicePasswordField', 'a-made-up-password');
    await d.tap('removeDeviceConfirmButton');
  }),
  ScreenCase('child.remove-device-dialog-text-codes-only',
      route: '/child/child-1', routes: _textCodesOnly, open: (d) => _deviceMenu(d, 'remove')),
  // The parent closed the phone's own unlock window, or the phone has no screen lock: nothing was sent.
  for (final (name, result) in _notConfirmed)
    ScreenCase('child.remove-device-$name',
        route: '/child/child-1',
        routes: (_) => {'DELETE /v1/devices/dev-1': (_) => FakeNotConfirmed(result)}, open: (d) async {
      await _deviceMenu(d, 'remove');
      await d.type('removeDevicePasswordField', 'a-made-up-password');
      await d.tap('removeDeviceConfirmButton');
    }),
  ScreenCase('child.wind-down-dialog',
      route: '/child/child-1', open: (d) => d.tapOn(find.widgetWithText(OutlinedButton, d.l10n.windDown))),
  ScreenCase('child.apps-tab', route: '/child/child-1', open: (d) => d.tapText(d.l10n.tabApps)),
  ScreenCase('child.apps-tab-iphone', route: '/child/child-2', open: (d) => d.tapText(d.l10n.tabApps)),
  const ScreenCase('child.computer-update-windows', route: '/child/child-1', routes: _oldWindows),
  const ScreenCase('child.iphone-only', route: '/child/child-2', routes: _iphoneOnly),
  ScreenCase('child.iphone-how-it-works-sheet', route: '/child/child-2', routes: _iphoneOnly, open: (d) async {
    await d.tapText(d.l10n.tabApps);
    await d.tap('iphoneHowItWorksButton');
  }),
  ScreenCase('child.app-limit-sheet', route: '/child/child-1', open: (d) async {
    await d.tapText(d.l10n.tabApps);
    await d.tap('appAction-time_limit-com.whatsapp');
  }),
  ScreenCase('child.app-about-sheet', route: '/child/child-1', open: (d) async {
    await d.tapText(d.l10n.tabApps);
    await d.tap('appAction-time_limit-com.whatsapp');
    await d.tap('appSheetInsight');
  }),
  ScreenCase('child.social-tab', route: '/child/child-1', open: (d) => d.tapText(d.l10n.tabSocial)),
  const ScreenCase('child.location-tab', route: '/child/child-1?tab=location'),
  ScreenCase('child.alerts-tab', route: '/child/child-1', open: (d) => d.tapText(d.l10n.tabAlerts)),
  const ScreenCase('child-pair', route: '/child/child-1/pair'),
  const ScreenCase('child-pair.routine-first',
      route: '/child/child-1/pair', prefs: {'setup_routine_owed:child-1': true}),
  ScreenCase('child-pair.expired',
      route: '/child/child-1/pair',
      routes: (f) => {
            'GET /v1/devices/pair/482916/claim': (_) => const FakeHttpError(410, {'error': 'expired'}),
          }),
  for (final status in ['pending', 'approved', 'denied', 'paired'])
    ScreenCase('child-pair.$status',
        route: '/child/child-1/pair',
        routes: (f) => {'GET /v1/devices/pair/482916/claim': (_) => f.claim(status)}),
  // The pairing page of a build without the new one (OSRA_UX_P05 off), from a child and in the first setup.
  for (final status in ['pending', 'paired']) ...[
    ScreenCase('child-pair.first-page-$status',
        route: '/child/child-1/pair',
        overrides: [p05PairEnabledProvider.overrideWithValue(false)],
        routes: (f) => {'GET /v1/devices/pair/482916/claim': (_) => f.claim(status)},
        open: _nextClaimRead),
    ScreenCase('setup-pair.first-page-$status',
        route: '/setup/pair',
        prefs: const {'onboarding_child_id': 'child-1'},
        overrides: [p05PairEnabledProvider.overrideWithValue(false)],
        routes: (f) => {'GET /v1/devices/pair/482916/claim': (_) => f.claim(status)},
        open: _nextClaimRead),
  ],
  // The store build has no "Add a computer" button until the first download page is online.
  ScreenCase('add-computer', screen: _addComputer),
  for (final target in ComputerTarget.values) ...[
    ScreenCase('add-computer.${target.path}-account',
        screen: _addComputer, open: (d) => d.tap('addComputer-${target.path}')),
    ScreenCase('add-computer.${target.path}-code', screen: _addComputer, open: (d) => _computerCode(d, target)),
  ],
  for (final status in ['pending', 'approved', 'denied', 'paired'])
    ScreenCase('add-computer.$status',
        screen: _addComputer,
        routes: (f) => {'GET /v1/devices/pair/482916/claim': (_) => {...f.claim(status), 'platform': 'windows', 'model': 'Maya-PC', 'deviceName': 'Maya-PC'}},
        open: (d) => _computerCode(d, ComputerTarget.windows)),
  ScreenCase('child.add-computer-button',
      route: '/child/child-1', overrides: [computersOnOfferProvider.overrideWithValue(ComputerTarget.values)]),
  ScreenCase('child.computer-administrator',
      route: '/child/child-1', routes: (f) => f.routes(me: f.me(devices: [_computer(f)]))),
  ScreenCase('settings-permissions.computer',
      route: '/settings/permissions', routes: (f) => f.routes(me: f.me(devices: [_computer(f)]))),
  const ScreenCase('child-commands', route: '/child/child-1/commands'),
  const ScreenCase('child-consent', route: '/child/child-1/consent'),
  for (final reason in ['revoked', 'expired'])
    ScreenCase('child-consent.$reason', route: '/child/child-1/consent', routes: (f) => _noConsent(f, reason)),
  ScreenCase('child-consent.give-dialog',
      route: '/child/child-1/consent',
      routes: (f) => _noConsent(f, 'revoked'),
      open: (d) => d.tap('consentGrantButton')),
  const ScreenCase('child-consent-revoke', route: '/child/child-1/consent/revoke', extra: 'Maya'),
  const ScreenCase('child-remove', route: '/child/child-1/remove', extra: 'Maya'),
  ScreenCase('child-remove.wait', route: '/child/child-1/remove', extra: 'Maya', routes: _waitAfterReset, open: (d) async {
    await d.type('removeChildPasswordField', 'a-made-up-password');
    await d.tap('removeChildConfirmButton');
  }),
  const ScreenCase('child-remove.text-codes-only',
      route: '/child/child-1/remove', extra: 'Maya', routes: _textCodesOnly),
  for (final (name, result) in _notConfirmed)
    ScreenCase('child-remove.$name',
        route: '/child/child-1/remove',
        extra: 'Maya',
        routes: (_) => {'DELETE /v1/family/children/child-1': (_) => FakeNotConfirmed(result)}, open: (d) async {
      await d.type('removeChildPasswordField', 'a-made-up-password');
      await d.tap('removeChildConfirmButton');
    }),
  const ScreenCase('child-reports', route: '/child/child-1/reports'),
  ScreenCase('child-reports.app-list-off', route: '/child/child-1/reports', routes: (f) {
    final all = f.insights('child-1');
    const nothing = {'usedMinutes': 0, 'limitMinutes': 120, 'bonusMinutes': 0, 'effectiveLimitMinutes': 120};
    return {
      ..._appListOff(f),
      'GET /v1/reports/insights': (_) => {
            ...all,
            'totalAppMinutes': 0,
            'avgDailyMinutes': 0,
            'categories': <Object>[],
            'apps': <Object>[],
            'trend': [for (final day in all['trend'] as List) {...day as Map<String, dynamic>, 'minutes': 0}],
            'limitRings': {'daily': nothing, 'apps': <Object>[]},
            'timeline': [(all['timeline'] as List).last],
            'summary': {...f.summary, 'totalAppMinutes': 0, 'topApps': <Object>[]},
          },
    };
  }),
  // OSRA Kids from Google Play reads no calls or texts, so nothing on the page speaks of them.
  ScreenCase('child-reports.store-edition',
      route: '/child/child-2/reports',
      routes: (f) {
        final all = f.insights('child-2');
        final none = {...f.summary, 'calls': 0, 'sms': 0};
        return {
          ...f.routes(),
          'GET /v1/reports/insights': (_) => {
                ...all,
                'timeline': [
                  for (final item in all['timeline'] as List)
                    if (item['kind'] != 'call' && item['kind'] != 'sms') item,
                ],
                'summary': none,
              },
        };
      },
      open: (d) => d.tap('insightsSection-social')),
  const ScreenCase('child-reports.iphone', route: '/child/child-2/reports', routes: _iphoneOnly),
  const ScreenCase('child-history', route: '/child/child-1/history'),
  const ScreenCase('child-social', route: '/child/child-1/social'),
  ScreenCase('child-social.app-sheet', route: '/child/child-1/social', open: (d) => d.tapText('WhatsApp')),
  ScreenCase('child-social.leave-dialog', route: '/child/child-1/social', open: (d) async {
    await d.tap('socialInAppSearchSwitch');
    await d.back();
  }),
  const ScreenCase('child-searches', route: '/child/child-1/searches'),
  ScreenCase('child-searches.details-sheet',
      route: '/child/child-1/searches', open: (d) => d.tapText('made-up search about feeling very sad')),
  ScreenCase('child-social.message-sheet',
      route: '/child/child-1/social',
      open: (d) => d.show((c) => SnippetVaultModal.show(
            c,
            title: 'Unknown number',
            snippet: 'nobody likes you, do not come to school tomorrow',
            severity: 'critical',
            concernTypes: const ['cyberbullying', 'grooming'],
            sourceLabel: 'WhatsApp',
            timestamp: DateTime.now().subtract(const Duration(minutes: 20)),
            flaggedDirection: 'inbound',
            contextBefore: const [models.SocialContextLine(text: 'yes, after class', direction: 'outbound')],
            contextAfter: const [models.SocialContextLine(text: 'why are you saying that', direction: 'outbound')],
          ))),
  ScreenCase('child-social.uncertain-name-sheet',
      route: '/child/child-1/social',
      open: (d) => d.show(
          (c) => showModalBottomSheet<void>(context: c, builder: (_) => const ChatIdentityUncertaintySheet()))),
];

Map<String, FakeRoute> _noConsent(GalleryFamily f, String reason) => {
      'GET /v1/family/children/child-1/consent': (_) => consentStatusPayload(
            active: false,
            reason: reason,
            records: [
              consentRecordJson(
                revokedAt: reason == 'revoked' ? f.now.subtract(const Duration(days: 2)) : null,
                expiresAt: reason == 'expired' ? f.now.subtract(const Duration(days: 2)) : null,
              ),
            ],
          ),
    };

Map<String, FakeRoute> _appListOff(GalleryFamily f) => {
      ...f.routes(
          me: f.me(devices: [
        {...f.mayaPhone, 'appInfoShared': false},
      ])),
      'GET /v1/devices/dev-1/apps': (_) => installedAppsPayload(apps: const [], reportedAt: null),
      'GET /v1/social/events': (_) => {'items': <Object>[], 'total': 0},
    };

final _rules = [
  const ScreenCase('child-screen-time', route: '/child/child-1/screen-time'),
  // The phone does not send its app list and screen time, because nobody chose "Agree" there.
  for (final (id, route) in [('child-screen-time', 'screen-time'), ('child-social', 'social')])
    ScreenCase('$id.app-list-off', route: '/child/child-1/$route', routes: _appListOff),
  ScreenCase('child-rules.app-picker-app-list-off',
      screen: (_) => const AppPicker(childId: 'child-1', childName: 'Maya'), routes: _appListOff),
  const ScreenCase('child-rules', route: '/child/child-1/rules'),
  // The Web filter row opens the page that `child-web-filter` shows.
  for (final section in const ['limits', 'bedtime', 'schoolHours'])
    ScreenCase('child-rules.$section', route: '/child/child-1/rules', open: (d) => d.tap('rulesRow-$section')),
  ScreenCase('child-rules.time-dialog', route: '/child/child-1/rules', open: (d) async {
    await d.tap('rulesRow-bedtime');
    await d.tapOn(find.textContaining(RegExp(r'(9|21)[:.]00')));
  }),
  ScreenCase('child-rules.leave-dialog', route: '/child/child-1/rules', open: (d) async {
    await d.tap('bedtimeEnabledSwitch');
    await d.back();
  }),
  const ScreenCase('child-rules.apps-tab', route: '/child/child-1/rules?tab=apps'),
  ScreenCase('child-rules.app-picker', screen: (_) => const AppPicker(childId: 'child-1', childName: 'Maya')),
  // #2515: preinstalled YouTube and browsers appear without tapping "Show system apps"; Settings/Phone stay hidden.
  ScreenCase(
    'child-rules.app-picker.preinstalled',
    screen: (_) => const AppPicker(childId: 'child-1', childName: 'Maya'),
    routes: (f) => {
      'GET /v1/devices/dev-1/apps': (_) => installedAppsPayload(
            apps: [
              installedAppJson('com.google.android.youtube', 'YouTube', isSystem: true),
              installedAppJson('com.android.chrome', 'Chrome', isSystem: true),
              installedAppJson('com.sec.android.app.sbrowser', 'Samsung Internet', isSystem: true),
              installedAppJson('org.khanacademy.android', 'Khan Academy'),
              installedAppJson('com.android.settings', 'Settings', isSystem: true),
              installedAppJson('com.android.dialer', 'Phone', isSystem: true),
            ],
            reportedAt: f.at(const Duration(minutes: 12)),
          ),
    },
  ),
  ScreenCase('child-rules.routines-tab',
      route: '/child/child-1/rules', open: (d) => d.tap('rulesRow-routines')),
  ScreenCase('child-rules.routine-dialog', route: '/child/child-1/rules', open: (d) async {
    await d.tap('rulesRow-routines');
    await d.tapText('Homework');
  }),
  const ScreenCase('child-web-filter', route: '/child/child-1/web-filter'),
  const ScreenCase('child-web-filter.iphone', route: '/child/child-2/web-filter'),
  const ScreenCase('child-web-filter.iphone-only', route: '/child/child-2/web-filter', routes: _iphoneOnly),
  // One allowed site more than the iPhone takes.
  ScreenCase('child-web-filter.iphone-too-many-sites',
      route: '/child/child-2/web-filter',
      routes: (f) => {
            ..._iphoneOnly(f),
            'GET /v1/rules/child-2': (_) => ruleSetPayload('child-2',
                    webFilter: {
                      'enabled': true,
                      'blockedCategories': ['pornography', 'gambling'],
                      'allowedDomains': [for (var i = 1; i <= 28; i++) 'site$i.example'],
                      'blockedDomains': <String>[],
                      'enforceSafeSearch': true,
                      'youtubeRestrictedMode': 'strict',
                    }),
          }),
  ScreenCase('child-web-filter.site-dialog',
      route: '/child/child-1/web-filter', open: (d) => d.tapText(d.l10n.p12AllowSite)),
  ScreenCase('child-web-filter.turn-off-dialog', route: '/child/child-1/web-filter', open: (d) async {
    await d.tap('p12-recommended-switch');
    await d.tap('p12-recommended-switch');
  }),
];

final _places = [
  const ScreenCase('map', route: '/map'),
  ScreenCase('map.earlier-today-sheet', route: '/map', open: (d) => d.tap('p13EarlierTodayRow')),
  ScreenCase('map.add-place-dialog', route: '/map', open: (d) => d.tap('p13AddPlaceButton')),
  ScreenCase('map.focus',
      screen: (_) => FamilyMapScreen(
          focus: MapFocus.fromPing(
              models.LocationPing(
                  deviceId: 'dev-1', lat: 25.2048, lng: 55.2708, accuracyM: 18, timestamp: DateTime.now()),
              childId: 'child-1',
              label: 'Maya'))),
  ScreenCase('map.child-sheet',
      route: '/map',
      open: (d) => d.show((c) {
            final f = GalleryFamily(DateTime.now());
            return showChildMapSheet(
              c,
              child: models.Child.fromJson(f.children.first),
              ping: models.LocationPing.fromJson(f.ping('dev-1', 25.2048, 55.2708, const Duration(minutes: 4))),
              device: models.Device.fromJson(f.mayaPhone),
            );
          })),
  ScreenCase('map.new-place-dialog',
      route: '/map',
      open: (d) => d.show((c) => showGeofenceCreateDialog(c,
          children: [for (final child in GalleryFamily(DateTime.now()).children) models.Child.fromJson(child)],
          initialCenter: const LatLng(25.2048, 55.2708)))),
];

const _endsForMaya = {
  'children': [
    {'displayName': 'Maya'},
  ],
  'otherParents': true,
};

/// A store with made-up prices. Nothing can be bought in a picture.
class _PictureStore implements StoreBilling {
  const _PictureStore();
  @override
  PlanStore get store => PlanStore.googlePlay;
  @override
  Stream<List<StorePurchase>> get purchases => const Stream.empty();
  @override
  Future<List<PlanOffer>> offers() async => const [
        PlanOffer(period: PlanPeriod.monthly, price: r'$1.23'),
        PlanOffer(period: PlanPeriod.yearly, price: r'$12.34'),
      ];
  @override
  Future<bool> buy(PlanOffer offer, {required String accountId}) async => false;
  @override
  Future<void> restore() async {}
  @override
  Future<void> finish(StorePurchase purchase) async {}
  @override
  Future<bool> manage() async => false;
}

/// A build that can sell the family plan.
final _planOn = [
  planEnabledProvider.overrideWithValue(true),
  storeBillingProvider.overrideWithValue(const _PictureStore()),
];

Map<String, dynamic> _noPlan({bool owner = true}) => {
      'plan': null, 'status': 'none', 'until': null, 'auto_renews': false, 'source': null, 'manage_on': null,
      if (owner) 'store_account_id': '0123456789abcdef0123456789abcdef',
    };

final _settings = [
  const ScreenCase('settings', route: '/settings'),
  ScreenCase('settings-plan',
      route: '/settings/plan',
      overrides: _planOn,
      routes: (_) => {'GET /v1/family/entitlement': (_) => _noPlan()}),
  ScreenCase('settings.sign-out-everywhere-dialog',
      route: '/settings', open: (d) => d.tap('settingsRow-signOutAll')),
  ScreenCase('settings.sign-out-failed',
      route: '/settings',
      secure: const {'jwt': 'made-up', 'refresh': 'made-up'},
      routes: (_) => {
            'POST /v1/auth/logout': (request) => throw DioException(
                requestOptions: RequestOptions(path: request.path), type: DioExceptionType.connectionTimeout),
          },
      open: (d) async {
        await d.tap('settingsRow-signOut');
        await d.holdSnackBar();
      }),
  ScreenCase('settings.time-zone-sheet', route: '/settings', open: (d) => d.tap('settingsRow-timeZone')),
  // The chosen zone would end OSRA for a child, so the server asks first.
  ScreenCase('settings.time-zone-ends-osra',
      route: '/settings',
      routes: (_) => {'PATCH /v1/family/me': (_) => const FakeHttpError(409, {'error': 'timezone_closes_child', ..._endsForMaya})},
      open: (d) async {
        await d.tap('settingsRow-timeZone');
        await d.tapOn(find.descendant(of: find.byType(TimezonePickerSheet), matching: find.byType(ListTile)).at(1));
      }),
  const ScreenCase('settings-about', route: '/settings/about'),
  const ScreenCase('settings-digests', route: '/settings/digests'),
  ScreenCase('settings-digests.test-dialog',
      route: '/settings/digests',
      routes: (_) => {
            'POST /v1/digests/send-now': (_) => {'markdown': '# Made-up digest\n\nMaya used YouTube for 35 minutes.'},
          },
      open: (d) => d.tapText(d.l10n.digestPrefsSendNow)),
  ScreenCase('settings-digests.leave-dialog', route: '/settings/digests', open: (d) async {
    // At large text the title stands above the switch and takes no tap.
    await d.tapText(d.l10n.digestPrefsWeeklyBody);
    await d.back();
  }),
  const ScreenCase('settings-notifications', route: '/settings/notifications'),
  ScreenCase('settings-notifications.turn-off-dialog',
      route: '/settings/notifications', open: (d) => d.tapOn(find.byType(Switch))),
  const ScreenCase('settings-appearance', route: '/settings/appearance'),
  ScreenCase('settings-appearance.language-list',
      route: '/settings/appearance', open: (d) => d.tap('localeSelector')),
  const ScreenCase('settings-password', route: '/settings/password'),
  const ScreenCase('settings-permissions', route: '/settings/permissions'),
  const ScreenCase('settings-privacy', route: '/settings/privacy'),
  ScreenCase('settings-privacy.choose-child-sheet',
      route: '/settings/privacy', open: (d) => d.tap('privacyConsent')),
  const ScreenCase('settings-delete-account', route: '/settings/delete-account'),
  ScreenCase('settings-delete-account.wait', route: '/settings/delete-account', routes: _waitAfterReset, open: (d) async {
    await d.type('deleteAccountConfirm', 'parent@example.com');
    await d.tap('deleteAccountSubmit');
    await d.type('reauthPassword', 'a-made-up-password');
    await d.tap('reauthConfirm');
  }),
  const ScreenCase('settings-delete-account.text-codes-only', route: '/settings/delete-account', routes: _textCodesOnly),
];

Map<String, FakeRoute> _twoStepOn(GalleryFamily f, {bool authenticator = true}) => {
      ...f.routes(me: f.me(parent: f.parent(mfa: true))),
      'GET /v1/auth/mfa/status': (_) => {
            'mfaEnabled': true,
            'totpEnabled': authenticator,
            'mfaSmsEnabled': true,
            'phoneVerified': true,
            'maskedPhone': '+971 •• ••• ••12',
            'otpChannel': 'whatsapp',
          },
    };

Map<String, FakeRoute> _textOnly(GalleryFamily f) => {
      ..._twoStepOn(f),
      'GET /v1/auth/mfa/status': (_) => {
            'mfaEnabled': true,
            'totpEnabled': false,
            'mfaSmsEnabled': true,
            'phoneVerified': true,
            'maskedPhone': '+971 •• ••• ••12',
            'otpChannel': 'whatsapp',
          },
    };
Map<String, FakeRoute> _textCodesOnly(GalleryFamily f) => _twoStepOn(f, authenticator: false);

final _twoStep = [
  const ScreenCase('settings-mfa', route: '/settings/mfa'),
  ScreenCase('settings-mfa.on', screen: (_) => const MfaSettingsScreen(mfaEnabledOverride: true), routes: _twoStepOn),
  ScreenCase('settings-mfa.confirm-dialog',
      route: '/settings/mfa', open: (d) => d.show((c) => showReauthDialog(c))),
  ScreenCase('settings-mfa.confirm-dialog-both',
      screen: (_) => const MfaSettingsScreen(mfaEnabledOverride: true),
      routes: _twoStepOn,
      open: (d) => d.tap('mfaRegenerateButton')),
  ScreenCase('settings-mfa.confirm-dialog-password-only',
      route: '/settings/mfa', routes: _textOnly, open: (d) => d.tap('mfaRegenerateButton')),
  ScreenCase('mfa-set-up.confirm-dialog', screen: (_) => const MfaEnrollScreen(), routes: _textOnly),
  ScreenCase('mfa-set-up',
      screen: (_) => const MfaEnrollScreen(),
      routes: _textOnly,
      open: (d) async {
        await d.type('reauthPassword', 'a-made-up-password');
        await d.tap('reauthConfirm');
      }),
  ScreenCase('mfa-set-up.no-longer-works',
      screen: (_) => const MfaEnrollScreen(),
      routes: (f) => {..._textOnly(f), 'POST /v1/auth/mfa/verify': (_) => const FakeHttpError(400, {'error': 'mfa_not_enrolled'})},
      open: (d) async {
        await d.type('reauthPassword', 'a-made-up-password');
        await d.tap('reauthConfirm');
        await d.type('mfaEnrollCode', '123456');
        await d.tap('mfaVerifyButton');
      }),
  ScreenCase('mfa-recovery-codes',
      screen: (_) => const RecoveryCodesScreen(
          batch: models.RecoveryCodeBatch(codes: GalleryFamily.recoveryCodes, sessionKept: true))),
  ScreenCase('mfa-recovery-codes.leave-dialog',
      screen: (_) => const RecoveryCodesScreen(batch: models.RecoveryCodeBatch(codes: GalleryFamily.recoveryCodes)),
      open: (d) => d.back()),
  ScreenCase('phone-number', screen: (_) => const PhoneVerifyScreen()),
  ScreenCase('phone-number.change', screen: (_) => const PhoneVerifyScreen(isChange: true)),
  ScreenCase('phone-number.code',
      screen: (_) => const PhoneVerifyScreen(),
      routes: (f) => {
            'POST /v1/auth/phone/start': (_) => {
                  'challengeId': 'challenge-1',
                  'maskedPhone': '+971 •• ••• ••12',
                  'expiresAt': f.ahead(const Duration(minutes: 9)),
                  'channel': 'whatsapp',
                  'resendAfterSeconds': 60,
                },
          },
      open: (d) async {
        await d.type('phoneNumberField', '+971500000012');
        await d.tap('phoneSendCode');
        // The first code asks who is asking.
        if (find.byType(ReauthDialog).evaluate().isNotEmpty) {
          await d.type('reauthPassword', 'a-made-up-password');
          await d.tap('reauthConfirm');
        }
      }),
  ScreenCase('mfa-recovery', screen: (_) => const MfaRecoveryScreen(), auth: _signedOut),
  ScreenCase('mfa-reset-request', screen: (_) => const MfaResetRequestScreen(), auth: _signedOut),
  for (final stage in MfaResetStage.values)
    ScreenCase('mfa-reset-waiting.${stage.name}', auth: _signedOut, screen: (_) {
      final now = DateTime.now();
      return MfaResetWaitingScreen(
        progress: MfaResetProgress(
          requestId: 'reset-1',
          stage: stage,
          email: 'parent@example.com',
          mailboxExpiresAt: now.add(const Duration(minutes: 50)),
          codeExpiresAt: now.add(const Duration(minutes: 20)),
          witnessDeadline: now.add(const Duration(hours: 22)),
          windowEndsAt: now.add(const Duration(hours: 70)),
        ),
      );
    }),
  ScreenCase('mfa-reset-waiting.finish-dialog',
      auth: _signedOut,
      screen: (_) => MfaResetWaitingScreen(
            progress: MfaResetProgress(
              requestId: 'reset-1',
              stage: MfaResetStage.window,
              email: 'parent@example.com',
              windowEndsAt: DateTime.now().subtract(const Duration(hours: 1)),
            ),
          ),
      open: (d) => d.tap('mfaResetFinish')),
  ScreenCase('mfa-reset-code', screen: (_) => const MfaResetWitnessScreen(requestId: 'reset-1'), auth: _signedOut),
  ScreenCase('mfa-reset-approve',
      route: '/mfa/reset/approve?requestId=reset-1',
      routes: (f) => {
            'GET /v1/auth/mfa/reset/pending': (_) => {
                  'requests': [f.resetRequest('mailbox_confirmed')],
                },
          }),
  ScreenCase('mfa-reset-approve.decline-dialog',
      screen: (_) => const MfaResetApprovalScreen(
          requestId: 'reset-1', requesterName: 'Sami Rahman', requesterRole: 'co-parent'),
      open: (d) => d.tap('mfaResetDecline')),
];
