import Flutter
import Foundation
import PushKit
import UIKit
import UserNotifications

/// 管理 iOS APNs 消息推送、PushKit VoIP 来电唤醒以及与 Flutter MethodChannel(`wenhe/chat`) 的桥接。
final class PushManager: NSObject {
  static let shared = PushManager()

  private var channel: FlutterMethodChannel?
  private var voipRegistry: PKPushRegistry?
  private var activeConversationId: Int?
  private var latestApnsToken: String?
  private var latestVoipToken: String?
  private var pendingOpenConversationId: Int?
  private var pendingCallActions: [[String: Any]] = []
  private var callVC: CallViewController?

  private var pushEnvironment: String {
    if let configured = Bundle.main.object(forInfoDictionaryKey: "APNSEnvironment") as? String,
       configured == "sandbox" || configured == "production" {
      return configured
    }
    #if DEBUG
    return "sandbox"
    #else
    return "production"
    #endif
  }

  private override init() {
    super.init()
  }

  /// 必须在 AppDelegate.didFinishLaunchingWithOptions 中同步调用，保证冷启动 VoIP 推送及时上报 CallKit。
  func configureAtLaunch() {
    UNUserNotificationCenter.current().delegate = self

    let registry = PKPushRegistry(queue: .main)
    registry.delegate = self
    registry.desiredPushTypes = [.voIP]
    voipRegistry = registry

    CallKitManager.shared.onCallAction = { [weak self] payload in
      self?.emitCallAction(payload)
    }
  }

  func attach(channel: FlutterMethodChannel) {
    self.channel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handleMethodCall(call, result: result)
    }
  }

  func didRegisterForRemoteNotifications(deviceToken: Data) {
    let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
    latestApnsToken = hex
    emitPushToken(kind: "apns", token: hex)
  }

  func didFailToRegisterForRemoteNotifications(error: Error) {
    NSLog("[WenHeChat][APNs] Registration failed: %@", error.localizedDescription)
  }

  private func handleMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "notifications":
      let enabled = (call.arguments as? Bool) == true
      if enabled {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
          if granted {
            DispatchQueue.main.async {
              UIApplication.shared.registerForRemoteNotifications()
            }
          }
        }
      } else {
        if #available(iOS 16.0, *) {
          UNUserNotificationCenter.current().setBadgeCount(0)
        } else {
          UIApplication.shared.applicationIconBadgeNumber = 0
        }
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
      }
      result(nil)

    case "syncNativeState":
      flushPendingState()
      result(nil)

    case "setActiveConversation":
      if let num = call.arguments as? NSNumber {
        activeConversationId = num.intValue
      } else {
        activeConversationId = nil
      }
      result(nil)

    case "reportIncomingCall":
      guard let args = call.arguments as? [String: Any],
            let callId = args["callId"] as? String else {
        result(FlutterError(code: "bad_args", message: "缺少 callId", details: nil))
        return
      }
      let name = (args["name"] as? String) ?? "未知联系人"
      let video = (args["video"] as? Bool) == true
      CallKitManager.shared.reportIncomingCall(callId: callId, callerName: name, hasVideo: video) { error in
        if let error = error {
          result(FlutterError(code: "callkit", message: error.localizedDescription, details: nil))
        } else {
          result(nil)
        }
      }

    case "startOutgoingCall":
      guard let args = call.arguments as? [String: Any],
            let callId = args["callId"] as? String else {
        result(FlutterError(code: "bad_args", message: "缺少 callId", details: nil))
        return
      }
      let name = (args["name"] as? String) ?? "未知联系人"
      let video = (args["video"] as? Bool) == true
      CallKitManager.shared.startOutgoingCall(callId: callId, calleeName: name, hasVideo: video)
      result(nil)

    case "endCall":
      if let args = call.arguments as? [String: Any],
         let callId = args["callId"] as? String {
        CallKitManager.shared.endCall(callId: callId, reason: args["reason"] as? String)
        callVC?.close()
        callVC = nil
      }
      result(nil)

    case "startCallMedia":
      guard let raw = call.arguments as? String,
            let data = raw.data(using: .utf8),
            let config = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
        result(FlutterError(code: "bad_args", message: "通话参数无效", details: nil))
        return
      }
      presentCallMedia(config: config)
      result(nil)

    case "signal":
      if let raw = call.arguments as? String,
         let data = raw.data(using: .utf8),
         let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
        callVC?.receive(payload)
      }
      result(nil)

    case "closeCallMedia":
      callVC?.close()
      callVC = nil
      result(nil)

    case "openExternalUrl":
      if let raw = call.arguments as? String,
         let url = URL(string: raw),
         url.scheme == "https" {
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
      }
      result(nil)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  func syncCallMute(callId: String, muted: Bool) {
    callVC?.setMuted(muted)
  }

  private func presentCallMedia(config: [String: Any]) {
    callVC?.close()
    let vc = CallViewController(config: config) { [weak self] msg in
      guard let self = self else { return }
      if let type = msg["type"] as? String, type == "signal", let raw = msg["raw"] as? String {
        self.channel?.invokeMethod("signal", arguments: raw)
      } else if let type = msg["type"] as? String, type == "closed", let id = msg["callId"] as? String {
        self.callVC = nil
        CallKitManager.shared.endCall(callId: id, reason: "通话已结束")
        if let closedData = try? JSONSerialization.data(withJSONObject: ["type": "closed", "callId": id]),
           let raw = String(data: closedData, encoding: .utf8) {
          self.channel?.invokeMethod("signal", arguments: raw)
        }
      }
    }
    callVC = vc
    if let root = topViewController() {
      root.present(vc, animated: true, completion: nil)
    }
  }

  private func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    var top = scenes.flatMap { $0.windows }.first(where: { $0.isKeyWindow })?.rootViewController
    while let presented = top?.presentedViewController {
      top = presented
    }
    return top
  }

  private func emitPushToken(kind: String, token: String) {
    guard let channel = channel else { return }
    channel.invokeMethod("registerPush", arguments: [
      "tokenKind": kind,
      "deviceToken": token,
      "environment": pushEnvironment,
    ])
  }

  private func emitCallAction(_ payload: [String: Any]) {
    guard let channel = channel else {
      pendingCallActions.append(payload)
      return
    }
    channel.invokeMethod("callAction", arguments: payload)
  }

  private func flushPendingState() {
    if let apns = latestApnsToken {
      emitPushToken(kind: "apns", token: apns)
    }
    if let voip = latestVoipToken {
      emitPushToken(kind: "voip", token: voip)
    }
    if let convId = pendingOpenConversationId {
      pendingOpenConversationId = nil
      channel?.invokeMethod("openConversation", arguments: convId)
    }
    if !pendingCallActions.isEmpty {
      let actions = pendingCallActions
      pendingCallActions.removeAll()
      for item in actions {
        channel?.invokeMethod("callAction", arguments: item)
      }
    }
  }
}

extension PushManager: UNUserNotificationCenterDelegate {
  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    let info = notification.request.content.userInfo
    if let raw = info["conversationId"] as? NSNumber,
       let active = activeConversationId,
       raw.intValue == active {
      completionHandler([])
      return
    }
    completionHandler([.banner, .sound, .badge])
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let info = response.notification.request.content.userInfo
    if let raw = info["conversationId"] as? NSNumber {
      let convId = raw.intValue
      if let channel = channel {
        channel.invokeMethod("openConversation", arguments: convId)
      } else {
        pendingOpenConversationId = convId
      }
    }
    completionHandler()
  }
}

extension PushManager: PKPushRegistryDelegate {
  func pushRegistry(
    _ registry: PKPushRegistry,
    didUpdate pushCredentials: PKPushCredentials,
    for type: PKPushType
  ) {
    guard type == .voIP else { return }
    let hex = pushCredentials.token.map { String(format: "%02x", $0) }.joined()
    latestVoipToken = hex
    emitPushToken(kind: "voip", token: hex)
  }

  func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
    guard type == .voIP else { return }
    latestVoipToken = nil
  }

  func pushRegistry(
    _ registry: PKPushRegistry,
    didReceiveIncomingPushWith payload: PKPushPayload,
    for type: PKPushType,
    completion: @escaping () -> Void
  ) {
    guard type == .voIP else {
      completion()
      return
    }
    let dict = payload.dictionaryPayload
    let callId = (dict["callId"] as? String) ?? UUID().uuidString
    let name = (dict["name"] as? String) ?? "未知联系人"
    let hasVideo = (dict["video"] as? Bool) == true
    let expired: Bool
    if let expiresAt = dict["expiresAt"] as? NSNumber {
      expired = expiresAt.doubleValue <= Date().timeIntervalSince1970 * 1000
    } else {
      expired = false
    }

    // iOS 13+ 铁律：每次收到 VoIP 推送必须在回调内同步上报 CallKit。
    CallKitManager.shared.reportIncomingCall(callId: callId, callerName: name, hasVideo: hasVideo) { _ in
      if expired {
        CallKitManager.shared.endCall(callId: callId, reason: "超时")
      } else {
        self.emitCallAction(["callId": callId, "action": "sync"])
      }
      completion()
    }
  }
}
