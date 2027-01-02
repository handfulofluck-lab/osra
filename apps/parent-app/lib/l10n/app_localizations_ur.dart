// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Urdu (`ur`).
class AppLocalizationsUr extends AppLocalizations {
  AppLocalizationsUr([String locale = 'ur']) : super(locale);

  @override
  String get appName => 'OSRA';

  @override
  String get deleteAccountTitle => 'اکاؤنٹ حذف کریں';

  @override
  String get deleteAccountFamilyWarning =>
      'اس سے آپ کا پورا خاندان حذف ہو جائے گا: ہر بچہ، ہر ڈیوائس اور دیگر تمام والدین۔ اسے واپس نہیں لیا جا سکتا۔';

  @override
  String get deleteAccountSelfWarning =>
      'اس سے آپ کا اکاؤنٹ حذف ہو جائے گا اور آپ سائن آؤٹ ہو جائیں گے۔ خاندان اور بچے برقرار رہیں گے۔';

  @override
  String get deleteAccountFamilyStopsTitle => 'کیا حذف کیا جائے گا';

  @override
  String get deleteAccountFamilyStopsData =>
      'ہر بچے کا ڈیٹا: مقام کی تاریخ، ایپ اور ویب سرگرمی، اور چیٹ اسکینز۔';

  @override
  String get deleteAccountFamilyStopsDevices =>
      'ہر جڑی ہوئی ڈیوائس کا رابطہ ختم ہو جائے گا اور OSRA Kids نگرانی بند کر دے گی۔';

  @override
  String get deleteAccountFamilyStopsParents =>
      'آپ کے سمیت تمام والدین کے اکاؤنٹس۔';

  @override
  String get deleteAccountSelfStopsTitle => 'کیا حذف کیا جائے گا';

  @override
  String get deleteAccountSelfStopsAccount =>
      'آپ کا اکاؤنٹ اور سائن ان۔ خاندان آپ کے بغیر کام کرتا رہے گا۔';

  @override
  String get deleteAccountSelfStopsFamilyKept =>
      'بچے خاندان کے باقی افراد کی نگرانی میں رہیں گے۔';

  @override
  String deleteAccountTypeEmail(String email) {
    return 'تصدیق کے لیے اپنا ای میل لکھیں: $email';
  }

  @override
  String get deleteAccountTypeHint => 'حذف کرنے کے بعد واپسی ممکن نہیں۔';

  @override
  String get deleteAccountSubmit => 'اکاؤنٹ حذف کریں';

  @override
  String get deleteAccountBusy => 'حذف کیا جا رہا ہے…';

  @override
  String get deleteAccountPasswordRequired =>
      'اپنا پاس ورڈ درج کریں۔ صرف کوڈ سے اکاؤنٹ حذف نہیں ہو سکتا۔';

  @override
  String get deleteAccountReauthFailed =>
      'یہ پاس ورڈ یا کوڈ قبول نہیں کیا گیا۔ کچھ بھی حذف نہیں ہوا۔';

  @override
  String get deleteAccountConsentHeld =>
      'آپ کے پاس کسی دوسرے خاندان کے بچے کی رضامندی کا ریکارڈ موجود ہے، اس لیے یہ اکاؤنٹ ابھی حذف نہیں کیا جا سکتا۔';

  @override
  String get deleteAccountOnlyOwner =>
      'صرف خاندان کا مالک ہی خاندان حذف کر سکتا ہے۔';

  @override
  String get deleteAccountOwnerMustUseFamily =>
      'یہ اکاؤنٹ خاندان کا مالک ہے، اس لیے اس کے بجائے خاندان حذف کرنے کا اختیار استعمال کریں۔';

  @override
  String get deleteAccountLoadFailed =>
      'آپ کا خاندان لوڈ نہیں ہو سکا۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get deleteAccountFailed =>
      'آپ کا اکاؤنٹ حذف نہیں ہو سکا۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get cancel => 'منسوخ کریں';

  @override
  String get save => 'محفوظ کریں';

  @override
  String get add => 'شامل کریں';

  @override
  String get continueLabel => 'جاری رکھیں';

  @override
  String get close => 'بند کریں';

  @override
  String get tryAgain => 'دوبارہ کوشش کریں';

  @override
  String get retry => 'دوبارہ کوشش کریں';

  @override
  String get dismiss => 'بند کریں';

  @override
  String get system => 'سسٹم';

  @override
  String get light => 'ہلکا';

  @override
  String get dark => 'گہرا';

  @override
  String get english => 'انگریزی';

  @override
  String get arabic => 'العربية';

  @override
  String get unknown => 'نامعلوم';

  @override
  String get never => 'کبھی نہیں';

  @override
  String get timeUnknown => 'وقت نامعلوم';

  @override
  String get saving => 'محفوظ کیا جا رہا ہے…';

  @override
  String minutesShort(int minutes) {
    return '$minutes منٹ';
  }

  @override
  String get appTagline => 'OSRA — آپ کے خاندان کے لیے والدین کی نگرانی';

  @override
  String get serverLabel => 'سرور';

  @override
  String get serverHint => 'http://host:port';

  @override
  String serverShown(String url) {
    return 'سرور: $url';
  }

  @override
  String get invalidServer =>
      'درست سرور درج کریں، مثلاً http://192.168.1.5:3000';

  @override
  String get emailLabel => 'ای میل';

  @override
  String get passwordLabel => 'پاس ورڈ';

  @override
  String get accountPasswordLabel => 'OSRA اکاؤنٹ کا پاس ورڈ';

  @override
  String get accountPasswordNotPin => 'والدین کا PIN نہیں۔';

  @override
  String get mfaLoginStepTitle => 'اپنا 6 ہندسوں کا کوڈ درج کریں';

  @override
  String get mfaLoginStepBody =>
      'اس اکاؤنٹ پر دو مرحلہ توثیق آن ہے۔ اپنی توثیق کار ایپ کھولیں اور OSRA کے لیے دکھایا گیا کوڈ درج کریں۔';

  @override
  String get mfaLoginVerify => 'تصدیق کریں';

  @override
  String get mfaLoginBack => 'کوئی دوسرا اکاؤنٹ استعمال کریں';

  @override
  String get mfaLoginCodeWrong =>
      'یہ کوڈ قبول نہیں کیا گیا۔ اپنی ایپ کا تازہ ترین کوڈ درج کریں۔';

  @override
  String get signIn => 'سائن ان کریں';

  @override
  String get createAccount => 'اکاؤنٹ بنائیں';

  @override
  String get consentRequired =>
      'اکاؤنٹ بنانے کے لیے براہِ کرم اس باکس پر نشان لگائیں۔';

  @override
  String get familyNameLabel => 'خاندان کا نام';

  @override
  String get yourNameLabel => 'آپ کا نام';

  @override
  String get regionLabel => 'خطہ';

  @override
  String get regionUS => 'ریاستہائے متحدہ امریکہ';

  @override
  String get regionEU => 'یورپی یونین';

  @override
  String get regionUK => 'برطانیہ';

  @override
  String get regionOther => 'دیگر';

  @override
  String get register => 'رجسٹر کریں';

  @override
  String get registerFieldsHint =>
      'اوپر دیا گیا ای میل اور پاس ورڈ استعمال ہوگا۔ پاس ورڈ کم از کم 12 حروف کا ہونا چاہیے۔';

  @override
  String get registerPasswordTooShort =>
      'پاس ورڈ بہت چھوٹا ہے۔ کم از کم 12 حروف استعمال کریں۔';

  @override
  String get registerNamesRequired => 'اپنا نام اور خاندان کا نام درج کریں۔';

  @override
  String get registerEmailTaken =>
      'اس ای میل کے ساتھ پہلے سے اکاؤنٹ موجود ہے۔ سائن ان کریں یا کوئی دوسرا ای میل استعمال کریں۔';

  @override
  String get authEmailInvalid => 'درست ای میل ایڈریس درج کریں۔';

  @override
  String get authFieldsInvalid =>
      'کچھ تفصیلات قبول نہیں کی گئیں۔ فارم چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get familyMapTooltip => 'خاندان کا نقشہ';

  @override
  String get alertsTooltip => 'الرٹس';

  @override
  String get familyMembersMenu => 'خاندان کے افراد';

  @override
  String get appearanceMenu => 'ظاہری شکل';

  @override
  String get digestPreferencesMenu => 'خلاصہ کی ترجیحات';

  @override
  String get settingsTitle => 'ترتیبات';

  @override
  String get settingsGroupLanguage => 'زبان اور ظاہری شکل';

  @override
  String get settingsGroupSecurity => 'سیکیورٹی';

  @override
  String get settingsGroupAccount => 'اکاؤنٹ';

  @override
  String get settingsSignOut => 'سائن آؤٹ کریں';

  @override
  String get settingsSignOutAll => 'تمام ڈیوائسز سے سائن آؤٹ کریں';

  @override
  String get settingsValueOn => 'آن';

  @override
  String get settingsValueOff => 'آف';

  @override
  String get settingsSignOutAllTitle => 'تمام ڈیوائسز سے سائن آؤٹ کریں؟';

  @override
  String get settingsSignOutAllBody =>
      'آپ کو اس ڈیوائس سمیت ہر اس ڈیوائس پر دوبارہ سائن ان کرنا ہوگا جہاں آپ کا اکاؤنٹ استعمال ہو رہا ہے۔';

  @override
  String get settingsSignOutAllConfirm => 'ہر جگہ سے سائن آؤٹ کریں';

  @override
  String get settingsSecurityCardTitle => 'اپنے اکاؤنٹ کی حفاظت مکمل کریں';

  @override
  String get settingsSecurityCardLine => 'دو مرحلہ توثیق آف ہے';

  @override
  String get settingsSecurityCardButton => 'آن کریں';

  @override
  String get settingsTimeZone => 'ٹائم زون';

  @override
  String get signOutTooltip => 'سائن آؤٹ کریں';

  @override
  String get familyLoadFailed =>
      'آپ کا خاندان لوڈ نہیں ہو سکا۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get noChildrenYet =>
      'ابھی کوئی بچہ شامل نہیں — \"بچہ شامل کریں\" پر ٹیپ کریں';

  @override
  String get addChild => 'بچہ شامل کریں';

  @override
  String get statusOnline => 'آن لائن';

  @override
  String get statusOffline => 'آف لائن';

  @override
  String get noLocationYet => 'ابھی کوئی مقام نہیں';

  @override
  String childLocationAtPlace(String place) {
    return '$place پر';
  }

  @override
  String childLocationNearPlace(String place) {
    return '$place کے قریب';
  }

  @override
  String get screenTime => 'اسکرین ٹائم';

  @override
  String screenTimeValue(int minutes, int limit) {
    String _temp0 = intl.Intl.pluralLogic(
      limit,
      locale: localeName,
      other: '$limit منٹ',
      zero: '— منٹ',
    );
    return '$minutes / $_temp0';
  }

  @override
  String liveActivityToday(String app, int minutes) {
    return '$app · آج $minutes منٹ';
  }

  @override
  String wellbeingScore(int score) {
    return 'ڈیجیٹل فلاح $score/100';
  }

  @override
  String get wellbeingUsage => 'استعمال';

  @override
  String get wellbeingSocial => 'سماجی';

  @override
  String get wellbeingSafety => 'تحفظ';

  @override
  String get paused => 'موقوف';

  @override
  String get internet => 'انٹرنیٹ';

  @override
  String get internetPausing => 'انٹرنیٹ روکا جا رہا ہے…';

  @override
  String get internetResuming => 'انٹرنیٹ بحال کیا جا رہا ہے…';

  @override
  String get internetPauseConfirmed => 'انٹرنیٹ روک دیا گیا';

  @override
  String get internetResumeConfirmed => 'انٹرنیٹ بحال ہو گیا';

  @override
  String get internetPausePartial => 'کچھ آلات پر انٹرنیٹ روک دیا گیا';

  @override
  String get internetResumePartial => 'کچھ آلات پر انٹرنیٹ بحال ہو گیا';

  @override
  String get internetPauseUnconfirmed => 'روکنے کی تصدیق نہیں ہوئی';

  @override
  String get internetResumeUnconfirmed => 'بحالی کی تصدیق نہیں ہوئی';

  @override
  String get internetConfirmAll => 'تمام آلات نے تصدیق کر دی';

  @override
  String internetConfirmCount(int done, int total) {
    return 'تصدیق کرنے والے آلات: $total میں سے $done';
  }

  @override
  String internetExcluded(String device) {
    return '$device اس درخواست میں شامل نہیں ہے';
  }

  @override
  String internetUnavailable(String device) {
    return '$device نے ابھی تک تصدیق نہیں کی';
  }

  @override
  String internetWaitingOn(String device) {
    return '$device کی تصدیق کا انتظار ہے';
  }

  @override
  String internetNotConfirmed(String device) {
    return '$device نے تصدیق نہیں کی';
  }

  @override
  String pauseInternetTitle(String name) {
    return '$name کا انٹرنیٹ روکیں؟';
  }

  @override
  String resumeInternetTitle(String name) {
    return '$name کا انٹرنیٹ بحال کریں؟';
  }

  @override
  String get pauseInternetBody =>
      'انٹرنیٹ بحال کرنے تک وہ ویب سائٹس اور ایپس کام نہیں کریں گی جنہیں انٹرنیٹ درکار ہے۔ فون اور ٹیبلیٹ پر آپ کی «ہمیشہ اجازت یافتہ» فہرست کی ایپس کام کرتی رہیں گی۔ iPhone اور iPad پر «فون» کے علاوہ باقی تمام ایپس بھی بند ہو جائیں گی۔';

  @override
  String get internetRetryPause =>
      'روکنے کی درخواست تمام آلات کو دوبارہ بھیجیں';

  @override
  String get internetRetryResume =>
      'بحالی کی درخواست تمام آلات کو دوبارہ بھیجیں';

  @override
  String get internetRetryPauseSentence =>
      'روکنے کی درخواست تمام آلات کو دوبارہ بھیجیں۔';

  @override
  String get internetRetryResumeSentence =>
      'بحالی کی درخواست تمام آلات کو دوبارہ بھیجیں۔';

  @override
  String get resumeInternetBody =>
      'ایپس اور ویب سائٹس کے محفوظ کردہ اصول لاگو رہیں گے۔';

  @override
  String get pause => 'روکیں';

  @override
  String get resume => 'بحال کریں';

  @override
  String get internetChangeFailed =>
      'انٹرنیٹ رسائی تبدیل نہیں ہو سکی۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get parentalConsent => 'والدین کی رضامندی';

  @override
  String get childDetails => 'بچے کی تفصیلات';

  @override
  String get consentNotice =>
      'بچہ شامل کرنے سے پہلے ہمیں تصدیق کرنی ہوگی کہ آپ اس کے والدین یا سرپرست ہیں۔';

  @override
  String get consentMethodLabel => 'رضامندی کا طریقہ';

  @override
  String get jurisdictionLabel => 'آپ کا خاندان کہاں رہتا ہے؟';

  @override
  String get childNameLabel => 'بچے کا نام';

  @override
  String get birthDateLabel => 'تاریخِ پیدائش';

  @override
  String get birthDateHelp => 'OSRA کے عمر کے اصول یہی تاریخ استعمال کرتے ہیں۔';

  @override
  String get birthDateRequired =>
      'اپنے بچے کی تاریخِ پیدائش منتخب کریں۔ OSRA 18 سال سے کم عمر بچوں کے لیے ہے۔';

  @override
  String get birthDateMissing => 'تاریخِ پیدائش درج نہیں';

  @override
  String get childFallback => 'بچہ';

  @override
  String get tabOverview => 'جائزہ';

  @override
  String get tabApps => 'ایپس';

  @override
  String get tabSocial => 'سماجی';

  @override
  String get tabLocation => 'مقام';

  @override
  String get tabAlerts => 'الرٹس';

  @override
  String get reportsTooltip => 'رپورٹس';

  @override
  String get searchSafetyTooltip => 'تلاش اور ویب تحفظ';

  @override
  String get editRules => 'قواعد ترمیم کریں';

  @override
  String bornOn(String date) {
    return 'تاریخِ پیدائش: $date';
  }

  @override
  String get socialMonitoringTitle => 'سماجی نگرانی';

  @override
  String get devices => 'ڈیوائسز';

  @override
  String get pairADevice => 'ڈیوائس جوڑیں';

  @override
  String get noDevicesRegistered => 'کوئی ڈیوائس رجسٹرڈ نہیں';

  @override
  String get renameDevice => 'ڈیوائس کا نام بدلیں';

  @override
  String get renameDeviceTitle => 'ڈیوائس کا نام بدلیں';

  @override
  String get deviceNameLabel => 'ڈیوائس کا نام';

  @override
  String get deviceNameHint => 'مثلاً اسکول کا فون';

  @override
  String get deviceNameHelper =>
      'یہ نام صرف آپ اور آپ کے شریک والدین کو نظر آتا ہے۔';

  @override
  String deviceNameUseModel(String model) {
    return 'ماڈل کا نام استعمال کریں ($model)';
  }

  @override
  String get deviceNameEmpty => 'ڈیوائس کے لیے ایک نام درج کریں۔';

  @override
  String deviceNameTooLong(int max) {
    return 'زیادہ سے زیادہ $max حروف استعمال کریں۔';
  }

  @override
  String get renameDeviceSuccess => 'ڈیوائس کا نام بدل دیا گیا';

  @override
  String get renameDeviceFailed =>
      'ڈیوائس کا نام نہیں بدلا جا سکا۔ اپنا انٹرنیٹ کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get removeDevice => 'ڈیوائس ہٹائیں';

  @override
  String removeDeviceConfirmTitle(String device) {
    return '$device ہٹائیں؟';
  }

  @override
  String get removeDeviceConfirmBody =>
      'اس فون کا تحفظ رک جائے گا۔ اسے دوبارہ استعمال کرنے کے لیے آپ کو دوبارہ جوڑنا ہوگا۔';

  @override
  String removeDeviceSuccess(String device) {
    return '$device ہٹا دی گئی۔';
  }

  @override
  String get removeDeviceFailed =>
      'ڈیوائس ہٹائی نہیں جا سکی۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String lastSeenLabel(String time) {
    return 'آخری بار دیکھا گیا: $time';
  }

  @override
  String get deliveryStatus => 'ترسیل کی صورتحال';

  @override
  String get ring => 'گھنٹی بجائیں';

  @override
  String get lock => 'لاک';

  @override
  String get unlock => 'لاک کھولیں';

  @override
  String get pauseNet => 'نیٹ روکیں';

  @override
  String get resumeNet => 'نیٹ بحال کریں';

  @override
  String get checkingCommandDelivery => 'کمانڈ کی ترسیل چیک کی جا رہی ہے…';

  @override
  String get commandDeliveryUnavailable => 'کمانڈ کی ترسیل دستیاب نہیں';

  @override
  String get noCommandsYet => 'ابھی کوئی کمانڈ نہیں';

  @override
  String latestCommand(String type, String status, String time) {
    return 'تازہ ترین: $type · $status · $time';
  }

  @override
  String get bonusTime => 'اضافی وقت';

  @override
  String get extraScreenTimeToday => 'صرف آج کے لیے اضافی اسکرین ٹائم';

  @override
  String bonusGranted(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: 'آج +$minutes اضافی منٹ دیے گئے',
      one: 'آج +1 اضافی منٹ دیا گیا',
    );
    return '$_temp0';
  }

  @override
  String get bonusFailed =>
      'اضافی وقت شامل نہیں ہو سکا۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get windDown => 'سونے کی تیاری';

  @override
  String get windDownBody =>
      'ڈیوائس سونے کے وقت کا نرم پیغام دکھائے گی، پھر لاک ہو جائے گی۔';

  @override
  String get windDownSubtitle => 'نرم تنبیہ، پھر اسکرین لاک ہو جائے گی';

  @override
  String windDownConfirm(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: 'ڈیوائس کی اسکرین $minutes منٹ میں لاک ہو جائے گی',
      one: 'ڈیوائس کی اسکرین 1 منٹ میں لاک ہو جائے گی',
    );
    return '$_temp0';
  }

  @override
  String get windDownFailed =>
      'سونے کی تیاری شروع نہیں ہو سکی۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String commandQueued(String command, String device) {
    return '$device کے لیے $command قطار میں ہے — ڈیوائس نے ابھی تصدیق نہیں کی۔';
  }

  @override
  String netQueued(String action, String device) {
    return '$device کے لیے $action قطار میں ہے — ڈیوائس نے ابھی تصدیق نہیں کی۔';
  }

  @override
  String get commandFailed =>
      'کمانڈ نہیں بھیجی جا سکی۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String commandErrorForbidden(String command, String device) {
    return 'آپ کو $device پر $command بھیجنے کی اجازت نہیں ہے۔ خاندان کا مالک آپ کو رسائی دے سکتا ہے۔';
  }

  @override
  String commandErrorRateLimited(String command, String device) {
    return '$command کو $device پر نہیں بھیجا گیا: اس وقت بہت زیادہ درخواستیں ہیں۔ ایک منٹ بعد دوبارہ کوشش کریں۔';
  }

  @override
  String commandErrorConsentWithdrawn(String command, String device) {
    return '$command کو $device پر نہیں بھیجا گیا: اس بچے کے لیے کوئی فعال رضامندی موجود نہیں، اس لیے نگرانی موقوف ہے۔ وجہ جاننے کے لیے بچے کے صفحے پر والدین کی رضامندی کھولیں۔';
  }

  @override
  String commandErrorJurisdictionMismatch(String command, String device) {
    return '$command کو $device پر نہیں بھیجا گیا: اس بچے کی رضامندی آپ کے خاندان کے خطے کے بجائے کسی اور خطے کے لیے دی گئی تھی، اس لیے نگرانی موقوف ہے۔ تفصیلات کے لیے بچے کے صفحے پر والدین کی رضامندی کھولیں۔';
  }

  @override
  String commandRefusedBackgroundLocation(String command, String device) {
    return '$command کو $device پر نہیں بھیجا گیا۔ وہاں مقام \"ہر وقت اجازت دیں\" پر سیٹ نہیں ہے۔ $device پر OSRA Kids کھولیں اور اجازت دیں، تاکہ مقام کی تلاش اور مقام کے الرٹس کام کریں۔';
  }

  @override
  String commandRefusedLocationPermission(String command, String device) {
    return '$command کو $device پر نہیں بھیجا گیا: آلے میں مقام کی اجازت نہیں ہے۔ اپنے بچے سے کہیں کہ OSRA Kids کھول کر مقام کی اجازت دے۔';
  }

  @override
  String get commandRefusedLockScreen =>
      'آپ کے بچے کے آلے پر لاک برقرار نہیں رہ سکتا: وہاں OSRA Kids کی رسائی کی سہولت آن کریں۔';

  @override
  String get commandRefusedLockScreenIos =>
      'اپنے بچے کے iPhone پر OSRA Kids کھولیں اور اسکرین ٹائم تک رسائی کی اجازت دیں۔';

  @override
  String get commandRefusedLockScreenUnknownDevice =>
      'اپنے بچے کے آلے پر OSRA Kids کھولیں اور اجازت کے مراحل مکمل کریں۔';

  @override
  String get commandRefusedWebFilter =>
      'آپ کے بچے کے آلے پر ویب فلٹر سیٹ اپ نہیں ہے، اس لیے انٹرنیٹ نہیں روکا گیا۔';

  @override
  String get commandRefusedWebFilterStart =>
      'آپ کے بچے کے آلے پر انٹرنیٹ روکنے کا عمل شروع نہیں ہو سکا۔ وہاں OSRA Kids کھولیں اور دوبارہ کوشش کریں۔';

  @override
  String get commandRefusedUnsupportedCommand =>
      'اس کمانڈ کے لیے آپ کے بچے کے آلے پر OSRA Kids کا نیا ورژن درکار ہے۔';

  @override
  String commandRefusedNotSupported(String command, String device) {
    return '$command، $device پر دستیاب نہیں ہے: یہ آلہ یا ایپ ورژن اسے نہیں چلا سکتا، اس لیے کچھ نہیں بھیجا گیا۔';
  }

  @override
  String get commandRefusedInvalidPayload =>
      'آلے نے اس کمانڈ کی ترتیبات مسترد کر دیں۔';

  @override
  String get rulesBehindHint => 'فون نے ابھی یہ تبدیلی وصول نہیں کی۔';

  @override
  String get rulesWaitingFirstApply => 'فون پر قواعد لاگو ہونے کا انتظار ہے۔';

  @override
  String get rulesLoadFailed =>
      'قواعد لوڈ نہیں ہو سکے۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get noPerAppRules => 'فی ایپ کوئی قواعد نہیں';

  @override
  String get appActionBlock => 'بلاک کریں';

  @override
  String get appActionTimeLimit => 'وقت کی حد';

  @override
  String get appActionAllow => 'اجازت دیں';

  @override
  String get locationLoadFailed =>
      'مقام لوڈ نہیں ہو سکا۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get noLocationReported => 'ابھی کوئی مقام موصول نہیں ہوا';

  @override
  String accuracyLabel(int meters, String time) {
    return 'درستگی ±$meters میٹر · $time';
  }

  @override
  String accuracyShort(int meters) {
    return '±$meters میٹر';
  }

  @override
  String get mapPreview => 'نقشے کا پیش منظر';

  @override
  String get mapLoadFailed => 'نقشہ لوڈ نہیں ہو سکا۔';

  @override
  String get locationHistoryLoadFailed =>
      'مقام کی تاریخ لوڈ نہیں ہو سکی۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get noLocationHistoryToday => 'آج کے لیے مقام کی کوئی تاریخ نہیں';

  @override
  String get todaysRoute => 'آج کا راستہ';

  @override
  String get back15Tooltip => '15 منٹ پیچھے';

  @override
  String get forward15Tooltip => '15 منٹ آگے';

  @override
  String get accuracyUnknown => 'درستگی نامعلوم';

  @override
  String get readPermissionRequired =>
      'خاندان کا مالک آپ کو اس تک رسائی دے سکتا ہے۔';

  @override
  String get readErrorConsentMissing =>
      'یہ تبدیلی محفوظ نہیں ہوئی: اس بچے کے لیے کوئی فعال رضامندی موجود نہیں، اس لیے نگرانی موقوف ہے۔ وجہ جاننے کے لیے بچے کے صفحے پر والدین کی رضامندی کھولیں۔';

  @override
  String get readErrorConsentRegion =>
      'یہ تبدیلی محفوظ نہیں ہوئی: اس بچے کی رضامندی آپ کے خاندان کے خطے کے بجائے کسی اور خطے کے لیے دی گئی تھی۔ تفصیلات کے لیے بچے کے صفحے پر والدین کی رضامندی کھولیں۔';

  @override
  String addChildConsentRegion(String region) {
    return 'رضامندی کا خطہ آپ کے خاندان کے خطے ($region) سے مماثل ہونا چاہیے۔ $region منتخب کریں اور دوبارہ کوشش کریں۔';
  }

  @override
  String get p04WhatWeCollect => 'ہم کیا جمع کرتے ہیں';

  @override
  String get p04GuardianConfirm =>
      'میں اس بچے کا والد، والدہ یا قانونی سرپرست ہوں۔';

  @override
  String get p04GuardianRequired =>
      'اس بات کی تصدیق کے لیے باکس پر نشان لگائیں کہ آپ اس بچے کے والدین یا سرپرست ہیں۔';

  @override
  String get editBirthDateTitle => 'تاریخِ پیدائش درست کریں';

  @override
  String get editBirthDateNote =>
      'OSRA کے عمر کے اصول یہی تاریخ استعمال کرتے ہیں، اس لیے تبدیلی سے کچھ فیچرز آن یا آف ہو سکتے ہیں۔ OSRA اس تبدیلی کا ریکارڈ رکھتا ہے۔';

  @override
  String editBirthDateLocked(String email) {
    return 'یہ تاریخِ پیدائش یہاں تبدیل نہیں ہو سکتی۔ مدد کے لیے $email پر لکھیں۔';
  }

  @override
  String get editBirthDateWouldEnd =>
      'اس تاریخ سے اس بچے کے لیے OSRA ختم ہو جاتا، اس لیے اسے محفوظ نہیں کیا گیا۔ تاریخ چیک کریں۔ صرف خاندان کا مالک ہی اس کی تصدیق کر سکتا ہے۔';

  @override
  String get endOsraTitle => 'کیا یہ تاریخ درست ہے؟';

  @override
  String endOsraBody(String date, String child) {
    return '$date کی تاریخِ پیدائش کے ساتھ $child کے لیے OSRA ختم ہو جاتا ہے۔ اصول، لاک، مقام، الرٹس اور SOS سب بند ہو جاتے ہیں۔ آپ ایپ میں پرانی تاریخ واپس نہیں لا سکتے۔';
  }

  @override
  String get endOsraZoneTitle => 'کیا یہ ٹائم زون درست ہے؟';

  @override
  String endOsraZoneBody(String zone, String children) {
    return 'ٹائم زون $zone کے ساتھ $children کے لیے OSRA ختم ہو جاتا ہے۔ اصول، لاک، مقام، الرٹس اور SOS سب بند ہو جاتے ہیں۔';
  }

  @override
  String endOsraConfirmChild(String child) {
    return '$child کے لیے OSRA ختم کریں';
  }

  @override
  String get endOsraConfirmChildren => 'ان بچوں کے لیے OSRA ختم کریں';

  @override
  String get alertTitleTimeZoneCheck => 'خاندان کا ٹائم زون چیک کریں';

  @override
  String get alertTitleProtectionOnAgain => 'OSRA کا تحفظ دوبارہ چالو ہے';

  @override
  String alertBodyProtectionOnAgain(String child) {
    return 'خاندان کا ٹائم زون تبدیل کر دیا گیا ہے، اور OSRA $child کے لیے دوبارہ کام کر رہا ہے۔ چیک کریں کہ ہر ڈیوائس محفوظ ہے۔';
  }

  @override
  String get awaitingRestartIphone =>
      'OSRA ابھی اس iPhone کی حفاظت نہیں کر رہا۔ اس پر OSRA Kids کھولیں اور اسکرین ٹائم تک رسائی کی دوبارہ اجازت دیں۔';

  @override
  String get awaitingRestartDevice =>
      'OSRA ابھی اس ڈیوائس کی حفاظت نہیں کر رہا۔ اس پر OSRA Kids کھولیں اور چیک کریں کہ یہ انٹرنیٹ سے منسلک ہے۔';

  @override
  String alertBodyTimeZoneCheckOwner(String zone, String child) {
    return 'ٹائم زون $zone کے ساتھ $child کے لیے OSRA رک گیا ہے۔ کیا یہ ٹائم زون درست ہے؟ جواب دینے کے لیے OSRA ایپ کھولیں۔';
  }

  @override
  String alertBodyTimeZoneCheck(String child) {
    return 'خاندان کے ٹائم زون کے ساتھ $child کے لیے OSRA رک گیا ہے۔ خاندان کے مالک سے اسے چیک کرنے کو کہا گیا ہے۔';
  }

  @override
  String alertBodyTimeZoneEnded(String child) {
    return 'خاندان کے ٹائم زون کے ساتھ $child کے لیے OSRA ختم ہو جاتا ہے۔ اصول، لاک، مقام، الرٹس اور SOS اب $child کے آلات پر کام نہیں کرتے۔';
  }

  @override
  String get endOsraOthersTold => 'دوسرے والدین کو بتایا جاتا ہے۔';

  @override
  String get endOsraConfirm => 'اس بچے کے لیے OSRA ختم کریں';

  @override
  String get goBack => 'واپس جائیں';

  @override
  String get alertTitleProtectionEnded => 'OSRA کا تحفظ ختم ہو گیا';

  @override
  String alertBodyProtectionEnded(String who, String child) {
    return '$who نے ایسی تاریخِ پیدائش کی تصدیق کی ہے جس سے $child کے لیے OSRA ختم ہو جاتا ہے۔ اصول، لاک، مقام، الرٹس اور SOS اب $child کے آلات پر کام نہیں کرتے۔';
  }

  @override
  String alertTitleConsentWithdrawn(String child) {
    return '$child کے لیے OSRA رک گیا ہے';
  }

  @override
  String alertBodyConsentWithdrawn(String who, String child) {
    return '$who نے $child کے لیے دی گئی رضامندی واپس لے لی ہے۔ SOS، الرٹس، مقام، اصول اور لاک $child کے آلات پر کام کرنا بند کر دیتے ہیں۔ OSRA $child کا کوئی نیا ڈیٹا اکٹھا نہیں کرتا۔ پہلے سے اکٹھا کیا گیا ڈیٹا اس سے حذف نہیں ہوتا۔ $who OSRA ایپ میں دوبارہ رضامندی دے سکتے ہیں، پھر OSRA دوبارہ شروع ہو جائے گا۔';
  }

  @override
  String alertBodyConsentWithdrawnNoName(String child) {
    return 'خاندان کے مالک نے $child کے لیے دی گئی رضامندی واپس لے لی ہے۔ SOS، الرٹس، مقام، اصول اور لاک $child کے آلات پر کام کرنا بند کر دیتے ہیں۔ OSRA $child کا کوئی نیا ڈیٹا اکٹھا نہیں کرتا۔ پہلے سے اکٹھا کیا گیا ڈیٹا اس سے حذف نہیں ہوتا۔ خاندان کے مالک OSRA ایپ میں دوبارہ رضامندی دے سکتے ہیں، پھر OSRA دوبارہ شروع ہو جائے گا۔';
  }

  @override
  String get p04AddTitle => 'بچہ شامل کریں';

  @override
  String get familyDone => 'مکمل';

  @override
  String get familyMembersTitle => 'خاندان کے افراد';

  @override
  String get familyParentsHeading => 'والدین';

  @override
  String get familyNoParents => 'کوئی والدین نہیں ملے';

  @override
  String get familyInviteMember => 'فرد کو مدعو کریں';

  @override
  String get familyPendingInvites => 'زیر التواء دعوت نامے';

  @override
  String get familyInvitesLoadFailed =>
      'دعوت نامے لوڈ نہیں ہو سکے۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get familyNoPendingInvites => 'کوئی زیر التواء دعوت نامہ نہیں';

  @override
  String get familyRevokeInvite => 'دعوت نامہ منسوخ کریں';

  @override
  String familyInviteRevoked(String email) {
    return '$email کو بھیجا گیا دعوت نامہ منسوخ کر دیا گیا';
  }

  @override
  String get familyRevokeFailed =>
      'دعوت نامہ منسوخ نہیں ہو سکا۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get familyEnterEmail => 'ای میل ایڈریس درج کریں';

  @override
  String get familyInviteSent => 'دعوت نامہ بھیج دیا گیا';

  @override
  String get familyEmailLabel => 'ای میل';

  @override
  String get familyRoleLabel => 'کردار';

  @override
  String get familyRoleCoParent => 'شریک والدین';

  @override
  String get familyRoleGuardian => 'سرپرست';

  @override
  String get familyPermissions => 'اجازتیں';

  @override
  String get listSeparator => '، ';

  @override
  String familyInviteSentTo(String email) {
    return '$email کو دعوت نامہ بھیج دیا گیا۔';
  }

  @override
  String get familyTokenExplanation =>
      '(ٹیسٹ بلڈ: یہ ٹوکن شیئر کریں — مدعو والدین رجسٹر کر کے اس کے ساتھ accept درخواست بھیجیں)';

  @override
  String get familySendInvite => 'دعوت نامہ بھیجیں';

  @override
  String get familyCopyToken => 'ٹوکن کاپی کریں';

  @override
  String get familyTokenCopied => 'ٹوکن کاپی ہو گیا';

  @override
  String get familyPermRules => 'قواعد';

  @override
  String get familyPermLocation => 'مقام';

  @override
  String get familyPermAlerts => 'الرٹس';

  @override
  String get familyPermSocial => 'سماجی';

  @override
  String get familyMapTitle => 'خاندان کا نقشہ';

  @override
  String get familyMapAddGeofence => 'مقام شامل کریں';

  @override
  String familyMapLastUpdate(String time) {
    return 'آخری اپ ڈیٹ: $time';
  }

  @override
  String get familyMapLastUpdateUnknown => 'نامعلوم';

  @override
  String familyMapBattery(int pct) {
    return 'بیٹری: $pct%';
  }

  @override
  String get familyMapRing => 'ڈیوائس پر گھنٹی بجائیں';

  @override
  String get familyMapLock => 'ڈیوائس لاک کریں';

  @override
  String familyMapRingQueued(String model) {
    return '$model کے لیے گھنٹی کی کمانڈ قطار میں ہے — ڈیوائس نے ابھی تصدیق نہیں کی۔';
  }

  @override
  String familyMapLockQueued(String model) {
    return '$model کے لیے لاک کی کمانڈ قطار میں ہے — ڈیوائس نے ابھی تصدیق نہیں کی۔';
  }

  @override
  String get familyMapCommandFailed =>
      'کمانڈ نہیں بھیجی جا سکی۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get familyMapNoChildren => 'دکھانے کے لیے کوئی بچہ نہیں';

  @override
  String get familyMapEnterLabel => 'نام درج کریں';

  @override
  String familyMapGeofenceAdded(String name) {
    return 'مقام \"$name\" شامل کر دیا گیا';
  }

  @override
  String get familyMapChild => 'بچہ';

  @override
  String get familyMapLabelField => 'نام (مثلاً اسکول)';

  @override
  String familyMapRadius(int meters) {
    return 'دائرہ: $meters میٹر';
  }

  @override
  String familyMapMeters(int meters) {
    return '$meters میٹر';
  }

  @override
  String get familyMapCreate => 'بنائیں';

  @override
  String get alertsLoadFailed =>
      'الرٹس لوڈ نہیں ہو سکے۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get noRecentAlerts => 'کوئی حالیہ الرٹ نہیں';

  @override
  String get acknowledgeTooltip => 'توثیق کریں';

  @override
  String ageRating(String rating) {
    return 'عمر کی درجہ بندی: $rating';
  }

  @override
  String get risks => 'خطرات';

  @override
  String get saferAlternatives => 'محفوظ متبادل';

  @override
  String get noInsightsYet => 'اس ایپ کے لیے ابھی کوئی معلومات نہیں';

  @override
  String get insightsLoadFailed =>
      'ایپ کی معلومات لوڈ نہیں ہو سکیں۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get commandLock => 'لاک کریں';

  @override
  String get commandUnlock => 'لاک کھولیں';

  @override
  String get commandRing => 'گھنٹی بجائیں';

  @override
  String get commandStopRing => 'گھنٹی بند کریں';

  @override
  String get commandClearSos => 'SOS ختم کریں';

  @override
  String get commandPauseDevice => 'ڈیوائس موقوف کریں';

  @override
  String get commandResumeDevice => 'ڈیوائس بحال کریں';

  @override
  String get commandPausingDevice => 'موقوف کیا جا رہا ہے…';

  @override
  String get commandResumingDevice => 'بحال کیا جا رہا ہے…';

  @override
  String get commandPauseInternet => 'انٹرنیٹ روکیں';

  @override
  String get commandResumeInternet => 'انٹرنیٹ بحال کریں';

  @override
  String get scopeThisDevice => 'یہ ڈیوائس';

  @override
  String get scopeAllDevices => 'تمام جڑی ہوئی ڈیوائسز';

  @override
  String get deviceControlPending => 'اس ڈیوائس کا انتظار ہے';

  @override
  String get deviceControlFailed => 'یہ ڈیوائس تبدیلی لاگو نہیں کر سکی';

  @override
  String get commandBonusTime => 'اضافی وقت';

  @override
  String get commandWindDown => 'سونے کی تیاری';

  @override
  String get commandLocateNow => 'ابھی مقام معلوم کریں';

  @override
  String get commandRulesUpdated => 'قواعد کی اپ ڈیٹ';

  @override
  String get commandConsentGranted => 'رضامندی دے دی گئی';

  @override
  String get commandConsentRevoked => 'رضامندی واپس لے لی گئی';

  @override
  String get statusConfirmed => 'ڈیوائس نے تصدیق کر دی';

  @override
  String get statusDelivered => 'پہنچ گیا — ڈیوائس کی تصدیق کا انتظار ہے';

  @override
  String get statusFailed => 'ڈیوائس پر عمل نہیں ہو سکا';

  @override
  String get statusExpired => 'پہنچنے سے پہلے میعاد ختم ہو گئی';

  @override
  String get statusPending => 'زیرِ التوا — ڈیوائس کا انتظار ہے';

  @override
  String get alertsTitle => 'الرٹس';

  @override
  String get noAlertsYet => 'ابھی کوئی الرٹ نہیں ہے';

  @override
  String get alertsMarkAllRead => 'سب کو پڑھا ہوا نشان زد کریں';

  @override
  String alertsMarkAllReadFor(String name) {
    return '$name کے تمام الرٹس کو پڑھا ہوا نشان زد کریں';
  }

  @override
  String get alertsDismissAll => 'سب ہٹائیں';

  @override
  String alertsDismissAllFor(String name) {
    return '$name کے تمام الرٹس ہٹائیں';
  }

  @override
  String alertsMarkedRead(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count الرٹس پڑھے ہوئے نشان زد ہو گئے',
      one: '1 الرٹ پڑھا ہوا نشان زد ہو گیا',
      zero: 'کوئی الرٹ پڑھا ہوا نشان زد نہیں ہوا',
    );
    return '$_temp0';
  }

  @override
  String alertsDismissed(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count الرٹس ہٹا دیے گئے',
      one: '1 الرٹ ہٹا دیا گیا',
      zero: 'کوئی الرٹ نہیں ہٹایا گیا',
    );
    return '$_temp0';
  }

  @override
  String get loadMore => 'مزید لوڈ کریں';

  @override
  String get acknowledgeFailed =>
      'الرٹ ہٹایا نہیں جا سکا۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String categoryLabel(String category) {
    return 'زمرہ: $category';
  }

  @override
  String severityLabel(String severity) {
    return 'شدت: $severity';
  }

  @override
  String timeLabel(String time) {
    return 'وقت: $time';
  }

  @override
  String get allowAction => 'اجازت دیں';

  @override
  String get blockThisApp => 'اس ایپ کو بلاک کریں';

  @override
  String get appBlockedSnack => 'ایپ بلاک کر دی گئی';

  @override
  String get blockFailed =>
      'ایپ بلاک نہیں کی جا سکی۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get severityCritical => 'شدید';

  @override
  String get severityWarning => 'انتباہ';

  @override
  String get severityInfo => 'معلومات';

  @override
  String get alertCategoryWebThreat => 'بلاک شدہ ویب سائٹ';

  @override
  String get alertCategoryAppBlocked => 'بلاک شدہ ایپ';

  @override
  String get alertCategoryScreenTime => 'اسکرین ٹائم';

  @override
  String get alertCategoryGeofence => 'مقامات';

  @override
  String get alertCategorySos => 'SOS';

  @override
  String get alertCategoryAiConcern => 'تشویشناک مواد';

  @override
  String get alertCategoryCyberbullying => 'ہراسانی';

  @override
  String get alertCategorySelfHarm => 'خود کو نقصان پہنچانا';

  @override
  String get alertCategoryGrooming => 'آن لائن ورغلانا';

  @override
  String get alertCategoryTamper => 'تحفظ';

  @override
  String get alertCategoryVpnDetected => 'VPN';

  @override
  String get alertCategoryInstallRequest => 'نئی ایپ انسٹال ہوئی';

  @override
  String get alertCategoryUnknownContact => 'نامعلوم رابطہ';

  @override
  String get tabScreenTime => 'اسکرین ٹائم';

  @override
  String get tabWebFilter => 'ویب فلٹر';

  @override
  String get tabRoutines => 'روٹینز';

  @override
  String dailyLimit(int minutes) {
    return 'روزانہ حد: $minutes منٹ';
  }

  @override
  String weekendLimit(int minutes) {
    return 'ویک اینڈ کی حد: $minutes منٹ';
  }

  @override
  String get bedtime => 'سونے کا وقت';

  @override
  String get starts => 'شروع';

  @override
  String get ends => 'اختتام';

  @override
  String get schoolHours => 'اسکول کے اوقات';

  @override
  String blockedNowBy(String reason, String time) {
    return '$reason کی وجہ سے ابھی بلاک ہے ($time تک)';
  }

  @override
  String get weekdayMon => 'پیر';

  @override
  String get weekdayTue => 'منگل';

  @override
  String get weekdayWed => 'بدھ';

  @override
  String get weekdayThu => 'جمعرات';

  @override
  String get weekdayFri => 'جمعہ';

  @override
  String get weekdaySat => 'ہفتہ';

  @override
  String get weekdaySun => 'اتوار';

  @override
  String get recommendedProtection => 'تجویز کردہ تحفظ';

  @override
  String get recommendedProtectionSubtitle =>
      'تمام 13 تجویز کردہ زمرے بلاک کریں';

  @override
  String get disablingRecommended =>
      'تجویز کردہ زمروں کو بند کرنے سے تحفظ کم ہو جاتا ہے۔ کیا آپ جاری رکھنا چاہتے ہیں؟';

  @override
  String get blockedCategories => 'بلاک شدہ زمرے';

  @override
  String get categoryPornography => 'فحش مواد';

  @override
  String get categoryGambling => 'جوا';

  @override
  String get categoryDrugs => 'منشیات';

  @override
  String get categoryViolence => 'تشدد';

  @override
  String get categoryWeapons => 'ہتھیار';

  @override
  String get categoryHate => 'نفرت انگیز کلام';

  @override
  String get categorySelfHarm => 'خود کو نقصان پہنچانا';

  @override
  String get categoryDating => 'ڈیٹنگ';

  @override
  String get categorySocialMediaNsfw => 'بالغوں کا سوشل میڈیا';

  @override
  String get categoryChatRandom => 'بے ترتیب چیٹ';

  @override
  String get categoryProxiesVpn => 'پراکسیز اور VPN';

  @override
  String get categoryWarez => 'پائریسی';

  @override
  String get categoryAiChatbots => 'AI چیٹ بوٹس';

  @override
  String get categoryLgbt => 'LGBT';

  @override
  String get categorySocialMedia => 'سوشل میڈیا';

  @override
  String get categoryChat => 'چیٹ';

  @override
  String get allowedDomainsLabel => 'اجازت یافتہ ڈومینز (کوما سے الگ)';

  @override
  String get blockedDomainsLabel => 'بلاک شدہ ڈومینز (کوما سے الگ)';

  @override
  String get enforceSafeSearch => 'محفوظ تلاش لازمی کریں';

  @override
  String get youtubeRestrictedMode => 'YouTube محدود موڈ';

  @override
  String get youtubeRestrictedDesc =>
      'زیادہ تر بالغ ویڈیوز کو چھپاتا ہے۔ YouTube کا اپنا فلٹر کچھ ویڈیوز چھوڑ دیتا ہے، اس لیے یقینی تحفظ کے لیے YouTube کو بلاک کریں یا ایپس میں وقت کی حد مقرر کریں۔';

  @override
  String get strict => 'سخت';

  @override
  String get moderate => 'معتدل';

  @override
  String get off => 'بند';

  @override
  String get alwaysAllowed => 'ہمیشہ اجازت یافتہ';

  @override
  String get alwaysAllowedDesc =>
      'یہ ایپس سونے کے وقت، اسکول کے اوقات، وقفے اور روٹینز کے دوران کھلی رہتی ہیں۔';

  @override
  String get addPaymentApp => 'ادائیگی کی ایپ شامل کریں';

  @override
  String get bedtimeBlocksPayments =>
      'سونے کا وقت ادائیگی کی ایپس جیسے Samsung Pay یا Google Wallet کو بھی بلاک کر دیتا ہے۔ اگر آپ کے خاندان کو رات میں کسی کی ضرورت ہو تو اسے نیچے «ہمیشہ اجازت یافتہ» میں شامل کریں۔';

  @override
  String get noAlwaysAllowedApps => 'ابھی کوئی ہمیشہ اجازت یافتہ ایپ نہیں ہے';

  @override
  String get addApp => 'ایپ شامل کریں';

  @override
  String get addAppRule => 'ایپ کا قاعدہ شامل کریں';

  @override
  String get chooseInstalledApp => 'بچے کی ایپس میں سے منتخب کریں';

  @override
  String get installedAppsTitle => 'انسٹال شدہ ایپس';

  @override
  String get searchApps => 'ایپس تلاش کریں';

  @override
  String get showSystemApps => 'سسٹم ایپس دکھائیں';

  @override
  String get alreadyRuled => 'قاعدہ پہلے سے موجود ہے';

  @override
  String get essentialAppRow =>
      'ہمیشہ اجازت یافتہ (کالز اور تحفظ کے لیے ضروری)';

  @override
  String get installedAppsEmpty => 'ابھی تک کوئی ایپ رپورٹ نہیں ہوئی';

  @override
  String get installedAppsEmptyHint =>
      'یہ فہرست بچے کی ڈیوائس کے اگلے چیک ان کے بعد ظاہر ہوگی (زیادہ سے زیادہ 15 منٹ میں)۔';

  @override
  String get appInfoOffTitle => 'ایپس اور اسکرین ٹائم موصول نہیں ہو رہے';

  @override
  String get appInfoOffBody =>
      'آپ کے بچے کا فون یہ معلومات نہیں بھیج رہا۔ انہیں آن کرنے کے لیے، اس فون پر OSRA Kids کھولیں اور سیٹ اپ مکمل کریں۔ اس کے لیے والدین کا PIN ضروری ہے۔ آپ کے مقرر کردہ قواعد اب بھی کام کر رہے ہیں۔';

  @override
  String get appInfoOffOlderList =>
      'یہاں دکھائی گئی ایپس اس وقت کی ہیں جب فہرست آخری بار بھیجی گئی تھی، اس لیے ممکن ہے کہ یہ پرانی ہوں۔';

  @override
  String get appPickerIosEmptyTitle => 'ابھی کوئی ایپ منتخب نہیں کی گئی';

  @override
  String appPickerIosEmptyBody(Object child) {
    return '$child کے iPhone پر OSRA Kids کھولیں اور وہ ایپس منتخب کریں جنہیں آپ منظم کرنا چاہتے ہیں۔ وہ یہاں ظاہر ہوں گی۔';
  }

  @override
  String get installedAppsNoMatch =>
      'آپ کی تلاش سے کوئی ایپ مطابقت نہیں رکھتی۔';

  @override
  String get installedAppsLoadFailed =>
      'انسٹال شدہ ایپس لوڈ نہیں ہو سکیں۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get appNoLongerInstalled => 'ایپ اب انسٹال نہیں ہے';

  @override
  String get appNoLongerInstalledRemove => 'ایپ اب انسٹال نہیں ہے۔ ہٹائیں';

  @override
  String get appNamePending => 'نام ابھی دستیاب نہیں ہے';

  @override
  String get appNamePendingRemove => 'نام ابھی دستیاب نہیں ہے۔ ہٹائیں';

  @override
  String installedAppsTruncated(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'پہلی $count ایپس دکھائی جا رہی ہیں۔',
      one: 'پہلی 1 ایپ دکھائی جا رہی ہے۔',
    );
    return '$_temp0';
  }

  @override
  String get addAlwaysAllowedTitle => 'ہمیشہ اجازت یافتہ ایپ شامل کریں';

  @override
  String get appNameLabel => 'ایپ کا نام';

  @override
  String get packageIdLabel => 'پیکیج ID (مثلاً com.example.app)';

  @override
  String get limitPerDayLabel => 'حد (منٹ/دن)';

  @override
  String get addRoutine => 'روٹین شامل کریں';

  @override
  String get editRoutine => 'روٹین میں ترمیم کریں';

  @override
  String get nameLabel => 'نام';

  @override
  String startTimeButton(String time) {
    return 'شروع $time';
  }

  @override
  String endTimeButton(String time) {
    return 'اختتام $time';
  }

  @override
  String get blockedAppsLabel => 'بلاک شدہ ایپس (کوما سے الگ)';

  @override
  String get allowedAppsLabel => 'اجازت یافتہ ایپس (کوما سے الگ)';

  @override
  String get rulesSaved => 'قواعد محفوظ ہو گئے';

  @override
  String get reportsTitle => 'رپورٹس';

  @override
  String get screenTimeWebHistoryTooltip => 'اسکرین ٹائم اور ویب ہسٹری';

  @override
  String get sevenDays => '7 دن';

  @override
  String get thirtyDays => '30 دن';

  @override
  String get reportLoadFailed =>
      'رپورٹ لوڈ نہیں ہو سکی۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String noActivityDays(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'گزشتہ $days دنوں میں کوئی سرگرمی ریکارڈ نہیں ہوئی',
      one: 'گزشتہ 1 دن میں کوئی سرگرمی ریکارڈ نہیں ہوئی',
    );
    return '$_temp0';
  }

  @override
  String get appUsage => 'ایپ کا استعمال';

  @override
  String totalAverage(int total, int avg) {
    return 'کل $total منٹ · اوسط $avg منٹ/دن';
  }

  @override
  String chartLegendRow(String app, int minutes) {
    return '$app: $minutes منٹ';
  }

  @override
  String get noAppUsage => 'ایپ کا کوئی استعمال ریکارڈ نہیں ہوا';

  @override
  String get noPerAppBreakdown => 'ہر ایپ کا الگ استعمال دستیاب نہیں ہے';

  @override
  String get webSection => 'ویب';

  @override
  String urlVisits(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count ویب سائٹ وزٹس',
      one: '1 ویب سائٹ وزٹ',
      zero: 'ویب سائٹ کا کوئی وزٹ نہیں',
    );
    return '$_temp0';
  }

  @override
  String get noBlockedDomains => 'کوئی بلاک شدہ ڈومین نہیں';

  @override
  String blockedTimes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count بار بلاک ہوا',
      one: '1 بار بلاک ہوا',
    );
    return '$_temp0';
  }

  @override
  String get safeSearchForced => 'YouTube تلاش پر محفوظ تلاش لازمی ہے';

  @override
  String get restrictedModeNote =>
      'محدود موڈ کے لیے بچے کے کمپیوٹر پر HTTPS معائنہ درکار ہے (گائیڈ دیکھیں)';

  @override
  String get socialAndCommunication => 'سوشل اور مواصلات';

  @override
  String socialConcerns(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count سماجی خدشات',
      one: '1 سماجی خدشہ',
      zero: 'کوئی سماجی خدشہ نہیں',
    );
    return '$_temp0';
  }

  @override
  String callsCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count کالز',
      one: '1 کال',
      zero: 'کوئی کال نہیں',
    );
    return '$_temp0';
  }

  @override
  String smsCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count SMS',
      one: '1 SMS',
      zero: 'کوئی SMS نہیں',
    );
    return '$_temp0';
  }

  @override
  String get screenTimeWebTitle => 'اسکرین ٹائم اور ویب';

  @override
  String daysShort(int days) {
    return '$days دن';
  }

  @override
  String get couldNotLoadScreenTime =>
      'اسکرین ٹائم لوڈ نہیں ہو سکا۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String noScreenTimeData(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'گزشتہ $days دنوں کا کوئی اسکرین ٹائم ڈیٹا نہیں ہے',
      one: 'گزشتہ 1 دن کا کوئی اسکرین ٹائم ڈیٹا نہیں ہے',
    );
    return '$_temp0';
  }

  @override
  String noScreenTimeRecorded(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'گزشتہ $days دنوں میں کوئی اسکرین ٹائم ریکارڈ نہیں ہوا',
      one: 'گزشتہ 1 دن میں کوئی اسکرین ٹائم ریکارڈ نہیں ہوا',
    );
    return '$_temp0';
  }

  @override
  String totalOverDays(int total, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count دنوں',
      one: '1 دن',
    );
    return 'کل $total منٹ، $_temp0 میں';
  }

  @override
  String fewerDaysReturned(int returned, int requested) {
    return 'درخواست کردہ $requested دنوں میں سے صرف $returned دن کا ڈیٹا موصول ہوا؛ یہی دن دکھائے جا رہے ہیں۔';
  }

  @override
  String get dayByDay => 'روزانہ کے حساب سے';

  @override
  String get browsingHistory => 'براؤزنگ ہسٹری';

  @override
  String get blockedOnly => 'صرف بلاک شدہ';

  @override
  String get showLabel => 'دکھائیں';

  @override
  String get couldNotLoadBrowsing =>
      'براؤزنگ ہسٹری لوڈ نہیں ہو سکی۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String noBlockedSites(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'گزشتہ $days دنوں میں کوئی ویب سائٹ بلاک نہیں ہوئی',
      one: 'گزشتہ 1 دن میں کوئی ویب سائٹ بلاک نہیں ہوئی',
    );
    return '$_temp0';
  }

  @override
  String noBrowsingHistory(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'گزشتہ $days دنوں کی کوئی براؤزنگ ہسٹری نہیں ہے',
      one: 'گزشتہ 1 دن کی کوئی براؤزنگ ہسٹری نہیں ہے',
    );
    return '$_temp0';
  }

  @override
  String showingLatestVisits(int limit) {
    return 'تازہ ترین $limit وزٹس دکھائے جا رہے ہیں — مزید دیکھنے کے لیے حد بڑھائیں۔';
  }

  @override
  String get blocked => 'بلاک شدہ';

  @override
  String get allowed => 'اجازت یافتہ';

  @override
  String dayTooltip(String date, int minutes) {
    return '$date: $minutes منٹ';
  }

  @override
  String get scanQr => 'بچے کی OSRA Kids ایپ سے یہ QR کوڈ اسکین کریں۔';

  @override
  String get typeSixDigit =>
      'اگر کیمرا اسکین نہ کر سکے تو نیچے دیا گیا 6 ہندسوں کا کوڈ بچے کی ڈیوائس پر درج کریں۔';

  @override
  String get codeExpired => 'کوڈ کی میعاد ختم ہو گئی';

  @override
  String get generateNewCode =>
      'جوڑنے کا عمل جاری رکھنے کے لیے نیا کوڈ بنائیں۔';

  @override
  String pairingQrSemantics(String code) {
    return '$code کے لیے جوڑنے کا QR کوڈ';
  }

  @override
  String expiresIn(String time) {
    return '$time میں میعاد ختم ہوگی';
  }

  @override
  String get regenerate => 'دوبارہ بنائیں';

  @override
  String get copyCode => 'کوڈ کاپی کریں';

  @override
  String get codeCopied => 'کوڈ کاپی ہو گیا';

  @override
  String codeWorksOnce(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other:
          'یہ کوڈ صرف ایک بار کام کرتا ہے اور $minutes منٹ بعد اس کی میعاد ختم ہو جاتی ہے۔',
      one:
          'یہ کوڈ صرف ایک بار کام کرتا ہے اور 1 منٹ بعد اس کی میعاد ختم ہو جاتی ہے۔',
    );
    return '$_temp0';
  }

  @override
  String get pairCodeError =>
      'سرور نے قابلِ استعمال جوڑنے کا کوڈ نہیں بھیجا۔ «دوبارہ بنائیں» آزمائیں۔';

  @override
  String get pairCreateError =>
      'جوڑنے کا کوڈ نہیں بنایا جا سکا۔ کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get pairConsentError =>
      'جوڑنے کا کوڈ بنانے سے پہلے سرور کو اس بچے کے لیے والدین کی رضامندی درکار ہے۔ واپس جائیں اور بچے کو دوبارہ شامل کریں، پھر دوبارہ کوشش کریں۔';

  @override
  String get pairClaimTitle => 'ایک ڈیوائس شامل ہونے کی درخواست کر رہی ہے';

  @override
  String pairClaimBody(String device) {
    return '$device کے ساتھ جڑنے کی درخواست ہے۔ صرف تب اجازت دیں جب یہ ڈیوائس آپ کے سامنے موجود ہو۔';
  }

  @override
  String get pairClaimDeny => 'مسترد کریں';

  @override
  String get pairClaimAllowed =>
      'اجازت دے دی گئی۔ فون جڑنے کا عمل مکمل کر رہا ہے…';

  @override
  String pairClaimPaired(String device) {
    return '$device جڑ گیا ہے۔';
  }

  @override
  String get pairClaimDenied =>
      'انکار کر دیا گیا۔ فون جوڑنے کے لیے نیا کوڈ بنائیں۔';

  @override
  String get pairClaimError => 'یہ عمل مکمل نہیں ہو سکا۔ دوبارہ کوشش کریں۔';

  @override
  String get pairClaimDataCleared =>
      'اس فون پر OSRA Kids کا ڈیٹا صاف کر دیا گیا تھا، اس لیے اس کا تحفظ ختم ہو گیا۔ صرف تب اجازت دیں جب آپ کو اس کی توقع تھی۔';

  @override
  String get appearanceTitle => 'ظاہری شکل';

  @override
  String get themeLabel => 'تھیم';

  @override
  String get appearanceDesc =>
      'سسٹم اس ڈیوائس کی پیروی کرتا ہے۔ لائٹ یا ڈارک صرف OSRA کے لیے اسے تبدیل کر دیتا ہے۔';

  @override
  String followingDevice(String mode) {
    return 'ڈیوائس کی پیروی جاری ہے (فی الحال $mode)۔';
  }

  @override
  String get lightAlwaysOn => 'لائٹ تھیم ہمیشہ فعال ہے۔';

  @override
  String get darkAlwaysOn => 'ڈارک تھیم ہمیشہ فعال ہے۔';

  @override
  String get languageLabel => 'زبان';

  @override
  String get languageDesc =>
      'سسٹم اس ڈیوائس کی زبان استعمال کرتا ہے۔ صرف OSRA میں زبان بدلنے کے لیے کوئی زبان منتخب کریں۔';

  @override
  String followingLanguage(String language) {
    return 'ڈیوائس کی پیروی جاری ہے (فی الحال $language)۔';
  }

  @override
  String get englishAlwaysOn => 'انگریزی ہمیشہ فعال ہے۔';

  @override
  String get arabicAlwaysOn => 'عربی ہمیشہ فعال ہے۔';

  @override
  String get monitoring => 'نگرانی';

  @override
  String get monitoringSaved => 'نگرانی محفوظ ہو گئی';

  @override
  String get saveFailed =>
      'تبدیلیاں محفوظ نہیں ہو سکیں۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get saveFailedServer =>
      'آپ کی تبدیلیاں محفوظ نہیں ہو سکیں۔ آپ کی تبدیلیاں اب بھی یہاں موجود ہیں — دوبارہ کوشش کریں۔';

  @override
  String unsentChildPause(String child) {
    return '$child کے لیے انٹرنیٹ روکا نہیں جا سکا۔';
  }

  @override
  String unsentChildResume(String child) {
    return '$child کے لیے انٹرنیٹ بحال نہیں ہو سکا۔';
  }

  @override
  String unsavedChildChange(String child) {
    return '$child کے لیے آپ کی تبدیلی محفوظ نہیں ہو سکی۔';
  }

  @override
  String get unsavedChildChangeOpen => 'کھولیں';

  @override
  String get saveMonitoring => 'نگرانی محفوظ کریں';

  @override
  String get concerns => 'خدشات';

  @override
  String get flagVoteQuestion => 'کیا OSRA نے اسے نشان زد کر کے درست کیا؟';

  @override
  String get flagVoteConcerning => 'تشویشناک';

  @override
  String get flagVoteNotConcerning => 'تشویشناک نہیں';

  @override
  String get flagVoteHelp =>
      'آپ کا جواب OSRA کو پیغامات بہتر طریقے سے جانچنے میں مدد دیتا ہے۔';

  @override
  String get ownerPresenceBody =>
      'اپنے خاندان کی سیٹنگز میں تبدیلیاں محفوظ کرنے کے لیے فون کا لاک کھولیں۔';

  @override
  String get ownerPresenceCancelled =>
      'کوئی تبدیلی نہیں کی گئی۔ محفوظ کرنے کے لیے اپنی شناخت کی تصدیق کریں۔';

  @override
  String get ownerPresenceNoLockTitle => 'پہلے اسکرین لاک سیٹ کریں';

  @override
  String get ownerPresenceNoLockBody =>
      'آپ کے خاندان کی سیٹنگز کو محفوظ رکھنے کے لیے، OSRA اس فون کا لاک کھولنے کے بعد ہی تبدیلیاں محفوظ کرتا ہے۔ سیٹنگز میں PIN، پیٹرن، فنگر پرنٹ یا فیس ان لاک شامل کریں، پھر واپس آئیں۔';

  @override
  String get flagVoteThanks => 'شکریہ، نوٹ کر لیا گیا';

  @override
  String get socialMuteSenderMuted =>
      'اس بھیجنے والے کے بار بار آنے والے متنی پیغامات کی اطلاعیں خاموش کر دی گئی ہیں۔';

  @override
  String get socialMuteTemplateSuppressed =>
      'اس بھیجنے والے کے اس سے ملتے جلتے پیغامات کی اطلاعیں 7 دن کے لیے خاموش کر دی گئی ہیں۔';

  @override
  String get socialMuteNone =>
      'شکریہ، آپ کا جواب محفوظ ہو گیا ہے۔ کوئی اطلاع خاموش نہیں کی گئی۔';

  @override
  String flagVoteBy(String name, String vote) {
    return '$name: $vote';
  }

  @override
  String get flagVoteA11yConcerning => 'تشویشناک نشان زد کریں';

  @override
  String get flagVoteA11yNotConcerning => 'غیر تشویشناک نشان زد کریں';

  @override
  String get flagVoteClear => 'رائے ہٹائیں';

  @override
  String get flagVoteCleared => 'رائے ہٹا دی گئی';

  @override
  String get flagVoteA11yClear => 'اس پیغام پر اپنی رائے ہٹائیں';

  @override
  String get vaultTrustCopy =>
      'اقتباسات انکرپٹ شدہ کنکشن کے ذریعے منتقل ہوتے ہیں اور OSRA کے سرورز پر انکرپٹ شدہ حالت میں محفوظ رہتے ہیں۔';

  @override
  String get noConcernsDetected => 'کوئی خدشہ نہیں ملا';

  @override
  String get unknownContact => 'نامعلوم رابطہ';

  @override
  String get unknownApp => 'نامعلوم ایپ';

  @override
  String get noPreviewAvailable => 'کوئی پیش منظر دستیاب نہیں';

  @override
  String get viewInDecryptionVault => 'تفصیلات دیکھیں';

  @override
  String get socialMessage => 'سوشل پیغام';

  @override
  String get callsAndTexts => 'فون کالز اور پیغامات';

  @override
  String get iosNoCallMonitoring =>
      'iOS فون کالز یا ٹیکسٹ پیغامات کی نگرانی کی سہولت نہیں دیتا۔';

  @override
  String get noCallsOrTexts => 'ابھی تک کوئی فون کال یا پیغام نہیں';

  @override
  String get activityLockRow => 'ڈیوائس لاک ہے';

  @override
  String activityLockRowDetail(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'لاک اسکرین $count بار ظاہر ہوئی',
      one: 'لاک اسکرین 1 بار ظاہر ہوئی',
      zero: 'لاک اسکرین ظاہر نہیں ہوئی',
    );
    return '$_temp0';
  }

  @override
  String get unknownNumber => 'نامعلوم نمبر';

  @override
  String get trustedContacts => 'قابلِ اعتماد رابطے';

  @override
  String get trustedContactsDesc =>
      'یہاں موجود نمبرز پر کبھی سماجی خدشات ظاہر نہیں ہوتے۔';

  @override
  String get phoneNumberLabel => 'فون نمبر';

  @override
  String get saveAllowlist => 'اجازت کی فہرست محفوظ کریں';

  @override
  String get allowlistSaved => 'اجازت کی فہرست محفوظ ہو گئی';

  @override
  String get relativeJustNow => 'ابھی';

  @override
  String relativeMinutesAgo(int count) {
    return '$count منٹ پہلے';
  }

  @override
  String relativeHoursAgo(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count گھنٹے پہلے',
      one: '1 گھنٹہ پہلے',
    );
    return '$_temp0';
  }

  @override
  String alertChildLabel(String name) {
    return 'بچہ: $name';
  }

  @override
  String relativeOverHoursAgo(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count گھنٹوں سے زیادہ پہلے',
      one: '1 گھنٹے سے زیادہ پہلے',
    );
    return '$_temp0';
  }

  @override
  String relativeDaysAgo(int count) {
    return '$count دن پہلے';
  }

  @override
  String get decryptedVaultContent => 'پیغام';

  @override
  String get encryptedFamilyVault => 'انکرپٹ شدہ حالت میں محفوظ';

  @override
  String get decryptedContent => 'اقتباس';

  @override
  String get copy => 'کاپی کریں';

  @override
  String get contentCopied => 'مواد کلپ بورڈ پر کاپی ہو گیا';

  @override
  String get noPreviewContent => 'کوئی پیش منظر مواد دستیاب نہیں';

  @override
  String get detectedConcernTypes => 'پائے گئے خدشات کی اقسام';

  @override
  String get commandDeliveryTitle => 'کمانڈ کی ترسیل';

  @override
  String get couldNotLoadChild => 'اس بچے کا ڈیٹا لوڈ نہیں ہو سکا';

  @override
  String get noDevicesForChild => 'اس بچے کے لیے کوئی ڈیوائس رجسٹرڈ نہیں ہے';

  @override
  String get deliveryExplanation =>
      'کمانڈ کی تصدیق صرف تب ہوتی ہے جب بچے کی ڈیوائس جواب بھیجے۔ «پہنچ گیا» کا مطلب ہے کہ ڈیوائس نے اسے وصول کر لیا ہے؛ ابھی اس کے چلنے کی تصدیق نہیں ہوئی۔';

  @override
  String get couldNotLoadCommandHistory =>
      'کمانڈ ہسٹری لوڈ نہیں ہو سکی۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String createdEvent(String time) {
    return 'بنایا گیا $time';
  }

  @override
  String deliveredEvent(String time) {
    return 'پہنچ گیا $time';
  }

  @override
  String confirmedEvent(String time) {
    return 'تصدیق ہو گئی $time';
  }

  @override
  String get mfaMenu => 'دو مرحلہ توثیق';

  @override
  String get mfaSettingsTitle => 'دو مرحلہ توثیق';

  @override
  String get mfaStatusOn => 'فعال';

  @override
  String get mfaStatusOff => 'بند';

  @override
  String get mfaSettingsStatusOn => 'دو مرحلہ توثیق فعال ہے۔';

  @override
  String get mfaSettingsStatusOff => 'دو مرحلہ توثیق بند ہے۔';

  @override
  String get mfaSettingsExplanation =>
      'اس کے فعال ہونے پر سائن ان کرنے کے لیے آپ کے پاس ورڈ کے ساتھ آپ کی توثیق کار ایپ کے کوڈ کی بھی ضرورت ہوتی ہے۔';

  @override
  String get mfaSetupAuthenticator => 'توثیق کار سیٹ اپ کریں';

  @override
  String get mfaReplaceAuthenticator => 'توثیق کار تبدیل کریں';

  @override
  String get mfaRecoveryCodesTitle => 'ریکوری کوڈز';

  @override
  String get mfaRecoveryCodesExplanation =>
      'دس ایک بار استعمال ہونے والے کوڈز۔ اگر آپ کی توثیق کار ایپ کھو جائے تو ہر کوڈ سے آپ ایک بار سائن ان کر سکتے ہیں۔';

  @override
  String get mfaRegenerateCodes => 'نئے ریکوری کوڈز بنائیں';

  @override
  String get mfaRegenerateWarning =>
      'نئے کوڈز بنانے سے پرانے کوڈز تبدیل ہو جاتے ہیں۔ پرانے کوڈز فوراً کام کرنا بند کر دیتے ہیں۔';

  @override
  String get mfaSessionNotice =>
      'دو مرحلہ توثیق فعال ہونے پر آپ کا سیشن ختم ہو گیا۔ اپنے نئے توثیق کار کے ساتھ دوبارہ سائن ان کریں۔';

  @override
  String get forgotPasswordLink => 'پاس ورڈ بھول گئے؟';

  @override
  String get forgotPasswordTitle => 'اپنا پاس ورڈ ری سیٹ کریں';

  @override
  String get forgotPasswordIntro =>
      'اپنے اکاؤنٹ کا ای میل درج کریں۔ ہم آپ کو نیا پاس ورڈ منتخب کرنے کے لیے ایک لنک بھیجیں گے۔ یہ لنک 15 منٹ تک کارآمد رہتا ہے۔';

  @override
  String get forgotPasswordSubmit => 'لنک بھیجیں';

  @override
  String get forgotPasswordSent =>
      'اگر اس ای میل پر کوئی اکاؤنٹ موجود ہے تو نیا پاس ورڈ منتخب کرنے کا لنک بھیجا جا رہا ہے۔ اپنا ان باکس اور اسپام فولڈر چیک کریں۔';

  @override
  String get forgotPasswordBackToSignIn => 'سائن ان پر واپس جائیں';

  @override
  String get forgotPasswordEmailRequired => 'اپنا ای میل درج کریں۔';

  @override
  String get forgotPasswordInvalidEmail =>
      'ای میل ایڈریس چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get forgotPasswordUnavailable =>
      'ہم ابھی لنک نہیں بھیج سکے۔ ایک منٹ بعد دوبارہ کوشش کریں۔';

  @override
  String get forgotPasswordNetwork =>
      'OSRA سے رابطہ نہیں ہو سکا۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get mfaEnabledOtherDevicesSignedOut =>
      'دو مرحلہ توثیق فعال ہے۔ آپ کی دیگر ڈیوائسز سے سائن آؤٹ کر دیا گیا ہے۔';

  @override
  String get mfaReauthTitle => 'اپنی شناخت کی تصدیق کریں';

  @override
  String get mfaReauthCode => 'توثیق کار کوڈ';

  @override
  String get mfaReauthRequired =>
      'اپنا پاس ورڈ یا موجودہ توثیق کار کوڈ درج کریں۔';

  @override
  String get mfaReauthFailed => 'یہ پاس ورڈ یا کوڈ قبول نہیں کیا گیا۔';

  @override
  String get mfaReauthBoth => 'اپنا پاس ورڈ اور موجودہ توثیق کار کوڈ درج کریں۔';

  @override
  String get mfaReauthPasswordExplanation =>
      'نئے ریکوری کوڈز بنانے کے لیے اپنے اکاؤنٹ کا پاس ورڈ درج کریں۔';

  @override
  String get mfaReauthPasswordRequired => 'اپنا پاس ورڈ درج کریں۔';

  @override
  String get mfaReauthPasswordFailed => 'یہ پاس ورڈ قبول نہیں کیا گیا۔';

  @override
  String get mfaEnrollTitle => 'دو مرحلہ توثیق سیٹ اپ کریں';

  @override
  String get mfaEnrollIntro =>
      'اس کوڈ کو کسی توثیق کار ایپ سے اسکین کریں، پھر دکھایا گیا 6 ہندسوں کا کوڈ درج کریں۔';

  @override
  String get mfaEnrollManual => 'اسکین نہیں ہو رہا؟ ایپ میں یہ کلید درج کریں:';

  @override
  String get mfaSecretCopied => 'کلید کاپی ہو گئی';

  @override
  String get mfaSecretSemantics => 'توثیق کار سیٹ اپ کلید';

  @override
  String get mfaEnrollAfterRecovery =>
      'اس اکاؤنٹ کے لیے نیا توثیق کار سیٹ اپ کریں۔ جب تک آپ اس کی تصدیق نہیں کرتے، دو مرحلہ توثیق بند رہے گی۔';

  @override
  String get mfaCodeFieldLabel => '6 ہندسوں کا کوڈ';

  @override
  String get mfaVerify => 'دو مرحلہ توثیق فعال کریں';

  @override
  String get mfaVerifying => 'جانچ جاری ہے…';

  @override
  String get mfaInvalidCode =>
      'یہ کوڈ قبول نہیں کیا گیا۔ اپنے فون کا وقت چیک کریں اور اگلا کوڈ آزمائیں۔';

  @override
  String get mfaNotEnrolled => 'یہ سیٹ اپ اب کام نہیں کرتا۔ دوبارہ شروع کریں۔';

  @override
  String get mfaSessionError =>
      'آپ کا سیشن ختم ہو گیا۔ دوبارہ سائن ان کریں اور پھر کوشش کریں۔';

  @override
  String get mfaRecoveryExpired =>
      'بازیافت کا یہ سیشن ختم ہو گیا ہے۔ بازیافت دوبارہ شروع کریں۔';

  @override
  String get mfaTooManyAttempts =>
      'بہت زیادہ کوششیں ہو گئیں۔ ایک منٹ انتظار کریں اور دوبارہ کوشش کریں۔';

  @override
  String get mfaNetworkError =>
      'OSRA سے رابطہ نہیں ہو سکا۔ اپنا انٹرنیٹ کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get mfaRequestFailed => 'یہ عمل کامیاب نہیں ہوا۔ دوبارہ کوشش کریں۔';

  @override
  String get mfaEnrollError => 'توثیق کار کلید نہیں بن سکی۔ دوبارہ کوشش کریں۔';

  @override
  String get mfaNoRecoveryCodes =>
      'سرور نے بازیافتی کوڈز نہیں بھیجے۔ اس اسکرین سے نکلنے سے پہلے دوبارہ کوشش کریں۔';

  @override
  String get mfaCodesTitle => 'اپنے بازیافتی کوڈز محفوظ کریں';

  @override
  String get mfaCodesIntro =>
      'یہ 10 کوڈز دوبارہ نہیں دکھائے جائیں گے۔ انہیں لکھ لیں یا کسی محفوظ جگہ پر کاپی کر لیں۔';

  @override
  String get mfaCopyAllCodes => 'تمام کوڈز کاپی کریں';

  @override
  String get mfaCodesCopied => 'بازیافتی کوڈز کاپی ہو گئے';

  @override
  String get mfaCodesSavedCheckbox => 'میں نے یہ کوڈز محفوظ کر لیے ہیں';

  @override
  String get mfaCodesConfirm => 'میں نے یہ کوڈز محفوظ کر لیے ہیں';

  @override
  String get mfaCodesLeaveTitle => 'محفوظ کیے بغیر باہر نکلیں؟';

  @override
  String get mfaCodesLeaveBody =>
      'یہ کوڈز دوبارہ نہیں دکھائے جا سکتے۔ اگر آپ ابھی نکل جاتے ہیں تو آپ کو ترتیبات سے نیا سیٹ بنانا ہوگا۔';

  @override
  String get mfaCodesStay => 'یہیں رہیں';

  @override
  String get mfaCodesLeave => 'بہر حال نکلیں';

  @override
  String mfaCodesIssuedAt(String date) {
    return '$date کو بنایا گیا';
  }

  @override
  String mfaRecoveryCodeSemantics(int index) {
    return 'بازیافتی کوڈ $index';
  }

  @override
  String get mfaRecoveryLink => 'کیا توثیق کار کھو گیا؟';

  @override
  String get mfaRecoveryTitle => 'اپنا اکاؤنٹ بازیافت کریں';

  @override
  String get mfaRecoveryIntro =>
      'اس اکاؤنٹ کا ای میل، پاس ورڈ اور ایک غیر استعمال شدہ بازیافتی کوڈ درج کریں۔ اس سے دو مرحلہ توثیق بند ہو جائے گی تاکہ آپ اسے دوبارہ سیٹ اپ کر سکیں۔';

  @override
  String get mfaRecoveryCodeLabel => 'بازیافتی کوڈ';

  @override
  String get mfaRecoveryCodeHint => 'XXXX-XXXX-XXXX-XXXX';

  @override
  String get mfaRecoverySubmit => 'اکاؤنٹ بازیافت کریں';

  @override
  String get mfaRecoveryInvalid => 'ای میل، پاس ورڈ یا بازیافتی کوڈ غلط ہے۔';

  @override
  String get mfaRecoveryNoToken =>
      'سرور نے بازیافت کا سیشن فراہم نہیں کیا۔ دوبارہ کوشش کریں۔';

  @override
  String get mfaFieldsRequired => 'ای میل، پاس ورڈ اور بازیافتی کوڈ درج کریں۔';

  @override
  String get onboardingWelcomeTitle => 'OSRA میں خوش آمدید';

  @override
  String get onboardingWelcomeBody =>
      '3 آسان مراحل میں اپنے بچے کے لیے تحفظ سیٹ اپ کریں۔ اس میں تقریباً 5 منٹ لگتے ہیں۔';

  @override
  String get onboardingGetStarted => 'شروع کریں';

  @override
  String get onboardingSignInTitle => 'سائن ان کریں یا اکاؤنٹ بنائیں';

  @override
  String get onboardingSignInBody =>
      'یہ اکاؤنٹ آپ کے بچے کے تحفظ کو کنٹرول کرتا ہے۔ نیچے سائن ان کریں یا اپنا خاندانی اکاؤنٹ بنائیں۔';

  @override
  String get onboardingWrongPassword =>
      'ای میل یا پاس ورڈ غلط ہے۔ چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get onboardingInvalidMfaCode =>
      'یہ توثیقی کوڈ قبول نہیں کیا گیا۔ کوڈ چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get onboardingNoNetwork =>
      'OSRA سے رابطہ نہیں ہو سکا۔ اپنا انٹرنیٹ کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get onboardingChildTitle => 'اپنا بچہ شامل کریں';

  @override
  String get onboardingChildIntro =>
      'اپنے بچے کا نام اور تاریخِ پیدائش درج کریں۔ منتخب کریں کہ آپ نے والدین کی رضامندی کیسے دی — بچہ شامل کرنے سے پہلے سرور کو رضامندی درکار ہے۔';

  @override
  String get onboardingChildNameRequired => 'اپنے بچے کا نام درج کریں۔';

  @override
  String get onboardingAddChildContinue => 'بچہ شامل کریں اور جاری رکھیں';

  @override
  String get onboardingChildPrivacy =>
      'آپ کے بچے کا نام اور تاریخِ پیدائش OSRA کے سرورز پر محفوظ ہوتے ہیں۔ نام صرف تحفظ اور رپورٹس کے لیے استعمال ہوتا ہے۔ تاریخِ پیدائش صرف عمر کے اصول لاگو کرنے اور بچے کے بالغ ہونے پر تحفظ ختم کرنے کے لیے استعمال ہوتی ہے۔';

  @override
  String get onboardingExistingChildren =>
      'آپ کے اکاؤنٹ میں بچے پہلے سے شامل ہیں۔ ڈیوائس جوڑنے کے لیے جاری رکھیں۔';

  @override
  String get onboardingConsentRequired =>
      'سرور کو اس بچے کے لیے والدین کی رضامندی درکار ہے۔ رضامندی کی تفصیلات چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get onboardingOwnerOnly =>
      'صرف خاندان کا مالک ہی بچہ شامل کر سکتا ہے۔ مالک کے اکاؤنٹ سے سائن ان کریں یا مالک سے اس بچے کو شامل کرنے کا کہیں۔';

  @override
  String get onboardingChildInvalid =>
      'سرور اس بچے کو شامل نہیں کر سکا۔ نام اور تاریخِ پیدائش چیک کریں، پھر دوبارہ کوشش کریں۔';

  @override
  String get onboardingChildFailed =>
      'آپ کا بچہ شامل نہیں ہو سکا۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get onboardingLeaveTitle => 'سائن ان پر واپس جائیں؟';

  @override
  String get onboardingLeaveBody =>
      'آپ سائن آؤٹ ہو جائیں گے۔ جو کچھ آپ پہلے شامل کر چکے ہیں وہ آپ کے اکاؤنٹ میں محفوظ رہے گا۔';

  @override
  String get onboardingLeaveStay => 'یہیں رہیں';

  @override
  String get onboardingLeaveConfirm => 'سائن آؤٹ کریں';

  @override
  String get onboardingPairTitle => 'ان کی ڈیوائس جوڑیں';

  @override
  String onboardingPairIntro(String childName) {
    return '$childName کے فون پر OSRA Kids کھولیں اور کوڈ کے ساتھ جوڑیں منتخب کریں۔';
  }

  @override
  String get onboardingPairSteps =>
      'یہ QR کوڈ اسکین کریں، یا اگر کیمرا اسکین نہ کر سکے تو نیچے دیے گئے 6 ہندسے ٹائپ کریں۔ فون پکڑنے والے شخص کو اپنا پاس ورڈ دینے کی ضرورت نہیں ہے۔';

  @override
  String get onboardingPairConfirm => 'میرے بچے نے جوڑنے کا عمل مکمل کر لیا';

  @override
  String get onboardingPairWaiting =>
      'ابھی نہیں جڑا۔ اپنے بچے سے کہیں کہ اپنے فون پر عمل مکمل کرے، پھر دوبارہ ٹیپ کریں۔';

  @override
  String get onboardingPairCheckFailed =>
      'ابھی جوڑنے کی کیفیت چیک نہیں ہو سکی۔ اپنا کنکشن چیک کریں اور دوبارہ ٹیپ کریں۔';

  @override
  String get onboardingPairLater => 'بعد میں سیٹ اپ کریں';

  @override
  String get onboardingPairLaterNote =>
      'جب بھی فون تیار ہو آپ ڈیش بورڈ سے جوڑ سکتے ہیں۔ تحفظ جوڑنے کے بعد شروع ہوتا ہے۔';

  @override
  String pairingCodeSemantics(String code) {
    return 'جوڑنے کا کوڈ $code';
  }

  @override
  String get onboardingDoneStepTitle => 'سیٹ اپ';

  @override
  String get onboardingDoneTitle => 'سب کچھ تیار ہے';

  @override
  String get onboardingDoneBody =>
      'آپ کا بچہ شامل ہو گیا ہے اور ان کی ڈیوائس جڑ گئی ہے۔ ان کی صورتحال دیکھنے کے لیے ڈیش بورڈ کھولیں۔';

  @override
  String get onboardingDonePendingTitle => 'ایک مرحلہ باقی ہے';

  @override
  String get onboardingDonePendingBody =>
      'آپ کا بچہ شامل ہو گیا ہے، لیکن ان کا فون ابھی نہیں جڑا۔ آپ اسے کسی بھی وقت ڈیش بورڈ سے جوڑ سکتے ہیں۔';

  @override
  String get onboardingGoToDashboard => 'ڈیش بورڈ پر جائیں';

  @override
  String p06ProgressTitle(String childName) {
    return '$childName کی ڈیوائس کا سیٹ اپ مکمل کریں';
  }

  @override
  String p06ProgressCount(String confirmed, String total) {
    return '$total میں سے $confirmed کی تصدیق ہو گئی';
  }

  @override
  String get p06ConfirmedOnPhone => 'تصدیق شدہ';

  @override
  String get p06WaitingForPhone => 'انتظار میں';

  @override
  String get p06ShowMeHow => 'طریقہ دکھائیں';

  @override
  String p06GuideTitle(String childName) {
    return '$childName کی ڈیوائس پر یہ مراحل مکمل کریں';
  }

  @override
  String p06GuideBody(String childName) {
    return '$childName کی ڈیوائس پر OSRA Kids کھولیں اور وہاں ہر آئٹم کی اجازت دیں۔ جیسے جیسے ہر آئٹم کی تصدیق ہوگی یہ اسکرین خودکار طور پر اپ ڈیٹ ہو جائے گی۔';
  }

  @override
  String get p06BatteryWarning =>
      'بیٹری بچانے کے لیے یہ فون OSRA Kids کو روک سکتا ہے۔ OSRA Kids کو پس منظر میں چلنے کی اجازت دیں۔';

  @override
  String p06AdminWarning(String childName) {
    return 'اس کمپیوٹر پر $childName کا اکاؤنٹ ایڈمنسٹریٹر ہے، اس لیے وہ OSRA کو بند کر سکتا ہے۔ مکمل تحفظ کے لیے معیاری اکاؤنٹ استعمال کریں۔';
  }

  @override
  String get p06NotYetIphone => 'iPhone پر ابھی دستیاب نہیں ہے';

  @override
  String get onboardingFinishSetupTitle => 'سیٹ اپ مکمل کریں';

  @override
  String onboardingFinishSetupBody(String childName) {
    return 'تحفظ شروع کرنے کے لیے $childName کا فون جوڑیں۔';
  }

  @override
  String get onboardingPairNow => 'ابھی جوڑیں';

  @override
  String get consentRecordSummary => 'طریقہ، تاریخیں اور واپسی';

  @override
  String consentStatusSubtitle(String childName) {
    return '$childName کے لیے سرور پر کیا ریکارڈ موجود ہے۔';
  }

  @override
  String get consentStateActive => 'فعال';

  @override
  String get consentStateExpiring => 'جلد ختم ہو رہی ہے';

  @override
  String get consentStateExpired => 'مدت ختم';

  @override
  String get consentStateRevoked => 'واپس لی گئی';

  @override
  String get consentStateMismatch => 'غلط علاقہ';

  @override
  String get consentStateNone => 'رضامندی کا کوئی ریکارڈ نہیں';

  @override
  String get consentStateActiveDetail =>
      'اس ریکارڈ کے تحت نگرانی اور ڈیٹا اکٹھا کرنے کی اجازت ہے۔';

  @override
  String consentStateExpiringDetail(String date) {
    return 'اس ریکارڈ کی مدت $date کو ختم ہو رہی ہے۔ اگر رضامندی دوبارہ نہ دی گئی تو اس تاریخ کے بعد ڈیٹا اکٹھا کرنا اور الرٹس بند ہو جائیں گے۔';
  }

  @override
  String consentStateExpiredDetail(String date) {
    return 'اس ریکارڈ کی مدت $date کو ختم ہو گئی۔ دوبارہ رضامندی دینے تک نگرانی اور ڈیٹا اکٹھا کرنا بند ہے۔';
  }

  @override
  String consentStateRevokedDetail(String date) {
    return 'رضامندی $date کو واپس لی گئی۔ دوبارہ رضامندی دینے تک نگرانی اور ڈیٹا اکٹھا کرنا بند ہے۔';
  }

  @override
  String consentStateMismatchDetail(String record, String family) {
    return 'ریکارڈ کا قانونی دائرہ اختیار ($record) آپ کے خاندانی علاقے ($family) سے مطابقت نہیں رکھتا، اس لیے یہ نگرانی کی اجازت نہیں دے سکتا۔';
  }

  @override
  String get consentStateNoneDetail =>
      'اس بچے کے لیے والدین کی رضامندی کا کوئی ریکارڈ موجود نہیں۔ نگرانی اور ڈیٹا اکٹھا کرنے کے لیے فعال ریکارڈ ضروری ہے۔';

  @override
  String get consentJurisdictionLabel => 'دائرہ اختیار';

  @override
  String get consentGrantedLabel => 'منظوری کی تاریخ';

  @override
  String get consentExpiryLabel => 'اختتام کی تاریخ';

  @override
  String get consentNoExpiry => 'کوئی اختتامی تاریخ نہیں';

  @override
  String get consentThirdPartyLabel => 'فریق ثالث کے ساتھ اشتراک';

  @override
  String get consentSharingOn => 'چالو';

  @override
  String get consentSharingOff => 'بند';

  @override
  String get consentRevokedLabel => 'واپسی کی تاریخ';

  @override
  String get consentNotRevoked => 'واپس نہیں لی گئی';

  @override
  String get consentCurrentRecord => 'موجودہ ریکارڈ';

  @override
  String get consentHistorySection => 'سابقہ ریکارڈز';

  @override
  String consentHistoryGranted(String method, String date) {
    return '$method · $date کو دی گئی';
  }

  @override
  String consentHistoryRevoked(String date) {
    return '$date کو واپس لی گئی';
  }

  @override
  String consentHistoryExpired(String date) {
    return '$date کو مدت ختم';
  }

  @override
  String get consentHistoryActive => 'فعال';

  @override
  String get consentLoadFailed =>
      'رضامندی کا ریکارڈ لوڈ نہیں ہو سکا۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get consentGrantTitle => 'دوبارہ رضامندی دیں';

  @override
  String get consentGrantAction => 'رضامندی دیں';

  @override
  String get consentGrantNote =>
      'نیا رضامندی ریکارڈ بننے تک نگرانی بند رہتی ہے۔ دوبارہ رضامندی دینے سے اس بچے کی ڈیوائسز پر ڈیٹا اکٹھا کرنا پھر شروع ہو جاتا ہے۔';

  @override
  String consentGrantRegion(String region) {
    return 'آپ کے خاندان کے علاقے ($region) کے ساتھ ریکارڈ کیا گیا۔ کسی دوسرے علاقے کا ریکارڈ نگرانی کی اجازت نہیں دے سکتا۔';
  }

  @override
  String get consentGrantDone =>
      'رضامندی ریکارڈ ہو گئی۔ اس بچے کی ڈیوائسز پر نگرانی دوبارہ شروع ہو گئی ہے۔';

  @override
  String get consentGrantFailed =>
      'رضامندی ریکارڈ نہیں ہو سکی۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get consentGrantForbidden =>
      'صرف خاندان کا مالک ہی رضامندی دے سکتا ہے۔';

  @override
  String get consentGrantBusy => 'محفوظ ہو رہا ہے…';

  @override
  String get consentRenewTitle => 'رضامندی کی تجدید کریں';

  @override
  String get consentRenewNote =>
      'رضامندی جلد ختم ہو رہی ہے۔ ابھی تجدید کرنے سے نگرانی بغیر کسی وقفے کے جاری رہتی ہے۔';

  @override
  String get consentRegrantNotice =>
      'تصدیق کریں کہ آپ اس بچے کے والدین یا سرپرست ہیں۔';

  @override
  String get consentWithdrawAction => 'رضامندی واپس لیں';

  @override
  String get consentWithdrawOnlyOwner =>
      'صرف خاندان کا مالک ہی رضامندی واپس لے سکتا ہے۔';

  @override
  String get consentWithdrawUnavailable =>
      'واپس لینے کے لیے رضامندی کا کوئی فعال ریکارڈ موجود نہیں ہے۔';

  @override
  String get consentWithdrawNote =>
      'رضامندی واپس لینے سے نگرانی رک جاتی ہے۔ اس سے پہلے سے اکٹھا کیا گیا ڈیٹا حذف نہیں ہوتا۔';

  @override
  String get consentRevokeTitle => 'رضامندی واپس لیں؟';

  @override
  String consentRevokeWarning(String childName) {
    return 'اس سے $childName کی نگرانی بند ہو جائے گی۔ ڈیوائس جڑی رہے گی، اور بعد میں دوبارہ رضامندی دی جا سکتی ہے۔';
  }

  @override
  String get consentRevokeStopsTitle => 'کیا فوری طور پر بند ہوتا ہے';

  @override
  String get consentRevokeStopsCollection =>
      'نیا ڈیٹا اکٹھا کرنا بند ہو جاتا ہے: مقام، ایپ اور ویب سرگرمی، اور چیٹ اسکینز۔';

  @override
  String get consentRevokeStopsAlerts =>
      'تحفظ کے الرٹس بند ہو جاتے ہیں، بشمول SOS، اسکرین ٹائم اور بلاک کردہ سائٹس کے الرٹس۔';

  @override
  String get consentRevokeStopsRules =>
      'ہر ڈیوائس پر نگرانی رک جاتی ہے۔ محفوظ کردہ اصول باقی رہتے ہیں، لیکن دوبارہ رضامندی دینے تک نافذ نہیں ہوتے۔';

  @override
  String get consentRevokeKeepsSafe =>
      'رضامندی واپس لینے کے دوران بھی اپنے بچے کی ڈیوائس کو ان لاک کرنا اور دوبارہ شروع کرنا کام کرتا رہتا ہے۔';

  @override
  String get consentRevokeDataTitle =>
      'پہلے سے اکٹھے کیے گئے ڈیٹا کا کیا ہوتا ہے';

  @override
  String get consentRevokeDataRetained =>
      'ابھی کچھ بھی حذف یا گمنام نہیں کیا جاتا۔ پہلے سے اکٹھی کی گئی رپورٹس، الرٹس اور مقام کی تاریخ نیچے دی گئی مدتیں ختم ہونے تک آپ کے خاندانی اکاؤنٹ میں رہتی ہے۔';

  @override
  String get consentRevokeDataRetention =>
      'مقام کی تاریخ اور SOS کے ساتھ بھیجا گیا کوئی بھی مقام 30 دن بعد حذف ہو جاتا ہے۔ ایپس اور ویب سائٹس کی سرگرمی، تلاشیں اور پیغامات کے اقتباسات 90 دن بعد حذف ہو جاتے ہیں۔ الرٹس اور ایپ کے روزانہ استعمال کا مجموعہ 12 ماہ بعد حذف ہو جاتا ہے۔ اگر آپ اپنے بچے کی پروفائل یا اپنا خاندانی اکاؤنٹ حذف کریں تو یہ ڈیٹا اس سے پہلے حذف ہو جاتا ہے۔';

  @override
  String get consentRevokeDataErase =>
      'اپنے بچے کی پروفائل حذف کرنا ایک الگ عمل ہے جو ان کا ڈیٹا آپ کے خاندانی اکاؤنٹ سے فوری طور پر ہٹا دیتا ہے۔ انکرپٹ شدہ بیک اپس کی میعاد 14 دن بعد ختم ہو جاتی ہے۔ پروفائل حذف کرنا رضامندی واپس لینے کا حصہ نہیں ہے۔';

  @override
  String consentRevokeTypePrompt(String childName) {
    return 'تصدیق کے لیے $childName ٹائپ کریں';
  }

  @override
  String get consentRevokeTypeHint => 'نام کا مطابقت رکھنا ضروری ہے۔';

  @override
  String consentRevokeMismatch(String childName) {
    return 'یہ $childName سے مطابقت نہیں رکھتا۔';
  }

  @override
  String get consentRevokeSubmit => 'ابھی رضامندی واپس لیں';

  @override
  String get consentRevokeCancel => 'رضامندی برقرار رکھیں';

  @override
  String get consentRevokeBusy => 'واپس لی جا رہی ہے…';

  @override
  String get consentRevokeFailed =>
      'رضامندی واپس نہیں لی جا سکی۔ کچھ بھی تبدیل نہیں ہوا۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get consentRevokeForbidden =>
      'صرف خاندان کا مالک ہی رضامندی واپس لے سکتا ہے۔ کچھ بھی تبدیل نہیں ہوا۔';

  @override
  String get consentRevokeDone => 'رضامندی واپس لے لی گئی۔ نگرانی موقوف ہے۔';

  @override
  String get consentRevokeNoActive =>
      'رضامندی کا کوئی فعال ریکارڈ نہیں تھا۔ کچھ تبدیل نہیں ہوا۔';

  @override
  String consentRevokeDevices(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count ڈیوائسز کے لیے توقف کا سگنل قطار میں ہے۔',
      one: '1 ڈیوائس کے لیے توقف کا سگنل قطار میں ہے۔',
      zero: 'کوئی ڈیوائس منسلک نہیں تھی۔',
    );
    return '$_temp0';
  }

  @override
  String get consentChildNameMissing =>
      'آپ کے بچے کا نام لوڈ نہیں ہو سکا۔ واپس جائیں اور دوبارہ کوشش کریں۔';

  @override
  String get refresh => 'تازہ کریں';

  @override
  String get searchSafetyTitle => 'تلاش کا تحفظ';

  @override
  String get searchSafetyLoadFailed =>
      'تلاش کی سرگرمی لوڈ نہیں ہو سکی۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get searchSafetyEmptyTitle => 'کوئی نشان زدہ تلاش نہیں ملی';

  @override
  String get searchSafetyEmptyBody =>
      'تمام معاون براؤزرز اور ایپس میں محفوظ تلاش کا نفاذ اور مواد کی جانچ فعال ہے۔';

  @override
  String get searchSafetyVaultNotice =>
      'OSRA تلاشوں کو انکرپٹ شدہ حالت میں محفوظ کرتا ہے اور ان میں خطرے کی علامات دیکھتا ہے۔';

  @override
  String searchSafetyFlaggedCount(int count) {
    return 'نشان زدہ تلاشیں ($count)';
  }

  @override
  String get searchSafetyEngineFallback => 'تلاش';

  @override
  String get searchSafetyEmptyQuery => '(خالی تلاش)';

  @override
  String get searchSafetyViewVault => 'تفصیلات دیکھیں';

  @override
  String searchSafetyVaultTitle(String query) {
    return 'تلاش: \"$query\"';
  }

  @override
  String get digestPrefsTitle => 'خلاصے کی ترجیحات';

  @override
  String get digestPrefsLoadFailed =>
      'خلاصے کی ترتیبات لوڈ نہیں ہو سکیں۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get digestPrefsDailyTitle => 'روزانہ ای میل خلاصہ';

  @override
  String get digestPrefsDailyBody => 'ہر شام ایک مختصر خلاصہ';

  @override
  String get digestPrefsWeeklyTitle => 'ہفتہ وار ای میل خلاصہ';

  @override
  String get digestPrefsWeeklyBody => 'ہفتے میں ایک بار تفصیلی خلاصہ';

  @override
  String get digestPrefsPushTitle => 'فوری اطلاعات';

  @override
  String get digestPrefsPushBody => 'اہم الرٹس بطور فوری اطلاعات';

  @override
  String get digestPrefsEmailsLabel => 'خلاصے کے ای میلز';

  @override
  String get digestPrefsEmailsHelper => 'خلاصہ بھیجنے کے لیے';

  @override
  String get digestPrefsAddEmail => 'ای میل شامل کریں';

  @override
  String get digestPrefsConfirmationSent =>
      'تصدیق بھیج دی گئی — تصدیق ہونے تک اس پتے پر کوئی خلاصہ نہیں آئے گا';

  @override
  String get digestPrefsNotSent =>
      'بھیجا نہیں گیا۔ دوبارہ کوشش کے لیے پھر محفوظ کریں۔';

  @override
  String get digestPrefsConfirmationLimited =>
      'ابھی نہیں بھیجا گیا: بہت سی تصدیقات زیرِ التوا ہیں۔ کل دوبارہ کوشش کریں۔';

  @override
  String get digestPrefsTimezoneTitle =>
      'خلاصے کا ٹائم زون (مقامی ارسال کا وقت)';

  @override
  String get digestPrefsTimezoneLabel => 'ٹائم زون';

  @override
  String get digestPrefsTimezoneLoading => 'لوڈ ہو رہا ہے…';

  @override
  String get digestPrefsSendHour =>
      'خلاصہ آپ کے مقامی ٹائم زون کے مطابق نیچے دکھائے گئے وقت پر بھیجا جاتا ہے۔';

  @override
  String get digestPrefsSavingSuffix => 'محفوظ ہو رہا ہے…';

  @override
  String get digestPrefsSaving => 'محفوظ ہو رہا ہے…';

  @override
  String get digestPrefsSave => 'ترجیحات محفوظ کریں';

  @override
  String get digestPrefsRendering => 'تیار ہو رہا ہے…';

  @override
  String get digestPrefsSendNow => 'ابھی آزمائشی خلاصہ بھیجیں';

  @override
  String get digestPrefsSaved => 'خلاصے کی ترجیحات محفوظ ہو گئیں';

  @override
  String get digestPrefsSaveFailed =>
      'خلاصے کی ترتیبات محفوظ نہیں ہو سکیں۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String digestPrefsTimezoneSet(String zone) {
    return 'خلاصے کا ٹائم زون $zone پر سیٹ ہو گیا';
  }

  @override
  String get digestPrefsTimezoneFailed =>
      'ٹائم زون اپ ڈیٹ نہیں ہو سکا۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get digestPrefsTestTitle => 'آزمائشی خلاصہ';

  @override
  String get digestPrefsClose => 'بند کریں';

  @override
  String get digestPrefsSendFailed =>
      'آزمائشی خلاصہ نہیں بھیجا جا سکا۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get digestPrefsNoDigests => 'کوئی خلاصہ تیار نہیں ہوا';

  @override
  String get digestPrefsChildFallback => 'بچہ';

  @override
  String get mfaResetTitle => 'دو مرحلہ توثیق ری سیٹ کریں';

  @override
  String get mfaResetIntro =>
      'یہ صرف تب استعمال کریں جب آپ اپنا توثیق کار اور تمام بازیافتی کوڈز کھو چکے ہوں۔ آپ کو اکاؤنٹ کا پاس ورڈ، اس اکاؤنٹ کے ای میل تک رسائی، اور ان میں سے کسی ایک کی ضرورت ہوگی: آپ کے بچے کے فون پر دکھایا گیا کوڈ، یا کسی دوسرے مالک یا شریک والدین کی اپنی ایپ سے منظوری۔ اس کے بعد دو مرحلہ توثیق ری سیٹ ہونے سے پہلے 72 گھنٹے انتظار کرنا ہوگا۔';

  @override
  String get mfaResetSubmit => 'ری سیٹ کی درخواست کریں';

  @override
  String get mfaResetFieldsRequired => 'اپنا ای میل اور پاس ورڈ درج کریں۔';

  @override
  String get mfaResetInvalidCredentials => 'ای میل یا پاس ورڈ غلط ہے۔';

  @override
  String get mfaResetMfaNotEnabled =>
      'اس اکاؤنٹ پر دو مرحلہ توثیق بند ہے، اس لیے ری سیٹ کرنے کے لیے کچھ نہیں ہے۔ اپنے پاس ورڈ سے سائن ان کریں۔';

  @override
  String get mfaResetNoWitness =>
      'اس اکاؤنٹ کا کوئی خاندانی گواہ نہیں ہے: نہ کوئی جڑی ہوئی بچے کی ڈیوائس اور نہ کوئی دوسرا مالک یا شریک والدین۔ اس کے بغیر دو مرحلہ توثیق ری سیٹ نہیں ہو سکتی۔ اگر بچے کا فون اب جڑا ہوا نہیں ہے تو آپ کسی دوسرے ای میل ایڈریس سے نیا اکاؤنٹ بنا سکتے ہیں۔';

  @override
  String get mfaResetAlreadyPending =>
      'اس اکاؤنٹ کا ری سیٹ پہلے سے 72 گھنٹے کے انتظار میں ہے اور اسے تبدیل نہیں کیا جا سکتا۔ اسی کو مکمل کریں، یا اس کے ای میل میں موجود لنک سے منسوخ کریں۔';

  @override
  String get mfaResetLimitReached =>
      'آپ 30 دن میں زیادہ سے زیادہ 3 ری سیٹ کی درخواست کر سکتے ہیں۔ یہ اکاؤنٹ فی الحال تمام درخواستیں استعمال کر چکا ہے۔';

  @override
  String get mfaResetLinkExpired =>
      'اس لنک کی مدت ختم ہو چکی ہے یا یہ پہلے ہی استعمال ہو چکا ہے۔';

  @override
  String get mfaResetEntry =>
      'کوئی بازیافتی کوڈ باقی نہیں؟ ری سیٹ کی درخواست کریں';

  @override
  String get mfaResetSettingsEntry => 'توثیق کار اور بازیافتی کوڈز کھو گئے؟';

  @override
  String get mfaResetSetupNote =>
      'اگر آپ سائن ان کا طریقہ اور یہ تمام کوڈز کھو دیں تو آپ صرف اپنے خاندان کی مدد سے واپس رسائی حاصل کر سکتے ہیں: بچے کے جڑے ہوئے فون پر کوڈ، یا دوسرے مالک یا شریک والدین کی منظوری۔';

  @override
  String get mfaResetWaitingTitle => 'ری سیٹ جاری ہے';

  @override
  String get mfaResetStageMailboxTitle => 'اپنا ای میل چیک کریں';

  @override
  String get mfaResetStageMailboxBody =>
      'اس اکاؤنٹ کے ای میل پر بھیجا گیا ری سیٹ لنک 30 منٹ کے اندر کھولیں۔ لنک کھولنے سے آپ کے بچے کے فون پر 8 ہندسوں کا کوڈ ظاہر ہوگا۔ اگر اس کے بجائے دوسرے والدین منظوری دیں گے تو انہیں اپنی ایپ سے منظوری دینی ہوگی۔';

  @override
  String mfaResetMailboxExpires(String time) {
    return 'یہ لنک $time تک کارآمد ہے۔';
  }

  @override
  String mfaResetMailboxLinkGrace(String time) {
    return 'لنک کی مدت $time پر ختم ہو گئی۔ اگر آپ نے اسے اس سے پہلے کھولا تھا تو ابھی کوڈ درج کریں: لنک کھلنے کے بعد یہ 10 منٹ تک کارآمد رہتا ہے۔';
  }

  @override
  String get mfaResetCancelHint =>
      'اس درخواست کو روکنے کے لیے اس سے متعلق کسی بھی ای میل میں منسوخی کا لنک کھولیں۔ اپنے توثیق کار سے سائن ان کرنے پر بھی یہ منسوخ ہو جاتی ہے۔';

  @override
  String get mfaResetStageWitnessTitle => 'اپنے بچے کے فون سے کوڈ درج کریں';

  @override
  String get mfaResetStageWitnessBody =>
      'کوڈ 8 ہندسوں کا ہے اور 10 منٹ تک کارآمد ہے۔';

  @override
  String mfaResetCodeExpires(String time) {
    return 'یہ کوڈ $time تک کارآمد ہے۔';
  }

  @override
  String mfaResetAwaitingCoParent(String time) {
    return 'آپ کے خاندان کے دوسرے والدین کی $time تک منظوری کا انتظار ہے۔';
  }

  @override
  String get mfaResetHaveCode => 'میرے پاس کوڈ ہے';

  @override
  String get mfaResetEnterCode => 'کوڈ درج کریں';

  @override
  String get mfaResetStageWindowTitle => '72 گھنٹے کا انتظار شروع ہو گیا ہے';

  @override
  String get mfaResetStageWindowBody =>
      'جب تک اس سے پہلے درخواست منسوخ نہ کی جائے، انتظار ختم ہونے پر دو مرحلہ توثیق ری سیٹ ہو جائے گی۔';

  @override
  String mfaResetWindowEndsAt(String time) {
    return 'انتظار $time پر ختم ہوگا۔';
  }

  @override
  String get mfaResetWindowDue =>
      'انتظار ختم ہو گیا ہے۔ آپ اب ری سیٹ مکمل کر سکتے ہیں۔';

  @override
  String get mfaResetDeadlinePassed =>
      'اس لنک یا کوڈ کی مدت ختم ہو گئی ہے۔ نئی درخواست اس کی جگہ لے لیتی ہے۔';

  @override
  String get mfaResetFinish => 'ری سیٹ مکمل کریں';

  @override
  String get mfaResetCancelKeep => 'انتظار جاری رکھیں';

  @override
  String get mfaResetRequestNotFound => 'یہ درخواست اب موجود نہیں ہے۔';

  @override
  String get mfaResetRequestNotOpen =>
      'یہ درخواست اب کھلی نہیں ہے۔ شروع سے دوبارہ آغاز کریں۔';

  @override
  String get mfaResetRequestExpired =>
      'اس درخواست کی مدت ختم ہو گئی ہے۔ شروع سے دوبارہ آغاز کریں۔';

  @override
  String get mfaResetRequestCompleted => 'یہ درخواست پہلے ہی مکمل ہو چکی ہے۔';

  @override
  String get mfaResetRequestCancelled => 'یہ درخواست منسوخ کر دی گئی تھی۔';

  @override
  String get mfaResetWitnessRequired => 'گواہ کا مرحلہ ابھی مکمل نہیں ہوا۔';

  @override
  String get mfaResetWindowOpen =>
      'انتظار ابھی ختم نہیں ہوا۔ کچھ تبدیل نہیں ہوا۔';

  @override
  String get mfaResetWitnessDispatchFailed =>
      'آپ کے بچے کے فون پر کوڈ نہیں بھیجا جا سکا۔ تھوڑی دیر بعد دوبارہ ری سیٹ کی درخواست کریں۔';

  @override
  String get mfaResetUnavailable =>
      'ری سیٹ سروس ابھی دستیاب نہیں ہے۔ تھوڑی دیر بعد دوبارہ کوشش کریں۔';

  @override
  String get mfaResetFinishTitle => 'ری سیٹ مکمل کریں';

  @override
  String get mfaResetFinishBody =>
      'اس اکاؤنٹ کا ای میل اور پاس ورڈ درج کریں۔ دو مرحلہ توثیق ہٹا دی جائے گی اور آپ نیا توثیق کار سیٹ اپ کریں گے۔';

  @override
  String get mfaResetFinishSubmit => 'دو مرحلہ توثیق ری سیٹ کریں';

  @override
  String get mfaResetWitnessTitle => 'ری سیٹ کوڈ درج کریں';

  @override
  String get mfaResetWitnessIntro =>
      'اپنے بچے کے فون پر نظر آنے والا 8 ہندسوں کا کوڈ ٹائپ کریں۔ یہ 10 منٹ تک کارآمد ہے، اور 5 غلط کوڈز سے یہ درخواست ختم ہو جائے گی۔';

  @override
  String get mfaResetWitnessLabel => '8 ہندسوں کا کوڈ';

  @override
  String get mfaResetWitnessSubmit => 'کوڈ چیک کریں';

  @override
  String get mfaResetWitnessEnterCode => '8 ہندسوں کا کوڈ درج کریں۔';

  @override
  String get mfaResetWitnessInvalid =>
      'یہ کوڈ قبول نہیں ہوا یا اس کی مدت ختم ہو گئی ہے۔ اپنے بچے کے فون پر کوڈ چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String mfaResetWitnessAttemptsLeft(int count) {
    return 'یہ کوڈ قبول نہیں کیا گیا۔ باقی کوششیں: $count۔';
  }

  @override
  String get mfaResetWitnessTooMany =>
      'بہت زیادہ غلط کوڈز۔ یہ درخواست ختم ہو گئی ہے؛ شروع سے دوبارہ آغاز کریں۔';

  @override
  String get mfaResetApproveTitle => 'ری سیٹ درخواست منظور کریں';

  @override
  String get mfaResetApproveIntro =>
      'آپ کے خاندان کے دوسرے والدین نے اپنا توثیق کار اور بازیافتی کوڈز کھونے کے بعد دو مرحلہ توثیق ری سیٹ کرنے کی درخواست کی ہے۔ منظوری دینے سے 72 گھنٹے کا انتظار شروع ہوگا۔ انتظار کے دوران ان والدین کے سائن ان کرنے سے درخواست منسوخ ہو جائے گی۔';

  @override
  String get mfaResetApproveAction => 'منظور کریں';

  @override
  String get mfaResetDeclineAction => 'انکار کریں';

  @override
  String get mfaResetDeclineTitle => 'اس درخواست سے انکار کریں؟';

  @override
  String get mfaResetDeclineBody =>
      'ری سیٹ نہیں ہوگا اور دو مرحلہ توثیق جوں کی توں رہے گی۔';

  @override
  String get mfaResetDeclineConfirm => 'درخواست سے انکار کریں';

  @override
  String get mfaResetApproved =>
      'منظور ہو گئی۔ 72 گھنٹے کا انتظار شروع ہو گیا ہے۔';

  @override
  String get mfaResetDeclined => 'انکار کر دیا گیا۔ درخواست منسوخ ہو گئی۔';

  @override
  String get mfaResetApproveRole =>
      'صرف مالک یا شریک والدین ہی ری سیٹ درخواست منظور کر سکتے ہیں یا اس سے انکار کر سکتے ہیں۔';

  @override
  String get mfaResetApproveForbidden =>
      'آپ اس درخواست کی منظوری یا انکار نہیں کر سکتے۔';

  @override
  String get mfaResetApproveNeedsId =>
      'اس درخواست سے متعلق اطلاع کے ذریعے یہ اسکرین کھولیں۔';

  @override
  String mfaResetApproveIntroNamed(String name, String role) {
    return '$name ($role) نے اپنی تصدیقی ایپ اور بازیابی کوڈز گم ہونے کے بعد دو مرحلہ توثیق ری سیٹ کرنے کی درخواست کی ہے۔ منظوری دینے سے 72 گھنٹے کا انتظار شروع ہو جائے گا۔ اس دوران $name کے سائن ان کرنے پر درخواست منسوخ ہو جائے گی۔';
  }

  @override
  String get mfaResetApproveAlready =>
      'اس درخواست کے لیے گواہ کی تصدیق پہلے ہی مکمل ہو چکی ہے۔ 72 گھنٹے کا انتظار جاری ہے؛ آپ اسے منسوخ کرنے کے لیے اب بھی انکار کر سکتے ہیں۔';

  @override
  String get mfaResetRoleOwner => 'مالک';

  @override
  String get mfaResetRoleCoParent => 'شریک والدین';

  @override
  String get mfaResetRoleGuardian => 'سرپرست';

  @override
  String get mfaResetRoleFamilyMember => 'خاندان کا رکن';

  @override
  String get mfaResetPendingSectionTitle =>
      'آپ کی منظوری کی منتظر ری سیٹ درخواستیں';

  @override
  String mfaResetPendingBanner(String name, String role) {
    return '$name ($role) نے اپنی دو مرحلہ توثیق ری سیٹ کرنے کی درخواست کی ہے۔';
  }

  @override
  String get mfaResetPendingReview => 'جائزہ لیں';

  @override
  String mfaResetPendingMore(int count) {
    return 'اور $count مزید';
  }

  @override
  String mfaResetPendingAlreadyWaiting(String role) {
    return '$role — گواہ کا مرحلہ مکمل، 72 گھنٹے کا انتظار جاری ہے';
  }

  @override
  String get mfaResetResumeTitle => 'اپنا ری سیٹ جاری رکھیں';

  @override
  String get mfaResetResumeBody =>
      'اس فون سے کی گئی ایک ری سیٹ درخواست ابھی تک ریکارڈ میں موجود ہے۔ اس کی صورتحال دیکھنے کے لیے اپنے اکاؤنٹ کا پاس ورڈ درج کریں۔ پاس ورڈ صرف اس جانچ کے لیے استعمال ہوتا ہے اور محفوظ نہیں کیا جاتا۔';

  @override
  String get mfaResetResumePasswordRequired =>
      'جاری رکھنے کے لیے اپنا پاس ورڈ درج کریں۔';

  @override
  String get mfaResetResumeSubmit => 'جاری رکھیں';

  @override
  String get mfaResetResumeNone =>
      'اس فون پر کوئی محفوظ شدہ ری سیٹ درخواست موجود نہیں ہے۔';

  @override
  String get mfaResetStartNewRequest => 'نئی درخواست شروع کریں';

  @override
  String get mfaResetTerminalTitle => 'یہ ری سیٹ درخواست ختم ہو گئی ہے';

  @override
  String get mfaResetTerminalSigninCancelled =>
      'کامیاب سائن ان ہونے پر ری سیٹ درخواست منسوخ ہو جاتی ہے، اس لیے کوئی تبدیلی نہیں کی گئی۔ اگر آپ کو اب بھی دو مرحلہ توثیق ری سیٹ کرنی ہے تو نئی درخواست شروع کریں۔';

  @override
  String get mfaResetTerminalCancelled =>
      'یہ درخواست منسوخ کر دی گئی تھی، اس لیے کوئی تبدیلی نہیں کی گئی۔ اگر آپ کو اب بھی دو مرحلہ توثیق ری سیٹ کرنی ہے تو نئی درخواست شروع کریں۔';

  @override
  String get mfaResetTerminalExpired =>
      'مکمل ہونے سے پہلے ہی اس درخواست کی میعاد ختم ہو گئی، اس لیے کوئی تبدیلی نہیں کی گئی۔ جب آپ تیار ہوں تو نئی درخواست شروع کریں۔';

  @override
  String get mfaResetTerminalTooManyAttempts =>
      'پانچ غلط کوڈز درج ہونے پر یہ درخواست ختم ہو گئی، اس لیے کوئی تبدیلی نہیں کی گئی۔ جس بچے کے فون پر کوڈ دکھائی دے رہا ہے اسے اپنے ساتھ رکھیں، پھر نئی درخواست شروع کریں۔';

  @override
  String get mfaResetTerminalCompleted =>
      'یہ ری سیٹ مکمل ہو گیا ہے۔ اپنی نئی تصدیقی ایپ کے ساتھ سائن ان کریں؛ اگر آپ نے ابھی اسے سیٹ اپ نہیں کیا تو پہلے وہ مکمل کریں۔';

  @override
  String get mfaResetTerminalNotFound =>
      'یہ درخواست اب موجود نہیں ہے، اس لیے کوئی تبدیلی نہیں کی گئی۔ شروع سے دوبارہ آغاز کریں۔';

  @override
  String get mfaResetTerminalUnknown =>
      'یہ درخواست جاری نہیں رہ سکتی اور کوئی تبدیلی نہیں کی گئی۔ نئی درخواست شروع کریں۔';

  @override
  String get mfaResetStageWitnessTitleResumed => 'گواہ کے مرحلے کا انتظار ہے';

  @override
  String get mfaResetStageWitnessBodyResumed =>
      'اگر آپ کے بچے کے فون پر 8 ہندسوں کا کوڈ دکھائی دے رہا ہے تو اسے نیچے درج کریں۔ اگر اس کے بجائے کوئی دوسرا مالک یا شریک والدین منظوری دے رہے ہیں تو انہیں اپنی ایپ سے ایسا کرنا ہوگا؛ اس کے بعد یہ درخواست آگے بڑھے گی۔';

  @override
  String get digestPrefsSendHourLabel => 'بھیجنے کا وقت';

  @override
  String get alertTitleSos => 'SOS دبایا گیا';

  @override
  String get alertTitleBlockedSite => 'بلاک شدہ سائٹ';

  @override
  String get alertTitleSuggestiveSite =>
      'ایسی ویب سائٹ کھولی جو شاید ان کی عمر کے لیے مناسب نہ ہو';

  @override
  String alertBodySuggestiveSite(String childName, String site) {
    return '$childName نے $site کھولی۔';
  }

  @override
  String get alertActionBlockSite => 'یہ سائٹ بلاک کریں';

  @override
  String alertActionBlockSiteDone(String childName) {
    return '$childName کے لیے بلاک کر دی گئی';
  }

  @override
  String get alertActionBlockSiteFailed =>
      'سائٹ بلاک نہیں ہو سکی۔ دوبارہ کوشش کریں۔';

  @override
  String get blockedSiteNamesNotCollected =>
      'سائٹ کے نام ابھی جمع نہیں کیے جا رہے، اس لیے صرف بلاک دکھایا گیا ہے۔';

  @override
  String get blockedSiteNameDeleted =>
      'سائٹ کا نام 90 دن بعد حذف کر دیا جاتا ہے۔';

  @override
  String get blockedSiteNameWithheld =>
      'خاندان کا مالک آپ کو سائٹ کے ناموں تک رسائی دے سکتا ہے۔';

  @override
  String alertBodySuggestiveSiteNoName(String childName) {
    return '$childName نے ایسی سائٹ کھولی جو شاید ان کی عمر کے لیے مناسب نہ ہو۔';
  }

  @override
  String get alertTitleDailyLimit => 'روزانہ حد مکمل ہو گئی';

  @override
  String get alertTitleAppBlocked => 'ایپ بلاک کر دی گئی';

  @override
  String get alertTitleTimeRequest => 'اضافی وقت کی درخواست';

  @override
  String get alertTitleGeofence => 'مقام کا الرٹ';

  @override
  String get alertTitleAiConcern => 'تشویشناک مواد';

  @override
  String get alertTitleCyberbullying => 'ممکنہ آن لائن ہراسانی';

  @override
  String get alertTitleSelfHarm => 'خود کو نقصان پہنچانے کا ممکنہ خطرہ';

  @override
  String get alertTitleGrooming => 'ممکنہ آن لائن ورغلانا';

  @override
  String get alertTitleTamper => 'تحفظ کے ساتھ چھیڑ چھاڑ';

  @override
  String get alertTitleBlockBypass => 'ایک ایپ نے بلاک کو بائی پاس کر دیا';

  @override
  String get alertCallBypassNote =>
      'کال ایپ بلاک تھی، لیکن اس کی کال بلاک اسکرین کے پیچھے جاری رہی۔ OSRA کسی دوسری ایپ کی کال ختم نہیں کر سکتا، اس لیے کال ختم ہونے تک اسکرین بلاک رہتی ہے۔';

  @override
  String get alertTitleDataCleared =>
      'ایک فون پر OSRA Kids کا ڈیٹا صاف کر دیا گیا';

  @override
  String get alertTitleAppUninstalled => 'OSRA Kids کو اَن انسٹال کر دیا گیا';

  @override
  String get alertTitleLockScreenMissing => 'لاک اسکرین نظر نہیں آ رہی';

  @override
  String get alertTitleProtectionRemovedForUninstall =>
      'OSRA تحفظ بند کر دیا گیا';

  @override
  String get alertTitleVpnDetected => 'VPN کا پتا چلا';

  @override
  String get alertTitleInstallRequest => 'نئی ایپ انسٹال ہوئی';

  @override
  String get alertTitleAppFirstUsed => 'نئی ایپ پہلی بار استعمال ہوئی';

  @override
  String get alertTitleUnknownContact => 'نامعلوم رابطہ';

  @override
  String get alertTitleGeneric => 'الرٹ';

  @override
  String get alertPushTitleGeneric => 'OSRA الرٹ';

  @override
  String get alertPushBodyGeneric =>
      'تفصیلات دیکھنے کے لیے OSRA کھولیں۔\nہر وقت آپ کے خاندان کا تحفظ۔';

  @override
  String alertSosWhereMinutes(int n, String coords) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: 'آخری مقام: $coords، $n منٹ پہلے',
      one: 'آخری مقام: $coords، 1 منٹ پہلے',
    );
    return '$_temp0';
  }

  @override
  String alertSosWhereHours(int n, String coords) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: 'آخری مقام: $coords، $n گھنٹوں سے زیادہ پہلے',
      one: 'آخری مقام: $coords، 1 گھنٹے سے زیادہ پہلے',
    );
    return '$_temp0';
  }

  @override
  String alertSosBannerToday(String time) {
    return '$time پر۔';
  }

  @override
  String alertSosBannerTodayLate(String time) {
    return '$time پر۔ دیر سے پہنچا۔';
  }

  @override
  String alertSosBannerYesterday(String time) {
    return 'گزشتہ کل $time پر۔';
  }

  @override
  String alertSosBannerYesterdayLate(String time) {
    return 'گزشتہ کل $time پر۔ دیر سے پہنچا۔';
  }

  @override
  String alertSosBannerDate(String date, String time) {
    return '$date، $time پر۔';
  }

  @override
  String alertSosBannerDateLate(String date, String time) {
    return '$date، $time پر۔ دیر سے پہنچا۔';
  }

  @override
  String alertSosReceivedToday(String time) {
    return '$time پر پہنچا۔';
  }

  @override
  String alertSosReceivedYesterday(String time) {
    return 'گزشتہ کل $time پر پہنچا۔';
  }

  @override
  String alertSosReceivedDate(String date, String time) {
    return '$date، $time پر پہنچا۔';
  }

  @override
  String alertSosReceivedWhen(String when) {
    return 'SOS کا الرٹ $when پہنچا۔';
  }

  @override
  String get alertSosLocationNoTime =>
      'اس مقام کا وقت معلوم نہیں۔ نقشے پر دیکھنے کے لیے ٹیپ کریں۔';

  @override
  String alertSosWhereNoTime(String coords) {
    return 'آخری مقام: $coords۔ اس مقام کا وقت معلوم نہیں۔';
  }

  @override
  String alertSosPressedWhen(String when) {
    return 'SOS $when دبایا گیا۔';
  }

  @override
  String alertSosPressedLate(String when) {
    return 'SOS $when دبایا گیا۔ الرٹ دیر سے پہنچا۔';
  }

  @override
  String alertSosLocationMinutes(int n) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: '$n منٹ پہلے کا مقام۔ نقشے پر دیکھنے کے لیے ٹیپ کریں۔',
      one: '1 منٹ پہلے کا مقام۔ نقشے پر دیکھنے کے لیے ٹیپ کریں۔',
    );
    return '$_temp0';
  }

  @override
  String alertSosLocationHours(int n) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: '$n گھنٹوں سے زیادہ پہلے کا مقام۔ نقشے پر دیکھنے کے لیے ٹیپ کریں۔',
      one: '1 گھنٹے سے زیادہ پہلے کا مقام۔ نقشے پر دیکھنے کے لیے ٹیپ کریں۔',
    );
    return '$_temp0';
  }

  @override
  String alertLocationAccuracy(int m) {
    return 'تقریباً $m میٹر تک درست';
  }

  @override
  String get alertCopyCoordinates => 'کوآرڈینیٹس کاپی کریں';

  @override
  String get alertCoordinatesCopied => 'کوآرڈینیٹس کاپی ہو گئے';

  @override
  String get alertOpenInMaps => 'Maps میں کھولیں';

  @override
  String get alertShowOnMap => 'نقشے پر دکھائیں';

  @override
  String get riskSelfHarm => 'خود کو نقصان پہنچانا';

  @override
  String get riskSubstanceUse => 'منشیات کا استعمال';

  @override
  String get riskSubstanceAbuse => 'منشیات کا غلط استعمال';

  @override
  String get riskAdultContent => 'بالغوں کے لیے مواد';

  @override
  String get riskSexualContent => 'غیر اخلاقی مواد';

  @override
  String get riskCyberbullying => 'آن لائن ہراسانی';

  @override
  String get riskGrooming => 'آن لائن ورغلانا';

  @override
  String get riskViolence => 'تشدد';

  @override
  String get riskHateSpeech => 'نفرت انگیز کلام';

  @override
  String get riskAiConcern => 'تشویشناک مواد';

  @override
  String get riskLateNight => 'رات گئے';

  @override
  String get phoneSetupOtherSpaceClone =>
      'اس فون میں ایک اور محفوظ اسپیس موجود ہے جو کلون ایپس (ایک ہی ایپ کی ایک سے زیادہ کاپیاں) چلا سکتا ہے۔ جب تک اسے فون کی ترتیبات میں بند نہ کیا جائے، OSRA اس کی نگرانی نہیں کر سکے گا۔';

  @override
  String get phoneSetupOtherSpaceWork => 'اس فون میں ورک پروفائل موجود ہے۔';

  @override
  String get phoneSetupOtherSpaceOther =>
      'اس فون میں ایک اور اسپیس موجود ہے۔ ہو سکتا ہے OSRA اس کے اندر موجود ایپس تک نہ پہنچ سکے۔';

  @override
  String get phoneSetupTitle => 'فون کا سیٹ اپ';

  @override
  String get phoneSetupNeverReported =>
      'اس فون نے ابھی تک اپنی صلاحیتوں کی رپورٹ نہیں بھیجی۔';

  @override
  String phoneSetupReported(Object age) {
    return 'رپورٹ: $age';
  }

  @override
  String phoneSetupStale(Object age) {
    return 'آخری رپورٹ $age — ہو سکتا ہے فون ابھی تک اپ ڈیٹ نہ ہوا ہو۔';
  }

  @override
  String get phoneSetupFixList => 'فون پر کیا درست کرنا ہے';

  @override
  String get phoneSetupNothingMissing =>
      'اس فون کو درکار تمام اجازتیں موجود ہیں۔';

  @override
  String phoneSetupOtherSpaces(Object count) {
    return 'اس فون پر دیگر اسپیسز: $count';
  }

  @override
  String get phoneSetupFeatureLockScreen => 'لاک اسکرین';

  @override
  String get phoneSetupFeaturePauseScreen => 'موقوف اسکرین';

  @override
  String get phoneSetupFeatureAppBlocking => 'ایپ بلاکنگ';

  @override
  String get phoneSetupFeatureScreenTime => 'اسکرین ٹائم';

  @override
  String get phoneSetupFeatureWebFilter => 'ویب فلٹر';

  @override
  String get phoneSetupFeaturePauseInternet => 'انٹرنیٹ روکیں';

  @override
  String get phoneSetupFeatureLocation => 'مقام';

  @override
  String get phoneSetupFeatureUninstallGuard => 'اَن انسٹال سے تحفظ';

  @override
  String get phoneSetupFeatureNotificationScan => 'اطلاعات کا اسکین';

  @override
  String get phoneSetupFeatureCallSmsLog => 'کالز اور پیغامات';

  @override
  String get phoneSetupFeatureChildAccountAdmin => 'معیاری اکاؤنٹ';

  @override
  String get phoneSetupStateReady => 'تیار';

  @override
  String get phoneSetupStateDegraded => 'محدود';

  @override
  String get phoneSetupStateUnavailable => 'دستیاب نہیں';

  @override
  String get phoneSetupStateNotSupported => 'اس ورژن میں شامل نہیں';

  @override
  String get grantAccessibility => 'رسائی کی سہولت';

  @override
  String get grantUsageAccess => 'استعمال تک رسائی';

  @override
  String get grantOverlay => 'دیگر ایپس کے اوپر دکھائیں';

  @override
  String get grantDeviceAdmin => 'ڈیوائس ایڈمن';

  @override
  String get grantWebFilter => 'ویب فلٹر';

  @override
  String get grantLocation => 'مقام (ہر وقت اجازت دیں)';

  @override
  String get grantPrivateDns => 'نجی DNS';

  @override
  String get grantBattery => 'بیٹری: بغیر پابندی';

  @override
  String get grantUsbDebugging => 'USB ڈیبگنگ بند';

  @override
  String get grantInstallUpdates =>
      'OSRA Kids کو اپنی اپ ڈیٹس انسٹال کرنے کی اجازت دیں';

  @override
  String get phoneSetupUpdateStale =>
      'یہ فون OSRA Kids کی تازہ ترین اپ ڈیٹ کی جانچ نہیں کر سکا۔';

  @override
  String get updateWindowsFirstTitle => 'پہلے Windows اپ ڈیٹ کریں';

  @override
  String get updateWindowsFirstBody =>
      'جب تک Windows کی تمام اپ ڈیٹس انسٹال نہ ہوں، اس کمپیوٹر پر OSRA Kids اپ ڈیٹ نہیں ہو سکتا۔';

  @override
  String get phoneSetupRulesNotActive =>
      'آپ کے تازہ ترین قواعد اس iPhone پر ابھی فعال نہیں ہیں۔ جب یہ آن لائن ہو تو اس پر OSRA Kids کھولیں، اور ایپ دوبارہ کوشش کرے گی۔';

  @override
  String get grantNotificationListener => 'اطلاعات تک رسائی';

  @override
  String get grantNotifications => 'OSRA Kids کی اطلاعات';

  @override
  String phoneSetupOffSince(String time) {
    return '$time سے بند';
  }

  @override
  String get grantFullScreenIntent => 'فل اسکرین الرٹس';

  @override
  String get grantMiuiPopup => 'پسِ منظر میں پاپ اپ ونڈوز';

  @override
  String get grantFamilyControls => 'اسکرین ٹائم (Family Controls)';

  @override
  String get grantBackgroundRefresh => 'بیک گراؤنڈ ایپ ریفریش';

  @override
  String get appGroupsTitle => 'اس iPhone پر ایپ گروپس';

  @override
  String get appsTabAndroidHeading => 'Android ایپس';

  @override
  String get appsTabIphoneHeading => 'iPhone ایپس';

  @override
  String get appGroupsEditorNote =>
      'iPhone ایپس کا انتظام «ایپس» ٹیب سے کریں۔ اس اسکرین کے اصول صرف Android ایپس پر لاگو ہوتے ہیں۔';

  @override
  String get appGroupsBlockOnlyAdds =>
      'اس سوئچ کو بند کرنے سے خود iPhone پر لگایا گیا بلاک ختم نہیں ہوتا۔';

  @override
  String appGroupsCounts(Object apps, Object categories, Object sites) {
    return 'ایپس $apps · زمرے $categories · ویب سائٹس $sites';
  }

  @override
  String get appGroupsBlock => 'بلاک کریں';

  @override
  String get appGroupsSaveFailed =>
      'تبدیلی محفوظ نہیں ہو سکی۔ دوبارہ کوشش کریں۔';

  @override
  String get setupMonitoringTitle => 'OSRA آپ کے لیے کن ایپس کی نگرانی کرے؟';

  @override
  String get setupMonitoringAppBarTitle => 'سوشل ایپس';

  @override
  String get setupMonitoringIntro =>
      'OSRA ان ایپس میں موجود پیغامات کو آن لائن ہراسانی، آن لائن ورغلانے یا خود کو نقصان پہنچانے کی علامات کے لیے جانچتا ہے اور کچھ ملنے پر آپ کو مطلع کرتا ہے۔ اپنی مطلوبہ ایپس منتخب کریں؛ آپ اسے کسی بھی وقت اصولوں میں تبدیل کر سکتے ہیں۔';

  @override
  String get setupMonitoringConsent =>
      'نشان زدہ پیغام کا اقتباس 90 دن اور الرٹ 12 ماہ تک محفوظ رکھا جاتا ہے۔ جن ایپس کو آپ منتخب نہ کریں ان سے کچھ نہیں پڑھا جاتا۔';

  @override
  String get setupMonitoringContinue => 'جاری رکھیں';

  @override
  String get appRuleHiddenOnIphone =>
      'iPhone پر OSRA Kids اسکرین دکھانے کے بجائے یہ ایپ چھپا دی جاتی ہے۔';

  @override
  String get alertTitleRing => 'فون کی گھنٹی';

  @override
  String alertBodyRingChildDismissed(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          'فون پر گھنٹی کا الرٹ $countString بار بند کیا گیا۔ یہ اب بھی بج رہی ہے۔',
      one: 'فون پر گھنٹی کا الرٹ بند کر دیا گیا تھا۔ یہ دوبارہ بج رہی ہے۔',
    );
    return '$_temp0';
  }

  @override
  String get alertBodyRingPinStopped =>
      'والدین کے PIN سے فون پر گھنٹی بند کر دی گئی۔';

  @override
  String get alertBodyRingParentStopped =>
      'والدین میں سے کسی نے OSRA ایپ سے گھنٹی بند کر دی۔';

  @override
  String get alertBodyRingTimedOut => '5 منٹ بعد گھنٹی خود بخود بند ہو گئی۔';

  @override
  String get alertBodyRingAfterRestart =>
      'فون دوبارہ شروع ہونے کے بعد گھنٹی بند ہو گئی۔';

  @override
  String get commandRefusedRingUnsupportedOs =>
      'یہ iPhone ابھی نہیں بج سکتا۔ اس کے لیے iOS 26 یا نیا ورژن درکار ہے۔';

  @override
  String commandRefusedRingAlarmPermission(String device) {
    return '$device پر گھنٹی نہیں بجی: اس ڈیوائس پر گھنٹی بند ہے۔ اپنے بچے سے کہیں کہ وہاں OSRA Kids کھولے اور ترتیبات میں گھنٹی آن کرے۔';
  }

  @override
  String get webSiteNamesOnlyNote =>
      'ان سائٹس اور آن لائن خدمات کے نام جن سے یہ فون جڑا، نہ کہ کھولے گئے صفحات۔ 90 دن تک محفوظ رہتے ہیں۔';

  @override
  String webSiteVisits(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count بار وزٹ کیا گیا',
      one: '1 بار وزٹ کیا گیا',
    );
    return '$_temp0';
  }

  @override
  String webSiteSeenRange(String first, String last) {
    return '$first سے $last تک';
  }

  @override
  String webSitesSummary(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count سائٹس وزٹ کی گئیں',
      one: '1 سائٹ وزٹ کی گئی',
      zero: 'کوئی سائٹ وزٹ نہیں کی گئی',
    );
    return '$_temp0';
  }

  @override
  String get showPassword => 'پاس ورڈ دکھائیں';

  @override
  String get hidePassword => 'پاس ورڈ چھپائیں';

  @override
  String get passwordMinHint => 'کم از کم 12 حروف۔';

  @override
  String get familyNameHelper =>
      'جن دیگر والدین کو آپ مدعو کریں گے انہیں یہ نام دکھائی دے گا۔';

  @override
  String get errorNoConnection =>
      'OSRA سے رابطہ نہیں ہو سکا۔ اپنا انٹرنیٹ کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get errorCheckServerAddress =>
      'اگر آپ نے سرور کا پتا سیٹ کیا ہے تو اسے بھی چیک کریں۔';

  @override
  String get errorServerUnavailable =>
      'OSRA اس وقت جواب نہیں دے رہا۔ چند منٹ بعد دوبارہ کوشش کریں۔';

  @override
  String get errorSomethingWentWrong => 'کچھ غلط ہو گیا۔ دوبارہ کوشش کریں۔';

  @override
  String get authSignInFailed => 'کچھ غلط ہو گیا۔ دوبارہ کوشش کریں۔';

  @override
  String get authMfaReenrollRequired =>
      'آپ کی دو مرحلہ توثیق ری سیٹ ہو گئی ہے، لیکن نیا توثیق کار ابھی سیٹ نہیں ہوا۔ \"کیا توثیق کار کھو گیا؟\" پر ٹیپ کریں اور دوبارہ ری سیٹ کی درخواست کریں۔';

  @override
  String get familyInviteFailed =>
      'دعوت نہیں بھیجی جا سکی۔ ای میل چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get digestPrefsTimezonePickerTitle => 'ٹائم زون منتخب کریں';

  @override
  String get digestPrefsTimezoneSearchHint =>
      'شہر یا فرق تلاش کریں (مثلاً دبئی، +4)';

  @override
  String get digestPrefsTimezoneEmpty => 'کوئی مماثل ٹائم زون نہیں ملا';

  @override
  String get alertDeviceRestartedTitle => 'ڈیوائس دوبارہ شروع ہوئی';

  @override
  String get alertCategoryDeviceRestarted => 'ڈیوائس ری اسٹارٹ';

  @override
  String alertAtTime(String time) {
    return 'بوقت $time';
  }

  @override
  String alertYesterdayAtTime(String time) {
    return 'گزشتہ کل بوقت $time';
  }

  @override
  String alertOnDateAtTime(String date, String time) {
    return '$date، بوقت $time';
  }

  @override
  String alertDetailSent(String when) {
    return 'ارسال: $when';
  }

  @override
  String alertDetailRecorded(String when) {
    return 'OSRA نے ریکارڈ کیا: $when';
  }

  @override
  String alertDeviceRestartedBodyMinutes(
      String device, String when, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes منٹ بعد',
      one: '1 منٹ بعد',
      zero: 'ایک منٹ سے کم وقت میں',
    );
    return '$device $when دوبارہ شروع ہوا اور $_temp0 واپس آ گیا۔';
  }

  @override
  String alertDeviceRestartedBodyHours(String device, String when, int hours) {
    String _temp0 = intl.Intl.pluralLogic(
      hours,
      locale: localeName,
      other: '$hours گھنٹے',
      one: '1 گھنٹے',
    );
    return '$device $when دوبارہ شروع ہوا اور تقریباً $_temp0 بعد واپس آ گیا۔';
  }

  @override
  String get alertTitleSocialConcern => 'سوشل تحفظ کا الرٹ';

  @override
  String get alertTitleGamingChat => 'گیمنگ چیٹ کا الرٹ';

  @override
  String get alertCategorySocialConcern => 'سوشل تحفظ';

  @override
  String get alertCategoryGamingChat => 'گیمنگ چیٹ';

  @override
  String socialAlertFlaggedInApp(String app) {
    return '$app میں جائزے کے لیے نشان زد';
  }

  @override
  String get socialAlertOpenActivity => 'سوشل سرگرمی کھولیں';

  @override
  String get socialAlertPreviewNoPermissionTitle =>
      'آپ کے اکاؤنٹ کے لیے پیش نظارہ دستیاب نہیں';

  @override
  String get socialAlertPreviewNoPermissionBody =>
      'انکرپٹڈ پیش نظارہ دیکھنے کے لیے خاندان کے مالک سے سوشل رسائی فعال کرنے کو کہیں۔ الرٹ کی تفصیلات اور گفتگو کی رہنمائی یہاں دستیاب رہیں گی۔';

  @override
  String get socialAlertPreviewExpiredTitle => 'پیش نظارہ اب دستیاب نہیں';

  @override
  String get socialAlertPreviewExpiredBody =>
      'اس الرٹ کا انکرپٹڈ پیش نظارہ ختم ہو چکا ہے یا محفوظ نہیں کیا گیا تھا۔ الرٹ کی تفصیلات اور گفتگو کی رہنمائی یہاں محفوظ رہیں گی۔';

  @override
  String get socialAlertUnavailableTitle => 'الرٹ دستیاب نہیں';

  @override
  String get socialAlertUnavailableBody =>
      'یہ الرٹ نہیں مل سکا۔ حالیہ سرگرمی کا جائزہ لینے کے لیے الرٹس کھولیں۔';

  @override
  String get socialAlertViewAll => 'تمام الرٹس';

  @override
  String get locationUpdatedJustNow => 'ابھی ابھی اپ ڈیٹ ہوا';

  @override
  String locationUpdatedMinutes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count منٹ پہلے اپ ڈیٹ ہوا',
      one: '1 منٹ پہلے اپ ڈیٹ ہوا',
    );
    return '$_temp0';
  }

  @override
  String locationUpdatedHours(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count گھنٹے پہلے اپ ڈیٹ ہوا',
      one: '1 گھنٹہ پہلے اپ ڈیٹ ہوا',
    );
    return '$_temp0';
  }

  @override
  String locationUpdatedDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count دن پہلے اپ ڈیٹ ہوا',
      one: '1 دن پہلے اپ ڈیٹ ہوا',
    );
    return '$_temp0';
  }

  @override
  String get locationUpdatedUnknown => 'اپ ڈیٹ کا وقت نامعلوم';

  @override
  String get locationFindingAddress => 'پتا تلاش کیا جا رہا ہے…';

  @override
  String get locationAddressUnavailable => 'پتا دستیاب نہیں';

  @override
  String locationMapSemantics(String name) {
    return 'نقشہ جو دکھاتا ہے کہ $name کہاں ہے';
  }

  @override
  String get locationRecentre => 'تازہ ترین مقام پر مرکوز کریں';

  @override
  String get undo => 'واپس کریں';

  @override
  String hoursShort(int hours) {
    String _temp0 = intl.Intl.pluralLogic(
      hours,
      locale: localeName,
      other: '$hours گھنٹے',
      one: '1 گھنٹہ',
    );
    return '$_temp0';
  }

  @override
  String get appStateAllowed => 'اجازت ہے';

  @override
  String get appStateBlocked => 'بلاک شدہ';

  @override
  String appStateLimit(String limit) {
    return 'روزانہ حد $limit';
  }

  @override
  String appAllowedSnack(String app) {
    return '$app کی اجازت دے دی گئی';
  }

  @override
  String appLimitSnack(String app, String limit) {
    return '$app کی روزانہ حد $limit مقرر کی گئی';
  }

  @override
  String appsFilterAll(int count) {
    return 'سب ($count)';
  }

  @override
  String appsFilterBlocked(int count) {
    return 'بلاک شدہ ($count)';
  }

  @override
  String appsFilterLimited(int count) {
    return 'وقت کی حدود ($count)';
  }

  @override
  String get appsNoMatch => 'کوئی ایپ مماثل نہیں';

  @override
  String get appsSentToPhone => 'فون پر بھیج دیا گیا';

  @override
  String get appsNotYetOnIphone => 'ابھی iPhone پر دستیاب نہیں';

  @override
  String iphoneAppDetailsTitle(String child) {
    return 'ایپ کی تفصیلات $child کے iPhone پر رہتی ہیں';
  }

  @override
  String iphoneAppDetailsBody(String child) {
    return 'Apple ایپس کی فہرست یا استعمال کے منٹ دوسری ایپس کے ساتھ شیئر نہیں کرتا۔ آپ اب بھی $child کے iPhone سے ایپس بلاک کر سکتے ہیں اور حدود مقرر کر سکتے ہیں۔';
  }

  @override
  String get iphoneAppDetailsHowItWorks => 'یہ کیسے کام کرتا ہے';

  @override
  String screenTimeShownOnIphone(String child) {
    return 'اسکرین ٹائم: $child کے iPhone پر دکھایا جاتا ہے';
  }

  @override
  String get iphoneHowItWorksTitle => 'iPhone پر ایپ کنٹرول کیسے کام کرتا ہے';

  @override
  String iphoneHowItWorksStep1(String child) {
    return '$child کے iPhone پر OSRA Kids کھولیں اور ان ایپس کے گروپ بنائیں جنہیں آپ منظم کرنا چاہتے ہیں۔';
  }

  @override
  String get iphoneHowItWorksStep2 =>
      'ہر ایپ گروپ آپ کے فون پر OSRA میں ظاہر ہوتا ہے تاکہ آپ اسے کسی بھی وقت بلاک یا اجازت دے سکیں۔';

  @override
  String iphoneHowItWorksStep3(String child) {
    return 'فی ایپ استعمال کے منٹ دیکھنے کے لیے $child کے iPhone پر Settings > Screen Time کھولیں۔';
  }

  @override
  String get appAboutThisApp => 'اس ایپ کے بارے میں';

  @override
  String appBlockedNamedSnack(String app) {
    return '$app بلاک کر دی گئی';
  }

  @override
  String get socialCheckMessagesIn => 'ان میں پیغامات جانچیں';

  @override
  String socialNotOnChildPhone(String child, int count) {
    return '$child کے فون پر نہیں ($count)';
  }

  @override
  String get socialChecking => 'جانچ جاری ہے';

  @override
  String get socialOff => 'بند';

  @override
  String get socialCommentsAndChats => 'تبصرے اور چیٹس';

  @override
  String socialSearchedRow(String query) {
    return 'تلاش کیا: “$query”';
  }

  @override
  String get socialNewAppsBanner =>
      'اب آپ YouTube، Telegram، Reddit اور Messenger بھی منتخب کر سکتے ہیں۔';

  @override
  String get socialPrivacyLine =>
      'OSRA صرف تشویشناک پیغامات کی نشاندہی کرتا ہے۔ یہ کبھی آپ کو ہر چیٹ نہیں دکھاتا۔';

  @override
  String get socialInAppSearchTitle => 'دوسری ایپس میں تلاش';

  @override
  String get socialInAppSearchDesc =>
      'گیمز، ویڈیو اور شاپنگ جیسی ایپس میں تلاش چیک کریں۔ نقشے، بینکنگ، صحت اور ہیلپ لائن ایپس کبھی چیک نہیں کی جاتیں۔';

  @override
  String get selectAll => 'سب منتخب کریں';

  @override
  String socialAlertCountTitle(int count, String app) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$app پر $count تشویشناک پیغامات',
      one: '$app پر 1 تشویشناک پیغام',
    );
    return '$_temp0';
  }

  @override
  String socialAlertFromContactOnly(String contact) {
    return '$contact کی طرف سے';
  }

  @override
  String socialAlertLatestAt(String time) {
    return 'تازہ ترین $time';
  }

  @override
  String get socialAlertUnknownContact => 'ایک نامعلوم رابطہ';

  @override
  String socialAlertMorePush(int count, String child, String app) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$app پر $child کے لیے $count مزید تشویشناک پیغامات',
      one: '$app پر $child کے لیے 1 مزید تشویشناک پیغام',
    );
    return '$_temp0';
  }

  @override
  String socialAlertNewSince(int count) {
    return '+$count نئے';
  }

  @override
  String phoneSetupStepsLeftThisPhone(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count مراحل',
      one: '1 مرحلہ',
    );
    return 'اس فون کا سیٹ اپ: $_temp0 باقی';
  }

  @override
  String get phoneSetupProtected => 'یہ فون محفوظ ہے۔';

  @override
  String phoneSetupStepsLeft(String childName, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count مراحل',
      one: '1 مرحلہ',
    );
    return '$childName کے فون کا سیٹ اپ: $_temp0 باقی';
  }

  @override
  String get alertTitleSetupComplete => 'فون محفوظ ہے';

  @override
  String get alertTitleSetupIncomplete => 'فون کے سیٹ اپ پر توجہ درکار ہے';

  @override
  String alertBodySetupCompleted(String childName) {
    return '$childName کا فون محفوظ ہے۔';
  }

  @override
  String alertBodySetupIncomplete(String childName, int count, String steps) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'کے $count مراحل باقی ہیں',
      one: 'کا 1 مرحلہ باقی ہے',
    );
    return '30 منٹ بعد بھی $childName کے فون کے سیٹ اپ $_temp0$steps۔';
  }

  @override
  String alertBodySetupIncompleteGeneric(String childName) {
    return '30 منٹ بعد بھی $childName کے فون کا سیٹ اپ نامکمل ہے۔';
  }

  @override
  String alertBodyDataCleared(String model) {
    return '$model پر OSRA Kids دوبارہ انسٹال کیا گیا۔ دوبارہ جوڑنے تک اس کا تحفظ بند تھا۔';
  }

  @override
  String alertBodyAppUninstalled(String childName, String model) {
    return '$childName کے $model سے OSRA Kids اَن انسٹال کر دیا گیا۔';
  }

  @override
  String alertBodyLockScreenMissing(String model) {
    return 'OSRA اس وقت $model پر لاک اسکرین نہیں دکھا پا رہا اور کوشش جاری رکھے ہوئے ہے۔ اس کی وجہ کوئی خرابی بھی ہو سکتی ہے۔ براہ کرم کمپیوٹر خود چیک کر لیں۔';
  }

  @override
  String get alertBodyProtectionRemovedForUninstall =>
      'آپ کے بچے کی ڈیوائس پر OSRA کا تحفظ بند کرنے کے لیے والدین کا PIN استعمال کیا گیا، چنانچہ اب ایپ کو اَن انسٹال کیا جا سکتا ہے۔ اگر یہ آپ یا کسی دوسرے والدین نے نہیں کیا تو ڈیوائس چیک کریں۔';

  @override
  String accessRequestTitle(String child, String app) {
    return '$child نے $app استعمال کرنے کی اجازت مانگی ہے';
  }

  @override
  String accessRequestBlockedTitle(String app, String child) {
    return '$child کے فون پر $app کو بلاک کر دیا گیا';
  }

  @override
  String accessRequestBody(String child) {
    return '$child نے بلاک اسکرین پر \"رسائی کی درخواست کریں\" پر ٹیپ کیا۔';
  }

  @override
  String accessRequestBlockedBody(String child) {
    return '$child نے اسے کھولنے کی کوشش کی۔ آپ کو کچھ کرنے کی ضرورت نہیں۔';
  }

  @override
  String get accessRequestAllow => 'اجازت دیں';

  @override
  String get accessRequestAllowing => 'اجازت دی جا رہی ہے…';

  @override
  String get accessRequestKeepBlocked => 'بلاک رکھیں';

  @override
  String accessRequestDisclosure(String app) {
    return 'اب سے $app کی اجازت ہوگی۔ سونے کا وقت، اسکول کا وقت اور توقف اب بھی لاگو رہیں گے۔';
  }

  @override
  String accessRequestAllowFailed(String app) {
    return '$app کی اجازت نہیں دی جا سکی۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';
  }

  @override
  String accessRequestReadOnly(String owner) {
    return 'صرف $owner اس درخواست کا جواب دے سکتے ہیں۔ ان سے OSRA کھولنے کو کہیں۔';
  }

  @override
  String accessRequestAllowedBy(String actor, String app, String timeSuffix) {
    return '$actor نے $app کی اجازت دی$timeSuffix';
  }

  @override
  String accessRequestKeptBlockedBy(
      String actor, String app, String timeSuffix) {
    return '$actor نے $app کو بلاک رکھا$timeSuffix';
  }

  @override
  String accessRequestAllowedByYou(String app, String timeSuffix) {
    return 'آپ نے $app کی اجازت دی$timeSuffix';
  }

  @override
  String accessRequestKeptBlockedByYou(String app, String timeSuffix) {
    return 'آپ نے $app کو بلاک رکھا$timeSuffix';
  }

  @override
  String get accessRequestHandled => 'اس درخواست پر کارروائی ہو چکی ہے';

  @override
  String accessRequestAllowedSnack(String app) {
    return 'آپ نے $app کی اجازت دی';
  }

  @override
  String accessRequestKeptBlockedSnack(String app) {
    return 'آپ نے $app کو بلاک رکھا';
  }

  @override
  String accessRequestAllowLabel(String app) {
    return '$app کی اجازت دیں';
  }

  @override
  String accessRequestKeepBlockedLabel(String app) {
    return '$app کو بلاک رکھیں';
  }

  @override
  String get alertsOffBannerBody =>
      'الرٹس بند ہیں۔ آپ کو فوری پیغامات کی اطلاع نہیں ملے گی۔';

  @override
  String get alertsOffTurnOnAction => 'الرٹس آن کریں';

  @override
  String pairP05Title(String child) {
    return '$child کا فون جوڑیں';
  }

  @override
  String get pairP05TitleGeneric => 'اپنے بچے کا فون جوڑیں';

  @override
  String pairP05Subtitle(String child) {
    return '$child کے فون پر OSRA Kids انسٹال کریں، پھر اسے اسکین کریں۔';
  }

  @override
  String get pairP05SubtitleGeneric =>
      'بچے کے فون پر OSRA Kids انسٹال کریں، پھر اسے اسکین کریں۔';

  @override
  String get pairP05OrTypeCode => 'یا یہ کوڈ درج کریں';

  @override
  String pairP05ValidFor(String time) {
    return '$time تک کارآمد';
  }

  @override
  String get pairP05CodeExpired => 'کوڈ کی میعاد ختم ہو گئی';

  @override
  String get pairP05NewCode => 'نیا کوڈ';

  @override
  String pairP05WaitingFor(String child) {
    return '$child کے فون کا انتظار ہے…';
  }

  @override
  String get pairP05WaitingGeneric => 'بچے کے فون کا انتظار ہے…';

  @override
  String get pairP05Connected => 'فون جڑ گیا۔';

  @override
  String get pairP05SendInstallLink => 'انسٹال لنک بھیجیں';

  @override
  String get pairP05InstallLinkCopied =>
      'شیئر کرنے کے لیے انسٹال لنک کاپی ہو گیا۔';

  @override
  String get pairP05InstallShareText =>
      'یہ لنک بچے کی ڈیوائس پر کھولیں اور OSRA Kids انسٹال کریں۔';

  @override
  String get pairP05SkipForNow => 'ابھی کے لیے چھوڑیں';

  @override
  String timeRequestTitle(String child, int minutes) {
    return '$child نے آج $minutes مزید منٹ مانگے ہیں';
  }

  @override
  String timeRequestTitleOnDate(String child, int minutes, String date) {
    return '$child نے $date کو $minutes مزید منٹ مانگے';
  }

  @override
  String extraScreenTimeForDate(String date) {
    return '$date کے لیے اضافی اسکرین ٹائم';
  }

  @override
  String get extraScreenTimeExpired => 'پچھلے دن کی اضافی اسکرین ٹائم درخواست';

  @override
  String timeRequestExpiredOnDate(String date) {
    return 'مدت ختم — یہ درخواست $date کے لیے تھی';
  }

  @override
  String get timeRequestExpired => 'اس درخواست کی مدت ختم ہو گئی ہے';

  @override
  String timeRequestGrant(String minutes) {
    return '+$minutes منٹ';
  }

  @override
  String get timeRequestDecline => 'آج نہیں';

  @override
  String timeRequestGrantedBy(String actor, int minutes) {
    return '$actor نے آج پہلے ہی $minutes منٹ دے دیے ہیں';
  }

  @override
  String timeRequestGrantedByYou(int minutes) {
    return 'آپ نے آج پہلے ہی $minutes منٹ دے دیے ہیں';
  }

  @override
  String timeRequestGrantedEarlierBy(String actor, int minutes) {
    return '$actor نے $minutes منٹ دیے';
  }

  @override
  String timeRequestGrantedEarlierByYou(int minutes) {
    return 'آپ نے $minutes منٹ دیے';
  }

  @override
  String timeRequestDeclinedBy(String actor) {
    return '$actor نے پہلے ہی اس درخواست سے انکار کر دیا ہے';
  }

  @override
  String get timeRequestDeclinedByYou =>
      'آپ نے پہلے ہی اس درخواست سے انکار کر دیا ہے';

  @override
  String timeRequestDecidedAt(String time) {
    return 'فیصلہ: $time';
  }

  @override
  String homeTimeRequestGrantedSnack(String child, int minutes) {
    return '$child کو $minutes مزید منٹ دیے گئے';
  }

  @override
  String homeTimeRequestDeclinedSnack(String child) {
    return '$child کی درخواست مسترد کر دی گئی';
  }

  @override
  String get alertExcerptLimit =>
      'آپ ایک مختصر اقتباس دیکھ رہے ہیں، پوری گفتگو نہیں۔';

  @override
  String get p15CanBeWrong => 'ممکنہ تشویش — خودکار جانچ غلط ہو سکتی ہے۔';

  @override
  String get p15PreviewLoadFailed =>
      'پیش نظارہ لوڈ نہیں ہو سکا۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get p15ActionsHeader => 'آپ کیا کر سکتے ہیں';

  @override
  String p15TalkWithChild(String child) {
    return '$child سے بات کریں';
  }

  @override
  String p15HelpChildBlockContact(String child, String contact) {
    return '$contact کو بلاک کرنے میں $child کی مدد کریں';
  }

  @override
  String p15HelpBlockGuideBody(String child, String app, String contact) {
    return '$child کے ساتھ بیٹھیں اور مل کر $app کھولیں تاکہ $contact کو بلاک اور ان کے پیغامات میوٹ کیے جا سکیں۔';
  }

  @override
  String get p15AdjustLimits => 'اسکرین ٹائم اور سونے کا وقت ایڈجسٹ کریں';

  @override
  String get p15ReviewAppRules => 'ایپ کے اصولوں کا جائزہ لیں';

  @override
  String get p15IphoneNotYet => 'ابھی iPhone پر دستیاب نہیں';

  @override
  String get p14LevelUrgent => 'فوری';

  @override
  String get p14LevelCheckSoon => 'جلد دیکھیں';

  @override
  String get p14LevelInfo => 'معلومات';

  @override
  String get p14FilterAll => 'سب';

  @override
  String p14GroupedCount(int count, String time) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count بار · آخری $time',
      one: '1 بار · آخری $time',
    );
    return '$_temp0';
  }

  @override
  String webCategoryNotBlockedOn(String device) {
    return '$device پر بلاک نہیں ہوتا';
  }

  @override
  String webFilterIphoneCan(String device) {
    return '$device پر OSRA صرف بالغوں کی ویب سائٹس اور آپ کی شامل کردہ سائٹس بلاک کر سکتا ہے۔';
  }

  @override
  String get webCategoryNotOnIphone => 'iPhone پر نہیں';

  @override
  String webSitesFirstOnly(int count, String device) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    return '$device پر اس فہرست کی صرف پہلی $countString سائٹس شمار ہوتی ہیں۔';
  }

  @override
  String get webFilterIphoneBrowsers =>
      'iPhone پر یہ Safari اور دیگر براؤزرز میں کام کرتا ہے۔ محفوظ تلاش اور YouTube محدود موڈ ابھی iPhone پر دستیاب نہیں ہیں۔';

  @override
  String get p12NotBlockingYet => 'ابھی بلاکنگ فعال نہیں';

  @override
  String get p12IphoneBlockedSitesOnly =>
      'iPhone پر آپ کی بلاک کردہ سائٹس Safari اور دیگر براؤزرز میں بلاک رہتی ہیں۔ زمرے اور محفوظ تلاش ابھی iPhone پر دستیاب نہیں ہیں۔';

  @override
  String get p12AllowSite => 'سائٹ کی اجازت دیں';

  @override
  String get p12RecentlyBlocked => 'حال ہی میں بلاک کردہ';

  @override
  String get p12BlockSiteTitle => 'سائٹ بلاک کریں';

  @override
  String get p12AllowSiteTitle => 'سائٹ کی اجازت دیں';

  @override
  String get privacyMenu => 'رازداری اور ڈیٹا';

  @override
  String get privacyTitle => 'رازداری اور ڈیٹا';

  @override
  String get privacyKeptHeader =>
      'محفوظ رکھا جاتا ہے، پھر خودکار حذف ہو جاتا ہے';

  @override
  String get privacyFullDetails => 'مکمل تفصیلات';

  @override
  String get privacyRowExcerpts => 'نشان زد پیغامات کے حصے';

  @override
  String get privacyRowAlerts => 'الرٹس';

  @override
  String get privacyRowLocation => 'مقام کی تاریخ';

  @override
  String get privacyRowStoredIn => 'ذخیرہ کرنے کا مقام';

  @override
  String get privacyStorageFrankfurt => 'یورپی یونین (فرینکفرٹ، جرمنی)';

  @override
  String get privacyStorageStockholm => 'یورپی یونین (اسٹاک ہوم، سویڈن)';

  @override
  String get privacyStorageIreland => 'یورپی یونین (آئرلینڈ)';

  @override
  String reportWindowDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count دن',
      one: '1 دن',
    );
    return '$_temp0';
  }

  @override
  String privacyDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count دن',
      one: '1 دن',
    );
    return '$_temp0';
  }

  @override
  String privacyMonths(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count ماہ',
      one: '1 ماہ',
    );
    return '$_temp0';
  }

  @override
  String get privacyWhoCanSee => 'ڈیٹا کون دیکھ سکتا ہے';

  @override
  String get privacyWhoCanSeeDesc =>
      'خاندان کے بالغ افراد اور ہر فرد کیا دیکھ سکتا ہے';

  @override
  String get privacyManage => 'انتظام کریں';

  @override
  String get privacyCopyTitle => 'اپنے خاندان کے ڈیٹا کی کاپی حاصل کریں';

  @override
  String get privacyCopyDesc =>
      'اپنے سائن ان ای میل سے ہمیں ای میل کریں۔ ہم 1 ماہ کے اندر جواب دیتے ہیں۔';

  @override
  String get privacyCopyAction => 'ای میل کریں';

  @override
  String get privacyConsentTitle => 'ہر بچے کے لیے رضامندی';

  @override
  String get privacyConsentDesc => 'ہر بچے کی رضامندی کا جائزہ لیں یا واپس لیں';

  @override
  String get privacyOpen => 'کھولیں';

  @override
  String get privacyChooseChild => 'بچہ منتخب کریں';

  @override
  String get privacyNoChildren => 'ابھی کوئی بچہ شامل نہیں کیا گیا۔';

  @override
  String get privacyDeleteFamilyTitle => 'خاندانی اکاؤنٹ حذف کریں';

  @override
  String get privacyDeleteFamilyDesc =>
      'پورا خاندان اور ہر بچے کا ڈیٹا فوری طور پر حذف ہو جاتا ہے۔ اس کے لیے آپ کا پاس ورڈ درکار ہے۔';

  @override
  String get privacyDeleteSelfTitle => 'میرا اکاؤنٹ حذف کریں';

  @override
  String get privacyDeleteSelfDesc =>
      'صرف آپ کا اکاؤنٹ حذف ہوگا۔ خاندان بدستور موجود رہے گا۔';

  @override
  String get privacyDeleteAction => 'حذف کریں…';

  @override
  String get privacyLoadFailed =>
      'محفوظ ڈیٹا کی تفصیلات لوڈ نہیں ہو سکیں۔ انٹرنیٹ کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get privacyLoadFailedServer =>
      'ابھی یہ لوڈ نہیں ہو سکا۔ تھوڑی دیر بعد دوبارہ کوشش کریں۔';

  @override
  String get privacyRetry => 'دوبارہ کوشش کریں';

  @override
  String get homeTabHome => 'ہوم';

  @override
  String get homeTabFamily => 'والدین';

  @override
  String get homeTabSettings => 'ترتیبات';

  @override
  String get homeFilterAll => 'سب';

  @override
  String get homeNeedsYou => 'توجہ درکار';

  @override
  String homeSafetyAlertsToReview(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'جائزے کے لیے $count حفاظتی الرٹس',
      one: 'جائزے کے لیے 1 حفاظتی الرٹ',
    );
    return '$_temp0';
  }

  @override
  String homeDurationHoursMinutes(String hours, String minutes) {
    return '$hours $minutes';
  }

  @override
  String homeRecordedOfLimit(String used, String limit) {
    return '$used ریکارڈ شدہ · حد $limit';
  }

  @override
  String homeRecordedOnly(Object used) {
    return '$used ریکارڈ شدہ';
  }

  @override
  String homeLimitOnly(Object limit) {
    return 'حد $limit';
  }

  @override
  String homeRecordedNoLimit(Object used) {
    return '$used ریکارڈ شدہ · آج کوئی حد نہیں';
  }

  @override
  String get homeNoLimitToday => 'آج کوئی حد نہیں';

  @override
  String get homeRecordedUnavailable =>
      'آج کا ریکارڈ شدہ وقت ابھی دستیاب نہیں ہے۔';

  @override
  String get homeNoDailyLimitSet => 'کوئی روزانہ حد مقرر نہیں ہے';

  @override
  String get homeLimitUnavailable => 'حد ابھی دستیاب نہیں ہے';

  @override
  String homeTimeLeft(String duration) {
    return '$duration باقی';
  }

  @override
  String homeOfLimit(String limit) {
    return '$limit میں سے';
  }

  @override
  String get homeSeenJustNow => 'ابھی آن لائن دیکھا گیا';

  @override
  String homeSeenAgo(String duration) {
    return '$duration پہلے دیکھا گیا';
  }

  @override
  String homeOfflineFor(String duration) {
    return '$duration سے آف لائن';
  }

  @override
  String get homeStateAtSchool => 'اسکول میں';

  @override
  String get homeStateBedtime => 'سونے کا وقت';

  @override
  String get homeStateFreeTime => 'فارغ وقت';

  @override
  String get homeStateHomework => 'ہوم ورک';

  @override
  String get homeStatePaused => 'موقوف';

  @override
  String homeBatteryPct(String pct) {
    return 'بیٹری $pct';
  }

  @override
  String get homeBonusPlus15 => '+15 منٹ';

  @override
  String get homeBonusPlus30 => '+30 منٹ';

  @override
  String get homeBonusPlus1h => '+1 گھنٹہ';

  @override
  String get homeBonusPlus2h => '+2 گھنٹے';

  @override
  String get homeBonusRestOfToday => 'آج کا باقی دن';

  @override
  String get homeBonusRestOfTodayGranted =>
      'آج کے باقی دن کے لیے کوئی حد نہیں۔';

  @override
  String get homePauseInternet => 'انٹرنیٹ روکیں';

  @override
  String get homeResumeInternet => 'انٹرنیٹ بحال کریں';

  @override
  String get homeLockAllDevices => 'لاک کریں';

  @override
  String get homeUnlockAllDevices => 'ان لاک کریں';

  @override
  String get homeNotYetAvailable => 'ابھی دستیاب نہیں';

  @override
  String get homeNotYetOnIphone => 'ابھی iPhone پر دستیاب نہیں';

  @override
  String get homeIosExtraTimeNotYet =>
      'اضافی وقت ابھی iPhone پر دستیاب نہیں ہے۔';

  @override
  String get homeIosAutoLiftNote =>
      'iPhone پر لاک اور انٹرنیٹ روکنا 24 گھنٹے بعد خود بخود ختم ہو جاتے ہیں۔ زیادہ دیر کے لیے دوبارہ لاک کریں۔';

  @override
  String get homeKeepBlocked => 'بلاک رکھیں';

  @override
  String get homeNotToday => 'آج نہیں';

  @override
  String homeTimeRequestTitle(String child, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$child نے $minutes مزید منٹ اسکرین ٹائم مانگا',
      one: '$child نے 1 مزید منٹ اسکرین ٹائم مانگا',
    );
    return '$_temp0';
  }

  @override
  String homeAccessRequestTitle(String child, String app) {
    return '$child نے $app کھولنے کی اجازت مانگی';
  }

  @override
  String get homeSentToPhone => 'فون پر بھیج دیا گیا';

  @override
  String homeSendingBonusSnack(String duration) {
    return 'آج کے لیے $duration شامل کیا جا رہا ہے';
  }

  @override
  String get homeExampleBadge => 'مثال';

  @override
  String get p01WelcomeSubtitle => 'آپ کے خاندان کے ڈیجیٹل دن کی واضح جھلک۔';

  @override
  String get p01ExampleBadge => 'مثال';

  @override
  String get p01NoAdsLine =>
      'کوئی اشتہار نہیں۔ آپ کے خاندان کا ڈیٹا کبھی فروخت نہیں کیا جاتا۔';

  @override
  String get p01PreviewScreenTimeValue => '1 گھنٹہ 20 منٹ باقی';

  @override
  String get p01PreviewBedtimeValue => '21:30 تا 07:00';

  @override
  String get p01PreviewAppsValue => '2 بلاک شدہ';

  @override
  String get p01PreviewLocationValue => 'اسکول میں';

  @override
  String appsFilterAllowed(Object count) {
    return 'اجازت یافتہ ($count)';
  }

  @override
  String appsLimitSheetTitle(Object app) {
    return '$app کے لیے روزانہ حد';
  }

  @override
  String get appsNoLimit => 'کوئی حد نہیں';

  @override
  String get appsIphoneNoAppList =>
      'iPhone ابھی اپنی ایپس کی فہرست نہیں بھیجتا۔';

  @override
  String get p14DayToday => 'آج';

  @override
  String get p14DayYesterday => 'گزشتہ کل';

  @override
  String get locationP13AllChildren => 'سب';

  @override
  String get locationP13Refresh => 'ریفریش کریں';

  @override
  String get locationP13Refreshing => 'جانچ جاری ہے…';

  @override
  String get locationP13Directions => 'سمتیں';

  @override
  String get locationP13EarlierToday => 'آج پہلے';

  @override
  String get locationP13EarlierTodayEmpty =>
      'آج اس سے پہلے کوئی مقام ریکارڈ نہیں ہوا۔';

  @override
  String get locationP13SavedPlacesTitle => 'محفوظ مقامات';

  @override
  String get locationP13AddPlace => 'مقام شامل کریں';

  @override
  String get locationP13AlertsEnterLeave => 'آمد اور روانگی کے الرٹس';

  @override
  String get locationP13AlertsEnterOnly => 'آمد کا الرٹ';

  @override
  String get locationP13AlertsLeaveOnly => 'روانگی کا الرٹ';

  @override
  String get locationP13AlertsOff => 'الرٹس بند';

  @override
  String get locationP13NoLocationYet => 'ابھی تک کوئی مقام موصول نہیں ہوا۔';

  @override
  String get locationP13RingNotYetOnIphone => 'ابھی iPhone پر دستیاب نہیں';

  @override
  String locationP13RadiusMeters(String meters) {
    return '$meters میٹر دائرہ';
  }

  @override
  String hoursMinutesShort(int hours, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      hours,
      locale: localeName,
      other: '$hours گھنٹے',
      one: '1 گھنٹہ',
    );
    return '$_temp0 $minutes منٹ';
  }

  @override
  String get insightsNoDailyLimit => 'کوئی روزانہ حد نہیں';

  @override
  String insightsBonusIncluded(String minutes) {
    return '+$minutes اضافی';
  }

  @override
  String insightsRingUsedOfLimit(String used, String limit) {
    return '$limit میں سے $used';
  }

  @override
  String insightsRingOverLimit(String minutes) {
    return 'حد سے $minutes زیادہ';
  }

  @override
  String insightsRingLeft(String minutes) {
    return '$minutes باقی';
  }

  @override
  String get insightsRecordedScreenTime => 'ریکارڈ شدہ اسکرین ٹائم';

  @override
  String get insightsRecordedMayBeIncomplete =>
      'ریکارڈ شدہ وقت نامکمل ہو سکتا ہے یا بعد میں تبدیل ہو سکتا ہے۔';

  @override
  String insightsRingRecordedOnly(String used) {
    return '$used ریکارڈ شدہ';
  }

  @override
  String insightsRingLimitOnly(String limit) {
    return 'حد $limit';
  }

  @override
  String get insightsAttributedToApps => 'ایپس کا مجموعی وقت';

  @override
  String get insightsAttributedCenterCaption => 'تمام ایپس میں';

  @override
  String get insightsAppTimesMayDiffer =>
      'ایپس کے اوقات کا مجموعہ ریکارڈ شدہ اسکرین ٹائم سے زیادہ یا کم ہو سکتا ہے۔';

  @override
  String get insightsAppBreakdownUnavailable =>
      'اس مدت کے لیے ایپس کی تفصیل دستیاب نہیں ہے';

  @override
  String insightsBreakdownHeaderA11y(String basis, String total) {
    return '$basis، $total';
  }

  @override
  String insightsAppShareA11y(String app, String amount, int pct) {
    return '$app، $amount، $pct فیصد';
  }

  @override
  String insightsTrendRecordedPeakAndAvg(String peak, String avg) {
    return 'ریکارڈ شدہ وقت · زیادہ سے زیادہ $peak · روزانہ اوسط $avg';
  }

  @override
  String get insightsTrendDayList => 'ہر دن کا ریکارڈ شدہ وقت';

  @override
  String insightsTrendDayPointA11y(String date, String amount) {
    return '$date، ریکارڈ شدہ وقت: $amount';
  }

  @override
  String get insightsCategoriesTitle => 'زمرے کے لحاظ سے وقت';

  @override
  String get insightsAllCategories => 'سب';

  @override
  String get insightsCategorySocial => 'سوشل میڈیا';

  @override
  String get insightsCategoryVideo => 'ویڈیو اور آڈیو';

  @override
  String get insightsCategoryGames => 'گیمز';

  @override
  String get insightsCategoryBrowsing => 'براؤزنگ';

  @override
  String get insightsCategoryLearning => 'سیکھنا';

  @override
  String get insightsCategoryCommunication => 'پیغام رسانی';

  @override
  String get insightsCategoryOther => 'دیگر';

  @override
  String get insightsAppsTitle => 'ایپس';

  @override
  String get insightsSortTime => 'وقت کے لحاظ سے';

  @override
  String get insightsSortCategory => 'زمرے کے لحاظ سے';

  @override
  String get insightsTrendTitle => 'روزانہ رجحان';

  @override
  String get insightsTrendLimitLine => 'روزانہ حد';

  @override
  String insightsTrendPeakAndAvg(String peak, String avg) {
    return 'زیادہ سے زیادہ $peak · روزانہ اوسط $avg';
  }

  @override
  String get insightsTimelineTitle => 'سرگرمی کی ٹائم لائن';

  @override
  String get insightsTimelineEmpty => 'اس مدت میں کوئی حالیہ سرگرمی نہیں';

  @override
  String insightsTimelineShowAll(int count) {
    return 'سب دکھائیں ($count)';
  }

  @override
  String get insightsTimelineShowLess => 'کم دکھائیں';

  @override
  String get insightsTimelineBlockedSite => 'بلاک کردہ سائٹ';

  @override
  String get insightsTimelineVisitedSite => 'وزٹ کردہ سائٹ';

  @override
  String get insightsTimelineSocialConcern => 'جائزے کے لیے پیغام';

  @override
  String get insightsTimelineCall => 'فون کال';

  @override
  String get insightsTimelineSms => 'ٹیکسٹ پیغام';

  @override
  String get insightsTimelineLocked => 'ڈیوائس لاک ہے';

  @override
  String insightsSharePercent(int pct) {
    return '$pct%';
  }

  @override
  String get registerCheckInbox =>
      'جاری رکھنے کے لیے اپنا ای میل ان باکس چیک کریں۔';

  @override
  String get verifyEmailTitle => 'اپنے ای میل کی تصدیق کریں';

  @override
  String verifyEmailBody(String email) {
    return 'ہم نے $email پر ایک لنک بھیجا ہے۔ OSRA کا سیٹ اپ مکمل کرنے کے لیے اسے کھولیں۔ آپ اسے کسی بھی ڈیوائس پر کھول سکتے ہیں۔';
  }

  @override
  String get verifyEmailCheckButton => 'میں نے تصدیق کر دی ہے';

  @override
  String get verifyEmailNotYet =>
      'ابھی تصدیق نہیں ہوئی۔ پہلے ای میل میں موجود لنک کھولیں، پھر دوبارہ کوشش کریں۔';

  @override
  String get verifyEmailCheckFailed =>
      'ای میل کی تصدیق چیک نہیں ہو سکی۔ دوبارہ کوشش کریں۔';

  @override
  String get verifyEmailResend => 'نیا لنک بھیجیں';

  @override
  String get verifyEmailResent =>
      'اگر ای میل موصول نہیں ہوئی تو نیا لنک راستے میں ہے۔ اپنا اسپام فولڈر بھی چیک کریں۔';

  @override
  String get verifyEmailResendFailed =>
      'لنک بھیجا نہیں جا سکا۔ انٹرنیٹ کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String verifyEmailSendFailed(String email) {
    return 'ہم $email پر ای میل نہیں بھیج سکے۔ چند منٹ بعد دوبارہ کوشش کریں۔';
  }

  @override
  String get phoneSectionTitle => 'SMS کوڈز';

  @override
  String get phoneSectionBody =>
      'ٹیکسٹ پیغام کے ذریعے 6 ہندسوں کا سائن ان کوڈ حاصل کریں۔ اگر آپ نے تصدیقی ایپ بھی سیٹ اپ کی ہے تو OSRA اس کا کوڈ طلب کرے گا۔';

  @override
  String get phoneStatusNone => 'کوئی فون نمبر شامل نہیں';

  @override
  String phoneStatusVerified(String masked) {
    return '$masked پر ختم ہونے والا فون نمبر';
  }

  @override
  String get smsStatusOn => 'SMS کوڈز آن ہیں';

  @override
  String get smsStatusOff => 'SMS کوڈز بند ہیں';

  @override
  String get phoneAddButton => 'فون نمبر شامل کریں';

  @override
  String get phoneChangeButton => 'فون نمبر تبدیل کریں';

  @override
  String get smsTurnOnButton => 'SMS کوڈز آن کریں';

  @override
  String get smsTurnOffButton => 'SMS کوڈز بند کریں';

  @override
  String get smsSignOutNote =>
      'کوڈز آن یا بند کرنے یا نمبر تبدیل کرنے سے آپ اس ڈیوائس سمیت تمام ڈیوائسز سے سائن آؤٹ ہو جائیں گے۔';

  @override
  String get phoneStatusLoadFailed =>
      'آپ کے فون کی ترتیبات لوڈ نہیں ہو سکیں۔ دوبارہ کوشش کریں۔';

  @override
  String get phoneVerifyTitle => 'اپنے فون نمبر کی تصدیق کریں';

  @override
  String get phoneChangeTitle => 'اپنا فون نمبر تبدیل کریں';

  @override
  String phoneNumberHelper(String example) {
    return 'ملک کا کوڈ شامل کریں، مثلاً $example۔';
  }

  @override
  String get phoneSendCode => 'کوڈ بھیجیں';

  @override
  String phoneCodeSent(String masked) {
    return 'ہم نے $masked پر ختم ہونے والے نمبر پر 6 ہندسوں کا کوڈ بھیجا ہے۔';
  }

  @override
  String get phoneCodeLabel => 'کوڈ';

  @override
  String get phoneConfirmButton => 'تصدیق کریں';

  @override
  String get phoneResend => 'نیا کوڈ بھیجیں';

  @override
  String phoneVerifiedDone(String masked) {
    return '$masked پر ختم ہونے والے نمبر کی تصدیق ہو گئی ہے۔';
  }

  @override
  String get smsLoginTitle => 'ٹیکسٹ پیغام سے کوڈ درج کریں';

  @override
  String smsLoginBody(String masked) {
    return 'ہم نے $masked پر ختم ہونے والے فون پر 6 ہندسوں کا کوڈ بھیجا ہے۔ یہ 5 منٹ میں ختم ہو جائے گا۔';
  }

  @override
  String get smsLoginVerify => 'تصدیق کریں اور سائن ان کریں';

  @override
  String get smsLoginCantGetCode => 'کوڈ نہیں ملا؟ ریکوری کوڈ استعمال کریں';

  @override
  String get smsLoginStartOver => 'دوبارہ شروع کریں';

  @override
  String get securitySignedOutNotice =>
      'آپ کی سائن ان ترتیبات تبدیل ہو گئیں، اس لیے آپ کو تمام ڈیوائسز سے سائن آؤٹ کر دیا گیا۔ دوبارہ سائن ان کریں۔';

  @override
  String phoneErrInvalidNumber(String example) {
    return 'ملک کے کوڈ کے ساتھ پورا نمبر درج کریں، مثلاً $example۔';
  }

  @override
  String get phoneErrCountry =>
      'اس ملک کے نمبروں کے لیے SMS کوڈز ابھی دستیاب نہیں ہیں۔';

  @override
  String get phoneErrAuthenticatorNeeded =>
      'اپنی شناخت کی تصدیق کے لیے تصدیقی ایپ سے موجودہ کوڈ درج کریں۔';

  @override
  String get phoneErrCooldown =>
      'ہم نے ابھی کوڈ بھیجا ہے۔ نیا کوڈ مانگنے سے پہلے 1 منٹ انتظار کریں۔';

  @override
  String get phoneErrDailyLimit =>
      'آپ آج بہت زیادہ کوڈز مانگ چکے ہیں۔ کل دوبارہ کوشش کریں یا ریکوری کوڈ استعمال کریں۔';

  @override
  String get phoneErrSmsUnavailable =>
      'ہم ابھی ٹیکسٹ پیغامات نہیں بھیج سکتے۔ چند منٹ بعد دوبارہ کوشش کریں۔';

  @override
  String get phoneErrSmsDisabled => 'SMS کوڈز فی الحال بند ہیں۔';

  @override
  String get phoneErrDeliveryFailed =>
      'اس نمبر پر ٹیکسٹ پیغام نہیں بھیجا جا سکا۔ نمبر چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get phoneErrWrongCode =>
      'یہ کوڈ درست نہیں ہے۔ ٹیکسٹ پیغام چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get phoneErrExpired =>
      'اس کوڈ کی مدت ختم ہو چکی ہے۔ نیا کوڈ طلب کریں۔';

  @override
  String get phoneErrTooManyWrong =>
      'بہت زیادہ غلط کوڈز درج کیے گئے۔ نیا کوڈ مانگیں یا ریکوری کوڈ استعمال کریں۔';

  @override
  String get phoneErrNotVerified =>
      'پہلے فون نمبر شامل کریں اور اس کی تصدیق کریں۔';

  @override
  String get smsErrUnavailableAtLogin =>
      'ہم آپ کے فون پر کوڈ نہیں بھیج سکے۔ ریکوری کوڈ استعمال کریں یا دو مرحلہ توثیق ری سیٹ کریں۔';

  @override
  String get smsErrUseAuthenticator =>
      'سائن ان کرنے کے لیے اپنی تصدیقی ایپ کا کوڈ استعمال کریں۔';

  @override
  String get socialContextBeforeLabel => 'پہلے کے پیغامات';

  @override
  String get socialContextFlaggedLabel => 'نشان زد پیغام';

  @override
  String get socialContextAfterLabel => 'بعد کے پیغامات';

  @override
  String get socialContextDirectionInbound => 'موصول شدہ';

  @override
  String get socialContextDirectionOutbound => 'بھیجا گیا';

  @override
  String socialAlertSentToContact(String contact) {
    return '$contact کو بھیجا گیا';
  }

  @override
  String socialAlertChatWithContact(String contact) {
    return '$contact کے ساتھ چیٹ';
  }

  @override
  String get socialContextDirectionUnknown =>
      'بھیجنے والے کی تصدیق نہیں ہو سکی';

  @override
  String get chatNameUncertainTitle => 'چیٹ کا نام یقینی نہیں';

  @override
  String get chatNameUncertainBody =>
      'ہم یقین سے نہیں بتا سکے کہ یہ پیغام کس چیٹ سے آیا ہے۔ اگر یہ پیغام پریشان کن ہے تو اپنے بچے سے بات کریں اور ساتھ مل کر اس کا فون دیکھیں۔';

  @override
  String get chatNameUncertainButton => 'ٹھیک ہے';

  @override
  String deleteChildButton(String child) {
    return '$child کو OSRA سے ہٹائیں';
  }

  @override
  String deleteChildTitle(String child) {
    return '$child کو ہٹائیں؟';
  }

  @override
  String deleteChildBody(String child) {
    return 'اس سے $child کے اصول، الرٹس، سرگرمی اور مقام کی تاریخ مستقل طور پر حذف ہو جائے گی اور ان کے فونز کا رابطہ ختم ہو جائے گا۔ وہ فونز محفوظ نہیں رہیں گے۔ یہ عمل واپس نہیں ہو سکتا۔';
  }

  @override
  String get deleteChildConfirm => 'مستقل طور پر ہٹائیں';

  @override
  String get deleteChildWrongProof =>
      'پاس ورڈ یا کوڈ درست نہیں ہے۔ کچھ بھی ہٹایا نہیں گیا۔';

  @override
  String get deleteChildRateLimited =>
      'بہت زیادہ کوششیں ہو چکی ہیں۔ چند منٹ انتظار کریں اور دوبارہ کوشش کریں۔ کچھ بھی ہٹایا نہیں گیا۔';

  @override
  String deleteChildFailed(String child) {
    return 'ہم تصدیق نہیں کر سکے کہ $child کو ہٹایا گیا یا نہیں۔ دوبارہ کوشش کرنے سے پہلے اپنے خاندان کی فہرست چیک کریں۔';
  }

  @override
  String deleteChildDone(String child) {
    return '$child کو ہٹا دیا گیا ہے۔ ان کے فونز اب محفوظ نہیں ہیں۔';
  }

  @override
  String get alertCategoryChildDeleted => 'بچہ ہٹایا گیا';

  @override
  String alertTitleChildDeleted(String child) {
    return '$child کو ہٹا دیا گیا';
  }

  @override
  String alertBodyChildDeleted(String who, String child) {
    return '$who نے $child کو OSRA پر آپ کے خاندان سے ہٹا دیا۔ $child کا ڈیٹا حذف ہو گیا ہے اور ان کے فونز اب محفوظ نہیں ہیں۔ اگر یہ غلطی سے ہوا تو $who دوبارہ $child کو شامل کر کے فونز جوڑ سکتے ہیں۔';
  }

  @override
  String alertBodyChildDeletedNoName(String who) {
    return '$who نے ایک بچے کو OSRA پر آپ کے خاندان سے ہٹا دیا۔ بچے کا ڈیٹا حذف ہو گیا ہے اور ان کی ڈیوائسز اب محفوظ نہیں ہیں۔ آپ کے خاندان کی فہرست دکھاتی ہے کہ کون اب بھی شامل ہے۔ اگر یہ غلطی سے ہوا تو $who دوبارہ اس بچے کو شامل کر کے ان کی ڈیوائسز جوڑ سکتے ہیں۔';
  }

  @override
  String get alertTitleLocationDisabled => 'مقام بند کر دیا گیا';

  @override
  String get alertBodyLocationDisabled =>
      'اس ڈیوائس پر مقام کی خدمات بند کر دی گئی ہیں۔ جب تک مقام دوبارہ آن نہ کیا جائے دیگر ایپس بلاک رہیں گی۔';

  @override
  String get alertTitleLocationRestored => 'مقام دوبارہ آن ہو گیا';

  @override
  String get alertBodyLocationRestored =>
      'اس ڈیوائس پر مقام دوبارہ آن ہو گیا ہے۔ معمول کا استعمال بحال ہو گیا ہے۔';

  @override
  String get alertTitleAccessibilityRestored =>
      'رسائی کی سہولت دوبارہ آن ہو گئی';

  @override
  String get alertBodyAccessibilityRestored =>
      'اس ڈیوائس پر رسائی کی سہولت دوبارہ آن ہو گئی ہے۔ تحفظ بحال ہو گیا ہے۔';

  @override
  String commandRefusedLocationServicesDisabled(String command, String device) {
    return '$command نہیں چل سکا کیونکہ $device پر مقام بند ہے۔ آلے کی ترتیبات میں مقام آن کریں اور دوبارہ کوشش کریں۔';
  }

  @override
  String get homeAddPhoneTitle => 'اپنا فون نمبر شامل کریں';

  @override
  String get homeAddPhoneBody =>
      'ایک تصدیق شدہ فون نمبر شامل کریں تاکہ آپ کا بچہ \"والدین کو کال کریں\" پر ٹیپ کر کے آپ سے رابطہ کر سکے۔';

  @override
  String get alertMarkReviewed => 'جائزہ مکمل نشان زد کریں';

  @override
  String get alertMarkAllReviewed => 'سب کا جائزہ مکمل نشان زد کریں';

  @override
  String get alertReviewed => 'جائزہ مکمل';

  @override
  String durationMinutes(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes منٹ',
      one: '1 منٹ',
    );
    return '$_temp0';
  }

  @override
  String durationHours(int hours) {
    String _temp0 = intl.Intl.pluralLogic(
      hours,
      locale: localeName,
      other: '$hours گھنٹے',
      one: '1 گھنٹہ',
    );
    return '$_temp0';
  }

  @override
  String durationHoursMinutes(int hours, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      hours,
      locale: localeName,
      other: '$hours گھنٹے',
      one: '1 گھنٹہ',
    );
    String _temp1 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes منٹ',
      one: '1 منٹ',
    );
    return '$_temp0 اور $_temp1';
  }

  @override
  String dailyLimitDuration(String duration) {
    return 'روزانہ حد: $duration';
  }

  @override
  String weekendLimitDuration(String duration) {
    return 'ویک اینڈ کی حد: $duration';
  }

  @override
  String screenTimeTodayBadge(String day, String limitName, String duration) {
    return 'آج ($day): $limitName، $duration';
  }

  @override
  String screenTimeDaysRange(String firstDay, String lastDay) {
    return '$firstDay تا $lastDay';
  }

  @override
  String screenTimeNotTodayNote(String days, String otherLimit) {
    return 'یہ حد $days کے لیے لاگو ہے۔ آج $otherLimit لاگو ہے۔';
  }

  @override
  String get screenTimeAlsoChangeToday => 'آج کی حد بھی تبدیل کریں';

  @override
  String screenTimeTodayChanged(String duration) {
    return 'آج کی حد اب $duration ہے۔';
  }

  @override
  String get screenTimeTodayChip => 'آج';

  @override
  String get screenTimeLimitDaily => 'روزانہ حد';

  @override
  String get screenTimeLimitWeekend => 'ویک اینڈ کی حد';

  @override
  String alertBodySearchFlagged(String engine) {
    return '$engine پر ایک تشویشناک تلاش کی گئی۔';
  }

  @override
  String get alertBodySearchFlaggedInApp =>
      'کسی ایپ کے اندر تشویشناک تلاش کی گئی۔';

  @override
  String get alertBodySearchFlaggedGoogleApp =>
      'گوگل ایپ میں ایک تشویشناک تلاش کی گئی۔';

  @override
  String get alertBodySearchFlaggedBrowser =>
      'براؤزر میں ایک تشویشناک تلاش کی گئی۔';

  @override
  String get searchSourceGoogleApp => 'گوگل ایپ';

  @override
  String get searchSourceInApp => 'ایپ کے اندر تلاش';

  @override
  String get searchSourceBrowser => 'براؤزر';

  @override
  String get searchAlertSearchedLabel => 'تلاش کیا گیا';

  @override
  String searchAlertMoreSearches(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'اس دوران $count مزید تلاشیں',
      one: 'اس دوران 1 مزید تلاش',
    );
    return '$_temp0';
  }

  @override
  String get searchAlertWordsUnavailable => 'تلاش کے الفاظ اب دستیاب نہیں ہیں۔';

  @override
  String scheduleOverlapSchool(String days) {
    return 'یہ $days کو اسکول کے اوقات سے متصادم ہے۔ ان میں سے ایک تبدیل کریں۔';
  }

  @override
  String get weekdayAllDays => 'تمام دن';

  @override
  String get notifyLevelsTitle => 'اطلاعات';

  @override
  String get notifyLevelsRowLabel => 'الرٹ کی اطلاعات';

  @override
  String get notifyLevelsIntro =>
      'منتخب کریں کہ یہ فون آپ کو ہر قسم کے الرٹ کے بارے میں کیسے مطلع کرے۔ آپ جو بھی منتخب کریں، ہر الرٹ پھر بھی الرٹس میں محفوظ رہتا ہے۔';

  @override
  String get notifyLevelsGroupSafety => 'تحفظ';

  @override
  String get notifyLevelsGroupActivity => 'سرگرمی';

  @override
  String get notifyLevelAlert => 'آواز';

  @override
  String get notifyLevelQuiet => 'خاموش';

  @override
  String get notifyLevelAlertHint => 'آواز کے ساتھ، لاک اسکرین پر';

  @override
  String get notifyLevelQuietHint => 'بغیر آواز کے؛ پھر بھی آپ کی اطلاعات میں';

  @override
  String get notifyLevelAppOnlyHint =>
      'کوئی اطلاع نہیں۔ صرف الرٹس میں دکھایا جائے گا';

  @override
  String get notifyLevelLocked => 'آپ کے بچے کی حفاظت کے لیے ہمیشہ آن';

  @override
  String notifyLevelsOffConfirmTitle(String category) {
    return '$category کی اطلاعات بند کریں؟';
  }

  @override
  String get notifyLevelsOffConfirmBody =>
      'آپ کو ان الرٹس کی کوئی اطلاع نہیں ملے گی۔ یہ پھر بھی الرٹس میں نظر آتے رہیں گے۔';

  @override
  String get notifyLevelsOffConfirm => 'بند کریں';

  @override
  String get notifyLevelsLoadFailed =>
      'اطلاعات کی ترتیبات لوڈ نہیں ہو سکیں۔ انٹرنیٹ کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get notifyLevelsSummaryDefault => 'سب آن';

  @override
  String get notifyLevelsSummaryCustom => 'حسب ضرورت';

  @override
  String notifyLevelsQuietConfirmTitle(String category) {
    return '$category کو خاموش کریں؟';
  }

  @override
  String get notifyLevelsQuietConfirmBody =>
      'یہ الرٹس بغیر آواز کے آئیں گے، اس لیے ممکن ہے آپ فوری طور پر نہ دیکھ سکیں۔ یہ پھر بھی الرٹس میں نظر آتے رہیں گے۔';

  @override
  String get notifyLevelsQuietConfirm => 'خاموش کریں';

  @override
  String get notifyLevelsFamilyMuted =>
      'خلاصہ کی ترجیحات میں پورے خاندان کے لیے پُش اطلاعات بند ہیں۔ دوبارہ آن کرنے تک اس فون پر صرف SOS اور تحفظ کے الرٹس موصول ہوں گے۔';

  @override
  String get notifyLevelsNoAlertAccess =>
      'اس خاندان میں آپ کے کردار میں الرٹس شامل نہیں ہیں، اس لیے اس فون پر الرٹ کی اطلاعات نہیں آتیں۔ خاندان کا مالک اسے تبدیل کر سکتا ہے۔';

  @override
  String get alertTitleAgentUpdated => 'ایک فون پر OSRA Kids اپ ڈیٹ ہوا';

  @override
  String get alertTitleDeviceSilent => 'ایک آلے نے رپورٹ بھیجنا بند کر دیا';

  @override
  String get alertTitleProtectionOff => 'OSRA کا تحفظ بند کر دیا گیا';

  @override
  String get alertTitleAdminRemoved => 'ان انسٹال تحفظ بند کر دیا گیا';

  @override
  String get alertTitleRemovalAttempt => 'کسی نے تحفظ ہٹانے کی کوشش کی';

  @override
  String get alertTitlePinLocked => 'والدین کے PIN کی بہت زیادہ غلط کوششیں';

  @override
  String get alertTitleFilterOff => 'ویب فلٹر منقطع ہو گیا';

  @override
  String get alertTitleFilterBypassed => 'ویب فلٹر کو بائی پاس کیا گیا';

  @override
  String get alertTitleOverlayRevoked => 'بلاک اسکرین کی اجازت ہٹا دی گئی';

  @override
  String alertBodyDeviceRestarted(String model) {
    return '$model دوبارہ شروع ہوا۔';
  }

  @override
  String get alertBodyWebThreat =>
      'اس ڈیوائس نے ایک بلاک شدہ سائٹ سے منسلک ہونے کی کوشش کی اور OSRA نے اسے روک دیا۔ ایسا پس منظر میں بھی ہو سکتا ہے، چاہے کسی نے صفحہ نہ کھولا ہو۔';

  @override
  String alertBodyWebThreatNamed(String site) {
    return 'اس ڈیوائس نے $site سے منسلک ہونے کی کوشش کی اور OSRA نے اسے روک دیا۔ ایسا پس منظر میں بھی ہو سکتا ہے، چاہے کسی نے صفحہ نہ کھولا ہو۔';
  }

  @override
  String get alertBodyAppBlocked =>
      'آپ کے بچے نے ایک بلاک شدہ ایپ کھولنے کی کوشش کی۔';

  @override
  String get alertBodyScreenTimeExceeded =>
      'آپ کے بچے نے اسکرین ٹائم کی حد پوری کر لی ہے۔';

  @override
  String get alertBodyGeofenceGeneric =>
      'محفوظ شدہ مقام کے قریب آپ کے بچے کی لوکیشن تبدیل ہوئی۔';

  @override
  String get alertBodySos =>
      'آپ کے بچے نے SOS الرٹ بھیجا ہے۔ خیریت معلوم کرنے کے لیے OSRA کھولیں۔';

  @override
  String get alertBodyAiConcern =>
      'تشویش ناک مواد کی نشاندہی ہوئی۔ جائزہ لینے کے لیے OSRA کھولیں۔';

  @override
  String get alertBodyCyberbullying =>
      'ممکنہ سائبر بُلنگ کی نشاندہی ہوئی۔ جائزہ لینے کے لیے OSRA کھولیں۔';

  @override
  String get alertBodySelfHarm =>
      'ممکنہ خود کو نقصان پہنچانے کے خطرے کی نشاندہی ہوئی۔ جائزہ لینے کے لیے OSRA کھولیں۔';

  @override
  String get alertBodyGrooming =>
      'ممکنہ گرومنگ کی نشاندہی ہوئی۔ جائزہ لینے کے لیے OSRA کھولیں۔';

  @override
  String get alertBodyTamper =>
      'OSRA کے تحفظ کو آپ کی توجہ درکار ہے۔ کیا ہوا یہ دیکھنے کے لیے OSRA کھولیں۔';

  @override
  String get alertBodyAgentUpdated => 'ایک فون پر OSRA Kids اپ ڈیٹ ہوا۔';

  @override
  String alertBodyAgentUpdatedVersioned(String build) {
    return 'ایک فون پر OSRA Kids کو بلڈ $build پر اپ ڈیٹ کر دیا گیا۔';
  }

  @override
  String alertBodyDeviceReplaced(String newModel) {
    return '$newModel دوبارہ OSRA سے منسلک ہوا اور اس کا پرانا اندراج ہٹا دیا گیا۔ اگر یہ آپ نے نہیں کیا تو اپنے بچے کی ڈیوائسز چیک کریں۔';
  }

  @override
  String get alertBodyVpnDetected =>
      'ایک ایسا VPN ملا ہے جو OSRA کے تحفظ کو بائی پاس کر سکتا ہے۔';

  @override
  String alertBodyAppFirstUsed(String app, String child) {
    return '$child کے فون پر $app پہلی بار کھولی گئی۔';
  }

  @override
  String get alertBodyAppFirstUsedNoName =>
      'آپ کے بچے کے فون پر ایک نئی ایپ پہلی بار کھولی گئی۔';

  @override
  String alertBodyAppInstalled(String app, String child) {
    return '$child کے فون پر $app انسٹال کی گئی۔';
  }

  @override
  String get alertBodyInstallNoName =>
      'آپ کے بچے کے فون پر ایک نئی ایپ انسٹال کی گئی۔';

  @override
  String get alertBodyUnknownContact =>
      'کسی نامعلوم شخص نے آپ کے بچے سے رابطہ کیا۔';

  @override
  String get alertBodyRingGeneric => 'فون کی گھنٹی کے بارے میں ایک اپ ڈیٹ ہے۔';

  @override
  String get alertBodyGeneric => 'اس الرٹ کا جائزہ لینے کے لیے OSRA کھولیں۔';

  @override
  String get alertOnlyInEnglish =>
      'یہ الرٹ ابھی آپ کی زبان میں دستیاب نہیں ہے، اس لیے یہ انگریزی میں دکھایا جا رہا ہے۔ OSRA ایپ کی اپ ڈیٹ سے یہ بدل سکتا ہے۔';

  @override
  String alertBodyDeviceSilent(String model, int minutes) {
    return '$model نے $minutes منٹ سے رپورٹ نہیں بھیجی۔';
  }

  @override
  String alertBodyGeofenceEnter(String label) {
    return 'آپ کا بچہ $label میں داخل ہوا۔';
  }

  @override
  String alertBodyGeofenceExit(String label) {
    return 'آپ کا بچہ $label سے نکل گیا۔';
  }

  @override
  String alertCrossingWasAt(String time) {
    return 'یہ بوقت $time ہوا۔';
  }

  @override
  String alertCrossingWasOn(String date, String time) {
    return 'یہ $date، بوقت $time ہوا۔';
  }

  @override
  String alertBodySocialConcern(String app) {
    return '$app میں حفاظتی تشویش کی نشاندہی ہوئی۔';
  }

  @override
  String get alertBodyYouTubeFlagged => 'ایک نشان زد YouTube ویڈیو دیکھی گئی۔';

  @override
  String get phoneWhatsAppIntro =>
      'ہم اس نمبر پر WhatsApp کے ذریعے 6 ہندسوں کا کوڈ بھیجیں گے۔';

  @override
  String phoneWhatsAppCodeSent(String masked) {
    return 'ہم نے $masked پر ختم ہونے والے نمبر پر WhatsApp کے ذریعے 6 ہندسوں کا کوڈ بھیجا ہے۔';
  }

  @override
  String phoneResendIn(int seconds) {
    return '$seconds سیکنڈ میں نیا کوڈ بھیجیں';
  }

  @override
  String get phoneWhatsAppFallback => 'کوڈ نہیں ملا؟ بعد میں دوبارہ کوشش کریں۔';

  @override
  String get whatsappLoginTitle => 'WhatsApp سے کوڈ درج کریں';

  @override
  String whatsappLoginBody(String masked) {
    return 'ہم نے $masked پر ختم ہونے والے فون پر WhatsApp کے ذریعے 6 ہندسوں کا کوڈ بھیجا ہے۔ یہ 5 منٹ میں ختم ہو جائے گا۔';
  }

  @override
  String get whatsappSectionTitle => 'WhatsApp کوڈز';

  @override
  String get whatsappSectionBody =>
      'WhatsApp پر 6 ہندسوں کا سائن ان کوڈ حاصل کریں۔ اگر آپ نے تصدیقی ایپ بھی سیٹ اپ کی ہے تو OSRA اس کا کوڈ طلب کرے گا۔';

  @override
  String get whatsappStatusOn => 'WhatsApp کوڈز آن ہیں';

  @override
  String get whatsappStatusOff => 'WhatsApp کوڈز بند ہیں';

  @override
  String get whatsappTurnOnButton => 'WhatsApp کوڈز آن کریں';

  @override
  String get whatsappTurnOffButton => 'WhatsApp کوڈز بند کریں';

  @override
  String get whatsappErrCountry =>
      'اس ملک کے نمبروں کے لیے WhatsApp کوڈز ابھی دستیاب نہیں ہیں۔';

  @override
  String get whatsappErrUnavailable =>
      'ہم ابھی WhatsApp کوڈز نہیں بھیج سکتے۔ چند منٹ بعد دوبارہ کوشش کریں۔';

  @override
  String get whatsappErrDisabled => 'WhatsApp کوڈز فی الحال بند ہیں۔';

  @override
  String get whatsappErrDeliveryFailed =>
      'اس نمبر پر WhatsApp کوڈ نہیں بھیجا جا سکا۔ نمبر چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get whatsappErrWrongCode =>
      'یہ کوڈ درست نہیں ہے۔ WhatsApp چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get alertCategoryUpdateDeclined => 'OSRA Kids اپ ڈیٹ';

  @override
  String get alertTitleUpdateDeclined => 'OSRA Kids اپ ڈیٹ انسٹال نہیں ہوئی';

  @override
  String get alertTitleUpdateOverdue => 'OSRA Kids پرانے ورژن پر ہے';

  @override
  String alertBodyUpdateDeclined(String childName) {
    return '$childName نے OSRA Kids اپ ڈیٹ انسٹال نہیں کی۔ انسٹال ہونے تک فون پرانے ورژن پر رہے گا۔';
  }

  @override
  String alertBodyUpdateOverdue(String childName) {
    return '$childName کا فون OSRA Kids کے پرانے ورژن پر ہے۔ اس دوران موجودہ ورژن تحفظ جاری رکھتا ہے۔';
  }

  @override
  String alertTitleUpdateBlocked(String child) {
    return '$child کے فون پر OSRA Kids کی اپ ڈیٹ درکار ہے';
  }

  @override
  String get alertTitleUpdateBlockedGeneric =>
      'آپ کے بچے کے فون پر OSRA Kids کی اپ ڈیٹ درکار ہے';

  @override
  String get alertBodyUpdateBlocked =>
      'فون OSRA Kids کو خودکار طور پر اپ ڈیٹ نہیں کر سکا۔ اس فون پر OSRA Kids کھولیں اور اپ ڈیٹ کی ہدایات پر عمل کریں۔';

  @override
  String alertBodyUpdateBlockedVersioned(String build) {
    return 'فون OSRA Kids کا بلڈ $build خود انسٹال نہیں کر سکا۔ اس فون پر OSRA Kids کھولیں اور “انسٹال جاری رکھیں” پر ٹیپ کریں۔';
  }

  @override
  String get alertBodyUpdateNotificationsBlocked =>
      'اس فون پر OSRA Kids کی اطلاعات بند ہیں۔ اپ ڈیٹ جاری رکھنے کے لیے وہاں OSRA Kids کھولیں۔';

  @override
  String alertBodyUpdateNotificationsBlockedVersioned(String build) {
    return 'اس فون پر OSRA Kids کی اطلاعات بند ہیں، اس لیے بلڈ $build انتظار میں ہے۔ وہاں OSRA Kids کھولیں اور “انسٹال جاری رکھیں” پر ٹیپ کریں۔';
  }

  @override
  String get alertBodyUpdateVerificationRefused =>
      'Android نے تصدیق کے دوران OSRA Kids کی اپ ڈیٹ روک دی۔ اپ ڈیٹ دیکھنے کے لیے اس فون پر OSRA Kids کھولیں۔';

  @override
  String get playProtectPairingCardTitle => 'اگر Google Play Protect پوچھے';

  @override
  String get playProtectPairingCardBody =>
      'Google، Play Store سے باہر انسٹال کی جانے والی ایپس کی جانچ کرتا ہے۔ OSRA Kids محفوظ ہے؛ انسٹال یا اپ ڈیٹ کے دوران بہر حال انسٹال کریں پر ٹیپ کریں۔';

  @override
  String playProtectUpdateWaitingTitle(String childName) {
    return '$childName کے فون پر اپ ڈیٹ کے لیے ایک ٹیپ درکار ہے';
  }

  @override
  String get playProtectUpdateGuideBody =>
      'Google، Play Store سے باہر انسٹال کی جانے والی ایپس کی جانچ کرتا ہے۔ OSRA Kids محفوظ ہے؛ بہر حال انسٹال کریں پر ٹیپ کریں۔';

  @override
  String playProtectCurrentVersion(String version) {
    return 'فون پر: #$version';
  }

  @override
  String playProtectReadyVersion(String version) {
    return 'تیار: #$version';
  }

  @override
  String get playProtectStepScan => 'Google Play Protect اپ ڈیٹ اسکین کرتا ہے';

  @override
  String get playProtectStepInstallAnyway => 'بہر حال انسٹال کریں پر ٹیپ کریں';

  @override
  String get playProtectStepDone => 'اپ ڈیٹ خودکار طور پر مکمل ہو جاتی ہے';

  @override
  String get playProtectAnimScan => 'Play Protect اسکین';

  @override
  String get playProtectAnimInstallAnyway => 'بہر حال انسٹال کریں';

  @override
  String get playProtectAnimDone => 'اپ ڈیٹ مکمل';

  @override
  String get alertTitleUnlockedByParentPin => 'والدین کے PIN سے کھولا گیا';

  @override
  String alertBodyUnlockedByParentPin(String device) {
    return '$device والدین کے PIN سے کھولا گیا۔ اگر یہ والدین میں سے کسی نے نہیں کیا تو PIN تبدیل کریں۔';
  }

  @override
  String get alertTitleParentPinSet => 'والدین کا PIN مقرر کیا گیا';

  @override
  String alertBodyParentPinSet(String childName) {
    return '$childName کے فون پر OSRA Kids میں والدین کا PIN مقرر کیا گیا ہے۔ اگر یہ والدین میں سے کسی نے نہیں کیا تو PIN تبدیل کریں۔';
  }

  @override
  String get alertTitleUnpairedByParentPin => 'فون منقطع ہو گیا';

  @override
  String alertBodyUnpairedByParentPin(String childName) {
    return '$childName کا فون منقطع ہو گیا ہے۔ دوبارہ منسلک ہونے تک لاک، رنگ اور الرٹس اس تک نہیں پہنچیں گے۔';
  }

  @override
  String socialAppSecondCopy(String app) {
    return '$app (دوسرا نسخہ)';
  }

  @override
  String get setupRoutineTitle => 'روزانہ کا معمول';

  @override
  String setupRoutineBody(String child) {
    return 'منتخب کریں کہ $child کے لیے کیا لاگو ہوتا ہے۔ آپ اسے کسی بھی وقت تبدیل کر سکتے ہیں۔';
  }

  @override
  String get setupRoutineDailyLimit => 'روزانہ اسکرین ٹائم';

  @override
  String get setupRoutineSkip => 'ابھی کے لیے چھوڑیں';

  @override
  String setupRoutineCardTitle(String child) {
    return '$child کا معمول سیٹ کریں';
  }

  @override
  String get setupRoutineCardBody =>
      'ابھی تک اسکرین ٹائم کی حد، سونے کا وقت یا اسکول کے اوقات مقرر نہیں ہیں۔';

  @override
  String get setupRoutineCardAction => 'سیٹ کریں';

  @override
  String get consentDeclaredByParent => 'والدین کا اقرار';

  @override
  String get screenTimeOpenDesc => 'حدود، اضافی وقت اور آج کا استعمال';

  @override
  String get stAddTimeHeader => 'وقت شامل کریں · صرف آج کے لیے';

  @override
  String get stEveryWeekHeader => 'ہر ہفتے';

  @override
  String stHoursMinutes(String hours, String minutes) {
    return '$hours $minutes';
  }

  @override
  String get stIphoneNotYet =>
      'ابھی iPhone پر دستیاب نہیں: استعمال شدہ وقت اور روزانہ حدود صرف Android فونز پر کام کرتی ہیں۔';

  @override
  String stLeftToday(String left) {
    return 'آج $left باقی';
  }

  @override
  String stLess(String label) {
    return '$label کے لیے وقت کم کریں';
  }

  @override
  String get stLoadFailed => 'اسکرین ٹائم لوڈ نہیں ہو سکا۔';

  @override
  String stMore(String label) {
    return '$label کے لیے وقت بڑھائیں';
  }

  @override
  String get stNeverCounted => 'ہمیشہ اجازت یافتہ';

  @override
  String stNeverCountedCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count ایپس ہمیشہ اجازت یافتہ ہیں',
      one: '1 ایپ ہمیشہ اجازت یافتہ ہے',
    );
    return '$_temp0';
  }

  @override
  String get stNeverCountedNone => 'ابھی کوئی ایپ ہمیشہ اجازت یافتہ نہیں ہے';

  @override
  String get stNoLimit => 'کوئی حد نہیں';

  @override
  String get stNoLimitSet => 'کوئی روزانہ حد مقرر نہیں ہے';

  @override
  String get stNoUseYet => 'آج ابھی تک کسی ایپ کا استعمال رپورٹ نہیں ہوا';

  @override
  String stOverLimit(String over) {
    return 'آج کی حد سے $over زیادہ';
  }

  @override
  String get stRestOfTodayHint =>
      'سونے کا وقت اور بلاک شدہ ایپس بدستور لاگو رہیں گے۔';

  @override
  String get stRestOfTodayHold => 'آج کے باقی دن کے لیے حد ہٹائی جا رہی ہے';

  @override
  String get stRestOfTodayLabel =>
      'آج کے باقی دن کے لیے اسکرین ٹائم کی حد ہٹائیں';

  @override
  String get stSameAsSchoolDays => 'اسکول کے دنوں جیسا';

  @override
  String get stSaveFailed => 'حد محفوظ نہیں ہو سکی۔';

  @override
  String get stSaved =>
      'محفوظ ہو گیا۔ فون اگلی بار رابطہ کرنے پر یہ حد لاگو کر لے گا۔';

  @override
  String get stSchoolDays => 'اسکول کے دن';

  @override
  String stUsedOf(String used, String limit) {
    return '$limit میں سے $used استعمال ہوا';
  }

  @override
  String stUsedToday(String used) {
    return 'آج $used استعمال ہوا';
  }

  @override
  String get stView => 'دیکھیں';

  @override
  String get stWeekend => 'ویک اینڈ';

  @override
  String get stWhereTimeWent => 'آج کا وقت کہاں گزرا';

  @override
  String get aboutDeviceMenu => 'اس ڈیوائس کے بارے میں';

  @override
  String get aboutDeviceRowApp => 'OSRA ایپ';

  @override
  String get aboutDeviceRowVersion => 'ورژن';

  @override
  String get aboutDeviceRowEdition => 'ایڈیشن';

  @override
  String get aboutDeviceEditionFull => 'مکمل';

  @override
  String get aboutDeviceEditionStore => 'اسٹور';

  @override
  String get aboutDeviceRowSystem => 'سسٹم';

  @override
  String aboutDeviceAppUpdated(String date) {
    return 'ایپ اپ ڈیٹ ہوئی: $date';
  }

  @override
  String get aboutDeviceNotReported =>
      'ابھی اطلاع نہیں ملی۔ اس ڈیوائس کے اگلی بار جڑنے پر یہاں نظر آئے گی۔';

  @override
  String get aboutDeviceAppKids => 'OSRA Kids';

  @override
  String get alertTitleNotificationsOff => 'OSRA Kids کی اطلاعات بند ہیں';

  @override
  String get alertBodyNotificationsOff =>
      'OSRA Kids آپ کے بچے کے فون پر اپنی اطلاع نہیں دکھا سکتی کیونکہ اس کی اطلاعات بند ہیں۔ اس فون پر OSRA Kids کھولیں اور اطلاعات آن کریں۔';

  @override
  String get alertTitlePreciseLocationOff => 'قطعی مقام بند کر دیا گیا';

  @override
  String alertBodyPreciseLocationOff(String childName) {
    return '$childName کا فون اب صرف تخمینی مقام شیئر کرتا ہے۔ جب $childName کہیں پہنچے یا وہاں سے نکلے تو ہو سکتا ہے آپ کو الرٹس نہ ملیں۔ اس فون پر OSRA Kids کے لیے قطعی مقام آن کریں۔';
  }

  @override
  String get alertTitleBatteryExemptionLost =>
      'بیٹری کی ترتیب پر توجہ درکار ہے';

  @override
  String get alertBodyBatteryExemptionLost =>
      'یہ فون OSRA Kids کو پسِ منظر میں چلنے نہیں دے رہا، اس لیے تحفظ رک سکتا ہے۔ فون پر OSRA Kids کھولیں اور بیٹری کو \"کوئی پابندی نہیں\" پر سیٹ کریں۔';

  @override
  String get alertBodyBatteryExemptionLostSteps =>
      'OSRA Kids اس فون پر پسِ منظر میں مسلسل نہیں چل سکتی، اس لیے تحفظ رک سکتا ہے۔ فون پر OSRA Kids کھولیں، \"سیٹ اپ مکمل کریں\" پر ٹیپ کریں اور والدین کا PIN درج کریں۔ ایپ آپ کو مراحل دکھائے گی۔';

  @override
  String get alertTitleBatterySettingOpened =>
      'OSRA کی بیٹری کی ترتیب کھولی گئی';

  @override
  String get alertBodyBatterySettingOpened =>
      'آپ کے بچے کی ڈیوائس پر OSRA کی بیٹری کی ترتیب بدلنے کے لیے والدین کا PIN استعمال ہوا۔ ڈیوائس ایڈمن، جو OSRA کو ہٹائے جانے سے بچاتا ہے، آخری مرحلہ مکمل ہونے تک بند ہے۔ اگر یہ آپ نے یا والدین میں سے کسی اور نے نہیں کیا تو ڈیوائس چیک کریں۔';

  @override
  String get alertBodyBatterySettingOpenedAdminOn =>
      'آپ کے بچے کی ڈیوائس پر OSRA کی بیٹری کی ترتیب بدلنے کے لیے والدین کا PIN استعمال ہوا۔ ڈیوائس ایڈمن دوبارہ آن ہے۔ اگر یہ آپ نے یا والدین میں سے کسی اور نے نہیں کیا تو ڈیوائس چیک کریں۔';

  @override
  String get alertTitlePermissionMissing => 'ایک اجازت موجود نہیں';

  @override
  String alertBodyPermissionMissing(String childName, String steps) {
    return 'OSRA کو $childName کے فون پر اس کی ضرورت ہے: $steps۔ اجازت دینے کے لیے اس فون پر OSRA Kids کھولیں۔';
  }

  @override
  String get alertTitlePhoneBlockedScreen => 'فون نے OSRA کی ایک اسکرین روک دی';

  @override
  String get alertBodyPhoneBlockedScreen =>
      'آپ کے بچے کے فون نے OSRA کی ایک اسکرین کو کھلنے سے روک دیا، اس لیے OSRA نے اسکرین کو دوسرے طریقے سے ڈھانپ دیا۔ اس فون پر OSRA Kids کی ترتیبات کھولیں اور \"پسِ منظر میں چلتے ہوئے پاپ اپ ونڈوز دکھائیں\" کی اجازت دیں۔';

  @override
  String get alertTitleDeviceReplaced => 'ایک ڈیوائس دوبارہ منسلک ہوئی';

  @override
  String get alertTitleComputerPartNotStarted =>
      'کمپیوٹر پر OSRA کا ایک حصہ شروع نہیں ہو سکا';

  @override
  String get alertBodyComputerPartNotStarted =>
      'کمپیوٹر پر OSRA کا ایک حصہ شروع نہیں ہو سکا۔ اگر کوئی لاک یا حد فعال ہو اور یہ مسئلہ جاری رہے تو OSRA کمپیوٹر کو محفوظ رکھنے کے لیے اسے لاک کر دے گا۔';

  @override
  String get alertTitleComputerLocked => 'OSRA نے کمپیوٹر لاک کر دیا';

  @override
  String get alertBodyComputerLocked =>
      'کوئی لاک یا حد فعال ہونے کے دوران کمپیوٹر پر OSRA کا ایک حصہ چلنا بند ہو گیا، اس لیے OSRA نے کمپیوٹر لاک کر دیا۔ یہ خود بخود بھی ہو سکتا ہے یا کسی کے بند کرنے سے بھی۔';

  @override
  String get alertTitleRestrictionNotSaved =>
      'لاک یا حد کمپیوٹر پر محفوظ نہیں ہو سکی';

  @override
  String get alertBodyRestrictionNotSaved =>
      'OSRA کمپیوٹر پر موجودہ لاک یا حد محفوظ نہیں کر سکا۔ وہ اب بھی لاگو ہے، اور OSRA اسے محفوظ کرنے کی کوشش جاری رکھے ہوئے ہے۔';

  @override
  String get changePasswordMenu => 'پاس ورڈ تبدیل کریں';

  @override
  String get cpIntro =>
      'پاس ورڈ تبدیل کرنے سے آپ باقی تمام ڈیوائسز سے سائن آؤٹ ہو جائیں گے۔ یہ فون سائن ان رہے گا۔';

  @override
  String get cpCurrent => 'موجودہ پاس ورڈ';

  @override
  String get cpNew => 'نیا پاس ورڈ';

  @override
  String get cpNewHint => 'کم از کم 12 حروف استعمال کریں۔';

  @override
  String get cpConfirm => 'نیا پاس ورڈ دوبارہ لکھیں';

  @override
  String get cpCode => 'توثیق کار ایپ کا کوڈ یا ریکوری کوڈ';

  @override
  String get cpCodeHint => 'دو مرحلہ توثیق آن ہے، اس لیے ایک کوڈ بھی درکار ہے۔';

  @override
  String get cpBusy => 'تبدیل کیا جا رہا ہے…';

  @override
  String get cpMismatch => 'دونوں نئے پاس ورڈ ایک جیسے نہیں ہیں۔';

  @override
  String get cpWrongCurrent => 'آپ کا موجودہ پاس ورڈ درست نہیں ہے۔';

  @override
  String get cpCodeNeeded =>
      'اپنی توثیق کار ایپ کا موجودہ کوڈ یا کوئی غیر استعمال شدہ ریکوری کوڈ درج کریں۔';

  @override
  String get cpSame => 'ایسا پاس ورڈ منتخب کریں جو موجودہ پاس ورڈ سے مختلف ہو۔';

  @override
  String get cpRateLimited =>
      'بہت زیادہ کوششیں ہو گئیں۔ چند منٹ انتظار کریں، پھر دوبارہ کوشش کریں۔';

  @override
  String get cpFailed =>
      'آپ کا پاس ورڈ تبدیل نہیں ہوا۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get cpDone =>
      'پاس ورڈ تبدیل ہو گیا۔ آپ کی دوسری ڈیوائسز سائن آؤٹ ہو گئی ہیں۔';

  @override
  String get cpRecoveryCodeNeeded =>
      'آپ کے سائن ان کوڈ آپ کے فون نمبر پر بھیجے جاتے ہیں، اور پاس ورڈ کی تبدیلی کے لیے کوئی کوڈ نہیں بھیجا جاتا۔ اپنا کوئی ایک ریکوری کوڈ درج کریں۔ اگر کوئی باقی نہیں تو پہلے دو مرحلہ توثیق کھول کر نئے ریکوری کوڈز بنائیں۔';

  @override
  String get coachSectionHeading => 'اس بارے میں بچے سے بات کیسے کریں';

  @override
  String get helpEmergencyUnknown => 'اپنے ملک کے ایمرجنسی نمبر پر کال کریں';

  @override
  String helpEmergencyWithNumber(String dial) {
    return 'ایمرجنسی سروسز کو کال کریں: $dial';
  }

  @override
  String get helpCrisisUnknown => 'اپنے ملک کی کرائسس ہیلپ لائن پر کال کریں';

  @override
  String helpCrisisWithNumber(String dial) {
    return 'کرائسس ہیلپ لائن پر کال کریں: $dial';
  }

  @override
  String get helpChildProtectionUnknown =>
      'اپنے ملک کے چائلڈ پروٹیکشن ادارے سے رابطہ کریں';

  @override
  String helpChildProtectionWithNumber(String dial) {
    return 'چائلڈ پروٹیکشن ہیلپ لائن پر کال کریں: $dial';
  }

  @override
  String get helpStepQaCrisis => 'اور آپشن 4 منتخب کریں';

  @override
  String get helpHoursOpen24h => '(24 گھنٹے کھلا)';

  @override
  String get helpHoursAeCrisis =>
      '(روزانہ 08:00–20:00 کھلا؛ رمضان میں 12:00 تا آدھی رات)';

  @override
  String get helpHoursSaChildProtection => '(روزانہ 07:00–23:00 کھلا)';

  @override
  String get helpHoursSaCrisis => '(08:00–20:00 کھلا؛ ہفتہ 13:00–20:00)';

  @override
  String get helpHoursQaCrisis => '(ہفتہ تا جمعرات 08:00–18:00 کھلا)';

  @override
  String get helpHoursJoChildProtection =>
      '(اتوار تا جمعرات 08:00–20:00، جمعہ اور ہفتہ 09:00–17:00 کھلا)';

  @override
  String get helpHoursGbChildProtection => '(پیر تا جمعہ 10:00–16:00 کھلا)';

  @override
  String get coachSelfHarmTitle => 'اگر آپ کا بچہ خود کو نقصان پہنچا رہا ہو';

  @override
  String coachSelfHarmBody(String crisis, String emergency) {
    return 'ہر علامت کو سنجیدگی سے لیں — خود کو نقصان پہنچانے کا ذکر شاذ و نادر ہی «صرف توجہ حاصل کرنے» کے لیے ہوتا ہے۔ پُرسکون رہیں، خاموش وقت منتخب کریں اور براہِ راست پوچھیں: «کیا آپ خود کو نقصان پہنچانے کے بارے میں سوچ رہے ہیں؟» کھل کر پوچھنے سے یہ خیال پیدا نہیں ہوتا، بلکہ بچے کو احساس ہوتا ہے کہ وہ آپ سے بات کر سکتا ہے۔ اس پر یقین کریں، اس کے جذبات کو سنجیدگی سے لیں اور جلد از جلد کسی ماہرِ نفسیات سے رجوع کریں۔ بحران کی صورت میں $crisis۔ اگر فوری خطرہ ہو تو $emergency۔';
  }

  @override
  String get coachSelfHarmTip1 =>
      'پُرسکون رہیں اور خاموش و نجی وقت منتخب کریں۔';

  @override
  String get coachSelfHarmTip2 =>
      'براہِ راست پوچھیں — کھلے سوالات سچائی کی حوصلہ افزائی کرتے ہیں۔';

  @override
  String get coachSelfHarmTip3 =>
      'بغیر کسی تنقید یا جذبات کو کم تر سمجھے سنیں۔';

  @override
  String coachSelfHarmTip4(String emergency) {
    return 'اگر فوری خطرہ ہو تو بچے کے ساتھ رہیں اور $emergency۔';
  }

  @override
  String get coachSelfHarmTip5 =>
      'ہفتوں نہیں بلکہ چند دنوں کے اندر کسی کونسلر یا ڈاکٹر سے رجوع کریں۔';

  @override
  String get coachGroomingTitle =>
      'جب کوئی بالغ آپ کے بچے کو پھسلانے کی کوشش کر رہا ہو';

  @override
  String coachGroomingBody(String childProtection, String emergency) {
    return 'آن لائن استحصال کرنے والے آہستہ آہستہ اعتماد بناتے ہیں: تعریفیں، تحائف، «مذاق»، پھر رازداری اور گفتگو کو نجی چینلز پر لے جانا۔ آپ کا بچہ قصوروار نہیں بلکہ متاثرہ ہے — اس رابطے کا الزام کبھی بچے پر نہ لگائیں۔ ثبوت محفوظ رکھیں: اسکرین شاٹس لیں اور گفتگو حذف نہ کریں۔ اکاؤنٹ کی رپورٹ کریں اور اسے بلاک کریں؛ اگر دھمکیاں یا جنسی نوعیت کے مطالبات ہوں تو $childProtection یا پولیس سے رابطہ کریں۔ اگر فوری خطرہ ہو تو $emergency۔';
  }

  @override
  String get coachGroomingTip1 =>
      'بچے کو تسلی دیں: «آپ کسی مصیبت میں نہیں ہیں — مجھے خوشی ہے کہ آپ نے مجھے بتایا۔»';

  @override
  String get coachGroomingTip2 =>
      'اسکرین شاٹس محفوظ کریں؛ ثبوت محفوظ کرنے سے پہلے چیٹ حذف یا بلاک نہ کریں۔';

  @override
  String get coachGroomingTip3 =>
      'پلیٹ فارم پر اکاؤنٹ کی رپورٹ کریں اور اسے بلاک کریں۔';

  @override
  String get coachGroomingTip4 =>
      'رازداری، تحائف اور نجی ایپس پر منتقل ہونے کی درخواستوں پر نظر رکھیں۔';

  @override
  String coachGroomingTip5(String childProtection, String emergency) {
    return 'اگر مطالبات جنسی یا دھمکی آمیز ہوں تو $childProtection یا پولیس سے رابطہ کریں۔ اگر فوری خطرہ ہو تو $emergency۔';
  }

  @override
  String get coachCyberbullyingTitle =>
      'اگر آپ کا بچہ آن لائن بُلیئنگ کا شکار ہو رہا ہو';

  @override
  String get coachCyberbullyingBody =>
      'پہلے سنیں۔ پہلے ردعمل کے طور پر فون چھین لینا بچے کو سزا دیتا ہے اور بات چیت کا دروازہ بند کر دیتا ہے — بُلیئنگ بچے کی غلطی نہیں ہے۔ اسے پوری بات بتانے دیں، تاریخوں اور اسکرین شاٹس کے ساتھ تفصیل محفوظ کریں، پھر مل کر بُلی کرنے والے کو بلاک اور رپورٹ کریں۔ اگر ہم جماعت شامل ہوں تو اسکول سے رابطہ کریں؛ مسلسل دھمکیوں کی اطلاع پلیٹ فارم اور سنگین صورت میں پولیس کو دیں۔';

  @override
  String get coachCyberbullyingTip1 =>
      'بات کاٹے بغیر سنیں اور بتانے پر بچے کا شکریہ ادا کریں۔';

  @override
  String get coachCyberbullyingTip2 =>
      'پہلے قدم کے طور پر ڈیوائس نہ لیں — اس سے بچہ مزید تنہائی کا شکار ہوتا ہے۔';

  @override
  String get coachCyberbullyingTip3 =>
      'سب کچھ محفوظ کریں: اسکرین شاٹس، تاریخیں، یوزر نیمز۔';

  @override
  String get coachCyberbullyingTip4 =>
      'پلیٹ فارم پر بُلی کرنے والے کو بلاک اور رپورٹ کریں۔';

  @override
  String get coachCyberbullyingTip5 =>
      'جب ہم جماعت شامل ہوں تو اسکول کو آگاہ کریں۔';

  @override
  String get coachCyberbullyingOutboundTitle =>
      'اگر آپ کے بچے نے کوئی دل آزار پیغام بھیجا ہو';

  @override
  String get coachCyberbullyingOutboundBody =>
      'الزام لگانے کے بجائے سوال سے آغاز کریں۔ سیاق و سباق کے بغیر کوئی پیغام زیادہ برا لگ سکتا ہے: یہ دوستوں کے درمیان مذاق، پہلے دل دکھنے کا جواب یا واقعی تلخ بات ہو سکتی ہے۔ چیٹ ساتھ پڑھیں اور بچے کو بتانے دیں کہ اس سے پہلے کیا ہوا تھا۔ اگر مقصد واقعی دل دکھانا تھا تو واضح طور پر کہیں کہ یہ ٹھیک نہیں، اسے دوسرے شخص کے احساسات سمجھنے میں مدد دیں، اور تلافی کا طریقہ طے کریں: معذرت کرنا، پیغام حذف کرنا یا کچھ دیر کے لیے چیٹ سے الگ ہو جانا۔ پہلے قدم کے طور پر فون چھین لینا نرمی نہیں بلکہ باتیں چھپانا سکھاتا ہے۔';

  @override
  String get coachCyberbullyingOutboundTip1 =>
      'پُرسکون اور نجی وقت منتخب کریں؛ دوسروں کے سامنے سرزنش نہ کریں۔';

  @override
  String get coachCyberbullyingOutboundTip2 =>
      'پوچھیں کہ پیغام سے پہلے کیا ہوا تھا اور پوری بات سنیں۔';

  @override
  String get coachCyberbullyingOutboundTip3 =>
      'بچے کو نہیں بلکہ رویے کو نام دیں: «یہ پیغام دل آزار تھا»، نہ کہ «تم بُلی ہو»۔';

  @override
  String get coachCyberbullyingOutboundTip4 =>
      'تلافی میں مدد کریں: معذرت کریں، پیغام حذف کریں یا کچھ عرصے کے لیے گروپ چھوڑ دیں۔';

  @override
  String get coachCyberbullyingOutboundTip5 =>
      'اگر یہ بار بار ہو یا ہم جماعت شامل ہوں تو اسکول سے بات کریں۔';

  @override
  String get coachCyberbullyingUnknownTitle =>
      'آپ کے بچے کی چیٹ میں ایک دل آزار پیغام';

  @override
  String get coachCyberbullyingUnknownBody =>
      'OSRA اس بات کی تصدیق نہیں کر سکا کہ یہ پیغام کس نے لکھا، اس لیے پہلے سے کوئی مفروضہ نہ بنائیں۔ اپنے بچے کے ساتھ چیٹ کھولیں اور پوچھیں کہ کیا ہوا۔ اگر یہ پیغام بچے کو ملا ہو تو پہلے سنیں اور اسے یاد دلائیں کہ یہ اس کی غلطی نہیں؛ اسکرین شاٹس محفوظ کریں، پھر مل کر بلاک اور رپورٹ کریں۔ اگر پیغام بچے نے لکھا ہو تو پوچھیں کہ ایسا کیوں ہوا، واضح کہیں کہ دل آزار الفاظ قابلِ قبول نہیں، اور تلافی میں مدد کریں۔ دونوں صورتوں میں پُرسکون رہیں: پہلے قدم پر فون چھین لینا بات چیت بند کر دیتا ہے۔';

  @override
  String get coachCyberbullyingUnknownTip1 =>
      'کوئی بھی فیصلہ کرنے سے پہلے چیٹ مل کر دیکھیں۔';

  @override
  String get coachCyberbullyingUnknownTip2 =>
      'کھلے سوالات پوچھیں: «یہاں کیا ہو رہا تھا؟»';

  @override
  String get coachCyberbullyingUnknownTip3 =>
      'اگر بچے کو موصول ہوا ہو: سنیں، اسکرین شاٹس محفوظ کریں، پھر بلاک اور رپورٹ کریں۔';

  @override
  String get coachCyberbullyingUnknownTip4 =>
      'اگر بچے نے بھیجا ہو: بچے کو نہیں رویے کو نام دیں اور تلافی میں مدد کریں۔';

  @override
  String get coachCyberbullyingUnknownTip5 =>
      'جب ہم جماعت شامل ہوں تو اسکول کو آگاہ کریں۔';

  @override
  String get coachSexualContentTitle => 'جنسی مواد کے بارے میں بات کرنا';

  @override
  String get coachSexualContentBody =>
      'عمر کے مطابق سچائی سے جواب دیں — جن بچوں کو گھر میں جواب مل جاتا ہے وہ انٹرنیٹ سے کم پوچھتے ہیں۔ اس موضوع کو شرمندگی نہیں بلکہ حفاظت کے طور پر پیش کریں: ان کا جسم، ان کی پرائیویسی اور اپنی تصاویر کبھی شیئر نہ کرنا۔ اگر بچے کو کوئی غیر مطلوبہ مواد ملا ہو تو پُرسکون رہیں اور دیکھنے پر سزا دینے کے بجائے بھیجنے والے اور اسے بلاک کرنے پر توجہ دیں۔';

  @override
  String get coachSexualContentTip1 =>
      'درست اور پُرسکون الفاظ استعمال کریں — شرمندگی بچوں کو خاموش کر دیتی ہے۔';

  @override
  String get coachSexualContentTip2 =>
      'سمجھائیں کہ نجی تصاویر کبھی بھیجنی یا مانگنی نہیں چاہئیں۔';

  @override
  String get coachSexualContentTip3 =>
      'عجیب پیغامات بغیر کسی ڈانٹ ڈپٹ کے بتانے کے اصول پر متفق ہوں۔';

  @override
  String get coachSexualContentTip4 =>
      'پرائیویسی سیٹنگز مل کر چیک کریں اور نامعلوم رابطے بلاک کریں۔';

  @override
  String get coachViolenceTitle =>
      'اگر آپ کا بچہ پرتشدد مواد دیکھے یا شیئر کرے';

  @override
  String get coachViolenceBody =>
      'غصے کے بجائے سمجھنے کی کوشش کریں۔ پوچھیں کہ بچے نے کیا دیکھا اور اسے کیسا محسوس ہوا؛ پرتشدد مواد بار بار یا جوش سے دیکھنا صرف بلاک کرنے کی نہیں بلکہ سمجھنے کی علامت ہے۔ افسانے اور حقیقی نقصان کا فرق واضح کریں، صاف حدود طے کریں، اور اگر ہم جماعت یا جھگڑے شامل ہوں تو اسکول سے بات کریں۔';

  @override
  String get coachViolenceTip1 =>
      'ردعمل دینے سے پہلے پوچھیں کہ بچے نے کیا دیکھا۔';

  @override
  String get coachViolenceTip2 => 'جذبات کو نام دیں — خوف، جوش یا تجسس۔';

  @override
  String get coachViolenceTip3 =>
      'پرتشدد مواد شیئر کرنے کے بارے میں واضح اصول طے کریں۔';

  @override
  String get coachViolenceTip4 =>
      'اگر دوسرے بچے شامل ہوں تو اسکول کو آگاہ کریں۔';

  @override
  String get coachHateSpeechTitle =>
      'جب آپ کا بچہ نفرت انگیز گفتگو سے دوچار ہو';

  @override
  String get coachHateSpeechBody =>
      'توہین آمیز الفاظ اور نفرت انگیز میمز کو، چاہے ہدف کوئی بھی ہو، سیکھنے کا موقع بنائیں۔ پوچھیں کہ ان کے خیال میں ان الفاظ کا کیا مطلب ہے اور یہ کسے تکلیف دیتے ہیں، اور اپنے خاندان کی اقدار سادہ الفاظ میں سمجھائیں۔ بچے اکثر وہی دہراتے ہیں جس پر آن لائن ہنسی آتی ہے — سوال اٹھانے پر ان کی حوصلہ افزائی کریں اور ان گروپس کا جائزہ لیں جن میں وہ وقت گزارتے ہیں۔';

  @override
  String get coachHateSpeechTip1 =>
      'پہلے پوچھیں کہ بچے کے نزدیک ان الفاظ کا کیا مطلب ہے۔';

  @override
  String get coachHateSpeechTip2 =>
      'اثر سمجھائیں: ایسے «مذاق» حقیقی لوگوں کا دل دکھاتے ہیں۔';

  @override
  String get coachHateSpeechTip3 =>
      'اپنے خاندان کی اقدار واضح اور مستقل انداز میں بیان کریں۔';

  @override
  String get coachHateSpeechTip4 =>
      'ان گروپس اور چینلز کا جائزہ لیں جنہیں وہ فالو کرتے ہیں۔';

  @override
  String get coachSocialConcernTitle => 'تشویشناک پیغام — کیسے ردعمل دیں';

  @override
  String get coachSocialConcernBody =>
      'الزام کے بجائے تجسس اور ہمدردی سے آغاز کریں۔ پُرسکون لمحہ منتخب کریں، جو بات آپ نے محسوس کی اسے لفظ بہ لفظ دہرائے بغیر بیان کریں اور کھلے سوالات پوچھیں: «آپ اس شخص کو کیسے جانتے ہیں؟» باقاعدہ مختصر گفتگو ایک بڑی تلخ بات چیت سے زیادہ مؤثر ہوتی ہے۔';

  @override
  String get coachSocialConcernTip1 =>
      'غصے کے لمحے کے بجائے پُرسکون وقت منتخب کریں۔';

  @override
  String get coachSocialConcernTip2 =>
      'بچے کے دوستوں پر حکم لگانے کے بجائے وہ بیان کریں جو آپ نے محسوس کیا۔';

  @override
  String get coachSocialConcernTip3 =>
      'کھلے سوالات پوچھیں اور بچے کو بات مکمل کرنے دیں۔';

  @override
  String get coachSocialConcernTip4 =>
      'باقاعدگی سے حال احوال پوچھتے رہیں — چھوٹی گفتگو بڑی گفتگو سے بہتر ہوتی ہے۔';

  @override
  String get coachScreenTimeTitle => 'اسکرین ٹائم کی حدود مل کر طے کرنا';

  @override
  String get coachScreenTimeBody =>
      'حدود کو سزا نہیں بلکہ باہمی تعاون کے طور پر پیش کریں: حدود نیند، ہوم ورک اور خاندان کے وقت کی حفاظت کرتی ہیں — یہ بچے کی پسندیدہ ایپس کے خلاف فیصلہ نہیں۔ اصول مل کر طے کریں، انہیں لکھ لیں اور خود بھی مثال بنیں۔ وقت ختم ہونے پر اچانک بند کرنے کے بجائے اختیار دیں («پہلے ہوم ورک، پھر گیم؟») اور اضافی منٹس کو سودے بازی نہیں بلکہ حوصلہ افزائی کے طور پر استعمال کریں۔';

  @override
  String get coachScreenTimeTip1 =>
      'حدود صرف بچے کے لیے نہیں بلکہ بچے کے ساتھ مل کر طے کریں۔';

  @override
  String get coachScreenTimeTip2 =>
      'وجہ سمجھائیں: نیند، اسکول، مزاج اور خاندان کا وقت۔';

  @override
  String get coachScreenTimeTip3 =>
      'وقت ختم ہونے سے پہلے اطلاع دیں — اچانک بند کرنے سے تنازع بڑھتا ہے۔';

  @override
  String get coachScreenTimeTip4 =>
      'اپنے اسکرین کے استعمال سے صحت مند عادات کی مثال قائم کریں۔';

  @override
  String get coachScreenTimeTip5 => 'ہر چند ہفتوں بعد مل کر حدود کا جائزہ لیں۔';

  @override
  String get coachGamingChatTitle => 'گیمنگ چیٹس میں محفوظ رہنا';

  @override
  String get coachGamingChatBody =>
      'گیمنگ ایک سماجی سرگرمی ہے — ٹیم کے ساتھی جلدی «دوست» بن جاتے ہیں، اور ان میں سے سب بچے نہیں ہوتے۔ انٹرنیٹ کے وہی اصول یہاں بھی سمجھائیں: کوئی ذاتی معلومات نہیں، اجنبیوں کے ساتھ نجی چیٹس پر منتقل نہ ہونا، اور تحائف یا چیٹس کی پیشکش کرنے والوں سے محتاط رہنا۔ کبھی کبھار ساتھ گیم کھیلیں؛ کھیل میں شریک رہنے سے گفتگو کھلی رہتی ہے۔';

  @override
  String get coachGamingChatTip1 =>
      'پوچھیں کہ وہ کس کے ساتھ کھیلتے ہیں اور ان کی ملاقات کیسے ہوئی۔';

  @override
  String get coachGamingChatTip2 =>
      'متفق ہوں: چیٹس میں اصل نام، پتہ، اسکول یا تصاویر شیئر نہیں کی جائیں گی۔';

  @override
  String get coachGamingChatTip3 =>
      'تحائف کی پیشکش اور چیٹ لنکس کو خطرے کی علامت سمجھیں۔';

  @override
  String get coachGamingChatTip4 => 'کبھی کبھار ان کے ساتھ گیم میں شریک ہوں۔';

  @override
  String get coachDefaultTitle => 'پُرسکون پہلی گفتگو';

  @override
  String get coachDefaultBody =>
      'الرٹ کسی بھی چیز کے بارے میں ہو، پہلی گفتگو ماحول طے کرتی ہے۔ پُرسکون رہیں، سچائی سے بتائیں کہ آپ ان کا خیال رکھتے ہیں، اور ان کے احساسات و واقعات کے بارے میں کھلے سوالات پوچھیں۔ مقصد ایسا بچہ ہے جو آپ کو بات بتائے — نہ کہ وہ جو باتیں بہتر انداز میں چھپائے۔';

  @override
  String get coachDefaultTip1 =>
      'شروع کرنے سے پہلے گہرا سانس لیں — سکون دوسروں تک منتقل ہوتا ہے۔';

  @override
  String get coachDefaultTip2 =>
      'صرف اصول نہیں بلکہ یہ بھی بتائیں کہ آپ کو ان کی فکر کیوں ہے۔';

  @override
  String get coachDefaultTip3 =>
      'کھلے سوالات پوچھیں: کیا ہوا، آپ کیسا محسوس کر رہے ہیں۔';

  @override
  String get coachDefaultTip4 =>
      'ایسے منصوبے پر بات ختم کریں جس پر آپ دونوں متفق ہوں۔';

  @override
  String languageAlwaysOn(String name) {
    return '$name ہمیشہ فعال ہے۔';
  }

  @override
  String get p01PreviewChild1Name => 'لیلیٰ';

  @override
  String get p01PreviewChild1Initial => 'ل';

  @override
  String get p01PreviewChild2Name => 'عمر';

  @override
  String get p01PreviewChild2Initial => 'ع';

  @override
  String get p01PreviewChild3Name => 'مریم';

  @override
  String get p01PreviewChild3Initial => 'م';

  @override
  String get p01PreviewChild4Name => 'زید';

  @override
  String get p01PreviewChild4Initial => 'ز';

  @override
  String get notificationChannelAlertsName => 'OSRA الرٹس';

  @override
  String get notificationChannelAlertsDesc =>
      'آپ کے خاندان کی طرف سے لاک اسکرین، اسکرین ٹائم اور حفاظت کے الرٹس';

  @override
  String get notificationChannelQuietName => 'OSRA خاموش الرٹس';

  @override
  String get notificationChannelQuietDesc =>
      'وہ الرٹس جنہیں آپ نے خاموشی سے وصول کرنے کا انتخاب کیا';

  @override
  String get privacyCopyEmailSubject => 'ڈیٹا کاپی کی درخواست';

  @override
  String get tzCityUtc => 'UTC';

  @override
  String get tzCityDubai => 'دبئی';

  @override
  String get tzCityRiyadh => 'ریاض';

  @override
  String get tzCityKuwait => 'کویت';

  @override
  String get tzCityDoha => 'دوحہ';

  @override
  String get tzCityManama => 'منامہ';

  @override
  String get tzCityMuscat => 'مسقط';

  @override
  String get tzCityAmman => 'عمّان';

  @override
  String get tzCityCairo => 'قاہرہ';

  @override
  String get tzCityLondon => 'لندن';

  @override
  String get tzCityBerlin => 'برلن';

  @override
  String get tzCityParis => 'پیرس';

  @override
  String get tzCityIstanbul => 'استنبول';

  @override
  String get tzCityKarachi => 'کراچی';

  @override
  String get tzCityMumbai => 'ممبئی';

  @override
  String get tzCityJakarta => 'جکارتا';

  @override
  String get tzCityKualaLumpur => 'کوالالمپور';

  @override
  String get tzCitySingapore => 'سنگاپور';

  @override
  String get tzCityTokyo => 'ٹوکیو';

  @override
  String get tzCityNewYork => 'نیویارک';

  @override
  String get tzCityChicago => 'شکاگو';

  @override
  String get tzCityLosAngeles => 'لاس اینجلس';

  @override
  String get tzCityBuenosAires => 'بیونس آئرس';

  @override
  String socialAlertContentCountTitle(int count, String app) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$app پر تشویشناک مواد',
      one: '$app پر تشویشناک مواد',
    );
    return '$_temp0';
  }

  @override
  String socialAlertMoreContentPush(int count, String child, String app) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$app پر $child کے لیے مزید تشویشناک مواد ($count)',
      one: '$app پر $child کے لیے مزید تشویشناک مواد',
    );
    return '$_temp0';
  }

  @override
  String socialAlertLatestContentAt(String time) {
    return 'تازہ ترین $time';
  }

  @override
  String get socialContextFlaggedContentLabel => 'نشان زدہ مواد';

  @override
  String get alertCategoryHelplineVisit => 'مدد اور ہنگامی خدمات';

  @override
  String get alertTitleHelplineVisit => 'مدد یا ہنگامی خدمت سے کنکشن';

  @override
  String alertBodyHelplineVisit(String service) {
    return 'اس ڈیوائس نے $service سے منسلک ہونے کی کوشش کی۔ ایسا پس منظر میں بھی ہو سکتا ہے، چاہے کسی نے صفحہ نہ کھولا ہو۔ یہ خدمت ہمیشہ کھلی رہتی ہے۔';
  }

  @override
  String get alertBodyHelplineVisitNoName =>
      'اس ڈیوائس نے کسی مدد یا ہنگامی خدمت سے منسلک ہونے کی کوشش کی۔ ایسا پس منظر میں بھی ہو سکتا ہے، چاہے کسی نے صفحہ نہ کھولا ہو۔ یہ خدمت ہمیشہ کھلی رہتی ہے۔';

  @override
  String get usageArchiveTailLabel => 'ٹائم زون اپ ڈیٹ سے پہلے';

  @override
  String get setupMonitoringInAppSearchOnNote =>
      'اس پروفائل کے لیے آن ہے۔ آپ اسے کسی بھی وقت «سماجی نگرانی» میں تبدیل کر سکتے ہیں۔';

  @override
  String get setupMonitoringInAppSearchOffNote =>
      'اس پروفائل کے لیے آف ہے۔ آپ اسے کسی بھی وقت «سماجی نگرانی» میں تبدیل کر سکتے ہیں۔';

  @override
  String get setupMonitoringInAppSearchLoading =>
      'موجودہ سیٹنگ چیک کی جا رہی ہے…';

  @override
  String get setupMonitoringInAppSearchLoadFailed =>
      'موجودہ تلاش کی سیٹنگ لوڈ نہیں ہو سکی۔';

  @override
  String get planTitle => 'فیملی پلان';

  @override
  String get planIntro =>
      'ایک ہی پلان آپ کے خاندان کے تمام بچوں اور آلات کے لیے ہے۔';

  @override
  String get planActive => 'آپ کا فیملی پلان فعال ہے۔';

  @override
  String planRenewsOn(String date) {
    return 'تجدید کی تاریخ: $date';
  }

  @override
  String planEndsOn(String date) {
    return 'ختم ہونے کی تاریخ: $date';
  }

  @override
  String get planAppStoreName => 'App Store';

  @override
  String planGrace(String store) {
    return 'آپ کی آخری ادائیگی نہیں ہو سکی۔ جلد $store میں ادائیگی کا طریقہ اپ ڈیٹ کریں، ورنہ OSRA عارضی طور پر رک جائے گا اور آپ کے بچوں کے آلات محفوظ نہیں رہیں گے۔';
  }

  @override
  String get planGraceCoParent =>
      'آپ کے فیملی پلان کی آخری ادائیگی نہیں ہو سکی۔ خاندان کے مالک سے کہیں کہ جلد ادائیگی کا طریقہ اپ ڈیٹ کریں، ورنہ OSRA عارضی طور پر رک جائے گا اور آپ کے بچوں کے آلات محفوظ نہیں رہیں گے۔';

  @override
  String planOnHold(String store) {
    return 'ادائیگی نہ ہونے کی وجہ سے OSRA عارضی طور پر رکا ہوا ہے۔ آپ کے بچوں کے آلات محفوظ نہیں ہیں۔ دوبارہ شروع کرنے کے لیے $store میں ادائیگی کا طریقہ اپ ڈیٹ کریں۔ آلات جڑے رہیں گے۔';
  }

  @override
  String get planOnHoldCoParent =>
      'ایک ادائیگی نہ ہونے کی وجہ سے OSRA عارضی طور پر رکا ہوا ہے۔ آپ کے بچوں کے آلات محفوظ نہیں ہیں۔ خاندان کے مالک سے ادائیگی کا طریقہ اپ ڈیٹ کرنے کو کہیں۔ آلات جڑے رہیں گے۔';

  @override
  String planPaused(String store) {
    return 'OSRA رکا ہوا ہے کیونکہ سبسکرپشن $store میں روکی گئی ہے۔ آپ کے بچوں کے آلات محفوظ نہیں ہیں۔ دوبارہ شروع کرنے کے لیے سبسکرپشن وہیں سے بحال کریں۔';
  }

  @override
  String get planPausedCoParent =>
      'OSRA رکا ہوا ہے کیونکہ سبسکرپشن روکی گئی ہے۔ آپ کے بچوں کے آلات محفوظ نہیں ہیں۔ خاندان کے مالک سے اسے بحال کرنے کو کہیں۔';

  @override
  String planPending(String store) {
    return 'آپ کی ادائیگی پر $store میں ابھی کارروائی ہو رہی ہے۔ ادائیگی مکمل ہونے پر پلان شروع ہو جائے گا۔';
  }

  @override
  String planEnding(String date) {
    return 'آپ کا فیملی پلان $date کو ختم ہو رہا ہے۔ اس کے بعد OSRA آپ کے بچوں کے آلات کی حفاظت نہیں کرے گا۔';
  }

  @override
  String get planEnded =>
      'آپ کا فیملی پلان ختم ہو گیا ہے۔ آپ کے بچوں کے آلات محفوظ نہیں ہیں۔';

  @override
  String get planNone => 'آپ کے خاندان کا ابھی کوئی پلان نہیں ہے۔';

  @override
  String get planUnknown =>
      'ایپ کا یہ ورژن آپ کا پلان نہیں دکھا سکتا۔ OSRA ایپ اپ ڈیٹ کریں۔';

  @override
  String get planMonthly => 'ماہانہ';

  @override
  String get planYearly => 'سالانہ';

  @override
  String planPricePerMonth(String price) {
    return '$price فی مہینہ';
  }

  @override
  String planPricePerYear(String price) {
    return '$price فی سال';
  }

  @override
  String get planSubscribe => 'سبسکرائب کریں';

  @override
  String get planResubscribe => 'دوبارہ سبسکرائب کریں';

  @override
  String planAutoRenewNote(String store) {
    return 'سبسکرپشن خود بخود تجدید ہوتی رہے گی جب تک آپ اسے منسوخ نہ کریں۔ آپ کسی بھی وقت $store میں منسوخ کر سکتے ہیں۔';
  }

  @override
  String get planTermsLink => 'استعمال کی شرائط';

  @override
  String get planPrivacyLink => 'رازداری کی پالیسی';

  @override
  String get planRestore => 'خریداریاں بحال کریں';

  @override
  String get planRestoreNone => 'اس اسٹور اکاؤنٹ میں کوئی خریداری نہیں ملی۔';

  @override
  String planManage(String store) {
    return '$store میں نظم کریں';
  }

  @override
  String get planUpdatePayment => 'ادائیگی اپ ڈیٹ کریں';

  @override
  String planOtherStore(String store) {
    return 'یہ پلان $store پر خریدا گیا تھا اور وہیں سے اس کا نظم ہوتا ہے۔';
  }

  @override
  String get planOwnerOnly =>
      'صرف خاندان کا مالک سبسکرائب یا پلان تبدیل کر سکتا ہے۔';

  @override
  String get planConfirmEmail =>
      'پہلے اپنے ای میل پتے کی تصدیق کریں، پھر سبسکرائب کریں۔ آپ سے کوئی رقم نہیں لی گئی۔';

  @override
  String planStoreUnavailable(String store) {
    return 'اس وقت $store سے رابطہ نہیں ہو رہا۔ بعد میں دوبارہ کوشش کریں۔';
  }

  @override
  String planPurchaseFailed(String store) {
    return 'یہ عمل مکمل نہیں ہوا۔ اگر آپ کو $store میں ادائیگی نظر آئے تو «خریداریاں بحال کریں» پر ٹیپ کریں۔';
  }

  @override
  String get planConfirming =>
      'آپ کی ادائیگی ہو گئی ہے اور ہم ابھی اس کی تصدیق کر رہے ہیں۔ دوبارہ ادائیگی نہ کریں۔';

  @override
  String get planCheckAgain => 'دوبارہ چیک کریں';

  @override
  String get planOtherFamily => 'یہ خریداری کسی دوسرے فیملی اکاؤنٹ کی ہے۔';

  @override
  String get planLoadFailed => 'آپ کا پلان لوڈ نہیں ہو سکا۔';

  @override
  String get commandResetPin => 'PIN ری سیٹ کریں';

  @override
  String get statusUnconfirmed => 'ڈیوائس نے تصدیق نہیں کی';

  @override
  String resetPinTitle(String device) {
    return '$device پر PIN ری سیٹ کریں';
  }

  @override
  String get resetPinIntro =>
      'اپنے بچے کے فون کے لیے والدین کا نیا PIN منتخب کریں۔ آپ کے بچے کو بتایا جائے گا کہ PIN ری سیٹ ہوا ہے، لیکن وہ اسے نہیں دیکھے گا۔';

  @override
  String get resetPinNew => 'نیا PIN';

  @override
  String get showPin => 'PIN دکھائیں';

  @override
  String get hidePin => 'PIN چھپائیں';

  @override
  String get resetPinRepeat => 'نیا PIN دوبارہ درج کریں';

  @override
  String get resetPinRule => '4 سے 8 ہندسے استعمال کریں۔';

  @override
  String get resetPinWeak =>
      'اس PIN کا اندازہ لگانا بہت آسان ہے۔ کوئی اور منتخب کریں۔';

  @override
  String get resetPinMismatch => 'دونوں PIN ایک جیسے نہیں ہیں۔';

  @override
  String resetPinOpenIphone(String button) {
    return 'اپنے بچے کے iPhone پر OSRA Kids کھولیں، پھر یہاں \"$button\" پر ٹیپ کریں۔';
  }

  @override
  String get resetPinProof => 'تصدیق کریں کہ یہ آپ ہیں';

  @override
  String get resetPinWrongProof =>
      'پاس ورڈ یا کوڈ درست نہیں ہے۔ PIN تبدیل نہیں ہوا۔';

  @override
  String get resetPinWaiting => 'بھیج دیا گیا۔ آپ کے بچے کے فون کا انتظار ہے';

  @override
  String get resetPinWaitingDetail =>
      'فون کا آن اور انٹرنیٹ سے منسلک ہونا ضروری ہے۔ درخواست 15 منٹ بعد ختم ہو جاتی ہے۔';

  @override
  String get resetPinChanged => 'PIN تبدیل ہو گیا';

  @override
  String resetPinStillOpen(String name) {
    return '$name کا فون پرانے PIN سے کھولا گیا تھا اور ہو سکتا ہے اب بھی کھلا ہو۔ آپ اسے ابھی لاک کر سکتے ہیں۔';
  }

  @override
  String get resetPinLockNow => 'ابھی لاک کریں';

  @override
  String get resetPinNotDelivered => 'فون تک نہیں پہنچا';

  @override
  String get resetPinNotDeliveredDetail =>
      'آپ کے بچے کے فون کو نیا PIN وقت پر نہیں ملا۔ پرانا PIN اب بھی کام کرتا ہے۔';

  @override
  String get resetPinUnconfirmed =>
      'تصدیق نہیں ہو سکی کہ PIN تبدیل ہوا یا نہیں';

  @override
  String get resetPinUnconfirmedDetail =>
      'آپ کے بچے کے فون کو درخواست مل گئی لیکن اس نے جواب نہیں دیا۔ پہلے اس پر نیا PIN آزمائیں۔ اگر وہ کام نہ کرے تو پرانا PIN استعمال کریں۔';

  @override
  String get resetPinReplaced => 'نئی ری سیٹ درخواست نے اس کی جگہ لے لی';

  @override
  String get resetPinUnknown => 'نتیجہ معلوم نہیں ہو سکا';

  @override
  String get resetPinCheckAgain => 'دوبارہ چیک کریں';

  @override
  String get resetPinNotSupported => 'اس ڈیوائس پر ابھی دستیاب نہیں';

  @override
  String get resetPinCannotCheck =>
      'آپ کے بچے کا فون چیک نہیں کیا جا سکا۔ اس پر OSRA Kids کھولیں اور دوبارہ کوشش کریں۔';

  @override
  String get resetPinNotPaired =>
      'آپ کے بچے کا فون اب منسلک نہیں ہے۔ پہلے اسے دوبارہ جوڑیں۔';

  @override
  String waitAfterReset(String time) {
    return 'آپ کے اکاؤنٹ کی دو مرحلہ توثیق ری سیٹ ہو گئی ہے۔ آپ کے خاندان کے تحفظ کے لیے، یہ $time کے بعد کیا جا سکتا ہے۔';
  }

  @override
  String familyDeletionTitle(String time) {
    return 'آپ کا خاندان $time کو حذف ہو جائے گا';
  }

  @override
  String get familyDeletionMine =>
      'آپ کا پاس ورڈ رکھنے والے کسی شخص نے ویب پر اس کی درخواست کی ہے۔ اگر آپ یہ نہیں چاہتے تو اسے یہاں منسوخ کریں۔';

  @override
  String get familyDeletionByOwner =>
      'مالک نے ویب پر اس کی درخواست کی ہے۔ اگر یہ آپ کے لیے حیران کن ہے تو مالک سے بات کریں یا اسے یہاں منسوخ کریں۔';

  @override
  String familyDeletionOwnerOnly(String email) {
    return 'مالک نے ویب پر دوبارہ اس کی درخواست کی ہے۔ اس بار صرف مالک ہی منسوخ کر سکتا ہے۔ اگر آپ کو لگتا ہے کہ مالک نے اس کی درخواست نہیں کی تو $email پر لکھیں۔';
  }

  @override
  String get familyDeletionCancel => 'حذف کرنا منسوخ کریں';

  @override
  String get familyDeletionCancelled => 'حذف کرنا منسوخ ہو گیا';

  @override
  String get familyDeletionCancelledMine =>
      'کچھ بھی حذف نہیں کیا گیا۔ اگر آپ نے اس کی درخواست نہیں کی تھی تو کوئی آپ کا پاس ورڈ جانتا ہے۔ ابھی نیا پاس ورڈ منتخب کریں۔';

  @override
  String get familyDeletionNothingDeleted => 'کچھ بھی حذف نہیں کیا گیا۔';

  @override
  String get familyDeletionTooLate => 'یہ اب منسوخ نہیں کیا جا سکتا';

  @override
  String get familyDeletionTooLateBody =>
      'حذف کرنے کا عمل شروع ہو چکا ہے یا پہلے ہی مکمل ہو چکا ہے۔';

  @override
  String get familyDeletionEnded => 'حذف کرنا روک دیا گیا';

  @override
  String get familyDeletionEndedBody =>
      'کچھ بھی حذف نہیں کیا گیا۔ اگر آپ اب بھی خاندان حذف کرنا چاہتے ہیں تو نیا لنک مانگیں۔';

  @override
  String get familyDeletionEndedChanged =>
      'آپ کا پاس ورڈ یا سائن اِن کا کوئی طریقہ تبدیل ہوا، اس لیے ہم نے اسے روک دیا۔ کچھ بھی حذف نہیں کیا گیا۔ اگر آپ اب بھی خاندان حذف کرنا چاہتے ہیں تو نیا لنک مانگیں۔';

  @override
  String get familyDeletionEndedUsed =>
      'کسی نے OSRA ایپ میں آپ کا اکاؤنٹ استعمال کیا، اس لیے ہم نے حذف کرنے کا عمل روک دیا۔ کچھ بھی حذف نہیں کیا گیا۔ اگر آپ اب بھی خاندان حذف کرنا چاہتے ہیں تو نیا لنک مانگیں۔';

  @override
  String get familyDeletionEndedFamily =>
      'خاندان میں کچھ تبدیل ہوا، اس لیے ہم نے اسے روک دیا۔ کچھ بھی حذف نہیں کیا گیا۔ اگر آپ اب بھی خاندان حذف کرنا چاہتے ہیں تو نیا لنک مانگیں۔';

  @override
  String resetPinRecentChange(String time) {
    return 'آپ کا پاس ورڈ یا سائن اِن کوڈز حال ہی میں تبدیل ہوئے ہیں۔ آپ کے خاندان کے تحفظ کے لیے، PIN $time کے بعد ری سیٹ کیا جا سکتا ہے۔';
  }

  @override
  String resetPinLimit(String time) {
    return 'اس ڈیوائس پر PIN بہت زیادہ بار ری سیٹ کیا گیا ہے۔ $time کے بعد دوبارہ کوشش کریں۔';
  }

  @override
  String get commandRefusedPinNotChanged =>
      'آپ کے بچے کے فون پر PIN تبدیل نہیں ہوا۔ موجودہ PIN اب بھی کام کرتا ہے۔';

  @override
  String get commandRefusedPinExpired =>
      'PIN تبدیل نہیں ہوا۔ اپنے بچے کے فون پر تاریخ اور وقت چیک کریں، پھر دوبارہ کوشش کریں۔';

  @override
  String get alertTitleDevicePinReset => 'PIN ری سیٹ بھیج دیا گیا';

  @override
  String get alertTitleDevicePinResetRefused => 'PIN ری سیٹ مسترد';

  @override
  String alertBodyDevicePinReset(String who, String device) {
    return '$who نے $device پر نیا PIN بھیجا ہے۔ فون کو ملتے ہی پرانا PIN کام کرنا بند کر دے گا۔';
  }

  @override
  String alertBodyDevicePinResetRefused(String who, String device) {
    return '$who نے $device پر PIN ری سیٹ کرنے کی کوشش کی۔ OSRA نے انکار کر دیا کیونکہ اس اکاؤنٹ کا پاس ورڈ یا سائن اِن کوڈز پچھلے 24 گھنٹوں میں تبدیل ہوئے تھے۔';
  }

  @override
  String get childNotAvailableYet =>
      'OSRA ابھی تک اس بچے کے لیے دستیاب نہیں ہے۔';

  @override
  String get childNoLongerAvailable => 'OSRA اب اس بچے کے لیے دستیاب نہیں رہا۔';

  @override
  String rulesDaysValue(String days, String value) {
    return '$days: $value';
  }

  @override
  String rulesTimeRange(String start, String end) {
    return '$start سے $end تک';
  }

  @override
  String rulesNameAndTime(String name, String time) {
    return '$name، $time';
  }

  @override
  String get rulesNoSchoolDays => 'اسکول کا کوئی دن منتخب نہیں';

  @override
  String rulesCategoriesBlocked(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count زمرے بلاک ہیں',
      one: '1 زمرہ بلاک ہے',
      zero: 'کوئی زمرہ بلاک نہیں',
    );
    return '$_temp0';
  }

  @override
  String get rulesSafeSearchOn => 'محفوظ تلاش آن ہے';

  @override
  String get rulesSafeSearchOff => 'محفوظ تلاش بند ہے';

  @override
  String rulesAppsBlocked(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count ایپس بلاک ہیں',
      one: '1 ایپ بلاک ہے',
    );
    return '$_temp0';
  }

  @override
  String rulesAppsLimited(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count ایپس پر وقت کی حد',
      one: '1 ایپ پر وقت کی حد',
    );
    return '$_temp0';
  }

  @override
  String rulesAppsAlwaysAllowed(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count ایپس کی ہمیشہ اجازت ہے',
      one: '1 ایپ کی ہمیشہ اجازت ہے',
    );
    return '$_temp0';
  }

  @override
  String get rulesAppsNone => 'کوئی ایپ بلاک یا محدود نہیں';

  @override
  String get rulesRoutinesNone => 'ابھی کوئی روٹین نہیں';

  @override
  String rulesRoutinesMore(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count مزید',
      one: '1 اور',
    );
    return '$_temp0';
  }

  @override
  String get alertsNeedsYou => 'آپ کی توجہ درکار';

  @override
  String get alertsNothingNeedsYou => 'ابھی کسی چیز پر آپ کی توجہ درکار نہیں';

  @override
  String alertsCountAtLeast(String count) {
    return '$count+';
  }

  @override
  String alertsDayAndTime(String day, String time) {
    return '$day، $time';
  }

  @override
  String get alertReviewPending => 'جائزہ مکمل نشان زد کیا جا رہا ہے…';

  @override
  String get alertReviewNewMessage =>
      'ایک اور پیغام کی نشاندہی ہوئی ہے۔ یہ الرٹ ہٹانے کے لیے اس کا جائزہ لیں۔';

  @override
  String get alertReviewSeeMessage => 'پیغام دیکھیں';

  @override
  String get alertReviewUpdated =>
      'یہ الرٹ اپ ڈیٹ ہو گیا ہے۔ جائزہ مکمل نشان زد کرنے سے پہلے اسے دوبارہ دیکھیں۔';

  @override
  String get alertReviewNotAllowed =>
      'آپ کا جواب محفوظ ہو گیا ہے۔ خاندان کے مالک سے کہیں کہ وہ آپ کو الرٹس جائزہ مکمل نشان زد کرنے کی اجازت دیں۔';

  @override
  String get alertReviewOffline =>
      'جائزہ مکمل نشان زد نہیں کیا جا سکا۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get alertReviewRateLimited =>
      'اس وقت بہت زیادہ درخواستیں ہیں۔ تھوڑی دیر انتظار کریں اور دوبارہ کوشش کریں۔';

  @override
  String get alertReviewFailed =>
      'جائزہ مکمل نشان زد نہیں کیا جا سکا۔ دوبارہ کوشش کریں۔';

  @override
  String get alertReviewFailedAnswerSaved =>
      'آپ کا جواب محفوظ ہو گیا ہے۔ اس الرٹ کو جائزہ مکمل نشان زد نہیں کیا جا سکا۔ دوبارہ کوشش کریں۔';

  @override
  String get noConnectionStaysSignedIn =>
      'یہ فون سائن ان رہے گا۔ OSRA رابطہ کرنے کی کوشش جاری رکھے ہوئے ہے۔';

  @override
  String get signOutFailed =>
      'سائن آؤٹ نہیں ہو سکا۔ اپنا کنکشن چیک کریں اور دوبارہ کوشش کریں۔';

  @override
  String get insightsTimeByAppTitle => 'ایپ اور زمرے کے لحاظ سے وقت';

  @override
  String insightsLatest(String item) {
    return 'تازہ ترین: $item';
  }

  @override
  String insightsItemWithKind(String item, String kind) {
    return '$item ($kind)';
  }

  @override
  String insightsMostUsed(String app, String time) {
    return 'سب سے زیادہ استعمال: $app، $time';
  }

  @override
  String insightsCallsAndTextsCount(String calls, String texts) {
    return '$calls، $texts';
  }

  @override
  String get insightsHistoryRowNote => 'دن بہ دن، دیکھی گئی سائٹس کے ساتھ';

  @override
  String removeNamedItem(String name) {
    return '$name کو ہٹائیں';
  }

  @override
  String insightsLastDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'گزشتہ $count دن',
      one: 'گزشتہ 1 دن',
    );
    return '$_temp0';
  }

  @override
  String get quotedMaskDate => '[تاریخ]';

  @override
  String get quotedMaskNumber => '[نمبر]';

  @override
  String get quotedMaskPhone => '[فون نمبر]';

  @override
  String get quotedMaskEmail => '[ای میل ایڈریس]';

  @override
  String pinOpenUntil(String time) {
    return '$time تک کھلا ہے';
  }

  @override
  String get pinOpenUntilParentLocks => 'والدین کے دوبارہ لاک کرنے تک کھلا ہے';

  @override
  String get pinOpenedWithPin => 'والدین کے PIN سے کھولا گیا';

  @override
  String pinLockedAgainAt(String time) {
    return '$time پر دوبارہ لاک ہو گیا';
  }

  @override
  String pinLockNotConfirmed(String time) {
    return '$time سے دوبارہ لاک ہونا چاہیے۔ ابھی تصدیق نہیں ہوئی۔';
  }

  @override
  String get alertTitleComputerZone => 'اس کمپیوٹر کا ٹائم زون بدل دیا گیا';

  @override
  String alertBodyComputerZone(String newZone, String oldZone) {
    return 'کمپیوٹر اب $newZone دکھا رہا ہے۔ سونے کا وقت اور وقت کی حدیں اب بھی $oldZone کے مطابق ہیں۔ اگر آپ منتقل ہو گئے ہیں یا سفر میں ہیں تو نیا ٹائم زون استعمال کریں۔ ورنہ پرانا برقرار رکھیں۔';
  }

  @override
  String alertTitleUpdateNotConfirmed(String computer) {
    return '$computer پر اپ ڈیٹ کی تصدیق نہیں ہوئی';
  }

  @override
  String get alertTitleUpdateNotConfirmedGeneric => 'اپ ڈیٹ کی تصدیق نہیں ہوئی';

  @override
  String alertBodyUpdateNotConfirmed(String computer) {
    return '$computer پر OSRA Kids اپ ڈیٹ ہو رہا ہے اور اس نے ابھی تک رپورٹ نہیں بھیجی۔ تب تک وہاں لاک، ویب فلٹر اور SOS شاید کام نہ کریں۔ اگر یہ پیغام باقی رہے تو کمپیوٹر ری اسٹارٹ کریں۔';
  }

  @override
  String computerZoneUse(String zone) {
    return '$zone استعمال کریں';
  }

  @override
  String computerZoneKeep(String zone) {
    return '$zone برقرار رکھیں';
  }

  @override
  String computerZoneKept(String newZone, String oldZone) {
    return 'اس کمپیوٹر کی گھڑی $newZone دکھا رہی ہے۔ سونے کا وقت اور وقت کی حدیں $oldZone کے مطابق ہیں۔';
  }

  @override
  String get alertTitlePinPaused => 'اس کمپیوٹر پر والدین کا PIN موقوف ہے';

  @override
  String get alertBodyPinPaused =>
      'OSRA Kids اپنے PIN کی کوششوں کی گنتی نہیں پڑھ سکی۔ حفاظت کے لیے، والدین کا PIN 1 گھنٹے میں دوبارہ کام کرے گا۔ آپ کسی بھی وقت اپنے فون سے کمپیوٹر کو ان لاک کر سکتے ہیں۔';

  @override
  String get authenticatorNeeded =>
      'اس مرحلے کے لیے آپ کو توثیقی ایپ کی ضرورت ہے۔ اسے ایک بار سیٹ اپ کریں، پھر یہاں واپس آئیں۔';

  @override
  String get resetPinAfterAuthenticator =>
      'توثیقی ایپ سیٹ اپ کرنے کے 24 گھنٹے بعد آپ PIN ری سیٹ کر سکتے ہیں۔';

  @override
  String get alertTitleAfterRestore =>
      'براہِ کرم اپنے خاندان کی ترتیبات چیک کریں';

  @override
  String alertBodyAfterRestoreCheckSettings(String from, String to) {
    return 'ہمیں OSRA کو بیک اپ سے بحال کرنا پڑا۔ $from اور $to کے درمیان کی گئی تبدیلیاں غائب ہو سکتی ہیں۔ براہِ کرم ایک بار ان چیزوں کو دیکھ لیں:';
  }

  @override
  String get alertAfterRestoreRules =>
      'قواعد، وقت کی حدیں اور بلاک کردہ سائٹس: کیا سب کچھ ویسا ہی ہے جیسا آپ نے سیٹ کیا تھا؟';

  @override
  String get alertAfterRestoreNotifications =>
      'اطلاعات اور پیغامات کی جانچ: کیا درست افراد اور الرٹس آن ہیں؟';

  @override
  String get alertAfterRestoreBirthDates =>
      'تاریخِ پیدائش: کیا ہر بچے کے لیے اب بھی درست ہے؟';

  @override
  String get alertAfterRestoreDevices =>
      'ڈیوائسز: اگر آپ نے اس دوران کوئی ڈیوائس منسلک کی تھی تو اسے دوبارہ منسلک کریں۔ اپنے بچے کا صفحہ کھولیں اور «ڈیوائس جوڑیں» پر ٹیپ کریں۔';

  @override
  String alertAfterRestoreTime(String time, String zone) {
    return '$time ($zone)';
  }

  @override
  String get alertAfterRestoreButton => 'ترتیبات چیک کریں';

  @override
  String deleteAccountStillBilled(String store) {
    return 'اکاؤنٹ حذف کرنے سے آپ کی سبسکرپشن منسوخ نہیں ہوتی۔ پہلے اسے $store میں منسوخ کریں، ورنہ آپ سے رقم لی جاتی رہے گی۔';
  }

  @override
  String trialSignupTitle(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: '$days دن مفت',
      one: '1 دن مفت',
    );
    return '$_temp0';
  }

  @override
  String get trialSignupStart =>
      'آپ کے مفت دن اس وقت شروع ہوتے ہیں جب آپ اپنے ای میل پتے کی تصدیق کرتے ہیں۔ ادائیگی کے طریقے کی ضرورت نہیں، اور خود بخود کوئی رقم نہیں کٹتی۔ آپ کسی بھی وقت سبسکرائب کر سکتے ہیں۔';

  @override
  String trialSignupPrice(String month, String year) {
    return 'مفت دنوں کے بعد سبسکرپشن کی قیمت $month فی مہینہ یا $year فی سال ہے۔';
  }

  @override
  String trialSignupPriceLater(String store) {
    return 'سبسکرائب کرنے سے پہلے $store آپ کو قیمت دکھاتا ہے۔';
  }

  @override
  String get trialSignupEnd =>
      'اگر آپ سبسکرائب نہیں کرتے تو مفت دنوں کے بعد OSRA عارضی طور پر رک جاتا ہے اور آپ کے بچوں کے آلات کی حفاظت نہیں کرتا۔';

  @override
  String get trialActive => 'آپ کی مفت آزمائش جاری ہے۔';

  @override
  String trialDaysLeft(int days, String date) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: '$days دن باقی ہیں۔ مفت آزمائش ختم ہونے کی تاریخ: $date۔',
      one: '1 دن باقی ہے۔ مفت آزمائش ختم ہونے کی تاریخ: $date۔',
    );
    return '$_temp0';
  }

  @override
  String get trialNoCharge =>
      'خود بخود کوئی رقم نہیں کٹتی۔ سبسکرپشن کے بغیر مفت آزمائش کے بعد OSRA عارضی طور پر رک جاتا ہے اور آپ کے بچوں کے آلات کی حفاظت نہیں کرتا۔';

  @override
  String trialLostDays(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other:
          'اگر آپ ابھی سبسکرائب کریں تو آپ آج ادائیگی کریں گے اور آپ کے باقی $days مفت دن ختم ہو جائیں گے۔',
      one:
          'اگر آپ ابھی سبسکرائب کریں تو آپ آج ادائیگی کریں گے اور آپ کا آخری مفت دن ختم ہو جائے گا۔',
    );
    return '$_temp0';
  }

  @override
  String trialEnding(String date) {
    return 'آپ کی مفت آزمائش $date کو ختم ہو رہی ہے۔ سبسکرپشن کے بغیر OSRA اس کے بعد آپ کے بچوں کے آلات کی حفاظت نہیں کرے گا۔';
  }

  @override
  String get trialEnded =>
      'آپ کی مفت آزمائش ختم ہو گئی ہے۔ آپ کے بچوں کے آلات کی حفاظت کے لیے OSRA کو سبسکرپشن درکار ہے۔';

  @override
  String get pairNeedsPlan =>
      'پہلا آلہ جوڑنے کے لیے آپ کے خاندان کو سبسکرپشن درکار ہے۔';

  @override
  String planFinalPrice(String store) {
    return 'ادائیگی سے پہلے $store آپ کو کسی بھی ٹیکس سمیت حتمی قیمت دکھاتا ہے۔';
  }
}
