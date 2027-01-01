import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The two kinds of computer a child can use OSRA Kids on (ADR-0041 D5).
enum ComputerTarget {
  windows('windows'),
  mac('mac');

  const ComputerTarget(this.path);

  final String path;

  /// The download page as a parent reads and types it. It never leads to a payment page (ADR-0041 D4).
  String get address => 'osratech.com/$path';

  String get url => 'https://$address';
}

/// Computers this build offers, such as `--dart-define=OSRA_COMPUTERS=windows,mac`.
///
/// Empty by default: ADR-0041 D4 puts a download page online only once the client it links to works, and
/// until then "Add a computer" would send a parent to a page that is not there.
const String kComputersOnOffer = String.fromEnvironment('OSRA_COMPUTERS');

List<ComputerTarget> computersNamed(String list) {
  final names = list.split(',').map((name) => name.trim()).toSet();
  return [for (final target in ComputerTarget.values) if (names.contains(target.path)) target];
}

final computersOnOfferProvider = Provider<List<ComputerTarget>>((_) => computersNamed(kComputersOnOffer));
