import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/core/ltr_isolate.dart';
import 'package:familyshield_parent/l10n/app_localizations_ar.dart';

/// Regression gate for #1814 addendum (`7659608432`, Arabic Language Bureau 13 Dec):
/// the five Parent-app Arabic alert strings naming the child app must use
/// «تطبيق أسرة للأطفال» (and «التطبيق» on repeat mention) rather than bare «أسرة»,
/// with gender-neutral wording and `firstStrongIsolate` preserved on `{childName}`.
///
/// Mutant: revert any of the five strings in `app_ar.arb` / `app_localizations_ar.dart`
/// to bare «أسرة» or masculine «هاتفه» and this test fails immediately.
void main() {
  test('Arabic Parent alert strings match #1814 addendum 7659608432 verbatim', () {
    final ar = AppLocalizationsAr();
    final isolatedChild = firstStrongIsolate('Alex');

    expect(
      ar.alertTitleUpdateDeclined,
      'لم يُثبَّت تحديث تطبيق أسرة للأطفال',
    );
    expect(
      ar.alertTitleUpdateOverdue,
      'هاتف الطفل على إصدار قديم من تطبيق أسرة للأطفال',
    );
    expect(
      ar.alertBodyUpdateDeclined(isolatedChild),
      'لم يُثبَّت تحديث تطبيق أسرة للأطفال على هاتف $isolatedChild. يبقى الهاتف على الإصدار القديم حتى يُثبَّت التحديث.',
    );
    expect(
      ar.alertBodyUpdateOverdue(isolatedChild),
      'هاتف $isolatedChild يعمل بإصدار قديم من تطبيق أسرة للأطفال، ويظل يحميه إلى حين التحديث.',
    );
    expect(
      ar.alertBodyBatteryExemptionLost,
      'هذا الهاتف لا يسمح لتطبيق أسرة للأطفال بالعمل في الخلفية، وقد تتوقف الحماية. على الهاتف، افتح التطبيق واضبط البطارية على «بلا قيود».',
    );
  });
}
