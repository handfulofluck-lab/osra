import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/models.dart';
import 'auth_provider.dart';
import 'social_vote_provider.dart';

/// Parses an `{items, meta}` envelope (or a bare list) into model instances.
List<T> _itemsOf<T>(dynamic data, T Function(Map<String, dynamic>) fromJson) {
  final raw = data is Map ? data['items'] : data;
  if (raw is! List) return const [];
  return [
    for (final e in raw)
      if (e is Map) fromJson(Map<String, dynamic>.from(e))
  ];
}

/// Decrypted social-concern vault for one child
/// (`GET /v1/social/events?childId&limit=`, features #2/#24).
final socialEventsProvider =
    FutureProvider.family<List<SocialConcernEvent>, String>(
        (ref, childId) => _fetchSocialEvents(ref, childId));

/// The alert's exact preview, under the same child and Social read permissions.
final socialConcernProvider = FutureProvider.autoDispose
    .family<List<SocialConcernEvent>, ({String childId, String eventId})>(
        (ref, target) =>
            _fetchSocialEvents(ref, target.childId, eventId: target.eventId));

Future<List<SocialConcernEvent>> _fetchSocialEvents(Ref ref, String childId,
    {String? eventId}) async {
  final api = ref.watch(apiClientProvider);
  final cancelToken = CancelToken();
  ref.onDispose(cancelToken.cancel);
  final startedRevisions =
      ref.read(socialVoteRevisionRegistryProvider).snapshot();
  final res = await api.raw
      .get('/v1/social/events', cancelToken: cancelToken, queryParameters: {
    'childId': childId,
    'limit': eventId == null ? 50 : 1,
    if (eventId != null) 'eventId': eventId,
  });
  if (cancelToken.isCancelled) return const [];
  final events = _itemsOf(res.data, SocialConcernEvent.fromJson)
      .where((event) => eventId == null || event.id == eventId)
      .toList();
  for (final event in events) {
    ref
        .read(socialVoteProvider(event.id).notifier)
        .syncFromEvent(event, startedRevisions[event.id] ?? 0);
  }
  return events;
}

/// Merged call, SMS and lock-period timeline for one child, newest first (features #6, #830):
/// fetched within the selected Insights window and sorted by `ts`.
final activityProvider =
    FutureProvider.autoDispose.family<List<ActivityEvent>,
        ({String childId, int? days})>((ref, query) async {
  final api = ref.watch(apiClientProvider);
  final cancelToken = CancelToken();
  ref.onDispose(cancelToken.cancel);
  final days = query.days;
  final parameters = {
    'childId': query.childId,
    'limit': 100,
    if (days != null)
      'from': DateTime.now().toUtc().subtract(Duration(days: days)).toIso8601String(),
  };
  final results = await Future.wait([
    // #830: retain one row per lock period with its attempt count.
    for (final type in ['call', 'sms', 'lock_period'])
      api.raw.get(
        '/v1/reports/activity',
        cancelToken: cancelToken,
        queryParameters: {...parameters, 'type': type},
      ),
  ]);
  final items = [
    for (final response in results)
      ..._itemsOf(response.data, ActivityEvent.fromJson),
  ];
  final epoch = DateTime.fromMillisecondsSinceEpoch(0);
  items.sort((a, b) => (b.ts ?? epoch).compareTo(a.ts ?? epoch));
  return items;
});
