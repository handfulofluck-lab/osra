import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// #831: every Parent build must name a build number, also one made without `--build-number`.
/// Mutant: `version: 0.1.0` in pubspec.yaml -> no match.
void main() {
  test('pubspec.yaml carries a version with a positive build number', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(
      RegExp(r'^version: \d+\.\d+\.\d+\+[1-9]\d*\s*$', multiLine: true).hasMatch(pubspec),
      isTrue,
    );
  });
}
