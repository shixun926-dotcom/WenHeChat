import AVFoundation
import Foundation
import UIKit
import WebKit

/// 仅运行随包内置的 rtc/* 静态页面（通过自定义 wenhecall:// scheme 提供安全上下文，绝不注入站点 Token）。
final class CallViewController: UIViewController {
  private let callId: String
  private let initialConfig: [String: Any]
  private let onMessage: ([String: Any]) -> Void
  private var webView: WKWebView?
  private var loaded = false
  private var closed = false
  private var queue: [[String: Any]] = []

  init(config: [String: Any], onMessage: @escaping ([String: Any]) -> Void) {
    self.callId = (config["callId"] as? String) ?? ""
    self.initialConfig = config
    self.onMessage = onMessage
    self.queue = [config]
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .fullScreen
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = UIColor(red: 0.06, green: 0.11, blue: 0.19, alpha: 1.0)
    UIApplication.shared.isIdleTimerDisabled = true

    let config = WKWebViewConfiguration()
    config.allowsInlineMediaPlayback = true
    config.mediaTypesRequiringUserActionForPlayback = []
    config.setURLSchemeHandler(RtcSchemeHandler(), forURLScheme: "wenhecall")
    config.userContentController.add(WeakScriptHandler(self), name: "iOSCall")

    let web = WKWebView(frame: view.bounds, configuration: config)
    web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    web.isOpaque = false
    web.backgroundColor = .clear
    web.scrollView.isScrollEnabled = false
    web.uiDelegate = self
    web.navigationDelegate = self
    view.addSubview(web)
    webView = web

    if let url = URL(string: "wenhecall://localhost/index.html") {
      web.load(URLRequest(url: url))
    }
  }

  func receive(_ payload: [String: Any]) {
    guard !closed else { return }
    if loaded,
       let data = try? JSONSerialization.data(withJSONObject: payload),
       let json = String(data: data, encoding: .utf8) {
      let escaped = json.replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "'", with: "\\'")
        .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
        .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
      webView?.evaluateJavaScript("window.receiveCall(JSON.parse('\(escaped)'))", completionHandler: nil)
    } else {
      queue.append(payload)
    }
  }

  func setMuted(_ muted: Bool) {
    receive(["type": "setMuted", "muted": muted])
  }

  func close() {
    guard !closed else { return }
    closed = true
    UIApplication.shared.isIdleTimerDisabled = false
    webView?.configuration.userContentController.removeScriptMessageHandler(forName: "iOSCall")
    webView?.stopLoading()
    dismiss(animated: true, completion: nil)
  }

  deinit {
    UIApplication.shared.isIdleTimerDisabled = false
  }
}

extension CallViewController: WKScriptMessageHandler {
  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
    guard !closed, let dict = message.body as? [String: Any],
          let type = dict["type"] as? String else { return }
    switch type {
    case "ready":
      loaded = true
      let buffered = queue
      queue.removeAll()
      for item in buffered {
        receive(item)
      }
    case "speaker":
      let enabled = (dict["enabled"] as? Bool) == true
      try? AVAudioSession.sharedInstance().overrideOutputAudioPort(enabled ? .speaker : .none)
    case "mute":
      let muted = (dict["muted"] as? Bool) == true
      CallKitManager.shared.setMuted(callId: callId, muted: muted)
    case "closed":
      onMessage(["type": "closed", "callId": callId])
      close()
    case "call":
      if let data = try? JSONSerialization.data(withJSONObject: dict),
         let raw = String(data: data, encoding: .utf8) {
        onMessage(["type": "signal", "raw": raw])
      }
    default:
      break
    }
  }
}

extension CallViewController: WKNavigationDelegate {
  func webView(
    _ webView: WKWebView,
    decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
  ) {
    guard let url = navigationAction.request.url,
          url.scheme == "wenhecall",
          url.host == "localhost" else {
      decisionHandler(.cancel)
      return
    }
    decisionHandler(.allow)
  }
}

extension CallViewController: WKUIDelegate {
  @available(iOS 15.0, *)
  func webView(
    _ webView: WKWebView,
    requestMediaCapturePermissionFor origin: WKSecurityOrigin,
    initiatedByFrame frame: WKFrameInfo,
    type: WKMediaCaptureType,
    decisionHandler: @escaping (WKPermissionDecision) -> Void
  ) {
    if origin.protocol == "wenhecall" && origin.host == "localhost" {
      decisionHandler(.grant)
    } else {
      decisionHandler(.deny)
    }
  }
}

private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
  weak var target: WKScriptMessageHandler?
  init(_ target: WKScriptMessageHandler) { self.target = target }
  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
    target?.userContentController(userContentController, didReceive: message)
  }
}

private final class RtcSchemeHandler: NSObject, WKURLSchemeHandler {
  private let allowed: [String: (String, String)] = [
    "/index.html": ("index.html", "text/html"),
    "/call.js": ("call.js", "application/javascript"),
    "/call.css": ("call.css", "text/css"),
  ]

  func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
    guard let url = urlSchemeTask.request.url,
          let entry = allowed[url.path],
          let fileUrl = Bundle.main.url(forResource: entry.0, withExtension: nil, subdirectory: "rtc"),
          let data = try? Data(contentsOf: fileUrl) else {
      urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
      return
    }
    let response = HTTPURLResponse(
      url: url,
      statusCode: 200,
      httpVersion: "HTTP/1.1",
      headerFields: [
        "Content-Type": "\(entry.1); charset=utf-8",
        "Content-Length": "\(data.count)",
      ]
    )!
    urlSchemeTask.didReceive(response)
    urlSchemeTask.didReceive(data)
    urlSchemeTask.didFinish()
  }

  func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) { }
}
