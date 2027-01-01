import 'dart:io';
import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/reader_models.dart';
import '../../services/ios_duo_shell_service.dart';
import '../../state/app_providers.dart';
import '../../theme/reader_theme.dart';

/// Shared home feed corner radius tokens so cards and pills stay visually unified.
const double kHomeCardCornerRadius = 18.0;
const double kHomePillCornerRadius = 999.0;

/// Metadata for a curated public-domain world masterpiece or user-imported artwork.
class MasterpieceArtwork {
  final String id;
  final String title;
  final String artist;
  final String year;
  final String museumNote;
  final String? assetPath;
  final String? customFilePath;
  final Alignment focalAlignment;

  const MasterpieceArtwork({
    required this.id,
    required this.title,
    required this.artist,
    required this.year,
    required this.museumNote,
    this.assetPath,
    this.customFilePath,
    this.focalAlignment = Alignment.center,
  });

  bool get isCustomFile =>
      customFilePath != null && customFilePath!.trim().isNotEmpty;
}

/// Curated public-domain museum masterpieces bundled inside `assets/masterpieces/`.
class MasterpieceGalleryCatalog {
  static const List<MasterpieceArtwork> builtInArtworks = [
    MasterpieceArtwork(
      id: 'vermeer_pearl',
      title: '戴珍珠耳环的少女',
      artist: '约翰内斯·维米尔',
      year: '约 1665 年',
      museumNote: '少女回头的一瞬间，嘴唇微张。维米尔没有画出她是谁，那颗珍珠也只用了几笔高光。',
      assetPath: 'assets/masterpieces/vermeer_pearl.jpg',
      focalAlignment: Alignment(0.06, -0.34),
    ),
    MasterpieceArtwork(
      id: 'monet_waterlilies',
      title: '睡莲',
      artist: '克劳德·莫奈',
      year: '1906 年',
      museumNote: '吉维尼花园池塘上的光影涟漪，水天交融之处只余静谧的呼吸与流动的色彩。',
      assetPath: 'assets/masterpieces/monet_waterlilies.jpg',
      focalAlignment: Alignment(0.0, -0.08),
    ),
    MasterpieceArtwork(
      id: 'vangogh_starrynight',
      title: '星月夜',
      artist: '文森特·梵高',
      year: '1889 年',
      museumNote: '深蓝夜幕中旋转的星云与沉睡的小镇，炽热的笔触将孤独化作永恒的诗行。',
      assetPath: 'assets/masterpieces/vangogh_starrynight.jpg',
      focalAlignment: Alignment(0.0, -0.22),
    ),
    MasterpieceArtwork(
      id: 'hokusai_wave',
      title: '神奈川冲浪里',
      artist: '葛饰北斋',
      year: '约 1831 年',
      museumNote: '惊涛骇浪如白雪鹰爪般腾空而起，远方富士山静默不语，动静之间尽显禅机。',
      assetPath: 'assets/masterpieces/hokusai_wave.jpg',
      focalAlignment: Alignment(-0.14, -0.18),
    ),
    MasterpieceArtwork(
      id: 'friedrich_wanderer',
      title: '雾海上的旅人',
      artist: '卡斯帕·弗里德里希',
      year: '约 1818 年',
      museumNote: '伫立于群峰之巅俯瞰翻涌云海，万籁俱寂的荒野正是思想独自远行的起点。',
      assetPath: 'assets/masterpieces/friedrich_wanderer.jpg',
      focalAlignment: Alignment(0.0, -0.28),
    ),
    MasterpieceArtwork(
      id: 'monet_sunrise',
      title: '印象·日出',
      artist: '克劳德·莫奈',
      year: '1872 年',
      museumNote: '晨雾笼罩的勒阿弗尔港口，一轮暖橙旭日刺破薄霭，在水面洒下颤动的碎金。',
      assetPath: 'assets/masterpieces/monet_sunrise.jpg',
      focalAlignment: Alignment(0.06, -0.12),
    ),
    MasterpieceArtwork(
      id: 'vermeer_milkmaid',
      title: '倒牛奶的女仆',
      artist: '约翰内斯·维米尔',
      year: '约 1658 年',
      museumNote: '晨光自左侧窗棂静静倾泻，将日常劳作的一瞬凝练为庄严温润的静物诗。',
      assetPath: 'assets/masterpieces/vermeer_milkmaid.jpg',
      focalAlignment: Alignment(-0.08, -0.26),
    ),
    MasterpieceArtwork(
      id: 'seurat_grandejatte',
      title: '大碗岛的星期天下午',
      artist: '乔治·修拉',
      year: '1884 年',
      museumNote: '无数纯净色点在阳光草坪上交织共振，将塞纳河畔的午后凝固成古典秩序的永恒。',
      assetPath: 'assets/masterpieces/seurat_grandejatte.jpg',
      focalAlignment: Alignment(0.05, -0.12),
    ),
  ];

  static MasterpieceArtwork byId(String id) {
    for (final art in builtInArtworks) {
      if (art.id == id) return art;
    }
    return builtInArtworks.first;
  }

  /// Deterministic daily rotation anchored so 2026-11-30 starts at index 0 (`vermeer_pearl`).
  static MasterpieceArtwork dailyArtwork([DateTime? now]) {
    final today = now ?? DateTime.now();
    final localMidnight = DateTime(today.year, today.month, today.day);
    final anchor = DateTime(2026, 11, 30);
    final diffDays = localMidnight.difference(anchor).inDays;
    final len = builtInArtworks.length;
    final idx = ((diffDays % len) + len) % len;
    return builtInArtworks[idx];
  }

  static MasterpieceArtwork resolveActiveArtwork(
    AppSettings settings, {
    DateTime? now,
  }) {
    if (settings.wallpaperMode == 'custom') {
      final path = settings.wallpaperCustomPath?.trim();
      if (path != null && path.isNotEmpty && !kIsWeb && File(path).existsSync()) {
        return MasterpieceArtwork(
          id: 'custom_local',
          title: '自定义典藏画作',
          artist: '个人私人画廊',
          year: '本地甄选',
          museumNote: '静心慢读，在属于你的艺术视界中与思想重逢。',
          customFilePath: path,
        );
      }
    }
    if (settings.wallpaperMode == 'fixed') {
      return byId(settings.wallpaperId);
    }
    return dailyArtwork(now);
  }

  static String nextArtworkId(String currentId) {
    final idx = builtInArtworks.indexWhere((a) => a.id == currentId);
    if (idx < 0) return builtInArtworks[1 % builtInArtworks.length].id;
    return builtInArtworks[(idx + 1) % builtInArtworks.length].id;
  }
}

/// Ambient scope telling descendant browse views (`Home`, `Library/Search`, `Settings`, `Zen`, `Review`, Dialogs)
/// whether they are floating over a live Masterpiece Wallpaper or resting on solid reading paper.
class MasterpieceGlassScope extends InheritedWidget {
  final bool enabled;
  final double glassOpacity;
  final double readerGlassOpacity;
  final MasterpieceArtwork? artwork;
  final String wallpaperMode;

  const MasterpieceGlassScope({
    super.key,
    required this.enabled,
    required this.glassOpacity,
    this.readerGlassOpacity = 0.85,
    this.artwork,
    this.wallpaperMode = 'daily',
    required super.child,
  });

  static const MasterpieceGlassScope _disabledFallback = MasterpieceGlassScope(
    enabled: false,
    glassOpacity: 0.82,
    readerGlassOpacity: 0.85,
    child: SizedBox.shrink(),
  );

  static MasterpieceGlassScope of(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<MasterpieceGlassScope>() ??
        _disabledFallback;
  }

  static bool isActive(BuildContext context) => of(context).enabled;

  @override
  bool updateShouldNotify(MasterpieceGlassScope oldWidget) {
    return enabled != oldWidget.enabled ||
        glassOpacity != oldWidget.glassOpacity ||
        readerGlassOpacity != oldWidget.readerGlassOpacity ||
        artwork?.id != oldWidget.artwork?.id ||
        artwork?.customFilePath != oldWidget.artwork?.customFilePath ||
        wallpaperMode != oldWidget.wallpaperMode;
  }
}

/// Full-bleed edge-to-edge Masterpiece Canvas (extends beneath iOS 27 Liquid Glass Vertical Bar!).
/// Wrapped in `RepaintBoundary` so 120Hz foreground scrolling never re-rasterizes the oil painting.
class MasterpieceStageBackground extends StatelessWidget {
  final MasterpieceArtwork artwork;
  final ReaderPalette palette;

  const MasterpieceStageBackground({
    super.key,
    required this.artwork,
    required this.palette,
  });

  @override
  Widget build(BuildContext context) {
    final keyStr = artwork.isCustomFile
        ? 'file::${artwork.customFilePath}'
        : 'asset::${artwork.id}';

    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(color: const Color(0xFF141210)),
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 520),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            child: SizedBox.expand(
              key: ValueKey<String>(keyStr),
              child: _buildArtworkImage(),
            ),
          ),
          // Subtle museum optical vignette: preserves 100% brushstroke sharpness while taming glare
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: const [0.0, 0.35, 0.72, 1.0],
                  colors: palette.isDark
                      ? [
                          Colors.black.withValues(alpha: 0.36),
                          Colors.black.withValues(alpha: 0.24),
                          Colors.black.withValues(alpha: 0.34),
                          Colors.black.withValues(alpha: 0.52),
                        ]
                      : [
                          Colors.black.withValues(alpha: 0.16),
                          Colors.black.withValues(alpha: 0.04),
                          Colors.black.withValues(alpha: 0.10),
                          Colors.black.withValues(alpha: 0.24),
                        ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildArtworkImage() {
    if (artwork.isCustomFile && !kIsWeb) {
      return Image.file(
        File(artwork.customFilePath!),
        fit: BoxFit.cover,
        alignment: artwork.focalAlignment,
        filterQuality: FilterQuality.medium,
        gaplessPlayback: true,
        errorBuilder: (_, __, ___) => _fallbackAsset(),
      );
    }
    return _fallbackAsset();
  }

  Widget _fallbackAsset() {
    final path =
        artwork.assetPath ?? MasterpieceGalleryCatalog.builtInArtworks.first.assetPath!;
    return Image.asset(
      path,
      fit: BoxFit.cover,
      alignment: artwork.focalAlignment,
      filterQuality: FilterQuality.medium,
      gaplessPlayback: true,
    );
  }
}

/// High-contrast optical frosted-glass container (`BackdropFilter` + adaptive theme tint + specular rim).
/// Automatically falls back to zero-blur standard surface when `MasterpieceGlassScope.enabled == false`.
class FrostedGlassSurface extends StatelessWidget {
  final ReaderPalette palette;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final double blurSigma;
  final double opacityBoost;
  final bool isSelected;
  final bool useElevatedTint;
  final Color? customFillColor;
  final Color? customBorderColor;
  final double? borderWidth;
  final bool showShadow;
  final Widget child;

  const FrostedGlassSurface({
    super.key,
    required this.palette,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(14)),
    this.padding,
    this.margin,
    this.blurSigma = 22.0,
    this.opacityBoost = 0.0,
    this.isSelected = false,
    this.useElevatedTint = false,
    this.customFillColor,
    this.customBorderColor,
    this.borderWidth,
    this.showShadow = true,
  });

  @override
  Widget build(BuildContext context) {
    final scope = MasterpieceGlassScope.of(context);
    if (!scope.enabled) {
      final fallbackFill = customFillColor ??
          (isSelected
              ? palette.cardSelectedBg
              : (useElevatedTint ? palette.surfaceElevated : palette.surface));
      final fallbackBorder =
          customBorderColor ?? (isSelected ? palette.accent : palette.border);
      return Container(
        margin: margin,
        padding: padding,
        decoration: BoxDecoration(
          color: fallbackFill,
          borderRadius: borderRadius,
          border: Border.all(
            color: fallbackBorder,
            width: borderWidth ?? (isSelected ? 1.5 : 1.0),
          ),
        ),
        child: child,
      );
    }

    final baseOp = scope.glassOpacity;
    final fill = customFillColor ??
        (isSelected
            ? palette.glassSelectedFill(baseOp)
            : (useElevatedTint
                ? palette.glassElevatedFill(baseOp + opacityBoost)
                : palette.glassFill(baseOp, boost: opacityBoost)));
    final rim = customBorderColor ??
        (isSelected ? palette.accent : palette.glassRimBorder);
    final bWidth = borderWidth ?? (isSelected ? 1.6 : 0.9);

    return Container(
      margin: margin,
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: showShadow
            ? [
                BoxShadow(
                  color: Colors.black.withValues(
                    alpha: palette.isDark ? 0.26 : 0.09,
                  ),
                  blurRadius: 18,
                  offset: const Offset(0, 6),
                ),
              ]
            : null,
      ),
      child: ClipRRect(
        borderRadius: borderRadius,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
          child: Container(
            padding: padding,
            decoration: BoxDecoration(
              color: fill,
              borderRadius: borderRadius,
              border: Border.all(color: rim, width: bWidth),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// Floating rounded optical frosted-glass paper scroll (`sigma=28`, specular `glassRimBorder`,
/// subtle museum shadow) for `原文精读`, `AI 深度博客`, and `AI 导师 / 划线笔记 / 文章信息` panels.
/// Keeps `RepaintBoundary` strictly INSIDE `BackdropFilter` so 120Hz scrolling never re-blurs
/// the underlying full-screen World Masterpiece oil painting while preserving full backdrop sampling!
class FrostedReadingScrollSheet extends StatelessWidget {
  final ReaderPalette palette;
  final EdgeInsetsGeometry margin;
  final BorderRadius borderRadius;
  final bool forceOpaqueInterior;
  final bool backdropProvidedByParent;
  final bool preserveCardFrameWhenOpaque;
  final Widget child;

  const FrostedReadingScrollSheet({
    super.key,
    required this.palette,
    required this.child,
    this.margin = EdgeInsets.zero,
    this.borderRadius = const BorderRadius.all(Radius.circular(22)),
    this.forceOpaqueInterior = false,
    this.backdropProvidedByParent = false,
    this.preserveCardFrameWhenOpaque = false,
  });

  @override
  Widget build(BuildContext context) {
    if (backdropProvidedByParent) {
      return Padding(
        padding: margin,
        child: ClipRRect(
          borderRadius: borderRadius,
          child: RepaintBoundary(child: child),
        ),
      );
    }

    final scope = MasterpieceGlassScope.of(context);
    if (!scope.enabled) {
      if (!preserveCardFrameWhenOpaque) {
        return ColoredBox(
          color: palette.background,
          child: RepaintBoundary(child: child),
        );
      }
      final borderCol = palette.border.withValues(alpha: 0.85);
      return Padding(
        padding: margin,
        child: ClipRRect(
          borderRadius: borderRadius,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: palette.background,
              borderRadius: borderRadius,
            ),
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                borderRadius: borderRadius,
                border: Border.all(color: borderCol, width: 1.0),
              ),
              child: RepaintBoundary(child: child),
            ),
          ),
        ),
      );
    }

    final shadow = <BoxShadow>[
      BoxShadow(
        color: Colors.black.withValues(alpha: palette.isDark ? 0.30 : 0.11),
        blurRadius: 22,
        offset: const Offset(0, 6),
      ),
    ];

    if (forceOpaqueInterior) {
      return Padding(
        padding: margin,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: palette.background,
            borderRadius: borderRadius,
            boxShadow: shadow,
          ),
          child: ClipRRect(
            borderRadius: borderRadius,
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                borderRadius: borderRadius,
                border: Border.all(color: palette.glassRimBorder, width: 1.05),
              ),
              child: RepaintBoundary(child: child),
            ),
          ),
        ),
      );
    }

    final paperFill = palette.glassFill(scope.readerGlassOpacity);
    return Padding(
      padding: margin,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: borderRadius,
          boxShadow: shadow,
        ),
        child: ClipRRect(
          borderRadius: borderRadius,
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 28.0, sigmaY: 28.0),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: paperFill,
                borderRadius: borderRadius,
              ),
              child: DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(
                  borderRadius: borderRadius,
                  border: Border.all(
                    color: palette.glassRimBorder,
                    width: 1.05,
                  ),
                ),
                child: RepaintBoundary(child: child),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Drop-in replacement for `ShadCard` that renders genuine optical frosted glass when Masterpiece mode is active!
class FrostedShadCard extends StatelessWidget {
  final ReaderPalette palette;
  final EdgeInsetsGeometry padding;
  final Widget? title;
  final Widget? description;
  final Widget? child;
  final BorderRadius borderRadius;
  final double opacityBoost;

  const FrostedShadCard({
    super.key,
    required this.palette,
    this.padding = const EdgeInsets.all(22),
    this.title,
    this.description,
    this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(14)),
    this.opacityBoost = 0.03,
  });

  @override
  Widget build(BuildContext context) {
    return FrostedGlassSurface(
      palette: palette,
      padding: padding,
      borderRadius: borderRadius,
      blurSigma: 24,
      opacityBoost: opacityBoost,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (title != null) title!,
          if (title != null && description != null) const SizedBox(height: 5),
          if (description != null) description!,
          if (child != null) child!,
        ],
      ),
    );
  }
}

/// Minimalist Museum Header at the top of `HomeFeedView` when the reading list is visible:
/// Keeps only the date headline and up to four discreet 34pt circular frosted micro-icons,
/// letting the background Masterpiece painting breathe without competing text.
/// Tapping anywhere in this top header enters full-screen art appreciation mode!
class MasterpieceExhibitionHeader extends StatelessWidget {
  final MasterpieceArtwork artwork;
  final double horizontalPad;
  final bool compact;
  final bool hasActiveFilters;
  final bool hasActiveTopics;
  final Color accentColor;
  final VoidCallback onCycleNextArtwork;
  final VoidCallback onOpenFilterSheet;
  final VoidCallback onEnterAppreciationMode;
  final VoidCallback? onOpenWorkTopics;
  final VoidCallback? onOpenAgentHub;

  const MasterpieceExhibitionHeader({
    super.key,
    required this.artwork,
    required this.horizontalPad,
    required this.compact,
    required this.hasActiveFilters,
    this.hasActiveTopics = false,
    required this.accentColor,
    required this.onCycleNextArtwork,
    required this.onOpenFilterSheet,
    required this.onEnterAppreciationMode,
    this.onOpenWorkTopics,
    this.onOpenAgentHub,
  });

  static const List<String> _weekdayZh = [
    '星期一',
    '星期二',
    '星期三',
    '星期四',
    '星期五',
    '星期六',
    '星期日',
  ];

  static const List<Shadow> ivoryShadow = [
    Shadow(
      color: Color(0xD8000000),
      blurRadius: 16,
      offset: Offset(0, 2),
    ),
    Shadow(
      color: Color(0x99000000),
      blurRadius: 4,
      offset: Offset(0, 1),
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final weekday = _weekdayZh[(now.weekday - 1).clamp(0, 6)];
    final dateHeadline = '${now.month}月${now.day}日';
    final topInset = MediaQuery.paddingOf(context).top;
    final topPadding = topInset + (compact ? 44.0 : 56.0);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onEnterAppreciationMode,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          horizontalPad,
          topPadding,
          horizontalPad,
          10,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '今天 · $weekday',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.6,
                      color: Color(0xFFEAE4DC),
                      shadows: ivoryShadow,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    dateHeadline,
                    style: TextStyle(
                      fontSize: compact ? 30 : 34,
                      fontWeight: FontWeight.w500,
                      fontFamily: 'Georgia',
                      letterSpacing: 0.5,
                      height: 1.10,
                      color: const Color(0xFFFCFBF9),
                      shadows: ivoryShadow,
                    ),
                  ),
                ],
              ),
            ),
            // Discreet 34pt circular frosted micro-buttons (never cover portrait center!)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (onOpenWorkTopics != null) ...[
                  _CircularMuseumIconButton(
                    icon: Icons.track_changes_rounded,
                    tooltip: '研究与工作课题看板',
                    showActiveDot: hasActiveTopics,
                    dotColor: accentColor,
                    onTap: onOpenWorkTopics!,
                  ),
                  const SizedBox(width: 7),
                ],
                if (onOpenAgentHub != null) ...[
                  _CircularMuseumIconButton(
                    icon: Icons.auto_awesome_outlined,
                    tooltip: '全库 RAG 智能体问答',
                    onTap: onOpenAgentHub!,
                  ),
                  const SizedBox(width: 7),
                ],
                _CircularMuseumIconButton(
                  icon: Icons.palette_outlined,
                  tooltip: '切换下一幅世界名画',
                  onTap: onCycleNextArtwork,
                ),
                const SizedBox(width: 7),
                _CircularMuseumIconButton(
                  icon: Icons.tune_rounded,
                  tooltip: '筛选、分类、标签与馆藏统计',
                  showActiveDot: hasActiveFilters,
                  dotColor: accentColor,
                  onTap: onOpenFilterSheet,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Full-screen unobstructed Masterpiece Appreciation Stage (toggled by tapping the top painting).
/// Tapping anywhere returns smoothly to the reading feed.
class MasterpieceFullAppreciationView extends StatelessWidget {
  final MasterpieceArtwork artwork;
  final double horizontalPad;
  final VoidCallback onExit;
  final VoidCallback onCycleNextArtwork;

  const MasterpieceFullAppreciationView({
    super.key,
    required this.artwork,
    required this.horizontalPad,
    required this.onExit,
    required this.onCycleNextArtwork,
  });

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final weekday = MasterpieceExhibitionHeader
        ._weekdayZh[(now.weekday - 1).clamp(0, 6)];
    final dateHeadline = '${now.month}月${now.day}日';

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onExit,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            stops: const [0.0, 0.58, 1.0],
            colors: [
              Colors.transparent,
              Colors.transparent,
              Colors.black.withValues(alpha: 0.58),
            ],
          ),
        ),
        child: Align(
          alignment: Alignment.bottomLeft,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              horizontalPad + 4,
              24,
              horizontalPad + 4,
              32,
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '今天 · $weekday',
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                letterSpacing: 0.6,
                                color: Color(0xFFEAE4DC),
                                shadows: MasterpieceExhibitionHeader.ivoryShadow,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              dateHeadline,
                              style: const TextStyle(
                                fontSize: 38,
                                fontWeight: FontWeight.w500,
                                fontFamily: 'Georgia',
                                letterSpacing: 0.5,
                                height: 1.10,
                                color: Color(0xFFFCFBF9),
                                shadows: MasterpieceExhibitionHeader.ivoryShadow,
                              ),
                            ),
                          ],
                        ),
                      ),
                      _CircularMuseumIconButton(
                        icon: Icons.palette_outlined,
                        tooltip: '换一幅世界名画',
                        onTap: onCycleNextArtwork,
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Text(
                    artwork.title,
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.3,
                      color: Colors.white,
                      shadows: MasterpieceExhibitionHeader.ivoryShadow,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${artwork.artist} · ${artwork.year}',
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w500,
                      color: Color(0xFFE4DDD2),
                      shadows: MasterpieceExhibitionHeader.ivoryShadow,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    artwork.museumNote,
                    style: const TextStyle(
                      fontSize: 13.5,
                      height: 1.56,
                      color: Color(0xFFF5F0E8),
                      shadows: MasterpieceExhibitionHeader.ivoryShadow,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    '轻点画面任意处，返回阅读流',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: const Color(0xFFE0D8CC).withValues(alpha: 0.82),
                      shadows: MasterpieceExhibitionHeader.ivoryShadow,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class HomeDarkGlassCapsule extends StatelessWidget {
  final ReaderPalette palette;
  final bool glassEnabled;
  final EdgeInsetsGeometry padding;
  final Widget child;

  const HomeDarkGlassCapsule({
    super.key,
    required this.palette,
    required this.glassEnabled,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(kHomePillCornerRadius);
    final decoration = BoxDecoration(
      color: glassEnabled
          ? Colors.black.withValues(alpha: 0.34)
          : palette.surfaceElevated,
      borderRadius: radius,
      border: Border.all(
        color: glassEnabled
            ? Colors.white.withValues(alpha: 0.24)
            : palette.border,
        width: glassEnabled ? 0.7 : 1.0,
      ),
    );

    final inner = Container(
      constraints: const BoxConstraints(minHeight: 28),
      padding: padding,
      decoration: decoration,
      child: child,
    );

    if (!glassEnabled) return inner;
    return ClipRRect(
      borderRadius: radius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
        child: inner,
      ),
    );
  }
}

/// Minimalist dot indicator shared by narrow-pane home feed carousels.
class HomeCarouselPageIndicator extends StatelessWidget {
  final int count;
  final int activeIndex;
  final ReaderPalette palette;
  final bool glassEnabled;
  final ValueChanged<int>? onSelectPage;

  const HomeCarouselPageIndicator({
    super.key,
    required this.count,
    required this.activeIndex,
    required this.palette,
    required this.glassEnabled,
    this.onSelectPage,
  });

  @override
  Widget build(BuildContext context) {
    if (count <= 1) return const SizedBox.shrink();
    final safeIdx = activeIndex.clamp(0, count - 1);
    final activeColor =
        glassEnabled ? const Color(0xFFFCFBF9) : palette.accent;
    final inactiveColor = glassEnabled
        ? Colors.white.withValues(alpha: 0.42)
        : palette.textMuted.withValues(alpha: 0.34);

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < count; i++)
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onSelectPage == null ? null : () => onSelectPage!(i),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2.5, vertical: 2),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOutCubic,
                width: i == safeIdx ? 14.0 : 4.5,
                height: 4.5,
                decoration: BoxDecoration(
                  color: i == safeIdx ? activeColor : inactiveColor,
                  borderRadius: BorderRadius.circular(kHomePillCornerRadius),
                  boxShadow: glassEnabled
                      ? const [
                          BoxShadow(
                            color: Color(0x66000000),
                            blurRadius: 4,
                            offset: Offset(0, 1),
                          ),
                        ]
                      : null,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _CircularMuseumIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool showActiveDot;
  final Color? dotColor;

  const _CircularMuseumIconButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.showActiveDot = false,
    this.dotColor,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            ClipOval(
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                child: Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.38),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.26),
                      width: 0.85,
                    ),
                  ),
                  child: Icon(
                    icon,
                    size: 16,
                    color: const Color(0xFFFAF6EE),
                  ),
                ),
              ),
            ),
            if (showActiveDot)
              Positioned(
                right: 0,
                top: 0,
                child: Container(
                  width: 8.5,
                  height: 8.5,
                  decoration: BoxDecoration(
                    color: dotColor ?? const Color(0xFFF59E0B),
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 1.3),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Smooth optical edge-fade mask (`ShaderMask` with `BlendMode.dstIn`) for horizontal card & chip carousels.
/// Dynamically feathers the right edge when more off-screen items exist to the right, feathers the left edge
/// once scrolled away from the start, and turns off completely when all items fit or reach the end —
/// dissolving seamlessly into both World Masterpiece oil paintings and solid reading paper!
class HorizontalEdgeFadeMask extends StatefulWidget {
  final Widget child;
  final double leftFadeWidth;
  final double rightFadeWidth;

  const HorizontalEdgeFadeMask({
    super.key,
    required this.child,
    this.leftFadeWidth = 24.0,
    this.rightFadeWidth = 48.0,
  });

  @override
  State<HorizontalEdgeFadeMask> createState() => _HorizontalEdgeFadeMaskState();
}

class _HorizontalEdgeFadeMaskState extends State<HorizontalEdgeFadeMask> {
  bool _showLeftFade = false;
  bool _showRightFade = false;

  void _syncFromMetrics(ScrollMetrics metrics) {
    if (metrics.axis != Axis.horizontal) return;
    final nextLeft = metrics.pixels > 6.0;
    final nextRight = (metrics.maxScrollExtent - metrics.pixels) > 6.0;
    if (nextLeft != _showLeftFade || nextRight != _showRightFade) {
      setState(() {
        _showLeftFade = nextLeft;
        _showRightFade = nextRight;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final trackedChild = NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) {
        _syncFromMetrics(notification.metrics);
        return false;
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          _syncFromMetrics(notification.metrics);
          return false;
        },
        child: widget.child,
      ),
    );

    if (!_showLeftFade && !_showRightFade) {
      return trackedChild;
    }

    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (Rect bounds) {
        final w = bounds.width;
        if (w <= 2.0) {
          return const LinearGradient(
            colors: [Colors.white, Colors.white],
          ).createShader(bounds);
        }

        final lSpan = _showLeftFade
            ? (widget.leftFadeWidth / w).clamp(0.0, 0.30)
            : 0.0;
        final rSpan = _showRightFade
            ? (widget.rightFadeWidth / w).clamp(0.0, 0.38)
            : 0.0;
        final rStart = (1.0 - rSpan).clamp(lSpan, 1.0);

        const c0 = Color(0x00FFFFFF);
        const c22 = Color(0x38FFFFFF);
        const c62 = Color(0x9EFFFFFF);
        const c100 = Color(0xFFFFFFFF);

        final colors = <Color>[];
        final stops = <double>[];

        if (_showLeftFade && lSpan > 0.001) {
          colors.addAll(const [c0, c22, c62, c100]);
          stops.addAll([0.0, lSpan * 0.32, lSpan * 0.68, lSpan]);
        } else {
          colors.add(c100);
          stops.add(0.0);
        }

        if (_showRightFade && rSpan > 0.001) {
          colors.addAll(const [c100, c62, c22, c0]);
          stops.addAll([
            rStart,
            rStart + rSpan * 0.32,
            rStart + rSpan * 0.68,
            1.0,
          ]);
        } else {
          colors.add(c100);
          stops.add(1.0);
        }

        return LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: colors,
          stops: stops,
        ).createShader(bounds);
      },
      child: trackedChild,
    );
  }
}

/// Signature ReaderQ Liquid Glass Bottom Sheet (`毛玻璃底部半屏抽屉`) shared across
/// `iPhone duo` (with exact single-pass `80pt` vertical bar avoidance), mobile phones, iPad, and desktop.
Future<T?> showReaderQFrostedBottomSheet<T>({
  required BuildContext context,
  required Widget Function(BuildContext sheetContext) builder,
  double maxWidth = 640,
  double maxHeightFraction = 0.84,
  bool showDragHandle = true,
  bool includeBottomSafePadding = true,
  Key? surfaceKey,
}) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: false,
    constraints: const BoxConstraints(maxWidth: double.infinity),
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.28),
    builder: (sheetCtx) {
      return Consumer(
        builder: (sheetCtx, ref, _) {
          final palette = ref.watch(paletteProvider);
          final settings = ref.watch(settingsProvider);
          final duoState = ref.watch(duoShellStateProvider);
          final mq = MediaQuery.of(sheetCtx);
          final kbBottom = mq.viewInsets.bottom;
          final duoSafe = duoState.outerSheetHorizontalPadding(
            mq,
            keyboardVisible: kbBottom > 0,
          );
          final bottomSafe =
              mq.padding.bottom > 12.0 ? mq.padding.bottom : 12.0;
          final topClearance = mq.viewPadding.top > 12.0
              ? mq.viewPadding.top + 8.0
              : 20.0;
          final maxSheetH = (mq.size.height - kbBottom - topClearance)
              .clamp(240.0, mq.size.height * maxHeightFraction);

          return Padding(
            padding: EdgeInsets.only(
              left: duoSafe.left,
              right: duoSafe.right,
              bottom: kbBottom,
            ),
            child: Align(
              alignment: Alignment.bottomCenter,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: maxWidth,
                  maxHeight: maxSheetH,
                ),
                child: MasterpieceGlassScope(
                  enabled: settings.isWallpaperEnabled,
                  glassOpacity:
                      settings.readerGlassOpacity.clamp(0.82, 0.95),
                  wallpaperMode: settings.wallpaperMode,
                  child: FrostedGlassSurface(
                    key: surfaceKey,
                    palette: palette,
                    blurSigma: 30,
                    opacityBoost: 0.09,
                    borderRadius: const BorderRadius.vertical(
                      top: Radius.circular(24),
                    ),
                    padding: EdgeInsets.only(
                      bottom: includeBottomSafePadding ? bottomSafe : 0,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (showDragHandle)
                          Padding(
                            padding: const EdgeInsets.only(top: 10, bottom: 4),
                            child: Center(
                              child: Container(
                                width: 38,
                                height: 4.5,
                                decoration: BoxDecoration(
                                  color: palette.textMuted
                                      .withValues(alpha: 0.36),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                              ),
                            ),
                          ),
                        Flexible(
                          child: builder(sheetCtx),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      );
    },
  );
}
