import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:readerq_ffi/readerq_ffi.dart';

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
}
