import 'dart:async';
import 'dart:io';
import 'dart:ui'
    show DisplayFeature, DisplayFeatureState, DisplayFeatureType, ImageFilter;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:readerq_ffi/readerq_ffi.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../../models/reader_models.dart';
import '../../services/ios_duo_shell_service.dart';
import '../../services/ios_widget_bridge_service.dart';
import '../../services/reader_haptics.dart';
import '../../services/tts_audiobook_service.dart';
import '../../state/app_providers.dart';
import '../../theme/reader_theme.dart';
import '../agent/unified_agent_hub.dart';
import '../common/masterpiece_glass.dart';
import '../common/pane_split_handle.dart';
import '../feeds/rss_feeds_view.dart';
import '../home/home_feed_view.dart';
import '../library/document_list_pane.dart';
import '../reader/duo_article_companion_cover.dart';
import '../reader/inspector_panels.dart';
import '../reader/native_reading_pane.dart';
import '../reader/reading_companion_list.dart';
import '../reader/reading_more_grid_sheet.dart';
import '../reader/unified_reading_paper.dart';
import '../settings/settings_view.dart';
import '../video/video_studio_pane.dart';
import '../zen/zen_read_view.dart';

class _WorkspaceBackSnapshot {
  final String navTab;
  final String? docId;
  final String viewMode;
  final bool leftPageCollapsed;

  const _WorkspaceBackSnapshot({
    required this.navTab,
    required this.docId,
    required this.viewMode,
    required this.leftPageCollapsed,
  });
}

int _colorToArgb32(Color c) {
  final a = (c.a * 255.0).round() & 0xff;
  final r = (c.r * 255.0).round() & 0xff;
  final g = (c.g * 255.0).round() & 0xff;
  final b = (c.b * 255.0).round() & 0xff;
  return (a << 24) | (r << 16) | (g << 8) | b;
}

class AdaptiveWorkspaceShell extends ConsumerStatefulWidget {
  const AdaptiveWorkspaceShell({super.key});

  @override
  ConsumerState<AdaptiveWorkspaceShell> createState() =>
      _AdaptiveWorkspaceShellState();
}

class _AdaptiveWorkspaceShellState
    extends ConsumerState<AdaptiveWorkspaceShell> {
  double? _docListWidth;
  double _rightPaneWidth = 350.0;
  double? _liveUnfoldedReaderRatio;
  double _halfFoldedSessionDelta = 0.0;
  bool _lastObservedHalfFolded = false;

  /// Preserves live scroll position, AST state, Zen deck & RSS Feeds workspace across iPhone duo fold/unfold & 2-page transitions!
  final GlobalKey _sharedDuoReaderKey = GlobalKey();
  final GlobalKey _sharedDuoHomeKey = GlobalKey();
  final GlobalKey _sharedDuoLibraryKey = GlobalKey();
  final GlobalKey _sharedDuoZenKey = GlobalKey();
  final GlobalKey _sharedDuoFeedsKey = GlobalKey();
  StreamSubscription<DuoNativeCommand>? _duoCommandSub;
  AppLifecycleListener? _lifecycleListener;
  bool _didInitialDeltaSync = false;
  bool _didBootWidgetAndDeepLink = false;
  final List<_WorkspaceBackSnapshot> _backHistoryStack =
      <_WorkspaceBackSnapshot>[];

  bool get _isMacOS => !kIsWeb && Platform.isMacOS;

  @override
  void initState() {
    super.initState();
    IosDuoShellService.instance.initialize();
    _duoCommandSub =
        IosDuoShellService.instance.commands.listen(_handleDuoNativeCommand);
    _reportClientRuntimeState(isForeground: true);
    _lifecycleListener = AppLifecycleListener(
      onResume: () {
        _reportClientRuntimeState(isForeground: true);
        if (ReaderQCoreBridge.instance.isInitialized) {
          unawaited(IosDuoShellService.instance.consumePendingDeepLink());
        }
        unawaited(_runSilentRealtimeSync());
      },
      onInactive: () {
        _reportClientRuntimeState(isForeground: false);
        unawaited(RealtimeSyncCoordinator.instance.flushOutboxNow());
        unawaited(IosWidgetBridgeService.instance.refreshNow());
      },
      onPause: () {
        _reportClientRuntimeState(isForeground: false);
        unawaited(RealtimeSyncCoordinator.instance.flushOutboxNow());
        unawaited(IosWidgetBridgeService.instance.refreshNow());
      },
    );
  }

  void _reportClientRuntimeState({required bool isForeground}) {
    if (!ReaderQCoreBridge.instance.isInitialized || kIsWeb) return;
    try {
      final platform = Platform.isMacOS
          ? 'macos'
          : Platform.isWindows
              ? 'windows'
              : Platform.isIOS
                  ? 'ios'
                  : Platform.isAndroid
                      ? 'android'
                      : Platform.operatingSystem;
      final deviceLabel = Platform.isMacOS
          ? 'Mac'
          : Platform.isWindows
              ? 'Windows'
              : Platform.isIOS
                  ? 'iPhone'
                  : Platform.isAndroid
                      ? 'Android'
                      : Platform.operatingSystem;
      unawaited(
        ReaderQCoreBridge.instance.call('set_client_runtime_state', {
          'is_foreground': isForeground,
          'platform': platform,
          'device_name': deviceLabel,
        }).catchError((_) => null),
      );
    } catch (_) {}
  }

  @override
  void dispose() {
    _lifecycleListener?.dispose();
    _duoCommandSub?.cancel();
    super.dispose();
  }

  Future<void> _runSilentRealtimeSync() async {
    if (!mounted || !ReaderQCoreBridge.instance.isInitialized) return;
    if (ref.read(syncControllerProvider).isSyncing) {
      await RealtimeSyncCoordinator.instance.flushOutboxNow();
      return;
    }
    final updated = await RealtimeSyncCoordinator.instance.syncRealtimeDelta();
    if (!mounted) return;
    if (updated > 0) {
      ref.read(syncStatusRefreshTickProvider.notifier).state++;
      ref.read(libraryRefreshTickProvider.notifier).state++;
      unawaited(
        ref.read(activeDocumentProvider.notifier).reloadActiveMetaSilently(),
      );
    }
    if (mounted && !ref.read(syncControllerProvider).isSyncing) {
      unawaited(
        ref
            .read(syncControllerProvider.notifier)
            .ensureEnabledOfflineBucketsIfNeeded(),
      );
    }
  }

  void _dismissAnyModalRoutes() {
    final rootNav = Navigator.maybeOf(context, rootNavigator: true);
    if (rootNav != null && rootNav.canPop()) {
      rootNav.popUntil((route) => route.isFirst);
    }
    final localNav = Navigator.maybeOf(context);
    if (localNav != null && localNav != rootNav && localNav.canPop()) {
      localNav.popUntil((route) => route.isFirst);
    }
  }

  void _recordBackSnapshotBeforeTabSwitch({
    required String prevTab,
    required String nextTab,
    required String? prevDocId,
  }) {
    if (prevTab == nextTab && prevDocId == null) return;
    // Save return snapshot whenever stepping away from an open article OR jumping into Settings!
    if (prevDocId == null && nextTab != 'settings') return;

    final snap = _WorkspaceBackSnapshot(
      navTab: prevTab,
      docId: prevDocId,
      viewMode: ref.read(duoReaderViewModeProvider),
      leftPageCollapsed: ref.read(duoLeftPageCollapsedProvider),
    );
    if (_backHistoryStack.isNotEmpty) {
      final top = _backHistoryStack.last;
      if (top.navTab == snap.navTab && top.docId == snap.docId) {
        return;
      }
    }
    setState(() {
      _backHistoryStack.add(snap);
      if (_backHistoryStack.length > 10) {
        _backHistoryStack.removeAt(0);
      }
    });
  }

  void _pruneBackSnapshotsForDoc(String docId) {
    if (_backHistoryStack.any((e) => e.docId == docId)) {
      setState(() {
        _backHistoryStack.removeWhere((e) => e.docId == docId);
      });
    }
  }

  bool _computeCanStepBack({
    required ActiveDocumentState activeDoc,
    required WorkspaceFilter filter,
    required String? rightTab,
    required String duoViewMode,
    required bool duoPickerMode,
    required bool isVideoFullscreen,
    required bool isMoreSheetOpen,
    required int modalDepth,
    required String rssCompactMode,
    required bool isSplitDualScreen,
  }) {
    if (modalDepth > 0 || isMoreSheetOpen) return true;
    if (activeDoc.selectedId != null) {
      if (isVideoFullscreen ||
          duoPickerMode ||
          rightTab != null ||
          duoViewMode != 'reader') {
        return true;
      }
      return !isSplitDualScreen;
    }
    if (!isSplitDualScreen &&
        filter.navTab == 'feeds' &&
        rssCompactMode == 'stream') {
      return true;
    }
    if (!isSplitDualScreen &&
        filter.navTab == 'settings' &&
        ref.read(settingsCompactPaneModeProvider) == 'detail') {
      return true;
    }
    if (filter.navTab == 'home' &&
        ref.read(homeCompanionRetainedAfterTriageProvider)) {
      return true;
    }
    return _backHistoryStack.isNotEmpty;
  }

  /// Global 1-step-at-a-time LIFO back unwind across `iPhone duo` Right Vertical Bar `<`,
  /// mobile top-left `←`, and system back gesture (`PopScope`).
  /// NEVER clears open reading or settings state when closing a transient modal/sub-view!
  Future<bool> _handleStepBack() async {
    if (!mounted) return false;

    // 1. Pop ONLY the single topmost dialog / popover / sheet (e.g. More panel, Highlight dialog, Tag dialog)
    final rootNav = Navigator.maybeOf(context, rootNavigator: true);
    if (rootNav != null && rootNav.canPop()) {
      await rootNav.maybePop();
      return true;
    }
    final localNav = Navigator.maybeOf(context);
    if (localNav != null && localNav != rootNav && localNav.canPop()) {
      await localNav.maybePop();
      return true;
    }

    final activeDoc = ref.read(activeDocumentProvider);
    if (activeDoc.selectedId != null) {
      // 2. Exit Fullscreen Video Cinema back to inline video + transcript
      if (ref.read(duoVideoFullscreenProvider)) {
        ref.read(duoVideoFullscreenProvider.notifier).state = false;
        return true;
      }
      // 3. Exit Point-to-Point Highlight Picker mode
      if (ref.read(duoReaderPickerModeProvider)) {
        ref.read(duoReaderPickerModeProvider.notifier).state = false;
        return true;
      }
      // 4. Close AI Tutor / Notebook / Article Info panel back to article body
      if (ref.read(rightInspectorTabProvider) != null) {
        ref.read(rightInspectorTabProvider.notifier).state = null;
        return true;
      }
      // 5. Step back from Web / AI Blog view to pure Native Reader (`原文精读`)
      if (ref.read(duoReaderViewModeProvider) != 'reader') {
        ref.read(duoReaderViewModeProvider.notifier).state = 'reader';
        return true;
      }
      // 6. Base `原文精读`: exit article (or restore prior snapshot if any)
      await ref.read(activeDocumentProvider.notifier).selectDocument(null);
      return true;
    }

    // 7. On folded/compact RSS Feeds view, step back from `'stream'` to `'tree'` (Directory Tree)
    final duoState = ref.read(duoShellStateProvider);
    final isSplit =
        duoState.isUnfolded || MediaQuery.sizeOf(context).width >= 600.0;
    final curFilter = ref.read(workspaceFilterProvider);
    if (!isSplit &&
        curFilter.navTab == 'feeds' &&
        ref.read(rssCompactPaneModeProvider) == 'stream') {
      ref.read(rssCompactPaneModeProvider.notifier).state = 'tree';
      return true;
    }
    if (!isSplit &&
        curFilter.navTab == 'settings' &&
        ref.read(settingsCompactPaneModeProvider) == 'detail') {
      ref.read(settingsCompactPaneModeProvider.notifier).state = 'tree';
      return true;
    }

    // 7b. If staying on `home` post-archive companion split, step back smoothly to `HomeFeedView` gallery
    if (curFilter.navTab == 'home' &&
        ref.read(homeCompanionRetainedAfterTriageProvider)) {
      ref.read(homeCompanionRetainedAfterTriageProvider.notifier).state = false;
      return true;
    }

    // 8. Restore previous workspace / open article snapshot (e.g. stepping back from `设置` to the open article!)
    if (_backHistoryStack.isNotEmpty) {
      late final _WorkspaceBackSnapshot snap;
      setState(() {
        snap = _backHistoryStack.removeLast();
      });
      ref
          .read(workspaceFilterProvider.notifier)
          .update((s) => s.copyWith(navTab: snap.navTab));
      ref.read(duoLeftPageCollapsedProvider.notifier).state =
          snap.leftPageCollapsed;
      ref.read(duoReaderViewModeProvider.notifier).state = snap.viewMode;
      if (snap.docId != null) {
        await ref
            .read(activeDocumentProvider.notifier)
            .selectDocument(snap.docId);
      }
      return true;
    }

    return false;
  }

  void _handleDuoNativeCommand(DuoNativeCommand cmd) {
    if (!mounted) return;
    final duoState = ref.read(duoShellStateProvider);

    switch (cmd.action) {
      case 'open_doc':
        _dismissAnyModalRoutes();
        final docId = (cmd.payload['id'] ?? '').toString().trim();
        if (docId.startsWith('sample_')) {
          ref
              .read(workspaceFilterProvider.notifier)
              .update((s) => s.copyWith(navTab: 'home'));
          ref.read(activeDocumentProvider.notifier).selectDocument(null);
          break;
        }
        if (docId.isNotEmpty) {
          final curTab = ref.read(workspaceFilterProvider).navTab;
          if (curTab == 'settings' || curTab == 'highlights') {
            ref.read(workspaceFilterProvider.notifier).update(
                  (s) => s.copyWith(
                    navTab: duoState.isUnfolded ? 'library' : 'home',
                  ),
                );
          }
          ref.read(rightInspectorTabProvider.notifier).state = null;
          ref.read(duoLeftPageCollapsedProvider.notifier).state = false;
          ref.read(duoCompanionModeProvider.notifier).state = 'cover';
          ref.read(duoVideoFullscreenProvider.notifier).state = false;
          final requestedView =
              (cmd.payload['view'] ?? '').toString().trim().toLowerCase();
          if (requestedView == 'blog' ||
              requestedView == 'reader' ||
              requestedView == 'web') {
            ref.read(duoReaderViewModeProvider.notifier).state = requestedView;
          }
          final rawSeed = cmd.payload['seed_meta'];
          final Map<String, dynamic>? seedMeta = rawSeed is Map
              ? Map<String, dynamic>.from(rawSeed)
              : null;
          unawaited(
            ref
                .read(activeDocumentProvider.notifier)
                .selectDocument(docId, seedMeta: seedMeta),
          );
        }
        break;

      case 'select_tab':
        // Always dismiss any floating dialog/sheet/overlay first so the 5 main tabs ALWAYS respond immediately!
        _dismissAnyModalRoutes();
        final rawTab = (cmd.payload['tab'] ?? 'home').toString();
        final tab = rawTab == 'feed' ? 'feeds' : rawTab;
        final prevTab = ref.read(workspaceFilterProvider).navTab;
        final prevDocId = ref.read(activeDocumentProvider).selectedId;
        _recordBackSnapshotBeforeTabSwitch(
          prevTab: prevTab,
          nextTab: tab,
          prevDocId: prevDocId,
        );
        ref.read(workspaceFilterProvider.notifier).update(
              (s) => s.copyWith(
                navTab: tab,
                location:
                    (tab == 'home' && s.location == 'feed') ? 'all' : s.location,
              ),
            );
        ref.read(rightInspectorTabProvider.notifier).state = null;
        ref.read(duoLeftPageCollapsedProvider.notifier).state = false;
        ref.read(homeCompanionRetainedAfterTriageProvider.notifier).state = false;

        if (!duoState.isUnfolded) {
          // On outer cover screen, tapping a main tab jumps straight to that tab's root view.
          ref.read(activeDocumentProvider.notifier).selectDocument(null);
        } else if (tab == 'home' ||
            tab == 'zen' ||
            tab == 'feeds' ||
            tab == 'settings') {
          // Tapping any main tab leaves current article and switches the entire inner screen to that tab.
          ref.read(activeDocumentProvider.notifier).selectDocument(null);
        } else {
          // Switching to Library (`library`): if coming from another tab, clear old article first so left/right stay consistent.
          if (prevTab != 'library') {
            ref.read(activeDocumentProvider.notifier).selectDocument(null);
          }
        }
        break;

      case 'back':
        unawaited(_handleStepBack());
        break;

      case 'toggle_more_sheet':
        unawaited(
          toggleReadingMoreGridSheet(
            context: context,
            ref: ref,
            onOpenSaveUrlDialog: _showSaveUrlDialog,
          ),
        );
        break;

      case 'close_article':
        _dismissAnyModalRoutes();
        final closingId = ref.read(activeDocumentProvider).selectedId;
        if (closingId != null) {
          _pruneBackSnapshotsForDoc(closingId);
        }
        ref.read(rightInspectorTabProvider.notifier).state = null;
        ref.read(duoReaderViewModeProvider.notifier).state = 'reader';
        ref.read(duoReaderPickerModeProvider.notifier).state = false;
        ref.read(duoVideoFullscreenProvider.notifier).state = false;
        ref.read(activeDocumentProvider.notifier).selectDocument(null);
        break;

      case 'toggle_left_page':
        ref.read(duoLeftPageCollapsedProvider.notifier).update((v) => !v);
        break;

      case 'toggle_ai':
        _openOrToggleDuoInspector(
          'ai',
          isUnfolded: duoState.isUnfolded,
          closeAnyIfOpen: true,
        );
        break;

      case 'toggle_notebook':
        _openOrToggleDuoInspector('notebook', isUnfolded: duoState.isUnfolded);
        break;

      case 'toggle_info':
        _openOrToggleDuoInspector('info', isUnfolded: duoState.isUnfolded);
        break;

      case 'toggle_tts':
        final doc = ref.read(activeDocumentProvider).doc;
        if (doc == null) return;
        final tts = ref.read(ttsControllerProvider);
        final activeMode =
            ref.read(duoReaderViewModeProvider) == 'blog' ? 'blog' : 'reader';
        if (tts.value.isActive &&
            tts.value.documentId == doc.meta.id &&
            tts.value.sourceMode == activeMode) {
          tts.togglePauseResume();
        } else {
          final speed = ref.read(settingsProvider).ttsSpeed;
          tts.startDocument(doc, speed: speed, sourceMode: activeMode);
        }
        break;

      case 'set_view_mode':
        final mode = (cmd.payload['mode'] ?? 'reader').toString();
        ref.read(duoReaderViewModeProvider.notifier).state = mode;
        ref.read(rightInspectorTabProvider.notifier).state = null;
        break;

      case 'toggle_picker_mode':
        ref.read(duoReaderPickerModeProvider.notifier).update((v) => !v);
        break;

      case 'toggle_video_fullscreen':
        ref.read(duoVideoFullscreenProvider.notifier).update((v) => !v);
        break;

      case 'video_login':
        final curDoc = ref.read(activeDocumentProvider).doc;
        final provider = curDoc != null
            ? VideoEmbedSpec.parse(curDoc.meta).provider
            : 'youtube';
        unawaited(
          showVideoAccountLoginSheet(
            context,
            ref,
            initialProvider: provider,
          ),
        );
        break;

      case 'set_theme':
        final theme = (cmd.payload['theme'] ?? 'light').toString();
        ref.read(settingsProvider.notifier).setTheme(theme);
        break;

      case 'adjust_font':
        final delta = (cmd.payload['delta'] as num?)?.toDouble() ?? 0.0;
        if (delta != 0) {
          ref.read(settingsProvider.notifier).adjustFontSize(delta);
        }
        break;

      case 'move_doc':
        final loc = (cmd.payload['location'] ?? 'archive').toString();
        final activeState = ref.read(activeDocumentProvider);
        DocumentMeta? targetMeta = activeState.doc?.meta;
        if (targetMeta == null && activeState.selectedId != null) {
          for (final item in ref.read(documentListProvider).items) {
            if (item.id == activeState.selectedId) {
              targetMeta = item;
              break;
            }
          }
        }
        if (targetMeta != null) {
          if (loc == 'archive' || loc == 'trash') {
            _pruneBackSnapshotsForDoc(targetMeta.id);
          }
          final isSplit =
              duoState.isUnfolded || MediaQuery.sizeOf(context).width >= 620;
          unawaited(
            triageOpenDocument(
              ref,
              doc: targetMeta,
              targetLocation: loc,
              isSplitTwoPaneStage: isSplit,
            ),
          );
          if (loc != 'archive' && loc != 'trash') {
            final label = loc == 'later' ? '稍后读' : '收件箱';
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('已切换至「$label」并实时同步'),
                duration: const Duration(milliseconds: 1100),
                behavior: SnackBarBehavior.floating,
              ),
            );
          }
        }
        break;

      case 'add_url':
        _showSaveUrlDialog();
        break;

      case 'search':
        _dismissAnyModalRoutes();
        final navTab = ref.read(workspaceFilterProvider).navTab;
        if (navTab != 'library') {
          ref
              .read(workspaceFilterProvider.notifier)
              .update((s) => s.copyWith(navTab: 'library'));
        }
        if (!duoState.isUnfolded) {
          ref.read(activeDocumentProvider.notifier).selectDocument(null);
        } else {
          ref.read(duoLeftPageCollapsedProvider.notifier).state = false;
        }
        ref.read(rightInspectorTabProvider.notifier).state = null;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            ref.read(duoSearchFocusTickProvider.notifier).state++;
          }
        });
        break;

      case 'sync':
        final sync = ref.read(syncControllerProvider);
        if (sync.isSyncing) {
          ref.read(syncControllerProvider.notifier).cancelSync();
        } else {
          ref.read(syncControllerProvider.notifier).startSync();
        }
        break;
    }

    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _openOrToggleDuoInspector(
    String tab, {
    required bool isUnfolded,
    bool closeAnyIfOpen = false,
  }) {
    _dismissAnyModalRoutes();
    // Both unfolded right-page AND folded outer cover screen switch cleanly in-place with zero modal sheets & zero blank margin!
    final cur = ref.read(rightInspectorTabProvider);
    if (cur == tab || (closeAnyIfOpen && cur != null)) {
      ref.read(rightInspectorTabProvider.notifier).state = null;
    } else {
      ref.read(rightInspectorTabProvider.notifier).state = tab;
    }
  }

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
      useSafeArea: false,
      builder: (ctx) => _CommandPaletteDialog(
        onAddUrl: _showSaveUrlDialog,
      ),
    );
  }

  Future<void> _showSaveUrlDialog() async {
    final ctrl = TextEditingController();
    final palette = ref.read(paletteProvider);
    final settings = ref.read(settingsProvider);
    bool saving = false;

    await showDialog<void>(
      context: context,
      useSafeArea: false,
      builder: (ctx) => MasterpieceGlassScope(
        enabled: settings.isWallpaperEnabled,
        glassOpacity: settings.wallpaperGlassOpacity,
        wallpaperMode: settings.wallpaperMode,
        child: StatefulBuilder(
          builder: (ctx, setModalState) {
            final duoSafe = ref
                .read(duoShellStateProvider)
                .modalHorizontalSafePadding(MediaQuery.of(ctx));
            return Dialog(
              backgroundColor: Colors.transparent,
              elevation: 0,
              insetPadding: EdgeInsets.fromLTRB(
                20 + duoSafe.left,
                24,
                20 + duoSafe.right,
                24,
              ),
              child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: FrostedGlassSurface(
                palette: palette,
                blurSigma: 28,
                opacityBoost: 0.05,
                borderRadius: BorderRadius.circular(18),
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
                                        .read(
                                            libraryRefreshTickProvider.notifier)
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
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
    final settings = ref.watch(settingsProvider);
    final bootstrap = ref.watch(coreBootstrapProvider);
    final filter = ref.watch(workspaceFilterProvider);
    final activeDoc = ref.watch(activeDocumentProvider);
    final syncState = ref.watch(syncControllerProvider);
    final sidebarCollapsed = ref.watch(leftSidebarCollapsedProvider);
    final rightTab = ref.watch(rightInspectorTabProvider);
    final ttsCtrl = ref.watch(ttsControllerProvider);
    final duoState = ref.watch(duoShellStateProvider);
    final duoViewMode = ref.watch(duoReaderViewModeProvider);
    final duoPickerMode = ref.watch(duoReaderPickerModeProvider);
    final duoLeftCollapsed = ref.watch(duoLeftPageCollapsedProvider);
    final outerChromeHidden = ref.watch(duoOuterImmersiveChromeHiddenProvider);

    ref.listen<String?>(
      activeDocumentProvider.select((s) => s.selectedId),
      (prev, next) {
        if (prev != next && ref.read(duoOuterImmersiveChromeHiddenProvider)) {
          ref.read(duoOuterImmersiveChromeHiddenProvider.notifier).state = false;
        }
        if (prev == null && next != null) {
          final curNav = ref.read(workspaceFilterProvider).navTab;
          ref.read(duoCompanionModeProvider.notifier).state =
              curNav == 'library' ? 'list' : 'cover';
        } else if (next == null) {
          if (ref.read(rightInspectorTabProvider) != null) {
            ref.read(rightInspectorTabProvider.notifier).state = null;
          }
        }
      },
    );
    ref.listen<String?>(rightInspectorTabProvider, (prev, next) {
      if (prev != next && ref.read(duoOuterImmersiveChromeHiddenProvider)) {
        ref.read(duoOuterImmersiveChromeHiddenProvider.notifier).state = false;
      }
    });
    ref.listen<bool>(
      duoShellStateProvider.select((s) => s.isUnfolded),
      (prev, next) {
        if (next && ref.read(duoOuterImmersiveChromeHiddenProvider)) {
          ref.read(duoOuterImmersiveChromeHiddenProvider.notifier).state = false;
        }
      },
    );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: palette.toSystemOverlayStyle(),
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyK, meta: true):
              _showCommandPalette,
          const SingleActivator(LogicalKeyboardKey.keyK, control: true):
              _showCommandPalette,
          const SingleActivator(LogicalKeyboardKey.keyA,
                  meta: true, shift: true):
              () => showGlobalAgentHubDialog(context),
          const SingleActivator(LogicalKeyboardKey.keyA,
                  control: true, shift: true):
              () => showGlobalAgentHubDialog(context),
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
            loading: () => _ReaderQLaunchSplash(palette: palette),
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
              settings: settings,
              filter: filter,
              activeDoc: activeDoc,
              syncState: syncState,
              sidebarCollapsed: sidebarCollapsed,
              rightTab: rightTab,
              ttsCtrl: ttsCtrl,
              duoState: duoState,
              duoViewMode: duoViewMode,
              duoPickerMode: duoPickerMode,
              duoLeftCollapsed: duoLeftCollapsed,
              outerChromeHidden: outerChromeHidden,
            ),
          ),
        ),
      ),
    );
  }

  void _selectMainWorkspaceTab(String rawTab) {
    ReaderHaptics.lightTap();
    _dismissAnyModalRoutes();
    final tab = rawTab == 'feed' ? 'feeds' : rawTab;
    final curFilter = ref.read(workspaceFilterProvider);
    final prevTab = curFilter.navTab;
    final prevDocId = ref.read(activeDocumentProvider).selectedId;
    _recordBackSnapshotBeforeTabSwitch(
      prevTab: prevTab,
      nextTab: tab,
      prevDocId: prevDocId,
    );
    ref.read(workspaceFilterProvider.notifier).update(
          (s) => s.copyWith(
            navTab: tab,
            location: ((tab == 'library' || tab == 'home') && s.location == 'feed')
                ? 'all'
                : s.location,
          ),
        );
    ref.read(rightInspectorTabProvider.notifier).state = null;
    ref.read(homeCompanionRetainedAfterTriageProvider.notifier).state = false;
    if (tab == 'home' ||
        tab == 'zen' ||
        tab == 'feeds' ||
        tab == 'settings' ||
        tab == 'highlights') {
      ref.read(activeDocumentProvider.notifier).selectDocument(null);
    } else if (prevTab != 'library') {
      ref.read(activeDocumentProvider.notifier).selectDocument(null);
    }
  }

  Widget _buildAdaptiveBody({
    required BuildContext context,
    required ReaderPalette palette,
    required AppSettings settings,
    required WorkspaceFilter filter,
    required ActiveDocumentState activeDoc,
    required SyncProgressState syncState,
    required bool sidebarCollapsed,
    required String? rightTab,
    required TtsAudiobookController ttsCtrl,
    required DuoShellState duoState,
    required String duoViewMode,
    required bool duoPickerMode,
    required bool duoLeftCollapsed,
    required bool outerChromeHidden,
  }) {
    if (!_didBootWidgetAndDeepLink) {
      _didBootWidgetAndDeepLink = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        unawaited(IosDuoShellService.instance.consumePendingDeepLink());
        IosWidgetBridgeService.instance.scheduleRefresh();
      });
    }

    final hasReadwiseToken = (settings.readwiseToken ?? '').trim().isNotEmpty;
    if (!_didInitialDeltaSync &&
        hasReadwiseToken &&
        ReaderQCoreBridge.instance.isInitialized) {
      _didInitialDeltaSync = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(_runSilentRealtimeSync());
        }
      });
    }

    final mq = MediaQuery.of(context);
    final size = mq.size;
    final features = mq.displayFeatures;
    final verticalHinge = _findVerticalHinge(features, size);
    final isTabletop = _isTabletopPosture(features, size);

    final isIosDuoMode = duoState.isVerticalBarActive;
    final isDuoUnfolded =
        isIosDuoMode && (duoState.isUnfolded || size.width >= 620);
    final isAndroidFoldableBook = !isIosDuoMode && verticalHinge != null;
    final isVideoFullscreen = ref.watch(duoVideoFullscreenProvider) &&
        (activeDoc.doc?.meta.isVideo == true);
    final isMoreSheetOpen = ref.watch(isReadingMoreSheetOpenProvider);
    final modalDepth = ref.watch(modalRouteDepthProvider);
    final rssCompactMode = ref.watch(rssCompactPaneModeProvider);
    ref.watch(settingsCompactPaneModeProvider);

    final canStepBack = _computeCanStepBack(
      activeDoc: activeDoc,
      filter: filter,
      rightTab: rightTab,
      duoViewMode: duoViewMode,
      duoPickerMode: duoPickerMode,
      isVideoFullscreen: isVideoFullscreen,
      isMoreSheetOpen: isMoreSheetOpen,
      modalDepth: modalDepth,
      rssCompactMode: rssCompactMode,
      isSplitDualScreen: isDuoUnfolded || isAndroidFoldableBook || size.width >= 620,
    );

    if (isIosDuoMode) {
      final isInReadingContext = activeDoc.selectedId != null;
      final canHideOuterChrome = !isDuoUnfolded &&
          (isInReadingContext || rightTab != null) &&
          !isMoreSheetOpen &&
          !duoPickerMode &&
          modalDepth == 0;

      WidgetsBinding.instance.addPostFrameCallback((_) {
        IosDuoShellService.instance.syncWorkspaceState(
          navTab: filter.navTab,
          isReading: isInReadingContext,
          isUnfolded: isDuoUnfolded,
          viewMode: duoViewMode,
          hasBlog: activeDoc.doc?.meta.hasBlog ?? false,
          isVideo: activeDoc.doc?.meta.isVideo ?? false,
          inspectorTab: rightTab,
          leftPageCollapsed: duoLeftCollapsed,
          isTtsPlaying: ttsCtrl.value.isPlaying,
          isSyncing: syncState.isSyncing,
          isPickerMode: duoPickerMode,
          isVideoFullscreen: isVideoFullscreen,
          isMoreSheetOpen: isMoreSheetOpen,
          isModalOpen: modalDepth > 0 && !isMoreSheetOpen,
          canStepBack: canStepBack,
          hapticsEnabled: settings.hapticsEnabled,
          themeId: settings.theme,
          isDark: palette.isDark,
          accentColorValue: _colorToArgb32(palette.accent),
          backgroundColorValue: _colorToArgb32(palette.background),
        );
        unawaited(
          IosDuoShellService.instance.setTabBarMinimized(
            canHideOuterChrome && outerChromeHidden,
          ),
        );
      });
    }

    final isCompactPhone =
        !isIosDuoMode && size.width < 600 && verticalHinge == null;

    final activeArtwork =
        MasterpieceGalleryCatalog.resolveActiveArtwork(settings);
    // Keep ONE seamless full-bleed World Masterpiece oil painting (`Layer 0`) across 100% of the physical screen
    // (including beneath iPhone duo's right vertical bar & thumb zone, both halves of unfolded dual screens,
    // phones, tablets, and desktops!) whenever Masterpiece Wallpaper is enabled!
    final bool showMasterpieceCanvas = settings.isWallpaperEnabled;
    final bool showRootFullBleedWallpaper = showMasterpieceCanvas;

    return PopScope(
      canPop: !canStepBack,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        unawaited(_handleStepBack());
      },
      child: MasterpieceGlassScope(
        enabled: showMasterpieceCanvas,
        glassOpacity: settings.wallpaperGlassOpacity,
        readerGlassOpacity: settings.readerGlassOpacity,
        artwork: activeArtwork,
        wallpaperMode: settings.wallpaperMode,
        child: Scaffold(
          backgroundColor: showRootFullBleedWallpaper
              ? Colors.transparent
              : palette.background,
          extendBody: isCompactPhone,
          // Never show bottom bar on iPhone duo — right-hand Liquid Glass vertical bar owns navigation!
          bottomNavigationBar: isCompactPhone && activeDoc.selectedId == null
              ? _CompactCapsuleBottomBar(
                  palette: palette,
                  currentTab: filter.navTab,
                  onSelectTab: _selectMainWorkspaceTab,
                )
              : null,
          body: Stack(
            children: [
              // Layer 0: Full-bleed World Masterpiece Canvas spanning 100% of the physical screen (`0..fullW x 0..fullH`)!
              if (showRootFullBleedWallpaper)
                Positioned.fill(
                  child: IgnorePointer(
                    child: MasterpieceStageBackground(
                      artwork: activeArtwork,
                      palette: palette,
                    ),
                  ),
                ),

              Positioned.fill(
                child: isIosDuoMode
                    ? (isDuoUnfolded
                        ? _buildIosDuoUnfoldedBookWorkspace(
                            mq: mq,
                            palette: palette,
                            settings: settings,
                            activeArtwork: activeArtwork,
                            filter: filter,
                            activeDoc: activeDoc,
                            rightTab: rightTab,
                            duoViewMode: duoViewMode,
                            leftPageCollapsed: duoLeftCollapsed,
                            duoState: duoState,
                            hinge: verticalHinge,
                            isTabletop: isTabletop,
                          )
                        : _buildIosDuoOuterWorkspace(
                            context: context,
                            palette: palette,
                            filter: filter,
                            activeDoc: activeDoc,
                            rightTab: rightTab,
                            duoViewMode: duoViewMode,
                            duoState: duoState,
                            outerChromeHidden: outerChromeHidden,
                            isTabletop: isTabletop,
                          ))
                    : isCompactPhone
                        ? _buildCompactPhoneStack(
                            palette,
                            filter,
                            activeDoc,
                            rightTab,
                            duoViewMode,
                            isTabletop,
                          )
                        : verticalHinge != null
                            ? _buildFoldableHingeSplitLayout(
                                mq: mq,
                                palette: palette,
                                settings: settings,
                                activeArtwork: activeArtwork,
                                filter: filter,
                                activeDoc: activeDoc,
                                rightTab: rightTab,
                                duoViewMode: duoViewMode,
                                hinge: verticalHinge,
                                isTabletop: isTabletop,
                              )
                            : _buildDesktopAndTabletWorkspace(
                                palette: palette,
                                filter: filter,
                                activeDoc: activeDoc,
                                sidebarCollapsed: sidebarCollapsed,
                                rightTab: rightTab,
                                duoViewMode: duoViewMode,
                                isTabletop: isTabletop,
                                screenWidth: size.width,
                              ),
              ),

            // Bottom-Left Sync Progress Pill (never covers top search inputs, page titles, or right vertical bar!)
            if (syncState.isSyncing)
              Positioned(
                left: mq.padding.left + 14,
                bottom: mq.padding.bottom + 14,
                child: ValueListenableBuilder<TtsPlaybackState>(
                  valueListenable: ttsCtrl,
                  builder: (ctx, ttsState, child) {
                    return Padding(
                      padding: EdgeInsets.only(
                        bottom: ttsState.isActive ? 62 : 0,
                      ),
                      child: child,
                    );
                  },
                  child: _SyncFloatingPill(
                    palette: palette,
                    syncState: syncState,
                    onCancel: () =>
                        ref.read(syncControllerProvider.notifier).cancelSync(),
                  ),
                ),
              ),

            // Global Floating TTS Audiobook Mini-Player (inset cleanly from vertical bar!)
            Positioned(
              left: mq.padding.left + 14,
              right: mq.padding.right + 14,
              bottom: mq.padding.bottom + 10,
              child: ValueListenableBuilder<TtsPlaybackState>(
                valueListenable: ttsCtrl,
                builder: (ctx, ttsState, _) {
                  if (!ttsState.isActive) return const SizedBox.shrink();
                  return Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 500),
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
      ),
    );
  }

  /// iPhone duo Outer Cover Screen (`466x678 pt`):
  /// Zero bottom bar, zero sticky top bar; right-hand Liquid Glass vertical bar handles all navigation!
  /// Strips excess ~48pt top status forehead (clock/battery live in the right vertical bar) down to a crisp `12pt` corner buffer.
  Widget _buildIosDuoOuterWorkspace({
    required BuildContext context,
    required ReaderPalette palette,
    required WorkspaceFilter filter,
    required ActiveDocumentState activeDoc,
    required String? rightTab,
    required String duoViewMode,
    required DuoShellState duoState,
    required bool outerChromeHidden,
    required bool isTabletop,
  }) {
    final hasArticle = activeDoc.selectedId != null &&
        (activeDoc.doc != null ||
            activeDoc.isLoadingBody ||
            activeDoc.error != null);
    final isOuterFullWidthStage =
        activeDoc.selectedId != null || rightTab != null;
    final stripRight = isOuterFullWidthStage && duoState.isTrailing;
    final stripLeft = isOuterFullWidthStage && duoState.isLeading;
    return MediaQuery.removePadding(
      context: context,
      removeTop: true,
      removeRight: stripRight,
      removeLeft: stripLeft,
      child: SafeArea(
        top: false,
        bottom: false,
        right: !stripRight,
        left: !stripLeft,
        child: Padding(
          padding: const EdgeInsets.only(top: 12),
          child: activeDoc.selectedId != null
              ? _DuoBookRightReadingStage(
                  palette: palette,
                  hasOpenArticle: hasArticle,
                  isWebMode: duoViewMode == 'web',
                  sheetMargin: const EdgeInsets.fromLTRB(6, 2, 6, 10),
                  inspectorTab: rightTab,
                  enableOuterImmersiveChrome: true,
                  verticalBarEdge: duoState.verticalBarEdge,
                  isImmersiveChromeHidden: outerChromeHidden,
                  onSetImmersiveChromeHidden: (hidden) {
                    if (ref.read(duoOuterImmersiveChromeHiddenProvider) !=
                        hidden) {
                      ref
                          .read(duoOuterImmersiveChromeHiddenProvider.notifier)
                          .state = hidden;
                    }
                  },
                  onCloseInspector: () =>
                      ref.read(rightInspectorTabProvider.notifier).state = null,
                  readerPage: NativeReadingPane(
                    key: ValueKey('duo_outer_reader_${activeDoc.selectedId}'),
                    hideTopToolbar: true,
                    isFoldableTabletop: isTabletop,
                    onBack: () => unawaited(_handleStepBack()),
                  ),
                )
              : switch (filter.navTab) {
                  'home' => HomeFeedView(
                      key: _sharedDuoHomeKey,
                      compactTopPadding: true,
                      onOpenDocument: (d) {
                        ref
                            .read(activeDocumentProvider.notifier)
                            .selectDocument(d.id);
                      },
                    ),
                  'library' => DocumentListPane(
                      key: _sharedDuoLibraryKey,
                      onDocumentSelected: (d) {
                        ref
                            .read(activeDocumentProvider.notifier)
                            .selectDocument(d.id);
                      },
                    ),
                  'zen' => ZenReadView(
                      key: _sharedDuoZenKey,
                      preferMainWorkspaceOnOpen: true,
                      onOpenDocument: (d) {
                        ref
                            .read(activeDocumentProvider.notifier)
                            .selectDocument(d.id);
                      },
                    ),
                  'feeds' => RssFeedsWorkspaceView(
                      key: _sharedDuoFeedsKey,
                      onOpenDocument: (d) {
                        ref
                            .read(activeDocumentProvider.notifier)
                            .selectDocument(d.id);
                      },
                    ),
                  'highlights' => const InspectorPanels(initialTab: 'notebook'),
                  'settings' => const SettingsView(),
                  _ => DocumentListPane(
                      key: _sharedDuoLibraryKey,
                      onDocumentSelected: (d) {
                        ref
                            .read(activeDocumentProvider.notifier)
                            .selectDocument(d.id);
                      },
                    ),
                },
        ),
      ),
    );
  }

  /// iPhone duo Unfolded Inner Screen (`951x669 pt` Book Form Factor):
  /// - Zero duplicate left rail or bottom bar — right-hand (or left-hand) Liquid Glass vertical bar owns navigation.
  /// - Exact physical center crease alignment (`size.width * 0.5`):
  ///   Left Page = Locked Origin List (`发现`/`文库`/`禅读 5 张星卡`/`每日回顾`);
  ///   Right Page (adjacent to right vertical bar) = Full-Height Reader + In-Pane AI/Notebook/Metadata!
  /// - Mirrors automatically if rotated 180° left-handed (`duoState.isLeading`).
  Widget _buildIosDuoUnfoldedBookWorkspace({
    required MediaQueryData mq,
    required ReaderPalette palette,
    required AppSettings settings,
    required MasterpieceArtwork activeArtwork,
    required WorkspaceFilter filter,
    required ActiveDocumentState activeDoc,
    required String? rightTab,
    required String duoViewMode,
    required bool leftPageCollapsed,
    required DuoShellState duoState,
    required DisplayFeature? hinge,
    required bool isTabletop,
  }) {
    final retainHomeCompanion =
        ref.watch(homeCompanionRetainedAfterTriageProvider);
    final isFullStageOnly = ((filter.navTab == 'home' && !retainHomeCompanion) ||
            filter.navTab == 'zen' ||
            filter.navTab == 'feeds' ||
            filter.navTab == 'settings') &&
        activeDoc.selectedId == null;

    if (isFullStageOnly) {
      final fullBleedDockedTab =
          filter.navTab == 'home' || filter.navTab == 'feeds';
      return SafeArea(
        top: !fullBleedDockedTab,
        bottom: false,
        child: switch (filter.navTab) {
          'home' => HomeFeedView(
              key: _sharedDuoHomeKey,
              compactTopPadding: true,
              onOpenDocument: (d) {
                ref.read(activeDocumentProvider.notifier).selectDocument(d.id);
              },
            ),
          'zen' => ZenReadView(
              key: _sharedDuoZenKey,
              preferMainWorkspaceOnOpen: true,
              onOpenDocument: (d) {
                ref.read(activeDocumentProvider.notifier).selectDocument(d.id);
              },
            ),
          'feeds' => RssFeedsWorkspaceView(
              key: _sharedDuoFeedsKey,
              onOpenDocument: (d) {
                ref.read(activeDocumentProvider.notifier).selectDocument(d.id);
              },
            ),
          _ => const SettingsView(),
        },
      );
    }

    final hasOpenArticle = activeDoc.selectedId != null &&
        (activeDoc.doc != null ||
            activeDoc.isLoadingBody ||
            activeDoc.error != null);
    final isVideoFullscreen = ref.watch(duoVideoFullscreenProvider) &&
        (activeDoc.doc?.meta.isVideo == true);
    if (isVideoFullscreen && activeDoc.doc != null) {
      return SafeArea(
        bottom: false,
        child: Padding(
          padding: settings.isWallpaperEnabled
              ? const EdgeInsets.fromLTRB(10, 8, 8, 12)
              : EdgeInsets.zero,
          child: ClipRRect(
            borderRadius: settings.isWallpaperEnabled
                ? BorderRadius.circular(20)
                : BorderRadius.zero,
            child: ColoredBox(
              color: Colors.black,
              child: VideoCinemaPlayerCard(
                doc: activeDoc.doc!,
                isFullScreenMode: true,
              ),
            ),
          ),
        ),
      );
    }

    final companionMode = ref.watch(duoCompanionModeProvider);
    final leftHostsLiveVideo = (activeDoc.doc?.meta.isVideo == true) &&
        !leftPageCollapsed &&
        companionMode == 'cover';

    final rightBookPage = _DuoBookRightReadingStage(
      palette: palette,
      hasOpenArticle: hasOpenArticle,
      isWebMode: duoViewMode == 'web',
      sheetMargin: leftPageCollapsed
          ? const EdgeInsets.fromLTRB(10, 8, 8, 12)
          : const EdgeInsets.fromLTRB(4, 8, 8, 12),
      inspectorTab: rightTab,
      onCloseInspector: () =>
          ref.read(rightInspectorTabProvider.notifier).state = null,
      readerPage: NativeReadingPane(
        key: ValueKey('duo_inner_reader_${activeDoc.selectedId ?? "none"}'),
        hideTopToolbar: true,
        isFoldableTabletop: isTabletop,
        externalVideoStageHosted: leftHostsLiveVideo,
        onExpandSecondaryList: leftPageCollapsed
            ? () => ref.read(duoLeftPageCollapsedProvider.notifier).state = false
            : null,
      ),
    );

    if (leftPageCollapsed) {
      return ClipRect(
        child: SafeArea(
          bottom: false,
          child: rightBookPage,
        ),
      );
    }

    final companionPage = const DuoArticleCompanionPane();
    final isHalfFolded = duoState.isHalfFolded ||
        (hinge?.state == DisplayFeatureState.postureHalfOpened);
    if (isHalfFolded != _lastObservedHalfFolded) {
      _lastObservedHalfFolded = isHalfFolded;
      _halfFoldedSessionDelta = 0.0;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          ReaderHaptics.selectionTick();
        }
      });
    }

    final gutterWidth =
        hinge != null ? hinge.bounds.width.clamp(8.0, 22.0) : 8.0;

    return LayoutBuilder(
      builder: (context, fullConstraints) {
        final fullSceneW = fullConstraints.maxWidth;
        final contentAvailW = (fullSceneW -
                mq.padding.left -
                mq.padding.right -
                gutterWidth)
            .clamp(320.0, fullSceneW);
        final physicalFoldCenterX =
            hinge?.bounds.center.dx ?? (fullSceneW * 0.5);
        final minCompanion = (contentAvailW * 0.18).clamp(180.0, 224.0);
        final maxCompanion =
            (contentAvailW * 0.56).clamp(minCompanion + 24.0, 520.0);

        final activeFlatRatio =
            (_liveUnfoldedReaderRatio ?? settings.unfoldedReaderSplitRatio)
                .clamp(0.18, 0.56);

        // If user rotates 180° left-handed (`isLeading`), mirror so Reader stays next to the thumb's vertical bar!
        if (duoState.isLeading) {
          final baseHalfFoldCompanion = fullSceneW -
              physicalFoldCenterX -
              mq.padding.right -
              gutterWidth * 0.5;
          final rightCompanionWidth = isHalfFolded
              ? (baseHalfFoldCompanion + _halfFoldedSessionDelta)
                  .clamp(minCompanion, (contentAvailW * 0.62).clamp(minCompanion, 540.0))
              : (contentAvailW * activeFlatRatio)
                  .clamp(minCompanion, maxCompanion);

          return GallerySplitStage(
            palette: palette,
            fixedOnRight: true,
            fixedExtent: rightCompanionWidth + mq.padding.right,
            minExtent: minCompanion + mq.padding.right,
            collapseTriggerExtent: minCompanion + mq.padding.right + 4.0,
            onCollapseRequested: () {
              ref.read(duoLeftPageCollapsedProvider.notifier).state = true;
            },
            gutterWidth: gutterWidth,
            topHitClearance: mq.padding.top + 56.0,
            bottomHitClearance: 24.0,
            isHalfFolded: isHalfFolded,
            handleKey: const ValueKey('duo_reader_split_handle'),
            onDragDelta: (dx) {
              setState(() {
                if (isHalfFolded) {
                  final cur = (baseHalfFoldCompanion + _halfFoldedSessionDelta)
                      .clamp(
                    minCompanion,
                    (contentAvailW * 0.62).clamp(minCompanion, 540.0),
                  );
                  final next = (cur - dx).clamp(minCompanion, maxCompanion);
                  _halfFoldedSessionDelta = next - baseHalfFoldCompanion;
                } else {
                  final curRatio = (_liveUnfoldedReaderRatio ??
                          settings.unfoldedReaderSplitRatio)
                      .clamp(0.18, 0.56);
                  final cur =
                      (contentAvailW * curRatio).clamp(minCompanion, maxCompanion);
                  final next = (cur - dx).clamp(minCompanion, maxCompanion);
                  _liveUnfoldedReaderRatio =
                      (next / contentAvailW).clamp(0.18, 0.56);
                }
              });
            },
            onDragEnd: () {
              if (!isHalfFolded && _liveUnfoldedReaderRatio != null) {
                unawaited(
                  ref
                      .read(settingsProvider.notifier)
                      .setUnfoldedReaderSplitRatio(_liveUnfoldedReaderRatio!),
                );
              }
            },
            onDoubleTapReset: () {
              setState(() {
                if (isHalfFolded) {
                  _halfFoldedSessionDelta = 0.0;
                } else {
                  _liveUnfoldedReaderRatio = 0.36;
                }
              });
              if (!isHalfFolded) {
                unawaited(
                  ref
                      .read(settingsProvider.notifier)
                      .setUnfoldedReaderSplitRatio(0.36),
                );
              }
            },
            firstChild: ClipRect(
              child: Padding(
                padding: EdgeInsets.only(
                  top: mq.padding.top,
                  left: mq.padding.left,
                ),
                child: rightBookPage,
              ),
            ),
            secondChild: ClipRect(
              child: ColoredBox(
                color: settings.isWallpaperEnabled
                    ? Colors.transparent
                    : palette.background,
                child: Padding(
                  padding: EdgeInsets.only(
                    top: mq.padding.top,
                    right: mq.padding.right,
                  ),
                  child: companionPage,
                ),
              ),
            ),
          );
        }

        final baseHalfFoldCompanion =
            physicalFoldCenterX - mq.padding.left - gutterWidth * 0.5;
        final naturalLeftPageWidth = isHalfFolded
            ? (baseHalfFoldCompanion + _halfFoldedSessionDelta)
                .clamp(minCompanion, (contentAvailW * 0.62).clamp(minCompanion, 540.0))
            : (contentAvailW * activeFlatRatio)
                .clamp(minCompanion, maxCompanion);

        return GallerySplitStage(
          palette: palette,
          fixedExtent: mq.padding.left + naturalLeftPageWidth,
          minExtent: mq.padding.left + minCompanion,
          collapseTriggerExtent: mq.padding.left + minCompanion + 4.0,
          onCollapseRequested: () {
            ref.read(duoLeftPageCollapsedProvider.notifier).state = true;
          },
          gutterWidth: gutterWidth,
          topHitClearance: mq.padding.top + 56.0,
          bottomHitClearance: 24.0,
          isHalfFolded: isHalfFolded,
          handleKey: const ValueKey('duo_reader_split_handle'),
          onDragDelta: (dx) {
            setState(() {
              if (isHalfFolded) {
                final cur = (baseHalfFoldCompanion + _halfFoldedSessionDelta)
                    .clamp(
                  minCompanion,
                  (contentAvailW * 0.62).clamp(minCompanion, 540.0),
                );
                final next = (cur + dx).clamp(minCompanion, maxCompanion);
                _halfFoldedSessionDelta = next - baseHalfFoldCompanion;
              } else {
                final curRatio = (_liveUnfoldedReaderRatio ??
                        settings.unfoldedReaderSplitRatio)
                    .clamp(0.18, 0.56);
                final cur =
                    (contentAvailW * curRatio).clamp(minCompanion, maxCompanion);
                final next = (cur + dx).clamp(minCompanion, maxCompanion);
                _liveUnfoldedReaderRatio =
                    (next / contentAvailW).clamp(0.18, 0.56);
              }
            });
          },
          onDragEnd: () {
            if (!isHalfFolded && _liveUnfoldedReaderRatio != null) {
              unawaited(
                ref
                    .read(settingsProvider.notifier)
                    .setUnfoldedReaderSplitRatio(_liveUnfoldedReaderRatio!),
              );
            }
          },
          onDoubleTapReset: () {
            setState(() {
              if (isHalfFolded) {
                _halfFoldedSessionDelta = 0.0;
              } else {
                _liveUnfoldedReaderRatio = 0.36;
              }
            });
            if (!isHalfFolded) {
              unawaited(
                ref
                    .read(settingsProvider.notifier)
                    .setUnfoldedReaderSplitRatio(0.36),
              );
            }
          },
          firstChild: ClipRect(
            child: ColoredBox(
              color: settings.isWallpaperEnabled
                  ? Colors.transparent
                  : palette.background,
              child: Padding(
                padding: EdgeInsets.only(
                  top: mq.padding.top,
                  left: mq.padding.left,
                ),
                child: companionPage,
              ),
            ),
          ),
          secondChild: ClipRect(
            child: Padding(
              padding: EdgeInsets.only(
                top: mq.padding.top,
                right: mq.padding.right,
              ),
              child: rightBookPage,
            ),
          ),
        );
      },
    );
  }

  /// 1. Regular iPhone & Android ColorOS Slab Phone (`< 600dp`):
  /// - Full-bleed Masterpiece + Floating Frosted-Glass Bottom Capsule Bar (`extendBody: true`) when browsing
  /// - Pure Reading Paper + Full-Width In-Place `AI 导师 / 划线笔记 / 文章信息` Switching (`_DuoBookRightReadingStage`) when reading
  Widget _buildCompactPhoneStack(
    ReaderPalette palette,
    WorkspaceFilter filter,
    ActiveDocumentState activeDoc,
    String? rightTab,
    String duoViewMode,
    bool isTabletop,
  ) {
    if (activeDoc.selectedId != null) {
      final hasArticle = activeDoc.doc != null ||
          activeDoc.isLoadingBody ||
          activeDoc.error != null;
      return SafeArea(
        bottom: false,
        child: _DuoBookRightReadingStage(
          palette: palette,
          hasOpenArticle: hasArticle,
          isWebMode: duoViewMode == 'web',
          sheetMargin: const EdgeInsets.fromLTRB(8, 6, 8, 10),
          inspectorTab: rightTab,
          onCloseInspector: () =>
              ref.read(rightInspectorTabProvider.notifier).state = null,
          readerPage: NativeReadingPane(
            key: _sharedDuoReaderKey,
            isFoldableTabletop: isTabletop,
            onBack: () => unawaited(_handleStepBack()),
          ),
        ),
      );
    }

    return SafeArea(
      top: filter.navTab != 'home',
      bottom: false,
      child: switch (filter.navTab) {
        'home' => HomeFeedView(
            key: _sharedDuoHomeKey,
            onOpenDocument: (d) {
              ref.read(activeDocumentProvider.notifier).selectDocument(d.id);
            },
          ),
        'library' => DocumentListPane(
            key: _sharedDuoLibraryKey,
            onDocumentSelected: (d) {
              ref.read(activeDocumentProvider.notifier).selectDocument(d.id);
            },
          ),
        'zen' => ZenReadView(
            key: _sharedDuoZenKey,
            preferMainWorkspaceOnOpen: true,
            onOpenDocument: (d) {
              ref.read(activeDocumentProvider.notifier).selectDocument(d.id);
            },
          ),
        'feeds' => RssFeedsWorkspaceView(
            key: _sharedDuoFeedsKey,
            onOpenDocument: (d) {
              ref.read(activeDocumentProvider.notifier).selectDocument(d.id);
            },
          ),
        'highlights' => const InspectorPanels(initialTab: 'notebook'),
        'settings' => const SettingsView(),
        _ => HomeFeedView(
            key: _sharedDuoHomeKey,
            onOpenDocument: (d) {
              ref.read(activeDocumentProvider.notifier).selectDocument(d.id);
            },
          ),
      },
    );
  }

  /// 2. Android Foldable Inner Screen (`OPPO Find N / Galaxy Fold / Pixel Fold / Surface Duo`):
  /// Full parity with `iPhone duo` Unfolded Book Architecture:
  /// - When not reading on `home / zen / review / settings / highlights`: Full-width dual-screen gallery stage over World Masterpiece!
  /// - When reading (`selectedId != null`) or in `library`: Left half = Locked Origin List (Frosted Glass), Right half = Pure Reading Paper + In-Pane AI/Notebook/Info!
  Widget _buildFoldableHingeSplitLayout({
    required MediaQueryData mq,
    required ReaderPalette palette,
    required AppSettings settings,
    required MasterpieceArtwork activeArtwork,
    required WorkspaceFilter filter,
    required ActiveDocumentState activeDoc,
    required String? rightTab,
    required String duoViewMode,
    required DisplayFeature hinge,
    required bool isTabletop,
  }) {
    final retainHomeCompanion =
        ref.watch(homeCompanionRetainedAfterTriageProvider);
    final isFullStageOnly = ((filter.navTab == 'home' && !retainHomeCompanion) ||
            filter.navTab == 'zen' ||
            filter.navTab == 'feeds' ||
            filter.navTab == 'settings' ||
            filter.navTab == 'highlights') &&
        activeDoc.selectedId == null;

    final navRail = _SideNavigationRail(
      palette: palette,
      currentTab: filter.navTab,
      isMacOS: false,
      onSelectTab: _selectMainWorkspaceTab,
      onAddUrl: _showSaveUrlDialog,
      onCommandPalette: _showCommandPalette,
    );

    if (isFullStageOnly) {
      final fullBleedTab =
          filter.navTab == 'home' || filter.navTab == 'feeds';
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          navRail,
          Expanded(
            child: SafeArea(
              top: !fullBleedTab,
              bottom: false,
              left: false,
              child: switch (filter.navTab) {
                'home' => HomeFeedView(
                    key: _sharedDuoHomeKey,
                    onOpenDocument: (d) {
                      ref
                          .read(activeDocumentProvider.notifier)
                          .selectDocument(d.id);
                    },
                  ),
                'zen' => ZenReadView(
                    key: _sharedDuoZenKey,
                    preferMainWorkspaceOnOpen: true,
                    onOpenDocument: (d) {
                      ref
                          .read(activeDocumentProvider.notifier)
                          .selectDocument(d.id);
                    },
                  ),
                'feeds' => RssFeedsWorkspaceView(
                    key: _sharedDuoFeedsKey,
                    onOpenDocument: (d) {
                      ref
                          .read(activeDocumentProvider.notifier)
                          .selectDocument(d.id);
                    },
                  ),
                'highlights' => const InspectorPanels(initialTab: 'notebook'),
                _ => const SettingsView(),
              },
            ),
          ),
        ],
      );
    }

    final companionPage = const DuoArticleCompanionPane();
    final hasOpenArticle = activeDoc.selectedId != null &&
        (activeDoc.doc != null ||
            activeDoc.isLoadingBody ||
            activeDoc.error != null);
    final isVideoFullscreen = ref.watch(duoVideoFullscreenProvider) &&
        (activeDoc.doc?.meta.isVideo == true);
    if (isVideoFullscreen && activeDoc.doc != null) {
      return ColoredBox(
        color: Colors.black,
        child: SafeArea(
          bottom: false,
          child: VideoCinemaPlayerCard(
            doc: activeDoc.doc!,
            isFullScreenMode: true,
          ),
        ),
      );
    }

    final companionMode = ref.watch(duoCompanionModeProvider);
    final leftHostsLiveVideo =
        (activeDoc.doc?.meta.isVideo == true) && companionMode == 'cover';

    final rightBookPage = _DuoBookRightReadingStage(
      palette: palette,
      hasOpenArticle: hasOpenArticle,
      isWebMode: duoViewMode == 'web',
      sheetMargin: const EdgeInsets.fromLTRB(4, 8, 10, 12),
      inspectorTab: rightTab,
      onCloseInspector: () =>
          ref.read(rightInspectorTabProvider.notifier).state = null,
      readerPage: NativeReadingPane(
        key: ValueKey('foldable_reader_${activeDoc.selectedId ?? "none"}'),
        isFoldableTabletop: isTabletop,
        externalVideoStageHosted: leftHostsLiveVideo,
        onBack: hasOpenArticle
            ? () => unawaited(_handleStepBack())
            : null,
      ),
    );

    final isAndroidHalfFolded =
        hinge.state == DisplayFeatureState.postureHalfOpened;
    if (isAndroidHalfFolded != _lastObservedHalfFolded) {
      _lastObservedHalfFolded = isAndroidHalfFolded;
      _halfFoldedSessionDelta = 0.0;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          ReaderHaptics.selectionTick();
        }
      });
    }

    final gutterWidth = hinge.bounds.width.clamp(8.0, 26.0);

    return LayoutBuilder(
      builder: (context, fullConstraints) {
        final fullSceneW = fullConstraints.maxWidth;
        final contentAvailW = (fullSceneW -
                mq.padding.left -
                mq.padding.right -
                gutterWidth)
            .clamp(480.0, fullSceneW);
        final minLeft = (contentAvailW * 0.32).clamp(280.0, 340.0);
        final maxLeft = (contentAvailW * 0.58).clamp(minLeft + 24.0, 580.0);
        final activeFlatRatio =
            (_liveUnfoldedReaderRatio ?? settings.unfoldedReaderSplitRatio)
                .clamp(0.32, 0.56);
        final baseHalfFoldLeft =
            hinge.bounds.center.dx - mq.padding.left - gutterWidth * 0.5;
        final naturalLeftWidth = isAndroidHalfFolded
            ? (baseHalfFoldLeft + _halfFoldedSessionDelta)
                .clamp(minLeft, (contentAvailW * 0.62).clamp(minLeft, 600.0))
            : (contentAvailW * (activeFlatRatio + 0.04))
                .clamp(minLeft, maxLeft);

        return GallerySplitStage(
          palette: palette,
          fixedExtent: mq.padding.left + naturalLeftWidth,
          gutterWidth: gutterWidth,
          topHitClearance: mq.padding.top + 56.0,
          bottomHitClearance: 24.0,
          isHalfFolded: isAndroidHalfFolded,
          handleKey: const ValueKey('foldable_reader_split_handle'),
          onDragDelta: (dx) {
            setState(() {
              if (isAndroidHalfFolded) {
                final cur = (baseHalfFoldLeft + _halfFoldedSessionDelta)
                    .clamp(
                  minLeft,
                  (contentAvailW * 0.62).clamp(minLeft, 600.0),
                );
                final next = (cur + dx).clamp(minLeft, maxLeft);
                _halfFoldedSessionDelta = next - baseHalfFoldLeft;
              } else {
                final curRatio = (_liveUnfoldedReaderRatio ??
                        settings.unfoldedReaderSplitRatio)
                    .clamp(0.32, 0.56);
                final cur = (contentAvailW * (curRatio + 0.04))
                    .clamp(minLeft, maxLeft);
                final next = (cur + dx).clamp(minLeft, maxLeft);
                _liveUnfoldedReaderRatio =
                    ((next / contentAvailW) - 0.04).clamp(0.26, 0.56);
              }
            });
          },
          onDragEnd: () {
            if (!isAndroidHalfFolded && _liveUnfoldedReaderRatio != null) {
              unawaited(
                ref
                    .read(settingsProvider.notifier)
                    .setUnfoldedReaderSplitRatio(_liveUnfoldedReaderRatio!),
              );
            }
          },
          onDoubleTapReset: () {
            setState(() {
              if (isAndroidHalfFolded) {
                _halfFoldedSessionDelta = 0.0;
              } else {
                _liveUnfoldedReaderRatio = 0.36;
              }
            });
            if (!isAndroidHalfFolded) {
              unawaited(
                ref
                    .read(settingsProvider.notifier)
                    .setUnfoldedReaderSplitRatio(0.36),
              );
            }
          },
          firstChild: ClipRect(
            child: ColoredBox(
              color: settings.isWallpaperEnabled
                  ? Colors.transparent
                  : palette.background,
              child: Padding(
                padding: EdgeInsets.only(
                  left: mq.padding.left,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    navRail,
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(top: mq.padding.top),
                        child: companionPage,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          secondChild: ClipRect(
            child: Padding(
              padding: EdgeInsets.only(
                top: mq.padding.top,
                right: mq.padding.right,
              ),
              child: rightBookPage,
            ),
          ),
        );
      },
    );
  }

  Widget _buildDesktopReadingStage({
    required BuildContext context,
    required ReaderPalette palette,
    required bool hasOpenArticle,
    required String? rightTab,
    required String duoViewMode,
    required bool isTabletop,
    required double screenWidth,
    required VoidCallback? onBack,
    VoidCallback? onExpandSecondaryList,
    bool dockedLeftListVisible = false,
    bool backdropProvidedByParent = false,
  }) {
    final mq = MediaQuery.of(context);
    final isDesktopWindow = !kIsWeb &&
        (Platform.isMacOS || Platform.isWindows || Platform.isLinux) &&
        mq.padding.top == 0.0;
    final showRightPane = rightTab != null && screenWidth >= 980;
    final sheetMargin = backdropProvidedByParent
        ? EdgeInsets.zero
        : (isDesktopWindow
            ? EdgeInsets.fromLTRB(
                dockedLeftListVisible && hasOpenArticle ? 0.0 : 8.0,
                8.0,
                showRightPane ? 0.0 : 8.0,
                10.0,
              )
            : EdgeInsets.zero);
    final sheetRadius = backdropProvidedByParent
        ? BorderRadius.zero
        : (isDesktopWindow ? BorderRadius.circular(18) : BorderRadius.zero);

    final readerPane = NativeReadingPane(
      key: _sharedDuoReaderKey,
      isFoldableTabletop: isTabletop,
      onBack: onBack,
      onExpandSecondaryList: onExpandSecondaryList,
    );
    if (screenWidth < 980) {
      return _DuoBookRightReadingStage(
        palette: palette,
        hasOpenArticle: hasOpenArticle,
        isWebMode: duoViewMode == 'web',
        sheetMargin: sheetMargin,
        sheetBorderRadius: sheetRadius,
        backdropProvidedByParent: backdropProvidedByParent,
        inspectorTab: rightTab,
        onCloseInspector: () =>
            ref.read(rightInspectorTabProvider.notifier).state = null,
        readerPage: readerPane,
      );
    }
    if (!hasOpenArticle) {
      return readerPane;
    }
    return FrostedReadingScrollSheet(
      key: const ValueKey('frosted_reading_scroll_sheet'),
      palette: palette,
      margin: sheetMargin,
      borderRadius: sheetRadius,
      forceOpaqueInterior: duoViewMode == 'web',
      backdropProvidedByParent: backdropProvidedByParent,
      preserveCardFrameWhenOpaque: isDesktopWindow && !backdropProvidedByParent,
      child: readerPane,
    );
  }

  /// 3. iPad, iPhone duo Portrait Unfolded (`669x951`), macOS & Windows PC (`>= 600dp`):
  /// Full-bleed edge-to-edge unified sidebar (`y = 0 .. screenHeight`) + unclipped bottom scroll stage!
  Widget _buildDesktopAndTabletWorkspace({
    required ReaderPalette palette,
    required WorkspaceFilter filter,
    required ActiveDocumentState activeDoc,
    required bool sidebarCollapsed,
    required String? rightTab,
    required String duoViewMode,
    required bool isTabletop,
    required double screenWidth,
  }) {
    final secondaryCollapsed = ref.watch(secondaryListCollapsedProvider);
    final retainHomeCompanion =
        ref.watch(homeCompanionRetainedAfterTriageProvider);
    final isFullStageTab = filter.navTab == 'zen' ||
        filter.navTab == 'settings' ||
        filter.navTab == 'highlights' ||
        (filter.navTab == 'feeds' && activeDoc.selectedId == null) ||
        (filter.navTab == 'home' &&
            activeDoc.selectedId == null &&
            !retainHomeCompanion);
    final glassScope = MasterpieceGlassScope.of(context);
    final mq = MediaQuery.of(context);
    final duoState = ref.watch(duoShellStateProvider);
    final showSecondaryDockedPane = !sidebarCollapsed &&
        !secondaryCollapsed &&
        !isFullStageTab &&
        screenWidth >= 760;
    final hasOpenReadingDoc = activeDoc.selectedId != null &&
        (activeDoc.doc != null ||
            activeDoc.isLoadingBody ||
            activeDoc.error != null);
    final useUnifiedDockedPaper = showSecondaryDockedPane && hasOpenReadingDoc;
    final showRightPane = rightTab != null && screenWidth >= 980;
    final headerMetrics = DockedReadingHeaderMetrics.compute(
      mq: mq,
      duoState: duoState,
      hasRightPane: showRightPane,
    );
    final expandSecondaryCb =
        (!sidebarCollapsed && secondaryCollapsed && screenWidth >= 760)
            ? () =>
                ref.read(secondaryListCollapsedProvider.notifier).state = false
            : null;

    final mainColumn = Column(
      children: [
        if (sidebarCollapsed)
          FrostedGlassSurface(
            palette: palette,
            blurSigma: 22,
            opacityBoost: 0.05,
            showShadow: false,
            borderRadius: BorderRadius.zero,
            customFillColor: glassScope.enabled ? null : palette.sidebarBg,
            customBorderColor: Colors.transparent,
            child: Container(
              height: 44 + (_isMacOS ? 0.0 : mq.padding.top),
              padding: EdgeInsets.only(
                top: _isMacOS ? 0.0 : mq.padding.top,
                left: _isMacOS ? 78 : 12,
                right: 12,
              ),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: glassScope.enabled
                        ? palette.border.withValues(alpha: 0.35)
                        : palette.border,
                  ),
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
          ),
        Expanded(
          child: switch (filter.navTab) {
            'zen' => activeDoc.selectedId != null
                ? _buildDesktopReadingStage(
                    context: context,
                    palette: palette,
                    hasOpenArticle: true,
                    rightTab: rightTab,
                    duoViewMode: duoViewMode,
                    isTabletop: isTabletop,
                    screenWidth: screenWidth,
                    onBack: () => unawaited(_handleStepBack()),
                  )
                : SafeArea(
                    top: !_isMacOS && !sidebarCollapsed,
                    bottom: false,
                    left: false,
                    right: false,
                    child: ZenReadView(
                      key: _sharedDuoZenKey,
                      preferMainWorkspaceOnOpen: true,
                      onOpenDocument: (d) => ref
                          .read(activeDocumentProvider.notifier)
                          .selectDocument(d.id),
                    ),
                  ),
            'feeds' => activeDoc.selectedId != null
                ? _buildDesktopReadingStage(
                    context: context,
                    palette: palette,
                    hasOpenArticle: true,
                    rightTab: rightTab,
                    duoViewMode: duoViewMode,
                    isTabletop: isTabletop,
                    screenWidth: screenWidth,
                    onBack: () => unawaited(_handleStepBack()),
                    onExpandSecondaryList: expandSecondaryCb,
                    dockedLeftListVisible: showSecondaryDockedPane,
                    backdropProvidedByParent: useUnifiedDockedPaper,
                  )
                : RssFeedsWorkspaceView(
                    key: _sharedDuoFeedsKey,
                    onOpenDocument: (d) => ref
                        .read(activeDocumentProvider.notifier)
                        .selectDocument(d.id),
                  ),
            'settings' => SafeArea(
                top: !_isMacOS && !sidebarCollapsed,
                bottom: false,
                left: false,
                right: false,
                child: const SettingsView(),
              ),
            'highlights' => SafeArea(
                top: !_isMacOS && !sidebarCollapsed,
                bottom: false,
                left: false,
                right: false,
                child: const InspectorPanels(initialTab: 'notebook'),
              ),
            'home' => (activeDoc.selectedId != null || retainHomeCompanion)
                ? _buildDesktopReadingStage(
                    context: context,
                    palette: palette,
                    hasOpenArticle: hasOpenReadingDoc,
                    rightTab: rightTab,
                    duoViewMode: duoViewMode,
                    isTabletop: isTabletop,
                    screenWidth: screenWidth,
                    onBack: () => unawaited(_handleStepBack()),
                    onExpandSecondaryList: expandSecondaryCb,
                    dockedLeftListVisible: showSecondaryDockedPane,
                    backdropProvidedByParent: useUnifiedDockedPaper,
                  )
                : HomeFeedView(
                    key: _sharedDuoHomeKey,
                    onOpenDocument: (d) => ref
                        .read(activeDocumentProvider.notifier)
                        .selectDocument(d.id),
                  ),
            _ => screenWidth < 760 && activeDoc.selectedId == null
                ? DocumentListPane(
                    key: _sharedDuoLibraryKey,
                    isDockedSidebar: !sidebarCollapsed,
                    onDocumentSelected: (d) => ref
                        .read(activeDocumentProvider.notifier)
                        .selectDocument(d.id),
                  )
                : _buildDesktopReadingStage(
                    context: context,
                    palette: palette,
                    hasOpenArticle: hasOpenReadingDoc,
                    rightTab: rightTab,
                    duoViewMode: duoViewMode,
                    isTabletop: isTabletop,
                    screenWidth: screenWidth,
                    onBack: screenWidth < 760
                        ? () => unawaited(_handleStepBack())
                        : null,
                    onExpandSecondaryList: expandSecondaryCb,
                    dockedLeftListVisible: showSecondaryDockedPane,
                    backdropProvidedByParent: useUnifiedDockedPaper,
                  ),
          },
        ),
      ],
    );

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!sidebarCollapsed)
          _SideNavigationRail(
            palette: palette,
            currentTab: filter.navTab,
            isMacOS: _isMacOS,
            onSelectTab: _selectMainWorkspaceTab,
            onAddUrl: _showSaveUrlDialog,
            onCommandPalette: _showCommandPalette,
          ),
        Expanded(
          child: showSecondaryDockedPane
              ? () {
                  final defaultDocListWidth =
                      screenWidth >= 1200 ? 420.0 : 360.0;
                  final activeDocListWidth =
                      (_docListWidth ?? defaultDocListWidth)
                          .clamp(180.0, screenWidth * 0.48);
                  final splitStage = GallerySplitStage(
                    palette: palette,
                    fixedExtent: activeDocListWidth,
                    minExtent: 180.0,
                    collapseTriggerExtent: 184.0,
                    onCollapseRequested: () {
                      ref.read(secondaryListCollapsedProvider.notifier).state =
                          true;
                    },
                    gutterWidth: useUnifiedDockedPaper ? 1.0 : 0.0,
                    showVerticalHairline: useUnifiedDockedPaper,
                    hideCapsuleUntilHover: useUnifiedDockedPaper,
                    topHitClearance: mq.padding.top + 54.0,
                    bottomHitClearance: 20.0,
                    handleKey: const ValueKey('desktop_doc_list_split_handle'),
                    onDragDelta: (dx) {
                      setState(() {
                        _docListWidth =
                            ((_docListWidth ?? defaultDocListWidth) + dx)
                                .clamp(180.0, screenWidth * 0.48);
                      });
                    },
                    onDoubleTapReset: () {
                      setState(() => _docListWidth = null);
                    },
                    firstChild: switch (filter.navTab) {
                      'home' => HomeReadingCompanionPane(
                          onOpenDocument: (d) => ref
                              .read(activeDocumentProvider.notifier)
                              .selectDocument(d.id),
                          onCollapsePane: () => ref
                              .read(secondaryListCollapsedProvider.notifier)
                              .state = true,
                        ),
                      'feeds' => RssFeedsWorkspaceView(
                          key: _sharedDuoFeedsKey,
                          forceCompactListOnly: true,
                          isDockedSidebar: true,
                          onOpenDocument: (d) => ref
                              .read(activeDocumentProvider.notifier)
                              .selectDocument(d.id),
                        ),
                      _ => DocumentListPane(
                          key: _sharedDuoLibraryKey,
                          isDockedSidebar: true,
                          onCollapsePane: () => ref
                              .read(secondaryListCollapsedProvider.notifier)
                              .state = true,
                          onDocumentSelected: (d) => ref
                              .read(activeDocumentProvider.notifier)
                              .selectDocument(d.id),
                        ),
                    },
                    secondChild: mainColumn,
                  );

                  if (!useUnifiedDockedPaper) {
                    return splitStage;
                  }
                  return UnifiedTwoPaneReadingSheet(
                    key: const ValueKey('unified_docked_reading_paper'),
                    palette: palette,
                    metrics: headerMetrics,
                    forceOpaqueInterior:
                        duoViewMode == 'web' && rightTab == null,
                    child: DockedReadingPaperScope(
                      metrics: headerMetrics,
                      child: splitStage,
                    ),
                  );
                }()
              : mainColumn,
        ),
        if (showRightPane) ...[
          PaneSplitCapsuleDivider(
            palette: palette,
            width: 10.0,
            onDragDelta: (dx) {
              setState(() {
                _rightPaneWidth =
                    (_rightPaneWidth - dx).clamp(280.0, screenWidth * 0.40);
              });
            },
            onDoubleTapReset: () {
              ReaderHaptics.mediumConfirm();
              setState(() => _rightPaneWidth = 350.0);
            },
          ),
          SizedBox(
            width: _rightPaneWidth,
            child: FrostedReadingScrollSheet(
              key: const ValueKey('desktop_right_inspector_sheet'),
              palette: palette,
              margin: headerMetrics.isDesktopWindow
                  ? EdgeInsets.fromLTRB(
                      0,
                      headerMetrics.sheetTop,
                      8.0,
                      headerMetrics.sheetBottom,
                    )
                  : EdgeInsets.fromLTRB(
                      0,
                      mq.padding.top > 0 ? mq.padding.top + 4.0 : 8.0,
                      8.0,
                      0.0,
                    ),
              borderRadius: headerMetrics.isDesktopWindow
                  ? BorderRadius.circular(headerMetrics.sheetRadius)
                  : const BorderRadius.vertical(top: Radius.circular(18)),
              preserveCardFrameWhenOpaque: headerMetrics.isDesktopWindow,
              child: InspectorPanels(
                initialTab: rightTab,
                compactClose: true,
                dockedDesktopCard: headerMetrics.isDesktopWindow,
                onClose: () =>
                    ref.read(rightInspectorTabProvider.notifier).state = null,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// Right / single reading stage across iPhone duo, phones, foldables & compact tablets:
/// Hosts `NativeReadingPane` permanently alive underneath (`Offstage`) and switches smoothly to
/// `AI 导师 / 划线笔记 / 文章信息` inside the same rounded `FrostedReadingScrollSheet`!
class _DuoBookRightReadingStage extends StatefulWidget {
  final ReaderPalette palette;
  final Widget readerPage;
  final String? inspectorTab;
  final VoidCallback onCloseInspector;
  final bool hasOpenArticle;
  final bool isWebMode;
  final EdgeInsetsGeometry sheetMargin;
  final BorderRadius sheetBorderRadius;
  final bool backdropProvidedByParent;
  final bool enableOuterImmersiveChrome;
  final String verticalBarEdge;
  final bool isImmersiveChromeHidden;
  final ValueChanged<bool>? onSetImmersiveChromeHidden;

  const _DuoBookRightReadingStage({
    required this.palette,
    required this.readerPage,
    required this.inspectorTab,
    required this.onCloseInspector,
    this.hasOpenArticle = true,
    this.isWebMode = false,
    this.sheetMargin = EdgeInsets.zero,
    this.sheetBorderRadius = const BorderRadius.all(Radius.circular(22)),
    this.backdropProvidedByParent = false,
    this.enableOuterImmersiveChrome = false,
    this.verticalBarEdge = 'trailing',
    this.isImmersiveChromeHidden = false,
    this.onSetImmersiveChromeHidden,
  });

  @override
  State<_DuoBookRightReadingStage> createState() =>
      _DuoBookRightReadingStageState();
}

class _DuoBookRightReadingStageState extends State<_DuoBookRightReadingStage> {
  double _downScrollAccum = 0.0;

  bool _handleScrollNotification(ScrollNotification n) {
    if (!widget.enableOuterImmersiveChrome) return false;
    if (n.metrics.axis != Axis.vertical) return false;
    if (n is ScrollStartNotification) {
      _downScrollAccum = 0.0;
    } else if (n is ScrollUpdateNotification) {
      final delta = n.scrollDelta ?? 0.0;
      if (delta > 0 && n.metrics.pixels > 24.0) {
        _downScrollAccum += delta;
        if (_downScrollAccum >= 28.0 && !widget.isImmersiveChromeHidden) {
          _downScrollAccum = 0.0;
          widget.onSetImmersiveChromeHidden?.call(true);
        }
      } else if (delta < 0) {
        // Pure scroll-to-hide + tap-to-reveal: never auto-pop buttons on upward scroll.
        _downScrollAccum = 0.0;
      }
    }
    return false;
  }

  void _revealChrome() {
    ReaderHaptics.lightTap();
    widget.onSetImmersiveChromeHidden?.call(false);
  }

  @override
  Widget build(BuildContext context) {
    final showInspector = widget.inspectorTab != null;
    final stackBody = Stack(
      fit: StackFit.expand,
      children: [
        Offstage(
          offstage: showInspector,
          child: widget.readerPage,
        ),
        if (showInspector)
          Positioned.fill(
            child: InspectorPanels(
              key: const ValueKey('duo_right_inpane_inspector'),
              initialTab: widget.inspectorTab!,
              onClose: widget.onCloseInspector,
            ),
          ),
      ],
    );

    final Widget interactiveBody = widget.enableOuterImmersiveChrome
        ? NotificationListener<ScrollNotification>(
            onNotification: _handleScrollNotification,
            child: stackBody,
          )
        : stackBody;

    final Widget stage = (!widget.hasOpenArticle && !showInspector)
        ? interactiveBody
        : FrostedReadingScrollSheet(
            key: const ValueKey('frosted_reading_scroll_sheet'),
            palette: widget.palette,
            margin: widget.sheetMargin,
            borderRadius: widget.sheetBorderRadius,
            forceOpaqueInterior: widget.isWebMode && !showInspector,
            backdropProvidedByParent: widget.backdropProvidedByParent,
            child: interactiveBody,
          );

    final showRevealHandle =
        widget.enableOuterImmersiveChrome && widget.isImmersiveChromeHidden;
    final isLeading = widget.verticalBarEdge == 'leading';
    // Always keep the same Stack topology so toggling chrome visibility never unmounts/rebuilds
    // `FrostedReadingScrollSheet` or resets reading scroll position!
    return Stack(
      fit: StackFit.expand,
      children: [
        stage,
        if (showRevealHandle)
          Positioned(
            top: 196,
            height: 112,
            width: 24,
            right: isLeading ? null : 0,
            left: isLeading ? 0 : null,
            child: GestureDetector(
              key: const ValueKey('duo_outer_edge_reveal_handle'),
              behavior: HitTestBehavior.opaque,
              onTap: _revealChrome,
              onHorizontalDragEnd: (details) {
                final vx = details.primaryVelocity ?? 0.0;
                final swipedInward = isLeading ? vx > 80.0 : vx < -80.0;
                if (swipedInward) {
                  _revealChrome();
                }
              },
              child: Align(
                alignment:
                    isLeading ? Alignment.centerLeft : Alignment.centerRight,
                child: Container(
                  margin: EdgeInsets.only(
                    left: isLeading ? 4 : 0,
                    right: isLeading ? 0 : 4,
                  ),
                  width: 3.5,
                  height: 36,
                  decoration: BoxDecoration(
                    color: widget.palette.textSecondary.withValues(alpha: 0.28),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
            ),
          ),
      ],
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

/// Sleek Linear-style vertical rail (never overflows, traffic-light safe on macOS, Optical Frosted Glass over World Masterpiece)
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
    final glassScope = MasterpieceGlassScope.of(context);
    final activeLoc =
        ref.watch(workspaceFilterProvider.select((f) => f.location));
    final items = const [
      ('home', '首页', LucideIcons.compass),
      ('library', '文库', LucideIcons.inbox),
      ('feeds', '订阅', LucideIcons.rss),
      ('zen', '禅读', LucideIcons.sparkles),
      ('highlights', '笔记', LucideIcons.bookOpenCheck),
      ('settings', '设置', LucideIcons.settings),
    ];

    bool isItemSelected(String id) {
      if (id == 'feeds') {
        return currentTab == 'feeds' ||
            currentTab == 'feed' ||
            (currentTab == 'library' && activeLoc == 'feed');
      }
      if (id == 'library') {
        return currentTab == 'library' && activeLoc != 'feed';
      }
      return currentTab == id;
    }

    final mq = MediaQuery.of(context);
    final topPad =
        isMacOS ? 38.0 : (mq.padding.top > 0 ? mq.padding.top + 8.0 : 14.0);
    final bottomPad = mq.padding.bottom > 0 ? mq.padding.bottom + 8.0 : 14.0;
    final primaryRailGlassColor = glassScope.enabled
        ? (palette.isDark
            ? Color.lerp(palette.sidebarBg, Colors.black, 0.22)!
                .withValues(alpha: (glassScope.glassOpacity + 0.08).clamp(0.76, 0.95))
            : Color.lerp(palette.sidebarBg, Colors.black, 0.03)!
                .withValues(alpha: (glassScope.glassOpacity + 0.07).clamp(0.76, 0.95)))
        : palette.sidebarBg;

    final railBody = Container(
      width: 64 + mq.padding.left,
      decoration: BoxDecoration(
        color: primaryRailGlassColor,
        border: Border(
          right: BorderSide(
            width: 0.6,
            color: glassScope.enabled
                ? palette.border.withValues(alpha: 0.36)
                : palette.border,
          ),
        ),
      ),
      padding: EdgeInsets.fromLTRB(mq.padding.left, topPad, 0, bottomPad),
      child: Column(
        children: [
          Tooltip(
            message: '命令面板 (⌘K / Ctrl+K)',
            child: InkWell(
              key: const ValueKey('sidebar_brand_logo_btn'),
              borderRadius: BorderRadius.circular(10),
              onTap: onCommandPalette,
              child: Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black
                          .withValues(alpha: palette.isDark ? 0.36 : 0.14),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                clipBehavior: Clip.antiAlias,
                child: Image.asset(
                  'assets/brand/readerq_icon.png',
                  width: 38,
                  height: 38,
                  fit: BoxFit.cover,
                  filterQuality: FilterQuality.high,
                  errorBuilder: (_, __, ___) => Container(
                    color: palette.accent,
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
            ),
          ),
          const SizedBox(height: 10),
          IconButton(
            tooltip: '收录新链接 (⌘N / Ctrl+N)',
            onPressed: onAddUrl,
            icon: Icon(LucideIcons.plus, size: 18, color: palette.textPrimary),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              children: [
                for (final (id, label, icon) in items)
                  Builder(
                    builder: (context) {
                      final selected = isItemSelected(id);
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(10),
                          onTap: () => onSelectTab(id),
                          child: Container(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            decoration: BoxDecoration(
                              color: selected
                                  ? (glassScope.enabled
                                      ? palette.glassSelectedFill(
                                          glassScope.glassOpacity)
                                      : palette.accentSoft)
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  icon,
                                  size: 19,
                                  color: selected
                                      ? palette.accent
                                      : palette.textSecondary,
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  label,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: selected
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    color: selected
                                        ? palette.accent
                                        : palette.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
              ],
            ),
          ),
          IconButton(
            tooltip: '同步 Readwise (⌘⇧S / Ctrl+Shift+S)',
            onPressed: () =>
                ref.read(syncControllerProvider.notifier).startSync(),
            icon: Icon(LucideIcons.refreshCw,
                size: 17, color: palette.textSecondary),
          ),
          IconButton(
            tooltip: '切换阅读主题 (⌘⇧L / Ctrl+Shift+L)',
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

    if (!glassScope.enabled) {
      return railBody;
    }
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
        child: railBody,
      ),
    );
  }
}

/// 5-Tab Floating Frosted-Glass Capsule Bar for Regular iPhone & Android ColorOS Slab Phone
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
    final glassScope = MasterpieceGlassScope.of(context);
    const tabs = [
      ('home', '首页', LucideIcons.compass),
      ('library', '文库', LucideIcons.inbox),
      ('zen', '禅读', LucideIcons.sparkles),
      ('feeds', '订阅', LucideIcons.rss),
      ('settings', '设置', LucideIcons.settings),
    ];

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
        child: FrostedGlassSurface(
          palette: palette,
          blurSigma: 26,
          opacityBoost: 0.06,
          borderRadius: BorderRadius.circular(999),
          customFillColor: glassScope.enabled ? null : palette.surfaceElevated,
          child: SizedBox(
            height: 58,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                for (final (id, label, icon) in tabs)
                  Expanded(
                    child: InkWell(
                      borderRadius: BorderRadius.circular(999),
                      onTap: () => onSelectTab(id),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 14, vertical: 4),
                            decoration: BoxDecoration(
                              color: currentTab == id
                                  ? (glassScope.enabled
                                      ? palette.glassSelectedFill(
                                          glassScope.glassOpacity)
                                      : palette.accentSoft)
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Icon(
                              icon,
                              size: 18.5,
                              color: currentTab == id
                                  ? palette.accent
                                  : palette.textSecondary,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            label,
                            style: TextStyle(
                              fontSize: 10.8,
                              fontWeight: currentTab == id
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              color: currentTab == id
                                  ? palette.accent
                                  : palette.textSecondary,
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
    final bucketName = switch (syncState.activeBucket) {
      'inbox' => '收件箱',
      'later' => '稍后阅读',
      'archive' => '归档',
      'feed' => 'RSS 订阅',
      _ => '文章',
    };
    final countSuffix = syncState.total > 0
        ? ' ${syncState.fetched}/${syncState.total}'
        : (syncState.fetched > 0 ? ' ${syncState.fetched}' : '');
    final phaseLabel = switch (syncState.phase) {
      'outbox' => '正在实时回写变更...',
      'documents' => syncState.activeBucket != null
          ? '同步$bucketName$countSuffix'
          : '增量同步文章$countSuffix',
      'highlights' => syncState.total > 0
          ? '同步划线与批注 (第 ${syncState.fetched}/${syncState.total} 批)'
          : '同步划线与批注$countSuffix',
      'reconcile' => '核对云端清单$countSuffix',
      'prefetch' => '离线下载$bucketName$countSuffix',
      'offline_bucket' => '离线下载$bucketName$countSuffix',
      _ => '正在极速增量同步...',
    };
    return FrostedGlassSurface(
      palette: palette,
      blurSigma: 24,
      opacityBoost: 0.08,
      borderRadius: BorderRadius.circular(999),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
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
            borderRadius: BorderRadius.circular(999),
            child: Icon(LucideIcons.x, size: 14, color: palette.textMuted),
          ),
        ],
      ),
    );
  }
}

class _FloatingTtsMiniBar extends ConsumerWidget {
  final ReaderPalette palette;
  final TtsPlaybackState state;
  final TtsAudiobookController controller;

  const _FloatingTtsMiniBar({
    required this.palette,
    required this.state,
    required this.controller,
  });

  Future<void> _showQuickVoicePickerSheet(
    BuildContext context,
    WidgetRef ref,
  ) async {
    ReaderHaptics.lightTap();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: false,
      constraints: const BoxConstraints(maxWidth: double.infinity),
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.28),
      builder: (sheetCtx) {
        return Consumer(
          builder: (sheetCtx, sheetRef, _) {
            final livePalette = sheetRef.watch(paletteProvider);
            final settings = sheetRef.watch(settingsProvider);
            final duoState = sheetRef.watch(duoShellStateProvider);
            final mq = MediaQuery.of(sheetCtx);
            final duoSafe = duoState.modalHorizontalSafePadding(mq);
            final bottomSafe =
                mq.padding.bottom > 14.0 ? mq.padding.bottom : 14.0;

            return ValueListenableBuilder<TtsPlaybackState>(
              valueListenable: controller,
              builder: (_, liveState, __) {
                final curProv = liveState.activeProvider;
                final curVoice = liveState.activeVoice;
                final presets = TtsVoiceCatalog.presetsForProvider(curProv);

                final engines = <(String id, String label, IconData icon)>[
                  ('edge', 'Edge 真人', LucideIcons.sparkles),
                  ('openai_tts', 'AI 语音', LucideIcons.cpu),
                  ('doubao_tts', '豆包语音', LucideIcons.audioLines),
                  if (TtsVoiceCatalog.isZonosSupportedPlatform)
                    ('zonos_local', '本地真人', LucideIcons.hardDriveDownload),
                  ('system_offline', '离线高阶', LucideIcons.smartphone),
                ];

                return Padding(
                  padding: duoSafe,
                  child: Align(
                    alignment: Alignment.bottomCenter,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: 560,
                      maxHeight: mq.size.height * 0.68,
                    ),
                    child: MasterpieceGlassScope(
                      enabled: settings.isWallpaperEnabled,
                      glassOpacity:
                          settings.readerGlassOpacity.clamp(0.80, 0.94),
                      wallpaperMode: settings.wallpaperMode,
                      child: FrostedGlassSurface(
                        key: const ValueKey('tts_voice_picker_sheet'),
                        palette: livePalette,
                        blurSigma: 30,
                        opacityBoost: 0.08,
                        borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(24),
                        ),
                        padding: EdgeInsets.fromLTRB(
                          18,
                          10,
                          18,
                          bottomSafe + 6,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Center(
                              child: Container(
                                width: 38,
                                height: 4.5,
                                decoration: BoxDecoration(
                                  color: livePalette.textMuted
                                      .withValues(alpha: 0.36),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                              ),
                            ),
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                Icon(
                                  LucideIcons.headphones,
                                  size: 16,
                                  color: livePalette.accent,
                                ),
                                const SizedBox(width: 7),
                                Expanded(
                                  child: Text(
                                    '切换超拟人朗读引擎与音色',
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w800,
                                      color: livePalette.textPrimary,
                                    ),
                                  ),
                                ),
                                Text(
                                  '换音色即时无缝生效',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: livePalette.textMuted,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: [
                                  for (final eng in engines) ...[
                                    GestureDetector(
                                      key: ValueKey('tts_eng_chip_${eng.$1}'),
                                      behavior: HitTestBehavior.opaque,
                                      onTap: () {
                                        ReaderHaptics.selectionTick(
                                          bypassThrottle: true,
                                        );
                                        final defVoice = eng.$1 == 'zonos_local'
                                            ? (settings.ttsZonosVoice.trim().isEmpty
                                                ? TtsVoiceCatalog
                                                    .defaultVoiceForProvider(
                                                    eng.$1,
                                                  )
                                                : settings.ttsZonosVoice.trim())
                                            : TtsVoiceCatalog
                                                .defaultVoiceForProvider(
                                                eng.$1,
                                              );
                                        controller.switchVoiceAndProvider(
                                          provider: eng.$1,
                                          voice: defVoice,
                                        );
                                      },
                                      child: Container(
                                        margin: const EdgeInsets.only(right: 8),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 7,
                                        ),
                                        decoration: BoxDecoration(
                                          color: curProv == eng.$1
                                              ? livePalette.accent
                                              : livePalette.surfaceElevated,
                                          borderRadius:
                                              BorderRadius.circular(999),
                                          border: Border.all(
                                            color: curProv == eng.$1
                                                ? livePalette.accent
                                                : livePalette.border,
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              eng.$3,
                                              size: 13,
                                              color: curProv == eng.$1
                                                  ? Colors.white
                                                  : livePalette.textSecondary,
                                            ),
                                            const SizedBox(width: 5),
                                            Text(
                                              eng.$2,
                                              style: TextStyle(
                                                fontSize: 12.2,
                                                fontWeight: FontWeight.w700,
                                                color: curProv == eng.$1
                                                    ? Colors.white
                                                    : livePalette.textPrimary,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            const SizedBox(height: 12),
                            if (presets.isEmpty)
                              Container(
                                padding: const EdgeInsets.all(14),
                                decoration: BoxDecoration(
                                  color: livePalette.surfaceElevated
                                      .withValues(alpha: 0.65),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(color: livePalette.border),
                                ),
                                child: Text(
                                  '已启用系统离线高阶语音，将自动优选当前设备已安装的 Siri / Enhanced 增强高品质声线，完全无需联网。',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    height: 1.5,
                                    color: livePalette.textSecondary,
                                  ),
                                ),
                              )
                            else
                              Flexible(
                                child: SingleChildScrollView(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      for (final v in presets) ...[
                                        GestureDetector(
                                          key: ValueKey('tts_voice_opt_${v.id}'),
                                          behavior: HitTestBehavior.opaque,
                                          onTap: () {
                                            ReaderHaptics.lightTap();
                                            controller.switchVoiceAndProvider(
                                              provider: v.provider,
                                              voice: v.id,
                                            );
                                            Navigator.of(sheetCtx).pop();
                                          },
                                          child: Container(
                                            margin: const EdgeInsets.only(
                                              bottom: 8,
                                            ),
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 12,
                                              vertical: 10,
                                            ),
                                            decoration: BoxDecoration(
                                              color: curVoice == v.id
                                                  ? livePalette.accentSoft
                                                  : livePalette.surfaceElevated
                                                      .withValues(alpha: 0.65),
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                              border: Border.all(
                                                color: curVoice == v.id
                                                    ? livePalette.accent
                                                    : livePalette.border,
                                                width:
                                                    curVoice == v.id ? 1.4 : 1,
                                              ),
                                            ),
                                            child: Row(
                                              children: [
                                                Expanded(
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    children: [
                                                      Row(
                                                        children: [
                                                          Flexible(
                                                            child: Text(
                                                              v.name,
                                                              maxLines: 1,
                                                              overflow:
                                                                  TextOverflow
                                                                      .ellipsis,
                                                              style: TextStyle(
                                                                fontSize: 13.2,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w700,
                                                                color: livePalette
                                                                    .textPrimary,
                                                              ),
                                                            ),
                                                          ),
                                                          const SizedBox(
                                                            width: 6,
                                                          ),
                                                          Container(
                                                            padding:
                                                                const EdgeInsets
                                                                    .symmetric(
                                                              horizontal: 6,
                                                              vertical: 1.5,
                                                            ),
                                                            decoration:
                                                                BoxDecoration(
                                                              color: livePalette
                                                                  .accentSoft,
                                                              borderRadius:
                                                                  BorderRadius
                                                                      .circular(
                                                                        999,
                                                                      ),
                                                            ),
                                                            child: Text(
                                                              v.badge,
                                                              style: TextStyle(
                                                                fontSize: 10,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w700,
                                                                color:
                                                                    livePalette
                                                                        .accent,
                                                              ),
                                                            ),
                                                          ),
                                                        ],
                                                      ),
                                                      const SizedBox(height: 2),
                                                      Text(
                                                        v.subtitle,
                                                        style: TextStyle(
                                                          fontSize: 11.5,
                                                          color: livePalette
                                                              .textMuted,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                                if (curVoice == v.id)
                                                  Icon(
                                                    LucideIcons.check,
                                                    size: 16,
                                                    color: livePalette.accent,
                                                  ),
                                              ],
                                            ),
                                          ),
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
                ),
                );
              },
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isFollowing = ref.watch(ttsFollowScrollActiveProvider);
    final activeDocId =
        ref.watch(activeDocumentProvider.select((s) => s.selectedId));
    final curViewMode = ref.watch(duoReaderViewModeProvider);
    final isViewingSpokenTarget =
        activeDocId == state.documentId && curViewMode == state.sourceMode;
    final isDetached = !isFollowing || !isViewingSpokenTarget;

    void resumeFollowSpokenParagraph() {
      ReaderHaptics.lightTap();
      final docId = state.documentId;
      if (docId != null && activeDocId != docId) {
        unawaited(
          ref.read(activeDocumentProvider.notifier).selectDocument(docId),
        );
      }
      ref.read(duoReaderViewModeProvider.notifier).state = state.sourceMode;
      ref.read(ttsFollowScrollActiveProvider.notifier).state = true;
      ref.read(ttsRefocusRequestProvider.notifier).state++;
    }

    const acousticCyan = Color(0xFF0891B2);
    final acousticFg =
        palette.isDark ? const Color(0xFF22D3EE) : acousticCyan;
    final subtitleText = state.isBuffering
        ? '正在合成自然段 ${state.currentBlockIndex + 1} / ${state.totalBlocks}...'
        : (isDetached
            ? '已暂离跟读 · 点此回到第 ${state.currentBlockIndex + 1} 段'
            : '${state.sourceMode == "blog" ? "AI博客" : "段落"} ${state.currentBlockIndex + 1} / ${state.totalBlocks}${state.usingOfflineFallback ? " · 离线音色" : ""} · 跟读中');

    return FrostedGlassSurface(
      palette: palette,
      blurSigma: 26,
      opacityBoost: 0.08,
      borderRadius: BorderRadius.circular(18),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: GestureDetector(
              key: const ValueKey('floating_tts_refocus_area'),
              behavior: HitTestBehavior.opaque,
              onTap: resumeFollowSpokenParagraph,
              child: Row(
                children: [
                  if (state.isBuffering)
                    SizedBox(
                      width: 17,
                      height: 17,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: acousticFg,
                      ),
                    )
                  else
                    Icon(
                      isDetached
                          ? LucideIcons.locateFixed
                          : LucideIcons.audioLines,
                      size: 18,
                      color: acousticFg,
                    ),
                  const SizedBox(width: 9),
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
                            fontSize: 12.3,
                            fontWeight: FontWeight.w600,
                            color: palette.textPrimary,
                          ),
                        ),
                        Text(
                          subtitleText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10.8,
                            fontWeight:
                                isDetached ? FontWeight.w700 : FontWeight.w500,
                            color: isDetached ? acousticFg : palette.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (isDetached) ...[
            const SizedBox(width: 4),
            GestureDetector(
              key: const ValueKey('floating_tts_refocus_btn'),
              behavior: HitTestBehavior.opaque,
              onTap: resumeFollowSpokenParagraph,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: acousticFg.withValues(
                    alpha: palette.isDark ? 0.22 : 0.14,
                  ),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: acousticFg.withValues(alpha: 0.45),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      LucideIcons.locateFixed,
                      size: 11.5,
                      color: acousticFg,
                    ),
                    const SizedBox(width: 3),
                    Text(
                      '回跟读',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: acousticFg,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(width: 4),
          GestureDetector(
            key: const ValueKey('floating_tts_voice_btn'),
            behavior: HitTestBehavior.opaque,
            onTap: () => _showQuickVoicePickerSheet(context, ref),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: palette.accentSoft,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: palette.accent.withValues(alpha: 0.30),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(LucideIcons.mic, size: 11.5, color: palette.accent),
                  const SizedBox(width: 3),
                  Text(
                    state.voiceBadgeText,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: palette.accent,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 2),
          TextButton(
            style: TextButton.styleFrom(
              minimumSize: const Size(38, 32),
              padding: const EdgeInsets.symmetric(horizontal: 6),
            ),
            onPressed: () {
              const speeds = [1.0, 1.15, 1.25, 1.5, 1.75, 2.0, 0.85];
              final curIdx = speeds.indexWhere(
                (s) => (s - state.speed).abs() < 0.04,
              );
              final next = speeds[(curIdx + 1) % speeds.length];
              controller.setSpeed(next);
            },
            child: Text(
              '${state.speed.toStringAsFixed(state.speed * 100 % 25 == 0 && state.speed * 10 % 1 == 0 ? 1 : 2)}x',
              style: TextStyle(
                fontSize: 11.8,
                fontWeight: FontWeight.w700,
                color: palette.accent,
              ),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: Icon(
              LucideIcons.chevronLeft,
              size: 17,
              color: palette.textPrimary,
            ),
            onPressed: () => controller.skipDelta(-1),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: Icon(
              state.isPlaying || state.isBuffering
                  ? LucideIcons.pause
                  : LucideIcons.play,
              size: 17,
              color: palette.accent,
            ),
            onPressed: controller.togglePauseResume,
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: Icon(
              LucideIcons.chevronRight,
              size: 17,
              color: palette.textPrimary,
            ),
            onPressed: () => controller.skipDelta(1),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: Icon(LucideIcons.x, size: 15, color: palette.textMuted),
            onPressed: controller.stop,
          ),
        ],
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

    final parentContext = Navigator.of(context).context;
    final actions = <(String, String, IconData, VoidCallback)>[
      if (_query.trim().isNotEmpty)
        (
          '向全库 RAG 智能体提问：「${_query.trim()}」',
          'Enter',
          LucideIcons.sparkles,
          () {
            final q = _query.trim();
            Navigator.pop(context);
            showGlobalAgentHubDialog(parentContext, initialPrompt: q);
          }
        ),
      (
        '唤起全库可溯源智能体 (Codex × Readwise MCP)',
        '$modKey⇧A',
        LucideIcons.bot,
        () {
          Navigator.pop(context);
          showGlobalAgentHubDialog(parentContext);
        }
      ),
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
        '打开 RSS 订阅源目录树与最新动态',
        'RSS',
        LucideIcons.rss,
        () {
          Navigator.pop(context);
          ref
              .read(workspaceFilterProvider.notifier)
              .update((s) => s.copyWith(navTab: 'feeds'));
        }
      ),
      (
        '立即增量同步 Readwise 文库',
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

    final settings = ref.watch(settingsProvider);
    final duoSafe = ref
        .watch(duoShellStateProvider)
        .modalHorizontalSafePadding(MediaQuery.of(context));
    return MasterpieceGlassScope(
      enabled: settings.isWallpaperEnabled,
      glassOpacity: settings.wallpaperGlassOpacity,
      wallpaperMode: settings.wallpaperMode,
      child: Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        insetPadding: EdgeInsets.fromLTRB(
          20 + duoSafe.left,
          24,
          20 + duoSafe.right,
          24,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 540, maxHeight: 440),
          child: FrostedGlassSurface(
            palette: palette,
            blurSigma: 28,
            opacityBoost: 0.05,
            borderRadius: BorderRadius.circular(18),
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
        ),
      ),
    );
  }
}

/// Refined editorial launch splash shown briefly while local workspace initializes.
class _ReaderQLaunchSplash extends StatelessWidget {
  final ReaderPalette palette;

  const _ReaderQLaunchSplash({required this.palette});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: const ValueKey('readerq_launch_splash'),
      backgroundColor: palette.background,
      body: Container(
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: const Alignment(0, -0.18),
            radius: 0.85,
            colors: [
              palette.accent.withValues(alpha: palette.isDark ? 0.14 : 0.08),
              palette.background,
            ],
          ),
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(20),
                  boxShadow: [
                    BoxShadow(
                      color: palette.accent.withValues(
                        alpha: palette.isDark ? 0.28 : 0.18,
                      ),
                      blurRadius: 24,
                      spreadRadius: 1,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(20),
                  child: Image.asset(
                    'assets/brand/readerq_icon.png',
                    width: 72,
                    height: 72,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => Container(
                      color: palette.accent,
                      alignment: Alignment.center,
                      child: const Text(
                        'Q',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 32,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Text(
                'ReaderQ',
                style: TextStyle(
                  fontSize: 21,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.4,
                  color: palette.textPrimary,
                ),
              ),
              const SizedBox(height: 14),
              SizedBox(
                width: 108,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    minHeight: 3,
                    backgroundColor: palette.border.withValues(alpha: 0.55),
                    valueColor: AlwaysStoppedAnimation<Color>(palette.accent),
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
