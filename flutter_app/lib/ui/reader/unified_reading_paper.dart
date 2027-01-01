import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../services/ios_duo_shell_service.dart';
import '../../theme/reader_theme.dart';
import '../common/masterpiece_glass.dart';

/// Shared vertical layout metrics synchronizing the left reading companion header
/// (`探索` / `文库` / `订阅`) and the right `NativeReadingPane` sticky toolbar inside
/// ONE unified rounded frosted-glass reading canvas so both headers share the exact
/// same top band and continuous horizontal hairline divider.
class DockedReadingHeaderMetrics {
  final bool isDesktopWindow;
  final double sheetTop;
  final double sheetBottom;
  final double sheetLeft;
  final double sheetRight;
  final double sheetRadius;
  final double toolbarTopPad;
  final double toolbarBottomPad;
  final double toolbarContentHeight;
  final double progressHairlineHeight;

  const DockedReadingHeaderMetrics({
    required this.isDesktopWindow,
    required this.sheetTop,
    required this.sheetBottom,
    required this.sheetLeft,
    required this.sheetRight,
    required this.sheetRadius,
    required this.toolbarTopPad,
    required this.toolbarBottomPad,
    required this.toolbarContentHeight,
    required this.progressHairlineHeight,
  });

  /// Total height of the top bar (toolbar padding + 34px controls).
  double get headerHeight =>
      toolbarTopPad + toolbarContentHeight + toolbarBottomPad;

  /// Y coordinate where the top bar ends (matches the bottom of the toolbar).
  double get headerBottomY => sheetTop + headerHeight;

  /// Y coordinate where both the left article list viewport and right reading body begin.
  double get contentStartY => headerBottomY + progressHairlineHeight;

  static DockedReadingHeaderMetrics compute({
    required MediaQueryData mq,
    required DuoShellState duoState,
    bool hasRightPane = false,
  }) {
    final screenW = mq.size.width;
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
    return DockedReadingHeaderMetrics(
      isDesktopWindow: isDesktopWindow,
      sheetTop: isDesktopWindow ? 8.0 : 0.0,
      sheetBottom: isDesktopWindow ? 10.0 : 0.0,
      sheetLeft: isDesktopWindow ? 8.0 : 0.0,
      sheetRight: isDesktopWindow ? (hasRightPane ? 0.0 : 8.0) : 0.0,
      sheetRadius: isDesktopWindow ? 18.0 : 0.0,
      toolbarTopPad: topPad,
      toolbarBottomPad: 8.0,
      toolbarContentHeight: 34.0,
      progressHairlineHeight: 2.0,
    );
  }
}

/// Inherited scope indicating that the left companion list and right reading pane
/// are hosted inside ONE unified Superhuman-style continuous frosted-glass sheet.
class DockedReadingPaperScope extends InheritedWidget {
  final DockedReadingHeaderMetrics metrics;

  const DockedReadingPaperScope({
    super.key,
    required this.metrics,
    required super.child,
  });

  static DockedReadingPaperScope? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<DockedReadingPaperScope>();
  }

  @override
  bool updateShouldNotify(covariant DockedReadingPaperScope oldWidget) {
    return metrics.sheetTop != oldWidget.metrics.sheetTop ||
        metrics.sheetBottom != oldWidget.metrics.sheetBottom ||
        metrics.sheetRight != oldWidget.metrics.sheetRight ||
        metrics.headerHeight != oldWidget.metrics.headerHeight ||
        metrics.sheetRadius != oldWidget.metrics.sheetRadius;
  }

  /// Subtle 4.5% deeper tonal tint for the left article list column inside
  /// `UnifiedTwoPaneReadingSheet`, creating unmistakable separation from the
  /// brighter right reading paper across all 4 themes (`light` / `sepia` / `dark` / `zen`).
  static Color leftListSecondaryTint(ReaderPalette palette) {
    return palette.isDark
        ? Colors.black.withValues(alpha: 0.22)
        : palette.textPrimary.withValues(alpha: 0.045);
  }
}

/// Single continuous rounded frosted-glass / solid-paper workspace sheet wrapping
/// BOTH the docked left companion list and the right reading pane, divided internally
/// only by a whisper-thin `1px` vertical hairline (Superhuman / modern macOS Mail style).
class UnifiedTwoPaneReadingSheet extends StatelessWidget {
  final ReaderPalette palette;
  final DockedReadingHeaderMetrics metrics;
  final bool forceOpaqueInterior;
  final Widget child;

  const UnifiedTwoPaneReadingSheet({
    super.key,
    required this.palette,
    required this.metrics,
    this.forceOpaqueInterior = false,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final scope = MasterpieceGlassScope.of(context);
    final radius = BorderRadius.circular(metrics.sheetRadius);
    final margin = EdgeInsets.fromLTRB(
      metrics.sheetLeft,
      metrics.sheetTop,
      metrics.sheetRight,
      metrics.sheetBottom,
    );
    final paperFill = (scope.enabled && !forceOpaqueInterior)
        ? palette.glassFill(scope.readerGlassOpacity)
        : palette.background;

    final borderCol = scope.enabled
        ? palette.glassRimBorder
        : palette.border.withValues(alpha: 0.85);

    final shadows = scope.enabled
        ? <BoxShadow>[
            BoxShadow(
              color: Colors.black
                  .withValues(alpha: palette.isDark ? 0.28 : 0.10),
              blurRadius: 22,
              offset: const Offset(0, 6),
            ),
          ]
        : const <BoxShadow>[];

    Widget surface = DecoratedBox(
      decoration: BoxDecoration(
        color: paperFill,
        borderRadius: radius,
      ),
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: radius,
          border: Border.all(color: borderCol, width: 1.0),
        ),
        child: child,
      ),
    );

    if (scope.enabled && !forceOpaqueInterior) {
      surface = BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 28.0, sigmaY: 28.0),
        child: surface,
      );
    }

    return Padding(
      padding: margin,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          boxShadow: shadows,
        ),
        child: ClipRRect(
          borderRadius: radius,
          child: surface,
        ),
      ),
    );
  }
}

/// Shared flat left companion header bar living seamlessly inside `UnifiedTwoPaneReadingSheet`,
/// strictly aligned to `metrics.headerHeight` (`50px`) and followed by a crisp horizontal
/// hairline divider that meets the right reading toolbar's divider at the exact same Y pixel.
class DockedReadingCompanionHeaderShell extends StatelessWidget {
  final ReaderPalette palette;
  final DockedReadingHeaderMetrics metrics;
  final Widget child;
  final Key? barKey;

  const DockedReadingCompanionHeaderShell({
    super.key,
    required this.palette,
    required this.metrics,
    required this.child,
    this.barKey,
  });

  @override
  Widget build(BuildContext context) {
    final glassActive = MasterpieceGlassScope.isActive(context);
    final inUnifiedSheet = DockedReadingPaperScope.maybeOf(context) != null;

    if (inUnifiedSheet) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            key: barKey,
            height: metrics.headerHeight,
            color: glassActive
                ? palette.surface
                    .withValues(alpha: palette.isDark ? 0.16 : 0.24)
                : Colors.transparent,
            padding: EdgeInsets.fromLTRB(
              14,
              math.max(0.0, metrics.toolbarTopPad - 8.0),
              10,
              0,
            ),
            alignment: Alignment.centerLeft,
            child: child,
          ),
          Divider(
            height: metrics.progressHairlineHeight,
            thickness: 1,
            color: palette.isDark
                ? palette.border
                : Color.alphaBlend(
                    palette.textPrimary.withValues(alpha: 0.07),
                    palette.border,
                  ),
          ),
        ],
      );
    }

    // Fallback when rendered outside unified sheet (e.g. standalone compact pane)
    return Padding(
      padding: EdgeInsets.fromLTRB(
        10,
        metrics.sheetTop,
        10,
        metrics.progressHairlineHeight,
      ),
      child: SizedBox(
        key: barKey,
        height: metrics.headerHeight,
        child: Align(
          alignment: Alignment.centerLeft,
          child: child,
        ),
      ),
    );
  }
}
