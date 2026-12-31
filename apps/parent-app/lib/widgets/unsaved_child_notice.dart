import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/ltr_isolate.dart';
import '../core/session_scope.dart';
import '../l10n/l10n.dart';
import '../providers/family_provider.dart';

/// Whether the parent still sees the page of [context]. A page that is opened on top of Home leaves Home mounted, but
/// a failure without a name would then appear on another page.
bool pageIsShown(BuildContext context) => context.mounted && (ModalRoute.of(context)?.isCurrent ?? true);

/// Tells the parent that a change was not saved after they left the page they made it on (#1899).
///
/// On the page itself a failed save has its own words and a Retry. Once the parent has moved on, to another child
/// or another page, this names the child the change was for and offers the way back to that child's page.
///
/// Create it before the first `await` of a save, while the page is there, and call [show] when the save failed and
/// its page has gone. It stays silent after a sign-out.
class UnsavedChildNotice {
  UnsavedChildNotice._(this._childId, this._page, this._container, this._session, this._messenger, this._router, this._words)
      : _generation = _session.generation;

  /// [page] is the part of the address after the child, for example `social`. Without it, the child's Overview.
  /// [words] is for something other than a change that was not saved; it gets the child's name.
  factory UnsavedChildNotice.of(
    BuildContext context, {
    required String childId,
    String? page,
    String Function(AppLocalizations l10n, String child)? words,
  }) {
    final container = ProviderScope.containerOf(context, listen: false);
    return UnsavedChildNotice._(
      childId,
      page,
      container,
      container.read(sessionScopeControllerProvider),
      ScaffoldMessenger.maybeOf(context),
      GoRouter.maybeOf(context),
      words ?? (l10n, child) => l10n.unsavedChildChange(child),
    );
  }

  /// The same for a request to pause ([pause]) or resume the child's internet (#2275).
  factory UnsavedChildNotice.internet(BuildContext context, {required String childId, required bool pause}) =>
      UnsavedChildNotice.of(
        context,
        childId: childId,
        page: 'screen-time',
        words: (l10n, child) => pause ? l10n.unsentChildPause(child) : l10n.unsentChildResume(child),
      );

  /// Longer than a plain notice: the parent is busy with something else, and there is a button to reach.
  static const Duration duration = Duration(seconds: 10);

  final String _childId;
  final String? _page;
  final ProviderContainer _container;
  final SessionScopeController _session;
  final int _generation;
  final ScaffoldMessengerState? _messenger;
  final GoRouter? _router;
  final String Function(AppLocalizations l10n, String child) _words;

  void show() {
    final messenger = _messenger;
    if (messenger == null || !messenger.mounted || _generation != _session.generation) return;
    final l10n = messenger.context.l10n;
    final router = _router;
    messenger.showSnackBar(SnackBar(
      key: const ValueKey('unsavedChildNotice'),
      duration: duration,
      // A notice with a button otherwise stays until it is dismissed, and would hold back the notices of the page
      // the parent is on now. With a screen reader it does stay, so there is time to reach the button (#1733).
      persist: MediaQuery.maybeOf(messenger.context)?.accessibleNavigation ?? false,
      content: Text(_words(l10n, firstStrongIsolate(_childName(l10n)))),
      action: router == null
          ? null
          : SnackBarAction(label: l10n.unsavedChildChangeOpen, onPressed: () => _open(router)),
    ));
  }

  String _childName(AppLocalizations l10n) {
    for (final child in _container.read(familyProvider).valueOrNull?.children ?? const []) {
      if (child.id == _childId && child.displayName.trim().isNotEmpty) return child.displayName.trim();
    }
    return l10n.childFallback;
  }

  void _open(GoRouter router) {
    if (_generation != _session.generation) return;
    final address = _page == null ? '/child/$_childId' : '/child/$_childId/$_page';
    // The parent may have found the way back alone; a second copy of the page would only be in the way.
    if (router.routerDelegate.currentConfiguration.last.matchedLocation == address) return;
    // On top, so what the parent is changing on the current page is still there when they come back.
    router.push(address);
  }
}
