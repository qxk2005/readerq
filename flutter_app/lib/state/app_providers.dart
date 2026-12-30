import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:readerq_ffi/readerq_ffi.dart';
import '../models/reader_models.dart';
import '../services/carplay_bridge_service.dart';
import '../services/icloud_config_sync_service.dart';
import '../services/ios_widget_bridge_service.dart';
import '../services/reader_haptics.dart';
import '../services/tts_audiobook_service.dart';
import '../theme/reader_theme.dart';
import '../ui/video/video_studio_pane.dart';

class WorkspaceFilter {
  final String navTab; // home | library | zen | review | highlights | settings
  final String location; // all | new | later | archive | feed | trash
  final String? category; // null | article | video | book | rss | pdf
  final String? tag;
  final String search;
  final bool prioritizeInbox;

  const WorkspaceFilter({
    this.navTab = 'home',
    this.location = 'all',
    this.category,
    this.tag,
    this.search = '',
    this.prioritizeInbox = true,
  });

  WorkspaceFilter copyWith({
    String? navTab,
    String? location,
    Object? category = _sentinel,
    Object? tag = _sentinel,
    String? search,
    bool? prioritizeInbox,
  }) {
    return WorkspaceFilter(
      navTab: navTab ?? this.navTab,
      location: location ?? this.location,
      category:
          identical(category, _sentinel) ? this.category : category as String?,
      tag: identical(tag, _sentinel) ? this.tag : tag as String?,
      search: search ?? this.search,
      prioritizeInbox: prioritizeInbox ?? this.prioritizeInbox,
    );
  }
}

const Object _sentinel = Object();

class SyncProgressState {
  final bool isSyncing;
  final String phase;
  final String? activeBucket;
  final int fetched;
  final int total;
  final String? error;
  final String? lastResultSummary;
  final void Function()? cancelFn;

  const SyncProgressState({
    this.isSyncing = false,
    this.phase = 'idle',
    this.activeBucket,
    this.fetched = 0,
    this.total = 0,
    this.error,
    this.lastResultSummary,
    this.cancelFn,
  });

  SyncProgressState copyWith({
    bool? isSyncing,
    String? phase,
    String? activeBucket,
    int? fetched,
    int? total,
    String? error,
    String? lastResultSummary,
    void Function()? cancelFn,
  }) {
    return SyncProgressState(
      isSyncing: isSyncing ?? this.isSyncing,
      phase: phase ?? this.phase,
      activeBucket: activeBucket ?? this.activeBucket,
      fetched: fetched ?? this.fetched,
      total: total ?? this.total,
      error: error,
      lastResultSummary: lastResultSummary ?? this.lastResultSummary,
      cancelFn: cancelFn ?? this.cancelFn,
    );
  }
}

/// Bootstrap Rust SQLite WAL + FTS5 Core Engine, auto-detecting legacy DB for seamless first-run migration if empty.
final coreBootstrapProvider = FutureProvider<Map<String, dynamic>>((ref) async {
  final supportDir = await getApplicationSupportDirectory();
  final dbFile = File(p.join(supportDir.path, 'readerq_v2.db'));
  final initInfo = await ReaderQCoreBridge.instance.init(dbFile.path);

  final statsJson = initInfo['stats'] as Map<String, dynamic>? ?? const {};
  final currentDocs = (statsJson['total_documents'] as num?)?.toInt() ?? 0;

  // Auto-detect legacy ReaderQ database if v2 DB is empty on first launch!
  if (currentDocs == 0 && !kIsWeb) {
    final candidateLegacyPaths = <String>[
      // Android in-place upgrade path (legacy Room database)
      p.join(supportDir.parent.path, 'databases', 'readerq_database'),
      // macOS Electron userData path
      p.join(supportDir.parent.path, 'ReaderQ', 'data', 'readerq.db'),
      // Developer workspace path
      '/Users/niuzhidao/Documents/Program/readerq/data/readerq.db',
    ];
    for (final legacyPath in candidateLegacyPaths) {
      if (File(legacyPath).existsSync()) {
        try {
          await ReaderQCoreBridge.instance.call('migrate_legacy_db', {
            'path': legacyPath,
          });
          break;
        } catch (_) {}
      }
    }
  }
  if (!kIsWeb && (Platform.isMacOS || Platform.isWindows || Platform.isLinux)) {
    try {
      await ReaderQCoreBridge.instance
          .invokeStream('ensure_desktop_gateway')
          .result;
    } catch (_) {}
  }
  return initInfo;
});

final ttsControllerProvider = Provider<TtsAudiobookController>((ref) {
  final ctrl = TtsAudiobookController(
    onPersistSettings: (updates) =>
        ref.read(settingsProvider.notifier).updateMap(updates),
    onPersistReadingProgress: (docId, progress) async {
      if (!ReaderQCoreBridge.instance.isInitialized) return;
      await ReaderQCoreBridge.instance.call('update_reading_progress', {
        'id': docId,
        'progress': progress,
      });
    },
    onLoadDocumentById: (docId) async {
      if (!ReaderQCoreBridge.instance.isInitialized) return null;
      final localRaw = await ReaderQCoreBridge.instance
          .call('get_document_full', {'id': docId}) as Map<String, dynamic>?;
      if (localRaw != null) {
        final full = DocumentFull.fromJson(localRaw);
        final needsNetworkBody = !full.meta.hasBody &&
            !full.meta.hasBlog &&
            !docId.startsWith('rw_book_');
        if (!needsNetworkBody) return full;
      }
      final task = ReaderQCoreBridge.instance
          .invokeStream('fetch_document_body', {'id': docId});
      final fetchedRaw = await task.result as Map<String, dynamic>?;
      if (fetchedRaw != null) {
        return DocumentFull.fromJson(fetchedRaw);
      }
      return localRaw != null ? DocumentFull.fromJson(localRaw) : null;
    },
  );
  ref.listen<AppSettings>(
    settingsProvider,
    (_, next) => ctrl.syncSettings(next),
    fireImmediately: true,
  );
  ref.onDispose(ctrl.dispose);
  return ctrl;
});

final carPlayBridgeProvider = Provider<CarPlayBridgeService>((ref) {
  final ttsCtrl = ref.watch(ttsControllerProvider);
  final bridge = CarPlayBridgeService(
    ttsController: ttsCtrl,
    ensureCoreReady: () async {
      await ref.read(coreBootstrapProvider.future);
    },
  );
  bridge.initialize();
  ref.listen<int>(libraryRefreshTickProvider, (_, __) {
    bridge.notifyCatalogChanged();
  });
  ref.onDispose(bridge.dispose);
  return bridge;
});

/// Application Settings & Theme State (with Apple iCloud Bi-Directional Non-Destructive Sync!)
class SettingsNotifier extends StateNotifier<AppSettings> {
  StreamSubscription<Map<String, dynamic>>? _icloudSub;
  bool _initialCloudChecked = false;

  SettingsNotifier() : super(const AppSettings()) {
    final icloud = IcloudConfigSyncService.instance;
    if (icloud.isApplePlatform) {
      icloud.ensureInitialized();
      _icloudSub = icloud.remoteEnvelopes.listen(_onRemoteIcloudEnvelope);
    }
  }

  @override
  void dispose() {
    _icloudSub?.cancel();
    _ossSyncDebounce?.cancel();
    super.dispose();
  }

  Timer? _ossSyncDebounce;
  bool _isSyncingOssPrefs = false;

  bool _hasOssCredentials(AppSettings s) {
    return (s.ossRegion?.trim().isNotEmpty ?? false) &&
        (s.ossBucket?.trim().isNotEmpty ?? false) &&
        (s.ossAccessKeyId?.trim().isNotEmpty ?? false) &&
        (s.ossAccessKeySecret?.trim().isNotEmpty ?? false) &&
        !(s.ossAccessKeySecret?.contains('•') ?? false);
  }

  Future<void> syncOssPreferencesSilently() async {
    if (!ReaderQCoreBridge.instance.isInitialized) return;
    if (_isSyncingOssPrefs || !_hasOssCredentials(state)) return;
    _isSyncingOssPrefs = true;
    try {
      final task = ReaderQCoreBridge.instance.invokeStream('sync_oss_cloud');
      final res = await task.result;
      if (!mounted) return;
      if (res is Map<String, dynamic> && res['settings'] is Map) {
        final next = AppSettings.fromJson(
          Map<String, dynamic>.from(res['settings'] as Map),
        );
        ReaderHaptics.enabled = next.hapticsEnabled;
        state = next;
      }
    } catch (_) {
      // Non-blocking silent cross-platform sync
    } finally {
      _isSyncingOssPrefs = false;
    }
  }

  void _scheduleOssPreferenceSync() {
    if (!_hasOssCredentials(state)) return;
    _ossSyncDebounce?.cancel();
    _ossSyncDebounce = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) {
        unawaited(syncOssPreferencesSilently());
      }
    });
  }

  Future<void> _onRemoteIcloudEnvelope(Map<String, dynamic> envelope) async {
    if (!ReaderQCoreBridge.instance.isInitialized) return;
    if (!state.icloudSyncEnabled) return;
    final updates = IcloudConfigSyncService.instance
        .computeNonDestructiveMergeUpdates(local: state, envelope: envelope);
    if (updates != null && updates.isNotEmpty) {
      final raw =
          await ReaderQCoreBridge.instance.call('save_settings', updates)
              as Map<String, dynamic>;
      if (mounted) {
        final next = AppSettings.fromJson(raw);
        ReaderHaptics.enabled = next.hapticsEnabled;
        state = next;
      }
    }
  }

  Future<void> reload() async {
    if (!ReaderQCoreBridge.instance.isInitialized) return;
    final raw = await ReaderQCoreBridge.instance.call('get_settings')
        as Map<String, dynamic>;
    final loaded = AppSettings.fromJson(raw);
    ReaderHaptics.enabled = loaded.hapticsEnabled;
    state = loaded;

    if (!_initialCloudChecked) {
      _initialCloudChecked = true;
      if (IcloudConfigSyncService.instance.isApplePlatform) {
        unawaited(_reconcileWithIcloudOnStartup());
      }
      if (_hasOssCredentials(state)) {
        unawaited(syncOssPreferencesSilently());
      }
    }
  }

  Future<void> _reconcileWithIcloudOnStartup() async {
    if (!state.icloudSyncEnabled) return;
    final icloud = IcloudConfigSyncService.instance;
    final inspected = await icloud.inspectCloud();
    if (!inspected.status.isAvailable) return;

    if (inspected.envelope != null) {
      final updates = icloud.computeNonDestructiveMergeUpdates(
        local: state,
        envelope: inspected.envelope!,
      );
      if (updates != null && updates.isNotEmpty) {
        final raw =
            await ReaderQCoreBridge.instance.call('save_settings', updates)
                as Map<String, dynamic>;
        if (mounted) {
          final next = AppSettings.fromJson(raw);
          ReaderHaptics.enabled = next.hapticsEnabled;
          state = next;
        }
      }
    } else if (icloud.hasAnyLocalSecrets(state)) {
      // Cloud is empty while this device is already configured -> auto-seed iCloud!
      await pushToIcloudNow();
    }
  }

  Future<void> updateMap(
    Map<String, String> updates, {
    bool syncToIcloud = true,
  }) async {
    final payload = Map<String, String>.from(updates);
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (syncToIcloud) {
      payload['icloud_applied_ms'] = nowMs.toString();
    }
    final raw = await ReaderQCoreBridge.instance.call('save_settings', payload)
        as Map<String, dynamic>;
    final next = AppSettings.fromJson(raw);
    ReaderHaptics.enabled = next.hapticsEnabled;
    state = next;
    if (updates.containsKey('theme') || updates.containsKey('readwise_token')) {
      unawaited(IosWidgetBridgeService.instance.refreshNow());
    }

    if (syncToIcloud &&
        state.icloudSyncEnabled &&
        IcloudConfigSyncService.instance.isApplePlatform) {
      unawaited(pushToIcloudNow());
    }
    if (syncToIcloud && _hasOssCredentials(state)) {
      _scheduleOssPreferenceSync();
    }
  }

  Future<({bool ok, String message})> pushToIcloudNow() async {
    final res = await IcloudConfigSyncService.instance.pushSettingsToCloud(state);
    if (!res.ok) {
      return (ok: false, message: res.error ?? '推送至 iCloud 失败');
    }
    final meta = <String, String>{
      if (res.updatedAtIso != null) 'icloud_last_sync_at': res.updatedAtIso!,
      if (res.deviceName != null) 'icloud_last_device': res.deviceName!,
      'icloud_applied_ms': DateTime.now().millisecondsSinceEpoch.toString(),
    };
    final raw = await ReaderQCoreBridge.instance.call('save_settings', meta)
        as Map<String, dynamic>;
    if (mounted) {
      state = AppSettings.fromJson(raw);
    }
    return (
      ok: true,
      message: '已同步至 Apple iCloud（来源：${res.deviceName ?? "本机"}）',
    );
  }

  Future<({bool ok, String message, int appliedFields})> pullFromIcloudNow({
    bool force = true,
  }) async {
    final icloud = IcloudConfigSyncService.instance;
    final inspected = await icloud.inspectCloud();
    if (!inspected.status.isSupportedPlatform) {
      return (
        ok: false,
        message: '当前平台不支持原生 iCloud，请使用阿里云 OSS 加密保险箱',
        appliedFields: 0,
      );
    }
    if (!inspected.status.isAvailable) {
      return (
        ok: false,
        message: '未检测到系统 iCloud 登录状态，请在系统设置中登录 Apple ID 并开启 iCloud',
        appliedFields: 0,
      );
    }
    if (inspected.envelope == null) {
      return (
        ok: false,
        message: 'iCloud 云端暂无已保存的 ReaderQ 配置快照，请先在已配置的设备上点击“推送至 iCloud”',
        appliedFields: 0,
      );
    }

    final updates = icloud.computeNonDestructiveMergeUpdates(
      local: state,
      envelope: inspected.envelope!,
      force: force,
    );
    if (updates == null || updates.isEmpty) {
      return (ok: true, message: '本地配置已是最新，无需覆盖', appliedFields: 0);
    }
    final raw = await ReaderQCoreBridge.instance.call('save_settings', updates)
        as Map<String, dynamic>;
    if (mounted) {
      state = AppSettings.fromJson(raw);
    }
    final srcDev = (inspected.envelope!['device_name'] ?? 'Apple 设备').toString();
    return (
      ok: true,
      message: '已从 iCloud（$srcDev）恢复并合并全套配置！',
      appliedFields: updates.length,
    );
  }

  Future<void> cycleTheme() async {
    const order = ['light', 'dark', 'sepia', 'zen'];
    final next = order[(order.indexOf(state.theme) + 1) % order.length];
    await updateMap({'theme': next});
  }

  Future<void> setTheme(String themeId) => updateMap({'theme': themeId});

  Future<void> toggleDocListMode() async {
    final next = state.docListMode == 'full' ? 'slim' : 'full';
    await updateMap({'doc_list_mode': next});
  }

  Future<void> adjustFontSize(double delta) async {
    final next = (state.fontSize + delta).clamp(13.0, 28.0);
    await updateMap({'font_size': next.toStringAsFixed(0)});
  }

  Future<void> adjustReaderGlassOpacity(double delta) async {
    final next = (state.readerGlassOpacity + delta).clamp(0.58, 0.96);
    await updateMap({'reader_glass_opacity': next.toStringAsFixed(2)});
  }

  Future<void> setUnfoldedReaderSplitRatio(double ratio) async {
    final next = ratio.clamp(0.16, 0.58);
    state = state.copyWith(unfoldedReaderSplitRatio: next);
    try {
      await updateMap({'unfolded_reader_split_ratio': next.toStringAsFixed(3)});
    } catch (_) {}
  }

  Future<void> setUnfoldedRssSplitRatio(double ratio) async {
    final next = ratio.clamp(0.16, 0.54);
    state = state.copyWith(unfoldedRssSplitRatio: next);
    try {
      await updateMap({'unfolded_rss_split_ratio': next.toStringAsFixed(3)});
    } catch (_) {}
  }

  int _pinnedActionsRevision = 0;

  void _persistPinnedReaderActionsAsync(String serialized, int rev) {
    if (!ReaderQCoreBridge.instance.isInitialized) return;
    unawaited(() async {
      try {
        await ReaderQCoreBridge.instance.call(
          'save_settings',
          {'pinned_reader_actions': serialized},
        );
      } catch (_) {
        // Ignore transient write errors; next toggle or startup keeps local state consistent.
      }
    }());
    // Keep `_pinnedActionsRevision` referenced so rapid multi-tap ordering is explicit.
    if (rev != _pinnedActionsRevision) return;
  }

  /// Per-client local-only toggle for pinning/unpinning a reader top-bar action.
  /// Never pushed to iCloud or OSS so each device keeps its own toolbar layout.
  Future<void> togglePinnedReaderAction(
    String actionId, {
    required bool isCompactDefault,
  }) async {
    if (!ReaderTopBarActionIds.allValidIds.contains(actionId)) return;
    final current = List<String>.from(
      state.resolvePinnedReaderActions(isCompact: isCompactDefault),
    );
    if (current.contains(actionId)) {
      current.remove(actionId);
    } else {
      current.add(actionId);
    }
    final frozen = List<String>.unmodifiable(current);
    final rev = ++_pinnedActionsRevision;
    state = state.copyWith(pinnedReaderActions: frozen);
    _persistPinnedReaderActionsAsync(jsonEncode(frozen), rev);
  }

  /// Resets this client's pinned reader top-bar actions back to the device default.
  Future<void> resetPinnedReaderActions() async {
    final rev = ++_pinnedActionsRevision;
    state = state.copyWith(clearPinnedReaderActions: true);
    _persistPinnedReaderActionsAsync('', rev);
  }

  /// Toggles the global left-swipe action drawer on article list rows (cloud-synced).
  Future<void> setListSwipeEnabled(bool enabled) async {
    state = state.copyWith(listSwipeEnabled: enabled);
    try {
      await updateMap({'list_swipe_enabled': enabled.toString()});
    } catch (_) {}
  }

  /// Saves the ordered 1..3 left-swipe action IDs for article list rows (cloud-synced).
  Future<void> setListSwipeActions(List<String> actions) async {
    final normalized = ArticleListSwipeActionIds.parseStoredJson(actions);
    state = state.copyWith(listSwipeActions: normalized);
    try {
      await updateMap({'list_swipe_actions': jsonEncode(normalized)});
    } catch (_) {}
  }

  /// Resets the article list left-swipe drawer back to default (`归档 / 删除 / 更多`).
  Future<void> resetListSwipeConfig() async {
    state = state.copyWith(
      listSwipeEnabled: true,
      listSwipeActions: ArticleListSwipeActionIds.defaultActions,
    );
    try {
      await updateMap({
        'list_swipe_enabled': 'true',
        'list_swipe_actions':
            jsonEncode(ArticleListSwipeActionIds.defaultActions),
      });
    } catch (_) {}
  }
}

/// Trigger provider to run `课题透镜` analysis on the active document from `ReadingMoreGridSheet`.
final pendingWorkLensTriggerProvider =
    StateProvider<({String docId, int tick})?>((ref) => null);

/// Whether the reading pane is currently auto-following the actively spoken TTS paragraph.
/// Becomes `false` as soon as the user manually scrolls away; tapping the floating TTS control
/// bar sets it back to `true` and increments `ttsRefocusRequestProvider`.
final ttsFollowScrollActiveProvider = StateProvider<bool>((ref) => true);

/// Monotonic trigger incremented when the user taps the floating TTS control bar to jump back
/// to the currently spoken paragraph and resume auto-follow.
final ttsRefocusRequestProvider = StateProvider<int>((ref) => 0);

final settingsProvider =
    StateNotifierProvider<SettingsNotifier, AppSettings>((ref) {
  final notifier = SettingsNotifier();
  ref.listen<AsyncValue<Map<String, dynamic>>>(
    coreBootstrapProvider,
    (_, next) {
      if (next.hasValue) {
        notifier.reload();
      }
    },
    fireImmediately: true,
  );
  return notifier;
});

final paletteProvider = Provider<ReaderPalette>((ref) {
  final themeId = ref.watch(settingsProvider.select((s) => s.theme));
  return ReaderPalette.of(themeId);
});

final workspaceFilterProvider =
    StateProvider<WorkspaceFilter>((ref) => const WorkspaceFilter());

final leftSidebarCollapsedProvider = StateProvider<bool>((ref) => false);
final rssDirectoryCollapsedProvider = StateProvider<bool>((ref) => false);
final secondaryListCollapsedProvider = StateProvider<bool>((ref) => false);

/// `'info'` | `'notebook'` | `'ai'` | `null`
final rightInspectorTabProvider = StateProvider<String?>((ref) => null);

/// iPhone duo (`iPhone19,4`) specialized continuity & vertical-bar shared state
final lastReadDocumentIdProvider = StateProvider<String?>((ref) => null);
final duoLeftPageCollapsedProvider = StateProvider<bool>((ref) => false);
/// `'cover'` (Editorial Book Cover Poster, default) | `'list'` (Standard Compact Document List)
final duoCompanionModeProvider = StateProvider<String>((ref) => 'cover');
final duoReaderViewModeProvider = StateProvider<String>((ref) => 'reader');
final duoReaderPickerModeProvider = StateProvider<bool>((ref) => false);
final duoSearchFocusTickProvider = StateProvider<int>((ref) => 0);
final isReadingMoreSheetOpenProvider = StateProvider<bool>((ref) => false);
final rssCompactPaneModeProvider = StateProvider<String>((ref) => 'tree');
final settingsCompactPaneModeProvider = StateProvider<String>((ref) => 'tree');

/// Session-persistent split overrides across widget unmount/remount (e.g. opening an RSS article & archiving back to RSS list!)
final liveRssSplitRatioProvider = StateProvider<double?>((ref) => null);
final halfFoldedRssDeltaProvider = StateProvider<double>((ref) => 0.0);
final lastObservedRssHalfFoldedProvider = StateProvider<bool?>((ref) => null);
final liveUnfoldedReaderRatioProvider = StateProvider<double?>((ref) => null);
final halfFoldedReaderDeltaProvider = StateProvider<double>((ref) => 0.0);

/// Focuses & scrolls directly to a target highlight card inside `InspectorPanels` (`划线笔记`).
final pendingFocusHighlightIdProvider = StateProvider<String?>((ref) => null);

/// Deep-link target to open a specific category & subsection inside `SettingsView`.
final pendingSettingsTargetProvider =
    StateProvider<({String tabId, String? sectionId})?>((ref) => null);

/// Cross-mode (`reader` vs `blog`) highlight jump request when tapping `定位段落` in `划线笔记`.
final pendingJumpHighlightRequestProvider = StateProvider<
    ({
      String docId,
      String highlightId,
      bool isAiBlog,
      String quoteText,
      int? charOffset,
      int tick,
    })?>((ref) => null);

/// Tracks live modal route depth (`Dialog`, `ModalBottomSheet`, `ReadingMoreGridSheet`, etc.)
/// so the native iOS 27 Right Vertical Bar `<` button knows when a dialog/popover can be popped!
class WorkspaceRouteDepthObserver extends NavigatorObserver {
  final ValueNotifier<int> depthNotifier = ValueNotifier<int>(0);
  int _activeModalCount = 0;

  void _syncDelta(int delta) {
    _activeModalCount = (_activeModalCount + delta).clamp(0, 99);
    final next = _activeModalCount;
    if (depthNotifier.value == next) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      depthNotifier.value = next;
    });
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPush(route, previousRoute);
    if (!route.isFirst) {
      _syncDelta(1);
    }
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPop(route, previousRoute);
    if (!route.isFirst) {
      _syncDelta(-1);
    }
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didRemove(route, previousRoute);
    if (!route.isFirst) {
      _syncDelta(-1);
    }
  }
}

final WorkspaceRouteDepthObserver workspaceRouteObserver =
    WorkspaceRouteDepthObserver();

final modalRouteDepthProvider = Provider<int>((ref) {
  void listener() => ref.invalidateSelf();
  workspaceRouteObserver.depthNotifier.addListener(listener);
  ref.onDispose(
    () => workspaceRouteObserver.depthNotifier.removeListener(listener),
  );
  return workspaceRouteObserver.depthNotifier.value;
});

/// Snapshot of the most recently archived document for 1-tap `↩ 撤销归档` in the frosted-glass empty reader stage.
class ArchivedUndoSnapshot {
  final String id;
  final String title;
  final String previousLocation;

  const ArchivedUndoSnapshot({
    required this.id,
    required this.title,
    required this.previousLocation,
  });
}

final lastArchivedDocProvider =
    StateProvider<ArchivedUndoSnapshot?>((ref) => null);

/// Keeps split-screen workspaces (Desktop / iPad / Unfolded iPhone duo) in the
/// `探索待读 / 课题列表` companion split stage after archiving/trashing an article
/// opened from `home` (`首页`), instead of hijacking `navTab` into `library` (`全部文章`)
/// or abruptly jumping back to the full-screen `HomeFeedView` gallery.
final homeCompanionRetainedAfterTriageProvider =
    StateProvider<bool>((ref) => false);

/// Tracks whether the current `home` companion reading session was entered from
/// `课题严选` (`'work_radar'`) vs regular Explore gallery (`'explore'`).
/// Strictly prevents mixing unrelated full-library items below curated `严选` items.
final homeCompanionSourceModeProvider =
    StateProvider<String>((ref) => 'explore');

/// Sub-second background Readwise V3 + OSS state synchronizer (completely silent, zero modal spinners):
/// - `flushOutboxNow()`: 0ms immediate push for `archive / later / new`, `tags/metadata`, `highlights`, and exit-time `reading_progress`
/// - `scheduleProgressFlush()`: 2.5s coalesced debounce while actively scrolling an article
/// - `syncRealtimeDelta()`: startup & foreground-resume fast delta pull (`updatedAfter`) across devices
class RealtimeSyncCoordinator {
  static final RealtimeSyncCoordinator instance = RealtimeSyncCoordinator._();
  RealtimeSyncCoordinator._();

  Timer? _progressDebounce;
  bool _isFlushing = false;
  bool _pendingReflush = false;
  bool _isPullingDelta = false;
  int _lastDeltaPullEpochMs = 0;

  void scheduleProgressFlush() {
    if (!ReaderQCoreBridge.instance.isInitialized) return;
    _progressDebounce?.cancel();
    _progressDebounce = Timer(const Duration(milliseconds: 2500), () {
      unawaited(flushOutboxNow());
    });
  }

  Future<void> flushOutboxNow() async {
    _progressDebounce?.cancel();
    _progressDebounce = null;
    if (!ReaderQCoreBridge.instance.isInitialized) return;
    if (_isFlushing) {
      _pendingReflush = true;
      return;
    }
    _isFlushing = true;
    try {
      do {
        _pendingReflush = false;
        await ReaderQCoreBridge.instance.invokeStream('flush_outbox').result;
      } while (_pendingReflush);
      IosWidgetBridgeService.instance.scheduleRefresh();
    } catch (_) {
      // Offline mutations remain safely persisted in SQLite `outbox_mutations` for next retry
    } finally {
      _isFlushing = false;
    }
  }

  Future<int> syncRealtimeDelta({bool force = false}) async {
    _progressDebounce?.cancel();
    _progressDebounce = null;
    if (!ReaderQCoreBridge.instance.isInitialized) return 0;
    if (_isPullingDelta) return 0;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (!force && nowMs - _lastDeltaPullEpochMs < 6000) {
      unawaited(flushOutboxNow());
      return 0;
    }
    _isPullingDelta = true;
    _lastDeltaPullEpochMs = nowMs;
    try {
      final raw = await ReaderQCoreBridge.instance
          .invokeStream('sync_realtime_state')
          .result as Map<String, dynamic>?;
      IosWidgetBridgeService.instance.scheduleRefresh();
      return (raw?['updated_docs'] as num?)?.toInt() ?? 0;
    } catch (_) {
      return 0;
    } finally {
      _isPullingDelta = false;
    }
  }
}

final libraryRefreshTickProvider = StateProvider<int>((ref) => 0);

final libraryStatsProvider = FutureProvider<LibraryStats>((ref) async {
  await ref.watch(coreBootstrapProvider.future);
  ref.watch(libraryRefreshTickProvider);
  final raw = await ReaderQCoreBridge.instance.call('get_library_stats')
      as Map<String, dynamic>;
  return LibraryStats.fromJson(raw);
});

final tagStatsProvider = FutureProvider<List<TagStat>>((ref) async {
  await ref.watch(coreBootstrapProvider.future);
  ref.watch(libraryRefreshTickProvider);
  final list = await ReaderQCoreBridge.instance.call('get_tag_stats')
      as List<dynamic>;
  return list
      .map((e) => TagStat.fromJson(e as Map<String, dynamic>))
      .toList();
});

/// 100k+ Virtualized Document List Controller (keyset/offset paginated in 80-row chunks via Rust SQLite index)
class DocumentListState {
  final List<DocumentMeta> items;
  final bool isLoading;
  final bool isLoadingMore;
  final bool isFetchingCloudFeed;
  final bool hasMore;
  final String? error;

  const DocumentListState({
    this.items = const [],
    this.isLoading = false,
    this.isLoadingMore = false,
    this.isFetchingCloudFeed = false,
    this.hasMore = true,
    this.error,
  });

  DocumentListState copyWith({
    List<DocumentMeta>? items,
    bool? isLoading,
    bool? isLoadingMore,
    bool? isFetchingCloudFeed,
    bool? hasMore,
    String? error,
  }) {
    return DocumentListState(
      items: items ?? this.items,
      isLoading: isLoading ?? this.isLoading,
      isLoadingMore: isLoadingMore ?? this.isLoadingMore,
      isFetchingCloudFeed: isFetchingCloudFeed ?? this.isFetchingCloudFeed,
      hasMore: hasMore ?? this.hasMore,
      error: error,
    );
  }
}

class DocumentListNotifier extends StateNotifier<DocumentListState> {
  final Ref _ref;
  int _queryGeneration = 0;
  String? _nextFeedCloudCursor;
  int _lastFeedCloudRefreshMs = 0;
  bool _isPullingFeedCloud = false;
  static const int _pageSize = 80;

  DocumentListNotifier(this._ref)
      : super(const DocumentListState(isLoading: true));

  Future<void> refresh({bool forceCloudFeed = false}) async {
    if (!ReaderQCoreBridge.instance.isInitialized) return;
    final gen = ++_queryGeneration;
    final f = _ref.read(workspaceFilterProvider);
    state = state.copyWith(isLoading: true, error: null);
    try {
      final raw = await ReaderQCoreBridge.instance.call('query_documents', {
        'location': f.location,
        'category': f.category,
        'tag': f.tag,
        'search': f.search,
        'prioritize_inbox': f.prioritizeInbox,
        'limit': _pageSize,
        'offset': 0,
      }) as List<dynamic>;
      if (gen != _queryGeneration) return;
      final docs = raw
          .map((e) => DocumentMeta.fromJson(e as Map<String, dynamic>))
          .toList();
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final shouldPullFeedStream = f.location == 'feed' &&
          f.search.trim().isEmpty &&
          f.tag == null &&
          (forceCloudFeed ||
              docs.isEmpty ||
              nowMs - _lastFeedCloudRefreshMs > 90000);
      state = DocumentListState(
        items: docs,
        isLoading: false,
        isFetchingCloudFeed: shouldPullFeedStream || _isPullingFeedCloud,
        hasMore: docs.length >= _pageSize ||
            (f.location == 'feed' &&
                (_nextFeedCloudCursor?.isNotEmpty == true ||
                    shouldPullFeedStream)),
      );
      if (shouldPullFeedStream) {
        unawaited(_pullCloudFeedPage(resetCursor: true));
      }
    } catch (e) {
      if (gen != _queryGeneration) return;
      state = state.copyWith(isLoading: false, error: e.toString());
    }
  }

  Future<void> _pullCloudFeedPage({required bool resetCursor}) async {
    if (_isPullingFeedCloud || !ReaderQCoreBridge.instance.isInitialized) {
      return;
    }
    if (!resetCursor &&
        (_nextFeedCloudCursor == null || _nextFeedCloudCursor!.isEmpty)) {
      return;
    }
    _isPullingFeedCloud = true;
    if (mounted) {
      state = state.copyWith(isFetchingCloudFeed: true);
    }
    try {
      final cursorArg = resetCursor ? null : _nextFeedCloudCursor;
      final res = await ReaderQCoreBridge.instance.invokeStream(
        'fetch_feed_page',
        {if (cursorArg != null) 'cursor': cursorArg},
      ).result as Map<String, dynamic>?;
      final nextCur = res?['next_cursor']?.toString();
      _nextFeedCloudCursor =
          (nextCur != null && nextCur.isNotEmpty) ? nextCur : null;
      if (resetCursor) {
        _lastFeedCloudRefreshMs = DateTime.now().millisecondsSinceEpoch;
      }
      _ref.invalidate(libraryStatsProvider);
      if (!mounted) return;
      final f = _ref.read(workspaceFilterProvider);
      if (f.location == 'feed') {
        final targetLimit = state.items.length < _pageSize
            ? _pageSize
            : (state.items.length + _pageSize);
        final raw = await ReaderQCoreBridge.instance.call('query_documents', {
          'location': f.location,
          'category': f.category,
          'tag': f.tag,
          'search': f.search,
          'prioritize_inbox': f.prioritizeInbox,
          'limit': targetLimit,
          'offset': 0,
        }) as List<dynamic>;
        final docs = raw
            .map((e) => DocumentMeta.fromJson(e as Map<String, dynamic>))
            .toList();
        if (mounted && _ref.read(workspaceFilterProvider).location == 'feed') {
          state = state.copyWith(
            items: docs,
            isLoading: false,
            isLoadingMore: false,
            isFetchingCloudFeed: false,
            hasMore: docs.length >= targetLimit ||
                (_nextFeedCloudCursor != null &&
                    _nextFeedCloudCursor!.isNotEmpty),
          );
        }
      }
    } catch (_) {
      if (mounted) {
        state = state.copyWith(
          isFetchingCloudFeed: false,
          isLoadingMore: false,
        );
      }
    } finally {
      _isPullingFeedCloud = false;
    }
  }

  Future<void> loadMore() async {
    if (state.isLoading ||
        state.isLoadingMore ||
        state.isFetchingCloudFeed ||
        !state.hasMore) {
      return;
    }
    final gen = _queryGeneration;
    final f = _ref.read(workspaceFilterProvider);
    state = state.copyWith(isLoadingMore: true);
    try {
      final raw = await ReaderQCoreBridge.instance.call('query_documents', {
        'location': f.location,
        'category': f.category,
        'tag': f.tag,
        'search': f.search,
        'prioritize_inbox': f.prioritizeInbox,
        'limit': _pageSize,
        'offset': state.items.length,
      }) as List<dynamic>;
      if (gen != _queryGeneration) return;
      final more = raw
          .map((e) => DocumentMeta.fromJson(e as Map<String, dynamic>))
          .toList();
      final existingIds = state.items.map((d) => d.id).toSet();
      final deduped = more.where((d) => !existingIds.contains(d.id)).toList();
      final merged = [...state.items, ...deduped];
      final canPullMoreCloudFeed = f.location == 'feed' &&
          f.search.trim().isEmpty &&
          f.tag == null &&
          more.length < _pageSize &&
          _nextFeedCloudCursor != null &&
          _nextFeedCloudCursor!.isNotEmpty;
      state = state.copyWith(
        items: merged,
        isLoadingMore: canPullMoreCloudFeed,
        hasMore: more.length >= _pageSize || canPullMoreCloudFeed,
      );
      if (canPullMoreCloudFeed) {
        await _pullCloudFeedPage(resetCursor: false);
      }
    } catch (e) {
      if (gen != _queryGeneration) return;
      state = state.copyWith(isLoadingMore: false, error: e.toString());
    }
  }

  Future<void> moveDocumentsOptimistic(
      List<String> ids, String targetLocation) async {
    final idSet = ids.toSet();
    final filterLoc = _ref.read(workspaceFilterProvider).location;
    final shouldRemoveFromList = filterLoc == 'all'
        ? (targetLocation == 'archive' || targetLocation == 'trash')
        : filterLoc != targetLocation;
    if (shouldRemoveFromList) {
      state = state.copyWith(
        items: state.items.where((d) => !idSet.contains(d.id)).toList(),
      );
    } else {
      state = state.copyWith(
        items: state.items
            .map((d) =>
                idSet.contains(d.id) ? d.copyWith(location: targetLocation) : d)
            .toList(),
      );
    }
    if (ReaderQCoreBridge.instance.isInitialized) {
      await ReaderQCoreBridge.instance.call('move_documents', {
        'ids': ids,
        'location': targetLocation,
      });
    }
    _ref.read(libraryRefreshTickProvider.notifier).state++;
    unawaited(RealtimeSyncCoordinator.instance.flushOutboxNow());
    unawaited(IosWidgetBridgeService.instance.refreshNow());
  }

  Future<int> emptyAllTrash() async {
    final deleted =
        await ReaderQCoreBridge.instance.call('empty_trash') as int? ?? 0;
    await refresh();
    _ref.read(libraryRefreshTickProvider.notifier).state++;
    unawaited(RealtimeSyncCoordinator.instance.flushOutboxNow());
    return deleted;
  }

  void updateLocalProgress(String docId, double progress) {
    state = state.copyWith(
      items: state.items
          .map((d) => d.id == docId && progress > d.readingProgress
              ? d.copyWith(readingProgress: progress)
              : d)
          .toList(),
    );
  }

  void replaceDocumentMetaOptimistic(DocumentMeta updated) {
    state = state.copyWith(
      items: state.items
          .map((d) => d.id == updated.id ? updated : d)
          .toList(),
    );
  }
}

final documentListProvider =
    StateNotifierProvider<DocumentListNotifier, DocumentListState>((ref) {
  final notifier = DocumentListNotifier(ref);
  ref.watch(coreBootstrapProvider).whenData((_) => notifier.refresh());
  ref.listen<WorkspaceFilter>(workspaceFilterProvider, (prev, next) {
    if (prev?.location != next.location ||
        prev?.category != next.category ||
        prev?.tag != next.tag ||
        prev?.search != next.search ||
        prev?.prioritizeInbox != next.prioritizeInbox) {
      notifier.refresh();
    }
  });
  ref.listen<int>(libraryRefreshTickProvider, (_, __) => notifier.refresh());
  return notifier;
});

/// Currently Open Document & Streaming AI Blog State (with automatic cancellation on switch!)
class ActiveDocumentState {
  final String? selectedId;
  final DocumentFull? doc;
  final bool isLoadingBody;
  final bool isGeneratingBlog;
  final bool isCleaningNoise;
  final String? cleaningStatusLabel;
  final String? streamingBlogMarkdown;
  final String? error;
  final int? pendingJumpHighlightCharOffset;

  const ActiveDocumentState({
    this.selectedId,
    this.doc,
    this.isLoadingBody = false,
    this.isGeneratingBlog = false,
    this.isCleaningNoise = false,
    this.cleaningStatusLabel,
    this.streamingBlogMarkdown,
    this.error,
    this.pendingJumpHighlightCharOffset,
  });

  ActiveDocumentState copyWith({
    Object? selectedId = _sentinel,
    Object? doc = _sentinel,
    bool? isLoadingBody,
    bool? isGeneratingBlog,
    bool? isCleaningNoise,
    Object? cleaningStatusLabel = _sentinel,
    Object? streamingBlogMarkdown = _sentinel,
    Object? error = _sentinel,
    Object? pendingJumpHighlightCharOffset = _sentinel,
  }) {
    return ActiveDocumentState(
      selectedId: identical(selectedId, _sentinel)
          ? this.selectedId
          : selectedId as String?,
      doc: identical(doc, _sentinel) ? this.doc : doc as DocumentFull?,
      isLoadingBody: isLoadingBody ?? this.isLoadingBody,
      isGeneratingBlog: isGeneratingBlog ?? this.isGeneratingBlog,
      isCleaningNoise: isCleaningNoise ?? this.isCleaningNoise,
      cleaningStatusLabel: identical(cleaningStatusLabel, _sentinel)
          ? this.cleaningStatusLabel
          : cleaningStatusLabel as String?,
      streamingBlogMarkdown: identical(streamingBlogMarkdown, _sentinel)
          ? this.streamingBlogMarkdown
          : streamingBlogMarkdown as String?,
      error: identical(error, _sentinel) ? this.error : error as String?,
      pendingJumpHighlightCharOffset:
          identical(pendingJumpHighlightCharOffset, _sentinel)
              ? this.pendingJumpHighlightCharOffset
              : pendingJumpHighlightCharOffset as int?,
    );
  }
}

class ActiveDocumentNotifier extends StateNotifier<ActiveDocumentState> {
  final Ref _ref;
  void Function()? _cancelBlogStream;
  StreamSubscription<Map<String, dynamic>>? _blogSub;
  void Function()? _cancelCleanStream;
  StreamSubscription<Map<String, dynamic>>? _cleanSub;
  final Set<String> _inFlightHighlightIds = <String>{};
  final Set<String> _inFlightDeletedHighlightIds = <String>{};
  int _lastHighlightMicros = 0;

  ActiveDocumentNotifier(this._ref) : super(const ActiveDocumentState());

  String _nextOptimisticHighlightId() {
    var micros = DateTime.now().toUtc().microsecondsSinceEpoch;
    if (micros <= _lastHighlightMicros) {
      micros = _lastHighlightMicros + 1;
    }
    _lastHighlightMicros = micros;
    return 'local_$micros';
  }

  static List<HighlightItem> _sortHighlights(List<HighlightItem> items) {
    final sorted = List<HighlightItem>.from(items);
    sorted.sort((a, b) {
      final aLoc = a.locationStart ?? 999999999;
      final bLoc = b.locationStart ?? 999999999;
      if (aLoc != bLoc) return aLoc.compareTo(bLoc);
      return a.createdAt.compareTo(b.createdAt);
    });
    return sorted;
  }

  void _abortActiveStreams() {
    _cancelBlogStream?.call();
    _cancelBlogStream = null;
    _blogSub?.cancel();
    _blogSub = null;
    _cancelCleanStream?.call();
    _cancelCleanStream = null;
    _cleanSub?.cancel();
    _cleanSub = null;
  }

  Future<void> selectDocument(
    String? docId, {
    int? jumpToOffset,
    Map<String, dynamic>? seedMeta,
  }) async {
    _abortActiveStreams();
    // Flush any pending reading progress from the previously open article immediately!
    if (state.selectedId != null && state.selectedId != docId) {
      unawaited(RealtimeSyncCoordinator.instance.flushOutboxNow());
      _ref.read(duoVideoFullscreenProvider.notifier).state = false;
    }
    VideoPlayerCoordinator.instance.releaseIfNot(docId);
    if (docId == null || docId.isEmpty || docId.startsWith('sample_')) {
      _ref.read(duoVideoFullscreenProvider.notifier).state = false;
      state = const ActiveDocumentState();
      return;
    }

    // Opening a new article clears any previous post-archive undo banner
    _ref.read(lastArchivedDocProvider.notifier).state = null;
    _ref.read(homeCompanionRetainedAfterTriageProvider.notifier).state = false;

    if (state.selectedId != docId) {
      _ref.read(duoReaderViewModeProvider.notifier).state = 'reader';
      _ref.read(duoReaderPickerModeProvider.notifier).state = false;
    }
    _ref.read(lastReadDocumentIdProvider.notifier).state = docId;

    state = ActiveDocumentState(
      selectedId: docId,
      isLoadingBody: true,
      pendingJumpHighlightCharOffset: jumpToOffset,
    );

    try {
      // 1. Instant 0ms local SQLite read first!
      Map<String, dynamic>? localRaw = await ReaderQCoreBridge.instance
          .call('get_document_full', {'id': docId}) as Map<String, dynamic>?;
      if (state.selectedId != docId) return;

      // 1b. If opened from iOS Home Screen Widget before full sync, seed metadata in 0ms!
      if (localRaw == null && seedMeta != null && seedMeta.isNotEmpty) {
        final seededPayload = Map<String, dynamic>.from(seedMeta);
        seededPayload['id'] = docId;
        localRaw = await ReaderQCoreBridge.instance
            .call('seed_document_stub', seededPayload) as Map<String, dynamic>?;
        if (state.selectedId != docId) return;
        if (localRaw != null) {
          _ref.read(libraryRefreshTickProvider.notifier).state++;
        }
      }

      final hadLocalMeta = localRaw != null;
      if (localRaw != null) {
        final full = DocumentFull.fromJson(localRaw);
        final needsNetworkBody =
            !full.meta.hasBody && !docId.startsWith('rw_book_');
        state = state.copyWith(
          doc: full,
          isLoadingBody: needsNetworkBody,
        );
        if (!needsNetworkBody) return;
      }

      // 2. Fetch body + OSS cloud assets asynchronously only if missing locally
      final task = ReaderQCoreBridge.instance
          .invokeStream('fetch_document_body', {'id': docId});
      final fetchedRaw = await task.result as Map<String, dynamic>?;
      if (state.selectedId != docId) return;
      if (fetchedRaw != null) {
        state = state.copyWith(
          doc: DocumentFull.fromJson(fetchedRaw),
          isLoadingBody: false,
        );
        if (!hadLocalMeta) {
          _ref.read(libraryRefreshTickProvider.notifier).state++;
        }
      } else {
        state = state.copyWith(isLoadingBody: false);
      }
    } catch (e) {
      if (state.selectedId != docId) return;
      state = state.copyWith(isLoadingBody: false, error: e.toString());
    }
  }

  /// On-demand ONLY AI blog generation (never auto-fires silently on open!).
  Future<void> generateAiBlog({bool force = false}) async {
    final current = state.doc;
    if (current == null || state.isGeneratingBlog) return;
    if (!force &&
        current.blogMarkdown != null &&
        current.blogMarkdown!.trim().isNotEmpty) {
      return;
    }

    _abortActiveStreams();
    final targetId = current.meta.id;
    state = state.copyWith(
      isGeneratingBlog: true,
      streamingBlogMarkdown: '',
      error: null,
    );

    final streamTask =
        ReaderQCoreBridge.instance.invokeStream('stream_ai_blog', {
      'id': targetId,
    });
    _cancelBlogStream = streamTask.cancel;

    _blogSub = streamTask.events.listen((evt) {
      if (state.selectedId != targetId) return;
      if (evt['event'] == 'chunk' && evt['doc_id'] == targetId) {
        state = state.copyWith(
          streamingBlogMarkdown: (evt['markdown'] ?? '').toString(),
        );
      }
    });

    try {
      final finalRaw = await streamTask.result as Map<String, dynamic>?;
      if (state.selectedId != targetId) return;
      if (finalRaw != null) {
        state = state.copyWith(
          doc: DocumentFull.fromJson(finalRaw),
          isGeneratingBlog: false,
          streamingBlogMarkdown: null,
        );
        _ref.read(libraryRefreshTickProvider.notifier).state++;
      } else {
        state = state.copyWith(isGeneratingBlog: false);
      }
    } catch (e) {
      if (state.selectedId != targetId) return;
      state = state.copyWith(
        isGeneratingBlog: false,
        streamingBlogMarkdown: null,
        error: e.toString(),
      );
    }
  }

  /// Invokes Codex Agent (or instant cache activation when `!force && hasCleanCache`)
  /// to surgically exclude scraped web-chrome, menus, counters, and promotional ads.
  Future<DocumentFull?> cleanActiveArticleNoise({bool force = false}) async {
    final current = state.doc;
    if (current == null || state.isCleaningNoise) return current;
    final targetId = current.meta.id;

    if (!force && current.hasCleanCache && !current.isCleaned) {
      return toggleActiveArticleCleanMode(true);
    }

    _cancelCleanStream?.call();
    _cancelCleanStream = null;
    await _cleanSub?.cancel();
    _cleanSub = null;

    state = state.copyWith(
      isCleaningNoise: true,
      cleaningStatusLabel: '✨ Codex 智能体正在剔除站点导航与推广噪音…',
      error: null,
    );

    if (!ReaderQCoreBridge.instance.isInitialized) {
      final mocked = current.copyWith(
        isCleaned: true,
        hasCleanCache: true,
        cleanInspected: true,
        cleanedRemovedCount:
            current.cleanedRemovedCount > 0 ? current.cleanedRemovedCount : 1,
        cleanSummaryReason: '已剔除无关栏目与推广噪音',
      );
      state = state.copyWith(
        doc: mocked,
        isCleaningNoise: false,
        cleaningStatusLabel: null,
      );
      return mocked;
    }

    final streamTask =
        ReaderQCoreBridge.instance.invokeStream('clean_article_noise', {
      'document_id': targetId,
      'force': force,
    });
    _cancelCleanStream = streamTask.cancel;

    _cleanSub = streamTask.events.listen((evt) {
      if (state.selectedId != targetId) return;
      final ev = evt['event']?.toString();
      if (ev == 'status') {
        final lbl = evt['label']?.toString().trim() ?? '';
        if (lbl.isNotEmpty) {
          state = state.copyWith(cleaningStatusLabel: lbl);
        }
      } else if (ev == 'tool_step') {
        final step = evt['step'];
        if (step is Map && step['label'] != null) {
          final lbl = step['label'].toString().trim();
          if (lbl.isNotEmpty) {
            state = state.copyWith(cleaningStatusLabel: lbl);
          }
        }
      }
    });

    try {
      final finalRaw = await streamTask.result as Map<String, dynamic>?;
      if (state.selectedId != targetId) return null;
      if (finalRaw != null) {
        final updated = DocumentFull.fromJson(finalRaw);
        state = state.copyWith(
          doc: updated,
          isCleaningNoise: false,
          cleaningStatusLabel: null,
        );
        return updated;
      } else {
        state = state.copyWith(
          isCleaningNoise: false,
          cleaningStatusLabel: null,
        );
        return state.doc;
      }
    } catch (e) {
      if (state.selectedId != targetId) return null;
      state = state.copyWith(
        isCleaningNoise: false,
        cleaningStatusLabel: null,
        error: e.toString(),
      );
      return null;
    }
  }

  /// 0ms reversible switch between Purified (`active: true`) and Original Uncleaned (`active: false`) AST blocks.
  Future<DocumentFull?> toggleActiveArticleCleanMode(bool active) async {
    final current = state.doc;
    if (current == null) return null;
    final targetId = current.meta.id;

    if (!ReaderQCoreBridge.instance.isInitialized) {
      final toggled = current.copyWith(isCleaned: active);
      state = state.copyWith(doc: toggled);
      return toggled;
    }

    final raw = await ReaderQCoreBridge.instance.call(
      'toggle_article_clean_mode',
      {
        'document_id': targetId,
        'active': active,
      },
    ) as Map<String, dynamic>?;
    if (state.selectedId != targetId || raw == null) return state.doc;
    final updated = DocumentFull.fromJson(raw);
    state = state.copyWith(doc: updated);
    return updated;
  }

  @protected
  bool get isCoreBridgeReady => ReaderQCoreBridge.instance.isInitialized;

  @protected
  Future<dynamic> callCoreBridge(
    String method,
    Map<String, dynamic> payload,
  ) {
    return ReaderQCoreBridge.instance.call(method, payload);
  }

  Future<HighlightItem?> createHighlight({
    required String text,
    String note = '',
    String color = 'yellow',
    int? locationStart,
    int? locationEnd,
    List<String> tags = const [],
  }) async {
    final d = state.doc;
    if (d == null) return null;
    final docId = d.meta.id;
    final previousMeta = d.meta;
    final hlId = _nextOptimisticHighlightId();
    final nowIso = DateTime.now().toUtc().toIso8601String();

    final effectiveTags = <String>[];
    for (final raw in tags) {
      final clean = raw.trim();
      if (clean.isEmpty) continue;
      if (!effectiveTags.any((t) => t.toLowerCase() == clean.toLowerCase())) {
        effectiveTags.add(clean);
      }
    }
    final autoReaderqTag = _ref.read(settingsProvider).autoAddReaderqTag;
    if (autoReaderqTag &&
        !effectiveTags.any((t) => t.toLowerCase() == 'readerq')) {
      effectiveTags.add('readerq');
    }

    final optimisticHl = HighlightItem(
      id: hlId,
      documentId: docId,
      text: text,
      note: note,
      color: color,
      locationStart: locationStart,
      locationEnd: locationEnd,
      createdAt: nowIso,
      tags: effectiveTags,
      documentTitle: d.meta.title,
      documentAuthor: d.meta.author,
      sourceUrl: d.meta.sourceUrl ?? d.meta.url,
    );

    // 0ms synchronous optimistic update: paint highlight spans + update top `AI·N` & left `✏️ N` immediately!
    final optimisticHls = _sortHighlights([...d.highlights, optimisticHl]);
    final optimisticMeta = d.meta.copyWith(
      highlightsCount: optimisticHls.length,
      lastHighlightedAt: nowIso,
      lastActivityAt: nowIso,
    );
    state = state.copyWith(
      doc: d.copyWith(
        highlights: optimisticHls,
        meta: optimisticMeta,
      ),
    );
    _ref
        .read(documentListProvider.notifier)
        .replaceDocumentMetaOptimistic(optimisticMeta);

    if (!isCoreBridgeReady) {
      return optimisticHl;
    }

    _inFlightHighlightIds.add(hlId);
    try {
      final listRaw = await callCoreBridge('create_highlight', {
        'id': hlId,
        'document_id': docId,
        'text': text,
        'note': note,
        'color': color,
        'location_start': locationStart,
        'location_end': locationEnd,
        'tags': effectiveTags,
      }) as List<dynamic>;
      final persistedHls = listRaw
          .map((e) => HighlightItem.fromJson(e as Map<String, dynamic>))
          .toList();
      _inFlightHighlightIds.remove(hlId);

      final curDoc = state.doc;
      if (mounted && curDoc != null && curDoc.meta.id == docId) {
        final persistedIds = persistedHls.map((h) => h.id).toSet();
        final stillInFlight = curDoc.highlights.where(
          (h) =>
              _inFlightHighlightIds.contains(h.id) &&
              !persistedIds.contains(h.id),
        );
        final mergedHls = _sortHighlights([
          ...persistedHls
              .where((h) => !_inFlightDeletedHighlightIds.contains(h.id)),
          ...stillInFlight,
        ]);
        final syncedMeta = curDoc.meta.copyWith(
          highlightsCount: mergedHls.length,
          lastHighlightedAt: nowIso,
          lastActivityAt: nowIso,
        );
        state = state.copyWith(
          doc: curDoc.copyWith(
            highlights: mergedHls,
            meta: syncedMeta,
          ),
        );
        _ref
            .read(documentListProvider.notifier)
            .replaceDocumentMetaOptimistic(syncedMeta);
      }
      _ref.read(libraryRefreshTickProvider.notifier).state++;
      unawaited(RealtimeSyncCoordinator.instance.flushOutboxNow());
      unawaited(IosWidgetBridgeService.instance.refreshNow());
      return persistedHls.where((h) => h.id == hlId).firstOrNull ??
          optimisticHl;
    } catch (_) {
      // Persistence failed: immediately roll back the unsaved optimistic highlight so the reader
      // never leaves a phantom highlight on screen that vanishes on reopen.
      _inFlightHighlightIds.remove(hlId);
      final curDoc = state.doc;
      if (mounted && curDoc != null && curDoc.meta.id == docId) {
        final rolledBackHls =
            curDoc.highlights.where((h) => h.id != hlId).toList();
        final rolledBackMeta = curDoc.meta.copyWith(
          highlightsCount: rolledBackHls.length,
          lastHighlightedAt: previousMeta.lastHighlightedAt,
          lastActivityAt: previousMeta.lastActivityAt,
        );
        state = state.copyWith(
          doc: curDoc.copyWith(
            highlights: rolledBackHls,
            meta: rolledBackMeta,
          ),
        );
        _ref
            .read(documentListProvider.notifier)
            .replaceDocumentMetaOptimistic(rolledBackMeta);
      }
      rethrow;
    } finally {
      _inFlightHighlightIds.remove(hlId);
    }
  }

  Future<void> updateHighlight({
    required String highlightId,
    String? text,
    required String note,
    required String color,
    required List<String> tags,
  }) async {
    final d = state.doc;
    if (d == null) return;
    final docId = d.meta.id;
    final previousHl =
        d.highlights.where((h) => h.id == highlightId).firstOrNull;
    final previousMeta = d.meta;
    final nowIso = DateTime.now().toUtc().toIso8601String();

    // 0ms synchronous optimistic update
    final optimisticHls = d.highlights.map((h) {
      if (h.id != highlightId) return h;
      return h.copyWith(text: text, note: note, color: color, tags: tags);
    }).toList();
    final optimisticMeta = d.meta.copyWith(
      lastHighlightedAt: nowIso,
      lastActivityAt: nowIso,
    );
    state = state.copyWith(
      doc: d.copyWith(
        highlights: optimisticHls,
        meta: optimisticMeta,
      ),
    );
    _ref
        .read(documentListProvider.notifier)
        .replaceDocumentMetaOptimistic(optimisticMeta);

    if (!isCoreBridgeReady) {
      return;
    }

    try {
      final listRaw = await callCoreBridge('update_highlight', {
        'id': highlightId,
        if (text != null && text.trim().isNotEmpty) 'text': text,
        'note': note,
        'color': color,
        'tags': tags,
      }) as List<dynamic>;
      final persistedHls = listRaw
          .map((e) => HighlightItem.fromJson(e as Map<String, dynamic>))
          .toList();
      final curDoc = state.doc;
      if (mounted &&
          curDoc != null &&
          curDoc.meta.id == docId &&
          persistedHls.isNotEmpty) {
        final persistedIds = persistedHls.map((h) => h.id).toSet();
        final stillInFlight = curDoc.highlights.where(
          (h) =>
              _inFlightHighlightIds.contains(h.id) &&
              !persistedIds.contains(h.id),
        );
        final mergedHls = _sortHighlights([
          ...persistedHls
              .where((h) => !_inFlightDeletedHighlightIds.contains(h.id)),
          ...stillInFlight,
        ]);
        state = state.copyWith(
          doc: curDoc.copyWith(
            highlights: mergedHls,
            meta: curDoc.meta.copyWith(
              lastHighlightedAt: nowIso,
              lastActivityAt: nowIso,
            ),
          ),
        );
      }
      _ref.read(libraryRefreshTickProvider.notifier).state++;
      unawaited(RealtimeSyncCoordinator.instance.flushOutboxNow());
      unawaited(IosWidgetBridgeService.instance.refreshNow());
    } catch (_) {
      final curDoc = state.doc;
      if (mounted && curDoc != null && curDoc.meta.id == docId) {
        final rolledBackHls = previousHl == null
            ? curDoc.highlights
            : curDoc.highlights
                .map((h) => h.id == highlightId ? previousHl : h)
                .toList();
        final rolledBackMeta = curDoc.meta.copyWith(
          lastHighlightedAt: previousMeta.lastHighlightedAt,
          lastActivityAt: previousMeta.lastActivityAt,
        );
        state = state.copyWith(
          doc: curDoc.copyWith(
            highlights: rolledBackHls,
            meta: rolledBackMeta,
          ),
        );
        _ref
            .read(documentListProvider.notifier)
            .replaceDocumentMetaOptimistic(rolledBackMeta);
      }
      rethrow;
    }
  }

  Future<void> deleteHighlight(String highlightId) async {
    final d = state.doc;
    if (d == null) return;
    final docId = d.meta.id;
    final removedHl =
        d.highlights.where((h) => h.id == highlightId).firstOrNull;

    // 0ms synchronous optimistic removal
    final optimisticHls =
        d.highlights.where((h) => h.id != highlightId).toList();
    final optimisticMeta =
        d.meta.copyWith(highlightsCount: optimisticHls.length);
    state = state.copyWith(
      doc: d.copyWith(
        highlights: optimisticHls,
        meta: optimisticMeta,
      ),
    );
    _ref
        .read(documentListProvider.notifier)
        .replaceDocumentMetaOptimistic(optimisticMeta);

    if (!isCoreBridgeReady) {
      return;
    }

    _inFlightDeletedHighlightIds.add(highlightId);
    try {
      final listRaw = await callCoreBridge(
          'delete_highlight', {'id': highlightId}) as List<dynamic>;
      final persistedHls = listRaw
          .map((e) => HighlightItem.fromJson(e as Map<String, dynamic>))
          .toList();
      _inFlightDeletedHighlightIds.remove(highlightId);

      final curDoc = state.doc;
      if (mounted && curDoc != null && curDoc.meta.id == docId) {
        final persistedIds = persistedHls.map((h) => h.id).toSet();
        final stillInFlight = curDoc.highlights.where(
          (h) =>
              _inFlightHighlightIds.contains(h.id) &&
              !persistedIds.contains(h.id),
        );
        final mergedHls = _sortHighlights([
          ...persistedHls
              .where((h) => !_inFlightDeletedHighlightIds.contains(h.id)),
          ...stillInFlight,
        ]);
        final syncedMeta =
            curDoc.meta.copyWith(highlightsCount: mergedHls.length);
        state = state.copyWith(
          doc: curDoc.copyWith(
            highlights: mergedHls,
            meta: syncedMeta,
          ),
        );
        _ref
            .read(documentListProvider.notifier)
            .replaceDocumentMetaOptimistic(syncedMeta);
      }
      _ref.read(libraryRefreshTickProvider.notifier).state++;
      unawaited(RealtimeSyncCoordinator.instance.flushOutboxNow());
      unawaited(IosWidgetBridgeService.instance.refreshNow());
    } catch (_) {
      _inFlightDeletedHighlightIds.remove(highlightId);
      final curDoc = state.doc;
      if (mounted &&
          curDoc != null &&
          curDoc.meta.id == docId &&
          removedHl != null &&
          !curDoc.highlights.any((h) => h.id == highlightId)) {
        final restoredHls = _sortHighlights([...curDoc.highlights, removedHl]);
        final restoredMeta =
            curDoc.meta.copyWith(highlightsCount: restoredHls.length);
        state = state.copyWith(
          doc: curDoc.copyWith(
            highlights: restoredHls,
            meta: restoredMeta,
          ),
        );
        _ref
            .read(documentListProvider.notifier)
            .replaceDocumentMetaOptimistic(restoredMeta);
      }
      rethrow;
    } finally {
      _inFlightDeletedHighlightIds.remove(highlightId);
    }
  }

  void setLocalMetaLocation(String targetLocation) {
    final d = state.doc;
    if (d == null) return;
    state = state.copyWith(
      doc: d.copyWith(meta: d.meta.copyWith(location: targetLocation)),
    );
  }

  Future<void> reloadActiveMetaSilently() async {
    final curId = state.selectedId;
    final curDoc = state.doc;
    if (curId == null || curDoc == null || !ReaderQCoreBridge.instance.isInitialized) {
      return;
    }
    try {
      final localRaw = await ReaderQCoreBridge.instance
          .call('get_document_full', {'id': curId}) as Map<String, dynamic>?;
      if (localRaw == null || state.selectedId != curId) return;
      final refreshed = DocumentFull.fromJson(localRaw);
      state = state.copyWith(
        doc: curDoc.copyWith(
          meta: refreshed.meta,
          highlights: refreshed.highlights,
        ),
      );
    } catch (_) {}
  }

  Future<DocumentMeta?> updateDocumentMetadata({
    String? title,
    String? author,
    String? summary,
    String? notes,
    List<String>? tags,
  }) async {
    final d = state.doc;
    if (d == null) return null;
    final payload = <String, dynamic>{'id': d.meta.id};
    if (title != null) payload['title'] = title;
    if (author != null) payload['author'] = author;
    if (summary != null) payload['summary'] = summary;
    if (notes != null) payload['notes'] = notes;
    if (tags != null) payload['tags'] = tags;

    final raw = await ReaderQCoreBridge.instance.call(
      'update_document_metadata',
      payload,
    ) as Map<String, dynamic>;
    final updatedMeta = DocumentMeta.fromJson(raw);
    if (state.doc?.meta.id == updatedMeta.id) {
      state = state.copyWith(doc: state.doc!.copyWith(meta: updatedMeta));
    }
    _ref
        .read(documentListProvider.notifier)
        .replaceDocumentMetaOptimistic(updatedMeta);
    _ref.invalidate(tagStatsProvider);
    unawaited(RealtimeSyncCoordinator.instance.flushOutboxNow());
    return updatedMeta;
  }

  void clearJumpOffset() {
    if (state.pendingJumpHighlightCharOffset != null) {
      state = state.copyWith(pendingJumpHighlightCharOffset: null);
    }
  }
}

final activeDocumentProvider =
    StateNotifierProvider<ActiveDocumentNotifier, ActiveDocumentState>(
        (ref) => ActiveDocumentNotifier(ref));

/// Background Readwise 100k+ Checkpointed Sync Controller
class SyncController extends StateNotifier<SyncProgressState> {
  final Ref _ref;
  StreamSubscription<Map<String, dynamic>>? _sub;

  SyncController(this._ref) : super(const SyncProgressState());

  Future<void> startSync({bool full = false}) async {
    if (state.isSyncing) return;
    final isDesktop =
        !kIsWeb && (Platform.isMacOS || Platform.isWindows || Platform.isLinux);
    final task = ReaderQCoreBridge.instance.invokeStream('sync_readwise', {
      'full': full,
      'is_desktop': isDesktop,
    });

    state = SyncProgressState(
      isSyncing: true,
      phase: 'starting',
      cancelFn: task.cancel,
    );

    int lastUiTickMs = 0;
    int lastStatusRefreshMs = 0;
    int lastLibraryRefreshMs = 0;
    bool didFirstBatchRefresh = false;

    _sub?.cancel();
    _sub = task.events.listen((evt) {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final d = evt['data'] as Map<String, dynamic>? ?? const {};
      final nextPhase = (d['phase'] ?? 'syncing').toString();
      final nextBucket = d['bucket']?.toString();
      final nextFetched = (d['fetched'] as num?)?.toInt() ?? 0;
      final nextTotal = (d['total'] as num?)?.toInt() ?? 0;

      if (nextPhase != state.phase ||
          nextBucket != state.activeBucket ||
          nowMs - lastUiTickMs >= 200) {
        lastUiTickMs = nowMs;
        state = state.copyWith(
          isSyncing: true,
          phase: nextPhase,
          activeBucket: nextBucket,
          fetched: nextFetched,
          total: nextTotal,
        );
      }

      // Live 450ms refresh of Settings SQLite KPIs (1ms WAL read — numbers jump in real time!)
      if (nowMs - lastStatusRefreshMs >= 450) {
        lastStatusRefreshMs = nowMs;
        _ref.read(syncStatusRefreshTickProvider.notifier).state++;
      }

      // Refresh visible browse lists periodically without janking scroll
      if (nextFetched > 0 &&
          (!didFirstBatchRefresh || nowMs - lastLibraryRefreshMs >= 3200)) {
        didFirstBatchRefresh = true;
        lastLibraryRefreshMs = nowMs;
        _ref.read(libraryRefreshTickProvider.notifier).state++;
      }
    });

    try {
      final res = await task.result as Map<String, dynamic>? ?? const {};
      final docsN = res['documents_synced'] ?? 0;
      final hlsN = res['highlights_synced'] ?? 0;
      state = SyncProgressState(
        isSyncing: false,
        phase: 'done',
        lastResultSummary: '已同步 $docsN 篇文档 / $hlsN 条高亮',
      );
      _ref.read(syncStatusRefreshTickProvider.notifier).state++;
      _ref.read(libraryRefreshTickProvider.notifier).state++;
      unawaited(IosWidgetBridgeService.instance.refreshNow());
    } catch (e) {
      state = SyncProgressState(
        isSyncing: false,
        phase: 'error',
        error: e.toString(),
      );
      _ref.read(syncStatusRefreshTickProvider.notifier).state++;
      _ref.read(libraryRefreshTickProvider.notifier).state++;
      unawaited(IosWidgetBridgeService.instance.refreshNow());
    }
  }

  /// Active Offline Downloader / Single-Bucket Backfill (`inbox | later | archive | feed`).
  Future<void> startBucketOfflineSync(
    String bucket, {
    bool downloadBodies = true,
  }) async {
    if (state.isSyncing) return;
    final task = ReaderQCoreBridge.instance.invokeStream('sync_bucket_offline', {
      'bucket': bucket,
      'download_bodies': downloadBodies,
    });

    state = SyncProgressState(
      isSyncing: true,
      phase: 'offline_bucket',
      activeBucket: bucket,
      cancelFn: task.cancel,
    );

    int lastUiTickMs = 0;
    int lastStatusRefreshMs = 0;
    int lastLibraryRefreshMs = 0;

    _sub?.cancel();
    _sub = task.events.listen((evt) {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final d = evt['data'] as Map<String, dynamic>? ?? const {};
      final nextFetched = (d['fetched'] as num?)?.toInt() ?? 0;
      final nextTotal = (d['total'] as num?)?.toInt() ?? 0;

      if (nowMs - lastUiTickMs >= 180) {
        lastUiTickMs = nowMs;
        state = state.copyWith(
          isSyncing: true,
          phase: 'offline_bucket',
          activeBucket: bucket,
          fetched: nextFetched,
          total: nextTotal,
        );
      }
      if (nowMs - lastStatusRefreshMs >= 450) {
        lastStatusRefreshMs = nowMs;
        _ref.read(syncStatusRefreshTickProvider.notifier).state++;
      }
      if (nextFetched > 0 && nowMs - lastLibraryRefreshMs >= 2800) {
        lastLibraryRefreshMs = nowMs;
        _ref.read(libraryRefreshTickProvider.notifier).state++;
      }
    });

    try {
      await task.result;
      state = const SyncProgressState(
        isSyncing: false,
        phase: 'done',
        lastResultSummary: '已完成分组离线全文同步',
      );
    } catch (e) {
      state = SyncProgressState(
        isSyncing: false,
        phase: 'error',
        error: e.toString(),
      );
    } finally {
      _ref.read(syncStatusRefreshTickProvider.notifier).state++;
      _ref.read(libraryRefreshTickProvider.notifier).state++;
      unawaited(IosWidgetBridgeService.instance.refreshNow());
    }
  }

  /// Automatic Background Guardian: checks all enabled Offline Document switches (`Inbox` ON by default)
  /// and downloads 100% of any missing full-text bodies!
  Future<void> ensureEnabledOfflineBucketsIfNeeded() async {
    if (state.isSyncing || !ReaderQCoreBridge.instance.isInitialized) return;
    final s = _ref.read(settingsProvider);
    final token = (s.readwiseToken ?? '').trim();
    if (token.isEmpty) return;

    final isDesktop =
        !kIsWeb && (Platform.isMacOS || Platform.isWindows || Platform.isLinux);
    final status = await ReaderQCoreBridge.instance
        .call('get_offline_and_sync_status') as Map<String, dynamic>?;
    if (state.isSyncing || status == null) return;

    final buckets =
        (status['buckets'] as Map?)?.cast<String, dynamic>() ?? const {};
    bool bucketNeedsCompletion(String key, bool enabled) {
      if (!enabled) return false;
      final b = (buckets[key] as Map?)?.cast<String, dynamic>();
      final tot = (b?['total_meta'] as num?)?.toInt() ?? 0;
      final dl = (b?['downloaded_bodies'] as num?)?.toInt() ?? 0;
      return tot == 0 || dl < tot;
    }

    final effInbox = (isDesktop && s.desktopMirrorAllBodies) || s.offlineInbox;
    final effLater = (isDesktop && s.desktopMirrorAllBodies) || s.offlineLater;
    final effArchive =
        (isDesktop && s.desktopMirrorAllBodies) || s.offlineArchive;
    final effFeed = s.offlineFeed;
    final needsReconcile = status['needs_curated_reconcile'] == true;
    final needsHighlights = status['needs_highlights_alignment'] == true;

    if (!bucketNeedsCompletion('inbox', effInbox) &&
        !bucketNeedsCompletion('later', effLater) &&
        !bucketNeedsCompletion('archive', effArchive) &&
        !bucketNeedsCompletion('feed', effFeed) &&
        !needsReconcile &&
        !needsHighlights) {
      return;
    }

    final task = ReaderQCoreBridge.instance.invokeStream(
      'ensure_enabled_offline_buckets',
      {'is_desktop': isDesktop},
    );
    state = SyncProgressState(
      isSyncing: true,
      phase: needsReconcile ? 'reconcile' : 'offline_bucket',
      activeBucket: effInbox ? 'inbox' : 'later',
      cancelFn: task.cancel,
    );

    int lastUiTickMs = 0;
    int lastStatusRefreshMs = 0;
    int lastLibraryRefreshMs = 0;

    _sub?.cancel();
    _sub = task.events.listen((evt) {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final d = evt['data'] as Map<String, dynamic>? ?? const {};
      final nextPhase = (d['phase'] ?? state.phase).toString();
      final nextBucket = d['bucket']?.toString() ?? state.activeBucket;
      final nextFetched = (d['fetched'] as num?)?.toInt() ?? 0;
      final nextTotal = (d['total'] as num?)?.toInt() ?? 0;
      if (nowMs - lastUiTickMs >= 200) {
        lastUiTickMs = nowMs;
        state = state.copyWith(
          isSyncing: true,
          phase: nextPhase,
          activeBucket: nextBucket,
          fetched: nextFetched,
          total: nextTotal,
        );
      }
      if (nowMs - lastStatusRefreshMs >= 450) {
        lastStatusRefreshMs = nowMs;
        _ref.read(syncStatusRefreshTickProvider.notifier).state++;
      }
      if (nextFetched > 0 && nowMs - lastLibraryRefreshMs >= 2800) {
        lastLibraryRefreshMs = nowMs;
        _ref.read(libraryRefreshTickProvider.notifier).state++;
      }
    });

    try {
      await task.result;
      state = const SyncProgressState(
        isSyncing: false,
        phase: 'done',
        lastResultSummary: '已自动补齐离线全文缓存',
      );
    } catch (e) {
      state = SyncProgressState(
        isSyncing: false,
        phase: 'error',
        error: e.toString(),
      );
    } finally {
      _ref.read(syncStatusRefreshTickProvider.notifier).state++;
      _ref.read(libraryRefreshTickProvider.notifier).state++;
      unawaited(IosWidgetBridgeService.instance.refreshNow());
    }
  }

  /// Dedicated 1-tap Readwise V2 Highlights Backfill (`补齐划线`).
  Future<void> startHighlightsBackfill() async {
    if (state.isSyncing || !ReaderQCoreBridge.instance.isInitialized) return;
    final task =
        ReaderQCoreBridge.instance.invokeStream('sync_highlights_backfill');
    state = SyncProgressState(
      isSyncing: true,
      phase: 'highlights',
      cancelFn: task.cancel,
    );

    int lastUiTickMs = 0;
    int lastStatusRefreshMs = 0;

    _sub?.cancel();
    _sub = task.events.listen((evt) {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final d = evt['data'] as Map<String, dynamic>? ?? const {};
      final nextFetched = (d['fetched'] as num?)?.toInt() ?? 0;
      final nextTotal = (d['total'] as num?)?.toInt() ?? 0;
      if (nowMs - lastUiTickMs >= 200) {
        lastUiTickMs = nowMs;
        state = state.copyWith(
          isSyncing: true,
          phase: 'highlights',
          fetched: nextFetched,
          total: nextTotal,
        );
      }
      if (nowMs - lastStatusRefreshMs >= 450) {
        lastStatusRefreshMs = nowMs;
        _ref.read(syncStatusRefreshTickProvider.notifier).state++;
      }
    });

    try {
      final res = await task.result as Map<String, dynamic>? ?? const {};
      final hlsN = res['highlights_synced'] ?? 0;
      state = SyncProgressState(
        isSyncing: false,
        phase: 'done',
        lastResultSummary: '已补齐 $hlsN 条划线批注',
      );
    } catch (e) {
      state = SyncProgressState(
        isSyncing: false,
        phase: 'error',
        error: e.toString(),
      );
    } finally {
      _ref.read(syncStatusRefreshTickProvider.notifier).state++;
      _ref.read(libraryRefreshTickProvider.notifier).state++;
      unawaited(IosWidgetBridgeService.instance.refreshNow());
    }
  }

  void cancelSync() {
    state.cancelFn?.call();
  }
}

final syncStatusRefreshTickProvider = StateProvider<int>((ref) => 0);

final syncControllerProvider =
    StateNotifierProvider<SyncController, SyncProgressState>(
        (ref) => SyncController(ref));

final offlineSyncStatusProvider =
    FutureProvider<Map<String, dynamic>>((ref) async {
  ref.watch(libraryRefreshTickProvider);
  ref.watch(syncStatusRefreshTickProvider);
  ref.watch(settingsProvider.select((s) =>
      '${s.offlineInbox}|${s.offlineLater}|${s.offlineArchive}|${s.offlineFeed}'));
  if (!ReaderQCoreBridge.instance.isInitialized) {
    return const <String, dynamic>{};
  }
  final raw = await ReaderQCoreBridge.instance.call('get_offline_and_sync_status')
      as Map<String, dynamic>?;
  return raw ?? const <String, dynamic>{};
});

/// Unified triage flow when updating the currently open document's location:
/// - `archive` / `trash`: Immediately pushes state to Readwise V3, exits the current article, and routes:
///     * Folded outer screen / compact phone -> `home` (`探索` gallery)
///     * Unfolded inner screen / split 2-pane workspace -> `library` (`标准列表` on left + transparent frosted-glass `"请选择下一篇您喜爱的文章"` on right!)
/// - `later` / `new`: Updates status & pushes to Readwise V3 immediately while keeping the reader in place.
Future<void> triageOpenDocument(
  WidgetRef ref, {
  required DocumentMeta doc,
  required String targetLocation,
  required bool isSplitTwoPaneStage,
}) async {
  final isExitAction =
      targetLocation == 'archive' || targetLocation == 'trash';

  if (targetLocation == 'archive') {
    ReaderHaptics.confirmSuccess();
    ref.read(lastArchivedDocProvider.notifier).state = ArchivedUndoSnapshot(
      id: doc.id,
      title: doc.title,
      previousLocation: doc.location == 'archive' ? 'new' : doc.location,
    );
  } else if (targetLocation == 'trash') {
    ReaderHaptics.mediumConfirm();
    ref.read(lastArchivedDocProvider.notifier).state = null;
  } else {
    ReaderHaptics.mediumConfirm();
  }

  if (!isExitAction) {
    ref.read(activeDocumentProvider.notifier).setLocalMetaLocation(targetLocation);
    await ref
        .read(documentListProvider.notifier)
        .moveDocumentsOptimistic([doc.id], targetLocation);
    return;
  }

  // Exit current article & route cleanly by screen posture while preserving
  // the active reading list context (`home` 探索待读/课题列表, `feeds` 订阅, or `library` 文库)!
  final currentNavTab = ref.read(workspaceFilterProvider).navTab;
  ref.read(rightInspectorTabProvider.notifier).state = null;
  ref.read(duoLeftPageCollapsedProvider.notifier).state = false;
  await ref.read(activeDocumentProvider.notifier).selectDocument(null);

  if (isSplitTwoPaneStage) {
    ref.read(duoCompanionModeProvider.notifier).state = 'list';
    final keepHomeCompanion = currentNavTab == 'home';
    ref.read(homeCompanionRetainedAfterTriageProvider.notifier).state =
        keepHomeCompanion;
    ref.read(workspaceFilterProvider.notifier).update(
          (s) => s.copyWith(
            navTab: switch (s.navTab) {
              'home' => 'home',
              'feeds' => 'feeds',
              _ => 'library',
            },
            location: (s.location == 'archive' || s.location == 'trash')
                ? 'all'
                : s.location,
          ),
        );
  } else {
    ref.read(homeCompanionRetainedAfterTriageProvider.notifier).state = false;
    ref.read(workspaceFilterProvider.notifier).update(
          (s) => s.copyWith(
            navTab: s.navTab == 'feeds' ? 'feeds' : 'home',
          ),
        );
  }

  await ref
      .read(documentListProvider.notifier)
      .moveDocumentsOptimistic([doc.id], targetLocation);
}

Future<void> undoLastArchivedDocument(WidgetRef ref) async {
  final snap = ref.read(lastArchivedDocProvider);
  if (snap == null) return;
  ReaderHaptics.confirmSuccess();
  ref.read(lastArchivedDocProvider.notifier).state = null;
  ref.read(homeCompanionRetainedAfterTriageProvider.notifier).state = false;
  await ref
      .read(documentListProvider.notifier)
      .moveDocumentsOptimistic([snap.id], snap.previousLocation);
  await ref.read(activeDocumentProvider.notifier).selectDocument(snap.id);
}

// ============================================================================
// First-Class RSS Directory Tree & Subscription Stream Workspace State
// ============================================================================

class RssWorkspaceState {
  final RssDirectoryTree tree;
  final String selectedFilterKey; // 'all' | 'group::<g>' | 'feed::<g>::<name>'
  final String selectedLabel;
  final String? selectedDomain;
  final bool unreadOnly;
  final String searchQuery;
  final List<DocumentMeta> items;
  final bool isLoading;
  final bool isLoadingMore;
  final bool isScanningCloud;
  final String? scanStatusText;
  final bool hasMore;
  final String? error;

  const RssWorkspaceState({
    this.tree = const RssDirectoryTree(),
    this.selectedFilterKey = 'all',
    this.selectedLabel = '全部最新订阅',
    this.selectedDomain,
    this.unreadOnly = false,
    this.searchQuery = '',
    this.items = const [],
    this.isLoading = true,
    this.isLoadingMore = false,
    this.isScanningCloud = false,
    this.scanStatusText,
    this.hasMore = false,
    this.error,
  });

  RssWorkspaceState copyWith({
    RssDirectoryTree? tree,
    String? selectedFilterKey,
    String? selectedLabel,
    String? selectedDomain,
    bool clearSelectedDomain = false,
    bool? unreadOnly,
    String? searchQuery,
    List<DocumentMeta>? items,
    bool? isLoading,
    bool? isLoadingMore,
    bool? isScanningCloud,
    String? scanStatusText,
    bool clearScanStatus = false,
    bool? hasMore,
    String? error,
  }) {
    return RssWorkspaceState(
      tree: tree ?? this.tree,
      selectedFilterKey: selectedFilterKey ?? this.selectedFilterKey,
      selectedLabel: selectedLabel ?? this.selectedLabel,
      selectedDomain:
          clearSelectedDomain ? null : (selectedDomain ?? this.selectedDomain),
      unreadOnly: unreadOnly ?? this.unreadOnly,
      searchQuery: searchQuery ?? this.searchQuery,
      items: items ?? this.items,
      isLoading: isLoading ?? this.isLoading,
      isLoadingMore: isLoadingMore ?? this.isLoadingMore,
      isScanningCloud: isScanningCloud ?? this.isScanningCloud,
      scanStatusText:
          clearScanStatus ? null : (scanStatusText ?? this.scanStatusText),
      hasMore: hasMore ?? this.hasMore,
      error: error,
    );
  }
}

class RssWorkspaceNotifier extends StateNotifier<RssWorkspaceState> {
  final Ref _ref;
  int _gen = 0;
  bool _didInitialAutoScan = false;
  VoidCallback? _cancelScanFn;
  static const int _pageSize = 80;

  RssWorkspaceNotifier(this._ref) : super(const RssWorkspaceState());

  @override
  void dispose() {
    _cancelScanFn?.call();
    super.dispose();
  }

  Future<void> reloadLocal({bool silent = false}) async {
    if (!ReaderQCoreBridge.instance.isInitialized) return;
    final gen = ++_gen;
    if (!silent) {
      state = state.copyWith(isLoading: true, error: null);
    }
    try {
      final treeRaw = await ReaderQCoreBridge.instance
          .call('get_rss_directory_tree') as Map<String, dynamic>;
      final docsRaw = await ReaderQCoreBridge.instance.call('query_documents', {
        'location': 'feed',
        'feed_filter': state.selectedFilterKey,
        'unread_only': state.unreadOnly,
        'search': state.searchQuery,
        'limit': _pageSize,
        'offset': 0,
      }) as List<dynamic>;

      if (!mounted || gen != _gen) return;
      final tree = RssDirectoryTree.fromJson(treeRaw);
      final docs = docsRaw
          .map((e) => DocumentMeta.fromJson(e as Map<String, dynamic>))
          .toList();

      state = state.copyWith(
        tree: tree,
        items: docs,
        isLoading: false,
        hasMore: docs.length >= _pageSize,
        error: null,
      );

      // Auto-bootstrap lightweight cloud RSS directory on first visit if local feed index is sparse
      final hasToken =
          (_ref.read(settingsProvider).readwiseToken ?? '').trim().isNotEmpty;
      if (!_didInitialAutoScan &&
          hasToken &&
          !state.isScanningCloud &&
          (tree.totalSources < 8 || tree.totalArticles < 150)) {
        _didInitialAutoScan = true;
        unawaited(scanCloudDirectory(maxPages: 5, refreshHead: true));
      }
    } catch (e) {
      if (!mounted || gen != _gen) return;
      state = state.copyWith(isLoading: false, error: e.toString());
    }
  }

  Future<void> selectNode({
    required String filterKey,
    required String label,
    String? domain,
  }) async {
    state = state.copyWith(
      selectedFilterKey: filterKey,
      selectedLabel: label,
      selectedDomain: domain,
      clearSelectedDomain: domain == null || domain.isEmpty,
      isLoading: true,
    );
    await reloadLocal(silent: true);
  }

  Future<void> setUnreadOnly(bool val) async {
    if (state.unreadOnly == val) return;
    state = state.copyWith(unreadOnly: val, isLoading: true);
    await reloadLocal(silent: true);
  }

  Future<void> setSearchQuery(String query) async {
    if (state.searchQuery == query) return;
    state = state.copyWith(searchQuery: query, isLoading: true);
    await reloadLocal(silent: true);
  }

  Future<void> loadMore() async {
    if (state.isLoading || state.isLoadingMore || !state.hasMore) return;
    final gen = _gen;
    state = state.copyWith(isLoadingMore: true);
    try {
      final raw = await ReaderQCoreBridge.instance.call('query_documents', {
        'location': 'feed',
        'feed_filter': state.selectedFilterKey,
        'unread_only': state.unreadOnly,
        'search': state.searchQuery,
        'limit': _pageSize,
        'offset': state.items.length,
      }) as List<dynamic>;
      if (!mounted || gen != _gen) return;
      final more = raw
          .map((e) => DocumentMeta.fromJson(e as Map<String, dynamic>))
          .toList();
      final existing = state.items.map((d) => d.id).toSet();
      final merged = [
        ...state.items,
        ...more.where((d) => !existing.contains(d.id)),
      ];
      state = state.copyWith(
        items: merged,
        isLoadingMore: false,
        hasMore: more.length >= _pageSize,
      );
    } catch (e) {
      if (!mounted || gen != _gen) return;
      state = state.copyWith(isLoadingMore: false, error: e.toString());
    }
  }

  Future<void> refreshLatest() =>
      scanCloudDirectory(maxPages: 2, refreshHead: true);

  Future<void> scanMoreCloudHistory() =>
      scanCloudDirectory(maxPages: 8, refreshHead: false);

  Future<void> scanCloudDirectory({
    int maxPages = 6,
    bool refreshHead = true,
  }) async {
    if (state.isScanningCloud || !ReaderQCoreBridge.instance.isInitialized) {
      return;
    }
    final task = ReaderQCoreBridge.instance.invokeStream(
      'scan_rss_feed_directory',
      {
        'max_pages': maxPages,
        'refresh_head': refreshHead,
      },
    );
    _cancelScanFn = task.cancel;
    state = state.copyWith(
      isScanningCloud: true,
      scanStatusText: refreshHead ? '正在同步最新 RSS 订阅源...' : '正在扫描补全云端订阅目录...',
    );

    final sub = task.events.listen((evt) {
      if (!mounted) return;
      final d = evt['data'] as Map<String, dynamic>? ?? const {};
      final page = (d['page'] as num?)?.toInt() ?? 1;
      final maxP = (d['max_pages'] as num?)?.toInt() ?? maxPages;
      final fetched = (d['fetched'] as num?)?.toInt() ?? 0;
      state = state.copyWith(
        isScanningCloud: true,
        scanStatusText: '正在扫描订阅目录 ($page/$maxP 页 · 已拉取 $fetched 篇)...',
      );
      unawaited(reloadLocal(silent: true));
    });

    try {
      await task.result;
      if (!mounted) return;
      _ref.read(libraryRefreshTickProvider.notifier).state++;
      await reloadLocal(silent: true);
    } catch (e) {
      if (mounted) {
        state = state.copyWith(error: e.toString());
      }
    } finally {
      await sub.cancel();
      _cancelScanFn = null;
      if (mounted) {
        state = state.copyWith(
          isScanningCloud: false,
          clearScanStatus: true,
        );
      }
    }
  }

  Future<void> moveFeedDocOptimistic(String docId, String targetLocation) async {
    state = state.copyWith(
      items: state.items.where((d) => d.id != docId).toList(),
    );
    await _ref
        .read(documentListProvider.notifier)
        .moveDocumentsOptimistic([docId], targetLocation);
    await reloadLocal(silent: true);
  }
}

final rssWorkspaceProvider =
    StateNotifierProvider<RssWorkspaceNotifier, RssWorkspaceState>((ref) {
  final notifier = RssWorkspaceNotifier(ref);
  ref.listen<AsyncValue<Map<String, dynamic>>>(
    coreBootstrapProvider,
    (_, next) {
      if (next.hasValue) {
        notifier.reloadLocal();
      }
    },
    fireImmediately: true,
  );
  ref.listen<int>(libraryRefreshTickProvider, (_, __) {
    notifier.reloadLocal(silent: true);
  });
  return notifier;
});
