import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Live hardware & UIKit `UIVerticalBarEdge` state for iPhone duo (`iPhone19,4`, iOS 27.1+).
@immutable
class DuoShellState {
  /// True when iOS 27+ places the system bar vertically on the trailing/leading edge (`iPhone duo`).
  final bool isVerticalBarActive;

  /// `'trailing'` (right-hand default) | `'leading'` (180° left-hand) | `'none'`
  final String verticalBarEdge;

  /// True when unfolded onto the wide book inner display (`LCD-1`, ~951x669 pt).
  final bool isUnfolded;

  /// True when `iPhone duo` (`UIHinge.Status.partiallyOpen`) is bent into half-folded book/tent posture.
  final bool isHalfFolded;

  /// `'unknown'` | `'closed'` | `'partiallyOpen'` | `'fullyOpen'`
  final String hingeStatus;

  /// Measured hinge angle in degrees when reported by iOS 27 `UIHingeInteraction`.
  final double? hingeAngleDegrees;

  final double sceneWidth;
  final double sceneHeight;

  const DuoShellState({
    this.isVerticalBarActive = false,
    this.verticalBarEdge = 'none',
    this.isUnfolded = false,
    this.isHalfFolded = false,
    this.hingeStatus = 'unknown',
    this.hingeAngleDegrees,
    this.sceneWidth = 0,
    this.sceneHeight = 0,
  });

  bool get isTrailing => verticalBarEdge == 'trailing';
  bool get isLeading => verticalBarEdge == 'leading';

  /// True on iPhone duo folded outer screen where the native vertical bar sits on one edge.
  bool get isOuterFoldedVerticalBar => isVerticalBarActive && !isUnfolded;

  /// Top capsule / header bar padding on iPhone duo outer full-width reading & inspector views:
  /// keeps top-bar buttons clear of the hardware Dynamic Island + vertical clock/signal zone (~78pt)
  /// on the active edge while letting the reading body & chat input span 100% full width below.
  EdgeInsets outerTopBarClearancePadding({
    double baseLeft = 12.0,
    double baseRight = 12.0,
    double top = 8.0,
    double bottom = 7.0,
    double barClearance = 78.0,
  }) {
    if (!isOuterFoldedVerticalBar) {
      return EdgeInsets.fromLTRB(baseLeft, top, baseRight, bottom);
    }
    return EdgeInsets.fromLTRB(
      isLeading ? barClearance : baseLeft,
      top,
      isTrailing ? barClearance : baseRight,
      bottom,
    );
  }

  /// Horizontal padding for bottom frosted sheets on iPhone duo:
  /// on folded outer screen without a soft keyboard, let bottom sheets span edge-to-edge cleanly;
  /// when the keyboard lifts the sheet into the upper half (or on unfolded inner screen),
  /// preserve full vertical-bar clearance so action buttons never collide with `<`.
  EdgeInsets outerSheetHorizontalPadding(
    MediaQueryData mq, {
    bool keyboardVisible = false,
  }) {
    if (isOuterFoldedVerticalBar && !keyboardVisible) {
      return const EdgeInsets.symmetric(horizontal: 8.0);
    }
    return modalHorizontalSafePadding(mq);
  }

  /// Enforces an `80pt` horizontal clearance on the active iOS 27 Vertical Bar edge
  /// for routes with `useSafeArea: false` (e.g. `showModalBottomSheet` / `showDialog(useSafeArea: false)`).
  EdgeInsets modalHorizontalSafePadding(MediaQueryData mq) {
    final leftInset = isVerticalBarActive && isLeading
        ? (mq.viewPadding.left > 80.0 ? mq.viewPadding.left : 80.0)
        : (isVerticalBarActive && isTrailing
            ? (mq.viewPadding.left > 8.0 ? mq.viewPadding.left : 8.0)
            : mq.viewPadding.left);
    final rightInset = isVerticalBarActive && isTrailing
        ? (mq.viewPadding.right > 80.0 ? mq.viewPadding.right : 80.0)
        : (isVerticalBarActive && isLeading
            ? (mq.viewPadding.right > 8.0 ? mq.viewPadding.right : 8.0)
            : mq.viewPadding.right);
    return EdgeInsets.only(left: leftInset, right: rightInset);
  }

  /// Safe horizontal padding for widgets ALREADY wrapped inside Flutter's `SafeArea` (such as `showShadDialog`).
  /// Prevents double-subtracting `76 + 80 = 156pt` when keyboard is closed, while still enforcing `80pt`
  /// when iOS soft keyboard zeroes `MediaQuery.padding` and leaves `viewPadding` unconsumed.
  EdgeInsets insideSafeAreaHorizontalPadding(MediaQueryData mq) {
    if (!isVerticalBarActive) return EdgeInsets.zero;
    double left = 0.0;
    double right = 0.0;
    if (isLeading) {
      left = mq.viewPadding.left > 20.0 ? 80.0 : 4.0;
    } else if (isTrailing) {
      right = mq.viewPadding.right > 20.0 ? 80.0 : 4.0;
    }
    return EdgeInsets.only(left: left, right: right);
  }

  DuoShellState copyWith({
    bool? isVerticalBarActive,
    String? verticalBarEdge,
    bool? isUnfolded,
    bool? isHalfFolded,
    String? hingeStatus,
    double? hingeAngleDegrees,
    double? sceneWidth,
    double? sceneHeight,
  }) {
    return DuoShellState(
      isVerticalBarActive: isVerticalBarActive ?? this.isVerticalBarActive,
      verticalBarEdge: verticalBarEdge ?? this.verticalBarEdge,
      isUnfolded: isUnfolded ?? this.isUnfolded,
      isHalfFolded: isHalfFolded ?? this.isHalfFolded,
      hingeStatus: hingeStatus ?? this.hingeStatus,
      hingeAngleDegrees: hingeAngleDegrees ?? this.hingeAngleDegrees,
      sceneWidth: sceneWidth ?? this.sceneWidth,
      sceneHeight: sceneHeight ?? this.sceneHeight,
    );
  }

  factory DuoShellState.fromMap(Map<dynamic, dynamic> map) {
    final edge = (map['verticalBarEdge'] ?? 'none').toString();
    final active = map['isVerticalBarActive'] == true && edge != 'none';
    final w = (map['width'] as num?)?.toDouble() ?? 0.0;
    final h = (map['height'] as num?)?.toDouble() ?? 0.0;
    final unfolded = map['isUnfolded'] == true || (active && w >= 620.0);
    final status = (map['hingeStatus'] ?? 'unknown').toString();
    final halfFolded =
        unfolded && (map['isHalfFolded'] == true || status == 'partiallyOpen');
    final angle = (map['hingeAngle'] as num?)?.toDouble();
    return DuoShellState(
      isVerticalBarActive: active,
      verticalBarEdge: edge,
      isUnfolded: unfolded,
      isHalfFolded: halfFolded,
      hingeStatus: status,
      hingeAngleDegrees: angle,
      sceneWidth: w,
      sceneHeight: h,
    );
  }
}

/// Action events emitted by the native iOS 27 Liquid Glass Right Vertical Bar.
@immutable
class DuoNativeCommand {
  final String action;
  final Map<String, dynamic> payload;

  const DuoNativeCommand(this.action, [this.payload = const {}]);
}

/// Bidirectional bridge between Flutter Riverpod workspace state and
/// iOS 27 `UITabBarController` + `UINavigationItem` Vertical Bar on iPhone duo.
class IosDuoShellService {
  IosDuoShellService._();
  static final IosDuoShellService instance = IosDuoShellService._();

  static const MethodChannel _channel =
      MethodChannel('ai.qiuyang.readerq/duo_shell');

  final ValueNotifier<DuoShellState> stateNotifier =
      ValueNotifier<DuoShellState>(const DuoShellState());

  final StreamController<DuoNativeCommand> _commandController =
      StreamController<DuoNativeCommand>.broadcast();

  Stream<DuoNativeCommand> get commands => _commandController.stream;

  bool _initialized = false;
  bool _lastMinimized = false;
  String _lastSyncedSignature = '';
  int _lastHandledDeepLinkSeq = 0;

  bool get isSupportedPlatform => !kIsWeb && Platform.isIOS;

  bool get isDeepLinkPlatform =>
      !kIsWeb && (Platform.isIOS || Platform.isAndroid);

  @visibleForTesting
  void debugEmitCommand(
    String action, [
    Map<String, dynamic> extra = const {},
  ]) {
    _dispatchIncomingCommandMap(<String, dynamic>{
      'action': action,
      ...extra,
    });
  }

  @visibleForTesting
  void debugSetState(DuoShellState state) {
    stateNotifier.value = state;
  }

  void _dispatchIncomingCommandMap(Map<String, dynamic> map) {
    final action = (map['action'] ?? '').toString();
    if (action.isEmpty) return;
    final seq = (map['seq'] as num?)?.toInt();
    if (seq != null && seq > 0) {
      unawaited(
        _channel.invokeMethod<void>('ackDeepLink', {'seq': seq}).catchError((_) {}),
      );
      if (seq <= _lastHandledDeepLinkSeq) {
        return;
      }
      _lastHandledDeepLinkSeq = seq;
    }
    _commandController.add(DuoNativeCommand(action, map));
  }

  Future<void> initialize() async {
    if (_initialized || !isDeepLinkPlatform) return;
    _initialized = true;

    _channel.setMethodCallHandler(_handleNativeCall);

    if (!isSupportedPlatform) return;

    try {
      final raw =
          await _channel.invokeMapMethod<dynamic, dynamic>('getInitialState');
      if (raw != null) {
        stateNotifier.value = DuoShellState.fromMap(raw);
      }
    } catch (_) {
      // Running in widget tests or non-duo iOS versions without channel host.
    }
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'onShellMetricsChanged':
        if (call.arguments is Map) {
          stateNotifier.value =
              DuoShellState.fromMap(call.arguments as Map<dynamic, dynamic>);
        }
        return null;
      case 'onNativeCommand':
        if (call.arguments is Map) {
          final map = Map<String, dynamic>.from(call.arguments as Map);
          _dispatchIncomingCommandMap(map);
        }
        return null;
      default:
        return null;
    }
  }

  /// Sync current workspace & reading state to native iOS 27 Right Vertical Bar.
  Future<void> syncWorkspaceState({
    required String navTab,
    required bool isReading,
    required bool isUnfolded,
    required String viewMode,
    required bool hasBlog,
    required bool isVideo,
    required String? inspectorTab,
    required bool leftPageCollapsed,
    required bool isTtsPlaying,
    required bool isSyncing,
    required bool isPickerMode,
    required bool isVideoFullscreen,
    required bool isMoreSheetOpen,
    bool isModalOpen = false,
    required bool canStepBack,
    required bool hapticsEnabled,
    required String themeId,
    required bool isDark,
    required int accentColorValue,
    required int backgroundColorValue,
  }) async {
    if (!isSupportedPlatform || !stateNotifier.value.isVerticalBarActive) {
      return;
    }
    final payload = <String, dynamic>{
      'navTab': navTab,
      'isReading': isReading,
      'isUnfolded': isUnfolded,
      'viewMode': viewMode,
      'hasBlog': hasBlog,
      'isVideo': isVideo,
      'inspectorTab': inspectorTab ?? '',
      'leftPageCollapsed': leftPageCollapsed,
      'isTtsPlaying': isTtsPlaying,
      'isSyncing': isSyncing,
      'isPickerMode': isPickerMode,
      'isVideoFullscreen': isVideoFullscreen,
      'isMoreSheetOpen': isMoreSheetOpen,
      'isModalOpen': isModalOpen,
      'canStepBack': canStepBack,
      'hapticsEnabled': hapticsEnabled,
      'themeId': themeId,
      'isDark': isDark,
      'accentColor': accentColorValue,
      'backgroundColor': backgroundColorValue,
    };
    final sig = payload.values.join('|');
    if (sig == _lastSyncedSignature) return;
    _lastSyncedSignature = sig;

    if ((!isReading && (inspectorTab == null || inspectorTab.isEmpty)) ||
        isUnfolded) {
      _lastMinimized = false;
    }

    try {
      await _channel.invokeMethod<void>('syncWorkspaceState', payload);
    } catch (_) {}
  }

  /// Triggers native Apple Taptic Engine (`UINotificationFeedbackGenerator` / `UIImpactFeedbackGenerator`)
  /// on iOS (`iPhone duo`, iPhone, iPad), falling back gracefully to Flutter `HapticFeedback`.
  Future<void> triggerNativeHaptic(String kind) async {
    if (!isSupportedPlatform) {
      await HapticFeedback.mediumImpact();
      return;
    }
    try {
      await _channel.invokeMethod<void>('triggerHaptic', {'kind': kind});
    } catch (_) {
      await HapticFeedback.mediumImpact();
    }
  }

  /// Trigger iOS 27 native Liquid Glass vertical tab bar minimize/restore on outer-screen scroll.
  Future<void> setTabBarMinimized(bool minimized) async {
    if (!isSupportedPlatform || !stateNotifier.value.isVerticalBarActive) {
      return;
    }
    if (stateNotifier.value.isUnfolded && minimized) {
      return; // Keep vertical bar always expanded on wide 951x669 inner screen.
    }
    if (_lastMinimized == minimized) return;
    _lastMinimized = minimized;
    try {
      await _channel.invokeMethod<void>(
        'setTabBarMinimized',
        {'minimized': minimized},
      );
    } catch (_) {}
  }

  /// Drains any cold-start `readerq://` deep-link URL queued by native host before Flutter booted,
  /// and marks the Dart workspace ready to receive live `onNativeCommand` deep links immediately.
  Future<void> consumePendingDeepLink() async {
    if (!isDeepLinkPlatform) return;
    try {
      final raw = await _channel
          .invokeMapMethod<dynamic, dynamic>('consumePendingDeepLink');
      if (raw != null) {
        final map = Map<String, dynamic>.from(raw);
        _dispatchIncomingCommandMap(map);
      }
    } catch (_) {}
  }
}

final duoShellStateProvider = Provider<DuoShellState>((ref) {
  final svc = IosDuoShellService.instance;
  svc.initialize();
  void listener() => ref.invalidateSelf();
  svc.stateNotifier.addListener(listener);
  ref.onDispose(() => svc.stateNotifier.removeListener(listener));
  return svc.stateNotifier.value;
});

/// Whether the 3 floating native vertical-bar buttons (+ system clock/signal) on iPhone duo
/// outer-screen reading / inspector pages are currently hidden in immersive mode.
/// Scroll down hides (`true`); tapping article body or edge reveal handle toggles visibility.
final duoOuterImmersiveChromeHiddenProvider =
    StateProvider<bool>((ref) => false);
