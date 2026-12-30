import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:readerq_ffi/readerq_ffi.dart';

import 'tts_audiobook_service.dart';

/// iOS CarPlay native template bridge (`ai.qiuyang.readerq/carplay`).
/// Supports headless cold starts when the user connects to CarPlay with the phone locked.
class CarPlayBridgeService {
  static const MethodChannel _channel =
      MethodChannel('ai.qiuyang.readerq/carplay');

  final TtsAudiobookController ttsController;
  final Future<void> Function() ensureCoreReady;

  bool _initialized = false;
  bool _disposed = false;
  String _lastStateSignature = '';

  CarPlayBridgeService({
    required this.ttsController,
    required this.ensureCoreReady,
  });

  bool get _isEnabled =>
      !kIsWeb &&
      Platform.isIOS &&
      !Platform.environment.containsKey('FLUTTER_TEST');

  void initialize() {
    if (_initialized || !_isEnabled) return;
    _initialized = true;
    _channel.setMethodCallHandler(_handleNativeCall);
    ttsController.addListener(_onPlaybackStateChanged);
    unawaited(_pushPlaybackState(force: true));
  }

  void notifyCatalogChanged() {
    if (!_initialized || _disposed || !_isEnabled) return;
    unawaited(
      _channel.invokeMethod<void>('invalidateCatalog').catchError((_) {}),
    );
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    try {
      await ensureCoreReady();
    } catch (_) {}

    switch (call.method) {
      case 'fetchCatalog':
        return _fetchCatalogPayload();
      case 'playFromTab':
        final args = (call.arguments is Map)
            ? Map<dynamic, dynamic>.from(call.arguments as Map)
            : const <dynamic, dynamic>{};
        return _handlePlayFromTab(args);
      case 'playUpNextIndex':
        final args = (call.arguments is Map)
            ? Map<dynamic, dynamic>.from(call.arguments as Map)
            : const <dynamic, dynamic>{};
        final offset = (args['offset'] as num?)?.toInt() ?? 0;
        final targetIdx = ttsController.playlistIndex + 1 + offset;
        final ok = await ttsController.playQueueIndex(targetIdx);
        await _pushPlaybackState(force: true);
        return {'ok': ok};
      case 'cycleSpeed':
        final rate = await ttsController.cycleSpeed();
        await _pushPlaybackState(force: true);
        return {'rate': rate};
      case 'nextArticle':
        final ok = await ttsController.playNextInQueue();
        await _pushPlaybackState(force: true);
        return {'ok': ok};
      case 'toggleSourceMode':
        final ok = await ttsController.toggleSourceMode();
        await _pushPlaybackState(force: true);
        return {'ok': ok};
      case 'getPlaybackState':
        return _buildPlaybackStatePayload();
      default:
        return null;
    }
  }

  Future<Map<String, dynamic>> _fetchCatalogPayload() async {
    Map<String, dynamic> catalog = const {
      'reading': <dynamic>[],
      'inbox': <dynamic>[],
      'ai_blog': <dynamic>[],
      'feeds': <dynamic>[],
    };
    if (ReaderQCoreBridge.instance.isInitialized) {
      try {
        final raw = await ReaderQCoreBridge.instance
            .call('get_carplay_catalog', {'limit': 24});
        if (raw is Map) {
          catalog = Map<String, dynamic>.from(raw);
        }
      } catch (_) {}
    }
    return {
      'catalog': catalog,
      'playbackState': _buildPlaybackStatePayload(),
    };
  }

  Future<Map<String, dynamic>> _handlePlayFromTab(
    Map<dynamic, dynamic> args,
  ) async {
    final tabKey = (args['tabKey'] ?? 'reading').toString();
    final docId = (args['docId'] ?? '').toString();
    final rawItems = args['items'];
    if (docId.isEmpty) return {'ok': false};

    final cur = ttsController.value;
    if (cur.isActive && cur.documentId == docId) {
      if (cur.isPaused) {
        await ttsController.togglePauseResume();
      }
      await _pushPlaybackState(force: true);
      return {'ok': true, 'resumed': true};
    }

    final preferredMode = tabKey == 'ai_blog' ? 'blog' : 'smart';
    final queue = <TtsQueueEntry>[];
    if (rawItems is List) {
      for (final item in rawItems) {
        if (item is Map) {
          final entry = TtsQueueEntry.fromMap(
            item,
            preferredSourceMode: preferredMode,
          );
          if (entry.id.isNotEmpty) queue.add(entry);
        }
      }
    }

    var idx = queue.indexWhere((e) => e.id == docId);
    if (idx < 0) {
      queue.insert(
        0,
        TtsQueueEntry(
          id: docId,
          title: (args['title'] ?? '').toString(),
          preferredSourceMode: preferredMode,
        ),
      );
      idx = 0;
    }

    final ok = await ttsController.playFromPlaylist(
      queue: queue,
      index: idx,
      autoAdvance: true,
    );
    await _pushPlaybackState(force: true);
    return {'ok': ok};
  }

  Map<String, dynamic> _buildPlaybackStatePayload() {
    final s = ttsController.value;
    final upNext = ttsController.upNextQueue
        .take(24)
        .map((e) => e.toMap())
        .toList(growable: false);
    return {
      'documentId': s.documentId ?? '',
      'title': s.documentTitle ?? '',
      'author': s.documentAuthor ?? '',
      'sourceMode': s.sourceMode,
      'isPlaying': s.isPlaying,
      'isPaused': s.isPaused,
      'isBuffering': s.isBuffering,
      'isActive': s.isActive,
      'speed': s.speed,
      'canToggleSourceMode': s.canToggleSourceMode,
      'hasNextInQueue': s.hasNextInQueue,
      'upNext': upNext,
    };
  }

  void _onPlaybackStateChanged() {
    if (!_initialized || _disposed || !_isEnabled) return;
    unawaited(_pushPlaybackState());
  }

  Future<void> _pushPlaybackState({bool force = false}) async {
    if (!_isEnabled || _disposed) return;
    final payload = _buildPlaybackStatePayload();
    final upNextIds = (payload['upNext'] as List<dynamic>)
        .map((e) => (e as Map)['id']?.toString() ?? '')
        .join(',');
    final sig = [
      payload['documentId'],
      payload['sourceMode'],
      payload['isPlaying'],
      payload['isPaused'],
      payload['speed'],
      payload['canToggleSourceMode'],
      payload['hasNextInQueue'],
      upNextIds,
    ].join('|');
    if (!force && sig == _lastStateSignature) return;
    _lastStateSignature = sig;
    try {
      await _channel.invokeMethod<void>('syncPlaybackState', payload);
    } catch (_) {}
  }

  void dispose() {
    _disposed = true;
    if (_initialized && _isEnabled) {
      ttsController.removeListener(_onPlaybackStateChanged);
      _channel.setMethodCallHandler(null);
    }
  }
}
