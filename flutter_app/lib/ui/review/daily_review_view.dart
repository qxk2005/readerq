import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:readerq_ffi/readerq_ffi.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../models/reader_models.dart';
import '../../state/app_providers.dart';
import '../../theme/reader_theme.dart';
import '../common/masterpiece_glass.dart';
import '../common/native_markdown_view.dart';

/// Official Readwise + Local Rust FSRS v4.5 Dual-Engine Daily Review:
/// - UTC+8 Accurate Streak Days (`🔥 连续打卡`), Best Streak, Today Progress, 100k+ Total Highlights, Due FSRS count
/// - Topic Tag Filter chips/selector for targeted domain spaced repetition
/// - Focused Flashcard stage with highlight color badge, source book/article attribution, inline Note editor,
///   "定位回原文" deep jump, and 4-Button FSRS Spaced Repetition Bar (`1 遗忘` / `2 吃力` / `3 记得` / `4 熟稔`)
class DailyReviewView extends ConsumerStatefulWidget {
  final void Function(String docId, int? offset)? onJumpToDocument;

  const DailyReviewView({
    super.key,
    this.onJumpToDocument,
  });

  @override
  ConsumerState<DailyReviewView> createState() => _DailyReviewViewState();
}

class _DailyReviewViewState extends ConsumerState<DailyReviewView> {
  ReviewDashboard? _dashboard;
  List<HighlightItem> _sessionCards = const [];
  int _cardIndex = 0;

  bool _isLoading = true;
  bool _isFetchingOfficial = false;
  bool _isSubmittingRating = false;
  bool _isSavingNote = false;
  String? _selectedTag;
  String? _error;

  final FocusNode _keyboardFocusNode = FocusNode();
  final FocusNode _noteFocusNode = FocusNode();
  final TextEditingController _noteCtrl = TextEditingController();
  bool _isEditingNote = false;

  @override
  void initState() {
    super.initState();
    _loadDashboard();
  }

  @override
  void dispose() {
    _keyboardFocusNode.dispose();
    _noteFocusNode.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  HighlightItem? get _currentCard =>
      (_cardIndex >= 0 && _cardIndex < _sessionCards.length)
          ? _sessionCards[_cardIndex]
          : null;

  void _syncNoteEditorWithCurrentCard() {
    final c = _currentCard;
    _noteCtrl.text = c?.note ?? '';
    _isEditingNote = false;
  }

  Future<void> _loadDashboard({String? tagOverride}) async {
    final effectiveTag = tagOverride;
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      await ref.read(coreBootstrapProvider.future);
      final target = ref.read(settingsProvider).dailyReviewTarget.clamp(5, 50);
      final raw = await ReaderQCoreBridge.instance.call(
        'get_review_dashboard',
        {
          'tag': effectiveTag,
          'limit': target,
        },
      ) as Map<String, dynamic>;
      if (!mounted) return;
      final dash = ReviewDashboard.fromJson(raw);
      setState(() {
        _selectedTag = effectiveTag;
        _dashboard = dash;
        _sessionCards = dash.cards;
        _cardIndex = 0;
        _isLoading = false;
      });
      _syncNoteEditorWithCurrentCard();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _error = e.toString();
      });
    }
  }

  Future<void> _pullOfficialReadwiseQueue() async {
    if (_isFetchingOfficial) return;
    setState(() {
      _isFetchingOfficial = true;
      _error = null;
    });
    try {
      final task =
          ReaderQCoreBridge.instance.invokeStream('fetch_official_review');
      final raw = await task.result as Map<String, dynamic>;
      if (!mounted) return;
      final dash = ReviewDashboard.fromJson(raw);
      setState(() {
        _dashboard = dash;
        _sessionCards = dash.cards;
        _cardIndex = 0;
        _isFetchingOfficial = false;
      });
      _syncNoteEditorWithCurrentCard();
      _showToast(
        dash.source == 'readwise_official'
            ? '已拉取 Readwise 官方每日回顾队列（${dash.cards.length} 张卡片）'
            : '已刷新本地 FSRS 间隔重复队列（未检测到云端官方新队列或 Token）',
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isFetchingOfficial = false;
        _error = e.toString();
      });
    }
  }

  Future<void> _submitFsrsRating({
    required int rating,
    required String action,
  }) async {
    final card = _currentCard;
    if (card == null || _isSubmittingRating) return;

    // Auto-save dirty inline note before advancing
    if (_isEditingNote && _noteCtrl.text.trim() != card.note.trim()) {
      await _saveCurrentNote(silent: true);
    }

    setState(() => _isSubmittingRating = true);
    try {
      final raw =
          await ReaderQCoreBridge.instance.call('record_fsrs_review', {
        'highlight_id': card.id,
        'rating': rating,
        'action': action,
      }) as Map<String, dynamic>;
      if (!mounted) return;
      final updatedDash = ReviewDashboard.fromJson(raw);

      setState(() {
        _dashboard = ReviewDashboard(
          todayDate: updatedDash.todayDate,
          todayReviewedCount: updatedDash.todayReviewedCount,
          targetCount: updatedDash.targetCount,
          streakDays: updatedDash.streakDays,
          bestStreak: updatedDash.bestStreak,
          totalHighlights: updatedDash.totalHighlights,
          dueFsrsCount: updatedDash.dueFsrsCount,
          source: _dashboard?.source ?? updatedDash.source,
          cards: _sessionCards,
        );
        _cardIndex++;
        _isSubmittingRating = false;
      });
      _syncNoteEditorWithCurrentCard();
      ref.read(libraryRefreshTickProvider.notifier).state++;
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSubmittingRating = false);
      _showToast('提交 FSRS 记忆反馈失败：$e', isError: true);
    }
  }

  Future<void> _saveCurrentNote({
    String? overrideColor,
    bool silent = false,
  }) async {
    final card = _currentCard;
    if (card == null || _isSavingNote) return;
    final nextNote = _noteCtrl.text.trim();
    final nextColor = overrideColor ?? card.color;

    setState(() => _isSavingNote = true);
    try {
      await ReaderQCoreBridge.instance.call('update_highlight', {
        'id': card.id,
        'note': nextNote,
        'color': nextColor,
        'tags': card.tags,
      });
      if (!mounted) return;
      final updatedItem = HighlightItem(
        id: card.id,
        documentId: card.documentId,
        text: card.text,
        note: nextNote,
        color: nextColor,
        locationStart: card.locationStart,
        locationEnd: card.locationEnd,
        createdAt: card.createdAt,
        tags: card.tags,
        documentTitle: card.documentTitle,
        documentAuthor: card.documentAuthor,
        sourceUrl: card.sourceUrl,
        fsrsStability: card.fsrsStability,
        fsrsDifficulty: card.fsrsDifficulty,
        fsrsReps: card.fsrsReps,
      );
      setState(() {
        final copy = [..._sessionCards];
        copy[_cardIndex] = updatedItem;
        _sessionCards = copy;
        _isSavingNote = false;
        _isEditingNote = false;
      });
      ref.read(libraryRefreshTickProvider.notifier).state++;
      if (!silent) {
        _showToast('已保存卡片批注并加入云端同步队列');
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSavingNote = false);
      if (!silent) {
        _showToast('保存批注失败：$e', isError: true);
      }
    }
  }

  void _handleJumpToOrigin(HighlightItem card) {
    if (widget.onJumpToDocument != null) {
      widget.onJumpToDocument!(card.documentId, card.locationStart);
      return;
    }
    ref
        .read(activeDocumentProvider.notifier)
        .selectDocument(card.documentId, jumpToOffset: card.locationStart);
    ref.read(workspaceFilterProvider.notifier).update(
          (f) => f.copyWith(navTab: 'home'),
        );
  }

  KeyEventResult _handleHardwareKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent || _noteFocusNode.hasFocus) {
      return KeyEventResult.ignored;
    }
    if (_currentCard == null || _isSubmittingRating) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.digit1) {
      _submitFsrsRating(rating: 1, action: 'again');
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.digit2) {
      _submitFsrsRating(rating: 2, action: 'hard');
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.digit3) {
      _submitFsrsRating(rating: 3, action: 'keep');
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.digit4) {
      _submitFsrsRating(rating: 4, action: 'easy');
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  String _formatLargeCount(int n) {
    if (n >= 100000) {
      return '${(n / 10000).toStringAsFixed(1)}万+';
    }
    if (n >= 10000) {
      return '${(n / 10000).toStringAsFixed(2)}万';
    }
    return n.toString();
  }

  Color _highlightAccentColor(String colorName) {
    switch (colorName) {
      case 'green':
        return const Color(0xFF10B981);
      case 'blue':
        return const Color(0xFF3B82F6);
      case 'purple':
        return const Color(0xFFA855F7);
      case 'red':
      case 'pink':
        return const Color(0xFFF43F5E);
      case 'orange':
        return const Color(0xFFF97316);
      case 'yellow':
      default:
        return const Color(0xFFEAB308);
    }
  }

  String _highlightColorLabel(String colorName) {
    switch (colorName) {
      case 'green':
        return '翡翠绿';
      case 'blue':
        return '晴空蓝';
      case 'purple':
        return '星云紫';
      case 'red':
      case 'pink':
        return '珊瑚红';
      case 'orange':
        return '琥珀橙';
      case 'yellow':
      default:
        return '荧光黄';
    }
  }

  void _showToast(String msg, {bool isError = false}) {
    if (!mounted) return;
    final palette = ref.read(paletteProvider);
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        backgroundColor: isError ? palette.danger : palette.surfaceElevated,
        content: Text(
          msg,
          style: TextStyle(
            color: isError ? Colors.white : palette.textPrimary,
            fontSize: 13,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
    final tagStatsAsync = ref.watch(tagStatsProvider);
    final glassScope = MasterpieceGlassScope.of(context);

    return Focus(
      focusNode: _keyboardFocusNode,
      autofocus: true,
      onKeyEvent: _handleHardwareKey,
      child: ColoredBox(
        color: glassScope.enabled ? Colors.transparent : palette.background,
        child: _isLoading
            ? Center(
                child: CircularProgressIndicator(color: palette.accent),
              )
            : SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 22, 20, 56),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 960),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildTopHeader(palette),
                        const SizedBox(height: 18),
                        if (_dashboard != null) ...[
                          _buildMetricsStrip(palette, _dashboard!),
                          const SizedBox(height: 14),
                        ],
                        _buildTagFilterBar(palette, tagStatsAsync),
                        const SizedBox(height: 20),
                        if (_error != null) _buildErrorAlert(palette, _error!),
                        if (_currentCard != null)
                          _buildFocusedFlashcard(palette, _currentCard!)
                        else
                          _buildCompletionOrEmptyStage(palette),
                      ],
                    ),
                  ),
                ),
              ),
      ),
    );
  }

  Widget _buildTopHeader(ReaderPalette palette) {
    final source = _dashboard?.source ?? 'local_fsrs';
    final isOfficial = source == 'readwise_official';

    return FrostedGlassSurface(
      palette: palette,
      borderRadius: BorderRadius.circular(16),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      blurSigma: 24,
      opacityBoost: 0.04,
      child: Wrap(
        spacing: 12,
        runSpacing: 10,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    '每日回顾 · 记忆复利工坊',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.3,
                      color: palette.textPrimary,
                    ),
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                    decoration: BoxDecoration(
                      color: isOfficial
                          ? const Color(0xFF10B981).withValues(alpha: 0.16)
                          : palette.accentSoft,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      isOfficial ? 'Readwise 官方队列' : 'Rust FSRS v4.5 引擎',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: isOfficial
                            ? const Color(0xFF10B981)
                            : palette.accent,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              Text(
                '基于东八区 (UTC+8) 打卡日历与 FSRS v4.5 遗忘曲线算法，支持十万级划线毫秒级调度。',
                style: TextStyle(fontSize: 13, color: palette.textSecondary),
              ),
            ],
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ShadButton.outline(
                size: ShadButtonSize.sm,
                icon: _isFetchingOfficial
                    ? SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: palette.accent,
                        ),
                      )
                    : const Icon(LucideIcons.cloudDownload, size: 14),
                onPressed:
                    _isFetchingOfficial ? null : _pullOfficialReadwiseQueue,
                child: const Text('同步 Readwise 官方回顾'),
              ),
              ShadButton.ghost(
                size: ShadButtonSize.sm,
                icon: const Icon(LucideIcons.refreshCw, size: 14),
                onPressed: () => _loadDashboard(tagOverride: _selectedTag),
                child: const Text('换一组'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildMetricsStrip(ReaderPalette palette, ReviewDashboard dash) {
    final progressRatio = dash.targetCount > 0
        ? (dash.todayReviewedCount / dash.targetCount).clamp(0.0, 1.0)
        : 0.0;

    return FrostedGlassSurface(
      palette: palette,
      borderRadius: BorderRadius.circular(16),
      padding: const EdgeInsets.all(16),
      blurSigma: 22,
      opacityBoost: 0.04,
      child: Column(
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final isWide = constraints.maxWidth >= 680;
              final items = [
                _MetricTileData(
                  label: '🔥 连续打卡 (UTC+8)',
                  value: '${dash.streakDays} 天',
                  sub: '最高纪录 ${dash.bestStreak} 天',
                  accent: const Color(0xFFF97316),
                ),
                _MetricTileData(
                  label: '今日回顾进度',
                  value: '${dash.todayReviewedCount} / ${dash.targetCount}',
                  sub: dash.todayReviewedCount >= dash.targetCount
                      ? '今日目标已达成'
                      : '本组剩余 ${(_sessionCards.length - _cardIndex).clamp(0, 999)} 张',
                  accent: palette.accent,
                ),
                _MetricTileData(
                  label: '待复习 FSRS 队列',
                  value: _formatLargeCount(dash.dueFsrsCount),
                  sub: '到期高优先级卡片',
                  accent: const Color(0xFF10B981),
                ),
                _MetricTileData(
                  label: '馆藏划线总规模',
                  value: _formatLargeCount(dash.totalHighlights),
                  sub: dash.todayDate,
                  accent: const Color(0xFF8B5CF6),
                ),
              ];

              if (isWide) {
                return Row(
                  children: [
                    for (var i = 0; i < items.length; i++) ...[
                      if (i > 0)
                        Container(
                          width: 1,
                          height: 40,
                          margin: const EdgeInsets.symmetric(horizontal: 14),
                          color: palette.border,
                        ),
                      Expanded(child: _buildMetricItem(palette, items[i])),
                    ],
                  ],
                );
              }

              final halfW = (constraints.maxWidth - 12) / 2;
              return Wrap(
                spacing: 12,
                runSpacing: 14,
                children: items
                    .map(
                      (it) => SizedBox(
                        width: halfW,
                        child: _buildMetricItem(palette, it),
                      ),
                    )
                    .toList(),
              );
            },
          ),
          const SizedBox(height: 14),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: progressRatio,
              minHeight: 6,
              backgroundColor: palette.surfaceElevated,
              valueColor: AlwaysStoppedAnimation<Color>(
                progressRatio >= 1.0
                    ? const Color(0xFF10B981)
                    : palette.accent,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMetricItem(ReaderPalette palette, _MetricTileData item) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          item.label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: palette.textMuted,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          item.value,
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w800,
            fontFeatures: const [FontFeature.tabularFigures()],
            color: item.accent,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          item.sub,
          style: TextStyle(fontSize: 11.5, color: palette.textSecondary),
        ),
      ],
    );
  }

  Widget _buildTagFilterBar(
    ReaderPalette palette,
    AsyncValue<List<TagStat>> tagStatsAsync,
  ) {
    final tags = tagStatsAsync.valueOrNull ?? const <TagStat>[];
    final topTags = tags
        .where((t) => t.highlightCount > 0 || t.totalCount > 0)
        .take(12)
        .toList();

    if (topTags.isEmpty && _selectedTag == null) {
      return const SizedBox.shrink();
    }

    return HorizontalEdgeFadeMask(
      leftFadeWidth: 20,
      rightFadeWidth: 36,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            Icon(LucideIcons.filter, size: 14, color: palette.textMuted),
            const SizedBox(width: 8),
            _buildTagChip(
              palette: palette,
              label: '全部主题',
              selected: _selectedTag == null,
              onTap: () => _loadDashboard(tagOverride: null),
            ),
            for (final t in topTags) ...[
              const SizedBox(width: 6),
              _buildTagChip(
                palette: palette,
                label: '#${t.name} (${t.highlightCount > 0 ? t.highlightCount : t.totalCount})',
                selected: _selectedTag == t.key,
                onTap: () => _loadDashboard(tagOverride: t.key),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildTagChip({
    required ReaderPalette palette,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return FrostedGlassSurface(
      palette: palette,
      borderRadius: BorderRadius.circular(999),
      blurSigma: 16,
      showShadow: false,
      isSelected: selected,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? palette.accent : palette.textSecondary,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildErrorAlert(ReaderPalette palette, String err) {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: palette.danger.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: palette.danger.withValues(alpha: 0.4)),
      ),
      child: Text(err, style: TextStyle(fontSize: 13, color: palette.danger)),
    );
  }

  Widget _buildFocusedFlashcard(ReaderPalette palette, HighlightItem card) {
    final settings = ref.watch(settingsProvider);
    final hlColor = _highlightAccentColor(card.color);
    final fontFam = settings.fontFamily == 'sans' ? null : 'Georgia';

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 220),
      child: FrostedGlassSurface(
        key: ValueKey(card.id),
        palette: palette,
        borderRadius: BorderRadius.circular(20),
        blurSigma: 26,
        opacityBoost: 0.05,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Card Header: Session Counter, Color Badge & FSRS Memory State
            Container(
              padding: const EdgeInsets.fromLTRB(22, 16, 22, 14),
              decoration: BoxDecoration(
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
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 9, vertical: 3),
                        decoration: BoxDecoration(
                          color: hlColor.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                              color: hlColor.withValues(alpha: 0.55)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                color: hlColor,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              _highlightColorLabel(card.color),
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: palette.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      // Color switcher dots
                      for (final cName in const [
                        'yellow',
                        'green',
                        'blue',
                        'purple',
                        'pink',
                      ])
                        GestureDetector(
                          onTap: () => _saveCurrentNote(
                            overrideColor: cName,
                            silent: true,
                          ),
                          child: Container(
                            width: 14,
                            height: 14,
                            margin: const EdgeInsets.only(right: 5),
                            decoration: BoxDecoration(
                              color: _highlightAccentColor(cName),
                              shape: BoxShape.circle,
                              border: card.color == cName
                                  ? Border.all(
                                      color: palette.textPrimary, width: 2)
                                  : null,
                            ),
                          ),
                        ),
                    ],
                  ),
                  Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: palette.surfaceElevated,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          card.fsrsReps == 0
                              ? '首次复习 · 新卡片'
                              : '稳定度 ${card.fsrsStability.toStringAsFixed(1)}d · 难度 ${card.fsrsDifficulty.toStringAsFixed(1)} · 已温习 ${card.fsrsReps} 次',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: palette.textMuted,
                          ),
                        ),
                      ),
                      Text(
                        '${_cardIndex + 1} / ${_sessionCards.length}',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontFeatures: const [FontFeature.tabularFigures()],
                          fontWeight: FontWeight.w700,
                          color: palette.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            // Highlight Quote Body
            Padding(
              padding: const EdgeInsets.fromLTRB(26, 28, 26, 22),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.fromLTRB(18, 8, 12, 8),
                    decoration: BoxDecoration(
                      color: palette.highlightBg(card.color).withValues(
                            alpha: palette.isDark ? 0.16 : 0.24,
                          ),
                      borderRadius: const BorderRadius.horizontal(
                        right: Radius.circular(12),
                      ),
                      border: Border(
                        left: BorderSide(color: hlColor, width: 4),
                      ),
                    ),
                    child: card.text.contains('![')
                        ? NativeMarkdownView(
                            markdown: card.text,
                            palette: palette,
                            baseFontSize: settings.fontSize + 1.0,
                            lineHeight: 1.68,
                          )
                        : SelectableText(
                            card.text,
                            style: TextStyle(
                              fontSize: settings.fontSize + 1.5,
                              height: 1.72,
                              fontWeight: FontWeight.w500,
                              color: palette.textPrimary,
                              fontFamily: fontFam,
                            ),
                          ),
                  ),

                  const SizedBox(height: 20),

                  // Source Attribution + Jump to Origin Button
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 560),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(LucideIcons.bookMarked,
                                size: 15, color: palette.accent),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                [
                                  card.documentTitle?.trim().isNotEmpty == true
                                      ? '《${card.documentTitle}》'
                                      : '馆藏文档',
                                  if (card.documentAuthor?.trim().isNotEmpty ==
                                      true)
                                    card.documentAuthor!,
                                ].join(' · '),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                  color: palette.textSecondary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      ShadButton.outline(
                        size: ShadButtonSize.sm,
                        icon: const Icon(LucideIcons.locateFixed, size: 14),
                        onPressed: () => _handleJumpToOrigin(card),
                        child: const Text('定位回原文'),
                      ),
                    ],
                  ),

                  // Tags
                  if (card.tags.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: card.tags
                          .map(
                            (t) => Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: palette.surfaceElevated,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                '#$t',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: palette.textMuted,
                                ),
                              ),
                            ),
                          )
                          .toList(),
                    ),
                  ],

                  const SizedBox(height: 18),

                  // Inline Note Display / Editor
                  if (!_isEditingNote && card.note.trim().isEmpty)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: ShadButton.ghost(
                        size: ShadButtonSize.sm,
                        icon: const Icon(LucideIcons.pencilLine, size: 14),
                        onPressed: () {
                          setState(() => _isEditingNote = true);
                          Future.microtask(_noteFocusNode.requestFocus);
                        },
                        child: const Text('添加复习批注 / 闪卡思考...'),
                      ),
                    )
                  else if (!_isEditingNote)
                    InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () {
                        setState(() => _isEditingNote = true);
                        Future.microtask(_noteFocusNode.requestFocus);
                      },
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: palette.surfaceElevated.withValues(alpha: 0.7),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: palette.border),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(LucideIcons.messageSquareQuote,
                                size: 15, color: palette.accent),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                card.note,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  height: 1.5,
                                  color: palette.textPrimary,
                                ),
                              ),
                            ),
                            Icon(LucideIcons.pencil,
                                size: 13, color: palette.textMuted),
                          ],
                        ),
                      ),
                    )
                  else
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        ShadInput(
                          controller: _noteCtrl,
                          focusNode: _noteFocusNode,
                          minLines: 2,
                          maxLines: 5,
                          placeholder: const Text('输入你对这段划线的最新理解或联结...'),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            ShadButton.ghost(
                              size: ShadButtonSize.sm,
                              onPressed: () {
                                _noteCtrl.text = card.note;
                                setState(() => _isEditingNote = false);
                              },
                              child: const Text('取消'),
                            ),
                            const SizedBox(width: 6),
                            ShadButton(
                              size: ShadButtonSize.sm,
                              enabled: !_isSavingNote,
                              icon: const Icon(LucideIcons.check, size: 13),
                              onPressed: () => _saveCurrentNote(),
                              child: const Text('保存批注'),
                            ),
                          ],
                        ),
                      ],
                    ),
                ],
              ),
            ),

            // 4-Button FSRS v4.5 Spaced Repetition Bar
            Container(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 18),
              decoration: BoxDecoration(
                color: palette.surfaceElevated.withValues(alpha: 0.45),
                borderRadius:
                    const BorderRadius.vertical(bottom: Radius.circular(20)),
                border: Border(top: BorderSide(color: palette.border)),
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final buttons = [
                    _FsrsActionSpec(
                      label: '遗忘 (1)',
                      sub: '明日重现强化',
                      rating: 1,
                      action: 'again',
                      color: const Color(0xFFEF4444),
                    ),
                    _FsrsActionSpec(
                      label: '吃力 (2)',
                      sub: '短周期巩固',
                      rating: 2,
                      action: 'hard',
                      color: const Color(0xFFF59E0B),
                    ),
                    _FsrsActionSpec(
                      label: '记得 (3)',
                      sub: '标准记忆曲线',
                      rating: 3,
                      action: 'keep',
                      color: palette.accent,
                    ),
                    _FsrsActionSpec(
                      label: '熟稔 (4)',
                      sub: '长效飞跃间隔',
                      rating: 4,
                      action: 'easy',
                      color: const Color(0xFF10B981),
                    ),
                  ];

                  final cols = constraints.maxWidth >= 560 ? 4 : 2;
                  const gap = 10.0;
                  final btnW =
                      (constraints.maxWidth - gap * (cols - 1)) / cols;

                  return Wrap(
                    spacing: gap,
                    runSpacing: gap,
                    children: buttons.map((spec) {
                      return SizedBox(
                        width: btnW,
                        child: Material(
                          color: Colors.transparent,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(12),
                            onTap: _isSubmittingRating
                                ? null
                                : () => _submitFsrsRating(
                                      rating: spec.rating,
                                      action: spec.action,
                                    ),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 11),
                              decoration: BoxDecoration(
                                color: spec.color.withValues(
                                  alpha: palette.isDark ? 0.16 : 0.10,
                                ),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: spec.color.withValues(alpha: 0.55),
                                ),
                              ),
                              child: Column(
                                children: [
                                  Text(
                                    spec.label,
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w800,
                                      color: spec.color,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    spec.sub,
                                    style: TextStyle(
                                      fontSize: 11,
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
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCompletionOrEmptyStage(ReaderPalette palette) {
    final dash = _dashboard;
    final hasAnyHighlights = (dash?.totalHighlights ?? 0) > 0;
    const emerald = Color(0xFF10B981);

    return FrostedGlassSurface(
      palette: palette,
      borderRadius: BorderRadius.circular(20),
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 44),
      blurSigma: 24,
      opacityBoost: 0.05,
      customBorderColor:
          hasAnyHighlights ? emerald.withValues(alpha: 0.55) : null,
      child: Column(
        children: [
          Container(
            width: 62,
            height: 62,
            decoration: BoxDecoration(
              color: hasAnyHighlights
                  ? emerald.withValues(alpha: 0.16)
                  : palette.surfaceElevated,
              shape: BoxShape.circle,
            ),
            child: Icon(
              hasAnyHighlights ? LucideIcons.trophy : LucideIcons.sparkles,
              size: 30,
              color: hasAnyHighlights ? emerald : palette.textMuted,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            hasAnyHighlights
                ? '🎉 本轮每日回顾圆满达成！'
                : '当前尚无可用于间隔复习的划线卡片',
            style: TextStyle(
              fontSize: 19,
              fontWeight: FontWeight.w800,
              color: palette.textPrimary,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            hasAnyHighlights
                ? '今日已内化 ${dash?.todayReviewedCount ?? 0} 条精华笔记，连续打卡 ${dash?.streakDays ?? 0} 天。知识唯有反复提取方能生根。'
                : '在文章或双语视频字幕中选中金句添加划线，或前往设置中心一键导入旧版数据库。',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13.5,
              height: 1.55,
              color: palette.textSecondary,
            ),
          ),
          const SizedBox(height: 22),
          Wrap(
            spacing: 12,
            runSpacing: 10,
            alignment: WrapAlignment.center,
            children: [
              if (hasAnyHighlights)
                ShadButton(
                  icon: const Icon(LucideIcons.flame, size: 15),
                  onPressed: () => _loadDashboard(tagOverride: _selectedTag),
                  child: const Text('再来一组 FSRS 强化复习'),
                ),
              if (_selectedTag != null)
                ShadButton.outline(
                  icon: const Icon(LucideIcons.layers, size: 15),
                  onPressed: () => _loadDashboard(tagOverride: null),
                  child: const Text('返回全库复习'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MetricTileData {
  final String label;
  final String value;
  final String sub;
  final Color accent;

  const _MetricTileData({
    required this.label,
    required this.value,
    required this.sub,
    required this.accent,
  });
}

class _FsrsActionSpec {
  final String label;
  final String sub;
  final int rating;
  final String action;
  final Color color;

  const _FsrsActionSpec({
    required this.label,
    required this.sub,
    required this.rating,
    required this.action,
    required this.color,
  });
}
