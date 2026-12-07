import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../services/reader_haptics.dart';
import '../../theme/reader_theme.dart';
import 'masterpiece_glass.dart';

/// White-line-free gallery split container with a subtle floating capsule resizer:
/// - Zero full-height `1px` border line and zero dark gutter strip — underlying Masterpiece
///   oil painting flows seamlessly between the two rounded frosted-glass cards.
/// - `1:1` zero-latency tracking while dragging, and smooth `240ms` spring transitions
///   when posture switches between `180°` flat (`36:64`) and `半折叠` (`50:50`) or on double-tap reset.
class GallerySplitStage extends StatefulWidget {
  final ReaderPalette palette;
  final Widget firstChild;
  final Widget secondChild;
  final double fixedExtent;
  final double minExtent;
  final double? collapseTriggerExtent;
  final VoidCallback? onCollapseRequested;
  final bool fixedOnRight;
  final double gutterWidth;
  final double topHitClearance;
  final double bottomHitClearance;
  final bool isHalfFolded;
  final ValueChanged<double>? onDragDelta;
  final VoidCallback? onDragEnd;
  final VoidCallback? onDoubleTapReset;
  final Key? handleKey;
  final bool showFloatingCapsule;
  final bool hideCapsuleUntilHover;
  final bool showVerticalHairline;
  final bool paintFirstAboveSecond;
  final Widget Function(double resolvedExtent)? backdropBuilder;

  const GallerySplitStage({
    super.key,
    required this.palette,
    required this.firstChild,
    required this.secondChild,
    required this.fixedExtent,
    this.minExtent = 120.0,
    this.collapseTriggerExtent,
    this.onCollapseRequested,
    this.fixedOnRight = false,
    this.gutterWidth = 10.0,
    this.topHitClearance = 56.0,
    this.bottomHitClearance = 20.0,
    this.isHalfFolded = false,
    this.onDragDelta,
    this.onDragEnd,
    this.onDoubleTapReset,
    this.handleKey,
    this.showFloatingCapsule = true,
    this.hideCapsuleUntilHover = false,
    this.showVerticalHairline = false,
    this.paintFirstAboveSecond = false,
    this.backdropBuilder,
  });

  @override
  State<GallerySplitStage> createState() => _GallerySplitStageState();
}

class _GallerySplitStageState extends State<GallerySplitStage> {
  bool _isDragging = false;
  bool _isHovered = false;
  bool _animateTransition = false;
  double _accumulatedTickDistance = 0.0;
  double _virtualDragExtent = 0.0;
  double? _lastGlobalDragX;

  @override
  void didUpdateWidget(covariant GallerySplitStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isHalfFolded != widget.isHalfFolded ||
        oldWidget.fixedOnRight != widget.fixedOnRight) {
      _animateTransition = true;
    }
  }

  void _handleDragStart(DragStartDetails details) {
    if (widget.onDragDelta == null) return;
    _accumulatedTickDistance = 0.0;
    _virtualDragExtent = widget.fixedExtent;
    _lastGlobalDragX = details.globalPosition.dx;
    setState(() {
      _isDragging = true;
      _animateTransition = false;
    });
    ReaderHaptics.selectionTick();
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    final cb = widget.onDragDelta;
    if (cb == null) return;
    final currentGlobalX = details.globalPosition.dx;
    final prevGlobalX = _lastGlobalDragX ?? currentGlobalX;
    _lastGlobalDragX = currentGlobalX;
    final dx = currentGlobalX - prevGlobalX;
    if (dx == 0) return;
    if (_animateTransition) {
      _animateTransition = false;
    }

    // Detect intentional pull-past-minimum (slow drag OR single fast swipe) to auto-collapse!
    final signedDeltaTowardExpand = widget.fixedOnRight ? -dx : dx;
    _virtualDragExtent += signedDeltaTowardExpand;
    final collapseCb = widget.onCollapseRequested;
    final triggerW = widget.collapseTriggerExtent;
    if (collapseCb != null &&
        triggerW != null &&
        signedDeltaTowardExpand < 0 &&
        _virtualDragExtent <= triggerW - 38.0) {
      _lastGlobalDragX = null;
      setState(() => _isDragging = false);
      ReaderHaptics.mediumConfirm();
      collapseCb();
      return;
    }

    _accumulatedTickDistance += dx.abs();
    if (_accumulatedTickDistance >= 44.0) {
      _accumulatedTickDistance = 0.0;
      ReaderHaptics.selectionTick();
    }
    cb(dx);
  }

  void _handleDragEnd([DragEndDetails? _]) {
    _lastGlobalDragX = null;
    if (!_isDragging) return;
    setState(() => _isDragging = false);
    widget.onDragEnd?.call();
  }

  void _handleDragCancel() {
    _lastGlobalDragX = null;
    if (!_isDragging) return;
    setState(() => _isDragging = false);
    widget.onDragEnd?.call();
  }

  void _handleDoubleTap() {
    final reset = widget.onDoubleTapReset;
    if (reset == null) return;
    setState(() => _animateTransition = true);
    ReaderHaptics.mediumConfirm();
    reset();
  }

  @override
  Widget build(BuildContext context) {
    final glassActive = MasterpieceGlassScope.isActive(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final totalW = constraints.maxWidth;
        final totalH = constraints.maxHeight;
        final safeMin = widget.minExtent.clamp(96.0, totalW);
        final safeMaxFixed =
            (totalW - widget.gutterWidth - 120.0).clamp(safeMin, totalW);
        final targetExtent = widget.fixedExtent.clamp(safeMin, safeMaxFixed);

        return TweenAnimationBuilder<double>(
          tween: Tween<double>(end: targetExtent),
          duration: (_animateTransition && !_isDragging)
              ? const Duration(milliseconds: 240)
              : Duration.zero,
          curve: Curves.easeOutCubic,
          builder: (context, animatedExtent, _) {
            final resolvedExtent =
                animatedExtent.clamp(safeMin, safeMaxFixed);
            final gutterCenterX = widget.fixedOnRight
                ? (totalW - resolvedExtent - widget.gutterWidth * 0.5)
                : (resolvedExtent + widget.gutterWidth * 0.5);

            const hitZoneWidth = 32.0;
            final hitLeft = (gutterCenterX - hitZoneWidth * 0.5)
                .clamp(0.0, (totalW - hitZoneWidth).clamp(0.0, totalW));
            final safeTop = widget.topHitClearance.clamp(
              0.0,
              (totalH * 0.35).clamp(0.0, totalH),
            );
            final safeBottom = widget.bottomHitClearance.clamp(
              0.0,
              (totalH * 0.25).clamp(0.0, totalH),
            );

            return Stack(
              fit: StackFit.expand,
              children: [
                if (widget.backdropBuilder != null)
                  Positioned.fill(
                    child: widget.backdropBuilder!(resolvedExtent),
                  ),
                if (widget.paintFirstAboveSecond && !widget.fixedOnRight) ...[
                  Positioned(
                    left: resolvedExtent + widget.gutterWidth,
                    right: 0,
                    top: 0,
                    bottom: 0,
                    child: widget.secondChild,
                  ),
                  Positioned(
                    left: 0,
                    width: resolvedExtent,
                    top: 0,
                    bottom: 0,
                    child: widget.firstChild,
                  ),
                ] else
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: widget.fixedOnRight
                        ? [
                            Expanded(child: widget.firstChild),
                            if (widget.gutterWidth > 0)
                              SizedBox(width: widget.gutterWidth),
                            SizedBox(
                              width: resolvedExtent,
                              child: widget.secondChild,
                            ),
                          ]
                        : [
                            SizedBox(
                              width: resolvedExtent,
                              child: widget.showVerticalHairline
                                  ? Stack(
                                      fit: StackFit.expand,
                                      children: [
                                        widget.firstChild,
                                        // Subtle Apple Mail / Things 3 edge depth shadow along the seam
                                        Positioned(
                                          top: 0,
                                          bottom: 0,
                                          right: 0,
                                          width: 7,
                                          child: IgnorePointer(
                                            child: DecoratedBox(
                                              decoration: BoxDecoration(
                                                gradient: LinearGradient(
                                                  begin: Alignment.centerLeft,
                                                  end: Alignment.centerRight,
                                                  colors: [
                                                    Colors.transparent,
                                                    Colors.black.withValues(
                                                      alpha: widget
                                                              .palette.isDark
                                                          ? 0.20
                                                          : 0.048,
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    )
                                  : widget.firstChild,
                            ),
                            if (widget.gutterWidth > 0)
                              SizedBox(
                                width: widget.gutterWidth,
                                child: widget.showVerticalHairline
                                    ? ColoredBox(
                                        color: Color.alphaBlend(
                                          widget.palette.textPrimary.withValues(
                                            alpha: widget.palette.isDark
                                                ? 0.16
                                                : 0.12,
                                          ),
                                          widget.palette.border,
                                        ),
                                      )
                                    : null,
                              ),
                            Expanded(child: widget.secondChild),
                          ],
                  ),
                if (widget.onDragDelta != null)
                  Positioned(
                    left: hitLeft,
                    width: hitZoneWidth,
                    top: safeTop,
                    bottom: safeBottom,
                    child: MouseRegion(
                      cursor: SystemMouseCursors.resizeColumn,
                      onEnter: (_) => setState(() => _isHovered = true),
                      onExit: (_) => setState(() => _isHovered = false),
                      child: GestureDetector(
                        key: widget.handleKey,
                        behavior: HitTestBehavior.translucent,
                        dragStartBehavior: DragStartBehavior.down,
                        onHorizontalDragStart: _handleDragStart,
                        onHorizontalDragUpdate: _handleDragUpdate,
                        onHorizontalDragEnd: _handleDragEnd,
                        onHorizontalDragCancel: _handleDragCancel,
                        child: Center(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onDoubleTap: widget.onDoubleTapReset != null
                                ? _handleDoubleTap
                                : null,
                            child: SizedBox(
                              width: 28,
                              height: 88,
                              child: Center(
                                child: widget.showFloatingCapsule
                                    ? AnimatedOpacity(
                                        opacity: (!widget.hideCapsuleUntilHover ||
                                                _isDragging ||
                                                _isHovered)
                                            ? 1.0
                                            : 0.0,
                                        duration:
                                            const Duration(milliseconds: 160),
                                        child: _FloatingSplitCapsulePill(
                                          palette: widget.palette,
                                          glassActive: glassActive,
                                          active: _isDragging || _isHovered,
                                          isHalfFolded: widget.isHalfFolded,
                                        ),
                                      )
                                    : const SizedBox.shrink(),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }
}

/// Standalone subtle resizer strip for multi-column desktop inspector bars when needed.
class PaneSplitCapsuleDivider extends StatefulWidget {
  final ReaderPalette palette;
  final ValueChanged<double> onDragDelta;
  final VoidCallback? onDragEnd;
  final VoidCallback? onDoubleTapReset;
  final double width;

  const PaneSplitCapsuleDivider({
    super.key,
    required this.palette,
    required this.onDragDelta,
    this.onDragEnd,
    this.onDoubleTapReset,
    this.width = 10.0,
  });

  @override
  State<PaneSplitCapsuleDivider> createState() =>
      _PaneSplitCapsuleDividerState();
}

class _PaneSplitCapsuleDividerState extends State<PaneSplitCapsuleDivider> {
  bool _isDragging = false;
  bool _isHovered = false;
  double? _lastGlobalDragX;

  @override
  Widget build(BuildContext context) {
    final glassActive = MasterpieceGlassScope.isActive(context);
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      onEnter: (_) => setState(() => _isHovered = true),
      onExit: (_) => setState(() => _isHovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onHorizontalDragStart: (d) {
          _lastGlobalDragX = d.globalPosition.dx;
          setState(() => _isDragging = true);
        },
        onHorizontalDragUpdate: (d) {
          final cur = d.globalPosition.dx;
          final prev = _lastGlobalDragX ?? cur;
          _lastGlobalDragX = cur;
          final dx = cur - prev;
          if (dx != 0) {
            widget.onDragDelta(dx);
          }
        },
        onHorizontalDragEnd: (_) {
          _lastGlobalDragX = null;
          setState(() => _isDragging = false);
          widget.onDragEnd?.call();
        },
        onHorizontalDragCancel: () {
          _lastGlobalDragX = null;
          setState(() => _isDragging = false);
          widget.onDragEnd?.call();
        },
        onDoubleTap: widget.onDoubleTapReset,
        child: SizedBox(
          width: widget.width,
          child: Center(
            child: _FloatingSplitCapsulePill(
              palette: widget.palette,
              glassActive: glassActive,
              active: _isDragging || _isHovered,
              isHalfFolded: false,
            ),
          ),
        ),
      ),
    );
  }
}

class _FloatingSplitCapsulePill extends StatelessWidget {
  final ReaderPalette palette;
  final bool glassActive;
  final bool active;
  final bool isHalfFolded;

  const _FloatingSplitCapsulePill({
    required this.palette,
    required this.glassActive,
    required this.active,
    required this.isHalfFolded,
  });

  @override
  Widget build(BuildContext context) {
    final pillWidth = active ? 6.0 : 4.5;
    final pillHeight = active ? 56.0 : (isHalfFolded ? 46.0 : 38.0);

    final Color fillColor;
    if (active) {
      fillColor = palette.accent;
    } else if (isHalfFolded) {
      fillColor = palette.accent.withValues(alpha: 0.72);
    } else if (glassActive) {
      fillColor = palette.isDark
          ? Colors.white.withValues(alpha: 0.30)
          : Colors.white.withValues(alpha: 0.64);
    } else {
      fillColor = palette.textMuted.withValues(alpha: 0.34);
    }

    return AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOutCubic,
      width: pillWidth,
      height: pillHeight,
      decoration: BoxDecoration(
        color: fillColor,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          width: 0.6,
          color: active
              ? Colors.white.withValues(alpha: 0.55)
              : (palette.isDark
                  ? Colors.white.withValues(alpha: 0.16)
                  : Colors.black.withValues(alpha: 0.08)),
        ),
        boxShadow: [
          BoxShadow(
            color: active
                ? palette.accent.withValues(alpha: 0.35)
                : Colors.black.withValues(alpha: glassActive ? 0.16 : 0.06),
            blurRadius: active ? 10 : 5,
            offset: const Offset(0, 1),
          ),
        ],
      ),
    );
  }
}
