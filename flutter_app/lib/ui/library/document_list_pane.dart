import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:super_sliver_list/super_sliver_list.dart';

import '../../models/reader_models.dart';
import '../../services/ios_duo_shell_service.dart';
import '../../services/reader_haptics.dart';
import '../../state/app_providers.dart';
import '../../theme/reader_theme.dart';
import '../common/masterpiece_glass.dart';
import '../common/swipeable_article_row.dart';
import '../reader/reading_companion_list.dart';
import '../reader/unified_reading_paper.dart';

/// 120Hz virtualized document list pane supporting both Rich Card (`full`) and
/// 40px Compact Single-Row (`slim`) modes across 100,000+ Readwise articles.
class DocumentListPane extends ConsumerStatefulWidget {
  final void Function(DocumentMeta doc)? onDocumentSelected;
  final bool isDockedSidebar;
  final VoidCallback? onCollapsePane;

  const DocumentListPane({
    super.key,
    this.onDocumentSelected,
    this.isDockedSidebar = false,
    this.onCollapsePane,
  });

  @override
  ConsumerState<DocumentListPane> createState() => _DocumentListPaneState();
}

class _DocumentListPaneState extends ConsumerState<DocumentListPane> {
  late final TextEditingController _searchController;
  final FocusNode _searchFocusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();
  final ListController _listController = ListController();
  Timer? _debounceTimer;
  bool _isEmptyingTrash = false;
  bool _dockedSearchOpen = false;

  static const List<({String id, String label, IconData icon})> _locationPills =
      [
    (id: 'all', label: '全部', icon: LucideIcons.layoutList),
    (id: 'new', label: '收件箱', icon: LucideIcons.inbox),
    (id: 'later', label: '稍后读', icon: LucideIcons.clock),
    (id: 'feed', label: 'RSS 订阅', icon: LucideIcons.rss),
    (id: 'archive', label: '归档', icon: LucideIcons.archive),
    (id: 'trash', label: '垃圾箱', icon: LucideIcons.trash2),
  ];

  @override
  void initState() {
    super.initState();
    final initialSearch = ref.read(workspaceFilterProvider).search;
    _searchController = TextEditingController(text: initialSearch);
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _listController.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 420) {
      ref.read(documentListProvider.notifier).loadMore();
    }
  }

  void _onSearchChanged(String value) {
    setState(() {});
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 220), () {
      if (!mounted) return;
      final current = ref.read(workspaceFilterProvider);
      if (current.search != value) {
        ref.read(workspaceFilterProvider.notifier).state =
            current.copyWith(search: value);
      }
    });
  }

  void _clearSearch() {
    _debounceTimer?.cancel();
    _searchController.clear();
    setState(() {});
    final current = ref.read(workspaceFilterProvider);
    if (current.search.isNotEmpty) {
      ref.read(workspaceFilterProvider.notifier).state =
          current.copyWith(search: '');
    }
  }

  Future<void> _confirmAndEmptyTrash(ReaderPalette palette) async {
    if (_isEmptyingTrash) return;
    final confirmed = await showShadDialog<bool>(
      context: context,
      builder: (ctx) => ShadDialog.alert(
        title: const Text('确认清空全部垃圾箱？'),
        description: const Text(
          '此操作将彻底删除垃圾箱中的所有文档及本地缓存，且无法撤销。',
        ),
        actions: [
          ShadButton.outline(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          ShadButton.destructive(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('彻底清空'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isEmptyingTrash = true);
    try {
      final deleted =
          await ref.read(documentListProvider.notifier).emptyAllTrash();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已彻底清空垃圾箱（共清理 $deleted 篇文档）'),
          behavior: SnackBarBehavior.floating,
          backgroundColor: palette.surfaceElevated,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _isEmptyingTrash = false);
      }
    }
  }

  void _handleSelectDocument(DocumentMeta doc) {
    ref.read(activeDocumentProvider.notifier).selectDocument(doc.id);
    widget.onDocumentSelected?.call(doc);
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
    final filter = ref.watch(workspaceFilterProvider);
    final docListMode =
        ref.watch(settingsProvider.select((s) => s.docListMode));
    final listState = ref.watch(documentListProvider);
    final selectedDocId =
        ref.watch(activeDocumentProvider.select((s) => s.selectedId));

    ref.listen<String>(
      workspaceFilterProvider.select((f) => f.search),
      (prev, next) {
        if (!_searchFocusNode.hasFocus && _searchController.text != next) {
          _searchController.text = next;
          if (mounted) setState(() {});
        }
      },
    );

    ref.listen<int>(duoSearchFocusTickProvider, (_, __) {
      if (mounted) {
        _searchFocusNode.requestFocus();
      }
    });

    final isSlim = docListMode == 'slim';
    final glassScope = MasterpieceGlassScope.of(context);
    final mq = MediaQuery.of(context);
    final duoState = ref.watch(duoShellStateProvider);
    final docked = widget.isDockedSidebar;
    final isDockedReadingCompanion = docked && selectedDocId != null;
    final headerMetrics = DockedReadingPaperScope.maybeOf(context)?.metrics ??
        DockedReadingHeaderMetrics.compute(mq: mq, duoState: duoState);
    final topSearchInset =
        docked ? (mq.padding.top > 0 ? mq.padding.top + 8.0 : 12.0) : 10.0;

    final headerControls = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1. Search Bar + Full/Slim Mode Toggle
        Padding(
          padding: EdgeInsets.fromLTRB(12, topSearchInset, 12, 8),
          child: Row(
                    children: [
                      Expanded(
                        child: SizedBox(
                          height: 36,
                          child: ShadInput(
                            controller: _searchController,
                            focusNode: _searchFocusNode,
                            placeholder: Text(
                              '搜索标题、作者、标签或全文...',
                              style: TextStyle(
                                fontSize: 13,
                                color: palette.textMuted,
                              ),
                            ),
                            style: TextStyle(
                              fontSize: 13,
                              color: palette.textPrimary,
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            prefix: Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: Icon(
                                LucideIcons.search,
                                size: 15,
                                color: palette.textMuted,
                              ),
                            ),
                            suffix: _searchController.text.isNotEmpty
                                ? GestureDetector(
                                    onTap: _clearSearch,
                                    behavior: HitTestBehavior.opaque,
                                    child: Padding(
                                      padding: const EdgeInsets.only(left: 4),
                                      child: Icon(
                                        LucideIcons.x,
                                        size: 14,
                                        color: palette.textMuted,
                                      ),
                                    ),
                                  )
                                : null,
                            onChanged: _onSearchChanged,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      if (filter.location == 'feed') ...[
                        Tooltip(
                          message: '打开完整 RSS 订阅源目录树',
                          child: ShadButton.outline(
                            width: 36,
                            height: 36,
                            padding: EdgeInsets.zero,
                            onPressed: () => ref
                                .read(workspaceFilterProvider.notifier)
                                .update(
                                  (s) => s.copyWith(
                                    navTab: 'feeds',
                                    location: 'all',
                                  ),
                                ),
                            child: Icon(
                              LucideIcons.folderTree,
                              size: 15,
                              color: palette.accent,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Tooltip(
                          message: '刷新云端最新 RSS 订阅流',
                          child: ShadButton.outline(
                            width: 36,
                            height: 36,
                            padding: EdgeInsets.zero,
                            onPressed: listState.isFetchingCloudFeed
                                ? null
                                : () => ref
                                    .read(documentListProvider.notifier)
                                    .refresh(forceCloudFeed: true),
                            child: listState.isFetchingCloudFeed
                                ? SizedBox(
                                    width: 15,
                                    height: 15,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: palette.accent,
                                    ),
                                  )
                                : Icon(
                                    LucideIcons.refreshCw,
                                    size: 15,
                                    color: palette.accent,
                                  ),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      Tooltip(
                        message: isSlim ? '切换为丰富卡片视图' : '切换为紧凑单行视图',
                        child: ShadButton.outline(
                          width: 36,
                          height: 36,
                          padding: EdgeInsets.zero,
                          onPressed: () => ref
                              .read(settingsProvider.notifier)
                              .toggleDocListMode(),
                          child: Icon(
                            isSlim ? LucideIcons.rows2 : LucideIcons.rows3,
                            size: 16,
                            color: palette.textSecondary,
                          ),
                        ),
                      ),
                      if (widget.onCollapsePane != null) ...[
                        const SizedBox(width: 6),
                        Tooltip(
                          message: '收起文章列表',
                          child: ShadButton.outline(
                            key: const ValueKey('collapse_doc_list_btn'),
                            width: 36,
                            height: 36,
                            padding: EdgeInsets.zero,
                            onPressed: () {
                              ReaderHaptics.lightTap();
                              widget.onCollapsePane!();
                            },
                            child: Icon(
                              LucideIcons.panelLeftClose,
                              size: 15,
                              color: palette.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),

                // 2. Quick Location Filter Pills (with dynamic right/left optical fade affordance)
                SizedBox(
                  height: 34,
                  child: HorizontalEdgeFadeMask(
                    leftFadeWidth: 20,
                    rightFadeWidth: 34,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      itemCount: _locationPills.length,
                      separatorBuilder: (_, __) => const SizedBox(width: 6),
                      itemBuilder: (context, index) {
                        final pill = _locationPills[index];
                        final active = filter.location == pill.id;
                        return _LocationFilterPill(
                          label: pill.label,
                          icon: pill.icon,
                          isActive: active,
                          palette: palette,
                          onTap: () {
                            ref.read(workspaceFilterProvider.notifier).update(
                                  (s) => s.copyWith(location: pill.id),
                                );
                            if (_scrollController.hasClients) {
                              _scrollController.jumpTo(0);
                            }
                          },
                        );
                      },
                    ),
                  ),
                ),

                // 3. Active Tag / Category Filter Chips + Trash Banner
                if (filter.tag != null ||
                    filter.category != null ||
                    filter.location == 'trash')
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 2),
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (filter.category != null)
                          _ActiveFilterChip(
                            icon: LucideIcons.bookmark,
                            label: _formatCategoryName(filter.category!),
                            palette: palette,
                            onClear: () => ref
                                .read(workspaceFilterProvider.notifier)
                                .update((s) => s.copyWith(category: null)),
                          ),
                        if (filter.tag != null)
                          _ActiveFilterChip(
                            icon: LucideIcons.tag,
                            label: '#${filter.tag}',
                            palette: palette,
                            onClear: () => ref
                                .read(workspaceFilterProvider.notifier)
                                .update((s) => s.copyWith(tag: null)),
                          ),
                        if (filter.location == 'trash')
                          ShadButton.destructive(
                            size: ShadButtonSize.sm,
                            height: 28,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            enabled:
                                !_isEmptyingTrash && listState.items.isNotEmpty,
                            onPressed: () => _confirmAndEmptyTrash(palette),
                            icon: const Padding(
                              padding: EdgeInsets.only(right: 4),
                              child: Icon(LucideIcons.trash2, size: 13),
                            ),
                            child: Text(
                              _isEmptyingTrash ? '正在清空...' : '清空全部垃圾箱',
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                      ],
                    ),
                  ),

                const SizedBox(height: 8),
                if (!glassScope.enabled || docked)
                  Divider(
                    height: 1,
                    thickness: 0.6,
                    color: palette.border.withValues(alpha: docked ? 0.28 : 1.0),
                  ),
              ],
            );

    final mainListColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isDockedReadingCompanion)
          _buildDockedReadingCompanionHeader(
            palette: palette,
            filter: filter,
            metrics: headerMetrics,
          )
        else if (docked)
          headerControls
        else
          FrostedGlassSurface(
            palette: palette,
            margin: glassScope.enabled
                ? const EdgeInsets.fromLTRB(8, 6, 8, 4)
                : EdgeInsets.zero,
            borderRadius: glassScope.enabled
                ? BorderRadius.circular(14)
                : BorderRadius.zero,
            blurSigma: 24,
            opacityBoost: 0.05,
            showShadow: glassScope.enabled,
            customBorderColor: glassScope.enabled ? null : Colors.transparent,
            borderWidth: glassScope.enabled ? 0.9 : 0.0,
            child: headerControls,
          ),

        // 4. 120Hz Virtualized SuperSliverList inside CustomScrollView
        Expanded(
          child: _buildListBody(
            palette: palette,
            listState: listState,
            selectedDocId: selectedDocId,
            isSlim: isSlim,
            filter: filter,
            bottomInset: mq.padding.bottom,
          ),
        ),
      ],
    );

    if (isDockedReadingCompanion) {
      final inUnifiedSheet = DockedReadingPaperScope.maybeOf(context) != null;
      return ColoredBox(
        color: inUnifiedSheet
            ? DockedReadingPaperScope.leftListSecondaryTint(palette)
            : (glassScope.enabled ? Colors.transparent : palette.sidebarBg),
        child: mainListColumn,
      );
    }

    if (docked) {
      return FrostedGlassSurface(
        palette: palette,
        margin: EdgeInsets.zero,
        borderRadius: BorderRadius.zero,
        blurSigma: 26,
        opacityBoost: 0.02,
        showShadow: false,
        customBorderColor: Colors.transparent,
        borderWidth: 0,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(
              right: BorderSide(
                width: 0.6,
                color: palette.border.withValues(alpha: 0.30),
              ),
            ),
          ),
          child: mainListColumn,
        ),
      );
    }

    if (glassScope.enabled) {
      return FrostedGlassSurface(
        palette: palette,
        margin: EdgeInsets.zero,
        borderRadius: BorderRadius.zero,
        blurSigma: 26,
        opacityBoost: 0.04,
        showShadow: false,
        customBorderColor: Colors.transparent,
        borderWidth: 0,
        child: mainListColumn,
      );
    }

    return ColoredBox(
      color: palette.background,
      child: mainListColumn,
    );
  }

  Widget _buildListBody({
    required ReaderPalette palette,
    required DocumentListState listState,
    required String? selectedDocId,
    required bool isSlim,
    required WorkspaceFilter filter,
    required double bottomInset,
  }) {
    if ((listState.isLoading || listState.isFetchingCloudFeed) &&
        listState.items.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                color: palette.accent,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              filter.location == 'feed'
                  ? '正在从云端拉取最新 RSS 订阅流...'
                  : '正在加载文库索引...',
              style: TextStyle(fontSize: 13, color: palette.textMuted),
            ),
          ],
        ),
      );
    }

    if (listState.error != null && listState.items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.info, size: 28, color: palette.danger),
              const SizedBox(height: 10),
              Text(
                '加载文档列表失败',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: palette.textPrimary,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                listState.error!,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: palette.textMuted),
              ),
              const SizedBox(height: 14),
              ShadButton.outline(
                size: ShadButtonSize.sm,
                onPressed: () =>
                    ref.read(documentListProvider.notifier).refresh(),
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }

    if (listState.items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: FrostedGlassSurface(
              palette: palette,
              borderRadius: BorderRadius.circular(16),
              padding: const EdgeInsets.all(24),
              blurSigma: 24,
              opacityBoost: 0.04,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: palette.accentSoft,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Icon(
                      filter.location == 'trash'
                          ? LucideIcons.trash2
                          : LucideIcons.inbox,
                      size: 22,
                      color: palette.accent,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    filter.search.isNotEmpty
                        ? '没有找到匹配「${filter.search}」的文档'
                        : (filter.location == 'trash'
                            ? '垃圾箱空空如也'
                            : '当前分区暂无文档'),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: palette.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    filter.search.isNotEmpty ||
                            filter.tag != null ||
                            filter.category != null
                        ? '尝试清除筛选条件或换个关键词'
                        : '同步 Readwise 文库或添加新网页后即可在此极速浏览',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12, color: palette.textSecondary),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final isReadingCompanionMode = selectedDocId != null;
    final dockedToReader = widget.isDockedSidebar && isReadingCompanionMode;
    final useSlimRows = isSlim && !isReadingCompanionMode;
    final swipeCfg = ref.watch(
      settingsProvider.select((s) => (s.listSwipeEnabled, s.listSwipeActions)),
    );

    return ArticleSwipeGroupScope(
      child: CustomScrollView(
      controller: _scrollController,
      slivers: [
        SliverPadding(
          // Horizontal inset prevents 0px screen-edge gesture collisions on OPPO ColorOS & iPhone!
          padding: useSlimRows
              ? EdgeInsets.fromLTRB(
                  8,
                  4,
                  8,
                  14.0 + bottomInset,
                )
              : EdgeInsets.only(
                  top: 6.0,
                  bottom: 18.0 + bottomInset,
                ),
          sliver: SuperSliverList.builder(
            listController: _listController,
            extentEstimation: (index, _) => useSlimRows ? 42.0 : 114.0,
            itemCount: listState.items.length,
            itemBuilder: (context, index) {
              final doc = listState.items[index];
              final isSelected = doc.id == selectedDocId;
              final nextSelected = index + 1 < listState.items.length &&
                  listState.items[index + 1].id == selectedDocId;
              final isLast = index == listState.items.length - 1;
              Future<void> handleQuickMove(String loc) async {
                if (isSelected && (loc == 'archive' || loc == 'trash')) {
                  await triageOpenDocument(
                    ref,
                    doc: doc,
                    targetLocation: loc,
                    isSplitTwoPaneStage:
                        MediaQuery.sizeOf(context).width >= 620,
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

              void handleSwipeAction(String actionId) {
                executeArticleSwipeAction(
                  context: context,
                  ref: ref,
                  doc: doc,
                  actionId: actionId,
                  onMoveLocation: handleQuickMove,
                  onUndoMoveLocation: (prevLoc) async {
                    await ref
                        .read(documentListProvider.notifier)
                        .moveDocumentsOptimistic([doc.id], prevLoc);
                    if (ref.read(activeDocumentProvider).selectedId == doc.id) {
                      ref
                          .read(activeDocumentProvider.notifier)
                          .setLocalMetaLocation(prevLoc);
                    }
                    await ref.read(documentListProvider.notifier).refresh();
                  },
                );
              }

              if (useSlimRows) {
                return SwipeableArticleRow(
                  key: ValueKey('swipe_slim_${doc.id}'),
                  rowId: doc.id,
                  enabled: swipeCfg.$1,
                  actions: resolvedSwipeActions,
                  compact: true,
                  borderRadius: 7.5,
                  trayPadding: const EdgeInsets.symmetric(vertical: 1.5),
                  onActionTap: handleSwipeAction,
                  child: _SlimDocumentRow(
                    key: ValueKey('slim_${doc.id}'),
                    doc: doc,
                    isSelected: isSelected,
                    palette: palette,
                    onTap: () => _handleSelectDocument(doc),
                    onMove: handleQuickMove,
                  ),
                );
              }

              return SwipeableArticleRow(
                key: ValueKey('swipe_full_${doc.id}'),
                rowId: doc.id,
                enabled: swipeCfg.$1,
                actions: resolvedSwipeActions,
                borderRadius: 11.0,
                trayPadding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 2,
                ),
                onActionTap: handleSwipeAction,
                child: ReadingCompanionArticleTile(
                  key: ValueKey('full_${doc.id}'),
                  doc: doc,
                  isSelected: isSelected,
                  isDockedToReader: dockedToReader,
                  showBottomDivider: !nextSelected && !isLast,
                  showTrashAction: true,
                  palette: palette,
                  onTap: () => _handleSelectDocument(doc),
                  onTagTap: (tag) {
                    ref.read(workspaceFilterProvider.notifier).update(
                          (s) => s.copyWith(tag: tag),
                        );
                  },
                  onMove: handleQuickMove,
                ),
              );
            },
          ),
        ),
        if (listState.isLoadingMore)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: palette.accent,
                  ),
                ),
              ),
            ),
          ),
        const SliverToBoxAdapter(child: SizedBox(height: 20)),
      ],
      ),
    );
  }

  Widget _buildDockedReadingCompanionHeader({
    required ReaderPalette palette,
    required WorkspaceFilter filter,
    required DockedReadingHeaderMetrics metrics,
  }) {
    final locMeta = switch (filter.location) {
      'new' => (label: '收件箱', icon: LucideIcons.inbox),
      'later' => (label: '稍后读', icon: LucideIcons.clock),
      'archive' => (label: '归档', icon: LucideIcons.archive),
      'trash' => (label: '垃圾箱', icon: LucideIcons.trash2),
      'feed' => (label: '订阅流', icon: LucideIcons.rss),
      _ => (label: '全部文库', icon: LucideIcons.layers),
    };

    return DockedReadingCompanionHeaderShell(
      barKey: const ValueKey('library_companion_header_bar'),
      palette: palette,
      metrics: metrics,
      child: Row(
        children: [
          if (_dockedSearchOpen || filter.search.isNotEmpty) ...[
            Icon(LucideIcons.search, size: 14, color: palette.accent),
            const SizedBox(width: 6),
            Expanded(
              child: TextField(
                controller: _searchController,
                focusNode: _searchFocusNode,
                autofocus: _dockedSearchOpen,
                onChanged: _onSearchChanged,
                style: TextStyle(fontSize: 12.6, color: palette.textPrimary),
                decoration: InputDecoration(
                  isDense: true,
                  border: InputBorder.none,
                  hintText: '搜索标题、作者或标签…',
                  hintStyle: TextStyle(fontSize: 12.2, color: palette.textMuted),
                ),
              ),
            ),
            InkWell(
              onTap: () {
                ReaderHaptics.lightTap();
                _clearSearch();
                setState(() => _dockedSearchOpen = false);
              },
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.all(5),
                child: Icon(LucideIcons.x, size: 14.5, color: palette.textMuted),
              ),
            ),
          ] else ...[
            Expanded(
              child: PopupMenuButton<String>(
                tooltip: '切换文库分区',
                padding: EdgeInsets.zero,
                onSelected: (loc) {
                  ReaderHaptics.selectionTick();
                  ref.read(workspaceFilterProvider.notifier).update(
                        (s) => s.copyWith(location: loc),
                      );
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'all', child: Text('全部文库')),
                  PopupMenuItem(value: 'new', child: Text('收件箱')),
                  PopupMenuItem(value: 'later', child: Text('稍后读')),
                  PopupMenuItem(value: 'archive', child: Text('归档')),
                  PopupMenuItem(value: 'trash', child: Text('垃圾箱')),
                ],
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(locMeta.icon, size: 15, color: palette.accent),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        locMeta.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.8,
                          fontWeight: FontWeight.w800,
                          color: palette.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 3),
                    Icon(
                      LucideIcons.chevronDown,
                      size: 13,
                      color: palette.textMuted,
                    ),
                  ],
                ),
              ),
            ),
            Tooltip(
              message: '搜索文库',
              child: InkWell(
                onTap: () {
                  ReaderHaptics.lightTap();
                  setState(() => _dockedSearchOpen = true);
                },
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.all(5),
                  child: Icon(
                    LucideIcons.search,
                    size: 14.5,
                    color: palette.textSecondary,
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
      ),
    );
  }

  String _formatCategoryName(String cat) {
    switch (cat) {
      case 'article':
        return '文章';
      case 'video':
        return '视频';
      case 'book':
        return '书籍与摘录';
      case 'rss':
        return 'RSS 订阅';
      case 'pdf':
        return 'PDF';
      default:
        return cat;
    }
  }
}

class _LocationFilterPill extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool isActive;
  final ReaderPalette palette;
  final VoidCallback onTap;

  const _LocationFilterPill({
    required this.label,
    required this.icon,
    required this.isActive,
    required this.palette,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
          decoration: BoxDecoration(
            color: isActive ? palette.accent : palette.surfaceElevated,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: isActive ? palette.accent : palette.border,
              width: 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 13,
                color: isActive ? palette.onAccent : palette.textSecondary,
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: isActive ? FontWeight.w600 : FontWeight.w500,
                  color: isActive ? palette.onAccent : palette.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ActiveFilterChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final ReaderPalette palette;
  final VoidCallback onClear;

  const _ActiveFilterChip({
    required this.icon,
    required this.label,
    required this.palette,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 26,
      padding: const EdgeInsets.only(left: 9, right: 5),
      decoration: BoxDecoration(
        color: palette.accentSoft,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: palette.accent.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: palette.accent),
          const SizedBox(width: 4),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 150),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: palette.textPrimary,
              ),
            ),
          ),
          const SizedBox(width: 4),
          InkWell(
            onTap: onClear,
            borderRadius: BorderRadius.circular(4),
            child: Padding(
              padding: const EdgeInsets.all(2),
              child: Icon(LucideIcons.x, size: 13, color: palette.textSecondary),
            ),
          ),
        ],
      ),
    );
  }
}

/// Compact 40px single-row mode for rapid keyboard/mouse scanning across 100k+ items.
class _SlimDocumentRow extends StatefulWidget {
  final DocumentMeta doc;
  final bool isSelected;
  final ReaderPalette palette;
  final VoidCallback onTap;
  final void Function(String targetLocation) onMove;

  const _SlimDocumentRow({
    super.key,
    required this.doc,
    required this.isSelected,
    required this.palette,
    required this.onTap,
    required this.onMove,
  });

  @override
  State<_SlimDocumentRow> createState() => _SlimDocumentRowState();
}

class _SlimDocumentRowState extends State<_SlimDocumentRow> {
  bool _isHovered = false;

  @override
  Widget build(BuildContext context) {
    final doc = widget.doc;
    final palette = widget.palette;

    final scope = MasterpieceGlassScope.of(context);
    final slimFill = widget.isSelected
        ? (scope.enabled
            ? palette.glassSelectedFill(scope.glassOpacity)
            : palette.cardSelectedBg)
        : (scope.enabled
            ? palette.glassFill(
                scope.glassOpacity,
                boost: _isHovered ? 0.08 : 0.03,
              )
            : (_isHovered ? palette.surfaceElevated : Colors.transparent));

    return Padding(
      padding: EdgeInsets.only(bottom: scope.enabled ? 4 : 2),
      child: MouseRegion(
        onEnter: (_) => setState(() => _isHovered = true),
        onExit: (_) => setState(() => _isHovered = false),
        child: Material(
          color: slimFill,
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            onTap: widget.onTap,
            borderRadius: BorderRadius.circular(8),
            child: Container(
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                border: widget.isSelected
                    ? Border.all(
                        color: palette.accent.withValues(alpha: 0.65),
                        width: 1.2,
                      )
                    : (scope.enabled
                        ? Border.all(color: palette.glassRimBorder, width: 0.8)
                        : null),
              ),
              child: Row(
                children: [
                  Icon(
                    doc.isVideo
                        ? LucideIcons.video
                        : (doc.category == 'book'
                            ? LucideIcons.bookOpen
                            : LucideIcons.fileText),
                    size: 14,
                    color: widget.isSelected
                        ? palette.accent
                        : palette.textMuted,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      doc.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: widget.isSelected
                            ? FontWeight.w600
                            : FontWeight.w500,
                        color: palette.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (doc.highlightsCount > 0) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: palette.highlightBg('yellow'),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        '${doc.highlightsCount}',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: palette.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (_isHovered)
                    _QuickMoveActions(
                      currentLocation: doc.location,
                      palette: palette,
                      compact: false,
                      onMove: widget.onMove,
                    )
                  else
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 96),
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
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _QuickMoveActions extends StatelessWidget {
  final String currentLocation;
  final ReaderPalette palette;
  final bool compact;
  final void Function(String targetLocation) onMove;

  const _QuickMoveActions({
    required this.currentLocation,
    required this.palette,
    required this.compact,
    required this.onMove,
  });

  @override
  Widget build(BuildContext context) {
    if (compact) {
      return PopupMenuButton<String>(
        tooltip: '移动文档',
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 132),
        color: palette.surface,
        onSelected: onMove,
        itemBuilder: (ctx) => [
          if (currentLocation != 'new')
            PopupMenuItem(
              value: 'new',
              height: 34,
              child: Row(
                children: [
                  Icon(LucideIcons.inbox, size: 14, color: palette.textSecondary),
                  const SizedBox(width: 8),
                  Text('移至收件箱',
                      style: TextStyle(fontSize: 12.5, color: palette.textPrimary)),
                ],
              ),
            ),
          if (currentLocation != 'later')
            PopupMenuItem(
              value: 'later',
              height: 34,
              child: Row(
                children: [
                  Icon(LucideIcons.clock, size: 14, color: palette.textSecondary),
                  const SizedBox(width: 8),
                  Text('移至稍后读',
                      style: TextStyle(fontSize: 12.5, color: palette.textPrimary)),
                ],
              ),
            ),
          if (currentLocation != 'archive')
            PopupMenuItem(
              value: 'archive',
              height: 34,
              child: Row(
                children: [
                  Icon(LucideIcons.archive, size: 14, color: palette.textSecondary),
                  const SizedBox(width: 8),
                  Text('归档文档',
                      style: TextStyle(fontSize: 12.5, color: palette.textPrimary)),
                ],
              ),
            ),
          if (currentLocation != 'trash')
            PopupMenuItem(
              value: 'trash',
              height: 34,
              child: Row(
                children: [
                  Icon(LucideIcons.trash2, size: 14, color: palette.danger),
                  const SizedBox(width: 8),
                  Text('移入垃圾箱',
                      style: TextStyle(fontSize: 12.5, color: palette.danger)),
                ],
              ),
            ),
        ],
        child: Padding(
          padding: const EdgeInsets.all(5),
          child: Icon(
            LucideIcons.ellipsis,
            size: 14,
            color: palette.textMuted,
          ),
        ),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (currentLocation != 'later')
          _MiniActionIconButton(
            icon: LucideIcons.clock,
            tooltip: '稍后读',
            color: palette.textSecondary,
            onTap: () => onMove('later'),
          ),
        if (currentLocation != 'archive')
          _MiniActionIconButton(
            icon: LucideIcons.archive,
            tooltip: '归档',
            color: palette.textSecondary,
            onTap: () => onMove('archive'),
          ),
        if (currentLocation != 'trash')
          _MiniActionIconButton(
            icon: LucideIcons.trash2,
            tooltip: '移入垃圾箱',
            color: palette.danger,
            onTap: () => onMove('trash'),
          )
        else
          _MiniActionIconButton(
            icon: LucideIcons.inbox,
            tooltip: '恢复至收件箱',
            color: palette.success,
            onTap: () => onMove('new'),
          ),
      ],
    );
  }
}

class _MiniActionIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final Color color;
  final VoidCallback onTap;

  const _MiniActionIconButton({
    required this.icon,
    required this.tooltip,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(5),
        child: Padding(
          padding: const EdgeInsets.all(5),
          child: Icon(icon, size: 14, color: color),
        ),
      ),
    );
  }
}
