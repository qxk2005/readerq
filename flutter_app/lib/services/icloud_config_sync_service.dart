import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/reader_models.dart';

class IcloudSyncStatus {
  final bool isSupportedPlatform;
  final bool isAvailable;
  final String deviceName;
  final String? cloudUpdatedAtIso;
  final String? cloudDeviceName;
  final bool hasCloudSnapshot;

  const IcloudSyncStatus({
    required this.isSupportedPlatform,
    required this.isAvailable,
    this.deviceName = '',
    this.cloudUpdatedAtIso,
    this.cloudDeviceName,
    this.hasCloudSnapshot = false,
  });
}

class IcloudConfigSyncService {
  IcloudConfigSyncService._();
  static final IcloudConfigSyncService instance = IcloudConfigSyncService._();

  static const MethodChannel _channel =
      MethodChannel('ai.qiuyang.readerq/icloud_kv');

  static const Set<String> _secretKeys = {
    'readwise_token',
    'openai_api_key',
    'tts_openai_api_key',
    'tts_doubao_app_id',
    'tts_doubao_access_token',
    'oss_region',
    'oss_bucket',
    'oss_access_key_id',
    'oss_access_key_secret',
    'oss_custom_domain',
    'youtube_cookie',
    'bilibili_cookie',
    'image_api_key',
    'desktop_gateway_token',
    'mobile_gateway_url',
    'tailscale_gateway_url',
    'bark_server_url',
    'bark_device_key',
  };

  static const Set<String> _preferenceKeys = {
    'openai_base_url',
    'openai_model',
    'oss_path_prefix',
    'theme',
    'font_size',
    'line_height',
    'content_width',
    'font_family',
    'doc_list_mode',
    'cold_cache_quota_mb',
    'desktop_mirror_all_bodies',
    'auto_add_readerq_tag',
    'daily_review_target',
    'tts_provider',
    'tts_voice',
    'tts_speed',
    'tts_openai_reuse_ai_config',
    'tts_openai_base_url',
    'tts_openai_model',
    'tts_doubao_resource_id',
    'tts_zonos_voice',
    'wallpaper_mode',
    'wallpaper_id',
    'wallpaper_glass_opacity',
    'reader_glass_opacity',
    'home_folded_columns',
    'home_unfolded_columns',
    'offline_inbox',
    'offline_later',
    'offline_archive',
    'offline_feed',
    'haptics_enabled',
    'unfolded_reader_split_ratio',
    'unfolded_rss_split_ratio',
    'agent_mode',
    'codex_model',
    'work_refresh_interval_hours',
    'work_auto_reading_hints',
    'image_provider',
    'image_reuse_ai_config',
    'image_base_url',
    'image_model',
    'oss_relay_enabled',
    'bark_enabled',
    'bark_group',
    'bark_is_archive',
    'bark_notify_blog_complete',
    'bark_notify_blog_error',
    'bark_notify_sync_error',
    'bark_notify_in_mobile_foreground',
    'bark_complete_level',
    'bark_complete_sound',
    'bark_error_level',
    'bark_error_sound',
    'bark_icon',
    'bark_custom_url',
  };

  bool _initialized = false;
  final StreamController<Map<String, dynamic>> _remoteEnvelopeController =
      StreamController<Map<String, dynamic>>.broadcast();

  Stream<Map<String, dynamic>> get remoteEnvelopes =>
      _remoteEnvelopeController.stream;

  bool get isApplePlatform =>
      !kIsWeb && (Platform.isIOS || Platform.isMacOS);

  void ensureInitialized() {
    if (_initialized || !isApplePlatform) return;
    _initialized = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onRemoteChanged') {
        final args = call.arguments;
        if (args is Map) {
          final rawPayload = args['payload'] as String?;
          final parsed = _tryDecodeEnvelope(rawPayload);
          if (parsed != null) {
            _remoteEnvelopeController.add(parsed);
          }
        }
      }
      return null;
    });
  }

  Map<String, dynamic>? _tryDecodeEnvelope(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return null;
  }

  Future<({IcloudSyncStatus status, Map<String, dynamic>? envelope})>
      inspectCloud() async {
    if (!isApplePlatform) {
      return (
        status: const IcloudSyncStatus(
          isSupportedPlatform: false,
          isAvailable: false,
        ),
        envelope: null,
      );
    }
    ensureInitialized();
    try {
      final res =
          await _channel.invokeMapMethod<String, dynamic>('getStatus') ??
              const {};
      final available = res['available'] == true;
      final deviceName = (res['deviceName'] ?? '').toString();
      final rawPayload = res['payload'] as String?;
      final env = _tryDecodeEnvelope(rawPayload);
      return (
        status: IcloudSyncStatus(
          isSupportedPlatform: true,
          isAvailable: available,
          deviceName: deviceName,
          cloudUpdatedAtIso: env?['updated_at_iso'] as String?,
          cloudDeviceName: env?['device_name'] as String?,
          hasCloudSnapshot: env != null,
        ),
        envelope: env,
      );
    } catch (_) {
      return (
        status: const IcloudSyncStatus(
          isSupportedPlatform: true,
          isAvailable: false,
        ),
        envelope: null,
      );
    }
  }

  Map<String, String> settingsToSyncMap(AppSettings s) {
    final map = <String, String>{
      'openai_base_url': s.openaiBaseUrl,
      'openai_model': s.openaiModel,
      'oss_path_prefix': s.ossPathPrefix,
      'theme': s.theme,
      'font_size': s.fontSize.toString(),
      'line_height': s.lineHeight.toString(),
      'content_width': s.contentWidth.toString(),
      'font_family': s.fontFamily,
      'doc_list_mode': s.docListMode,
      'cold_cache_quota_mb': s.coldCacheQuotaMb.toString(),
      'desktop_mirror_all_bodies': s.desktopMirrorAllBodies.toString(),
      'auto_add_readerq_tag': s.autoAddReaderqTag.toString(),
      'daily_review_target': s.dailyReviewTarget.toString(),
      'tts_provider': s.ttsProvider,
      'tts_voice': s.ttsVoice,
      'tts_speed': s.ttsSpeed.toString(),
      'tts_openai_reuse_ai_config': s.ttsOpenaiReuseAiConfig.toString(),
      'tts_openai_model': s.ttsOpenaiModel,
      'tts_doubao_resource_id': s.ttsDoubaoResourceId,
      'wallpaper_mode':
          s.wallpaperMode == 'custom' ? 'daily' : s.wallpaperMode,
      'wallpaper_id': s.wallpaperId,
      'wallpaper_glass_opacity': s.wallpaperGlassOpacity.toStringAsFixed(2),
      'reader_glass_opacity': s.readerGlassOpacity.toStringAsFixed(2),
      'home_folded_columns': s.homeFoldedColumns.toString(),
      'home_unfolded_columns': s.homeUnfoldedColumns.toString(),
      'offline_inbox': s.offlineInbox.toString(),
      'offline_later': s.offlineLater.toString(),
      'offline_archive': s.offlineArchive.toString(),
      'offline_feed': s.offlineFeed.toString(),
      'haptics_enabled': s.hapticsEnabled.toString(),
      'unfolded_reader_split_ratio':
          s.unfoldedReaderSplitRatio.toStringAsFixed(3),
      'unfolded_rss_split_ratio': s.unfoldedRssSplitRatio.toStringAsFixed(3),
      'agent_mode': s.agentMode,
      'work_refresh_interval_hours': s.workRefreshIntervalHours.toString(),
      'work_auto_reading_hints': s.workAutoReadingHints.toString(),
      'image_provider': s.imageProvider,
      'image_reuse_ai_config': s.imageReuseAiConfig.toString(),
      'image_model': s.imageModel,
      'list_swipe_enabled': s.listSwipeEnabled.toString(),
      'list_swipe_actions': jsonEncode(s.listSwipeActions),
      'bark_enabled': s.barkEnabled.toString(),
      'bark_group': s.barkGroup,
      'bark_is_archive': s.barkIsArchive.toString(),
      'bark_notify_blog_complete': s.barkNotifyBlogComplete.toString(),
      'bark_notify_blog_error': s.barkNotifyBlogError.toString(),
      'bark_notify_sync_error': s.barkNotifySyncError.toString(),
      'bark_notify_in_mobile_foreground':
          s.barkNotifyInMobileForeground.toString(),
      'bark_complete_level': s.barkCompleteLevel,
      'bark_complete_sound': s.barkCompleteSound,
      'bark_error_level': s.barkErrorLevel,
      'bark_error_sound': s.barkErrorSound,
    };
    void putIfNonEmpty(String k, String? v) {
      if (v != null && v.trim().isNotEmpty && !v.contains('•')) {
        map[k] = v.trim();
      }
    }

    putIfNonEmpty('codex_model', s.codexModel);
    putIfNonEmpty('image_base_url', s.imageBaseUrl);
    putIfNonEmpty('image_api_key', s.imageApiKey);
    putIfNonEmpty('desktop_gateway_token', s.desktopGatewayToken);
    putIfNonEmpty('mobile_gateway_url', s.mobileGatewayUrl);

    putIfNonEmpty('readwise_token', s.readwiseToken);
    putIfNonEmpty('openai_api_key', s.openaiApiKey);
    putIfNonEmpty('tts_openai_base_url', s.ttsOpenaiBaseUrl);
    putIfNonEmpty('tts_openai_api_key', s.ttsOpenaiApiKey);
    putIfNonEmpty('tts_doubao_app_id', s.ttsDoubaoAppId);
    putIfNonEmpty('tts_doubao_access_token', s.ttsDoubaoAccessToken);
    putIfNonEmpty('oss_region', s.ossRegion);
    putIfNonEmpty('oss_bucket', s.ossBucket);
    putIfNonEmpty('oss_access_key_id', s.ossAccessKeyId);
    putIfNonEmpty('oss_access_key_secret', s.ossAccessKeySecret);
    putIfNonEmpty('oss_custom_domain', s.ossCustomDomain);
    putIfNonEmpty('youtube_cookie', s.youtubeCookie);
    putIfNonEmpty('bilibili_cookie', s.bilibiliCookie);
    putIfNonEmpty('bark_server_url', s.barkServerUrl);
    putIfNonEmpty('bark_device_key', s.barkDeviceKey);
    putIfNonEmpty('bark_icon', s.barkIcon);
    putIfNonEmpty('bark_custom_url', s.barkCustomUrl);
    return map;
  }

  bool hasAnyLocalSecrets(AppSettings s) {
    return (s.readwiseToken?.trim().isNotEmpty == true) ||
        (s.openaiApiKey?.trim().isNotEmpty == true) ||
        (s.ossBucket?.trim().isNotEmpty == true) ||
        (s.barkServerUrl?.trim().isNotEmpty == true);
  }

  /// Pushes [local] settings to iCloud, preserving any non-empty secrets
  /// already in iCloud if the corresponding local field is empty (never wipes secrets!).
  Future<({bool ok, String? updatedAtIso, String? deviceName, String? error})>
      pushSettingsToCloud(AppSettings local) async {
    if (!isApplePlatform) {
      return (
        ok: false,
        updatedAtIso: null,
        deviceName: null,
        error: '当前系统不支持原生 Apple iCloud，请使用阿里云 OSS 加密保险箱同步。',
      );
    }
    ensureInitialized();
    try {
      final inspected = await inspectCloud();
      if (!inspected.status.isAvailable) {
        return (
          ok: false,
          updatedAtIso: null,
          deviceName: inspected.status.deviceName,
          error: '当前设备尚未登录 iCloud 或未开启 iCloud 权限',
        );
      }

      final mergedSettings = <String, String>{};
      final prevSettingsRaw = inspected.envelope?['settings'];
      if (prevSettingsRaw is Map) {
        for (final entry in prevSettingsRaw.entries) {
          final k = entry.key.toString();
          final v = (entry.value ?? '').toString().trim();
          if (_secretKeys.contains(k) && v.isNotEmpty) {
            mergedSettings[k] = v;
          }
        }
      }
      // Overlay current local settings (non-empty secrets overwrite old ones; empty local secrets don't wipe cloud!)
      mergedSettings.addAll(settingsToSyncMap(local));

      final now = DateTime.now();
      final nowIso = now.toIso8601String();
      final devName = inspected.status.deviceName.isNotEmpty
          ? inspected.status.deviceName
          : (Platform.isIOS ? 'iPhone/iPad' : 'Mac');

      final envelope = <String, dynamic>{
        'version': 1,
        'updated_at_ms': now.millisecondsSinceEpoch,
        'updated_at_iso': nowIso,
        'device_name': devName,
        'settings': mergedSettings,
      };

      final res = await _channel.invokeMapMethod<String, dynamic>(
            'pushConfig',
            {'payload': jsonEncode(envelope)},
          ) ??
          const {};
      final ok = res['ok'] == true;
      return (
        ok: ok,
        updatedAtIso: nowIso,
        deviceName: devName,
        error: ok ? null : 'iCloud synchronize 调用未确认成功',
      );
    } catch (e) {
      return (
        ok: false,
        updatedAtIso: null,
        deviceName: null,
        error: e.toString(),
      );
    }
  }

  /// Computes non-destructive SQLite setting updates from a cloud [envelope].
  /// Empty cloud values NEVER overwrite non-empty local secrets!
  Map<String, String>? computeNonDestructiveMergeUpdates({
    required AppSettings local,
    required Map<String, dynamic> envelope,
    bool force = false,
  }) {
    final rawMap = envelope['settings'];
    if (rawMap is! Map) return null;

    final cloudMs = (envelope['updated_at_ms'] as num?)?.toInt() ?? 0;
    final cloudIso = (envelope['updated_at_iso'] ?? '').toString();
    final cloudDev = (envelope['device_name'] ?? 'Apple 设备').toString();
    final isNewer = force || cloudMs > local.icloudAppliedMs;

    final localMap = settingsToSyncMap(local);
    final updates = <String, String>{};

    for (final entry in rawMap.entries) {
      final k = entry.key.toString();
      final v = (entry.value ?? '').toString().trim();
      if (v.isEmpty) continue;

      if (_secretKeys.contains(k)) {
        final localVal = localMap[k] ?? '';
        // Apply if local is missing this secret OR cloud snapshot is newer/forced!
        if (localVal.isEmpty || (isNewer && localVal != v)) {
          updates[k] = v;
        }
      } else if (_preferenceKeys.contains(k)) {
        final normalizedV =
            (k == 'tts_provider' && v == 'system') ? 'edge' : v;
        if (isNewer && localMap[k] != normalizedV) {
          updates[k] = normalizedV;
        }
      }
    }

    if (updates.isEmpty && !force) {
      if (cloudMs > local.icloudAppliedMs && cloudMs > 0) {
        return {
          'icloud_applied_ms': cloudMs.toString(),
          if (cloudIso.isNotEmpty) 'icloud_last_sync_at': cloudIso,
          if (cloudDev.isNotEmpty) 'icloud_last_device': cloudDev,
        };
      }
      return null;
    }

    if (cloudMs > 0) {
      updates['icloud_applied_ms'] = cloudMs.toString();
    }
    if (cloudIso.isNotEmpty) {
      updates['icloud_last_sync_at'] = cloudIso;
    }
    if (cloudDev.isNotEmpty) {
      updates['icloud_last_device'] = cloudDev;
    }
    return updates;
  }
}
