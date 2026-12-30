import CarPlay
import Flutter
import UIKit

// MARK: - MethodChannel Coordinator (`ai.qiuyang.readerq/carplay`)

final class CarPlayBridge {
  static let shared = CarPlayBridge()
  private init() {}

  private var channel: FlutterMethodChannel?
  fileprivate weak var activeDelegate: CarPlaySceneDelegate?
  private(set) var latestPlaybackState: [String: Any] = [:]

  func configure(messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(
      name: "ai.qiuyang.readerq/carplay",
      binaryMessenger: messenger
    )
    self.channel = ch

    ch.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "syncPlaybackState":
        if let dict = call.arguments as? [String: Any] {
          self.latestPlaybackState = dict
          DispatchQueue.main.async {
            self.activeDelegate?.applyPlaybackState(dict)
          }
        }
        result(nil)
      case "invalidateCatalog":
        DispatchQueue.main.async {
          self.activeDelegate?.refreshCatalog()
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  func fetchCatalog(completion: @escaping ([String: Any]?, [String: Any]?) -> Void) {
    guard let ch = channel else {
      completion(nil, latestPlaybackState)
      return
    }
    DispatchQueue.main.async {
      ch.invokeMethod("fetchCatalog", arguments: nil) { raw in
        guard let root = raw as? [String: Any] else {
          completion(nil, self.latestPlaybackState)
          return
        }
        let catalog = root["catalog"] as? [String: Any]
        if let state = root["playbackState"] as? [String: Any] {
          self.latestPlaybackState = state
        }
        completion(catalog, self.latestPlaybackState)
      }
    }
  }

  func playFromTab(
    tabKey: String,
    docId: String,
    title: String,
    items: [[String: Any]],
    completion: @escaping (Bool) -> Void
  ) {
    guard let ch = channel else {
      completion(false)
      return
    }
    let payload: [String: Any] = [
      "tabKey": tabKey,
      "docId": docId,
      "title": title,
      "items": items,
    ]
    DispatchQueue.main.async {
      ch.invokeMethod("playFromTab", arguments: payload) { raw in
        let ok = (raw as? [String: Any])?["ok"] as? Bool ?? false
        completion(ok)
      }
    }
  }

  func playUpNext(offset: Int, completion: @escaping (Bool) -> Void) {
    guard let ch = channel else {
      completion(false)
      return
    }
    DispatchQueue.main.async {
      ch.invokeMethod("playUpNextIndex", arguments: ["offset": offset]) { raw in
        let ok = (raw as? [String: Any])?["ok"] as? Bool ?? false
        completion(ok)
      }
    }
  }

  func cycleSpeed() {
    DispatchQueue.main.async { [weak self] in
      self?.channel?.invokeMethod("cycleSpeed", arguments: nil)
    }
  }

  func nextArticle() {
    DispatchQueue.main.async { [weak self] in
      self?.channel?.invokeMethod("nextArticle", arguments: nil)
    }
  }

  func toggleSourceMode() {
    DispatchQueue.main.async { [weak self] in
      self?.channel?.invokeMethod("toggleSourceMode", arguments: nil)
    }
  }
}

// MARK: - CarPlay Template Application Scene Delegate

@objc(CarPlaySceneDelegate)
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate,
  CPNowPlayingTemplateObserver
{
  private var interfaceController: CPInterfaceController?
  private var tabTemplates: [String: CPListTemplate] = [:]
  private var tabItemsCache: [String: [[String: Any]]] = [:]
  private var tabBarTemplate: CPTabBarTemplate?

  private var upNextItems: [[String: Any]] = []
  private weak var activeUpNextTemplate: CPListTemplate?
  private let thumbnailCache = NSCache<NSString, UIImage>()
  private var isRefreshingCatalog = false

  private static let tabSpecs: [(key: String, title: String, icon: String, emptyHint: String)] = [
    ("reading", "在读", "book.fill", "暂无在读或稍后读文章"),
    ("inbox", "收件箱", "tray.fill", "收件箱暂时为空"),
    ("ai_blog", "AI 博客", "sparkles", "暂无已生成的 AI 博客"),
    ("feeds", "订阅源", "dot.radiowaves.up.forward", "暂无 RSS 订阅文章"),
  ]

  func templateApplicationScene(
    _ templateApplicationScene: CPTemplateApplicationScene,
    didConnect interfaceController: CPInterfaceController
  ) {
    self.interfaceController = interfaceController
    CarPlayBridge.shared.activeDelegate = self
    CPNowPlayingTemplate.shared.add(self)

    var templates: [CPListTemplate] = []
    tabTemplates.removeAll()

    for spec in Self.tabSpecs {
      let list = CPListTemplate(title: spec.title, sections: [])
      list.tabTitle = spec.title
      list.tabImage = UIImage(systemName: spec.icon)
      list.emptyViewTitleVariants = ["正在同步文章…"]
      list.emptyViewSubtitleVariants = [spec.emptyHint]
      tabTemplates[spec.key] = list
      templates.append(list)
    }

    let tabBar = CPTabBarTemplate(templates: templates)
    self.tabBarTemplate = tabBar

    applyPlaybackState(CarPlayBridge.shared.latestPlaybackState)
    interfaceController.setRootTemplate(tabBar, animated: true, completion: nil)
    refreshCatalog()
  }

  func templateApplicationScene(
    _ templateApplicationScene: CPTemplateApplicationScene,
    didDisconnectInterfaceController interfaceController: CPInterfaceController
  ) {
    CPNowPlayingTemplate.shared.remove(self)
    if CarPlayBridge.shared.activeDelegate === self {
      CarPlayBridge.shared.activeDelegate = nil
    }
    self.interfaceController = nil
    self.tabTemplates.removeAll()
    self.tabItemsCache.removeAll()
    self.tabBarTemplate = nil
    self.activeUpNextTemplate = nil
  }

  // MARK: - Catalog Rendering

  func refreshCatalog() {
    guard interfaceController != nil, !isRefreshingCatalog else { return }
    isRefreshingCatalog = true
    CarPlayBridge.shared.fetchCatalog { [weak self] catalog, playbackState in
      guard let self = self else { return }
      self.isRefreshingCatalog = false
      if let state = playbackState {
        self.applyPlaybackState(state)
      }
      guard let catalog = catalog else {
        self.markEmptyTitlesLoaded()
        return
      }
      for spec in Self.tabSpecs {
        let rawList = catalog[spec.key] as? [[String: Any]] ?? []
        self.tabItemsCache[spec.key] = rawList
        self.updateTabListTemplate(key: spec.key, emptyHint: spec.emptyHint)
      }
    }
  }

  private func markEmptyTitlesLoaded() {
    for spec in Self.tabSpecs {
      if let tpl = tabTemplates[spec.key] {
        tpl.emptyViewTitleVariants = [spec.emptyHint]
        tpl.emptyViewSubtitleVariants = ["在手机端同步文库后会自动更新"]
      }
    }
  }

  private func updateTabListTemplate(key: String, emptyHint: String) {
    guard let template = tabTemplates[key] else { return }
    let rawItems = tabItemsCache[key] ?? []
    template.emptyViewTitleVariants = [emptyHint]
    template.emptyViewSubtitleVariants = ["在手机端同步文库后会自动更新"]

    let maxItems = max(1, min(24, CPListTemplate.maximumItemCount))
    let sliced = Array(rawItems.prefix(maxItems))
    let activeDocId = (CarPlayBridge.shared.latestPlaybackState["documentId"] as? String) ?? ""
    let isAudioActive = (CarPlayBridge.shared.latestPlaybackState["isActive"] as? Bool) ?? false

    let listItems: [CPListItem] = sliced.map { dict in
      let docId = (dict["id"] as? String) ?? ""
      let title = ((dict["title"] as? String) ?? "未命名文章")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let author = ((dict["author"] as? String) ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let siteName = ((dict["site_name"] as? String) ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let hasBlog = (dict["has_blog"] as? Bool) ?? ((dict["has_blog"] as? Int) == 1)
      let progress = (dict["reading_progress"] as? Double)
        ?? (dict["reading_progress"] as? NSNumber)?.doubleValue
        ?? 0.0
      let wordCount = (dict["word_count"] as? Int)
        ?? (dict["word_count"] as? NSNumber)?.intValue
        ?? 0
      let imageUrl = ((dict["image_url"] as? String) ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let sourceUrl = (dict["source_url"] as? String)

      var detailParts: [String] = []
      if hasBlog {
        detailParts.append("AI 博客")
      }
      if progress > 0.02 && progress < 0.98 {
        detailParts.append("已听 \(Int((progress * 100.0).rounded()))%")
      } else if progress >= 0.98 {
        detailParts.append("已听完")
      } else if wordCount > 0 {
        let estMin = max(1, Int((Double(wordCount) / 350.0).rounded()))
        detailParts.append("约 \(estMin) 分钟")
      }
      let sourceLabel = !siteName.isEmpty ? siteName : author
      if !sourceLabel.isEmpty {
        detailParts.append(sourceLabel)
      }

      let placeholder = Self.makeSymbolThumbnail(
        systemName: hasBlog ? "sparkles" : (key == "feeds" ? "dot.radiowaves.up.forward" : "doc.text.fill")
      )
      let item = CPListItem(
        text: title.isEmpty ? "未命名文章" : title,
        detailText: detailParts.joined(separator: " · "),
        image: placeholder
      )
      item.isPlaying = isAudioActive && !docId.isEmpty && docId == activeDocId
      if progress > 0.02 && progress < 0.98 {
        item.playbackProgress = CGFloat(min(1.0, max(0.0, progress)))
      }

      if !imageUrl.isEmpty && imageUrl.lowercased().hasPrefix("http") {
        loadThumbnail(urlString: imageUrl, sourceUrl: sourceUrl) { thumb in
          item.setImage(thumb)
        }
      }

      item.handler = { [weak self] _, completion in
        guard let self = self else {
          completion()
          return
        }
        let capturedItems = self.tabItemsCache[key] ?? sliced
        CarPlayBridge.shared.playFromTab(
          tabKey: key,
          docId: docId,
          title: title,
          items: capturedItems
        ) { _ in }
        self.pushNowPlayingIfNeeded()
        completion()
      }
      return item
    }

    if listItems.isEmpty {
      template.updateSections([])
    } else {
      template.updateSections([CPListSection(items: listItems)])
    }
  }

  private func pushNowPlayingIfNeeded() {
    guard let ic = interfaceController else { return }
    if ic.topTemplate === CPNowPlayingTemplate.shared {
      return
    }
    ic.pushTemplate(CPNowPlayingTemplate.shared, animated: true, completion: nil)
  }

  // MARK: - Now Playing Controls & Up Next Queue

  func applyPlaybackState(_ state: [String: Any]) {
    let canToggle = (state["canToggleSourceMode"] as? Bool) ?? false
    let sourceMode = (state["sourceMode"] as? String) ?? "reader"
    let hasNext = (state["hasNextInQueue"] as? Bool) ?? false
    let upNext = (state["upNext"] as? [[String: Any]]) ?? []
    self.upNextItems = upNext

    let np = CPNowPlayingTemplate.shared
    np.isAlbumArtistButtonEnabled = false
    np.isUpNextButtonEnabled = !upNext.isEmpty
    np.upNextTitle = "待播列表"

    var buttons: [CPNowPlayingButton] = []

    // 1. Playback rate button (automatically reflects MPNowPlayingInfoCenter rate)
    let rateBtn = CPNowPlayingPlaybackRateButton { _ in
      CarPlayBridge.shared.cycleSpeed()
    }
    buttons.append(rateBtn)

    // 2. Toggle Reader / AI Blog mode when both versions exist
    if canToggle {
      let iconName = (sourceMode == "blog") ? "sparkles" : "doc.text"
      if let img = UIImage(systemName: iconName) {
        let modeBtn = CPNowPlayingImageButton(image: img) { _ in
          CarPlayBridge.shared.toggleSourceMode()
        }
        buttons.append(modeBtn)
      }
    }

    // 3. Skip to next article in the active playlist queue
    if hasNext, let nextImg = UIImage(systemName: "forward.end.fill") {
      let nextBtn = CPNowPlayingImageButton(image: nextImg) { _ in
        CarPlayBridge.shared.nextArticle()
      }
      buttons.append(nextBtn)
    }

    np.updateNowPlayingButtons(buttons)

    // Refresh playing indicators on visible tabs
    for spec in Self.tabSpecs {
      if tabItemsCache[spec.key] != nil {
        updateTabListTemplate(key: spec.key, emptyHint: spec.emptyHint)
      }
    }

    if let upNextTpl = activeUpNextTemplate {
      upNextTpl.updateSections(buildUpNextSections())
    }
  }

  private func buildUpNextSections() -> [CPListSection] {
    guard !upNextItems.isEmpty else { return [] }
    let maxItems = max(1, min(24, CPListTemplate.maximumItemCount))
    let items: [CPListItem] = Array(upNextItems.prefix(maxItems)).enumerated().map {
      offset, dict in
      let title = ((dict["title"] as? String) ?? "未命名文章")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let author = ((dict["author"] as? String) ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let siteName = ((dict["site_name"] as? String) ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let hasBlog = (dict["has_blog"] as? Bool) ?? ((dict["has_blog"] as? Int) == 1)
      let source = !siteName.isEmpty ? siteName : author
      var details: [String] = []
      if hasBlog { details.append("AI 博客") }
      if !source.isEmpty { details.append(source) }

      let row = CPListItem(
        text: title.isEmpty ? "未命名文章" : title,
        detailText: details.joined(separator: " · "),
        image: Self.makeSymbolThumbnail(systemName: hasBlog ? "sparkles" : "doc.text.fill")
      )
      row.handler = { [weak self] _, completion in
        CarPlayBridge.shared.playUpNext(offset: offset) { _ in }
        self?.interfaceController?.popTemplate(animated: true, completion: nil)
        completion()
      }
      return row
    }
    return [CPListSection(items: items)]
  }

  func nowPlayingTemplateUpNextButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
    guard let ic = interfaceController else { return }
    let tpl = CPListTemplate(title: "待播列表", sections: buildUpNextSections())
    tpl.emptyViewTitleVariants = ["暂无待播文章"]
    activeUpNextTemplate = tpl
    ic.pushTemplate(tpl, animated: true, completion: nil)
  }

  func nowPlayingTemplateAlbumArtistButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
    // Album/artist shortcut disabled for driver simplicity
  }

  // MARK: - Thumbnail Helpers

  private static func makeSymbolThumbnail(systemName: String) -> UIImage {
    let size = CGSize(width: 96, height: 96)
    let fmt = UIGraphicsImageRendererFormat()
    fmt.scale = 1.0
    fmt.opaque = true
    return UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
      UIColor(red: 0.14, green: 0.13, blue: 0.12, alpha: 1.0).setFill()
      ctx.cgContext.fill(CGRect(origin: .zero, size: size))
      let cfg = UIImage.SymbolConfiguration(pointSize: 38, weight: .semibold)
      if let sym = UIImage(systemName: systemName, withConfiguration: cfg)?
        .withTintColor(UIColor(red: 0.96, green: 0.78, blue: 0.35, alpha: 1.0), renderingMode: .alwaysOriginal)
      {
        let imgSize = sym.size
        let rect = CGRect(
          x: (size.width - imgSize.width) * 0.5,
          y: (size.height - imgSize.height) * 0.5,
          width: imgSize.width,
          height: imgSize.height
        )
        sym.draw(in: rect)
      }
    }
  }

  private func resolveRefererHeader(imageUrl: String, sourceUrl: String?) -> String? {
    let lower = imageUrl.lowercased()
    if lower.contains("qpic.cn") || lower.contains("qq.com") {
      return "https://mp.weixin.qq.com/"
    }
    if lower.contains("zhimg.com") || lower.contains("zhihu.com") {
      return "https://www.zhihu.com/"
    }
    if lower.contains("hdslb.com") || lower.contains("bilibili.com") {
      return "https://www.bilibili.com/"
    }
    if let s = sourceUrl, let u = URL(string: s), let host = u.host, !host.isEmpty {
      return "\(u.scheme ?? "https")://\(host)/"
    }
    return nil
  }

  private func loadThumbnail(
    urlString: String,
    sourceUrl: String?,
    completion: @escaping (UIImage) -> Void
  ) {
    let key = urlString as NSString
    if let cached = thumbnailCache.object(forKey: key) {
      completion(cached)
      return
    }
    guard let url = URL(string: urlString) else { return }
    var req = URLRequest(url: url, timeoutInterval: 10)
    req.setValue(
      "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15",
      forHTTPHeaderField: "User-Agent"
    )
    if let referer = resolveRefererHeader(imageUrl: urlString, sourceUrl: sourceUrl) {
      req.setValue(referer, forHTTPHeaderField: "Referer")
    }
    URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
      guard let self = self, err == nil, let data = data, !data.isEmpty else { return }
      if let httpResp = resp as? HTTPURLResponse, !(200...299).contains(httpResp.statusCode) {
        return
      }
      guard let raw = UIImage(data: data), raw.size.width >= 24, raw.size.height >= 24 else {
        return
      }
      let target = CGSize(width: 96, height: 96)
      let fmt = UIGraphicsImageRendererFormat()
      fmt.scale = 1.0
      fmt.opaque = true
      let cropped = UIGraphicsImageRenderer(size: target, format: fmt).image { ctx in
        UIColor(red: 0.12, green: 0.11, blue: 0.10, alpha: 1.0).setFill()
        ctx.cgContext.fill(CGRect(origin: .zero, size: target))
        let scale = max(target.width / max(1, raw.size.width), target.height / max(1, raw.size.height))
        let drawW = raw.size.width * scale
        let drawH = raw.size.height * scale
        raw.draw(
          in: CGRect(
            x: (target.width - drawW) * 0.5,
            y: (target.height - drawH) * 0.5,
            width: drawW,
            height: drawH
          )
        )
      }
      self.thumbnailCache.setObject(cropped, forKey: key)
      DispatchQueue.main.async {
        completion(cropped)
      }
    }.resume()
  }
}
