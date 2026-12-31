import '../../api/models.dart';

typedef SocialAppInfo = ({String appKey, String label, List<String> packageIds});

const kSocialApps = <SocialAppInfo>[
  (appKey: 'whatsapp', label: 'WhatsApp', packageIds: ['com.whatsapp', 'com.whatsapp.w4b']),
  (appKey: 'instagram', label: 'Instagram', packageIds: ['com.instagram.android']),
  (appKey: 'tiktok', label: 'TikTok', packageIds: ['com.zhiliaoapp.musically', 'com.ss.android.ugc.trill']),
  (appKey: 'snapchat', label: 'Snapchat', packageIds: ['com.snapchat.android']),
  (appKey: 'twitter', label: 'X', packageIds: ['com.twitter.android', 'com.x.android']),
  (appKey: 'discord', label: 'Discord', packageIds: ['com.discord']),
  (appKey: 'roblox', label: 'Roblox', packageIds: ['com.roblox.client']),
  (appKey: 'line', label: 'LINE', packageIds: ['jp.naver.line.android']),
  (appKey: 'youtube', label: 'YouTube', packageIds: ['com.google.android.youtube', 'com.google.android.apps.youtube.kids']),
  (appKey: 'telegram', label: 'Telegram', packageIds: ['org.telegram.messenger', 'org.telegram.plus']),
  (appKey: 'reddit', label: 'Reddit', packageIds: ['com.reddit.frontpage']),
  (appKey: 'messenger', label: 'Messenger', packageIds: ['com.facebook.orca']),
  (appKey: 'facebook', label: 'Facebook', packageIds: ['com.facebook.katana']), // #1358
  (appKey: 'facebook_lite', label: 'Facebook Lite', packageIds: ['com.facebook.lite']), // #1470
];

String? socialAppKeyForPackage(String packageId) {
  for (final app in kSocialApps) {
    if (app.packageIds.contains(packageId)) return app.appKey;
  }
  return null;
}

Map<String, InstalledApp> installedSocialAppsByKey(InstalledAppsReport report) {
  final installed = <String, InstalledApp>{};
  for (final app in report.apps) {
    final key = socialAppKeyForPackage(app.packageId);
    if (key != null) installed.putIfAbsent(key, () => app);
  }
  return installed;
}

/// #1856: dedicated parent switch for searches in other supported apps (`in_app_search`).
/// Single constant so flipping the default for new/legacy rulesets is one edit.
const kInAppSearchKey = 'in_app_search';
const kDefaultInAppSearchEnabled = false;

bool inAppSearchEnabled(Map<String, bool> monitoring) {
  return monitoring[kInAppSearchKey] ?? kDefaultInAppSearchEnabled;
}

/// #1372, OSRA Kids Full: texts are checked for signs of danger. The phone does it only for an explicit yes.
const kTextMessagesKey = 'sms';

bool socialMonitoringEnabled(Map<String, bool> monitoring, String appKey) {
  if (appKey == kTextMessagesKey) return monitoring[appKey] ?? false;
  if (appKey == kInAppSearchKey) {
    return inAppSearchEnabled(monitoring);
  }
  if (appKey == 'twitter' &&
      !monitoring.containsKey('twitter') &&
      monitoring.containsKey('x')) {
    return monitoring['x']!;
  }
  return monitoring[appKey] ?? true;
}

int? socialMonitoringSelectionVersion(RuleSet ruleSet) {
  return ruleSet.rulesVersion ??
      (ruleSet.socialMonitoringOrigin == 'seeded' ? 0 : null);
}

List<SocialAppInfo> sortedSocialApps(Iterable<SocialAppInfo> apps) {
  return apps.toList()
    ..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
}
