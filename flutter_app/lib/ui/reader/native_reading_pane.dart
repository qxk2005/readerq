import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show
        ClearSelectionEvent,
        DirectionallyExtendSelectionEvent,
        GranularlyExtendSelectionEvent,
        LeaderLayer,
        RenderProxyBox,
        ScrollDirection,
        SelectParagraphSelectionEvent,
        SelectWordSelectionEvent,
        Selectable,
        SelectedContent,
        SelectionEdgeUpdateEvent,
        SelectionEvent,
        SelectionEventType,
        SelectionExtendDirection,
        SelectionGeometry,
        SelectionPoint,
        SelectionRegistrar,
        SelectionRegistrant,
        SelectionResult,
        SelectionStatus,
        SelectionUtils;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import '../common/native_latex_math.dart';
import '../common/native_markdown_view.dart';
import '../common/tag_capsule_editor.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:readerq_ffi/readerq_ffi.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:super_sliver_list/super_sliver_list.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../models/reader_models.dart';
import '../../services/ios_duo_shell_service.dart';
import '../../services/reader_haptics.dart';
import '../../services/tts_audiobook_service.dart';
import '../../state/app_providers.dart';
import '../../theme/reader_theme.dart';
import '../agent/unified_agent_hub.dart' show pendingOpenQuestDocIdProvider;
import '../agent/visual_studio_dialog.dart';
import '../agent/work_radar_sheet.dart';
import '../quest/article_quest_dialog.dart';
import '../common/masterpiece_glass.dart';
import '../video/video_studio_pane.dart';
import 'desktop_margin_notes.dart';
import 'duo_article_companion_cover.dart';
import 'inspector_panels.dart';
import 'reading_more_grid_sheet.dart';

/// 120Hz Native Smart Reading Engine for ReaderQ 2.0 across all 6 terminals:
/// - `原文精读` (`reader`): `SuperSliverList` AST + `Math.tex` + Highlight spans + Dual Selection/Picker Highlighting
/// - `AI 深度博客` (`blog`): Streaming AI Blog generator + Native AST renderer
/// - `原网页视图` (`web`): Lazy isolated `WebViewWidget`
/// - Automatic delegation to `VideoStudioPane` when `doc.meta.isVideo`!
class NativeReadingPane extends ConsumerStatefulWidget {
  final VoidCallback? onBack;
  final VoidCallback? onExpandSecondaryList;
  final bool isFoldableTabletop;
  final bool hideTopToolbar;
  final bool externalVideoStageHosted;
  @visibleForTesting
  final DocWorkInsightModel? initialWorkInsight;
  @visibleForTesting
  final bool initialAnalyzingWorkInsight;
  @visibleForTesting
  final DocWorkInsightModel? initialPendingReadyWorkInsight;

  const NativeReadingPane({
    super.key,
    this.onBack,
    this.onExpandSecondaryList,
    this.isFoldableTabletop = false,
    this.hideTopToolbar = false,
    this.externalVideoStageHosted = false,
    this.initialWorkInsight,
    this.initialAnalyzingWorkInsight = false,
    this.initialPendingReadyWorkInsight,
  });

  @override
  ConsumerState<NativeReadingPane> createState() => _NativeReadingPaneState();
}

class _NativeReadingPaneState extends ConsumerState<NativeReadingPane> {
  String _viewMode = 'reader'; // 'reader' | 'blog' | 'web'
  String? _currentDocId;

  // 120Hz Native Reader Controllers & Throttled Progress State (zero parent rebuilds!)
  final ListController _readerListController = ListController();
  final ScrollController _readerScrollController = ScrollController();
  final ListController _blogListController = ListController();
  final ScrollController _blogScrollController = ScrollController();
  final DesktopMarginNoteController _readerMarginNoteCtrl =
      DesktopMarginNoteController();
  final DesktopMarginNoteController _blogMarginNoteCtrl =
      DesktopMarginNoteController();
  final GlobalKey _readerViewportKey = GlobalKey();
  final GlobalKey _blogViewportKey = GlobalKey();
  final ValueNotifier<double> _readingProgressNotifier =
      ValueNotifier<double>(0.0);

  int _lastProgressSyncEpochMs = 0;
  double _highestSyncedProgress = 0.0;
  String? _lastAutoScrolledTtsKey;
  String? _lastTtsBoundDocKey;
  TtsAudiobookController? _listenedTtsCtrl;
  int? _flashingBlockIndex;
  int? _flashingBlogBlockIndex;
  Timer? _flashClearTimer;
  int _lastHandledJumpTick = 0;

  // Work & Research Context Lens state
  DocWorkInsightModel? _workInsight;
  DocWorkInsightModel? _pendingReadyWorkInsight;
  bool _isAnalyzingWorkInsight = false;
  bool _showWorkInsightProgressCard = false;
  String _workInsightStageText = '正在匹配你的活跃课题与关键段落…';
  int _workInsightElapsedSec = 0;
  Timer? _workInsightProgressDelayTimer;
  Timer? _workInsightElapsedTimer;
  StreamSubscription<Map<String, dynamic>>? _workInsightEventSub;
  String? _workInsightDocId;
  String? _autoCleanEvaluatedDocId;
  bool _showResonanceNav = false;
  int? _activeResonanceBlockIndex;

  // Typography Popover
  final ShadPopoverController _typoPopoverController = ShadPopoverController();

  // Drag Selection & Point-to-Point Highlight Picker State
  final GlobalKey<SelectionAreaState> _readerSelectionKey =
      GlobalKey<SelectionAreaState>();
  final GlobalKey<SelectionAreaState> _blogSelectionKey =
      GlobalKey<SelectionAreaState>();
  final OverlayPortalController _desktopReaderMenuCtrl =
      OverlayPortalController();
  final OverlayPortalController _desktopBlogMenuCtrl =
      OverlayPortalController();
  Offset? _selectionPointerDownPos;
  Offset? _lastSelectionReleaseGlobalPos;
  int _selectionPointerDownButtons = 0;
  String _selectionTextAtPointerDown = '';
  String _activeSelectionText = '';
  int _lastSelectionHapticLen = 0;
  Offset? _outerTapDownPos;
  DateTime? _outerTapDownAt;
  bool _isPickerMode = false;
  int? _pickerStartBlockIdx;
  final Set<String> _uploadingImageSrcs = <String>{};
  String? _restoredScrollDocId;
  String? _cachedAnchorSignature;
  DocumentHighlightAnchorMap? _cachedAnchorMap;
  String? _cachedBlogAnchorSignature;
  DocumentHighlightAnchorMap? _cachedBlogAnchorMap;
  static final Map<String, double> _liveScrollRatioByDocId = <String, double>{};
  static final Map<String, Future<DocWorkInsightModel?>>
      _inFlightWorkInsightByDocId = <String, Future<DocWorkInsightModel?>>{};

  static const List<({String id, Color dotColor, String label})>
      _highlightColors = [
    (id: 'yellow', dotColor: Color(0xFFEAB308), label: '琥珀黄'),
    (id: 'green', dotColor: Color(0xFF10B981), label: '翡翠绿'),
    (id: 'blue', dotColor: Color(0xFF3B82F6), label: '晴空蓝'),
    (id: 'purple', dotColor: Color(0xFFA855F7), label: '丁香紫'),
    (id: 'red', dotColor: Color(0xFFF43F5E), label: '珊瑚红'),
  ];

  @override
  void initState() {
    super.initState();
    _readerScrollController.addListener(_onReaderScrolled);
  }

  @override
  void dispose() {
    _listenedTtsCtrl?.removeListener(_onTtsStateChangedForFollowScroll);
    _flashClearTimer?.cancel();
    _stopWorkInsightProgressTracking();
    _readerScrollController.removeListener(_onReaderScrolled);
    _readerScrollController.dispose();
    _readerListController.dispose();
    _blogScrollController.dispose();
    _blogListController.dispose();
    _readerMarginNoteCtrl.dispose();
    _blogMarginNoteCtrl.dispose();
    _readingProgressNotifier.dispose();
    _typoPopoverController.dispose();
    super.dispose();
  }

  void _bindTtsFollowScrollListener(TtsAudiobookController ttsCtrl) {
    if (identical(_listenedTtsCtrl, ttsCtrl)) return;
    _listenedTtsCtrl?.removeListener(_onTtsStateChangedForFollowScroll);
    _listenedTtsCtrl = ttsCtrl;
    _listenedTtsCtrl!.addListener(_onTtsStateChangedForFollowScroll);
  }

  void _scrollToSpokenTtsBlock({
    required String sourceMode,
    required int blockIndex,
  }) {
    final targetSliverIdx = blockIndex + 1;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final liveTts = _listenedTtsCtrl?.value;
      if (liveTts == null || !liveTts.isActive || liveTts.sourceMode != _viewMode) {
        return;
      }
      if (sourceMode == 'blog') {
        if (_blogListController.isAttached &&
            _blogScrollController.hasClients &&
            _blogScrollController.position.maxScrollExtent > 1.0) {
          _blogListController.animateToItem(
            index: targetSliverIdx,
            scrollController: _blogScrollController,
            alignment: 0.24,
            duration: (_) => const Duration(milliseconds: 280),
            curve: (_) => Curves.easeOutCubic,
          );
        }
      } else {
        if (_readerListController.isAttached &&
            _readerScrollController.hasClients &&
            _readerScrollController.position.maxScrollExtent > 1.0) {
          _readerListController.animateToItem(
            index: targetSliverIdx,
            scrollController: _readerScrollController,
            alignment: 0.24,
            duration: (_) => const Duration(milliseconds: 280),
            curve: (_) => Curves.easeOutCubic,
          );
        }
      }
    });
  }

  void _detachTtsAutoFollowOnManualScroll(DocumentFull doc, String mode) {
    final ttsState = ref.read(ttsControllerProvider).value;
    if (ttsState.isActive &&
        ttsState.documentId == doc.meta.id &&
        ttsState.sourceMode == mode &&
        ref.read(ttsFollowScrollActiveProvider)) {
      ref.read(ttsFollowScrollActiveProvider.notifier).state = false;
    }
  }

  void _onTtsStateChangedForFollowScroll() {
    if (!mounted) return;
    final ttsState = _listenedTtsCtrl?.value;
    final doc = ref.read(activeDocumentProvider).doc;
    if (ttsState == null ||
        doc == null ||
        !ttsState.isActive ||
        ttsState.documentId != doc.meta.id) {
      return;
    }
    final docKey = '${ttsState.documentId}|${ttsState.sourceMode}';
    if (_lastTtsBoundDocKey != docKey) {
      _lastTtsBoundDocKey = docKey;
      _lastAutoScrolledTtsKey = null;
      if (!ref.read(ttsFollowScrollActiveProvider)) {
        ref.read(ttsFollowScrollActiveProvider.notifier).state = true;
      }
    }
    if (!ttsState.isPlaying) return;
    if (ttsState.sourceMode != _viewMode) return;

    // Respect manual scroll detach: stay detached until user explicitly taps the TTS mini bar!
    if (!ref.read(ttsFollowScrollActiveProvider)) return;

    final stepKey =
        '${ttsState.documentId}|${ttsState.sourceMode}|${ttsState.currentBlockIndex}';
    if (_lastAutoScrolledTtsKey == stepKey) return;
    _lastAutoScrolledTtsKey = stepKey;

    _scrollToSpokenTtsBlock(
      sourceMode: ttsState.sourceMode,
      blockIndex: ttsState.currentBlockIndex,
    );
  }

  /// High-frequency 120Hz scroll listener: updates ONLY `_readingProgressNotifier`
  /// and throttles Rust SQLite persistence to at most once every 800ms!
  void _onReaderScrolled() {
    if (!_readerScrollController.hasClients) return;
    final doc = ref.read(activeDocumentProvider).doc;
    if (doc == null || _viewMode != 'reader' || doc.meta.isVideo) return;

    final pos = _readerScrollController.position;
    final maxExtent = pos.maxScrollExtent;
    final rawRatio =
        maxExtent <= 10 ? 1.0 : (pos.pixels / maxExtent).clamp(0.0, 1.0);
    _readingProgressNotifier.value = rawRatio;
    _liveScrollRatioByDocId[doc.meta.id] = rawRatio;

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final shouldPersist = (nowMs - _lastProgressSyncEpochMs >= 800 ||
            rawRatio >= 0.98) &&
        rawRatio > _highestSyncedProgress + 0.01;

    if (shouldPersist && ReaderQCoreBridge.instance.isInitialized) {
      _lastProgressSyncEpochMs = nowMs;
      _highestSyncedProgress = rawRatio;
      final docId = doc.meta.id;
      ref.read(documentListProvider.notifier).updateLocalProgress(docId, rawRatio);
      unawaited(() async {
        final changed = await ReaderQCoreBridge.instance.call(
          'update_reading_progress',
          {
            'id': docId,
            'progress': rawRatio,
          },
        );
        if (changed == true) {
          if (rawRatio >= 0.98) {
            unawaited(RealtimeSyncCoordinator.instance.flushOutboxNow());
          } else {
            RealtimeSyncCoordinator.instance.scheduleProgressFlush();
          }
        }
      }());
    }
  }

  void _setViewMode(String mode) {
    if (_viewMode != mode) {
      ReaderHaptics.lightTap();
      if (_readerScrollController.hasClients) {
        _readerScrollController.jumpTo(_readerScrollController.offset);
      }
      if (_blogScrollController.hasClients) {
        _blogScrollController.jumpTo(_blogScrollController.offset);
      }
      setState(() {
        _viewMode = mode;
        _pickerStartBlockIdx = null;
      });
    }
    if (ref.read(duoReaderViewModeProvider) != mode) {
      ref.read(duoReaderViewModeProvider.notifier).state = mode;
    }
  }

  void _setPickerMode(bool enabled) {
    ReaderHaptics.lightTap();
    setState(() {
      _isPickerMode = enabled;
      _pickerStartBlockIdx = null;
    });
    if (ref.read(duoReaderPickerModeProvider) != enabled) {
      ref.read(duoReaderPickerModeProvider.notifier).state = enabled;
    }
  }

  void _stopWorkInsightProgressTracking() {
    _workInsightProgressDelayTimer?.cancel();
    _workInsightProgressDelayTimer = null;
    _workInsightElapsedTimer?.cancel();
    _workInsightElapsedTimer = null;
    _workInsightEventSub?.cancel();
    _workInsightEventSub = null;
  }

  void _syncDocTransition(DocumentFull? doc) {
    final nextId = doc?.meta.id;
    if (nextId == _currentDocId) {
      // Critical fix: on first open of an uncached/async-loaded article, Frame 1 has
      // `doc == null` or empty blocks while `selectedId` is already set. The moment
      // `doc.blocks` arrives on Frame 2, trigger auto-clean & work-insight evaluation!
      if (doc != null && doc.blocks.isNotEmpty) {
        _maybeEvaluateAutoCleanAndWorkInsight(doc);
      }
      return;
    }
    _currentDocId = nextId;
    _viewMode = ref.read(duoReaderViewModeProvider);
    _isPickerMode = ref.read(duoReaderPickerModeProvider);
    _pickerStartBlockIdx = null;
    _activeSelectionText = '';
    _flashingBlockIndex = null;
    _flashingBlogBlockIndex = null;
    _readerMarginNoteCtrl.clear();
    _blogMarginNoteCtrl.clear();
    _autoCleanEvaluatedDocId = null;
    if (nextId != _workInsightDocId) {
      _stopWorkInsightProgressTracking();
      _workInsightDocId = nextId;
      _workInsight = (widget.initialWorkInsight != null &&
              widget.initialWorkInsight!.documentId == nextId)
          ? widget.initialWorkInsight
          : null;
      _pendingReadyWorkInsight =
          (widget.initialPendingReadyWorkInsight != null &&
                  widget.initialPendingReadyWorkInsight!.documentId == nextId)
              ? widget.initialPendingReadyWorkInsight
              : null;
      _isAnalyzingWorkInsight =
          widget.initialAnalyzingWorkInsight && nextId != null;
      _showWorkInsightProgressCard =
          widget.initialAnalyzingWorkInsight && nextId != null;
      _workInsightStageText = '正在匹配你的活跃课题与关键段落…';
      _workInsightElapsedSec = 0;
      _showResonanceNav = false;
      _activeResonanceBlockIndex = null;
    }
    _maybeEvaluateAutoCleanAndWorkInsight(doc);
    final cachedLive = nextId != null ? _liveScrollRatioByDocId[nextId] : null;
    final initProg =
        (cachedLive ?? doc?.meta.readingProgress ?? 0.0).clamp(0.0, 1.0);
    _highestSyncedProgress = (doc?.meta.readingProgress ?? 0.0).clamp(0.0, 1.0);
    _readingProgressNotifier.value = initProg;

    if (doc != null &&
        nextId != null &&
        nextId != _restoredScrollDocId &&
        doc.blocks.isNotEmpty &&
        initProg > 0.03 &&
        initProg < 0.99) {
      _restoredScrollDocId = nextId;
      final approxBlockIdx =
          ((doc.blocks.length - 1) * initProg).round().clamp(0, doc.blocks.length - 1);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (ref.read(activeDocumentProvider).pendingJumpHighlightCharOffset !=
            null) {
          return;
        }
        if (_readerListController.isAttached &&
            _readerScrollController.hasClients) {
          _readerListController.jumpToItem(
            index: approxBlockIdx + 1,
            scrollController: _readerScrollController,
            alignment: 0.12,
          );
        }
      });
    } else if (_readerScrollController.hasClients) {
      _readerScrollController.jumpTo(0);
    }
  }

  void _maybeEvaluateAutoCleanAndWorkInsight(DocumentFull? doc) {
    if (doc == null || doc.blocks.isEmpty) return;
    final docId = doc.meta.id;
    if (_autoCleanEvaluatedDocId == docId) return;
    _autoCleanEvaluatedDocId = docId;

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || _currentDocId != docId) return;
      final settings = ref.read(settingsProvider);
      final shouldAutoClean = ReaderQCoreBridge.instance.isInitialized &&
          !doc.meta.isVideo &&
          doc.hasNoiseHint &&
          !doc.cleanInspected &&
          settings.autoCleanArticleNoise;
      if (shouldAutoClean) {
        final cleaned = await ref
            .read(activeDocumentProvider.notifier)
            .cleanActiveArticleNoise(force: false);
        if (!mounted || _currentDocId != docId) return;
        final targetDoc = cleaned ?? ref.read(activeDocumentProvider).doc ?? doc;
        _syncTtsIfSpeakingCleanedDoc(targetDoc);
        if (cleaned != null && cleaned.isCleaned && cleaned.cleanedRemovedCount > 0) {
          _workInsight = null;
        }
        await _loadOrAnalyzeWorkInsight(targetDoc, force: false);
      } else {
        await _loadOrAnalyzeWorkInsight(doc, force: false);
      }
    });
  }

  void _syncTtsIfSpeakingCleanedDoc(DocumentFull updatedDoc) {
    final ttsCtrl = ref.read(ttsControllerProvider);
    final st = ttsCtrl.value;
    if (st.isActive &&
        st.documentId == updatedDoc.meta.id &&
        st.sourceMode == 'reader') {
      final wasPlaying = st.isPlaying;
      final settings = ref.read(settingsProvider);
      if (wasPlaying) {
        ttsCtrl.startDocument(
          updatedDoc,
          speed: settings.ttsSpeed,
          sourceMode: 'reader',
        );
      } else if (st.currentBlockIndex >= updatedDoc.blocks.length) {
        ttsCtrl.stop();
      }
    }
  }

  Future<void> _handleSmartCleanAction(
    DocumentFull doc, {
    bool forceReClean = false,
  }) async {
    final activeState = ref.read(activeDocumentProvider);
    if (activeState.isCleaningNoise) return;
    ReaderHaptics.mediumConfirm();

    if (!forceReClean && doc.isCleaned) {
      final orig = await ref
          .read(activeDocumentProvider.notifier)
          .toggleActiveArticleCleanMode(false);
      if (!mounted || orig == null) return;
      _syncTtsIfSpeakingCleanedDoc(orig);
      setState(() => _workInsight = null);
      unawaited(_loadOrAnalyzeWorkInsight(orig, force: false));
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(
          content: Text('已切换至未净化原始网页排版（再次点击可一键恢复纯净版）'),
          duration: Duration(milliseconds: 1600),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    if (!forceReClean && doc.hasCleanCache && !doc.isCleaned) {
      final restored = await ref
          .read(activeDocumentProvider.notifier)
          .toggleActiveArticleCleanMode(true);
      if (!mounted || restored == null) return;
      _syncTtsIfSpeakingCleanedDoc(restored);
      setState(() => _workInsight = null);
      unawaited(_loadOrAnalyzeWorkInsight(restored, force: false));
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(
            '✨ 已恢复纯净版（已隐藏 ${restored.cleanedRemovedCount} 处无关栏目与推广噪音）',
          ),
          duration: const Duration(milliseconds: 1500),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    final cleaned = await ref
        .read(activeDocumentProvider.notifier)
        .cleanActiveArticleNoise(force: true);
    if (!mounted || cleaned == null) return;
    _syncTtsIfSpeakingCleanedDoc(cleaned);
    setState(() => _workInsight = null);
    unawaited(_loadOrAnalyzeWorkInsight(cleaned, force: false));
    final msg = cleaned.cleanedRemovedCount > 0
        ? '✨ 已剔除 ${cleaned.cleanedRemovedCount} 处无关栏目与噪音（点击按钮可随时切回原版）'
        : '✨ 智能体已核验：本文正文已十分清爽，未发现栏目或推广噪音';
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(msg),
        duration: const Duration(milliseconds: 1900),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _loadOrAnalyzeWorkInsight(
    DocumentFull doc, {
    required bool force,
  }) async {
    if (!ReaderQCoreBridge.instance.isInitialized) return;
    final docId = doc.meta.id;
    try {
      if (!force) {
        final cachedRaw = await ReaderQCoreBridge.instance.call(
          'get_doc_work_insight',
          {'document_id': docId},
        ) as Map<String, dynamic>?;
        if (!mounted || _currentDocId != docId) return;
        if (cachedRaw != null) {
          final parsed = DocWorkInsightModel.fromJson(cachedRaw);
          if (parsed.relevanceScore >= 20 &&
              (parsed.topSummary.trim().isNotEmpty ||
                  parsed.blockAnnotations.isNotEmpty)) {
            setState(() {
              _workInsight = parsed;
              _pendingReadyWorkInsight = null;
              _isAnalyzingWorkInsight = false;
              _showWorkInsightProgressCard = false;
            });
            return;
          }
        }
        if (!ref.read(settingsProvider).workAutoReadingHints) return;
      }

      _stopWorkInsightProgressTracking();
      setState(() {
        _isAnalyzingWorkInsight = true;
        _pendingReadyWorkInsight = null;
        _workInsightStageText = '正在匹配你的活跃课题与关键段落…';
        _workInsightElapsedSec = 0;
        // On manual trigger show progress card immediately; on automatic open wait 150ms
        // so irrelevant articles filtered by Rust's 0ms gate never flicker a loading card!
        _showWorkInsightProgressCard = force;
      });

      if (!force) {
        _workInsightProgressDelayTimer =
            Timer(const Duration(milliseconds: 150), () {
          if (!mounted || _currentDocId != docId || !_isAnalyzingWorkInsight) {
            return;
          }
          setState(() => _showWorkInsightProgressCard = true);
        });
      }

      _workInsightElapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted || _currentDocId != docId || !_isAnalyzingWorkInsight) {
          return;
        }
        setState(() {
          _workInsightElapsedSec++;
          if (_workInsightElapsedSec == 3 &&
              _workInsightStageText == '正在匹配你的活跃课题与关键段落…') {
            _workInsightStageText = '智能体正在深度研读段落，提炼与你课题相关的核心启发…';
          } else if (_workInsightElapsedSec == 9 &&
              !_workInsightStageText.contains('整理')) {
            _workInsightStageText = '正在生成结构化共鸣摘要与段落锚点…';
          }
        });
      });

      final existingInFlight = !force ? _inFlightWorkInsightByDocId[docId] : null;
      late final Future<DocWorkInsightModel?> analysisFuture;

      if (existingInFlight != null) {
        analysisFuture = existingInFlight;
        if (mounted && _currentDocId == docId) {
          setState(() {
            _showWorkInsightProgressCard = true;
            _workInsightStageText = '后台正在继续生成课题共鸣，请稍候…';
          });
        }
      } else {
        final task = ReaderQCoreBridge.instance.invokeStream(
          'analyze_doc_work_insights',
          {'document_id': docId, 'force': force},
        );

        _workInsightEventSub = task.events.listen((evt) {
          if (!mounted || _currentDocId != docId || !_isAnalyzingWorkInsight) {
            return;
          }
          final kind = (evt['event'] ?? '').toString();
          final statusMsg =
              (evt['message'] ?? evt['status'] ?? evt['label'] ?? '')
                  .toString()
                  .trim();
          if (kind == 'chunk' || kind == 'delta') {
            if (!_workInsightStageText.contains('整理')) {
              setState(() {
                _showWorkInsightProgressCard = true;
                _workInsightStageText = '正在整理关联段落批注与可执行建议…';
              });
            }
          } else if (statusMsg.isNotEmpty) {
            setState(() {
              _showWorkInsightProgressCard = true;
              _workInsightStageText = statusMsg;
            });
          }
        });

        analysisFuture = task.result.then((raw) {
          final map = raw as Map<String, dynamic>?;
          return map != null ? DocWorkInsightModel.fromJson(map) : null;
        }).whenComplete(() {
          _inFlightWorkInsightByDocId.remove(docId);
        });
        _inFlightWorkInsightByDocId[docId] = analysisFuture;
      }

      final parsed = await analysisFuture;
      if (mounted && (force || parsed?.matchedTopics.isNotEmpty == true)) {
        ref.invalidate(workRadarRecommendationsProvider);
      }
      _stopWorkInsightProgressTracking();
      if (!mounted || _currentDocId != docId) return;

      final hasMeaningfulInsight = parsed != null &&
          parsed.relevanceScore >= 20 &&
          (parsed.topSummary.trim().isNotEmpty ||
              parsed.blockAnnotations.isNotEmpty);

      if (!hasMeaningfulInsight) {
        setState(() {
          _isAnalyzingWorkInsight = false;
          _showWorkInsightProgressCard = false;
          _pendingReadyWorkInsight = null;
        });
        return;
      }

      // Smart UX: if user is still near top of the article, reveal immediately;
      // if user has already scrolled down reading, keep layout rock-steady and
      // show a floating "课题共鸣已就绪 · 刷新展示" banner!
      final scrolledDown = _readerScrollController.hasClients &&
          _readerScrollController.offset > 220.0;
      if (scrolledDown && !force) {
        ReaderHaptics.selectionTick();
        setState(() {
          _isAnalyzingWorkInsight = false;
          _showWorkInsightProgressCard = false;
          _pendingReadyWorkInsight = parsed;
        });
      } else {
        ReaderHaptics.selectionTick();
        setState(() {
          _isAnalyzingWorkInsight = false;
          _showWorkInsightProgressCard = false;
          _pendingReadyWorkInsight = null;
          _workInsight = parsed;
        });
      }
    } catch (_) {
      _stopWorkInsightProgressTracking();
      if (mounted && _currentDocId == docId) {
        setState(() {
          _isAnalyzingWorkInsight = false;
          _showWorkInsightProgressCard = false;
        });
      }
    }
  }

  void _applyPendingReadyWorkInsight() {
    final pending = _pendingReadyWorkInsight;
    if (pending == null) return;
    setState(() {
      _workInsight = pending;
      _pendingReadyWorkInsight = null;
      if (pending.blockAnnotations.isNotEmpty) {
        _showResonanceNav = true;
      }
    });
  }

  void _jumpToReaderBlockIndex(
    DocumentFull doc,
    int blockIdx, {
    bool openResonanceNav = false,
  }) {
    if (blockIdx < 0 || blockIdx >= doc.blocks.length) return;
    _handlePendingJumpOffset(doc, doc.blocks[blockIdx].charStart);
    setState(() {
      _flashingBlockIndex = blockIdx;
      if (openResonanceNav) {
        _showResonanceNav = true;
        _activeResonanceBlockIndex = blockIdx;
      }
    });
    _flashClearTimer?.cancel();
    _flashClearTimer = Timer(const Duration(milliseconds: 2000), () {
      if (mounted) setState(() => _flashingBlockIndex = null);
    });
  }

  void _scrollReaderToTop() {
    setState(() => _activeResonanceBlockIndex = null);
    if (_readerScrollController.hasClients) {
      _readerScrollController.animateTo(
        0.0,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    }
  }

  /// Defensive guard ensuring text from Topic Resonance header/margin insight cards
  /// can NEVER leak into highlights, clipboard copy, or AI prompts even if a platform
  /// drag gesture crosses an expanded green resonance card.
  String _stripWorkInsightFromSelection(String raw) {
    final insight = _workInsight;
    if (insight == null || raw.trim().isEmpty) return raw;
    var cleaned = raw;
    final candidates = <String>[
      if (insight.topSummary.trim().isNotEmpty) insight.topSummary.trim(),
      if (insight.actionableTakeaway.trim().isNotEmpty)
        insight.actionableTakeaway.trim(),
      for (final ann in insight.blockAnnotations) ...[
        if (ann.insight.trim().isNotEmpty) ann.insight.trim(),
        '${ann.badgeLabel} · ${ann.topicTitle}',
      ],
    ];
    for (final c in candidates) {
      if (c.length >= 4 && cleaned.contains(c)) {
        cleaned = cleaned.replaceAll(c, '');
      }
    }
    return cleaned;
  }

  DocumentHighlightAnchorMap _resolveHighlightAnchors(DocumentFull doc) {
    final readerHls =
        doc.highlights.where((h) => !h.isAiBlogHighlight).toList();
    final buf = StringBuffer()
      ..write(doc.meta.id)
      ..write('|reader|')
      ..write(doc.plainText.length)
      ..write('|')
      ..write(doc.blocks.length);
    for (final h in readerHls) {
      buf
        ..write('|')
        ..write(h.id)
        ..write(':')
        ..write(h.color)
        ..write(':')
        ..write(h.locationStart)
        ..write(':')
        ..write(h.locationEnd)
        ..write(':')
        ..write(h.text.length)
        ..write(':')
        ..write(h.note.length)
        ..write(':')
        ..write(h.tags.join(','));
    }
    final sig = buf.toString();
    if (_cachedAnchorSignature == sig && _cachedAnchorMap != null) {
      return _cachedAnchorMap!;
    }
    final resolved = DocumentHighlightAnchorMap.resolve(doc);
    _cachedAnchorSignature = sig;
    _cachedAnchorMap = resolved;
    return resolved;
  }

  DocumentHighlightAnchorMap _resolveBlogHighlightAnchors(DocumentFull doc) {
    final blogHls =
        doc.highlights.where((h) => h.isAiBlogHighlight).toList();
    final blogMd = doc.blogMarkdown ?? '';
    final buf = StringBuffer()
      ..write(doc.meta.id)
      ..write('|blog|')
      ..write(blogMd.length)
      ..write('|')
      ..write(doc.blogBlocks.length);
    for (final h in blogHls) {
      buf
        ..write('|')
        ..write(h.id)
        ..write(':')
        ..write(h.color)
        ..write(':')
        ..write(h.text.length)
        ..write(':')
        ..write(h.note.length)
        ..write(':')
        ..write(h.tags.join(','));
    }
    final sig = buf.toString();
    if (_cachedBlogAnchorSignature == sig && _cachedBlogAnchorMap != null) {
      return _cachedBlogAnchorMap!;
    }
    final resolved = DocumentHighlightAnchorMap.resolveAiBlog(doc);
    _cachedBlogAnchorSignature = sig;
    _cachedBlogAnchorMap = resolved;
    return resolved;
  }

  void _handlePendingJumpRequest(
    DocumentFull doc,
    ({
      String docId,
      String highlightId,
      bool isAiBlog,
      String quoteText,
      int? charOffset,
      int tick,
    }) req,
  ) {
    if (req.docId != doc.meta.id || req.tick == _lastHandledJumpTick) return;
    _lastHandledJumpTick = req.tick;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ref.read(pendingJumpHighlightRequestProvider.notifier).state = null;
      }
    });

    if (req.isAiBlog) {
      final blocks = doc.blogBlocks;
      if (blocks.isEmpty) return;
      final cleanQ = req.quoteText
          .replaceAll(DocumentHighlightAnchorMap._mdImageRe, '')
          .trim();
      int targetIdx = -1;
      if (cleanQ.isNotEmpty) {
        final anchor = _resolveBlogHighlightAnchors(doc);
        for (final r in anchor.textRanges) {
          if (r.hl.id == req.highlightId) {
            targetIdx = blocks.indexWhere(
              (b) => b.charEnd > r.start && b.charStart <= r.start,
            );
            break;
          }
        }
        if (targetIdx < 0) {
          for (final entry in anchor.tableBlockHighlights.entries) {
            if (entry.value.id == req.highlightId &&
                entry.key >= 0 &&
                entry.key < blocks.length) {
              targetIdx = entry.key;
              break;
            }
          }
        }
        if (targetIdx < 0) {
          final probe = cleanQ.length > 18 ? cleanQ.substring(0, 18) : cleanQ;
          targetIdx = blocks.indexWhere(
            (b) => b.readableSentence.contains(probe),
          );
        }
      }
      if (targetIdx < 0) targetIdx = 0;

      _setViewMode('blog');
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_blogListController.isAttached &&
            _blogScrollController.hasClients) {
          _blogListController.animateToItem(
            index: targetIdx + 1,
            scrollController: _blogScrollController,
            alignment: 0.22,
            duration: (_) => const Duration(milliseconds: 320),
            curve: (_) => Curves.easeOutCubic,
          );
        }
        setState(() => _flashingBlogBlockIndex = targetIdx);
        _flashClearTimer?.cancel();
        _flashClearTimer = Timer(const Duration(milliseconds: 1800), () {
          if (mounted) setState(() => _flashingBlogBlockIndex = null);
        });
      });
      return;
    }

    // Standard original-article highlight jump
    if (req.charOffset != null) {
      _handlePendingJumpOffset(doc, req.charOffset);
      return;
    }
    final anchor = _resolveHighlightAnchors(doc);
    for (final r in anchor.textRanges) {
      if (r.hl.id == req.highlightId) {
        _handlePendingJumpOffset(doc, r.start);
        return;
      }
    }
    for (final entry in anchor.imageBlockHighlights.entries) {
      if (entry.value.id == req.highlightId &&
          entry.key >= 0 &&
          entry.key < doc.blocks.length) {
        _handlePendingJumpOffset(doc, doc.blocks[entry.key].charStart);
        return;
      }
    }
    for (final entry in anchor.tableBlockHighlights.entries) {
      if (entry.value.id == req.highlightId &&
          entry.key >= 0 &&
          entry.key < doc.blocks.length) {
        _handlePendingJumpOffset(doc, doc.blocks[entry.key].charStart);
        return;
      }
    }
  }

  void _handlePendingJumpOffset(DocumentFull doc, int? targetCharOffset) {
    if (targetCharOffset == null || doc.blocks.isEmpty) return;
    int targetBlockIdx = doc.blocks.indexWhere(
      (b) => b.charEnd > targetCharOffset && b.charStart <= targetCharOffset,
    );
    if (targetBlockIdx < 0) {
      targetBlockIdx = doc.blocks.indexWhere(
        (b) => b.kind == 'image' && (b.charStart - targetCharOffset).abs() <= 6,
      );
    }
    if (targetBlockIdx < 0) {
      targetBlockIdx = doc.blocks.indexWhere(
        (b) => b.charEnd >= targetCharOffset,
      );
    }
    if (targetBlockIdx < 0) return;

    ref.read(activeDocumentProvider.notifier).clearJumpOffset();
    if (_viewMode != 'reader') {
      setState(() => _viewMode = 'reader');
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // Sliver item 0 is article header, so block `targetBlockIdx` is at `targetBlockIdx + 1`.
      final sliverItemIndex = targetBlockIdx + 1;
      if (_readerListController.isAttached &&
          _readerScrollController.hasClients) {
        _readerListController.animateToItem(
          index: sliverItemIndex,
          scrollController: _readerScrollController,
          alignment: 0.22,
          duration: (_) => const Duration(milliseconds: 320),
          curve: (_) => Curves.easeOutCubic,
        );
      }
      setState(() => _flashingBlockIndex = targetBlockIdx);
      _flashClearTimer?.cancel();
      _flashClearTimer = Timer(const Duration(milliseconds: 1800), () {
        if (mounted) {
          setState(() => _flashingBlockIndex = null);
        }
      });
    });
  }

  void _openOrToggleInspector(BuildContext context, {String tab = 'notebook'}) {
    // Unified across all 6 platforms (iPhone duo, Android Slab/Foldable, iPad, macOS, Windows):
    // Switches in-place via `_DuoBookRightReadingStage` (< 980dp / foldables / phones) or 3rd column (>= 980dp desktop) with zero modal sheets & zero blank margin!
    final cur = ref.read(rightInspectorTabProvider);
    ref.read(rightInspectorTabProvider.notifier).state =
        (cur == tab) ? null : tab;
  }

  void _askGhostReaderAboutSelection(BuildContext context, String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    final prompt = '请结合本文上下文，用通俗清晰的语言深入解析以下片段：\n\n「$trimmed」';
    ref.read(pendingGhostReaderPromptProvider.notifier).state = prompt;
    ref.read(rightInspectorTabProvider.notifier).state = 'ai';
  }

  /// Resolves a drag-selected text/image snippet across multiple AST blocks AND automatically
  /// detects any selected or interleaved `image` blocks (`图+文`, `文+图`, `文+多图+文`, or standalone `图`)!
  ({
    int? start,
    int? end,
    int? textStart,
    int? textEnd,
    int? firstBlockIdx,
    int? lastBlockIdx,
    List<ArticleBlockModel> interleavedImages,
    List<ArticleBlockModel> interleavedTables,
  }) _resolveSelectionAcrossBlocks(
    DocumentFull doc,
    String snippet, {
    bool isAiBlog = false,
  }) {
    return DocumentHighlightAnchorMap.resolveSelectionAcrossAstBlocks(
      blocks: isAiBlog ? doc.blogBlocks : doc.blocks,
      plainText: isAiBlog ? (doc.blogMarkdown ?? '') : doc.plainText,
      snippet: snippet,
    );
  }

  Future<({String url, bool uploadedToOss, String? errorMessage})>
      _uploadSingleImageToOssIfConfigured({
    required DocumentFull doc,
    required String imageUrl,
  }) async {
    final settings = ref.read(settingsProvider);
    final hasOss = settings.ossBucket != null &&
        settings.ossBucket!.trim().isNotEmpty &&
        settings.ossAccessKeyId != null &&
        settings.ossAccessKeyId!.trim().isNotEmpty;
    if (!hasOss) {
      return (url: imageUrl, uploadedToOss: false, errorMessage: null);
    }
    try {
      final task = ReaderQCoreBridge.instance.invokeStream(
        'upload_highlight_image',
        {
          'doc_id': doc.meta.id,
          'image_url': imageUrl,
          'source_url': doc.meta.sourceUrl ?? doc.meta.url,
        },
      );
      final res = await task.result as Map<String, dynamic>?;
      final ossUrl = res?['oss_url']?.toString().trim() ?? '';
      if (ossUrl.isNotEmpty) {
        return (url: ossUrl, uploadedToOss: true, errorMessage: null);
      }
      return (url: imageUrl, uploadedToOss: false, errorMessage: 'OSS 返回空链接');
    } catch (e) {
      return (url: imageUrl, uploadedToOss: false, errorMessage: e.toString());
    }
  }

  /// Synchronously (0ms) assembles rich Markdown combining partial/full text blocks + image Markdown
  /// across `[firstBlockIdx..lastBlockIdx]`, preserving exact partial-sentence boundaries (`textStart..textEnd`).
  String _assembleImmediateMixedMarkdown({
    required List<ArticleBlockModel> blocks,
    required int firstBlockIdx,
    required int lastBlockIdx,
    int? textStart,
    int? textEnd,
  }) {
    final parts = <String>[];
    for (var idx = firstBlockIdx; idx <= lastBlockIdx; idx++) {
      if (idx < 0 || idx >= blocks.length) continue;
      final b = blocks[idx];
      if (b.kind == 'divider') continue;
      if (b.kind == 'image') {
        if (b.src.trim().isEmpty) continue;
        parts.add(DocumentHighlightAnchorMap._imageMarkdown(b));
        continue;
      }
      if (b.kind == 'table') {
        final tblMd = DocumentHighlightAnchorMap.tableMarkdown(b);
        if (tblMd.isNotEmpty) parts.add(tblMd);
        continue;
      }

      if (textStart == null || textEnd == null) continue;
      final rawTxt = b.readableSentence;
      final localStart = (textStart - b.charStart).clamp(0, rawTxt.length);
      final localEnd = (textEnd - b.charStart).clamp(0, rawTxt.length);
      if (localEnd <= localStart) continue;
      final trimmed = DocumentHighlightAnchorMap.trimAllUnicodeWhitespace(
        rawTxt.substring(localStart, localEnd),
      );
      if (trimmed.isEmpty) continue;
      if (b.kind == 'list_item') {
        final prefix = b.ordered ? '${b.listIndex}. ' : '- ';
        parts.add(trimmed.startsWith(prefix.trim()) ? trimmed : '$prefix$trimmed');
      } else {
        parts.add(trimmed);
      }
    }
    return parts.join('\n\n');
  }

  String _formatSelectionForClipboardOrAi(
    DocumentFull doc,
    String rawSelectedText, {
    bool isAiBlog = false,
  }) =>
      _captureSelection(doc, rawSelectedText, isAiBlog: isAiBlog).text;

  /// Captures the quote and its offsets together for preview, saving and copy.
  ({String text, int? start, int? end}) _captureSelection(
    DocumentFull doc,
    String rawSelectedText, {
    required bool isAiBlog,
  }) {
    final clean = DocumentHighlightAnchorMap.trimAllUnicodeWhitespace(
      _stripWorkInsightFromSelection(rawSelectedText),
    );
    final activeBlocks = isAiBlog ? doc.blogBlocks : doc.blocks;
    final resolved = _resolveSelectionAcrossBlocks(
      doc,
      clean,
      isAiBlog: isAiBlog,
    );
    var quote = clean;
    if ((resolved.interleavedImages.isNotEmpty ||
            resolved.interleavedTables.isNotEmpty) &&
        resolved.firstBlockIdx != null &&
        resolved.lastBlockIdx != null) {
      final mixed = _assembleImmediateMixedMarkdown(
        blocks: activeBlocks,
        firstBlockIdx: resolved.firstBlockIdx!,
        lastBlockIdx: resolved.lastBlockIdx!,
        textStart: resolved.textStart,
        textEnd: resolved.textEnd,
      );
      if (mixed.isNotEmpty) quote = mixed;
    } else if (resolved.firstBlockIdx != null &&
        resolved.lastBlockIdx != null &&
        resolved.lastBlockIdx! > resolved.firstBlockIdx! &&
        resolved.start != null &&
        resolved.end != null) {
      quote = _formatCleanMultiBlockSelection(
        blocks: activeBlocks,
        firstBlockIdx: resolved.firstBlockIdx!,
        lastBlockIdx: resolved.lastBlockIdx!,
        startOffset: resolved.textStart ?? resolved.start!,
        endOffset: resolved.textEnd ?? resolved.end!,
        fallbackText: clean,
      );
    }
    return (text: quote, start: resolved.start, end: resolved.end);
  }

  /// Silently upgrades any external image URLs (`![alt](https://...)`) inside an already-created
  /// 0ms optimistic highlight to permanent Aliyun OSS URLs in the background without blocking reading!
  Future<void> _upgradeHighlightImagesToOssSilently({
    required DocumentFull doc,
    required String highlightId,
    required String initialMarkdown,
  }) async {
    final settings = ref.read(settingsProvider);
    final hasOss = settings.ossBucket != null &&
        settings.ossBucket!.trim().isNotEmpty &&
        settings.ossAccessKeyId != null &&
        settings.ossAccessKeyId!.trim().isNotEmpty;
    if (!hasOss) return;

    final matches =
        DocumentHighlightAnchorMap._mdImageRe.allMatches(initialMarkdown).toList();
    if (matches.isEmpty) return;

    final ossBucketHint = settings.ossBucket!.trim().toLowerCase();
    final ossDomainHint = (settings.ossCustomDomain ?? '').trim().toLowerCase();
    final urlRewrites = <String, String>{};

    for (final m in matches) {
      final origUrl = (m.group(2) ?? '').trim();
      if (origUrl.isEmpty || urlRewrites.containsKey(origUrl)) continue;
      final low = origUrl.toLowerCase();
      final alreadyOss = low.contains(ossBucketHint) ||
          (ossDomainHint.isNotEmpty &&
              ossDomainHint != 'null' &&
              low.contains(ossDomainHint)) ||
          low.contains('/highlights/');
      if (alreadyOss) continue;

      if (mounted) {
        setState(() => _uploadingImageSrcs.add(origUrl));
      }
      final up = await _uploadSingleImageToOssIfConfigured(
        doc: doc,
        imageUrl: origUrl,
      );
      if (mounted) {
        setState(() => _uploadingImageSrcs.remove(origUrl));
      }
      if (up.uploadedToOss && up.url.isNotEmpty && up.url != origUrl) {
        urlRewrites[origUrl] = up.url;
      }
    }

    if (urlRewrites.isEmpty || !mounted) return;
    final latestDoc = ref.read(activeDocumentProvider).doc;
    if (latestDoc == null || latestDoc.meta.id != doc.meta.id) return;
    final curHl =
        latestDoc.highlights.where((h) => h.id == highlightId).firstOrNull;
    if (curHl == null) return;

    var upgradedText = curHl.text;
    for (final entry in urlRewrites.entries) {
      upgradedText =
          upgradedText.replaceAll('](${entry.key})', '](${entry.value})');
    }
    if (upgradedText == curHl.text) return;

    await ref.read(activeDocumentProvider.notifier).updateHighlight(
          highlightId: curHl.id,
          text: upgradedText,
          note: curHl.note,
          color: curHl.color,
          tags: curHl.tags,
        );
  }

  /// Formats a pure-text multi-block selection cleanly with `\n\n` paragraph breaks
  /// and strips leading/trailing full-width indentation spaces (`\u3000`), so multi-paragraph
  /// drag selections never collapse into a single run-on string.
  String _formatCleanMultiBlockSelection({
    required List<ArticleBlockModel> blocks,
    required int firstBlockIdx,
    required int lastBlockIdx,
    required int startOffset,
    required int endOffset,
    required String fallbackText,
  }) {
    final parts = <String>[];
    for (var idx = firstBlockIdx; idx <= lastBlockIdx; idx++) {
      if (idx < 0 || idx >= blocks.length) continue;
      final b = blocks[idx];
      if (b.kind == 'divider' || b.kind == 'image') continue;
      if (b.kind == 'table') {
        final tblMd = DocumentHighlightAnchorMap.tableMarkdown(b);
        if (tblMd.isNotEmpty) parts.add(tblMd);
        continue;
      }
      final rawTxt = b.readableSentence;
      if (rawTxt.trim().isEmpty) continue;
      String slice;
      if (idx == firstBlockIdx || idx == lastBlockIdx) {
        final localStart = (startOffset - b.charStart).clamp(0, rawTxt.length);
        final localEnd = (endOffset - b.charStart).clamp(0, rawTxt.length);
        slice = localEnd > localStart
            ? rawTxt.substring(localStart, localEnd)
            : rawTxt;
      } else {
        slice = rawTxt;
      }
      final trimmed = DocumentHighlightAnchorMap.trimAllUnicodeWhitespace(slice);
      if (trimmed.isEmpty) continue;
      if (b.kind == 'list_item') {
        final prefix = b.ordered ? '${b.listIndex}. ' : '- ';
        parts.add(trimmed.startsWith(prefix.trim()) ? trimmed : '$prefix$trimmed');
      } else {
        parts.add(trimmed);
      }
    }
    if (parts.isEmpty) {
      return DocumentHighlightAnchorMap.trimAllUnicodeWhitespace(fallbackText);
    }
    return parts.join('\n\n');
  }

  Future<void> _handleSelectionHighlight({
    required DocumentFull doc,
    required String rawSelectedText,
    required bool openAnnotationDialog,
    String color = 'yellow',
    bool? forceAiBlog,
  }) async {
    final isAiBlog = forceAiBlog ?? (_viewMode == 'blog');
    final liveDoc = ref.read(activeDocumentProvider).doc ?? doc;
    final selection = _captureSelection(
      liveDoc,
      rawSelectedText,
      isAiBlog: isAiBlog,
    );
    if (selection.text.isEmpty || !mounted) return;
    if (openAnnotationDialog) {
      await _showCreateHighlightDialog(
        doc: liveDoc,
        quoteText: selection.text,
        startOffset: isAiBlog ? null : selection.start,
        endOffset: isAiBlog ? null : selection.end,
        initialColor: color,
        isAiBlog: isAiBlog,
      );
    } else {
      await _saveQuickHighlight(
        doc: liveDoc,
        text: selection.text,
        color: color,
        startOffset: isAiBlog ? null : selection.start,
        endOffset: isAiBlog ? null : selection.end,
        isAiBlog: isAiBlog,
      );
    }
  }

  Future<void> _saveQuickHighlight({
    required DocumentFull doc,
    required String text,
    required String color,
    int? startOffset,
    int? endOffset,
    String note = '',
    List<String> tags = const [],
    bool isAiBlog = false,
  }) async {
    final clean = DocumentHighlightAnchorMap.trimAllUnicodeWhitespace(text);
    if (clean.isEmpty) return;
    final liveDoc = ref.read(activeDocumentProvider).doc ?? doc;
    final resolved = isAiBlog
        ? (start: null, end: null)
        : (startOffset != null && endOffset != null)
            ? (
                start: startOffset,
                end: math.max(endOffset, startOffset + 1),
              )
            : () {
                final r = _resolveSelectionAcrossBlocks(liveDoc, clean);
                return (start: r.start, end: r.end);
              }();

    final finalTags = <String>[
      ...tags.where(
        (t) =>
            t.trim().isNotEmpty &&
            t.trim().toLowerCase() != HighlightItem.kAiBlogHighlightTag,
      ),
      if (isAiBlog) HighlightItem.kAiBlogHighlightTag,
    ];

    try {
      // `createHighlight` synchronously mutates `activeDocumentProvider` & `documentListProvider`
      // before its first `await`, painting the highlight and updating `AI·N` & `✏️ N` in 0ms!
      final persistFuture =
          ref.read(activeDocumentProvider.notifier).createHighlight(
                text: clean,
                note: note,
                color: color,
                locationStart: resolved.start,
                locationEnd: resolved.end,
                tags: finalTags,
              );
      ReaderHaptics.confirmSuccess();
      if (mounted) {
        setState(() {});
      }
      final createdHl = await persistFuture;
      if (createdHl != null && clean.contains('![')) {
        unawaited(
          _upgradeHighlightImagesToOssSilently(
            doc: liveDoc,
            highlightId: createdHl.id,
            initialMarkdown: clean,
          ),
        );
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            isAiBlog
                ? '已保存 AI 博客划线笔记'
                : (containsMarkdownTable(clean)
                    ? '已保存表格摘录与划线笔记'
                    : (clean.contains('![')
                        ? '已保存图文摘录与划线笔记'
                        : '已保存划线笔记')),
          ),
          duration: const Duration(milliseconds: 1200),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('保存划线失败：$e'),
          backgroundColor: ref.read(paletteProvider).danger,
          duration: const Duration(milliseconds: 2500),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  /// Frosted Glass Bottom Sheet (`底部毛玻璃半屏抽屉`) for creating a new highlight + note + tags:
  /// - Unified visual language with `_showHighlightQuickSheet`, keeping upper-screen article context visible
  /// - Clean multi-paragraph / Markdown image quote preview with live color accent bar
  /// - Fires 0ms optimistic highlight creation synchronously the instant `保存划线` is tapped!
  Future<void> _showCreateHighlightDialog({
    required DocumentFull doc,
    required String quoteText,
    int? startOffset,
    int? endOffset,
    String initialColor = 'yellow',
    String initialNote = '',
    String? subtitleHint,
    bool isAiBlog = false,
  }) async {
    final cleanQuote =
        DocumentHighlightAnchorMap.trimAllUnicodeWhitespace(quoteText);
    if (cleanQuote.isEmpty) return;

    final liveDoc = ref.read(activeDocumentProvider).doc ?? doc;
    final noteCtrl = TextEditingController(text: initialNote);
    final tagCapsuleCtrl = TagCapsuleController();
    final contextTags = <String>[
      ...liveDoc.meta.tags,
      ...liveDoc.highlights.expand((h) => h.displayTags),
    ];
    String chosenColor = initialColor;
    final hasEmbeddedImage = cleanQuote.contains('![');
    final hasMarkdownTable = containsMarkdownTable(cleanQuote);
    final hasRichPreview = hasEmbeddedImage || hasMarkdownTable;
    bool didTriggerSave = false;
    Future<void>? pendingSaveFuture;

    void commitNewHighlightNow() {
      if (didTriggerSave) return;
      didTriggerSave = true;
      final note = noteCtrl.text.trim();
      final tags = tagCapsuleCtrl.finalizeTags();
      final latestDoc = ref.read(activeDocumentProvider).doc ?? liveDoc;
      pendingSaveFuture = _saveQuickHighlight(
        doc: latestDoc,
        text: cleanQuote,
        color: chosenColor,
        startOffset: startOffset,
        endOffset: endOffset,
        note: note,
        tags: tags,
        isAiBlog: isAiBlog,
      ).then((_) {
        if (tags.isNotEmpty && mounted) {
          ref.invalidate(tagStatsProvider);
        }
      });
    }

    await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: false,
      constraints: const BoxConstraints(maxWidth: double.infinity),
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.28),
      builder: (sheetCtx) {
        return StatefulBuilder(
          builder: (sheetCtx, setSheetState) {
            final palette = ref.read(paletteProvider);
            final settings = ref.read(settingsProvider);
            final duoState = ref.read(duoShellStateProvider);
            final mq = MediaQuery.of(sheetCtx);
            final kbBottom = mq.viewInsets.bottom;
            final duoSafe = duoState.modalHorizontalSafePadding(mq);
            final bottomSafe = math.max(mq.padding.bottom, 12.0);
            final maxSheetH =
                (mq.size.height - kbBottom - mq.padding.top - 24.0)
                    .clamp(240.0, mq.size.height * 0.72);
            final titleText = isAiBlog
                ? '创建 AI 博客划线与批注'
                : (hasMarkdownTable && hasEmbeddedImage
                    ? '创建图文与表格摘录'
                    : hasMarkdownTable
                        ? '创建表格摘录与批注'
                        : hasEmbeddedImage
                            ? '创建图文摘录与批注'
                            : '创建精读划线与批注');

            return Padding(
              padding: EdgeInsets.only(
                left: duoSafe.left,
                right: duoSafe.right,
                bottom: kbBottom,
              ),
              child: Align(
                alignment: Alignment.bottomCenter,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: 580,
                    maxHeight: maxSheetH,
                  ),
                  child: MasterpieceGlassScope(
                    enabled: settings.isWallpaperEnabled,
                    glassOpacity:
                        settings.readerGlassOpacity.clamp(0.80, 0.94),
                    wallpaperMode: settings.wallpaperMode,
                    child: FrostedGlassSurface(
                      key: const ValueKey('create_highlight_bottom_sheet'),
                      palette: palette,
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
                          // Drag pill
                          Center(
                            child: Container(
                              width: 38,
                              height: 4.5,
                              decoration: BoxDecoration(
                                color: palette.textMuted.withValues(alpha: 0.36),
                                borderRadius: BorderRadius.circular(999),
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),

                          // Header Row: Title + 5 1-tap Color Dots + Close Icon
                          Wrap(
                            spacing: 10,
                            runSpacing: 8,
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    LucideIcons.highlighter,
                                    size: 15,
                                    color: palette.accent,
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    titleText,
                                    style: TextStyle(
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w800,
                                      color: palette.textPrimary,
                                    ),
                                  ),
                                ],
                              ),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  for (final c in _highlightColors)
                                    GestureDetector(
                                      key: ValueKey('create_sheet_color_${c.id}'),
                                      behavior: HitTestBehavior.opaque,
                                      onTap: () {
                                        ReaderHaptics.selectionTick(
                                          bypassThrottle: true,
                                        );
                                        setSheetState(() => chosenColor = c.id);
                                      },
                                      child: Container(
                                        width: 25,
                                        height: 25,
                                        margin: const EdgeInsets.only(right: 7),
                                        decoration: BoxDecoration(
                                          color: c.dotColor,
                                          shape: BoxShape.circle,
                                          border: Border.all(
                                            color: chosenColor == c.id
                                                ? palette.textPrimary
                                                : Colors.transparent,
                                            width: 2.2,
                                          ),
                                        ),
                                        child: chosenColor == c.id
                                            ? const Icon(
                                                LucideIcons.check,
                                                size: 13,
                                                color: Colors.white,
                                              )
                                            : null,
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ),

                          if (subtitleHint != null &&
                              subtitleHint.trim().isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Text(
                              subtitleHint,
                              style: TextStyle(
                                fontSize: 11.8,
                                color: palette.textSecondary,
                              ),
                            ),
                          ],

                          const SizedBox(height: 10),

                          // Scrollable Quote Preview + Note Input + Tag Capsule Editor
                          Flexible(
                            child: SingleChildScrollView(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    constraints: BoxConstraints(
                                      maxHeight: hasRichPreview ? 220 : 112,
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 11,
                                      vertical: 8,
                                    ),
                                    decoration: BoxDecoration(
                                      color: palette.surfaceElevated
                                          .withValues(alpha: 0.62),
                                      borderRadius: BorderRadius.circular(11),
                                      border: Border(
                                        left: BorderSide(
                                          color: _highlightColors
                                                  .where(
                                                    (c) => c.id == chosenColor,
                                                  )
                                                  .firstOrNull
                                                  ?.dotColor ??
                                              palette.accent,
                                          width: 3.5,
                                        ),
                                      ),
                                    ),
                                    child: SingleChildScrollView(
                                      child: hasRichPreview
                                          ? NativeMarkdownView(
                                              markdown: cleanQuote,
                                              palette: palette,
                                              baseFontSize: 12.6,
                                              lineHeight: 1.48,
                                              selectable: false,
                                              sourceUrl:
                                                  liveDoc.meta.sourceUrl ??
                                                      liveDoc.meta.url,
                                              maxImageHeight: 140,
                                            )
                                          : Text(
                                              cleanQuote,
                                              style: TextStyle(
                                                fontSize: 12.8,
                                                height: 1.5,
                                                color: palette.textPrimary,
                                              ),
                                            ),
                                    ),
                                  ),
                                  const SizedBox(height: 12),
                                  Text(
                                    '批注思考（可选）',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: palette.textSecondary,
                                    ),
                                  ),
                                  const SizedBox(height: 5),
                                  ShadInput(
                                    key: const ValueKey(
                                      'create_sheet_note_input',
                                    ),
                                    controller: noteCtrl,
                                    minLines: 2,
                                    maxLines: 4,
                                    placeholder: const Text(
                                      '记录此刻的灵感、质疑或行动点...',
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  Text(
                                    '标签胶囊（点选推荐、输入自动补全或回车新建）',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: palette.textSecondary,
                                    ),
                                  ),
                                  const SizedBox(height: 5),
                                  TagCapsuleEditor(
                                    controller: tagCapsuleCtrl,
                                    contextTags: contextTags,
                                    placeholder: '点选或输入 #标签，回车添加...',
                                  ),
                                ],
                              ),
                            ),
                          ),

                          const SizedBox(height: 12),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              ShadButton.ghost(
                                key: const ValueKey('create_sheet_cancel_btn'),
                                size: ShadButtonSize.sm,
                                onPressed: () {
                                  FocusManager.instance.primaryFocus?.unfocus();
                                  Navigator.of(sheetCtx).pop(false);
                                },
                                child: const Text('取消'),
                              ),
                              const SizedBox(width: 8),
                              ShadButton(
                                key: const ValueKey('create_sheet_save_btn'),
                                size: ShadButtonSize.sm,
                                onPressed: () {
                                  commitNewHighlightNow();
                                  FocusManager.instance.primaryFocus?.unfocus();
                                  Navigator.of(sheetCtx).pop(true);
                                },
                                child: const Text('保存划线'),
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
          },
        );
      },
    );

    Future<void>.delayed(const Duration(milliseconds: 350), () {
      noteCtrl.dispose();
      tagCapsuleCtrl.dispose();
    });

    if (pendingSaveFuture != null) {
      await pendingSaveFuture;
    }
  }

  /// Point-to-Point Highlight Picker tap handler (works in both `原文精读` and `AI 深度博客`!):
  /// 1st tap marks start anchor block; 2nd tap marks end anchor block, uploads any interleaved images to OSS,
  /// and opens the Highlight Creator dialog with live Markdown/image preview!
  Future<void> _handlePickerBlockTap(
    DocumentFull doc,
    int tappedBlockIndex, {
    bool isAiBlog = false,
  }) async {
    if (!_isPickerMode) return;
    final activeBlocks = isAiBlog ? doc.blogBlocks : doc.blocks;
    if (tappedBlockIndex < 0 || tappedBlockIndex >= activeBlocks.length) return;

    if (_pickerStartBlockIdx == null) {
      ReaderHaptics.selectionTick(bypassThrottle: true);
      setState(() => _pickerStartBlockIdx = tappedBlockIndex);
      return;
    }
    ReaderHaptics.lightTap();

    final firstIdx = math.min(_pickerStartBlockIdx!, tappedBlockIndex);
    final lastIdx = math.max(_pickerStartBlockIdx!, tappedBlockIndex);
    final startOffset = activeBlocks[firstIdx].charStart;
    final endOffset =
        math.max(activeBlocks[lastIdx].charEnd, startOffset + 1);

    setState(() => _pickerStartBlockIdx = null);

    final extracted = _assembleImmediateMixedMarkdown(
      blocks: activeBlocks,
      firstBlockIdx: firstIdx,
      lastBlockIdx: lastIdx,
      textStart: startOffset,
      textEnd: endOffset,
    );

    if (!mounted) return;
    if (extracted.trim().isNotEmpty) {
      await _showCreateHighlightDialog(
        doc: doc,
        quoteText: extracted.trim(),
        startOffset: isAiBlog ? null : startOffset,
        endOffset: isAiBlog ? null : endOffset,
        isAiBlog: isAiBlog,
      );
    }
  }

  Future<void> _uploadImageToOssAndHighlight({
    required DocumentFull doc,
    required ArticleBlockModel imageBlock,
    bool isAiBlog = false,
  }) async {
    if (imageBlock.src.trim().isEmpty ||
        _uploadingImageSrcs.contains(imageBlock.src)) {
      return;
    }
    ReaderHaptics.lightTap();
    setState(() => _uploadingImageSrcs.add(imageBlock.src));

    final liveDoc = ref.read(activeDocumentProvider).doc ?? doc;
    final up = await _uploadSingleImageToOssIfConfigured(
      doc: liveDoc,
      imageUrl: imageBlock.src,
    );

    if (mounted) {
      setState(() => _uploadingImageSrcs.remove(imageBlock.src));
    }
    if (!mounted) return;

    final altClean = imageBlock.alt.trim();
    final mdText = '![$altClean](${up.url})';
    final hint = up.uploadedToOss
        ? '✅ 图片已成功转存至阿里云 OSS 图床，可补充读书批注与 #标签'
        : (up.errorMessage != null
            ? '⚠️ OSS 图床转存未成功（${up.errorMessage}），已使用原图地址生成摘录'
            : '尚未配置阿里云 OSS 图床，已使用原图地址生成摘录');

    final latestDoc = ref.read(activeDocumentProvider).doc ?? liveDoc;
    await _showCreateHighlightDialog(
      doc: latestDoc,
      quoteText: mdText,
      startOffset: isAiBlog ? null : imageBlock.charStart,
      endOffset: isAiBlog ? null : imageBlock.charStart + 1,
      initialColor: 'blue',
      initialNote: altClean,
      subtitleHint: hint,
      isAiBlog: isAiBlog,
    );
  }

  /// Unified highlight tap handler across `原文精读`, `AI 深度博客`, and desktop margin notes:
  /// - When the desktop right highlight list (`划线笔记`) is open, scrolls directly to and
  ///   flashes the corresponding highlight card without popping the bottom quick sheet.
  /// - Otherwise opens the frosted-glass quick edit bottom sheet as before.
  void _handleTapExistingHighlight({
    required DocumentFull doc,
    required HighlightItem highlight,
  }) {
    final screenW = MediaQuery.sizeOf(context).width;
    final rightTab = ref.read(rightInspectorTabProvider);
    final isRightNotebookVisible = screenW >= 980 && rightTab == 'notebook';
    if (isRightNotebookVisible) {
      ReaderHaptics.lightTap();
      ref.read(pendingFocusHighlightIdProvider.notifier).state = highlight.id;
      return;
    }
    _showHighlightQuickSheet(
      doc: doc,
      initialHighlight: highlight,
    );
  }

  /// Frosted Glass Bottom Sheet (`底部毛玻璃半屏抽屉`) shown when tapping any existing highlight in the reader:
  /// - 1-tap highlight color dots
  /// - Enriched quote & interleaved zoomable image thumbnail preview
  /// - Live editable `批注` (`Note`) & `#标签` (`TagCapsuleEditor`), auto-saved on dismiss or `保存修改`
  /// - `删除` & `全部高亮` (opens `划线笔记` and scrolls directly to this highlight card!)
  Future<void> _showHighlightQuickSheet({
    required DocumentFull doc,
    required HighlightItem initialHighlight,
  }) async {
    ReaderHaptics.lightTap();
    final liveDoc = ref.read(activeDocumentProvider).doc ?? doc;
    final currentHl = liveDoc.highlights
            .where((h) => h.id == initialHighlight.id)
            .firstOrNull ??
        initialHighlight;

    final noteCtrl = TextEditingController(text: currentHl.note);
    final tagCtrl = TagCapsuleController(initialTags: currentHl.displayTags);
    final contextTags = <String>[
      ...liveDoc.meta.tags,
      ...liveDoc.highlights.expand((h) => h.displayTags),
    ];
    String chosenColor = currentHl.color;
    bool didDelete = false;
    bool jumpToAllHighlights = false;
    bool didCommitQuickSheet = false;
    Future<void>? pendingQuickSheetFuture;

    void commitQuickSheetNow() {
      if (didCommitQuickSheet || !mounted) return;
      didCommitQuickSheet = true;
      if (didDelete) {
        pendingQuickSheetFuture = ref
            .read(activeDocumentProvider.notifier)
            .deleteHighlight(currentHl.id)
            .then((_) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('已删除划线笔记'),
              duration: Duration(milliseconds: 1100),
              behavior: SnackBarBehavior.floating,
            ),
          );
        });
        return;
      }

      final editedNote = noteCtrl.text.trim();
      final editedUserTags = tagCtrl.finalizeTags();
      final mergedTags = currentHl.mergeUserTags(editedUserTags);
      final tagsChanged =
          mergedTags.length != currentHl.tags.length ||
              !mergedTags.every((t) => currentHl.tags.contains(t));
      final hasEdits = editedNote != currentHl.note.trim() ||
          chosenColor != currentHl.color ||
          tagsChanged;

      if (hasEdits) {
        final updFuture =
            ref.read(activeDocumentProvider.notifier).updateHighlight(
                  highlightId: currentHl.id,
                  note: editedNote,
                  color: chosenColor,
                  tags: mergedTags,
                );
        ReaderHaptics.confirmSuccess();
        pendingQuickSheetFuture = updFuture.then((_) {
          if (tagsChanged && mounted) {
            ref.invalidate(tagStatsProvider);
          }
        });
      }
    }

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: false,
      constraints: const BoxConstraints(maxWidth: double.infinity),
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.28),
      builder: (sheetCtx) {
        return StatefulBuilder(
          builder: (sheetCtx, setSheetState) {
            final palette = ref.read(paletteProvider);
            final settings = ref.read(settingsProvider);
            final duoState = ref.read(duoShellStateProvider);
            final mq = MediaQuery.of(sheetCtx);
            final kbBottom = mq.viewInsets.bottom;
            final duoSafe = duoState.modalHorizontalSafePadding(mq);
            final bottomSafe = math.max(mq.padding.bottom, 12.0);
            final maxSheetH =
                (mq.size.height - kbBottom - mq.padding.top - 24.0)
                    .clamp(240.0, mq.size.height * 0.68);
            final enrichedMd =
                enrichHighlightMarkdownWithDocumentImages(currentHl, liveDoc);
            final hasRichMd = highlightMarkdownNeedsRichRender(enrichedMd);

            return Padding(
              padding: EdgeInsets.only(
                left: duoSafe.left,
                right: duoSafe.right,
                bottom: kbBottom,
              ),
              child: Align(
                alignment: Alignment.bottomCenter,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: 580,
                    maxHeight: maxSheetH,
                  ),
                  child: MasterpieceGlassScope(
                    enabled: settings.isWallpaperEnabled,
                    glassOpacity:
                        settings.readerGlassOpacity.clamp(0.80, 0.94),
                    wallpaperMode: settings.wallpaperMode,
                    child: FrostedGlassSurface(
                      key: const ValueKey('highlight_quick_bottom_sheet'),
                      palette: palette,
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
                          // Drag pill
                          Center(
                            child: Container(
                              width: 38,
                              height: 4.5,
                              decoration: BoxDecoration(
                                color: palette.textMuted.withValues(alpha: 0.36),
                                borderRadius: BorderRadius.circular(999),
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),

                          // Top Action Bar: Color Dots + AI Blog Badge + `全部高亮` + Delete
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  for (final c in _highlightColors) ...[
                                    GestureDetector(
                                      key: ValueKey('quick_sheet_color_${c.id}'),
                                      behavior: HitTestBehavior.opaque,
                                      onTap: () {
                                        ReaderHaptics.selectionTick(
                                          bypassThrottle: true,
                                        );
                                        setSheetState(() => chosenColor = c.id);
                                      },
                                      child: Container(
                                        width: 25,
                                        height: 25,
                                        margin: const EdgeInsets.only(right: 7),
                                        decoration: BoxDecoration(
                                          color: c.dotColor,
                                          shape: BoxShape.circle,
                                          border: Border.all(
                                            color: chosenColor == c.id
                                                ? palette.textPrimary
                                                : Colors.transparent,
                                            width: 2.2,
                                          ),
                                        ),
                                        child: chosenColor == c.id
                                            ? const Icon(
                                                LucideIcons.check,
                                                size: 13,
                                                color: Colors.white,
                                              )
                                            : null,
                                      ),
                                    ),
                                  ],
                                  if (currentHl.isAiBlogHighlight)
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 7,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        color: palette.accentSoft,
                                        borderRadius: BorderRadius.circular(999),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            LucideIcons.sparkles,
                                            size: 11,
                                            color: palette.accent,
                                          ),
                                          const SizedBox(width: 3),
                                          Text(
                                            'AI博客',
                                            style: TextStyle(
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.w700,
                                              color: palette.accent,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                ],
                              ),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  GestureDetector(
                                    key: const ValueKey(
                                      'quick_sheet_all_highlights_btn',
                                    ),
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () {
                                      ReaderHaptics.lightTap();
                                      jumpToAllHighlights = true;
                                      commitQuickSheetNow();
                                      ref
                                          .read(pendingFocusHighlightIdProvider
                                              .notifier)
                                          .state = currentHl.id;
                                      ref
                                          .read(rightInspectorTabProvider
                                              .notifier)
                                          .state = 'notebook';
                                      FocusManager.instance.primaryFocus
                                          ?.unfocus();
                                      Navigator.of(sheetCtx).pop();
                                    },
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 11,
                                        vertical: 6,
                                      ),
                                      decoration: BoxDecoration(
                                        color: palette.accentSoft,
                                        borderRadius: BorderRadius.circular(999),
                                        border: Border.all(
                                          color: palette.accent
                                              .withValues(alpha: 0.35),
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            LucideIcons.listTodo,
                                            size: 13,
                                            color: palette.accent,
                                          ),
                                          const SizedBox(width: 5),
                                          Text(
                                            '全部高亮',
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w700,
                                              color: palette.accent,
                                            ),
                                          ),
                                          const SizedBox(width: 2),
                                          Icon(
                                            LucideIcons.chevronRight,
                                            size: 13,
                                            color: palette.accent,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Tooltip(
                                    message: '删除此条划线',
                                    child: GestureDetector(
                                      key: const ValueKey(
                                        'quick_sheet_delete_btn',
                                      ),
                                      behavior: HitTestBehavior.opaque,
                                      onTap: () {
                                        ReaderHaptics.lightTap();
                                        didDelete = true;
                                        commitQuickSheetNow();
                                        FocusManager.instance.primaryFocus
                                            ?.unfocus();
                                        Navigator.of(sheetCtx).pop();
                                      },
                                      child: Container(
                                        width: 31,
                                        height: 31,
                                        decoration: BoxDecoration(
                                          color: palette.danger
                                              .withValues(alpha: 0.12),
                                          shape: BoxShape.circle,
                                        ),
                                        child: Icon(
                                          LucideIcons.trash2,
                                          size: 14,
                                          color: palette.danger,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),

                          const SizedBox(height: 12),

                          // Scrollable Quote Preview + Note Input + Tag Capsule Editor
                          Flexible(
                            child: SingleChildScrollView(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    constraints: BoxConstraints(
                                      maxHeight: hasRichMd ? 220 : 108,
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 11,
                                      vertical: 8,
                                    ),
                                    decoration: BoxDecoration(
                                      color: palette.surfaceElevated
                                          .withValues(alpha: 0.62),
                                      borderRadius: BorderRadius.circular(11),
                                      border: Border(
                                        left: BorderSide(
                                          color: _highlightColors
                                                  .where(
                                                    (c) => c.id == chosenColor,
                                                  )
                                                  .firstOrNull
                                                  ?.dotColor ??
                                              palette.accent,
                                          width: 3.5,
                                        ),
                                      ),
                                    ),
                                    child: SingleChildScrollView(
                                      child: hasRichMd
                                          ? NativeMarkdownView(
                                              markdown: enrichedMd,
                                              palette: palette,
                                              baseFontSize: 12.6,
                                              lineHeight: 1.48,
                                              selectable: false,
                                              sourceUrl:
                                                  liveDoc.meta.sourceUrl ??
                                                      liveDoc.meta.url,
                                              maxImageHeight: 140,
                                            )
                                          : Text(
                                              enrichedMd,
                                              style: TextStyle(
                                                fontSize: 12.8,
                                                height: 1.48,
                                                color: palette.textPrimary,
                                              ),
                                            ),
                                    ),
                                  ),
                                  const SizedBox(height: 12),
                                  Text(
                                    '读书批注',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: palette.textSecondary,
                                    ),
                                  ),
                                  const SizedBox(height: 5),
                                  ShadInput(
                                    key: const ValueKey(
                                      'quick_sheet_note_input',
                                    ),
                                    controller: noteCtrl,
                                    minLines: 2,
                                    maxLines: 4,
                                    placeholder: const Text(
                                      '输入或修改对这段内容的批注感悟...',
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  Text(
                                    '标签设置',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: palette.textSecondary,
                                    ),
                                  ),
                                  const SizedBox(height: 5),
                                  TagCapsuleEditor(
                                    controller: tagCtrl,
                                    contextTags: contextTags,
                                    placeholder: '点选或输入 #标签，回车添加...',
                                  ),
                                ],
                              ),
                            ),
                          ),

                          const SizedBox(height: 12),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              ShadButton.ghost(
                                size: ShadButtonSize.sm,
                                onPressed: () {
                                  commitQuickSheetNow();
                                  FocusManager.instance.primaryFocus?.unfocus();
                                  Navigator.of(sheetCtx).pop();
                                },
                                child: const Text('收起'),
                              ),
                              const SizedBox(width: 8),
                              ShadButton(
                                key: const ValueKey('quick_sheet_save_btn'),
                                size: ShadButtonSize.sm,
                                onPressed: () {
                                  commitQuickSheetNow();
                                  FocusManager.instance.primaryFocus?.unfocus();
                                  Navigator.of(sheetCtx).pop();
                                },
                                child: const Text('保存批注'),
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
          },
        );
      },
    );

    commitQuickSheetNow();

    Future<void>.delayed(const Duration(milliseconds: 350), () {
      noteCtrl.dispose();
      tagCtrl.dispose();
    });

    if (pendingQuickSheetFuture != null) {
      await pendingQuickSheetFuture;
    }

    if (jumpToAllHighlights && mounted && !didDelete) {
      ref.read(pendingFocusHighlightIdProvider.notifier).state = currentHl.id;
      if (ref.read(rightInspectorTabProvider) != 'notebook') {
        ref.read(rightInspectorTabProvider.notifier).state = 'notebook';
      }
    }
  }

  void _showImageZoomDialog({
    required DocumentFull doc,
    required ArticleBlockModel imageBlock,
    required Map<String, String> headers,
    required ReaderPalette palette,
  }) {
    showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.86),
      builder: (ctx) {
        return Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                onTap: () => Navigator.of(ctx).pop(),
                child: InteractiveViewer(
                  minScale: 0.6,
                  maxScale: 4.5,
                  child: Center(
                    child: CachedNetworkImage(
                      imageUrl: imageBlock.src,
                      httpHeaders: headers,
                      fit: BoxFit.contain,
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              top: 24,
              right: 24,
              child: Row(
                children: [
                  ShadButton(
                    size: ShadButtonSize.sm,
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      _uploadImageToOssAndHighlight(
                        doc: doc,
                        imageBlock: imageBlock,
                      );
                    },
                    icon: const Padding(
                      padding: EdgeInsets.only(right: 6),
                      child: Icon(LucideIcons.cloudUpload, size: 14),
                    ),
                    child: const Text('上传图床并摘录'),
                  ),
                  const SizedBox(width: 10),
                  ShadButton.secondary(
                    width: 36,
                    height: 36,
                    padding: EdgeInsets.zero,
                    onPressed: () => Navigator.of(ctx).pop(),
                    child: const Icon(LucideIcons.x, size: 16),
                  ),
                ],
              ),
            ),
            if (imageBlock.alt.trim().isNotEmpty)
              Positioned(
                left: 24,
                right: 24,
                bottom: 28,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.72),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      imageBlock.alt.trim(),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 13,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
    final settings = ref.watch(settingsProvider);
    final activeState = ref.watch(activeDocumentProvider);
    final ttsCtrl = ref.watch(ttsControllerProvider);
    final rightTab = ref.watch(rightInspectorTabProvider);

    final doc = activeState.doc;
    _bindTtsFollowScrollListener(ttsCtrl);
    _syncDocTransition(doc);
    _maybeEvaluateAutoCleanAndWorkInsight(doc);

    ref.listen<String>(duoReaderViewModeProvider, (_, nextMode) {
      if (mounted && _viewMode != nextMode) {
        setState(() => _viewMode = nextMode);
      }
    });
    ref.listen<bool>(duoReaderPickerModeProvider, (_, nextPicker) {
      if (mounted && _isPickerMode != nextPicker) {
        setState(() {
          _isPickerMode = nextPicker;
          _pickerStartBlockIdx = null;
        });
      }
    });
    ref.listen<String?>(pendingOpenQuestDocIdProvider, (_, nextQuestDocId) {
      if (mounted &&
          nextQuestDocId != null &&
          doc != null &&
          doc.meta.id == nextQuestDocId) {
        ref.read(pendingOpenQuestDocIdProvider.notifier).state = null;
        showArticleQuestDialog(
          context,
          documentId: doc.meta.id,
          documentTitle: doc.meta.title,
          onJumpToSourceBlock: (bi) => _jumpToReaderBlockIndex(doc, bi),
        );
      }
    });
    ref.listen<({String docId, int tick})?>(pendingWorkLensTriggerProvider,
        (_, nextWorkLens) {
      if (mounted &&
          nextWorkLens != null &&
          doc != null &&
          doc.meta.id == nextWorkLens.docId) {
        ref.read(pendingWorkLensTriggerProvider.notifier).state = null;
        unawaited(_loadOrAnalyzeWorkInsight(doc, force: true));
      }
    });
    ref.listen<int>(ttsRefocusRequestProvider, (_, __) {
      if (!mounted || doc == null) return;
      final liveTts = ref.read(ttsControllerProvider).value;
      if (!liveTts.isActive || liveTts.documentId != doc.meta.id) return;
      if (_viewMode != liveTts.sourceMode) {
        setState(() => _viewMode = liveTts.sourceMode);
      }
      _lastAutoScrolledTtsKey = null;
      _scrollToSpokenTtsBlock(
        sourceMode: liveTts.sourceMode,
        blockIndex: liveTts.currentBlockIndex,
      );
    });

    final pendingJumpReq = ref.watch(pendingJumpHighlightRequestProvider);
    if (doc != null && pendingJumpReq != null) {
      _handlePendingJumpRequest(doc, pendingJumpReq);
    } else if (doc != null &&
        activeState.pendingJumpHighlightCharOffset != null) {
      _handlePendingJumpOffset(doc, activeState.pendingJumpHighlightCharOffset);
    }

    final glassScope = MasterpieceGlassScope.of(context);
    final glassActive = glassScope.enabled;

    // 1. Empty / Loading / Error States when `doc == null`
    if (doc == null) {
      if (activeState.isLoadingBody) {
        return ColoredBox(
          color: glassActive ? Colors.transparent : palette.background,
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 26,
                  height: 26,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.4,
                    color: palette.accent,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  '正在解析文档 AST 与排版布局...',
                  style: TextStyle(fontSize: 13.5, color: palette.textMuted),
                ),
              ],
            ),
          ),
        );
      }

      if (activeState.error != null) {
        return ColoredBox(
          color: glassActive ? Colors.transparent : palette.background,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(LucideIcons.info, size: 32, color: palette.danger),
                  const SizedBox(height: 12),
                  Text(
                    '打开文档时遇到错误',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: palette.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    activeState.error!,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13, color: palette.textMuted),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (widget.onBack != null) ...[
                        ShadButton.outline(
                          onPressed: widget.onBack,
                          child: const Text('返回'),
                        ),
                        const SizedBox(width: 10),
                      ],
                      ShadButton(
                        onPressed: () => ref
                            .read(activeDocumentProvider.notifier)
                            .selectDocument(activeState.selectedId),
                        child: const Text('重新加载'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      }

      return _EmptyReaderGuide(palette: palette);
    }

    return ColoredBox(
      color: (glassActive && _viewMode != 'web')
          ? Colors.transparent
          : palette.background,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 2. Sticky Top Quick-Action Capsule Bar (pinned across all postures!)
          if (widget.hideTopToolbar)
            _buildDuoPinnedQuickCapsuleBar(
              context: context,
              doc: doc,
              activeState: activeState,
              palette: palette,
              settings: settings,
              ttsCtrl: ttsCtrl,
              rightTab: rightTab,
            )
          else
            _buildStickyToolbar(
              context: context,
              doc: doc,
              activeState: activeState,
              palette: palette,
              settings: settings,
              ttsCtrl: ttsCtrl,
              rightTab: rightTab,
            ),

          // 3. Zero-Rebuild 120Hz Reading Progress Hairline
          if (_viewMode == 'reader')
            ValueListenableBuilder<double>(
              valueListenable: _readingProgressNotifier,
              builder: (_, prog, __) => LinearProgressIndicator(
                value: prog.clamp(0.0, 1.0),
                minHeight: 2,
                backgroundColor: palette.border,
                valueColor: AlwaysStoppedAnimation<Color>(palette.accent),
              ),
            )
          else
            Divider(height: 2, thickness: 1, color: palette.border),

          // Point-to-Point Highlight Picker Guidance Banner
          if (_isPickerMode && _viewMode == 'reader')
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
              color: palette.accentSoft,
              child: Row(
                children: [
                  Icon(LucideIcons.highlighter, size: 14, color: palette.accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _pickerStartBlockIdx == null
                          ? '点选划线已开启：第 1 步，轻点任意段落标记【起点】'
                          : '起点已锁定（第 ${_pickerStartBlockIdx! + 1} 段）：第 2 步，轻点结束段落即可完成划线（再次点击同段仅划本段）',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: palette.textPrimary,
                      ),
                    ),
                  ),
                  if (_pickerStartBlockIdx != null)
                    TextButton(
                      onPressed: () =>
                          setState(() => _pickerStartBlockIdx = null),
                      child: Text(
                        '重选起点',
                        style: TextStyle(fontSize: 12, color: palette.accent),
                      ),
                    ),
                    InkWell(
                    onTap: () => _setPickerMode(false),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        LucideIcons.x,
                        size: 14,
                        color: palette.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),

          // 4. Main Reading Area (Video Delegation / Native 120Hz AST / AI Blog / Isolated WebView)
          Expanded(
            child: _buildMainContentArea(
              doc: doc,
              activeState: activeState,
              palette: palette,
              settings: settings,
              ttsCtrl: ttsCtrl,
            ),
          ),
        ],
      ),
    );
  }

  bool _isViewModeActionId(String id) {
    return id == ReaderTopBarActionIds.viewReader ||
        id == ReaderTopBarActionIds.viewBlog ||
        id == ReaderTopBarActionIds.viewWeb;
  }

  Widget _buildViewModeSegmentChip({
    required String actionId,
    required DocumentFull doc,
    required ReaderPalette palette,
    required bool useCompactLabels,
  }) {
    return switch (actionId) {
      ReaderTopBarActionIds.viewReader => _ModeSegmentChip(
          key: const ValueKey('top_pinned_view_reader'),
          label: useCompactLabels ? '精读' : '原文精读',
          icon:
              doc.meta.isVideo ? LucideIcons.video : LucideIcons.bookOpen,
          isSelected: _viewMode == 'reader',
          palette: palette,
          onTap: () => _setViewMode('reader'),
        ),
      ReaderTopBarActionIds.viewBlog => _ModeSegmentChip(
          key: const ValueKey('top_pinned_view_blog'),
          label: useCompactLabels ? 'AI博客' : 'AI 深度博客',
          icon: LucideIcons.sparkles,
          isSelected: _viewMode == 'blog',
          badgeDot: doc.meta.hasBlog,
          palette: palette,
          onTap: () => _setViewMode('blog'),
        ),
      ReaderTopBarActionIds.viewWeb => _ModeSegmentChip(
          key: const ValueKey('top_pinned_view_web'),
          label: useCompactLabels ? '原网页' : '原网页视图',
          icon: LucideIcons.globe,
          isSelected: _viewMode == 'web',
          palette: palette,
          onTap: () => _setViewMode('web'),
        ),
      _ => const SizedBox.shrink(),
    };
  }

  Widget? _buildPinnedActionWidget({
    required String actionId,
    required BuildContext context,
    required DocumentFull doc,
    required ActiveDocumentState activeState,
    required ReaderPalette palette,
    required AppSettings settings,
    required TtsAudiobookController ttsCtrl,
    required String? rightTab,
    required Color pillFill,
    required bool useCompactLabels,
    required bool isDuoBar,
  }) {
    final sourceUrl = doc.meta.sourceUrl ?? doc.meta.url;
    switch (actionId) {
      case ReaderTopBarActionIds.picker:
        if (_viewMode != 'reader' &&
            !(_viewMode == 'blog' && doc.blogBlocks.isNotEmpty)) {
          return null;
        }
        return _QuickHeaderCapsuleChip(
          key: const ValueKey('top_pinned_picker'),
          icon: LucideIcons.highlighter,
          label: useCompactLabels
              ? (_isPickerMode ? '退出' : '划线')
              : '点选划线',
          active: _isPickerMode,
          palette: palette,
          pillFill: pillFill,
          onTap: () => _setPickerMode(!_isPickerMode),
        );

      case ReaderTopBarActionIds.cleanNoise:
        if (doc.meta.isVideo || _viewMode != 'reader') return null;
        return _QuickHeaderCapsuleChip(
          key: ValueKey(
            isDuoBar ? 'duo_reader_clean_noise_btn' : 'reader_clean_noise_btn',
          ),
          icon: activeState.isCleaningNoise
              ? LucideIcons.sparkles
              : (doc.isCleaned
                  ? LucideIcons.sparkles
                  : LucideIcons.wandSparkles),
          label: activeState.isCleaningNoise
              ? (useCompactLabels ? '净化中' : '净化中…')
              : (doc.isCleaned
                  ? (useCompactLabels
                      ? '已净${doc.cleanedRemovedCount}'
                      : '已净 ${doc.cleanedRemovedCount} 处')
                  : (doc.hasCleanCache
                      ? (useCompactLabels ? '恢复净化' : '恢复纯净版')
                      : (useCompactLabels ? '净化' : '净化正文'))),
          active: activeState.isCleaningNoise || doc.isCleaned,
          palette: palette,
          pillFill: pillFill,
          tooltip: doc.isCleaned
              ? '${doc.cleanSummaryReason ?? "已自动剔除无关栏目与推广噪音"}\n点击切回原版 · 长按重新调用 Codex 深度净化'
              : '调用 Codex 智能体手术刀式剔除网站导航菜单、计数器与推广噪音',
          onTap: () => _handleSmartCleanAction(doc),
          onLongPress: () =>
              _handleSmartCleanAction(doc, forceReClean: true),
        );

      case ReaderTopBarActionIds.typography:
        if (useCompactLabels) return null;
        return ShadPopover(
          key: const ValueKey('top_pinned_typography'),
          controller: _typoPopoverController,
          padding: const EdgeInsets.all(16),
          popover: (ctx) => _TypographyPopoverContent(
            settings: settings,
            palette: palette,
            onUpdateSettings: (map) =>
                ref.read(settingsProvider.notifier).updateMap(map),
            onSelectTheme: (t) =>
                ref.read(settingsProvider.notifier).setTheme(t),
          ),
          child: Tooltip(
            message: '阅读排版与主题 (Aa)',
            child: ShadButton.outline(
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 9),
              onPressed: _typoPopoverController.toggle,
              child: Text(
                'Aa',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: palette.textPrimary,
                ),
              ),
            ),
          ),
        );

      case ReaderTopBarActionIds.tts:
        if (doc.meta.isVideo || (isDuoBar && _viewMode == 'web')) {
          return null;
        }
        return ValueListenableBuilder<TtsPlaybackState>(
          key: const ValueKey('top_pinned_tts'),
          valueListenable: ttsCtrl,
          builder: (_, ttsState, __) {
            final activeMode = _viewMode == 'blog' ? 'blog' : 'reader';
            final isSameDocAndMode = ttsState.isActive &&
                ttsState.documentId == doc.meta.id &&
                ttsState.sourceMode == activeMode;
            final isPlayingNow = isSameDocAndMode && ttsState.isPlaying;
            void handleTap() {
              ReaderHaptics.lightTap();
              if (isSameDocAndMode) {
                ttsCtrl.togglePauseResume();
              } else {
                ttsCtrl.startDocument(
                  doc,
                  speed: settings.ttsSpeed,
                  sourceMode: activeMode,
                );
              }
            }

            if (!useCompactLabels && !isDuoBar) {
              return Tooltip(
                message: isPlayingNow ? '暂停语音朗读' : '朗读本文 (超拟人 TTS)',
                child: ShadButton.outline(
                  width: 32,
                  height: 32,
                  padding: EdgeInsets.zero,
                  backgroundColor:
                      isSameDocAndMode ? palette.accentSoft : null,
                  onPressed: handleTap,
                  child: Icon(
                    isPlayingNow ? LucideIcons.pause : LucideIcons.volume2,
                    size: 15,
                    color: isSameDocAndMode
                        ? palette.accent
                        : palette.textSecondary,
                  ),
                ),
              );
            }
            return _QuickHeaderCapsuleChip(
              icon:
                  isPlayingNow ? LucideIcons.pause : LucideIcons.headphones,
              label: isPlayingNow ? '暂停' : '听书',
              active: isSameDocAndMode,
              palette: palette,
              pillFill: pillFill,
              onTap: handleTap,
            );
          },
        );

      case ReaderTopBarActionIds.workLens:
        return _QuickHeaderCapsuleChip(
          key: const ValueKey('top_pinned_work_lens'),
          icon: LucideIcons.radar,
          label: _isAnalyzingWorkInsight ? '感知中' : '课题透镜',
          active:
              _workInsight != null && _workInsight!.relevanceScore >= 20,
          palette: palette,
          pillFill: pillFill,
          onTap: () => _loadOrAnalyzeWorkInsight(doc, force: true),
        );

      case ReaderTopBarActionIds.visualStudio:
        return _QuickHeaderCapsuleChip(
          key: const ValueKey('top_pinned_visual_studio'),
          icon: LucideIcons.imagePlus,
          label: useCompactLabels ? '图解' : '视觉图解',
          active: false,
          palette: palette,
          pillFill: pillFill,
          onTap: () => showVisualStudioDialog(
            context,
            documentId: doc.meta.id,
            documentTitle: doc.meta.title,
          ),
        );

      case ReaderTopBarActionIds.articleQuest:
        return _QuickHeaderCapsuleChip(
          key: const ValueKey('top_pinned_article_quest'),
          icon: LucideIcons.swords,
          label: useCompactLabels ? '闯关' : '文章闯关',
          active: false,
          palette: palette,
          pillFill: pillFill,
          onTap: () => showArticleQuestDialog(
            context,
            documentId: doc.meta.id,
            documentTitle: doc.meta.title,
            onJumpToSourceBlock: (bi) => _jumpToReaderBlockIndex(doc, bi),
          ),
        );

      case ReaderTopBarActionIds.inbox:
        if (useCompactLabels) return null;
        return _LocationToolbarButton(
          key: const ValueKey('top_pinned_inbox'),
          icon: LucideIcons.inbox,
          tooltip: '移至收件箱',
          isActive: doc.meta.location == 'new',
          palette: palette,
          onTap: () => _moveCurrentDocument(doc, 'new'),
        );

      case ReaderTopBarActionIds.later:
        if (!useCompactLabels && !isDuoBar) {
          return _LocationToolbarButton(
            key: const ValueKey('top_pinned_later'),
            icon: LucideIcons.clock,
            tooltip: '移至稍后读',
            isActive: doc.meta.location == 'later',
            palette: palette,
            onTap: () => _moveCurrentDocument(
              doc,
              doc.meta.location == 'later' ? 'new' : 'later',
            ),
          );
        }
        return _QuickHeaderCapsuleChip(
          key: const ValueKey('top_pinned_later'),
          icon: LucideIcons.clock,
          label: '稍后读',
          active: doc.meta.location == 'later',
          palette: palette,
          pillFill: pillFill,
          onTap: () => _moveCurrentDocument(
            doc,
            doc.meta.location == 'later' ? 'new' : 'later',
          ),
        );

      case ReaderTopBarActionIds.archive:
        return _QuickHeaderCapsuleChip(
          key: const ValueKey('top_pinned_archive'),
          icon: LucideIcons.archive,
          label: useCompactLabels ? '归档' : null,
          active: doc.meta.location == 'archive',
          palette: palette,
          pillFill: pillFill,
          onTap: () => _moveCurrentDocument(
            doc,
            doc.meta.location == 'archive' ? 'new' : 'archive',
          ),
        );

      case ReaderTopBarActionIds.tags:
        return _QuickHeaderCapsuleChip(
          key: const ValueKey('top_pinned_tags'),
          icon: LucideIcons.tags,
          label: doc.meta.tags.isNotEmpty
              ? '标签·${doc.meta.tags.length}'
              : '标签',
          active: doc.meta.tags.isNotEmpty,
          palette: palette,
          pillFill: pillFill,
          onTap: () {
            unawaited(
              showDocumentMetadataEditorDialog(
                context: context,
                ref: ref,
                meta: doc.meta,
                palette: palette,
                focusTagsInitially: true,
              ),
            );
          },
        );

      case ReaderTopBarActionIds.openExternal:
        if (useCompactLabels ||
            sourceUrl == null ||
            sourceUrl.trim().isEmpty) {
          return null;
        }
        return Tooltip(
          key: const ValueKey('top_pinned_open_external'),
          message: '在系统浏览器中打开',
          child: ShadButton.ghost(
            width: 32,
            height: 32,
            padding: EdgeInsets.zero,
            onPressed: () async {
              final uri = Uri.tryParse(sourceUrl);
              if (uri != null) {
                await launchUrl(
                  uri,
                  mode: LaunchMode.externalApplication,
                );
              }
            },
            child: Icon(
              LucideIcons.externalLink,
              size: 15,
              color: palette.textSecondary,
            ),
          ),
        );

      case ReaderTopBarActionIds.notebook:
        return _QuickHeaderCapsuleChip(
          key: const ValueKey('top_pinned_notebook'),
          icon: (useCompactLabels || isDuoBar)
              ? LucideIcons.sparkles
              : LucideIcons.panelRight,
          label: doc.highlights.isNotEmpty
              ? ((useCompactLabels || isDuoBar)
                  ? 'AI·${doc.highlights.length}'
                  : '${doc.highlights.length}')
              : (isDuoBar
                  ? 'AI·笔记'
                  : (useCompactLabels ? 'AI' : null)),
          active: rightTab != null,
          palette: palette,
          pillFill: pillFill,
          onTap: () => _openOrToggleInspector(context),
        );

      case ReaderTopBarActionIds.sync:
        final syncState = ref.watch(syncControllerProvider);
        return _QuickHeaderCapsuleChip(
          key: const ValueKey('top_pinned_sync'),
          icon: syncState.isSyncing
              ? LucideIcons.circleStop
              : LucideIcons.refreshCw,
          label: syncState.isSyncing ? '取消同步' : '同步',
          active: syncState.isSyncing,
          palette: palette,
          pillFill: pillFill,
          onTap: () {
            if (syncState.isSyncing) {
              ref.read(syncControllerProvider.notifier).cancelSync();
            } else {
              ref.read(syncControllerProvider.notifier).startSync();
            }
          },
        );

      default:
        return null;
    }
  }

  /// Builds an ordered list of top-bar widgets from `pinnedIds`, automatically grouping
  /// consecutive view-mode buttons (`view_reader` / `view_blog` / `view_web`) into a single
  /// segmented pill container for visual polish.
  List<Widget> _buildPinnedTopBarRowChildren({
    required List<String> pinnedIds,
    required BuildContext context,
    required DocumentFull doc,
    required ActiveDocumentState activeState,
    required ReaderPalette palette,
    required AppSettings settings,
    required TtsAudiobookController ttsCtrl,
    required String? rightTab,
    required Color pillFill,
    required bool useCompactLabels,
    required bool isDuoBar,
  }) {
    final widgets = <Widget>[];
    var i = 0;
    while (i < pinnedIds.length) {
      final id = pinnedIds[i];
      if (_isViewModeActionId(id)) {
        final modeGroup = <String>[];
        while (i < pinnedIds.length && _isViewModeActionId(pinnedIds[i])) {
          modeGroup.add(pinnedIds[i]);
          i++;
        }
        if (widgets.isNotEmpty) {
          widgets.add(const SizedBox(width: 6));
        }
        widgets.add(
          Container(
            height: isDuoBar ? 31 : 34,
            padding: EdgeInsets.all(isDuoBar ? 2.5 : 3),
            decoration: BoxDecoration(
              color: pillFill,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: palette.border),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final modeId in modeGroup)
                  _buildViewModeSegmentChip(
                    actionId: modeId,
                    doc: doc,
                    palette: palette,
                    useCompactLabels: useCompactLabels || isDuoBar,
                  ),
              ],
            ),
          ),
        );
        continue;
      }

      final w = _buildPinnedActionWidget(
        actionId: id,
        context: context,
        doc: doc,
        activeState: activeState,
        palette: palette,
        settings: settings,
        ttsCtrl: ttsCtrl,
        rightTab: rightTab,
        pillFill: pillFill,
        useCompactLabels: useCompactLabels,
        isDuoBar: isDuoBar,
      );
      if (w != null) {
        if (widgets.isNotEmpty) {
          widgets.add(const SizedBox(width: 6));
        }
        widgets.add(w);
      }
      i++;
    }
    return widgets;
  }

  Widget _buildDuoPinnedQuickCapsuleBar({
    required BuildContext context,
    required DocumentFull doc,
    required ActiveDocumentState activeState,
    required ReaderPalette palette,
    required AppSettings settings,
    required TtsAudiobookController ttsCtrl,
    required String? rightTab,
  }) {
    final glassActive = MasterpieceGlassScope.isActive(context);
    final duoState = ref.watch(duoShellStateProvider);
    final pillFill = glassActive
        ? palette.surfaceElevated.withValues(alpha: palette.isDark ? 0.62 : 0.78)
        : palette.surfaceElevated;
    final pinnedIds = settings.resolvePinnedReaderActions(isCompact: true);
    final pinnedRowChildren = _buildPinnedTopBarRowChildren(
      pinnedIds: pinnedIds,
      context: context,
      doc: doc,
      activeState: activeState,
      palette: palette,
      settings: settings,
      ttsCtrl: ttsCtrl,
      rightTab: rightTab,
      pillFill: pillFill,
      useCompactLabels: true,
      isDuoBar: true,
    );

    if (pinnedRowChildren.isEmpty && widget.onExpandSecondaryList == null) {
      return const SizedBox.shrink();
    }

    return Container(
      key: const ValueKey('duo_pinned_quick_capsule_bar'),
      padding: duoState.outerTopBarClearancePadding(
        baseLeft: 12,
        baseRight: 12,
        top: 8,
        bottom: 7,
        barClearance: 78,
      ),
      color: glassActive
          ? palette.surface.withValues(alpha: palette.isDark ? 0.24 : 0.34)
          : palette.surface,
      child: Row(
        children: [
          if (widget.onExpandSecondaryList != null) ...[
            GestureDetector(
              key: const ValueKey('expand_duo_companion_btn'),
              behavior: HitTestBehavior.opaque,
              onTap: () {
                ReaderHaptics.lightTap();
                widget.onExpandSecondaryList!();
              },
              child: Container(
                height: 31,
                padding: const EdgeInsets.symmetric(horizontal: 9),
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
                    Icon(
                      LucideIcons.panelLeftOpen,
                      size: 13.5,
                      color: palette.accent,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '伴读',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: palette.accent,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (pinnedRowChildren.isNotEmpty) const SizedBox(width: 7),
          ],
          if (pinnedRowChildren.isNotEmpty)
            Expanded(
              child: HorizontalEdgeFadeMask(
                leftFadeWidth: 8,
                rightFadeWidth: 16,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: pinnedRowChildren,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildStickyToolbar({
    required BuildContext context,
    required DocumentFull doc,
    required ActiveDocumentState activeState,
    required ReaderPalette palette,
    required AppSettings settings,
    required TtsAudiobookController ttsCtrl,
    required String? rightTab,
  }) {
    final glassActive = MasterpieceGlassScope.isActive(context);
    final mq = MediaQuery.of(context);
    final screenW = mq.size.width;
    final duoState = ref.watch(duoShellStateProvider);

    // TickTick-style top header alignment:
    // On iOS Portrait Unfolded (`669x951`) / iPad where the sheet docks at `y = 0`,
    // place quick capsules right in the top status band while reserving `138pt` on the right
    // for iOS 27's top-right clock & battery capsule (`21:20 94%`)!
    final isDesktopWindow = !kIsWeb &&
        (Platform.isMacOS || Platform.isWindows || Platform.isLinux) &&
        mq.padding.top == 0.0;
    final hasTopRightClock = !isDesktopWindow &&
        mq.padding.top >= 34.0 &&
        !duoState.isVerticalBarActive &&
        screenW >= 580.0;
    final topPad = hasTopRightClock
        ? (mq.padding.top - 36.0).clamp(10.0, 22.0)
        : (!isDesktopWindow && mq.padding.top > 0 && screenW >= 580.0
            ? mq.padding.top + 6.0
            : 8.0);
    final rightPad = hasTopRightClock ? 138.0 : 10.0;
    final isCompactDefault = duoState.isVerticalBarActive || screenW < 860.0;
    final useCompactLabels = screenW < 860.0 || hasTopRightClock;
    final pillFill = glassActive
        ? palette.surfaceElevated.withValues(alpha: palette.isDark ? 0.62 : 0.80)
        : palette.surfaceElevated;

    final pinnedIds =
        settings.resolvePinnedReaderActions(isCompact: isCompactDefault);
    final pinnedViewIds = pinnedIds.where(_isViewModeActionId).toList();
    final pinnedActionIds =
        pinnedIds.where((id) => !_isViewModeActionId(id)).toList();
    final rightActionChildren = _buildPinnedTopBarRowChildren(
      pinnedIds: pinnedActionIds,
      context: context,
      doc: doc,
      activeState: activeState,
      palette: palette,
      settings: settings,
      ttsCtrl: ttsCtrl,
      rightTab: rightTab,
      pillFill: pillFill,
      useCompactLabels: useCompactLabels,
      isDuoBar: false,
    );

    return Container(
      key: const ValueKey('reader_sticky_toolbar'),
      padding: EdgeInsets.fromLTRB(12, topPad, rightPad, 8),
      color: glassActive
          ? palette.surface.withValues(alpha: palette.isDark ? 0.34 : 0.44)
          : palette.surface,
      child: SizedBox(
        height: 34,
        child: Row(
          children: [
            if (widget.onBack != null) ...[
              Tooltip(
                message: '返回上一步',
                child: GestureDetector(
                  key: const ValueKey('reader_top_back_btn'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    ReaderHaptics.lightTap();
                    widget.onBack?.call();
                  },
                  child: Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: pillFill,
                      shape: BoxShape.circle,
                      border: Border.all(color: palette.border),
                    ),
                    child: Icon(
                      LucideIcons.arrowLeft,
                      size: 16,
                      color: palette.textPrimary,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 7),
            ],
            if (widget.onExpandSecondaryList != null) ...[
              Tooltip(
                message: '展开文章列表 / 目录',
                child: GestureDetector(
                  key: const ValueKey('expand_secondary_list_btn'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    ReaderHaptics.lightTap();
                    widget.onExpandSecondaryList!();
                  },
                  child: Container(
                    height: 34,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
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
                        Icon(
                          LucideIcons.panelLeftOpen,
                          size: 14,
                          color: palette.accent,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '目录',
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
              ),
              const SizedBox(width: 7),
            ],

            // Left: Pinned View Modes Segmented Capsule (only pinned view modes appear!)
            if (pinnedViewIds.isNotEmpty)
              Flexible(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      Container(
                        height: 34,
                        padding: const EdgeInsets.all(3),
                        decoration: BoxDecoration(
                          color: pillFill,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: palette.border),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (final modeId in pinnedViewIds)
                              _buildViewModeSegmentChip(
                                actionId: modeId,
                                doc: doc,
                                palette: palette,
                                useCompactLabels: useCompactLabels,
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              )
            else
              const Spacer(),

            if (rightActionChildren.isNotEmpty) ...[
              const SizedBox(width: 6),
              // Right Quick-Action Capsule Cluster (ordered strictly by local client pins!)
              Flexible(
                flex: 0,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: hasTopRightClock ? screenW * 0.44 : screenW * 0.56,
                  ),
                  child: HorizontalEdgeFadeMask(
                    leftFadeWidth: 10,
                    rightFadeWidth: 18,
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: rightActionChildren,
                      ),
                    ),
                  ),
                ),
              ),
            ],

            const SizedBox(width: 6),
            Tooltip(
              message: '更多阅读菜单与置顶设置',
              child: GestureDetector(
                key: const ValueKey('mobile_reader_more_btn'),
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  ReaderHaptics.lightTap();
                  unawaited(
                    toggleReadingMoreGridSheet(
                      context: context,
                      ref: ref,
                    ),
                  );
                },
                child: Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: pillFill,
                    shape: BoxShape.circle,
                    border: Border.all(color: palette.border),
                  ),
                  child: Icon(
                    LucideIcons.ellipsis,
                    size: 16,
                    color: palette.textPrimary,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _moveCurrentDocument(
    DocumentFull doc,
    String targetLocation,
  ) async {
    final duoState = ref.read(duoShellStateProvider);
    final isSplit = duoState.isUnfolded || MediaQuery.sizeOf(context).width >= 620;
    await triageOpenDocument(
      ref,
      doc: doc.meta,
      targetLocation: targetLocation,
      isSplitTwoPaneStage: isSplit,
    );
    if (!mounted) return;
    if (targetLocation != 'archive' && targetLocation != 'trash') {
      final label = switch (targetLocation) {
        'new' => '收件箱',
        'later' => '稍后读',
        _ => targetLocation,
      };
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已切换至「$label」并实时同步'),
          duration: const Duration(milliseconds: 1100),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  void _seekVideoForDoc(String docId, double seconds) {
    ref.read(videoSeekRequestProvider.notifier).state = (
      docId: docId,
      seconds: seconds,
      tick: DateTime.now().microsecondsSinceEpoch,
    );
  }

  Widget _buildMainContentArea({
    required DocumentFull doc,
    required ActiveDocumentState activeState,
    required ReaderPalette palette,
    required AppSettings settings,
    required TtsAudiobookController ttsCtrl,
  }) {
    // WebView tab is isolated and mounted ONLY when `_viewMode == 'web'`!
    if (_viewMode == 'web') {
      final rawUrl = (doc.meta.sourceUrl?.trim().isNotEmpty == true)
          ? doc.meta.sourceUrl!.trim()
          : (doc.meta.url?.trim() ?? '');
      return _IsolatedOriginalWebView(
        key: ValueKey('webview_${doc.meta.id}'),
        url: rawUrl,
        palette: palette,
      );
    }

    // Video Articles: Crisp 16:9 Ad-Free Cinema Stage + Real Highlightable Article/Transcript Body!
    if (doc.meta.isVideo) {
      final isVideoFullscreen = ref.watch(duoVideoFullscreenProvider);
      final showBilingualSubs =
          ref.watch(videoShowBilingualSubtitlesProvider(doc.meta.id));

      if (isVideoFullscreen && !widget.externalVideoStageHosted) {
        return VideoCinemaPlayerCard(
          key: ValueKey('video_fullscreen_${doc.meta.id}'),
          doc: doc,
          isFullScreenMode: true,
        );
      }

      final Widget readingOrBlogBody = _viewMode == 'blog'
          ? _buildAiBlogMode(
              doc: doc,
              activeState: activeState,
              palette: palette,
              settings: settings,
              ttsCtrl: ttsCtrl,
            )
          : (showBilingualSubs
              ? VideoSubtitleCompanionDrawer(doc: doc)
              : _buildNativeReaderMode(
                  doc: doc,
                  activeState: activeState,
                  palette: palette,
                  settings: settings,
                  ttsCtrl: ttsCtrl,
                ));

      // On unfolded `iPhone duo` / Foldable inner screen, Left Companion Page hosts the live 16:9 Cinema Stage,
      // so the Right Page dedicates 100% of its height to pure reading & highlighting!
      if (widget.externalVideoStageHosted) {
        return readingOrBlogBody;
      }

      return LayoutBuilder(
        builder: (context, constraints) {
          // Desktop / iPad Landscape (>= 820dp): Left 16:9 Cinema + Summary, Right Full Reading Body
          if (!widget.isFoldableTabletop && constraints.maxWidth >= 820) {
            final leftW =
                (constraints.maxWidth * 0.45).clamp(340.0, 560.0);
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  width: leftW,
                  decoration: BoxDecoration(
                    color: palette.surface,
                    border: Border(
                      right: BorderSide(color: palette.border),
                    ),
                  ),
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        VideoCinemaPlayerCard(doc: doc),
                        Padding(
                          padding: const EdgeInsets.all(18),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                doc.meta.title,
                                style: TextStyle(
                                  fontSize: 17.5,
                                  height: 1.35,
                                  fontWeight: FontWeight.w800,
                                  color: palette.textPrimary,
                                ),
                              ),
                              if (doc.meta.summary?.trim().isNotEmpty ==
                                  true) ...[
                                const SizedBox(height: 10),
                                Text(
                                  doc.meta.summary!.trim(),
                                  style: TextStyle(
                                    fontSize: 13,
                                    height: 1.55,
                                    color: palette.textSecondary,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                Expanded(child: readingOrBlogBody),
              ],
            );
          }

          // Folded `iPhone duo` outer screen / Compact phone: Top 16:9 Cinema + Bottom Full Reading Body
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              VideoCinemaPlayerCard(doc: doc),
              Expanded(child: readingOrBlogBody),
            ],
          );
        },
      );
    }

    // AI Deep Blog tab (regular articles)
    if (_viewMode == 'blog') {
      return _buildAiBlogMode(
        doc: doc,
        activeState: activeState,
        palette: palette,
        settings: settings,
        ttsCtrl: ttsCtrl,
      );
    }

    // Default: 100% Native 120Hz `原文精读` SuperSliverList AST Renderer!
    return _buildNativeReaderMode(
      doc: doc,
      activeState: activeState,
      palette: palette,
      settings: settings,
      ttsCtrl: ttsCtrl,
    );
  }

  /// Safely resolves selection context-menu anchors without triggering Flutter 3.27.4's
  /// `SelectableRegionState.startGlyphHeight` / `endGlyphHeight` null-assertion crash
  /// (`startSelectionPoint!.lineHeight`) when a 5+ paragraph selection scrolls its start or
  /// end sliver out of viewport cache.
  TextSelectionToolbarAnchors _resolveSafeContextMenuAnchors(
    BuildContext menuCtx,
    SelectableRegionState selectableRegionState,
  ) {
    bool isValidOffset(Offset? o) =>
        o != null && o.dx.isFinite && o.dy.isFinite;

    try {
      final anchors = selectableRegionState.contextMenuAnchors;
      if (isValidOffset(anchors.primaryAnchor)) {
        final sec = isValidOffset(anchors.secondaryAnchor)
            ? anchors.secondaryAnchor!
            : anchors.primaryAnchor;
        return TextSelectionToolbarAnchors(
          primaryAnchor: anchors.primaryAnchor,
          secondaryAnchor: sec,
        );
      }
    } catch (_) {
      // Expected on Flutter 3.27.4 when either selection handle scrolled off-screen!
    }

    // Fallback 1: `selectionEndpoints` gracefully handles `start == null` or `end == null`
    // and returns the still-visible endpoint near where the user lifted their finger.
    try {
      final renderBox =
          selectableRegionState.context.findRenderObject() as RenderBox?;
      final endpoints = selectableRegionState.selectionEndpoints;
      if (renderBox != null && renderBox.hasSize && endpoints.isNotEmpty) {
        final anchors = TextSelectionToolbarAnchors.fromSelection(
          renderBox: renderBox,
          startGlyphHeight: 24.0,
          endGlyphHeight: 24.0,
          selectionEndpoints: endpoints,
        );
        if (isValidOffset(anchors.primaryAnchor)) {
          final sec = isValidOffset(anchors.secondaryAnchor)
              ? anchors.secondaryAnchor!
              : anchors.primaryAnchor;
          return TextSelectionToolbarAnchors(
            primaryAnchor: anchors.primaryAnchor,
            secondaryAnchor: sec,
          );
        }
      }
    } catch (_) {}

    // Fallback 2: Use last finger/pointer release position or reading viewport safe bottom-center.
    final lastPt = _lastSelectionReleaseGlobalPos;
    if (isValidOffset(lastPt)) {
      return TextSelectionToolbarAnchors(
        primaryAnchor: lastPt!,
        secondaryAnchor: lastPt,
      );
    }
    final sz = MediaQuery.sizeOf(menuCtx);
    final safeBottomCenter = Offset(
      sz.width * 0.44,
      (sz.height - 110.0).clamp(120.0, math.max(120.0, sz.height - 60.0)),
    );
    return TextSelectionToolbarAnchors(
      primaryAnchor: safeBottomCenter,
      secondaryAnchor: safeBottomCenter,
    );
  }

  Rect _resolveSelectionToolbarSafeBounds(BuildContext menuCtx) {
    final mq = MediaQuery.of(menuCtx);
    final duoState = ref.read(duoShellStateProvider);
    final leftInset = math.max(
      mq.padding.left,
      (duoState.isVerticalBarActive && duoState.isLeading) ? 76.0 : 0.0,
    );
    final rightInset = math.max(
      mq.padding.right,
      (duoState.isVerticalBarActive && !duoState.isLeading) ? 76.0 : 0.0,
    );
    final topInset = math.max(mq.padding.top, 8.0) + 48.0;
    final bottomInset = math.max(mq.padding.bottom, 12.0) + 12.0;

    final left = leftInset + 10.0;
    final right = math.max(left + 220.0, mq.size.width - rightInset - 10.0);
    final top = topInset;
    final bottom = math.max(top + 80.0, mq.size.height - bottomInset);
    return Rect.fromLTRB(left, top, right, bottom);
  }

  Widget _wrapSelectionAreaWithMouseAutoToolbar({
    required GlobalKey<SelectionAreaState> selectionKey,
    required OverlayPortalController portalCtrl,
    required DocumentFull doc,
    required ReaderPalette palette,
    required bool isAiBlog,
    required Widget selectionArea,
  }) {
    void dismissAllSelectionMenus() {
      if (portalCtrl.isShowing) {
        portalCtrl.hide();
      }
      final reg = selectionKey.currentState?.selectableRegion;
      reg?.hideToolbar();
      reg?.clearSelection();
    }

    return OverlayPortal(
      controller: portalCtrl,
      overlayChildBuilder: (overlayCtx) {
        final reg = selectionKey.currentState?.selectableRegion;
        if (reg == null || _activeSelectionText.trim().isEmpty) {
          return const SizedBox.shrink();
        }
        final anchors = _resolveSafeContextMenuAnchors(overlayCtx, reg);
        return _ReaderSelectionToolbar(
          anchorAbove: anchors.primaryAnchor,
          anchorBelow: anchors.secondaryAnchor ?? anchors.primaryAnchor,
          safeBounds: _resolveSelectionToolbarSafeBounds(overlayCtx),
          palette: palette,
          colorDots: _highlightColors,
          onQuickColor: (colorId) {
            final text = _activeSelectionText;
            dismissAllSelectionMenus();
            _handleSelectionHighlight(
              doc: doc,
              rawSelectedText: text,
              openAnnotationDialog: false,
              color: colorId,
              forceAiBlog: isAiBlog ? true : null,
            );
          },
          onAnnotateHighlight: () {
            final text = _activeSelectionText;
            dismissAllSelectionMenus();
            _handleSelectionHighlight(
              doc: doc,
              rawSelectedText: text,
              openAnnotationDialog: true,
              forceAiBlog: isAiBlog ? true : null,
            );
          },
          onAskAi: () {
            final formatted = _formatSelectionForClipboardOrAi(
              doc,
              _activeSelectionText,
              isAiBlog: isAiBlog,
            );
            dismissAllSelectionMenus();
            _askGhostReaderAboutSelection(context, formatted);
          },
          onGenerateVisual: () {
            final formatted = _formatSelectionForClipboardOrAi(
              doc,
              _activeSelectionText,
              isAiBlog: isAiBlog,
            );
            dismissAllSelectionMenus();
            showVisualStudioDialog(
              context,
              documentId: doc.meta.id,
              documentTitle: doc.meta.title,
              selectedQuote: formatted,
            );
          },
          onCopy: () {
            final formatted = _formatSelectionForClipboardOrAi(
              doc,
              _activeSelectionText,
              isAiBlog: isAiBlog,
            );
            Clipboard.setData(ClipboardData(text: formatted));
            dismissAllSelectionMenus();
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  containsMarkdownTable(formatted)
                      ? '已复制表格 Markdown 内容'
                      : (formatted.contains('![')
                          ? '已复制图文 Markdown 内容'
                          : '已复制选中文本'),
                ),
                duration: const Duration(milliseconds: 1000),
                behavior: SnackBarBehavior.floating,
              ),
            );
          },
        );
      },
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (evt) {
          if (evt.kind == PointerDeviceKind.mouse ||
              evt.kind == PointerDeviceKind.trackpad ||
              evt.kind == PointerDeviceKind.stylus) {
            _selectionPointerDownPos = evt.position;
            _selectionPointerDownButtons = evt.buttons;
            _selectionTextAtPointerDown = _activeSelectionText;
            if ((evt.buttons & kSecondaryMouseButton) != 0 &&
                portalCtrl.isShowing) {
              portalCtrl.hide();
            }
          }
        },
        onPointerMove: (evt) {
          _lastSelectionReleaseGlobalPos = evt.position;
        },
        onPointerUp: (evt) {
          _lastSelectionReleaseGlobalPos = evt.position;
          if (evt.kind != PointerDeviceKind.mouse &&
              evt.kind != PointerDeviceKind.trackpad &&
              evt.kind != PointerDeviceKind.stylus) {
            return;
          }
          if ((_selectionPointerDownButtons & kSecondaryMouseButton) != 0) {
            return;
          }
          final downPos = _selectionPointerDownPos;
          final prevTxt = _selectionTextAtPointerDown;
          _selectionPointerDownPos = null;
          final dragged =
              downPos != null && (evt.position - downPos).distance > 4.0;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            final cur = _activeSelectionText.trim();
            if (cur.isEmpty) {
              if (portalCtrl.isShowing) portalCtrl.hide();
              return;
            }
            if (dragged || cur != prevTxt.trim()) {
              if (!portalCtrl.isShowing) {
                portalCtrl.show();
              } else {
                setState(() {});
              }
            }
          });
        },
        child: selectionArea,
      ),
    );
  }

  /// Wraps a paragraph AST block with its active state decoration:
  /// - Point-to-point highlight picker anchor (`isPickerAnchor`)
  /// - Citation/search jump flash (`isFlashing`)
  /// - Distinct cool cyan-teal Acoustic Spotlight Card (`isTtsSpeakingBlock`) with left
  ///   cyan→indigo gradient wave bar and `SelectionContainer.disabled` status pill so it is
  ///   unmistakably separate from yellow/green/blue/purple/red text highlights!
  Widget _wrapBlockWithStateDecoration({
    required bool isPickerAnchor,
    required bool isFlashing,
    required bool isTtsSpeakingBlock,
    required bool ttsIsPlaying,
    required bool ttsIsBuffering,
    required int blockIndex,
    required ReaderPalette palette,
    required Widget child,
  }) {
    if (isTtsSpeakingBlock && !isPickerAnchor && !isFlashing) {
      const cyanBase = Color(0xFF06B6D4);
      final acousticFg =
          palette.isDark ? const Color(0xFF22D3EE) : const Color(0xFF0891B2);
      final statusLabel = ttsIsBuffering
          ? '合成中…'
          : (ttsIsPlaying ? '正在朗读' : '已暂停朗读');

      return Container(
        key: ValueKey('tts_speaking_spotlight_block_$blockIndex'),
        margin: const EdgeInsets.only(bottom: 14),
        decoration: BoxDecoration(
          color: cyanBase.withValues(alpha: palette.isDark ? 0.14 : 0.085),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: cyanBase.withValues(alpha: palette.isDark ? 0.36 : 0.30),
            width: 1.0,
          ),
          boxShadow: [
            BoxShadow(
              color: cyanBase.withValues(alpha: palette.isDark ? 0.10 : 0.08),
              blurRadius: 12,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(11),
          child: Stack(
            children: [
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: 3.5,
                child: DecoratedBox(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Color(0xFF06B6D4),
                        Color(0xFF3B82F6),
                        Color(0xFF6366F1),
                      ],
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(13, 8, 12, 9),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SelectionContainer.disabled(
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 5),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: acousticFg.withValues(
                                  alpha: palette.isDark ? 0.22 : 0.13,
                                ),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    ttsIsPlaying || ttsIsBuffering
                                        ? LucideIcons.audioLines
                                        : LucideIcons.pause,
                                    size: 11,
                                    color: acousticFg,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    '$statusLabel · 第 ${blockIndex + 1} 段',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w800,
                                      color: acousticFg,
                                      height: 1.2,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    child,
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      margin: const EdgeInsets.only(bottom: 14),
      padding: (isPickerAnchor || isFlashing)
          ? const EdgeInsets.symmetric(horizontal: 10, vertical: 6)
          : EdgeInsets.zero,
      decoration: BoxDecoration(
        color: isPickerAnchor
            ? palette.accentSoft
            : (isFlashing
                ? palette.highlightBg('yellow')
                : Colors.transparent),
        borderRadius: BorderRadius.circular(8),
        border: isPickerAnchor
            ? Border.all(color: palette.accent, width: 1.5)
            : null,
      ),
      child: child,
    );
  }

  Widget _buildInlineCleanNoiseBanner({
    required DocumentFull doc,
    required ActiveDocumentState activeState,
    required ReaderPalette palette,
  }) {
    final isCleaning = activeState.isCleaningNoise;
    final reasonSuffix = doc.cleanSummaryReason != null &&
            doc.cleanSummaryReason!.trim().isNotEmpty
        ? ' · ${doc.cleanSummaryReason!.trim()}'
        : '';
    final isCodexEngine =
        (doc.cleanEngineUsed ?? '').toLowerCase().contains('codex');
    final label = isCleaning
        ? (activeState.cleaningStatusLabel ??
            '✨ Codex 智能体正在定位正文起止边界并清理噪音…')
        : (doc.isCleanHeuristicFallback
            ? '⚡ 规则临时净化 ${doc.cleanedRemovedCount} 处（点击右侧「重净」升级为 Codex 智能体）'
            : (isCodexEngine
                ? '✨ Codex 智能体已净化 ${doc.cleanedRemovedCount} 处（已跨端同步）$reasonSuffix'
                : '✨ 已自动净化 ${doc.cleanedRemovedCount} 处无关栏目与噪音$reasonSuffix'));

    return SelectionContainer.disabled(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Container(
          key: const ValueKey('reader_inline_clean_banner'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7.5),
        decoration: BoxDecoration(
          color: palette.accentSoft.withValues(
            alpha: palette.isDark ? 0.42 : 0.65,
          ),
          borderRadius: BorderRadius.circular(11),
          border: Border.all(
            color: palette.accent.withValues(alpha: 0.28),
          ),
        ),
        child: Row(
          children: [
            if (isCleaning)
              SizedBox(
                width: 13,
                height: 13,
                child: CircularProgressIndicator(
                  strokeWidth: 1.9,
                  color: palette.accent,
                ),
              )
            else
              Icon(LucideIcons.sparkles, size: 13.5, color: palette.accent),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: palette.textSecondary,
                ),
              ),
            ),
            if (!isCleaning) ...[
              const SizedBox(width: 8),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _handleSmartCleanAction(doc),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                  child: Text(
                    '查看原版',
                    style: TextStyle(
                      fontSize: 11.8,
                      fontWeight: FontWeight.w700,
                      color: palette.accent,
                    ),
                  ),
                ),
              ),
              Text(
                '·',
                style: TextStyle(fontSize: 12, color: palette.textMuted),
              ),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _handleSmartCleanAction(doc, forceReClean: true),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                  child: Text(
                    '重净',
                    style: TextStyle(
                      fontSize: 11.8,
                      fontWeight: FontWeight.w600,
                      color: palette.textMuted,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
        ),
      ),
    );
  }

  // ===========================================================================
  void _onOuterImmersivePointerDown(PointerDownEvent event) {
    if (!ref.read(duoShellStateProvider).isOuterFoldedVerticalBar) return;
    if (_isPickerMode) {
      _outerTapDownPos = null;
      _outerTapDownAt = null;
      return;
    }
    _outerTapDownPos = event.position;
    _outerTapDownAt = DateTime.now();
  }

  void _onOuterImmersivePointerUp(PointerUpEvent event) {
    final downPos = _outerTapDownPos;
    final downAt = _outerTapDownAt;
    _outerTapDownPos = null;
    _outerTapDownAt = null;
    if (downPos == null || downAt == null) return;
    if (!ref.read(duoShellStateProvider).isOuterFoldedVerticalBar) return;
    if (_isPickerMode || _activeSelectionText.trim().isNotEmpty) return;
    if ((event.position - downPos).distance >= 8.0) return;
    if (DateTime.now().difference(downAt).inMilliseconds >= 280) return;
    final notifier = ref.read(duoOuterImmersiveChromeHiddenProvider.notifier);
    notifier.state = !notifier.state;
  }

  Widget _wrapMarginAlignedColumn({
    required DesktopMarginNoteLayout layout,
    required Widget child,
  }) {
    return Padding(
      padding: EdgeInsets.only(
        left: layout.leftGutter,
        right: layout.rightGutter,
      ),
      child: SizedBox(
        width: layout.contentWidth,
        child: child,
      ),
    );
  }

  // MODE 1: 100% NATIVE 120Hz `原文精读` (`SuperSliverList` + `SelectionArea`)
  // ===========================================================================
  Widget _buildNativeReaderMode({
    required DocumentFull doc,
    required ActiveDocumentState activeState,
    required ReaderPalette palette,
    required AppSettings settings,
    required TtsAudiobookController ttsCtrl,
  }) {
    final anchorMap = _resolveHighlightAnchors(doc);
    final noteHighlightsByBlock =
        anchorMap.noteHighlightsByFirstBlock(doc.blocks);
    final rightTab = ref.watch(rightInspectorTabProvider);
    final isRightNotebookOpen =
        MediaQuery.sizeOf(context).width >= 980 && rightTab == 'notebook';
    final showFloatingResonanceNav = _showResonanceNav &&
        _workInsight != null &&
        _workInsight!.blockAnnotations.isNotEmpty;
    final pendingReadyInsight = _pendingReadyWorkInsight;

    return LayoutBuilder(
      builder: (ctx, box) {
        final isCompact = box.maxWidth < 480;
        final marginLayout = DesktopMarginNoteLayout.compute(
          paneWidth: box.maxWidth,
          targetContentWidth: settings.contentWidth,
          hasAnyNotes: noteHighlightsByBlock.isNotEmpty,
          isRightNotebookOpen: isRightNotebookOpen,
        );

        final scrollView = NotificationListener<UserScrollNotification>(
      onNotification: (notif) {
        if (notif.direction != ScrollDirection.idle) {
          _detachTtsAutoFollowOnManualScroll(doc, 'reader');
        }
        return false;
      },
      child: CustomScrollView(
        controller: _readerScrollController,
        // Keep ~18–24 paragraphs alive above & below viewport so dragging a long
        // cross-paragraph highlight never unmounts the start sliver (preventing truncation & null handles).
        cacheExtent: 2400.0,
        slivers: [
        SuperSliverList.builder(
          listController: _readerListController,
          itemCount: 1 + doc.blocks.length + 1,
          itemBuilder: (context, sliverIdx) {
            // Item 0: Editorial Article Header (with natural scrolling view-mode pills on iPhone duo!)
            if (sliverIdx == 0) {
              return _wrapMarginAlignedColumn(
                layout: marginLayout,
                child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      widget.hideTopToolbar ? 18 : 24,
                      widget.hideTopToolbar ? 10 : 30,
                      widget.hideTopToolbar ? 18 : 24,
                      18,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _ArticleEditorialHeader(
                          doc: doc,
                          isLoadingNetworkBody: activeState.isLoadingBody,
                          palette: palette,
                          settings: settings,
                          inlineHeaderStrip: null,
                        ),
                        if (!doc.meta.isVideo &&
                            (activeState.isCleaningNoise ||
                                (doc.isCleaned && doc.cleanedRemovedCount > 0)))
                          _buildInlineCleanNoiseBanner(
                            doc: doc,
                            activeState: activeState,
                            palette: palette,
                          ),
                        if (_workInsight != null)
                          TopicResonanceHeaderCard(
                            insight: _workInsight!,
                            palette: palette,
                            onJumpToBlock: (bi) => _jumpToReaderBlockIndex(
                              doc,
                              bi,
                              openResonanceNav: true,
                            ),
                          )
                        else if (_isAnalyzingWorkInsight &&
                            _showWorkInsightProgressCard)
                          TopicResonanceProgressCard(
                            palette: palette,
                            stageText: _workInsightStageText,
                            elapsedSeconds: _workInsightElapsedSec,
                          ),
                    ],
                  ),
                ),
              );
            }

            // Last Item: Bottom Spacer & Book-Highlights Fallback if `blocks` is empty
            if (sliverIdx == doc.blocks.length + 1) {
              return _wrapMarginAlignedColumn(
                layout: marginLayout,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 12, 24, 96),
                  child: doc.blocks.isEmpty
                      ? _EmptyBlocksBookFallback(
                          doc: doc,
                          isLoading: activeState.isLoadingBody,
                          palette: palette,
                          settings: settings,
                        )
                      : Divider(color: palette.border, height: 32),
                ),
              );
            }

            final blockIdx = sliverIdx - 1;
            final block = doc.blocks[blockIdx];
            final isPickerAnchor =
                _isPickerMode && _pickerStartBlockIdx == blockIdx;
            final isFlashing = _flashingBlockIndex == blockIdx;
            final workAnn = _workInsight?.blockAnnotations
                .where((a) => a.blockIndex == blockIdx)
                .firstOrNull;
            final hasMarginNoteHere = marginLayout.isVisible &&
                noteHighlightsByBlock.containsKey(blockIdx);

            return ValueListenableBuilder<TtsPlaybackState>(
              valueListenable: ttsCtrl,
              builder: (context, ttsState, child) {
                final isTtsSpeakingBlock = ttsState.isActive &&
                    ttsState.documentId == doc.meta.id &&
                    ttsState.sourceMode == 'reader' &&
                    ttsState.currentBlockIndex == blockIdx;

                Widget blockBody = GestureDetector(
                  behavior: _isPickerMode
                      ? HitTestBehavior.opaque
                      : HitTestBehavior.deferToChild,
                  onTap: _isPickerMode
                      ? () => _handlePickerBlockTap(doc, blockIdx)
                      : null,
                  child: _wrapBlockWithStateDecoration(
                    isPickerAnchor: isPickerAnchor,
                    isFlashing: isFlashing,
                    isTtsSpeakingBlock: isTtsSpeakingBlock,
                    ttsIsPlaying: ttsState.isPlaying,
                    ttsIsBuffering: ttsState.isBuffering,
                    blockIndex: blockIdx,
                    palette: palette,
                    child: IgnorePointer(
                      ignoring: _isPickerMode,
                      child: _AstBlockRenderer(
                        key: ValueKey(
                          'ast_${doc.meta.id}_${blockIdx}_${anchorMap.signatureForBlock(blockIdx, block, doc.highlights.where((h) => !h.isAiBlogHighlight).toList(), _uploadingImageSrcs)}',
                        ),
                        block: block,
                        blockIndex: blockIdx,
                        anchorMap: anchorMap,
                        highlights: doc.highlights
                            .where((h) => !h.isAiBlogHighlight)
                            .toList(),
                        uploadingImageSrcs: _uploadingImageSrcs,
                        sourceUrl: doc.meta.sourceUrl ?? doc.meta.url,
                        palette: palette,
                        settings: settings,
                        onTapExistingHighlight: (hl) {
                          _handleTapExistingHighlight(
                            doc: doc,
                            highlight: hl,
                          );
                        },
                        onZoomImage: (imgBlock, headers) {
                          _showImageZoomDialog(
                            doc: doc,
                            imageBlock: imgBlock,
                            headers: headers,
                            palette: palette,
                          );
                        },
                        onUploadAndHighlightImage: (imgBlock) {
                          _uploadImageToOssAndHighlight(
                            doc: doc,
                            imageBlock: imgBlock,
                          );
                        },
                        onAnnotateTable: (tblBlock) {
                          final tableMd =
                              DocumentHighlightAnchorMap.tableMarkdown(
                            tblBlock,
                          );
                          if (tableMd.isEmpty) return;
                          _showCreateHighlightDialog(
                            doc: doc,
                            quoteText: tableMd,
                            startOffset: tblBlock.charStart,
                            endOffset: math.max(
                              tblBlock.charEnd,
                              tblBlock.charStart + 1,
                            ),
                            isAiBlog: false,
                          );
                        },
                        onSeekVideoTimestamp: doc.meta.isVideo
                            ? (secs) => _seekVideoForDoc(doc.meta.id, secs)
                            : null,
                      ),
                    ),
                  ),
                );

                if (hasMarginNoteHere) {
                  blockBody = DesktopMarginNoteAnchor(
                    blockIndex: blockIdx,
                    controller: _readerMarginNoteCtrl,
                    viewportKey: _readerViewportKey,
                    scrollController: _readerScrollController,
                    child: blockBody,
                  );
                }

                return _wrapMarginAlignedColumn(
                  layout: marginLayout,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (workAnn != null)
                          BlockMarginWorkCapsule(
                            annotation: workAnn,
                            block: block,
                            palette: palette,
                          ),
                        blockBody,
                      ],
                    ),
                  ),
                );
              },
            );
          },
        ),
        ],
      ),
    );

    // When Picker Mode is active, disable drag text selection so single taps are instant & unambiguous!
    final Widget readerSurface = _isPickerMode
        ? scrollView
        : _wrapSelectionAreaWithMouseAutoToolbar(
            selectionKey: _readerSelectionKey,
            portalCtrl: _desktopReaderMenuCtrl,
            doc: doc,
            palette: palette,
            isAiBlog: false,
            selectionArea: SelectionArea(
              key: _readerSelectionKey,
              onSelectionChanged: (selectedContent) {
                final next = selectedContent?.plainText ?? '';
                _activeSelectionText = next;
                final nextLen = next.trim().length;
                if (nextLen == 0) {
                  _lastSelectionHapticLen = 0;
                  if (_desktopReaderMenuCtrl.isShowing) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted && _desktopReaderMenuCtrl.isShowing) {
                        _desktopReaderMenuCtrl.hide();
                      }
                    });
                  }
                } else if ((nextLen - _lastSelectionHapticLen).abs() >= 2) {
                  _lastSelectionHapticLen = nextLen;
                  ReaderHaptics.selectionTick();
                }
              },
              contextMenuBuilder: (menuCtx, selectableRegionState) {
                final anchors = _resolveSafeContextMenuAnchors(
                  menuCtx,
                  selectableRegionState,
                );
                return _ReaderSelectionToolbar(
                  anchorAbove: anchors.primaryAnchor,
                  anchorBelow: anchors.secondaryAnchor ?? anchors.primaryAnchor,
                  safeBounds: _resolveSelectionToolbarSafeBounds(menuCtx),
                  palette: palette,
                  colorDots: _highlightColors,
                  onQuickColor: (colorId) {
                    final text = _activeSelectionText;
                    selectableRegionState.hideToolbar();
                    selectableRegionState.clearSelection();
                    _handleSelectionHighlight(
                      doc: doc,
                      rawSelectedText: text,
                      openAnnotationDialog: false,
                      color: colorId,
                    );
                  },
                  onAnnotateHighlight: () {
                    final text = _activeSelectionText;
                    selectableRegionState.hideToolbar();
                    selectableRegionState.clearSelection();
                    _handleSelectionHighlight(
                      doc: doc,
                      rawSelectedText: text,
                      openAnnotationDialog: true,
                    );
                  },
                  onAskAi: () {
                    final formatted = _formatSelectionForClipboardOrAi(
                      doc,
                      _activeSelectionText,
                    );
                    selectableRegionState.hideToolbar();
                    selectableRegionState.clearSelection();
                    _askGhostReaderAboutSelection(context, formatted);
                  },
                  onGenerateVisual: () {
                    final formatted = _formatSelectionForClipboardOrAi(
                      doc,
                      _activeSelectionText,
                    );
                    selectableRegionState.hideToolbar();
                    selectableRegionState.clearSelection();
                    showVisualStudioDialog(
                      context,
                      documentId: doc.meta.id,
                      documentTitle: doc.meta.title,
                      selectedQuote: formatted,
                    );
                  },
                  onCopy: () {
                    final formatted = _formatSelectionForClipboardOrAi(
                      doc,
                      _activeSelectionText,
                    );
                    Clipboard.setData(ClipboardData(text: formatted));
                    selectableRegionState.hideToolbar();
                    selectableRegionState.clearSelection();
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          formatted.contains('![')
                              ? '已复制图文 Markdown 内容'
                              : '已复制选中文本',
                        ),
                        duration: const Duration(milliseconds: 1000),
                        behavior: SnackBarBehavior.floating,
                      ),
                    );
                  },
                );
              },
              child: _ReaderSelectionEdgeAutoScroll(
                scrollController: _readerScrollController,
                child: scrollView,
              ),
            ),
          );

        return Stack(
          key: _readerViewportKey,
          children: [
            Positioned.fill(
              child: Listener(
                behavior: HitTestBehavior.translucent,
                onPointerDown: _onOuterImmersivePointerDown,
                onPointerUp: _onOuterImmersivePointerUp,
                child: readerSurface,
              ),
            ),
            if (marginLayout.isVisible)
              Positioned.fill(
                child: DesktopMarginNoteOverlayLayer(
                  layout: marginLayout,
                  controller: _readerMarginNoteCtrl,
                  viewportKey: _readerViewportKey,
                  scrollController: _readerScrollController,
                  noteHighlightsByBlock: noteHighlightsByBlock,
                  palette: palette,
                  isRightNotebookOpen: isRightNotebookOpen,
                  isAiBlog: false,
                  onTapHighlight: (hl) => _handleTapExistingHighlight(
                    doc: doc,
                    highlight: hl,
                  ),
                ),
              ),
            if (pendingReadyInsight != null)
              Positioned(
                top: isCompact ? 10 : 14,
                left: 12,
                right: 12,
                child: Align(
                  alignment: Alignment.topCenter,
                  child: FloatingResonanceReadyBanner(
                    insight: pendingReadyInsight,
                    palette: palette,
                    onRefreshApply: _applyPendingReadyWorkInsight,
                    onDismiss: () =>
                        setState(() => _pendingReadyWorkInsight = null),
                  ),
                ),
              ),
            if (showFloatingResonanceNav)
              Positioned(
                top: isCompact ? 12 : 20,
                right: isCompact ? 8 : 14,
                child: FloatingResonanceVerticalNav(
                  insight: _workInsight!,
                  activeBlockIndex: _activeResonanceBlockIndex,
                  palette: palette,
                  compact: isCompact,
                  onScrollToTop: _scrollReaderToTop,
                  onJumpToBlock: (bi) => _jumpToReaderBlockIndex(
                    doc,
                    bi,
                    openResonanceNav: true,
                  ),
                  onClose: () => setState(() => _showResonanceNav = false),
                ),
              ),
          ],
        );
      },
    );
  }

  // ===========================================================================
  // MODE 2: `AI 深度博客` (CTA Card -> Live Streaming -> Native AST + `Math.tex`)
  // ===========================================================================
  Widget _buildAiBlogMode({
    required DocumentFull doc,
    required ActiveDocumentState activeState,
    required ReaderPalette palette,
    required AppSettings settings,
    required TtsAudiobookController ttsCtrl,
  }) {
    final hasSavedBlog =
        doc.blogMarkdown != null && doc.blogMarkdown!.trim().isNotEmpty;
    final glassActive = MasterpieceGlassScope.isActive(context);

    // 1. Empty Blog Call-To-Action Card
    if (!activeState.isGeneratingBlog && !hasSavedBlog) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 500),
            child: Container(
              padding: const EdgeInsets.all(28),
              decoration: BoxDecoration(
                color: glassActive
                    ? palette.surface.withValues(alpha: 0.56)
                    : palette.surface,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: palette.border),
              ),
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
                      LucideIcons.wandSparkles,
                      size: 26,
                      color: palette.accent,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    'AI 结构化深度解读博客',
                    style: TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.w800,
                      color: palette.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '使用 AI 将本文重构为结构化深度解读博客，自动同步六端',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.55,
                      color: palette.textSecondary,
                    ),
                  ),
                  if (activeState.error != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: palette.danger.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        activeState.error!,
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 12, color: palette.danger),
                      ),
                    ),
                  ],
                  const SizedBox(height: 22),
                  ShadButton(
                    size: ShadButtonSize.lg,
                    onPressed: () => ref
                        .read(activeDocumentProvider.notifier)
                        .generateAiBlog(),
                    icon: const Padding(
                      padding: EdgeInsets.only(right: 8),
                      child: Icon(LucideIcons.sparkles, size: 16),
                    ),
                    child: const Text('立即生成 AI 深度博客'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    // 2. Live Streaming Markdown Preview while Generating
    if (activeState.isGeneratingBlog) {
      final liveMd = activeState.streamingBlogMarkdown ?? '';
      return ListView(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 80),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: settings.contentWidth),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: palette.accentSoft,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: palette.accent.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: palette.accent,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'AI 正在流式解构全文并撰写深度博客...',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: palette.textPrimary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 22),
                  if (liveMd.isEmpty)
                    Text(
                      '正在连接模型并构思大纲...',
                      style: _resolveBodyTextStyle(palette, settings).copyWith(
                        color: palette.textMuted,
                      ),
                    )
                  else
                    NativeMarkdownView(
                      markdown: liveMd,
                      palette: palette,
                      baseFontSize: settings.fontSize,
                      lineHeight: settings.lineHeight,
                    ),
                ],
              ),
            ),
          ),
        ],
      );
    }

    // 3. Completed AI Blog -> Exact same Native 120Hz `SuperSliverList` AST + `Math.tex` + Highlight & Annotation Engine!
    final blogBlocks = doc.blogBlocks;
    final blogHighlights =
        doc.highlights.where((h) => h.isAiBlogHighlight).toList();
    final blogAnchorMap = _resolveBlogHighlightAnchors(doc);

    final blogNoteHighlightsByBlock =
        blogAnchorMap.noteHighlightsByFirstBlock(blogBlocks);
    final rightTab = ref.watch(rightInspectorTabProvider);
    final isRightNotebookOpen =
        MediaQuery.sizeOf(context).width >= 980 && rightTab == 'notebook';

    return LayoutBuilder(
      builder: (ctx, box) {
        final marginLayout = DesktopMarginNoteLayout.compute(
          paneWidth: box.maxWidth,
          targetContentWidth: settings.contentWidth,
          hasAnyNotes: blogNoteHighlightsByBlock.isNotEmpty,
          isRightNotebookOpen: isRightNotebookOpen,
        );

        final blogScrollView = NotificationListener<UserScrollNotification>(
          onNotification: (notif) {
            if (notif.direction != ScrollDirection.idle) {
              _detachTtsAutoFollowOnManualScroll(doc, 'blog');
            }
            return false;
          },
          child: CustomScrollView(
            controller: _blogScrollController,
            cacheExtent: 2400.0,
            slivers: [
              SuperSliverList.builder(
                listController: _blogListController,
                itemCount:
                    1 + (blogBlocks.isNotEmpty ? blogBlocks.length : 1) + 1,
                itemBuilder: (context, idx) {
                  if (idx == 0) {
                    return _wrapMarginAlignedColumn(
                      layout: marginLayout,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(24, 24, 24, 18),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: glassActive
                                ? palette.surface.withValues(alpha: 0.52)
                                : palette.surface,
                            borderRadius: BorderRadius.circular(11),
                            border: Border.all(color: palette.border),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                spacing: 10,
                                runSpacing: 8,
                                alignment: WrapAlignment.spaceBetween,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        LucideIcons.sparkles,
                                        size: 16,
                                        color: palette.accent,
                                      ),
                                      const SizedBox(width: 8),
                                      Flexible(
                                        child: Text(
                                          'AI 深度解读博客 · 支持划线与批注',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w700,
                                            color: palette.textPrimary,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      ShadButton.ghost(
                                        size: ShadButtonSize.sm,
                                        onPressed: () {
                                          Clipboard.setData(
                                            ClipboardData(
                                              text: doc.blogMarkdown ?? '',
                                            ),
                                          );
                                          ScaffoldMessenger.of(context)
                                              .showSnackBar(
                                            const SnackBar(
                                              content: Text('已复制 Markdown 全文'),
                                              duration: Duration(seconds: 1),
                                            ),
                                          );
                                        },
                                        icon: const Padding(
                                          padding: EdgeInsets.only(right: 4),
                                          child:
                                              Icon(LucideIcons.copy, size: 13),
                                        ),
                                        child: const Text('复制'),
                                      ),
                                      const SizedBox(width: 6),
                                      ShadButton.outline(
                                        size: ShadButtonSize.sm,
                                        onPressed: () => ref
                                            .read(
                                                activeDocumentProvider.notifier)
                                            .generateAiBlog(force: true),
                                        icon: const Padding(
                                          padding: EdgeInsets.only(right: 5),
                                          child: Icon(LucideIcons.refreshCw,
                                              size: 13),
                                        ),
                                        child: const Text('重新生成'),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }

                  final totalBodyItems =
                      blogBlocks.isNotEmpty ? blogBlocks.length : 1;
                  if (idx == totalBodyItems + 1) {
                    return const SizedBox(height: 88);
                  }

                  if (blogBlocks.isEmpty) {
                    return _wrapMarginAlignedColumn(
                      layout: marginLayout,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24),
                        child: SelectableText(
                          doc.blogMarkdown ?? '',
                          style: _resolveBodyTextStyle(palette, settings),
                        ),
                      ),
                    );
                  }

                  final blockIdx = idx - 1;
                  final block = blogBlocks[blockIdx];
                  final isPickerAnchor =
                      _isPickerMode && _pickerStartBlockIdx == blockIdx;
                  final isFlashing = _flashingBlogBlockIndex == blockIdx;
                  final hasMarginNoteHere = marginLayout.isVisible &&
                      blogNoteHighlightsByBlock.containsKey(blockIdx);

                  return ValueListenableBuilder<TtsPlaybackState>(
                    valueListenable: ttsCtrl,
                    builder: (context, ttsState, _) {
                      final isTtsSpeakingBlock = ttsState.isActive &&
                          ttsState.documentId == doc.meta.id &&
                          ttsState.sourceMode == 'blog' &&
                          ttsState.currentBlockIndex == blockIdx;

                      Widget blockBody = GestureDetector(
                        behavior: _isPickerMode
                            ? HitTestBehavior.opaque
                            : HitTestBehavior.deferToChild,
                        onTap: _isPickerMode
                            ? () => _handlePickerBlockTap(
                                  doc,
                                  blockIdx,
                                  isAiBlog: true,
                                )
                            : null,
                        child: _wrapBlockWithStateDecoration(
                          isPickerAnchor: isPickerAnchor,
                          isFlashing: isFlashing,
                          isTtsSpeakingBlock: isTtsSpeakingBlock,
                          ttsIsPlaying: ttsState.isPlaying,
                          ttsIsBuffering: ttsState.isBuffering,
                          blockIndex: blockIdx,
                          palette: palette,
                          child: IgnorePointer(
                            ignoring: _isPickerMode,
                            child: _AstBlockRenderer(
                              key: ValueKey(
                                'blog_ast_${doc.meta.id}_${blockIdx}_${blogAnchorMap.signatureForBlock(blockIdx, block, blogHighlights, _uploadingImageSrcs)}',
                              ),
                              block: block,
                              blockIndex: blockIdx,
                              anchorMap: blogAnchorMap,
                              highlights: blogHighlights,
                              uploadingImageSrcs: _uploadingImageSrcs,
                              sourceUrl: doc.meta.sourceUrl ?? doc.meta.url,
                              palette: palette,
                              settings: settings,
                              onTapExistingHighlight: (hl) {
                                _handleTapExistingHighlight(
                                  doc: doc,
                                  highlight: hl,
                                );
                              },
                              onZoomImage: (imgBlock, headers) {
                                _showImageZoomDialog(
                                  doc: doc,
                                  imageBlock: imgBlock,
                                  headers: headers,
                                  palette: palette,
                                );
                              },
                              onUploadAndHighlightImage: (imgBlock) {
                                _uploadImageToOssAndHighlight(
                                  doc: doc,
                                  imageBlock: imgBlock,
                                  isAiBlog: true,
                                );
                              },
                              onAnnotateTable: (tblBlock) {
                                final tableMd =
                                    DocumentHighlightAnchorMap.tableMarkdown(
                                  tblBlock,
                                );
                                if (tableMd.isEmpty) return;
                                _showCreateHighlightDialog(
                                  doc: doc,
                                  quoteText: tableMd,
                                  isAiBlog: true,
                                );
                              },
                              onSeekVideoTimestamp: doc.meta.isVideo
                                  ? (secs) =>
                                      _seekVideoForDoc(doc.meta.id, secs)
                                  : null,
                            ),
                          ),
                        ),
                      );

                      if (hasMarginNoteHere) {
                        blockBody = DesktopMarginNoteAnchor(
                          blockIndex: blockIdx,
                          controller: _blogMarginNoteCtrl,
                          viewportKey: _blogViewportKey,
                          scrollController: _blogScrollController,
                          child: blockBody,
                        );
                      }

                      return _wrapMarginAlignedColumn(
                        layout: marginLayout,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 24),
                          child: blockBody,
                        ),
                      );
                    },
                  );
                },
              ),
            ],
          ),
        );

        final Widget blogSurface = _isPickerMode
            ? blogScrollView
            : _wrapSelectionAreaWithMouseAutoToolbar(
                selectionKey: _blogSelectionKey,
                portalCtrl: _desktopBlogMenuCtrl,
                doc: doc,
                palette: palette,
                isAiBlog: true,
                selectionArea: SelectionArea(
                  key: _blogSelectionKey,
                  onSelectionChanged: (selectedContent) {
                    final next = selectedContent?.plainText ?? '';
                    _activeSelectionText = next;
                    final nextLen = next.trim().length;
                    if (nextLen == 0) {
                      _lastSelectionHapticLen = 0;
                      if (_desktopBlogMenuCtrl.isShowing) {
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (mounted && _desktopBlogMenuCtrl.isShowing) {
                            _desktopBlogMenuCtrl.hide();
                          }
                        });
                      }
                    } else if ((nextLen - _lastSelectionHapticLen).abs() >= 2) {
                      _lastSelectionHapticLen = nextLen;
                      ReaderHaptics.selectionTick();
                    }
                  },
                  contextMenuBuilder: (menuCtx, selectableRegionState) {
                    final anchors = _resolveSafeContextMenuAnchors(
                      menuCtx,
                      selectableRegionState,
                    );
                    return _ReaderSelectionToolbar(
                      anchorAbove: anchors.primaryAnchor,
                      anchorBelow:
                          anchors.secondaryAnchor ?? anchors.primaryAnchor,
                      safeBounds: _resolveSelectionToolbarSafeBounds(menuCtx),
                      palette: palette,
                      colorDots: _highlightColors,
                      onQuickColor: (colorId) {
                        final text = _activeSelectionText;
                        selectableRegionState.hideToolbar();
                        selectableRegionState.clearSelection();
                        _handleSelectionHighlight(
                          doc: doc,
                          rawSelectedText: text,
                          openAnnotationDialog: false,
                          color: colorId,
                          forceAiBlog: true,
                        );
                      },
                      onAnnotateHighlight: () {
                        final text = _activeSelectionText;
                        selectableRegionState.hideToolbar();
                        selectableRegionState.clearSelection();
                        _handleSelectionHighlight(
                          doc: doc,
                          rawSelectedText: text,
                          openAnnotationDialog: true,
                          forceAiBlog: true,
                        );
                      },
                      onAskAi: () {
                        final formatted = _formatSelectionForClipboardOrAi(
                          doc,
                          _activeSelectionText,
                          isAiBlog: true,
                        );
                        selectableRegionState.hideToolbar();
                        selectableRegionState.clearSelection();
                        _askGhostReaderAboutSelection(context, formatted);
                      },
                      onGenerateVisual: () {
                        final formatted = _formatSelectionForClipboardOrAi(
                          doc,
                          _activeSelectionText,
                          isAiBlog: true,
                        );
                        selectableRegionState.hideToolbar();
                        selectableRegionState.clearSelection();
                        showVisualStudioDialog(
                          context,
                          documentId: doc.meta.id,
                          documentTitle: doc.meta.title,
                          selectedQuote: formatted,
                        );
                      },
                      onCopy: () {
                        final formatted = _formatSelectionForClipboardOrAi(
                          doc,
                          _activeSelectionText,
                          isAiBlog: true,
                        );
                        Clipboard.setData(ClipboardData(text: formatted));
                        selectableRegionState.hideToolbar();
                        selectableRegionState.clearSelection();
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              containsMarkdownTable(formatted)
                                  ? '已复制表格 Markdown 内容'
                                  : (formatted.contains('![')
                                      ? '已复制图文 Markdown 内容'
                                      : '已复制选中文本'),
                            ),
                            duration: const Duration(milliseconds: 1000),
                            behavior: SnackBarBehavior.floating,
                          ),
                        );
                      },
                    );
                  },
                  child: Listener(
                    behavior: HitTestBehavior.translucent,
                    onPointerDown: _onOuterImmersivePointerDown,
                    onPointerUp: _onOuterImmersivePointerUp,
                    child: _ReaderSelectionEdgeAutoScroll(
                      scrollController: _blogScrollController,
                      child: blogScrollView,
                    ),
                  ),
                ),
              );

        return Stack(
          key: _blogViewportKey,
          children: [
            Positioned.fill(child: blogSurface),
            if (marginLayout.isVisible)
              Positioned.fill(
                child: DesktopMarginNoteOverlayLayer(
                  layout: marginLayout,
                  controller: _blogMarginNoteCtrl,
                  viewportKey: _blogViewportKey,
                  scrollController: _blogScrollController,
                  noteHighlightsByBlock: blogNoteHighlightsByBlock,
                  palette: palette,
                  isRightNotebookOpen: isRightNotebookOpen,
                  isAiBlog: true,
                  onTapHighlight: (hl) => _handleTapExistingHighlight(
                    doc: doc,
                    highlight: hl,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

TextStyle _resolveBodyTextStyle(ReaderPalette palette, AppSettings settings) {
  final String? family = switch (settings.fontFamily) {
    'serif' => Platform.isIOS || Platform.isMacOS ? 'Georgia' : 'serif',
    'mono' => Platform.isIOS || Platform.isMacOS ? 'Menlo' : 'monospace',
    _ => null,
  };
  return TextStyle(
    fontSize: settings.fontSize,
    height: settings.lineHeight,
    fontFamily: family,
    color: palette.textPrimary,
  );
}

// =============================================================================
// TEXT-QUOTE + PROXIMITY-HINT EXACT HIGHLIGHT ANCHOR RESOLVER
// =============================================================================
class DocumentHighlightAnchorMap {
  static final RegExp _mdImageRe = RegExp(r'!\[([^\]]*)\]\(([^)]+)\)');
  static final RegExp _mdTableSepLineRe = RegExp(
    r'^\s*(?:\|(?:(?:\s*:?-{2,}:?\s*)\|)+|(?:\s*:?-{2,}:?\s*\|)+\s*:?-{2,}:?\s*\|?)\s*$',
  );

  static String _imageMarkdown(ArticleBlockModel block) =>
      '![${block.alt.trim()}](${block.src.trim()})';

  static String escapeTableCell(String raw) {
    return raw
        .replaceAll(RegExp(r'[\r\n]+'), ' ')
        .replaceAll('|', r'\|')
        .trim();
  }

  /// Formats a `table` AST block into clean GFM Markdown so it can be selected,
  /// copied, highlighted, synced, and natively rendered by `NativeMarkdownView`.
  static String tableMarkdown(ArticleBlockModel block) {
    final colCount = math.max(
      block.headers.length,
      block.rows.fold<int>(0, (prev, r) => math.max(prev, r.length)),
    );
    if (colCount == 0) return '';
    final lines = <String>[];
    final headerCells = List.generate(
      colCount,
      (c) => c < block.headers.length ? escapeTableCell(block.headers[c]) : '',
    );
    lines.add('| ${headerCells.join(' | ')} |');
    lines.add('| ${List.filled(colCount, '---').join(' | ')} |');
    for (final row in block.rows) {
      final cells = List.generate(
        colCount,
        (c) => c < row.length ? escapeTableCell(row[c]) : '',
      );
      lines.add('| ${cells.join(' | ')} |');
    }
    return lines.join('\n');
  }

  static List<String> extractMarkdownTables(String markdown) {
    if (!containsMarkdownTable(markdown)) return const [];
    final lines = markdown.replaceAll('\r\n', '\n').split('\n');
    final tables = <String>[];
    var i = 0;
    while (i < lines.length) {
      if (lines[i].contains('|') &&
          i + 1 < lines.length &&
          _mdTableSepLineRe.hasMatch(lines[i + 1])) {
        final buf = <String>[lines[i], lines[i + 1]];
        i += 2;
        while (i < lines.length &&
            lines[i].trim().isNotEmpty &&
            lines[i].contains('|')) {
          buf.add(lines[i]);
          i++;
        }
        tables.add(buf.join('\n'));
        continue;
      }
      i++;
    }
    return tables;
  }

  static String stripMarkdownTables(String markdown) {
    if (!containsMarkdownTable(markdown)) return markdown;
    final lines = markdown.replaceAll('\r\n', '\n').split('\n');
    final kept = <String>[];
    var i = 0;
    while (i < lines.length) {
      if (lines[i].contains('|') &&
          i + 1 < lines.length &&
          _mdTableSepLineRe.hasMatch(lines[i + 1])) {
        i += 2;
        while (i < lines.length &&
            lines[i].trim().isNotEmpty &&
            lines[i].contains('|')) {
          i++;
        }
        continue;
      }
      kept.add(lines[i]);
      i++;
    }
    return kept.join('\n');
  }

  final List<({int start, int end, HighlightItem hl})> textRanges;
  final Map<int, HighlightItem> imageBlockHighlights;
  final Map<int, HighlightItem> tableBlockHighlights;

  const DocumentHighlightAnchorMap({
    required this.textRanges,
    required this.imageBlockHighlights,
    this.tableBlockHighlights = const {},
  });

  static const DocumentHighlightAnchorMap empty = DocumentHighlightAnchorMap(
    textRanges: [],
    imageBlockHighlights: {},
    tableBlockHighlights: {},
  );

  List<({int start, int end, HighlightItem hl})> rangesOverlappingBlock(
    ArticleBlockModel block,
  ) {
    if (textRanges.isEmpty || block.charEnd <= block.charStart) {
      return const [];
    }
    return textRanges
        .where((r) => r.start < block.charEnd && r.end > block.charStart)
        .toList();
  }

  /// Maps each AST block index to the ordered list of note-bearing highlights
  /// whose FIRST (starting) block is that index, deduplicated by highlight ID.
  /// Multi-paragraph highlights appear ONCE on their earliest block.
  Map<int, List<HighlightItem>> noteHighlightsByFirstBlock(
    List<ArticleBlockModel> blocks,
  ) {
    final firstBlockByHlId = <String, int>{};
    final hlById = <String, HighlightItem>{};

    void record(int blockIdx, HighlightItem hl) {
      if (hl.note.trim().isEmpty) return;
      final existing = firstBlockByHlId[hl.id];
      if (existing == null || blockIdx < existing) {
        firstBlockByHlId[hl.id] = blockIdx;
        hlById[hl.id] = hl;
      }
    }

    if (textRanges.isNotEmpty) {
      for (final r in textRanges) {
        if (r.hl.note.trim().isEmpty) continue;
        for (var i = 0; i < blocks.length; i++) {
          final b = blocks[i];
          if (b.charEnd <= b.charStart) continue;
          if (r.start < b.charEnd && r.end > b.charStart) {
            record(i, r.hl);
            break;
          }
        }
      }
    }

    for (final entry in imageBlockHighlights.entries) {
      record(entry.key, entry.value);
    }

    for (final entry in tableBlockHighlights.entries) {
      record(entry.key, entry.value);
    }

    if (firstBlockByHlId.isEmpty) return const {};

    final result = <int, List<HighlightItem>>{};
    for (final entry in firstBlockByHlId.entries) {
      final hl = hlById[entry.key]!;
      result.putIfAbsent(entry.value, () => <HighlightItem>[]).add(hl);
    }
    for (final list in result.values) {
      list.sort(
        (a, b) => (a.locationStart ?? 0).compareTo(b.locationStart ?? 0),
      );
    }
    return result;
  }

  static String fnv1a32Hex(String s) {
    var h = 0x811c9dc5;
    for (final b in utf8.encode(s.trim())) {
      h ^= b;
      h = (h * 0x01000193) & 0xFFFFFFFF;
    }
    return h.toRadixString(16).padLeft(8, '0');
  }

  static bool _highlightMatchesImageBlock(
    ArticleBlockModel block,
    HighlightItem hl,
  ) {
    final src = block.src.trim();
    if (src.isNotEmpty) {
      if (hl.text.contains(src)) return true;
      final fpTag = '-src${fnv1a32Hex(src)}-';
      if (hl.text.contains(fpTag)) return true;
    }
    final alt = block.alt.trim();
    if (alt.isNotEmpty && hl.text.contains('![$alt](')) {
      return true;
    }
    return false;
  }

  static HighlightItem? matchStandaloneImageBlock(
    ArticleBlockModel block,
    List<HighlightItem> rawHighlights,
  ) {
    for (final hl in rawHighlights) {
      if (_highlightMatchesImageBlock(block, hl)) {
        return hl;
      }
    }
    return null;
  }

  HighlightItem? highlightForImageBlock(
    int? blockIndex,
    ArticleBlockModel block,
    List<HighlightItem> rawHighlights,
  ) {
    if (blockIndex != null) return imageBlockHighlights[blockIndex];
    return matchStandaloneImageBlock(block, rawHighlights);
  }

  static int _tableMatchRank(ArticleBlockModel block, String candidateTableMd) {
    final blockMd = tableMarkdown(block);
    if (blockMd.isEmpty || candidateTableMd.trim().isEmpty) return 0;
    final normBlock = _normalizeQueryForStream(blockMd);
    final normCand = _normalizeQueryForStream(candidateTableMd);
    if (normBlock.isEmpty || normCand.isEmpty) return 0;
    if (normBlock == normCand) return 3;
    if (normBlock.replaceAll(' ', '') == normCand.replaceAll(' ', '')) return 2;
    return 0;
  }

  static bool _highlightMatchesTableBlock(
    ArticleBlockModel block,
    HighlightItem hl,
  ) {
    final tables = extractMarkdownTables(hl.text);
    for (final tbl in tables) {
      if (_tableMatchRank(block, tbl) > 0) return true;
    }
    return false;
  }

  static HighlightItem? matchStandaloneTableBlock(
    ArticleBlockModel block,
    List<HighlightItem> rawHighlights,
  ) {
    for (final hl in rawHighlights) {
      if (_highlightMatchesTableBlock(block, hl)) {
        return hl;
      }
    }
    return null;
  }

  HighlightItem? highlightForTableBlock(
    int? blockIndex,
    ArticleBlockModel block,
    List<HighlightItem> rawHighlights,
  ) {
    if (blockIndex != null) return tableBlockHighlights[blockIndex];
    return matchStandaloneTableBlock(block, rawHighlights);
  }

  String signatureForBlock(
    int blockIndex,
    ArticleBlockModel block,
    List<HighlightItem> rawHighlights,
    Set<String> uploadingSrcs,
  ) {
    if (block.kind == 'image') {
      final imgHl = highlightForImageBlock(blockIndex, block, rawHighlights);
      final up = uploadingSrcs.contains(block.src) ? '1' : '0';
      if (imgHl == null) return 'img:$up';
      return 'img:$up:${imgHl.id}:${imgHl.color}:${imgHl.note.length}:${imgHl.tags.join(",")}';
    }
    if (block.kind == 'table') {
      final tblHl = highlightForTableBlock(blockIndex, block, rawHighlights);
      if (tblHl == null) return 'tbl:0';
      return 'tbl:${tblHl.id}:${tblHl.color}:${tblHl.note.length}:${tblHl.tags.join(",")}';
    }
    final overlaps = rangesOverlappingBlock(block);
    if (overlaps.isEmpty) return 'txt:0';
    final buf = StringBuffer('txt:');
    for (final o in overlaps) {
      buf
        ..write(o.hl.id)
        ..write(':')
        ..write(o.hl.color)
        ..write(':')
        ..write(o.hl.note.length)
        ..write(':')
        ..write(o.hl.tags.join(','))
        ..write(':')
        ..write(o.start)
        ..write('-')
        ..write(o.end)
        ..write('|');
    }
    return buf.toString();
  }

  static String standaloneBlockSignature(
    ArticleBlockModel block,
    List<HighlightItem> rawHighlights,
    Set<String> uploadingSrcs,
  ) {
    if (block.kind == 'image') {
      final imgHl = matchStandaloneImageBlock(block, rawHighlights);
      final up = uploadingSrcs.contains(block.src) ? '1' : '0';
      if (imgHl == null) return 'img:$up';
      return 'img:$up:${imgHl.id}:${imgHl.color}:${imgHl.note.length}:${imgHl.tags.join(",")}';
    }
    if (block.kind == 'table') {
      final tblHl = matchStandaloneTableBlock(block, rawHighlights);
      if (tblHl == null) return 'tbl:0';
      return 'tbl:${tblHl.id}:${tblHl.color}:${tblHl.note.length}:${tblHl.tags.join(",")}';
    }
    return 'txt:0';
  }

  /// Zero-width format characters (`\u00AD`, `\u200B..\u200F`, `\u2060`, `\uFEFF`)
  /// that should be ignored completely without introducing word breaks.
  static bool isZeroWidthIgnorableCodeUnit(int cu) {
    return cu == 0x00AD ||
        (cu >= 0x200B && cu <= 0x200F) ||
        cu == 0x2060 ||
        cu == 0xFEFF;
  }

  /// All Unicode whitespace & object replacement characters (`\u3000` full-width space,
  /// `\u00A0` NBSP, `\u2000..\u200A` en/em spaces, `\uFFFC`, ASCII `\t\n\r `, etc.).
  static bool isUnicodeWhitespaceCodeUnit(int cu) {
    return cu == 0x20 ||
        (cu >= 0x09 && cu <= 0x0D) ||
        cu == 0x85 ||
        cu == 0x00A0 ||
        cu == 0x1680 ||
        (cu >= 0x2000 && cu <= 0x200A) ||
        cu == 0x2028 ||
        cu == 0x2029 ||
        cu == 0x202F ||
        cu == 0x205F ||
        cu == 0x3000 ||
        cu == 0xFFFC;
  }

  static String trimAllUnicodeWhitespace(String input) {
    if (input.isEmpty) return '';
    var start = 0;
    var end = input.length;
    while (start < end) {
      final cu = input.codeUnitAt(start);
      if (isUnicodeWhitespaceCodeUnit(cu) || isZeroWidthIgnorableCodeUnit(cu)) {
        start++;
      } else {
        break;
      }
    }
    while (end > start) {
      final cu = input.codeUnitAt(end - 1);
      if (isUnicodeWhitespaceCodeUnit(cu) || isZeroWidthIgnorableCodeUnit(cu)) {
        end--;
      } else {
        break;
      }
    }
    return start == 0 && end == input.length
        ? input
        : input.substring(start, end);
  }

  /// Normalizes any query string using the exact same Unicode whitespace & zero-width
  /// rules as `_buildNormalizedBlockStream`, eliminating regex vs stream asymmetries!
  static String _normalizeQueryForStream(String raw) {
    if (raw.isEmpty) return '';
    final buf = StringBuffer();
    bool prevWasSpace = true;
    for (var i = 0; i < raw.length; i++) {
      final cu = raw.codeUnitAt(i);
      if (isZeroWidthIgnorableCodeUnit(cu)) continue;
      if (isUnicodeWhitespaceCodeUnit(cu)) {
        if (!prevWasSpace) {
          buf.write(' ');
          prevWasSpace = true;
        }
      } else {
        buf.writeCharCode(cu);
        prevWasSpace = false;
      }
    }
    final out = buf.toString();
    return out.endsWith(' ') ? out.substring(0, out.length - 1) : out;
  }

  static bool _isCoreWordOrCjkCodeUnit(int cu) {
    return (cu >= 0x30 && cu <= 0x39) || // 0-9
        (cu >= 0x41 && cu <= 0x5A) || // A-Z
        (cu >= 0x61 && cu <= 0x7A) || // a-z
        (cu >= 0x00C0 && cu <= 0x024F) || // Latin Extended
        (cu >= 0x3040 && cu <= 0x30FF) || // Hiragana & Katakana
        (cu >= 0x3400 && cu <= 0x4DBF) || // CJK Ext-A
        (cu >= 0x4E00 && cu <= 0x9FFF) || // CJK Unified Ideographs
        (cu >= 0xAC00 && cu <= 0xD7AF); // Hangul
  }

  static int _toAsciiLower(int cu) =>
      (cu >= 0x41 && cu <= 0x5A) ? (cu + 0x20) : cu;

  static ({
    String fullNorm,
    List<int> charToDocOffset,
    List<int> charToBlockIdx,
  }) _buildNormalizedBlockStream(
    List<ArticleBlockModel> blocks, {
    bool includeImageAlt = false,
    bool includeImageMarkdown = false,
    bool includeTableMarkdown = false,
    bool includeListMarkers = false,
  }) {
    final normBuf = StringBuffer();
    final charToDocOffset = <int>[];
    final charToBlockIdx = <int>[];
    bool prevWasSpace = true;

    void appendStreamChars(String text, int baseDocStart, int maxDocEnd, int bIdx, {bool fixedOffset = false}) {
      for (var i = 0; i < text.length; i++) {
        final cu = text.codeUnitAt(i);
        if (isZeroWidthIgnorableCodeUnit(cu)) continue;
        final int docOff = fixedOffset
            ? baseDocStart
            : (baseDocStart + i)
                .clamp(baseDocStart, math.max(baseDocStart, maxDocEnd))
                .toInt();
        if (isUnicodeWhitespaceCodeUnit(cu)) {
          if (!prevWasSpace) {
            normBuf.write(' ');
            charToDocOffset.add(docOff);
            charToBlockIdx.add(bIdx);
            prevWasSpace = true;
          }
        } else {
          normBuf.writeCharCode(cu);
          charToDocOffset.add(docOff);
          charToBlockIdx.add(bIdx);
          prevWasSpace = false;
        }
      }
    }

    for (var bIdx = 0; bIdx < blocks.length; bIdx++) {
      final b = blocks[bIdx];
      if (b.kind == 'divider') continue;
      if (b.kind == 'image') {
        final imageText = includeImageMarkdown && b.src.trim().isNotEmpty
            ? _imageMarkdown(b)
            : includeImageAlt
                ? trimAllUnicodeWhitespace(b.alt)
                : '';
        if (imageText.isEmpty) continue;
        if (normBuf.isNotEmpty && !prevWasSpace) {
          normBuf.write(' ');
          charToDocOffset.add(b.charStart);
          charToBlockIdx.add(bIdx);
          prevWasSpace = true;
        }
        appendStreamChars(imageText, b.charStart, b.charStart, bIdx,
            fixedOffset: true);
        continue;
      }

      String blockText = b.readableSentence;
      bool useFixedOffset = false;
      if (b.kind == 'table') {
        if (includeTableMarkdown) {
          blockText = tableMarkdown(b);
          useFixedOffset = b.charEnd <= b.charStart;
        } else if (blockText.isEmpty) {
          final tableBuf = StringBuffer();
          if (b.headers.isNotEmpty) {
            tableBuf.write(b.headers.join(' '));
          }
          for (final row in b.rows) {
            if (tableBuf.isNotEmpty) tableBuf.write(' ');
            tableBuf.write(row.join(' '));
          }
          blockText = tableBuf.toString();
        }
      }
      if (trimAllUnicodeWhitespace(blockText).isEmpty) continue;

      if (normBuf.isNotEmpty && !prevWasSpace) {
        normBuf.write(' ');
        charToDocOffset.add(b.charStart);
        charToBlockIdx.add(bIdx);
        prevWasSpace = true;
      }

      if (includeListMarkers && b.kind == 'list_item') {
        final marker = b.ordered ? '${b.listIndex}. ' : '• ';
        appendStreamChars(marker, b.charStart, b.charStart, bIdx, fixedOffset: true);
      }

      appendStreamChars(
        blockText,
        b.charStart,
        b.charEnd,
        bIdx,
        fixedOffset: useFixedOffset,
      );
    }

    return (
      fullNorm: normBuf.toString(),
      charToDocOffset: charToDocOffset,
      charToBlockIdx: charToBlockIdx,
    );
  }

  static ({
    int start,
    int end,
    int firstBlockIdx,
    int lastBlockIdx,
  })? _matchQueryAgainstStream({
    required List<ArticleBlockModel> blocks,
    required String fullNorm,
    required List<int> charToDocOffset,
    required List<int> charToBlockIdx,
    required String normQuery,
    int? hintStart,
    bool allowCoreFallback = true,
  }) {
    if (normQuery.isEmpty || fullNorm.isEmpty) return null;

    // 1. Exact Unicode-whitespace-normalized stream match
    int? bestStart;
    int? bestEnd;
    int? bestFirstB;
    int? bestLastB;
    int? bestDist;
    var searchFrom = 0;
    while (searchFrom <= fullNorm.length - normQuery.length) {
      final mIdx = fullNorm.indexOf(normQuery, searchFrom);
      if (mIdx < 0) break;
      final endIdx = mIdx + normQuery.length - 1;
      if (endIdx < charToDocOffset.length) {
        final candS = charToDocOffset[mIdx];
        final firstB = charToBlockIdx[mIdx];
        final lastB = charToBlockIdx[endIdx];
        final int candE = (charToDocOffset[endIdx] + 1)
            .clamp(candS + 1, math.max(candS + 1, blocks[lastB].charEnd))
            .toInt();
        final dist = hintStart != null ? (candS - hintStart).abs() : candS;
        if (bestDist == null || dist < bestDist) {
          bestDist = dist;
          bestStart = candS;
          bestEnd = candE;
          bestFirstB = firstB;
          bestLastB = lastB;
          if (hintStart == null) break;
        }
      }
      searchFrom = mIdx + 1;
    }

    if (bestStart != null &&
        bestEnd != null &&
        bestFirstB != null &&
        bestLastB != null) {
      return (
        start: bestStart,
        end: bestEnd,
        firstBlockIdx: bestFirstB,
        lastBlockIdx: bestLastB,
      );
    }

    // 2. Whitespace-agnostic CJK/inline-span match (handles SelectionArea unseparated block concatenation & `\u3000` full-width indents!)
    final compactStreamBuf = StringBuffer();
    final compactToStreamIdx = <int>[];
    for (var sIdx = 0; sIdx < fullNorm.length; sIdx++) {
      final cu = fullNorm.codeUnitAt(sIdx);
      if (cu != 0x20) {
        compactStreamBuf.writeCharCode(cu);
        compactToStreamIdx.add(sIdx);
      }
    }
    final compactQ = normQuery.replaceAll(' ', '');
    final compactFull = compactStreamBuf.toString();
    if (compactQ.length >= 2 && compactFull.isNotEmpty) {
      int? bestCompactDist;
      int? bestCS;
      int? bestCE;
      int? bestCFB;
      int? bestCLB;
      var cFrom = 0;
      while (cFrom <= compactFull.length - compactQ.length) {
        final cIdx = compactFull.indexOf(compactQ, cFrom);
        if (cIdx < 0) break;
        if (cIdx + compactQ.length <= compactToStreamIdx.length) {
          final mStart = compactToStreamIdx[cIdx];
          final mEnd = compactToStreamIdx[cIdx + compactQ.length - 1];
          if (mEnd < charToDocOffset.length) {
            final startOff = charToDocOffset[mStart];
            final firstB = charToBlockIdx[mStart];
            final lastB = charToBlockIdx[mEnd];
            final endOff = (charToDocOffset[mEnd] + 1)
                .clamp(startOff + 1, math.max(startOff + 1, blocks[lastB].charEnd))
                .toInt();
            final dist =
                hintStart != null ? (startOff - hintStart).abs() : startOff;
            if (bestCompactDist == null || dist < bestCompactDist) {
              bestCompactDist = dist;
              bestCS = startOff;
              bestCE = endOff;
              bestCFB = firstB;
              bestCLB = lastB;
              if (hintStart == null) break;
            }
          }
        }
        cFrom = cIdx + 1;
      }
      if (bestCS != null &&
          bestCE != null &&
          bestCFB != null &&
          bestCLB != null) {
        return (
          start: bestCS,
          end: bestCE,
          firstBlockIdx: bestCFB,
          lastBlockIdx: bestCLB,
        );
      }
    }

    if (!allowCoreFallback) return null;

    // 3. Alphanumeric + CJK core sequence fallback (handles bullet markers `•`/`1.`/`-`, fullwidth/halfwidth punctuation diffs, or inline math placeholders!)
    final coreStreamBuf = StringBuffer();
    final coreToStreamIdx = <int>[];
    for (var sIdx = 0; sIdx < fullNorm.length; sIdx++) {
      final cu = fullNorm.codeUnitAt(sIdx);
      if (_isCoreWordOrCjkCodeUnit(cu)) {
        coreStreamBuf.writeCharCode(_toAsciiLower(cu));
        coreToStreamIdx.add(sIdx);
      }
    }
    final coreQBuf = StringBuffer();
    for (var qIdx = 0; qIdx < normQuery.length; qIdx++) {
      final cu = normQuery.codeUnitAt(qIdx);
      if (_isCoreWordOrCjkCodeUnit(cu)) {
        coreQBuf.writeCharCode(_toAsciiLower(cu));
      }
    }
    final coreQ = coreQBuf.toString();
    final coreFull = coreStreamBuf.toString();
    if (coreQ.length >= 3 && coreFull.isNotEmpty) {
      int? bestCoreDist;
      int? bestCoreS;
      int? bestCoreE;
      int? bestCoreFB;
      int? bestCoreLB;
      var kFrom = 0;
      while (kFrom <= coreFull.length - coreQ.length) {
        final kIdx = coreFull.indexOf(coreQ, kFrom);
        if (kIdx < 0) break;
        if (kIdx + coreQ.length <= coreToStreamIdx.length) {
          var mStart = coreToStreamIdx[kIdx];
          var mEnd = coreToStreamIdx[kIdx + coreQ.length - 1];
          // Extend cleanly over matching trailing sentence punctuation (`。`, `：`, `！`, `？`, `」`, `”`, `.`, `:`)
          while (mEnd + 1 < fullNorm.length &&
              charToBlockIdx[mEnd + 1] == charToBlockIdx[mEnd]) {
            final nextCu = fullNorm.codeUnitAt(mEnd + 1);
            final qLastCu = normQuery.codeUnitAt(normQuery.length - 1);
            if (nextCu == qLastCu && nextCu != 0x20) {
              mEnd++;
              break;
            }
            break;
          }
          if (mEnd < charToDocOffset.length) {
            final startOff = charToDocOffset[mStart];
            final firstB = charToBlockIdx[mStart];
            final lastB = charToBlockIdx[mEnd];
            final endOff = (charToDocOffset[mEnd] + 1)
                .clamp(startOff + 1, math.max(startOff + 1, blocks[lastB].charEnd))
                .toInt();
            final dist =
                hintStart != null ? (startOff - hintStart).abs() : startOff;
            if (bestCoreDist == null || dist < bestCoreDist) {
              bestCoreDist = dist;
              bestCoreS = startOff;
              bestCoreE = endOff;
              bestCoreFB = firstB;
              bestCoreLB = lastB;
              if (hintStart == null) break;
            }
          }
        }
        kFrom = kIdx + 1;
      }
      if (bestCoreS != null &&
          bestCoreE != null &&
          bestCoreFB != null &&
          bestCoreLB != null) {
        return (
          start: bestCoreS,
          end: bestCoreE,
          firstBlockIdx: bestCoreFB,
          lastBlockIdx: bestCoreLB,
        );
      }
    }

    return null;
  }

  /// Resolves a drag-selected text/image snippet across AST blocks, handling:
  /// - native `_SelectableImageSurface` Markdown tokens (`![alt](url)`) for `图+文`, `文+图`, `文+多图+文`, or standalone `图`
  /// - full-width spaces (`\u3000`) & Unicode whitespace indentation (`woshipm.com`, WeChat, etc.)
  /// - `SelectionArea` unseparated multi-paragraph concatenations & `list_item` bullets (`1.`, `•`)
  /// - selections across captioned or captionless `image` blocks!
  static ({
    int? start,
    int? end,
    int? textStart,
    int? textEnd,
    int? firstBlockIdx,
    int? lastBlockIdx,
    List<ArticleBlockModel> interleavedImages,
    List<ArticleBlockModel> interleavedTables,
  }) resolveSelectionAcrossAstBlocks({
    required List<ArticleBlockModel> blocks,
    required String plainText,
    required String snippet,
  }) {
    final clean = trimAllUnicodeWhitespace(snippet);
    if (clean.isEmpty) {
      return (
        start: null,
        end: null,
        textStart: null,
        textEnd: null,
        firstBlockIdx: null,
        lastBlockIdx: null,
        interleavedImages: const [],
        interleavedTables: const [],
      );
    }

    // Keep the selected Markdown in the search stream. A caption can be shared
    // by the cover and every figure, while the image URL and its position in the
    // selected text identify the figure that was actually selected.
    final hasImageMarkdown = _mdImageRe.hasMatch(clean);
    final hasTableMarkdown = containsMarkdownTable(clean);
    final hasStructuredMarkdown = hasImageMarkdown || hasTableMarkdown;
    final normQuery = _normalizeQueryForStream(clean);
    for (final cfg in const [
      (includeAlt: true, includeList: true),
      (includeAlt: false, includeList: true),
      (includeAlt: true, includeList: false),
      (includeAlt: false, includeList: false),
    ]) {
      if (hasImageMarkdown && cfg.includeAlt) continue;
      final stream = _buildNormalizedBlockStream(
        blocks,
        includeImageAlt: cfg.includeAlt,
        includeImageMarkdown: hasImageMarkdown,
        includeTableMarkdown: hasTableMarkdown,
        includeListMarkers: cfg.includeList,
      );
      final hit = _matchQueryAgainstStream(
        blocks: blocks,
        fullNorm: stream.fullNorm,
        charToDocOffset: stream.charToDocOffset,
        charToBlockIdx: stream.charToBlockIdx,
        normQuery: normQuery,
        allowCoreFallback: !hasStructuredMarkdown,
      );
      if (hit == null) continue;

      final firstBlock = blocks[hit.firstBlockIdx];
      final lastBlock = blocks[hit.lastBlockIdx];
      final imagesBetween = <ArticleBlockModel>[];
      final tablesBetween = <ArticleBlockModel>[];
      int? textStart;
      int? textEnd;
      for (var idx = hit.firstBlockIdx; idx <= hit.lastBlockIdx; idx++) {
        final block = blocks[idx];
        if (block.kind == 'image') {
          if (block.src.trim().isNotEmpty) imagesBetween.add(block);
        } else if (block.kind == 'table') {
          if (tableMarkdown(block).isNotEmpty) tablesBetween.add(block);
        } else if (block.kind != 'divider') {
          textStart ??= math.max(hit.start, block.charStart);
          textEnd = math.min(hit.end, block.charEnd);
        }
      }

      final start = hasStructuredMarkdown && firstBlock.kind != 'table'
          ? hit.start
          : firstBlock.charStart;
      final end = hasStructuredMarkdown &&
              lastBlock.kind != 'image' &&
              lastBlock.kind != 'table'
          ? hit.end
          : math.max(hit.end, lastBlock.charEnd);
      return (
        start: start,
        end: end,
        textStart: textStart,
        textEnd: textEnd,
        firstBlockIdx: hit.firstBlockIdx,
        lastBlockIdx: hit.lastBlockIdx,
        interleavedImages: imagesBetween,
        interleavedTables: tablesBetween,
      );
    }

    // If the rendered selection cannot be anchored, callers keep the original
    // selection payload for preview and saving.
    final directIdx = plainText.indexOf(clean);
    if (directIdx >= 0) {
      return (
        start: directIdx,
        end: directIdx + clean.length,
        textStart: directIdx,
        textEnd: directIdx + clean.length,
        firstBlockIdx: null,
        lastBlockIdx: null,
        interleavedImages: const [],
        interleavedTables: const [],
      );
    }
    return (
      start: null,
      end: null,
      textStart: null,
      textEnd: null,
      firstBlockIdx: null,
      lastBlockIdx: null,
      interleavedImages: const [],
      interleavedTables: const [],
    );
  }

  static DocumentHighlightAnchorMap resolve(DocumentFull doc) {
    final readerHighlights =
        doc.highlights.where((h) => !h.isAiBlogHighlight).toList();
    return resolveForContent(
      plainText: doc.plainText,
      blocks: doc.blocks,
      highlights: readerHighlights,
      allowLocationOffsetFallback: true,
    );
  }

  static DocumentHighlightAnchorMap resolveAiBlog(DocumentFull doc) {
    final blogHighlights =
        doc.highlights.where((h) => h.isAiBlogHighlight).toList();
    return resolveForContent(
      plainText: doc.blogMarkdown ?? '',
      blocks: doc.blogBlocks,
      highlights: blogHighlights,
      allowLocationOffsetFallback: false,
    );
  }

  static DocumentHighlightAnchorMap resolveForContent({
    required String plainText,
    required List<ArticleBlockModel> blocks,
    required List<HighlightItem> highlights,
    bool allowLocationOffsetFallback = true,
  }) {
    if (highlights.isEmpty) return empty;
    final plain = plainText;

    final plainStream = _buildNormalizedBlockStream(
      blocks,
      includeImageAlt: false,
      includeListMarkers: false,
    );
    final listStream = _buildNormalizedBlockStream(
      blocks,
      includeImageAlt: false,
      includeListMarkers: true,
    );
    final captionStream = _buildNormalizedBlockStream(
      blocks,
      includeImageAlt: true,
      includeListMarkers: true,
    );
    final anyHighlightHasTable =
        highlights.any((hl) => containsMarkdownTable(hl.text));
    final tablePlainStream = anyHighlightHasTable
        ? _buildNormalizedBlockStream(
            blocks,
            includeImageAlt: false,
            includeTableMarkdown: true,
            includeListMarkers: false,
          )
        : null;
    final tableListStream = anyHighlightHasTable
        ? _buildNormalizedBlockStream(
            blocks,
            includeImageAlt: false,
            includeTableMarkdown: true,
            includeListMarkers: true,
          )
        : null;

    final resolvedRanges = <({int start, int end, HighlightItem hl})>[];
    final resolvedImages = <int, HighlightItem>{};
    final resolvedTables = <int, HighlightItem>{};

    for (final hl in highlights) {
      final mdMatches = _mdImageRe.allMatches(hl.text).toList();
      final mdImages = mdMatches
          .map((m) => (
                alt: (m.group(1) ?? '').trim(),
                url: (m.group(2) ?? '').trim(),
              ))
          .toList();
      final mdTables = extractMarkdownTables(hl.text);
      final cleanQuote =
          trimAllUnicodeWhitespace(hl.text.replaceAll(_mdImageRe, ''));
      final hintStart = allowLocationOffsetFallback ? hl.locationStart : null;
      var imageRangeStart = hintStart;
      var imageRangeEnd = allowLocationOffsetFallback ? hl.locationEnd : null;

      if (cleanQuote.isNotEmpty) {
        int? bestStart;
        int? bestEnd;
        int? firstMatchedBlock;
        int? lastMatchedBlock;

        // 1. O(1) exact verification at stored `[locationStart, locationEnd)`
        final rawS = hl.locationStart;
        final rawE = hl.locationEnd;
        if (mdTables.isEmpty &&
            allowLocationOffsetFallback &&
            rawS != null &&
            rawE != null &&
            rawS >= 0 &&
            rawE > rawS &&
            rawE <= plain.length &&
            plain.substring(rawS, rawE) == cleanQuote) {
          bestStart = rawS;
          bestEnd = rawE;
        }

        // 2. Normalized & CJK-tolerant stream search (plain, table-markdown, list-marker, and image-caption streams!)
        final normQ = _normalizeQueryForStream(cleanQuote);
        if (bestStart == null && normQ.isNotEmpty) {
          final hit = (mdTables.isNotEmpty && tablePlainStream != null
                  ? (_matchQueryAgainstStream(
                        blocks: blocks,
                        fullNorm: tablePlainStream.fullNorm,
                        charToDocOffset: tablePlainStream.charToDocOffset,
                        charToBlockIdx: tablePlainStream.charToBlockIdx,
                        normQuery: normQ,
                        hintStart: hintStart,
                        allowCoreFallback: false,
                      ) ??
                      _matchQueryAgainstStream(
                        blocks: blocks,
                        fullNorm: tableListStream!.fullNorm,
                        charToDocOffset: tableListStream.charToDocOffset,
                        charToBlockIdx: tableListStream.charToBlockIdx,
                        normQuery: normQ,
                        hintStart: hintStart,
                        allowCoreFallback: false,
                      ))
                  : null) ??
              _matchQueryAgainstStream(
                blocks: blocks,
                fullNorm: plainStream.fullNorm,
                charToDocOffset: plainStream.charToDocOffset,
                charToBlockIdx: plainStream.charToBlockIdx,
                normQuery: normQ,
                hintStart: hintStart,
              ) ??
              _matchQueryAgainstStream(
                blocks: blocks,
                fullNorm: listStream.fullNorm,
                charToDocOffset: listStream.charToDocOffset,
                charToBlockIdx: listStream.charToBlockIdx,
                normQuery: normQ,
                hintStart: hintStart,
              ) ??
              _matchQueryAgainstStream(
                blocks: blocks,
                fullNorm: captionStream.fullNorm,
                charToDocOffset: captionStream.charToDocOffset,
                charToBlockIdx: captionStream.charToBlockIdx,
                normQuery: normQ,
                hintStart: hintStart,
              );
          if (hit != null) {
            bestStart = hit.start;
            bestEnd = hit.end;
            firstMatchedBlock = hit.firstBlockIdx;
            lastMatchedBlock = hit.lastBlockIdx;
          }
        }

        // 3. Exact substring search across `plain` if `blocks` lacked spans
        if (bestStart == null &&
            plain.isNotEmpty &&
            plain.length >= cleanQuote.length) {
          int? bestDist;
          var searchFrom = 0;
          while (searchFrom <= plain.length - cleanQuote.length) {
            final idx = plain.indexOf(cleanQuote, searchFrom);
            if (idx < 0) break;
            final dist = hintStart != null ? (idx - hintStart).abs() : idx;
            if (bestDist == null || dist < bestDist) {
              bestDist = dist;
              bestStart = idx;
              bestEnd = idx + cleanQuote.length;
              if (hintStart == null) break;
            }
            searchFrom = idx + 1;
          }
        }

        // 4. Last-resort fallback ONLY for original article highlights if text was edited
        if (allowLocationOffsetFallback &&
            bestStart == null &&
            rawS != null &&
            rawE != null &&
            rawS >= 0 &&
            rawE > rawS &&
            rawE <= plain.length) {
          bestStart = rawS;
          bestEnd = rawE;
        }

        if (bestStart != null && bestEnd != null && bestEnd > bestStart) {
          resolvedRanges.add((start: bestStart, end: bestEnd, hl: hl));
          imageRangeStart ??= bestStart;
          imageRangeEnd ??= bestEnd;

          // Older highlights can contain only text, with their images implied
          // by captions or the selected range.
          if (mdImages.isEmpty) {
            for (var bIdx = 0; bIdx < blocks.length; bIdx++) {
              final b = blocks[bIdx];
              if (b.kind != 'image' || b.src.isEmpty) continue;
              final betweenBlocks = firstMatchedBlock != null &&
                  lastMatchedBlock != null &&
                  bIdx >= firstMatchedBlock &&
                  bIdx <= lastMatchedBlock;
              final betweenOffsets = allowLocationOffsetFallback &&
                  ((b.charStart >= bestStart && b.charStart < bestEnd) ||
                      (rawS != null &&
                          rawE != null &&
                          b.charStart >= rawS &&
                          b.charStart < rawE));
              if (betweenBlocks || betweenOffsets) {
                resolvedImages.putIfAbsent(bIdx, () => hl);
              }
            }
          }
        }
      }

      final matchedImages = <int>{};
      for (final image in mdImages) {
        int? bestIndex;
        var bestRank = 0;
        int? bestDistance;
        for (var idx = 0; idx < blocks.length; idx++) {
          final block = blocks[idx];
          if (block.kind != 'image' ||
              block.src.trim().isEmpty ||
              matchedImages.contains(idx)) {
            continue;
          }
          final rangeStart = imageRangeStart;
          final rangeEnd = imageRangeEnd ?? rangeStart;
          final distance = rangeStart == null || rangeEnd == null
              ? idx
              : math.max(rangeStart - block.charStart,
                  math.max(0, block.charStart - rangeEnd));
          final urlMatches = image.url == block.src.trim() ||
              image.url.contains('-src${fnv1a32Hex(block.src)}-');
          final captionMatches =
              image.alt.isNotEmpty && image.alt == block.alt.trim();
          final nearbyStandalone =
              cleanQuote.isEmpty && hintStart != null && distance <= 24;
          final rank = switch ((urlMatches, captionMatches, nearbyStandalone)) {
            (true, _, _) => 3,
            (_, true, _) => 2,
            (_, _, true) => 1,
            _ => 0,
          };
          if (rank > bestRank ||
              (rank == bestRank &&
                  bestDistance != null &&
                  distance < bestDistance)) {
            bestIndex = idx;
            bestRank = rank;
            bestDistance = distance;
          }
        }
        if (bestIndex != null) {
          matchedImages.add(bestIndex);
          resolvedImages.putIfAbsent(bestIndex, () => hl);
        }
      }

      final matchedTables = <int>{};
      for (final tblMd in mdTables) {
        int? bestIndex;
        var bestRank = 0;
        int? bestDistance;
        for (var idx = 0; idx < blocks.length; idx++) {
          final block = blocks[idx];
          if (block.kind != 'table' || matchedTables.contains(idx)) continue;
          final rank = _tableMatchRank(block, tblMd);
          if (rank == 0) continue;
          final rangeStart = imageRangeStart;
          final rangeEnd = imageRangeEnd ?? rangeStart;
          final distance = rangeStart == null || rangeEnd == null
              ? idx
              : math.max(
                  rangeStart - block.charStart,
                  math.max(0, block.charStart - rangeEnd),
                );
          if (rank > bestRank ||
              (rank == bestRank &&
                  (bestDistance == null || distance < bestDistance))) {
            bestIndex = idx;
            bestRank = rank;
            bestDistance = distance;
          }
        }
        if (bestIndex != null) {
          matchedTables.add(bestIndex);
          resolvedTables.putIfAbsent(bestIndex, () => hl);
        }
      }
    }

    return DocumentHighlightAnchorMap(
      textRanges: resolvedRanges,
      imageBlockHighlights: resolvedImages,
      tableBlockHighlights: resolvedTables,
    );
  }
}

// =============================================================================
// NATIVE AST + MATH.TEX + HIGHLIGHT OVERLAY BLOCK RENDERER
// =============================================================================
class _AstBlockRenderer extends StatelessWidget {
  final ArticleBlockModel block;
  final int? blockIndex;
  final DocumentHighlightAnchorMap? anchorMap;
  final List<HighlightItem> highlights;
  final Set<String> uploadingImageSrcs;
  final String? sourceUrl;
  final ReaderPalette palette;
  final AppSettings settings;
  final void Function(HighlightItem hl) onTapExistingHighlight;
  final void Function(ArticleBlockModel block, Map<String, String> headers)
      onZoomImage;
  final void Function(ArticleBlockModel block) onUploadAndHighlightImage;
  final void Function(ArticleBlockModel block)? onAnnotateTable;
  final void Function(double seconds)? onSeekVideoTimestamp;

  const _AstBlockRenderer({
    super.key,
    required this.block,
    this.blockIndex,
    this.anchorMap,
    required this.highlights,
    this.uploadingImageSrcs = const {},
    required this.sourceUrl,
    required this.palette,
    required this.settings,
    required this.onTapExistingHighlight,
    required this.onZoomImage,
    required this.onUploadAndHighlightImage,
    this.onAnnotateTable,
    this.onSeekVideoTimestamp,
  });

  static final RegExp _inlineTimecodeRegex = RegExp(
    r'(\[|\()?\b(?:(\d{1,2}):)?(\d{1,2}):([0-5]\d)\b(\]|\))?',
  );

  static double? _parseLinkTimestampSeconds(String href) {
    final uri = Uri.tryParse(href);
    if (uri == null) return null;
    final rawT = uri.queryParameters['t'] ?? uri.queryParameters['start'];
    if (rawT == null || rawT.isEmpty) return null;
    final direct = double.tryParse(rawT.replaceAll('s', ''));
    if (direct != null && direct >= 0) return direct;
    final hms = RegExp(r'(?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s?)')
        .firstMatch(rawT.toLowerCase());
    if (hms != null) {
      final h = int.tryParse(hms.group(1) ?? '0') ?? 0;
      final m = int.tryParse(hms.group(2) ?? '0') ?? 0;
      final s = int.tryParse(hms.group(3) ?? '0') ?? 0;
      final total = h * 3600 + m * 60 + s;
      if (total > 0 || rawT.startsWith('0')) return total.toDouble();
    }
    return null;
  }

  void _appendPlainOrTimestampSpans(
    List<InlineSpan> target,
    String text,
    TextStyle style,
  ) {
    final seekCb = onSeekVideoTimestamp;
    if (seekCb == null || text.length < 4 || !text.contains(':')) {
      target.add(TextSpan(text: text, style: style));
      return;
    }
    int cursor = 0;
    for (final m in _inlineTimecodeRegex.allMatches(text)) {
      if (m.start > cursor) {
        target.add(TextSpan(text: text.substring(cursor, m.start), style: style));
      }
      final hrs = int.tryParse(m.group(2) ?? '0') ?? 0;
      final mins = int.tryParse(m.group(3) ?? '0') ?? 0;
      final secs = int.tryParse(m.group(4) ?? '0') ?? 0;
      final totalSecs = (hrs * 3600 + mins * 60 + secs).toDouble();
      final matchedStr = m.group(0)!;
      target.add(
        TextSpan(
          text: matchedStr,
          style: style.copyWith(
            color: palette.accent,
            fontWeight: FontWeight.w700,
            decoration: TextDecoration.underline,
            decorationColor: palette.accent.withValues(alpha: 0.45),
          ),
          recognizer: TapGestureRecognizer()..onTap = () => seekCb(totalSecs),
        ),
      );
      cursor = m.end;
    }
    if (cursor < text.length) {
      target.add(TextSpan(text: text.substring(cursor), style: style));
    }
  }

  static Map<String, String> buildRefererHeaders(
    String imgUrl,
    String? articleSourceUrl,
  ) {
    final lower = imgUrl.toLowerCase();
    if (lower.contains('qpic.cn') || lower.contains('qq.com')) {
      return const {
        'Referer': 'https://mp.weixin.qq.com/',
        'User-Agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)',
      };
    }
    if (lower.contains('zhimg.com') || lower.contains('zhihu.com')) {
      return const {
        'Referer': 'https://www.zhihu.com/',
        'User-Agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)',
      };
    }
    if (lower.contains('hdslb.com') || lower.contains('bilibili.com')) {
      return const {
        'Referer': 'https://www.bilibili.com/',
        'User-Agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)',
      };
    }
    if (articleSourceUrl != null && articleSourceUrl.startsWith('http')) {
      final uri = Uri.tryParse(articleSourceUrl);
      if (uri != null && uri.host.isNotEmpty) {
        return {
          'Referer': '${uri.scheme}://${uri.host}/',
          'User-Agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)',
        };
      }
    }
    return const {};
  }

  List<({int start, int end, HighlightItem hl})> _overlappingHighlights() {
    if (anchorMap != null) {
      return anchorMap!.rangesOverlappingBlock(block);
    }
    if (highlights.isEmpty) return const [];
    final out = <({int start, int end, HighlightItem hl})>[];
    for (final hl in highlights) {
      if (hl.text.trim().isNotEmpty && block.text.isNotEmpty) {
        final localIdx = block.text.indexOf(hl.text.trim());
        if (localIdx >= 0) {
          final absStart = block.charStart + localIdx;
          out.add((
            start: absStart,
            end: absStart + hl.text.trim().length,
            hl: hl,
          ));
          continue;
        }
      }
      final s = hl.locationStart;
      final e = hl.locationEnd;
      if (s != null && e != null && e > s) {
        if (s < block.charEnd && e > block.charStart) {
          out.add((start: s, end: e, hl: hl));
        }
      }
    }
    return out;
  }

  InlineSpan _buildStyledRichSpans(TextStyle baseStyle) {
    final overlaps = _overlappingHighlights();
    final spans = block.spans.isNotEmpty
        ? block.spans
        : [
            InlineSpanModel(
              text: block.text,
              bold: false,
              italic: false,
              code: false,
              math: false,
              charStart: block.charStart,
              charEnd: block.charStart + block.text.length,
            ),
          ];

    final inlineChildren = <InlineSpan>[];

    for (final sp in spans) {
      if (sp.text.isEmpty) continue;

      if (sp.math) {
        inlineChildren.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Math.tex(
                sp.text,
                mathStyle: MathStyle.text,
                textStyle: baseStyle.copyWith(
                  fontSize: (baseStyle.fontSize ?? 17) * 1.02,
                  color: palette.textPrimary,
                ),
                onErrorFallback: (err) => Text(
                  sp.text,
                  style: baseStyle.copyWith(
                    fontFamily: 'monospace',
                    color: palette.accent,
                  ),
                ),
              ),
            ),
          ),
        );
        continue;
      }

      TextStyle spanStyle = baseStyle.copyWith(
        fontWeight: sp.bold ? FontWeight.w700 : baseStyle.fontWeight,
        fontStyle: sp.italic ? FontStyle.italic : baseStyle.fontStyle,
      );

      if (sp.code) {
        spanStyle = spanStyle.copyWith(
          fontFamily: Platform.isIOS || Platform.isMacOS ? 'Menlo' : 'monospace',
          fontSize: (baseStyle.fontSize ?? 17) * 0.88,
          backgroundColor: palette.surfaceElevated,
          color: palette.accent,
        );
      }

      if (sp.link != null && sp.link!.isNotEmpty) {
        spanStyle = spanStyle.copyWith(
          color: palette.accent,
          decoration: TextDecoration.underline,
          decorationColor: palette.accent.withValues(alpha: 0.5),
        );
      }

      final spanLen = sp.text.length;
      final spanStart = sp.charStart;
      final spanEnd = spanStart + spanLen;

      // Filter highlights intersecting `[spanStart, spanEnd)`
      final matching = overlaps
          .where((o) => o.start < spanEnd && o.end > spanStart)
          .toList();

      if (matching.isEmpty) {
        if (sp.link != null && sp.link!.isNotEmpty) {
          final linkStr = sp.link!;
          final linkTime = onSeekVideoTimestamp != null
              ? _parseLinkTimestampSeconds(linkStr)
              : null;
          inlineChildren.add(
            TextSpan(
              text: sp.text,
              style: spanStyle,
              recognizer: TapGestureRecognizer()
                ..onTap = () {
                  if (linkTime != null && onSeekVideoTimestamp != null) {
                    onSeekVideoTimestamp!(linkTime);
                    return;
                  }
                  final uri = Uri.tryParse(linkStr);
                  if (uri != null) {
                    launchUrl(uri, mode: LaunchMode.externalApplication);
                  }
                },
            ),
          );
        } else {
          _appendPlainOrTimestampSpans(inlineChildren, sp.text, spanStyle);
        }
        continue;
      }

      // Slice span text along highlight boundaries for crisp background highlight painting!
      final cutPoints = <int>{0, spanLen};
      for (final m in matching) {
        cutPoints.add((m.start - spanStart).clamp(0, spanLen));
        cutPoints.add((m.end - spanStart).clamp(0, spanLen));
      }
      final sortedCuts = cutPoints.toList()..sort();

      for (var i = 0; i + 1 < sortedCuts.length; i++) {
        final localA = sortedCuts[i];
        final localB = sortedCuts[i + 1];
        if (localB <= localA) continue;
        final subText = sp.text.substring(localA, localB);
        final absMid = spanStart + localA;

        HighlightItem? activeHl;
        for (final m in matching) {
          if (m.start <= absMid && m.end > absMid) {
            activeHl = m.hl;
            break;
          }
        }

        if (activeHl != null) {
          final capturedHl = activeHl;
          int leadingIndentLen = 0;
          if (absMid == block.charStart) {
            while (leadingIndentLen < subText.length &&
                DocumentHighlightAnchorMap.isUnicodeWhitespaceCodeUnit(
                  subText.codeUnitAt(leadingIndentLen),
                )) {
              leadingIndentLen++;
            }
          }
          if (leadingIndentLen > 0 && leadingIndentLen < subText.length) {
            inlineChildren.add(
              TextSpan(
                text: subText.substring(0, leadingIndentLen),
                style: spanStyle,
              ),
            );
            inlineChildren.add(
              TextSpan(
                text: subText.substring(leadingIndentLen),
                style: spanStyle.copyWith(
                  backgroundColor: palette.highlightBg(capturedHl.color),
                ),
                recognizer: TapGestureRecognizer()
                  ..onTap = () => onTapExistingHighlight(capturedHl),
              ),
            );
          } else {
            inlineChildren.add(
              TextSpan(
                text: subText,
                style: spanStyle.copyWith(
                  backgroundColor: palette.highlightBg(capturedHl.color),
                ),
                recognizer: TapGestureRecognizer()
                  ..onTap = () => onTapExistingHighlight(capturedHl),
              ),
            );
          }
        } else {
          _appendPlainOrTimestampSpans(inlineChildren, subText, spanStyle);
        }
      }
    }

    return TextSpan(children: inlineChildren);
  }

  @override
  Widget build(BuildContext context) {
    final baseStyle = _resolveBodyTextStyle(palette, settings);

    switch (block.kind) {
      case 'heading':
        final scale = switch (block.level) {
          1 => 1.52,
          2 => 1.32,
          3 => 1.18,
          _ => 1.06,
        };
        final headingStyle = baseStyle.copyWith(
          fontSize: settings.fontSize * scale,
          height: 1.35,
          fontWeight: FontWeight.w800,
          letterSpacing: -0.3,
        );
        return Padding(
          padding: EdgeInsets.only(top: block.level <= 2 ? 14 : 8, bottom: 2),
          child: Text.rich(_buildStyledRichSpans(headingStyle)),
        );

      case 'blockquote':
        return Container(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          decoration: BoxDecoration(
            color: palette.surfaceElevated.withValues(alpha: 0.65),
            borderRadius: const BorderRadius.only(
              topRight: Radius.circular(8),
              bottomRight: Radius.circular(8),
            ),
            border: Border(
              left: BorderSide(color: palette.accent, width: 3.5),
            ),
          ),
          child: Text.rich(
            _buildStyledRichSpans(
              baseStyle.copyWith(
                color: palette.textSecondary,
                fontStyle: FontStyle.italic,
              ),
            ),
          ),
        );

      case 'list_item':
        final bulletLabel = block.ordered ? '${block.listIndex}.' : '•';
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 26,
              child: Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Text(
                  bulletLabel,
                  style: baseStyle.copyWith(
                    fontWeight: FontWeight.w700,
                    color: palette.accent,
                  ),
                ),
              ),
            ),
            Expanded(
              child: Text.rich(_buildStyledRichSpans(baseStyle)),
            ),
          ],
        );

      case 'code_block':
        return _CodeBlockCard(
          code: block.code.isNotEmpty ? block.code : block.text,
          language: block.language,
          palette: palette,
          fontSize: (settings.fontSize * 0.86).clamp(12.5, 18.0),
        );

      case 'math_block':
        final latex = block.latex.isNotEmpty ? block.latex : block.text;
        return Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          decoration: BoxDecoration(
            color: palette.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: palette.border),
          ),
          alignment: Alignment.center,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Math.tex(
              latex,
              mathStyle: MathStyle.display,
              textStyle: TextStyle(
                fontSize: settings.fontSize * 1.12,
                color: palette.textPrimary,
              ),
              onErrorFallback: (err) => Text(
                latex,
                style: baseStyle.copyWith(fontFamily: 'monospace'),
              ),
            ),
          ),
        );

      case 'table':
        final matchedTableHl = anchorMap != null
            ? anchorMap!.highlightForTableBlock(blockIndex, block, highlights)
            : DocumentHighlightAnchorMap.matchStandaloneTableBlock(
                block,
                highlights,
              );
        return _AstTableWidget(
          block: block,
          headers: block.headers,
          rows: block.rows,
          palette: palette,
          fontSize: (settings.fontSize * 0.88).clamp(12.5, 17.0),
          activeHighlight: matchedTableHl,
          onAnnotateTable:
              onAnnotateTable != null ? () => onAnnotateTable!(block) : null,
          onTapHighlightBadge: matchedTableHl != null
              ? () => onTapExistingHighlight(matchedTableHl)
              : null,
        );

      case 'divider':
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 14),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(width: 48, height: 1, color: palette.border),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  '✦',
                  style: TextStyle(fontSize: 11, color: palette.textMuted),
                ),
              ),
              Container(width: 48, height: 1, color: palette.border),
            ],
          ),
        );

      case 'image':
        if (block.src.trim().isEmpty) return const SizedBox.shrink();
        final headers = buildRefererHeaders(block.src, sourceUrl);
        final matchedImageHl = anchorMap != null
            ? anchorMap!.highlightForImageBlock(blockIndex, block, highlights)
            : DocumentHighlightAnchorMap.matchStandaloneImageBlock(
                block,
                highlights,
              );
        return _AstImageCard(
          block: block,
          headers: headers,
          palette: palette,
          activeHighlight: matchedImageHl,
          isUploading: uploadingImageSrcs.contains(block.src),
          onZoom: () => onZoomImage(block, headers),
          onUploadAndHighlight: () => onUploadAndHighlightImage(block),
          onTapHighlightBadge: matchedImageHl != null
              ? () => onTapExistingHighlight(matchedImageHl)
              : null,
        );

      case 'paragraph':
      default:
        return Text.rich(_buildStyledRichSpans(baseStyle));
    }
  }
}

class _CodeBlockCard extends StatefulWidget {
  final String code;
  final String? language;
  final ReaderPalette palette;
  final double fontSize;

  const _CodeBlockCard({
    required this.code,
    required this.language,
    required this.palette,
    required this.fontSize,
  });

  @override
  State<_CodeBlockCard> createState() => _CodeBlockCardState();
}

class _CodeBlockCardState extends State<_CodeBlockCard> {
  bool _copied = false;

  void _copyCode() {
    Clipboard.setData(ClipboardData(text: widget.code));
    setState(() => _copied = true);
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final bg = palette.isDark
        ? const Color(0xFF141419)
        : const Color(0xFF1E1E24);

    return Container(
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: palette.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            color: Colors.white.withValues(alpha: 0.05),
            child: Row(
              children: [
                Text(
                  (widget.language?.trim().isNotEmpty == true)
                      ? widget.language!.trim()
                      : 'code',
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontFamily: 'monospace',
                    color: Color(0xFFA1A1AA),
                  ),
                ),
                const Spacer(),
                InkWell(
                  onTap: _copyCode,
                  borderRadius: BorderRadius.circular(5),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _copied ? LucideIcons.check : LucideIcons.copy,
                          size: 12,
                          color: _copied
                              ? const Color(0xFF34D399)
                              : const Color(0xFFD4D4D8),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          _copied ? '已复制' : '复制代码',
                          style: TextStyle(
                            fontSize: 11,
                            color: _copied
                                ? const Color(0xFF34D399)
                                : const Color(0xFFD4D4D8),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(14),
            child: Text(
              widget.code,
              style: TextStyle(
                fontSize: widget.fontSize,
                height: 1.55,
                fontFamily:
                    Platform.isIOS || Platform.isMacOS ? 'Menlo' : 'monospace',
                color: const Color(0xFFF4F4F6),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AstTableWidget extends StatelessWidget {
  final ArticleBlockModel? block;
  final List<String> headers;
  final List<List<String>> rows;
  final ReaderPalette palette;
  final double fontSize;
  final HighlightItem? activeHighlight;
  final VoidCallback? onAnnotateTable;
  final VoidCallback? onTapHighlightBadge;

  const _AstTableWidget({
    this.block,
    required this.headers,
    required this.rows,
    required this.palette,
    required this.fontSize,
    this.activeHighlight,
    this.onAnnotateTable,
    this.onTapHighlightBadge,
  });

  Color _resolveHighlightBorderColor(String colorName) {
    return switch (colorName) {
      'green' => const Color(0xFF10B981),
      'blue' => const Color(0xFF3B82F6),
      'purple' => const Color(0xFFA855F7),
      'red' || 'pink' => const Color(0xFFF43F5E),
      'orange' => const Color(0xFFF97316),
      _ => const Color(0xFFEAB308),
    };
  }

  @override
  Widget build(BuildContext context) {
    final colCount = math.max(
      headers.length,
      rows.fold<int>(0, (prev, r) => math.max(prev, r.length)),
    );
    if (colCount == 0) return const SizedBox.shrink();

    final effectiveBlock = block ??
        ArticleBlockModel(
          kind: 'table',
          headers: headers,
          rows: rows,
        );
    final tableMd = DocumentHighlightAnchorMap.tableMarkdown(effectiveBlock);
    final hl = activeHighlight;
    final hlBorderCol =
        hl != null ? _resolveHighlightBorderColor(hl.color) : null;
    final isMixedHighlight = hl != null &&
        (DocumentHighlightAnchorMap.trimAllUnicodeWhitespace(
              DocumentHighlightAnchorMap.stripMarkdownTables(hl.text)
                  .replaceAll(DocumentHighlightAnchorMap._mdImageRe, ''),
            ).isNotEmpty ||
            hl.text.contains('!['));
    final totalRows = rows.length + (headers.isNotEmpty ? 1 : 0);

    return _SelectableImageSurface(
      key: ValueKey('selectable_tbl_${effectiveBlock.charStart}_${tableMd.hashCode}'),
      markdownPayload: '\n$tableMd\n',
      selectionBadgeLabel: '✓ 已选中表格',
      selectionBorderRadius: 11.0,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: hlBorderCol != null ? const EdgeInsets.all(2.5) : EdgeInsets.zero,
        decoration: hlBorderCol != null
            ? BoxDecoration(
                color: hlBorderCol.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(13),
                border: Border.all(color: hlBorderCol, width: 2.2),
              )
            : null,
        child: Container(
          decoration: BoxDecoration(
            color: palette.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: hlBorderCol != null
                  ? hlBorderCol.withValues(alpha: 0.35)
                  : palette.border,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Table(
                  defaultColumnWidth: const IntrinsicColumnWidth(),
                  border: TableBorder.symmetric(
                    inside: BorderSide(color: palette.border, width: 0.8),
                  ),
                  children: [
                    if (headers.isNotEmpty)
                      TableRow(
                        decoration:
                            BoxDecoration(color: palette.surfaceElevated),
                        children: List.generate(colCount, (c) {
                          final text = c < headers.length ? headers[c] : '';
                          return Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 9,
                            ),
                            child: Text(
                              text,
                              style: TextStyle(
                                fontSize: fontSize,
                                fontWeight: FontWeight.w700,
                                color: palette.textPrimary,
                              ),
                            ),
                          );
                        }),
                      ),
                    ...rows.asMap().entries.map((entry) {
                      final rIdx = entry.key;
                      final row = entry.value;
                      return TableRow(
                        decoration: BoxDecoration(
                          color: rIdx.isOdd
                              ? palette.surfaceElevated.withValues(alpha: 0.32)
                              : palette.surface,
                        ),
                        children: List.generate(colCount, (c) {
                          final text = c < row.length ? row[c] : '';
                          return Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            child: Text(
                              text,
                              style: TextStyle(
                                fontSize: fontSize,
                                color: palette.textPrimary,
                              ),
                            ),
                          );
                        }),
                      );
                    }),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: palette.surfaceElevated.withValues(alpha: 0.48),
                  border: Border(
                    top: BorderSide(color: palette.border, width: 0.8),
                  ),
                ),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (hl != null && hlBorderCol != null)
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: onTapHighlightBadge,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: hlBorderCol,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                isMixedHighlight
                                    ? LucideIcons.layers
                                    : LucideIcons.check,
                                size: 11.5,
                                color: Colors.white,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                isMixedHighlight
                                    ? '表格融合已高亮 · 查看批注'
                                    : '已摘录表格 · 查看批注',
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                ),
                              ),
                            ],
                          ),
                        ),
                      )
                    else
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            LucideIcons.table2,
                            size: 12,
                            color: palette.textMuted,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            '表格 · $totalRows 行 · 长按或拖拽可选整表',
                            style: TextStyle(
                              fontSize: 11,
                              color: palette.textMuted,
                            ),
                          ),
                        ],
                      ),
                    if (onAnnotateTable != null)
                      GestureDetector(
                        key: ValueKey(
                          'annotate_table_btn_${effectiveBlock.charStart}',
                        ),
                        behavior: HitTestBehavior.opaque,
                        onTap: onAnnotateTable,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: palette.accentSoft,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: palette.accent.withValues(alpha: 0.32),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                LucideIcons.highlighter,
                                size: 11.5,
                                color: palette.accent,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                hl != null ? '再次标注整表' : '标注整表',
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
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AstImageCard extends StatelessWidget {
  final ArticleBlockModel block;
  final Map<String, String> headers;
  final ReaderPalette palette;
  final HighlightItem? activeHighlight;
  final bool isUploading;
  final VoidCallback onZoom;
  final VoidCallback onUploadAndHighlight;
  final VoidCallback? onTapHighlightBadge;

  const _AstImageCard({
    required this.block,
    required this.headers,
    required this.palette,
    this.activeHighlight,
    this.isUploading = false,
    required this.onZoom,
    required this.onUploadAndHighlight,
    this.onTapHighlightBadge,
  });

  Color _resolveHighlightBorderColor(String colorName) {
    return switch (colorName) {
      'green' => const Color(0xFF10B981),
      'blue' => const Color(0xFF3B82F6),
      'purple' => const Color(0xFFA855F7),
      'red' || 'pink' => const Color(0xFFF43F5E),
      'orange' => const Color(0xFFF97316),
      _ => const Color(0xFFEAB308),
    };
  }

  @override
  Widget build(BuildContext context) {
    final hl = activeHighlight;
    final hlBorderCol =
        hl != null ? _resolveHighlightBorderColor(hl.color) : null;
    final isMixedHighlight = hl != null &&
        DocumentHighlightAnchorMap.trimAllUnicodeWhitespace(
          hl.text.replaceAll(DocumentHighlightAnchorMap._mdImageRe, ''),
        ).isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        _SelectableImageSurface(
          key: ValueKey('selectable_img_${block.charStart}_${block.src}'),
          markdownPayload: '\n${DocumentHighlightAnchorMap._imageMarkdown(block)}\n',
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            padding: hlBorderCol != null
                ? const EdgeInsets.all(3)
                : EdgeInsets.zero,
            decoration: hlBorderCol != null
                ? BoxDecoration(
                    color: hlBorderCol.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: hlBorderCol, width: 2.4),
                  )
                : null,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(11),
              child: Stack(
                children: [
                  GestureDetector(
                    onTap: onZoom,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 540),
                      child: CachedNetworkImage(
                        imageUrl: block.src,
                        httpHeaders: headers,
                        fit: BoxFit.contain,
                        placeholder: (_, __) => Container(
                          height: 180,
                          width: double.infinity,
                          color: palette.surfaceElevated,
                          alignment: Alignment.center,
                          child: SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: palette.accent,
                            ),
                          ),
                        ),
                        errorWidget: (_, __, ___) => Container(
                          height: 110,
                          width: double.infinity,
                          padding: const EdgeInsets.all(16),
                          color: palette.surfaceElevated,
                          alignment: Alignment.center,
                          child: Text(
                            '图片加载失败：${block.alt.isNotEmpty ? block.alt : block.src}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: palette.textMuted,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (hl != null && hlBorderCol != null)
                    Positioned(
                      left: 10,
                      top: 10,
                      child: SelectionContainer.disabled(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: onTapHighlightBadge,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: hlBorderCol,
                              borderRadius: BorderRadius.circular(999),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.28),
                                  blurRadius: 8,
                                  offset: const Offset(0, 2),
                                ),
                              ],
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  isMixedHighlight
                                      ? LucideIcons.layers
                                      : LucideIcons.check,
                                  size: 12,
                                  color: Colors.white,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  isMixedHighlight
                                      ? '图文融合已高亮 · 查看批注'
                                      : '已摘录 · 查看批注',
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.white,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  Positioned(
                    left: 10,
                    right: 12,
                    bottom: 10,
                    child: SelectionContainer.disabled(
                      child: Align(
                        alignment: Alignment.bottomRight,
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            _ImageActionPill(
                              icon: LucideIcons.zoomIn,
                              label: '放大',
                              onTap: onZoom,
                            ),
                            _ImageActionPill(
                              icon: LucideIcons.cloudUpload,
                              label: isUploading
                                  ? '正在上传图床...'
                                  : (hl != null ? '再次上传摘录' : '上传图床并摘录'),
                              isBusy: isUploading,
                              onTap: onUploadAndHighlight,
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
        ),
        if (block.alt.trim().isNotEmpty) ...[
          const SizedBox(height: 6),
          SelectionContainer.disabled(
            child: Text(
              block.alt.trim(),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12.5,
                color: palette.textMuted,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// First-class `SelectionArea` selectable adapter for article & AI-blog images:
/// - Participates directly in mouse drag, mobile touch selection handles, long-press, and keyboard selection
/// - Paints the SAME translucent selection color as selected text (`DefaultSelectionStyle`) over the whole
///   image + a 3px selection-color frame + a `✓ 已选中图片` chip, live while dragging (before release!)
/// - Counts as selected only once the drag edge crosses the image's vertical midline (or fully spans it,
///   or the drag began inside the image), so brushing the top edge never drags an image in by accident
/// - Emits clean `\n![alt](src)\n` Markdown into `SelectedContent` so `图+文`, `文+图`, `文+图+文`, and `Cmd+C` work natively!
class _SelectableImageSurface extends StatelessWidget {
  final String markdownPayload;
  final String selectionBadgeLabel;
  final double selectionBorderRadius;
  final Widget child;

  const _SelectableImageSurface({
    super.key,
    required this.markdownPayload,
    this.selectionBadgeLabel = '✓ 已选中图片',
    this.selectionBorderRadius = 12.0,
    required this.child,
  });

  /// Resolves the exact color the surrounding `SelectionArea` uses to paint selected text.
  static Color resolveTextSelectionColor(BuildContext context) {
    final fromStyle = DefaultSelectionStyle.of(context).selectionColor;
    if (fromStyle != null) return fromStyle;
    final theme = Theme.of(context);
    return theme.textSelectionTheme.selectionColor ??
        theme.colorScheme.primary.withValues(alpha: 0.40);
  }

  @override
  Widget build(BuildContext context) {
    final outerRegistrar = SelectionContainer.maybeOf(context);
    return _SelectableImageRenderObjectWidget(
      markdownPayload: markdownPayload,
      selectionBadgeLabel: selectionBadgeLabel,
      selectionBorderRadius: selectionBorderRadius,
      selectionColor: resolveTextSelectionColor(context),
      registrar: outerRegistrar,
      child: SelectionContainer.disabled(child: child),
    );
  }
}

class _SelectableImageRenderObjectWidget extends SingleChildRenderObjectWidget {
  final String markdownPayload;
  final String selectionBadgeLabel;
  final double selectionBorderRadius;
  final Color selectionColor;
  final SelectionRegistrar? registrar;

  const _SelectableImageRenderObjectWidget({
    required this.markdownPayload,
    required this.selectionBadgeLabel,
    required this.selectionBorderRadius,
    required this.selectionColor,
    required this.registrar,
    required Widget super.child,
  });

  @override
  RenderObject createRenderObject(BuildContext context) {
    return _RenderSelectableImageBlock(
      markdownPayload: markdownPayload,
      selectionBadgeLabel: selectionBadgeLabel,
      selectionBorderRadius: selectionBorderRadius,
      selectionColor: selectionColor,
      registrar: registrar,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderSelectableImageBlock renderObject,
  ) {
    renderObject
      ..markdownPayload = markdownPayload
      ..selectionBadgeLabel = selectionBadgeLabel
      ..selectionBorderRadius = selectionBorderRadius
      ..selectionColor = selectionColor
      ..registrar = registrar;
  }
}

class _RenderSelectableImageBlock extends RenderProxyBox
    with Selectable, SelectionRegistrant {
  _RenderSelectableImageBlock({
    required String markdownPayload,
    required String selectionBadgeLabel,
    required double selectionBorderRadius,
    required Color selectionColor,
    required SelectionRegistrar? registrar,
  })  : _markdownPayload = markdownPayload,
        _selectionBadgeLabel = selectionBadgeLabel,
        _selectionBorderRadius = selectionBorderRadius,
        _selectionColor = selectionColor,
        _geometry = ValueNotifier<SelectionGeometry>(_noSelection) {
    this.registrar = registrar;
    _geometry.addListener(markNeedsPaint);
  }

  static const SelectionGeometry _noSelection = SelectionGeometry(
    status: SelectionStatus.none,
    hasContent: true,
  );

  final ValueNotifier<SelectionGeometry> _geometry;

  String _markdownPayload;
  String get markdownPayload => _markdownPayload;
  set markdownPayload(String value) {
    if (_markdownPayload == value) return;
    _markdownPayload = value;
  }

  String _selectionBadgeLabel;
  String get selectionBadgeLabel => _selectionBadgeLabel;
  set selectionBadgeLabel(String value) {
    if (_selectionBadgeLabel == value) return;
    _selectionBadgeLabel = value;
    if (_geometry.value.hasSelection) {
      markNeedsPaint();
    }
  }

  double _selectionBorderRadius;
  double get selectionBorderRadius => _selectionBorderRadius;
  set selectionBorderRadius(double value) {
    if (_selectionBorderRadius == value) return;
    _selectionBorderRadius = value;
    if (_geometry.value.hasSelection) {
      markNeedsPaint();
    }
  }

  Color _selectionColor;
  Color get selectionColor => _selectionColor;
  set selectionColor(Color value) {
    if (_selectionColor == value) return;
    _selectionColor = value;
    if (_geometry.value.hasSelection) {
      markNeedsPaint();
    }
  }

  @override
  void addListener(VoidCallback listener) => _geometry.addListener(listener);

  @override
  void removeListener(VoidCallback listener) =>
      _geometry.removeListener(listener);

  @override
  SelectionGeometry get value => _geometry.value;

  @override
  List<Rect> get boundingBoxes => <Rect>[paintBounds];

  Offset? _start;
  Offset? _end;

  /// Whether the selection anchor (drag origin) lies inside this image.
  bool _anchorInside = false;

  Rect _highlightRect() => Rect.fromLTWH(0, 0, size.width, size.height);

  /// Whole-image selection rule (images can't be half-selected like text):
  /// - drag began inside the image -> selected as soon as it moves > 2px
  /// - otherwise the selected vertical span must cross the image's vertical midline
  ///   (fully spanning text-above -> text-below always qualifies)
  bool _spanSelectsImage(Rect boxRect) {
    final s = _start!;
    final e = _end!;
    final dragDistance = (s - e).distance;
    if (dragDistance <= 2.0) return false;
    if (_anchorInside) return true;
    final topY = math.min(s.dy, e.dy);
    final bottomY = math.max(s.dy, e.dy);
    final midY = boxRect.center.dy;
    return topY <= midY && bottomY >= midY;
  }

  void _updateGeometry() {
    if (_start == null || _end == null || !hasSize) {
      _geometry.value = _noSelection;
      return;
    }
    final boxRect = _highlightRect();
    if (!_spanSelectsImage(boxRect)) {
      _geometry.value = _noSelection;
      return;
    }

    final firstPoint = SelectionPoint(
      localPosition: boxRect.topLeft + Offset(0, math.min(24.0, boxRect.height)),
      lineHeight: math.min(28.0, boxRect.height),
      handleType: TextSelectionHandleType.left,
    );
    final secondPoint = SelectionPoint(
      localPosition: boxRect.bottomRight,
      lineHeight: math.min(28.0, boxRect.height),
      handleType: TextSelectionHandleType.right,
    );
    final bool isReversed;
    if (_start!.dy > _end!.dy) {
      isReversed = true;
    } else if (_start!.dy < _end!.dy) {
      isReversed = false;
    } else {
      isReversed = _start!.dx > _end!.dx;
    }

    _geometry.value = SelectionGeometry(
      status: SelectionStatus.uncollapsed,
      hasContent: true,
      startSelectionPoint: isReversed ? secondPoint : firstPoint,
      endSelectionPoint: isReversed ? firstPoint : secondPoint,
      selectionRects: <Rect>[boxRect],
    );
  }

  @override
  SelectionResult dispatchSelectionEvent(SelectionEvent event) {
    if (!hasSize) return SelectionResult.none;
    var result = SelectionResult.none;
    final boxRect = _highlightRect();

    switch (event.type) {
      case SelectionEventType.startEdgeUpdate:
      case SelectionEventType.endEdgeUpdate:
        final edgeEvt = event as SelectionEdgeUpdateEvent;
        final point = globalToLocal(edgeEvt.globalPosition);
        final adjusted = SelectionUtils.adjustDragOffset(boxRect, point);
        if (event.type == SelectionEventType.startEdgeUpdate) {
          _start = adjusted;
          _anchorInside = boxRect.deflate(1.0).contains(point);
        } else {
          _end = adjusted;
        }
        result = SelectionUtils.getResultBasedOnRect(boxRect, point);
      case SelectionEventType.clear:
        _start = null;
        _end = null;
        _anchorInside = false;
      case SelectionEventType.selectAll:
        _start = boxRect.topLeft;
        _end = boxRect.bottomRight;
        _anchorInside = false;
      case SelectionEventType.selectWord:
      case SelectionEventType.selectParagraph:
        final globalPos = event is SelectWordSelectionEvent
            ? event.globalPosition
            : (event as SelectParagraphSelectionEvent).globalPosition;
        final localPos = globalToLocal(globalPos);
        if (boxRect.contains(localPos)) {
          _start = boxRect.topLeft;
          _end = boxRect.bottomRight;
          _anchorInside = true;
          result = SelectionResult.end;
        }
      case SelectionEventType.granularlyExtendSelection:
        result = SelectionResult.end;
        final ext = event as GranularlyExtendSelectionEvent;
        if (_start == null || _end == null) {
          _start = _end = ext.forward ? boxRect.topLeft : boxRect.bottomRight;
        }
        final nextOff = ext.forward ? boxRect.bottomRight : boxRect.topLeft;
        if (ext.isEnd) {
          if (nextOff == _end) {
            result =
                ext.forward ? SelectionResult.next : SelectionResult.previous;
          }
          _end = nextOff;
        } else {
          if (nextOff == _start) {
            result =
                ext.forward ? SelectionResult.next : SelectionResult.previous;
          }
          _start = nextOff;
        }
      case SelectionEventType.directionallyExtendSelection:
        result = SelectionResult.end;
        final dirEvt = event as DirectionallyExtendSelectionEvent;
        final localDx = globalToLocal(Offset(dirEvt.dx, 0)).dx;
        final Offset nextOff;
        final bool forward;
        switch (dirEvt.direction) {
          case SelectionExtendDirection.backward:
          case SelectionExtendDirection.previousLine:
            forward = false;
            if (_start == null || _end == null) {
              _start = _end = boxRect.bottomRight;
            }
            nextOff = (dirEvt.direction ==
                        SelectionExtendDirection.previousLine ||
                    localDx < 0)
                ? boxRect.topLeft
                : boxRect.bottomRight;
          case SelectionExtendDirection.nextLine:
          case SelectionExtendDirection.forward:
            forward = true;
            if (_start == null || _end == null) {
              _start = _end = boxRect.topLeft;
            }
            nextOff =
                (dirEvt.direction == SelectionExtendDirection.nextLine ||
                        localDx > size.width)
                    ? boxRect.bottomRight
                    : boxRect.topLeft;
        }
        if (dirEvt.isEnd) {
          if (nextOff == _end) {
            result =
                forward ? SelectionResult.next : SelectionResult.previous;
          }
          _end = nextOff;
        } else {
          if (nextOff == _start) {
            result =
                forward ? SelectionResult.next : SelectionResult.previous;
          }
          _start = nextOff;
        }
    }
    _updateGeometry();
    return result;
  }

  @override
  SelectedContent? getSelectedContent() {
    return _geometry.value.hasSelection
        ? SelectedContent(plainText: _markdownPayload)
        : null;
  }

  LayerLink? _startHandle;
  LayerLink? _endHandle;

  @override
  void pushHandleLayers(LayerLink? startHandle, LayerLink? endHandle) {
    if (_startHandle == startHandle && _endHandle == endHandle) return;
    _startHandle = startHandle;
    _endHandle = endHandle;
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    if (!_geometry.value.hasSelection) return;

    final canvas = context.canvas;
    final rect = _highlightRect().shift(offset);
    final rrect =
        RRect.fromRectAndRadius(rect, Radius.circular(_selectionBorderRadius));

    // 1. Same translucent wash as selected text (DefaultSelectionStyle), over the WHOLE image.
    //    Guarantee visibility on busy photos even if the theme color is extremely faint.
    final washAlpha = _selectionColor.a.clamp(0.34, 0.55);
    final washPaint = Paint()
      ..style = PaintingStyle.fill
      ..color = _selectionColor.withValues(alpha: washAlpha);
    canvas.drawRRect(rrect, washPaint);

    // 2. Crisp 3px selection-color frame.
    final solid = _selectionColor.withValues(alpha: 1.0);
    final framePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.0
      ..color = solid;
    canvas.drawRRect(rrect.deflate(1.5), framePaint);

    // 3. Selection chip (`✓ 已选中图片` / `✓ 已选中表格`) at top-left.
    final onChip =
        ThemeData.estimateBrightnessForColor(solid) == Brightness.dark
            ? Colors.white
            : const Color(0xFF1F1A14);
    final labelPainter = TextPainter(
      text: TextSpan(
        text: _selectionBadgeLabel,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          color: onChip,
          height: 1.2,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    const chipPadH = 9.0;
    const chipPadV = 5.0;
    final chipW = labelPainter.width + chipPadH * 2;
    final chipH = labelPainter.height + chipPadV * 2;
    if (rect.width > chipW + 20 && rect.height > chipH + 20) {
      final chipRect = Rect.fromLTWH(
        rect.left + 10,
        rect.top + 10,
        chipW,
        chipH,
      );
      final chipRRect =
          RRect.fromRectAndRadius(chipRect, const Radius.circular(999));
      canvas.drawRRect(
        chipRRect.shift(const Offset(0, 1.5)),
        Paint()
          ..color = Colors.black.withValues(alpha: 0.22)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
      );
      canvas.drawRRect(chipRRect, Paint()..color = solid);
      labelPainter.paint(
        canvas,
        Offset(chipRect.left + chipPadH, chipRect.top + chipPadV),
      );
    }
    labelPainter.dispose();

    if (_startHandle != null && value.startSelectionPoint != null) {
      context.pushLayer(
        LeaderLayer(
          link: _startHandle!,
          offset: offset + value.startSelectionPoint!.localPosition,
        ),
        (_, __) {},
        Offset.zero,
      );
    }
    if (_endHandle != null && value.endSelectionPoint != null) {
      context.pushLayer(
        LeaderLayer(
          link: _endHandle!,
          offset: offset + value.endSelectionPoint!.localPosition,
        ),
        (_, __) {},
        Offset.zero,
      );
    }
  }

  @override
  void dispose() {
    _geometry.dispose();
    super.dispose();
  }
}

class _ImageActionPill extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool isBusy;
  final VoidCallback onTap;

  const _ImageActionPill({
    required this.icon,
    required this.label,
    this.isBusy = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: isBusy ? null : onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.74),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: Colors.white.withValues(alpha: 0.22),
            width: 0.85,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.25),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isBusy)
              const SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(
                  strokeWidth: 1.8,
                  color: Colors.white,
                ),
              )
            else
              Icon(icon, size: 12.5, color: Colors.white),
            const SizedBox(width: 5),
            Text(
              label,
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// =============================================================================
// ISOLATED LAZY WEBVIEW (`原网页视图`)
// =============================================================================
class _IsolatedOriginalWebView extends StatefulWidget {
  final String url;
  final ReaderPalette palette;

  const _IsolatedOriginalWebView({
    super.key,
    required this.url,
    required this.palette,
  });

  @override
  State<_IsolatedOriginalWebView> createState() =>
      _IsolatedOriginalWebViewState();
}

class _IsolatedOriginalWebViewState extends State<_IsolatedOriginalWebView> {
  WebViewController? _controller;
  String? _initError;
  int _loadProgress = 0;

  @override
  void initState() {
    super.initState();
    _initWebView();
  }

  void _initWebView() {
    if (widget.url.isEmpty || !widget.url.startsWith('http')) {
      _initError = '当前文档不包含有效的 HTTP 原始链接';
      return;
    }

    try {
      if (kIsWeb ||
          (!Platform.isIOS && !Platform.isAndroid && !Platform.isMacOS) ||
          WebViewPlatform.instance == null) {
        _initError = '当前桌面环境使用外部浏览器打开原网页更为流畅';
        return;
      }

      final ctrl = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setNavigationDelegate(
          NavigationDelegate(
            onProgress: (p) {
              if (mounted) setState(() => _loadProgress = p);
            },
          ),
        )
        ..loadRequest(Uri.parse(widget.url));
      _controller = ctrl;
    } catch (e) {
      _initError = e.toString();
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;

    if (_controller == null || _initError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.globe, size: 34, color: palette.accent),
              const SizedBox(height: 12),
              Text(
                _initError ?? '无法加载内嵌网页视图',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: palette.textPrimary,
                ),
              ),
              if (widget.url.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  widget.url,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: palette.textMuted),
                ),
                const SizedBox(height: 16),
                ShadButton(
                  onPressed: () {
                    final uri = Uri.tryParse(widget.url);
                    if (uri != null) {
                      launchUrl(uri, mode: LaunchMode.externalApplication);
                    }
                  },
                  icon: const Padding(
                    padding: EdgeInsets.only(right: 6),
                    child: Icon(LucideIcons.externalLink, size: 14),
                  ),
                  child: const Text('在系统默认浏览器中打开'),
                ),
              ],
            ],
          ),
        ),
      );
    }

    return Column(
      children: [
        if (_loadProgress > 0 && _loadProgress < 100)
          LinearProgressIndicator(
            value: _loadProgress / 100.0,
            minHeight: 2,
            backgroundColor: palette.border,
            valueColor: AlwaysStoppedAnimation<Color>(palette.accent),
          ),
        Expanded(child: WebViewWidget(controller: _controller!)),
      ],
    );
  }
}

// =============================================================================
// CUSTOM CONTEXT MENU, TYPOGRAPHY POPOVER & HELPER WIDGETS
// =============================================================================
/// Pure, testable velocity solver for smooth top/bottom viewport edge auto-scrolling
/// while dragging selection handles (start/end) or dragging a mouse/touch selection
/// across paragraphs.
class ReaderSelectionEdgeAutoScrollSolver {
  const ReaderSelectionEdgeAutoScrollSolver._();

  static const double minHotZonePx = 68.0;
  static const double maxHotZonePx = 116.0;
  static const double hotZoneViewportFraction = 0.16;
  static const double hardEdgeForcePx = 38.0;
  static const double intentMoveThresholdPx = 4.0;
  static const double reversalMoveThresholdPx = 10.0;
  static const double minSpeedPxPerSec = 105.0;
  static const double maxSpeedPxPerSec = 640.0;
  static const double overdragBoostPxPerSec = 240.0;

  /// Computes signed vertical scroll velocity in `px/s`
  /// (`> 0` scrolls down, `< 0` scrolls up, `0` stops auto-scrolling).
  static double computeVelocityPxPerSec({
    required Rect viewportGlobalRect,
    required double edgeGlobalY,
    double? pointerGlobalY,
    required double dragOriginY,
    required double dragMinY,
    required double dragMaxY,
    required double scrollPixels,
    required double minScrollExtent,
    required double maxScrollExtent,
  }) {
    final vpHeight = viewportGlobalRect.height;
    if (vpHeight <= 1.0) return 0.0;

    final hotZone = math.min(
      vpHeight * 0.35,
      (vpHeight * hotZoneViewportFraction).clamp(minHotZonePx, maxHotZonePx),
    );
    final vpTop = viewportGlobalRect.top;
    final vpBottom = viewportGlobalRect.bottom;

    // Combine Flutter's selection edge Y (shifted upward by handle geometry and half line-height)
    // with the actual finger/pointer Y so approaching either the top or bottom edge responds immediately.
    final effectiveTopY = pointerGlobalY != null
        ? math.min(edgeGlobalY, pointerGlobalY)
        : edgeGlobalY;
    final effectiveBottomY = pointerGlobalY != null
        ? math.max(edgeGlobalY, pointerGlobalY)
        : edgeGlobalY;

    final bottomZoneStart = vpBottom - hotZone;
    if (effectiveBottomY > bottomZoneStart &&
        scrollPixels < maxScrollExtent - 0.5) {
      final movedDown = (edgeGlobalY - dragOriginY >= intentMoveThresholdPx) ||
          (edgeGlobalY - dragMinY >= reversalMoveThresholdPx) ||
          (pointerGlobalY != null &&
              pointerGlobalY - dragOriginY >= intentMoveThresholdPx);
      final nearHardBottom = effectiveBottomY >= vpBottom - hardEdgeForcePx;
      if (movedDown || nearHardBottom) {
        final depth = (effectiveBottomY - bottomZoneStart) / hotZone;
        return _speedFromDepth(depth);
      }
    }

    final topZoneEnd = vpTop + hotZone;
    if (effectiveTopY < topZoneEnd && scrollPixels > minScrollExtent + 0.5) {
      final movedUp = (dragOriginY - edgeGlobalY >= intentMoveThresholdPx) ||
          (dragMaxY - edgeGlobalY >= reversalMoveThresholdPx) ||
          (pointerGlobalY != null &&
              dragOriginY - pointerGlobalY >= intentMoveThresholdPx);
      final nearHardTop = effectiveTopY <= vpTop + hardEdgeForcePx;
      if (movedUp || nearHardTop) {
        final depth = (topZoneEnd - effectiveTopY) / hotZone;
        return -_speedFromDepth(depth);
      }
    }

    return 0.0;
  }

  static double _speedFromDepth(double rawDepth) {
    if (rawDepth <= 0.0) return 0.0;
    final t = rawDepth.clamp(0.0, 1.0);
    final eased = t * t;
    var speed =
        minSpeedPxPerSec + (maxSpeedPxPerSec - minSpeedPxPerSec) * eased;
    if (rawDepth > 1.0) {
      final over = ((rawDepth - 1.0).clamp(0.0, 0.75)) / 0.75;
      speed += over * overdragBoostPxPerSec;
    }
    return speed;
  }
}

/// Wraps a scrollable subtree inside `SelectionArea` to provide generous, smooth
/// top & bottom edge auto-scrolling whenever the user drags a selection start/end
/// handle (or drags a mouse/touch selection) toward the top or bottom of the reader.
class _ReaderSelectionEdgeAutoScroll extends StatefulWidget {
  final ScrollController scrollController;
  final Widget child;

  const _ReaderSelectionEdgeAutoScroll({
    required this.scrollController,
    required this.child,
  });

  @override
  State<_ReaderSelectionEdgeAutoScroll> createState() =>
      _ReaderSelectionEdgeAutoScrollState();
}

class _ReaderSelectionEdgeAutoScrollState
    extends State<_ReaderSelectionEdgeAutoScroll> {
  final GlobalKey _viewportKey = GlobalKey();
  late final _EdgeAutoScrollSelectionDelegate _delegate;

  @override
  void initState() {
    super.initState();
    _delegate = _EdgeAutoScrollSelectionDelegate(
      scrollController: widget.scrollController,
      viewportKey: _viewportKey,
    );
    GestureBinding.instance.pointerRouter
        .addGlobalRoute(_handleGlobalPointerEvent);
  }

  @override
  void didUpdateWidget(covariant _ReaderSelectionEdgeAutoScroll oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scrollController != widget.scrollController) {
      _delegate.scrollController = widget.scrollController;
    }
  }

  void _handleGlobalPointerEvent(PointerEvent event) {
    _delegate.onGlobalPointerEvent(event);
  }

  @override
  void dispose() {
    GestureBinding.instance.pointerRouter
        .removeGlobalRoute(_handleGlobalPointerEvent);
    _delegate.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SelectionContainer(
      delegate: _delegate,
      child: KeyedSubtree(
        key: _viewportKey,
        child: widget.child,
      ),
    );
  }
}

class _EdgeAutoScrollSelectionDelegate
    extends MultiSelectableSelectionContainerDelegate {
  _EdgeAutoScrollSelectionDelegate({
    required this.scrollController,
    required this.viewportKey,
  });

  ScrollController scrollController;
  final GlobalKey viewportKey;

  final Map<int, Offset> _activePointers = <int, Offset>{};
  bool _hasSeenPointerEvent = false;
  SelectionEventType? _activeEdgeType;
  double? _dragOriginY;
  double? _dragMinY;
  double? _dragMaxY;
  Duration? _lastScrollFrameTs;

  void onGlobalPointerEvent(PointerEvent event) {
    if (event is PointerDownEvent) {
      _hasSeenPointerEvent = true;
      _activePointers[event.pointer] = event.position;
      _resetDragTracking();
    } else if (event is PointerMoveEvent) {
      if (_activePointers.containsKey(event.pointer)) {
        _activePointers[event.pointer] = event.position;
      }
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      _activePointers.remove(event.pointer);
      if (_activePointers.isEmpty) {
        _resetDragTracking();
      }
    }
  }

  void _resetDragTracking() {
    _activeEdgeType = null;
    _dragOriginY = null;
    _dragMinY = null;
    _dragMaxY = null;
    _lastScrollFrameTs = null;
  }

  double? _nearestPointerY(double edgeY) {
    double? bestY;
    double bestDist = double.infinity;
    for (final pos in _activePointers.values) {
      final d = (pos.dy - edgeY).abs();
      if (d <= 96.0 && d < bestDist) {
        bestDist = d;
        bestY = pos.dy;
      }
    }
    return bestY;
  }

  @override
  void ensureChildUpdated(Selectable selectable) {}

  @override
  SelectionResult handleClearSelection(ClearSelectionEvent event) {
    _resetDragTracking();
    return super.handleClearSelection(event);
  }

  @override
  SelectionResult handleSelectWord(SelectWordSelectionEvent event) {
    _resetDragTracking();
    return super.handleSelectWord(event);
  }

  @override
  SelectionResult handleSelectParagraph(SelectParagraphSelectionEvent event) {
    _resetDragTracking();
    return super.handleSelectParagraph(event);
  }

  @override
  SelectionResult handleSelectionEdgeUpdate(SelectionEdgeUpdateEvent event) {
    // Guard against stale scheduled post-frame edge updates after pointer release
    // (also shields against Flutter 3.27's `_stopSelectionStartEdgeUpdate` bug).
    if (_hasSeenPointerEvent && _activePointers.isEmpty) {
      _resetDragTracking();
      return super.handleSelectionEdgeUpdate(event);
    }

    final vpBox =
        viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (vpBox == null || !vpBox.hasSize || !scrollController.hasClients) {
      return super.handleSelectionEdgeUpdate(event);
    }

    final vpRect = vpBox.localToGlobal(Offset.zero) & vpBox.size;
    final edgeY = event.globalPosition.dy;
    if (_activeEdgeType != event.type || _dragOriginY == null) {
      _activeEdgeType = event.type;
      _dragOriginY = edgeY;
      _dragMinY = edgeY;
      _dragMaxY = edgeY;
      _lastScrollFrameTs = null;
    } else {
      _dragMinY = math.min(_dragMinY!, edgeY);
      _dragMaxY = math.max(_dragMaxY!, edgeY);
    }

    final pos = scrollController.position;
    final pointerY = _nearestPointerY(edgeY);
    final velocity = ReaderSelectionEdgeAutoScrollSolver.computeVelocityPxPerSec(
      viewportGlobalRect: vpRect,
      edgeGlobalY: edgeY,
      pointerGlobalY: pointerY,
      dragOriginY: _dragOriginY!,
      dragMinY: _dragMinY!,
      dragMaxY: _dragMaxY!,
      scrollPixels: pos.pixels,
      minScrollExtent: pos.minScrollExtent,
      maxScrollExtent: pos.maxScrollExtent,
    );

    if (velocity == 0.0) {
      _lastScrollFrameTs = null;
      return super.handleSelectionEdgeUpdate(event);
    }

    // Keep the forwarded edge slightly inside the viewport so Flutter's built-in
    // EdgeDraggingAutoScroller does not start a competing animateTo while we drive
    // smooth per-frame scrolling.
    final clampedY = edgeY
        .clamp(vpRect.top + 2.0, math.max(vpRect.top + 2.0, vpRect.bottom - 2.0))
        .toDouble();
    final forwarded = (clampedY == edgeY)
        ? event
        : (event.type == SelectionEventType.endEdgeUpdate
            ? SelectionEdgeUpdateEvent.forEnd(
                globalPosition: Offset(event.globalPosition.dx, clampedY),
                granularity: event.granularity,
              )
            : SelectionEdgeUpdateEvent.forStart(
                globalPosition: Offset(event.globalPosition.dx, clampedY),
                granularity: event.granularity,
              ));
    super.handleSelectionEdgeUpdate(forwarded);

    final nowTs = SchedulerBinding.instance.currentSystemFrameTimeStamp;
    if (_lastScrollFrameTs != null && nowTs <= _lastScrollFrameTs!) {
      // Already stepped on this frame; ensure the next frame runs so held edges keep scrolling.
      SchedulerBinding.instance.scheduleFrame();
      return SelectionResult.pending;
    }

    final double dtSeconds;
    if (_lastScrollFrameTs == null) {
      dtSeconds = 1.0 / 60.0;
    } else {
      dtSeconds = ((nowTs - _lastScrollFrameTs!).inMicroseconds / 1e6)
          .clamp(1.0 / 240.0, 0.05);
    }
    _lastScrollFrameTs = nowTs;

    final nextPixels = (pos.pixels + velocity * dtSeconds)
        .clamp(pos.minScrollExtent, pos.maxScrollExtent)
        .toDouble();
    if ((nextPixels - pos.pixels).abs() >= 0.25) {
      pos.jumpTo(nextPixels);
      return SelectionResult.pending;
    }

    return SelectionResult.end;
  }
}

/// Pure, testable geometry solver for `_ReaderSelectionToolbar`:
/// 1. Prefers placing above `anchorAbove` for short/medium selections.
/// 2. Falls back to placing below `anchorBelow` (near finger release point) when `anchorAbove` is off-screen.
/// 3. When a 5+ paragraph selection fills or exceeds the viewport, docks cleanly at the bottom-safe
///    thumb zone centered horizontally inside `safeBounds` (never overlapping the iPhone duo right bar!).
@visibleForTesting
Offset computeSafeSelectionToolbarPosition({
  required Offset anchorAbove,
  required Offset anchorBelow,
  required Size overlaySize,
  required Size childSize,
  required Rect safeBounds,
}) {
  final minX = safeBounds.left.clamp(0.0, math.max(0.0, overlaySize.width - childSize.width));
  final maxX = math.max(
    minX,
    math.min(safeBounds.right - childSize.width, overlaySize.width - childSize.width),
  );
  final minY = safeBounds.top.clamp(0.0, math.max(0.0, overlaySize.height - childSize.height));
  final maxY = math.max(
    minY,
    math.min(safeBounds.bottom - childSize.height, overlaySize.height - childSize.height),
  );

  final safeAbove = (anchorAbove.dx.isFinite && anchorAbove.dy.isFinite)
      ? anchorAbove
      : Offset(safeBounds.center.dx, -9999.0);
  final safeBelow = (anchorBelow.dx.isFinite && anchorBelow.dy.isFinite)
      ? anchorBelow
      : Offset(safeBounds.center.dx, overlaySize.height + 9999.0);

  double clampXFor(double centerX) {
    final target = centerX - childSize.width / 2.0;
    return target.clamp(minX, maxX).toDouble();
  }

  final aboveY = safeAbove.dy - childSize.height - 8.0;
  final belowY = safeBelow.dy + 10.0;

  // 1. Short/medium selection that fits cleanly above the top anchor
  if (aboveY >= minY && aboveY <= maxY) {
    return Offset(clampXFor(safeAbove.dx), aboveY);
  }
  // 2. Multi-paragraph selection where top scrolled off-screen, but bottom anchor fits below
  if (belowY >= minY && belowY <= maxY) {
    return Offset(clampXFor(safeBelow.dx), belowY);
  }
  // 3. Long 5+ paragraph / full-screen selection: dock cleanly at bottom-safe thumb zone!
  final bottomThumbY = (maxY - 6.0).clamp(minY, maxY).toDouble();
  return Offset(clampXFor(safeBounds.center.dx), bottomThumbY);
}

class _SafeSelectionToolbarLayoutDelegate extends SingleChildLayoutDelegate {
  final Offset anchorAbove;
  final Offset anchorBelow;
  final Rect safeBounds;

  const _SafeSelectionToolbarLayoutDelegate({
    required this.anchorAbove,
    required this.anchorBelow,
    required this.safeBounds,
  });

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final maxW = math.min(
      360.0,
      math.max(200.0, math.min(constraints.maxWidth, safeBounds.width)),
    );
    return BoxConstraints(
      minWidth: 0,
      maxWidth: maxW,
      minHeight: 0,
      maxHeight: math.max(60.0, constraints.maxHeight),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    return computeSafeSelectionToolbarPosition(
      anchorAbove: anchorAbove,
      anchorBelow: anchorBelow,
      overlaySize: size,
      childSize: childSize,
      safeBounds: safeBounds,
    );
  }

  @override
  bool shouldRelayout(_SafeSelectionToolbarLayoutDelegate oldDelegate) {
    return anchorAbove != oldDelegate.anchorAbove ||
        anchorBelow != oldDelegate.anchorBelow ||
        safeBounds != oldDelegate.safeBounds;
  }
}

class _ReaderSelectionToolbar extends StatelessWidget {
  final Offset anchorAbove;
  final Offset anchorBelow;
  final Rect? safeBounds;
  final ReaderPalette palette;
  final List<({String id, Color dotColor, String label})> colorDots;
  final void Function(String colorId) onQuickColor;
  final VoidCallback onAnnotateHighlight;
  final VoidCallback onAskAi;
  final VoidCallback? onGenerateVisual;
  final VoidCallback onCopy;

  const _ReaderSelectionToolbar({
    required this.anchorAbove,
    required this.anchorBelow,
    this.safeBounds,
    required this.palette,
    required this.colorDots,
    required this.onQuickColor,
    required this.onAnnotateHighlight,
    required this.onAskAi,
    this.onGenerateVisual,
    required this.onCopy,
  });

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final effectiveBounds = safeBounds ??
        Rect.fromLTRB(
          mq.padding.left + 10.0,
          mq.padding.top + 56.0,
          math.max(mq.padding.left + 230.0, mq.size.width - mq.padding.right - 10.0),
          math.max(mq.padding.top + 136.0, mq.size.height - mq.padding.bottom - 16.0),
        );
    return CustomSingleChildLayout(
      delegate: _SafeSelectionToolbarLayoutDelegate(
        anchorAbove: anchorAbove,
        anchorBelow: anchorBelow,
        safeBounds: effectiveBounds,
      ),
      child: Material(
        key: const ValueKey('reader_selection_toolbar'),
        color: Colors.transparent,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: palette.surface,
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: palette.border),
            boxShadow: [
              BoxShadow(
                color: Colors.black
                    .withValues(alpha: palette.isDark ? 0.45 : 0.14),
                blurRadius: 16,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ...colorDots.map(
                (c) => Tooltip(
                  message: '一键${c.label}划线',
                  child: InkWell(
                    key: ValueKey('selection_toolbar_color_${c.id}'),
                    onTap: () => onQuickColor(c.id),
                    customBorder: const CircleBorder(),
                    child: Container(
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(
                        color: c.dotColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                ),
              ),
              Container(width: 1, height: 16, color: palette.border),
              _MenuTextAction(
                icon: LucideIcons.notebookPen,
                label: '添加批注划线',
                color: palette.textPrimary,
                onTap: onAnnotateHighlight,
              ),
              _MenuTextAction(
                icon: LucideIcons.sparkles,
                label: 'AI 解释',
                color: palette.accent,
                onTap: onAskAi,
              ),
              if (onGenerateVisual != null)
                _MenuTextAction(
                  icon: LucideIcons.imagePlus,
                  label: '图解/海报',
                  color: const Color(0xFF059669),
                  onTap: onGenerateVisual!,
                ),
              _MenuTextAction(
                icon: LucideIcons.copy,
                label: '复制',
                color: palette.textSecondary,
                onTap: onCopy,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MenuTextAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  const _MenuTextAction({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: color),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TypographyPopoverContent extends StatelessWidget {
  final AppSettings settings;
  final ReaderPalette palette;
  final void Function(Map<String, String> updates) onUpdateSettings;
  final void Function(String themeId) onSelectTheme;

  const _TypographyPopoverContent({
    required this.settings,
    required this.palette,
    required this.onUpdateSettings,
    required this.onSelectTheme,
  });

  static const _themes = [
    ('light', '明亮', Color(0xFFFCFCFA), Color(0xFF18181B)),
    ('dark', '暗黑', Color(0xFF121216), Color(0xFFF4F4F6)),
    ('sepia', '羊皮纸', Color(0xFFF6F1E7), Color(0xFF2B231B)),
    ('zen', '禅意', Color(0xFF0C1D18), Color(0xFFECFDF5)),
  ];

  static const _fonts = [
    ('serif', '书卷衬线'),
    ('sans', '现代黑体'),
    ('mono', '等宽代码'),
  ];

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 288,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '阅读主题',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: palette.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: _themes.map((t) {
              final active = settings.theme == t.$1;
              return Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: GestureDetector(
                    onTap: () => onSelectTheme(t.$1),
                    child: Container(
                      height: 36,
                      decoration: BoxDecoration(
                        color: t.$3,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: active ? palette.accent : palette.border,
                          width: active ? 2 : 1,
                        ),
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        t.$2,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: t.$4,
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
          const SizedBox(height: 14),
          Text(
            '正文字体',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: palette.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: _fonts.map((f) {
              final active = settings.fontFamily == f.$1;
              return Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: InkWell(
                    onTap: () => onUpdateSettings({'font_family': f.$1}),
                    borderRadius: BorderRadius.circular(7),
                    child: Container(
                      height: 32,
                      decoration: BoxDecoration(
                        color: active
                            ? palette.accentSoft
                            : palette.surfaceElevated,
                        borderRadius: BorderRadius.circular(7),
                        border: Border.all(
                          color: active ? palette.accent : palette.border,
                        ),
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        f.$2,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight:
                              active ? FontWeight.w700 : FontWeight.w500,
                          color: active ? palette.accent : palette.textPrimary,
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
          const SizedBox(height: 14),
          _StepperSettingRow(
            label: '字号大小',
            valueLabel: '${settings.fontSize.round()} px',
            palette: palette,
            onDecrement: () {
              final next = (settings.fontSize - 1).clamp(13.0, 28.0);
              onUpdateSettings({'font_size': next.toStringAsFixed(1)});
            },
            onIncrement: () {
              final next = (settings.fontSize + 1).clamp(13.0, 28.0);
              onUpdateSettings({'font_size': next.toStringAsFixed(1)});
            },
          ),
          const SizedBox(height: 8),
          _StepperSettingRow(
            label: '段落行高',
            valueLabel: settings.lineHeight.toStringAsFixed(2),
            palette: palette,
            onDecrement: () {
              final next = (settings.lineHeight - 0.1).clamp(1.35, 2.30);
              onUpdateSettings({'line_height': next.toStringAsFixed(2)});
            },
            onIncrement: () {
              final next = (settings.lineHeight + 0.1).clamp(1.35, 2.30);
              onUpdateSettings({'line_height': next.toStringAsFixed(2)});
            },
          ),
          const SizedBox(height: 8),
          _StepperSettingRow(
            label: '版心宽度',
            valueLabel: '${settings.contentWidth.round()} px',
            palette: palette,
            onDecrement: () {
              final next = (settings.contentWidth - 60).clamp(540.0, 1080.0);
              onUpdateSettings({'content_width': next.toStringAsFixed(0)});
            },
            onIncrement: () {
              final next = (settings.contentWidth + 60).clamp(540.0, 1080.0);
              onUpdateSettings({'content_width': next.toStringAsFixed(0)});
            },
          ),
        ],
      ),
    );
  }
}

class _StepperSettingRow extends StatelessWidget {
  final String label;
  final String valueLabel;
  final ReaderPalette palette;
  final VoidCallback onDecrement;
  final VoidCallback onIncrement;

  const _StepperSettingRow({
    required this.label,
    required this.valueLabel,
    required this.palette,
    required this.onDecrement,
    required this.onIncrement,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: TextStyle(fontSize: 12.5, color: palette.textSecondary),
          ),
        ),
        ShadButton.outline(
          width: 28,
          height: 28,
          padding: EdgeInsets.zero,
          onPressed: onDecrement,
          child: const Text('−', style: TextStyle(fontWeight: FontWeight.w700)),
        ),
        SizedBox(
          width: 64,
          child: Text(
            valueLabel,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: palette.textPrimary,
            ),
          ),
        ),
        ShadButton.outline(
          width: 28,
          height: 28,
          padding: EdgeInsets.zero,
          onPressed: onIncrement,
          child: const Text('+', style: TextStyle(fontWeight: FontWeight.w700)),
        ),
      ],
    );
  }
}

class _ModeSegmentChip extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool isSelected;
  final bool badgeDot;
  final ReaderPalette palette;
  final VoidCallback onTap;

  const _ModeSegmentChip({
    super.key,
    required this.label,
    required this.icon,
    required this.isSelected,
    this.badgeDot = false,
    required this.palette,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: isSelected ? palette.surface : Colors.transparent,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 13,
              color: isSelected ? palette.accent : palette.textMuted,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                color: isSelected ? palette.textPrimary : palette.textSecondary,
              ),
            ),
            if (badgeDot) ...[
              const SizedBox(width: 4),
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: palette.accent,
                  shape: BoxShape.circle,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _LocationToolbarButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final bool isActive;
  final ReaderPalette palette;
  final VoidCallback onTap;

  const _LocationToolbarButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.isActive,
    required this.palette,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(7),
        child: Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(
            color: isActive ? palette.accentSoft : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
            border: isActive
                ? Border.all(color: palette.accent.withValues(alpha: 0.45))
                : null,
          ),
          alignment: Alignment.center,
          child: Icon(
            icon,
            size: 15,
            color: isActive ? palette.accent : palette.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _ArticleEditorialHeader extends StatelessWidget {
  final DocumentFull doc;
  final bool isLoadingNetworkBody;
  final ReaderPalette palette;
  final AppSettings settings;
  final Widget? inlineHeaderStrip;

  const _ArticleEditorialHeader({
    required this.doc,
    required this.isLoadingNetworkBody,
    required this.palette,
    required this.settings,
    this.inlineHeaderStrip,
  });

  @override
  Widget build(BuildContext context) {
    final meta = doc.meta;
    final infoTokens = <String>[
      meta.displayDomain,
      if (meta.author != null && meta.author!.trim().isNotEmpty)
        meta.author!.trim(),
      if (meta.publishedDate != null && meta.publishedDate!.trim().isNotEmpty)
        meta.publishedDate!.split('T').first,
      if (meta.wordCount > 0) '${meta.wordCount} 字',
      if (meta.readingTime != null && meta.readingTime!.trim().isNotEmpty)
        meta.readingTime!.trim(),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (inlineHeaderStrip != null) ...[
          inlineHeaderStrip!,
          const SizedBox(height: 14),
        ],
        Text(
          meta.title,
          style: TextStyle(
            fontSize: (settings.fontSize * 1.62).clamp(22.0, 38.0),
            height: 1.28,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.5,
            color: palette.textPrimary,
          ),
        ),
        const SizedBox(height: 12),
        Text(
          infoTokens.join('  ·  '),
          style: TextStyle(
            fontSize: 13,
            color: palette.textMuted,
          ),
        ),
        if (meta.tags.isNotEmpty) ...[
          const SizedBox(height: 12),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: meta.tags.map((t) {
              return Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: palette.surfaceElevated,
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(color: palette.border),
                ),
                child: Text(
                  '#$t',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: palette.textSecondary,
                  ),
                ),
              );
            }).toList(),
          ),
        ],
        if (isLoadingNetworkBody) ...[
          const SizedBox(height: 14),
          Row(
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
              Text(
                '正在从云端同步完整排版正文...',
                style: TextStyle(fontSize: 12, color: palette.textMuted),
              ),
            ],
          ),
        ],
        const SizedBox(height: 18),
        Divider(color: palette.border, height: 1),
      ],
    );
  }
}

class _EmptyBlocksBookFallback extends StatelessWidget {
  final DocumentFull doc;
  final bool isLoading;
  final ReaderPalette palette;
  final AppSettings settings;

  const _EmptyBlocksBookFallback({
    required this.doc,
    required this.isLoading,
    required this.palette,
    required this.settings,
  });

  @override
  Widget build(BuildContext context) {
    if (isLoading) return const SizedBox.shrink();

    if (doc.highlights.isNotEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: palette.accentSoft,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              '本书籍/条目为摘录合集，已为你汇总全部 ${doc.highlights.length} 条精华划线：',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: palette.textPrimary,
              ),
            ),
          ),
          const SizedBox(height: 16),
          ...doc.highlights.map(
            (hl) => Container(
              margin: const EdgeInsets.only(bottom: 14),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: palette.surface,
                borderRadius: BorderRadius.circular(10),
                border: Border(
                  left: BorderSide(color: palette.accent, width: 3.5),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (highlightMarkdownNeedsRichRender(hl.text))
                    NativeMarkdownView(
                      markdown: hl.text,
                      palette: palette,
                      baseFontSize: settings.fontSize * 0.92,
                      lineHeight: settings.lineHeight,
                      sourceUrl: doc.meta.sourceUrl ?? doc.meta.url,
                      maxImageHeight: 220,
                    )
                  else
                    SelectableText(
                      hl.text,
                      style: _resolveBodyTextStyle(palette, settings),
                    ),
                  if (hl.note.trim().isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      '批注：${hl.note.trim()}',
                      style: TextStyle(
                        fontSize: 13,
                        color: palette.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 32),
      child: Center(
        child: Text(
          doc.meta.summary?.trim().isNotEmpty == true
              ? doc.meta.summary!.trim()
              : (doc.meta.isVideo
                  ? 'Readwise 尚未生成该视频的文字文稿，您可在视频窗口直接观看，或切换至「AI 深度博客」生成结构化导读。'
                  : '当前条目暂无离线正文，可切换至「原网页视图」直接浏览源网页。'),
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 14,
            height: 1.6,
            color: palette.textMuted,
          ),
        ),
      ),
    );
  }
}

class _EmptyReaderGuide extends ConsumerWidget {
  final ReaderPalette palette;

  const _EmptyReaderGuide({required this.palette});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final glassScope = MasterpieceGlassScope.of(context);
    final archivedSnap = ref.watch(lastArchivedDocProvider);

    final double baseGlassAlpha = glassScope.glassOpacity < 0.84
        ? 0.84
        : glassScope.glassOpacity;
    final Color highContrastCardFill =
        palette.glassFill(baseGlassAlpha, boost: 0.04);

    final cardContent = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 410),
      child: FrostedGlassSurface(
        palette: palette,
        borderRadius: BorderRadius.circular(24),
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 32),
        blurSigma: 28,
        customFillColor: glassScope.enabled ? highContrastCardFill : null,
        customBorderColor:
            glassScope.enabled ? palette.glassRimBorder : palette.border,
        borderWidth: 1.2,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: palette.accent,
                borderRadius: BorderRadius.circular(17),
                boxShadow: [
                  BoxShadow(
                    color: palette.accent.withValues(alpha: 0.28),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Icon(
                LucideIcons.bookOpen,
                size: 25,
                color: palette.onAccent,
              ),
            ),
            const SizedBox(height: 18),
            Text(
              '请选择下一篇您喜爱的文章',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 18.5,
                height: 1.35,
                letterSpacing: -0.2,
                fontWeight: FontWeight.w800,
                color: palette.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '在左侧列表中轻点任意文章，即刻开启沉浸阅读',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13.2,
                height: 1.5,
                fontWeight: FontWeight.w500,
                color: palette.textSecondary,
              ),
            ),
            if (ref.watch(secondaryListCollapsedProvider)) ...[
              const SizedBox(height: 16),
              Material(
                color: Colors.transparent,
                child: InkWell(
                  key: const ValueKey('empty_guide_expand_list_btn'),
                  borderRadius: BorderRadius.circular(999),
                  onTap: () {
                    ReaderHaptics.lightTap();
                    ref.read(secondaryListCollapsedProvider.notifier).state =
                        false;
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 15,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: palette.accentSoft,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: palette.accent.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          LucideIcons.panelLeftOpen,
                          size: 14,
                          color: palette.accent,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '展开左侧文章列表',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: palette.accent,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
            if (archivedSnap != null) ...[
              const SizedBox(height: 20),
              Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: () => undoLastArchivedDocument(ref),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: palette.accent,
                      borderRadius: BorderRadius.circular(999),
                      boxShadow: [
                        BoxShadow(
                          color: palette.accent.withValues(alpha: 0.30),
                          blurRadius: 10,
                          offset: const Offset(0, 3),
                        ),
                      ],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          LucideIcons.undo2,
                          size: 14,
                          color: palette.onAccent,
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            '撤销归档 · 回到《${archivedSnap.title}》',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: palette.onAccent,
                            ),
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
    );

    if (!glassScope.enabled) {
      return ColoredBox(
        color: palette.background,
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(28),
            child: cardContent,
          ),
        ),
      );
    }

    // Genuine crystal-clear stage: 100% unblocked World Masterpiece canvas across the pane,
    // with ONLY the floating center card wearing translucent optical frosted glass!
    return ColoredBox(
      color: Colors.transparent,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: cardContent,
        ),
      ),
    );
  }
}

class _QuickHeaderCapsuleChip extends StatelessWidget {
  final IconData icon;
  final String? label;
  final bool active;
  final ReaderPalette palette;
  final Color pillFill;
  final String? tooltip;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  const _QuickHeaderCapsuleChip({
    super.key,
    required this.icon,
    this.label,
    required this.active,
    required this.palette,
    required this.pillFill,
    this.tooltip,
    required this.onTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final fg = active ? palette.onAccent : palette.textSecondary;
    Widget chip = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        ReaderHaptics.lightTap();
        onTap();
      },
      onLongPress: onLongPress == null
          ? null
          : () {
              ReaderHaptics.mediumConfirm();
              onLongPress!();
            },
      child: Container(
        height: 33,
        padding: EdgeInsets.symmetric(horizontal: label != null ? 9.5 : 8.5),
        decoration: BoxDecoration(
          color: active ? palette.accent : pillFill,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: active ? palette.accent : palette.border,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13.5, color: fg),
            if (label != null) ...[
              const SizedBox(width: 4),
              Text(
                label!,
                style: TextStyle(
                  fontSize: 11.8,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                  color: fg,
                ),
              ),
            ],
          ],
        ),
      ),
    );
    if (tooltip != null && tooltip!.trim().isNotEmpty) {
      chip = Tooltip(message: tooltip!, child: chip);
    }
    return chip;
  }
}
