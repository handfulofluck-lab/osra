import Flutter
import GoogleMaps
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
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
      self?.presentShareSheet(
        text: text,
        origin: args["origin"] as? [String: Any],
        result: result
      )
    }
  }

  private func presentShareSheet(
    text: String,
    origin: [String: Any]?,
    result: @escaping FlutterResult
  ) {
    DispatchQueue.main.async { [weak self] in
      guard let self, let presenter = self.topMostViewController() else {
        result("unavailable")
        return
      }
      guard presenter.presentedViewController == nil else {
        result("failed")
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
          finish("presented")
        } else {
          finish("cancelled")
        }
      }
      presenter.present(activity, animated: true)
    }
  }

  private func topMostViewController() -> UIViewController? {
    let windows = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
    guard let root = (windows.first(where: { $0.isKeyWindow })?.rootViewController
      ?? windows.first?.rootViewController) else {
      return nil
    }
    var top = root
    while let presented = top.presentedViewController {
      top = presented
    }
    return top
  }
}
