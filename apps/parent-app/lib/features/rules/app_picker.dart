import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/models.dart';
import '../../l10n/l10n.dart';
import '../../providers/family_provider.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/fitting_text.dart';
import '../social/social_app_catalog.dart' show kSocialApps, socialAppKeyForPackage;
import 'app_info_off_notice.dart';

/// Preinstalled browsers and commonly used media/social apps that OEMs frequently ship on the
/// system partition (`isSystem: true`), shown in the default picker list alongside every package
/// known to [kSocialApps] (#2515). Core system utilities (Settings, Phone, Contacts, etc.) stay
/// behind "Show system apps".
final Set<String> _kCommonChildSystemPackages = {
  for (final app in kSocialApps)
    for (final pkg in app.packageIds) pkg.toLowerCase(),
  // Browsers
  'com.android.chrome',
  'com.chrome.beta',
  'com.chrome.dev',
  'com.chrome.canary',
  'com.sec.android.app.sbrowser',
  'org.mozilla.firefox',
  'org.mozilla.firefox_beta',
  'org.mozilla.focus',
  'com.microsoft.emmx',
  'com.opera.browser',
  'com.opera.mini.native',
  'com.opera.gx',
  'com.brave.browser',
  'com.duckduckgo.mobile.android',
  'com.android.browser',
  'com.mi.globalbrowser',
  'com.huawei.browser',
  'com.heytap.browser',
  'com.coloros.browser',
  'com.vivo.browser',
  'com.ucmobile.intl',
  'com.vivaldi.browser',
  'com.kiwibrowser.browser',
  // Commonly preinstalled media, video, music, social, and game apps
  'com.google.android.apps.youtube.music',
  'com.netflix.mediaclient',
  'com.spotify.music',
  'com.amazon.avod.thirdpartyclient',
  'com.disney.disneyplus',
  'tv.twitch.android.app',
  'com.instagram.barcelona',
  'com.pinterest',
  'com.google.android.play.games',
  'com.google.android.videos',
};

/// True when a system-partition app is a commonly used child app (social monitoring catalog,
/// browsers, or preinstalled media/video apps) and should appear in the default app list without
/// enabling "Show system apps" (#2515).
bool isCommonlyUsedChildSystemApp(String packageId) =>
    _kCommonChildSystemPackages.contains(packageId.trim().toLowerCase());

/// U33 (#868): the one picker every app choice in the parent app opens.
///
/// A full-screen multi-select list of the child's own reported apps — real icon (or a letter avatar
/// until the icon arrives), the app's name, a checkbox at the end of the row. No package id is ever
/// shown, and there is no text-field fallback: an inventory that has not arrived says so and stops.
///
/// [disabled] maps a package id to the reason its row cannot be chosen ("already blocked", an
/// essential app); the caller owns that wording. [pinnedFirst] lifts package ids to the top of their
/// group, which is how the payment-app shortcut opens with the wallet apps a phone actually has.
/// Returns the chosen apps (with their labels), or null when the parent backs out.
Future<List<InstalledApp>?> showAppPicker(
  BuildContext context, {
  required String childId,
  String? childName,
  Set<String> selected = const {},
  Map<String, String> disabled = const {},
  List<String> pinnedFirst = const [],
}) {
  return Navigator.of(context).push<List<InstalledApp>>(
    MaterialPageRoute<List<InstalledApp>>(
      fullscreenDialog: true,
      builder: (_) => AppPicker(
        childId: childId,
        childName: childName,
        initialSelection: selected,
        disabled: disabled,
        pinnedFirst: pinnedFirst,
      ),
    ),
  );
}

class AppPicker extends ConsumerStatefulWidget {
  final String childId;
  final String? childName;
  final Set<String> initialSelection;
  final Map<String, String> disabled;
  final List<String> pinnedFirst;

  const AppPicker({
    super.key,
    required this.childId,
    this.childName,
    this.initialSelection = const {},
    this.disabled = const {},
    this.pinnedFirst = const [],
  });

  @override
  ConsumerState<AppPicker> createState() => _AppPickerState();
}

class _AppPickerState extends ConsumerState<AppPicker> {
  final _search = TextEditingController();
  String _query = '';
  bool _showSystem = false;
  late final Set<String> _chosen = {...widget.initialSelection};

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _toggle(InstalledApp app) {
    setState(() {
      if (!_chosen.remove(app.packageId)) _chosen.add(app.packageId);
    });
  }

  /// The chosen ids resolved to the apps the devices reported, in the list's order. An id that no
  /// device reports (a rule saved before this picker existed) comes back with an **empty** label, not
  /// the id.
  ///
  /// Kimi's #872 review: the old line was `InstalledApp(packageId: id, label: id)`, which handed the
  /// package id to every caller as if it were a name — and one caller persists the label as the rule's
  /// `appName`. An empty label is the honest value: this widget does not know the name, `_firstLetter`
  /// already draws `?` for it, and every screen renders the Bureaus' line (`appNoLongerInstalled` /
  /// `appNamePending`) instead of the id. A distinct "Unknown app" key would work too, but it is new
  /// user-facing Arabic for a state the issued lines already cover.
  List<InstalledApp> _result(List<DeviceApps> groups) {
    final byId = <String, InstalledApp>{};
    for (final group in groups) {
      for (final app in group.report.apps) {
        byId.putIfAbsent(app.packageId, () => app);
      }
    }
    return [
      for (final id in _chosen)
        byId[id] ?? InstalledApp(packageId: id, label: ''),
    ];
  }

  List<InstalledApp> _visible(List<InstalledApp> apps) {
    final query = _query.trim().toLowerCase();
    final pinned = {for (final id in widget.pinnedFirst) id};
    // #953: the preinstalled chip filters *browsing*, not *searching*. Both used to pass through the same gate,
    // so a parent who typed "youtube" — an app that is preinstalled on essentially every Android image — got the
    // no-match line and no hint that a switch they were never told about was hiding it.
    final shown = [
      for (final app in apps)
        if ((query.isEmpty || app.label.toLowerCase().contains(query)) &&
            (query.isNotEmpty ||
                _showSystem ||
                !app.isSystem ||
                isCommonlyUsedChildSystemApp(app.packageId)))
          app,
    ];
    shown.sort((a, b) {
      final aPinned = pinned.contains(a.packageId);
      final bPinned = pinned.contains(b.packageId);
      if (aPinned != bPinned) return aPinned ? -1 : 1;
      return a.label.toLowerCase().compareTo(b.label.toLowerCase());
    });
    return shown;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final groups = ref.watch(installedAppsByDeviceProvider(widget.childId));
    return Scaffold(
      key: const ValueKey('appPicker'),
      appBar: fittingAppBar(
        context,
        title: l10n.installedAppsTitle,
        subtitle: widget.childName == null || widget.childName!.trim().isEmpty ? null : widget.childName!.trim(),
      ),
      body: groups.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(AppSpace.xl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(l10n.installedAppsLoadFailed, textAlign: TextAlign.center),
                const SizedBox(height: AppSpace.sm),
                TextButton(
                  onPressed: () {
                    // The provider awaits familyProvider; invalidate both or the retry re-awaits
                    // the same cached family error.
                    ref.invalidate(familyProvider);
                    ref.invalidate(installedAppsByDeviceProvider(widget.childId));
                  },
                  child: Text(l10n.retry),
                ),
              ],
            ),
          ),
        ),
        data: (data) => Column(
          children: [
            if (!isLargeText(context)) _searchAndFilter(),
            Expanded(child: _body(data)),
            _ConfirmBar(
              // The count waits for the Arabic Bureau's plural line ("Add {n} apps"); until then the
              // bar is disabled at zero and an empty list cannot be confirmed.
              onConfirm: _chosen.isEmpty ? null : () => Navigator.of(context).pop(_result(data)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _searchAndFilter() {
    final l10n = context.l10n;
    void show(bool v) => setState(() => _showSystem = v);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.sm, AppSpace.lg, AppSpace.xs),
          child: FittingLabel(
            label: l10n.searchApps,
            iconsInField: 1,
            builder: (context, label) => TextField(
              key: const ValueKey('appPickerSearch'),
              controller: _search,
              decoration: InputDecoration(
                labelText: label,
                prefixIcon: const Icon(Icons.search),
                border: const OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
        ),
        LayoutBuilder(builder: (context, constraints) {
          // What a chip needs beside its words: the margins around it, its own padding and its check mark.
          final room = constraints.maxWidth - 2 * AppSpace.lg - 2 * AppSpace.lg - AppSpace.xl;
          // A chip keeps its words on one line and cuts the rest, so a longer name gets a row with a switch: the check boxes below choose apps.
          if (!fitsOnOneLine(context, l10n.showSystemApps, Theme.of(context).textTheme.labelLarge, room)) {
            return SwitchListTile(
              contentPadding: const EdgeInsetsDirectional.only(start: AppSpace.lg, end: AppSpace.sm),
              key: const ValueKey('appPickerSystemFilter'),
              title: Text(l10n.showSystemApps),
              value: _showSystem,
              onChanged: show,
            );
          }
          return Align(
            alignment: AlignmentDirectional.centerStart,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg),
              child: FilterChip(
                key: const ValueKey('appPickerSystemFilter'),
                label: Text(l10n.showSystemApps),
                selected: _showSystem,
                onSelected: show,
              ),
            ),
          );
        }),
      ],
    );
  }

  /// The apps. At large text the search field scrolls away with them: above a keyboard on a small phone it
  /// would leave no room for the list. The field stays the same one whatever the list shows, so it keeps its
  /// keyboard while a parent types.
  Widget _list({required Key key, required EdgeInsets padding, required List<Widget> children}) {
    if (!isLargeText(context)) return ListView(key: key, padding: padding, children: children);
    return ListTileTheme.merge(
      horizontalTitleGap: AppSpace.sm,
      contentPadding: const EdgeInsetsDirectional.only(start: AppSpace.lg),
      child: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(child: _searchAndFilter()),
          SliverPadding(key: key, padding: padding, sliver: SliverList.list(children: children)),
        ],
      ),
    );
  }

  Widget _body(List<DeviceApps> groups) {
    final l10n = context.l10n;
    // #872 condition 4 (UI/UX Bureau): a device that reports nothing keeps its group header with the
    // "no apps reported yet" line under it, so a second phone never disappears from the list. Only a
    // device with apps that the search filtered out is skipped — that is the search working, not a gap.
    // A single device that has never reported keeps the original empty state (title + "appears after
    // the next check-in"): there is no second phone to lose, and that is the sentence a parent needs.
    // Condition 4 is about the multi-device list, where skipping an empty group made a phone vanish.
    if (groups.isEmpty || (groups.length == 1 && groups.single.report.apps.isEmpty)) {
      return _list(
        key: const ValueKey('appPickerEmpty'),
        padding: const EdgeInsets.all(AppSpace.lg),
        children: groups.isNotEmpty && groups.single.appInfoOff
            ? const [AppInfoOffNotice()]
            : [
                Text(l10n.installedAppsEmpty, style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: AppSpace.xs),
                Text(l10n.installedAppsEmptyHint, style: Theme.of(context).textTheme.bodySmall),
              ],
      );
    }
    final multiDevice = groups.length > 1;
    final rows = <Widget>[];
    for (final group in groups) {
      final visible = _visible(group.report.apps);
      if (visible.isEmpty && group.report.apps.isNotEmpty) continue;
      // With one device the list needs no header; with several, each device's apps are grouped under
      // the device that reported them, and the same app ticked in one group is ticked in the other.
      if (multiDevice) {
        rows.add(Padding(
          key: ValueKey('appPickerGroup-${group.deviceId}'),
          padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.md, AppSpace.lg, AppSpace.xs),
          child: Text(group.label, style: Theme.of(context).textTheme.titleSmall),
        ));
      }
      if (group.appInfoOff) {
        rows.add(Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg),
          child: AppInfoOffNotice(olderListShown: group.report.apps.isNotEmpty),
        ));
        if (group.report.apps.isEmpty) continue;
      }
      // #872 condition 3 (UI/UX Bureau): the truncation notice belongs above the apps it describes, per
      // device, so a list cut short is not read as a definitive "this app is not installed".
      if (group.report.truncated) {
        rows.add(Padding(
          key: ValueKey('appPickerTruncated-${group.deviceId}'),
          padding: const EdgeInsets.fromLTRB(AppSpace.lg, 0, AppSpace.lg, AppSpace.xs),
          child: Text(
            l10n.installedAppsTruncated(group.report.apps.length),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ));
      }
      if (group.report.apps.isEmpty) {
        rows.add(Padding(
          key: ValueKey('appPickerGroupEmpty-${group.deviceId}'),
          padding: const EdgeInsets.fromLTRB(AppSpace.lg, 0, AppSpace.lg, AppSpace.sm),
          child: Text(l10n.installedAppsEmpty, style: Theme.of(context).textTheme.bodySmall),
        ));
      } else {
        rows.addAll([for (final app in visible) _row(app)]);
      }
    }
    if (rows.isEmpty) {
      return _list(
        key: const ValueKey('appPickerNoMatch'),
        padding: const EdgeInsets.all(AppSpace.lg),
        children: [Text(l10n.installedAppsNoMatch)],
      );
    }
    return _list(
      key: const ValueKey('appPickerList'),
      padding: const EdgeInsets.only(bottom: AppSpace.sm),
      children: rows,
    );
  }

  Widget _row(InstalledApp app) {
    final l10n = context.l10n;
    // Issue #199 item 5: a package the phone reported as essential is "Always allowed (needed for
    // calls and safety)" and cannot take a rule — a rule on the dialer would silently do nothing.
    final essential = app.essential == true;
    final reason = widget.disabled[app.packageId];
    final locked = essential || reason != null;
    final checked = _chosen.contains(app.packageId);
    // One stop for a screen reader: the app's name together with its check box.
    return MergeSemantics(
      child: ListTile(
        key: ValueKey('appPickerRow-${app.packageId}'),
        enabled: !locked,
        // It is a check box, not also a button.
        internalAddSemanticForOnTap: false,
        leading: AppIconBadge(app: app, size: 40),
        title: Text(app.label, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: essential
            ? Text(l10n.essentialAppRow)
            : reason != null
                ? Text(reason)
                : null,
        trailing: Checkbox(
          key: ValueKey('appPickerCheck-${app.packageId}'),
          value: checked,
          onChanged: locked ? null : (_) => _toggle(app),
        ),
        onTap: locked ? null : () => _toggle(app),
      ),
    );
  }
}

class _ConfirmBar extends StatelessWidget {
  final VoidCallback? onConfirm;

  const _ConfirmBar({this.onConfirm});

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.lg),
        // #862 UI/UX addendum applies here too: 52 is a floor, so the confirm button grows with its
        // label at the largest text instead of cutting it.
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton(
              key: const ValueKey('appPickerConfirm'),
              onPressed: onConfirm,
              // #872 condition 5 (UI/UX Bureau): "Add app" is a lie once several are ticked, and the
              // plural line ("Add {n} apps") is the Language Bureaus' to issue. Until it arrives, the
              // existing "Save" is the honest label.
              child: Text(context.l10n.save, textAlign: TextAlign.center),
            ),
          ),
        ),
      ),
    );
  }
}

/// The avatar letter: the first code point of the name, uppercased, or `?` for an empty name. A rune
/// keeps a surrogate pair (an emoji or a non-BMP letter) whole where `substring(0, 1)` would split it.
String _firstLetter(String label) {
  final trimmed = label.trim();
  if (trimmed.isEmpty) return '?';
  return String.fromCharCode(trimmed.runes.first).toUpperCase();
}

final _iconCache = <String, Uint8List?>{};

/// The bytes of a `data:` icon URI, decoded once and kept (a 72 px icon is a few KB; at most a few
/// hundred apps). A malformed URI gives null and the row keeps its letter avatar.
Uint8List? _iconBytes(String uri) => _iconCache.putIfAbsent(uri, () {
      try {
        return UriData.parse(uri).contentAsBytes();
      } catch (_) {
        return null;
      }
    });

/// The app's real icon when one has arrived, otherwise a letter avatar in the brand tint (U33: never a
/// blank square). The letter is the first character of the name, which reads the same in every script.
class AppIconBadge extends StatelessWidget {
  final InstalledApp app;
  final double size;

  const AppIconBadge({super.key, required this.app, this.size = 40});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // #929 (Arabic Language Bureau): `?` is the Latin question mark. In an Arabic screen the badge
    // draws the mirrored Arabic one (U+061F), so the only glyph on the badge belongs to the script the
    // parent is reading. Nothing changes in English.
    // An older version of the app X still calls itself "Twitter" on the phone.
    final missing = socialAppKeyForPackage(app.packageId) == 'twitter' ? 'X' : _firstLetter(app.label);
    final letter = missing == '?' && Directionality.of(context) == TextDirection.rtl ? '؟' : missing;
    final avatar = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: scheme.primaryContainer,
        borderRadius: BorderRadius.circular(AppRadius.sm),
      ),
      // A picture of the name that stands beside it, so a screen reader skips the letter.
      child: ExcludeSemantics(
        child: Text(
          letter,
          // The badge keeps its size at large text, so the letter does too; larger, it was cut.
          textScaler: TextScaler.noScaling,
          style: TextStyle(
            color: scheme.onPrimaryContainer,
            fontWeight: FontWeight.w600,
            fontSize: size * 0.45,
          ),
        ),
      ),
    );
    final url = app.iconUrl;
    if (url == null) return avatar;
    // Karim 23 Nov: the server hands the phone's launcher icon back as a `data:` URI (PNG or WebP),
    // which Image.network cannot load. Decode it once per URI and draw it from memory.
    if (url.startsWith('data:')) {
      final bytes = _iconBytes(url);
      if (bytes == null) return avatar;
      return ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: Image.memory(
          bytes,
          width: size,
          height: size,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => avatar,
        ),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.sm),
      child: Image.network(
        url,
        width: size,
        height: size,
        fit: BoxFit.cover,
        // An icon that fails to load (offline, a stale URL) falls back to the avatar rather than
        // leaving a broken image in the row.
        errorBuilder: (_, __, ___) => avatar,
        loadingBuilder: (context, child, progress) =>
            progress == null ? child : avatar,
      ),
    );
  }
}
