import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var apnsChannel: FlutterMethodChannel?
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "CallPipController") {
      CallPipController.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "GroupIMAPNs") {
      let channel = FlutterMethodChannel(
        name: "groupim/apns",
        binaryMessenger: registrar.messenger()
      )
      apnsChannel = channel
      UNUserNotificationCenter.current().delegate = self
      channel.setMethodCallHandler { call, result in
        if call.method == "consumePendingNotificationTap" {
          let pending = UserDefaults.standard.dictionary(forKey: "groupim.apns.pending_notification_tap")
          UserDefaults.standard.removeObject(forKey: "groupim.apns.pending_notification_tap")
          result(pending)
          return
        }
        guard call.method == "requestPermission" || call.method == "getToken" else {
          result(FlutterMethodNotImplemented)
          return
        }

        if call.method == "getToken" {
          result(UserDefaults.standard.string(forKey: "groupim.apns.device_token"))
          return
        }

        UNUserNotificationCenter.current().requestAuthorization(
          options: [.alert, .badge, .sound]
        ) { granted, error in
          DispatchQueue.main.async {
            if let error = error {
              result(FlutterError(
                code: "APNS_PERMISSION_FAILED",
                message: error.localizedDescription,
                details: nil
              ))
              return
            }
            if granted {
              UIApplication.shared.registerForRemoteNotifications()
            }
            result(granted)
          }
        }
      }
    }
  }

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let userInfo = response.notification.request.content.userInfo
    let payload = userInfo["groupim"] as? [String: Any] ?? userInfo
    UserDefaults.standard.set(payload, forKey: "groupim.apns.pending_notification_tap")
    DispatchQueue.main.async {
      self.apnsChannel?.invokeMethod("onNotificationTap", arguments: payload)
    }
    completionHandler()
  }

  override func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    let token = deviceToken.map { String(format: "%02x", $0) }.joined()
    UserDefaults.standard.set(token, forKey: "groupim.apns.device_token")
    apnsChannel?.invokeMethod("onToken", arguments: token)
  }

  override func application(
    _ application: UIApplication,
    didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    NSLog("[GroupIM-APNs] Remote notification registration failed: %@", error.localizedDescription)
  }

}
