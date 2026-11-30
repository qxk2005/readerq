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
    final statsAsync = ref.watch(libraryStatsProvider);
    final tagsAsync = ref.watch(tagStatsProvider);
    final listState = ref.watch(documentListProvider);
    final selectedId =
        ref.watch(activeDocumentProvider.select((s) => s.selectedId));
    final glassScope = MasterpieceGlassScope.of(context);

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
                // 1. Museum Exhibition Placard (when Masterpiece Wallpaper is active) OR Classic Editorial Header
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.only(
                      top: widget.compactTopPadding ? 8 : (width < 640 ? 16 : 24),
                      bottom: 12,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (glassScope.enabled && glassScope.artwork != null)
                          MasterpieceExhibitionHeader(
                            artwork: glassScope.artwork!,
                            wallpaperMode: glassScope.wallpaperMode,
                            horizontalPad: horizontalPad,
                            compact: width < 560,
                            onCycleNextArtwork: () {
                              final nextId =
                                  MasterpieceGalleryCatalog.nextArtworkId(
                                glassScope.artwork!.id,
                              );
                              ref.read(settingsProvider.notifier).updateMap({
                                'wallpaper_mode': 'fixed',
                                'wallpaper_id': nextId,
                              });
                            },
                            trailingToggle: Align(
                              alignment: Alignment.centerLeft,
                              child: _PrioritizeInboxToggle(
                                value: filter.prioritizeInbox,
                                palette: palette,
                                onChanged: (val) {
                                  ref
                                      .read(workspaceFilterProvider.notifier)
                                      .update(
                                        (s) => s.copyWith(prioritizeInbox: val),
                                      );
                                },
                              ),
                            ),
                          )
                        else
                          Padding(
                            padding:
                                EdgeInsets.symmetric(horizontal: horizontalPad),
                            child: Wrap(
                              spacing: 16,
                              runSpacing: 12,
                              alignment: WrapAlignment.spaceBetween,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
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
                                _PrioritizeInboxToggle(
                                  value: filter.prioritizeInbox,
                                  palette: palette,
                                  onChanged: (val) {
                                    ref
                                        .read(workspaceFilterProvider.notifier)
                                        .update(
                                          (s) =>
                                              s.copyWith(prioritizeInbox: val),
                                        );
                                  },
                                ),
                              ],
                            ),
                          ),

                        const SizedBox(height: 14),

                        // Quick Library Metrics Strip (Full-bleed horizontal scroll with soft edge fade!)
                        statsAsync.when(
                          data: (stats) => _LibraryMetricsStrip(
                            stats: stats,
                            palette: palette,
                            horizontalPad: horizontalPad,
                            compact: width < 520,
                            onSelectInbox: () {
                              ref
                                  .read(workspaceFilterProvider.notifier)
                                  .update((s) => s.copyWith(location: 'new'));
                            },
                            onSelectLater: () {
                              ref
                                  .read(workspaceFilterProvider.notifier)
                                  .update((s) => s.copyWith(location: 'later'));
                            },
                            onSelectAll: () {
                              ref
                                  .read(workspaceFilterProvider.notifier)
                                  .update((s) => s.copyWith(location: 'all'));
                            },
                          ),
                          loading: () => const SizedBox(height: 54),
                          error: (_, __) => const SizedBox.shrink(),
                        ),

                        const SizedBox(height: 14),

                        // Category Quick Tabs: ALL 4 fit cleanly on 1 single line with ZERO clipping!
                        Padding(
                          padding:
                              EdgeInsets.symmetric(horizontal: horizontalPad),
                          child: width < 540
                              ? Row(
                                  children: [
                                    for (var i = 0;
                                        i < _categoryTabs.length;
                                        i++) ...[
                                      if (i > 0) const SizedBox(width: 6),
                                      Expanded(
                                        flex: i == 3 ? 13 : 10,
                                        child: _CategoryTabChip(
                                          label: _categoryTabs[i].label,
                                          icon: _categoryTabs[i].icon,
                                          isActive: filter.category ==
                                              _categoryTabs[i].category,
                                          palette: palette,
                                          compact: true,
                                          onTap: () {
                                            ref
                                                .read(workspaceFilterProvider
                                                    .notifier)
                                                .update(
                                                  (s) => s.copyWith(
                                                    category: _categoryTabs[i]
                                                        .category,
                                                  ),
                                                );
                                          },
                                        ),
                                      ),
                                    ],
                                  ],
                                )
                              : Row(
                                  children: [
                                    for (final tab in _categoryTabs)
                                      Padding(
                                        padding:
                                            const EdgeInsets.only(right: 8),
                                        child: _CategoryTabChip(
                                          label: tab.label,
                                          icon: tab.icon,
                                          isActive:
                                              filter.category == tab.category,
                                          palette: palette,
                                          onTap: () {
                                            ref
                                                .read(workspaceFilterProvider
                                                    .notifier)
                                                .update(
                                                  (s) => s.copyWith(
                                                    category: tab.category,
                                                  ),
                                                );
                                          },
                                        ),
                                      ),
                                  ],
                                ),
                        ),

                        const SizedBox(height: 12),

                        // Horizontal Scrollable Top Tags Bar (Full-bleed + Soft Edge Fade Mask!)
                        tagsAsync.when(
                          data: (tags) {
                            if (tags.isEmpty) return const SizedBox.shrink();
                            final topTags = tags.take(36).toList();
                            return SizedBox(
                              height: 32,
                              child: _EdgeFadeHorizontalScroll(
                                child: ListView.separated(
                                  scrollDirection: Axis.horizontal,
                                  padding: EdgeInsets.only(
                                    left: horizontalPad,
                                    right: horizontalPad + 20,
                                  ),
                                  itemCount: topTags.length + 1,
                                  separatorBuilder: (_, __) =>
                                      const SizedBox(width: 6),
                                  itemBuilder: (context, idx) {
                                    if (idx == 0) {
                                      final allActive = filter.tag == null;
                                      return _TagFilterChip(
                                        label: '全部标签',
                                        count: null,
                                        isActive: allActive,
                                        palette: palette,
                                        onTap: () {
                                          ref
                                              .read(workspaceFilterProvider
                                                  .notifier)
                                              .update(
                                                (s) => s.copyWith(tag: null),
                                              );
                                        },
                                      );
                                    }
                                    final tagStat = topTags[idx - 1];
                                    final isActive =
                                        filter.tag?.toLowerCase() ==
                                            tagStat.key.toLowerCase();
                                    return _TagFilterChip(
                                      label: '#${tagStat.name}',
                                      count: tagStat.totalCount,
                                      isActive: isActive,
                                      palette: palette,
                                      onTap: () {
                                        ref
                                            .read(workspaceFilterProvider
                                                .notifier)
                                            .update(
                                              (s) => s.copyWith(
                                                tag: isActive
                                                    ? null
                                                    : tagStat.name,
                                              ),
                                            );
                                      },
                                    );
                                  },
                                ),
                              ),
                            );
                          },
                          loading: () => const SizedBox(height: 32),
                          error: (_, __) => const SizedBox.shrink(),
                        ),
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

class _PrioritizeInboxToggle extends StatelessWidget {
  final bool value;
  final ReaderPalette palette;
  final ValueChanged<bool> onChanged;

  const _PrioritizeInboxToggle({
    required this.value,
    required this.palette,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return FrostedGlassSurface(
      palette: palette,
      borderRadius: BorderRadius.circular(999),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      blurSigma: 18,
      opacityBoost: 0.04,
      showShadow: false,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            LucideIcons.inbox,
            size: 14,
            color: value ? palette.accent : palette.textMuted,
          ),
          const SizedBox(width: 7),
          Text(
            '收件箱优先',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: palette.textPrimary,
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            height: 22,
            child: FittedBox(
              fit: BoxFit.contain,
              child: ShadSwitch(
                value: value,
                onChanged: onChanged,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Reactive horizontal scroll wrapper that applies a soft alpha fade mask at
/// overflowing left/right edges so pills & metric cards never look harshly sliced!
class _EdgeFadeHorizontalScroll extends StatefulWidget {
  final Widget child;

  const _EdgeFadeHorizontalScroll({required this.child});

  @override
  State<_EdgeFadeHorizontalScroll> createState() =>
      _EdgeFadeHorizontalScrollState();
}

class _EdgeFadeHorizontalScrollState extends State<_EdgeFadeHorizontalScroll> {
  bool _fadeLeft = false;
  bool _fadeRight = true;

  void _updateFromMetrics(ScrollMetrics m) {
    if (m.axis != Axis.horizontal) return;
    final nextLeft = m.pixels > 3.0;
    final nextRight = m.maxScrollExtent > 3.0 && m.pixels < m.maxScrollExtent - 3.0;
    if (nextLeft != _fadeLeft || nextRight != _fadeRight) {
      setState(() {
        _fadeLeft = nextLeft;
        _fadeRight = nextRight;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (n) {
        _updateFromMetrics(n.metrics);
        return false;
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          _updateFromMetrics(n.metrics);
          return false;
        },
        child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (rect) {
            return LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: [
                _fadeLeft ? Colors.transparent : Colors.white,
                Colors.white,
                Colors.white,
                _fadeRight ? Colors.transparent : Colors.white,
              ],
              stops: [
                0.0,
                _fadeLeft ? 0.055 : 0.0,
                _fadeRight ? 0.89 : 1.0,
                1.0,
              ],
            ).createShader(rect);
          },
          child: widget.child,
        ),
      ),
    );
  }
}

class _LibraryMetricsStrip extends StatelessWidget {
  final LibraryStats stats;
  final ReaderPalette palette;
  final double horizontalPad;
  final bool compact;
  final VoidCallback onSelectInbox;
  final VoidCallback onSelectLater;
  final VoidCallback onSelectAll;

  const _LibraryMetricsStrip({
    required this.stats,
    required this.palette,
    required this.horizontalPad,
    this.compact = false,
    required this.onSelectInbox,
    required this.onSelectLater,
    required this.onSelectAll,
  });

  @override
  Widget build(BuildContext context) {
    final inboxCount = stats.byLocation['new'] ?? 0;
    final laterCount = stats.byLocation['later'] ?? 0;
    final gap = compact ? 8.0 : 10.0;

    return _EdgeFadeHorizontalScroll(
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.only(
          left: horizontalPad,
          right: horizontalPad + 22,
        ),
        child: Row(
          children: [
            _MetricPillCard(
              icon: LucideIcons.bookOpen,
              label: '全部馆藏',
              value: '${stats.totalDocuments}',
              palette: palette,
              compact: compact,
              onTap: onSelectAll,
            ),
            SizedBox(width: gap),
            _MetricPillCard(
              icon: LucideIcons.inbox,
              label: '收件箱待读',
              value: '$inboxCount',
              palette: palette,
              compact: compact,
              highlightAccent: inboxCount > 0,
              onTap: onSelectInbox,
            ),
            SizedBox(width: gap),
            _MetricPillCard(
              icon: LucideIcons.clock,
              label: '稍后读',
              value: '$laterCount',
              palette: palette,
              compact: compact,
              onTap: onSelectLater,
            ),
            SizedBox(width: gap),
            _MetricPillCard(
              icon: LucideIcons.highlighter,
              label: '精华划线',
              value: '${stats.totalHighlights}',
              palette: palette,
              compact: compact,
            ),
            SizedBox(width: gap),
            _MetricPillCard(
              icon: LucideIcons.tag,
              label: '知识标签',
              value: '${stats.totalTags}',
              palette: palette,
              compact: compact,
            ),
          ],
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
