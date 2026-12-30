import 'dart:ui' show Locale;

import '../../l10n/app_localizations.dart';

/// Feature #16 & #1148: conversation-coach content DB (Qustodio-style guidance
/// that helps parents talk to their child after AI/social alerts).
///
/// All 12 coaching cards are localized through Flutter ARB catalogs across all
/// 7 shipped parent languages (`en`, `ar`, `tr`, `ur`, `id`, `ms`, `fr`).

enum CoachCardId {
  selfHarm,
  grooming,
  cyberbullying,
  cyberbullyingOutbound,
  cyberbullyingUnknown,
  sexualContent,
  violence,
  hateSpeech,
  socialConcern,
  screenTime,
  gamingChat,
  defaultCard,
}

final AppLocalizations _enCoachL10n = lookupAppLocalizations(const Locale('en'));
final AppLocalizations _arCoachL10n = lookupAppLocalizations(const Locale('ar'));

/// One coaching card backed by the 7-locale [AppLocalizations] catalog.
class CoachCard {
  final CoachCardId id;

  const CoachCard({required this.id});

  String titleFor(AppLocalizations l10n) {
    return switch (id) {
      CoachCardId.selfHarm => l10n.coachSelfHarmTitle,
      CoachCardId.grooming => l10n.coachGroomingTitle,
      CoachCardId.cyberbullying => l10n.coachCyberbullyingTitle,
      CoachCardId.cyberbullyingOutbound => l10n.coachCyberbullyingOutboundTitle,
      CoachCardId.cyberbullyingUnknown => l10n.coachCyberbullyingUnknownTitle,
      CoachCardId.sexualContent => l10n.coachSexualContentTitle,
      CoachCardId.violence => l10n.coachViolenceTitle,
      CoachCardId.hateSpeech => l10n.coachHateSpeechTitle,
      CoachCardId.socialConcern => l10n.coachSocialConcernTitle,
      CoachCardId.screenTime => l10n.coachScreenTimeTitle,
      CoachCardId.gamingChat => l10n.coachGamingChatTitle,
      CoachCardId.defaultCard => l10n.coachDefaultTitle,
    };
  }

  /// Returns the localized body, keeping `{crisis}`, `{emergency}`, and
  /// `{childProtection}` tokens by default so `fillHelpNumbersFor` or invariant
  /// checks can inspect or substitute them.
  String bodyFor(
    AppLocalizations l10n, {
    String crisis = '{crisis}',
    String emergency = '{emergency}',
    String childProtection = '{childProtection}',
  }) {
    return switch (id) {
      CoachCardId.selfHarm => l10n.coachSelfHarmBody(crisis, emergency),
      CoachCardId.grooming => l10n.coachGroomingBody(childProtection, emergency),
      CoachCardId.cyberbullying => l10n.coachCyberbullyingBody,
      CoachCardId.cyberbullyingOutbound => l10n.coachCyberbullyingOutboundBody,
      CoachCardId.cyberbullyingUnknown => l10n.coachCyberbullyingUnknownBody,
      CoachCardId.sexualContent => l10n.coachSexualContentBody,
      CoachCardId.violence => l10n.coachViolenceBody,
      CoachCardId.hateSpeech => l10n.coachHateSpeechBody,
      CoachCardId.socialConcern => l10n.coachSocialConcernBody,
      CoachCardId.screenTime => l10n.coachScreenTimeBody,
      CoachCardId.gamingChat => l10n.coachGamingChatBody,
      CoachCardId.defaultCard => l10n.coachDefaultBody,
    };
  }

  /// Returns the localized bullet tips, keeping `{crisis}`, `{emergency}`, and
  /// `{childProtection}` tokens by default.
  List<String> tipsFor(
    AppLocalizations l10n, {
    String crisis = '{crisis}',
    String emergency = '{emergency}',
    String childProtection = '{childProtection}',
  }) {
    return switch (id) {
      CoachCardId.selfHarm => <String>[
          l10n.coachSelfHarmTip1,
          l10n.coachSelfHarmTip2,
          l10n.coachSelfHarmTip3,
          l10n.coachSelfHarmTip4(emergency),
          l10n.coachSelfHarmTip5,
        ],
      CoachCardId.grooming => <String>[
          l10n.coachGroomingTip1,
          l10n.coachGroomingTip2,
          l10n.coachGroomingTip3,
          l10n.coachGroomingTip4,
          l10n.coachGroomingTip5(childProtection, emergency),
        ],
      CoachCardId.cyberbullying => <String>[
          l10n.coachCyberbullyingTip1,
          l10n.coachCyberbullyingTip2,
          l10n.coachCyberbullyingTip3,
          l10n.coachCyberbullyingTip4,
          l10n.coachCyberbullyingTip5,
        ],
      CoachCardId.cyberbullyingOutbound => <String>[
          l10n.coachCyberbullyingOutboundTip1,
          l10n.coachCyberbullyingOutboundTip2,
          l10n.coachCyberbullyingOutboundTip3,
          l10n.coachCyberbullyingOutboundTip4,
          l10n.coachCyberbullyingOutboundTip5,
        ],
      CoachCardId.cyberbullyingUnknown => <String>[
          l10n.coachCyberbullyingUnknownTip1,
          l10n.coachCyberbullyingUnknownTip2,
          l10n.coachCyberbullyingUnknownTip3,
          l10n.coachCyberbullyingUnknownTip4,
          l10n.coachCyberbullyingUnknownTip5,
        ],
      CoachCardId.sexualContent => <String>[
          l10n.coachSexualContentTip1,
          l10n.coachSexualContentTip2,
          l10n.coachSexualContentTip3,
          l10n.coachSexualContentTip4,
        ],
      CoachCardId.violence => <String>[
          l10n.coachViolenceTip1,
          l10n.coachViolenceTip2,
          l10n.coachViolenceTip3,
          l10n.coachViolenceTip4,
        ],
      CoachCardId.hateSpeech => <String>[
          l10n.coachHateSpeechTip1,
          l10n.coachHateSpeechTip2,
          l10n.coachHateSpeechTip3,
          l10n.coachHateSpeechTip4,
        ],
      CoachCardId.socialConcern => <String>[
          l10n.coachSocialConcernTip1,
          l10n.coachSocialConcernTip2,
          l10n.coachSocialConcernTip3,
          l10n.coachSocialConcernTip4,
        ],
      CoachCardId.screenTime => <String>[
          l10n.coachScreenTimeTip1,
          l10n.coachScreenTimeTip2,
          l10n.coachScreenTimeTip3,
          l10n.coachScreenTimeTip4,
          l10n.coachScreenTimeTip5,
        ],
      CoachCardId.gamingChat => <String>[
          l10n.coachGamingChatTip1,
          l10n.coachGamingChatTip2,
          l10n.coachGamingChatTip3,
          l10n.coachGamingChatTip4,
        ],
      CoachCardId.defaultCard => <String>[
          l10n.coachDefaultTip1,
          l10n.coachDefaultTip2,
          l10n.coachDefaultTip3,
          l10n.coachDefaultTip4,
        ],
    };
  }

  /// Backwards-compatible EN/AR accessors reading directly from ARB.
  String get title => titleFor(_enCoachL10n);
  String get titleAr => titleFor(_arCoachL10n);
  String get body => bodyFor(_enCoachL10n);
  String get bodyAr => bodyFor(_arCoachL10n);
  List<String> get tips => tipsFor(_enCoachL10n);
  List<String> get tipsAr => tipsFor(_arCoachL10n);
}

/// Crisis-first: every sign is taken seriously, ask directly, and the help
/// numbers come from the family's country (`local_help_numbers.dart`), never
/// from a placeholder the app prints (#723).
const _selfHarm = CoachCard(id: CoachCardId.selfHarm);

const _grooming = CoachCard(id: CoachCardId.grooming);

const _cyberbullying = CoachCard(id: CoachCardId.cyberbullying);

/// #1735 (Parent part of #1708): the flagged line was written by the child.
const _cyberbullyingOutbound = CoachCard(id: CoachCardId.cyberbullyingOutbound);

/// #1735: OSRA does not know who wrote the flagged line, so the card assumes neither side.
const _cyberbullyingUnknown = CoachCard(id: CoachCardId.cyberbullyingUnknown);

const _sexualContent = CoachCard(id: CoachCardId.sexualContent);

const _violence = CoachCard(id: CoachCardId.violence);

const _hateSpeech = CoachCard(id: CoachCardId.hateSpeech);

/// Generic social-concern card, used when no specific concernType matched.
const _socialConcern = CoachCard(id: CoachCardId.socialConcern);

/// Collaboration framing: limits protect sleep/school/family time, agreed
/// together — never "punishment for too much screen time".
const _screenTime = CoachCard(id: CoachCardId.screenTime);

const _gamingChat = CoachCard(id: CoachCardId.gamingChat);

const _default = CoachCard(id: CoachCardId.defaultCard);

/// Alert categories with dedicated cards. `screen_time` is the existing
/// category; `screen_time_exceeded` is the world-class variant — both map to
/// the same collaboration card.
const _categoryCards = <String, CoachCard>{
  'self_harm': _selfHarm,
  'grooming': _grooming,
  'cyberbullying': _cyberbullying,
  'sexual_content': _sexualContent,
  'violence': _violence,
  'hate_speech': _hateSpeech,
  'social_concern': _socialConcern,
  'screen_time': _screenTime,
  'screen_time_exceeded': _screenTime,
  'gaming_chat': _gamingChat,
};

/// Concern-type vocabulary from the AI engine (#2) mapped onto the same cards;
/// unknown types (e.g. late_night) fall through to the generic social card.
const _concernCards = <String, CoachCard>{
  'self_harm': _selfHarm,
  'grooming': _grooming,
  'grooming_risk': _grooming,
  'cyberbullying': _cyberbullying,
  'sexual_content': _sexualContent,
  'explicit_content': _sexualContent,
  'violence': _violence,
  'hate_speech': _hateSpeech,
};

/// The cards a chat alert can resolve to, most serious topic first. One alert can group messages about
/// several topics, and a later topic is only added behind the earlier ones, so the order of the list
/// on the alert says nothing about which one matters most.
const _concernCardsBySeriousness = <CoachCard>[
  _selfHarm,
  _grooming,
  _sexualContent,
  _violence,
  _cyberbullying,
  _hateSpeech,
];

/// The topics that take over the game chat card. For the others (violence, bullying, hate) the game chat
/// text fits ordinary game talk better.
const _overridesGamingChat = <CoachCard>{_selfHarm, _grooming, _sexualContent};

/// Every card, once, for the invariant rows (#727 review, Hydrogen's item 1): a card that tells a parent to call a
/// crisis or child-protection line must also say what to do in immediate danger. A test checks this list against the
/// source, so a card added without being added here is caught rather than silently unchecked.
const List<CoachCard> allCoachCards = <CoachCard>[
  _selfHarm,
  _grooming,
  _cyberbullying,
  _cyberbullyingOutbound,
  _cyberbullyingUnknown,
  _sexualContent,
  _violence,
  _hateSpeech,
  _socialConcern,
  _screenTime,
  _gamingChat,
  _default,
];

/// Returns the coaching card for [category]; `social_concern` alerts resolve
/// through [concernTypes] first, taking the most serious topic wherever it stands in the list. A
/// `gaming_chat` alert does so only for self-harm, grooming and sexual content. Anything unknown gets
/// the generic card.
///
/// #1735: on a chat alert (`social_concern`) the cyberbullying card follows who wrote the flagged
/// line. [flaggedDirection] is `inbound` (the child received it: the existing card), `outbound`
/// (the child wrote it) or anything else, including `null` (not known: the neutral card). Every
/// other card is the same for all three, and an alert with no chat message (any other category)
/// keeps the card it had: the neutral card speaks of "your child's chat", which would not be true.
CoachCard coachCardFor(String category,
    [List<String> concernTypes = const [], String? flaggedDirection]) {
  final card = _baseCardFor(category, concernTypes);
  return category.trim().toLowerCase() == 'social_concern'
      ? _forDirection(card, flaggedDirection)
      : card;
}

CoachCard? _mostSerious(List<String> concernTypes) {
  final cards = {
    for (final t in concernTypes) _concernCards[t.trim().toLowerCase()],
  };
  return _concernCardsBySeriousness.where(cards.contains).firstOrNull;
}

CoachCard _baseCardFor(String category, List<String> concernTypes) {
  final cat = category.trim().toLowerCase();
  if (cat == 'social_concern') {
    return _mostSerious(concernTypes) ?? _socialConcern;
  }
  if (cat == 'gaming_chat') {
    final card = _mostSerious(concernTypes);
    return _overridesGamingChat.contains(card) ? card! : _gamingChat;
  }
  return _categoryCards[cat] ?? _default;
}

CoachCard _forDirection(CoachCard card, String? flaggedDirection) {
  if (!identical(card, _cyberbullying)) return card;
  return switch (flaggedDirection) {
    'inbound' => _cyberbullying,
    'outbound' => _cyberbullyingOutbound,
    _ => _cyberbullyingUnknown,
  };
}

/// #1575: coaching cards that stay even when the sender is a confirmed service/operator
/// (self-harm, grooming, and sexual content keep their alert and advice; only the block button goes).
const Set<CoachCardId> _serviceKeptCoachCards = <CoachCardId>{
  CoachCardId.selfHarm,
  CoachCardId.grooming,
  CoachCardId.sexualContent,
};

/// Returns the coaching card for a social/alert screen, returning `null` for a confirmed
/// service/operator sender (`senderIsService == true`) only when the server would also allow
/// muting (`mayMute`: not `critical` severity and none of self-harm, grooming, or sexual content;
/// #1575 Claude 8021309838). When `senderIsService` is `false` or `null`, behaves identically to
/// [coachCardFor].
CoachCard? coachCardForSender(
  String category, {
  List<String> concernTypes = const [],
  String? flaggedDirection,
  bool? senderIsService,
  String? severity,
}) {
  final card = coachCardFor(category, concernTypes, flaggedDirection);
  final isCritical = severity?.trim().toLowerCase() == 'critical';
  if (senderIsService == true && !isCritical && !_serviceKeptCoachCards.contains(card.id)) {
    return null;
  }
  return card;
}

/// The card an **alert** shows, or `null` when the alert gets none (UI/UX Bureau, #1297): coaching
/// belongs on a real concern, so only a category with a dedicated card has one. A blocked site or app,
/// an app request, tamper, data cleared, ring and anything unknown show no card, and the generic
/// "A calm first conversation" card never appears on an alert. `social_concern` still resolves
/// through [concernTypes], and the cyberbullying card follows [flaggedDirection] (#1735).
/// For a confirmed service/operator sender (`senderIsService == true`, #1575), coaching stays for
/// critical alerts and for self-harm, grooming, and sexual content, and is hidden otherwise.
CoachCard? coachCardForAlert(String category,
    [List<String> concernTypes = const [],
    String? flaggedDirection,
    bool? senderIsService,
    String? severity]) {
  final cat = category.trim().toLowerCase();
  if (!_categoryCards.containsKey(cat)) return null;
  return coachCardForSender(
    cat,
    concernTypes: concernTypes,
    flaggedDirection: flaggedDirection,
    senderIsService: senderIsService,
    severity: severity,
  );
}
