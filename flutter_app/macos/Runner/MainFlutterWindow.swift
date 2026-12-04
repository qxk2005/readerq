import AVFoundation
import Cocoa
import FlutterMacOS
import MediaPlayer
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
    MacNowPlayingAudioBridge.shared.configure(messenger: flutterViewController.engine.binaryMessenger)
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

  private func probeAndReadPayload() -> (available: Bool, payload: String?) {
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
    if status == errSecMissingEntitlement {
      return (false, nil)
    }
    guard status == errSecSuccess, let data = item as? Data else {
      return (status == errSecItemNotFound, nil)
    }
    return (true, String(data: data, encoding: .utf8))
  }

  private func readSynchronizedPayload() -> String? {
    return probeAndReadPayload().payload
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
        let probe = self.probeAndReadPayload()
        self.lastNotifiedPayload = probe.payload
        result([
          "supported": true,
          "available": probe.available,
          "deviceName": deviceName,
          "payload": probe.payload as Any,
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
          "available": status != errSecMissingEntitlement,
          "deviceName": deviceName,
        ])
      case "pullConfig":
        let probe = self.probeAndReadPayload()
        self.lastNotifiedPayload = probe.payload
        result([
          "supported": true,
          "available": probe.available,
          "deviceName": deviceName,
          "payload": probe.payload as Any,
        ])
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}

final class MacNowPlayingAudioBridge {
  static let shared = MacNowPlayingAudioBridge()
  private init() {}

  private var channel: FlutterMethodChannel?
  private var commandsRegistered = false

  private let player: AVPlayer = {
    let p = AVPlayer()
    p.automaticallyWaitsToMinimizeStalling = false
    return p
  }()
  private var itemEndObserver: NSObjectProtocol?
  private var periodicTimeObserver: Any?
  private var activePlayRate: Double = 1.0
  private var isCurrentlyPlaying: Bool = false

  private var articleTotalDurationSec: Double = 60.0
  private var currentChunkStartSec: Double = 0.0
  private var currentChunkEstSec: Double = 12.0
  private var lastNowPlayingArgs: [String: Any] = [:]

  func configure(messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(
      name: "ai.qiuyang.readerq/now_playing",
      binaryMessenger: messenger
    )
    self.channel = ch
    setupPeriodicObserver()

    ch.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      let args = (call.arguments as? [String: Any]) ?? [:]
      switch call.method {
      case "activateSession":
        self.ensureRemoteCommandsRegistered()
        result(true)
      case "playFile":
        guard let filePath = args["path"] as? String, !filePath.isEmpty else {
          result(false)
          return
        }
        let rate = (args["rate"] as? Double) ?? 1.0
        self.playLocalAudioFile(path: filePath, rate: rate)
        result(true)
      case "pausePlayback":
        self.pauseLocalAudio()
        result(true)
      case "resumePlayback":
        let rate = (args["rate"] as? Double) ?? self.activePlayRate
        self.resumeLocalAudio(rate: rate)
        result(true)
      case "setPlaybackRate":
        let rate = (args["rate"] as? Double) ?? 1.0
        self.updateLocalPlaybackRate(rate)
        result(true)
      case "stopPlayback":
        self.stopLocalAudio()
        result(true)
      case "updateNowPlaying":
        self.ensureRemoteCommandsRegistered()
        self.applyNowPlayingInfo(args)
        result(true)
      case "clearNowPlaying":
        self.stopLocalAudio()
        self.clearNowPlayingInfo()
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func setupPeriodicObserver() {
    guard periodicTimeObserver == nil else { return }
    let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
    periodicTimeObserver = player.addPeriodicTimeObserver(
      forInterval: interval,
      queue: .main
    ) { [weak self] currentTime in
      guard let self = self, self.isCurrentlyPlaying, let item = self.player.currentItem else {
        return
      }
      let durSec = CMTimeGetSeconds(item.duration)
      let curSec = CMTimeGetSeconds(currentTime)
      guard durSec.isFinite && durSec > 0.1 && curSec.isFinite && curSec >= 0 else { return }
      let frac = min(1.0, max(0.0, curSec / durSec))
      let elapsed = min(
        self.articleTotalDurationSec,
        self.currentChunkStartSec + frac * self.currentChunkEstSec
      )
      if var info = MPNowPlayingInfoCenter.default().nowPlayingInfo {
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        info[MPMediaItemPropertyPlaybackDuration] = self.articleTotalDurationSec
        info[MPNowPlayingInfoPropertyPlaybackRate] = self.activePlayRate
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
      }
    }
  }

  private func playLocalAudioFile(path: String, rate: Double) {
    ensureRemoteCommandsRegistered()
    if let oldObs = itemEndObserver {
      NotificationCenter.default.removeObserver(oldObs)
      itemEndObserver = nil
    }
    let item = AVPlayerItem(url: URL(fileURLWithPath: path))
    item.audioTimePitchAlgorithm = .timeDomain
    activePlayRate = max(0.5, min(2.5, rate))
    isCurrentlyPlaying = true

    itemEndObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime,
      object: item,
      queue: .main
    ) { [weak self] _ in
      self?.channel?.invokeMethod("onChunkComplete", arguments: nil)
    }

    player.replaceCurrentItem(with: item)
    player.playImmediately(atRate: Float(activePlayRate))

    if !lastNowPlayingArgs.isEmpty {
      lastNowPlayingArgs["isPlaying"] = true
      lastNowPlayingArgs["rate"] = activePlayRate
      applyNowPlayingInfo(lastNowPlayingArgs)
    }
  }

  private func pauseLocalAudio() {
    isCurrentlyPlaying = false
    player.pause()
    if var info = MPNowPlayingInfoCenter.default().nowPlayingInfo {
      info[MPNowPlayingInfoPropertyPlaybackRate] = 0.0
      MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
    MPNowPlayingInfoCenter.default().playbackState = .paused
  }

  private func resumeLocalAudio(rate: Double) {
    ensureRemoteCommandsRegistered()
    activePlayRate = max(0.5, min(2.5, rate))
    isCurrentlyPlaying = true
    player.playImmediately(atRate: Float(activePlayRate))
    if var info = MPNowPlayingInfoCenter.default().nowPlayingInfo {
      info[MPNowPlayingInfoPropertyPlaybackRate] = activePlayRate
      MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
    MPNowPlayingInfoCenter.default().playbackState = .playing
  }

  private func updateLocalPlaybackRate(_ rate: Double) {
    activePlayRate = max(0.5, min(2.5, rate))
    if isCurrentlyPlaying {
      player.rate = Float(activePlayRate)
      if var info = MPNowPlayingInfoCenter.default().nowPlayingInfo {
        info[MPNowPlayingInfoPropertyPlaybackRate] = activePlayRate
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
      }
    }
  }

  private func stopLocalAudio() {
    isCurrentlyPlaying = false
    if let oldObs = itemEndObserver {
      NotificationCenter.default.removeObserver(oldObs)
      itemEndObserver = nil
    }
    player.pause()
    player.replaceCurrentItem(with: nil)
  }

  private func ensureRemoteCommandsRegistered() {
    let cc = MPRemoteCommandCenter.shared()
    cc.playCommand.isEnabled = true
    cc.pauseCommand.isEnabled = true
    cc.togglePlayPauseCommand.isEnabled = true
    cc.nextTrackCommand.isEnabled = true
    cc.previousTrackCommand.isEnabled = true
    cc.changePlaybackPositionCommand.isEnabled = true

    guard !commandsRegistered else { return }
    commandsRegistered = true

    cc.playCommand.addTarget { [weak self] _ in
      self?.sendRemoteEvent("play")
      return .success
    }
    cc.pauseCommand.addTarget { [weak self] _ in
      self?.sendRemoteEvent("pause")
      return .success
    }
    cc.togglePlayPauseCommand.addTarget { [weak self] _ in
      self?.sendRemoteEvent("toggle")
      return .success
    }
    cc.nextTrackCommand.addTarget { [weak self] _ in
      self?.sendRemoteEvent("next")
      return .success
    }
    cc.previousTrackCommand.addTarget { [weak self] _ in
      self?.sendRemoteEvent("previous")
      return .success
    }
    cc.changePlaybackPositionCommand.addTarget { [weak self] event in
      guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
        return .commandFailed
      }
      DispatchQueue.main.async {
        self?.channel?.invokeMethod(
          "onRemoteCommand",
          arguments: [
            "action": "seekPosition",
            "positionSeconds": posEvent.positionTime,
          ]
        )
      }
      return .success
    }
  }

  private func sendRemoteEvent(_ action: String) {
    DispatchQueue.main.async { [weak self] in
      self?.channel?.invokeMethod("onRemoteCommand", arguments: ["action": action])
    }
  }

  private func applyNowPlayingInfo(_ args: [String: Any]) {
    lastNowPlayingArgs = args
    let title = (args["title"] as? String) ?? "ReaderQ 正在朗读"
    let artist = (args["artist"] as? String) ?? "ReaderQ 超拟人朗读"
    let album = (args["album"] as? String) ?? ""
    let isPlaying = (args["isPlaying"] as? Bool) ?? false
    let rate = (args["rate"] as? Double) ?? 1.0
    let totalSec = max(5.0, (args["totalDurationSec"] as? Double) ?? 60.0)
    let chunkStartSec = max(0.0, (args["chunkStartSec"] as? Double) ?? 0.0)
    let chunkEstSec = max(1.0, (args["chunkEstSec"] as? Double) ?? 10.0)

    articleTotalDurationSec = totalSec
    currentChunkStartSec = min(totalSec, chunkStartSec)
    currentChunkEstSec = chunkEstSec
    activePlayRate = rate

    var info: [String: Any] = [
      MPMediaItemPropertyTitle: title,
      MPMediaItemPropertyArtist: artist,
      MPMediaItemPropertyAlbumTitle: album,
      MPMediaItemPropertyPlaybackDuration: totalSec,
      MPNowPlayingInfoPropertyElapsedPlaybackTime: currentChunkStartSec,
      MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? rate : 0.0,
      MPNowPlayingInfoPropertyDefaultPlaybackRate: rate,
    ]
    if let appIcon = NSApplication.shared.applicationIconImage {
      info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: appIcon.size) { _ in
        return appIcon
      }
    }
    MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
  }

  private func clearNowPlayingInfo() {
    lastNowPlayingArgs = [:]
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    MPNowPlayingInfoCenter.default().playbackState = .stopped
    let cc = MPRemoteCommandCenter.shared()
    cc.playCommand.isEnabled = false
    cc.pauseCommand.isEnabled = false
    cc.togglePlayPauseCommand.isEnabled = false
    cc.nextTrackCommand.isEnabled = false
    cc.previousTrackCommand.isEnabled = false
    cc.changePlaybackPositionCommand.isEnabled = false
  }
}
