import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'auth_provider.dart';

/// #2400: the deletion of the whole family that waits for its day. [byMe]: it was asked for with this parent's
/// password, so this parent is the owner.
class FamilyDeletion {
  final String id;
  final DateTime deleteAt;
  final bool byMe;

  const FamilyDeletion({required this.id, required this.deleteAt, required this.byMe});
}

/// Null when nothing waits, also from a server that doesn't know the route yet. Any other failure stays an error, so
/// the notice that is already on the screen isn't taken away by a bad connection.
final familyDeletionProvider = FutureProvider.autoDispose<FamilyDeletion?>((ref) async {
  try {
    final res = await ref.watch(apiClientProvider).raw.get('/v1/family/deletion');
    final body = res.data;
    final deletion = body is Map ? body['deletion'] : null;
    if (deletion is! Map) return null;
    return FamilyDeletion(
      id: '${deletion['id']}',
      deleteAt: DateTime.parse('${deletion['deleteAt']}'),
      byMe: deletion['byMe'] == true,
    );
  } on DioException catch (e) {
    if (e.response?.statusCode == 404) return null;
    rethrow;
  }
});
