import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../models/reader_models.dart';
import '../../services/ios_duo_shell_service.dart';
import '../../services/reader_haptics.dart';
import '../../services/tts_audiobook_service.dart';
import '../../state/app_providers.dart';
import '../../theme/reader_theme.dart';
import '../agent/unified_agent_hub.dart' show pendingOpenQuestDocIdProvider;
import '../agent/visual_studio_dialog.dart';
import '../common/masterpiece_glass.dart';
import '../video/video_studio_pane.dart';
import 'duo_article_companion_cover.dart';

/// Toggles or opens the unified 2-column Liquid Glass Reading More Panel (`⋯`)
/// across `iPhone duo` (anchored beside the Right/Left Vertical Bar) and regular mobile phones.
Future<void> toggleReadingMoreGridSheet({
  required BuildContext context,
  required WidgetRef ref,
  VoidCallback? onOpenSaveUrlDialog,
}) async {
  if (ref.read(isReadingMoreSheetOpenProvider)) {
    final rootNav = Navigator.maybeOf(context, rootNavigator: true);
    if (rootNav != null && rootNav.canPop()) {
      await rootNav.maybePop();
    }
    return;
  }
  await showReadingMoreGridSheet(
    context: context,
    ref: ref,
    onOpenSaveUrlDialog: onOpenSaveUrlDialog,
  );
}

Future<void> showReadingMoreGridSheet({
  required BuildContext context,
  required WidgetRef ref,
  VoidCallback? onOpenSaveUrlDialog,
}) async {
  if (ref.read(isReadingMoreSheetOpenProvider)) return;
  final hostContext = context;
  final container = ProviderScope.containerOf(context, listen: false);
  container.read(isReadingMoreSheetOpenProvider.notifier).state = true;

  try {
    await showGeneralDialog<void>(
      context: context,
      useRootNavigator: true,
      barrierDismissible: true,
      barrierLabel: '关闭更多菜单',
      barrierColor: Colors.black.withValues(alpha: 0.16),
      transitionDuration: const Duration(milliseconds: 185),
      pageBuilder: (sheetCtx, _, __) {
        return _ReadingMoreGridPopover(
          hostContext: hostContext,
          onOpenSaveUrlDialog: onOpenSaveUrlDialog,
        );
      },
      transitionBuilder: (ctx, anim, _, child) {
        final curved = CurvedAnimation(
          parent: anim,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        return FadeTransition(
          opacity: curved,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.94, end: 1.0).animate(curved),
            alignment: Alignment.centerRight,
            child: child,
          ),
        );
      },
    );
  } finally {
    try {
      container.read(isReadingMoreSheetOpenProvider.notifier).state = false;
    } catch (_) {}
  }
}

class _ReadingMoreGridPopover extends ConsumerWidget {
  final BuildContext hostContext;
  final VoidCallback? onOpenSaveUrlDialog;

  const _ReadingMoreGridPopover({
    required this.hostContext,
    this.onOpenSaveUrlDialog,
  });

  DocumentMeta? _resolveMeta(WidgetRef ref, ActiveDocumentState activeState) {
    if (activeState.doc != null) return activeState.doc!.meta;
    final id = activeState.selectedId;
    if (id == null) return null;
    for (final item in ref.read(documentListProvider).items) {
      if (item.id == id) return item;
    }
    for (final item in ref.read(rssWorkspaceProvider).items) {
      if (item.id == id) return item;
    }
    return null;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = ref.watch(paletteProvider);
    final settings = ref.watch(settingsProvider);
    final activeState = ref.watch(activeDocumentProvider);
    final duoState = ref.watch(duoShellStateProvider);
    final viewMode = ref.watch(duoReaderViewModeProvider);
    final isPickerMode = ref.watch(duoReaderPickerModeProvider);
    final leftCollapsed = ref.watch(duoLeftPageCollapsedProvider);
    final isVideoFullscreen = ref.watch(duoVideoFullscreenProvider);
    final rightTab = ref.watch(rightInspectorTabProvider);
    final syncState = ref.watch(syncControllerProvider);
    final ttsCtrl = ref.watch(ttsControllerProvider);

    final doc = activeState.doc;
    final meta = _resolveMeta(ref, activeState);
    if (meta == null) {
      return const SizedBox.shrink();
    }

    final mq = MediaQuery.of(context);
    final isDuoBar = duoState.isVerticalBarActive;
    final isLeadingBar = isDuoBar && duoState.isLeading;
    final isSplitStage =
        duoState.isUnfolded || mq.size.width >= 620.0;
    final isCompactDefault = isDuoBar || mq.size.width < 860.0;
    final pinnedIds = settings.resolvePinnedReaderActions(
      isCompact: isCompactDefault,
    );
    final pinnedSet = pinnedIds.toSet();

    void handleTogglePin(String actionId) {
      ReaderHaptics.selectionTick(bypassThrottle: true);
      unawaited(
        ref.read(settingsProvider.notifier).togglePinnedReaderAction(
              actionId,
              isCompactDefault: isCompactDefault,
            ),
      );
    }

    final Alignment alignment;
    final EdgeInsets outerPadding;
    if (isDuoBar) {
      alignment = isLeadingBar ? Alignment.centerLeft : Alignment.centerRight;
      outerPadding = EdgeInsets.fromLTRB(
        isLeadingBar ? math.max(mq.padding.left, 8) + 10 : 14,
        math.max(mq.padding.top, 14),
        isLeadingBar ? 14 : math.max(mq.padding.right, 8) + 10,
        math.max(mq.padding.bottom, 14),
      );
    } else {
      alignment = Alignment.topRight;
      outerPadding = EdgeInsets.fromLTRB(
        14,
        mq.padding.top + 54,
        14,
        math.max(mq.padding.bottom, 16),
      );
    }

    final maxCardWidth = math
        .min(308.0, mq.size.width - outerPadding.horizontal)
        .clamp(248.0, 320.0);
    final maxCardHeight =
        (mq.size.height - outerPadding.vertical).clamp(280.0, 660.0);

    final isArchived = meta.location == 'archive';
    final isLater = meta.location == 'later';
    final hlCount = doc?.highlights.length ?? meta.highlightsCount;

    const themeSpecs = [
      (
        id: 'light',
        label: '纯白',
        bg: Color(0xFFFCFCFA),
        fg: Color(0xFF18181B),
        dot: Color(0xFF2563EB),
      ),
      (
        id: 'dark',
        label: '暗黑',
        bg: Color(0xFF111216),
        fg: Color(0xFFF4F4F6),
        dot: Color(0xFF6366F1),
      ),
      (
        id: 'sepia',
        label: '羊皮纸',
        bg: Color(0xFFF6F1E7),
        fg: Color(0xFF2B231B),
        dot: Color(0xFF9A5B25),
      ),
      (
        id: 'zen',
        label: '禅意',
        bg: Color(0xFF0A1B16),
        fg: Color(0xFFECFDF5),
        dot: Color(0xFF10B981),
      ),
    ];

    Future<void> handleMoveLocation(String targetLoc) async {
      Navigator.of(context).pop();
      await triageOpenDocument(
        ref,
        doc: meta,
        targetLocation: targetLoc,
        isSplitTwoPaneStage: isSplitStage,
      );
      if (!hostContext.mounted) return;
      if (targetLoc != 'archive' && targetLoc != 'trash') {
        final label = targetLoc == 'later' ? '稍后读' : '收件箱';
        ScaffoldMessenger.of(hostContext).showSnackBar(
          SnackBar(
            content: Text('已移至「$label」并实时同步'),
            duration: const Duration(milliseconds: 1100),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }

    return Material(
      type: MaterialType.transparency,
      child: Padding(
        padding: outerPadding,
        child: Align(
          alignment: alignment,
          child: GestureDetector(
            onTap: () {}, // Absorb taps inside panel so barrier isn't triggered
            child: MasterpieceGlassScope(
              enabled: true,
              glassOpacity: settings.wallpaperGlassOpacity.clamp(0.76, 0.90),
              wallpaperMode: settings.wallpaperMode,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: maxCardWidth,
                  maxHeight: maxCardHeight,
                ),
                child: FrostedGlassSurface(
                  palette: palette,
                  blurSigma: 30,
                  opacityBoost: 0.08,
                  borderRadius: BorderRadius.circular(22),
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // =====================================================
                        // 0. 顶部置顶引导条（点击卡片左上角图钉即可实时置顶至正文上方）
                        // =====================================================
                        Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 5.5,
                          ),
                          decoration: BoxDecoration(
                            color: palette.accentSoft.withValues(alpha: 0.55),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: palette.accent.withValues(alpha: 0.22),
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                LucideIcons.pin,
                                size: 12,
                                color: palette.accent,
                              ),
                              const SizedBox(width: 5),
                              Expanded(
                                child: Text(
                                  '点图钉置顶至正文上方（已置顶 ${pinnedIds.length} 项）',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: palette.textSecondary,
                                  ),
                                ),
                              ),
                              if (settings.hasCustomPinnedReaderActions) ...[
                                const SizedBox(width: 6),
                                GestureDetector(
                                  key: const ValueKey('more_grid_reset_pins'),
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () {
                                    ReaderHaptics.lightTap();
                                    unawaited(
                                      ref
                                          .read(settingsProvider.notifier)
                                          .resetPinnedReaderActions(),
                                    );
                                  },
                                  child: Text(
                                    '恢复默认',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: palette.accent,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),

                        // =====================================================
                        // 1. 置顶高频区：文章流转状态与批注（双列「上图标 + 下简要标题」）
                        // =====================================================
                        _SectionHeaderLabel(
                          title: '文章状态与批注',
                          trailingText: _locationStatusBadge(meta.location),
                          palette: palette,
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Expanded(
                              child: _MoreGridTile(
                                key: const ValueKey('more_grid_archive'),
                                pinKey: const ValueKey('more_grid_pin_archive'),
                                isPinned: pinnedSet
                                    .contains(ReaderTopBarActionIds.archive),
                                onTogglePin: () => handleTogglePin(
                                    ReaderTopBarActionIds.archive),
                                icon: isArchived
                                    ? LucideIcons.inbox
                                    : LucideIcons.archive,
                                title: isArchived ? '移回收件箱' : '归档本文',
                                badge: isArchived ? '已归档' : null,
                                isActive: isArchived,
                                palette: palette,
                                onTap: () => handleMoveLocation(
                                  isArchived ? 'new' : 'archive',
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: _MoreGridTile(
                                key: const ValueKey('more_grid_later'),
                                pinKey: const ValueKey('more_grid_pin_later'),
                                isPinned: pinnedSet
                                    .contains(ReaderTopBarActionIds.later),
                                onTogglePin: () => handleTogglePin(
                                    ReaderTopBarActionIds.later),
                                icon: isLater
                                    ? LucideIcons.inbox
                                    : LucideIcons.clock,
                                title: isLater ? '移回收件箱' : '移至稍后读',
                                badge: isLater ? '稍后读' : null,
                                isActive: isLater,
                                palette: palette,
                                onTap: () => handleMoveLocation(
                                  isLater ? 'new' : 'later',
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 7),
                        Row(
                          children: [
                            Expanded(
                              child: _MoreGridTile(
                                key: const ValueKey('more_grid_tags'),
                                pinKey: const ValueKey('more_grid_pin_tags'),
                                isPinned: pinnedSet
                                    .contains(ReaderTopBarActionIds.tags),
                                onTogglePin: () => handleTogglePin(
                                    ReaderTopBarActionIds.tags),
                                icon: LucideIcons.tags,
                                title: '文章标签',
                                badge: meta.tags.isNotEmpty
                                    ? '${meta.tags.length}'
                                    : null,
                                isActive: meta.tags.isNotEmpty,
                                palette: palette,
                                onTap: () {
                                  ReaderHaptics.lightTap();
                                  Navigator.of(context).pop();
                                  if (hostContext.mounted) {
                                    unawaited(
                                      showDocumentMetadataEditorDialog(
                                        context: hostContext,
                                        ref: ref,
                                        meta: meta,
                                        palette: palette,
                                        focusTagsInitially: true,
                                      ),
                                    );
                                  }
                                },
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: _MoreGridTile(
                                key: const ValueKey('more_grid_picker'),
                                pinKey: const ValueKey('more_grid_pin_picker'),
                                isPinned: pinnedSet
                                    .contains(ReaderTopBarActionIds.picker),
                                onTogglePin: () => handleTogglePin(
                                    ReaderTopBarActionIds.picker),
                                icon: LucideIcons.highlighter,
                                title: isPickerMode ? '退出点选' : '点选划线',
                                isActive: isPickerMode &&
                                    (viewMode == 'reader' ||
                                        viewMode == 'blog'),
                                palette: palette,
                                onTap: () {
                                  ReaderHaptics.lightTap();
                                  if (viewMode == 'web') {
                                    ref
                                        .read(duoReaderViewModeProvider.notifier)
                                        .state = 'reader';
                                  }
                                  ref
                                      .read(
                                          duoReaderPickerModeProvider.notifier)
                                      .update((v) => !v);
                                  Navigator.of(context).pop();
                                },
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 7),
                        Row(
                          children: [
                            Expanded(
                              child: _MoreGridTile(
                                key: const ValueKey('more_grid_visual_studio'),
                                pinKey: const ValueKey(
                                    'more_grid_pin_visual_studio'),
                                isPinned: pinnedSet.contains(
                                    ReaderTopBarActionIds.visualStudio),
                                onTogglePin: () => handleTogglePin(
                                    ReaderTopBarActionIds.visualStudio),
                                icon: LucideIcons.imagePlus,
                                title: '视觉图解工坊',
                                palette: palette,
                                onTap: () {
                                  ReaderHaptics.lightTap();
                                  Navigator.of(context).pop();
                                  if (hostContext.mounted) {
                                    unawaited(
                                      showVisualStudioDialog(
                                        hostContext,
                                        documentId: meta.id,
                                        documentTitle: meta.title,
                                      ),
                                    );
                                  }
                                },
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: _MoreGridTile(
                                key: const ValueKey('more_grid_article_quest'),
                                pinKey: const ValueKey(
                                    'more_grid_pin_article_quest'),
                                isPinned: pinnedSet.contains(
                                    ReaderTopBarActionIds.articleQuest),
                                onTogglePin: () => handleTogglePin(
                                    ReaderTopBarActionIds.articleQuest),
                                icon: LucideIcons.swords,
                                title: '文章闯关挑战',
                                palette: palette,
                                onTap: () {
                                  ReaderHaptics.lightTap();
                                  Navigator.of(context).pop();
                                  ref
                                      .read(pendingOpenQuestDocIdProvider
                                          .notifier)
                                      .state = meta.id;
                                },
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 7),
                        Row(
                          children: [
                            Expanded(
                              child: ValueListenableBuilder<TtsPlaybackState>(
                                valueListenable: ttsCtrl,
                                builder: (ctx, ttsState, _) {
                                  final activeMode =
                                      ref.watch(duoReaderViewModeProvider) ==
                                              'blog'
                                          ? 'blog'
                                          : 'reader';
                                  final isDocTts = ttsState.isActive &&
                                      ttsState.documentId == meta.id &&
                                      ttsState.sourceMode == activeMode;
                                  final isPlaying =
                                      isDocTts && ttsState.isPlaying;
                                  return _MoreGridTile(
                                    key: const ValueKey('more_grid_tts'),
                                    pinKey: const ValueKey('more_grid_pin_tts'),
                                    isPinned: pinnedSet
                                        .contains(ReaderTopBarActionIds.tts),
                                    onTogglePin: () => handleTogglePin(
                                        ReaderTopBarActionIds.tts),
                                    icon: isPlaying
                                        ? LucideIcons.pause
                                        : LucideIcons.headphones,
                                    title: isPlaying ? '暂停听书' : '语音听书',
                                    badge: ttsState.voiceBadgeText,
                                    isActive: isPlaying,
                                    palette: palette,
                                    onTap: () {
                                      ReaderHaptics.lightTap();
                                      if (doc == null) return;
                                      if (isDocTts) {
                                        ttsCtrl.togglePauseResume();
                                      } else {
                                        ttsCtrl.startDocument(
                                          doc,
                                          speed: settings.ttsSpeed,
                                          sourceMode: activeMode,
                                        );
                                      }
                                    },
                                  );
                                },
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: _MoreGridTile(
                                key: const ValueKey('more_grid_notebook'),
                                pinKey:
                                    const ValueKey('more_grid_pin_notebook'),
                                isPinned: pinnedSet
                                    .contains(ReaderTopBarActionIds.notebook),
                                onTogglePin: () => handleTogglePin(
                                    ReaderTopBarActionIds.notebook),
                                icon: LucideIcons.notebookPen,
                                title: rightTab == 'notebook'
                                    ? '收起笔记'
                                    : '划线笔记',
                                badge: hlCount > 0 ? '$hlCount' : null,
                                isActive: rightTab == 'notebook',
                                palette: palette,
                                onTap: () {
                                  ReaderHaptics.lightTap();
                                  Navigator.of(context).pop();
                                  ref
                                      .read(rightInspectorTabProvider.notifier)
                                      .state = rightTab == 'notebook'
                                          ? null
                                          : 'notebook';
                                },
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 7),
                        Row(
                          children: [
                            if (!meta.isVideo) ...[
                              Expanded(
                                child: _MoreGridTile(
                                  key: const ValueKey('more_grid_clean_noise'),
                                  pinKey: const ValueKey(
                                      'more_grid_pin_clean_noise'),
                                  isPinned: pinnedSet.contains(
                                      ReaderTopBarActionIds.cleanNoise),
                                  onTogglePin: () => handleTogglePin(
                                      ReaderTopBarActionIds.cleanNoise),
                                  icon: activeState.isCleaningNoise
                                      ? LucideIcons.sparkles
                                      : (doc?.isCleaned == true
                                          ? LucideIcons.sparkles
                                          : LucideIcons.wandSparkles),
                                  title: activeState.isCleaningNoise
                                      ? '正在净化…'
                                      : (doc?.isCleaned == true
                                          ? '已净化正文'
                                          : (doc?.hasCleanCache == true
                                              ? '恢复纯净版'
                                              : '智能净化')),
                                  badge: doc?.isCleaned == true
                                      ? '-${doc!.cleanedRemovedCount}'
                                      : null,
                                  isActive: activeState.isCleaningNoise ||
                                      doc?.isCleaned == true,
                                  palette: palette,
                                  onTap: () {
                                    if (activeState.isCleaningNoise) return;
                                    ReaderHaptics.mediumConfirm();
                                    Navigator.of(context).pop();
                                    final notifier = ref.read(
                                      activeDocumentProvider.notifier,
                                    );
                                    if (doc?.isCleaned == true) {
                                      unawaited(
                                        notifier.toggleActiveArticleCleanMode(
                                          false,
                                        ),
                                      );
                                    } else if (doc?.hasCleanCache == true) {
                                      unawaited(
                                        notifier.toggleActiveArticleCleanMode(
                                          true,
                                        ),
                                      );
                                    } else {
                                      unawaited(
                                        notifier.cleanActiveArticleNoise(
                                          force: true,
                                        ),
                                      );
                                    }
                                  },
                                ),
                              ),
                              const SizedBox(width: 8),
                            ],
                            Expanded(
                              child: _MoreGridTile(
                                key: const ValueKey('more_grid_work_lens'),
                                pinKey:
                                    const ValueKey('more_grid_pin_work_lens'),
                                isPinned: pinnedSet
                                    .contains(ReaderTopBarActionIds.workLens),
                                onTogglePin: () => handleTogglePin(
                                    ReaderTopBarActionIds.workLens),
                                icon: LucideIcons.radar,
                                title: '课题透镜',
                                palette: palette,
                                onTap: () {
                                  ReaderHaptics.lightTap();
                                  Navigator.of(context).pop();
                                  ref
                                      .read(pendingWorkLensTriggerProvider
                                          .notifier)
                                      .state = (
                                    docId: meta.id,
                                    tick: DateTime.now().microsecondsSinceEpoch,
                                  );
                                },
                              ),
                            ),
                          ],
                        ),

                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 9),
                          child: Divider(
                            height: 1,
                            color: palette.border.withValues(alpha: 0.75),
                          ),
                        ),

                        // =====================================================
                        // 2. 阅读视图与工具区（双列「上图标 + 下简要标题」）
                        // =====================================================
                        _SectionHeaderLabel(
                          title: '阅读视图与同步',
                          palette: palette,
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Expanded(
                              child: _MoreGridTile(
                                key: const ValueKey('more_grid_view_reader'),
                                pinKey: const ValueKey(
                                    'more_grid_pin_view_reader'),
                                isPinned: pinnedSet
                                    .contains(ReaderTopBarActionIds.viewReader),
                                onTogglePin: () => handleTogglePin(
                                    ReaderTopBarActionIds.viewReader),
                                icon: meta.isVideo
                                    ? LucideIcons.video
                                    : LucideIcons.bookOpen,
                                title: meta.isVideo ? '视频精读' : '原文精读',
                                isActive:
                                    viewMode == 'reader' && rightTab == null,
                                palette: palette,
                                onTap: () {
                                  ReaderHaptics.lightTap();
                                  ref
                                      .read(duoReaderViewModeProvider.notifier)
                                      .state = 'reader';
                                  ref
                                      .read(rightInspectorTabProvider.notifier)
                                      .state = null;
                                  Navigator.of(context).pop();
                                },
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: _MoreGridTile(
                                key: const ValueKey('more_grid_view_blog'),
                                pinKey:
                                    const ValueKey('more_grid_pin_view_blog'),
                                isPinned: pinnedSet
                                    .contains(ReaderTopBarActionIds.viewBlog),
                                onTogglePin: () => handleTogglePin(
                                    ReaderTopBarActionIds.viewBlog),
                                icon: LucideIcons.sparkles,
                                title: '深度博客',
                                badge: meta.hasBlog ? '就绪' : null,
                                isActive:
                                    viewMode == 'blog' && rightTab == null,
                                palette: palette,
                                onTap: () {
                                  ReaderHaptics.lightTap();
                                  ref
                                      .read(duoReaderViewModeProvider.notifier)
                                      .state = 'blog';
                                  ref
                                      .read(rightInspectorTabProvider.notifier)
                                      .state = null;
                                  Navigator.of(context).pop();
                                },
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 7),
                        Row(
                          children: [
                            Expanded(
                              child: _MoreGridTile(
                                key: const ValueKey('more_grid_view_web'),
                                pinKey:
                                    const ValueKey('more_grid_pin_view_web'),
                                isPinned: pinnedSet
                                    .contains(ReaderTopBarActionIds.viewWeb),
                                onTogglePin: () => handleTogglePin(
                                    ReaderTopBarActionIds.viewWeb),
                                icon: LucideIcons.globe,
                                title: '原网页',
                                isActive: viewMode == 'web' && rightTab == null,
                                palette: palette,
                                onTap: () {
                                  ReaderHaptics.lightTap();
                                  ref
                                      .read(duoReaderViewModeProvider.notifier)
                                      .state = 'web';
                                  ref
                                      .read(rightInspectorTabProvider.notifier)
                                      .state = null;
                                  Navigator.of(context).pop();
                                },
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: _MoreGridTile(
                                key: const ValueKey('more_grid_sync'),
                                pinKey: const ValueKey('more_grid_pin_sync'),
                                isPinned: pinnedSet
                                    .contains(ReaderTopBarActionIds.sync),
                                onTogglePin: () => handleTogglePin(
                                    ReaderTopBarActionIds.sync),
                                icon: syncState.isSyncing
                                    ? LucideIcons.circleStop
                                    : LucideIcons.refreshCw,
                                title:
                                    syncState.isSyncing ? '取消同步' : '立即同步',
                                isActive: syncState.isSyncing,
                                palette: palette,
                                onTap: () {
                                  ReaderHaptics.lightTap();
                                  if (syncState.isSyncing) {
                                    ref
                                        .read(syncControllerProvider.notifier)
                                        .cancelSync();
                                  } else {
                                    ref
                                        .read(syncControllerProvider.notifier)
                                        .startSync();
                                  }
                                  Navigator.of(context).pop();
                                },
                              ),
                            ),
                          ],
                        ),

                        if (meta.isVideo) ...[
                          const SizedBox(height: 7),
                          Row(
                            children: [
                              Expanded(
                                child: _MoreGridTile(
                                  key: const ValueKey('more_grid_video_fs'),
                                  icon: LucideIcons.maximize2,
                                  title: isVideoFullscreen ? '退出大屏' : '大屏观影',
                                  isActive: isVideoFullscreen,
                                  palette: palette,
                                  onTap: () {
                                    ReaderHaptics.lightTap();
                                    ref
                                        .read(
                                            duoVideoFullscreenProvider.notifier)
                                        .update((v) => !v);
                                    Navigator.of(context).pop();
                                  },
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: _MoreGridTile(
                                  key: const ValueKey('more_grid_video_login'),
                                  icon: LucideIcons.keyRound,
                                  title: '会员登录',
                                  palette: palette,
                                  onTap: () {
                                    ReaderHaptics.lightTap();
                                    Navigator.of(context).pop();
                                    if (hostContext.mounted) {
                                      final provider =
                                          VideoEmbedSpec.parse(meta).provider;
                                      unawaited(
                                        showVideoAccountLoginSheet(
                                          hostContext,
                                          ref,
                                          initialProvider: provider,
                                        ),
                                      );
                                    }
                                  },
                                ),
                              ),
                            ],
                          ),
                        ],

                        if (isSplitStage) ...[
                          const SizedBox(height: 7),
                          Row(
                            children: [
                              Expanded(
                                child: _MoreGridTile(
                                  key: const ValueKey('more_grid_toggle_left'),
                                  icon: leftCollapsed
                                      ? LucideIcons.panelLeftOpen
                                      : LucideIcons.panelLeftClose,
                                  title: leftCollapsed ? '展开左页' : '收起左页',
                                  isActive: leftCollapsed,
                                  palette: palette,
                                  onTap: () {
                                    ReaderHaptics.lightTap();
                                    ref
                                        .read(duoLeftPageCollapsedProvider
                                            .notifier)
                                        .update((v) => !v);
                                    Navigator.of(context).pop();
                                  },
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: _MoreGridTile(
                                  key: const ValueKey('more_grid_close_doc'),
                                  icon: LucideIcons.x,
                                  title: '关闭本文',
                                  palette: palette,
                                  onTap: () {
                                    ReaderHaptics.lightTap();
                                    Navigator.of(context).pop();
                                    ref
                                        .read(
                                            rightInspectorTabProvider.notifier)
                                        .state = null;
                                    ref
                                        .read(activeDocumentProvider.notifier)
                                        .selectDocument(null);
                                  },
                                ),
                              ),
                            ],
                          ),
                        ],

                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 9),
                          child: Divider(
                            height: 1,
                            color: palette.border.withValues(alpha: 0.75),
                          ),
                        ),

                        // =====================================================
                        // 3. 底部常驻区：四色主题与字号连续调节（点击实时预览不关面板）
                        // =====================================================
                        Row(
                          children: themeSpecs.map((t) {
                            final selected = settings.theme == t.id;
                            return Expanded(
                              child: Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 2.5),
                                child: InkWell(
                                  key: ValueKey('more_grid_theme_${t.id}'),
                                  borderRadius: BorderRadius.circular(11),
                                  onTap: () {
                                    ReaderHaptics.selectionTick(
                                      bypassThrottle: true,
                                    );
                                    ref
                                        .read(settingsProvider.notifier)
                                        .setTheme(t.id);
                                  },
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 160),
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 6,
                                      horizontal: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: t.bg,
                                      borderRadius: BorderRadius.circular(11),
                                      border: Border.all(
                                        color: selected
                                            ? t.dot
                                            : palette.border,
                                        width: selected ? 2.0 : 1.0,
                                      ),
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Container(
                                          width: 14,
                                          height: 14,
                                          decoration: BoxDecoration(
                                            color: t.dot,
                                            shape: BoxShape.circle,
                                          ),
                                          child: selected
                                              ? const Icon(
                                                  LucideIcons.check,
                                                  size: 9.5,
                                                  color: Colors.white,
                                                )
                                              : null,
                                        ),
                                        const SizedBox(height: 3),
                                        Text(
                                          t.label,
                                          maxLines: 1,
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            fontWeight: selected
                                                ? FontWeight.w800
                                                : FontWeight.w600,
                                            color: t.fg,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                        const SizedBox(height: 8),
                        Container(
                          height: 36,
                          decoration: BoxDecoration(
                            color:
                                palette.surfaceElevated.withValues(alpha: 0.75),
                            borderRadius: BorderRadius.circular(11),
                            border: Border.all(color: palette.border),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: InkWell(
                                  key: const ValueKey('more_grid_font_dec'),
                                  borderRadius: const BorderRadius.horizontal(
                                    left: Radius.circular(10),
                                  ),
                                  onTap: () {
                                    ReaderHaptics.selectionTick(
                                      bypassThrottle: true,
                                    );
                                    ref
                                        .read(settingsProvider.notifier)
                                        .adjustFontSize(-1.0);
                                  },
                                  child: Center(
                                    child: Text(
                                      'A- 减小',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: palette.textPrimary,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              Container(
                                width: 1,
                                height: 18,
                                color: palette.border,
                              ),
                              Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 14),
                                child: Text(
                                  '${settings.fontSize.round()} 号字',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                    color: palette.accent,
                                  ),
                                ),
                              ),
                              Container(
                                width: 1,
                                height: 18,
                                color: palette.border,
                              ),
                              Expanded(
                                child: InkWell(
                                  key: const ValueKey('more_grid_font_inc'),
                                  borderRadius: const BorderRadius.horizontal(
                                    right: Radius.circular(10),
                                  ),
                                  onTap: () {
                                    ReaderHaptics.selectionTick(
                                      bypassThrottle: true,
                                    );
                                    ref
                                        .read(settingsProvider.notifier)
                                        .adjustFontSize(1.0);
                                  },
                                  child: Center(
                                    child: Text(
                                      'A+ 增大',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: palette.textPrimary,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 7),
                        if (settings.isWallpaperEnabled)
                          Row(
                            children: [
                              Expanded(
                                child: Container(
                                  height: 35,
                                  decoration: BoxDecoration(
                                    color: palette.surfaceElevated
                                        .withValues(alpha: 0.75),
                                    borderRadius: BorderRadius.circular(11),
                                    border: Border.all(color: palette.border),
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: InkWell(
                                          key: const ValueKey(
                                            'more_grid_glass_dec',
                                          ),
                                          borderRadius:
                                              const BorderRadius.horizontal(
                                            left: Radius.circular(10),
                                          ),
                                          onTap: () {
                                            ReaderHaptics.selectionTick(
                                              bypassThrottle: true,
                                            );
                                            ref
                                                .read(settingsProvider.notifier)
                                                .adjustReaderGlassOpacity(
                                                  -0.04,
                                                );
                                          },
                                          child: Center(
                                            child: Text(
                                              '通透 -',
                                              style: TextStyle(
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.w700,
                                                color: palette.textPrimary,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                      Container(
                                        width: 1,
                                        height: 16,
                                        color: palette.border,
                                      ),
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 9,
                                        ),
                                        child: Text(
                                          '毛玻璃 ${(settings.readerGlassOpacity * 100).round()}%',
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w800,
                                            color: palette.accent,
                                          ),
                                        ),
                                      ),
                                      Container(
                                        width: 1,
                                        height: 16,
                                        color: palette.border,
                                      ),
                                      Expanded(
                                        child: InkWell(
                                          key: const ValueKey(
                                            'more_grid_glass_inc',
                                          ),
                                          borderRadius:
                                              const BorderRadius.horizontal(
                                            right: Radius.circular(10),
                                          ),
                                          onTap: () {
                                            ReaderHaptics.selectionTick(
                                              bypassThrottle: true,
                                            );
                                            ref
                                                .read(settingsProvider.notifier)
                                                .adjustReaderGlassOpacity(0.04);
                                          },
                                          child: Center(
                                            child: Text(
                                              '浓润 +',
                                              style: TextStyle(
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.w700,
                                                color: palette.textPrimary,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Tooltip(
                                message: '切换底层大师名画',
                                child: InkWell(
                                  key: const ValueKey(
                                    'more_grid_cycle_artwork',
                                  ),
                                  borderRadius: BorderRadius.circular(11),
                                  onTap: () {
                                    ReaderHaptics.lightTap();
                                    final curArt = MasterpieceGalleryCatalog
                                        .resolveActiveArtwork(settings);
                                    final nextId = MasterpieceGalleryCatalog
                                        .nextArtworkId(curArt.id);
                                    ref
                                        .read(settingsProvider.notifier)
                                        .updateMap({
                                      'wallpaper_mode': 'fixed',
                                      'wallpaper_id': nextId,
                                    });
                                  },
                                  child: Container(
                                    width: 38,
                                    height: 35,
                                    decoration: BoxDecoration(
                                      color: palette.accentSoft,
                                      borderRadius: BorderRadius.circular(11),
                                      border: Border.all(
                                        color: palette.accent
                                            .withValues(alpha: 0.45),
                                      ),
                                    ),
                                    child: Icon(
                                      LucideIcons.palette,
                                      size: 16,
                                      color: palette.accent,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          )
                        else
                          InkWell(
                            borderRadius: BorderRadius.circular(11),
                            onTap: () {
                              ReaderHaptics.lightTap();
                              ref.read(settingsProvider.notifier).updateMap({
                                'wallpaper_mode': 'daily',
                              });
                            },
                            child: Container(
                              height: 34,
                              decoration: BoxDecoration(
                                color: palette.accentSoft,
                                borderRadius: BorderRadius.circular(11),
                                border: Border.all(
                                  color: palette.accent.withValues(alpha: 0.4),
                                ),
                              ),
                              child: Center(
                                child: Text(
                                  '✨ 开启世界名画毛玻璃背景',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                    color: palette.accent,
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
          ),
        ),
      ),
    );
  }

  String _locationStatusBadge(String loc) {
    return switch (loc) {
      'archive' => '当前：已归档',
      'later' => '当前：稍后读',
      'feed' => '当前：RSS 订阅',
      _ => '当前：收件箱',
    };
  }
}

class _SectionHeaderLabel extends StatelessWidget {
  final String title;
  final String? trailingText;
  final ReaderPalette palette;

  const _SectionHeaderLabel({
    required this.title,
    this.trailingText,
    required this.palette,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3),
      child: Row(
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: palette.textMuted,
              letterSpacing: 0.2,
            ),
          ),
          if (trailingText != null) ...[
            const Spacer(),
            Text(
              trailingText!,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: palette.accent,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _MoreGridTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? badge;
  final bool isActive;
  final bool isPinned;
  final Key? pinKey;
  final VoidCallback? onTogglePin;
  final ReaderPalette palette;
  final VoidCallback onTap;

  const _MoreGridTile({
    super.key,
    required this.icon,
    required this.title,
    this.badge,
    this.isActive = false,
    this.isPinned = false,
    this.pinKey,
    this.onTogglePin,
    required this.palette,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final fg = isActive ? palette.accent : palette.textPrimary;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(13),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          height: 55,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(
            color: isActive
                ? palette.accentSoft
                : palette.surfaceElevated.withValues(alpha: 0.68),
            borderRadius: BorderRadius.circular(13),
            border: Border.all(
              color: isActive
                  ? palette.accent.withValues(alpha: 0.65)
                  : palette.border,
              width: isActive ? 1.3 : 1.0,
            ),
          ),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 18.5, color: fg),
                    const SizedBox(height: 4),
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight:
                            isActive ? FontWeight.w800 : FontWeight.w600,
                        color: fg,
                      ),
                    ),
                  ],
                ),
              ),
              if (onTogglePin != null)
                Positioned(
                  top: -5,
                  left: -5,
                  child: Tooltip(
                    message: isPinned ? '取消置顶到正文上方' : '置顶到正文上方',
                    child: GestureDetector(
                      key: pinKey,
                      behavior: HitTestBehavior.opaque,
                      onTap: onTogglePin,
                      child: SizedBox(
                        width: 26,
                        height: 26,
                        child: Center(
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 150),
                            width: 19,
                            height: 19,
                            decoration: BoxDecoration(
                              color: isPinned
                                  ? palette.accent
                                  : palette.surface.withValues(
                                      alpha: palette.isDark ? 0.62 : 0.78,
                                    ),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: isPinned
                                    ? palette.accent
                                    : palette.border.withValues(alpha: 0.85),
                                width: isPinned ? 1.0 : 0.8,
                              ),
                              boxShadow: isPinned
                                  ? [
                                      BoxShadow(
                                        color: palette.accent
                                            .withValues(alpha: 0.28),
                                        blurRadius: 4,
                                        offset: const Offset(0, 1),
                                      ),
                                    ]
                                  : null,
                            ),
                            child: Transform.rotate(
                              angle: isPinned ? -0.25 : 0.0,
                              child: Icon(
                                LucideIcons.pin,
                                size: 10.5,
                                color: isPinned
                                    ? palette.onAccent
                                    : palette.textMuted.withValues(alpha: 0.65),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              if (badge != null && badge!.isNotEmpty)
                Positioned(
                  top: -1,
                  right: 0,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: isActive
                          ? palette.accent
                          : palette.accentSoft,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      badge!,
                      style: TextStyle(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w800,
                        color: isActive ? palette.onAccent : palette.accent,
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
