import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../models/reader_models.dart';
import '../../state/app_providers.dart';
import '../../theme/reader_theme.dart';
import '../common/masterpiece_glass.dart';

Map<String, String> _resolveCoverHeaders(String url) {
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
  return const {};
}

String _formatReadEstimate(DocumentMeta doc) {
  if (doc.readingTime != null && doc.readingTime!.trim().isNotEmpty) {
    return doc.readingTime!.trim();
  }
  if (doc.wordCount > 0) {
    return '${(doc.wordCount / 260).ceil()} 分钟';
  }
  return '';
}

String _buildEditorialEyebrow(DocumentMeta doc) {
  final parts = <String>[];
  if (doc.highlightsCount > 0) {
    parts.add('正在精读 · ${doc.highlightsCount} 处划线');
  } else if (doc.hasBlog) {
    parts.add('AI 深度解读');
  } else if (doc.isVideo) {
    parts.add('视频视界');
  } else if (doc.category == 'book') {
    parts.add('书籍典藏');
  } else if (doc.location == 'feed') {
    parts.add('RSS 订阅');
  } else if (doc.location == 'new') {
    parts.add('新收录');
  } else if (doc.location == 'later') {
    parts.add('稍后读');
  }

  final est = _formatReadEstimate(doc);
  if (est.isNotEmpty) {
    parts.add(est);
  } else if (doc.displayDomain.isNotEmpty) {
    parts.add(doc.displayDomain);
  }
  return parts.isEmpty ? doc.displayDomain.toUpperCase() : parts.join(' · ');
}

Future<void> _showCardQuickMenu({
  required BuildContext context,
  required Offset globalPosition,
  required DocumentMeta doc,
  required ReaderPalette palette,
  required VoidCallback onLater,
  required VoidCallback onArchive,
}) async {
  HapticFeedback.selectionClick();
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
  final overlaySize = overlay?.size ?? const Size(400, 800);
  final selected = await showMenu<String>(
    context: context,
    color: palette.surface,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: BorderSide(color: palette.border),
    ),
    position: RelativeRect.fromLTRB(
      globalPosition.dx,
      globalPosition.dy,
      overlaySize.width - globalPosition.dx,
      overlaySize.height - globalPosition.dy,
    ),
    items: [
      if (doc.location != 'later')
        PopupMenuItem<String>(
          value: 'later',
          height: 38,
          child: Row(
            children: [
              Icon(LucideIcons.clock, size: 15, color: palette.textPrimary),
              const SizedBox(width: 9),
              Text(
                '移至稍后读',
                style: TextStyle(fontSize: 13, color: palette.textPrimary),
              ),
            ],
          ),
        ),
      if (doc.location != 'archive')
        PopupMenuItem<String>(
          value: 'archive',
          height: 38,
          child: Row(
            children: [
              Icon(LucideIcons.archive, size: 15, color: palette.textPrimary),
              const SizedBox(width: 9),
              Text(
                '归档此内容',
                style: TextStyle(fontSize: 13, color: palette.textPrimary),
              ),
            ],
          ),
        ),
    ],
  );
  if (selected == 'later') onLater();
  if (selected == 'archive') onArchive();
}

/// Curated Apple Store App chromatic palette for Hero Showcase cards.
class _ApplePosterColorSpec {
  final Color topCanvasStart;
  final Color topCanvasEnd;
  final Color blockBg;
  final Color eyebrowColor;
  final Color titleColor;
  final Color monogramColor;

  const _ApplePosterColorSpec({
    required this.topCanvasStart,
    required this.topCanvasEnd,
    required this.blockBg,
    required this.eyebrowColor,
    required this.titleColor,
    required this.monogramColor,
  });

  static _ApplePosterColorSpec resolve(int index, bool isDarkTheme) {
    switch (index % 6) {
      case 0:
        // Apple Store Signature Deep Cerulean Blue + Crisp White Type
        return const _ApplePosterColorSpec(
          topCanvasStart: Color(0xFFA9CEE8),
          topCanvasEnd: Color(0xFF7FAFD4),
          blockBg: Color(0xFF156396),
          eyebrowColor: Color(0xFFD6ECFC),
          titleColor: Color(0xFFFFFFFF),
          monogramColor: Color(0x44156396),
        );
      case 1:
        // Apple Store Signature Sunlit Amber Gold + Ink-Black Type
        return const _ApplePosterColorSpec(
          topCanvasStart: Color(0xFFFDE592),
          topCanvasEnd: Color(0xFFF8D358),
          blockBg: Color(0xFFF7BE2B),
          eyebrowColor: Color(0xFF6B4300),
          titleColor: Color(0xFF141414),
          monogramColor: Color(0x38784D00),
        );
      case 2:
        // Apple Store Signature Alabaster Gallery + Terracotta Coral Eyebrow
        return isDarkTheme
            ? const _ApplePosterColorSpec(
                topCanvasStart: Color(0xFF282A36),
                topCanvasEnd: Color(0xFF1E2029),
                blockBg: Color(0xFF171820),
                eyebrowColor: Color(0xFFFB923C),
                titleColor: Color(0xFFF5F5F7),
                monogramColor: Color(0x33FB923C),
              )
            : const _ApplePosterColorSpec(
                topCanvasStart: Color(0xFFF2EEE7),
                topCanvasEnd: Color(0xFFE6E0D5),
                blockBg: Color(0xFFFCFBF8),
                eyebrowColor: Color(0xFFC94A10),
                titleColor: Color(0xFF1D1D1F),
                monogramColor: Color(0x2EC94A10),
              );
      case 3:
        // Botanical Pine Emerald + Ivory Type
        return const _ApplePosterColorSpec(
          topCanvasStart: Color(0xFFB5DFCF),
          topCanvasEnd: Color(0xFF88C4AE),
          blockBg: Color(0xFF185845),
          eyebrowColor: Color(0xFFC7F4E4),
          titleColor: Color(0xFFFFFFFF),
          monogramColor: Color(0x40185845),
        );
      case 4:
        // Warm Burgundy Plum + Rose-Ivory Type
        return const _ApplePosterColorSpec(
          topCanvasStart: Color(0xFFEEC5CE),
          topCanvasEnd: Color(0xFFDDA0AE),
          blockBg: Color(0xFF7B2739),
          eyebrowColor: Color(0xFFFCD6DF),
          titleColor: Color(0xFFFFFFFF),
          monogramColor: Color(0x407B2739),
        );
      default:
        // Midnight Slate Indigo + Mist-White Type
        return const _ApplePosterColorSpec(
          topCanvasStart: Color(0xFFC3CEEC),
          topCanvasEnd: Color(0xFF9EB0DE),
          blockBg: Color(0xFF26355D),
          eyebrowColor: Color(0xFFD4DFFA),
          titleColor: Color(0xFFFFFFFF),
          monogramColor: Color(0x4026355D),
        );
    }
  }
}

/// Apple Store-inspired Editorial Home Gallery:
/// - Frameless World Masterpiece Placard + Full-Screen Appreciation Mode
/// - Top Peek-Ahead Horizontal Chromatic Hero Showcase Shelf (`今日精选`)
/// - Configurable Multi-Column Borderless Squircle Frosted Gallery (`合上默认 2 列` / `展开默认 3 列`)
class HomeFeedView extends ConsumerStatefulWidget {
  final void Function(DocumentMeta doc)? onOpenDocument;
  final bool compactTopPadding;

  const HomeFeedView({
    super.key,
    this.onOpenDocument,
    this.compactTopPadding = false,
  });

  @override
  ConsumerState<HomeFeedView> createState() => _HomeFeedViewState();
}

class _HomeFeedViewState extends ConsumerState<HomeFeedView> {
  final ScrollController _scrollController = ScrollController();
  int? _lastColumnCount;
  bool _isAppreciatingArtwork = false;

  static const List<({String? category, String label, IconData icon})>
      _categoryTabs = [
    (category: null, label: '全部', icon: LucideIcons.layoutList),
    (category: 'article', label: '文章', icon: LucideIcons.fileText),
    (category: 'video', label: '视频', icon: LucideIcons.video),
    (category: 'book', label: '书籍与摘录', icon: LucideIcons.bookOpen),
  ];

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  String _greetingByHour() {
    final hour = DateTime.now().hour;
    if (hour < 6) return '夜深了，静享沉浸阅读';
    if (hour < 12) return '早上好，开启今日阅读';
    if (hour < 18) return '午后好，探索深度洞见';
    return '晚上好，沉淀今日新知';
  }

  int _resolveColumns(double width, AppSettings settings) {
    if (width < 310) return 1;
    if (width < 560) {
      return settings.homeFoldedColumns.clamp(1, 2);
    }
    final desired = settings.homeUnfoldedColumns.clamp(2, 6);
    final maxByWidth = ((width - 36) / 185).floor().clamp(2, 6);
    return desired.clamp(2, maxByWidth);
  }

  bool _hasNonDefaultFilter(WorkspaceFilter f) {
    final hasLoc =
        f.location.isNotEmpty && f.location != 'all' && f.location != 'feed';
    return hasLoc ||
        f.category != null ||
        f.tag != null ||
        !f.prioritizeInbox;
  }

  String _activeFilterSummary(WorkspaceFilter f) {
    final parts = <String>[];
    switch (f.location) {
      case 'new':
        parts.add('收件箱待读');
        break;
      case 'later':
        parts.add('稍后读');
        break;
      case 'archive':
        parts.add('已归档');
        break;
      case 'feed':
        parts.add('RSS 订阅');
        break;
    }
    switch (f.category) {
      case 'article':
        parts.add('文章');
        break;
      case 'video':
        parts.add('视频');
        break;
      case 'book':
        parts.add('书籍与摘录');
        break;
    }
    if (f.tag != null && f.tag!.trim().isNotEmpty) {
      parts.add('#${f.tag}');
    }
    if (!f.prioritizeInbox) {
      parts.add('纯时间流');
    }
    return parts.join(' · ');
  }

  void _resetAllHomeFilters() {
    ref.read(workspaceFilterProvider.notifier).update(
          (s) => s.copyWith(
            location: 'all',
            category: null,
            tag: null,
            prioritizeInbox: true,
          ),
        );
  }

  Future<void> _openHomeControlSheet() async {
    final settings = ref.read(settingsProvider);
    final mq = MediaQuery.of(context);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.34),
      builder: (ctx) => MasterpieceGlassScope(
        enabled: settings.isWallpaperEnabled,
        glassOpacity: settings.wallpaperGlassOpacity,
        wallpaperMode: settings.wallpaperMode,
        child: Padding(
          padding: EdgeInsets.only(
            left: mq.padding.left,
            right: mq.padding.right,
            bottom: MediaQuery.viewInsetsOf(ctx).bottom,
          ),
          child: const _HomeFilterControlSheet(),
        ),
      ),
    );
  }

  void _reconcileGridColumnTransition({
    required int newCols,
    required List<DocumentMeta> items,
    required String? selectedId,
  }) {
    final prevCols = _lastColumnCount;
    if (prevCols == newCols) return;
    _lastColumnCount = newCols;
    if (prevCols == null) return;

    const headerApprox = 560.0;
    const rowStride = 280.0;

    final oldOffset =
        _scrollController.hasClients ? _scrollController.offset : 0.0;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final pos = _scrollController.position;
      if (selectedId != null) {
        final idx = items.indexWhere((d) => d.id == selectedId);
        if (idx >= 6) {
          final rowIdx = (idx - 6) ~/ newCols;
          final target = (headerApprox +
                  rowIdx * rowStride -
                  pos.viewportDimension * 0.22)
              .clamp(0.0, pos.maxScrollExtent);
          _scrollController.jumpTo(target);
          return;
        }
      }
      if (oldOffset > headerApprox) {
        final gridOffset = oldOffset - headerApprox;
        final scaled = (headerApprox + gridOffset * (prevCols / newCols))
            .clamp(0.0, pos.maxScrollExtent);
        _scrollController.jumpTo(scaled);
      }
    });
  }

  void _openDoc(DocumentMeta doc) {
    ref.read(activeDocumentProvider.notifier).selectDocument(doc.id);
    widget.onOpenDocument?.call(doc);
  }

  void _moveDoc(DocumentMeta doc, String targetLocation) {
    ref
        .read(documentListProvider.notifier)
        .moveDocumentsOptimistic([doc.id], targetLocation);
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
    final settings = ref.watch(settingsProvider);
    final filter = ref.watch(workspaceFilterProvider);
    final listState = ref.watch(documentListProvider);
    final selectedId =
        ref.watch(activeDocumentProvider.select((s) => s.selectedId));
    final glassScope = MasterpieceGlassScope.of(context);
    final hasFilters = _hasNonDefaultFilter(filter);

    return ColoredBox(
      color: glassScope.enabled ? Colors.transparent : palette.background,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final isNarrowPane = width < 560;
          final columnCount = _resolveColumns(width, settings);
          final horizontalPad = width < 640 ? 14.0 : 22.0;
          final gridGap = columnCount >= 3 || isNarrowPane ? 12.0 : 16.0;
          final approxCardWidth =
              (width - horizontalPad * 2 - gridGap * (columnCount - 1)) /
                  columnCount;
          final isCompactGridCard = approxCardWidth < 218;

          _reconcileGridColumnTransition(
            newCols: columnCount,
            items: listState.items,
            selectedId: selectedId,
          );

          void cycleArtwork() {
            if (glassScope.artwork == null) return;
            final nextId = MasterpieceGalleryCatalog.nextArtworkId(
              glassScope.artwork!.id,
            );
            ref.read(settingsProvider.notifier).updateMap({
              'wallpaper_mode': 'fixed',
              'wallpaper_id': nextId,
            });
          }

          if (glassScope.enabled &&
              glassScope.artwork != null &&
              _isAppreciatingArtwork) {
            return AnimatedSwitcher(
              duration: const Duration(milliseconds: 340),
              child: MasterpieceFullAppreciationView(
                key: const ValueKey('masterpiece_full_appreciation'),
                artwork: glassScope.artwork!,
                horizontalPad: horizontalPad,
                onExit: () => setState(() => _isAppreciatingArtwork = false),
                onCycleNextArtwork: cycleArtwork,
              ),
            );
          }

          final allItems = listState.items;
          final showHeroShelf = allItems.length >= 4;
          final heroItems =
              showHeroShelf ? allItems.take(6).toList() : const <DocumentMeta>[];
          final gridItems =
              showHeroShelf ? allItems.skip(6).toList() : allItems;

          return NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              final metrics = notification.metrics;
              if (metrics.axis == Axis.vertical &&
                  metrics.pixels >= metrics.maxScrollExtent - 520) {
                ref.read(documentListProvider.notifier).loadMore();
              }
              return false;
            },
            child: CustomScrollView(
              key: const PageStorageKey<String>('readerq_home_feed_scroll'),
              controller: _scrollController,
              slivers: [
                // 1. Frameless Museum Placard OR Minimalist Greeting Header
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.only(
                      top: glassScope.enabled
                          ? 0
                          : (widget.compactTopPadding
                              ? 10
                              : (width < 640 ? 18 : 24)),
                      bottom: 6,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (glassScope.enabled && glassScope.artwork != null)
                          MasterpieceExhibitionHeader(
                            artwork: glassScope.artwork!,
                            horizontalPad: horizontalPad,
                            compact: isNarrowPane,
                            hasActiveFilters: hasFilters,
                            accentColor: palette.accent,
                            onCycleNextArtwork: cycleArtwork,
                            onOpenFilterSheet: _openHomeControlSheet,
                            onEnterAppreciationMode: () => setState(
                              () => _isAppreciatingArtwork = true,
                            ),
                          )
                        else
                          Padding(
                            padding:
                                EdgeInsets.symmetric(horizontal: horizontalPad),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        _greetingByHour(),
                                        style: TextStyle(
                                          fontSize: width < 640 ? 22 : 26,
                                          fontWeight: FontWeight.w800,
                                          letterSpacing: -0.4,
                                          color: palette.textPrimary,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        '跨越全终端的智能知识流 · 聚焦真正值得精读的内容',
                                        style: TextStyle(
                                          fontSize: 13,
                                          color: palette.textMuted,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 12),
                                  ShadButton.outline(
                                    size: ShadButtonSize.sm,
                                    icon: Icon(
                                      LucideIcons.slidersHorizontal,
                                      size: 14,
                                      color: hasFilters
                                          ? palette.accent
                                          : palette.textSecondary,
                                    ),
                                    onPressed: _openHomeControlSheet,
                                    child: Text('$columnCount 列 · 筛选'),
                                  ),
                                ],
                              ),
                            ),

                        // First-screen Dual Stream Switcher (`馆藏精选` | `RSS 订阅`) across all 6 platforms
                        Padding(
                          padding: EdgeInsets.fromLTRB(
                            horizontalPad,
                            glassScope.enabled ? 2 : 10,
                            horizontalPad,
                            2,
                          ),
                          child: Row(
                            children: [
                              FrostedGlassSurface(
                                palette: palette,
                                borderRadius: BorderRadius.circular(999),
                                blurSigma: 22,
                                opacityBoost: 0.08,
                                showShadow: false,
                                padding: const EdgeInsets.all(3),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    _HomeStreamSegmentChip(
                                      icon: LucideIcons.compass,
                                      label: '馆藏精选',
                                      selected: filter.location != 'feed',
                                      palette: palette,
                                      onTap: () {
                                        if (filter.location == 'feed') {
                                          ref
                                              .read(workspaceFilterProvider
                                                  .notifier)
                                              .update((s) =>
                                                  s.copyWith(location: 'all'));
                                          if (_scrollController.hasClients) {
                                            _scrollController.jumpTo(0);
                                          }
                                        }
                                      },
                                    ),
                                    const SizedBox(width: 2),
                                    _HomeStreamSegmentChip(
                                      icon: LucideIcons.rss,
                                      label: 'RSS 订阅',
                                      selected: filter.location == 'feed',
                                      palette: palette,
                                      onTap: () {
                                        if (filter.location != 'feed') {
                                          ref
                                              .read(workspaceFilterProvider
                                                  .notifier)
                                              .update((s) =>
                                                  s.copyWith(location: 'feed'));
                                          if (_scrollController.hasClients) {
                                            _scrollController.jumpTo(0);
                                          }
                                        }
                                      },
                                    ),
                                  ],
                                ),
                              ),
                              if (filter.location == 'feed') ...[
                                const SizedBox(width: 8),
                                FrostedGlassSurface(
                                  palette: palette,
                                  borderRadius: BorderRadius.circular(999),
                                  blurSigma: 20,
                                  opacityBoost: 0.06,
                                  showShadow: false,
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(999),
                                    onTap: listState.isFetchingCloudFeed
                                        ? null
                                        : () => ref
                                            .read(documentListProvider.notifier)
                                            .refresh(forceCloudFeed: true),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 11,
                                        vertical: 6.5,
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          if (listState.isFetchingCloudFeed)
                                            SizedBox(
                                              width: 12,
                                              height: 12,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 1.8,
                                                color: palette.accent,
                                              ),
                                            )
                                          else
                                            Icon(
                                              LucideIcons.refreshCw,
                                              size: 12.5,
                                              color: palette.accent,
                                            ),
                                          const SizedBox(width: 5),
                                          Text(
                                            listState.isFetchingCloudFeed
                                                ? '正在同步最新订阅...'
                                                : '刷新订阅',
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w600,
                                              color: palette.textPrimary,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),

                        // Conditional slim active filter pill
                        if (hasFilters) ...[
                          const SizedBox(height: 8),
                          Padding(
                            padding:
                                EdgeInsets.symmetric(horizontal: horizontalPad),
                            child: FrostedGlassSurface(
                              palette: palette,
                              borderRadius: BorderRadius.circular(999),
                              blurSigma: 20,
                              opacityBoost: 0.06,
                              showShadow: false,
                              customBorderColor:
                                  palette.accent.withValues(alpha: 0.55),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(999),
                                onTap: _openHomeControlSheet,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 6,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        LucideIcons.slidersHorizontal,
                                        size: 13,
                                        color: palette.accent,
                                      ),
                                      const SizedBox(width: 6),
                                      Flexible(
                                        child: Text(
                                          '筛选中：${_activeFilterSummary(filter)}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            color: palette.textPrimary,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      GestureDetector(
                                        behavior: HitTestBehavior.opaque,
                                        onTap: _resetAllHomeFilters,
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 7,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: palette.accentSoft,
                                            borderRadius:
                                                BorderRadius.circular(999),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Text(
                                                '重置',
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w700,
                                                  color: palette.accent,
                                                ),
                                              ),
                                              const SizedBox(width: 2),
                                              Icon(
                                                LucideIcons.x,
                                                size: 12,
                                                color: palette.accent,
                                              ),
                                            ],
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
                      ],
                    ),
                  ),
                ),

                // 2. Loading / Empty States
                if ((listState.isLoading || listState.isFetchingCloudFeed) &&
                    allItems.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.3,
                              color: palette.accent,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            filter.location == 'feed'
                                ? '正在从云端拉取最新 RSS 订阅流...'
                                : '正在编排阅读画廊...',
                            style: TextStyle(
                              fontSize: 13,
                              color: palette.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                else if (allItems.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: horizontalPad,
                          vertical: 28,
                        ),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 420),
                          child: FrostedGlassSurface(
                            palette: palette,
                            borderRadius: BorderRadius.circular(22),
                            padding: const EdgeInsets.all(28),
                            blurSigma: 24,
                            opacityBoost: 0.05,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 56,
                                  height: 56,
                                  decoration: BoxDecoration(
                                    color: palette.accentSoft,
                                    borderRadius: BorderRadius.circular(18),
                                  ),
                                  child: Icon(
                                    LucideIcons.bookOpen,
                                    size: 26,
                                    color: palette.accent,
                                  ),
                                ),
                                const SizedBox(height: 14),
                                Text(
                                  '当前筛选下暂无内容',
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w700,
                                    color: palette.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  '点击右上角筛选图标调整条件，或前往设置同步 Readwise 文库',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: palette.textSecondary,
                                  ),
                                ),
                                if (hasFilters || filter.search.isNotEmpty) ...[
                                  const SizedBox(height: 16),
                                  ShadButton.outline(
                                    size: ShadButtonSize.sm,
                                    onPressed: _resetAllHomeFilters,
                                    child: const Text('重置筛选条件'),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  )
                else ...[
                  // 3. Apple Store Peek-Ahead Horizontal Hero Shelf (`今日精选`)
                  if (showHeroShelf)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.only(top: 4, bottom: 18),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: horizontalPad,
                              ),
                              child: _AppleSectionHeader(
                                title: filter.location == 'feed'
                                    ? '订阅头条'
                                    : '今日精选',
                                subtitle: filter.location == 'feed'
                                    ? '最新推送'
                                    : '最近划线优先',
                                palette: palette,
                                glassEnabled: glassScope.enabled,
                              ),
                            ),
                            const SizedBox(height: 6),
                            SizedBox(
                              height: isNarrowPane ? 324 : 348,
                              child: HorizontalEdgeFadeMask(
                                leftFadeWidth: 28,
                                rightFadeWidth: isNarrowPane ? 56 : 68,
                                child: ScrollConfiguration(
                                  behavior:
                                      ScrollConfiguration.of(context).copyWith(
                                    dragDevices: const {
                                      PointerDeviceKind.touch,
                                      PointerDeviceKind.mouse,
                                      PointerDeviceKind.trackpad,
                                    },
                                  ),
                                  child: ListView.separated(
                                    scrollDirection: Axis.horizontal,
                                    physics: const BouncingScrollPhysics(),
                                    padding: EdgeInsets.fromLTRB(
                                      horizontalPad,
                                      4,
                                      horizontalPad,
                                      14,
                                    ),
                                    itemCount: heroItems.length,
                                    separatorBuilder: (_, __) =>
                                        SizedBox(width: isNarrowPane ? 13 : 16),
                                    itemBuilder: (context, idx) {
                                      final doc = heroItems[idx];
                                      final heroCardW = isNarrowPane
                                          ? (width * 0.78).clamp(264.0, 316.0)
                                          : 342.0;
                                      return SizedBox(
                                        width: heroCardW,
                                        child: _AppleHeroPosterCard(
                                          key: ValueKey(
                                              'hero_${doc.id}_${doc.highlightsCount}_${doc.hasBlog}'),
                                          doc: doc,
                                          colorSpec:
                                              _ApplePosterColorSpec.resolve(
                                            idx,
                                            palette.isDark,
                                          ),
                                          isSelected: doc.id == selectedId,
                                          palette: palette,
                                          onOpen: () => _openDoc(doc),
                                          onLater: () => _moveDoc(doc, 'later'),
                                          onArchive: () =>
                                              _moveDoc(doc, 'archive'),
                                        ),
                                      );
                                    },
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),

                  // 4. Configurable Multi-Column Borderless Gallery Section (`探索馆藏`)
                  if (gridItems.isNotEmpty) ...[
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          horizontalPad,
                          showHeroShelf ? 2 : 6,
                          horizontalPad,
                          10,
                        ),
                        child: _AppleSectionHeader(
                          title: filter.location == 'feed'
                              ? '全部 RSS 订阅'
                              : '探索馆藏',
                          subtitle: isNarrowPane ? '合上 $columnCount 列' : '展开 $columnCount 列',
                          palette: palette,
                          glassEnabled: glassScope.enabled,
                          onTapTrailingPill: _openHomeControlSheet,
                        ),
                      ),
                    ),
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        horizontalPad,
                        0,
                        horizontalPad,
                        28 + MediaQuery.paddingOf(context).bottom,
                      ),
                      sliver: SliverGrid(
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: columnCount,
                          mainAxisSpacing: gridGap,
                          crossAxisSpacing: gridGap,
                          mainAxisExtent: isCompactGridCard ? 226 : 260,
                        ),
                        delegate: SliverChildBuilderDelegate(
                          (context, index) {
                            final doc = gridItems[index];
                            return _AppleGridStoryCard(
                              key: ValueKey(
                                  'grid_${doc.id}_${doc.highlightsCount}_${doc.hasBlog}'),
                              doc: doc,
                              isSelected: doc.id == selectedId,
                              compact: isCompactGridCard,
                              palette: palette,
                              onOpen: () => _openDoc(doc),
                              onLater: () => _moveDoc(doc, 'later'),
                              onArchive: () => _moveDoc(doc, 'archive'),
                            );
                          },
                          childCount: gridItems.length,
                        ),
                      ),
                    ),
                  ],
                ],

                if (listState.isLoadingMore)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 28),
                      child: Center(
                        child: SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: palette.accent,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// Apple Store-style crimson-coral section header (`今日精选` / `探索馆藏`) + optional quick column pill.
class _HomeStreamSegmentChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final ReaderPalette palette;
  final VoidCallback onTap;

  const _HomeStreamSegmentChip({
    required this.icon,
    required this.label,
    required this.selected,
    required this.palette,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? palette.accent : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 13.5,
              color: selected ? palette.onAccent : palette.textSecondary,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 12.2,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                color: selected ? palette.onAccent : palette.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AppleSectionHeader extends StatelessWidget {
  final String title;
  final String? subtitle;
  final ReaderPalette palette;
  final bool glassEnabled;
  final VoidCallback? onTapTrailingPill;

  const _AppleSectionHeader({
    required this.title,
    this.subtitle,
    required this.palette,
    required this.glassEnabled,
    this.onTapTrailingPill,
  });

  @override
  Widget build(BuildContext context) {
    final appleCrimson = palette.isDark
        ? const Color(0xFFFF6470)
        : const Color(0xFFD62839);

    return Row(
      children: [
        Container(
          padding: glassEnabled
              ? const EdgeInsets.symmetric(horizontal: 10, vertical: 4)
              : EdgeInsets.zero,
          decoration: glassEnabled
              ? BoxDecoration(
                  color: palette.glassFill(0.86),
                  borderRadius: BorderRadius.circular(999),
                )
              : null,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.2,
                  color: appleCrimson,
                ),
              ),
              if (subtitle != null && onTapTrailingPill == null) ...[
                const SizedBox(width: 6),
                Text(
                  '· $subtitle',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: palette.textSecondary,
                  ),
                ),
              ],
            ],
          ),
        ),
        const Spacer(),
        if (onTapTrailingPill != null && subtitle != null)
          GestureDetector(
            onTap: onTapTrailingPill,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: glassEnabled
                    ? palette.glassFill(0.86)
                    : palette.surfaceElevated,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    LucideIcons.layoutGrid,
                    size: 12,
                    color: palette.accent,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    '$subtitle · 调整',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: palette.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// Apple Store Chromatic Showcase Poster Card (`26pt` Continuous Squircle, Zero Border, Bold Color Block).
class _AppleHeroPosterCard extends StatelessWidget {
  final DocumentMeta doc;
  final _ApplePosterColorSpec colorSpec;
  final bool isSelected;
  final ReaderPalette palette;
  final VoidCallback onOpen;
  final VoidCallback onLater;
  final VoidCallback onArchive;

  const _AppleHeroPosterCard({
    super.key,
    required this.doc,
    required this.colorSpec,
    required this.isSelected,
    required this.palette,
    required this.onOpen,
    required this.onLater,
    required this.onArchive,
  });

  @override
  Widget build(BuildContext context) {
    final rawCover = doc.imageUrl?.trim() ?? '';
    final eyebrow = _buildEditorialEyebrow(doc);
    final progress = doc.readingProgress.clamp(0.0, 1.0);
    const squircle = ContinuousRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(52)),
    );

    return Container(
      decoration: ShapeDecoration(
        shape: isSelected
            ? squircle.copyWith(
                side: BorderSide(color: palette.accent, width: 2.2),
              )
            : squircle,
        shadows: [
          BoxShadow(
            color: Colors.black.withValues(alpha: palette.isDark ? 0.34 : 0.14),
            blurRadius: 22,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: ClipPath(
        clipper: const ShapeBorderClipper(shape: squircle),
        child: Material(
          color: colorSpec.blockBg,
          child: InkWell(
            onTap: onOpen,
            onLongPress: () {},
            child: GestureDetector(
              onLongPressStart: (details) => _showCardQuickMenu(
                context: context,
                globalPosition: details.globalPosition,
                doc: doc,
                palette: palette,
                onLater: onLater,
                onArchive: onArchive,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Upper 58%: Enlarged Clean Apple Showcase Visual
                  Expanded(
                    flex: 58,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (rawCover.startsWith('http'))
                          CachedNetworkImage(
                            imageUrl: rawCover,
                            httpHeaders: _resolveCoverHeaders(rawCover),
                            fit: BoxFit.cover,
                            placeholder: (_, __) => _ApplePosterArtFallback(
                              doc: doc,
                              spec: colorSpec,
                            ),
                            errorWidget: (_, __, ___) =>
                                _ApplePosterArtFallback(
                              doc: doc,
                              spec: colorSpec,
                            ),
                          )
                        else
                          _ApplePosterArtFallback(
                            doc: doc,
                            spec: colorSpec,
                          ),
                        if (progress > 0.02)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: LinearProgressIndicator(
                              value: progress,
                              minHeight: 3,
                              backgroundColor:
                                  Colors.black.withValues(alpha: 0.16),
                              valueColor: AlwaysStoppedAnimation<Color>(
                                colorSpec.eyebrowColor,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),

                  // Lower 42%: Pure Editorial Title + Source Domain (zero messy excerpt)
                  Expanded(
                    flex: 42,
                    child: Container(
                      color: colorSpec.blockBg,
                      padding: const EdgeInsets.fromLTRB(20, 12, 18, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  eyebrow,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 0.2,
                                    color: colorSpec.eyebrowColor,
                                  ),
                                ),
                              ),
                              Builder(
                                builder: (btnCtx) => GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTapDown: (d) => _showCardQuickMenu(
                                    context: btnCtx,
                                    globalPosition: d.globalPosition,
                                    doc: doc,
                                    palette: palette,
                                    onLater: onLater,
                                    onArchive: onArchive,
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.only(left: 8),
                                    child: Icon(
                                      LucideIcons.ellipsis,
                                      size: 16,
                                      color: colorSpec.eyebrowColor
                                          .withValues(alpha: 0.85),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 5),
                          Expanded(
                            child: Align(
                              alignment: Alignment.topLeft,
                              child: Text(
                                doc.title,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 16.2,
                                  height: 1.25,
                                  letterSpacing: -0.25,
                                  fontWeight: FontWeight.w800,
                                  color: colorSpec.titleColor,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            doc.displayDomain,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.2,
                              fontWeight: FontWeight.w600,
                              color: colorSpec.eyebrowColor
                                  .withValues(alpha: 0.86),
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
        ),
      ),
    );
  }
}

/// Borderless 22pt Squircle Frosted Alabaster/Dark Story Card for Multi-Column Gallery (`1~6 列`).
/// Uses Apple Store terracotta/coral micro-eyebrow + up-to-3-line bold title + whisper-quiet context menu.
class _AppleGridStoryCard extends StatelessWidget {
  final DocumentMeta doc;
  final bool isSelected;
  final bool compact;
  final ReaderPalette palette;
  final VoidCallback onOpen;
  final VoidCallback onLater;
  final VoidCallback onArchive;

  const _AppleGridStoryCard({
    super.key,
    required this.doc,
    required this.isSelected,
    required this.compact,
    required this.palette,
    required this.onOpen,
    required this.onLater,
    required this.onArchive,
  });

  @override
  Widget build(BuildContext context) {
    final rawCover = doc.imageUrl?.trim() ?? '';
    final eyebrow = _buildEditorialEyebrow(doc);
    final progress = doc.readingProgress.clamp(0.0, 1.0);
    final eyebrowTone = palette.isDark
        ? const Color(0xFFFB923C)
        : const Color(0xFFC94A10);

    return FrostedGlassSurface(
      palette: palette,
      borderRadius: BorderRadius.circular(22),
      blurSigma: 22,
      opacityBoost: 0.08,
      isSelected: isSelected,
      // Borderless floating Apple card look (subtle 0.6px luminous edge only)
      customBorderColor: isSelected
          ? palette.accent
          : Colors.white.withValues(alpha: palette.isDark ? 0.10 : 0.65),
      borderWidth: isSelected ? 2.0 : 0.65,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(21.5),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onOpen,
            child: GestureDetector(
              onLongPressStart: (details) => _showCardQuickMenu(
                context: context,
                globalPosition: details.globalPosition,
                doc: doc,
                palette: palette,
                onLater: onLater,
                onArchive: onArchive,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Enlarged Editorial Album Cover Visual (~52% card height)
                  SizedBox(
                    height: compact ? 112 : 136,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (rawCover.startsWith('http'))
                          CachedNetworkImage(
                            imageUrl: rawCover,
                            httpHeaders: _resolveCoverHeaders(rawCover),
                            fit: BoxFit.cover,
                            placeholder: (_, __) => _MinimalGridArtFallback(
                              doc: doc,
                              palette: palette,
                            ),
                            errorWidget: (_, __, ___) =>
                                _MinimalGridArtFallback(
                              doc: doc,
                              palette: palette,
                            ),
                          )
                        else
                          _MinimalGridArtFallback(
                            doc: doc,
                            palette: palette,
                          ),
                        if (progress > 0.02)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: LinearProgressIndicator(
                              value: progress,
                              minHeight: 2.5,
                              backgroundColor:
                                  Colors.black.withValues(alpha: 0.14),
                              valueColor: AlwaysStoppedAnimation<Color>(
                                progress >= 0.95
                                    ? palette.success
                                    : palette.accent,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),

                  // Crisp Editorial Title (up to 3 lines) + Bottom Source Domain
                  Expanded(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        compact ? 12 : 15,
                        compact ? 9 : 11,
                        compact ? 12 : 15,
                        compact ? 9 : 10,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            eyebrow,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: compact ? 10.5 : 11,
                              fontWeight: FontWeight.w700,
                              color: eyebrowTone,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Expanded(
                            child: Align(
                              alignment: Alignment.topLeft,
                              child: Text(
                                doc.title,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: compact ? 13.6 : 14.8,
                                  height: 1.28,
                                  letterSpacing: -0.2,
                                  fontWeight: FontWeight.w700,
                                  color: palette.textPrimary,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  doc.displayDomain,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: palette.textMuted,
                                  ),
                                ),
                              ),
                              Builder(
                                builder: (btnCtx) => GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTapDown: (d) => _showCardQuickMenu(
                                    context: btnCtx,
                                    globalPosition: d.globalPosition,
                                    doc: doc,
                                    palette: palette,
                                    onLater: onLater,
                                    onArchive: onArchive,
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.only(left: 6),
                                    child: Icon(
                                      LucideIcons.ellipsis,
                                      size: 14,
                                      color: palette.textMuted,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ApplePosterArtFallback extends StatelessWidget {
  final DocumentMeta doc;
  final _ApplePosterColorSpec spec;

  const _ApplePosterArtFallback({
    required this.doc,
    required this.spec,
  });

  @override
  Widget build(BuildContext context) {
    final clean =
        doc.title.trim().isNotEmpty ? doc.title.trim() : doc.displayDomain;
    final monogram =
        clean.isNotEmpty ? String.fromCharCode(clean.runes.first) : 'R';

    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [spec.topCanvasStart, spec.topCanvasEnd],
        ),
      ),
      child: Stack(
        children: [
          Positioned(
            right: -12,
            bottom: -18,
            child: Text(
              monogram.toUpperCase(),
              style: TextStyle(
                fontSize: 108,
                fontWeight: FontWeight.w900,
                height: 1.0,
                color: spec.monogramColor,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(20),
            child: Align(
              alignment: Alignment.bottomLeft,
              child: Text(
                doc.displayDomain.toUpperCase(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.1,
                  color: spec.blockBg.withValues(alpha: 0.85),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MinimalGridArtFallback extends StatelessWidget {
  final DocumentMeta doc;
  final ReaderPalette palette;

  const _MinimalGridArtFallback({
    required this.doc,
    required this.palette,
  });

  @override
  Widget build(BuildContext context) {
    final clean =
        doc.title.trim().isNotEmpty ? doc.title.trim() : doc.displayDomain;
    final monogram =
        clean.isNotEmpty ? String.fromCharCode(clean.runes.first) : 'R';

    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            palette.accentSoft,
            palette.surfaceElevated.withValues(alpha: 0.7),
          ],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            Expanded(
              child: Align(
                alignment: Alignment.bottomLeft,
                child: Text(
                  doc.displayDomain.toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.7,
                    color: palette.accent,
                  ),
                ),
              ),
            ),
            Text(
              monogram.toUpperCase(),
              style: TextStyle(
                fontSize: 38,
                fontWeight: FontWeight.w800,
                color: palette.accent.withValues(alpha: 0.24),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Summoned Frosted-Glass Control Sheet housing:
/// 0. Configurable Folded (`1/2 列`) & Unfolded (`2/3/4 列`) Gallery Column Selector
/// 1. Inbox Priority toggle
/// 2. Library Metrics & Quick Location Filter
/// 3. 4-Category Selector
/// 4. Searchable Multi-Row Tag Cloud
class _HomeFilterControlSheet extends ConsumerStatefulWidget {
  const _HomeFilterControlSheet();

  @override
  ConsumerState<_HomeFilterControlSheet> createState() =>
      _HomeFilterControlSheetState();
}

class _HomeFilterControlSheetState
    extends ConsumerState<_HomeFilterControlSheet> {
  final TextEditingController _tagQueryCtrl = TextEditingController();
  String _tagQuery = '';

  @override
  void dispose() {
    _tagQueryCtrl.dispose();
    super.dispose();
  }

  Widget _buildColumnChoiceChip({
    required ReaderPalette palette,
    required String label,
    required bool active,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(9),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: active ? palette.accent : palette.surface,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(
            color: active ? palette.accent : palette.border,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            color: active ? palette.onAccent : palette.textSecondary,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
    final settings = ref.watch(settingsProvider);
    final filter = ref.watch(workspaceFilterProvider);
    final statsAsync = ref.watch(libraryStatsProvider);
    final tagsAsync = ref.watch(tagStatsProvider);
    final bottomSafe = MediaQuery.paddingOf(context).bottom;
    final hasNonDefault = filter.category != null ||
        filter.tag != null ||
        (filter.location.isNotEmpty && filter.location != 'all') ||
        !filter.prioritizeInbox;

    return Align(
      alignment: Alignment.bottomCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 640,
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: FrostedGlassSurface(
          palette: palette,
          blurSigma: 28,
          opacityBoost: 0.09,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          padding: EdgeInsets.fromLTRB(18, 10, 18, 18 + bottomSafe),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 38,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: palette.textMuted.withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),

                // Header Row
                Row(
                  children: [
                    Icon(
                      LucideIcons.slidersHorizontal,
                      size: 17,
                      color: palette.accent,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '发现画廊排版与筛选概览',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: palette.textPrimary,
                        ),
                      ),
                    ),
                    if (hasNonDefault)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ShadButton.outline(
                          size: ShadButtonSize.sm,
                          height: 30,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          onPressed: () {
                            ref.read(workspaceFilterProvider.notifier).update(
                                  (s) => s.copyWith(
                                    location: 'all',
                                    category: null,
                                    tag: null,
                                    prioritizeInbox: true,
                                  ),
                                );
                          },
                          child: const Text(
                            '重置筛选',
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                      ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: () => Navigator.pop(context),
                      icon: Icon(
                        LucideIcons.x,
                        size: 18,
                        color: palette.textSecondary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                // 0. Folded / Unfolded Column Count Configurator
                Container(
                  padding: const EdgeInsets.all(13),
                  decoration: BoxDecoration(
                    color: palette.surfaceElevated.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(13),
                    border: Border.all(color: palette.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            LucideIcons.layoutGrid,
                            size: 15,
                            color: palette.accent,
                          ),
                          const SizedBox(width: 7),
                          Text(
                            '发现页卡片网格列数（实时生效）',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: palette.textPrimary,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 14,
                        runSpacing: 10,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '合上外屏：',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: palette.textSecondary,
                                ),
                              ),
                              _buildColumnChoiceChip(
                                palette: palette,
                                label: '1 列',
                                active: settings.homeFoldedColumns == 1,
                                onTap: () => ref
                                    .read(settingsProvider.notifier)
                                    .updateMap({'home_folded_columns': '1'}),
                              ),
                              const SizedBox(width: 6),
                              _buildColumnChoiceChip(
                                palette: palette,
                                label: '2 列',
                                active: settings.homeFoldedColumns == 2,
                                onTap: () => ref
                                    .read(settingsProvider.notifier)
                                    .updateMap({'home_folded_columns': '2'}),
                              ),
                            ],
                          ),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '展开/宽屏：',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: palette.textSecondary,
                                ),
                              ),
                              for (final c in MediaQuery.sizeOf(context).width >=
                                      960
                                  ? const [2, 3, 4, 5, 6]
                                  : const [2, 3, 4]) ...[
                                if (c > 2) const SizedBox(width: 6),
                                _buildColumnChoiceChip(
                                  palette: palette,
                                  label: '$c 列',
                                  active: settings.homeUnfoldedColumns == c,
                                  onTap: () => ref
                                      .read(settingsProvider.notifier)
                                      .updateMap({
                                    'home_unfolded_columns': '$c',
                                  }),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),

                // 1. Prioritize Inbox Toggle Row
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: palette.surfaceElevated.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: palette.border),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        LucideIcons.inbox,
                        size: 16,
                        color: filter.prioritizeInbox
                            ? palette.accent
                            : palette.textMuted,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '收件箱优先置顶',
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: palette.textPrimary,
                              ),
                            ),
                            Text(
                              '将新收录未读文章排在归档与稍后读之前',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: palette.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      ShadSwitch(
                        value: filter.prioritizeInbox,
                        onChanged: (val) {
                          ref.read(workspaceFilterProvider.notifier).update(
                                (s) => s.copyWith(prioritizeInbox: val),
                              );
                        },
                      ),
                    ],
                  ),
                ),

                // 2. Library Metrics & Quick Location Partition
                statsAsync.maybeWhen(
                  data: (stats) {
                    final inboxCount = stats.byLocation['new'] ?? 0;
                    final laterCount = stats.byLocation['later'] ?? 0;
                    final feedCount = stats.byLocation['feed'] ?? 0;
                    final archiveCount = stats.byLocation['archive'] ?? 0;
                    return Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '馆藏规模与分区速切',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: palette.textMuted,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              _MetricPillCard(
                                icon: LucideIcons.bookOpen,
                                label: '馆藏精选',
                                value: '${inboxCount + laterCount}',
                                palette: palette,
                                compact: true,
                                highlightAccent: filter.location == 'all',
                                onTap: () => ref
                                    .read(workspaceFilterProvider.notifier)
                                    .update((s) => s.copyWith(location: 'all')),
                              ),
                              _MetricPillCard(
                                icon: LucideIcons.inbox,
                                label: '收件箱待读',
                                value: '$inboxCount',
                                palette: palette,
                                compact: true,
                                highlightAccent: filter.location == 'new',
                                onTap: () => ref
                                    .read(workspaceFilterProvider.notifier)
                                    .update((s) => s.copyWith(location: 'new')),
                              ),
                              _MetricPillCard(
                                icon: LucideIcons.clock,
                                label: '稍后读',
                                value: '$laterCount',
                                palette: palette,
                                compact: true,
                                highlightAccent: filter.location == 'later',
                                onTap: () => ref
                                    .read(workspaceFilterProvider.notifier)
                                    .update(
                                        (s) => s.copyWith(location: 'later')),
                              ),
                              _MetricPillCard(
                                icon: LucideIcons.rss,
                                label: 'RSS 订阅',
                                value: feedCount > 0 ? '$feedCount' : '在线流',
                                palette: palette,
                                compact: true,
                                highlightAccent: filter.location == 'feed',
                                onTap: () => ref
                                    .read(workspaceFilterProvider.notifier)
                                    .update(
                                        (s) => s.copyWith(location: 'feed')),
                              ),
                              _MetricPillCard(
                                icon: LucideIcons.archive,
                                label: '已归档',
                                value: '$archiveCount',
                                palette: palette,
                                compact: true,
                                highlightAccent: filter.location == 'archive',
                                onTap: () => ref
                                    .read(workspaceFilterProvider.notifier)
                                    .update(
                                        (s) => s.copyWith(location: 'archive')),
                              ),
                              _MetricPillCard(
                                icon: LucideIcons.highlighter,
                                label: '精华划线',
                                value: '${stats.totalHighlights}',
                                palette: palette,
                                compact: true,
                              ),
                              _MetricPillCard(
                                icon: LucideIcons.tag,
                                label: '知识标签',
                                value: '${stats.totalTags}',
                                palette: palette,
                                compact: true,
                              ),
                            ],
                          ),
                        ],
                      ),
                    );
                  },
                  orElse: () => const SizedBox.shrink(),
                ),

                // 3. 4-Category Selector
                const SizedBox(height: 16),
                Text(
                  '内容体裁',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: palette.textMuted,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    for (var i = 0;
                        i < _HomeFeedViewState._categoryTabs.length;
                        i++) ...[
                      if (i > 0) const SizedBox(width: 6),
                      Expanded(
                        flex: i == 3 ? 13 : 10,
                        child: _CategoryTabChip(
                          label: _HomeFeedViewState._categoryTabs[i].label,
                          icon: _HomeFeedViewState._categoryTabs[i].icon,
                          isActive: filter.category ==
                              _HomeFeedViewState._categoryTabs[i].category,
                          palette: palette,
                          compact: true,
                          onTap: () {
                            ref.read(workspaceFilterProvider.notifier).update(
                                  (s) => s.copyWith(
                                    category: _HomeFeedViewState
                                        ._categoryTabs[i].category,
                                  ),
                                );
                          },
                        ),
                      ),
                    ],
                  ],
                ),

                // 4. Multi-Row Tag Cloud
                tagsAsync.maybeWhen(
                  data: (tags) {
                    if (tags.isEmpty) return const SizedBox.shrink();
                    final q = _tagQuery.trim().toLowerCase();
                    final filteredTags = (q.isEmpty
                            ? tags.take(36)
                            : tags
                                .where(
                                    (t) => t.name.toLowerCase().contains(q))
                                .take(48))
                        .toList();

                    return Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '热门知识标签',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: palette.textMuted,
                                  ),
                                ),
                              ),
                              if (tags.length > 10)
                                SizedBox(
                                  width: 170,
                                  height: 30,
                                  child: ShadInput(
                                    controller: _tagQueryCtrl,
                                    onChanged: (v) =>
                                        setState(() => _tagQuery = v),
                                    placeholder: Text(
                                      '筛选标签...',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: palette.textMuted,
                                      ),
                                    ),
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: palette.textPrimary,
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 4,
                                    ),
                                    prefix: Padding(
                                      padding: const EdgeInsets.only(right: 4),
                                      child: Icon(
                                        LucideIcons.search,
                                        size: 12,
                                        color: palette.textMuted,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 7,
                            runSpacing: 7,
                            children: [
                              if (q.isEmpty)
                                _TagFilterChip(
                                  label: '全部标签',
                                  count: null,
                                  isActive: filter.tag == null,
                                  palette: palette,
                                  onTap: () {
                                    ref
                                        .read(workspaceFilterProvider.notifier)
                                        .update((s) => s.copyWith(tag: null));
                                  },
                                ),
                              for (final tagStat in filteredTags)
                                _TagFilterChip(
                                  label: '#${tagStat.name}',
                                  count: tagStat.totalCount,
                                  isActive: filter.tag?.toLowerCase() ==
                                      tagStat.key.toLowerCase(),
                                  palette: palette,
                                  onTap: () {
                                    final active = filter.tag?.toLowerCase() ==
                                        tagStat.key.toLowerCase();
                                    ref
                                        .read(workspaceFilterProvider.notifier)
                                        .update(
                                          (s) => s.copyWith(
                                            tag: active ? null : tagStat.name,
                                          ),
                                        );
                                  },
                                ),
                            ],
                          ),
                        ],
                      ),
                    );
                  },
                  orElse: () => const SizedBox.shrink(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _MetricPillCard extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final ReaderPalette palette;
  final bool highlightAccent;
  final bool compact;
  final VoidCallback? onTap;

  const _MetricPillCard({
    required this.icon,
    required this.label,
    required this.value,
    required this.palette,
    this.highlightAccent = false,
    this.compact = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final scope = MasterpieceGlassScope.of(context);
    final fillColor = scope.enabled
        ? palette.glassFill(scope.glassOpacity, boost: 0.06)
        : palette.surface;
    final borderColor = highlightAccent
        ? palette.accent.withValues(alpha: 0.55)
        : (scope.enabled ? palette.glassRimBorder : palette.border);

    return Material(
      color: fillColor,
      borderRadius: BorderRadius.circular(11),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(11),
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 11 : 14,
            vertical: compact ? 8 : 10,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: borderColor, width: 0.95),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: compact ? 26 : 30,
                height: compact ? 26 : 30,
                decoration: BoxDecoration(
                  color: highlightAccent
                      ? palette.accentSoft
                      : palette.surfaceElevated,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  icon,
                  size: compact ? 13.5 : 15,
                  color: highlightAccent
                      ? palette.accent
                      : palette.textSecondary,
                ),
              ),
              SizedBox(width: compact ? 8 : 10),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    value,
                    style: TextStyle(
                      fontSize: compact ? 14 : 15,
                      fontWeight: FontWeight.w700,
                      color: palette.textPrimary,
                    ),
                  ),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: compact ? 10.5 : 11,
                      color: palette.textMuted,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CategoryTabChip extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool isActive;
  final ReaderPalette palette;
  final bool compact;
  final VoidCallback onTap;

  const _CategoryTabChip({
    required this.label,
    required this.icon,
    required this.isActive,
    required this.palette,
    this.compact = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(
          icon,
          size: compact ? 13 : 14,
          color: isActive ? palette.onAccent : palette.textSecondary,
        ),
        SizedBox(width: compact ? 4 : 6),
        Text(
          label,
          style: TextStyle(
            fontSize: compact ? 12.2 : 13,
            fontWeight: isActive ? FontWeight.w600 : FontWeight.w500,
            color: isActive ? palette.onAccent : palette.textSecondary,
          ),
        ),
      ],
    );

    final scope = MasterpieceGlassScope.of(context);
    final inactiveFill = scope.enabled
        ? palette.glassFill(scope.glassOpacity, boost: 0.06)
        : palette.surface;
    final inactiveBorder =
        scope.enabled ? palette.glassRimBorder : palette.border;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(9),
        child: FrostedGlassSurface(
          palette: palette,
          borderRadius: BorderRadius.circular(9),
          blurSigma: 18,
          showShadow: false,
          customFillColor: isActive ? palette.accent : inactiveFill,
          customBorderColor: isActive ? palette.accent : inactiveBorder,
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 6 : 14,
            vertical: 7,
          ),
          child: Center(
            child: compact
                ? FittedBox(
                    fit: BoxFit.scaleDown,
                    child: content,
                  )
                : content,
          ),
        ),
      ),
    );
  }
}

class _TagFilterChip extends StatelessWidget {
  final String label;
  final int? count;
  final bool isActive;
  final ReaderPalette palette;
  final VoidCallback onTap;

  const _TagFilterChip({
    required this.label,
    required this.count,
    required this.isActive,
    required this.palette,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final scope = MasterpieceGlassScope.of(context);
    final fill = isActive
        ? (scope.enabled
            ? palette.glassSelectedFill(scope.glassOpacity)
            : palette.accentSoft)
        : (scope.enabled
            ? palette.glassFill(scope.glassOpacity, boost: 0.05)
            : palette.surfaceElevated);
    final borderCol = isActive
        ? palette.accent
        : (scope.enabled ? palette.glassRimBorder : palette.border);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
          decoration: BoxDecoration(
            color: fill,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: borderCol, width: 0.95),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: isActive ? FontWeight.w600 : FontWeight.w500,
                  color: isActive ? palette.accent : palette.textSecondary,
                ),
              ),
              if (count != null) ...[
                const SizedBox(width: 5),
                Text(
                  '$count',
                  style: TextStyle(
                    fontSize: 11,
                    color: isActive ? palette.accent : palette.textMuted,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
