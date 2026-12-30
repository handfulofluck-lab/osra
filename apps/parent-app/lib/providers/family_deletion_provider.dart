import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'auth_provider.dart';

/// #2400: the deletion of the whole family that waits for its day ([deleteAt]), or one that OSRA itself has ended
/// (no [deleteAt]). [byMe]: it was asked for with this parent's password, so this parent is the owner, and only the
/// owner reads the [reason].
class FamilyDeletion {
  final String id;
  final DateTime? deleteAt;
  final bool byMe;
  final String? reason;

  /// False for the other parents when one of them has cancelled the last request. A server without the word says yes.
  final bool canCancel;

  const FamilyDeletion({required this.id, required this.byMe, this.deleteAt, this.reason, this.canCancel = true});
}

const _kDismissedKey = 'family_deletion_ended_dismissed';

/// The parent has read that [id] was ended. This phone doesn't show it again.
Future<void> dismissEndedFamilyDeletion(String id) async {
  try {
    await (await SharedPreferences.getInstance()).setString(_kDismissedKey, id);
  } catch (_) {
    // It is shown once more then.
  }
}

Future<bool> _isDismissed(String id) async {
  try {
    return (await SharedPreferences.getInstance()).getString(_kDismissedKey) == id;
  } catch (_) {
    return false;
  }
}

/// Null when there is nothing to say, also from a server that doesn't know the route yet. Any other failure stays an error, so
/// the notice that is already on the screen isn't taken away by a bad connection.
final familyDeletionProvider = FutureProvider.autoDispose<FamilyDeletion?>((ref) async {
  try {
    final res = await ref.watch(apiClientProvider).raw.get('/v1/family/deletion');
    final body = res.data;
    if (body is! Map) return null;
    final deletion = body['deletion'];
    if (deletion is! Map) {
      final ended = body['ended'];
      if (ended is! Map || await _isDismissed('${ended['id']}')) return null;
      return FamilyDeletion(id: '${ended['id']}', byMe: ended['byMe'] == true, reason: ended['reason'] as String?);
    }
    return FamilyDeletion(
      id: '${deletion['id']}',
      deleteAt: DateTime.parse('${deletion['deleteAt']}'),
      byMe: deletion['byMe'] == true,
      canCancel: deletion['canCancel'] != false,
    );
  } on DioException catch (e) {
    if (e.response?.statusCode == 404) return null;
    rethrow;
  }
});
