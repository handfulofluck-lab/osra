import Flutter
import GoogleMaps
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var shareRegistrar: FlutterPluginRegistrar?
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // #598: the Google Maps SDK aborts in `checkServicePreconditions` when no key was provided, which is
    // what crashed the Family map on iOS. The key reaches the bundle through `Info.plist`'s `MAPS_API_KEY`,
    // which the build sets from the same `--dart-define` secret CI passes to Flutter — never committed.
    // Without it the app still launches and the map screen renders its "not available" state, because a
    // missing key must cost a map, not the whole app.
    if let mapsKey = Bundle.main.object(forInfoDictionaryKey: "MAPS_API_KEY") as? String,
       !mapsKey.isEmpty, mapsKey != "$(MAPS_API_KEY)" {
      GMSServices.provideAPIKey(mapsKey)
    }
    // #558: plugins register later, in `didInitializeImplicitFlutterEngine`, so firebase_messaging
    // misses its own launch hook and iOS was never asked for a device token. Without one FCM cannot
    // mint a token and the parent never received a push. FlutterAppDelegate forwards the
    // `didRegisterForRemoteNotificationsWithDeviceToken` callback to the plugin, which hands it to FCM.
    application.registerForRemoteNotifications()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let messenger = engineBridge.applicationRegistrar.messenger()
    let channel = FlutterMethodChannel(
      name: "dev.familyshield.parent/family_timezone",
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { call, result in
      if call.method == "ianaTimezone" {
        result(TimeZone.autoupdatingCurrent.identifier)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
    let shareChannel = FlutterMethodChannel(
      name: "dev.familyshield.parent/share",
      binaryMessenger: messenger
    )
    shareRegistrar = engineBridge.pluginRegistry.registrar(forPlugin: "OsraShareChannel")
    shareChannel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "shareText" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let args = call.arguments as? [String: Any],
            let text = args["text"] as? String,
            !text.isEmpty else {
        result("failed")
        return
      }
      guard let self else {
        // Neutral, no-copy outcome when the delegate is gone.
        result("ambiguous")
        return
      }
      self.presentShareSheet(
        text: text,
        origin: args["origin"] as? [String: Any],
        result: result
      )
    }
  }

  /// True when the calling Flutter controller is not free to present a sheet
  /// (already presenting, transitioning/dismissing, or detached from a window).
  static func sharePresentationBlocked(
    isBeingPresented: Bool,
    isBeingDismissed: Bool,
    hasPresentedViewController: Bool,
    hasActiveWindow: Bool,
    hasForegroundActiveScene: Bool
  ) -> Bool {
    return isBeingPresented || isBeingDismissed || hasPresentedViewController || !hasActiveWindow || !hasForegroundActiveScene
  }

  private func presentShareSheet(
    text: String,
    origin: [String: Any]?,
    result: @escaping FlutterResult
  ) {
    DispatchQueue.main.async { [weak self] in
      guard let self else {
        result("ambiguous")
        return
      }
      guard let presenter = self.shareRegistrar?.viewController else {
        result("ambiguous")
        return
      }
      // Use the active window of the calling Flutter view, not a global key window.
      let activeWindow = presenter.viewIfLoaded?.window
      let foregroundScene = activeWindow?.windowScene?.activationState == .foregroundActive
      let blocked = AppDelegate.sharePresentationBlocked(
        isBeingPresented: presenter.isBeingPresented,
        isBeingDismissed: presenter.isBeingDismissed,
        hasPresentedViewController: presenter.presentedViewController != nil,
        hasActiveWindow: activeWindow != nil,
        hasForegroundActiveScene: foregroundScene
      )
      guard !blocked else {
        // A competing or dismissed presentation is neutral: no copy fallback.
        result("ambiguous")
        return
      }
      let activity = UIActivityViewController(activityItems: [text], applicationActivities: nil)
      if let popover = activity.popoverPresentationController {
        popover.sourceView = presenter.view
        let bounds = presenter.view.bounds
        var anchor = CGRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1)
        if let origin = origin,
           let x = (origin["left"] as? NSNumber)?.doubleValue,
           let y = (origin["top"] as? NSNumber)?.doubleValue,
           let width = (origin["width"] as? NSNumber)?.doubleValue,
           let height = (origin["height"] as? NSNumber)?.doubleValue,
           width > 0, height > 0 {
          let requested = CGRect(x: x, y: y, width: width, height: height)
          let inside = requested.intersection(bounds)
          if !inside.isNull && !inside.isEmpty {
            anchor = inside
          }
        }
        popover.sourceRect = anchor
        popover.permittedArrowDirections = .any
      }
      var replied = false
      let finish: (String) -> Void = { outcome in
        DispatchQueue.main.async {
          guard !replied else { return }
          replied = true
          result(outcome)
        }
      }
      activity.completionWithItemsHandler = { _, completed, _, error in
        if error != nil {
          finish("failed")
        } else if completed {
          // Includes copyToPasteboard completion; Dart must not add its own copy/snackbar.
          finish("presented")
        } else {
          // completed == false with an activityType means a target was chosen and
          // its compose sheet cancelled; both that and plain dismissal are cancelled.
          finish("cancelled")
        }
      }
      presenter.present(activity, animated: true)
    }
  }
}
