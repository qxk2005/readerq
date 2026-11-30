import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

/// Unified semantic palette for ReaderQ's 4 signature reading themes across all 6 terminals:
/// - `light`: Crisp Alabaster Linear/Readwise Daylight
/// - `dark`: True OLED Zinc Midnight (zero white-on-white contrast bugs)
/// - `sepia`: Warm Book-Grade Parchment (complete slots — zero Material default purple bleed)
/// - `zen`: Botanical Emerald Sanctuary
class ReaderPalette {
  final String id;
  final Brightness brightness;
  final Color background;
  final Color surface;
  final Color surfaceElevated;
  final Color sidebarBg;
  final Color border;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color accent;
  final Color onAccent;
  final Color accentSoft;
  final Color cardSelectedBg;
  final Color success;
  final Color warning;
  final Color danger;

  const ReaderPalette({
    required this.id,
    required this.brightness,
    required this.background,
    required this.surface,
    required this.surfaceElevated,
    required this.sidebarBg,
    required this.border,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.accent,
    required this.onAccent,
    required this.accentSoft,
    required this.cardSelectedBg,
    required this.success,
    required this.warning,
    required this.danger,
  });

  bool get isDark => brightness == Brightness.dark;

  static ReaderPalette of(String themeId) {
    switch (themeId) {
      case 'dark':
        return const ReaderPalette(
          id: 'dark',
          brightness: Brightness.dark,
          background: Color(0xFF0A0A0C),
          surface: Color(0xFF121216),
          surfaceElevated: Color(0xFF1B1B21),
          sidebarBg: Color(0xFF0E0E12),
          border: Color(0xFF26262E),
          textPrimary: Color(0xFFF4F4F6),
          textSecondary: Color(0xFFA1A1AA),
          textMuted: Color(0xFF71717A),
          accent: Color(0xFF6366F1),
          onAccent: Color(0xFFFFFFFF),
          accentSoft: Color(0x286366F1),
          cardSelectedBg: Color(0xFF1E1F2E),
          success: Color(0xFF10B981),
          warning: Color(0xFFF59E0B),
          danger: Color(0xFFEF4444),
        );
      case 'sepia':
        return const ReaderPalette(
          id: 'sepia',
          brightness: Brightness.light,
          background: Color(0xFFF6F1E7),
          surface: Color(0xFFFAF6EE),
          surfaceElevated: Color(0xFFEFE9DC),
          sidebarBg: Color(0xFFF0E9DC),
          border: Color(0xFFDFD6C5),
          textPrimary: Color(0xFF2B231B),
          textSecondary: Color(0xFF5E5245),
          textMuted: Color(0xFF8C7E6E),
          accent: Color(0xFF9A5B25),
          onAccent: Color(0xFFFFFFFF),
          accentSoft: Color(0x229A5B25),
          cardSelectedBg: Color(0xFFEAE0CE),
          success: Color(0xFF2E7D5B),
          warning: Color(0xFFB4690E),
          danger: Color(0xFFC53929),
        );
      case 'zen':
        return const ReaderPalette(
          id: 'zen',
          brightness: Brightness.dark,
          background: Color(0xFF071310),
          surface: Color(0xFF0C1D18),
          surfaceElevated: Color(0xFF132A23),
          sidebarBg: Color(0xFF091713),
          border: Color(0xFF1D3B32),
          textPrimary: Color(0xFFECFDF5),
          textSecondary: Color(0xFFA7F3D0),
          textMuted: Color(0xFF6EE7B7),
          accent: Color(0xFF10B981),
          onAccent: Color(0xFF042F2E),
          accentSoft: Color(0x2610B981),
          cardSelectedBg: Color(0xFF13362B),
          success: Color(0xFF34D399),
          warning: Color(0xFFFBBF24),
          danger: Color(0xFFF87171),
        );
      case 'light':
      default:
        return const ReaderPalette(
          id: 'light',
          brightness: Brightness.light,
          background: Color(0xFFFCFCFA),
          surface: Color(0xFFFFFFFF),
          surfaceElevated: Color(0xFFF4F4F5),
          sidebarBg: Color(0xFFF7F7F5),
          border: Color(0xFFE4E4E7),
          textPrimary: Color(0xFF18181B),
          textSecondary: Color(0xFF52525B),
          textMuted: Color(0xFF8E8E98),
          accent: Color(0xFF2563EB),
          onAccent: Color(0xFFFFFFFF),
          accentSoft: Color(0x182563EB),
          cardSelectedBg: Color(0xFFEFF6FF),
          success: Color(0xFF059669),
          warning: Color(0xFFD97706),
          danger: Color(0xFFDC2626),
        );
    }
  }

  Color highlightBg(String colorName) {
    final alpha = isDark ? 0.32 : 0.36;
    switch (colorName) {
      case 'green':
        return const Color(0xFF10B981).withValues(alpha: alpha);
      case 'blue':
        return const Color(0xFF3B82F6).withValues(alpha: alpha);
      case 'purple':
        return const Color(0xFFA855F7).withValues(alpha: alpha);
      case 'red':
      case 'pink':
        return const Color(0xFFF43F5E).withValues(alpha: alpha);
      case 'orange':
        return const Color(0xFFF97316).withValues(alpha: alpha);
      case 'yellow':
      default:
        return isDark
            ? const Color(0xFFEAB308).withValues(alpha: 0.30)
            : const Color(0xFFFDE047).withValues(alpha: 0.55);
    }
  }

  /// Adaptive high-contrast optical frosted-glass card base tint tuned per reading theme:
  /// - `sepia`: warm luminous Xuan-paper ivory (`#FCF8F0`) -> >11:1 ink contrast
  /// - `light`: crisp alabaster crystal (`#FFFFFF`) -> >13:1 ink contrast
  /// - `dark`: smoked obsidian (`#121318`) -> >12:1 ivory contrast
  /// - `zen`: botanical deep jade (`#0A1B16`) -> >12:1 emerald-ivory contrast
  Color glassFill(double baseOpacity, {double boost = 0.0}) {
    final alpha = (baseOpacity + boost).clamp(0.52, 0.97);
    final Color tint = switch (id) {
      'sepia' => const Color(0xFFFCF8F0),
      'dark' => const Color(0xFF13141A),
      'zen' => const Color(0xFF0A1B16),
      _ => const Color(0xFFFFFFFF),
    };
    return tint.withValues(alpha: alpha);
  }

  Color glassElevatedFill(double baseOpacity) {
    final alpha = (baseOpacity + 0.07).clamp(0.62, 0.97);
    final Color tint = switch (id) {
      'sepia' => const Color(0xFFF7F1E4),
      'dark' => const Color(0xFF1C1D25),
      'zen' => const Color(0xFF112922),
      _ => const Color(0xFFF8F8FA),
    };
    return tint.withValues(alpha: alpha);
  }

  Color glassSelectedFill(double baseOpacity) {
    final alpha = (baseOpacity + 0.08).clamp(0.66, 0.97);
    return Color.lerp(glassFill(1.0), cardSelectedBg, 0.72)!
        .withValues(alpha: alpha);
  }

  Color get glassRimBorder {
    if (isDark) {
      return Colors.white.withValues(alpha: 0.16);
    }
    return Color.lerp(border, Colors.white, 0.58)!.withValues(alpha: 0.88);
  }

  ShadThemeData toShadTheme() {
    return ShadThemeData(
      brightness: brightness,
      colorScheme: ShadColorScheme(
        background: background,
        foreground: textPrimary,
        card: surface,
        cardForeground: textPrimary,
        popover: surface,
        popoverForeground: textPrimary,
        primary: accent,
        primaryForeground: onAccent,
        secondary: surfaceElevated,
        secondaryForeground: textPrimary,
        muted: surfaceElevated,
        mutedForeground: textMuted,
        accent: accentSoft,
        accentForeground: textPrimary,
        destructive: danger,
        destructiveForeground: Colors.white,
        border: border,
        input: border,
        ring: accent,
        selection: accentSoft,
      ),
      radius: const BorderRadius.all(Radius.circular(10)),
    );
  }

  ThemeData toMaterialTheme() {
    final cs = ColorScheme(
      brightness: brightness,
      primary: accent,
      onPrimary: onAccent,
      primaryContainer: accentSoft,
      onPrimaryContainer: textPrimary,
      secondary: accent,
      onSecondary: onAccent,
      secondaryContainer: surfaceElevated,
      onSecondaryContainer: textSecondary,
      error: danger,
      onError: Colors.white,
      surface: surface,
      onSurface: textPrimary,
      onSurfaceVariant: textSecondary,
      outline: border,
      outlineVariant: border.withValues(alpha: 0.6),
    );
    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      scaffoldBackgroundColor: background,
      colorScheme: cs,
      dividerColor: border,
      fontFamilyFallback: _cjkFontFallbacks(),
    );
  }

  SystemUiOverlayStyle toSystemOverlayStyle() {
    return SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarIconBrightness:
          isDark ? Brightness.light : Brightness.dark,
      systemNavigationBarContrastEnforced: false,
    );
  }

  static List<String> _cjkFontFallbacks() {
    if (!kIsWeb && (Platform.isMacOS || Platform.isIOS)) {
      return const ['PingFang SC', 'Hiragino Sans GB', 'Heiti SC'];
    }
    if (!kIsWeb && Platform.isWindows) {
      return const ['Microsoft YaHei UI', 'Microsoft YaHei', 'SimSun'];
    }
    return const ['Noto Sans CJK SC', 'Roboto', 'sans-serif'];
  }
}

/// Platform-native scroll behavior:
/// - Apple (iPhone / iPad / macOS): Bouncing physics + trackpad/mouse/touch drag
/// - OPPO Android / Foldable / Windows: Crisp 120Hz clamping physics without overscroll stretch distortion
class AdaptivePlatformScrollBehavior extends MaterialScrollBehavior {
  const AdaptivePlatformScrollBehavior();

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) {
    if (!kIsWeb && (Platform.isIOS || Platform.isMacOS)) {
      return const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics());
    }
    return const ClampingScrollPhysics(
        parent: AlwaysScrollableScrollPhysics());
  }
}
