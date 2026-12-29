import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../api/permission_errors.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/family_provider.dart';
import '../../providers/locale_provider.dart';
import '../../providers/notification_levels_provider.dart';
import '../../providers/theme_provider.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/error_retry_view.dart';
import '../plan/family_plan.dart';
import 'timezone_catalog.dart';
import 'timezone_picker_sheet.dart';
import 'timezone_question.dart';
import '../auth/sign_out.dart';

/// Feature switch for UX Final Decisions **P-22 Settings** (#1179).
///
/// Enable with `--dart-define=OSRA_UX_P22=true` (or `OSRA_UX_FINAL=true`), or override [p22SettingsEnabledProvider] in tests. When it is
/// false nothing routes to this screen, so the app keeps the settings entries it shipped with.
const bool kEnableUxP22Settings = bool.fromEnvironment(
  'OSRA_UX_P22',
  defaultValue: bool.fromEnvironment('OSRA_UX_FINAL', defaultValue: false),
);

final p22SettingsEnabledProvider = Provider<bool>((ref) => kEnableUxP22Settings);

/// P-22 (`#1179`, Bureau row): a plain grouped list with the current value on every row — language and
/// appearance on top, then security, then the account. No score, no tiles, no travel mode, and **no Parent PIN
/// row** (Fix 4: the phone lock is the only app-level unlock).
///
/// Every label here is either an approved key that already existed (`languageLabel`, `appearanceTitle`,
/// `mfaSettingsTitle`, `mfaRecoveryCodesTitle`, `appAboutThisApp`, `deleteAccountTitle`) or one of the six
/// the Arabic Language Bureau signed for this screen at 20:11 UAE.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(context.l10n.settingsTitle)),
      body: const SafeArea(child: SettingsP22Body()),
    );
  }
}

/// P-22 grouped Settings list body, shared by [SettingsScreen] (`/settings`) and
/// the P-07 Home Settings tab (U103) so switching to Settings never requires a
/// second "Settings → Settings" tap.
class SettingsP22Body extends ConsumerStatefulWidget {
  final Future<void> Function()? onSignOut;
  final bool includePrivacyRow;

  const SettingsP22Body({
    super.key,
    this.onSignOut,
    this.includePrivacyRow = false,
  });

  @override
  ConsumerState<SettingsP22Body> createState() => _SettingsP22BodyState();
}

class _SettingsP22BodyState extends ConsumerState<SettingsP22Body> {
  bool _signingOut = false;
  bool _signingOutAll = false;
  bool _savingTimeZone = false;

  Future<void> _signOut() async {
    setState(() => _signingOut = true);
    final override = widget.onSignOut;
    if (override != null) {
      await override();
    } else {
      await signOutOrExplain(context, ref);
    }
    if (mounted) setState(() => _signingOut = false);
  }

  /// `/v1/auth/logout-all` revokes every refresh token of this parent, this device included; the app then signs
  /// itself out the same way the single-device row does. The confirm step comes first and Cancel is the default,
  /// because this row is one tap from signing out every phone the account uses (UI/UX Bureau, 22:12 UAE).
  Future<void> _signOutEverywhere() async {
    if (_signingOutAll) return;
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        // Large text on a small phone doesn't fit: the title and the text scroll together above the buttons.
        scrollable: true,
        key: const ValueKey('settingsSignOutAllDialog'),
        title: Text(l10n.settingsSignOutAllTitle),
        content: Text(l10n.settingsSignOutAllBody),
        actions: [
          TextButton(
            key: const ValueKey('settingsSignOutAllCancel'),
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n.cancel),
          ),
          TextButton(
            key: const ValueKey('settingsSignOutAllConfirm'),
            onPressed: () => Navigator.of(ctx).pop(true),
            style: TextButton.styleFrom(foregroundColor: Theme.of(ctx).colorScheme.error),
            child: Text(l10n.settingsSignOutAllConfirm),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _signingOutAll = true);
    // osra-security#92: the notifier keeps the ordering — push removal first, then the account-wide
    // revocation, then local clear — because the removal authenticates with the session being revoked.
    // A failed revocation leaves the phone signed in, so it can be retried (Claude, 11:36).
    try {
      await ref.read(authProvider.notifier).logoutEverywhere();
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _signingOutAll = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(friendlyErrorText(l10n, e, () => l10n.saveFailed)),
      ));
    }
  }

  /// B1 (UI/UX Bureau, 00:53): the current language and theme, from the appearance screen's own labels.
  String _languageValue(AppLocalizations l10n, Locale? locale) => switch (locale?.languageCode) {
        'ar' => l10n.arabic,
        'en' => l10n.english,
        final String code when kSupportedLanguageCodes.contains(code) =>
          languageAutonym(code),
        _ => l10n.system,
      };

  String _themeValue(AppLocalizations l10n, ThemeMode mode) => switch (mode) {
        ThemeMode.light => l10n.light,
        ThemeMode.dark => l10n.dark,
        ThemeMode.system => l10n.system,
      };

  /// A21: the family's zone in words, never a raw IANA id and never a raw number. Before #1211 only the
  /// offset was in the snapshot; the payload has carried `timezone` all along, so once it is parsed the row
  /// names the city ("Dubai (GMT+4)") and falls back to the offset only while no zone is set.
  String _timeZoneValue(BuildContext context, AppLocalizations l10n) {
    final family = ref.watch(familyProvider).valueOrNull?.family;
    final zone = family?.timezone?.trim() ?? '';
    if (family?.timezoneSource != 'default' && zone.isNotEmpty) {
      return formatTimezoneLabel(zone, languageCode: Localizations.localeOf(context).languageCode);
    }
    return _utcOffsetLabel(l10n);
  }

  String _utcOffsetLabel(AppLocalizations l10n) {
    final minutes = ref.watch(familyProvider).valueOrNull?.family.utcOffsetMinutes;
    // B2 (Arabic and UI/UX Bureaus, 00:53): a time zone is never 'off'. No clock means no value.
    if (minutes == null) return '';
    final sign = minutes < 0 ? '-' : '+' ;
    final abs = minutes.abs();
    final hh = abs ~/ 60;
    final mm = abs % 60;
    final offset = mm == 0 ? 'UTC$sign$hh' : 'UTC$sign${hh.toString().padLeft(2, '0')}:${mm.toString().padLeft(2, '0')}';
    return ltrIsolate(offset);
  }

  /// #1211: the same city sheet the digest preferences use, so a family zone and a digest zone are chosen
  /// with one interaction and one set of approved labels.
  Future<void> _pickTimeZone() async {
    if (_savingTimeZone) return;
    final l10n = context.l10n;
    final family = ref.read(familyProvider).valueOrNull?.family;
    final currentId =
        family?.timezoneSource != 'default' ? family?.timezone?.trim() : null;
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => TimezonePickerSheet(
        title: l10n.digestPrefsTimezonePickerTitle,
        searchHint: l10n.digestPrefsTimezoneSearchHint,
        emptyText: l10n.digestPrefsTimezoneEmpty,
        currentId: currentId,
        searchKey: const ValueKey('settingsTimezoneSearch'),
        options: orderedTimezones(
            currentId == null || currentId.isEmpty ? defaultDeviceTimezone() : currentId),
      ),
    );
    if (picked == null || picked == currentId || !mounted) return;
    await _saveTimeZone(picked);
  }

  Future<void> _saveTimeZone(String id) async {
    setState(() => _savingTimeZone = true);
    // Captured before the await: if the parent leaves Settings while the save is in flight, this widget's
    // `ref` is gone, but the app-scoped family state must still refresh to the accepted zone (Codex, #1313).
    final container = ProviderScope.containerOf(context, listen: false);
    try {
      if (await saveFamilyTimeZone(context, container.read(apiClientProvider), id)) {
        container.invalidate(familyProvider);
      }
    } catch (e) {
      if (mounted) {
        showErrorSnackBar(
          context,
          friendlyErrorText(context.l10n, e, () => context.l10n.digestPrefsTimezoneFailed),
          onRetry: () => _saveTimeZone(id),
        );
      }
    } finally {
      if (mounted) setState(() => _savingTimeZone = false);
    }
  }

  /// "All on" until the parent changes a category, then "Custom". Read from this phone's cached copy only
  /// (no request from the Settings list); no value until the cache has been read.
  String? _notificationsValue(AppLocalizations l10n) {
    final custom = ref.watch(notificationLevelsCustomProvider).valueOrNull;
    if (custom == null) return null;
    return custom ? l10n.notifyLevelsSummaryCustom : l10n.notifyLevelsSummaryDefault;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final overview = ref.watch(familyProvider).valueOrNull;
    final twoStepOn = overview?.parent.mfaEnabled ?? false;
    final allDevices = overview?.devices ?? const [];
    final bool hasDegraded = allDevices.any((d) {
      if (!d.hasCapabilityReport) return false;
      final setup = d.setup!;
      if (setup.stale) return false;
      if (setup.missing.isNotEmpty) return true;
      return setup.features.values
          .any((state) => state == 'degraded' || state == 'unavailable');
    });
    final bool allFreshReady = allDevices.isNotEmpty &&
        allDevices.every((d) {
          if (!d.hasCapabilityReport) return false;
          final setup = d.setup!;
          if (setup.stale || setup.missing.isNotEmpty || setup.features.isEmpty) {
            return false;
          }
          return !setup.features.values
              .any((state) => state == 'degraded' || state == 'unavailable');
        });
    final String? permissionsValue = hasDegraded
        ? l10n.phoneSetupStateDegraded
        : allFreshReady
            ? l10n.phoneSetupStateReady
            : null;

    // A21: every row carries its current value on the trailing side and wraps under the label at 320 px /
    // 200 %, so a long value never truncates the label it belongs to.
    Widget row({
      required Key key,
      required String label,
      String? value,
      IconData icon = Icons.chevron_right,
      VoidCallback? onTap,
      bool danger = false,
    }) =>
        LayoutBuilder(
          builder: (context, constraints) {
            // The spec is about the screen, not the row: at 390 px the value sits on the trailing side,
            // at 320 px (or once the text is scaled) it wraps under its label. A row inside a card is
            // ~60 px narrower than the screen, so measuring the row here would wrap at 390 too.
            final screenWidth = MediaQuery.sizeOf(context).width;
            final narrow = screenWidth < 360 || MediaQuery.textScalerOf(context).scale(14) > 16;
            final valueStyle =
                theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);
            final titleStyle = danger
                ? theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.error)
                : null;
            return ListTile(
              key: key,
              minVerticalPadding: AppSpace.md,
              leading: Icon(icon,
                  color: danger ? theme.colorScheme.error : theme.colorScheme.onSurfaceVariant),
              title: Text(label, style: titleStyle),
              subtitle: narrow && value != null ? Text(value, style: valueStyle) : null,
              trailing: narrow ? null : Text(value ?? '', style: valueStyle),
              onTap: onTap,
            );
          },
        );

    Widget group(String heading, List<Widget> children) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(AppSpace.lg, AppSpace.md, AppSpace.lg, AppSpace.xs),
              child: Text(heading, style: theme.textTheme.titleSmall),
            ),
            Card(
              margin: const EdgeInsets.symmetric(horizontal: AppSpace.lg),
              child: Column(children: children),
            ),
          ],
        );

    // P-22 / Karim's pick: the security check sits on top and shows only while something is unfinished.
    // With no "codes saved" flag to read, the only item it can honestly carry is two-step verification.
    final securityCard = twoStepOn
        ? null
        : Card(
            key: const ValueKey('settingsSecurityCard'),
            margin: const EdgeInsetsDirectional.fromSTEB(AppSpace.lg, AppSpace.sm, AppSpace.lg, 0),
            child: Padding(
              padding: const EdgeInsets.all(AppSpace.lg),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(l10n.settingsSecurityCardTitle, style: theme.textTheme.titleMedium),
                  const SizedBox(height: AppSpace.xs),
                  Text(l10n.settingsSecurityCardLine, style: theme.textTheme.bodyMedium),
                  const SizedBox(height: AppSpace.sm),
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: FilledButton(
                      key: const ValueKey('settingsSecurityCardButton'),
                      onPressed: () => context.push('/settings/mfa'),
                      child: Text(l10n.settingsSecurityCardButton),
                    ),
                  ),
                ],
              ),
            ),
          );

    return ListView(
      key: const ValueKey('settingsList'),
      padding: const EdgeInsets.only(bottom: AppSpace.xl),
      children: [
        if (securityCard != null) securityCard,
        group(l10n.settingsGroupLanguage, [
          row(
            key: const ValueKey('settingsRow-language'),
            label: l10n.languageLabel,
            icon: Icons.translate,
            value: _languageValue(l10n, ref.watch(localeProvider)),
            onTap: () => context.push('/settings/appearance'),
          ),
          row(
            key: const ValueKey('settingsRow-appearance'),
            label: l10n.appearanceTitle,
            icon: Icons.palette_outlined,
            value: _themeValue(l10n, ref.watch(themeModeProvider)),
            onTap: () => context.push('/settings/appearance'),
          ),
          row(
            key: const ValueKey('settingsRow-timeZone'),
            label: l10n.settingsTimeZone,
            icon: Icons.public,
            value: _timeZoneValue(context, l10n),
            onTap: _savingTimeZone ? null : _pickTimeZone,
          ),
        ]),
        group(l10n.settingsGroupSecurity, [
          row(
            key: const ValueKey('settingsRow-permissions'),
            label: l10n.familyPermissions,
            value: permissionsValue,
            icon: Icons.fact_check_outlined,
            onTap: () => context.push('/settings/permissions'),
          ),
          row(
            key: const ValueKey('settingsRow-twoStep'),
            label: l10n.mfaSettingsTitle,
            value: twoStepOn ? l10n.settingsValueOn : l10n.settingsValueOff,
            icon: Icons.verified_user_outlined,
            onTap: () => context.push('/settings/mfa'),
          ),
          if (twoStepOn)
            row(
              key: const ValueKey('settingsRow-recoveryCodes'),
              label: l10n.mfaRecoveryCodesTitle,
              icon: Icons.key_outlined,
              onTap: () => context.push('/settings/mfa'),
            ),
          // #716: a signed-in parent changes their own password.
          row(
            key: const ValueKey('settingsRow-changePassword'),
            label: l10n.changePasswordMenu,
            icon: Icons.password_outlined,
            onTap: () => context.push('/settings/password'),
          ),
        ]),
        group(l10n.settingsGroupAccount, [
          if (ref.watch(planEnabledProvider))
            row(
              key: const ValueKey('settingsRow-plan'),
              label: l10n.planTitle,
              icon: Icons.workspace_premium_outlined,
              onTap: () => context.push('/settings/plan'),
            ),
          row(
            key: const ValueKey('settingsRow-about'),
            label: l10n.appAboutThisApp,
            icon: Icons.info_outline,
            onTap: () => context.push('/settings/about'),
          ),
          row(
            key: const ValueKey('settingsRow-signOut'),
            label: l10n.settingsSignOut,
            icon: Icons.logout,
            onTap: _signingOut ? null : _signOut,
          ),
          row(
            key: const ValueKey('settingsRow-signOutAll'),
            label: l10n.settingsSignOutAll,
            icon: Icons.devices_other,
            onTap: _signingOutAll ? null : _signOutEverywhere,
          ),
          // Settings > Notifications (Karim, 3 Dec): how this phone tells the parent about each alert kind.
          // Next to the digest row, the other "how OSRA reaches me" setting, inside an existing group so the
          // list keeps its three-group shape (P-22).
          row(
            key: const ValueKey('settingsRow-notifications'),
            label: l10n.notifyLevelsRowLabel,
            icon: Icons.notifications_outlined,
            value: _notificationsValue(l10n),
            onTap: () => context.push('/settings/notifications'),
          ),
          row(
            key: const ValueKey('settingsRow-digest'),
            label: l10n.digestPrefsTitle,
            icon: Icons.mail_outline,
            onTap: () => context.push('/settings/digests'),
          ),
          if (widget.includePrivacyRow)
            row(
              key: const ValueKey('homeSettingsPrivacy'),
              label: l10n.privacyMenu,
              icon: Icons.privacy_tip_outlined,
              onTap: () => context.push('/settings/privacy'),
            ),
          // Delete account is last in Account and in the error colour (A21 rule).
          row(
            key: const ValueKey('settingsRow-deleteAccount'),
            label: l10n.deleteAccountTitle,
            icon: Icons.delete_outline,
            danger: true,
            onTap: () => context.push('/settings/delete-account'),
          ),
        ]),
      ],
    );
  }
}
