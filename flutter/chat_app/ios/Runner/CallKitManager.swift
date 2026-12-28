import AVFoundation
import CallKit
import Foundation

/// 管理 iOS 系统级来电/去电界面（CallKit）、音频会话与 callId <-> UUID 映射。
final class CallKitManager: NSObject {
  static let shared = CallKitManager()

  var onCallAction: (([String: Any]) -> Void)?

  private let provider: CXProvider
  private let callController = CXCallController()
  private var uuidByCallId: [String: UUID] = [:]
  private var callIdByUuid: [UUID: String] = [:]
  private var isVideoByCallId: [String: Bool] = [:]

  private override init() {
    let config = CXProviderConfiguration()
    config.supportsVideo = true
    config.maximumCallGroups = 1
    config.maximumCallsPerCallGroup = 1
    config.includesCallsInRecents = false
    config.supportedHandleTypes = [.generic]
    provider = CXProvider(configuration: config)
    super.init()
    provider.setDelegate(self, queue: .main)
  }

  /// 上报系统级来电；供 PushKit VoIP 唤醒（同步调用）与前台 WebSocket 邀请共用。
  func reportIncomingCall(
    callId: String,
    callerName: String,
    hasVideo: Bool,
    completion: ((Error?) -> Void)? = nil
  ) {
    assert(Thread.isMainThread, "CallKitManager must be called on the main thread")
    if let existingUuid = uuidByCallId[callId] {
      // 同一通来电已上报过（如 WS 与 VoIP 临界竞态），直接完成 PushKit 回调避免崩溃或重复振铃。
      if callIdByUuid[existingUuid] != nil {
        completion?(nil)
        return
      }
    }

    let uuid = UUID()
    uuidByCallId[callId] = uuid
    callIdByUuid[uuid] = callId
    isVideoByCallId[callId] = hasVideo

    let update = CXCallUpdate()
    update.remoteHandle = CXHandle(type: .generic, value: callerName)
    update.localizedCallerName = callerName
    update.hasVideo = hasVideo
    update.supportsHolding = false
    update.supportsGrouping = false
    update.supportsUngrouping = false
    update.supportsDTMF = false

    provider.reportNewIncomingCall(with: uuid, update: update) { [weak self] error in
      if error != nil {
        self?.removeMapping(callId: callId, uuid: uuid)
      }
      completion?(error)
    }
  }

  func startOutgoingCall(callId: String, calleeName: String, hasVideo: Bool) {
    assert(Thread.isMainThread, "CallKitManager must be called on the main thread")
    let uuid = uuidByCallId[callId] ?? UUID()
    uuidByCallId[callId] = uuid
    callIdByUuid[uuid] = callId
    isVideoByCallId[callId] = hasVideo

    let handle = CXHandle(type: .generic, value: calleeName)
    let startAction = CXStartCallAction(call: uuid, handle: handle)
    startAction.isVideo = hasVideo
    let transaction = CXTransaction(action: startAction)
    callController.request(transaction) { [weak self] error in
      if error != nil {
        self?.removeMapping(callId: callId, uuid: uuid)
      }
    }
  }

  func endCall(callId: String, reason: String? = nil) {
    assert(Thread.isMainThread, "CallKitManager must be called on the main thread")
    guard let uuid = uuidByCallId[callId] else { return }
    let endedReason: CXCallEndedReason
    if let reason = reason, reason.contains("其他设备") {
      endedReason = .answeredElsewhere
    } else if let reason = reason, reason.contains("超时") {
      endedReason = .unanswered
    } else {
      endedReason = .remoteEnded
    }
    provider.reportCall(with: uuid, endedAt: Date(), reason: endedReason)
    removeMapping(callId: callId, uuid: uuid)
  }

  func setMuted(callId: String, muted: Bool) {
    assert(Thread.isMainThread, "CallKitManager must be called on the main thread")
    guard let uuid = uuidByCallId[callId] else { return }
    let action = CXSetMutedCallAction(call: uuid, muted: muted)
    callController.request(CXTransaction(action: action), completion: nil)
  }

  private func removeMapping(callId: String, uuid: UUID) {
    uuidByCallId.removeValue(forKey: callId)
    callIdByUuid.removeValue(forKey: uuid)
    isVideoByCallId.removeValue(forKey: callId)
  }

  private func configureAudioSession(hasVideo: Bool) {
    let session = AVAudioSession.sharedInstance()
    do {
      let mode: AVAudioSession.Mode = hasVideo ? .videoChat : .voiceChat
      try session.setCategory(.playAndRecord, mode: mode, options: [.allowBluetooth, .defaultToSpeaker])
      try session.setActive(true)
    } catch {
      NSLog("[WenHeChat][CallKit] AudioSession setup failed: %@", error.localizedDescription)
    }
  }
}

extension CallKitManager: CXProviderDelegate {
  func providerDidReset(_ provider: CXProvider) {
    let ids = Array(uuidByCallId.keys)
    uuidByCallId.removeAll()
    callIdByUuid.removeAll()
    isVideoByCallId.removeAll()
    for id in ids {
      onCallAction?(["callId": id, "action": "end"])
    }
  }

  func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
    configureAudioSession(hasVideo: action.isVideo)
    action.fulfill()
  }

  func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
    guard let callId = callIdByUuid[action.callUUID] else {
      action.fail()
      return
    }
    configureAudioSession(hasVideo: isVideoByCallId[callId] == true)
    onCallAction?(["callId": callId, "action": "accept"])
    action.fulfill()
  }

  func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
    if let callId = callIdByUuid[action.callUUID] {
      onCallAction?(["callId": callId, "action": "end"])
      removeMapping(callId: callId, uuid: action.callUUID)
    }
    action.fulfill()
  }

  func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
    if let callId = callIdByUuid[action.callUUID] {
      PushManager.shared.syncCallMute(callId: callId, muted: action.isMuted)
      onCallAction?(["callId": callId, "action": "mute", "muted": action.isMuted])
    }
    action.fulfill()
  }

  func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
    // WebRTC 媒体层（如后续接入 WKWebView / flutter_webrtc）可在此启动音频单元。
  }

  func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
    try? audioSession.setActive(false, options: .notifyOthersOnDeactivation)
  }
}
