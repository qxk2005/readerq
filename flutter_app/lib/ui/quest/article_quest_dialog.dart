import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:readerq_ffi/readerq_ffi.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../models/reader_models.dart';
import '../../services/reader_haptics.dart';
import '../../state/app_providers.dart';
import '../../theme/reader_theme.dart';
import '../agent/agent_visual_card.dart';
import '../common/masterpiece_glass.dart';

Future<void> showArticleQuestDialog(
  BuildContext context, {
  required String documentId,
  required String documentTitle,
  ValueChanged<int>? onJumpToSourceBlock,
}) async {
  await showReaderQFrostedBottomSheet<void>(
    context: context,
    maxWidth: 740,
    maxHeightFraction: 0.88,
    surfaceKey: const ValueKey('article_quest_sheet'),
    builder: (ctx) => _ArticleQuestDialog(
      documentId: documentId,
      documentTitle: documentTitle,
      onJumpToSourceBlock: onJumpToSourceBlock,
    ),
  );
}

class _ArticleQuestDialog extends ConsumerStatefulWidget {
  final String documentId;
  final String documentTitle;
  final ValueChanged<int>? onJumpToSourceBlock;

  const _ArticleQuestDialog({
    required this.documentId,
    required this.documentTitle,
    this.onJumpToSourceBlock,
  });

  @override
  ConsumerState<_ArticleQuestDialog> createState() =>
      _ArticleQuestDialogState();
}

class _ArticleQuestDialogState extends ConsumerState<_ArticleQuestDialog> {
  String _mode = 'native_rpg'; // native_rpg | codex_html5
  ArticleQuestModel? _quest;
  bool _isLoading = true;
  String _loadingStepText = '正在为你构建文章闯关试炼副本…';
  String? _errorMsg;
  void Function()? _cancelGen;
  StreamSubscription<Map<String, dynamic>>? _genSub;

  // Native RPG live gameplay state
  int _stageIdx = 0;
  int _questionIdx = 0;
  int _hp = 3;
  int _combo = 0;
  int _score = 0;
  String? _selectedOptionId;
  bool _answeredCurrent = false;
  bool _lastWasCorrect = false;
  bool _mistakeEnqueued = false;

  // Boss Feynman state
  final TextEditingController _bossAnswerCtrl = TextEditingController();
  bool _isEvaluatingBoss = false;
  String? _bossFeedback;
  int? _bossEarnedScore;
  bool _questFinished = false;

  // Victory badge generation
  GeneratedAssetModel? _victoryBadge;
  bool _isGeneratingBadge = false;

  // HTML5 Sandbox WebView
  WebViewController? _sandboxWebCtrl;

  @override
  void initState() {
    super.initState();
    _loadOrGenerateQuest(force: false);
  }

  @override
  void dispose() {
    _cancelGen?.call();
    _genSub?.cancel();
    _bossAnswerCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadOrGenerateQuest({required bool force}) async {
    _cancelGen?.call();
    await _genSub?.cancel();
    setState(() {
      _isLoading = true;
      _errorMsg = null;
      _questFinished = false;
      _stageIdx = 0;
      _questionIdx = 0;
      _hp = 3;
      _combo = 0;
      _score = 0;
      _selectedOptionId = null;
      _answeredCurrent = false;
      _bossFeedback = null;
      _bossEarnedScore = null;
      _loadingStepText = _mode == 'codex_html5'
          ? '正在召唤 Codex 智能体编写专属 HTML5 交互闯关沙盒…'
          : '正在提炼文章概念破冰、逻辑排雷与实战 Boss 关卡…';
    });

    try {
      final task =
          ReaderQCoreBridge.instance.invokeStream('generate_article_quest', {
        'document_id': widget.documentId,
        'mode': _mode,
        'force': force,
      });
      _cancelGen = task.cancel;
      _genSub = task.events.listen((evt) {
        if (!mounted) return;
        if (evt['event'] == 'tool_step') {
          final step = evt['step'] as Map<String, dynamic>?;
          final lbl = step?['label']?.toString();
          if (lbl != null && lbl.isNotEmpty) {
            setState(() => _loadingStepText = lbl);
          }
        }
      });

      final raw = await task.result as Map<String, dynamic>;
      if (!mounted) return;
      final q = ArticleQuestModel.fromJson(raw);
      WebViewController? webCtrl;
      if (q.mode == 'codex_html5' &&
          q.sandboxHtml != null &&
          q.sandboxHtml!.trim().isNotEmpty) {
        webCtrl = WebViewController()
          ..setJavaScriptMode(JavaScriptMode.unrestricted)
          ..loadHtmlString(q.sandboxHtml!);
      }
      setState(() {
        _quest = q;
        _sandboxWebCtrl = webCtrl;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMsg = e.toString();
      });
    }
  }

  QuestStageModel? get _curStage {
    final q = _quest;
    if (q == null || _stageIdx >= q.stages.length) return null;
    return q.stages[_stageIdx];
  }

  QuestQuestionModel? get _curQuestion {
    final st = _curStage;
    if (st == null || _questionIdx >= st.questions.length) return null;
    return st.questions[_questionIdx];
  }

  Future<void> _submitChoice(QuestQuestionModel q, String optId) async {
    if (_answeredCurrent) return;
    final isCorrect =
        (q.correctOptionId ?? '').trim().toUpperCase() == optId.toUpperCase();
    ReaderHaptics.lightTap();

    int gained = 0;
    int nextCombo = _combo;
    int nextHp = _hp;
    if (isCorrect) {
      nextCombo += 1;
      gained = 15 + (nextCombo > 1 ? (nextCombo - 1) * 5 : 0);
    } else {
      nextCombo = 0;
      nextHp = (_hp - 1).clamp(0, 3);
    }

    setState(() {
      _selectedOptionId = optId;
      _answeredCurrent = true;
      _lastWasCorrect = isCorrect;
      _combo = nextCombo;
      _hp = nextHp;
      _score += gained;
      _mistakeEnqueued = false;
    });

    // Automatically enqueue wrong answer into FSRS Spaced Repetition!
    if (!isCorrect && q.sourceQuote.trim().isNotEmpty) {
      try {
        await ReaderQCoreBridge.instance.call('enqueue_quest_mistake_fsrs', {
          'document_id': widget.documentId,
          'quote': q.sourceQuote,
          'explanation': q.explanation,
          'question_prompt': q.prompt,
          'block_index': q.sourceBlockIndex,
        });
        ref.read(libraryRefreshTickProvider.notifier).state++;
        if (mounted) {
          setState(() => _mistakeEnqueued = true);
        }
      } catch (_) {}
    }
  }

  Future<void> _submitBossAnswer(QuestQuestionModel q) async {
    final ans = _bossAnswerCtrl.text.trim();
    if (ans.isEmpty || _isEvaluatingBoss) return;
    setState(() => _isEvaluatingBoss = true);
    try {
      final task =
          ReaderQCoreBridge.instance.invokeStream('evaluate_boss_feynman', {
        'prompt': q.prompt,
        'answer': ans,
        'source_quote': q.sourceQuote,
        'rubric_points': q.rubricPoints,
      });
      final res = await task.result as Map<String, dynamic>;
      if (!mounted) return;
      final earned = (res['score'] as num?)?.toInt() ?? 30;
      final feedback = (res['feedback'] ?? '点评完成').toString();
      setState(() {
        _isEvaluatingBoss = false;
        _answeredCurrent = true;
        _lastWasCorrect = (res['passed'] != false);
        _bossEarnedScore = earned;
        _bossFeedback = feedback;
        _score = (_score + earned).clamp(0, 120);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isEvaluatingBoss = false;
        _bossFeedback = '判分遇到问题：$e';
      });
    }
  }

  Future<void> _advanceNext() async {
    final q = _quest;
    final st = _curStage;
    if (q == null || st == null) return;

    if (_questionIdx + 1 < st.questions.length) {
      setState(() {
        _questionIdx += 1;
        _selectedOptionId = null;
        _answeredCurrent = false;
        _bossFeedback = null;
      });
      return;
    }

    if (_stageIdx + 1 < q.stages.length) {
      setState(() {
        _stageIdx += 1;
        _questionIdx = 0;
        _selectedOptionId = null;
        _answeredCurrent = false;
        _bossFeedback = null;
      });
      return;
    }

    // Victory! Record score & rarity in SQLite
    final rarity = _score >= 85 ? 'SSR' : (_score >= 60 ? 'SR' : 'R');
    await ReaderQCoreBridge.instance.call('record_quest_score', {
      'quest_id': q.id,
      'score': _score,
      'rarity': rarity,
    });
    if (!mounted) return;
    setState(() {
      _questFinished = true;
    });
  }

  Future<void> _mintVictoryBadge() async {
    final q = _quest;
    if (q == null || _isGeneratingBadge) return;
    setState(() => _isGeneratingBadge = true);
    try {
      final rarity = _score >= 85 ? 'SSR' : (_score >= 60 ? 'SR' : 'R');
      final task =
          ReaderQCoreBridge.instance.invokeStream('generate_visual_asset', {
        'document_id': widget.documentId,
        'asset_type': 'quest_badge',
        'title': '[$rarity 通关勋章] ${q.title}',
        'context_text': widget.documentTitle,
        'user_prompt': '生成一枚象征征服《${widget.documentTitle}》的 $rarity 级通关荣耀徽章',
      });
      final res = await task.result as Map<String, dynamic>;
      if (!mounted) return;
      final badge = GeneratedAssetModel.fromJson(res);
      if (badge.ossUrl != null) {
        await ReaderQCoreBridge.instance.call('record_quest_score', {
          'quest_id': q.id,
          'score': _score,
          'rarity': rarity,
          'badge_url': badge.ossUrl,
        });
      }
      setState(() {
        _isGeneratingBadge = false;
        _victoryBadge = badge;
      });
    } catch (_) {
      if (mounted) setState(() => _isGeneratingBadge = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Top Game HUD Bar (2 clean rows: Title + Actions on Row 1, Equal-width Segmented Pill on Row 2)
        Container(
          padding: const EdgeInsets.fromLTRB(16, 4, 10, 10),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: palette.border)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(LucideIcons.swords, size: 17, color: palette.accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _quest?.title ?? '文章闯关试炼',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: palette.textPrimary,
                      ),
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: '重新生成关卡',
                    onPressed: _isLoading
                        ? null
                        : () => _loadOrGenerateQuest(force: true),
                    icon: Icon(LucideIcons.refreshCw,
                        size: 15, color: palette.textSecondary),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icon(LucideIcons.x,
                        size: 18, color: palette.textSecondary),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: palette.surfaceElevated.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(color: palette.border),
                ),
                child: Row(
                  children: [
                    for (final tab in const [
                      ('native_rpg', '⚔️ 原生进阶副本'),
                      ('codex_html5', '🕹️ HTML5 交互沙盒'),
                    ])
                      Expanded(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            if (_mode != tab.$1) {
                              ReaderHaptics.selectionTick();
                              setState(() => _mode = tab.$1);
                              _loadOrGenerateQuest(force: false);
                            }
                          },
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 160),
                            padding: const EdgeInsets.symmetric(vertical: 6.5),
                            decoration: BoxDecoration(
                              color: _mode == tab.$1
                                  ? palette.accentSoft
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: _mode == tab.$1
                                    ? palette.accent.withValues(alpha: 0.5)
                                    : Colors.transparent,
                              ),
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              tab.$2,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: _mode == tab.$1
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: _mode == tab.$1
                                    ? palette.accent
                                    : palette.textSecondary,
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
        ),

        // Main Stage
        Expanded(
          child: _isLoading
              ? _buildLoadingView(palette)
              : _errorMsg != null
                  ? _buildErrorView(palette)
                  : _mode == 'codex_html5'
                      ? _buildHtml5SandboxView(palette)
                      : _questFinished
                          ? _buildVictoryScreen(palette)
                          : _buildNativeRpgStage(palette),
        ),
      ],
    );
  }

  Widget _buildLoadingView(ReaderPalette palette) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: palette.accent),
            const SizedBox(height: 16),
            Text(
              _loadingStepText,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: palette.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '每道关卡均绑定原文段落溯源，错题将自动纳入 FSRS 记忆复习队列',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: palette.textSecondary),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildErrorView(ReaderPalette palette) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(LucideIcons.circleAlert,
                size: 32, color: Color(0xFFEF4444)),
            const SizedBox(height: 12),
            Text(
              _errorMsg!,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: palette.textPrimary),
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: () => _loadOrGenerateQuest(force: true),
              icon: const Icon(LucideIcons.refreshCw, size: 15),
              label: const Text('重试生成'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHtml5SandboxView(ReaderPalette palette) {
    if (_sandboxWebCtrl == null) {
      return Center(
        child: FilledButton.icon(
          onPressed: () => _loadOrGenerateQuest(force: true),
          icon: const Icon(LucideIcons.sparkles, size: 16),
          label: const Text('召唤 Codex 生成单文件 HTML5 交互游戏'),
        ),
      );
    }
    return Column(
      children: [
        if (_quest?.sandboxOssUrl != null)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            color: palette.surfaceElevated,
            child: Text(
              '☁️ 该 HTML5 交互微游戏已自动同步至阿里云 OSS，手机与平板打开本文即可直接畅玩！',
              style: TextStyle(fontSize: 11.5, color: palette.textSecondary),
            ),
          ),
        Expanded(child: WebViewWidget(controller: _sandboxWebCtrl!)),
      ],
    );
  }

  Widget _buildNativeRpgStage(ReaderPalette palette) {
    final stage = _curStage;
    final q = _curQuestion;
    if (stage == null || q == null) {
      return _buildVictoryScreen(palette);
    }

    final isBoss = q.kind == 'boss_feynman';

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        // Live HP / Combo / Score Strip
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: palette.surfaceElevated,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: palette.border),
          ),
          child: Row(
            children: [
              Text(
                List.generate(3, (i) => i < _hp ? '❤️' : '🖤').join(' '),
                style: const TextStyle(fontSize: 14),
              ),
              const SizedBox(width: 14),
              if (_combo > 1)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF59E0B).withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '🔥 $_combo 连击',
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFFD97706),
                    ),
                  ),
                ),
              const Spacer(),
              Text(
                '关卡 ${_stageIdx + 1}/${_quest!.stages.length} · 得分 $_score',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: palette.accent,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // Stage Banner
        Text(
          stage.title,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w800,
            color: isBoss ? const Color(0xFFD97706) : palette.accent,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          q.prompt,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            height: 1.48,
            color: palette.textPrimary,
          ),
        ),
        const SizedBox(height: 16),

        if (isBoss) ...[
          TextField(
            controller: _bossAnswerCtrl,
            minLines: 4,
            maxLines: 7,
            enabled: !_answeredCurrent,
            style: TextStyle(fontSize: 14, color: palette.textPrimary),
            decoration: InputDecoration(
              hintText: '用你自己的话写出实战推演方案或费曼解释（AI 考官将根据原文要点实时判分点评）…',
              filled: true,
              fillColor: palette.surfaceElevated,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide(color: palette.border),
              ),
            ),
          ),
          const SizedBox(height: 12),
          if (!_answeredCurrent)
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                onPressed:
                    _isEvaluatingBoss ? null : () => _submitBossAnswer(q),
                icon: _isEvaluatingBoss
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white),
                      )
                    : const Icon(LucideIcons.flame, size: 16),
                label: Text(_isEvaluatingBoss ? 'Boss 判分中…' : '提交实战方案'),
              ),
            ),
        ] else ...[
          for (final opt in q.options)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: _answeredCurrent ? null : () => _submitChoice(q, opt.id),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: !_answeredCurrent
                        ? palette.surfaceElevated
                        : (opt.id.toUpperCase() ==
                                (q.correctOptionId ?? '').toUpperCase()
                            ? const Color(0xFF10B981).withValues(alpha: 0.15)
                            : (_selectedOptionId == opt.id
                                ? const Color(0xFFEF4444)
                                    .withValues(alpha: 0.14)
                                : palette.surfaceElevated)),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: !_answeredCurrent
                          ? palette.border
                          : (opt.id.toUpperCase() ==
                                  (q.correctOptionId ?? '').toUpperCase()
                              ? const Color(0xFF10B981)
                              : (_selectedOptionId == opt.id
                                  ? const Color(0xFFEF4444)
                                  : palette.border)),
                      width: 1.4,
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 24,
                        height: 24,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: palette.surface,
                          shape: BoxShape.circle,
                          border: Border.all(color: palette.border),
                        ),
                        child: Text(
                          opt.id,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            color: palette.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              opt.label,
                              style: TextStyle(
                                fontSize: 14,
                                height: 1.45,
                                color: palette.textPrimary,
                              ),
                            ),
                            if (_answeredCurrent &&
                                opt.feedback.trim().isNotEmpty &&
                                (_selectedOptionId == opt.id ||
                                    opt.id.toUpperCase() ==
                                        (q.correctOptionId ?? '')
                                            .toUpperCase())) ...[
                              const SizedBox(height: 5),
                              Text(
                                opt.feedback,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: palette.textSecondary,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],

        // Answer Explanation & Provenance Jump Card
        if (_answeredCurrent) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: palette.surfaceElevated,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: _lastWasCorrect
                    ? const Color(0xFF10B981).withValues(alpha: 0.5)
                    : const Color(0xFFF59E0B).withValues(alpha: 0.5),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      _lastWasCorrect
                          ? LucideIcons.circleCheck
                          : LucideIcons.lightbulb,
                      size: 16,
                      color: _lastWasCorrect
                          ? const Color(0xFF10B981)
                          : const Color(0xFFF59E0B),
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        isBoss
                            ? 'Boss 考官判分：+${_bossEarnedScore ?? 0} 分'
                            : (_lastWasCorrect
                                ? '回答正确！洞察敏锐'
                                : '差一点点！错题已自动纳入 FSRS 间隔复习队列'),
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: palette.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  _bossFeedback ?? q.explanation,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.48,
                    color: palette.textSecondary,
                  ),
                ),
                if (q.sourceQuote.trim().isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    '原文依据：“${q.sourceQuote}”',
                    style: TextStyle(
                      fontSize: 12,
                      fontStyle: FontStyle.italic,
                      color: palette.textMuted,
                    ),
                  ),
                ],
                if (_mistakeEnqueued) ...[
                  const SizedBox(height: 6),
                  const Text(
                    '🧠 已将该盲点段落创建为珊瑚红复习划线并加入 FSRS 记忆曲线',
                    style: TextStyle(fontSize: 11.5, color: Color(0xFF059669)),
                  ),
                ],
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    if (q.sourceBlockIndex != null &&
                        widget.onJumpToSourceBlock != null)
                      TextButton.icon(
                        onPressed: () {
                          Navigator.of(context).pop();
                          widget.onJumpToSourceBlock!(q.sourceBlockIndex!);
                        },
                        icon: const Icon(LucideIcons.locateFixed, size: 14),
                        label: Text(
                          '定位原文第 ${q.sourceBlockIndex! + 1} 段',
                          style: const TextStyle(fontSize: 12),
                        ),
                      )
                    else
                      const SizedBox.shrink(),
                    FilledButton.icon(
                      onPressed: _advanceNext,
                      icon: const Icon(LucideIcons.arrowRight, size: 15),
                      label: const Text('继续下一关'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildVictoryScreen(ReaderPalette palette) {
    final rarity = _score >= 85 ? 'SSR' : (_score >= 60 ? 'SR' : 'R');
    final accentColor = rarity == 'SSR'
        ? const Color(0xFFF59E0B)
        : (rarity == 'SR' ? const Color(0xFF8B5CF6) : const Color(0xFF10B981));

    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            decoration: BoxDecoration(
              color: accentColor.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: accentColor),
            ),
            child: Text(
              '✦ $rarity 级通关评价 · 总分 $_score',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                color: accentColor,
              ),
            ),
          ),
        ),
        const SizedBox(height: 14),
        Text(
          '恭喜通关《${widget.documentTitle}》！',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w800,
            color: palette.textPrimary,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          '你已完成从核心概念破冰、逻辑陷阱排雷到实战费曼迁移的完整闭环，通关记录将在同步时自动共享至六端。',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 13, color: palette.textSecondary),
        ),
        const SizedBox(height: 18),
        if (_victoryBadge != null)
          AgentVisualCard(asset: _victoryBadge!)
        else
          Center(
            child: FilledButton.tonalIcon(
              onPressed: _isGeneratingBadge ? null : _mintVictoryBadge,
              icon: _isGeneratingBadge
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(LucideIcons.award, size: 16),
              label: Text(
                  _isGeneratingBadge ? '正在铸造通关勋章…' : '🏅 铸造专属 $rarity 通关徽章'),
            ),
          ),
        const SizedBox(height: 18),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            OutlinedButton.icon(
              onPressed: () {
                setState(() => _mode = 'codex_html5');
                _loadOrGenerateQuest(force: false);
              },
              icon: const Icon(LucideIcons.gamepad2, size: 15),
              label: const Text('体验 Codex HTML5 交互沙盒模式'),
            ),
            const SizedBox(width: 12),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('返回阅读器'),
            ),
          ],
        ),
      ],
    );
  }
}
