import 'dart:io';
import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:readerq_ffi/readerq_ffi.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../../services/tts_audiobook_service.dart';
import '../../state/app_providers.dart';
import '../../theme/reader_theme.dart';
import '../home/home_feed_view.dart';
import '../library/document_list_pane.dart';
import '../reader/inspector_panels.dart';
import '../reader/native_reading_pane.dart';
import '../review/daily_review_view.dart';
import '../settings/settings_view.dart';
import '../zen/zen_read_view.dart';

class AdaptiveWorkspaceShell extends ConsumerStatefulWidget {
  const AdaptiveWorkspaceShell({super.key});

  @override
  ConsumerState<AdaptiveWorkspaceShell> createState() =>
      _AdaptiveWorkspaceShellState();
}

class _AdaptiveWorkspaceShellState
    extends ConsumerState<AdaptiveWorkspaceShell> {
  double _docListWidth = 340.0;
  double _rightPaneWidth = 350.0;

  bool get _isMacOS => !kIsWeb && Platform.isMacOS;

  /// Detect vertical hinge/fold (Surface Duo / OPPO Find N / Galaxy Fold / Foldable iPhone)
  DisplayFeature? _findVerticalHinge(List<DisplayFeature> features, Size size) {
    for (final f in features) {
      final isVertical = f.bounds.height >= size.height * 0.7 &&
          f.bounds.left > 120 &&
          f.bounds.right < size.width - 120;
      if (isVertical &&
          (f.type == DisplayFeatureType.hinge ||
              f.type == DisplayFeatureType.fold)) {
        return f;
      }
    }
    return null;
  }

  /// Detect horizontal half-opened tabletop posture (e.g. Foldable tent/laptop video mode)
  bool _isTabletopPosture(List<DisplayFeature> features, Size size) {
    for (final f in features) {
      final isHorizontal = f.bounds.width >= size.width * 0.7 &&
          f.bounds.top > 100 &&
          f.bounds.bottom < size.height - 100;
      if (isHorizontal && f.state == DisplayFeatureState.postureHalfOpened) {
        return true;
      }
    }
    return false;
  }

  void _cycleRightInspector() {
    final current = ref.read(rightInspectorTabProvider);
    const seq = ['info', 'notebook', 'ai', null];
    final idx = seq.indexOf(current);
    ref.read(rightInspectorTabProvider.notifier).state =
        seq[(idx + 1) % seq.length];
  }

  void _stepDocumentSelection(int delta) {
    final focus = FocusManager.instance.primaryFocus;
    if (focus?.context?.widget is EditableText) return;
    final items = ref.read(documentListProvider).items;
    if (items.isEmpty) return;
    final curId = ref.read(activeDocumentProvider).selectedId;
    final curIdx = items.indexWhere((d) => d.id == curId);
    final nextIdx = curIdx < 0 ? 0 : (curIdx + delta).clamp(0, items.length - 1);
    ref.read(activeDocumentProvider.notifier).selectDocument(items[nextIdx].id);
  }

  Future<void> _showCommandPalette() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => _CommandPaletteDialog(
        onAddUrl: _showSaveUrlDialog,
      ),
    );
  }

  Future<void> _showSaveUrlDialog() async {
    final ctrl = TextEditingController();
    final palette = ref.read(paletteProvider);
    bool saving = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => Dialog(
          backgroundColor: palette.surface,
          shape: RoundedCornerShapeBorder(palette.border),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Padding(
              padding: const EdgeInsets.all(22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(LucideIcons.plus, size: 18, color: palette.accent),
                      const SizedBox(width: 8),
                      Text(
                        '收录网页或视频链接',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: palette.textPrimary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  ShadInput(
                    controller: ctrl,
                    placeholder: const Text(
                        'https://... (支持微信公众号、博客、论文、YouTube、B站)'),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      ShadButton.outline(
                        onPressed: saving ? null : () => Navigator.pop(ctx),
                        child: const Text('取消'),
                      ),
                      const SizedBox(width: 10),
                      ShadButton(
                        onPressed: saving
                            ? null
                            : () async {
                                final url = ctrl.text.trim();
                                if (url.isEmpty) return;
                                setModalState(() => saving = true);
                                try {
                                  final task = ReaderQCoreBridge.instance
                                      .invokeStream('save_url', {'url': url});
                                  await task.result;
                                  ref
                                      .read(libraryRefreshTickProvider.notifier)
                                      .state++;
                                  if (ctx.mounted) Navigator.pop(ctx);
                                } catch (e) {
                                  setModalState(() => saving = false);
                                  if (ctx.mounted) {
                                    ScaffoldMessenger.of(ctx).showSnackBar(
                                      SnackBar(content: Text('保存失败: $e')),
                                    );
                                  }
                                }
                              },
                        child: Text(saving ? '正在收录...' : '保存到 Readwise'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
    final bootstrap = ref.watch(coreBootstrapProvider);
    final filter = ref.watch(workspaceFilterProvider);
    final activeDoc = ref.watch(activeDocumentProvider);
    final syncState = ref.watch(syncControllerProvider);
    final sidebarCollapsed = ref.watch(leftSidebarCollapsedProvider);
    final rightTab = ref.watch(rightInspectorTabProvider);
    final ttsCtrl = ref.watch(ttsControllerProvider);

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: palette.toSystemOverlayStyle(),
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyK, meta: true):
              _showCommandPalette,
          const SingleActivator(LogicalKeyboardKey.keyK, control: true):
              _showCommandPalette,
          const SingleActivator(LogicalKeyboardKey.keyN, meta: true):
              _showSaveUrlDialog,
          const SingleActivator(LogicalKeyboardKey.keyN, control: true):
              _showSaveUrlDialog,
          const SingleActivator(LogicalKeyboardKey.keyS,
                  meta: true, shift: true):
              () => ref.read(syncControllerProvider.notifier).startSync(),
          const SingleActivator(LogicalKeyboardKey.keyS,
                  control: true, shift: true):
              () => ref.read(syncControllerProvider.notifier).startSync(),
          const SingleActivator(LogicalKeyboardKey.keyL,
                  meta: true, shift: true):
              () => ref.read(settingsProvider.notifier).cycleTheme(),
          const SingleActivator(LogicalKeyboardKey.keyL,
                  control: true, shift: true):
              () => ref.read(settingsProvider.notifier).cycleTheme(),
          const SingleActivator(LogicalKeyboardKey.bracketLeft): () => ref
              .read(leftSidebarCollapsedProvider.notifier)
              .update((v) => !v),
          const SingleActivator(LogicalKeyboardKey.bracketRight):
              _cycleRightInspector,
          const SingleActivator(LogicalKeyboardKey.backslash): () =>
              ref.read(settingsProvider.notifier).toggleDocListMode(),
          const SingleActivator(LogicalKeyboardKey.keyJ): () =>
              _stepDocumentSelection(1),
          const SingleActivator(LogicalKeyboardKey.keyK): () =>
              _stepDocumentSelection(-1),
        },
        child: Focus(
          autofocus: true,
          child: bootstrap.when(
            loading: () => Scaffold(
              backgroundColor: palette.background,
              body: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(color: palette.accent),
                    const SizedBox(height: 16),
                    Text(
                      '正在唤醒 ReaderQ Rust 10万级存储内核...',
                      style: TextStyle(color: palette.textSecondary),
                    ),
                  ],
                ),
              ),
            ),
            error: (err, _) => Scaffold(
              backgroundColor: palette.background,
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    '内核初始化异常: $err',
                    style: TextStyle(color: palette.danger),
                  ),
                ),
              ),
            ),
            data: (_) => _buildAdaptiveBody(
              context: context,
              palette: palette,
              filter: filter,
              activeDoc: activeDoc,
              syncState: syncState,
              sidebarCollapsed: sidebarCollapsed,
              rightTab: rightTab,
              ttsCtrl: ttsCtrl,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAdaptiveBody({
    required BuildContext context,
    required ReaderPalette palette,
    required WorkspaceFilter filter,
    required ActiveDocumentState activeDoc,
    required SyncProgressState syncState,
    required bool sidebarCollapsed,
    required String? rightTab,
    required TtsAudiobookController ttsCtrl,
  }) {
    final mq = MediaQuery.of(context);
    final size = mq.size;
    final features = mq.displayFeatures;
    final verticalHinge = _findVerticalHinge(features, size);
    final isTabletop = _isTabletopPosture(features, size);
    final isCompactPhone = size.width < 600 && verticalHinge == null;

    // Preserve exact origin tab on back navigation (fixes old Android Back -> desktop exit bug!)
    return PopScope(
      canPop: activeDoc.selectedId == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && activeDoc.selectedId != null) {
          ref.read(activeDocumentProvider.notifier).selectDocument(null);
        }
      },
      child: Scaffold(
        backgroundColor: palette.background,
        bottomNavigationBar: isCompactPhone && activeDoc.selectedId == null
            ? _CompactCapsuleBottomBar(
                palette: palette,
                currentTab: filter.navTab,
                onSelectTab: (tab) {
                  ref.read(workspaceFilterProvider.notifier).update(
                        (s) => s.copyWith(navTab: tab),
                      );
                },
              )
            : null,
        body: Stack(
          children: [
            Positioned.fill(
              child: isCompactPhone
                  ? _buildCompactPhoneStack(
                      palette, filter, activeDoc, isTabletop)
                  : verticalHinge != null
                      ? _buildFoldableHingeSplitLayout(
                          palette: palette,
                          filter: filter,
                          activeDoc: activeDoc,
                          hinge: verticalHinge,
                          isTabletop: isTabletop,
                        )
                      : _buildDesktopAndTabletWorkspace(
                          palette: palette,
                          filter: filter,
                          activeDoc: activeDoc,
                          sidebarCollapsed: sidebarCollapsed,
                          rightTab: rightTab,
                          isTabletop: isTabletop,
                          screenWidth: size.width,
                        ),
            ),

            // Top Sync Banner (non-intrusive floating pill)
            if (syncState.isSyncing)
              Positioned(
                top: mq.padding.top + (_isMacOS ? 34 : 10),
                right: 16,
                child: _SyncFloatingPill(
                  palette: palette,
                  syncState: syncState,
                  onCancel: () =>
                      ref.read(syncControllerProvider.notifier).cancelSync(),
                ),
              ),

            // Global Floating TTS Audiobook Mini-Player
            Positioned(
              left: 16,
              right: 16,
              bottom: mq.padding.bottom + 12,
              child: ValueListenableBuilder<TtsPlaybackState>(
                valueListenable: ttsCtrl,
                builder: (ctx, ttsState, _) {
                  if (!ttsState.isActive) return const SizedBox.shrink();
                  return Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 520),
                      child: _FloatingTtsMiniBar(
                        palette: palette,
                        state: ttsState,
                        controller: ttsCtrl,
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 1. iPhone & OPPO ColorOS Slab Phone (`< 600dp`): Full SafeArea + Single-Pane Stack
  Widget _buildCompactPhoneStack(
    ReaderPalette palette,
    WorkspaceFilter filter,
    ActiveDocumentState activeDoc,
    bool isTabletop,
  ) {
    if (activeDoc.selectedId != null) {
      return SafeArea(
        bottom: false,
        child: NativeReadingPane(
          isFoldableTabletop: isTabletop,
          onBack: () =>
              ref.read(activeDocumentProvider.notifier).selectDocument(null),
        ),
      );
    }

    return SafeArea(
      bottom: false,
      child: switch (filter.navTab) {
        'home' => HomeFeedView(
            onOpenDocument: (d) =>
                ref.read(activeDocumentProvider.notifier).selectDocument(d.id),
          ),
        'library' => DocumentListPane(
            onDocumentSelected: (d) =>
                ref.read(activeDocumentProvider.notifier).selectDocument(d.id),
          ),
        'zen' => ZenReadView(
            onOpenDocument: (d) =>
                ref.read(activeDocumentProvider.notifier).selectDocument(d.id),
          ),
        'review' => DailyReviewView(
            onJumpToDocument: (docId, offset) {
              ref
                  .read(activeDocumentProvider.notifier)
                  .selectDocument(docId, jumpToOffset: offset);
            },
          ),
        'highlights' => const InspectorPanels(initialTab: 'notebook'),
        'settings' => const SettingsView(),
        _ => HomeFeedView(
            onOpenDocument: (d) =>
                ref.read(activeDocumentProvider.notifier).selectDocument(d.id),
          ),
      },
    );
  }

  /// 2. Foldable Inner Screen & Dual-Screen Duo: Exact Physical Hinge Alignment!
  /// Left screen (`0 .. hinge.bounds.left`) = Rail + List/Deck; Right screen (`hinge.bounds.right .. width`) = Reader!
  Widget _buildFoldableHingeSplitLayout({
    required ReaderPalette palette,
    required WorkspaceFilter filter,
    required ActiveDocumentState activeDoc,
    required DisplayFeature hinge,
    required bool isTabletop,
  }) {
    final leftWidth = hinge.bounds.left;
    final hingeGap = hinge.bounds.width.clamp(1.0, 48.0);

    return SafeArea(
      child: Row(
        children: [
          SizedBox(
            width: leftWidth,
            child: Row(
              children: [
                _SideNavigationRail(
                  palette: palette,
                  currentTab: filter.navTab,
                  isMacOS: false,
                  onSelectTab: (tab) {
                    ref.read(workspaceFilterProvider.notifier).update(
                          (s) => s.copyWith(navTab: tab),
                        );
                  },
                  onAddUrl: _showSaveUrlDialog,
                  onCommandPalette: _showCommandPalette,
                ),
                VerticalDivider(width: 1, thickness: 1, color: palette.border),
                Expanded(
                  child: switch (filter.navTab) {
                    'home' => HomeFeedView(
                        onOpenDocument: (d) => ref
                            .read(activeDocumentProvider.notifier)
                            .selectDocument(d.id),
                      ),
                    'zen' => ZenReadView(
                        onOpenDocument: (d) => ref
                            .read(activeDocumentProvider.notifier)
                            .selectDocument(d.id),
                      ),
                    'review' => DailyReviewView(
                        onJumpToDocument: (docId, offset) => ref
                            .read(activeDocumentProvider.notifier)
                            .selectDocument(docId, jumpToOffset: offset),
                      ),
                    'settings' => const SettingsView(),
                    'highlights' =>
                      const InspectorPanels(initialTab: 'notebook'),
                    _ => DocumentListPane(
                        onDocumentSelected: (d) => ref
                            .read(activeDocumentProvider.notifier)
                            .selectDocument(d.id),
                      ),
                  },
                ),
              ],
            ),
          ),
          // Physical hinge / crease exclusion zone — zero UI elements straddle the fold!
          Container(
            width: hingeGap,
            color: palette.sidebarBg,
          ),
          Expanded(
            child: NativeReadingPane(isFoldableTabletop: isTabletop),
          ),
        ],
      ),
    );
  }

  /// 3. iPad, macOS & Windows PC (`>= 600dp`): Linear / Readwise Reader Multi-Pane Resizable Workspace
  Widget _buildDesktopAndTabletWorkspace({
    required ReaderPalette palette,
    required WorkspaceFilter filter,
    required ActiveDocumentState activeDoc,
    required bool sidebarCollapsed,
    required String? rightTab,
    required bool isTabletop,
    required double screenWidth,
  }) {
    final isFullStageTab = filter.navTab == 'zen' ||
        filter.navTab == 'review' ||
        filter.navTab == 'settings' ||
        (filter.navTab == 'home' && activeDoc.selectedId == null);

    return SafeArea(
      top: !_isMacOS,
      child: Row(
        children: [
          if (!sidebarCollapsed) ...[
            _SideNavigationRail(
              palette: palette,
              currentTab: filter.navTab,
              isMacOS: _isMacOS,
              onSelectTab: (tab) {
                ref.read(workspaceFilterProvider.notifier).update(
                      (s) => s.copyWith(navTab: tab),
                    );
                if (tab == 'home') {
                  ref
                      .read(activeDocumentProvider.notifier)
                      .selectDocument(null);
                }
              },
              onAddUrl: _showSaveUrlDialog,
              onCommandPalette: _showCommandPalette,
            ),
            VerticalDivider(width: 1, thickness: 1, color: palette.border),
          ],

          // Resizable Document List Column (shown in Library or when reading inside Home)
          if (!sidebarCollapsed && !isFullStageTab && screenWidth >= 760) ...[
            SizedBox(
              width: _docListWidth.clamp(250.0, screenWidth * 0.42),
              child: DocumentListPane(
                onDocumentSelected: (d) => ref
                    .read(activeDocumentProvider.notifier)
                    .selectDocument(d.id),
              ),
            ),
            _PaneDragDivider(
              palette: palette,
              onDragDelta: (dx) {
                setState(() {
                  _docListWidth =
                      (_docListWidth + dx).clamp(250.0, screenWidth * 0.45);
                });
              },
            ),
          ],

          // Center Primary Stage (with macOS traffic-light safe bar when left rail is collapsed!)
          Expanded(
            child: Column(
              children: [
                if (sidebarCollapsed)
                  Container(
                    height: 44,
                    padding: EdgeInsets.only(
                      left: _isMacOS ? 78 : 12,
                      right: 12,
                    ),
                    decoration: BoxDecoration(
                      color: palette.sidebarBg,
                      border: Border(
                        bottom: BorderSide(color: palette.border),
                      ),
                    ),
                    child: Row(
                      children: [
                        IconButton(
                          tooltip: '展开左侧导航栏 ([)',
                          icon: Icon(LucideIcons.panelLeftOpen,
                              size: 17, color: palette.textSecondary),
                          onPressed: () => ref
                              .read(leftSidebarCollapsedProvider.notifier)
                              .state = false,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'ReaderQ',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: palette.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                Expanded(
                  child: switch (filter.navTab) {
                    'zen' => activeDoc.selectedId != null
                        ? NativeReadingPane(
                            isFoldableTabletop: isTabletop,
                            onBack: () => ref
                                .read(activeDocumentProvider.notifier)
                                .selectDocument(null),
                          )
                        : ZenReadView(
                            onOpenDocument: (d) => ref
                                .read(activeDocumentProvider.notifier)
                                .selectDocument(d.id),
                          ),
                    'review' => activeDoc.selectedId != null
                        ? NativeReadingPane(
                            isFoldableTabletop: isTabletop,
                            onBack: () => ref
                                .read(activeDocumentProvider.notifier)
                                .selectDocument(null),
                          )
                        : DailyReviewView(
                            onJumpToDocument: (docId, offset) => ref
                                .read(activeDocumentProvider.notifier)
                                .selectDocument(docId, jumpToOffset: offset),
                          ),
                    'settings' => const SettingsView(),
                    'highlights' =>
                      const InspectorPanels(initialTab: 'notebook'),
                    'home' => activeDoc.selectedId != null
                        ? NativeReadingPane(
                            isFoldableTabletop: isTabletop,
                            onBack: () => ref
                                .read(activeDocumentProvider.notifier)
                                .selectDocument(null),
                          )
                        : HomeFeedView(
                            onOpenDocument: (d) => ref
                                .read(activeDocumentProvider.notifier)
                                .selectDocument(d.id),
                          ),
                    _ => screenWidth < 760 && activeDoc.selectedId == null
                        ? DocumentListPane(
                            onDocumentSelected: (d) => ref
                                .read(activeDocumentProvider.notifier)
                                .selectDocument(d.id),
                          )
                        : NativeReadingPane(
                            isFoldableTabletop: isTabletop,
                            onBack: screenWidth < 760
                                ? () => ref
                                    .read(activeDocumentProvider.notifier)
                                    .selectDocument(null)
                                : null,
                          ),
                  },
                ),
              ],
            ),
          ),

          // Right Resizable Inspector Pane (`文章信息` / `划线笔记` / `GhostReader AI`)
          if (rightTab != null && screenWidth >= 980) ...[
            _PaneDragDivider(
              palette: palette,
              onDragDelta: (dx) {
                setState(() {
                  _rightPaneWidth =
                      (_rightPaneWidth - dx).clamp(280.0, screenWidth * 0.40);
                });
              },
            ),
            SizedBox(
              width: _rightPaneWidth,
              child: InspectorPanels(initialTab: rightTab),
            ),
          ],
        ],
      ),
    );
  }
}

class RoundedCornerShapeBorder extends RoundedRectangleBorder {
  RoundedCornerShapeBorder(Color borderColor)
      : super(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: borderColor),
        );
}

class _PaneDragDivider extends StatelessWidget {
  final ReaderPalette palette;
  final ValueChanged<double> onDragDelta;

  const _PaneDragDivider({
    required this.palette,
    required this.onDragDelta,
  });

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragUpdate: (d) => onDragDelta(d.delta.dx),
        child: Container(
          width: 7,
          alignment: Alignment.center,
          child: Container(
            width: 1,
            color: palette.border,
          ),
        ),
      ),
    );
  }
}

/// Sleek Linear-style vertical rail (never overflows, traffic-light safe on macOS)
class _SideNavigationRail extends ConsumerWidget {
  final ReaderPalette palette;
  final String currentTab;
  final bool isMacOS;
  final ValueChanged<String> onSelectTab;
  final VoidCallback onAddUrl;
  final VoidCallback onCommandPalette;

  const _SideNavigationRail({
    required this.palette,
    required this.currentTab,
    required this.isMacOS,
    required this.onSelectTab,
    required this.onAddUrl,
    required this.onCommandPalette,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = const [
      ('home', '首页', LucideIcons.compass),
      ('library', '文库', LucideIcons.inbox),
      ('zen', '禅读', LucideIcons.sparkles),
      ('review', '回顾', LucideIcons.flame),
      ('highlights', '笔记', LucideIcons.bookOpenCheck),
      ('settings', '设置', LucideIcons.settings),
    ];

    return Container(
      width: 68,
      color: palette.sidebarBg,
      padding: EdgeInsets.only(top: isMacOS ? 38 : 12, bottom: 12),
      child: Column(
        children: [
          Tooltip(
            message: '命令面板 (⌘K)',
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: onCommandPalette,
              child: Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: palette.accent,
                  borderRadius: BorderRadius.circular(10),
                ),
                alignment: Alignment.center,
                child: Text(
                  'Q',
                  style: TextStyle(
                    color: palette.onAccent,
                    fontWeight: FontWeight.w800,
                    fontSize: 18,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          IconButton(
            tooltip: '收录新链接 (⌘N)',
            onPressed: onAddUrl,
            icon: Icon(LucideIcons.plus, size: 18, color: palette.textPrimary),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              children: [
                for (final (id, label, icon) in items)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () => onSelectTab(id),
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        decoration: BoxDecoration(
                          color: currentTab == id
                              ? palette.accentSoft
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              icon,
                              size: 19,
                              color: currentTab == id
                                  ? palette.accent
                                  : palette.textSecondary,
                            ),
                            const SizedBox(height: 3),
                            Text(
                              label,
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: currentTab == id
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: currentTab == id
                                    ? palette.accent
                                    : palette.textMuted,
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
          IconButton(
            tooltip: '同步 Readwise (⌘⇧S)',
            onPressed: () =>
                ref.read(syncControllerProvider.notifier).startSync(),
            icon: Icon(LucideIcons.refreshCw,
                size: 17, color: palette.textSecondary),
          ),
          IconButton(
            tooltip: '切换阅读主题 (⌘⇧L)',
            onPressed: () => ref.read(settingsProvider.notifier).cycleTheme(),
            icon: Icon(
              palette.isDark ? LucideIcons.sun : LucideIcons.moon,
              size: 17,
              color: palette.textSecondary,
            ),
          ),
          IconButton(
            tooltip: '收起侧栏 ([)',
            onPressed: () =>
                ref.read(leftSidebarCollapsedProvider.notifier).state = true,
            icon: Icon(LucideIcons.panelLeftClose,
                size: 17, color: palette.textMuted),
          ),
        ],
      ),
    );
  }
}

/// 5-Tab Clean Capsule Bottom Bar for iPhone & OPPO ColorOS Slab Phone (replaces cramped 7-icon bar!)
class _CompactCapsuleBottomBar extends StatelessWidget {
  final ReaderPalette palette;
  final String currentTab;
  final ValueChanged<String> onSelectTab;

  const _CompactCapsuleBottomBar({
    required this.palette,
    required this.currentTab,
    required this.onSelectTab,
  });

  @override
  Widget build(BuildContext context) {
    const tabs = [
      ('home', '首页', LucideIcons.compass),
      ('library', '文库', LucideIcons.inbox),
      ('zen', '禅读', LucideIcons.sparkles),
      ('review', '回顾', LucideIcons.flame),
      ('settings', '设置', LucideIcons.settings),
    ];

    return Container(
      decoration: BoxDecoration(
        color: palette.surface,
        border: Border(top: BorderSide(color: palette.border)),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 58,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              for (final (id, label, icon) in tabs)
                Expanded(
                  child: InkWell(
                    onTap: () => onSelectTab(id),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 4),
                          decoration: BoxDecoration(
                            color: currentTab == id
                                ? palette.accentSoft
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Icon(
                            icon,
                            size: 19,
                            color: currentTab == id
                                ? palette.accent
                                : palette.textMuted,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          label,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: currentTab == id
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: currentTab == id
                                ? palette.accent
                                : palette.textMuted,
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
    );
  }
}

class _SyncFloatingPill extends StatelessWidget {
  final ReaderPalette palette;
  final SyncProgressState syncState;
  final VoidCallback onCancel;

  const _SyncFloatingPill({
    required this.palette,
    required this.syncState,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final phaseLabel = switch (syncState.phase) {
      'outbox' => '正在推送离线变更',
      'documents' => '同步文章 ${syncState.fetched}/${syncState.total}',
      'highlights' => '同步高亮 ${syncState.fetched}/${syncState.total}',
      'prefetch' => '预缓存收件箱 ${syncState.fetched}/${syncState.total}',
      _ => '正在同步 Readwise...',
    };
    return Material(
      color: palette.surfaceElevated,
      elevation: 4,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: palette.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(
                  strokeWidth: 2, color: palette.accent),
            ),
            const SizedBox(width: 10),
            Text(
              phaseLabel,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: palette.textPrimary,
              ),
            ),
            const SizedBox(width: 8),
            InkWell(
              onTap: onCancel,
              child: Icon(LucideIcons.x, size: 14, color: palette.textMuted),
            ),
          ],
        ),
      ),
    );
  }
}

class _FloatingTtsMiniBar extends StatelessWidget {
  final ReaderPalette palette;
  final TtsPlaybackState state;
  final TtsAudiobookController controller;

  const _FloatingTtsMiniBar({
    required this.palette,
    required this.state,
    required this.controller,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: palette.surfaceElevated,
      elevation: 8,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: palette.border),
        ),
        child: Row(
          children: [
            Icon(LucideIcons.volume2, size: 18, color: palette.accent),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    state.documentTitle ?? '正在朗读',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: palette.textPrimary,
                    ),
                  ),
                  Text(
                    '段落 ${state.currentBlockIndex + 1} / ${state.totalBlocks}',
                    style: TextStyle(fontSize: 11, color: palette.textMuted),
                  ),
                ],
              ),
            ),
            TextButton(
              onPressed: () {
                const speeds = [1.0, 1.25, 1.5, 1.75, 2.0, 0.85];
                final next =
                    speeds[(speeds.indexOf(state.speed) + 1) % speeds.length];
                controller.setSpeed(next);
              },
              child: Text(
                '${state.speed}x',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: palette.accent,
                ),
              ),
            ),
            IconButton(
              icon: Icon(LucideIcons.chevronLeft,
                  size: 18, color: palette.textPrimary),
              onPressed: () => controller.skipDelta(-1),
            ),
            IconButton(
              icon: Icon(
                state.isPlaying ? LucideIcons.pause : LucideIcons.play,
                size: 18,
                color: palette.accent,
              ),
              onPressed: controller.togglePauseResume,
            ),
            IconButton(
              icon: Icon(LucideIcons.chevronRight,
                  size: 18, color: palette.textPrimary),
              onPressed: () => controller.skipDelta(1),
            ),
            IconButton(
              icon: Icon(LucideIcons.x, size: 16, color: palette.textMuted),
              onPressed: controller.stop,
            ),
          ],
        ),
      ),
    );
  }
}

class _CommandPaletteDialog extends ConsumerStatefulWidget {
  final VoidCallback onAddUrl;
  const _CommandPaletteDialog({required this.onAddUrl});

  @override
  ConsumerState<_CommandPaletteDialog> createState() =>
      _CommandPaletteDialogState();
}

class _CommandPaletteDialogState extends ConsumerState<_CommandPaletteDialog> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
    final isMac = !kIsWeb && Platform.isMacOS;
    final modKey = isMac ? '⌘' : 'Ctrl+';

    final actions = <(String, String, IconData, VoidCallback)>[
      (
        '收录新网页或视频 URL',
        '${modKey}N',
        LucideIcons.plus,
        () {
          Navigator.pop(context);
          widget.onAddUrl();
        }
      ),
      (
        '立即增量同步 Readwise 10万级文库',
        '$modKey⇧S',
        LucideIcons.refreshCw,
        () {
          Navigator.pop(context);
          ref.read(syncControllerProvider.notifier).startSync();
        }
      ),
      (
        '开启禅阅读 3D 星芒抽卡',
        'Zen',
        LucideIcons.sparkles,
        () {
          Navigator.pop(context);
          ref
              .read(workspaceFilterProvider.notifier)
              .update((s) => s.copyWith(navTab: 'zen'));
        }
      ),
      (
        '进入 FSRS 每日记忆回顾',
        'Review',
        LucideIcons.flame,
        () {
          Navigator.pop(context);
          ref
              .read(workspaceFilterProvider.notifier)
              .update((s) => s.copyWith(navTab: 'review'));
        }
      ),
      (
        '切换四大阅读主题 (明亮 / 暗黑 / 羊皮纸 / 禅意)',
        '$modKey⇧L',
        LucideIcons.sun,
        () {
          Navigator.pop(context);
          ref.read(settingsProvider.notifier).cycleTheme();
        }
      ),
      (
        '切换文章列表紧凑/卡片视图',
        r'\',
        LucideIcons.layers,
        () {
          Navigator.pop(context);
          ref.read(settingsProvider.notifier).toggleDocListMode();
        }
      ),
      (
        '打开系统设置与六端 OSS 加密保险箱',
        'Settings',
        LucideIcons.settings,
        () {
          Navigator.pop(context);
          ref
              .read(workspaceFilterProvider.notifier)
              .update((s) => s.copyWith(navTab: 'settings'));
        }
      ),
    ].where((a) {
      if (_query.trim().isEmpty) return true;
      return a.$1.toLowerCase().contains(_query.toLowerCase());
    }).toList();

    return Dialog(
      backgroundColor: palette.surface,
      shape: RoundedCornerShapeBorder(palette.border),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 540, maxHeight: 440),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(14),
              child: ShadInput(
                placeholder: const Text('输入指令或快速跳转...'),
                onChanged: (v) => setState(() => _query = v),
              ),
            ),
            Divider(height: 1, color: palette.border),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: actions.length,
                itemBuilder: (ctx, i) {
                  final (label, shortcut, icon, fn) = actions[i];
                  return ListTile(
                    leading: Icon(icon, size: 17, color: palette.accent),
                    title: Text(
                      label,
                      style: TextStyle(
                        fontSize: 13.5,
                        color: palette.textPrimary,
                      ),
                    ),
                    trailing: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: palette.surfaceElevated,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: palette.border),
                      ),
                      child: Text(
                        shortcut,
                        style: TextStyle(
                          fontSize: 11,
                          color: palette.textMuted,
                        ),
                      ),
                    ),
                    onTap: fn,
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
