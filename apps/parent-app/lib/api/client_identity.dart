import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

typedef ParentPackageInfoLoader = Future<PackageInfo> Function();

Future<String> parentClientHeader({
  ParentPackageInfoLoader? loader,
  bool? web,
  TargetPlatform? platform,
}) async {
  final read = loader ?? PackageInfo.fromPlatform;
  final info = await read();
  final isWeb = web ?? kIsWeb;
  final flavour = isWeb
      ? 'web'
      : switch (platform ?? defaultTargetPlatform) {
          TargetPlatform.android => 'android',
          TargetPlatform.iOS => 'ios',
          TargetPlatform.macOS => 'macos',
          TargetPlatform.windows => 'windows',
          TargetPlatform.linux => 'linux',
          TargetPlatform.fuchsia => 'fuchsia',
        };
  return 'parent-app/${info.version}+${info.buildNumber} ($flavour)';
}

Dio createParentDio(
  String base, {
  ParentPackageInfoLoader? loader,
}) {
  final dio = Dio(BaseOptions(baseUrl: base));
  Future<String>? cachedIdentity;
  dio.interceptors.add(InterceptorsWrapper(
    onRequest: (options, handler) async {
      try {
        cachedIdentity ??= parentClientHeader(loader: loader);
        options.headers['X-OSRA-Client'] = await cachedIdentity;
      } catch (_) {
        // A native lookup failure keeps legacy behavior; the next request retries.
        cachedIdentity = null;
      }
      handler.next(options);
    },
  ));
  return dio;
}
