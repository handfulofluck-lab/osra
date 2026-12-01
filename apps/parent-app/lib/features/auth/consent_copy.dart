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

/// One document the Approval 1 screen links to: `{href, version, sha256}` (#1371, Codex's contract).
class Approval1Document {
  const Approval1Document({required this.href, required this.version, required this.sha256});

  final String href;
  final String version;
  final String sha256;

  factory Approval1Document.fromJson(Map<String, dynamic> json) => Approval1Document(
        href: '${json['href'] ?? ''}',
        version: '${json['version'] ?? ''}',
        sha256: '${json['sha256'] ?? ''}',
      );
}

/// The approved Approval 1 pack, served top-level as `approval1` (#1371). The app renders these strings
/// verbatim and carries none of them: when the block is absent the legacy consent row is used, so a
/// server that has not enabled Approval 1 never sees a half-rendered screen.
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

  final String textVersion;
  final String locale;
  final String textHash;
  final String title;
  final String notice;
  final String checkboxLabel;
  final String acceptLabel;
  final Map<String, Approval1Document> documents;
  final String? billingAddendum;

  static Approval1Copy? fromRoot(Map<String, dynamic> json) {
    final raw = json['approval1'];
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final documents = <String, Approval1Document>{};
    final rawDocuments = map['documents'];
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
    final addendum = map['billingAddendum'];
    return Approval1Copy(
      textVersion: '${map['textVersion'] ?? ''}',
      locale: '${map['locale'] ?? ''}',
      textHash: '${map['textHash'] ?? ''}',
      title: '${map['title'] ?? ''}',
      notice: '${map['notice'] ?? ''}',
      checkboxLabel: '${map['checkboxLabel'] ?? ''}',
      acceptLabel: '${map['acceptLabel'] ?? ''}',
      documents: documents,
      billingAddendum: addendum is String && addendum.trim().isNotEmpty ? addendum : null,
    );
  }

  /// The notice without markdown syntax, for the body paragraph; the words stay the server's.
  String get plainNotice => notice.replaceAllMapped(
        RegExp(r'\[([^\]]+)\]\([^)]+\)'),
        (match) => match.group(1) ?? '',
      );

  /// The label the notice itself puts on [href], or null when it names none. A document without a label
  /// renders no button rather than an invented word (K31 on #1371).
  String? labelFor(String href) {
    if (href.isEmpty) return null;
    for (final match in RegExp(r'\[([^\]]+)\]\(([^)]+)\)').allMatches(notice)) {
      if (match.group(2) == href) return match.group(1);
    }
    return null;
  }
}

class ConsentCopy {
  const ConsentCopy({required this.textVersion, required this.purposes, this.approval1});

  final String textVersion;
  final List<ConsentPurpose> purposes;

  /// Present only when the server has enabled Approval 1 for the requested locale.
  final Approval1Copy? approval1;

  ConsentPurpose? get termsPrivacy => purposes.where((p) => p.key == 'terms_privacy').firstOrNull;

  factory ConsentCopy.fromJson(Map<String, dynamic> json) => ConsentCopy(
        textVersion: '${json['textVersion'] ?? ''}',
        approval1: Approval1Copy.fromRoot(json),
        purposes: [
          for (final purpose in (json['purposes'] as List? ?? const []))
            if (purpose is Map) ConsentPurpose.fromJson(Map<String, dynamic>.from(purpose)),
        ],
      );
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
