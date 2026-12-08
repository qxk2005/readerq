import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:readerq_ffi/readerq_ffi.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../models/reader_models.dart';
import '../../services/reader_haptics.dart';
import '../../state/app_providers.dart';
import '../../theme/reader_theme.dart';
import '../agent/work_radar_sheet.dart' show workTopicsVersionProvider;
import '../common/safe_toast.dart';

// =============================================================================
// 1. Formatted Summary (`导读摘要`) Parser & Editorial Renderer
// =============================================================================

enum SummaryBlockKind { paragraph, bullet, caption }

class SummaryBlock {
  final SummaryBlockKind kind;
  final String text;

  const SummaryBlock({required this.kind, required this.text});
}

/// Formats raw Readwise / RSS article summaries into clean, scannable editorial
/// blocks: decodes stray HTML entities, separates standalone parenthetical image
/// captions (e.g. `（OpenRouter LLM 排行榜...）`), preserves bullet lists, and
/// splits long run-on CJK/English walls of text into airy 2-sentence paragraphs.
List<SummaryBlock> formatSummaryBlocks(String raw) {
  var cleaned = raw
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'</p\s*>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'<[^>]+>'), '')
      .trim();

  if (cleaned.isEmpty) return const [];

  // Pull standalone parenthetical figure/chart captions onto their own lines so
  // they do not mash adjacent sentences together.
  cleaned = cleaned.replaceAllMapped(
    RegExp(r'([（(][^（）()\n]{6,64}[）)])'),
    (m) {
      final token = m.group(1)!;
      final inner = token.substring(1, token.length - 1).trim();
      final looksLikeCaption = inner.startsWith('图') ||
          inner.startsWith('Figure') ||
          inner.startsWith('Fig.') ||
          inner.contains('榜单') ||
          inner.contains('排行') ||
          inner.contains('截图') ||
          inner.contains('示意图') ||
          inner.contains('来源：') ||
          inner.contains('来源:') ||
          inner.contains('最新结果') ||
          inner.contains('对比图');
      if (looksLikeCaption) {
        return '\n<<CAPTION>>$inner<</CAPTION>>\n';
      }
      return token;
    },
  );

  final rawLines = cleaned
      .split('\n')
      .map((l) => l.replaceAll(RegExp(r'[ \t]{2,}'), ' ').trim())
      .where((l) => l.isNotEmpty)
      .toList();

  final blocks = <SummaryBlock>[];
  final bulletPrefixRe = RegExp(r'^(?:[-*•·▪︎▸►]|\d{1,2}[.、)）])\s+');
  final captionTagRe = RegExp(r'^<<CAPTION>>(.+)<</CAPTION>>$');

  for (final line in rawLines) {
    final capMatch = captionTagRe.firstMatch(line);
    if (capMatch != null) {
      final capText = capMatch.group(1)!.trim();
      if (capText.isNotEmpty) {
        blocks.add(SummaryBlock(kind: SummaryBlockKind.caption, text: capText));
      }
      continue;
    }

    if (bulletPrefixRe.hasMatch(line)) {
      final body = line.replaceFirst(bulletPrefixRe, '').trim();
      if (body.isNotEmpty) {
        blocks.add(SummaryBlock(kind: SummaryBlockKind.bullet, text: body));
      }
      continue;
    }

    // Split dense run-on paragraphs (> 85 chars with multiple sentences) into
    // breathable 2-sentence editorial paragraphs.
    if (line.length > 85) {
      final sentences = _splitSummarySentences(line);
      if (sentences.length >= 3) {
        final buf = StringBuffer();
        var countInBuf = 0;
        for (final s in sentences) {
          if (buf.isNotEmpty) {
            final needsSpace = _endsWithAsciiWord(buf.toString()) &&
                _startsWithAsciiWord(s);
            if (needsSpace) buf.write(' ');
          }
          buf.write(s);
          countInBuf++;
          if (countInBuf >= 2 || buf.length >= 115) {
            blocks.add(
              SummaryBlock(
                kind: SummaryBlockKind.paragraph,
                text: buf.toString().trim(),
              ),
            );
            buf.clear();
            countInBuf = 0;
          }
        }
        if (buf.isNotEmpty) {
          blocks.add(
            SummaryBlock(
              kind: SummaryBlockKind.paragraph,
              text: buf.toString().trim(),
            ),
          );
        }
        continue;
      }
    }

    blocks.add(SummaryBlock(kind: SummaryBlockKind.paragraph, text: line));
  }

  return blocks;
}

bool _endsWithAsciiWord(String s) {
  if (s.isEmpty) return false;
  final c = s.codeUnitAt(s.length - 1);
  return (c >= 48 && c <= 57) ||
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      c == 46 ||
      c == 33 ||
      c == 63;
}

bool _startsWithAsciiWord(String s) {
  if (s.isEmpty) return false;
  final c = s.codeUnitAt(0);
  return (c >= 48 && c <= 57) ||
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122);
}

List<String> _splitSummarySentences(String text) {
  final out = <String>[];
  final buf = StringBuffer();
  var parenDepth = 0;
  var quoteOpen = false;

  for (var i = 0; i < text.length; i++) {
    final ch = text[i];
    buf.write(ch);

    if (ch == '（' || ch == '(' || ch == '「' || ch == '《') {
      parenDepth++;
    } else if (ch == '）' || ch == ')' || ch == '」' || ch == '》') {
      if (parenDepth > 0) parenDepth--;
    } else if (ch == '“') {
      quoteOpen = true;
    } else if (ch == '”') {
      quoteOpen = false;
    }

    if (parenDepth > 0 || quoteOpen) continue;

    final isCjkEnd = ch == '。' || ch == '！' || ch == '？';
    final isAsciiEnd = (ch == '.' || ch == '!' || ch == '?') &&
        i + 1 < text.length &&
        text[i + 1] == ' ' &&
        !(i > 0 &&
            text.codeUnitAt(i - 1) >= 48 &&
            text.codeUnitAt(i - 1) <= 57);

    if (isCjkEnd || isAsciiEnd) {
      // Absorb trailing closing quotes/brackets immediately after punctuation.
      while (i + 1 < text.length &&
          (text[i + 1] == '”' ||
              text[i + 1] == '」' ||
              text[i + 1] == '"' ||
              text[i + 1] == "'")) {
        i++;
        buf.write(text[i]);
      }
      final s = buf.toString().trim();
      if (s.isNotEmpty) out.add(s);
      buf.clear();
    }
  }
  final tail = buf.toString().trim();
  if (tail.isNotEmpty) out.add(tail);
  return out;
}

/// Editorial card rendering formatted `导读摘要` blocks with clean spacing,
/// bullet hierarchy, and subtle figure-caption treatment.
class FormattedSummaryView extends StatelessWidget {
  final String summary;
  final ReaderPalette palette;
  final bool selectable;
  final int? maxBlocks;
  final double fontSize;

  const FormattedSummaryView({
    super.key,
    required this.summary,
    required this.palette,
    this.selectable = true,
    this.maxBlocks,
    this.fontSize = 13.2,
  });

  @override
  Widget build(BuildContext context) {
    final allBlocks = formatSummaryBlocks(summary);
    if (allBlocks.isEmpty) return const SizedBox.shrink();

    final blocks = maxBlocks != null && allBlocks.length > maxBlocks!
        ? allBlocks.take(maxBlocks!).toList()
        : allBlocks;

    final textStyle = TextStyle(
      fontSize: fontSize,
      height: 1.68,
      letterSpacing: 0.12,
      color: palette.textPrimary,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < blocks.length; i++) ...[
          if (i > 0)
            SizedBox(
              height: blocks[i].kind == SummaryBlockKind.caption ||
                      blocks[i - 1].kind == SummaryBlockKind.caption
                  ? 7
                  : 10,
            ),
          _buildBlock(blocks[i], textStyle),
        ],
      ],
    );
  }

  Widget _buildBlock(SummaryBlock block, TextStyle baseStyle) {
    switch (block.kind) {
      case SummaryBlockKind.caption:
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          decoration: BoxDecoration(
            color: palette.surfaceElevated.withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(7),
            border: Border(
              left: BorderSide(
                color: palette.accent.withValues(alpha: 0.45),
                width: 2.5,
              ),
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2.5, right: 5),
                child: Icon(
                  LucideIcons.image,
                  size: 11.5,
                  color: palette.textMuted,
                ),
              ),
              Expanded(
                child: Text(
                  block.text,
                  style: TextStyle(
                    fontSize: fontSize - 1.4,
                    height: 1.45,
                    color: palette.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        );
      case SummaryBlockKind.bullet:
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 5,
              height: 5,
              margin: const EdgeInsets.only(top: 8.5, right: 8),
              decoration: BoxDecoration(
                color: palette.accent.withValues(alpha: 0.75),
                shape: BoxShape.circle,
              ),
            ),
            Expanded(
              child: selectable
                  ? SelectableText(block.text, style: baseStyle)
                  : Text(block.text, style: baseStyle),
            ),
          ],
        );
      case SummaryBlockKind.paragraph:
        return selectable
            ? SelectableText(block.text, style: baseStyle)
            : Text(
                block.text,
                maxLines: maxBlocks != null ? 3 : null,
                overflow: maxBlocks != null ? TextOverflow.ellipsis : null,
                style: baseStyle,
              );
    }
  }
}

// =============================================================================
// 2. Smart Candidate Tag Recommender (0ms Local + Optional 1-Tap AI)
// =============================================================================

enum SuggestedTagSource {
  highlight,
  workTopic,
  library,
  extracted,
  ai,
}

class SuggestedTagItem {
  final String tag;
  final bool existsInLibrary;
  final SuggestedTagSource source;
  final String reason;
  final int score;

  const SuggestedTagItem({
    required this.tag,
    required this.existsInLibrary,
    required this.source,
    required this.reason,
    required this.score,
  });
}

class TagRecommendationBundle {
  final List<SuggestedTagItem> existingTags;
  final List<SuggestedTagItem> newTags;

  const TagRecommendationBundle({
    required this.existingTags,
    required this.newTags,
  });

  bool get isEmpty => existingTags.isEmpty && newTags.isEmpty;
}

class ArticleTagRecommender {
  static const Set<String> _ignoredTags = {
    'readerq',
    'readwise',
    'rss',
    'feed',
    'article',
    'web',
    'inbox',
    'later',
    'archive',
    'pdf',
    'epub',
    'the',
    'and',
    'for',
    'with',
    'from',
    'this',
    'that',
    'new',
    'preview',
    'update',
    'news',
    'blog',
    'post',
    'http',
    'https',
    'www',
    'com',
    'org',
    'net',
    'html',
    '消息',
    '官方',
    '最新',
    '最近',
    '文章',
    '内容',
    '报告',
    '我们',
    '他们',
    '可以',
    '一个',
    '这个',
    '以及',
    '通过',
    '进行',
    '如何',
    '为什么',
  };

  /// Curated high-signal bilingual concept lexicon for zero-latency new-tag
  /// suggestions when a concept appears clearly in the article but isn't yet
  /// in the user's tag taxonomy.
  static const List<String> _domainConceptLexicon = [
    '开源模型',
    '基座模型',
    '大模型',
    '推理引擎',
    '智能路由',
    '多模型路由',
    'AI编程',
    '编程助手',
    '智能体',
    '记忆系统',
    '强化学习',
    '微调训练',
    '多模态',
    '端侧部署',
    '算力基础设施',
    '基准评测',
    '知识库',
    '工作流',
    '商业模式',
    '产品设计',
    '系统架构',
    '性能优化',
    '网络安全',
    '创业观察',
    '行业深度',
    '深度访谈',
    'OpenRouter',
    'Coding Agent',
    'Harness',
    'Agent',
    'LLM',
    'MoE',
    'RAG',
    'MCP',
    'vLLM',
    'DeepSeek',
    'Claude',
    'OpenAI',
    'Gemini',
    'Kimi',
    'GLM',
    'Qwen',
    'Cursor',
    'Rust',
    'Flutter',
    'Tailscale',
  ];

  static bool _containsTerm(String haystackLower, String term) {
    final needle = term.trim().toLowerCase();
    if (needle.isEmpty) return false;
    final isAsciiOnly = RegExp(r'^[\x00-\x7F]+$').hasMatch(needle);
    if (isAsciiOnly) {
      // Require word boundaries for ASCII terms (so `ai` won't match `daily`).
      final escaped = RegExp.escape(needle);
      return RegExp('(?<![a-z0-9_])$escaped(?![a-z0-9_])')
          .hasMatch(haystackLower);
    }
    return haystackLower.contains(needle);
  }

  static bool _isValidTagCandidate(String raw) {
    final t = raw.trim();
    if (t.length < 2 || t.length > 18) return false;
    if (RegExp(r'^\d+$').hasMatch(t)) return false;
    if (RegExp(r'^\d{1,2}月\d{1,2}日$').hasMatch(t)) return false;
    if (RegExp(r'^\d{4}年').hasMatch(t)) return false;
    if (_ignoredTags.contains(t.toLowerCase())) return false;
    return true;
  }

  /// Zero-latency local intelligent recommendation combining:
  /// 1) Tags already used on highlights in this document;
  /// 2) Matched Work Radar topics & keywords;
  /// 3) Existing library tags (`tagStatsProvider`) matching title/headings/summary/body;
  /// 4) Fresh candidate tags extracted from article headings/title/body not yet in library.
  static TagRecommendationBundle recommendLocal({
    required DocumentFull doc,
    required List<TagStat> libraryTags,
    List<WorkTopicModel> workTopics = const [],
    DocWorkInsightModel? workInsight,
    int maxExisting = 6,
    int maxNew = 5,
  }) {
    final appliedLower =
        doc.meta.tags.map((t) => t.trim().toLowerCase()).toSet();
    final libraryByLower = <String, TagStat>{};
    for (final stat in libraryTags) {
      final clean = stat.name.trim();
      if (clean.isEmpty) continue;
      libraryByLower[clean.toLowerCase()] = stat;
    }

    final titleText = doc.meta.title;
    final summaryText = doc.meta.summary ?? '';
    final headingsText = doc.blocks
        .where((b) => b.kind == 'heading' && b.text.trim().isNotEmpty)
        .map((b) => b.text.trim())
        .join('\n');
    final bodySnippet = doc.plainText.length > 5000
        ? doc.plainText.substring(0, 5000)
        : doc.plainText;

    final titleLower = titleText.toLowerCase();
    final summaryLower = summaryText.toLowerCase();
    final headingsLower = headingsText.toLowerCase();
    final bodyLower = bodySnippet.toLowerCase();
    final fullLower = '$titleLower\n$headingsLower\n$summaryLower\n$bodyLower';

    final bestByLower = <String, SuggestedTagItem>{};

    void upsert({
      required String rawTag,
      required SuggestedTagSource source,
      required String reason,
      required int score,
      bool? forceExistsInLibrary,
    }) {
      var clean = rawTag.trim();
      while (clean.startsWith('#')) {
        clean = clean.substring(1).trim();
      }
      if (!_isValidTagCandidate(clean)) return;
      final key = clean.toLowerCase();
      if (appliedLower.contains(key)) return;

      final libMatch = libraryByLower[key];
      final canonicalName = libMatch?.name.trim() ?? clean;
      final exists = forceExistsInLibrary ?? (libMatch != null);

      final prev = bestByLower[key];
      if (prev == null || score > prev.score) {
        bestByLower[key] = SuggestedTagItem(
          tag: canonicalName,
          existsInLibrary: exists,
          source: source,
          reason: reason,
          score: score,
        );
      }
    }

    // 1. Sub-section / Highlight tags on this article (highest relevance!)
    final hlFreq = <String, int>{};
    final hlOriginal = <String, String>{};
    for (final h in doc.highlights) {
      for (final t in h.displayTags) {
        final clean = t.trim();
        if (clean.isEmpty) continue;
        final k = clean.toLowerCase();
        hlFreq[k] = (hlFreq[k] ?? 0) + 1;
        hlOriginal.putIfAbsent(k, () => clean);
      }
    }
    for (final entry in hlFreq.entries) {
      upsert(
        rawTag: hlOriginal[entry.key]!,
        source: SuggestedTagSource.highlight,
        reason: '本篇划线',
        score: 120 + (entry.value * 8).clamp(0, 24),
        forceExistsInLibrary: true,
      );
    }

    // 2. Work Radar topics & matched work insights
    if (workInsight != null) {
      for (final topicTitle in workInsight.matchedTopics) {
        upsert(
          rawTag: topicTitle,
          source: SuggestedTagSource.workTopic,
          reason: '关联课题',
          score: 108,
        );
      }
    }
    for (final topic in workTopics) {
      if (topic.status != 'active') continue;
      final titleHit = _containsTerm(fullLower, topic.title);
      var kwHits = 0;
      final matchedKws = <String>[];
      for (final kw in topic.keywords) {
        final cleanKw = kw.trim();
        if (cleanKw.length < 2) continue;
        if (_containsTerm(fullLower, cleanKw)) {
          kwHits++;
          matchedKws.add(cleanKw);
        }
      }
      if (titleHit || kwHits >= 1) {
        upsert(
          rawTag: topic.title,
          source: SuggestedTagSource.workTopic,
          reason: '关联课题',
          score: 96 + (titleHit ? 10 : 0) + (kwHits * 4).clamp(0, 12),
        );
        for (final kw in matchedKws.take(2)) {
          if (kw.length <= 10) {
            upsert(
              rawTag: kw,
              source: SuggestedTagSource.workTopic,
              reason: '课题关键词',
              score: 78,
            );
          }
        }
      }
    }

    // 3. Existing library tags matched against article title / headings / summary / body
    for (final stat in libraryTags) {
      final tag = stat.name.trim();
      if (!_isValidTagCandidate(tag)) continue;
      var score = 0;
      if (_containsTerm(titleLower, tag)) score += 52;
      if (_containsTerm(headingsLower, tag)) score += 34;
      if (_containsTerm(summaryLower, tag)) score += 28;
      if (_containsTerm(bodyLower, tag)) score += 16;
      if (score <= 0) continue;

      // Slight boost for established taxonomy tags (cap so rare exact title hits still win)
      final popularityBoost =
          (stat.documentCount + stat.highlightCount).clamp(0, 12).toInt();
      upsert(
        rawTag: tag,
        source: SuggestedTagSource.library,
        reason: '文库已有',
        score: score + popularityBoost,
        forceExistsInLibrary: true,
      );
    }

    // 4. Smartly extracted NEW candidate tags (not yet in library)
    // 4a. Domain concept lexicon hits
    for (final concept in _domainConceptLexicon) {
      var score = 0;
      if (_containsTerm(titleLower, concept)) score += 48;
      if (_containsTerm(headingsLower, concept)) score += 30;
      if (_containsTerm(summaryLower, concept)) score += 24;
      if (_containsTerm(bodyLower, concept)) score += 14;
      if (score >= 24) {
        upsert(
          rawTag: concept,
          source: SuggestedTagSource.extracted,
          reason: '内容提炼',
          score: score,
        );
      }
    }

    // 4b. Explicit emphasized terms in title/headings (`「...」` / `【...】`)
    final bracketRe = RegExp(r'[「【《]([^」】》\n]{2,10})[」】》]');
    for (final m in bracketRe.allMatches('$titleText\n$headingsText')) {
      final term = m.group(1)?.trim() ?? '';
      if (term.isNotEmpty) {
        upsert(
          rawTag: term,
          source: SuggestedTagSource.extracted,
          reason: '标题核心',
          score: 46,
        );
      }
    }

    // 4c. Prominent English / Mixed proper nouns (e.g., `Step 5`, `OpenSea`, `Poolside`)
    final properRe = RegExp(
      r'\b([A-Z][a-zA-Z0-9]{2,15}(?:\s+[0-9]+(?:\.[0-9]+)?)?)\b',
    );
    final properCounts = <String, int>{};
    final properDisplay = <String, String>{};
    for (final m in properRe.allMatches('$titleText $titleText $headingsText $summaryText')) {
      final term = m.group(1)?.trim() ?? '';
      if (term.length < 3 || term.length > 16) continue;
      final k = term.toLowerCase();
      properCounts[k] = (properCounts[k] ?? 0) + 1;
      properDisplay.putIfAbsent(k, () => term);
    }
    for (final entry in properCounts.entries) {
      if (entry.value >= 2) {
        upsert(
          rawTag: properDisplay[entry.key]!,
          source: SuggestedTagSource.extracted,
          reason: '关键词',
          score: 36 + (entry.value * 3).clamp(0, 15),
        );
      }
    }

    final existing = bestByLower.values
        .where((i) => i.existsInLibrary)
        .toList()
      ..sort((a, b) => b.score.compareTo(a.score));

    final fresh = bestByLower.values
        .where((i) => !i.existsInLibrary)
        .toList()
      ..sort((a, b) => b.score.compareTo(a.score));

    return TagRecommendationBundle(
      existingTags: existing.take(maxExisting).toList(),
      newTags: fresh.take(maxNew).toList(),
    );
  }

  /// On-demand 1-tap AI Tag Extraction using user's configured OpenAI-compatible
  /// endpoint, returning both matched existing taxonomy tags and fresh semantic tags.
  static Future<TagRecommendationBundle> recommendWithAi({
    required DocumentFull doc,
    required AppSettings settings,
    required List<TagStat> libraryTags,
    List<WorkTopicModel> workTopics = const [],
  }) async {
    final apiKey = (settings.openaiApiKey ?? '').trim();
    if (apiKey.isEmpty) {
      throw StateError('请先在「设置 → AI 与模型引擎」中配置 API Key');
    }

    var baseUrl = settings.openaiBaseUrl.trim();
    if (baseUrl.isEmpty) baseUrl = 'https://api.openai.com/v1';
    if (baseUrl.endsWith('/')) {
      baseUrl = baseUrl.substring(0, baseUrl.length - 1);
    }
    final endpoint = baseUrl.endsWith('/chat/completions')
        ? baseUrl
        : '$baseUrl/chat/completions';
    final model = settings.openaiModel.trim().isEmpty
        ? 'gpt-4o-mini'
        : settings.openaiModel.trim();

    final existingSample = libraryTags
        .take(40)
        .map((t) => t.name.trim())
        .where((t) => t.isNotEmpty)
        .toList();
    final topicSample = workTopics
        .where((t) => t.status == 'active')
        .take(10)
        .map((t) => '${t.title}(${t.keywords.take(4).join(",")})')
        .toList();
    final hlTags = doc.highlights
        .expand((h) => h.displayTags)
        .toSet()
        .take(12)
        .toList();
    final excerpt = doc.plainText.length > 1800
        ? doc.plainText.substring(0, 1800)
        : doc.plainText;

    final userPrompt = '''
请为下面这篇文章推荐精炼、高质量的中文或英文知识管理标签（每个标签 2~8 个字，不要带 # 号）：
1. existing：从「用户已有标签库」或「用户工作课题」中挑选最匹配的 2~4 个标签（必须原样使用已有名称）。
2. new_tags：提炼 3~5 个文章核心概念的新建议标签（不要与已有标签重复，也不要与本文已打标签重复）。

仅返回严格 JSON，格式如下：
{"existing":["标签1"],"new_tags":["新标签1","新标签2"]}

【文章标题】${doc.meta.title}
【本文已打标签】${doc.meta.tags.join(', ')}
【本篇划线标签】${hlTags.join(', ')}
【用户工作课题】${topicSample.join('；')}
【用户已有标签库】${existingSample.join(', ')}
【摘要】${doc.meta.summary ?? ''}
【正文节选】$excerpt
''';

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.postUrl(Uri.parse(endpoint));
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $apiKey');
      req.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
      req.add(
        utf8.encode(
          jsonEncode({
            'model': model,
            'temperature': 0.2,
            'messages': [
              {
                'role': 'system',
                'content':
                    '你是专业的知识管理与阅读分类助手，只输出严格 JSON，不输出多余解释。',
              },
              {'role': 'user', 'content': userPrompt},
            ],
          }),
        ),
      );

      final resp = await req.close().timeout(const Duration(seconds: 28));
      final body = await resp.transform(utf8.decoder).join();
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw StateError('AI 接口返回 ${resp.statusCode}');
      }

      final decoded = jsonDecode(body) as Map<String, dynamic>;
      final choices = decoded['choices'] as List<dynamic>? ?? const [];
      if (choices.isEmpty) {
        throw StateError('AI 未返回有效候选标签');
      }
      final content = ((choices.first as Map)['message'] as Map?)?['content']
              ?.toString() ??
          '';
      return parseAiTagResponse(
        content: content,
        appliedTags: doc.meta.tags,
        libraryTags: libraryTags,
      );
    } finally {
      client.close(force: true);
    }
  }

  static TagRecommendationBundle parseAiTagResponse({
    required String content,
    required List<String> appliedTags,
    required List<TagStat> libraryTags,
  }) {
    final appliedLower = appliedTags.map((t) => t.trim().toLowerCase()).toSet();
    final libLowerMap = <String, String>{
      for (final s in libraryTags)
        if (s.name.trim().isNotEmpty)
          s.name.trim().toLowerCase(): s.name.trim(),
    };

    var jsonStr = content.trim();
    final fenceMatch =
        RegExp(r'```(?:json)?\s*(\{[\s\S]*?\})\s*```').firstMatch(jsonStr);
    if (fenceMatch != null) {
      jsonStr = fenceMatch.group(1)!;
    } else {
      final start = jsonStr.indexOf('{');
      final end = jsonStr.lastIndexOf('}');
      if (start >= 0 && end > start) {
        jsonStr = jsonStr.substring(start, end + 1);
      }
    }

    final existing = <SuggestedTagItem>[];
    final fresh = <SuggestedTagItem>[];
    final seen = <String>{...appliedLower};

    void addItem(String raw, {required bool preferExisting}) {
      var clean = raw.trim();
      while (clean.startsWith('#')) {
        clean = clean.substring(1).trim();
      }
      if (!_isValidTagCandidate(clean)) return;
      final key = clean.toLowerCase();
      if (!seen.add(key)) return;
      final inLib = libLowerMap.containsKey(key);
      final canonical = libLowerMap[key] ?? clean;
      final item = SuggestedTagItem(
        tag: canonical,
        existsInLibrary: inLib,
        source: SuggestedTagSource.ai,
        reason: inLib ? 'AI 匹配已有' : 'AI 建议新标',
        score: inLib ? 115 : 105,
      );
      if (inLib || (preferExisting && inLib)) {
        existing.add(item);
      } else {
        fresh.add(item);
      }
    }

    try {
      final parsed = jsonDecode(jsonStr) as Map<String, dynamic>;
      final rawExisting = (parsed['existing'] as List?) ?? const [];
      final rawNew = (parsed['new_tags'] as List?) ?? const [];
      for (final e in rawExisting) {
        addItem(e.toString(), preferExisting: true);
      }
      for (final n in rawNew) {
        addItem(n.toString(), preferExisting: false);
      }
    } catch (_) {
      // Fallback: extract comma/newline separated tags if model returned plain text
      for (final part in content.split(RegExp(r'[,，、\n]'))) {
        addItem(part, preferExisting: false);
      }
    }

    return TagRecommendationBundle(
      existingTags: existing.take(5).toList(),
      newTags: fresh.take(5).toList(),
    );
  }
}

// In-memory cache of AI-extracted candidate tags per documentId so switching
// tabs preserves AI recommendations cleanly without re-querying.
final _aiTagSuggestionCache = <String, TagRecommendationBundle>{};

/// Lightweight provider exposing active Work Topics for tag recommendations.
final activeWorkTopicsListProvider =
    FutureProvider<List<WorkTopicModel>>((ref) async {
  ref.watch(workTopicsVersionProvider);
  if (!ReaderQCoreBridge.instance.isInitialized) return const [];
  try {
    final raw = await ReaderQCoreBridge.instance.call(
      'list_work_topics',
      {'active_only': true},
    ) as List<dynamic>;
    return raw
        .whereType<Map>()
        .map((m) => WorkTopicModel.fromJson(m.cast<String, dynamic>()))
        .toList();
  } catch (_) {
    return const [];
  }
});

/// Cached Work Radar insight for a specific document (zero LLM trigger).
final cachedDocWorkInsightProvider =
    FutureProvider.family<DocWorkInsightModel?, String>((ref, docId) async {
  ref.watch(workTopicsVersionProvider);
  if (!ReaderQCoreBridge.instance.isInitialized || docId.isEmpty) return null;
  try {
    final raw = await ReaderQCoreBridge.instance.call(
      'get_doc_work_insights',
      {'document_id': docId},
    ) as Map<String, dynamic>?;
    if (raw == null || raw.isEmpty) return null;
    return DocWorkInsightModel.fromJson(raw);
  } catch (_) {
    return null;
  }
});

/// Visually refined 1-tap candidate tag picker embedded right inside `本文标签`:
/// Shows both existing matching library/highlight/topic tags AND freshly
/// suggested new tags, plus an on-demand `AI 提炼` action.
class ArticleSmartTagSuggestions extends ConsumerStatefulWidget {
  final DocumentFull doc;
  final ReaderPalette palette;
  final ValueChanged<String> onApplyTag;
  final List<String>? appliedTagsOverride;
  final bool compact;

  const ArticleSmartTagSuggestions({
    super.key,
    required this.doc,
    required this.palette,
    required this.onApplyTag,
    this.appliedTagsOverride,
    this.compact = false,
  });

  @override
  ConsumerState<ArticleSmartTagSuggestions> createState() =>
      _ArticleSmartTagSuggestionsState();
}

class _ArticleSmartTagSuggestionsState
    extends ConsumerState<ArticleSmartTagSuggestions> {
  bool _isRefiningWithAi = false;

  Future<void> _triggerAiRefine() async {
    if (_isRefiningWithAi) return;
    ReaderHaptics.lightTap();
    setState(() => _isRefiningWithAi = true);
    try {
      final settings = ref.read(settingsProvider);
      final libraryTags =
          ref.read(tagStatsProvider).valueOrNull ?? const <TagStat>[];
      final workTopics =
          ref.read(activeWorkTopicsListProvider).valueOrNull ??
              const <WorkTopicModel>[];
      final aiBundle = await ArticleTagRecommender.recommendWithAi(
        doc: widget.doc,
        settings: settings,
        libraryTags: libraryTags,
        workTopics: workTopics,
      );
      if (!mounted) return;
      _aiTagSuggestionCache[widget.doc.meta.id] = aiBundle;
      setState(() => _isRefiningWithAi = false);
      if (aiBundle.isEmpty) {
        showSafeReaderToast(context, 'AI 暂未发现更多额外标签');
      } else {
        showSafeReaderToast(
          context,
          'AI 已提炼 ${aiBundle.existingTags.length + aiBundle.newTags.length} 个候选标签',
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _isRefiningWithAi = false);
      showSafeReaderToast(
        context,
        'AI 提炼标签失败：${e.toString().replaceFirst('Bad state: ', '')}',
        isError: true,
      );
    }
  }

  TagRecommendationBundle _mergeBundles(
    TagRecommendationBundle local,
    TagRecommendationBundle? ai,
    List<String> appliedTags,
  ) {
    if (ai == null) return local;
    final appliedLower = appliedTags.map((t) => t.trim().toLowerCase()).toSet();
    final seenExisting = <String>{...appliedLower};
    final existing = <SuggestedTagItem>[];
    for (final item in [...ai.existingTags, ...local.existingTags]) {
      final k = item.tag.trim().toLowerCase();
      if (seenExisting.add(k)) existing.add(item);
    }

    final seenNew = <String>{...appliedLower, ...seenExisting};
    final fresh = <SuggestedTagItem>[];
    for (final item in [...ai.newTags, ...local.newTags]) {
      final k = item.tag.trim().toLowerCase();
      if (seenNew.add(k)) fresh.add(item);
    }

    return TagRecommendationBundle(
      existingTags: existing.take(widget.compact ? 4 : 6).toList(),
      newTags: fresh.take(widget.compact ? 4 : 5).toList(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final libraryTags =
        ref.watch(tagStatsProvider).valueOrNull ?? const <TagStat>[];
    final workTopics =
        ref.watch(activeWorkTopicsListProvider).valueOrNull ??
            const <WorkTopicModel>[];
    final workInsight = ref
        .watch(cachedDocWorkInsightProvider(widget.doc.meta.id))
        .valueOrNull;

    final effectiveApplied = widget.appliedTagsOverride ?? widget.doc.meta.tags;
    final effectiveDoc = widget.appliedTagsOverride == null
        ? widget.doc
        : DocumentFull(
            meta: widget.doc.meta.copyWith(tags: effectiveApplied),
            blocks: widget.doc.blocks,
            blogBlocks: widget.doc.blogBlocks,
            plainText: widget.doc.plainText,
            highlights: widget.doc.highlights,
          );

    final localBundle = ArticleTagRecommender.recommendLocal(
      doc: effectiveDoc,
      libraryTags: libraryTags,
      workTopics: workTopics,
      workInsight: workInsight,
      maxExisting: widget.compact ? 4 : 6,
      maxNew: widget.compact ? 4 : 5,
    );
    final aiBundle = _aiTagSuggestionCache[widget.doc.meta.id];
    final merged = _mergeBundles(localBundle, aiBundle, effectiveApplied);

    final emeraldColor = palette.isDark
        ? const Color(0xFF4ADE80)
        : const Color(0xFF0F766E);
    final emeraldBg = palette.isDark
        ? const Color(0xFF0F766E).withValues(alpha: 0.22)
        : const Color(0xFFE6F6F3);

    return Column(
      key: const ValueKey('article_smart_tag_suggestions'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 10),
        Divider(height: 1, color: palette.border.withValues(alpha: 0.65)),
        const SizedBox(height: 9),
        Row(
          children: [
            Icon(
              LucideIcons.sparkles,
              size: 12,
              color: palette.accent,
            ),
            const SizedBox(width: 5),
            Expanded(
              child: Text(
                '智能候选标签 · 点选即用',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: palette.textSecondary,
                ),
              ),
            ),
            GestureDetector(
              key: const ValueKey('article_ai_refine_tags_btn'),
              behavior: HitTestBehavior.opaque,
              onTap: _isRefiningWithAi ? null : _triggerAiRefine,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: palette.surfaceElevated,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: _isRefiningWithAi
                        ? palette.accent.withValues(alpha: 0.5)
                        : palette.border,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_isRefiningWithAi)
                      SizedBox(
                        width: 10,
                        height: 10,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.6,
                          color: palette.accent,
                        ),
                      )
                    else
                      Icon(
                        LucideIcons.wandSparkles,
                        size: 11,
                        color: palette.accent,
                      ),
                    const SizedBox(width: 4),
                    Text(
                      _isRefiningWithAi ? '提炼中…' : 'AI 提炼',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: palette.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        if (merged.isEmpty) ...[
          const SizedBox(height: 7),
          Text(
            '点击右侧「AI 提炼」可结合全文语义生成候选标签',
            style: TextStyle(fontSize: 11.2, color: palette.textMuted),
          ),
        ] else ...[
          if (merged.existingTags.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              '已有标签推荐',
              style: TextStyle(
                fontSize: 10.8,
                fontWeight: FontWeight.w600,
                color: palette.textMuted,
              ),
            ),
            const SizedBox(height: 5),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: merged.existingTags.map((item) {
                final icon = switch (item.source) {
                  SuggestedTagSource.highlight => LucideIcons.highlighter,
                  SuggestedTagSource.workTopic => LucideIcons.compass,
                  _ => LucideIcons.hash,
                };
                return Tooltip(
                  message: '${item.reason} · 点击添加到本文',
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      ReaderHaptics.selectionTick(bypassThrottle: true);
                      widget.onApplyTag(item.tag);
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8.5,
                        vertical: 4.5,
                      ),
                      decoration: BoxDecoration(
                        color: palette.surfaceElevated.withValues(alpha: 0.9),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: palette.border,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            icon,
                            size: 11,
                            color: palette.accent.withValues(alpha: 0.85),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            item.tag,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: palette.textPrimary,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            LucideIcons.plus,
                            size: 10.5,
                            color: palette.textMuted,
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ],
          if (merged.newTags.isNotEmpty) ...[
            const SizedBox(height: 9),
            Text(
              '建议新增标签',
              style: TextStyle(
                fontSize: 10.8,
                fontWeight: FontWeight.w600,
                color: emeraldColor.withValues(alpha: 0.9),
              ),
            ),
            const SizedBox(height: 5),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: merged.newTags.map((item) {
                return Tooltip(
                  message: '${item.reason} · 点击新建并添加到本文',
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      ReaderHaptics.selectionTick(bypassThrottle: true);
                      widget.onApplyTag(item.tag);
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8.5,
                        vertical: 4.5,
                      ),
                      decoration: BoxDecoration(
                        color: emeraldBg,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: emeraldColor.withValues(alpha: 0.34),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            item.source == SuggestedTagSource.ai
                                ? LucideIcons.sparkles
                                : LucideIcons.plus,
                            size: 11,
                            color: emeraldColor,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            item.tag,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: emeraldColor,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ],
        ],
      ],
    );
  }
}
