import 'package:flutter/widgets.dart';

/// Closes the sheet, dialog or page that [context] is in, after a save that took a while.
///
/// `if (mounted) Navigator.of(context).pop()` is not enough there. What the parent has just closed by hand is still
/// mounted while it slides away, and the pop would then close the page below it. And if something opened on top in the
/// meantime, the pop would close that instead.
void closeOwnRoute(BuildContext context, [Object? result]) {
  if (!context.mounted) return;
  final route = ModalRoute.of(context);
  // Not active: it is already on its way out.
  if (route == null || !route.isActive) return;
  final navigator = Navigator.of(context);
  if (route.isCurrent) {
    // A page that was opened directly has nothing below it to go back to.
    if (navigator.canPop()) navigator.pop(result);
  } else if (route.settings is! Page) {
    navigator.removeRoute(route, result);
  }
  // A page of the router can only be closed from the top. It stays, and Back still closes it.
}
