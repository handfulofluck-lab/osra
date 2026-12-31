import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:familyshield_parent/api/models.dart' as models;
import 'package:familyshield_parent/api/push_api.dart';
import 'package:familyshield_parent/app.dart';
import 'package:familyshield_parent/features/map/child_location_view.dart';
import 'package:familyshield_parent/features/map/family_map_screen.dart';
import 'package:familyshield_parent/l10n/app_copy.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/push/push_registration.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:familyshield_parent/widgets/fitting_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../fake_api_client.dart';
import '../frame_capture.dart';
import 'screen_gallery_data.dart';
import 'text_fit.dart';

/// One picture to make: a screen in one state, or a sheet or dialog opened on it.
class ScreenCase {
  const ScreenCase(
    this.id, {
    this.route,
    this.extra,
    this.screen,
    this.routes,
    this.prefs = const {},
    this.secure = const {},
    this.auth,
    this.overrides = const [],
    this.open,
  }) : assert((route == null) != (screen == null), 'a case is either a route or a screen');

  /// File name of the picture, e.g. `child-rules` or `child-rules.routine-dialog`.
  final String id;

  /// The address in `appRoutes`.
  final String? route;

  /// What the app hands to that address, e.g. a child's name.
  final Object? extra;

  /// A screen the app pushes without an address of its own.
  final WidgetBuilder? screen;

  /// Server answers that differ from the standard made-up family.
  final Map<String, FakeRoute> Function(GalleryFamily)? routes;
  final Map<String, Object> prefs;
  final Map<String, String> secure;
  final AuthState Function(GalleryFamily)? auth;
  final List<Override> overrides;

  /// Taps that lead to the sheet, dialog or state in the picture.
  final Future<void> Function(ScreenDriver)? open;
}

/// The two review sizes of the UI/UX Bureau: a normal phone at normal text, a small phone at 200 % text.
class ScreenSize {
  const ScreenSize(this.name, this.width, this.height, this.textScale, this.pixelRatio, {this.wholePage = true});
  final String name;
  final double width;
  final double height;
  final double textScale;
  final double pixelRatio;

  /// False for a picture of one phone screen instead of the whole page.
  final bool wholePage;

  static const normal = ScreenSize('390-100', 390, 844, 1, 1.5);
  static const large = ScreenSize('320-200', 320, 640, 2, 1);
  static const all = [normal, large];
}

/// What one case found in one language and size.
class CaseResult {
  final faults = <String, CutText>{};

  /// Reasons the picture itself cannot be trusted: a crash, a server answer nobody wrote, a missing font.
  final broken = <String>{};
  final pictures = <String>[];

  /// The app's screens, sheets and dialogs that really were on screen, by class name.
  final shown = <String>{};
}

class _SignedIn extends AuthNotifier {
  // No push service here, so that "Sign out" doesn't wait for one.
  _SignedIn(FakeApiClient api, AuthState initial)
      : super(api, push: PushRegistration(api: PushApi(api), source: const UnavailablePushTokenSource())) {
    state = initial;
  }
}

class ScreenDriver {
  ScreenDriver(this.tester, this.size);
  final WidgetTester tester;
  final ScreenSize size;

  /// Faults of the page a case has tapped its way through. That page has a picture of its own, so they are
  /// not counted twice.
  final underneath = <String>{};

  void _noteUnderneath() =>
      underneath.addAll(_cutText(tester, tester.renderObject(find.byKey(_frameKey))).map((f) => f.identity));

  BuildContext get context => tester.element(find.byType(Navigator).last);

  /// Opens a sheet or dialog that the app opens from a place the pictures cannot reach.
  Future<void> show(Future<Object?> Function(BuildContext) opener) async {
    _noteUnderneath();
    final inside = find.descendant(of: find.byType(Navigator).last, matching: find.byType(Scaffold)).first;
    unawaited(opener(tester.element(inside)));
    await settle();
  }

  AppLocalizations get l10n => AppLocalizations.of(context);

  Future<void> tap(String key) => tapOn(find.byKey(ValueKey(key)));
  Future<void> tapText(String text) => tapOn(find.text(text));
  Future<void> tapIcon(IconData icon) => tapOn(find.byIcon(icon));

  Future<void> tapOn(Finder finder) async {
    if (finder.evaluate().isEmpty) fail('nothing to tap: ${finder.describeMatch(Plurality.many)}');
    final target = finder.first;
    _noteUnderneath();
    await tester.ensureVisible(target);
    await settle();
    await tester.tap(target, warnIfMissed: false);
    await settle();
  }

  /// Keeps the message at the bottom on screen until the picture is taken; the app hides it after 4 seconds.
  Future<void> holdSnackBar() async {
    final finder = find.byType(SnackBar);
    if (finder.evaluate().isEmpty) fail('no message at the bottom to hold');
    final shown = tester.widget<SnackBar>(finder);
    ScaffoldMessenger.of(tester.element(finder))
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: shown.content, duration: const Duration(minutes: 2)));
    await settle();
  }

  /// The phone's Back gesture.
  Future<void> back() async {
    await tester.binding.handlePopRoute();
    await settle();
  }

  Future<void> type(String key, String text) async {
    final finder = find.byKey(ValueKey(key));
    await tester.ensureVisible(finder);
    await tester.enterText(finder, text);
    FocusManager.instance.primaryFocus?.unfocus();
    await settle();
  }

  /// Not `pumpAndSettle`: a screen with a spinner never settles, and it still needs its picture.
  Future<void> settle() async {
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (i >= 4 && !tester.binding.hasScheduledFrame) return;
    }
  }

  void resize(double height) => tester.view.physicalSize = Size(size.width, height) * tester.view.devicePixelRatio;
}

/// Height given to the page while a case taps its way to a sheet, so every button is built and on screen.
const double _tallPage = 6000;

/// Longest page a picture may show, about 25 small phone screens. Much more than any page needs in any language.
const double _longestPage = 16000;

/// How this app names a class that fills the screen or lies over it.
final screenClass = RegExp(r'(Screen|Sheet|Dialog|Modal|Picker|Form)$');

const _frameKey = ValueKey('screenPicture');

Future<ByteData> _fontFile(String path) async => ByteData.sublistView(File(path).readAsBytesSync());

Future<void> loadGalleryFonts() async {
  await loadFrameFonts(required: const {'Roboto', 'MaterialIcons', 'NotoNaskhArabicUI'});
  // Phones draw Urdu in Nastaliq, whose lines are about twice as tall as Naskh. Checking Urdu in the Naskh
  // face the other frame tests use would miss exactly the clipping an Urdu reader sees.
  final urdu = FontLoader('NotoNastaliqUrdu')
    ..addFont(_fontFile('test/fonts/noto-nastaliq-urdu.ttf'));
  await urdu.load();
  // Roboto has no arrows; a phone takes them from another font.
  final arrows = FontLoader('NotoSansArrows')..addFont(_fontFile('test/fonts/noto-sans-arrows.ttf'));
  await arrows.load();
  // A style without a font family gets the phone's own font. In a test that is a font of solid blocks, whose
  // name this takes over.
  final system = FontLoader('FlutterTest');
  for (final weight in ['regular', 'medium', 'bold']) {
    system.addFont(_fontFile('test/fonts/roboto-$weight.ttf'));
  }
  await system.load();
}

ThemeData galleryTheme(ThemeData base, String language) {
  final fallback = language == 'ur' ? const ['NotoNastaliqUrdu', 'NotoSansArrows'] : const ['NotoNaskhArabicUI', 'NotoSansArrows'];
  TextTheme fonts(TextTheme t) => t.apply(fontFamily: 'Roboto', fontFamilyFallback: fallback);
  return base.copyWith(textTheme: fonts(base.textTheme), primaryTextTheme: fonts(base.primaryTextTheme));
}

/// Shows [screenCase], checks its text and, when [pictureDir] is given, writes its light and dark pictures.
Future<CaseResult> runScreenCase(
  WidgetTester tester,
  ScreenCase screenCase, {
  required String language,
  required ScreenSize size,
  String? pictureDir,
}) async {
  final result = CaseResult();
  final driver = ScreenDriver(tester, size);
  final data = GalleryFamily(DateTime.now());
  PackageInfo.setMockInitialValues(
      appName: 'OSRA', packageName: 'com.example.pictures', version: '1.8.0', buildNumber: '412', buildSignature: '');
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'),
    (_) async => Directory.systemTemp.path,
  );
  FlutterSecureStorage.setMockInitialValues(screenCase.secure);
  SharedPreferences.setMockInitialValues({'onboarding_complete': true, ...screenCase.prefs});
  final api = FakeApiClient({...data.routes(), ...?screenCase.routes?.call(data)});
  final auth = screenCase.auth?.call(data) ??
      AuthState(
        isAuthenticated: true,
        parent: models.Parent.fromJson(data.parent()),
        family: models.Family.fromJson(data.family),
      );

  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = size.textScale;
  tester.platformDispatcher.accessibilityFeaturesTestValue =
      const FakeAccessibilityFeatures(disableAnimations: true);
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearAllTestValues);

  final mode = ValueNotifier(ThemeMode.light);
  final router = GoRouter(
    initialLocation: screenCase.route ?? '/picture',
    initialExtra: screenCase.extra,
    routes: [
      ...appRoutes,
      if (screenCase.screen != null) GoRoute(path: '/picture', builder: (c, _) => screenCase.screen!(c)),
    ],
  );

  // Overflows are found in the render tree; anything else Flutter reports means the screen broke.
  final reportError = FlutterError.onError;
  FlutterError.onError = (details) {
    final text = details.exceptionAsString();
    if (text.contains('overflowed by')) return;
    result.broken.add('error: ${text.split('\n').first}');
  };
  // English, Arabic and Urdu show a phone with a 12-hour clock, the others one with 24 hours.
  // OSRA_SCREENS_CLOCK=12 or 24 shows every language with that clock.
  tester.platformDispatcher.alwaysUse24HourFormatTestValue = switch (Platform.environment['OSRA_SCREENS_CLOCK']) {
    null || '' => !const {'en', 'ar', 'ur'}.contains(language),
    '12' => false,
    '24' => true,
    final other => throw ArgumentError.value(other, 'OSRA_SCREENS_CLOCK', 'must be 12 or 24'),
  };
  try {
    driver.resize(screenCase.open == null ? size.height : _tallPage);
    final container = ProviderContainer(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        authProvider.overrideWith((_) => _SignedIn(api, auth)),
        wsProvider.overrideWith((_) async => null),
        mapAvailableProvider.overrideWithValue((_) => false),
        googleMapLoadTimeoutProvider.overrideWithValue(null),
        placemarkLookupProvider.overrideWithValue((_, __, ___) async => const []),
        ...screenCase.overrides,
      ],
    );
    addTearDown(container.dispose);
    // The app reads where the setup steps stopped before it shows any page; so does the picture.
    container.read(onboardingProvider);
    await tester.pump();
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: ValueListenableBuilder(
        valueListenable: mode,
        builder: (_, themeMode, __) => RepaintBoundary(
          key: _frameKey,
          child: MaterialApp.router(
            debugShowCheckedModeBanner: false,
            theme: galleryTheme(AppTheme.light, language),
            darkTheme: galleryTheme(AppTheme.dark, language),
            themeMode: themeMode,
            themeAnimationDuration: Duration.zero,
            locale: Locale(language),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            routerConfig: router,
            builder: (context, child) {
              AppCopy.set(AppLocalizations.of(context));
              return LargeTextTheme(child: child!);
            },
          ),
        ),
      ),
    ));
    await driver.settle();

    final root = tester.renderObject(find.byKey(_frameKey));
    if (screenCase.open != null) {
      final before = shownTexts(root).join('\n');
      await screenCase.open!(driver);
      if (shownTexts(root).join('\n') == before) result.broken.add('the taps changed nothing on the screen');
      driver.resize(size.height);
      await driver.settle();
    }

    final scale = MediaQuery.textScalerOf(tester.element(find.byType(Navigator).last)).scale(10) / 10;
    if (scale != size.textScale) result.broken.add('text is at $scale×, not ${size.textScale}×');

    void check() {
      for (final fault in _cutText(tester, root)) {
        if (!driver.underneath.contains(fault.identity)) result.faults[fault.identity] = fault;
      }
    }

    check();
    if (size.wholePage) await _growToContent(driver, result);
    check();

    for (final element in tester.allElements) {
      final name = '${element.widget.runtimeType}';
      if (screenClass.hasMatch(name)) result.shown.add(name);
    }
    if (shownTexts(root).isEmpty) result.broken.add('the picture has no text at all');
    result.broken.addAll(_unansweredRequests(api));

    if (pictureDir != null) {
      for (final theme in [ThemeMode.light, ThemeMode.dark]) {
        mode.value = theme;
        await driver.settle();
        final name = '$language/${screenCase.id}.${theme.name}.${size.name}.png';
        await _capture(tester, '$pictureDir/$name', size.pixelRatio);
        result.pictures.add(name);
      }
      check();
    }
  } on TestFailure catch (e) {
    result.broken.add('could not open: ${e.message?.split('\n').first}');
  } on StateError catch (e) {
    result.broken.add('could not open: ${e.message}');
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(minutes: 5));
    FlutterError.onError = reportError;
    router.dispose();
    mode.dispose();
  }
  return result;
}

List<CutText> _cutText(WidgetTester tester, RenderObject root) => findCutText(
      root,
      tester.view.physicalSize,
      pannable: tester.renderObjectList(find.byType(FlutterMap)).toSet(),
    );

/// Makes the view as tall as the longest scroll view needs, so the picture shows the whole page and lists
/// build all their rows.
Future<void> _growToContent(ScreenDriver driver, CaseResult result) async {
  final tester = driver.tester;
  Iterable<ScrollableState> scrollables() => [
        for (final element in find.byType(Scrollable).hitTestable().evaluate())
          if ((element as StatefulElement).state case final ScrollableState state
              when state.position.axis == Axis.vertical && state.position.hasContentDimensions)
            state,
      ];
  double hidden() => scrollables().fold(0, (most, s) => math.max(most, s.position.maxScrollExtent));

  for (var round = 0; round < 6 && hidden() > 0.5; round++) {
    final height = tester.view.physicalSize.height + hidden().ceilToDouble();
    driver.resize(math.min(height, _longestPage));
    await driver.settle();
  }
  // A list guesses its length from the first rows, often several times too long. Now that every row is built,
  // cut off the empty end.
  final empty = [for (final s in scrollables()) _emptyEnd(s)].nonNulls;
  if (empty.isNotEmpty) {
    final fitting = tester.view.physicalSize.height - empty.reduce(math.min).floorToDouble();
    if (fitting < tester.view.physicalSize.height) {
      driver.resize(math.max(fitting, driver.size.height));
      await driver.settle();
    }
  }
  if (hidden() > 0.5 && tester.view.physicalSize.height >= _longestPage) {
    const fault = CutText(CutKind.pageTooLong, 'the whole page', 'more than $_longestPage px');
    result.faults[fault.identity] = fault;
  }
}

/// How much of a scroll view's height has nothing in it.
double? _emptyEnd(ScrollableState scrollable) {
  RenderViewport? viewport;
  void visit(RenderObject child) {
    if (viewport != null) return;
    if (child is RenderViewport) {
      viewport = child;
    } else {
      child.visitChildren(visit);
    }
  }

  scrollable.context.findRenderObject()?.visitChildren(visit);
  if (viewport case final list?) {
    var used = 0.0;
    list.visitChildren((sliver) => used += (sliver as RenderSliver).geometry?.scrollExtent ?? 0);
    return math.max(0, list.size.height - used);
  }
  return null;
}

Iterable<String> _unansweredRequests(FakeApiClient api) => {
      for (final r in api.requests)
        if (!api.hasRoute(r.method, r.path)) 'no made-up answer for ${r.method} ${r.path}',
    };

Future<void> _capture(WidgetTester tester, String path, double pixelRatio) async {
  for (final element in find.byType(Image).evaluate()) {
    final image = (element.widget as Image).image;
    if (image is NetworkImage) continue;
    await tester.runAsync(() => precacheImage(image, element, onError: (_, __) {}));
  }
  await tester.pump();
  await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(_frameKey));
    final image = await boundary.toImage(pixelRatio: pixelRatio);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes!.buffer.asUint8List());
  });
}
