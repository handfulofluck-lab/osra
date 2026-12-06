import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/core/limit_duration.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';

/// #1557 (Karim, 5 Dec 2026): "when I move the slider it says 270 minutes ... I want it to be
/// 6 hours and 10 minutes". Limits read in full words, with each language's plural rules.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  final ar = lookupAppLocalizations(const Locale('ar'));

  test('English: full words, singular and plural', () {
    expect(formatLimitDuration(en, 370), '6 hours and 10 minutes');
    expect(formatLimitDuration(en, 270), '4 hours and 30 minutes');
    expect(formatLimitDuration(en, 61), '1 hour and 1 minute');
    expect(formatLimitDuration(en, 60), '1 hour');
    expect(formatLimitDuration(en, 120), '2 hours');
    expect(formatLimitDuration(en, 45), '45 minutes');
    expect(formatLimitDuration(en, 1), '1 minute');
    expect(formatLimitDuration(en, 0), '0 minutes');
    expect(formatLimitDuration(en, -5), '0 minutes');
  });

  test('Arabic: dual and plural forms from the Bureau ARB', () {
    expect(formatLimitDuration(ar, 60), 'ساعة واحدة');
    expect(formatLimitDuration(ar, 120), 'ساعتان');
    expect(formatLimitDuration(ar, 180), '3 ساعات');
    expect(formatLimitDuration(ar, 2), 'دقيقتان');
    expect(formatLimitDuration(ar, 270), '4 ساعات و30 دقيقة');
    expect(formatLimitDuration(ar, 370), '6 ساعات و10 دقائق');
  });

  test('limit titles carry the full-word duration, never "min"', () {
    expect(en.dailyLimitDuration(formatLimitDuration(en, 370)), 'Daily limit: 6 hours and 10 minutes');
    expect(en.weekendLimitDuration(formatLimitDuration(en, 300)), 'Weekend limit: 5 hours');
    expect(ar.dailyLimitDuration(formatLimitDuration(ar, 120)), 'الحد اليومي: ساعتان');
  });
}
