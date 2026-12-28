import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Native channel shared with Android MainActivity and iOS AppDelegate.
const String kInstallLinkShareChannel = 'dev.familyshield.parent/share';

/// Result of asking the OS to present the P-05 install link (#1431).
enum InstallLinkShareOutcome {
  /// The share sheet was presented (or iOS reported an activity completed).
  /// This is never proof of delivery.
  presented,

  /// The parent dismissed the share sheet without sharing.
  cancelled,

  /// The platform returned no usable result; leave the clipboard untouched.
  ambiguous,

  /// No system share sheet is available on this device/build.
  unavailable,

  /// The share sheet failed to open or reported an error.
  failed,
}

/// Injectable seam for presenting the public install link through the system
/// share sheet. Widget tests override [installLinkSharerProvider] with a fake.
abstract class InstallLinkSharer {
  /// [origin] is the optional source-button rect in logical global coordinates,
  /// used as the iPad popover anchor when the platform needs one.
  Future<InstallLinkShareOutcome> share(String text, {Rect? origin});
}

/// Calls the small `dev.familyshield.parent/share` platform channel. No
/// dependency is added; native code lives in MainActivity.kt / AppDelegate.swift.
class PlatformInstallLinkSharer implements InstallLinkSharer {
  const PlatformInstallLinkSharer({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel(kInstallLinkShareChannel);

  final MethodChannel _channel;

  @override
  Future<InstallLinkShareOutcome> share(String text, {Rect? origin}) async {
    try {
      final answer = await _channel.invokeMethod<String>('shareText', {
        'text': text,
        if (origin != null)
          'origin': {
            'left': origin.left,
            'top': origin.top,
            'width': origin.width,
            'height': origin.height,
          },
      });
      return switch (answer) {
        'presented' => InstallLinkShareOutcome.presented,
        'cancelled' => InstallLinkShareOutcome.cancelled,
        'unavailable' => InstallLinkShareOutcome.unavailable,
        'failed' => InstallLinkShareOutcome.failed,
        _ => InstallLinkShareOutcome.ambiguous,
      };
    } on MissingPluginException {
      return InstallLinkShareOutcome.unavailable;
    } on PlatformException {
      return InstallLinkShareOutcome.failed;
    }
  }
}

/// Test/offline fallback: sharing is unavailable, so callers copy the link.
class UnavailableInstallLinkSharer implements InstallLinkSharer {
  const UnavailableInstallLinkSharer();

  @override
  Future<InstallLinkShareOutcome> share(String text, {Rect? origin}) async =>
      InstallLinkShareOutcome.unavailable;
}

final installLinkSharerProvider =
    Provider<InstallLinkSharer>((ref) => const PlatformInstallLinkSharer());
