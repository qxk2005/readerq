import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:readerq_ffi/readerq_ffi.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../models/reader_models.dart';
import '../../services/icloud_config_sync_service.dart';
import '../../services/ios_widget_bridge_service.dart';
import '../../services/reader_haptics.dart';
import '../../services/tts_audiobook_service.dart';
import '../../state/app_providers.dart';
import '../../theme/reader_theme.dart';
import '../common/masterpiece_glass.dart';
import '../common/safe_toast.dart';
import '../common/swipeable_article_row.dart';
import '../video/video_studio_pane.dart';
import 'agent_settings_tab.dart';
import 'ai_model_combobox.dart';

class _SettingsSubSectionSpec {
  final String id;
  final String label;
  final String keywords;

  const _SettingsSubSectionSpec({
    required this.id,
    required this.label,
    this.keywords = '',
  });
}

class _SettingsCategorySpec {
  final String id;
  final String label;
  final String subtitle;
  final IconData icon;
  final List<_SettingsSubSectionSpec> subSections;

  const _SettingsCategorySpec({
    required this.id,
    required this.label,
    required this.subtitle,
    required this.icon,
    required this.subSections,
  });
}

class _MigrationReportData {
  final String sourcePath;
  final int migratedDocuments;
  final int migratedHighlights;
  final int migratedSubtitles;
  final int migratedBlogs;
  final int mergedV3Notes;
  final int cleanedOrphanDocs;
  final int deduplicatedHighlights;

  const _MigrationReportData({
    required this.sourcePath,
    required this.migratedDocuments,
    required this.migratedHighlights,
    required this.migratedSubtitles,
    required this.migratedBlogs,
    required this.mergedV3Notes,
    required this.cleanedOrphanDocs,
    required this.deduplicatedHighlights,
  });

  factory _MigrationReportData.fromJson(Map<String, dynamic> j) {
    return _MigrationReportData(
      sourcePath: (j['source_path'] ?? '').toString(),
      migratedDocuments: (j['migrated_documents'] as num?)?.toInt() ?? 0,
      migratedHighlights: (j['migrated_highlights'] as num?)?.toInt() ?? 0,
      migratedSubtitles: (j['migrated_subtitles'] as num?)?.toInt() ?? 0,
      migratedBlogs: (j['migrated_blogs'] as num?)?.toInt() ?? 0,
      mergedV3Notes: (j['merged_v3_notes'] as num?)?.toInt() ?? 0,
      cleanedOrphanDocs: (j['cleaned_orphan_docs'] as num?)?.toInt() ?? 0,
      deduplicatedHighlights:
          (j['deduplicated_highlights'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 6-Platform Settings, AES-256-GCM Vault, 100k Cold Storage & Legacy DB Migration Center
class SettingsView extends ConsumerStatefulWidget {
  const SettingsView({super.key});

  @override
  ConsumerState<SettingsView> createState() => _SettingsViewState();
}

class _SettingsViewState extends ConsumerState<SettingsView> {
  String _selectedTab = 'sync';
  final ScrollController _detailScrollCtrl = ScrollController();
  final ScrollController _compactScrollCtrl = ScrollController();
  final ScrollController _compactTabBarCtrl = ScrollController();
  final TextEditingController _navSearchCtrl = TextEditingController();
  String _navSearchQuery = '';
  final Map<String, GlobalKey> _sectionAnchorKeys = <String, GlobalKey>{};
  final Map<String, GlobalKey> _compactCategoryKeys = <String, GlobalKey>{};
  final Map<String, GlobalKey> _compactTabChipKeys = <String, GlobalKey>{};
  final GlobalKey _compactViewportKey = GlobalKey();
  DateTime? _compactProgrammaticScrollUntil;
  final Set<String> _expandedCategoryIds = <String>{'sync'};
  String? _activeSubSectionId = 'sync_diff';
  String? _highlightedSectionId;
  Timer? _highlightClearTimer;

  // Tab 0: Sync Diff & Offline Documents state
  bool _isProbingCloudDiff = false;
  String? _cloudProbeError;

  // Tab 1: API & AI Engine controllers
  late final TextEditingController _readwiseTokenCtrl;
  late final TextEditingController _openaiKeyCtrl;
  late final TextEditingController _openaiBaseUrlCtrl;
  late final TextEditingController _openaiModelCtrl;
  bool _obscureReadwise = true;
  bool _obscureOpenai = true;
  bool _isSavingApi = false;
  bool _isTestingReadwise = false;
  String? _readwiseTestBanner;
  bool _readwiseTestIsError = false;
  bool _isTestingAi = false;
  String? _aiTestBanner;
  bool _aiTestIsError = false;

  // Apple iCloud Config Sync state
  IcloudSyncStatus? _icloudStatus;
  bool _isBusyIcloud = false;
  String? _icloudBanner;
  bool _icloudBannerIsError = false;

  // Android Home Screen Widgets (ColorOS 17 / AppWidget) state
  AndroidWidgetStatus? _androidWidgetStatus;
  bool _isBusyWidgetAction = false;
  String? _pinningWidgetSize;

  // Tab 2: Aliyun OSS & Encrypted Vault controllers
  late final TextEditingController _ossRegionCtrl;
  late final TextEditingController _ossBucketCtrl;
  late final TextEditingController _ossAkIdCtrl;
  late final TextEditingController _ossAkSecretCtrl;
  late final TextEditingController _ossCustomDomainCtrl;
  late final TextEditingController _ossPathPrefixCtrl;
  late final TextEditingController _vaultMasterPassCtrl;
  bool _obscureOssSecret = true;
  bool _obscureVaultPass = true;
  bool _isBusyVault = false;
  String? _vaultStatusBanner;
  bool _vaultBannerIsError = false;
  bool _isTestingOss = false;
  String? _ossTestBanner;
  bool _ossTestIsError = false;

  // Tab 3: Storage & Legacy SQLite Migration state
  bool _isMigrating = false;
  _MigrationReportData? _migrationReport;
  String? _migrationError;

  // Neural Audiobook TTS controllers & audition state
  late final TextEditingController _ttsVoiceCtrl;
  late final TextEditingController _ttsOpenaiBaseUrlCtrl;
  late final TextEditingController _ttsOpenaiKeyCtrl;
  late final TextEditingController _ttsOpenaiModelCtrl;
  late final TextEditingController _ttsDoubaoAppIdCtrl;
  late final TextEditingController _ttsDoubaoTokenCtrl;
  late final TextEditingController _ttsDoubaoResourceCtrl;
  late final TextEditingController _ttsZonosMirrorCtrl;
  bool _obscureTtsOpenaiKey = true;
  bool _obscureTtsDoubaoToken = true;
  bool _isPreviewingTts = false;
  String? _ttsPreviewBanner;
  bool _ttsPreviewIsError = false;
  int _ttsCacheFileCount = 0;
  int _ttsCacheTotalBytes = 0;
  Map<String, dynamic>? _zonosStatus;
  Map<String, dynamic>? _zonosDownloadProgress;
  bool _isDownloadingZonos = false;
  bool _isZonosActionBusy = false;
  bool _showZonosAdvancedMirror = false;
  String? _zonosBanner;
  bool _zonosBannerIsError = false;
  void Function()? _cancelZonosDownloadFn;
  StreamSubscription<Map<String, dynamic>>? _zonosDownloadSub;

  // Bark Push Notification controllers & test state
  late final TextEditingController _barkServerUrlCtrl;
  late final TextEditingController _barkDeviceKeyCtrl;
  late final TextEditingController _barkGroupCtrl;
  late final TextEditingController _barkIconCtrl;
  late final TextEditingController _barkCustomUrlCtrl;
  bool _obscureBarkServerUrl = true;
  bool _obscureBarkDeviceKey = true;
  bool _isSavingBark = false;
  bool _isTestingBark = false;
  String? _barkTestBanner;
  bool _barkTestIsError = false;

  static const List<(String, String)> _barkLevelOptions = [
    ('active', '普通提醒 (active)'),
    ('timeSensitive', '时效性提醒 (timeSensitive)'),
    ('passive', '静默归档 (passive)'),
    ('critical', '重要警报 (critical)'),
  ];

  static const List<(String, String)> _barkSoundOptions = [
    ('', '系统默认'),
    ('minuet', 'minuet（轻盈推荐）'),
    ('alarm', 'alarm（告警推荐）'),
    ('anticipate', 'anticipate'),
    ('bell', 'bell'),
    ('birdsong', 'birdsong'),
    ('calypso', 'calypso'),
    ('chime', 'chime'),
    ('electronic', 'electronic'),
    ('glass', 'glass'),
    ('gotosleep', 'gotosleep'),
    ('healthnotification', 'healthnotification'),
    ('horn', 'horn'),
    ('ladder', 'ladder'),
    ('mailsent', 'mailsent'),
    ('multiwayinvitation', 'multiwayinvitation'),
    ('newmail', 'newmail'),
    ('newsflash', 'newsflash'),
    ('noir', 'noir'),
    ('paymentsuccess', 'paymentsuccess'),
    ('shake', 'shake'),
    ('sherwoodforest', 'sherwoodforest'),
    ('silence', 'silence'),
    ('spell', 'spell'),
    ('suspense', 'suspense'),
    ('telegraph', 'telegraph'),
    ('tiptoes', 'tiptoes'),
    ('typewriters', 'typewriters'),
    ('update', 'update'),
  ];

  bool _controllersHydrated = false;

  static const String _workspaceLegacyDbPath =
      '/Users/niuzhidao/Documents/Program/readerq/data/readerq.db';

  @override
  void initState() {
    super.initState();
    final s = ref.read(settingsProvider);
    _readwiseTokenCtrl = TextEditingController(text: s.readwiseToken ?? '');
    _openaiKeyCtrl = TextEditingController(text: s.openaiApiKey ?? '');
    _openaiBaseUrlCtrl = TextEditingController(text: s.openaiBaseUrl);
    _openaiModelCtrl = TextEditingController(text: s.openaiModel);

    _ossRegionCtrl = TextEditingController(text: s.ossRegion ?? '');
    _ossBucketCtrl = TextEditingController(text: s.ossBucket ?? '');
    _ossAkIdCtrl = TextEditingController(text: s.ossAccessKeyId ?? '');
    _ossAkSecretCtrl = TextEditingController(text: s.ossAccessKeySecret ?? '');
    _ossCustomDomainCtrl =
        TextEditingController(text: s.ossCustomDomain ?? '');
    _ossPathPrefixCtrl = TextEditingController(text: s.ossPathPrefix);
    _vaultMasterPassCtrl = TextEditingController();

    _ttsVoiceCtrl = TextEditingController(
      text: s.ttsProvider == 'zonos_local' ? s.ttsZonosVoice : s.ttsVoice,
    );
    _ttsOpenaiBaseUrlCtrl =
        TextEditingController(text: s.ttsOpenaiBaseUrl ?? '');
    _ttsOpenaiKeyCtrl = TextEditingController(text: s.ttsOpenaiApiKey ?? '');
    _ttsOpenaiModelCtrl = TextEditingController(text: s.ttsOpenaiModel);
    _ttsDoubaoAppIdCtrl = TextEditingController(text: s.ttsDoubaoAppId ?? '');
    _ttsDoubaoTokenCtrl =
        TextEditingController(text: s.ttsDoubaoAccessToken ?? '');
    _ttsDoubaoResourceCtrl = TextEditingController(text: s.ttsDoubaoResourceId);
    _ttsZonosMirrorCtrl =
        TextEditingController(text: s.ttsZonosMirrorUrl ?? '');

    _barkServerUrlCtrl = TextEditingController(text: s.barkServerUrl ?? '');
    _barkDeviceKeyCtrl = TextEditingController(text: s.barkDeviceKey ?? '');
    _barkGroupCtrl = TextEditingController(text: s.barkGroup);
    _barkIconCtrl = TextEditingController(text: s.barkIcon ?? '');
    _barkCustomUrlCtrl = TextEditingController(text: s.barkCustomUrl ?? '');

    if (s.readwiseToken != null ||
        s.openaiApiKey != null ||
        s.ossBucket != null ||
        s.barkServerUrl != null) {
      _controllersHydrated = true;
    }
    _detailScrollCtrl.addListener(_onDetailScrolled);
    _compactScrollCtrl.addListener(_onCompactScrolled);
    _refreshIcloudStatus();
    if (!kIsWeb && Platform.isAndroid) {
      unawaited(_loadAndroidWidgetStatus());
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final pendingTarget = ref.read(pendingSettingsTargetProvider);
      if (pendingTarget != null) {
        ref.read(pendingSettingsTargetProvider.notifier).state = null;
        _jumpToSection(
          pendingTarget.tabId,
          pendingTarget.sectionId,
          enterCompactDetail: true,
        );
      }
      if (ReaderQCoreBridge.instance.isInitialized) {
        unawaited(_probeCloudDiffNow());
        unawaited(_refreshTtsCacheStats());
        if (TtsVoiceCatalog.isZonosSupportedPlatform) {
          unawaited(_refreshZonosStatus());
        }
      }
    });
  }

  Future<void> _probeCloudDiffNow() async {
    if (_isProbingCloudDiff || !ReaderQCoreBridge.instance.isInitialized) {
      return;
    }
    final token = ref.read(settingsProvider).readwiseToken?.trim() ?? '';
    if (token.isEmpty) return;

    setState(() {
      _isProbingCloudDiff = true;
      _cloudProbeError = null;
    });
    try {
      final task =
          ReaderQCoreBridge.instance.invokeStream('probe_cloud_sync_diff');
      final res = await task.result as Map<String, dynamic>?;
      if (!mounted) return;
      final err = res?['cloud_error']?.toString();
      setState(() {
        _isProbingCloudDiff = false;
        _cloudProbeError = err;
      });
      ref.invalidate(offlineSyncStatusProvider);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isProbingCloudDiff = false;
        _cloudProbeError = e.toString();
      });
    }
  }

  Future<void> _onToggleOfflineBucket(
    String bucket,
    String settingKey,
    String label,
    bool enabled,
  ) async {
    await ref.read(settingsProvider.notifier).updateMap({
      settingKey: enabled.toString(),
    });
    if (!mounted) return;

    final syncCtrl = ref.read(syncControllerProvider.notifier);
    final syncState = ref.read(syncControllerProvider);

    if (enabled) {
      _showToast('已开启「$label」离线阅读，正在后台批量拉取全文排版包...');
      if (!syncState.isSyncing) {
        unawaited(
          syncCtrl.startBucketOfflineSync(bucket, downloadBodies: true),
        );
      }
    } else {
      if (syncState.isSyncing && syncState.activeBucket == bucket) {
        syncCtrl.cancelSync();
      }
      try {
        final res = await ReaderQCoreBridge.instance.call(
          'clear_bucket_offline_bodies',
          {'bucket': bucket},
        ) as Map<String, dynamic>?;
        final cleared = (res?['cleared'] as num?)?.toInt() ?? 0;
        ref.read(libraryRefreshTickProvider.notifier).state++;
        ref.invalidate(offlineSyncStatusProvider);
        _showToast(
          cleared > 0
              ? '已关闭「$label」离线开关，自动释放 $cleared 篇离线正文空间（标题与划线完整保留）'
              : '已关闭「$label」离线自动下载',
        );
      } catch (e) {
        _showToast('清理离线缓存时出错：$e', isError: true);
      }
    }
  }

  Future<void> _refreshIcloudStatus() async {
    if (!IcloudConfigSyncService.instance.isApplePlatform) return;
    final inspected = await IcloudConfigSyncService.instance.inspectCloud();
    if (mounted) {
      setState(() => _icloudStatus = inspected.status);
    }
  }

  void _hydrateControllersFromSettings(AppSettings s, {bool force = false}) {
    if (_controllersHydrated && !force) return;
    _readwiseTokenCtrl.text = s.readwiseToken ?? '';
    _openaiKeyCtrl.text = s.openaiApiKey ?? '';
    _openaiBaseUrlCtrl.text = s.openaiBaseUrl;
    _openaiModelCtrl.text = s.openaiModel;
    _ossRegionCtrl.text = s.ossRegion ?? '';
    _ossBucketCtrl.text = s.ossBucket ?? '';
    _ossAkIdCtrl.text = s.ossAccessKeyId ?? '';
    _ossAkSecretCtrl.text = s.ossAccessKeySecret ?? '';
    _ossCustomDomainCtrl.text = s.ossCustomDomain ?? '';
    _ossPathPrefixCtrl.text = s.ossPathPrefix;
    _ttsVoiceCtrl.text =
        s.ttsProvider == 'zonos_local' ? s.ttsZonosVoice : s.ttsVoice;
    _ttsOpenaiBaseUrlCtrl.text = s.ttsOpenaiBaseUrl ?? '';
    _ttsOpenaiKeyCtrl.text = s.ttsOpenaiApiKey ?? '';
    _ttsOpenaiModelCtrl.text = s.ttsOpenaiModel;
    _ttsDoubaoAppIdCtrl.text = s.ttsDoubaoAppId ?? '';
    _ttsDoubaoTokenCtrl.text = s.ttsDoubaoAccessToken ?? '';
    _ttsDoubaoResourceCtrl.text = s.ttsDoubaoResourceId;
    _ttsZonosMirrorCtrl.text = s.ttsZonosMirrorUrl ?? '';
    _barkServerUrlCtrl.text = s.barkServerUrl ?? '';
    _barkDeviceKeyCtrl.text = s.barkDeviceKey ?? '';
    _barkGroupCtrl.text = s.barkGroup;
    _barkIconCtrl.text = s.barkIcon ?? '';
    _barkCustomUrlCtrl.text = s.barkCustomUrl ?? '';
    _controllersHydrated = true;
  }

  Future<void> _refreshTtsCacheStats() async {
    if (!ReaderQCoreBridge.instance.isInitialized) return;
    try {
      final raw = await ReaderQCoreBridge.instance.call('get_tts_cache_stats')
          as Map<String, dynamic>?;
      if (!mounted || raw == null) return;
      setState(() {
        _ttsCacheFileCount = (raw['file_count'] as num?)?.toInt() ?? 0;
        _ttsCacheTotalBytes = (raw['total_bytes'] as num?)?.toInt() ?? 0;
      });
    } catch (_) {}
  }

  Future<void> _saveTtsAdvancedSettings({bool showToast = true}) async {
    final s = ref.read(settingsProvider);
    final voice = _ttsVoiceCtrl.text.trim().isEmpty
        ? TtsVoiceCatalog.defaultVoiceForProvider(s.ttsProvider)
        : _ttsVoiceCtrl.text.trim();
    await ref.read(settingsProvider.notifier).updateMap({
      'tts_voice': voice,
      'tts_openai_base_url': _ttsOpenaiBaseUrlCtrl.text.trim(),
      'tts_openai_api_key': _ttsOpenaiKeyCtrl.text.trim(),
      'tts_openai_model': _ttsOpenaiModelCtrl.text.trim().isEmpty
          ? 'gpt-4o-mini-tts'
          : _ttsOpenaiModelCtrl.text.trim(),
      'tts_doubao_app_id': _ttsDoubaoAppIdCtrl.text.trim(),
      'tts_doubao_access_token': _ttsDoubaoTokenCtrl.text.trim(),
      'tts_doubao_resource_id': _ttsDoubaoResourceCtrl.text.trim().isEmpty
          ? 'seed-tts-2.0'
          : _ttsDoubaoResourceCtrl.text.trim(),
      'tts_zonos_mirror_url': _ttsZonosMirrorCtrl.text.trim(),
      if (s.ttsProvider == 'zonos_local') 'tts_zonos_voice': voice,
    });
    if (showToast) {
      _showToast('已保存超拟人语音朗读配置');
    }
  }

  Future<void> _previewCurrentTtsVoice(AppSettings s) async {
    if (_isPreviewingTts) return;
    setState(() {
      _isPreviewingTts = true;
      _ttsPreviewBanner = null;
      _ttsPreviewIsError = false;
    });
    await _saveTtsAdvancedSettings(showToast: false);
    final latest = ref.read(settingsProvider);
    final voice = _ttsVoiceCtrl.text.trim().isEmpty
        ? latest.ttsVoice
        : _ttsVoiceCtrl.text.trim();
    final res = await ref.read(ttsControllerProvider).previewVoice(
      provider: latest.ttsProvider,
      voice: voice,
      extraOverrides: {
        'openai_reuse_ai_config': latest.ttsOpenaiReuseAiConfig,
        'openai_base_url': _ttsOpenaiBaseUrlCtrl.text.trim(),
        'openai_api_key': _ttsOpenaiKeyCtrl.text.trim(),
        'openai_model': _ttsOpenaiModelCtrl.text.trim(),
        'doubao_app_id': _ttsDoubaoAppIdCtrl.text.trim(),
        'doubao_access_token': _ttsDoubaoTokenCtrl.text.trim(),
        'doubao_resource_id': _ttsDoubaoResourceCtrl.text.trim(),
      },
    );
    unawaited(_refreshTtsCacheStats());
    if (latest.ttsProvider == 'zonos_local') {
      unawaited(_refreshZonosStatus());
    }
    if (!mounted) return;
    setState(() {
      _isPreviewingTts = false;
      _ttsPreviewBanner = res.message;
      _ttsPreviewIsError = !res.ok;
    });
  }

  Future<void> _refreshZonosStatus() async {
    if (!ReaderQCoreBridge.instance.isInitialized) return;
    try {
      final raw = await ReaderQCoreBridge.instance.call('get_zonos_status')
          as Map<String, dynamic>?;
      if (!mounted || raw == null) return;
      setState(() {
        _zonosStatus = raw;
      });
    } catch (_) {}
  }

  String _formatBytesCompact(num bytes) {
    final b = bytes.toDouble();
    if (b >= 1024 * 1024 * 1024) {
      return '${(b / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
    }
    if (b >= 1024 * 1024) {
      return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(b / 1024).toStringAsFixed(0)} KB';
  }

  Future<void> _confirmAndStartZonosDownload() async {
    if (_isDownloadingZonos) return;
    final status = _zonosStatus;
    final totalBytes = (status?['total_bytes'] as num?)?.toInt() ?? 1115476064;
    final doneBytes = (status?['downloaded_bytes'] as num?)?.toInt() ?? 0;
    final remainBytes = (totalBytes - doneBytes).clamp(0, totalBytes);
    final isResume = doneBytes > 0 && remainBytes > 0;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isResume ? '继续下载 ZONOS3-Mini 模型' : '下载 ZONOS3-Mini 离线模型'),
        content: Text(
          isResume
              ? '检测到已有断点进度（${_formatBytesCompact(doneBytes)}），本次还需下载 ${_formatBytesCompact(remainBytes)}。\n建议在 Wi-Fi 下进行，下载完成后可纯离线、零文本上传朗读。'
              : '将从国内镜像优先（自动回退 Hugging Face）下载约 ${_formatBytesCompact(totalBytes)} 的核心权重文件（支持断点续传与 SHA-256 校验，可随时删除释放空间）。\n建议在 Wi-Fi 环境下下载。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(isResume ? '继续下载' : '开始下载'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await _startZonosDownload();
    }
  }

  Future<void> _startZonosDownload() async {
    if (_isDownloadingZonos || !ReaderQCoreBridge.instance.isInitialized) return;
    final mirrorUrl = _ttsZonosMirrorCtrl.text.trim();
    if (mirrorUrl.isNotEmpty) {
      await ref.read(settingsProvider.notifier).updateMap({
        'tts_zonos_mirror_url': mirrorUrl,
      });
    }
    setState(() {
      _isDownloadingZonos = true;
      _zonosDownloadProgress = null;
      _zonosBanner = null;
      _zonosBannerIsError = false;
    });

    final task = ReaderQCoreBridge.instance.invokeStream(
      'download_zonos_models',
      {
        if (mirrorUrl.isNotEmpty) 'mirror_url': mirrorUrl,
      },
    );
    _cancelZonosDownloadFn = task.cancel;
    _zonosDownloadSub?.cancel();
    _zonosDownloadSub = task.events.listen((evt) {
      if (!mounted) return;
      final data = evt['data'];
      if (data is Map) {
        setState(() {
          _zonosDownloadProgress = Map<String, dynamic>.from(data);
        });
      }
    });

    try {
      final raw = await task.result;
      if (!mounted) return;
      setState(() {
        _isDownloadingZonos = false;
        _zonosDownloadProgress = null;
        _cancelZonosDownloadFn = null;
        if (raw is Map<String, dynamic>) {
          _zonosStatus = raw;
        }
        _zonosBanner = '✅ 模型下载并校验完成，现在可纯离线超拟人朗读！';
        _zonosBannerIsError = false;
      });
      await _refreshZonosStatus();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isDownloadingZonos = false;
        _cancelZonosDownloadFn = null;
        _zonosBanner = e.toString();
        _zonosBannerIsError = !e.toString().contains('已暂停');
      });
      await _refreshZonosStatus();
    } finally {
      _zonosDownloadSub?.cancel();
      _zonosDownloadSub = null;
    }
  }

  void _pauseZonosDownload() {
    _cancelZonosDownloadFn?.call();
  }

  Future<void> _importLocalZonosGguf() async {
    if (_isZonosActionBusy || _isDownloadingZonos) return;
    final picked = await FilePicker.platform.pickFiles(
      dialogTitle: '选择 ZONOS3-Mini 官方 GGUF 模型文件',
      type: FileType.any,
      withData: false,
    );
    final path = picked?.files.single.path;
    if (path == null || path.isEmpty) return;

    setState(() {
      _isZonosActionBusy = true;
      _zonosBanner = '正在校验 SHA-256 并导入本地模型...';
      _zonosBannerIsError = false;
    });
    try {
      final raw = await ReaderQCoreBridge.instance.call(
        'import_zonos_model_file',
        {'path': path},
      ) as Map<String, dynamic>?;
      if (!mounted) return;
      setState(() {
        _isZonosActionBusy = false;
        if (raw != null) _zonosStatus = raw;
        _zonosBanner = '✅ 已成功校验并导入模型文件';
        _zonosBannerIsError = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isZonosActionBusy = false;
        _zonosBanner = e.toString();
        _zonosBannerIsError = true;
      });
    }
  }

  Future<void> _unloadZonosMemory() async {
    if (_isZonosActionBusy) return;
    setState(() => _isZonosActionBusy = true);
    try {
      final raw = await ReaderQCoreBridge.instance.call('unload_local_tts_model')
          as Map<String, dynamic>?;
      if (!mounted) return;
      setState(() {
        _isZonosActionBusy = false;
        if (raw != null) _zonosStatus = raw;
        _zonosBanner = '已释放模型常驻内存，下次朗读时将自动重新加载';
        _zonosBannerIsError = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isZonosActionBusy = false;
        _zonosBanner = e.toString();
        _zonosBannerIsError = true;
      });
    }
  }

  Future<void> _confirmDeleteZonosModels() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除 ZONOS3-Mini 离线模型？'),
        content: const Text(
          '将释放约 1.04 GB 存储空间，并停用离线自动接管兜底；后续需要时可随时重新下载。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('确认删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _isZonosActionBusy = true);
    try {
      final raw = await ReaderQCoreBridge.instance.call('delete_zonos_models')
          as Map<String, dynamic>?;
      if (!mounted) return;
      setState(() {
        _isZonosActionBusy = false;
        if (raw != null) _zonosStatus = raw;
        _zonosBanner = '已清理本地 ZONOS3-Mini 模型文件';
        _zonosBannerIsError = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isZonosActionBusy = false;
        _zonosBanner = e.toString();
        _zonosBannerIsError = true;
      });
    }
  }

  @override
  void dispose() {
    _zonosDownloadSub?.cancel();
    _cancelZonosDownloadFn?.call();
    _highlightClearTimer?.cancel();
    _detailScrollCtrl.removeListener(_onDetailScrolled);
    _detailScrollCtrl.dispose();
    _compactScrollCtrl.removeListener(_onCompactScrolled);
    _compactScrollCtrl.dispose();
    _compactTabBarCtrl.dispose();
    _navSearchCtrl.dispose();
    _readwiseTokenCtrl.dispose();
    _openaiKeyCtrl.dispose();
    _openaiBaseUrlCtrl.dispose();
    _openaiModelCtrl.dispose();
    _ossRegionCtrl.dispose();
    _ossBucketCtrl.dispose();
    _ossAkIdCtrl.dispose();
    _ossAkSecretCtrl.dispose();
    _ossCustomDomainCtrl.dispose();
    _ossPathPrefixCtrl.dispose();
    _vaultMasterPassCtrl.dispose();
    _ttsVoiceCtrl.dispose();
    _ttsOpenaiBaseUrlCtrl.dispose();
    _ttsOpenaiKeyCtrl.dispose();
    _ttsOpenaiModelCtrl.dispose();
    _ttsDoubaoAppIdCtrl.dispose();
    _ttsDoubaoTokenCtrl.dispose();
    _ttsDoubaoResourceCtrl.dispose();
    _ttsZonosMirrorCtrl.dispose();
    _barkServerUrlCtrl.dispose();
    _barkDeviceKeyCtrl.dispose();
    _barkGroupCtrl.dispose();
    _barkIconCtrl.dispose();
    _barkCustomUrlCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveApiAndAiSettings() async {
    setState(() => _isSavingApi = true);
    try {
      await ref.read(settingsProvider.notifier).updateMap({
        'readwise_token': _readwiseTokenCtrl.text.trim(),
        'openai_api_key': _openaiKeyCtrl.text.trim(),
        'openai_base_url': _openaiBaseUrlCtrl.text.trim().isEmpty
            ? 'https://api.openai.com/v1'
            : _openaiBaseUrlCtrl.text.trim(),
        'openai_model': _openaiModelCtrl.text.trim().isEmpty
            ? 'gpt-4o-mini'
            : _openaiModelCtrl.text.trim(),
      });
      _showToast('已保存 Readwise 与 AI 推理引擎配置');
    } catch (e) {
      _showToast('保存失败：$e', isError: true);
    } finally {
      if (mounted) setState(() => _isSavingApi = false);
    }
  }

  Future<void> _saveOssSettingsOnly({bool showToast = true}) async {
    await ref.read(settingsProvider.notifier).updateMap({
      'oss_region': _ossRegionCtrl.text.trim(),
      'oss_bucket': _ossBucketCtrl.text.trim(),
      'oss_access_key_id': _ossAkIdCtrl.text.trim(),
      'oss_access_key_secret': _ossAkSecretCtrl.text.trim(),
      'oss_custom_domain': _ossCustomDomainCtrl.text.trim(),
      'oss_path_prefix': _ossPathPrefixCtrl.text.trim().isEmpty
          ? 'readerq'
          : _ossPathPrefixCtrl.text.trim(),
    });
    if (showToast) {
      _showToast('已保存阿里云 OSS 连接配置');
    }
  }

  Future<void> _testReadwiseToken() async {
    final token = _readwiseTokenCtrl.text.trim();
    if (token.isEmpty) {
      setState(() {
        _readwiseTestIsError = true;
        _readwiseTestBanner = '请先输入 Readwise Access Token';
      });
      return;
    }
    setState(() {
      _isTestingReadwise = true;
      _readwiseTestBanner = null;
    });
    try {
      final task = ReaderQCoreBridge.instance.invokeStream(
        'test_readwise_token',
        {'token': token},
      );
      final res = await task.result as Map<String, dynamic>;
      if (!mounted) return;
      final ms = res['latency_ms'] ?? 0;
      setState(() {
        _isTestingReadwise = false;
        _readwiseTestIsError = false;
        _readwiseTestBanner = '✅ Readwise Token 验证通过（响应耗时 ${ms}ms）';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isTestingReadwise = false;
        _readwiseTestIsError = true;
        _readwiseTestBanner = '❌ 验证失败：$e';
      });
    }
  }

  Future<void> _testAiModelConnection() async {
    final apiKey = _openaiKeyCtrl.text.trim();
    final baseUrl = _openaiBaseUrlCtrl.text.trim().isEmpty
        ? 'https://api.openai.com/v1'
        : _openaiBaseUrlCtrl.text.trim();
    final model = _openaiModelCtrl.text.trim().isEmpty
        ? 'gpt-4o-mini'
        : _openaiModelCtrl.text.trim();

    if (apiKey.isEmpty) {
      setState(() {
        _aiTestIsError = true;
        _aiTestBanner = '请先输入 AI API Key 再执行测试';
      });
      return;
    }

    setState(() {
      _isTestingAi = true;
      _aiTestBanner = null;
    });
    try {
      final task = ReaderQCoreBridge.instance.invokeStream(
        'test_ai_connection',
        {
          'api_key': apiKey,
          'base_url': baseUrl,
          'model': model,
        },
      );
      final res = await task.result as Map<String, dynamic>;
      if (!mounted) return;
      final firstMs = res['first_token_ms'] ?? res['total_ms'] ?? 0;
      final totalMs = res['total_ms'] ?? 0;
      final reply = (res['reply'] ?? '').toString().trim();
      final endpoint = (res['endpoint'] ?? baseUrl).toString();
      setState(() {
        _isTestingAi = false;
        _aiTestIsError = false;
        _aiTestBanner =
            '✅ 模型连通正常（首字 ${firstMs}ms · 总耗时 ${totalMs}ms）\n请求端点：$endpoint\n模型回复：「$reply」';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isTestingAi = false;
        _aiTestIsError = true;
        _aiTestBanner = '❌ 模型连接失败：$e';
      });
    }
  }

  Future<void> _testOssConnection() async {
    setState(() {
      _isTestingOss = true;
      _ossTestBanner = null;
    });
    try {
      final task = ReaderQCoreBridge.instance.invokeStream(
        'test_oss_connection',
        {
          'region': _ossRegionCtrl.text.trim(),
          'bucket': _ossBucketCtrl.text.trim(),
          'access_key_id': _ossAkIdCtrl.text.trim(),
          'access_key_secret': _ossAkSecretCtrl.text.trim(),
          'custom_domain': _ossCustomDomainCtrl.text.trim().isEmpty
              ? null
              : _ossCustomDomainCtrl.text.trim(),
          'path_prefix': _ossPathPrefixCtrl.text.trim().isEmpty
              ? 'readerq'
              : _ossPathPrefixCtrl.text.trim(),
        },
      );
      final res = await task.result as Map<String, dynamic>;
      if (!mounted) return;
      final putMs = res['put_ms'] ?? 0;
      final getMs = res['get_ms'] ?? 0;
      final cleaned = res['cleaned'] == true;
      final customNote = res['custom_domain_note'] as String?;
      final buf = StringBuffer(
        '✅ 阿里云 OSS 签名读写测试通过（写入 ${putMs}ms · 读取校验 ${getMs}ms · ${cleaned ? "探针已自动清理" : "读写成功（当前密钥未开启删除权限）"}）',
      );
      if (customNote != null && customNote.isNotEmpty) {
        buf.write('\n🌐 $customNote');
      }
      setState(() {
        _isTestingOss = false;
        _ossTestIsError = false;
        _ossTestBanner = buf.toString();
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isTestingOss = false;
        _ossTestIsError = true;
        _ossTestBanner = '❌ OSS 读写测试失败：$e';
      });
    }
  }

  Future<void> _pushToIcloudManual() async {
    setState(() {
      _isBusyIcloud = true;
      _icloudBanner = null;
    });
    try {
      // Save current text boxes to SQLite first (without double-pushing)
      await ref.read(settingsProvider.notifier).updateMap(
        {
          'readwise_token': _readwiseTokenCtrl.text.trim(),
          'openai_api_key': _openaiKeyCtrl.text.trim(),
          'openai_base_url': _openaiBaseUrlCtrl.text.trim().isEmpty
              ? 'https://api.openai.com/v1'
              : _openaiBaseUrlCtrl.text.trim(),
          'openai_model': _openaiModelCtrl.text.trim().isEmpty
              ? 'gpt-4o-mini'
              : _openaiModelCtrl.text.trim(),
          'oss_region': _ossRegionCtrl.text.trim(),
          'oss_bucket': _ossBucketCtrl.text.trim(),
          'oss_access_key_id': _ossAkIdCtrl.text.trim(),
          'oss_access_key_secret': _ossAkSecretCtrl.text.trim(),
          'oss_custom_domain': _ossCustomDomainCtrl.text.trim(),
          'oss_path_prefix': _ossPathPrefixCtrl.text.trim().isEmpty
              ? 'readerq'
              : _ossPathPrefixCtrl.text.trim(),
        },
        syncToIcloud: false,
      );
      final res = await ref.read(settingsProvider.notifier).pushToIcloudNow();
      await _refreshIcloudStatus();
      if (!mounted) return;
      setState(() {
        _isBusyIcloud = false;
        _icloudBannerIsError = !res.ok;
        _icloudBanner = res.ok ? '✅ ${res.message}' : '❌ ${res.message}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isBusyIcloud = false;
        _icloudBannerIsError = true;
        _icloudBanner = '❌ iCloud 推送异常：$e';
      });
    }
  }

  Future<void> _pullFromIcloudManual() async {
    setState(() {
      _isBusyIcloud = true;
      _icloudBanner = null;
    });
    try {
      final res =
          await ref.read(settingsProvider.notifier).pullFromIcloudNow(force: true);
      await _refreshIcloudStatus();
      if (!mounted) return;
      if (res.ok) {
        _hydrateControllersFromSettings(ref.read(settingsProvider), force: true);
      }
      setState(() {
        _isBusyIcloud = false;
        _icloudBannerIsError = !res.ok;
        _icloudBanner = res.ok ? '✅ ${res.message}' : '❌ ${res.message}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isBusyIcloud = false;
        _icloudBannerIsError = true;
        _icloudBanner = '❌ iCloud 拉取异常：$e';
      });
    }
  }

  Widget _buildDiagnosticBanner({
    required ReaderPalette palette,
    required String? text,
    required bool isError,
  }) {
    if (text == null || text.trim().isEmpty) {
      return const SizedBox.shrink();
    }
    const emerald = Color(0xFF10B981);
    final tone = isError ? palette.danger : emerald;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tone.withValues(alpha: 0.45)),
      ),
      child: SelectableText(
        text,
        style: TextStyle(
          fontSize: 12.5,
          height: 1.48,
          fontWeight: FontWeight.w600,
          color: isError
              ? palette.danger
              : (palette.isDark
                  ? const Color(0xFF6EE7B7)
                  : const Color(0xFF047857)),
        ),
      ),
    );
  }

  Future<void> _pushEncryptedVault() async {
    final pass = _vaultMasterPassCtrl.text;
    if (pass.trim().isEmpty) {
      setState(() {
        _vaultBannerIsError = true;
        _vaultStatusBanner = '请先输入主密码（用于 PBKDF2 派生密钥与 AES-256-GCM 端到端加密）';
      });
      return;
    }

    setState(() {
      _isBusyVault = true;
      _vaultStatusBanner = null;
    });

    try {
      // Persist any unsaved API + OSS inputs before encrypting the vault!
      await _saveApiAndAiSettings();
      await _saveOssSettingsOnly(showToast: false);

      final task = ReaderQCoreBridge.instance.invokeStream(
        'push_encrypted_vault',
        {'password': pass},
      );
      final res = await task.result as Map<String, dynamic>;
      if (!mounted) return;
      final vaultUrl = (res['vault_url'] ?? '').toString();
      setState(() {
        _isBusyVault = false;
        _vaultBannerIsError = false;
        _vaultStatusBanner =
            '✅ 全套密钥与偏好已通过 AES-256-GCM 加密推送至云端保险箱${vaultUrl.isNotEmpty ? ' ($vaultUrl)' : ''}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isBusyVault = false;
        _vaultBannerIsError = true;
        _vaultStatusBanner = '加密推送保险箱失败：$e';
      });
    }
  }

  Future<void> _pullEncryptedVault() async {
    final pass = _vaultMasterPassCtrl.text;
    if (pass.trim().isEmpty) {
      setState(() {
        _vaultBannerIsError = true;
        _vaultStatusBanner = '请输入加密时设置的主密码以解密云端保险箱';
      });
      return;
    }

    setState(() {
      _isBusyVault = true;
      _vaultStatusBanner = null;
    });

    try {
      final ossPayload = {
        'region': _ossRegionCtrl.text.trim(),
        'bucket': _ossBucketCtrl.text.trim(),
        'access_key_id': _ossAkIdCtrl.text.trim(),
        'access_key_secret': _ossAkSecretCtrl.text.trim(),
        'custom_domain': _ossCustomDomainCtrl.text.trim().isEmpty
            ? null
            : _ossCustomDomainCtrl.text.trim(),
        'path_prefix': _ossPathPrefixCtrl.text.trim().isEmpty
            ? 'readerq'
            : _ossPathPrefixCtrl.text.trim(),
      };
      final task = ReaderQCoreBridge.instance.invokeStream(
        'pull_encrypted_vault',
        {
          'password': pass,
          'oss': ossPayload,
        },
      );
      await task.result;
      await ref.read(settingsProvider.notifier).reload();
      unawaited(
        ref.read(settingsProvider.notifier).syncOssPreferencesSilently(),
      );
      if (!mounted) return;
      final restored = ref.read(settingsProvider);
      _hydrateControllersFromSettings(restored, force: true);
      setState(() {
        _isBusyVault = false;
        _vaultBannerIsError = false;
        _vaultStatusBanner =
            '✅ 已从阿里云 OSS 成功解密并恢复全套 Token、API Key、字幕凭证与阅读外观配置！';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isBusyVault = false;
        _vaultBannerIsError = true;
        _vaultStatusBanner = '解密拉取保险箱失败：$e';
      });
    }
  }

  Future<void> _syncOssCloudProfile() async {
    setState(() {
      _isBusyVault = true;
      _vaultStatusBanner = null;
    });
    try {
      await _saveOssSettingsOnly(showToast: false);
      final task = ReaderQCoreBridge.instance.invokeStream('sync_oss_cloud');
      final res = await task.result as Map<String, dynamic>;
      if (!mounted) return;
      final ratings = res['synced_ratings'] ?? 0;
      final prog = res['synced_progress'] ?? 0;
      ref.read(libraryRefreshTickProvider.notifier).state++;
      setState(() {
        _isBusyVault = false;
        _vaultBannerIsError = false;
        _vaultStatusBanner =
            '✅ 云端双向合并完成：已同步 $ratings 条禅读品鉴评分、$prog 篇文档阅读进度';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isBusyVault = false;
        _vaultBannerIsError = true;
        _vaultStatusBanner = 'OSS 云端同步失败：$e';
      });
    }
  }

  Future<void> _pickAndMigrateLegacyDb() async {
    try {
      final res = await FilePicker.platform.pickFiles(
        dialogTitle: '选择旧版 ReaderQ SQLite 数据库文件 (readerq.db / readerq_database)',
        type: FileType.any,
      );
      if (res == null || res.files.isEmpty) return;
      final path = res.files.first.path;
      if (path == null || path.isEmpty) return;
      await _runLegacyMigration(path);
    } catch (e) {
      setState(() => _migrationError = '打开文件选择器失败：$e');
    }
  }

  Future<void> _runLegacyMigration(String path) async {
    setState(() {
      _isMigrating = true;
      _migrationError = null;
    });
    try {
      final raw = await ReaderQCoreBridge.instance.call('migrate_legacy_db', {
        'path': path,
      }) as Map<String, dynamic>;
      await ref.read(settingsProvider.notifier).reload();
      if (!mounted) return;
      final restored = ref.read(settingsProvider);
      _hydrateControllersFromSettings(restored, force: true);
      final rep = _MigrationReportData.fromJson(raw);
      setState(() {
        _isMigrating = false;
        _migrationReport = rep;
      });
      ref.read(libraryRefreshTickProvider.notifier).state++;
      _showToast('无损迁移成功！已导入 ${rep.migratedDocuments} 篇文档与 ${rep.migratedHighlights} 条划线');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isMigrating = false;
        _migrationError = e.toString();
      });
    }
  }

  void _showToast(String msg, {bool isError = false}) {
    if (!mounted) return;
    showSafeReaderToast(context, msg, isError: isError);
  }

  GlobalKey _keyForSection(String id) {
    return _sectionAnchorKeys.putIfAbsent(id, () => GlobalKey());
  }

  Widget _wrapSectionAnchor(String sectionId, Widget child) {
    final palette = ref.read(paletteProvider);
    final highlighted = _highlightedSectionId == sectionId;
    return AnimatedContainer(
      key: _keyForSection(sectionId),
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        boxShadow: highlighted
            ? [
                BoxShadow(
                  color: palette.accent.withValues(alpha: 0.32),
                  blurRadius: 16,
                  spreadRadius: 1.5,
                ),
              ]
            : const [],
      ),
      foregroundDecoration: highlighted
          ? BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: palette.accent.withValues(alpha: 0.85),
                width: 2.0,
              ),
            )
          : null,
      child: child,
    );
  }

  List<_SettingsCategorySpec> _buildCategoriesSpec({required bool isApple}) {
    return <_SettingsCategorySpec>[
      const _SettingsCategorySpec(
        id: 'sync',
        label: '同步与离线',
        subtitle: '云端实时增量比对与四桶离线全文包管理',
        icon: LucideIcons.refreshCw,
        subSections: [
          _SettingsSubSectionSpec(
            id: 'sync_diff',
            label: '本地与云端同步对比',
            keywords: '增量同步 差异 比对 outbox readwise',
          ),
          _SettingsSubSectionSpec(
            id: 'sync_offline',
            label: '分桶离线文档下载',
            keywords: '离线 下载 inbox later archive feed 缓存',
          ),
        ],
      ),
      _SettingsCategorySpec(
        id: 'accounts',
        label: '账号与数据源',
        subtitle: 'Readwise 数据源 Token、iCloud 同步与视频会员免广告',
        icon: LucideIcons.keyRound,
        subSections: [
          const _SettingsSubSectionSpec(
            id: 'acc_readwise',
            label: 'Readwise 数据源凭证',
            keywords: 'token access_token readwise reader 密钥',
          ),
          if (isApple)
            const _SettingsSubSectionSpec(
              id: 'acc_icloud',
              label: 'Apple iCloud 配置同步',
              keywords: 'icloud apple 跨设备 免密 同步 恢复',
            ),
          const _SettingsSubSectionSpec(
            id: 'acc_video',
            label: 'YouTube / B站会员免广告',
            keywords: 'youtube bilibili 哔哩哔哩 视频 大会员 cookie 免广告',
          ),
        ],
      ),
      const _SettingsCategorySpec(
        id: 'ai_engine',
        label: 'AI 与模型引擎',
        subtitle: '统一管理 OpenAI/DeepSeek、本机 Codex 路径/模型及多渠道生图模型',
        icon: LucideIcons.cpu,
        subSections: [
          _SettingsSubSectionSpec(
            id: 'ai_llm',
            label: 'OpenAI / DeepSeek 推理引擎',
            keywords: 'openai deepseek api key base url 大模型 对话 翻译 博客',
          ),
          _SettingsSubSectionSpec(
            id: 'ai_codex',
            label: 'Codex 路径探测与模型选择',
            keywords: 'codex cli 可执行路径 自动探测 模型覆盖 gpt o3 双模',
          ),
          _SettingsSubSectionSpec(
            id: 'ai_image',
            label: '视觉图解与生图模型引擎',
            keywords: '生图 图片 图像 gpt-image flux imagen seedream 豆包 矢量 svg',
          ),
        ],
      ),
      const _SettingsCategorySpec(
        id: 'agent',
        label: '智能体与课题感知',
        subtitle: 'Readwise 官方 MCP 挂载、本地只读代码/笔记感知与正文灵犀微胶囊',
        icon: LucideIcons.bot,
        subSections: [
          _SettingsSubSectionSpec(
            id: 'agent_mcp',
            label: 'Readwise 官方 MCP 生态',
            keywords: 'mcp readwise oauth 插件 溯源 rag',
          ),
          _SettingsSubSectionSpec(
            id: 'agent_topics',
            label: '课题感知与本地只读目录',
            keywords: '课题 研究 工作 目录 git obsidian notion github',
          ),
          _SettingsSubSectionSpec(
            id: 'agent_hints',
            label: '正文灵犀共鸣微胶囊',
            keywords: '微胶囊 共鸣 导读 刷新间隔',
          ),
        ],
      ),
      const _SettingsCategorySpec(
        id: 'gateway',
        label: '远程网关与 Tailscale',
        subtitle: '桌面局域网直连、Tailscale 专网与阿里云 OSS 5G 加密中继协同',
        icon: LucideIcons.network,
        subSections: [
          _SettingsSubSectionSpec(
            id: 'gw_status',
            label: '三通道实时连通看板',
            keywords: '连通 延迟 测速 lan tailscale 5g 状态',
          ),
          _SettingsSubSectionSpec(
            id: 'gw_tailscale',
            label: '局域网与 Tailscale 专网',
            keywords: 'tailscale 局域网 端口 17890 token magicdns 100.',
          ),
          _SettingsSubSectionSpec(
            id: 'gw_oss_relay',
            label: 'OSS 5G 免组网加密中继',
            keywords: '5g 异地 中继 信标 beacon 加密',
          ),
        ],
      ),
      const _SettingsCategorySpec(
        id: 'vault',
        label: 'OSS 与加密保险箱',
        subtitle: '端到端 AES-256-GCM 零知识密钥备份与阿里云 OSS 图床存储',
        icon: LucideIcons.shieldCheck,
        subSections: [
          _SettingsSubSectionSpec(
            id: 'vault_e2ee',
            label: 'AES-256-GCM 配置保险箱',
            keywords: '保险箱 主密码 加密 解密 备份 恢复 vault',
          ),
          _SettingsSubSectionSpec(
            id: 'vault_oss',
            label: '阿里云 OSS 存储连接参数',
            keywords: 'oss bucket region access_key 阿里云 图床 域名',
          ),
        ],
      ),
      const _SettingsCategorySpec(
        id: 'notifications',
        label: '通知与推送',
        subtitle: 'Bark 推送服务器、AI 博客完成与后台同步异常提醒',
        icon: LucideIcons.bell,
        subSections: [
          _SettingsSubSectionSpec(
            id: 'notif_bark_conn',
            label: 'Bark 服务器与密钥配置',
            keywords: 'bark 通知 推送 cloudflare worker device_key iphone 服务器 私密路径 测试',
          ),
          _SettingsSubSectionSpec(
            id: 'notif_bark_events',
            label: '事件开关与多端防打扰',
            keywords: 'bark 博客 完成 异常 同步 冷却 去重 后台 前台 防打扰',
          ),
          _SettingsSubSectionSpec(
            id: 'notif_bark_style',
            label: '提醒级别、提示音与跳转',
            keywords: 'bark 铃声 声音 级别 active timeSensitive critical 归档 图标 deep link 跳转',
          ),
        ],
      ),
      const _SettingsCategorySpec(
        id: 'storage',
        label: '存储与旧库迁移',
        subtitle: '十万级 SQLite WAL + Zstd 冷热分离看板、缓存配额与旧库导入',
        icon: LucideIcons.database,
        subSections: [
          _SettingsSubSectionSpec(
            id: 'storage_stats',
            label: '十万级存储引擎实时看板',
            keywords: 'sqlite zstd 体积 文档数 高亮数 统计',
          ),
          _SettingsSubSectionSpec(
            id: 'storage_quota',
            label: '冷缓存配额与同步策略',
            keywords: '配额 lru 镜像 标签 #readerq',
          ),
          _SettingsSubSectionSpec(
            id: 'storage_migrate',
            label: '旧版 SQLite 无损迁移',
            keywords: '迁移 导入 旧库 readerq.db',
          ),
        ],
      ),
      _SettingsCategorySpec(
        id: 'appearance',
        label: '外观排版与语音朗读',
        subtitle: '世界名画毛玻璃、四套护眼阅读主题、字体版式与超拟人听书引擎',
        icon: LucideIcons.palette,
        subSections: [
          const _SettingsSubSectionSpec(
            id: 'app_gallery',
            label: '世界名画与毛玻璃画廊',
            keywords: '壁纸 名画 毛玻璃 透明度 画廊 列数',
          ),
          const _SettingsSubSectionSpec(
            id: 'app_theme',
            label: '四套全场景阅读主题',
            keywords: '主题 暗黑 深色 羊皮纸 翡翠 明亮',
          ),
          const _SettingsSubSectionSpec(
            id: 'app_typo',
            label: '字体排版与触觉反馈',
            keywords: '字体 字号 行距 页宽 震动 触觉 语速',
          ),
          const _SettingsSubSectionSpec(
            id: 'app_swipe',
            label: '文章列表滑动操作',
            keywords: '滑动 左滑 手势 抽屉 归档 删除 稍后读 收件箱 标签 更多 列表 swipe',
          ),
          if (!kIsWeb && Platform.isAndroid)
            const _SettingsSubSectionSpec(
              id: 'app_widgets',
              label: '桌面卡片小组件',
              keywords: '桌面 卡片 小组件 widget coloros oppo 读客日报 一键加桌',
            ),
          const _SettingsSubSectionSpec(
            id: 'app_tts',
            label: '超拟人文章朗读 (TTS)',
            keywords: '朗读 听书 语音 tts edge 晓晓 豆包 cosyvoice',
          ),
        ],
      ),
    ];
  }

  void _onDetailScrolled() {
    if (!mounted || !_detailScrollCtrl.hasClients) return;
    final cats = _buildCategoriesSpec(
      isApple: IcloudConfigSyncService.instance.isApplePlatform,
    );
    final curCat = cats.where((c) => c.id == _selectedTab).firstOrNull;
    if (curCat == null || curCat.subSections.isEmpty) return;

    String? matchedId = curCat.subSections.first.id;
    for (final sub in curCat.subSections) {
      final ctx = _sectionAnchorKeys[sub.id]?.currentContext;
      if (ctx == null) continue;
      final box = ctx.findRenderObject();
      if (box is RenderBox && box.hasSize) {
        final dy = box.localToGlobal(Offset.zero).dy;
        if (dy <= 240) {
          matchedId = sub.id;
        }
      }
    }
    if (matchedId != null && matchedId != _activeSubSectionId) {
      setState(() => _activeSubSectionId = matchedId);
    }
  }

  /// Scroll-Spy for Compact / Folded iPhone duo continuous-scroll settings:
  /// Highlights whichever top-level category header has scrolled into focus
  /// and keeps its pill centered in the horizontal top bar.
  void _onCompactScrolled() {
    if (!mounted || !_compactScrollCtrl.hasClients) return;
    final guardUntil = _compactProgrammaticScrollUntil;
    if (guardUntil != null && DateTime.now().isBefore(guardUntil)) {
      return;
    }

    final cats = _buildCategoriesSpec(
      isApple: IcloudConfigSyncService.instance.isApplePlatform,
    );
    if (cats.isEmpty) return;

    double viewportTop = 160.0;
    final vpBox = _compactViewportKey.currentContext?.findRenderObject();
    if (vpBox is RenderBox && vpBox.hasSize) {
      viewportTop = vpBox.localToGlobal(Offset.zero).dy;
    }

    // Threshold slightly below the top of the scrollable area so the section
    // comfortably entering the upper viewport becomes active immediately.
    final spyLine = viewportTop + 72.0;
    String matchedCatId = cats.first.id;
    for (final cat in cats) {
      final ctx = _compactCategoryKeys[cat.id]?.currentContext;
      if (ctx == null) continue;
      final box = ctx.findRenderObject();
      if (box is RenderBox && box.hasSize) {
        final dy = box.localToGlobal(Offset.zero).dy;
        if (dy <= spyLine) {
          matchedCatId = cat.id;
        }
      }
    }

    // Near the bottom of the scroll view, highlight the final visible category.
    final pos = _compactScrollCtrl.position;
    if (pos.maxScrollExtent > 0 && pos.pixels >= pos.maxScrollExtent - 24) {
      for (var i = cats.length - 1; i >= 0; i--) {
        if (_compactCategoryKeys[cats[i].id]?.currentContext != null) {
          matchedCatId = cats[i].id;
          break;
        }
      }
    }

    if (matchedCatId != _selectedTab) {
      setState(() => _selectedTab = matchedCatId);
      _revealCompactTabPill(matchedCatId);
    }
  }

  void _revealCompactTabPill(String categoryId) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final chipCtx = _compactTabChipKeys[categoryId]?.currentContext;
      if (chipCtx != null) {
        Scrollable.ensureVisible(
          chipCtx,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          alignment: 0.35,
        );
      }
    });
  }

  void _jumpToCompactCategory(String categoryId) {
    ReaderHaptics.selectionTick(bypassThrottle: true);
    _compactProgrammaticScrollUntil =
        DateTime.now().add(const Duration(milliseconds: 520));
    setState(() => _selectedTab = categoryId);
    _revealCompactTabPill(categoryId);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final sectionCtx = _compactCategoryKeys[categoryId]?.currentContext;
      if (sectionCtx != null) {
        Scrollable.ensureVisible(
          sectionCtx,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOutCubic,
          alignment: 0.01,
        );
      }
    });
  }

  Widget _buildCategoryPanel(
    String categoryId,
    ReaderPalette palette,
    AppSettings settings,
    AsyncValue<LibraryStats> statsAsync,
  ) {
    return switch (categoryId) {
      'accounts' => _buildAccountsAndSourcesTab(palette, settings),
      'ai_engine' => _buildAiEngineTab(palette, settings),
      'agent' => AgentSettingsTab(
          key: const ValueKey('settings_panel_agent_work'),
          mode: AgentSettingsPanelMode.agentMcpAndWork,
          wrapSection: _wrapSectionAnchor,
        ),
      'gateway' => AgentSettingsTab(
          key: const ValueKey('settings_panel_remote_gateway'),
          mode: AgentSettingsPanelMode.remoteTailscaleGateway,
          wrapSection: _wrapSectionAnchor,
        ),
      'vault' => _buildOssAndVaultTab(palette),
      'notifications' => _buildBarkNotificationsTab(palette, settings),
      'storage' =>
        _buildStorageAndMigrationTab(palette, settings, statsAsync),
      'appearance' => _buildAppearanceAndTtsTab(palette, settings),
      _ => _buildSyncAndOfflineTab(palette, settings),
    };
  }

  Widget _buildCompactContinuousSettings({
    required ReaderPalette palette,
    required AppSettings settings,
    required AsyncValue<LibraryStats> statsAsync,
    required List<_SettingsCategorySpec> categories,
  }) {
    final q = _navSearchQuery.trim().toLowerCase();
    final isSearching = q.isNotEmpty;
    final visibleCategories = isSearching
        ? categories.where((cat) {
            if (cat.label.toLowerCase().contains(q) ||
                cat.subtitle.toLowerCase().contains(q)) {
              return true;
            }
            return cat.subSections.any(
              (s) => '${s.label} ${s.keywords}'.toLowerCase().contains(q),
            );
          }).toList()
        : categories;

    final activeCatId = visibleCategories.any((c) => c.id == _selectedTab)
        ? _selectedTab
        : (visibleCategories.isNotEmpty ? visibleCategories.first.id : 'sync');

    final mq = MediaQuery.of(context);
    final boostedScaler = TextScaler.linear(
      math.max(mq.textScaler.scale(1.0), 1.05),
    );

    return Column(
      key: const ValueKey('compact_continuous_settings'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Sticky Header: Large Title + Search + Horizontal Scrollable Category Bar
        FrostedGlassSurface(
          palette: palette,
          borderRadius: BorderRadius.zero,
          blurSigma: 24,
          opacityBoost: 0.04,
          customBorderColor: Colors.transparent,
          borderWidth: 0,
          showShadow: false,
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '系统设置',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.3,
                        color: palette.textPrimary,
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: palette.accentSoft,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: palette.accent.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Text(
                      'v2.0.6',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: palette.accent,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              SizedBox(
                height: 38,
                child: ShadInput(
                  controller: _navSearchCtrl,
                  onChanged: (v) => setState(() => _navSearchQuery = v),
                  placeholder: Text(
                    '搜索设置项（如 Tailscale / 生图 / 朗读）…',
                    style: TextStyle(
                      fontSize: 13.5,
                      color: palette.textMuted,
                    ),
                  ),
                  style: TextStyle(
                    fontSize: 14,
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
                  suffix: isSearching
                      ? GestureDetector(
                          onTap: () {
                            _navSearchCtrl.clear();
                            setState(() => _navSearchQuery = '');
                          },
                          child: Icon(
                            LucideIcons.x,
                            size: 15,
                            color: palette.textMuted,
                          ),
                        )
                      : null,
                ),
              ),
              if (visibleCategories.isNotEmpty) ...[
                const SizedBox(height: 10),
                SingleChildScrollView(
                  key: const ValueKey('compact_settings_horizontal_tabs'),
                  controller: _compactTabBarCtrl,
                  scrollDirection: Axis.horizontal,
                  physics: const BouncingScrollPhysics(),
                  child: Row(
                    children: [
                      for (var i = 0; i < visibleCategories.length; i++) ...[
                        if (i > 0) const SizedBox(width: 8),
                        Builder(
                          builder: (context) {
                            final cat = visibleCategories[i];
                            final selected = activeCatId == cat.id;
                            final chipKey = _compactTabChipKeys.putIfAbsent(
                              cat.id,
                              () => GlobalKey(),
                            );
                            return GestureDetector(
                              key: chipKey,
                              behavior: HitTestBehavior.opaque,
                              onTap: () => _jumpToCompactCategory(cat.id),
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 160),
                                height: 38,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 13,
                                ),
                                decoration: BoxDecoration(
                                  color: selected
                                      ? palette.accent
                                      : palette.surfaceElevated
                                          .withValues(alpha: 0.85),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: selected
                                        ? palette.accent
                                        : palette.border,
                                    width: selected ? 1.2 : 1.0,
                                  ),
                                  boxShadow: selected
                                      ? [
                                          BoxShadow(
                                            color: palette.accent
                                                .withValues(alpha: 0.24),
                                            blurRadius: 8,
                                            offset: const Offset(0, 2),
                                          ),
                                        ]
                                      : const [],
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      cat.icon,
                                      size: 15,
                                      color: selected
                                          ? Colors.white
                                          : palette.textSecondary,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      cat.label,
                                      style: TextStyle(
                                        fontSize: 13.8,
                                        fontWeight: selected
                                            ? FontWeight.w800
                                            : FontWeight.w600,
                                        color: selected
                                            ? Colors.white
                                            : palette.textPrimary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        Divider(height: 1, thickness: 1, color: palette.border),

        // Continuous Unified Vertical Settings Stream (All sections rendered sequentially)
        Expanded(
          key: _compactViewportKey,
          child: MediaQuery(
            data: mq.copyWith(textScaler: boostedScaler),
            child: visibleCategories.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        '未找到匹配「$_navSearchQuery」的设置项',
                        style: TextStyle(
                          fontSize: 14.5,
                          color: palette.textMuted,
                        ),
                      ),
                    ),
                  )
                : SingleChildScrollView(
                    key: const ValueKey('compact_settings_main_scroll'),
                    controller: _compactScrollCtrl,
                    padding: EdgeInsets.fromLTRB(
                      14,
                      16,
                      14,
                      88 + mq.padding.bottom,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var i = 0; i < visibleCategories.length; i++) ...[
                          if (i > 0) ...[
                            const SizedBox(height: 24),
                            Divider(
                              height: 1,
                              color: palette.border.withValues(alpha: 0.7),
                            ),
                            const SizedBox(height: 22),
                          ],
                          Builder(
                            builder: (context) {
                              final cat = visibleCategories[i];
                              final sectionKey =
                                  _compactCategoryKeys.putIfAbsent(
                                cat.id,
                                () => GlobalKey(),
                              );
                              return Column(
                                key: sectionKey,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 12),
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.center,
                                      children: [
                                        Container(
                                          width: 34,
                                          height: 34,
                                          decoration: BoxDecoration(
                                            color: palette.accentSoft,
                                            borderRadius:
                                                BorderRadius.circular(10),
                                          ),
                                          child: Icon(
                                            cat.icon,
                                            size: 17,
                                            color: palette.accent,
                                          ),
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                cat.label,
                                                style: TextStyle(
                                                  fontSize: 17.5,
                                                  fontWeight: FontWeight.w800,
                                                  color: palette.textPrimary,
                                                ),
                                              ),
                                              const SizedBox(height: 2),
                                              Text(
                                                cat.subtitle,
                                                style: TextStyle(
                                                  fontSize: 12.8,
                                                  height: 1.35,
                                                  color: palette.textSecondary,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  _buildCategoryPanel(
                                    cat.id,
                                    palette,
                                    settings,
                                    statsAsync,
                                  ),
                                ],
                              );
                            },
                          ),
                        ],
                      ],
                    ),
                  ),
          ),
        ),
      ],
    );
  }

  void _jumpToSection(
    String categoryId,
    String? subSectionId, {
    bool enterCompactDetail = false,
  }) {
    ReaderHaptics.selectionTick(bypassThrottle: true);
    final cats = _buildCategoriesSpec(
      isApple: IcloudConfigSyncService.instance.isApplePlatform,
    );
    final targetCat = cats.where((c) => c.id == categoryId).firstOrNull;
    final fallbackSub = targetCat?.subSections.firstOrNull?.id;
    final switchedCategory = _selectedTab != categoryId;

    setState(() {
      _selectedTab = categoryId;
      _expandedCategoryIds.add(categoryId);
      _activeSubSectionId = subSectionId ?? fallbackSub;
      if (subSectionId != null) {
        _highlightedSectionId = subSectionId;
      }
    });

    if (enterCompactDetail) {
      ref.read(settingsCompactPaneModeProvider.notifier).state = 'detail';
    }

    if (subSectionId != null) {
      _highlightClearTimer?.cancel();
      _highlightClearTimer = Timer(const Duration(milliseconds: 1450), () {
        if (mounted && _highlightedSectionId == subSectionId) {
          setState(() => _highlightedSectionId = null);
        }
      });
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (subSectionId == null) {
        if (_detailScrollCtrl.hasClients) {
          _detailScrollCtrl.animateTo(
            0,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
          );
        }
        return;
      }

      void scrollNow() {
        final ctx = _sectionAnchorKeys[subSectionId]?.currentContext;
        if (ctx != null) {
          Scrollable.ensureVisible(
            ctx,
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeOutCubic,
            alignment: 0.03,
          );
        }
      }

      if (switchedCategory) {
        if (_detailScrollCtrl.hasClients) {
          _detailScrollCtrl.jumpTo(0);
        }
        Future<void>.delayed(const Duration(milliseconds: 45), () {
          if (mounted) scrollNow();
        });
      } else {
        scrollNow();
      }
    });
  }

  Widget _buildMailStyleSettingsSidebar({
    required ReaderPalette palette,
    required List<_SettingsCategorySpec> categories,
    required bool isCompactFullScreen,
  }) {
    final q = _navSearchQuery.trim().toLowerCase();
    final isSearching = q.isNotEmpty;

    return FrostedGlassSurface(
      palette: palette,
      borderRadius: BorderRadius.zero,
      blurSigma: 26,
      opacityBoost: 0.03,
      customBorderColor: Colors.transparent,
      borderWidth: 0,
      showShadow: false,
      child: Container(
        decoration: BoxDecoration(
          border: isCompactFullScreen
              ? null
              : Border(
                  right: BorderSide(color: palette.border, width: 1),
                ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Mail-Client Folder Pane Header + Quick Search
            Padding(
              padding: EdgeInsets.fromLTRB(
                16,
                isCompactFullScreen ? 14 : 18,
                16,
                12,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '系统设置',
                          style: TextStyle(
                            fontSize: 17.5,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.3,
                            color: palette.textPrimary,
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7.5,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: palette.accentSoft,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: palette.accent.withValues(alpha: 0.35),
                          ),
                        ),
                        child: Text(
                          'v2.0.6',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            color: palette.accent,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '二级导航目录与三级子项快速定位',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: palette.textMuted,
                    ),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    height: 34,
                    child: ShadInput(
                      controller: _navSearchCtrl,
                      onChanged: (v) => setState(() => _navSearchQuery = v),
                      placeholder: Text(
                        '搜索设置项（如 Tailscale / 生图）…',
                        style: TextStyle(
                          fontSize: 12,
                          color: palette.textMuted,
                        ),
                      ),
                      style: TextStyle(
                        fontSize: 12.5,
                        color: palette.textPrimary,
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 5,
                      ),
                      prefix: Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: Icon(
                          LucideIcons.search,
                          size: 13.5,
                          color: palette.textMuted,
                        ),
                      ),
                      suffix: isSearching
                          ? GestureDetector(
                              onTap: () {
                                _navSearchCtrl.clear();
                                setState(() => _navSearchQuery = '');
                              },
                              child: Icon(
                                LucideIcons.x,
                                size: 13.5,
                                color: palette.textMuted,
                              ),
                            )
                          : null,
                    ),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: palette.border),

            // 2nd-Level Categories + Expandable 3rd-Level Anchor Sub-Items
            Expanded(
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  10,
                  10,
                  10,
                  isCompactFullScreen ? 90 : 28,
                ),
                children: [
                  for (final cat in categories) ...[
                    Builder(
                      builder: (context) {
                        final catMatches = !isSearching ||
                            cat.label.toLowerCase().contains(q) ||
                            cat.subtitle.toLowerCase().contains(q);
                        final matchingSubs = cat.subSections.where((s) {
                          if (!isSearching || catMatches) return true;
                          return '${s.label} ${s.keywords}'
                              .toLowerCase()
                              .contains(q);
                        }).toList();

                        if (isSearching && !catMatches && matchingSubs.isEmpty) {
                          return const SizedBox.shrink();
                        }

                        final isSelectedCat =
                            !isCompactFullScreen && _selectedTab == cat.id;
                        final isExpanded = isSearching ||
                            isCompactFullScreen ||
                            isSelectedCat ||
                            _expandedCategoryIds.contains(cat.id);

                        return Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              InkWell(
                                borderRadius: BorderRadius.circular(10),
                                onTap: () {
                                  if (isCompactFullScreen) {
                                    _jumpToSection(
                                      cat.id,
                                      null,
                                      enterCompactDetail: true,
                                    );
                                  } else if (_selectedTab == cat.id) {
                                    setState(() {
                                      if (_expandedCategoryIds
                                          .contains(cat.id)) {
                                        _expandedCategoryIds.remove(cat.id);
                                      } else {
                                        _expandedCategoryIds.add(cat.id);
                                      }
                                    });
                                  } else {
                                    _jumpToSection(cat.id, null);
                                  }
                                },
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 150),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 8.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isSelectedCat
                                        ? palette.accentSoft
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                      color: isSelectedCat
                                          ? palette.accent
                                              .withValues(alpha: 0.45)
                                          : Colors.transparent,
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(
                                        cat.icon,
                                        size: 15.5,
                                        color: isSelectedCat
                                            ? palette.accent
                                            : palette.textSecondary,
                                      ),
                                      const SizedBox(width: 9),
                                      Expanded(
                                        child: Text(
                                          cat.label,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 13.2,
                                            fontWeight: isSelectedCat
                                                ? FontWeight.w800
                                                : FontWeight.w600,
                                            color: isSelectedCat
                                                ? palette.accent
                                                : palette.textPrimary,
                                          ),
                                        ),
                                      ),
                                      GestureDetector(
                                        behavior: HitTestBehavior.opaque,
                                        onTap: () {
                                          setState(() {
                                            if (isExpanded) {
                                              _expandedCategoryIds
                                                  .remove(cat.id);
                                            } else {
                                              _expandedCategoryIds.add(cat.id);
                                            }
                                          });
                                        },
                                        child: Padding(
                                          padding: const EdgeInsets.all(2),
                                          child: Icon(
                                            isExpanded
                                                ? LucideIcons.chevronDown
                                                : LucideIcons.chevronRight,
                                            size: 13.5,
                                            color: palette.textMuted,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),

                              // 3rd-Level Sub-Sections Tree Guide
                              if (isExpanded && matchingSubs.isNotEmpty)
                                Container(
                                  margin:
                                      const EdgeInsets.fromLTRB(17, 3, 2, 5),
                                  padding: const EdgeInsets.only(left: 10),
                                  decoration: BoxDecoration(
                                    border: Border(
                                      left: BorderSide(
                                        color: isSelectedCat
                                            ? palette.accent
                                                .withValues(alpha: 0.35)
                                            : palette.border,
                                        width: 1.5,
                                      ),
                                    ),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      for (final sub in matchingSubs)
                                        Builder(
                                          builder: (context) {
                                            final isSubActive =
                                                !isCompactFullScreen &&
                                                    _selectedTab == cat.id &&
                                                    _activeSubSectionId ==
                                                        sub.id;
                                            return InkWell(
                                              borderRadius:
                                                  BorderRadius.circular(7),
                                              onTap: () => _jumpToSection(
                                                cat.id,
                                                sub.id,
                                                enterCompactDetail:
                                                    isCompactFullScreen,
                                              ),
                                              child: Padding(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 8,
                                                  vertical: 6,
                                                ),
                                                child: Row(
                                                  children: [
                                                    Container(
                                                      width: 5.5,
                                                      height: 5.5,
                                                      decoration: BoxDecoration(
                                                        shape: BoxShape.circle,
                                                        color: isSubActive
                                                            ? palette.accent
                                                            : palette.textMuted
                                                                .withValues(
                                                                    alpha:
                                                                        0.45),
                                                      ),
                                                    ),
                                                    const SizedBox(width: 8),
                                                    Expanded(
                                                      child: Text(
                                                        sub.label,
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: TextStyle(
                                                          fontSize: 12.1,
                                                          fontWeight:
                                                              isSubActive
                                                                  ? FontWeight
                                                                      .w700
                                                                  : FontWeight
                                                                      .w500,
                                                          color: isSubActive
                                                              ? palette.accent
                                                              : palette
                                                                  .textSecondary,
                                                        ),
                                                      ),
                                                    ),
                                                    if (isCompactFullScreen)
                                                      Icon(
                                                        LucideIcons
                                                            .chevronRight,
                                                        size: 12.5,
                                                        color:
                                                            palette.textMuted,
                                                      ),
                                                  ],
                                                ),
                                              ),
                                            );
                                          },
                                        ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                        );
                      },
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<({String tabId, String? sectionId})?>(
      pendingSettingsTargetProvider,
      (_, next) {
        if (next != null) {
          ref.read(pendingSettingsTargetProvider.notifier).state = null;
          _jumpToSection(
            next.tabId,
            next.sectionId,
            enterCompactDetail: true,
          );
        }
      },
    );
    ref.listen<AppSettings>(settingsProvider, (prev, next) {
      final cloudUpdated = prev != null &&
          next.icloudAppliedMs > 0 &&
          next.icloudAppliedMs != prev.icloudAppliedMs;
      if (cloudUpdated) {
        _hydrateControllersFromSettings(next, force: true);
        _refreshIcloudStatus();
      } else if (!_controllersHydrated &&
          (next.readwiseToken != null ||
              next.openaiApiKey != null ||
              next.ossBucket != null)) {
        _hydrateControllersFromSettings(next);
      }
    });

    final palette = ref.watch(paletteProvider);
    final settings = ref.watch(settingsProvider);
    final statsAsync = ref.watch(libraryStatsProvider);
    final glassScope = MasterpieceGlassScope.of(context);
    final isApple = IcloudConfigSyncService.instance.isApplePlatform;
    final categories = _buildCategoriesSpec(isApple: isApple);
    final currentCategory = categories
            .where((c) => c.id == _selectedTab)
            .firstOrNull ??
        categories.first;

    return ColoredBox(
      color: glassScope.enabled ? Colors.transparent : palette.background,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isMailSplitLayout = constraints.maxWidth >= 640.0;

          // Compact / Folded iPhone duo & Portrait Phone:
          // Sticky top horizontal category bar + unified continuous vertical scroll + live Scroll-Spy!
          if (!isMailSplitLayout) {
            return _buildCompactContinuousSettings(
              palette: palette,
              settings: settings,
              statsAsync: statsAsync,
              categories: categories,
            );
          }

          final activeTabContent = _buildCategoryPanel(
            _selectedTab,
            palette,
            settings,
            statsAsync,
          );

          final detailStream = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Mail-Client Style Right Pane Sticky Breadcrumb Header
              FrostedGlassSurface(
                palette: palette,
                borderRadius: BorderRadius.zero,
                blurSigma: 22,
                opacityBoost: 0.03,
                customBorderColor: Colors.transparent,
      borderWidth: 0,
      showShadow: false,
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 13,
                ),
                child: Container(
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(
                        color: palette.border.withValues(alpha: 0.65),
                        width: 0.8,
                      ),
                    ),
                  ),
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Row(
                    children: [
                      Container(
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(
                          color: palette.accentSoft,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(
                          currentCategory.icon,
                          size: 15.5,
                          color: palette.accent,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              currentCategory.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                color: palette.textPrimary,
                              ),
                            ),
                            Text(
                              currentCategory.subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.8,
                                color: palette.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  controller: _detailScrollCtrl,
                  padding: EdgeInsets.fromLTRB(
                    24,
                    18,
                    24,
                    64 + MediaQuery.paddingOf(context).bottom,
                  ),
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 880),
                      child: activeTabContent,
                    ),
                  ),
                ),
              ),
            ],
          );

          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: 252,
                child: _buildMailStyleSettingsSidebar(
                  palette: palette,
                  categories: categories,
                  isCompactFullScreen: false,
                ),
              ),
              Expanded(child: detailStream),
            ],
          );
        },
      ),
    );
  }

  String _formatSyncIsoShort(String? iso) {
    if (iso == null || iso.trim().isEmpty) return '尚未完成首次同步';
    final dt = DateTime.tryParse(iso)?.toLocal();
    if (dt == null) return iso;
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dt.month}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';
  }

  String _formatCountWithComma(int n, {bool capped = false}) {
    final s = n.toString();
    final buf = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
      buf.write(s[i]);
    }
    return capped ? '${buf.toString()}+' : buf.toString();
  }

  // ===========================================================================
  // Tab 0 (Default First Screen): 同步与离线 (Cloud Diff + Official Reader Offline Toggles)
  // ===========================================================================
  Widget _buildSyncAndOfflineTab(ReaderPalette palette, AppSettings settings) {
    final statusAsync = ref.watch(offlineSyncStatusProvider);
    final syncState = ref.watch(syncControllerProvider);
    final data = statusAsync.valueOrNull ?? const <String, dynamic>{};

    final hasToken = (settings.readwiseToken ?? '').trim().isNotEmpty;
    final lastV3Sync = data['last_v3_sync']?.toString();
    final hasIncrementalCursor =
        lastV3Sync != null && lastV3Sync.trim().isNotEmpty;

    final localTotalDocs = (data['local_total_docs'] as num?)?.toInt() ?? 0;
    final localHighlights = (data['local_highlights'] as num?)?.toInt() ?? 0;
    final outboxPending = (data['outbox_pending'] as num?)?.toInt() ?? 0;
    final bodyCacheBytes = (data['body_cache_bytes'] as num?)?.toInt() ?? 0;
    final bodyCacheMb = (bodyCacheBytes / (1024 * 1024)).toStringAsFixed(1);

    final localBuckets =
        (data['buckets'] as Map?)?.cast<String, dynamic>() ?? const {};
    final cloudMap =
        (data['cached_cloud'] as Map?)?.cast<String, dynamic>();
    final cloudBuckets =
        (cloudMap?['buckets'] as Map?)?.cast<String, dynamic>() ?? const {};

    final int? cloudTotalDocs = (cloudMap?['total_docs'] as num?)?.toInt();
    final bool cloudTotalCapped = cloudMap?['total_docs_capped'] == true;
    final int? cloudHighlights = (cloudMap?['highlights'] as num?)?.toInt();

    ({int localMeta, int downloaded, int? cloudCount, bool cloudCapped})
        readBucket(String key) {
      final lb = (localBuckets[key] as Map?)?.cast<String, dynamic>();
      final cb = (cloudBuckets[key] as Map?)?.cast<String, dynamic>();
      return (
        localMeta: (lb?['total_meta'] as num?)?.toInt() ?? 0,
        downloaded: (lb?['downloaded_bodies'] as num?)?.toInt() ?? 0,
        cloudCount: (cb?['count'] as num?)?.toInt(),
        cloudCapped: cb?['capped'] == true,
      );
    }

    final bInbox = readBucket('inbox');
    final bLater = readBucket('later');
    final bArchive = readBucket('archive');
    final bFeed = readBucket('feed');

    int? effectiveBucketCloud(
        ({int localMeta, int downloaded, int? cloudCount, bool cloudCapped}) b) {
      if (b.cloudCount == null) return null;
      return b.cloudCapped ? math.max(b.cloudCount!, b.localMeta) : b.cloudCount;
    }

    final int? effectiveCloudTotalDocs = cloudTotalDocs != null
        ? ((effectiveBucketCloud(bInbox) ?? 0) +
            (effectiveBucketCloud(bLater) ?? 0) +
            (effectiveBucketCloud(bArchive) ?? 0) +
            (effectiveBucketCloud(bFeed) ?? 0))
        : null;

    final bool v2FullAligned = data['v2_full_aligned'] == true;
    final hlDiff =
        cloudHighlights != null ? (cloudHighlights - localHighlights) : null;
    final bool hasUnalignedHlGap =
        hlDiff != null && hlDiff > 0 && !v2FullAligned;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1. Local vs Cloud Diff & Incremental Sync Card
        _wrapSectionAnchor(
          'sync_diff',
          FrostedShadCard(
            palette: palette,
            padding: const EdgeInsets.all(20),
            title: Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(LucideIcons.cloudCog, size: 18, color: palette.accent),
                  const SizedBox(width: 8),
                  Text(
                    '本地与云端同步对比',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: palette.textPrimary,
                    ),
                  ),
                ],
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(
                  color: (hasIncrementalCursor
                          ? palette.success
                          : palette.warning)
                      .withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  hasIncrementalCursor ? '● 极速增量已就绪' : '○ 待建立增量游标',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: hasIncrementalCursor
                        ? palette.success
                        : palette.warning,
                  ),
                ),
              ),
            ],
          ),
          description: Text(
            '实时对比本机已同步文章、划线数量与 Readwise 云端差异。日常点击「同步」仅拉取增量变更与已开启离线分组，1~2 秒即完成。',
            style: TextStyle(fontSize: 12.5, color: palette.textSecondary),
          ),
          child: Padding(
            padding: const EdgeInsets.only(top: 14),
            child: !hasToken
                ? Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: palette.surfaceElevated.withValues(alpha: 0.7),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: palette.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '尚未配置 Readwise Access Token',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: palette.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '请先前往「账号与数据源」填入 Readwise Token（或从 iCloud 一键拉取恢复），即可查看云端实时对比并开启增量同步。',
                          style: TextStyle(
                              fontSize: 12, color: palette.textSecondary),
                        ),
                        const SizedBox(height: 10),
                        ShadButton.outline(
                          size: ShadButtonSize.sm,
                          onPressed: () =>
                              _jumpToSection('accounts', 'acc_readwise'),
                          child: const Flexible(
                            child: Text(
                              '前往配置 Token',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ],
                    ),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Summary KPI Grid (Articles + Highlights)
                      Row(
                        children: [
                          Expanded(
                            child: _buildDiffMetricBox(
                              palette: palette,
                              icon: LucideIcons.fileText,
                              label: '文章元数据',
                              localText:
                                  '本地 ${_formatCountWithComma(localTotalDocs)}',
                              cloudText: effectiveCloudTotalDocs != null
                                  ? '云端 ${_formatCountWithComma(effectiveCloudTotalDocs, capped: cloudTotalCapped)}'
                                  : (_isProbingCloudDiff ? '云端校验中...' : '云端待校验'),
                              badgeText: outboxPending > 0
                                  ? '待回写 $outboxPending'
                                  : (effectiveCloudTotalDocs != null &&
                                          localTotalDocs >=
                                              effectiveCloudTotalDocs
                                      ? '✓ 已对齐'
                                      : null),
                              badgeIsAccent: outboxPending > 0,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _buildDiffMetricBox(
                              palette: palette,
                              icon: LucideIcons.highlighter,
                              label: '划线与批注',
                              localText:
                                  '本地 ${_formatCountWithComma(localHighlights)}',
                              cloudText: cloudHighlights != null
                                  ? '云端 ${_formatCountWithComma(cloudHighlights)}'
                                  : (_isProbingCloudDiff ? '云端校验中...' : '云端待校验'),
                              badgeText: hlDiff != null
                                  ? (hasUnalignedHlGap
                                      ? '差 +${_formatCountWithComma(hlDiff)}'
                                      : (hlDiff > 0 && v2FullAligned
                                          ? '✓ 已对齐（合并重复）'
                                          : '✓ 已对齐'))
                                  : null,
                              badgeIsAccent: hasUnalignedHlGap,
                              trailingActionLabel:
                                  hasUnalignedHlGap && !syncState.isSyncing
                                      ? '补齐 ›'
                                      : null,
                              onTrailingAction:
                                  hasUnalignedHlGap && !syncState.isSyncing
                                      ? () => unawaited(
                                            ref
                                                .read(syncControllerProvider
                                                    .notifier)
                                                .startHighlightsBackfill(),
                                          )
                                      : null,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),

                      // Per-Bucket Diff Breakdown Table
                      Container(
                        decoration: BoxDecoration(
                          color: palette.surfaceElevated.withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: palette.border),
                        ),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8),
                        child: Column(
                          children: [
                            _buildBucketDiffRow(
                              palette: palette,
                              icon: LucideIcons.inbox,
                              title: '收件箱 (Inbox)',
                              bucketKey: 'inbox',
                              localCount: bInbox.localMeta,
                              cloudCount: bInbox.cloudCount,
                              cloudCapped: bInbox.cloudCapped,
                              downloadBodiesOnSync: settings.offlineInbox,
                              isSyncing: syncState.isSyncing,
                            ),
                            Divider(height: 12, color: palette.border),
                            _buildBucketDiffRow(
                              palette: palette,
                              icon: LucideIcons.clock,
                              title: '稍后阅读 (Later)',
                              bucketKey: 'later',
                              localCount: bLater.localMeta,
                              cloudCount: bLater.cloudCount,
                              cloudCapped: bLater.cloudCapped,
                              downloadBodiesOnSync: settings.offlineLater,
                              isSyncing: syncState.isSyncing,
                            ),
                            Divider(height: 12, color: palette.border),
                            _buildBucketDiffRow(
                              palette: palette,
                              icon: LucideIcons.archive,
                              title: '归档 (Archive)',
                              bucketKey: 'archive',
                              localCount: bArchive.localMeta,
                              cloudCount: bArchive.cloudCount,
                              cloudCapped: bArchive.cloudCapped,
                              downloadBodiesOnSync: settings.offlineArchive,
                              isSyncing: syncState.isSyncing,
                            ),
                            Divider(height: 12, color: palette.border),
                            _buildBucketDiffRow(
                              palette: palette,
                              icon: LucideIcons.rss,
                              title: 'RSS 订阅 (Feed)',
                              bucketKey: 'feed',
                              localCount: bFeed.localMeta,
                              cloudCount: bFeed.cloudCount,
                              cloudCapped: bFeed.cloudCapped,
                              downloadBodiesOnSync: settings.offlineFeed,
                              isSyncing: syncState.isSyncing,
                            ),
                          ],
                        ),
                      ),

                      if (_cloudProbeError != null) ...[
                        const SizedBox(height: 8),
                        Text(
                          '云端对比提示：$_cloudProbeError',
                          style: TextStyle(fontSize: 12, color: palette.danger),
                        ),
                      ],

                      const SizedBox(height: 10),
                      Text(
                        '最近增量时间点：${_formatSyncIsoShort(lastV3Sync)}',
                        style: TextStyle(fontSize: 11.5, color: palette.textMuted),
                      ),
                      const SizedBox(height: 12),

                      // Action Buttons
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (syncState.isSyncing)
                            ShadButton.destructive(
                              size: ShadButtonSize.sm,
                              icon: const Icon(LucideIcons.square, size: 13),
                              onPressed: () => ref
                                  .read(syncControllerProvider.notifier)
                                  .cancelSync(),
                              child: Text(
                                switch (syncState.phase) {
                                  'offline_bucket' || 'prefetch' =>
                                    syncState.total > 0
                                        ? '停止离线下载 (${syncState.fetched}/${syncState.total})'
                                        : '停止离线下载',
                                  'highlights' => syncState.total > 0
                                      ? '停止同步划线 (${syncState.fetched}/${syncState.total} 批)'
                                      : '停止同步划线',
                                  _ => syncState.total > 0
                                      ? '停止增量同步 (${syncState.fetched}/${syncState.total})'
                                      : '停止同步',
                                },
                              ),
                            )
                          else
                            ShadButton(
                              size: ShadButtonSize.sm,
                              icon: const Icon(LucideIcons.zap, size: 14),
                              onPressed: () async {
                                await ref
                                    .read(syncControllerProvider.notifier)
                                    .startSync(full: false);
                                if (mounted) {
                                  unawaited(_probeCloudDiffNow());
                                }
                              },
                              child: const Text('立即增量同步'),
                            ),
                          ShadButton.outline(
                            size: ShadButtonSize.sm,
                            icon: _isProbingCloudDiff
                                ? SizedBox(
                                    width: 13,
                                    height: 13,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: palette.accent,
                                    ),
                                  )
                                : const Icon(LucideIcons.refreshCw, size: 13),
                            onPressed:
                                _isProbingCloudDiff ? null : _probeCloudDiffNow,
                            child: Text(
                              _isProbingCloudDiff ? '正在核对云端...' : '刷新云端对比',
                            ),
                          ),
                          if (!syncState.isSyncing)
                            ShadButton.ghost(
                              size: ShadButtonSize.sm,
                              onPressed: () => _confirmFullMetadataSync(palette),
                              child: Text(
                                '全量补齐历史索引',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: palette.textSecondary,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
          ),
        ),
        ),

        const SizedBox(height: 16),

        // 2. Official Readwise Reader Style `Available Offline` 4-Bucket Card
        _wrapSectionAnchor(
          'sync_offline',
          FrostedShadCard(
            palette: palette,
            padding: const EdgeInsets.all(20),
            title: Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(LucideIcons.hardDriveDownload,
                      size: 18, color: palette.accent),
                  const SizedBox(width: 8),
                  Text(
                    '离线文档下载',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: palette.textPrimary,
                    ),
                  ),
                ],
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(
                  color: palette.accentSoft,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '离线占用 $bodyCacheMb MB',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: palette.accent,
                  ),
                ),
              ),
            ],
          ),
          description: Text(
            '参考官方 Reader 离线策略：默认仅开启「收件箱」。勾选后自动在后台高速拉取全文排版包；关闭开关将自动清理该分组的离线正文缓存以释放空间（标题与划线完整保留）。',
            style: TextStyle(fontSize: 12.5, color: palette.textSecondary),
          ),
          child: Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'AVAILABLE OFFLINE · 离线可用分组',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.8,
                    color: palette.textMuted,
                  ),
                ),
                const SizedBox(height: 12),
                _buildOfficialOfflineToggleItem(
                  palette: palette,
                  icon: LucideIcons.inbox,
                  title: '收件箱 (Inbox)',
                  bucketKey: 'inbox',
                  settingKey: 'offline_inbox',
                  enabled: settings.offlineInbox,
                  downloadedBodies: bInbox.downloaded,
                  localMeta: bInbox.localMeta,
                  cloudCount: bInbox.cloudCount,
                  cloudCapped: bInbox.cloudCapped,
                  syncState: syncState,
                ),
                const SizedBox(height: 18),
                _buildOfficialOfflineToggleItem(
                  palette: palette,
                  icon: LucideIcons.clock,
                  title: '稍后阅读 (Later)',
                  bucketKey: 'later',
                  settingKey: 'offline_later',
                  enabled: settings.offlineLater,
                  downloadedBodies: bLater.downloaded,
                  localMeta: bLater.localMeta,
                  cloudCount: bLater.cloudCount,
                  cloudCapped: bLater.cloudCapped,
                  syncState: syncState,
                ),
                const SizedBox(height: 18),
                _buildOfficialOfflineToggleItem(
                  palette: palette,
                  icon: LucideIcons.archive,
                  title: '归档 (Archive)',
                  bucketKey: 'archive',
                  settingKey: 'offline_archive',
                  enabled: settings.offlineArchive,
                  downloadedBodies: bArchive.downloaded,
                  localMeta: bArchive.localMeta,
                  cloudCount: bArchive.cloudCount,
                  cloudCapped: bArchive.cloudCapped,
                  syncState: syncState,
                ),
                const SizedBox(height: 18),
                _buildOfficialOfflineToggleItem(
                  palette: palette,
                  icon: LucideIcons.rss,
                  title: 'RSS 订阅 (Feed)',
                  bucketKey: 'feed',
                  settingKey: 'offline_feed',
                  enabled: settings.offlineFeed,
                  downloadedBodies: bFeed.downloaded,
                  localMeta: bFeed.localMeta,
                  cloudCount: bFeed.cloudCount,
                  cloudCapped: bFeed.cloudCapped,
                  syncState: syncState,
                ),
              ],
            ),
          ),
        ),
        ),
      ],
    );
  }

  Widget _buildDiffMetricBox({
    required ReaderPalette palette,
    required IconData icon,
    required String label,
    required String localText,
    required String cloudText,
    String? badgeText,
    bool badgeIsAccent = false,
    String? trailingActionLabel,
    VoidCallback? onTrailingAction,
  }) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: palette.surfaceElevated.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 14, color: palette.accent),
              const SizedBox(width: 6),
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
              if (trailingActionLabel != null && onTrailingAction != null)
                InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: onTrailingAction,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: palette.accentSoft,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      trailingActionLabel,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: palette.accent,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            localText,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: palette.textPrimary,
            ),
          ),
          const SizedBox(height: 3),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                cloudText,
                style: TextStyle(fontSize: 11.5, color: palette.textMuted),
              ),
              if (badgeText != null)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                  decoration: BoxDecoration(
                    color: (badgeIsAccent ? palette.warning : palette.success)
                        .withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    badgeText,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: badgeIsAccent ? palette.warning : palette.success,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildBucketDiffRow({
    required ReaderPalette palette,
    required IconData icon,
    required String title,
    required String bucketKey,
    required int localCount,
    required int? cloudCount,
    required bool cloudCapped,
    required bool downloadBodiesOnSync,
    required bool isSyncing,
  }) {
    final int? diff =
        cloudCount != null ? math.max(0, cloudCount - localCount) : null;
    final hasGap = (diff != null && diff > 0) ||
        (cloudCapped && localCount < (cloudCount ?? 10000));

    return Row(
      children: [
        Icon(icon, size: 15, color: palette.textSecondary),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: palette.textPrimary,
                ),
              ),
              Text(
                cloudCount != null
                    ? '本地 ${_formatCountWithComma(localCount)} · 云端 ${_formatCountWithComma(cloudCount, capped: cloudCapped)}'
                    : '本地 ${_formatCountWithComma(localCount)} · 云端待校验',
                style: TextStyle(fontSize: 11.5, color: palette.textMuted),
              ),
            ],
          ),
        ),
        if (cloudCount != null && !hasGap)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: palette.success.withValues(alpha: 0.13),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              '✓ 已对齐',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: palette.success,
              ),
            ),
          )
        else if (hasGap)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '差 +${_formatCountWithComma(diff ?? 0, capped: cloudCapped)}',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: palette.warning,
                ),
              ),
              const SizedBox(width: 6),
              InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: isSyncing
                    ? null
                    : () => unawaited(
                          ref
                              .read(syncControllerProvider.notifier)
                              .startBucketOfflineSync(
                                bucketKey,
                                downloadBodies: downloadBodiesOnSync,
                              ),
                        ),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
                  decoration: BoxDecoration(
                    color: palette.accentSoft,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: palette.accent.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Text(
                    '补齐',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: isSyncing ? palette.textMuted : palette.accent,
                    ),
                  ),
                ),
              ),
            ],
          ),
      ],
    );
  }

  Widget _buildOfficialOfflineToggleItem({
    required ReaderPalette palette,
    required IconData icon,
    required String title,
    required String bucketKey,
    required String settingKey,
    required bool enabled,
    required int downloadedBodies,
    required int localMeta,
    required int? cloudCount,
    required bool cloudCapped,
    required SyncProgressState syncState,
  }) {
    final isActivelyDownloadingThisBucket = syncState.isSyncing &&
        syncState.activeBucket == bucketKey &&
        enabled;
    final targetTotal = math.max(
      cloudCount != null ? math.max(localMeta, cloudCount) : localMeta,
      isActivelyDownloadingThisBucket ? syncState.total : 0,
    );
    final shownDownloaded = enabled
        ? (isActivelyDownloadingThisBucket
            ? math.max(downloadedBodies, syncState.fetched)
            : downloadedBodies)
        : 0;

    final double progressRatio;
    if (!enabled) {
      progressRatio = 0.0;
    } else if (targetTotal <= 0) {
      progressRatio = 1.0;
    } else {
      progressRatio = (shownDownloaded / targetTotal).clamp(0.0, 1.0);
    }

    final totalStr = _formatCountWithComma(
      targetTotal,
      capped: cloudCapped && targetTotal >= 10000,
    );
    final dlStr = _formatCountWithComma(shownDownloaded);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(
              icon,
              size: 19,
              color: enabled ? palette.textPrimary : palette.textMuted,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  fontSize: 15.5,
                  fontWeight: FontWeight.w700,
                  color: enabled ? palette.textPrimary : palette.textMuted,
                ),
              ),
            ),
            Switch.adaptive(
              value: enabled,
              activeTrackColor: palette.accent,
              onChanged: (val) =>
                  _onToggleOfflineBucket(bucketKey, settingKey, title, val),
            ),
          ],
        ),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: LinearProgressIndicator(
            value: isActivelyDownloadingThisBucket && shownDownloaded == 0
                ? null
                : progressRatio,
            minHeight: 5.0,
            backgroundColor: palette.border.withValues(alpha: 0.75),
            valueColor: AlwaysStoppedAnimation<Color>(
              enabled ? palette.accent : palette.border,
            ),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: Text(
                isActivelyDownloadingThisBucket
                    ? '正在高速下载全文包... 已离线 $dlStr / $totalStr 篇'
                    : '已离线下载 $dlStr / $totalStr 篇 ($dlStr of $totalStr downloaded)',
                style: TextStyle(
                  fontSize: 12,
                  color: enabled ? palette.textSecondary : palette.textMuted,
                ),
              ),
            ),
            if (enabled &&
                shownDownloaded < targetTotal &&
                !syncState.isSyncing &&
                (ref.read(settingsProvider).readwiseToken ?? '')
                    .trim()
                    .isNotEmpty)
              InkWell(
                onTap: () => unawaited(
                  ref
                      .read(syncControllerProvider.notifier)
                      .startBucketOfflineSync(bucketKey, downloadBodies: true),
                ),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                  child: Text(
                    '立即补齐 ›',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: palette.accent,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  Future<void> _confirmFullMetadataSync(ReaderPalette palette) async {
    final ok = await showShadDialog<bool>(
      context: context,
      builder: (ctx) => ShadDialog(
        title: const Text('全量补齐云端历史索引？'),
        description: const Text(
          '此操作将扫描 Readwise 云端全部分组（包含历史归档与全部 RSS 订阅源元数据），文章量较大时可能需要数分钟。日常使用仅需点击「立即增量同步」或按分组点击「补齐」即可。',
        ),
        actions: [
          ShadButton.outline(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          ShadButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('开始全量扫描'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      await ref.read(syncControllerProvider.notifier).startSync(full: true);
      if (mounted) {
        unawaited(_probeCloudDiffNow());
      }
    }
  }

  // ===========================================================================
  // Tab 1: API 与 AI 引擎
  // ===========================================================================
  Widget _buildAccountsAndSourcesTab(
      ReaderPalette palette, AppSettings settings) {
    final isApple = IcloudConfigSyncService.instance.isApplePlatform;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _wrapSectionAnchor(
          'acc_readwise',
          FrostedShadCard(
            palette: palette,
            padding: const EdgeInsets.all(22),
            title: Text(
              'Readwise Reader 数据源凭证',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: palette.textPrimary,
              ),
            ),
            description: Text(
              '用于十万级断点续传增量同步、保存网页链接、同步 RSS 订阅源目录以及双向回写划线批注。',
              style: TextStyle(fontSize: 12.5, color: palette.textSecondary),
            ),
            child: Padding(
              padding: const EdgeInsets.only(top: 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildLabeledInput(
                    palette: palette,
                    label: 'Readwise Access Token',
                    controller: _readwiseTokenCtrl,
                    placeholder: '粘贴来自 readwise.io/access_token 的密钥...',
                    obscureText: _obscureReadwise,
                    onToggleObscure: () =>
                        setState(() => _obscureReadwise = !_obscureReadwise),
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    alignment: WrapAlignment.end,
                    children: [
                      ShadButton.outline(
                        size: ShadButtonSize.sm,
                        enabled: !_isTestingReadwise,
                        icon: _isTestingReadwise
                            ? SizedBox(
                                width: 13,
                                height: 13,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: palette.accent,
                                ),
                              )
                            : const Icon(LucideIcons.circleCheck, size: 14),
                        onPressed: _testReadwiseToken,
                        child: Text(
                            _isTestingReadwise ? '正在验证...' : '验证 Readwise Token'),
                      ),
                      ShadButton(
                        size: ShadButtonSize.sm,
                        enabled: !_isSavingApi,
                        icon: const Icon(LucideIcons.save, size: 14),
                        onPressed: _saveApiAndAiSettings,
                        child: const Text('保存 Readwise 凭证'),
                      ),
                    ],
                  ),
                  _buildDiagnosticBanner(
                    palette: palette,
                    text: _readwiseTestBanner,
                    isError: _readwiseTestIsError,
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 16),

        // Apple iCloud Bi-Directional Config Sync Card
        if (isApple) ...[
          _wrapSectionAnchor(
            'acc_icloud',
            FrostedShadCard(
              palette: palette,
              padding: const EdgeInsets.all(20),
              title: Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Icon(LucideIcons.cloud, size: 18, color: palette.accent),
                  Text(
                    'Apple iCloud 免密跨设备配置同步',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: palette.textPrimary,
                    ),
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                    decoration: BoxDecoration(
                      color: (_icloudStatus?.isAvailable == true
                              ? const Color(0xFF10B981)
                              : palette.warning)
                          .withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      _icloudStatus?.isAvailable == true
                          ? '● iCloud 已就绪'
                          : '○ 待连接 iCloud',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: _icloudStatus?.isAvailable == true
                            ? (palette.isDark
                                ? const Color(0xFF6EE7B7)
                                : const Color(0xFF047857))
                            : palette.warning,
                      ),
                    ),
                  ),
                ],
              ),
              description: Text(
                '在同一 Apple ID 下的 iPhone duo、iPad 与 Mac 间自动同步 Readwise Token、AI 模型配置、Tailscale 网关、OSS 密钥与阅读外观。',
                style: TextStyle(fontSize: 12.5, color: palette.textSecondary),
              ),
              child: Padding(
                padding: const EdgeInsets.only(top: 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: palette.surfaceElevated.withValues(alpha: 0.6),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: palette.border),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '自动双向同步配置',
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                    color: palette.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  settings.icloudLastSyncAt != null
                                      ? '最近同步：${settings.icloudLastDevice ?? "Apple 设备"} · ${settings.icloudLastSyncAt!.replaceFirst("T", " ").split(".").first}'
                                      : (_icloudStatus?.hasCloudSnapshot == true
                                          ? '检测到云端已有配置快照（来源：${_icloudStatus?.cloudDeviceName ?? "Apple 设备"}）'
                                          : '保存任意配置时自动推送到 iCloud，新设备启动自动拉取'),
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: palette.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          ShadSwitch(
                            value: settings.icloudSyncEnabled,
                            onChanged: (val) {
                              ref.read(settingsProvider.notifier).updateMap({
                                'icloud_sync_enabled': val.toString(),
                              });
                            },
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      children: [
                        ShadButton.outline(
                          size: ShadButtonSize.sm,
                          enabled: !_isBusyIcloud,
                          icon: _isBusyIcloud
                              ? SizedBox(
                                  width: 13,
                                  height: 13,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: palette.accent,
                                  ),
                                )
                              : const Icon(LucideIcons.cloudUpload, size: 14),
                          onPressed: _pushToIcloudManual,
                          child: const Text('立即推送配置至 iCloud'),
                        ),
                        ShadButton.outline(
                          size: ShadButtonSize.sm,
                          enabled: !_isBusyIcloud,
                          icon:
                              const Icon(LucideIcons.cloudDownload, size: 14),
                          onPressed: _pullFromIcloudManual,
                          child: const Text('从 iCloud 拉取恢复'),
                        ),
                      ],
                    ),
                    _buildDiagnosticBanner(
                      palette: palette,
                      text: _icloudBanner,
                      isError: _icloudBannerIsError,
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 16),
        ],

        _wrapSectionAnchor(
          'acc_video',
          Consumer(
            builder: (context, wRef, _) {
              final ytSignedIn = wRef.watch(youtubeAccountSignedInProvider);
              return FrostedShadCard(
                palette: palette,
                padding: const EdgeInsets.all(22),
                title: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'YouTube / 哔哩哔哩 会员免广告播放',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: palette.textPrimary,
                        ),
                      ),
                    ),
                    if (ytSignedIn)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 9, vertical: 3),
                        decoration: BoxDecoration(
                          color:
                              const Color(0xFF16A34A).withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: const Text(
                          '✓ 已登录免广告',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF16A34A),
                          ),
                        ),
                      ),
                  ],
                ),
                description: Text(
                  '登录一次您的 Google / YouTube Premium 或哔哩哔哩大会员账号，本地安全沙盒持久保存登录态，阅读视频文章时自动享受无广告与高码率流畅观看。',
                  style: TextStyle(fontSize: 12.5, color: palette.textSecondary),
                ),
                child: Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      ShadButton(
                        size: ShadButtonSize.sm,
                        icon: const Icon(LucideIcons.tvMinimalPlay, size: 14),
                        onPressed: () => showVideoAccountLoginSheet(
                          context,
                          wRef,
                          initialProvider: 'youtube',
                        ),
                        child: Text(
                          ytSignedIn ? '管理 YouTube 会员账号' : '登录 YouTube 会员账号',
                        ),
                      ),
                      ShadButton.outline(
                        size: ShadButtonSize.sm,
                        icon: const Icon(LucideIcons.video, size: 14),
                        onPressed: () => showVideoAccountLoginSheet(
                          context,
                          wRef,
                          initialProvider: 'bilibili',
                        ),
                        child: const Text('登录哔哩哔哩大会员'),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  // ===========================================================================
  // Unified AI Engine Tab: OpenAI/DeepSeek + Codex CLI + Vision Image Models
  // ===========================================================================
  Widget _buildAiEngineTab(ReaderPalette palette, AppSettings settings) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _wrapSectionAnchor(
          'ai_llm',
          FrostedShadCard(
            palette: palette,
            padding: const EdgeInsets.all(22),
            title: Text(
              'OpenAI / DeepSeek 兼容推理引擎',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: palette.textPrimary,
              ),
            ),
            description: Text(
              '驱动内置阅读导师对话、AI 深度解读博客生成、移动端兜底推理以及视频时间轴中英双语翻译。',
              style: TextStyle(fontSize: 12.5, color: palette.textSecondary),
            ),
            child: Padding(
              padding: const EdgeInsets.only(top: 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildLabeledInput(
                    palette: palette,
                    label: 'AI API Key',
                    controller: _openaiKeyCtrl,
                    placeholder: 'sk-...',
                    obscureText: _obscureOpenai,
                    onToggleObscure: () =>
                        setState(() => _obscureOpenai = !_obscureOpenai),
                  ),
                  const SizedBox(height: 14),
                  _buildLabeledInput(
                    palette: palette,
                    label: 'API Base URL',
                    controller: _openaiBaseUrlCtrl,
                    placeholder: 'https://api.openai.com/v1',
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      _buildPresetPill(
                        palette: palette,
                        label: 'OpenAI 官方端点',
                        active: _openaiBaseUrlCtrl.text.trim() ==
                            'https://api.openai.com/v1',
                        onTap: () => setState(() => _openaiBaseUrlCtrl.text =
                            'https://api.openai.com/v1'),
                      ),
                      _buildPresetPill(
                        palette: palette,
                        label: 'DeepSeek 官方端点',
                        active: _openaiBaseUrlCtrl.text.trim() ==
                            'https://api.deepseek.com/v1',
                        onTap: () => setState(() {
                          _openaiBaseUrlCtrl.text =
                              'https://api.deepseek.com/v1';
                        }),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  AiModelCombobox(
                    palette: palette,
                    modelController: _openaiModelCtrl,
                    baseUrlController: _openaiBaseUrlCtrl,
                    apiKeyController: _openaiKeyCtrl,
                    onModelSelected: (_) {
                      if (_aiTestBanner != null) {
                        setState(() => _aiTestBanner = null);
                      }
                    },
                  ),
                  const SizedBox(height: 20),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    alignment: WrapAlignment.end,
                    children: [
                      ShadButton.outline(
                        enabled: !_isTestingAi,
                        icon: _isTestingAi
                            ? SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: palette.accent,
                                ),
                              )
                            : const Icon(LucideIcons.zap, size: 15),
                        onPressed: _testAiModelConnection,
                        child: Text(_isTestingAi ? '正在探测模型...' : '测试 AI 模型连接'),
                      ),
                      ShadButton(
                        enabled: !_isSavingApi,
                        icon: const Icon(LucideIcons.save, size: 15),
                        onPressed: _saveApiAndAiSettings,
                        child: const Text('保存推理引擎配置'),
                      ),
                    ],
                  ),
                  _buildDiagnosticBanner(
                    palette: palette,
                    text: _aiTestBanner,
                    isError: _aiTestIsError,
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 16),
        AgentSettingsTab(
          key: const ValueKey('settings_panel_ai_codex_vision'),
          mode: AgentSettingsPanelMode.aiCodexAndVision,
          wrapSection: _wrapSectionAnchor,
          sharedOpenaiBaseUrlCtrl: _openaiBaseUrlCtrl,
          sharedOpenaiApiKeyCtrl: _openaiKeyCtrl,
        ),
      ],
    );
  }

  // ===========================================================================
  // Tab 2: 阿里云 OSS 与六端加密保险箱
  // ===========================================================================
  Widget _buildOssAndVaultTab(ReaderPalette palette) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_vaultStatusBanner != null)
          Container(
            margin: const EdgeInsets.only(bottom: 16),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: (_vaultBannerIsError
                      ? palette.danger
                      : const Color(0xFF10B981))
                  .withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: (_vaultBannerIsError
                        ? palette.danger
                        : const Color(0xFF10B981))
                    .withValues(alpha: 0.5),
              ),
            ),
            child: Text(
              _vaultStatusBanner!,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: _vaultBannerIsError
                    ? palette.danger
                    : (palette.isDark
                        ? const Color(0xFF6EE7B7)
                        : const Color(0xFF047857)),
              ),
            ),
          ),

        // AES-256-GCM Vault Card
        _wrapSectionAnchor(
          'vault_e2ee',
          FrostedShadCard(
            palette: palette,
            padding: const EdgeInsets.all(22),
            title: Row(
            children: [
              Icon(LucideIcons.lockKeyhole, size: 18, color: palette.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '端到端 AES-256-GCM 六端配置保险箱',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: palette.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          description: Text(
            '使用主密码在本地 Rust 核心层执行 PBKDF2-HMAC-SHA256 + AES-256-GCM 零知识加密。在 iPhone / iPad / 折叠屏 / Android / macOS / Windows 新设备上只需填写下方 OSS 参数与主密码即可一键恢复全套密钥；连接 OSS 后，主题、名画壁纸、发现列数、排版与模型偏好更会在六端间自动静默同步（零明文密钥上传）！',
            style: TextStyle(fontSize: 12.5, height: 1.5, color: palette.textSecondary),
          ),
          child: Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildLabeledInput(
                  palette: palette,
                  label: '保险箱主密码 (Master Password)',
                  controller: _vaultMasterPassCtrl,
                  placeholder: '输入仅你自己知晓的高强度主密码（永不落盘、永不上传明文）...',
                  obscureText: _obscureVaultPass,
                  onToggleObscure: () =>
                      setState(() => _obscureVaultPass = !_obscureVaultPass),
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    ShadButton(
                      enabled: !_isBusyVault,
                      icon: const Icon(LucideIcons.cloudUpload, size: 15),
                      onPressed: _pushEncryptedVault,
                      child: const Text('加密推送配置至云端'),
                    ),
                    ShadButton.secondary(
                      enabled: !_isBusyVault,
                      icon: const Icon(LucideIcons.cloudDownload, size: 15),
                      onPressed: _pullEncryptedVault,
                      child: const Text('从云端解密拉取全套配置'),
                    ),
                    ShadButton.outline(
                      enabled: !_isBusyVault,
                      icon: const Icon(LucideIcons.refreshCw, size: 15),
                      onPressed: _syncOssCloudProfile,
                      child: const Text('立即同步禅读与阅读进度'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        ),

        const SizedBox(height: 16),

        // Aliyun OSS Connection Card
        _wrapSectionAnchor(
          'vault_oss',
          FrostedShadCard(
            palette: palette,
            padding: const EdgeInsets.all(22),
            title: Text(
            '阿里云 OSS 对象存储连接参数',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: palette.textPrimary,
            ),
          ),
          description: Text(
            '存储加密保险箱密文、AI 深度博客缓存、双语字幕与离线分享图床资产。',
            style: TextStyle(fontSize: 12.5, color: palette.textSecondary),
          ),
          child: Padding(
            padding: const EdgeInsets.only(top: 14),
            child: Column(
              children: [
                LayoutBuilder(
                  builder: (context, constraints) {
                    final twoCol = constraints.maxWidth >= 560;
                    if (!twoCol) {
                      return Column(
                        children: [
                          _buildLabeledInput(
                            palette: palette,
                            label: 'OSS Region (区域节点)',
                            controller: _ossRegionCtrl,
                            placeholder: 'oss-cn-hangzhou',
                          ),
                          const SizedBox(height: 12),
                          _buildLabeledInput(
                            palette: palette,
                            label: 'Bucket 名称',
                            controller: _ossBucketCtrl,
                            placeholder: 'my-readerq-bucket',
                          ),
                        ],
                      );
                    }
                    return Row(
                      children: [
                        Expanded(
                          child: _buildLabeledInput(
                            palette: palette,
                            label: 'OSS Region (区域节点)',
                            controller: _ossRegionCtrl,
                            placeholder: 'oss-cn-hangzhou',
                          ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: _buildLabeledInput(
                            palette: palette,
                            label: 'Bucket 名称',
                            controller: _ossBucketCtrl,
                            placeholder: 'my-readerq-bucket',
                          ),
                        ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 12),
                _buildLabeledInput(
                  palette: palette,
                  label: 'AccessKey ID',
                  controller: _ossAkIdCtrl,
                  placeholder: 'LTAI...',
                ),
                const SizedBox(height: 12),
                _buildLabeledInput(
                  palette: palette,
                  label: 'AccessKey Secret',
                  controller: _ossAkSecretCtrl,
                  placeholder: '阿里云 RAM 子账号 Secret...',
                  obscureText: _obscureOssSecret,
                  onToggleObscure: () =>
                      setState(() => _obscureOssSecret = !_obscureOssSecret),
                ),
                const SizedBox(height: 12),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final twoCol = constraints.maxWidth >= 560;
                    if (!twoCol) {
                      return Column(
                        children: [
                          _buildLabeledInput(
                            palette: palette,
                            label: '自定义 CDN 域名（可选）',
                            controller: _ossCustomDomainCtrl,
                            placeholder: 'https://cdn.example.com',
                          ),
                          const SizedBox(height: 12),
                          _buildLabeledInput(
                            palette: palette,
                            label: '对象路径前缀 (Path Prefix)',
                            controller: _ossPathPrefixCtrl,
                            placeholder: 'readerq',
                          ),
                        ],
                      );
                    }
                    return Row(
                      children: [
                        Expanded(
                          child: _buildLabeledInput(
                            palette: palette,
                            label: '自定义 CDN 域名（可选）',
                            controller: _ossCustomDomainCtrl,
                            placeholder: 'https://cdn.example.com',
                          ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: _buildLabeledInput(
                            palette: palette,
                            label: '对象路径前缀 (Path Prefix)',
                            controller: _ossPathPrefixCtrl,
                            placeholder: 'readerq',
                          ),
                        ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 18),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  alignment: WrapAlignment.end,
                  children: [
                    ShadButton.outline(
                      enabled: !_isTestingOss,
                      icon: _isTestingOss
                          ? SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: palette.accent,
                              ),
                            )
                          : const Icon(LucideIcons.activity, size: 15),
                      onPressed: _testOssConnection,
                      child: Text(_isTestingOss ? '正在读写自检...' : '测试 OSS 读写连接'),
                    ),
                    ShadButton(
                      icon: const Icon(LucideIcons.save, size: 15),
                      onPressed: () => _saveOssSettingsOnly(showToast: true),
                      child: const Text('保存 OSS 连接参数'),
                    ),
                  ],
                ),
                _buildDiagnosticBanner(
                  palette: palette,
                  text: _ossTestBanner,
                  isError: _ossTestIsError,
                ),
              ],
            ),
          ),
        ),
        ),
      ],
    );
  }

  // ===========================================================================
  // Tab 3: 10万级存储与旧库迁移
  // ===========================================================================
  Future<void> _saveBarkSettings({bool showToast = true}) async {
    setState(() => _isSavingBark = true);
    try {
      await ref.read(settingsProvider.notifier).updateMap({
        'bark_server_url': _barkServerUrlCtrl.text.trim(),
        'bark_device_key': _barkDeviceKeyCtrl.text.trim(),
        'bark_group': _barkGroupCtrl.text.trim().isEmpty
            ? 'ReaderQ'
            : _barkGroupCtrl.text.trim(),
        'bark_icon': _barkIconCtrl.text.trim(),
        'bark_custom_url': _barkCustomUrlCtrl.text.trim(),
      });
      if (showToast) {
        _showToast('已保存 Bark 推送配置（敏感地址仅通过 iCloud / OSS 加密保险箱同步）');
      }
    } catch (e) {
      _showToast('保存 Bark 配置失败：$e', isError: true);
    } finally {
      if (mounted) setState(() => _isSavingBark = false);
    }
  }

  Future<void> _sendBarkTestPush(AppSettings settings) async {
    if (_isTestingBark) return;
    final serverUrl = _barkServerUrlCtrl.text.trim();
    if (serverUrl.isEmpty) {
      setState(() {
        _barkTestIsError = true;
        _barkTestBanner = '请先填写 Bark 服务器地址（支持 Cloudflare Worker 私密路径）';
      });
      return;
    }
    setState(() {
      _isTestingBark = true;
      _barkTestBanner = null;
      _barkTestIsError = false;
    });
    try {
      await _saveBarkSettings(showToast: false);
      if (!ReaderQCoreBridge.instance.isInitialized) {
        if (!mounted) return;
        setState(() {
          _isTestingBark = false;
          _barkTestIsError = true;
          _barkTestBanner = '核心引擎尚未初始化，无法发送测试推送';
        });
        return;
      }
      final task = ReaderQCoreBridge.instance.invokeStream(
        'test_bark_notification',
        {
          'bark_server_url': serverUrl,
          'bark_device_key': _barkDeviceKeyCtrl.text.trim(),
          'bark_group': _barkGroupCtrl.text.trim().isEmpty
              ? 'ReaderQ'
              : _barkGroupCtrl.text.trim(),
          'bark_is_archive': settings.barkIsArchive,
          'bark_complete_level': settings.barkCompleteLevel,
          'bark_complete_sound': settings.barkCompleteSound,
          'bark_icon': _barkIconCtrl.text.trim(),
          'bark_custom_url': _barkCustomUrlCtrl.text.trim(),
        },
      );
      final res = await task.result as Map<String, dynamic>?;
      if (!mounted) return;
      final ok = res?['ok'] == true;
      final via = (res?['via'] ?? '').toString();
      final masked = (res?['endpoint_masked'] ?? '').toString();
      final msg = (res?['message'] ?? '').toString();
      setState(() {
        _isTestingBark = false;
        _barkTestIsError = !ok;
        _barkTestBanner = ok
            ? '✅ 测试推送已发送（通道：${via.isEmpty ? 'direct' : via}，端点：$masked）'
            : '❌ 测试推送失败（端点：$masked）：$msg';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isTestingBark = false;
        _barkTestIsError = true;
        _barkTestBanner = '❌ 测试推送异常：$e';
      });
    }
  }

  Widget _buildBarkNotificationsTab(
    ReaderPalette palette,
    AppSettings settings,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _wrapSectionAnchor(
          'notif_bark_conn',
          FrostedShadCard(
            palette: palette,
            padding: const EdgeInsets.all(22),
            title: Row(
              children: [
                Icon(LucideIcons.bell, size: 18, color: palette.accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Bark 服务器与密钥配置',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: palette.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
            description: Text(
              '接入自部署 Cloudflare Worker Bark 后端或官方 Bark 服务。服务器地址（含私密路径）与 Device Key 仅通过 Apple iCloud 与阿里云 OSS AES-256-GCM 加密保险箱跨端同步，日志自动脱敏绝不泄露明文。',
              style: TextStyle(
                fontSize: 12.5,
                height: 1.5,
                color: palette.textSecondary,
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ShadSwitch(
                    value: settings.barkEnabled,
                    onChanged: (val) {
                      ref.read(settingsProvider.notifier).updateMap({
                        'bark_enabled': val.toString(),
                      });
                    },
                    label: Text(
                      '启用 Bark 多端推送通知',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: palette.textPrimary,
                      ),
                    ),
                    sublabel: Text(
                      '开启后，macOS / Windows 电脑端与 iOS / Android 手机端统一通过 Rust 核心层异步推送，绝不阻塞阅读与同步。',
                      style: TextStyle(fontSize: 12, color: palette.textMuted),
                    ),
                  ),
                  const SizedBox(height: 16),
                  _buildLabeledInput(
                    palette: palette,
                    label: 'Bark 服务器地址（含私密路径）',
                    controller: _barkServerUrlCtrl,
                    placeholder: 'https://your-worker.workers.dev/<私密路径> 或完整推送 URL',
                    obscureText: _obscureBarkServerUrl,
                    onToggleObscure: () => setState(
                      () => _obscureBarkServerUrl = !_obscureBarkServerUrl,
                    ),
                  ),
                  const SizedBox(height: 14),
                  _buildLabeledInput(
                    palette: palette,
                    label: 'Device Key（可选）',
                    controller: _barkDeviceKeyCtrl,
                    placeholder: '填写后自动 POST 至 /push 并携带 device_key；若地址已含 Key 可留空',
                    obscureText: _obscureBarkDeviceKey,
                    onToggleObscure: () => setState(
                      () => _obscureBarkDeviceKey = !_obscureBarkDeviceKey,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      ShadButton(
                        enabled: !_isSavingBark,
                        icon: const Icon(LucideIcons.save, size: 15),
                        onPressed: () => unawaited(_saveBarkSettings()),
                        child: Text(_isSavingBark ? '保存中…' : '保存推送配置'),
                      ),
                      ShadButton.secondary(
                        enabled: !_isTestingBark,
                        icon: const Icon(LucideIcons.send, size: 15),
                        onPressed: () => unawaited(_sendBarkTestPush(settings)),
                        child: Text(_isTestingBark ? '正在发送…' : '发送测试推送'),
                      ),
                    ],
                  ),
                  if (_barkTestBanner != null)
                    _buildDiagnosticBanner(
                      palette: palette,
                      text: _barkTestBanner,
                      isError: _barkTestIsError,
                    ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 16),
        _wrapSectionAnchor(
          'notif_bark_events',
          FrostedShadCard(
            palette: palette,
            padding: const EdgeInsets.all(22),
            title: Text(
              '事件开关与多端防打扰',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: palette.textPrimary,
              ),
            ),
            description: Text(
              '聚焦核心高价值事件，避免无效弹窗干扰阅读专注力。',
              style: TextStyle(fontSize: 12.5, color: palette.textSecondary),
            ),
            child: Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ShadSwitch(
                    value: settings.barkNotifyBlogComplete,
                    onChanged: (val) {
                      ref.read(settingsProvider.notifier).updateMap({
                        'bark_notify_blog_complete': val.toString(),
                      });
                    },
                    label: Text(
                      'AI 博客生成完成通知',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: palette.textPrimary,
                      ),
                    ),
                    sublabel: Text(
                      '含篇幅字数、耗时、OSS 同步状态与触发设备；点击自动跳转至对应文章的 AI 博客视图。',
                      style: TextStyle(fontSize: 12, color: palette.textMuted),
                    ),
                  ),
                  const SizedBox(height: 14),
                  ShadSwitch(
                    value: settings.barkNotifyBlogError,
                    onChanged: (val) {
                      ref.read(settingsProvider.notifier).updateMap({
                        'bark_notify_blog_error': val.toString(),
                      });
                    },
                    label: Text(
                      'AI 博客生成异常通知',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: palette.textPrimary,
                      ),
                    ),
                    sublabel: Text(
                      '生成失败时推送告警并附带错误详情一键复制（主动取消不推送）。',
                      style: TextStyle(fontSize: 12, color: palette.textMuted),
                    ),
                  ),
                  const SizedBox(height: 14),
                  ShadSwitch(
                    value: settings.barkNotifySyncError,
                    onChanged: (val) {
                      ref.read(settingsProvider.notifier).updateMap({
                        'bark_notify_sync_error': val.toString(),
                      });
                    },
                    label: Text(
                      '后台 / 离线 / OSS 同步异常通知',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: palette.textPrimary,
                      ),
                    ),
                    sublabel: Text(
                      '覆盖 Readwise 同步、离线分桶、高亮回填、变更队列与 OSS 同步；内置 15 分钟同类错误冷却去重，主动取消不推。',
                      style: TextStyle(fontSize: 12, color: palette.textMuted),
                    ),
                  ),
                  Divider(height: 24, color: palette.border),
                  ShadSwitch(
                    value: settings.barkNotifyInMobileForeground,
                    onChanged: (val) {
                      ref.read(settingsProvider.notifier).updateMap({
                        'bark_notify_in_mobile_foreground': val.toString(),
                      });
                    },
                    label: Text(
                      '手机端前台时也推送',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: palette.textPrimary,
                      ),
                    ),
                    sublabel: Text(
                      '默认关闭：电脑端始终推送；手机端仅在后台/锁屏时推送，避免在前台盯着页面时重复弹窗。',
                      style: TextStyle(fontSize: 12, color: palette.textMuted),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 16),
        _wrapSectionAnchor(
          'notif_bark_style',
          FrostedShadCard(
            palette: palette,
            padding: const EdgeInsets.all(22),
            title: Text(
              '提醒级别、提示音与跳转',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: palette.textPrimary,
              ),
            ),
            description: Text(
              '分别设置完成与异常事件的 Bark 通知级别、提示音及默认跳转行为。',
              style: TextStyle(fontSize: 12.5, color: palette.textSecondary),
            ),
            child: Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildLabeledInput(
                    palette: palette,
                    label: '通知分组名称 (Group)',
                    controller: _barkGroupCtrl,
                    placeholder: 'ReaderQ',
                  ),
                  const SizedBox(height: 14),
                  ShadSwitch(
                    value: settings.barkIsArchive,
                    onChanged: (val) {
                      ref.read(settingsProvider.notifier).updateMap({
                        'bark_is_archive': val.toString(),
                      });
                    },
                    label: Text(
                      '写入 Bark 历史归档 (isArchive)',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: palette.textPrimary,
                      ),
                    ),
                    sublabel: Text(
                      '关闭后仅临时弹窗提醒，不保存到 Bark App 的历史消息列表。',
                      style: TextStyle(fontSize: 12, color: palette.textMuted),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 16,
                    runSpacing: 14,
                    children: [
                      _buildBarkDropdown(
                        palette: palette,
                        label: '完成事件提醒级别',
                        value: settings.barkCompleteLevel,
                        options: _barkLevelOptions,
                        onChanged: (v) {
                          ref.read(settingsProvider.notifier).updateMap({
                            'bark_complete_level': v,
                          });
                        },
                      ),
                      _buildBarkDropdown(
                        palette: palette,
                        label: '完成事件提示音',
                        value: settings.barkCompleteSound,
                        options: _barkSoundOptions,
                        onChanged: (v) {
                          ref.read(settingsProvider.notifier).updateMap({
                            'bark_complete_sound': v,
                          });
                        },
                      ),
                      _buildBarkDropdown(
                        palette: palette,
                        label: '异常事件提醒级别',
                        value: settings.barkErrorLevel,
                        options: _barkLevelOptions,
                        onChanged: (v) {
                          ref.read(settingsProvider.notifier).updateMap({
                            'bark_error_level': v,
                          });
                        },
                      ),
                      _buildBarkDropdown(
                        palette: palette,
                        label: '异常事件提示音',
                        value: settings.barkErrorSound,
                        options: _barkSoundOptions,
                        onChanged: (v) {
                          ref.read(settingsProvider.notifier).updateMap({
                            'bark_error_sound': v,
                          });
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  _buildLabeledInput(
                    palette: palette,
                    label: '自定义通知图标 URL（可选）',
                    controller: _barkIconCtrl,
                    placeholder: 'https://example.com/readerq-icon.png',
                  ),
                  const SizedBox(height: 14),
                  _buildLabeledInput(
                    palette: palette,
                    label: '自定义点击跳转 URL（可选）',
                    controller: _barkCustomUrlCtrl,
                    placeholder: '留空默认自动跳转 readerq://read/<id>?view=blog 或设置页',
                  ),
                  const SizedBox(height: 16),
                  ShadButton.outline(
                    enabled: !_isSavingBark,
                    icon: const Icon(LucideIcons.save, size: 15),
                    onPressed: () => unawaited(_saveBarkSettings()),
                    child: const Text('保存样式与跳转设置'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildBarkDropdown({
    required ReaderPalette palette,
    required String label,
    required String value,
    required List<(String, String)> options,
    required ValueChanged<String> onChanged,
  }) {
    final effectiveValue =
        options.any((e) => e.$1 == value) ? value : options.first.$1;
    return SizedBox(
      width: 240,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: palette.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: palette.surface.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: palette.border),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                value: effectiveValue,
                isExpanded: true,
                dropdownColor: palette.surface,
                style: TextStyle(fontSize: 13, color: palette.textPrimary),
                items: [
                  for (final opt in options)
                    DropdownMenuItem<String>(
                      value: opt.$1,
                      child: Text(
                        opt.$2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (v) {
                  if (v != null) onChanged(v);
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStorageAndMigrationTab(
    ReaderPalette palette,
    AppSettings settings,
    AsyncValue<LibraryStats> statsAsync,
  ) {
    final stats = statsAsync.valueOrNull ?? const LibraryStats();
    final coldMb = (stats.coldStorageBytes / (1024 * 1024)).toStringAsFixed(2);
    final hasWorkspaceLegacyDb =
        !kIsWeb && File(_workspaceLegacyDbPath).existsSync();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Live 100k+ Engine Stats Dashboard
        _wrapSectionAnchor(
          'storage_stats',
          FrostedShadCard(
            palette: palette,
            padding: const EdgeInsets.all(22),
            title: Text(
            'Rust SQLite WAL + Zstd 十万级存储引擎实时看板',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: palette.textPrimary,
            ),
          ),
          description: Text(
            '热数据元数据索引与 Zstd 压缩正文冷存储物理分离，列表滑动恒定 120Hz 零卡顿。',
            style: TextStyle(fontSize: 12.5, color: palette.textSecondary),
          ),
          child: Padding(
            padding: const EdgeInsets.only(top: 16),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final cards = [
                  ('文档总数', '${stats.totalDocuments}', LucideIcons.fileText),
                  ('高亮总数', '${stats.totalHighlights}', LucideIcons.highlighter),
                  ('标签总数', '${stats.totalTags}', LucideIcons.tags),
                  ('Zstd 冷存储体积', '$coldMb MB', LucideIcons.hardDrive),
                  (
                    '待重放离线队列',
                    '${stats.pendingOutboxCount}',
                    LucideIcons.cloudCog
                  ),
                ];
                final cols = constraints.maxWidth >= 720
                    ? 5
                    : (constraints.maxWidth >= 460 ? 3 : 2);
                const gap = 10.0;
                final w = (constraints.maxWidth - gap * (cols - 1)) / cols;

                return Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  children: cards.map((c) {
                    return Container(
                      width: w,
                      padding: const EdgeInsets.all(13),
                      decoration: BoxDecoration(
                        color: palette.surfaceElevated.withValues(alpha: 0.65),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: palette.border),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(c.$3, size: 15, color: palette.accent),
                          const SizedBox(height: 8),
                          Text(
                            c.$2,
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              fontFeatures: const [
                                FontFeature.tabularFigures()
                              ],
                              color: palette.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            c.$1,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: palette.textMuted,
                            ),
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                );
              },
            ),
          ),
        ),
        ),

        const SizedBox(height: 16),

        // Storage Quota & Sync Hygiene Switches
        _wrapSectionAnchor(
          'storage_quota',
          FrostedShadCard(
            palette: palette,
            padding: const EdgeInsets.all(22),
            title: Text(
            '缓存配额与纯净云端同步策略',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: palette.textPrimary,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.only(top: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(
                        '移动端 Zstd 冷缓存 LRU 配额上限',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: palette.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${settings.coldCacheQuotaMb} MB',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: palette.accent,
                      ),
                    ),
                  ],
                ),
                Slider(
                  value: settings.coldCacheQuotaMb
                      .toDouble()
                      .clamp(512.0, 8192.0),
                  min: 512.0,
                  max: 8192.0,
                  divisions: 30,
                  activeColor: palette.accent,
                  onChanged: (v) {
                    ref.read(settingsProvider.notifier).updateMap({
                      'cold_cache_quota_mb': v.round().toString(),
                    });
                  },
                ),
                Divider(height: 24, color: palette.border),
                ShadSwitch(
                  value: settings.desktopMirrorAllBodies,
                  onChanged: (val) {
                    ref.read(settingsProvider.notifier).updateMap({
                      'desktop_mirror_all_bodies': val.toString(),
                    });
                  },
                  label: Text(
                    '桌面端全量镜像离线正文 (Desktop Full Body Mirror)',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: palette.textPrimary,
                    ),
                  ),
                  sublabel: Text(
                    '开启后在 macOS / Windows 后台同步时自动拉取并 Zstd 压缩缓存全部文章 HTML 正文。',
                    style: TextStyle(fontSize: 12, color: palette.textMuted),
                  ),
                ),
                const SizedBox(height: 16),
                ShadSwitch(
                  value: settings.autoAddReaderqTag,
                  onChanged: (val) {
                    ref.read(settingsProvider.notifier).updateMap({
                      'auto_add_readerq_tag': val.toString(),
                    });
                  },
                  label: Text(
                    '新建划线自动注入 #readerq 标签（默认关闭以保持纯净云端标签）',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: palette.textPrimary,
                    ),
                  ),
                  sublabel: Text(
                    '保持关闭可确保同步回 Readwise 云端的标签 100% 纯净，绝不污染原有知识分类体系。',
                    style: TextStyle(fontSize: 12, color: palette.textMuted),
                  ),
                ),
              ],
            ),
          ),
        ),
        ),

        const SizedBox(height: 16),

        // One-Click Lossless Legacy SQLite Migration Card
        _wrapSectionAnchor(
          'storage_migrate',
          FrostedShadCard(
            palette: palette,
            padding: const EdgeInsets.all(22),
            title: Row(
            children: [
              Icon(LucideIcons.folderSync, size: 18, color: palette.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '一键导入无损迁移旧版 SQLite 数据库',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: palette.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          description: Text(
            '兼容旧版桌面端 data/readerq.db 与 Android Room readerq_database：自动归并 V3 独立笔记行、清理无标题孤儿空文档、去重重复划线并压缩转入 Zstd 冷存储！',
            style: TextStyle(
                fontSize: 12.5, height: 1.5, color: palette.textSecondary),
          ),
          child: Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    ShadButton(
                      enabled: !_isMigrating,
                      icon: _isMigrating
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(LucideIcons.folderOpen, size: 15),
                      onPressed: _pickAndMigrateLegacyDb,
                      child: Flexible(
                        child: Text(
                          _isMigrating ? '正在高速无损迁移...' : '选择旧版数据库文件导入',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    if (hasWorkspaceLegacyDb)
                      ShadButton.outline(
                        enabled: !_isMigrating,
                        icon: const Icon(LucideIcons.zap, size: 15),
                        onPressed: () =>
                            _runLegacyMigration(_workspaceLegacyDbPath),
                        child: const Flexible(
                          child: Text(
                            '快捷导入工作区 data/readerq.db',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                  ],
                ),

                if (_migrationError != null) ...[
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: palette.danger.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      _migrationError!,
                      style: TextStyle(fontSize: 12.5, color: palette.danger),
                    ),
                  ),
                ],

                if (_migrationReport != null) ...[
                  const SizedBox(height: 16),
                  _buildMigrationReportCard(palette, _migrationReport!),
                ],
              ],
            ),
          ),
        ),
        ),
      ],
    );
  }

  Widget _buildMigrationReportCard(
      ReaderPalette palette, _MigrationReportData rep) {
    const emerald = Color(0xFF10B981);
    final metrics = [
      ('迁移文档数', rep.migratedDocuments),
      ('迁移高亮数', rep.migratedHighlights),
      ('迁移字幕数', rep.migratedSubtitles),
      ('迁移 AI 博客数', rep.migratedBlogs),
      ('自动归并 V3 笔记数', rep.mergedV3Notes),
      ('清理孤儿空文档数', rep.cleanedOrphanDocs),
      ('去重高亮数', rep.deduplicatedHighlights),
    ];

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: emerald.withValues(alpha: palette.isDark ? 0.12 : 0.07),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: emerald.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(LucideIcons.circleCheck, size: 16, color: emerald),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '无损迁移报告 (${rep.sourcePath})',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    color: palette.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: metrics.map((m) {
              return Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: palette.surface,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: palette.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '${m.$2}',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        fontFeatures: const [FontFeature.tabularFigures()],
                        color: palette.textPrimary,
                      ),
                    ),
                    Text(
                      m.$1,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: palette.textSecondary,
                      ),
                    ),
                  ],
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  // ===========================================================================
  // Tab 4: 外观排版与语音朗读
  // ===========================================================================
  Widget _buildAppearanceAndTtsTab(
      ReaderPalette palette, AppSettings settings) {
    final themes = [
      (
        id: 'light',
        name: '明亮纯白',
        sub: '清透日光纸张质感',
        bg: const Color(0xFFFCFCFA),
        fg: const Color(0xFF18181B),
        accent: const Color(0xFF2563EB),
      ),
      (
        id: 'dark',
        name: '深邃暗黑',
        sub: 'OLED 午夜沉浸高对比',
        bg: const Color(0xFF0A0A0C),
        fg: const Color(0xFFF4F4F6),
        accent: const Color(0xFF6366F1),
      ),
      (
        id: 'sepia',
        name: '经典羊皮纸',
        sub: '温润护眼古籍纸色',
        bg: const Color(0xFFF6F1E7),
        fg: const Color(0xFF2B231B),
        accent: const Color(0xFF9A5B25),
      ),
      (
        id: 'zen',
        name: '禅意翡翠',
        sub: '幽林松石静心圣殿',
        bg: const Color(0xFF071310),
        fg: const Color(0xFFECFDF5),
        accent: const Color(0xFF10B981),
      ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Museum Masterpiece & Optical Frosted Glass Studio
        _wrapSectionAnchor(
          'app_gallery',
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildMasterpieceGalleryCard(palette, settings),
              const SizedBox(height: 16),
              _buildHomeGalleryColumnsCard(palette, settings),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // 4 Signature Theme Cards
        _wrapSectionAnchor(
          'app_theme',
          FrostedShadCard(
            palette: palette,
            padding: const EdgeInsets.all(22),
            title: Text(
            '四套全场景阅读主题',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: palette.textPrimary,
            ),
          ),
          description: Text(
            '完整定义语义色彩槽位，彻底杜绝深色反白与羊皮纸默认紫色残留。',
            style: TextStyle(fontSize: 12.5, color: palette.textSecondary),
          ),
          child: Padding(
            padding: const EdgeInsets.only(top: 16),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final cols = constraints.maxWidth >= 700
                    ? 4
                    : (constraints.maxWidth >= 420 ? 2 : 1);
                const gap = 12.0;
                final cardW =
                    (constraints.maxWidth - gap * (cols - 1)) / cols;

                return Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  children: themes.map((t) {
                    final selected = settings.theme == t.id;
                    return SizedBox(
                      width: cardW,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () {
                          ReaderHaptics.selectionTick(bypassThrottle: true);
                          ref.read(settingsProvider.notifier).setTheme(t.id);
                        },
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 180),
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: t.bg,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: selected
                                  ? t.accent
                                  : palette.border,
                              width: selected ? 2.2 : 1.0,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Container(
                                    width: 24,
                                    height: 24,
                                    decoration: BoxDecoration(
                                      color: t.accent,
                                      shape: BoxShape.circle,
                                    ),
                                    child: selected
                                        ? const Icon(
                                            LucideIcons.check,
                                            size: 14,
                                            color: Colors.white,
                                          )
                                        : null,
                                  ),
                                  Text(
                                    'Aa 禅',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      color: t.fg,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 12),
                              Text(
                                t.name,
                                style: TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w800,
                                  color: t.fg,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                t.sub,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: t.fg.withValues(alpha: 0.72),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                );
              },
            ),
          ),
        ),
        ),

        const SizedBox(height: 16),

        // Typography & TTS Speed Sliders + Mobile Taptic Feedback Toggle
        _wrapSectionAnchor(
          'app_typo',
          FrostedShadCard(
            palette: palette,
            padding: const EdgeInsets.all(22),
            title: Text(
            '字体排版、触觉反馈与后台听书语速',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: palette.textPrimary,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.only(top: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Mobile Taptic / Haptic Feedback Switch
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 11,
                  ),
                  decoration: BoxDecoration(
                    color: palette.surfaceElevated.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: palette.border),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        LucideIcons.smartphone,
                        size: 18,
                        color: settings.hapticsEnabled
                            ? palette.accent
                            : palette.textMuted,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '移动端线性马达触觉反馈 (Taptic Haptics)',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: palette.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '拖动高亮选区、点击右侧液态玻璃栏、归档文章与保存划线时提供细腻震动回馈',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: palette.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Switch.adaptive(
                        value: settings.hapticsEnabled,
                        activeTrackColor: palette.accent,
                        onChanged: (val) async {
                          ReaderHaptics.enabled = val;
                          if (val) {
                            ReaderHaptics.confirmSuccess();
                          }
                          await ref
                              .read(settingsProvider.notifier)
                              .updateMap({'haptics_enabled': val.toString()});
                        },
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),

                // Serif vs Sans toggle
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '正文字体风格',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: palette.textPrimary,
                      ),
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        _buildPresetPill(
                          palette: palette,
                          label: '经典衬线体 (Serif)',
                          active: settings.fontFamily == 'serif',
                          onTap: () => ref
                              .read(settingsProvider.notifier)
                              .updateMap({'font_family': 'serif'}),
                        ),
                        _buildPresetPill(
                          palette: palette,
                          label: '现代无衬线 (Sans)',
                          active: settings.fontFamily == 'sans',
                          onTap: () => ref
                              .read(settingsProvider.notifier)
                              .updateMap({'font_family': 'sans'}),
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 18),

                _buildSliderRow(
                  palette: palette,
                  label: '正文字号 (Font Size)',
                  valueText: '${settings.fontSize.toStringAsFixed(1)} px',
                  value: settings.fontSize.clamp(13.0, 26.0),
                  min: 13.0,
                  max: 26.0,
                  divisions: 26,
                  onChanged: (v) => ref
                      .read(settingsProvider.notifier)
                      .updateMap({'font_size': v.toStringAsFixed(1)}),
                ),

                _buildSliderRow(
                  palette: palette,
                  label: '段落行高 (Line Height)',
                  valueText: settings.lineHeight.toStringAsFixed(2),
                  value: settings.lineHeight.clamp(1.35, 2.25),
                  min: 1.35,
                  max: 2.25,
                  divisions: 18,
                  onChanged: (v) => ref
                      .read(settingsProvider.notifier)
                      .updateMap({'line_height': v.toStringAsFixed(2)}),
                ),

                _buildSliderRow(
                  palette: palette,
                  label: '阅读版心最大宽度 (Content Width)',
                  valueText: '${settings.contentWidth.round()} px',
                  value: settings.contentWidth.clamp(560.0, 1080.0),
                  min: 560.0,
                  max: 1080.0,
                  divisions: 26,
                  onChanged: (v) => ref
                      .read(settingsProvider.notifier)
                      .updateMap({'content_width': v.round().toString()}),
                ),

                _buildSliderRow(
                  palette: palette,
                  label: 'TTS 语音朗读倍速 (Audiobook Speed)',
                  valueText: '${settings.ttsSpeed.toStringAsFixed(2)}x',
                  value: settings.ttsSpeed.clamp(0.75, 2.0),
                  min: 0.75,
                  max: 2.0,
                  divisions: 25,
                  onChanged: (v) {
                    ref
                        .read(settingsProvider.notifier)
                        .updateMap({'tts_speed': v.toStringAsFixed(2)});
                    ref.read(ttsControllerProvider).setSpeed(v);
                  },
                ),

                const SizedBox(height: 12),

                // Live Typography Preview
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: palette.background,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: palette.border),
                  ),
                  child: Text(
                    '排版实时预览：真正的深度阅读不是收集信息的仓鼠囤积，而是在静谧的专注中让思想与过往认知产生跨时空的化学反应。The art of reading is, in great part, that of acquiring a better understanding of life.',
                    style: TextStyle(
                      fontSize: settings.fontSize,
                      height: settings.lineHeight,
                      color: palette.textPrimary,
                      fontFamily:
                          settings.fontFamily == 'sans' ? null : 'Georgia',
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        ),

        const SizedBox(height: 18),

        // 2.5 Article List Left-Swipe Action Drawer Config Card (cloud-synced)
        _wrapSectionAnchor(
          'app_swipe',
          _buildArticleListSwipeConfigCard(palette, settings),
        ),

        if (!kIsWeb && Platform.isAndroid) ...[
          const SizedBox(height: 18),
          _wrapSectionAnchor(
            'app_widgets',
            _buildAndroidHomeWidgetsCard(palette),
          ),
        ],

        const SizedBox(height: 18),

        // 3. Human-Like Neural Audiobook TTS Engine Card
        _wrapSectionAnchor(
          'app_tts',
          _buildNeuralTtsEngineCard(palette, settings),
        ),
      ],
    );
  }

  Widget _buildArticleListSwipeConfigCard(
    ReaderPalette palette,
    AppSettings settings,
  ) {
    final enabled = settings.listSwipeEnabled;
    final activeIds = settings.listSwipeActions;
    final notifier = ref.read(settingsProvider.notifier);

    void toggleAction(String id) {
      final current = List<String>.from(activeIds);
      if (current.contains(id)) {
        if (current.length <= 1) {
          showSafeReaderToast(context, '至少保留 1 个左滑按钮（若不需要可关闭上方总开关）');
          return;
        }
        current.remove(id);
        ReaderHaptics.selectionTick(bypassThrottle: true);
        notifier.setListSwipeActions(current);
      } else {
        if (current.length >= ArticleListSwipeActionIds.maxActionCount) {
          showSafeReaderToast(
            context,
            '最多可配置 ${ArticleListSwipeActionIds.maxActionCount} 个左滑按钮，请先移除一个再添加',
          );
          return;
        }
        current.add(id);
        ReaderHaptics.selectionTick(bypassThrottle: true);
        notifier.setListSwipeActions(current);
      }
    }

    void moveSlot(int index, int delta) {
      final nextIndex = index + delta;
      if (nextIndex < 0 || nextIndex >= activeIds.length) return;
      final reordered = List<String>.from(activeIds);
      final moved = reordered.removeAt(index);
      reordered.insert(nextIndex, moved);
      ReaderHaptics.selectionTick(bypassThrottle: true);
      notifier.setListSwipeActions(reordered);
    }

    final previewActions = activeIds
        .map((id) => describeArticleSwipeAction(id))
        .toList(growable: false);

    return FrostedShadCard(
      key: const ValueKey('settings_list_swipe_card'),
      palette: palette,
      padding: const EdgeInsets.all(22),
      title: Wrap(
        spacing: 10,
        runSpacing: 8,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.slidersHorizontal,
                  size: 17, color: palette.accent),
              const SizedBox(width: 8),
              Text(
                '文章列表左滑快捷操作',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: palette.textPrimary,
                ),
              ),
            ],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ShadButton.ghost(
                key: const ValueKey('settings_list_swipe_reset_btn'),
                size: ShadButtonSize.sm,
                onPressed: () {
                  ReaderHaptics.lightTap();
                  notifier.resetListSwipeConfig();
                  showSafeReaderToast(context, '已恢复默认左滑按钮（归档 / 删除 / 更多）');
                },
                child: const Text('恢复默认'),
              ),
              const SizedBox(width: 4),
              Switch.adaptive(
                key: const ValueKey('settings_list_swipe_enabled_switch'),
                value: enabled,
                activeTrackColor: palette.accent,
                onChanged: (v) {
                  ReaderHaptics.selectionTick(bypassThrottle: true);
                  notifier.setListSwipeEnabled(v);
                },
              ),
            ],
          ),
        ],
      ),
      description: Text(
        '在伴读列表、文库与 RSS 订阅流中向左滑动文章行，露出右侧操作抽屉（支持 1～3 个按钮并自动随云端多端同步；已在目标状态的文章会自动适配为移至收件箱/恢复）。',
        style: TextStyle(fontSize: 12.5, color: palette.textSecondary),
      ),
      child: Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 1. Live WYSIWYG Preview Strip
            Container(
              key: const ValueKey('settings_list_swipe_preview'),
              height: 66,
              decoration: BoxDecoration(
                color: palette.surfaceElevated.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: palette.border),
              ),
              clipBehavior: Clip.antiAlias,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'AI 智能体工程实践指南（左滑预览）',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: enabled
                                  ? palette.textPrimary
                                  : palette.textMuted,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            enabled
                                ? '← 向左滑动文章行，点击右侧按钮即可快速整理'
                                : '已关闭列表左滑抽屉，可随时打开上方开关启用',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: palette.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (enabled)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var i = 0; i < previewActions.length; i++)
                          Container(
                            width: previewActions.length >= 3 ? 58 : 64,
                            decoration: BoxDecoration(
                              color: previewActions[i].color,
                              border: i > 0
                                  ? Border(
                                      left: BorderSide(
                                        color:
                                            Colors.white.withValues(alpha: 0.22),
                                        width: 0.8,
                                      ),
                                    )
                                  : null,
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  previewActions[i].icon,
                                  size: 16,
                                  color: Colors.white,
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  previewActions[i].shortLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.white,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                ],
              ),
            ),

            if (enabled) ...[
              const SizedBox(height: 16),
              // 2. Active Ordered Slots (1..3) with Reorder & Remove Controls
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '当前左滑抽屉按钮顺序（${activeIds.length}/${ArticleListSwipeActionIds.maxActionCount}，从左到右）',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: palette.textPrimary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (var i = 0; i < activeIds.length; i++)
                    Builder(
                      builder: (_) {
                        final id = activeIds[i];
                        final meta = describeArticleSwipeAction(id);
                        return Container(
                          key: ValueKey('settings_swipe_slot_$id'),
                          padding: const EdgeInsets.fromLTRB(9, 6, 6, 6),
                          decoration: BoxDecoration(
                            color: meta.color.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: meta.color.withValues(alpha: 0.45),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 18,
                                height: 18,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: meta.color,
                                  borderRadius: BorderRadius.circular(5),
                                ),
                                child: Text(
                                  '${i + 1}',
                                  style: const TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w800,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Icon(meta.icon, size: 13.5, color: meta.color),
                              const SizedBox(width: 5),
                              Text(
                                meta.label,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: palette.textPrimary,
                                ),
                              ),
                              const SizedBox(width: 6),
                              if (i > 0)
                                GestureDetector(
                                  key: ValueKey('swipe_slot_left_$id'),
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () => moveSlot(i, -1),
                                  child: Padding(
                                    padding: const EdgeInsets.all(3),
                                    child: Icon(
                                      LucideIcons.chevronLeft,
                                      size: 14,
                                      color: palette.textSecondary,
                                    ),
                                  ),
                                ),
                              if (i + 1 < activeIds.length)
                                GestureDetector(
                                  key: ValueKey('swipe_slot_right_$id'),
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () => moveSlot(i, 1),
                                  child: Padding(
                                    padding: const EdgeInsets.all(3),
                                    child: Icon(
                                      LucideIcons.chevronRight,
                                      size: 14,
                                      color: palette.textSecondary,
                                    ),
                                  ),
                                ),
                              if (activeIds.length > 1)
                                GestureDetector(
                                  key: ValueKey('swipe_slot_remove_$id'),
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () => toggleAction(id),
                                  child: Padding(
                                    padding: const EdgeInsets.all(3),
                                    child: Icon(
                                      LucideIcons.x,
                                      size: 13.5,
                                      color: palette.textMuted,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        );
                      },
                    ),
                ],
              ),

              const SizedBox(height: 16),
              Text(
                '可选动作池（轻点勾选或取消）',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: palette.textPrimary,
                ),
              ),
              const SizedBox(height: 8),
              LayoutBuilder(
                builder: (context, box) {
                  final cols = box.maxWidth >= 620 ? 2 : 1;
                  const gap = 8.0;
                  final tileW = (box.maxWidth - gap * (cols - 1)) / cols;
                  return Wrap(
                    spacing: gap,
                    runSpacing: gap,
                    children: [
                      for (final id in ArticleListSwipeActionIds.allOrderedIds)
                        Builder(
                          builder: (_) {
                            final meta = describeArticleSwipeAction(id);
                            final isSelected = activeIds.contains(id);
                            return SizedBox(
                              width: tileW,
                              child: InkWell(
                                key: ValueKey('swipe_pool_action_$id'),
                                borderRadius: BorderRadius.circular(10),
                                onTap: () => toggleAction(id),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 150),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 11,
                                    vertical: 9,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isSelected
                                        ? meta.color.withValues(alpha: 0.10)
                                        : palette.surfaceElevated
                                            .withValues(alpha: 0.45),
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                      color: isSelected
                                          ? meta.color
                                          : palette.border,
                                      width: isSelected ? 1.5 : 1.0,
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Container(
                                        width: 28,
                                        height: 28,
                                        decoration: BoxDecoration(
                                          color: meta.color
                                              .withValues(alpha: 0.16),
                                          borderRadius:
                                              BorderRadius.circular(8),
                                        ),
                                        child: Icon(
                                          meta.icon,
                                          size: 14.5,
                                          color: meta.color,
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              meta.label,
                                              style: TextStyle(
                                                fontSize: 13,
                                                fontWeight: FontWeight.w700,
                                                color: palette.textPrimary,
                                              ),
                                            ),
                                            const SizedBox(height: 1),
                                            Text(
                                              meta.description,
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 11,
                                                color: palette.textMuted,
                                                height: 1.3,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Icon(
                                        isSelected
                                            ? LucideIcons.circleCheck
                                            : LucideIcons.circlePlus,
                                        size: 16,
                                        color: isSelected
                                            ? meta.color
                                            : palette.textMuted,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                    ],
                  );
                },
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _loadAndroidWidgetStatus() async {
    final status = await IosWidgetBridgeService.instance.getAndroidWidgetStatus();
    if (!mounted || status == null) return;
    setState(() => _androidWidgetStatus = status);
  }

  Future<void> _handleSyncAndroidWidgets() async {
    if (_isBusyWidgetAction) return;
    setState(() => _isBusyWidgetAction = true);
    try {
      await IosWidgetBridgeService.instance.refreshNow();
      await _loadAndroidWidgetStatus();
      if (mounted) {
        _showToast('已同步最新「读客日报」桌面卡片快照');
      }
    } catch (e) {
      if (mounted) {
        _showToast('同步桌面卡片失败：$e', isError: true);
      }
    } finally {
      if (mounted) {
        setState(() => _isBusyWidgetAction = false);
      }
    }
  }

  Future<void> _handlePinAndroidWidget(String size, String label) async {
    if (_pinningWidgetSize != null) return;
    setState(() => _pinningWidgetSize = size);
    try {
      final ok =
          await IosWidgetBridgeService.instance.requestPinAndroidWidget(size);
      if (!mounted) return;
      if (ok) {
        _showToast('已呼起系统加桌弹窗，请在桌面确认添加「$label」');
        Future<void>.delayed(const Duration(milliseconds: 1500), () {
          if (mounted) {
            unawaited(_loadAndroidWidgetStatus());
          }
        });
      } else {
        _showToast(
          '当前桌面未弹出加桌窗，请双指捏合桌面 → 卡片中心 → 「全部卡片」底部添加「读客日报」',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _pinningWidgetSize = null);
      }
    }
  }

  Widget _buildAndroidHomeWidgetsCard(ReaderPalette palette) {
    final status = _androidWidgetStatus;
    final total = status?.installedTotal ?? 0;
    final specs = <({
      String size,
      String badge,
      String title,
      String desc,
      int count,
    })>[
      (
        size: 'mini',
        badge: '2×2',
        title: '迷你续读卡',
        desc: '一眼查看当前头条进度，轻触立即续读。',
        count: status?.installedMini ?? 0,
      ),
      (
        size: 'compact',
        badge: '4×2',
        title: '头条横卡',
        desc: '头版封面、进度条与 2 条简讯，兼顾效率与美观。',
        count: status?.installedCompact ?? 0,
      ),
      (
        size: 'full',
        badge: '4×4',
        title: '全版读客日报',
        desc: '头版摘要、正在精读与最新入库一屏尽览，拉高可自动切换双栏大报。',
        count: status?.installedFull ?? 0,
      ),
      (
        size: 'broadsheet',
        badge: '4×6',
        title: '满屏头版大报',
        desc: '纽约时报风双栏排版：头版卡片 + 深度与续读 + 新知专栏 + 底部速览。',
        count: status?.installedBroadsheet ?? 0,
      ),
    ];

    return FrostedShadCard(
      palette: palette,
      padding: const EdgeInsets.all(22),
      title: Row(
        children: [
          Expanded(
            child: Text(
              '桌面卡片 · 读客日报',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: palette.textPrimary,
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: palette.accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              '已添加 $total 张',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: palette.accent,
              ),
            ),
          ),
        ],
      ),
      description: Text(
        '适配 ColorOS 17 与 Android 桌面大圆角及浅/深色自动切换，点选规格即可一键呼起系统加桌弹窗。',
        style: TextStyle(fontSize: 12.5, color: palette.textSecondary),
      ),
      child: Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LayoutBuilder(
              builder: (context, constraints) {
                final cols = constraints.maxWidth >= 600 ? 2 : 1;
                const gap = 12.0;
                final itemWidth = cols == 1
                    ? constraints.maxWidth
                    : (constraints.maxWidth - gap * (cols - 1)) / cols;
                return Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  children: [
                    for (final spec in specs)
                      SizedBox(
                        width: itemWidth,
                        child: Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: palette.surfaceElevated.withValues(alpha: 0.72),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: palette.border),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: palette.textPrimary
                                          .withValues(alpha: 0.08),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      spec.badge,
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: palette.textPrimary,
                                      ),
                                    ),
                                  ),
                                  const Spacer(),
                                  if (spec.count > 0)
                                    Text(
                                      '桌面 ×${spec.count}',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: palette.accent,
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Text(
                                spec.title,
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                  color: palette.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                spec.desc,
                                style: TextStyle(
                                  fontSize: 12,
                                  height: 1.45,
                                  color: palette.textSecondary,
                                ),
                              ),
                              const SizedBox(height: 12),
                              SizedBox(
                                width: double.infinity,
                                child: ShadButton.outline(
                                  size: ShadButtonSize.sm,
                                  enabled: _pinningWidgetSize == null,
                                  onPressed: () => unawaited(
                                    _handlePinAndroidWidget(
                                      spec.size,
                                      spec.title,
                                    ),
                                  ),
                                  child: Text(
                                    _pinningWidgetSize == spec.size
                                        ? '正在呼起弹窗...'
                                        : '一键加桌',
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ShadButton.secondary(
                  size: ShadButtonSize.sm,
                  enabled: !_isBusyWidgetAction,
                  onPressed: () => unawaited(_handleSyncAndroidWidgets()),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(LucideIcons.refreshCw, size: 13),
                      const SizedBox(width: 6),
                      Text(_isBusyWidgetAction ? '同步中...' : '立即同步卡片内容'),
                    ],
                  ),
                ),
                Text(
                  'ColorOS 提示：如系统未弹出加桌窗，可在桌面双指捏合 → 卡片中心 → 左上角「全部卡片」底部或搜索「读客日报」添加。',
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.4,
                    color: palette.textMuted,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildNeuralTtsEngineCard(ReaderPalette palette, AppSettings settings) {
    final curProv = settings.ttsProvider;
    final presets = TtsVoiceCatalog.presetsForProvider(curProv);
    final cacheMb = (_ttsCacheTotalBytes / (1024 * 1024)).toStringAsFixed(1);

    final engineChoices = <(String id, String title, String desc, IconData icon)>[
      ('edge', 'Edge 免费真人', '免 Key 直连 · 晓晓/云希播音级', LucideIcons.sparkles),
      ('openai_tts', 'AI 兼容语音', 'OpenAI / 硅基流动 CosyVoice2', LucideIcons.cpu),
      ('doubao_tts', '豆包超拟人', '火山引擎 Seed-TTS 2.0 / V1', LucideIcons.audioLines),
      if (TtsVoiceCatalog.isZonosSupportedPlatform)
        ('zonos_local', '本地 AI 真人', 'ZONOS3-Mini · 零流量纯离线', LucideIcons.hardDriveDownload),
      ('system_offline', '系统离线高阶', '零流量 · 优选 Siri Enhanced', LucideIcons.smartphone),
    ];

    return FrostedShadCard(
      palette: palette,
      padding: const EdgeInsets.all(22),
      title: Text(
        '超拟人文章朗读引擎 (Neural Audiobook TTS)',
        style: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w700,
          color: palette.textPrimary,
        ),
      ),
      description: Text(
        '按自然段落保留上下文呼吸感与抑扬顿挫，自动跳过代码块/乱码链接，支持后 2 段预加载与断网无缝回退。',
        style: TextStyle(
          fontSize: 12.5,
          color: palette.textMuted,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.only(top: 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final eng in engineChoices)
                GestureDetector(
                  key: ValueKey('settings_tts_provider_${eng.$1}'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    ReaderHaptics.selectionTick(bypassThrottle: true);
                    final defVoice = eng.$1 == 'zonos_local'
                        ? (settings.ttsZonosVoice.trim().isEmpty
                            ? TtsVoiceCatalog.defaultVoiceForProvider(eng.$1)
                            : settings.ttsZonosVoice.trim())
                        : TtsVoiceCatalog.defaultVoiceForProvider(eng.$1);
                    _ttsVoiceCtrl.text = defVoice;
                    ref.read(ttsControllerProvider).switchVoiceAndProvider(
                          provider: eng.$1,
                          voice: defVoice,
                        );
                    if (eng.$1 == 'zonos_local') {
                      unawaited(_refreshZonosStatus());
                    }
                  },
                  child: Container(
                    width: 158,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: curProv == eng.$1
                          ? palette.accentSoft
                          : palette.background,
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(
                        color: curProv == eng.$1
                            ? palette.accent
                            : palette.border,
                        width: curProv == eng.$1 ? 1.5 : 1,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              eng.$4,
                              size: 14,
                              color: curProv == eng.$1
                                  ? palette.accent
                                  : palette.textSecondary,
                            ),
                            const SizedBox(width: 5),
                            Expanded(
                              child: Text(
                                eng.$2,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.6,
                                  fontWeight: FontWeight.w700,
                                  color: palette.textPrimary,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          eng.$3,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10.8,
                            color: palette.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),

          if (presets.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text(
              '精选真人声线（点击即刻切换）',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: palette.textSecondary,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final v in presets)
                  GestureDetector(
                    onTap: () {
                      ReaderHaptics.lightTap();
                      setState(() => _ttsVoiceCtrl.text = v.id);
                      ref.read(ttsControllerProvider).switchVoiceAndProvider(
                            provider: curProv,
                            voice: v.id,
                          );
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: (curProv == 'zonos_local'
                                ? settings.ttsZonosVoice == v.id
                                : settings.ttsVoice == v.id)
                            ? palette.accent
                            : palette.background,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: (curProv == 'zonos_local'
                                  ? settings.ttsZonosVoice == v.id
                                  : settings.ttsVoice == v.id)
                              ? palette.accent
                              : palette.border,
                        ),
                      ),
                      child: Text(
                        v.name,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: (curProv == 'zonos_local'
                                  ? settings.ttsZonosVoice == v.id
                                  : settings.ttsVoice == v.id)
                              ? Colors.white
                              : palette.textPrimary,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            _buildLabeledInput(
              palette: palette,
              label: '当前音色编码 / 自定义 Voice ID',
              controller: _ttsVoiceCtrl,
              placeholder: TtsVoiceCatalog.defaultVoiceForProvider(curProv),
            ),
          ],

          if (curProv == 'openai_tts') ...[
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: palette.background,
                borderRadius: BorderRadius.circular(11),
                border: Border.all(color: palette.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '一键复用「AI 推理引擎」的 Base URL 与 API Key',
                              style: TextStyle(
                                fontSize: 12.8,
                                fontWeight: FontWeight.w700,
                                color: palette.textPrimary,
                              ),
                            ),
                            Text(
                              '关闭后可单独填写硅基流动 SiliconFlow、OpenAI 或独立语音中转站密钥',
                              style: TextStyle(
                                fontSize: 11.2,
                                color: palette.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Switch.adaptive(
                        value: settings.ttsOpenaiReuseAiConfig,
                        activeColor: palette.accent,
                        onChanged: (val) {
                          ref.read(settingsProvider.notifier).updateMap({
                            'tts_openai_reuse_ai_config': val.toString(),
                          });
                        },
                      ),
                    ],
                  ),
                  if (!settings.ttsOpenaiReuseAiConfig) ...[
                    const SizedBox(height: 10),
                    _buildLabeledInput(
                      palette: palette,
                      label: '独立语音网关 Base URL',
                      controller: _ttsOpenaiBaseUrlCtrl,
                      placeholder: '如 https://api.siliconflow.cn/v1 或 https://api.openai.com/v1',
                    ),
                    const SizedBox(height: 10),
                    _buildLabeledInput(
                      palette: palette,
                      label: '独立语音 API Key',
                      controller: _ttsOpenaiKeyCtrl,
                      placeholder: 'sk-...',
                      obscureText: _obscureTtsOpenaiKey,
                      onToggleObscure: () => setState(
                        () => _obscureTtsOpenaiKey = !_obscureTtsOpenaiKey,
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  _buildLabeledInput(
                    palette: palette,
                    label: '语音合成模型 (TTS Model)',
                    controller: _ttsOpenaiModelCtrl,
                    placeholder: 'gpt-4o-mini-tts / tts-1-hd / FunAudioLLM/CosyVoice2-0.5B',
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final m in const [
                        'gpt-4o-mini-tts',
                        'tts-1-hd',
                        'FunAudioLLM/CosyVoice2-0.5B',
                      ])
                        GestureDetector(
                          onTap: () =>
                              setState(() => _ttsOpenaiModelCtrl.text = m),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: palette.surfaceElevated,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(color: palette.border),
                            ),
                            child: Text(
                              m,
                              style: TextStyle(
                                fontSize: 11,
                                color: palette.textSecondary,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],

          if (curProv == 'doubao_tts') ...[
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: palette.background,
                borderRadius: BorderRadius.circular(11),
                border: Border.all(color: palette.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildLabeledInput(
                    palette: palette,
                    label: '火山引擎 App ID（V3 单 Key 鉴权可留空，V1 必填）',
                    controller: _ttsDoubaoAppIdCtrl,
                    placeholder: '在火山引擎语音技术控制台获取的 App ID',
                  ),
                  const SizedBox(height: 10),
                  _buildLabeledInput(
                    palette: palette,
                    label: '火山引擎 Access Token / API Key',
                    controller: _ttsDoubaoTokenCtrl,
                    placeholder: '输入 Access Token 或 V3 API Key',
                    obscureText: _obscureTtsDoubaoToken,
                    onToggleObscure: () => setState(
                      () => _obscureTtsDoubaoToken = !_obscureTtsDoubaoToken,
                    ),
                  ),
                  const SizedBox(height: 10),
                  _buildLabeledInput(
                    palette: palette,
                    label: '资源集群 (Resource ID / Cluster)',
                    controller: _ttsDoubaoResourceCtrl,
                    placeholder: 'seed-tts-2.0（V3 大模型）或 volcano_tts（V1 标准版）',
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final r in const [
                        'seed-tts-2.0',
                        'seed-tts-1.0',
                        'volcano_tts',
                        'volcano_mega',
                      ])
                        GestureDetector(
                          onTap: () =>
                              setState(() => _ttsDoubaoResourceCtrl.text = r),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: palette.surfaceElevated,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(color: palette.border),
                            ),
                            child: Text(
                              r,
                              style: TextStyle(
                                fontSize: 11,
                                color: palette.textSecondary,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],

          if (curProv == 'zonos_local') ...[
            const SizedBox(height: 14),
            _buildZonosModelManagerPanel(palette, settings),
          ],

          if (curProv != 'zonos_local' &&
              curProv != 'system_offline' &&
              TtsVoiceCatalog.isZonosSupportedPlatform &&
              (_zonosStatus?['ready'] == true)) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
              decoration: BoxDecoration(
                color: palette.accentSoft,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: palette.accent.withValues(alpha: 0.35)),
              ),
              child: Row(
                children: [
                  Icon(LucideIcons.shieldCheck, size: 14, color: palette.accent),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      '断网自动兜底已就绪：云端不可用时自动切换本地 ZONOS3-Mini',
                      style: TextStyle(
                        fontSize: 11.8,
                        fontWeight: FontWeight.w600,
                        color: palette.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],

          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ShadButton(
                size: ShadButtonSize.sm,
                enabled: !_isPreviewingTts,
                onPressed: () => _previewCurrentTtsVoice(settings),
                icon: Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: _isPreviewingTts
                      ? const SizedBox(
                          width: 13,
                          height: 13,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(LucideIcons.volume2, size: 14),
                ),
                child: Text(_isPreviewingTts ? '正在合成试听...' : '试听当前音色'),
              ),
              if (curProv != 'system_offline')
                ShadButton.outline(
                  size: ShadButtonSize.sm,
                  onPressed: () => _saveTtsAdvancedSettings(showToast: true),
                  child: const Text('保存语音配置'),
                ),
              if (_ttsCacheFileCount > 0)
                ShadButton.ghost(
                  size: ShadButtonSize.sm,
                  onPressed: () async {
                    await ReaderQCoreBridge.instance.call('clear_tts_cache');
                    await _refreshTtsCacheStats();
                    _showToast('已清理本地朗读音频缓存');
                  },
                  child: Text(
                    '已缓存 $_ttsCacheFileCount 段 ($cacheMb MB) · 清理',
                  ),
                ),
            ],
          ),

          if (_ttsPreviewBanner != null) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: (_ttsPreviewIsError ? palette.danger : palette.accent)
                    .withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(9),
              ),
              child: Text(
                _ttsPreviewBanner!,
                style: TextStyle(
                  fontSize: 12,
                  color: _ttsPreviewIsError
                      ? palette.danger
                      : palette.textPrimary,
                ),
              ),
            ),
          ],
        ],
        ),
      ),
    );
  }

  Widget _buildZonosModelManagerPanel(ReaderPalette palette, AppSettings settings) {
    final status = _zonosStatus;
    final ready = status?['ready'] == true;
    final loaded = status?['loaded'] == true;
    final usingGpu = status?['using_gpu'] == true;
    final lowMem = status?['low_memory_mode'] == true;
    final runtimeOk = status?['runtime_available'] == true;
    final totalBytes = (status?['total_bytes'] as num?)?.toInt() ?? 1115476064;
    final doneBytes = (status?['downloaded_bytes'] as num?)?.toInt() ?? 0;

    final prog = _zonosDownloadProgress;
    final progOverallDone = (prog?['overall_downloaded'] as num?)?.toInt() ?? doneBytes;
    final progOverallTotal = (prog?['overall_total'] as num?)?.toInt() ?? totalBytes;
    final progSpeed = (prog?['speed_bps'] as num?)?.toInt() ?? 0;
    final progHost = (prog?['source_host'] ?? '').toString();
    final progStage = (prog?['stage'] ?? '').toString();
    final progLabel = (prog?['label'] ?? '').toString();
    final ratio = progOverallTotal > 0
        ? (progOverallDone / progOverallTotal).clamp(0.0, 1.0)
        : 0.0;

    final statusText = _isDownloadingZonos
        ? (progStage == 'verifying'
            ? '正在校验 $progLabel SHA-256...'
            : '正在下载 $progLabel · $progHost')
        : ready
            ? (loaded
                ? '已就绪 · 运行内存中 (${usingGpu ? "Metal GPU" : "CPU"}${lowMem ? " · 低内存模式" : ""})'
                : '已就绪 (${_formatBytesCompact(totalBytes)}) · 休眠待命，断网自动接管')
            : (doneBytes > 0
                ? '已下载 ${_formatBytesCompact(doneBytes)} / ${_formatBytesCompact(totalBytes)} · 支持断点续传'
                : '未下载 · 约 ${_formatBytesCompact(totalBytes)}，纯离线零文本上传');

    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: palette.background,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: ready ? palette.accent.withValues(alpha: 0.45) : palette.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                ready ? LucideIcons.circleCheck : LucideIcons.hardDriveDownload,
                size: 16,
                color: ready ? palette.accent : palette.textSecondary,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  'ZONOS3-Mini 离线模型管理',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: palette.textPrimary,
                  ),
                ),
              ),
              if (!runtimeOk)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: palette.danger.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '运行时未加载',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: palette.danger,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            statusText,
            style: TextStyle(fontSize: 11.8, color: palette.textMuted),
          ),
          if (_isDownloadingZonos || (!ready && doneBytes > 0)) ...[
            const SizedBox(height: 9),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: ratio > 0 ? ratio : null,
                minHeight: 6,
                backgroundColor: palette.surfaceElevated,
                valueColor: AlwaysStoppedAnimation<Color>(palette.accent),
              ),
            ),
            const SizedBox(height: 5),
            Text(
              _isDownloadingZonos
                  ? '${(ratio * 100).toStringAsFixed(1)}% · ${_formatBytesCompact(progOverallDone)} / ${_formatBytesCompact(progOverallTotal)}${progSpeed > 0 ? " · ${_formatBytesCompact(progSpeed)}/s" : ""}'
                  : '断点进度：${(ratio * 100).toStringAsFixed(1)}%',
              style: TextStyle(fontSize: 11, color: palette.textMuted),
            ),
          ],
          const SizedBox(height: 11),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (_isDownloadingZonos)
                ShadButton.outline(
                  size: ShadButtonSize.sm,
                  onPressed: _pauseZonosDownload,
                  icon: const Padding(
                    padding: EdgeInsets.only(right: 5),
                    child: Icon(LucideIcons.pause, size: 13),
                  ),
                  child: const Text('暂停下载'),
                )
              else if (!ready)
                ShadButton(
                  size: ShadButtonSize.sm,
                  enabled: !_isZonosActionBusy,
                  onPressed: _confirmAndStartZonosDownload,
                  icon: const Padding(
                    padding: EdgeInsets.only(right: 5),
                    child: Icon(LucideIcons.download, size: 13),
                  ),
                  child: Text(doneBytes > 0 ? '继续下载' : '一键下载离线模型'),
                ),
              if (!_isDownloadingZonos)
                ShadButton.outline(
                  size: ShadButtonSize.sm,
                  enabled: !_isZonosActionBusy,
                  onPressed: _importLocalZonosGguf,
                  icon: const Padding(
                    padding: EdgeInsets.only(right: 5),
                    child: Icon(LucideIcons.folderOpen, size: 13),
                  ),
                  child: const Text('导入本地 .gguf'),
                ),
              if (loaded)
                ShadButton.outline(
                  size: ShadButtonSize.sm,
                  enabled: !_isZonosActionBusy,
                  onPressed: _unloadZonosMemory,
                  child: const Text('释放内存'),
                ),
              if (ready || doneBytes > 0)
                ShadButton.ghost(
                  size: ShadButtonSize.sm,
                  enabled: !_isZonosActionBusy && !_isDownloadingZonos,
                  onPressed: _confirmDeleteZonosModels,
                  child: Text(
                    '删除模型',
                    style: TextStyle(color: palette.danger),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          GestureDetector(
            onTap: () => setState(
              () => _showZonosAdvancedMirror = !_showZonosAdvancedMirror,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  _showZonosAdvancedMirror
                      ? LucideIcons.chevronDown
                      : LucideIcons.chevronRight,
                  size: 13,
                  color: palette.textMuted,
                ),
                const SizedBox(width: 4),
                Text(
                  '高级镜像源设置（默认 hf-mirror 优先，回退 Hugging Face）',
                  style: TextStyle(fontSize: 11.2, color: palette.textMuted),
                ),
              ],
            ),
          ),
          if (_showZonosAdvancedMirror) ...[
            const SizedBox(height: 8),
            _buildLabeledInput(
              palette: palette,
              label: '自定义镜像地址前缀（留空使用公共多源）',
              controller: _ttsZonosMirrorCtrl,
              placeholder: '如 https://hf-mirror.com 或自建 R2/OSS 目录 URL',
            ),
          ],
          if (_zonosBanner != null) ...[
            const SizedBox(height: 9),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: (_zonosBannerIsError ? palette.danger : palette.accent)
                    .withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                _zonosBanner!,
                style: TextStyle(
                  fontSize: 11.6,
                  color: _zonosBannerIsError
                      ? palette.danger
                      : palette.textPrimary,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildLabeledInput({
    required ReaderPalette palette,
    required String label,
    required TextEditingController controller,
    required String placeholder,
    bool obscureText = false,
    VoidCallback? onToggleObscure,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: palette.textPrimary,
          ),
        ),
        const SizedBox(height: 6),
        ShadInput(
          controller: controller,
          obscureText: obscureText,
          placeholder: Text(placeholder),
          suffix: onToggleObscure == null
              ? null
              : GestureDetector(
                  onTap: onToggleObscure,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: Icon(
                      obscureText ? LucideIcons.eye : LucideIcons.eyeOff,
                      size: 16,
                      color: palette.textMuted,
                    ),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _buildPresetPill({
    required ReaderPalette palette,
    required String label,
    required bool active,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
        decoration: BoxDecoration(
          color: active ? palette.accentSoft : palette.surfaceElevated,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: active ? palette.accent : palette.border),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            color: active ? palette.accent : palette.textSecondary,
          ),
        ),
      ),
    );
  }

  Widget _buildSliderRow({
    required ReaderPalette palette,
    required String label,
    required String valueText,
    required double value,
    required double min,
    required double max,
    required int divisions,
    required ValueChanged<double> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: palette.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                valueText,
                style: TextStyle(
                  fontSize: 13,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  fontWeight: FontWeight.w700,
                  color: palette.accent,
                ),
              ),
            ],
          ),
          Slider(
            value: value,
            min: min,
            max: max,
            divisions: divisions,
            activeColor: palette.accent,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }

  Future<void> _pickCustomWallpaper() async {
    try {
      final res = await FilePicker.platform.pickFiles(
        dialogTitle: '选择画作或高雅壁纸图片',
        type: FileType.image,
      );
      if (res == null || res.files.isEmpty) return;
      final srcPath = res.files.first.path;
      if (srcPath == null || srcPath.isEmpty) return;

      final appDir = await getApplicationDocumentsDirectory();
      final ext = p.extension(srcPath).isEmpty ? '.jpg' : p.extension(srcPath);
      final destPath = p.join(
        appDir.path,
        'custom_masterpiece_${DateTime.now().millisecondsSinceEpoch}$ext',
      );
      await File(srcPath).copy(destPath);

      await ref.read(settingsProvider.notifier).updateMap({
        'wallpaper_mode': 'custom',
        'wallpaper_custom_path': destPath,
      });
      _showToast('已应用自定义典藏背景画作');
    } catch (e) {
      _showToast('导入壁纸失败：$e', isError: true);
    }
  }

  Widget _buildMasterpieceGalleryCard(
    ReaderPalette palette,
    AppSettings settings,
  ) {
    final activeArtwork =
        MasterpieceGalleryCatalog.resolveActiveArtwork(settings);
    final dailyArt = MasterpieceGalleryCatalog.dailyArtwork();
    final pct = (settings.wallpaperGlassOpacity * 100).round();
    final readerPct = (settings.readerGlassOpacity * 100).round();

    return FrostedShadCard(
      palette: palette,
      padding: const EdgeInsets.all(22),
      title: Row(
        children: [
          Icon(LucideIcons.sparkles, size: 18, color: palette.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '世界名画画廊与光学毛玻璃背景',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: palette.textPrimary,
              ),
            ),
          ),
        ],
      ),
      description: Text(
        '世界名画 100% 全出血铺满全屏（包含右侧竖栏与拇指留白区），发现/文库卡片与正文阅读画卷均采用随主题色温自适应的高柔光光学毛玻璃，兼顾艺术质感与长文护眼清晰度。',
        style: TextStyle(fontSize: 12.5, height: 1.48, color: palette.textSecondary),
      ),
      child: Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Mode selector pills
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _buildPresetPill(
                  palette: palette,
                  label: '✨ 每日一画（推荐）',
                  active: settings.wallpaperMode == 'daily',
                  onTap: () => ref.read(settingsProvider.notifier).updateMap({
                    'wallpaper_mode': 'daily',
                  }),
                ),
                _buildPresetPill(
                  palette: palette,
                  label: '🖼️ 固定指定名画',
                  active: settings.wallpaperMode == 'fixed',
                  onTap: () => ref.read(settingsProvider.notifier).updateMap({
                    'wallpaper_mode': 'fixed',
                    'wallpaper_id': activeArtwork.isCustomFile
                        ? dailyArt.id
                        : activeArtwork.id,
                  }),
                ),
                _buildPresetPill(
                  palette: palette,
                  label: '📷 从相册/文件导入',
                  active: settings.wallpaperMode == 'custom',
                  onTap: _pickCustomWallpaper,
                ),
                _buildPresetPill(
                  palette: palette,
                  label: '关闭名画背景',
                  active: settings.wallpaperMode == 'off',
                  onTap: () => ref.read(settingsProvider.notifier).updateMap({
                    'wallpaper_mode': 'off',
                  }),
                ),
              ],
            ),

            if (settings.isWallpaperEnabled) ...[
              const SizedBox(height: 16),
              _buildSliderRow(
                palette: palette,
                label: '浏览卡片毛玻璃浓度（发现 / 文库 / 设置）',
                valueText: '$pct%',
                value: settings.wallpaperGlassOpacity.clamp(0.58, 0.95),
                min: 0.58,
                max: 0.95,
                divisions: 37,
                onChanged: (v) {
                  ref.read(settingsProvider.notifier).updateMap({
                    'wallpaper_glass_opacity': v.toStringAsFixed(2),
                  });
                },
              ),
              _buildSliderRow(
                palette: palette,
                label: '正文画卷毛玻璃浓度（阅读护眼 · 推荐 82%~88%）',
                valueText: '$readerPct%',
                value: settings.readerGlassOpacity.clamp(0.58, 0.96),
                min: 0.58,
                max: 0.96,
                divisions: 38,
                onChanged: (v) {
                  ref.read(settingsProvider.notifier).updateMap({
                    'reader_glass_opacity': v.toStringAsFixed(2),
                  });
                },
              ),
              const SizedBox(height: 8),
              Text(
                '馆藏公版大师名作（轻点任意画作即可实时预览切换）：',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: palette.textSecondary,
                ),
              ),
              const SizedBox(height: 10),
              LayoutBuilder(
                builder: (context, constraints) {
                  final cols = constraints.maxWidth >= 680 ? 4 : 2;
                  const gap = 10.0;
                  final itemW =
                      (constraints.maxWidth - gap * (cols - 1)) / cols;

                  return Wrap(
                    spacing: gap,
                    runSpacing: gap,
                    children: MasterpieceGalleryCatalog.builtInArtworks.map((art) {
                      final isCurrent = settings.isWallpaperEnabled &&
                          !activeArtwork.isCustomFile &&
                          activeArtwork.id == art.id;
                      final isTodayDaily = dailyArt.id == art.id;

                      return SizedBox(
                        width: itemW,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () {
                            ref.read(settingsProvider.notifier).updateMap({
                              'wallpaper_mode': 'fixed',
                              'wallpaper_id': art.id,
                            });
                          },
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 180),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: isCurrent ? palette.accent : palette.border,
                                width: isCurrent ? 2.2 : 1.0,
                              ),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                SizedBox(
                                  height: 92,
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      Image.asset(
                                        art.assetPath!,
                                        fit: BoxFit.cover,
                                        alignment: art.focalAlignment,
                                      ),
                                      if (isTodayDaily)
                                        Positioned(
                                          left: 6,
                                          top: 6,
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 2,
                                            ),
                                            decoration: BoxDecoration(
                                              color: Colors.black
                                                  .withValues(alpha: 0.62),
                                              borderRadius:
                                                  BorderRadius.circular(999),
                                            ),
                                            child: const Text(
                                              '今日展出',
                                              style: TextStyle(
                                                fontSize: 10,
                                                fontWeight: FontWeight.w700,
                                                color: Colors.white,
                                              ),
                                            ),
                                          ),
                                        ),
                                      if (isCurrent)
                                        Positioned(
                                          right: 6,
                                          top: 6,
                                          child: Container(
                                            width: 22,
                                            height: 22,
                                            decoration: BoxDecoration(
                                              color: palette.accent,
                                              shape: BoxShape.circle,
                                            ),
                                            child: const Icon(
                                              LucideIcons.check,
                                              size: 13,
                                              color: Colors.white,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                    vertical: 7,
                                  ),
                                  color: palette.surfaceElevated
                                      .withValues(alpha: 0.85),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        art.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: isCurrent
                                              ? FontWeight.w800
                                              : FontWeight.w600,
                                          color: palette.textPrimary,
                                        ),
                                      ),
                                      const SizedBox(height: 1.5),
                                      Text(
                                        art.artist,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: palette.textMuted,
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
                    }).toList(),
                  );
                },
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildHomeGalleryColumnsCard(
    ReaderPalette palette,
    AppSettings settings,
  ) {
    return FrostedShadCard(
      palette: palette,
      padding: const EdgeInsets.all(22),
      title: Row(
        children: [
          Icon(LucideIcons.layoutGrid, size: 18, color: palette.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '发现页画廊列数配置',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: palette.textPrimary,
              ),
            ),
          ),
        ],
      ),
      description: Text(
        '分别为合上外屏（紧凑宽度）与展开大屏（宽幅画廊）独立指定「探索馆藏」卡片列数，也可直接在发现页右上角筛选抽屉内一键切换。',
        style: TextStyle(
          fontSize: 12.5,
          height: 1.48,
          color: palette.textSecondary,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '合上外屏 / 伴读窄栏列数',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: palette.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _buildPresetPill(
                  palette: palette,
                  label: '1 列宽幅卡片',
                  active: settings.homeFoldedColumns == 1,
                  onTap: () => ref.read(settingsProvider.notifier).updateMap({
                    'home_folded_columns': '1',
                  }),
                ),
                _buildPresetPill(
                  palette: palette,
                  label: '2 列灵动双栏（推荐）',
                  active: settings.homeFoldedColumns == 2,
                  onTap: () => ref.read(settingsProvider.notifier).updateMap({
                    'home_folded_columns': '2',
                  }),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Text(
              '展开内屏 / 平板与桌面宽幅列数',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: palette.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _buildPresetPill(
                  palette: palette,
                  label: '2 列宽松大卡',
                  active: settings.homeUnfoldedColumns == 2,
                  onTap: () => ref.read(settingsProvider.notifier).updateMap({
                    'home_unfolded_columns': '2',
                  }),
                ),
                _buildPresetPill(
                  palette: palette,
                  label: '3 列黄金画廊（推荐）',
                  active: settings.homeUnfoldedColumns == 3,
                  onTap: () => ref.read(settingsProvider.notifier).updateMap({
                    'home_unfolded_columns': '3',
                  }),
                ),
                _buildPresetPill(
                  palette: palette,
                  label: '4 列高密矩阵',
                  active: settings.homeUnfoldedColumns == 4,
                  onTap: () => ref.read(settingsProvider.notifier).updateMap({
                    'home_unfolded_columns': '4',
                  }),
                ),
                _buildPresetPill(
                  palette: palette,
                  label: '5 列宽屏桌面',
                  active: settings.homeUnfoldedColumns == 5,
                  onTap: () => ref.read(settingsProvider.notifier).updateMap({
                    'home_unfolded_columns': '5',
                  }),
                ),
                _buildPresetPill(
                  palette: palette,
                  label: '6 列超宽画廊',
                  active: settings.homeUnfoldedColumns == 6,
                  onTap: () => ref.read(settingsProvider.notifier).updateMap({
                    'home_unfolded_columns': '6',
                  }),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
