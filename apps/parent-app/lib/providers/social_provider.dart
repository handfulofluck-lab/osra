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

/// Child-scoped refresh signal for the autoDispose concern detail/preview reads.
/// Incrementing the token for one child invalidates only that child's active detail
/// providers; other children's active details stay cached.
final socialConcernRefreshTokenProvider =
    StateProvider.family<int, String>((ref, childId) => 0);

/// The alert's exact preview, under the same child and Social read permissions.
final socialConcernProvider = FutureProvider.autoDispose
    .family<List<SocialConcernEvent>, ({String childId, String eventId})>(
        (ref, target) {
  ref.watch(socialConcernRefreshTokenProvider(target.childId));
  return _fetchSocialEvents(ref, target.childId, eventId: target.eventId);
});

/// #1349: authoritative grouped previews for an alert (`sourceEventIds`), under the same child
/// and Social read permissions. Falls back to single `eventId` query when only one ID is present.
final socialConcernGroupProvider = FutureProvider.autoDispose
    .family<List<SocialConcernEvent>, ({String childId, String eventIdsKey})>(
        (ref, target) {
  ref.watch(socialConcernRefreshTokenProvider(target.childId));
  final ids = target.eventIdsKey
      .split(',')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toSet()
      .toList();
  if (ids.isEmpty) return Future.value(const <SocialConcernEvent>[]);
  if (ids.length == 1) {
    return _fetchSocialEvents(ref, target.childId, eventId: ids.first);
  }
  return _fetchSocialEvents(ref, target.childId, eventIds: ids);
});

Future<List<SocialConcernEvent>> _fetchSocialEvents(Ref ref, String childId,
    {String? eventId, List<String>? eventIds}) async {
  final api = ref.watch(apiClientProvider);
  final cancelToken = CancelToken();
  ref.onDispose(cancelToken.cancel);
  final startedRevisions =
      ref.read(socialVoteRevisionRegistryProvider).snapshot();
  final requestedIds = eventIds?.where((s) => s.isNotEmpty).toList();
  final res = await api.raw
      .get('/v1/social/events', cancelToken: cancelToken, queryParameters: {
    'childId': childId,
    'limit': eventId != null
        ? 1
        : (requestedIds != null && requestedIds.isNotEmpty
            ? requestedIds.length
            : 50),
    if (eventId != null) 'eventId': eventId,
    if (eventId == null && requestedIds != null && requestedIds.isNotEmpty)
      'eventIds': requestedIds.join(','),
  });
  if (cancelToken.isCancelled) return const [];
  final allowedIds = requestedIds == null ? null : requestedIds.toSet();
  final events = _itemsOf(res.data, SocialConcernEvent.fromJson)
      .where((event) {
        if (eventId != null) return event.id == eventId;
        if (allowedIds != null) return allowedIds.contains(event.id);
        return true;
      })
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
