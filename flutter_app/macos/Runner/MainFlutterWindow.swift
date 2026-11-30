import Cocoa
import FlutterMacOS
import Security

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController

    // Immersive Linear/Readwise macOS titlebar with traffic lights inset cleanly
    self.titleVisibility = .hidden
    self.titlebarAppearsTransparent = true
    self.styleMask.insert(.fullSizeContentView)
    self.minSize = NSSize(width: 900, height: 620)
    self.setFrame(NSRect(x: 120, y: 100, width: 1360, height: 860), display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    MacIcloudKvBridge.shared.configure(messenger: flutterViewController.engine.binaryMessenger)
    super.awakeFromNib()
  }
}

final class MacIcloudKvBridge {
  static let shared = MacIcloudKvBridge()
  private init() {}

  private static let serviceName = "ai.qiuyang.readerq.icloud_config"
  private static let accountName = "settings_v1"
  private var channel: FlutterMethodChannel?
  private var activeObserver: NSObjectProtocol?
  private var lastNotifiedPayload: String?

  private func readSynchronizedPayload() -> String? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Self.serviceName,
      kSecAttrAccount as String: Self.accountName,
      kSecAttrSynchronizable as String: kCFBooleanTrue!,
      kSecReturnData as String: kCFBooleanTrue!,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    guard status == errSecSuccess, let data = item as? Data else {
      return nil
    }
    return String(data: data, encoding: .utf8)
  }

  private func writeSynchronizedPayload(_ payload: String) -> OSStatus {
    guard let data = payload.data(using: .utf8) else {
      return errSecParam
    }
    let baseQuery: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Self.serviceName,
      kSecAttrAccount as String: Self.accountName,
      kSecAttrSynchronizable as String: kCFBooleanTrue!,
    ]
    let updateAttrs: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
    ]
    let updateStatus = SecItemUpdate(baseQuery as CFDictionary, updateAttrs as CFDictionary)
    if updateStatus == errSecSuccess {
      lastNotifiedPayload = payload
      return errSecSuccess
    }
    SecItemDelete(baseQuery as CFDictionary)
    var addQuery = baseQuery
    addQuery[kSecValueData as String] = data
    addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
    let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
    if addStatus == errSecSuccess {
      lastNotifiedPayload = payload
    }
    return addStatus
  }

  func configure(messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(
      name: "ai.qiuyang.readerq/icloud_kv",
      binaryMessenger: messenger
    )
    self.channel = ch

    if let existing = activeObserver {
      NotificationCenter.default.removeObserver(existing)
    }
    activeObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didBecomeActiveNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      guard let self = self else { return }
      if let latest = self.readSynchronizedPayload(), latest != self.lastNotifiedPayload {
        self.lastNotifiedPayload = latest
        self.channel?.invokeMethod("onRemoteChanged", arguments: [
          "reason": 0,
          "payload": latest,
        ])
      }
    }

    ch.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      let deviceName = Host.current().localizedName ?? "Mac"

      switch call.method {
      case "getStatus":
        let raw = self.readSynchronizedPayload()
        self.lastNotifiedPayload = raw
        result([
          "supported": true,
          "available": true,
          "deviceName": deviceName,
          "payload": raw as Any,
        ])
      case "pushConfig":
        guard let args = call.arguments as? [String: Any],
              let payload = args["payload"] as? String else {
          result(FlutterError(code: "BAD_ARGS", message: "Missing payload", details: nil))
          return
        }
        let status = self.writeSynchronizedPayload(payload)
        result([
          "ok": status == errSecSuccess,
          "status": Int(status),
          "available": true,
          "deviceName": deviceName,
        ])
      case "pullConfig":
        let raw = self.readSynchronizedPayload()
        self.lastNotifiedPayload = raw
        result([
          "supported": true,
          "available": true,
          "deviceName": deviceName,
          "payload": raw as Any,
        ])
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
