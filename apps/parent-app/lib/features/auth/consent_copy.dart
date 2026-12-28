import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/auth_provider.dart';
import '../../providers/server_provider.dart';

/// F1 (#1305): the separate AI-training opt-in is compiled in only when the server is serving it
/// (`CONSENT_AI_IMPROVEMENT_VISIBLE`), same pattern as `OSRA_UX_FINAL`. Production leaves it off until the
/// lawyer approves asking at sign-up.
const bool kAiImprovementConsentVisible = bool.fromEnvironment(
  'CONSENT_AI_IMPROVEMENT_VISIBLE',
  defaultValue: false,
);

/// F1 (#1305): the AI-training box appears only when the build carries the flag **and** the server serves
/// the purpose. Pure so the pair can be a row: a mutant that ORs the two renders a box on a build the lawyer
/// has not approved, or an empty row on a server that does not serve it.
bool shouldShowAiImprovement({required bool compiled, required bool served}) => compiled && served;

/// ADR-0043 D3/D4, the one required choice. Counsel's 16 Nov advice left this as the whole form:
/// Terms + Privacy, required, with the other two purposes removed or parked.
class ConsentPurpose {
  const ConsentPurpose({
    required this.key,
    required this.required,
    required this.text,
    required this.textHash,
    required this.termsUrl,
    required this.privacyUrl,
    required this.termsLabel,
    required this.privacyLabel,
  });

  final String key;
  final bool required;
  final String text;
  final String textHash;
  final String termsUrl;
  final String privacyUrl;
  final String termsLabel;
  final String privacyLabel;

  factory ConsentPurpose.fromJson(Map<String, dynamic> json) {
    final links = (json['links'] as Map?) ?? const {};
    final text = '${json['text'] ?? ''}';
    return ConsentPurpose(
      key: '${json['key'] ?? ''}',
      required: json['required'] == true,
      text: text,
      textHash: '${json['textHash'] ?? ''}',
      termsUrl: '${links['terms'] ?? ''}',
      privacyUrl: '${links['privacy'] ?? ''}',
      termsLabel: _linkLabel(text, 'terms'),
      privacyLabel: _linkLabel(text, 'privacy'),
    );
  }

  /// The service sends the sentence with its links in markdown (`[label](url)`). The screen renders the
  /// row's own sentence and puts the two links as separate buttons under it, so a tap meant for a link can
  /// never tick the box — the wording itself is never rewritten here.
  static String _linkLabel(String text, String key) {
    for (final match in RegExp(r'\[([^\]]+)\]\(([^)]+)\)').allMatches(text)) {
      final url = match.group(2) ?? '';
      if (url.endsWith('/$key') || url.contains('/$key?')) return match.group(1) ?? '';
    }
    return '';
  }

  /// The sentence without the markdown, for the checkbox label. The link words stay in it as words; the
  /// buttons below carry the tap.
  String get plainText => text.replaceAllMapped(
        RegExp(r'\[([^\]]+)\]\([^)]+\)'),
        (match) => match.group(1) ?? '',
      );
}

/// One document the Approval 1 screen links to: `{label, href, version, sha256}` (#1371).
///
/// [label] is the server's own label for the document. It is the primary source; the notice markdown is
/// only a fallback, because the approved notice may carry no markdown at all (Codex on #1390).
class Approval1Document {
  const Approval1Document({
    required this.label,
    required this.href,
    required this.version,
    required this.sha256,
  });

  final String label;
  final String href;
  final String version;
  final String sha256;

  factory Approval1Document.fromJson(Map<String, dynamic> json) => Approval1Document(
        label: '${json['label'] ?? ''}',
        href: '${json['href'] ?? ''}',
        version: '${json['version'] ?? ''}',
        sha256: '${json['sha256'] ?? ''}',
      );
}

/// The approved Approval 1 pack, served top-level as `approval1` (#1371). The app renders these strings
/// verbatim and carries none of them.
///
/// Absent block → the legacy consent row. Present but incomplete → [ConsentCopy.approval1Invalid], which
/// the screen renders as an error; it must never fall back to the legacy submit path (Codex on #1390).
class Approval1Copy {
  const Approval1Copy({
    required this.textVersion,
    required this.locale,
    required this.textHash,
    required this.title,
    required this.notice,
    required this.checkboxLabel,
    required this.acceptLabel,
    required this.documents,
    this.billingAddendum,
  });

  /// The documents the acceptance legally depends on. A pack missing one of them is not renderable.
  static const requiredDocumentKeys = ['terms', 'privacy', 'coreDataFlow'];

  final String textVersion;
  final String locale;
  final String textHash;
  final String title;
  final String notice;
  final String checkboxLabel;
  final String acceptLabel;
  final Map<String, Approval1Document> documents;
  final String? billingAddendum;

  factory Approval1Copy.fromJson(Map<String, dynamic> json) {
    final documents = <String, Approval1Document>{};
    final rawDocuments = json['documents'];
    if (rawDocuments is Map) {
      for (final entry in rawDocuments.entries) {
        final value = entry.value;
        if (entry.key is String && value is Map) {
          documents[entry.key as String] = Approval1Document.fromJson(
            Map<String, dynamic>.from(value),
          );
        }
      }
    }
    final addendum = json['billingAddendum'];
    return Approval1Copy(
      textVersion: '${json['textVersion'] ?? ''}',
      locale: '${json['locale'] ?? ''}',
      textHash: '${json['textHash'] ?? ''}',
      title: '${json['title'] ?? ''}',
      notice: '${json['notice'] ?? ''}',
      checkboxLabel: '${json['checkboxLabel'] ?? ''}',
      acceptLabel: '${json['acceptLabel'] ?? ''}',
      documents: documents,
      billingAddendum: addendum is String && addendum.trim().isNotEmpty ? addendum : null,
    );
  }

  /// Every string, the text hash and every field of each required document are present. A pack missing
  /// any of them cannot be accepted: the app would otherwise record a version it cannot evidence
  /// (Codex on #1390).
  bool get isComplete =>
      textVersion.trim().isNotEmpty &&
      locale.trim().isNotEmpty &&
      textHash.trim().isNotEmpty &&
      title.trim().isNotEmpty &&
      notice.trim().isNotEmpty &&
      checkboxLabel.trim().isNotEmpty &&
      acceptLabel.trim().isNotEmpty &&
      requiredDocumentKeys.every((key) {
        final document = documents[key];
        return document != null &&
            document.label.trim().isNotEmpty &&
            document.href.trim().isNotEmpty &&
            document.version.trim().isNotEmpty &&
            document.sha256.trim().isNotEmpty;
      });

  /// The notice without markdown syntax, for the body paragraph; the words stay the server's.
  String get plainNotice => notice.replaceAllMapped(
        RegExp(r'\[([^\]]+)\]\([^)]+\)'),
        (match) => match.group(1) ?? '',
      );

  /// The label for a document key: the document's own `label` first, then the notice markdown's label for
  /// the same href. Null when the server sends neither — the screen renders no button rather than a word
  /// nobody approved.
  String? labelFor(String key) {
    final document = documents[key];
    if (document == null) return null;
    if (document.label.trim().isNotEmpty) return document.label;
    if (document.href.isEmpty) return null;
    for (final match in RegExp(r'\[([^\]]+)\]\(([^)]+)\)').allMatches(notice)) {
      if (match.group(2) == document.href) return match.group(1);
    }
    return null;
  }
}

class ConsentCopy {
  const ConsentCopy({
    required this.textVersion,
    required this.purposes,
    this.approval1,
    this.approval1Invalid = false,
    this.freeTrialDays = 0,
    this.creatorCodeOpen = false,
  });

  final String textVersion;
  final List<ConsentPurpose> purposes;

  /// Present only when the server has enabled Approval 1 for the requested locale.
  final Approval1Copy? approval1;

  /// The server sent an `approval1` block that cannot be rendered safely (missing string or required
  /// document). The screen shows a retry/error state; the legacy submit path is not used for this.
  final bool approval1Invalid;

  /// #2484: how many free days a new family gets from us. Zero while there are none.
  final int freeTrialDays;

  /// #2484: we have given out codes to YouTubers, so the form asks for one.
  final bool creatorCodeOpen;

  ConsentPurpose? get termsPrivacy => purposes.where((p) => p.key == 'terms_privacy').firstOrNull;

  factory ConsentCopy.fromJson(Map<String, dynamic> json) {
    // Present means the key is there. A present non-object (a string, a list, null) is a broken pack,
    // not an absent one: only a missing key selects the legacy flow (Codex on #1390).
    final present = json.containsKey('approval1');
    final raw = json['approval1'];
    final approval1 = raw is Map
        ? Approval1Copy.fromJson(Map<String, dynamic>.from(raw))
        : null;
    return ConsentCopy(
      textVersion: '${json['textVersion'] ?? ''}',
      approval1: approval1,
      freeTrialDays: switch (json['freeTrialDays']) { final int days when days > 0 => days, _ => 0 },
      creatorCodeOpen: json['creatorCodeOpen'] == true,
      approval1Invalid: present && (approval1 == null || !approval1.isComplete),
      purposes: [
        for (final purpose in (json['purposes'] as List? ?? const []))
          if (purpose is Map) ConsentPurpose.fromJson(Map<String, dynamic>.from(purpose)),
      ],
    );
  }
}

/// `GET /v1/consent-copy?locale=` (ADR-0043 D3). The app renders what it reads; it carries no legal text
/// of its own, and a `textVersion` it did not receive is never sent back on register.
///
/// `autoDispose`: a failed read must not be cached for the app's life — reopening the screen after the
/// server recovers has to try again. The screen's Retry invalidates this provider.
final consentCopyProvider = FutureProvider.autoDispose.family<ConsentCopy, String>((ref, locale) async {
  // A server typed on an unlocked build must be applied before the first request, or the read goes to an
  // empty base URL. Watching the notifier also rebuilds the read if the address changes.
  await ref.watch(serverUrlProvider.notifier).ensureApplied();
  ref.watch(serverUrlProvider);
  final api = ref.watch(apiClientProvider);
  final res = await api.raw.get('/v1/consent-copy', queryParameters: {'locale': locale});
  final data = res.data is Map ? Map<String, dynamic>.from(res.data as Map) : const <String, dynamic>{};
  return ConsentCopy.fromJson(data);
});
