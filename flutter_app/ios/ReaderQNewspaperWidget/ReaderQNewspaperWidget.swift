import Foundation
import ImageIO
import Security
import SwiftUI
import UIKit
import WidgetKit

// MARK: - Shared Snapshot Models (`group.ai.qiuyang.readerq`)

struct NewspaperArticleItem: Codable, Identifiable, Equatable {
  let id: String
  let title: String
  let author: String?
  let siteName: String?
  let sourceUrl: String?
  let imageUrl: String?
  let readingTime: String?
  let wordCount: Int?
  let readingProgress: Double
  let location: String?
  let category: String?
  let highlightsCount: Int?
  let publishedAt: String?
  let summary: String?

  enum CodingKeys: String, CodingKey {
    case id
    case title
    case author
    case siteName = "site_name"
    case sourceUrl = "source_url"
    case imageUrl = "image_url"
    case readingTime = "reading_time"
    case wordCount = "word_count"
    case readingProgress = "reading_progress"
    case location
    case category
    case highlightsCount = "highlights_count"
    case publishedAt = "published_at"
    case summary
  }

  init(
    id: String,
    title: String,
    author: String? = nil,
    siteName: String? = nil,
    sourceUrl: String? = nil,
    imageUrl: String? = nil,
    readingTime: String? = nil,
    wordCount: Int? = nil,
    readingProgress: Double = 0.0,
    location: String? = "new",
    category: String? = "article",
    highlightsCount: Int? = 0,
    publishedAt: String? = nil,
    summary: String? = nil
  ) {
    self.id = id
    self.title = title
    self.author = author
    self.siteName = siteName
    self.sourceUrl = sourceUrl
    self.imageUrl = imageUrl
    self.readingTime = readingTime
    self.wordCount = wordCount
    self.readingProgress = readingProgress
    self.location = location
    self.category = category
    self.highlightsCount = highlightsCount
    self.publishedAt = publishedAt
    self.summary = summary
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
    self.title = (try? c.decode(String.self, forKey: .title)) ?? "未命名文章"
    self.author = try? c.decodeIfPresent(String.self, forKey: .author)
    self.siteName = try? c.decodeIfPresent(String.self, forKey: .siteName)
    self.sourceUrl = try? c.decodeIfPresent(String.self, forKey: .sourceUrl)
    self.imageUrl = try? c.decodeIfPresent(String.self, forKey: .imageUrl)
    self.readingTime = try? c.decodeIfPresent(String.self, forKey: .readingTime)
    self.wordCount = try? c.decodeIfPresent(Int.self, forKey: .wordCount)
    self.readingProgress = (try? c.decodeIfPresent(Double.self, forKey: .readingProgress)) ?? 0.0
    self.location = try? c.decodeIfPresent(String.self, forKey: .location)
    self.category = try? c.decodeIfPresent(String.self, forKey: .category)
    self.highlightsCount = try? c.decodeIfPresent(Int.self, forKey: .highlightsCount)
    self.publishedAt = try? c.decodeIfPresent(String.self, forKey: .publishedAt)
    self.summary = try? c.decodeIfPresent(String.self, forKey: .summary)
  }

  var isReading: Bool {
    readingProgress >= 0.02 && readingProgress < 0.96
  }

  var clampedProgress: Double {
    min(max(readingProgress, 0.0), 1.0)
  }

  var progressPercent: Int {
    Int((clampedProgress * 100.0).rounded())
  }

  var cleanSourceName: String? {
    if let s = siteName?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
      return s
    }
    if let u = sourceUrl, let host = URL(string: u)?.host {
      return host.replacingOccurrences(of: "www.", with: "")
    }
    return nil
  }

  var cleanAuthor: String? {
    guard let a = author?.trimmingCharacters(in: .whitespacesAndNewlines), !a.isEmpty else {
      return nil
    }
    return a
  }

  var estimatedDurationText: String? {
    if let rt = readingTime?.trimmingCharacters(in: .whitespacesAndNewlines), !rt.isEmpty {
      return rt
    }
    if let wc = wordCount, wc > 0 {
      let mins = max(1, Int((Double(wc) / 350.0).rounded()))
      return "\(mins) min"
    }
    return nil
  }

  var editorialByline: String {
    var parts: [String] = []
    if let a = cleanAuthor {
      parts.append(a)
    }
    if let s = cleanSourceName, s.lowercased() != cleanAuthor?.lowercased() {
      parts.append(s)
    }
    if let dur = estimatedDurationText {
      parts.append(dur)
    }
    return parts.isEmpty ? "ReaderQ 馆藏精选" : parts.joined(separator: " · ")
  }

  var cleanSummarySnippet: String? {
    guard let raw = summary?.trimmingCharacters(in: .whitespacesAndNewlines),
          !raw.isEmpty,
          !raw.contains("http://"),
          !raw.contains("https://") else {
      return nil
    }
    return raw
  }

  var deepLinkURL: URL {
    let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
    return URL(string: "readerq://read/\(encoded)") ?? URL(string: "readerq://home")!
  }
}

struct NewspaperSnapshot: Codable {
  var generatedAtEpoch: Int64
  var theme: String
  var readwiseToken: String?
  var inProgressCount: Int
  var inboxCount: Int
  var readingItems: [NewspaperArticleItem]
  var latestItems: [NewspaperArticleItem]

  enum CodingKeys: String, CodingKey {
    case generatedAtEpoch = "generated_at_epoch"
    case theme
    case readwiseToken = "readwise_token"
    case inProgressCount = "in_progress_count"
    case inboxCount = "inbox_count"
    case readingItems = "reading_items"
    case latestItems = "latest_items"
  }

  static let editorialSample = NewspaperSnapshot(
    generatedAtEpoch: Int64(Date().timeIntervalSince1970),
    theme: "light",
    readwiseToken: nil,
    inProgressCount: 2,
    inboxCount: 127,
    readingItems: [
      NewspaperArticleItem(
        id: "sample_1",
        title: "十人公司与智能体群：读懂 Spawn 的组织实验及其代价",
        author: "小牛",
        siteName: "x.com",
        readingTime: "4 mins",
        readingProgress: 0.66,
        location: "new",
        highlightsCount: 2,
        summary: "一家公司的 AI 支出越高就越先进吗？围绕共享环境、硬边界权限与验证闭环的深度剖析。"
      ),
      NewspaperArticleItem(
        id: "sample_2",
        title: "AI 让什么变便宜，又让谁受益？Alex Imas 谈智能体与需求弹性",
        author: "Turing Post",
        siteName: "turingpost.com",
        readingTime: "6 mins",
        readingProgress: 0.38,
        location: "later",
        highlightsCount: 3
      ),
    ],
    latestItems: [
      NewspaperArticleItem(
        id: "sample_3",
        title: "文明为什么需要一代代重新解释？读 Joseph Heath 论制度与信任传承",
        author: "Joseph Heath",
        siteName: "substack.com",
        readingTime: "5 mins"
      ),
      NewspaperArticleItem(
        id: "sample_4",
        title: "把默认权拿回来：读 Vitalik 的数字极简与注意力主权实验",
        author: "Vitalik Buterin",
        siteName: "vitalik.eth.limo",
        readingTime: "3 mins"
      ),
      NewspaperArticleItem(
        id: "sample_5",
        title: "资深工程师为何也会用错 AI：从软件流水线转向规格设计与形式化验证",
        author: "Wisereads",
        siteName: "youtube.com",
        readingTime: "4 mins"
      ),
      NewspaperArticleItem(
        id: "sample_6",
        title: "批判性思维为什么难教：从通用技巧回归深层领域知识结构",
        author: "Daniel Willingham",
        siteName: "readwise.io",
        readingTime: "3 mins"
      ),
      NewspaperArticleItem(
        id: "sample_7",
        title: "AI 提速之后，谁有权踩刹车？工程安全独立叫停权的边界",
        author: "404 Media",
        siteName: "404media.co",
        readingTime: "2 mins"
      ),
    ]
  )
}

// MARK: - 4 ReaderQ Paper Themes (`light / sepia / zen / dark`)

struct NewspaperPalette {
  let paperBg: Color
  let primaryInk: Color
  let secondaryInk: Color
  let mutedInk: Color
  let ruleStrong: Color
  let ruleSubtle: Color
  let accentInk: Color
  let photoMatBg: Color
  let isDark: Bool

  static func of(_ themeId: String) -> NewspaperPalette {
    switch themeId.lowercased() {
    case "sepia":
      return NewspaperPalette(
        paperBg: Color(red: 0.957, green: 0.925, blue: 0.847),     // #F4ECD8
        primaryInk: Color(red: 0.169, green: 0.129, blue: 0.094),  // #2B2118
        secondaryInk: Color(red: 0.361, green: 0.294, blue: 0.231),
        mutedInk: Color(red: 0.522, green: 0.447, blue: 0.369),
        ruleStrong: Color(red: 0.169, green: 0.129, blue: 0.094).opacity(0.86),
        ruleSubtle: Color(red: 0.169, green: 0.129, blue: 0.094).opacity(0.18),
        accentInk: Color(red: 0.549, green: 0.290, blue: 0.153),   // #8C4A27
        photoMatBg: Color(red: 0.902, green: 0.859, blue: 0.765),
        isDark: false
      )
    case "zen":
      return NewspaperPalette(
        paperBg: Color(red: 0.933, green: 0.953, blue: 0.925),     // #EEF3EC
        primaryInk: Color(red: 0.106, green: 0.157, blue: 0.129),  // #1B2821
        secondaryInk: Color(red: 0.271, green: 0.345, blue: 0.302),
        mutedInk: Color(red: 0.427, green: 0.502, blue: 0.459),
        ruleStrong: Color(red: 0.106, green: 0.157, blue: 0.129).opacity(0.84),
        ruleSubtle: Color(red: 0.106, green: 0.157, blue: 0.129).opacity(0.17),
        accentInk: Color(red: 0.180, green: 0.420, blue: 0.306),   // #2E6B4E
        photoMatBg: Color(red: 0.867, green: 0.902, blue: 0.859),
        isDark: false
      )
    case "dark":
      return NewspaperPalette(
        paperBg: Color(red: 0.086, green: 0.086, blue: 0.082),     // #161615
        primaryInk: Color(red: 0.937, green: 0.925, blue: 0.902),  // #EFECE6
        secondaryInk: Color(red: 0.710, green: 0.690, blue: 0.651),
        mutedInk: Color(red: 0.494, green: 0.478, blue: 0.447),
        ruleStrong: Color(red: 0.937, green: 0.925, blue: 0.902).opacity(0.78),
        ruleSubtle: Color(red: 0.937, green: 0.925, blue: 0.902).opacity(0.16),
        accentInk: Color(red: 0.831, green: 0.584, blue: 0.416),   // #D4956A
        photoMatBg: Color(red: 0.145, green: 0.145, blue: 0.137),
        isDark: true
      )
    default: // "light" classic NYT warm newsprint
      return NewspaperPalette(
        paperBg: Color(red: 0.980, green: 0.973, blue: 0.957),     // #FAF8F4
        primaryInk: Color(red: 0.078, green: 0.078, blue: 0.075),  // #141413
        secondaryInk: Color(red: 0.298, green: 0.286, blue: 0.263),
        mutedInk: Color(red: 0.471, green: 0.451, blue: 0.416),
        ruleStrong: Color(red: 0.078, green: 0.078, blue: 0.075).opacity(0.88),
        ruleSubtle: Color(red: 0.078, green: 0.078, blue: 0.075).opacity(0.17),
        accentInk: Color(red: 0.545, green: 0.227, blue: 0.169),   // #8B3A2B
        photoMatBg: Color(red: 0.925, green: 0.914, blue: 0.890),
        isDark: false
      )
    }
  }
}

// MARK: - Shared Keychain Storage (`$(AppIdentifierPrefix)ai.qiuyang.readerq`) + Background Readwise Refresh

enum NewspaperStorage {
  static let keychainService = "ai.qiuyang.readerq.newspaper_widget"
  static let snapshotAccount = "snapshot_v1"

  private static func readKeychainData(service: String = keychainService, account: String, synchronizable: Bool = false) -> Data? {
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecReturnData as String: kCFBooleanTrue!,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    if synchronizable {
      query[kSecAttrSynchronizable as String] = kCFBooleanTrue!
    }
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    guard status == errSecSuccess, let data = item as? Data else {
      return nil
    }
    return data
  }

  private static func writeKeychainData(account: String, data: Data) {
    let baseQuery: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: account,
    ]
    let updateAttrs: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    let status = SecItemUpdate(baseQuery as CFDictionary, updateAttrs as CFDictionary)
    if status != errSecSuccess {
      SecItemDelete(baseQuery as CFDictionary)
      var addQuery = baseQuery
      addQuery[kSecValueData as String] = data
      addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      SecItemAdd(addQuery as CFDictionary, nil)
    }
  }

  /// Fallback reader for existing iCloud Keychain envelope (`ai.qiuyang.readerq.icloud_config`)
  /// so the widget knows `readwise_token` & `theme` immediately on install even before opening the App!
  private static func readFallbackIcloudSettings() -> (theme: String, token: String?)? {
    guard let data = readKeychainData(
      service: "ai.qiuyang.readerq.icloud_config",
      account: "settings_v1",
      synchronizable: true
    ),
    let outer = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return nil
    }
    let settings = (outer["settings"] as? [String: Any]) ?? outer
    let theme = (settings["theme"] as? String) ?? "light"
    let token = settings["readwise_token"] as? String
    return (theme: theme, token: token)
  }

  static func loadLocalSnapshot() -> NewspaperSnapshot? {
    if let data = readKeychainData(account: snapshotAccount),
       let snap = try? JSONDecoder().decode(NewspaperSnapshot.self, from: data) {
      return snap
    }
    if let fallback = readFallbackIcloudSettings() {
      return NewspaperSnapshot(
        generatedAtEpoch: 0,
        theme: fallback.theme,
        readwiseToken: fallback.token,
        inProgressCount: 0,
        inboxCount: 0,
        readingItems: [],
        latestItems: []
      )
    }
    return nil
  }

  static func saveLocalSnapshot(_ snap: NewspaperSnapshot) {
    guard let data = try? JSONEncoder().encode(snap) else { return }
    writeKeychainData(account: snapshotAccount, data: data)
  }

  private static var localThumbsDirectory: URL? {
    guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
      return nil
    }
    let dir = caches.appendingPathComponent("widget_thumbs", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  static func loadThumbnailImage(for docId: String) -> UIImage? {
    let key = safeThumbKey(for: docId)
    if let dir = localThumbsDirectory {
      let fileURL = dir.appendingPathComponent(key + ".jpg")
      if let data = try? Data(contentsOf: fileURL), let img = UIImage(data: data) {
        return img
      }
    }
    if let data = readKeychainData(account: "thumb_" + key),
       let img = UIImage(data: data) {
      if let dir = localThumbsDirectory {
        try? data.write(to: dir.appendingPathComponent(key + ".jpg"), options: .atomic)
      }
      return img
    }
    return nil
  }

  static func safeThumbKey(for id: String) -> String {
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
    let cleaned = id.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
    return String(cleaned.prefix(80))
  }

  static func refreshFromReadwiseIfNeeded(base: NewspaperSnapshot?) async -> NewspaperSnapshot {
    var current = base ?? NewspaperSnapshot.editorialSample
    let hasRealLocal = base != nil && (!base!.readingItems.isEmpty || !base!.latestItems.isEmpty)
    let nowEpoch = Int64(Date().timeIntervalSince1970)
    let ageSeconds = nowEpoch - current.generatedAtEpoch

    guard let token = current.readwiseToken?.trimmingCharacters(in: .whitespacesAndNewlines),
          !token.isEmpty else {
      return hasRealLocal ? current : (base ?? .editorialSample)
    }

    // Refresh from Readwise V3 if snapshot is older than 10 minutes or empty
    if ageSeconds >= 600 || !hasRealLocal {
      if let refreshed = await fetchRecentReadwiseItems(token: token, existing: current) {
        current = refreshed
        saveLocalSnapshot(current)
      }
    }

    // Ensure lead story cover thumbnail is cached so SwiftUI renders it synchronously
    let leadCandidate = current.readingItems.first ?? current.latestItems.first
    if let lead = leadCandidate,
       let imgUrl = lead.imageUrl, imgUrl.hasPrefix("http"),
       loadThumbnailImage(for: lead.id) == nil {
      await cacheDownsampledThumbnail(
        docId: lead.id,
        urlString: imgUrl,
        sourceUrl: lead.sourceUrl
      )
    }

    return current
  }

  private static func fetchRecentReadwiseItems(
    token: String,
    existing: NewspaperSnapshot
  ) async -> NewspaperSnapshot? {
    guard let url = URL(string: "https://readwise.io/api/v3/list/?page_size=24") else {
      return nil
    }
    var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5.5)
    req.setValue("Token \(token)", forHTTPHeaderField: "Authorization")

    guard let (data, resp) = try? await URLSession.shared.data(for: req),
          let http = resp as? HTTPURLResponse,
          (200..<300).contains(http.statusCode),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let results = json["results"] as? [[String: Any]] else {
      return nil
    }

    var remoteDocs: [NewspaperArticleItem] = []
    for r in results {
      if r["parent_id"] is String { continue }
      let cat = (r["category"] as? String) ?? "article"
      if cat == "note" || cat == "highlight" { continue }
      let loc = (r["location"] as? String) ?? "new"
      if loc == "archive" || loc == "trash" { continue }
      guard let id = r["id"] as? String, !id.isEmpty,
            let title = r["title"] as? String, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        continue
      }
      let prog = (r["reading_progress"] as? NSNumber)?.doubleValue ?? 0.0
      remoteDocs.append(
        NewspaperArticleItem(
          id: id,
          title: title,
          author: r["author"] as? String,
          siteName: r["site_name"] as? String,
          sourceUrl: (r["source_url"] as? String) ?? (r["url"] as? String),
          imageUrl: r["image_url"] as? String,
          readingTime: r["reading_time"] as? String,
          wordCount: (r["word_count"] as? NSNumber)?.intValue,
          readingProgress: prog,
          location: loc,
          category: cat,
          highlightsCount: nil,
          publishedAt: (r["created_at"] as? String),
          summary: r["summary"] as? String
        )
      )
    }

    if remoteDocs.isEmpty { return nil }

    // Merge remote in-progress + existing local in-progress (preserving newer local reading progress)
    var mergedReading: [NewspaperArticleItem] = []
    var seenIds = Set<String>()

    for item in (remoteDocs.filter { $0.isReading } + existing.readingItems) {
      if seenIds.insert(item.id).inserted {
        mergedReading.append(item)
      }
      if mergedReading.count >= 6 { break }
    }

    var mergedLatest: [NewspaperArticleItem] = []
    for item in (remoteDocs + existing.latestItems) {
      if seenIds.insert(item.id).inserted {
        mergedLatest.append(item)
      }
      if mergedLatest.count >= 10 { break }
    }

    return NewspaperSnapshot(
      generatedAtEpoch: Int64(Date().timeIntervalSince1970),
      theme: existing.theme,
      readwiseToken: existing.readwiseToken,
      inProgressCount: max(mergedReading.count, existing.inProgressCount),
      inboxCount: max(mergedLatest.count, existing.inboxCount),
      readingItems: mergedReading,
      latestItems: mergedLatest
    )
  }

  private static func cacheDownsampledThumbnail(
    docId: String,
    urlString: String,
    sourceUrl: String?
  ) async {
    guard let url = URL(string: urlString) else { return }

    var req = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 5.0)
    let lower = urlString.lowercased()
    if lower.contains("qpic.cn") || lower.contains("qq.com") {
      req.setValue("https://mp.weixin.qq.com/", forHTTPHeaderField: "Referer")
    } else if lower.contains("zhimg.com") || lower.contains("zhihu.com") {
      req.setValue("https://www.zhihu.com/", forHTTPHeaderField: "Referer")
    } else if lower.contains("hdslb.com") || lower.contains("bilibili.com") {
      req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
    } else if let src = sourceUrl, let sURL = URL(string: src), let host = sURL.host, let scheme = sURL.scheme {
      req.setValue("\(scheme)://\(host)/", forHTTPHeaderField: "Referer")
    }

    guard let (rawBytes, resp) = try? await URLSession.shared.data(for: req),
          let http = resp as? HTTPURLResponse,
          (200..<300).contains(http.statusCode),
          let imgSrc = CGImageSourceCreateWithData(
            rawBytes as CFData,
            [kCGImageSourceShouldCache: false] as CFDictionary
          ) else {
      return
    }

    let thumbOpts: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 600,
    ]
    guard let cgImg = CGImageSourceCreateThumbnailAtIndex(imgSrc, 0, thumbOpts as CFDictionary),
          let jpeg = UIImage(cgImage: cgImg).jpegData(compressionQuality: 0.78) else {
      return
    }

    let key = safeThumbKey(for: docId)
    if let dir = localThumbsDirectory {
      try? jpeg.write(to: dir.appendingPathComponent(key + ".jpg"), options: .atomic)
    }
    writeKeychainData(account: "thumb_" + key, data: jpeg)
  }
}

// MARK: - Timeline Entry & Provider

struct NewspaperTimelineEntry: TimelineEntry {
  let date: Date
  let snapshot: NewspaperSnapshot
  let leadImage: UIImage?
  let isPlaceholder: Bool

  var orderedFrontPageStories: (lead: NewspaperArticleItem?, continueReading: [NewspaperArticleItem], latest: [NewspaperArticleItem]) {
    let reading = snapshot.readingItems
    let latest = snapshot.latestItems
    if let firstReading = reading.first {
      return (lead: firstReading, continueReading: Array(reading.dropFirst()), latest: latest)
    } else if let firstLatest = latest.first {
      return (lead: firstLatest, continueReading: [], latest: Array(latest.dropFirst()))
    }
    return (lead: nil, continueReading: [], latest: [])
  }
}

struct NewspaperTimelineProvider: TimelineProvider {
  func placeholder(in context: Context) -> NewspaperTimelineEntry {
    NewspaperTimelineEntry(
      date: Date(),
      snapshot: .editorialSample,
      leadImage: nil,
      isPlaceholder: true
    )
  }

  func getSnapshot(in context: Context, completion: @escaping (NewspaperTimelineEntry) -> Void) {
    let local = NewspaperStorage.loadLocalSnapshot()
    let snap: NewspaperSnapshot
    if let local = local, (!local.readingItems.isEmpty || !local.latestItems.isEmpty) {
      snap = local
    } else {
      snap = .editorialSample
    }
    let leadId = snap.readingItems.first?.id ?? snap.latestItems.first?.id
    let img = leadId.flatMap { NewspaperStorage.loadThumbnailImage(for: $0) }
    completion(NewspaperTimelineEntry(date: Date(), snapshot: snap, leadImage: img, isPlaceholder: false))
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<NewspaperTimelineEntry>) -> Void) {
    Task {
      let local = NewspaperStorage.loadLocalSnapshot()
      let refreshed = await NewspaperStorage.refreshFromReadwiseIfNeeded(base: local)
      let leadId = refreshed.readingItems.first?.id ?? refreshed.latestItems.first?.id
      let img = leadId.flatMap { NewspaperStorage.loadThumbnailImage(for: $0) }
      let now = Date()
      let entry = NewspaperTimelineEntry(
        date: now,
        snapshot: refreshed,
        leadImage: img,
        isPlaceholder: false
      )
      let nextUpdate = Calendar.current.date(byAdding: .minute, value: 20, to: now)
        ?? now.addingTimeInterval(1200)
      completion(Timeline(entries: [entry], policy: .after(nextUpdate)))
    }
  }
}

// MARK: - Editorial NYT Typography Components

struct NewspaperDoubleRule: View {
  let palette: NewspaperPalette
  var thickFirst: Bool = true

  var body: some View {
    VStack(spacing: 1.8) {
      Rectangle()
        .fill(palette.ruleStrong)
        .frame(height: thickFirst ? 1.8 : 0.6)
      Rectangle()
        .fill(palette.ruleStrong)
        .frame(height: thickFirst ? 0.6 : 1.8)
    }
  }
}

struct NewspaperMastheadView: View {
  let date: Date
  let snapshot: NewspaperSnapshot
  let palette: NewspaperPalette
  let compact: Bool

  private var datelineString: String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "zh_CN")
    f.dateFormat = "yyyy年M月d日 · EEEE"
    return f.string(from: date)
  }

  var body: some View {
    Link(destination: URL(string: "readerq://home")!) {
      VStack(spacing: compact ? 3 : 4) {
        NewspaperDoubleRule(palette: palette, thickFirst: true)

        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Text("读客日报")
            .font(.system(size: compact ? 20 : 25, weight: .black, design: .serif))
            .tracking(compact ? 1.2 : 2.0)
            .foregroundStyle(palette.primaryInk)
          Text("· READERQ")
            .font(.system(size: compact ? 9.5 : 10.5, weight: .bold, design: .serif))
            .tracking(1.4)
            .foregroundStyle(palette.mutedInk)
        }
        .padding(.vertical, compact ? 1 : 2)

        Rectangle()
          .fill(palette.ruleSubtle)
          .frame(height: 0.6)

        HStack {
          Text(datelineString)
            .font(.system(size: compact ? 9.5 : 10.5, weight: .medium, design: .serif))
            .foregroundStyle(palette.secondaryInk)
          Spacer(minLength: 6)
          Text("在读 \(snapshot.inProgressCount) · 待读 \(snapshot.inboxCount)")
            .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold, design: .serif))
            .foregroundStyle(palette.accentInk)
        }

        Rectangle()
          .fill(palette.ruleStrong)
          .frame(height: 0.9)
      }
    }
  }
}

struct EditorialProgressStrip: View {
  let progress: Double
  let palette: NewspaperPalette

  var body: some View {
    GeometryReader { geo in
      ZStack(alignment: .leading) {
        Rectangle()
          .fill(palette.ruleSubtle)
        Rectangle()
          .fill(palette.accentInk)
          .frame(width: max(4, geo.size.width * min(max(progress, 0.0), 1.0)))
      }
    }
    .frame(height: 2.6)
  }
}

struct LeadStoryBlockView: View {
  let item: NewspaperArticleItem
  let coverImage: UIImage?
  let palette: NewspaperPalette
  let imageHeight: CGFloat
  let titleSize: CGFloat
  let maxTitleLines: Int
  let showSummaryIfNoPhoto: Bool

  var body: some View {
    Link(destination: item.deepLinkURL) {
      VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 5) {
          Text(item.isReading ? "● 正在阅读 · 已读 \(item.progressPercent)%" : "◆ 头版头条 · 最新收录")
            .font(.system(size: 10, weight: .bold, design: .serif))
            .tracking(0.5)
            .foregroundStyle(palette.accentInk)
          Spacer(minLength: 4)
          if let hls = item.highlightsCount, hls > 0 {
            Text("\(hls) 处划线")
              .font(.system(size: 9.5, weight: .medium, design: .serif))
              .foregroundStyle(palette.mutedInk)
          }
        }

        Text(item.title)
          .font(.system(size: titleSize, weight: .bold, design: .serif))
          .lineSpacing(2.0)
          .lineLimit(maxTitleLines)
          .multilineTextAlignment(.leading)
          .foregroundStyle(palette.primaryInk)
          .fixedSize(horizontal: false, vertical: true)

        if let uiImg = coverImage {
          Image(uiImage: uiImg)
            .resizable()
            .aspectRatio(contentMode: .fill)
            .frame(maxWidth: .infinity)
            .frame(height: imageHeight)
            .clipped()
            .overlay(
              Rectangle()
                .stroke(palette.ruleSubtle, lineWidth: 0.7)
            )
            .padding(.top, 1)
        } else if showSummaryIfNoPhoto, let snippet = item.cleanSummarySnippet {
          Text(snippet)
            .font(.system(size: 11.5, weight: .regular, design: .serif))
            .lineSpacing(2.0)
            .lineLimit(2)
            .foregroundStyle(palette.secondaryInk)
            .padding(.top, 1)
        }

        HStack(spacing: 6) {
          Text(item.editorialByline)
            .font(.system(size: 10, weight: .regular, design: .serif))
            .lineLimit(1)
            .foregroundStyle(palette.mutedInk)
          Spacer(minLength: 4)
          Text("点按直达阅读 ›")
            .font(.system(size: 9.5, weight: .semibold, design: .serif))
            .foregroundStyle(palette.secondaryInk)
        }

        if item.isReading {
          EditorialProgressStrip(progress: item.clampedProgress, palette: palette)
            .padding(.top, 1)
        }
      }
    }
  }
}

struct DispatchHeadlineRow: View {
  let item: NewspaperArticleItem
  let palette: NewspaperPalette
  var titleSize: CGFloat = 13.0
  var lineLimit: Int = 2

  var body: some View {
    Link(destination: item.deepLinkURL) {
      VStack(alignment: .leading, spacing: 3) {
        Text(item.title)
          .font(.system(size: titleSize, weight: .bold, design: .serif))
          .lineSpacing(1.5)
          .lineLimit(lineLimit)
          .multilineTextAlignment(.leading)
          .foregroundStyle(palette.primaryInk)

        HStack(spacing: 6) {
          if item.isReading {
            Text("在读 \(item.progressPercent)%")
              .font(.system(size: 9.5, weight: .bold, design: .serif))
              .foregroundStyle(palette.accentInk)
          }
          Text(item.editorialByline)
            .font(.system(size: 9.5, weight: .regular, design: .serif))
            .lineLimit(1)
            .foregroundStyle(palette.mutedInk)
          Spacer(minLength: 0)
        }

        if item.isReading {
          EditorialProgressStrip(progress: item.clampedProgress, palette: palette)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

// MARK: - Responsive NYT Broadsheet Layouts across All 3 Large Families

struct ReaderQNewspaperWidgetEntryView: View {
  @Environment(\.widgetFamily) private var family
  let entry: NewspaperTimelineEntry

  private var palette: NewspaperPalette {
    NewspaperPalette.of(entry.snapshot.theme)
  }

  var body: some View {
    Group {
      #if compiler(>=6.4)
      if #available(iOS 27.0, *), family == .systemExtraLargePortrait {
        fullScreenPortraitBroadsheet
      } else if family == .systemExtraLarge {
        wideUnfoldedTwoColumnBroadsheet
      } else {
        compactLargeBroadsheet
      }
      #else
      if family == .systemExtraLarge {
        wideUnfoldedTwoColumnBroadsheet
      } else {
        compactLargeBroadsheet
      }
      #endif
    }
    .containerBackground(for: .widget) {
      palette.paperBg
    }
  }

  // 1. iOS 27 `systemExtraLargePortrait` (4×6 Full-Screen iPhone / iPhone duo Cover Broadsheet)
  private var fullScreenPortraitBroadsheet: some View {
    let parts = entry.orderedFrontPageStories
    let secondaryReading = Array(parts.continueReading.prefix(2))
    let dispatchesLimit = secondaryReading.isEmpty ? 5 : 3
    let dispatches = Array(parts.latest.prefix(dispatchesLimit))

    return VStack(alignment: .leading, spacing: 8) {
      NewspaperMastheadView(
        date: entry.date,
        snapshot: entry.snapshot,
        palette: palette,
        compact: false
      )

      if let lead = parts.lead {
        LeadStoryBlockView(
          item: lead,
          coverImage: entry.leadImage,
          palette: palette,
          imageHeight: 116,
          titleSize: 17.5,
          maxTitleLines: 3,
          showSummaryIfNoPhoto: true
        )
      } else {
        emptyFrontPagePrompt
      }

      if !secondaryReading.isEmpty {
        NewspaperDoubleRule(palette: palette, thickFirst: false)

        Text("续读专栏 · CONTINUE READING")
          .font(.system(size: 9.5, weight: .bold, design: .serif))
          .tracking(0.8)
          .foregroundStyle(palette.accentInk)

        if secondaryReading.count == 2 {
          HStack(alignment: .top, spacing: 10) {
            DispatchHeadlineRow(
              item: secondaryReading[0],
              palette: palette,
              titleSize: 12.5,
              lineLimit: 3
            )
            Rectangle()
              .fill(palette.ruleSubtle)
              .frame(width: 0.7)
            DispatchHeadlineRow(
              item: secondaryReading[1],
              palette: palette,
              titleSize: 12.5,
              lineLimit: 3
            )
          }
          .fixedSize(horizontal: false, vertical: true)
        } else if let single = secondaryReading.first {
          DispatchHeadlineRow(
            item: single,
            palette: palette,
            titleSize: 13.0,
            lineLimit: 2
          )
        }
      }

      if !dispatches.isEmpty {
        Rectangle()
          .fill(palette.ruleStrong)
          .frame(height: 0.8)

        Text("最新收录 · LATEST DISPATCHES")
          .font(.system(size: 9.5, weight: .bold, design: .serif))
          .tracking(0.8)
          .foregroundStyle(palette.secondaryInk)

        VStack(alignment: .leading, spacing: 7) {
          ForEach(Array(dispatches.enumerated()), id: \.element.id) { idx, item in
            if idx > 0 {
              Rectangle()
                .fill(palette.ruleSubtle)
                .frame(height: 0.6)
            }
            DispatchHeadlineRow(
              item: item,
              palette: palette,
              titleSize: 13.0,
              lineLimit: 2
            )
          }
        }
      }

      Spacer(minLength: 0)
    }
    .padding(.horizontal, 2)
    .padding(.vertical, 2)
  }

  // 2. `systemExtraLarge` (6×4 Unfolded `iPhone duo` Inner Screen / iPad Broadsheet Spread)
  private var wideUnfoldedTwoColumnBroadsheet: some View {
    let parts = entry.orderedFrontPageStories
    let leftRunnerUp = parts.continueReading.first ?? parts.latest.first
    let rightColumnItems: [NewspaperArticleItem] = {
      var pool = Array(parts.continueReading.dropFirst()) + parts.latest
      if let used = leftRunnerUp {
        pool.removeAll { $0.id == used.id }
      }
      return Array(pool.prefix(4))
    }()

    return VStack(alignment: .leading, spacing: 7) {
      NewspaperMastheadView(
        date: entry.date,
        snapshot: entry.snapshot,
        palette: palette,
        compact: true
      )

      if let lead = parts.lead {
        GeometryReader { geo in
          let leftW = geo.size.width * 0.52
          HStack(alignment: .top, spacing: 12) {
            // Left Primary Broadsheet Column
            VStack(alignment: .leading, spacing: 7) {
              LeadStoryBlockView(
                item: lead,
                coverImage: entry.leadImage,
                palette: palette,
                imageHeight: leftRunnerUp == nil ? 124 : 88,
                titleSize: 16.5,
                maxTitleLines: 2,
                showSummaryIfNoPhoto: true
              )

              if let second = leftRunnerUp {
                Rectangle()
                  .fill(palette.ruleSubtle)
                  .frame(height: 0.6)
                DispatchHeadlineRow(
                  item: second,
                  palette: palette,
                  titleSize: 12.5,
                  lineLimit: 2
                )
              }
              Spacer(minLength: 0)
            }
            .frame(width: leftW, alignment: .topLeading)

            Rectangle()
              .fill(palette.ruleStrong.opacity(0.45))
              .frame(width: 0.7)

            // Right Dispatch Column
            VStack(alignment: .leading, spacing: 6) {
              Text("最新要闻 · LATEST INBOX")
                .font(.system(size: 9.5, weight: .bold, design: .serif))
                .tracking(0.8)
                .foregroundStyle(palette.accentInk)

              ForEach(Array(rightColumnItems.enumerated()), id: \.element.id) { idx, item in
                if idx > 0 {
                  Rectangle()
                    .fill(palette.ruleSubtle)
                    .frame(height: 0.6)
                }
                DispatchHeadlineRow(
                  item: item,
                  palette: palette,
                  titleSize: 12.5,
                  lineLimit: 2
                )
              }
              Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
          }
        }
      } else {
        emptyFrontPagePrompt
        Spacer(minLength: 0)
      }
    }
    .padding(.horizontal, 2)
    .padding(.vertical, 1)
  }

  // 3. `systemLarge` (4×4 Standard Large Newspaper Edition)
  private var compactLargeBroadsheet: some View {
    let parts = entry.orderedFrontPageStories
    let secondaryPool = Array((parts.continueReading + parts.latest).prefix(3))

    return VStack(alignment: .leading, spacing: 6) {
      NewspaperMastheadView(
        date: entry.date,
        snapshot: entry.snapshot,
        palette: palette,
        compact: true
      )

      if let lead = parts.lead {
        Link(destination: lead.deepLinkURL) {
          VStack(alignment: .leading, spacing: 4) {
            Text(lead.isReading ? "● 正在阅读 · 已读 \(lead.progressPercent)%" : "◆ 头版头条 · 最新收录")
              .font(.system(size: 9.5, weight: .bold, design: .serif))
              .foregroundStyle(palette.accentInk)

            HStack(alignment: .top, spacing: 8) {
              VStack(alignment: .leading, spacing: 3) {
                Text(lead.title)
                  .font(.system(size: 14.5, weight: .bold, design: .serif))
                  .lineSpacing(1.5)
                  .lineLimit(3)
                  .multilineTextAlignment(.leading)
                  .foregroundStyle(palette.primaryInk)
                Text(lead.editorialByline)
                  .font(.system(size: 9.5, weight: .regular, design: .serif))
                  .lineLimit(1)
                  .foregroundStyle(palette.mutedInk)
              }
              .frame(maxWidth: .infinity, alignment: .leading)

              if let uiImg = entry.leadImage {
                Image(uiImage: uiImg)
                  .resizable()
                  .aspectRatio(contentMode: .fill)
                  .frame(width: 82, height: 60)
                  .clipped()
                  .overlay(Rectangle().stroke(palette.ruleSubtle, lineWidth: 0.6))
              }
            }

            if lead.isReading {
              EditorialProgressStrip(progress: lead.clampedProgress, palette: palette)
            }
          }
        }

        Rectangle()
          .fill(palette.ruleStrong)
          .frame(height: 0.7)

        VStack(alignment: .leading, spacing: 5) {
          ForEach(Array(secondaryPool.enumerated()), id: \.element.id) { idx, item in
            if idx > 0 {
              Rectangle()
                .fill(palette.ruleSubtle)
                .frame(height: 0.5)
            }
            DispatchHeadlineRow(
              item: item,
              palette: palette,
              titleSize: 12.0,
              lineLimit: 1
            )
          }
        }
      } else {
        emptyFrontPagePrompt
      }

      Spacer(minLength: 0)
    }
    .padding(.horizontal, 1)
  }

  private var emptyFrontPagePrompt: some View {
    Link(destination: URL(string: "readerq://home")!) {
      VStack(alignment: .leading, spacing: 6) {
        Text("欢迎订阅《读客日报 · ReaderQ》")
          .font(.system(size: 16, weight: .bold, design: .serif))
          .foregroundStyle(palette.primaryInk)
        Text("轻点打开 ReaderQ 同步您的 Readwise 馆藏，正在阅读与最新收录的文章将自动排印于此头版。")
          .font(.system(size: 12, weight: .regular, design: .serif))
          .lineSpacing(2)
          .foregroundStyle(palette.secondaryInk)
      }
      .padding(.vertical, 12)
    }
  }
}

// MARK: - Widget Configuration & Bundle Entry Point

struct ReaderQNewspaperWidget: Widget {
  let kind: String = "ReaderQNewspaperWidget"

  private static var supportedNewspaperFamilies: [WidgetFamily] {
    var families: [WidgetFamily] = [.systemLarge, .systemExtraLarge]
    #if compiler(>=6.4)
    if #available(iOS 27.0, *) {
      families.insert(.systemExtraLargePortrait, at: 0)
    }
    #endif
    return families
  }

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: NewspaperTimelineProvider()) { entry in
      ReaderQNewspaperWidgetEntryView(entry: entry)
    }
    .configurationDisplayName("读客日报 · ReaderQ")
    .description("《纽约时报》头版排版风格，汇聚正在阅读与最新收录文章，轻点标题即刻直达正文续读。")
    .supportedFamilies(Self.supportedNewspaperFamilies)
  }
}

@main
struct ReaderQNewspaperWidgetBundle: WidgetBundle {
  var body: some Widget {
    ReaderQNewspaperWidget()
  }
}
