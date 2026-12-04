const Object _metaSentinel = Object();

class DocumentMeta {
  final String id;
  final String? url;
  final String? sourceUrl;
  final String title;
  final String? author;
  final String? source;
  final String category;
  final String location;
  final String? siteName;
  final int wordCount;
  final String? readingTime;
  final String? createdAt;
  final String? updatedAt;
  final String? publishedDate;
  final String? summary;
  final String? notes;
  final String? imageUrl;
  final double readingProgress;
  final String lastActivityAt;
  final String lastHighlightedAt;
  final int highlightsCount;
  final bool hasBody;
  final bool hasBlog;
  final bool hasSubtitles;
  final List<String> tags;

  const DocumentMeta({
    required this.id,
    this.url,
    this.sourceUrl,
    required this.title,
    this.author,
    this.source,
    required this.category,
    required this.location,
    this.siteName,
    required this.wordCount,
    this.readingTime,
    this.createdAt,
    this.updatedAt,
    this.publishedDate,
    this.summary,
    this.notes,
    this.imageUrl,
    required this.readingProgress,
    required this.lastActivityAt,
    this.lastHighlightedAt = '',
    required this.highlightsCount,
    required this.hasBody,
    required this.hasBlog,
    required this.hasSubtitles,
    required this.tags,
  });

  bool get isVideo {
    if (category == 'video' || hasSubtitles) return true;
    final u = (sourceUrl ?? url ?? '').toLowerCase();
    return u.contains('youtube.com/watch') ||
        u.contains('youtu.be/') ||
        u.contains('bilibili.com/video/');
  }

  String get displayDomain {
    final raw = sourceUrl ?? url;
    if (raw == null || raw.isEmpty) return siteName ?? category;
    final uri = Uri.tryParse(raw);
    if (uri == null || uri.host.isEmpty) return siteName ?? category;
    return uri.host.replaceFirst(RegExp(r'^www\.'), '');
  }

  DocumentMeta copyWith({
    String? title,
    Object? author = _metaSentinel,
    Object? summary = _metaSentinel,
    Object? notes = _metaSentinel,
    String? location,
    double? readingProgress,
    String? lastActivityAt,
    String? lastHighlightedAt,
    int? highlightsCount,
    bool? hasBody,
    bool? hasBlog,
    bool? hasSubtitles,
    List<String>? tags,
  }) {
    return DocumentMeta(
      id: id,
      url: url,
      sourceUrl: sourceUrl,
      title: title ?? this.title,
      author: identical(author, _metaSentinel) ? this.author : author as String?,
      source: source,
      category: category,
      location: location ?? this.location,
      siteName: siteName,
      wordCount: wordCount,
      readingTime: readingTime,
      createdAt: createdAt,
      updatedAt: updatedAt,
      publishedDate: publishedDate,
      summary: identical(summary, _metaSentinel)
          ? this.summary
          : summary as String?,
      notes: identical(notes, _metaSentinel) ? this.notes : notes as String?,
      imageUrl: imageUrl,
      readingProgress: readingProgress ?? this.readingProgress,
      lastActivityAt: lastActivityAt ?? this.lastActivityAt,
      lastHighlightedAt: lastHighlightedAt ?? this.lastHighlightedAt,
      highlightsCount: highlightsCount ?? this.highlightsCount,
      hasBody: hasBody ?? this.hasBody,
      hasBlog: hasBlog ?? this.hasBlog,
      hasSubtitles: hasSubtitles ?? this.hasSubtitles,
      tags: tags ?? this.tags,
    );
  }

  factory DocumentMeta.fromJson(Map<String, dynamic> j) {
    return DocumentMeta(
      id: (j['id'] ?? '').toString(),
      url: j['url'] as String?,
      sourceUrl: j['source_url'] as String?,
      title: (j['title'] ?? '无标题文档').toString(),
      author: j['author'] as String?,
      source: j['source'] as String?,
      category: (j['category'] ?? 'article').toString(),
      location: (j['location'] ?? 'new').toString(),
      siteName: j['site_name'] as String?,
      wordCount: (j['word_count'] as num?)?.toInt() ?? 0,
      readingTime: j['reading_time'] as String?,
      createdAt: j['created_at'] as String?,
      updatedAt: j['updated_at'] as String?,
      publishedDate: j['published_date'] as String?,
      summary: j['summary'] as String?,
      notes: j['notes'] as String?,
      imageUrl: j['image_url'] as String?,
      readingProgress: (j['reading_progress'] as num?)?.toDouble() ?? 0.0,
      lastActivityAt: (j['last_activity_at'] ?? '').toString(),
      lastHighlightedAt: (j['last_highlighted_at'] ?? '').toString(),
      highlightsCount: (j['highlights_count'] as num?)?.toInt() ?? 0,
      hasBody: j['has_body'] == true,
      hasBlog: j['has_blog'] == true,
      hasSubtitles: j['has_subtitles'] == true,
      tags: (j['tags'] as List<dynamic>?)?.map((e) => e.toString()).toList() ??
          const [],
    );
  }
}

class InlineSpanModel {
  final String text;
  final bool bold;
  final bool italic;
  final bool code;
  final bool math;
  final String? link;
  final int charStart;
  final int charEnd;

  const InlineSpanModel({
    required this.text,
    required this.bold,
    required this.italic,
    required this.code,
    required this.math,
    this.link,
    required this.charStart,
    required this.charEnd,
  });

  factory InlineSpanModel.fromJson(Map<String, dynamic> j) {
    return InlineSpanModel(
      text: (j['text'] ?? '').toString(),
      bold: j['bold'] == true,
      italic: j['italic'] == true,
      code: j['code'] == true,
      math: j['math'] == true,
      link: j['link'] as String?,
      charStart: (j['char_start'] as num?)?.toInt() ?? 0,
      charEnd: (j['char_end'] as num?)?.toInt() ?? 0,
    );
  }
}

class ArticleBlockModel {
  final String kind;
  final int level;
  final String text;
  final String? language;
  final String code;
  final String latex;
  final String src;
  final String alt;
  final bool ordered;
  final int listIndex;
  final List<String> headers;
  final List<List<String>> rows;
  final int charStart;
  final int charEnd;
  final List<InlineSpanModel> spans;

  const ArticleBlockModel({
    required this.kind,
    this.level = 2,
    this.text = '',
    this.language,
    this.code = '',
    this.latex = '',
    this.src = '',
    this.alt = '',
    this.ordered = false,
    this.listIndex = 1,
    this.headers = const [],
    this.rows = const [],
    this.charStart = 0,
    this.charEnd = 0,
    this.spans = const [],
  });

  String get readableSentence =>
      text.isNotEmpty ? text : (code.isNotEmpty ? code : '');

  factory ArticleBlockModel.fromJson(Map<String, dynamic> j) {
    return ArticleBlockModel(
      kind: (j['kind'] ?? 'paragraph').toString(),
      level: (j['level'] as num?)?.toInt() ?? 2,
      text: (j['text'] ?? '').toString(),
      language: j['language'] as String?,
      code: (j['code'] ?? '').toString(),
      latex: (j['latex'] ?? '').toString(),
      src: (j['src'] ?? '').toString(),
      alt: (j['alt'] ?? '').toString(),
      ordered: j['ordered'] == true,
      listIndex: (j['index'] as num?)?.toInt() ?? 1,
      headers: (j['headers'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      rows: (j['rows'] as List<dynamic>?)
              ?.map((r) =>
                  (r as List<dynamic>).map((c) => c.toString()).toList())
              .toList() ??
          const [],
      charStart: (j['char_start'] as num?)?.toInt() ?? 0,
      charEnd: (j['char_end'] as num?)?.toInt() ?? 0,
      spans: (j['spans'] as List<dynamic>?)
              ?.map((s) =>
                  InlineSpanModel.fromJson(s as Map<String, dynamic>))
              .toList() ??
          const [],
    );
  }
}

class HighlightItem {
  static const String kAiBlogHighlightTag = 'ai_blog';

  final String id;
  final String documentId;
  final String text;
  final String note;
  final String color;
  final int? locationStart;
  final int? locationEnd;
  final String createdAt;
  final List<String> tags;
  final String? documentTitle;
  final String? documentAuthor;
  final String? sourceUrl;
  final double fsrsStability;
  final double fsrsDifficulty;
  final int fsrsReps;

  const HighlightItem({
    required this.id,
    required this.documentId,
    required this.text,
    required this.note,
    required this.color,
    this.locationStart,
    this.locationEnd,
    required this.createdAt,
    required this.tags,
    this.documentTitle,
    this.documentAuthor,
    this.sourceUrl,
    this.fsrsStability = 0,
    this.fsrsDifficulty = 5,
    this.fsrsReps = 0,
  });

  bool get isAiBlogHighlight =>
      tags.any((t) => t.trim().toLowerCase() == kAiBlogHighlightTag);

  List<String> get displayTags => tags
      .where((t) => t.trim().toLowerCase() != kAiBlogHighlightTag)
      .toList();

  List<String> mergeUserTags(List<String> userTags) {
    final cleaned = <String>[];
    for (final raw in userTags) {
      final t = raw.trim();
      if (t.isEmpty || t.toLowerCase() == kAiBlogHighlightTag) continue;
      if (!cleaned.contains(t)) cleaned.add(t);
    }
    if (isAiBlogHighlight) {
      cleaned.add(kAiBlogHighlightTag);
    }
    return cleaned;
  }

  HighlightItem copyWith({
    String? text,
    String? note,
    String? color,
    List<String>? tags,
  }) {
    return HighlightItem(
      id: id,
      documentId: documentId,
      text: text ?? this.text,
      note: note ?? this.note,
      color: color ?? this.color,
      locationStart: locationStart,
      locationEnd: locationEnd,
      createdAt: createdAt,
      tags: tags ?? this.tags,
      documentTitle: documentTitle,
      documentAuthor: documentAuthor,
      sourceUrl: sourceUrl,
      fsrsStability: fsrsStability,
      fsrsDifficulty: fsrsDifficulty,
      fsrsReps: fsrsReps,
    );
  }

  factory HighlightItem.fromJson(Map<String, dynamic> j) {
    return HighlightItem(
      id: (j['id'] ?? '').toString(),
      documentId: (j['document_id'] ?? '').toString(),
      text: (j['text'] ?? '').toString(),
      note: (j['note'] ?? '').toString(),
      color: (j['color'] ?? 'yellow').toString(),
      locationStart: (j['location_start'] as num?)?.toInt(),
      locationEnd: (j['location_end'] as num?)?.toInt(),
      createdAt: (j['created_at'] ?? '').toString(),
      tags: (j['tags'] as List<dynamic>?)?.map((e) => e.toString()).toList() ??
          const [],
      documentTitle: j['document_title'] as String?,
      documentAuthor: j['document_author'] as String?,
      sourceUrl: j['source_url'] as String?,
      fsrsStability: (j['fsrs_stability'] as num?)?.toDouble() ?? 0.0,
      fsrsDifficulty: (j['fsrs_difficulty'] as num?)?.toDouble() ?? 5.0,
      fsrsReps: (j['fsrs_reps'] as num?)?.toInt() ?? 0,
    );
  }
}

class DocumentFull {
  final DocumentMeta meta;
  final String? htmlContent;
  final String? blogMarkdown;
  final String plainText;
  final List<ArticleBlockModel> blocks;
  final List<ArticleBlockModel> blogBlocks;
  final List<HighlightItem> highlights;

  const DocumentFull({
    required this.meta,
    this.htmlContent,
    this.blogMarkdown,
    required this.plainText,
    required this.blocks,
    required this.blogBlocks,
    required this.highlights,
  });

  DocumentFull copyWith({
    DocumentMeta? meta,
    String? blogMarkdown,
    List<ArticleBlockModel>? blogBlocks,
    List<HighlightItem>? highlights,
  }) {
    return DocumentFull(
      meta: meta ?? this.meta,
      htmlContent: htmlContent,
      blogMarkdown: blogMarkdown ?? this.blogMarkdown,
      plainText: plainText,
      blocks: blocks,
      blogBlocks: blogBlocks ?? this.blogBlocks,
      highlights: highlights ?? this.highlights,
    );
  }

  factory DocumentFull.fromJson(Map<String, dynamic> j) {
    return DocumentFull(
      meta: DocumentMeta.fromJson(j['meta'] as Map<String, dynamic>),
      htmlContent: j['html_content'] as String?,
      blogMarkdown: j['blog_markdown'] as String?,
      plainText: (j['plain_text'] ?? '').toString(),
      blocks: (j['blocks'] as List<dynamic>?)
              ?.map(
                  (b) => ArticleBlockModel.fromJson(b as Map<String, dynamic>))
              .toList() ??
          const [],
      blogBlocks: (j['blog_blocks'] as List<dynamic>?)
              ?.map(
                  (b) => ArticleBlockModel.fromJson(b as Map<String, dynamic>))
              .toList() ??
          const [],
      highlights: (j['highlights'] as List<dynamic>?)
              ?.map((h) => HighlightItem.fromJson(h as Map<String, dynamic>))
              .toList() ??
          const [],
    );
  }
}

class TagStat {
  final String key;
  final String name;
  final int documentCount;
  final int highlightCount;
  final int totalCount;
  final String? lastUsedAt;

  const TagStat({
    required this.key,
    required this.name,
    required this.documentCount,
    required this.highlightCount,
    required this.totalCount,
    this.lastUsedAt,
  });

  factory TagStat.fromJson(Map<String, dynamic> j) {
    return TagStat(
      key: (j['key'] ?? '').toString(),
      name: (j['name'] ?? '').toString(),
      documentCount: (j['document_count'] as num?)?.toInt() ?? 0,
      highlightCount: (j['highlight_count'] as num?)?.toInt() ?? 0,
      totalCount: (j['total_count'] as num?)?.toInt() ?? 0,
      lastUsedAt: j['last_used_at'] as String?,
    );
  }
}

class LibraryStats {
  final int totalDocuments;
  final int totalHighlights;
  final int totalTags;
  final int coldStorageBytes;
  final int cachedBodiesCount;
  final int pendingOutboxCount;
  final Map<String, int> byLocation;
  final Map<String, int> byCategory;

  const LibraryStats({
    this.totalDocuments = 0,
    this.totalHighlights = 0,
    this.totalTags = 0,
    this.coldStorageBytes = 0,
    this.cachedBodiesCount = 0,
    this.pendingOutboxCount = 0,
    this.byLocation = const {},
    this.byCategory = const {},
  });

  factory LibraryStats.fromJson(Map<String, dynamic> j) {
    Map<String, int> parseMap(dynamic raw) {
      if (raw is! Map) return const {};
      return raw.map((k, v) => MapEntry(k.toString(), (v as num).toInt()));
    }

    return LibraryStats(
      totalDocuments: (j['total_documents'] as num?)?.toInt() ?? 0,
      totalHighlights: (j['total_highlights'] as num?)?.toInt() ?? 0,
      totalTags: (j['total_tags'] as num?)?.toInt() ?? 0,
      coldStorageBytes: (j['cold_storage_bytes'] as num?)?.toInt() ?? 0,
      cachedBodiesCount: (j['cached_bodies_count'] as num?)?.toInt() ?? 0,
      pendingOutboxCount: (j['pending_outbox_count'] as num?)?.toInt() ?? 0,
      byLocation: parseMap(j['by_location']),
      byCategory: parseMap(j['by_category']),
    );
  }
}

class SubtitleSegment {
  final String id;
  final int index;
  final double startSec;
  final double endSec;
  final String en;
  final String zh;

  const SubtitleSegment({
    required this.id,
    required this.index,
    required this.startSec,
    required this.endSec,
    required this.en,
    required this.zh,
  });

  String get formattedStart {
    final mins = (startSec ~/ 60).toString().padLeft(2, '0');
    final secs = (startSec.toInt() % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  factory SubtitleSegment.fromJson(Map<String, dynamic> j) {
    return SubtitleSegment(
      id: (j['id'] ?? '').toString(),
      index: (j['index'] as num?)?.toInt() ?? 0,
      startSec: (j['start_sec'] as num?)?.toDouble() ?? 0.0,
      endSec: (j['end_sec'] as num?)?.toDouble() ?? 3.0,
      en: (j['en'] ?? '').toString(),
      zh: (j['zh'] ?? '').toString(),
    );
  }
}

class ZenQuestionOption {
  final String id;
  final String label;
  final String subtitle;
  final String? focusTag;
  final String? exploreMode;
  final int? maxMinutes;

  const ZenQuestionOption({
    required this.id,
    required this.label,
    required this.subtitle,
    this.focusTag,
    this.exploreMode,
    this.maxMinutes,
  });

  factory ZenQuestionOption.fromJson(Map<String, dynamic> j) {
    return ZenQuestionOption(
      id: (j['id'] ?? '').toString(),
      label: (j['label'] ?? '').toString(),
      subtitle: (j['subtitle'] ?? '').toString(),
      focusTag: j['focus_tag'] as String?,
      exploreMode: j['explore_mode'] as String?,
      maxMinutes: (j['max_minutes'] as num?)?.toInt(),
    );
  }
}

class ZenQuestion {
  final String id;
  final String title;
  final List<ZenQuestionOption> options;

  const ZenQuestion({
    required this.id,
    required this.title,
    required this.options,
  });

  factory ZenQuestion.fromJson(Map<String, dynamic> j) {
    return ZenQuestion(
      id: (j['id'] ?? '').toString(),
      title: (j['title'] ?? '').toString(),
      options: (j['options'] as List<dynamic>?)
              ?.map((o) =>
                  ZenQuestionOption.fromJson(o as Map<String, dynamic>))
              .toList() ??
          const [],
    );
  }
}

class ZenCard {
  final String cardId;
  final String documentId;
  final String rarity;
  final bool isUnread;
  final bool isInbox;
  final bool isCompleted;
  final int matchPercentage;
  final String reasonTitle;
  final String detailedReason;
  final String zenSummary;
  final List<String> zenBullets;
  final int? userRating;
  final DocumentMeta document;

  const ZenCard({
    required this.cardId,
    required this.documentId,
    required this.rarity,
    required this.isUnread,
    required this.isInbox,
    required this.isCompleted,
    required this.matchPercentage,
    required this.reasonTitle,
    required this.detailedReason,
    required this.zenSummary,
    required this.zenBullets,
    this.userRating,
    required this.document,
  });

  ZenCard copyWith({bool? isCompleted, int? userRating}) {
    return ZenCard(
      cardId: cardId,
      documentId: documentId,
      rarity: rarity,
      isUnread: isUnread,
      isInbox: isInbox,
      isCompleted: isCompleted ?? this.isCompleted,
      matchPercentage: matchPercentage,
      reasonTitle: reasonTitle,
      detailedReason: detailedReason,
      zenSummary: zenSummary,
      zenBullets: zenBullets,
      userRating: userRating ?? this.userRating,
      document: document,
    );
  }

  factory ZenCard.fromJson(Map<String, dynamic> j) {
    return ZenCard(
      cardId: (j['card_id'] ?? '').toString(),
      documentId: (j['document_id'] ?? '').toString(),
      rarity: (j['rarity'] ?? 'R').toString(),
      isUnread: j['is_unread'] == true,
      isInbox: j['is_inbox'] == true,
      isCompleted: j['is_completed'] == true,
      matchPercentage: (j['match_percentage'] as num?)?.toInt() ?? 88,
      reasonTitle: (j['reason_title'] ?? '').toString(),
      detailedReason: (j['detailed_reason'] ?? '').toString(),
      zenSummary: (j['zen_summary'] ?? '').toString(),
      zenBullets: (j['zen_bullets'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      userRating: (j['user_rating'] as num?)?.toInt(),
      document: DocumentMeta.fromJson(j['document'] as Map<String, dynamic>),
    );
  }
}

class ReviewDashboard {
  final String todayDate;
  final int todayReviewedCount;
  final int targetCount;
  final int streakDays;
  final int bestStreak;
  final int totalHighlights;
  final int dueFsrsCount;
  final String source;
  final List<HighlightItem> cards;

  const ReviewDashboard({
    required this.todayDate,
    required this.todayReviewedCount,
    required this.targetCount,
    required this.streakDays,
    required this.bestStreak,
    required this.totalHighlights,
    required this.dueFsrsCount,
    required this.source,
    required this.cards,
  });

  factory ReviewDashboard.fromJson(Map<String, dynamic> j) {
    return ReviewDashboard(
      todayDate: (j['today_date'] ?? '').toString(),
      todayReviewedCount: (j['today_reviewed_count'] as num?)?.toInt() ?? 0,
      targetCount: (j['target_count'] as num?)?.toInt() ?? 15,
      streakDays: (j['streak_days'] as num?)?.toInt() ?? 0,
      bestStreak: (j['best_streak'] as num?)?.toInt() ?? 0,
      totalHighlights: (j['total_highlights'] as num?)?.toInt() ?? 0,
      dueFsrsCount: (j['due_fsrs_count'] as num?)?.toInt() ?? 0,
      source: (j['source'] ?? 'local_fsrs').toString(),
      cards: (j['cards'] as List<dynamic>?)
              ?.map((c) => HighlightItem.fromJson(c as Map<String, dynamic>))
              .toList() ??
          const [],
    );
  }
}

class AppSettings {
  final String? readwiseToken;
  final String? openaiApiKey;
  final String openaiBaseUrl;
  final String openaiModel;
  final String? ossRegion;
  final String? ossBucket;
  final String? ossAccessKeyId;
  final String? ossAccessKeySecret;
  final String? ossCustomDomain;
  final String ossPathPrefix;
  final String? youtubeCookie;
  final String? bilibiliCookie;
  final String theme; // light | dark | sepia | zen
  final double fontSize;
  final double lineHeight;
  final double contentWidth;
  final String fontFamily;
  final String docListMode; // full | slim
  final int coldCacheQuotaMb;
  final bool desktopMirrorAllBodies;
  final bool autoAddReaderqTag;
  final int dailyReviewTarget;
  final String ttsProvider; // edge | openai_tts | doubao_tts | system_offline
  final String ttsVoice;
  final double ttsSpeed;
  final bool ttsOpenaiReuseAiConfig;
  final String? ttsOpenaiBaseUrl;
  final String? ttsOpenaiApiKey;
  final String ttsOpenaiModel;
  final String? ttsDoubaoAppId;
  final String? ttsDoubaoAccessToken;
  final String ttsDoubaoResourceId;
  final bool icloudSyncEnabled;
  final String? icloudLastSyncAt;
  final String? icloudLastDevice;
  final int icloudAppliedMs;
  final String wallpaperMode; // daily | fixed | custom | off
  final String wallpaperId;
  final String? wallpaperCustomPath;
  final double wallpaperGlassOpacity;
  final double readerGlassOpacity;
  final int homeFoldedColumns;
  final int homeUnfoldedColumns;
  final bool offlineInbox;
  final bool offlineLater;
  final bool offlineArchive;
  final bool offlineFeed;
  final bool hapticsEnabled;
  final double unfoldedReaderSplitRatio;
  final double unfoldedRssSplitRatio;

  const AppSettings({
    this.readwiseToken,
    this.openaiApiKey,
    this.openaiBaseUrl = 'https://api.openai.com/v1',
    this.openaiModel = 'gpt-4o-mini',
    this.ossRegion,
    this.ossBucket,
    this.ossAccessKeyId,
    this.ossAccessKeySecret,
    this.ossCustomDomain,
    this.ossPathPrefix = 'readerq',
    this.youtubeCookie,
    this.bilibiliCookie,
    this.theme = 'light',
    this.fontSize = 17.0,
    this.lineHeight = 1.75,
    this.contentWidth = 720.0,
    this.fontFamily = 'serif',
    this.docListMode = 'full',
    this.coldCacheQuotaMb = 2048,
    this.desktopMirrorAllBodies = false,
    this.autoAddReaderqTag = false,
    this.dailyReviewTarget = 15,
    this.ttsProvider = 'edge',
    this.ttsVoice = 'zh-CN-XiaoxiaoNeural',
    this.ttsSpeed = 1.0,
    this.ttsOpenaiReuseAiConfig = true,
    this.ttsOpenaiBaseUrl,
    this.ttsOpenaiApiKey,
    this.ttsOpenaiModel = 'gpt-4o-mini-tts',
    this.ttsDoubaoAppId,
    this.ttsDoubaoAccessToken,
    this.ttsDoubaoResourceId = 'seed-tts-2.0',
    this.icloudSyncEnabled = true,
    this.icloudLastSyncAt,
    this.icloudLastDevice,
    this.icloudAppliedMs = 0,
    this.wallpaperMode = 'daily',
    this.wallpaperId = 'vermeer_pearl',
    this.wallpaperCustomPath,
    this.wallpaperGlassOpacity = 0.82,
    this.readerGlassOpacity = 0.85,
    this.homeFoldedColumns = 2,
    this.homeUnfoldedColumns = 3,
    this.offlineInbox = true,
    this.offlineLater = false,
    this.offlineArchive = false,
    this.offlineFeed = false,
    this.hapticsEnabled = true,
    this.unfoldedReaderSplitRatio = 0.36,
    this.unfoldedRssSplitRatio = 0.34,
  });

  bool get isWallpaperEnabled => wallpaperMode != 'off';

  AppSettings copyWith({
    String? theme,
    double? fontSize,
    double? readerGlassOpacity,
    double? unfoldedReaderSplitRatio,
    double? unfoldedRssSplitRatio,
    String? ttsProvider,
    String? ttsVoice,
    double? ttsSpeed,
  }) {
    return AppSettings(
      readwiseToken: readwiseToken,
      openaiApiKey: openaiApiKey,
      openaiBaseUrl: openaiBaseUrl,
      openaiModel: openaiModel,
      ossRegion: ossRegion,
      ossBucket: ossBucket,
      ossAccessKeyId: ossAccessKeyId,
      ossAccessKeySecret: ossAccessKeySecret,
      ossCustomDomain: ossCustomDomain,
      ossPathPrefix: ossPathPrefix,
      youtubeCookie: youtubeCookie,
      bilibiliCookie: bilibiliCookie,
      theme: theme ?? this.theme,
      fontSize: fontSize ?? this.fontSize,
      lineHeight: lineHeight,
      contentWidth: contentWidth,
      fontFamily: fontFamily,
      docListMode: docListMode,
      coldCacheQuotaMb: coldCacheQuotaMb,
      desktopMirrorAllBodies: desktopMirrorAllBodies,
      autoAddReaderqTag: autoAddReaderqTag,
      dailyReviewTarget: dailyReviewTarget,
      ttsProvider: ttsProvider ?? this.ttsProvider,
      ttsVoice: ttsVoice ?? this.ttsVoice,
      ttsSpeed: ttsSpeed ?? this.ttsSpeed,
      ttsOpenaiReuseAiConfig: ttsOpenaiReuseAiConfig,
      ttsOpenaiBaseUrl: ttsOpenaiBaseUrl,
      ttsOpenaiApiKey: ttsOpenaiApiKey,
      ttsOpenaiModel: ttsOpenaiModel,
      ttsDoubaoAppId: ttsDoubaoAppId,
      ttsDoubaoAccessToken: ttsDoubaoAccessToken,
      ttsDoubaoResourceId: ttsDoubaoResourceId,
      icloudSyncEnabled: icloudSyncEnabled,
      icloudLastSyncAt: icloudLastSyncAt,
      icloudLastDevice: icloudLastDevice,
      icloudAppliedMs: icloudAppliedMs,
      wallpaperMode: wallpaperMode,
      wallpaperId: wallpaperId,
      wallpaperCustomPath: wallpaperCustomPath,
      wallpaperGlassOpacity: wallpaperGlassOpacity,
      readerGlassOpacity: readerGlassOpacity ?? this.readerGlassOpacity,
      homeFoldedColumns: homeFoldedColumns,
      homeUnfoldedColumns: homeUnfoldedColumns,
      offlineInbox: offlineInbox,
      offlineLater: offlineLater,
      offlineArchive: offlineArchive,
      offlineFeed: offlineFeed,
      hapticsEnabled: hapticsEnabled,
      unfoldedReaderSplitRatio:
          unfoldedReaderSplitRatio ?? this.unfoldedReaderSplitRatio,
      unfoldedRssSplitRatio:
          unfoldedRssSplitRatio ?? this.unfoldedRssSplitRatio,
    );
  }

  factory AppSettings.fromJson(Map<String, dynamic> j) {
    return AppSettings(
      readwiseToken: j['readwise_token'] as String?,
      openaiApiKey: j['openai_api_key'] as String?,
      openaiBaseUrl:
          (j['openai_base_url'] as String?) ?? 'https://api.openai.com/v1',
      openaiModel: (j['openai_model'] as String?) ?? 'gpt-4o-mini',
      ossRegion: j['oss_region'] as String?,
      ossBucket: j['oss_bucket'] as String?,
      ossAccessKeyId: j['oss_access_key_id'] as String?,
      ossAccessKeySecret: j['oss_access_key_secret'] as String?,
      ossCustomDomain: j['oss_custom_domain'] as String?,
      ossPathPrefix: (j['oss_path_prefix'] as String?) ?? 'readerq',
      youtubeCookie: j['youtube_cookie'] as String?,
      bilibiliCookie: j['bilibili_cookie'] as String?,
      theme: (j['theme'] as String?) ?? 'light',
      fontSize: (j['font_size'] as num?)?.toDouble() ?? 17.0,
      lineHeight: (j['line_height'] as num?)?.toDouble() ?? 1.75,
      contentWidth: (j['content_width'] as num?)?.toDouble() ?? 720.0,
      fontFamily: (j['font_family'] as String?) ?? 'serif',
      docListMode: (j['doc_list_mode'] as String?) ?? 'full',
      coldCacheQuotaMb: (j['cold_cache_quota_mb'] as num?)?.toInt() ?? 2048,
      desktopMirrorAllBodies: j['desktop_mirror_all_bodies'] == true,
      autoAddReaderqTag: j['auto_add_readerq_tag'] == true,
      dailyReviewTarget: (j['daily_review_target'] as num?)?.toInt() ?? 15,
      ttsProvider: () {
        final raw = (j['tts_provider'] as String?)?.trim() ?? '';
        if (raw.isEmpty || raw == 'system') return 'edge';
        return raw;
      }(),
      ttsVoice: () {
        final raw = (j['tts_voice'] as String?)?.trim() ?? '';
        return raw.isEmpty ? 'zh-CN-XiaoxiaoNeural' : raw;
      }(),
      ttsSpeed: (j['tts_speed'] as num?)?.toDouble() ?? 1.0,
      ttsOpenaiReuseAiConfig: j['tts_openai_reuse_ai_config'] != false,
      ttsOpenaiBaseUrl: j['tts_openai_base_url'] as String?,
      ttsOpenaiApiKey: j['tts_openai_api_key'] as String?,
      ttsOpenaiModel:
          (j['tts_openai_model'] as String?) ?? 'gpt-4o-mini-tts',
      ttsDoubaoAppId: j['tts_doubao_app_id'] as String?,
      ttsDoubaoAccessToken: j['tts_doubao_access_token'] as String?,
      ttsDoubaoResourceId:
          (j['tts_doubao_resource_id'] as String?) ?? 'seed-tts-2.0',
      icloudSyncEnabled: j['icloud_sync_enabled'] != false,
      icloudLastSyncAt: j['icloud_last_sync_at'] as String?,
      icloudLastDevice: j['icloud_last_device'] as String?,
      icloudAppliedMs: (j['icloud_applied_ms'] as num?)?.toInt() ?? 0,
      wallpaperMode: (j['wallpaper_mode'] as String?) ?? 'daily',
      wallpaperId: (j['wallpaper_id'] as String?) ?? 'vermeer_pearl',
      wallpaperCustomPath: j['wallpaper_custom_path'] as String?,
      wallpaperGlassOpacity:
          ((j['wallpaper_glass_opacity'] as num?)?.toDouble() ?? 0.82)
              .clamp(0.55, 0.96),
      readerGlassOpacity:
          ((j['reader_glass_opacity'] as num?)?.toDouble() ?? 0.85)
              .clamp(0.58, 0.96),
      homeFoldedColumns:
          ((j['home_folded_columns'] as num?)?.toInt() ?? 2).clamp(1, 2),
      homeUnfoldedColumns:
          ((j['home_unfolded_columns'] as num?)?.toInt() ?? 3).clamp(2, 6),
      offlineInbox: j['offline_inbox'] != false,
      offlineLater: j['offline_later'] == true,
      offlineArchive: j['offline_archive'] == true,
      offlineFeed: j['offline_feed'] == true,
      hapticsEnabled: j['haptics_enabled'] != false,
      unfoldedReaderSplitRatio:
          ((j['unfolded_reader_split_ratio'] as num?)?.toDouble() ?? 0.36)
              .clamp(0.16, 0.58),
      unfoldedRssSplitRatio:
          ((j['unfolded_rss_split_ratio'] as num?)?.toDouble() ?? 0.34)
              .clamp(0.16, 0.54),
    );
  }
}

class RssFeedSourceNode {
  final String feedKey;
  final String title;
  final String domain;
  final String groupKey;
  final int totalCount;
  final int unreadCount;
  final String latestActivityAt;
  final String? sampleImageUrl;

  const RssFeedSourceNode({
    required this.feedKey,
    required this.title,
    required this.domain,
    required this.groupKey,
    required this.totalCount,
    required this.unreadCount,
    required this.latestActivityAt,
    this.sampleImageUrl,
  });

  factory RssFeedSourceNode.fromJson(Map<String, dynamic> j) {
    return RssFeedSourceNode(
      feedKey: (j['feed_key'] ?? '').toString(),
      title: (j['title'] ?? '未命名订阅源').toString(),
      domain: (j['domain'] ?? '').toString(),
      groupKey: (j['group_key'] ?? 'blog').toString(),
      totalCount: (j['total_count'] as num?)?.toInt() ?? 0,
      unreadCount: (j['unread_count'] as num?)?.toInt() ?? 0,
      latestActivityAt: (j['latest_activity_at'] ?? '').toString(),
      sampleImageUrl: j['sample_image_url'] as String?,
    );
  }
}

class RssFeedGroupNode {
  final String groupKey;
  final String label;
  final int totalCount;
  final int unreadCount;
  final int sourceCount;
  final List<RssFeedSourceNode> feeds;

  const RssFeedGroupNode({
    required this.groupKey,
    required this.label,
    required this.totalCount,
    required this.unreadCount,
    required this.sourceCount,
    required this.feeds,
  });

  factory RssFeedGroupNode.fromJson(Map<String, dynamic> j) {
    final rawFeeds = j['feeds'] as List<dynamic>? ?? const [];
    return RssFeedGroupNode(
      groupKey: (j['group_key'] ?? 'blog').toString(),
      label: (j['label'] ?? '媒体专栏与博客').toString(),
      totalCount: (j['total_count'] as num?)?.toInt() ?? 0,
      unreadCount: (j['unread_count'] as num?)?.toInt() ?? 0,
      sourceCount: (j['source_count'] as num?)?.toInt() ?? rawFeeds.length,
      feeds: rawFeeds
          .map((e) => RssFeedSourceNode.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

class RssDirectoryTree {
  final int totalArticles;
  final int totalUnread;
  final int totalSources;
  final bool hasMoreCloudHistory;
  final List<RssFeedGroupNode> groups;

  const RssDirectoryTree({
    this.totalArticles = 0,
    this.totalUnread = 0,
    this.totalSources = 0,
    this.hasMoreCloudHistory = true,
    this.groups = const [],
  });

  factory RssDirectoryTree.fromJson(Map<String, dynamic> j) {
    final rawGroups = j['groups'] as List<dynamic>? ?? const [];
    return RssDirectoryTree(
      totalArticles: (j['total_articles'] as num?)?.toInt() ?? 0,
      totalUnread: (j['total_unread'] as num?)?.toInt() ?? 0,
      totalSources: (j['total_sources'] as num?)?.toInt() ?? 0,
      hasMoreCloudHistory: j['has_more_cloud_history'] != false,
      groups: rawGroups
          .map((e) => RssFeedGroupNode.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}
