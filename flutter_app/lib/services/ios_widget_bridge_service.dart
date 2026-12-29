import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:readerq_ffi/readerq_ffi.dart';

/// Current Android AppWidget pin capability and installed instance counts.
class AndroidWidgetStatus {
  final bool pinSupported;
  final int installedMini;
  final int installedCompact;
  final int installedFull;
  final int installedBroadsheet;
  final int installedTotal;

  const AndroidWidgetStatus({
    required this.pinSupported,
    required this.installedMini,
    required this.installedCompact,
    required this.installedFull,
    this.installedBroadsheet = 0,
    required this.installedTotal,
  });

  factory AndroidWidgetStatus.fromMap(Map<dynamic, dynamic> map) {
    return AndroidWidgetStatus(
      pinSupported: map['pinSupported'] == true,
      installedMini: (map['installedMini'] as num?)?.toInt() ?? 0,
      installedCompact: (map['installedCompact'] as num?)?.toInt() ?? 0,
      installedFull: (map['installedFull'] as num?)?.toInt() ?? 0,
      installedBroadsheet: (map['installedBroadsheet'] as num?)?.toInt() ?? 0,
      installedTotal: (map['installedTotal'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Synchronizes live "读客日报 · ReaderQ" NYT-style Home Screen Widget snapshots
/// to iOS WidgetKit (App Group Keychain + `reloadAllTimelines()`) and
/// Android AppWidget (`SharedPreferences` + `AppWidgetManager`).
class IosWidgetBridgeService {
  IosWidgetBridgeService._();
  static final IosWidgetBridgeService instance = IosWidgetBridgeService._();

  static const MethodChannel _channel =
      MethodChannel('ai.qiuyang.readerq/widget_sync');

  Timer? _debounce;
  bool _isPushing = false;
  bool _pendingRepush = false;

  bool get isSupported => !kIsWeb && (Platform.isIOS || Platform.isAndroid);
  bool get isAndroid => !kIsWeb && Platform.isAndroid;

  void scheduleRefresh() {
    if (!isSupported || !ReaderQCoreBridge.instance.isInitialized) return;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 700), () {
      unawaited(refreshNow());
    });
  }

  Future<void> refreshNow() async {
    _debounce?.cancel();
    _debounce = null;
    if (!isSupported || !ReaderQCoreBridge.instance.isInitialized) return;
    if (_isPushing) {
      _pendingRepush = true;
      return;
    }
    _isPushing = true;
    try {
      do {
        _pendingRepush = false;
        final raw = await ReaderQCoreBridge.instance.call('get_widget_briefing')
            as Map<String, dynamic>?;
        if (raw != null) {
          await _channel.invokeMethod('updateNewspaperSnapshot', raw);
        }
      } while (_pendingRepush);
    } catch (_) {
      // Ignore in widget tests or when running without native channel host.
    } finally {
      _isPushing = false;
    }
  }

  Future<AndroidWidgetStatus?> getAndroidWidgetStatus() async {
    if (!isAndroid) return null;
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'getWidgetStatus',
      );
      if (raw == null) return null;
      return AndroidWidgetStatus.fromMap(raw);
    } catch (_) {
      return null;
    }
  }

  Future<bool> requestPinAndroidWidget(String size) async {
    if (!isAndroid) return false;
    try {
      await refreshNow().timeout(const Duration(seconds: 2));
    } catch (_) {
      // Best-effort snapshot sync before pinning; never block the pin dialog.
    }
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'requestPinWidget',
        {'size': size},
      );
      return res?['ok'] == true;
    } catch (_) {
      return false;
    }
  }
}
