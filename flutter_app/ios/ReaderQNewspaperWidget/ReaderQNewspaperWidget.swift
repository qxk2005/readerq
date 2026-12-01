import Foundation
import Security
import SwiftUI
import UIKit
import WidgetKit

// MARK: - Shared Snapshot Models (`$(AppIdentifierPrefix)ai.qiuyang.readerq`)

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

  var sourceBucketKey: String {
    if let s = cleanSourceName?.lowercased(), !s.isEmpty {
      return s
    }
    if let a = cleanAuthor?.lowercased(), !a.isEmpty {
      return a
    }
    return "doc_\(id)"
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

  var compactByline: String {
    let primary = cleanSourceName ?? cleanAuthor ?? "精选"
    if let dur = estimatedDurationText {
      return "\(primary) · \(dur)"
    }
    return primary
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
    let encodedId = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
    var comps = URLComponents()
    comps.scheme = "readerq"
    comps.host = "read"
    comps.path = "/\(encodedId)"
    var q: [URLQueryItem] = [
      URLQueryItem(name: "title", value: String(title.prefix(90)))
    ]
    if let s = cleanSourceName {
      q.append(URLQueryItem(name: "site_name", value: String(s.prefix(40))))
    }
    if let u = sourceUrl, !u.isEmpty {
      q.append(URLQueryItem(name: "source_url", value: u))
    }
    if let loc = location, !loc.isEmpty {
      q.append(URLQueryItem(name: "location", value: loc))
    }
    if let cat = category, !cat.isEmpty {
      q.append(URLQueryItem(name: "category", value: cat))
    }
    comps.queryItems = q
    return comps.url ?? URL(string: "readerq://read/\(encodedId)") ?? URL(string: "readerq://home")!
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
    theme: "sepia",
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
        summary: "围绕共享环境、硬边界权限与验证闭环的深度剖析，审视智能体协作的真实边界。"
      ),
      NewspaperArticleItem(
        id: "sample_2",
        title: "AI 让什么变便宜，又让谁受益？Alex Imas 谈智能体与需求弹性",
        author: "Turing Post",
        siteName: "turingpost.com",
        readingTime: "6 mins",
        readingProgress: 0.38,
        location: "later",
        highlightsCount: 3,
        summary: "定制软件成本骤降后，过去舍不得做的内部工具与新增需求弹性将重塑行业分工。"
      ),
    ],
    latestItems: [
      NewspaperArticleItem(
        id: "sample_3",
        title: "文明为什么需要一代代重新解释？读 Joseph Heath 论制度与信任",
        author: "Joseph Heath",
        siteName: "substack.com",
        readingTime: "5 mins",
        summary: "规则并非不言自明的教条，每一代人都必须重新理解契约背后的合作逻辑。"
      ),
      NewspaperArticleItem(
        id: "sample_4",
        title: "把默认权拿回来：读 Vitalik 的数字极简与注意力主权实验",
        author: "Vitalik",
        siteName: "vitalik.eth.limo",
        readingTime: "3 mins"
      ),
      NewspaperArticleItem(
        id: "sample_5",
        title: "资深工程师为何也会用错 AI：从软件流水线转向设计与验证",
        author: "Wisereads",
        siteName: "youtube.com",
        readingTime: "4 mins"
      ),
      NewspaperArticleItem(
        id: "sample_6",
        title: "批判性思维为什么难教：从通用技巧回归深层领域知识结构",
        author: "Willingham",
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
      NewspaperArticleItem(
        id: "sample_8",
        title: "在本地构建决策引擎：用单 Token 概率校准实现极速推理",
        author: "Towards Dev",
        siteName: "towardsdev.com",
        readingTime: "4 mins"
      ),
    ]
  )
}

// MARK: - Curated Museum Masterpiece Plates (NYT Book Review Pure Engraving Aesthetic)

struct MasterpiecePlate {
  let assetName: String
  let credit: String
  let epigraph: String

  static let all: [MasterpiecePlate] = [
    MasterpiecePlate(
      assetName: "plate_hokusai_wave",
      credit: "葛饰北斋《神奈川冲浪里》· 约 1831",
      epigraph: "时代浪潮翻涌而起，唯有审慎的判断与远见如远方山岳般笃定。"
    ),
    MasterpiecePlate(
      assetName: "plate_friedrich_wanderer",
      credit: "弗里德里希《雾海上的旅人》· 约 1818",
      epigraph: "伫立于群峰之巅俯瞰迷雾云海，独立的深思始终是穿透喧嚣的起点。"
    ),
    MasterpiecePlate(
      assetName: "plate_monet_sunrise",
      credit: "克劳德·莫奈《印象·日出》· 1872",
      epigraph: "晨雾笼罩的港口之上，新范式的微光正在水面洒下第一缕碎金。"
    ),
    MasterpiecePlate(
      assetName: "plate_seurat_grandejatte",
      credit: "乔治·修拉《大碗岛的星期天下午》· 1884",
      epigraph: "无数细微个体与精密规则彼此交织，共同构筑起现代协作的秩序。"
    ),
    MasterpiecePlate(
      assetName: "plate_vermeer_milkmaid",
      credit: "约翰内斯·维米尔《倒牛奶的女仆》· 约 1658",
      epigraph: "晨光静静倾泻于案头，真正的技艺往往藏在日复一日的专注与打磨之中。"
    ),
    MasterpiecePlate(
      assetName: "plate_vangogh_starrynight",
      credit: "文森特·梵高《星月夜》· 1889",
      epigraph: "深邃夜幕下流转的星云与灯火，映照着人类对未知边界不息的探索。"
    ),
    MasterpiecePlate(
      assetName: "plate_vermeer_pearl",
      credit: "约翰内斯·维米尔《戴珍珠耳环的少女》· 约 1665",
      epigraph: "删繁就简之后的一点微光，往往比冗杂的表象更能直抵问题本质。"
    ),
    MasterpiecePlate(
      assetName: "plate_monet_waterlilies",
      credit: "克劳德·莫奈《睡莲》· 1906",
      epigraph: "于信息洪流之外留出一方静谧池塘，让阅读重回从容深潜的节奏。"
    ),
  ]

  /// Matches the lead article's theme & keywords to the most fitting museum masterpiece plate.
  static func select(for item: NewspaperArticleItem) -> MasterpiecePlate {
    let hay = "\(item.title) \(item.summary ?? "") \(item.siteName ?? "")".lowercased()

    if hay.contains("ai") || hay.contains("智能") || hay.contains("模型") ||
       hay.contains("浪潮") || hay.contains("llm") || hay.contains("算力") ||
       hay.contains("agent") || hay.contains("deepseek") || hay.contains("gpt") {
      // Alternate deterministically between Hokusai's Wave and Van Gogh's Starry Night for AI/tech leads
      let hash = item.id.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
      return (abs(hash) % 2 == 0) ? all[0] : all[5]
    }
    if hay.contains("组织") || hay.contains("公司") || hay.contains("社会") ||
       hay.contains("制度") || hay.contains("文明") || hay.contains("团队") ||
       hay.contains("经济") || hay.contains("商业") || hay.contains("市场") {
      return all[3] // Seurat — La Grande Jatte
    }
    if hay.contains("思考") || hay.contains("批判") || hay.contains("哲学") ||
       hay.contains("极简") || hay.contains("科学") || hay.contains("安全") ||
       hay.contains("独立") || hay.contains("边界") {
      return all[1] // Friedrich — Wanderer above the Sea of Fog
    }
    if hay.contains("工程") || hay.contains("代码") || hay.contains("设计") ||
       hay.contains("构建") || hay.contains("写作") || hay.contains("软件") {
      return all[4] // Vermeer — The Milkmaid (Craftsmanship)
    }
    if hay.contains("新") || hay.contains("未来") || hay.contains("突破") || hay.contains("趋势") {
      return all[2] // Monet — Impression, Sunrise
    }

    let hash = item.id.unicodeScalars.reduce(0) { ($0 &* 33) &+ Int($1.value) }
    return all[abs(hash) % all.count]
  }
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
  let quoteTintBg: Color
  let isDark: Bool

  static func of(_ themeId: String) -> NewspaperPalette {
    switch themeId.lowercased() {
    case "sepia":
      return NewspaperPalette(
        paperBg: Color(red: 0.957, green: 0.925, blue: 0.847),     // #F4ECD8
        primaryInk: Color(red: 0.165, green: 0.125, blue: 0.090),  // #2A2017
        secondaryInk: Color(red: 0.349, green: 0.282, blue: 0.220),
        mutedInk: Color(red: 0.506, green: 0.431, blue: 0.353),
        ruleStrong: Color(red: 0.165, green: 0.125, blue: 0.090).opacity(0.86),
        ruleSubtle: Color(red: 0.165, green: 0.125, blue: 0.090).opacity(0.19),
        accentInk: Color(red: 0.549, green: 0.290, blue: 0.153),   // #8C4A27
        quoteTintBg: Color(red: 0.914, green: 0.871, blue: 0.776).opacity(0.65),
        isDark: false
      )
    case "zen":
      return NewspaperPalette(
        paperBg: Color(red: 0.933, green: 0.953, blue: 0.925),     // #EEF3EC
        primaryInk: Color(red: 0.106, green: 0.157, blue: 0.129),  // #1B2821
        secondaryInk: Color(red: 0.271, green: 0.345, blue: 0.302),
        mutedInk: Color(red: 0.427, green: 0.502, blue: 0.459),
        ruleStrong: Color(red: 0.106, green: 0.157, blue: 0.129).opacity(0.84),
        ruleSubtle: Color(red: 0.106, green: 0.157, blue: 0.129).opacity(0.18),
        accentInk: Color(red: 0.180, green: 0.420, blue: 0.306),   // #2E6B4E
        quoteTintBg: Color(red: 0.875, green: 0.910, blue: 0.867).opacity(0.68),
        isDark: false
      )
    case "dark":
      return NewspaperPalette(
        paperBg: Color(red: 0.086, green: 0.086, blue: 0.082),     // #161615
        primaryInk: Color(red: 0.937, green: 0.925, blue: 0.902),  // #EFECE6
        secondaryInk: Color(red: 0.718, green: 0.698, blue: 0.659),
        mutedInk: Color(red: 0.502, green: 0.486, blue: 0.455),
        ruleStrong: Color(red: 0.937, green: 0.925, blue: 0.902).opacity(0.78),
        ruleSubtle: Color(red: 0.937, green: 0.925, blue: 0.902).opacity(0.17),
        accentInk: Color(red: 0.831, green: 0.584, blue: 0.416),   // #D4956A
        quoteTintBg: Color(red: 0.145, green: 0.145, blue: 0.137).opacity(0.85),
        isDark: true
      )
    default: // "light" classic NYT warm newsprint
      return NewspaperPalette(
        paperBg: Color(red: 0.980, green: 0.973, blue: 0.957),     // #FAF8F4
        primaryInk: Color(red: 0.078, green: 0.078, blue: 0.075),  // #141413
        secondaryInk: Color(red: 0.290, green: 0.278, blue: 0.255),
        mutedInk: Color(red: 0.463, green: 0.443, blue: 0.408),
        ruleStrong: Color(red: 0.078, green: 0.078, blue: 0.075).opacity(0.88),
        ruleSubtle: Color(red: 0.078, green: 0.078, blue: 0.075).opacity(0.18),
        accentInk: Color(red: 0.545, green: 0.227, blue: 0.169),   // #8B3A2B
        quoteTintBg: Color(red: 0.933, green: 0.922, blue: 0.898).opacity(0.65),
        isDark: false
      )
    }
  }
}

// MARK: - Shared Keychain Storage + Curated Diversity Refresh

enum NewspaperStorage {
  static let keychainService = "ai.qiuyang.readerq.newspaper_widget"
  static let snapshotAccount = "snapshot_v1"

  private static func readKeychainData(
    service: String = keychainService,
    account: String,
    synchronizable: Bool = false
  ) -> Data? {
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
    let theme = (settings["theme"] as? String) ?? "sepia"
    let token = settings["readwise_token"] as? String
    return (theme: theme, token: token)
  }

  static func loadLocalSnapshot() -> NewspaperSnapshot? {
    if let data = readKeychainData(account: snapshotAccount),
       let snap = try? JSONDecoder().decode(NewspaperSnapshot.self, from: data) {
      return applyDiversityFilter(to: snap)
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

  /// Prioritizes Inbox/Later (`new`, `later`, `shortlist`) ahead of RSS `feed`
  /// and caps any single domain/source to at most 2 slots so one RSS feed never monopolizes the front page!
  static func applyDiversityFilter(to snap: NewspaperSnapshot) -> NewspaperSnapshot {
    var sourceCounts: [String: Int] = [:]
    var seenIds = Set<String>()

    var filteredReading: [NewspaperArticleItem] = []
    for r in snap.readingItems {
      if seenIds.insert(r.id).inserted {
        sourceCounts[r.sourceBucketKey, default: 0] += 1
        filteredReading.append(r)
      }
      if filteredReading.count >= 6 { break }
    }

    let sortedCandidates = snap.latestItems.sorted { a, b in
      let aCurated = (a.location == "new" || a.location == "later" || a.location == "shortlist") ? 0 : 1
      let bCurated = (b.location == "new" || b.location == "later" || b.location == "shortlist") ? 0 : 1
      if aCurated != bCurated { return aCurated < bCurated }
      return false
    }

    var filteredLatest: [NewspaperArticleItem] = []
    for cand in sortedCandidates where !seenIds.contains(cand.id) {
      let key = cand.sourceBucketKey
      let cnt = sourceCounts[key, default: 0]
      if cnt < 2 {
        sourceCounts[key] = cnt + 1
        seenIds.insert(cand.id)
        filteredLatest.append(cand)
        if filteredLatest.count >= 12 { break }
      }
    }

    if filteredReading.count + filteredLatest.count < 7 {
      for cand in sortedCandidates where !seenIds.contains(cand.id) {
        seenIds.insert(cand.id)
        filteredLatest.append(cand)
        if filteredLatest.count >= 12 { break }
      }
    }

    var out = snap
    out.readingItems = filteredReading
    out.latestItems = filteredLatest
    return out
  }

  static func refreshFromReadwiseIfNeeded(base: NewspaperSnapshot?) async -> NewspaperSnapshot {
    let current = base ?? NewspaperSnapshot.editorialSample
    let hasRealLocal = base != nil && (!base!.readingItems.isEmpty || !base!.latestItems.isEmpty)
    let nowEpoch = Int64(Date().timeIntervalSince1970)
    let ageSeconds = nowEpoch - current.generatedAtEpoch

    guard let token = current.readwiseToken?.trimmingCharacters(in: .whitespacesAndNewlines),
          !token.isEmpty else {
      return hasRealLocal ? current : (base ?? .editorialSample)
    }

    // Refresh from Readwise V3 if snapshot is older than 15 minutes or empty
    if ageSeconds >= 900 || !hasRealLocal {
      if let refreshed = await fetchCuratedReadwiseItems(token: token, existing: current) {
        let diversified = applyDiversityFilter(to: refreshed)
        saveLocalSnapshot(diversified)
        return diversified
      }
    }

    return current
  }

  private static func fetchReadwisePage(token: String, query: String) async -> [NewspaperArticleItem] {
    guard let url = URL(string: "https://readwise.io/api/v3/list/?\(query)") else {
      return []
    }
    var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5.0)
    req.setValue("Token \(token)", forHTTPHeaderField: "Authorization")

    guard let (data, resp) = try? await URLSession.shared.data(for: req),
          let http = resp as? HTTPURLResponse,
          (200..<300).contains(http.statusCode),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let results = json["results"] as? [[String: Any]] else {
      return []
    }

    var out: [NewspaperArticleItem] = []
    for r in results {
      if r["parent_id"] is String { continue }
      let cat = (r["category"] as? String) ?? "article"
      if cat == "note" || cat == "highlight" { continue }
      let loc = (r["location"] as? String) ?? "new"
      if loc == "archive" || loc == "trash" { continue }
      guard let id = r["id"] as? String, !id.isEmpty,
            let title = r["title"] as? String,
            !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        continue
      }
      let prog = (r["reading_progress"] as? NSNumber)?.doubleValue ?? 0.0
      out.append(
        NewspaperArticleItem(
          id: id,
          title: title,
          author: r["author"] as? String,
          siteName: r["site_name"] as? String,
          sourceUrl: (r["source_url"] as? String) ?? (r["url"] as? String),
          imageUrl: nil,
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
    return out
  }

  private static func fetchCuratedReadwiseItems(
    token: String,
    existing: NewspaperSnapshot
  ) async -> NewspaperSnapshot? {
    // 1. Fetch curated Inbox (`new`) & Later (`later`) first so RSS `feed` floods never bury saved articles!
    async let inboxBatch = fetchReadwisePage(token: token, query: "location=new&page_size=20")
    async let laterBatch = fetchReadwisePage(token: token, query: "location=later&page_size=14")
    let curated = await inboxBatch + laterBatch

    var allRemote = curated
    if allRemote.count < 8 {
      let fallbackFeed = await fetchReadwisePage(token: token, query: "page_size=24")
      allRemote.append(contentsOf: fallbackFeed)
    }
    if allRemote.isEmpty { return nil }

    var seenIds = Set<String>()
    var mergedReading: [NewspaperArticleItem] = []
    for item in (existing.readingItems + allRemote.filter { $0.isReading }) {
      if seenIds.insert(item.id).inserted {
        mergedReading.append(item)
      }
      if mergedReading.count >= 6 { break }
    }

    var mergedLatest: [NewspaperArticleItem] = []
    for item in (curated + existing.latestItems + allRemote) {
      if seenIds.insert(item.id).inserted {
        mergedLatest.append(item)
      }
      if mergedLatest.count >= 16 { break }
    }

    return NewspaperSnapshot(
      generatedAtEpoch: Int64(Date().timeIntervalSince1970),
      theme: existing.theme,
      readwiseToken: existing.readwiseToken,
      inProgressCount: max(mergedReading.count, existing.inProgressCount),
      inboxCount: max(curated.count, existing.inboxCount),
      readingItems: mergedReading,
      latestItems: mergedLatest
    )
  }
}

// MARK: - Timeline Entry & Structured NYT Broadsheet Allocation

struct NewspaperEditionLayout {
  let lead: NewspaperArticleItem?
  let leftFeatures: [NewspaperArticleItem]   // 1~2 rich feature stories (56% left column)
  let rightColumns: [NewspaperArticleItem]   // up to 3 crisp column dispatches (44% right column)
  let bottomBriefs: [NewspaperArticleItem]   // up to 2 side-by-side footer briefings
}

struct NewspaperTimelineEntry: TimelineEntry {
  let date: Date
  let snapshot: NewspaperSnapshot
  let isPlaceholder: Bool

  /// Distributes stories across the 4 asymmetric NYT front-page zones with zero duplication!
  var edition: NewspaperEditionLayout {
    var pool: [NewspaperArticleItem] = []
    var seen = Set<String>()
    for item in (snapshot.readingItems + snapshot.latestItems) {
      if seen.insert(item.id).inserted {
        pool.append(item)
      }
    }
    guard let lead = pool.first else {
      return NewspaperEditionLayout(lead: nil, leftFeatures: [], rightColumns: [], bottomBriefs: [])
    }
    let rest = Array(pool.dropFirst())
    if rest.isEmpty {
      return NewspaperEditionLayout(lead: lead, leftFeatures: [], rightColumns: [], bottomBriefs: [])
    }
    if rest.count == 1 {
      return NewspaperEditionLayout(lead: lead, leftFeatures: [rest[0]], rightColumns: [], bottomBriefs: [])
    }
    if rest.count == 2 {
      return NewspaperEditionLayout(lead: lead, leftFeatures: [rest[0]], rightColumns: [rest[1]], bottomBriefs: [])
    }
    if rest.count == 3 {
      return NewspaperEditionLayout(lead: lead, leftFeatures: [rest[0]], rightColumns: Array(rest[1...2]), bottomBriefs: [])
    }
    if rest.count == 4 {
      return NewspaperEditionLayout(lead: lead, leftFeatures: Array(rest[0...1]), rightColumns: Array(rest[2...3]), bottomBriefs: [])
    }
    // 5+ secondary articles:
    // If Feature #1 has a rich summary snippet, Left takes 2 (1 rich feature + 1 runner-up), Right takes 3, Bottom takes up to 2!
    let leftCount = min(2, rest.count)
    let leftSlice = Array(rest.prefix(leftCount))
    let afterLeft = Array(rest.dropFirst(leftCount))
    let rightCount = min(3, afterLeft.count)
    let rightSlice = Array(afterLeft.prefix(rightCount))
    let bottomSlice = Array(afterLeft.dropFirst(rightCount).prefix(2))
    return NewspaperEditionLayout(
      lead: lead,
      leftFeatures: leftSlice,
      rightColumns: rightSlice,
      bottomBriefs: bottomSlice
    )
  }
}

struct NewspaperTimelineProvider: TimelineProvider {
  func placeholder(in context: Context) -> NewspaperTimelineEntry {
    NewspaperTimelineEntry(
      date: Date(),
      snapshot: .editorialSample,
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
    completion(NewspaperTimelineEntry(date: Date(), snapshot: snap, isPlaceholder: false))
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<NewspaperTimelineEntry>) -> Void) {
    Task {
      let local = NewspaperStorage.loadLocalSnapshot()
      let refreshed = await NewspaperStorage.refreshFromReadwiseIfNeeded(base: local)
      let now = Date()
      let entry = NewspaperTimelineEntry(
        date: now,
        snapshot: refreshed,
        isPlaceholder: false
      )
      let nextUpdate = Calendar.current.date(byAdding: .minute, value: 20, to: now)
        ?? now.addingTimeInterval(1200)
      completion(Timeline(entries: [entry], policy: .after(nextUpdate)))
    }
  }
}

// MARK: - Intrinsic-Height Asymmetric Two-Column Broadsheet Layout (Zero GeometryReader Bugs!)

/// Places `[leftColumn, verticalRule, rightColumn]` at an exact ratio (e.g. `56% : 44%`)
/// while sizing vertically to `max(leftHeight, rightHeight)` and stretching `verticalRule` to match!
struct AsymmetricBroadsheetColumns: Layout {
  var leftRatio: CGFloat = 0.56
  var gutterEachSide: CGFloat = 9.0
  var ruleWidth: CGFloat = 0.7

  func sizeThatFits(
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout ()
  ) -> CGSize {
    let totalW = max(120, proposal.width ?? 320)
    guard subviews.count >= 3 else {
      return CGSize(width: totalW, height: 0)
    }
    let contentW = max(80, totalW - gutterEachSide * 2 - ruleWidth)
    let leftW = (contentW * leftRatio).rounded(.down)
    let rightW = max(40, contentW - leftW)

    let leftSize = subviews[0].sizeThatFits(ProposedViewSize(width: leftW, height: proposal.height))
    let rightSize = subviews[2].sizeThatFits(ProposedViewSize(width: rightW, height: proposal.height))
    let maxH = max(leftSize.height, rightSize.height)
    return CGSize(width: totalW, height: maxH)
  }

  func placeSubviews(
    in bounds: CGRect,
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout ()
  ) {
    guard subviews.count >= 3 else { return }
    let contentW = max(80, bounds.width - gutterEachSide * 2 - ruleWidth)
    let leftW = (contentW * leftRatio).rounded(.down)
    let rightW = max(40, contentW - leftW)
    let h = bounds.height

    subviews[0].place(
      at: CGPoint(x: bounds.minX, y: bounds.minY),
      anchor: .topLeading,
      proposal: ProposedViewSize(width: leftW, height: h)
    )
    let ruleX = bounds.minX + leftW + gutterEachSide
    subviews[1].place(
      at: CGPoint(x: ruleX, y: bounds.minY),
      anchor: .topLeading,
      proposal: ProposedViewSize(width: ruleWidth, height: h)
    )
    let rightX = ruleX + ruleWidth + gutterEachSide
    subviews[2].place(
      at: CGPoint(x: rightX, y: bounds.minY),
      anchor: .topLeading,
      proposal: ProposedViewSize(width: rightW, height: h)
    )
  }
}

// MARK: - Editorial NYT Book Review Typography & Engraving Components

struct NewspaperDoubleRule: View {
  let palette: NewspaperPalette
  var thickFirst: Bool = true

  var body: some View {
    VStack(spacing: 1.6) {
      Rectangle()
        .fill(palette.ruleStrong)
        .frame(height: thickFirst ? 1.7 : 0.6)
      Rectangle()
        .fill(palette.ruleStrong)
        .frame(height: thickFirst ? 0.6 : 1.7)
    }
  }
}

/// Pure `Canvas` reading progress bar (zero `GeometryReader` inside `Link`, 100% reliable hit-testing!).
struct EditorialProgressStrip: View {
  let progress: Double
  let palette: NewspaperPalette

  var body: some View {
    Canvas { context, size in
      let fullRect = CGRect(origin: .zero, size: size)
      context.fill(Path(fullRect), with: .color(palette.ruleSubtle))
      let clamped = min(max(progress, 0.0), 1.0)
      let fillW = max(4.0, size.width * clamped)
      let fillRect = CGRect(x: 0, y: 0, width: fillW, height: size.height)
      context.fill(Path(fillRect), with: .color(palette.accentInk))
    }
    .frame(height: 2.4)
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
      VStack(spacing: compact ? 2.5 : 3.5) {
        NewspaperDoubleRule(palette: palette, thickFirst: true)

        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Text("读客日报")
            .font(.system(size: compact ? 19.5 : 24, weight: .black, design: .serif))
            .tracking(compact ? 1.2 : 2.0)
            .foregroundStyle(palette.primaryInk)
          Text("· READERQ")
            .font(.system(size: compact ? 9.0 : 10.0, weight: .bold, design: .serif))
            .tracking(1.4)
            .foregroundStyle(palette.mutedInk)
        }
        .padding(.vertical, compact ? 0.5 : 1.5)

        Rectangle()
          .fill(palette.ruleSubtle)
          .frame(height: 0.6)

        HStack {
          Text(datelineString)
            .font(.system(size: compact ? 9.0 : 10.0, weight: .medium, design: .serif))
            .foregroundStyle(palette.secondaryInk)
          Spacer(minLength: 6)
          Text("在读 \(snapshot.inProgressCount) · 待读 \(snapshot.inboxCount)")
            .font(.system(size: compact ? 9.0 : 10.0, weight: .semibold, design: .serif))
            .foregroundStyle(palette.accentInk)
        }

        Rectangle()
          .fill(palette.ruleStrong)
          .frame(height: 0.9)
      }
      .frame(maxWidth: .infinity)
      .contentShape(Rectangle())
    }
  }
}

/// Framed World Masterpiece Banner Plate + NYT Pull-Quote (`纯粹《纽约时报书评》名画画框 + 导读引语风`)
struct LeadMasterpieceStoryView: View {
  let item: NewspaperArticleItem
  let palette: NewspaperPalette
  let plateHeight: CGFloat
  let titleSize: CGFloat
  let maxTitleLines: Int
  let showPullQuote: Bool

  var body: some View {
    let plate = MasterpiecePlate.select(for: item)
    let pullQuoteText = item.cleanSummarySnippet ?? plate.epigraph

    Link(destination: item.deepLinkURL) {
      VStack(alignment: .leading, spacing: 4.5) {
        // 1. Kicker & Museum Credit Line
        HStack(spacing: 4) {
          Text(item.isReading ? "● 正在阅读 · 已读 \(item.progressPercent)%" : "◆ 头版头条 · 馆藏深读")
            .font(.system(size: 9.5, weight: .bold, design: .serif))
            .tracking(0.4)
            .foregroundStyle(palette.accentInk)
          Spacer(minLength: 4)
          if let hls = item.highlightsCount, hls > 0 {
            Text("\(hls) 处划线")
              .font(.system(size: 9.0, weight: .medium, design: .serif))
              .foregroundStyle(palette.mutedInk)
          } else {
            Text(plate.credit)
              .font(.system(size: 8.5, weight: .regular, design: .serif))
              .lineLimit(1)
              .foregroundStyle(palette.mutedInk)
          }
        }

        // 2. Banner Serif Headline
        Text(item.title)
          .font(.system(size: titleSize, weight: .bold, design: .serif))
          .lineSpacing(1.6)
          .lineLimit(maxTitleLines)
          .multilineTextAlignment(.leading)
          .foregroundStyle(palette.primaryInk)
          .fixedSize(horizontal: false, vertical: true)

        // 3. Double-Mat Framed World Masterpiece Engraving Plate (Zero Ugly Web Thumbnails!)
        ZStack(alignment: .bottomTrailing) {
          Image(plate.assetName)
            .resizable()
            .aspectRatio(contentMode: .fill)
            .frame(maxWidth: .infinity)
            .frame(height: plateHeight)
            .clipped()
            .overlay(
              LinearGradient(
                colors: [
                  Color.black.opacity(palette.isDark ? 0.14 : 0.03),
                  Color.black.opacity(palette.isDark ? 0.34 : 0.16),
                ],
                startPoint: .top,
                endPoint: .bottom
              )
            )
            .overlay(
              Rectangle()
                .stroke(palette.ruleStrong.opacity(0.45), lineWidth: 0.6)
            )
        }
        .padding(2.5)
        .background(palette.paperBg)
        .overlay(
          Rectangle()
            .stroke(palette.ruleStrong.opacity(0.65), lineWidth: 0.8)
        )

        // 4. NYT Book Review Pull-Quote / 导读引语框
        if showPullQuote {
          HStack(alignment: .top, spacing: 6) {
            Rectangle()
              .fill(palette.accentInk)
              .frame(width: 2.0)
            Text("「\(pullQuoteText)」")
              .font(.system(size: 10.5, weight: .regular, design: .serif))
              .italic()
              .lineSpacing(1.4)
              .lineLimit(2)
              .multilineTextAlignment(.leading)
              .foregroundStyle(palette.secondaryInk)
          }
          .padding(.vertical, 3)
          .padding(.horizontal, 5)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(palette.quoteTintBg)
        }

        // 5. Byline & Direct Open Prompt
        HStack(spacing: 6) {
          Text(item.editorialByline)
            .font(.system(size: 9.5, weight: .regular, design: .serif))
            .lineLimit(1)
            .foregroundStyle(palette.mutedInk)
          Spacer(minLength: 4)
          Text("直达正文 ›")
            .font(.system(size: 9.5, weight: .semibold, design: .serif))
            .foregroundStyle(palette.accentInk)
        }

        if item.isReading {
          EditorialProgressStrip(progress: item.clampedProgress, palette: palette)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
  }
}

/// Left Primary Column Feature Story (56% width: larger headline + optional 2-line deck + progress)
struct LeftFeatureStoryBlock: View {
  let item: NewspaperArticleItem
  let palette: NewspaperPalette
  var titleSize: CGFloat = 13.0
  var titleLines: Int = 3
  var showDeck: Bool = true

  var body: some View {
    Link(destination: item.deepLinkURL) {
      VStack(alignment: .leading, spacing: 3) {
        if item.isReading {
          Text("● 续读 \(item.progressPercent)%")
            .font(.system(size: 9.0, weight: .bold, design: .serif))
            .foregroundStyle(palette.accentInk)
        }

        Text(item.title)
          .font(.system(size: titleSize, weight: .bold, design: .serif))
          .lineSpacing(1.4)
          .lineLimit(titleLines)
          .multilineTextAlignment(.leading)
          .foregroundStyle(palette.primaryInk)

        if showDeck, let deck = item.cleanSummarySnippet {
          Text(deck)
            .font(.system(size: 10.2, weight: .regular, design: .serif))
            .lineSpacing(1.3)
            .lineLimit(2)
            .multilineTextAlignment(.leading)
            .foregroundStyle(palette.secondaryInk)
        }

        Text(item.compactByline)
          .font(.system(size: 9.0, weight: .regular, design: .serif))
          .lineLimit(1)
          .foregroundStyle(palette.mutedInk)

        if item.isReading {
          EditorialProgressStrip(progress: item.clampedProgress, palette: palette)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
  }
}

/// Right Secondary Column Compact Story (44% width: crisp 2-line headline + compact source tag)
struct RightColumnDispatchCell: View {
  let item: NewspaperArticleItem
  let palette: NewspaperPalette
  var titleSize: CGFloat = 11.6
  var lineLimit: Int = 2

  var body: some View {
    Link(destination: item.deepLinkURL) {
      VStack(alignment: .leading, spacing: 2.5) {
        Text(item.title)
          .font(.system(size: titleSize, weight: .bold, design: .serif))
          .lineSpacing(1.25)
          .lineLimit(lineLimit)
          .multilineTextAlignment(.leading)
          .foregroundStyle(palette.primaryInk)

        HStack(spacing: 4) {
          if item.isReading {
            Text("在读 \(item.progressPercent)% ·")
              .font(.system(size: 8.8, weight: .bold, design: .serif))
              .foregroundStyle(palette.accentInk)
          }
          Text(item.compactByline)
            .font(.system(size: 8.8, weight: .regular, design: .serif))
            .lineLimit(1)
            .foregroundStyle(palette.mutedInk)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
  }
}

// MARK: - Responsive NYT Broadsheet Editions across All 3 Large Widget Families

struct ReaderQNewspaperWidgetEntryView: View {
  @Environment(\.widgetFamily) private var family
  let entry: NewspaperTimelineEntry

  private var palette: NewspaperPalette {
    NewspaperPalette.of(entry.snapshot.theme)
  }

  var body: some View {
    let fallbackURL = entry.edition.lead?.deepLinkURL ?? URL(string: "readerq://home")!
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
    .widgetURL(fallbackURL)
    .containerBackground(for: .widget) {
      palette.paperBg
    }
  }

  // 1. iOS 27 `systemExtraLargePortrait` (4×6 Full-Screen Asymmetric NYT Front Page):
  //    - Upper: Full-width Masthead + Lead Headline + Framed World Masterpiece Plate + Pull-Quote
  //    - Middle: 56% : 44% Ink-Divided Two Columns (Left Featured w/ Deck, Right 3 Column Dispatches)
  //    - Bottom: Double-Rule Two-Column Side-by-Side Briefings
  private var fullScreenPortraitBroadsheet: some View {
    let ed = entry.edition
    let hasBottom = !ed.bottomBriefs.isEmpty

    return VStack(alignment: .leading, spacing: 6.5) {
      NewspaperMastheadView(
        date: entry.date,
        snapshot: entry.snapshot,
        palette: palette,
        compact: false
      )

      if let lead = ed.lead {
        LeadMasterpieceStoryView(
          item: lead,
          palette: palette,
          plateHeight: hasBottom ? 76 : 88,
          titleSize: 16.8,
          maxTitleLines: 2,
          showPullQuote: true
        )
      } else {
        emptyFrontPagePrompt
      }

      if !ed.leftFeatures.isEmpty && !ed.rightColumns.isEmpty {
        NewspaperDoubleRule(palette: palette, thickFirst: false)

        AsymmetricBroadsheetColumns(leftRatio: 0.56, gutterEachSide: 8.5, ruleWidth: 0.7) {
          // Left 56% Column: 1~2 Rich Feature Stories
          VStack(alignment: .leading, spacing: 6) {
            Text("深度与续读 · FEATURED")
              .font(.system(size: 8.8, weight: .bold, design: .serif))
              .tracking(0.6)
              .foregroundStyle(palette.accentInk)

            ForEach(Array(ed.leftFeatures.enumerated()), id: \.element.id) { idx, item in
              if idx > 0 {
                Rectangle()
                  .fill(palette.ruleSubtle)
                  .frame(height: 0.6)
              }
              LeftFeatureStoryBlock(
                item: item,
                palette: palette,
                titleSize: idx == 0 ? 12.8 : 12.0,
                titleLines: idx == 0 ? 3 : 2,
                showDeck: idx == 0 && ed.leftFeatures.count <= 2
              )
            }
          }

          // Continuous Vertical Ink Column Divider
          Rectangle()
            .fill(palette.ruleStrong.opacity(0.42))

          // Right 44% Column: Up to 3 Crisp Column Dispatches
          VStack(alignment: .leading, spacing: 5.5) {
            Text("新知专栏 · COLUMNS")
              .font(.system(size: 8.8, weight: .bold, design: .serif))
              .tracking(0.6)
              .foregroundStyle(palette.secondaryInk)

            ForEach(Array(ed.rightColumns.enumerated()), id: \.element.id) { idx, item in
              if idx > 0 {
                Rectangle()
                  .fill(palette.ruleSubtle)
                  .frame(height: 0.55)
              }
              RightColumnDispatchCell(
                item: item,
                palette: palette,
                titleSize: 11.4,
                lineLimit: 2
              )
            }
          }
        }
      } else if !ed.leftFeatures.isEmpty {
        NewspaperDoubleRule(palette: palette, thickFirst: false)
        LeftFeatureStoryBlock(
          item: ed.leftFeatures[0],
          palette: palette,
          titleSize: 13.5,
          titleLines: 2,
          showDeck: true
        )
      }

      // Bottom Double-Rule Side-by-Side Briefing Strip
      if ed.bottomBriefs.count == 2 {
        NewspaperDoubleRule(palette: palette, thickFirst: true)

        AsymmetricBroadsheetColumns(leftRatio: 0.50, gutterEachSide: 8.5, ruleWidth: 0.65) {
          RightColumnDispatchCell(
            item: ed.bottomBriefs[0],
            palette: palette,
            titleSize: 11.0,
            lineLimit: 2
          )
          Rectangle()
            .fill(palette.ruleSubtle)
          RightColumnDispatchCell(
            item: ed.bottomBriefs[1],
            palette: palette,
            titleSize: 11.0,
            lineLimit: 2
          )
        }
      } else if let singleBrief = ed.bottomBriefs.first {
        Rectangle()
          .fill(palette.ruleStrong)
          .frame(height: 0.7)
        RightColumnDispatchCell(
          item: singleBrief,
          palette: palette,
          titleSize: 11.4,
          lineLimit: 2
        )
      }

      Spacer(minLength: 0)
    }
    .padding(.horizontal, 2)
    .padding(.vertical, 1)
  }

  // 2. `systemExtraLarge` (6×4 Unfolded `iPhone duo` Inner Screen / iPad Broadsheet Spread)
  private var wideUnfoldedTwoColumnBroadsheet: some View {
    let ed = entry.edition
    let rightPool = Array((ed.leftFeatures.dropFirst() + ed.rightColumns + ed.bottomBriefs).prefix(4))

    return VStack(alignment: .leading, spacing: 6.5) {
      NewspaperMastheadView(
        date: entry.date,
        snapshot: entry.snapshot,
        palette: palette,
        compact: true
      )

      if let lead = ed.lead {
        AsymmetricBroadsheetColumns(leftRatio: 0.55, gutterEachSide: 10, ruleWidth: 0.75) {
          VStack(alignment: .leading, spacing: 6) {
            LeadMasterpieceStoryView(
              item: lead,
              palette: palette,
              plateHeight: ed.leftFeatures.isEmpty ? 96 : 68,
              titleSize: 15.8,
              maxTitleLines: 2,
              showPullQuote: true
            )
            if let second = ed.leftFeatures.first {
              Rectangle()
                .fill(palette.ruleSubtle)
                .frame(height: 0.6)
              RightColumnDispatchCell(
                item: second,
                palette: palette,
                titleSize: 12.0,
                lineLimit: 2
              )
            }
          }

          Rectangle()
            .fill(palette.ruleStrong.opacity(0.45))

          VStack(alignment: .leading, spacing: 5.5) {
            Text("专栏与快讯 · DISPATCHES")
              .font(.system(size: 9.0, weight: .bold, design: .serif))
              .tracking(0.7)
              .foregroundStyle(palette.accentInk)

            ForEach(Array(rightPool.enumerated()), id: \.element.id) { idx, item in
              if idx > 0 {
                Rectangle()
                  .fill(palette.ruleSubtle)
                  .frame(height: 0.55)
              }
              LeftFeatureStoryBlock(
                item: item,
                palette: palette,
                titleSize: 12.0,
                titleLines: 2,
                showDeck: idx == 0
              )
            }
          }
        }
      } else {
        emptyFrontPagePrompt
      }

      Spacer(minLength: 0)
    }
    .padding(.horizontal, 2)
    .padding(.vertical, 1)
  }

  // 3. `systemLarge` (4×4 Standard iPhone Newspaper Edition: Framed Plate Lead + Asymmetric 54%:46% Columns!)
  private var compactLargeBroadsheet: some View {
    let ed = entry.edition
    let secondaryAll = ed.leftFeatures + ed.rightColumns + ed.bottomBriefs

    return VStack(alignment: .leading, spacing: 5.5) {
      NewspaperMastheadView(
        date: entry.date,
        snapshot: entry.snapshot,
        palette: palette,
        compact: true
      )

      if let lead = ed.lead {
        let plate = MasterpiecePlate.select(for: lead)
        Link(destination: lead.deepLinkURL) {
          VStack(alignment: .leading, spacing: 3.5) {
            HStack {
              Text(lead.isReading ? "● 正在阅读 · \(lead.progressPercent)%" : "◆ 头版头条")
                .font(.system(size: 9.0, weight: .bold, design: .serif))
                .foregroundStyle(palette.accentInk)
              Spacer(minLength: 4)
              Text(plate.credit)
                .font(.system(size: 8.0, weight: .regular, design: .serif))
                .lineLimit(1)
                .foregroundStyle(palette.mutedInk)
            }

            HStack(alignment: .top, spacing: 8) {
              VStack(alignment: .leading, spacing: 3) {
                Text(lead.title)
                  .font(.system(size: 13.8, weight: .bold, design: .serif))
                  .lineSpacing(1.25)
                  .lineLimit(3)
                  .multilineTextAlignment(.leading)
                  .foregroundStyle(palette.primaryInk)
                Text(lead.compactByline)
                  .font(.system(size: 8.8, weight: .regular, design: .serif))
                  .lineLimit(1)
                  .foregroundStyle(palette.mutedInk)
              }
              .frame(maxWidth: .infinity, alignment: .leading)

              Image(plate.assetName)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 92, height: 58)
                .clipped()
                .padding(2)
                .background(palette.paperBg)
                .overlay(Rectangle().stroke(palette.ruleStrong.opacity(0.6), lineWidth: 0.7))
            }

            if lead.isReading {
              EditorialProgressStrip(progress: lead.clampedProgress, palette: palette)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
        }

        if secondaryAll.count >= 2 {
          NewspaperDoubleRule(palette: palette, thickFirst: false)

          AsymmetricBroadsheetColumns(leftRatio: 0.54, gutterEachSide: 7.5, ruleWidth: 0.65) {
            LeftFeatureStoryBlock(
              item: secondaryAll[0],
              palette: palette,
              titleSize: 11.8,
              titleLines: 3,
              showDeck: secondaryAll.count == 2
            )

            Rectangle()
              .fill(palette.ruleStrong.opacity(0.4))

            VStack(alignment: .leading, spacing: 4.5) {
              ForEach(Array(secondaryAll.dropFirst().prefix(2).enumerated()), id: \.element.id) { idx, item in
                if idx > 0 {
                  Rectangle()
                    .fill(palette.ruleSubtle)
                    .frame(height: 0.5)
                }
                RightColumnDispatchCell(
                  item: item,
                  palette: palette,
                  titleSize: 11.0,
                  lineLimit: 2
                )
              }
            }
          }
        } else if let onlySecond = secondaryAll.first {
          Rectangle()
            .fill(palette.ruleStrong)
            .frame(height: 0.7)
          LeftFeatureStoryBlock(
            item: onlySecond,
            palette: palette,
            titleSize: 12.0,
            titleLines: 2,
            showDeck: true
          )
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
        Text("轻点打开 ReaderQ 同步您的 Readwise 馆藏，正在阅读与精选收录的文章将自动排印于此头版。")
          .font(.system(size: 12, weight: .regular, design: .serif))
          .lineSpacing(2)
          .foregroundStyle(palette.secondaryInk)
      }
      .padding(.vertical, 12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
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
    .description("《纽约时报书评》名画版画框与不对称多栏排版，汇聚正在阅读与精选文章，轻点即刻直达正文。")
    .supportedFamilies(Self.supportedNewspaperFamilies)
  }
}

@main
struct ReaderQNewspaperWidgetBundle: WidgetBundle {
  var body: some Widget {
    ReaderQNewspaperWidget()
  }
}
