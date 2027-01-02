// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Turkish (`tr`).
class AppLocalizationsTr extends AppLocalizations {
  AppLocalizationsTr([String locale = 'tr']) : super(locale);

  @override
  String get appName => 'OSRA';

  @override
  String get deleteAccountTitle => 'Hesabı sil';

  @override
  String get deleteAccountFamilyWarning =>
      'Bu işlem tüm ailenizi siler: her çocuk, her cihaz ve diğer tüm ebeveynler. Bu işlem geri alınamaz.';

  @override
  String get deleteAccountSelfWarning =>
      'Bu işlem hesabınızı siler ve oturumunuzu kapatır. Aile ve çocuklar kalır.';

  @override
  String get deleteAccountFamilyStopsTitle => 'Neler silinir';

  @override
  String get deleteAccountFamilyStopsData =>
      'Her çocuğun verileri: konum geçmişi, uygulama ve web etkinliği ile sohbet taramaları.';

  @override
  String get deleteAccountFamilyStopsDevices =>
      'Eşleştirilmiş her cihazın bağlantısı kaldırılır ve izleme durur.';

  @override
  String get deleteAccountFamilyStopsParents =>
      'Sizinki de dahil olmak üzere her ebeveynin hesabı.';

  @override
  String get deleteAccountSelfStopsTitle => 'Neler silinir';

  @override
  String get deleteAccountSelfStopsAccount =>
      'Hesabınız ve giriş bilgileriniz. Aile siz olmadan çalışmaya devam eder.';

  @override
  String get deleteAccountSelfStopsFamilyKept =>
      'Çocuklar ailenin diğer üyeleri tarafından izlenmeye devam eder.';

  @override
  String deleteAccountTypeEmail(String email) {
    return 'Onaylamak için e-postanızı yazın: $email';
  }

  @override
  String get deleteAccountTypeHint => 'Silme işlemi geri alınamaz.';

  @override
  String get deleteAccountSubmit => 'Hesabı sil';

  @override
  String get deleteAccountBusy => 'Siliniyor…';

  @override
  String get deleteAccountPasswordRequired =>
      'Şifrenizi girin. Hesap tek başına bir kodla silinemez.';

  @override
  String get deleteAccountReauthFailed =>
      'Şifre veya kod kabul edilmedi. Hiçbir şey silinmedi.';

  @override
  String get deleteAccountConsentHeld =>
      'Başka bir ailedeki bir çocuk için onay kayıtlarınız bulunduğundan bu hesap henüz silinemez.';

  @override
  String get deleteAccountOnlyOwner => 'Aileyi yalnızca aile sahibi silebilir.';

  @override
  String get deleteAccountOwnerMustUseFamily =>
      'Bu hesap ailenin sahibidir; bunun yerine aile silme seçeneğini kullanın.';

  @override
  String get deleteAccountLoadFailed =>
      'Aileniz yüklenemedi. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String get deleteAccountFailed =>
      'Hesabınız silinemedi. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String get cancel => 'İptal';

  @override
  String get save => 'Kaydet';

  @override
  String get add => 'Ekle';

  @override
  String get continueLabel => 'Devam et';

  @override
  String get close => 'Kapat';

  @override
  String get tryAgain => 'Tekrar dene';

  @override
  String get retry => 'Tekrar dene';

  @override
  String get dismiss => 'Kapat';

  @override
  String get system => 'Sistem';

  @override
  String get light => 'Açık';

  @override
  String get dark => 'Koyu';

  @override
  String get english => 'İngilizce';

  @override
  String get arabic => 'العربية';

  @override
  String get unknown => 'Bilinmiyor';

  @override
  String get never => 'hiç';

  @override
  String get timeUnknown => 'zaman bilinmiyor';

  @override
  String get saving => 'Kaydediliyor…';

  @override
  String minutesShort(int minutes) {
    return '$minutes dk';
  }

  @override
  String get appTagline => 'OSRA — aileniz için ebeveyn denetimi';

  @override
  String get serverLabel => 'Sunucu';

  @override
  String get serverHint => 'http://sunucu:port';

  @override
  String serverShown(String url) {
    return 'Sunucu: $url';
  }

  @override
  String get invalidServer =>
      'Geçerli bir sunucu girin, örn. http://192.168.1.5:3000';

  @override
  String get emailLabel => 'E-posta';

  @override
  String get passwordLabel => 'Şifre';

  @override
  String get accountPasswordLabel => 'OSRA hesap şifresi';

  @override
  String get accountPasswordNotPin => 'Ebeveyn PIN\'i değil.';

  @override
  String get mfaLoginStepTitle => '6 haneli kodunuzu girin';

  @override
  String get mfaLoginStepBody =>
      'Bu hesapta iki adımlı doğrulama açık. Kimlik doğrulayıcı uygulamanızı açın ve OSRA için gösterilen kodu girin.';

  @override
  String get mfaLoginVerify => 'Doğrula';

  @override
  String get mfaLoginBack => 'Farklı bir hesap kullan';

  @override
  String get mfaLoginCodeWrong =>
      'Bu kod kabul edilmedi. Uygulamanızdaki en yeni kodu girin.';

  @override
  String get signIn => 'Giriş yap';

  @override
  String get createAccount => 'Hesap oluştur';

  @override
  String get consentRequired =>
      'Hesap oluşturmak için lütfen bu kutuyu işaretleyin.';

  @override
  String get familyNameLabel => 'Aile adı';

  @override
  String get yourNameLabel => 'Adınız';

  @override
  String get regionLabel => 'Bölge';

  @override
  String get regionUS => 'Amerika Birleşik Devletleri';

  @override
  String get regionEU => 'Avrupa Birliği';

  @override
  String get regionUK => 'Birleşik Krallık';

  @override
  String get regionOther => 'Diğer';

  @override
  String get register => 'Kayıt ol';

  @override
  String get registerFieldsHint =>
      'Yukarıdaki e-posta ve şifreyi kullanır. Şifre en az 12 karakter olmalıdır.';

  @override
  String get registerPasswordTooShort =>
      'Şifre çok kısa. En az 12 karakter kullanın.';

  @override
  String get registerNamesRequired => 'Adınızı ve bir aile adı girin.';

  @override
  String get registerEmailTaken =>
      'Bu e-posta ile zaten bir hesap var. Giriş yapın veya başka bir e-posta kullanın.';

  @override
  String get authEmailInvalid => 'Geçerli bir e-posta adresi girin.';

  @override
  String get authFieldsInvalid =>
      'Bazı bilgiler kabul edilmedi. Formu kontrol edip tekrar deneyin.';

  @override
  String get familyMapTooltip => 'Aile haritası';

  @override
  String get alertsTooltip => 'Uyarılar';

  @override
  String get familyMembersMenu => 'Aile üyeleri';

  @override
  String get appearanceMenu => 'Görünüm';

  @override
  String get digestPreferencesMenu => 'Özet tercihleri';

  @override
  String get settingsTitle => 'Ayarlar';

  @override
  String get settingsGroupLanguage => 'Dil ve görünüm';

  @override
  String get settingsGroupSecurity => 'Güvenlik';

  @override
  String get settingsGroupAccount => 'Hesap';

  @override
  String get settingsSignOut => 'Çıkış yap';

  @override
  String get settingsSignOutAll => 'Tüm cihazlardan çıkış yap';

  @override
  String get settingsValueOn => 'Açık';

  @override
  String get settingsValueOff => 'Kapalı';

  @override
  String get settingsSignOutAllTitle => 'Tüm cihazlardan çıkış yapılsın mı?';

  @override
  String get settingsSignOutAllBody =>
      'Bu cihaz dahil olmak üzere hesabınızı kullanan her cihazda yeniden giriş yapmanız gerekir.';

  @override
  String get settingsSignOutAllConfirm => 'Her yerden çıkış yap';

  @override
  String get settingsSecurityCardTitle =>
      'Hesabınızı güvenceye almayı tamamlayın';

  @override
  String get settingsSecurityCardLine => 'İki adımlı doğrulama kapalı';

  @override
  String get settingsSecurityCardButton => 'Aç';

  @override
  String get settingsTimeZone => 'Saat dilimi';

  @override
  String get signOutTooltip => 'Çıkış yap';

  @override
  String get familyLoadFailed =>
      'Aileniz yüklenemedi. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String get noChildrenYet => 'Henüz çocuk yok — \"Çocuk ekle\"ye dokunun';

  @override
  String get addChild => 'Çocuk ekle';

  @override
  String get statusOnline => 'çevrimiçi';

  @override
  String get statusOffline => 'çevrimdışı';

  @override
  String get noLocationYet => 'Henüz konum yok';

  @override
  String childLocationAtPlace(String place) {
    return '$place konumunda';
  }

  @override
  String childLocationNearPlace(String place) {
    return '$place yakınında';
  }

  @override
  String get screenTime => 'Ekran Süresi';

  @override
  String screenTimeValue(int minutes, int limit) {
    String _temp0 = intl.Intl.pluralLogic(
      limit,
      locale: localeName,
      other: '$limit dk',
      zero: '— dk',
    );
    return '$minutes / $_temp0';
  }

  @override
  String liveActivityToday(String app, int minutes) {
    return '$app · bugün $minutes dk';
  }

  @override
  String wellbeingScore(int score) {
    return 'Dijital denge $score/100';
  }

  @override
  String get wellbeingUsage => 'kullanım';

  @override
  String get wellbeingSocial => 'sosyal';

  @override
  String get wellbeingSafety => 'güvenlik';

  @override
  String get paused => 'Duraklatıldı';

  @override
  String get internet => 'İnternet';

  @override
  String get internetPausing => 'İnternet duraklatılıyor…';

  @override
  String get internetResuming => 'İnternet yeniden açılıyor…';

  @override
  String get internetPauseConfirmed => 'İnternet duraklatıldı';

  @override
  String get internetResumeConfirmed => 'İnternet yeniden açıldı';

  @override
  String get internetPausePartial => 'Bazı cihazlarda internet duraklatıldı';

  @override
  String get internetResumePartial => 'Bazı cihazlarda internet yeniden açıldı';

  @override
  String get internetPauseUnconfirmed => 'Duraklatma onaylanmadı';

  @override
  String get internetResumeUnconfirmed => 'Yeniden açma onaylanmadı';

  @override
  String get internetConfirmAll => 'Tüm cihazlar onayladı';

  @override
  String internetConfirmCount(int done, int total) {
    return 'Onaylayan cihaz sayısı: $done / $total';
  }

  @override
  String internetExcluded(String device) {
    return '$device bu isteğe dahil değil';
  }

  @override
  String internetUnavailable(String device) {
    return '$device henüz onaylamadı';
  }

  @override
  String internetWaitingOn(String device) {
    return '$device cihazından onay bekleniyor';
  }

  @override
  String internetNotConfirmed(String device) {
    return '$device onaylamadı';
  }

  @override
  String pauseInternetTitle(String name) {
    return '$name için internet duraklatılsın mı?';
  }

  @override
  String resumeInternetTitle(String name) {
    return '$name için internet devam ettirilsin mi?';
  }

  @override
  String get pauseInternetBody =>
      'İnternet gerektiren siteler ve uygulamalar, siz devam ettirene kadar çalışmaz. Telefon ve tabletlerde “Her zaman izinli” listenizdeki uygulamalar çalışmaya devam eder. iPhone ve iPad\'de, Telefon dışındaki diğer tüm uygulamalar da kapanır.';

  @override
  String get internetRetryPause => 'Duraklatmayı tüm cihazlara tekrar gönder';

  @override
  String get internetRetryResume =>
      'Yeniden açmayı tüm cihazlara tekrar gönder';

  @override
  String get internetRetryPauseSentence =>
      'Duraklatmayı tüm cihazlara tekrar gönder.';

  @override
  String get internetRetryResumeSentence =>
      'Yeniden açmayı tüm cihazlara tekrar gönder.';

  @override
  String get resumeInternetBody =>
      'Kayıtlı uygulama ve site kuralları geçerli kalır.';

  @override
  String get pause => 'Duraklat';

  @override
  String get resume => 'Devam ettir';

  @override
  String get internetChangeFailed =>
      'İnternet erişimi değiştirilemedi. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String get parentalConsent => 'Ebeveyn onayı';

  @override
  String get childDetails => 'Çocuk bilgileri';

  @override
  String get consentNotice =>
      'Çocuk eklemeden önce ebeveyni veya velisi olduğunuzu doğrulamamız gerekir.';

  @override
  String get consentMethodLabel => 'Onay yöntemi';

  @override
  String get jurisdictionLabel => 'Aileniz nerede yaşıyor?';

  @override
  String get childNameLabel => 'Çocuğun adı';

  @override
  String get birthDateLabel => 'Doğum tarihi';

  @override
  String get birthDateHelp => 'OSRA\'nın yaş kuralları bu tarihi kullanır.';

  @override
  String get birthDateRequired =>
      'Çocuğunuzun doğum tarihini seçin. OSRA, 18 yaşından küçük çocuklar içindir.';

  @override
  String get birthDateMissing => 'Doğum tarihi eksik';

  @override
  String get childFallback => 'Çocuk';

  @override
  String get tabOverview => 'Genel Bakış';

  @override
  String get tabApps => 'Uygulamalar';

  @override
  String get tabSocial => 'Sosyal';

  @override
  String get tabLocation => 'Konum';

  @override
  String get tabAlerts => 'Uyarılar';

  @override
  String get reportsTooltip => 'Raporlar';

  @override
  String get searchSafetyTooltip => 'Arama ve web güvenliği';

  @override
  String get editRules => 'Kuralları düzenle';

  @override
  String bornOn(String date) {
    return 'Doğum tarihi: $date';
  }

  @override
  String get socialMonitoringTitle => 'Sosyal izleme';

  @override
  String get devices => 'Cihazlar';

  @override
  String get pairADevice => 'Cihaz eşleştir';

  @override
  String get noDevicesRegistered => 'Kayıtlı cihaz yok';

  @override
  String get renameDevice => 'Cihazı yeniden adlandır';

  @override
  String get renameDeviceTitle => 'Cihazı yeniden adlandır';

  @override
  String get deviceNameLabel => 'Cihaz adı';

  @override
  String get deviceNameHint => 'örn. Okul telefonu';

  @override
  String get deviceNameHelper =>
      'Bu adı yalnızca siz ve diğer ebeveyn görürsünüz.';

  @override
  String deviceNameUseModel(String model) {
    return 'Model adını kullan ($model)';
  }

  @override
  String get deviceNameEmpty => 'Cihaz için bir ad girin.';

  @override
  String deviceNameTooLong(int max) {
    return 'En fazla $max karakter kullanın.';
  }

  @override
  String get renameDeviceSuccess => 'Cihaz yeniden adlandırıldı';

  @override
  String get renameDeviceFailed =>
      'Cihaz yeniden adlandırılamadı. İnternet bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String get removeDevice => 'Cihazı kaldır';

  @override
  String removeDeviceConfirmTitle(String device) {
    return '$device kaldırılsın mı?';
  }

  @override
  String get removeDeviceConfirmBody =>
      'Bu telefonun koruması durdurulacak. Tekrar kullanmak için yeniden eşleştirmeniz gerekir.';

  @override
  String removeDeviceSuccess(String device) {
    return '$device kaldırıldı.';
  }

  @override
  String get removeDeviceFailed =>
      'Cihaz kaldırılamadı. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String lastSeenLabel(String time) {
    return 'Son görülme: $time';
  }

  @override
  String get deliveryStatus => 'İletim durumu';

  @override
  String get ring => 'Çaldır';

  @override
  String get lock => 'Kilitle';

  @override
  String get unlock => 'Kilidi aç';

  @override
  String get pauseNet => 'Ağı duraklat';

  @override
  String get resumeNet => 'Ağı aç';

  @override
  String get checkingCommandDelivery => 'Komut iletimi kontrol ediliyor…';

  @override
  String get commandDeliveryUnavailable => 'Komut iletimi kullanılamıyor';

  @override
  String get noCommandsYet => 'Henüz komut yok';

  @override
  String latestCommand(String type, String status, String time) {
    return 'Son komut: $type · $status · $time';
  }

  @override
  String get bonusTime => 'Ek süre';

  @override
  String get extraScreenTimeToday => 'Yalnızca bugün için ek ekran süresi';

  @override
  String bonusGranted(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: 'Bugün +$minutes ek dakika verildi',
      one: 'Bugün +1 ek dakika verildi',
    );
    return '$_temp0';
  }

  @override
  String get bonusFailed =>
      'Ek süre eklenemedi. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String get windDown => 'Uyku hazırlığı';

  @override
  String get windDownBody =>
      'Cihaz hafif bir uyku vakti uyarısı gösterir, ardından kilitlenir.';

  @override
  String get windDownSubtitle => 'Hafif uyarı, ardından ekran kilitlenir';

  @override
  String windDownConfirm(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: 'Cihazın ekranı $minutes dakika içinde kilitlenecek',
      one: 'Cihazın ekranı 1 dakika içinde kilitlenecek',
    );
    return '$_temp0';
  }

  @override
  String get windDownFailed =>
      'Uyku hazırlığı başlatılamadı. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String commandQueued(String command, String device) {
    return '$device için \"$command\" sıraya alındı — cihaz henüz onaylamadı.';
  }

  @override
  String netQueued(String action, String device) {
    return '$device için \"$action\" sıraya alındı — cihaz henüz onaylamadı.';
  }

  @override
  String get commandFailed =>
      'Komut gönderilemedi. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String commandErrorForbidden(String command, String device) {
    return '$device cihazına \"$command\" gönderme izniniz yok. Aile sahibi size erişim verebilir.';
  }

  @override
  String commandErrorRateLimited(String command, String device) {
    return '$device cihazına \"$command\" gönderilemedi: şu anda çok fazla istek var. Bir dakika sonra tekrar deneyin.';
  }

  @override
  String commandErrorConsentWithdrawn(String command, String device) {
    return '$device cihazına \"$command\" gönderilemedi: bu çocuk için etkin onay yok, bu nedenle izleme duraklatıldı. Nedenini görmek için çocuğun sayfasından Ebeveyn onayı bölümünü açın.';
  }

  @override
  String commandErrorJurisdictionMismatch(String command, String device) {
    return '$device cihazına \"$command\" gönderilemedi: bu çocuğun onayı ailenizinkinden farklı bir bölge için verilmiş, bu nedenle izleme duraklatıldı. Ayrıntılar için çocuğun sayfasından Ebeveyn onayı bölümünü açın.';
  }

  @override
  String commandRefusedBackgroundLocation(String command, String device) {
    return '$device cihazına \"$command\" gönderilemedi. Bu cihazda konum \"Her zaman izin ver\" olarak ayarlı değil. Konum Bul ve yer uyarılarının çalışması için $device cihazında OSRA Kids\'i açıp izin verin.';
  }

  @override
  String commandRefusedLocationPermission(String command, String device) {
    return '$device cihazına \"$command\" gönderilemedi: cihazda konum izni yok. Çocuğunuzdan OSRA Kids uygulamasını açıp konum izni vermesini isteyin.';
  }

  @override
  String get commandRefusedLockScreen =>
      'Çocuğunuzun cihazında kilit etkin tutulamıyor: o cihazda OSRA Kids erişilebilirlik hizmetini açın.';

  @override
  String get commandRefusedLockScreenIos =>
      'Çocuğunuzun iPhone\'unda OSRA Kids\'i açın ve Ekran Süresi\'ne erişim izni verin.';

  @override
  String get commandRefusedLockScreenUnknownDevice =>
      'Çocuğunuzun cihazında OSRA Kids\'i açın ve izin adımlarını tamamlayın.';

  @override
  String get commandRefusedWebFilter =>
      'Çocuğunuzun cihazında web filtresi kurulu olmadığından internet duraklatılmadı.';

  @override
  String get commandRefusedWebFilterStart =>
      'Çocuğunuzun cihazında internet duraklatma başlatılamadı. O cihazda OSRA Kids uygulamasını açıp tekrar deneyin.';

  @override
  String get commandRefusedUnsupportedCommand =>
      'Bu komut için çocuğunuzun cihazında daha yeni bir OSRA Kids sürümü gerekiyor.';

  @override
  String commandRefusedNotSupported(String command, String device) {
    return '$device cihazında \"$command\" kullanılamıyor: bu cihaz veya uygulama sürümü bunu desteklemediğinden hiçbir şey gönderilmedi.';
  }

  @override
  String get commandRefusedInvalidPayload =>
      'Cihaz bu komutun ayarlarını reddetti.';

  @override
  String get rulesBehindHint => 'Telefon bu değişikliği henüz almadı.';

  @override
  String get rulesWaitingFirstApply =>
      'Telefonun kuralları uygulaması bekleniyor.';

  @override
  String get rulesLoadFailed =>
      'Kurallar yüklenemedi. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String get noPerAppRules => 'Uygulamaya özel kural yok';

  @override
  String get appActionBlock => 'Engelle';

  @override
  String get appActionTimeLimit => 'Süre sınırı';

  @override
  String get appActionAllow => 'İzin ver';

  @override
  String get locationLoadFailed =>
      'Konum yüklenemedi. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String get noLocationReported => 'Henüz konum bildirilmedi';

  @override
  String accuracyLabel(int meters, String time) {
    return 'Doğruluk ±$meters m · $time';
  }

  @override
  String accuracyShort(int meters) {
    return '±$meters m';
  }

  @override
  String get mapPreview => 'Harita önizlemesi';

  @override
  String get mapLoadFailed => 'Harita yüklenemedi.';

  @override
  String get locationHistoryLoadFailed =>
      'Konum geçmişi yüklenemedi. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String get noLocationHistoryToday => 'Bugün için konum geçmişi yok';

  @override
  String get todaysRoute => 'Bugünün rotası';

  @override
  String get back15Tooltip => '15 dk geri';

  @override
  String get forward15Tooltip => '15 dk ileri';

  @override
  String get accuracyUnknown => 'doğruluk bilinmiyor';

  @override
  String get readPermissionRequired =>
      'Aile sahibiniz size buna erişim verebilir.';

  @override
  String get readErrorConsentMissing =>
      'Bu değişiklik kaydedilmedi: bu çocuk için etkin onay yok, bu nedenle izleme duraklatıldı. Nedenini görmek için çocuğun sayfasından Ebeveyn onayı bölümünü açın.';

  @override
  String get readErrorConsentRegion =>
      'Bu değişiklik kaydedilmedi: bu çocuğun onayı ailenizinkinden farklı bir bölge için verilmiş. Ayrıntılar için çocuğun sayfasından Ebeveyn onayı bölümünü açın.';

  @override
  String addChildConsentRegion(String region) {
    return 'Onay bölgesi ailenizin bölgesiyle ($region) eşleşmelidir. $region seçeneğini belirleyip tekrar deneyin.';
  }

  @override
  String get p04WhatWeCollect => 'Neleri topluyoruz';

  @override
  String get p04GuardianConfirm => 'Bu çocuğun ebeveyni veya yasal velisiyim.';

  @override
  String get p04GuardianRequired =>
      'Bu çocuğun ebeveyni veya velisi olduğunuzu onaylamak için kutuyu işaretleyin.';

  @override
  String get editBirthDateTitle => 'Doğum tarihini düzelt';

  @override
  String get editBirthDateNote =>
      'OSRA\'nın yaş kuralları bu tarihi kullanır; değişiklik bazı özellikleri açabilir veya kapatabilir. OSRA bu değişikliğin kaydını tutar.';

  @override
  String editBirthDateLocked(String email) {
    return 'Bu doğum tarihi buradan değiştirilemez. Yardım için $email adresine yazın.';
  }

  @override
  String get editBirthDateWouldEnd =>
      'Bu tarih bu çocuk için OSRA’yı sona erdirirdi, bu yüzden kaydedilmedi. Tarihi kontrol edin. Yalnızca aile sahibi onaylayabilir.';

  @override
  String get endOsraTitle => 'Bu tarih doğru mu?';

  @override
  String endOsraBody(String date, String child) {
    return '$date doğum tarihiyle OSRA $child için sona erer. Kurallar, Kilit, konum, uyarılar ve SOS durur. Eski tarihi uygulamada geri getiremezsiniz.';
  }

  @override
  String get endOsraZoneTitle => 'Bu saat dilimi doğru mu?';

  @override
  String endOsraZoneBody(String zone, String children) {
    return '$zone saat dilimiyle OSRA şu çocuklar için sona erer: $children. Kurallar, Kilit, konum, uyarılar ve SOS durur.';
  }

  @override
  String endOsraConfirmChild(String child) {
    return 'OSRA\'yı sonlandır: $child';
  }

  @override
  String get endOsraConfirmChildren => 'Bu çocuklar için OSRA\'yı sonlandır';

  @override
  String get alertTitleTimeZoneCheck => 'Ailenin saat dilimini kontrol edin';

  @override
  String get alertTitleProtectionOnAgain => 'OSRA koruması yeniden açık';

  @override
  String alertBodyProtectionOnAgain(String child) {
    return 'Ailenin saat dilimi değiştirildi ve OSRA $child için yeniden çalışıyor. Her cihazın korunduğunu kontrol edin.';
  }

  @override
  String get awaitingRestartIphone =>
      'OSRA bu iPhone’u henüz korumuyor. Üzerinde OSRA Kids’i açın ve Ekran Süresi’ne yeniden izin verin.';

  @override
  String get awaitingRestartDevice =>
      'OSRA bu cihazı henüz korumuyor. Üzerinde OSRA Kids’i açın ve internete bağlı olduğunu kontrol edin.';

  @override
  String alertBodyTimeZoneCheckOwner(String zone, String child) {
    return '$zone saat dilimiyle OSRA $child için durdu. Bu saat dilimi doğru mu? Yanıtlamak için OSRA uygulamasını açın.';
  }

  @override
  String alertBodyTimeZoneCheck(String child) {
    return 'Ailenin saat dilimiyle OSRA $child için durdu. Aile sahibinden bunu kontrol etmesi istendi.';
  }

  @override
  String alertBodyTimeZoneEnded(String child) {
    return 'Ailenin saat dilimiyle OSRA $child için sona erer. Kurallar, Kilit, konum, uyarılar ve SOS artık $child adlı çocuğun cihazlarında çalışmıyor.';
  }

  @override
  String get endOsraOthersTold => 'Diğer ebeveynlere bildirilir.';

  @override
  String get endOsraConfirm => 'Bu çocuk için OSRA’yı sonlandır';

  @override
  String get goBack => 'Geri dön';

  @override
  String get alertTitleProtectionEnded => 'OSRA koruması sona erdi';

  @override
  String alertBodyProtectionEnded(String who, String child) {
    return '$who, $child için OSRA’yı sona erdiren bir doğum tarihini onayladı. Kurallar, Kilit, konum, uyarılar ve SOS artık $child adlı çocuğun cihazlarında çalışmıyor.';
  }

  @override
  String alertTitleConsentWithdrawn(String child) {
    return 'OSRA $child için durdu';
  }

  @override
  String alertBodyConsentWithdrawn(String who, String child) {
    return '$who, $child için verilen onayı geri çekti. SOS, uyarılar, konum, kurallar ve Kilit, $child adlı çocuğun cihazlarında çalışmayı durdurur. OSRA, $child hakkında yeni veri toplamaz. Daha önce toplanan veriler bu işlemle silinmez. $who, OSRA uygulamasında yeniden onay verebilir; ardından OSRA yeniden çalışmaya başlar.';
  }

  @override
  String alertBodyConsentWithdrawnNoName(String child) {
    return 'Aile sahibi, $child için verilen onayı geri çekti. SOS, uyarılar, konum, kurallar ve Kilit, $child adlı çocuğun cihazlarında çalışmayı durdurur. OSRA, $child hakkında yeni veri toplamaz. Daha önce toplanan veriler bu işlemle silinmez. Aile sahibi, OSRA uygulamasında yeniden onay verebilir; ardından OSRA yeniden çalışmaya başlar.';
  }

  @override
  String get p04AddTitle => 'Çocuk ekle';

  @override
  String get familyDone => 'Bitti';

  @override
  String get familyMembersTitle => 'Aile üyeleri';

  @override
  String get familyParentsHeading => 'Ebeveynler';

  @override
  String get familyNoParents => 'Ebeveyn bulunamadı';

  @override
  String get familyInviteMember => 'Üye davet et';

  @override
  String get familyPendingInvites => 'Bekleyen davetler';

  @override
  String get familyInvitesLoadFailed =>
      'Davetler yüklenemedi. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String get familyNoPendingInvites => 'Bekleyen davet yok';

  @override
  String get familyRevokeInvite => 'Daveti iptal et';

  @override
  String familyInviteRevoked(String email) {
    return '$email için davet iptal edildi';
  }

  @override
  String get familyRevokeFailed =>
      'Davet iptal edilemedi. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String get familyEnterEmail => 'Bir e-posta adresi girin';

  @override
  String get familyInviteSent => 'Davet gönderildi';

  @override
  String get familyEmailLabel => 'E-posta';

  @override
  String get familyRoleLabel => 'Rol';

  @override
  String get familyRoleCoParent => 'Ortak ebeveyn';

  @override
  String get familyRoleGuardian => 'Veli';

  @override
  String get familyPermissions => 'İzinler';

  @override
  String get listSeparator => ', ';

  @override
  String familyInviteSentTo(String email) {
    return '$email adresine davet gönderildi.';
  }

  @override
  String get familyTokenExplanation =>
      '(test sürümü: bu belirteci paylaşın — davet edilen ebeveyn kayıt olur, ardından bu belirteçle daveti kabul eder)';

  @override
  String get familySendInvite => 'Davet gönder';

  @override
  String get familyCopyToken => 'Belirteci kopyala';

  @override
  String get familyTokenCopied => 'Belirteç kopyalandı';

  @override
  String get familyPermRules => 'Kurallar';

  @override
  String get familyPermLocation => 'Konum';

  @override
  String get familyPermAlerts => 'Uyarılar';

  @override
  String get familyPermSocial => 'Sosyal';

  @override
  String get familyMapTitle => 'Aile haritası';

  @override
  String get familyMapAddGeofence => 'Yer ekle';

  @override
  String familyMapLastUpdate(String time) {
    return 'Son güncelleme: $time';
  }

  @override
  String get familyMapLastUpdateUnknown => 'bilinmiyor';

  @override
  String familyMapBattery(int pct) {
    return 'Pil: %$pct';
  }

  @override
  String get familyMapRing => 'Cihazı çaldır';

  @override
  String get familyMapLock => 'Cihazı kilitle';

  @override
  String familyMapRingQueued(String model) {
    return '$model için çaldırma sıraya alındı — cihaz henüz onaylamadı.';
  }

  @override
  String familyMapLockQueued(String model) {
    return '$model için kilitleme sıraya alındı — cihaz henüz onaylamadı.';
  }

  @override
  String get familyMapCommandFailed =>
      'Komut gönderilemedi. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String get familyMapNoChildren => 'Gösterilecek çocuk yok';

  @override
  String get familyMapEnterLabel => 'Bir etiket girin';

  @override
  String familyMapGeofenceAdded(String name) {
    return '\"$name\" yeri eklendi';
  }

  @override
  String get familyMapChild => 'Çocuk';

  @override
  String get familyMapLabelField => 'Etiket (örn. Okul)';

  @override
  String familyMapRadius(int meters) {
    return 'Yarıçap: $meters m';
  }

  @override
  String familyMapMeters(int meters) {
    return '$meters m';
  }

  @override
  String get familyMapCreate => 'Oluştur';

  @override
  String get alertsLoadFailed =>
      'Uyarılar yüklenemedi. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String get noRecentAlerts => 'Son zamanlarda uyarı yok';

  @override
  String get acknowledgeTooltip => 'Onayla';

  @override
  String ageRating(String rating) {
    return 'Yaş sınırı: $rating';
  }

  @override
  String get risks => 'Riskler';

  @override
  String get saferAlternatives => 'Daha güvenli alternatifler';

  @override
  String get noInsightsYet => 'Bu uygulama için henüz analiz yok';

  @override
  String get insightsLoadFailed =>
      'Uygulama analizleri yüklenemedi. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String get commandLock => 'Kilitle';

  @override
  String get commandUnlock => 'Kilidi aç';

  @override
  String get commandRing => 'Çaldır';

  @override
  String get commandStopRing => 'Çaldırmayı durdur';

  @override
  String get commandClearSos => 'SOS uyarısını temizle';

  @override
  String get commandPauseDevice => 'Cihazı duraklat';

  @override
  String get commandResumeDevice => 'Cihazı devam ettir';

  @override
  String get commandPausingDevice => 'Duraklatılıyor…';

  @override
  String get commandResumingDevice => 'Devam ettiriliyor…';

  @override
  String get commandPauseInternet => 'İnterneti duraklat';

  @override
  String get commandResumeInternet => 'İnterneti devam ettir';

  @override
  String get scopeThisDevice => 'Bu cihaz';

  @override
  String get scopeAllDevices => 'Tüm eşleştirilmiş cihazlar';

  @override
  String get deviceControlPending => 'Bu cihaz bekleniyor';

  @override
  String get deviceControlFailed => 'Bu cihaz değişikliği uygulayamadı';

  @override
  String get commandBonusTime => 'Ek süre';

  @override
  String get commandWindDown => 'Uyku hazırlığı';

  @override
  String get commandLocateNow => 'Şimdi konum bul';

  @override
  String get commandRulesUpdated => 'Kural güncellemesi';

  @override
  String get commandConsentGranted => 'Onay verildi';

  @override
  String get commandConsentRevoked => 'Onay geri alındı';

  @override
  String get statusConfirmed => 'Cihaz tarafından onaylandı';

  @override
  String get statusDelivered => 'İletildi — cihaz onayı bekleniyor';

  @override
  String get statusFailed => 'Cihazda uygulanamadı';

  @override
  String get statusExpired => 'İletilmeden süresi doldu';

  @override
  String get statusPending => 'Beklemede — cihaz bekleniyor';

  @override
  String get alertsTitle => 'Uyarılar';

  @override
  String get noAlertsYet => 'Henüz uyarı yok';

  @override
  String get alertsMarkAllRead => 'Tümünü okundu işaretle';

  @override
  String alertsMarkAllReadFor(String name) {
    return '$name için tümünü okundu işaretle';
  }

  @override
  String get alertsDismissAll => 'Tümünü kapat';

  @override
  String alertsDismissAllFor(String name) {
    return '$name için tümünü kapat';
  }

  @override
  String alertsMarkedRead(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count uyarı okundu olarak işaretlendi',
      one: '1 uyarı okundu olarak işaretlendi',
      zero: 'Okundu olarak işaretlenen uyarı yok',
    );
    return '$_temp0';
  }

  @override
  String alertsDismissed(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count uyarı kapatıldı',
      one: '1 uyarı kapatıldı',
      zero: 'Kapatılan uyarı yok',
    );
    return '$_temp0';
  }

  @override
  String get loadMore => 'Daha fazla yükle';

  @override
  String get acknowledgeFailed =>
      'Uyarı kapatılamadı. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String categoryLabel(String category) {
    return 'Kategori: $category';
  }

  @override
  String severityLabel(String severity) {
    return 'Önem düzeyi: $severity';
  }

  @override
  String timeLabel(String time) {
    return 'Zaman: $time';
  }

  @override
  String get allowAction => 'İzin ver';

  @override
  String get blockThisApp => 'Bu uygulamayı engelle';

  @override
  String get appBlockedSnack => 'Uygulama engellendi';

  @override
  String get blockFailed =>
      'Uygulama engellenemedi. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String get severityCritical => 'Kritik';

  @override
  String get severityWarning => 'Uyarı';

  @override
  String get severityInfo => 'Bilgi';

  @override
  String get alertCategoryWebThreat => 'Engellenen site';

  @override
  String get alertCategoryAppBlocked => 'Engellenen uygulama';

  @override
  String get alertCategoryScreenTime => 'Ekran süresi';

  @override
  String get alertCategoryGeofence => 'Yerler';

  @override
  String get alertCategorySos => 'SOS';

  @override
  String get alertCategoryAiConcern => 'Endişe verici içerik';

  @override
  String get alertCategoryCyberbullying => 'Zorbalık';

  @override
  String get alertCategorySelfHarm => 'Kendine zarar verme';

  @override
  String get alertCategoryGrooming => 'Çevrimiçi istismar';

  @override
  String get alertCategoryTamper => 'Koruma';

  @override
  String get alertCategoryVpnDetected => 'VPN';

  @override
  String get alertCategoryInstallRequest => 'Yeni uygulama yüklendi';

  @override
  String get alertCategoryUnknownContact => 'Bilinmeyen kişi';

  @override
  String get tabScreenTime => 'Ekran süresi';

  @override
  String get tabWebFilter => 'Web filtresi';

  @override
  String get tabRoutines => 'Rutinler';

  @override
  String dailyLimit(int minutes) {
    return 'Günlük sınır: $minutes dk';
  }

  @override
  String weekendLimit(int minutes) {
    return 'Hafta sonu sınırı: $minutes dk';
  }

  @override
  String get bedtime => 'Uyku vakti';

  @override
  String get starts => 'Başlangıç';

  @override
  String get ends => 'Bitiş';

  @override
  String get schoolHours => 'Okul saatleri';

  @override
  String blockedNowBy(String reason, String time) {
    return '$reason nedeniyle şu an engelli ($time saatine kadar)';
  }

  @override
  String get weekdayMon => 'Pzt';

  @override
  String get weekdayTue => 'Sal';

  @override
  String get weekdayWed => 'Çar';

  @override
  String get weekdayThu => 'Per';

  @override
  String get weekdayFri => 'Cum';

  @override
  String get weekdaySat => 'Cmt';

  @override
  String get weekdaySun => 'Paz';

  @override
  String get recommendedProtection => 'Önerilen koruma';

  @override
  String get recommendedProtectionSubtitle =>
      'Önerilen 13 kategorinin tümünü engelle';

  @override
  String get disablingRecommended =>
      'Önerilen kategorileri devre dışı bırakmak korumayı azaltır. Devam edilsin mi?';

  @override
  String get blockedCategories => 'Engellenen kategoriler';

  @override
  String get categoryPornography => 'Pornografi';

  @override
  String get categoryGambling => 'Kumar';

  @override
  String get categoryDrugs => 'Uyuşturucu';

  @override
  String get categoryViolence => 'Şiddet';

  @override
  String get categoryWeapons => 'Silahlar';

  @override
  String get categoryHate => 'Nefret söylemi';

  @override
  String get categorySelfHarm => 'Kendine zarar verme';

  @override
  String get categoryDating => 'Flört';

  @override
  String get categorySocialMediaNsfw => 'Yetişkinlere yönelik sosyal medya';

  @override
  String get categoryChatRandom => 'Rastgele sohbet';

  @override
  String get categoryProxiesVpn => 'Proxy ve VPN';

  @override
  String get categoryWarez => 'Korsan içerik';

  @override
  String get categoryAiChatbots => 'Yapay zeka sohbet botları';

  @override
  String get categoryLgbt => 'LGBT';

  @override
  String get categorySocialMedia => 'Sosyal medya';

  @override
  String get categoryChat => 'Sohbet';

  @override
  String get allowedDomainsLabel =>
      'İzin verilen alan adları (virgülle ayrılmış)';

  @override
  String get blockedDomainsLabel =>
      'Engellenen alan adları (virgülle ayrılmış)';

  @override
  String get enforceSafeSearch => 'Güvenli Arama\'yı zorunlu kıl';

  @override
  String get youtubeRestrictedMode => 'YouTube Kısıtlı Mod';

  @override
  String get youtubeRestrictedDesc =>
      'Yetişkinlere yönelik videoların çoğunu gizler. YouTube\'un kendi filtresi bazılarını kaçırabilir; emin olmak için Uygulamalar\'da YouTube\'u engelleyin veya süre sınırı belirleyin.';

  @override
  String get strict => 'Sıkı';

  @override
  String get moderate => 'Orta';

  @override
  String get off => 'Kapalı';

  @override
  String get alwaysAllowed => 'Her zaman izinli';

  @override
  String get alwaysAllowedDesc =>
      'Bu uygulamalar uyku vakti, okul saatleri, duraklatma ve rutinler sırasında açık kalır.';

  @override
  String get addPaymentApp => 'Ödeme uygulaması ekle';

  @override
  String get bedtimeBlocksPayments =>
      'Uyku vakti, Samsung Pay veya Google Wallet gibi ödeme uygulamalarını da engeller. Ailenizin gece birine ihtiyacı varsa aşağıdan Her zaman izinli listesine ekleyin.';

  @override
  String get noAlwaysAllowedApps => 'Henüz her zaman izinli uygulama yok';

  @override
  String get addApp => 'Uygulama ekle';

  @override
  String get addAppRule => 'Uygulama kuralı ekle';

  @override
  String get chooseInstalledApp => 'Çocuğun uygulamalarından seç';

  @override
  String get installedAppsTitle => 'Yüklü uygulamalar';

  @override
  String get searchApps => 'Uygulama ara';

  @override
  String get showSystemApps => 'Sistem uygulamalarını göster';

  @override
  String get alreadyRuled => 'Kural tanımlı';

  @override
  String get essentialAppRow =>
      'Her zaman izinli (aramalar ve güvenlik için gerekli)';

  @override
  String get installedAppsEmpty => 'Henüz uygulama bildirilmedi';

  @override
  String get installedAppsEmptyHint =>
      'Liste, çocuk cihazının bir sonraki bağlantısından sonra görünür (en fazla 15 dakika).';

  @override
  String get appInfoOffTitle => 'Uygulamalar ve ekran süresi alınmıyor';

  @override
  String get appInfoOffBody =>
      'Çocuğunuzun telefonu bunları göndermiyor. Açmak için o telefonda OSRA Kids’i açın ve kurulumu tamamlayın. Ebeveyn PIN’i gerekir. Belirlediğiniz kurallar çalışmaya devam eder.';

  @override
  String get appInfoOffOlderList =>
      'Burada gösterilen uygulamalar listenin son gönderildiği zamana aittir; bu nedenle güncel olmayabilir.';

  @override
  String get appPickerIosEmptyTitle => 'Henüz uygulama seçilmedi';

  @override
  String appPickerIosEmptyBody(Object child) {
    return '$child adlı çocuğun iPhone\'unda OSRA Kids\'i açın ve yönetmek istediğiniz uygulamaları seçin. Burada görünecekler.';
  }

  @override
  String get installedAppsNoMatch => 'Aramanızla eşleşen uygulama yok.';

  @override
  String get installedAppsLoadFailed =>
      'Yüklü uygulamalar yüklenemedi. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String get appNoLongerInstalled => 'Uygulama artık yüklü değil';

  @override
  String get appNoLongerInstalledRemove => 'Uygulama artık yüklü değil. Kaldır';

  @override
  String get appNamePending => 'Ad henüz kullanılamıyor';

  @override
  String get appNamePendingRemove => 'Ad henüz kullanılamıyor. Kaldır';

  @override
  String installedAppsTruncated(int count) {
    return 'İlk $count uygulama gösteriliyor.';
  }

  @override
  String get addAlwaysAllowedTitle => 'Her zaman izinli uygulama ekle';

  @override
  String get appNameLabel => 'Uygulama adı';

  @override
  String get packageIdLabel => 'Paket kimliği (ör. com.example.app)';

  @override
  String get limitPerDayLabel => 'Sınır (dakika/gün)';

  @override
  String get addRoutine => 'Rutin ekle';

  @override
  String get editRoutine => 'Rutini düzenle';

  @override
  String get nameLabel => 'Ad';

  @override
  String startTimeButton(String time) {
    return 'Başlangıç $time';
  }

  @override
  String endTimeButton(String time) {
    return 'Bitiş $time';
  }

  @override
  String get blockedAppsLabel => 'Engellenen uygulamalar (virgülle ayrılmış)';

  @override
  String get allowedAppsLabel => 'İzin verilen uygulamalar (virgülle ayrılmış)';

  @override
  String get rulesSaved => 'Kurallar kaydedildi';

  @override
  String get reportsTitle => 'Raporlar';

  @override
  String get screenTimeWebHistoryTooltip => 'Ekran süresi ve web geçmişi';

  @override
  String get sevenDays => '7 gün';

  @override
  String get thirtyDays => '30 gün';

  @override
  String get reportLoadFailed =>
      'Rapor yüklenemedi. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String noActivityDays(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'Son $days günde kaydedilen etkinlik yok',
      one: 'Son 1 günde kaydedilen etkinlik yok',
    );
    return '$_temp0';
  }

  @override
  String get appUsage => 'Uygulama kullanımı';

  @override
  String totalAverage(int total, int avg) {
    return 'Toplam $total dk · ort. $avg dk/gün';
  }

  @override
  String chartLegendRow(String app, int minutes) {
    return '$app: $minutes dk';
  }

  @override
  String get noAppUsage => 'Kaydedilen uygulama kullanımı yok';

  @override
  String get noPerAppBreakdown => 'Uygulama bazlı kullanım bilgisi yok';

  @override
  String get webSection => 'Web';

  @override
  String urlVisits(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count URL ziyareti',
      one: '1 URL ziyareti',
      zero: 'URL ziyareti yok',
    );
    return '$_temp0';
  }

  @override
  String get noBlockedDomains => 'Engellenen alan adı yok';

  @override
  String blockedTimes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count× engellendi',
      one: '1 kez engellendi',
    );
    return '$_temp0';
  }

  @override
  String get safeSearchForced =>
      'YouTube araması Güvenli Arama ile zorunlu kılındı';

  @override
  String get restrictedModeNote =>
      'Kısıtlı Mod, çocuk bilgisayarında HTTPS incelemesi gerektirir (kılavuza bakın)';

  @override
  String get socialAndCommunication => 'Sosyal ve iletişim';

  @override
  String socialConcerns(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count sosyal endişe',
      one: '1 sosyal endişe',
      zero: 'Sosyal endişe yok',
    );
    return '$_temp0';
  }

  @override
  String callsCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count arama',
      one: '1 arama',
      zero: 'Arama yok',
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
      zero: 'SMS yok',
    );
    return '$_temp0';
  }

  @override
  String get screenTimeWebTitle => 'Ekran süresi ve web';

  @override
  String daysShort(int days) {
    return '${days}g';
  }

  @override
  String get couldNotLoadScreenTime =>
      'Ekran süresi yüklenemedi. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String noScreenTimeData(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'Son $days günde ekran süresi verisi yok',
      one: 'Son 1 günde ekran süresi verisi yok',
    );
    return '$_temp0';
  }

  @override
  String noScreenTimeRecorded(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'Son $days günde kaydedilen ekran süresi yok',
      one: 'Son 1 günde kaydedilen ekran süresi yok',
    );
    return '$_temp0';
  }

  @override
  String totalOverDays(int total, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count günde',
      one: '1 günde',
    );
    return '$_temp0 toplam $total dk';
  }

  @override
  String fewerDaysReturned(int returned, int requested) {
    return 'İstenen $requested günün yalnızca $returned günü döndürüldü; bu günler olduğu gibi gösteriliyor.';
  }

  @override
  String get dayByDay => 'Gün gün';

  @override
  String get browsingHistory => 'Gezinme geçmişi';

  @override
  String get blockedOnly => 'Yalnızca engellenenler';

  @override
  String get showLabel => 'Göster';

  @override
  String get couldNotLoadBrowsing =>
      'Gezinme geçmişi yüklenemedi. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String noBlockedSites(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'Son $days günde engellenen site yok',
      one: 'Son 1 günde engellenen site yok',
    );
    return '$_temp0';
  }

  @override
  String noBrowsingHistory(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'Son $days günde gezinme geçmişi yok',
      one: 'Son 1 günde gezinme geçmişi yok',
    );
    return '$_temp0';
  }

  @override
  String showingLatestVisits(int limit) {
    return 'Son $limit ziyaret gösteriliyor — daha fazlasını görmek için sınırı artırın.';
  }

  @override
  String get blocked => 'Engellendi';

  @override
  String get allowed => 'İzin verildi';

  @override
  String dayTooltip(String date, int minutes) {
    return '$date: $minutes dk';
  }

  @override
  String get scanQr => 'Bu QR kodu OSRA Kids uygulamasıyla tarayın.';

  @override
  String get typeSixDigit =>
      'Kamera tarayamazsa aşağıdaki 6 haneli kodu çocuk cihazına girin.';

  @override
  String get codeExpired => 'Kodun süresi doldu';

  @override
  String get generateNewCode =>
      'Eşleştirmeye devam etmek için yeni bir kod oluşturun.';

  @override
  String pairingQrSemantics(String code) {
    return '$code için eşleştirme QR kodu';
  }

  @override
  String expiresIn(String time) {
    return '$time içinde süresi doluyor';
  }

  @override
  String get regenerate => 'Yeniden oluştur';

  @override
  String get copyCode => 'Kodu kopyala';

  @override
  String get codeCopied => 'Kod kopyalandı';

  @override
  String codeWorksOnce(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other:
          'Kod yalnızca bir kez çalışır ve $minutes dakika sonra süresi dolar.',
      one: 'Kod yalnızca bir kez çalışır ve 1 dakika sonra süresi dolar.',
    );
    return '$_temp0';
  }

  @override
  String get pairCodeError =>
      'Sunucu kullanılabilir bir eşleştirme kodu döndürmedi. Yeniden oluştur\'u deneyin.';

  @override
  String get pairCreateError =>
      'Eşleştirme kodu oluşturulamadı. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String get pairConsentError =>
      'Sunucunun eşleştirme kodu oluşturabilmesi için bu çocuk için ebeveyn onayı gerekiyor. Geri dönüp çocuğu tekrar ekleyin, ardından tekrar deneyin.';

  @override
  String get pairClaimTitle => 'Bir cihaz katılmak istiyor';

  @override
  String pairClaimBody(String device) {
    return '$device eşleştirilmek istiyor. Yalnızca önünüzdeki cihazsa izin verin.';
  }

  @override
  String get pairClaimDeny => 'Reddet';

  @override
  String get pairClaimAllowed =>
      'İzin verildi. Telefon eşleştirmeyi tamamlıyor…';

  @override
  String pairClaimPaired(String device) {
    return '$device eşleştirildi.';
  }

  @override
  String get pairClaimDenied =>
      'Reddedildi. Bir telefonu eşleştirmek için yeni bir kod oluşturun.';

  @override
  String get pairClaimError => 'İşlem tamamlanamadı. Tekrar deneyin.';

  @override
  String get pairClaimDataCleared =>
      'Bu telefonda OSRA Kids verileri temizlendiği için koruma devre dışı kaldı. Yalnızca bunu bekliyorsanız izin verin.';

  @override
  String get appearanceTitle => 'Görünüm';

  @override
  String get themeLabel => 'Tema';

  @override
  String get appearanceDesc =>
      'Sistem, bu cihazı izler. Açık veya Koyu seçimi yalnızca OSRA için bunu geçersiz kılar.';

  @override
  String followingDevice(String mode) {
    return 'Cihaz ayarı izleniyor (şu an $mode).';
  }

  @override
  String get lightAlwaysOn => 'Açık tema her zaman açık.';

  @override
  String get darkAlwaysOn => 'Koyu tema her zaman açık.';

  @override
  String get languageLabel => 'Dil';

  @override
  String get languageDesc =>
      'Sistem, bu cihazın dilini kullanır. Dili yalnızca OSRA\'da değiştirmek için bir dil seçin.';

  @override
  String followingLanguage(String language) {
    return 'Cihaz ayarı izleniyor (şu an $language).';
  }

  @override
  String get englishAlwaysOn => 'İngilizce her zaman açık.';

  @override
  String get arabicAlwaysOn => 'Arapça her zaman açık.';

  @override
  String get monitoring => 'İzleme';

  @override
  String get monitoringSaved => 'İzleme kaydedildi';

  @override
  String get saveFailed =>
      'Değişiklikler kaydedilemedi. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String get saveFailedServer =>
      'Değişiklikleriniz kaydedilemedi. Değişiklikleriniz hâlâ burada — tekrar deneyin.';

  @override
  String unsentChildPause(String child) {
    return '$child için internet duraklatılamadı.';
  }

  @override
  String unsentChildResume(String child) {
    return '$child için internet yeniden açılamadı.';
  }

  @override
  String unsavedChildChange(String child) {
    return '$child için yaptığınız değişiklik kaydedilemedi.';
  }

  @override
  String get unsavedChildChangeOpen => 'Aç';

  @override
  String get saveMonitoring => 'İzlemeyi kaydet';

  @override
  String get concerns => 'Endişeler';

  @override
  String get flagVoteQuestion => 'OSRA bunu işaretlemekte haklı mıydı?';

  @override
  String get flagVoteConcerning => 'Endişe verici';

  @override
  String get flagVoteNotConcerning => 'Endişe verici değil';

  @override
  String get flagVoteHelp =>
      'Yanıtınız, OSRA\'nın mesajları daha iyi incelemesine yardımcı olur.';

  @override
  String get ownerPresenceBody =>
      'Ailenizin ayarlarındaki değişiklikleri kaydetmek için telefonun kilidini açın.';

  @override
  String get ownerPresenceCancelled =>
      'Hiçbir şey değiştirilmedi. Kaydetmek için kimliğinizi doğrulayın.';

  @override
  String get ownerPresenceNoLockTitle => 'Önce bir ekran kilidi ayarlayın';

  @override
  String get ownerPresenceNoLockBody =>
      'Ailenizin ayarlarını güvende tutmak için OSRA değişiklikleri yalnızca bu telefonun kilidini açtıktan sonra kaydeder. Ayarlar\'dan bir PIN, desen, parmak izi veya yüz tanıma ekleyin, ardından geri dönün.';

  @override
  String get flagVoteThanks => 'Teşekkürler, kaydedildi';

  @override
  String get socialMuteSenderMuted =>
      'Bu göndericiden gelen yinelenen kısa mesaj bildirimleri sessize alındı.';

  @override
  String get socialMuteTemplateSuppressed =>
      'Bu göndericiden gelen ve bu mesajla eşleşen mesajların bildirimleri 7 gün boyunca sessize alındı.';

  @override
  String get socialMuteNone =>
      'Teşekkürler, yanıtınız kaydedildi. Hiçbir bildirim sessize alınmadı.';

  @override
  String flagVoteBy(String name, String vote) {
    return '$name: $vote';
  }

  @override
  String get flagVoteA11yConcerning => 'Endişe verici olarak işaretle';

  @override
  String get flagVoteA11yNotConcerning => 'Endişe verici değil olarak işaretle';

  @override
  String get flagVoteClear => 'Oyu temizle';

  @override
  String get flagVoteCleared => 'Oy temizlendi';

  @override
  String get flagVoteA11yClear => 'Bu mesajdaki oyunuzu temizleyin';

  @override
  String get vaultTrustCopy =>
      'Alıntılar şifreli bağlantı üzerinden aktarılır ve OSRA sunucularında şifreli olarak saklanır.';

  @override
  String get noConcernsDetected => 'Endişe verici durum tespit edilmedi';

  @override
  String get unknownContact => 'Bilinmeyen kişi';

  @override
  String get unknownApp => 'Bilinmeyen uygulama';

  @override
  String get noPreviewAvailable => 'Önizleme yok';

  @override
  String get viewInDecryptionVault => 'Ayrıntıları gör';

  @override
  String get socialMessage => 'Sosyal mesaj';

  @override
  String get callsAndTexts => 'Aramalar ve mesajlar';

  @override
  String get iosNoCallMonitoring =>
      'iOS, telefon araması veya mesaj izlemeyi desteklemez.';

  @override
  String get noCallsOrTexts => 'Henüz arama veya mesaj yok';

  @override
  String get activityLockRow => 'Cihaz kilitli';

  @override
  String activityLockRowDetail(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Kilit ekranı $count kez açıldı',
      one: 'Kilit ekranı 1 kez açıldı',
      zero: 'Kilit ekranı hiç açılmadı',
    );
    return '$_temp0';
  }

  @override
  String get unknownNumber => 'Bilinmeyen numara';

  @override
  String get trustedContacts => 'Güvenilen kişiler';

  @override
  String get trustedContactsDesc =>
      'Buradaki numaralar hiçbir zaman sosyal endişe uyarısı oluşturmaz.';

  @override
  String get phoneNumberLabel => 'Telefon numarası';

  @override
  String get saveAllowlist => 'İzin listesini kaydet';

  @override
  String get allowlistSaved => 'İzin listesi kaydedildi';

  @override
  String get relativeJustNow => 'şimdi';

  @override
  String relativeMinutesAgo(int count) {
    return '$count dk önce';
  }

  @override
  String relativeHoursAgo(int count) {
    return '$count sa önce';
  }

  @override
  String alertChildLabel(String name) {
    return 'Çocuk: $name';
  }

  @override
  String relativeOverHoursAgo(int count) {
    return '$count saatten uzun süre önce';
  }

  @override
  String relativeDaysAgo(int count) {
    return '$count gün önce';
  }

  @override
  String get decryptedVaultContent => 'Mesaj';

  @override
  String get encryptedFamilyVault => 'Şifreli olarak saklanır';

  @override
  String get decryptedContent => 'Alıntı';

  @override
  String get copy => 'Kopyala';

  @override
  String get contentCopied => 'İçerik panoya kopyalandı';

  @override
  String get noPreviewContent => 'Önizleme içeriği yok';

  @override
  String get detectedConcernTypes => 'Tespit edilen endişe türleri';

  @override
  String get commandDeliveryTitle => 'Komut iletimi';

  @override
  String get couldNotLoadChild => 'Bu çocuk yüklenemedi';

  @override
  String get noDevicesForChild => 'Bu çocuk için kayıtlı cihaz yok';

  @override
  String get deliveryExplanation =>
      'Bir komut yalnızca çocuk cihazı geri bildirim gönderdiğinde onaylanır. İletildi, cihazın komutu aldığını ancak çalıştırdığını henüz onaylamadığını gösterir.';

  @override
  String get couldNotLoadCommandHistory =>
      'Komut geçmişi yüklenemedi. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String createdEvent(String time) {
    return 'Oluşturuldu: $time';
  }

  @override
  String deliveredEvent(String time) {
    return 'İletildi: $time';
  }

  @override
  String confirmedEvent(String time) {
    return 'Onaylandı: $time';
  }

  @override
  String get mfaMenu => 'İki adımlı doğrulama';

  @override
  String get mfaSettingsTitle => 'İki adımlı doğrulama';

  @override
  String get mfaStatusOn => 'Açık';

  @override
  String get mfaStatusOff => 'Kapalı';

  @override
  String get mfaSettingsStatusOn => 'İki adımlı doğrulama açık.';

  @override
  String get mfaSettingsStatusOff => 'İki adımlı doğrulama kapalı.';

  @override
  String get mfaSettingsExplanation =>
      'Açık olduğunda, giriş yapmak için şifrenizin yanı sıra kimlik doğrulama uygulamanızdan bir kod gerekir.';

  @override
  String get mfaSetupAuthenticator => 'Kimlik doğrulayıcıyı kur';

  @override
  String get mfaReplaceAuthenticator => 'Kimlik doğrulayıcıyı değiştir';

  @override
  String get mfaRecoveryCodesTitle => 'Kurtarma kodları';

  @override
  String get mfaRecoveryCodesExplanation =>
      'Tek kullanımlık on kod. Kimlik doğrulayıcınızı kaybederseniz her biri bir kez giriş yapmanızı sağlar.';

  @override
  String get mfaRegenerateCodes => 'Yeni kurtarma kodları oluştur';

  @override
  String get mfaRegenerateWarning =>
      'Yeni kodlar oluşturmak eskilerin yerini alır. Eski kodlar anında geçersiz olur.';

  @override
  String get mfaSessionNotice =>
      'İki adımlı doğrulama açıldığında oturumunuz sona erdi. Yeni kimlik doğrulayıcınızla tekrar giriş yapın.';

  @override
  String get forgotPasswordLink => 'Şifrenizi mi unuttunuz?';

  @override
  String get forgotPasswordTitle => 'Şifrenizi sıfırlayın';

  @override
  String get forgotPasswordIntro =>
      'Hesabınızın e-posta adresini girin. Yeni bir şifre belirlemeniz için bir bağlantı göndereceğiz. Bağlantı 15 dakika geçerlidir.';

  @override
  String get forgotPasswordSubmit => 'Bağlantı gönder';

  @override
  String get forgotPasswordSent =>
      'Bu e-posta adresini kullanan bir hesap varsa yeni şifre belirleme bağlantısı yola çıkmıştır. Gelen kutunuzu ve istenmeyen posta klasörünü kontrol edin.';

  @override
  String get forgotPasswordBackToSignIn => 'Giriş ekranına dön';

  @override
  String get forgotPasswordEmailRequired => 'E-posta adresinizi girin.';

  @override
  String get forgotPasswordInvalidEmail =>
      'E-posta adresini kontrol edin ve tekrar deneyin.';

  @override
  String get forgotPasswordUnavailable =>
      'Bağlantı şu anda gönderilemedi. Bir dakika sonra tekrar deneyin.';

  @override
  String get forgotPasswordNetwork =>
      'OSRA\'ya ulaşılamadı. Bağlantınızı kontrol edin ve tekrar deneyin.';

  @override
  String get mfaEnabledOtherDevicesSignedOut =>
      'İki adımlı doğrulama açık. Diğer cihazlarınızda oturum kapatıldı.';

  @override
  String get mfaReauthTitle => 'Kimliğinizi doğrulayın';

  @override
  String get mfaReauthCode => 'Kimlik doğrulama kodu';

  @override
  String get mfaReauthRequired =>
      'Şifrenizi veya güncel bir kimlik doğrulama kodu girin.';

  @override
  String get mfaReauthFailed => 'Bu şifre veya kod kabul edilmedi.';

  @override
  String get mfaReauthBoth =>
      'Şifrenizi ve güncel bir kimlik doğrulama kodu girin.';

  @override
  String get mfaReauthPasswordExplanation =>
      'Yeni kurtarma kodları oluşturmak için hesap şifrenizi girin.';

  @override
  String get mfaReauthPasswordRequired => 'Şifrenizi girin.';

  @override
  String get mfaReauthPasswordFailed => 'Bu şifre kabul edilmedi.';

  @override
  String get mfaEnrollTitle => 'İki adımlı doğrulamayı kurun';

  @override
  String get mfaEnrollIntro =>
      'Bu kodu bir kimlik doğrulama uygulamasıyla tarayın, ardından gösterilen 6 haneli kodu girin.';

  @override
  String get mfaEnrollManual =>
      'Tarayamıyor musunuz? Bu anahtarı uygulamaya girin:';

  @override
  String get mfaSecretCopied => 'Anahtar kopyalandı';

  @override
  String get mfaSecretSemantics => 'Kimlik doğrulayıcı kurulum anahtarı';

  @override
  String get mfaEnrollAfterRecovery =>
      'Bu hesap için yeni bir kimlik doğrulama uygulaması kurun. Siz doğrulayana kadar iki adımlı doğrulama kapalı kalır.';

  @override
  String get mfaCodeFieldLabel => '6 haneli kod';

  @override
  String get mfaVerify => 'İki adımlı doğrulamayı aç';

  @override
  String get mfaVerifying => 'Kontrol ediliyor…';

  @override
  String get mfaInvalidCode =>
      'Bu kod kabul edilmedi. Telefonunuzun saatini kontrol edin ve sonraki kodu deneyin.';

  @override
  String get mfaNotEnrolled => 'Bu kurulum artık çalışmıyor. Yeniden başlatın.';

  @override
  String get mfaSessionError =>
      'Oturumunuz sona erdi. Tekrar giriş yapın ve yeniden deneyin.';

  @override
  String get mfaRecoveryExpired =>
      'Bu kurtarma oturumu sona erdi. Kurtarma işlemini yeniden başlatın.';

  @override
  String get mfaTooManyAttempts =>
      'Çok fazla deneme yapıldı. Bir dakika bekleyin ve tekrar deneyin.';

  @override
  String get mfaNetworkError =>
      'OSRA\'ya ulaşılamıyor. İnternet bağlantınızı kontrol edin ve tekrar deneyin.';

  @override
  String get mfaRequestFailed => 'İşlem başarısız oldu. Tekrar deneyin.';

  @override
  String get mfaEnrollError =>
      'Kimlik doğrulama anahtarı oluşturulamadı. Tekrar deneyin.';

  @override
  String get mfaNoRecoveryCodes =>
      'Sunucu kurtarma kodlarını döndürmedi. Bu ekrandan ayrılmadan önce tekrar deneyin.';

  @override
  String get mfaCodesTitle => 'Kurtarma kodlarınızı kaydedin';

  @override
  String get mfaCodesIntro =>
      'Bu 10 kod bir daha gösterilmeyecek. Bunları bir yere yazın veya güvenli bir yere kopyalayın.';

  @override
  String get mfaCopyAllCodes => 'Tüm kodları kopyala';

  @override
  String get mfaCodesCopied => 'Kurtarma kodları kopyalandı';

  @override
  String get mfaCodesSavedCheckbox => 'Bu kodları kaydettim';

  @override
  String get mfaCodesConfirm => 'Bu kodları kaydettim';

  @override
  String get mfaCodesLeaveTitle => 'Kaydetmeden çıkılsın mı?';

  @override
  String get mfaCodesLeaveBody =>
      'Bu kodlar bir daha gösterilemez. Şimdi çıkarsanız Ayarlar\'dan yeni bir kod grubu oluşturmanız gerekir.';

  @override
  String get mfaCodesStay => 'Kal';

  @override
  String get mfaCodesLeave => 'Yine de çık';

  @override
  String mfaCodesIssuedAt(String date) {
    return 'Oluşturulma: $date';
  }

  @override
  String mfaRecoveryCodeSemantics(int index) {
    return 'Kurtarma kodu $index';
  }

  @override
  String get mfaRecoveryLink => 'Kimlik doğrulama uygulamanızı mı kaybettiniz?';

  @override
  String get mfaRecoveryTitle => 'Hesabınızı kurtarın';

  @override
  String get mfaRecoveryIntro =>
      'Bu hesap için e-posta adresini, şifreyi ve kullanılmamış bir kurtarma kodunu girin. Bu işlem, yeniden kurabilmeniz için iki adımlı doğrulamayı kapatır.';

  @override
  String get mfaRecoveryCodeLabel => 'Kurtarma kodu';

  @override
  String get mfaRecoveryCodeHint => 'XXXX-XXXX-XXXX-XXXX';

  @override
  String get mfaRecoverySubmit => 'Hesabı kurtar';

  @override
  String get mfaRecoveryInvalid => 'E-posta, şifre veya kurtarma kodu hatalı.';

  @override
  String get mfaRecoveryNoToken =>
      'Sunucu bir kurtarma oturumu döndürmedi. Tekrar deneyin.';

  @override
  String get mfaFieldsRequired => 'E-posta, şifre ve kurtarma kodunu doldurun.';

  @override
  String get onboardingWelcomeTitle => 'OSRA\'ya hoş geldiniz';

  @override
  String get onboardingWelcomeBody =>
      'Çocuğunuz için korumayı 3 kısa adımda kurun. Yaklaşık 5 dakika sürer.';

  @override
  String get onboardingGetStarted => 'Başla';

  @override
  String get onboardingSignInTitle => 'Giriş yapın veya hesap oluşturun';

  @override
  String get onboardingSignInBody =>
      'Bu hesap çocuğunuzun korumasını yönetir. Aşağıdan giriş yapın veya aile hesabınızı oluşturun.';

  @override
  String get onboardingWrongPassword =>
      'E-posta veya şifre hatalı. Kontrol edin ve tekrar deneyin.';

  @override
  String get onboardingInvalidMfaCode =>
      'Bu doğrulama kodu kabul edilmedi. Kodu kontrol edin ve tekrar deneyin.';

  @override
  String get onboardingNoNetwork =>
      'OSRA\'ya ulaşılamıyor. İnternet bağlantınızı kontrol edin ve tekrar deneyin.';

  @override
  String get onboardingChildTitle => 'Çocuğunuzu ekleyin';

  @override
  String get onboardingChildIntro =>
      'Çocuğunuzun adını ve doğum tarihini girin. Ebeveyn onayını nasıl verdiğinizi seçin — çocuk eklenmeden önce sunucu onay gerektirir.';

  @override
  String get onboardingChildNameRequired => 'Çocuğunuzun adını girin.';

  @override
  String get onboardingAddChildContinue => 'Çocuk ekle ve devam et';

  @override
  String get onboardingChildPrivacy =>
      'Çocuğunuzun adı ve doğum tarihi OSRA sunucularında saklanır. Ad yalnızca koruma ve raporlar için kullanılır. Doğum tarihi yalnızca yaş kurallarını uygulamak ve çocuğunuz yetişkin olduğunda korumayı sona erdirmek için kullanılır.';

  @override
  String get onboardingExistingChildren =>
      'Hesabınızda zaten kayıtlı çocuklar var. Bir cihaz eşleştirmek için devam edin.';

  @override
  String get onboardingConsentRequired =>
      'Sunucu bu çocuk için ebeveyn onayı gerektiriyor. Onay bilgilerini kontrol edin ve tekrar deneyin.';

  @override
  String get onboardingOwnerOnly =>
      'Yalnızca aile sahibi çocuk ekleyebilir. Aile sahibi hesabıyla giriş yapın veya bu çocuğu eklemesini isteyin.';

  @override
  String get onboardingChildInvalid =>
      'Sunucu bu çocuğu ekleyemedi. Adı ve doğum tarihini kontrol edin, ardından tekrar deneyin.';

  @override
  String get onboardingChildFailed =>
      'Çocuğunuz eklenemedi. Bağlantınızı kontrol edin ve tekrar deneyin.';

  @override
  String get onboardingLeaveTitle => 'Giriş ekranına dönülsün mü?';

  @override
  String get onboardingLeaveBody =>
      'Oturumunuz kapatılacak. Daha önce eklediğiniz bilgiler hesabınızda kalır.';

  @override
  String get onboardingLeaveStay => 'Kal';

  @override
  String get onboardingLeaveConfirm => 'Çıkış yap';

  @override
  String get onboardingPairTitle => 'Cihazını eşleştirin';

  @override
  String onboardingPairIntro(String childName) {
    return '$childName adlı çocuğunuzun telefonunda OSRA Kids\'i açın ve Kodla eşleştir seçeneğini seçin.';
  }

  @override
  String get onboardingPairSteps =>
      'Bu QR kodunu tarayın veya kamera tarayamazsa aşağıdaki 6 haneyi girin. Telefonu tutan kişiye şifrenizi vermeniz gerekmez.';

  @override
  String get onboardingPairConfirm => 'Çocuğum eşleştirmeyi tamamladı';

  @override
  String get onboardingPairWaiting =>
      'Henüz eşleştirilmedi. Çocuğunuzdan telefonunda işlemi tamamlamasını isteyin, ardından tekrar dokunun.';

  @override
  String get onboardingPairCheckFailed =>
      'Eşleştirme henüz kontrol edilemedi. Bağlantınızı kontrol edin ve tekrar dokunun.';

  @override
  String get onboardingPairLater => 'Daha sonra kur';

  @override
  String get onboardingPairLaterNote =>
      'Telefon hazır olduğunda kontrol panelinden eşleştirebilirsiniz. Koruma, eşleştirmeden sonra başlar.';

  @override
  String pairingCodeSemantics(String code) {
    return 'Eşleştirme kodu $code';
  }

  @override
  String get onboardingDoneStepTitle => 'Kurulum';

  @override
  String get onboardingDoneTitle => 'Her şey hazır';

  @override
  String get onboardingDoneBody =>
      'Çocuğunuz eklendi ve cihazı eşleştirildi. Durumunu görmek için kontrol panelini açın.';

  @override
  String get onboardingDonePendingTitle => 'Bir adım kaldı';

  @override
  String get onboardingDonePendingBody =>
      'Çocuğunuz eklendi ancak telefonu henüz eşleştirilmedi. İstediğiniz zaman kontrol panelinden eşleştirebilirsiniz.';

  @override
  String get onboardingGoToDashboard => 'Kontrol paneline git';

  @override
  String p06ProgressTitle(String childName) {
    return '$childName için cihaz kurulumunu tamamlayın';
  }

  @override
  String p06ProgressCount(String confirmed, String total) {
    return '$confirmed/$total onaylandı';
  }

  @override
  String get p06ConfirmedOnPhone => 'Onaylandı';

  @override
  String get p06WaitingForPhone => 'Bekleniyor';

  @override
  String get p06ShowMeHow => 'Nasıl yapılacağını göster';

  @override
  String p06GuideTitle(String childName) {
    return 'Bu adımları $childName adlı çocuğunuzun cihazında tamamlayın';
  }

  @override
  String p06GuideBody(String childName) {
    return '$childName adlı çocuğunuzun cihazında OSRA Kids\'i açın ve her öğeye izin verin. Her biri onaylandıkça bu ekran kendiliğinden güncellenir.';
  }

  @override
  String get p06BatteryWarning =>
      'Bu telefon pil tasarrufu için OSRA Kids\'i durdurabilir. OSRA Kids\'in arka planda çalışmasına izin verin.';

  @override
  String p06AdminWarning(String childName) {
    return 'Bu bilgisayardaki $childName hesabı yönetici yetkisine sahip olduğundan OSRA\'yı kapatabilir. Tam koruma için standart bir hesap kullanın.';
  }

  @override
  String get p06NotYetIphone => 'iPhone\'da henüz kullanılamıyor';

  @override
  String get onboardingFinishSetupTitle => 'Kurulumu tamamlayın';

  @override
  String onboardingFinishSetupBody(String childName) {
    return 'Korumayı başlatmak için $childName adlı çocuğunuzun telefonunu eşleştirin.';
  }

  @override
  String get onboardingPairNow => 'Şimdi eşleştir';

  @override
  String get consentRecordSummary => 'Yöntem, tarihler ve geri çekme';

  @override
  String consentStatusSubtitle(String childName) {
    return 'Sunucuda $childName için kayıtlı bilgiler.';
  }

  @override
  String get consentStateActive => 'Etkin';

  @override
  String get consentStateExpiring => 'Süresi yakında doluyor';

  @override
  String get consentStateExpired => 'Süresi doldu';

  @override
  String get consentStateRevoked => 'Geri çekildi';

  @override
  String get consentStateMismatch => 'Yanlış bölge';

  @override
  String get consentStateNone => 'Onay kaydı yok';

  @override
  String get consentStateActiveDetail =>
      'Bu kayıt kapsamında izleme ve veri toplamaya izin veriliyor.';

  @override
  String consentStateExpiringDetail(String date) {
    return 'Bu kaydın süresi $date tarihinde doluyor. Onay tekrar verilmezse bu tarihten sonra veri toplama ve uyarılar durur.';
  }

  @override
  String consentStateExpiredDetail(String date) {
    return 'Bu kaydın süresi $date tarihinde doldu. Onay tekrar verilene kadar izleme ve veri toplama durduruldu.';
  }

  @override
  String consentStateRevokedDetail(String date) {
    return 'Onay $date tarihinde geri çekildi. Onay tekrar verilene kadar izleme ve veri toplama durduruldu.';
  }

  @override
  String consentStateMismatchDetail(String record, String family) {
    return 'Kaydın yetki alanı ($record) aile bölgenizle ($family) eşleşmiyor, bu nedenle izlemeye yetki verilemiyor.';
  }

  @override
  String get consentStateNoneDetail =>
      'Bu çocuk için kayıtlı bir ebeveyn onayı yok. İzleme ve veri toplama için etkin bir kayıt gerekir.';

  @override
  String get consentJurisdictionLabel => 'Yetki alanı';

  @override
  String get consentGrantedLabel => 'Verildiği tarih';

  @override
  String get consentExpiryLabel => 'Son geçerlilik';

  @override
  String get consentNoExpiry => 'Süre sonu yok';

  @override
  String get consentThirdPartyLabel => 'Üçüncü taraf paylaşımı';

  @override
  String get consentSharingOn => 'Açık';

  @override
  String get consentSharingOff => 'Kapalı';

  @override
  String get consentRevokedLabel => 'Geri çekildi';

  @override
  String get consentNotRevoked => 'Geri çekilmedi';

  @override
  String get consentCurrentRecord => 'Mevcut kayıt';

  @override
  String get consentHistorySection => 'Önceki kayıtlar';

  @override
  String consentHistoryGranted(String method, String date) {
    return '$method · $date tarihinde verildi';
  }

  @override
  String consentHistoryRevoked(String date) {
    return '$date tarihinde geri çekildi';
  }

  @override
  String consentHistoryExpired(String date) {
    return '$date tarihinde süresi doldu';
  }

  @override
  String get consentHistoryActive => 'etkin';

  @override
  String get consentLoadFailed =>
      'Onay kaydı yüklenemedi. Bağlantınızı kontrol edin ve tekrar deneyin.';

  @override
  String get consentGrantTitle => 'Tekrar onay verin';

  @override
  String get consentGrantAction => 'Onay ver';

  @override
  String get consentGrantNote =>
      'Yeni bir onay kaydı oluşturulana kadar izleme durdurulmuş olarak kalır. Tekrar onay verildiğinde bu çocuğun cihazlarında veri toplama devam eder.';

  @override
  String consentGrantRegion(String region) {
    return 'Ailenizin bölgesi ($region) ile kaydedilir. Başka bir bölgeden kayıt izlemeye yetki veremez.';
  }

  @override
  String get consentGrantDone =>
      'Onay kaydedildi. Bu çocuğun cihazlarında izleme devam ediyor.';

  @override
  String get consentGrantFailed =>
      'Onay kaydedilemedi. Bağlantınızı kontrol edin ve tekrar deneyin.';

  @override
  String get consentGrantForbidden => 'Yalnızca aile sahibi onay verebilir.';

  @override
  String get consentGrantBusy => 'Kaydediliyor…';

  @override
  String get consentRenewTitle => 'Onayı yenile';

  @override
  String get consentRenewNote =>
      'Onayın süresi yakında doluyor. Şimdi yenilemek izlemenin kesintisiz devam etmesini sağlar.';

  @override
  String get consentRegrantNotice =>
      'Bu çocuğun ebeveyni veya velisi olduğunuzu onaylayın.';

  @override
  String get consentWithdrawAction => 'Onayı geri çek';

  @override
  String get consentWithdrawOnlyOwner =>
      'Yalnızca aile sahibi onayı geri çekebilir.';

  @override
  String get consentWithdrawUnavailable =>
      'Geri çekilecek etkin bir onay kaydı yok.';

  @override
  String get consentWithdrawNote =>
      'Onayı geri çekmek izlemeyi durdurur. Daha önce toplanmış verileri silmez.';

  @override
  String get consentRevokeTitle => 'Onay geri çekilsin mi?';

  @override
  String consentRevokeWarning(String childName) {
    return 'Bu işlem $childName için izlemeyi durdurur. Cihaz eşleştirilmiş olarak kalır ve daha sonra tekrar onay verilebilir.';
  }

  @override
  String get consentRevokeStopsTitle => 'Hemen duracak işlemler';

  @override
  String get consentRevokeStopsCollection =>
      'Yeni veri toplama durur: konum, uygulama ve web etkinliği ile sohbet taramaları.';

  @override
  String get consentRevokeStopsAlerts =>
      'SOS, Ekran Süresi ve engellenen site uyarıları dahil tüm güvenlik uyarıları durur.';

  @override
  String get consentRevokeStopsRules =>
      'Her cihazda izleme duraklatılır. Kayıtlı kurallar korunur ancak tekrar onay verilene kadar uygulanmaz.';

  @override
  String get consentRevokeKeepsSafe =>
      'Onay geri çekilmişken de çocuğunuzun cihazının kilidini açabilir ve kullanımını sürdürebilirsiniz.';

  @override
  String get consentRevokeDataTitle => 'Daha önce toplanan verilere ne olur';

  @override
  String get consentRevokeDataRetained =>
      'Şu anda hiçbir şey silinmez veya anonimleştirilmez. Daha önce toplanan raporlar, uyarılar ve konum geçmişi, aşağıdaki süreler dolana kadar aile hesabınızda kalır.';

  @override
  String get consentRevokeDataRetention =>
      'Konum geçmişi ve SOS ile gönderilen konumlar 30 gün sonra silinir. Uygulama ve web sitesi etkinliği, aramalar ve mesaj alıntıları 90 gün sonra silinir. Uyarılar ve günlük uygulama kullanım toplamları 12 ay sonra silinir. Çocuğunuzun profilini veya aile hesabınızı silerseniz bu veriler daha erken silinir.';

  @override
  String get consentRevokeDataErase =>
      'Çocuğunuzun profilini silmek, verilerini aile hesabınızdan anında kaldıran ayrı bir işlemdir. Şifreli yedeklerin süresi 14 gün sonra dolar. Bu işlem, onayı geri çekmenin bir parçası değildir.';

  @override
  String consentRevokeTypePrompt(String childName) {
    return 'Onaylamak için $childName yazın';
  }

  @override
  String get consentRevokeTypeHint => 'Ad eşleşmelidir.';

  @override
  String consentRevokeMismatch(String childName) {
    return 'Bu, $childName ile eşleşmiyor.';
  }

  @override
  String get consentRevokeSubmit => 'Onayı şimdi geri çek';

  @override
  String get consentRevokeCancel => 'Onayı koru';

  @override
  String get consentRevokeBusy => 'Geri çekiliyor…';

  @override
  String get consentRevokeFailed =>
      'Onay geri çekilemedi. Hiçbir değişiklik yapılmadı. Bağlantınızı kontrol edin ve tekrar deneyin.';

  @override
  String get consentRevokeForbidden =>
      'Yalnızca aile sahibi onayı geri çekebilir. Hiçbir değişiklik yapılmadı.';

  @override
  String get consentRevokeDone => 'Onay geri çekildi. İzleme duraklatıldı.';

  @override
  String get consentRevokeNoActive =>
      'Etkin bir onay kaydı yoktu. Hiçbir değişiklik yapılmadı.';

  @override
  String consentRevokeDevices(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count cihaz için duraklatma sinyali sıraya alındı.',
      one: '1 cihaz için duraklatma sinyali sıraya alındı.',
      zero: 'Bağlı cihaz yoktu.',
    );
    return '$_temp0';
  }

  @override
  String get consentChildNameMissing =>
      'Çocuğunuzun adı yüklenemedi. Geri dönün ve tekrar deneyin.';

  @override
  String get refresh => 'Yenile';

  @override
  String get searchSafetyTitle => 'Arama güvenliği';

  @override
  String get searchSafetyLoadFailed =>
      'Arama etkinliği yüklenemedi. Bağlantınızı kontrol edin ve tekrar deneyin.';

  @override
  String get searchSafetyEmptyTitle => 'İşaretlenen arama algılanmadı';

  @override
  String get searchSafetyEmptyBody =>
      'Güvenli Arama zorunlu uygulaması ve içerik incelemesi desteklenen tüm tarayıcılarda ve uygulamalarda etkin.';

  @override
  String get searchSafetyVaultNotice =>
      'OSRA, aramaları tehlike belirtileri açısından kontrol eder ve şifreli olarak saklar.';

  @override
  String searchSafetyFlaggedCount(int count) {
    return 'İşaretlenen aramalar ($count)';
  }

  @override
  String get searchSafetyEngineFallback => 'Arama';

  @override
  String get searchSafetyEmptyQuery => '(Boş sorgu)';

  @override
  String get searchSafetyViewVault => 'Ayrıntıları gör';

  @override
  String searchSafetyVaultTitle(String query) {
    return 'Arama: \"$query\"';
  }

  @override
  String get digestPrefsTitle => 'Özet tercihleri';

  @override
  String get digestPrefsLoadFailed =>
      'Özet ayarları yüklenemedi. Bağlantınızı kontrol edin ve tekrar deneyin.';

  @override
  String get digestPrefsDailyTitle => 'Günlük e-posta özeti';

  @override
  String get digestPrefsDailyBody => 'Her akşam kısa bir özet';

  @override
  String get digestPrefsWeeklyTitle => 'Haftalık e-posta özeti';

  @override
  String get digestPrefsWeeklyBody => 'Haftada bir kez kapsamlı özet';

  @override
  String get digestPrefsPushTitle => 'Anlık bildirimler';

  @override
  String get digestPrefsPushBody =>
      'Kritik uyarılar anlık bildirim olarak gelir';

  @override
  String get digestPrefsEmailsLabel => 'Özet e-postaları';

  @override
  String get digestPrefsEmailsHelper => 'Özet raporu için';

  @override
  String get digestPrefsAddEmail => 'E-posta ekle';

  @override
  String get digestPrefsConfirmationSent =>
      'Onay gönderildi — doğrulanana kadar bu adrese özet gönderilmez';

  @override
  String get digestPrefsNotSent =>
      'Gönderilmedi. Tekrar denemek için yeniden kaydedin.';

  @override
  String get digestPrefsConfirmationLimited =>
      'Henüz gönderilmedi: bekleyen çok fazla onay var. Yarın tekrar deneyin.';

  @override
  String get digestPrefsTimezoneTitle =>
      'Özet saat dilimi (yerel gönderim saati)';

  @override
  String get digestPrefsTimezoneLabel => 'Saat dilimi';

  @override
  String get digestPrefsTimezoneLoading => 'Yükleniyor…';

  @override
  String get digestPrefsSendHour =>
      'Özet, yerel saat diliminize göre aşağıda gösterilen saatte gönderilir.';

  @override
  String get digestPrefsSavingSuffix => 'kaydediliyor…';

  @override
  String get digestPrefsSaving => 'Kaydediliyor…';

  @override
  String get digestPrefsSave => 'Tercihleri kaydet';

  @override
  String get digestPrefsRendering => 'Hazırlanıyor…';

  @override
  String get digestPrefsSendNow => 'Şimdi test özeti gönder';

  @override
  String get digestPrefsSaved => 'Özet tercihleri kaydedildi';

  @override
  String get digestPrefsSaveFailed =>
      'Özet ayarları kaydedilemedi. Bağlantınızı kontrol edin ve tekrar deneyin.';

  @override
  String digestPrefsTimezoneSet(String zone) {
    return 'Özet saat dilimi $zone olarak ayarlandı';
  }

  @override
  String get digestPrefsTimezoneFailed =>
      'Saat dilimi güncellenemedi. Bağlantınızı kontrol edin ve tekrar deneyin.';

  @override
  String get digestPrefsTestTitle => 'Test özeti';

  @override
  String get digestPrefsClose => 'Kapat';

  @override
  String get digestPrefsSendFailed =>
      'Test özeti gönderilemedi. Bağlantınızı kontrol edin ve tekrar deneyin.';

  @override
  String get digestPrefsNoDigests => 'Oluşturulan özet yok';

  @override
  String get digestPrefsChildFallback => 'Çocuk';

  @override
  String get mfaResetTitle => 'İki adımlı doğrulamayı sıfırla';

  @override
  String get mfaResetIntro =>
      'Bunu yalnızca kimlik doğrulama uygulamanızı ve tüm kurtarma kodlarınızı kaybettiyseniz kullanın. Hesap şifrenize, bu hesabın e-postasına erişime ve şunlardan birine ihtiyacınız olacak: çocuğunuzun telefonunda gösterilen bir kod veya kendi uygulamasından onay veren başka bir aile sahibi ya da ortak ebeveyn. Ardından iki adımlı doğrulama sıfırlanmadan önce 72 saatlik bir bekleme süresi vardır.';

  @override
  String get mfaResetSubmit => 'Sıfırlama iste';

  @override
  String get mfaResetFieldsRequired =>
      'E-posta adresinizi ve şifrenizi doldurun.';

  @override
  String get mfaResetInvalidCredentials => 'E-posta veya şifre hatalı.';

  @override
  String get mfaResetMfaNotEnabled =>
      'Bu hesapta iki adımlı doğrulama kapalı, bu nedenle sıfırlanacak bir şey yok. Şifrenizle giriş yapın.';

  @override
  String get mfaResetNoWitness =>
      'Bu hesabın aile tanığı yok: eşleştirilmiş bir çocuk cihazı ve başka bir aile sahibi veya ortak ebeveyn bulunmuyor. Bunlardan biri olmadan iki adımlı doğrulama sıfırlanamaz. Çocuğun telefonu artık eşleştirilmiş değilse başka bir e-posta adresiyle yeni bir hesap oluşturabilirsiniz.';

  @override
  String get mfaResetAlreadyPending =>
      'Bu hesap için bir sıfırlama isteği zaten 72 saatlik bekleme süresinde ve değiştirilemez. Bu isteği tamamlayın veya e-postasındaki bağlantıyla iptal edin.';

  @override
  String get mfaResetLimitReached =>
      '30 gün içinde en fazla 3 sıfırlama isteyebilirsiniz. Bu hesap şimdilik tüm hakkını kullandı.';

  @override
  String get mfaResetLinkExpired =>
      'Bu bağlantının süresi doldu veya zaten kullanıldı.';

  @override
  String get mfaResetEntry => 'Kurtarma kodunuz kalmadı mı? Sıfırlama isteyin';

  @override
  String get mfaResetSettingsEntry =>
      'Kimlik doğrulama uygulamanızı ve kurtarma kodlarınızı mı kaybettiniz?';

  @override
  String get mfaResetSetupNote =>
      'Giriş yönteminizi ve bu kodların tamamını kaybederseniz hesabınıza yalnızca ailenizin yardımıyla yeniden erişebilirsiniz: eşleştirilmiş bir çocuk telefonundaki kod ya da başka bir aile sahibinin veya ortak ebeveynin onayı.';

  @override
  String get mfaResetWaitingTitle => 'Sıfırlama sürüyor';

  @override
  String get mfaResetStageMailboxTitle => 'E-postanızı kontrol edin';

  @override
  String get mfaResetStageMailboxBody =>
      'Bu hesabın e-postasına gönderilen sıfırlama bağlantısını 30 dakika içinde açın. Bağlantıyı açtığınızda çocuğunuzun telefonunda 8 haneli bir kod görünür. Bunun yerine başka bir ebeveyn onay verecekse bunu kendi uygulamasından yapmalıdır.';

  @override
  String mfaResetMailboxExpires(String time) {
    return 'Bağlantı şu zamana kadar geçerlidir: $time.';
  }

  @override
  String mfaResetMailboxLinkGrace(String time) {
    return 'Bağlantının süresi doldu ($time). Daha önce açtıysanız kodu şimdi girin: bağlantı açıldıktan sonra 10 dakika boyunca geçerlidir.';
  }

  @override
  String get mfaResetCancelHint =>
      'Bu isteği durdurmak için bununla ilgili herhangi bir e-postadaki iptal bağlantısını açın. Kimlik doğrulama uygulamanızla giriş yapmak da isteği iptal eder.';

  @override
  String get mfaResetStageWitnessTitle =>
      'Çocuğunuzun telefonundaki kodu girin';

  @override
  String get mfaResetStageWitnessBody =>
      'Kod 8 hanelidir ve 10 dakika boyunca geçerlidir.';

  @override
  String mfaResetCodeExpires(String time) {
    return 'Kod şu zamana kadar geçerlidir: $time.';
  }

  @override
  String mfaResetAwaitingCoParent(String time) {
    return 'Ailenizdeki başka bir ebeveynin onayı bekleniyor (son zaman: $time).';
  }

  @override
  String get mfaResetHaveCode => 'Kod bende';

  @override
  String get mfaResetEnterCode => 'Kodu girin';

  @override
  String get mfaResetStageWindowTitle => '72 saatlik bekleme süresi başladı';

  @override
  String get mfaResetStageWindowBody =>
      'İstek daha önce iptal edilmezse bekleme süresi bittiğinde iki adımlı doğrulama sıfırlanır.';

  @override
  String mfaResetWindowEndsAt(String time) {
    return 'Bekleme süresi sona erme zamanı: $time.';
  }

  @override
  String get mfaResetWindowDue =>
      'Bekleme süresi bitti. Sıfırlamayı şimdi tamamlayabilirsiniz.';

  @override
  String get mfaResetDeadlinePassed =>
      'Bu bağlantının veya kodun süresi doldu. Yeni bir istek bunun yerini alır.';

  @override
  String get mfaResetFinish => 'Sıfırlamayı tamamla';

  @override
  String get mfaResetCancelKeep => 'Beklemeye devam et';

  @override
  String get mfaResetRequestNotFound => 'Bu istek artık mevcut değil.';

  @override
  String get mfaResetRequestNotOpen =>
      'Bu istek artık açık değil. En baştan tekrar başlayın.';

  @override
  String get mfaResetRequestExpired =>
      'Bu isteğin süresi doldu. En baştan tekrar başlayın.';

  @override
  String get mfaResetRequestCompleted => 'Bu istek zaten tamamlandı.';

  @override
  String get mfaResetRequestCancelled => 'Bu istek iptal edildi.';

  @override
  String get mfaResetWitnessRequired =>
      'Tanık doğrulama adımı henüz tamamlanmadı.';

  @override
  String get mfaResetWindowOpen =>
      'Bekleme süresi henüz bitmedi. Hiçbir değişiklik yapılmadı.';

  @override
  String get mfaResetWitnessDispatchFailed =>
      'Kod çocuğunuzun telefonuna gönderilemedi. Birazdan tekrar sıfırlama isteyin.';

  @override
  String get mfaResetUnavailable =>
      'Sıfırlama hizmeti şu anda kullanılamıyor. Birazdan tekrar deneyin.';

  @override
  String get mfaResetFinishTitle => 'Sıfırlamayı tamamlayın';

  @override
  String get mfaResetFinishBody =>
      'Bu hesabın e-posta adresini ve şifresini girin. İki adımlı doğrulama temizlenir ve yeni bir kimlik doğrulama uygulaması kurarsınız.';

  @override
  String get mfaResetFinishSubmit => 'İki adımlı doğrulamayı sıfırla';

  @override
  String get mfaResetWitnessTitle => 'Sıfırlama kodunu girin';

  @override
  String get mfaResetWitnessIntro =>
      'Çocuğunuzun telefonunda gösterilen 8 haneli kodu yazın. Kod 10 dakika boyunca geçerlidir ve 5 hatalı giriş bu isteği sonlandırır.';

  @override
  String get mfaResetWitnessLabel => '8 haneli kod';

  @override
  String get mfaResetWitnessSubmit => 'Kodu kontrol et';

  @override
  String get mfaResetWitnessEnterCode => '8 haneli kodu girin.';

  @override
  String get mfaResetWitnessInvalid =>
      'Bu kod kabul edilmedi veya süresi doldu. Çocuğunuzun telefonundaki kodu kontrol edin ve tekrar deneyin.';

  @override
  String mfaResetWitnessAttemptsLeft(int count) {
    return 'Bu kod kabul edilmedi. Kalan deneme: $count.';
  }

  @override
  String get mfaResetWitnessTooMany =>
      'Çok fazla hatalı kod girildi. Bu istek sona erdi; en baştan tekrar başlayın.';

  @override
  String get mfaResetApproveTitle => 'Sıfırlama isteğini onaylayın';

  @override
  String get mfaResetApproveIntro =>
      'Ailenizdeki başka bir ebeveyn, kimlik doğrulama uygulamasını ve kurtarma kodlarını kaybettiği için iki adımlı doğrulamasını sıfırlama isteği gönderdi. Onaylamak 72 saatlik bir bekleme süresi başlatır. Bekleme süresince o ebeveynin giriş yapması isteği iptal eder.';

  @override
  String get mfaResetApproveAction => 'Onayla';

  @override
  String get mfaResetDeclineAction => 'Reddet';

  @override
  String get mfaResetDeclineTitle => 'Bu istek reddedilsin mi?';

  @override
  String get mfaResetDeclineBody =>
      'Sıfırlama gerçekleşmez ve iki adımlı doğrulama olduğu gibi kalır.';

  @override
  String get mfaResetDeclineConfirm => 'İsteği reddet';

  @override
  String get mfaResetApproved =>
      'Onaylandı. 72 saatlik bekleme süresi başladı.';

  @override
  String get mfaResetDeclined => 'Reddedildi. İstek iptal edildi.';

  @override
  String get mfaResetApproveRole =>
      'Sıfırlama isteğini yalnızca bir aile sahibi veya ortak ebeveyn onaylayabilir ya da reddedebilir.';

  @override
  String get mfaResetApproveForbidden =>
      'Bu isteği onaylayamaz veya reddedemezsiniz.';

  @override
  String get mfaResetApproveNeedsId =>
      'Bu ekranı istekle ilgili bildirimden açın.';

  @override
  String mfaResetApproveIntroNamed(String name, String role) {
    return '$name ($role), kimlik doğrulama uygulamasını ve kurtarma kodlarını kaybettiği için iki adımlı doğrulamayı sıfırlamak istedi. Onaylamanız 72 saatlik bekleme süresini başlatır. Bu süre içinde $name tarafından yapılan bir giriş isteği iptal eder.';
  }

  @override
  String get mfaResetApproveAlready =>
      'Bu istek için tanık onayı zaten alındı. 72 saatlik bekleme süresi işliyor; iptal etmek için isteği hâlâ reddedebilirsiniz.';

  @override
  String get mfaResetRoleOwner => 'aile sahibi';

  @override
  String get mfaResetRoleCoParent => 'ortak ebeveyn';

  @override
  String get mfaResetRoleGuardian => 'veli';

  @override
  String get mfaResetRoleFamilyMember => 'aile üyesi';

  @override
  String get mfaResetPendingSectionTitle => 'Sizi bekleyen sıfırlama istekleri';

  @override
  String mfaResetPendingBanner(String name, String role) {
    return '$name ($role), iki adımlı doğrulamayı sıfırlamak istedi.';
  }

  @override
  String get mfaResetPendingReview => 'İncele';

  @override
  String mfaResetPendingMore(int count) {
    return 've $count istek daha';
  }

  @override
  String mfaResetPendingAlreadyWaiting(String role) {
    return '$role — tanık onayı alındı, 72 saatlik bekleme süresi işliyor';
  }

  @override
  String get mfaResetResumeTitle => 'Sıfırlamaya devam et';

  @override
  String get mfaResetResumeBody =>
      'Bu telefonda kayıtlı bir sıfırlama isteği hâlâ mevcut. Durumunu görmek için hesap şifrenizi girin. Şifreniz yalnızca bu kontrol için kullanılır ve kaydedilmez.';

  @override
  String get mfaResetResumePasswordRequired =>
      'Devam etmek için şifrenizi girin.';

  @override
  String get mfaResetResumeSubmit => 'Devam et';

  @override
  String get mfaResetResumeNone =>
      'Bu telefonda kayıtlı bir sıfırlama isteği yok.';

  @override
  String get mfaResetStartNewRequest => 'Yeni istek başlat';

  @override
  String get mfaResetTerminalTitle => 'Bu sıfırlama isteği sona erdi';

  @override
  String get mfaResetTerminalSigninCancelled =>
      'Başarılı bir giriş, sıfırlama isteğini iptal ettiği için hiçbir değişiklik yapılmadı. İki adımlı doğrulamayı hâlâ sıfırlamanız gerekiyorsa yeni bir istek başlatın.';

  @override
  String get mfaResetTerminalCancelled =>
      'Bu istek iptal edildiği için hiçbir değişiklik yapılmadı. İki adımlı doğrulamayı hâlâ sıfırlamanız gerekiyorsa yeni bir istek başlatın.';

  @override
  String get mfaResetTerminalExpired =>
      'Bu isteğin süresi tamamlanmadan dolduğu için hiçbir değişiklik yapılmadı. Hazır olduğunuzda yeni bir istek başlatın.';

  @override
  String get mfaResetTerminalTooManyAttempts =>
      'Beş hatalı kod girişi bu isteği sonlandırdığı için hiçbir değişiklik yapılmadı. Kodu gösteren çocuk telefonu yanınızdayken yeni bir istek başlatın.';

  @override
  String get mfaResetTerminalCompleted =>
      'Bu sıfırlama tamamlandı. Yeni kimlik doğrulama uygulamanızla giriş yapın; henüz kurmadıysanız önce kurulumu yapın.';

  @override
  String get mfaResetTerminalNotFound =>
      'Bu istek artık mevcut olmadığı için hiçbir değişiklik yapılmadı. Baştan başlayın.';

  @override
  String get mfaResetTerminalUnknown =>
      'Bu istek sürdürülemiyor ve hiçbir değişiklik yapılmadı. Yeni bir istek başlatın.';

  @override
  String get mfaResetStageWitnessTitleResumed => 'Tanık adımı bekleniyor';

  @override
  String get mfaResetStageWitnessBodyResumed =>
      'Çocuğunuzun telefonunda 8 haneli bir kod görünüyorsa aşağıya girin. Bunun yerine başka bir aile sahibi veya ortak ebeveyn onaylıyorsa işlemi kendi uygulamasından yapmalıdır; onay verildiğinde bu istek ilerler.';

  @override
  String get digestPrefsSendHourLabel => 'Gönderim saati';

  @override
  String get alertTitleSos => 'SOS düğmesine basıldı';

  @override
  String get alertTitleBlockedSite => 'Engellenen site';

  @override
  String get alertTitleSuggestiveSite =>
      'Yaşına uygun olmayabilecek bir web sitesini ziyaret etti';

  @override
  String alertBodySuggestiveSite(String childName, String site) {
    return '$childName, $site sitesini açtı.';
  }

  @override
  String get alertActionBlockSite => 'Bu siteyi engelle';

  @override
  String alertActionBlockSiteDone(String childName) {
    return '$childName için engellendi';
  }

  @override
  String get alertActionBlockSiteFailed => 'Site engellenemedi. Tekrar dene.';

  @override
  String get blockedSiteNamesNotCollected =>
      'Site adları henüz toplanmadığı için yalnızca engelleme bilgisi gösterilir.';

  @override
  String get blockedSiteNameDeleted => 'Sitenin adı 90 gün sonra silinir.';

  @override
  String get blockedSiteNameWithheld =>
      'Aile sahibiniz size site adlarına erişim verebilir.';

  @override
  String alertBodySuggestiveSiteNoName(String childName) {
    return '$childName, yaşına uygun olmayabilecek bir site açtı.';
  }

  @override
  String get alertTitleDailyLimit => 'Günlük sınıra ulaşıldı';

  @override
  String get alertTitleAppBlocked => 'Uygulama engellendi';

  @override
  String get alertTitleTimeRequest => 'Ek süre isteği';

  @override
  String get alertTitleGeofence => 'Yer uyarısı';

  @override
  String get alertTitleAiConcern => 'Endişe verici içerik';

  @override
  String get alertTitleCyberbullying => 'Olası siber zorbalık';

  @override
  String get alertTitleSelfHarm => 'Olası kendine zarar verme riski';

  @override
  String get alertTitleGrooming => 'Olası çevrimiçi istismar';

  @override
  String get alertTitleTamper => 'Korumaya müdahale edildi';

  @override
  String get alertTitleBlockBypass => 'Bir uygulama engeli aştı';

  @override
  String get alertCallBypassNote =>
      'Arama uygulaması engellendi ancak araması engel ekranının altında devam etti. OSRA başka bir uygulamanın aramasını sonlandıramaz; bu nedenle arama bitene kadar ekran engelli kalır.';

  @override
  String get alertTitleDataCleared =>
      'Bir telefonda OSRA Kids verileri temizlendi';

  @override
  String get alertTitleAppUninstalled => 'OSRA Kids kaldırıldı';

  @override
  String get alertTitleLockScreenMissing => 'Kilit ekranı gösterilmiyor';

  @override
  String get alertTitleProtectionRemovedForUninstall =>
      'OSRA koruması kapatıldı';

  @override
  String get alertTitleVpnDetected => 'VPN algılandı';

  @override
  String get alertTitleInstallRequest => 'Yeni uygulama yüklendi';

  @override
  String get alertTitleAppFirstUsed => 'Yeni uygulama ilk kez kullanıldı';

  @override
  String get alertTitleUnknownContact => 'Bilinmeyen kişi';

  @override
  String get alertTitleGeneric => 'Uyarı';

  @override
  String get alertPushTitleGeneric => 'OSRA uyarısı';

  @override
  String get alertPushBodyGeneric =>
      'Ayrıntıları görmek için OSRA\'yı açın.\nAilenizi her an koruyoruz.';

  @override
  String alertSosWhereMinutes(int n, String coords) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: 'Son konum: $coords, $n dk önce',
      one: 'Son konum: $coords, 1 dk önce',
    );
    return '$_temp0';
  }

  @override
  String alertSosWhereHours(int n, String coords) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: 'Son konum: $coords, $n saatten uzun süre önce',
      one: 'Son konum: $coords, 1 saatten uzun süre önce',
    );
    return '$_temp0';
  }

  @override
  String alertSosBannerToday(String time) {
    return 'Saat $time.';
  }

  @override
  String alertSosBannerTodayLate(String time) {
    return 'Saat $time. Geç ulaştı.';
  }

  @override
  String alertSosBannerYesterday(String time) {
    return 'Dün $time.';
  }

  @override
  String alertSosBannerYesterdayLate(String time) {
    return 'Dün $time. Geç ulaştı.';
  }

  @override
  String alertSosBannerDate(String date, String time) {
    return '$date $time.';
  }

  @override
  String alertSosBannerDateLate(String date, String time) {
    return '$date $time. Geç ulaştı.';
  }

  @override
  String alertSosReceivedToday(String time) {
    return 'Ulaşma saati: $time.';
  }

  @override
  String alertSosReceivedYesterday(String time) {
    return 'Ulaşma saati: dün $time.';
  }

  @override
  String alertSosReceivedDate(String date, String time) {
    return 'Ulaşma saati: $date $time.';
  }

  @override
  String alertSosReceivedWhen(String when) {
    return 'SOS uyarısı ulaştı ($when).';
  }

  @override
  String get alertSosLocationNoTime =>
      'Bu konumun alındığı zaman bilinmiyor. Haritada görmek için dokunun.';

  @override
  String alertSosWhereNoTime(String coords) {
    return 'Son konum: $coords. Bu konumun alındığı zaman bilinmiyor.';
  }

  @override
  String alertSosPressedWhen(String when) {
    return 'SOS düğmesine basıldı ($when).';
  }

  @override
  String alertSosPressedLate(String when) {
    return 'SOS düğmesine basıldı ($when). Uyarı geç ulaştı.';
  }

  @override
  String alertSosLocationMinutes(int n) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: '$n dk önceki konum. Haritada görmek için dokunun.',
      one: '1 dk önceki konum. Haritada görmek için dokunun.',
    );
    return '$_temp0';
  }

  @override
  String alertSosLocationHours(int n) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: '$n saatten uzun süre önceki konum. Haritada görmek için dokunun.',
      one: '1 saatten uzun süre önceki konum. Haritada görmek için dokunun.',
    );
    return '$_temp0';
  }

  @override
  String alertLocationAccuracy(int m) {
    return 'yaklaşık $m m doğrulukta';
  }

  @override
  String get alertCopyCoordinates => 'Koordinatları kopyala';

  @override
  String get alertCoordinatesCopied => 'Koordinatlar kopyalandı';

  @override
  String get alertOpenInMaps => 'Haritalar\'da aç';

  @override
  String get alertShowOnMap => 'Haritada göster';

  @override
  String get riskSelfHarm => 'Kendine zarar verme';

  @override
  String get riskSubstanceUse => 'Madde kullanımı';

  @override
  String get riskSubstanceAbuse => 'Madde kötüye kullanımı';

  @override
  String get riskAdultContent => 'Yetişkin içeriği';

  @override
  String get riskSexualContent => 'Cinsel içerik';

  @override
  String get riskCyberbullying => 'Siber zorbalık';

  @override
  String get riskGrooming => 'Çevrimiçi istismar';

  @override
  String get riskViolence => 'Şiddet';

  @override
  String get riskHateSpeech => 'Nefret söylemi';

  @override
  String get riskAiConcern => 'Endişe verici içerik';

  @override
  String get riskLateNight => 'Gece geç saatte';

  @override
  String get phoneSetupOtherSpaceClone =>
      'Bu telefonda klonlanmış uygulamaları (aynı uygulamanın birden fazla kopyasını) çalıştırabilen başka bir güvenli alan bulunuyor. Telefonun Ayarlar bölümünden kapatılana kadar OSRA burayı izleyemeyebilir.';

  @override
  String get phoneSetupOtherSpaceWork =>
      'Bu telefonda bir iş profili bulunuyor.';

  @override
  String get phoneSetupOtherSpaceOther =>
      'Bu telefonda başka bir alan bulunuyor. OSRA bunun içindeki uygulamalara ulaşamayabilir.';

  @override
  String get phoneSetupTitle => 'Telefon kurulumu';

  @override
  String get phoneSetupNeverReported =>
      'Bu telefon henüz neler yapabildiğini bildirmedi.';

  @override
  String phoneSetupReported(Object age) {
    return 'Son bildirim: $age';
  }

  @override
  String phoneSetupStale(Object age) {
    return 'Son bildirim: $age — telefon henüz güncellenmemiş olabilir.';
  }

  @override
  String get phoneSetupFixList => 'Telefonda düzeltilmesi gerekenler';

  @override
  String get phoneSetupNothingMissing =>
      'Bu telefonun ihtiyaç duyduğu tüm izinler tamam.';

  @override
  String phoneSetupOtherSpaces(Object count) {
    return 'Bu telefondaki diğer alanlar: $count';
  }

  @override
  String get phoneSetupFeatureLockScreen => 'Kilit ekranı';

  @override
  String get phoneSetupFeaturePauseScreen => 'Duraklatma ekranı';

  @override
  String get phoneSetupFeatureAppBlocking => 'Uygulama engelleme';

  @override
  String get phoneSetupFeatureScreenTime => 'Ekran Süresi';

  @override
  String get phoneSetupFeatureWebFilter => 'Web filtresi';

  @override
  String get phoneSetupFeaturePauseInternet => 'İnterneti duraklat';

  @override
  String get phoneSetupFeatureLocation => 'Konum';

  @override
  String get phoneSetupFeatureUninstallGuard => 'Kaldırma koruması';

  @override
  String get phoneSetupFeatureNotificationScan => 'Bildirim taraması';

  @override
  String get phoneSetupFeatureCallSmsLog => 'Aramalar ve mesajlar';

  @override
  String get phoneSetupFeatureChildAccountAdmin => 'Standart hesap';

  @override
  String get phoneSetupStateReady => 'Hazır';

  @override
  String get phoneSetupStateDegraded => 'Sınırlı';

  @override
  String get phoneSetupStateUnavailable => 'Kullanılamıyor';

  @override
  String get phoneSetupStateNotSupported => 'Bu sürümde yok';

  @override
  String get grantAccessibility => 'Erişilebilirlik servisi';

  @override
  String get grantUsageAccess => 'Kullanım Erişimi';

  @override
  String get grantOverlay => 'Diğer uygulamaların üzerinde göster';

  @override
  String get grantDeviceAdmin => 'Cihaz Yöneticisi';

  @override
  String get grantWebFilter => 'Web filtresi';

  @override
  String get grantLocation => 'Konum (her zaman izin ver)';

  @override
  String get grantPrivateDns => 'Özel DNS';

  @override
  String get grantBattery => 'Pil: kısıtlamasız';

  @override
  String get grantUsbDebugging => 'USB hata ayıklama kapalı';

  @override
  String get grantInstallUpdates =>
      'OSRA Kids\'in kendi güncellemelerini yüklemesine izin ver';

  @override
  String get phoneSetupUpdateStale =>
      'Bu telefon en son OSRA Kids güncellemesini denetleyemedi.';

  @override
  String get updateWindowsFirstTitle => 'Önce Windows\'u güncelleyin';

  @override
  String get updateWindowsFirstBody =>
      'Windows\'un tüm güncellemeleri yüklenene kadar OSRA Kids bu bilgisayarda güncellenemez.';

  @override
  String get phoneSetupRulesNotActive =>
      'Son kurallarınız bu iPhone\'da henüz etkin değil. İnternete bağlıyken bu iPhone\'da OSRA Kids\'i açın; uygulama yeniden deneyecektir.';

  @override
  String get grantNotificationListener => 'Bildirim erişimi';

  @override
  String get grantNotifications => 'OSRA Kids bildirimleri';

  @override
  String phoneSetupOffSince(String time) {
    return '$time itibarıyla kapalı';
  }

  @override
  String get grantFullScreenIntent => 'Tam ekran uyarıları';

  @override
  String get grantMiuiPopup => 'Arka planda açılır pencereler';

  @override
  String get grantFamilyControls => 'Ekran Süresi (Family Controls)';

  @override
  String get grantBackgroundRefresh => 'Arka planda uygulama yenileme';

  @override
  String get appGroupsTitle => 'Bu iPhone\'daki uygulama grupları';

  @override
  String get appsTabAndroidHeading => 'Android uygulamaları';

  @override
  String get appsTabIphoneHeading => 'iPhone uygulamaları';

  @override
  String get appGroupsEditorNote =>
      'iPhone uygulamalarını Uygulamalar sekmesinden yönetin. Bu ekrandaki kurallar yalnızca Android uygulamaları için geçerlidir.';

  @override
  String get appGroupsBlockOnlyAdds =>
      'Bu anahtarı kapatmak, doğrudan iPhone üzerinde ayarlanan bir engeli kaldırmaz.';

  @override
  String appGroupsCounts(Object apps, Object categories, Object sites) {
    return 'Uygulamalar $apps · Kategoriler $categories · Web siteleri $sites';
  }

  @override
  String get appGroupsBlock => 'Engelle';

  @override
  String get appGroupsSaveFailed => 'Değişiklik kaydedilemedi. Tekrar deneyin.';

  @override
  String get setupMonitoringTitle =>
      'OSRA sizin için hangi uygulamaları izlesin?';

  @override
  String get setupMonitoringAppBarTitle => 'Sosyal uygulamalar';

  @override
  String get setupMonitoringIntro =>
      'OSRA, bu uygulamalardaki mesajları zorbalık, çevrimiçi istismar veya kendine zarar verme belirtilerine karşı kontrol eder ve bir şey bulduğunda sizi bilgilendirir. İstediğiniz uygulamaları seçin; bunu kurallardan istediğiniz zaman değiştirebilirsiniz.';

  @override
  String get setupMonitoringConsent =>
      'İşaretlenen bir mesaj alıntısı 90 gün, uyarı ise 12 ay boyunca saklanır. Seçmediğiniz bir uygulamadan hiçbir şey okunmaz.';

  @override
  String get setupMonitoringContinue => 'Devam et';

  @override
  String get appRuleHiddenOnIphone =>
      'iPhone\'da bu uygulama, OSRA Kids ekranını göstermek yerine gizlenir.';

  @override
  String get alertTitleRing => 'Telefon çaldırma';

  @override
  String alertBodyRingChildDismissed(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          'Çaldırma uyarısı telefonda $countString kez kapatıldı. Hâlâ çalıyor.',
      one: 'Çaldırma uyarısı telefonda kapatıldı. Tekrar çalıyor.',
    );
    return '$_temp0';
  }

  @override
  String get alertBodyRingPinStopped =>
      'Çaldırma, telefonda ebeveyn PIN\'i ile durduruldu.';

  @override
  String get alertBodyRingParentStopped =>
      'Bir ebeveyn çaldırmayı OSRA uygulamasından durdurdu.';

  @override
  String get alertBodyRingTimedOut =>
      'Çaldırma 5 dakika sonra kendiliğinden sona erdi.';

  @override
  String get alertBodyRingAfterRestart =>
      'Telefon yeniden başlatıldıktan sonra çaldırma sona erdi.';

  @override
  String get commandRefusedRingUnsupportedOs =>
      'Bu iPhone henüz çaldırılamıyor. iOS 26 veya üzeri gerekir.';

  @override
  String commandRefusedRingAlarmPermission(String device) {
    return '$device çalmadı: Bu cihazda çaldırma kapalı. Çocuğunuzdan o cihazda OSRA Kids\'i açıp Ayarlar\'dan çaldırmayı açmasını isteyin.';
  }

  @override
  String get webSiteNamesOnlyNote =>
      'Bu telefonun bağlandığı sitelerin ve çevrimiçi hizmetlerin adlarıdır; açılan sayfalar değildir. 90 gün saklanır.';

  @override
  String webSiteVisits(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count kez ziyaret edildi',
      one: '1 kez ziyaret edildi',
    );
    return '$_temp0';
  }

  @override
  String webSiteSeenRange(String first, String last) {
    return '$first – $last';
  }

  @override
  String webSitesSummary(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count site ziyaret edildi',
      one: '1 site ziyaret edildi',
      zero: 'Hiç site ziyaret edilmedi',
    );
    return '$_temp0';
  }

  @override
  String get showPassword => 'Şifreyi göster';

  @override
  String get hidePassword => 'Şifreyi gizle';

  @override
  String get passwordMinHint => 'En az 12 karakter.';

  @override
  String get familyNameHelper =>
      'Davet ettiğiniz diğer ebeveynler bunu görecektir.';

  @override
  String get errorNoConnection =>
      'OSRA\'ya ulaşılamıyor. İnternet bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String get errorCheckServerAddress =>
      'Bir sunucu adresi belirlediyseniz onu da kontrol edin.';

  @override
  String get errorServerUnavailable =>
      'OSRA şu anda yanıt vermiyor. Birkaç dakika sonra tekrar deneyin.';

  @override
  String get errorSomethingWentWrong => 'Bir sorun oluştu. Tekrar deneyin.';

  @override
  String get authSignInFailed => 'Bir sorun oluştu. Tekrar deneyin.';

  @override
  String get authMfaReenrollRequired =>
      'İki adımlı doğrulamanız sıfırlandı ancak yeni kimlik doğrulama uygulaması henüz kurulmadı. \"Kimlik doğrulama uygulamanızı mı kaybettiniz?\" seçeneğine dokunun ve yeniden sıfırlama isteyin.';

  @override
  String get familyInviteFailed =>
      'Davet gönderilemedi. E-posta adresini kontrol edip tekrar deneyin.';

  @override
  String get digestPrefsTimezonePickerTitle => 'Saat dilimi seçin';

  @override
  String get digestPrefsTimezoneSearchHint =>
      'Şehir veya saat farkı arayın (örneğin Dubai, +4)';

  @override
  String get digestPrefsTimezoneEmpty => 'Eşleşen saat dilimi yok';

  @override
  String get alertDeviceRestartedTitle => 'Cihaz yeniden başlatıldı';

  @override
  String get alertCategoryDeviceRestarted => 'Cihaz yeniden başlatma';

  @override
  String alertAtTime(String time) {
    return 'saat $time';
  }

  @override
  String alertYesterdayAtTime(String time) {
    return 'dün saat $time';
  }

  @override
  String alertOnDateAtTime(String date, String time) {
    return '$date saat $time';
  }

  @override
  String alertDetailSent(String when) {
    return 'Gönderildi: $when';
  }

  @override
  String alertDetailRecorded(String when) {
    return 'OSRA kaydetti: $when';
  }

  @override
  String alertDeviceRestartedBodyMinutes(
      String device, String when, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes dakika sonra',
      one: '1 dakika sonra',
      zero: '1 dakikadan kısa sürede',
    );
    return '$device yeniden başlatıldı ($when) ve $_temp0 tekrar çevrimiçi oldu.';
  }

  @override
  String alertDeviceRestartedBodyHours(String device, String when, int hours) {
    String _temp0 = intl.Intl.pluralLogic(
      hours,
      locale: localeName,
      other: '$hours saat',
      one: '1 saat',
    );
    return '$device yeniden başlatıldı ($when) ve yaklaşık $_temp0 sonra tekrar çevrimiçi oldu.';
  }

  @override
  String get alertTitleSocialConcern => 'Sosyal güvenlik uyarısı';

  @override
  String get alertTitleGamingChat => 'Oyun sohbeti uyarısı';

  @override
  String get alertCategorySocialConcern => 'Sosyal güvenlik';

  @override
  String get alertCategoryGamingChat => 'Oyun sohbeti';

  @override
  String socialAlertFlaggedInApp(String app) {
    return '$app uygulamasında inceleme için işaretlendi';
  }

  @override
  String get socialAlertOpenActivity => 'Sosyal etkinliği aç';

  @override
  String get socialAlertPreviewNoPermissionTitle =>
      'Önizleme hesabınız için kullanılamıyor';

  @override
  String get socialAlertPreviewNoPermissionBody =>
      'Şifrelenmiş önizlemeyi görüntülemek için aile sahibinden Sosyal erişimini etkinleştirmesini isteyin. Uyarı ayrıntıları ve konuşma rehberi burada kullanılabilir olmaya devam eder.';

  @override
  String get socialAlertPreviewExpiredTitle => 'Önizleme artık kullanılamıyor';

  @override
  String get socialAlertPreviewExpiredBody =>
      'Şifrelenmiş önizlemenin süresi doldu veya bu uyarı için saklanmadı. Uyarı ayrıntıları ve konuşma rehberi burada kayıtlı kalır.';

  @override
  String get socialAlertUnavailableTitle => 'Uyarı kullanılamıyor';

  @override
  String get socialAlertUnavailableBody =>
      'Bu uyarı bulunamadı. Son etkinlikleri incelemek için Uyarılar bölümünü açın.';

  @override
  String get socialAlertViewAll => 'Tüm uyarılar';

  @override
  String get locationUpdatedJustNow => 'Az önce güncellendi';

  @override
  String locationUpdatedMinutes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count dk önce güncellendi',
      one: '1 dk önce güncellendi',
    );
    return '$_temp0';
  }

  @override
  String locationUpdatedHours(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count saat önce güncellendi',
      one: '1 saat önce güncellendi',
    );
    return '$_temp0';
  }

  @override
  String locationUpdatedDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count gün önce güncellendi',
      one: '1 gün önce güncellendi',
    );
    return '$_temp0';
  }

  @override
  String get locationUpdatedUnknown => 'Güncelleme zamanı bilinmiyor';

  @override
  String get locationFindingAddress => 'Adres bulunuyor…';

  @override
  String get locationAddressUnavailable => 'Adres kullanılamıyor';

  @override
  String locationMapSemantics(String name) {
    return '$name konumunu gösteren harita';
  }

  @override
  String get locationRecentre => 'Son konuma ortala';

  @override
  String get undo => 'Geri al';

  @override
  String hoursShort(int hours) {
    return '$hours sa';
  }

  @override
  String get appStateAllowed => 'İzin verildi';

  @override
  String get appStateBlocked => 'Engellendi';

  @override
  String appStateLimit(String limit) {
    return 'Günlük $limit sınır';
  }

  @override
  String appAllowedSnack(String app) {
    return '$app uygulamasına izin verildi';
  }

  @override
  String appLimitSnack(String app, String limit) {
    return '$app için günlük sınır: $limit';
  }

  @override
  String appsFilterAll(int count) {
    return 'Tümü ($count)';
  }

  @override
  String appsFilterBlocked(int count) {
    return 'Engellenen ($count)';
  }

  @override
  String appsFilterLimited(int count) {
    return 'Süre sınırları ($count)';
  }

  @override
  String get appsNoMatch => 'Eşleşen uygulama yok';

  @override
  String get appsSentToPhone => 'Telefona gönderildi';

  @override
  String get appsNotYetOnIphone => 'iPhone\'da henüz kullanılamıyor';

  @override
  String iphoneAppDetailsTitle(String child) {
    return 'Uygulama ayrıntıları $child adlı çocuğun iPhone\'unda kalır';
  }

  @override
  String iphoneAppDetailsBody(String child) {
    return 'Apple, uygulama listesini ve kullanım dakikalarını diğer uygulamalarla paylaşmaz. Yine de $child adlı çocuğun iPhone\'undan uygulamaları engelleyebilir ve sınır koyabilirsiniz.';
  }

  @override
  String get iphoneAppDetailsHowItWorks => 'Nasıl çalışır';

  @override
  String screenTimeShownOnIphone(String child) {
    return 'Ekran süresi: $child adlı çocuğun iPhone\'unda gösterilir';
  }

  @override
  String get iphoneHowItWorksTitle =>
      'iPhone\'da uygulama kontrolü nasıl çalışır';

  @override
  String iphoneHowItWorksStep1(String child) {
    return '$child adlı çocuğun iPhone\'unda OSRA Kids\'i açın ve yönetmek istediğiniz uygulamaları gruplayın.';
  }

  @override
  String get iphoneHowItWorksStep2 =>
      'Her uygulama grubu telefonunuzdaki OSRA\'da görünür; dilediğiniz zaman engelleyebilir veya izin verebilirsiniz.';

  @override
  String iphoneHowItWorksStep3(String child) {
    return 'Uygulama başına kullanım dakikalarını görmek için $child adlı çocuğun iPhone\'unda Ayarlar > Ekran Süresi\'ni açın.';
  }

  @override
  String get appAboutThisApp => 'Bu uygulama hakkında';

  @override
  String appBlockedNamedSnack(String app) {
    return '$app engellendi';
  }

  @override
  String get socialCheckMessagesIn =>
      'Mesajların kontrol edileceği uygulamalar';

  @override
  String socialNotOnChildPhone(String child, int count) {
    return '$child cihazında yüklü değil ($count)';
  }

  @override
  String get socialChecking => 'Kontrol ediliyor';

  @override
  String get socialOff => 'Kapalı';

  @override
  String get socialCommentsAndChats => 'Yorumlar ve sohbetler';

  @override
  String socialSearchedRow(String query) {
    return 'Aranan: “$query”';
  }

  @override
  String get socialNewAppsBanner =>
      'Artık YouTube, Telegram, Reddit ve Messenger uygulamalarını da seçebilirsiniz.';

  @override
  String get socialPrivacyLine =>
      'OSRA yalnızca endişe verici mesajları işaretler. Hiçbir zaman tüm sohbetleri size göstermez.';

  @override
  String get socialInAppSearchTitle => 'Diğer uygulamalardaki aramalar';

  @override
  String get socialInAppSearchDesc =>
      'Oyun, video ve alışveriş gibi uygulamalardaki aramaları kontrol et. Harita, bankacılık, sağlık ve yardım hattı uygulamaları asla kontrol edilmez.';

  @override
  String get selectAll => 'Tümünü seç';

  @override
  String socialAlertCountTitle(int count, String app) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$app uygulamasında $count endişe verici mesaj',
      one: '$app uygulamasında 1 endişe verici mesaj',
    );
    return '$_temp0';
  }

  @override
  String socialAlertFromContactOnly(String contact) {
    return 'Gönderen: $contact';
  }

  @override
  String socialAlertLatestAt(String time) {
    return 'Son: $time';
  }

  @override
  String get socialAlertUnknownContact => 'bilinmeyen bir kişi';

  @override
  String socialAlertMorePush(int count, String child, String app) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$child için $app uygulamasında $count endişe verici mesaj daha',
      one: '$child için $app uygulamasında 1 endişe verici mesaj daha',
    );
    return '$_temp0';
  }

  @override
  String socialAlertNewSince(int count) {
    return '+$count yeni';
  }

  @override
  String phoneSetupStepsLeftThisPhone(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count adım',
      one: '1 adım',
    );
    return 'Bu telefonun kurulumu: $_temp0 kaldı';
  }

  @override
  String get phoneSetupProtected => 'Bu telefon koruma altında.';

  @override
  String phoneSetupStepsLeft(String childName, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count adım',
      one: '1 adım',
    );
    return '$childName için telefon kurulumu: $_temp0 kaldı';
  }

  @override
  String get alertTitleSetupComplete => 'Telefon koruma altında';

  @override
  String get alertTitleSetupIncomplete =>
      'Telefon kurulumu dikkat gerektiriyor';

  @override
  String alertBodySetupCompleted(String childName) {
    return '$childName için telefon koruma altında.';
  }

  @override
  String alertBodySetupIncomplete(String childName, int count, String steps) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count adım',
      one: '1 adım',
    );
    return '30 dakika geçmesine rağmen $childName için telefon kurulumunda $_temp0 kaldı$steps.';
  }

  @override
  String alertBodySetupIncompleteGeneric(String childName) {
    return '30 dakika geçmesine rağmen $childName için telefon kurulumu hâlâ tamamlanmadı.';
  }

  @override
  String alertBodyDataCleared(String model) {
    return '$model cihazına OSRA Kids yeniden yüklendi. Tekrar eşleştirilene kadar koruması kapalıydı.';
  }

  @override
  String alertBodyAppUninstalled(String childName, String model) {
    return '$childName için kullanılan $model cihazından OSRA Kids kaldırıldı.';
  }

  @override
  String alertBodyLockScreenMissing(String model) {
    return 'OSRA şu anda $model cihazında kilit ekranını gösteremiyor ve denemeyi sürdürüyor. Buna bir hata da neden olabilir. Lütfen bilgisayarı kendiniz kontrol edin.';
  }

  @override
  String get alertBodyProtectionRemovedForUninstall =>
      'Çocuğunuzun cihazında OSRA korumasını kapatmak için ebeveyn PIN\'i kullanıldı; uygulama artık kaldırılabilir. Bunu siz veya başka bir ebeveyn yapmadıysa cihazı kontrol edin.';

  @override
  String accessRequestTitle(String child, String app) {
    return '$child, $app uygulamasını kullanmak istiyor';
  }

  @override
  String accessRequestBlockedTitle(String app, String child) {
    return '$child cihazında $app engellendi';
  }

  @override
  String accessRequestBody(String child) {
    return '$child, engel ekranında \"Erişim iste\" seçeneğine dokundu.';
  }

  @override
  String accessRequestBlockedBody(String child) {
    return '$child uygulamayı açmaya çalıştı. Yapmanız gereken bir şey yok.';
  }

  @override
  String get accessRequestAllow => 'İzin ver';

  @override
  String get accessRequestAllowing => 'İzin veriliyor…';

  @override
  String get accessRequestKeepBlocked => 'Engelli bırak';

  @override
  String accessRequestDisclosure(String app) {
    return '$app uygulamasına bundan sonra izin verilecektir. Uyku Vakti, okul zamanı ve Duraklatma kuralları geçerli olmaya devam eder.';
  }

  @override
  String accessRequestAllowFailed(String app) {
    return '$app uygulamasına izin verilemedi. Bağlantınızı kontrol edip tekrar deneyin.';
  }

  @override
  String accessRequestReadOnly(String owner) {
    return 'Bu isteği yalnızca $owner yanıtlayabilir. OSRA uygulamasını açmasını isteyin.';
  }

  @override
  String accessRequestAllowedBy(String actor, String app, String timeSuffix) {
    return '$actor, $app uygulamasına izin verdi$timeSuffix';
  }

  @override
  String accessRequestKeptBlockedBy(
      String actor, String app, String timeSuffix) {
    return '$actor, $app uygulamasını engelli bıraktı$timeSuffix';
  }

  @override
  String accessRequestAllowedByYou(String app, String timeSuffix) {
    return '$app uygulamasına izin verdiniz$timeSuffix';
  }

  @override
  String accessRequestKeptBlockedByYou(String app, String timeSuffix) {
    return '$app uygulamasını engelli bıraktınız$timeSuffix';
  }

  @override
  String get accessRequestHandled => 'Bu istek işlendi';

  @override
  String accessRequestAllowedSnack(String app) {
    return '$app uygulamasına izin verdiniz';
  }

  @override
  String accessRequestKeptBlockedSnack(String app) {
    return '$app uygulamasını engelli bıraktınız';
  }

  @override
  String accessRequestAllowLabel(String app) {
    return '$app uygulamasına izin ver';
  }

  @override
  String accessRequestKeepBlockedLabel(String app) {
    return '$app uygulamasını engelli bırak';
  }

  @override
  String get alertsOffBannerBody =>
      'Uyarılar kapalı. Acil mesajlardan haberdar edilmezsiniz.';

  @override
  String get alertsOffTurnOnAction => 'Uyarıları aç';

  @override
  String pairP05Title(String child) {
    return '$child için telefonu bağlayın';
  }

  @override
  String get pairP05TitleGeneric => 'Çocuğunuzun telefonunu bağlayın';

  @override
  String pairP05Subtitle(String child) {
    return '$child cihazına OSRA Kids uygulamasını yükleyin, ardından bunu tarayın.';
  }

  @override
  String get pairP05SubtitleGeneric =>
      'Çocuğunuzun telefonuna OSRA Kids uygulamasını yükleyin, ardından bunu tarayın.';

  @override
  String get pairP05OrTypeCode => 'Veya bu kodu girin';

  @override
  String pairP05ValidFor(String time) {
    return '$time boyunca geçerli';
  }

  @override
  String get pairP05CodeExpired => 'Kodun süresi doldu';

  @override
  String get pairP05NewCode => 'Yeni kod';

  @override
  String pairP05WaitingFor(String child) {
    return '$child için telefon bekleniyor…';
  }

  @override
  String get pairP05WaitingGeneric => 'Çocuğun telefonu bekleniyor…';

  @override
  String get pairP05Connected => 'Telefon bağlandı.';

  @override
  String get pairP05SendInstallLink => 'Kurulum bağlantısı gönder';

  @override
  String get pairP05InstallLinkCopied =>
      'Paylaşım için kurulum bağlantısı kopyalandı.';

  @override
  String get pairP05InstallShareText =>
      'OSRA Kids\'i kurmak için bu bağlantıyı çocuğun cihazında açın.';

  @override
  String get pairP05SkipForNow => 'Şimdilik atla';

  @override
  String timeRequestTitle(String child, int minutes) {
    return '$child bugün $minutes dakika ek süre istedi';
  }

  @override
  String timeRequestTitleOnDate(String child, int minutes, String date) {
    return '$child, $date tarihinde $minutes dakika daha istedi';
  }

  @override
  String extraScreenTimeForDate(String date) {
    return '$date için ek ekran süresi';
  }

  @override
  String get extraScreenTimeExpired =>
      'Önceki bir günden ek ekran süresi isteği';

  @override
  String timeRequestExpiredOnDate(String date) {
    return 'Süresi doldu — bu istek $date içindi';
  }

  @override
  String get timeRequestExpired => 'Bu isteğin süresi doldu';

  @override
  String timeRequestGrant(String minutes) {
    return '+$minutes dk';
  }

  @override
  String get timeRequestDecline => 'Bugün değil';

  @override
  String timeRequestGrantedBy(String actor, int minutes) {
    return '$actor bugün zaten $minutes dakika verdi';
  }

  @override
  String timeRequestGrantedByYou(int minutes) {
    return 'Bugün zaten $minutes dakika verdiniz';
  }

  @override
  String timeRequestGrantedEarlierBy(String actor, int minutes) {
    return '$actor $minutes dakika verdi';
  }

  @override
  String timeRequestGrantedEarlierByYou(int minutes) {
    return '$minutes dakika verdiniz';
  }

  @override
  String timeRequestDeclinedBy(String actor) {
    return '$actor bu isteği zaten reddetti';
  }

  @override
  String get timeRequestDeclinedByYou => 'Bu isteği zaten reddettiniz';

  @override
  String timeRequestDecidedAt(String time) {
    return 'Karar zamanı: $time';
  }

  @override
  String homeTimeRequestGrantedSnack(String child, int minutes) {
    return '$child için $minutes dakika ek süre verildi';
  }

  @override
  String homeTimeRequestDeclinedSnack(String child) {
    return '$child için ek süre isteği reddedildi';
  }

  @override
  String get alertExcerptLimit =>
      'Konuşmanın tamamını değil, kısa bir alıntıyı görüyorsunuz.';

  @override
  String get p15CanBeWrong => 'Olası endişe — otomatik kontroller yanılabilir.';

  @override
  String get p15PreviewLoadFailed =>
      'Önizleme yüklenemedi. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String get p15ActionsHeader => 'Yapabilecekleriniz';

  @override
  String p15TalkWithChild(String child) {
    return '$child ile konuşun';
  }

  @override
  String p15HelpChildBlockContact(String child, String contact) {
    return '$child ile $contact kişisini birlikte engelleyin';
  }

  @override
  String p15HelpBlockGuideBody(String child, String app, String contact) {
    return '$child ile birlikte oturun, $app uygulamasını açın; $contact kişisini engelleyin ve mesajlarını sessize alın.';
  }

  @override
  String get p15AdjustLimits => 'Ekran süresini ve uyku vaktini düzenleyin';

  @override
  String get p15ReviewAppRules => 'Uygulama kurallarını inceleyin';

  @override
  String get p15IphoneNotYet => 'iPhone\'da henüz kullanılamıyor';

  @override
  String get p14LevelUrgent => 'Acil';

  @override
  String get p14LevelCheckSoon => 'Yakında incele';

  @override
  String get p14LevelInfo => 'Bilgi';

  @override
  String get p14FilterAll => 'Tümü';

  @override
  String p14GroupedCount(int count, String time) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count kez · son $time',
      one: '1 kez · son $time',
    );
    return '$_temp0';
  }

  @override
  String webCategoryNotBlockedOn(String device) {
    return '$device cihazında engellenmiyor';
  }

  @override
  String webFilterIphoneCan(String device) {
    return '$device cihazında OSRA yalnızca yetişkin sitelerini ve eklediğiniz siteleri engelleyebilir.';
  }

  @override
  String get webCategoryNotOnIphone => 'iPhone\'da yok';

  @override
  String webSitesFirstOnly(int count, String device) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    return '$device cihazında bu listenin yalnızca ilk $countString sitesi geçerlidir.';
  }

  @override
  String get webFilterIphoneBrowsers =>
      'iPhone\'da bu, Safari ve diğer tarayıcılarda çalışır. Güvenli Arama ve YouTube Kısıtlı Mod henüz iPhone\'da kullanılamıyor.';

  @override
  String get p12NotBlockingYet => 'Henüz engellemiyor';

  @override
  String get p12IphoneBlockedSitesOnly =>
      'iPhone\'da engellediğiniz siteler Safari ve diğer tarayıcılarda engellenir. Kategoriler ve Güvenli Arama henüz iPhone\'da kullanılamıyor.';

  @override
  String get p12AllowSite => 'Siteye izin ver';

  @override
  String get p12RecentlyBlocked => 'Son engellenenler';

  @override
  String get p12BlockSiteTitle => 'Site engelle';

  @override
  String get p12AllowSiteTitle => 'Siteye izin ver';

  @override
  String get privacyMenu => 'Gizlilik ve veriler';

  @override
  String get privacyTitle => 'Gizlilik ve veriler';

  @override
  String get privacyKeptHeader => 'Saklanır, ardından otomatik silinir';

  @override
  String get privacyFullDetails => 'Tüm ayrıntılar';

  @override
  String get privacyRowExcerpts => 'İşaretlenen mesaj bölümleri';

  @override
  String get privacyRowAlerts => 'Uyarılar';

  @override
  String get privacyRowLocation => 'Konum geçmişi';

  @override
  String get privacyRowStoredIn => 'Saklandığı yer';

  @override
  String get privacyStorageFrankfurt => 'Avrupa Birliği (Frankfurt, Almanya)';

  @override
  String get privacyStorageStockholm => 'Avrupa Birliği (Stockholm, İsveç)';

  @override
  String get privacyStorageIreland => 'Avrupa Birliği (İrlanda)';

  @override
  String reportWindowDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count gün',
      one: '1 gün',
    );
    return '$_temp0';
  }

  @override
  String privacyDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count gün',
      one: '1 gün',
    );
    return '$_temp0';
  }

  @override
  String privacyMonths(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count ay',
      one: '1 ay',
    );
    return '$_temp0';
  }

  @override
  String get privacyWhoCanSee => 'Verileri kimler görebilir';

  @override
  String get privacyWhoCanSeeDesc =>
      'Ailedeki yetişkinler ve her birinin görebildikleri';

  @override
  String get privacyManage => 'Yönet';

  @override
  String get privacyCopyTitle => 'Aile verilerinizin kopyasını alın';

  @override
  String get privacyCopyDesc =>
      'Giriş yaptığınız e-posta adresinden bize yazın. Bir ay içinde yanıtlarız.';

  @override
  String get privacyCopyAction => 'E-posta';

  @override
  String get privacyConsentTitle => 'Her çocuk için onay';

  @override
  String get privacyConsentDesc => 'Çocuk bazında inceleyin veya geri çekin';

  @override
  String get privacyOpen => 'Aç';

  @override
  String get privacyChooseChild => 'Bir çocuk seçin';

  @override
  String get privacyNoChildren => 'Henüz çocuk eklenmedi.';

  @override
  String get privacyDeleteFamilyTitle => 'Aile hesabını sil';

  @override
  String get privacyDeleteFamilyDesc =>
      'Her çocuğun verileri dahil tüm aileyi tek seferde siler. Şifrenizi sorar.';

  @override
  String get privacyDeleteSelfTitle => 'Hesabımı sil';

  @override
  String get privacyDeleteSelfDesc =>
      'Yalnızca kendi hesabınızı siler. Aile hesabı devam eder.';

  @override
  String get privacyDeleteAction => 'Sil…';

  @override
  String get privacyLoadFailed =>
      'Saklanan veriler yüklenemedi. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String get privacyLoadFailedServer =>
      'Şu anda yüklenemedi. Biraz sonra tekrar deneyin.';

  @override
  String get privacyRetry => 'Tekrar dene';

  @override
  String get homeTabHome => 'Ana Sayfa';

  @override
  String get homeTabFamily => 'Ebeveynler';

  @override
  String get homeTabSettings => 'Ayarlar';

  @override
  String get homeFilterAll => 'Tümü';

  @override
  String get homeNeedsYou => 'İlginizi bekliyor';

  @override
  String homeSafetyAlertsToReview(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'İncelenecek $count güvenlik uyarısı',
      one: 'İncelenecek 1 güvenlik uyarısı',
    );
    return '$_temp0';
  }

  @override
  String homeDurationHoursMinutes(String hours, String minutes) {
    return '$hours $minutes';
  }

  @override
  String homeRecordedOfLimit(String used, String limit) {
    return '$used kaydedildi · Sınır $limit';
  }

  @override
  String homeRecordedOnly(Object used) {
    return '$used kaydedildi';
  }

  @override
  String homeLimitOnly(Object limit) {
    return 'Sınır $limit';
  }

  @override
  String homeRecordedNoLimit(Object used) {
    return '$used kaydedildi · Bugün sınır yok';
  }

  @override
  String get homeNoLimitToday => 'Bugün sınır yok';

  @override
  String get homeRecordedUnavailable =>
      'Bugün kaydedilen süre henüz kullanılamıyor.';

  @override
  String get homeNoDailyLimitSet => 'Günlük sınır ayarlanmadı';

  @override
  String get homeLimitUnavailable => 'Sınır şu anda kullanılamıyor';

  @override
  String homeTimeLeft(String duration) {
    return '$duration kaldı';
  }

  @override
  String homeOfLimit(String limit) {
    return '$limit sınırından';
  }

  @override
  String get homeSeenJustNow => 'Az önce görüldü';

  @override
  String homeSeenAgo(String duration) {
    return '$duration önce görüldü';
  }

  @override
  String homeOfflineFor(String duration) {
    return '$duration süredir çevrimdışı';
  }

  @override
  String get homeStateAtSchool => 'Okulda';

  @override
  String get homeStateBedtime => 'Uyku Vakti';

  @override
  String get homeStateFreeTime => 'Serbest zaman';

  @override
  String get homeStateHomework => 'Ödev';

  @override
  String get homeStatePaused => 'Duraklatıldı';

  @override
  String homeBatteryPct(String pct) {
    return 'Pil $pct';
  }

  @override
  String get homeBonusPlus15 => '+15 dk';

  @override
  String get homeBonusPlus30 => '+30 dk';

  @override
  String get homeBonusPlus1h => '+1 sa';

  @override
  String get homeBonusPlus2h => '+2 sa';

  @override
  String get homeBonusRestOfToday => 'Günün geri kalanı';

  @override
  String get homeBonusRestOfTodayGranted => 'Bugünün geri kalanında sınır yok.';

  @override
  String get homePauseInternet => 'İnterneti duraklat';

  @override
  String get homeResumeInternet => 'İnterneti sürdür';

  @override
  String get homeLockAllDevices => 'Kilitle';

  @override
  String get homeUnlockAllDevices => 'Kilidi aç';

  @override
  String get homeNotYetAvailable => 'Henüz kullanılamıyor';

  @override
  String get homeNotYetOnIphone => 'iPhone\'da henüz kullanılamıyor';

  @override
  String get homeIosExtraTimeNotYet =>
      'Ek süre henüz iPhone\'da kullanılamıyor.';

  @override
  String get homeIosAutoLiftNote =>
      'iPhone\'da Kilitle ve Duraklat 24 saat sonra kendiliğinden sona erer. Daha uzun süre gerekirse yeniden kilitleyin.';

  @override
  String get homeKeepBlocked => 'Engelli kalsın';

  @override
  String get homeNotToday => 'Bugün değil';

  @override
  String homeTimeRequestTitle(String child, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$child $minutes dakika ek ekran süresi istedi',
      one: '$child 1 dakika ek ekran süresi istedi',
    );
    return '$_temp0';
  }

  @override
  String homeAccessRequestTitle(String child, String app) {
    return '$child, $app uygulamasını açmak için izin istedi';
  }

  @override
  String get homeSentToPhone => 'Telefona gönderildi';

  @override
  String homeSendingBonusSnack(String duration) {
    return 'Bugün için $duration ekleniyor';
  }

  @override
  String get homeExampleBadge => 'Örnek';

  @override
  String get p01WelcomeSubtitle =>
      'Ailenizin dijital gününe daha net bir bakış.';

  @override
  String get p01ExampleBadge => 'Örnek';

  @override
  String get p01NoAdsLine => 'Reklam yok. Ailenizin verileri asla satılmaz.';

  @override
  String get p01PreviewScreenTimeValue => '1 sa 20 dk kaldı';

  @override
  String get p01PreviewBedtimeValue => '21:30 → 07:00';

  @override
  String get p01PreviewAppsValue => '2 engelli';

  @override
  String get p01PreviewLocationValue => 'Okulda';

  @override
  String appsFilterAllowed(Object count) {
    return 'İzin verilen ($count)';
  }

  @override
  String appsLimitSheetTitle(Object app) {
    return '$app için günlük sınır';
  }

  @override
  String get appsNoLimit => 'Sınır yok';

  @override
  String get appsIphoneNoAppList =>
      'iPhone henüz uygulama listesini göndermiyor.';

  @override
  String get p14DayToday => 'Bugün';

  @override
  String get p14DayYesterday => 'Dün';

  @override
  String get locationP13AllChildren => 'Tümü';

  @override
  String get locationP13Refresh => 'Yenile';

  @override
  String get locationP13Refreshing => 'Kontrol ediliyor…';

  @override
  String get locationP13Directions => 'Yol tarifi';

  @override
  String get locationP13EarlierToday => 'Bugün daha önce';

  @override
  String get locationP13EarlierTodayEmpty =>
      'Bugün daha önce kaydedilen yer yok.';

  @override
  String get locationP13SavedPlacesTitle => 'Kayıtlı yerler';

  @override
  String get locationP13AddPlace => 'Yer ekle';

  @override
  String get locationP13AlertsEnterLeave => 'Varış ve ayrılış uyarıları';

  @override
  String get locationP13AlertsEnterOnly => 'Varış uyarısı';

  @override
  String get locationP13AlertsLeaveOnly => 'Ayrılış uyarısı';

  @override
  String get locationP13AlertsOff => 'Uyarılar kapalı';

  @override
  String get locationP13NoLocationYet => 'Henüz konum bildirilmedi.';

  @override
  String get locationP13RingNotYetOnIphone => 'iPhone\'da henüz kullanılamıyor';

  @override
  String locationP13RadiusMeters(String meters) {
    return '$meters m yarıçap';
  }

  @override
  String hoursMinutesShort(int hours, int minutes) {
    return '$hours sa $minutes dk';
  }

  @override
  String get insightsNoDailyLimit => 'Günlük sınır yok';

  @override
  String insightsBonusIncluded(String minutes) {
    return '+$minutes ek süre';
  }

  @override
  String insightsRingUsedOfLimit(String used, String limit) {
    return '$used / $limit';
  }

  @override
  String insightsRingOverLimit(String minutes) {
    return '$minutes aşıldı';
  }

  @override
  String insightsRingLeft(String minutes) {
    return '$minutes kaldı';
  }

  @override
  String get insightsRecordedScreenTime => 'Kaydedilen ekran süresi';

  @override
  String get insightsRecordedMayBeIncomplete =>
      'Kaydedilen süre eksik olabilir veya sonradan değişebilir.';

  @override
  String insightsRingRecordedOnly(String used) {
    return '$used kaydedildi';
  }

  @override
  String insightsRingLimitOnly(String limit) {
    return 'Sınır $limit';
  }

  @override
  String get insightsAttributedToApps => 'Uygulamalara ait toplam süre';

  @override
  String get insightsAttributedCenterCaption => 'tüm uygulamalarda';

  @override
  String get insightsAppTimesMayDiffer =>
      'Uygulama sürelerinin toplamı, kaydedilen ekran süresinden fazla veya az olabilir.';

  @override
  String get insightsAppBreakdownUnavailable =>
      'Bu dönem için uygulama ayrıntıları yok';

  @override
  String insightsBreakdownHeaderA11y(String basis, String total) {
    return '$basis, $total';
  }

  @override
  String insightsAppShareA11y(String app, String amount, int pct) {
    return '$app, $amount, yüzde $pct';
  }

  @override
  String insightsTrendRecordedPeakAndAvg(String peak, String avg) {
    return 'Kaydedilen süre · En yüksek $peak · Günlük ortalama $avg';
  }

  @override
  String get insightsTrendDayList => 'Günlere göre kaydedilen süre';

  @override
  String insightsTrendDayPointA11y(String date, String amount) {
    return '$date, kaydedilen süre: $amount';
  }

  @override
  String get insightsCategoriesTitle => 'Kategoriye göre süre';

  @override
  String get insightsAllCategories => 'Tümü';

  @override
  String get insightsCategorySocial => 'Sosyal';

  @override
  String get insightsCategoryVideo => 'Video ve ses';

  @override
  String get insightsCategoryGames => 'Oyunlar';

  @override
  String get insightsCategoryBrowsing => 'Gezinme';

  @override
  String get insightsCategoryLearning => 'Öğrenme';

  @override
  String get insightsCategoryCommunication => 'Mesajlaşma';

  @override
  String get insightsCategoryOther => 'Diğer';

  @override
  String get insightsAppsTitle => 'Uygulamalar';

  @override
  String get insightsSortTime => 'Süreye göre';

  @override
  String get insightsSortCategory => 'Kategoriye göre';

  @override
  String get insightsTrendTitle => 'Günlük eğilim';

  @override
  String get insightsTrendLimitLine => 'Günlük sınır';

  @override
  String insightsTrendPeakAndAvg(String peak, String avg) {
    return 'En yüksek $peak · Günlük ortalama $avg';
  }

  @override
  String get insightsTimelineTitle => 'Etkinlik zaman çizelgesi';

  @override
  String get insightsTimelineEmpty => 'Bu dönemde son etkinlik yok';

  @override
  String insightsTimelineShowAll(int count) {
    return 'Tümünü göster ($count)';
  }

  @override
  String get insightsTimelineShowLess => 'Daha az göster';

  @override
  String get insightsTimelineBlockedSite => 'Engellenen site';

  @override
  String get insightsTimelineVisitedSite => 'Ziyaret edilen site';

  @override
  String get insightsTimelineSocialConcern => 'İncelenecek mesaj';

  @override
  String get insightsTimelineCall => 'Telefon araması';

  @override
  String get insightsTimelineSms => 'Kısa mesaj';

  @override
  String get insightsTimelineLocked => 'Cihaz kilitli';

  @override
  String insightsSharePercent(int pct) {
    return '%$pct';
  }

  @override
  String get registerCheckInbox =>
      'Devam etmek için e-posta gelen kutunuzu kontrol edin.';

  @override
  String get verifyEmailTitle => 'E-postanızı onaylayın';

  @override
  String verifyEmailBody(String email) {
    return '$email adresine bir bağlantı gönderdik. OSRA kurulumunu tamamlamak için bağlantıyı açın. İstediğiniz herhangi bir cihazdan açabilirsiniz.';
  }

  @override
  String get verifyEmailCheckButton => 'Onayladım';

  @override
  String get verifyEmailNotYet =>
      'Henüz onaylanmadı. Önce e-postadaki bağlantıyı açın, ardından tekrar deneyin.';

  @override
  String get verifyEmailCheckFailed =>
      'E-posta onayınız kontrol edilemedi. Tekrar deneyin.';

  @override
  String get verifyEmailResend => 'Yeni bağlantı gönder';

  @override
  String get verifyEmailResent =>
      'E-posta ulaşmadıysa yeni bir bağlantı yolda. Gereksiz e-posta klasörünüzü de kontrol edin.';

  @override
  String get verifyEmailResendFailed =>
      'Gönderilemedi. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String verifyEmailSendFailed(String email) {
    return '$email adresine e-posta gönderemedik. Birkaç dakika sonra tekrar deneyin.';
  }

  @override
  String get phoneSectionTitle => 'SMS kodları';

  @override
  String get phoneSectionBody =>
      'SMS ile 6 haneli bir giriş kodu alın. Ayrıca bir doğrulayıcı uygulaması kurduysanız OSRA bunun yerine o uygulamanın kodunu ister.';

  @override
  String get phoneStatusNone => 'Telefon numarası eklenmedi';

  @override
  String phoneStatusVerified(String masked) {
    return '$masked ile biten telefon numarası';
  }

  @override
  String get smsStatusOn => 'SMS kodları açık';

  @override
  String get smsStatusOff => 'SMS kodları kapalı';

  @override
  String get phoneAddButton => 'Telefon numarası ekle';

  @override
  String get phoneChangeButton => 'Telefon numarasını değiştir';

  @override
  String get smsTurnOnButton => 'SMS kodlarını aç';

  @override
  String get smsTurnOffButton => 'SMS kodlarını kapat';

  @override
  String get smsSignOutNote =>
      'Kodları açmak, kapatmak veya numaranızı değiştirmek bu cihaz dahil tüm cihazlarda oturumunuzu kapatır.';

  @override
  String get phoneStatusLoadFailed =>
      'Telefon ayarlarınız yüklenemedi. Tekrar deneyin.';

  @override
  String get phoneVerifyTitle => 'Telefon numaranızı doğrulayın';

  @override
  String get phoneChangeTitle => 'Telefon numaranızı değiştirin';

  @override
  String phoneNumberHelper(String example) {
    return 'Ülke kodunu ekleyin, örneğin $example.';
  }

  @override
  String get phoneSendCode => 'Kodu gönder';

  @override
  String phoneCodeSent(String masked) {
    return '$masked ile biten numaraya 6 haneli bir kod gönderdik.';
  }

  @override
  String get phoneCodeLabel => 'Kod';

  @override
  String get phoneConfirmButton => 'Onayla';

  @override
  String get phoneResend => 'Yeni kod gönder';

  @override
  String phoneVerifiedDone(String masked) {
    return '$masked ile biten numara doğrulandı.';
  }

  @override
  String get smsLoginTitle => 'SMS ile gelen kodu girin';

  @override
  String smsLoginBody(String masked) {
    return '$masked ile biten telefona 6 haneli bir kod gönderdik. Kod 5 dakika içinde geçerliliğini yitirir.';
  }

  @override
  String get smsLoginVerify => 'Doğrula ve giriş yap';

  @override
  String get smsLoginCantGetCode =>
      'Kodu alamıyor musunuz? Kurtarma kodu kullanın';

  @override
  String get smsLoginStartOver => 'Baştan başla';

  @override
  String get securitySignedOutNotice =>
      'Giriş ayarlarınız değiştiği için tüm cihazlarda oturumunuz kapatıldı. Tekrar giriş yapın.';

  @override
  String phoneErrInvalidNumber(String example) {
    return 'Ülke koduyla birlikte tam numarayı girin, örneğin $example.';
  }

  @override
  String get phoneErrCountry =>
      'SMS kodları bu ülkedeki numaralar için henüz kullanılamıyor.';

  @override
  String get phoneErrAuthenticatorNeeded =>
      'Kimliğinizi doğrulamak için doğrulayıcı uygulamanızdaki güncel kodu girin.';

  @override
  String get phoneErrCooldown =>
      'Az önce bir kod gönderdik. Yeni bir kod istemeden önce bir dakika bekleyin.';

  @override
  String get phoneErrDailyLimit =>
      'Bugün çok fazla kod istediniz. Yarın tekrar deneyin veya kurtarma kodu kullanın.';

  @override
  String get phoneErrSmsUnavailable =>
      'Şu anda SMS gönderemiyoruz. Birkaç dakika sonra tekrar deneyin.';

  @override
  String get phoneErrSmsDisabled => 'SMS kodları şimdilik kapalı.';

  @override
  String get phoneErrDeliveryFailed =>
      'Bu numaraya SMS gönderilemedi. Numarayı kontrol edip tekrar deneyin.';

  @override
  String get phoneErrWrongCode =>
      'Bu kod doğru değil. SMS mesajını kontrol edip tekrar deneyin.';

  @override
  String get phoneErrExpired => 'Bu kodun süresi doldu. Yeni bir kod isteyin.';

  @override
  String get phoneErrTooManyWrong =>
      'Çok fazla yanlış kod girdiniz. Yeni bir kod isteyin veya kurtarma kodu kullanın.';

  @override
  String get phoneErrNotVerified =>
      'Önce bir telefon numarası ekleyip onaylayın.';

  @override
  String get smsErrUnavailableAtLogin =>
      'Telefonunuza kod gönderilemedi. Kurtarma kodu kullanın veya iki faktörlü doğrulamayı sıfırlayın.';

  @override
  String get smsErrUseAuthenticator =>
      'Giriş yapmak için doğrulayıcı uygulamanızdaki kodu kullanın.';

  @override
  String get socialContextBeforeLabel => 'Önceki mesajlar';

  @override
  String get socialContextFlaggedLabel => 'İşaretlenen mesaj';

  @override
  String get socialContextAfterLabel => 'Sonraki mesajlar';

  @override
  String get socialContextDirectionInbound => 'Gelen';

  @override
  String get socialContextDirectionOutbound => 'Gönderilen';

  @override
  String socialAlertSentToContact(String contact) {
    return 'Alıcı: $contact';
  }

  @override
  String socialAlertChatWithContact(String contact) {
    return '$contact ile sohbet';
  }

  @override
  String get socialContextDirectionUnknown => 'Gönderen doğrulanamadı';

  @override
  String get chatNameUncertainTitle => 'Sohbet adı kesin değil';

  @override
  String get chatNameUncertainBody =>
      'Bu mesajın hangi sohbetten geldiğinden tam emin olamadık. Mesaj sizi endişelendiriyorsa çocuğunuzla konuşun ve telefonuna birlikte bakın.';

  @override
  String get chatNameUncertainButton => 'Anladım';

  @override
  String deleteChildButton(String child) {
    return '$child profilini OSRA\'dan kaldır';
  }

  @override
  String deleteChildTitle(String child) {
    return '$child kaldırılsın mı?';
  }

  @override
  String deleteChildBody(String child) {
    return 'Bu işlem $child için kuralları, uyarıları, etkinlik ve konum geçmişini kalıcı olarak siler ve eşleştirilmiş telefonların bağlantısını kaldırır. Bu telefonlar artık korunmaz. Bu işlem geri alınamaz.';
  }

  @override
  String get deleteChildConfirm => 'Kalıcı olarak kaldır';

  @override
  String get deleteChildWrongProof =>
      'Şifre veya kod doğru değil. Hiçbir şey kaldırılmadı.';

  @override
  String get deleteChildRateLimited =>
      'Çok fazla deneme yapıldı. Birkaç dakika bekleyip tekrar deneyin. Hiçbir şey kaldırılmadı.';

  @override
  String deleteChildFailed(String child) {
    return '$child profilinin kaldırılıp kaldırılmadığı doğrulanamadı. Tekrar denemeden önce aile listenizi kontrol edin.';
  }

  @override
  String deleteChildDone(String child) {
    return '$child kaldırıldı. Telefonları artık korunmuyor.';
  }

  @override
  String get alertCategoryChildDeleted => 'Çocuk kaldırıldı';

  @override
  String alertTitleChildDeleted(String child) {
    return '$child kaldırıldı';
  }

  @override
  String alertBodyChildDeleted(String who, String child) {
    return '$who, $child profilini OSRA\'daki ailenizden kaldırdı. $child verileri silindi ve telefonları artık korunmuyor. Bu bir hataysa $who, $child profilini yeniden ekleyip telefonlarını eşleştirebilir.';
  }

  @override
  String alertBodyChildDeletedNoName(String who) {
    return '$who, OSRA\'daki ailenizden bir çocuğu kaldırdı. Çocuğun verileri silindi ve cihazları artık korunmuyor. Aile listenizde kimlerin hâlâ yer aldığı görünür. Bu bir hataysa $who, çocuğu yeniden ekleyip cihazlarını eşleştirebilir.';
  }

  @override
  String get alertTitleLocationDisabled => 'Konum kapatıldı';

  @override
  String get alertBodyLocationDisabled =>
      'Bu cihazda Konum Servisleri kapatıldı. Konum yeniden açılana kadar diğer uygulamalar engellenir.';

  @override
  String get alertTitleLocationRestored => 'Konum yeniden açıldı';

  @override
  String get alertBodyLocationRestored =>
      'Bu cihazda konum yeniden açıldı. Normal kullanım devam ediyor.';

  @override
  String get alertTitleAccessibilityRestored =>
      'Erişilebilirlik yeniden açıldı';

  @override
  String get alertBodyAccessibilityRestored =>
      'Bu cihazda erişilebilirlik yeniden açıldı. Koruma devam ediyor.';

  @override
  String commandRefusedLocationServicesDisabled(String command, String device) {
    return '$device cihazında Konum kapalı olduğu için $command çalıştırılamadı. Cihazın ayarlarından Konum\'u açıp tekrar deneyin.';
  }

  @override
  String get homeAddPhoneTitle => 'Telefon numaranızı ekleyin';

  @override
  String get homeAddPhoneBody =>
      'Çocuğunuz Ebeveyni ara seçeneğine dokunduğunda size ulaşabilmesi için doğrulanmış bir telefon numarası ekleyin.';

  @override
  String get alertMarkReviewed => 'İncelendi olarak işaretle';

  @override
  String get alertMarkAllReviewed => 'Tümünü incelendi olarak işaretle';

  @override
  String get alertReviewed => 'İncelendi';

  @override
  String durationMinutes(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes dakika',
      one: '1 dakika',
    );
    return '$_temp0';
  }

  @override
  String durationHours(int hours) {
    String _temp0 = intl.Intl.pluralLogic(
      hours,
      locale: localeName,
      other: '$hours saat',
      one: '1 saat',
    );
    return '$_temp0';
  }

  @override
  String durationHoursMinutes(int hours, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      hours,
      locale: localeName,
      other: '$hours saat',
      one: '1 saat',
    );
    String _temp1 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes dakika',
      one: '1 dakika',
    );
    return '$_temp0 $_temp1';
  }

  @override
  String dailyLimitDuration(String duration) {
    return 'Günlük sınır: $duration';
  }

  @override
  String weekendLimitDuration(String duration) {
    return 'Hafta sonu sınırı: $duration';
  }

  @override
  String screenTimeTodayBadge(String day, String limitName, String duration) {
    return 'Bugün ($day): $limitName, $duration';
  }

  @override
  String screenTimeDaysRange(String firstDay, String lastDay) {
    return '$firstDay–$lastDay';
  }

  @override
  String screenTimeNotTodayNote(String days, String otherLimit) {
    return 'Bu sınır $days için geçerlidir. Bugün $otherLimit uygulanıyor.';
  }

  @override
  String get screenTimeAlsoChangeToday => 'Bugünün sınırını da değiştir';

  @override
  String screenTimeTodayChanged(String duration) {
    return 'Bugünün sınırı artık $duration.';
  }

  @override
  String get screenTimeTodayChip => 'Bugün';

  @override
  String get screenTimeLimitDaily => 'Günlük sınır';

  @override
  String get screenTimeLimitWeekend => 'Hafta sonu sınırı';

  @override
  String alertBodySearchFlagged(String engine) {
    return '$engine üzerinde endişe verici bir arama yapıldı.';
  }

  @override
  String get alertBodySearchFlaggedInApp =>
      'Bir uygulamanın içinde endişe verici bir arama yapıldı.';

  @override
  String get alertBodySearchFlaggedGoogleApp =>
      'Google uygulamasında endişe verici bir arama yapıldı.';

  @override
  String get alertBodySearchFlaggedBrowser =>
      'Tarayıcıda endişe verici bir arama yapıldı.';

  @override
  String get searchSourceGoogleApp => 'Google uygulaması';

  @override
  String get searchSourceInApp => 'Uygulama içi arama';

  @override
  String get searchSourceBrowser => 'Tarayıcı';

  @override
  String get searchAlertSearchedLabel => 'Aranan';

  @override
  String searchAlertMoreSearches(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Bu aralıkta $count arama daha',
      one: 'Bu aralıkta 1 arama daha',
    );
    return '$_temp0';
  }

  @override
  String get searchAlertWordsUnavailable =>
      'Arama kelimeleri artık kullanılamıyor.';

  @override
  String scheduleOverlapSchool(String days) {
    return 'Bu zamanlama $days için Okul saatleriyle çakışıyor. Birini değiştirin.';
  }

  @override
  String get weekdayAllDays => 'tüm günler';

  @override
  String get notifyLevelsTitle => 'Bildirimler';

  @override
  String get notifyLevelsRowLabel => 'Uyarı bildirimleri';

  @override
  String get notifyLevelsIntro =>
      'Bu telefonun her uyarı türünü size nasıl bildireceğini seçin. Ne seçerseniz seçin tüm uyarılar Uyarılar bölümüne kaydedilir.';

  @override
  String get notifyLevelsGroupSafety => 'Güvenlik';

  @override
  String get notifyLevelsGroupActivity => 'Etkinlik';

  @override
  String get notifyLevelAlert => 'Sesli';

  @override
  String get notifyLevelQuiet => 'Sessiz';

  @override
  String get notifyLevelAlertHint => 'Sesli, kilit ekranında';

  @override
  String get notifyLevelQuietHint => 'Sessiz; bildirimlerinizde görünür';

  @override
  String get notifyLevelAppOnlyHint =>
      'Bildirim yok. Yalnızca Uyarılar\'da gösterilir';

  @override
  String get notifyLevelLocked => 'Çocuğunuzun güvenliği için her zaman açık';

  @override
  String notifyLevelsOffConfirmTitle(String category) {
    return '$category bildirimleri kapatılsın mı?';
  }

  @override
  String get notifyLevelsOffConfirmBody =>
      'Bu uyarılar için bildirim almazsınız. Uyarılar bölümünde görünmeye devam ederler.';

  @override
  String get notifyLevelsOffConfirm => 'Kapat';

  @override
  String get notifyLevelsLoadFailed =>
      'Bildirim ayarları yüklenemedi. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String get notifyLevelsSummaryDefault => 'Tümü açık';

  @override
  String get notifyLevelsSummaryCustom => 'Özel';

  @override
  String notifyLevelsQuietConfirmTitle(String category) {
    return '$category sessize alınsın mı?';
  }

  @override
  String get notifyLevelsQuietConfirmBody =>
      'Bu uyarılar sessiz gelir, bu yüzden hemen fark etmeyebilirsiniz. Uyarılar bölümünde görünmeye devam ederler.';

  @override
  String get notifyLevelsQuietConfirm => 'Sessize al';

  @override
  String get notifyLevelsFamilyMuted =>
      'Özet tercihlerinde tüm aile için anlık bildirimler kapalı. Yeniden açılana kadar bu telefona yalnızca SOS ve koruma uyarıları ulaşır.';

  @override
  String get notifyLevelsNoAlertAccess =>
      'Bu ailedeki rolünüz uyarıları kapsamadığı için bu telefona uyarı bildirimi gelmez. Aile sahibi bunu değiştirebilir.';

  @override
  String get alertTitleAgentUpdated => 'OSRA Kids bir telefonda güncellendi';

  @override
  String get alertTitleDeviceSilent => 'Bir cihaz bildirim göndermeyi durdurdu';

  @override
  String get alertTitleProtectionOff => 'OSRA koruması kapatıldı';

  @override
  String get alertTitleAdminRemoved => 'Kaldırma koruması kapatıldı';

  @override
  String get alertTitleRemovalAttempt => 'Birisi korumayı kaldırmaya çalıştı';

  @override
  String get alertTitlePinLocked => 'Çok fazla hatalı ebeveyn PIN denemesi';

  @override
  String get alertTitleFilterOff => 'Web filtresinin bağlantısı kesildi';

  @override
  String get alertTitleFilterBypassed => 'Web filtresi atlatıldı';

  @override
  String get alertTitleOverlayRevoked => 'Engelleme ekranı izni kaldırıldı';

  @override
  String alertBodyDeviceRestarted(String model) {
    return '$model yeniden başlatıldı.';
  }

  @override
  String get alertBodyWebThreat =>
      'Bu cihaz engellenen bir siteye bağlanmaya çalıştı ve OSRA bunu durdurdu. Bu, sayfayı kimse açmasa bile arka planda gerçekleşebilir.';

  @override
  String alertBodyWebThreatNamed(String site) {
    return 'Bu cihaz $site sitesine bağlanmaya çalıştı ve OSRA bunu durdurdu. Bu, sayfayı kimse açmasa bile arka planda gerçekleşebilir.';
  }

  @override
  String get alertBodyAppBlocked =>
      'Çocuğunuz engellenmiş bir uygulamayı açmaya çalıştı.';

  @override
  String get alertBodyScreenTimeExceeded =>
      'Çocuğunuz ekran süresi sınırına ulaştı.';

  @override
  String get alertBodyGeofenceGeneric =>
      'Çocuğunuzun konumu kayıtlı bir yerin yakınında değişti.';

  @override
  String get alertBodySos =>
      'Çocuğunuz bir SOS uyarısı gönderdi. Durumunu kontrol etmek için OSRA\'yı açın.';

  @override
  String get alertBodyAiConcern =>
      'Endişe verici içerik algılandı. İncelemek için OSRA\'yı açın.';

  @override
  String get alertBodyCyberbullying =>
      'Olası siber zorbalık algılandı. İncelemek için OSRA\'yı açın.';

  @override
  String get alertBodySelfHarm =>
      'Olası kendine zarar verme riski algılandı. İncelemek için OSRA\'yı açın.';

  @override
  String get alertBodyGrooming =>
      'Olası istismar amaçlı yaklaşım algılandı. İncelemek için OSRA\'yı açın.';

  @override
  String get alertBodyTamper =>
      'OSRA koruması ilginizi gerektiriyor. Ne olduğunu incelemek için OSRA\'yı açın.';

  @override
  String get alertBodyAgentUpdated => 'OSRA Kids bir telefonda güncellendi.';

  @override
  String alertBodyAgentUpdatedVersioned(String build) {
    return 'OSRA Kids bir telefonda $build numaralı sürüme güncellendi.';
  }

  @override
  String alertBodyDeviceReplaced(String newModel) {
    return '$newModel OSRA\'ya yeniden bağlandı ve eski kaydı kaldırıldı. Bunu siz yapmadıysanız çocuğunuzun cihazlarını kontrol edin.';
  }

  @override
  String get alertBodyVpnDetected =>
      'OSRA korumasını atlatabilecek bir VPN algılandı.';

  @override
  String alertBodyAppFirstUsed(String app, String child) {
    return '$app, $child adlı çocuğunuzun telefonunda ilk kez açıldı.';
  }

  @override
  String get alertBodyAppFirstUsedNoName =>
      'Çocuğunuzun telefonunda yeni bir uygulama ilk kez açıldı.';

  @override
  String alertBodyAppInstalled(String app, String child) {
    return '$app, $child adlı çocuğunuzun telefonuna yüklendi.';
  }

  @override
  String get alertBodyInstallNoName =>
      'Çocuğunuzun telefonuna yeni bir uygulama yüklendi.';

  @override
  String get alertBodyUnknownContact =>
      'Bilinmeyen bir kişi çocuğunuzla iletişime geçti.';

  @override
  String get alertBodyRingGeneric =>
      'Telefon çaldırma hakkında bir güncelleme var.';

  @override
  String get alertBodyGeneric => 'Bu uyarıyı incelemek için OSRA\'yı açın.';

  @override
  String get alertOnlyInEnglish =>
      'Bu uyarı henüz dilinizde mevcut olmadığı için İngilizce olarak gösteriliyor. OSRA uygulamasının bir güncellemesi bunu değiştirebilir.';

  @override
  String alertBodyDeviceSilent(String model, int minutes) {
    return '$model, $minutes dakikadır bildirim göndermedi.';
  }

  @override
  String alertBodyGeofenceEnter(String label) {
    return 'Çocuğunuz $label konumuna girdi.';
  }

  @override
  String alertBodyGeofenceExit(String label) {
    return 'Çocuğunuz $label konumundan ayrıldı.';
  }

  @override
  String alertCrossingWasAt(String time) {
    return 'Bu, $time saatinde oldu.';
  }

  @override
  String alertCrossingWasOn(String date, String time) {
    return 'Bu, $date günü $time saatinde oldu.';
  }

  @override
  String alertBodySocialConcern(String app) {
    return '$app içinde bir güvenlik endişesi algılandı.';
  }

  @override
  String get alertBodyYouTubeFlagged =>
      'İşaretlenmiş bir YouTube videosu izlendi.';

  @override
  String get phoneWhatsAppIntro =>
      'Bu numaraya WhatsApp üzerinden 6 haneli bir kod göndereceğiz.';

  @override
  String phoneWhatsAppCodeSent(String masked) {
    return '$masked ile biten numaraya WhatsApp üzerinden 6 haneli bir kod gönderdik.';
  }

  @override
  String phoneResendIn(int seconds) {
    return '$seconds sn içinde yeni kod gönder';
  }

  @override
  String get phoneWhatsAppFallback =>
      'Kodu alamıyor musunuz? Daha sonra tekrar deneyin.';

  @override
  String get whatsappLoginTitle => 'WhatsApp ile gelen kodu girin';

  @override
  String whatsappLoginBody(String masked) {
    return '$masked ile biten telefona WhatsApp üzerinden 6 haneli bir kod gönderdik. Kod 5 dakika içinde geçerliliğini yitirir.';
  }

  @override
  String get whatsappSectionTitle => 'WhatsApp kodları';

  @override
  String get whatsappSectionBody =>
      'WhatsApp üzerinden 6 haneli giriş kodu alın. Ayrıca bir doğrulayıcı uygulaması kurduysanız OSRA onun kodunu ister.';

  @override
  String get whatsappStatusOn => 'WhatsApp kodları açık';

  @override
  String get whatsappStatusOff => 'WhatsApp kodları kapalı';

  @override
  String get whatsappTurnOnButton => 'WhatsApp kodlarını aç';

  @override
  String get whatsappTurnOffButton => 'WhatsApp kodlarını kapat';

  @override
  String get whatsappErrCountry =>
      'WhatsApp kodları bu ülkedeki numaralar için henüz kullanılamıyor.';

  @override
  String get whatsappErrUnavailable =>
      'Şu anda WhatsApp kodu gönderemiyoruz. Birkaç dakika sonra tekrar deneyin.';

  @override
  String get whatsappErrDisabled => 'WhatsApp kodları şimdilik kapalı.';

  @override
  String get whatsappErrDeliveryFailed =>
      'Bu numaraya WhatsApp kodu gönderilemedi. Kontrol edip tekrar deneyin.';

  @override
  String get whatsappErrWrongCode =>
      'Bu kod doğru değil. WhatsApp\'ı kontrol edip tekrar deneyin.';

  @override
  String get alertCategoryUpdateDeclined => 'OSRA Kids güncellemesi';

  @override
  String get alertTitleUpdateDeclined => 'OSRA Kids güncellemesi yüklenmedi';

  @override
  String get alertTitleUpdateOverdue => 'OSRA Kids eski sürümde';

  @override
  String alertBodyUpdateDeclined(String childName) {
    return '$childName OSRA Kids güncellemesini yüklemedi. Yüklenene kadar telefon eski sürümde kalır.';
  }

  @override
  String alertBodyUpdateOverdue(String childName) {
    return '$childName telefonu eski bir OSRA Kids sürümünde. Mevcut sürüm bu sırada korumaya devam eder.';
  }

  @override
  String alertTitleUpdateBlocked(String child) {
    return '$child adlı çocuğun telefonunda OSRA Kids güncellemesi gerekli';
  }

  @override
  String get alertTitleUpdateBlockedGeneric =>
      'Çocuğunuzun telefonunda OSRA Kids güncellemesi gerekli';

  @override
  String get alertBodyUpdateBlocked =>
      'Telefon OSRA Kids uygulamasını otomatik olarak güncelleyemedi. O telefonda OSRA Kids uygulamasını açın ve güncelleme talimatlarını izleyin.';

  @override
  String alertBodyUpdateBlockedVersioned(String build) {
    return 'Telefon, OSRA Kids’in $build numaralı sürümünü kendi başına yükleyemedi. O telefonda OSRA Kids’i açın ve Yüklemeye devam et’e dokunun.';
  }

  @override
  String get alertBodyUpdateNotificationsBlocked =>
      'O telefonda OSRA Kids bildirimleri kapalı. Güncellemeye devam etmek için o telefonda OSRA Kids uygulamasını açın.';

  @override
  String alertBodyUpdateNotificationsBlockedVersioned(String build) {
    return 'O telefonda OSRA Kids bildirimleri kapalı, bu yüzden $build numaralı sürüm bekliyor. OSRA Kids’i orada açın ve Yüklemeye devam et’e dokunun.';
  }

  @override
  String get alertBodyUpdateVerificationRefused =>
      'Android, doğrulama sırasında OSRA Kids güncellemesini engelledi. Güncellemeyi kontrol etmek için o telefonda OSRA Kids uygulamasını açın.';

  @override
  String get playProtectPairingCardTitle => 'Google Play Protect sorarsa';

  @override
  String get playProtectPairingCardBody =>
      'Google, Play Store dışından yüklenen uygulamaları kontrol eder. OSRA Kids güvenlidir; kurulum veya güncelleme sırasında Yine de yükle seçeneğine dokunun.';

  @override
  String playProtectUpdateWaitingTitle(String childName) {
    return '$childName telefonunda güncelleme için bir dokunuş gerekiyor';
  }

  @override
  String get playProtectUpdateGuideBody =>
      'Google, Play Store dışından yüklenen uygulamaları kontrol eder. OSRA Kids güvenlidir; Yine de yükle seçeneğine dokunun.';

  @override
  String playProtectCurrentVersion(String version) {
    return 'Telefondaki: #$version';
  }

  @override
  String playProtectReadyVersion(String version) {
    return 'Hazır: #$version';
  }

  @override
  String get playProtectStepScan => 'Google Play Protect güncellemeyi tarar';

  @override
  String get playProtectStepInstallAnyway => 'Yine de yükle seçeneğine dokunun';

  @override
  String get playProtectStepDone => 'Güncelleme otomatik olarak tamamlanır';

  @override
  String get playProtectAnimScan => 'Play Protect taraması';

  @override
  String get playProtectAnimInstallAnyway => 'Yine de yükle';

  @override
  String get playProtectAnimDone => 'Güncellendi';

  @override
  String get alertTitleUnlockedByParentPin => 'Ebeveyn PIN\'iyle açıldı';

  @override
  String alertBodyUnlockedByParentPin(String device) {
    return '$device, ebeveyn PIN\'iyle açıldı. Bunu bir ebeveyn yapmadıysa PIN\'i değiştirin.';
  }

  @override
  String get alertTitleParentPinSet => 'Bir ebeveyn PIN\'i belirlendi';

  @override
  String alertBodyParentPinSet(String childName) {
    return '$childName adlı çocuğun telefonundaki OSRA Kids uygulamasında bir ebeveyn PIN\'i belirlendi. Bunu bir ebeveyn yapmadıysa PIN\'i değiştirin.';
  }

  @override
  String get alertTitleUnpairedByParentPin => 'Telefon bağlantısı kesildi';

  @override
  String alertBodyUnpairedByParentPin(String childName) {
    return '$childName adlı çocuğun telefon bağlantısı kesildi. Tekrar bağlayana kadar Kilitle, Çaldır ve uyarılar telefona ulaşmaz.';
  }

  @override
  String socialAppSecondCopy(String app) {
    return '$app (ikinci kopya)';
  }

  @override
  String get setupRoutineTitle => 'Günlük rutin';

  @override
  String setupRoutineBody(String child) {
    return '$child için geçerli olanları seçin. Bunları istediğiniz zaman değiştirebilirsiniz.';
  }

  @override
  String get setupRoutineDailyLimit => 'Günlük ekran süresi';

  @override
  String get setupRoutineSkip => 'Şimdilik geç';

  @override
  String setupRoutineCardTitle(String child) {
    return '$child için rutini ayarlayın';
  }

  @override
  String get setupRoutineCardBody =>
      'Henüz ekran süresi sınırı, uyku vakti veya okul saatleri yok.';

  @override
  String get setupRoutineCardAction => 'Ayarla';

  @override
  String get consentDeclaredByParent => 'Ebeveyn beyanı';

  @override
  String get screenTimeOpenDesc => 'Sınırlar, ek süre ve bugünkü kullanım';

  @override
  String get stAddTimeHeader => 'Süre ekle · yalnızca bugün';

  @override
  String get stEveryWeekHeader => 'Her hafta';

  @override
  String stHoursMinutes(String hours, String minutes) {
    return '$hours $minutes';
  }

  @override
  String get stIphoneNotYet =>
      'iPhone\'da henüz kullanılamıyor: kullanılan süre ve günlük sınırlar yalnızca Android telefonlarda çalışır.';

  @override
  String stLeftToday(String left) {
    return 'Bugün $left kaldı';
  }

  @override
  String stLess(String label) {
    return '$label için süreyi azalt';
  }

  @override
  String get stLoadFailed => 'Ekran süresi yüklenemedi.';

  @override
  String stMore(String label) {
    return '$label için süreyi artır';
  }

  @override
  String get stNeverCounted => 'Her zaman izinli';

  @override
  String stNeverCountedCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count uygulama her zaman izinli',
      one: '1 uygulama her zaman izinli',
    );
    return '$_temp0';
  }

  @override
  String get stNeverCountedNone => 'Henüz her zaman izinli uygulama yok';

  @override
  String get stNoLimit => 'Sınır yok';

  @override
  String get stNoLimitSet => 'Günlük sınır ayarlanmadı';

  @override
  String get stNoUseYet => 'Bugün henüz uygulama kullanımı bildirilmedi';

  @override
  String stOverLimit(String over) {
    return 'Bugünkü sınırı $over aştı';
  }

  @override
  String get stRestOfTodayHint =>
      'Uyku vakti ve engellenen uygulamalar geçerli olmaya devam eder.';

  @override
  String get stRestOfTodayHold => 'Bugünün geri kalanı için sınır kaldırılıyor';

  @override
  String get stRestOfTodayLabel =>
      'Bugünün geri kalanı için ekran süresi sınırını kaldır';

  @override
  String get stSameAsSchoolDays => 'Okul günleriyle aynı';

  @override
  String get stSaveFailed => 'Sınır kaydedilemedi.';

  @override
  String get stSaved =>
      'Kaydedildi. Telefon bir sonraki bağlantısında bunu uygular.';

  @override
  String get stSchoolDays => 'Okul günleri';

  @override
  String stUsedOf(String used, String limit) {
    return '$limit sınırının $used kadarı kullanıldı';
  }

  @override
  String stUsedToday(String used) {
    return 'Bugün $used kullanıldı';
  }

  @override
  String get stView => 'Görüntüle';

  @override
  String get stWeekend => 'Hafta sonu';

  @override
  String get stWhereTimeWent => 'Bugünkü kullanım dağılımı';

  @override
  String get aboutDeviceMenu => 'Bu cihaz hakkında';

  @override
  String get aboutDeviceRowApp => 'OSRA uygulaması';

  @override
  String get aboutDeviceRowVersion => 'Sürüm';

  @override
  String get aboutDeviceRowEdition => 'Sürüm türü';

  @override
  String get aboutDeviceEditionFull => 'Tam';

  @override
  String get aboutDeviceEditionStore => 'Mağaza';

  @override
  String get aboutDeviceRowSystem => 'Sistem';

  @override
  String aboutDeviceAppUpdated(String date) {
    return 'Uygulama güncellendi: $date';
  }

  @override
  String get aboutDeviceNotReported =>
      'Henüz bildirilmedi. Bu cihaz yeniden bağlandığında burada gösterilir.';

  @override
  String get aboutDeviceAppKids => 'OSRA Kids';

  @override
  String get alertTitleNotificationsOff => 'OSRA Kids bildirimleri kapalı';

  @override
  String get alertBodyNotificationsOff =>
      'OSRA Kids, bildirimleri kapalı olduğu için çocuğunuzun telefonunda bildirimini gösteremiyor. O telefonda OSRA Kids’i açın ve bildirimleri açın.';

  @override
  String get alertTitlePreciseLocationOff => 'Tam konum kapatıldı';

  @override
  String alertBodyPreciseLocationOff(String childName) {
    return '$childName adlı çocuğunuzun telefonu artık yalnızca yaklaşık konum paylaşıyor. $childName geldiğinde veya ayrıldığında uyarı almayabilirsiniz. O telefonda OSRA Kids için tam konumu açın.';
  }

  @override
  String get alertTitleBatteryExemptionLost => 'Pil ayarı dikkat gerektiriyor';

  @override
  String get alertBodyBatteryExemptionLost =>
      'Bu telefon OSRA Kids\'in arka planda çalışmasına izin vermiyor; koruma durabilir. Telefonda OSRA Kids\'i açın ve pili \"Kısıtlama yok\" olarak ayarlayın.';

  @override
  String get alertBodyBatteryExemptionLostSteps =>
      'OSRA Kids bu telefonda arka planda çalışmaya devam edemiyor; koruma durabilir. Telefonda OSRA Kids\'i açın, \"Kurulumu tamamla\"ya dokunun ve ebeveyn PIN\'inizi girin. Uygulama size adımları gösterir.';

  @override
  String get alertTitleBatterySettingOpened => 'OSRA\'nın pil ayarı açıldı';

  @override
  String get alertBodyBatterySettingOpened =>
      'Çocuğunuzun cihazında OSRA\'nın pil ayarını değiştirmek için ebeveyn PIN\'i kullanıldı. OSRA\'yı kaldırılmaya karşı koruyan Cihaz Yöneticisi, son adım tamamlanana kadar kapalı. Bunu siz veya başka bir ebeveyn yapmadıysa cihazı kontrol edin.';

  @override
  String get alertBodyBatterySettingOpenedAdminOn =>
      'Çocuğunuzun cihazında OSRA\'nın pil ayarını değiştirmek için ebeveyn PIN\'i kullanıldı. Cihaz Yöneticisi yeniden açık. Bunu siz veya başka bir ebeveyn yapmadıysa cihazı kontrol edin.';

  @override
  String get alertTitlePermissionMissing => 'Bir izin eksik';

  @override
  String alertBodyPermissionMissing(String childName, String steps) {
    return 'OSRA\'nın $childName adlı çocuğunuzun telefonunda şuna ihtiyacı var: $steps. İzin vermek için o telefonda OSRA Kids\'i açın.';
  }

  @override
  String get alertTitlePhoneBlockedScreen =>
      'Telefon bir OSRA ekranını engelledi';

  @override
  String get alertBodyPhoneBlockedScreen =>
      'Çocuğunuzun telefonu bir OSRA ekranının açılmasını engelledi, bu yüzden OSRA ekranı başka bir şekilde kapladı. O telefonda OSRA Kids\'in ayarlarını açın ve \"Arka planda çalışırken açılır pencereleri görüntüle\" seçeneğine izin verin.';

  @override
  String get alertTitleDeviceReplaced => 'Bir cihaz yeniden bağlandı';

  @override
  String get alertTitleComputerPartNotStarted =>
      'OSRA\'nın bir bölümü bilgisayarda başlatılamadı';

  @override
  String get alertBodyComputerPartNotStarted =>
      'OSRA\'nın bir bölümü bilgisayarda başlatılamadı. Bir kilit veya sınır etkinse ve bu durum devam ederse OSRA, korumayı sürdürmek için bilgisayarı kilitler.';

  @override
  String get alertTitleComputerLocked => 'OSRA bilgisayarı kilitledi';

  @override
  String get alertBodyComputerLocked =>
      'Bir kilit veya sınır etkinken OSRA\'nın bir bölümü bilgisayarda çalışmayı durdurdu, bu yüzden OSRA bilgisayarı kilitledi. Bu durum kendiliğinden veya biri kapattığında olabilir.';

  @override
  String get alertTitleRestrictionNotSaved =>
      'Bir kilit veya sınır bilgisayara kaydedilemedi';

  @override
  String get alertBodyRestrictionNotSaved =>
      'OSRA geçerli kilidi veya sınırı bilgisayara kaydedemedi. Kilit veya sınır hâlâ uygulanıyor ve OSRA kaydetmeyi denemeye devam ediyor.';

  @override
  String get changePasswordMenu => 'Şifreyi değiştir';

  @override
  String get cpIntro =>
      'Şifrenizi değiştirmek diğer tüm cihazlardaki oturumunuzu kapatır. Bu telefonda oturum açık kalır.';

  @override
  String get cpCurrent => 'Mevcut şifre';

  @override
  String get cpNew => 'Yeni şifre';

  @override
  String get cpNewHint => 'En az 12 karakter kullanın.';

  @override
  String get cpConfirm => 'Yeni şifreyi tekrar yazın';

  @override
  String get cpCode => 'Kimlik doğrulayıcı kodu veya kurtarma kodu';

  @override
  String get cpCodeHint =>
      'İki adımlı doğrulama açık olduğu için bir kod da gerekiyor.';

  @override
  String get cpBusy => 'Değiştiriliyor…';

  @override
  String get cpMismatch => 'İki yeni şifre birbiriyle eşleşmiyor.';

  @override
  String get cpWrongCurrent => 'Mevcut şifreniz doğru değil.';

  @override
  String get cpCodeNeeded =>
      'Kimlik doğrulayıcı uygulamanızdaki güncel kodu veya kullanılmamış bir kurtarma kodunu girin.';

  @override
  String get cpSame => 'Mevcut şifrenizden farklı bir şifre seçin.';

  @override
  String get cpRateLimited =>
      'Çok fazla deneme yapıldı. Birkaç dakika bekleyip tekrar deneyin.';

  @override
  String get cpFailed =>
      'Şifreniz değiştirilmedi. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String get cpDone =>
      'Şifre değiştirildi. Diğer cihazlarınızdaki oturumlar kapatıldı.';

  @override
  String get cpRecoveryCodeNeeded =>
      'Giriş kodlarınız telefon numaranıza gönderiliyor ve şifre değişikliği için kod gönderilmiyor. Kurtarma kodlarınızdan birini girin. Hiç kalmadıysa önce İki adımlı doğrulama bölümünü açıp yeni kurtarma kodları oluşturun.';

  @override
  String get coachSectionHeading => 'Bunu çocuğunuzla nasıl konuşabilirsiniz';

  @override
  String get helpEmergencyUnknown => 'ülkenizdeki acil durum numarasını arayın';

  @override
  String helpEmergencyWithNumber(String dial) {
    return 'acil servisi arayın: $dial';
  }

  @override
  String get helpCrisisUnknown => 'ülkenizdeki kriz destek hattını arayın';

  @override
  String helpCrisisWithNumber(String dial) {
    return 'kriz destek hattını arayın: $dial';
  }

  @override
  String get helpChildProtectionUnknown =>
      'ülkenizdeki çocuk koruma birimine başvurun';

  @override
  String helpChildProtectionWithNumber(String dial) {
    return 'çocuk koruma hattını arayın: $dial';
  }

  @override
  String get helpStepQaCrisis => 'ardından 4’ü seçin';

  @override
  String get helpHoursOpen24h => '(24 saat açık)';

  @override
  String get helpHoursAeCrisis =>
      '(her gün 08:00–20:00 açık; Ramazan’da 12:00–00:00)';

  @override
  String get helpHoursSaChildProtection => '(her gün 07:00–23:00 açık)';

  @override
  String get helpHoursSaCrisis =>
      '(08:00–20:00 açık; Cumartesi günleri 13:00–20:00)';

  @override
  String get helpHoursQaCrisis => '(Cumartesi–Perşembe 08:00–18:00 açık)';

  @override
  String get helpHoursJoChildProtection =>
      '(Pazar–Perşembe 08:00–20:00, Cuma ve Cumartesi 09:00–17:00 açık)';

  @override
  String get helpHoursGbChildProtection => '(Pazartesi–Cuma 10:00–16:00 açık)';

  @override
  String get coachSelfHarmTitle => 'Çocuğunuz kendine zarar veriyor olabilirse';

  @override
  String coachSelfHarmBody(String crisis, String emergency) {
    return 'Her işareti ciddiye alın — kendine zarar verme ifadeleri nadiren \"sadece dikkat çekmek\" içindir. Sakin kalın, sessiz bir an seçin ve doğrudan sorun: \"Kendine zarar vermeyi düşünüyor musun?\" Açıkça sormak bu fikri akla düşürmez; çocuğunuza sizinle konuşabileceğini gösterir. Ona inanın, duygularını ciddiye alın ve en kısa sürede bir ruh sağlığı uzmanından destek alın. Kriz anında $crisis. Acil bir tehlike varsa $emergency.';
  }

  @override
  String get coachSelfHarmTip1 =>
      'Sakin kalın ve sessiz, baş başa bir an seçin.';

  @override
  String get coachSelfHarmTip2 =>
      'Doğrudan sorun — açık sorular dürüstlüğü teşvik eder.';

  @override
  String get coachSelfHarmTip3 =>
      'Yargılamadan veya duygularını küçümsemeden dinleyin.';

  @override
  String coachSelfHarmTip4(String emergency) {
    return 'Acil bir tehlike varsa yanında kalın ve $emergency.';
  }

  @override
  String get coachSelfHarmTip5 =>
      'Haftalar değil, günler içinde bir psikolojik danışman veya doktorla görüşün.';

  @override
  String get coachGroomingTitle =>
      'Bir yetişkin çocuğunuzu istismar etmeye çalışıyor olabilirse';

  @override
  String coachGroomingBody(String childProtection, String emergency) {
    return 'Çevrimiçi istismarcılar güveni yavaş yavaş kurar: iltifatlar, hediyeler, \"şakalar\", ardından sırlar ve sohbeti özel kanallara taşıma. Çocuğunuz suçlu değil, mağdurdur — bu iletişim için onu asla suçlamayın. Kanıtları saklayın: ekran görüntüsü alın ve sohbeti silmeyin. Hesabı şikâyet edip engelleyin; tehdit veya cinsel içerikli istekler varsa $childProtection veya polise başvurun. Acil bir tehlike varsa $emergency.';
  }

  @override
  String get coachGroomingTip1 =>
      'Çocuğunuzu rahatlatın: \"Başın belada değil — bana söylediğin için memnunum.\"';

  @override
  String get coachGroomingTip2 =>
      'Ekran görüntülerini saklayın; kanıtları korumadan sohbetleri silmeyin veya engellemeyin.';

  @override
  String get coachGroomingTip3 =>
      'Hesabı platforma şikâyet edin ve engelleyin.';

  @override
  String get coachGroomingTip4 =>
      'Gizlilik, hediyeler ve özel uygulamalara geçme isteklerine dikkat edin.';

  @override
  String coachGroomingTip5(String childProtection, String emergency) {
    return 'İstekler cinsel içerikli veya tehditkârsa $childProtection veya polise başvurun. Acil bir tehlike varsa $emergency.';
  }

  @override
  String get coachCyberbullyingTitle =>
      'Çocuğunuz çevrimiçi zorbalığa uğruyorsa';

  @override
  String get coachCyberbullyingBody =>
      'Önce dinleyin. İlk tepki olarak telefonu elinden almak çocuğu cezalandırır ve iletişimi kapatır — zorbalık onun suçu değildir. Tüm hikâyeyi anlatmasına izin verin, olanları tarih ve ekran görüntüleriyle kaydedin, ardından zorbayı birlikte engelleyip şikâyet edin. Sınıf arkadaşları dâhilse okulla iletişime geçin; süregelen tehditler platforma, ciddiyse polise bildirilmelidir.';

  @override
  String get coachCyberbullyingTip1 =>
      'Sözünü kesmeden dinleyin; size anlattığı için teşekkür edin.';

  @override
  String get coachCyberbullyingTip2 =>
      'İlk adım olarak cihazını almayın — bu onu daha da yalnızlaştırır.';

  @override
  String get coachCyberbullyingTip3 =>
      'Her şeyi belgeleyin: ekran görüntüleri, tarihler, kullanıcı adları.';

  @override
  String get coachCyberbullyingTip4 =>
      'Zorbayı platformda engelleyin ve şikâyet edin.';

  @override
  String get coachCyberbullyingTip5 =>
      'Sınıf arkadaşları dâhilse okulu sürece katın.';

  @override
  String get coachCyberbullyingOutboundTitle =>
      'Çocuğunuz kırıcı bir mesaj gönderdiyse';

  @override
  String get coachCyberbullyingOutboundBody =>
      'Suçlayarak değil, sorarak başlayın. Bir mesaj bağlamından kopunca daha ağır görünebilir: arkadaşlar arasında bir şaka, önce incinmiş olmaya verilen bir tepki ya da gerçek bir kırıcılık olabilir. Sohbeti birlikte okuyun ve çocuğunuzun öncesinde ne olduğunu anlatmasına izin verin. Sözler gerçekten incitmek için yazıldıysa bunun kabul edilemez olduğunu açıkça söyleyin, karşı tarafın nasıl hissettiğini görmesine yardım edin ve nasıl telafi edeceğine birlikte karar verin: özür dilemek, mesajı silmek veya sohbetten biraz uzaklaşmak. İlk adım olarak telefonu almak nezaketi değil, gizlemeyi öğretir.';

  @override
  String get coachCyberbullyingOutboundTip1 =>
      'Sakin ve baş başa bir an seçin; başkalarının önünde yüzleştirmeyin.';

  @override
  String get coachCyberbullyingOutboundTip2 =>
      'Mesajdan önce ne olduğunu sorun ve tüm hikâyeyi dinleyin.';

  @override
  String get coachCyberbullyingOutboundTip3 =>
      'Çocuğu değil davranışı adlandırın: \"sen zorbasın\" değil, \"bu mesaj kırıcıydı\".';

  @override
  String get coachCyberbullyingOutboundTip4 =>
      'Telafi etmesine yardım edin: özür dilemek, mesajı silmek veya gruptan bir süreliğine ayrılmak.';

  @override
  String get coachCyberbullyingOutboundTip5 =>
      'Tekrarlanıyorsa veya sınıf arkadaşları dâhilse okulla görüşün.';

  @override
  String get coachCyberbullyingUnknownTitle =>
      'Çocuğunuzun sohbetinde kırıcı bir mesaj';

  @override
  String get coachCyberbullyingUnknownBody =>
      'OSRA bu mesajı kimin yazdığını doğrulayamadı, bu yüzden varsayımda bulunmayın. Sohbeti çocuğunuzla birlikte açıp ne olduğunu sorun. Mesajı çocuğunuz aldıysa önce dinleyin ve bunun kendi suçu olmadığını hatırlatın; ekran görüntülerini saklayın, ardından göndereni birlikte engelleyip şikâyet edin. Mesajı çocuğunuz yazdıysa buna neyin yol açtığını sorun, kırıcı sözlerin kabul edilemez olduğunu açıkça söyleyin ve telafi etmesine yardım edin. Her iki durumda da sakin kalın: ilk adım olarak telefonu almak iletişimi kapatır.';

  @override
  String get coachCyberbullyingUnknownTip1 =>
      'Bir karar vermeden önce sohbete birlikte bakın.';

  @override
  String get coachCyberbullyingUnknownTip2 =>
      'Açık sorular sorun: \"Burada neler oluyordu?\"';

  @override
  String get coachCyberbullyingUnknownTip3 =>
      'Mesajı aldıysa: dinleyin, ekran görüntülerini saklayın, ardından engelleyip şikâyet edin.';

  @override
  String get coachCyberbullyingUnknownTip4 =>
      'Mesajı gönderdiyse: çocuğu değil davranışı adlandırın ve telafi etmesine yardım edin.';

  @override
  String get coachCyberbullyingUnknownTip5 =>
      'Sınıf arkadaşları dâhilse okulu sürece katın.';

  @override
  String get coachSexualContentTitle => 'Cinsel içerik hakkında konuşmak';

  @override
  String get coachSexualContentBody =>
      'Yaşına uygun bir dürüstlükle yanıt verin — evde yanıt bulabilen çocuklar internete daha az sorar. Konuyu utanç değil güvenlik çerçevesinde ele alın: bedeni, mahremiyeti ve kendi fotoğraflarını asla paylaşmaması. İstenmeyen bir içerik aldıysa sakin kalın; gördüğü için onu cezalandırmaya değil, kimin gönderdiğine ve engellemeye odaklanın.';

  @override
  String get coachSexualContentTip1 =>
      'Doğru ve sakin sözcükler kullanın — utanç çocukları susturur.';

  @override
  String get coachSexualContentTip2 =>
      'Özel fotoğrafların asla gönderilmemesi ve istenmemesi gerektiğini anlatın.';

  @override
  String get coachSexualContentTip3 =>
      'Tuhaf mesajları yargılanmadan size gösterebilmesi için anlaşın.';

  @override
  String get coachSexualContentTip4 =>
      'Gizlilik ayarlarını birlikte kontrol edin ve tanımadığınız kişileri engelleyin.';

  @override
  String get coachViolenceTitle =>
      'Çocuğunuz şiddet içeriği görür veya paylaşırsa';

  @override
  String get coachViolenceBody =>
      'Öfkeli değil, meraklı olun. Ne gördüğünü ve nasıl hissettiğini sorun; şiddet içeriğini tekrar tekrar veya heyecanla izlemek yalnızca engellenmesi gereken değil, anlaşılması gereken bir işarettir. Kurgu ile gerçek zarar arasındaki farkı anlatın, net kurallar koyun ve sınıf arkadaşları ya da kavgalar söz konusuysa okulla görüşün.';

  @override
  String get coachViolenceTip1 => 'Tepki vermeden önce ne gördüğünü sorun.';

  @override
  String get coachViolenceTip2 =>
      'Duyguları adlandırın — korku, heyecan, merak.';

  @override
  String get coachViolenceTip3 =>
      'Şiddet içeren materyalleri paylaşma konusunda net kurallar koyun.';

  @override
  String get coachViolenceTip4 =>
      'Başka çocuklar da dâhilse okulu bilgilendirin.';

  @override
  String get coachHateSpeechTitle =>
      'Çocuğunuz nefret söylemiyle karşılaştığında';

  @override
  String get coachHateSpeechBody =>
      'Hedefi kim olursa olsun hakaretleri ve nefret içerikli görselleri bir öğretme fırsatı olarak görün. Bu sözlerin ne anlama geldiğini ve kimi incittiğini sorun; ailenizin değerlerini yalın bir dille anlatın. Çocuklar çoğu zaman internette güldüren şeyleri tekrarlar — bunu sorguladığında onu övün ve vakit geçirdiği toplulukları yeniden gözden geçirin.';

  @override
  String get coachHateSpeechTip1 =>
      'Önce bu sözlerin onlar için ne anlama geldiğini sorun.';

  @override
  String get coachHateSpeechTip2 =>
      'Etkisini anlatın: \"şakalar\" gerçek insanları incitir.';

  @override
  String get coachHateSpeechTip3 =>
      'Aile değerlerinizi açık ve tutarlı biçimde ifade edin.';

  @override
  String get coachHateSpeechTip4 =>
      'Takip ettikleri grupları ve kanalları gözden geçirin.';

  @override
  String get coachSocialConcernTitle =>
      'Endişe verici bir mesaj — nasıl yaklaşmalı';

  @override
  String get coachSocialConcernBody =>
      'Suçlamayla değil, merakla başlayın. Sakin bir an seçin, fark ettiğiniz şeyi kelimesi kelimesine okumadan dile getirin ve açık sorular sorun: \"Bu kişiyi nereden tanıyorsun?\" Düzenli ve kısa sohbetler tek bir büyük yüzleşmeden daha etkilidir.';

  @override
  String get coachSocialConcernTip1 =>
      'Öfke anını değil, sakin bir zamanı seçin.';

  @override
  String get coachSocialConcernTip2 =>
      'Arkadaşları hakkında hüküm vermek yerine ne fark ettiğinizi anlatın.';

  @override
  String get coachSocialConcernTip3 =>
      'Açık sorular sorun ve sözünü bitirmesine izin verin.';

  @override
  String get coachSocialConcernTip4 =>
      'Düzenli olarak hâlini hatırını sorun — küçük sohbetler büyük konuşmalardan daha etkilidir.';

  @override
  String get coachScreenTimeTitle =>
      'Ekran süresi sınırlarında birlikte anlaşmak';

  @override
  String get coachScreenTimeBody =>
      'Sınırları ceza değil iş birliği olarak çerçeveleyin: sınırlar uykuyu, ödevleri ve aile zamanını korur — çocuğunuzun sevdiği uygulamalara verilmiş bir hüküm değildir. Kuralları birlikte belirleyin, yazıya dökün ve kendiniz de örnek olun. Süre dolduğunda ani kapatmalar yerine seçenek sunun (\"önce ödev, sonra oyun mu?\") ve ek dakikaları pazarlık aracı değil teşvik olarak kullanın.';

  @override
  String get coachScreenTimeTip1 =>
      'Sınırları sadece çocuğunuz için değil, onunla birlikte koyun.';

  @override
  String get coachScreenTimeTip2 =>
      'Nedenini anlatın: uyku, okul, ruh hâli, aile zamanı.';

  @override
  String get coachScreenTimeTip3 =>
      'Süre bitmeden önce haber verin — ani kesintiler çatışma doğurur.';

  @override
  String get coachScreenTimeTip4 =>
      'Kendi ekran kullanımınızla sağlıklı alışkanlıklara örnek olun.';

  @override
  String get coachScreenTimeTip5 =>
      'Sınırları birkaç haftada bir birlikte gözden geçirin.';

  @override
  String get coachGamingChatTitle => 'Oyun sohbetlerinde güvende kalmak';

  @override
  String get coachGamingChatBody =>
      'Oyunlar sosyaldir — takım arkadaşları hızla \"arkadaş\" olur ve hepsi çocuk değildir. İnternetin her yerindeki kuralları burada da konuşun: kişisel bilgi paylaşmamak, yabancılarla özel sohbetlere geçmemek ve hediye ya da hile teklif eden herkese şüpheyle yaklaşmak. Zaman zaman birlikte oynayın; oyun arkadaşı olmak iletişimi açık tutar.';

  @override
  String get coachGamingChatTip1 =>
      'Kiminle oynadıklarını ve nasıl tanıştıklarını sorun.';

  @override
  String get coachGamingChatTip2 =>
      'Anlaşın: sohbetlerde gerçek ad, adres, okul veya fotoğraf paylaşılmayacak.';

  @override
  String get coachGamingChatTip3 =>
      'Hediye tekliflerini ve hile bağlantılarını tehlike işareti olarak görün.';

  @override
  String get coachGamingChatTip4 => 'Ara sıra oyuna siz de katılın.';

  @override
  String get coachDefaultTitle => 'Sakin bir ilk konuşma';

  @override
  String get coachDefaultBody =>
      'Uyarı neyle ilgili olursa olsun, ilk konuşma tonu belirler. Sakin kalın, onları koruduğunuzu açıkça söyleyin ve nasıl hissettikleri ile ne olduğu hakkında açık sorular sorun. Amaç size her şeyi anlatan bir çocuk yetiştirmek — gizlemekte ustalaşan bir çocuk değil.';

  @override
  String get coachDefaultTip1 =>
      'Başlamadan önce derin bir nefes alın — sakinlik bulaşıcıdır.';

  @override
  String get coachDefaultTip2 =>
      'Sadece kuralı değil, neden önemsediğinizi de söyleyin.';

  @override
  String get coachDefaultTip3 =>
      'Açık sorular sorun: ne oldu, nasıl hissediyorsun.';

  @override
  String get coachDefaultTip4 =>
      'Birlikte üzerinde anlaştığınız bir planla bitirin.';

  @override
  String languageAlwaysOn(String name) {
    return '$name her zaman açık.';
  }

  @override
  String get p01PreviewChild1Name => 'Leyla';

  @override
  String get p01PreviewChild1Initial => 'L';

  @override
  String get p01PreviewChild2Name => 'Ömer';

  @override
  String get p01PreviewChild2Initial => 'Ö';

  @override
  String get p01PreviewChild3Name => 'Maya';

  @override
  String get p01PreviewChild3Initial => 'M';

  @override
  String get p01PreviewChild4Name => 'Zeyd';

  @override
  String get p01PreviewChild4Initial => 'Z';

  @override
  String get notificationChannelAlertsName => 'OSRA uyarıları';

  @override
  String get notificationChannelAlertsDesc =>
      'Ailenizden kilit ekranı, ekran süresi ve güvenlik uyarıları';

  @override
  String get notificationChannelQuietName => 'OSRA sessiz uyarıları';

  @override
  String get notificationChannelQuietDesc =>
      'Sessiz almayı seçtiğiniz uyarılar';

  @override
  String get privacyCopyEmailSubject => 'Veri kopyası talebi';

  @override
  String get tzCityUtc => 'UTC';

  @override
  String get tzCityDubai => 'Dubai';

  @override
  String get tzCityRiyadh => 'Riyad';

  @override
  String get tzCityKuwait => 'Kuveyt';

  @override
  String get tzCityDoha => 'Doha';

  @override
  String get tzCityManama => 'Manama';

  @override
  String get tzCityMuscat => 'Maskat';

  @override
  String get tzCityAmman => 'Amman';

  @override
  String get tzCityCairo => 'Kahire';

  @override
  String get tzCityLondon => 'Londra';

  @override
  String get tzCityBerlin => 'Berlin';

  @override
  String get tzCityParis => 'Paris';

  @override
  String get tzCityIstanbul => 'İstanbul';

  @override
  String get tzCityKarachi => 'Karaçi';

  @override
  String get tzCityMumbai => 'Mumbai';

  @override
  String get tzCityJakarta => 'Cakarta';

  @override
  String get tzCityKualaLumpur => 'Kuala Lumpur';

  @override
  String get tzCitySingapore => 'Singapur';

  @override
  String get tzCityTokyo => 'Tokyo';

  @override
  String get tzCityNewYork => 'New York';

  @override
  String get tzCityChicago => 'Şikago';

  @override
  String get tzCityLosAngeles => 'Los Angeles';

  @override
  String get tzCityBuenosAires => 'Buenos Aires';

  @override
  String socialAlertContentCountTitle(int count, String app) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$app uygulamasında endişe verici içerik',
      one: '$app uygulamasında endişe verici içerik',
    );
    return '$_temp0';
  }

  @override
  String socialAlertMoreContentPush(int count, String child, String app) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          '$child için $app uygulamasında daha fazla endişe verici içerik ($count)',
      one: '$child için $app uygulamasında daha fazla endişe verici içerik',
    );
    return '$_temp0';
  }

  @override
  String socialAlertLatestContentAt(String time) {
    return 'Son: $time';
  }

  @override
  String get socialContextFlaggedContentLabel => 'İşaretlenen içerik';

  @override
  String get alertCategoryHelplineVisit => 'Yardım ve kriz hizmetleri';

  @override
  String get alertTitleHelplineVisit =>
      'Bir yardım veya kriz hizmetine bağlantı';

  @override
  String alertBodyHelplineVisit(String service) {
    return 'Bu cihaz $service hizmetine bağlanmaya çalıştı. Bu, sayfayı kimse açmasa bile arka planda gerçekleşebilir. Bu hizmet her zaman açık kalır.';
  }

  @override
  String get alertBodyHelplineVisitNoName =>
      'Bu cihaz bir yardım veya kriz hizmetine bağlanmaya çalıştı. Bu, sayfayı kimse açmasa bile arka planda gerçekleşebilir. Bu hizmet her zaman açık kalır.';

  @override
  String get usageArchiveTailLabel => 'Saat dilimi güncellemesinden önce';

  @override
  String get setupMonitoringInAppSearchOnNote =>
      'Bu profil için açık. Bunu istediğin zaman Sosyal izleme bölümünden değiştirebilirsin.';

  @override
  String get setupMonitoringInAppSearchOffNote =>
      'Bu profil için kapalı. Bunu istediğin zaman Sosyal izleme bölümünden değiştirebilirsin.';

  @override
  String get setupMonitoringInAppSearchLoading =>
      'Mevcut ayar kontrol ediliyor…';

  @override
  String get setupMonitoringInAppSearchLoadFailed =>
      'Mevcut arama ayarı yüklenemedi.';

  @override
  String get planTitle => 'Aile planı';

  @override
  String get planIntro =>
      'Tek plan, ailenizdeki tüm çocukları ve cihazları kapsar.';

  @override
  String get planActive => 'Aile planınız etkin.';

  @override
  String planRenewsOn(String date) {
    return 'Yenilenme tarihi: $date';
  }

  @override
  String planEndsOn(String date) {
    return 'Bitiş tarihi: $date';
  }

  @override
  String get planAppStoreName => 'App Store';

  @override
  String planGrace(String store) {
    return 'Son ödemeniz alınamadı. $store üzerinden ödeme yönteminizi kısa sürede güncelleyin, aksi halde OSRA duraklatılacak ve çocuklarınızın cihazlarını korumayı bırakacak.';
  }

  @override
  String get planGraceCoParent =>
      'Aile planınızın son ödemesi alınamadı. Aile sahibinden ödeme yöntemini kısa sürede güncellemesini isteyin, aksi halde OSRA duraklatılacak ve çocuklarınızın cihazlarını korumayı bırakacak.';

  @override
  String planOnHold(String store) {
    return 'Ödemeniz alınamadığı için OSRA duraklatıldı. Çocuklarınızın cihazları korunmuyor. Yeniden başlatmak için $store üzerinden ödeme yönteminizi güncelleyin. Cihazlar eşleştirilmiş kalır.';
  }

  @override
  String get planOnHoldCoParent =>
      'Bir ödeme alınamadığı için OSRA duraklatıldı. Çocuklarınızın cihazları korunmuyor. Aile sahibinden ödeme yöntemini güncellemesini isteyin. Cihazlar eşleştirilmiş kalır.';

  @override
  String planPaused(String store) {
    return 'Abonelik $store üzerinde duraklatıldığı için OSRA duraklatıldı. Çocuklarınızın cihazları korunmuyor. Yeniden başlatmak için aboneliği oradan sürdürün.';
  }

  @override
  String get planPausedCoParent =>
      'Abonelik duraklatıldığı için OSRA duraklatıldı. Çocuklarınızın cihazları korunmuyor. Aile sahibinden aboneliği sürdürmesini isteyin.';

  @override
  String planPending(String store) {
    return 'Ödemeniz $store tarafından hâlâ işleniyor. Ödeme tamamlandığında plan başlar.';
  }

  @override
  String planEnding(String date) {
    return 'Aile planınızın bitiş tarihi: $date. Bu tarihten sonra OSRA çocuklarınızın cihazlarını korumayı bırakır.';
  }

  @override
  String get planEnded =>
      'Aile planınız sona erdi. Çocuklarınızın cihazları korunmuyor.';

  @override
  String get planNone => 'Ailenizin henüz bir planı yok.';

  @override
  String get planUnknown =>
      'Uygulamanın bu sürümü planınızı gösteremiyor. OSRA uygulamasını güncelleyin.';

  @override
  String get planMonthly => 'Aylık';

  @override
  String get planYearly => 'Yıllık';

  @override
  String planPricePerMonth(String price) {
    return 'Ayda $price';
  }

  @override
  String planPricePerYear(String price) {
    return 'Yılda $price';
  }

  @override
  String get planSubscribe => 'Abone ol';

  @override
  String get planResubscribe => 'Yeniden abone ol';

  @override
  String planAutoRenewNote(String store) {
    return 'Abonelik, siz iptal edene kadar otomatik olarak yenilenir. İstediğiniz zaman $store üzerinden iptal edebilirsiniz.';
  }

  @override
  String get planTermsLink => 'Kullanım koşulları';

  @override
  String get planPrivacyLink => 'Gizlilik politikası';

  @override
  String get planRestore => 'Satın alımları geri yükle';

  @override
  String get planRestoreNone => 'Bu mağaza hesabında satın alım bulunamadı.';

  @override
  String planManage(String store) {
    return '$store üzerinden yönet';
  }

  @override
  String get planUpdatePayment => 'Ödemeyi güncelle';

  @override
  String planOtherStore(String store) {
    return 'Bu plan $store üzerinden satın alındı ve oradan yönetiliyor.';
  }

  @override
  String get planOwnerOnly =>
      'Yalnızca aile sahibi abone olabilir veya planı değiştirebilir.';

  @override
  String get planConfirmEmail =>
      'Önce e-posta adresinizi doğrulayın, ardından abone olun. Sizden ücret alınmadı.';

  @override
  String planStoreUnavailable(String store) {
    return '$store şu anda yanıt vermiyor. Daha sonra tekrar deneyin.';
  }

  @override
  String planPurchaseFailed(String store) {
    return 'İşlem tamamlanamadı. $store üzerinde bir ödeme görüyorsanız Satın alımları geri yükle’ye dokunun.';
  }

  @override
  String get planConfirming =>
      'Ödemeniz alındı, onaylamamız sürüyor. Tekrar ödeme yapmayın.';

  @override
  String get planCheckAgain => 'Yeniden kontrol et';

  @override
  String get planOtherFamily => 'Bu satın alım başka bir aile hesabına ait.';

  @override
  String get planLoadFailed => 'Planınız yüklenemedi.';

  @override
  String get commandResetPin => 'PIN\'i sıfırla';

  @override
  String get statusUnconfirmed => 'Cihaz onaylamadı';

  @override
  String resetPinTitle(String device) {
    return '$device cihazında PIN sıfırlama';
  }

  @override
  String get resetPinIntro =>
      'Çocuğunuzun telefonu için yeni bir ebeveyn PIN\'i seçin. Çocuğunuza PIN\'in sıfırlandığı bildirilir ancak PIN gösterilmez.';

  @override
  String get resetPinNew => 'Yeni PIN';

  @override
  String get showPin => 'PIN\'i göster';

  @override
  String get hidePin => 'PIN\'i gizle';

  @override
  String get resetPinRepeat => 'Yeni PIN\'i tekrar girin';

  @override
  String get resetPinRule => '4 ila 8 rakam kullanın.';

  @override
  String get resetPinWeak =>
      'Bu PIN çok kolay tahmin edilir. Başka bir PIN seçin.';

  @override
  String get resetPinMismatch => 'İki PIN eşleşmiyor.';

  @override
  String resetPinOpenIphone(String button) {
    return 'Çocuğunuzun iPhone\'unda OSRA Kids\'i açın, ardından burada \"$button\" düğmesine dokunun.';
  }

  @override
  String get resetPinProof => 'Kimliğinizi doğrulayın';

  @override
  String get resetPinWrongProof => 'Şifre veya kod yanlış. PIN değiştirilmedi.';

  @override
  String get resetPinWaiting => 'Gönderildi. Çocuğunuzun telefonu bekleniyor';

  @override
  String get resetPinWaitingDetail =>
      'Telefon açık ve internete bağlı olmalıdır. İstek 15 dakika sonra sona erer.';

  @override
  String get resetPinChanged => 'PIN değiştirildi';

  @override
  String resetPinStillOpen(String name) {
    return '$name adlı çocuğunuzun telefonu eski PIN ile açıldı ve hâlâ açık olabilir. Şimdi kilitleyebilirsiniz.';
  }

  @override
  String get resetPinLockNow => 'Şimdi kilitle';

  @override
  String get resetPinNotDelivered => 'Teslim edilmedi';

  @override
  String get resetPinNotDeliveredDetail =>
      'Çocuğunuzun telefonu yeni PIN\'i zamanında almadı. Eski PIN hâlâ geçerli.';

  @override
  String get resetPinUnconfirmed => 'PIN\'in değişip değişmediği doğrulanamadı';

  @override
  String get resetPinUnconfirmedDetail =>
      'Çocuğunuzun telefonu isteği aldı ancak yanıt vermedi. Önce telefonda yeni PIN\'i deneyin. Çalışmazsa eskisini kullanın.';

  @override
  String get resetPinReplaced => 'Daha yeni bir sıfırlamayla değiştirildi';

  @override
  String get resetPinUnknown => 'Sonuç kontrol edilemedi';

  @override
  String get resetPinCheckAgain => 'Yeniden kontrol et';

  @override
  String get resetPinNotSupported => 'Bu cihazda henüz desteklenmiyor';

  @override
  String get resetPinCannotCheck =>
      'Çocuğunuzun telefonu kontrol edilemedi. O telefonda OSRA Kids uygulamasını açıp tekrar deneyin.';

  @override
  String get resetPinNotPaired =>
      'Çocuğunuzun telefonu artık bağlı değil. Önce yeniden eşleştirin.';

  @override
  String waitAfterReset(String time) {
    return 'Hesabınızın iki adımlı doğrulaması sıfırlandı. Ailenizi korumak için bunu şu zamandan sonra yapabilirsiniz: $time.';
  }

  @override
  String familyDeletionTitle(String time) {
    return 'Aileniz $time tarihinde silinecek';
  }

  @override
  String get familyDeletionMine =>
      'Şifrenizi bilen biri web üzerinden bunu istedi. Bunu istemiyorsanız buradan iptal edin.';

  @override
  String get familyDeletionByOwner =>
      'Aile sahibi web üzerinden bunu istedi. Bu sizi şaşırttıysa aile sahibiyle konuşun veya buradan iptal edin.';

  @override
  String familyDeletionOwnerOnly(String email) {
    return 'Aile sahibi web üzerinden bunu tekrar istedi. Bu kez yalnızca aile sahibi iptal edebilir. Bunu aile sahibinin istemediğini düşünüyorsanız $email adresine yazın.';
  }

  @override
  String get familyDeletionCancel => 'Silmeyi iptal et';

  @override
  String get familyDeletionCancelled => 'Silme işlemi iptal edildi';

  @override
  String get familyDeletionCancelledMine =>
      'Hiçbir şey silinmedi. Bunu siz istemediyseniz birisi şifrenizi biliyor demektir. Hemen yeni bir şifre seçin.';

  @override
  String get familyDeletionNothingDeleted => 'Hiçbir şey silinmedi.';

  @override
  String get familyDeletionTooLate => 'Bu işlem artık iptal edilemez';

  @override
  String get familyDeletionTooLateBody =>
      'Silme işlemi başladı veya zaten tamamlandı.';

  @override
  String get familyDeletionEnded => 'Silme işlemi durduruldu';

  @override
  String get familyDeletionEndedBody =>
      'Hiçbir şey silinmedi. Aileyi hâlâ silmek istiyorsanız yeni bir bağlantı isteyin.';

  @override
  String get familyDeletionEndedChanged =>
      'Şifreniz veya bir giriş yönteminiz değişti, bu yüzden silme işlemini durdurduk. Hiçbir şey silinmedi. Aileyi hâlâ silmek istiyorsanız yeni bir bağlantı isteyin.';

  @override
  String get familyDeletionEndedUsed =>
      'Birisi OSRA uygulamasında hesabınızı kullandığı için silme işlemini durdurduk. Hiçbir şey silinmedi. Aileyi hâlâ silmek istiyorsanız yeni bir bağlantı isteyin.';

  @override
  String get familyDeletionEndedFamily =>
      'Ailede bir şey değişti, bu yüzden silme işlemini durdurduk. Hiçbir şey silinmedi. Aileyi hâlâ silmek istiyorsanız yeni bir bağlantı isteyin.';

  @override
  String resetPinRecentChange(String time) {
    return 'Şifreniz veya giriş kodlarınız yakın zamanda değişti. Ailenizi korumak için PIN\'i şu zamandan sonra sıfırlayabilirsiniz: $time.';
  }

  @override
  String resetPinLimit(String time) {
    return 'Bu cihazda çok fazla PIN sıfırlama yapıldı. Şu zamandan sonra tekrar deneyin: $time.';
  }

  @override
  String get commandRefusedPinNotChanged =>
      'Çocuğunuzun telefonundaki PIN değişmedi. Mevcut PIN hâlâ geçerli.';

  @override
  String get commandRefusedPinExpired =>
      'PIN değiştirilmedi. Çocuğunuzun telefonundaki tarih ve saati kontrol edip tekrar deneyin.';

  @override
  String get alertTitleDevicePinReset => 'PIN sıfırlama gönderildi';

  @override
  String get alertTitleDevicePinResetRefused => 'PIN sıfırlama reddedildi';

  @override
  String alertBodyDevicePinReset(String who, String device) {
    return '$who, $device cihazına yeni bir PIN gönderdi. Telefon bunu aldığında eski PIN geçersiz olur.';
  }

  @override
  String alertBodyDevicePinResetRefused(String who, String device) {
    return '$who, $device cihazındaki PIN\'i sıfırlamaya çalıştı. Bu hesabın şifresi veya giriş kodları son 24 saat içinde değiştiği için OSRA isteği reddetti.';
  }

  @override
  String get childNotAvailableYet => 'OSRA bu çocuk için henüz kullanılamıyor.';

  @override
  String get childNoLongerAvailable =>
      'OSRA artık bu çocuk için kullanılamıyor.';

  @override
  String rulesDaysValue(String days, String value) {
    return '$days: $value';
  }

  @override
  String rulesTimeRange(String start, String end) {
    return '$start – $end';
  }

  @override
  String rulesNameAndTime(String name, String time) {
    return '$name, $time';
  }

  @override
  String get rulesNoSchoolDays => 'Okul günü seçilmedi';

  @override
  String rulesCategoriesBlocked(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count kategori engellendi',
      zero: 'Engellenen kategori yok',
    );
    return '$_temp0';
  }

  @override
  String get rulesSafeSearchOn => 'Güvenli Arama açık';

  @override
  String get rulesSafeSearchOff => 'Güvenli Arama kapalı';

  @override
  String rulesAppsBlocked(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count uygulama engellendi',
    );
    return '$_temp0';
  }

  @override
  String rulesAppsLimited(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count uygulamada süre sınırı var',
    );
    return '$_temp0';
  }

  @override
  String rulesAppsAlwaysAllowed(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count uygulama her zaman izinli',
    );
    return '$_temp0';
  }

  @override
  String get rulesAppsNone => 'Engellenen veya sınırlanan uygulama yok';

  @override
  String get rulesRoutinesNone => 'Henüz rutin yok';

  @override
  String rulesRoutinesMore(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count tane daha',
    );
    return '$_temp0';
  }

  @override
  String get alertsNeedsYou => 'Sizi bekleyenler';

  @override
  String get alertsNothingNeedsYou => 'Şu anda sizi bekleyen bir şey yok';

  @override
  String alertsCountAtLeast(String count) {
    return '$count+';
  }

  @override
  String alertsDayAndTime(String day, String time) {
    return '$day, $time';
  }

  @override
  String get alertReviewPending => 'İncelendi olarak işaretleniyor…';

  @override
  String get alertReviewNewMessage =>
      'Bir mesaj daha işaretlendi. Bu uyarıyı kaldırmak için mesajı inceleyin.';

  @override
  String get alertReviewSeeMessage => 'Mesajı göster';

  @override
  String get alertReviewUpdated =>
      'Bu uyarı güncellendi. İncelendi olarak işaretlemeden önce tekrar kontrol edin.';

  @override
  String get alertReviewNotAllowed =>
      'Yanıtınız kaydedildi. Uyarıları incelendi olarak işaretleyebilmek için aile sahibinizden izin isteyin.';

  @override
  String get alertReviewOffline =>
      'İncelendi olarak işaretlenemedi. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String get alertReviewRateLimited =>
      'Şu anda çok fazla istek var. Biraz bekleyin ve tekrar deneyin.';

  @override
  String get alertReviewFailed =>
      'İncelendi olarak işaretlenemedi. Tekrar deneyin.';

  @override
  String get alertReviewFailedAnswerSaved =>
      'Yanıtınız kaydedildi. Bu uyarı incelendi olarak işaretlenemedi. Tekrar deneyin.';

  @override
  String get noConnectionStaysSignedIn =>
      'Bu telefonda oturumunuz açık kalır. OSRA tekrar bağlanmaya çalışıyor.';

  @override
  String get signOutFailed =>
      'Çıkış yapılamadı. Bağlantınızı kontrol edip tekrar deneyin.';

  @override
  String get insightsTimeByAppTitle => 'Uygulama ve kategoriye göre süre';

  @override
  String insightsLatest(String item) {
    return 'En son: $item';
  }

  @override
  String insightsItemWithKind(String item, String kind) {
    return '$item ($kind)';
  }

  @override
  String insightsMostUsed(String app, String time) {
    return 'En çok kullanılan: $app, $time';
  }

  @override
  String insightsCallsAndTextsCount(String calls, String texts) {
    return '$calls, $texts';
  }

  @override
  String get insightsHistoryRowNote => 'Gün gün, ziyaret edilen sitelerle';

  @override
  String removeNamedItem(String name) {
    return 'Kaldır: $name';
  }

  @override
  String insightsLastDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Son $count gün',
      one: 'Son 1 gün',
    );
    return '$_temp0';
  }

  @override
  String get quotedMaskDate => '[tarih]';

  @override
  String get quotedMaskNumber => '[numara]';

  @override
  String get quotedMaskPhone => '[telefon numarası]';

  @override
  String get quotedMaskEmail => '[e-posta adresi]';

  @override
  String pinOpenUntil(String time) {
    return '$time saatine kadar açık';
  }

  @override
  String get pinOpenUntilParentLocks =>
      'Bir ebeveyn yeniden kilitleyene kadar açık';

  @override
  String get pinOpenedWithPin => 'Ebeveyn PIN\'i ile açıldı';

  @override
  String pinLockedAgainAt(String time) {
    return '$time saatinde yeniden kilitlendi';
  }

  @override
  String pinLockNotConfirmed(String time) {
    return '$time saatinden beri yeniden kilitli olmalı. Henüz onaylanmadı.';
  }

  @override
  String get alertTitleComputerZone =>
      'Bu bilgisayarın saat dilimi değiştirildi';

  @override
  String alertBodyComputerZone(String newZone, String oldZone) {
    return 'Bilgisayar artık $newZone saat dilimini gösteriyor. Uyku vakti ve süre sınırları hâlâ $oldZone saat dilimine göre. Taşındıysanız veya seyahatteyseniz yeni saat dilimini kullanın. Değilse eskisi kalsın.';
  }

  @override
  String alertTitleUpdateNotConfirmed(String computer) {
    return 'Güncelleme doğrulanmadı: $computer';
  }

  @override
  String get alertTitleUpdateNotConfirmedGeneric => 'Güncelleme doğrulanmadı';

  @override
  String alertBodyUpdateNotConfirmed(String computer) {
    return 'OSRA Kids şu bilgisayarda güncelleniyor ve henüz bildirim göndermedi: $computer. O zamana kadar Kilit, web filtresi ve SOS orada çalışmayabilir. Bu mesaj kalırsa bilgisayarı yeniden başlatın.';
  }

  @override
  String computerZoneUse(String zone) {
    return '$zone kullanın';
  }

  @override
  String computerZoneKeep(String zone) {
    return '$zone kalsın';
  }

  @override
  String computerZoneKept(String newZone, String oldZone) {
    return 'Bu bilgisayarın saati $newZone saat dilimini gösteriyor. Uyku vakti ve süre sınırları $oldZone saat dilimine göre.';
  }

  @override
  String get alertTitlePinPaused =>
      'Bu bilgisayarda ebeveyn PIN’i duraklatıldı';

  @override
  String get alertBodyPinPaused =>
      'OSRA Kids, PIN deneme sayısını okuyamadı. Güvenlik için ebeveyn PIN’i 1 saat sonra yeniden çalışacaktır. Bilgisayarın kilidini istediğiniz zaman telefonunuzdan açabilirsiniz.';

  @override
  String get authenticatorNeeded =>
      'Bu adım için bir kimlik doğrulayıcı uygulamasına ihtiyacınız var. Bir kez kurun, sonra buraya dönün.';

  @override
  String get resetPinAfterAuthenticator =>
      'Kimlik doğrulayıcı uygulamasını kurduktan 24 saat sonra PIN sıfırlayabilirsiniz.';

  @override
  String get alertTitleAfterRestore =>
      'Lütfen ailenizin ayarlarını kontrol edin';

  @override
  String alertBodyAfterRestoreCheckSettings(String from, String to) {
    return 'OSRA’yı bir yedekten geri yüklememiz gerekti. $from ile $to arasında yapılan değişiklikler eksik olabilir. Lütfen bunları bir kez kontrol edin:';
  }

  @override
  String get alertAfterRestoreRules =>
      'Kurallar, süre sınırları ve engellenen siteler: her şey ayarladığınız gibi mi?';

  @override
  String get alertAfterRestoreNotifications =>
      'Bildirimler ve mesaj kontrolleri: doğru kişiler ve uyarılar açık mı?';

  @override
  String get alertAfterRestoreBirthDates =>
      'Doğum tarihleri: her çocuk için hâlâ doğru mu?';

  @override
  String get alertAfterRestoreDevices =>
      'Cihazlar: bu süre içinde bir cihaz bağladıysanız yeniden bağlayın. Çocuğunuzun sayfasını açın ve \"Cihaz eşleştir\" seçeneğine dokunun.';

  @override
  String alertAfterRestoreTime(String time, String zone) {
    return '$time ($zone)';
  }

  @override
  String get alertAfterRestoreButton => 'Ayarları kontrol et';

  @override
  String deleteAccountStillBilled(String store) {
    return 'Hesabınızı silmek aboneliğinizi iptal etmez. Önce $store üzerinden iptal edin, aksi halde sizden ücret alınmaya devam edilir.';
  }

  @override
  String trialSignupTitle(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: '$days gün ücretsiz',
      one: '1 gün ücretsiz',
    );
    return '$_temp0';
  }

  @override
  String get trialSignupStart =>
      'Ücretsiz günleriniz, e-posta adresinizi onayladığınızda başlar. Ödeme yöntemi gerekmez ve otomatik olarak ücret alınmaz. İstediğiniz zaman abone olabilirsiniz.';

  @override
  String trialSignupPrice(String month, String year) {
    return 'Ücretsiz günlerden sonra abonelik ücreti ayda $month veya yılda $year.';
  }

  @override
  String trialSignupPriceLater(String store) {
    return 'Abone olmadan önce fiyatı $store üzerinde görürsünüz.';
  }

  @override
  String get trialSignupEnd =>
      'Abone olmazsanız OSRA ücretsiz günlerden sonra duraklatılır ve çocuklarınızın cihazlarını korumayı bırakır.';

  @override
  String get trialActive => 'Ücretsiz deneme süreniz devam ediyor.';

  @override
  String trialDaysLeft(int days, String date) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: '$days gün kaldı. Ücretsiz denemenin bitiş tarihi: $date.',
      one: '1 gün kaldı. Ücretsiz denemenin bitiş tarihi: $date.',
    );
    return '$_temp0';
  }

  @override
  String get trialNoCharge =>
      'Otomatik olarak ücret alınmaz. Abonelik yoksa OSRA ücretsiz denemeden sonra duraklatılır ve çocuklarınızın cihazlarını korumayı bırakır.';

  @override
  String trialLostDays(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other:
          'Şimdi abone olursanız ödemeyi bugün yapar ve kalan $days ücretsiz gününüzü kaybedersiniz.',
      one:
          'Şimdi abone olursanız ödemeyi bugün yapar ve son ücretsiz gününüzü kaybedersiniz.',
    );
    return '$_temp0';
  }

  @override
  String trialEnding(String date) {
    return 'Ücretsiz denemenizin bitiş tarihi: $date. Abonelik yoksa OSRA bu tarihten sonra çocuklarınızın cihazlarını korumayı bırakır.';
  }

  @override
  String get trialEnded =>
      'Ücretsiz denemeniz sona erdi. OSRA’nın çocuklarınızın cihazlarını koruması için abonelik gerekir.';

  @override
  String get pairNeedsPlan =>
      'İlk cihazınızı bağlamak için ailenizin bir aboneliği olmalı.';

  @override
  String planFinalPrice(String store) {
    return 'Ödeme yapmadan önce $store varsa vergi dahil son fiyatı gösterir.';
  }
}
