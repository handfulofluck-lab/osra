import '../../api/models.dart';

/// Platform predicates for a child's paired devices, reading `Device.platform`
/// straight from the API (`GET /v1/devices`).
///
/// Issue #1046: Apple keeps per-app lists and per-app minutes on the child's
/// iPhone. A child is treated as an iPhone-only child when they have at least
/// one paired device and every paired device has `platform == 'ios'`.
///
/// If a child has no paired devices yet (`devices.isEmpty`), this returns
/// `false` so we never guess from null or an empty device list. If a child has
/// both an iPhone and an Android device, [isIphoneOnlyChild] is `false` so the
/// Android device's screen time and app list keep showing as today.
bool hasIphoneDevice(Iterable<Device> devices) =>
    devices.any((d) => d.platform == 'ios');

/// Whether any paired device for this child is an Android device.
bool hasAndroidDevice(Iterable<Device> devices) =>
    devices.any((d) => d.platform == 'android');

/// Whether this child has at least one paired device and all paired devices
/// report `platform == 'ios'`.
bool isIphoneOnlyChild(Iterable<Device> devices) =>
    devices.isNotEmpty && devices.every((d) => d.platform == 'ios');

/// #442: whether none of this child's devices that report minutes sends them: every one says that its app
/// information is off. An iPhone reports no minutes, so it doesn't count. A zero is then not a measurement.
bool noDeviceSendsMinutes(Iterable<Device> devices) {
  final reporting = devices.where((d) => d.platform.toLowerCase() != 'ios');
  return reporting.isNotEmpty && reporting.every((d) => d.appInfoOff);
}

/// #628: whether a zero for this child may only mean that nobody counted: a Mac says that its screen time doesn't
/// fully work, and no other device counts for sure. A Windows PC never says whether its count works, so it can't
/// prove a zero. Minutes that did arrive are true all the same.
bool zeroMinutesUnproven(Iterable<Device> devices) {
  bool isUnsureMac(Device d) =>
      d.platform.toLowerCase() == 'macos' && !d.appInfoOff && d.setup?.feature('screen_time') != 'ready';
  final reporting = devices.where((d) => !const {'ios', 'windows'}.contains(d.platform.toLowerCase()));
  return reporting.any(isUnsureMac) && reporting.every((d) => d.appInfoOff || isUnsureMac(d));
}

/// #442: whether none of this child's devices can report phone calls or texts, because the Android phones all
/// have OSRA Kids from Google Play, which has no permission for either. An Android phone with OSRA Kids Full, or
/// one that never named its edition, may report them. Without a store phone this is `false`: an iPhone has its
/// own words for it.
bool noDeviceReportsCalls(Iterable<Device> devices) {
  final android = devices.where((d) => d.platform == 'android');
  return android.isNotEmpty && android.every((d) => d.hasStoreEdition);
}

/// #1787: whether the parent can answer a daily-limit time request from [device] with extra minutes.
///
/// Android has always taken the grant. An iPhone takes it too (#1720: `DailyScreenTimeMonitor.grant` on the
/// child), unless its own report says Screen Time is off (`unavailable`) or the server's table says the build
/// cannot do it (`not_supported`): granted minutes could never reach a daily limit that is not running. A phone
/// that has not reported yet is not refused here; the request itself came from that phone's daily-limit
/// screen, and the server answers a grant it cannot deliver. Windows and Mac send no time requests, so they
/// keep the plain "Unavailable" line.
bool canGrantTimeOn(Device device) {
  switch (device.platform) {
    case 'android':
      return true;
    case 'ios':
      final state = device.setup?.feature('screen_time');
      return state != 'unavailable' && state != 'not_supported';
    default:
      return false;
  }
}
