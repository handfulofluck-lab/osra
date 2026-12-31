import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/session_scope.dart';
import 'family_provider.dart';

/// What a save was started for: the child, that child's turn on the screen, and the sign-in.
///
/// The child alone is not enough. A parent who goes from one child to another and back is on a new visit, and an
/// answer or a Retry left over from the first one must not act on it.
@immutable
class ChildVisit {
  const ChildVisit._(this.childId, this._visit, this._session);

  final String childId;
  final int _visit;
  final int _session;
}

/// For a widget that edits one child's settings and may stay mounted while the child it shows changes.
///
/// Call [beginChildVisit] when the child changes, take [visitFor] before the first `await`, and check
/// [isCurrentVisit] before writing, showing a notice or touching the edits after it.
mixin ChildVisitGuard<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  int _visit = 0;
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _notice;

  /// Ends the current visit and takes its notice, with any Retry on it, off the screen.
  void beginChildVisit() {
    _visit++;
    _closeNotice();
  }

  /// Ties a notice to this visit. It lives in the app's messenger, so it would otherwise stay on the next child's
  /// page with a Retry that no longer does anything.
  void showVisitNotice(ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? notice) {
    if (notice == null) return;
    _notice = notice;
    notice.closed.whenComplete(() {
      if (!identical(_notice, notice)) return;
      _notice = null;
      if (mounted) visitNoticeClosed();
    });
  }

  /// Whether a notice of this visit is on the screen. It goes when this widget goes.
  bool get hasVisitNotice => _notice != null;

  /// Called when that notice has gone by itself or was dismissed.
  void visitNoticeClosed() {}

  void _closeNotice() {
    final notice = _notice;
    if (notice == null) return;
    // The messenger may not change while the tree is being built or taken down.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!identical(_notice, notice)) return;
      try {
        notice.close();
      } catch (_) {
        // Already gone, which is the outcome we want.
      }
    });
  }

  @override
  void dispose() {
    _closeNotice();
    super.dispose();
  }

  ChildVisit visitFor(String childId) =>
      ChildVisit._(childId, _visit, ref.read(sessionScopeControllerProvider).generation);

  bool isCurrentVisit(ChildVisit visit) =>
      mounted &&
      visit._visit == _visit &&
      visit._session == ref.read(sessionScopeControllerProvider).generation;

  /// Whether the parent is still signed in as when [visit] began. Unlike [isCurrentVisit] it also answers once the
  /// widget is gone; take it before the first `await`.
  bool Function() sameSignIn(ChildVisit visit) {
    final session = ref.read(sessionScopeControllerProvider);
    return () => visit._session == session.generation;
  }

  /// The refresh a completed rules write owes the child it was sent for, whichever child is on screen by then.
  ///
  /// Call it before the first `await`: the function it returns also works once the widget is gone, and does
  /// nothing after a sign-out.
  VoidCallback savedRulesRefresher(ChildVisit visit) {
    final container = ProviderScope.containerOf(context, listen: false);
    final session = ref.read(sessionScopeControllerProvider);
    return () {
      if (visit._session != session.generation) return;
      container.invalidate(rulesProvider(visit.childId));
      // Issue #475 follow-up: a rule write must refresh the family snapshot too (#501 review).
      container.invalidate(familyProvider);
    };
  }
}
