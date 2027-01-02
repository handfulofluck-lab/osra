// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Indonesian (`id`).
class AppLocalizationsId extends AppLocalizations {
  AppLocalizationsId([String locale = 'id']) : super(locale);

  @override
  String get appName => 'OSRA';

  @override
  String get deleteAccountTitle => 'Hapus akun';

  @override
  String get deleteAccountFamilyWarning =>
      'Tindakan ini menghapus seluruh keluarga Anda: setiap anak, setiap perangkat, dan setiap orang tua lainnya. Tindakan ini tidak dapat dibatalkan.';

  @override
  String get deleteAccountSelfWarning =>
      'Tindakan ini menghapus akun Anda dan mengeluarkan Anda. Keluarga dan anak-anak tetap ada.';

  @override
  String get deleteAccountFamilyStopsTitle => 'Yang akan dihapus';

  @override
  String get deleteAccountFamilyStopsData =>
      'Data setiap anak: riwayat lokasi, aktivitas aplikasi dan web, serta pemindaian obrolan.';

  @override
  String get deleteAccountFamilyStopsDevices =>
      'Semua perangkat yang dipasangkan akan diputus, dan OSRA Kids berhenti memantau.';

  @override
  String get deleteAccountFamilyStopsParents =>
      'Akun setiap orang tua, termasuk milik Anda.';

  @override
  String get deleteAccountSelfStopsTitle => 'Yang akan dihapus';

  @override
  String get deleteAccountSelfStopsAccount =>
      'Akun dan akses masuk Anda. Keluarga tetap berjalan tanpa Anda.';

  @override
  String get deleteAccountSelfStopsFamilyKept =>
      'Anak-anak tetap dipantau oleh anggota keluarga lainnya.';

  @override
  String deleteAccountTypeEmail(String email) {
    return 'Ketik email Anda untuk konfirmasi: $email';
  }

  @override
  String get deleteAccountTypeHint => 'Penghapusan tidak dapat dibatalkan.';

  @override
  String get deleteAccountSubmit => 'Hapus akun';

  @override
  String get deleteAccountBusy => 'Menghapus…';

  @override
  String get deleteAccountPasswordRequired =>
      'Masukkan kata sandi Anda. Kode saja tidak dapat digunakan untuk menghapus akun.';

  @override
  String get deleteAccountReauthFailed =>
      'Kata sandi atau kode tersebut tidak diterima. Tidak ada yang dihapus.';

  @override
  String get deleteAccountConsentHeld =>
      'Anda memegang catatan persetujuan untuk anak di keluarga lain, sehingga akun ini belum dapat dihapus.';

  @override
  String get deleteAccountOnlyOwner =>
      'Hanya pemilik keluarga yang dapat menghapus keluarga.';

  @override
  String get deleteAccountOwnerMustUseFamily =>
      'Akun ini adalah pemilik keluarga, jadi gunakan penghapusan keluarga.';

  @override
  String get deleteAccountLoadFailed =>
      'Tidak dapat memuat keluarga Anda. Periksa koneksi Anda dan coba lagi.';

  @override
  String get deleteAccountFailed =>
      'Tidak dapat menghapus akun Anda. Periksa koneksi Anda dan coba lagi.';

  @override
  String get cancel => 'Batal';

  @override
  String get save => 'Simpan';

  @override
  String get add => 'Tambah';

  @override
  String get continueLabel => 'Lanjutkan';

  @override
  String get close => 'Tutup';

  @override
  String get tryAgain => 'Coba lagi';

  @override
  String get retry => 'Coba lagi';

  @override
  String get dismiss => 'Tutup';

  @override
  String get system => 'Sistem';

  @override
  String get light => 'Terang';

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
  String get timeUnknown => 'waktu tidak diketahui';

  @override
  String get saving => 'Menyimpan…';

  @override
  String minutesShort(int minutes) {
    return '$minutes mnt';
  }

  @override
  String get appTagline => 'OSRA — kontrol orang tua untuk keluarga Anda';

  @override
  String get serverLabel => 'Server';

  @override
  String get serverHint => 'http://host:port';

  @override
  String serverShown(String url) {
    return 'Server: $url';
  }

  @override
  String get invalidServer =>
      'Masukkan server yang valid, mis. http://192.168.1.5:3000';

  @override
  String get emailLabel => 'Email';

  @override
  String get passwordLabel => 'Kata sandi';

  @override
  String get accountPasswordLabel => 'Kata sandi akun OSRA';

  @override
  String get accountPasswordNotPin => 'Bukan PIN orang tua.';

  @override
  String get mfaLoginStepTitle => 'Masukkan kode 6 digit Anda';

  @override
  String get mfaLoginStepBody =>
      'Verifikasi dua langkah aktif di akun ini. Buka aplikasi autentikator Anda dan masukkan kode yang ditampilkan untuk OSRA.';

  @override
  String get mfaLoginVerify => 'Verifikasi';

  @override
  String get mfaLoginBack => 'Gunakan akun lain';

  @override
  String get mfaLoginCodeWrong =>
      'Kode tersebut tidak diterima. Masukkan kode terbaru dari aplikasi Anda.';

  @override
  String get signIn => 'Masuk';

  @override
  String get createAccount => 'Buat akun';

  @override
  String get consentRequired => 'Untuk membuat akun, centang kotak ini.';

  @override
  String get familyNameLabel => 'Nama keluarga';

  @override
  String get yourNameLabel => 'Nama Anda';

  @override
  String get regionLabel => 'Wilayah';

  @override
  String get regionUS => 'Amerika Serikat';

  @override
  String get regionEU => 'Uni Eropa';

  @override
  String get regionUK => 'Inggris Raya';

  @override
  String get regionOther => 'Lainnya';

  @override
  String get register => 'Daftar';

  @override
  String get registerFieldsHint =>
      'Menggunakan email dan kata sandi di atas. Kata sandi minimal 12 karakter.';

  @override
  String get registerPasswordTooShort =>
      'Kata sandi terlalu pendek. Gunakan minimal 12 karakter.';

  @override
  String get registerNamesRequired => 'Masukkan nama Anda dan nama keluarga.';

  @override
  String get registerEmailTaken =>
      'Akun dengan email ini sudah ada. Masuk saja, atau gunakan email lain.';

  @override
  String get authEmailInvalid => 'Masukkan alamat email yang valid.';

  @override
  String get authFieldsInvalid =>
      'Beberapa detail tidak diterima. Periksa formulir dan coba lagi.';

  @override
  String get familyMapTooltip => 'Peta keluarga';

  @override
  String get alertsTooltip => 'Peringatan';

  @override
  String get familyMembersMenu => 'Anggota keluarga';

  @override
  String get appearanceMenu => 'Tampilan';

  @override
  String get digestPreferencesMenu => 'Preferensi ringkasan';

  @override
  String get settingsTitle => 'Pengaturan';

  @override
  String get settingsGroupLanguage => 'Bahasa dan tampilan';

  @override
  String get settingsGroupSecurity => 'Keamanan';

  @override
  String get settingsGroupAccount => 'Akun';

  @override
  String get settingsSignOut => 'Keluar';

  @override
  String get settingsSignOutAll => 'Keluar dari semua perangkat';

  @override
  String get settingsValueOn => 'Aktif';

  @override
  String get settingsValueOff => 'Nonaktif';

  @override
  String get settingsSignOutAllTitle => 'Keluar dari semua perangkat?';

  @override
  String get settingsSignOutAllBody =>
      'Anda harus masuk kembali di setiap perangkat yang menggunakan akun Anda, termasuk perangkat ini.';

  @override
  String get settingsSignOutAllConfirm => 'Keluar dari semua perangkat';

  @override
  String get settingsSecurityCardTitle => 'Selesaikan pengamanan akun Anda';

  @override
  String get settingsSecurityCardLine => 'Verifikasi dua langkah nonaktif';

  @override
  String get settingsSecurityCardButton => 'Aktifkan';

  @override
  String get settingsTimeZone => 'Zona waktu';

  @override
  String get signOutTooltip => 'Keluar';

  @override
  String get familyLoadFailed =>
      'Tidak dapat memuat keluarga Anda. Periksa koneksi Anda dan coba lagi.';

  @override
  String get noChildrenYet => 'Belum ada anak — ketuk \"Tambah anak\"';

  @override
  String get addChild => 'Tambah anak';

  @override
  String get statusOnline => 'online';

  @override
  String get statusOffline => 'offline';

  @override
  String get noLocationYet => 'Belum ada lokasi';

  @override
  String childLocationAtPlace(String place) {
    return 'Di $place';
  }

  @override
  String childLocationNearPlace(String place) {
    return 'Di dekat $place';
  }

  @override
  String get screenTime => 'Durasi layar';

  @override
  String screenTimeValue(int minutes, int limit) {
    String _temp0 = intl.Intl.pluralLogic(
      limit,
      locale: localeName,
      other: '$limit mnt',
      zero: '— mnt',
    );
    return '$minutes / $_temp0';
  }

  @override
  String liveActivityToday(String app, int minutes) {
    return '$app · $minutes mnt hari ini';
  }

  @override
  String wellbeingScore(int score) {
    return 'Kesehatan Digital $score/100';
  }

  @override
  String get wellbeingUsage => 'penggunaan';

  @override
  String get wellbeingSocial => 'sosial';

  @override
  String get wellbeingSafety => 'keamanan';

  @override
  String get paused => 'Dijeda';

  @override
  String get internet => 'Internet';

  @override
  String get internetPausing => 'Menjeda internet…';

  @override
  String get internetResuming => 'Melanjutkan internet…';

  @override
  String get internetPauseConfirmed => 'Internet dijeda';

  @override
  String get internetResumeConfirmed => 'Internet dilanjutkan';

  @override
  String get internetPausePartial => 'Internet dijeda di sebagian perangkat';

  @override
  String get internetResumePartial =>
      'Internet dilanjutkan di sebagian perangkat';

  @override
  String get internetPauseUnconfirmed => 'Jeda belum dikonfirmasi';

  @override
  String get internetResumeUnconfirmed => 'Pelanjutan belum dikonfirmasi';

  @override
  String get internetConfirmAll => 'Semua perangkat telah mengonfirmasi';

  @override
  String internetConfirmCount(int done, int total) {
    return 'Dikonfirmasi di $done dari $total perangkat';
  }

  @override
  String internetExcluded(String device) {
    return '$device tidak disertakan';
  }

  @override
  String internetUnavailable(String device) {
    return '$device belum mengonfirmasi';
  }

  @override
  String internetWaitingOn(String device) {
    return 'Menunggu konfirmasi dari $device';
  }

  @override
  String internetNotConfirmed(String device) {
    return '$device tidak mengonfirmasi';
  }

  @override
  String pauseInternetTitle(String name) {
    return 'Jeda internet untuk $name?';
  }

  @override
  String resumeInternetTitle(String name) {
    return 'Lanjutkan internet untuk $name?';
  }

  @override
  String get pauseInternetBody =>
      'Situs web dan aplikasi yang memerlukan internet berhenti berfungsi sampai Anda melanjutkannya. Di ponsel dan tablet, aplikasi dalam daftar “Selalu diizinkan” tetap berfungsi. Di iPhone dan iPad, semua aplikasi lain kecuali Telepon juga ditutup.';

  @override
  String get internetRetryPause =>
      'Kirim ulang permintaan jeda ke semua perangkat';

  @override
  String get internetRetryResume =>
      'Kirim ulang permintaan lanjutkan ke semua perangkat';

  @override
  String get internetRetryPauseSentence =>
      'Kirim ulang permintaan jeda ke semua perangkat.';

  @override
  String get internetRetryResumeSentence =>
      'Kirim ulang permintaan lanjutkan ke semua perangkat.';

  @override
  String get resumeInternetBody =>
      'Aturan aplikasi dan situs yang tersimpan tetap berlaku.';

  @override
  String get pause => 'Jeda';

  @override
  String get resume => 'Lanjutkan';

  @override
  String get internetChangeFailed =>
      'Tidak dapat mengubah akses internet. Periksa koneksi Anda dan coba lagi.';

  @override
  String get parentalConsent => 'Persetujuan orang tua';

  @override
  String get childDetails => 'Detail anak';

  @override
  String get consentNotice =>
      'Sebelum menambahkan anak, kami perlu memastikan bahwa Anda adalah orang tua atau walinya.';

  @override
  String get consentMethodLabel => 'Metode persetujuan';

  @override
  String get jurisdictionLabel => 'Di mana keluarga Anda tinggal?';

  @override
  String get childNameLabel => 'Nama anak';

  @override
  String get birthDateLabel => 'Tanggal lahir';

  @override
  String get birthDateHelp => 'Aturan usia OSRA memakai tanggal ini.';

  @override
  String get birthDateRequired =>
      'Pilih tanggal lahir anak Anda. OSRA ditujukan untuk anak di bawah 18 tahun.';

  @override
  String get birthDateMissing => 'Tanggal lahir belum diisi';

  @override
  String get childFallback => 'Anak';

  @override
  String get tabOverview => 'Ringkasan';

  @override
  String get tabApps => 'Aplikasi';

  @override
  String get tabSocial => 'Sosial';

  @override
  String get tabLocation => 'Lokasi';

  @override
  String get tabAlerts => 'Peringatan';

  @override
  String get reportsTooltip => 'Laporan';

  @override
  String get searchSafetyTooltip => 'Keamanan pencarian & web';

  @override
  String get editRules => 'Edit aturan';

  @override
  String bornOn(String date) {
    return 'Lahir $date';
  }

  @override
  String get socialMonitoringTitle => 'Pemantauan sosial';

  @override
  String get devices => 'Perangkat';

  @override
  String get pairADevice => 'Pasangkan perangkat';

  @override
  String get noDevicesRegistered => 'Belum ada perangkat terdaftar';

  @override
  String get renameDevice => 'Ganti nama perangkat';

  @override
  String get renameDeviceTitle => 'Ganti nama perangkat';

  @override
  String get deviceNameLabel => 'Nama perangkat';

  @override
  String get deviceNameHint => 'mis. Ponsel sekolah';

  @override
  String get deviceNameHelper =>
      'Hanya Anda dan orang tua pendamping yang melihat nama ini.';

  @override
  String deviceNameUseModel(String model) {
    return 'Gunakan nama model ($model)';
  }

  @override
  String get deviceNameEmpty => 'Masukkan nama untuk perangkat ini.';

  @override
  String deviceNameTooLong(int max) {
    return 'Gunakan maksimal $max karakter.';
  }

  @override
  String get renameDeviceSuccess => 'Nama perangkat diperbarui';

  @override
  String get renameDeviceFailed =>
      'Tidak dapat mengganti nama perangkat. Periksa koneksi internet Anda lalu coba lagi.';

  @override
  String get removeDevice => 'Hapus perangkat';

  @override
  String removeDeviceConfirmTitle(String device) {
    return 'Hapus $device?';
  }

  @override
  String get removeDeviceConfirmBody =>
      'Ponsel ini tidak lagi dilindungi. Untuk menggunakannya lagi, Anda harus memasangkannya ulang.';

  @override
  String removeDeviceSuccess(String device) {
    return '$device telah dihapus.';
  }

  @override
  String get removeDeviceFailed =>
      'Tidak dapat menghapus perangkat. Periksa koneksi Anda dan coba lagi.';

  @override
  String lastSeenLabel(String time) {
    return 'Terakhir terlihat: $time';
  }

  @override
  String get deliveryStatus => 'Status pengiriman';

  @override
  String get ring => 'Deringkan';

  @override
  String get lock => 'Kunci';

  @override
  String get unlock => 'Buka kunci';

  @override
  String get pauseNet => 'Jeda net';

  @override
  String get resumeNet => 'Lanjut net';

  @override
  String get checkingCommandDelivery => 'Memeriksa pengiriman perintah…';

  @override
  String get commandDeliveryUnavailable =>
      'Status pengiriman perintah tidak tersedia';

  @override
  String get noCommandsYet => 'Belum ada perintah';

  @override
  String latestCommand(String type, String status, String time) {
    return 'Terbaru: $type · $status · $time';
  }

  @override
  String get bonusTime => 'Waktu tambahan';

  @override
  String get extraScreenTimeToday => 'Durasi layar tambahan khusus hari ini';

  @override
  String bonusGranted(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '+$minutes menit tambahan diberikan hari ini',
      one: '+1 menit tambahan diberikan hari ini',
    );
    return '$_temp0';
  }

  @override
  String get bonusFailed =>
      'Tidak dapat menambahkan waktu tambahan. Periksa koneksi Anda dan coba lagi.';

  @override
  String get windDown => 'Waktu tenang';

  @override
  String get windDownBody =>
      'Perangkat menampilkan peringatan lembut menjelang tidur, lalu terkunci.';

  @override
  String get windDownSubtitle => 'Peringatan lembut, lalu layar terkunci';

  @override
  String windDownConfirm(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: 'Layar akan terkunci dalam $minutes menit di perangkat',
      one: 'Layar akan terkunci dalam 1 menit di perangkat',
    );
    return '$_temp0';
  }

  @override
  String get windDownFailed =>
      'Tidak dapat memulai waktu tenang. Periksa koneksi Anda dan coba lagi.';

  @override
  String commandQueued(String command, String device) {
    return '$command diantrekan untuk $device — perangkat belum mengonfirmasinya.';
  }

  @override
  String netQueued(String action, String device) {
    return '$action diantrekan untuk $device — perangkat belum mengonfirmasinya.';
  }

  @override
  String get commandFailed =>
      'Tidak dapat mengirim perintah. Periksa koneksi Anda dan coba lagi.';

  @override
  String commandErrorForbidden(String command, String device) {
    return 'Anda tidak memiliki izin untuk mengirim $command ke $device. Pemilik keluarga dapat memberi Anda akses.';
  }

  @override
  String commandErrorRateLimited(String command, String device) {
    return '$command tidak terkirim ke $device: terlalu banyak permintaan saat ini. Coba lagi sebentar lagi.';
  }

  @override
  String commandErrorConsentWithdrawn(String command, String device) {
    return '$command tidak terkirim ke $device: anak ini tidak memiliki persetujuan aktif, sehingga pemantauan dijeda. Buka Persetujuan orang tua di halaman anak untuk melihat alasannya.';
  }

  @override
  String commandErrorJurisdictionMismatch(String command, String device) {
    return '$command tidak terkirim ke $device: persetujuan anak ini diberikan untuk wilayah yang berbeda dari wilayah keluarga Anda, sehingga pemantauan dijeda. Buka Persetujuan orang tua di halaman anak untuk detailnya.';
  }

  @override
  String commandRefusedBackgroundLocation(String command, String device) {
    return '$command tidak terkirim ke $device. Lokasi di sana belum disetel ke “Izinkan sepanjang waktu”. Buka OSRA Kids di $device dan berikan izin itu agar Temukan dan peringatan tempat berfungsi.';
  }

  @override
  String commandRefusedLocationPermission(String command, String device) {
    return '$command tidak terkirim ke $device: perangkat tidak memiliki izin lokasi. Minta anak Anda membuka OSRA Kids dan memberikan izin lokasi.';
  }

  @override
  String get commandRefusedLockScreen =>
      'Kunci tidak dapat bertahan di perangkat anak Anda: aktifkan layanan aksesibilitas OSRA Kids di perangkat tersebut.';

  @override
  String get commandRefusedLockScreenIos =>
      'Buka OSRA Kids di iPhone anak Anda dan izinkan akses ke Durasi Layar.';

  @override
  String get commandRefusedLockScreenUnknownDevice =>
      'Buka OSRA Kids di perangkat anak Anda dan selesaikan langkah izin.';

  @override
  String get commandRefusedWebFilter =>
      'Filter web belum diatur di perangkat anak Anda, sehingga internet tidak dijeda.';

  @override
  String get commandRefusedWebFilterStart =>
      'Jeda internet tidak dapat dimulai di perangkat anak Anda. Buka OSRA Kids di sana dan coba lagi.';

  @override
  String get commandRefusedUnsupportedCommand =>
      'Perintah ini memerlukan versi OSRA Kids yang lebih baru di perangkat anak Anda.';

  @override
  String commandRefusedNotSupported(String command, String device) {
    return '$command tidak tersedia di $device: perangkat atau versi aplikasi ini tidak mendukungnya, sehingga tidak ada yang dikirim.';
  }

  @override
  String get commandRefusedInvalidPayload =>
      'Perangkat menolak pengaturan perintah ini.';

  @override
  String get rulesBehindHint => 'Ponsel belum menerima perubahan ini.';

  @override
  String get rulesWaitingFirstApply => 'Menunggu ponsel menerapkan aturan.';

  @override
  String get rulesLoadFailed =>
      'Tidak dapat memuat aturan. Periksa koneksi Anda dan coba lagi.';

  @override
  String get noPerAppRules => 'Belum ada aturan per aplikasi';

  @override
  String get appActionBlock => 'Blokir';

  @override
  String get appActionTimeLimit => 'Batas waktu';

  @override
  String get appActionAllow => 'Izinkan';

  @override
  String get locationLoadFailed =>
      'Tidak dapat memuat lokasi. Periksa koneksi Anda dan coba lagi.';

  @override
  String get noLocationReported => 'Belum ada lokasi yang dilaporkan';

  @override
  String accuracyLabel(int meters, String time) {
    return 'Akurasi ±$meters m · $time';
  }

  @override
  String accuracyShort(int meters) {
    return '±$meters m';
  }

  @override
  String get mapPreview => 'Pratinjau peta';

  @override
  String get mapLoadFailed => 'Tidak dapat memuat peta.';

  @override
  String get locationHistoryLoadFailed =>
      'Tidak dapat memuat riwayat lokasi. Periksa koneksi Anda dan coba lagi.';

  @override
  String get noLocationHistoryToday => 'Belum ada riwayat lokasi hari ini';

  @override
  String get todaysRoute => 'Rute hari ini';

  @override
  String get back15Tooltip => 'Mundur 15 mnt';

  @override
  String get forward15Tooltip => 'Maju 15 mnt';

  @override
  String get accuracyUnknown => 'akurasi tidak diketahui';

  @override
  String get readPermissionRequired =>
      'Pemilik keluarga dapat memberi Anda akses ke fitur ini.';

  @override
  String get readErrorConsentMissing =>
      'Perubahan ini tidak disimpan: anak ini tidak memiliki persetujuan aktif, sehingga pemantauan dijeda. Buka Persetujuan orang tua di halaman anak untuk melihat alasannya.';

  @override
  String get readErrorConsentRegion =>
      'Perubahan ini tidak disimpan: persetujuan anak ini diberikan untuk wilayah yang berbeda dari wilayah keluarga Anda. Buka Persetujuan orang tua di halaman anak untuk detailnya.';

  @override
  String addChildConsentRegion(String region) {
    return 'Wilayah persetujuan harus sama dengan wilayah keluarga Anda ($region). Pilih $region lalu coba lagi.';
  }

  @override
  String get p04WhatWeCollect => 'Data yang kami kumpulkan';

  @override
  String get p04GuardianConfirm =>
      'Saya adalah orang tua atau wali sah dari anak ini.';

  @override
  String get p04GuardianRequired =>
      'Centang kotak untuk mengonfirmasi bahwa Anda adalah orang tua atau wali anak ini.';

  @override
  String get editBirthDateTitle => 'Perbaiki tanggal lahir';

  @override
  String get editBirthDateNote =>
      'Aturan usia OSRA memakai tanggal ini, jadi perubahan dapat menyalakan atau mematikan fitur. OSRA menyimpan catatan perubahan ini.';

  @override
  String editBirthDateLocked(String email) {
    return 'Tanggal lahir ini tidak dapat diubah di sini. Tulis ke $email untuk bantuan.';
  }

  @override
  String get editBirthDateWouldEnd =>
      'Tanggal ini akan mengakhiri OSRA untuk anak ini, jadi tidak disimpan. Periksa tanggalnya. Hanya pemilik keluarga yang dapat mengonfirmasinya.';

  @override
  String get endOsraTitle => 'Apakah tanggal ini benar?';

  @override
  String endOsraBody(String date, String child) {
    return 'Dengan tanggal lahir $date, OSRA berakhir untuk $child. Aturan, Kunci, lokasi, peringatan, dan SOS semuanya berhenti. Anda tidak dapat mengembalikan tanggal lama di aplikasi.';
  }

  @override
  String get endOsraZoneTitle => 'Apakah zona waktu ini benar?';

  @override
  String endOsraZoneBody(String zone, String children) {
    return 'Dengan zona waktu $zone, OSRA berakhir untuk $children. Aturan, Kunci, lokasi, peringatan, dan SOS semuanya berhenti.';
  }

  @override
  String endOsraConfirmChild(String child) {
    return 'Akhiri OSRA untuk $child';
  }

  @override
  String get endOsraConfirmChildren => 'Akhiri OSRA untuk anak-anak ini';

  @override
  String get alertTitleTimeZoneCheck => 'Periksa zona waktu keluarga';

  @override
  String get alertTitleProtectionOnAgain => 'Perlindungan OSRA aktif kembali';

  @override
  String alertBodyProtectionOnAgain(String child) {
    return 'Zona waktu keluarga telah diubah, dan OSRA berfungsi lagi untuk $child. Periksa apakah setiap perangkat terlindungi.';
  }

  @override
  String get awaitingRestartIphone =>
      'OSRA belum melindungi iPhone ini. Buka OSRA Kids di iPhone itu dan izinkan Durasi Layar lagi.';

  @override
  String get awaitingRestartDevice =>
      'OSRA belum melindungi perangkat ini. Buka OSRA Kids di perangkat itu dan periksa apakah terhubung ke internet.';

  @override
  String alertBodyTimeZoneCheckOwner(String zone, String child) {
    return 'Dengan zona waktu $zone, OSRA telah berhenti untuk $child. Apakah zona waktu ini benar? Buka aplikasi OSRA untuk menjawab.';
  }

  @override
  String alertBodyTimeZoneCheck(String child) {
    return 'Dengan zona waktu keluarga, OSRA telah berhenti untuk $child. Pemilik keluarga diminta untuk memeriksanya.';
  }

  @override
  String alertBodyTimeZoneEnded(String child) {
    return 'Dengan zona waktu keluarga, OSRA berakhir untuk $child. Aturan, Kunci, lokasi, peringatan, dan SOS tidak lagi berfungsi di perangkat $child.';
  }

  @override
  String get endOsraOthersTold => 'Orang tua lain diberi tahu.';

  @override
  String get endOsraConfirm => 'Akhiri OSRA untuk anak ini';

  @override
  String get goBack => 'Kembali';

  @override
  String get alertTitleProtectionEnded => 'Perlindungan OSRA telah berakhir';

  @override
  String alertBodyProtectionEnded(String who, String child) {
    return '$who mengonfirmasi tanggal lahir yang mengakhiri OSRA untuk $child. Aturan, Kunci, lokasi, peringatan, dan SOS tidak lagi berfungsi di perangkat $child.';
  }

  @override
  String alertTitleConsentWithdrawn(String child) {
    return 'OSRA telah berhenti untuk $child';
  }

  @override
  String alertBodyConsentWithdrawn(String who, String child) {
    return '$who mencabut persetujuan untuk $child. SOS, peringatan, lokasi, aturan, dan Kunci berhenti berfungsi di perangkat $child. OSRA tidak mengumpulkan data baru tentang $child. Data yang sudah dikumpulkan tidak terhapus karena hal ini. $who dapat memberikan persetujuan lagi di aplikasi OSRA, lalu OSRA berjalan kembali.';
  }

  @override
  String alertBodyConsentWithdrawnNoName(String child) {
    return 'Pemilik keluarga mencabut persetujuan untuk $child. SOS, peringatan, lokasi, aturan, dan Kunci berhenti berfungsi di perangkat $child. OSRA tidak mengumpulkan data baru tentang $child. Data yang sudah dikumpulkan tidak terhapus karena hal ini. Pemilik keluarga dapat memberikan persetujuan lagi di aplikasi OSRA, lalu OSRA berjalan kembali.';
  }

  @override
  String get p04AddTitle => 'Tambah anak';

  @override
  String get familyDone => 'Selesai';

  @override
  String get familyMembersTitle => 'Anggota keluarga';

  @override
  String get familyParentsHeading => 'Orang tua';

  @override
  String get familyNoParents => 'Tidak ada orang tua ditemukan';

  @override
  String get familyInviteMember => 'Undang anggota';

  @override
  String get familyPendingInvites => 'Undangan tertunda';

  @override
  String get familyInvitesLoadFailed =>
      'Tidak dapat memuat undangan. Periksa koneksi Anda dan coba lagi.';

  @override
  String get familyNoPendingInvites => 'Tidak ada undangan tertunda';

  @override
  String get familyRevokeInvite => 'Batalkan undangan';

  @override
  String familyInviteRevoked(String email) {
    return 'Undangan ke $email dibatalkan';
  }

  @override
  String get familyRevokeFailed =>
      'Tidak dapat membatalkan undangan. Periksa koneksi Anda dan coba lagi.';

  @override
  String get familyEnterEmail => 'Masukkan alamat email';

  @override
  String get familyInviteSent => 'Undangan terkirim';

  @override
  String get familyEmailLabel => 'Email';

  @override
  String get familyRoleLabel => 'Peran';

  @override
  String get familyRoleCoParent => 'Rekan orang tua';

  @override
  String get familyRoleGuardian => 'Wali';

  @override
  String get familyPermissions => 'Izin';

  @override
  String get listSeparator => ', ';

  @override
  String familyInviteSentTo(String email) {
    return 'Undangan terkirim ke $email.';
  }

  @override
  String get familyTokenExplanation =>
      '(build uji: bagikan token ini — orang tua yang diundang mendaftar, lalu kirim POST accept dengan token ini)';

  @override
  String get familySendInvite => 'Kirim undangan';

  @override
  String get familyCopyToken => 'Salin token';

  @override
  String get familyTokenCopied => 'Token disalin';

  @override
  String get familyPermRules => 'Aturan';

  @override
  String get familyPermLocation => 'Lokasi';

  @override
  String get familyPermAlerts => 'Peringatan';

  @override
  String get familyPermSocial => 'Sosial';

  @override
  String get familyMapTitle => 'Peta keluarga';

  @override
  String get familyMapAddGeofence => 'Tambah tempat';

  @override
  String familyMapLastUpdate(String time) {
    return 'Pembaruan terakhir: $time';
  }

  @override
  String get familyMapLastUpdateUnknown => 'tidak diketahui';

  @override
  String familyMapBattery(int pct) {
    return 'Baterai: $pct%';
  }

  @override
  String get familyMapRing => 'Deringkan perangkat';

  @override
  String get familyMapLock => 'Kunci perangkat';

  @override
  String familyMapRingQueued(String model) {
    return 'Perintah dering diantrekan untuk $model — perangkat belum mengonfirmasinya.';
  }

  @override
  String familyMapLockQueued(String model) {
    return 'Perintah kunci diantrekan untuk $model — perangkat belum mengonfirmasinya.';
  }

  @override
  String get familyMapCommandFailed =>
      'Tidak dapat mengirim perintah. Periksa koneksi Anda dan coba lagi.';

  @override
  String get familyMapNoChildren => 'Tidak ada anak untuk ditampilkan';

  @override
  String get familyMapEnterLabel => 'Masukkan label';

  @override
  String familyMapGeofenceAdded(String name) {
    return 'Tempat \"$name\" ditambahkan';
  }

  @override
  String get familyMapChild => 'Anak';

  @override
  String get familyMapLabelField => 'Label (mis. Sekolah)';

  @override
  String familyMapRadius(int meters) {
    return 'Radius: $meters m';
  }

  @override
  String familyMapMeters(int meters) {
    return '$meters m';
  }

  @override
  String get familyMapCreate => 'Buat';

  @override
  String get alertsLoadFailed =>
      'Tidak dapat memuat peringatan. Periksa koneksi Anda dan coba lagi.';

  @override
  String get noRecentAlerts => 'Tidak ada peringatan terbaru';

  @override
  String get acknowledgeTooltip => 'Konfirmasi';

  @override
  String ageRating(String rating) {
    return 'Rating usia: $rating';
  }

  @override
  String get risks => 'Risiko';

  @override
  String get saferAlternatives => 'Alternatif lebih aman';

  @override
  String get noInsightsYet => 'Belum ada wawasan untuk aplikasi ini';

  @override
  String get insightsLoadFailed =>
      'Tidak dapat memuat wawasan aplikasi. Periksa koneksi Anda dan coba lagi.';

  @override
  String get commandLock => 'Kunci';

  @override
  String get commandUnlock => 'Buka kunci';

  @override
  String get commandRing => 'Deringkan';

  @override
  String get commandStopRing => 'Hentikan dering';

  @override
  String get commandClearSos => 'Hapus SOS';

  @override
  String get commandPauseDevice => 'Jeda perangkat';

  @override
  String get commandResumeDevice => 'Lanjutkan perangkat';

  @override
  String get commandPausingDevice => 'Menjeda…';

  @override
  String get commandResumingDevice => 'Melanjutkan…';

  @override
  String get commandPauseInternet => 'Jeda internet';

  @override
  String get commandResumeInternet => 'Lanjutkan internet';

  @override
  String get scopeThisDevice => 'Perangkat ini';

  @override
  String get scopeAllDevices => 'Semua perangkat terpasang';

  @override
  String get deviceControlPending => 'Menunggu perangkat ini';

  @override
  String get deviceControlFailed =>
      'Perangkat ini tidak dapat menerapkan perubahan';

  @override
  String get commandBonusTime => 'Waktu tambahan';

  @override
  String get commandWindDown => 'Waktu tenang';

  @override
  String get commandLocateNow => 'Temukan sekarang';

  @override
  String get commandRulesUpdated => 'Pembaruan aturan';

  @override
  String get commandConsentGranted => 'Persetujuan diberikan';

  @override
  String get commandConsentRevoked => 'Persetujuan dicabut';

  @override
  String get statusConfirmed => 'Dikonfirmasi oleh perangkat';

  @override
  String get statusDelivered => 'Terkirim — menunggu konfirmasi perangkat';

  @override
  String get statusFailed => 'Tidak dapat dijalankan di perangkat';

  @override
  String get statusExpired => 'Kedaluwarsa sebelum terkirim';

  @override
  String get statusPending => 'Tertunda — menunggu perangkat';

  @override
  String get alertsTitle => 'Peringatan';

  @override
  String get noAlertsYet => 'Belum ada peringatan';

  @override
  String get alertsMarkAllRead => 'Tandai semua sudah dibaca';

  @override
  String alertsMarkAllReadFor(String name) {
    return 'Tandai semua sudah dibaca untuk $name';
  }

  @override
  String get alertsDismissAll => 'Tutup semua';

  @override
  String alertsDismissAllFor(String name) {
    return 'Tutup semua untuk $name';
  }

  @override
  String alertsMarkedRead(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count peringatan ditandai dibaca',
      one: '1 peringatan ditandai dibaca',
      zero: 'Tidak ada peringatan ditandai dibaca',
    );
    return '$_temp0';
  }

  @override
  String alertsDismissed(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count peringatan ditutup',
      one: '1 peringatan ditutup',
      zero: 'Tidak ada peringatan ditutup',
    );
    return '$_temp0';
  }

  @override
  String get loadMore => 'Muat lebih banyak';

  @override
  String get acknowledgeFailed =>
      'Tidak dapat menutup peringatan. Periksa koneksi Anda dan coba lagi.';

  @override
  String categoryLabel(String category) {
    return 'Kategori: $category';
  }

  @override
  String severityLabel(String severity) {
    return 'Tingkat: $severity';
  }

  @override
  String timeLabel(String time) {
    return 'Waktu: $time';
  }

  @override
  String get allowAction => 'Izinkan';

  @override
  String get blockThisApp => 'Blokir aplikasi ini';

  @override
  String get appBlockedSnack => 'Aplikasi diblokir';

  @override
  String get blockFailed =>
      'Tidak dapat memblokir aplikasi. Periksa koneksi Anda dan coba lagi.';

  @override
  String get severityCritical => 'Kritis';

  @override
  String get severityWarning => 'Peringatan';

  @override
  String get severityInfo => 'Info';

  @override
  String get alertCategoryWebThreat => 'Situs diblokir';

  @override
  String get alertCategoryAppBlocked => 'Aplikasi diblokir';

  @override
  String get alertCategoryScreenTime => 'Durasi layar';

  @override
  String get alertCategoryGeofence => 'Tempat';

  @override
  String get alertCategorySos => 'SOS';

  @override
  String get alertCategoryAiConcern => 'Konten mengkhawatirkan';

  @override
  String get alertCategoryCyberbullying => 'Perundungan';

  @override
  String get alertCategorySelfHarm => 'Menyakiti diri sendiri';

  @override
  String get alertCategoryGrooming => 'Grooming';

  @override
  String get alertCategoryTamper => 'Perlindungan';

  @override
  String get alertCategoryVpnDetected => 'VPN';

  @override
  String get alertCategoryInstallRequest => 'Aplikasi baru dipasang';

  @override
  String get alertCategoryUnknownContact => 'Kontak tidak dikenal';

  @override
  String get tabScreenTime => 'Durasi layar';

  @override
  String get tabWebFilter => 'Filter web';

  @override
  String get tabRoutines => 'Rutinitas';

  @override
  String dailyLimit(int minutes) {
    return 'Batas harian: $minutes mnt';
  }

  @override
  String weekendLimit(int minutes) {
    return 'Batas akhir pekan: $minutes mnt';
  }

  @override
  String get bedtime => 'Waktu tidur';

  @override
  String get starts => 'Mulai';

  @override
  String get ends => 'Selesai';

  @override
  String get schoolHours => 'Jam sekolah';

  @override
  String blockedNowBy(String reason, String time) {
    return 'Diblokir sekarang oleh $reason (hingga $time)';
  }

  @override
  String get weekdayMon => 'Sen';

  @override
  String get weekdayTue => 'Sel';

  @override
  String get weekdayWed => 'Rab';

  @override
  String get weekdayThu => 'Kam';

  @override
  String get weekdayFri => 'Jum';

  @override
  String get weekdaySat => 'Sab';

  @override
  String get weekdaySun => 'Min';

  @override
  String get recommendedProtection => 'Perlindungan yang disarankan';

  @override
  String get recommendedProtectionSubtitle =>
      'Blokir semua 13 kategori yang disarankan';

  @override
  String get disablingRecommended =>
      'Menonaktifkan kategori yang disarankan akan mengurangi perlindungan. Lanjutkan?';

  @override
  String get blockedCategories => 'Kategori diblokir';

  @override
  String get categoryPornography => 'Pornografi';

  @override
  String get categoryGambling => 'Perjudian';

  @override
  String get categoryDrugs => 'Narkoba';

  @override
  String get categoryViolence => 'Kekerasan';

  @override
  String get categoryWeapons => 'Senjata';

  @override
  String get categoryHate => 'Ujaran kebencian';

  @override
  String get categorySelfHarm => 'Menyakiti diri sendiri';

  @override
  String get categoryDating => 'Kencan';

  @override
  String get categorySocialMediaNsfw => 'Media sosial dewasa';

  @override
  String get categoryChatRandom => 'Obrolan acak';

  @override
  String get categoryProxiesVpn => 'Proksi & VPN';

  @override
  String get categoryWarez => 'Pembajakan';

  @override
  String get categoryAiChatbots => 'Chatbot AI';

  @override
  String get categoryLgbt => 'LGBT';

  @override
  String get categorySocialMedia => 'Media sosial';

  @override
  String get categoryChat => 'Obrolan';

  @override
  String get allowedDomainsLabel =>
      'Domain yang diizinkan (pisahkan dengan koma)';

  @override
  String get blockedDomainsLabel =>
      'Domain yang diblokir (pisahkan dengan koma)';

  @override
  String get enforceSafeSearch => 'Wajibkan SafeSearch';

  @override
  String get youtubeRestrictedMode => 'Mode Terbatas YouTube';

  @override
  String get youtubeRestrictedDesc =>
      'Menyembunyikan sebagian besar video dewasa. Filter bawaan YouTube bisa melewatkan beberapa video, jadi untuk lebih aman, blokir YouTube atau atur batas waktu di Aplikasi.';

  @override
  String get strict => 'Ketat';

  @override
  String get moderate => 'Sedang';

  @override
  String get off => 'Nonaktif';

  @override
  String get alwaysAllowed => 'Selalu diizinkan';

  @override
  String get alwaysAllowedDesc =>
      'Aplikasi ini tetap dapat dibuka saat waktu tidur, jam sekolah, jeda, dan rutinitas.';

  @override
  String get addPaymentApp => 'Tambah aplikasi pembayaran';

  @override
  String get bedtimeBlocksPayments =>
      'Waktu tidur juga memblokir aplikasi pembayaran seperti Samsung Pay atau Google Wallet. Jika keluarga Anda membutuhkannya di malam hari, tambahkan ke Selalu diizinkan di bawah.';

  @override
  String get noAlwaysAllowedApps => 'Belum ada aplikasi yang selalu diizinkan';

  @override
  String get addApp => 'Tambah aplikasi';

  @override
  String get addAppRule => 'Tambah aturan aplikasi';

  @override
  String get chooseInstalledApp => 'Pilih dari aplikasi anak';

  @override
  String get installedAppsTitle => 'Aplikasi terpasang';

  @override
  String get searchApps => 'Cari aplikasi';

  @override
  String get showSystemApps => 'Tampilkan aplikasi sistem';

  @override
  String get alreadyRuled => 'Sudah diatur';

  @override
  String get essentialAppRow =>
      'Selalu diizinkan (diperlukan untuk panggilan dan keamanan)';

  @override
  String get installedAppsEmpty => 'Belum ada aplikasi yang dilaporkan';

  @override
  String get installedAppsEmptyHint =>
      'Daftar akan muncul setelah perangkat anak melapor berikutnya (hingga 15 menit).';

  @override
  String get appInfoOffTitle => 'Tidak menerima aplikasi dan durasi layar';

  @override
  String get appInfoOffBody =>
      'Ponsel anak Anda tidak mengirimkannya. Untuk mengaktifkannya, buka OSRA Kids di ponsel tersebut dan selesaikan penyiapan. Anda memerlukan PIN orang tua. Aturan yang Anda tetapkan tetap berfungsi.';

  @override
  String get appInfoOffOlderList =>
      'Aplikasi yang ditampilkan di sini berasal dari saat daftar terakhir dikirim, jadi mungkin sudah tidak terbaru.';

  @override
  String get appPickerIosEmptyTitle => 'Belum ada aplikasi yang dipilih';

  @override
  String appPickerIosEmptyBody(Object child) {
    return 'Buka OSRA Kids di iPhone $child dan pilih aplikasi yang ingin Anda kelola. Aplikasi akan muncul di sini.';
  }

  @override
  String get installedAppsNoMatch =>
      'Tidak ada aplikasi yang cocok dengan pencarian Anda.';

  @override
  String get installedAppsLoadFailed =>
      'Tidak dapat memuat aplikasi terpasang. Periksa koneksi Anda dan coba lagi.';

  @override
  String get appNoLongerInstalled => 'Aplikasi sudah tidak terpasang';

  @override
  String get appNoLongerInstalledRemove =>
      'Aplikasi sudah tidak terpasang. Hapus';

  @override
  String get appNamePending => 'Nama belum tersedia';

  @override
  String get appNamePendingRemove => 'Nama belum tersedia. Hapus';

  @override
  String installedAppsTruncated(int count) {
    return 'Menampilkan $count aplikasi pertama.';
  }

  @override
  String get addAlwaysAllowedTitle => 'Tambah aplikasi selalu diizinkan';

  @override
  String get appNameLabel => 'Nama aplikasi';

  @override
  String get packageIdLabel => 'ID paket (mis. com.example.app)';

  @override
  String get limitPerDayLabel => 'Batas (menit/hari)';

  @override
  String get addRoutine => 'Tambah rutinitas';

  @override
  String get editRoutine => 'Edit rutinitas';

  @override
  String get nameLabel => 'Nama';

  @override
  String startTimeButton(String time) {
    return 'Mulai $time';
  }

  @override
  String endTimeButton(String time) {
    return 'Selesai $time';
  }

  @override
  String get blockedAppsLabel => 'Aplikasi diblokir (pisahkan dengan koma)';

  @override
  String get allowedAppsLabel => 'Aplikasi diizinkan (pisahkan dengan koma)';

  @override
  String get rulesSaved => 'Aturan disimpan';

  @override
  String get reportsTitle => 'Laporan';

  @override
  String get screenTimeWebHistoryTooltip => 'Durasi layar & riwayat web';

  @override
  String get sevenDays => '7 hari';

  @override
  String get thirtyDays => '30 hari';

  @override
  String get reportLoadFailed =>
      'Tidak dapat memuat laporan. Periksa koneksi Anda dan coba lagi.';

  @override
  String noActivityDays(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'Tidak ada aktivitas tercatat dalam $days hari terakhir',
      one: 'Tidak ada aktivitas tercatat dalam sehari terakhir',
    );
    return '$_temp0';
  }

  @override
  String get appUsage => 'Penggunaan aplikasi';

  @override
  String totalAverage(int total, int avg) {
    return 'Total $total mnt · rata-rata $avg mnt/hari';
  }

  @override
  String chartLegendRow(String app, int minutes) {
    return '$app: $minutes mnt';
  }

  @override
  String get noAppUsage => 'Tidak ada penggunaan aplikasi tercatat';

  @override
  String get noPerAppBreakdown => 'Penggunaan per aplikasi tidak tersedia';

  @override
  String get webSection => 'Web';

  @override
  String urlVisits(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count kunjungan URL',
      one: '1 kunjungan URL',
      zero: 'Tidak ada kunjungan URL',
    );
    return '$_temp0';
  }

  @override
  String get noBlockedDomains => 'Tidak ada domain diblokir';

  @override
  String blockedTimes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'diblokir $count×',
      one: 'diblokir sekali',
    );
    return '$_temp0';
  }

  @override
  String get safeSearchForced =>
      'Pencarian YouTube diwajibkan menggunakan SafeSearch';

  @override
  String get restrictedModeNote =>
      'Mode Terbatas memerlukan inspeksi HTTPS di PC anak (lihat panduan)';

  @override
  String get socialAndCommunication => 'Sosial & komunikasi';

  @override
  String socialConcerns(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count hal mengkhawatirkan',
      one: '1 hal mengkhawatirkan',
      zero: 'Tidak ada hal mengkhawatirkan',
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
      zero: 'Tidak ada panggilan',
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
      zero: 'Tidak ada SMS',
    );
    return '$_temp0';
  }

  @override
  String get screenTimeWebTitle => 'Durasi layar & web';

  @override
  String daysShort(int days) {
    return '$days hr';
  }

  @override
  String get couldNotLoadScreenTime =>
      'Tidak dapat memuat durasi layar. Periksa koneksi Anda dan coba lagi.';

  @override
  String noScreenTimeData(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'Tidak ada data durasi layar dalam $days hari terakhir',
      one: 'Tidak ada data durasi layar dalam sehari terakhir',
    );
    return '$_temp0';
  }

  @override
  String noScreenTimeRecorded(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'Tidak ada durasi layar tercatat dalam $days hari terakhir',
      one: 'Tidak ada durasi layar tercatat dalam sehari terakhir',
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
    return 'Total $total mnt selama $_temp0';
  }

  @override
  String fewerDaysReturned(int returned, int requested) {
    return 'Hanya $returned dari $requested hari yang diminta tersedia; menampilkan hari-hari tersebut apa adanya.';
  }

  @override
  String get dayByDay => 'Harian';

  @override
  String get browsingHistory => 'Riwayat penjelajahan';

  @override
  String get blockedOnly => 'Hanya yang diblokir';

  @override
  String get showLabel => 'Tampilkan';

  @override
  String get couldNotLoadBrowsing =>
      'Tidak dapat memuat riwayat penjelajahan. Periksa koneksi Anda dan coba lagi.';

  @override
  String noBlockedSites(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'Tidak ada situs diblokir dalam $days hari terakhir',
      one: 'Tidak ada situs diblokir dalam sehari terakhir',
    );
    return '$_temp0';
  }

  @override
  String noBrowsingHistory(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'Tidak ada riwayat penjelajahan dalam $days hari terakhir',
      one: 'Tidak ada riwayat penjelajahan dalam sehari terakhir',
    );
    return '$_temp0';
  }

  @override
  String showingLatestVisits(int limit) {
    return 'Menampilkan $limit kunjungan terbaru — naikkan batas untuk melihat lebih banyak.';
  }

  @override
  String get blocked => 'Diblokir';

  @override
  String get allowed => 'Diizinkan';

  @override
  String dayTooltip(String date, int minutes) {
    return '$date: $minutes mnt';
  }

  @override
  String get scanQr => 'Pindai kode QR ini dengan aplikasi OSRA Kids.';

  @override
  String get typeSixDigit =>
      'Jika kamera tidak dapat memindai, ketik kode 6 digit di bawah pada perangkat anak.';

  @override
  String get codeExpired => 'Kode kedaluwarsa';

  @override
  String get generateNewCode => 'Buat kode baru untuk melanjutkan pemasangan.';

  @override
  String pairingQrSemantics(String code) {
    return 'Kode QR pemasangan untuk $code';
  }

  @override
  String expiresIn(String time) {
    return 'Kedaluwarsa dalam $time';
  }

  @override
  String get regenerate => 'Buat ulang';

  @override
  String get copyCode => 'Salin kode';

  @override
  String get codeCopied => 'Kode disalin';

  @override
  String codeWorksOnce(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: 'Kode ini berlaku sekali dan kedaluwarsa setelah $minutes menit.',
      one: 'Kode ini berlaku sekali dan kedaluwarsa setelah 1 menit.',
    );
    return '$_temp0';
  }

  @override
  String get pairCodeError =>
      'Server tidak mengembalikan kode pemasangan yang dapat digunakan. Coba Buat ulang.';

  @override
  String get pairCreateError =>
      'Tidak dapat membuat kode pemasangan. Periksa koneksi Anda dan coba lagi.';

  @override
  String get pairConsentError =>
      'Server memerlukan persetujuan orang tua untuk anak ini sebelum dapat membuat kode pemasangan. Kembali dan tambahkan anak lagi, lalu coba ulang.';

  @override
  String get pairClaimTitle => 'Sebuah perangkat meminta bergabung';

  @override
  String pairClaimBody(String device) {
    return '$device ingin dipasangkan. Izinkan hanya jika itu perangkat yang ada di depan Anda.';
  }

  @override
  String get pairClaimDeny => 'Tolak';

  @override
  String get pairClaimAllowed =>
      'Diizinkan. Ponsel sedang menyelesaikan pemasangan…';

  @override
  String pairClaimPaired(String device) {
    return '$device telah dipasangkan.';
  }

  @override
  String get pairClaimDenied =>
      'Ditolak. Buat kode baru untuk memasangkan ponsel.';

  @override
  String get pairClaimError => 'Permintaan tidak berhasil diproses. Coba lagi.';

  @override
  String get pairClaimDataCleared =>
      'Data OSRA Kids di ponsel ini telah dihapus sehingga perlindungannya hilang. Izinkan hanya jika Anda memang mengharapkan ini.';

  @override
  String get appearanceTitle => 'Tampilan';

  @override
  String get themeLabel => 'Tema';

  @override
  String get appearanceDesc =>
      'Sistem mengikuti perangkat ini. Terang atau Gelap hanya berlaku untuk OSRA.';

  @override
  String followingDevice(String mode) {
    return 'Mengikuti perangkat (saat ini $mode).';
  }

  @override
  String get lightAlwaysOn => 'Tema terang selalu aktif.';

  @override
  String get darkAlwaysOn => 'Tema gelap selalu aktif.';

  @override
  String get languageLabel => 'Bahasa';

  @override
  String get languageDesc =>
      'Sistem mengikuti perangkat ini. Pilih bahasa untuk mengubahnya di OSRA saja.';

  @override
  String followingLanguage(String language) {
    return 'Mengikuti perangkat (saat ini $language).';
  }

  @override
  String get englishAlwaysOn => 'Bahasa Inggris selalu aktif.';

  @override
  String get arabicAlwaysOn => 'Bahasa Arab selalu aktif.';

  @override
  String get monitoring => 'Pemantauan';

  @override
  String get monitoringSaved => 'Pemantauan disimpan';

  @override
  String get saveFailed =>
      'Tidak dapat menyimpan perubahan. Periksa koneksi Anda dan coba lagi.';

  @override
  String get saveFailedServer =>
      'Tidak dapat menyimpan perubahan Anda. Perubahan masih tersimpan di layar — coba lagi.';

  @override
  String unsentChildPause(String child) {
    return 'Tidak dapat menjeda internet untuk $child.';
  }

  @override
  String unsentChildResume(String child) {
    return 'Tidak dapat melanjutkan internet untuk $child.';
  }

  @override
  String unsavedChildChange(String child) {
    return 'Tidak dapat menyimpan perubahan Anda untuk $child.';
  }

  @override
  String get unsavedChildChangeOpen => 'Buka';

  @override
  String get saveMonitoring => 'Simpan pemantauan';

  @override
  String get concerns => 'Hal mengkhawatirkan';

  @override
  String get flagVoteQuestion => 'Apakah OSRA tepat menandai ini?';

  @override
  String get flagVoteConcerning => 'Mengkhawatirkan';

  @override
  String get flagVoteNotConcerning => 'Tidak mengkhawatirkan';

  @override
  String get flagVoteHelp =>
      'Jawaban Anda membantu OSRA memeriksa pesan dengan lebih baik.';

  @override
  String get ownerPresenceBody =>
      'Buka kunci ponsel untuk menyimpan perubahan pada pengaturan keluarga Anda.';

  @override
  String get ownerPresenceCancelled =>
      'Tidak ada perubahan yang disimpan. Konfirmasi identitas Anda untuk menyimpan.';

  @override
  String get ownerPresenceNoLockTitle => 'Atur kunci layar terlebih dahulu';

  @override
  String get ownerPresenceNoLockBody =>
      'Untuk menjaga keamanan pengaturan keluarga Anda, OSRA hanya menyimpan perubahan setelah Anda membuka kunci ponsel ini. Tambahkan PIN, pola, sidik jari, atau pengenalan wajah di Pengaturan, lalu kembali lagi.';

  @override
  String get flagVoteThanks => 'Terima kasih, dicatat';

  @override
  String get socialMuteSenderMuted =>
      'Peringatan pesan teks berulang dari pengirim ini dibisukan.';

  @override
  String get socialMuteTemplateSuppressed =>
      'Peringatan untuk pesan serupa dari pengirim ini dibisukan selama 7 hari.';

  @override
  String get socialMuteNone =>
      'Terima kasih, jawaban Anda telah disimpan. Tidak ada peringatan yang dibisukan.';

  @override
  String flagVoteBy(String name, String vote) {
    return '$name: $vote';
  }

  @override
  String get flagVoteA11yConcerning => 'Tandai sebagai mengkhawatirkan';

  @override
  String get flagVoteA11yNotConcerning =>
      'Tandai sebagai tidak mengkhawatirkan';

  @override
  String get flagVoteClear => 'Hapus penilaian';

  @override
  String get flagVoteCleared => 'Penilaian dihapus';

  @override
  String get flagVoteA11yClear => 'Hapus penilaian Anda pada pesan ini';

  @override
  String get vaultTrustCopy =>
      'Cuplikan dikirim melalui koneksi terenkripsi dan disimpan terenkripsi di server OSRA.';

  @override
  String get noConcernsDetected => 'Tidak ada hal mengkhawatirkan terdeteksi';

  @override
  String get unknownContact => 'Kontak tidak dikenal';

  @override
  String get unknownApp => 'Aplikasi tidak dikenal';

  @override
  String get noPreviewAvailable => 'Pratinjau tidak tersedia';

  @override
  String get viewInDecryptionVault => 'Lihat detail';

  @override
  String get socialMessage => 'Pesan sosial';

  @override
  String get callsAndTexts => 'Panggilan telepon & SMS';

  @override
  String get iosNoCallMonitoring =>
      'iOS tidak mendukung pemantauan panggilan telepon atau SMS.';

  @override
  String get noCallsOrTexts => 'Belum ada panggilan telepon atau SMS';

  @override
  String get activityLockRow => 'Perangkat terkunci';

  @override
  String activityLockRowDetail(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Layar kunci muncul $count kali',
      one: 'Layar kunci muncul sekali',
      zero: 'Layar kunci tidak muncul',
    );
    return '$_temp0';
  }

  @override
  String get unknownNumber => 'Nomor tidak dikenal';

  @override
  String get trustedContacts => 'Kontak tepercaya';

  @override
  String get trustedContactsDesc =>
      'Nomor di sini tidak pernah memicu peringatan sosial.';

  @override
  String get phoneNumberLabel => 'Nomor telepon';

  @override
  String get saveAllowlist => 'Simpan daftar izin';

  @override
  String get allowlistSaved => 'Daftar izin disimpan';

  @override
  String get relativeJustNow => 'baru saja';

  @override
  String relativeMinutesAgo(int count) {
    return '$count mnt lalu';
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
    return 'lebih dari $count jam lalu';
  }

  @override
  String relativeDaysAgo(int count) {
    return '$count hari lalu';
  }

  @override
  String get decryptedVaultContent => 'Pesan';

  @override
  String get encryptedFamilyVault => 'Disimpan terenkripsi';

  @override
  String get decryptedContent => 'Cuplikan';

  @override
  String get copy => 'Salin';

  @override
  String get contentCopied => 'Konten disalin ke papan klip';

  @override
  String get noPreviewContent => 'Tidak ada konten pratinjau tersedia';

  @override
  String get detectedConcernTypes =>
      'Jenis hal mengkhawatirkan yang terdeteksi';

  @override
  String get commandDeliveryTitle => 'Pengiriman perintah';

  @override
  String get couldNotLoadChild => 'Tidak dapat memuat data anak ini';

  @override
  String get noDevicesForChild =>
      'Belum ada perangkat terdaftar untuk anak ini';

  @override
  String get deliveryExplanation =>
      'Perintah dikonfirmasi hanya ketika perangkat anak melapor kembali. Terkirim berarti perangkat sudah menerimanya, tetapi belum mengonfirmasi telah dijalankan.';

  @override
  String get couldNotLoadCommandHistory =>
      'Tidak dapat memuat riwayat perintah. Periksa koneksi Anda dan coba lagi.';

  @override
  String createdEvent(String time) {
    return 'Dibuat $time';
  }

  @override
  String deliveredEvent(String time) {
    return 'Terkirim $time';
  }

  @override
  String confirmedEvent(String time) {
    return 'Dikonfirmasi $time';
  }

  @override
  String get mfaMenu => 'Verifikasi dua langkah';

  @override
  String get mfaSettingsTitle => 'Verifikasi dua langkah';

  @override
  String get mfaStatusOn => 'Aktif';

  @override
  String get mfaStatusOff => 'Nonaktif';

  @override
  String get mfaSettingsStatusOn => 'Verifikasi dua langkah aktif.';

  @override
  String get mfaSettingsStatusOff => 'Verifikasi dua langkah nonaktif.';

  @override
  String get mfaSettingsExplanation =>
      'Saat aktif, masuk memerlukan kode dari aplikasi autentikator selain kata sandi Anda.';

  @override
  String get mfaSetupAuthenticator => 'Atur autentikator';

  @override
  String get mfaReplaceAuthenticator => 'Ganti autentikator';

  @override
  String get mfaRecoveryCodesTitle => 'Kode pemulihan';

  @override
  String get mfaRecoveryCodesExplanation =>
      'Sepuluh kode sekali pakai. Setiap kode memungkinkan Anda masuk sekali jika Anda kehilangan autentikator.';

  @override
  String get mfaRegenerateCodes => 'Buat kode pemulihan baru';

  @override
  String get mfaRegenerateWarning =>
      'Membuat kode baru akan menggantikan kode lama. Kode lama langsung tidak berlaku.';

  @override
  String get mfaSessionNotice =>
      'Sesi Anda berakhir saat verifikasi dua langkah diaktifkan. Masuk lagi dengan autentikator baru Anda.';

  @override
  String get forgotPasswordLink => 'Lupa kata sandi?';

  @override
  String get forgotPasswordTitle => 'Atur ulang kata sandi Anda';

  @override
  String get forgotPasswordIntro =>
      'Masukkan email akun Anda. Kami akan mengirimkan tautan untuk memilih kata sandi baru. Tautan berlaku selama 15 menit.';

  @override
  String get forgotPasswordSubmit => 'Kirim tautan';

  @override
  String get forgotPasswordSent =>
      'Jika ada akun yang menggunakan email ini, tautan untuk memilih kata sandi baru sedang dikirim. Periksa kotak masuk dan folder spam Anda.';

  @override
  String get forgotPasswordBackToSignIn => 'Kembali ke halaman masuk';

  @override
  String get forgotPasswordEmailRequired => 'Masukkan email Anda.';

  @override
  String get forgotPasswordInvalidEmail =>
      'Periksa alamat email Anda dan coba lagi.';

  @override
  String get forgotPasswordUnavailable =>
      'Kami tidak dapat mengirim tautan saat ini. Coba lagi sebentar lagi.';

  @override
  String get forgotPasswordNetwork =>
      'Tidak dapat terhubung ke OSRA. Periksa koneksi Anda dan coba lagi.';

  @override
  String get mfaEnabledOtherDevicesSignedOut =>
      'Verifikasi dua langkah aktif. Perangkat Anda yang lain telah dikeluarkan.';

  @override
  String get mfaReauthTitle => 'Konfirmasi identitas Anda';

  @override
  String get mfaReauthCode => 'Kode autentikator';

  @override
  String get mfaReauthRequired =>
      'Masukkan kata sandi Anda atau kode autentikator saat ini.';

  @override
  String get mfaReauthFailed => 'Kata sandi atau kode tersebut tidak diterima.';

  @override
  String get mfaReauthBoth =>
      'Masukkan kata sandi Anda dan kode autentikator saat ini.';

  @override
  String get mfaReauthPasswordExplanation =>
      'Masukkan kata sandi akun Anda untuk membuat kode pemulihan baru.';

  @override
  String get mfaReauthPasswordRequired => 'Masukkan kata sandi Anda.';

  @override
  String get mfaReauthPasswordFailed => 'Kata sandi tersebut tidak diterima.';

  @override
  String get mfaEnrollTitle => 'Atur verifikasi dua langkah';

  @override
  String get mfaEnrollIntro =>
      'Pindai kode ini dengan aplikasi autentikator, lalu masukkan kode enam digit yang ditampilkan.';

  @override
  String get mfaEnrollManual =>
      'Tidak dapat memindai? Masukkan kunci ini di aplikasi:';

  @override
  String get mfaSecretCopied => 'Kunci disalin';

  @override
  String get mfaSecretSemantics => 'Kunci pengaturan autentikator';

  @override
  String get mfaEnrollAfterRecovery =>
      'Atur autentikator baru untuk akun ini. Sebelum Anda memverifikasinya, verifikasi dua langkah tetap nonaktif.';

  @override
  String get mfaCodeFieldLabel => 'Kode enam digit';

  @override
  String get mfaVerify => 'Aktifkan verifikasi dua langkah';

  @override
  String get mfaVerifying => 'Memeriksa…';

  @override
  String get mfaInvalidCode =>
      'Kode tersebut tidak diterima. Periksa jam di ponsel Anda dan coba kode berikutnya.';

  @override
  String get mfaNotEnrolled =>
      'Pengaturan ini tidak berfungsi lagi. Mulai lagi.';

  @override
  String get mfaSessionError =>
      'Sesi Anda berakhir. Masuk lagi lalu coba ulang.';

  @override
  String get mfaRecoveryExpired =>
      'Sesi pemulihan ini telah berakhir. Mulai pemulihan lagi.';

  @override
  String get mfaTooManyAttempts =>
      'Terlalu banyak percobaan. Tunggu sebentar dan coba lagi.';

  @override
  String get mfaNetworkError =>
      'Tidak dapat terhubung ke OSRA. Periksa koneksi internet Anda dan coba lagi.';

  @override
  String get mfaRequestFailed => 'Permintaan gagal. Coba lagi.';

  @override
  String get mfaEnrollError =>
      'Tidak dapat membuat kunci autentikator. Coba lagi.';

  @override
  String get mfaNoRecoveryCodes =>
      'Server tidak mengembalikan kode pemulihan. Coba lagi sebelum meninggalkan layar ini.';

  @override
  String get mfaCodesTitle => 'Simpan kode pemulihan Anda';

  @override
  String get mfaCodesIntro =>
      'Sepuluh kode ini tidak akan ditampilkan lagi. Catat atau salin ke tempat yang aman.';

  @override
  String get mfaCopyAllCodes => 'Salin semua kode';

  @override
  String get mfaCodesCopied => 'Kode pemulihan disalin';

  @override
  String get mfaCodesSavedCheckbox => 'Saya sudah menyimpan kode ini';

  @override
  String get mfaCodesConfirm => 'Saya sudah menyimpan kode ini';

  @override
  String get mfaCodesLeaveTitle => 'Keluar tanpa menyimpan?';

  @override
  String get mfaCodesLeaveBody =>
      'Kode ini tidak dapat ditampilkan lagi. Jika Anda keluar sekarang, Anda harus membuat kumpulan kode baru dari pengaturan.';

  @override
  String get mfaCodesStay => 'Tetap di sini';

  @override
  String get mfaCodesLeave => 'Tetap keluar';

  @override
  String mfaCodesIssuedAt(String date) {
    return 'Dibuat $date';
  }

  @override
  String mfaRecoveryCodeSemantics(int index) {
    return 'Kode pemulihan $index';
  }

  @override
  String get mfaRecoveryLink => 'Kehilangan autentikator Anda?';

  @override
  String get mfaRecoveryTitle => 'Pulihkan akun Anda';

  @override
  String get mfaRecoveryIntro =>
      'Masukkan email, kata sandi, dan satu kode pemulihan yang belum digunakan untuk akun ini. Ini akan menonaktifkan verifikasi dua langkah agar Anda dapat mengaturnya lagi.';

  @override
  String get mfaRecoveryCodeLabel => 'Kode pemulihan';

  @override
  String get mfaRecoveryCodeHint => 'XXXX-XXXX-XXXX-XXXX';

  @override
  String get mfaRecoverySubmit => 'Pulihkan akun';

  @override
  String get mfaRecoveryInvalid =>
      'Email, kata sandi, atau kode pemulihan salah.';

  @override
  String get mfaRecoveryNoToken =>
      'Server tidak mengembalikan sesi pemulihan. Coba lagi.';

  @override
  String get mfaFieldsRequired => 'Isi email, kata sandi, dan kode pemulihan.';

  @override
  String get onboardingWelcomeTitle => 'Selamat datang di OSRA';

  @override
  String get onboardingWelcomeBody =>
      'Atur perlindungan untuk anak Anda dalam tiga langkah singkat. Hanya butuh sekitar lima menit.';

  @override
  String get onboardingGetStarted => 'Mulai';

  @override
  String get onboardingSignInTitle => 'Masuk atau buat akun';

  @override
  String get onboardingSignInBody =>
      'Akun ini mengontrol perlindungan anak Anda. Masuk, atau buat akun keluarga Anda di bawah.';

  @override
  String get onboardingWrongPassword =>
      'Email atau kata sandi salah. Periksa kembali dan coba lagi.';

  @override
  String get onboardingInvalidMfaCode =>
      'Kode autentikasi tersebut tidak diterima. Periksa kodenya dan coba lagi.';

  @override
  String get onboardingNoNetwork =>
      'Tidak dapat terhubung ke OSRA. Periksa koneksi internet Anda dan coba lagi.';

  @override
  String get onboardingChildTitle => 'Tambah anak Anda';

  @override
  String get onboardingChildIntro =>
      'Masukkan nama dan tanggal lahir anak Anda. Pilih cara Anda memberikan persetujuan orang tua — server memerlukan persetujuan sebelum anak dapat ditambahkan.';

  @override
  String get onboardingChildNameRequired => 'Masukkan nama anak Anda.';

  @override
  String get onboardingAddChildContinue => 'Tambah anak dan lanjutkan';

  @override
  String get onboardingChildPrivacy =>
      'Nama dan tanggal lahir anak Anda disimpan di server OSRA. Nama hanya digunakan untuk perlindungan dan laporan. Tanggal lahir hanya digunakan untuk menerapkan aturan usia dan mengakhiri perlindungan saat anak Anda menjadi dewasa.';

  @override
  String get onboardingExistingChildren =>
      'Akun Anda sudah memiliki data anak. Lanjutkan untuk memasangkan perangkat.';

  @override
  String get onboardingConsentRequired =>
      'Server memerlukan persetujuan orang tua untuk anak ini. Periksa detail persetujuan dan coba lagi.';

  @override
  String get onboardingOwnerOnly =>
      'Hanya pemilik keluarga yang dapat menambahkan anak. Masuk dengan akun pemilik atau minta pemilik menambahkannya.';

  @override
  String get onboardingChildInvalid =>
      'Server tidak dapat menambahkan anak ini. Periksa nama dan tanggal lahir, lalu coba lagi.';

  @override
  String get onboardingChildFailed =>
      'Tidak dapat menambahkan anak Anda. Periksa koneksi Anda dan coba lagi.';

  @override
  String get onboardingLeaveTitle => 'Kembali ke halaman masuk?';

  @override
  String get onboardingLeaveBody =>
      'Anda akan keluar dari akun. Semua yang sudah Anda tambahkan tetap tersimpan di akun Anda.';

  @override
  String get onboardingLeaveStay => 'Tetap di sini';

  @override
  String get onboardingLeaveConfirm => 'Keluar';

  @override
  String get onboardingPairTitle => 'Pasangkan perangkatnya';

  @override
  String onboardingPairIntro(String childName) {
    return 'Buka OSRA Kids di ponsel $childName lalu pilih Pasangkan dengan kode.';
  }

  @override
  String get onboardingPairSteps =>
      'Pindai kode QR ini, atau ketik enam digit di bawah jika kamera tidak dapat memindainya. Anda tidak perlu memberikan kata sandi Anda kepada orang yang memegang ponsel.';

  @override
  String get onboardingPairConfirm => 'Anak saya sudah selesai memasangkan';

  @override
  String get onboardingPairWaiting =>
      'Belum terpasang. Minta anak Anda menyelesaikannya di ponselnya, lalu ketuk lagi.';

  @override
  String get onboardingPairCheckFailed =>
      'Belum dapat memeriksa pemasangan. Periksa koneksi Anda dan ketuk lagi.';

  @override
  String get onboardingPairLater => 'Atur nanti';

  @override
  String get onboardingPairLaterNote =>
      'Anda dapat memasangkan dari dasbor kapan pun ponsel siap. Perlindungan dimulai setelah pemasangan.';

  @override
  String pairingCodeSemantics(String code) {
    return 'Kode pemasangan $code';
  }

  @override
  String get onboardingDoneStepTitle => 'Penyiapan';

  @override
  String get onboardingDoneTitle => 'Semua sudah siap';

  @override
  String get onboardingDoneBody =>
      'Anak Anda telah ditambahkan dan perangkatnya telah dipasangkan. Buka dasbor untuk melihat statusnya.';

  @override
  String get onboardingDonePendingTitle => 'Satu langkah lagi';

  @override
  String get onboardingDonePendingBody =>
      'Anak Anda telah ditambahkan, tetapi ponselnya belum dipasangkan. Anda dapat memasangkannya kapan saja dari dasbor.';

  @override
  String get onboardingGoToDashboard => 'Buka dasbor';

  @override
  String p06ProgressTitle(String childName) {
    return 'Selesaikan penyiapan perangkat $childName';
  }

  @override
  String p06ProgressCount(String confirmed, String total) {
    return '$confirmed dari $total dikonfirmasi';
  }

  @override
  String get p06ConfirmedOnPhone => 'Dikonfirmasi';

  @override
  String get p06WaitingForPhone => 'Menunggu';

  @override
  String get p06ShowMeHow => 'Tunjukkan caranya';

  @override
  String p06GuideTitle(String childName) {
    return 'Selesaikan langkah ini di perangkat $childName';
  }

  @override
  String p06GuideBody(String childName) {
    return 'Buka OSRA Kids di perangkat $childName dan izinkan setiap item di sana. Layar ini diperbarui otomatis saat setiap item dikonfirmasi.';
  }

  @override
  String get p06BatteryWarning =>
      'Ponsel ini mungkin menghentikan OSRA Kids untuk menghemat baterai. Izinkan OSRA Kids berjalan di latar belakang.';

  @override
  String p06AdminWarning(String childName) {
    return 'Akun $childName di komputer ini adalah administrator, sehingga dapat menonaktifkan OSRA. Gunakan akun standar untuk perlindungan penuh.';
  }

  @override
  String get p06NotYetIphone => 'Belum tersedia di iPhone';

  @override
  String get onboardingFinishSetupTitle => 'Selesaikan penyiapan';

  @override
  String onboardingFinishSetupBody(String childName) {
    return 'Pasangkan ponsel $childName untuk memulai perlindungan.';
  }

  @override
  String get onboardingPairNow => 'Pasangkan sekarang';

  @override
  String get consentRecordSummary => 'Metode, tanggal, dan pencabutan';

  @override
  String consentStatusSubtitle(String childName) {
    return 'Data yang tercatat di server untuk $childName.';
  }

  @override
  String get consentStateActive => 'Aktif';

  @override
  String get consentStateExpiring => 'Segera kedaluwarsa';

  @override
  String get consentStateExpired => 'Kedaluwarsa';

  @override
  String get consentStateRevoked => 'Dicabut';

  @override
  String get consentStateMismatch => 'Wilayah tidak cocok';

  @override
  String get consentStateNone => 'Tidak ada catatan persetujuan';

  @override
  String get consentStateActiveDetail =>
      'Pemantauan dan pengumpulan data diizinkan berdasarkan catatan ini.';

  @override
  String consentStateExpiringDetail(String date) {
    return 'Catatan ini kedaluwarsa pada $date. Pengumpulan data dan peringatan berhenti setelah tanggal tersebut kecuali persetujuan diberikan lagi.';
  }

  @override
  String consentStateExpiredDetail(String date) {
    return 'Catatan ini kedaluwarsa pada $date. Pemantauan dan pengumpulan data dihentikan hingga persetujuan diberikan lagi.';
  }

  @override
  String consentStateRevokedDetail(String date) {
    return 'Persetujuan dicabut pada $date. Pemantauan dan pengumpulan data dihentikan hingga persetujuan diberikan lagi.';
  }

  @override
  String consentStateMismatchDetail(String record, String family) {
    return 'Yurisdiksi catatan ini ($record) tidak cocok dengan wilayah keluarga Anda ($family), sehingga tidak dapat mengizinkan pemantauan.';
  }

  @override
  String get consentStateNoneDetail =>
      'Belum ada persetujuan orang tua yang tercatat untuk anak ini. Pemantauan dan pengumpulan data memerlukan catatan yang aktif.';

  @override
  String get consentJurisdictionLabel => 'Yurisdiksi';

  @override
  String get consentGrantedLabel => 'Diberikan';

  @override
  String get consentExpiryLabel => 'Kedaluwarsa';

  @override
  String get consentNoExpiry => 'Tanpa batas waktu';

  @override
  String get consentThirdPartyLabel => 'Berbagi dengan pihak ketiga';

  @override
  String get consentSharingOn => 'Aktif';

  @override
  String get consentSharingOff => 'Nonaktif';

  @override
  String get consentRevokedLabel => 'Dicabut';

  @override
  String get consentNotRevoked => 'Tidak dicabut';

  @override
  String get consentCurrentRecord => 'Catatan saat ini';

  @override
  String get consentHistorySection => 'Catatan sebelumnya';

  @override
  String consentHistoryGranted(String method, String date) {
    return '$method · diberikan $date';
  }

  @override
  String consentHistoryRevoked(String date) {
    return 'dicabut $date';
  }

  @override
  String consentHistoryExpired(String date) {
    return 'kedaluwarsa $date';
  }

  @override
  String get consentHistoryActive => 'aktif';

  @override
  String get consentLoadFailed =>
      'Tidak dapat memuat catatan persetujuan. Periksa koneksi Anda dan coba lagi.';

  @override
  String get consentGrantTitle => 'Berikan persetujuan lagi';

  @override
  String get consentGrantAction => 'Berikan persetujuan';

  @override
  String get consentGrantNote =>
      'Pemantauan tetap berhenti hingga ada catatan persetujuan baru. Memberikan persetujuan lagi akan melanjutkan pengumpulan data di perangkat anak ini.';

  @override
  String consentGrantRegion(String region) {
    return 'Dicatat dengan wilayah keluarga Anda ($region). Catatan dari wilayah lain tidak dapat mengizinkan pemantauan.';
  }

  @override
  String get consentGrantDone =>
      'Persetujuan tercatat. Pemantauan dilanjutkan di perangkat anak ini.';

  @override
  String get consentGrantFailed =>
      'Persetujuan tidak tercatat. Periksa koneksi Anda dan coba lagi.';

  @override
  String get consentGrantForbidden =>
      'Hanya pemilik keluarga yang dapat memberikan persetujuan.';

  @override
  String get consentGrantBusy => 'Menyimpan…';

  @override
  String get consentRenewTitle => 'Perpanjang persetujuan';

  @override
  String get consentRenewNote =>
      'Persetujuan segera berakhir. Perpanjang sekarang agar pemantauan tetap berjalan tanpa jeda.';

  @override
  String get consentRegrantNotice =>
      'Konfirmasi bahwa Anda adalah orang tua atau wali anak ini.';

  @override
  String get consentWithdrawAction => 'Cabut persetujuan';

  @override
  String get consentWithdrawOnlyOwner =>
      'Hanya pemilik keluarga yang dapat mencabut persetujuan.';

  @override
  String get consentWithdrawUnavailable =>
      'Tidak ada catatan persetujuan aktif yang dapat dicabut.';

  @override
  String get consentWithdrawNote =>
      'Mencabut persetujuan akan menghentikan pemantauan. Tindakan ini tidak menghapus data yang sudah dikumpulkan.';

  @override
  String get consentRevokeTitle => 'Cabut persetujuan?';

  @override
  String consentRevokeWarning(String childName) {
    return 'Tindakan ini menghentikan pemantauan untuk $childName. Perangkat tetap terpasang, dan persetujuan dapat diberikan lagi nanti.';
  }

  @override
  String get consentRevokeStopsTitle => 'Yang langsung berhenti';

  @override
  String get consentRevokeStopsCollection =>
      'Pengumpulan data baru berhenti: lokasi, aktivitas aplikasi dan web, serta pemindaian obrolan.';

  @override
  String get consentRevokeStopsAlerts =>
      'Peringatan keamanan berhenti, termasuk peringatan SOS, durasi layar, dan situs diblokir.';

  @override
  String get consentRevokeStopsRules =>
      'Pemantauan dijeda di semua perangkat. Aturan yang disimpan tetap ada, tetapi tidak diterapkan hingga persetujuan diberikan lagi.';

  @override
  String get consentRevokeKeepsSafe =>
      'Membuka kunci dan melanjutkan perangkat anak Anda tetap berfungsi saat persetujuan dicabut.';

  @override
  String get consentRevokeDataTitle =>
      'Yang terjadi pada data yang sudah dikumpulkan';

  @override
  String get consentRevokeDataRetained =>
      'Tidak ada yang dihapus atau dianonimkan sekarang. Laporan, peringatan, dan riwayat lokasi yang sudah dikumpulkan tetap tersimpan di akun keluarga Anda sampai jangka waktu di bawah ini berakhir.';

  @override
  String get consentRevokeDataRetention =>
      'Riwayat lokasi, dan lokasi apa pun yang dikirim bersama SOS, dihapus setelah 30 hari. Aktivitas aplikasi dan situs web, pencarian, serta cuplikan pesan dihapus setelah 90 hari. Peringatan dan total harian penggunaan aplikasi dihapus setelah 12 bulan. Jika Anda menghapus profil anak atau akun keluarga Anda, data ini dihapus lebih awal.';

  @override
  String get consentRevokeDataErase =>
      'Menghapus profil anak Anda adalah tindakan terpisah yang langsung menghapus datanya dari akun keluarga Anda. Cadangan terenkripsi kedaluwarsa setelah 14 hari. Penghapusan ini bukan bagian dari pencabutan persetujuan.';

  @override
  String consentRevokeTypePrompt(String childName) {
    return 'Ketik $childName untuk mengonfirmasi';
  }

  @override
  String get consentRevokeTypeHint => 'Nama harus sesuai.';

  @override
  String consentRevokeMismatch(String childName) {
    return 'Tidak sesuai dengan $childName.';
  }

  @override
  String get consentRevokeSubmit => 'Cabut persetujuan sekarang';

  @override
  String get consentRevokeCancel => 'Pertahankan persetujuan';

  @override
  String get consentRevokeBusy => 'Mencabut…';

  @override
  String get consentRevokeFailed =>
      'Tidak dapat mencabut persetujuan. Tidak ada yang berubah. Periksa koneksi Anda dan coba lagi.';

  @override
  String get consentRevokeForbidden =>
      'Hanya pemilik keluarga yang dapat mencabut persetujuan. Tidak ada yang berubah.';

  @override
  String get consentRevokeDone => 'Persetujuan dicabut. Pemantauan dijeda.';

  @override
  String get consentRevokeNoActive =>
      'Tidak ada catatan persetujuan yang aktif. Tidak ada yang berubah.';

  @override
  String consentRevokeDevices(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Sinyal jeda diantrekan untuk $count perangkat.',
      one: 'Sinyal jeda diantrekan untuk 1 perangkat.',
      zero: 'Tidak ada perangkat yang terhubung.',
    );
    return '$_temp0';
  }

  @override
  String get consentChildNameMissing =>
      'Tidak dapat memuat nama anak Anda. Kembali dan coba lagi.';

  @override
  String get refresh => 'Segarkan';

  @override
  String get searchSafetyTitle => 'Keamanan pencarian';

  @override
  String get searchSafetyLoadFailed =>
      'Tidak dapat memuat aktivitas pencarian. Periksa koneksi Anda dan coba lagi.';

  @override
  String get searchSafetyEmptyTitle => 'Tidak ada pencarian ditandai';

  @override
  String get searchSafetyEmptyBody =>
      'Penerapan SafeSearch dan pemeriksaan konten aktif di semua browser dan aplikasi yang didukung.';

  @override
  String get searchSafetyVaultNotice =>
      'OSRA menyimpan pencarian dalam bentuk terenkripsi dan memeriksanya untuk menemukan tanda bahaya.';

  @override
  String searchSafetyFlaggedCount(int count) {
    return 'Pencarian ditandai ($count)';
  }

  @override
  String get searchSafetyEngineFallback => 'Pencarian';

  @override
  String get searchSafetyEmptyQuery => '(Kueri kosong)';

  @override
  String get searchSafetyViewVault => 'Lihat detail';

  @override
  String searchSafetyVaultTitle(String query) {
    return 'Pencarian: \"$query\"';
  }

  @override
  String get digestPrefsTitle => 'Preferensi ringkasan';

  @override
  String get digestPrefsLoadFailed =>
      'Tidak dapat memuat pengaturan ringkasan. Periksa koneksi Anda dan coba lagi.';

  @override
  String get digestPrefsDailyTitle => 'Ringkasan email harian';

  @override
  String get digestPrefsDailyBody => 'Ringkasan singkat setiap malam';

  @override
  String get digestPrefsWeeklyTitle => 'Ringkasan email mingguan';

  @override
  String get digestPrefsWeeklyBody => 'Ringkasan lebih lengkap seminggu sekali';

  @override
  String get digestPrefsPushTitle => 'Notifikasi push';

  @override
  String get digestPrefsPushBody =>
      'Peringatan penting sebagai notifikasi push';

  @override
  String get digestPrefsEmailsLabel => 'Email ringkasan';

  @override
  String get digestPrefsEmailsHelper => 'Untuk mengirim ringkasan aktivitas';

  @override
  String get digestPrefsAddEmail => 'Tambah email';

  @override
  String get digestPrefsConfirmationSent =>
      'Konfirmasi terkirim — alamat ini tidak akan menerima ringkasan sebelum dikonfirmasi';

  @override
  String get digestPrefsNotSent =>
      'Tidak terkirim. Simpan lagi untuk mencoba ulang.';

  @override
  String get digestPrefsConfirmationLimited =>
      'Belum terkirim: terlalu banyak konfirmasi yang menunggu. Coba lagi besok.';

  @override
  String get digestPrefsTimezoneTitle =>
      'Zona waktu ringkasan (jam kirim lokal)';

  @override
  String get digestPrefsTimezoneLabel => 'Zona waktu';

  @override
  String get digestPrefsTimezoneLoading => 'Memuat…';

  @override
  String get digestPrefsSendHour =>
      'Ringkasan dikirim pada jam yang ditampilkan di bawah ini, sesuai zona waktu lokal Anda.';

  @override
  String get digestPrefsSavingSuffix => 'menyimpan…';

  @override
  String get digestPrefsSaving => 'Menyimpan…';

  @override
  String get digestPrefsSave => 'Simpan preferensi';

  @override
  String get digestPrefsRendering => 'Membuat pratinjau…';

  @override
  String get digestPrefsSendNow => 'Kirim ringkasan uji coba sekarang';

  @override
  String get digestPrefsSaved => 'Preferensi ringkasan disimpan';

  @override
  String get digestPrefsSaveFailed =>
      'Tidak dapat menyimpan pengaturan ringkasan. Periksa koneksi Anda dan coba lagi.';

  @override
  String digestPrefsTimezoneSet(String zone) {
    return 'Zona waktu ringkasan diatur ke $zone';
  }

  @override
  String get digestPrefsTimezoneFailed =>
      'Tidak dapat memperbarui zona waktu. Periksa koneksi Anda dan coba lagi.';

  @override
  String get digestPrefsTestTitle => 'Ringkasan uji coba';

  @override
  String get digestPrefsClose => 'Tutup';

  @override
  String get digestPrefsSendFailed =>
      'Tidak dapat mengirim ringkasan uji coba. Periksa koneksi Anda dan coba lagi.';

  @override
  String get digestPrefsNoDigests => 'Tidak ada ringkasan yang dibuat';

  @override
  String get digestPrefsChildFallback => 'Anak';

  @override
  String get mfaResetTitle => 'Atur ulang verifikasi dua langkah';

  @override
  String get mfaResetIntro =>
      'Gunakan ini hanya jika Anda kehilangan aplikasi autentikator dan semua kode pemulihan. Anda memerlukan kata sandi akun, akses ke email akun ini, dan salah satu dari berikut: kode yang ditampilkan di ponsel anak Anda, atau pemilik maupun sesama orang tua lain yang menyetujui dari aplikasi mereka. Setelah itu ada masa tunggu 72 jam sebelum verifikasi dua langkah diatur ulang.';

  @override
  String get mfaResetSubmit => 'Minta pengaturan ulang';

  @override
  String get mfaResetFieldsRequired => 'Isi email dan kata sandi Anda.';

  @override
  String get mfaResetInvalidCredentials => 'Email atau kata sandi salah.';

  @override
  String get mfaResetMfaNotEnabled =>
      'Verifikasi dua langkah tidak aktif untuk akun ini, jadi tidak ada yang perlu diatur ulang. Masuk menggunakan kata sandi Anda.';

  @override
  String get mfaResetNoWitness =>
      'Akun ini tidak memiliki saksi keluarga: tidak ada perangkat anak yang terpasang dan tidak ada pemilik atau sesama orang tua lain. Tanpa saksi keluarga, verifikasi dua langkah tidak dapat diatur ulang. Jika ponsel anak tidak lagi terpasang, Anda dapat membuat akun baru dengan alamat email lain.';

  @override
  String get mfaResetAlreadyPending =>
      'Permintaan pengaturan ulang untuk akun ini sedang dalam masa tunggu 72 jam dan tidak dapat diganti. Selesaikan permintaan tersebut, atau batalkan melalui tautan di emailnya.';

  @override
  String get mfaResetLimitReached =>
      'Anda hanya dapat meminta pengaturan ulang maksimal tiga kali dalam 30 hari. Akun ini sudah menggunakan seluruh batas tersebut untuk saat ini.';

  @override
  String get mfaResetLinkExpired =>
      'Tautan tersebut sudah kedaluwarsa atau sudah digunakan.';

  @override
  String get mfaResetEntry =>
      'Tidak punya kode pemulihan lagi? Minta pengaturan ulang';

  @override
  String get mfaResetSettingsEntry =>
      'Kehilangan autentikator dan kode pemulihan?';

  @override
  String get mfaResetSetupNote =>
      'Jika Anda kehilangan cara masuk dan semua kode ini, Anda hanya bisa masuk kembali dengan bantuan keluarga: kode di ponsel anak yang dipasangkan, atau persetujuan pemilik lain atau sesama orang tua.';

  @override
  String get mfaResetWaitingTitle => 'Pengaturan ulang berlangsung';

  @override
  String get mfaResetStageMailboxTitle => 'Periksa email Anda';

  @override
  String get mfaResetStageMailboxBody =>
      'Buka tautan pengaturan ulang yang dikirim ke email akun ini dalam 30 menit. Membuka tautan akan menampilkan kode 8 digit di ponsel anak Anda. Jika orang tua lain yang akan menyetujui, mereka harus melakukannya dari aplikasi mereka.';

  @override
  String mfaResetMailboxExpires(String time) {
    return 'Tautan berlaku hingga $time.';
  }

  @override
  String mfaResetMailboxLinkGrace(String time) {
    return 'Tautan kedaluwarsa pada $time. Jika Anda sudah membukanya sebelum itu, masukkan kodenya sekarang: kode berlaku 10 menit setelah tautan dibuka.';
  }

  @override
  String get mfaResetCancelHint =>
      'Untuk menghentikan permintaan ini, buka tautan pembatalan di email terkait. Masuk dengan autentikator Anda juga akan membatalkannya.';

  @override
  String get mfaResetStageWitnessTitle => 'Masukkan kode dari ponsel anak Anda';

  @override
  String get mfaResetStageWitnessBody =>
      'Kode terdiri dari 8 digit dan berlaku selama 10 menit.';

  @override
  String mfaResetCodeExpires(String time) {
    return 'Kode berlaku hingga $time.';
  }

  @override
  String mfaResetAwaitingCoParent(String time) {
    return 'Menunggu persetujuan orang tua lain di keluarga Anda, sebelum $time.';
  }

  @override
  String get mfaResetHaveCode => 'Saya punya kodenya';

  @override
  String get mfaResetEnterCode => 'Masukkan kode';

  @override
  String get mfaResetStageWindowTitle => 'Masa tunggu 72 jam telah dimulai';

  @override
  String get mfaResetStageWindowBody =>
      'Verifikasi dua langkah akan diatur ulang saat masa tunggu berakhir, kecuali permintaan dibatalkan sebelum itu.';

  @override
  String mfaResetWindowEndsAt(String time) {
    return 'Masa tunggu berakhir pada $time.';
  }

  @override
  String get mfaResetWindowDue =>
      'Masa tunggu selesai. Anda dapat menyelesaikan pengaturan ulang sekarang.';

  @override
  String get mfaResetDeadlinePassed =>
      'Tautan atau kode ini sudah habis masa berlakunya. Permintaan baru akan menggantikan permintaan ini.';

  @override
  String get mfaResetFinish => 'Selesaikan pengaturan ulang';

  @override
  String get mfaResetCancelKeep => 'Tetap menunggu';

  @override
  String get mfaResetRequestNotFound => 'Permintaan tersebut sudah tidak ada.';

  @override
  String get mfaResetRequestNotOpen =>
      'Permintaan ini sudah tidak terbuka. Mulai lagi dari awal.';

  @override
  String get mfaResetRequestExpired =>
      'Permintaan ini sudah kedaluwarsa. Mulai lagi dari awal.';

  @override
  String get mfaResetRequestCompleted => 'Permintaan ini sudah diselesaikan.';

  @override
  String get mfaResetRequestCancelled => 'Permintaan ini telah dibatalkan.';

  @override
  String get mfaResetWitnessRequired =>
      'Langkah saksi keluarga belum diselesaikan.';

  @override
  String get mfaResetWindowOpen =>
      'Masa tunggu belum selesai. Tidak ada yang berubah.';

  @override
  String get mfaResetWitnessDispatchFailed =>
      'Kode tidak dapat dikirim ke ponsel anak Anda. Minta pengaturan ulang lagi sebentar lagi.';

  @override
  String get mfaResetUnavailable =>
      'Layanan pengaturan ulang sedang tidak tersedia. Coba lagi sebentar lagi.';

  @override
  String get mfaResetFinishTitle => 'Selesaikan pengaturan ulang';

  @override
  String get mfaResetFinishBody =>
      'Masukkan email dan kata sandi akun ini. Verifikasi dua langkah akan dihapus dan Anda akan menyiapkan autentikator baru.';

  @override
  String get mfaResetFinishSubmit => 'Atur ulang verifikasi dua langkah';

  @override
  String get mfaResetWitnessTitle => 'Masukkan kode pengaturan ulang';

  @override
  String get mfaResetWitnessIntro =>
      'Ketik kode 8 digit yang ditampilkan di ponsel anak Anda. Kode berlaku 10 menit, dan lima kali salah memasukkan kode akan mengakhiri permintaan ini.';

  @override
  String get mfaResetWitnessLabel => 'Kode 8 digit';

  @override
  String get mfaResetWitnessSubmit => 'Periksa kode';

  @override
  String get mfaResetWitnessEnterCode => 'Masukkan kode 8 digit.';

  @override
  String get mfaResetWitnessInvalid =>
      'Kode tidak diterima atau sudah kedaluwarsa. Periksa kode di ponsel anak Anda dan coba lagi.';

  @override
  String mfaResetWitnessAttemptsLeft(int count) {
    return 'Kode tidak diterima. Sisa percobaan: $count.';
  }

  @override
  String get mfaResetWitnessTooMany =>
      'Terlalu banyak kode salah. Permintaan ini berakhir; mulai lagi dari awal.';

  @override
  String get mfaResetApproveTitle => 'Setujui permintaan pengaturan ulang';

  @override
  String get mfaResetApproveIntro =>
      'Orang tua lain di keluarga Anda meminta pengaturan ulang verifikasi dua langkah setelah kehilangan autentikator dan kode pemulihan mereka. Menyetujui akan memulai masa tunggu 72 jam. Jika orang tua tersebut masuk selama masa tunggu, permintaan akan otomatis dibatalkan.';

  @override
  String get mfaResetApproveAction => 'Setujui';

  @override
  String get mfaResetDeclineAction => 'Tolak';

  @override
  String get mfaResetDeclineTitle => 'Tolak permintaan ini?';

  @override
  String get mfaResetDeclineBody =>
      'Pengaturan ulang tidak akan dilakukan dan verifikasi dua langkah tetap seperti semula.';

  @override
  String get mfaResetDeclineConfirm => 'Tolak permintaan';

  @override
  String get mfaResetApproved => 'Disetujui. Masa tunggu 72 jam telah dimulai.';

  @override
  String get mfaResetDeclined => 'Ditolak. Permintaan telah dibatalkan.';

  @override
  String get mfaResetApproveRole =>
      'Hanya pemilik atau sesama orang tua yang dapat menyetujui atau menolak permintaan pengaturan ulang.';

  @override
  String get mfaResetApproveForbidden =>
      'Anda tidak dapat menyetujui atau menolak permintaan ini.';

  @override
  String get mfaResetApproveNeedsId =>
      'Buka layar ini dari notifikasi tentang permintaan tersebut.';

  @override
  String mfaResetApproveIntroNamed(String name, String role) {
    return '$name ($role) meminta pengaturan ulang verifikasi dua langkah setelah kehilangan autentikator dan kode pemulihan. Menyetujui akan memulai masa tunggu 72 jam. Jika $name masuk selama masa tunggu, permintaan akan dibatalkan.';
  }

  @override
  String get mfaResetApproveAlready =>
      'Permintaan ini sudah melewati langkah saksi. Masa tunggu 72 jam sedang berjalan; Anda masih dapat menolaknya untuk membatalkan.';

  @override
  String get mfaResetRoleOwner => 'pemilik';

  @override
  String get mfaResetRoleCoParent => 'sesama orang tua';

  @override
  String get mfaResetRoleGuardian => 'wali';

  @override
  String get mfaResetRoleFamilyMember => 'anggota keluarga';

  @override
  String get mfaResetPendingSectionTitle =>
      'Permintaan pengaturan ulang menunggu Anda';

  @override
  String mfaResetPendingBanner(String name, String role) {
    return '$name ($role) meminta pengaturan ulang verifikasi dua langkah.';
  }

  @override
  String get mfaResetPendingReview => 'Tinjau';

  @override
  String mfaResetPendingMore(int count) {
    return 'dan $count lainnya';
  }

  @override
  String mfaResetPendingAlreadyWaiting(String role) {
    return '$role — saksi terverifikasi, masa tunggu 72 jam sedang berjalan';
  }

  @override
  String get mfaResetResumeTitle => 'Lanjutkan pengaturan ulang';

  @override
  String get mfaResetResumeBody =>
      'Permintaan pengaturan ulang dari ponsel ini masih tercatat. Masukkan kata sandi akun Anda untuk melihat statusnya. Kata sandi hanya digunakan untuk pemeriksaan ini dan tidak disimpan.';

  @override
  String get mfaResetResumePasswordRequired =>
      'Masukkan kata sandi Anda untuk melanjutkan.';

  @override
  String get mfaResetResumeSubmit => 'Lanjutkan';

  @override
  String get mfaResetResumeNone =>
      'Tidak ada permintaan pengaturan ulang tersimpan di ponsel ini.';

  @override
  String get mfaResetStartNewRequest => 'Mulai permintaan baru';

  @override
  String get mfaResetTerminalTitle =>
      'Permintaan pengaturan ulang telah berakhir';

  @override
  String get mfaResetTerminalSigninCancelled =>
      'Keberhasilan masuk akan membatalkan permintaan pengaturan ulang, sehingga tidak ada yang berubah. Jika Anda masih perlu mengatur ulang verifikasi dua langkah, mulai permintaan baru.';

  @override
  String get mfaResetTerminalCancelled =>
      'Permintaan ini dibatalkan, sehingga tidak ada yang berubah. Jika Anda masih perlu mengatur ulang verifikasi dua langkah, mulai permintaan baru.';

  @override
  String get mfaResetTerminalExpired =>
      'Permintaan ini kedaluwarsa sebelum selesai, sehingga tidak ada yang berubah. Mulai permintaan baru saat Anda siap.';

  @override
  String get mfaResetTerminalTooManyAttempts =>
      'Lima kali salah memasukkan kode mengakhiri permintaan ini, sehingga tidak ada yang berubah. Pastikan ponsel anak yang menampilkan kode berada di dekat Anda, lalu mulai permintaan baru.';

  @override
  String get mfaResetTerminalCompleted =>
      'Pengaturan ulang ini telah selesai. Masuk dengan autentikator baru Anda; jika belum menyiapkannya, selesaikan penyiapan terlebih dahulu.';

  @override
  String get mfaResetTerminalNotFound =>
      'Permintaan ini sudah tidak ada, sehingga tidak ada yang berubah. Mulai lagi dari awal.';

  @override
  String get mfaResetTerminalUnknown =>
      'Permintaan ini tidak dapat dilanjutkan, dan tidak ada yang berubah. Mulai permintaan baru.';

  @override
  String get mfaResetStageWitnessTitleResumed => 'Menunggu langkah saksi';

  @override
  String get mfaResetStageWitnessBodyResumed =>
      'Jika kode 8 digit muncul di ponsel anak Anda, masukkan di bawah ini. Jika pemilik atau sesama orang tua lain yang menyetujui, mereka harus melakukannya dari aplikasi mereka; permintaan ini akan berlanjut setelah itu.';

  @override
  String get digestPrefsSendHourLabel => 'Jam kirim';

  @override
  String get alertTitleSos => 'SOS ditekan';

  @override
  String get alertTitleBlockedSite => 'Situs diblokir';

  @override
  String get alertTitleSuggestiveSite =>
      'Mengunjungi situs web yang mungkin tidak sesuai usianya';

  @override
  String alertBodySuggestiveSite(String childName, String site) {
    return '$childName membuka $site.';
  }

  @override
  String get alertActionBlockSite => 'Blokir situs ini';

  @override
  String alertActionBlockSiteDone(String childName) {
    return 'Diblokir untuk $childName';
  }

  @override
  String get alertActionBlockSiteFailed =>
      'Tidak dapat memblokir situs ini. Coba lagi.';

  @override
  String get blockedSiteNamesNotCollected =>
      'Nama situs belum dikumpulkan, sehingga hanya pemblokiran yang ditampilkan.';

  @override
  String get blockedSiteNameDeleted => 'Nama situs dihapus setelah 90 hari.';

  @override
  String get blockedSiteNameWithheld =>
      'Pemilik keluarga dapat memberi Anda akses ke nama situs.';

  @override
  String alertBodySuggestiveSiteNoName(String childName) {
    return '$childName membuka situs yang mungkin tidak sesuai usianya.';
  }

  @override
  String get alertTitleDailyLimit => 'Batas harian tercapai';

  @override
  String get alertTitleAppBlocked => 'Aplikasi diblokir';

  @override
  String get alertTitleTimeRequest => 'Permintaan waktu tambahan';

  @override
  String get alertTitleGeofence => 'Peringatan tempat';

  @override
  String get alertTitleAiConcern => 'Konten mengkhawatirkan';

  @override
  String get alertTitleCyberbullying => 'Kemungkinan perundungan siber';

  @override
  String get alertTitleSelfHarm => 'Kemungkinan risiko menyakiti diri';

  @override
  String get alertTitleGrooming => 'Kemungkinan pendekatan manipulatif';

  @override
  String get alertTitleTamper => 'Perlindungan diganggu';

  @override
  String get alertTitleBlockBypass => 'Aplikasi melewati pemblokiran';

  @override
  String get alertCallBypassNote =>
      'Aplikasi panggilan telah diblokir, tetapi panggilannya tetap berlangsung di balik layar blokir. OSRA tidak dapat mengakhiri panggilan aplikasi lain, sehingga layar tetap diblokir hingga panggilan selesai.';

  @override
  String get alertTitleDataCleared => 'Data OSRA Kids dihapus di ponsel';

  @override
  String get alertTitleAppUninstalled => 'OSRA Kids dicopot pemasangannya';

  @override
  String get alertTitleLockScreenMissing => 'Layar kunci tidak muncul';

  @override
  String get alertTitleProtectionRemovedForUninstall =>
      'Perlindungan OSRA dinonaktifkan';

  @override
  String get alertTitleVpnDetected => 'VPN terdeteksi';

  @override
  String get alertTitleInstallRequest => 'Aplikasi baru dipasang';

  @override
  String get alertTitleAppFirstUsed =>
      'Aplikasi baru digunakan untuk pertama kali';

  @override
  String get alertTitleUnknownContact => 'Kontak tidak dikenal';

  @override
  String get alertTitleGeneric => 'Peringatan';

  @override
  String get alertPushTitleGeneric => 'Peringatan OSRA';

  @override
  String get alertPushBodyGeneric =>
      'Buka OSRA untuk melihat detailnya.\nMelindungi keluarga Anda setiap saat.';

  @override
  String alertSosWhereMinutes(int n, String coords) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: 'Lokasi terakhir: $coords, $n mnt yang lalu',
      one: 'Lokasi terakhir: $coords, 1 mnt yang lalu',
    );
    return '$_temp0';
  }

  @override
  String alertSosWhereHours(int n, String coords) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: 'Lokasi terakhir: $coords, lebih dari $n jam yang lalu',
      one: 'Lokasi terakhir: $coords, lebih dari 1 jam yang lalu',
    );
    return '$_temp0';
  }

  @override
  String alertSosBannerToday(String time) {
    return 'Pukul $time.';
  }

  @override
  String alertSosBannerTodayLate(String time) {
    return 'Pukul $time. Tiba terlambat.';
  }

  @override
  String alertSosBannerYesterday(String time) {
    return 'Kemarin pukul $time.';
  }

  @override
  String alertSosBannerYesterdayLate(String time) {
    return 'Kemarin pukul $time. Tiba terlambat.';
  }

  @override
  String alertSosBannerDate(String date, String time) {
    return '$date pukul $time.';
  }

  @override
  String alertSosBannerDateLate(String date, String time) {
    return '$date pukul $time. Tiba terlambat.';
  }

  @override
  String alertSosReceivedToday(String time) {
    return 'Diterima pukul $time.';
  }

  @override
  String alertSosReceivedYesterday(String time) {
    return 'Diterima kemarin pukul $time.';
  }

  @override
  String alertSosReceivedDate(String date, String time) {
    return 'Diterima $date pukul $time.';
  }

  @override
  String alertSosReceivedWhen(String when) {
    return 'SOS diterima $when.';
  }

  @override
  String get alertSosLocationNoTime =>
      'Waktu posisi ini tidak diketahui. Ketuk untuk melihat di peta.';

  @override
  String alertSosWhereNoTime(String coords) {
    return 'Lokasi terakhir: $coords. Waktu posisi ini tidak diketahui.';
  }

  @override
  String alertSosPressedWhen(String when) {
    return 'SOS ditekan $when.';
  }

  @override
  String alertSosPressedLate(String when) {
    return 'SOS ditekan $when. Peringatan tiba terlambat.';
  }

  @override
  String alertSosLocationMinutes(int n) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other: 'Lokasi dari $n mnt yang lalu. Ketuk untuk melihat di peta.',
      one: 'Lokasi dari 1 mnt yang lalu. Ketuk untuk melihat di peta.',
    );
    return '$_temp0';
  }

  @override
  String alertSosLocationHours(int n) {
    String _temp0 = intl.Intl.pluralLogic(
      n,
      locale: localeName,
      other:
          'Lokasi dari lebih dari $n jam yang lalu. Ketuk untuk melihat di peta.',
      one:
          'Lokasi dari lebih dari 1 jam yang lalu. Ketuk untuk melihat di peta.',
    );
    return '$_temp0';
  }

  @override
  String alertLocationAccuracy(int m) {
    return 'akurat hingga sekitar $m m';
  }

  @override
  String get alertCopyCoordinates => 'Salin koordinat';

  @override
  String get alertCoordinatesCopied => 'Koordinat disalin';

  @override
  String get alertOpenInMaps => 'Buka di Peta';

  @override
  String get alertShowOnMap => 'Tampilkan di peta';

  @override
  String get riskSelfHarm => 'Menyakiti diri';

  @override
  String get riskSubstanceUse => 'Penggunaan zat terlarang';

  @override
  String get riskSubstanceAbuse => 'Penyalahgunaan zat';

  @override
  String get riskAdultContent => 'Konten dewasa';

  @override
  String get riskSexualContent => 'Konten seksual';

  @override
  String get riskCyberbullying => 'Perundungan siber';

  @override
  String get riskGrooming => 'Pendekatan manipulatif';

  @override
  String get riskViolence => 'Kekerasan';

  @override
  String get riskHateSpeech => 'Ujaran kebencian';

  @override
  String get riskAiConcern => 'Konten mengkhawatirkan';

  @override
  String get riskLateNight => 'Larut malam';

  @override
  String get phoneSetupOtherSpaceClone =>
      'Ponsel ini memiliki ruang aman lain yang mungkin menjalankan aplikasi kloning (lebih dari satu salinan aplikasi yang sama). OSRA mungkin tidak dapat memantaunya hingga dinonaktifkan di Pengaturan ponsel.';

  @override
  String get phoneSetupOtherSpaceWork => 'Ponsel ini memiliki profil kerja.';

  @override
  String get phoneSetupOtherSpaceOther =>
      'Ponsel ini memiliki ruang lain. OSRA mungkin tidak dapat menjangkau aplikasi di dalamnya.';

  @override
  String get phoneSetupTitle => 'Penyiapan ponsel';

  @override
  String get phoneSetupNeverReported =>
      'Ponsel ini belum melaporkan kemampuannya.';

  @override
  String phoneSetupReported(Object age) {
    return 'Dilaporkan $age';
  }

  @override
  String phoneSetupStale(Object age) {
    return 'Terakhir dilaporkan $age — ponsel mungkin belum selesai menyinkronkan.';
  }

  @override
  String get phoneSetupFixList => 'Yang perlu diperbaiki di ponsel';

  @override
  String get phoneSetupNothingMissing =>
      'Semua izin yang diperlukan ponsel ini sudah aktif.';

  @override
  String phoneSetupOtherSpaces(Object count) {
    return 'Ruang lain di ponsel ini: $count';
  }

  @override
  String get phoneSetupFeatureLockScreen => 'Kunci layar';

  @override
  String get phoneSetupFeaturePauseScreen => 'Layar jeda';

  @override
  String get phoneSetupFeatureAppBlocking => 'Pemblokiran aplikasi';

  @override
  String get phoneSetupFeatureScreenTime => 'Durasi layar';

  @override
  String get phoneSetupFeatureWebFilter => 'Filter web';

  @override
  String get phoneSetupFeaturePauseInternet => 'Jeda internet';

  @override
  String get phoneSetupFeatureLocation => 'Lokasi';

  @override
  String get phoneSetupFeatureUninstallGuard => 'Perlindungan pencopotan';

  @override
  String get phoneSetupFeatureNotificationScan => 'Pemindaian notifikasi';

  @override
  String get phoneSetupFeatureCallSmsLog => 'Panggilan dan SMS';

  @override
  String get phoneSetupFeatureChildAccountAdmin => 'Akun standar';

  @override
  String get phoneSetupStateReady => 'Siap';

  @override
  String get phoneSetupStateDegraded => 'Terbatas';

  @override
  String get phoneSetupStateUnavailable => 'Tidak tersedia';

  @override
  String get phoneSetupStateNotSupported => 'Belum ada di versi ini';

  @override
  String get grantAccessibility => 'Layanan Aksesibilitas';

  @override
  String get grantUsageAccess => 'Akses penggunaan';

  @override
  String get grantOverlay => 'Tampilkan di atas aplikasi lain';

  @override
  String get grantDeviceAdmin => 'Admin perangkat';

  @override
  String get grantWebFilter => 'Filter web';

  @override
  String get grantLocation => 'Lokasi (izinkan sepanjang waktu)';

  @override
  String get grantPrivateDns => 'DNS Pribadi';

  @override
  String get grantBattery => 'Baterai: tidak dibatasi';

  @override
  String get grantUsbDebugging => 'Debugging USB mati';

  @override
  String get grantInstallUpdates => 'Izinkan OSRA Kids memasang pembaruannya';

  @override
  String get phoneSetupUpdateStale =>
      'Ponsel ini tidak dapat memeriksa pembaruan OSRA Kids terbaru.';

  @override
  String get updateWindowsFirstTitle => 'Perbarui Windows terlebih dahulu';

  @override
  String get updateWindowsFirstBody =>
      'OSRA Kids tidak dapat diperbarui di komputer ini sampai semua pembaruan Windows terpasang.';

  @override
  String get phoneSetupRulesNotActive =>
      'Aturan terbaru Anda belum aktif di iPhone ini. Buka OSRA Kids di iPhone tersebut saat terhubung ke internet, lalu aplikasi akan mencoba lagi.';

  @override
  String get grantNotificationListener => 'Akses notifikasi';

  @override
  String get grantNotifications => 'Notifikasi OSRA Kids';

  @override
  String phoneSetupOffSince(String time) {
    return 'Nonaktif sejak $time';
  }

  @override
  String get grantFullScreenIntent => 'Peringatan layar penuh';

  @override
  String get grantMiuiPopup => 'Jendela pop-up di latar belakang';

  @override
  String get grantFamilyControls => 'Durasi layar (Family Controls)';

  @override
  String get grantBackgroundRefresh => 'Segarkan aplikasi di latar belakang';

  @override
  String get appGroupsTitle => 'Grup aplikasi di iPhone ini';

  @override
  String get appsTabAndroidHeading => 'Aplikasi Android';

  @override
  String get appsTabIphoneHeading => 'Aplikasi iPhone';

  @override
  String get appGroupsEditorNote =>
      'Kelola aplikasi iPhone dari tab Aplikasi. Aturan di layar ini hanya berlaku untuk aplikasi Android.';

  @override
  String get appGroupsBlockOnlyAdds =>
      'Mematikan tombol ini tidak mencabut pemblokiran yang diatur langsung di iPhone.';

  @override
  String appGroupsCounts(Object apps, Object categories, Object sites) {
    return 'Aplikasi $apps · Kategori $categories · Situs web $sites';
  }

  @override
  String get appGroupsBlock => 'Blokir';

  @override
  String get appGroupsSaveFailed =>
      'Tidak dapat menyimpan perubahan. Coba lagi.';

  @override
  String get setupMonitoringTitle =>
      'Aplikasi mana yang ingin Anda pantau dengan OSRA?';

  @override
  String get setupMonitoringAppBarTitle => 'Aplikasi sosial';

  @override
  String get setupMonitoringIntro =>
      'OSRA memeriksa pesan di aplikasi ini untuk mendeteksi tanda perundungan, pendekatan manipulatif, atau menyakiti diri sendiri, lalu memberi tahu Anda jika menemukan sesuatu. Centang aplikasi yang diinginkan; Anda dapat mengubahnya kapan saja di aturan.';

  @override
  String get setupMonitoringConsent =>
      'Cuplikan pesan yang ditandai disimpan selama 90 hari dan peringatan selama 12 bulan. Tidak ada yang dibaca dari aplikasi yang tidak Anda centang.';

  @override
  String get setupMonitoringContinue => 'Lanjutkan';

  @override
  String get appRuleHiddenOnIphone =>
      'Di iPhone, aplikasi ini disembunyikan alih-alih menampilkan layar OSRA Kids.';

  @override
  String get alertTitleRing => 'Dering ponsel';

  @override
  String alertBodyRingChildDismissed(int count) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          'Peringatan dering ditutup di ponsel $countString kali. Ponsel masih berdering.',
      one: 'Peringatan dering ditutup di ponsel. Ponsel berdering lagi.',
    );
    return '$_temp0';
  }

  @override
  String get alertBodyRingPinStopped =>
      'Dering dihentikan di ponsel menggunakan PIN orang tua.';

  @override
  String get alertBodyRingParentStopped =>
      'Orang tua menghentikan dering dari aplikasi OSRA.';

  @override
  String get alertBodyRingTimedOut =>
      'Dering berhenti sendiri setelah 5 menit.';

  @override
  String get alertBodyRingAfterRestart =>
      'Dering berhenti setelah ponsel dimulai ulang.';

  @override
  String get commandRefusedRingUnsupportedOs =>
      'iPhone ini belum bisa dibunyikan. Diperlukan iOS 26 atau lebih baru.';

  @override
  String commandRefusedRingAlarmPermission(String device) {
    return '$device tidak berdering: fitur dering nonaktif di perangkat tersebut. Minta anak Anda membuka OSRA Kids di sana dan mengaktifkan dering di Pengaturan.';
  }

  @override
  String get webSiteNamesOnlyNote =>
      'Nama situs dan layanan daring yang terhubung dengan ponsel ini, bukan halaman yang dibuka. Disimpan selama 90 hari.';

  @override
  String webSiteVisits(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Dikunjungi $count kali',
      one: 'Dikunjungi sekali',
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
      other: '$count situs dikunjungi',
      one: '1 situs dikunjungi',
      zero: 'Tidak ada situs dikunjungi',
    );
    return '$_temp0';
  }

  @override
  String get showPassword => 'Tampilkan kata sandi';

  @override
  String get hidePassword => 'Sembunyikan kata sandi';

  @override
  String get passwordMinHint => 'Minimal 12 karakter.';

  @override
  String get familyNameHelper =>
      'Orang tua lain yang Anda undang akan melihat nama ini.';

  @override
  String get errorNoConnection =>
      'Tidak dapat menjangkau OSRA. Periksa koneksi internet Anda dan coba lagi.';

  @override
  String get errorCheckServerAddress =>
      'Jika Anda mengatur alamat server, periksa alamat tersebut juga.';

  @override
  String get errorServerUnavailable =>
      'OSRA sedang tidak merespons. Coba lagi dalam beberapa menit.';

  @override
  String get errorSomethingWentWrong => 'Terjadi kesalahan. Coba lagi.';

  @override
  String get authSignInFailed => 'Terjadi kesalahan. Coba lagi.';

  @override
  String get authMfaReenrollRequired =>
      'Verifikasi dua langkah Anda telah diatur ulang, tetapi autentikator baru belum disiapkan. Ketuk \"Kehilangan autentikator Anda?\" dan minta pengaturan ulang lagi.';

  @override
  String get familyInviteFailed =>
      'Tidak dapat mengirim undangan. Periksa email dan coba lagi.';

  @override
  String get digestPrefsTimezonePickerTitle => 'Pilih zona waktu';

  @override
  String get digestPrefsTimezoneSearchHint =>
      'Cari kota atau selisih waktu (misalnya Dubai, +4)';

  @override
  String get digestPrefsTimezoneEmpty => 'Tidak ada zona waktu yang cocok';

  @override
  String get alertDeviceRestartedTitle => 'Perangkat dimulai ulang';

  @override
  String get alertCategoryDeviceRestarted => 'Mulai ulang perangkat';

  @override
  String alertAtTime(String time) {
    return 'pukul $time';
  }

  @override
  String alertYesterdayAtTime(String time) {
    return 'kemarin pukul $time';
  }

  @override
  String alertOnDateAtTime(String date, String time) {
    return 'pada $date pukul $time';
  }

  @override
  String alertDetailSent(String when) {
    return 'Dikirim $when';
  }

  @override
  String alertDetailRecorded(String when) {
    return 'Dicatat oleh OSRA $when';
  }

  @override
  String alertDeviceRestartedBodyMinutes(
      String device, String when, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: 'setelah $minutes menit',
      one: 'setelah 1 menit',
      zero: 'dalam kurang dari satu menit',
    );
    return '$device dimulai ulang $when dan aktif kembali $_temp0.';
  }

  @override
  String alertDeviceRestartedBodyHours(String device, String when, int hours) {
    String _temp0 = intl.Intl.pluralLogic(
      hours,
      locale: localeName,
      other: '$hours jam',
      one: '1 jam',
    );
    return '$device dimulai ulang $when dan aktif kembali setelah sekitar $_temp0.';
  }

  @override
  String get alertTitleSocialConcern => 'Peringatan keamanan sosial';

  @override
  String get alertTitleGamingChat => 'Peringatan obrolan game';

  @override
  String get alertCategorySocialConcern => 'Keamanan sosial';

  @override
  String get alertCategoryGamingChat => 'Obrolan game';

  @override
  String socialAlertFlaggedInApp(String app) {
    return 'Ditandai untuk ditinjau di $app';
  }

  @override
  String get socialAlertOpenActivity => 'Buka aktivitas Sosial';

  @override
  String get socialAlertPreviewNoPermissionTitle =>
      'Pratinjau tidak tersedia untuk akun Anda';

  @override
  String get socialAlertPreviewNoPermissionBody =>
      'Minta pemilik keluarga mengaktifkan akses Sosial untuk melihat pratinjau terenkripsi. Detail peringatan dan panduan percakapan tetap tersedia di sini.';

  @override
  String get socialAlertPreviewExpiredTitle => 'Pratinjau tidak lagi tersedia';

  @override
  String get socialAlertPreviewExpiredBody =>
      'Pratinjau terenkripsi telah kedaluwarsa atau tidak disimpan untuk peringatan ini. Detail peringatan dan panduan percakapan tetap tersimpan di sini.';

  @override
  String get socialAlertUnavailableTitle => 'Peringatan tidak tersedia';

  @override
  String get socialAlertUnavailableBody =>
      'Peringatan ini tidak ditemukan. Buka Peringatan untuk meninjau aktivitas terbaru.';

  @override
  String get socialAlertViewAll => 'Semua peringatan';

  @override
  String get locationUpdatedJustNow => 'Baru saja diperbarui';

  @override
  String locationUpdatedMinutes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Diperbarui $count mnt yang lalu',
      one: 'Diperbarui 1 mnt yang lalu',
    );
    return '$_temp0';
  }

  @override
  String locationUpdatedHours(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Diperbarui $count jam yang lalu',
      one: 'Diperbarui 1 jam yang lalu',
    );
    return '$_temp0';
  }

  @override
  String locationUpdatedDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Diperbarui $count hari yang lalu',
      one: 'Diperbarui 1 hari yang lalu',
    );
    return '$_temp0';
  }

  @override
  String get locationUpdatedUnknown => 'Waktu pembaruan tidak diketahui';

  @override
  String get locationFindingAddress => 'Mencari alamat…';

  @override
  String get locationAddressUnavailable => 'Alamat tidak tersedia';

  @override
  String locationMapSemantics(String name) {
    return 'Peta menunjukkan lokasi $name';
  }

  @override
  String get locationRecentre => 'Pusatkan ke lokasi terbaru';

  @override
  String get undo => 'Urungkan';

  @override
  String hoursShort(int hours) {
    return '$hours jam';
  }

  @override
  String get appStateAllowed => 'Diizinkan';

  @override
  String get appStateBlocked => 'Diblokir';

  @override
  String appStateLimit(String limit) {
    return 'Batas $limit/hari';
  }

  @override
  String appAllowedSnack(String app) {
    return '$app diizinkan';
  }

  @override
  String appLimitSnack(String app, String limit) {
    return '$app dibatasi $limit per hari';
  }

  @override
  String appsFilterAll(int count) {
    return 'Semua ($count)';
  }

  @override
  String appsFilterBlocked(int count) {
    return 'Diblokir ($count)';
  }

  @override
  String appsFilterLimited(int count) {
    return 'Batas waktu ($count)';
  }

  @override
  String get appsNoMatch => 'Tidak ada aplikasi yang cocok';

  @override
  String get appsSentToPhone => 'Dikirim ke ponsel';

  @override
  String get appsNotYetOnIphone => 'Belum tersedia di iPhone';

  @override
  String iphoneAppDetailsTitle(String child) {
    return 'Detail aplikasi tetap di iPhone $child';
  }

  @override
  String iphoneAppDetailsBody(String child) {
    return 'Apple tidak membagikan daftar aplikasi maupun menit penggunaan ke aplikasi lain. Anda tetap dapat memblokir aplikasi dan menetapkan batas dari iPhone $child.';
  }

  @override
  String get iphoneAppDetailsHowItWorks => 'Cara kerjanya';

  @override
  String screenTimeShownOnIphone(String child) {
    return 'Waktu layar: ditampilkan di iPhone $child';
  }

  @override
  String get iphoneHowItWorksTitle => 'Cara kerja kontrol aplikasi di iPhone';

  @override
  String iphoneHowItWorksStep1(String child) {
    return 'Buka OSRA Kids di iPhone $child dan kelompokkan aplikasi yang ingin Anda kelola.';
  }

  @override
  String get iphoneHowItWorksStep2 =>
      'Setiap grup aplikasi muncul di OSRA pada ponsel Anda sehingga Anda dapat memblokir atau mengizinkannya kapan saja.';

  @override
  String iphoneHowItWorksStep3(String child) {
    return 'Untuk melihat menit penggunaan per aplikasi, buka Pengaturan > Durasi Layar di iPhone $child.';
  }

  @override
  String get appAboutThisApp => 'Tentang aplikasi ini';

  @override
  String appBlockedNamedSnack(String app) {
    return '$app diblokir';
  }

  @override
  String get socialCheckMessagesIn => 'Periksa pesan di';

  @override
  String socialNotOnChildPhone(String child, int count) {
    return 'Tidak ada di ponsel $child ($count)';
  }

  @override
  String get socialChecking => 'Memeriksa';

  @override
  String get socialOff => 'Mati';

  @override
  String get socialCommentsAndChats => 'Komentar dan obrolan';

  @override
  String socialSearchedRow(String query) {
    return 'Dicari: “$query”';
  }

  @override
  String get socialNewAppsBanner =>
      'Kini Anda juga dapat memilih YouTube, Telegram, Reddit, dan Messenger.';

  @override
  String get socialPrivacyLine =>
      'OSRA hanya menandai pesan yang mengkhawatirkan. OSRA tidak pernah menampilkan semua obrolan.';

  @override
  String get socialInAppSearchTitle => 'Pencarian di aplikasi lain';

  @override
  String get socialInAppSearchDesc =>
      'Periksa pencarian di aplikasi seperti game, video, dan belanja. Aplikasi peta, perbankan, kesehatan, dan saluran bantuan tidak pernah diperiksa.';

  @override
  String get selectAll => 'Pilih semua';

  @override
  String socialAlertCountTitle(int count, String app) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count pesan mengkhawatirkan di $app',
      one: '1 pesan mengkhawatirkan di $app',
    );
    return '$_temp0';
  }

  @override
  String socialAlertFromContactOnly(String contact) {
    return 'Dari $contact';
  }

  @override
  String socialAlertLatestAt(String time) {
    return 'Terbaru $time';
  }

  @override
  String get socialAlertUnknownContact => 'kontak tidak dikenal';

  @override
  String socialAlertMorePush(int count, String child, String app) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count pesan mengkhawatirkan lainnya untuk $child di $app',
      one: '1 pesan mengkhawatirkan lainnya untuk $child di $app',
    );
    return '$_temp0';
  }

  @override
  String socialAlertNewSince(int count) {
    return '+$count baru';
  }

  @override
  String phoneSetupStepsLeftThisPhone(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'tersisa $count langkah',
      one: 'tersisa 1 langkah',
    );
    return 'Menyiapkan ponsel ini: $_temp0';
  }

  @override
  String get phoneSetupProtected => 'Ponsel ini terlindungi.';

  @override
  String phoneSetupStepsLeft(String childName, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'tersisa $count langkah',
      one: 'tersisa 1 langkah',
    );
    return 'Menyiapkan ponsel $childName: $_temp0';
  }

  @override
  String get alertTitleSetupComplete => 'Ponsel terlindungi';

  @override
  String get alertTitleSetupIncomplete => 'Penyiapan ponsel perlu perhatian';

  @override
  String alertBodySetupCompleted(String childName) {
    return 'Ponsel $childName terlindungi.';
  }

  @override
  String alertBodySetupIncomplete(String childName, int count, String steps) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count langkah penyiapan',
      one: '1 langkah penyiapan',
    );
    return 'Ponsel $childName masih memiliki $_temp0 yang tersisa setelah 30 menit$steps.';
  }

  @override
  String alertBodySetupIncompleteGeneric(String childName) {
    return 'Penyiapan ponsel $childName masih belum selesai setelah 30 menit.';
  }

  @override
  String alertBodyDataCleared(String model) {
    return 'OSRA Kids dipasang ulang di $model. Perlindungannya nonaktif hingga dipasangkan kembali.';
  }

  @override
  String alertBodyAppUninstalled(String childName, String model) {
    return 'Pemasangan OSRA Kids dicopot dari $model milik $childName.';
  }

  @override
  String alertBodyLockScreenMissing(String model) {
    return 'OSRA saat ini tidak dapat menampilkan layar kunci di $model dan terus mencoba. Kesalahan teknis juga dapat menyebabkan hal ini. Harap periksa sendiri komputer tersebut.';
  }

  @override
  String get alertBodyProtectionRemovedForUninstall =>
      'PIN orang tua digunakan untuk menonaktifkan perlindungan OSRA di perangkat anak Anda, sehingga aplikasi kini dapat dicopot. Jika bukan Anda atau orang tua lain yang melakukannya, periksa perangkat tersebut.';

  @override
  String accessRequestTitle(String child, String app) {
    return '$child meminta izin menggunakan $app';
  }

  @override
  String accessRequestBlockedTitle(String app, String child) {
    return '$app diblokir di ponsel $child';
  }

  @override
  String accessRequestBody(String child) {
    return '$child mengetuk \"Minta akses\" di layar blokir.';
  }

  @override
  String accessRequestBlockedBody(String child) {
    return '$child mencoba membukanya. Tidak ada tindakan yang perlu Anda lakukan.';
  }

  @override
  String get accessRequestAllow => 'Izinkan';

  @override
  String get accessRequestAllowing => 'Mengizinkan…';

  @override
  String get accessRequestKeepBlocked => 'Tetap blokir';

  @override
  String accessRequestDisclosure(String app) {
    return '$app akan diizinkan mulai sekarang. Waktu tidur, jam sekolah, dan Jeda tetap berlaku.';
  }

  @override
  String accessRequestAllowFailed(String app) {
    return 'Tidak dapat mengizinkan $app. Periksa koneksi Anda dan coba lagi.';
  }

  @override
  String accessRequestReadOnly(String owner) {
    return 'Hanya $owner yang dapat menanggapi permintaan ini. Minta mereka membuka OSRA.';
  }

  @override
  String accessRequestAllowedBy(String actor, String app, String timeSuffix) {
    return '$actor mengizinkan $app$timeSuffix';
  }

  @override
  String accessRequestKeptBlockedBy(
      String actor, String app, String timeSuffix) {
    return '$actor tetap memblokir $app$timeSuffix';
  }

  @override
  String accessRequestAllowedByYou(String app, String timeSuffix) {
    return 'Anda mengizinkan $app$timeSuffix';
  }

  @override
  String accessRequestKeptBlockedByYou(String app, String timeSuffix) {
    return 'Anda tetap memblokir $app$timeSuffix';
  }

  @override
  String get accessRequestHandled => 'Permintaan ini sudah ditangani';

  @override
  String accessRequestAllowedSnack(String app) {
    return 'Anda mengizinkan $app';
  }

  @override
  String accessRequestKeptBlockedSnack(String app) {
    return 'Anda tetap memblokir $app';
  }

  @override
  String accessRequestAllowLabel(String app) {
    return 'Izinkan $app';
  }

  @override
  String accessRequestKeepBlockedLabel(String app) {
    return 'Tetap blokir $app';
  }

  @override
  String get alertsOffBannerBody =>
      'Peringatan nonaktif. Anda tidak akan menerima info tentang pesan mendesak.';

  @override
  String get alertsOffTurnOnAction => 'Aktifkan peringatan';

  @override
  String pairP05Title(String child) {
    return 'Hubungkan ponsel $child';
  }

  @override
  String get pairP05TitleGeneric => 'Hubungkan ponsel anak Anda';

  @override
  String pairP05Subtitle(String child) {
    return 'Di ponsel $child, pasang OSRA Kids, lalu pindai kode ini.';
  }

  @override
  String get pairP05SubtitleGeneric =>
      'Pasang OSRA Kids di ponsel anak, lalu pindai kode ini.';

  @override
  String get pairP05OrTypeCode => 'Atau ketik kode ini';

  @override
  String pairP05ValidFor(String time) {
    return 'Berlaku selama $time';
  }

  @override
  String get pairP05CodeExpired => 'Kode kedaluwarsa';

  @override
  String get pairP05NewCode => 'Kode baru';

  @override
  String pairP05WaitingFor(String child) {
    return 'Menunggu ponsel $child…';
  }

  @override
  String get pairP05WaitingGeneric => 'Menunggu ponsel anak…';

  @override
  String get pairP05Connected => 'Ponsel terhubung.';

  @override
  String get pairP05SendInstallLink => 'Kirim tautan pemasangan';

  @override
  String get pairP05InstallLinkCopied =>
      'Tautan pemasangan disalin untuk dibagikan.';

  @override
  String get pairP05InstallShareText =>
      'Buka tautan ini di perangkat anak untuk memasang OSRA Kids.';

  @override
  String get pairP05SkipForNow => 'Lewati dulu';

  @override
  String timeRequestTitle(String child, int minutes) {
    return '$child meminta tambahan $minutes menit hari ini';
  }

  @override
  String timeRequestTitleOnDate(String child, int minutes, String date) {
    return '$child meminta tambahan $minutes menit pada $date';
  }

  @override
  String extraScreenTimeForDate(String date) {
    return 'Durasi layar tambahan untuk $date';
  }

  @override
  String get extraScreenTimeExpired =>
      'Permintaan durasi layar tambahan dari hari sebelumnya';

  @override
  String timeRequestExpiredOnDate(String date) {
    return 'Kedaluwarsa — permintaan ini untuk $date';
  }

  @override
  String get timeRequestExpired => 'Permintaan ini telah kedaluwarsa';

  @override
  String timeRequestGrant(String minutes) {
    return '+$minutes mnt';
  }

  @override
  String get timeRequestDecline => 'Jangan hari ini';

  @override
  String timeRequestGrantedBy(String actor, int minutes) {
    return '$actor sudah memberikan $minutes menit hari ini';
  }

  @override
  String timeRequestGrantedByYou(int minutes) {
    return 'Anda sudah memberikan $minutes menit hari ini';
  }

  @override
  String timeRequestGrantedEarlierBy(String actor, int minutes) {
    return '$actor memberikan $minutes menit';
  }

  @override
  String timeRequestGrantedEarlierByYou(int minutes) {
    return 'Anda memberikan $minutes menit';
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
    return 'Memberikan tambahan $minutes menit untuk $child';
  }

  @override
  String homeTimeRequestDeclinedSnack(String child) {
    return 'Menolak permintaan $child';
  }

  @override
  String get alertExcerptLimit =>
      'Anda melihat cuplikan singkat, bukan seluruh percakapan.';

  @override
  String get p15CanBeWrong =>
      'Kemungkinan risiko — pemeriksaan otomatis bisa saja keliru.';

  @override
  String get p15PreviewLoadFailed =>
      'Tidak dapat memuat pratinjau. Periksa koneksi Anda dan coba lagi.';

  @override
  String get p15ActionsHeader => 'Yang dapat Anda lakukan';

  @override
  String p15TalkWithChild(String child) {
    return 'Bicaralah dengan $child';
  }

  @override
  String p15HelpChildBlockContact(String child, String contact) {
    return 'Bantu $child memblokir $contact';
  }

  @override
  String p15HelpBlockGuideBody(String child, String app, String contact) {
    return 'Duduklah bersama $child dan buka $app bersama untuk memblokir $contact serta membisukan pesannya.';
  }

  @override
  String get p15AdjustLimits => 'Sesuaikan durasi layar & waktu tidur';

  @override
  String get p15ReviewAppRules => 'Tinjau aturan aplikasi';

  @override
  String get p15IphoneNotYet => 'Belum tersedia di iPhone';

  @override
  String get p14LevelUrgent => 'Mendesak';

  @override
  String get p14LevelCheckSoon => 'Periksa segera';

  @override
  String get p14LevelInfo => 'Info';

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
    return 'Tidak diblokir di $device';
  }

  @override
  String webFilterIphoneCan(String device) {
    return 'Di $device, OSRA hanya dapat memblokir situs dewasa dan situs yang Anda tambahkan.';
  }

  @override
  String get webCategoryNotOnIphone => 'Tidak di iPhone';

  @override
  String webSitesFirstOnly(int count, String device) {
    final intl.NumberFormat countNumberFormat =
        intl.NumberFormat.decimalPattern(localeName);
    final String countString = countNumberFormat.format(count);

    return 'Di $device, hanya $countString situs pertama dalam daftar ini yang berlaku.';
  }

  @override
  String get webFilterIphoneBrowsers =>
      'Di iPhone, ini berfungsi di Safari dan browser lain. SafeSearch dan Mode Terbatas YouTube belum tersedia di iPhone.';

  @override
  String get p12NotBlockingYet => 'Belum memblokir';

  @override
  String get p12IphoneBlockedSitesOnly =>
      'Di iPhone, situs yang Anda blokir akan diblokir di Safari dan browser lain. Kategori dan SafeSearch belum tersedia di iPhone.';

  @override
  String get p12AllowSite => 'Izinkan situs';

  @override
  String get p12RecentlyBlocked => 'Baru saja diblokir';

  @override
  String get p12BlockSiteTitle => 'Blokir situs';

  @override
  String get p12AllowSiteTitle => 'Izinkan situs';

  @override
  String get privacyMenu => 'Privasi dan data';

  @override
  String get privacyTitle => 'Privasi dan data';

  @override
  String get privacyKeptHeader => 'Disimpan, lalu dihapus otomatis';

  @override
  String get privacyFullDetails => 'Detail lengkap';

  @override
  String get privacyRowExcerpts => 'Cuplikan pesan ditandai';

  @override
  String get privacyRowAlerts => 'Peringatan';

  @override
  String get privacyRowLocation => 'Riwayat lokasi';

  @override
  String get privacyRowStoredIn => 'Disimpan di';

  @override
  String get privacyStorageFrankfurt => 'Uni Eropa (Frankfurt, Jerman)';

  @override
  String get privacyStorageStockholm => 'Uni Eropa (Stockholm, Swedia)';

  @override
  String get privacyStorageIreland => 'Uni Eropa (Irlandia)';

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
  String get privacyWhoCanSee => 'Siapa yang dapat melihat data';

  @override
  String get privacyWhoCanSeeDesc =>
      'Orang dewasa dalam keluarga dan apa yang dapat dilihat masing-masing';

  @override
  String get privacyManage => 'Kelola';

  @override
  String get privacyCopyTitle => 'Dapatkan salinan data keluarga Anda';

  @override
  String get privacyCopyDesc =>
      'Kirim email kepada kami dari alamat yang Anda gunakan untuk masuk. Kami membalas dalam satu bulan.';

  @override
  String get privacyCopyAction => 'Email';

  @override
  String get privacyConsentTitle => 'Persetujuan untuk setiap anak';

  @override
  String get privacyConsentDesc => 'Tinjau atau cabut, satu per satu per anak';

  @override
  String get privacyOpen => 'Buka';

  @override
  String get privacyChooseChild => 'Pilih anak';

  @override
  String get privacyNoChildren => 'Belum ada anak yang ditambahkan.';

  @override
  String get privacyDeleteFamilyTitle => 'Hapus akun keluarga';

  @override
  String get privacyDeleteFamilyDesc =>
      'Menghapus seluruh keluarga sekaligus, termasuk data setiap anak. Memerlukan kata sandi Anda.';

  @override
  String get privacyDeleteSelfTitle => 'Hapus akun saya';

  @override
  String get privacyDeleteSelfDesc =>
      'Hanya menghapus akun Anda sendiri. Akun keluarga tetap berlanjut.';

  @override
  String get privacyDeleteAction => 'Hapus…';

  @override
  String get privacyLoadFailed =>
      'Tidak dapat memuat informasi data yang disimpan. Periksa koneksi Anda dan coba lagi.';

  @override
  String get privacyLoadFailedServer =>
      'Tidak dapat memuat saat ini. Coba lagi sebentar lagi.';

  @override
  String get privacyRetry => 'Coba lagi';

  @override
  String get homeTabHome => 'Beranda';

  @override
  String get homeTabFamily => 'Orang tua';

  @override
  String get homeTabSettings => 'Pengaturan';

  @override
  String get homeFilterAll => 'Semua';

  @override
  String get homeNeedsYou => 'Perlu Anda';

  @override
  String homeSafetyAlertsToReview(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count peringatan keamanan perlu ditinjau',
      one: '1 peringatan keamanan perlu ditinjau',
    );
    return '$_temp0';
  }

  @override
  String homeDurationHoursMinutes(String hours, String minutes) {
    return '$hours $minutes';
  }

  @override
  String homeRecordedOfLimit(String used, String limit) {
    return '$used tercatat · Batas $limit';
  }

  @override
  String homeRecordedOnly(Object used) {
    return '$used tercatat';
  }

  @override
  String homeLimitOnly(Object limit) {
    return 'Batas $limit';
  }

  @override
  String homeRecordedNoLimit(Object used) {
    return '$used tercatat · Tanpa batas hari ini';
  }

  @override
  String get homeNoLimitToday => 'Tanpa batas hari ini';

  @override
  String get homeRecordedUnavailable =>
      'Waktu tercatat hari ini belum tersedia.';

  @override
  String get homeNoDailyLimitSet => 'Belum ada batas harian';

  @override
  String get homeLimitUnavailable => 'Batas tidak tersedia saat ini';

  @override
  String homeTimeLeft(String duration) {
    return 'Tersisa $duration';
  }

  @override
  String homeOfLimit(String limit) {
    return 'dari $limit';
  }

  @override
  String get homeSeenJustNow => 'Terlihat baru saja';

  @override
  String homeSeenAgo(String duration) {
    return 'Terlihat $duration lalu';
  }

  @override
  String homeOfflineFor(String duration) {
    return 'Offline selama $duration';
  }

  @override
  String get homeStateAtSchool => 'Di sekolah';

  @override
  String get homeStateBedtime => 'Waktu tidur';

  @override
  String get homeStateFreeTime => 'Waktu bebas';

  @override
  String get homeStateHomework => 'Belajar';

  @override
  String get homeStatePaused => 'Dijeda';

  @override
  String homeBatteryPct(String pct) {
    return 'Baterai $pct';
  }

  @override
  String get homeBonusPlus15 => '+15 mnt';

  @override
  String get homeBonusPlus30 => '+30 mnt';

  @override
  String get homeBonusPlus1h => '+1 jam';

  @override
  String get homeBonusPlus2h => '+2 jam';

  @override
  String get homeBonusRestOfToday => 'Sisa hari ini';

  @override
  String get homeBonusRestOfTodayGranted => 'Tanpa batas untuk sisa hari ini.';

  @override
  String get homePauseInternet => 'Jeda internet';

  @override
  String get homeResumeInternet => 'Lanjutkan internet';

  @override
  String get homeLockAllDevices => 'Kunci';

  @override
  String get homeUnlockAllDevices => 'Buka kunci';

  @override
  String get homeNotYetAvailable => 'Belum tersedia';

  @override
  String get homeNotYetOnIphone => 'Belum tersedia di iPhone';

  @override
  String get homeIosExtraTimeNotYet =>
      'Waktu tambahan belum tersedia di iPhone.';

  @override
  String get homeIosAutoLiftNote =>
      'Di iPhone, Kunci dan Jeda berakhir sendiri setelah 24 jam. Kunci lagi jika perlu lebih lama.';

  @override
  String get homeKeepBlocked => 'Tetap blokir';

  @override
  String get homeNotToday => 'Jangan hari ini';

  @override
  String homeTimeRequestTitle(String child, int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$child meminta tambahan $minutes menit durasi layar',
      one: '$child meminta tambahan 1 menit durasi layar',
    );
    return '$_temp0';
  }

  @override
  String homeAccessRequestTitle(String child, String app) {
    return '$child meminta izin membuka $app';
  }

  @override
  String get homeSentToPhone => 'Dikirim ke ponsel';

  @override
  String homeSendingBonusSnack(String duration) {
    return 'Menambahkan $duration untuk hari ini';
  }

  @override
  String get homeExampleBadge => 'Contoh';

  @override
  String get p01WelcomeSubtitle =>
      'Gambaran lebih jelas tentang keseharian digital keluarga Anda.';

  @override
  String get p01ExampleBadge => 'Contoh';

  @override
  String get p01NoAdsLine =>
      'Tanpa iklan. Data keluarga Anda tidak pernah dijual.';

  @override
  String get p01PreviewScreenTimeValue => 'Tersisa 1 jam 20 mnt';

  @override
  String get p01PreviewBedtimeValue => '21:30 → 07:00';

  @override
  String get p01PreviewAppsValue => '2 diblokir';

  @override
  String get p01PreviewLocationValue => 'Di sekolah';

  @override
  String appsFilterAllowed(Object count) {
    return 'Diizinkan ($count)';
  }

  @override
  String appsLimitSheetTitle(Object app) {
    return 'Batas harian untuk $app';
  }

  @override
  String get appsNoLimit => 'Tanpa batas';

  @override
  String get appsIphoneNoAppList =>
      'iPhone belum mengirimkan daftar aplikasinya.';

  @override
  String get p14DayToday => 'Hari ini';

  @override
  String get p14DayYesterday => 'Kemarin';

  @override
  String get locationP13AllChildren => 'Semua';

  @override
  String get locationP13Refresh => 'Segarkan';

  @override
  String get locationP13Refreshing => 'Memeriksa…';

  @override
  String get locationP13Directions => 'Rute';

  @override
  String get locationP13EarlierToday => 'Tadi hari ini';

  @override
  String get locationP13EarlierTodayEmpty =>
      'Belum ada tempat sebelumnya yang tercatat hari ini.';

  @override
  String get locationP13SavedPlacesTitle => 'Tempat tersimpan';

  @override
  String get locationP13AddPlace => 'Tambah tempat';

  @override
  String get locationP13AlertsEnterLeave => 'Peringatan tiba & pergi';

  @override
  String get locationP13AlertsEnterOnly => 'Peringatan tiba';

  @override
  String get locationP13AlertsLeaveOnly => 'Peringatan pergi';

  @override
  String get locationP13AlertsOff => 'Peringatan mati';

  @override
  String get locationP13NoLocationYet => 'Belum ada lokasi yang dilaporkan.';

  @override
  String get locationP13RingNotYetOnIphone => 'Belum tersedia di iPhone';

  @override
  String locationP13RadiusMeters(String meters) {
    return 'Radius $meters m';
  }

  @override
  String hoursMinutesShort(int hours, int minutes) {
    return '$hours jam $minutes mnt';
  }

  @override
  String get insightsNoDailyLimit => 'Tanpa batas harian';

  @override
  String insightsBonusIncluded(String minutes) {
    return '+$minutes bonus';
  }

  @override
  String insightsRingUsedOfLimit(String used, String limit) {
    return '$used dari $limit';
  }

  @override
  String insightsRingOverLimit(String minutes) {
    return 'Melebihi $minutes';
  }

  @override
  String insightsRingLeft(String minutes) {
    return 'Tersisa $minutes';
  }

  @override
  String get insightsRecordedScreenTime => 'Durasi layar tercatat';

  @override
  String get insightsRecordedMayBeIncomplete =>
      'Waktu tercatat mungkin belum lengkap atau berubah nanti.';

  @override
  String insightsRingRecordedOnly(String used) {
    return '$used tercatat';
  }

  @override
  String insightsRingLimitOnly(String limit) {
    return 'Batas $limit';
  }

  @override
  String get insightsAttributedToApps => 'Jumlah waktu aplikasi';

  @override
  String get insightsAttributedCenterCaption => 'semua aplikasi';

  @override
  String get insightsAppTimesMayDiffer =>
      'Jumlah waktu aplikasi dapat melebihi atau kurang dari total tercatat.';

  @override
  String get insightsAppBreakdownUnavailable =>
      'Rincian aplikasi tidak tersedia untuk periode ini';

  @override
  String insightsBreakdownHeaderA11y(String basis, String total) {
    return '$basis, $total';
  }

  @override
  String insightsAppShareA11y(String app, String amount, int pct) {
    return '$app, $amount, $pct persen';
  }

  @override
  String insightsTrendRecordedPeakAndAvg(String peak, String avg) {
    return 'Waktu tercatat · Tertinggi $peak · Rata-rata $avg/hari';
  }

  @override
  String get insightsTrendDayList => 'Waktu tercatat per hari';

  @override
  String insightsTrendDayPointA11y(String date, String amount) {
    return '$date, $amount tercatat';
  }

  @override
  String get insightsCategoriesTitle => 'Waktu menurut kategori';

  @override
  String get insightsAllCategories => 'Semua';

  @override
  String get insightsCategorySocial => 'Sosial';

  @override
  String get insightsCategoryVideo => 'Video & audio';

  @override
  String get insightsCategoryGames => 'Game';

  @override
  String get insightsCategoryBrowsing => 'Penjelajahan';

  @override
  String get insightsCategoryLearning => 'Belajar';

  @override
  String get insightsCategoryCommunication => 'Pesan';

  @override
  String get insightsCategoryOther => 'Lainnya';

  @override
  String get insightsAppsTitle => 'Aplikasi';

  @override
  String get insightsSortTime => 'Menurut waktu';

  @override
  String get insightsSortCategory => 'Menurut kategori';

  @override
  String get insightsTrendTitle => 'Tren harian';

  @override
  String get insightsTrendLimitLine => 'Batas harian';

  @override
  String insightsTrendPeakAndAvg(String peak, String avg) {
    return 'Tertinggi $peak · Rata-rata $avg/hari';
  }

  @override
  String get insightsTimelineTitle => 'Linimasa aktivitas';

  @override
  String get insightsTimelineEmpty =>
      'Tidak ada aktivitas terbaru pada periode ini';

  @override
  String insightsTimelineShowAll(int count) {
    return 'Tampilkan semua ($count)';
  }

  @override
  String get insightsTimelineShowLess => 'Tampilkan lebih sedikit';

  @override
  String get insightsTimelineBlockedSite => 'Situs diblokir';

  @override
  String get insightsTimelineVisitedSite => 'Situs dikunjungi';

  @override
  String get insightsTimelineSocialConcern => 'Pesan perlu diperiksa';

  @override
  String get insightsTimelineCall => 'Panggilan telepon';

  @override
  String get insightsTimelineSms => 'Pesan SMS';

  @override
  String get insightsTimelineLocked => 'Perangkat terkunci';

  @override
  String insightsSharePercent(int pct) {
    return '$pct%';
  }

  @override
  String get registerCheckInbox =>
      'Periksa kotak masuk email Anda untuk melanjutkan.';

  @override
  String get verifyEmailTitle => 'Konfirmasi email Anda';

  @override
  String verifyEmailBody(String email) {
    return 'Kami mengirim tautan ke $email. Buka tautan tersebut untuk menyelesaikan penyiapan OSRA. Anda dapat membukanya di perangkat mana saja.';
  }

  @override
  String get verifyEmailCheckButton => 'Saya sudah mengonfirmasinya';

  @override
  String get verifyEmailNotYet =>
      'Belum terkonfirmasi. Buka tautan di email terlebih dahulu, lalu coba lagi.';

  @override
  String get verifyEmailCheckFailed =>
      'Tidak dapat memeriksa konfirmasi email Anda. Coba lagi.';

  @override
  String get verifyEmailResend => 'Kirim tautan baru';

  @override
  String get verifyEmailResent =>
      'Jika email belum tiba, tautan baru sedang dikirim. Periksa folder spam Anda juga.';

  @override
  String get verifyEmailResendFailed =>
      'Tidak dapat mengirim tautan tersebut. Periksa koneksi Anda dan coba lagi.';

  @override
  String verifyEmailSendFailed(String email) {
    return 'Kami tidak dapat mengirim email ke $email. Coba lagi dalam beberapa menit.';
  }

  @override
  String get phoneSectionTitle => 'Kode SMS';

  @override
  String get phoneSectionBody =>
      'Dapatkan kode masuk 6 digit melalui SMS. Jika Anda juga menyiapkan aplikasi autentikator, OSRA akan meminta kode autentikator sebagai gantinya.';

  @override
  String get phoneStatusNone => 'Belum ada nomor telepon';

  @override
  String phoneStatusVerified(String masked) {
    return 'Nomor telepon berakhiran $masked';
  }

  @override
  String get smsStatusOn => 'Kode SMS aktif';

  @override
  String get smsStatusOff => 'Kode SMS nonaktif';

  @override
  String get phoneAddButton => 'Tambah nomor telepon';

  @override
  String get phoneChangeButton => 'Ubah nomor telepon';

  @override
  String get smsTurnOnButton => 'Aktifkan kode SMS';

  @override
  String get smsTurnOffButton => 'Nonaktifkan kode SMS';

  @override
  String get smsSignOutNote =>
      'Mengaktifkan atau menonaktifkan kode, atau mengubah nomor Anda, akan mengeluarkan Anda dari semua perangkat, termasuk perangkat ini.';

  @override
  String get phoneStatusLoadFailed =>
      'Tidak dapat memuat pengaturan telepon Anda. Coba lagi.';

  @override
  String get phoneVerifyTitle => 'Verifikasi nomor telepon Anda';

  @override
  String get phoneChangeTitle => 'Ubah nomor telepon Anda';

  @override
  String phoneNumberHelper(String example) {
    return 'Sertakan kode negara, misalnya $example.';
  }

  @override
  String get phoneSendCode => 'Kirim kode';

  @override
  String phoneCodeSent(String masked) {
    return 'Kami mengirim kode 6 digit ke nomor berakhiran $masked.';
  }

  @override
  String get phoneCodeLabel => 'Kode';

  @override
  String get phoneConfirmButton => 'Konfirmasi';

  @override
  String get phoneResend => 'Kirim kode baru';

  @override
  String phoneVerifiedDone(String masked) {
    return 'Nomor berakhiran $masked telah diverifikasi.';
  }

  @override
  String get smsLoginTitle => 'Masukkan kode dari SMS Anda';

  @override
  String smsLoginBody(String masked) {
    return 'Kami mengirim kode 6 digit ke ponsel berakhiran $masked. Kode kedaluwarsa dalam 5 menit.';
  }

  @override
  String get smsLoginVerify => 'Verifikasi dan masuk';

  @override
  String get smsLoginCantGetCode =>
      'Tidak menerima kode? Gunakan kode pemulihan';

  @override
  String get smsLoginStartOver => 'Mulai lagi';

  @override
  String get securitySignedOutNotice =>
      'Pengaturan masuk Anda berubah, sehingga Anda dikeluarkan dari semua perangkat. Silakan masuk kembali.';

  @override
  String phoneErrInvalidNumber(String example) {
    return 'Masukkan nomor lengkap dengan kode negara, misalnya $example.';
  }

  @override
  String get phoneErrCountry =>
      'Kode SMS belum tersedia untuk nomor di negara tersebut.';

  @override
  String get phoneErrAuthenticatorNeeded =>
      'Masukkan kode saat ini dari aplikasi autentikator Anda untuk memastikan ini Anda.';

  @override
  String get phoneErrCooldown =>
      'Kami baru saja mengirim kode. Tunggu satu menit sebelum meminta kode lain.';

  @override
  String get phoneErrDailyLimit =>
      'Anda terlalu sering meminta kode hari ini. Coba lagi besok, atau gunakan kode pemulihan.';

  @override
  String get phoneErrSmsUnavailable =>
      'Kami tidak dapat mengirim SMS saat ini. Coba lagi dalam beberapa menit.';

  @override
  String get phoneErrSmsDisabled =>
      'Kode SMS sedang dinonaktifkan untuk saat ini.';

  @override
  String get phoneErrDeliveryFailed =>
      'Kami tidak dapat mengirim SMS ke nomor tersebut. Periksa nomornya dan coba lagi.';

  @override
  String get phoneErrWrongCode =>
      'Kode tersebut tidak benar. Periksa SMS dan coba lagi.';

  @override
  String get phoneErrExpired =>
      'Kode tersebut sudah kedaluwarsa. Minta kode baru.';

  @override
  String get phoneErrTooManyWrong =>
      'Terlalu banyak kode salah. Minta kode baru, atau gunakan kode pemulihan.';

  @override
  String get phoneErrNotVerified =>
      'Tambahkan dan konfirmasi nomor telepon terlebih dahulu.';

  @override
  String get smsErrUnavailableAtLogin =>
      'Kami tidak dapat mengirim kode ke ponsel Anda. Gunakan kode pemulihan, atau atur ulang verifikasi dua langkah.';

  @override
  String get smsErrUseAuthenticator =>
      'Gunakan kode dari aplikasi autentikator Anda untuk masuk.';

  @override
  String get socialContextBeforeLabel => 'Pesan sebelumnya';

  @override
  String get socialContextFlaggedLabel => 'Pesan ditandai';

  @override
  String get socialContextAfterLabel => 'Pesan berikutnya';

  @override
  String get socialContextDirectionInbound => 'Diterima';

  @override
  String get socialContextDirectionOutbound => 'Terkirim';

  @override
  String socialAlertSentToContact(String contact) {
    return 'Dikirim ke $contact';
  }

  @override
  String socialAlertChatWithContact(String contact) {
    return 'Chat dengan $contact';
  }

  @override
  String get socialContextDirectionUnknown => 'Pengirim belum dipastikan';

  @override
  String get chatNameUncertainTitle => 'Nama obrolan belum pasti';

  @override
  String get chatNameUncertainBody =>
      'Kami tidak dapat memastikan dari obrolan mana pesan ini berasal. Jika pesan ini membuat Anda khawatir, bicaralah dengan anak Anda dan lihat ponselnya bersama.';

  @override
  String get chatNameUncertainButton => 'Mengerti';

  @override
  String deleteChildButton(String child) {
    return 'Hapus $child dari OSRA';
  }

  @override
  String deleteChildTitle(String child) {
    return 'Hapus $child?';
  }

  @override
  String deleteChildBody(String child) {
    return 'Tindakan ini menghapus permanen aturan, peringatan, aktivitas, dan riwayat lokasi $child, serta melepas pemasangan ponselnya. Ponsel tersebut tidak akan terlindungi lagi. Tindakan ini tidak dapat dibatalkan.';
  }

  @override
  String get deleteChildConfirm => 'Hapus permanen';

  @override
  String get deleteChildWrongProof =>
      'Kata sandi atau kode tersebut tidak benar. Tidak ada yang dihapus.';

  @override
  String get deleteChildRateLimited =>
      'Terlalu banyak percobaan. Tunggu beberapa menit lalu coba lagi. Tidak ada yang dihapus.';

  @override
  String deleteChildFailed(String child) {
    return 'Kami tidak dapat memastikan apakah $child sudah dihapus. Periksa daftar keluarga Anda sebelum mencoba lagi.';
  }

  @override
  String deleteChildDone(String child) {
    return '$child telah dihapus. Ponselnya tidak lagi terlindungi.';
  }

  @override
  String get alertCategoryChildDeleted => 'Anak dihapus';

  @override
  String alertTitleChildDeleted(String child) {
    return '$child telah dihapus';
  }

  @override
  String alertBodyChildDeleted(String who, String child) {
    return '$who menghapus $child dari keluarga Anda di OSRA. Data $child telah dihapus dan ponselnya tidak lagi terlindungi. Jika ini kekeliruan, $who dapat menambahkan $child lagi dan memasangkan ponselnya.';
  }

  @override
  String alertBodyChildDeletedNoName(String who) {
    return '$who menghapus seorang anak dari keluarga Anda di OSRA. Data anak tersebut telah dihapus dan perangkatnya tidak lagi terlindungi. Daftar keluarga Anda menunjukkan siapa yang masih ada. Jika ini kekeliruan, $who dapat menambahkan anak tersebut lagi dan memasangkan perangkatnya.';
  }

  @override
  String get alertTitleLocationDisabled => 'Lokasi dinonaktifkan';

  @override
  String get alertBodyLocationDisabled =>
      'Layanan lokasi dinonaktifkan di perangkat ini. Aplikasi lain diblokir hingga lokasi diaktifkan kembali.';

  @override
  String get alertTitleLocationRestored => 'Lokasi diaktifkan kembali';

  @override
  String get alertBodyLocationRestored =>
      'Lokasi kembali aktif untuk perangkat ini. Penggunaan normal dilanjutkan.';

  @override
  String get alertTitleAccessibilityRestored =>
      'Aksesibilitas diaktifkan kembali';

  @override
  String get alertBodyAccessibilityRestored =>
      'Aksesibilitas kembali aktif untuk perangkat ini. Perlindungan dilanjutkan.';

  @override
  String commandRefusedLocationServicesDisabled(String command, String device) {
    return '$command tidak dapat dijalankan karena Lokasi nonaktif di $device. Aktifkan Lokasi di pengaturan perangkat lalu coba lagi.';
  }

  @override
  String get homeAddPhoneTitle => 'Tambahkan nomor telepon Anda';

  @override
  String get homeAddPhoneBody =>
      'Tambahkan nomor telepon terverifikasi agar anak Anda dapat menghubungi Anda saat mengetuk Hubungi orang tua.';

  @override
  String get alertMarkReviewed => 'Tandai sudah ditinjau';

  @override
  String get alertMarkAllReviewed => 'Tandai semua sudah ditinjau';

  @override
  String get alertReviewed => 'Sudah ditinjau';

  @override
  String durationMinutes(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes menit',
      one: '1 menit',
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
      other: '$minutes menit',
      one: '1 menit',
    );
    return '$_temp0 $_temp1';
  }

  @override
  String dailyLimitDuration(String duration) {
    return 'Batas harian: $duration';
  }

  @override
  String weekendLimitDuration(String duration) {
    return 'Batas akhir pekan: $duration';
  }

  @override
  String screenTimeTodayBadge(String day, String limitName, String duration) {
    return 'Hari ini ($day): batas $limitName, $duration';
  }

  @override
  String screenTimeDaysRange(String firstDay, String lastDay) {
    return '$firstDay–$lastDay';
  }

  @override
  String screenTimeNotTodayNote(String days, String otherLimit) {
    return 'Batas ini berlaku $days. Hari ini menggunakan batas $otherLimit.';
  }

  @override
  String get screenTimeAlsoChangeToday => 'Ubah batas hari ini juga';

  @override
  String screenTimeTodayChanged(String duration) {
    return 'Batas hari ini sekarang $duration.';
  }

  @override
  String get screenTimeTodayChip => 'Hari ini';

  @override
  String get screenTimeLimitDaily => 'harian';

  @override
  String get screenTimeLimitWeekend => 'akhir pekan';

  @override
  String alertBodySearchFlagged(String engine) {
    return 'Pencarian yang mengkhawatirkan dilakukan di $engine.';
  }

  @override
  String get alertBodySearchFlaggedInApp =>
      'Pencarian yang mengkhawatirkan dilakukan di dalam aplikasi.';

  @override
  String get alertBodySearchFlaggedGoogleApp =>
      'Pencarian yang mengkhawatirkan dilakukan di aplikasi Google.';

  @override
  String get alertBodySearchFlaggedBrowser =>
      'Pencarian yang mengkhawatirkan dilakukan di browser.';

  @override
  String get searchSourceGoogleApp => 'Aplikasi Google';

  @override
  String get searchSourceInApp => 'Pencarian dalam aplikasi';

  @override
  String get searchSourceBrowser => 'Browser';

  @override
  String get searchAlertSearchedLabel => 'Dicari';

  @override
  String searchAlertMoreSearches(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count pencarian lainnya dalam periode ini',
      one: '1 pencarian lainnya dalam periode ini',
    );
    return '$_temp0';
  }

  @override
  String get searchAlertWordsUnavailable =>
      'Kata pencarian tidak lagi tersedia.';

  @override
  String scheduleOverlapSchool(String days) {
    return 'Jadwal ini bertabrakan dengan jam sekolah pada $days. Ubah salah satunya.';
  }

  @override
  String get weekdayAllDays => 'setiap hari';

  @override
  String get notifyLevelsTitle => 'Notifikasi';

  @override
  String get notifyLevelsRowLabel => 'Notifikasi peringatan';

  @override
  String get notifyLevelsIntro =>
      'Pilih cara ponsel ini memberi tahu Anda untuk setiap jenis peringatan. Semua peringatan tetap tersimpan di Peringatan, apa pun pilihan Anda.';

  @override
  String get notifyLevelsGroupSafety => 'Keamanan';

  @override
  String get notifyLevelsGroupActivity => 'Aktivitas';

  @override
  String get notifyLevelAlert => 'Bersuara';

  @override
  String get notifyLevelQuiet => 'Hening';

  @override
  String get notifyLevelAlertHint => 'Dengan suara, di layar kunci';

  @override
  String get notifyLevelQuietHint =>
      'Tanpa suara; tetap tampil di notifikasi Anda';

  @override
  String get notifyLevelAppOnlyHint =>
      'Tanpa notifikasi. Hanya tampil di Peringatan';

  @override
  String get notifyLevelLocked => 'Selalu aktif, demi keamanan anak Anda';

  @override
  String notifyLevelsOffConfirmTitle(String category) {
    return 'Nonaktifkan notifikasi untuk $category?';
  }

  @override
  String get notifyLevelsOffConfirmBody =>
      'Anda tidak akan menerima notifikasi untuk peringatan ini. Peringatan tetap akan muncul di Peringatan.';

  @override
  String get notifyLevelsOffConfirm => 'Nonaktifkan';

  @override
  String get notifyLevelsLoadFailed =>
      'Tidak dapat memuat pengaturan notifikasi. Periksa koneksi Anda dan coba lagi.';

  @override
  String get notifyLevelsSummaryDefault => 'Semua aktif';

  @override
  String get notifyLevelsSummaryCustom => 'Kustom';

  @override
  String notifyLevelsQuietConfirmTitle(String category) {
    return 'Buat $category hening?';
  }

  @override
  String get notifyLevelsQuietConfirmBody =>
      'Peringatan ini akan masuk tanpa suara, sehingga Anda mungkin tidak langsung menyadarinya. Peringatan tetap akan muncul di Peringatan.';

  @override
  String get notifyLevelsQuietConfirm => 'Buat hening';

  @override
  String get notifyLevelsFamilyMuted =>
      'Notifikasi push nonaktif untuk seluruh keluarga di Preferensi ringkasan. Hanya peringatan SOS dan perlindungan yang akan masuk ke ponsel ini hingga diaktifkan kembali.';

  @override
  String get notifyLevelsNoAlertAccess =>
      'Peran Anda di keluarga ini tidak mencakup peringatan, sehingga ponsel ini tidak menerima notifikasi peringatan. Pemilik keluarga dapat mengubahnya.';

  @override
  String get alertTitleAgentUpdated => 'OSRA Kids diperbarui di sebuah ponsel';

  @override
  String get alertTitleDeviceSilent => 'Sebuah perangkat berhenti melapor';

  @override
  String get alertTitleProtectionOff => 'Perlindungan OSRA dimatikan';

  @override
  String get alertTitleAdminRemoved =>
      'Perlindungan penghapusan instalasi dimatikan';

  @override
  String get alertTitleRemovalAttempt =>
      'Seseorang mencoba menghapus perlindungan';

  @override
  String get alertTitlePinLocked =>
      'Terlalu banyak percobaan PIN orang tua yang salah';

  @override
  String get alertTitleFilterOff => 'Filter web terputus';

  @override
  String get alertTitleFilterBypassed => 'Filter web dilewati';

  @override
  String get alertTitleOverlayRevoked => 'Izin layar pemblokiran dicabut';

  @override
  String alertBodyDeviceRestarted(String model) {
    return '$model dimulai ulang.';
  }

  @override
  String get alertBodyWebThreat =>
      'Perangkat ini mencoba terhubung ke situs yang diblokir, dan OSRA menghentikannya. Ini bisa terjadi di latar belakang, meskipun tidak ada yang membuka halamannya.';

  @override
  String alertBodyWebThreatNamed(String site) {
    return 'Perangkat ini mencoba terhubung ke $site, dan OSRA menghentikannya. Ini bisa terjadi di latar belakang, meskipun tidak ada yang membuka halamannya.';
  }

  @override
  String get alertBodyAppBlocked =>
      'Anak Anda mencoba membuka aplikasi yang diblokir.';

  @override
  String get alertBodyScreenTimeExceeded =>
      'Anak Anda telah mencapai batas waktu layar.';

  @override
  String get alertBodyGeofenceGeneric =>
      'Lokasi anak Anda berubah di sekitar tempat tersimpan.';

  @override
  String get alertBodySos =>
      'Anak Anda mengirim peringatan SOS. Buka OSRA untuk memeriksanya.';

  @override
  String get alertBodyAiConcern =>
      'Konten yang mengkhawatirkan terdeteksi. Buka OSRA untuk meninjaunya.';

  @override
  String get alertBodyCyberbullying =>
      'Kemungkinan perundungan siber terdeteksi. Buka OSRA untuk meninjaunya.';

  @override
  String get alertBodySelfHarm =>
      'Kemungkinan risiko melukai diri terdeteksi. Buka OSRA untuk meninjaunya.';

  @override
  String get alertBodyGrooming =>
      'Kemungkinan grooming terdeteksi. Buka OSRA untuk meninjaunya.';

  @override
  String get alertBodyTamper =>
      'Perlindungan OSRA memerlukan perhatian Anda. Buka OSRA untuk meninjau apa yang terjadi.';

  @override
  String get alertBodyAgentUpdated => 'OSRA Kids diperbarui di sebuah ponsel.';

  @override
  String alertBodyAgentUpdatedVersioned(String build) {
    return 'OSRA Kids diperbarui ke versi $build di sebuah ponsel.';
  }

  @override
  String alertBodyDeviceReplaced(String newModel) {
    return '$newModel dihubungkan kembali ke OSRA, dan entri lamanya dihapus. Jika bukan Anda yang melakukannya, periksa perangkat anak Anda.';
  }

  @override
  String get alertBodyVpnDetected =>
      'VPN yang dapat melewati perlindungan OSRA terdeteksi.';

  @override
  String alertBodyAppFirstUsed(String app, String child) {
    return '$app dibuka untuk pertama kali di ponsel $child.';
  }

  @override
  String get alertBodyAppFirstUsedNoName =>
      'Aplikasi baru dibuka untuk pertama kali di ponsel anak Anda.';

  @override
  String alertBodyAppInstalled(String app, String child) {
    return '$app dipasang di ponsel $child.';
  }

  @override
  String get alertBodyInstallNoName =>
      'Aplikasi baru dipasang di ponsel anak Anda.';

  @override
  String get alertBodyUnknownContact =>
      'Anak Anda dihubungi oleh orang yang tidak dikenal.';

  @override
  String get alertBodyRingGeneric => 'Ada pembaruan tentang dering ponsel.';

  @override
  String get alertBodyGeneric => 'Buka OSRA untuk meninjau peringatan ini.';

  @override
  String get alertOnlyInEnglish =>
      'Peringatan ini belum tersedia dalam bahasa Anda, sehingga ditampilkan dalam bahasa Inggris. Pembaruan aplikasi OSRA mungkin mengubah hal ini.';

  @override
  String alertBodyDeviceSilent(String model, int minutes) {
    return '$model belum melapor selama $minutes menit.';
  }

  @override
  String alertBodyGeofenceEnter(String label) {
    return 'Anak Anda memasuki $label.';
  }

  @override
  String alertBodyGeofenceExit(String label) {
    return 'Anak Anda meninggalkan $label.';
  }

  @override
  String alertCrossingWasAt(String time) {
    return 'Ini terjadi pukul $time.';
  }

  @override
  String alertCrossingWasOn(String date, String time) {
    return 'Ini terjadi pada $date pukul $time.';
  }

  @override
  String alertBodySocialConcern(String app) {
    return 'Masalah keamanan terdeteksi di $app.';
  }

  @override
  String get alertBodyYouTubeFlagged =>
      'Video YouTube yang ditandai telah ditonton.';

  @override
  String get phoneWhatsAppIntro =>
      'Kami akan mengirim kode 6 digit ke nomor ini melalui WhatsApp.';

  @override
  String phoneWhatsAppCodeSent(String masked) {
    return 'Kami mengirim kode 6 digit melalui WhatsApp ke nomor berakhiran $masked.';
  }

  @override
  String phoneResendIn(int seconds) {
    return 'Kirim kode baru dalam $seconds dtk';
  }

  @override
  String get phoneWhatsAppFallback => 'Tidak menerima kode? Coba lagi nanti.';

  @override
  String get whatsappLoginTitle => 'Masukkan kode dari WhatsApp';

  @override
  String whatsappLoginBody(String masked) {
    return 'Kami mengirim kode 6 digit melalui WhatsApp ke nomor berakhiran $masked. Kode kedaluwarsa dalam 5 menit.';
  }

  @override
  String get whatsappSectionTitle => 'Kode WhatsApp';

  @override
  String get whatsappSectionBody =>
      'Dapatkan kode masuk 6 digit melalui WhatsApp. Jika Anda juga menyiapkan aplikasi autentikator, OSRA akan meminta kodenya.';

  @override
  String get whatsappStatusOn => 'Kode WhatsApp aktif';

  @override
  String get whatsappStatusOff => 'Kode WhatsApp nonaktif';

  @override
  String get whatsappTurnOnButton => 'Aktifkan kode WhatsApp';

  @override
  String get whatsappTurnOffButton => 'Nonaktifkan kode WhatsApp';

  @override
  String get whatsappErrCountry =>
      'Kode WhatsApp belum tersedia untuk nomor di negara tersebut.';

  @override
  String get whatsappErrUnavailable =>
      'Kami tidak dapat mengirim kode WhatsApp saat ini. Coba lagi dalam beberapa menit.';

  @override
  String get whatsappErrDisabled => 'Kode WhatsApp sedang dinonaktifkan.';

  @override
  String get whatsappErrDeliveryFailed =>
      'Kami tidak dapat mengirim kode WhatsApp ke nomor tersebut. Periksa nomornya lalu coba lagi.';

  @override
  String get whatsappErrWrongCode =>
      'Kode tidak benar. Periksa WhatsApp Anda lalu coba lagi.';

  @override
  String get alertCategoryUpdateDeclined => 'Pembaruan OSRA Kids';

  @override
  String get alertTitleUpdateDeclined => 'Pembaruan OSRA Kids tidak dipasang';

  @override
  String get alertTitleUpdateOverdue => 'OSRA Kids masih versi lama';

  @override
  String alertBodyUpdateDeclined(String childName) {
    return '$childName tidak memasang pembaruan OSRA Kids. Ponselnya tetap di versi lama sampai pembaruan dipasang.';
  }

  @override
  String alertBodyUpdateOverdue(String childName) {
    return 'Ponsel $childName menggunakan OSRA Kids versi lama. Versi lama tetap melindungi sementara ini.';
  }

  @override
  String alertTitleUpdateBlocked(String child) {
    return 'OSRA Kids perlu diperbarui di ponsel $child';
  }

  @override
  String get alertTitleUpdateBlockedGeneric =>
      'OSRA Kids perlu diperbarui di ponsel anak Anda';

  @override
  String get alertBodyUpdateBlocked =>
      'Ponsel tidak dapat memperbarui OSRA Kids secara otomatis. Buka OSRA Kids di ponsel tersebut dan ikuti petunjuk pembaruan.';

  @override
  String alertBodyUpdateBlockedVersioned(String build) {
    return 'Ponsel tidak dapat memasang OSRA Kids versi $build dengan sendirinya. Buka OSRA Kids di ponsel tersebut dan ketuk Lanjutkan pemasangan.';
  }

  @override
  String get alertBodyUpdateNotificationsBlocked =>
      'Notifikasi OSRA Kids dinonaktifkan di ponsel tersebut. Buka OSRA Kids di sana untuk melanjutkan pembaruan.';

  @override
  String alertBodyUpdateNotificationsBlockedVersioned(String build) {
    return 'Notifikasi OSRA Kids dinonaktifkan di ponsel tersebut, jadi versi $build sedang menunggu. Buka OSRA Kids di sana dan ketuk Lanjutkan pemasangan.';
  }

  @override
  String get alertBodyUpdateVerificationRefused =>
      'Android memblokir pembaruan OSRA Kids saat verifikasi. Buka OSRA Kids di ponsel tersebut untuk memeriksa pembaruan.';

  @override
  String get playProtectPairingCardTitle => 'Jika Google Play Protect muncul';

  @override
  String get playProtectPairingCardBody =>
      'Google memeriksa aplikasi yang dipasang di luar Play Store. OSRA Kids aman; ketuk \"Tetap instal\" saat instalasi atau pembaruan.';

  @override
  String playProtectUpdateWaitingTitle(String childName) {
    return 'Pembaruan perlu satu ketukan di ponsel $childName';
  }

  @override
  String get playProtectUpdateGuideBody =>
      'Google memeriksa aplikasi yang dipasang di luar Play Store. OSRA Kids aman; ketuk \"Tetap instal\".';

  @override
  String playProtectCurrentVersion(String version) {
    return 'Di ponsel: #$version';
  }

  @override
  String playProtectReadyVersion(String version) {
    return 'Siap: #$version';
  }

  @override
  String get playProtectStepScan => 'Google Play Protect memindai pembaruan';

  @override
  String get playProtectStepInstallAnyway => 'Ketuk \"Tetap instal\"';

  @override
  String get playProtectStepDone => 'Pembaruan selesai secara otomatis';

  @override
  String get playProtectAnimScan => 'Pemindaian Play Protect';

  @override
  String get playProtectAnimInstallAnyway => 'Tetap instal';

  @override
  String get playProtectAnimDone => 'Diperbarui';

  @override
  String get alertTitleUnlockedByParentPin => 'Dibuka dengan PIN orang tua';

  @override
  String alertBodyUnlockedByParentPin(String device) {
    return '$device dibuka dengan PIN orang tua. Jika bukan orang tua yang melakukannya, ganti PIN-nya.';
  }

  @override
  String get alertTitleParentPinSet => 'PIN orang tua telah dibuat';

  @override
  String alertBodyParentPinSet(String childName) {
    return 'PIN orang tua telah dibuat di OSRA Kids pada ponsel $childName. Jika bukan orang tua yang melakukannya, ganti PIN-nya.';
  }

  @override
  String get alertTitleUnpairedByParentPin => 'Ponsel terputus';

  @override
  String alertBodyUnpairedByParentPin(String childName) {
    return 'Ponsel $childName telah diputus. Kunci, Dering, dan peringatan tidak akan sampai hingga Anda menghubungkannya lagi.';
  }

  @override
  String socialAppSecondCopy(String app) {
    return '$app (salinan kedua)';
  }

  @override
  String get setupRoutineTitle => 'Rutinitas harian';

  @override
  String setupRoutineBody(String child) {
    return 'Pilih yang berlaku untuk $child. Anda dapat mengubahnya kapan saja.';
  }

  @override
  String get setupRoutineDailyLimit => 'Durasi layar harian';

  @override
  String get setupRoutineSkip => 'Lewati dulu';

  @override
  String setupRoutineCardTitle(String child) {
    return 'Atur rutinitas $child';
  }

  @override
  String get setupRoutineCardBody =>
      'Belum ada batas durasi layar, waktu tidur, atau jam sekolah.';

  @override
  String get setupRoutineCardAction => 'Atur';

  @override
  String get consentDeclaredByParent => 'Dinyatakan oleh orang tua';

  @override
  String get screenTimeOpenDesc =>
      'Batas, waktu tambahan, dan penggunaan hari ini';

  @override
  String get stAddTimeHeader => 'Tambah waktu · hari ini saja';

  @override
  String get stEveryWeekHeader => 'Setiap minggu';

  @override
  String stHoursMinutes(String hours, String minutes) {
    return '$hours $minutes';
  }

  @override
  String get stIphoneNotYet =>
      'Belum tersedia di iPhone: waktu terpakai dan batas harian hanya berlaku di ponsel Android.';

  @override
  String stLeftToday(String left) {
    return 'Tersisa $left hari ini';
  }

  @override
  String stLess(String label) {
    return 'Kurangi waktu untuk $label';
  }

  @override
  String get stLoadFailed => 'Tidak dapat memuat durasi layar.';

  @override
  String stMore(String label) {
    return 'Tambah waktu untuk $label';
  }

  @override
  String get stNeverCounted => 'Selalu diizinkan';

  @override
  String stNeverCountedCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count aplikasi selalu diizinkan',
      one: '1 aplikasi selalu diizinkan',
    );
    return '$_temp0';
  }

  @override
  String get stNeverCountedNone => 'Belum ada aplikasi yang selalu diizinkan';

  @override
  String get stNoLimit => 'Tanpa batas';

  @override
  String get stNoLimitSet => 'Belum ada batas harian';

  @override
  String get stNoUseYet =>
      'Belum ada penggunaan aplikasi yang dilaporkan hari ini';

  @override
  String stOverLimit(String over) {
    return 'Melebihi batas hari ini sebesar $over';
  }

  @override
  String get stRestOfTodayHint =>
      'Waktu tidur dan aplikasi yang diblokir tetap berlaku.';

  @override
  String get stRestOfTodayHold => 'Menghapus batas untuk sisa hari ini';

  @override
  String get stRestOfTodayLabel =>
      'Hapus batas durasi layar untuk sisa hari ini';

  @override
  String get stSameAsSchoolDays => 'Sama dengan hari sekolah';

  @override
  String get stSaveFailed => 'Tidak dapat menyimpan batas.';

  @override
  String get stSaved =>
      'Tersimpan. Ponsel akan menerapkannya saat melapor berikutnya.';

  @override
  String get stSchoolDays => 'Hari sekolah';

  @override
  String stUsedOf(String used, String limit) {
    return '$used terpakai dari $limit';
  }

  @override
  String stUsedToday(String used) {
    return '$used terpakai hari ini';
  }

  @override
  String get stView => 'Lihat';

  @override
  String get stWeekend => 'Akhir pekan';

  @override
  String get stWhereTimeWent => 'Penggunaan waktu hari ini';

  @override
  String get aboutDeviceMenu => 'Tentang perangkat ini';

  @override
  String get aboutDeviceRowApp => 'Aplikasi OSRA';

  @override
  String get aboutDeviceRowVersion => 'Versi';

  @override
  String get aboutDeviceRowEdition => 'Edisi';

  @override
  String get aboutDeviceEditionFull => 'Lengkap';

  @override
  String get aboutDeviceEditionStore => 'Toko';

  @override
  String get aboutDeviceRowSystem => 'Sistem';

  @override
  String aboutDeviceAppUpdated(String date) {
    return 'Aplikasi diperbarui $date';
  }

  @override
  String get aboutDeviceNotReported =>
      'Belum dilaporkan. Akan muncul setelah perangkat ini terhubung lagi.';

  @override
  String get aboutDeviceAppKids => 'OSRA Kids';

  @override
  String get alertTitleNotificationsOff => 'Notifikasi OSRA Kids nonaktif';

  @override
  String get alertBodyNotificationsOff =>
      'OSRA Kids tidak dapat menampilkan pemberitahuannya di ponsel anak Anda karena notifikasinya nonaktif. Di ponsel tersebut, buka OSRA Kids lalu aktifkan.';

  @override
  String get alertTitlePreciseLocationOff => 'Lokasi tepat dinonaktifkan';

  @override
  String alertBodyPreciseLocationOff(String childName) {
    return 'Ponsel $childName sekarang hanya membagikan lokasi perkiraan. Anda mungkin tidak menerima peringatan saat $childName tiba atau pergi. Di ponsel tersebut, aktifkan lokasi tepat untuk OSRA Kids.';
  }

  @override
  String get alertTitleBatteryExemptionLost =>
      'Pengaturan baterai perlu perhatian';

  @override
  String get alertBodyBatteryExemptionLost =>
      'Ponsel ini tidak mengizinkan OSRA Kids berjalan di latar belakang, sehingga perlindungan bisa berhenti. Di ponsel tersebut, buka OSRA Kids dan atur baterai ke \"Tidak ada pembatasan\".';

  @override
  String get alertBodyBatteryExemptionLostSteps =>
      'OSRA Kids tidak dapat terus berjalan di latar belakang pada ponsel ini, sehingga perlindungan bisa berhenti. Di ponsel tersebut, buka OSRA Kids, ketuk Selesaikan penyiapan, lalu masukkan PIN orang tua. Aplikasi akan menunjukkan langkah-langkahnya.';

  @override
  String get alertTitleBatterySettingOpened => 'Pengaturan baterai OSRA dibuka';

  @override
  String get alertBodyBatterySettingOpened =>
      'PIN orang tua digunakan di perangkat anak Anda untuk mengubah pengaturan baterai OSRA. Admin perangkat, yang melindungi OSRA agar tidak dihapus, nonaktif sampai langkah terakhir selesai. Jika bukan Anda atau orang tua lain yang melakukannya, periksa perangkat itu.';

  @override
  String get alertBodyBatterySettingOpenedAdminOn =>
      'PIN orang tua digunakan di perangkat anak Anda untuk mengubah pengaturan baterai OSRA. Admin perangkat sudah aktif lagi. Jika bukan Anda atau orang tua lain yang melakukannya, periksa perangkat itu.';

  @override
  String get alertTitlePermissionMissing => 'Ada izin yang belum diberikan';

  @override
  String alertBodyPermissionMissing(String childName, String steps) {
    return 'OSRA memerlukan ini di ponsel $childName: $steps. Buka OSRA Kids di ponsel tersebut untuk mengizinkannya.';
  }

  @override
  String get alertTitlePhoneBlockedScreen => 'Ponsel memblokir layar OSRA';

  @override
  String get alertBodyPhoneBlockedScreen =>
      'Ponsel anak Anda mencegah layar OSRA terbuka, jadi OSRA menutupi layar dengan cara lain. Di ponsel tersebut, buka pengaturan OSRA Kids dan izinkan \"Tampilkan jendela pop-up saat berjalan di latar belakang\".';

  @override
  String get alertTitleDeviceReplaced => 'Sebuah perangkat dihubungkan kembali';

  @override
  String get alertTitleComputerPartNotStarted =>
      'Sebagian OSRA tidak dapat dimulai di komputer';

  @override
  String get alertBodyComputerPartNotStarted =>
      'Sebagian OSRA tidak dapat dimulai di komputer. Jika kunci atau batas sedang aktif dan ini berlanjut, OSRA akan mengunci komputer agar tetap terlindungi.';

  @override
  String get alertTitleComputerLocked => 'OSRA mengunci komputer';

  @override
  String get alertBodyComputerLocked =>
      'Sebagian OSRA berhenti berjalan di komputer saat kunci atau batas sedang aktif, jadi OSRA mengunci komputer. Ini bisa terjadi dengan sendirinya atau jika seseorang menutupnya.';

  @override
  String get alertTitleRestrictionNotSaved =>
      'Kunci atau batas tidak dapat disimpan di komputer';

  @override
  String get alertBodyRestrictionNotSaved =>
      'OSRA tidak dapat menyimpan kunci atau batas saat ini di komputer. Kunci atau batas tersebut masih berlaku, dan OSRA terus mencoba menyimpannya.';

  @override
  String get changePasswordMenu => 'Ubah kata sandi';

  @override
  String get cpIntro =>
      'Mengubah kata sandi akan mengeluarkan Anda dari semua perangkat lain. Ponsel ini tetap masuk.';

  @override
  String get cpCurrent => 'Kata sandi saat ini';

  @override
  String get cpNew => 'Kata sandi baru';

  @override
  String get cpNewHint => 'Gunakan minimal 12 karakter.';

  @override
  String get cpConfirm => 'Ketik lagi kata sandi baru';

  @override
  String get cpCode => 'Kode autentikator atau kode pemulihan';

  @override
  String get cpCodeHint =>
      'Verifikasi dua langkah aktif, jadi kode juga diperlukan.';

  @override
  String get cpBusy => 'Mengubah…';

  @override
  String get cpMismatch => 'Kedua kata sandi baru tidak sama.';

  @override
  String get cpWrongCurrent => 'Kata sandi Anda saat ini salah.';

  @override
  String get cpCodeNeeded =>
      'Masukkan kode terbaru dari aplikasi autentikator Anda, atau kode pemulihan yang belum dipakai.';

  @override
  String get cpSame =>
      'Pilih kata sandi yang berbeda dari kata sandi saat ini.';

  @override
  String get cpRateLimited =>
      'Terlalu banyak percobaan. Tunggu beberapa menit, lalu coba lagi.';

  @override
  String get cpFailed =>
      'Kata sandi Anda tidak diubah. Periksa koneksi Anda dan coba lagi.';

  @override
  String get cpDone =>
      'Kata sandi diubah. Perangkat Anda yang lain sudah dikeluarkan.';

  @override
  String get cpRecoveryCodeNeeded =>
      'Kode masuk Anda dikirim ke nomor telepon Anda, dan tidak ada kode yang dikirim untuk perubahan kata sandi. Masukkan salah satu kode pemulihan Anda. Jika sudah habis, buka Verifikasi dua langkah dan buat kode pemulihan baru terlebih dahulu.';

  @override
  String get coachSectionHeading => 'Cara membicarakan hal ini';

  @override
  String get helpEmergencyUnknown => 'hubungi nomor darurat di negara Anda';

  @override
  String helpEmergencyWithNumber(String dial) {
    return 'hubungi layanan darurat di $dial';
  }

  @override
  String get helpCrisisUnknown =>
      'hubungi layanan bantuan krisis di negara Anda';

  @override
  String helpCrisisWithNumber(String dial) {
    return 'hubungi layanan bantuan krisis di $dial';
  }

  @override
  String get helpChildProtectionUnknown =>
      'hubungi layanan perlindungan anak di negara Anda';

  @override
  String helpChildProtectionWithNumber(String dial) {
    return 'hubungi saluran perlindungan anak di $dial';
  }

  @override
  String get helpStepQaCrisis => 'lalu pilih opsi 4';

  @override
  String get helpHoursOpen24h => '(buka 24 jam)';

  @override
  String get helpHoursAeCrisis =>
      '(buka setiap hari 08:00–20:00; saat Ramadan 12:00–24:00)';

  @override
  String get helpHoursSaChildProtection => '(buka setiap hari 07:00–23:00)';

  @override
  String get helpHoursSaCrisis => '(buka 08:00–20:00; Sabtu 13:00–20:00)';

  @override
  String get helpHoursQaCrisis => '(buka Sabtu sampai Kamis 08:00–18:00)';

  @override
  String get helpHoursJoChildProtection =>
      '(buka Minggu sampai Kamis 08:00–20:00, Jumat dan Sabtu 09:00–17:00)';

  @override
  String get helpHoursGbChildProtection =>
      '(buka Senin sampai Jumat 10:00–16:00)';

  @override
  String get coachSelfHarmTitle =>
      'Jika anak Anda mungkin menyakiti diri sendiri';

  @override
  String coachSelfHarmBody(String crisis, String emergency) {
    return 'Tanggapi setiap tanda dengan serius — ucapan tentang menyakiti diri sendiri jarang sekali \"sekadar mencari perhatian\". Tetap tenang, pilih momen yang tenang, dan tanyakan langsung: \"Apakah kamu terpikir untuk menyakiti diri sendiri?\" Bertanya secara terbuka tidak menanamkan ide itu; justru menunjukkan bahwa anak Anda bisa berbicara dengan Anda. Percayai mereka, hargai perasaannya, dan libatkan tenaga profesional kesehatan mental sesegera mungkin. Dalam situasi krisis, $crisis. Jika ada bahaya langsung, $emergency.';
  }

  @override
  String get coachSelfHarmTip1 =>
      'Tetap tenang dan pilih waktu yang sunyi dan pribadi.';

  @override
  String get coachSelfHarmTip2 =>
      'Tanyakan langsung — pertanyaan terbuka mendorong kejujuran.';

  @override
  String get coachSelfHarmTip3 =>
      'Dengarkan tanpa menghakimi atau meremehkan perasaannya.';

  @override
  String coachSelfHarmTip4(String emergency) {
    return 'Jika ada bahaya langsung, tetap bersama anak Anda dan $emergency.';
  }

  @override
  String get coachSelfHarmTip5 =>
      'Tindak lanjuti dengan konselor atau dokter dalam hitungan hari, bukan minggu.';

  @override
  String get coachGroomingTitle =>
      'Saat orang dewasa mungkin mencoba memanipulasi anak Anda';

  @override
  String coachGroomingBody(String childProtection, String emergency) {
    return 'Pelaku grooming online membangun kepercayaan secara perlahan: pujian, hadiah, \"candaan\", lalu rahasia dan memindahkan obrolan ke saluran pribadi. Anak Anda adalah korban, bukan pihak yang bersalah — jangan pernah menyalahkannya atas kontak tersebut. Simpan bukti: ambil tangkapan layar dan jangan hapus percakapan. Laporkan dan blokir akun itu; jika ada ancaman atau permintaan bersifat seksual, $childProtection atau hubungi polisi. Jika ada bahaya langsung, $emergency.';
  }

  @override
  String get coachGroomingTip1 =>
      'Tenangkan anak Anda: \"Kamu tidak salah — Ibu/Ayah senang kamu menceritakannya.\"';

  @override
  String get coachGroomingTip2 =>
      'Simpan tangkapan layar; jangan hapus obrolan atau memblokir sebelum bukti tersimpan.';

  @override
  String get coachGroomingTip3 =>
      'Laporkan akun tersebut ke platform lalu blokir.';

  @override
  String get coachGroomingTip4 =>
      'Waspadai sikap rahasia, hadiah, dan ajakan pindah ke aplikasi pribadi.';

  @override
  String coachGroomingTip5(String childProtection, String emergency) {
    return 'Jika ada permintaan bersifat seksual atau ancaman, $childProtection atau hubungi polisi. Jika ada bahaya langsung, $emergency.';
  }

  @override
  String get coachCyberbullyingTitle =>
      'Jika anak Anda mengalami perundungan online';

  @override
  String get coachCyberbullyingBody =>
      'Dengarkan terlebih dahulu. Menyita ponsel sebagai langkah pertama justru menghukum anak dan menutup komunikasi — perundungan bukan salah mereka. Biarkan anak menceritakan semuanya, catat kejadian beserta tanggal dan tangkapan layar, lalu blokir dan laporkan pelakunya bersama-sama. Jika melibatkan teman sekolah, hubungi pihak sekolah; ancaman yang berulang perlu dilaporkan ke platform dan, jika serius, ke polisi.';

  @override
  String get coachCyberbullyingTip1 =>
      'Dengarkan tanpa memotong; ucapkan terima kasih karena sudah bercerita.';

  @override
  String get coachCyberbullyingTip2 =>
      'Jangan mengambil perangkatnya sebagai langkah pertama — itu membuatnya makin terisolasi.';

  @override
  String get coachCyberbullyingTip3 =>
      'Dokumentasikan semuanya: tangkapan layar, tanggal, nama pengguna.';

  @override
  String get coachCyberbullyingTip4 =>
      'Blokir dan laporkan pelaku di platform tersebut.';

  @override
  String get coachCyberbullyingTip5 =>
      'Libatkan sekolah jika teman sekelas ikut terlibat.';

  @override
  String get coachCyberbullyingOutboundTitle =>
      'Jika anak Anda mengirim pesan yang menyakitkan';

  @override
  String get coachCyberbullyingOutboundBody =>
      'Mulailah dengan bertanya, bukan menuduh. Sebuah pesan bisa tampak lebih buruk di luar konteks: mungkin itu candaan antar teman, balasan karena lebih dulu disakiti, atau memang kata-kata yang tidak baik. Baca obrolan bersama dan biarkan anak menjelaskan apa yang terjadi sebelumnya. Jika kata-kata itu memang dimaksudkan untuk menyakiti, sampaikan dengan jelas bahwa hal itu tidak dapat diterima, bantu anak memahami perasaan orang lain, dan sepakati cara memperbaikinya: meminta maaf, menghapus pesan, atau rehat sejenak dari obrolan. Menyita ponsel sebagai langkah pertama justru mengajarkan menyembunyikan, bukan kebaikan.';

  @override
  String get coachCyberbullyingOutboundTip1 =>
      'Pilih momen yang tenang dan pribadi; jangan menegurnya di depan orang lain.';

  @override
  String get coachCyberbullyingOutboundTip2 =>
      'Tanyakan apa yang terjadi sebelum pesan itu dan dengarkan seluruh ceritanya.';

  @override
  String get coachCyberbullyingOutboundTip3 =>
      'Sebut perilakunya, bukan melabeli anak: \"pesan itu menyakitkan\", bukan \"kamu perundung\".';

  @override
  String get coachCyberbullyingOutboundTip4 =>
      'Bantu anak memperbaikinya: meminta maaf, menghapus pesan, atau keluar sementara dari grup.';

  @override
  String get coachCyberbullyingOutboundTip5 =>
      'Jika terus berulang atau melibatkan teman sekelas, bicaralah dengan pihak sekolah.';

  @override
  String get coachCyberbullyingUnknownTitle =>
      'Pesan menyakitkan di obrolan anak Anda';

  @override
  String get coachCyberbullyingUnknownBody =>
      'OSRA tidak dapat memastikan siapa yang menulis pesan ini, jadi jangan berasumsi. Buka obrolan bersama anak Anda dan tanyakan apa yang terjadi. Jika anak Anda yang menerimanya, dengarkan dahulu dan ingatkan bahwa itu bukan salahnya; simpan tangkapan layar, lalu blokir dan laporkan bersama. Jika anak Anda yang menulisnya, tanyakan apa yang memicunya, sampaikan dengan jelas bahwa kata-kata yang menyakitkan tidak dapat diterima, dan bantu ia memperbaikinya. Apa pun kondisinya, tetap tenang: menyita ponsel sebagai langkah pertama menutup komunikasi.';

  @override
  String get coachCyberbullyingUnknownTip1 =>
      'Lihat obrolan bersama-sama sebelum memutuskan apa pun.';

  @override
  String get coachCyberbullyingUnknownTip2 =>
      'Ajukan pertanyaan terbuka: \"Apa yang sebenarnya terjadi di sini?\"';

  @override
  String get coachCyberbullyingUnknownTip3 =>
      'Jika ia menerimanya: dengarkan, simpan tangkapan layar, lalu blokir dan laporkan.';

  @override
  String get coachCyberbullyingUnknownTip4 =>
      'Jika ia mengirimnya: sebut perilakunya, bukan melabeli anak, dan bantu ia memperbaikinya.';

  @override
  String get coachCyberbullyingUnknownTip5 =>
      'Libatkan sekolah jika teman sekelas ikut terlibat.';

  @override
  String get coachSexualContentTitle => 'Membicarakan konten seksual';

  @override
  String get coachSexualContentBody =>
      'Jawab dengan jujur sesuai usia — anak yang mendapat jawaban di rumah lebih jarang bertanya ke internet. Bingkai topik ini sebagai keselamatan, bukan rasa malu: tubuh mereka, privasi mereka, dan tidak pernah membagikan foto diri. Jika anak menerima sesuatu yang tidak diinginkan, tetap tenang dan fokus pada siapa pengirimnya serta cara memblokirnya, bukan menghukum anak karena melihatnya.';

  @override
  String get coachSexualContentTip1 =>
      'Gunakan kata-kata yang tepat dan tenang — rasa malu membuat anak bungkam.';

  @override
  String get coachSexualContentTip2 =>
      'Jelaskan bahwa foto pribadi tidak boleh pernah dikirim atau diminta.';

  @override
  String get coachSexualContentTip3 =>
      'Sepakati aturan tanpa marah saat anak melaporkan pesan yang aneh.';

  @override
  String get coachSexualContentTip4 =>
      'Periksa pengaturan privasi dan blokir kontak tidak dikenal bersama-sama.';

  @override
  String get coachViolenceTitle =>
      'Jika anak Anda melihat atau membagikan konten kekerasan';

  @override
  String get coachViolenceBody =>
      'Tetap ingin tahu, bukan marah. Tanyakan apa yang dilihat dan bagaimana perasaannya; menonton konten kekerasan secara berulang atau antusias adalah sinyal yang perlu dipahami, bukan sekadar diblokir. Jelaskan perbedaan antara fiksi dan bahaya nyata, tetapkan aturan yang jelas, dan hubungi sekolah jika melibatkan teman atau perkelahian.';

  @override
  String get coachViolenceTip1 => 'Tanyakan apa yang dilihat sebelum bereaksi.';

  @override
  String get coachViolenceTip2 =>
      'Sebutkan perasaannya — takut, tegang, penasaran.';

  @override
  String get coachViolenceTip3 =>
      'Tetapkan aturan yang jelas tentang membagikan materi kekerasan.';

  @override
  String get coachViolenceTip4 =>
      'Libatkan sekolah jika anak lain ikut terlibat.';

  @override
  String get coachHateSpeechTitle =>
      'Saat anak Anda menjumpai ujaran kebencian';

  @override
  String get coachHateSpeechBody =>
      'Jadikan umpatan dan meme kebencian sebagai momen belajar, siapa pun sasarannya. Tanyakan apa arti kata-kata itu menurut mereka dan siapa yang tersakiti, lalu jelaskan nilai keluarga Anda secara sederhana. Anak sering mengulang hal yang memicu tawa online — puji mereka saat berani mempertanyakannya, dan tinjau kembali komunitas yang mereka ikuti.';

  @override
  String get coachHateSpeechTip1 =>
      'Tanyakan dahulu apa arti kata-kata itu menurut mereka.';

  @override
  String get coachHateSpeechTip2 =>
      'Jelaskan dampaknya: orang sungguhan bisa terluka oleh \"candaan\".';

  @override
  String get coachHateSpeechTip3 =>
      'Sampaikan nilai keluarga Anda secara lugas dan konsisten.';

  @override
  String get coachHateSpeechTip4 =>
      'Tinjau grup dan saluran yang mereka ikuti.';

  @override
  String get coachSocialConcernTitle =>
      'Pesan yang mengkhawatirkan — cara menyikapinya';

  @override
  String get coachSocialConcernBody =>
      'Mulailah dengan rasa ingin tahu, bukan tuduhan. Pilih momen yang tenang, sampaikan apa yang Anda perhatikan tanpa mengutipnya kata demi kata, lalu ajukan pertanyaan terbuka: \"Dari mana kamu kenal orang ini?\" Obrolan singkat yang rutin jauh lebih efektif daripada satu konfrontasi besar.';

  @override
  String get coachSocialConcernTip1 =>
      'Pilih saat yang tenang, bukan saat emosi memuncak.';

  @override
  String get coachSocialConcernTip2 =>
      'Ceritakan apa yang Anda perhatikan, bukan menghakimi teman-temannya.';

  @override
  String get coachSocialConcernTip3 =>
      'Ajukan pertanyaan terbuka dan biarkan anak menyelesaikan ceritanya.';

  @override
  String get coachSocialConcernTip4 =>
      'Tetap berkomunikasi secara rutin — obrolan kecil lebih ampuh daripada ceramah panjang.';

  @override
  String get coachScreenTimeTitle => 'Menyepakati batas durasi layar bersama';

  @override
  String get coachScreenTimeBody =>
      'Bingkai batas waktu sebagai kerja sama, bukan hukuman: batas ini melindungi tidur, pekerjaan rumah, dan waktu bersama keluarga — bukan penilaian buruk terhadap aplikasi kesukaan anak. Sepakati aturannya bersama, catat, dan beri contoh sendiri. Saat batas tercapai, tawarkan pilihan (\"PR dulu, baru main game?\") alih-alih mematikan mendadak, dan gunakan menit tambahan sebagai dorongan, bukan alat tawar-menawar.';

  @override
  String get coachScreenTimeTip1 =>
      'Tetapkan batas bersama anak Anda, bukan sekadar untuk mereka.';

  @override
  String get coachScreenTimeTip2 =>
      'Jelaskan alasannya: tidur, sekolah, suasana hati, waktu keluarga.';

  @override
  String get coachScreenTimeTip3 =>
      'Beri peringatan sebelum waktu habis — pemutusan mendadak memicu konflik.';

  @override
  String get coachScreenTimeTip4 =>
      'Berikan contoh kebiasaan sehat melalui penggunaan layar Anda sendiri.';

  @override
  String get coachScreenTimeTip5 =>
      'Tinjau kembali batas waktu bersama setiap beberapa minggu.';

  @override
  String get coachGamingChatTitle => 'Tetap aman di obrolan game';

  @override
  String get coachGamingChatBody =>
      'Bermain game itu bersifat sosial — rekan satu tim cepat menjadi \"teman\", dan tidak semuanya anak-anak. Bicarakan aturan yang sama seperti di internet pada umumnya: tidak membagikan data pribadi, tidak pindah ke obrolan pribadi bersama orang asing, dan waspada terhadap siapa pun yang menawarkan hadiah atau cheat. Sesekali bermainlah bersama; menjadi rekan bermain menjaga komunikasi tetap terbuka.';

  @override
  String get coachGamingChatTip1 =>
      'Tanyakan dengan siapa mereka bermain dan bagaimana mereka berkenalan.';

  @override
  String get coachGamingChatTip2 =>
      'Sepakati: tidak ada nama asli, alamat, sekolah, atau foto di obrolan.';

  @override
  String get coachGamingChatTip3 =>
      'Anggap tawaran hadiah dan tautan cheat sebagai tanda bahaya.';

  @override
  String get coachGamingChatTip4 => 'Ikut bermain bersama mereka sesekali.';

  @override
  String get coachDefaultTitle => 'Percakapan pertama yang tenang';

  @override
  String get coachDefaultBody =>
      'Apa pun isi peringatannya, percakapan pertama menentukan suasananya. Tetap tenang, jujur bahwa Anda sedang menjaga mereka, dan ajukan pertanyaan terbuka tentang perasaan mereka serta apa yang terjadi. Tujuannya adalah anak yang mau bercerita kepada Anda — bukan anak yang makin pandai menyembunyikan sesuatu.';

  @override
  String get coachDefaultTip1 =>
      'Tarik napas sebelum memulai — ketenangan itu menular.';

  @override
  String get coachDefaultTip2 =>
      'Sampaikan alasan Anda peduli, bukan hanya aturannya.';

  @override
  String get coachDefaultTip3 =>
      'Ajukan pertanyaan terbuka: apa yang terjadi, bagaimana perasaanmu.';

  @override
  String get coachDefaultTip4 =>
      'Akhiri dengan rencana yang kalian sepakati bersama.';

  @override
  String languageAlwaysOn(String name) {
    return '$name selalu aktif.';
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
  String get notificationChannelAlertsName => 'Peringatan OSRA';

  @override
  String get notificationChannelAlertsDesc =>
      'Peringatan kunci layar, durasi layar, dan keamanan dari keluarga Anda';

  @override
  String get notificationChannelQuietName => 'Peringatan senyap OSRA';

  @override
  String get notificationChannelQuietDesc =>
      'Peringatan yang Anda pilih untuk diterima secara senyap';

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
  String get tzCityMuscat => 'Muskat';

  @override
  String get tzCityAmman => 'Amman';

  @override
  String get tzCityCairo => 'Kairo';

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
      other: 'Konten mengkhawatirkan di $app',
      one: 'Konten mengkhawatirkan di $app',
    );
    return '$_temp0';
  }

  @override
  String socialAlertMoreContentPush(int count, String child, String app) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Konten mengkhawatirkan lainnya untuk $child di $app ($count)',
      one: 'Konten mengkhawatirkan lainnya untuk $child di $app',
    );
    return '$_temp0';
  }

  @override
  String socialAlertLatestContentAt(String time) {
    return 'Terbaru $time';
  }

  @override
  String get socialContextFlaggedContentLabel => 'Konten ditandai';

  @override
  String get alertCategoryHelplineVisit => 'Layanan bantuan dan krisis';

  @override
  String get alertTitleHelplineVisit =>
      'Koneksi ke layanan bantuan atau krisis';

  @override
  String alertBodyHelplineVisit(String service) {
    return 'Perangkat ini mencoba terhubung ke $service. Ini bisa terjadi di latar belakang, meskipun tidak ada yang membuka halamannya. Layanan ini selalu dapat diakses.';
  }

  @override
  String get alertBodyHelplineVisitNoName =>
      'Perangkat ini mencoba terhubung ke layanan bantuan atau krisis. Ini bisa terjadi di latar belakang, meskipun tidak ada yang membuka halamannya. Layanan ini selalu dapat diakses.';

  @override
  String get usageArchiveTailLabel => 'Sebelum pembaruan zona waktu';

  @override
  String get setupMonitoringInAppSearchOnNote =>
      'Aktif untuk profil ini. Anda dapat mengubahnya kapan saja di Pemantauan sosial.';

  @override
  String get setupMonitoringInAppSearchOffNote =>
      'Nonaktif untuk profil ini. Anda dapat mengubahnya kapan saja di Pemantauan sosial.';

  @override
  String get setupMonitoringInAppSearchLoading =>
      'Memeriksa pengaturan saat ini…';

  @override
  String get setupMonitoringInAppSearchLoadFailed =>
      'Tidak dapat memuat pengaturan pencarian saat ini.';

  @override
  String get planTitle => 'Paket keluarga';

  @override
  String get planIntro =>
      'Satu paket mencakup semua anak dan perangkat di keluarga Anda.';

  @override
  String get planActive => 'Paket keluarga Anda aktif.';

  @override
  String planRenewsOn(String date) {
    return 'Diperpanjang pada $date';
  }

  @override
  String planEndsOn(String date) {
    return 'Berakhir pada $date';
  }

  @override
  String get planAppStoreName => 'App Store';

  @override
  String planGrace(String store) {
    return 'Pembayaran terakhir Anda gagal. Segera perbarui metode pembayaran di $store, atau OSRA akan dijeda dan berhenti melindungi perangkat anak Anda.';
  }

  @override
  String get planGraceCoParent =>
      'Pembayaran terakhir untuk paket keluarga Anda gagal. Minta pemilik keluarga segera memperbarui metode pembayaran, atau OSRA akan dijeda dan berhenti melindungi perangkat anak Anda.';

  @override
  String planOnHold(String store) {
    return 'OSRA dijeda karena pembayaran Anda gagal. Perangkat anak Anda tidak terlindungi. Perbarui metode pembayaran di $store untuk memulai lagi. Perangkat tetap tersambung dengan akun keluarga.';
  }

  @override
  String get planOnHoldCoParent =>
      'OSRA dijeda karena pembayaran gagal. Perangkat anak Anda tidak terlindungi. Minta pemilik keluarga memperbarui metode pembayaran. Perangkat tetap tersambung dengan akun keluarga.';

  @override
  String planPaused(String store) {
    return 'OSRA dijeda karena langganan dijeda di $store. Perangkat anak Anda tidak terlindungi. Lanjutkan langganan di sana untuk memulai lagi.';
  }

  @override
  String get planPausedCoParent =>
      'OSRA dijeda karena langganan dijeda. Perangkat anak Anda tidak terlindungi. Minta pemilik keluarga melanjutkannya.';

  @override
  String planPending(String store) {
    return 'Pembayaran Anda masih diproses oleh $store. Paket dimulai setelah pembayaran berhasil.';
  }

  @override
  String planEnding(String date) {
    return 'Paket keluarga Anda berakhir pada $date. Setelah itu, OSRA berhenti melindungi perangkat anak Anda.';
  }

  @override
  String get planEnded =>
      'Paket keluarga Anda telah berakhir. Perangkat anak Anda tidak terlindungi.';

  @override
  String get planNone => 'Keluarga Anda belum memiliki paket.';

  @override
  String get planUnknown =>
      'Versi aplikasi ini tidak dapat menampilkan paket Anda. Perbarui aplikasi OSRA.';

  @override
  String get planMonthly => 'Bulanan';

  @override
  String get planYearly => 'Tahunan';

  @override
  String planPricePerMonth(String price) {
    return '$price per bulan';
  }

  @override
  String planPricePerYear(String price) {
    return '$price per tahun';
  }

  @override
  String get planSubscribe => 'Berlangganan';

  @override
  String get planResubscribe => 'Berlangganan lagi';

  @override
  String planAutoRenewNote(String store) {
    return 'Langganan diperpanjang otomatis sampai Anda membatalkannya. Anda dapat membatalkan kapan saja di $store.';
  }

  @override
  String get planTermsLink => 'Ketentuan penggunaan';

  @override
  String get planPrivacyLink => 'Kebijakan privasi';

  @override
  String get planRestore => 'Pulihkan pembelian';

  @override
  String get planRestoreNone =>
      'Tidak ada pembelian yang ditemukan untuk akun toko ini.';

  @override
  String planManage(String store) {
    return 'Kelola di $store';
  }

  @override
  String get planUpdatePayment => 'Perbarui pembayaran';

  @override
  String planOtherStore(String store) {
    return 'Paket ini dibeli di $store dan dikelola di sana.';
  }

  @override
  String get planOwnerOnly =>
      'Hanya pemilik keluarga yang dapat berlangganan atau mengubah paket.';

  @override
  String get planConfirmEmail =>
      'Konfirmasi alamat email Anda dahulu, lalu berlangganan. Anda belum dikenai biaya.';

  @override
  String planStoreUnavailable(String store) {
    return '$store tidak dapat dihubungi saat ini. Coba lagi nanti.';
  }

  @override
  String planPurchaseFailed(String store) {
    return 'Tidak berhasil. Jika ada pembayaran di $store, ketuk Pulihkan pembelian.';
  }

  @override
  String get planConfirming =>
      'Pembayaran Anda berhasil dan kami masih mengonfirmasinya. Jangan membayar lagi.';

  @override
  String get planCheckAgain => 'Periksa lagi';

  @override
  String get planOtherFamily => 'Pembelian ini milik akun keluarga lain.';

  @override
  String get planLoadFailed => 'Paket Anda tidak dapat dimuat.';

  @override
  String get commandResetPin => 'Atur ulang PIN';

  @override
  String get statusUnconfirmed => 'Tidak dikonfirmasi oleh perangkat';

  @override
  String resetPinTitle(String device) {
    return 'Atur ulang PIN di $device';
  }

  @override
  String get resetPinIntro =>
      'Pilih PIN orang tua baru untuk ponsel anak Anda. Anak Anda akan diberi tahu bahwa PIN telah diatur ulang, tetapi tidak akan melihatnya.';

  @override
  String get resetPinNew => 'PIN baru';

  @override
  String get showPin => 'Tampilkan PIN';

  @override
  String get hidePin => 'Sembunyikan PIN';

  @override
  String get resetPinRepeat => 'Ulangi PIN baru';

  @override
  String get resetPinRule => 'Gunakan 4 sampai 8 angka.';

  @override
  String get resetPinWeak => 'PIN ini terlalu mudah ditebak. Pilih yang lain.';

  @override
  String get resetPinMismatch => 'Kedua PIN tidak cocok.';

  @override
  String resetPinOpenIphone(String button) {
    return 'Buka OSRA Kids di iPhone anak Anda, lalu ketuk \"$button\" di sini.';
  }

  @override
  String get resetPinProof => 'Konfirmasi bahwa ini Anda';

  @override
  String get resetPinWrongProof =>
      'Kata sandi atau kode salah. PIN tidak diubah.';

  @override
  String get resetPinWaiting => 'Terkirim. Menunggu ponsel anak Anda';

  @override
  String get resetPinWaitingDetail =>
      'Ponsel harus menyala dan terhubung ke internet. Permintaan berakhir setelah 15 menit.';

  @override
  String get resetPinChanged => 'PIN telah diubah';

  @override
  String resetPinStillOpen(String name) {
    return 'Ponsel $name dibuka dengan PIN lama dan mungkin masih terbuka. Anda dapat menguncinya sekarang.';
  }

  @override
  String get resetPinLockNow => 'Kunci sekarang';

  @override
  String get resetPinNotDelivered => 'Tidak terkirim';

  @override
  String get resetPinNotDeliveredDetail =>
      'Ponsel anak Anda tidak menerima PIN baru tepat waktu. PIN lama masih berlaku.';

  @override
  String get resetPinUnconfirmed => 'Tidak dapat memastikan apakah PIN berubah';

  @override
  String get resetPinUnconfirmedDetail =>
      'Ponsel anak Anda menerima permintaan tetapi tidak menjawab. Coba PIN baru di ponsel itu terlebih dahulu. Jika tidak berhasil, gunakan PIN lama.';

  @override
  String get resetPinReplaced =>
      'Digantikan oleh pengaturan ulang yang lebih baru';

  @override
  String get resetPinUnknown => 'Tidak dapat memeriksa hasilnya';

  @override
  String get resetPinCheckAgain => 'Periksa lagi';

  @override
  String get resetPinNotSupported => 'Belum didukung di perangkat ini';

  @override
  String get resetPinCannotCheck =>
      'Tidak dapat memeriksa ponsel anak Anda. Buka OSRA Kids di ponsel itu dan coba lagi.';

  @override
  String get resetPinNotPaired =>
      'Ponsel anak Anda tidak lagi terhubung. Pasangkan lagi terlebih dahulu.';

  @override
  String waitAfterReset(String time) {
    return 'Verifikasi dua langkah akun Anda telah diatur ulang. Untuk melindungi keluarga Anda, ini dapat dilakukan setelah $time.';
  }

  @override
  String familyDeletionTitle(String time) {
    return 'Keluarga Anda akan dihapus pada $time';
  }

  @override
  String get familyDeletionMine =>
      'Seseorang yang mengetahui kata sandi Anda memintanya di web. Jika Anda tidak menginginkannya, batalkan di sini.';

  @override
  String get familyDeletionByOwner =>
      'Pemilik keluarga memintanya di web. Jika ini mengejutkan Anda, bicarakan dengan pemilik keluarga atau batalkan di sini.';

  @override
  String familyDeletionOwnerOnly(String email) {
    return 'Pemilik keluarga kembali memintanya di web. Kali ini hanya pemilik keluarga yang dapat membatalkannya. Jika menurut Anda bukan pemilik keluarga yang memintanya, tulis ke $email.';
  }

  @override
  String get familyDeletionCancel => 'Batalkan penghapusan';

  @override
  String get familyDeletionCancelled => 'Penghapusan dibatalkan';

  @override
  String get familyDeletionCancelledMine =>
      'Tidak ada yang dihapus. Jika Anda tidak memintanya, seseorang mengetahui kata sandi Anda. Pilih kata sandi baru sekarang.';

  @override
  String get familyDeletionNothingDeleted => 'Tidak ada yang dihapus.';

  @override
  String get familyDeletionTooLate => 'Ini tidak dapat dibatalkan lagi';

  @override
  String get familyDeletionTooLateBody =>
      'Penghapusan telah dimulai atau sudah selesai.';

  @override
  String get familyDeletionEnded => 'Penghapusan dihentikan';

  @override
  String get familyDeletionEndedBody =>
      'Tidak ada yang dihapus. Jika Anda masih ingin menghapus keluarga, minta tautan baru.';

  @override
  String get familyDeletionEndedChanged =>
      'Kata sandi atau cara masuk Anda berubah, jadi kami menghentikannya. Tidak ada yang dihapus. Jika Anda masih ingin menghapus keluarga, minta tautan baru.';

  @override
  String get familyDeletionEndedUsed =>
      'Seseorang menggunakan akun Anda di aplikasi OSRA, jadi kami menghentikan penghapusan. Tidak ada yang dihapus. Jika Anda masih ingin menghapus keluarga, minta tautan baru.';

  @override
  String get familyDeletionEndedFamily =>
      'Ada yang berubah dalam keluarga, jadi kami menghentikannya. Tidak ada yang dihapus. Jika Anda masih ingin menghapus keluarga, minta tautan baru.';

  @override
  String resetPinRecentChange(String time) {
    return 'Kata sandi atau kode masuk Anda baru saja berubah. Untuk melindungi keluarga Anda, PIN dapat diatur ulang setelah $time.';
  }

  @override
  String resetPinLimit(String time) {
    return 'Terlalu banyak pengaturan ulang PIN di perangkat ini. Coba lagi setelah $time.';
  }

  @override
  String get commandRefusedPinNotChanged =>
      'PIN di ponsel anak Anda tidak berubah. PIN saat ini masih berlaku.';

  @override
  String get commandRefusedPinExpired =>
      'PIN tidak berubah. Periksa tanggal dan waktu di ponsel anak Anda, lalu coba lagi.';

  @override
  String get alertTitleDevicePinReset => 'Pengaturan ulang PIN dikirim';

  @override
  String get alertTitleDevicePinResetRefused => 'Pengaturan ulang PIN ditolak';

  @override
  String alertBodyDevicePinReset(String who, String device) {
    return '$who mengirim PIN baru ke $device. PIN lama tidak berlaku lagi setelah ponsel menerimanya.';
  }

  @override
  String alertBodyDevicePinResetRefused(String who, String device) {
    return '$who mencoba mengatur ulang PIN di $device. OSRA menolak karena kata sandi atau kode masuk akun tersebut berubah dalam 24 jam terakhir.';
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
    return '$start sampai $end';
  }

  @override
  String rulesNameAndTime(String name, String time) {
    return '$name, $time';
  }

  @override
  String get rulesNoSchoolDays => 'Belum ada hari sekolah dipilih';

  @override
  String rulesCategoriesBlocked(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count kategori diblokir',
      zero: 'Tidak ada kategori diblokir',
    );
    return '$_temp0';
  }

  @override
  String get rulesSafeSearchOn => 'SafeSearch aktif';

  @override
  String get rulesSafeSearchOff => 'SafeSearch nonaktif';

  @override
  String rulesAppsBlocked(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count aplikasi diblokir',
    );
    return '$_temp0';
  }

  @override
  String rulesAppsLimited(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count aplikasi dengan batas waktu',
    );
    return '$_temp0';
  }

  @override
  String rulesAppsAlwaysAllowed(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count aplikasi selalu diizinkan',
    );
    return '$_temp0';
  }

  @override
  String get rulesAppsNone => 'Tidak ada aplikasi yang diblokir atau dibatasi';

  @override
  String get rulesRoutinesNone => 'Belum ada rutinitas';

  @override
  String rulesRoutinesMore(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count lainnya',
    );
    return '$_temp0';
  }

  @override
  String get alertsNeedsYou => 'Perlu perhatian Anda';

  @override
  String get alertsNothingNeedsYou =>
      'Saat ini tidak ada yang perlu perhatian Anda';

  @override
  String alertsCountAtLeast(String count) {
    return '$count+';
  }

  @override
  String alertsDayAndTime(String day, String time) {
    return '$day, $time';
  }

  @override
  String get alertReviewPending => 'Menandai sudah ditinjau…';

  @override
  String get alertReviewNewMessage =>
      'Pesan lain ditandai. Tinjau pesan itu untuk menutup peringatan ini.';

  @override
  String get alertReviewSeeMessage => 'Lihat pesan';

  @override
  String get alertReviewUpdated =>
      'Peringatan ini diperbarui. Periksa lagi sebelum menandainya sebagai sudah ditinjau.';

  @override
  String get alertReviewNotAllowed =>
      'Jawaban Anda telah disimpan. Minta pemilik keluarga mengizinkan Anda menandai peringatan sebagai sudah ditinjau.';

  @override
  String get alertReviewOffline =>
      'Tidak dapat menandai sebagai sudah ditinjau. Periksa koneksi Anda dan coba lagi.';

  @override
  String get alertReviewRateLimited =>
      'Terlalu banyak permintaan saat ini. Tunggu sebentar dan coba lagi.';

  @override
  String get alertReviewFailed =>
      'Tidak dapat menandai sebagai sudah ditinjau. Coba lagi.';

  @override
  String get alertReviewFailedAnswerSaved =>
      'Jawaban Anda telah disimpan. Tidak dapat menandai peringatan ini sebagai sudah ditinjau. Coba lagi.';

  @override
  String get noConnectionStaysSignedIn =>
      'Ponsel ini tetap masuk. OSRA terus mencoba terhubung.';

  @override
  String get signOutFailed =>
      'Tidak dapat keluar. Periksa koneksi Anda dan coba lagi.';

  @override
  String get insightsTimeByAppTitle => 'Waktu menurut aplikasi dan kategori';

  @override
  String insightsLatest(String item) {
    return 'Terbaru: $item';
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
      'Hari demi hari, beserta situs yang dikunjungi';

  @override
  String removeNamedItem(String name) {
    return 'Hapus $name';
  }

  @override
  String insightsLastDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count hari terakhir',
      one: 'Sehari terakhir',
    );
    return '$_temp0';
  }

  @override
  String get quotedMaskDate => '[tanggal]';

  @override
  String get quotedMaskNumber => '[nomor]';

  @override
  String get quotedMaskPhone => '[nomor telepon]';

  @override
  String get quotedMaskEmail => '[alamat email]';

  @override
  String pinOpenUntil(String time) {
    return 'Terbuka sampai $time';
  }

  @override
  String get pinOpenUntilParentLocks =>
      'Terbuka sampai orang tua menguncinya lagi';

  @override
  String get pinOpenedWithPin => 'Dibuka dengan PIN orang tua';

  @override
  String pinLockedAgainAt(String time) {
    return 'Terkunci lagi pukul $time';
  }

  @override
  String pinLockNotConfirmed(String time) {
    return 'Seharusnya sudah terkunci lagi sejak $time. Belum dikonfirmasi.';
  }

  @override
  String get alertTitleComputerZone => 'Zona waktu di komputer ini diubah';

  @override
  String alertBodyComputerZone(String newZone, String oldZone) {
    return 'Komputer ini sekarang menunjukkan $newZone. Waktu tidur dan batas waktu masih mengikuti $oldZone. Jika Anda pindah atau sedang bepergian, beralihlah ke zona waktu baru. Jika tidak, tetap gunakan yang lama.';
  }

  @override
  String alertTitleUpdateNotConfirmed(String computer) {
    return 'Pembaruan belum dikonfirmasi di $computer';
  }

  @override
  String get alertTitleUpdateNotConfirmedGeneric =>
      'Pembaruan belum dikonfirmasi';

  @override
  String alertBodyUpdateNotConfirmed(String computer) {
    return 'OSRA Kids sedang diperbarui di $computer dan belum melapor kembali. Sampai saat itu, Kunci, filter web, dan SOS mungkin tidak berfungsi di sana. Jika pesan ini tetap muncul, mulai ulang komputer.';
  }

  @override
  String computerZoneUse(String zone) {
    return 'Gunakan $zone';
  }

  @override
  String computerZoneKeep(String zone) {
    return 'Tetap gunakan $zone';
  }

  @override
  String computerZoneKept(String newZone, String oldZone) {
    return 'Jam komputer ini menunjukkan $newZone. Waktu tidur dan batas waktu mengikuti $oldZone.';
  }

  @override
  String get alertTitlePinPaused => 'PIN orang tua dijeda di komputer ini';

  @override
  String get alertBodyPinPaused =>
      'OSRA Kids tidak dapat membaca jumlah percobaan PIN-nya. Demi keamanan, PIN orang tua akan berfungsi kembali dalam 1 jam. Anda dapat membuka kunci komputer dari ponsel Anda kapan saja.';

  @override
  String get authenticatorNeeded =>
      'Untuk langkah ini, Anda memerlukan aplikasi autentikator. Atur sekali saja, lalu kembali ke sini.';

  @override
  String get resetPinAfterAuthenticator =>
      'Anda dapat mengatur ulang PIN 24 jam setelah autentikator diatur.';

  @override
  String get alertTitleAfterRestore => 'Harap periksa pengaturan keluarga Anda';

  @override
  String alertBodyAfterRestoreCheckSettings(String from, String to) {
    return 'Kami harus memulihkan OSRA dari cadangan. Perubahan yang dibuat antara $from dan $to mungkin belum tersimpan. Mohon periksa hal-hal berikut:';
  }

  @override
  String get alertAfterRestoreRules =>
      'Aturan, batas waktu, dan situs diblokir: apakah semuanya sudah sesuai dengan yang Anda atur?';

  @override
  String get alertAfterRestoreNotifications =>
      'Notifikasi dan pemeriksaan pesan: apakah orang dan peringatan yang tepat sudah aktif?';

  @override
  String get alertAfterRestoreBirthDates =>
      'Tanggal lahir: apakah sudah benar untuk setiap anak?';

  @override
  String get alertAfterRestoreDevices =>
      'Perangkat: jika Anda menghubungkan perangkat dalam rentang waktu tersebut, hubungkan kembali. Buka halaman anak Anda lalu ketuk Pasangkan perangkat.';

  @override
  String alertAfterRestoreTime(String time, String zone) {
    return '$time ($zone)';
  }

  @override
  String get alertAfterRestoreButton => 'Periksa pengaturan';

  @override
  String deleteAccountStillBilled(String store) {
    return 'Menghapus akun tidak membatalkan langganan Anda. Batalkan dulu di $store, atau Anda akan terus ditagih.';
  }

  @override
  String trialSignupTitle(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: '$days hari gratis',
    );
    return '$_temp0';
  }

  @override
  String get trialSignupStart =>
      'Hari gratis dimulai saat Anda mengonfirmasi alamat email. Anda tidak memerlukan metode pembayaran, dan tidak ada biaya yang ditagih otomatis. Anda dapat berlangganan kapan saja.';

  @override
  String trialSignupPrice(String month, String year) {
    return 'Setelah hari gratis, biaya langganan $month per bulan atau $year per tahun.';
  }

  @override
  String trialSignupPriceLater(String store) {
    return '$store menampilkan harga sebelum Anda berlangganan.';
  }

  @override
  String get trialSignupEnd =>
      'Jika Anda tidak berlangganan, OSRA dijeda setelah hari gratis dan berhenti melindungi perangkat anak Anda.';

  @override
  String get trialActive => 'Uji coba gratis Anda sedang berjalan.';

  @override
  String trialDaysLeft(int days, String date) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'Tersisa $days hari. Uji coba gratis berakhir pada $date.',
    );
    return '$_temp0';
  }

  @override
  String get trialNoCharge =>
      'Tidak ada biaya yang ditagih otomatis. Tanpa langganan, OSRA dijeda setelah uji coba gratis dan berhenti melindungi perangkat anak Anda.';

  @override
  String trialLostDays(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other:
          'Jika berlangganan sekarang, Anda membayar hari ini dan kehilangan $days hari gratis yang tersisa.',
    );
    return '$_temp0';
  }

  @override
  String trialEnding(String date) {
    return 'Uji coba gratis Anda berakhir pada $date. Tanpa langganan, OSRA kemudian berhenti melindungi perangkat anak Anda.';
  }

  @override
  String get trialEnded =>
      'Uji coba gratis Anda telah berakhir. OSRA memerlukan langganan untuk melindungi perangkat anak Anda.';

  @override
  String get pairNeedsPlan =>
      'Untuk menghubungkan perangkat pertama, keluarga Anda memerlukan langganan.';

  @override
  String planFinalPrice(String store) {
    return 'Sebelum Anda membayar, $store menampilkan harga akhir termasuk pajak, jika ada.';
  }
}
