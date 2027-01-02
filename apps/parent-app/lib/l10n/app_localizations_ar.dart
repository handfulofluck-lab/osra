// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Arabic (`ar`).
class AppLocalizationsAr extends AppLocalizations {
  AppLocalizationsAr([String locale = 'ar']) : super(locale);

  @override
  String get appName => 'OSRA';

  @override
  String get deleteAccountTitle => 'حذف الحساب';

  @override
  String get deleteAccountFamilyWarning =>
      'سيؤدي هذا إلى حذف عائلتك بالكامل: كل طفل وكل جهاز وكل وليّ أمر آخر. ولا يمكن التراجع عن ذلك.';

  @override
  String get deleteAccountSelfWarning =>
      'سيؤدي هذا إلى حذف حسابك وتسجيل خروجك. وتبقى العائلة وأطفالها.';

  @override
  String get deleteAccountFamilyStopsTitle => 'ما الذي سيُحذف';

  @override
  String get deleteAccountFamilyStopsData =>
      'بيانات كل طفل: سجل المواقع، ونشاط التطبيقات والويب، وفحوصات المحادثات.';

  @override
  String get deleteAccountFamilyStopsDevices =>
      'يُلغى إقران كل جهاز مقترن، ويتوقف تطبيق أسرة للأطفال عن المراقبة.';

  @override
  String get deleteAccountFamilyStopsParents =>
      'حساب كل والد، بما في ذلك حسابك.';

  @override
  String get deleteAccountSelfStopsTitle => 'ما الذي سيُحذف';

  @override
  String get deleteAccountSelfStopsAccount =>
      'حسابك وبيانات تسجيل دخولك. وتستمر العائلة في العمل من دونك.';

  @override
  String get deleteAccountSelfStopsFamilyKept =>
      'يبقى الأطفال تحت مراقبة بقية أفراد العائلة.';

  @override
  String deleteAccountTypeEmail(String email) {
    return 'اكتب بريدك الإلكتروني للتأكيد: $email';
  }

  @override
  String get deleteAccountTypeHint => 'لا يمكن التراجع عن الحذف.';

  @override
  String get deleteAccountSubmit => 'حذف الحساب';

  @override
  String get deleteAccountBusy => 'جارٍ الحذف…';

  @override
  String get deleteAccountPasswordRequired =>
      'أدخل كلمة المرور. لا يكفي الرمز وحده لحذف الحساب.';

  @override
  String get deleteAccountReauthFailed =>
      'لم تُقبل كلمة المرور أو الرمز. لم يُحذف أي شيء.';

  @override
  String get deleteAccountConsentHeld =>
      'لديك سجلات موافقة لطفل في عائلة أخرى، لذا لا يمكن حذف هذا الحساب الآن.';

  @override
  String get deleteAccountOnlyOwner => 'مدير العائلة فقط يمكنه حذف العائلة.';

  @override
  String get deleteAccountOwnerMustUseFamily =>
      'هذا الحساب هو حساب مدير العائلة، لذا استخدم حذف العائلة بدلًا من ذلك.';

  @override
  String get deleteAccountLoadFailed =>
      'تعذّر تحميل عائلتك. تحقّق من اتصالك وحاول مرة أخرى.';

  @override
  String get deleteAccountFailed =>
      'تعذّر حذف حسابك. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String get cancel => 'إلغاء';

  @override
  String get save => 'حفظ';

  @override
  String get add => 'إضافة';

  @override
  String get continueLabel => 'متابعة';

  @override
  String get close => 'إغلاق';

  @override
  String get tryAgain => 'المحاولة مرة أخرى';

  @override
  String get retry => 'إعادة المحاولة';

  @override
  String get dismiss => 'إغلاق';

  @override
  String get system => 'النظام';

  @override
  String get light => 'فاتح';

  @override
  String get dark => 'داكن';

  @override
  String get english => 'الإنجليزية';

  @override
  String get arabic => 'العربية';

  @override
  String get unknown => 'غير معروف';

  @override
  String get never => 'لم يتصل بعد';

  @override
  String get timeUnknown => 'الوقت غير معروف';

  @override
  String get saving => 'جارٍ الحفظ…';

  @override
  String minutesShort(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes دقيقة',
      many: '$minutes دقيقة',
      few: '$minutes دقائق',
      two: 'دقيقتان',
      one: 'دقيقة واحدة',
    );
    return '$_temp0';
  }

  @override
  String get appTagline => 'أسرة — رقابة أبوية لعائلتك';

  @override
  String get serverLabel => 'الخادم (السيرفر)';

  @override
  String get serverHint => 'http://host:port';

  @override
  String serverShown(String url) {
    return 'الخادم: $url';
  }

  @override
  String get invalidServer =>
      'أدخل عنوان خادم صالحًا، مثل http://192.168.1.5:3000';

  @override
  String get emailLabel => 'البريد الإلكتروني';

  @override
  String get passwordLabel => 'كلمة المرور';

  @override
  String get accountPasswordLabel => 'كلمة مرور حسابك في تطبيق أسرة';

  @override
  String get accountPasswordNotPin => 'لا تُدخل هنا رمز PIN للوالدين.';

  @override
  String get mfaLoginStepTitle => 'أدخل الرمز المكوّن من 6 أرقام';

  @override
  String get mfaLoginStepBody =>
      'التحقق بخطوتين مفعّل في هذا الحساب. افتح تطبيق المصادقة وأدخل الرمز المعروض بجانب «OSRA».';

  @override
  String get mfaLoginVerify => 'تحقّق';

  @override
  String get mfaLoginBack => 'استخدام حساب آخر';

  @override
  String get mfaLoginCodeWrong =>
      'لم يُقبل هذا الرمز. أدخل أحدث رمز يعرضه تطبيق المصادقة.';

  @override
  String get signIn => 'تسجيل الدخول';

  @override
  String get createAccount => 'إنشاء حساب';

  @override
  String get consentRequired => 'لإنشاء حساب، يُرجى وضع علامة في هذه الخانة.';

  @override
  String get familyNameLabel => 'اسم العائلة';

  @override
  String get yourNameLabel => 'اسمك';

  @override
  String get regionLabel => 'المنطقة';

  @override
  String get regionUS => 'الولايات المتحدة';

  @override
  String get regionEU => 'الاتحاد الأوروبي';

  @override
  String get regionUK => 'المملكة المتحدة';

  @override
  String get regionOther => 'أخرى';

  @override
  String get register => 'إنشاء الحساب';

  @override
  String get registerFieldsHint =>
      'يُستخدم البريد الإلكتروني وكلمة المرور أعلاه. يجب أن تتكون كلمة المرور من 12 حرفًا على الأقل.';

  @override
  String get registerPasswordTooShort =>
      'كلمة المرور قصيرة جدًا. استخدم 12 حرفًا على الأقل.';

  @override
  String get registerNamesRequired => 'أدخل اسمك واسم العائلة.';

  @override
  String get registerEmailTaken =>
      'يوجد حساب بهذا البريد الإلكتروني بالفعل. سجّل الدخول بدلًا من ذلك أو استخدم بريدًا إلكترونيًا آخر.';

  @override
  String get authEmailInvalid => 'أدخل عنوان بريد إلكتروني صحيحًا.';

  @override
  String get authFieldsInvalid =>
      'لم تُقبل بعض البيانات. راجع النموذج وحاول مرة أخرى.';

  @override
  String get familyMapTooltip => 'خريطة العائلة';

  @override
  String get alertsTooltip => 'التنبيهات';

  @override
  String get familyMembersMenu => 'أفراد العائلة';

  @override
  String get appearanceMenu => 'المظهر';

  @override
  String get digestPreferencesMenu => 'تفضيلات الملخص';

  @override
  String get settingsTitle => 'الإعدادات';

  @override
  String get settingsGroupLanguage => 'اللغة والمظهر';

  @override
  String get settingsGroupSecurity => 'الأمان';

  @override
  String get settingsGroupAccount => 'الحساب';

  @override
  String get settingsSignOut => 'تسجيل الخروج';

  @override
  String get settingsSignOutAll => 'تسجيل الخروج من كل الأجهزة';

  @override
  String get settingsValueOn => 'مفعّل';

  @override
  String get settingsValueOff => 'غير مفعّل';

  @override
  String get settingsSignOutAllTitle => 'تسجيل الخروج من كل الأجهزة؟';

  @override
  String get settingsSignOutAllBody =>
      'سيلزم تسجيل الدخول من جديد على كل جهاز يستخدم حسابك، بما فيه هذا الجهاز.';

  @override
  String get settingsSignOutAllConfirm => 'تسجيل الخروج من كل الأجهزة';

  @override
  String get settingsSecurityCardTitle => 'إكمال تأمين حسابك';

  @override
  String get settingsSecurityCardLine => 'التحقق بخطوتين غير مفعّل';

  @override
  String get settingsSecurityCardButton => 'تفعيل';

  @override
  String get settingsTimeZone => 'المنطقة الزمنية';

  @override
  String get signOutTooltip => 'تسجيل الخروج';

  @override
  String get familyLoadFailed =>
      'تعذّر تحميل بيانات عائلتك. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String get noChildrenYet => 'لا يوجد أطفال بعد — اضغط «إضافة طفل»';

  @override
  String get addChild => 'إضافة طفل';

  @override
  String get statusOnline => 'متصل';

  @override
  String get statusOffline => 'غير متصل';

  @override
  String get noLocationYet => 'لا يوجد موقع بعد';

  @override
  String childLocationAtPlace(String place) {
    return 'في $place';
  }

  @override
  String childLocationNearPlace(String place) {
    return 'قرب $place';
  }

  @override
  String get screenTime => 'وقت الشاشة';

  @override
  String screenTimeValue(int minutes, int limit) {
    String _temp0 = intl.Intl.pluralLogic(
      limit,
      locale: localeName,
      other: '$limit دقيقة',
      many: '$limit دقيقة',
      few: '$limit دقائق',
      two: 'دقيقتان',
      one: 'دقيقة واحدة',
      zero: '—',
    );
    return '$minutes من $_temp0';
  }

  @override
  String liveActivityToday(String app, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes دقيقة اليوم',
      many: '$minutes دقيقة اليوم',
      few: '$minutes دقائق اليوم',
      two: 'دقيقتان اليوم',
      one: 'دقيقة واحدة اليوم',
    );
    return '$app · $_temp0';
  }

  @override
  String wellbeingScore(int score) {
    return 'الرفاهية $score/100';
  }

  @override
  String get wellbeingUsage => 'الاستخدام';

  @override
  String get wellbeingSocial => 'التواصل';

  @override
  String get wellbeingSafety => 'السلامة';

  @override
  String get paused => 'متوقف مؤقتًا';

  @override
  String get internet => 'الإنترنت';

  @override
  String get internetPausing => 'جارٍ إيقاف الإنترنت…';

  @override
  String get internetResuming => 'جارٍ استئناف الإنترنت…';

  @override
  String get internetPauseConfirmed => 'تم إيقاف الإنترنت';

  @override
  String get internetResumeConfirmed => 'تم استئناف الإنترنت';

  @override
  String get internetPausePartial => 'تم الإيقاف على بعض الأجهزة';

  @override
  String get internetResumePartial => 'تم الاستئناف على بعض الأجهزة';

  @override
  String get internetPauseUnconfirmed => 'لم يُؤكَّد الإيقاف';

  @override
  String get internetResumeUnconfirmed => 'لم يُؤكَّد الاستئناف';

  @override
  String get internetConfirmAll => 'تم التأكيد على جميع الأجهزة';

  @override
  String internetConfirmCount(int done, int total) {
    return 'الأجهزة التي أكّدت الطلب: $done من $total';
  }

  @override
  String internetExcluded(String device) {
    return 'لا يشمل الطلب جهاز $device';
  }

  @override
  String internetUnavailable(String device) {
    return 'لم يؤكّد جهاز $device الطلب بعد';
  }

  @override
  String internetWaitingOn(String device) {
    return 'بانتظار التأكيد من جهاز $device';
  }

  @override
  String internetNotConfirmed(String device) {
    return 'لم يؤكّد جهاز $device الطلب';
  }

  @override
  String pauseInternetTitle(String name) {
    return 'إيقاف الإنترنت مؤقتًا لـ$name؟';
  }

  @override
  String resumeInternetTitle(String name) {
    return 'استئناف الإنترنت لـ$name؟';
  }

  @override
  String get pauseInternetBody =>
      'تتوقف المواقع والتطبيقات التي تحتاج إلى الإنترنت عن العمل حتى تستأنفه. على الهواتف والأجهزة اللوحية، تظل التطبيقات المدرجة في قائمة «مسموح دائمًا» تعمل. وعلى آيفون وآيباد، تُغلق أيضًا جميع التطبيقات الأخرى ما عدا تطبيق «الهاتف».';

  @override
  String get internetRetryPause => 'إعادة إرسال الإيقاف إلى جميع الأجهزة';

  @override
  String get internetRetryResume => 'إعادة إرسال الاستئناف إلى جميع الأجهزة';

  @override
  String get internetRetryPauseSentence =>
      'إعادة إرسال الإيقاف إلى جميع الأجهزة.';

  @override
  String get internetRetryResumeSentence =>
      'إعادة إرسال الاستئناف إلى جميع الأجهزة.';

  @override
  String get resumeInternetBody =>
      'تبقى القواعد المحفوظة للتطبيقات والمواقع سارية.';

  @override
  String get pause => 'إيقاف مؤقت';

  @override
  String get resume => 'استئناف';

  @override
  String get internetChangeFailed =>
      'تعذّر تغيير الوصول إلى الإنترنت. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String get parentalConsent => 'موافقة الوالدين';

  @override
  String get childDetails => 'بيانات الطفل';

  @override
  String get consentNotice =>
      'قبل إضافة طفل، نحتاج إلى التأكّد من أنك وليّ أمره.';

  @override
  String get consentMethodLabel => 'طريقة الموافقة';

  @override
  String get jurisdictionLabel => 'أين تقيم عائلتك؟';

  @override
  String get childNameLabel => 'اسم الطفل';

  @override
  String get birthDateLabel => 'تاريخ الميلاد';

  @override
  String get birthDateHelp =>
      'تعتمد قواعد العمر في تطبيق أسرة على هذا التاريخ.';

  @override
  String get birthDateRequired =>
      'اختر تاريخ ميلاد طفلك. تطبيق أسرة مخصّص للأطفال دون 18 عامًا.';

  @override
  String get birthDateMissing => 'تاريخ الميلاد غير مُدخل';

  @override
  String get childFallback => 'الطفل';

  @override
  String get tabOverview => 'نظرة عامة';

  @override
  String get tabApps => 'التطبيقات';

  @override
  String get tabSocial => 'وسائل التواصل';

  @override
  String get tabLocation => 'الموقع';

  @override
  String get tabAlerts => 'التنبيهات';

  @override
  String get reportsTooltip => 'التقارير';

  @override
  String get searchSafetyTooltip => 'أمان البحث والويب';

  @override
  String get editRules => 'تعديل القواعد';

  @override
  String bornOn(String date) {
    return 'تاريخ الميلاد: $date';
  }

  @override
  String get socialMonitoringTitle => 'مراقبة التواصل';

  @override
  String get devices => 'الأجهزة';

  @override
  String get pairADevice => 'إقران جهاز';

  @override
  String get noDevicesRegistered => 'لا توجد أجهزة مسجّلة';

  @override
  String get renameDevice => 'إعادة تسمية الجهاز';

  @override
  String get renameDeviceTitle => 'إعادة تسمية الجهاز';

  @override
  String get deviceNameLabel => 'اسم الجهاز';

  @override
  String get deviceNameHint => 'مثلًا: هاتف المدرسة';

  @override
  String get deviceNameHelper => 'يظهر هذا الاسم لك وللوالد المشارك فقط.';

  @override
  String deviceNameUseModel(String model) {
    return 'استخدام اسم الطراز ($model)';
  }

  @override
  String get deviceNameEmpty => 'يلزم إدخال اسم للجهاز.';

  @override
  String deviceNameTooLong(int max) {
    return 'يجب ألا يزيد الاسم على $max حرفًا.';
  }

  @override
  String get renameDeviceSuccess => 'تمت إعادة تسمية الجهاز';

  @override
  String get renameDeviceFailed =>
      'تعذّرت إعادة تسمية الجهاز. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String get removeDevice => 'إزالة الجهاز';

  @override
  String removeDeviceConfirmTitle(String device) {
    return 'إزالة $device؟';
  }

  @override
  String get removeDeviceConfirmBody =>
      'ستتوقف حماية هذا الهاتف. لاستخدامه مرة أخرى، يجب إقرانه من جديد.';

  @override
  String removeDeviceSuccess(String device) {
    return 'تمت إزالة $device.';
  }

  @override
  String get removeDeviceFailed =>
      'تعذّرت إزالة الجهاز. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String lastSeenLabel(String time) {
    return 'آخر ظهور: $time';
  }

  @override
  String get deliveryStatus => 'حالة التسليم';

  @override
  String get ring => 'رنين';

  @override
  String get lock => 'قفل';

  @override
  String get unlock => 'فتح القفل';

  @override
  String get pauseNet => 'إيقاف الإنترنت';

  @override
  String get resumeNet => 'استئناف الإنترنت';

  @override
  String get checkingCommandDelivery => 'جارٍ التحقق من تسليم الأمر…';

  @override
  String get commandDeliveryUnavailable => 'حالة تسليم الأوامر غير متاحة';

  @override
  String get noCommandsYet => 'لا توجد أوامر بعد';

  @override
  String latestCommand(String type, String status, String time) {
    return 'الأحدث: $type · $status · $time';
  }

  @override
  String get bonusTime => 'وقت إضافي';

  @override
  String get extraScreenTimeToday => 'وقت شاشة إضافي لليوم فقط';

  @override
  String bonusGranted(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: 'مُنحت $minutes دقيقة إضافية اليوم',
      many: 'مُنحت $minutes دقيقة إضافية اليوم',
      few: 'مُنحت $minutes دقائق إضافية اليوم',
      two: 'مُنحت دقيقتان إضافيتان اليوم',
      one: 'مُنحت دقيقة إضافية واحدة اليوم',
    );
    return '$_temp0';
  }

  @override
  String get bonusFailed =>
      'تعذّر منح الوقت الإضافي. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String get windDown => 'الاسترخاء قبل النوم';

  @override
  String get windDownBody => 'يعرض الجهاز تنبيهًا لطيفًا للنوم، ثم يُقفل.';

  @override
  String get windDownSubtitle => 'تنبيه لطيف، ثم تُقفل الشاشة';

  @override
  String windDownConfirm(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: 'ستُقفل الشاشة على الجهاز بعد $minutes دقيقة',
      many: 'ستُقفل الشاشة على الجهاز بعد $minutes دقيقة',
      few: 'ستُقفل الشاشة على الجهاز بعد $minutes دقائق',
      two: 'ستُقفل الشاشة على الجهاز بعد دقيقتين',
      one: 'ستُقفل الشاشة على الجهاز بعد دقيقة واحدة',
    );
    return '$_temp0';
  }

  @override
  String get windDownFailed =>
      'تعذّر بدء «الاسترخاء قبل النوم». تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String commandQueued(String command, String device) {
    return 'أُرسل «$command» إلى $device — ولم يؤكّده الجهاز بعد.';
  }

  @override
  String netQueued(String action, String device) {
    return 'أُرسل «$action» إلى $device — ولم يؤكّده الجهاز بعد.';
  }

  @override
  String get commandFailed =>
      'تعذّر إرسال الأمر. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String commandErrorForbidden(String command, String device) {
    return 'لا تملك صلاحية إرسال «$command» إلى $device. يمكن لمدير العائلة منحك حق الوصول.';
  }

  @override
  String commandErrorRateLimited(String command, String device) {
    return 'لم يُرسل «$command» إلى $device: طلبات كثيرة الآن. حاول مرة أخرى بعد دقيقة.';
  }

  @override
  String commandErrorConsentWithdrawn(String command, String device) {
    return 'لم يُرسل «$command» إلى $device: لا توجد موافقة سارية لهذا الطفل، لذلك المراقبة متوقفة. افتح «موافقة الوالدين» في صفحة الطفل لمعرفة السبب.';
  }

  @override
  String commandErrorJurisdictionMismatch(String command, String device) {
    return 'لم يُرسل «$command» إلى $device: أُعطيت موافقة هذا الطفل لمنطقة غير منطقة عائلتك، لذلك المراقبة متوقفة. افتح «موافقة الوالدين» في صفحة الطفل للتفاصيل.';
  }

  @override
  String commandRefusedBackgroundLocation(String command, String device) {
    return 'لم يُرسل «$command» إلى $device. إذن الموقع على هذا الجهاز ليس مضبوطًا على «السماح طوال الوقت». افتح تطبيق أسرة للأطفال على $device وامنح هذا الإذن ليعمل تحديد الموقع وتنبيهات الأماكن.';
  }

  @override
  String commandRefusedLocationPermission(String command, String device) {
    return 'لم يُرسل «$command» إلى $device: لا يوجد إذن موقع على الجهاز. اطلب من طفلك فتح تطبيق أسرة للأطفال ومنح إذن الموقع.';
  }

  @override
  String get commandRefusedLockScreen =>
      'لا يمكن تثبيت القفل على جهاز طفلك: فعّل خدمة إمكانية الوصول لتطبيق أسرة للأطفال على ذلك الجهاز.';

  @override
  String get commandRefusedLockScreenIos =>
      'افتح تطبيق أسرة للأطفال على آيفون طفلك، واسمح له بالوصول إلى «مدة استخدام الجهاز».';

  @override
  String get commandRefusedLockScreenUnknownDevice =>
      'افتح تطبيق أسرة للأطفال على جهاز طفلك، وأكمل خطوات الأذونات.';

  @override
  String get commandRefusedWebFilter =>
      'تصفية الويب غير مُعدّة على جهاز طفلك، لذا لم يتوقف الإنترنت.';

  @override
  String get commandRefusedWebFilterStart =>
      'تعذّر بدء إيقاف الإنترنت على جهاز طفلك. افتح تطبيق أسرة للأطفال على ذلك الجهاز وحاول مرة أخرى.';

  @override
  String get commandRefusedUnsupportedCommand =>
      'يحتاج هذا الأمر إلى إصدار أحدث من تطبيق أسرة للأطفال على جهاز طفلك.';

  @override
  String commandRefusedNotSupported(String command, String device) {
    return '«$command» غير متاح على $device: لا يستطيع هذا الجهاز أو إصدار التطبيق تنفيذه، لذلك لم يُرسل شيء.';
  }

  @override
  String get commandRefusedInvalidPayload => 'رفض الجهاز إعدادات هذا الأمر.';

  @override
  String get rulesBehindHint => 'لم يستلم الهاتف هذا التغيير بعد.';

  @override
  String get rulesWaitingFirstApply => 'بانتظار أن يطبّق الهاتف القواعد.';

  @override
  String get rulesLoadFailed =>
      'تعذّر تحميل القواعد. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String get noPerAppRules => 'لا توجد قواعد خاصة بالتطبيقات';

  @override
  String get appActionBlock => 'حظر';

  @override
  String get appActionTimeLimit => 'حد زمني';

  @override
  String get appActionAllow => 'السماح';

  @override
  String get locationLoadFailed =>
      'تعذّر تحميل الموقع الجغرافي. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String get noLocationReported => 'لا يوجد موقع بعد';

  @override
  String accuracyLabel(int meters, String time) {
    return 'الدقة ±$meters م · $time';
  }

  @override
  String accuracyShort(int meters) {
    return 'الدقة ±$meters م';
  }

  @override
  String get mapPreview => 'معاينة الخريطة';

  @override
  String get mapLoadFailed => 'تعذّر تحميل الخريطة.';

  @override
  String get locationHistoryLoadFailed =>
      'تعذّر تحميل سجل المواقع الجغرافية. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String get noLocationHistoryToday => 'لا يوجد سجل مواقع لليوم';

  @override
  String get todaysRoute => 'مسار اليوم';

  @override
  String get back15Tooltip => 'رجوع 15 دقيقة';

  @override
  String get forward15Tooltip => 'تقدّم 15 دقيقة';

  @override
  String get accuracyUnknown => 'الدقة غير معروفة';

  @override
  String get readPermissionRequired =>
      'يمكن لمدير العائلة منحك حق الوصول إلى هذا.';

  @override
  String get readErrorConsentMissing =>
      'لم يُحفظ هذا التغيير: لا توجد موافقة سارية لهذا الطفل، لذلك المراقبة متوقفة. افتح «موافقة الوالدين» في صفحة الطفل لمعرفة السبب.';

  @override
  String get readErrorConsentRegion =>
      'لم يُحفظ هذا التغيير: أُعطيت موافقة هذا الطفل لمنطقة غير منطقة عائلتك. افتح «موافقة الوالدين» في صفحة الطفل للتفاصيل.';

  @override
  String addChildConsentRegion(String region) {
    return 'يجب أن تطابق منطقة الموافقة منطقة عائلتك ($region). اختر $region وحاول مرة أخرى.';
  }

  @override
  String get p04WhatWeCollect => 'البيانات التي نجمعها';

  @override
  String get p04GuardianConfirm =>
      'أنا وليّ أمر هذا الطفل (أحد والديه أو الوصي القانوني عليه).';

  @override
  String get p04GuardianRequired =>
      'حدّد المربع لتأكيد أنك وليّ أمر هذا الطفل.';

  @override
  String get editBirthDateTitle => 'تصحيح تاريخ الميلاد';

  @override
  String get editBirthDateNote =>
      'تعتمد قواعد العمر في تطبيق أسرة على هذا التاريخ، لذلك قد يؤدي تغييره إلى تشغيل ميزات أو إيقافها. يحتفظ التطبيق بسجل لهذا التغيير.';

  @override
  String editBirthDateLocked(String email) {
    return 'لا يمكن تغيير تاريخ الميلاد هذا هنا. راسلنا على $email للمساعدة.';
  }

  @override
  String get editBirthDateWouldEnd =>
      'هذا التاريخ يُنهي استخدام تطبيق أسرة لهذا الطفل، لذلك لم يُحفظ. تحقّق من التاريخ. مدير العائلة فقط يمكنه تأكيده.';

  @override
  String get endOsraTitle => 'هل هذا التاريخ صحيح؟';

  @override
  String endOsraBody(String date, String child) {
    return 'مع تاريخ الميلاد $date، ينتهي استخدام تطبيق أسرة لـ$child. تتوقف القواعد والقفل والموقع والتنبيهات والاستغاثة كلها. لا يمكنك إعادة التاريخ السابق من التطبيق.';
  }

  @override
  String get endOsraZoneTitle => 'هل هذه المنطقة الزمنية صحيحة؟';

  @override
  String endOsraZoneBody(String zone, String children) {
    return 'مع المنطقة الزمنية $zone، ينتهي استخدام تطبيق أسرة لـ$children. تتوقف القواعد والقفل والموقع والتنبيهات والاستغاثة كلها.';
  }

  @override
  String endOsraConfirmChild(String child) {
    return 'إنهاء استخدام تطبيق أسرة لـ$child';
  }

  @override
  String get endOsraConfirmChildren =>
      'إنهاء استخدام تطبيق أسرة لهؤلاء الأطفال';

  @override
  String get alertTitleTimeZoneCheck => 'تحقّق من المنطقة الزمنية للعائلة';

  @override
  String get alertTitleProtectionOnAgain => 'عادت حماية تطبيق أسرة';

  @override
  String alertBodyProtectionOnAgain(String child) {
    return 'تم تغيير المنطقة الزمنية للعائلة، وعاد تطبيق أسرة إلى العمل لـ$child. تحقّق من أن كل جهاز محمي.';
  }

  @override
  String get awaitingRestartIphone =>
      'تطبيق أسرة لا يحمي جهاز آيفون هذا بعد. افتح تطبيق أسرة للأطفال عليه، واسمح له مرة أخرى بالوصول إلى «مدة استخدام الجهاز».';

  @override
  String get awaitingRestartDevice =>
      'تطبيق أسرة لا يحمي هذا الجهاز بعد. افتح تطبيق أسرة للأطفال عليه وتأكد من اتصاله بالإنترنت.';

  @override
  String alertBodyTimeZoneCheckOwner(String zone, String child) {
    return 'مع المنطقة الزمنية $zone، توقّف تطبيق أسرة عن العمل لـ$child. هل هذه المنطقة الزمنية صحيحة؟ افتح تطبيق أسرة للإجابة.';
  }

  @override
  String alertBodyTimeZoneCheck(String child) {
    return 'مع المنطقة الزمنية للعائلة، توقّف تطبيق أسرة عن العمل لـ$child. طُلب من مدير العائلة التحقّق منها.';
  }

  @override
  String alertBodyTimeZoneEnded(String child) {
    return 'مع المنطقة الزمنية للعائلة، ينتهي استخدام تطبيق أسرة لـ$child. لم تعد القواعد والقفل والموقع والتنبيهات والاستغاثة تعمل على أجهزة $child.';
  }

  @override
  String get endOsraOthersTold => 'سيُبلَّغ أولياء الأمور الآخرون.';

  @override
  String get endOsraConfirm => 'إنهاء استخدام تطبيق أسرة لهذا الطفل';

  @override
  String get goBack => 'رجوع';

  @override
  String get alertTitleProtectionEnded => 'انتهت حماية تطبيق أسرة';

  @override
  String alertBodyProtectionEnded(String who, String child) {
    return 'تم تأكيد تاريخ ميلاد يُنهي استخدام تطبيق أسرة لـ$child بقرار من $who. لم تعد القواعد والقفل والموقع والتنبيهات والاستغاثة تعمل على أجهزة $child.';
  }

  @override
  String alertTitleConsentWithdrawn(String child) {
    return 'توقّفت حماية تطبيق أسرة لـ$child';
  }

  @override
  String alertBodyConsentWithdrawn(String who, String child) {
    return 'سُحبت الموافقة الخاصة بـ$child بقرار من $who. تتوقف الاستغاثة والتنبيهات والموقع والقواعد والقفل عن العمل على أجهزة $child. ولا يجمع تطبيق أسرة بيانات جديدة عن $child. سحب الموافقة لا يحذف البيانات التي سبق جمعها. يمكن لـ$who منح الموافقة مجددًا في تطبيق أسرة، وعندها تعود الحماية إلى العمل.';
  }

  @override
  String alertBodyConsentWithdrawnNoName(String child) {
    return 'سُحبت الموافقة الخاصة بـ$child بقرار من مدير العائلة. تتوقف الاستغاثة والتنبيهات والموقع والقواعد والقفل عن العمل على أجهزة $child. ولا يجمع تطبيق أسرة بيانات جديدة عن $child. سحب الموافقة لا يحذف البيانات التي سبق جمعها. يمكن لمدير العائلة منح الموافقة مجددًا في تطبيق أسرة، وعندها تعود الحماية إلى العمل.';
  }

  @override
  String get p04AddTitle => 'إضافة طفل';

  @override
  String get familyDone => 'تم';

  @override
  String get familyMembersTitle => 'أفراد العائلة';

  @override
  String get familyParentsHeading => 'أولياء الأمور';

  @override
  String get familyNoParents => 'لا يوجد أولياء أمور';

  @override
  String get familyInviteMember => 'دعوة فرد';

  @override
  String get familyPendingInvites => 'الدعوات المعلّقة';

  @override
  String get familyInvitesLoadFailed =>
      'تعذّر تحميل الدعوات. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String get familyNoPendingInvites => 'لا دعوات معلّقة';

  @override
  String get familyRevokeInvite => 'إلغاء الدعوة';

  @override
  String familyInviteRevoked(String email) {
    return 'أُلغيت دعوة $email';
  }

  @override
  String get familyRevokeFailed =>
      'تعذّر إلغاء الدعوة. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String get familyEnterEmail => 'أدخل عنوان بريد إلكتروني';

  @override
  String get familyInviteSent => 'أُرسلت الدعوة';

  @override
  String get familyEmailLabel => 'البريد الإلكتروني';

  @override
  String get familyRoleLabel => 'الدور';

  @override
  String get familyRoleCoParent => 'والد مشارك';

  @override
  String get familyRoleGuardian => 'ولي أمر';

  @override
  String get familyPermissions => 'الصلاحيات';

  @override
  String get listSeparator => '، ';

  @override
  String familyInviteSentTo(String email) {
    return 'أُرسلت الدعوة إلى $email.';
  }

  @override
  String get familyTokenExplanation =>
      '(نسخة تجريبية: شارك هذا الرمز — يسجّل الوالد المدعوّ ثم يرسل accept به)';

  @override
  String get familySendInvite => 'إرسال الدعوة';

  @override
  String get familyCopyToken => 'نسخ الرمز';

  @override
  String get familyTokenCopied => 'تم نسخ الرمز';

  @override
  String get familyPermRules => 'القواعد';

  @override
  String get familyPermLocation => 'الموقع';

  @override
  String get familyPermAlerts => 'التنبيهات';

  @override
  String get familyPermSocial => 'وسائل التواصل الاجتماعي';

  @override
  String get familyMapTitle => 'خريطة العائلة';

  @override
  String get familyMapAddGeofence => 'إضافة مكان';

  @override
  String familyMapLastUpdate(String time) {
    return 'آخر تحديث: $time';
  }

  @override
  String get familyMapLastUpdateUnknown => 'غير معروف';

  @override
  String familyMapBattery(int pct) {
    return 'البطارية: $pct%';
  }

  @override
  String get familyMapRing => 'رنين الجهاز';

  @override
  String get familyMapLock => 'قفل الجهاز';

  @override
  String familyMapRingQueued(String model) {
    return 'أُرسل أمر الرنين إلى $model — ولم يؤكّده الجهاز بعد.';
  }

  @override
  String familyMapLockQueued(String model) {
    return 'أُرسل أمر القفل إلى $model — ولم يؤكّده الجهاز بعد.';
  }

  @override
  String get familyMapCommandFailed =>
      'تعذّر إرسال الأمر. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String get familyMapNoChildren => 'لا يوجد أطفال لعرضهم';

  @override
  String get familyMapEnterLabel => 'أدخل اسمًا للمكان';

  @override
  String familyMapGeofenceAdded(String name) {
    return 'أُضيف المكان «$name»';
  }

  @override
  String get familyMapChild => 'الطفل';

  @override
  String get familyMapLabelField => 'الاسم (مثل: المدرسة)';

  @override
  String familyMapRadius(int meters) {
    return 'نصف القطر: $meters م';
  }

  @override
  String familyMapMeters(int meters) {
    return '$meters م';
  }

  @override
  String get familyMapCreate => 'إنشاء';

  @override
  String get alertsLoadFailed =>
      'تعذّر تحميل التنبيهات. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String get noRecentAlerts => 'لا توجد تنبيهات حديثة';

  @override
  String get acknowledgeTooltip => 'تأكيد الاستلام';

  @override
  String ageRating(String rating) {
    return 'التصنيف العمري: $rating';
  }

  @override
  String get risks => 'المخاطر';

  @override
  String get saferAlternatives => 'بدائل أكثر أمانًا';

  @override
  String get noInsightsYet => 'لا توجد معلومات عن هذا التطبيق بعد';

  @override
  String get insightsLoadFailed =>
      'تعذّر تحميل رؤى التطبيق. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String get commandLock => 'قفل';

  @override
  String get commandUnlock => 'فتح القفل';

  @override
  String get commandRing => 'رنين';

  @override
  String get commandStopRing => 'إيقاف الرنين';

  @override
  String get commandClearSos => 'إنهاء تنبيه الاستغاثة';

  @override
  String get commandPauseDevice => 'إيقاف الجهاز مؤقتًا';

  @override
  String get commandResumeDevice => 'استئناف الجهاز';

  @override
  String get commandPausingDevice => 'جارٍ إيقاف الجهاز…';

  @override
  String get commandResumingDevice => 'جارٍ استئناف الجهاز…';

  @override
  String get commandPauseInternet => 'إيقاف الإنترنت';

  @override
  String get commandResumeInternet => 'استئناف الإنترنت';

  @override
  String get scopeThisDevice => 'هذا الجهاز';

  @override
  String get scopeAllDevices => 'كل الأجهزة المقترنة';

  @override
  String get deviceControlPending => 'بانتظار تأكيد هذا الجهاز';

  @override
  String get deviceControlFailed => 'تعذّر على هذا الجهاز تطبيق التغيير';

  @override
  String get commandBonusTime => 'وقت إضافي';

  @override
  String get commandWindDown => 'الاسترخاء قبل النوم';

  @override
  String get commandLocateNow => 'تحديد الموقع الآن';

  @override
  String get commandRulesUpdated => 'تحديث القواعد';

  @override
  String get commandConsentGranted => 'منح الموافقة';

  @override
  String get commandConsentRevoked => 'سحب الموافقة';

  @override
  String get statusConfirmed => 'أكّده الجهاز';

  @override
  String get statusDelivered => 'تم التسليم — بانتظار تأكيد الجهاز';

  @override
  String get statusFailed => 'تعذّر التنفيذ على الجهاز';

  @override
  String get statusExpired => 'انتهت صلاحيته قبل التسليم';

  @override
  String get statusPending => 'قيد الانتظار — بانتظار الجهاز';

  @override
  String get alertsTitle => 'التنبيهات';

  @override
  String get noAlertsYet => 'لا توجد تنبيهات بعد';

  @override
  String get alertsMarkAllRead => 'تعليم الكل كمقروء';

  @override
  String alertsMarkAllReadFor(String name) {
    return 'تعليم كل تنبيهات $name كمقروءة';
  }

  @override
  String get alertsDismissAll => 'تجاهل الكل';

  @override
  String alertsDismissAllFor(String name) {
    return 'تجاهل كل تنبيهات $name';
  }

  @override
  String alertsMarkedRead(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'تم تعليم $count تنبيه كمقروءة',
      many: 'تم تعليم $count تنبيهًا كمقروءة',
      few: 'تم تعليم $count تنبيهات كمقروءة',
      two: 'تم تعليم تنبيهين كمقروءين',
      one: 'تم تعليم تنبيه واحد كمقروء',
      zero: 'لم يُعلَّم أي تنبيه كمقروء',
    );
    return '$_temp0';
  }

  @override
  String alertsDismissed(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'تم تجاهل $count تنبيه',
      many: 'تم تجاهل $count تنبيهًا',
      few: 'تم تجاهل $count تنبيهات',
      two: 'تم تجاهل تنبيهين',
      one: 'تم تجاهل تنبيه واحد',
      zero: 'لم يُتَجاهَل أي تنبيه',
    );
    return '$_temp0';
  }

  @override
  String get loadMore => 'تحميل المزيد';

  @override
  String get acknowledgeFailed =>
      'تعذّر تأكيد استلام التنبيه. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String categoryLabel(String category) {
    return 'الفئة: $category';
  }

  @override
  String severityLabel(String severity) {
    return 'الخطورة: $severity';
  }

  @override
  String timeLabel(String time) {
    return 'الوقت: $time';
  }

  @override
  String get allowAction => 'السماح';

  @override
  String get blockThisApp => 'حظر هذا التطبيق';

  @override
  String get appBlockedSnack => 'تم حظر التطبيق';

  @override
  String get blockFailed =>
      'تعذّر حظر التطبيق. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String get severityCritical => 'حرج';

  @override
  String get severityWarning => 'تحذير';

  @override
  String get severityInfo => 'معلومة';

  @override
  String get alertCategoryWebThreat => 'موقع محظور';

  @override
  String get alertCategoryAppBlocked => 'تطبيق محظور';

  @override
  String get alertCategoryScreenTime => 'وقت الشاشة';

  @override
  String get alertCategoryGeofence => 'الأماكن';

  @override
  String get alertCategorySos => 'استغاثة';

  @override
  String get alertCategoryAiConcern => 'محتوى مثير للقلق';

  @override
  String get alertCategoryCyberbullying => 'تنمّر';

  @override
  String get alertCategorySelfHarm => 'إيذاء النفس';

  @override
  String get alertCategoryGrooming => 'استدراج';

  @override
  String get alertCategoryTamper => 'الحماية';

  @override
  String get alertCategoryVpnDetected => 'شبكة VPN';

  @override
  String get alertCategoryInstallRequest => 'تثبيت تطبيق جديد';

  @override
  String get alertCategoryUnknownContact => 'جهة اتصال غير معروفة';

  @override
  String get tabScreenTime => 'وقت الشاشة';

  @override
  String get tabWebFilter => 'تصفية المواقع';

  @override
  String get tabRoutines => 'الروتين';

  @override
  String dailyLimit(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes دقيقة',
      many: '$minutes دقيقة',
      few: '$minutes دقائق',
      two: 'دقيقتان',
      one: 'دقيقة واحدة',
    );
    return 'الحد اليومي: $_temp0';
  }

  @override
  String weekendLimit(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes دقيقة',
      many: '$minutes دقيقة',
      few: '$minutes دقائق',
      two: 'دقيقتان',
      one: 'دقيقة واحدة',
    );
    return 'الحد الأقصى لوقت الشاشة في عطلة نهاية الأسبوع: $_temp0';
  }

  @override
  String get bedtime => 'وقت النوم';

  @override
  String get starts => 'يبدأ';

  @override
  String get ends => 'ينتهي';

  @override
  String get schoolHours => 'الساعات المدرسية';

  @override
  String blockedNowBy(String reason, String time) {
    return 'محجوب الآن بسبب $reason (حتى $time)';
  }

  @override
  String get weekdayMon => 'الاثنين';

  @override
  String get weekdayTue => 'الثلاثاء';

  @override
  String get weekdayWed => 'الأربعاء';

  @override
  String get weekdayThu => 'الخميس';

  @override
  String get weekdayFri => 'الجمعة';

  @override
  String get weekdaySat => 'السبت';

  @override
  String get weekdaySun => 'الأحد';

  @override
  String get recommendedProtection => 'الحماية الموصى بها';

  @override
  String get recommendedProtectionSubtitle =>
      'حظر جميع الفئات الـ13 الموصى بها';

  @override
  String get disablingRecommended =>
      'تعطيل الفئات الموصى بها يقلّل الحماية. هل تريد المتابعة؟';

  @override
  String get blockedCategories => 'الفئات المحظورة';

  @override
  String get categoryPornography => 'الإباحية';

  @override
  String get categoryGambling => 'المقامرة';

  @override
  String get categoryDrugs => 'المخدرات';

  @override
  String get categoryViolence => 'العنف';

  @override
  String get categoryWeapons => 'الأسلحة';

  @override
  String get categoryHate => 'خطاب الكراهية';

  @override
  String get categorySelfHarm => 'إيذاء النفس';

  @override
  String get categoryDating => 'المواعدة';

  @override
  String get categorySocialMediaNsfw => 'وسائل تواصل للبالغين';

  @override
  String get categoryChatRandom => 'دردشة عشوائية';

  @override
  String get categoryProxiesVpn => 'الخوادم الوكيلة وشبكات VPN';

  @override
  String get categoryWarez => 'القرصنة';

  @override
  String get categoryAiChatbots => 'روبوتات الدردشة بالذكاء الاصطناعي';

  @override
  String get categoryLgbt => 'الشذوذ الجنسي';

  @override
  String get categorySocialMedia => 'وسائل التواصل الاجتماعي';

  @override
  String get categoryChat => 'الدردشة';

  @override
  String get allowedDomainsLabel => 'المواقع المسموح بها (مفصولة بفواصل)';

  @override
  String get blockedDomainsLabel => 'المواقع المحظورة (مفصولة بفواصل)';

  @override
  String get enforceSafeSearch => 'تفعيل البحث الآمن';

  @override
  String get youtubeRestrictedMode => 'وضع تقييد المحتوى في يوتيوب';

  @override
  String get youtubeRestrictedDesc =>
      'يُخفي معظم الفيديوهات غير المناسبة، لكن تصفية يوتيوب نفسها تفوّت بعضها، فللتأكد احظر يوتيوب أو اضبط له حدًا زمنيًا في «التطبيقات».';

  @override
  String get strict => 'صارم';

  @override
  String get moderate => 'متوسط';

  @override
  String get off => 'غير مفعّل';

  @override
  String get alwaysAllowed => 'مسموح دائمًا';

  @override
  String get alwaysAllowedDesc =>
      'تظل هذه التطبيقات مفتوحة أثناء وقت النوم والساعات المدرسية والإيقاف المؤقت والروتين.';

  @override
  String get addPaymentApp => 'إضافة تطبيق دفع';

  @override
  String get bedtimeBlocksPayments =>
      'يحجب وقت النوم أيضًا تطبيقات الدفع مثل Samsung Pay أو Google Wallet. إذا كانت عائلتك تحتاج أحدها ليلًا، فأضفه إلى «مسموح دائمًا» أدناه.';

  @override
  String get noAlwaysAllowedApps => 'لا توجد تطبيقات مسموح بها دائمًا بعد';

  @override
  String get addApp => 'إضافة تطبيق';

  @override
  String get addAppRule => 'إضافة قاعدة تطبيق';

  @override
  String get chooseInstalledApp => 'اختيار من تطبيقات الطفل';

  @override
  String get installedAppsTitle => 'التطبيقات المثبتة';

  @override
  String get searchApps => 'البحث في التطبيقات';

  @override
  String get showSystemApps => 'إظهار تطبيقات النظام';

  @override
  String get alreadyRuled => 'له قاعدة بالفعل';

  @override
  String get essentialAppRow => 'مسموح دائمًا (ضروري للمكالمات والسلامة)';

  @override
  String get installedAppsEmpty => 'لم يُرسل جهاز الطفل قائمة تطبيقاته بعد';

  @override
  String get installedAppsEmptyHint =>
      'تظهر القائمة بعد التحديث التالي من جهاز الطفل (خلال 15 دقيقة كحد أقصى).';

  @override
  String get appInfoOffTitle => 'لا تصل قائمة التطبيقات ولا وقت الشاشة';

  @override
  String get appInfoOffBody =>
      'لا يرسل هاتف طفلك هذه المعلومات. لتفعيل إرسالها، افتح تطبيق أسرة للأطفال على ذلك الهاتف وأكمل الإعداد. ستحتاج إلى رمز PIN للوالدين. القواعد التي وضعتها ما زالت تعمل.';

  @override
  String get appInfoOffOlderList =>
      'التطبيقات المعروضة هنا من آخر قائمة أُرسلت، وقد لا تكون محدَّثة.';

  @override
  String get appPickerIosEmptyTitle => 'لم تُختر أي تطبيقات بعد';

  @override
  String appPickerIosEmptyBody(Object child) {
    return 'افتح تطبيق أسرة للأطفال على آيفون $child واختر التطبيقات التي تريد إدارتها، وستظهر هنا.';
  }

  @override
  String get installedAppsNoMatch => 'لا توجد تطبيقات تطابق بحثك.';

  @override
  String get installedAppsLoadFailed =>
      'تعذّر تحميل التطبيقات المثبّتة. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String get appNoLongerInstalled => 'تطبيق لم يعد مثبّتًا';

  @override
  String get appNoLongerInstalledRemove => 'تطبيق لم يعد مثبّتًا. إزالة';

  @override
  String get appNamePending => 'الاسم غير متوفّر بعد';

  @override
  String get appNamePendingRemove => 'الاسم غير متوفّر بعد. إزالة';

  @override
  String installedAppsTruncated(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'عرض أول $count تطبيق',
      many: 'عرض أول $count تطبيقًا',
      few: 'عرض أول $count تطبيقات',
      two: 'عرض أول تطبيقين',
      one: 'عرض أول تطبيق',
    );
    return '$_temp0';
  }

  @override
  String get addAlwaysAllowedTitle => 'إضافة تطبيق مسموح دائمًا';

  @override
  String get appNameLabel => 'اسم التطبيق';

  @override
  String get packageIdLabel => 'معرّف الحزمة (مثل com.example.app)';

  @override
  String get limitPerDayLabel => 'الحد اليومي (بالدقائق)';

  @override
  String get addRoutine => 'إضافة روتين';

  @override
  String get editRoutine => 'تعديل الروتين';

  @override
  String get nameLabel => 'الاسم';

  @override
  String startTimeButton(String time) {
    return 'يبدأ: $time';
  }

  @override
  String endTimeButton(String time) {
    return 'ينتهي: $time';
  }

  @override
  String get blockedAppsLabel => 'التطبيقات المحظورة (مفصولة بفواصل)';

  @override
  String get allowedAppsLabel => 'التطبيقات المسموح بها (مفصولة بفواصل)';

  @override
  String get rulesSaved => 'تم حفظ القواعد';

  @override
  String get reportsTitle => 'التقارير';

  @override
  String get screenTimeWebHistoryTooltip => 'وقت الشاشة وسجل التصفح';

  @override
  String get sevenDays => '7 أيام';

  @override
  String get thirtyDays => '30 يومًا';

  @override
  String get reportLoadFailed =>
      'تعذّر تحميل التقرير. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String noActivityDays(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'لم يُسجَّل أي نشاط خلال آخر $days يوم',
      many: 'لم يُسجَّل أي نشاط خلال آخر $days يومًا',
      few: 'لم يُسجَّل أي نشاط خلال آخر $days أيام',
      two: 'لم يُسجَّل أي نشاط خلال آخر يومين',
      one: 'لم يُسجَّل أي نشاط خلال آخر يوم',
    );
    return '$_temp0';
  }

  @override
  String get appUsage => 'استخدام التطبيقات';

  @override
  String totalAverage(int total, int avg) {
    String _temp0 = intl.Intl.pluralLogic(
      total,
      locale: localeName,
      other: '$total دقيقة',
      many: '$total دقيقة',
      few: '$total دقائق',
      two: 'دقيقتان',
      one: 'دقيقة واحدة',
    );
    String _temp1 = intl.Intl.pluralLogic(
      avg,
      locale: localeName,
      other: '$avg دقيقة يوميًا',
      many: '$avg دقيقة يوميًا',
      few: '$avg دقائق يوميًا',
      two: 'دقيقتان يوميًا',
      one: 'دقيقة واحدة يوميًا',
    );
    return 'الإجمالي: $_temp0 · المتوسط: $_temp1';
  }

  @override
  String chartLegendRow(String app, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes دقيقة',
      many: '$minutes دقيقة',
      few: '$minutes دقائق',
      two: 'دقيقتان',
      one: 'دقيقة واحدة',
    );
    return '$app: $_temp0';
  }

  @override
  String get noAppUsage => 'لم يُسجَّل أي استخدام للتطبيقات';

  @override
  String get noPerAppBreakdown => 'تفاصيل الاستخدام لكل تطبيق غير متاحة';

  @override
  String get webSection => 'الويب';

  @override
  String urlVisits(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count زيارة لمواقع',
      many: '$count زيارة لمواقع',
      few: '$count زيارات لمواقع',
      two: 'زيارتان لمواقع',
      one: 'زيارة واحدة لموقع',
      zero: 'لا زيارات لمواقع',
    );
    return '$_temp0';
  }

  @override
  String get noBlockedDomains => 'لا توجد مواقع محظورة';

  @override
  String blockedTimes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'حُظر $count مرة',
      many: 'حُظر $count مرة',
      few: 'حُظر $count مرات',
      two: 'حُظر مرتين',
      one: 'حُظر مرة واحدة',
    );
    return '$_temp0';
  }

  @override
  String get safeSearchForced => 'تفعيل البحث الآمن على يوتيوب';

  @override
  String get restrictedModeNote =>
      'يتطلب الوضع المقيّد فحص HTTPS على كمبيوتر الطفل (راجع الدليل)';

  @override
  String get socialAndCommunication => 'التواصل والاتصالات';

  @override
  String socialConcerns(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count تنبيه من وسائل التواصل الاجتماعي',
      many: '$count تنبيهًا من وسائل التواصل الاجتماعي',
      few: '$count تنبيهات من وسائل التواصل الاجتماعي',
      two: 'تنبيهان من وسائل التواصل الاجتماعي',
      one: 'تنبيه واحد من وسائل التواصل الاجتماعي',
      zero: 'لا تنبيهات من وسائل التواصل الاجتماعي',
    );
    return '$_temp0';
  }

  @override
  String callsCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count مكالمة',
      many: '$count مكالمة',
      few: '$count مكالمات',
      two: 'مكالمتان',
      one: 'مكالمة واحدة',
      zero: 'لا مكالمات',
    );
    return '$_temp0';
  }

  @override
  String smsCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count رسالة نصية',
      many: '$count رسالة نصية',
      few: '$count رسائل نصية',
      two: 'رسالتان نصيتان',
      one: 'رسالة نصية واحدة',
      zero: 'لا رسائل نصية',
    );
    return '$_temp0';
  }

  @override
  String get screenTimeWebTitle => 'وقت الشاشة والويب';

  @override
  String daysShort(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: '$days يوم',
      many: '$days يومًا',
      few: '$days أيام',
      two: 'يومان',
      one: 'يوم',
    );
    return '$_temp0';
  }

  @override
  String get couldNotLoadScreenTime =>
      'تعذّر تحميل وقت الشاشة. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String noScreenTimeData(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'لا توجد بيانات وقت شاشة خلال آخر $days يوم',
      many: 'لا توجد بيانات وقت شاشة خلال آخر $days يومًا',
      few: 'لا توجد بيانات وقت شاشة خلال آخر $days أيام',
      two: 'لا توجد بيانات وقت شاشة خلال آخر يومين',
      one: 'لا توجد بيانات وقت شاشة خلال آخر يوم',
    );
    return '$_temp0';
  }

  @override
  String noScreenTimeRecorded(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'لم يُسجَّل وقت شاشة خلال آخر $days يوم',
      many: 'لم يُسجَّل وقت شاشة خلال آخر $days يومًا',
      few: 'لم يُسجَّل وقت شاشة خلال آخر $days أيام',
      two: 'لم يُسجَّل وقت شاشة خلال آخر يومين',
      one: 'لم يُسجَّل وقت شاشة خلال آخر يوم',
    );
    return '$_temp0';
  }

  @override
  String totalOverDays(int total, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      total,
      locale: localeName,
      other: '$total دقيقة',
      many: '$total دقيقة',
      few: '$total دقائق',
      two: 'دقيقتان',
      one: 'دقيقة واحدة',
    );
    String _temp1 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count يوم',
      many: '$count يومًا',
      few: '$count أيام',
      two: 'يومين',
      one: 'يوم واحد',
    );
    return 'الإجمالي: $_temp0 خلال $_temp1';
  }

  @override
  String fewerDaysReturned(int returned, int requested) {
    return 'وصلت بيانات $returned فقط من الأيام المطلوبة وعددها $requested؛ تُعرض تلك الأيام كما هي.';
  }

  @override
  String get dayByDay => 'يومًا بيوم';

  @override
  String get browsingHistory => 'سجل التصفح';

  @override
  String get blockedOnly => 'المحظور فقط';

  @override
  String get showLabel => 'عرض';

  @override
  String get couldNotLoadBrowsing =>
      'تعذّر تحميل سجل التصفح. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String noBlockedSites(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'لا توجد مواقع محظورة خلال آخر $days يوم',
      many: 'لا توجد مواقع محظورة خلال آخر $days يومًا',
      few: 'لا توجد مواقع محظورة خلال آخر $days أيام',
      two: 'لا توجد مواقع محظورة خلال آخر يومين',
      one: 'لا توجد مواقع محظورة خلال آخر يوم',
    );
    return '$_temp0';
  }

  @override
  String noBrowsingHistory(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'لا يوجد سجل تصفح خلال آخر $days يوم',
      many: 'لا يوجد سجل تصفح خلال آخر $days يومًا',
      few: 'لا يوجد سجل تصفح خلال آخر $days أيام',
      two: 'لا يوجد سجل تصفح خلال آخر يومين',
      one: 'لا يوجد سجل تصفح خلال آخر يوم',
    );
    return '$_temp0';
  }

  @override
  String showingLatestVisits(int limit) {
    return 'تُعرض آخر $limit زيارة. اختر عددًا أكبر لرؤية المزيد.';
  }

  @override
  String get blocked => 'محظور';

  @override
  String get allowed => 'مسموح';

  @override
  String dayTooltip(String date, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes دقيقة',
      many: '$minutes دقيقة',
      few: '$minutes دقائق',
      two: 'دقيقتان',
      one: 'دقيقة واحدة',
    );
    return '$date: $_temp0';
  }

  @override
  String get scanQr =>
      'امسح رمز QR باستخدام تطبيق أسرة للأطفال على جهاز الطفل.';

  @override
  String get typeSixDigit =>
      'إذا تعذّر المسح بالكاميرا، فأدخل الرمز المكوّن من 6 أرقام أدناه على جهاز الطفل.';

  @override
  String get codeExpired => 'انتهت صلاحية الرمز';

  @override
  String get generateNewCode => 'أنشئ رمزًا جديدًا لمتابعة الإقران.';

  @override
  String pairingQrSemantics(String code) {
    return 'رمز QR للإقران $code';
  }

  @override
  String expiresIn(String time) {
    return 'تنتهي صلاحية الرمز خلال $time';
  }

  @override
  String get regenerate => 'إعادة الإنشاء';

  @override
  String get copyCode => 'نسخ الرمز';

  @override
  String get codeCopied => 'تم نسخ الرمز';

  @override
  String codeWorksOnce(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: 'يعمل الرمز مرة واحدة وتنتهي صلاحيته بعد $minutes دقيقة.',
      many: 'يعمل الرمز مرة واحدة وتنتهي صلاحيته بعد $minutes دقيقة.',
      few: 'يعمل الرمز مرة واحدة وتنتهي صلاحيته بعد $minutes دقائق.',
      two: 'يعمل الرمز مرة واحدة وتنتهي صلاحيته بعد دقيقتين.',
      one: 'يعمل الرمز مرة واحدة وتنتهي صلاحيته بعد دقيقة واحدة.',
    );
    return '$_temp0';
  }

  @override
  String get pairCodeError =>
      'لم يصل من خدمة أسرة رمز إقران صالح. اضغط «إعادة الإنشاء».';

  @override
  String get pairCreateError =>
      'تعذّر إنشاء رمز الإقران. تحقّق من الاتصال وحاول مرة أخرى.';

  @override
  String get pairConsentError =>
      'يتطلب إنشاء رمز الإقران موافقة الوالدين لهذا الطفل. ارجع وأضف الطفل مرة أخرى ثم حاول مرة أخرى.';

  @override
  String get pairClaimTitle => 'جهاز يطلب الانضمام';

  @override
  String pairClaimBody(String device) {
    return 'يطلب $device الإقران. اسمح به فقط إذا كان هو الجهاز الذي أمامك.';
  }

  @override
  String get pairClaimDeny => 'رفض';

  @override
  String get pairClaimAllowed => 'تم السماح. يُكمل الهاتف الإقران الآن…';

  @override
  String pairClaimPaired(String device) {
    return 'تم إقران $device.';
  }

  @override
  String get pairClaimDenied => 'تم الرفض. أنشئ رمزًا جديدًا لإقران هاتف.';

  @override
  String get pairClaimError => 'لم يتم ذلك. حاول مرة أخرى.';

  @override
  String get pairClaimDataCleared =>
      'مُسحت بيانات تطبيق أسرة للأطفال على هذا الهاتف، لذلك فقد حمايته. اسمح به فقط إذا كنت تتوقع ذلك.';

  @override
  String get appearanceTitle => 'المظهر';

  @override
  String get themeLabel => 'نمط العرض';

  @override
  String get appearanceDesc =>
      'يتبع هذا الجهاز إعدادات النظام. يُطبَّق الوضع الفاتح أو الداكن على تطبيق أسرة فقط.';

  @override
  String followingDevice(String mode) {
    return 'يتبع الجهاز (حاليًا $mode).';
  }

  @override
  String get lightAlwaysOn => 'المظهر الفاتح مفعّل دائمًا.';

  @override
  String get darkAlwaysOn => 'المظهر الداكن مفعّل دائمًا.';

  @override
  String get languageLabel => 'اللغة';

  @override
  String get languageDesc =>
      'يتبع خيار «النظام» لغة هذا الجهاز. اختر لغة لتغييرها في تطبيق أسرة فقط.';

  @override
  String followingLanguage(String language) {
    return 'تتبع الجهاز (حاليًا $language).';
  }

  @override
  String get englishAlwaysOn => 'اللغة الإنجليزية مفعّلة دائمًا.';

  @override
  String get arabicAlwaysOn => 'اللغة العربية مفعّلة دائمًا.';

  @override
  String get monitoring => 'المراقبة';

  @override
  String get monitoringSaved => 'تم حفظ إعدادات المراقبة';

  @override
  String get saveFailed =>
      'تعذّر حفظ التغييرات. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String get saveFailedServer =>
      'تعذّر حفظ التغييرات. ما زالت تغييراتك هنا، فحاول مرة أخرى.';

  @override
  String unsentChildPause(String child) {
    return 'تعذّر إيقاف الإنترنت مؤقتًا لـ$child.';
  }

  @override
  String unsentChildResume(String child) {
    return 'تعذّر استئناف الإنترنت لـ$child.';
  }

  @override
  String unsavedChildChange(String child) {
    return 'تعذّر حفظ التغيير الخاص بـ$child.';
  }

  @override
  String get unsavedChildChangeOpen => 'فتح';

  @override
  String get saveMonitoring => 'حفظ إعدادات المراقبة';

  @override
  String get concerns => 'ما يثير القلق';

  @override
  String get flagVoteQuestion => 'هل هذه الرسالة مقلقة فعلًا؟';

  @override
  String get flagVoteConcerning => 'مقلقة';

  @override
  String get flagVoteNotConcerning => 'غير مقلقة';

  @override
  String get flagVoteHelp =>
      'إجابتك تساعد تطبيق أسرة للأطفال على فحص الرسائل بدقة أكبر.';

  @override
  String get ownerPresenceBody =>
      'افتح قفل الهاتف لحفظ التغييرات في إعدادات عائلتك.';

  @override
  String get ownerPresenceCancelled => 'لم يتغيّر شيء. أكّد هويتك للحفظ.';

  @override
  String get ownerPresenceNoLockTitle => 'فعّل قفل الشاشة أولًا';

  @override
  String get ownerPresenceNoLockBody =>
      'لحماية إعدادات عائلتك، لا يحفظ تطبيق أسرة أي تغيير إلا بعد فتح قفل هذا الهاتف. أضف رمز PIN أو نقشًا أو بصمة إصبع أو فتح القفل بالوجه من الإعدادات، ثم عُد إلى هنا.';

  @override
  String get flagVoteThanks => 'شكرًا، سُجّلت إجابتك';

  @override
  String get socialMuteSenderMuted =>
      'تم كتم تنبيهات الرسائل النصية المتكررة من هذا المرسل.';

  @override
  String get socialMuteTemplateSuppressed =>
      'تم كتم تنبيهات الرسائل المطابقة لهذه الرسالة من هذا المرسل لمدة 7 أيام.';

  @override
  String get socialMuteNone => 'شكرًا، سُجّلت إجابتك. لم يُكتم أي تنبيه.';

  @override
  String flagVoteBy(String name, String vote) {
    return '$name: $vote';
  }

  @override
  String get flagVoteA11yConcerning => 'اعتبار الرسالة مقلقة';

  @override
  String get flagVoteA11yNotConcerning => 'اعتبار الرسالة غير مقلقة';

  @override
  String get flagVoteClear => 'إلغاء إجابتي';

  @override
  String get flagVoteCleared => 'أُلغيت إجابتك';

  @override
  String get flagVoteA11yClear => 'إلغاء إجابتك عن هذه الرسالة';

  @override
  String get vaultTrustCopy =>
      'تنتقل المقتطفات عبر اتصال مشفّر، وتُخزَّن مشفّرة على خوادم تطبيق أسرة.';

  @override
  String get noConcernsDetected => 'لم يتم رصد ما يثير القلق';

  @override
  String get unknownContact => 'جهة اتصال غير معروفة';

  @override
  String get unknownApp => 'تطبيق غير معروف';

  @override
  String get noPreviewAvailable => 'لا تتوفر معاينة';

  @override
  String get viewInDecryptionVault => 'عرض التفاصيل';

  @override
  String get socialMessage => 'رسالة على وسائل التواصل الاجتماعي';

  @override
  String get callsAndTexts => 'المكالمات الهاتفية والرسائل النصية';

  @override
  String get iosNoCallMonitoring =>
      'لا تتوفر مراقبة المكالمات الهاتفية والرسائل النصية على آيفون.';

  @override
  String get noCallsOrTexts => 'لا توجد مكالمات هاتفية أو رسائل نصية بعد';

  @override
  String get activityLockRow => 'الجهاز مقفل';

  @override
  String activityLockRowDetail(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'ظهرت شاشة القفل $count مرة',
      many: 'ظهرت شاشة القفل $count مرة',
      few: 'ظهرت شاشة القفل $count مرات',
      two: 'ظهرت شاشة القفل مرتين',
      one: 'ظهرت شاشة القفل مرة واحدة',
      zero: 'لم تظهر شاشة القفل',
    );
    return '$_temp0';
  }

  @override
  String get unknownNumber => 'رقم غير معروف';

  @override
  String get trustedContacts => 'جهات اتصال موثوقة';

  @override
  String get trustedContactsDesc =>
      'لن تصلك تنبيهات عن التواصل مع الأرقام المدرجة هنا.';

  @override
  String get phoneNumberLabel => 'رقم الهاتف';

  @override
  String get saveAllowlist => 'حفظ جهات الاتصال الموثوقة';

  @override
  String get allowlistSaved => 'تم حفظ جهات الاتصال الموثوقة';

  @override
  String get relativeJustNow => 'الآن';

  @override
  String relativeMinutesAgo(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'قبل $count دقيقة',
      many: 'قبل $count دقيقة',
      few: 'قبل $count دقائق',
      two: 'قبل دقيقتين',
      one: 'قبل دقيقة',
    );
    return '$_temp0';
  }

  @override
  String relativeHoursAgo(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'قبل $count ساعة',
      many: 'قبل $count ساعة',
      few: 'قبل $count ساعات',
      two: 'قبل ساعتين',
      one: 'قبل ساعة',
    );
    return '$_temp0';
  }

  @override
  String alertChildLabel(String name) {
    return 'الطفل: $name';
  }

  @override
  String relativeOverHoursAgo(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'قبل أكثر من $count ساعة',
      many: 'قبل أكثر من $count ساعة',
      few: 'قبل أكثر من $count ساعات',
      two: 'قبل أكثر من ساعتين',
      one: 'قبل أكثر من ساعة',
    );
    return '$_temp0';
  }

  @override
  String relativeDaysAgo(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'قبل $count يوم',
      many: 'قبل $count يومًا',
      few: 'قبل $count أيام',
      two: 'قبل يومين',
      one: 'قبل يوم',
    );
    return '$_temp0';
  }

  @override
  String get decryptedVaultContent => 'رسالة';

  @override
  String get encryptedFamilyVault => 'تخزين مشفّر';

  @override
  String get decryptedContent => 'مقتطف';

  @override
  String get copy => 'نسخ';

  @override
  String get contentCopied => 'تم نسخ المحتوى إلى الحافظة';

  @override
  String get noPreviewContent => 'لا يوجد محتوى معاينة متاح';

  @override
  String get detectedConcernTypes => 'أنواع المخاوف المكتشفة';

  @override
  String get commandDeliveryTitle => 'تسليم الأوامر';

  @override
  String get couldNotLoadChild => 'تعذّر تحميل بيانات هذا الطفل';

  @override
  String get noDevicesForChild => 'لا توجد أجهزة مسجّلة لهذا الطفل';

  @override
  String get deliveryExplanation =>
      'لا يُعدّ الأمر مؤكدًا إلا عندما يردّ جهاز الطفل. يعني «تم التسليم» أن الجهاز استلمه، ولم يؤكّد تنفيذه.';

  @override
  String get couldNotLoadCommandHistory =>
      'تعذّر تحميل سجل الأوامر. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String createdEvent(String time) {
    return 'أُنشئ $time';
  }

  @override
  String deliveredEvent(String time) {
    return 'سُلّم $time';
  }

  @override
  String confirmedEvent(String time) {
    return 'أُكّد $time';
  }

  @override
  String get mfaMenu => 'التحقق بخطوتين';

  @override
  String get mfaSettingsTitle => 'التحقق بخطوتين';

  @override
  String get mfaStatusOn => 'مفعّل';

  @override
  String get mfaStatusOff => 'غير مفعّل';

  @override
  String get mfaSettingsStatusOn => 'التحقق بخطوتين مفعّل.';

  @override
  String get mfaSettingsStatusOff => 'التحقق بخطوتين غير مفعّل.';

  @override
  String get mfaSettingsExplanation =>
      'عند تفعيله، يتطلب تسجيل الدخول رمزًا من تطبيق المصادقة بالإضافة إلى كلمة المرور.';

  @override
  String get mfaSetupAuthenticator => 'إعداد تطبيق المصادقة';

  @override
  String get mfaReplaceAuthenticator => 'استبدال تطبيق المصادقة';

  @override
  String get mfaRecoveryCodesTitle => 'رموز الاسترداد';

  @override
  String get mfaRecoveryCodesExplanation =>
      'عشرة رموز للاستخدام مرة واحدة. كل رمز يتيح لك تسجيل الدخول مرة واحدة إذا فقدت تطبيق المصادقة.';

  @override
  String get mfaRegenerateCodes => 'إنشاء رموز استرداد جديدة';

  @override
  String get mfaRegenerateWarning =>
      'إنشاء رموز جديدة يستبدل الرموز القديمة، وتتوقف القديمة عن العمل فورًا.';

  @override
  String get mfaSessionNotice =>
      'انتهت جلستك عند تفعيل التحقق بخطوتين. سجّل الدخول مجددًا باستخدام تطبيق المصادقة الجديد.';

  @override
  String get forgotPasswordLink => 'هل نسيت كلمة المرور؟';

  @override
  String get forgotPasswordTitle => 'إعادة تعيين كلمة المرور';

  @override
  String get forgotPasswordIntro =>
      'أدخل البريد الإلكتروني لحسابك. سنرسل لك رابطًا لاختيار كلمة مرور جديدة. يظل الرابط صالحًا لمدة 15 دقيقة.';

  @override
  String get forgotPasswordSubmit => 'إرسال الرابط';

  @override
  String get forgotPasswordSent =>
      'إذا كان هناك حساب يستخدم هذا البريد الإلكتروني، فسيصلك رابط لاختيار كلمة مرور جديدة. تحقّق من صندوق الوارد ومجلد الرسائل غير المرغوب فيها.';

  @override
  String get forgotPasswordBackToSignIn => 'العودة إلى تسجيل الدخول';

  @override
  String get forgotPasswordEmailRequired => 'أدخل بريدك الإلكتروني.';

  @override
  String get forgotPasswordInvalidEmail =>
      'تحقّق من عنوان البريد الإلكتروني وحاول مرة أخرى.';

  @override
  String get forgotPasswordUnavailable =>
      'تعذّر إرسال الرابط الآن. حاول مرة أخرى بعد دقيقة.';

  @override
  String get forgotPasswordNetwork =>
      'تعذّر الوصول إلى خدمة أسرة. تحقّق من اتصالك وحاول مرة أخرى.';

  @override
  String get mfaEnabledOtherDevicesSignedOut =>
      'تم تفعيل التحقق بخطوتين. تم تسجيل خروج أجهزتك الأخرى.';

  @override
  String get mfaReauthTitle => 'أكّد هويتك';

  @override
  String get mfaReauthCode => 'رمز تطبيق المصادقة';

  @override
  String get mfaReauthRequired =>
      'أدخل كلمة المرور أو رمزًا حاليًا من تطبيق المصادقة.';

  @override
  String get mfaReauthFailed => 'لم يتم قبول كلمة المرور أو الرمز.';

  @override
  String get mfaReauthBoth =>
      'أدخل كلمة المرور ورمزًا حاليًا من تطبيق المصادقة.';

  @override
  String get mfaReauthPasswordExplanation =>
      'أدخل كلمة مرور حسابك لإنشاء رموز استرداد جديدة.';

  @override
  String get mfaReauthPasswordRequired => 'أدخل كلمة المرور.';

  @override
  String get mfaReauthPasswordFailed => 'لم يتم قبول كلمة المرور.';

  @override
  String get mfaEnrollTitle => 'إعداد التحقق بخطوتين';

  @override
  String get mfaEnrollIntro =>
      'امسح هذا الرمز بتطبيق المصادقة، ثم أدخل الرمز المكوّن من 6 أرقام الذي يعرضه.';

  @override
  String get mfaEnrollManual => 'تعذّر المسح؟ أدخل هذا المفتاح في التطبيق:';

  @override
  String get mfaSecretCopied => 'تم نسخ المفتاح';

  @override
  String get mfaSecretSemantics => 'مفتاح إعداد تطبيق المصادقة';

  @override
  String get mfaEnrollAfterRecovery =>
      'أعدّ تطبيق مصادقة جديدًا لهذا الحساب. يبقى التحقق بخطوتين غير مفعّل إلى أن تؤكّد الرمز منه.';

  @override
  String get mfaCodeFieldLabel => 'رمز من 6 أرقام';

  @override
  String get mfaVerify => 'تفعيل التحقق بخطوتين';

  @override
  String get mfaVerifying => 'جارٍ التحقق…';

  @override
  String get mfaInvalidCode =>
      'لم يتم قبول هذا الرمز. تحقّق من ساعة هاتفك وجرّب الرمز التالي.';

  @override
  String get mfaNotEnrolled => 'لم يعد هذا الإعداد صالحًا. ابدأ من جديد.';

  @override
  String get mfaSessionError =>
      'انتهت جلستك. سجّل الدخول مجددًا ثم حاول مرة أخرى.';

  @override
  String get mfaRecoveryExpired =>
      'انتهت جلسة الاسترداد. ابدأ الاسترداد من جديد.';

  @override
  String get mfaTooManyAttempts =>
      'محاولات كثيرة جدًا. انتظر دقيقة ثم حاول مرة أخرى.';

  @override
  String get mfaNetworkError =>
      'تعذّر الاتصال بخدمة أسرة. تحقّق من اتصالك بالإنترنت ثم حاول مرة أخرى.';

  @override
  String get mfaRequestFailed => 'تعذّر إتمام العملية. حاول مرة أخرى.';

  @override
  String get mfaEnrollError =>
      'تعذّر إنشاء مفتاح إعداد تطبيق المصادقة. حاول مرة أخرى.';

  @override
  String get mfaNoRecoveryCodes =>
      'لم تصل رموز الاسترداد. حاول مرة أخرى قبل مغادرة هذه الشاشة.';

  @override
  String get mfaCodesTitle => 'احفظ رموز الاسترداد';

  @override
  String get mfaCodesIntro =>
      'لن تُعرض هذه الرموز العشرة مرة أخرى. اكتبها أو انسخها إلى مكان آمن.';

  @override
  String get mfaCopyAllCodes => 'نسخ كل الرموز';

  @override
  String get mfaCodesCopied => 'تم نسخ رموز الاسترداد';

  @override
  String get mfaCodesSavedCheckbox => 'لقد حفظت هذه الرموز';

  @override
  String get mfaCodesConfirm => 'لقد حفظت هذه الرموز';

  @override
  String get mfaCodesLeaveTitle => 'المغادرة دون حفظ؟';

  @override
  String get mfaCodesLeaveBody =>
      'لا يمكن عرض هذه الرموز مرة أخرى. إذا غادرت الآن، فستحتاج إلى إنشاء رموز جديدة من «الإعدادات».';

  @override
  String get mfaCodesStay => 'البقاء';

  @override
  String get mfaCodesLeave => 'المغادرة على أي حال';

  @override
  String mfaCodesIssuedAt(String date) {
    return 'أُنشئت في $date';
  }

  @override
  String mfaRecoveryCodeSemantics(int index) {
    return 'رمز الاسترداد $index';
  }

  @override
  String get mfaRecoveryLink => 'هل فقدت تطبيق المصادقة؟';

  @override
  String get mfaRecoveryTitle => 'استرداد حسابك';

  @override
  String get mfaRecoveryIntro =>
      'أدخل البريد الإلكتروني وكلمة المرور وأحد رموز الاسترداد غير المستخدمة لهذا الحساب. سيؤدي هذا إلى إيقاف التحقق بخطوتين كي تتمكن من إعداده من جديد.';

  @override
  String get mfaRecoveryCodeLabel => 'رمز الاسترداد';

  @override
  String get mfaRecoveryCodeHint => 'XXXX-XXXX-XXXX-XXXX';

  @override
  String get mfaRecoverySubmit => 'استرداد الحساب';

  @override
  String get mfaRecoveryInvalid =>
      'البريد الإلكتروني أو كلمة المرور أو رمز الاسترداد غير صحيح.';

  @override
  String get mfaRecoveryNoToken => 'تعذّر بدء الاسترداد. حاول مرة أخرى.';

  @override
  String get mfaFieldsRequired =>
      'أدخل البريد الإلكتروني وكلمة المرور ورمز الاسترداد.';

  @override
  String get onboardingWelcomeTitle => 'مرحبًا بك في تطبيق أسرة';

  @override
  String get onboardingWelcomeBody =>
      'أعدّ الحماية لطفلك في ثلاث خطوات قصيرة. يستغرق الأمر نحو خمس دقائق.';

  @override
  String get onboardingGetStarted => 'ابدأ';

  @override
  String get onboardingSignInTitle => 'سجّل الدخول أو أنشئ حسابًا';

  @override
  String get onboardingSignInBody =>
      'هذا الحساب يتحكم في حماية طفلك. سجّل الدخول، أو أنشئ حساب عائلتك أدناه.';

  @override
  String get onboardingWrongPassword =>
      'البريد الإلكتروني أو كلمة المرور غير صحيحة. تحقّق منهما وحاول مرة أخرى.';

  @override
  String get onboardingInvalidMfaCode =>
      'لم يُقبل رمز تطبيق المصادقة. تحقّق من الرمز وحاول مرة أخرى.';

  @override
  String get onboardingNoNetwork =>
      'تعذّر الاتصال بخدمة أسرة. تحقّق من اتصالك بالإنترنت ثم حاول مرة أخرى.';

  @override
  String get onboardingChildTitle => 'أضف طفلك';

  @override
  String get onboardingChildIntro =>
      'أدخل اسم طفلك وتاريخ ميلاده، ثم اختر الطريقة التي قدّمت بها موافقة الوالدين. لا يمكن إضافة الطفل قبل تسجيل الموافقة.';

  @override
  String get onboardingChildNameRequired => 'أدخل اسم طفلك.';

  @override
  String get onboardingAddChildContinue => 'إضافة الطفل والمتابعة';

  @override
  String get onboardingChildPrivacy =>
      'يُخزَّن اسم طفلك وتاريخ ميلاده على خوادم تطبيق أسرة. يُستخدم الاسم فقط للحماية والتقارير. ويُستخدم تاريخ الميلاد فقط لتطبيق قواعد العمر ولإنهاء الحماية عندما يبلغ طفلك سن الرشد.';

  @override
  String get onboardingExistingChildren =>
      'في حسابك أطفال مضافون من قبل. تابع لإقران جهاز.';

  @override
  String get onboardingConsentRequired =>
      'لا يمكن إضافة هذا الطفل قبل تسجيل موافقة الوالدين. تحقّق من بيانات الموافقة وحاول مرة أخرى.';

  @override
  String get onboardingOwnerOnly =>
      'مدير العائلة وحده يمكنه إضافة طفل. سجّل الدخول بحساب مدير العائلة أو اطلب منه إضافة هذا الطفل.';

  @override
  String get onboardingChildInvalid =>
      'تعذّرت إضافة هذا الطفل. تحقّق من الاسم وتاريخ الميلاد ثم حاول مرة أخرى.';

  @override
  String get onboardingChildFailed =>
      'تعذّرت إضافة طفلك. تحقّق من اتصالك وحاول مرة أخرى.';

  @override
  String get onboardingLeaveTitle => 'العودة إلى تسجيل الدخول؟';

  @override
  String get onboardingLeaveBody =>
      'سيتم تسجيل خروجك. يبقى ما أضفته حتى الآن محفوظًا في حسابك.';

  @override
  String get onboardingLeaveStay => 'البقاء';

  @override
  String get onboardingLeaveConfirm => 'تسجيل الخروج';

  @override
  String get onboardingPairTitle => 'إقران جهازه';

  @override
  String onboardingPairIntro(String childName) {
    return 'افتح تطبيق أسرة للأطفال على هاتف $childName واختر الإقران برمز.';
  }

  @override
  String get onboardingPairSteps =>
      'امسح رمز QR هذا، أو اكتب الأرقام الستة أدناه إذا تعذّر على الكاميرا مسحه. لا حاجة إلى إعطاء كلمة المرور لمن يحمل الهاتف.';

  @override
  String get onboardingPairConfirm => 'انتهى طفلي من الإقران';

  @override
  String get onboardingPairWaiting =>
      'لم يتم الإقران بعد. اطلب من طفلك إكمال الخطوة على هاتفه ثم اضغط مجددًا.';

  @override
  String get onboardingPairCheckFailed =>
      'تعذّر التحقق من الإقران بعد. تحقّق من اتصالك واضغط مجددًا.';

  @override
  String get onboardingPairLater => 'الإعداد لاحقًا';

  @override
  String get onboardingPairLaterNote =>
      'يمكنك الإقران من لوحة التحكم متى كان الهاتف جاهزًا. تبدأ الحماية بعد الإقران.';

  @override
  String pairingCodeSemantics(String code) {
    return 'رمز الإقران $code';
  }

  @override
  String get onboardingDoneStepTitle => 'الإعداد';

  @override
  String get onboardingDoneTitle => 'كل شيء جاهز';

  @override
  String get onboardingDoneBody =>
      'تمت إضافة طفلك وإقران جهازه. افتح لوحة التحكم لعرض حالته.';

  @override
  String get onboardingDonePendingTitle => 'بقيت خطوة واحدة';

  @override
  String get onboardingDonePendingBody =>
      'تمت إضافة طفلك، لكن هاتفه غير مقترن بعد. يمكنك إقرانه في أي وقت من لوحة التحكم.';

  @override
  String get onboardingGoToDashboard => 'الانتقال إلى لوحة التحكم';

  @override
  String p06ProgressTitle(String childName) {
    return 'إكمال إعداد جهاز $childName';
  }

  @override
  String p06ProgressCount(String confirmed, String total) {
    return 'المؤكَّد: $confirmed من $total';
  }

  @override
  String get p06ConfirmedOnPhone => 'مؤكَّد';

  @override
  String get p06WaitingForPhone => 'بانتظار التأكيد';

  @override
  String get p06ShowMeHow => 'عرض الخطوات';

  @override
  String p06GuideTitle(String childName) {
    return 'أكمِل هذه الخطوات على جهاز $childName';
  }

  @override
  String p06GuideBody(String childName) {
    return 'افتح تطبيق أسرة للأطفال على جهاز $childName واسمح بكل عنصر هناك. تتحدّث هذه الشاشة تلقائيًا عند تأكيد كل عنصر.';
  }

  @override
  String get p06BatteryWarning =>
      'قد يوقف هذا الهاتف تطبيق أسرة للأطفال لتوفير البطارية. اسمح للتطبيق بالعمل في الخلفية.';

  @override
  String p06AdminWarning(String childName) {
    return 'حساب $childName على هذا الكمبيوتر حساب مسؤول، لذا يمكنه إيقاف تطبيق أسرة للأطفال. استخدم حسابًا قياسيًا لحماية كاملة.';
  }

  @override
  String get p06NotYetIphone => 'غير متاح بعد على آيفون';

  @override
  String get onboardingFinishSetupTitle => 'أكمل الإعداد';

  @override
  String onboardingFinishSetupBody(String childName) {
    return 'أقرن هاتف $childName لتبدأ الحماية.';
  }

  @override
  String get onboardingPairNow => 'أقرن الآن';

  @override
  String get consentRecordSummary => 'الطريقة والتواريخ وسحب الموافقة';

  @override
  String consentStatusSubtitle(String childName) {
    return 'ما هو مسجّل حاليًا لدى خدمة أسرة بشأن $childName.';
  }

  @override
  String get consentStateActive => 'سارية';

  @override
  String get consentStateExpiring => 'تنتهي قريبًا';

  @override
  String get consentStateExpired => 'منتهية';

  @override
  String get consentStateRevoked => 'مسحوبة';

  @override
  String get consentStateMismatch => 'منطقة غير مطابقة';

  @override
  String get consentStateNone => 'لا يوجد سجل موافقة';

  @override
  String get consentStateActiveDetail =>
      'تسمح هذه الموافقة بالمراقبة وجمع البيانات.';

  @override
  String consentStateExpiringDetail(String date) {
    return 'ينتهي هذا السجل في $date. يتوقف جمع البيانات وتتوقف التنبيهات بعد ذلك التاريخ ما لم تُمنح الموافقة مجددًا.';
  }

  @override
  String consentStateExpiredDetail(String date) {
    return 'انتهى هذا السجل في $date. المراقبة وجمع البيانات متوقفان حتى تُمنح الموافقة مجددًا.';
  }

  @override
  String consentStateRevokedDetail(String date) {
    return 'سُحبت الموافقة في $date. المراقبة وجمع البيانات متوقفان حتى تُمنح الموافقة مجددًا.';
  }

  @override
  String consentStateMismatchDetail(String record, String family) {
    return 'الاختصاص القضائي للسجل ($record) لا يطابق منطقة عائلتك ($family)، لذلك لا يجيز هذا السجل المراقبة.';
  }

  @override
  String get consentStateNoneDetail =>
      'لا توجد موافقة والدين مسجّلة لهذا الطفل. المراقبة وجمع البيانات يتطلبان سجلًا ساريًا.';

  @override
  String get consentJurisdictionLabel => 'الاختصاص القضائي';

  @override
  String get consentGrantedLabel => 'تاريخ المنح';

  @override
  String get consentExpiryLabel => 'تاريخ الانتهاء';

  @override
  String get consentNoExpiry => 'بلا تاريخ انتهاء';

  @override
  String get consentThirdPartyLabel => 'المشاركة مع جهات خارجية';

  @override
  String get consentSharingOn => 'مفعّلة';

  @override
  String get consentSharingOff => 'غير مفعّلة';

  @override
  String get consentRevokedLabel => 'تاريخ السحب';

  @override
  String get consentNotRevoked => 'غير مسحوبة';

  @override
  String get consentCurrentRecord => 'السجل الحالي';

  @override
  String get consentHistorySection => 'سجلات سابقة';

  @override
  String consentHistoryGranted(String method, String date) {
    return '$method · مُنحت في $date';
  }

  @override
  String consentHistoryRevoked(String date) {
    return 'مسحوبة في $date';
  }

  @override
  String consentHistoryExpired(String date) {
    return 'منتهية في $date';
  }

  @override
  String get consentHistoryActive => 'سارية';

  @override
  String get consentLoadFailed =>
      'تعذّر تحميل سجل الموافقة. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String get consentGrantTitle => 'منح الموافقة مجددًا';

  @override
  String get consentGrantAction => 'منح الموافقة';

  @override
  String get consentGrantNote =>
      'تبقى المراقبة متوقفة إلى أن تُسجَّل موافقة جديدة. عند منح الموافقة مجددًا يُستأنف جمع البيانات على أجهزة هذا الطفل.';

  @override
  String consentGrantRegion(String region) {
    return 'تُسجَّل الموافقة بمنطقة عائلتك ($region). السجل الصادر من منطقة أخرى لا يجيز المراقبة.';
  }

  @override
  String get consentGrantDone =>
      'سُجِّلت الموافقة. تُستأنف المراقبة على أجهزة هذا الطفل.';

  @override
  String get consentGrantFailed =>
      'لم تُسجَّل الموافقة. تحقّق من اتصالك وحاول مرة أخرى.';

  @override
  String get consentGrantForbidden => 'مدير العائلة فقط يمكنه منح الموافقة.';

  @override
  String get consentGrantBusy => 'جارٍ الحفظ…';

  @override
  String get consentRenewTitle => 'تجديد الموافقة';

  @override
  String get consentRenewNote =>
      'تنتهي الموافقة قريبًا. التجديد الآن يُبقي المراقبة مستمرة دون انقطاع.';

  @override
  String get consentRegrantNotice => 'أكّد أنك وليّ أمر هذا الطفل.';

  @override
  String get consentWithdrawAction => 'سحب الموافقة';

  @override
  String get consentWithdrawOnlyOwner => 'مدير العائلة فقط يمكنه سحب الموافقة.';

  @override
  String get consentWithdrawUnavailable => 'لا يوجد سجل موافقة سارٍ لسحبه.';

  @override
  String get consentWithdrawNote =>
      'سحب الموافقة يوقف المراقبة، لكنه لا يحذف البيانات التي سبق جمعها.';

  @override
  String get consentRevokeTitle => 'سحب الموافقة؟';

  @override
  String consentRevokeWarning(String childName) {
    return 'سيؤدي هذا إلى إيقاف مراقبة $childName. يبقى الجهاز مقترنًا، ويمكن منح الموافقة مجددًا لاحقًا.';
  }

  @override
  String get consentRevokeStopsTitle => 'ما الذي يتوقف فورًا';

  @override
  String get consentRevokeStopsCollection =>
      'يتوقف جمع أي بيانات جديدة: الموقع، والنشاط في التطبيقات والويب، وفحص المحادثات.';

  @override
  String get consentRevokeStopsAlerts =>
      'تتوقف تنبيهات السلامة، بما فيها تنبيهات الاستغاثة ووقت الشاشة والمواقع المحظورة.';

  @override
  String get consentRevokeStopsRules =>
      'تتوقف المراقبة على كل الأجهزة. تبقى القواعد المحفوظة لكنها لا تُطبّق حتى تُمنح الموافقة مجددًا.';

  @override
  String get consentRevokeKeepsSafe =>
      'يبقى فتح قفل جهاز طفلك واستئناف استخدامه متاحين ما دامت الموافقة مسحوبة.';

  @override
  String get consentRevokeDataTitle => 'ماذا يحدث للبيانات التي سبق جمعها';

  @override
  String get consentRevokeDataRetained =>
      'لا تُحذف أي بيانات الآن ولا تُخفى هوية صاحبها. تبقى التقارير والتنبيهات وسجل المواقع التي سبق جمعها في حساب عائلتك حتى انتهاء المدد التالية.';

  @override
  String get consentRevokeDataRetention =>
      'بعد 30 يومًا، يُحذف سجل المواقع وأي موقع أُرسل مع استغاثة. وبعد 90 يومًا، يُحذف النشاط في التطبيقات ومواقع الويب، وعمليات البحث، ومقتطفات الرسائل. وبعد 12 شهرًا، تُحذف التنبيهات وإجمالي الاستخدام اليومي للتطبيقات. وإذا حذفت ملف طفلك أو حساب عائلتك، فستُحذف هذه البيانات قبل ذلك.';

  @override
  String get consentRevokeDataErase =>
      'حذف ملف طفلك إجراء منفصل عن سحب الموافقة، ويزيل بياناته من حساب عائلتك فورًا. وتنتهي صلاحية النسخ الاحتياطية المشفّرة بعد 14 يومًا.';

  @override
  String consentRevokeTypePrompt(String childName) {
    return 'اكتب $childName للتأكيد';
  }

  @override
  String get consentRevokeTypeHint => 'يجب أن يطابق الاسم.';

  @override
  String consentRevokeMismatch(String childName) {
    return 'هذا لا يطابق $childName.';
  }

  @override
  String get consentRevokeSubmit => 'سحب الموافقة الآن';

  @override
  String get consentRevokeCancel => 'الاحتفاظ بالموافقة';

  @override
  String get consentRevokeBusy => 'جارٍ السحب…';

  @override
  String get consentRevokeFailed =>
      'تعذّر سحب الموافقة. لم يتغيّر شيء. تحقّق من اتصالك وحاول مرة أخرى.';

  @override
  String get consentRevokeForbidden =>
      'مدير العائلة فقط يمكنه سحب الموافقة. لم يتغيّر شيء.';

  @override
  String get consentRevokeDone => 'تم سحب الموافقة. أُوقفت المراقبة.';

  @override
  String get consentRevokeNoActive =>
      'لم يكن هناك سجل موافقة سارٍ. لم يتغيّر شيء.';

  @override
  String consentRevokeDevices(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'أُضيفت إشارة الإيقاف لـ $count جهاز.',
      many: 'أُضيفت إشارة الإيقاف لـ $count جهازًا.',
      few: 'أُضيفت إشارة الإيقاف لـ $count أجهزة.',
      two: 'أُضيفت إشارة الإيقاف لجهازين.',
      one: 'أُضيفت إشارة الإيقاف لجهاز واحد.',
      zero: 'لم يكن أي جهاز متصلًا.',
    );
    return '$_temp0';
  }

  @override
  String get consentChildNameMissing =>
      'تعذّر تحميل اسم طفلك. ارجع وحاول مرة أخرى.';

  @override
  String get refresh => 'تحديث';

  @override
  String get searchSafetyTitle => 'أمان البحث';

  @override
  String get searchSafetyLoadFailed =>
      'تعذّر تحميل نشاط البحث. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String get searchSafetyEmptyTitle =>
      'لم يتم رصد أي عمليات بحث تستدعي الإبلاغ عنها';

  @override
  String get searchSafetyEmptyBody =>
      'فرض البحث الآمن وفحص المحتوى مُفعّلان في كل المتصفحات والتطبيقات المدعومة.';

  @override
  String get searchSafetyVaultNotice =>
      'يخزّن تطبيق أسرة عمليات البحث مشفّرة، ويفحصها لرصد مؤشرات الخطر.';

  @override
  String searchSafetyFlaggedCount(int count) {
    return 'عمليات البحث المثيرة للقلق ($count)';
  }

  @override
  String get searchSafetyEngineFallback => 'بحث';

  @override
  String get searchSafetyEmptyQuery => '(عبارة فارغة)';

  @override
  String get searchSafetyViewVault => 'عرض التفاصيل';

  @override
  String searchSafetyVaultTitle(String query) {
    return 'بحث: «$query»';
  }

  @override
  String get digestPrefsTitle => 'تفضيلات الملخّص';

  @override
  String get digestPrefsLoadFailed =>
      'تعذّر تحميل إعدادات الملخّص. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String get digestPrefsDailyTitle => 'ملخّص يومي بالبريد الإلكتروني';

  @override
  String get digestPrefsDailyBody => 'ملخّص قصير كل مساء';

  @override
  String get digestPrefsWeeklyTitle => 'ملخّص أسبوعي بالبريد الإلكتروني';

  @override
  String get digestPrefsWeeklyBody => 'ملخّص أوسع مرة كل أسبوع';

  @override
  String get digestPrefsPushTitle => 'الإشعارات الفورية';

  @override
  String get digestPrefsPushBody => 'إرسال التنبيهات الحرجة كإشعارات فورية';

  @override
  String get digestPrefsEmailsLabel => 'عناوين البريد الإلكتروني';

  @override
  String get digestPrefsEmailsHelper => 'يُرسَل الملخّص إلى هذه العناوين.';

  @override
  String get digestPrefsAddEmail => 'إضافة عنوان بريد إلكتروني';

  @override
  String get digestPrefsConfirmationSent =>
      'أرسلنا رابط التأكيد. لن يصل الملخّص إلى هذا العنوان قبل تأكيده.';

  @override
  String get digestPrefsNotSent => 'لم يُرسَل. احفظ مرة أخرى للمحاولة.';

  @override
  String get digestPrefsConfirmationLimited =>
      'لم يُرسَل بعد: هناك تأكيدات كثيرة بانتظار الردّ. حاول مرة أخرى غدًا.';

  @override
  String get digestPrefsTimezoneTitle =>
      'المنطقة الزمنية للملخّص (ساعة الإرسال المحلية)';

  @override
  String get digestPrefsTimezoneLabel => 'المنطقة الزمنية';

  @override
  String get digestPrefsTimezoneLoading => 'جارٍ التحميل…';

  @override
  String get digestPrefsSendHour =>
      'يُرسَل الملخّص في الساعة الموضّحة أدناه بتوقيتك المحلي.';

  @override
  String get digestPrefsSavingSuffix => 'جارٍ الحفظ…';

  @override
  String get digestPrefsSaving => 'جارٍ الحفظ…';

  @override
  String get digestPrefsSave => 'حفظ التفضيلات';

  @override
  String get digestPrefsRendering => 'جارٍ التجهيز…';

  @override
  String get digestPrefsSendNow => 'إرسال ملخّص تجريبي الآن';

  @override
  String get digestPrefsSaved => 'تم حفظ تفضيلات الملخّص';

  @override
  String get digestPrefsSaveFailed =>
      'تعذّر حفظ إعدادات الملخّص. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String digestPrefsTimezoneSet(String zone) {
    return 'تم ضبط المنطقة الزمنية للملخّص على $zone';
  }

  @override
  String get digestPrefsTimezoneFailed =>
      'تعذّر تحديث المنطقة الزمنية. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String get digestPrefsTestTitle => 'ملخّص تجريبي';

  @override
  String get digestPrefsClose => 'إغلاق';

  @override
  String get digestPrefsSendFailed =>
      'تعذّر إرسال الملخّص التجريبي. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String get digestPrefsNoDigests => 'لم يُنشأ أي ملخّص';

  @override
  String get digestPrefsChildFallback => 'طفل';

  @override
  String get mfaResetTitle => 'إعادة تعيين التحقق بخطوتين';

  @override
  String get mfaResetIntro =>
      'استخدم هذا الخيار فقط إذا فقدت تطبيق المصادقة وكل رموز الاسترداد. ستحتاج إلى كلمة مرور حسابك، وإلى الوصول إلى البريد الإلكتروني لهذا الحساب، وإلى أحد الأمرين: رمز يُعرض على هاتف طفلك، أو موافقة مدير آخر للعائلة أو والد مشارك من تطبيقه. بعد ذلك تنتظر 72 ساعة قبل إعادة تعيين التحقق بخطوتين.';

  @override
  String get mfaResetSubmit => 'طلب إعادة التعيين';

  @override
  String get mfaResetFieldsRequired => 'أدخل بريدك الإلكتروني وكلمة المرور.';

  @override
  String get mfaResetInvalidCredentials =>
      'البريد الإلكتروني أو كلمة المرور غير صحيحة.';

  @override
  String get mfaResetMfaNotEnabled =>
      'التحقق بخطوتين غير مفعّل على هذا الحساب، فلا يوجد ما يُعاد تعيينه. سجّل الدخول بكلمة المرور.';

  @override
  String get mfaResetNoWitness =>
      'لا يوجد لهذا الحساب شاهد من العائلة: لا جهاز طفل مقترن ولا مدير آخر للعائلة أو والد مشارك. من دون ذلك تتعذّر إعادة تعيين التحقق بخطوتين. وإذا لم يعد هاتف الطفل مقترنًا، يمكنك إنشاء حساب جديد ببريد إلكتروني آخر.';

  @override
  String get mfaResetAlreadyPending =>
      'هناك طلب إعادة تعيين لهذا الحساب داخل فترة انتظاره (72 ساعة) ولا يمكن استبداله. أكمل ذلك الطلب، أو ألغِه عبر الرابط في رسالة البريد الإلكتروني الخاصة به.';

  @override
  String get mfaResetLimitReached =>
      'يمكنك طلب إعادة التعيين ثلاث مرات كحد أقصى خلال 30 يومًا. وقد استنفد هذا الحساب محاولاته حاليًا.';

  @override
  String get mfaResetLinkExpired =>
      'انتهت صلاحية هذا الرابط أو استُخدم من قبل.';

  @override
  String get mfaResetEntry => 'لم يتبقَّ لديك رمز استرداد؟ اطلب إعادة تعيين';

  @override
  String get mfaResetSettingsEntry => 'فقدت تطبيق المصادقة ورموز الاسترداد؟';

  @override
  String get mfaResetSetupNote =>
      'إذا فقدت وسيلة تسجيل الدخول وكل هذه الرموز، فلن تتمكن من الدخول مرة أخرى إلا بمساعدة عائلتك: رمز على هاتف طفل مقترن، أو موافقة مدير آخر للعائلة أو والد مشارك.';

  @override
  String get mfaResetWaitingTitle => 'إعادة التعيين قيد الانتظار';

  @override
  String get mfaResetStageMailboxTitle => 'تحقّق من بريدك الإلكتروني';

  @override
  String get mfaResetStageMailboxBody =>
      'افتح رابط إعادة التعيين المرسل إلى البريد الإلكتروني لهذا الحساب خلال 30 دقيقة. فتح الرابط يُظهر رمزًا من 8 أرقام على هاتف طفلك. وإذا كان والد آخر هو من سيوافق بدلًا من ذلك، فعليه الموافقة من تطبيقه.';

  @override
  String mfaResetMailboxExpires(String time) {
    return 'الرابط صالح حتى $time.';
  }

  @override
  String mfaResetMailboxLinkGrace(String time) {
    return 'انتهت صلاحية الرابط في $time. إذا فتحته قبل ذلك، فأدخل الرمز الآن: فهو صالح لمدة 10 دقائق من لحظة فتح الرابط.';
  }

  @override
  String get mfaResetCancelHint =>
      'لإيقاف هذا الطلب، افتح رابط الإلغاء في أي رسالة بريد إلكتروني وصلتك بشأنه. كما أن تسجيل دخولك بتطبيق المصادقة يلغيه.';

  @override
  String get mfaResetStageWitnessTitle => 'أدخل الرمز من هاتف طفلك';

  @override
  String get mfaResetStageWitnessBody =>
      'الرمز مكوّن من 8 أرقام وصلاحيته 10 دقائق.';

  @override
  String mfaResetCodeExpires(String time) {
    return 'الرمز صالح حتى $time.';
  }

  @override
  String mfaResetAwaitingCoParent(String time) {
    return 'بانتظار موافقة وليّ أمر آخر في عائلتك قبل $time.';
  }

  @override
  String get mfaResetHaveCode => 'لديّ الرمز';

  @override
  String get mfaResetEnterCode => 'أدخل الرمز';

  @override
  String get mfaResetStageWindowTitle => 'بدأت فترة الانتظار (72 ساعة)';

  @override
  String get mfaResetStageWindowBody =>
      'سيُعاد تعيين التحقق بخطوتين عند انتهاء الانتظار، ما لم يُلغَ الطلب قبل ذلك.';

  @override
  String mfaResetWindowEndsAt(String time) {
    return 'ينتهي الانتظار في $time.';
  }

  @override
  String get mfaResetWindowDue =>
      'انتهى الانتظار. يمكنك إكمال إعادة التعيين الآن.';

  @override
  String get mfaResetDeadlinePassed =>
      'انتهت صلاحية هذا الرابط أو الرمز. الطلب الجديد يستبدل هذا الطلب.';

  @override
  String get mfaResetFinish => 'إكمال إعادة التعيين';

  @override
  String get mfaResetCancelKeep => 'متابعة الانتظار';

  @override
  String get mfaResetRequestNotFound => 'هذا الطلب لم يعد موجودًا.';

  @override
  String get mfaResetRequestNotOpen =>
      'هذا الطلب لم يعد مفتوحًا. ابدأ من جديد.';

  @override
  String get mfaResetRequestExpired => 'انتهت صلاحية هذا الطلب. ابدأ من جديد.';

  @override
  String get mfaResetRequestCompleted => 'تم إكمال هذا الطلب بالفعل.';

  @override
  String get mfaResetRequestCancelled => 'تم إلغاء هذا الطلب.';

  @override
  String get mfaResetWitnessRequired => 'لم تُستكمل خطوة الشاهد بعد.';

  @override
  String get mfaResetWindowOpen => 'لم ينتهِ الانتظار بعد. لم يتغيّر شيء.';

  @override
  String get mfaResetWitnessDispatchFailed =>
      'تعذّر إرسال الرمز إلى هاتف طفلك. اطلب إعادة تعيين مرة أخرى بعد قليل.';

  @override
  String get mfaResetUnavailable =>
      'خدمة إعادة التعيين غير متاحة الآن. حاول بعد قليل.';

  @override
  String get mfaResetFinishTitle => 'إكمال إعادة التعيين';

  @override
  String get mfaResetFinishBody =>
      'أدخل البريد الإلكتروني لهذا الحساب وكلمة مروره. سيُمسح التحقق بخطوتين الحالي، ثم تُعِدّ تطبيق مصادقة جديدًا.';

  @override
  String get mfaResetFinishSubmit => 'إعادة تعيين التحقق بخطوتين';

  @override
  String get mfaResetWitnessTitle => 'أدخل رمز إعادة التعيين';

  @override
  String get mfaResetWitnessIntro =>
      'اكتب الرمز المكوّن من 8 أرقام المعروض على هاتف طفلك. صلاحيته 10 دقائق، وخمسة رموز خاطئة تُنهي هذا الطلب.';

  @override
  String get mfaResetWitnessLabel => 'رمز من 8 أرقام';

  @override
  String get mfaResetWitnessSubmit => 'التحقق من الرمز';

  @override
  String get mfaResetWitnessEnterCode => 'أدخل الرمز المكوّن من 8 أرقام.';

  @override
  String get mfaResetWitnessInvalid =>
      'لم يُقبل هذا الرمز أو انتهت صلاحيته. تحقّق من الرمز على هاتف طفلك وحاول مرة أخرى.';

  @override
  String mfaResetWitnessAttemptsLeft(int count) {
    return 'لم يُقبل هذا الرمز. المحاولات المتبقية: $count.';
  }

  @override
  String get mfaResetWitnessTooMany =>
      'رموز خاطئة كثيرة. انتهى هذا الطلب؛ ابدأ من جديد.';

  @override
  String get mfaResetApproveTitle => 'الموافقة على طلب إعادة تعيين';

  @override
  String get mfaResetApproveIntro =>
      'وصل طلب من وليّ أمر آخر في عائلتك لإعادة تعيين التحقق بخطوتين بعد فقدان تطبيق المصادقة ورموز الاسترداد. الموافقة تبدأ انتظارًا مدته 72 ساعة، وأي تسجيل دخول منه خلال الانتظار يلغي الطلب.';

  @override
  String get mfaResetApproveAction => 'موافقة';

  @override
  String get mfaResetDeclineAction => 'رفض';

  @override
  String get mfaResetDeclineTitle => 'رفض هذا الطلب؟';

  @override
  String get mfaResetDeclineBody =>
      'لن تتم إعادة التعيين ويبقى التحقق بخطوتين كما هو.';

  @override
  String get mfaResetDeclineConfirm => 'رفض الطلب';

  @override
  String get mfaResetApproved => 'تمت الموافقة. بدأت فترة الانتظار (72 ساعة).';

  @override
  String get mfaResetDeclined => 'تم الرفض وإلغاء الطلب.';

  @override
  String get mfaResetApproveRole =>
      'لا يمكن إلا لمدير العائلة أو والد مشارك الموافقة على طلب إعادة التعيين أو رفضه.';

  @override
  String get mfaResetApproveForbidden =>
      'لا يمكنك الموافقة على هذا الطلب أو رفضه.';

  @override
  String get mfaResetApproveNeedsId =>
      'افتح هذه الشاشة من الإشعار الخاص بالطلب.';

  @override
  String mfaResetApproveIntroNamed(String name, String role) {
    return 'وصل طلب من $name ($role) لإعادة تعيين التحقق بخطوتين بعد فقدان تطبيق المصادقة ورموز الاسترداد. الموافقة تبدأ انتظارًا مدته 72 ساعة، وأي تسجيل دخول من $name خلال الانتظار يلغي الطلب.';
  }

  @override
  String get mfaResetApproveAlready =>
      'اجتاز هذا الطلب خطوة الشاهد بالفعل. فترة الانتظار البالغة 72 ساعة جارية، ويمكنك رفضه لإلغائه.';

  @override
  String get mfaResetRoleOwner => 'مدير العائلة';

  @override
  String get mfaResetRoleCoParent => 'والد مشارك';

  @override
  String get mfaResetRoleGuardian => 'وليّ أمر';

  @override
  String get mfaResetRoleFamilyMember => 'فرد من العائلة';

  @override
  String get mfaResetPendingSectionTitle => 'طلبات إعادة تعيين بانتظارك';

  @override
  String mfaResetPendingBanner(String name, String role) {
    return 'وصل طلب من $name ($role) لإعادة تعيين التحقق بخطوتين.';
  }

  @override
  String get mfaResetPendingReview => 'مراجعة';

  @override
  String mfaResetPendingMore(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'و$count طلب آخر',
      many: 'و$count طلبًا آخر',
      few: 'و$count طلبات أخرى',
      two: 'وطلبان آخران',
      one: 'وطلب آخر',
    );
    return '$_temp0';
  }

  @override
  String mfaResetPendingAlreadyWaiting(String role) {
    return '$role — اكتملت خطوة الشاهد، وفترة الانتظار البالغة 72 ساعة جارية';
  }

  @override
  String get mfaResetResumeTitle => 'متابعة إعادة التعيين';

  @override
  String get mfaResetResumeBody =>
      'لا يزال هناك طلب إعادة تعيين محفوظ على هذا الهاتف. أدخل كلمة مرور حسابك لعرض حالته. تُستخدم كلمة المرور لهذا الفحص فقط ولا تُحفظ.';

  @override
  String get mfaResetResumePasswordRequired => 'أدخل كلمة المرور للمتابعة.';

  @override
  String get mfaResetResumeSubmit => 'متابعة';

  @override
  String get mfaResetResumeNone =>
      'لا يوجد طلب إعادة تعيين محفوظ على هذا الهاتف.';

  @override
  String get mfaResetStartNewRequest => 'بدء طلب جديد';

  @override
  String get mfaResetTerminalTitle => 'انتهى طلب إعادة التعيين هذا';

  @override
  String get mfaResetTerminalSigninCancelled =>
      'تسجيل الدخول الناجح يلغي طلب إعادة التعيين، لذلك لم يتغيّر شيء. إذا كنت لا تزال بحاجة إلى إعادة تعيين التحقق بخطوتين، فابدأ طلبًا جديدًا.';

  @override
  String get mfaResetTerminalCancelled =>
      'تم إلغاء هذا الطلب، لذلك لم يتغيّر شيء. إذا كنت لا تزال بحاجة إلى إعادة تعيين التحقق بخطوتين، فابدأ طلبًا جديدًا.';

  @override
  String get mfaResetTerminalExpired =>
      'انتهت صلاحية هذا الطلب قبل اكتماله، لذلك لم يتغيّر شيء. ابدأ طلبًا جديدًا عندما تكون مستعدًا.';

  @override
  String get mfaResetTerminalTooManyAttempts =>
      'خمسة رموز خاطئة أنهت هذا الطلب، لذلك لم يتغيّر شيء. تأكّد أن هاتف طفلك الذي يعرض الرمز بين يديك، ثم ابدأ طلبًا جديدًا.';

  @override
  String get mfaResetTerminalCompleted =>
      'اكتملت إعادة التعيين هذه. سجّل الدخول بتطبيق المصادقة الجديد؛ وإذا لم تُعِدّه بعد، فأعدّه أولًا.';

  @override
  String get mfaResetTerminalNotFound =>
      'هذا الطلب لم يعد موجودًا، لذلك لم يتغيّر شيء. ابدأ من جديد.';

  @override
  String get mfaResetTerminalUnknown =>
      'لا يمكن متابعة هذا الطلب، ولم يتغيّر شيء. ابدأ طلبًا جديدًا.';

  @override
  String get mfaResetStageWitnessTitleResumed => 'بانتظار خطوة الشاهد';

  @override
  String get mfaResetStageWitnessBodyResumed =>
      'إذا ظهر رمز من 8 أرقام على هاتف طفلك، فأدخله أدناه. وإذا كان مدير آخر للعائلة أو والد مشارك هو من يوافق بدلًا من ذلك، فعليه الموافقة من تطبيقه؛ ويتابع هذا الطلب عندما يحدث ذلك.';

  @override
  String get digestPrefsSendHourLabel => 'ساعة الإرسال';

  @override
  String get alertTitleSos => 'تم الضغط على زر الاستغاثة';

  @override
  String get alertTitleBlockedSite => 'موقع محظور';

  @override
  String get alertTitleSuggestiveSite => 'تمت زيارة موقع قد لا يناسب عمر طفلك';

  @override
  String alertBodySuggestiveSite(String childName, String site) {
    return 'فُتح الموقع $site على جهاز $childName.';
  }

  @override
  String get alertActionBlockSite => 'حظر هذا الموقع';

  @override
  String alertActionBlockSiteDone(String childName) {
    return 'تم حظر الموقع على $childName';
  }

  @override
  String get alertActionBlockSiteFailed =>
      'تعذّر حظر هذا الموقع. حاول مرة أخرى.';

  @override
  String get blockedSiteNamesNotCollected =>
      'لا تُجمع أسماء المواقع حاليًا، لذا يظهر الحظر فقط.';

  @override
  String get blockedSiteNameDeleted =>
      'يُحذف اسم الموقع الإلكتروني بعد 90 يومًا.';

  @override
  String get blockedSiteNameWithheld =>
      'يمكن لمدير العائلة منحك حق الوصول إلى أسماء المواقع الإلكترونية.';

  @override
  String alertBodySuggestiveSiteNoName(String childName) {
    return 'فُتح على جهاز $childName موقع إلكتروني قد لا يناسب عمر طفلك.';
  }

  @override
  String get alertTitleDailyLimit => 'تم بلوغ الحد اليومي';

  @override
  String get alertTitleAppBlocked => 'تم حظر تطبيق';

  @override
  String get alertTitleTimeRequest => 'طلب وقت إضافي';

  @override
  String get alertTitleGeofence => 'تنبيه دخول أو مغادرة مكان';

  @override
  String get alertTitleAiConcern => 'محتوى مثير للقلق';

  @override
  String get alertTitleCyberbullying => 'تنمّر إلكتروني محتمل';

  @override
  String get alertTitleSelfHarm => 'مؤشرات محتملة لإيذاء النفس';

  @override
  String get alertTitleGrooming => 'استدراج محتمل من شخص بالغ';

  @override
  String get alertTitleTamper => 'محاولة تعطيل الحماية';

  @override
  String get alertTitleBlockBypass => 'أحد التطبيقات تجاوز الحظر';

  @override
  String get alertCallBypassNote =>
      'تم حظر تطبيق المكالمات، لكن المكالمة استمرت خلف شاشة الحظر. لا يستطيع تطبيق أسرة للأطفال إنهاء مكالمة تطبيق آخر، لذا تبقى الشاشة محظورة حتى تنتهي المكالمة.';

  @override
  String get alertTitleDataCleared =>
      'مُسحت بيانات تطبيق أسرة للأطفال على أحد الهواتف';

  @override
  String get alertTitleAppUninstalled => 'أُزيل تطبيق أسرة';

  @override
  String get alertTitleLockScreenMissing => 'شاشة القفل لا تظهر';

  @override
  String get alertTitleProtectionRemovedForUninstall =>
      'أُوقفت حماية تطبيق أسرة';

  @override
  String get alertTitleVpnDetected => 'تم اكتشاف شبكة VPN';

  @override
  String get alertTitleInstallRequest => 'تم تثبيت تطبيق جديد';

  @override
  String get alertTitleAppFirstUsed => 'استُخدم تطبيق جديد لأول مرة';

  @override
  String get alertTitleUnknownContact => 'تواصل من جهة غير معروفة';

  @override
  String get alertTitleGeneric => 'تنبيه';

  @override
  String get alertPushTitleGeneric => 'تنبيه من تطبيق أسرة';

  @override
  String get alertPushBodyGeneric =>
      'افتح تطبيق أسرة لمشاهدة التفاصيل\nحماية لعائلتك بكل الأوقات';

  @override
  String alertSosWhereMinutes(int n, String coords) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: 'آخر موقع: $coords، قبل $n دقيقة',
      many: 'آخر موقع: $coords، قبل $n دقيقة',
      few: 'آخر موقع: $coords، قبل $n دقائق',
      two: 'آخر موقع: $coords، قبل دقيقتين',
      one: 'آخر موقع: $coords، قبل دقيقة',
    );
    return '$_temp0';
  }

  @override
  String alertSosWhereHours(int n, String coords) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: 'آخر موقع: $coords، قبل أكثر من $n ساعة',
      many: 'آخر موقع: $coords، قبل أكثر من $n ساعة',
      few: 'آخر موقع: $coords، قبل أكثر من $n ساعات',
      two: 'آخر موقع: $coords، قبل أكثر من ساعتين',
      one: 'آخر موقع: $coords، قبل أكثر من ساعة',
    );
    return '$_temp0';
  }

  @override
  String alertSosBannerToday(String time) {
    return 'الساعة $time.';
  }

  @override
  String alertSosBannerTodayLate(String time) {
    return 'الساعة $time. وصل متأخرًا.';
  }

  @override
  String alertSosBannerYesterday(String time) {
    return 'أمس الساعة $time.';
  }

  @override
  String alertSosBannerYesterdayLate(String time) {
    return 'أمس الساعة $time. وصل متأخرًا.';
  }

  @override
  String alertSosBannerDate(String date, String time) {
    return 'يوم $date الساعة $time.';
  }

  @override
  String alertSosBannerDateLate(String date, String time) {
    return 'يوم $date الساعة $time. وصل متأخرًا.';
  }

  @override
  String alertSosReceivedToday(String time) {
    return 'وصل الساعة $time.';
  }

  @override
  String alertSosReceivedYesterday(String time) {
    return 'وصل أمس الساعة $time.';
  }

  @override
  String alertSosReceivedDate(String date, String time) {
    return 'وصل يوم $date الساعة $time.';
  }

  @override
  String alertSosReceivedWhen(String when) {
    return 'وصل تنبيه الاستغاثة $when.';
  }

  @override
  String get alertSosLocationNoTime =>
      'وقت تحديد هذا الموقع غير معروف. اضغط لعرضه.';

  @override
  String alertSosWhereNoTime(String coords) {
    return 'آخر موقع: $coords. وقت تحديد هذا الموقع غير معروف.';
  }

  @override
  String alertSosPressedWhen(String when) {
    return 'تم الضغط على زر الاستغاثة $when.';
  }

  @override
  String alertSosPressedLate(String when) {
    return 'تم الضغط على زر الاستغاثة $when. وصل التنبيه متأخرًا.';
  }

  @override
  String alertSosLocationMinutes(int n) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: 'سُجّل آخر موقع قبل $n دقيقة. اضغط لعرضه.',
      many: 'سُجّل آخر موقع قبل $n دقيقة. اضغط لعرضه.',
      few: 'سُجّل آخر موقع قبل $n دقائق. اضغط لعرضه.',
      two: 'سُجّل آخر موقع قبل دقيقتين. اضغط لعرضه.',
      one: 'سُجّل آخر موقع قبل دقيقة. اضغط لعرضه.',
    );
    return '$_temp0';
  }

  @override
  String alertSosLocationHours(int n) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: 'سُجّل آخر موقع قبل أكثر من $n ساعة. اضغط لعرضه.',
      many: 'سُجّل آخر موقع قبل أكثر من $n ساعة. اضغط لعرضه.',
      few: 'سُجّل آخر موقع قبل أكثر من $n ساعات. اضغط لعرضه.',
      two: 'سُجّل آخر موقع قبل أكثر من ساعتين. اضغط لعرضه.',
      one: 'سُجّل آخر موقع قبل أكثر من ساعة. اضغط لعرضه.',
    );
    return '$_temp0';
  }

  @override
  String alertLocationAccuracy(int m) {
    return 'الدقة: نحو $m م';
  }

  @override
  String get alertCopyCoordinates => 'نسخ الإحداثيات';

  @override
  String get alertCoordinatesCopied => 'تم نسخ الإحداثيات';

  @override
  String get alertOpenInMaps => 'فتح في تطبيق الخرائط';

  @override
  String get alertShowOnMap => 'عرض على الخريطة';

  @override
  String get riskSelfHarm => 'إيذاء النفس';

  @override
  String get riskSubstanceUse => 'تعاطي المواد المخدّرة';

  @override
  String get riskSubstanceAbuse => 'إساءة استعمال المواد المخدّرة';

  @override
  String get riskAdultContent => 'محتوى للبالغين';

  @override
  String get riskSexualContent => 'محتوى جنسي';

  @override
  String get riskCyberbullying => 'تنمّر إلكتروني';

  @override
  String get riskGrooming => 'استدراج';

  @override
  String get riskViolence => 'عنف';

  @override
  String get riskHateSpeech => 'خطاب كراهية';

  @override
  String get riskAiConcern => 'محتوى مثير للقلق';

  @override
  String get riskLateNight => 'في وقت متأخر ليلًا';

  @override
  String get phoneSetupOtherSpaceClone =>
      'هذا الهاتف يحتوي على مساحة أخرى مؤمنة، ربما تتيح هذه المساحة تشغيل أكثر من نسخة من نفس التطبيق، وقد لا يتمكن هذا التطبيق من مراقبتها طالما لم يتم إلغاء هذه الخاصية من قسم الإعدادات الخاصة بالهاتف.';

  @override
  String get phoneSetupOtherSpaceWork => 'في هذا الهاتف ملف عمل.';

  @override
  String get phoneSetupOtherSpaceOther =>
      'في هذا الهاتف مساحة أخرى، وقد لا يصل تطبيق أسرة للأطفال إلى التطبيقات داخلها.';

  @override
  String get phoneSetupTitle => 'إعداد الهاتف';

  @override
  String get phoneSetupNeverReported => 'لم يرسل هذا الهاتف بيانات إعداده بعد.';

  @override
  String phoneSetupReported(Object age) {
    return 'آخر تحديث $age';
  }

  @override
  String phoneSetupStale(Object age) {
    return 'آخر تحديث $age — قد لا تكون بيانات الهاتف محدَّثة بعد.';
  }

  @override
  String get phoneSetupFixList => 'ما يجب إصلاحه على الهاتف';

  @override
  String get phoneSetupNothingMissing =>
      'كل الأذونات التي يحتاجها هذا الهاتف ممنوحة.';

  @override
  String phoneSetupOtherSpaces(Object count) {
    return 'مساحات أخرى على هذا الهاتف: $count';
  }

  @override
  String get phoneSetupFeatureLockScreen => 'شاشة القفل';

  @override
  String get phoneSetupFeaturePauseScreen => 'شاشة الإيقاف المؤقت';

  @override
  String get phoneSetupFeatureAppBlocking => 'حظر التطبيقات';

  @override
  String get phoneSetupFeatureScreenTime => 'وقت الشاشة';

  @override
  String get phoneSetupFeatureWebFilter => 'تصفية المواقع';

  @override
  String get phoneSetupFeaturePauseInternet => 'إيقاف الإنترنت';

  @override
  String get phoneSetupFeatureLocation => 'الموقع';

  @override
  String get phoneSetupFeatureUninstallGuard => 'الحماية من إلغاء التثبيت';

  @override
  String get phoneSetupFeatureNotificationScan => 'فحص الإشعارات';

  @override
  String get phoneSetupFeatureCallSmsLog => 'المكالمات والرسائل النصية';

  @override
  String get phoneSetupFeatureChildAccountAdmin => 'حساب قياسي';

  @override
  String get phoneSetupStateReady => 'جاهز';

  @override
  String get phoneSetupStateDegraded => 'محدود';

  @override
  String get phoneSetupStateUnavailable => 'غير متاح';

  @override
  String get phoneSetupStateNotSupported => 'غير موجود في هذا الإصدار';

  @override
  String get grantAccessibility => 'خدمة إمكانية الوصول (تسهيل الاستخدام)';

  @override
  String get grantUsageAccess => 'الوصول إلى بيانات الاستخدام';

  @override
  String get grantOverlay => 'العرض فوق التطبيقات الأخرى';

  @override
  String get grantDeviceAdmin => 'مسؤول الجهاز';

  @override
  String get grantWebFilter => 'تصفية المواقع';

  @override
  String get grantLocation => 'الموقع (طوال الوقت)';

  @override
  String get grantPrivateDns => 'إعداد DNS الخاص';

  @override
  String get grantBattery => 'البطارية: بدون قيود';

  @override
  String get grantUsbDebugging => 'إيقاف تصحيح أخطاء USB';

  @override
  String get grantInstallUpdates => 'السماح لتطبيق أسرة بتثبيت تحديثاته';

  @override
  String get phoneSetupUpdateStale =>
      'تعذّر على هذا الهاتف التحقّق من أحدث تحديث لتطبيق أسرة.';

  @override
  String get updateWindowsFirstTitle => 'حدّث ويندوز أولًا';

  @override
  String get updateWindowsFirstBody =>
      'لا يمكن تحديث تطبيق أسرة للأطفال على هذا الكمبيوتر إلا بعد تثبيت كل تحديثات ويندوز.';

  @override
  String get phoneSetupRulesNotActive =>
      'لم تُفعَّل أحدث قواعدك على هذا الآيفون بعد. افتح تطبيق أسرة للأطفال عليه وهو متصل بالإنترنت، وسيحاول مرة أخرى.';

  @override
  String get grantNotificationListener => 'الوصول إلى الإشعارات';

  @override
  String get grantNotifications => 'إشعارات تطبيق أسرة للأطفال';

  @override
  String phoneSetupOffSince(String time) {
    return 'متوقفة منذ $time';
  }

  @override
  String get grantFullScreenIntent => 'تنبيهات ملء الشاشة';

  @override
  String get grantMiuiPopup => 'النوافذ المنبثقة في الخلفية';

  @override
  String get grantFamilyControls => 'مدة استخدام الجهاز (Family Controls)';

  @override
  String get grantBackgroundRefresh => 'تحديث التطبيقات في الخلفية';

  @override
  String get appGroupsTitle => 'مجموعات التطبيقات على آيفون الطفل';

  @override
  String get appsTabAndroidHeading => 'تطبيقات أندرويد';

  @override
  String get appsTabIphoneHeading => 'تطبيقات آيفون';

  @override
  String get appGroupsEditorNote =>
      'تُدار تطبيقات آيفون من تبويب «التطبيقات». تنطبق القواعد في هذه الشاشة على تطبيقات أندرويد فقط.';

  @override
  String get appGroupsBlockOnlyAdds =>
      'إيقاف هذا المفتاح لا يرفع الحظر عن تطبيقات حُظرت من جهاز آيفون نفسه.';

  @override
  String appGroupsCounts(Object apps, Object categories, Object sites) {
    return 'التطبيقات: $apps · الفئات: $categories · المواقع: $sites';
  }

  @override
  String get appGroupsBlock => 'حظر';

  @override
  String get appGroupsSaveFailed => 'تعذّر حفظ التغيير. حاول مرة أخرى.';

  @override
  String get setupMonitoringTitle => 'أي التطبيقات تريد أن يراقبها تطبيق أسرة؟';

  @override
  String get setupMonitoringAppBarTitle => 'تطبيقات التواصل';

  @override
  String get setupMonitoringIntro =>
      'يفحص تطبيق أسرة الرسائل في هذه التطبيقات بحثًا عن علامات التنمّر أو الاستدراج أو إيذاء النفس، وينبّهك عند رصد ما يثير القلق. اختر التطبيقات التي تريد مراقبتها، ويمكنك تغيير اختيارك في أي وقت من «القواعد».';

  @override
  String get setupMonitoringConsent =>
      'يُحفظ المقتطف من الرسالة المثيرة للقلق لمدة 90 يومًا، ويُحفظ التنبيه لمدة 12 شهرًا. لا يُقرأ أي شيء من تطبيق لم تختره.';

  @override
  String get setupMonitoringContinue => 'متابعة';

  @override
  String get appRuleHiddenOnIphone =>
      'على هواتف آيفون، يُخفى هذا التطبيق بدلًا من عرض شاشة الحظر.';

  @override
  String get alertTitleRing => 'رنين الهاتف';

  @override
  String alertBodyRingChildDismissed(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          'أُغلق تنبيه الرنين على الهاتف $countString مرة. ما زال الهاتف يرنّ.',
      many:
          'أُغلق تنبيه الرنين على الهاتف $countString مرة. ما زال الهاتف يرنّ.',
      few:
          'أُغلق تنبيه الرنين على الهاتف $countString مرات. ما زال الهاتف يرنّ.',
      two: 'أُغلق تنبيه الرنين على الهاتف مرتين. ما زال الهاتف يرنّ.',
      one: 'أُغلق تنبيه الرنين على الهاتف. عاد الهاتف إلى الرنين.',
    );
    return '$_temp0';
  }

  @override
  String get alertBodyRingPinStopped =>
      'أُوقف الرنين على الهاتف برمز PIN للوالدين.';

  @override
  String get alertBodyRingParentStopped =>
      'أوقف أحد الوالدين الرنين من تطبيق الوالدين.';

  @override
  String get alertBodyRingTimedOut => 'انتهى الرنين تلقائيًا بعد 5 دقائق.';

  @override
  String get alertBodyRingAfterRestart =>
      'انتهى الرنين بعد إعادة تشغيل الهاتف.';

  @override
  String get commandRefusedRingUnsupportedOs =>
      'لا يمكن أن يرنّ هذا الآيفون حاليًا. يحتاج إلى iOS 26 أو أحدث.';

  @override
  String commandRefusedRingAlarmPermission(String device) {
    return 'لم يرنّ $device: الرنين غير مفعّل على ذلك الجهاز. اطلب من طفلك فتح تطبيق أسرة للأطفال وتفعيل الرنين من الإعدادات.';
  }

  @override
  String get webSiteNamesOnlyNote =>
      'أسماء المواقع والخدمات على الإنترنت التي وصل إليها هذا الهاتف، لا الصفحات التي فُتحت. تُحفظ لمدة 90 يومًا.';

  @override
  String webSiteVisits(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count زيارة',
      many: '$count زيارة',
      few: '$count زيارات',
      two: 'زيارتان',
      one: 'زيارة واحدة',
      zero: 'لا زيارات',
    );
    return '$_temp0';
  }

  @override
  String webSiteSeenRange(String first, String last) {
    return 'من $first إلى $last';
  }

  @override
  String webSitesSummary(int count) {
    return 'عدد المواقع: $count';
  }

  @override
  String get showPassword => 'إظهار كلمة المرور';

  @override
  String get hidePassword => 'إخفاء كلمة المرور';

  @override
  String get passwordMinHint => '12 حرفًا على الأقل.';

  @override
  String get familyNameHelper =>
      'سيظهر هذا الاسم لأولياء الأمور الآخرين الذين تدعوهم.';

  @override
  String get errorNoConnection =>
      'تعذّر الاتصال بخدمة أسرة. تحقّق من اتصالك بالإنترنت ثم حاول مرة أخرى.';

  @override
  String get errorCheckServerAddress =>
      'إذا كنت قد أدخلت عنوان خادم، فتحقّق منه أيضًا.';

  @override
  String get errorServerUnavailable =>
      'خدمة أسرة لا تستجيب الآن. حاول مرة أخرى بعد بضع دقائق.';

  @override
  String get errorSomethingWentWrong => 'حدث خطأ. حاول مرة أخرى.';

  @override
  String get authSignInFailed => 'حدث خطأ. حاول مرة أخرى.';

  @override
  String get authMfaReenrollRequired =>
      'أُعيد تعيين التحقق بخطوتين لحسابك، لكن لم يتم إعداد تطبيق المصادقة الجديد بعد. اضغط «هل فقدت تطبيق المصادقة؟» واطلب إعادة التعيين مرة أخرى.';

  @override
  String get familyInviteFailed =>
      'تعذّر إرسال الدعوة. تحقّق من عنوان البريد الإلكتروني ثم حاول مرة أخرى.';

  @override
  String get digestPrefsTimezonePickerTitle => 'اختيار المنطقة الزمنية';

  @override
  String get digestPrefsTimezoneSearchHint =>
      'ابحث باسم مدينة أو بفرق التوقيت، مثل: دبي أو GMT+4';

  @override
  String get digestPrefsTimezoneEmpty => 'لا توجد مناطق زمنية مطابقة';

  @override
  String get alertDeviceRestartedTitle => 'أُعيد تشغيل الجهاز';

  @override
  String get alertCategoryDeviceRestarted => 'إعادة تشغيل الجهاز';

  @override
  String alertAtTime(String time) {
    return 'الساعة $time';
  }

  @override
  String alertYesterdayAtTime(String time) {
    return 'أمس الساعة $time';
  }

  @override
  String alertOnDateAtTime(String date, String time) {
    return 'يوم $date الساعة $time';
  }

  @override
  String alertDetailSent(String when) {
    return 'أُرسل $when';
  }

  @override
  String alertDetailRecorded(String when) {
    return 'سجّله تطبيق أسرة $when';
  }

  @override
  String alertDeviceRestartedBodyMinutes(
      String device, String when, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes دقيقة',
      many: '$minutes دقيقة',
      few: '$minutes دقائق',
      two: 'دقيقتين',
      one: 'دقيقة',
      zero: 'أقل من دقيقة',
    );
    return 'أُعيد تشغيل $device $when، وعاد إلى العمل بعد $_temp0.';
  }

  @override
  String alertDeviceRestartedBodyHours(String device, String when, int hours) {
    String _temp0 = intl.Intl.pluralLogic(
      hours,
      locale: localeName,
      other: '$hours ساعة',
      many: '$hours ساعة',
      few: '$hours ساعات',
      two: 'ساعتين',
      one: 'ساعة',
    );
    return 'أُعيد تشغيل $device $when، وعاد إلى العمل بعد نحو $_temp0.';
  }

  @override
  String get alertTitleSocialConcern => 'تنبيه سلامة في التواصل';

  @override
  String get alertTitleGamingChat => 'تنبيه في محادثات الألعاب';

  @override
  String get alertCategorySocialConcern => 'السلامة في التواصل';

  @override
  String get alertCategoryGamingChat => 'محادثات الألعاب';

  @override
  String socialAlertFlaggedInApp(String app) {
    return 'رُصد في $app ما يستدعي المراجعة';
  }

  @override
  String get socialAlertOpenActivity => 'فتح نشاط التواصل';

  @override
  String get socialAlertPreviewNoPermissionTitle => 'المعاينة غير متاحة لحسابك';

  @override
  String get socialAlertPreviewNoPermissionBody =>
      'اطلب من مدير العائلة منحك صلاحية «وسائل التواصل الاجتماعي» لعرض المعاينة المشفّرة. ما زالت تفاصيل التنبيه وإرشادات الحديث مع طفلك متاحة هنا.';

  @override
  String get socialAlertPreviewExpiredTitle => 'لم تعد المعاينة متاحة';

  @override
  String get socialAlertPreviewExpiredBody =>
      'انتهت صلاحية المعاينة المشفّرة أو لم تُحفظ لهذا التنبيه. ما زالت تفاصيل التنبيه وإرشادات الحديث مع طفلك محفوظة هنا.';

  @override
  String get socialAlertUnavailableTitle => 'التنبيه غير متاح';

  @override
  String get socialAlertUnavailableBody =>
      'تعذّر العثور على هذا التنبيه. افتح «التنبيهات» لمراجعة النشاط الأخير.';

  @override
  String get socialAlertViewAll => 'كل التنبيهات';

  @override
  String get locationUpdatedJustNow => 'آخر تحديث: الآن';

  @override
  String locationUpdatedMinutes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'آخر تحديث قبل $count دقيقة',
      many: 'آخر تحديث قبل $count دقيقة',
      few: 'آخر تحديث قبل $count دقائق',
      two: 'آخر تحديث قبل دقيقتين',
      one: 'آخر تحديث قبل دقيقة',
    );
    return '$_temp0';
  }

  @override
  String locationUpdatedHours(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'آخر تحديث قبل $count ساعة',
      many: 'آخر تحديث قبل $count ساعة',
      few: 'آخر تحديث قبل $count ساعات',
      two: 'آخر تحديث قبل ساعتين',
      one: 'آخر تحديث قبل ساعة',
    );
    return '$_temp0';
  }

  @override
  String locationUpdatedDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'آخر تحديث قبل $count يوم',
      many: 'آخر تحديث قبل $count يومًا',
      few: 'آخر تحديث قبل $count أيام',
      two: 'آخر تحديث قبل يومين',
      one: 'آخر تحديث قبل يوم',
    );
    return '$_temp0';
  }

  @override
  String get locationUpdatedUnknown => 'وقت التحديث غير معروف';

  @override
  String get locationFindingAddress => 'جارٍ تحديد العنوان…';

  @override
  String get locationAddressUnavailable => 'العنوان غير متوفر';

  @override
  String locationMapSemantics(String name) {
    return 'خريطة تُظهر مكان $name';
  }

  @override
  String get locationRecentre => 'توسيط الخريطة على آخر موقع';

  @override
  String get undo => 'تراجع';

  @override
  String hoursShort(int hours) {
    String _temp0 = intl.Intl.pluralLogic(
      hours,
      locale: localeName,
      other: '$hours ساعة',
      many: '$hours ساعة',
      few: '$hours ساعات',
      two: 'ساعتان',
      one: 'ساعة واحدة',
    );
    return '$_temp0';
  }

  @override
  String get appStateAllowed => 'مسموح';

  @override
  String get appStateBlocked => 'محظور';

  @override
  String appStateLimit(String limit) {
    return 'الحد اليومي: $limit';
  }

  @override
  String appAllowedSnack(String app) {
    return 'تم السماح بـ$app';
  }

  @override
  String appLimitSnack(String app, String limit) {
    return 'الحد اليومي لـ$app: $limit';
  }

  @override
  String appsFilterAll(int count) {
    return 'الكل ($count)';
  }

  @override
  String appsFilterBlocked(int count) {
    return 'المحظورة ($count)';
  }

  @override
  String appsFilterLimited(int count) {
    return 'الحدود الزمنية ($count)';
  }

  @override
  String get appsNoMatch => 'لا توجد تطبيقات مطابقة';

  @override
  String get appsSentToPhone => 'أُرسلت إلى الهاتف';

  @override
  String get appsNotYetOnIphone => 'غير متاح بعد على آيفون';

  @override
  String iphoneAppDetailsTitle(String child) {
    return 'تبقى تفاصيل التطبيقات على آيفون $child';
  }

  @override
  String iphoneAppDetailsBody(String child) {
    return 'لا تشارك Apple قائمة التطبيقات ولا دقائق الاستخدام مع التطبيقات الأخرى. ولكن يمكنك حظر التطبيقات وتحديد الحدود من آيفون $child.';
  }

  @override
  String get iphoneAppDetailsHowItWorks => 'كيف يعمل ذلك';

  @override
  String screenTimeShownOnIphone(String child) {
    return 'وقت الشاشة: يُعرض على آيفون $child';
  }

  @override
  String get iphoneHowItWorksTitle => 'كيف يعمل التحكم بالتطبيقات على آيفون';

  @override
  String iphoneHowItWorksStep1(String child) {
    return 'افتح تطبيق أسرة للأطفال على آيفون $child وأضف التطبيقات التي تريد إدارتها إلى مجموعات.';
  }

  @override
  String get iphoneHowItWorksStep2 =>
      'تظهر كل مجموعة تطبيقات هنا، لتتمكن من حظرها أو السماح بها في أي وقت.';

  @override
  String iphoneHowItWorksStep3(String child) {
    return 'لمعرفة دقائق استخدام كل تطبيق، افتح «الإعدادات» ثم «مدة استخدام الجهاز» على آيفون $child.';
  }

  @override
  String get appAboutThisApp => 'عن هذا التطبيق';

  @override
  String appBlockedNamedSnack(String app) {
    return 'تم حظر $app';
  }

  @override
  String get socialCheckMessagesIn => 'فحص الرسائل في هذه التطبيقات';

  @override
  String socialNotOnChildPhone(String child, int count) {
    return 'غير مثبّتة على هاتف $child ($count)';
  }

  @override
  String get socialChecking => 'الفحص مفعّل';

  @override
  String get socialOff => 'الفحص متوقف';

  @override
  String get socialCommentsAndChats => 'التعليقات والمحادثات';

  @override
  String socialSearchedRow(String query) {
    return 'بحث عن: «$query»';
  }

  @override
  String get socialNewAppsBanner =>
      'يمكنك الآن أيضًا اختيار YouTube وTelegram وReddit وMessenger.';

  @override
  String get socialPrivacyLine =>
      'لا ينبّهك تطبيق أسرة للأطفال إلا إلى الرسائل التي تستدعي المراجعة، ولا يعرض لك كل المحادثات أبدًا.';

  @override
  String get socialInAppSearchTitle => 'البحث في التطبيقات الأخرى';

  @override
  String get socialInAppSearchDesc =>
      'فحص عمليات البحث في تطبيقات مثل الألعاب والفيديو والتسوّق. لا تُفحص أبدًا تطبيقات الخرائط أو البنوك أو الصحة أو خدمات المساعدة.';

  @override
  String get selectAll => 'تحديد الكل';

  @override
  String socialAlertCountTitle(int count, String app) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count رسالة تستدعي المراجعة في $app',
      many: '$count رسالة تستدعي المراجعة في $app',
      few: '$count رسائل تستدعي المراجعة في $app',
      two: 'رسالتان تستدعيان المراجعة في $app',
      one: 'رسالة واحدة تستدعي المراجعة في $app',
      zero: 'لا رسائل تستدعي المراجعة في $app',
    );
    return '$_temp0';
  }

  @override
  String socialAlertFromContactOnly(String contact) {
    return 'من $contact';
  }

  @override
  String socialAlertLatestAt(String time) {
    return 'آخر رسالة $time';
  }

  @override
  String get socialAlertUnknownContact => 'جهة اتصال غير معروفة';

  @override
  String socialAlertMorePush(int count, String child, String app) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count رسالة أخرى تستدعي المراجعة لدى $child في $app',
      many: '$count رسالة أخرى تستدعي المراجعة لدى $child في $app',
      few: '$count رسائل أخرى تستدعي المراجعة لدى $child في $app',
      two: 'رسالتان أخريان تستدعيان المراجعة لدى $child في $app',
      one: 'رسالة أخرى تستدعي المراجعة لدى $child في $app',
      zero: 'لا رسائل أخرى تستدعي المراجعة لدى $child في $app',
    );
    return '$_temp0';
  }

  @override
  String socialAlertNewSince(int count) {
    return '+$count جديدة';
  }

  @override
  String phoneSetupStepsLeftThisPhone(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'تبقى $count خطوة',
      many: 'تبقى $count خطوة',
      few: 'تبقى $count خطوات',
      two: 'تبقى خطوتان',
      one: 'تبقى خطوة واحدة',
    );
    return 'إعداد هذا الهاتف: $_temp0';
  }

  @override
  String get phoneSetupProtected => 'هذا الهاتف محمي.';

  @override
  String phoneSetupStepsLeft(String childName, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'تبقى $count خطوة',
      many: 'تبقى $count خطوة',
      few: 'تبقى $count خطوات',
      two: 'تبقى خطوتان',
      one: 'تبقى خطوة واحدة',
    );
    return 'إعداد هاتف $childName: $_temp0';
  }

  @override
  String get alertTitleSetupComplete => 'الهاتف محمي';

  @override
  String get alertTitleSetupIncomplete => 'إعداد الهاتف يحتاج إلى متابعة';

  @override
  String alertBodySetupCompleted(String childName) {
    return 'هاتف $childName محمي.';
  }

  @override
  String alertBodySetupIncomplete(String childName, int count, String steps) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count خطوة',
      many: '$count خطوة',
      few: '$count خطوات',
      two: 'خطوتان',
      one: 'خطوة واحدة',
    );
    return 'مرّت 30 دقيقة، وتبقى $_temp0 في إعداد هاتف $childName$steps';
  }

  @override
  String alertBodySetupIncompleteGeneric(String childName) {
    return 'مرّت 30 دقيقة، وإعداد هاتف $childName ما زال غير مكتمل.';
  }

  @override
  String alertBodyDataCleared(String model) {
    return 'أُعيد تثبيت تطبيق أسرة للأطفال على $model، وكانت الحماية متوقفة إلى أن أُعيد الإقران.';
  }

  @override
  String alertBodyAppUninstalled(String childName, String model) {
    return 'أُزيل تطبيق أسرة من جهاز $model الخاص بـ $childName.';
  }

  @override
  String alertBodyLockScreenMissing(String model) {
    return 'يتعذّر على تطبيق أسرة الآن إظهار شاشة القفل على $model، وهو يواصل المحاولة. وقد يكون السبب أيضًا خطأ تقنيًا. يُرجى التحقّق من الكمبيوتر بنفسك.';
  }

  @override
  String get alertBodyProtectionRemovedForUninstall =>
      'استُخدم رمز PIN للوالدين لإيقاف حماية تطبيق أسرة على جهاز طفلك، ويمكن الآن إلغاء تثبيت التطبيق. إن لم يكن ذلك منك أو من وليّ أمر آخر، فتحقّق من الجهاز.';

  @override
  String accessRequestTitle(String child, String app) {
    return 'طلب من $child لاستخدام $app';
  }

  @override
  String accessRequestBlockedTitle(String app, String child) {
    return 'حُظر $app على هاتف $child';
  }

  @override
  String accessRequestBody(String child) {
    return 'وصل طلب السماح من شاشة الحظر على هاتف $child.';
  }

  @override
  String accessRequestBlockedBody(String child) {
    return 'جرت محاولة لفتحه على هاتف $child. لا حاجة إلى أي إجراء منك.';
  }

  @override
  String get accessRequestAllow => 'السماح';

  @override
  String get accessRequestAllowing => 'جارٍ الحفظ…';

  @override
  String get accessRequestKeepBlocked => 'إبقاء الحظر';

  @override
  String accessRequestDisclosure(String app) {
    return 'سيُسمح باستخدام $app من الآن. وتبقى قواعد وقت النوم والساعات المدرسية والإيقاف المؤقت سارية.';
  }

  @override
  String accessRequestAllowFailed(String app) {
    return 'تعذّر السماح باستخدام $app. تحقّق من اتصالك وحاول مرة أخرى.';
  }

  @override
  String accessRequestReadOnly(String owner) {
    return 'لا يستطيع الرد على هذا الطلب إلا $owner، من تطبيق أسرة.';
  }

  @override
  String accessRequestAllowedBy(String actor, String app, String timeSuffix) {
    return 'سُمح باستخدام $app بقرار من $actor$timeSuffix';
  }

  @override
  String accessRequestKeptBlockedBy(
      String actor, String app, String timeSuffix) {
    return 'بقي $app محظورًا بقرار من $actor$timeSuffix';
  }

  @override
  String accessRequestAllowedByYou(String app, String timeSuffix) {
    return 'سُمح باستخدام $app بقرارك$timeSuffix';
  }

  @override
  String accessRequestKeptBlockedByYou(String app, String timeSuffix) {
    return 'بقي $app محظورًا بقرارك$timeSuffix';
  }

  @override
  String get accessRequestHandled => 'تم التعامل مع هذا الطلب';

  @override
  String accessRequestAllowedSnack(String app) {
    return 'سُمح باستخدام $app';
  }

  @override
  String accessRequestKeptBlockedSnack(String app) {
    return 'بقي $app محظورًا';
  }

  @override
  String accessRequestAllowLabel(String app) {
    return 'السماح باستخدام $app';
  }

  @override
  String accessRequestKeepBlockedLabel(String app) {
    return 'إبقاء $app محظورًا';
  }

  @override
  String get alertsOffBannerBody => 'التنبيهات متوقفة، فلن يصلك أي تنبيه عاجل.';

  @override
  String get alertsOffTurnOnAction => 'تفعيل التنبيهات';

  @override
  String pairP05Title(String child) {
    return 'ربط هاتف $child';
  }

  @override
  String get pairP05TitleGeneric => 'ربط هاتف الطفل';

  @override
  String pairP05Subtitle(String child) {
    return 'ثبّت تطبيق أسرة للأطفال على هاتف $child ثم امسح هذا الرمز.';
  }

  @override
  String get pairP05SubtitleGeneric =>
      'ثبّت تطبيق أسرة للأطفال على هاتف الطفل ثم امسح هذا الرمز.';

  @override
  String get pairP05OrTypeCode => 'أو أدخل هذا الرمز';

  @override
  String pairP05ValidFor(String time) {
    return 'صالح لمدة $time';
  }

  @override
  String get pairP05CodeExpired => 'انتهت صلاحية الرمز';

  @override
  String get pairP05NewCode => 'رمز جديد';

  @override
  String pairP05WaitingFor(String child) {
    return 'بانتظار هاتف $child…';
  }

  @override
  String get pairP05WaitingGeneric => 'بانتظار هاتف الطفل…';

  @override
  String get pairP05Connected => 'تم ربط الهاتف.';

  @override
  String get pairP05SendInstallLink => 'إرسال رابط التثبيت';

  @override
  String get pairP05InstallLinkCopied => 'تم نسخ رابط التثبيت للمشاركة.';

  @override
  String get pairP05InstallShareText =>
      'افتح هذا الرابط على جهاز الطفل لتثبيت تطبيق أسرة للأطفال.';

  @override
  String get pairP05SkipForNow => 'التخطي حاليًا';

  @override
  String timeRequestTitle(String child, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes دقيقة إضافية',
      many: '$minutes دقيقة إضافية',
      few: '$minutes دقائق إضافية',
      two: 'دقيقتان إضافيتان',
      one: 'دقيقة إضافية واحدة',
    );
    return 'طلب من $child: $_temp0 اليوم';
  }

  @override
  String timeRequestTitleOnDate(String child, int minutes, String date) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes دقيقة إضافية',
      many: '$minutes دقيقة إضافية',
      few: '$minutes دقائق إضافية',
      two: 'دقيقتان إضافيتان',
      one: 'دقيقة إضافية واحدة',
    );
    return 'طلب من $child: $_temp0 في $date';
  }

  @override
  String extraScreenTimeForDate(String date) {
    return 'وقت شاشة إضافي ليوم $date';
  }

  @override
  String get extraScreenTimeExpired => 'طلب وقت شاشة إضافي من يوم سابق';

  @override
  String timeRequestExpiredOnDate(String date) {
    return 'منتهي الصلاحية — كان هذا الطلب ليوم $date';
  }

  @override
  String get timeRequestExpired => 'انتهت صلاحية هذا الطلب';

  @override
  String timeRequestGrant(String minutes) {
    return '+$minutes دقيقة';
  }

  @override
  String get timeRequestDecline => 'ليس اليوم';

  @override
  String timeRequestGrantedBy(String actor, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes دقيقة',
      many: '$minutes دقيقة',
      few: '$minutes دقائق',
      two: 'دقيقتان',
      one: 'دقيقة واحدة',
    );
    return 'سبق منح وقت إضافي اليوم بقرار من $actor: $_temp0';
  }

  @override
  String timeRequestGrantedByYou(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes دقيقة',
      many: '$minutes دقيقة',
      few: '$minutes دقائق',
      two: 'دقيقتان',
      one: 'دقيقة واحدة',
    );
    return 'سبق منح وقت إضافي اليوم بقرارك: $_temp0';
  }

  @override
  String timeRequestGrantedEarlierBy(String actor, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes دقيقة',
      many: '$minutes دقيقة',
      few: '$minutes دقائق',
      two: 'دقيقتان',
      one: 'دقيقة واحدة',
    );
    return 'تم منح وقت إضافي بقرار من $actor: $_temp0';
  }

  @override
  String timeRequestGrantedEarlierByYou(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes دقيقة',
      many: '$minutes دقيقة',
      few: '$minutes دقائق',
      two: 'دقيقتان',
      one: 'دقيقة واحدة',
    );
    return 'تم منح وقت إضافي بقرارك: $_temp0';
  }

  @override
  String timeRequestDeclinedBy(String actor) {
    return 'سبق رفض هذا الطلب بقرار من $actor';
  }

  @override
  String get timeRequestDeclinedByYou => 'سبق رفض هذا الطلب بقرارك';

  @override
  String timeRequestDecidedAt(String time) {
    return 'وقت القرار: $time';
  }

  @override
  String homeTimeRequestGrantedSnack(String child, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes دقيقة إضافية',
      many: '$minutes دقيقة إضافية',
      few: '$minutes دقائق إضافية',
      two: 'دقيقتين إضافيتين',
      one: 'دقيقة إضافية واحدة',
    );
    return 'تم منح $child $_temp0';
  }

  @override
  String homeTimeRequestDeclinedSnack(String child) {
    return 'تم رفض طلب $child';
  }

  @override
  String get alertExcerptLimit => 'ترى مقتطفًا قصيرًا، وليس المحادثة كاملة.';

  @override
  String get p15CanBeWrong => 'مصدر قلق محتمل — قد تخطئ الفحوصات التلقائية.';

  @override
  String get p15PreviewLoadFailed =>
      'تعذّر تحميل المعاينة. تحقّق من الاتصال ثم حاول مرة أخرى.';

  @override
  String get p15ActionsHeader => 'ما يمكنك فعله';

  @override
  String p15TalkWithChild(String child) {
    return 'التحدث مع $child';
  }

  @override
  String p15HelpChildBlockContact(String child, String contact) {
    return 'مساعدة $child على حظر $contact';
  }

  @override
  String p15HelpBlockGuideBody(String child, String app, String contact) {
    return 'الجلوس مع $child وفتح $app معًا لحظر $contact وكتم رسائله.';
  }

  @override
  String get p15AdjustLimits => 'تعديل وقت الشاشة ووقت النوم';

  @override
  String get p15ReviewAppRules => 'مراجعة قواعد التطبيقات';

  @override
  String get p15IphoneNotYet => 'غير متاح بعد على آيفون';

  @override
  String get p14LevelUrgent => 'عاجل';

  @override
  String get p14LevelCheckSoon => 'للمراجعة قريبًا';

  @override
  String get p14LevelInfo => 'للعلم';

  @override
  String get p14FilterAll => 'الكل';

  @override
  String p14GroupedCount(int count, String time) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count مرة · آخرها $time',
      many: '$count مرة · آخرها $time',
      few: '$count مرات · آخرها $time',
      two: 'مرتان · آخرها $time',
      one: 'مرة واحدة · آخرها $time',
    );
    return '$_temp0';
  }

  @override
  String webCategoryNotBlockedOn(String device) {
    return 'غير محظور على $device';
  }

  @override
  String webFilterIphoneCan(String device) {
    return 'على $device، يمكن لتطبيق أسرة حظر المواقع الإباحية والمواقع التي تضيفها فقط.';
  }

  @override
  String get webCategoryNotOnIphone => 'غير متاح على آيفون';

  @override
  String webSitesFirstOnly(int count, String device) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    return 'على $device، تُحتسب أول $countString من مواقع هذه القائمة فقط.';
  }

  @override
  String get webFilterIphoneBrowsers =>
      'على آيفون، يعمل ذلك في Safari والمتصفحات الأخرى. أما البحث الآمن ووضع تقييد المحتوى في يوتيوب فلا يتوفران بعد على آيفون.';

  @override
  String get p12NotBlockingYet => 'لم يبدأ الحظر بعد';

  @override
  String get p12IphoneBlockedSitesOnly =>
      'على آيفون، تُحظر المواقع التي تحظرها في Safari والمتصفحات الأخرى. أما الفئات والبحث الآمن فلا تتوفر بعد على آيفون.';

  @override
  String get p12AllowSite => 'السماح بالموقع';

  @override
  String get p12RecentlyBlocked => 'المواقع المحظورة مؤخرًا';

  @override
  String get p12BlockSiteTitle => 'حظر موقع';

  @override
  String get p12AllowSiteTitle => 'السماح بموقع';

  @override
  String get privacyMenu => 'الخصوصية والبيانات';

  @override
  String get privacyTitle => 'الخصوصية والبيانات';

  @override
  String get privacyKeptHeader => 'نحتفظ بها ثم تُحذف تلقائيًا';

  @override
  String get privacyFullDetails => 'التفاصيل الكاملة (بالإنجليزية)';

  @override
  String get privacyRowExcerpts => 'مقتطفات الرسائل التي أثارت تنبيهًا';

  @override
  String get privacyRowAlerts => 'التنبيهات';

  @override
  String get privacyRowLocation => 'سجل المواقع';

  @override
  String get privacyRowStoredIn => 'مكان التخزين';

  @override
  String get privacyStorageFrankfurt => 'الاتحاد الأوروبي (فرانكفورت، ألمانيا)';

  @override
  String get privacyStorageStockholm => 'الاتحاد الأوروبي (ستوكهولم، السويد)';

  @override
  String get privacyStorageIreland => 'الاتحاد الأوروبي (أيرلندا)';

  @override
  String reportWindowDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count يوم',
      many: '$count يومًا',
      few: '$count أيام',
      two: 'يومان',
      one: 'يوم واحد',
    );
    return '$_temp0';
  }

  @override
  String privacyDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count يوم',
      many: '$count يومًا',
      few: '$count أيام',
      two: 'يومان',
      one: 'يوم واحد',
    );
    return '$_temp0';
  }

  @override
  String privacyMonths(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count شهر',
      many: '$count شهرًا',
      few: '$count أشهر',
      two: 'شهران',
      one: 'شهر واحد',
    );
    return '$_temp0';
  }

  @override
  String get privacyWhoCanSee => 'من يمكنه رؤية البيانات';

  @override
  String get privacyWhoCanSeeDesc =>
      'البالغون في العائلة وما يمكن لكل منهم رؤيته';

  @override
  String get privacyManage => 'إدارة';

  @override
  String get privacyCopyTitle => 'احصل على نسخة من بيانات عائلتك';

  @override
  String get privacyCopyDesc =>
      'راسلنا من البريد الإلكتروني الذي تسجّل الدخول به، ونردّ خلال شهر.';

  @override
  String get privacyCopyAction => 'مراسلة';

  @override
  String get privacyConsentTitle => 'الموافقة لكل طفل';

  @override
  String get privacyConsentDesc => 'راجِعها أو اسحبها لكل طفل على حدة';

  @override
  String get privacyOpen => 'فتح';

  @override
  String get privacyChooseChild => 'اختر طفلًا';

  @override
  String get privacyNoChildren => 'لم تُضِف أي طفل بعد.';

  @override
  String get privacyDeleteFamilyTitle => 'حذف حساب العائلة';

  @override
  String get privacyDeleteFamilyDesc =>
      'يحذف العائلة كلها، ومعها بيانات كل طفل، فورًا. ويلزم إدخال كلمة المرور لذلك.';

  @override
  String get privacyDeleteSelfTitle => 'حذف حسابي';

  @override
  String get privacyDeleteSelfDesc =>
      'يحذف حسابك أنت فقط، وتبقى العائلة كما هي.';

  @override
  String get privacyDeleteAction => 'حذف…';

  @override
  String get privacyLoadFailed =>
      'تعذّر تحميل مدد الاحتفاظ. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String get privacyLoadFailedServer =>
      'تعذّر التحميل الآن. حاول مرة أخرى بعد قليل.';

  @override
  String get privacyRetry => 'إعادة المحاولة';

  @override
  String get homeTabHome => 'الرئيسية';

  @override
  String get homeTabFamily => 'أولياء الأمور';

  @override
  String get homeTabSettings => 'الإعدادات';

  @override
  String get homeFilterAll => 'الكل';

  @override
  String get homeNeedsYou => 'يحتاج إليك';

  @override
  String homeSafetyAlertsToReview(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count تنبيه سلامة للمراجعة',
      many: '$count تنبيه سلامة للمراجعة',
      few: '$count تنبيهات سلامة للمراجعة',
      two: 'تنبيها سلامة للمراجعة',
      one: 'تنبيه سلامة واحد للمراجعة',
    );
    return '$_temp0';
  }

  @override
  String homeDurationHoursMinutes(String hours, String minutes) {
    return '$hours و$minutes';
  }

  @override
  String homeRecordedOfLimit(String used, String limit) {
    return 'المسجَّل اليوم: $used · الحد: $limit';
  }

  @override
  String homeRecordedOnly(Object used) {
    return 'المسجَّل اليوم: $used';
  }

  @override
  String homeLimitOnly(Object limit) {
    return 'الحد: $limit';
  }

  @override
  String homeRecordedNoLimit(Object used) {
    return 'المسجَّل اليوم: $used · بلا حد اليوم';
  }

  @override
  String get homeNoLimitToday => 'بلا حد اليوم';

  @override
  String get homeRecordedUnavailable => 'الوقت المسجَّل اليوم غير متاح بعد.';

  @override
  String get homeNoDailyLimitSet => 'لم يُضبط حد يومي';

  @override
  String get homeLimitUnavailable => 'لا يمكن عرض الحد حاليًا';

  @override
  String homeTimeLeft(String duration) {
    return 'المتبقي $duration';
  }

  @override
  String homeOfLimit(String limit) {
    return 'من $limit';
  }

  @override
  String get homeSeenJustNow => 'آخر ظهور الآن';

  @override
  String homeSeenAgo(String duration) {
    return 'آخر ظهور قبل $duration';
  }

  @override
  String homeOfflineFor(String duration) {
    return 'غير متصل منذ $duration';
  }

  @override
  String get homeStateAtSchool => 'في المدرسة';

  @override
  String get homeStateBedtime => 'وقت النوم';

  @override
  String get homeStateFreeTime => 'وقت حر';

  @override
  String get homeStateHomework => 'الواجبات';

  @override
  String get homeStatePaused => 'موقوف مؤقتًا';

  @override
  String homeBatteryPct(String pct) {
    return 'البطارية $pct';
  }

  @override
  String get homeBonusPlus15 => '+15 دقيقة';

  @override
  String get homeBonusPlus30 => '+30 دقيقة';

  @override
  String get homeBonusPlus1h => '+ساعة';

  @override
  String get homeBonusPlus2h => '+ساعتان';

  @override
  String get homeBonusRestOfToday => 'بقية اليوم';

  @override
  String get homeBonusRestOfTodayGranted => 'لا حد لوقت الشاشة بقية اليوم.';

  @override
  String get homePauseInternet => 'إيقاف الإنترنت مؤقتًا';

  @override
  String get homeResumeInternet => 'استئناف الإنترنت';

  @override
  String get homeLockAllDevices => 'قفل';

  @override
  String get homeUnlockAllDevices => 'فتح القفل';

  @override
  String get homeNotYetAvailable => 'غير متاح بعد';

  @override
  String get homeNotYetOnIphone => 'غير متاح بعد على آيفون';

  @override
  String get homeIosExtraTimeNotYet => 'الوقت الإضافي غير متاح بعد على آيفون.';

  @override
  String get homeIosAutoLiftNote =>
      'على هاتف آيفون، ينتهي القفل وإيقاف الإنترنت تلقائيًا بعد أربع وعشرين ساعة. أعِد تفعيلهما إذا احتجت إلى مدة أطول.';

  @override
  String get homeKeepBlocked => 'إبقاء الحظر';

  @override
  String get homeNotToday => 'ليس اليوم';

  @override
  String homeTimeRequestTitle(String child, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: 'طلب من $child: $minutes دقيقة إضافية من وقت الشاشة',
      many: 'طلب من $child: $minutes دقيقة إضافية من وقت الشاشة',
      few: 'طلب من $child: $minutes دقائق إضافية من وقت الشاشة',
      two: 'طلب من $child: دقيقتان إضافيتان من وقت الشاشة',
      one: 'طلب من $child: دقيقة إضافية من وقت الشاشة',
    );
    return '$_temp0';
  }

  @override
  String homeAccessRequestTitle(String child, String app) {
    return 'طلب من $child: السماح بتطبيق $app';
  }

  @override
  String get homeSentToPhone => 'تم الإرسال إلى الهاتف';

  @override
  String homeSendingBonusSnack(String duration) {
    return 'إضافة $duration لليوم';
  }

  @override
  String get homeExampleBadge => 'مثال';

  @override
  String get p01WelcomeSubtitle => 'صورة أوضح ليوم عائلتك الرقمي.';

  @override
  String get p01ExampleBadge => 'مثال';

  @override
  String get p01NoAdsLine => 'بلا إعلانات. لا تُباع بيانات عائلتك أبدًا.';

  @override
  String get p01PreviewScreenTimeValue => 'المتبقي ساعة و20 دقيقة';

  @override
  String get p01PreviewBedtimeValue => 'من 21:30 إلى 07:00';

  @override
  String get p01PreviewAppsValue => 'تطبيقان محظوران';

  @override
  String get p01PreviewLocationValue => 'في المدرسة';

  @override
  String appsFilterAllowed(Object count) {
    return 'مسموح ($count)';
  }

  @override
  String appsLimitSheetTitle(Object app) {
    return 'الحد اليومي لتطبيق $app';
  }

  @override
  String get appsNoLimit => 'بلا حد';

  @override
  String get appsIphoneNoAppList => 'لا يرسل هاتف آيفون قائمة التطبيقات بعد.';

  @override
  String get p14DayToday => 'اليوم';

  @override
  String get p14DayYesterday => 'أمس';

  @override
  String get locationP13AllChildren => 'الكل';

  @override
  String get locationP13Refresh => 'تحديث';

  @override
  String get locationP13Refreshing => 'جارٍ التحقق…';

  @override
  String get locationP13Directions => 'الاتجاهات';

  @override
  String get locationP13EarlierToday => 'في وقت سابق اليوم';

  @override
  String get locationP13EarlierTodayEmpty =>
      'لا توجد أماكن سابقة مسجّلة اليوم.';

  @override
  String get locationP13SavedPlacesTitle => 'الأماكن المحفوظة';

  @override
  String get locationP13AddPlace => 'إضافة مكان';

  @override
  String get locationP13AlertsEnterLeave => 'تنبيه عند الوصول والمغادرة';

  @override
  String get locationP13AlertsEnterOnly => 'تنبيه عند الوصول';

  @override
  String get locationP13AlertsLeaveOnly => 'تنبيه عند المغادرة';

  @override
  String get locationP13AlertsOff => 'التنبيهات متوقفة';

  @override
  String get locationP13NoLocationYet => 'لم يصل موقع بعد.';

  @override
  String get locationP13RingNotYetOnIphone => 'غير متاح بعد على آيفون';

  @override
  String locationP13RadiusMeters(String meters) {
    return 'نطاق $meters م';
  }

  @override
  String hoursMinutesShort(int hours, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      hours,
      locale: localeName,
      other: '$hours ساعة',
      many: '$hours ساعة',
      few: '$hours ساعات',
      two: 'ساعتان',
      one: 'ساعة واحدة',
    );
    String _temp1 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes دقيقة',
      many: '$minutes دقيقة',
      few: '$minutes دقائق',
      two: 'دقيقتان',
      one: 'دقيقة واحدة',
    );
    return '$_temp0 و$_temp1';
  }

  @override
  String get insightsNoDailyLimit => 'بلا حد يومي';

  @override
  String insightsBonusIncluded(String minutes) {
    return 'يشمل وقتًا إضافيًا: $minutes';
  }

  @override
  String insightsRingUsedOfLimit(String used, String limit) {
    return '$used · الحد $limit';
  }

  @override
  String insightsRingOverLimit(String minutes) {
    return 'تجاوز الحد: $minutes';
  }

  @override
  String insightsRingLeft(String minutes) {
    return 'المتبقي: $minutes';
  }

  @override
  String get insightsRecordedScreenTime => 'وقت الشاشة المسجَّل';

  @override
  String get insightsRecordedMayBeIncomplete =>
      'قد يكون الوقت المسجَّل غير مكتمل أو يتغيّر لاحقًا.';

  @override
  String insightsRingRecordedOnly(String used) {
    return 'المسجَّل: $used';
  }

  @override
  String insightsRingLimitOnly(String limit) {
    return 'الحد: $limit';
  }

  @override
  String get insightsAttributedToApps => 'الوقت المحسوب للتطبيقات';

  @override
  String get insightsAttributedCenterCaption => 'في كل التطبيقات';

  @override
  String get insightsAppTimesMayDiffer =>
      'قد يكون مجموع أوقات التطبيقات أكثر أو أقل من إجمالي الوقت المسجَّل.';

  @override
  String get insightsAppBreakdownUnavailable =>
      'تفاصيل الاستخدام لكل تطبيق غير متاحة لهذه الفترة';

  @override
  String insightsBreakdownHeaderA11y(String basis, String total) {
    return '$basis، $total';
  }

  @override
  String insightsAppShareA11y(String app, String amount, int pct) {
    return '$app، $amount، $pct بالمئة';
  }

  @override
  String insightsTrendRecordedPeakAndAvg(String peak, String avg) {
    return 'الوقت المسجَّل: الأعلى $peak، المتوسط $avg يوميًا';
  }

  @override
  String get insightsTrendDayList => 'الوقت المسجَّل حسب اليوم';

  @override
  String insightsTrendDayPointA11y(String date, String amount) {
    return '$date، المسجَّل: $amount';
  }

  @override
  String get insightsCategoriesTitle => 'الوقت حسب الفئة';

  @override
  String get insightsAllCategories => 'الكل';

  @override
  String get insightsCategorySocial => 'التواصل الاجتماعي';

  @override
  String get insightsCategoryVideo => 'الفيديو والصوت';

  @override
  String get insightsCategoryGames => 'الألعاب';

  @override
  String get insightsCategoryBrowsing => 'التصفّح';

  @override
  String get insightsCategoryLearning => 'التعلّم';

  @override
  String get insightsCategoryCommunication => 'المراسلة';

  @override
  String get insightsCategoryOther => 'أخرى';

  @override
  String get insightsAppsTitle => 'التطبيقات';

  @override
  String get insightsSortTime => 'حسب الوقت';

  @override
  String get insightsSortCategory => 'حسب الفئة';

  @override
  String get insightsTrendTitle => 'الاتجاه اليومي';

  @override
  String get insightsTrendLimitLine => 'الحد اليومي';

  @override
  String insightsTrendPeakAndAvg(String peak, String avg) {
    return 'الأعلى $peak · المتوسط $avg يوميًا';
  }

  @override
  String get insightsTimelineTitle => 'الخط الزمني للنشاط';

  @override
  String get insightsTimelineEmpty => 'لا يوجد نشاط حديث في هذه الفترة';

  @override
  String insightsTimelineShowAll(int count) {
    return 'عرض الكل ($count)';
  }

  @override
  String get insightsTimelineShowLess => 'عرض أقل';

  @override
  String get insightsTimelineBlockedSite => 'موقع محظور';

  @override
  String get insightsTimelineVisitedSite => 'موقع تمت زيارته';

  @override
  String get insightsTimelineSocialConcern => 'رسالة تستدعي المراجعة';

  @override
  String get insightsTimelineCall => 'مكالمة هاتفية';

  @override
  String get insightsTimelineSms => 'رسالة نصية';

  @override
  String get insightsTimelineLocked => 'الجهاز مقفل';

  @override
  String insightsSharePercent(int pct) {
    return '$pct%';
  }

  @override
  String get registerCheckInbox => 'تحقّق من بريدك الوارد للمتابعة.';

  @override
  String get verifyEmailTitle => 'تأكيد بريدك الإلكتروني';

  @override
  String verifyEmailBody(String email) {
    return 'أرسلنا رابطًا إلى $email. افتحه لإكمال إعداد تطبيق أسرة. يمكنك فتحه من أي جهاز.';
  }

  @override
  String get verifyEmailCheckButton => 'أكّدتُ بريدي';

  @override
  String get verifyEmailNotYet =>
      'لم يتم التأكيد بعد. افتح الرابط في الرسالة أولًا، ثم حاول مرة أخرى.';

  @override
  String get verifyEmailCheckFailed =>
      'تعذّر التحقّق من تأكيد بريدك الإلكتروني. حاول مرة أخرى.';

  @override
  String get verifyEmailResend => 'إرسال رابط جديد';

  @override
  String get verifyEmailResent =>
      'إن لم تصلك الرسالة، فهناك رابط جديد في الطريق إليك. تحقّق أيضًا من مجلد الرسائل غير المرغوب فيها.';

  @override
  String get verifyEmailResendFailed =>
      'تعذّر إرسال الرابط. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String verifyEmailSendFailed(String email) {
    return 'تعذّر علينا إرسال الرسالة إلى $email. حاول مرة أخرى بعد بضع دقائق.';
  }

  @override
  String get phoneSectionTitle => 'رموز الرسائل النصية';

  @override
  String get phoneSectionBody =>
      'احصل على رمز دخول من 6 أرقام برسالة نصية. وإذا أعددت أيضًا تطبيق مصادقة، فسيطلب منك تطبيق أسرة رمزه بدلًا من ذلك.';

  @override
  String get phoneStatusNone => 'لم يُضَف رقم هاتف';

  @override
  String phoneStatusVerified(String masked) {
    return 'رقم الهاتف المنتهي بـ $masked';
  }

  @override
  String get smsStatusOn => 'رموز الرسائل النصية مفعّلة';

  @override
  String get smsStatusOff => 'رموز الرسائل النصية غير مفعّلة';

  @override
  String get phoneAddButton => 'إضافة رقم هاتف';

  @override
  String get phoneChangeButton => 'تغيير رقم الهاتف';

  @override
  String get smsTurnOnButton => 'تفعيل رموز الرسائل النصية';

  @override
  String get smsTurnOffButton => 'إيقاف رموز الرسائل النصية';

  @override
  String get smsSignOutNote =>
      'تفعيل الرموز أو إيقافها أو تغيير رقمك يسجّل خروجك من كل الأجهزة، بما فيها هذا الجهاز.';

  @override
  String get phoneStatusLoadFailed =>
      'تعذّر تحميل إعدادات هاتفك. حاول مرة أخرى.';

  @override
  String get phoneVerifyTitle => 'التحقق من رقم هاتفك';

  @override
  String get phoneChangeTitle => 'تغيير رقم هاتفك';

  @override
  String phoneNumberHelper(String example) {
    return 'أدخِل الرقم مع رمز الدولة، مثل $example.';
  }

  @override
  String get phoneSendCode => 'إرسال الرمز';

  @override
  String phoneCodeSent(String masked) {
    return 'أرسلنا رمزًا من 6 أرقام إلى الرقم المنتهي بـ $masked.';
  }

  @override
  String get phoneCodeLabel => 'الرمز';

  @override
  String get phoneConfirmButton => 'تأكيد';

  @override
  String get phoneResend => 'إرسال رمز جديد';

  @override
  String phoneVerifiedDone(String masked) {
    return 'تم التحقق من الرقم المنتهي بـ $masked.';
  }

  @override
  String get smsLoginTitle => 'أدخِل الرمز من الرسالة النصية';

  @override
  String smsLoginBody(String masked) {
    return 'أرسلنا رمزًا من 6 أرقام إلى الهاتف المنتهي بـ $masked. تنتهي صلاحية الرمز خلال 5 دقائق.';
  }

  @override
  String get smsLoginVerify => 'التحقق وتسجيل الدخول';

  @override
  String get smsLoginCantGetCode => 'لم يصلك الرمز؟ استخدم رمز استرداد';

  @override
  String get smsLoginStartOver => 'البدء من جديد';

  @override
  String get securitySignedOutNotice =>
      'تغيّرت إعدادات تسجيل الدخول، فسُجّل خروجك من كل الأجهزة. سجّل الدخول مرة أخرى.';

  @override
  String phoneErrInvalidNumber(String example) {
    return 'أدخِل الرقم كاملًا مع رمز الدولة، مثل $example.';
  }

  @override
  String get phoneErrCountry =>
      'رموز الرسائل النصية غير متاحة بعدُ للأرقام في هذه الدولة.';

  @override
  String get phoneErrAuthenticatorNeeded =>
      'أدخِل الرمز الحالي من تطبيق المصادقة لتأكيد أنك صاحب الحساب.';

  @override
  String get phoneErrCooldown =>
      'أرسلنا رمزًا للتو. انتظر دقيقة قبل طلب رمز آخر.';

  @override
  String get phoneErrDailyLimit =>
      'طلبت رموزًا كثيرة اليوم. حاول مرة أخرى غدًا، أو استخدم رمز استرداد.';

  @override
  String get phoneErrSmsUnavailable =>
      'لا يمكننا إرسال رسائل نصية الآن. حاول مرة أخرى بعد بضع دقائق.';

  @override
  String get phoneErrSmsDisabled => 'رموز الرسائل النصية متوقفة حاليًا.';

  @override
  String get phoneErrDeliveryFailed =>
      'تعذّر إرسال رسالة نصية إلى هذا الرقم. تحقّق منه وحاول مرة أخرى.';

  @override
  String get phoneErrWrongCode =>
      'هذا الرمز غير صحيح. تحقّق من الرسالة النصية وحاول مرة أخرى.';

  @override
  String get phoneErrExpired => 'انتهت صلاحية هذا الرمز. اطلب رمزًا جديدًا.';

  @override
  String get phoneErrTooManyWrong =>
      'أدخلت رموزًا خاطئة كثيرة. اطلب رمزًا جديدًا، أو استخدم رمز استرداد.';

  @override
  String get phoneErrNotVerified => 'أضِف رقم هاتف وأكّده أولًا.';

  @override
  String get smsErrUnavailableAtLogin =>
      'تعذّر إرسال رمز إلى هاتفك. استخدم رمز استرداد، أو اطلب إعادة تعيين التحقق بخطوتين.';

  @override
  String get smsErrUseAuthenticator =>
      'استخدم الرمز من تطبيق المصادقة لتسجيل الدخول.';

  @override
  String get socialContextBeforeLabel => 'رسائل سابقة';

  @override
  String get socialContextFlaggedLabel => 'الرسالة التي أثارت التنبيه';

  @override
  String get socialContextAfterLabel => 'رسائل لاحقة';

  @override
  String get socialContextDirectionInbound => 'واردة';

  @override
  String get socialContextDirectionOutbound => 'مُرسَلة';

  @override
  String socialAlertSentToContact(String contact) {
    return 'مُرسَلة إلى $contact';
  }

  @override
  String socialAlertChatWithContact(String contact) {
    return 'محادثة مع $contact';
  }

  @override
  String get socialContextDirectionUnknown => 'المرسل غير مؤكَّد';

  @override
  String get chatNameUncertainTitle => 'اسم المحادثة غير مؤكَّد';

  @override
  String get chatNameUncertainBody =>
      'لم نتمكّن من معرفة المحادثة التي جاءت منها هذه الرسالة بشكل مؤكَّد. إذا كانت الرسالة تُقلقك، فمن الأفضل أن تتحدث مع طفلك وتنظرا في هاتفه معًا.';

  @override
  String get chatNameUncertainButton => 'حسنًا';

  @override
  String deleteChildButton(String child) {
    return 'إزالة $child من تطبيق أسرة';
  }

  @override
  String deleteChildTitle(String child) {
    return 'إزالة $child؟';
  }

  @override
  String deleteChildBody(String child) {
    return 'سيُحذف نهائيًا كل ما يخص $child: القواعد والتنبيهات والنشاط وسجل المواقع، ويُلغى ربط كل هاتف مقترن. لن تكون تلك الهواتف محمية بعد ذلك. ولا يمكن التراجع عن ذلك.';
  }

  @override
  String get deleteChildConfirm => 'إزالة نهائية';

  @override
  String get deleteChildWrongProof =>
      'كلمة المرور أو الرمز غير صحيح. لم يُحذف أي شيء.';

  @override
  String get deleteChildRateLimited =>
      'محاولات كثيرة. انتظر بضع دقائق ثم حاول مرة أخرى. لم يُحذف أي شيء.';

  @override
  String deleteChildFailed(String child) {
    return 'تعذّر التأكد من إتمام إزالة $child. تحقّق من قائمة العائلة قبل المحاولة مجددًا.';
  }

  @override
  String deleteChildDone(String child) {
    return 'تمت إزالة $child، ولم تعد الهواتف التي كانت مقترنة محمية.';
  }

  @override
  String get alertCategoryChildDeleted => 'إزالة طفل';

  @override
  String alertTitleChildDeleted(String child) {
    return 'تمت إزالة $child';
  }

  @override
  String alertBodyChildDeleted(String who, String child) {
    return 'تمت إزالة $child من عائلتك في تطبيق أسرة بطلب من $who. حُذفت بيانات $child، ولم تعد الهواتف التي كانت مقترنة محمية. إن حدث ذلك بالخطأ، فبإمكان $who إضافة $child من جديد وإقران الهواتف.';
  }

  @override
  String alertBodyChildDeletedNoName(String who) {
    return 'تمت إزالة طفل من عائلتك في تطبيق أسرة بطلب من $who. حُذفت بيانات هذا الطفل، ولم تعد أجهزته محمية. تُظهر قائمة العائلة من بقي فيها. إن حدث ذلك بالخطأ، فبإمكان $who إضافة الطفل من جديد وإقران الأجهزة.';
  }

  @override
  String get alertTitleLocationDisabled => 'تم إيقاف الموقع';

  @override
  String get alertBodyLocationDisabled =>
      'تم إيقاف خدمات الموقع على هذا الهاتف. ستبقى التطبيقات الأخرى محجوبة حتى يُعاد تشغيل الموقع.';

  @override
  String get alertTitleLocationRestored => 'أُعيد تشغيل الموقع';

  @override
  String get alertBodyLocationRestored =>
      'أُعيد تشغيل خدمات الموقع على هذا الهاتف، وعاد الاستخدام المعتاد.';

  @override
  String get alertTitleAccessibilityRestored => 'أُعيد تشغيل إمكانية الوصول';

  @override
  String get alertBodyAccessibilityRestored =>
      'أُعيد تشغيل خدمة إمكانية الوصول على هذا الهاتف، وعادت الحماية.';

  @override
  String commandRefusedLocationServicesDisabled(String command, String device) {
    return 'تعذّر تنفيذ $command لأن خدمة الموقع متوقفة على $device. شغّل الموقع من إعدادات الجهاز ثم حاول مرة أخرى.';
  }

  @override
  String get homeAddPhoneTitle => 'أضف رقم هاتفك';

  @override
  String get homeAddPhoneBody =>
      'أضف رقم هاتف موثّقًا حتى يتمكّن طفلك من الاتصال بك عند الضغط على «الاتصال بأهلي».';

  @override
  String get alertMarkReviewed => 'تأكيد المراجعة';

  @override
  String get alertMarkAllReviewed => 'تأكيد مراجعة الكل';

  @override
  String get alertReviewed => 'تمت المراجعة';

  @override
  String durationMinutes(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes دقيقة',
      many: '$minutes دقيقة',
      few: '$minutes دقائق',
      two: 'دقيقتان',
      one: 'دقيقة واحدة',
    );
    return '$_temp0';
  }

  @override
  String durationHours(int hours) {
    String _temp0 = intl.Intl.pluralLogic(
      hours,
      locale: localeName,
      other: '$hours ساعة',
      many: '$hours ساعة',
      few: '$hours ساعات',
      two: 'ساعتان',
      one: 'ساعة واحدة',
    );
    return '$_temp0';
  }

  @override
  String durationHoursMinutes(int hours, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      hours,
      locale: localeName,
      other: '$hours ساعة',
      many: '$hours ساعة',
      few: '$hours ساعات',
      two: 'ساعتان',
      one: 'ساعة واحدة',
    );
    String _temp1 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes دقيقة',
      many: '$minutes دقيقة',
      few: '$minutes دقائق',
      two: 'دقيقتان',
      one: 'دقيقة واحدة',
    );
    return '$_temp0 و$_temp1';
  }

  @override
  String dailyLimitDuration(String duration) {
    return 'الحد اليومي: $duration';
  }

  @override
  String weekendLimitDuration(String duration) {
    return 'الحد الأقصى لوقت الشاشة في عطلة نهاية الأسبوع: $duration';
  }

  @override
  String screenTimeTodayBadge(String day, String limitName, String duration) {
    return 'اليوم ($day): $limitName، $duration';
  }

  @override
  String screenTimeDaysRange(String firstDay, String lastDay) {
    return 'من $firstDay إلى $lastDay';
  }

  @override
  String screenTimeNotTodayNote(String days, String otherLimit) {
    return 'يُطبَّق هذا الحد: $days. أما اليوم فيُطبَّق $otherLimit.';
  }

  @override
  String get screenTimeAlsoChangeToday => 'غيّر حد اليوم أيضًا';

  @override
  String screenTimeTodayChanged(String duration) {
    return 'حد اليوم الآن: $duration.';
  }

  @override
  String get screenTimeTodayChip => 'اليوم';

  @override
  String get screenTimeLimitDaily => 'الحد اليومي';

  @override
  String get screenTimeLimitWeekend => 'حد عطلة نهاية الأسبوع';

  @override
  String alertBodySearchFlagged(String engine) {
    return 'تم إجراء بحث مثير للقلق على $engine.';
  }

  @override
  String get alertBodySearchFlaggedInApp =>
      'تم إجراء بحث مثير للقلق داخل أحد التطبيقات.';

  @override
  String get alertBodySearchFlaggedGoogleApp =>
      'تم إجراء بحث مثير للقلق في تطبيق Google.';

  @override
  String get alertBodySearchFlaggedBrowser =>
      'تم إجراء بحث مثير للقلق في المتصفح.';

  @override
  String get searchSourceGoogleApp => 'تطبيق Google';

  @override
  String get searchSourceInApp => 'البحث داخل التطبيق';

  @override
  String get searchSourceBrowser => 'المتصفح';

  @override
  String get searchAlertSearchedLabel => 'عبارة البحث';

  @override
  String searchAlertMoreSearches(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count عملية بحث أخرى في هذه الفترة',
      many: '$count عملية بحث أخرى في هذه الفترة',
      few: '$count عمليات بحث أخرى في هذه الفترة',
      two: 'عمليتا بحث أخريان في هذه الفترة',
      one: 'عملية بحث واحدة أخرى في هذه الفترة',
    );
    return '$_temp0';
  }

  @override
  String get searchAlertWordsUnavailable => 'عبارات البحث لم تعد متاحة.';

  @override
  String scheduleOverlapSchool(String days) {
    return 'يتداخل مع المدرسة: $days. غيّر أحدهما.';
  }

  @override
  String get weekdayAllDays => 'كل الأيام';

  @override
  String get notifyLevelsTitle => 'الإشعارات';

  @override
  String get notifyLevelsRowLabel => 'إشعارات التنبيهات';

  @override
  String get notifyLevelsIntro =>
      'اختر كيف يُعلمك هذا الهاتف بكل نوع من التنبيهات. يبقى كل تنبيه محفوظًا في قسم التنبيهات مهما كان اختيارك.';

  @override
  String get notifyLevelsGroupSafety => 'السلامة';

  @override
  String get notifyLevelsGroupActivity => 'النشاط';

  @override
  String get notifyLevelAlert => 'بصوت';

  @override
  String get notifyLevelQuiet => 'صامت';

  @override
  String get notifyLevelAlertHint => 'مع صوت، على شاشة القفل';

  @override
  String get notifyLevelQuietHint => 'دون صوت، ويبقى في الإشعارات';

  @override
  String get notifyLevelAppOnlyHint => 'دون إشعار. يظهر في قسم التنبيهات فقط';

  @override
  String get notifyLevelLocked => 'مفعّل دائمًا لسلامة طفلك';

  @override
  String notifyLevelsOffConfirmTitle(String category) {
    return 'إيقاف إشعارات «$category»؟';
  }

  @override
  String get notifyLevelsOffConfirmBody =>
      'لن يصلك إشعار بهذه التنبيهات، لكنها ستظل تظهر في قسم التنبيهات.';

  @override
  String get notifyLevelsOffConfirm => 'إيقاف';

  @override
  String get notifyLevelsLoadFailed =>
      'تعذّر تحميل إعدادات الإشعارات. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String get notifyLevelsSummaryDefault => 'الكل مفعّل';

  @override
  String get notifyLevelsSummaryCustom => 'مخصّص';

  @override
  String notifyLevelsQuietConfirmTitle(String category) {
    return 'كتم صوت تنبيهات «$category»؟';
  }

  @override
  String get notifyLevelsQuietConfirmBody =>
      'ستصلك هذه التنبيهات دون صوت، وقد لا تُلاحَظ فورًا. وستظل تظهر في قسم التنبيهات.';

  @override
  String get notifyLevelsQuietConfirm => 'كتم الصوت';

  @override
  String get notifyLevelsFamilyMuted =>
      'الإشعارات الفورية متوقفة للعائلة كلها في «تفضيلات الملخّص». لن تصل إلى هذا الهاتف إلا تنبيهات الاستغاثة والحماية حتى يُعاد تفعيلها.';

  @override
  String get notifyLevelsNoAlertAccess =>
      'دورك في هذه العائلة لا يشمل التنبيهات، لذلك لا تصل إلى هذا الهاتف إشعارات التنبيهات. يمكن لمدير العائلة تغيير ذلك.';

  @override
  String get alertTitleAgentUpdated =>
      'تم تحديث تطبيق أسرة للأطفال على أحد الهواتف';

  @override
  String get alertTitleDeviceSilent => 'توقّف أحد الأجهزة عن إرسال حالته';

  @override
  String get alertTitleProtectionOff => 'تم إيقاف حماية تطبيق أسرة للأطفال';

  @override
  String get alertTitleAdminRemoved => 'تم إيقاف الحماية من إلغاء التثبيت';

  @override
  String get alertTitleRemovalAttempt => 'محاولة لإزالة الحماية';

  @override
  String get alertTitlePinLocked =>
      'محاولات خاطئة كثيرة لإدخال رمز PIN للوالدين';

  @override
  String get alertTitleFilterOff => 'انقطع اتصال تصفية الويب';

  @override
  String get alertTitleFilterBypassed => 'تم تجاوز تصفية الويب';

  @override
  String get alertTitleOverlayRevoked => 'تم سحب إذن شاشة الحظر';

  @override
  String alertBodyDeviceRestarted(String model) {
    return 'أُعيد تشغيل $model.';
  }

  @override
  String get alertBodyWebThreat =>
      'حاول هذا الجهاز الوصول إلى موقع محظور، ومنع تطبيق أسرة ذلك. قد يحدث ذلك في الخلفية، حتى إن لم يفتح أحد الصفحة.';

  @override
  String alertBodyWebThreatNamed(String site) {
    return 'حاول هذا الجهاز الوصول إلى $site، ومنع تطبيق أسرة ذلك. قد يحدث ذلك في الخلفية، حتى إن لم يفتح أحد الصفحة.';
  }

  @override
  String get alertBodyAppBlocked => 'حاول طفلك فتح تطبيق محظور.';

  @override
  String get alertBodyScreenTimeExceeded =>
      'بلغ طفلك الحد المسموح لوقت الشاشة.';

  @override
  String get alertBodyGeofenceGeneric =>
      'تغيّر موقع طفلك بالقرب من مكان محفوظ.';

  @override
  String get alertBodySos =>
      'أرسل طفلك تنبيه استغاثة. افتح تطبيق أسرة للاطمئنان عليه.';

  @override
  String get alertBodyAiConcern =>
      'تم رصد محتوى مقلق. افتح تطبيق أسرة لمراجعته.';

  @override
  String get alertBodyCyberbullying =>
      'تم رصد احتمال تنمّر إلكتروني. افتح تطبيق أسرة لمراجعته.';

  @override
  String get alertBodySelfHarm =>
      'تم رصد احتمال خطر إيذاء النفس. افتح تطبيق أسرة لمراجعته.';

  @override
  String get alertBodyGrooming =>
      'تم رصد احتمال استدراج. افتح تطبيق أسرة لمراجعته.';

  @override
  String get alertBodyTamper =>
      'تحتاج حماية تطبيق أسرة إلى انتباهك. افتح تطبيق أسرة لمراجعة ما حدث.';

  @override
  String get alertBodyAgentUpdated =>
      'تم تحديث تطبيق أسرة للأطفال على أحد الهواتف.';

  @override
  String alertBodyAgentUpdatedVersioned(String build) {
    return 'تم تحديث تطبيق أسرة للأطفال إلى الإصدار $build على أحد الهواتف.';
  }

  @override
  String alertBodyDeviceReplaced(String newModel) {
    return 'أُعيد إقران $newModel بتطبيق أسرة، وأُزيل إدخاله القديم من قائمة الأجهزة. إذا لم تفعل ذلك، فتحقّق من أجهزة طفلك.';
  }

  @override
  String get alertBodyVpnDetected =>
      'تم رصد شبكة VPN قد تتجاوز حماية تطبيق أسرة.';

  @override
  String alertBodyAppFirstUsed(String app, String child) {
    return 'فُتح $app لأول مرة على هاتف $child.';
  }

  @override
  String get alertBodyAppFirstUsedNoName =>
      'فُتح تطبيق جديد لأول مرة على هاتف طفلك.';

  @override
  String alertBodyAppInstalled(String app, String child) {
    return 'تم تثبيت $app على هاتف $child.';
  }

  @override
  String get alertBodyInstallNoName => 'تم تثبيت تطبيق جديد على هاتف طفلك.';

  @override
  String get alertBodyUnknownContact => 'تواصل شخص غير معروف مع طفلك.';

  @override
  String get alertBodyRingGeneric => 'يوجد تحديث بخصوص رنين الهاتف.';

  @override
  String get alertBodyGeneric => 'افتح تطبيق أسرة لمراجعة هذا التنبيه.';

  @override
  String get alertOnlyInEnglish =>
      'هذا التنبيه غير متاح بلغتك بعد، لذلك يظهر بالإنجليزية. قد يتغيّر ذلك بعد تحديث تطبيق أسرة.';

  @override
  String alertBodyDeviceSilent(String model, int minutes) {
    return 'لم يُرسِل $model أي تحديث منذ $minutes دقيقة.';
  }

  @override
  String alertBodyGeofenceEnter(String label) {
    return 'دخل طفلك $label.';
  }

  @override
  String alertBodyGeofenceExit(String label) {
    return 'غادر طفلك $label.';
  }

  @override
  String alertCrossingWasAt(String time) {
    return 'كان ذلك الساعة $time.';
  }

  @override
  String alertCrossingWasOn(String date, String time) {
    return 'كان ذلك يوم $date الساعة $time.';
  }

  @override
  String alertBodySocialConcern(String app) {
    return 'تم رصد تنبيه أمان في $app.';
  }

  @override
  String get alertBodyYouTubeFlagged => 'تمت مشاهدة فيديو مقلق على يوتيوب.';

  @override
  String get phoneWhatsAppIntro =>
      'سنرسل رمزًا من 6 أرقام إلى هذا الرقم عبر واتساب.';

  @override
  String phoneWhatsAppCodeSent(String masked) {
    return 'أرسلنا رمزًا من 6 أرقام عبر واتساب إلى الرقم المنتهي بـ $masked.';
  }

  @override
  String phoneResendIn(int seconds) {
    return 'إرسال رمز جديد خلال $seconds ث';
  }

  @override
  String get phoneWhatsAppFallback => 'لم يصلك الرمز؟ حاول مرة أخرى لاحقًا.';

  @override
  String get whatsappLoginTitle => 'أدخِل الرمز من واتساب';

  @override
  String whatsappLoginBody(String masked) {
    return 'أرسلنا رمزًا من 6 أرقام عبر واتساب إلى الهاتف المنتهي بـ $masked. ينتهي خلال 5 دقائق.';
  }

  @override
  String get whatsappSectionTitle => 'رموز واتساب';

  @override
  String get whatsappSectionBody =>
      'احصل على رمز تسجيل دخول من 6 أرقام عبر واتساب. إذا أعددت تطبيق المصادقة أيضًا، فسيطلب تطبيق أسرة رمز تطبيق المصادقة بدلًا منه.';

  @override
  String get whatsappStatusOn => 'رموز واتساب مفعّلة';

  @override
  String get whatsappStatusOff => 'رموز واتساب متوقفة';

  @override
  String get whatsappTurnOnButton => 'تفعيل رموز واتساب';

  @override
  String get whatsappTurnOffButton => 'إيقاف رموز واتساب';

  @override
  String get whatsappErrCountry =>
      'رموز واتساب غير متاحة للأرقام في هذا البلد بعد.';

  @override
  String get whatsappErrUnavailable =>
      'تعذّر إرسال رموز واتساب الآن. حاول مرة أخرى خلال دقائق.';

  @override
  String get whatsappErrDisabled => 'رموز واتساب متوقفة حاليًا.';

  @override
  String get whatsappErrDeliveryFailed =>
      'تعذّر إرسال رمز واتساب إلى هذا الرقم. تحقّق منه وحاول مرة أخرى.';

  @override
  String get whatsappErrWrongCode =>
      'هذا الرمز غير صحيح. تحقّق من واتساب وحاول مرة أخرى.';

  @override
  String get alertCategoryUpdateDeclined => 'تحديث تطبيق أسرة للأطفال';

  @override
  String get alertTitleUpdateDeclined => 'لم يُثبَّت تحديث تطبيق أسرة للأطفال';

  @override
  String get alertTitleUpdateOverdue =>
      'هاتف الطفل على إصدار قديم من تطبيق أسرة للأطفال';

  @override
  String alertBodyUpdateDeclined(String childName) {
    return 'لم يُثبَّت تحديث تطبيق أسرة للأطفال على هاتف $childName. يبقى الهاتف على الإصدار القديم حتى يُثبَّت التحديث.';
  }

  @override
  String alertBodyUpdateOverdue(String childName) {
    return 'هاتف $childName يعمل بإصدار قديم من تطبيق أسرة للأطفال، ويظل يحميه إلى حين التحديث.';
  }

  @override
  String alertTitleUpdateBlocked(String child) {
    return 'مطلوب تحديث تطبيق أسرة للأطفال على هاتف $child';
  }

  @override
  String get alertTitleUpdateBlockedGeneric =>
      'مطلوب تحديث تطبيق أسرة للأطفال على هاتف طفلك';

  @override
  String get alertBodyUpdateBlocked =>
      'تعذّر على الهاتف تحديث تطبيق أسرة للأطفال تلقائيًا. افتح التطبيق على ذلك الهاتف واتبع تعليمات التحديث.';

  @override
  String alertBodyUpdateBlockedVersioned(String build) {
    return 'تعذّر على الهاتف تثبيت الإصدار $build من تطبيق أسرة للأطفال تلقائيًا. افتح التطبيق على ذلك الهاتف واضغط «المتابعة للتثبيت».';
  }

  @override
  String get alertBodyUpdateNotificationsBlocked =>
      'إشعارات تطبيق أسرة للأطفال متوقفة على ذلك الهاتف. افتح التطبيق هناك لمتابعة التحديث.';

  @override
  String alertBodyUpdateNotificationsBlockedVersioned(String build) {
    return 'إشعارات تطبيق أسرة للأطفال متوقفة على ذلك الهاتف، فالإصدار $build في انتظار التثبيت. افتح التطبيق هناك واضغط «المتابعة للتثبيت».';
  }

  @override
  String get alertBodyUpdateVerificationRefused =>
      'منع نظام Android تحديث تطبيق أسرة للأطفال أثناء التحقق. افتح التطبيق على ذلك الهاتف للتحقق من التحديث.';

  @override
  String get playProtectPairingCardTitle => 'إذا ظهر تنبيه Google Play Protect';

  @override
  String get playProtectPairingCardBody =>
      'يفحص Google التطبيقات المثبّتة من خارج متجر Play. تطبيق أسرة آمن؛ اضغط «التثبيت على أي حال» أثناء التثبيت أو التحديث.';

  @override
  String playProtectUpdateWaitingTitle(String childName) {
    return 'يحتاج تحديث إلى ضغطة واحدة على هاتف $childName';
  }

  @override
  String get playProtectUpdateGuideBody =>
      'يفحص Google التطبيقات المثبّتة من خارج متجر Play. تطبيق أسرة آمن؛ اضغط «التثبيت على أي حال».';

  @override
  String playProtectCurrentVersion(String version) {
    return 'على الهاتف: #$version';
  }

  @override
  String playProtectReadyVersion(String version) {
    return 'جاهز: #$version';
  }

  @override
  String get playProtectStepScan => 'يفحص Google Play Protect التحديث';

  @override
  String get playProtectStepInstallAnyway => 'اضغط «التثبيت على أي حال»';

  @override
  String get playProtectStepDone => 'يكتمل التحديث تلقائيًا';

  @override
  String get playProtectAnimScan => 'فحص Play Protect';

  @override
  String get playProtectAnimInstallAnyway => 'التثبيت على أي حال';

  @override
  String get playProtectAnimDone => 'تم التحديث';

  @override
  String get alertTitleUnlockedByParentPin => 'فُتح القفل برمز PIN للوالدين';

  @override
  String alertBodyUnlockedByParentPin(String device) {
    return 'فُتح قفل $device برمز PIN للوالدين. إذا لم يفعل ذلك أحد الوالدين، فغيّر الرمز.';
  }

  @override
  String get alertTitleParentPinSet => 'تم تعيين رمز PIN للوالدين';

  @override
  String alertBodyParentPinSet(String childName) {
    return 'تم تعيين رمز PIN للوالدين في تطبيق أسرة للأطفال على هاتف $childName. إذا لم يفعل ذلك أحد الوالدين، فغيّر الرمز.';
  }

  @override
  String get alertTitleUnpairedByParentPin => 'تم فصل الهاتف';

  @override
  String alertBodyUnpairedByParentPin(String childName) {
    return 'تم فصل هاتف $childName. لن يعمل القفل أو الرنين أو التنبيهات عليه حتى تعيد إقرانه.';
  }

  @override
  String socialAppSecondCopy(String app) {
    return '$app (النسخة الثانية)';
  }

  @override
  String get setupRoutineTitle => 'الروتين اليومي';

  @override
  String setupRoutineBody(String child) {
    return 'اختر ما ينطبق على $child. يمكنك تغيير ذلك في أي وقت.';
  }

  @override
  String get setupRoutineDailyLimit => 'وقت الشاشة اليومي';

  @override
  String get setupRoutineSkip => 'التخطي حاليًا';

  @override
  String setupRoutineCardTitle(String child) {
    return 'إعداد روتين $child';
  }

  @override
  String get setupRoutineCardBody =>
      'لم يُحدَّد بعد حد لوقت الشاشة ولا وقت للنوم ولا ساعات مدرسية.';

  @override
  String get setupRoutineCardAction => 'إعداد';

  @override
  String get consentDeclaredByParent => 'إقرار وليّ الأمر';

  @override
  String get screenTimeOpenDesc => 'الحدود والوقت الإضافي واستخدام اليوم';

  @override
  String get stAddTimeHeader => 'إضافة وقت · لليوم فقط';

  @override
  String get stEveryWeekHeader => 'كل أسبوع';

  @override
  String stHoursMinutes(String hours, String minutes) {
    return '$hours و$minutes';
  }

  @override
  String get stIphoneNotYet =>
      'غير متاح بعد على آيفون: الوقت المستخدم والحدود اليومية تعمل على هواتف أندرويد فقط.';

  @override
  String stLeftToday(String left) {
    return 'المتبقي اليوم: $left';
  }

  @override
  String stLess(String label) {
    return 'تقليل حد $label';
  }

  @override
  String get stLoadFailed => 'تعذّر تحميل وقت الشاشة.';

  @override
  String stMore(String label) {
    return 'زيادة حد $label';
  }

  @override
  String get stNeverCounted => 'تطبيقات لا يُحتسب وقتها';

  @override
  String stNeverCountedCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count تطبيق مسموح دائمًا',
      many: '$count تطبيقًا مسموحًا دائمًا',
      few: '$count تطبيقات مسموحة دائمًا',
      two: 'تطبيقان مسموحان دائمًا',
      one: 'تطبيق واحد مسموح دائمًا',
    );
    return '$_temp0';
  }

  @override
  String get stNeverCountedNone => 'لا توجد تطبيقات مسموحة دائمًا بعد';

  @override
  String get stNoLimit => 'بلا حد';

  @override
  String get stNoLimitSet => 'لم يُضبط حد يومي';

  @override
  String get stNoUseYet => 'لم يُبلَّغ عن استخدام أي تطبيق اليوم بعد';

  @override
  String stOverLimit(String over) {
    return 'الزيادة على حد اليوم: $over';
  }

  @override
  String get stRestOfTodayHint => 'يبقى وقت النوم والتطبيقات المحظورة كما هي.';

  @override
  String get stRestOfTodayHold => 'إزالة حد وقت الشاشة لبقية اليوم';

  @override
  String get stRestOfTodayLabel => 'إزالة حد وقت الشاشة لبقية اليوم';

  @override
  String get stSameAsSchoolDays => 'مثل أيام الدراسة';

  @override
  String get stSaveFailed => 'تعذّر حفظ الحد.';

  @override
  String get stSaved => 'تم الحفظ. يطبّقه الهاتف عند اتصاله التالي.';

  @override
  String get stSchoolDays => 'أيام الدراسة';

  @override
  String stUsedOf(String used, String limit) {
    return 'المستخدم: $used · الحد: $limit';
  }

  @override
  String stUsedToday(String used) {
    return 'المستخدم اليوم: $used';
  }

  @override
  String get stView => 'عرض';

  @override
  String get stWeekend => 'عطلة نهاية الأسبوع';

  @override
  String get stWhereTimeWent => 'توزيع وقت اليوم';

  @override
  String get aboutDeviceMenu => 'حول هذا الجهاز';

  @override
  String get aboutDeviceRowApp => 'تطبيق أسرة';

  @override
  String get aboutDeviceRowVersion => 'الإصدار';

  @override
  String get aboutDeviceRowEdition => 'النسخة';

  @override
  String get aboutDeviceEditionFull => 'الكاملة';

  @override
  String get aboutDeviceEditionStore => 'المتجر';

  @override
  String get aboutDeviceRowSystem => 'النظام';

  @override
  String aboutDeviceAppUpdated(String date) {
    return 'تاريخ تحديث التطبيق: $date';
  }

  @override
  String get aboutDeviceNotReported =>
      'لم يصل بعد. يظهر عند اتصال هذا الجهاز في المرة القادمة.';

  @override
  String get aboutDeviceAppKids => 'أسرة للأطفال';

  @override
  String get alertTitleNotificationsOff => 'إشعارات تطبيق أسرة للأطفال متوقفة';

  @override
  String get alertBodyNotificationsOff =>
      'لا يمكن لتطبيق أسرة للأطفال عرض إشعاره على هاتف طفلك، لأن إشعاراته متوقفة. افتح التطبيق على ذلك الهاتف وفعّل الإشعارات.';

  @override
  String get alertTitlePreciseLocationOff => 'تم إيقاف الموقع الدقيق';

  @override
  String alertBodyPreciseLocationOff(String childName) {
    return 'يشارك هاتف $childName الآن موقعًا تقريبيًا فقط. وقد لا يصلك تنبيه عند وصول $childName إلى مكان محفوظ أو عند المغادرة. على ذلك الهاتف، فعّل الموقع الدقيق لتطبيق أسرة للأطفال.';
  }

  @override
  String get alertTitleBatteryExemptionLost =>
      'إعداد البطارية يحتاج إلى متابعة';

  @override
  String get alertBodyBatteryExemptionLost =>
      'هذا الهاتف لا يسمح لتطبيق أسرة للأطفال بالعمل في الخلفية، وقد تتوقف الحماية. على الهاتف، افتح التطبيق واضبط البطارية على «بلا قيود».';

  @override
  String get alertBodyBatteryExemptionLostSteps =>
      'لا يمكن لتطبيق أسرة للأطفال مواصلة العمل في الخلفية على هذا الهاتف، وقد تتوقف الحماية. على الهاتف، افتح التطبيق واضغط على «إكمال الإعداد» وأدخل رمز PIN للوالدين. سيعرض لك التطبيق الخطوات.';

  @override
  String get alertTitleBatterySettingOpened =>
      'تم فتح إعداد البطارية لتطبيق أسرة للأطفال';

  @override
  String get alertBodyBatterySettingOpened =>
      'استُخدم رمز PIN للوالدين على جهاز طفلك لتغيير إعداد البطارية لتطبيق أسرة للأطفال. صلاحية «مسؤول الجهاز»، التي تحمي التطبيق من الإزالة، متوقفة حتى تكتمل الخطوة الأخيرة. إن لم يكن ذلك منك أو من وليّ أمر آخر، فتحقّق من الجهاز.';

  @override
  String get alertBodyBatterySettingOpenedAdminOn =>
      'استُخدم رمز PIN للوالدين على جهاز طفلك لتغيير إعداد البطارية لتطبيق أسرة للأطفال. صلاحية «مسؤول الجهاز» مفعّلة من جديد. إن لم يكن ذلك منك أو من وليّ أمر آخر، فتحقّق من الجهاز.';

  @override
  String get alertTitlePermissionMissing => 'أحد الأذونات ناقص';

  @override
  String alertBodyPermissionMissing(String childName, String steps) {
    return 'يحتاج تطبيق أسرة إلى ما يلي على هاتف $childName: $steps. افتح تطبيق أسرة للأطفال على ذلك الهاتف للسماح به.';
  }

  @override
  String get alertTitlePhoneBlockedScreen =>
      'منع الهاتف فتح شاشة لتطبيق أسرة للأطفال';

  @override
  String get alertBodyPhoneBlockedScreen =>
      'منع هاتف طفلك فتح إحدى شاشات تطبيق أسرة للأطفال، فغطّى التطبيق الشاشة بطريقة أخرى. على ذلك الهاتف، افتح إعدادات تطبيق أسرة للأطفال واسمح بخيار «عرض النوافذ المنبثقة أثناء التشغيل في الخلفية».';

  @override
  String get alertTitleDeviceReplaced => 'أُعيد إقران أحد الأجهزة';

  @override
  String get alertTitleComputerPartNotStarted =>
      'تعذّر تشغيل جزء من تطبيق أسرة للأطفال';

  @override
  String get alertBodyComputerPartNotStarted =>
      'تعذّر تشغيل جزء من تطبيق أسرة للأطفال على الكمبيوتر. إذا استمرت المشكلة أثناء سريان قفل أو حد، فسيقفل التطبيق الكمبيوتر ليبقى محميًا.';

  @override
  String get alertTitleComputerLocked => 'أُقفل كمبيوتر طفلك تلقائيًا';

  @override
  String get alertBodyComputerLocked =>
      'توقّف جزء من تطبيق أسرة للأطفال عن العمل على الكمبيوتر أثناء سريان قفل أو حد، لذلك أقفل التطبيق الكمبيوتر. قد يتوقّف هذا الجزء من تلقاء نفسه، أو لأن شخصًا أغلقه.';

  @override
  String get alertTitleRestrictionNotSaved =>
      'تعذّر حفظ قفل أو حد على الكمبيوتر';

  @override
  String get alertBodyRestrictionNotSaved =>
      'تعذّر على تطبيق أسرة للأطفال حفظ القفل أو الحد الحالي على الكمبيوتر. ما زال مطبّقًا، وسيواصل التطبيق محاولة حفظه.';

  @override
  String get changePasswordMenu => 'تغيير كلمة المرور';

  @override
  String get cpIntro =>
      'يؤدي تغيير كلمة المرور إلى تسجيل خروجك من كل الأجهزة الأخرى. لن يُسجَّل خروجك من هذا الهاتف.';

  @override
  String get cpCurrent => 'كلمة المرور الحالية';

  @override
  String get cpNew => 'كلمة المرور الجديدة';

  @override
  String get cpNewHint => 'استخدم 12 حرفًا على الأقل.';

  @override
  String get cpConfirm => 'اكتب كلمة المرور الجديدة مرة أخرى';

  @override
  String get cpCode => 'رمز تطبيق المصادقة أو رمز الاسترداد';

  @override
  String get cpCodeHint => 'التحقق بخطوتين مفعّل، لذلك يلزم إدخال رمز أيضًا.';

  @override
  String get cpBusy => 'جارٍ التغيير…';

  @override
  String get cpMismatch => 'كلمتا المرور الجديدتان غير متطابقتين.';

  @override
  String get cpWrongCurrent => 'كلمة المرور الحالية غير صحيحة.';

  @override
  String get cpCodeNeeded =>
      'أدخل رمزًا حاليًا من تطبيق المصادقة، أو رمز استرداد لم يُستخدم من قبل.';

  @override
  String get cpSame => 'اختر كلمة مرور مختلفة عن كلمة المرور الحالية.';

  @override
  String get cpRateLimited =>
      'محاولات كثيرة جدًا. انتظر بضع دقائق ثم حاول مرة أخرى.';

  @override
  String get cpFailed =>
      'لم تتغيّر كلمة المرور. تحقّق من اتصالك وحاول مرة أخرى.';

  @override
  String get cpDone =>
      'تم تغيير كلمة المرور، وتم تسجيل الخروج من أجهزتك الأخرى.';

  @override
  String get cpRecoveryCodeNeeded =>
      'تُرسَل رموز تسجيل الدخول إلى رقم هاتفك، ولا يُرسَل أي رمز عند تغيير كلمة المرور. أدخل أحد رموز الاسترداد. إذا لم يبقَ لديك أي رمز، فافتح «التحقق بخطوتين» وأنشئ رموز استرداد جديدة أولًا.';

  @override
  String get coachSectionHeading => 'كيف تتحدث مع طفلك عن هذا';

  @override
  String get helpEmergencyUnknown => 'اتصل برقم الطوارئ في بلدك';

  @override
  String helpEmergencyWithNumber(String dial) {
    return 'اتصل بالطوارئ على الرقم $dial';
  }

  @override
  String get helpCrisisUnknown => 'اتصل بخط الدعم النفسي في بلدك';

  @override
  String helpCrisisWithNumber(String dial) {
    return 'اتصل بخط الدعم النفسي على الرقم $dial';
  }

  @override
  String get helpChildProtectionUnknown => 'أبلغ جهة حماية الطفل في بلدك';

  @override
  String helpChildProtectionWithNumber(String dial) {
    return 'اتصل بخط حماية الطفل على الرقم $dial';
  }

  @override
  String get helpStepQaCrisis => 'ثم اختر الرقم 4';

  @override
  String get helpHoursOpen24h => '(يعمل على مدار الساعة)';

  @override
  String get helpHoursAeCrisis =>
      '(يعمل يوميًا من 08:00 إلى 20:00، وفي رمضان من 12:00 إلى منتصف الليل)';

  @override
  String get helpHoursSaChildProtection => '(يعمل يوميًا من 07:00 إلى 23:00)';

  @override
  String get helpHoursSaCrisis =>
      '(يعمل من 08:00 إلى 20:00، ويوم السبت من 13:00 إلى 20:00)';

  @override
  String get helpHoursQaCrisis =>
      '(يعمل من السبت إلى الخميس من 08:00 إلى 18:00)';

  @override
  String get helpHoursJoChildProtection =>
      '(يعمل من الأحد إلى الخميس من 08:00 إلى 20:00، ويومي الجمعة والسبت من 09:00 إلى 17:00)';

  @override
  String get helpHoursGbChildProtection =>
      '(يعمل من الاثنين إلى الجمعة من 10:00 إلى 16:00)';

  @override
  String get coachSelfHarmTitle => 'إذا كان طفلك قد يؤذي نفسه';

  @override
  String coachSelfHarmBody(String crisis, String emergency) {
    return 'خذ كل مؤشر على محمل الجدّ؛ فالإشارات إلى إيذاء النفس نادرًا ما تكون «من أجل لفت الانتباه» فقط. ابقَ هادئًا، واختر وقتًا هادئًا، واسأل طفلك مباشرة: «هل تفكّر في إيذاء نفسك؟» فالسؤال الصريح لا يغرس الفكرة، بل يُظهر لطفلك أن بإمكانه الحديث معك. صدّقه، وخذ مشاعره بجدية، واستعن بمختص في الصحة النفسية في أقرب وقت. عند الأزمة، $crisis. وإذا كان هناك خطر داهم ف$emergency.';
  }

  @override
  String get coachSelfHarmTip1 => 'ابقَ هادئًا واختر لحظة هادئة وخاصة.';

  @override
  String get coachSelfHarmTip2 =>
      'اسأل بشكل مباشر — فالأسئلة المفتوحة تشجّع على الصراحة.';

  @override
  String get coachSelfHarmTip3 => 'استمع دون إصدار أحكام أو التقليل من مشاعره.';

  @override
  String coachSelfHarmTip4(String emergency) {
    return 'إذا كان هناك خطر داهم فابقَ معه و$emergency.';
  }

  @override
  String get coachSelfHarmTip5 => 'تابع مع مرشد أو طبيب خلال أيام، لا أسابيع.';

  @override
  String get coachGroomingTitle => 'عندما يحاول شخص بالغ استغلال طفلك';

  @override
  String coachGroomingBody(String childProtection, String emergency) {
    return 'يمارس المستغلون الإلكترونيون الإغواء تدريجيًا: الإطراء ثم الهدايا ثم «الأسرار» ونقل المحادثة إلى قنوات خاصة. طفلك ضحية وليس المخطئ — لا تُلامه أبدًا على هذا التواصل. احتفظ بالأدلة: التقط لقطات شاشة ولا تحذف المحادثة. أبلغ عن الحساب واحظره، وإذا وُجدت تهديدات أو طلبات جنسية ف$childProtection أو تواصل مع الشرطة. أما إذا كان هناك خطر داهم ف$emergency.';
  }

  @override
  String get coachGroomingTip1 =>
      'اطمئن طفلك: «أنت لست في مشكلة — وسعيد أنك أخبرتني».';

  @override
  String get coachGroomingTip2 =>
      'احفظ لقطات الشاشة؛ لا تحذف المحادثات ولا تحظر قبل حفظ الأدلة.';

  @override
  String get coachGroomingTip3 => 'أبلغ عن الحساب إلى المنصة ثم احظره.';

  @override
  String get coachGroomingTip4 =>
      'انتبه للأسرارية والهدايا وطلبات الانتقال إلى تطبيقات خاصة.';

  @override
  String coachGroomingTip5(String childProtection, String emergency) {
    return 'إذا كانت الطلبات جنسية أو تهديدية ف$childProtection أو تواصل مع الشرطة. أما إذا كان هناك خطر داهم ف$emergency.';
  }

  @override
  String get coachCyberbullyingTitle => 'إذا كان طفلك يتعرض للتنمر الإلكتروني';

  @override
  String get coachCyberbullyingBody =>
      'استمع أولًا. فمصادرة الهاتف كرد فعل أول يعاقب الطفل ويغلق باب الحوار — والتنمر ليس خطأه. دعه يحكي القصة كاملة، وسجّل ما حدث بالتواريخ ولقطات الشاشة، ثم احظر المتنمر وأبلغ عنه معًا. إذا كان المتنمر من زملائه فتواصل مع المدرسة، والتهديدات المستمرة تُبلَّغ إلى المنصة وإلى الشرطة إذا كانت خطيرة.';

  @override
  String get coachCyberbullyingTip1 => 'استمع دون مقاطعة، واشكره لأنه أخبرك.';

  @override
  String get coachCyberbullyingTip2 =>
      'لا تسلب جهازه كخطوة أولى — فذلك يزيده عزلة.';

  @override
  String get coachCyberbullyingTip3 =>
      'وثّق كل شيء: لقطات الشاشة والتواريخ وأسماء المستخدمين.';

  @override
  String get coachCyberbullyingTip4 => 'احظر المتنمر وأبلغ عنه على المنصة.';

  @override
  String get coachCyberbullyingTip5 =>
      'تدخّل المدرسة عندما يكون الزملاء طرفًا في الأمر.';

  @override
  String get coachCyberbullyingOutboundTitle => 'إذا أرسل طفلك رسالة جارحة';

  @override
  String get coachCyberbullyingOutboundBody =>
      'ابدأ بالسؤال لا بالاتهام. قد تبدو الرسالة أسوأ خارج سياقها؛ فقد تكون مزاحًا بين أصدقاء، أو ردًّا على إساءة سبقتها، أو قسوة حقيقية. اقرأ المحادثة مع طفلك ودعه يشرح ما حدث قبلها. فإذا كان القصد هو الإيذاء، فقل له بوضوح إن هذا غير مقبول، وساعده على أن يدرك وقع كلماته على الطرف الآخر، واتفقا على طريقة لإصلاح الأمر: اعتذار، أو حذف الرسالة، أو الابتعاد عن المحادثة لبعض الوقت. أما سحب الهاتف كخطوة أولى فيعلّمه الإخفاء لا اللطف.';

  @override
  String get coachCyberbullyingOutboundTip1 =>
      'اختر وقتًا هادئًا وعلى انفراد، ولا تواجهه أمام الآخرين.';

  @override
  String get coachCyberbullyingOutboundTip2 =>
      'اسأله عمّا حدث قبل الرسالة واستمع إلى القصة كاملة.';

  @override
  String get coachCyberbullyingOutboundTip3 =>
      'انتقد التصرف لا الطفل: «تلك الرسالة جارحة»، لا «أنت متنمر».';

  @override
  String get coachCyberbullyingOutboundTip4 =>
      'ساعده على إصلاح الأمر: الاعتذار، أو حذف الرسالة، أو ترك المجموعة لبعض الوقت.';

  @override
  String get coachCyberbullyingOutboundTip5 =>
      'إذا تكرر الأمر أو كان الزملاء طرفًا فيه فتحدث مع المدرسة.';

  @override
  String get coachCyberbullyingUnknownTitle => 'رسالة جارحة في محادثة طفلك';

  @override
  String get coachCyberbullyingUnknownBody =>
      'لم يتمكن تطبيق أسرة من تأكيد كاتب هذه الرسالة، فلا تفترض شيئًا. افتح المحادثة مع طفلك واسأله عمّا حدث. فإذا كان هو من تلقّاها، فاستمع أولًا وذكّره بأن ذلك ليس خطأه، واحفظ لقطات الشاشة ثم احظرا المرسل وأبلغا عنه معًا. وإذا كان هو من كتبها، فاسأله عمّا دفعه إلى ذلك، وقل له بوضوح إن الكلمات الجارحة غير مقبولة، وساعده على إصلاح الأمر. وفي الحالتين ابقَ هادئًا؛ فسحب الهاتف كخطوة أولى يغلق باب الحوار.';

  @override
  String get coachCyberbullyingUnknownTip1 =>
      'اطّلعا على المحادثة معًا قبل أن تقرر أي شيء.';

  @override
  String get coachCyberbullyingUnknownTip2 =>
      'اطرح أسئلة مفتوحة: «ما الذي كان يحدث هنا؟»';

  @override
  String get coachCyberbullyingUnknownTip3 =>
      'إذا كان قد تلقّاها: استمع، واحفظ لقطات الشاشة، ثم احظر المرسل وأبلغ عنه.';

  @override
  String get coachCyberbullyingUnknownTip4 =>
      'إذا كان قد أرسلها: انتقد التصرف لا الطفل، وساعده على إصلاح الأمر.';

  @override
  String get coachCyberbullyingUnknownTip5 =>
      'أشرك المدرسة عندما يكون الزملاء طرفًا في الأمر.';

  @override
  String get coachSexualContentTitle => 'الحديث عن المحتوى الجنسي';

  @override
  String get coachSexualContentBody =>
      'أجب بصراحة مناسبة لعمره — فالأطفال الذين يجدون الإجابة في البيت يسألون الإنترنت أقل. اجعل الموضوع سلامة لا عيبًا: جسده وخصوصيته، وعدم إرسال صور لأنفسهم أبدًا. إذا تلقى محتوى غير مرغوب فابقَ هادئًا وركّز على من أرسله وحظره، لا على معاقبته لأنه رآه.';

  @override
  String get coachSexualContentTip1 =>
      'استخدم كلمات صحيحة وهادئة — فالخجل يصمت الأطفال.';

  @override
  String get coachSexualContentTip2 =>
      'اشرح أن الصور الخاصة لا يجوز إرسالها أو طلبها أبدًا.';

  @override
  String get coachSexualContentTip3 =>
      'اتفقا على قاعدة «أخبرني بلا أسئلة» عند استلام رسائل غريبة.';

  @override
  String get coachSexualContentTip4 =>
      'راجعا إعدادات الخصوصية واحظرا جهات الاتصال المجهولة معًا.';

  @override
  String get coachViolenceTitle => 'إذا شاهد طفلك محتوى عنيفًا أو شاركه';

  @override
  String get coachViolenceBody =>
      'كن فضوليًا لا غاضبًا. اسأل عمّا شاهده وكيف شعر تجاهه؛ فتكرار مشاهدة المحتوى العنيف أو التفاعل معه بحماس إشارة تستحق الفهم لا الحظر فقط. اشرح الفرق بين الخيال والأذى الحقيقي، وضع توقعات واضحة، وتحدث مع المدرسة إذا تعلق الأمر بزملاء أو مشاجرات.';

  @override
  String get coachViolenceTip1 => 'اسأل عمّا شاهده قبل أن تتفاعل.';

  @override
  String get coachViolenceTip2 => 'سمِّ المشاعر — الخوف أو الحماس أو الفضول.';

  @override
  String get coachViolenceTip3 => 'ضع قواعد واضحة بشأن مشاركة المواد العنيفة.';

  @override
  String get coachViolenceTip4 =>
      'أشرك المدرسة إذا كان أطفال آخرون طرفًا في الموضوع.';

  @override
  String get coachHateSpeechTitle => 'عندما يصادف طفلك خطاب الكراهية';

  @override
  String get coachHateSpeechBody =>
      'تعامل مع الشتائم وصور الكراهية الساخرة كفرصة للتعليم أيهما كان الهدف. اسألهم ما معنى هذه الكلمات وبمن تؤذي، واشرح قيم أسرتك بعبارات بسيطة. كثيرًا ما يكرر الأطفال ما يثير الضحك على الإنترنت — فامدحهم عندما يشكّون فيه، وأعد النظر في المجموعات التي يقضون فيها وقتهم.';

  @override
  String get coachHateSpeechTip1 => 'اسأل أولًا ما الذي تعنيه هذه الكلمات لهم.';

  @override
  String get coachHateSpeechTip2 =>
      'اشرح الأثر: فال«نكات» تؤذي أناسًا حقيقيين.';

  @override
  String get coachHateSpeechTip3 => 'اذكر قيم أسرتك بوضوح وثبات.';

  @override
  String get coachHateSpeechTip4 => 'راجع المجموعات والقنوات التي يتابعونها.';

  @override
  String get coachSocialConcernTitle => 'رسالة مقلقة — كيف تتصرف';

  @override
  String get coachSocialConcernBody =>
      'ابدأ بالفضول لا الاتهام. اختر لحظة هادئة، واذكر ما لاحظت دون نقله حرفيًا، واسأل أسئلة مفتوحة: «كيف تعرف هذا الشخص؟» فالاطمئنان القصير المتكرر أنفع من مواجهة كبيرة واحدة.';

  @override
  String get coachSocialConcernTip1 => 'اختر لحظة هادئة لا لحظة الغضب.';

  @override
  String get coachSocialConcernTip2 => 'صِف ما لاحظت لا الأحكام على أصدقائهم.';

  @override
  String get coachSocialConcernTip3 =>
      'اسأل أسئلة مفتوحة ودعهم يُكملون كلامهم.';

  @override
  String get coachSocialConcernTip4 =>
      'واظب على الاطمئنان باستمرار — فالحوارات الصغيرة أنفع من الكبيرة.';

  @override
  String get coachScreenTimeTitle => 'الاتفاق على حدود وقت الشاشة معًا';

  @override
  String get coachScreenTimeBody =>
      'قدّم الحدود كتعاون لا كعقاب: فهي تحمي النوم والواجبات والوقت العائلي — وليست حكمًا على التطبيقات التي يحبها طفلك. اتفقا على القواعد معًا ودوّنهما، وكن أنت القدوة في تطبيقها. وعند انتهاء الوقت، قدّم خيارات («الواجب أولًا ثم اللعب؟») بدل الإغلاق المفاجئ، واستخدم الدقائق الإضافية كتشجيع لا كعملة.';

  @override
  String get coachScreenTimeTip1 => 'ضع الحدود مع طفلك لا من أجله فقط.';

  @override
  String get coachScreenTimeTip2 =>
      'اشرح السبب: النوم والمدرسة والمزاج والوقت العائلي.';

  @override
  String get coachScreenTimeTip3 =>
      'نبّه قبل انتهاء الوقت — فالقطع المفاجئ يولّد الخلاف.';

  @override
  String get coachScreenTimeTip4 => 'كن قدوة في استخدامك أنت لهاتفك.';

  @override
  String get coachScreenTimeTip5 => 'راجعا الحدود معًا كل بضعة أسابيع.';

  @override
  String get coachGamingChatTitle => 'السلامة في محادثات الألعاب';

  @override
  String get coachGamingChatBody =>
      'الألعاب مجال اجتماعي — فالزملاء في الفريق يصيرون «أصدقاء» بسرعة، وليسوا جميعًا أطفالًا. تحدث عن القواعد نفسها المعمول بها على الإنترنت: لا معلومات شخصية، ولا انتقال إلى محادثات خاصة مع الغرباء، والحذر ممن يعرض هدايا أو «اختراقات». العب معه أحيانًا؛ فكونك زميل لعب يُبقي الحوار مفتوحًا.';

  @override
  String get coachGamingChatTip1 => 'اسأل مع من يلعبون وكيف تعرفوا إلى بعضهم.';

  @override
  String get coachGamingChatTip2 =>
      'اتفقا: لا اسم حقيقي ولا عنوان ولا مدرسة ولا صور في المحادثات.';

  @override
  String get coachGamingChatTip3 =>
      'اعتبرا عروض الهدايا وروابط الغش إنذارًا مبكرًا.';

  @override
  String get coachGamingChatTip4 => 'شاركه اللعب بين الحين والآخر.';

  @override
  String get coachDefaultTitle => 'محادثة أولى هادئة';

  @override
  String get coachDefaultBody =>
      'مهما كان موضوع التنبيه، فالمحادثة الأولى تحدد النبرة. ابقَ هادئًا، وكن صريحًا في أنك تحميهم، واسأل أسئلة مفتوحة عن شعورهم وبما حدث. الهدف طفل يُخبرك بما يجري — لا طفل يُخفي الأمر ببراعة أكبر.';

  @override
  String get coachDefaultTip1 => 'خذ نفسًا عميقًا قبل أن تبدأ — فالهدوء معدٍ.';

  @override
  String get coachDefaultTip2 => 'قل لماذا تهتم، لا القاعدة وحدها.';

  @override
  String get coachDefaultTip3 => 'اسأل أسئلة مفتوحة: ماذا حدث، وكيف تشعر.';

  @override
  String get coachDefaultTip4 => 'اختما بخطة يتفقان عليها معًا.';

  @override
  String languageAlwaysOn(String name) {
    return 'لغة $name مفعّلة دائمًا.';
  }

  @override
  String get p01PreviewChild1Name => 'ليلى';

  @override
  String get p01PreviewChild1Initial => 'ل';

  @override
  String get p01PreviewChild2Name => 'عمر';

  @override
  String get p01PreviewChild2Initial => 'ع';

  @override
  String get p01PreviewChild3Name => 'مريم';

  @override
  String get p01PreviewChild3Initial => 'م';

  @override
  String get p01PreviewChild4Name => 'زيد';

  @override
  String get p01PreviewChild4Initial => 'ز';

  @override
  String get notificationChannelAlertsName => 'التنبيهات';

  @override
  String get notificationChannelAlertsDesc =>
      'تنبيهات القفل ووقت الشاشة والسلامة من عائلتك';

  @override
  String get notificationChannelQuietName => 'التنبيهات الصامتة';

  @override
  String get notificationChannelQuietDesc =>
      'التنبيهات التي اخترت أن تصلك صامتة';

  @override
  String get privacyCopyEmailSubject => 'طلب نسخة من البيانات';

  @override
  String get tzCityUtc => 'UTC';

  @override
  String get tzCityDubai => 'دبي';

  @override
  String get tzCityRiyadh => 'الرياض';

  @override
  String get tzCityKuwait => 'الكويت';

  @override
  String get tzCityDoha => 'الدوحة';

  @override
  String get tzCityManama => 'المنامة';

  @override
  String get tzCityMuscat => 'مسقط';

  @override
  String get tzCityAmman => 'عمّان';

  @override
  String get tzCityCairo => 'القاهرة';

  @override
  String get tzCityLondon => 'لندن';

  @override
  String get tzCityBerlin => 'برلين';

  @override
  String get tzCityParis => 'باريس';

  @override
  String get tzCityIstanbul => 'إسطنبول';

  @override
  String get tzCityKarachi => 'كراتشي';

  @override
  String get tzCityMumbai => 'مومباي';

  @override
  String get tzCityJakarta => 'جاكرتا';

  @override
  String get tzCityKualaLumpur => 'كوالالمبور';

  @override
  String get tzCitySingapore => 'سنغافورة';

  @override
  String get tzCityTokyo => 'طوكيو';

  @override
  String get tzCityNewYork => 'نيويورك';

  @override
  String get tzCityChicago => 'شيكاغو';

  @override
  String get tzCityLosAngeles => 'لوس أنجلوس';

  @override
  String get tzCityBuenosAires => 'بوينس آيرس';

  @override
  String socialAlertContentCountTitle(int count, String app) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'محتوى يستدعي المراجعة في $app',
      many: 'محتوى يستدعي المراجعة في $app',
      few: 'محتوى يستدعي المراجعة في $app',
      two: 'محتوى يستدعي المراجعة في $app',
      one: 'محتوى يستدعي المراجعة في $app',
      zero: 'محتوى يستدعي المراجعة في $app',
    );
    return '$_temp0';
  }

  @override
  String socialAlertMoreContentPush(int count, String child, String app) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'محتوى آخر يستدعي المراجعة لدى $child في $app ($count)',
      many: 'محتوى آخر يستدعي المراجعة لدى $child في $app ($count)',
      few: 'محتوى آخر يستدعي المراجعة لدى $child في $app ($count)',
      two: 'محتوى آخر يستدعي المراجعة لدى $child في $app ($count)',
      one: 'محتوى آخر يستدعي المراجعة لدى $child في $app',
      zero: 'محتوى آخر يستدعي المراجعة لدى $child في $app ($count)',
    );
    return '$_temp0';
  }

  @override
  String socialAlertLatestContentAt(String time) {
    return 'آخر محتوى $time';
  }

  @override
  String get socialContextFlaggedContentLabel => 'المحتوى الذي أثار التنبيه';

  @override
  String get alertCategoryHelplineVisit => 'خدمات المساعدة والطوارئ';

  @override
  String get alertTitleHelplineVisit =>
      'محاولة الوصول إلى خدمة مساعدة أو طوارئ';

  @override
  String alertBodyHelplineVisit(String service) {
    return 'حاول هذا الجهاز الوصول إلى $service. قد يحدث ذلك في الخلفية، حتى إن لم يفتح أحد الصفحة. تبقى هذه الخدمة متاحة دائمًا.';
  }

  @override
  String get alertBodyHelplineVisitNoName =>
      'حاول هذا الجهاز الوصول إلى خدمة مساعدة أو طوارئ. قد يحدث ذلك في الخلفية، حتى إن لم يفتح أحد الصفحة. تبقى هذه الخدمة متاحة دائمًا.';

  @override
  String get usageArchiveTailLabel => 'قبل تحديث المنطقة الزمنية';

  @override
  String get setupMonitoringInAppSearchOnNote =>
      'مفعّل لهذا الطفل. يمكنك تغيير ذلك في أي وقت من «مراقبة التواصل».';

  @override
  String get setupMonitoringInAppSearchOffNote =>
      'متوقف لهذا الطفل. يمكنك تغيير ذلك في أي وقت من «مراقبة التواصل».';

  @override
  String get setupMonitoringInAppSearchLoading =>
      'جارٍ التحقق من الإعداد الحالي…';

  @override
  String get setupMonitoringInAppSearchLoadFailed =>
      'تعذّر تحميل إعداد البحث الحالي.';

  @override
  String get planTitle => 'باقة العائلة';

  @override
  String get planIntro => 'باقة واحدة تشمل جميع الأطفال والأجهزة في عائلتك.';

  @override
  String get planActive => 'باقة عائلتك مفعّلة.';

  @override
  String planRenewsOn(String date) {
    return 'تتجدد في $date';
  }

  @override
  String planEndsOn(String date) {
    return 'تنتهي في $date';
  }

  @override
  String get planAppStoreName => 'متجر App Store';

  @override
  String planGrace(String store) {
    return 'لم تنجح آخر عملية دفع. حدّث طريقة الدفع في $store قريبًا، وإلا فستتوقف الخدمة مؤقتًا ولن تعود أجهزة أطفالك محمية.';
  }

  @override
  String get planGraceCoParent =>
      'لم تنجح آخر عملية دفع لباقة عائلتك. اطلب من مدير العائلة تحديث طريقة الدفع قريبًا، وإلا فستتوقف الخدمة مؤقتًا ولن تعود أجهزة أطفالك محمية.';

  @override
  String planOnHold(String store) {
    return 'الخدمة متوقفة مؤقتًا لأن الدفع لم ينجح. أجهزة أطفالك غير محمية. حدّث طريقة الدفع في $store لتعود الخدمة. تبقى الأجهزة مقترنة.';
  }

  @override
  String get planOnHoldCoParent =>
      'الخدمة متوقفة مؤقتًا لأن عملية دفع لم تنجح. أجهزة أطفالك غير محمية. اطلب من مدير العائلة تحديث طريقة الدفع. تبقى الأجهزة مقترنة.';

  @override
  String planPaused(String store) {
    return 'الخدمة متوقفة مؤقتًا لأن الاشتراك موقوف مؤقتًا في $store. أجهزة أطفالك غير محمية. استأنف الاشتراك من هناك لتعود الخدمة.';
  }

  @override
  String get planPausedCoParent =>
      'الخدمة متوقفة مؤقتًا لأن الاشتراك موقوف مؤقتًا. أجهزة أطفالك غير محمية. اطلب من مدير العائلة استئناف الاشتراك.';

  @override
  String planPending(String store) {
    return 'لا تزال عملية الدفع قيد المعالجة في $store. تبدأ الباقة عند اكتمالها.';
  }

  @override
  String planEnding(String date) {
    return 'تنتهي باقة عائلتك في $date. بعد ذلك لن تعود أجهزة أطفالك محمية.';
  }

  @override
  String get planEnded => 'انتهت باقة عائلتك. أجهزة أطفالك غير محمية.';

  @override
  String get planNone => 'ليس لدى عائلتك باقة بعد.';

  @override
  String get planUnknown =>
      'لا يمكن لهذا الإصدار من التطبيق عرض باقتك. حدّث التطبيق.';

  @override
  String get planMonthly => 'شهري';

  @override
  String get planYearly => 'سنوي';

  @override
  String planPricePerMonth(String price) {
    return '$price في الشهر';
  }

  @override
  String planPricePerYear(String price) {
    return '$price في السنة';
  }

  @override
  String get planSubscribe => 'اشترك';

  @override
  String get planResubscribe => 'اشترك من جديد';

  @override
  String planAutoRenewNote(String store) {
    return 'يتجدد الاشتراك تلقائيًا حتى تلغيه. يمكنك الإلغاء في أي وقت من $store.';
  }

  @override
  String get planTermsLink => 'شروط الاستخدام';

  @override
  String get planPrivacyLink => 'سياسة الخصوصية';

  @override
  String get planRestore => 'استعادة المشتريات';

  @override
  String get planRestoreNone => 'لم نعثر على عملية شراء في حساب المتجر هذا.';

  @override
  String planManage(String store) {
    return 'إدارة الاشتراك في $store';
  }

  @override
  String get planUpdatePayment => 'تحديث طريقة الدفع';

  @override
  String planOtherStore(String store) {
    return 'تم شراء هذه الباقة من $store وتُدار من هناك.';
  }

  @override
  String get planOwnerOnly =>
      'مدير العائلة فقط يمكنه الاشتراك أو تغيير الباقة.';

  @override
  String get planConfirmEmail =>
      'أكّد بريدك الإلكتروني أولًا، ثم اشترك. لم يُخصم منك أي مبلغ.';

  @override
  String planStoreUnavailable(String store) {
    return 'يتعذّر الوصول إلى $store الآن. حاول مرة أخرى لاحقًا.';
  }

  @override
  String planPurchaseFailed(String store) {
    return 'لم تنجح العملية. إذا ظهرت لك عملية دفع في $store، فاضغط على «استعادة المشتريات».';
  }

  @override
  String get planConfirming =>
      'تم الدفع، وما زلنا نتحقّق منه. لا تدفع مرة أخرى.';

  @override
  String get planCheckAgain => 'تحقّق مرة أخرى';

  @override
  String get planOtherFamily => 'عملية الشراء هذه تخص حساب عائلة أخرى.';

  @override
  String get planLoadFailed => 'تعذّر تحميل باقتك.';

  @override
  String get commandResetPin => 'إعادة تعيين رمز PIN';

  @override
  String get statusUnconfirmed => 'لم يؤكده الجهاز';

  @override
  String resetPinTitle(String device) {
    return 'إعادة تعيين رمز PIN على $device';
  }

  @override
  String get resetPinIntro =>
      'اختر رمز PIN جديدًا للوالدين لاستخدامه على هاتف طفلك. سيُخبَر طفلك بأن الرمز أُعيد تعيينه، لكنه لن يراه.';

  @override
  String get resetPinNew => 'رمز PIN الجديد';

  @override
  String get showPin => 'إظهار رمز PIN';

  @override
  String get hidePin => 'إخفاء رمز PIN';

  @override
  String get resetPinRepeat => 'كرّر رمز PIN الجديد';

  @override
  String get resetPinRule => 'استخدم من 4 إلى 8 أرقام.';

  @override
  String get resetPinWeak => 'هذا الرمز سهل التخمين. اختر رمزًا آخر.';

  @override
  String get resetPinMismatch => 'الرمزان غير متطابقين.';

  @override
  String resetPinOpenIphone(String button) {
    return 'افتح تطبيق أسرة للأطفال على آيفون طفلك، ثم اضغط هنا على «$button».';
  }

  @override
  String get resetPinProof => 'أكّد هويتك';

  @override
  String get resetPinWrongProof =>
      'كلمة المرور أو الرمز غير صحيح. لم يتغيّر رمز PIN.';

  @override
  String get resetPinWaiting => 'أُرسل. بانتظار هاتف طفلك';

  @override
  String get resetPinWaitingDetail =>
      'يجب أن يكون الهاتف قيد التشغيل ومتصلًا بالإنترنت. ينتهي الطلب بعد 15 دقيقة.';

  @override
  String get resetPinChanged => 'تم تغيير رمز PIN';

  @override
  String resetPinStillOpen(String name) {
    return 'فُتح هاتف $name بالرمز القديم، وربما لا يزال مفتوحًا. يمكنك قفله الآن.';
  }

  @override
  String get resetPinLockNow => 'قفل الآن';

  @override
  String get resetPinNotDelivered => 'لم يصل إلى الهاتف';

  @override
  String get resetPinNotDeliveredDetail =>
      'لم يستلم هاتف طفلك الرمز الجديد في الوقت المحدد. ما زال الرمز القديم يعمل.';

  @override
  String get resetPinUnconfirmed => 'تعذّر تأكيد ما إذا كان رمز PIN قد تغيّر';

  @override
  String get resetPinUnconfirmedDetail =>
      'استلم هاتف طفلك الطلب، لكن لم يصل منه رد. جرّب الرمز الجديد عليه أولًا. إذا لم يعمل، فاستخدم الرمز القديم.';

  @override
  String get resetPinReplaced => 'استُبدل بطلب أحدث';

  @override
  String get resetPinUnknown => 'تعذّر التحقّق من النتيجة';

  @override
  String get resetPinCheckAgain => 'تحقّق مرة أخرى';

  @override
  String get resetPinNotSupported => 'غير مدعوم على هذا الجهاز بعد';

  @override
  String get resetPinCannotCheck =>
      'تعذّر التحقّق من هاتف طفلك. افتح تطبيق أسرة للأطفال عليه ثم حاول مرة أخرى.';

  @override
  String get resetPinNotPaired => 'لم يعد هاتف طفلك متصلًا. أعد إقرانه أولًا.';

  @override
  String waitAfterReset(String time) {
    return 'أُعيد تعيين التحقق بخطوتين لحسابك. لحماية عائلتك، لا يمكنك فعل ذلك قبل هذا الموعد: $time.';
  }

  @override
  String familyDeletionTitle(String time) {
    return 'ستُحذف عائلتك يوم $time';
  }

  @override
  String get familyDeletionMine =>
      'طُلب ذلك عبر الويب باستخدام كلمة مرورك. إن كنت لا تريد الحذف، فألغِه هنا.';

  @override
  String get familyDeletionByOwner =>
      'طلب مدير العائلة ذلك عبر الويب. إن لم تكن تتوقع ذلك، فتحدّث إلى مدير العائلة أو ألغِ الحذف هنا.';

  @override
  String familyDeletionOwnerOnly(String email) {
    return 'طلب مدير العائلة ذلك مرة أخرى عبر الويب. هذه المرة، لا يمكن لغير مدير العائلة إلغاء الحذف. إن كنت تعتقد أن مدير العائلة لم يطلب ذلك، فراسلنا على $email.';
  }

  @override
  String get familyDeletionCancel => 'إلغاء الحذف';

  @override
  String get familyDeletionCancelled => 'أُلغي الحذف';

  @override
  String get familyDeletionCancelledMine =>
      'لم يُحذف شيء. إن لم تكن أنت من طلب الحذف، فهناك من يعرف كلمة مرورك. اختر كلمة مرور جديدة الآن.';

  @override
  String get familyDeletionNothingDeleted => 'لم يُحذف شيء.';

  @override
  String get familyDeletionTooLate => 'لم يعد إلغاء الحذف ممكنًا';

  @override
  String get familyDeletionTooLateBody => 'بدأ الحذف أو اكتمل بالفعل.';

  @override
  String get familyDeletionEnded => 'أُوقف حذف العائلة';

  @override
  String get familyDeletionEndedBody =>
      'لم يُحذف شيء. إن كنت لا تزال تريد حذف العائلة، فاطلب رابطًا جديدًا.';

  @override
  String get familyDeletionEndedChanged =>
      'تغيّرت كلمة مرورك أو إحدى طرق تسجيل الدخول، لذلك أوقفنا الحذف. لم يُحذف شيء. إن كنت لا تزال تريد حذف العائلة، فاطلب رابطًا جديدًا.';

  @override
  String get familyDeletionEndedUsed =>
      'استُخدم حسابك في تطبيق أسرة، لذلك أوقفنا الحذف. لم يُحذف شيء. إن كنت لا تزال تريد حذف العائلة، فاطلب رابطًا جديدًا.';

  @override
  String get familyDeletionEndedFamily =>
      'تغيّر شيء في العائلة، لذلك أوقفنا الحذف. لم يُحذف شيء. إن كنت لا تزال تريد حذف العائلة، فاطلب رابطًا جديدًا.';

  @override
  String resetPinRecentChange(String time) {
    return 'تغيّرت كلمة مرورك أو رموز تسجيل الدخول مؤخرًا. لحماية عائلتك، يمكنك إعادة تعيين رمز PIN بعد $time.';
  }

  @override
  String resetPinLimit(String time) {
    return 'طلبات كثيرة لإعادة تعيين الرمز على هذا الجهاز. حاول مرة أخرى بعد $time.';
  }

  @override
  String get commandRefusedPinNotChanged =>
      'لم يتغيّر رمز PIN على هاتف طفلك. ما زال الرمز الحالي يعمل.';

  @override
  String get commandRefusedPinExpired =>
      'لم يتغيّر رمز PIN. تحقّق من التاريخ والوقت على هاتف طفلك، ثم حاول مرة أخرى.';

  @override
  String get alertTitleDevicePinReset => 'أُرسل طلب إعادة تعيين رمز PIN';

  @override
  String get alertTitleDevicePinResetRefused => 'رُفضت إعادة تعيين رمز PIN';

  @override
  String alertBodyDevicePinReset(String who, String device) {
    return 'أُرسل رمز PIN جديد إلى $device بطلب من $who. يتوقف الرمز القديم عن العمل عندما يستلم الهاتف الرمز الجديد.';
  }

  @override
  String alertBodyDevicePinResetRefused(String who, String device) {
    return 'رفض تطبيق أسرة طلبًا من $who لإعادة تعيين رمز PIN على $device، لأن كلمة المرور أو رموز تسجيل الدخول لذلك الحساب تغيّرت خلال آخر 24 ساعة.';
  }

  @override
  String get childNotAvailableYet => 'تطبيق أسرة غير متاح لهذا الطفل بعد.';

  @override
  String get childNoLongerAvailable => 'لم يعد تطبيق أسرة متاحًا لهذا الطفل.';

  @override
  String rulesDaysValue(String days, String value) {
    return '$days: $value';
  }

  @override
  String rulesTimeRange(String start, String end) {
    return 'من $start إلى $end';
  }

  @override
  String rulesNameAndTime(String name, String time) {
    return '$name، $time';
  }

  @override
  String get rulesNoSchoolDays => 'لم تُحدَّد أيام الدراسة';

  @override
  String rulesCategoriesBlocked(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count فئة محظورة',
      many: '$count فئة محظورة',
      few: '$count فئات محظورة',
      two: 'فئتان محظورتان',
      one: 'فئة واحدة محظورة',
      zero: 'لا فئات محظورة',
    );
    return '$_temp0';
  }

  @override
  String get rulesSafeSearchOn => 'البحث الآمن مفعّل';

  @override
  String get rulesSafeSearchOff => 'البحث الآمن غير مفعّل';

  @override
  String rulesAppsBlocked(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count تطبيق محظور',
      many: '$count تطبيقًا محظورًا',
      few: '$count تطبيقات محظورة',
      two: 'تطبيقان محظوران',
      one: 'تطبيق واحد محظور',
    );
    return '$_temp0';
  }

  @override
  String rulesAppsLimited(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count تطبيق بحد زمني',
      many: '$count تطبيقًا بحد زمني',
      few: '$count تطبيقات بحد زمني',
      two: 'تطبيقان بحد زمني',
      one: 'تطبيق واحد بحد زمني',
    );
    return '$_temp0';
  }

  @override
  String rulesAppsAlwaysAllowed(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count تطبيق مسموح دائمًا',
      many: '$count تطبيقًا مسموحًا دائمًا',
      few: '$count تطبيقات مسموحة دائمًا',
      two: 'تطبيقان مسموحان دائمًا',
      one: 'تطبيق واحد مسموح دائمًا',
    );
    return '$_temp0';
  }

  @override
  String get rulesAppsNone => 'لا تطبيقات محظورة ولا حدود زمنية';

  @override
  String get rulesRoutinesNone => 'لا يوجد روتين بعد';

  @override
  String rulesRoutinesMore(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'و$count أخرى',
      many: 'و$count أخرى',
      few: 'و$count أخرى',
      two: 'وروتينان آخران',
      one: 'وروتين آخر',
    );
    return '$_temp0';
  }

  @override
  String get alertsNeedsYou => 'بانتظارك';

  @override
  String get alertsNothingNeedsYou => 'لا شيء بانتظارك الآن';

  @override
  String alertsCountAtLeast(String count) {
    return '$count+';
  }

  @override
  String alertsDayAndTime(String day, String time) {
    return '$day، $time';
  }

  @override
  String get alertReviewPending => 'جارٍ تأكيد المراجعة…';

  @override
  String get alertReviewNewMessage =>
      'تم رصد رسالة أخرى. راجِعها لإزالة هذا التنبيه.';

  @override
  String get alertReviewSeeMessage => 'عرض الرسالة';

  @override
  String get alertReviewUpdated =>
      'تم تحديث هذا التنبيه. تحقّق منه مجددًا قبل تأكيد المراجعة.';

  @override
  String get alertReviewNotAllowed =>
      'حُفظت إجابتك. اطلب من مدير العائلة السماح لك بتأكيد مراجعة التنبيهات.';

  @override
  String get alertReviewOffline =>
      'تعذّر تأكيد المراجعة. تحقّق من اتصال الإنترنت ثم حاول مرة أخرى.';

  @override
  String get alertReviewRateLimited =>
      'طلبات كثيرة الآن. انتظر قليلًا ثم حاول مرة أخرى.';

  @override
  String get alertReviewFailed => 'تعذّر تأكيد المراجعة. حاول مرة أخرى.';

  @override
  String get alertReviewFailedAnswerSaved =>
      'حُفظت إجابتك. تعذّر تأكيد مراجعة هذا التنبيه. حاول مرة أخرى.';

  @override
  String get noConnectionStaysSignedIn =>
      'لن يُسجَّل خروجك من هذا الهاتف. يواصل تطبيق أسرة محاولة الاتصال.';

  @override
  String get signOutFailed =>
      'تعذّر تسجيل الخروج. تحقّق من اتصالك وحاول مرة أخرى.';

  @override
  String get insightsTimeByAppTitle => 'الوقت حسب التطبيق والفئة';

  @override
  String insightsLatest(String item) {
    return 'الأحدث: $item';
  }

  @override
  String insightsItemWithKind(String item, String kind) {
    return '$item ($kind)';
  }

  @override
  String insightsMostUsed(String app, String time) {
    return 'الأكثر استخدامًا: $app، $time';
  }

  @override
  String insightsCallsAndTextsCount(String calls, String texts) {
    return '$calls، $texts';
  }

  @override
  String get insightsHistoryRowNote =>
      'يومًا بيوم، مع المواقع التي تمت زيارتها';

  @override
  String removeNamedItem(String name) {
    return 'إزالة $name';
  }

  @override
  String insightsLastDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'آخر $count يوم',
      many: 'آخر $count يومًا',
      few: 'آخر $count أيام',
      two: 'آخر يومين',
      one: 'آخر يوم',
    );
    return '$_temp0';
  }

  @override
  String get quotedMaskDate => '[تاريخ]';

  @override
  String get quotedMaskNumber => '[رقم]';

  @override
  String get quotedMaskPhone => '[رقم هاتف]';

  @override
  String get quotedMaskEmail => '[بريد إلكتروني]';

  @override
  String pinOpenUntil(String time) {
    return 'مفتوح حتى $time';
  }

  @override
  String get pinOpenUntilParentLocks =>
      'مفتوح إلى أن يقفله أحد الوالدين من جديد';

  @override
  String get pinOpenedWithPin => 'فُتح برمز PIN للوالدين';

  @override
  String pinLockedAgainAt(String time) {
    return 'قُفل من جديد عند $time';
  }

  @override
  String pinLockNotConfirmed(String time) {
    return 'يُفترض أنه مقفل من جديد منذ $time. لم يتأكد ذلك بعد.';
  }

  @override
  String get alertTitleComputerZone =>
      'تم تغيير المنطقة الزمنية على هذا الكمبيوتر';

  @override
  String alertBodyComputerZone(String newZone, String oldZone) {
    return 'يعرض الكمبيوتر الآن توقيت $newZone. ما زال وقت النوم والحدود الزمنية حسب توقيت $oldZone. إذا انتقلت عائلتك إلى مكان آخر أو كانت في سفر، فاستخدم المنطقة الزمنية الجديدة. وإلا فاحتفظ بالقديمة.';
  }

  @override
  String alertTitleUpdateNotConfirmed(String computer) {
    return 'لم يصل تأكيد التحديث من $computer';
  }

  @override
  String get alertTitleUpdateNotConfirmedGeneric => 'لم يصل تأكيد التحديث';

  @override
  String alertBodyUpdateNotConfirmed(String computer) {
    return 'يجري تحديث تطبيق أسرة للأطفال على $computer، ولم يصل منه أي رد بعد. وإلى أن يصل الرد، قد لا يعمل عليه القفل أو تصفية المواقع أو زر الاستغاثة. إذا استمر ظهور هذه الرسالة، فأعد تشغيل الكمبيوتر.';
  }

  @override
  String computerZoneUse(String zone) {
    return 'استخدام توقيت $zone';
  }

  @override
  String computerZoneKeep(String zone) {
    return 'الاحتفاظ بتوقيت $zone';
  }

  @override
  String computerZoneKept(String newZone, String oldZone) {
    return 'تعرض ساعة هذا الكمبيوتر توقيت $newZone. أما وقت النوم والحدود الزمنية فتتبع توقيت $oldZone.';
  }

  @override
  String get alertTitlePinPaused =>
      'رمز PIN للوالدين متوقف مؤقتًا على هذا الكمبيوتر';

  @override
  String get alertBodyPinPaused =>
      'تعذّر على تطبيق أسرة للأطفال قراءة عدد محاولات إدخال رمز PIN للوالدين. ومن باب الاحتياط، لن يعمل الرمز إلا بعد ساعة. يمكنك فتح قفل الكمبيوتر من هاتفك في أي وقت.';

  @override
  String get authenticatorNeeded =>
      'تتطلب هذه الخطوة تطبيق مصادقة. أعدّه مرة واحدة، ثم ارجع إلى هنا.';

  @override
  String get resetPinAfterAuthenticator =>
      'يمكنك إعادة تعيين رمز PIN بعد 24 ساعة من إعداد تطبيق المصادقة.';

  @override
  String get alertTitleAfterRestore => 'يُرجى مراجعة إعدادات عائلتك';

  @override
  String alertBodyAfterRestoreCheckSettings(String from, String to) {
    return 'اضطررنا إلى استعادة بيانات تطبيق أسرة من نسخة احتياطية. قد تكون التغييرات التي أُجريت بين يوم $from ويوم $to مفقودة. يُرجى مراجعة ما يلي:';
  }

  @override
  String get alertAfterRestoreRules =>
      'القواعد والحدود الزمنية والمواقع المحظورة: هل كل شيء كما ضبطته؟';

  @override
  String get alertAfterRestoreNotifications =>
      'الإشعارات وفحص الرسائل: هل فُعّلت التنبيهات المناسبة للأشخاص المناسبين؟';

  @override
  String get alertAfterRestoreBirthDates =>
      'تواريخ الميلاد: هل ما زالت صحيحة لكل طفل؟';

  @override
  String get alertAfterRestoreDevices =>
      'الأجهزة: إذا أقرنت جهازًا خلال تلك الفترة، فأقرنه مرة أخرى. افتح صفحة طفلك واضغط على «إقران جهاز».';

  @override
  String alertAfterRestoreTime(String time, String zone) {
    return '$time بتوقيت $zone';
  }

  @override
  String get alertAfterRestoreButton => 'مراجعة الإعدادات';

  @override
  String deleteAccountStillBilled(String store) {
    return 'حذف حسابك لا يلغي اشتراكك. ألغِه أولًا من $store، وإلا فسيستمر خصم المبالغ منك.';
  }

  @override
  String trialSignupTitle(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: '$days يوم مجانًا',
      many: '$days يومًا مجانًا',
      few: '$days أيام مجانًا',
      two: 'يومان مجانًا',
      one: 'يوم واحد مجانًا',
    );
    return '$_temp0';
  }

  @override
  String get trialSignupStart =>
      'تبدأ الأيام المجانية عندما تؤكد بريدك الإلكتروني. لا تحتاج إلى طريقة دفع، ولن يُخصم أي مبلغ تلقائيًا. يمكنك الاشتراك في أي وقت.';

  @override
  String trialSignupPrice(String month, String year) {
    return 'بعد الأيام المجانية، سعر الاشتراك $month في الشهر أو $year في السنة.';
  }

  @override
  String trialSignupPriceLater(String store) {
    return 'يعرض لك $store السعر قبل أن تشترك.';
  }

  @override
  String get trialSignupEnd =>
      'إذا لم تشترك، فستتوقف الخدمة مؤقتًا بعد الأيام المجانية ولن تعود أجهزة أطفالك محمية.';

  @override
  String get trialActive => 'الفترة المجانية جارية.';

  @override
  String trialDaysLeft(int days, String date) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'بقي $days يوم. تنتهي الفترة المجانية في $date.',
      many: 'بقي $days يومًا. تنتهي الفترة المجانية في $date.',
      few: 'بقيت $days أيام. تنتهي الفترة المجانية في $date.',
      two: 'بقي يومان. تنتهي الفترة المجانية في $date.',
      one: 'بقي يوم واحد. تنتهي الفترة المجانية في $date.',
    );
    return '$_temp0';
  }

  @override
  String get trialNoCharge =>
      'لن يُخصم أي مبلغ تلقائيًا. من دون اشتراك، تتوقف الخدمة مؤقتًا بعد الفترة المجانية ولن تعود أجهزة أطفالك محمية.';

  @override
  String trialLostDays(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'إذا اشتركت الآن، فستدفع اليوم وتخسر $days يوم مجاني متبقٍ.',
      many: 'إذا اشتركت الآن، فستدفع اليوم وتخسر $days يومًا مجانيًا متبقيًا.',
      few: 'إذا اشتركت الآن، فستدفع اليوم وتخسر $days أيام مجانية متبقية.',
      two: 'إذا اشتركت الآن، فستدفع اليوم وتخسر اليومين المجانيين المتبقيين.',
      one: 'إذا اشتركت الآن، فستدفع اليوم وتخسر يومك المجاني الأخير.',
    );
    return '$_temp0';
  }

  @override
  String trialEnding(String date) {
    return 'تنتهي الفترة المجانية في $date. من دون اشتراك، لن تعود أجهزة أطفالك محمية بعد ذلك.';
  }

  @override
  String get trialEnded =>
      'انتهت الفترة المجانية. يلزم اشتراك لحماية أجهزة أطفالك.';

  @override
  String get pairNeedsPlan => 'لربط أول جهاز، تحتاج عائلتك إلى اشتراك.';

  @override
  String planFinalPrice(String store) {
    return 'يعرض لك $store السعر النهائي مع أي ضريبة قبل أن تدفع.';
  }
}
