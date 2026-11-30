import 'dart:io';
import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../models/reader_models.dart';
import '../../theme/reader_theme.dart';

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
  final MasterpieceArtwork? artwork;
  final String wallpaperMode;

  const MasterpieceGlassScope({
    super.key,
    required this.enabled,
    required this.glassOpacity,
    this.artwork,
    this.wallpaperMode = 'daily',
    required super.child,
  });

  static const MasterpieceGlassScope _disabledFallback = MasterpieceGlassScope(
    enabled: false,
    glassOpacity: 0.82,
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

/// Museum Exhibition Placard Window at the top of `HomeFeedView`:
/// Lets the masterpiece breathe in open air at the top of the canvas with classical white serif placard typography
/// (date, title, artist & year, curatorial note, plus a one-tap artwork switcher).
class MasterpieceExhibitionHeader extends StatelessWidget {
  final MasterpieceArtwork artwork;
  final String wallpaperMode;
  final double horizontalPad;
  final bool compact;
  final VoidCallback onCycleNextArtwork;
  final Widget? trailingToggle;

  const MasterpieceExhibitionHeader({
    super.key,
    required this.artwork,
    required this.wallpaperMode,
    required this.horizontalPad,
    required this.compact,
    required this.onCycleNextArtwork,
    this.trailingToggle,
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

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final weekday = _weekdayZh[(now.weekday - 1).clamp(0, 6)];
    final dateHeadline = '${now.month}月${now.day}日';

    const ivoryShadow = [
      Shadow(
        color: Color(0xCC000000),
        blurRadius: 14,
        offset: Offset(0, 2),
      ),
      Shadow(
        color: Color(0x88000000),
        blurRadius: 4,
        offset: Offset(0, 1),
      ),
    ];

    return Container(
      margin: EdgeInsets.symmetric(horizontal: horizontalPad),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const [0.0, 0.34, 1.0],
          colors: [
            Colors.transparent,
            Colors.black.withValues(alpha: 0.22),
            Colors.black.withValues(alpha: 0.56),
          ],
        ),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.16),
          width: 0.8,
        ),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          compact ? 64 : 84,
          16,
          14,
        ),
        child: Column(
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
                          fontSize: compact ? 28 : 32,
                          fontWeight: FontWeight.w500,
                          fontFamily: 'Georgia',
                          letterSpacing: 0.5,
                          height: 1.12,
                          color: const Color(0xFFFCFBF9),
                          shadows: ivoryShadow,
                        ),
                      ),
                    ],
                  ),
                ),
                // Compact translucent action pills (Switch Artwork)
                GestureDetector(
                  onTap: onCycleNextArtwork,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.34),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.28),
                            width: 0.8,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.palette_outlined,
                              size: 13,
                              color: Color(0xFFFAF6EE),
                            ),
                            const SizedBox(width: 4),
                            Text(
                              wallpaperMode == 'daily' ? '每日一画 · 换画' : '换一幅',
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFFFAF6EE),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              artwork.title,
              style: TextStyle(
                fontSize: compact ? 18.5 : 21,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.3,
                color: const Color(0xFFFFFFFF),
                shadows: ivoryShadow,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              '${artwork.artist} · ${artwork.year}',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: Color(0xFFE2DACF),
                shadows: ivoryShadow,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              artwork.museumNote,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 12,
                height: 1.48,
                color: Color(0xFFF2EDE4),
                shadows: ivoryShadow,
              ),
            ),
            if (trailingToggle != null) ...[
              const SizedBox(height: 10),
              trailingToggle!,
            ],
          ],
        ),
      ),
    );
  }
}
