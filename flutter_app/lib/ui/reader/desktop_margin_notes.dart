import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../models/reader_models.dart';
import '../../theme/reader_theme.dart';
import '../common/masterpiece_glass.dart';

/// Pure geometry calculator for desktop right-side highlight margin notes.
///
/// Behavior:
/// - Non-desktop platforms or articles without note-bearing highlights -> `mode == 'none'`,
///   text column stays 100% centered.
/// - Desktop + right `'notebook'` inspector closed:
///   - If centered right space fits a full margin card (`>= 172px`), keeps the text
///     column perfectly centered and displays full cards in the right margin.
///   - If slightly narrower, gently borrows left margin (preserving `>= 24px` outer
///     left gutter + `24px` inner text padding = `48px` visual left margin) so full
///     margin cards fit cleanly without ever squishing the reading column width.
///   - If the viewport is still too narrow, gracefully collapses to compact badges.
/// - Desktop + right `'notebook'` inspector open:
///   - Keeps text column centered and collapses margin notes to compact annotation
///     badges so the screen never duplicates full note cards.
@immutable
class DesktopMarginNoteLayout {
  final String mode; // 'card' | 'badge' | 'none'
  final double contentWidth;
  final double leftGutter;
  final double rightGutter;
  final double noteLeft;
  final double noteWidth;

  const DesktopMarginNoteLayout({
    required this.mode,
    required this.contentWidth,
    required this.leftGutter,
    required this.rightGutter,
    required this.noteLeft,
    required this.noteWidth,
  });

  bool get isVisible => mode != 'none';
  bool get isFullCard => mode == 'card';
  bool get isCompactBadge => mode == 'badge';

  static bool isDesktopPlatform() {
    if (kIsWeb) return false;
    return defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.linux;
  }

  static DesktopMarginNoteLayout compute({
    required double paneWidth,
    required double targetContentWidth,
    required bool hasAnyNotes,
    required bool isRightNotebookOpen,
    bool? isDesktopOverride,
  }) {
    final safePaneW = math.max(0.0, paneWidth);
    final colW = math.min(targetContentWidth, safePaneW);
    final totalSlack = math.max(0.0, safePaneW - colW);
    final halfSlack = totalSlack / 2.0;
    final isDesktop = isDesktopOverride ?? isDesktopPlatform();

    if (!isDesktop || !hasAnyNotes || safePaneW <= 0) {
      return DesktopMarginNoteLayout(
        mode: 'none',
        contentWidth: colW,
        leftGutter: halfSlack,
        rightGutter: halfSlack,
        noteLeft: 0,
        noteWidth: 0,
      );
    }

    const minCardW = 172.0;
    const targetBorrowCardW = 208.0;
    const maxCardW = 248.0;
    const outerRightPad = 14.0;
    // Reading text sits 24px inside `colW`, so placing the card 8px inside `colW`
    // still preserves a crisp 16px visual gap between paragraph text and card edge.
    const overlapIntoContentPad = 8.0;
    const minLeftGutter = 24.0;

    if (!isRightNotebookOpen) {
      final centeredCardSpace =
          halfSlack + overlapIntoContentPad - outerRightPad;
      if (centeredCardSpace >= minCardW) {
        final cardW = centeredCardSpace.clamp(minCardW, maxCardW);
        return DesktopMarginNoteLayout(
          mode: 'card',
          contentWidth: colW,
          leftGutter: halfSlack,
          rightGutter: halfSlack,
          noteLeft: halfSlack + colW - overlapIntoContentPad,
          noteWidth: cardW,
        );
      }

      final minNeededRightGutter =
          minCardW + outerRightPad - overlapIntoContentPad;
      if (totalSlack >= minLeftGutter + minNeededRightGutter) {
        final maxAvailableCardW =
            totalSlack - minLeftGutter + overlapIntoContentPad - outerRightPad;
        final cardW = maxAvailableCardW.clamp(minCardW, targetBorrowCardW);
        final rightGutter = cardW + outerRightPad - overlapIntoContentPad;
        final leftGutter = math.max(minLeftGutter, totalSlack - rightGutter);
        return DesktopMarginNoteLayout(
          mode: 'card',
          contentWidth: colW,
          leftGutter: leftGutter,
          rightGutter: totalSlack - leftGutter,
          noteLeft: leftGutter + colW - overlapIntoContentPad,
          noteWidth: cardW,
        );
      }
    }

    // Compact badge mode (when right notebook is open or window is too narrow).
    const badgeW = 26.0;
    final desiredLeft = halfSlack >= 18.0
        ? halfSlack + colW - 10.0
        : safePaneW - badgeW - 4.0;
    final clampedLeft = desiredLeft
        .clamp(
          0.0,
          math.max(0.0, safePaneW - badgeW - 4.0),
        )
        .toDouble();
    return DesktopMarginNoteLayout(
      mode: 'badge',
      contentWidth: colW,
      leftGutter: halfSlack,
      rightGutter: halfSlack,
      noteLeft: clampedLeft,
      noteWidth: badgeW,
    );
  }
}

/// Collision-free vertical placement record for a single block's margin note group.
@immutable
class MarginNotePlacement {
  final int blockIndex;
  final double anchorViewportY;
  final double resolvedViewportY;
  final double estimatedHeight;

  const MarginNotePlacement({
    required this.blockIndex,
    required this.anchorViewportY,
    required this.resolvedViewportY,
    required this.estimatedHeight,
  });
}

/// Tracks scroll-content Y coordinates and measured card heights for mounted
/// note-bearing AST blocks so margin notes track at 120Hz with zero frame lag
/// and never collide vertically.
class DesktopMarginNoteController extends ChangeNotifier {
  final Map<int, GlobalKey> _anchorKeys = {};
  final Map<int, double> _contentYByBlock = {};
  final Map<int, double> _cardHeightByBlock = {};
  bool _syncScheduled = false;

  void clear() {
    if (_anchorKeys.isEmpty &&
        _contentYByBlock.isEmpty &&
        _cardHeightByBlock.isEmpty) {
      return;
    }
    _anchorKeys.clear();
    _contentYByBlock.clear();
    _cardHeightByBlock.clear();
    notifyListeners();
  }

  void registerAnchor(int blockIndex, GlobalKey key) {
    _anchorKeys[blockIndex] = key;
  }

  void unregisterAnchor(int blockIndex, GlobalKey key) {
    if (_anchorKeys[blockIndex] == key) {
      _anchorKeys.remove(blockIndex);
      if (_contentYByBlock.remove(blockIndex) != null) {
        notifyListeners();
      }
    }
  }

  void reportCardHeight(int blockIndex, double height) {
    if (height <= 0) return;
    final prev = _cardHeightByBlock[blockIndex];
    if (prev != null && (prev - height).abs() < 0.8) return;
    _cardHeightByBlock[blockIndex] = height;
    notifyListeners();
  }

  /// Schedules a single post-frame measurement pass to keep scroll-content Y
  /// offsets strictly synchronized even after `SuperSliverList` dynamic height
  /// adjustments, window resizes, or font/layout changes.
  void scheduleSync({
    required GlobalKey viewportKey,
    required ScrollController scrollController,
  }) {
    if (_syncScheduled) return;
    _syncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncScheduled = false;
      syncNow(viewportKey: viewportKey, scrollController: scrollController);
    });
  }

  void syncNow({
    required GlobalKey viewportKey,
    required ScrollController scrollController,
  }) {
    final vpCtx = viewportKey.currentContext;
    if (vpCtx == null || !scrollController.hasClients) return;
    final vpBox = vpCtx.findRenderObject() as RenderBox?;
    if (vpBox == null || !vpBox.hasSize) return;

    final scrollOffset = scrollController.offset;
    bool changed = false;

    for (final entry in _anchorKeys.entries.toList()) {
      final ctx = entry.value.currentContext;
      if (ctx == null) continue;
      final box = ctx.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize || !box.attached) continue;
      final topInVp = box.localToGlobal(Offset.zero, ancestor: vpBox).dy;
      final contentY = topInVp + scrollOffset;
      final prev = _contentYByBlock[entry.key];
      if (prev == null || (prev - contentY).abs() >= 0.5) {
        _contentYByBlock[entry.key] = contentY;
        changed = true;
      }
    }

    if (changed) {
      notifyListeners();
    }
  }

  List<MarginNotePlacement> computePlacements({
    required double scrollOffset,
    required double viewportHeight,
    required Iterable<int> activeBlockIndices,
    required bool isCompactBadge,
    double minGap = 10.0,
  }) {
    final sortedBlocks = activeBlockIndices
        .where(_contentYByBlock.containsKey)
        .toList()
      ..sort();
    if (sortedBlocks.isEmpty) return const [];

    final placements = <MarginNotePlacement>[];
    double nextMinY = double.negativeInfinity;
    final defaultHeight = isCompactBadge ? 26.0 : 96.0;

    for (final idx in sortedBlocks) {
      final anchorY = _contentYByBlock[idx]! - scrollOffset;
      final estHeight = _cardHeightByBlock[idx] ?? defaultHeight;
      final resolvedY = math.max(anchorY, nextMinY);
      nextMinY = resolvedY + estHeight + minGap;

      // Only materialize cards near or inside the visible viewport.
      if (resolvedY + estHeight < -220.0 ||
          resolvedY > viewportHeight + 220.0) {
        continue;
      }
      placements.add(
        MarginNotePlacement(
          blockIndex: idx,
          anchorViewportY: anchorY,
          resolvedViewportY: resolvedY,
          estimatedHeight: estHeight,
        ),
      );
    }
    return placements;
  }
}

/// Wraps a note-bearing AST block so its top Y position is registered with
/// `DesktopMarginNoteController` without affecting block layout or `SelectionArea`.
class DesktopMarginNoteAnchor extends StatefulWidget {
  final int blockIndex;
  final DesktopMarginNoteController controller;
  final GlobalKey viewportKey;
  final ScrollController scrollController;
  final Widget child;

  const DesktopMarginNoteAnchor({
    super.key,
    required this.blockIndex,
    required this.controller,
    required this.viewportKey,
    required this.scrollController,
    required this.child,
  });

  @override
  State<DesktopMarginNoteAnchor> createState() =>
      _DesktopMarginNoteAnchorState();
}

class _DesktopMarginNoteAnchorState extends State<DesktopMarginNoteAnchor> {
  final GlobalKey _anchorKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    widget.controller.registerAnchor(widget.blockIndex, _anchorKey);
    widget.controller.scheduleSync(
      viewportKey: widget.viewportKey,
      scrollController: widget.scrollController,
    );
  }

  @override
  void didUpdateWidget(covariant DesktopMarginNoteAnchor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.blockIndex != widget.blockIndex ||
        oldWidget.controller != widget.controller) {
      oldWidget.controller.unregisterAnchor(oldWidget.blockIndex, _anchorKey);
      widget.controller.registerAnchor(widget.blockIndex, _anchorKey);
    }
    widget.controller.scheduleSync(
      viewportKey: widget.viewportKey,
      scrollController: widget.scrollController,
    );
  }

  @override
  void dispose() {
    widget.controller.unregisterAnchor(widget.blockIndex, _anchorKey);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return KeyedSubtree(
      key: _anchorKey,
      child: widget.child,
    );
  }
}

/// Non-intrusive sibling overlay rendered ABOVE `SelectionArea` so margin notes
/// never interfere with cross-paragraph text selection while tracking scroll at 120Hz.
class DesktopMarginNoteOverlayLayer extends StatefulWidget {
  final DesktopMarginNoteLayout layout;
  final DesktopMarginNoteController controller;
  final GlobalKey viewportKey;
  final ScrollController scrollController;
  final Map<int, List<HighlightItem>> noteHighlightsByBlock;
  final ReaderPalette palette;
  final bool isRightNotebookOpen;
  final bool isAiBlog;
  final void Function(HighlightItem hl) onTapHighlight;

  const DesktopMarginNoteOverlayLayer({
    super.key,
    required this.layout,
    required this.controller,
    required this.viewportKey,
    required this.scrollController,
    required this.noteHighlightsByBlock,
    required this.palette,
    required this.isRightNotebookOpen,
    required this.isAiBlog,
    required this.onTapHighlight,
  });

  @override
  State<DesktopMarginNoteOverlayLayer> createState() =>
      _DesktopMarginNoteOverlayLayerState();
}

class _DesktopMarginNoteOverlayLayerState
    extends State<DesktopMarginNoteOverlayLayer> {
  @override
  void initState() {
    super.initState();
    widget.scrollController.addListener(_onScrollTick);
    widget.controller.scheduleSync(
      viewportKey: widget.viewportKey,
      scrollController: widget.scrollController,
    );
  }

  @override
  void didUpdateWidget(covariant DesktopMarginNoteOverlayLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scrollController != widget.scrollController) {
      oldWidget.scrollController.removeListener(_onScrollTick);
      widget.scrollController.addListener(_onScrollTick);
    }
    widget.controller.scheduleSync(
      viewportKey: widget.viewportKey,
      scrollController: widget.scrollController,
    );
  }

  @override
  void dispose() {
    widget.scrollController.removeListener(_onScrollTick);
    super.dispose();
  }

  void _onScrollTick() {
    widget.controller.scheduleSync(
      viewportKey: widget.viewportKey,
      scrollController: widget.scrollController,
    );
  }

  void _forwardMouseWheelScroll(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    if (!widget.scrollController.hasClients) return;
    final pos = widget.scrollController.position;
    final target =
        (pos.pixels + event.scrollDelta.dy).clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if ((target - pos.pixels).abs() > 0.01) {
      widget.scrollController.jumpTo(target);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.layout.isVisible || widget.noteHighlightsByBlock.isEmpty) {
      return const SizedBox.shrink();
    }
    final glassActive = MasterpieceGlassScope.isActive(context);

    return ClipRect(
      child: LayoutBuilder(
        builder: (context, constraints) {
          return ListenableBuilder(
            listenable: Listenable.merge([
              widget.scrollController,
              widget.controller,
            ]),
            builder: (context, _) {
              final scrollOffset = widget.scrollController.hasClients
                  ? widget.scrollController.offset
                  : 0.0;
              final placements = widget.controller.computePlacements(
                scrollOffset: scrollOffset,
                viewportHeight: constraints.maxHeight,
                activeBlockIndices: widget.noteHighlightsByBlock.keys,
                isCompactBadge: widget.layout.isCompactBadge,
                minGap: widget.layout.isCompactBadge ? 6.0 : 10.0,
              );

              if (placements.isEmpty) {
                return const SizedBox.shrink();
              }

              return Stack(
                clipBehavior: Clip.none,
                children: placements.map((p) {
                  final items = widget.noteHighlightsByBlock[p.blockIndex];
                  if (items == null || items.isEmpty) {
                    return const SizedBox.shrink();
                  }
                  return Positioned(
                    key: ValueKey(
                      'desktop_margin_note_group_${widget.isAiBlog ? "blog" : "reader"}_${p.blockIndex}',
                    ),
                    left: widget.layout.noteLeft,
                    top: p.resolvedViewportY + 2.0,
                    width: widget.layout.noteWidth,
                    child: Listener(
                      onPointerSignal: _forwardMouseWheelScroll,
                      child: _MeasuredMarginNoteGroup(
                        blockIndex: p.blockIndex,
                        onHeightChanged: (h) =>
                            widget.controller.reportCardHeight(p.blockIndex, h),
                        child: widget.layout.isFullCard
                            ? Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  for (var i = 0; i < items.length; i++) ...[
                                    if (i > 0) const SizedBox(height: 8),
                                    _DesktopMarginNoteCard(
                                      key: ValueKey(
                                        'desktop_margin_note_card_${items[i].id}',
                                      ),
                                      hl: items[i],
                                      palette: widget.palette,
                                      glassActive: glassActive,
                                      isAiBlog: widget.isAiBlog,
                                      onTap: () =>
                                          widget.onTapHighlight(items[i]),
                                    ),
                                  ],
                                ],
                              )
                            : _DesktopMarginNoteBadge(
                                key: ValueKey(
                                  'desktop_margin_note_badge_${items.first.id}',
                                ),
                                highlights: items,
                                palette: widget.palette,
                                glassActive: glassActive,
                                isRightNotebookOpen:
                                    widget.isRightNotebookOpen,
                                onTap: () =>
                                    widget.onTapHighlight(items.first),
                              ),
                      ),
                    ),
                  );
                }).toList(),
              );
            },
          );
        },
      ),
    );
  }
}

class _MeasuredMarginNoteGroup extends StatefulWidget {
  final int blockIndex;
  final ValueChanged<double> onHeightChanged;
  final Widget child;

  const _MeasuredMarginNoteGroup({
    required this.blockIndex,
    required this.onHeightChanged,
    required this.child,
  });

  @override
  State<_MeasuredMarginNoteGroup> createState() =>
      _MeasuredMarginNoteGroupState();
}

class _MeasuredMarginNoteGroupState extends State<_MeasuredMarginNoteGroup> {
  double? _lastReportedHeight;

  void _measureAfterFrame() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final box = context.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) return;
      final h = box.size.height;
      if (_lastReportedHeight == null || (_lastReportedHeight! - h).abs() >= 0.8) {
        _lastReportedHeight = h;
        widget.onHeightChanged(h);
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _measureAfterFrame();
  }

  @override
  void didUpdateWidget(covariant _MeasuredMarginNoteGroup oldWidget) {
    super.didUpdateWidget(oldWidget);
    _measureAfterFrame();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

Color _highlightAccentColor(String color) {
  switch (color) {
    case 'green':
      return const Color(0xFF10B981);
    case 'blue':
      return const Color(0xFF3B82F6);
    case 'purple':
      return const Color(0xFFA855F7);
    case 'red':
      return const Color(0xFFF43F5E);
    case 'orange':
      return const Color(0xFFF97316);
    case 'yellow':
    default:
      return const Color(0xFFD97706);
  }
}

/// Editorial book-margin annotation card shown beside highlighted paragraphs on desktop.
class _DesktopMarginNoteCard extends StatefulWidget {
  final HighlightItem hl;
  final ReaderPalette palette;
  final bool glassActive;
  final bool isAiBlog;
  final VoidCallback onTap;

  const _DesktopMarginNoteCard({
    super.key,
    required this.hl,
    required this.palette,
    required this.glassActive,
    required this.isAiBlog,
    required this.onTap,
  });

  @override
  State<_DesktopMarginNoteCard> createState() => _DesktopMarginNoteCardState();
}

class _DesktopMarginNoteCardState extends State<_DesktopMarginNoteCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final accent = _highlightAccentColor(widget.hl.color);
    final noteText = widget.hl.note.trim();
    final tags = widget.hl.displayTags;

    final cardFill = widget.glassActive
        ? palette.surface.withValues(alpha: palette.isDark ? 0.68 : 0.82)
        : palette.surface;
    final borderCol = _hovered
        ? accent.withValues(alpha: 0.62)
        : palette.border.withValues(alpha: palette.isDark ? 0.9 : 0.95);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Tooltip(
        message: noteText.length > 96 ? noteText : '点击编辑批注与标签',
        waitDuration: const Duration(milliseconds: 520),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Delicate annotation pointer tick bridging visually toward the highlight
              Padding(
                padding: const EdgeInsets.only(top: 13),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 4,
                      height: 4,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: accent.withValues(alpha: _hovered ? 0.9 : 0.55),
                      ),
                    ),
                    Container(
                      width: 7,
                      height: 1.2,
                      color: accent.withValues(alpha: _hovered ? 0.72 : 0.36),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 140),
                  curve: Curves.easeOut,
                  decoration: BoxDecoration(
                    color: cardFill,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: borderCol, width: 1.0),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: _hovered
                              ? (palette.isDark ? 0.28 : 0.08)
                              : (palette.isDark ? 0.16 : 0.04),
                        ),
                        blurRadius: _hovered ? 12 : 6,
                        offset: Offset(0, _hovered ? 3 : 1.5),
                      ),
                    ],
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Subtle colored left bookmark bar
                        Container(
                          width: 3.0,
                          color: accent.withValues(alpha: 0.85),
                        ),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(9, 8, 9, 8),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                // Elegant quill annotation badge header
                                Row(
                                  children: [
                                    Container(
                                      width: 18,
                                      height: 18,
                                      decoration: BoxDecoration(
                                        color: accent.withValues(alpha: 0.13),
                                        borderRadius: BorderRadius.circular(5),
                                      ),
                                      alignment: Alignment.center,
                                      child: Icon(
                                        LucideIcons.feather,
                                        size: 11,
                                        color: accent,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        widget.isAiBlog ? '博客批注' : '读书批注',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w600,
                                          letterSpacing: 0.3,
                                          color: palette.textMuted,
                                        ),
                                      ),
                                    ),
                                    AnimatedOpacity(
                                      opacity: _hovered ? 0.85 : 0.0,
                                      duration:
                                          const Duration(milliseconds: 120),
                                      child: Icon(
                                        LucideIcons.pencil,
                                        size: 11,
                                        color: palette.textMuted,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 5),
                                Text(
                                  noteText,
                                  maxLines: 5,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.1,
                                    height: 1.5,
                                    color: palette.textPrimary,
                                  ),
                                ),
                                if (tags.isNotEmpty) ...[
                                  const SizedBox(height: 6),
                                  Wrap(
                                    spacing: 4,
                                    runSpacing: 4,
                                    children: [
                                      for (final tag in tags.take(3))
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 5.5,
                                            vertical: 1.5,
                                          ),
                                          decoration: BoxDecoration(
                                            color: palette.accentSoft,
                                            borderRadius:
                                                BorderRadius.circular(4),
                                          ),
                                          child: Text(
                                            '#$tag',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 10.0,
                                              fontWeight: FontWeight.w500,
                                              color: palette.accent,
                                            ),
                                          ),
                                        ),
                                      if (tags.length > 3)
                                        Text(
                                          '+${tags.length - 3}',
                                          style: TextStyle(
                                            fontSize: 10.0,
                                            color: palette.textMuted,
                                          ),
                                        ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Compact annotation emblem shown beside highlighted paragraphs when the right
/// highlight list is open or the viewport margin is narrow.
class _DesktopMarginNoteBadge extends StatefulWidget {
  final List<HighlightItem> highlights;
  final ReaderPalette palette;
  final bool glassActive;
  final bool isRightNotebookOpen;
  final VoidCallback onTap;

  const _DesktopMarginNoteBadge({
    super.key,
    required this.highlights,
    required this.palette,
    required this.glassActive,
    required this.isRightNotebookOpen,
    required this.onTap,
  });

  @override
  State<_DesktopMarginNoteBadge> createState() =>
      _DesktopMarginNoteBadgeState();
}

class _DesktopMarginNoteBadgeState extends State<_DesktopMarginNoteBadge> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final primary = widget.highlights.first;
    final accent = _highlightAccentColor(primary.color);
    final palette = widget.palette;
    final previewLines = widget.highlights
        .map((h) => h.note.trim())
        .where((s) => s.isNotEmpty)
        .join('\n—\n');
    final hint = widget.isRightNotebookOpen ? '点击在右侧定位批注' : '点击查看 / 编辑批注';

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Tooltip(
        message: '$previewLines\n($hint)',
        waitDuration: const Duration(milliseconds: 240),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  color: _hovered
                      ? accent.withValues(alpha: 0.16)
                      : (widget.glassActive
                          ? palette.surface
                              .withValues(alpha: palette.isDark ? 0.72 : 0.86)
                          : palette.surface),
                  borderRadius: BorderRadius.circular(7),
                  border: Border.all(
                    color: accent.withValues(alpha: _hovered ? 0.85 : 0.45),
                    width: 1.0,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: palette.isDark ? 0.22 : 0.06,
                      ),
                      blurRadius: 5,
                      offset: const Offset(0, 1.5),
                    ),
                  ],
                ),
                alignment: Alignment.center,
                child: Icon(
                  LucideIcons.feather,
                  size: 12.5,
                  color: accent,
                ),
              ),
              if (widget.highlights.length > 1)
                Positioned(
                  right: -4,
                  top: -4,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 3.5,
                      vertical: 0.5,
                    ),
                    decoration: BoxDecoration(
                      color: accent,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      '${widget.highlights.length}',
                      style: const TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
