import 'dart:convert';

const Object _metaSentinel = Object();

/// Canonical action IDs for the customizable reader top toolbar (pinned from `ReadingMoreGridSheet`).
/// Stored locally per-client in SQLite (`pinned_reader_actions`) and never synced across devices.
abstract final class ReaderTopBarActionIds {
  static const String viewReader = 'view_reader';
  static const String viewBlog = 'view_blog';
  static const String viewWeb = 'view_web';
  static const String tts = 'tts';
  static const String picker = 'picker';
  static const String cleanNoise = 'clean_noise';
  static const String notebook = 'notebook';
  static const String workLens = 'work_lens';
  static const String visualStudio = 'visual_studio';
  static const String articleQuest = 'article_quest';
  static const String archive = 'archive';
  static const String later = 'later';
  static const String tags = 'tags';
  static const String sync = 'sync';
  // Desktop wide-toolbar native extras
  static const String typography = 'typography';
  static const String inbox = 'inbox';
  static const String openExternal = 'open_external';

  static const Set<String> allValidIds = {
    viewReader,
    viewBlog,
    viewWeb,
    tts,
    picker,
    cleanNoise,
    notebook,
    workLens,
    visualStudio,
    articleQuest,
    archive,
    later,
    tags,
    sync,
    typography,
    inbox,
    openExternal,
  };

  /// iPhone duo / compact phone default: strictly 3 high-frequency actions that fit in 1 row
  /// without horizontal scrolling (原文精读 / AI 深度博客 / 朗读).
  static const List<String> compactDefaults = [
    viewReader,
    viewBlog,
    tts,
  ];

  /// Desktop / wide tablet default: preserves the rich desktop bar while letting each client
  /// customize pins independently via the `⋯` More menu.
  static const List<String> wideDefaults = [
    viewReader,
    viewBlog,
    viewWeb,
    picker,
    cleanNoise,
    typography,
    tts,
    inbox,
    later,
    archive,
    openExternal,
    notebook,
  ];

  static List<String>? parseStoredJson(Object? raw) {
    if (raw == null) return null;
    if (raw is List) {
      final seen = <String>{};
      final out = <String>[];
      for (final item in raw) {
        final id = item.toString().trim();
        if (allValidIds.contains(id) && seen.add(id)) {
          out.add(id);
        }
      }
      return List.unmodifiable(out);
    }
    final str = raw.toString().trim();
    if (str.isEmpty) return null;
    try {
      final decoded = jsonDecode(str);
      if (decoded is List) {
        final seen = <String>{};
        final out = <String>[];
        for (final item in decoded) {
          final id = item.toString().trim();
          if (allValidIds.contains(id) && seen.add(id)) {
            out.add(id);
          }
        }
        return List.unmodifiable(out);
      }
    } catch (_) {}
    return null;
  }
}

/// Canonical action IDs for the left-swipe reveal action drawer on article list rows
/// (Companion List, Library List, and RSS Feeds List).
/// Persisted in SQLite (`list_swipe_enabled` / `list_swipe_actions`) and synced across devices.
abstract final class ArticleListSwipeActionIds {
  static const String archive = 'archive';
  static const String trash = 'trash';
  static const String later = 'later';
  static const String inbox = 'inbox';
  static const String tags = 'tags';
  static const String copyLink = 'copy_link';
  static const String openExternal = 'open_external';
  static const String more = 'more';

  static const int maxActionCount = 3;

  static const List<String> allOrderedIds = [
    archive,
    trash,
    more,
    later,
    inbox,
    tags,
    copyLink,
    openExternal,
  ];

  static const Set<String> allValidIds = {
    archive,
    trash,
    later,
    inbox,
    tags,
    copyLink,
    openExternal,
    more,
  };

  static const List<String> defaultActions = [
    archive,
    trash,
    more,
  ];

  static List<String> parseStoredJson(Object? raw) {
    final parsed = _extractRawList(raw);
    if (parsed == null || parsed.isEmpty) {
      return defaultActions;
    }
    final seen = <String>{};
    final out = <String>[];
    for (final item in parsed) {
      final id = item.trim();
      if (allValidIds.contains(id) && seen.add(id)) {
        out.add(id);
        if (out.length >= maxActionCount) break;
      }
    }
    return out.isEmpty ? defaultActions : List<String>.unmodifiable(out);
  }

  static List<String>? _extractRawList(Object? raw) {
    if (raw == null) return null;
    if (raw is List) {
      return raw.map((e) => e.toString()).toList();
    }
    final str = raw.toString().trim();
    if (str.isEmpty) return null;
    try {
      final decoded = jsonDecode(str);
      if (decoded is List) {
        return decoded.map((e) => e.toString()).toList();
      }
    } catch (_) {}
    return null;
  }

  /// Resolves the effective display/execution action IDs for a specific document location,
  /// avoiding redundant actions (e.g. an already-archived item swaps `archive` -> `inbox`;
  /// a trashed item swaps `trash` -> `inbox`), deduplicating cleanly.
  static List<String> resolveForLocation(
    List<String> configured,
    String currentLocation,
  ) {
    final loc = currentLocation.trim().toLowerCase();
    final out = <String>[];
    final seen = <String>{};
    for (final rawId in configured) {
      String effective = rawId;
      if (loc == 'archive' && rawId == archive) {
        effective = inbox;
      } else if (loc == 'trash' && rawId == trash) {
        effective = inbox;
      } else if (loc == 'trash' && rawId == archive) {
        continue;
      } else if (loc == 'new' && rawId == inbox) {
        effective = later;
      } else if (loc == 'later' && rawId == later) {
        effective = inbox;
      }
      if (allValidIds.contains(effective) && seen.add(effective)) {
        out.add(effective);
      }
    }
    return out;
  }
}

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
    Object? imageUrl = _metaSentinel,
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
      imageUrl: identical(imageUrl, _metaSentinel)
          ? this.imageUrl
          : imageUrl as String?,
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
  final bool isCleaned;
  final bool hasCleanCache;
  final int cleanedRemovedCount;
  final bool hasNoiseHint;
  final bool cleanInspected;
  final String? cleanSummaryReason;
  final String? cleanEngineUsed;

  const DocumentFull({
    required this.meta,
    this.htmlContent,
    this.blogMarkdown,
    required this.plainText,
    required this.blocks,
    required this.blogBlocks,
    required this.highlights,
    this.isCleaned = false,
    this.hasCleanCache = false,
    this.cleanedRemovedCount = 0,
    this.hasNoiseHint = false,
    this.cleanInspected = false,
    this.cleanSummaryReason,
    this.cleanEngineUsed,
  });

  bool get isCleanHeuristicFallback =>
      (cleanEngineUsed ?? '').toLowerCase().contains('heuristic');

  DocumentFull copyWith({
    DocumentMeta? meta,
    String? blogMarkdown,
    String? plainText,
    List<ArticleBlockModel>? blocks,
    List<ArticleBlockModel>? blogBlocks,
    List<HighlightItem>? highlights,
    bool? isCleaned,
    bool? hasCleanCache,
    int? cleanedRemovedCount,
    bool? hasNoiseHint,
    bool? cleanInspected,
    String? cleanSummaryReason,
    String? cleanEngineUsed,
  }) {
    return DocumentFull(
      meta: meta ?? this.meta,
      htmlContent: htmlContent,
      blogMarkdown: blogMarkdown ?? this.blogMarkdown,
      plainText: plainText ?? this.plainText,
      blocks: blocks ?? this.blocks,
      blogBlocks: blogBlocks ?? this.blogBlocks,
      highlights: highlights ?? this.highlights,
      isCleaned: isCleaned ?? this.isCleaned,
      hasCleanCache: hasCleanCache ?? this.hasCleanCache,
      cleanedRemovedCount: cleanedRemovedCount ?? this.cleanedRemovedCount,
      hasNoiseHint: hasNoiseHint ?? this.hasNoiseHint,
      cleanInspected: cleanInspected ?? this.cleanInspected,
      cleanSummaryReason: cleanSummaryReason ?? this.cleanSummaryReason,
      cleanEngineUsed: cleanEngineUsed ?? this.cleanEngineUsed,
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
      isCleaned: j['is_cleaned'] == true,
      hasCleanCache: j['has_clean_cache'] == true,
      cleanedRemovedCount: (j['cleaned_removed_count'] as num?)?.toInt() ?? 0,
      hasNoiseHint: j['has_noise_hint'] == true,
      cleanInspected: j['clean_inspected'] == true,
      cleanSummaryReason: j['clean_summary_reason'] as String?,
      cleanEngineUsed: j['clean_engine_used'] as String?,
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
  final String ttsProvider; // edge | openai_tts | doubao_tts | zonos_local | system_offline
  final String ttsVoice;
  final double ttsSpeed;
  final bool ttsOpenaiReuseAiConfig;
  final String? ttsOpenaiBaseUrl;
  final String? ttsOpenaiApiKey;
  final String ttsOpenaiModel;
  final String? ttsDoubaoAppId;
  final String? ttsDoubaoAccessToken;
  final String ttsDoubaoResourceId;
  final String ttsZonosVoice;
  final String? ttsZonosMirrorUrl;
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
  final String agentMode; // auto | codex_only | builtin_only
  final String? codexCliPath;
  final String? codexModel;
  final bool desktopGatewayEnabled;
  final int desktopGatewayPort;
  final String? desktopGatewayToken;
  final String? mobileGatewayUrl;
  final String? tailscaleGatewayUrl;
  final bool ossRelayEnabled;
  final String workWatchDirsJson;
  final bool workScanCodexHistory;
  final bool workUseExternalMcp;
  final int workRefreshIntervalHours;
  final bool workAutoReadingHints;
  final String imageProvider;
  final bool imageReuseAiConfig;
  final String? imageBaseUrl;
  final String? imageApiKey;
  final String imageModel;
  final bool agentAutoVisual;
  final bool autoCleanArticleNoise;
  final List<String>? pinnedReaderActions;
  final bool listSwipeEnabled;
  final List<String> listSwipeActions;
  final bool barkEnabled;
  final String? barkServerUrl;
  final String? barkDeviceKey;
  final String barkGroup;
  final bool barkIsArchive;
  final bool barkNotifyBlogComplete;
  final bool barkNotifyBlogError;
  final bool barkNotifySyncError;
  final bool barkNotifyInMobileForeground;
  final String barkCompleteLevel;
  final String barkCompleteSound;
  final String barkErrorLevel;
  final String barkErrorSound;
  final String? barkIcon;
  final String? barkCustomUrl;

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
    this.ttsZonosVoice = 'Meilin_zh-energetic_F_1',
    this.ttsZonosMirrorUrl,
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
    this.agentMode = 'auto',
    this.codexCliPath,
    this.codexModel,
    this.desktopGatewayEnabled = true,
    this.desktopGatewayPort = 17890,
    this.desktopGatewayToken,
    this.mobileGatewayUrl,
    this.tailscaleGatewayUrl,
    this.ossRelayEnabled = true,
    this.workWatchDirsJson = '[]',
    this.workScanCodexHistory = true,
    this.workUseExternalMcp = true,
    this.workRefreshIntervalHours = 6,
    this.workAutoReadingHints = true,
    this.imageProvider = 'auto',
    this.imageReuseAiConfig = true,
    this.imageBaseUrl,
    this.imageApiKey,
    this.imageModel = 'gpt-image-1',
    this.agentAutoVisual = false,
    this.autoCleanArticleNoise = true,
    this.pinnedReaderActions,
    this.listSwipeEnabled = true,
    this.listSwipeActions = ArticleListSwipeActionIds.defaultActions,
    this.barkEnabled = false,
    this.barkServerUrl,
    this.barkDeviceKey,
    this.barkGroup = 'ReaderQ',
    this.barkIsArchive = true,
    this.barkNotifyBlogComplete = true,
    this.barkNotifyBlogError = true,
    this.barkNotifySyncError = true,
    this.barkNotifyInMobileForeground = false,
    this.barkCompleteLevel = 'active',
    this.barkCompleteSound = 'minuet',
    this.barkErrorLevel = 'timeSensitive',
    this.barkErrorSound = 'alarm',
    this.barkIcon,
    this.barkCustomUrl,
  });

  List<String> resolvePinnedReaderActions({required bool isCompact}) {
    final custom = pinnedReaderActions;
    if (custom != null) return custom;
    return isCompact
        ? ReaderTopBarActionIds.compactDefaults
        : ReaderTopBarActionIds.wideDefaults;
  }

  bool get hasCustomPinnedReaderActions => pinnedReaderActions != null;

  List<String> get workWatchDirs {
    try {
      final raw = workWatchDirsJson.trim();
      if (raw.isEmpty || !raw.startsWith('[')) return const [];
      // Simple JSON string array parse via dart:convert-free fallback or split
      final list = <String>[];
      final reg = RegExp(r'"((?:\\.|[^"\\])*)"');
      for (final m in reg.allMatches(raw)) {
        final s = (m.group(1) ?? '').replaceAll(r'\"', '"').replaceAll(r'\\', '\\').trim();
        if (s.isNotEmpty) list.add(s);
      }
      return list;
    } catch (_) {
      return const [];
    }
  }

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
    String? ttsZonosVoice,
    String? ttsZonosMirrorUrl,
    List<String>? pinnedReaderActions,
    bool clearPinnedReaderActions = false,
    bool? listSwipeEnabled,
    List<String>? listSwipeActions,
    bool? barkEnabled,
    String? barkServerUrl,
    String? barkDeviceKey,
    String? barkGroup,
    bool? barkIsArchive,
    bool? barkNotifyBlogComplete,
    bool? barkNotifyBlogError,
    bool? barkNotifySyncError,
    bool? barkNotifyInMobileForeground,
    String? barkCompleteLevel,
    String? barkCompleteSound,
    String? barkErrorLevel,
    String? barkErrorSound,
    String? barkIcon,
    String? barkCustomUrl,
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
      ttsZonosVoice: ttsZonosVoice ?? this.ttsZonosVoice,
      ttsZonosMirrorUrl: ttsZonosMirrorUrl ?? this.ttsZonosMirrorUrl,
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
      agentMode: agentMode,
      codexCliPath: codexCliPath,
      codexModel: codexModel,
      desktopGatewayEnabled: desktopGatewayEnabled,
      desktopGatewayPort: desktopGatewayPort,
      desktopGatewayToken: desktopGatewayToken,
      mobileGatewayUrl: mobileGatewayUrl,
      tailscaleGatewayUrl: tailscaleGatewayUrl,
      ossRelayEnabled: ossRelayEnabled,
      workWatchDirsJson: workWatchDirsJson,
      workScanCodexHistory: workScanCodexHistory,
      workUseExternalMcp: workUseExternalMcp,
      workRefreshIntervalHours: workRefreshIntervalHours,
      workAutoReadingHints: workAutoReadingHints,
      imageProvider: imageProvider,
      imageReuseAiConfig: imageReuseAiConfig,
      imageBaseUrl: imageBaseUrl,
      imageApiKey: imageApiKey,
      imageModel: imageModel,
      agentAutoVisual: agentAutoVisual,
      autoCleanArticleNoise: autoCleanArticleNoise,
      pinnedReaderActions: clearPinnedReaderActions
          ? null
          : (pinnedReaderActions ?? this.pinnedReaderActions),
      listSwipeEnabled: listSwipeEnabled ?? this.listSwipeEnabled,
      listSwipeActions: listSwipeActions ?? this.listSwipeActions,
      barkEnabled: barkEnabled ?? this.barkEnabled,
      barkServerUrl: barkServerUrl ?? this.barkServerUrl,
      barkDeviceKey: barkDeviceKey ?? this.barkDeviceKey,
      barkGroup: barkGroup ?? this.barkGroup,
      barkIsArchive: barkIsArchive ?? this.barkIsArchive,
      barkNotifyBlogComplete:
          barkNotifyBlogComplete ?? this.barkNotifyBlogComplete,
      barkNotifyBlogError: barkNotifyBlogError ?? this.barkNotifyBlogError,
      barkNotifySyncError: barkNotifySyncError ?? this.barkNotifySyncError,
      barkNotifyInMobileForeground:
          barkNotifyInMobileForeground ?? this.barkNotifyInMobileForeground,
      barkCompleteLevel: barkCompleteLevel ?? this.barkCompleteLevel,
      barkCompleteSound: barkCompleteSound ?? this.barkCompleteSound,
      barkErrorLevel: barkErrorLevel ?? this.barkErrorLevel,
      barkErrorSound: barkErrorSound ?? this.barkErrorSound,
      barkIcon: barkIcon ?? this.barkIcon,
      barkCustomUrl: barkCustomUrl ?? this.barkCustomUrl,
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
      ttsZonosVoice: () {
        final raw = (j['tts_zonos_voice'] as String?)?.trim() ?? '';
        return raw.isEmpty ? 'Meilin_zh-energetic_F_1' : raw;
      }(),
      ttsZonosMirrorUrl: j['tts_zonos_mirror_url'] as String?,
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
      agentMode: (j['agent_mode'] as String?) ?? 'auto',
      codexCliPath: j['codex_cli_path'] as String?,
      codexModel: j['codex_model'] as String?,
      desktopGatewayEnabled: j['desktop_gateway_enabled'] != false,
      desktopGatewayPort:
          (j['desktop_gateway_port'] as num?)?.toInt() ?? 17890,
      desktopGatewayToken: j['desktop_gateway_token'] as String?,
      mobileGatewayUrl: j['mobile_gateway_url'] as String?,
      tailscaleGatewayUrl: j['tailscale_gateway_url'] as String?,
      ossRelayEnabled: j['oss_relay_enabled'] != false,
      workWatchDirsJson: (j['work_watch_dirs_json'] as String?) ?? '[]',
      workScanCodexHistory: j['work_scan_codex_history'] != false,
      workUseExternalMcp: j['work_use_external_mcp'] != false,
      workRefreshIntervalHours:
          (j['work_refresh_interval_hours'] as num?)?.toInt() ?? 6,
      workAutoReadingHints: j['work_auto_reading_hints'] != false,
      imageProvider: (j['image_provider'] as String?) ?? 'auto',
      imageReuseAiConfig: j['image_reuse_ai_config'] != false,
      imageBaseUrl: j['image_base_url'] as String?,
      imageApiKey: j['image_api_key'] as String?,
      imageModel: (j['image_model'] as String?) ?? 'gpt-image-1',
      agentAutoVisual: j['agent_auto_visual'] == true,
      autoCleanArticleNoise: j['auto_clean_article_noise'] != false,
      pinnedReaderActions: ReaderTopBarActionIds.parseStoredJson(
        j['pinned_reader_actions'],
      ),
      listSwipeEnabled: j['list_swipe_enabled'] != false &&
          j['list_swipe_enabled'] != 'false',
      listSwipeActions: ArticleListSwipeActionIds.parseStoredJson(
        j['list_swipe_actions'],
      ),
      barkEnabled: j['bark_enabled'] == true || j['bark_enabled'] == 'true' || j['bark_enabled'] == '1',
      barkServerUrl: j['bark_server_url'] as String?,
      barkDeviceKey: j['bark_device_key'] as String?,
      barkGroup: () {
        final raw = (j['bark_group'] as String?)?.trim() ?? '';
        return raw.isEmpty ? 'ReaderQ' : raw;
      }(),
      barkIsArchive: j['bark_is_archive'] != false &&
          j['bark_is_archive'] != 'false' &&
          j['bark_is_archive'] != '0',
      barkNotifyBlogComplete: j['bark_notify_blog_complete'] != false &&
          j['bark_notify_blog_complete'] != 'false' &&
          j['bark_notify_blog_complete'] != '0',
      barkNotifyBlogError: j['bark_notify_blog_error'] != false &&
          j['bark_notify_blog_error'] != 'false' &&
          j['bark_notify_blog_error'] != '0',
      barkNotifySyncError: j['bark_notify_sync_error'] != false &&
          j['bark_notify_sync_error'] != 'false' &&
          j['bark_notify_sync_error'] != '0',
      barkNotifyInMobileForeground:
          j['bark_notify_in_mobile_foreground'] == true ||
              j['bark_notify_in_mobile_foreground'] == 'true' ||
              j['bark_notify_in_mobile_foreground'] == '1',
      barkCompleteLevel: () {
        final raw = (j['bark_complete_level'] as String?)?.trim() ?? '';
        return raw.isEmpty ? 'active' : raw;
      }(),
      barkCompleteSound: (j['bark_complete_sound'] as String?) ?? 'minuet',
      barkErrorLevel: () {
        final raw = (j['bark_error_level'] as String?)?.trim() ?? '';
        return raw.isEmpty ? 'timeSensitive' : raw;
      }(),
      barkErrorSound: (j['bark_error_sound'] as String?) ?? 'alarm',
      barkIcon: j['bark_icon'] as String?,
      barkCustomUrl: j['bark_custom_url'] as String?,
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

// ============================================================================
// Agentic ReaderQ Domain Models (RAG Citations, Tool Trace, Work Radar, Vision, Quests)
// ============================================================================

class AgentCitationModel {
  final String citeId;
  final String documentId;
  final String documentTitle;
  final String sourceType; // reader | blog | highlight | subtitle | readwise_mcp
  final int? blockIndex;
  final String? highlightId;
  final double? timestampSec;
  final String quote;
  final bool verified;
  final int? charStart;
  final String? sourceUrl;

  const AgentCitationModel({
    required this.citeId,
    required this.documentId,
    required this.documentTitle,
    required this.sourceType,
    this.blockIndex,
    this.highlightId,
    this.timestampSec,
    required this.quote,
    this.verified = true,
    this.charStart,
    this.sourceUrl,
  });

  factory AgentCitationModel.fromJson(Map<String, dynamic> j) {
    return AgentCitationModel(
      citeId: (j['cite_id'] ?? '').toString(),
      documentId: (j['document_id'] ?? '').toString(),
      documentTitle: (j['document_title'] ?? '知识库文档').toString(),
      sourceType: (j['source_type'] ?? 'reader').toString(),
      blockIndex: (j['block_index'] as num?)?.toInt(),
      highlightId: j['highlight_id'] as String?,
      timestampSec: (j['timestamp_sec'] as num?)?.toDouble(),
      quote: (j['quote'] ?? '').toString(),
      verified: j['verified'] != false,
      charStart: (j['char_start'] as num?)?.toInt(),
      sourceUrl: j['source_url'] as String?,
    );
  }
}

class AgentToolStepModel {
  final String stepId;
  final String toolName;
  final String label;
  final String status; // running | done | error
  final String detail;
  final int? durationMs;

  const AgentToolStepModel({
    required this.stepId,
    required this.toolName,
    required this.label,
    required this.status,
    this.detail = '',
    this.durationMs,
  });

  factory AgentToolStepModel.fromJson(Map<String, dynamic> j) {
    return AgentToolStepModel(
      stepId: (j['step_id'] ?? '').toString(),
      toolName: (j['tool_name'] ?? '').toString(),
      label: (j['label'] ?? '').toString(),
      status: (j['status'] ?? 'done').toString(),
      detail: (j['detail'] ?? '').toString(),
      durationMs: (j['duration_ms'] as num?)?.toInt(),
    );
  }
}

class GeneratedAssetModel {
  final String id;
  final String? documentId;
  final String? highlightId;
  final String assetType;
  final String renderFormat; // bitmap | svg
  final String title;
  final String prompt;
  final String? localPath;
  final String? ossUrl;
  final String? svgMarkup;
  final String createdAt;

  const GeneratedAssetModel({
    required this.id,
    this.documentId,
    this.highlightId,
    required this.assetType,
    required this.renderFormat,
    required this.title,
    required this.prompt,
    this.localPath,
    this.ossUrl,
    this.svgMarkup,
    required this.createdAt,
  });

  factory GeneratedAssetModel.fromJson(Map<String, dynamic> j) {
    return GeneratedAssetModel(
      id: (j['id'] ?? '').toString(),
      documentId: j['document_id'] as String?,
      highlightId: j['highlight_id'] as String?,
      assetType: (j['asset_type'] ?? 'diagram').toString(),
      renderFormat: (j['render_format'] ?? 'bitmap').toString(),
      title: (j['title'] ?? '').toString(),
      prompt: (j['prompt'] ?? '').toString(),
      localPath: j['local_path'] as String?,
      ossUrl: j['oss_url'] as String?,
      svgMarkup: j['svg_markup'] as String?,
      createdAt: (j['created_at'] ?? '').toString(),
    );
  }
}

class AgentMessageModel {
  final String id;
  final String sessionId;
  final String role; // user | assistant
  final String content;
  final List<AgentCitationModel> citations;
  final List<AgentToolStepModel> toolSteps;
  final List<GeneratedAssetModel> generatedAssets;
  final String engineUsed;
  final String createdAt;
  final bool isError;

  const AgentMessageModel({
    required this.id,
    required this.sessionId,
    required this.role,
    required this.content,
    this.citations = const [],
    this.toolSteps = const [],
    this.generatedAssets = const [],
    this.engineUsed = '',
    this.createdAt = '',
    this.isError = false,
  });

  factory AgentMessageModel.fromJson(Map<String, dynamic> j) {
    return AgentMessageModel(
      id: (j['id'] ?? '').toString(),
      sessionId: (j['session_id'] ?? '').toString(),
      role: (j['role'] ?? 'assistant').toString(),
      content: (j['content'] ?? '').toString(),
      citations: (j['citations'] as List<dynamic>?)
              ?.map((e) =>
                  AgentCitationModel.fromJson(e as Map<String, dynamic>))
              .toList() ??
          const [],
      toolSteps: (j['tool_steps'] as List<dynamic>?)
              ?.map((e) =>
                  AgentToolStepModel.fromJson(e as Map<String, dynamic>))
              .toList() ??
          const [],
      generatedAssets: (j['generated_assets'] as List<dynamic>?)
              ?.map((e) =>
                  GeneratedAssetModel.fromJson(e as Map<String, dynamic>))
              .toList() ??
          const [],
      engineUsed: (j['engine_used'] ?? '').toString(),
      createdAt: (j['created_at'] ?? '').toString(),
    );
  }
}

class AgentSessionModel {
  final String id;
  final String? boundDocId;
  final String? boundDocTitle;
  final String title;
  final bool pinned;
  final int messageCount;
  final String createdAt;
  final String updatedAt;

  const AgentSessionModel({
    required this.id,
    this.boundDocId,
    this.boundDocTitle,
    required this.title,
    this.pinned = false,
    this.messageCount = 0,
    required this.createdAt,
    required this.updatedAt,
  });

  factory AgentSessionModel.fromJson(Map<String, dynamic> j) {
    return AgentSessionModel(
      id: (j['id'] ?? '').toString(),
      boundDocId: j['bound_doc_id'] as String?,
      boundDocTitle: j['bound_doc_title'] as String?,
      title: (j['title'] ?? '新对话').toString(),
      pinned: j['pinned'] == true,
      messageCount: (j['message_count'] as num?)?.toInt() ?? 0,
      createdAt: (j['created_at'] ?? '').toString(),
      updatedAt: (j['updated_at'] ?? '').toString(),
    );
  }
}

class WorkTopicModel {
  final String id;
  final String title;
  final String description;
  final List<String> keywords;
  final String sourceType; // manual | auto_codex | git_notes | mcp
  final int priority;
  final String status; // active | paused | archived
  final String updatedAt;

  const WorkTopicModel({
    required this.id,
    required this.title,
    required this.description,
    this.keywords = const [],
    this.sourceType = 'manual',
    this.priority = 3,
    this.status = 'active',
    required this.updatedAt,
  });

  factory WorkTopicModel.fromJson(Map<String, dynamic> j) {
    return WorkTopicModel(
      id: (j['id'] ?? '').toString(),
      title: (j['title'] ?? '').toString(),
      description: (j['description'] ?? '').toString(),
      keywords: (j['keywords'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      sourceType: (j['source_type'] ?? 'manual').toString(),
      priority: (j['priority'] as num?)?.toInt() ?? 3,
      status: (j['status'] ?? 'active').toString(),
      updatedAt: (j['updated_at'] ?? '').toString(),
    );
  }
}

class BlockWorkAnnotationModel {
  final int blockIndex;
  final String topicId;
  final String topicTitle;
  final String badgeLabel;
  final String insight;
  final String quoteSnippet;

  const BlockWorkAnnotationModel({
    required this.blockIndex,
    required this.topicId,
    required this.topicTitle,
    required this.badgeLabel,
    required this.insight,
    required this.quoteSnippet,
  });

  factory BlockWorkAnnotationModel.fromJson(Map<String, dynamic> j) {
    return BlockWorkAnnotationModel(
      blockIndex: (j['block_index'] as num?)?.toInt() ?? 0,
      topicId: (j['topic_id'] ?? '').toString(),
      topicTitle: (j['topic_title'] ?? '').toString(),
      badgeLabel: (j['badge_label'] ?? '课题共鸣').toString(),
      insight: (j['insight'] ?? '').toString(),
      quoteSnippet: (j['quote_snippet'] ?? '').toString(),
    );
  }
}

class DocWorkInsightModel {
  final String documentId;
  final String profileHash;
  final int relevanceScore;
  final List<String> matchedTopics;
  final String topSummary;
  final String actionableTakeaway;
  final List<BlockWorkAnnotationModel> blockAnnotations;
  final String updatedAt;

  const DocWorkInsightModel({
    required this.documentId,
    required this.profileHash,
    required this.relevanceScore,
    this.matchedTopics = const [],
    required this.topSummary,
    required this.actionableTakeaway,
    this.blockAnnotations = const [],
    required this.updatedAt,
  });

  factory DocWorkInsightModel.fromJson(Map<String, dynamic> j) {
    return DocWorkInsightModel(
      documentId: (j['document_id'] ?? '').toString(),
      profileHash: (j['profile_hash'] ?? '').toString(),
      relevanceScore: (j['relevance_score'] as num?)?.toInt() ?? 0,
      matchedTopics: (j['matched_topics'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      topSummary: (j['top_summary'] ?? '').toString(),
      actionableTakeaway: (j['actionable_takeaway'] ?? '').toString(),
      blockAnnotations: (j['block_annotations'] as List<dynamic>?)
              ?.map((e) => BlockWorkAnnotationModel.fromJson(
                  e as Map<String, dynamic>))
              .toList() ??
          const [],
      updatedAt: (j['updated_at'] ?? '').toString(),
    );
  }
}

class WorkRecommendationModel {
  final DocumentMeta document;
  final String matchedTopicId;
  final String matchedTopicTitle;
  final int score;
  final String reason;
  final bool isExternalCandidate;
  final String? externalUrl;

  const WorkRecommendationModel({
    required this.document,
    required this.matchedTopicId,
    required this.matchedTopicTitle,
    required this.score,
    required this.reason,
    this.isExternalCandidate = false,
    this.externalUrl,
  });

  factory WorkRecommendationModel.fromJson(Map<String, dynamic> j) {
    return WorkRecommendationModel(
      document:
          DocumentMeta.fromJson((j['document'] as Map<String, dynamic>?) ?? {}),
      matchedTopicId: (j['matched_topic_id'] ?? '').toString(),
      matchedTopicTitle: (j['matched_topic_title'] ?? '').toString(),
      score: (j['score'] as num?)?.toInt() ?? 0,
      reason: (j['reason'] ?? '').toString(),
      isExternalCandidate: j['is_external_candidate'] == true,
      externalUrl: j['external_url'] as String?,
    );
  }
}

class QuestOptionModel {
  final String id;
  final String label;
  final String feedback;

  const QuestOptionModel({
    required this.id,
    required this.label,
    this.feedback = '',
  });

  factory QuestOptionModel.fromJson(Map<String, dynamic> j) {
    return QuestOptionModel(
      id: (j['id'] ?? '').toString(),
      label: (j['label'] ?? '').toString(),
      feedback: (j['feedback'] ?? '').toString(),
    );
  }
}

class QuestQuestionModel {
  final String id;
  final String kind; // single_choice | trap_spotter | sequence_order | boss_feynman
  final String prompt;
  final List<QuestOptionModel> options;
  final String? correctOptionId;
  final List<String> correctOrder;
  final List<String> rubricPoints;
  final String explanation;
  final int? sourceBlockIndex;
  final String sourceQuote;
  final String? relatedTopicTitle;

  const QuestQuestionModel({
    required this.id,
    required this.kind,
    required this.prompt,
    this.options = const [],
    this.correctOptionId,
    this.correctOrder = const [],
    this.rubricPoints = const [],
    required this.explanation,
    this.sourceBlockIndex,
    this.sourceQuote = '',
    this.relatedTopicTitle,
  });

  factory QuestQuestionModel.fromJson(Map<String, dynamic> j) {
    return QuestQuestionModel(
      id: (j['id'] ?? '').toString(),
      kind: (j['kind'] ?? 'single_choice').toString(),
      prompt: (j['prompt'] ?? '').toString(),
      options: (j['options'] as List<dynamic>?)
              ?.map((e) => QuestOptionModel.fromJson(e as Map<String, dynamic>))
              .toList() ??
          const [],
      correctOptionId: j['correct_option_id'] as String?,
      correctOrder: (j['correct_order'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      rubricPoints: (j['rubric_points'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      explanation: (j['explanation'] ?? '').toString(),
      sourceBlockIndex: (j['source_block_index'] as num?)?.toInt(),
      sourceQuote: (j['source_quote'] ?? '').toString(),
      relatedTopicTitle: j['related_topic_title'] as String?,
    );
  }
}

class QuestStageModel {
  final int stageIndex;
  final String title;
  final String subtitle;
  final String stageType;
  final List<QuestQuestionModel> questions;

  const QuestStageModel({
    required this.stageIndex,
    required this.title,
    required this.subtitle,
    required this.stageType,
    required this.questions,
  });

  factory QuestStageModel.fromJson(Map<String, dynamic> j) {
    return QuestStageModel(
      stageIndex: (j['stage_index'] as num?)?.toInt() ?? 0,
      title: (j['title'] ?? '').toString(),
      subtitle: (j['subtitle'] ?? '').toString(),
      stageType: (j['stage_type'] ?? 'icebreaker').toString(),
      questions: (j['questions'] as List<dynamic>?)
              ?.map(
                  (e) => QuestQuestionModel.fromJson(e as Map<String, dynamic>))
              .toList() ??
          const [],
    );
  }
}

class ArticleQuestModel {
  final String id;
  final String documentId;
  final String mode; // native_rpg | codex_html5
  final String title;
  final String loreIntro;
  final List<QuestStageModel> stages;
  final String? sandboxHtml;
  final String? sandboxOssUrl;
  final String? coverImageUrl;
  final String? badgeImageUrl;
  final int bestScore;
  final int maxScore;
  final String? rarityUnlocked;
  final String? completedAt;
  final String updatedAt;

  const ArticleQuestModel({
    required this.id,
    required this.documentId,
    required this.mode,
    required this.title,
    required this.loreIntro,
    this.stages = const [],
    this.sandboxHtml,
    this.sandboxOssUrl,
    this.coverImageUrl,
    this.badgeImageUrl,
    this.bestScore = 0,
    this.maxScore = 100,
    this.rarityUnlocked,
    this.completedAt,
    required this.updatedAt,
  });

  factory ArticleQuestModel.fromJson(Map<String, dynamic> j) {
    return ArticleQuestModel(
      id: (j['id'] ?? '').toString(),
      documentId: (j['document_id'] ?? '').toString(),
      mode: (j['mode'] ?? 'native_rpg').toString(),
      title: (j['title'] ?? '').toString(),
      loreIntro: (j['lore_intro'] ?? '').toString(),
      stages: (j['stages'] as List<dynamic>?)
              ?.map((e) => QuestStageModel.fromJson(e as Map<String, dynamic>))
              .toList() ??
          const [],
      sandboxHtml: j['sandbox_html'] as String?,
      sandboxOssUrl: j['sandbox_oss_url'] as String?,
      coverImageUrl: j['cover_image_url'] as String?,
      badgeImageUrl: j['badge_image_url'] as String?,
      bestScore: (j['best_score'] as num?)?.toInt() ?? 0,
      maxScore: (j['max_score'] as num?)?.toInt() ?? 100,
      rarityUnlocked: j['rarity_unlocked'] as String?,
      completedAt: j['completed_at'] as String?,
      updatedAt: (j['updated_at'] ?? '').toString(),
    );
  }
}
