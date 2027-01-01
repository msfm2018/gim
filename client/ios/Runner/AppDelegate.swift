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
      channel.setMethodCallHandler { call, result in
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
