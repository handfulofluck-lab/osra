import 'dart:ui' show Rect;

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Result of asking the OS to present the P-05 install link (#1431).
enum InstallLinkShareOutcome {
  /// The system share sheet reported a completed share (or, on platforms that
  /// cannot report dismissal, was successfully presented).
  shared,

  /// The parent dismissed the share sheet without sharing.
  cancelled,

  /// No system share sheet is available on this device/build.
  unavailable,

  /// The share sheet opened but reported a failure.
  failed,
}

/// Injectable seam for presenting the public install link through the system
/// share sheet. Widget tests override [installLinkSharerProvider] with a fake;
/// the implementation belongs to the native/platform work in #1431.
abstract class InstallLinkSharer {
  /// [origin] is the optional source-button rect in logical global coordinates,
  /// used as the iPad popover anchor when the platform needs one.
  Future<InstallLinkShareOutcome> share(String text, {Rect? origin});
}

/// Default before the native share implementation is wired: sharing is
/// unavailable, so callers use the clipboard fallback.
class UnavailableInstallLinkSharer implements InstallLinkSharer {
  const UnavailableInstallLinkSharer();

  @override
  Future<InstallLinkShareOutcome> share(String text, {Rect? origin}) async =>
      InstallLinkShareOutcome.unavailable;
}

final installLinkSharerProvider =
    Provider<InstallLinkSharer>((ref) => const UnavailableInstallLinkSharer());
