import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/models.dart';
import 'auth_provider.dart' show apiClientProvider, authProvider;

/// #2031 "Ask for help": a message a child wrote to the parents named on the child's screen. It is never an alert:
/// guardians can't read it, it is deleted after 30 days, and no list, push or email carries its text.
class HelpRequestSummary {
  final String id;
  final String childId;
  final String childName;
  final DateTime createdAt;
  final DateTime? deleteAfter;

  const HelpRequestSummary({
    required this.id,
    required this.childId,
    required this.childName,
    required this.createdAt,
    this.deleteAfter,
  });

  /// Null for a row without an id or a time.
  static HelpRequestSummary? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final createdAt = DateTime.tryParse('${raw['createdAt']}');
    if (id is! String || id.isEmpty || createdAt == null) return null;
    return HelpRequestSummary(
      id: id,
      childId: '${raw['childId'] ?? ''}',
      childName: '${raw['childName'] ?? ''}'.trim(),
      createdAt: createdAt,
      deleteAfter: DateTime.tryParse('${raw['deleteAfter']}'),
    );
  }
}

class HelpRequestMessage {
  final HelpRequestSummary summary;
  final String message;
  const HelpRequestMessage(this.summary, this.message);
}

List<HelpRequestSummary> parseHelpRequests(Object? data) {
  final items = data is Map ? data['items'] : null;
  if (items is! List) return const [];
  return [
    for (final raw in items)
      if (HelpRequestSummary.tryParse(raw) case final item?) item,
  ];
}

/// Newest first, without the text. A guardian (403) and a server without the feature (404) have none.
final helpRequestsProvider = FutureProvider<List<HelpRequestSummary>>((ref) async {
  // Another parent on the same phone never sees the list of the one before.
  ref.watch(authProvider.select((s) => s.parent?.id));
  try {
    final res = await ref.watch(apiClientProvider).raw.get('/v1/help-requests');
    return parseHelpRequests(res.data);
  } on DioException catch (e) {
    final status = e.response?.statusCode;
    if (status == 403 || status == 404) return const [];
    rethrow;
  }
});

/// One message, read again each time it is opened and dropped when the screen closes. Null when it is gone.
final helpRequestProvider =
    FutureProvider.autoDispose.family<HelpRequestMessage?, String>((ref, id) async {
  try {
    final res = await ref.watch(apiClientProvider).raw.get('/v1/help-requests/${Uri.encodeComponent(id)}');
    final summary = HelpRequestSummary.tryParse(res.data);
    final message = res.data is Map ? (res.data as Map)['message'] : null;
    if (summary == null || message is! String) throw const FormatException('help request');
    return HelpRequestMessage(summary, message);
  } on DioException catch (e) {
    final status = e.response?.statusCode;
    if (status == 403 || status == 404) return null;
    rethrow;
  }
});

/// `shared_preferences` key for the messages opened on this phone. Ids only.
const kHelpRequestsOpenedKey = 'help_requests_opened_v1';

class HelpRequestsOpened extends StateNotifier<Set<String>> {
  HelpRequestsOpened() : super(const {}) {
    _load();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getStringList(kHelpRequestsOpenedKey) ?? const <String>[];
      if (mounted) state = {...stored, ...state};
    } catch (_) {
      // Best effort: a message shown as new again is better than one that is missed.
    }
  }

  /// [listed] are the ids the server still has; older ones are forgotten.
  Future<void> markOpened(String id, {Iterable<String> listed = const []}) async {
    if (state.contains(id)) return;
    final keep = listed.toSet();
    state = {
      for (final old in state)
        if (keep.isEmpty || keep.contains(old)) old,
      id,
    };
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(kHelpRequestsOpenedKey, state.toList());
    } catch (_) {}
  }
}

final helpRequestsOpenedProvider =
    StateNotifierProvider<HelpRequestsOpened, Set<String>>((ref) => HelpRequestsOpened());

/// A wake on the phone shows a message as one more delivery next to the alerts. The prefix keeps its notification
/// apart from an alert and sends a tap to the message (`notification_tap.dart`).
const kHelpRequestNotificationPrefix = 'help-';
const kHelpRequestCategory = 'help_request';

Alert helpRequestAsDelivery(HelpRequestSummary item) => Alert(
      id: '$kHelpRequestNotificationPrefix${item.id}',
      childId: item.childId,
      severity: 'warning',
      category: kHelpRequestCategory,
      title: '',
      body: '',
      createdAt: item.createdAt,
    );
