import 'dart:async';
import 'dart:io';
import 'dart:ui' show ImageFilter;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:super_sliver_list/super_sliver_list.dart';

import '../../models/reader_models.dart';
import '../../services/ios_duo_shell_service.dart';
import '../../services/reader_haptics.dart';
import '../../state/app_providers.dart';
import '../../theme/reader_theme.dart';
import '../agent/work_radar_sheet.dart';
import '../common/masterpiece_glass.dart';
import '../common/swipeable_article_row.dart';
import 'unified_reading_paper.dart';

/// Calm Official Readwise Reader + Superhuman-inspired unified document row:
/// - Left `58x58` rounded square cover thumbnail (with clipped 1.045x GPU hover zoom & unread dot).
/// - Right spacious multi-layer stack:
///   1) Crisp title (up to 2 lines)
///   2) Cleaned 1-2 line summary excerpt (HTML/raw URLs/duplicate titles automatically stripped)
///   3) Source icon + domain · author · smart remaining reading time (`8min left` / `3 mins`)
///   4) Official Reader-style compact grey tag pills + ReaderQ badges (`严选`, `AI 博客`, `划线数`)
/// - Bottom hairline divider aligned with the text column and fused with a subtle reading-progress
///   bar + tip dot (`0.000px` height jitter across idle, hover, and active selection).
class ReadingCompanionArticleTile extends StatefulWidget {
  final DocumentMeta doc;
  final bool isSelected;
  final bool isDockedToReader;
  final bool showBottomDivider;
  final bool showTrashAction;
  final ReaderPalette palette;
  final String? badgeLabel;
  final VoidCallback onTap;
  final void Function(String tag)? onTagTap;
  final void Function(String targetLocation)? onMove;

  const ReadingCompanionArticleTile({
    super.key,
    required this.doc,
    required this.isSelected,
    required this.isDockedToReader,
    this.showBottomDivider = true,
    this.showTrashAction = false,
    required this.palette,
    this.badgeLabel,
    required this.onTap,
    this.onTagTap,
    this.onMove,
  });

  /// Cleans raw Readwise / RSS summary excerpts for calm Official Reader presentation:
  /// strips HTML markup, markdown links, bare URLs, trailing source boilerplate, and
  /// drops excerpts that merely duplicate the article title.
  static String? cleanSummaryExcerpt(DocumentMeta doc) {
    final raw = (doc.summary ?? '').trim();
    if (raw.isEmpty) return null;

    var cleaned = raw
        .replaceAll(RegExp(r'<[^>]*>'), ' ')
        .replaceAllMapped(
          RegExp(r'\[([^\]]+)\]\((https?:\/\/[^\)]+)\)'),
          (m) => m.group(1) ?? '',
        )
        .replaceAll(RegExp(r'https?:\/\/\S+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    // Remove dangling source prefixes left behind after stripping bare URLs
    cleaned = cleaned
        .replaceAll(
          RegExp(
            r'(?:[。.;；,，\s]*)(?:原文|来源|链接|出处|Source|Link|URL)\s*[:：]?\s*$',
            caseSensitive: false,
          ),
          '',
        )
        .trim();

    if (cleaned.length < 4) return null;

    String norm(String s) =>
        s.toLowerCase().replaceAll(RegExp(r'[\s\p{P}\p{S}]', unicode: true), '');
    final normTitle = norm(doc.title);
    final normSummary = norm(cleaned);
    if (normSummary.isEmpty ||
        (normTitle.isNotEmpty &&
            (normSummary == normTitle || normTitle.contains(normSummary)))) {
      return null;
    }

    return cleaned;
  }

  /// Formats Official Readwise Reader-style reading time (`3 mins` / `8min left` / `已读完`).
  static String formatReadingTimeLabel(DocumentMeta doc) {
    final progress = doc.readingProgress.clamp(0.0, 1.0);
    int totalMins = 0;
    final rawTime = doc.readingTime?.trim() ?? '';
    final minsMatch = RegExp(r'(\d+)').firstMatch(rawTime);
    if (minsMatch != null) {
      totalMins = int.tryParse(minsMatch.group(1)!) ?? 0;
    } else if (doc.wordCount > 0) {
      totalMins = (doc.wordCount / 260).ceil().clamp(1, 999);
    }

    if (progress >= 0.96) {
      return '已读完';
    }
    if (progress >= 0.03 && totalMins > 0) {
      final remaining = ((1.0 - progress) * totalMins).ceil().clamp(1, totalMins);
      return '${remaining}min left';
    }
    if (totalMins > 0) {
      return totalMins == 1 ? '1 min' : '$totalMins mins';
    }
    return rawTime;
  }

  /// Formats Official Reader-style compact right-edge date (`07:31`, `昨天`, `12月6日`, `2025/11`).
  static String formatCompactDateLabel(DocumentMeta doc) {
    final raw = [
      doc.lastActivityAt,
      doc.publishedDate ?? '',
      doc.createdAt ?? '',
    ].firstWhere((s) => s.trim().isNotEmpty, orElse: () => '');
    if (raw.isEmpty) return '';
    final dt = DateTime.tryParse(raw.trim())?.toLocal();
    if (dt == null) return '';

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final target = DateTime(dt.year, dt.month, dt.day);
    final diffDays = today.difference(target).inDays;

    if (diffDays == 0) {
      final hh = dt.hour.toString().padLeft(2, '0');
      final mm = dt.minute.toString().padLeft(2, '0');
      return '$hh:$mm';
    }
    if (diffDays == 1) {
      return '昨天';
    }
    if (dt.year == now.year) {
      return '${dt.month}月${dt.day}日';
    }
    return '${dt.year}/${dt.month}';
  }

  @override
  State<ReadingCompanionArticleTile> createState() =>
      _ReadingCompanionArticleTileState();
}

/// Ensures at most ONE hover preview card exists across the entire app overlay at any moment.
class _HoverPreviewOverlayCoordinator {
  static OverlayEntry? _activeEntry;
  static Object? _activeOwner;

  static void show({
    required Object owner,
    required OverlayState overlay,
    required OverlayEntry entry,
  }) {
    dismissAll();
    _activeOwner = owner;
    _activeEntry = entry;
    overlay.insert(entry);
  }

  static void dismissFor(Object owner) {
    if (_activeOwner == owner) {
      dismissAll();
    }
  }

  static void dismissAll() {
    final entry = _activeEntry;
    _activeEntry = null;
    _activeOwner = null;
    if (entry != null && entry.mounted) {
      entry.remove();
    }
  }
}

class _ReadingCompanionArticleTileState
    extends State<ReadingCompanionArticleTile> {
  static const Duration _hoverPreviewDwell = Duration(milliseconds: 400);

  bool _isHovered = false;
  Timer? _hoverPreviewTimer;

  @override
  void deactivate() {
    _cancelAndDismissPreview();
    super.deactivate();
  }

  @override
  void dispose() {
    _cancelAndDismissPreview();
    super.dispose();
  }

  void _cancelAndDismissPreview() {
    _hoverPreviewTimer?.cancel();
    _hoverPreviewTimer = null;
    _HoverPreviewOverlayCoordinator.dismissFor(this);
  }

  void _handleMouseEnter() {
    if (!_isHovered) {
      setState(() => _isHovered = true);
    }
    _hoverPreviewTimer?.cancel();
    _hoverPreviewTimer = Timer(_hoverPreviewDwell, _showHoverPreviewCard);
  }

  void _handleMouseExit() {
    _cancelAndDismissPreview();
    if (_isHovered && mounted) {
      setState(() => _isHovered = false);
    }
  }

  void _showHoverPreviewCard() {
    if (!mounted || !_isHovered) return;
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    final renderObject = context.findRenderObject();
    if (overlay == null || renderObject is! RenderBox || !renderObject.hasSize) {
      return;
    }

    final tileOrigin = renderObject.localToGlobal(Offset.zero);
    final tileRect = tileOrigin & renderObject.size;
    final screenSize = MediaQuery.sizeOf(context);
    final safeTop = MediaQuery.paddingOf(context).top;

    // Guard against narrow mobile screens where hovering beside a row has no room
    if (screenSize.width < 680) return;

    const cardWidth = 344.0;
    const estMaxHeight = 252.0;
    double left = tileRect.right + 10.0;
    if (left + cardWidth > screenSize.width - 12.0) {
      left = tileRect.left - cardWidth - 10.0;
    }
    left = left.clamp(12.0, (screenSize.width - cardWidth - 12.0).clamp(12.0, double.infinity));

    double top = tileRect.top - 4.0;
    final maxTop =
        (screenSize.height - estMaxHeight - 16.0).clamp(safeTop + 12.0, double.infinity);
    top = top.clamp(safeTop + 12.0, maxTop);

    final doc = widget.doc;
    final palette = widget.palette;
    final badgeLabel = widget.badgeLabel;

    final entry = OverlayEntry(
      builder: (_) => Positioned(
        left: left,
        top: top,
        width: cardWidth,
        child: IgnorePointer(
          child: _ArticleHoverPreviewCard(
            key: ValueKey('companion_hover_preview_card_${doc.id}'),
            doc: doc,
            palette: palette,
            badgeLabel: badgeLabel,
          ),
        ),
      ),
    );

    _HoverPreviewOverlayCoordinator.show(
      owner: this,
      overlay: overlay,
      entry: entry,
    );
  }

  @override
  Widget build(BuildContext context) {
    final doc = widget.doc;
    final palette = widget.palette;
    final isSelected = widget.isSelected;
    final progress = doc.readingProgress.clamp(0.0, 1.0);
    final isUnread = doc.location == 'new' && progress < 0.05;

    final readingTimeLabel =
        ReadingCompanionArticleTile.formatReadingTimeLabel(doc);
    final dateLabel = ReadingCompanionArticleTile.formatCompactDateLabel(doc);
    final domainLabel = doc.displayDomain.trim();
    final rawAuthor = (doc.author ?? '').trim();
    final showAuthor = rawAuthor.isNotEmpty &&
        rawAuthor.toLowerCase() != domainLabel.toLowerCase() &&
        rawAuthor.toLowerCase() != (doc.siteName ?? '').trim().toLowerCase();

    final metaParts = <String>[
      if (domainLabel.isNotEmpty) domainLabel,
      if (showAuthor) rawAuthor,
      if (readingTimeLabel.isNotEmpty) readingTimeLabel,
    ];
    final metaLine = metaParts.join(' · ');
    final summaryText = ReadingCompanionArticleTile.cleanSummaryExcerpt(doc);

    final allTags = doc.tags
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .toList(growable: false);

    final selectedFill = Color.alphaBlend(
      palette.accent.withValues(alpha: palette.isDark ? 0.18 : 0.10),
      palette.surface.withValues(alpha: palette.isDark ? 0.94 : 0.96),
    );
    final hoveredFill = palette.surface.withValues(
      alpha: palette.isDark ? 0.56 : 0.64,
    );
    final bgColor = isSelected
        ? selectedFill
        : (_isHovered ? hoveredFill : Colors.transparent);

    final borderCol = isSelected
        ? palette.accent.withValues(alpha: palette.isDark ? 0.44 : 0.34)
        : (_isHovered
            ? palette.border.withValues(alpha: palette.isDark ? 0.58 : 0.78)
            : Colors.transparent);

    final rowDividerColor = palette.isDark
        ? palette.border.withValues(alpha: 0.85)
        : Color.alphaBlend(
            palette.textPrimary.withValues(alpha: 0.075),
            palette.border,
          ).withValues(alpha: 0.85);

    final showRestoreAction =
        widget.onMove != null && doc.location == 'trash';
    final showLaterAction = widget.onMove != null &&
        doc.location != 'later' &&
        doc.location != 'trash';
    final showArchiveAction = widget.onMove != null &&
        doc.location != 'archive' &&
        doc.location != 'trash';
    final showTrashBtn = widget.onMove != null &&
        widget.showTrashAction &&
        doc.location != 'trash';
    final hasQuickActions = showRestoreAction ||
        showLaterAction ||
        showArchiveAction ||
        showTrashBtn;

    final capsuleBg = Color.alphaBlend(
      palette.surface.withValues(alpha: palette.isDark ? 0.94 : 0.96),
      palette.background,
    );

    final tagChipBg = Color.alphaBlend(
      palette.textPrimary.withValues(alpha: palette.isDark ? 0.10 : 0.065),
      palette.surface.withValues(alpha: palette.isDark ? 0.72 : 0.88),
    );

    final actionItems = <Widget>[];
    void addActionButton({
      required IconData icon,
      required String tooltip,
      required Color color,
      required VoidCallback onTap,
    }) {
      if (actionItems.isNotEmpty) {
        actionItems.add(
          Container(
            width: 1,
            height: 11,
            color: palette.border.withValues(alpha: 0.75),
          ),
        );
      }
      actionItems.add(
        _HoverMicroAction(
          icon: icon,
          tooltip: tooltip,
          color: color,
          palette: palette,
          onTap: () {
            _cancelAndDismissPreview();
            onTap();
          },
        ),
      );
    }

    if (showRestoreAction) {
      addActionButton(
        icon: LucideIcons.inbox,
        tooltip: '恢复至收件箱',
        color: palette.success,
        onTap: () => widget.onMove!('new'),
      );
    }
    if (showLaterAction) {
      addActionButton(
        icon: LucideIcons.clock,
        tooltip: '稍后读',
        color: palette.textSecondary,
        onTap: () => widget.onMove!('later'),
      );
    }
    if (showArchiveAction) {
      addActionButton(
        icon: LucideIcons.archive,
        tooltip: '归档',
        color: palette.textSecondary,
        onTap: () => widget.onMove!('archive'),
      );
    }
    if (showTrashBtn) {
      addActionButton(
        icon: LucideIcons.trash2,
        tooltip: '移入垃圾箱',
        color: palette.danger,
        onTap: () => widget.onMove!('trash'),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          key: isSelected
              ? ValueKey('companion_selected_tab_${doc.id}')
              : null,
          // Locked constant vertical padding across idle / hovered / selected
          // so neither hovering nor switching active articles ever shifts row height.
          padding: const EdgeInsets.symmetric(
            horizontal: 8,
            vertical: 2.0,
          ),
          child: Listener(
            onPointerSignal: (_) => _cancelAndDismissPreview(),
            child: MouseRegion(
              onEnter: (_) => _handleMouseEnter(),
              onExit: (_) => _handleMouseExit(),
              child: AnimatedContainer(
                key: isSelected
                    ? ValueKey('companion_selected_surface_${doc.id}')
                    : ValueKey('companion_unselected_surface_${doc.id}'),
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOutCubic,
                decoration: BoxDecoration(
                  color: bgColor,
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(color: borderCol, width: 1.0),
                  boxShadow: isSelected
                      ? [
                          BoxShadow(
                            color: Colors.black.withValues(
                              alpha: palette.isDark ? 0.24 : 0.06,
                            ),
                            blurRadius: 10,
                            offset: const Offset(0, 2),
                          ),
                        ]
                      : (_isHovered
                          ? [
                              BoxShadow(
                                color: Colors.black.withValues(
                                  alpha: palette.isDark ? 0.14 : 0.035,
                                ),
                                blurRadius: 8,
                                offset: const Offset(0, 1.5),
                              ),
                            ]
                          : null),
                ),
                child: Stack(
                  children: [
                    Material(
                      color: Colors.transparent,
                      borderRadius: BorderRadius.circular(11),
                      child: InkWell(
                        onTap: () {
                          _cancelAndDismissPreview();
                          widget.onTap();
                        },
                        borderRadius: BorderRadius.circular(11),
                        hoverColor: Colors.transparent,
                        child: Stack(
                          children: [
                            // Refined rounded 3.5px theme-accent left indicator bar on selected row
                            Positioned(
                              left: 3.5,
                              top: 12,
                              bottom: 12,
                              width: 3.5,
                              child: IgnorePointer(
                                child: AnimatedOpacity(
                                  opacity: isSelected ? 1.0 : 0.0,
                                  duration: const Duration(milliseconds: 160),
                                  curve: Curves.easeOutCubic,
                                  child: AnimatedScale(
                                    scale: isSelected ? 1.0 : 0.65,
                                    duration: const Duration(milliseconds: 180),
                                    curve: Curves.easeOutCubic,
                                    child: DecoratedBox(
                                      decoration: BoxDecoration(
                                        color: palette.accent,
                                        borderRadius: BorderRadius.circular(999),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            Padding(
                              // Official Readwise Reader ~114px airy row pitch (3 single lines + generous progress baseline)
                              padding: const EdgeInsets.fromLTRB(13, 14, 13, 10),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.only(top: 2.0),
                                    child: _CompanionCoverThumbnail(
                                      doc: doc,
                                      isSelected: isSelected,
                                      isHovered: _isHovered,
                                      isUnread: isUnread,
                                      palette: palette,
                                    ),
                                  ),
                                  const SizedBox(width: 13),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        // Line 1: Strictly 1-line Title + right-aligned compact date
                                        SizedBox(
                                          height: 21,
                                          child: Row(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.center,
                                            children: [
                                              Expanded(
                                                child: Text(
                                                  doc.title.trim().isEmpty
                                                      ? '无标题文档'
                                                      : doc.title.trim(),
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    fontSize: 14.2,
                                                    height: 1.25,
                                                    fontWeight: isSelected
                                                        ? FontWeight.w700
                                                        : FontWeight.w600,
                                                    color: isSelected
                                                        ? palette.textPrimary
                                                        : (progress >= 0.96
                                                            ? palette
                                                                .textSecondary
                                                            : palette
                                                                .textPrimary),
                                                  ),
                                                ),
                                              ),
                                              if (dateLabel.isNotEmpty) ...[
                                                const SizedBox(width: 8),
                                                Text(
                                                  dateLabel,
                                                  maxLines: 1,
                                                  style: TextStyle(
                                                    fontSize: 11.0,
                                                    fontWeight: FontWeight.w400,
                                                    color: palette.textMuted
                                                        .withValues(
                                                      alpha: 0.85,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ],
                                          ),
                                        ),
                                        // Line 2: Strictly 1-line cleaned summary excerpt
                                        if (summaryText != null) ...[
                                          const SizedBox(height: 4.0),
                                          SizedBox(
                                            height: 18,
                                            child: Align(
                                              alignment: Alignment.centerLeft,
                                              child: Text(
                                                summaryText,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 12.4,
                                                  height: 1.25,
                                                  color: palette.textSecondary
                                                      .withValues(
                                                    alpha: palette.isDark
                                                        ? 0.82
                                                        : 0.86,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                        const SizedBox(height: 5.5),
                                        // Line 3: Strictly 1-line Meta + inline Badges & Tag Pills
                                        // (prioritizes readable domain + reading time; never crushes domain to "x.")
                                        SizedBox(
                                          height: 20,
                                          child: _CompactMetaAndChipsLine(
                                            doc: doc,
                                            metaLine: metaLine,
                                            badgeLabel: widget.badgeLabel,
                                            tags: allTags,
                                            isSelected: isSelected,
                                            tagChipBg: tagChipBg,
                                            palette: palette,
                                            onTagTap: widget.onTagTap,
                                          ),
                                        ),
                                        // Line 4: Always-visible Official Readwise Reader reading progress bar
                                        // with generous 12.5px breathing room below Line 3!
                                        const SizedBox(height: 12.5),
                                        _InlineReaderProgressBar(
                                          key: ValueKey(
                                            'companion_progress_bar_${doc.id}',
                                          ),
                                          progress: progress,
                                          trackColor: rowDividerColor,
                                          isSelected: isSelected,
                                          palette: palette,
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    // Floating quick-action capsule overlay centered on Line 3, well clear of the progress bar!
                    if (hasQuickActions)
                      Positioned(
                        right: 11,
                        bottom: 20,
                        child: IgnorePointer(
                          ignoring: !_isHovered,
                          child: AnimatedSlide(
                            offset: _isHovered
                                ? Offset.zero
                                : const Offset(0.10, 0),
                            duration: const Duration(milliseconds: 170),
                            curve: Curves.easeOutCubic,
                            child: AnimatedOpacity(
                              opacity: _isHovered ? 1.0 : 0.0,
                              duration: const Duration(milliseconds: 150),
                              curve: Curves.easeOut,
                              child: Container(
                                key: ValueKey(
                                  'companion_hover_actions_${doc.id}',
                                ),
                                decoration: BoxDecoration(
                                  color: capsuleBg,
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: palette.border.withValues(
                                      alpha: palette.isDark ? 0.85 : 0.95,
                                    ),
                                    width: 1.0,
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: Colors.black.withValues(
                                        alpha: palette.isDark ? 0.28 : 0.08,
                                      ),
                                      blurRadius: 8,
                                      offset: const Offset(0, 2),
                                    ),
                                  ],
                                ),
                                child: Material(
                                  type: MaterialType.transparency,
                                  borderRadius: BorderRadius.circular(999),
                                  clipBehavior: Clip.antiAlias,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: actionItems,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Strictly single-line Line 3 combining Source icon + `domain · author · readingTime`
/// alongside inline `严选`, `AI 博客`, `🖍️`, and grey Tag pills without EVER crushing the
/// domain down to `"x."` or slicing a tag pill mid-character.
class _CompactMetaAndChipsLine extends StatelessWidget {
  final DocumentMeta doc;
  final String metaLine;
  final String? badgeLabel;
  final List<String> tags;
  final bool isSelected;
  final Color tagChipBg;
  final ReaderPalette palette;
  final void Function(String tag)? onTagTap;

  const _CompactMetaAndChipsLine({
    required this.doc,
    required this.metaLine,
    required this.badgeLabel,
    required this.tags,
    required this.isSelected,
    required this.tagChipBg,
    required this.palette,
    this.onTagTap,
  });

  double _measureText(
    BuildContext context,
    String text,
    TextStyle style,
  ) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      maxLines: 1,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    return painter.width;
  }

  @override
  Widget build(BuildContext context) {
    final metaStyle = TextStyle(
      fontSize: 11.2,
      fontWeight: isSelected ? FontWeight.w500 : FontWeight.w400,
      color: isSelected ? palette.textSecondary : palette.textMuted,
    );
    final chipTextStyle = TextStyle(
      fontSize: 10.0,
      fontWeight: FontWeight.w500,
      color: palette.textSecondary,
    );
    final accentChipTextStyle = TextStyle(
      fontSize: 10.0,
      fontWeight: FontWeight.w600,
      color: palette.accent,
    );

    final hasAnyChip = badgeLabel != null ||
        doc.hasBlog ||
        doc.highlightsCount > 0 ||
        tags.isNotEmpty;

    return LayoutBuilder(
      builder: (context, constraints) {
        const iconAndGap = 18.5;
        final available =
            (constraints.maxWidth - iconAndGap).clamp(0.0, double.infinity);

        if (!hasAnyChip) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              _SourceMicroIcon(doc: doc, palette: palette),
              const SizedBox(width: 5.0),
              Expanded(
                child: Text(
                  metaLine,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: metaStyle,
                ),
              ),
            ],
          );
        }

        // Guarantee domain + reading time at least ~54% on desktop (`>= 220px`) so it never crushes to "x.",
        // while reserving priority room on narrow iPhone duo split panes (`< 220px`) so `严选 XX%` stays visible!
        final naturalMetaW = _measureText(context, metaLine, metaStyle) + 2.0;
        final priorityBadgeW = badgeLabel != null
            ? _measureText(context, badgeLabel!, accentChipTextStyle) + 12.0
            : 0.0;
        final double maxMetaW;
        if (badgeLabel != null &&
            available < 220.0 &&
            available >= priorityBadgeW + 52.0) {
          maxMetaW = (available - priorityBadgeW - 8.0).clamp(44.0, available);
        } else {
          maxMetaW = (available * 0.56).clamp(
            available < 140.0 ? available : 140.0,
            available,
          );
        }
        final allocatedMetaW = naturalMetaW.clamp(0.0, maxMetaW);
        var chipBudget =
            (available - allocatedMetaW - 7.0).clamp(0.0, available);

        final visibleChips = <Widget>[];
        bool tryAddChip(double width, Widget widget) {
          final needed = visibleChips.isEmpty ? width : width + 4.5;
          if (needed > chipBudget) return false;
          if (visibleChips.isNotEmpty) {
            visibleChips.add(const SizedBox(width: 4.5));
          }
          visibleChips.add(widget);
          chipBudget -= needed;
          return true;
        }

        if (badgeLabel != null) {
          final w = _measureText(context, badgeLabel!, accentChipTextStyle) + 11.0;
          tryAddChip(
            w,
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1.0),
              decoration: BoxDecoration(
                color: isSelected
                    ? palette.accent.withValues(
                        alpha: palette.isDark ? 0.24 : 0.14,
                      )
                    : palette.accent.withValues(
                        alpha: palette.isDark ? 0.16 : 0.09,
                      ),
                borderRadius: BorderRadius.circular(4.0),
              ),
              child: Text(
                badgeLabel!,
                maxLines: 1,
                style: accentChipTextStyle,
              ),
            ),
          );
        }

        if (doc.hasBlog) {
          final w = _measureText(context, 'AI 博客', accentChipTextStyle) + 23.0;
          tryAddChip(
            w,
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1.0),
              decoration: BoxDecoration(
                color: palette.accentSoft,
                borderRadius: BorderRadius.circular(4.0),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(LucideIcons.sparkles, size: 9.0, color: palette.accent),
                  const SizedBox(width: 2.5),
                  Text('AI 博客', maxLines: 1, style: accentChipTextStyle),
                ],
              ),
            ),
          );
        }

        if (doc.highlightsCount > 0) {
          const hlStyle = TextStyle(
            fontSize: 10.0,
            fontWeight: FontWeight.w700,
            color: Color(0xFFD97706),
          );
          final label = '${doc.highlightsCount}';
          final w = _measureText(context, label, hlStyle) + 22.0;
          tryAddChip(
            w,
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5.0, vertical: 1.0),
              decoration: BoxDecoration(
                color: const Color(0xFFF59E0B).withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(4.0),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    LucideIcons.highlighter,
                    size: 9.0,
                    color: Color(0xFFD97706),
                  ),
                  const SizedBox(width: 2.0),
                  Text(label, maxLines: 1, style: hlStyle),
                ],
              ),
            ),
          );
        }

        var shownTagCount = 0;
        for (var i = 0; i < tags.length; i++) {
          final tag = tags[i];
          final remainingAfter = tags.length - i - 1;
          final w = _measureText(context, tag, chipTextStyle) + 11.0;
          // Reserve ~24px for `+N` overflow badge if more tags follow
          final reserve = remainingAfter > 0 ? 25.0 : 0.0;
          final needed = (visibleChips.isEmpty ? w : w + 4.5) + reserve;
          if (needed > chipBudget) break;

          final pill = Container(
            padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1.0),
            decoration: BoxDecoration(
              color: tagChipBg,
              borderRadius: BorderRadius.circular(4.0),
            ),
            child: Text(tag, maxLines: 1, style: chipTextStyle),
          );
          final chipWidget = onTagTap != null
              ? GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onTagTap!(tag),
                  child: pill,
                )
              : pill;
          if (tryAddChip(w, chipWidget)) {
            shownTagCount++;
          } else {
            break;
          }
        }

        final hiddenTags = tags.length - shownTagCount;
        if (hiddenTags > 0) {
          final moreLabel = '+$hiddenTags';
          final moreW = _measureText(context, moreLabel, chipTextStyle) + 10.0;
          tryAddChip(
            moreW,
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5.0, vertical: 1.0),
              decoration: BoxDecoration(
                color: tagChipBg,
                borderRadius: BorderRadius.circular(4.0),
              ),
              child: Text(
                moreLabel,
                maxLines: 1,
                style: chipTextStyle.copyWith(color: palette.textMuted),
              ),
            ),
          );
        }

        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            _SourceMicroIcon(doc: doc, palette: palette),
            const SizedBox(width: 5.0),
            if (visibleChips.isEmpty)
              Expanded(
                child: Text(
                  metaLine,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: metaStyle,
                ),
              )
            else ...[
              Flexible(
                fit: FlexFit.loose,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: allocatedMetaW),
                  child: Text(
                    metaLine,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: metaStyle,
                  ),
                ),
              ),
              const SizedBox(width: 7.0),
              ...visibleChips,
            ],
          ],
        );
      },
    );
  }
}

/// Light frosted popover preview card revealed after 400ms mouse dwell on a compact row:
/// shows full multi-line title, expanded summary (up to 5 lines), full metadata/stats,
/// and ALL unwrapped tag pills without redundant cover artwork or layout jitter.
class _ArticleHoverPreviewCard extends StatelessWidget {
  final DocumentMeta doc;
  final ReaderPalette palette;
  final String? badgeLabel;

  const _ArticleHoverPreviewCard({
    super.key,
    required this.doc,
    required this.palette,
    this.badgeLabel,
  });

  String _formatWordCount(int words) {
    if (words <= 0) return '';
    if (words >= 1000) {
      return '${(words / 1000).toStringAsFixed(1)}k 字';
    }
    return '$words 字';
  }

  @override
  Widget build(BuildContext context) {
    final summary = ReadingCompanionArticleTile.cleanSummaryExcerpt(doc);
    final readingTime = ReadingCompanionArticleTile.formatReadingTimeLabel(doc);
    final dateLabel = ReadingCompanionArticleTile.formatCompactDateLabel(doc);
    final wordLabel = _formatWordCount(doc.wordCount);
    final domain = doc.displayDomain.trim();
    final author = (doc.author ?? '').trim();
    final showAuthor =
        author.isNotEmpty && author.toLowerCase() != domain.toLowerCase();
    final progress = doc.readingProgress.clamp(0.0, 1.0);
    final progressPct = (progress * 100).round();
    final tags =
        doc.tags.map((t) => t.trim()).where((t) => t.isNotEmpty).toList();

    final surfaceBg = Color.alphaBlend(
      palette.surface.withValues(alpha: palette.isDark ? 0.93 : 0.96),
      palette.background,
    );
    final tagChipBg = Color.alphaBlend(
      palette.textPrimary.withValues(alpha: palette.isDark ? 0.11 : 0.065),
      palette.surface,
    );

    final statsParts = <String>[
      if (wordLabel.isNotEmpty) wordLabel,
      if (readingTime.isNotEmpty) readingTime,
      if (progress >= 0.02 && progress < 0.96) '已读 $progressPct%',
    ];

    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0.0, end: 1.0),
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOutCubic,
      builder: (context, t, child) {
        return Opacity(
          opacity: t,
          child: Transform.translate(
            offset: Offset((1.0 - t) * -6.0, 0),
            child: Transform.scale(
              scale: 0.98 + (0.02 * t),
              alignment: Alignment.centerLeft,
              child: child,
            ),
          ),
        );
      },
      child: Material(
        type: MaterialType.transparency,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(
                  alpha: palette.isDark ? 0.42 : 0.14,
                ),
                blurRadius: 24,
                offset: const Offset(0, 8),
              ),
              BoxShadow(
                color: Colors.black.withValues(
                  alpha: palette.isDark ? 0.18 : 0.05,
                ),
                blurRadius: 6,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
              child: Container(
                padding: const EdgeInsets.fromLTRB(15, 13, 15, 13),
                decoration: BoxDecoration(
                  color: surfaceBg,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: palette.border.withValues(
                      alpha: palette.isDark ? 0.85 : 0.95,
                    ),
                    width: 1.0,
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 1. Source eyebrow + author + date
                    Row(
                      children: [
                        _SourceMicroIcon(doc: doc, palette: palette),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            [
                              if (domain.isNotEmpty) domain,
                              if (showAuthor) author,
                            ].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.4,
                              fontWeight: FontWeight.w500,
                              color: palette.textMuted,
                            ),
                          ),
                        ),
                        if (dateLabel.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          Text(
                            dateLabel,
                            style: TextStyle(
                              fontSize: 11.0,
                              color: palette.textMuted,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 7),
                    // 2. Full untruncated Title
                    Text(
                      doc.title.trim().isEmpty ? '无标题文档' : doc.title.trim(),
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14.3,
                        height: 1.38,
                        fontWeight: FontWeight.w700,
                        color: palette.textPrimary,
                      ),
                    ),
                    // 3. Expanded summary (up to 5 lines)
                    if (summary != null) ...[
                      const SizedBox(height: 7),
                      Text(
                        summary,
                        maxLines: 5,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.3,
                          height: 1.50,
                          color: palette.textSecondary,
                        ),
                      ),
                    ],
                    // 4. Subtle divider + stats & special badges
                    const SizedBox(height: 10),
                    Container(
                      height: 1,
                      color: palette.border.withValues(alpha: 0.55),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 5,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (statsParts.isNotEmpty)
                          Text(
                            statsParts.join(' · '),
                            style: TextStyle(
                              fontSize: 11.2,
                              fontWeight: FontWeight.w500,
                              color: palette.textMuted,
                            ),
                          ),
                        if (badgeLabel != null)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: palette.accent.withValues(
                                alpha: palette.isDark ? 0.20 : 0.11,
                              ),
                              borderRadius: BorderRadius.circular(4.5),
                            ),
                            child: Text(
                              badgeLabel!,
                              style: TextStyle(
                                fontSize: 10.4,
                                fontWeight: FontWeight.w600,
                                color: palette.accent,
                              ),
                            ),
                          ),
                        if (doc.hasBlog)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: palette.accentSoft,
                              borderRadius: BorderRadius.circular(4.5),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  LucideIcons.sparkles,
                                  size: 10,
                                  color: palette.accent,
                                ),
                                const SizedBox(width: 3),
                                Text(
                                  'AI 博客',
                                  style: TextStyle(
                                    fontSize: 10.4,
                                    fontWeight: FontWeight.w600,
                                    color: palette.accent,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        if (doc.highlightsCount > 0)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF59E0B)
                                  .withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(4.5),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  LucideIcons.highlighter,
                                  size: 10,
                                  color: Color(0xFFD97706),
                                ),
                                const SizedBox(width: 3),
                                Text(
                                  '${doc.highlightsCount} 处划线',
                                  style: const TextStyle(
                                    fontSize: 10.4,
                                    fontWeight: FontWeight.w700,
                                    color: Color(0xFFD97706),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                    // 5. All unwrapped Tag pills
                    if (tags.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 5,
                        runSpacing: 5,
                        children: tags
                            .map(
                              (tag) => Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6.5,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: tagChipBg,
                                  borderRadius: BorderRadius.circular(4.5),
                                ),
                                child: Text(
                                  tag,
                                  style: TextStyle(
                                    fontSize: 10.6,
                                    fontWeight: FontWeight.w500,
                                    color: palette.textSecondary,
                                  ),
                                ),
                              ),
                            )
                            .toList(growable: false),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SourceMicroIcon extends StatelessWidget {
  final DocumentMeta doc;
  final ReaderPalette palette;

  const _SourceMicroIcon({
    required this.doc,
    required this.palette,
  });

  @override
  Widget build(BuildContext context) {
    final dom = doc.displayDomain.toLowerCase();
    if (dom == 'x.com' || dom.endsWith('.x.com') || dom.contains('twitter.com')) {
      return Container(
        width: 13.5,
        height: 13.5,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: palette.isDark
              ? Colors.white.withValues(alpha: 0.90)
              : const Color(0xFF18181B),
          borderRadius: BorderRadius.circular(3.0),
        ),
        child: Text(
          '𝕏',
          style: TextStyle(
            fontSize: 9.0,
            height: 1.0,
            fontWeight: FontWeight.w800,
            color: palette.isDark ? const Color(0xFF18181B) : Colors.white,
          ),
        ),
      );
    }

    final IconData iconData;
    if (doc.isVideo) {
      iconData = LucideIcons.video;
    } else if (doc.category == 'book' || doc.category == 'epub') {
      iconData = LucideIcons.bookOpen;
    } else if (doc.category == 'rss' || doc.location == 'feed') {
      iconData = LucideIcons.rss;
    } else {
      iconData = LucideIcons.fileText;
    }

    return Icon(
      iconData,
      size: 12.2,
      color: palette.textMuted.withValues(alpha: 0.85),
    );
  }
}

/// Official Readwise Reader-style always-visible reading progress bar sitting right inside
/// the row's text column under Line 3:
/// - Unread (`< 1.5%`): calm `1.2px` neutral track doubling as the row's bottom baseline.
/// - In progress: sleek `2.2px` cyan -> indigo -> violet gradient bar matching Official Reader.
/// - Finished (`>= 96%`): fresh emerald gradient.
/// - Always visible on idle, hovered, AND selected rows with fixed `3.0px` height (`0.00px` jitter).
class _InlineReaderProgressBar extends StatelessWidget {
  final double progress;
  final Color trackColor;
  final bool isSelected;
  final ReaderPalette palette;

  const _InlineReaderProgressBar({
    super.key,
    required this.progress,
    required this.trackColor,
    required this.isSelected,
    required this.palette,
  });

  @override
  Widget build(BuildContext context) {
    final clamped = progress.clamp(0.0, 1.0);
    final hasProgress = clamped >= 0.015;
    final isDone = clamped >= 0.96;

    final effectiveTrackColor = isSelected
        ? palette.accent.withValues(alpha: palette.isDark ? 0.22 : 0.18)
        : trackColor;

    final Gradient fillGradient = isDone
        ? const LinearGradient(
            colors: [Color(0xFF10B981), Color(0xFF34D399)],
          )
        : LinearGradient(
            colors: palette.isDark
                ? const [
                    Color(0xFF38BDF8),
                    Color(0xFF818CF8),
                    Color(0xFFA78BFA),
                  ]
                : const [
                    Color(0xFF38BDF8),
                    Color(0xFF6366F1),
                    Color(0xFF8B5CF6),
                  ],
          );

    return SizedBox(
      height: 3.0,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final trackWidth = constraints.maxWidth.clamp(0.0, double.infinity);
          final fillWidth =
              hasProgress ? (trackWidth * clamped).clamp(6.0, trackWidth) : 0.0;

          return Stack(
            alignment: Alignment.centerLeft,
            children: [
              Container(
                height: 1.2,
                decoration: BoxDecoration(
                  color: effectiveTrackColor,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              if (hasProgress)
                AnimatedContainer(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  width: fillWidth,
                  height: 2.2,
                  decoration: BoxDecoration(
                    gradient: fillGradient,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _CompanionCoverThumbnail extends StatelessWidget {
  final DocumentMeta doc;
  final bool isSelected;
  final bool isHovered;
  final bool isUnread;
  final ReaderPalette palette;

  const _CompanionCoverThumbnail({
    required this.doc,
    required this.isSelected,
    this.isHovered = false,
    required this.isUnread,
    required this.palette,
  });

  static const List<Color> _editorialTints = [
    Color(0xFF3B6E8C),
    Color(0xFF8C5A3C),
    Color(0xFF4A7856),
    Color(0xFF6B5288),
    Color(0xFF8A4B5C),
    Color(0xFF3D7474),
  ];

  static Map<String, String> _imageHeaders(String imgUrl) {
    final lower = imgUrl.toLowerCase();
    if (lower.contains('qpic.cn') || lower.contains('qq.com')) {
      return const {'Referer': 'https://mp.weixin.qq.com/'};
    }
    if (lower.contains('zhimg.com') || lower.contains('zhihu.com')) {
      return const {'Referer': 'https://www.zhihu.com/'};
    }
    if (lower.contains('hdslb.com') || lower.contains('bilibili.com')) {
      return const {'Referer': 'https://www.bilibili.com/'};
    }
    return const {};
  }

  @override
  Widget build(BuildContext context) {
    final rawUrl = (doc.imageUrl ?? '').trim();
    final hasValidHttpUrl =
        rawUrl.startsWith('http://') || rawUrl.startsWith('https://');
    final hasLocalFile = !hasValidHttpUrl &&
        !kIsWeb &&
        rawUrl.isNotEmpty &&
        File(rawUrl).existsSync();
    final hasImage = hasValidHttpUrl || hasLocalFile;
    final domain = doc.displayDomain;
    final tint =
        _editorialTints[domain.hashCode.abs() % _editorialTints.length];

    Widget fallbackBox() {
      final glyph = _extractMonogram(doc);
      return Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              tint.withValues(alpha: palette.isDark ? 0.38 : 0.18),
              tint.withValues(alpha: palette.isDark ? 0.22 : 0.09),
            ],
          ),
        ),
        child: Center(
          child: doc.isVideo
              ? Icon(LucideIcons.play, size: 18, color: tint)
              : Text(
                  glyph,
                  style: TextStyle(
                    fontSize: 16.0,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.4,
                    color: palette.isDark
                        ? Colors.white.withValues(alpha: 0.86)
                        : tint,
                  ),
                ),
        ),
      );
    }

    return Stack(
      clipBehavior: Clip.none,
      children: [
        AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          width: 58,
          height: 58,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(9.0),
            border: Border.all(
              color: isSelected
                  ? palette.accent.withValues(alpha: 0.45)
                  : (isHovered
                      ? palette.accent.withValues(alpha: 0.24)
                      : palette.border.withValues(alpha: 0.55)),
              width: 1.0,
            ),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8.0),
            child: Stack(
              fit: StackFit.expand,
              children: [
                AnimatedScale(
                  scale: isHovered ? 1.045 : 1.0,
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  child: hasValidHttpUrl
                      ? CachedNetworkImage(
                          imageUrl: rawUrl,
                          httpHeaders: _imageHeaders(rawUrl),
                          fit: BoxFit.cover,
                          memCacheWidth: 200,
                          fadeInDuration: const Duration(milliseconds: 140),
                          placeholder: (_, __) => fallbackBox(),
                          errorWidget: (_, __, ___) => fallbackBox(),
                        )
                      : (hasLocalFile
                          ? Image.file(
                              File(rawUrl),
                              fit: BoxFit.cover,
                            )
                          : fallbackBox()),
                ),
                if (doc.isVideo && hasImage)
                  Align(
                    alignment: Alignment.bottomRight,
                    child: Container(
                      margin: const EdgeInsets.all(3.0),
                      padding: const EdgeInsets.all(2.5),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.65),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        LucideIcons.play,
                        size: 10,
                        color: Colors.white,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        // Official Reader-style unread dot on thumbnail top-left corner (never collides with video play badge!)
        if (isUnread && !isSelected)
          Positioned(
            left: -2.5,
            top: -2.5,
            child: Container(
              width: 8.5,
              height: 8.5,
              decoration: BoxDecoration(
                color: palette.accent,
                shape: BoxShape.circle,
                border: Border.all(color: palette.surface, width: 1.5),
              ),
            ),
          ),
      ],
    );
  }

  String _extractMonogram(DocumentMeta d) {
    final site = (d.siteName ?? '').trim();
    if (site.isNotEmpty) {
      return site.characters.first.toUpperCase();
    }
    final dom = d.displayDomain.replaceFirst(RegExp(r'^www\.'), '').trim();
    if (dom.isNotEmpty) {
      return dom.characters.first.toUpperCase();
    }
    final t = d.title.trim();
    return t.isNotEmpty ? t.characters.first.toUpperCase() : 'R';
  }
}

class _HoverMicroAction extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final Color color;
  final ReaderPalette palette;
  final VoidCallback onTap;

  const _HoverMicroAction({
    required this.icon,
    required this.tooltip,
    required this.color,
    required this.palette,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        hoverColor: palette.accent.withValues(alpha: 0.12),
        splashColor: palette.accent.withValues(alpha: 0.16),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 4.5),
          child: Icon(icon, size: 12.5, color: color),
        ),
      ),
    );
  }
}

/// Reading-mode companion pane for the `探索` (`home`) tab whenever an article is open:
/// - Hides the date, weekday (`星期X`), and world masterpiece exhibition placard completely.
/// - Strictly respects the entry context (`homeCompanionSourceModeProvider`):
///   * `'work_radar'`: Shows ONLY curated `课题严选` articles with an editorial "已经到底了 · 返回探索页面查看更多" footer (NEVER concatenates full library!).
///   * `'explore'`: Shows regular Explore gallery articles without mixing unrelated lists.
class HomeReadingCompanionPane extends ConsumerStatefulWidget {
  final void Function(DocumentMeta doc) onOpenDocument;
  final VoidCallback? onCollapsePane;
  final bool isDockedToReader;

  const HomeReadingCompanionPane({
    super.key,
    required this.onOpenDocument,
    this.onCollapsePane,
    this.isDockedToReader = true,
  });

  @override
  ConsumerState<HomeReadingCompanionPane> createState() =>
      _HomeReadingCompanionPaneState();
}

class _HomeReadingCompanionPaneState
    extends ConsumerState<HomeReadingCompanionPane> {
  final ScrollController _scrollController = ScrollController();
  final ListController _listController = ListController();
  final TextEditingController _searchController = TextEditingController();

  bool _showSearch = false;
  String _localQuery = '';
  String? _lastAutoScrolledDocId;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScrollPagination);
  }

  @override
  void dispose() {
    _listController.dispose();
    _scrollController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _onScrollPagination() {
    if (!_scrollController.hasClients) return;
    // Never paginate full library while viewing strictly curated `课题严选` list!
    if (ref.read(homeCompanionSourceModeProvider) == 'work_radar') return;
    final pos = _scrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 260) {
      ref.read(documentListProvider.notifier).loadMore();
    }
  }

  void _returnToExploreGallery() {
    ReaderHaptics.lightTap();
    ref.read(rightInspectorTabProvider.notifier).state = null;
    ref.read(homeCompanionRetainedAfterTriageProvider.notifier).state = false;
    ref.read(activeDocumentProvider.notifier).selectDocument(null);
  }

  List<({DocumentMeta doc, String? badge})> _buildCompanionItems(
    ActiveDocumentState activeDoc,
    List<DocumentMeta> libraryItems, {
    required bool isWorkRadarMode,
    required List<WorkRecommendationModel> recommendations,
    String? justArchivedId,
  }) {
    final seen = <String>{};
    final items = <({DocumentMeta doc, String? badge})>[];
    final workBadgeById = <String, String>{};

    for (final rec in recommendations) {
      // Compact, calm micro-pill (`严选 95%`) placed quietly on the bottom meta line
      workBadgeById[rec.document.id] = '严选 ${rec.score}%';
    }

    if (isWorkRadarMode) {
      // STRICT `课题严选` mode: ONLY curated topic articles, NEVER append full library!
      for (final rec in recommendations) {
        if (rec.document.location == 'trash' ||
            rec.document.location == 'archive' ||
            rec.document.id == justArchivedId) {
          continue;
        }
        if (seen.add(rec.document.id)) {
          items.add((doc: rec.document, badge: workBadgeById[rec.document.id]));
        }
      }
    } else {
      // Regular Explore gallery mode: ONLY regular explore items (never mix work recs)
      for (final item in libraryItems) {
        if (item.location == 'trash' ||
            item.location == 'archive' ||
            item.id == justArchivedId) {
          continue;
        }
        if (seen.add(item.id)) {
          items.add((doc: item, badge: workBadgeById[item.id]));
        }
      }
      final openMeta = activeDoc.doc?.meta;
      if (openMeta != null &&
          openMeta.location != 'trash' &&
          openMeta.location != 'archive' &&
          openMeta.id != justArchivedId &&
          seen.add(openMeta.id)) {
        items.insert(
          0,
          (doc: openMeta, badge: workBadgeById[openMeta.id]),
        );
      }
    }

    final q = _localQuery.trim().toLowerCase();
    if (q.isEmpty) return items;
    return items.where((entry) {
      final d = entry.doc;
      return d.title.toLowerCase().contains(q) ||
          (d.author?.toLowerCase().contains(q) ?? false) ||
          d.displayDomain.toLowerCase().contains(q);
    }).toList();
  }

  void _ensureSelectedVisible(
    String? selectedId,
    List<({DocumentMeta doc, String? badge})> items,
  ) {
    if (selectedId == null || selectedId == _lastAutoScrolledDocId) return;
    final idx = items.indexWhere((e) => e.doc.id == selectedId);
    if (idx < 0) return;
    _lastAutoScrolledDocId = selectedId;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_listController.isAttached &&
          _scrollController.hasClients &&
          _scrollController.position.maxScrollExtent > 0) {
        final visibleRange = _listController.visibleRange;
        final alreadyInView = visibleRange != null &&
            idx >= visibleRange.$1 &&
            idx <= visibleRange.$2;
        if (!alreadyInView) {
          _listController.animateToItem(
            index: idx,
            scrollController: _scrollController,
            alignment: 0.18,
            duration: (_) => const Duration(milliseconds: 240),
            curve: (_) => Curves.easeOutCubic,
          );
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
    final activeDoc = ref.watch(activeDocumentProvider);
    final listState = ref.watch(documentListProvider);
    final justArchivedId = ref.watch(lastArchivedDocProvider)?.id;
    final sourceMode = ref.watch(homeCompanionSourceModeProvider);
    final isWorkRadarMode = sourceMode == 'work_radar';
    final radar = ref.watch(workRadarRecommendationsProvider);
    final groups = radar.valueOrNull ?? const <WorkRadarTopicArticles>[];
    final topicId = isWorkRadarMode
        ? activeWorkRadarTopicId(groups, ref.watch(workRadarTopicIdProvider))
        : null;
    final recommendations = workRadarArticles(groups, topicId).take(24).toList();
    if (isWorkRadarMode) {
      ref.listen<String?>(workRadarTopicIdProvider, (_, __) {
        if (_scrollController.hasClients) _scrollController.jumpTo(0);
      });
    }
    final duoState = ref.watch(duoShellStateProvider);
    final glassActive = MasterpieceGlassScope.isActive(context);
    final mq = MediaQuery.of(context);
    final inUnifiedSheet = DockedReadingPaperScope.maybeOf(context) != null;
    final headerMetrics = DockedReadingPaperScope.maybeOf(context)?.metrics ??
        DockedReadingHeaderMetrics.compute(mq: mq, duoState: duoState);

    final items = _buildCompanionItems(
      activeDoc,
      listState.items,
      isWorkRadarMode: isWorkRadarMode,
      recommendations: recommendations,
      justArchivedId: justArchivedId,
    );
    _ensureSelectedVisible(activeDoc.selectedId, items);
    final footerText = switch ((isWorkRadarMode, items.isEmpty)) {
      (false, _) => '已经到底了',
      (true, false) => '已经到底了 · 共 ${items.length} 篇课题严选',
      _ when radar.isLoading => '正在载入课题文章…',
      _ when radar.hasError => '课题文章暂时无法载入',
      _ when _localQuery.trim().isNotEmpty => '没有符合筛选的文章',
      _ when topicId != null => '此课题暂无严选待读文章',
      _ => '暂无课题严选待读文章',
    };

    final headerRow = Row(
      children: [
        if (_showSearch) ...[
          Icon(LucideIcons.search, size: 14, color: palette.accent),
          const SizedBox(width: 6),
          Expanded(
            child: TextField(
              controller: _searchController,
              autofocus: true,
              onChanged: (v) => setState(() => _localQuery = v),
              style: TextStyle(fontSize: 12.6, color: palette.textPrimary),
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                hintText: '筛选标题或来源…',
                hintStyle: TextStyle(fontSize: 12.2, color: palette.textMuted),
              ),
            ),
          ),
          InkWell(
            onTap: () {
              ReaderHaptics.lightTap();
              _searchController.clear();
              setState(() {
                _localQuery = '';
                _showSearch = false;
              });
            },
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.all(5),
              child: Icon(LucideIcons.x, size: 14.5, color: palette.textMuted),
            ),
          ),
        ] else ...[
          Icon(
            isWorkRadarMode ? LucideIcons.target : LucideIcons.compass,
            size: 15,
            color: palette.accent,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              isWorkRadarMode ? '课题严选' : '探索待读',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: palette.textPrimary,
              ),
            ),
          ),
          Tooltip(
            message: '筛选列表文章',
            child: InkWell(
              onTap: () {
                ReaderHaptics.lightTap();
                setState(() => _showSearch = true);
              },
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.all(5),
                child: Icon(
                  LucideIcons.search,
                  size: 14.5,
                  color: _localQuery.isNotEmpty
                      ? palette.accent
                      : palette.textSecondary,
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          Tooltip(
            message: '关闭正文并返回探索画廊',
            child: GestureDetector(
              key: const ValueKey('home_companion_back_to_gallery_btn'),
              behavior: HitTestBehavior.opaque,
              onTap: _returnToExploreGallery,
              child: Container(
                height: 27,
                padding: const EdgeInsets.symmetric(horizontal: 8.5),
                decoration: BoxDecoration(
                  color: palette.surfaceElevated.withValues(
                    alpha: glassActive ? (palette.isDark ? 0.58 : 0.78) : 1.0,
                  ),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: palette.border),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      LucideIcons.layoutGrid,
                      size: 12,
                      color: palette.textSecondary,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '画廊',
                      style: TextStyle(
                        fontSize: 11.3,
                        fontWeight: FontWeight.w600,
                        color: palette.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (widget.onCollapsePane != null) ...[
            const SizedBox(width: 4),
            Tooltip(
              message: '收起左侧列表',
              child: InkWell(
                onTap: widget.onCollapsePane,
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.all(5),
                  child: Icon(
                    LucideIcons.panelLeftClose,
                    size: 14.5,
                    color: palette.textSecondary,
                  ),
                ),
              ),
            ),
          ],
        ],
      ],
    );

    final contentColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.isDockedToReader)
          DockedReadingCompanionHeaderShell(
            barKey: const ValueKey('home_companion_header_bar'),
            palette: palette,
            metrics: headerMetrics,
            child: headerRow,
          )
        else
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 10, 8),
            child: headerRow,
          ),
        if (isWorkRadarMode && groups.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 10, 2),
            child: Align(
              alignment: Alignment.centerLeft,
              child: WorkRadarTopicPicker(groups: groups),
            ),
          ),
        Expanded(
          child: ArticleSwipeGroupScope(
            child: CustomScrollView(
            controller: _scrollController,
            slivers: [
              SliverPadding(
                padding: EdgeInsets.only(
                  top: 6.0,
                  bottom: 18 + mq.padding.bottom,
                ),
                sliver: SuperSliverList.builder(
                  listController: _listController,
                  extentEstimation: (_, __) => 114.0,
                  itemCount: items.length,
                  itemBuilder: (context, index) {
                    final swipeCfg = ref.watch(
                      settingsProvider.select(
                        (s) => (s.listSwipeEnabled, s.listSwipeActions),
                      ),
                    );
                    final entry = items[index];
                    final doc = entry.doc;
                    final isSelected = doc.id == activeDoc.selectedId;
                    final nextSelected = index + 1 < items.length &&
                        items[index + 1].doc.id == activeDoc.selectedId;
                    final isLast = index == items.length - 1;
                    Future<void> handleMove(String loc) async {
                      if (isSelected && (loc == 'archive' || loc == 'trash')) {
                        await triageOpenDocument(
                          ref,
                          doc: doc,
                          targetLocation: loc,
                          isSplitTwoPaneStage: true,
                        );
                      } else {
                        if (isSelected) {
                          ref
                              .read(activeDocumentProvider.notifier)
                              .setLocalMetaLocation(loc);
                        }
                        await ref
                            .read(documentListProvider.notifier)
                            .moveDocumentsOptimistic([doc.id], loc);
                      }
                    }

                    final resolvedSwipeActions =
                        ArticleListSwipeActionIds.resolveForLocation(
                      swipeCfg.$2,
                      doc.location,
                    )
                            .map(
                              (id) => describeArticleSwipeAction(
                                id,
                                currentLocation: doc.location,
                              ),
                            )
                            .toList(growable: false);

                    return SwipeableArticleRow(
                      key: ValueKey('swipe_home_companion_${doc.id}'),
                      rowId: doc.id,
                      enabled: swipeCfg.$1,
                      actions: resolvedSwipeActions,
                      borderRadius: 11.0,
                      trayPadding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      onActionTap: (actionId) {
                        executeArticleSwipeAction(
                          context: context,
                          ref: ref,
                          doc: doc,
                          actionId: actionId,
                          onMoveLocation: handleMove,
                          onUndoMoveLocation: (prevLoc) async {
                            await ref
                                .read(documentListProvider.notifier)
                                .moveDocumentsOptimistic([doc.id], prevLoc);
                            if (ref.read(activeDocumentProvider).selectedId ==
                                doc.id) {
                              ref
                                  .read(activeDocumentProvider.notifier)
                                  .setLocalMetaLocation(prevLoc);
                            }
                            await ref
                                .read(documentListProvider.notifier)
                                .refresh();
                          },
                        );
                      },
                      child: ReadingCompanionArticleTile(
                        key: ValueKey('home_companion_${doc.id}'),
                        doc: doc,
                        isSelected: isSelected,
                        isDockedToReader: widget.isDockedToReader,
                        showBottomDivider: !nextSelected && !isLast,
                        palette: palette,
                        badgeLabel: entry.badge,
                        onTap: () => widget.onOpenDocument(doc),
                        onMove: handleMove,
                      ),
                    );
                  },
                ),
              ),
              if (isWorkRadarMode || !listState.hasMore)
                SliverToBoxAdapter(
                  child: Padding(
                    key: const ValueKey('home_companion_end_of_list_footer'),
                    padding: EdgeInsets.fromLTRB(
                      16,
                      items.isEmpty ? 36 : 16,
                      16,
                      26 + mq.padding.bottom,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Divider(
                                height: 1,
                                color: palette.border.withValues(alpha: 0.7),
                              ),
                            ),
                            Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 10),
                              child: Text(
                                footerText,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: palette.textMuted,
                                ),
                              ),
                            ),
                            Expanded(
                              child: Divider(
                                height: 1,
                                color: palette.border.withValues(alpha: 0.7),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        GestureDetector(
                          key: const ValueKey(
                            'home_companion_return_to_explore_btn',
                          ),
                          behavior: HitTestBehavior.opaque,
                          onTap: _returnToExploreGallery,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: palette.accentSoft,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: palette.accent.withValues(alpha: 0.38),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  LucideIcons.compass,
                                  size: 13.5,
                                  color: palette.accent,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  '返回探索页面查看更多',
                                  style: TextStyle(
                                    fontSize: 12.2,
                                    fontWeight: FontWeight.w700,
                                    color: palette.accent,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          ),
        ),
      ],
    );

    if (widget.isDockedToReader && !inUnifiedSheet && glassActive) {
      return FrostedGlassSurface(
        key: const ValueKey('home_reading_companion_pane'),
        palette: palette,
        blurSigma: 26,
        opacityBoost: 0.04,
        borderRadius: BorderRadius.zero,
        showShadow: false,
        customBorderColor: Colors.transparent,
        child: Container(
          decoration: BoxDecoration(
            border: Border(
              right: BorderSide(
                color: palette.border.withValues(alpha: 0.55),
                width: 1,
              ),
            ),
          ),
          child: contentColumn,
        ),
      );
    }

    return ColoredBox(
      key: const ValueKey('home_reading_companion_pane'),
      color: inUnifiedSheet
          ? DockedReadingPaperScope.leftListSecondaryTint(palette)
          : (glassActive ? Colors.transparent : palette.sidebarBg),
      child: contentColumn,
    );
  }
}
