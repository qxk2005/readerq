import 'dart:async';
import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:readerq_ffi/readerq_ffi.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../models/reader_models.dart';
import '../../services/ios_duo_shell_service.dart';
import '../../services/reader_haptics.dart';
import '../../state/app_providers.dart';
import '../../theme/reader_theme.dart';
import '../common/masterpiece_glass.dart';
import '../common/pane_split_handle.dart';
import '../common/swipeable_article_row.dart';
import '../reader/reading_companion_list.dart';
import '../reader/unified_reading_paper.dart';

Map<String, String> _rssImageHeaders(String url, String? sourceUrl) {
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

IconData _groupIcon(String groupKey) {
  return switch (groupKey) {
    'video' => LucideIcons.clapperboard,
    'newsletter' => LucideIcons.mail,
    'social' => LucideIcons.messageSquare,
    _ => LucideIcons.newspaper,
  };
}

String _formatShortDate(String? raw) {
  if (raw == null || raw.trim().isEmpty) return '';
  final dt = DateTime.tryParse(raw.trim())?.toLocal();
  if (dt == null) {
    return raw.length >= 10 ? raw.substring(0, 10) : raw;
  }
  final now = DateTime.now();
  final diff = now.difference(dt);
  if (diff.inMinutes >= 0 && diff.inMinutes < 60) {
    return '${diff.inMinutes.clamp(1, 59)} 分钟前';
  }
  if (diff.inHours >= 0 && diff.inHours < 24 && dt.day == now.day) {
    return '${diff.inHours.clamp(1, 23)} 小时前';
  }
  if (dt.year == now.year) {
    return '${dt.month}月${dt.day}日';
  }
  return '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
}

/// First-Class Adaptive RSS Subscription Directory Tree & Stream Workspace:
/// - Unfolded `iPhone duo` / Foldable / Tablet / Desktop (`>= 600pt`):
///   Left Pane = Complete 2-Level Collapsible RSS Directory Tree (`媒体专栏 / 视频频道 / 邮件通讯 / 社交动态 -> 各订阅源图标+篇数`);
///   Right Pane = Linked Live RSS Article Stream with unread filter, search, and 1-tap Inbox/Later/Archive triage.
/// - Folded Outer Screen / Compact Phone (`< 600pt`):
///   1-tap toggle between `📂 目录树总览` and `⚡ 最新订阅流` (selecting any source in the tree jumps straight to its stream).
class RssFeedsWorkspaceView extends ConsumerStatefulWidget {
  final ValueChanged<DocumentMeta> onOpenDocument;
  final bool forceCompactListOnly;
  final bool isDockedSidebar;

  const RssFeedsWorkspaceView({
    super.key,
    required this.onOpenDocument,
    this.forceCompactListOnly = false,
    this.isDockedSidebar = false,
  });

  @override
  ConsumerState<RssFeedsWorkspaceView> createState() =>
      _RssFeedsWorkspaceViewState();
}

class _RssFeedsWorkspaceViewState extends ConsumerState<RssFeedsWorkspaceView> {
  String _treeFilterQuery = '';
  bool _streamSearchExpanded = false;
  final TextEditingController _treeFilterCtrl = TextEditingController();
  final TextEditingController _streamSearchCtrl = TextEditingController();
  final ScrollController _streamScrollCtrl = ScrollController();
  final Set<String> _collapsedGroups = <String>{};
  bool _onlyWorkMatched = false;
  List<DocumentMeta> _workMatchedFeedDocs = const [];

  Future<void> _toggleWorkMatchedRss() async {
    final next = !_onlyWorkMatched;
    setState(() => _onlyWorkMatched = next);
    if (next && ReaderQCoreBridge.instance.isInitialized) {
      try {
        final raw = await ReaderQCoreBridge.instance.call(
          'recommend_work_articles',
          {'location': 'feed', 'limit': 50},
        ) as List<dynamic>;
        if (!mounted) return;
        setState(() {
          _workMatchedFeedDocs = raw
              .map((e) => WorkRecommendationModel.fromJson(
                      e as Map<String, dynamic>)
                  .document)
              .toList();
        });
      } catch (_) {}
    }
  }

  @override
  void dispose() {
    _treeFilterCtrl.dispose();
    _streamSearchCtrl.dispose();
    _streamScrollCtrl.dispose();
    super.dispose();
  }

  DisplayFeature? _findVerticalHinge(MediaQueryData mq, Size localSize) {
    for (final f in mq.displayFeatures) {
      if ((f.type == DisplayFeatureType.hinge ||
              f.type == DisplayFeatureType.fold) &&
          f.bounds.height > f.bounds.width &&
          f.bounds.center.dx > 120 &&
          f.bounds.center.dx < mq.size.width - 120) {
        return f;
      }
    }
    return null;
  }

  void _handleSelectTreeNode({
    required String filterKey,
    required String label,
    String? domain,
    required bool isCompact,
  }) {
    ReaderHaptics.lightTap();
    ref.read(rssWorkspaceProvider.notifier).selectNode(
          filterKey: filterKey,
          label: label,
          domain: domain,
        );
    if (_streamScrollCtrl.hasClients) {
      _streamScrollCtrl.jumpTo(0);
    }
    if (isCompact) {
      ref.read(rssCompactPaneModeProvider.notifier).state = 'stream';
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
    final settings = ref.watch(settingsProvider);
    final rssState = ref.watch(rssWorkspaceProvider);
    final duoState = ref.watch(duoShellStateProvider);
    final selectedDocId =
        ref.watch(activeDocumentProvider.select((s) => s.selectedId));
    final glassScope = MasterpieceGlassScope.of(context);
    final mq = MediaQuery.of(context);

    return ColoredBox(
      color: glassScope.enabled ? Colors.transparent : palette.background,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final totalW = constraints.maxWidth;
          final isSplitDualPane =
              !widget.forceCompactListOnly && totalW >= 560.0;

          if (!isSplitDualPane) {
            return _buildCompactSinglePane(
              palette: palette,
              rssState: rssState,
              selectedDocId: selectedDocId,
              glassScope: glassScope,
            );
          }

          final isTreeCollapsed = ref.watch(rssDirectoryCollapsedProvider);
          final liveRssRatio = ref.watch(liveRssSplitRatioProvider);
          final halfFoldedRssDelta = ref.watch(halfFoldedRssDeltaProvider);
          final hinge = _findVerticalHinge(mq, constraints.biggest);
          final isHalfFolded = duoState.isHalfFolded ||
              (hinge?.state == DisplayFeatureState.postureHalfOpened);
          final prevHalfFolded = ref.read(lastObservedRssHalfFoldedProvider);
          if (prevHalfFolded != isHalfFolded) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              ref.read(lastObservedRssHalfFoldedProvider.notifier).state =
                  isHalfFolded;
              if (prevHalfFolded != null) {
                ref.read(halfFoldedRssDeltaProvider.notifier).state = 0.0;
              }
            });
          }

          final streamPane = _buildArticleStreamPane(
            palette: palette,
            rssState: rssState,
            selectedDocId: selectedDocId,
            glassScope: glassScope,
            isCompact: false,
            showExpandTreeButton: isTreeCollapsed,
          );

          if (isTreeCollapsed) {
            return streamPane;
          }

          // Zero gutter gap (`0.0`) so the 2nd-level RSS Directory Tree docks seamlessly
          // from top (`y=0`) to bottom (`y=screenHeight`) right next to the 1st-level rail!
          const gutterWidth = 0.0;
          final contentAvailW = totalW.clamp(400.0, totalW);
          final minTreeW = (contentAvailW * 0.17).clamp(164.0, 208.0);
          final maxTreeW =
              (contentAvailW * 0.52).clamp(minTreeW + 24.0, 500.0);
          final activeFlatRatio =
              (liveRssRatio ?? settings.unfoldedRssSplitRatio)
                  .clamp(0.17, 0.52);

          final isMirroredLeading =
              (duoState.isUnfolded || hinge != null) && duoState.isLeading;
          final fullPhysicalW = duoState.sceneWidth > 620.0
              ? duoState.sceneWidth
              : mq.size.width;
          final baseHalfFoldExtent = hinge != null
              ? (hinge.bounds.center.dx - mq.padding.left)
              : (fullPhysicalW * 0.5);

          final treeExtent = isHalfFolded
              ? (baseHalfFoldExtent + halfFoldedRssDelta).clamp(
                  minTreeW,
                  (contentAvailW * 0.62).clamp(minTreeW, 540.0),
                )
              : (contentAvailW * activeFlatRatio).clamp(minTreeW, maxTreeW);

          final treePane = _buildDirectoryTreePane(
            palette: palette,
            rssState: rssState,
            glassScope: glassScope,
            isCompact: false,
          );

          return GallerySplitStage(
            palette: palette,
            fixedOnRight: isMirroredLeading,
            fixedExtent: treeExtent,
            minExtent: minTreeW,
            collapseTriggerExtent: minTreeW + 4.0,
            onCollapseRequested: () {
              ref.read(rssDirectoryCollapsedProvider.notifier).state = true;
            },
            gutterWidth: gutterWidth,
            topHitClearance: 54.0,
            bottomHitClearance: 20.0,
            isHalfFolded: isHalfFolded,
            handleKey: const ValueKey('rss_directory_split_handle'),
            onDragDelta: (dx) {
              final signedDx = isMirroredLeading ? -dx : dx;
              if (isHalfFolded) {
                final curDelta = ref.read(halfFoldedRssDeltaProvider);
                final cur = (baseHalfFoldExtent + curDelta).clamp(
                  minTreeW,
                  (contentAvailW * 0.62).clamp(minTreeW, 540.0),
                );
                final next = (cur + signedDx).clamp(minTreeW, maxTreeW);
                ref.read(halfFoldedRssDeltaProvider.notifier).state =
                    next - baseHalfFoldExtent;
              } else {
                final curRatio = (ref.read(liveRssSplitRatioProvider) ??
                        ref.read(settingsProvider).unfoldedRssSplitRatio)
                    .clamp(0.17, 0.52);
                final cur =
                    (contentAvailW * curRatio).clamp(minTreeW, maxTreeW);
                final next = (cur + signedDx).clamp(minTreeW, maxTreeW);
                final nextRatio = (next / contentAvailW).clamp(0.17, 0.52);
                ref.read(liveRssSplitRatioProvider.notifier).state = nextRatio;
              }
            },
            onDragEnd: () {
              final latestLive = ref.read(liveRssSplitRatioProvider);
              if (!isHalfFolded && latestLive != null) {
                unawaited(
                  ref
                      .read(settingsProvider.notifier)
                      .setUnfoldedRssSplitRatio(latestLive),
                );
                ref.read(liveRssSplitRatioProvider.notifier).state = null;
              }
            },
            onDoubleTapReset: () {
              if (isHalfFolded) {
                ref.read(halfFoldedRssDeltaProvider.notifier).state = 0.0;
              } else {
                ref.read(liveRssSplitRatioProvider.notifier).state = null;
                unawaited(
                  ref
                      .read(settingsProvider.notifier)
                      .setUnfoldedRssSplitRatio(0.34),
                );
              }
            },
            firstChild: isMirroredLeading ? streamPane : treePane,
            secondChild: isMirroredLeading ? treePane : streamPane,
          );
        },
      ),
    );
  }

  Widget _buildCompactSinglePane({
    required ReaderPalette palette,
    required RssWorkspaceState rssState,
    required String? selectedDocId,
    required MasterpieceGlassScope glassScope,
  }) {
    final mq = MediaQuery.of(context);
    final compactMode = ref.watch(rssCompactPaneModeProvider);
    final effectiveMode =
        (widget.forceCompactListOnly && !widget.isDockedSidebar)
            ? 'stream'
            : compactMode;
    final topPad = widget.isDockedSidebar
        ? (mq.padding.top > 0 ? mq.padding.top + 8.0 : 12.0)
        : 8.0;

    final bodyCol = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Top Compact Switcher Bar (`目录树总览 ⇄ 最新订阅流` + Unread + Refresh)
        Padding(
          padding: EdgeInsets.fromLTRB(12, topPad, 12, 6),
          child: FrostedGlassSurface(
            palette: palette,
            borderRadius: BorderRadius.circular(16),
            blurSigma: 24,
            opacityBoost: widget.isDockedSidebar ? 0.03 : 0.07,
            showShadow: false,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(2.5),
                  decoration: BoxDecoration(
                    color: glassScope.enabled
                        ? palette.glassFill(glassScope.glassOpacity, boost: 0.04)
                        : palette.surface,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: glassScope.enabled
                          ? palette.glassRimBorder
                          : palette.border,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _SegmentPillButton(
                        icon: LucideIcons.folderTree,
                        label: rssState.tree.totalSources > 0
                            ? '目录树 ${rssState.tree.totalSources}'
                            : '目录树',
                        selected: effectiveMode == 'tree',
                        palette: palette,
                        onTap: () {
                          ReaderHaptics.lightTap();
                          ref.read(rssCompactPaneModeProvider.notifier).state =
                              'tree';
                        },
                      ),
                      const SizedBox(width: 2),
                      _SegmentPillButton(
                        icon: LucideIcons.rss,
                        label: '订阅流',
                        selected: effectiveMode == 'stream',
                        palette: palette,
                        onTap: () {
                          ReaderHaptics.lightTap();
                          ref.read(rssCompactPaneModeProvider.notifier).state =
                              'stream';
                        },
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _QuickMiniChip(
                            label: '课题',
                            active: _onlyWorkMatched,
                            palette: palette,
                            onTap: _toggleWorkMatchedRss,
                          ),
                          const SizedBox(width: 4),
                          _QuickMiniChip(
                            label: '仅未读',
                            active: rssState.unreadOnly,
                            palette: palette,
                            onTap: () => ref
                                .read(rssWorkspaceProvider.notifier)
                                .setUnreadOnly(!rssState.unreadOnly),
                          ),
                          const SizedBox(width: 4),
                          _RefreshIconPill(
                            isBusy: rssState.isScanningCloud,
                            palette: palette,
                            onTap: () => ref
                                .read(rssWorkspaceProvider.notifier)
                                .refreshLatest(),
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

        if (rssState.isScanningCloud && rssState.scanStatusText != null)
          _buildScanProgressBanner(palette, rssState.scanStatusText!),

        Expanded(
          child: effectiveMode == 'tree'
              ? _buildDirectoryTreePane(
                  palette: palette,
                  rssState: rssState,
                  glassScope: glassScope,
                  isCompact: true,
                )
              : _buildArticleStreamPane(
                  palette: palette,
                  rssState: rssState,
                  selectedDocId: selectedDocId,
                  glassScope: glassScope,
                  isCompact: true,
                ),
        ),
      ],
    );

    if (!widget.isDockedSidebar) {
      return bodyCol;
    }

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
        child: bodyCol,
      ),
    );
  }

  Widget _buildScanProgressBanner(ReaderPalette palette, String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      child: FrostedGlassSurface(
        palette: palette,
        borderRadius: BorderRadius.circular(12),
        blurSigma: 20,
        opacityBoost: 0.06,
        showShadow: false,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        child: Row(
          children: [
            SizedBox(
              width: 13,
              height: 13,
              child: CircularProgressIndicator(
                strokeWidth: 1.8,
                color: palette.accent,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: palette.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDirectoryTreePane({
    required ReaderPalette palette,
    required RssWorkspaceState rssState,
    required MasterpieceGlassScope glassScope,
    required bool isCompact,
  }) {
    final query = _treeFilterQuery.trim().toLowerCase();
    final filteredGroups = <RssFeedGroupNode>[];
    for (final g in rssState.tree.groups) {
      if (query.isEmpty) {
        filteredGroups.add(g);
      } else {
        final matchedFeeds = g.feeds.where((f) {
          return f.title.toLowerCase().contains(query) ||
              f.domain.toLowerCase().contains(query);
        }).toList();
        if (matchedFeeds.isNotEmpty || g.label.toLowerCase().contains(query)) {
          filteredGroups.add(
            RssFeedGroupNode(
              groupKey: g.groupKey,
              label: g.label,
              totalCount: matchedFeeds.fold<int>(0, (s, n) => s + n.totalCount),
              unreadCount:
                  matchedFeeds.fold<int>(0, (s, n) => s + n.unreadCount),
              sourceCount: matchedFeeds.length,
              feeds: matchedFeeds.isEmpty ? g.feeds : matchedFeeds,
            ),
          );
        }
      }
    }

    final mq = MediaQuery.of(context);
    final isDocked = !isCompact || widget.isDockedSidebar;
    final topHeaderInset = isDocked
        ? (mq.padding.top > 0 ? mq.padding.top + 8.0 : 14.0)
        : 14.0;
    final bottomScrollInset =
        mq.padding.bottom > 0 ? mq.padding.bottom + 24.0 : 20.0;

    final treeColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Tree Header (shown on split dual-pane; compact already has top switcher)
        if (!isCompact) ...[
          Padding(
            padding: EdgeInsets.fromLTRB(14, topHeaderInset, 12, 8),
            child: Row(
              children: [
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: palette.accentSoft,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Icon(
                    LucideIcons.folderTree,
                    size: 15,
                    color: palette.accent,
                  ),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'RSS 订阅目录树',
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w800,
                          color: palette.textPrimary,
                        ),
                      ),
                      Text(
                        '${rssState.tree.totalSources} 个订阅源 · ${rssState.tree.totalUnread} 篇未读',
                        style: TextStyle(
                          fontSize: 11.2,
                          color: palette.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                _RefreshIconPill(
                  isBusy: rssState.isScanningCloud,
                  palette: palette,
                  onTap: () => ref
                      .read(rssWorkspaceProvider.notifier)
                      .refreshLatest(),
                ),
                const SizedBox(width: 6),
                Tooltip(
                  message: '收起订阅目录树',
                  child: GestureDetector(
                    key: const ValueKey('collapse_rss_tree_btn'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      ReaderHaptics.lightTap();
                      ref.read(rssDirectoryCollapsedProvider.notifier).state =
                          true;
                    },
                    child: Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: palette.surfaceElevated,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: palette.border.withValues(alpha: 0.7),
                        ),
                      ),
                      child: Icon(
                        LucideIcons.panelLeftClose,
                        size: 14,
                        color: palette.textSecondary,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (rssState.isScanningCloud && rssState.scanStatusText != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
              child: Row(
                children: [
                  SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.8,
                      color: palette.accent,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      rssState.scanStatusText!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: palette.accent,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],

            // Quick Subscription Source Filter Input
            Padding(
              padding: EdgeInsets.fromLTRB(12, isCompact ? 10 : 2, 12, 8),
              child: Container(
                height: 35,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: glassScope.enabled
                      ? palette.glassFill(glassScope.glassOpacity, boost: 0.03)
                      : palette.surface,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: glassScope.enabled
                        ? palette.glassRimBorder
                        : palette.border,
                  ),
                ),
                child: Row(
                  children: [
                    Icon(LucideIcons.search, size: 14, color: palette.textMuted),
                    const SizedBox(width: 7),
                    Expanded(
                      child: TextField(
                        controller: _treeFilterCtrl,
                        onChanged: (v) => setState(() => _treeFilterQuery = v),
                        style: TextStyle(
                          fontSize: 12.5,
                          color: palette.textPrimary,
                        ),
                        decoration: InputDecoration(
                          isDense: true,
                          border: InputBorder.none,
                          hintText: '筛选订阅源站点或频道...',
                          hintStyle: TextStyle(
                            fontSize: 12.2,
                            color: palette.textMuted,
                          ),
                        ),
                      ),
                    ),
                    if (_treeFilterQuery.isNotEmpty)
                      GestureDetector(
                        onTap: () {
                          _treeFilterCtrl.clear();
                          setState(() => _treeFilterQuery = '');
                        },
                        child: Icon(
                          LucideIcons.x,
                          size: 14,
                          color: palette.textMuted,
                        ),
                      ),
                  ],
                ),
              ),
            ),

            // Tree Scroll Body
            Expanded(
              child: ListView(
                padding: EdgeInsets.fromLTRB(8, 2, 8, bottomScrollInset),
                children: [
                  // Root All-Subscriptions Node
                  _TreeRootItemRow(
                    icon: LucideIcons.rss,
                    title: '全部最新订阅',
                    subtitle: '${rssState.tree.totalSources} 个活跃订阅源',
                    unreadCount: rssState.tree.totalUnread,
                    totalCount: rssState.tree.totalArticles,
                    selected: rssState.selectedFilterKey == 'all',
                    palette: palette,
                    glassScope: glassScope,
                    onTap: () => _handleSelectTreeNode(
                      filterKey: 'all',
                      label: '全部最新订阅',
                      isCompact: isCompact,
                    ),
                  ),
                  const SizedBox(height: 6),

                  if (filteredGroups.isEmpty && !rssState.isLoading)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 28,
                      ),
                      child: Column(
                        children: [
                          Icon(
                            LucideIcons.rss,
                            size: 28,
                            color: palette.textMuted,
                          ),
                          const SizedBox(height: 10),
                          Text(
                            _treeFilterQuery.isNotEmpty
                                ? '未找到匹配的订阅源'
                                : '本地暂未索引到 RSS 订阅源',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: palette.textSecondary,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '轻点下方按钮即可从 Readwise 云端轻量拉取全部订阅目录（不下载离线正文）。',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: palette.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),

                  // 2-Level Collapsible Category Folders -> Feed Sources
                  for (final group in filteredGroups)
                    _buildCategoryFolderSection(
                      group: group,
                      rssState: rssState,
                      palette: palette,
                      glassScope: glassScope,
                      isCompact: isCompact,
                      forceExpanded: query.isNotEmpty,
                    ),

                  const SizedBox(height: 10),
                  // Cloud Lightweight Directory Backfill Button
                  if (rssState.tree.hasMoreCloudHistory)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: OutlinedButton.icon(
                        onPressed: rssState.isScanningCloud
                            ? null
                            : () => ref
                                .read(rssWorkspaceProvider.notifier)
                                .scanMoreCloudHistory(),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: palette.accent,
                          side: BorderSide(
                            color: palette.accent.withValues(alpha: 0.40),
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        icon: Icon(
                          rssState.isScanningCloud
                              ? LucideIcons.loader
                              : LucideIcons.cloudDownload,
                          size: 14,
                        ),
                        label: Text(
                          rssState.isScanningCloud
                              ? '正在扫描云端历史订阅源...'
                              : '扫描补全更多云端订阅源（免占空间）',
                          style: const TextStyle(
                            fontSize: 11.8,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
    );

    if (isDocked) {
      if (widget.isDockedSidebar && isCompact) {
        return treeColumn;
      }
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
          child: treeColumn,
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 0),
      child: FrostedGlassSurface(
        palette: palette,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        blurSigma: 26,
        opacityBoost: 0.06,
        showShadow: false,
        child: treeColumn,
      ),
    );
  }

  Widget _buildCategoryFolderSection({
    required RssFeedGroupNode group,
    required RssWorkspaceState rssState,
    required ReaderPalette palette,
    required MasterpieceGlassScope glassScope,
    required bool isCompact,
    required bool forceExpanded,
  }) {
    final groupFilterKey = 'group::${group.groupKey}';
    final isGroupSelected = rssState.selectedFilterKey == groupFilterKey;
    final isExpanded =
        forceExpanded || !_collapsedGroups.contains(group.groupKey);

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Folder Header Row
          Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(11),
              onTap: () => _handleSelectTreeNode(
                filterKey: groupFilterKey,
                label: group.label,
                isCompact: isCompact,
              ),
              child: Container(
                padding: const EdgeInsets.fromLTRB(6, 7, 8, 7),
                decoration: BoxDecoration(
                  color: isGroupSelected
                      ? (glassScope.enabled
                          ? palette.glassSelectedFill(glassScope.glassOpacity)
                          : palette.accentSoft)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Row(
                  children: [
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        setState(() {
                          if (_collapsedGroups.contains(group.groupKey)) {
                            _collapsedGroups.remove(group.groupKey);
                          } else {
                            _collapsedGroups.add(group.groupKey);
                          }
                        });
                      },
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(
                          isExpanded
                              ? LucideIcons.chevronDown
                              : LucideIcons.chevronRight,
                          size: 14,
                          color: palette.textMuted,
                        ),
                      ),
                    ),
                    const SizedBox(width: 2),
                    Icon(
                      _groupIcon(group.groupKey),
                      size: 14.5,
                      color: isGroupSelected
                          ? palette.accent
                          : palette.textSecondary,
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        '${group.label} (${group.sourceCount})',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: isGroupSelected
                              ? palette.accent
                              : palette.textPrimary,
                        ),
                      ),
                    ),
                    _CountPillBadge(
                      unread: group.unreadCount,
                      total: group.totalCount,
                      selected: isGroupSelected,
                      palette: palette,
                    ),
                  ],
                ),
              ),
            ),
          ),

          // Child Subscription Source Rows
          if (isExpanded)
            Padding(
              padding: const EdgeInsets.only(left: 14, top: 2),
              child: Column(
                children: [
                  for (final feed in group.feeds)
                    _FeedSourceLeafRow(
                      node: feed,
                      selected: rssState.selectedFilterKey == feed.feedKey,
                      palette: palette,
                      glassScope: glassScope,
                      onTap: () => _handleSelectTreeNode(
                        filterKey: feed.feedKey,
                        label: feed.title,
                        domain: feed.domain,
                        isCompact: isCompact,
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildArticleStreamPane({
    required ReaderPalette palette,
    required RssWorkspaceState rssState,
    required String? selectedDocId,
    required MasterpieceGlassScope glassScope,
    required bool isCompact,
    bool showExpandTreeButton = false,
  }) {
    final mq = MediaQuery.of(context);
    final duoState = ref.watch(duoShellStateProvider);
    final isFilteredSource = rssState.selectedFilterKey != 'all';
    final isDockedRssCompanion =
        widget.forceCompactListOnly && widget.isDockedSidebar && selectedDocId != null;
    final inUnifiedSheet = DockedReadingPaperScope.maybeOf(context) != null;
    final headerMetrics = DockedReadingPaperScope.maybeOf(context)?.metrics ??
        DockedReadingHeaderMetrics.compute(mq: mq, duoState: duoState);
    final streamTopInset =
        mq.padding.top > 0 ? mq.padding.top + 6.0 : 10.0;
    final streamBottomInset =
        mq.padding.bottom > 0 ? mq.padding.bottom + 28.0 : 28.0;

    return ColoredBox(
      color: (isDockedRssCompanion && inUnifiedSheet)
          ? DockedReadingPaperScope.leftListSecondaryTint(palette)
          : Colors.transparent,
      child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Stream Header: strictly height-aligned with right reading toolbar when docked in reading mode!
        if (isDockedRssCompanion)
          DockedReadingCompanionHeaderShell(
            barKey: const ValueKey('rss_companion_header_bar'),
            palette: palette,
            metrics: headerMetrics,
            child: Row(
              children: [
                if (_streamSearchExpanded || rssState.searchQuery.isNotEmpty) ...[
                  Icon(LucideIcons.search, size: 14, color: palette.accent),
                  const SizedBox(width: 6),
                  Expanded(
                    child: TextField(
                      controller: _streamSearchCtrl,
                      autofocus: _streamSearchExpanded,
                      onChanged: (v) => ref
                          .read(rssWorkspaceProvider.notifier)
                          .setSearchQuery(v),
                      style:
                          TextStyle(fontSize: 12.6, color: palette.textPrimary),
                      decoration: InputDecoration(
                        isDense: true,
                        border: InputBorder.none,
                        hintText: '搜索订阅文章…',
                        hintStyle:
                            TextStyle(fontSize: 12.2, color: palette.textMuted),
                      ),
                    ),
                  ),
                  InkWell(
                    onTap: () {
                      ReaderHaptics.lightTap();
                      _streamSearchCtrl.clear();
                      ref.read(rssWorkspaceProvider.notifier).setSearchQuery('');
                      setState(() => _streamSearchExpanded = false);
                    },
                    borderRadius: BorderRadius.circular(8),
                    child: Padding(
                      padding: const EdgeInsets.all(5),
                      child: Icon(LucideIcons.x,
                          size: 14.5, color: palette.textMuted),
                    ),
                  ),
                ] else ...[
                  Icon(LucideIcons.rss, size: 15, color: palette.accent),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      rssState.selectedLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.8,
                        fontWeight: FontWeight.w800,
                        color: palette.textPrimary,
                      ),
                    ),
                  ),
                  Tooltip(
                    message: '搜索订阅文章',
                    child: InkWell(
                      onTap: () {
                        ReaderHaptics.lightTap();
                        setState(() => _streamSearchExpanded = true);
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
                  const SizedBox(width: 4),
                  Tooltip(
                    message: '返回订阅源目录',
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        ReaderHaptics.lightTap();
                        ref.read(rightInspectorTabProvider.notifier).state =
                            null;
                        ref
                            .read(activeDocumentProvider.notifier)
                            .selectDocument(null);
                      },
                      child: Container(
                        height: 27,
                        padding: const EdgeInsets.symmetric(horizontal: 8.5),
                        decoration: BoxDecoration(
                          color: glassScope.enabled
                              ? palette.surfaceElevated.withValues(
                                  alpha: palette.isDark ? 0.58 : 0.78,
                                )
                              : palette.surfaceElevated,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: palette.border),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              LucideIcons.folderTree,
                              size: 12,
                              color: palette.textSecondary,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              '目录',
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
                ],
              ],
            ),
          )
        else if (!isCompact)
          Padding(
            padding: EdgeInsets.fromLTRB(12, streamTopInset, 14, 8),
            child: FrostedGlassSurface(
              palette: palette,
              borderRadius: BorderRadius.circular(16),
              blurSigma: 24,
              opacityBoost: 0.06,
              showShadow: false,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      if (showExpandTreeButton) ...[
                        GestureDetector(
                          key: const ValueKey('expand_rss_tree_btn'),
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            ReaderHaptics.lightTap();
                            ref
                                .read(rssDirectoryCollapsedProvider.notifier)
                                .state = false;
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: palette.accentSoft,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: palette.accent.withValues(alpha: 0.28),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  LucideIcons.panelLeftOpen,
                                  size: 13.5,
                                  color: palette.accent,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  '目录树',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: palette.accent,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 9),
                      ],
                      if (rssState.selectedDomain != null &&
                          rssState.selectedDomain!.isNotEmpty) ...[
                        _FeedFaviconAvatar(
                          title: rssState.selectedLabel,
                          domain: rssState.selectedDomain!,
                          palette: palette,
                          size: 24,
                        ),
                        const SizedBox(width: 9),
                      ] else ...[
                        Icon(
                          LucideIcons.rss,
                          size: 17,
                          color: palette.accent,
                        ),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: Text(
                          rssState.selectedLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w800,
                            color: palette.textPrimary,
                          ),
                        ),
                      ),
                      if (isFilteredSource) ...[
                        _QuickMiniChip(
                          label: '× 全部订阅',
                          active: false,
                          palette: palette,
                          onTap: () => _handleSelectTreeNode(
                            filterKey: 'all',
                            label: '全部最新订阅',
                            isCompact: false,
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      _QuickMiniChip(
                        label: '课题相关',
                        active: _onlyWorkMatched,
                        palette: palette,
                        onTap: _toggleWorkMatchedRss,
                      ),
                      const SizedBox(width: 6),
                      _QuickMiniChip(
                        label: '仅未读',
                        active: rssState.unreadOnly,
                        palette: palette,
                        onTap: () => ref
                            .read(rssWorkspaceProvider.notifier)
                            .setUnreadOnly(!rssState.unreadOnly),
                      ),
                      const SizedBox(width: 6),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: '搜索订阅文章',
                        onPressed: () {
                          setState(() {
                            _streamSearchExpanded = !_streamSearchExpanded;
                            if (!_streamSearchExpanded &&
                                rssState.searchQuery.isNotEmpty) {
                              _streamSearchCtrl.clear();
                              ref
                                  .read(rssWorkspaceProvider.notifier)
                                  .setSearchQuery('');
                            }
                          });
                        },
                        icon: Icon(
                          LucideIcons.search,
                          size: 16,
                          color: _streamSearchExpanded ||
                                  rssState.searchQuery.isNotEmpty
                              ? palette.accent
                              : palette.textSecondary,
                        ),
                      ),
                    ],
                  ),
                  if (_streamSearchExpanded || rssState.searchQuery.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Container(
                        height: 34,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                          color: palette.surface,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: palette.border),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              LucideIcons.search,
                              size: 13.5,
                              color: palette.textMuted,
                            ),
                            const SizedBox(width: 7),
                            Expanded(
                              child: TextField(
                                controller: _streamSearchCtrl,
                                onChanged: (v) => ref
                                    .read(rssWorkspaceProvider.notifier)
                                    .setSearchQuery(v),
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: palette.textPrimary,
                                ),
                                decoration: InputDecoration(
                                  isDense: true,
                                  border: InputBorder.none,
                                  hintText: '在当前订阅源中搜索文章标题或关键词...',
                                  hintStyle: TextStyle(
                                    fontSize: 12,
                                    color: palette.textMuted,
                                  ),
                                ),
                              ),
                            ),
                            if (rssState.searchQuery.isNotEmpty)
                              GestureDetector(
                                onTap: () {
                                  _streamSearchCtrl.clear();
                                  ref
                                      .read(rssWorkspaceProvider.notifier)
                                      .setSearchQuery('');
                                },
                                child: Icon(
                                  LucideIcons.x,
                                  size: 14,
                                  color: palette.textMuted,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          )
        else if (isFilteredSource && !widget.forceCompactListOnly)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
            child: FrostedGlassSurface(
              palette: palette,
              borderRadius: BorderRadius.circular(12),
              blurSigma: 20,
              opacityBoost: 0.06,
              showShadow: false,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(
                children: [
                  GestureDetector(
                    onTap: () {
                      ReaderHaptics.lightTap();
                      ref.read(rssCompactPaneModeProvider.notifier).state =
                          'tree';
                    },
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          LucideIcons.folderTree,
                          size: 13.5,
                          color: palette.accent,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          rssState.selectedLabel,
                          style: TextStyle(
                            fontSize: 12.2,
                            fontWeight: FontWeight.w700,
                            color: palette.accent,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  GestureDetector(
                    onTap: () => _handleSelectTreeNode(
                      filterKey: 'all',
                      label: '全部最新订阅',
                      isCompact: false,
                    ),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: palette.accentSoft,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '查看全部 ×',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: palette.accent,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),

        // Stream List Body
        Expanded(
          child: rssState.isLoading && rssState.items.isEmpty
              ? Center(
                  child: CircularProgressIndicator(
                    strokeWidth: 2.2,
                    color: palette.accent,
                  ),
                )
              : rssState.items.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: FrostedGlassSurface(
                          palette: palette,
                          borderRadius: BorderRadius.circular(20),
                          blurSigma: 24,
                          opacityBoost: 0.06,
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                LucideIcons.circleCheck,
                                size: 30,
                                color: palette.accent,
                              ),
                              const SizedBox(height: 10),
                              Text(
                                rssState.unreadOnly
                                    ? '该订阅源下已无未读文章'
                                    : '当前订阅源暂无文章',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                  color: palette.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                rssState.unreadOnly
                                    ? '可关闭「仅未读」回看历史推送，或点击刷新拉取最新文章'
                                    : '点击右上角刷新按钮同步最新 RSS 订阅内容',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: palette.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                  : NotificationListener<ScrollNotification>(
                      onNotification: (n) {
                        if (n.metrics.axis == Axis.vertical &&
                            n.metrics.pixels >=
                                n.metrics.maxScrollExtent - 420) {
                          ref.read(rssWorkspaceProvider.notifier).loadMore();
                        }
                        return false;
                      },
                      child: ArticleSwipeGroupScope(
                        child: ListView.separated(
                        controller: _streamScrollCtrl,
                        padding: (widget.forceCompactListOnly &&
                                selectedDocId != null)
                            ? EdgeInsets.only(
                                top: 6.0,
                                bottom: streamBottomInset,
                              )
                            : EdgeInsets.fromLTRB(
                                12,
                                2,
                                isCompact ? 12 : 14,
                                streamBottomInset,
                              ),
                        itemCount: (_onlyWorkMatched
                                ? _workMatchedFeedDocs.length
                                : rssState.items.length) +
                            (!_onlyWorkMatched && rssState.isLoadingMore
                                ? 1
                                : 0),
                        separatorBuilder: (_, __) => SizedBox(
                          height: (widget.forceCompactListOnly &&
                                  selectedDocId != null)
                              ? 0
                              : 10,
                        ),
                        itemBuilder: (context, index) {
                          final effectiveItems = _onlyWorkMatched
                              ? _workMatchedFeedDocs
                              : rssState.items;
                          if (index >= effectiveItems.length) {
                            return Padding(
                              padding:
                                  const EdgeInsets.symmetric(vertical: 14),
                              child: Center(
                                child: SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: palette.accent,
                                  ),
                                ),
                              ),
                            );
                          }
                          final doc = effectiveItems[index];
                          final swipeCfg = ref.watch(
                            settingsProvider.select(
                              (s) => (s.listSwipeEnabled, s.listSwipeActions),
                            ),
                          );
                          final isSelectedRss = doc.id == selectedDocId;
                          Future<void> handleRssMove(String loc) async {
                            if (isSelectedRss &&
                                (loc == 'archive' || loc == 'trash')) {
                              await triageOpenDocument(
                                ref,
                                doc: doc,
                                targetLocation: loc,
                                isSplitTwoPaneStage:
                                    MediaQuery.sizeOf(context).width >= 620,
                              );
                            }
                            await ref
                                .read(rssWorkspaceProvider.notifier)
                                .moveFeedDocOptimistic(doc.id, loc);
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

                          void handleRssSwipeAction(String actionId) {
                            executeArticleSwipeAction(
                              context: context,
                              ref: ref,
                              doc: doc,
                              actionId: actionId,
                              onMoveLocation: handleRssMove,
                              onUndoMoveLocation: (prevLoc) async {
                                await ref
                                    .read(rssWorkspaceProvider.notifier)
                                    .moveFeedDocOptimistic(doc.id, prevLoc);
                                await ref
                                    .read(rssWorkspaceProvider.notifier)
                                    .reloadLocal(silent: true);
                              },
                            );
                          }

                          if (widget.forceCompactListOnly &&
                              selectedDocId != null) {
                            final nextSelected =
                                index + 1 < effectiveItems.length &&
                                    effectiveItems[index + 1].id ==
                                        selectedDocId;
                            final isLast = index == effectiveItems.length - 1;
                            return SwipeableArticleRow(
                              key: ValueKey('swipe_rss_companion_${doc.id}'),
                              rowId: doc.id,
                              enabled: swipeCfg.$1,
                              actions: resolvedSwipeActions,
                              borderRadius: 11.0,
                              trayPadding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              onActionTap: handleRssSwipeAction,
                              child: ReadingCompanionArticleTile(
                                key: ValueKey('rss_companion_${doc.id}'),
                                doc: doc,
                                isSelected: isSelectedRss,
                                isDockedToReader: widget.isDockedSidebar,
                                showBottomDivider: !nextSelected && !isLast,
                                palette: palette,
                                onTap: () => widget.onOpenDocument(doc),
                                onMove: handleRssMove,
                              ),
                            );
                          }
                          return SwipeableArticleRow(
                            key: ValueKey('swipe_rss_card_${doc.id}'),
                            rowId: doc.id,
                            enabled: swipeCfg.$1,
                            actions: resolvedSwipeActions,
                            borderRadius: 13.0,
                            trayPadding: EdgeInsets.zero,
                            onActionTap: handleRssSwipeAction,
                            child: _RssStreamArticleCard(
                              doc: doc,
                              selected: isSelectedRss,
                              palette: palette,
                              glassScope: glassScope,
                              onOpen: () => widget.onOpenDocument(doc),
                              onMoveToInbox: () => handleRssMove('new'),
                              onMoveToLater: () => handleRssMove('later'),
                              onArchive: () => handleRssMove('archive'),
                            ),
                          );
                        },
                      ),
                      ),
                    ),
        ),
      ],
      ),
    );
  }
}

class _SegmentPillButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final ReaderPalette palette;
  final VoidCallback onTap;

  const _SegmentPillButton({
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
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5.5),
        decoration: BoxDecoration(
          color: selected ? palette.accent : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 13,
              color: selected ? palette.onAccent : palette.textSecondary,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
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

class _QuickMiniChip extends StatelessWidget {
  final String label;
  final bool active;
  final ReaderPalette palette;
  final VoidCallback onTap;

  const _QuickMiniChip({
    required this.label,
    required this.active,
    required this.palette,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5.5),
        decoration: BoxDecoration(
          color: active ? palette.accentSoft : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: active ? palette.accent : palette.border,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            color: active ? palette.accent : palette.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _RefreshIconPill extends StatelessWidget {
  final bool isBusy;
  final ReaderPalette palette;
  final VoidCallback onTap;

  const _RefreshIconPill({
    required this.isBusy,
    required this.palette,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: isBusy ? null : onTap,
      child: Container(
        width: 30,
        height: 30,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: palette.accentSoft.withValues(alpha: 0.65),
          shape: BoxShape.circle,
        ),
        child: isBusy
            ? SizedBox(
                width: 13,
                height: 13,
                child: CircularProgressIndicator(
                  strokeWidth: 1.8,
                  color: palette.accent,
                ),
              )
            : Icon(
                LucideIcons.refreshCw,
                size: 13.5,
                color: palette.accent,
              ),
      ),
    );
  }
}

class _TreeRootItemRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final int unreadCount;
  final int totalCount;
  final bool selected;
  final ReaderPalette palette;
  final MasterpieceGlassScope glassScope;
  final VoidCallback onTap;

  const _TreeRootItemRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.unreadCount,
    required this.totalCount,
    required this.selected,
    required this.palette,
    required this.glassScope,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          decoration: BoxDecoration(
            color: selected
                ? (glassScope.enabled
                    ? palette.glassSelectedFill(glassScope.glassOpacity)
                    : palette.accentSoft)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            border: selected
                ? Border.all(color: palette.accent.withValues(alpha: 0.45))
                : null,
          ),
          child: Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: selected ? palette.accent : palette.accentSoft,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  icon,
                  size: 14,
                  color: selected ? palette.onAccent : palette.accent,
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: selected ? palette.accent : palette.textPrimary,
                      ),
                    ),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 10.8,
                        color: palette.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              _CountPillBadge(
                unread: unreadCount,
                total: totalCount,
                selected: selected,
                palette: palette,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FeedSourceLeafRow extends StatelessWidget {
  final RssFeedSourceNode node;
  final bool selected;
  final ReaderPalette palette;
  final MasterpieceGlassScope glassScope;
  final VoidCallback onTap;

  const _FeedSourceLeafRow({
    required this.node,
    required this.selected,
    required this.palette,
    required this.glassScope,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1.5),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
            decoration: BoxDecoration(
              color: selected
                  ? (glassScope.enabled
                      ? palette.glassSelectedFill(glassScope.glassOpacity)
                      : palette.accentSoft)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                _FeedFaviconAvatar(
                  title: node.title,
                  domain: node.domain,
                  palette: palette,
                  size: 22,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    node.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight:
                          selected ? FontWeight.w700 : FontWeight.w500,
                      color: selected ? palette.accent : palette.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                _CountPillBadge(
                  unread: node.unreadCount,
                  total: node.totalCount,
                  selected: selected,
                  palette: palette,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _FeedFaviconAvatar extends StatelessWidget {
  final String title;
  final String domain;
  final ReaderPalette palette;
  final double size;

  const _FeedFaviconAvatar({
    required this.title,
    required this.domain,
    required this.palette,
    this.size = 22,
  });

  @override
  Widget build(BuildContext context) {
    final trimmed = title.trim();
    final initial = trimmed.isNotEmpty
        ? String.fromCharCode(trimmed.runes.first).toUpperCase()
        : 'R';

    final fallback = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: palette.accentSoft,
        borderRadius: BorderRadius.circular(size * 0.30),
      ),
      child: Text(
        initial,
        style: TextStyle(
          fontSize: size * 0.50,
          fontWeight: FontWeight.w800,
          color: palette.accent,
        ),
      ),
    );

    if (domain.trim().isEmpty) {
      return fallback;
    }

    final faviconUrl =
        'https://www.google.com/s2/favicons?domain=${Uri.encodeComponent(domain.trim())}&sz=64';
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.30),
      child: CachedNetworkImage(
        imageUrl: faviconUrl,
        width: size,
        height: size,
        fit: BoxFit.cover,
        fadeInDuration: const Duration(milliseconds: 120),
        placeholder: (_, __) => fallback,
        errorWidget: (_, __, ___) => fallback,
      ),
    );
  }
}

class _CountPillBadge extends StatelessWidget {
  final int unread;
  final int total;
  final bool selected;
  final ReaderPalette palette;

  const _CountPillBadge({
    required this.unread,
    required this.total,
    required this.selected,
    required this.palette,
  });

  @override
  Widget build(BuildContext context) {
    final hasUnread = unread > 0;
    final display = hasUnread ? '$unread' : '$total';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: hasUnread
            ? palette.accent.withValues(alpha: selected ? 0.22 : 0.14)
            : palette.surfaceElevated.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        display,
        style: TextStyle(
          fontSize: 10.8,
          fontWeight: hasUnread ? FontWeight.w700 : FontWeight.w500,
          color: hasUnread ? palette.accent : palette.textMuted,
        ),
      ),
    );
  }
}

class _RssStreamArticleCard extends StatelessWidget {
  final DocumentMeta doc;
  final bool selected;
  final ReaderPalette palette;
  final MasterpieceGlassScope glassScope;
  final VoidCallback onOpen;
  final VoidCallback onMoveToInbox;
  final VoidCallback onMoveToLater;
  final VoidCallback onArchive;

  const _RssStreamArticleCard({
    required this.doc,
    required this.selected,
    required this.palette,
    required this.glassScope,
    required this.onOpen,
    required this.onMoveToInbox,
    required this.onMoveToLater,
    required this.onArchive,
  });

  @override
  Widget build(BuildContext context) {
    final sourceLabel = (doc.siteName != null &&
            doc.siteName!.trim().isNotEmpty &&
            doc.siteName!.toLowerCase() != 'youtube' &&
            doc.siteName!.toLowerCase() != 'x')
        ? doc.siteName!.trim()
        : (doc.author != null && doc.author!.trim().isNotEmpty
            ? doc.author!.trim()
            : doc.displayDomain);
    final dateStr = _formatShortDate(
      doc.publishedDate ?? doc.createdAt ?? doc.lastActivityAt,
    );
    final cover = (doc.imageUrl ?? '').trim();
    final hasCover = cover.startsWith('http');
    final isUnread = doc.readingProgress < 0.85;

    return FrostedGlassSurface(
      palette: palette,
      borderRadius: BorderRadius.circular(18),
      blurSigma: 22,
      opacityBoost: selected ? 0.12 : 0.06,
      showShadow: false,
      customBorderColor: selected
          ? palette.accent
          : (glassScope.enabled ? palette.glassRimBorder : palette.border),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Eyebrow row
              Row(
                children: [
                  if (isUnread) ...[
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: palette.accent,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  Flexible(
                    child: Text(
                      sourceLabel.isEmpty ? 'RSS 订阅' : sourceLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.8,
                        fontWeight: FontWeight.w700,
                        color: palette.accent,
                      ),
                    ),
                  ),
                  if (dateStr.isNotEmpty) ...[
                    Text(
                      ' · $dateStr',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: palette.textMuted,
                      ),
                    ),
                  ],
                  if (doc.readingTime != null &&
                      doc.readingTime!.trim().isNotEmpty) ...[
                    Text(
                      ' · ${doc.readingTime}',
                      style: TextStyle(
                        fontSize: 11.2,
                        color: palette.textMuted,
                      ),
                    ),
                  ],
                  const Spacer(),
                  if (doc.highlightsCount > 0)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF59E0B).withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '精读 · ${doc.highlightsCount} 处划线',
                        style: const TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFFD97706),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),

              // Main Title + Summary + Optional Right Cover Thumbnail
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          doc.title.isEmpty ? '无标题订阅文章' : doc.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            height: 1.36,
                            fontWeight:
                                isUnread ? FontWeight.w700 : FontWeight.w600,
                            color: isUnread
                                ? palette.textPrimary
                                : palette.textSecondary,
                          ),
                        ),
                        if (doc.summary != null &&
                            doc.summary!.trim().isNotEmpty) ...[
                          const SizedBox(height: 5),
                          Text(
                            doc.summary!.trim(),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.4,
                              height: 1.44,
                              color: palette.textSecondary,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (hasCover) ...[
                    const SizedBox(width: 12),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: CachedNetworkImage(
                        imageUrl: cover,
                        httpHeaders: _rssImageHeaders(cover, doc.sourceUrl),
                        width: 78,
                        height: 68,
                        fit: BoxFit.cover,
                        errorWidget: (_, __, ___) => const SizedBox.shrink(),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 8),

              // Bottom Quick Triage Bar (`转入收件箱` | `稍后读` | `归档`)
              Row(
                children: [
                  if (doc.readingProgress > 0.02)
                    Text(
                      '已读 ${(doc.readingProgress * 100).round().clamp(1, 100)}%',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: palette.textMuted,
                      ),
                    ),
                  const Spacer(),
                  _CardMicroAction(
                    icon: LucideIcons.inbox,
                    label: '收件箱',
                    palette: palette,
                    onTap: onMoveToInbox,
                  ),
                  const SizedBox(width: 8),
                  _CardMicroAction(
                    icon: LucideIcons.clock,
                    label: '稍后读',
                    palette: palette,
                    onTap: onMoveToLater,
                  ),
                  const SizedBox(width: 8),
                  _CardMicroAction(
                    icon: LucideIcons.archive,
                    label: '归档',
                    palette: palette,
                    onTap: onArchive,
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

class _CardMicroAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final ReaderPalette palette;
  final VoidCallback onTap;

  const _CardMicroAction({
    required this.icon,
    required this.label,
    required this.palette,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 12.5, color: palette.textMuted),
            const SizedBox(width: 3.5),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.2,
                fontWeight: FontWeight.w500,
                color: palette.textMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
