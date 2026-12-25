import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/auth_provider.dart';
import '../plan/family_plan.dart';

/// #1477: a US child under 13 stays closed until the family's owner has read a notice, agreed, paid in the store and
/// been emailed about it. The server decides every step and holds the text; this only shows where it stands.
enum UsConsentState {
  notStarted('not_started'),
  opened('opened'),
  waitingForPayment('waiting_for_payment'),
  waitingForNextPayment('waiting_for_next_payment'),
  confirming('confirming'),
  complete('complete');

  const UsConsentState(this.wire);
  final String wire;
}

@immutable
class UsConsentStatus {
  const UsConsentStatus({required this.available, this.state, this.nextPaymentAt});

  /// The parent can consent for this child now.
  final bool available;

  /// Null for a child this step is not for, and for a state this build does not know.
  final UsConsentState? state;
  final DateTime? nextPaymentAt;

  factory UsConsentStatus.fromJson(Object? json) {
    if (json is! Map) return const UsConsentStatus(available: false);
    return UsConsentStatus(
      available: json['available'] == true,
      state: UsConsentState.values.where((state) => state.wire == json['state']).firstOrNull,
      nextPaymentAt: DateTime.tryParse('${json['nextPaymentAt']}')?.toLocal(),
    );
  }
}

String usConsentPath(String childId) => '/v1/family/children/$childId/us-consent';

/// Not available in a build that can't sell the plan, because the payment is part of the consent.
final usConsentStatusProvider = FutureProvider.autoDispose.family<UsConsentStatus, String>((ref, childId) async {
  if (!ref.watch(planEnabledProvider)) return const UsConsentStatus(available: false);
  final res = await ref.watch(apiClientProvider).raw.get<Object?>(usConsentPath(childId));
  return UsConsentStatus.fromJson(res.data);
});

/// The legal text, in English as signed. The server sends it in blocks, so the app holds no copy that can grow old.
@immutable
class UsConsentNotice {
  const UsConsentNotice({
    required this.title,
    required this.blocks,
    required this.tick,
    required this.agree,
    required this.decline,
    required this.hash,
  });

  final String title;
  final List<NoticeBlock> blocks;
  final String tick;
  final String agree;
  final String decline;

  /// Sent back with the agreement, so the server knows which text was on the screen.
  final String hash;

  /// Throws when any part is missing or unknown: a parent must never agree to a notice shown with a gap.
  factory UsConsentNotice.fromJson(Object? json) {
    if (json is! Map || json['notice'] is! Map) throw const FormatException('us consent notice');
    final notice = json['notice'] as Map;
    String text(Object? value) =>
        value is String && value.trim().isNotEmpty ? value : throw const FormatException('us consent notice');
    List<String> texts(Object? value) => [for (final item in value as List) text(item)];
    return UsConsentNotice(
      title: text(notice['title']),
      tick: text(notice['tick']),
      agree: text(notice['agree']),
      decline: text(notice['decline']),
      hash: text(json['noticeHash']),
      blocks: [
        for (final block in notice['blocks'] as List)
          switch ((block as Map)['type']) {
            'heading' => NoticeHeading(text(block['text'])),
            'paragraph' => NoticeParagraph(text(block['text'])),
            'list' => NoticeList(texts(block['items']), ordered: block['ordered'] == true),
            'table' => NoticeTable(texts(block['columns']), [for (final row in block['rows'] as List) texts(row)]),
            _ => throw const FormatException('us consent notice'),
          },
      ],
    );
  }
}

sealed class NoticeBlock {
  const NoticeBlock();
}

class NoticeHeading extends NoticeBlock {
  const NoticeHeading(this.text);
  final String text;
}

class NoticeParagraph extends NoticeBlock {
  const NoticeParagraph(this.text);
  final String text;
}

class NoticeList extends NoticeBlock {
  const NoticeList(this.items, {required this.ordered});
  final List<String> items;
  final bool ordered;
}

class NoticeTable extends NoticeBlock {
  const NoticeTable(this.columns, this.rows);
  final List<String> columns;
  final List<List<String>> rows;
}
