import Flutter
import Foundation

final class VeilNotificationKeysPlugin: NSObject, FlutterPlugin {
  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "dev.veil/notification_keys", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(VeilNotificationKeysPlugin(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let arguments = call.arguments as? [String: Any] ?? [:]
    do {
      switch call.method {
      case "saveKey":
        guard let key = arguments["privateKey"] as? String, let device = arguments["deviceId"] as? String else {
          throw VeilNotificationKeyStore.Failure.invalidData
        }
        try VeilNotificationKeyStore.saveKey(privateKey: key, deviceId: device)
      case "setPrivacy":
        guard let blocked = arguments["locked"] as? Bool else { throw VeilNotificationKeyStore.Failure.invalidData }
        try VeilNotificationKeyStore.setPrivacy(blocked: blocked)
      case "setAppLock":
        guard let enabled = arguments["enabled"] as? Bool else { throw VeilNotificationKeyStore.Failure.invalidData }
        try VeilNotificationKeyStore.setAppLock(enabled: enabled)
      case "saveTrustedKeys":
        guard let room = arguments["roomId"] as? String, let keys = arguments["keys"] as? [String] else {
          throw VeilNotificationKeyStore.Failure.invalidData
        }
        try VeilNotificationKeyStore.saveTrustedKeys(roomId: room, keys: keys)
      case "clearKey":
        try VeilNotificationKeyStore.clearKey()
      default:
        result(FlutterMethodNotImplemented); return
      }
      result(nil)
    } catch {
      result(FlutterError(code: "notification_security", message: "Notification security settings could not be saved.", details: nil))
    }
  }
}
