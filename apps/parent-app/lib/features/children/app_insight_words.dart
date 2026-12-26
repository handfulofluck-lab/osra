import '../../l10n/app_localizations.dart';

/// The words for a risk code of `GET /v1/insights/apps`; null for a code from a newer server, which shows
/// nothing.
String? insightRiskText(AppLocalizations l10n, String code) => switch (code) {
      'chat' => l10n.insightRiskChat,
      'stranger_messages' => l10n.insightRiskStrangerMessages,
      'group_chats' => l10n.insightRiskGroupChats,
      'public_chat' => l10n.insightRiskPublicChat,
      'voice_chat' => l10n.insightRiskVoiceChat,
      'disappearing_messages' => l10n.insightRiskDisappearingMessages,
      'location_sharing' => l10n.insightRiskLocationSharing,
      'user_content' => l10n.insightRiskUserContent,
      'comments' => l10n.insightRiskComments,
      'endless_videos' => l10n.insightRiskEndlessVideos,
      'adult_content' => l10n.insightRiskAdultContent,
      'open_servers' => l10n.insightRiskOpenServers,
      'in_app_purchases' => l10n.insightRiskInAppPurchases,
      'random_items' => l10n.insightRiskRandomItems,
      'open_web' => l10n.insightRiskOpenWeb,
      'explicit_lyrics' => l10n.insightRiskExplicitLyrics,
      'mature_titles' => l10n.insightRiskMatureTitles,
      _ => null,
    };

/// The words for a general alternative; null for a code this app doesn't know.
String? insightAlternativeText(AppLocalizations l10n, String code) =>
    switch (code) {
      'parent_managed_account' => l10n.insightAlternativeParentManagedAccount,
      'parental_supervision' => l10n.insightAlternativeParentalSupervision,
      'invite_only_realm' => l10n.insightAlternativeInviteOnlyRealm,
      'osra_web_filter' => l10n.insightAlternativeOsraWebFilter,
      'single_player_games' => l10n.insightAlternativeSinglePlayerGames,
      'kids_profile' => l10n.insightAlternativeKidsProfile,
      _ => null,
    };
