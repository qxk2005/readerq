import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../common/native_latex_math.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:readerq_ffi/readerq_ffi.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:super_sliver_list/super_sliver_list.dart';

import '../../models/reader_models.dart';
import '../../state/app_providers.dart';
import '../../theme/reader_theme.dart';
import '../common/masterpiece_glass.dart';

enum _ZenStage { questionnaire, deck }

class _CardVisualSpec {
  final Color primaryGlow;
  final Color borderColor;
  final Color badgeBg;
  final Color badgeFg;
  final Color surfaceTint;
  final String badgeText;
  final IconData icon;

  const _CardVisualSpec({
    required this.primaryGlow,
    required this.borderColor,
    required this.badgeBg,
    required this.badgeFg,
    required this.surfaceTint,
    required this.badgeText,
    required this.icon,
  });

  static _CardVisualSpec resolve(ZenCard card, ReaderPalette palette) {
    // Completed/read cards ALWAYS transform into signature Emerald Green `✅ 禅定已读`!
    if (card.isCompleted) {
      const emerald = Color(0xFF10B981);
      const deepEmerald = Color(0xFF059669);
      return _CardVisualSpec(
        primaryGlow: emerald.withValues(alpha: palette.isDark ? 0.28 : 0.18),
        borderColor: emerald.withValues(alpha: 0.78),
        badgeBg: emerald.withValues(alpha: palette.isDark ? 0.24 : 0.14),
        badgeFg: palette.isDark ? const Color(0xFF6EE7B7) : deepEmerald,
        surfaceTint: emerald.withValues(alpha: palette.isDark ? 0.11 : 0.06),
        badgeText: '✅ 禅定已读',
        icon: LucideIcons.circleCheck,
      );
    }

    switch (card.rarity.toUpperCase()) {
      case 'SSR':
        const gold = Color(0xFFF59E0B);
        return _CardVisualSpec(
          primaryGlow: gold.withValues(alpha: palette.isDark ? 0.30 : 0.20),
          borderColor: gold.withValues(alpha: 0.85),
          badgeBg: gold.withValues(alpha: palette.isDark ? 0.24 : 0.15),
          badgeFg:
              palette.isDark ? const Color(0xFFFDE68A) : const Color(0xFFB45309),
          surfaceTint: gold.withValues(alpha: palette.isDark ? 0.08 : 0.04),
          badgeText: '✦ SSR 传世星芒',
          icon: LucideIcons.sparkles,
        );
      case 'SR':
        const violet = Color(0xFF8B5CF6);
        return _CardVisualSpec(
          primaryGlow: violet.withValues(alpha: palette.isDark ? 0.28 : 0.16),
          borderColor: violet.withValues(alpha: 0.75),
          badgeBg: violet.withValues(alpha: palette.isDark ? 0.24 : 0.13),
          badgeFg:
              palette.isDark ? const Color(0xFFDDD6FE) : const Color(0xFF6D28D9),
          surfaceTint: violet.withValues(alpha: palette.isDark ? 0.07 : 0.03),
          badgeText: '◈ SR 灵犀共鸣',
          icon: LucideIcons.compass,
        );
      case 'R':
      default:
        const sapphire = Color(0xFF3B82F6);
        return _CardVisualSpec(
          primaryGlow: sapphire.withValues(alpha: palette.isDark ? 0.24 : 0.14),
          borderColor: sapphire.withValues(alpha: 0.70),
          badgeBg: sapphire.withValues(alpha: palette.isDark ? 0.22 : 0.12),
          badgeFg:
              palette.isDark ? const Color(0xFFBFDBFE) : const Color(0xFF1D4ED8),
          surfaceTint: sapphire.withValues(alpha: palette.isDark ? 0.06 : 0.025),
          badgeText: '◇ R 静水流深',
          icon: LucideIcons.droplets,
        );
    }
  }
}

/// 6-Platform Zen Reading (禅阅读) Sanctuary:
/// - Stage 1: AI Mind-Probe Questionnaire (Explore Mode, Focus Topic Tag, Reading Duration 5/15/不限 分钟) + Skip shortcut
/// - Stage 2: 120Hz 3D Perspective Starlight Card Flip (`Matrix4..setEntry(3,2,0.0012)..rotateY`)
/// - Adaptive non-clipping scrollable deck: `<640` 1 col, `640..1080` 2 cols (hinge-safe), `>=1080` 3+2 centered rows
/// - Built-in Zen Meditation Timer Bar, Inline Zen Sanctuary Reader, & 5-Star Rating (`rate_zen_card` + `sync_oss_cloud`)
class ZenReadView extends ConsumerStatefulWidget {
  final void Function(DocumentMeta doc)? onOpenDocument;
  final bool preferMainWorkspaceOnOpen;

  const ZenReadView({
    super.key,
    this.onOpenDocument,
    this.preferMainWorkspaceOnOpen = false,
  });

  @override
  ConsumerState<ZenReadView> createState() => _ZenReadViewState();
}

class _ZenReadViewState extends ConsumerState<ZenReadView>
    with TickerProviderStateMixin {
  _ZenStage _stage = _ZenStage.questionnaire;

  List<ZenQuestion> _questions = const [];
  bool _isLoadingQuestions = true;
  final Map<String, ZenQuestionOption> _selectedOptions = {};

  List<ZenCard> _cards = const [];
  bool _isDrawing = false;
  String? _error;

  late final AnimationController _ritualFlipController;
  final Set<String> _manuallyFlippedIds = {};

  // Built-in Zen Meditation Timer state
  ZenCard? _meditatingCard;
  int _meditationElapsedSec = 0;
  bool _meditationPaused = false;
  Timer? _meditationTimer;

  @override
  void initState() {
    super.initState();
    _ritualFlipController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1250),
    );
    _loadQuestions();
  }

  @override
  void dispose() {
    _meditationTimer?.cancel();
    _ritualFlipController.dispose();
    super.dispose();
  }

  Future<void> _loadQuestions() async {
    setState(() {
      _isLoadingQuestions = true;
      _error = null;
    });
    try {
      await ref.read(coreBootstrapProvider.future);
      final raw = await ReaderQCoreBridge.instance.call('get_zen_questions')
          as List<dynamic>;
      if (!mounted) return;
      final qs = raw
          .map((e) => ZenQuestion.fromJson(e as Map<String, dynamic>))
          .toList();
      final defaults = <String, ZenQuestionOption>{};
      for (final q in qs) {
        if (q.options.isNotEmpty) {
          // Pick middle/balanced option for mode/time, or first topic
          final preferredIdx =
              q.options.length >= 2 && q.id != 'q_topic' ? 1 : 0;
          defaults[q.id] = q.options[preferredIdx];
        }
      }
      setState(() {
        _questions = qs;
        _selectedOptions
          ..clear()
          ..addAll(defaults);
        _isLoadingQuestions = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoadingQuestions = false;
        _error = e.toString();
      });
    }
  }

  Future<void> _drawZenCards({bool skipAnswers = false}) async {
    setState(() {
      _isDrawing = true;
      _error = null;
    });

    String exploreMode = 'balanced';
    String? focusTag;
    int? maxMinutes;

    if (!skipAnswers) {
      for (final opt in _selectedOptions.values) {
        if (opt.exploreMode != null) exploreMode = opt.exploreMode!;
        if (opt.focusTag != null) focusTag = opt.focusTag;
        if (opt.maxMinutes != null) maxMinutes = opt.maxMinutes;
      }
    }

    try {
      final raw =
          await ReaderQCoreBridge.instance.call('recommend_zen_cards', {
        'explore_mode': exploreMode,
        'focus_tag': focusTag,
        'max_minutes': maxMinutes,
      }) as List<dynamic>;
      if (!mounted) return;
      final drawn = raw
          .map((e) => ZenCard.fromJson(e as Map<String, dynamic>))
          .toList();
      _manuallyFlippedIds.clear();
      setState(() {
        _cards = drawn;
        _isDrawing = false;
        _stage = _ZenStage.deck;
      });
      _ritualFlipController.forward(from: 0.0);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isDrawing = false;
        _error = e.toString();
      });
    }
  }

  void _startMeditationForCard(ZenCard card, {bool openInlineReader = true}) {
    _meditationTimer?.cancel();
    setState(() {
      _meditatingCard = card;
      _meditationElapsedSec = 0;
      _meditationPaused = false;
    });
    _meditationTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _meditationPaused) return;
      setState(() => _meditationElapsedSec++);
    });

    if (openInlineReader) {
      _openInlineZenReaderModal(card);
    } else if (widget.onOpenDocument != null) {
      widget.onOpenDocument!(card.document);
    }
  }

  void _toggleMeditationPause() {
    setState(() => _meditationPaused = !_meditationPaused);
  }

  void _stopMeditationTimer() {
    _meditationTimer?.cancel();
    setState(() {
      _meditatingCard = null;
      _meditationElapsedSec = 0;
      _meditationPaused = false;
    });
  }

  String _formatMeditationTime(int sec) {
    final m = (sec ~/ 60).toString().padLeft(2, '0');
    final s = (sec % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  Future<void> _openInlineZenReaderModal(ZenCard card) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _InlineZenSanctuarySheet(
        card: card,
        onOpenInMainWorkspace: widget.onOpenDocument == null
            ? null
            : () {
                Navigator.of(ctx).pop();
                widget.onOpenDocument!(card.document);
              },
        onCompleteAndRate: () {
          Navigator.of(ctx).pop();
          _openZenRatingDialog(card);
        },
      ),
    );
  }

  Future<void> _openZenRatingDialog(ZenCard card) async {
    final result = await showDialog<({int stars, String comment, List<String> tags})>(
      context: context,
      builder: (ctx) => _ZenRatingDialog(card: card),
    );
    if (result == null) return;

    try {
      await ReaderQCoreBridge.instance.call('rate_zen_card', {
        'document_id': card.documentId,
        'rating': result.stars,
        'comment': result.comment,
        'tags': result.tags,
      });
      await ReaderQCoreBridge.instance.call('update_reading_progress', {
        'id': card.documentId,
        'progress': 1.0,
      });

      if (!mounted) return;
      setState(() {
        _cards = _cards
            .map(
              (c) => c.documentId == card.documentId
                  ? c.copyWith(isCompleted: true, userRating: result.stars)
                  : c,
            )
            .toList();
        if (_meditatingCard?.documentId == card.documentId) {
          _meditationTimer?.cancel();
          _meditatingCard = null;
        }
      });
      ref.read(libraryRefreshTickProvider.notifier).state++;

      // Trigger non-blocking OSS cloud profile sync if configured
      final syncTask = ReaderQCoreBridge.instance.invokeStream('sync_oss_cloud');
      unawaited(syncTask.result.catchError((_) => null));

      if (mounted) {
        final palette = ref.read(paletteProvider);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            backgroundColor: const Color(0xFF059669),
            content: Text(
              '✅ 已收录禅定品鉴（${result.stars} 星），卡牌已化为翡翠已读形态',
              style: TextStyle(color: palette.isDark ? Colors.white : Colors.white),
            ),
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('保存禅读评分失败：$e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
    final glassScope = MasterpieceGlassScope.of(context);

    return ColoredBox(
      color: glassScope.enabled ? Colors.transparent : palette.background,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Active Zen Meditation Timer Bar
          if (_meditatingCard != null) _buildMeditationBar(palette),

          // Scrollable Sanctuary Content (zero overflow clipping on any phone/tablet!)
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 22, 20, 56),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1240),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildSanctuaryHeader(palette),
                      const SizedBox(height: 22),
                      if (_error != null) _buildErrorBanner(palette, _error!),
                      if (_stage == _ZenStage.questionnaire)
                        _buildQuestionnaireStage(palette)
                      else
                        _buildDeckStage(palette),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMeditationBar(ReaderPalette palette) {
    final active = _meditatingCard!;
    const emerald = Color(0xFF10B981);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: emerald.withValues(alpha: palette.isDark ? 0.16 : 0.10),
        border: Border(
          bottom: BorderSide(color: emerald.withValues(alpha: 0.45)),
        ),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 8,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: emerald,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(LucideIcons.timer, size: 13, color: Colors.white),
                    const SizedBox(width: 5),
                    Text(
                      '禅定计时 ${_formatMeditationTime(_meditationElapsedSec)}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontFeatures: [FontFeature.tabularFigures()],
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 320),
                child: Text(
                  active.document.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: palette.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ShadButton.outline(
                size: ShadButtonSize.sm,
                icon: Icon(
                  _meditationPaused ? LucideIcons.play : LucideIcons.pause,
                  size: 13,
                ),
                onPressed: _toggleMeditationPause,
                child: Text(_meditationPaused ? '继续计时' : '暂停'),
              ),
              ShadButton.outline(
                size: ShadButtonSize.sm,
                icon: const Icon(LucideIcons.bookOpen, size: 13),
                onPressed: () => _openInlineZenReaderModal(active),
                child: const Text('展开禅读正文'),
              ),
              ShadButton(
                size: ShadButtonSize.sm,
                backgroundColor: emerald,
                foregroundColor: Colors.white,
                icon: const Icon(LucideIcons.star, size: 13),
                onPressed: () => _openZenRatingDialog(active),
                child: const Text('完成精读并评分'),
              ),
              IconButton(
                tooltip: '结束禅定计时',
                visualDensity: VisualDensity.compact,
                onPressed: _stopMeditationTimer,
                icon: Icon(LucideIcons.x, size: 16, color: palette.textMuted),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSanctuaryHeader(ReaderPalette palette) {
    return FrostedGlassSurface(
      palette: palette,
      borderRadius: BorderRadius.circular(16),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      blurSigma: 24,
      opacityBoost: 0.04,
      child: Wrap(
        spacing: 16,
        runSpacing: 12,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: const Color(0xFF10B981).withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(
                      LucideIcons.sparkles,
                      size: 18,
                      color: Color(0xFF10B981),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      '禅阅读 · 星芒灵感圣殿',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.3,
                        color: palette.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                _stage == _ZenStage.questionnaire
                    ? '放下瀑布流焦虑，通过三步心境探针从万篇馆藏中唤醒最契合当下的 5 张知识星卡。'
                    : '点击任意星卡开启沉浸禅定精读；读毕评分后卡牌将永久化为「翡翠禅定已读」印记。',
                style: TextStyle(
                  fontSize: 13,
                  height: 1.45,
                  color: palette.textSecondary,
                ),
              ),
            ],
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (_stage == _ZenStage.questionnaire)
                ShadButton.outline(
                  size: ShadButtonSize.sm,
                  icon: const Icon(LucideIcons.zap, size: 14),
                  onPressed: _isDrawing
                      ? null
                      : () => _drawZenCards(skipAnswers: true),
                  child: const Text('跳过问答直接抽卡'),
                )
              else ...[
                ShadButton.outline(
                  size: ShadButtonSize.sm,
                  icon: const Icon(LucideIcons.slidersHorizontal, size: 14),
                  onPressed: () =>
                      setState(() => _stage = _ZenStage.questionnaire),
                  child: const Text('重设心境探针'),
                ),
                ShadButton(
                  size: ShadButtonSize.sm,
                  icon: const Icon(LucideIcons.refreshCw, size: 14),
                  onPressed: _isDrawing ? null : () => _drawZenCards(),
                  child: const Text('换一批星卡'),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildErrorBanner(ReaderPalette palette, String err) {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: palette.danger.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: palette.danger.withValues(alpha: 0.4)),
      ),
      child: Text(
        err,
        style: TextStyle(fontSize: 13, color: palette.danger),
      ),
    );
  }

  Widget _buildQuestionnaireStage(ReaderPalette palette) {
    if (_isLoadingQuestions) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 64),
        child: Center(
          child: CircularProgressIndicator(color: palette.accent),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < _questions.length; i++) ...[
          _buildQuestionStepCard(palette, i, _questions[i]),
          const SizedBox(height: 16),
        ],
        const SizedBox(height: 8),
        Center(
          child: Wrap(
            spacing: 12,
            runSpacing: 10,
            alignment: WrapAlignment.center,
            children: [
              ShadButton(
                size: ShadButtonSize.lg,
                icon: _isDrawing
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(LucideIcons.sparkles, size: 17),
                onPressed: _isDrawing ? null : () => _drawZenCards(),
                child: Text(_isDrawing ? '正在共鸣星芒卡池...' : '开启 3D 星芒抽卡仪式'),
              ),
              ShadButton.secondary(
                size: ShadButtonSize.lg,
                icon: const Icon(LucideIcons.shuffle, size: 16),
                onPressed:
                    _isDrawing ? null : () => _drawZenCards(skipAnswers: true),
                child: const Text('跳过问答直接抽卡'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildQuestionStepCard(
      ReaderPalette palette, int stepIdx, ZenQuestion q) {
    final chosen = _selectedOptions[q.id];
    final stepIcons = [
      LucideIcons.waves,
      LucideIcons.tags,
      LucideIcons.clock,
    ];
    final icon = stepIcons[stepIdx % stepIcons.length];

    return FrostedGlassSurface(
      palette: palette,
      borderRadius: BorderRadius.circular(16),
      padding: const EdgeInsets.all(20),
      blurSigma: 24,
      opacityBoost: 0.04,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: palette.accentSoft,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  'STEP 0${stepIdx + 1}',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.6,
                    color: palette.accent,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Icon(icon, size: 16, color: palette.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  q.title,
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    color: palette.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          LayoutBuilder(
            builder: (context, constraints) {
              final cols = constraints.maxWidth >= 760
                  ? q.options.length.clamp(1, 4)
                  : (constraints.maxWidth >= 480 ? 2 : 1);
              const spacing = 12.0;
              final itemW =
                  (constraints.maxWidth - spacing * (cols - 1)) / cols;

              return Wrap(
                spacing: spacing,
                runSpacing: spacing,
                children: q.options.map((opt) {
                  final isSelected = chosen?.id == opt.id;
                  return SizedBox(
                    width: itemW,
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () =>
                            setState(() => _selectedOptions[q.id] = opt),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 160),
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? palette.cardSelectedBg
                                : palette.surfaceElevated.withValues(alpha: 0.45),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color:
                                  isSelected ? palette.accent : palette.border,
                              width: isSelected ? 1.6 : 1.0,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      opt.label,
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w700,
                                        color: isSelected
                                            ? palette.accent
                                            : palette.textPrimary,
                                      ),
                                    ),
                                  ),
                                  Icon(
                                    isSelected
                                        ? LucideIcons.circleCheck
                                        : LucideIcons.circle,
                                    size: 16,
                                    color: isSelected
                                        ? palette.accent
                                        : palette.textMuted,
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Text(
                                opt.subtitle,
                                style: TextStyle(
                                  fontSize: 12.2,
                                  height: 1.4,
                                  color: palette.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              );
            },
          ),
        ],
      ),
    );
  }

  /// Stage 2: Responsive 3D Flip Deck
  /// - `< 640`: 1 column
  /// - `640..1080`: 2 columns (24px hinge-safe gutter on Foldables!)
  /// - `>= 1080`: 3 + 2 two-row centered deck!
  Widget _buildDeckStage(ReaderPalette palette) {
    if (_cards.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(40),
        decoration: BoxDecoration(
          color: palette.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: palette.border),
        ),
        child: Column(
          children: [
            Icon(LucideIcons.inbox, size: 38, color: palette.textMuted),
            const SizedBox(height: 12),
            Text(
              '当前筛选下暂无可抽取的馆藏文章',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: palette.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '请先在主界面同步 Readwise 文库，或在设置页一键迁移旧版数据库。',
              style: TextStyle(fontSize: 13, color: palette.textSecondary),
            ),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;

        // 1 Column (< 640px: iPhone / OPPO Android portrait)
        if (w < 640) {
          return Column(
            children: [
              for (var i = 0; i < _cards.length; i++) ...[
                _buildAnimated3DZenCard(palette, i, _cards[i]),
                const SizedBox(height: 16),
              ],
            ],
          );
        }

        // 2 Columns (640..1080: Foldable unfolded hinge-safe / iPad portrait)
        if (w < 1080) {
          const gutter = 24.0; // Foldable center-hinge safe gutter!
          final cardW = (w - gutter) / 2;
          return Wrap(
            spacing: gutter,
            runSpacing: 20,
            alignment: WrapAlignment.center,
            children: [
              for (var i = 0; i < _cards.length; i++)
                SizedBox(
                  width: cardW,
                  child: _buildAnimated3DZenCard(palette, i, _cards[i]),
                ),
            ],
          );
        }

        // >= 1080: Signature 3 + 2 Two-Row Centered Starlight Deck!
        const gap = 20.0;
        final cardW = (w - gap * 2) / 3;
        final topRow = _cards.take(3).toList();
        final bottomRow = _cards.skip(3).toList();

        return Column(
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (var i = 0; i < topRow.length; i++) ...[
                  if (i > 0) const SizedBox(width: gap),
                  SizedBox(
                    width: cardW,
                    child: _buildAnimated3DZenCard(palette, i, topRow[i]),
                  ),
                ],
              ],
            ),
            if (bottomRow.isNotEmpty) ...[
              const SizedBox(height: 20),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var j = 0; j < bottomRow.length; j++) ...[
                    if (j > 0) const SizedBox(width: gap),
                    SizedBox(
                      width: cardW,
                      child: _buildAnimated3DZenCard(
                        palette,
                        3 + j,
                        bottomRow[j],
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _buildAnimated3DZenCard(
      ReaderPalette palette, int index, ZenCard card) {
    final startInterval = (index * 0.13).clamp(0.0, 0.55);
    final endInterval = (startInterval + 0.45).clamp(0.0, 1.0);

    return AnimatedBuilder(
      animation: _ritualFlipController,
      builder: (context, _) {
        final rawT = Curves.easeOutBack.transform(
          ((_ritualFlipController.value - startInterval) /
                  (endInterval - startInterval))
              .clamp(0.0, 1.0),
        );
        // Flip from pi (card back) -> 0.0 (revealed card front)
        final isToggledBack = _manuallyFlippedIds.contains(card.cardId);
        final angle = isToggledBack ? math.pi : (1.0 - rawT) * math.pi;
        final showBackFace = angle > (math.pi / 2);

        return Transform(
          alignment: Alignment.center,
          transform: Matrix4.identity()
            ..setEntry(3, 2, 0.0012)
            ..rotateY(angle),
          child: showBackFace
              ? Transform(
                  alignment: Alignment.center,
                  transform: Matrix4.identity()..rotateY(math.pi),
                  child: _buildStarlightCardBack(palette, card),
                )
              : _buildStarlightCardFront(palette, card),
        );
      },
    );
  }

  Widget _buildStarlightCardBack(ReaderPalette palette, ZenCard card) {
    final spec = _CardVisualSpec.resolve(card, palette);
    return GestureDetector(
      onTap: () => setState(() => _manuallyFlippedIds.remove(card.cardId)),
      child: Container(
        height: 360,
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: palette.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: spec.borderColor, width: 1.5),
          boxShadow: [
            BoxShadow(
              color: spec.primaryGlow,
              blurRadius: 24,
              spreadRadius: 1,
            ),
          ],
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(spec.icon, size: 40, color: spec.borderColor),
              const SizedBox(height: 14),
              Text(
                spec.badgeText,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  color: spec.badgeFg,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '轻触翻转星卡',
                style: TextStyle(fontSize: 12.5, color: palette.textMuted),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStarlightCardFront(ReaderPalette palette, ZenCard card) {
    final spec = _CardVisualSpec.resolve(card, palette);
    final estMin = card.document.readingTime?.trim().isNotEmpty == true
        ? card.document.readingTime!
        : '${(card.document.wordCount / 300).ceil().clamp(1, 99)} 分钟';

    return FrostedGlassSurface(
      palette: palette,
      borderRadius: BorderRadius.circular(18),
      blurSigma: 24,
      opacityBoost: 0.05,
      customBorderColor: spec.borderColor,
      borderWidth: card.isCompleted || card.rarity == 'SSR' ? 1.8 : 1.3,
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Rarity / Emerald Read Badge + Match %
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: spec.badgeBg,
                  borderRadius: BorderRadius.circular(999),
                  border:
                      Border.all(color: spec.borderColor.withValues(alpha: 0.5)),
                ),
                child: Text(
                  spec.badgeText,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    color: spec.badgeFg,
                  ),
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (card.userRating != null && card.userRating! > 0) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 3),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF59E0B).withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '★ ${card.userRating}.0',
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFFF59E0B),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: palette.surfaceElevated,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '契合 ${card.matchPercentage}%',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: palette.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),

          const SizedBox(height: 12),

          // Reason Title Pill
          if (card.reasonTitle.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                '✦ ${card.reasonTitle}',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: card.isCompleted
                      ? const Color(0xFF10B981)
                      : palette.accent,
                ),
              ),
            ),

          // Document Title
          Text(
            card.document.title,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 16.5,
              fontWeight: FontWeight.w800,
              height: 1.35,
              color: palette.textPrimary,
            ),
          ),

          const SizedBox(height: 8),

          // Meta row: Author / Domain / Reading time / Highlights count
          Wrap(
            spacing: 10,
            runSpacing: 4,
            children: [
              Text(
                card.document.author?.trim().isNotEmpty == true
                    ? card.document.author!
                    : card.document.displayDomain,
                style: TextStyle(fontSize: 12, color: palette.textMuted),
              ),
              Text(
                '· $estMin',
                style: TextStyle(fontSize: 12, color: palette.textMuted),
              ),
              if (card.document.highlightsCount > 0)
                Text(
                  '· ${card.document.highlightsCount} 处划线',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: palette.accent,
                  ),
                ),
            ],
          ),

          const SizedBox(height: 12),

          // Zen Summary
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: palette.background.withValues(alpha: 0.65),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: palette.border.withValues(alpha: 0.7)),
            ),
            child: Text(
              card.zenSummary.trim().isNotEmpty
                  ? card.zenSummary
                  : (card.detailedReason.isNotEmpty
                      ? card.detailedReason
                      : '静心展卷，探索这篇馆藏中的深层洞见。'),
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                height: 1.52,
                color: palette.textSecondary,
              ),
            ),
          ),

          // Zen Bullets
          if (card.zenBullets.isNotEmpty) ...[
            const SizedBox(height: 10),
            for (final b in card.zenBullets.take(3))
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 6, right: 7),
                      child: Container(
                        width: 5,
                        height: 5,
                        decoration: BoxDecoration(
                          color: spec.borderColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        b,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.2,
                          height: 1.42,
                          color: palette.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],

          const SizedBox(height: 16),

          // Footer Actions: 沉浸精读 + 禅定评分 / 主工作台打开
          Row(
            children: [
              Expanded(
                child: ShadButton(
                  size: ShadButtonSize.sm,
                  backgroundColor: card.isCompleted
                      ? const Color(0xFF059669)
                      : null,
                  foregroundColor: card.isCompleted ? Colors.white : null,
                  icon: Icon(
                    card.isCompleted
                        ? LucideIcons.bookOpenCheck
                        : LucideIcons.flame,
                    size: 14,
                  ),
                  onPressed: () => _startMeditationForCard(
                    card,
                    openInlineReader: !widget.preferMainWorkspaceOnOpen ||
                        widget.onOpenDocument == null,
                  ),
                  child: Text(card.isCompleted ? '再次禅读' : '沉浸精读'),
                ),
              ),
              const SizedBox(width: 8),
              ShadButton.outline(
                size: ShadButtonSize.sm,
                icon: const Icon(LucideIcons.star, size: 14),
                onPressed: () => _openZenRatingDialog(card),
                child: Text(card.isCompleted ? '重评' : '评分'),
              ),
              if (widget.onOpenDocument != null) ...[
                const SizedBox(width: 6),
                IconButton(
                  tooltip: '在主阅读器中打开并启动禅定计时',
                  visualDensity: VisualDensity.compact,
                  onPressed: () =>
                      _startMeditationForCard(card, openInlineReader: false),
                  icon: Icon(
                    LucideIcons.arrowUpRight,
                    size: 16,
                    color: palette.textSecondary,
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

/// Distraction-Free Inline Zen Sanctuary Reader Sheet
class _InlineZenSanctuarySheet extends ConsumerStatefulWidget {
  final ZenCard card;
  final VoidCallback? onOpenInMainWorkspace;
  final VoidCallback onCompleteAndRate;

  const _InlineZenSanctuarySheet({
    required this.card,
    this.onOpenInMainWorkspace,
    required this.onCompleteAndRate,
  });

  @override
  ConsumerState<_InlineZenSanctuarySheet> createState() =>
      _InlineZenSanctuarySheetState();
}

class _InlineZenSanctuarySheetState
    extends ConsumerState<_InlineZenSanctuarySheet> {
  DocumentFull? _full;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadArticle();
  }

  Future<void> _loadArticle() async {
    try {
      final docId = widget.card.documentId;
      final localRaw = await ReaderQCoreBridge.instance
          .call('get_document_full', {'id': docId}) as Map<String, dynamic>?;
      if (!mounted) return;
      if (localRaw != null) {
        final parsed = DocumentFull.fromJson(localRaw);
        if (parsed.meta.hasBody || docId.startsWith('rw_book_')) {
          setState(() {
            _full = parsed;
            _loading = false;
          });
          return;
        }
        setState(() => _full = parsed);
      }

      final task = ReaderQCoreBridge.instance
          .invokeStream('fetch_document_body', {'id': docId});
      final fetched = await task.result as Map<String, dynamic>?;
      if (!mounted) return;
      setState(() {
        if (fetched != null) _full = DocumentFull.fromJson(fetched);
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
    final settings = ref.watch(settingsProvider);
    final h = MediaQuery.sizeOf(context).height;

    return Container(
      height: h * 0.90,
      decoration: BoxDecoration(
        color: palette.background,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            decoration: BoxDecoration(
              color: palette.surface,
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(22)),
              border: Border(bottom: BorderSide(color: palette.border)),
            ),
            child: Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(LucideIcons.leaf,
                        size: 16, color: Color(0xFF10B981)),
                    const SizedBox(width: 8),
                    Text(
                      '无扰禅定精读模式',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: palette.textPrimary,
                      ),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (widget.onOpenInMainWorkspace != null)
                      ShadButton.outline(
                        size: ShadButtonSize.sm,
                        icon: const Icon(LucideIcons.externalLink, size: 13),
                        onPressed: widget.onOpenInMainWorkspace,
                        child: const Text('切至全功能阅读器'),
                      ),
                    ShadButton(
                      size: ShadButtonSize.sm,
                      backgroundColor: const Color(0xFF059669),
                      foregroundColor: Colors.white,
                      icon: const Icon(LucideIcons.star, size: 13),
                      onPressed: widget.onCompleteAndRate,
                      child: const Text('完成禅读并打分'),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: () => Navigator.of(context).pop(),
                      icon: Icon(LucideIcons.x,
                          size: 18, color: palette.textSecondary),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Expanded(
            child: _loading && _full == null
                ? Center(
                    child: CircularProgressIndicator(color: palette.accent),
                  )
                : CustomScrollView(
                    slivers: [
                      SliverToBoxAdapter(
                        child: Center(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: settings.contentWidth,
                            ),
                            child: Padding(
                              padding:
                                  const EdgeInsets.fromLTRB(24, 28, 24, 12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    widget.card.document.title,
                                    style: TextStyle(
                                      fontSize: settings.fontSize * 1.48,
                                      fontWeight: FontWeight.w800,
                                      height: 1.32,
                                      color: palette.textPrimary,
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  Text(
                                    [
                                      if (widget.card.document.author != null)
                                        widget.card.document.author!,
                                      widget.card.document.displayDomain,
                                    ].join(' · '),
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: palette.textMuted,
                                    ),
                                  ),
                                  if (_error != null) ...[
                                    const SizedBox(height: 12),
                                    Text(
                                      _error!,
                                      style: TextStyle(
                                          fontSize: 12.5,
                                          color: palette.danger),
                                    ),
                                  ],
                                  const SizedBox(height: 18),
                                  Divider(color: palette.border),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (_full != null && _full!.blocks.isNotEmpty)
                        SliverPadding(
                          padding: const EdgeInsets.fromLTRB(24, 6, 24, 48),
                          sliver: SuperSliverList.builder(
                            itemCount: _full!.blocks.length,
                            itemBuilder: (context, idx) {
                              final b = _full!.blocks[idx];
                              return Center(
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxWidth: settings.contentWidth,
                                  ),
                                  child: _ZenBlockLine(
                                    block: b,
                                    palette: palette,
                                    settings: settings,
                                  ),
                                ),
                              );
                            },
                          ),
                        )
                      else
                        SliverToBoxAdapter(
                          child: Center(
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: settings.contentWidth,
                              ),
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: SelectableText(
                                  _full?.plainText.trim().isNotEmpty == true
                                      ? _full!.plainText
                                      : (widget.card.zenSummary.isNotEmpty
                                          ? widget.card.zenSummary
                                          : '当前条目为重点书摘/无正文快照，请查看已有划线或完成品鉴。'),
                                  style: TextStyle(
                                    fontSize: settings.fontSize,
                                    height: settings.lineHeight,
                                    color: palette.textPrimary,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

class _ZenBlockLine extends StatelessWidget {
  final ArticleBlockModel block;
  final ReaderPalette palette;
  final AppSettings settings;

  const _ZenBlockLine({
    required this.block,
    required this.palette,
    required this.settings,
  });

  @override
  Widget build(BuildContext context) {
    final font = settings.fontFamily == 'sans' ? null : 'Georgia';
    if (block.kind == 'heading') {
      return Padding(
        padding: const EdgeInsets.only(top: 18, bottom: 8),
        child: SelectableText(
          block.text,
          style: TextStyle(
            fontSize: settings.fontSize * (block.level <= 2 ? 1.28 : 1.12),
            fontWeight: FontWeight.w800,
            color: palette.textPrimary,
            fontFamily: font,
          ),
        ),
      );
    }
    if (block.kind == 'math_block') {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Math.tex(
            block.latex,
            mathStyle: MathStyle.display,
            textStyle: TextStyle(
              fontSize: settings.fontSize + 1,
              color: palette.textPrimary,
            ),
            onErrorFallback: (_) => SelectableText(block.latex),
          ),
        ),
      );
    }
    if (block.kind == 'code_block') {
      return Container(
        width: double.infinity,
        margin: const EdgeInsets.symmetric(vertical: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: palette.surfaceElevated,
          borderRadius: BorderRadius.circular(8),
        ),
        child: SelectableText(
          block.code,
          style: TextStyle(
            fontFamily: 'monospace',
            fontSize: settings.fontSize - 2,
            color: palette.textPrimary,
          ),
        ),
      );
    }
    if (block.kind == 'divider') {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Divider(color: palette.border),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: SelectableText(
        block.readableSentence,
        style: TextStyle(
          fontSize: settings.fontSize,
          height: settings.lineHeight,
          color: palette.textPrimary,
          fontFamily: font,
        ),
      ),
    );
  }
}

/// 5-Star Zen Rating & Reflection Dialog
class _ZenRatingDialog extends ConsumerStatefulWidget {
  final ZenCard card;

  const _ZenRatingDialog({required this.card});

  @override
  ConsumerState<_ZenRatingDialog> createState() => _ZenRatingDialogState();
}

class _ZenRatingDialogState extends ConsumerState<_ZenRatingDialog> {
  late int _stars;
  final TextEditingController _commentCtrl = TextEditingController();
  final Set<String> _chosenTags = {'值得重读'};

  static const _presetTags = [
    '醍醐灌顶',
    '逻辑严密',
    '值得重读',
    '启发灵感',
    '常看常新',
  ];

  @override
  void initState() {
    super.initState();
    _stars = widget.card.userRating ?? 5;
  }

  @override
  void dispose() {
    _commentCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
    const emerald = Color(0xFF10B981);

    return Dialog(
      backgroundColor: palette.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: palette.border),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(LucideIcons.sparkles, size: 18, color: emerald),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '禅定品鉴 · 点亮翡翠已读印记',
                      style: TextStyle(
                        fontSize: 16.5,
                        fontWeight: FontWeight.w800,
                        color: palette.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                widget.card.document.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: palette.textSecondary),
              ),
              const SizedBox(height: 18),

              // 5-Star Interactive Selector
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: List.generate(5, (i) {
                  final starVal = i + 1;
                  final active = starVal <= _stars;
                  return IconButton(
                    onPressed: () => setState(() => _stars = starVal),
                    iconSize: 32,
                    icon: Icon(
                      Icons.star_rounded,
                      color: active
                          ? const Color(0xFFF59E0B)
                          : palette.border,
                    ),
                  );
                }),
              ),
              const SizedBox(height: 12),

              // Quick Resonance Tags
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: _presetTags.map((t) {
                  final sel = _chosenTags.contains(t);
                  return InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: () {
                      setState(() {
                        if (sel) {
                          _chosenTags.remove(t);
                        } else {
                          _chosenTags.add(t);
                        }
                      });
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 11, vertical: 5),
                      decoration: BoxDecoration(
                        color: sel
                            ? emerald.withValues(alpha: 0.16)
                            : palette.surfaceElevated,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: sel ? emerald : palette.border,
                        ),
                      ),
                      child: Text(
                        t,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: sel ? FontWeight.w700 : FontWeight.w500,
                          color: sel ? emerald : palette.textSecondary,
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 14),

              ShadInput(
                controller: _commentCtrl,
                minLines: 2,
                maxLines: 4,
                placeholder: const Text('写下一句此刻的禅读感悟（可选，自动同步阿里云 OSS）...'),
              ),
              const SizedBox(height: 18),

              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  ShadButton.outline(
                    size: ShadButtonSize.sm,
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('稍后'),
                  ),
                  const SizedBox(width: 10),
                  ShadButton(
                    size: ShadButtonSize.sm,
                    backgroundColor: const Color(0xFF059669),
                    foregroundColor: Colors.white,
                    icon: const Icon(LucideIcons.check, size: 14),
                    onPressed: () => Navigator.of(context).pop((
                      stars: _stars,
                      comment: _commentCtrl.text.trim(),
                      tags: _chosenTags.toList(),
                    )),
                    child: const Text('镌刻品鉴并同步云端'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
