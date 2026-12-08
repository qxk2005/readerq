import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../models/reader_models.dart';
import '../../services/ios_duo_shell_service.dart';
import '../../state/app_providers.dart';
import '../../theme/reader_theme.dart';
import '../common/masterpiece_glass.dart';
import '../common/tag_capsule_editor.dart';
import '../feeds/rss_feeds_view.dart';
import '../library/document_list_pane.dart';
import 'article_info_helpers.dart';
import 'reading_companion_list.dart';
import '../video/video_studio_pane.dart';

Map<String, String> _coverRefererHeaders(String url, String? sourceUrl) {
  final lower = url.toLowerCase();
  if (lower.contains('qpic.cn') || lower.contains('qq.com')) {
    return const {'Referer': 'https://mp.weixin.qq.com/'};
  }
  if (lower.contains('zhimg.com') || lower.contains('zhihu.com')) {
    return const {'Referer': 'https://www.zhihu.com/'};
  }
  if (lower.contains('hdslb.com') || lower.contains('bilibili.com')) {
    return const {'Referer': 'https://www.bilibili.com/'};
  }
  if (sourceUrl != null && sourceUrl.startsWith('http')) {
    final uri = Uri.tryParse(sourceUrl);
    if (uri != null && uri.host.isNotEmpty) {
      return {'Referer': '${uri.scheme}://${uri.host}/'};
    }
  }
  return const {};
}

/// Shared modal dialog for editing an article's own tags, title, author, summary, and global notes,
/// persisting to local Rust SQLite + FTS5 and queuing a Readwise V3 `PATCH /api/v3/update/<id>/` mutation!
Future<void> showDocumentMetadataEditorDialog({
  required BuildContext context,
  required WidgetRef ref,
  required DocumentMeta meta,
  required ReaderPalette palette,
  bool focusTagsInitially = false,
}) async {
  final titleCtrl = TextEditingController(text: meta.title);
  final authorCtrl = TextEditingController(text: meta.author ?? '');
  final summaryCtrl = TextEditingController(text: meta.summary ?? '');
  final notesCtrl = TextEditingController(text: meta.notes ?? '');
  final tagCapsuleCtrl = TagCapsuleController(initialTags: meta.tags);

  final openDoc = ref.read(activeDocumentProvider).doc;
  final contextTags = <String>[
    ...meta.tags,
    if (openDoc != null) ...openDoc.highlights.expand((h) => h.tags),
  ];

  final saved = await showShadDialog<bool>(
    context: context,
    builder: (ctx) {
      final mq = MediaQuery.of(ctx);
      final duoSafe = ref
          .read(duoShellStateProvider)
          .insideSafeAreaHorizontalPadding(mq);
      final maxBodyH = (mq.size.height * 0.64).clamp(260.0, 560.0);
      return Padding(
        padding: duoSafe,
        child: ShadDialog(
        title: const Text('编辑文章标签与元数据'),
        description: const Text('修改将实时写入本地索引，并自动回写同步至 Readwise 云端。'),
        actions: [
          ShadButton.outline(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          ShadButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('保存修改'),
          ),
        ],
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxBodyH),
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '本文标签（输入自动补全、点选常用标签或回车新建）',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: palette.textPrimary,
                  ),
                ),
                const SizedBox(height: 6),
                TagCapsuleEditor(
                  controller: tagCapsuleCtrl,
                  contextTags: contextTags,
                  placeholder: '为这篇文章添加 #标签...',
                ),
                if (openDoc != null && openDoc.meta.id == meta.id)
                  AnimatedBuilder(
                    animation: tagCapsuleCtrl,
                    builder: (_, __) => ArticleSmartTagSuggestions(
                      doc: openDoc,
                      palette: palette,
                      compact: true,
                      appliedTagsOverride: tagCapsuleCtrl.tags,
                      onApplyTag: (tag) => tagCapsuleCtrl.addTag(tag),
                    ),
                  ),
                const SizedBox(height: 14),
                Text(
                  '文章标题',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: palette.textSecondary,
                  ),
                ),
                const SizedBox(height: 6),
                ShadInput(
                  controller: titleCtrl,
                  autofocus: !focusTagsInitially && false,
                  placeholder: const Text('输入文章标题...'),
                ),
                const SizedBox(height: 12),
                Text(
                  '作者 / 来源署名',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: palette.textSecondary,
                  ),
                ),
                const SizedBox(height: 6),
                ShadInput(
                  controller: authorCtrl,
                  placeholder: const Text('作者姓名或专栏名称...'),
                ),
                const SizedBox(height: 12),
                Text(
                  '导读摘要',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: palette.textSecondary,
                  ),
                ),
                const SizedBox(height: 6),
                ShadInput(
                  controller: summaryCtrl,
                  minLines: 2,
                  maxLines: 4,
                  placeholder: const Text('简要概括文章核心主旨...'),
                ),
                const SizedBox(height: 12),
                Text(
                  '文档全局笔记（整篇文章的读后感或结构总评）',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: palette.textSecondary,
                  ),
                ),
                const SizedBox(height: 6),
                ShadInput(
                  controller: notesCtrl,
                  minLines: 2,
                  maxLines: 5,
                  placeholder: const Text('写下对整篇文章的全局思考与总结...'),
                ),
              ],
            ),
          ),
        ),
        ),
      );
    },
  );

  final nextTitle = titleCtrl.text.trim();
  final nextAuthor = authorCtrl.text.trim();
  final nextSummary = summaryCtrl.text.trim();
  final nextNotes = notesCtrl.text.trim();
  final nextTags = tagCapsuleCtrl.finalizeTags();

  Future<void>.delayed(const Duration(milliseconds: 350), () {
    titleCtrl.dispose();
    authorCtrl.dispose();
    summaryCtrl.dispose();
    notesCtrl.dispose();
    tagCapsuleCtrl.dispose();
  });

  if (saved != true || !context.mounted) return;

  await ref.read(activeDocumentProvider.notifier).updateDocumentMetadata(
        title: nextTitle.isEmpty ? meta.title : nextTitle,
        author: nextAuthor,
        summary: nextSummary,
        notes: nextNotes,
        tags: nextTags,
      );

  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('已保存文章标签与元数据'),
        duration: Duration(milliseconds: 1400),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }
}

/// Unfolded Left Companion Page on `iPhone duo` & Foldable Book Screens when reading an article:
/// - Default `'cover'`: Editorial Book Cover Poster (cover art, title, author, progress, interactive `#标签` capsules, summary & global notes)
/// - Toggle `'list'`: Clean Standard Document List (`DocumentListPane`) for rapid multi-article triage
class DuoArticleCompanionPane extends ConsumerStatefulWidget {
  final GlobalKey? libraryKey;

  const DuoArticleCompanionPane({
    super.key,
    this.libraryKey,
  });

  @override
  ConsumerState<DuoArticleCompanionPane> createState() =>
      _DuoArticleCompanionPaneState();
}

class _DuoArticleCompanionPaneState
    extends ConsumerState<DuoArticleCompanionPane> {
  bool _inlineTagAdderOpen = false;
  late TagCapsuleController _quickTagCtrl;
  String? _boundDocId;

  @override
  void initState() {
    super.initState();
    final initialTags =
        ref.read(activeDocumentProvider).doc?.meta.tags ?? const <String>[];
    _boundDocId = ref.read(activeDocumentProvider).selectedId;
    _quickTagCtrl = TagCapsuleController(initialTags: initialTags);
  }

  @override
  void dispose() {
    _quickTagCtrl.dispose();
    super.dispose();
  }

  void _syncControllerIfDocChanged(DocumentFull? doc) {
    final nextId = doc?.meta.id;
    if (nextId != _boundDocId) {
      _boundDocId = nextId;
      _inlineTagAdderOpen = false;
      _quickTagCtrl.dispose();
      _quickTagCtrl = TagCapsuleController(
        initialTags: doc?.meta.tags ?? const <String>[],
      );
    }
  }

  Future<void> _removeSingleTag(DocumentMeta meta, String tagToRemove) async {
    final updated = meta.tags
        .where((t) => t.toLowerCase() != tagToRemove.toLowerCase())
        .toList();
    await ref
        .read(activeDocumentProvider.notifier)
        .updateDocumentMetadata(tags: updated);
  }

  Future<void> _saveInlineTags() async {
    final nextTags = _quickTagCtrl.finalizeTags();
    await ref
        .read(activeDocumentProvider.notifier)
        .updateDocumentMetadata(tags: nextTags);
    if (mounted) {
      setState(() => _inlineTagAdderOpen = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
    final activeState = ref.watch(activeDocumentProvider);
    final navTab = ref.watch(workspaceFilterProvider.select((f) => f.navTab));
    final isFeedsContext = navTab == 'feeds';
    final mode = ref.watch(duoCompanionModeProvider);
    final glassScope = MasterpieceGlassScope.of(context);
    final doc = activeState.doc;

    _syncControllerIfDocChanged(doc);

    // If no document is open (e.g. Library root or post-archive in `home` / `feeds`),
    // preserve the exact active workspace list (`HomeReadingCompanionPane` / `RssFeedsWorkspaceView` / `DocumentListPane`)!
    if (activeState.selectedId == null) {
      if (isFeedsContext) {
        return RssFeedsWorkspaceView(
          onOpenDocument: (d) =>
              ref.read(activeDocumentProvider.notifier).selectDocument(d.id),
        );
      }
      if (navTab == 'home') {
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 4, 12),
          child: FrostedGlassSurface(
            palette: palette,
            blurSigma: 24,
            opacityBoost: 0.06,
            borderRadius: BorderRadius.circular(22),
            padding: EdgeInsets.zero,
            child: HomeReadingCompanionPane(
              isDockedToReader: false,
              onOpenDocument: (d) => ref
                  .read(activeDocumentProvider.notifier)
                  .selectDocument(d.id),
            ),
          ),
        );
      }
      return DocumentListPane(
        key: widget.libraryKey,
        onDocumentSelected: (d) =>
            ref.read(activeDocumentProvider.notifier).selectDocument(d.id),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Top Segmented Mode Bar (`本文封面` | `标准列表 / 订阅目录`)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
          child: Row(
            children: [
              Expanded(
                child: Container(
                  height: 36,
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: glassScope.enabled
                        ? palette.glassFill(glassScope.glassOpacity, boost: 0.06)
                        : palette.surfaceElevated,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: glassScope.enabled
                          ? palette.glassRimBorder
                          : palette.border,
                    ),
                  ),
                  child: Row(
                    children: [
                      _buildModeSegment(
                        label: doc?.meta.isVideo == true ? '视频影院' : '本文封面',
                        icon: doc?.meta.isVideo == true
                            ? LucideIcons.clapperboard
                            : LucideIcons.bookMarked,
                        selected: mode == 'cover',
                        palette: palette,
                        onTap: () => ref
                            .read(duoCompanionModeProvider.notifier)
                            .state = 'cover',
                      ),
                      _buildModeSegment(
                        label: isFeedsContext ? '订阅目录' : '标准列表',
                        icon:
                            isFeedsContext ? LucideIcons.rss : LucideIcons.list,
                        selected: mode == 'list',
                        palette: palette,
                        onTap: () => ref
                            .read(duoCompanionModeProvider.notifier)
                            .state = 'list',
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Tooltip(
                message: '返回全屏画廊',
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => ref
                      .read(activeDocumentProvider.notifier)
                      .selectDocument(null),
                  child: Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: glassScope.enabled
                          ? palette.glassFill(
                              glassScope.glassOpacity,
                              boost: 0.06,
                            )
                          : palette.surfaceElevated,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: glassScope.enabled
                            ? palette.glassRimBorder
                            : palette.border,
                      ),
                    ),
                    child: Icon(
                      LucideIcons.x,
                      size: 15,
                      color: palette.textSecondary,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),

        // Fixed outer rounded glass card ending at `bottom: 12.0` — 100% pixel-aligned
        // with `_DuoBookRightReadingStage`'s `sheetMargin: EdgeInsets.fromLTRB(4, 8, 8, 12)`!
        Expanded(
          child: Padding(
            key: const ValueKey('duo_companion_bottom_aligned_card'),
            padding: const EdgeInsets.fromLTRB(12, 0, 4, 12),
            child: FrostedGlassSurface(
              palette: palette,
              blurSigma: 24,
              opacityBoost: 0.06,
              borderRadius: BorderRadius.circular(22),
              padding: EdgeInsets.zero,
              child: mode == 'list'
                  ? (isFeedsContext
                      ? RssFeedsWorkspaceView(
                          forceCompactListOnly: true,
                          onOpenDocument: (d) => ref
                              .read(activeDocumentProvider.notifier)
                              .selectDocument(d.id),
                        )
                      : (navTab == 'home'
                          ? HomeReadingCompanionPane(
                              isDockedToReader: false,
                              onOpenDocument: (d) => ref
                                  .read(activeDocumentProvider.notifier)
                                  .selectDocument(d.id),
                            )
                          : DocumentListPane(
                              key: widget.libraryKey,
                              onDocumentSelected: (d) => ref
                                  .read(activeDocumentProvider.notifier)
                                  .selectDocument(d.id),
                            )))
                  : _buildCoverPosterScroll(doc, palette, glassScope),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildModeSegment({
    required String label,
    required IconData icon,
    required bool selected,
    required ReaderPalette palette,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 4),
          decoration: BoxDecoration(
            color: selected ? palette.accent : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
          ),
          alignment: Alignment.center,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 13,
                color: selected ? palette.onAccent : palette.textSecondary,
              ),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.8,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                    color: selected ? palette.onAccent : palette.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCoverPosterScroll(
    DocumentFull? doc,
    ReaderPalette palette,
    MasterpieceGlassScope glassScope,
  ) {
    if (doc == null) {
      return Center(
        child: CircularProgressIndicator(
          strokeWidth: 2.2,
          color: palette.accent,
        ),
      );
    }

    final meta = doc.meta;
    final coverUrl = meta.imageUrl?.trim() ?? '';
    final progressPct = (meta.readingProgress.clamp(0.0, 1.0) * 100).round();
    final headers = _coverRefererHeaders(coverUrl, meta.sourceUrl ?? meta.url);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 18),
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 1. Live 16:9 Cinema Stage (for Video Articles on Unfolded Inner Screen!) or Editorial Cover Art
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: meta.isVideo
                  ? VideoCinemaPlayerCard(doc: doc)
                  : (coverUrl.startsWith('http')
                      ? ConstrainedBox(
                          constraints: const BoxConstraints(
                            minHeight: 150,
                            maxHeight: 215,
                          ),
                          child: CachedNetworkImage(
                            imageUrl: coverUrl,
                            httpHeaders: headers,
                            fit: BoxFit.cover,
                            width: double.infinity,
                            errorWidget: (_, __, ___) =>
                                _buildTypographicJacket(meta, palette),
                          ),
                        )
                      : (!kIsWeb &&
                              coverUrl.isNotEmpty &&
                              File(coverUrl).existsSync()
                          ? ConstrainedBox(
                              constraints: const BoxConstraints(
                                minHeight: 150,
                                maxHeight: 215,
                              ),
                              child: Image.file(
                                File(coverUrl),
                                fit: BoxFit.cover,
                                width: double.infinity,
                              ),
                            )
                          : _buildTypographicJacket(meta, palette))),
            ),

            const SizedBox(height: 14),

            // 2. Domain, Author & Reading Progress Pill
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: palette.accentSoft,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    meta.displayDomain,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: palette.accent,
                    ),
                  ),
                ),
                if (meta.author != null && meta.author!.trim().isNotEmpty)
                  Text(
                    meta.author!.trim(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: palette.textSecondary,
                    ),
                  ),
                Text(
                  '· 已读 $progressPct%',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: palette.textMuted,
                  ),
                ),
              ],
            ),

            const SizedBox(height: 10),

            // 3. Editorial Title
            Text(
              meta.title,
              style: TextStyle(
                fontSize: 18.5,
                height: 1.35,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.2,
                color: palette.textPrimary,
              ),
            ),

            const SizedBox(height: 12),

            // 4. Quick Location Status Strip (`收件箱` / `稍后读` / `已归档`)
            LayoutBuilder(
              builder: (ctx, locConstraints) {
                final veryNarrow = locConstraints.maxWidth < 205;
                return Row(
                  children: [
                    for (final (locId, locLabel, locIcon) in const [
                      ('new', '收件箱', LucideIcons.inbox),
                      ('later', '稍后读', LucideIcons.clock),
                      ('archive', '归档', LucideIcons.archive),
                    ]) ...[
                      if (locId != 'new') const SizedBox(width: 5),
                      Expanded(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            triageOpenDocument(
                              ref,
                              doc: meta,
                              targetLocation: locId,
                              isSplitTwoPaneStage: true,
                            );
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: meta.location == locId
                                  ? palette.accentSoft
                                  : palette.surfaceElevated
                                      .withValues(alpha: 0.65),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: meta.location == locId
                                    ? palette.accent
                                    : palette.border,
                              ),
                            ),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (!veryNarrow) ...[
                                    Icon(
                                      locIcon,
                                      size: 12.5,
                                      color: meta.location == locId
                                          ? palette.accent
                                          : palette.textMuted,
                                    ),
                                    const SizedBox(width: 4),
                                  ],
                                  Text(
                                    locLabel,
                                    maxLines: 1,
                                    softWrap: false,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: meta.location == locId
                                          ? FontWeight.w700
                                          : FontWeight.w500,
                                      color: meta.location == locId
                                          ? palette.accent
                                          : palette.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                );
              },
            ),

            const SizedBox(height: 16),
            Divider(height: 1, color: palette.border),
            const SizedBox(height: 14),

            // 5. Interactive Document `#标签` & Metadata Quick Controls
            // Uses `Wrap` with non-wrapping label so narrowing the left companion pane NEVER squeezes `本文标签` into vertical 1-char lines!
            Wrap(
              spacing: 6,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(LucideIcons.tags, size: 14, color: palette.accent),
                    const SizedBox(width: 5),
                    Text(
                      '本文标签',
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: palette.textPrimary,
                      ),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        setState(() {
                          _inlineTagAdderOpen = !_inlineTagAdderOpen;
                          if (_inlineTagAdderOpen) {
                            _quickTagCtrl.dispose();
                            _quickTagCtrl = TagCapsuleController(
                              initialTags: meta.tags,
                            );
                          }
                        });
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: palette.accentSoft,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _inlineTagAdderOpen
                                  ? LucideIcons.chevronUp
                                  : LucideIcons.plus,
                              size: 12,
                              color: palette.accent,
                            ),
                            const SizedBox(width: 3),
                            Text(
                              _inlineTagAdderOpen ? '收起' : '加标签',
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: palette.accent,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => showDocumentMetadataEditorDialog(
                        context: context,
                        ref: ref,
                        meta: meta,
                        palette: palette,
                      ),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: palette.surfaceElevated,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: palette.border),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              LucideIcons.pencil,
                              size: 11.5,
                              color: palette.textSecondary,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              '编辑元数据',
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: palette.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),

            const SizedBox(height: 10),

            if (_inlineTagAdderOpen) ...[
              TagCapsuleEditor(
                controller: _quickTagCtrl,
                contextTags: [
                  ...meta.tags,
                  ...doc.highlights.expand((h) => h.tags),
                ],
                placeholder: '输入或点选标签，回车生成胶囊...',
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  ShadButton.ghost(
                    size: ShadButtonSize.sm,
                    onPressed: () =>
                        setState(() => _inlineTagAdderOpen = false),
                    child: const Text('取消'),
                  ),
                  const SizedBox(width: 6),
                  ShadButton(
                    size: ShadButtonSize.sm,
                    onPressed: _saveInlineTags,
                    child: const Text('保存标签'),
                  ),
                ],
              ),
            ] else if (meta.tags.isEmpty) ...[
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() {
                  _quickTagCtrl.dispose();
                  _quickTagCtrl = TagCapsuleController(initialTags: const []);
                  _inlineTagAdderOpen = true;
                }),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: palette.surfaceElevated.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: palette.border),
                  ),
                  child: Row(
                    children: [
                      Icon(LucideIcons.plus, size: 13.5, color: palette.accent),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '点击为这篇文章添加第一个 #标签...',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: palette.textMuted,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ] else ...[
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: meta.tags.map((tag) {
                  return Container(
                    padding: const EdgeInsets.fromLTRB(9, 4, 6, 4),
                    decoration: BoxDecoration(
                      color: palette.accentSoft,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: palette.accent.withValues(alpha: 0.32),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '#$tag',
                          style: TextStyle(
                            fontSize: 11.8,
                            fontWeight: FontWeight.w600,
                            color: palette.accent,
                          ),
                        ),
                        const SizedBox(width: 4),
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => _removeSingleTag(meta, tag),
                          child: Icon(
                            LucideIcons.x,
                            size: 12,
                            color: palette.accent.withValues(alpha: 0.78),
                          ),
                        ),
                      ],
                    ),
                  );
                }).toList(),
              ),
            ],

            if (!_inlineTagAdderOpen)
              ArticleSmartTagSuggestions(
                doc: doc,
                palette: palette,
                compact: true,
                onApplyTag: (tag) {
                  final clean = tag.trim();
                  if (clean.isEmpty) return;
                  if (meta.tags
                      .any((e) => e.toLowerCase() == clean.toLowerCase())) {
                    return;
                  }
                  ref
                      .read(activeDocumentProvider.notifier)
                      .updateDocumentMetadata(tags: [...meta.tags, clean]);
                },
              ),

            // 6. Summary & Global Notes Preview
            if (meta.summary != null && meta.summary!.trim().isNotEmpty) ...[
              const SizedBox(height: 14),
              Text(
                '导读摘要',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: palette.textMuted,
                ),
              ),
              const SizedBox(height: 6),
              FormattedSummaryView(
                summary: meta.summary!.trim(),
                palette: palette,
                selectable: false,
                maxBlocks: 4,
                fontSize: 12.8,
              ),
            ],

            if (meta.notes != null && meta.notes!.trim().isNotEmpty) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: palette.accentSoft.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: palette.accent.withValues(alpha: 0.28),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '文档全局笔记',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: palette.accent,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      meta.notes!.trim(),
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.48,
                        color: palette.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
    );
  }

  Widget _buildTypographicJacket(DocumentMeta meta, ReaderPalette palette) {
    return Container(
      height: 156,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: palette.isDark
              ? [
                  const Color(0xFF1E293B),
                  const Color(0xFF0F172A),
                ]
              : [
                  palette.accentSoft,
                  palette.surfaceElevated,
                ],
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Icon(LucideIcons.bookOpen, size: 15, color: palette.accent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  meta.displayDomain.toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    letterSpacing: 0.8,
                    fontWeight: FontWeight.w700,
                    color: palette.accent,
                  ),
                ),
              ),
              if (meta.wordCount > 0)
                Text(
                  '${meta.wordCount} 字',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: palette.textMuted,
                  ),
                ),
            ],
          ),
          Text(
            meta.title,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 17,
              height: 1.32,
              fontFamily: 'Georgia',
              fontWeight: FontWeight.w700,
              color: palette.textPrimary,
            ),
          ),
        ],
      ),
    );
  }
}
