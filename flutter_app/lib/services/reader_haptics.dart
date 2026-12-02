import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'ios_duo_shell_service.dart';

/// Unified 3-tier linear motor haptic engine across `iPhone duo` (`iPhone19,4`),
/// regular iOS (`UISelectionFeedbackGenerator` / `UIImpactFeedbackGenerator` /
/// `UINotificationFeedbackGenerator`) and Android (`HapticFeedback`):
/// - Tier 1 (`selectionTick`): Crisp `48ms`-throttled micro-ratchet tick while dragging
///   text selection handles, locking 1st-step picker block, tapping highlight color dots,
///   stepping font size `A-/A+`, or switching reading themes.
/// - Tier 2 (`lightTap`): Clean light tap for vertical-bar actions, 2-column More grid
///   cards, mobile capsule navigation tabs, and view-mode switches.
/// - Tier 3 (`mediumConfirm` / `confirmSuccess`): Authoritative tactile confirmation
///   when archiving/triaging an article, undoing archive, or saving a highlight/image note.
class ReaderHaptics {
  ReaderHaptics._();

  static bool enabled = true;

  @visibleForTesting
  static bool debugForceMobileInTests = false;

  static int _lastSelectionTickMs = 0;

  static bool get _shouldVibrate {
    if (!enabled || kIsWeb) return false;
    if (debugForceMobileInTests) return true;
    return Platform.isIOS || Platform.isAndroid;
  }

  /// Tier 1: Micro-ratchet tick (`48ms` anti-buzz throttle so continuous drag never numbs fingers).
  static void selectionTick({bool bypassThrottle = false}) {
    if (!_shouldVibrate) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (!bypassThrottle && nowMs - _lastSelectionTickMs < 48) {
      return;
    }
    _lastSelectionTickMs = nowMs;
    unawaited(HapticFeedback.selectionClick());
  }

  /// Tier 2: Crisp light impact tap for UI chrome, grid cards & tab switches.
  static void lightTap() {
    if (!_shouldVibrate) return;
    unawaited(HapticFeedback.lightImpact());
  }

  /// Tier 3a: Medium confirmation impact (e.g. moving to Later / Inbox).
  static void mediumConfirm() {
    if (!_shouldVibrate) return;
    unawaited(HapticFeedback.mediumImpact());
  }

  /// Tier 3b: Success confirmation (`UINotificationFeedbackGenerator(.success)` on iOS,
  /// `mediumImpact` on Android) for Archive, Undo Archive & Highlight Save!
  static void confirmSuccess() {
    if (!_shouldVibrate) return;
    if (!kIsWeb && Platform.isIOS) {
      unawaited(IosDuoShellService.instance.triggerNativeHaptic('success'));
    } else {
      unawaited(HapticFeedback.mediumImpact());
    }
  }
}
