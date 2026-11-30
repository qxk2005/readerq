import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../models/reader_models.dart';
import '../../state/app_providers.dart';
import '../../theme/reader_theme.dart';
import '../common/masterpiece_glass.dart';

/// Refined editorial home gallery view with adaptive 1–4 column `SliverGrid`,
/// library metrics, Inbox Priority toggle, category tabs, and top tags bar.
/// Preserves scroll position and selected-card focus across foldable full-width <-> 2-page split transitions.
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

  bool _hasNonDefaultFilter(WorkspaceFilter f) {
    final hasLoc = f.location.isNotEmpty && f.location != 'all';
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

  int _resolveColumns(double width) {
    if (width < 560) return 1;
    if (width < 920) return 2;
    if (width < 1320) return 3;
    return 4;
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

    const headerApprox = 228.0;
    const rowStride = 328.0; // mainAxisExtent (312) + mainAxisSpacing (16)

    final oldOffset = _scrollController.hasClients ? _scrollController.offset : 0.0;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final pos = _scrollController.position;
      if (selectedId != null) {
        final idx = items.indexWhere((d) => d.id == selectedId);
        if (idx >= 0) {
          final rowIdx = idx ~/ newCols;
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

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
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
          final columnCount = _resolveColumns(width);
          final horizontalPad = width < 640 ? 16.0 : 28.0;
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

          // Full-screen Art Appreciation Mode (tap anywhere to return to reading stream!)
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
                // 1. Frameless Museum Placard OR Minimalist Greeting Header (zero 4-row filter clutter!)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.only(
                      top: glassScope.enabled
                          ? 0
                          : (widget.compactTopPadding
                              ? 10
                              : (width < 640 ? 18 : 26)),
                      bottom: 8,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (glassScope.enabled && glassScope.artwork != null)
                          MasterpieceExhibitionHeader(
                            artwork: glassScope.artwork!,
                            horizontalPad: horizontalPad,
                            compact: width < 560,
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
                                  child: const Text('筛选与馆藏'),
                                ),
                              ],
                            ),
                          ),

                        // Conditional slim active filter indicator (hidden completely in default state!)
                        if (hasFilters) ...[
                          const SizedBox(height: 8),
                          Padding(
                            padding:
                                EdgeInsets.symmetric(horizontal: horizontalPad),
                            child: FrostedGlassSurface(
                              palette: palette,
                              borderRadius: BorderRadius.circular(999),
                              blurSigma: 20,
                              opacityBoost: 0.05,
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

                // 2. Main Editorial Grid Content
                if (listState.isLoading && listState.items.isEmpty)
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
                            '正在编排阅读画廊...',
                            style: TextStyle(
                              fontSize: 13,
                              color: palette.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                else if (listState.items.isEmpty)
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
                            borderRadius: BorderRadius.circular(18),
                            padding: const EdgeInsets.all(28),
                            blurSigma: 24,
                            opacityBoost: 0.04,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 56,
                                  height: 56,
                                  decoration: BoxDecoration(
                                    color: palette.accentSoft,
                                    borderRadius: BorderRadius.circular(16),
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
                                  '试试切换上方的分类与标签，或前往设置同步 Readwise 文库',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: palette.textSecondary,
                                  ),
                                ),
                                if (filter.category != null ||
                                    filter.tag != null ||
                                    filter.search.isNotEmpty) ...[
                                  const SizedBox(height: 16),
                                  ShadButton.outline(
                                    size: ShadButtonSize.sm,
                                    onPressed: () {
                                      ref
                                          .read(
                                              workspaceFilterProvider.notifier)
                                          .update(
                                            (s) => s.copyWith(
                                              category: null,
                                              tag: null,
                                              search: '',
                                              location: 'all',
                                            ),
                                          );
                                    },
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
                else
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      horizontalPad,
                      8,
                      horizontalPad,
                      24,
                    ),
                    sliver: SliverGrid(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: columnCount,
                        mainAxisSpacing: 16,
                        crossAxisSpacing: 16,
                        mainAxisExtent: 312,
                      ),
                      delegate: SliverChildBuilderDelegate(
                        (context, index) {
                          final doc = listState.items[index];
                          final isSelected = doc.id == selectedId;
                          return _EditorialFeedCard(
                            key: ValueKey('feed_${doc.id}'),
                            doc: doc,
                            isSelected: isSelected,
                            palette: palette,
                            onOpen: () {
                              ref
                                  .read(activeDocumentProvider.notifier)
                                  .selectDocument(doc.id);
                              widget.onOpenDocument?.call(doc);
                            },
                            onArchive: () {
                              ref
                                  .read(documentListProvider.notifier)
                                  .moveDocumentsOptimistic(
                                    [doc.id],
                                    'archive',
                                  );
                            },
                            onLater: () {
                              ref
                                  .read(documentListProvider.notifier)
                                  .moveDocumentsOptimistic(
                                    [doc.id],
                                    'later',
                                  );
                            },
                          );
                        },
                        childCount: listState.items.length,
                      ),
                    ),
                  ),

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

/// Summoned Frosted-Glass Control Sheet housing all 4 filter/stats controls on demand:
/// 1. Inbox Priority toggle
/// 2. Library Metrics & Quick Location Filter (`全部馆藏` / `收件箱待读` / `稍后读` / `精华划线` / `知识标签`)
/// 3. 4-Category Selector (`全部 / 文章 / 视频 / 书籍与摘录`)
/// 4. Searchable Multi-Row Tag Cloud (`全部标签` + `#标签`)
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

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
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
          maxHeight: MediaQuery.sizeOf(context).height * 0.82,
        ),
        child: FrostedGlassSurface(
          palette: palette,
          blurSigma: 28,
          opacityBoost: 0.08,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          padding: EdgeInsets.fromLTRB(18, 10, 18, 18 + bottomSafe),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Grabber handle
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
                        '筛选流与馆藏概览',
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
                            '恢复默认',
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
                                label: '全部馆藏',
                                value: '${stats.totalDocuments}',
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

                // 4. Multi-Row Tag Cloud (zero horizontal clipping!)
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

class _EditorialFeedCard extends StatefulWidget {
  final DocumentMeta doc;
  final bool isSelected;
  final ReaderPalette palette;
  final VoidCallback onOpen;
  final VoidCallback onArchive;
  final VoidCallback onLater;

  const _EditorialFeedCard({
    super.key,
    required this.doc,
    required this.isSelected,
    required this.palette,
    required this.onOpen,
    required this.onArchive,
    required this.onLater,
  });

  @override
  State<_EditorialFeedCard> createState() => _EditorialFeedCardState();
}

class _EditorialFeedCardState extends State<_EditorialFeedCard> {
  bool _hovered = false;

  Map<String, String> _coverHeaders(String url) {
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

  String _locationBadgeText(String loc) {
    switch (loc) {
      case 'new':
        return '收件箱';
      case 'later':
        return '稍后读';
      case 'archive':
        return '已归档';
      case 'feed':
        return '订阅源';
      default:
        return loc;
    }
  }

  @override
  Widget build(BuildContext context) {
    final doc = widget.doc;
    final palette = widget.palette;
    final progress = doc.readingProgress.clamp(0.0, 1.0);
    final rawCover = doc.imageUrl?.trim() ?? '';
    final summary = (doc.summary?.trim().isNotEmpty == true)
        ? doc.summary!.trim()
        : (doc.notes?.trim().isNotEmpty == true
            ? doc.notes!.trim()
            : '点击进入原生 120Hz 精读视图，体验点选划线与 AI 深度解读。');

    final readEstimate = doc.readingTime?.trim().isNotEmpty == true
        ? doc.readingTime!.trim()
        : (doc.wordCount > 0 ? '${(doc.wordCount / 260).ceil()} 分钟' : '');

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: FrostedGlassSurface(
        palette: palette,
        borderRadius: BorderRadius.circular(14),
        blurSigma: 22,
        opacityBoost: 0.03,
        isSelected: widget.isSelected,
        customBorderColor: widget.isSelected
            ? palette.accent
            : (_hovered ? palette.accent.withValues(alpha: 0.5) : null),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
            onTap: widget.onOpen,
            borderRadius: BorderRadius.circular(14),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(13),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 1. Cover Header (128px)
                SizedBox(
                  height: 128,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (rawCover.startsWith('http'))
                        CachedNetworkImage(
                          imageUrl: rawCover,
                          httpHeaders: _coverHeaders(rawCover),
                          fit: BoxFit.cover,
                          placeholder: (_, __) => _EditorialFallbackCover(
                            doc: doc,
                            palette: palette,
                          ),
                          errorWidget: (_, __, ___) => _EditorialFallbackCover(
                            doc: doc,
                            palette: palette,
                          ),
                        )
                      else
                        _EditorialFallbackCover(
                          doc: doc,
                          palette: palette,
                        ),

                      // Subtle top vignette for badge legibility
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        height: 46,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Colors.black.withValues(alpha: 0.42),
                                Colors.transparent,
                              ],
                            ),
                          ),
                        ),
                      ),

                      // Top-left & Top-right Badges
                      Positioned(
                        top: 8,
                        left: 10,
                        right: 10,
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.62),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    doc.isVideo
                                        ? LucideIcons.play
                                        : (doc.category == 'book'
                                            ? LucideIcons.bookOpen
                                            : LucideIcons.fileText),
                                    size: 11,
                                    color: Colors.white,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    _locationBadgeText(doc.location),
                                    style: const TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.white,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const Spacer(),
                            if (doc.hasBlog)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: palette.accent.withValues(alpha: 0.9),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      LucideIcons.sparkles,
                                      size: 10,
                                      color: palette.onAccent,
                                    ),
                                    const SizedBox(width: 3),
                                    Text(
                                      'AI 解读',
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w600,
                                        color: palette.onAccent,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),

                      // Bottom subtle reading progress bar
                      if (progress > 0)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: LinearProgressIndicator(
                            value: progress,
                            minHeight: 3,
                            backgroundColor:
                                Colors.black.withValues(alpha: 0.25),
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

                // 2. Editorial Body
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          doc.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            height: 1.35,
                            fontWeight: FontWeight.w700,
                            color: palette.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Expanded(
                          child: Text(
                            summary,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              height: 1.45,
                              color: palette.textSecondary,
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),

                        // Footer: Domain + Highlight Badge (ONLY when > 0) + Quick Later/Archive
                        Row(
                          children: [
                            Expanded(
                              child: Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      [
                                        doc.displayDomain,
                                        if (readEstimate.isNotEmpty)
                                          readEstimate,
                                      ].join(' · '),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: palette.textMuted,
                                      ),
                                    ),
                                  ),
                                  if (doc.highlightsCount > 0) ...[
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: palette.highlightBg('yellow'),
                                        borderRadius: BorderRadius.circular(5),
                                      ),
                                      child: Text(
                                        '🖍️ ${doc.highlightsCount}',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                          color: palette.textPrimary,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            const SizedBox(width: 4),
                            if (doc.location != 'later')
                              Tooltip(
                                message: '移至稍后读',
                                child: InkWell(
                                  onTap: widget.onLater,
                                  borderRadius: BorderRadius.circular(6),
                                  child: Padding(
                                    padding: const EdgeInsets.all(5),
                                    child: Icon(
                                      LucideIcons.clock,
                                      size: 14,
                                      color: palette.textMuted,
                                    ),
                                  ),
                                ),
                              ),
                            if (doc.location != 'archive')
                              Tooltip(
                                message: '归档',
                                child: InkWell(
                                  onTap: widget.onArchive,
                                  borderRadius: BorderRadius.circular(6),
                                  child: Padding(
                                    padding: const EdgeInsets.all(5),
                                    child: Icon(
                                      LucideIcons.archive,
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

class _EditorialFallbackCover extends StatelessWidget {
  final DocumentMeta doc;
  final ReaderPalette palette;

  const _EditorialFallbackCover({
    required this.doc,
    required this.palette,
  });

  @override
  Widget build(BuildContext context) {
    final clean = doc.title.trim().isNotEmpty
        ? doc.title.trim()
        : doc.displayDomain;
    final monogram =
        clean.isNotEmpty ? String.fromCharCode(clean.runes.first) : 'R';

    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            palette.accentSoft,
            palette.surfaceElevated,
          ],
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.end,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  doc.displayDomain.toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.8,
                    color: palette.accent,
                  ),
                ),
                if (doc.author != null && doc.author!.trim().isNotEmpty)
                  Text(
                    doc.author!.trim(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: palette.textSecondary,
                    ),
                  ),
              ],
            ),
          ),
          Text(
            monogram.toUpperCase(),
            style: TextStyle(
              fontSize: 44,
              fontWeight: FontWeight.w800,
              color: palette.accent.withValues(alpha: 0.26),
            ),
          ),
        ],
      ),
    );
  }
}
