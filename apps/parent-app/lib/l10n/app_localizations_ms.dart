// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Malay (`ms`).
class AppLocalizationsMs extends AppLocalizations {
  AppLocalizationsMs([String locale = 'ms']) : super(locale);

  @override
  String get appName => 'OSRA';

  @override
  String get deleteAccountTitle => 'Padam akaun';

  @override
  String get deleteAccountFamilyWarning =>
      'Tindakan ini akan memadam seluruh keluarga anda: setiap anak, setiap peranti dan setiap ibu bapa lain. Tindakan ini tidak boleh dibuat asal.';

  @override
  String get deleteAccountSelfWarning =>
      'Tindakan ini akan memadam akaun anda dan melog keluar anda. Keluarga serta anak-anak anda kekal.';

  @override
  String get deleteAccountFamilyStopsTitle => 'Perkara yang dipadam';

  @override
  String get deleteAccountFamilyStopsData =>
      'Data setiap anak: sejarah lokasi, aktiviti apl dan web serta imbasan sembang.';

  @override
  String get deleteAccountFamilyStopsDevices =>
      'Setiap peranti yang digandingkan akan dinyahpaut dan OSRA Kids akan berhenti memantau.';

  @override
  String get deleteAccountFamilyStopsParents =>
      'Setiap akaun ibu bapa, termasuk akaun anda.';

  @override
  String get deleteAccountSelfStopsTitle => 'Perkara yang dipadam';

  @override
  String get deleteAccountSelfStopsAccount =>
      'Akaun dan log masuk anda. Keluarga akan terus berfungsi tanpa anda.';

  @override
  String get deleteAccountSelfStopsFamilyKept =>
      'Anak-anak kekal dipantau oleh ahli keluarga yang lain.';

  @override
  String deleteAccountTypeEmail(String email) {
    return 'Taip e-mel anda untuk mengesahkan: $email';
  }

  @override
  String get deleteAccountTypeHint => 'Pemadaman tidak boleh dibuat asal.';

  @override
  String get deleteAccountSubmit => 'Padam akaun';

  @override
  String get deleteAccountBusy => 'Memadam…';

  @override
  String get deleteAccountPasswordRequired =>
      'Masukkan kata laluan anda. Kod sahaja tidak boleh memadam akaun.';

  @override
  String get deleteAccountReauthFailed =>
      'Kata laluan atau kod tersebut tidak diterima. Tiada apa-apa yang dipadam.';

  @override
  String get deleteAccountConsentHeld =>
      'Anda memegang rekod persetujuan untuk seorang anak dalam keluarga lain, jadi akaun ini belum boleh dipadam.';

  @override
  String get deleteAccountOnlyOwner =>
      'Hanya pemilik keluarga boleh memadam keluarga ini.';

  @override
  String get deleteAccountOwnerMustUseFamily =>
      'Akaun ini ialah pemilik keluarga, jadi gunakan pemadaman keluarga.';

  @override
  String get deleteAccountLoadFailed =>
      'Tidak dapat memuatkan keluarga anda. Semak sambungan anda dan cuba lagi.';

  @override
  String get deleteAccountFailed =>
      'Tidak dapat memadam akaun anda. Semak sambungan anda dan cuba lagi.';

  @override
  String get cancel => 'Batal';

  @override
  String get save => 'Simpan';

  @override
  String get add => 'Tambah';

  @override
  String get continueLabel => 'Teruskan';

  @override
  String get close => 'Tutup';

  @override
  String get tryAgain => 'Cuba lagi';

  @override
  String get retry => 'Cuba semula';

  @override
  String get dismiss => 'Ketepikan';

  @override
  String get system => 'Sistem';

  @override
  String get light => 'Cerah';

  @override
  String get dark => 'Gelap';

  @override
  String get english => 'English';

  @override
  String get arabic => 'العربية';

  @override
  String get unknown => 'Tidak diketahui';

  @override
  String get never => 'tidak pernah';

  @override
  String get timeUnknown => 'masa tidak diketahui';

  @override
  String get saving => 'Menyimpan…';

  @override
  String minutesShort(int minutes) {
    return '$minutes min';
  }

  @override
  String get appTagline => 'OSRA — kawalan ibu bapa untuk keluarga anda';

  @override
  String get serverLabel => 'Pelayan';

  @override
  String get serverHint => 'http://hos:port';

  @override
  String serverShown(String url) {
    return 'Pelayan: $url';
  }

  @override
  String get invalidServer =>
      'Masukkan pelayan yang sah, cth. http://192.168.1.5:3000';

  @override
  String get emailLabel => 'E-mel';

  @override
  String get passwordLabel => 'Kata laluan';

  @override
  String get accountPasswordLabel => 'Kata laluan akaun OSRA';

  @override
  String get accountPasswordNotPin => 'Bukan PIN ibu bapa.';

  @override
  String get mfaLoginStepTitle => 'Masukkan kod 6 digit anda';

  @override
  String get mfaLoginStepBody =>
      'Pengesahan dua langkah dihidupkan untuk akaun ini. Buka aplikasi pengesah anda dan masukkan kod yang dipaparkan untuk OSRA.';

  @override
  String get mfaLoginVerify => 'Sahkan';

  @override
  String get mfaLoginBack => 'Gunakan akaun lain';

  @override
  String get mfaLoginCodeWrong =>
      'Kod tersebut tidak diterima. Masukkan kod terbaharu daripada aplikasi anda.';

  @override
  String get signIn => 'Log masuk';

  @override
  String get createAccount => 'Cipta akaun';

  @override
  String get consentRequired =>
      'Untuk mencipta akaun, sila tandakan kotak ini.';

  @override
  String get familyNameLabel => 'Nama keluarga';

  @override
  String get yourNameLabel => 'Nama anda';

  @override
  String get regionLabel => 'Rantau';

  @override
  String get regionUS => 'Amerika Syarikat';

  @override
  String get regionEU => 'Kesatuan Eropah';

  @override
  String get regionUK => 'United Kingdom';

  @override
  String get regionOther => 'Lain-lain';

  @override
  String get register => 'Daftar';

  @override
  String get registerFieldsHint =>
      'Menggunakan e-mel dan kata laluan di atas. Kata laluan memerlukan sekurang-kurangnya 12 aksara.';

  @override
  String get registerPasswordTooShort =>
      'Kata laluan terlalu pendek. Gunakan sekurang-kurangnya 12 aksara.';

  @override
  String get registerNamesRequired => 'Masukkan nama anda dan nama keluarga.';

  @override
  String get registerEmailTaken =>
      'Akaun dengan e-mel ini sudah wujud. Log masuk sahaja atau gunakan e-mel lain.';

  @override
  String get authEmailInvalid => 'Masukkan alamat e-mel yang sah.';

  @override
  String get authFieldsInvalid =>
      'Sesetengah butiran tidak diterima. Semak borang dan cuba lagi.';

  @override
  String get familyMapTooltip => 'Peta keluarga';

  @override
  String get alertsTooltip => 'Amaran';

  @override
  String get familyMembersMenu => 'Ahli keluarga';

  @override
  String get appearanceMenu => 'Penampilan';

  @override
  String get digestPreferencesMenu => 'Keutamaan ringkasan';

  @override
  String get settingsTitle => 'Tetapan';

  @override
  String get settingsGroupLanguage => 'Bahasa dan penampilan';

  @override
  String get settingsGroupSecurity => 'Keselamatan';

  @override
  String get settingsGroupAccount => 'Akaun';

  @override
  String get settingsSignOut => 'Log keluar';

  @override
  String get settingsSignOutAll => 'Log keluar daripada semua peranti';

  @override
  String get settingsValueOn => 'Hidup';

  @override
  String get settingsValueOff => 'Mati';

  @override
  String get settingsSignOutAllTitle => 'Log keluar daripada semua peranti?';

  @override
  String get settingsSignOutAllBody =>
      'Anda perlu log masuk semula pada setiap peranti yang menggunakan akaun anda, termasuk peranti ini.';

  @override
  String get settingsSignOutAllConfirm => 'Log keluar di semua tempat';

  @override
  String get settingsSecurityCardTitle => 'Lengkapkan perlindungan akaun anda';

  @override
  String get settingsSecurityCardLine => 'Pengesahan dua langkah dimatikan';

  @override
  String get settingsSecurityCardButton => 'Hidupkan';

  @override
  String get settingsTimeZone => 'Zon masa';

  @override
  String get signOutTooltip => 'Log keluar';

  @override
  String get familyLoadFailed =>
      'Tidak dapat memuatkan keluarga anda. Semak sambungan anda dan cuba lagi.';

  @override
  String get noChildrenYet => 'Tiada anak lagi — ketik \"Tambah anak\"';

  @override
  String get addChild => 'Tambah anak';

  @override
  String get statusOnline => 'dalam talian';

  @override
  String get statusOffline => 'luar talian';

  @override
  String get noLocationYet => 'Tiada lokasi lagi';

  @override
  String childLocationAtPlace(String place) {
    return 'Di $place';
  }

  @override
  String childLocationNearPlace(String place) {
    return 'Berhampiran $place';
  }

  @override
  String get screenTime => 'Masa skrin';

  @override
  String screenTimeValue(int minutes, int limit) {
    String _temp0 = intl.Intl.pluralLogic(
      limit,
      locale: localeName,
      other: '$limit min',
      zero: '— min',
    );
    return '$minutes / $_temp0';
  }

  @override
  String liveActivityToday(String app, int minutes) {
    return '$app · $minutes min hari ini';
  }

  @override
  String wellbeingScore(int score) {
    return 'Kesejahteraan $score/100';
  }

  @override
  String get wellbeingUsage => 'penggunaan';

  @override
  String get wellbeingSocial => 'sosial';

  @override
  String get wellbeingSafety => 'keselamatan';

  @override
  String get paused => 'Dihentikan sementara';

  @override
  String get internet => 'Internet';

  @override
  String get internetPausing => 'Menghentikan sementara internet…';

  @override
  String get internetResuming => 'Menyambung semula internet…';

  @override
  String get internetPauseConfirmed => 'Internet dihentikan sementara';

  @override
  String get internetResumeConfirmed => 'Internet disambung semula';

  @override
  String get internetPausePartial =>
      'Internet dihentikan sementara pada sesetengah peranti';

  @override
  String get internetResumePartial =>
      'Internet disambung semula pada sesetengah peranti';

  @override
  String get internetPauseUnconfirmed => 'Henti sementara belum disahkan';

  @override
  String get internetResumeUnconfirmed => 'Penyambungan semula belum disahkan';

  @override
  String get internetConfirmAll => 'Semua peranti telah mengesahkan';

  @override
  String internetConfirmCount(int done, int total) {
    return 'Disahkan pada $done daripada $total peranti';
  }

  @override
  String internetExcluded(String device) {
    return '$device tidak disertakan';
  }

  @override
  String internetUnavailable(String device) {
    return '$device belum mengesahkan';
  }

  @override
  String internetWaitingOn(String device) {
    return 'Menunggu pengesahan daripada $device';
  }

  @override
  String internetNotConfirmed(String device) {
    return '$device tidak mengesahkan';
  }

  @override
  String pauseInternetTitle(String name) {
    return 'Henti sementara internet untuk $name?';
  }

  @override
  String resumeInternetTitle(String name) {
    return 'Sambung semula internet untuk $name?';
  }

  @override
  String get pauseInternetBody =>
      'Laman web dan apl yang memerlukan internet berhenti berfungsi sehingga anda menyambungnya semula. Pada telefon dan tablet, apl dalam senarai “Sentiasa dibenarkan” terus berfungsi. Pada iPhone dan iPad, semua apl lain kecuali Telefon turut ditutup.';

  @override
  String get internetRetryPause =>
      'Hantar semula permintaan henti sementara ke semua peranti';

  @override
  String get internetRetryResume =>
      'Hantar semula permintaan sambung semula ke semua peranti';

  @override
  String get internetRetryPauseSentence =>
      'Hantar semula permintaan henti sementara ke semua peranti.';

  @override
  String get internetRetryResumeSentence =>
      'Hantar semula permintaan sambung semula ke semua peranti.';

  @override
  String get resumeInternetBody =>
      'Peraturan apl dan laman web yang disimpan masih berkuat kuasa.';

  @override
  String get pause => 'Henti sementara';

  @override
  String get resume => 'Sambung semula';

  @override
  String get internetChangeFailed =>
      'Tidak dapat menukar akses internet. Semak sambungan anda dan cuba lagi.';

  @override
  String get parentalConsent => 'Persetujuan ibu bapa';

  @override
  String get childDetails => 'Butiran anak';

  @override
  String get consentNotice =>
      'Sebelum anda menambah anak, kami perlu mengesahkan bahawa anda ialah ibu bapa atau penjaga mereka.';

  @override
  String get consentMethodLabel => 'Kaedah persetujuan';

  @override
  String get jurisdictionLabel => 'Di manakah keluarga anda tinggal?';

  @override
  String get childNameLabel => 'Nama anak';

  @override
  String get birthDateLabel => 'Tarikh lahir';

  @override
  String get birthDateHelp => 'Peraturan umur OSRA menggunakan tarikh ini.';

  @override
  String get birthDateRequired =>
      'Pilih tarikh lahir anak anda. OSRA adalah untuk kanak-kanak bawah 18 tahun.';

  @override
  String get birthDateMissing => 'Tarikh lahir belum diisi';

  @override
  String get childFallback => 'Anak';

  @override
  String get tabOverview => 'Ringkasan';

  @override
  String get tabApps => 'Apl';

  @override
  String get tabSocial => 'Sosial';

  @override
  String get tabLocation => 'Lokasi';

  @override
  String get tabAlerts => 'Amaran';

  @override
  String get reportsTooltip => 'Laporan';

  @override
  String get searchSafetyTooltip => 'Keselamatan carian & web';

  @override
  String get editRules => 'Edit peraturan';

  @override
  String bornOn(String date) {
    return 'Lahir $date';
  }

  @override
  String get socialMonitoringTitle => 'Pemantauan sosial';

  @override
  String get devices => 'Peranti';

  @override
  String get pairADevice => 'Gandingkan peranti';

  @override
  String get noDevicesRegistered => 'Tiada peranti didaftarkan';

  @override
  String get renameDevice => 'Tukar nama peranti';

  @override
  String get renameDeviceTitle => 'Tukar nama peranti';

  @override
  String get deviceNameLabel => 'Nama peranti';

  @override
  String get deviceNameHint => 'cth. Telefon sekolah';

  @override
  String get deviceNameHelper =>
      'Hanya anda dan ibu bapa bersama dapat melihat nama ini.';

  @override
  String deviceNameUseModel(String model) {
    return 'Gunakan nama model ($model)';
  }

  @override
  String get deviceNameEmpty => 'Masukkan nama untuk peranti ini.';

  @override
  String deviceNameTooLong(int max) {
    return 'Gunakan sehingga $max aksara.';
  }

  @override
  String get renameDeviceSuccess => 'Nama peranti ditukar';

  @override
  String get renameDeviceFailed =>
      'Tidak dapat menukar nama peranti. Semak sambungan internet anda dan cuba lagi.';

  @override
  String get removeDevice => 'Alih keluar peranti';

  @override
  String removeDeviceConfirmTitle(String device) {
    return 'Alih keluar $device?';
  }

  @override
  String get removeDeviceConfirmBody =>
      'Telefon ini akan berhenti dilindungi. Untuk menggunakannya semula, anda mesti menggandingkannya sekali lagi.';

  @override
  String removeDeviceSuccess(String device) {
    return '$device telah dialih keluar.';
  }

  @override
  String get removeDeviceFailed =>
      'Tidak dapat mengalih keluar peranti. Semak sambungan anda dan cuba lagi.';

  @override
  String lastSeenLabel(String time) {
    return 'Terakhir dilihat: $time';
  }

  @override
  String get deliveryStatus => 'Status penghantaran';

  @override
  String get ring => 'Dering';

  @override
  String get lock => 'Kunci';

  @override
  String get unlock => 'Buka kunci';

  @override
  String get pauseNet => 'Henti net';

  @override
  String get resumeNet => 'Sambung net';

  @override
  String get checkingCommandDelivery => 'Menyemak penghantaran perintah…';

  @override
  String get commandDeliveryUnavailable =>
      'Penghantaran perintah tidak tersedia';

  @override
  String get noCommandsYet => 'Tiada perintah lagi';

  @override
  String latestCommand(String type, String status, String time) {
    return 'Terkini: $type · $status · $time';
  }

  @override
  String get bonusTime => 'Masa tambahan';

  @override
  String get extraScreenTimeToday => 'Masa skrin tambahan hari ini sahaja';

  @override
  String bonusGranted(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '+$minutes minit tambahan diberikan hari ini',
      one: '+1 minit tambahan diberikan hari ini',
    );
    return '$_temp0';
  }

  @override
  String get bonusFailed =>
      'Tidak dapat menambah masa tambahan. Semak sambungan anda dan cuba lagi.';

  @override
  String get windDown => 'Persediaan tidur';

  @override
  String get windDownBody =>
      'Peranti memaparkan amaran waktu tidur yang lembut, kemudian dikunci.';

  @override
  String get windDownSubtitle => 'Amaran lembut, kemudian skrin dikunci';

  @override
  String windDownConfirm(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: 'Skrin akan dikunci dalam $minutes minit pada peranti',
      one: 'Skrin akan dikunci dalam 1 minit pada peranti',
    );
    return '$_temp0';
  }

  @override
  String get windDownFailed =>
      'Tidak dapat memulakan persediaan tidur. Semak sambungan anda dan cuba lagi.';

  @override
  String commandQueued(String command, String device) {
    return '$command dalam giliran untuk $device — peranti belum mengesahkannya lagi.';
  }

  @override
  String netQueued(String action, String device) {
    return '$action dalam giliran untuk $device — peranti belum mengesahkannya lagi.';
  }

  @override
  String get commandFailed =>
      'Tidak dapat menghantar perintah. Semak sambungan anda dan cuba lagi.';

  @override
  String commandErrorForbidden(String command, String device) {
    return 'Anda tiada kebenaran untuk menghantar $command kepada $device. Pemilik keluarga boleh memberi anda akses.';
  }

  @override
  String commandErrorRateLimited(String command, String device) {
    return '$command tidak dihantar kepada $device: terlalu banyak permintaan buat masa ini. Cuba lagi dalam seminit.';
  }

  @override
  String commandErrorConsentWithdrawn(String command, String device) {
    return '$command tidak dihantar kepada $device: anak ini tiada persetujuan aktif, jadi pemantauan dihentikan sementara. Buka Persetujuan ibu bapa pada halaman anak untuk melihat sebabnya.';
  }

  @override
  String commandErrorJurisdictionMismatch(String command, String device) {
    return '$command tidak dihantar kepada $device: persetujuan anak ini diberikan untuk rantau yang berbeza daripada keluarga anda, jadi pemantauan dihentikan sementara. Buka Persetujuan ibu bapa pada halaman anak untuk butiran.';
  }

  @override
  String commandRefusedBackgroundLocation(String command, String device) {
    return '$command tidak dihantar kepada $device. Lokasi di sana tidak ditetapkan kepada “Benarkan sepanjang masa”. Buka OSRA Kids pada $device dan benarkannya supaya Cari dan amaran tempat berfungsi.';
  }

  @override
  String commandRefusedLocationPermission(String command, String device) {
    return '$command tidak dihantar kepada $device: peranti tiada kebenaran lokasi. Minta anak anda membuka OSRA Kids dan memberikan kebenaran lokasi.';
  }

  @override
  String get commandRefusedLockScreen =>
      'Kunci tidak dapat dikekalkan pada peranti anak anda: hidupkan perkhidmatan kebolehcapaian OSRA Kids di sana.';

  @override
  String get commandRefusedLockScreenIos =>
      'Buka OSRA Kids pada iPhone anak anda dan benarkan akses kepada Masa Skrin.';

  @override
  String get commandRefusedLockScreenUnknownDevice =>
      'Buka OSRA Kids pada peranti anak anda dan lengkapkan langkah kebenaran.';

  @override
  String get commandRefusedWebFilter =>
      'Penapis web belum disediakan pada peranti anak anda, jadi internet tidak dihentikan sementara.';

  @override
  String get commandRefusedWebFilterStart =>
      'Henti sementara internet tidak dapat dimulakan pada peranti anak anda. Buka OSRA Kids di sana dan cuba lagi.';

  @override
  String get commandRefusedUnsupportedCommand =>
      'Perintah ini memerlukan versi OSRA Kids yang lebih baharu pada peranti anak anda.';

  @override
  String commandRefusedNotSupported(String command, String device) {
    return '$command tidak tersedia pada $device: peranti atau versi apl ini tidak menyokongnya, jadi tiada apa-apa dihantar.';
  }

  @override
  String get commandRefusedInvalidPayload =>
      'Peranti menolak tetapan perintah ini.';

  @override
  String get rulesBehindHint => 'Telefon belum menerima perubahan ini lagi.';

  @override
  String get rulesWaitingFirstApply =>
      'Menunggu telefon menggunakan peraturan.';

  @override
  String get rulesLoadFailed =>
      'Tidak dapat memuatkan peraturan. Semak sambungan anda dan cuba lagi.';

  @override
  String get noPerAppRules => 'Tiada peraturan mengikut apl';

  @override
  String get appActionBlock => 'Sekat';

  @override
  String get appActionTimeLimit => 'Had masa';

  @override
  String get appActionAllow => 'Benarkan';

  @override
  String get locationLoadFailed =>
      'Tidak dapat memuatkan lokasi. Semak sambungan anda dan cuba lagi.';

  @override
  String get noLocationReported => 'Tiada lokasi dilaporkan lagi';

  @override
  String accuracyLabel(int meters, String time) {
    return 'Ketepatan ±$meters m · $time';
  }

  @override
  String accuracyShort(int meters) {
    return '±$meters m';
  }

  @override
  String get mapPreview => 'Pratonton peta';

  @override
  String get mapLoadFailed => 'Tidak dapat memuatkan peta.';

  @override
  String get locationHistoryLoadFailed =>
      'Tidak dapat memuatkan sejarah lokasi. Semak sambungan anda dan cuba lagi.';

  @override
  String get noLocationHistoryToday => 'Tiada sejarah lokasi untuk hari ini';

  @override
  String get todaysRoute => 'Laluan hari ini';

  @override
  String get back15Tooltip => 'Undur 15 min';

  @override
  String get forward15Tooltip => 'Maju 15 min';

  @override
  String get accuracyUnknown => 'ketepatan tidak diketahui';

  @override
  String get readPermissionRequired =>
      'Pemilik keluarga anda boleh memberi anda akses kepada perkara ini.';

  @override
  String get readErrorConsentMissing =>
      'Perubahan ini tidak disimpan: anak ini tiada persetujuan aktif, jadi pemantauan dihentikan sementara. Buka Persetujuan ibu bapa pada halaman anak untuk melihat sebabnya.';

  @override
  String get readErrorConsentRegion =>
      'Perubahan ini tidak disimpan: persetujuan anak ini diberikan untuk rantau yang berbeza daripada keluarga anda. Buka Persetujuan ibu bapa pada halaman anak untuk butiran.';

  @override
  String addChildConsentRegion(String region) {
    return 'Rantau persetujuan mesti sepadan dengan rantau keluarga anda ($region). Pilih $region dan cuba lagi.';
  }

  @override
  String get p04WhatWeCollect => 'Data yang kami kumpul';

  @override
  String get p04GuardianConfirm =>
      'Saya ialah ibu bapa atau penjaga sah kepada anak ini.';

  @override
  String get p04GuardianRequired =>
      'Tandakan kotak untuk mengesahkan bahawa anda ialah ibu bapa atau penjaga anak ini.';

  @override
  String get editBirthDateTitle => 'Betulkan tarikh lahir';

  @override
  String get editBirthDateNote =>
      'Peraturan umur OSRA menggunakan tarikh ini, jadi perubahan boleh menghidupkan atau mematikan ciri. OSRA menyimpan rekod perubahan ini.';

  @override
  String editBirthDateLocked(String email) {
    return 'Tarikh lahir ini tidak boleh diubah di sini. Tulis ke $email untuk bantuan.';
  }

  @override
  String get editBirthDateWouldEnd =>
      'Tarikh ini akan menamatkan OSRA untuk anak ini, jadi ia tidak disimpan. Semak tarikh itu. Hanya pemilik keluarga boleh mengesahkannya.';

  @override
  String get endOsraTitle => 'Adakah tarikh ini betul?';

  @override
  String endOsraBody(String date, String child) {
    return 'Dengan tarikh lahir $date, OSRA tamat untuk $child. Peraturan, Kunci, lokasi, amaran dan SOS semuanya berhenti. Anda tidak boleh menukar kembali tarikh itu dalam apl.';
  }

  @override
  String get endOsraZoneTitle => 'Adakah zon masa ini betul?';

  @override
  String endOsraZoneBody(String zone, String children) {
    return 'Dengan zon masa $zone, OSRA tamat untuk $children. Peraturan, Kunci, lokasi, amaran dan SOS semuanya berhenti.';
  }

  @override
  String endOsraConfirmChild(String child) {
    return 'Tamatkan OSRA untuk $child';
  }

  @override
  String get endOsraConfirmChildren => 'Tamatkan OSRA untuk anak-anak ini';

  @override
  String get alertTitleTimeZoneCheck => 'Semak zon masa keluarga';

  @override
  String get alertTitleProtectionOnAgain => 'Perlindungan OSRA aktif semula';

  @override
  String alertBodyProtectionOnAgain(String child) {
    return 'Zon masa keluarga telah ditukar, dan OSRA berfungsi semula untuk $child. Semak sama ada setiap peranti dilindungi.';
  }

  @override
  String get awaitingRestartIphone =>
      'OSRA belum melindungi iPhone ini. Buka OSRA Kids padanya dan benarkan Masa Skrin semula.';

  @override
  String get awaitingRestartDevice =>
      'OSRA belum melindungi peranti ini. Buka OSRA Kids padanya dan semak sama ada ia disambungkan ke internet.';

  @override
  String alertBodyTimeZoneCheckOwner(String zone, String child) {
    return 'Dengan zon masa $zone, OSRA telah berhenti untuk $child. Adakah zon masa ini betul? Buka apl OSRA untuk menjawab.';
  }

  @override
  String alertBodyTimeZoneCheck(String child) {
    return 'Dengan zon masa keluarga, OSRA telah berhenti untuk $child. Pemilik keluarga diminta menyemaknya.';
  }

  @override
  String alertBodyTimeZoneEnded(String child) {
    return 'Dengan zon masa keluarga, OSRA tamat untuk $child. Peraturan, Kunci, lokasi, amaran dan SOS tidak lagi berfungsi pada peranti $child.';
  }

  @override
  String get endOsraOthersTold => 'Ibu bapa lain dimaklumkan.';

  @override
  String get endOsraConfirm => 'Tamatkan OSRA untuk anak ini';

  @override
  String get goBack => 'Kembali';

  @override
  String get alertTitleProtectionEnded => 'Perlindungan OSRA telah tamat';

  @override
  String alertBodyProtectionEnded(String who, String child) {
    return '$who mengesahkan tarikh lahir yang menamatkan OSRA untuk $child. Peraturan, Kunci, lokasi, amaran dan SOS tidak lagi berfungsi pada peranti $child.';
  }

  @override
  String alertTitleConsentWithdrawn(String child) {
    return 'OSRA telah berhenti untuk $child';
  }

  @override
  String alertBodyConsentWithdrawn(String who, String child) {
    return '$who telah menarik balik persetujuan untuk $child. SOS, amaran, lokasi, peraturan dan Kunci berhenti berfungsi pada peranti $child. OSRA tidak mengumpulkan data baharu tentang $child. Data yang telah dikumpulkan tidak dipadamkan oleh tindakan ini. $who boleh memberikan persetujuan semula dalam apl OSRA, kemudian OSRA akan bermula semula.';
  }

  @override
  String alertBodyConsentWithdrawnNoName(String child) {
    return 'Pemilik keluarga telah menarik balik persetujuan untuk $child. SOS, amaran, lokasi, peraturan dan Kunci berhenti berfungsi pada peranti $child. OSRA tidak mengumpulkan data baharu tentang $child. Data yang telah dikumpulkan tidak dipadamkan oleh tindakan ini. Pemilik keluarga boleh memberikan persetujuan semula dalam apl OSRA, kemudian OSRA akan bermula semula.';
  }

  @override
  String get p04AddTitle => 'Tambah anak';

  @override
  String get familyDone => 'Selesai';

  @override
  String get familyMembersTitle => 'Ahli keluarga';

  @override
  String get familyParentsHeading => 'Ibu bapa';

  @override
  String get familyNoParents => 'Tiada ibu bapa ditemui';

  @override
  String get familyInviteMember => 'Jemput ahli';

  @override
  String get familyPendingInvites => 'Jemputan belum selesai';

  @override
  String get familyInvitesLoadFailed =>
      'Tidak dapat memuatkan jemputan. Semak sambungan anda dan cuba lagi.';

  @override
  String get familyNoPendingInvites => 'Tiada jemputan belum selesai';

  @override
  String get familyRevokeInvite => 'Batalkan jemputan';

  @override
  String familyInviteRevoked(String email) {
    return 'Jemputan kepada $email dibatalkan';
  }

  @override
  String get familyRevokeFailed =>
      'Tidak dapat membatalkan jemputan. Semak sambungan anda dan cuba lagi.';

  @override
  String get familyEnterEmail => 'Masukkan alamat e-mel';

  @override
  String get familyInviteSent => 'Jemputan dihantar';

  @override
  String get familyEmailLabel => 'E-mel';

  @override
  String get familyRoleLabel => 'Peranan';

  @override
  String get familyRoleCoParent => 'Ibu bapa bersama';

  @override
  String get familyRoleGuardian => 'Penjaga';

  @override
  String get familyPermissions => 'Kebenaran';

  @override
  String get listSeparator => ', ';

  @override
  String familyInviteSentTo(String email) {
    return 'Jemputan dihantar kepada $email.';
  }

  @override
  String get familyTokenExplanation =>
      '(binaan ujian: kongsi token ini — ibu bapa yang dijemput mendaftar, kemudian hantar permintaan POST untuk menerimanya)';

  @override
  String get familySendInvite => 'Hantar jemputan';

  @override
  String get familyCopyToken => 'Salin token';

  @override
  String get familyTokenCopied => 'Token disalin';

  @override
  String get familyPermRules => 'Peraturan';

  @override
  String get familyPermLocation => 'Lokasi';

  @override
  String get familyPermAlerts => 'Amaran';

  @override
  String get familyPermSocial => 'Sosial';

  @override
  String get familyMapTitle => 'Peta keluarga';

  @override
  String get familyMapAddGeofence => 'Tambah tempat';

  @override
  String familyMapLastUpdate(String time) {
    return 'Kemas kini terakhir: $time';
  }

  @override
  String get familyMapLastUpdateUnknown => 'tidak diketahui';

  @override
  String familyMapBattery(int pct) {
    return 'Bateri: $pct%';
  }

  @override
  String get familyMapRing => 'Deringkan peranti';

  @override
  String get familyMapLock => 'Kunci peranti';

  @override
  String familyMapRingQueued(String model) {
    return 'Deringan dalam giliran untuk $model — peranti belum mengesahkannya lagi.';
  }

  @override
  String familyMapLockQueued(String model) {
    return 'Kunci dalam giliran untuk $model — peranti belum mengesahkannya lagi.';
  }

  @override
  String get familyMapCommandFailed =>
      'Tidak dapat menghantar perintah. Semak sambungan anda dan cuba lagi.';

  @override
  String get familyMapNoChildren => 'Tiada anak untuk dipaparkan';

  @override
  String get familyMapEnterLabel => 'Masukkan label';

  @override
  String familyMapGeofenceAdded(String name) {
    return 'Tempat \"$name\" ditambah';
  }

  @override
  String get familyMapChild => 'Anak';

  @override
  String get familyMapLabelField => 'Label (cth. Sekolah)';

  @override
  String familyMapRadius(int meters) {
    return 'Jejari: $meters m';
  }

  @override
  String familyMapMeters(int meters) {
    return '$meters m';
  }

  @override
  String get familyMapCreate => 'Cipta';

  @override
  String get alertsLoadFailed =>
      'Tidak dapat memuatkan amaran. Semak sambungan anda dan cuba lagi.';

  @override
  String get noRecentAlerts => 'Tiada amaran terkini';

  @override
  String get acknowledgeTooltip => 'Sahkan';

  @override
  String ageRating(String rating) {
    return 'Penarafan umur: $rating';
  }

  @override
  String get risks => 'Risiko';

  @override
  String get saferAlternatives => 'Alternatif lebih selamat';

  @override
  String get noInsightsYet => 'Tiada cerapan untuk apl ini lagi';

  @override
  String get insightsLoadFailed =>
      'Tidak dapat memuatkan cerapan apl. Semak sambungan anda dan cuba lagi.';

  @override
  String get commandLock => 'Kunci';

  @override
  String get commandUnlock => 'Buka kunci';

  @override
  String get commandRing => 'Dering';

  @override
  String get commandStopRing => 'Hentikan deringan';

  @override
  String get commandClearSos => 'Kosongkan SOS';

  @override
  String get commandPauseDevice => 'Henti sementara peranti';

  @override
  String get commandResumeDevice => 'Sambung semula peranti';

  @override
  String get commandPausingDevice => 'Menghentikan sementara…';

  @override
  String get commandResumingDevice => 'Menyambung semula…';

  @override
  String get commandPauseInternet => 'Henti sementara internet';

  @override
  String get commandResumeInternet => 'Sambung semula internet';

  @override
  String get scopeThisDevice => 'Peranti ini';

  @override
  String get scopeAllDevices => 'Semua peranti digandingkan';

  @override
  String get deviceControlPending => 'Menunggu peranti ini';

  @override
  String get deviceControlFailed =>
      'Peranti ini tidak dapat menggunakan perubahan';

  @override
  String get commandBonusTime => 'Masa tambahan';

  @override
  String get commandWindDown => 'Persediaan tidur';

  @override
  String get commandLocateNow => 'Cari sekarang';

  @override
  String get commandRulesUpdated => 'Kemas kini peraturan';

  @override
  String get commandConsentGranted => 'Persetujuan diberikan';

  @override
  String get commandConsentRevoked => 'Persetujuan ditarik balik';

  @override
  String get statusConfirmed => 'Disahkan oleh peranti';

  @override
  String get statusDelivered => 'Dihantar — menunggu pengesahan peranti';

  @override
  String get statusFailed => 'Tidak dapat dijalankan pada peranti';

  @override
  String get statusExpired => 'Tamat tempoh sebelum dihantar';

  @override
  String get statusPending => 'Belum selesai — menunggu peranti';

  @override
  String get alertsTitle => 'Amaran';

  @override
  String get noAlertsYet => 'Tiada amaran lagi';

  @override
  String get alertsMarkAllRead => 'Tandakan semua dibaca';

  @override
  String alertsMarkAllReadFor(String name) {
    return 'Tandakan semua dibaca untuk $name';
  }

  @override
  String get alertsDismissAll => 'Ketepikan semua';

  @override
  String alertsDismissAllFor(String name) {
    return 'Ketepikan semua untuk $name';
  }

  @override
  String alertsMarkedRead(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count amaran ditandakan dibaca',
      one: '1 amaran ditandakan dibaca',
      zero: 'Tiada amaran ditandakan dibaca',
    );
    return '$_temp0';
  }

  @override
  String alertsDismissed(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count amaran diketepikan',
      one: '1 amaran diketepikan',
      zero: 'Tiada amaran diketepikan',
    );
    return '$_temp0';
  }

  @override
  String get loadMore => 'Muat lagi';

  @override
  String get acknowledgeFailed =>
      'Tidak dapat mengetepikan amaran. Semak sambungan anda dan cuba lagi.';

  @override
  String categoryLabel(String category) {
    return 'Kategori: $category';
  }

  @override
  String severityLabel(String severity) {
    return 'Tahap keseriusan: $severity';
  }

  @override
  String timeLabel(String time) {
    return 'Masa: $time';
  }

  @override
  String get allowAction => 'Benarkan';

  @override
  String get blockThisApp => 'Sekat apl ini';

  @override
  String get appBlockedSnack => 'Apl disekat';

  @override
  String get blockFailed =>
      'Tidak dapat menyekat apl. Semak sambungan anda dan cuba lagi.';

  @override
  String get severityCritical => 'Kritikal';

  @override
  String get severityWarning => 'Amaran';

  @override
  String get severityInfo => 'Maklumat';

  @override
  String get alertCategoryWebThreat => 'Laman disekat';

  @override
  String get alertCategoryAppBlocked => 'Apl disekat';

  @override
  String get alertCategoryScreenTime => 'Masa skrin';

  @override
  String get alertCategoryGeofence => 'Tempat';

  @override
  String get alertCategorySos => 'SOS';

  @override
  String get alertCategoryAiConcern => 'Kandungan membimbangkan';

  @override
  String get alertCategoryCyberbullying => 'Buli';

  @override
  String get alertCategorySelfHarm => 'Mencederakan diri';

  @override
  String get alertCategoryGrooming => 'Pengantunan';

  @override
  String get alertCategoryTamper => 'Perlindungan';

  @override
  String get alertCategoryVpnDetected => 'VPN';

  @override
  String get alertCategoryInstallRequest => 'Apl baharu dipasang';

  @override
  String get alertCategoryUnknownContact => 'Kenalan tidak dikenali';

  @override
  String get tabScreenTime => 'Masa skrin';

  @override
  String get tabWebFilter => 'Penapis web';

  @override
  String get tabRoutines => 'Rutin';

  @override
  String dailyLimit(int minutes) {
    return 'Had harian: $minutes min';
  }

  @override
  String weekendLimit(int minutes) {
    return 'Had hujung minggu: $minutes min';
  }

  @override
  String get bedtime => 'Waktu tidur';

  @override
  String get starts => 'Mula';

  @override
  String get ends => 'Tamat';

  @override
  String get schoolHours => 'Waktu sekolah';

  @override
  String blockedNowBy(String reason, String time) {
    return 'Disekat sekarang oleh $reason (sehingga $time)';
  }

  @override
  String get weekdayMon => 'Isn';

  @override
  String get weekdayTue => 'Sel';

  @override
  String get weekdayWed => 'Rab';

  @override
  String get weekdayThu => 'Kha';

  @override
  String get weekdayFri => 'Jum';

  @override
  String get weekdaySat => 'Sab';

  @override
  String get weekdaySun => 'Ahd';

  @override
  String get recommendedProtection => 'Perlindungan disyorkan';

  @override
  String get recommendedProtectionSubtitle =>
      'Sekat kesemua 13 kategori yang disyorkan';

  @override
  String get disablingRecommended =>
      'Mematikan kategori yang disyorkan akan mengurangkan perlindungan. Teruskan?';

  @override
  String get blockedCategories => 'Kategori disekat';

  @override
  String get categoryPornography => 'Pornografi';

  @override
  String get categoryGambling => 'Perjudian';

  @override
  String get categoryDrugs => 'Dadah';

  @override
  String get categoryViolence => 'Keganasan';

  @override
  String get categoryWeapons => 'Senjata';

  @override
  String get categoryHate => 'Ucapan kebencian';

  @override
  String get categorySelfHarm => 'Mencederakan diri';

  @override
  String get categoryDating => 'Janji temu';

  @override
  String get categorySocialMediaNsfw => 'Media sosial dewasa';

  @override
  String get categoryChatRandom => 'Sembang rawak';

  @override
  String get categoryProxiesVpn => 'Proksi & VPN';

  @override
  String get categoryWarez => 'Cetak rompak';

  @override
  String get categoryAiChatbots => 'Bot sembang AI';

  @override
  String get categoryLgbt => 'LGBT';

  @override
  String get categorySocialMedia => 'Media sosial';

  @override
  String get categoryChat => 'Sembang';

  @override
  String get allowedDomainsLabel =>
      'Domain dibenarkan (dipisahkan dengan koma)';

  @override
  String get blockedDomainsLabel => 'Domain disekat (dipisahkan dengan koma)';

  @override
  String get enforceSafeSearch => 'Kuatkuasakan SafeSearch';

  @override
  String get youtubeRestrictedMode => 'Mod Sekatan YouTube';

  @override
  String get youtubeRestrictedDesc =>
      'Menyembunyikan kebanyakan video matang. Penapis YouTube sendiri mungkin terlepas sesetengah video, jadi untuk lebih pasti, sekat YouTube atau tetapkan had masa dalam Apl.';

  @override
  String get strict => 'Ketat';

  @override
  String get moderate => 'Sederhana';

  @override
  String get off => 'Mati';

  @override
  String get alwaysAllowed => 'Sentiasa dibenarkan';

  @override
  String get alwaysAllowedDesc =>
      'Apl ini kekal terbuka semasa waktu tidur, waktu sekolah, henti sementara dan rutin.';

  @override
  String get addPaymentApp => 'Tambah apl pembayaran';

  @override
  String get bedtimeBlocksPayments =>
      'Waktu tidur turut menyekat apl pembayaran seperti Samsung Pay atau Google Wallet. Jika keluarga anda memerlukannya pada waktu malam, tambahkannya ke Sentiasa dibenarkan di bawah.';

  @override
  String get noAlwaysAllowedApps => 'Tiada apl sentiasa dibenarkan lagi';

  @override
  String get addApp => 'Tambah apl';

  @override
  String get addAppRule => 'Tambah peraturan apl';

  @override
  String get chooseInstalledApp => 'Pilih daripada apl anak';

  @override
  String get installedAppsTitle => 'Apl dipasang';

  @override
  String get searchApps => 'Cari apl';

  @override
  String get showSystemApps => 'Tunjukkan apl sistem';

  @override
  String get alreadyRuled => 'Sudah ditetapkan peraturan';

  @override
  String get essentialAppRow =>
      'Sentiasa dibenarkan (diperlukan untuk panggilan dan keselamatan)';

  @override
  String get installedAppsEmpty => 'Tiada apl dilaporkan lagi';

  @override
  String get installedAppsEmptyHint =>
      'Senarai akan muncul selepas semakan masuk seterusnya daripada peranti anak (sehingga 15 minit).';

  @override
  String get appInfoOffTitle => 'Tidak menerima apl dan masa skrin';

  @override
  String get appInfoOffBody =>
      'Telefon anak anda tidak menghantarnya. Untuk menghidupkannya, buka OSRA Kids pada telefon itu dan selesaikan persediaan. Anda memerlukan PIN ibu bapa. Peraturan yang anda tetapkan masih berfungsi.';

  @override
  String get appInfoOffOlderList =>
      'Apl yang dipaparkan di sini adalah daripada kali terakhir senarai dihantar, jadi mungkin sudah tidak terkini.';

  @override
  String get appPickerIosEmptyTitle => 'Tiada apl dipilih lagi';

  @override
  String appPickerIosEmptyBody(Object child) {
    return 'Buka OSRA Kids pada iPhone $child dan pilih apl yang ingin anda uruskan. Apl tersebut akan muncul di sini.';
  }

  @override
  String get installedAppsNoMatch => 'Tiada apl sepadan dengan carian anda.';

  @override
  String get installedAppsLoadFailed =>
      'Tidak dapat memuatkan apl dipasang. Semak sambungan anda dan cuba lagi.';

  @override
  String get appNoLongerInstalled => 'Apl tidak lagi dipasang';

  @override
  String get appNoLongerInstalledRemove =>
      'Apl tidak lagi dipasang. Alih keluar';

  @override
  String get appNamePending => 'Nama belum tersedia lagi';

  @override
  String get appNamePendingRemove => 'Nama belum tersedia lagi. Alih keluar';

  @override
  String installedAppsTruncated(int count) {
    return 'Memaparkan $count apl pertama.';
  }

  @override
  String get addAlwaysAllowedTitle => 'Tambah apl sentiasa dibenarkan';

  @override
  String get appNameLabel => 'Nama apl';

  @override
  String get packageIdLabel => 'ID Pakej (cth. com.example.app)';

  @override
  String get limitPerDayLabel => 'Had (minit/hari)';

  @override
  String get addRoutine => 'Tambah rutin';

  @override
  String get editRoutine => 'Edit rutin';

  @override
  String get nameLabel => 'Nama';

  @override
  String startTimeButton(String time) {
    return 'Mula $time';
  }

  @override
  String endTimeButton(String time) {
    return 'Tamat $time';
  }

  @override
  String get blockedAppsLabel => 'Apl disekat (dipisahkan dengan koma)';

  @override
  String get allowedAppsLabel => 'Apl dibenarkan (dipisahkan dengan koma)';

  @override
  String get rulesSaved => 'Peraturan disimpan';

  @override
  String get reportsTitle => 'Laporan';

  @override
  String get screenTimeWebHistoryTooltip => 'Masa skrin & sejarah web';

  @override
  String get sevenDays => '7 hari';

  @override
  String get thirtyDays => '30 hari';

  @override
  String get reportLoadFailed =>
      'Tidak dapat memuatkan laporan. Semak sambungan anda dan cuba lagi.';

  @override
  String noActivityDays(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'Tiada aktiviti direkodkan dalam $days hari yang lalu',
      one: 'Tiada aktiviti direkodkan dalam sehari yang lalu',
    );
    return '$_temp0';
  }

  @override
  String get appUsage => 'Penggunaan apl';

  @override
  String totalAverage(int total, int avg) {
    return 'Jumlah $total min · purata $avg min/hari';
  }

  @override
  String chartLegendRow(String app, int minutes) {
    return '$app: $minutes min';
  }

  @override
  String get noAppUsage => 'Tiada penggunaan apl direkodkan';

  @override
  String get noPerAppBreakdown => 'Penggunaan mengikut apl tidak tersedia';

  @override
  String get webSection => 'Web';

  @override
  String urlVisits(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count lawatan URL',
      one: '1 lawatan URL',
      zero: 'Tiada lawatan URL',
    );
    return '$_temp0';
  }

  @override
  String get noBlockedDomains => 'Tiada domain disekat';

  @override
  String blockedTimes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'disekat $count×',
      one: 'disekat sekali',
    );
    return '$_temp0';
  }

  @override
  String get safeSearchForced => 'Carian YouTube ditetapkan kepada SafeSearch';

  @override
  String get restrictedModeNote =>
      'Mod Sekatan memerlukan pemeriksaan HTTPS pada komputer anak (lihat panduan)';

  @override
  String get socialAndCommunication => 'Sosial & komunikasi';

  @override
  String socialConcerns(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count isu sosial',
      one: '1 isu sosial',
      zero: 'Tiada isu sosial',
    );
    return '$_temp0';
  }

  @override
  String callsCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count panggilan',
      one: '1 panggilan',
      zero: 'Tiada panggilan',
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
      zero: 'Tiada SMS',
    );
    return '$_temp0';
  }

  @override
  String get screenTimeWebTitle => 'Masa skrin & web';

  @override
  String daysShort(int days) {
    return '$days hr';
  }

  @override
  String get couldNotLoadScreenTime =>
      'Tidak dapat memuatkan masa skrin. Semak sambungan anda dan cuba lagi.';

  @override
  String noScreenTimeData(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'Tiada data masa skrin dalam $days hari yang lalu',
      one: 'Tiada data masa skrin dalam sehari yang lalu',
    );
    return '$_temp0';
  }

  @override
  String noScreenTimeRecorded(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'Tiada masa skrin direkodkan dalam $days hari yang lalu',
      one: 'Tiada masa skrin direkodkan dalam sehari yang lalu',
    );
    return '$_temp0';
  }

  @override
  String totalOverDays(int total, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count hari',
      one: '1 hari',
    );
    return 'Jumlah $total min dalam $_temp0';
  }

  @override
  String fewerDaysReturned(int returned, int requested) {
    return 'Hanya $returned daripada $requested hari yang diminta dikembalikan; memaparkan hari tersebut seperti sedia ada.';
  }

  @override
  String get dayByDay => 'Hari demi hari';

  @override
  String get browsingHistory => 'Sejarah pelayaran';

  @override
  String get blockedOnly => 'Disekat sahaja';

  @override
  String get showLabel => 'Tunjukkan';

  @override
  String get couldNotLoadBrowsing =>
      'Tidak dapat memuatkan sejarah pelayaran. Semak sambungan anda dan cuba lagi.';

  @override
  String noBlockedSites(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'Tiada laman disekat dalam $days hari yang lalu',
      one: 'Tiada laman disekat dalam sehari yang lalu',
    );
    return '$_temp0';
  }

  @override
  String noBrowsingHistory(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'Tiada sejarah pelayaran dalam $days hari yang lalu',
      one: 'Tiada sejarah pelayaran dalam sehari yang lalu',
    );
    return '$_temp0';
  }

  @override
  String showingLatestVisits(int limit) {
    return 'Memaparkan $limit lawatan terkini — tingkatkan had untuk melihat lebih banyak.';
  }

  @override
  String get blocked => 'Disekat';

  @override
  String get allowed => 'Dibenarkan';

  @override
  String dayTooltip(String date, int minutes) {
    return '$date: $minutes min';
  }

  @override
  String get scanQr => 'Imbas kod QR ini dengan apl OSRA Kids.';

  @override
  String get typeSixDigit =>
      'Jika kamera tidak dapat mengimbasnya, taip kod 6 digit di bawah pada peranti anak.';

  @override
  String get codeExpired => 'Kod tamat tempoh';

  @override
  String get generateNewCode => 'Jana kod baharu untuk meneruskan gandingan.';

  @override
  String pairingQrSemantics(String code) {
    return 'Kod QR gandingan untuk $code';
  }

  @override
  String expiresIn(String time) {
    return 'Tamat tempoh dalam $time';
  }

  @override
  String get regenerate => 'Jana semula';

  @override
  String get copyCode => 'Salin kod';

  @override
  String get codeCopied => 'Kod disalin';

  @override
  String codeWorksOnce(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other:
          'Kod ini berfungsi sekali sahaja dan tamat tempoh selepas $minutes minit.',
      one: 'Kod ini berfungsi sekali sahaja dan tamat tempoh selepas 1 minit.',
    );
    return '$_temp0';
  }

  @override
  String get pairCodeError =>
      'Pelayan tidak mengembalikan kod gandingan yang boleh digunakan. Cuba Jana semula.';

  @override
  String get pairCreateError =>
      'Tidak dapat mencipta kod gandingan. Semak sambungan dan cuba lagi.';

  @override
  String get pairConsentError =>
      'Pelayan memerlukan persetujuan ibu bapa untuk anak ini sebelum boleh mencipta kod gandingan. Kembali dan tambah anak semula, kemudian cuba lagi.';

  @override
  String get pairClaimTitle => 'Satu peranti meminta untuk menyertai';

  @override
  String pairClaimBody(String device) {
    return '$device ingin digandingkan. Benarkan hanya jika peranti tersebut berada di hadapan anda.';
  }

  @override
  String get pairClaimDeny => 'Tolak';

  @override
  String get pairClaimAllowed =>
      'Dibenarkan. Telefon sedang menyelesaikan gandingan…';

  @override
  String pairClaimPaired(String device) {
    return '$device telah digandingkan.';
  }

  @override
  String get pairClaimDenied =>
      'Ditolak. Cipta kod baharu untuk menggandingkan telefon.';

  @override
  String get pairClaimError => 'Permintaan tidak berjaya. Cuba lagi.';

  @override
  String get pairClaimDataCleared =>
      'Data OSRA Kids telah dikosongkan pada telefon ini, jadi perlindungannya terhenti. Benarkan hanya jika anda menjangkakan perkara ini.';

  @override
  String get appearanceTitle => 'Penampilan';

  @override
  String get themeLabel => 'Tema';

  @override
  String get appearanceDesc =>
      'Sistem mengikut peranti ini. Cerah atau Gelap menggantikannya untuk OSRA sahaja.';

  @override
  String followingDevice(String mode) {
    return 'Mengikut peranti (kini $mode).';
  }

  @override
  String get lightAlwaysOn => 'Tema cerah sentiasa diaktifkan.';

  @override
  String get darkAlwaysOn => 'Tema gelap sentiasa diaktifkan.';

  @override
  String get languageLabel => 'Bahasa';

  @override
  String get languageDesc =>
      'Sistem mengikut peranti ini. Pilih bahasa untuk menukarnya dalam OSRA sahaja.';

  @override
  String followingLanguage(String language) {
    return 'Mengikut peranti (kini $language).';
  }

  @override
  String get englishAlwaysOn => 'Bahasa Inggeris sentiasa diaktifkan.';

  @override
  String get arabicAlwaysOn => 'Bahasa Arab sentiasa diaktifkan.';

  @override
  String get monitoring => 'Pemantauan';

  @override
  String get monitoringSaved => 'Pemantauan disimpan';

  @override
  String get saveFailed =>
      'Tidak dapat menyimpan perubahan. Semak sambungan anda dan cuba lagi.';

  @override
  String get saveFailedServer =>
      'Tidak dapat menyimpan perubahan anda. Perubahan anda masih di sini — cuba lagi.';

  @override
  String unsentChildPause(String child) {
    return 'Tidak dapat menghentikan sementara internet untuk $child.';
  }

  @override
  String unsentChildResume(String child) {
    return 'Tidak dapat menyambung semula internet untuk $child.';
  }

  @override
  String unsavedChildChange(String child) {
    return 'Tidak dapat menyimpan perubahan anda untuk $child.';
  }

  @override
  String get unsavedChildChangeOpen => 'Buka';

  @override
  String get saveMonitoring => 'Simpan pemantauan';

  @override
  String get concerns => 'Isu membimbangkan';

  @override
  String get flagVoteQuestion => 'Adakah tepat OSRA menandakan perkara ini?';

  @override
  String get flagVoteConcerning => 'Membimbangkan';

  @override
  String get flagVoteNotConcerning => 'Tidak membimbangkan';

  @override
  String get flagVoteHelp =>
      'Jawapan anda membantu OSRA menyemak mesej dengan lebih baik.';

  @override
  String get ownerPresenceBody =>
      'Buka kunci telefon untuk menyimpan perubahan pada tetapan keluarga anda.';

  @override
  String get ownerPresenceCancelled =>
      'Tiada apa-apa yang diubah. Sahkan identiti anda untuk menyimpan.';

  @override
  String get ownerPresenceNoLockTitle => 'Tetapkan kunci skrin dahulu';

  @override
  String get ownerPresenceNoLockBody =>
      'Untuk memastikan tetapan keluarga anda selamat, OSRA hanya menyimpan perubahan selepas anda membuka kunci telefon ini. Tambah PIN, corak, cap jari atau buka kunci wajah dalam Tetapan, kemudian kembali semula.';

  @override
  String get flagVoteThanks => 'Terima kasih, diambil maklum';

  @override
  String get socialMuteSenderMuted =>
      'Amaran mesej teks berulang daripada pengirim ini disenyapkan.';

  @override
  String get socialMuteTemplateSuppressed =>
      'Amaran untuk mesej serupa daripada pengirim ini disenyapkan selama 7 hari.';

  @override
  String get socialMuteNone =>
      'Terima kasih, jawapan anda telah disimpan. Tiada amaran disenyapkan.';

  @override
  String flagVoteBy(String name, String vote) {
    return '$name: $vote';
  }

  @override
  String get flagVoteA11yConcerning => 'Tandakan sebagai membimbangkan';

  @override
  String get flagVoteA11yNotConcerning =>
      'Tandakan sebagai tidak membimbangkan';

  @override
  String get flagVoteClear => 'Kosongkan undian';

  @override
  String get flagVoteCleared => 'Undian dikosongkan';

  @override
  String get flagVoteA11yClear => 'Kosongkan undian anda untuk mesej ini';

  @override
  String get vaultTrustCopy =>
      'Petikan dihantar melalui sambungan disulitkan dan disimpan dalam bentuk tersulit pada pelayan OSRA.';

  @override
  String get noConcernsDetected => 'Tiada isu membimbangkan dikesan';

  @override
  String get unknownContact => 'Kenalan tidak dikenali';

  @override
  String get unknownApp => 'Apl tidak dikenali';

  @override
  String get noPreviewAvailable => 'Tiada pratonton tersedia';

  @override
  String get viewInDecryptionVault => 'Lihat butiran';

  @override
  String get socialMessage => 'Mesej sosial';

  @override
  String get callsAndTexts => 'Panggilan telefon & SMS';

  @override
  String get iosNoCallMonitoring =>
      'iOS tidak menyokong pemantauan panggilan telefon atau mesej teks.';

  @override
  String get noCallsOrTexts => 'Tiada panggilan telefon atau mesej teks lagi';

  @override
  String get activityLockRow => 'Peranti dikunci';

  @override
  String activityLockRowDetail(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Skrin kunci muncul $count kali',
      one: 'Skrin kunci muncul sekali',
      zero: 'Skrin kunci tidak muncul',
    );
    return '$_temp0';
  }

  @override
  String get unknownNumber => 'Nombor tidak dikenali';

  @override
  String get trustedContacts => 'Kenalan dipercayai';

  @override
  String get trustedContactsDesc =>
      'Nombor di sini tidak akan mencetuskan isu sosial.';

  @override
  String get phoneNumberLabel => 'Nombor telefon';

  @override
  String get saveAllowlist => 'Simpan senarai dibenarkan';

  @override
  String get allowlistSaved => 'Senarai dibenarkan disimpan';

  @override
  String get relativeJustNow => 'baru sahaja';

  @override
  String relativeMinutesAgo(int count) {
    return '$count min lalu';
  }

  @override
  String relativeHoursAgo(int count) {
    return '$count jam lalu';
  }

  @override
  String alertChildLabel(String name) {
    return 'Anak: $name';
  }

  @override
  String relativeOverHoursAgo(int count) {
    return 'lebih $count jam lalu';
  }

  @override
  String relativeDaysAgo(int count) {
    return '$count hari lalu';
  }

  @override
  String get decryptedVaultContent => 'Mesej';

  @override
  String get encryptedFamilyVault => 'Disimpan dalam bentuk tersulit';

  @override
  String get decryptedContent => 'Petikan';

  @override
  String get copy => 'Salin';

  @override
  String get contentCopied => 'Kandungan disalin ke papan keratan';

  @override
  String get noPreviewContent => 'Tiada kandungan pratonton tersedia';

  @override
  String get detectedConcernTypes => 'Jenis isu yang dikesan';

  @override
  String get commandDeliveryTitle => 'Penghantaran perintah';

  @override
  String get couldNotLoadChild => 'Tidak dapat memuatkan anak ini';

  @override
  String get noDevicesForChild => 'Tiada peranti didaftarkan untuk anak ini';

  @override
  String get deliveryExplanation =>
      'Perintah hanya disahkan apabila peranti anak melaporkannya semula. Dihantar bermaksud peranti telah mengambilnya; ia belum mengesahkan pelaksanaannya.';

  @override
  String get couldNotLoadCommandHistory =>
      'Tidak dapat memuatkan sejarah perintah. Semak sambungan anda dan cuba lagi.';

  @override
  String createdEvent(String time) {
    return 'Dicipta $time';
  }

  @override
  String deliveredEvent(String time) {
    return 'Dihantar $time';
  }

  @override
  String confirmedEvent(String time) {
    return 'Disahkan $time';
  }

  @override
  String get mfaMenu => 'Pengesahan dua langkah';

  @override
  String get mfaSettingsTitle => 'Pengesahan dua langkah';

  @override
  String get mfaStatusOn => 'Hidup';

  @override
  String get mfaStatusOff => 'Mati';

  @override
  String get mfaSettingsStatusOn => 'Pengesahan dua langkah dihidupkan.';

  @override
  String get mfaSettingsStatusOff => 'Pengesahan dua langkah dimatikan.';

  @override
  String get mfaSettingsExplanation =>
      'Apabila dihidupkan, log masuk memerlukan kod daripada apl pengesah selain kata laluan anda.';

  @override
  String get mfaSetupAuthenticator => 'Sediakan pengesah';

  @override
  String get mfaReplaceAuthenticator => 'Gantikan pengesah';

  @override
  String get mfaRecoveryCodesTitle => 'Kod pemulihan';

  @override
  String get mfaRecoveryCodesExplanation =>
      'Sepuluh kod sekali guna. Setiap kod membolehkan anda log masuk sekali jika anda kehilangan pengesah anda.';

  @override
  String get mfaRegenerateCodes => 'Jana kod pemulihan baharu';

  @override
  String get mfaRegenerateWarning =>
      'Menjana kod baharu menggantikan kod lama. Kod lama berhenti berfungsi serta-merta.';

  @override
  String get mfaSessionNotice =>
      'Sesi anda tamat apabila pengesahan dua langkah dihidupkan. Log masuk semula menggunakan pengesah baharu anda.';

  @override
  String get forgotPasswordLink => 'Terlupa kata laluan?';

  @override
  String get forgotPasswordTitle => 'Tetapkan semula kata laluan anda';

  @override
  String get forgotPasswordIntro =>
      'Masukkan e-mel untuk akaun anda. Kami akan menghantar pautan untuk memilih kata laluan baharu. Pautan ini sah selama 15 minit.';

  @override
  String get forgotPasswordSubmit => 'Hantar pautan';

  @override
  String get forgotPasswordSent =>
      'Jika ada akaun yang menggunakan e-mel ini, pautan untuk memilih kata laluan baharu sedang dihantar. Semak peti masuk dan folder spam anda.';

  @override
  String get forgotPasswordBackToSignIn => 'Kembali ke log masuk';

  @override
  String get forgotPasswordEmailRequired => 'Masukkan e-mel anda.';

  @override
  String get forgotPasswordInvalidEmail => 'Semak alamat e-mel dan cuba lagi.';

  @override
  String get forgotPasswordUnavailable =>
      'Kami tidak dapat menghantar pautan buat masa ini. Cuba lagi dalam seminit.';

  @override
  String get forgotPasswordNetwork =>
      'Tidak dapat menghubungi OSRA. Semak sambungan anda dan cuba lagi.';

  @override
  String get mfaEnabledOtherDevicesSignedOut =>
      'Pengesahan dua langkah dihidupkan. Peranti anda yang lain telah dilog keluar.';

  @override
  String get mfaReauthTitle => 'Sahkan identiti anda';

  @override
  String get mfaReauthCode => 'Kod pengesah';

  @override
  String get mfaReauthRequired =>
      'Masukkan kata laluan anda atau kod pengesah semasa.';

  @override
  String get mfaReauthFailed => 'Kata laluan atau kod tersebut tidak diterima.';

  @override
  String get mfaReauthBoth =>
      'Masukkan kata laluan anda dan kod pengesah semasa.';

  @override
  String get mfaReauthPasswordExplanation =>
      'Masukkan kata laluan akaun anda untuk menjana kod pemulihan baharu.';

  @override
  String get mfaReauthPasswordRequired => 'Masukkan kata laluan anda.';

  @override
  String get mfaReauthPasswordFailed => 'Kata laluan tersebut tidak diterima.';

  @override
  String get mfaEnrollTitle => 'Sediakan pengesahan dua langkah';

  @override
  String get mfaEnrollIntro =>
      'Imbas kod ini dengan apl pengesah, kemudian masukkan kod enam digit yang dipaparkan.';

  @override
  String get mfaEnrollManual =>
      'Tidak dapat mengimbas? Masukkan kekunci ini dalam apl:';

  @override
  String get mfaSecretCopied => 'Kekunci disalin';

  @override
  String get mfaSecretSemantics => 'Kekunci persediaan pengesah';

  @override
  String get mfaEnrollAfterRecovery =>
      'Sediakan pengesah baharu untuk akaun ini. Sehingga anda mengesahkannya, pengesahan dua langkah kekal dimatikan.';

  @override
  String get mfaCodeFieldLabel => 'Kod enam digit';

  @override
  String get mfaVerify => 'Hidupkan pengesahan dua langkah';

  @override
  String get mfaVerifying => 'Menyemak…';

  @override
  String get mfaInvalidCode =>
      'Kod tersebut tidak diterima. Semak jam pada telefon anda dan cuba kod seterusnya.';

  @override
  String get mfaNotEnrolled =>
      'Persediaan ini tidak lagi berfungsi. Mulakan semula.';

  @override
  String get mfaSessionError =>
      'Sesi anda telah tamat. Log masuk semula dan cuba lagi.';

  @override
  String get mfaRecoveryExpired =>
      'Sesi pemulihan ini telah tamat. Mulakan pemulihan semula.';

  @override
  String get mfaTooManyAttempts =>
      'Terlalu banyak percubaan. Tunggu seminit dan cuba lagi.';

  @override
  String get mfaNetworkError =>
      'Tidak dapat menghubungi OSRA. Semak sambungan internet anda dan cuba lagi.';

  @override
  String get mfaRequestFailed => 'Permintaan tidak berjaya. Cuba lagi.';

  @override
  String get mfaEnrollError =>
      'Tidak dapat mencipta kekunci pengesah. Cuba lagi.';

  @override
  String get mfaNoRecoveryCodes =>
      'Pelayan tidak mengembalikan kod pemulihan. Cuba lagi sebelum meninggalkan skrin ini.';

  @override
  String get mfaCodesTitle => 'Simpan kod pemulihan anda';

  @override
  String get mfaCodesIntro =>
      'Sepuluh kod ini tidak akan dipaparkan lagi. Catat atau salin kod ini di tempat yang selamat.';

  @override
  String get mfaCopyAllCodes => 'Salin semua kod';

  @override
  String get mfaCodesCopied => 'Kod pemulihan disalin';

  @override
  String get mfaCodesSavedCheckbox => 'Saya telah menyimpan kod ini';

  @override
  String get mfaCodesConfirm => 'Saya telah menyimpan kod ini';

  @override
  String get mfaCodesLeaveTitle => 'Keluar tanpa menyimpan?';

  @override
  String get mfaCodesLeaveBody =>
      'Kod ini tidak boleh dipaparkan lagi. Jika anda keluar sekarang, anda perlu menjana set baharu daripada tetapan.';

  @override
  String get mfaCodesStay => 'Kekal';

  @override
  String get mfaCodesLeave => 'Keluar juga';

  @override
  String mfaCodesIssuedAt(String date) {
    return 'Dicipta $date';
  }

  @override
  String mfaRecoveryCodeSemantics(int index) {
    return 'Kod pemulihan $index';
  }

  @override
  String get mfaRecoveryLink => 'Hilang pengesah anda?';

  @override
  String get mfaRecoveryTitle => 'Pulihkan akaun anda';

  @override
  String get mfaRecoveryIntro =>
      'Masukkan e-mel, kata laluan dan satu kod pemulihan yang belum digunakan untuk akaun ini. Ini akan mematikan pengesahan dua langkah supaya anda boleh menyediakannya semula.';

  @override
  String get mfaRecoveryCodeLabel => 'Kod pemulihan';

  @override
  String get mfaRecoveryCodeHint => 'XXXX-XXXX-XXXX-XXXX';

  @override
  String get mfaRecoverySubmit => 'Pulihkan akaun';

  @override
  String get mfaRecoveryInvalid =>
      'E-mel, kata laluan atau kod pemulihan tidak betul.';

  @override
  String get mfaRecoveryNoToken =>
      'Pelayan tidak mengembalikan sesi pemulihan. Cuba lagi.';

  @override
  String get mfaFieldsRequired =>
      'Isikan e-mel, kata laluan dan kod pemulihan.';

  @override
  String get onboardingWelcomeTitle => 'Selamat datang ke OSRA';

  @override
  String get onboardingWelcomeBody =>
      'Sediakan perlindungan untuk anak anda dalam tiga langkah ringkas. Ia mengambil masa kira-kira lima minit.';

  @override
  String get onboardingGetStarted => 'Mulakan';

  @override
  String get onboardingSignInTitle => 'Log masuk atau cipta akaun';

  @override
  String get onboardingSignInBody =>
      'Akaun ini mengawal perlindungan anak anda. Log masuk atau cipta akaun keluarga anda di bawah.';

  @override
  String get onboardingWrongPassword =>
      'E-mel atau kata laluan tidak betul. Semak dan cuba lagi.';

  @override
  String get onboardingInvalidMfaCode =>
      'Kod pengesahan tersebut tidak diterima. Semak kod dan cuba lagi.';

  @override
  String get onboardingNoNetwork =>
      'Tidak dapat menghubungi OSRA. Semak sambungan internet anda dan cuba lagi.';

  @override
  String get onboardingChildTitle => 'Tambah anak anda';

  @override
  String get onboardingChildIntro =>
      'Masukkan nama dan tarikh lahir anak anda. Pilih cara anda memberikan persetujuan ibu bapa — pelayan memerlukan persetujuan sebelum anak boleh ditambah.';

  @override
  String get onboardingChildNameRequired => 'Masukkan nama anak anda.';

  @override
  String get onboardingAddChildContinue => 'Tambah anak dan teruskan';

  @override
  String get onboardingChildPrivacy =>
      'Nama dan tarikh lahir anak anda disimpan pada pelayan OSRA. Nama digunakan untuk perlindungan dan laporan sahaja. Tarikh lahir digunakan hanya untuk menggunakan peraturan umur dan menamatkan perlindungan apabila anak anda menjadi dewasa.';

  @override
  String get onboardingExistingChildren =>
      'Akaun anda sudah mempunyai anak. Teruskan untuk menggandingkan peranti.';

  @override
  String get onboardingConsentRequired =>
      'Pelayan memerlukan persetujuan ibu bapa untuk anak ini. Semak butiran persetujuan dan cuba lagi.';

  @override
  String get onboardingOwnerOnly =>
      'Hanya pemilik keluarga boleh menambah anak. Log masuk menggunakan akaun pemilik atau minta pemilik menambah anak ini.';

  @override
  String get onboardingChildInvalid =>
      'Pelayan tidak dapat menambah anak ini. Semak nama dan tarikh lahir, kemudian cuba lagi.';

  @override
  String get onboardingChildFailed =>
      'Tidak dapat menambah anak anda. Semak sambungan anda dan cuba lagi.';

  @override
  String get onboardingLeaveTitle => 'Kembali ke log masuk?';

  @override
  String get onboardingLeaveBody =>
      'Anda akan dilog keluar. Sebarang maklumat yang telah anda tambah kekal pada akaun anda.';

  @override
  String get onboardingLeaveStay => 'Kekal';

  @override
  String get onboardingLeaveConfirm => 'Log keluar';

  @override
  String get onboardingPairTitle => 'Gandingkan peranti mereka';

  @override
  String onboardingPairIntro(String childName) {
    return 'Buka OSRA Kids pada telefon $childName dan pilih Gandingkan dengan kod.';
  }

  @override
  String get onboardingPairSteps =>
      'Imbas kod QR ini, atau taip enam digit di bawah jika kamera tidak dapat mengimbasnya. Anda tidak perlu memberikan kata laluan anda kepada orang yang memegang telefon itu.';

  @override
  String get onboardingPairConfirm => 'Anak saya telah selesai menggandingkan';

  @override
  String get onboardingPairWaiting =>
      'Belum digandingkan lagi. Minta anak anda menyelesaikannya pada telefon mereka, kemudian ketik semula.';

  @override
  String get onboardingPairCheckFailed =>
      'Belum dapat menyemak gandingan. Semak sambungan anda dan ketik semula.';

  @override
  String get onboardingPairLater => 'Sediakan kemudian';

  @override
  String get onboardingPairLaterNote =>
      'Anda boleh menggandingkan daripada papan pemuka apabila telefon sudah sedia. Perlindungan bermula selepas gandingan.';

  @override
  String pairingCodeSemantics(String code) {
    return 'Kod gandingan $code';
  }

  @override
  String get onboardingDoneStepTitle => 'Persediaan';

  @override
  String get onboardingDoneTitle => 'Semuanya sedia';

  @override
  String get onboardingDoneBody =>
      'Anak anda telah ditambah dan peranti mereka telah digandingkan. Buka papan pemuka untuk melihat status mereka.';

  @override
  String get onboardingDonePendingTitle => 'Satu langkah lagi';

  @override
  String get onboardingDonePendingBody =>
      'Anak anda telah ditambah, tetapi telefon mereka belum digandingkan lagi. Anda boleh menggandingkannya pada bila-bila masa daripada papan pemuka.';

  @override
  String get onboardingGoToDashboard => 'Pergi ke papan pemuka';

  @override
  String p06ProgressTitle(String childName) {
    return 'Lengkapkan persediaan peranti $childName';
  }

  @override
  String p06ProgressCount(String confirmed, String total) {
    return '$confirmed daripada $total disahkan';
  }

  @override
  String get p06ConfirmedOnPhone => 'Disahkan';

  @override
  String get p06WaitingForPhone => 'Menunggu';

  @override
  String get p06ShowMeHow => 'Tunjukkan caranya';

  @override
  String p06GuideTitle(String childName) {
    return 'Lengkapkan langkah ini pada peranti $childName';
  }

  @override
  String p06GuideBody(String childName) {
    return 'Buka OSRA Kids pada peranti $childName dan benarkan setiap item di sana. Skrin ini dikemas kini secara automatik apabila setiap item disahkan.';
  }

  @override
  String get p06BatteryWarning =>
      'Telefon ini mungkin menghentikan OSRA Kids untuk menjimatkan bateri. Benarkan OSRA Kids berjalan di latar belakang.';

  @override
  String p06AdminWarning(String childName) {
    return 'Akaun $childName pada komputer ini ialah pentadbir, jadi ia boleh mematikan OSRA. Gunakan akaun standard untuk perlindungan penuh.';
  }

  @override
  String get p06NotYetIphone => 'Belum tersedia pada iPhone';

  @override
  String get onboardingFinishSetupTitle => 'Lengkapkan persediaan';

  @override
  String onboardingFinishSetupBody(String childName) {
    return 'Gandingkan telefon $childName untuk memulakan perlindungan.';
  }

  @override
  String get onboardingPairNow => 'Gandingkan sekarang';

  @override
  String get consentRecordSummary => 'Kaedah, tarikh dan penarikan balik';

  @override
  String consentStatusSubtitle(String childName) {
    return 'Perkara yang direkodkan pelayan untuk $childName.';
  }

  @override
  String get consentStateActive => 'Aktif';

  @override
  String get consentStateExpiring => 'Akan tamat tempoh';

  @override
  String get consentStateExpired => 'Tamat tempoh';

  @override
  String get consentStateRevoked => 'Ditarik balik';

  @override
  String get consentStateMismatch => 'Rantau salah';

  @override
  String get consentStateNone => 'Tiada rekod persetujuan';

  @override
  String get consentStateActiveDetail =>
      'Pemantauan dan pengumpulan data dibenarkan di bawah rekod ini.';

  @override
  String consentStateExpiringDetail(String date) {
    return 'Rekod ini tamat tempoh pada $date. Pengumpulan dan amaran akan berhenti selepas tarikh tersebut melainkan persetujuan diberikan semula.';
  }

  @override
  String consentStateExpiredDetail(String date) {
    return 'Rekod ini telah tamat tempoh pada $date. Pemantauan dan pengumpulan data dihentikan sehingga persetujuan diberikan semula.';
  }

  @override
  String consentStateRevokedDetail(String date) {
    return 'Persetujuan telah ditarik balik pada $date. Pemantauan dan pengumpulan data dihentikan sehingga persetujuan diberikan semula.';
  }

  @override
  String consentStateMismatchDetail(String record, String family) {
    return 'Bidang kuasa rekod ($record) tidak sepadan dengan rantau keluarga anda ($family), jadi ia tidak dapat membenarkan pemantauan.';
  }

  @override
  String get consentStateNoneDetail =>
      'Tiada persetujuan ibu bapa direkodkan untuk anak ini. Pemantauan dan pengumpulan data memerlukan rekod yang aktif.';

  @override
  String get consentJurisdictionLabel => 'Bidang kuasa';

  @override
  String get consentGrantedLabel => 'Diberikan';

  @override
  String get consentExpiryLabel => 'Tamat tempoh';

  @override
  String get consentNoExpiry => 'Tiada tarikh luput';

  @override
  String get consentThirdPartyLabel => 'Perkongsian pihak ketiga';

  @override
  String get consentSharingOn => 'Hidup';

  @override
  String get consentSharingOff => 'Mati';

  @override
  String get consentRevokedLabel => 'Ditarik balik';

  @override
  String get consentNotRevoked => 'Tidak ditarik balik';

  @override
  String get consentCurrentRecord => 'Rekod semasa';

  @override
  String get consentHistorySection => 'Rekod terdahulu';

  @override
  String consentHistoryGranted(String method, String date) {
    return '$method · diberikan $date';
  }

  @override
  String consentHistoryRevoked(String date) {
    return 'ditarik balik $date';
  }

  @override
  String consentHistoryExpired(String date) {
    return 'tamat tempoh $date';
  }

  @override
  String get consentHistoryActive => 'aktif';

  @override
  String get consentLoadFailed =>
      'Tidak dapat memuatkan rekod persetujuan. Semak sambungan anda dan cuba lagi.';

  @override
  String get consentGrantTitle => 'Berikan persetujuan semula';

  @override
  String get consentGrantAction => 'Berikan persetujuan';

  @override
  String get consentGrantNote =>
      'Pemantauan kekal dihentikan sehingga rekod persetujuan baharu wujud. Memberikan persetujuan semula menyambung pengumpulan data pada peranti anak ini.';

  @override
  String consentGrantRegion(String region) {
    return 'Direkodkan dengan rantau keluarga anda ($region). Rekod daripada rantau lain tidak dapat membenarkan pemantauan.';
  }

  @override
  String get consentGrantDone =>
      'Persetujuan direkodkan. Pemantauan disambung semula pada peranti anak ini.';

  @override
  String get consentGrantFailed =>
      'Persetujuan tidak direkodkan. Semak sambungan anda dan cuba lagi.';

  @override
  String get consentGrantForbidden =>
      'Hanya pemilik keluarga boleh memberikan persetujuan.';

  @override
  String get consentGrantBusy => 'Menyimpan…';

  @override
  String get consentRenewTitle => 'Perbaharui persetujuan';

  @override
  String get consentRenewNote =>
      'Persetujuan akan tamat tidak lama lagi. Memperbaharui sekarang memastikan pemantauan diteruskan tanpa gangguan.';

  @override
  String get consentRegrantNotice =>
      'Sahkan bahawa anda ialah ibu bapa atau penjaga anak ini.';

  @override
  String get consentWithdrawAction => 'Tarik balik persetujuan';

  @override
  String get consentWithdrawOnlyOwner =>
      'Hanya pemilik keluarga boleh menarik balik persetujuan.';

  @override
  String get consentWithdrawUnavailable =>
      'Tiada rekod persetujuan aktif untuk ditarik balik.';

  @override
  String get consentWithdrawNote =>
      'Menarik balik persetujuan akan menghentikan pemantauan. Data yang telah dikumpulkan tidak akan dipadamkan.';

  @override
  String get consentRevokeTitle => 'Tarik balik persetujuan?';

  @override
  String consentRevokeWarning(String childName) {
    return 'Tindakan ini menghentikan pemantauan untuk $childName. Peranti kekal digandingkan, dan persetujuan boleh diberikan semula kemudian.';
  }

  @override
  String get consentRevokeStopsTitle => 'Perkara yang berhenti serta-merta';

  @override
  String get consentRevokeStopsCollection =>
      'Pengumpulan data baharu dihentikan: lokasi, aktiviti apl dan web, serta imbasan sembang.';

  @override
  String get consentRevokeStopsAlerts =>
      'Amaran keselamatan dihentikan, termasuk SOS, masa skrin dan amaran laman disekat.';

  @override
  String get consentRevokeStopsRules =>
      'Pemantauan dihentikan sementara pada setiap peranti. Peraturan yang disimpan kekal, tetapi tidak dikuatkuasakan sehingga persetujuan diberikan semula.';

  @override
  String get consentRevokeKeepsSafe =>
      'Membuka kunci dan menyambung semula peranti anak anda masih berfungsi semasa persetujuan ditarik balik.';

  @override
  String get consentRevokeDataTitle =>
      'Apa yang berlaku kepada data yang telah dikumpulkan';

  @override
  String get consentRevokeDataRetained =>
      'Tiada apa-apa yang dipadamkan atau diawanamakan sekarang. Laporan, amaran dan sejarah lokasi yang telah dikumpulkan kekal dalam akaun keluarga anda sehingga tempoh di bawah tamat.';

  @override
  String get consentRevokeDataRetention =>
      'Sejarah lokasi, dan sebarang lokasi yang dihantar bersama SOS, dipadamkan selepas 30 hari. Aktiviti apl dan laman web, carian serta petikan mesej dipadamkan selepas 90 hari. Amaran dan jumlah harian penggunaan apl dipadamkan selepas 12 bulan. Jika anda memadamkan profil anak anda atau akaun keluarga anda, data ini dipadamkan lebih awal.';

  @override
  String get consentRevokeDataErase =>
      'Memadamkan profil anak anda ialah tindakan berasingan yang mengalih keluar datanya daripada akaun keluarga anda serta-merta. Sandaran tersulit luput selepas 14 hari. Pemadaman ini bukan sebahagian daripada penarikan balik persetujuan.';

  @override
  String consentRevokeTypePrompt(String childName) {
    return 'Taip $childName untuk mengesahkan';
  }

  @override
  String get consentRevokeTypeHint => 'Nama mestilah sepadan.';

  @override
  String consentRevokeMismatch(String childName) {
    return 'Ini tidak sepadan dengan $childName.';
  }

  @override
  String get consentRevokeSubmit => 'Tarik balik persetujuan sekarang';

  @override
  String get consentRevokeCancel => 'Kekalkan persetujuan';

  @override
  String get consentRevokeBusy => 'Menarik balik…';

  @override
  String get consentRevokeFailed =>
      'Tidak dapat menarik balik persetujuan. Tiada apa-apa yang berubah. Semak sambungan anda dan cuba lagi.';

  @override
  String get consentRevokeForbidden =>
      'Hanya pemilik keluarga boleh menarik balik persetujuan. Tiada apa-apa yang berubah.';

  @override
  String get consentRevokeDone =>
      'Persetujuan ditarik balik. Pemantauan dihentikan sementara.';

  @override
  String get consentRevokeNoActive =>
      'Tiada rekod persetujuan aktif. Tiada apa-apa yang berubah.';

  @override
  String consentRevokeDevices(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          'Isyarat henti sementara dimasukkan ke baris gilir untuk $count peranti.',
      one: 'Isyarat henti sementara dimasukkan ke baris gilir untuk 1 peranti.',
      zero: 'Tiada peranti disambungkan.',
    );
    return '$_temp0';
  }

  @override
  String get consentChildNameMissing =>
      'Tidak dapat memuatkan nama anak anda. Kembali dan cuba lagi.';

  @override
  String get refresh => 'Muat semula';

  @override
  String get searchSafetyTitle => 'Keselamatan carian';

  @override
  String get searchSafetyLoadFailed =>
      'Tidak dapat memuatkan aktiviti carian. Semak sambungan anda dan cuba lagi.';

  @override
  String get searchSafetyEmptyTitle => 'Tiada carian dibenderakan dikesan';

  @override
  String get searchSafetyEmptyBody =>
      'Penguatkuasaan SafeSearch dan pemeriksaan kandungan aktif merentas semua pelayar dan apl yang disokong.';

  @override
  String get searchSafetyVaultNotice =>
      'OSRA menyimpan carian dalam bentuk tersulit dan menyemaknya untuk mengesan tanda bahaya.';

  @override
  String searchSafetyFlaggedCount(int count) {
    return 'Carian dibenderakan ($count)';
  }

  @override
  String get searchSafetyEngineFallback => 'Carian';

  @override
  String get searchSafetyEmptyQuery => '(Pertanyaan kosong)';

  @override
  String get searchSafetyViewVault => 'Lihat butiran';

  @override
  String searchSafetyVaultTitle(String query) {
    return 'Carian: \"$query\"';
  }

  @override
  String get digestPrefsTitle => 'Keutamaan ringkasan';

  @override
  String get digestPrefsLoadFailed =>
      'Tidak dapat memuatkan tetapan ringkasan. Semak sambungan anda dan cuba lagi.';

  @override
  String get digestPrefsDailyTitle => 'Ringkasan e-mel harian';

  @override
  String get digestPrefsDailyBody => 'Ringkasan pendek setiap petang';

  @override
  String get digestPrefsWeeklyTitle => 'Ringkasan e-mel mingguan';

  @override
  String get digestPrefsWeeklyBody =>
      'Ringkasan lebih terperinci sekali seminggu';

  @override
  String get digestPrefsPushTitle => 'Pemberitahuan tolak';

  @override
  String get digestPrefsPushBody => 'Amaran kritikal sebagai mesej tolak';

  @override
  String get digestPrefsEmailsLabel => 'E-mel ringkasan';

  @override
  String get digestPrefsEmailsHelper => 'Untuk ringkasan aktiviti';

  @override
  String get digestPrefsAddEmail => 'Tambah e-mel';

  @override
  String get digestPrefsConfirmationSent =>
      'Pengesahan dihantar — alamat ini tidak akan menerima ringkasan sehingga disahkan';

  @override
  String get digestPrefsNotSent =>
      'Tidak dihantar. Simpan semula untuk mencuba lagi.';

  @override
  String get digestPrefsConfirmationLimited =>
      'Belum dihantar: terlalu banyak pengesahan sedang menunggu. Cuba lagi esok.';

  @override
  String get digestPrefsTimezoneTitle =>
      'Zon masa ringkasan (jam penghantaran tempatan)';

  @override
  String get digestPrefsTimezoneLabel => 'Zon masa';

  @override
  String get digestPrefsTimezoneLoading => 'Memuatkan…';

  @override
  String get digestPrefsSendHour =>
      'Ringkasan dihantar pada jam yang ditunjukkan di bawah, mengikut zon masa tempatan anda.';

  @override
  String get digestPrefsSavingSuffix => 'menyimpan…';

  @override
  String get digestPrefsSaving => 'Menyimpan…';

  @override
  String get digestPrefsSave => 'Simpan keutamaan';

  @override
  String get digestPrefsRendering => 'Menjana paparan…';

  @override
  String get digestPrefsSendNow => 'Hantar ringkasan ujian sekarang';

  @override
  String get digestPrefsSaved => 'Keutamaan ringkasan disimpan';

  @override
  String get digestPrefsSaveFailed =>
      'Tidak dapat menyimpan tetapan ringkasan. Semak sambungan anda dan cuba lagi.';

  @override
  String digestPrefsTimezoneSet(String zone) {
    return 'Zon masa ringkasan ditetapkan kepada $zone';
  }

  @override
  String get digestPrefsTimezoneFailed =>
      'Tidak dapat mengemas kini zon masa. Semak sambungan anda dan cuba lagi.';

  @override
  String get digestPrefsTestTitle => 'Ringkasan ujian';

  @override
  String get digestPrefsClose => 'Tutup';

  @override
  String get digestPrefsSendFailed =>
      'Tidak dapat menghantar ringkasan ujian. Semak sambungan anda dan cuba lagi.';

  @override
  String get digestPrefsNoDigests => 'Tiada ringkasan dijana';

  @override
  String get digestPrefsChildFallback => 'Anak';

  @override
  String get mfaResetTitle => 'Tetapkan semula pengesahan dua langkah';

  @override
  String get mfaResetIntro =>
      'Gunakan ini hanya jika anda kehilangan apl pengesah dan setiap kod pemulihan. Anda memerlukan kata laluan akaun anda dan akses kepada e-mel akaun ini, serta salah satu daripada berikut: kod yang dipaparkan pada telefon anak anda, atau pemilik lain atau ibu bapa bersama yang meluluskan daripada apl mereka. Kemudian terdapat tempoh menunggu selama 72 jam sebelum pengesahan dua langkah ditetapkan semula.';

  @override
  String get mfaResetSubmit => 'Minta penetapan semula';

  @override
  String get mfaResetFieldsRequired => 'Isi e-mel dan kata laluan anda.';

  @override
  String get mfaResetInvalidCredentials =>
      'E-mel atau kata laluan tidak betul.';

  @override
  String get mfaResetMfaNotEnabled =>
      'Pengesahan dua langkah dimatikan untuk akaun ini, jadi tiada apa yang perlu ditetapkan semula. Log masuk dengan kata laluan anda.';

  @override
  String get mfaResetNoWitness =>
      'Akaun ini tiada saksi keluarga: tiada peranti anak yang digandingkan dan tiada pemilik lain atau ibu bapa bersama. Tanpanya, pengesahan dua langkah tidak dapat ditetapkan semula. Jika telefon anak tidak lagi digandingkan, anda boleh mencipta akaun baharu dengan alamat e-mel lain.';

  @override
  String get mfaResetAlreadyPending =>
      'Penetapan semula untuk akaun ini sudah berada dalam tempoh menunggu 72 jam dan tidak boleh digantikan. Selesaikan permintaan itu, atau batalkannya melalui pautan dalam e-melnya.';

  @override
  String get mfaResetLimitReached =>
      'Anda boleh meminta paling banyak tiga penetapan semula dalam tempoh 30 hari. Akaun ini telah menggunakan kesemuanya buat masa ini.';

  @override
  String get mfaResetLinkExpired =>
      'Pautan itu telah tamat tempoh atau sudah digunakan.';

  @override
  String get mfaResetEntry =>
      'Tiada kod pemulihan lagi? Minta penetapan semula';

  @override
  String get mfaResetSettingsEntry =>
      'Hilang apl pengesah dan kod pemulihan anda?';

  @override
  String get mfaResetSetupNote =>
      'Jika anda kehilangan cara log masuk dan semua kod ini, anda hanya boleh masuk semula dengan bantuan keluarga: kod pada telefon anak yang digandingkan, atau kelulusan pemilik lain atau ibu bapa bersama.';

  @override
  String get mfaResetWaitingTitle => 'Penetapan semula sedang berjalan';

  @override
  String get mfaResetStageMailboxTitle => 'Semak e-mel anda';

  @override
  String get mfaResetStageMailboxBody =>
      'Buka pautan penetapan semula yang dihantar ke e-mel akaun ini dalam masa 30 minit. Membuka pautan itu akan memaparkan kod 8 digit pada telefon anak anda. Jika ibu bapa lain akan meluluskannya, mereka mesti melakukannya daripada apl mereka.';

  @override
  String mfaResetMailboxExpires(String time) {
    return 'Pautan sah sehingga $time.';
  }

  @override
  String mfaResetMailboxLinkGrace(String time) {
    return 'Pautan tamat tempoh pada $time. Jika anda membukanya sebelum itu, masukkan kod sekarang: kod berfungsi selama 10 minit selepas pautan dibuka.';
  }

  @override
  String get mfaResetCancelHint =>
      'Untuk menghentikan permintaan ini, buka pautan batal dalam mana-mana e-mel mengenainya. Log masuk dengan apl pengesah anda juga akan membatalkannya.';

  @override
  String get mfaResetStageWitnessTitle =>
      'Masukkan kod daripada telefon anak anda';

  @override
  String get mfaResetStageWitnessBody =>
      'Kod ini mengandungi 8 digit dan sah selama 10 minit.';

  @override
  String mfaResetCodeExpires(String time) {
    return 'Kod sah sehingga $time.';
  }

  @override
  String mfaResetAwaitingCoParent(String time) {
    return 'Menunggu ibu bapa lain dalam keluarga anda meluluskan, sebelum $time.';
  }

  @override
  String get mfaResetHaveCode => 'Saya ada kodnya';

  @override
  String get mfaResetEnterCode => 'Masukkan kod';

  @override
  String get mfaResetStageWindowTitle => 'Tempoh menunggu 72 jam telah bermula';

  @override
  String get mfaResetStageWindowBody =>
      'Pengesahan dua langkah akan ditetapkan semula apabila tempoh menunggu tamat, melainkan permintaan dibatalkan sebelum itu.';

  @override
  String mfaResetWindowEndsAt(String time) {
    return 'Tempoh menunggu tamat pada $time.';
  }

  @override
  String get mfaResetWindowDue =>
      'Tempoh menunggu telah tamat. Anda boleh menyelesaikan penetapan semula sekarang.';

  @override
  String get mfaResetDeadlinePassed =>
      'Pautan atau kod ini telah tamat tempoh. Permintaan baharu akan menggantikan permintaan ini.';

  @override
  String get mfaResetFinish => 'Selesaikan penetapan semula';

  @override
  String get mfaResetCancelKeep => 'Teruskan menunggu';

  @override
  String get mfaResetRequestNotFound => 'Permintaan itu tidak lagi wujud.';

  @override
  String get mfaResetRequestNotOpen =>
      'Permintaan ini tidak lagi dibuka. Mulakan semula dari awal.';

  @override
  String get mfaResetRequestExpired =>
      'Permintaan ini telah tamat tempoh. Mulakan semula dari awal.';

  @override
  String get mfaResetRequestCompleted => 'Permintaan ini telah pun selesai.';

  @override
  String get mfaResetRequestCancelled => 'Permintaan ini telah dibatalkan.';

  @override
  String get mfaResetWitnessRequired =>
      'Langkah saksi belum diselesaikan lagi.';

  @override
  String get mfaResetWindowOpen =>
      'Tempoh menunggu belum tamat lagi. Tiada apa-apa yang berubah.';

  @override
  String get mfaResetWitnessDispatchFailed =>
      'Kod tidak dapat dihantar ke telefon anak anda. Minta penetapan semula sekali lagi sebentar lagi.';

  @override
  String get mfaResetUnavailable =>
      'Perkhidmatan penetapan semula tidak tersedia buat masa ini. Cuba lagi sebentar lagi.';

  @override
  String get mfaResetFinishTitle => 'Selesaikan penetapan semula';

  @override
  String get mfaResetFinishBody =>
      'Masukkan e-mel dan kata laluan akaun ini. Pengesahan dua langkah akan dikosongkan dan anda akan menyediakan apl pengesah baharu.';

  @override
  String get mfaResetFinishSubmit => 'Tetapkan semula pengesahan dua langkah';

  @override
  String get mfaResetWitnessTitle => 'Masukkan kod penetapan semula';

  @override
  String get mfaResetWitnessIntro =>
      'Taip kod 8 digit yang dipaparkan pada telefon anak anda. Kod sah selama 10 minit, dan lima kod salah akan menamatkan permintaan ini.';

  @override
  String get mfaResetWitnessLabel => 'Kod 8 digit';

  @override
  String get mfaResetWitnessSubmit => 'Semak kod';

  @override
  String get mfaResetWitnessEnterCode => 'Masukkan kod 8 digit.';

  @override
  String get mfaResetWitnessInvalid =>
      'Kod itu tidak diterima atau telah tamat tempoh. Semak kod pada telefon anak anda dan cuba lagi.';

  @override
  String mfaResetWitnessAttemptsLeft(int count) {
    return 'Kod itu tidak diterima. Percubaan berbaki: $count.';
  }

  @override
  String get mfaResetWitnessTooMany =>
      'Terlalu banyak kod salah. Permintaan ini telah tamat; mulakan semula dari awal.';

  @override
  String get mfaResetApproveTitle => 'Luluskan permintaan penetapan semula';

  @override
  String get mfaResetApproveIntro =>
      'Ibu bapa lain dalam keluarga anda meminta untuk menetapkan semula pengesahan dua langkah mereka selepas kehilangan apl pengesah dan kod pemulihan. Kelulusan akan memulakan tempoh menunggu 72 jam. Log masuk oleh ibu bapa tersebut semasa tempoh menunggu akan membatalkan permintaan.';

  @override
  String get mfaResetApproveAction => 'Luluskan';

  @override
  String get mfaResetDeclineAction => 'Tolak';

  @override
  String get mfaResetDeclineTitle => 'Tolak permintaan ini?';

  @override
  String get mfaResetDeclineBody =>
      'Penetapan semula tidak akan berlaku dan pengesahan dua langkah kekal seperti sedia ada.';

  @override
  String get mfaResetDeclineConfirm => 'Tolak permintaan';

  @override
  String get mfaResetApproved =>
      'Diluluskan. Tempoh menunggu 72 jam telah bermula.';

  @override
  String get mfaResetDeclined => 'Ditolak. Permintaan telah dibatalkan.';

  @override
  String get mfaResetApproveRole =>
      'Hanya pemilik atau ibu bapa bersama boleh meluluskan atau menolak permintaan penetapan semula.';

  @override
  String get mfaResetApproveForbidden =>
      'Anda tidak boleh meluluskan atau menolak permintaan ini.';

  @override
  String get mfaResetApproveNeedsId =>
      'Buka skrin ini daripada pemberitahuan tentang permintaan tersebut.';

  @override
  String mfaResetApproveIntroNamed(String name, String role) {
    return '$name ($role) meminta untuk menetapkan semula pengesahan dua langkah mereka selepas kehilangan apl pengesah dan kod pemulihan. Kelulusan akan memulakan tempoh menunggu 72 jam. Log masuk oleh $name semasa tempoh menunggu akan membatalkan permintaan.';
  }

  @override
  String get mfaResetApproveAlready =>
      'Permintaan ini sudah mempunyai saksinya. Tempoh menunggu 72 jam sedang berjalan; anda masih boleh menolaknya untuk membatalkan.';

  @override
  String get mfaResetRoleOwner => 'pemilik';

  @override
  String get mfaResetRoleCoParent => 'ibu bapa bersama';

  @override
  String get mfaResetRoleGuardian => 'penjaga';

  @override
  String get mfaResetRoleFamilyMember => 'ahli keluarga';

  @override
  String get mfaResetPendingSectionTitle =>
      'Permintaan penetapan semula menunggu anda';

  @override
  String mfaResetPendingBanner(String name, String role) {
    return '$name ($role) meminta untuk menetapkan semula pengesahan dua langkah mereka.';
  }

  @override
  String get mfaResetPendingReview => 'Semak';

  @override
  String mfaResetPendingMore(int count) {
    return 'dan $count lagi';
  }

  @override
  String mfaResetPendingAlreadyWaiting(String role) {
    return '$role — saksi disahkan, tempoh menunggu 72 jam sedang berjalan';
  }

  @override
  String get mfaResetResumeTitle => 'Teruskan penetapan semula anda';

  @override
  String get mfaResetResumeBody =>
      'Permintaan penetapan semula daripada telefon ini masih direkodkan. Masukkan kata laluan akaun anda untuk melihat statusnya. Kata laluan hanya digunakan untuk semakan ini dan tidak disimpan.';

  @override
  String get mfaResetResumePasswordRequired =>
      'Masukkan kata laluan anda untuk meneruskan.';

  @override
  String get mfaResetResumeSubmit => 'Teruskan';

  @override
  String get mfaResetResumeNone =>
      'Tiada permintaan penetapan semula yang disimpan pada telefon ini.';

  @override
  String get mfaResetStartNewRequest => 'Mulakan permintaan baharu';

  @override
  String get mfaResetTerminalTitle =>
      'Permintaan penetapan semula ini telah tamat';

  @override
  String get mfaResetTerminalSigninCancelled =>
      'Log masuk yang berjaya akan membatalkan permintaan penetapan semula, jadi tiada apa-apa yang berubah. Jika anda masih perlu menetapkan semula pengesahan dua langkah, mulakan permintaan baharu.';

  @override
  String get mfaResetTerminalCancelled =>
      'Permintaan ini telah dibatalkan, jadi tiada apa-apa yang berubah. Jika anda masih perlu menetapkan semula pengesahan dua langkah, mulakan permintaan baharu.';

  @override
  String get mfaResetTerminalExpired =>
      'Permintaan ini tamat tempoh sebelum selesai, jadi tiada apa-apa yang berubah. Mulakan permintaan baharu apabila anda bersedia.';

  @override
  String get mfaResetTerminalTooManyAttempts =>
      'Lima kod salah menamatkan permintaan ini, jadi tiada apa-apa yang berubah. Pastikan anak yang telefonnya memaparkan kod berada bersama anda, kemudian mulakan permintaan baharu.';

  @override
  String get mfaResetTerminalCompleted =>
      'Penetapan semula ini telah selesai. Log masuk dengan apl pengesah baharu anda; jika anda belum menyediakannya lagi, lakukan itu dahulu.';

  @override
  String get mfaResetTerminalNotFound =>
      'Permintaan ini tidak lagi wujud, jadi tiada apa-apa yang berubah. Mulakan semula dari awal.';

  @override
  String get mfaResetTerminalUnknown =>
      'Permintaan ini tidak dapat diteruskan, dan tiada apa-apa yang berubah. Mulakan permintaan baharu.';

  @override
  String get mfaResetStageWitnessTitleResumed => 'Menunggu langkah saksi';

  @override
  String get mfaResetStageWitnessBodyResumed =>
      'Jika kod 8 digit dipaparkan pada telefon anak anda, masukkannya di bawah. Jika pemilik lain atau ibu bapa bersama meluluskannya, mereka mesti melakukannya daripada apl mereka; permintaan ini akan diteruskan sebaik sahaja ia berlaku.';

  @override
  String get digestPrefsSendHourLabel => 'Jam penghantaran';

  @override
  String get alertTitleSos => 'SOS ditekan';

  @override
  String get alertTitleBlockedSite => 'Laman disekat';

  @override
  String get alertTitleSuggestiveSite =>
      'Melawati laman web yang mungkin tidak sesuai dengan usianya';

  @override
  String alertBodySuggestiveSite(String childName, String site) {
    return '$childName membuka $site.';
  }

  @override
  String get alertActionBlockSite => 'Sekat laman ini';

  @override
  String alertActionBlockSiteDone(String childName) {
    return 'Disekat untuk $childName';
  }

  @override
  String get alertActionBlockSiteFailed =>
      'Tidak dapat menyekat laman ini. Cuba lagi.';

  @override
  String get blockedSiteNamesNotCollected =>
      'Nama laman belum dikumpulkan lagi, jadi hanya sekatan ditunjukkan.';

  @override
  String get blockedSiteNameDeleted => 'Nama laman dipadamkan selepas 90 hari.';

  @override
  String get blockedSiteNameWithheld =>
      'Pemilik keluarga anda boleh memberi anda akses kepada nama laman.';

  @override
  String alertBodySuggestiveSiteNoName(String childName) {
    return '$childName membuka laman yang mungkin tidak sesuai dengan usianya.';
  }

  @override
  String get alertTitleDailyLimit => 'Had harian dicapai';

  @override
  String get alertTitleAppBlocked => 'Apl disekat';

  @override
  String get alertTitleTimeRequest => 'Permintaan masa tambahan';

  @override
  String get alertTitleGeofence => 'Amaran tempat';

  @override
  String get alertTitleAiConcern => 'Kandungan membimbangkan';

  @override
  String get alertTitleCyberbullying => 'Kemungkinan buli siber';

  @override
  String get alertTitleSelfHarm => 'Kemungkinan risiko mencederakan diri';

  @override
  String get alertTitleGrooming => 'Kemungkinan pengantunan';

  @override
  String get alertTitleTamper => 'Perlindungan diganggu';

  @override
  String get alertTitleBlockBypass => 'Satu apl memintas sekatan';

  @override
  String get alertCallBypassNote =>
      'Apl panggilan telah disekat, tetapi panggilannya terus berjalan di bawah skrin sekatan. OSRA tidak boleh menamatkan panggilan apl lain, jadi skrin kekal disekat sehingga panggilan tamat.';

  @override
  String get alertTitleDataCleared => 'Data OSRA Kids dikosongkan pada telefon';

  @override
  String get alertTitleAppUninstalled => 'OSRA Kids telah dinyahpasang';

  @override
  String get alertTitleLockScreenMissing => 'Skrin kunci tidak dipaparkan';

  @override
  String get alertTitleProtectionRemovedForUninstall =>
      'Perlindungan OSRA dimatikan';

  @override
  String get alertTitleVpnDetected => 'VPN dikesan';

  @override
  String get alertTitleInstallRequest => 'Apl baharu dipasang';

  @override
  String get alertTitleAppFirstUsed => 'Apl baharu digunakan buat kali pertama';

  @override
  String get alertTitleUnknownContact => 'Kenalan tidak dikenali';

  @override
  String get alertTitleGeneric => 'Amaran';

  @override
  String get alertPushTitleGeneric => 'Amaran OSRA';

  @override
  String get alertPushBodyGeneric =>
      'Buka OSRA untuk melihat butiran.\nMelindungi keluarga anda setiap masa.';

  @override
  String alertSosWhereMinutes(int n, String coords) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: 'Lokasi terakhir: $coords, $n min lalu',
      one: 'Lokasi terakhir: $coords, 1 min lalu',
    );
    return '$_temp0';
  }

  @override
  String alertSosWhereHours(int n, String coords) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: 'Lokasi terakhir: $coords, lebih $n jam lalu',
      one: 'Lokasi terakhir: $coords, lebih 1 jam lalu',
    );
    return '$_temp0';
  }

  @override
  String alertSosBannerToday(String time) {
    return 'Pada $time.';
  }

  @override
  String alertSosBannerTodayLate(String time) {
    return 'Pada $time. Tiba lewat.';
  }

  @override
  String alertSosBannerYesterday(String time) {
    return 'Semalam pada $time.';
  }

  @override
  String alertSosBannerYesterdayLate(String time) {
    return 'Semalam pada $time. Tiba lewat.';
  }

  @override
  String alertSosBannerDate(String date, String time) {
    return '$date jam $time.';
  }

  @override
  String alertSosBannerDateLate(String date, String time) {
    return '$date jam $time. Tiba lewat.';
  }

  @override
  String alertSosReceivedToday(String time) {
    return 'Diterima pada $time.';
  }

  @override
  String alertSosReceivedYesterday(String time) {
    return 'Diterima semalam pada $time.';
  }

  @override
  String alertSosReceivedDate(String date, String time) {
    return 'Diterima $date jam $time.';
  }

  @override
  String alertSosReceivedWhen(String when) {
    return 'SOS diterima $when.';
  }

  @override
  String get alertSosLocationNoTime =>
      'Masa kedudukan ini tidak diketahui. Ketik untuk melihat pada peta.';

  @override
  String alertSosWhereNoTime(String coords) {
    return 'Lokasi terakhir: $coords. Masa kedudukan ini tidak diketahui.';
  }

  @override
  String alertSosPressedWhen(String when) {
    return 'SOS ditekan $when.';
  }

  @override
  String alertSosPressedLate(String when) {
    return 'SOS ditekan $when. Amaran tiba lewat.';
  }

  @override
  String alertSosLocationMinutes(int n) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: 'Lokasi dari $n min lalu. Ketik untuk melihat pada peta.',
      one: 'Lokasi dari 1 min lalu. Ketik untuk melihat pada peta.',
    );
    return '$_temp0';
  }

  @override
  String alertSosLocationHours(int n) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: 'Lokasi dari lebih $n jam lalu. Ketik untuk melihat pada peta.',
      one: 'Lokasi dari lebih 1 jam lalu. Ketik untuk melihat pada peta.',
    );
    return '$_temp0';
  }

  @override
  String alertLocationAccuracy(int m) {
    return 'ketepatan kira-kira $m m';
  }

  @override
  String get alertCopyCoordinates => 'Salin koordinat';

  @override
  String get alertCoordinatesCopied => 'Koordinat disalin';

  @override
  String get alertOpenInMaps => 'Buka dalam Peta';

  @override
  String get alertShowOnMap => 'Tunjukkan pada peta';

  @override
  String get riskSelfHarm => 'Mencederakan diri';

  @override
  String get riskSubstanceUse => 'Penggunaan bahan terlarang';

  @override
  String get riskSubstanceAbuse => 'Penyalahgunaan bahan';

  @override
  String get riskAdultContent => 'Kandungan dewasa';

  @override
  String get riskSexualContent => 'Kandungan seksual';

  @override
  String get riskCyberbullying => 'Buli siber';

  @override
  String get riskGrooming => 'Pengantunan';

  @override
  String get riskViolence => 'Keganasan';

  @override
  String get riskHateSpeech => 'Ucapan kebencian';

  @override
  String get riskAiConcern => 'Kandungan membimbangkan';

  @override
  String get riskLateNight => 'Lewat malam';

  @override
  String get phoneSetupOtherSpaceClone =>
      'Telefon ini mempunyai ruang selamat lain yang mungkin menjalankan apl diklon (lebih daripada satu salinan apl yang sama). OSRA mungkin tidak dapat memantaunya sehingga ia dimatikan dalam Tetapan telefon.';

  @override
  String get phoneSetupOtherSpaceWork => 'Telefon ini mempunyai profil kerja.';

  @override
  String get phoneSetupOtherSpaceOther =>
      'Telefon ini mempunyai ruang lain. OSRA mungkin tidak dapat mencapai apl di dalamnya.';

  @override
  String get phoneSetupTitle => 'Persediaan telefon';

  @override
  String get computerSetupTitle => 'Persediaan komputer';

  @override
  String get phoneSetupNeverReported =>
      'Telefon ini belum melaporkan keupayaannya lagi.';

  @override
  String phoneSetupReported(Object age) {
    return 'Dilaporkan $age';
  }

  @override
  String phoneSetupStale(Object age) {
    return 'Terakhir dilaporkan $age — telefon mungkin belum sempat mengemas kini.';
  }

  @override
  String get phoneSetupFixList => 'Perkara untuk dibaiki pada telefon';

  @override
  String get phoneSetupNothingMissing =>
      'Semua kebenaran yang diperlukan telefon ini sudah lengkap.';

  @override
  String phoneSetupOtherSpaces(Object count) {
    return 'Ruang lain pada telefon ini: $count';
  }

  @override
  String get phoneSetupFeatureLockScreen => 'Skrin kunci';

  @override
  String get phoneSetupFeaturePauseScreen => 'Skrin henti sementara';

  @override
  String get phoneSetupFeatureAppBlocking => 'Penyekatan apl';

  @override
  String get phoneSetupFeatureScreenTime => 'Masa skrin';

  @override
  String get phoneSetupFeatureWebFilter => 'Penapis web';

  @override
  String get phoneSetupFeaturePauseInternet => 'Henti sementara internet';

  @override
  String get phoneSetupFeatureLocation => 'Lokasi';

  @override
  String get phoneSetupFeatureUninstallGuard => 'Perlindungan nyahpasang';

  @override
  String get phoneSetupFeatureNotificationScan => 'Imbasan pemberitahuan';

  @override
  String get phoneSetupFeatureCallSmsLog => 'Panggilan dan mesej teks';

  @override
  String get phoneSetupFeatureChildAccountAdmin => 'Akaun standard';

  @override
  String get phoneSetupStateReady => 'Sedia';

  @override
  String get phoneSetupStateDegraded => 'Terhad';

  @override
  String get phoneSetupStateUnavailable => 'Tidak tersedia';

  @override
  String get phoneSetupStateNotSupported => 'Tiada dalam versi ini';

  @override
  String get grantAccessibility => 'Perkhidmatan kebolehcapaian';

  @override
  String get grantUsageAccess => 'Akses penggunaan';

  @override
  String get grantOverlay => 'Papar di atas apl lain';

  @override
  String get grantDeviceAdmin => 'Pentadbir peranti';

  @override
  String get grantWebFilter => 'Penapis web';

  @override
  String get grantLocation => 'Lokasi (benarkan sepanjang masa)';

  @override
  String get grantPrivateDns => 'DNS peribadi';

  @override
  String get grantBattery => 'Bateri: tidak terhad';

  @override
  String get grantUsbDebugging => 'Nyahpepijat USB dimatikan';

  @override
  String get grantInstallUpdates => 'Benarkan OSRA Kids memasang kemas kininya';

  @override
  String get phoneSetupUpdateStale =>
      'Telefon ini tidak dapat menyemak kemas kini OSRA Kids terkini.';

  @override
  String get updateWindowsFirstTitle => 'Kemas kini Windows dahulu';

  @override
  String get updateWindowsFirstBody =>
      'OSRA Kids tidak dapat dikemas kini pada komputer ini sehingga semua kemas kini Windows dipasang.';

  @override
  String get phoneSetupRulesNotActive =>
      'Peraturan terbaharu anda belum aktif pada iPhone ini. Buka OSRA Kids pada iPhone itu semasa ia dalam talian, dan apl akan mencuba lagi.';

  @override
  String get phoneSetupChildAccountTitle => 'Akaun anak anda';

  @override
  String get phoneSetupChildAccountChoose =>
      'Pilih akaun Windows yang digunakan oleh anak anda pada komputer ini.';

  @override
  String get phoneSetupChildAccountNoAnswer =>
      'OSRA Kids tidak dapat menyemak akaun anak anda pada komputer ini. Mulakan semula komputer.';

  @override
  String get grantNotificationListener => 'Akses pemberitahuan';

  @override
  String get grantNotifications => 'Pemberitahuan OSRA Kids';

  @override
  String phoneSetupOffSince(String time) {
    return 'Dimatikan sejak $time';
  }

  @override
  String get grantFullScreenIntent => 'Amaran skrin penuh';

  @override
  String get grantMiuiPopup => 'Tetingkap timbul di latar belakang';

  @override
  String get grantFamilyControls => 'Masa Skrin (Kawalan Keluarga)';

  @override
  String get grantBackgroundRefresh => 'Muat semula apl latar belakang';

  @override
  String get appGroupsTitle => 'Kumpulan apl pada iPhone ini';

  @override
  String get appsTabAndroidHeading => 'Apl Android';

  @override
  String get appsTabIphoneHeading => 'Apl iPhone';

  @override
  String get appGroupsEditorNote =>
      'Urus apl iPhone daripada tab Apl. Peraturan pada skrin ini hanya terpakai untuk apl Android.';

  @override
  String get appGroupsBlockOnlyAdds =>
      'Mematikan suis ini tidak mengangkat sekatan yang ditetapkan pada iPhone itu sendiri.';

  @override
  String appGroupsCounts(Object apps, Object categories, Object sites) {
    return 'Apl $apps · Kategori $categories · Laman web $sites';
  }

  @override
  String get appGroupsBlock => 'Sekat';

  @override
  String get appGroupsSaveFailed =>
      'Tidak dapat menyimpan perubahan. Cuba lagi.';

  @override
  String get setupMonitoringTitle => 'Apl manakah yang anda mahu OSRA pantau?';

  @override
  String get setupMonitoringAppBarTitle => 'Apl sosial';

  @override
  String get setupMonitoringIntro =>
      'OSRA menyemak mesej dalam apl ini untuk tanda-tanda buli, pengantunan atau mencederakan diri, dan memaklumkan anda jika menemui sesuatu. Tandakan apl yang anda mahu; anda boleh menukarnya pada bila-bila masa dalam peraturan.';

  @override
  String get setupMonitoringConsent =>
      'Petikan mesej yang dibenderakan disimpan selama 90 hari dan amaran selama 12 bulan. Tiada apa-apa dibaca daripada apl yang anda nyahtanda.';

  @override
  String get setupMonitoringContinue => 'Teruskan';

  @override
  String get appRuleHiddenOnIphone =>
      'Pada iPhone, apl ini disembunyikan dan bukannya memaparkan skrin OSRA Kids.';

  @override
  String get alertTitleRing => 'Deringan telefon';

  @override
  String alertBodyRingChildDismissed(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          'Amaran deringan ditolak pada telefon sebanyak $countString kali. Ia masih berdering.',
      one: 'Amaran deringan ditolak pada telefon. Ia berdering semula.',
    );
    return '$_temp0';
  }

  @override
  String get alertBodyRingPinStopped =>
      'Deringan dihentikan pada telefon menggunakan PIN ibu bapa.';

  @override
  String get alertBodyRingParentStopped =>
      'Ibu bapa menghentikan deringan daripada apl OSRA.';

  @override
  String get alertBodyRingTimedOut =>
      'Deringan tamat dengan sendiri selepas 5 minit.';

  @override
  String get alertBodyRingAfterRestart =>
      'Deringan tamat selepas telefon dimulakan semula.';

  @override
  String get commandRefusedRingUnsupportedOs =>
      'iPhone ini belum boleh berdering lagi. Ia memerlukan iOS 26 atau lebih baharu.';

  @override
  String commandRefusedRingAlarmPermission(String device) {
    return '$device tidak berdering: deringan dimatikan pada peranti itu. Minta anak anda membuka OSRA Kids di situ dan hidupkan deringan dalam Tetapan.';
  }

  @override
  String get webSiteNamesOnlyNote =>
      'Nama laman dan perkhidmatan dalam talian yang disambungkan oleh telefon ini, bukan halaman yang dibuka. Disimpan selama 90 hari.';

  @override
  String webSiteVisits(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Dilawati $count kali',
      one: 'Dilawati sekali',
    );
    return '$_temp0';
  }

  @override
  String webSiteSeenRange(String first, String last) {
    return '$first hingga $last';
  }

  @override
  String webSitesSummary(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count laman dilawati',
      one: '1 laman dilawati',
      zero: 'Tiada laman dilawati',
    );
    return '$_temp0';
  }

  @override
  String get showPassword => 'Tunjukkan kata laluan';

  @override
  String get hidePassword => 'Sembunyikan kata laluan';

  @override
  String get passwordMinHint => 'Sekurang-kurangnya 12 aksara.';

  @override
  String get familyNameHelper =>
      'Ibu bapa lain yang anda jemput akan melihat ini.';

  @override
  String get errorNoConnection =>
      'Tidak dapat menghubungi OSRA. Semak sambungan internet anda dan cuba lagi.';

  @override
  String get errorCheckServerAddress =>
      'Jika anda menetapkan alamat pelayan, semaknya juga.';

  @override
  String get errorServerUnavailable =>
      'OSRA tidak bertindak balas buat masa ini. Cuba lagi dalam beberapa minit.';

  @override
  String get errorSomethingWentWrong => 'Sesuatu telah berlaku. Cuba lagi.';

  @override
  String get authSignInFailed => 'Sesuatu telah berlaku. Cuba lagi.';

  @override
  String get authMfaReenrollRequired =>
      'Pengesahan dua langkah anda telah ditetapkan semula, tetapi apl pengesah baharu belum disediakan. Ketik \"Hilang pengesah anda?\" dan minta penetapan semula sekali lagi.';

  @override
  String get familyInviteFailed =>
      'Tidak dapat menghantar jemputan. Semak e-mel dan cuba lagi.';

  @override
  String get digestPrefsTimezonePickerTitle => 'Pilih zon masa';

  @override
  String get digestPrefsTimezoneSearchHint =>
      'Cari bandar atau ofset (contohnya Kuala Lumpur, +8)';

  @override
  String get digestPrefsTimezoneEmpty => 'Tiada zon masa yang sepadan';

  @override
  String get alertDeviceRestartedTitle => 'Peranti dimulakan semula';

  @override
  String get alertCategoryDeviceRestarted => 'Mula semula peranti';

  @override
  String alertAtTime(String time) {
    return 'pada $time';
  }

  @override
  String alertYesterdayAtTime(String time) {
    return 'semalam pada $time';
  }

  @override
  String alertOnDateAtTime(String date, String time) {
    return 'pada $date jam $time';
  }

  @override
  String alertDetailSent(String when) {
    return 'Dihantar $when';
  }

  @override
  String alertDetailRecorded(String when) {
    return 'Direkodkan oleh OSRA $when';
  }

  @override
  String alertDeviceRestartedBodyMinutes(
      String device, String when, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: 'selepas $minutes minit',
      one: 'selepas 1 minit',
      zero: 'dalam kurang daripada seminit',
    );
    return '$device dimulakan semula $when dan kembali aktif $_temp0.';
  }

  @override
  String alertDeviceRestartedBodyHours(String device, String when, int hours) {
    String _temp0 = intl.Intl.pluralLogic(
      hours,
      locale: localeName,
      other: '$hours jam',
      one: '1 jam',
    );
    return '$device dimulakan semula $when dan kembali aktif selepas kira-kira $_temp0.';
  }

  @override
  String get alertTitleSocialConcern => 'Amaran keselamatan sosial';

  @override
  String get alertTitleGamingChat => 'Amaran sembang permainan';

  @override
  String get alertCategorySocialConcern => 'Keselamatan sosial';

  @override
  String get alertCategoryGamingChat => 'Sembang permainan';

  @override
  String socialAlertFlaggedInApp(String app) {
    return 'Dibenderakan untuk semakan dalam $app';
  }

  @override
  String get socialAlertOpenActivity => 'Buka aktiviti Sosial';

  @override
  String get socialAlertPreviewNoPermissionTitle =>
      'Pratonton tidak tersedia untuk akaun anda';

  @override
  String get socialAlertPreviewNoPermissionBody =>
      'Minta pemilik keluarga mendayakan akses Sosial untuk melihat pratonton yang disulitkan. Butiran amaran dan panduan perbualan kekal tersedia di sini.';

  @override
  String get socialAlertPreviewExpiredTitle => 'Pratonton tidak lagi tersedia';

  @override
  String get socialAlertPreviewExpiredBody =>
      'Pratonton yang disulitkan telah tamat tempoh atau tidak disimpan untuk amaran ini. Butiran amaran dan panduan perbualan kekal disimpan di sini.';

  @override
  String get socialAlertUnavailableTitle => 'Amaran tidak tersedia';

  @override
  String get socialAlertUnavailableBody =>
      'Amaran ini tidak ditemui. Buka Amaran untuk menyemak aktiviti terkini.';

  @override
  String get socialAlertViewAll => 'Semua amaran';

  @override
  String get locationUpdatedJustNow => 'Dikemas kini baru sahaja';

  @override
  String locationUpdatedMinutes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Dikemas kini $count min lalu',
      one: 'Dikemas kini 1 min lalu',
    );
    return '$_temp0';
  }

  @override
  String locationUpdatedHours(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Dikemas kini $count jam lalu',
      one: 'Dikemas kini 1 jam lalu',
    );
    return '$_temp0';
  }

  @override
  String locationUpdatedDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Dikemas kini $count hari lalu',
      one: 'Dikemas kini 1 hari lalu',
    );
    return '$_temp0';
  }

  @override
  String get locationUpdatedUnknown => 'Masa kemas kini tidak diketahui';

  @override
  String get locationFindingAddress => 'Mencari alamat…';

  @override
  String get locationAddressUnavailable => 'Alamat tidak tersedia';

  @override
  String locationMapSemantics(String name) {
    return 'Peta menunjukkan lokasi $name';
  }

  @override
  String get locationRecentre => 'Pusatkan pada lokasi terkini';

  @override
  String get undo => 'Buat asal';

  @override
  String hoursShort(int hours) {
    return '$hours jam';
  }

  @override
  String get appStateAllowed => 'Dibenarkan';

  @override
  String get appStateBlocked => 'Disekat';

  @override
  String appStateLimit(String limit) {
    return 'Had $limit sehari';
  }

  @override
  String appAllowedSnack(String app) {
    return '$app dibenarkan';
  }

  @override
  String appLimitSnack(String app, String limit) {
    return '$app dihadkan kepada $limit sehari';
  }

  @override
  String appsFilterAll(int count) {
    return 'Semua ($count)';
  }

  @override
  String appsFilterBlocked(int count) {
    return 'Disekat ($count)';
  }

  @override
  String appsFilterLimited(int count) {
    return 'Had masa ($count)';
  }

  @override
  String get appsNoMatch => 'Tiada apl sepadan';

  @override
  String get appsSentToPhone => 'Dihantar ke telefon';

  @override
  String get appsNotYetOnIphone => 'Belum tersedia pada iPhone';

  @override
  String iphoneAppDetailsTitle(String child) {
    return 'Butiran apl kekal pada iPhone $child';
  }

  @override
  String iphoneAppDetailsBody(String child) {
    return 'Apple tidak berkongsi senarai apl atau minit penggunaan dengan apl lain. Anda masih boleh menyekat apl dan menetapkan had daripada iPhone $child.';
  }

  @override
  String get iphoneAppDetailsHowItWorks => 'Cara ia berfungsi';

  @override
  String screenTimeShownOnIphone(String child) {
    return 'Masa skrin: dipaparkan pada iPhone $child';
  }

  @override
  String get iphoneHowItWorksTitle => 'Cara kawalan apl berfungsi pada iPhone';

  @override
  String iphoneHowItWorksStep1(String child) {
    return 'Buka OSRA Kids pada iPhone $child dan kumpulkan apl yang ingin anda uruskan.';
  }

  @override
  String get iphoneHowItWorksStep2 =>
      'Setiap kumpulan apl dipaparkan dalam OSRA pada telefon anda supaya anda boleh menyekat atau membenarkannya pada bila-bila masa.';

  @override
  String iphoneHowItWorksStep3(String child) {
    return 'Untuk menyemak minit penggunaan bagi setiap apl, buka Seting > Masa Skrin pada iPhone $child.';
  }

  @override
  String get appAboutThisApp => 'Perihal apl ini';

  @override
  String appBlockedNamedSnack(String app) {
    return '$app disekat';
  }

  @override
  String get socialCheckMessagesIn => 'Semak mesej dalam';

  @override
  String socialNotOnChildPhone(String child, int count) {
    return 'Tiada pada telefon $child ($count)';
  }

  @override
  String get socialChecking => 'Menyemak';

  @override
  String get socialOff => 'Dimatikan';

  @override
  String get socialCommentsAndChats => 'Komen dan sembang';

  @override
  String socialSearchedRow(String query) {
    return 'Dicari: “$query”';
  }

  @override
  String get socialNewAppsBanner =>
      'Anda kini boleh memilih YouTube, Telegram, Reddit dan Messenger juga.';

  @override
  String get socialPrivacyLine =>
      'OSRA hanya membenderakan mesej yang membimbangkan. Ia tidak pernah menunjukkan setiap sembang kepada anda.';

  @override
  String get socialInAppSearchTitle => 'Carian dalam apl lain';

  @override
  String get socialInAppSearchDesc =>
      'Semak carian dalam apl seperti permainan, video, dan beli-belah. Apl peta, perbankan, kesihatan, dan talian bantuan tidak pernah disemak.';

  @override
  String get selectAll => 'Pilih semua';

  @override
  String socialAlertCountTitle(int count, String app) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count mesej membimbangkan di $app',
      one: '1 mesej membimbangkan di $app',
    );
    return '$_temp0';
  }

  @override
  String socialAlertFromContactOnly(String contact) {
    return 'Daripada $contact';
  }

  @override
  String socialAlertLatestAt(String time) {
    return 'Terkini $time';
  }

  @override
  String get socialAlertUnknownContact => 'kenalan tidak dikenali';

  @override
  String socialAlertMorePush(int count, String child, String app) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count lagi mesej membimbangkan untuk $child di $app',
      one: '1 lagi mesej membimbangkan untuk $child di $app',
    );
    return '$_temp0';
  }

  @override
  String socialAlertNewSince(int count) {
    return '+$count baharu';
  }

  @override
  String phoneSetupStepsLeftThisPhone(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count langkah',
      one: '1 langkah',
    );
    return 'Menyediakan telefon ini: $_temp0 lagi';
  }

  @override
  String get phoneSetupProtected => 'Telefon ini dilindungi.';

  @override
  String phoneSetupStepsLeft(String childName, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count langkah',
      one: '1 langkah',
    );
    return 'Menyediakan telefon $childName: $_temp0 lagi';
  }

  @override
  String get alertTitleSetupComplete => 'Telefon dilindungi';

  @override
  String get alertTitleSetupIncomplete =>
      'Persediaan telefon memerlukan perhatian';

  @override
  String alertBodySetupCompleted(String childName) {
    return 'Telefon $childName kini dilindungi.';
  }

  @override
  String alertBodySetupIncomplete(String childName, int count, String steps) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count langkah persediaan',
      one: '1 langkah persediaan',
    );
    return 'Telefon $childName masih mempunyai $_temp0 lagi selepas 30 minit$steps.';
  }

  @override
  String alertBodySetupIncompleteGeneric(String childName) {
    return 'Persediaan telefon $childName masih belum lengkap selepas 30 minit.';
  }

  @override
  String alertBodyDataCleared(String model) {
    return 'OSRA Kids telah dipasang semula pada $model. Perlindungannya dimatikan sehingga ia digandingkan semula.';
  }

  @override
  String alertBodyAppUninstalled(String childName, String model) {
    return 'OSRA Kids telah dinyahpasang daripada $model milik $childName.';
  }

  @override
  String alertBodyLockScreenMissing(String model) {
    return 'OSRA tidak dapat memaparkan skrin kunci pada $model sekarang dan terus mencuba. Ralat juga boleh menyebabkannya. Sila periksa sendiri komputer itu.';
  }

  @override
  String get alertBodyProtectionRemovedForUninstall =>
      'PIN ibu bapa telah digunakan untuk mematikan perlindungan OSRA pada peranti anak anda, jadi apl ini kini boleh dinyahpasang. Jika anda atau ibu bapa lain tidak melakukannya, semak peranti tersebut.';

  @override
  String accessRequestTitle(String child, String app) {
    return '$child meminta untuk menggunakan $app';
  }

  @override
  String accessRequestBlockedTitle(String app, String child) {
    return '$app telah disekat pada telefon $child';
  }

  @override
  String accessRequestBody(String child) {
    return '$child mengetik \"Minta akses\" pada skrin sekatan.';
  }

  @override
  String accessRequestBlockedBody(String child) {
    return '$child cuba membukanya. Tiada tindakan diperlukan daripada anda.';
  }

  @override
  String get accessRequestAllow => 'Benarkan';

  @override
  String get accessRequestAllowing => 'Membenarkan…';

  @override
  String get accessRequestKeepBlocked => 'Kekalkan sekatan';

  @override
  String accessRequestDisclosure(String app) {
    return '$app akan dibenarkan mulai sekarang. Waktu tidur, waktu sekolah dan Henti sementara masih terpakai.';
  }

  @override
  String accessRequestAllowFailed(String app) {
    return 'Tidak dapat membenarkan $app. Semak sambungan anda dan cuba lagi.';
  }

  @override
  String accessRequestReadOnly(String owner) {
    return 'Hanya $owner boleh menjawab permintaan ini. Minta mereka membuka OSRA.';
  }

  @override
  String accessRequestAllowedBy(String actor, String app, String timeSuffix) {
    return '$actor membenarkan $app$timeSuffix';
  }

  @override
  String accessRequestKeptBlockedBy(
      String actor, String app, String timeSuffix) {
    return '$actor mengekalkan sekatan $app$timeSuffix';
  }

  @override
  String accessRequestAllowedByYou(String app, String timeSuffix) {
    return 'Anda membenarkan $app$timeSuffix';
  }

  @override
  String accessRequestKeptBlockedByYou(String app, String timeSuffix) {
    return 'Anda mengekalkan sekatan $app$timeSuffix';
  }

  @override
  String get accessRequestHandled => 'Permintaan ini telah diuruskan';

  @override
  String accessRequestAllowedSnack(String app) {
    return 'Anda membenarkan $app';
  }

  @override
  String accessRequestKeptBlockedSnack(String app) {
    return 'Anda mengekalkan sekatan $app';
  }

  @override
  String accessRequestAllowLabel(String app) {
    return 'Benarkan $app';
  }

  @override
  String accessRequestKeepBlockedLabel(String app) {
    return 'Kekalkan sekatan $app';
  }

  @override
  String get alertsOffBannerBody =>
      'Amaran dimatikan. Anda tidak akan menerima mesej kecemasan.';

  @override
  String get alertsOffTurnOnAction => 'Hidupkan amaran';

  @override
  String pairP05Title(String child) {
    return 'Sambungkan telefon $child';
  }

  @override
  String get pairP05TitleGeneric => 'Sambungkan telefon anak anda';

  @override
  String pairP05Subtitle(String child) {
    return 'Pada telefon $child, pasang OSRA Kids, kemudian imbas ini.';
  }

  @override
  String get pairP05SubtitleGeneric =>
      'Pasang OSRA Kids pada telefon anak, kemudian imbas ini.';

  @override
  String get pairP05OrTypeCode => 'Atau taip kod ini';

  @override
  String pairP05ValidFor(String time) {
    return 'Sah selama $time';
  }

  @override
  String get pairP05CodeExpired => 'Kod tamat tempoh';

  @override
  String get pairP05NewCode => 'Kod baharu';

  @override
  String pairP05WaitingFor(String child) {
    return 'Menunggu telefon $child…';
  }

  @override
  String get pairP05WaitingGeneric => 'Menunggu telefon anak…';

  @override
  String get pairP05Connected => 'Telefon disambungkan.';

  @override
  String get pairP05SendInstallLink => 'Hantar pautan pemasangan';

  @override
  String get pairP05InstallLinkCopied =>
      'Pautan pemasangan disalin untuk dikongsi.';

  @override
  String get pairP05InstallShareText =>
      'Buka pautan ini pada peranti anak untuk memasang OSRA Kids.';

  @override
  String get pairP05SkipForNow => 'Langkau buat masa ini';

  @override
  String timeRequestTitle(String child, int minutes) {
    return '$child meminta tambahan $minutes minit hari ini';
  }

  @override
  String timeRequestTitleOnDate(String child, int minutes, String date) {
    return '$child meminta tambahan $minutes minit pada $date';
  }

  @override
  String extraScreenTimeForDate(String date) {
    return 'Masa skrin tambahan untuk $date';
  }

  @override
  String get extraScreenTimeExpired =>
      'Permintaan masa skrin tambahan dari hari sebelumnya';

  @override
  String timeRequestExpiredOnDate(String date) {
    return 'Tamat tempoh — permintaan ini untuk $date';
  }

  @override
  String get timeRequestExpired => 'Permintaan ini telah tamat tempoh';

  @override
  String timeRequestGrant(String minutes) {
    return '+$minutes min';
  }

  @override
  String get timeRequestDecline => 'Bukan hari ini';

  @override
  String timeRequestGrantedBy(String actor, int minutes) {
    return '$actor sudah memberikan $minutes minit hari ini';
  }

  @override
  String timeRequestGrantedByYou(int minutes) {
    return 'Anda sudah memberikan $minutes minit hari ini';
  }

  @override
  String timeRequestGrantedEarlierBy(String actor, int minutes) {
    return '$actor memberikan $minutes minit';
  }

  @override
  String timeRequestGrantedEarlierByYou(int minutes) {
    return 'Anda memberikan $minutes minit';
  }

  @override
  String timeRequestDeclinedBy(String actor) {
    return '$actor sudah menolak permintaan ini';
  }

  @override
  String get timeRequestDeclinedByYou => 'Anda sudah menolak permintaan ini';

  @override
  String timeRequestDecidedAt(String time) {
    return 'Diputuskan $time';
  }

  @override
  String homeTimeRequestGrantedSnack(String child, int minutes) {
    return 'Memberikan $child tambahan $minutes minit';
  }

  @override
  String homeTimeRequestDeclinedSnack(String child) {
    return 'Permintaan $child ditolak';
  }

  @override
  String get alertExcerptLimit =>
      'Anda melihat petikan ringkas, bukan keseluruhan perbualan.';

  @override
  String get p15CanBeWrong =>
      'Kemungkinan kebimbangan — semakan automatik mungkin tersilap.';

  @override
  String get p15PreviewLoadFailed =>
      'Tidak dapat memuatkan pratonton. Semak sambungan anda dan cuba lagi.';

  @override
  String get p15ActionsHeader => 'Perkara yang boleh anda lakukan';

  @override
  String p15TalkWithChild(String child) {
    return 'Berbual dengan $child';
  }

  @override
  String p15HelpChildBlockContact(String child, String contact) {
    return 'Bantu $child menyekat $contact';
  }

  @override
  String p15HelpBlockGuideBody(String child, String app, String contact) {
    return 'Duduk bersama $child dan buka $app bersama-sama untuk menyekat $contact dan membisukan mesej mereka.';
  }

  @override
  String get p15AdjustLimits => 'Laraskan masa skrin & waktu tidur';

  @override
  String get p15ReviewAppRules => 'Semak peraturan apl';

  @override
  String get p15IphoneNotYet => 'Belum tersedia pada iPhone';

  @override
  String get p14LevelUrgent => 'Segera';

  @override
  String get p14LevelCheckSoon => 'Semak segera';

  @override
  String get p14LevelInfo => 'Maklumat';

  @override
  String get p14FilterAll => 'Semua';

  @override
  String p14GroupedCount(int count, String time) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count kali · terakhir $time',
      one: '1 kali · terakhir $time',
    );
    return '$_temp0';
  }

  @override
  String webCategoryNotBlockedOn(String device) {
    return 'Tidak disekat pada $device';
  }

  @override
  String webFilterIphoneCan(String device) {
    return 'Pada $device, OSRA hanya boleh menyekat laman dewasa dan laman yang anda tambah.';
  }

  @override
  String get webCategoryNotOnIphone => 'Tidak pada iPhone';

  @override
  String webSitesFirstOnly(int count, String device) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    return 'Pada $device, hanya $countString laman pertama dalam senarai ini yang terpakai.';
  }

  @override
  String get webFilterIphoneBrowsers =>
      'Pada iPhone, ini berfungsi dalam Safari dan pelayar lain. SafeSearch dan Mod Sekatan YouTube belum tersedia pada iPhone.';

  @override
  String get p12NotBlockingYet => 'Belum menyekat lagi';

  @override
  String get p12IphoneBlockedSitesOnly =>
      'Pada iPhone, laman yang anda sekat akan disekat dalam Safari dan pelayar lain. Kategori dan SafeSearch belum tersedia pada iPhone lagi.';

  @override
  String get p12AllowSite => 'Benarkan laman';

  @override
  String get p12RecentlyBlocked => 'Disekat baru-baru ini';

  @override
  String get p12BlockSiteTitle => 'Sekat laman';

  @override
  String get p12AllowSiteTitle => 'Benarkan laman';

  @override
  String get privacyMenu => 'Privasi dan data';

  @override
  String get privacyTitle => 'Privasi dan data';

  @override
  String get privacyKeptHeader =>
      'Disimpan, kemudian dipadamkan secara automatik';

  @override
  String get privacyFullDetails => 'Butiran penuh';

  @override
  String get privacyRowExcerpts => 'Bahagian mesej dibenderakan';

  @override
  String get privacyRowAlerts => 'Amaran';

  @override
  String get privacyRowLocation => 'Sejarah lokasi';

  @override
  String get privacyRowStoredIn => 'Disimpan di';

  @override
  String get privacyStorageFrankfurt => 'Kesatuan Eropah (Frankfurt, Jerman)';

  @override
  String get privacyStorageStockholm => 'Kesatuan Eropah (Stockholm, Sweden)';

  @override
  String get privacyStorageIreland => 'Kesatuan Eropah (Ireland)';

  @override
  String reportWindowDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count hari',
      one: '1 hari',
    );
    return '$_temp0';
  }

  @override
  String privacyDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count hari',
      one: '1 hari',
    );
    return '$_temp0';
  }

  @override
  String privacyMonths(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count bulan',
      one: '1 bulan',
    );
    return '$_temp0';
  }

  @override
  String get privacyWhoCanSee => 'Siapa boleh melihat data';

  @override
  String get privacyWhoCanSeeDesc =>
      'Orang dewasa dalam keluarga dan perkara yang boleh dilihat oleh setiap seorang';

  @override
  String get privacyManage => 'Urus';

  @override
  String get privacyCopyTitle => 'Dapatkan salinan data keluarga anda';

  @override
  String get privacyCopyDesc =>
      'E-mel kami daripada alamat yang anda gunakan untuk log masuk. Kami membalas dalam masa satu bulan.';

  @override
  String get privacyCopyAction => 'E-mel';

  @override
  String get privacyConsentTitle => 'Persetujuan untuk setiap anak';

  @override
  String get privacyConsentDesc => 'Semak atau tarik balik, anak demi anak';

  @override
  String get privacyOpen => 'Buka';

  @override
  String get privacyChooseChild => 'Pilih anak';

  @override
  String get privacyNoChildren => 'Tiada anak ditambahkan lagi.';

  @override
  String get privacyDeleteFamilyTitle => 'Padam akaun keluarga';

  @override
  String get privacyDeleteFamilyDesc =>
      'Memadamkan seluruh keluarga, termasuk data setiap anak, sekali gus. Meminta kata laluan anda.';

  @override
  String get privacyDeleteSelfTitle => 'Padam akaun saya';

  @override
  String get privacyDeleteSelfDesc =>
      'Memadamkan akaun anda sendiri sahaja. Keluarga diteruskan seperti biasa.';

  @override
  String get privacyDeleteAction => 'Padam…';

  @override
  String get privacyLoadFailed =>
      'Tidak dapat memuatkan perkara yang disimpan. Semak sambungan anda dan cuba lagi.';

  @override
  String get privacyLoadFailedServer =>
      'Tidak dapat memuatkan ini buat masa ini. Cuba lagi sebentar lagi.';

  @override
  String get privacyRetry => 'Cuba lagi';

  @override
  String get homeTabHome => 'Utama';

  @override
  String get homeTabFamily => 'Ibu bapa';

  @override
  String get homeTabSettings => 'Tetapan';

  @override
  String get homeFilterAll => 'Semua';

  @override
  String get homeNeedsYou => 'Perlukan anda';

  @override
  String homeSafetyAlertsToReview(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count amaran keselamatan untuk disemak',
      one: '1 amaran keselamatan untuk disemak',
    );
    return '$_temp0';
  }

  @override
  String homeDurationHoursMinutes(String hours, String minutes) {
    return '$hours $minutes';
  }

  @override
  String homeRecordedOfLimit(String used, String limit) {
    return '$used direkodkan · Had $limit';
  }

  @override
  String homeRecordedOnly(Object used) {
    return '$used direkodkan';
  }

  @override
  String homeLimitOnly(Object limit) {
    return 'Had $limit';
  }

  @override
  String homeRecordedNoLimit(Object used) {
    return '$used direkodkan · Tiada had hari ini';
  }

  @override
  String get homeNoLimitToday => 'Tiada had hari ini';

  @override
  String get homeRecordedUnavailable =>
      'Masa direkodkan hari ini belum tersedia.';

  @override
  String get homeNoDailyLimitSet => 'Tiada had harian ditetapkan';

  @override
  String get homeLimitUnavailable => 'Had tidak tersedia buat masa ini';

  @override
  String homeTimeLeft(String duration) {
    return '$duration lagi';
  }

  @override
  String homeOfLimit(String limit) {
    return 'daripada $limit';
  }

  @override
  String get homeSeenJustNow => 'Dilihat baru sahaja';

  @override
  String homeSeenAgo(String duration) {
    return 'Dilihat $duration lalu';
  }

  @override
  String homeOfflineFor(String duration) {
    return 'Luar talian selama $duration';
  }

  @override
  String get homeStateAtSchool => 'Di sekolah';

  @override
  String get homeStateBedtime => 'Waktu tidur';

  @override
  String get homeStateFreeTime => 'Masa lapang';

  @override
  String get homeStateHomework => 'Kerja rumah';

  @override
  String get homeStatePaused => 'Dihentikan sementara';

  @override
  String homeBatteryPct(String pct) {
    return 'Bateri $pct';
  }

  @override
  String get homeBonusPlus15 => '+15 min';

  @override
  String get homeBonusPlus30 => '+30 min';

  @override
  String get homeBonusPlus1h => '+1 jam';

  @override
  String get homeBonusPlus2h => '+2 jam';

  @override
  String get homeBonusRestOfToday => 'Baki hari ini';

  @override
  String get homeBonusRestOfTodayGranted => 'Tiada had untuk baki hari ini.';

  @override
  String get homePauseInternet => 'Henti sementara internet';

  @override
  String get homeResumeInternet => 'Sambung semula internet';

  @override
  String get homeLockAllDevices => 'Kunci';

  @override
  String get homeUnlockAllDevices => 'Buka kunci';

  @override
  String get homeNotYetAvailable => 'Belum tersedia';

  @override
  String get homeNotYetOnIphone => 'Belum tersedia pada iPhone';

  @override
  String get homeIosExtraTimeNotYet =>
      'Masa tambahan belum tersedia pada iPhone lagi.';

  @override
  String get homeIosAutoLiftNote =>
      'Pada iPhone, Kunci dan Henti sementara tamat dengan sendiri selepas 24 jam. Kunci semula jika anda perlukan masa lebih lama.';

  @override
  String get homeKeepBlocked => 'Kekalkan sekatan';

  @override
  String get homeNotToday => 'Bukan hari ini';

  @override
  String homeTimeRequestTitle(String child, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$child meminta tambahan $minutes minit masa skrin',
      one: '$child meminta tambahan 1 minit masa skrin',
    );
    return '$_temp0';
  }

  @override
  String homeAccessRequestTitle(String child, String app) {
    return '$child meminta untuk membuka $app';
  }

  @override
  String get homeSentToPhone => 'Dihantar ke telefon';

  @override
  String homeSendingBonusSnack(String duration) {
    return 'Menambah $duration untuk hari ini';
  }

  @override
  String get homeExampleBadge => 'Contoh';

  @override
  String get p01WelcomeSubtitle =>
      'Gambaran lebih jelas tentang hari digital keluarga anda.';

  @override
  String get p01ExampleBadge => 'Contoh';

  @override
  String get p01NoAdsLine =>
      'Tiada iklan. Data keluarga anda tidak pernah dijual.';

  @override
  String get p01PreviewScreenTimeValue => '1 jam 20 min lagi';

  @override
  String get p01PreviewBedtimeValue => '21:30 → 07:00';

  @override
  String get p01PreviewAppsValue => '2 disekat';

  @override
  String get p01PreviewLocationValue => 'Di sekolah';

  @override
  String appsFilterAllowed(Object count) {
    return 'Dibenarkan ($count)';
  }

  @override
  String appsLimitSheetTitle(Object app) {
    return 'Had harian untuk $app';
  }

  @override
  String get appsNoLimit => 'Tiada had';

  @override
  String get appsIphoneNoAppList =>
      'iPhone belum menghantar senarai aplnya lagi.';

  @override
  String get p14DayToday => 'Hari ini';

  @override
  String get p14DayYesterday => 'Semalam';

  @override
  String get locationP13AllChildren => 'Semua';

  @override
  String get locationP13Refresh => 'Muat semula';

  @override
  String get locationP13Refreshing => 'Menyemak…';

  @override
  String get locationP13Directions => 'Arah';

  @override
  String get locationP13EarlierToday => 'Awal hari ini';

  @override
  String get locationP13EarlierTodayEmpty =>
      'Tiada tempat terdahulu direkodkan hari ini.';

  @override
  String get locationP13SavedPlacesTitle => 'Tempat disimpan';

  @override
  String get locationP13AddPlace => 'Tambah tempat';

  @override
  String get locationP13AlertsEnterLeave => 'Amaran tiba & keluar';

  @override
  String get locationP13AlertsEnterOnly => 'Amaran tiba';

  @override
  String get locationP13AlertsLeaveOnly => 'Amaran keluar';

  @override
  String get locationP13AlertsOff => 'Amaran dimatikan';

  @override
  String get locationP13NoLocationYet => 'Tiada lokasi dilaporkan lagi.';

  @override
  String get locationP13RingNotYetOnIphone => 'Belum tersedia pada iPhone';

  @override
  String locationP13RadiusMeters(String meters) {
    return 'Radius $meters m';
  }

  @override
  String hoursMinutesShort(int hours, int minutes) {
    return '$hours jam $minutes min';
  }

  @override
  String get insightsNoDailyLimit => 'Tiada had harian';

  @override
  String insightsBonusIncluded(String minutes) {
    return '+$minutes bonus';
  }

  @override
  String insightsRingUsedOfLimit(String used, String limit) {
    return '$used daripada $limit';
  }

  @override
  String insightsRingOverLimit(String minutes) {
    return 'Melebihi $minutes';
  }

  @override
  String insightsRingLeft(String minutes) {
    return '$minutes lagi';
  }

  @override
  String get insightsRecordedScreenTime => 'Masa skrin direkodkan';

  @override
  String get insightsRecordedMayBeIncomplete =>
      'Masa direkodkan mungkin tidak lengkap atau berubah kemudian.';

  @override
  String insightsRingRecordedOnly(String used) {
    return '$used direkodkan';
  }

  @override
  String insightsRingLimitOnly(String limit) {
    return 'Had $limit';
  }

  @override
  String get insightsAttributedToApps => 'Jumlah masa apl';

  @override
  String get insightsAttributedCenterCaption => 'semua apl';

  @override
  String get insightsAppTimesMayDiffer =>
      'Jumlah masa apl mungkin melebihi atau kurang daripada masa skrin direkodkan.';

  @override
  String get insightsAppBreakdownUnavailable =>
      'Pecahan apl tidak tersedia untuk tempoh ini';

  @override
  String insightsBreakdownHeaderA11y(String basis, String total) {
    return '$basis, $total';
  }

  @override
  String insightsAppShareA11y(String app, String amount, int pct) {
    return '$app, $amount, $pct peratus';
  }

  @override
  String insightsTrendRecordedPeakAndAvg(String peak, String avg) {
    return 'Masa direkodkan · Tertinggi $peak · Purata $avg sehari';
  }

  @override
  String get insightsTrendDayList => 'Masa direkodkan mengikut hari';

  @override
  String insightsTrendDayPointA11y(String date, String amount) {
    return '$date, $amount direkodkan';
  }

  @override
  String get insightsCategoriesTitle => 'Masa mengikut kategori';

  @override
  String get insightsAllCategories => 'Semua';

  @override
  String get insightsCategorySocial => 'Sosial';

  @override
  String get insightsCategoryVideo => 'Video & audio';

  @override
  String get insightsCategoryGames => 'Permainan';

  @override
  String get insightsCategoryBrowsing => 'Pelayaran';

  @override
  String get insightsCategoryLearning => 'Pembelajaran';

  @override
  String get insightsCategoryCommunication => 'Pemesejan';

  @override
  String get insightsCategoryOther => 'Lain-lain';

  @override
  String get insightsAppsTitle => 'Apl';

  @override
  String get insightsSortTime => 'Ikut masa';

  @override
  String get insightsSortCategory => 'Ikut kategori';

  @override
  String get insightsTrendTitle => 'Trend harian';

  @override
  String get insightsTrendLimitLine => 'Had harian';

  @override
  String insightsTrendPeakAndAvg(String peak, String avg) {
    return 'Tertinggi $peak · Purata $avg sehari';
  }

  @override
  String get insightsTimelineTitle => 'Garis masa aktiviti';

  @override
  String get insightsTimelineEmpty => 'Tiada aktiviti terkini dalam tempoh ini';

  @override
  String insightsTimelineShowAll(int count) {
    return 'Tunjukkan semua ($count)';
  }

  @override
  String get insightsTimelineShowLess => 'Tunjukkan kurang';

  @override
  String get insightsTimelineBlockedSite => 'Laman disekat';

  @override
  String get insightsTimelineVisitedSite => 'Laman dilawati';

  @override
  String get insightsTimelineSocialConcern => 'Mesej untuk disemak';

  @override
  String get insightsTimelineCall => 'Panggilan telefon';

  @override
  String get insightsTimelineSms => 'Mesej teks';

  @override
  String get insightsTimelineLocked => 'Peranti dikunci';

  @override
  String insightsSharePercent(int pct) {
    return '$pct%';
  }

  @override
  String get registerCheckInbox =>
      'Semak peti masuk e-mel anda untuk meneruskan.';

  @override
  String get verifyEmailTitle => 'Sahkan e-mel anda';

  @override
  String verifyEmailBody(String email) {
    return 'Kami menghantar pautan ke $email. Bukanya untuk menyelesaikan persediaan OSRA. Anda boleh membukanya pada mana-mana peranti.';
  }

  @override
  String get verifyEmailCheckButton => 'Saya sudah mengesahkannya';

  @override
  String get verifyEmailNotYet =>
      'Belum disahkan lagi. Buka pautan dalam e-mel dahulu, kemudian cuba lagi.';

  @override
  String get verifyEmailCheckFailed =>
      'Tidak dapat menyemak pengesahan e-mel anda. Cuba lagi.';

  @override
  String get verifyEmailResend => 'Hantar pautan baharu';

  @override
  String get verifyEmailResent =>
      'Jika e-mel belum tiba, pautan baharu sedang dalam perjalanan. Semak folder spam anda juga.';

  @override
  String get verifyEmailResendFailed =>
      'Tidak dapat menghantarnya. Semak sambungan anda dan cuba lagi.';

  @override
  String verifyEmailSendFailed(String email) {
    return 'Kami tidak dapat menghantar e-mel ke $email. Cuba lagi dalam beberapa minit.';
  }

  @override
  String get phoneSectionTitle => 'Kod mesej teks';

  @override
  String get phoneSectionBody =>
      'Dapatkan kod log masuk 6 digit melalui mesej teks. Jika anda juga menyediakan apl pengesah, OSRA akan meminta kod daripadanya.';

  @override
  String get phoneStatusNone => 'Tiada nombor telefon ditambahkan';

  @override
  String phoneStatusVerified(String masked) {
    return 'Nombor telefon berakhir dengan $masked';
  }

  @override
  String get smsStatusOn => 'Kod mesej teks dihidupkan';

  @override
  String get smsStatusOff => 'Kod mesej teks dimatikan';

  @override
  String get phoneAddButton => 'Tambah nombor telefon';

  @override
  String get phoneChangeButton => 'Tukar nombor telefon';

  @override
  String get smsTurnOnButton => 'Hidupkan kod mesej teks';

  @override
  String get smsTurnOffButton => 'Matikan kod mesej teks';

  @override
  String get smsSignOutNote =>
      'Menghidupkan atau mematikan kod, atau menukar nombor anda, akan melog keluar akaun anda pada setiap peranti, termasuk peranti ini.';

  @override
  String get phoneStatusLoadFailed =>
      'Tidak dapat memuatkan tetapan telefon anda. Cuba lagi.';

  @override
  String get phoneVerifyTitle => 'Sahkan nombor telefon anda';

  @override
  String get phoneChangeTitle => 'Tukar nombor telefon anda';

  @override
  String phoneNumberHelper(String example) {
    return 'Sertakan kod negara, contohnya $example.';
  }

  @override
  String get phoneSendCode => 'Hantar kod';

  @override
  String phoneCodeSent(String masked) {
    return 'Kami menghantar kod 6 digit ke nombor yang berakhir dengan $masked.';
  }

  @override
  String get phoneCodeLabel => 'Kod';

  @override
  String get phoneConfirmButton => 'Sahkan';

  @override
  String get phoneResend => 'Hantar kod baharu';

  @override
  String phoneVerifiedDone(String masked) {
    return 'Nombor yang berakhir dengan $masked telah disahkan.';
  }

  @override
  String get smsLoginTitle => 'Masukkan kod daripada mesej teks anda';

  @override
  String smsLoginBody(String masked) {
    return 'Kami menghantar kod 6 digit ke telefon yang berakhir dengan $masked. Kod tamat tempoh dalam 5 minit.';
  }

  @override
  String get smsLoginVerify => 'Sahkan dan log masuk';

  @override
  String get smsLoginCantGetCode => 'Tidak menerima kod? Gunakan kod pemulihan';

  @override
  String get smsLoginStartOver => 'Mulakan semula';

  @override
  String get securitySignedOutNotice =>
      'Tetapan log masuk anda telah berubah, jadi anda telah dilog keluar pada setiap peranti. Log masuk semula.';

  @override
  String phoneErrInvalidNumber(String example) {
    return 'Masukkan nombor penuh dengan kod negara, contohnya $example.';
  }

  @override
  String get phoneErrCountry =>
      'Kod mesej teks belum tersedia untuk nombor di negara itu lagi.';

  @override
  String get phoneErrAuthenticatorNeeded =>
      'Masukkan kod semasa daripada apl pengesah anda untuk mengesahkan identiti anda.';

  @override
  String get phoneErrCooldown =>
      'Kami baru sahaja menghantar kod. Tunggu seminit sebelum meminta yang lain.';

  @override
  String get phoneErrDailyLimit =>
      'Anda telah meminta terlalu banyak kod hari ini. Cuba lagi esok, atau gunakan kod pemulihan.';

  @override
  String get phoneErrSmsUnavailable =>
      'Kami tidak dapat menghantar mesej teks buat masa ini. Cuba lagi dalam beberapa minit.';

  @override
  String get phoneErrSmsDisabled => 'Kod mesej teks dimatikan buat masa ini.';

  @override
  String get phoneErrDeliveryFailed =>
      'Kami tidak dapat menghantar mesej teks ke nombor itu. Semak dan cuba lagi.';

  @override
  String get phoneErrWrongCode =>
      'Kod itu tidak betul. Semak mesej teks dan cuba lagi.';

  @override
  String get phoneErrExpired => 'Kod itu telah tamat tempoh. Minta kod baharu.';

  @override
  String get phoneErrTooManyWrong =>
      'Terlalu banyak kod salah. Minta kod baharu, atau gunakan kod pemulihan.';

  @override
  String get phoneErrNotVerified =>
      'Tambahkan dan sahkan nombor telefon dahulu.';

  @override
  String get smsErrUnavailableAtLogin =>
      'Kami tidak dapat menghantar kod ke telefon anda. Gunakan kod pemulihan, atau tetapkan semula pengesahan dua langkah.';

  @override
  String get smsErrUseAuthenticator =>
      'Gunakan kod daripada apl pengesah anda untuk log masuk.';

  @override
  String get socialContextBeforeLabel => 'Mesej terdahulu';

  @override
  String get socialContextFlaggedLabel => 'Mesej dibenderakan';

  @override
  String get socialContextAfterLabel => 'Mesej seterusnya';

  @override
  String get socialContextDirectionInbound => 'Diterima';

  @override
  String get socialContextDirectionOutbound => 'Dihantar';

  @override
  String socialAlertSentToContact(String contact) {
    return 'Dihantar kepada $contact';
  }

  @override
  String socialAlertChatWithContact(String contact) {
    return 'Sembang dengan $contact';
  }

  @override
  String get socialContextDirectionUnknown => 'Penghantar belum dipastikan';

  @override
  String get chatNameUncertainTitle => 'Nama sembang tidak pasti';

  @override
  String get chatNameUncertainBody =>
      'Kami tidak dapat memastikan dengan tepat sembang mana asal mesej ini. Jika mesej ini membimbangkan anda, berbual dengan anak anda dan lihat telefon mereka bersama-sama.';

  @override
  String get chatNameUncertainButton => 'Faham';

  @override
  String deleteChildButton(String child) {
    return 'Alih keluar $child daripada OSRA';
  }

  @override
  String deleteChildTitle(String child) {
    return 'Alih keluar $child?';
  }

  @override
  String deleteChildBody(String child) {
    return 'Tindakan ini memadamkan secara kekal peraturan, amaran, aktiviti dan sejarah lokasi $child, serta menyahgandingkan telefon mereka. Telefon tersebut tidak akan dilindungi lagi. Tindakan ini tidak boleh dibuat asal.';
  }

  @override
  String get deleteChildConfirm => 'Alih keluar secara kekal';

  @override
  String get deleteChildWrongProof =>
      'Kata laluan atau kod itu tidak betul. Tiada apa-apa yang dialih keluar.';

  @override
  String get deleteChildRateLimited =>
      'Terlalu banyak percubaan. Tunggu beberapa minit dan cuba lagi. Tiada apa-apa yang dialih keluar.';

  @override
  String deleteChildFailed(String child) {
    return 'Kami tidak dapat mengesahkan sama ada $child telah dialih keluar. Semak senarai keluarga anda sebelum mencuba lagi.';
  }

  @override
  String deleteChildDone(String child) {
    return '$child telah dialih keluar. Telefon mereka tidak dilindungi lagi.';
  }

  @override
  String get alertCategoryChildDeleted => 'Anak dialih keluar';

  @override
  String alertTitleChildDeleted(String child) {
    return '$child telah dialih keluar';
  }

  @override
  String alertBodyChildDeleted(String who, String child) {
    return '$who mengalih keluar $child daripada keluarga anda di OSRA. Data $child telah dipadamkan dan telefon mereka tidak dilindungi lagi. Jika ini satu kesilapan, $who boleh menambah $child semula dan menggandingkan telefon mereka.';
  }

  @override
  String alertBodyChildDeletedNoName(String who) {
    return '$who mengalih keluar seorang anak daripada keluarga anda di OSRA. Data anak ini telah dipadamkan dan perantinya tidak dilindungi lagi. Senarai keluarga anda menunjukkan siapa yang masih ada. Jika ini satu kesilapan, $who boleh menambah anak ini semula dan menggandingkan perantinya.';
  }

  @override
  String get alertTitleLocationDisabled => 'Lokasi dimatikan';

  @override
  String get alertBodyLocationDisabled =>
      'Perkhidmatan lokasi telah dimatikan pada peranti ini. Apl lain disekat sehingga lokasi dihidupkan semula.';

  @override
  String get alertTitleLocationRestored => 'Lokasi dihidupkan semula';

  @override
  String get alertBodyLocationRestored =>
      'Lokasi dihidupkan semula untuk peranti ini. Penggunaan biasa disambung semula.';

  @override
  String get alertTitleAccessibilityRestored =>
      'Kebolehcapaian dihidupkan semula';

  @override
  String get alertBodyAccessibilityRestored =>
      'Kebolehcapaian dihidupkan semula untuk peranti ini. Perlindungan disambung semula.';

  @override
  String commandRefusedLocationServicesDisabled(String command, String device) {
    return '$command tidak dapat dijalankan kerana Lokasi dimatikan pada $device. Hidupkan Lokasi dalam tetapan peranti dan cuba lagi.';
  }

  @override
  String get homeAddPhoneTitle => 'Tambah nombor telefon anda';

  @override
  String get homeAddPhoneBody =>
      'Tambahkan nombor telefon yang disahkan supaya anak anda dapat menghubungi anda apabila mereka mengetik Hubungi ibu bapa.';

  @override
  String get alertMarkReviewed => 'Tanda sebagai disemak';

  @override
  String get alertMarkAllReviewed => 'Tanda semua sebagai disemak';

  @override
  String get alertReviewed => 'Disemak';

  @override
  String durationMinutes(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes minit',
      one: '1 minit',
    );
    return '$_temp0';
  }

  @override
  String durationHours(int hours) {
    String _temp0 = intl.Intl.pluralLogic(
      hours,
      locale: localeName,
      other: '$hours jam',
      one: '1 jam',
    );
    return '$_temp0';
  }

  @override
  String durationHoursMinutes(int hours, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      hours,
      locale: localeName,
      other: '$hours jam',
      one: '1 jam',
    );
    String _temp1 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes minit',
      one: '1 minit',
    );
    return '$_temp0 dan $_temp1';
  }

  @override
  String dailyLimitDuration(String duration) {
    return 'Had harian: $duration';
  }

  @override
  String weekendLimitDuration(String duration) {
    return 'Had hujung minggu: $duration';
  }

  @override
  String screenTimeTodayBadge(String day, String limitName, String duration) {
    return 'Hari ini ($day): had $limitName, $duration';
  }

  @override
  String screenTimeDaysRange(String firstDay, String lastDay) {
    return '$firstDay–$lastDay';
  }

  @override
  String screenTimeNotTodayNote(String days, String otherLimit) {
    return 'Had ini terpakai pada $days. Hari ini menggunakan had $otherLimit.';
  }

  @override
  String get screenTimeAlsoChangeToday => 'Tukar had hari ini juga';

  @override
  String screenTimeTodayChanged(String duration) {
    return 'Had hari ini kini $duration.';
  }

  @override
  String get screenTimeTodayChip => 'Hari ini';

  @override
  String get screenTimeLimitDaily => 'harian';

  @override
  String get screenTimeLimitWeekend => 'hujung minggu';

  @override
  String alertBodySearchFlagged(String engine) {
    return 'Carian yang membimbangkan telah dibuat pada $engine.';
  }

  @override
  String get alertBodySearchFlaggedInApp =>
      'Carian yang membimbangkan telah dibuat dalam apl.';

  @override
  String get alertBodySearchFlaggedGoogleApp =>
      'Carian yang membimbangkan telah dibuat dalam apl Google.';

  @override
  String get alertBodySearchFlaggedBrowser =>
      'Carian yang membimbangkan telah dibuat dalam pelayar.';

  @override
  String get searchSourceGoogleApp => 'Apl Google';

  @override
  String get searchSourceInApp => 'Carian dalam apl';

  @override
  String get searchSourceBrowser => 'Pelayar';

  @override
  String get searchAlertSearchedLabel => 'Dicari';

  @override
  String searchAlertMoreSearches(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count lagi carian dalam tempoh ini',
      one: '1 lagi carian dalam tempoh ini',
    );
    return '$_temp0';
  }

  @override
  String get searchAlertWordsUnavailable => 'Kata carian tidak lagi tersedia.';

  @override
  String scheduleOverlapSchool(String days) {
    return 'Ini bertindih dengan waktu Sekolah pada $days. Tukar salah satunya.';
  }

  @override
  String get weekdayAllDays => 'semua hari';

  @override
  String get notifyLevelsTitle => 'Pemberitahuan';

  @override
  String get notifyLevelsRowLabel => 'Pemberitahuan amaran';

  @override
  String get notifyLevelsIntro =>
      'Pilih cara telefon ini memaklumkan anda tentang setiap jenis amaran. Setiap amaran masih disimpan dalam Amaran, walau apa pun pilihan anda.';

  @override
  String get notifyLevelsGroupSafety => 'Keselamatan';

  @override
  String get notifyLevelsGroupActivity => 'Aktiviti';

  @override
  String get notifyLevelAlert => 'Bunyi';

  @override
  String get notifyLevelQuiet => 'Senyap';

  @override
  String get notifyLevelAlertHint => 'Dengan bunyi, pada skrin kunci';

  @override
  String get notifyLevelQuietHint =>
      'Tiada bunyi; masih dalam pemberitahuan anda';

  @override
  String get notifyLevelAppOnlyHint =>
      'Tiada pemberitahuan. Ditunjukkan dalam Amaran sahaja';

  @override
  String get notifyLevelLocked => 'Sentiasa aktif, demi keselamatan anak anda';

  @override
  String notifyLevelsOffConfirmTitle(String category) {
    return 'Matikan pemberitahuan untuk $category?';
  }

  @override
  String get notifyLevelsOffConfirmBody =>
      'Anda tidak akan mendapat pemberitahuan untuk amaran ini. Ia masih akan dipaparkan dalam Amaran.';

  @override
  String get notifyLevelsOffConfirm => 'Matikan';

  @override
  String get notifyLevelsLoadFailed =>
      'Tidak dapat memuatkan tetapan pemberitahuan. Semak sambungan anda dan cuba lagi.';

  @override
  String get notifyLevelsSummaryDefault => 'Semua aktif';

  @override
  String get notifyLevelsSummaryCustom => 'Tersuai';

  @override
  String notifyLevelsQuietConfirmTitle(String category) {
    return 'Jadikan $category senyap?';
  }

  @override
  String get notifyLevelsQuietConfirmBody =>
      'Amaran ini akan tiba tanpa bunyi, jadi anda mungkin tidak menyedarinya serta-merta. Ia masih akan dipaparkan dalam Amaran.';

  @override
  String get notifyLevelsQuietConfirm => 'Jadikan senyap';

  @override
  String get notifyLevelsFamilyMuted =>
      'Pemberitahuan tolak dimatikan untuk seluruh keluarga dalam Keutamaan ringkasan. Hanya amaran SOS dan perlindungan sampai ke telefon ini sehingga ia dihidupkan semula.';

  @override
  String get notifyLevelsNoAlertAccess =>
      'Peranan anda dalam keluarga ini tidak merangkumi amaran, jadi telefon ini tidak menerima pemberitahuan amaran. Pemilik keluarga boleh menukarnya.';

  @override
  String get alertTitleAgentUpdated =>
      'OSRA Kids telah dikemas kini pada sebuah telefon';

  @override
  String get alertTitleDeviceSilent => 'Sebuah peranti berhenti melapor';

  @override
  String get alertTitleProtectionOff => 'Perlindungan OSRA telah dimatikan';

  @override
  String get alertTitleAdminRemoved =>
      'Perlindungan nyahpasang telah dimatikan';

  @override
  String get alertTitleRemovalAttempt => 'Seseorang cuba membuang perlindungan';

  @override
  String get alertTitlePinLocked =>
      'Terlalu banyak cubaan PIN ibu bapa yang salah';

  @override
  String get alertTitleFilterOff => 'Penapis web terputus';

  @override
  String get alertTitleFilterBypassed => 'Penapis web dipintas';

  @override
  String get alertTitleOverlayRevoked =>
      'Kebenaran skrin sekatan telah dibuang';

  @override
  String alertBodyDeviceRestarted(String model) {
    return '$model dimulakan semula.';
  }

  @override
  String get alertBodyWebThreat =>
      'Peranti ini cuba menyambung ke laman yang disekat, dan OSRA menghentikannya. Ini boleh berlaku di latar belakang, walaupun tiada sesiapa membuka halaman itu.';

  @override
  String alertBodyWebThreatNamed(String site) {
    return 'Peranti ini cuba menyambung ke $site, dan OSRA menghentikannya. Ini boleh berlaku di latar belakang, walaupun tiada sesiapa membuka halaman itu.';
  }

  @override
  String get alertBodyAppBlocked =>
      'Anak anda cuba membuka aplikasi yang disekat.';

  @override
  String get alertBodyScreenTimeExceeded =>
      'Anak anda telah mencapai had masa skrin.';

  @override
  String get alertBodyGeofenceGeneric =>
      'Lokasi anak anda berubah di sekitar tempat disimpan.';

  @override
  String get alertBodySos =>
      'Anak anda menghantar amaran SOS. Buka OSRA untuk memeriksanya.';

  @override
  String get alertBodyAiConcern =>
      'Kandungan membimbangkan dikesan. Buka OSRA untuk menyemaknya.';

  @override
  String get alertBodyCyberbullying =>
      'Kemungkinan buli siber dikesan. Buka OSRA untuk menyemaknya.';

  @override
  String get alertBodySelfHarm =>
      'Kemungkinan risiko mencederakan diri dikesan. Buka OSRA untuk menyemaknya.';

  @override
  String get alertBodyGrooming =>
      'Kemungkinan pengantunan dikesan. Buka OSRA untuk menyemaknya.';

  @override
  String get alertBodyTamper =>
      'Perlindungan OSRA memerlukan perhatian anda. Buka OSRA untuk menyemak perkara yang berlaku.';

  @override
  String get alertBodyAgentUpdated =>
      'OSRA Kids telah dikemas kini pada sebuah telefon.';

  @override
  String alertBodyAgentUpdatedVersioned(String build) {
    return 'OSRA Kids telah dikemas kini kepada versi $build pada sebuah telefon.';
  }

  @override
  String alertBodyDeviceReplaced(String newModel) {
    return '$newModel telah disambungkan semula ke OSRA, dan entri lamanya telah dialih keluar. Jika bukan anda yang melakukannya, semak peranti anak anda.';
  }

  @override
  String get alertBodyVpnDetected =>
      'VPN yang mungkin memintas perlindungan OSRA telah dikesan.';

  @override
  String alertBodyAppFirstUsed(String app, String child) {
    return '$app telah dibuka buat kali pertama pada telefon $child.';
  }

  @override
  String get alertBodyAppFirstUsedNoName =>
      'Apl baharu telah dibuka buat kali pertama pada telefon anak anda.';

  @override
  String alertBodyAppInstalled(String app, String child) {
    return '$app telah dipasang pada telefon $child.';
  }

  @override
  String get alertBodyInstallNoName =>
      'Apl baharu telah dipasang pada telefon anak anda.';

  @override
  String get alertBodyUnknownContact =>
      'Anak anda dihubungi oleh orang yang tidak dikenali.';

  @override
  String get alertBodyRingGeneric =>
      'Terdapat kemas kini tentang deringan telefon.';

  @override
  String get alertBodyGeneric => 'Buka OSRA untuk menyemak amaran ini.';

  @override
  String get alertOnlyInEnglish =>
      'Amaran ini belum tersedia dalam bahasa anda, jadi ia dipaparkan dalam bahasa Inggeris. Kemas kini apl OSRA mungkin mengubah perkara ini.';

  @override
  String alertBodyDeviceSilent(String model, int minutes) {
    return '$model tidak melapor selama $minutes minit.';
  }

  @override
  String alertBodyGeofenceEnter(String label) {
    return 'Anak anda memasuki $label.';
  }

  @override
  String alertBodyGeofenceExit(String label) {
    return 'Anak anda meninggalkan $label.';
  }

  @override
  String alertCrossingWasAt(String time) {
    return 'Ini berlaku pada $time.';
  }

  @override
  String alertCrossingWasOn(String date, String time) {
    return 'Ini berlaku pada $date jam $time.';
  }

  @override
  String alertBodySocialConcern(String app) {
    return 'Isu keselamatan dikesan dalam $app.';
  }

  @override
  String get alertBodyYouTubeFlagged =>
      'Video YouTube yang ditandai telah ditonton.';

  @override
  String get phoneWhatsAppIntro =>
      'Kami akan menghantar kod 6 digit ke nombor ini melalui WhatsApp.';

  @override
  String phoneWhatsAppCodeSent(String masked) {
    return 'Kami telah menghantar kod 6 digit melalui WhatsApp ke nombor yang berakhir dengan $masked.';
  }

  @override
  String phoneResendIn(int seconds) {
    return 'Hantar kod baharu dalam ${seconds}s';
  }

  @override
  String get phoneWhatsAppFallback => 'Tidak menerimanya? Cuba lagi nanti.';

  @override
  String get whatsappLoginTitle => 'Masukkan kod daripada WhatsApp';

  @override
  String whatsappLoginBody(String masked) {
    return 'Kami telah menghantar kod 6 digit melalui WhatsApp ke nombor yang berakhir dengan $masked. Kod ini tamat tempoh dalam 5 minit.';
  }

  @override
  String get whatsappSectionTitle => 'Kod WhatsApp';

  @override
  String get whatsappSectionBody =>
      'Terima kod log masuk 6 digit melalui WhatsApp. Jika anda juga menyediakan aplikasi pengesah, OSRA akan meminta kod daripada aplikasi itu.';

  @override
  String get whatsappStatusOn => 'Kod WhatsApp dihidupkan';

  @override
  String get whatsappStatusOff => 'Kod WhatsApp dimatikan';

  @override
  String get whatsappTurnOnButton => 'Hidupkan kod WhatsApp';

  @override
  String get whatsappTurnOffButton => 'Matikan kod WhatsApp';

  @override
  String get whatsappErrCountry =>
      'Kod WhatsApp belum tersedia untuk nombor di negara itu.';

  @override
  String get whatsappErrUnavailable =>
      'Kami tidak dapat menghantar kod WhatsApp buat masa ini. Cuba lagi dalam beberapa minit.';

  @override
  String get whatsappErrDisabled => 'Kod WhatsApp dimatikan buat masa ini.';

  @override
  String get whatsappErrDeliveryFailed =>
      'Kami tidak dapat menghantar kod WhatsApp ke nombor itu. Semak nombor dan cuba lagi.';

  @override
  String get whatsappErrWrongCode =>
      'Kod itu tidak betul. Semak WhatsApp dan cuba lagi.';

  @override
  String get alertCategoryUpdateDeclined => 'Kemas kini OSRA Kids';

  @override
  String get alertTitleUpdateDeclined => 'Kemas kini OSRA Kids tidak dipasang';

  @override
  String get alertTitleUpdateOverdue => 'OSRA Kids masih versi lama';

  @override
  String alertBodyUpdateDeclined(String childName) {
    return '$childName tidak memasang kemas kini OSRA Kids. Telefonnya kekal pada versi lama sehingga kemas kini dipasang.';
  }

  @override
  String alertBodyUpdateOverdue(String childName) {
    return 'Telefon $childName menggunakan OSRA Kids versi lama. Versi lama terus melindungi buat masa ini.';
  }

  @override
  String alertTitleUpdateBlocked(String child) {
    return 'OSRA Kids perlu dikemas kini pada telefon $child';
  }

  @override
  String get alertTitleUpdateBlockedGeneric =>
      'OSRA Kids perlu dikemas kini pada telefon anak anda';

  @override
  String get alertBodyUpdateBlocked =>
      'Telefon tidak dapat mengemas kini OSRA Kids secara automatik. Buka OSRA Kids pada telefon itu dan ikut arahan kemas kini.';

  @override
  String alertBodyUpdateBlockedVersioned(String build) {
    return 'Telefon tidak dapat memasang OSRA Kids versi $build dengan sendirinya. Buka OSRA Kids pada telefon itu dan ketik Teruskan pemasangan.';
  }

  @override
  String get alertBodyUpdateNotificationsBlocked =>
      'Pemberitahuan OSRA Kids dimatikan pada telefon itu. Buka OSRA Kids di situ untuk meneruskan kemas kini.';

  @override
  String alertBodyUpdateNotificationsBlockedVersioned(String build) {
    return 'Pemberitahuan OSRA Kids dimatikan pada telefon itu, jadi versi $build sedang menunggu. Buka OSRA Kids di situ dan ketik Teruskan pemasangan.';
  }

  @override
  String get alertBodyUpdateVerificationRefused =>
      'Android menyekat kemas kini OSRA Kids semasa pengesahan. Buka OSRA Kids pada telefon itu untuk menyemak kemas kini.';

  @override
  String get playProtectPairingCardTitle => 'Jika Google Play Protect muncul';

  @override
  String get playProtectPairingCardBody =>
      'Google menyemak apl yang dipasang di luar Play Store. OSRA Kids selamat; ketik \"Pasang juga\" semasa pemasangan atau kemas kini.';

  @override
  String playProtectUpdateWaitingTitle(String childName) {
    return 'Kemas kini memerlukan satu ketikan pada telefon $childName';
  }

  @override
  String get playProtectUpdateGuideBody =>
      'Google menyemak apl yang dipasang di luar Play Store. OSRA Kids selamat; ketik \"Pasang juga\".';

  @override
  String playProtectCurrentVersion(String version) {
    return 'Pada telefon: #$version';
  }

  @override
  String playProtectReadyVersion(String version) {
    return 'Sedia: #$version';
  }

  @override
  String get playProtectStepScan => 'Google Play Protect mengimbas kemas kini';

  @override
  String get playProtectStepInstallAnyway => 'Ketik \"Pasang juga\"';

  @override
  String get playProtectStepDone => 'Kemas kini selesai secara automatik';

  @override
  String get playProtectAnimScan => 'Imbasan Play Protect';

  @override
  String get playProtectAnimInstallAnyway => 'Pasang juga';

  @override
  String get playProtectAnimDone => 'Dikemas kini';

  @override
  String get alertTitleUnlockedByParentPin => 'Dibuka dengan PIN ibu bapa';

  @override
  String alertBodyUnlockedByParentPin(String device) {
    return '$device telah dibuka dengan PIN ibu bapa. Jika bukan ibu bapa yang melakukannya, tukar PIN itu.';
  }

  @override
  String get alertTitleParentPinSet => 'PIN ibu bapa telah ditetapkan';

  @override
  String alertBodyParentPinSet(String childName) {
    return 'PIN ibu bapa telah ditetapkan dalam OSRA Kids pada telefon $childName. Jika bukan ibu bapa yang melakukannya, tukar PIN itu.';
  }

  @override
  String get alertTitleUnpairedByParentPin => 'Telefon terputus sambungan';

  @override
  String alertBodyUnpairedByParentPin(String childName) {
    return 'Telefon $childName telah diputuskan sambungan. Kunci, Dering dan amaran tidak akan sampai sehingga anda menyambungkannya semula.';
  }

  @override
  String socialAppSecondCopy(String app) {
    return '$app (salinan kedua)';
  }

  @override
  String get setupRoutineTitle => 'Rutin harian';

  @override
  String setupRoutineBody(String child) {
    return 'Pilih apa yang sesuai untuk $child. Anda boleh menukarnya pada bila-bila masa.';
  }

  @override
  String get setupRoutineDailyLimit => 'Masa skrin harian';

  @override
  String get setupRoutineSkip => 'Langkau buat masa ini';

  @override
  String setupRoutineCardTitle(String child) {
    return 'Sediakan rutin $child';
  }

  @override
  String get setupRoutineCardBody =>
      'Belum ada had masa skrin, waktu tidur atau waktu sekolah lagi.';

  @override
  String get setupRoutineCardAction => 'Sediakan';

  @override
  String get consentDeclaredByParent => 'Diakui oleh ibu bapa';

  @override
  String get screenTimeOpenDesc => 'Had, masa tambahan dan penggunaan hari ini';

  @override
  String get stAddTimeHeader => 'Tambah masa · hari ini sahaja';

  @override
  String get stEveryWeekHeader => 'Setiap minggu';

  @override
  String stHoursMinutes(String hours, String minutes) {
    return '$hours $minutes';
  }

  @override
  String get stIphoneNotYet =>
      'Belum tersedia pada iPhone: masa digunakan dan had harian hanya berfungsi pada telefon Android.';

  @override
  String stLeftToday(String left) {
    return '$left berbaki hari ini';
  }

  @override
  String stLess(String label) {
    return 'Kurangkan masa untuk $label';
  }

  @override
  String get stLoadFailed => 'Tidak dapat memuatkan masa skrin.';

  @override
  String stMore(String label) {
    return 'Tambah masa untuk $label';
  }

  @override
  String get stNeverCounted => 'Sentiasa dibenarkan';

  @override
  String stNeverCountedCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count apl sentiasa dibenarkan',
      one: '1 apl sentiasa dibenarkan',
    );
    return '$_temp0';
  }

  @override
  String get stNeverCountedNone => 'Belum ada apl yang sentiasa dibenarkan';

  @override
  String get stNoLimit => 'Tiada had';

  @override
  String get stNoLimitSet => 'Tiada had harian ditetapkan';

  @override
  String get stNoUseYet => 'Tiada penggunaan apl dilaporkan hari ini lagi';

  @override
  String stOverLimit(String over) {
    return '$over melebihi had hari ini';
  }

  @override
  String get stRestOfTodayHint =>
      'Waktu tidur dan apl yang disekat masih terpakai.';

  @override
  String get stRestOfTodayHold => 'Membuang had untuk baki hari ini';

  @override
  String get stRestOfTodayLabel => 'Buang had masa skrin untuk baki hari ini';

  @override
  String get stSameAsSchoolDays => 'Sama seperti hari persekolahan';

  @override
  String get stSaveFailed => 'Tidak dapat menyimpan had.';

  @override
  String get stSaved =>
      'Disimpan. Telefon akan menerima had ini semasa semakan seterusnya.';

  @override
  String get stSchoolDays => 'Hari persekolahan';

  @override
  String stUsedOf(String used, String limit) {
    return '$used digunakan daripada $limit';
  }

  @override
  String stUsedToday(String used) {
    return '$used digunakan hari ini';
  }

  @override
  String get stView => 'Lihat';

  @override
  String get stWeekend => 'Hujung minggu';

  @override
  String get stWhereTimeWent => 'Ke mana masa hari ini digunakan';

  @override
  String get aboutDeviceMenu => 'Perihal peranti ini';

  @override
  String get aboutDeviceRowApp => 'Aplikasi OSRA';

  @override
  String get aboutDeviceRowVersion => 'Versi';

  @override
  String get aboutDeviceRowEdition => 'Edisi';

  @override
  String get aboutDeviceEditionFull => 'Penuh';

  @override
  String get aboutDeviceEditionStore => 'Kedai';

  @override
  String get aboutDeviceRowSystem => 'Sistem';

  @override
  String aboutDeviceAppUpdated(String date) {
    return 'Aplikasi dikemas kini $date';
  }

  @override
  String get aboutDeviceNotReported =>
      'Belum dilaporkan. Ia akan dipaparkan selepas peranti ini bersambung semula.';

  @override
  String get aboutDeviceAppKids => 'OSRA Kids';

  @override
  String get alertTitleNotificationsOff => 'Pemberitahuan OSRA Kids dimatikan';

  @override
  String get alertBodyNotificationsOff =>
      'OSRA Kids tidak dapat memaparkan notisnya pada telefon anak anda kerana pemberitahuannya dimatikan. Pada telefon itu, buka OSRA Kids dan hidupkannya.';

  @override
  String get alertTitlePreciseLocationOff => 'Lokasi tepat dimatikan';

  @override
  String alertBodyPreciseLocationOff(String childName) {
    return 'Telefon $childName kini hanya berkongsi lokasi anggaran. Anda mungkin tidak menerima amaran apabila $childName tiba atau keluar. Pada telefon itu, hidupkan lokasi tepat untuk OSRA Kids.';
  }

  @override
  String get alertTitleBatteryExemptionLost =>
      'Tetapan bateri memerlukan perhatian';

  @override
  String get alertBodyBatteryExemptionLost =>
      'Telefon ini tidak membenarkan OSRA Kids berjalan di latar belakang, jadi perlindungan mungkin terhenti. Pada telefon itu, buka OSRA Kids dan tetapkan bateri kepada \"Tiada sekatan\".';

  @override
  String get alertBodyBatteryExemptionLostSteps =>
      'OSRA Kids tidak dapat terus berjalan di latar belakang pada telefon ini, jadi perlindungan mungkin terhenti. Pada telefon itu, buka OSRA Kids, ketik Selesaikan persediaan dan masukkan PIN ibu bapa anda. Apl akan menunjukkan langkah-langkahnya.';

  @override
  String get alertTitleBatterySettingOpened =>
      'Tetapan bateri OSRA telah dibuka';

  @override
  String get alertBodyBatterySettingOpened =>
      'PIN ibu bapa telah digunakan pada peranti anak anda untuk menukar tetapan bateri OSRA. Pentadbir peranti, yang melindungi OSRA daripada dialih keluar, dimatikan sehingga langkah terakhir selesai. Jika bukan anda atau ibu bapa lain yang melakukannya, semak peranti itu.';

  @override
  String get alertBodyBatterySettingOpenedAdminOn =>
      'PIN ibu bapa telah digunakan pada peranti anak anda untuk menukar tetapan bateri OSRA. Pentadbir peranti sudah dihidupkan semula. Jika bukan anda atau ibu bapa lain yang melakukannya, semak peranti itu.';

  @override
  String get alertTitlePermissionMissing =>
      'Ada kebenaran yang belum diberikan';

  @override
  String alertBodyPermissionMissing(String childName, String steps) {
    return 'OSRA memerlukan ini pada telefon $childName: $steps. Buka OSRA Kids pada telefon tersebut untuk membenarkannya.';
  }

  @override
  String get alertTitlePhoneBlockedScreen => 'Telefon menyekat skrin OSRA';

  @override
  String get alertBodyPhoneBlockedScreen =>
      'Telefon anak anda menghalang skrin OSRA daripada dibuka, jadi OSRA menutupi skrin dengan cara lain. Pada telefon tersebut, buka tetapan OSRA Kids dan benarkan \"Papar tetingkap timbul semasa berjalan di latar belakang\".';

  @override
  String get alertTitleDeviceReplaced => 'Sebuah peranti disambungkan semula';

  @override
  String get alertTitleComputerPartNotStarted =>
      'Sebahagian OSRA tidak dapat dimulakan pada komputer';

  @override
  String get alertBodyComputerPartNotStarted =>
      'Sebahagian OSRA tidak dapat dimulakan pada komputer. Jika kunci atau had sedang aktif dan keadaan ini berterusan, OSRA akan mengunci komputer supaya kekal dilindungi.';

  @override
  String get alertTitleComputerLocked => 'OSRA telah mengunci komputer';

  @override
  String get alertBodyComputerLocked =>
      'Sebahagian OSRA berhenti berjalan pada komputer semasa kunci atau had sedang aktif, jadi OSRA mengunci komputer. Ini boleh berlaku dengan sendirinya atau jika seseorang menutupnya.';

  @override
  String get alertTitleRestrictionNotSaved =>
      'Kunci atau had tidak dapat disimpan pada komputer';

  @override
  String get alertBodyRestrictionNotSaved =>
      'OSRA tidak dapat menyimpan kunci atau had semasa pada komputer. Kunci atau had itu masih digunakan, dan OSRA terus cuba menyimpannya.';

  @override
  String get changePasswordMenu => 'Tukar kata laluan';

  @override
  String get cpIntro =>
      'Menukar kata laluan akan melog keluar anda daripada semua peranti lain. Telefon ini kekal log masuk.';

  @override
  String get cpCurrent => 'Kata laluan semasa';

  @override
  String get cpNew => 'Kata laluan baharu';

  @override
  String get cpNewHint => 'Gunakan sekurang-kurangnya 12 aksara.';

  @override
  String get cpConfirm => 'Taip semula kata laluan baharu';

  @override
  String get cpCode => 'Kod pengesah atau kod pemulihan';

  @override
  String get cpCodeHint =>
      'Pengesahan dua langkah dihidupkan, jadi kod juga diperlukan.';

  @override
  String get cpBusy => 'Menukar…';

  @override
  String get cpMismatch => 'Dua kata laluan baharu itu tidak sepadan.';

  @override
  String get cpWrongCurrent => 'Kata laluan semasa anda tidak betul.';

  @override
  String get cpCodeNeeded =>
      'Masukkan kod semasa daripada apl pengesah anda, atau kod pemulihan yang belum digunakan.';

  @override
  String get cpSame =>
      'Pilih kata laluan yang berbeza daripada kata laluan semasa.';

  @override
  String get cpRateLimited =>
      'Terlalu banyak percubaan. Tunggu beberapa minit, kemudian cuba lagi.';

  @override
  String get cpFailed =>
      'Kata laluan anda tidak ditukar. Semak sambungan anda dan cuba lagi.';

  @override
  String get cpDone =>
      'Kata laluan ditukar. Peranti anda yang lain telah dilog keluar.';

  @override
  String get cpRecoveryCodeNeeded =>
      'Kod log masuk anda dihantar ke nombor telefon anda, dan tiada kod dihantar untuk penukaran kata laluan. Masukkan salah satu kod pemulihan anda. Jika sudah habis, buka Pengesahan dua langkah dan cipta kod pemulihan baharu dahulu.';

  @override
  String get coachSectionHeading => 'Cara membincangkan perkara ini';

  @override
  String get helpEmergencyUnknown => 'hubungi nombor kecemasan di negara anda';

  @override
  String helpEmergencyWithNumber(String dial) {
    return 'hubungi perkhidmatan kecemasan di $dial';
  }

  @override
  String get helpCrisisUnknown =>
      'hubungi talian bantuan krisis di negara anda';

  @override
  String helpCrisisWithNumber(String dial) {
    return 'hubungi talian bantuan krisis di $dial';
  }

  @override
  String get helpChildProtectionUnknown =>
      'hubungi perkhidmatan perlindungan kanak-kanak di negara anda';

  @override
  String helpChildProtectionWithNumber(String dial) {
    return 'hubungi talian perlindungan kanak-kanak di $dial';
  }

  @override
  String get helpStepQaCrisis => 'kemudian pilih pilihan 4';

  @override
  String get helpHoursOpen24h => '(dibuka 24 jam)';

  @override
  String get helpHoursAeCrisis =>
      '(dibuka setiap hari 08:00–20:00; pada bulan Ramadan 12:00 hingga tengah malam)';

  @override
  String get helpHoursSaChildProtection => '(dibuka setiap hari 07:00–23:00)';

  @override
  String get helpHoursSaCrisis => '(dibuka 08:00–20:00; Sabtu 13:00–20:00)';

  @override
  String get helpHoursQaCrisis => '(dibuka Sabtu hingga Khamis 08:00–18:00)';

  @override
  String get helpHoursJoChildProtection =>
      '(dibuka Ahad hingga Khamis 08:00–20:00, Jumaat dan Sabtu 09:00–17:00)';

  @override
  String get helpHoursGbChildProtection =>
      '(dibuka Isnin hingga Jumaat 10:00–16:00)';

  @override
  String get coachSelfHarmTitle =>
      'Jika anak anda mungkin mencederakan diri sendiri';

  @override
  String coachSelfHarmBody(String crisis, String emergency) {
    return 'Ambil serius setiap tanda — sebutan tentang mencederakan diri jarang sekali \"sekadar mencari perhatian\". Bertenang, pilih masa yang tenang, dan tanya secara terus terang: \"Adakah kamu terfikir untuk mencederakan diri sendiri?\" Bertanya secara terbuka tidak menanamkan idea itu; sebaliknya menunjukkan anak anda boleh bercakap dengan anda. Percayai mereka, ambil serius perasaannya, dan dapatkan bantuan profesional kesihatan mental secepat mungkin. Dalam situasi krisis, $crisis. Jika ada bahaya segera, $emergency.';
  }

  @override
  String get coachSelfHarmTip1 =>
      'Bertenang dan pilih masa yang tenang serta privasi.';

  @override
  String get coachSelfHarmTip2 =>
      'Tanya secara terus terang — soalan terbuka menggalakkan kejujuran.';

  @override
  String get coachSelfHarmTip3 =>
      'Dengar tanpa menghakimi atau memperkecilkan perasaannya.';

  @override
  String coachSelfHarmTip4(String emergency) {
    return 'Jika ada bahaya segera, kekal bersama anak anda dan $emergency.';
  }

  @override
  String get coachSelfHarmTip5 =>
      'Buat susulan dengan kaunselor atau doktor dalam beberapa hari, bukan berminggu-minggu.';

  @override
  String get coachGroomingTitle =>
      'Apabila orang dewasa mungkin cuba memujuk atau memperdaya anak anda';

  @override
  String coachGroomingBody(String childProtection, String emergency) {
    return 'Pemangsa dalam talian membina kepercayaan secara perlahan: pujian, hadiah, \"gurauan\", kemudian rahsia dan memindahkan sembang ke saluran peribadi. Anak anda ialah mangsa, bukan pihak yang bersalah — jangan sekali-kali menyalahkannya atas hubungan itu. Simpan bukti: ambil tangkap layar dan jangan padam perbualan. Laporkan dan sekat akaun tersebut; jika terdapat ugutan atau permintaan berunsur seksual, $childProtection atau hubungi polis. Jika ada bahaya segera, $emergency.';
  }

  @override
  String get coachGroomingTip1 =>
      'Tenangkan anak anda: \"Kamu tidak bersalah — saya lega kamu memberitahu saya.\"';

  @override
  String get coachGroomingTip2 =>
      'Simpan tangkap layar; jangan padam sembang atau menyekat sebelum bukti disimpan.';

  @override
  String get coachGroomingTip3 =>
      'Laporkan akaun tersebut kepada platform dan sekatnya.';

  @override
  String get coachGroomingTip4 =>
      'Berwaspada terhadap sikap berahsia, hadiah, dan ajakan berpindah ke apl peribadi.';

  @override
  String coachGroomingTip5(String childProtection, String emergency) {
    return 'Jika ada permintaan berunsur seksual atau ugutan, $childProtection atau hubungi polis. Jika ada bahaya segera, $emergency.';
  }

  @override
  String get coachCyberbullyingTitle => 'Jika anak anda dibuli dalam talian';

  @override
  String get coachCyberbullyingBody =>
      'Dengar dahulu. Merampas telefon sebagai tindakan pertama hanya menghukum anak dan menutup ruang perbualan — buli bukan salah mereka. Biarkan anak menceritakan segalanya, catat apa yang berlaku bersama tarikh dan tangkap layar, kemudian sekat dan laporkan pembuli bersama-sama. Jika rakan sekolah terlibat, hubungi pihak sekolah; ugutan berterusan perlu dilaporkan kepada platform dan, jika serius, kepada polis.';

  @override
  String get coachCyberbullyingTip1 =>
      'Dengar tanpa menyampuk; ucapkan terima kasih kerana memberitahu anda.';

  @override
  String get coachCyberbullyingTip2 =>
      'Jangan rampas perantinya sebagai langkah pertama — ia membuatkannya lebih terasing.';

  @override
  String get coachCyberbullyingTip3 =>
      'Dokumentasikan semuanya: tangkap layar, tarikh, nama pengguna.';

  @override
  String get coachCyberbullyingTip4 =>
      'Sekat dan laporkan pembuli pada platform tersebut.';

  @override
  String get coachCyberbullyingTip5 =>
      'Libatkan pihak sekolah apabila rakan sekelas turut terlibat.';

  @override
  String get coachCyberbullyingOutboundTitle =>
      'Jika anak anda menghantar mesej yang menyakitkan hati';

  @override
  String get coachCyberbullyingOutboundBody =>
      'Mulakan dengan bertanya, bukan menuduh. Mesej boleh kelihatan lebih buruk di luar konteks: mungkin gurauan sesama kawan, balasan kerana disakiti dahulu, atau benar-benar tidak baik. Baca sembang bersama dan biarkan anak menjelaskan apa yang berlaku sebelumnya. Jika kata-kata itu memang bertujuan menyakitkan, nyatakan dengan jelas ia tidak wajar, bantu anak memahami perasaan pihak lain, dan persetujui cara membetulkannya: memohon maaf, memadam mesej, atau berehat sebentar daripada sembang itu. Merampas telefon sebagai langkah pertama mengajar menyembunyikan, bukan kebaikan.';

  @override
  String get coachCyberbullyingOutboundTip1 =>
      'Pilih masa yang tenang dan privasi; jangan menegurnya di hadapan orang lain.';

  @override
  String get coachCyberbullyingOutboundTip2 =>
      'Tanya apa yang berlaku sebelum mesej itu dan dengar keseluruhan cerita.';

  @override
  String get coachCyberbullyingOutboundTip3 =>
      'Tegur kelakuannya, bukan melabel anak: \"mesej itu menyakitkan\", bukan \"kamu pembuli\".';

  @override
  String get coachCyberbullyingOutboundTip4 =>
      'Bantu anak membetulkannya: memohon maaf, memadam mesej, atau keluar sementara daripada kumpulan.';

  @override
  String get coachCyberbullyingOutboundTip5 =>
      'Jika ia berterusan atau melibatkan rakan sekelas, berbincang dengan pihak sekolah.';

  @override
  String get coachCyberbullyingUnknownTitle =>
      'Mesej menyakitkan hati dalam sembang anak anda';

  @override
  String get coachCyberbullyingUnknownBody =>
      'OSRA tidak dapat mengesahkan siapa yang menulis mesej ini, jadi jangan membuat andaian. Buka sembang bersama anak anda dan tanya apa yang berlaku. Jika anak anda menerimanya, dengar dahulu dan ingatkan ia bukan salahnya; simpan tangkap layar, kemudian sekat dan laporkan bersama. Jika anak anda menulisnya, tanya apa puncanya, nyatakan dengan jelas kata-kata menyakitkan tidak wajar, dan bantu dia membetulkannya. Walau apa pun keadaannya, bertenang: merampas telefon sebagai langkah pertama menutup ruang perbualan.';

  @override
  String get coachCyberbullyingUnknownTip1 =>
      'Lihat sembang bersama-sama sebelum membuat sebarang keputusan.';

  @override
  String get coachCyberbullyingUnknownTip2 =>
      'Tanya soalan terbuka: \"Apa yang sedang berlaku di sini?\"';

  @override
  String get coachCyberbullyingUnknownTip3 =>
      'Jika dia menerimanya: dengar, simpan tangkap layar, kemudian sekat dan laporkan.';

  @override
  String get coachCyberbullyingUnknownTip4 =>
      'Jika dia menghantarnya: tegur kelakuannya, bukan melabel anak, dan bantu dia membetulkannya.';

  @override
  String get coachCyberbullyingUnknownTip5 =>
      'Libatkan pihak sekolah apabila rakan sekelas turut terlibat.';

  @override
  String get coachSexualContentTitle => 'Berbincang tentang kandungan seksual';

  @override
  String get coachSexualContentBody =>
      'Jawab dengan jujur mengikut usia — kanak-kanak yang mendapat jawapan di rumah kurang mencari di internet. Bincangkan perkara ini sebagai keselamatan, bukan rasa malu: tubuh mereka, privasi mereka, dan tidak sesekali berkongsi gambar diri sendiri. Jika anak menerima sesuatu yang tidak diingini, bertenang dan fokus kepada penghantarnya serta cara menyekatnya, bukan menghukum anak kerana melihatnya.';

  @override
  String get coachSexualContentTip1 =>
      'Gunakan perkataan yang tepat dan tenang — rasa malu membuat anak berdiam diri.';

  @override
  String get coachSexualContentTip2 =>
      'Jelaskan bahawa gambar peribadi tidak boleh dihantar atau diminta sama sekali.';

  @override
  String get coachSexualContentTip3 =>
      'Persetujui peraturan tanpa dimarahi apabila anak melaporkan mesej pelik.';

  @override
  String get coachSexualContentTip4 =>
      'Semak tetapan privasi dan sekat kenalan tidak dikenali bersama-sama.';

  @override
  String get coachViolenceTitle =>
      'Jika anak anda melihat atau berkongsi kandungan ganas';

  @override
  String get coachViolenceBody =>
      'Bersikap ingin tahu, bukan marah. Tanya apa yang dilihat dan bagaimana perasaannya; menonton kandungan ganas secara berulang atau teruja adalah tanda yang perlu difahami, bukan sekadar disekat. Jelaskan perbezaan antara fiksyen dan bahaya sebenar, tetapkan jangkaan yang jelas, dan berbincang dengan pihak sekolah jika melibatkan rakan sekelas atau pergaduhan.';

  @override
  String get coachViolenceTip1 =>
      'Tanya apa yang dilihat sebelum bertindak balas.';

  @override
  String get coachViolenceTip2 =>
      'Namakan perasaannya — takut, teruja, ingin tahu.';

  @override
  String get coachViolenceTip3 =>
      'Tetapkan peraturan yang jelas tentang berkongsi bahan ganas.';

  @override
  String get coachViolenceTip4 =>
      'Libatkan pihak sekolah jika kanak-kanak lain turut terlibat.';

  @override
  String get coachHateSpeechTitle =>
      'Apabila anak anda berdepan dengan ucapan kebencian';

  @override
  String get coachHateSpeechBody =>
      'Jadikan kata-kata hinaan dan meme kebencian sebagai peluang mendidik, tidak kira siapa sasarannya. Tanya apa maksud perkataan itu pada pandangan mereka dan siapa yang tersakiti, lalu jelaskan nilai keluarga anda dengan bahasa mudah. Kanak-kanak sering mengulang perkara yang mengundang tawa dalam talian — puji mereka apabila berani mempersoalkannya, dan semak semula komuniti yang mereka sertai.';

  @override
  String get coachHateSpeechTip1 =>
      'Tanya dahulu apa maksud perkataan itu pada pandangan mereka.';

  @override
  String get coachHateSpeechTip2 =>
      'Jelaskan kesannya: manusia sebenar tersakiti oleh \"gurauan\".';

  @override
  String get coachHateSpeechTip3 =>
      'Nyatakan nilai keluarga anda dengan jelas dan konsisten.';

  @override
  String get coachHateSpeechTip4 =>
      'Semak kumpulan dan saluran yang mereka ikuti.';

  @override
  String get coachSocialConcernTitle =>
      'Mesej yang membimbangkan — cara bertindak';

  @override
  String get coachSocialConcernBody =>
      'Mulakan dengan sikap ingin tahu, bukan tuduhan. Pilih masa yang tenang, nyatakan apa yang anda perhatikan tanpa memetiknya perkataan demi perkataan, dan tanya soalan terbuka: \"Bagaimana kamu kenal orang ini?\" Perbualan ringkas yang berkala lebih berkesan daripada satu konfrontasi besar.';

  @override
  String get coachSocialConcernTip1 =>
      'Pilih masa yang tenang, bukan ketika sedang marah.';

  @override
  String get coachSocialConcernTip2 =>
      'Nyatakan apa yang anda perhatikan, bukan menghukum kawan-kawannya.';

  @override
  String get coachSocialConcernTip3 =>
      'Tanya soalan terbuka dan biarkan anak menghabiskan ceritanya.';

  @override
  String get coachSocialConcernTip4 =>
      'Terus bertanya khabar secara berkala — perbualan kecil lebih berkesan daripada syarahan panjang.';

  @override
  String get coachScreenTimeTitle => 'Mempersetujui had masa skrin bersama';

  @override
  String get coachScreenTimeBody =>
      'Jadikan had masa sebagai kerjasama, bukan hukuman: had melindungi tidur, kerja sekolah dan masa keluarga — bukan penilaian buruk terhadap apl kegemaran anak anda. Persetujui peraturan bersama, tulis dengan jelas, dan tunjukkan teladan sendiri. Apabila had dicapai, tawarkan pilihan (\"kerja sekolah dahulu, kemudian permainan?\") daripada menamatkan secara mengejut, dan gunakan minit tambahan sebagai galakan, bukan ganjaran tawar-menawar.';

  @override
  String get coachScreenTimeTip1 =>
      'Tetapkan had bersama anak anda, bukan sekadar untuk mereka.';

  @override
  String get coachScreenTimeTip2 =>
      'Jelaskan sebabnya: tidur, sekolah, emosi, masa keluarga.';

  @override
  String get coachScreenTimeTip3 =>
      'Beri peringatan sebelum masa tamat — gangguan mengejut mencetuskan konflik.';

  @override
  String get coachScreenTimeTip4 =>
      'Tunjukkan tabiat sihat melalui penggunaan skrin anda sendiri.';

  @override
  String get coachScreenTimeTip5 =>
      'Semak semula had masa bersama setiap beberapa minggu.';

  @override
  String get coachGamingChatTitle => 'Kekal selamat dalam sembang permainan';

  @override
  String get coachGamingChatBody =>
      'Permainan bersifat sosial — rakan sepasukan cepat menjadi \"kawan\", dan bukan semuanya kanak-kanak. Bincangkan peraturan yang sama seperti di mana-mana dalam talian: tiada maklumat peribadi, tidak berpindah ke sembang peribadi dengan orang asing, dan berhati-hati terhadap sesiapa yang menawarkan hadiah atau cheat. Bermain bersama sekali-sekala; menjadi rakan permainan mengekalkan perbualan sentiasa terbuka.';

  @override
  String get coachGamingChatTip1 =>
      'Tanya dengan siapa mereka bermain dan bagaimana mereka berkenalan.';

  @override
  String get coachGamingChatTip2 =>
      'Persetujui: tiada nama sebenar, alamat, sekolah atau gambar dalam sembang.';

  @override
  String get coachGamingChatTip3 =>
      'Anggap tawaran hadiah dan pautan cheat sebagai tanda amaran.';

  @override
  String get coachGamingChatTip4 =>
      'Sertai permainan bersama mereka sekali-sekala.';

  @override
  String get coachDefaultTitle => 'Perbualan pertama yang tenang';

  @override
  String get coachDefaultBody =>
      'Walau apa pun punca amaran itu, perbualan pertama menentukan suasananya. Bertenang, berterus terang bahawa anda menjaga keselamatan mereka, dan tanya soalan terbuka tentang perasaan mereka serta apa yang berlaku. Matlamatnya ialah anak yang sanggup berkongsi cerita dengan anda — bukan anak yang lebih pandai menyembunyikannya.';

  @override
  String get coachDefaultTip1 =>
      'Tarik nafas sebelum bermula — ketenangan itu mudah berjangkit.';

  @override
  String get coachDefaultTip2 =>
      'Nyatakan mengapa anda mengambil berat, bukan sekadar peraturannya.';

  @override
  String get coachDefaultTip3 =>
      'Tanya soalan terbuka: apa yang berlaku, bagaimana perasaan kamu.';

  @override
  String get coachDefaultTip4 =>
      'Akhiri dengan rancangan yang anda persetujui bersama.';

  @override
  String languageAlwaysOn(String name) {
    return '$name sentiasa diaktifkan.';
  }

  @override
  String get p01PreviewChild1Name => 'Layla';

  @override
  String get p01PreviewChild1Initial => 'L';

  @override
  String get p01PreviewChild2Name => 'Omar';

  @override
  String get p01PreviewChild2Initial => 'O';

  @override
  String get p01PreviewChild3Name => 'Maya';

  @override
  String get p01PreviewChild3Initial => 'M';

  @override
  String get p01PreviewChild4Name => 'Zaid';

  @override
  String get p01PreviewChild4Initial => 'Z';

  @override
  String get notificationChannelAlertsName => 'Amaran OSRA';

  @override
  String get notificationChannelAlertsDesc =>
      'Amaran kunci skrin, masa skrin dan keselamatan daripada keluarga anda';

  @override
  String get notificationChannelQuietName => 'Amaran senyap OSRA';

  @override
  String get notificationChannelQuietDesc =>
      'Amaran yang anda pilih untuk diterima secara senyap';

  @override
  String get privacyCopyEmailSubject => 'Permintaan salinan data';

  @override
  String get tzCityUtc => 'UTC';

  @override
  String get tzCityDubai => 'Dubai';

  @override
  String get tzCityRiyadh => 'Riyadh';

  @override
  String get tzCityKuwait => 'Kuwait';

  @override
  String get tzCityDoha => 'Doha';

  @override
  String get tzCityManama => 'Manama';

  @override
  String get tzCityMuscat => 'Muscat';

  @override
  String get tzCityAmman => 'Amman';

  @override
  String get tzCityCairo => 'Kaherah';

  @override
  String get tzCityLondon => 'London';

  @override
  String get tzCityBerlin => 'Berlin';

  @override
  String get tzCityParis => 'Paris';

  @override
  String get tzCityIstanbul => 'Istanbul';

  @override
  String get tzCityKarachi => 'Karachi';

  @override
  String get tzCityMumbai => 'Mumbai';

  @override
  String get tzCityJakarta => 'Jakarta';

  @override
  String get tzCityKualaLumpur => 'Kuala Lumpur';

  @override
  String get tzCitySingapore => 'Singapura';

  @override
  String get tzCityTokyo => 'Tokyo';

  @override
  String get tzCityNewYork => 'New York';

  @override
  String get tzCityChicago => 'Chicago';

  @override
  String get tzCityLosAngeles => 'Los Angeles';

  @override
  String get tzCityBuenosAires => 'Buenos Aires';

  @override
  String socialAlertContentCountTitle(int count, String app) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Kandungan membimbangkan di $app',
      one: 'Kandungan membimbangkan di $app',
    );
    return '$_temp0';
  }

  @override
  String socialAlertMoreContentPush(int count, String child, String app) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Lagi kandungan membimbangkan untuk $child di $app ($count)',
      one: 'Lagi kandungan membimbangkan untuk $child di $app',
    );
    return '$_temp0';
  }

  @override
  String socialAlertLatestContentAt(String time) {
    return 'Terkini $time';
  }

  @override
  String get socialContextFlaggedContentLabel => 'Kandungan dibenderakan';

  @override
  String get alertCategoryHelplineVisit => 'Perkhidmatan bantuan dan krisis';

  @override
  String get alertTitleHelplineVisit =>
      'Sambungan ke perkhidmatan bantuan atau krisis';

  @override
  String alertBodyHelplineVisit(String service) {
    return 'Peranti ini cuba menyambung ke $service. Ini boleh berlaku di latar belakang, walaupun tiada sesiapa membuka halaman itu. Perkhidmatan ini sentiasa boleh diakses.';
  }

  @override
  String get alertBodyHelplineVisitNoName =>
      'Peranti ini cuba menyambung ke perkhidmatan bantuan atau krisis. Ini boleh berlaku di latar belakang, walaupun tiada sesiapa membuka halaman itu. Perkhidmatan ini sentiasa boleh diakses.';

  @override
  String get usageArchiveTailLabel => 'Sebelum kemas kini zon masa';

  @override
  String get setupMonitoringInAppSearchOnNote =>
      'Aktif untuk profil ini. Anda boleh menukarnya pada bila-bila masa dalam Pemantauan sosial.';

  @override
  String get setupMonitoringInAppSearchOffNote =>
      'Dimatikan untuk profil ini. Anda boleh menukarnya pada bila-bila masa dalam Pemantauan sosial.';

  @override
  String get setupMonitoringInAppSearchLoading => 'Menyemak tetapan semasa…';

  @override
  String get setupMonitoringInAppSearchLoadFailed =>
      'Tidak dapat memuatkan tetapan carian semasa.';

  @override
  String get planTitle => 'Pelan keluarga';

  @override
  String get planIntro =>
      'Satu pelan meliputi semua anak dan peranti dalam keluarga anda.';

  @override
  String get planActive => 'Pelan keluarga anda aktif.';

  @override
  String planRenewsOn(String date) {
    return 'Diperbaharui pada $date';
  }

  @override
  String planEndsOn(String date) {
    return 'Tamat pada $date';
  }

  @override
  String get planAppStoreName => 'App Store';

  @override
  String planGrace(String store) {
    return 'Pembayaran terakhir anda tidak berjaya. Kemas kini kaedah pembayaran di $store segera, atau OSRA akan dijeda dan berhenti melindungi peranti anak anda.';
  }

  @override
  String get planGraceCoParent =>
      'Pembayaran terakhir untuk pelan keluarga anda tidak berjaya. Minta pemilik keluarga mengemas kini kaedah pembayaran segera, atau OSRA akan dijeda dan berhenti melindungi peranti anak anda.';

  @override
  String planOnHold(String store) {
    return 'OSRA dijeda kerana pembayaran anda tidak berjaya. Peranti anak anda tidak dilindungi. Kemas kini kaedah pembayaran di $store untuk bermula semula. Peranti kekal dipasangkan.';
  }

  @override
  String get planOnHoldCoParent =>
      'OSRA dijeda kerana pembayaran tidak berjaya. Peranti anak anda tidak dilindungi. Minta pemilik keluarga mengemas kini kaedah pembayaran. Peranti kekal dipasangkan.';

  @override
  String planPaused(String store) {
    return 'OSRA dijeda kerana langganan dijeda di $store. Peranti anak anda tidak dilindungi. Sambung semula langganan di sana untuk bermula semula.';
  }

  @override
  String get planPausedCoParent =>
      'OSRA dijeda kerana langganan dijeda. Peranti anak anda tidak dilindungi. Minta pemilik keluarga menyambungnya semula.';

  @override
  String planPending(String store) {
    return 'Pembayaran anda masih diproses oleh $store. Pelan bermula apabila pembayaran berjaya.';
  }

  @override
  String planEnding(String date) {
    return 'Pelan keluarga anda tamat pada $date. Selepas itu, OSRA berhenti melindungi peranti anak anda.';
  }

  @override
  String get planEnded =>
      'Pelan keluarga anda telah tamat. Peranti anak anda tidak dilindungi.';

  @override
  String get planNone => 'Keluarga anda belum mempunyai pelan.';

  @override
  String get planUnknown =>
      'Versi aplikasi ini tidak dapat memaparkan pelan anda. Kemas kini aplikasi OSRA.';

  @override
  String get planMonthly => 'Bulanan';

  @override
  String get planYearly => 'Tahunan';

  @override
  String planPricePerMonth(String price) {
    return '$price sebulan';
  }

  @override
  String planPricePerYear(String price) {
    return '$price setahun';
  }

  @override
  String get planSubscribe => 'Langgan';

  @override
  String get planResubscribe => 'Langgan semula';

  @override
  String planAutoRenewNote(String store) {
    return 'Langganan diperbaharui secara automatik sehingga anda membatalkannya. Anda boleh membatalkan pada bila-bila masa di $store.';
  }

  @override
  String get planTermsLink => 'Terma penggunaan';

  @override
  String get planPrivacyLink => 'Dasar privasi';

  @override
  String get planRestore => 'Pulihkan pembelian';

  @override
  String get planRestoreNone =>
      'Tiada pembelian ditemui untuk akaun gedung ini.';

  @override
  String planManage(String store) {
    return 'Urus di $store';
  }

  @override
  String get planUpdatePayment => 'Kemas kini pembayaran';

  @override
  String planOtherStore(String store) {
    return 'Pelan ini dibeli di $store dan diuruskan di sana.';
  }

  @override
  String get planOwnerOnly =>
      'Hanya pemilik keluarga boleh melanggan atau menukar pelan.';

  @override
  String get planConfirmEmail =>
      'Sahkan alamat e-mel anda dahulu, kemudian langgan. Anda belum dikenakan bayaran.';

  @override
  String planStoreUnavailable(String store) {
    return '$store tidak dapat dihubungi sekarang. Cuba lagi nanti.';
  }

  @override
  String planPurchaseFailed(String store) {
    return 'Tidak berjaya. Jika anda melihat pembayaran di $store, ketik Pulihkan pembelian.';
  }

  @override
  String get planConfirming =>
      'Pembayaran anda berjaya dan kami masih mengesahkannya. Jangan bayar sekali lagi.';

  @override
  String get planCheckAgain => 'Semak semula';

  @override
  String get planOtherFamily => 'Pembelian ini milik akaun keluarga yang lain.';

  @override
  String get planLoadFailed => 'Pelan anda tidak dapat dimuatkan.';

  @override
  String get commandResetPin => 'Tetapkan semula PIN';

  @override
  String get statusUnconfirmed => 'Tidak disahkan oleh peranti';

  @override
  String resetPinTitle(String device) {
    return 'Tetapkan semula PIN pada $device';
  }

  @override
  String get resetPinIntro =>
      'Pilih PIN ibu bapa baharu untuk telefon anak anda. Anak anda akan dimaklumkan bahawa PIN telah ditetapkan semula, tetapi tidak akan melihatnya.';

  @override
  String get resetPinNew => 'PIN baharu';

  @override
  String get showPin => 'Tunjukkan PIN';

  @override
  String get hidePin => 'Sembunyikan PIN';

  @override
  String get resetPinRepeat => 'Ulang PIN baharu';

  @override
  String get resetPinRule => 'Gunakan 4 hingga 8 digit.';

  @override
  String get resetPinWeak => 'PIN ini terlalu mudah diteka. Pilih yang lain.';

  @override
  String get resetPinMismatch => 'Kedua-dua PIN tidak sepadan.';

  @override
  String resetPinOpenIphone(String button) {
    return 'Buka OSRA Kids pada iPhone anak anda, kemudian ketik \"$button\" di sini.';
  }

  @override
  String get resetPinProof => 'Sahkan identiti anda';

  @override
  String get resetPinWrongProof =>
      'Kata laluan atau kod tidak betul. PIN tidak diubah.';

  @override
  String get resetPinWaiting => 'Dihantar. Menunggu telefon anak anda';

  @override
  String get resetPinWaitingDetail =>
      'Telefon perlu dihidupkan dan ada sambungan internet. Permintaan tamat selepas 15 minit.';

  @override
  String get resetPinChanged => 'PIN telah ditukar';

  @override
  String resetPinStillOpen(String name) {
    return 'Telefon $name dibuka dengan PIN lama dan mungkin masih terbuka. Anda boleh menguncinya sekarang.';
  }

  @override
  String get resetPinLockNow => 'Kunci sekarang';

  @override
  String get resetPinNotDelivered => 'Tidak sampai ke telefon';

  @override
  String get resetPinNotDeliveredDetail =>
      'Telefon anak anda tidak menerima PIN baharu tepat pada masanya. PIN lama masih berfungsi.';

  @override
  String get resetPinUnconfirmed =>
      'Tidak dapat mengesahkan sama ada PIN telah ditukar';

  @override
  String get resetPinUnconfirmedDetail =>
      'Telefon anak anda menerima permintaan tetapi tidak menjawab. Cuba PIN baharu pada telefon itu dahulu. Jika tidak berfungsi, gunakan PIN lama.';

  @override
  String get resetPinReplaced =>
      'Digantikan dengan penetapan semula yang lebih baharu';

  @override
  String get resetPinUnknown => 'Tidak dapat menyemak hasilnya';

  @override
  String get resetPinCheckAgain => 'Semak semula';

  @override
  String get resetPinNotSupported => 'Belum disokong pada peranti ini';

  @override
  String get resetPinCannotCheck =>
      'Tidak dapat menyemak telefon anak anda. Buka OSRA Kids pada telefon itu dan cuba lagi.';

  @override
  String get resetPinNotPaired =>
      'Telefon anak anda tidak lagi bersambung. Gandingkan semula dahulu.';

  @override
  String waitAfterReset(String time) {
    return 'Pengesahan dua langkah akaun anda telah ditetapkan semula. Untuk melindungi keluarga anda, ini boleh dilakukan selepas $time.';
  }

  @override
  String familyDeletionTitle(String time) {
    return 'Keluarga anda akan dipadam pada $time';
  }

  @override
  String get familyDeletionMine =>
      'Seseorang yang mengetahui kata laluan anda telah memintanya di web. Jika anda tidak mahukannya, batalkan di sini.';

  @override
  String get familyDeletionByOwner =>
      'Pemilik keluarga telah memintanya di web. Jika ini mengejutkan anda, bincang dengan pemilik keluarga atau batalkan di sini.';

  @override
  String familyDeletionOwnerOnly(String email) {
    return 'Pemilik keluarga sekali lagi memintanya di web. Kali ini hanya pemilik keluarga boleh membatalkannya. Jika anda rasa bukan pemilik keluarga yang memintanya, tulis kepada $email.';
  }

  @override
  String get familyDeletionCancel => 'Batalkan pemadaman';

  @override
  String get familyDeletionCancelled => 'Pemadaman telah dibatalkan';

  @override
  String get familyDeletionCancelledMine =>
      'Tiada apa-apa dipadam. Jika anda tidak memintanya, seseorang mengetahui kata laluan anda. Pilih kata laluan baharu sekarang.';

  @override
  String get familyDeletionNothingDeleted => 'Tiada apa-apa dipadam.';

  @override
  String get familyDeletionTooLate => 'Ini tidak boleh dibatalkan lagi';

  @override
  String get familyDeletionTooLateBody =>
      'Pemadaman telah bermula atau sudah selesai.';

  @override
  String get familyDeletionEnded => 'Pemadaman dihentikan';

  @override
  String get familyDeletionEndedBody =>
      'Tiada apa-apa dipadam. Jika anda masih mahu memadam keluarga, minta pautan baharu.';

  @override
  String get familyDeletionEndedChanged =>
      'Kata laluan atau cara log masuk anda telah berubah, jadi kami menghentikannya. Tiada apa-apa dipadam. Jika anda masih mahu memadam keluarga, minta pautan baharu.';

  @override
  String get familyDeletionEndedUsed =>
      'Seseorang menggunakan akaun anda dalam apl OSRA, jadi kami menghentikan pemadaman. Tiada apa-apa dipadam. Jika anda masih mahu memadam keluarga, minta pautan baharu.';

  @override
  String get familyDeletionEndedFamily =>
      'Ada yang berubah dalam keluarga, jadi kami menghentikannya. Tiada apa-apa dipadam. Jika anda masih mahu memadam keluarga, minta pautan baharu.';

  @override
  String resetPinRecentChange(String time) {
    return 'Kata laluan atau kod log masuk anda baru sahaja berubah. Untuk melindungi keluarga anda, PIN boleh ditetapkan semula selepas $time.';
  }

  @override
  String resetPinLimit(String time) {
    return 'Terlalu banyak penetapan semula PIN pada peranti ini. Cuba lagi selepas $time.';
  }

  @override
  String get commandRefusedPinNotChanged =>
      'PIN pada telefon anak anda tidak ditukar. PIN semasa masih berfungsi.';

  @override
  String get commandRefusedPinExpired =>
      'PIN tidak ditukar. Semak tarikh dan masa pada telefon anak anda, kemudian cuba lagi.';

  @override
  String get alertTitleDevicePinReset => 'Penetapan semula PIN dihantar';

  @override
  String get alertTitleDevicePinResetRefused => 'Penetapan semula PIN ditolak';

  @override
  String alertBodyDevicePinReset(String who, String device) {
    return '$who menghantar PIN baharu ke $device. PIN lama tidak lagi berfungsi apabila telefon menerimanya.';
  }

  @override
  String alertBodyDevicePinResetRefused(String who, String device) {
    return '$who cuba menetapkan semula PIN pada $device. OSRA menolak kerana kata laluan atau kod log masuk akaun itu berubah dalam 24 jam yang lalu.';
  }

  @override
  String get childNotAvailableYet => 'OSRA belum tersedia untuk anak ini.';

  @override
  String get childNoLongerAvailable =>
      'OSRA tidak lagi tersedia untuk anak ini.';

  @override
  String rulesDaysValue(String days, String value) {
    return '$days: $value';
  }

  @override
  String rulesTimeRange(String start, String end) {
    return '$start hingga $end';
  }

  @override
  String rulesNameAndTime(String name, String time) {
    return '$name, $time';
  }

  @override
  String get rulesNoSchoolDays => 'Tiada hari sekolah dipilih';

  @override
  String rulesCategoriesBlocked(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count kategori disekat',
      zero: 'Tiada kategori disekat',
    );
    return '$_temp0';
  }

  @override
  String get rulesSafeSearchOn => 'SafeSearch dihidupkan';

  @override
  String get rulesSafeSearchOff => 'SafeSearch dimatikan';

  @override
  String rulesAppsBlocked(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count apl disekat',
    );
    return '$_temp0';
  }

  @override
  String rulesAppsLimited(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count apl dengan had masa',
    );
    return '$_temp0';
  }

  @override
  String rulesAppsAlwaysAllowed(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count apl sentiasa dibenarkan',
    );
    return '$_temp0';
  }

  @override
  String get rulesAppsNone => 'Tiada apl disekat atau dihadkan';

  @override
  String get rulesRoutinesNone => 'Belum ada rutin';

  @override
  String rulesRoutinesMore(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count lagi',
    );
    return '$_temp0';
  }

  @override
  String get alertsNeedsYou => 'Perlu perhatian anda';

  @override
  String get alertsNothingNeedsYou =>
      'Tiada apa yang perlu perhatian anda sekarang';

  @override
  String alertsCountAtLeast(String count) {
    return '$count+';
  }

  @override
  String alertsDayAndTime(String day, String time) {
    return '$day, $time';
  }

  @override
  String get alertReviewPending => 'Menanda sebagai disemak…';

  @override
  String get alertReviewNewMessage =>
      'Satu lagi mesej telah ditandai. Semak mesej itu untuk menyelesaikan amaran ini.';

  @override
  String get alertReviewSeeMessage => 'Lihat mesej';

  @override
  String get alertReviewUpdated =>
      'Amaran ini telah dikemas kini. Semak semula sebelum menandakannya sebagai disemak.';

  @override
  String get alertReviewNotAllowed =>
      'Jawapan anda telah disimpan. Minta pemilik keluarga membenarkan anda menanda amaran sebagai disemak.';

  @override
  String get alertReviewOffline =>
      'Tidak dapat menanda sebagai disemak. Semak sambungan anda dan cuba lagi.';

  @override
  String get alertReviewRateLimited =>
      'Terlalu banyak permintaan buat masa ini. Tunggu sebentar dan cuba lagi.';

  @override
  String get alertReviewFailed =>
      'Tidak dapat menanda sebagai disemak. Cuba lagi.';

  @override
  String get alertReviewFailedAnswerSaved =>
      'Jawapan anda telah disimpan. Tidak dapat menanda amaran ini sebagai disemak. Cuba lagi.';

  @override
  String get noConnectionStaysSignedIn =>
      'Telefon ini kekal log masuk. OSRA terus cuba menyambung.';

  @override
  String get signOutFailed =>
      'Tidak dapat log keluar. Semak sambungan anda dan cuba lagi.';

  @override
  String get insightsTimeByAppTitle => 'Masa mengikut apl dan kategori';

  @override
  String insightsLatest(String item) {
    return 'Terkini: $item';
  }

  @override
  String insightsItemWithKind(String item, String kind) {
    return '$item ($kind)';
  }

  @override
  String insightsMostUsed(String app, String time) {
    return 'Paling lama digunakan: $app, $time';
  }

  @override
  String insightsCallsAndTextsCount(String calls, String texts) {
    return '$calls, $texts';
  }

  @override
  String get insightsHistoryRowNote =>
      'Hari demi hari, serta laman yang dilawati';

  @override
  String removeNamedItem(String name) {
    return 'Alih keluar $name';
  }

  @override
  String insightsLastDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count hari lepas',
      one: 'Sehari lepas',
    );
    return '$_temp0';
  }

  @override
  String get quotedMaskDate => '[tarikh]';

  @override
  String get quotedMaskNumber => '[nombor]';

  @override
  String get quotedMaskPhone => '[nombor telefon]';

  @override
  String get quotedMaskEmail => '[alamat e-mel]';

  @override
  String pinOpenUntil(String time) {
    return 'Terbuka hingga $time';
  }

  @override
  String get pinOpenUntilParentLocks =>
      'Terbuka hingga ibu bapa menguncinya semula';

  @override
  String get pinOpenedWithPin => 'Dibuka dengan PIN ibu bapa';

  @override
  String pinLockedAgainAt(String time) {
    return 'Dikunci semula pada $time';
  }

  @override
  String pinLockNotConfirmed(String time) {
    return 'Sepatutnya sudah dikunci semula sejak $time. Belum disahkan.';
  }

  @override
  String get alertTitleComputerZone =>
      'Zon masa pada komputer ini telah diubah';

  @override
  String alertBodyComputerZone(String newZone, String oldZone) {
    return 'Komputer ini kini menunjukkan $newZone. Waktu tidur dan had masa masih mengikut $oldZone. Jika anda telah berpindah atau sedang dalam perjalanan, tukar kepada zon masa baharu. Jika tidak, kekalkan yang lama.';
  }

  @override
  String computerZoneUse(String zone) {
    return 'Guna $zone';
  }

  @override
  String computerZoneKeep(String zone) {
    return 'Kekalkan $zone';
  }

  @override
  String computerZoneKept(String newZone, String oldZone) {
    return 'Jam komputer ini menunjukkan $newZone. Waktu tidur dan had masa mengikut $oldZone.';
  }

  @override
  String get alertTitlePinPaused =>
      'PIN ibu bapa dihentikan sementara pada komputer ini';

  @override
  String get alertBodyPinPaused =>
      'OSRA Kids tidak dapat membaca bilangan cubaan PIN. Demi keselamatan, PIN ibu bapa akan berfungsi semula dalam 1 jam. Anda boleh membuka kunci komputer daripada telefon anda pada bila-bila masa.';

  @override
  String get authenticatorNeeded =>
      'Untuk langkah ini, anda memerlukan apl pengesah. Sediakan sekali sahaja, kemudian kembali ke sini.';

  @override
  String get resetPinAfterAuthenticator =>
      'Anda boleh menetapkan semula PIN 24 jam selepas pengesah disediakan.';

  @override
  String get alertTitleAfterRestore => 'Sila semak tetapan keluarga anda';

  @override
  String alertBodyAfterRestoreCheckSettings(String from, String to) {
    return 'Kami terpaksa memulihkan OSRA daripada sandaran. Perubahan yang dibuat antara $from hingga $to mungkin hilang. Sila semak perkara berikut sekali:';
  }

  @override
  String get alertAfterRestoreRules =>
      'Peraturan, had masa dan laman disekat: adakah semuanya seperti yang anda tetapkan?';

  @override
  String get alertAfterRestoreNotifications =>
      'Pemberitahuan dan semakan mesej: adakah orang dan amaran yang betul dihidupkan?';

  @override
  String get alertAfterRestoreBirthDates =>
      'Tarikh lahir: adakah masih betul untuk setiap anak?';

  @override
  String get alertAfterRestoreDevices =>
      'Peranti: jika anda menyambungkan peranti dalam tempoh tersebut, sambungkannya semula. Buka halaman anak anda dan ketik Gandingkan peranti.';

  @override
  String alertAfterRestoreTime(String time, String zone) {
    return '$time ($zone)';
  }

  @override
  String get alertAfterRestoreButton => 'Semak tetapan';

  @override
  String deleteAccountStillBilled(String store) {
    return 'Memadamkan akaun tidak membatalkan langganan anda. Batalkan dahulu di $store, atau anda akan terus dicaj.';
  }

  @override
  String get addComputer => 'Tambah komputer';

  @override
  String get addComputerWhich =>
      'Komputer apakah yang digunakan oleh anak anda?';

  @override
  String get addComputerWindows => 'Windows';

  @override
  String get addComputerMac => 'Mac';

  @override
  String get addComputerStandardAccount =>
      'Anak anda memerlukan akaun standard pada komputer ini. Pentadbir boleh mematikan OSRA.';

  @override
  String get addComputerIfAdministrator =>
      'Jika anak anda ialah pentadbir sekarang';

  @override
  String get addComputerMakeStandardWindows =>
      'Log masuk ke komputer dengan akaun pentadbir anda sendiri. Jika tiada, tambahkannya dahulu. Anak anda tidak sepatutnya mengetahui kata laluannya.\nBuka Tetapan, kemudian Akaun, kemudian Pengguna lain.\nPilih akaun anak anda, kemudian “Tukar jenis akaun”.\nPilih “Pengguna Standard”, kemudian “OK”. Kemudian mulakan semula komputer.';

  @override
  String get addComputerMakeStandardMac =>
      'Log masuk ke Mac dengan akaun pentadbir anda sendiri. Jika tiada, tambahkannya dahulu. Anak anda tidak sepatutnya mengetahui kata laluannya.\nBuka Seting Sistem, kemudian Pengguna & Kumpulan.\nKlik butang info di sebelah akaun anak anda.\nMatikan “Benarkan pengguna ini untuk mentadbir komputer ini”, kemudian mulakan semula Mac.';

  @override
  String get addComputerShowCode => 'Tunjukkan kod';

  @override
  String get addComputerInstallThenType =>
      'Pada komputer, buka alamat ini dan pasang OSRA Kids. Kemudian taip kod itu di sana.';

  @override
  String get addComputerWaiting => 'Menunggu komputer…';

  @override
  String get addComputerAllowed =>
      'Dibenarkan. Komputer sedang menyelesaikan gandingan…';

  @override
  String get addComputerDenied =>
      'Ditolak. Cipta kod baharu untuk komputer itu.';

  @override
  String get addComputerConnected => 'Komputer sudah bersambung.';

  @override
  String get computerSetupNeverReported =>
      'Komputer ini belum melaporkan keupayaannya lagi.';

  @override
  String computerSetupStale(String age) {
    return 'Terakhir dilaporkan $age — komputer mungkin belum sempat mengemas kini.';
  }

  @override
  String get computerSetupFixList => 'Perkara untuk dibaiki pada komputer';

  @override
  String get computerSetupNothingMissing =>
      'Semua kebenaran yang diperlukan komputer ini sudah lengkap.';
}
