import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:readerq_ffi/readerq_ffi.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/reader_models.dart';
import '../../services/reader_haptics.dart';
import '../../state/app_providers.dart';
import '../../theme/reader_theme.dart';
import '../common/masterpiece_glass.dart';
import '../reader/inspector_panels.dart' show pendingGhostReaderPromptProvider;
import 'agent_visual_card.dart' show showSafeReaderToast;

/// Notifies Home Feed & Reading Pane whenever WorkTopics are updated.
final workTopicsVersionProvider = StateProvider<int>((ref) => 0);

typedef WorkRadarTopicArticles = ({
  WorkTopicModel topic,
  List<WorkRecommendationModel> articles,
});

final workRadarTopicIdProvider = StateProvider<String?>((ref) => null);

final workRadarRecommendationsProvider =
    FutureProvider<List<WorkRadarTopicArticles>>((ref) async {
  ref.watch(workTopicsVersionProvider);
  ref.watch(libraryRefreshTickProvider);
  await ref.watch(coreBootstrapProvider.future);
  if (!ReaderQCoreBridge.instance.isInitialized) return const [];
  final raw = await ReaderQCoreBridge.instance.call(
    'browse_work_topic_articles',
    {'limit_per_topic': 24},
  ) as List<dynamic>;
  return raw.cast<Map<String, dynamic>>().map((entry) {
    final articles = (entry['articles'] as List<dynamic>)
        .cast<Map<String, dynamic>>()
        .map(WorkRecommendationModel.fromJson)
        .toList();
    return (
      topic: WorkTopicModel.fromJson(entry['topic'] as Map<String, dynamic>),
      articles: articles,
    );
  }).toList();
});

String? activeWorkRadarTopicId(
  List<WorkRadarTopicArticles> groups,
  String? topicId,
) =>
    groups.any((group) => group.topic.id == topicId) ? topicId : null;

Iterable<WorkRecommendationModel> workRadarArticles(
  List<WorkRadarTopicArticles> groups,
  String? topicId,
) sync* {
  if (topicId != null) {
    final group = groups.where((group) => group.topic.id == topicId).firstOrNull;
    if (group != null) yield* group.articles;
    return;
  }

  // Give each topic a turn in the overview. An article may appear in multiple
  // topic lists, but only takes up one slot in the overview.
  final queues = groups.map((group) => group.articles.iterator).toList();
  final seen = <String>{};
  while (queues.isNotEmpty) {
    final remaining = <Iterator<WorkRecommendationModel>>[];
    for (final queue in queues) {
      while (queue.moveNext()) {
        if (!seen.add(queue.current.document.id)) continue;
        remaining.add(queue);
        yield queue.current;
        break;
      }
    }
    queues
      ..clear()
      ..addAll(remaining);
  }
}

class WorkRadarTopicPicker extends ConsumerWidget {
  final List<WorkRadarTopicArticles> groups;
  final bool compactGlassCapsule;
  final VoidCallback? onOpenManageTopics;

  static const String _manageTopicsActionValue = '__readerq_manage_topics__';

  const WorkRadarTopicPicker({
    super.key,
    required this.groups,
    this.compactGlassCapsule = false,
    this.onOpenManageTopics,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = ref.watch(paletteProvider);
    final current = activeWorkRadarTopicId(
      groups,
      ref.watch(workRadarTopicIdProvider),
    );
    final currentGroup =
        groups.where((group) => group.topic.id == current).firstOrNull;
    final labelText = currentGroup?.topic.title ?? '全部课题';
    final pillContent = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            labelText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: compactGlassCapsule ? 11.5 : 12,
              fontWeight:
                  compactGlassCapsule ? FontWeight.w600 : FontWeight.w700,
              color: compactGlassCapsule
                  ? const Color(0xFFFCFBF9)
                  : palette.textPrimary,
            ),
          ),
        ),
        const SizedBox(width: 4),
        Icon(
          LucideIcons.chevronDown,
          size: compactGlassCapsule ? 13 : 14,
          color:
              compactGlassCapsule ? const Color(0xFFEAE4DC) : palette.accent,
        ),
      ],
    );

    return PopupMenuButton<String>(
      key: const ValueKey('work_radar_topic_picker'),
      tooltip: '切换课题',
      position: PopupMenuPosition.under,
      initialValue: current ?? '',
      onSelected: (id) {
        if (id == _manageTopicsActionValue) {
          onOpenManageTopics?.call();
          return;
        }
        ref.read(workRadarTopicIdProvider.notifier).state =
            id.isEmpty ? null : id;
      },
      itemBuilder: (context) => [
        CheckedPopupMenuItem(
          value: '',
          checked: current == null,
          child: const Text('全部课题'),
        ),
        for (final group in groups)
          CheckedPopupMenuItem(
            value: group.topic.id,
            checked: current == group.topic.id,
            child: Text(group.topic.title),
          ),
        if (onOpenManageTopics != null) ...[
          const PopupMenuDivider(height: 8),
          PopupMenuItem<String>(
            value: _manageTopicsActionValue,
            child: Row(
              children: [
                Icon(
                  LucideIcons.slidersHorizontal,
                  size: 14,
                  color: palette.accent,
                ),
                const SizedBox(width: 8),
                Text('管理课题 (${groups.length})'),
              ],
            ),
          ),
        ],
      ],
      child: compactGlassCapsule
          ? ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 136),
              child: HomeDarkGlassCapsule(
                palette: palette,
                glassEnabled: true,
                child: pillContent,
              ),
            )
          : Container(
              constraints: const BoxConstraints(minHeight: 28),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: palette.surfaceElevated,
                border: Border.all(color: palette.border),
                borderRadius: BorderRadius.circular(kHomePillCornerRadius),
              ),
              child: pillContent,
            ),
    );
  }
}

/// Lightweight count of active WorkTopics for the circular museum header indicator dot.
final activeWorkTopicCountProvider = FutureProvider<int>((ref) async {
  ref.watch(workTopicsVersionProvider);
  if (!ReaderQCoreBridge.instance.isInitialized) return 0;
  try {
    final raw = await ReaderQCoreBridge.instance.call(
      'list_work_topics',
      {'active_only': true},
    ) as List<dynamic>;
    return raw.length;
  } catch (_) {
    return 0;
  }
});

Future<void> showWorkTopicsBoardDialog(BuildContext context) async {
  await showReaderQFrostedBottomSheet<void>(
    context: context,
    maxWidth: 620,
    maxHeightFraction: 0.84,
    surfaceKey: const ValueKey('work_topics_board_sheet'),
    builder: (ctx) => const _WorkTopicsBoardDialog(),
  );
}

class _WorkTopicsBoardDialog extends ConsumerStatefulWidget {
  const _WorkTopicsBoardDialog();

  @override
  ConsumerState<_WorkTopicsBoardDialog> createState() =>
      _WorkTopicsBoardDialogState();
}

class _WorkTopicsBoardDialogState
    extends ConsumerState<_WorkTopicsBoardDialog> {
  List<WorkTopicModel> _topics = const [];
  List<WorkRecommendationModel> _externalFrontier = const [];
  final Set<String> _savedUrls = <String>{};
  bool _isLoading = true;
  bool _isAutoSensing = false;
  bool _isDiscoveringExternal = false;
  String? _statusMsg;

  final TextEditingController _titleCtrl = TextEditingController();
  final TextEditingController _descCtrl = TextEditingController();
  final TextEditingController _kwCtrl = TextEditingController();
  bool _showComposer = false;

  @override
  void initState() {
    super.initState();
    _loadTopics();
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _descCtrl.dispose();
    _kwCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadTopics() async {
    if (!ReaderQCoreBridge.instance.isInitialized) {
      if (mounted) setState(() => _isLoading = false);
      return;
    }
    try {
      final raw = await ReaderQCoreBridge.instance.call(
        'list_work_topics',
        {'active_only': false},
      ) as List<dynamic>;
      if (!mounted) return;
      setState(() {
        _topics = raw
            .map((e) => WorkTopicModel.fromJson(e as Map<String, dynamic>))
            .where((t) => t.status != 'archived')
            .toList();
        _isLoading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _addManualTopic() async {
    final title = _titleCtrl.text.trim();
    if (title.isEmpty) return;
    final kws = _kwCtrl.text
        .split(RegExp(r'[,，、;\s]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    await ReaderQCoreBridge.instance.call('upsert_work_topic', {
      'title': title,
      'description': _descCtrl.text.trim(),
      'keywords': kws,
      'source_type': 'manual',
      'priority': 5,
      'status': 'active',
    });
    _titleCtrl.clear();
    _descCtrl.clear();
    _kwCtrl.clear();
    setState(() => _showComposer = false);
    ref.read(workTopicsVersionProvider.notifier).state++;
    await _loadTopics();
  }

  Future<void> _deleteTopic(String id) async {
    await ReaderQCoreBridge.instance.call('delete_work_topic', {'id': id});
    ref.read(workTopicsVersionProvider.notifier).state++;
    await _loadTopics();
  }

  Future<void> _autoSenseFromEcosystem() async {
    if (_isAutoSensing) return;
    setState(() {
      _isAutoSensing = true;
      _statusMsg = '正在从本机 Codex 会话、授权目录、外部 MCP 与近期划线提炼课题画像…';
    });
    try {
      final task = ReaderQCoreBridge.instance.invokeStream(
        'refresh_work_profile',
        {'force': true},
      );
      await task.result;
      ref.read(workTopicsVersionProvider.notifier).state++;
      await _loadTopics();
      if (!mounted) return;
      setState(() {
        _isAutoSensing = false;
        _statusMsg = '✅ 已自动更新当前研究与工作课题画像（脱敏摘要将在同步时共享至多端）！';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isAutoSensing = false;
        _statusMsg = '自动感知遇到问题：$e';
      });
    }
  }

  Future<void> _discoverExternalFrontier([String? topicId]) async {
    if (_isDiscoveringExternal) return;
    setState(() {
      _isDiscoveringExternal = true;
      _statusMsg = '正在召唤智能体联网搜寻与你课题相关的高价值前沿论文与技术文章…';
    });
    try {
      final task = ReaderQCoreBridge.instance.invokeStream(
        'discover_external_work_articles',
        {'topic_id': topicId},
      );
      final raw = await task.result as List<dynamic>;
      if (!mounted) return;
      final list = raw
          .map((e) =>
              WorkRecommendationModel.fromJson(e as Map<String, dynamic>))
          .toList();
      setState(() {
        _isDiscoveringExternal = false;
        _externalFrontier = list;
        _statusMsg = list.isEmpty
            ? '暂未找到新的库外候选文章，请尝试补充课题关键词后再试。'
            : '🌐 已为你寻获 ${list.length} 篇库外前沿资料，可一键存入 Readwise 精读！';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isDiscoveringExternal = false;
        _statusMsg = '拓展寻源失败：$e';
      });
    }
  }

  Future<void> _saveExternalToReadwise(WorkRecommendationModel item) async {
    final url = item.externalUrl;
    if (url == null || url.isEmpty || _savedUrls.contains(url)) return;
    setState(() => _savedUrls.add(url));
    try {
      final task =
          ReaderQCoreBridge.instance.invokeStream('save_url', {'url': url});
      await task.result;
      ref.read(libraryRefreshTickProvider.notifier).state++;
      if (mounted) {
        showSafeReaderToast(context, '✅ 已收录至 Readwise：《${item.document.title}》');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _savedUrls.remove(url));
        showSafeReaderToast(context, '收录失败：$e');
      }
    }
  }

  Widget _buildTopActionPill({
    required ReaderPalette palette,
    required IconData icon,
    required String label,
    required VoidCallback? onTap,
    bool primary = false,
    bool busy = false,
  }) {
    final disabled = onTap == null;
    final bg = primary
        ? palette.accent
        : palette.surfaceElevated.withValues(alpha: disabled ? 0.35 : 0.68);
    final fg = primary
        ? palette.onAccent
        : (disabled ? palette.textMuted : palette.textPrimary);

    return Expanded(
      child: Opacity(
        opacity: disabled && primary ? 0.5 : 1.0,
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8.5),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: primary ? palette.accent : palette.border,
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (busy)
                  SizedBox(
                    width: 13,
                    height: 13,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.8,
                      color: fg,
                    ),
                  )
                else
                  Icon(
                    icon,
                    size: 13.5,
                    color: primary
                        ? fg
                        : (disabled ? palette.textMuted : palette.accent),
                  ),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: fg,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Compact 1-line Frosted Sheet Header
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 6, 12, 10),
          child: Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: palette.accentSoft,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(LucideIcons.target, size: 16, color: palette.accent),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '研究与工作课题',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w800,
                        color: palette.textPrimary,
                      ),
                    ),
                    Text(
                      '联动精选推荐、禅读攻坚与正文灵犀导读',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.8,
                        color: palette.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: () => Navigator.of(context).pop(),
                icon: Icon(LucideIcons.x,
                    size: 18, color: palette.textSecondary),
              ),
            ],
          ),
        ),
        Divider(height: 1, color: palette.border),

        // Symmetrical Single-Row 3-Pill Toolbar (NEVER wraps onto awkward multi-lines!)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: [
              _buildTopActionPill(
                palette: palette,
                icon: _showComposer ? LucideIcons.chevronUp : LucideIcons.plus,
                label: '新建课题',
                primary: true,
                onTap: () => setState(() => _showComposer = !_showComposer),
              ),
              const SizedBox(width: 7),
              _buildTopActionPill(
                palette: palette,
                icon: LucideIcons.sparkles,
                label: '智能感知',
                busy: _isAutoSensing,
                onTap: _isAutoSensing ? null : _autoSenseFromEcosystem,
              ),
              const SizedBox(width: 7),
              _buildTopActionPill(
                palette: palette,
                icon: LucideIcons.globe,
                label: '库外寻源',
                busy: _isDiscoveringExternal,
                onTap: _isDiscoveringExternal || _topics.isEmpty
                    ? null
                    : () => _discoverExternalFrontier(),
              ),
            ],
          ),
        ),

        if (_statusMsg != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: palette.surfaceElevated.withValues(alpha: 0.62),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: palette.border),
              ),
              child: Text(
                _statusMsg!,
                style: TextStyle(fontSize: 12, color: palette.textSecondary),
              ),
            ),
          ),

        if (_showComposer)
          Container(
            margin: const EdgeInsets.fromLTRB(16, 6, 16, 8),
            padding: const EdgeInsets.all(13),
            decoration: BoxDecoration(
              color: palette.surfaceElevated.withValues(alpha: 0.65),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: palette.accent.withValues(alpha: 0.45)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ShadInput(
                  controller: _titleCtrl,
                  placeholder: const Text('课题名称（如：多模态 Agent 评估 / Rust 存储优化）'),
                ),
                const SizedBox(height: 8),
                ShadInput(
                  controller: _descCtrl,
                  maxLines: 2,
                  placeholder: const Text('关注的核心问题或目标（可选）'),
                ),
                const SizedBox(height: 8),
                ShadInput(
                  controller: _kwCtrl,
                  placeholder: const Text('检索关键词，逗号分隔（如：Agent, RAG, MCP）'),
                ),
                const SizedBox(height: 10),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    ShadButton.ghost(
                      size: ShadButtonSize.sm,
                      onPressed: () => setState(() => _showComposer = false),
                      child: const Text('取消'),
                    ),
                    const SizedBox(width: 8),
                    ShadButton(
                      size: ShadButtonSize.sm,
                      onPressed: _addManualTopic,
                      child: const Text('保存课题'),
                    ),
                  ],
                ),
              ],
            ),
          ),

        Flexible(
          child: _isLoading
              ? const Padding(
                  padding: EdgeInsets.all(28),
                  child: Center(child: CircularProgressIndicator()),
                )
              : ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 14),
                  children: [
                    if (_topics.isEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 20, vertical: 24),
                        decoration: BoxDecoration(
                          color: palette.surfaceElevated.withValues(alpha: 0.52),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: palette.border),
                        ),
                        child: Column(
                          children: [
                            Icon(LucideIcons.compass,
                                size: 26, color: palette.accent),
                            const SizedBox(height: 10),
                            Text(
                              '尚未添加活跃课题',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: palette.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '点击上方「新建课题」手动添加，或点击「智能感知」自动提炼近期关注方向。',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12.2,
                                height: 1.45,
                                color: palette.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    for (final t in _topics)
                      Container(
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.all(13),
                        decoration: BoxDecoration(
                          color: palette.surfaceElevated.withValues(alpha: 0.58),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: palette.border),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 7, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: t.sourceType == 'manual'
                                        ? palette.accentSoft
                                        : const Color(0xFF8B5CF6)
                                            .withValues(alpha: 0.15),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    t.sourceType == 'manual' ? '📌 置顶' : '⚡ 感知',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: t.sourceType == 'manual'
                                          ? palette.accent
                                          : const Color(0xFF8B5CF6),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    t.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13.8,
                                      fontWeight: FontWeight.w700,
                                      color: palette.textPrimary,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  tooltip: '拓展寻源',
                                  onPressed: _isDiscoveringExternal
                                      ? null
                                      : () => _discoverExternalFrontier(t.id),
                                  icon: Icon(LucideIcons.globe,
                                      size: 15, color: palette.accent),
                                ),
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  tooltip: '移除课题',
                                  onPressed: () => _deleteTopic(t.id),
                                  icon: Icon(LucideIcons.trash2,
                                      size: 15, color: palette.textMuted),
                                ),
                              ],
                            ),
                            if (t.description.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                t.description,
                                style: TextStyle(
                                  fontSize: 12.2,
                                  color: palette.textSecondary,
                                ),
                              ),
                            ],
                            if (t.keywords.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 6,
                                runSpacing: 5,
                                children: [
                                  for (final kw in t.keywords)
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 8, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: palette.surface
                                            .withValues(alpha: 0.65),
                                        borderRadius: BorderRadius.circular(6),
                                        border:
                                            Border.all(color: palette.border),
                                      ),
                                      child: Text(
                                        '#$kw',
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: palette.textSecondary,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                    if (_externalFrontier.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Text(
                        '🌐 库外前沿推荐',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          color: palette.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      for (final ext in _externalFrontier)
                        Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color:
                                palette.surfaceElevated.withValues(alpha: 0.62),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                                color: palette.accent.withValues(alpha: 0.4)),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      ext.document.title,
                                      style: TextStyle(
                                        fontSize: 13.2,
                                        fontWeight: FontWeight.w700,
                                        color: palette.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      '🎯 ${ext.matchedTopicTitle} · ${ext.reason}',
                                      style: TextStyle(
                                        fontSize: 11.8,
                                        color: palette.accent,
                                      ),
                                    ),
                                    if ((ext.document.summary ?? '')
                                        .isNotEmpty) ...[
                                      const SizedBox(height: 4),
                                      Text(
                                        ext.document.summary!,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11.8,
                                          color: palette.textSecondary,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Column(
                                children: [
                                  ShadButton.outline(
                                    size: ShadButtonSize.sm,
                                    onPressed:
                                        _savedUrls.contains(ext.externalUrl)
                                            ? null
                                            : () => _saveExternalToReadwise(ext),
                                    child: Text(
                                      _savedUrls.contains(ext.externalUrl)
                                          ? '已收录'
                                          : '收录',
                                    ),
                                  ),
                                  if (ext.externalUrl != null)
                                    TextButton(
                                      onPressed: () {
                                        final u =
                                            Uri.tryParse(ext.externalUrl!);
                                        if (u != null) {
                                          launchUrl(u,
                                              mode: LaunchMode
                                                  .externalApplication);
                                        }
                                      },
                                      child: const Text('预览',
                                          style: TextStyle(fontSize: 11.5)),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                    ],
                  ],
                ),
        ),
      ],
    );
  }
}

/// Editorial Research & Work Radar Strip displayed in `HomeFeedView` (`读客日报`).
class WorkRadarHomeStrip extends ConsumerStatefulWidget {
  final ValueChanged<DocumentMeta> onOpenDocument;
  final double horizontalPad;

  const WorkRadarHomeStrip({
    super.key,
    required this.onOpenDocument,
    this.horizontalPad = 16.0,
  });

  @override
  ConsumerState<WorkRadarHomeStrip> createState() => _WorkRadarHomeStripState();
}

class _WorkRadarHomeStripState extends ConsumerState<WorkRadarHomeStrip> {
  final PageController _pageController = PageController();
  bool _didIdleAutoCheck = false;
  int _activePage = 0;
  String? _lastTopicId;

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _silentIdleRefresh() async {
    try {
      final task = ReaderQCoreBridge.instance.invokeStream(
        'refresh_work_profile',
        {'force': false},
      );
      await task.result;
      if (mounted) ref.invalidate(workRadarRecommendationsProvider);
    } catch (_) {}
  }

  Widget _buildRecommendationCard(
    WorkRecommendationModel r,
    ReaderPalette palette,
  ) {
    final cardRadius = BorderRadius.circular(kHomeCardCornerRadius);
    return FrostedGlassSurface(
      palette: palette,
      blurSigma: 20,
      opacityBoost: 0.04,
      borderRadius: cardRadius,
      child: InkWell(
        borderRadius: cardRadius,
        onTap: () {
          ref.read(workRadarTopicIdProvider.notifier).state = r.matchedTopicId;
          widget.onOpenDocument(r.document);
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF10B981).withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(kHomePillCornerRadius),
                    ),
                    child: Text(
                      '${r.score}%',
                      style: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFF059669),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      r.matchedTopicTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: palette.accent,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                r.document.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  height: 1.28,
                  color: palette.textPrimary,
                ),
              ),
              const Spacer(),
              Text(
                r.reason,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10.8,
                  color: palette.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
    final radar = ref.watch(workRadarRecommendationsProvider);
    final groups = radar.valueOrNull ?? const <WorkRadarTopicArticles>[];
    if (!_didIdleAutoCheck &&
        radar.hasValue &&
        groups.isEmpty &&
        ReaderQCoreBridge.instance.isInitialized) {
      _didIdleAutoCheck = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_silentIdleRefresh());
      });
    }
    if (groups.isEmpty) return const SizedBox.shrink();

    final topicId =
        activeWorkRadarTopicId(groups, ref.watch(workRadarTopicIdProvider));
    final recommendations = workRadarArticles(groups, topicId).take(6).toList();
    if (topicId != _lastTopicId) {
      _lastTopicId = topicId;
      _activePage = 0;
      if (_pageController.hasClients) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _pageController.hasClients) {
            _pageController.jumpToPage(0);
          }
        });
      }
    } else if (recommendations.isNotEmpty &&
        _activePage >= recommendations.length) {
      _activePage = 0;
    }
    final safeActivePage = recommendations.isEmpty
        ? 0
        : _activePage.clamp(0, recommendations.length - 1);
    final glassEnabled = MasterpieceGlassScope.isActive(context);

    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(horizontal: widget.horizontalPad),
            child: Row(
              children: [
                Expanded(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '课题严选',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.2,
                          color: glassEnabled
                              ? const Color(0xFFFCFBF9)
                              : palette.textPrimary,
                          shadows: glassEnabled
                              ? MasterpieceExhibitionHeader.ivoryShadow
                              : null,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          '· ${recommendations.length} 篇',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: glassEnabled
                                ? const Color(0xFFEAE4DC)
                                : palette.textSecondary,
                            shadows: glassEnabled
                                ? MasterpieceExhibitionHeader.ivoryShadow
                                : null,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                WorkRadarTopicPicker(
                  groups: groups,
                  compactGlassCapsule: glassEnabled,
                  onOpenManageTopics: () => showWorkTopicsBoardDialog(context),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          if (recommendations.isEmpty)
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: widget.horizontalPad,
                vertical: 6,
              ),
              child: Text(
                '此课题暂无严选待读文章',
                style: TextStyle(
                  fontSize: 12.5,
                  color: glassEnabled
                      ? const Color(0xFFEAE4DC)
                      : palette.textSecondary,
                  shadows: glassEnabled
                      ? MasterpieceExhibitionHeader.ivoryShadow
                      : null,
                ),
              ),
            )
          else
            LayoutBuilder(
              builder: (context, constraints) {
                final isNarrowPane = constraints.maxWidth < 560;
                if (isNarrowPane) {
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        height: 112,
                        child: PageView.builder(
                          key: const ValueKey('work_radar_narrow_pager'),
                          controller: _pageController,
                          physics: const BouncingScrollPhysics(),
                          itemCount: recommendations.length,
                          onPageChanged: (idx) {
                            if (_activePage != idx) {
                              setState(() => _activePage = idx);
                            }
                          },
                          itemBuilder: (context, idx) => Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: widget.horizontalPad,
                            ),
                            child: _buildRecommendationCard(
                              recommendations[idx],
                              palette,
                            ),
                          ),
                        ),
                      ),
                      if (recommendations.length > 1) ...[
                        const SizedBox(height: 8),
                        Center(
                          child: HomeCarouselPageIndicator(
                            key: const ValueKey('work_radar_page_indicator'),
                            count: recommendations.length,
                            activeIndex: safeActivePage,
                            palette: palette,
                            glassEnabled: glassEnabled,
                            onSelectPage: (idx) {
                              if (_pageController.hasClients) {
                                _pageController.animateToPage(
                                  idx,
                                  duration: const Duration(milliseconds: 260),
                                  curve: Curves.easeOutCubic,
                                );
                              }
                            },
                          ),
                        ),
                      ],
                    ],
                  );
                }

                return SizedBox(
                  height: 110,
                  child: HorizontalEdgeFadeMask(
                    leftFadeWidth: 24,
                    rightFadeWidth: 52,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      physics: const BouncingScrollPhysics(),
                      padding: EdgeInsets.symmetric(
                        horizontal: widget.horizontalPad,
                      ),
                      itemCount: recommendations.length,
                      separatorBuilder: (_, __) => const SizedBox(width: 12),
                      itemBuilder: (context, idx) => SizedBox(
                        width: 268,
                        child: _buildRecommendationCard(
                          recommendations[idx],
                          palette,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}

/// Live progress card shown in the top resonance slot while the background agent
/// analyzes the article against active work/research topics, giving the reader
/// clear real-time expectation instead of an empty gap.
class TopicResonanceProgressCard extends StatelessWidget {
  final ReaderPalette palette;
  final String stageText;
  final int elapsedSeconds;

  const TopicResonanceProgressCard({
    super.key,
    required this.palette,
    required this.stageText,
    this.elapsedSeconds = 0,
  });

  @override
  Widget build(BuildContext context) {
    final elapsedBadge = elapsedSeconds > 0 ? ' · ${elapsedSeconds}s' : '';
    return SelectionContainer.disabled(
      child: Container(
        key: const ValueKey('topic_resonance_progress_card'),
        margin: const EdgeInsets.only(top: 12, bottom: 8),
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: palette.accentSoft.withValues(alpha: 0.44),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: palette.accent.withValues(alpha: 0.34),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(13, 11, 13, 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: palette.accent,
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              '课题共鸣生成中$elapsedBadge',
                              style: TextStyle(
                                fontSize: 12.4,
                                fontWeight: FontWeight.w800,
                                color: palette.accent,
                              ),
                            ),
                            const Spacer(),
                            Text(
                              '后台分析中，可继续阅读',
                              style: TextStyle(
                                fontSize: 11,
                                color: palette.textMuted,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          stageText,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.4,
                            color: palette.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            LinearProgressIndicator(
              minHeight: 2.5,
              backgroundColor: palette.accent.withValues(alpha: 0.12),
              valueColor: AlwaysStoppedAnimation<Color>(
                palette.accent.withValues(alpha: 0.72),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Non-intrusive frosted floating banner shown when Topic Resonance finishes
/// generating while the user has already scrolled down reading the article,
/// preventing unexpected layout jumps and letting the user refresh on demand.
class FloatingResonanceReadyBanner extends StatelessWidget {
  final DocWorkInsightModel insight;
  final ReaderPalette palette;
  final VoidCallback onRefreshApply;
  final VoidCallback onDismiss;

  const FloatingResonanceReadyBanner({
    super.key,
    required this.insight,
    required this.palette,
    required this.onRefreshApply,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final hitCount = insight.blockAnnotations.length;
    final topicText = insight.matchedTopics.isNotEmpty
        ? insight.matchedTopics.first
        : null;
    final summaryLabel = hitCount > 0
        ? '课题共鸣已就绪 · 命中 $hitCount 处${topicText != null ? " ($topicText)" : ""}'
        : '课题共鸣已就绪${topicText != null ? " · $topicText" : ""}';

    return SelectionContainer.disabled(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: FrostedGlassSurface(
          key: const ValueKey('floating_resonance_ready_banner'),
          palette: palette,
          blurSigma: 22,
          opacityBoost: 0.14,
          borderRadius: BorderRadius.circular(999),
          customBorderColor: palette.accent.withValues(alpha: 0.45),
          padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.sparkles, size: 14, color: palette.accent),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  summaryLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: palette.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              GestureDetector(
                key: const ValueKey('resonance_ready_refresh_btn'),
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  ReaderHaptics.confirmSuccess();
                  onRefreshApply();
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4.5,
                  ),
                  decoration: BoxDecoration(
                    color: palette.accent,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        LucideIcons.refreshCw,
                        size: 11,
                        color: Colors.white,
                      ),
                      SizedBox(width: 4),
                      Text(
                        '刷新展示',
                        style: TextStyle(
                          fontSize: 11.4,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 4),
              GestureDetector(
                key: const ValueKey('resonance_ready_dismiss_btn'),
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  ReaderHaptics.lightTap();
                  onDismiss();
                },
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Icon(
                    LucideIcons.x,
                    size: 13.5,
                    color: palette.textMuted,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Top-of-article First-Class Topic Resonance Card (expanded by default, collapsible anytime!).
class TopicResonanceHeaderCard extends StatefulWidget {
  final DocWorkInsightModel insight;
  final ReaderPalette palette;
  final ValueChanged<int> onJumpToBlock;

  const TopicResonanceHeaderCard({
    super.key,
    required this.insight,
    required this.palette,
    required this.onJumpToBlock,
  });

  @override
  State<TopicResonanceHeaderCard> createState() =>
      _TopicResonanceHeaderCardState();
}

class _TopicResonanceHeaderCardState extends State<TopicResonanceHeaderCard> {
  bool _expanded = true;

  @override
  Widget build(BuildContext context) {
    final insight = widget.insight;
    final palette = widget.palette;
    if (insight.topSummary.trim().isEmpty &&
        insight.blockAnnotations.isEmpty) {
      return const SizedBox.shrink();
    }
    final sortedAnnotations = List<BlockWorkAnnotationModel>.from(
      insight.blockAnnotations,
    )..sort((a, b) => a.blockIndex.compareTo(b.blockIndex));
    return SelectionContainer.disabled(
      child: AnimatedSize(
        duration: const Duration(milliseconds: 190),
        curve: Curves.easeOutCubic,
        alignment: Alignment.topCenter,
        child: Container(
          key: const ValueKey('topic_resonance_header_card'),
          margin: const EdgeInsets.only(top: 12, bottom: 8),
          decoration: BoxDecoration(
            color: palette.accentSoft.withValues(alpha: _expanded ? 0.56 : 0.40),
            borderRadius: BorderRadius.circular(_expanded ? 14 : 999),
            border: Border.all(
              color: palette.accent.withValues(alpha: 0.42),
            ),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(_expanded ? 14 : 999),
            onTap: () {
              ReaderHaptics.selectionTick();
              setState(() => _expanded = !_expanded);
            },
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: 13,
                vertical: _expanded ? 12 : 7.5,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(LucideIcons.zap, size: 14, color: palette.accent),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '课题共鸣 · 关联度 ${insight.relevanceScore}%${insight.matchedTopics.isNotEmpty ? " · ${insight.matchedTopics.join(" / ")}" : ""}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.4,
                            fontWeight: FontWeight.w800,
                            color: palette.accent,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Icon(
                        _expanded
                            ? LucideIcons.chevronUp
                            : LucideIcons.chevronDown,
                        size: 14.5,
                        color: palette.accent,
                      ),
                    ],
                  ),
                  if (_expanded) ...[
                    if (insight.topSummary.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        insight.topSummary,
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.5,
                          fontWeight: FontWeight.w600,
                          color: palette.textPrimary,
                        ),
                      ),
                    ],
                    if (insight.actionableTakeaway.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        '💡 ${insight.actionableTakeaway}',
                        style: TextStyle(
                          fontSize: 12.2,
                          height: 1.48,
                          color: palette.textSecondary,
                        ),
                      ),
                    ],
                    if (sortedAnnotations.isNotEmpty) ...[
                      const SizedBox(height: 9),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final ann in sortedAnnotations)
                            InkWell(
                              borderRadius: BorderRadius.circular(999),
                              onTap: () => widget.onJumpToBlock(ann.blockIndex),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 9.5, vertical: 4),
                                decoration: BoxDecoration(
                                  color: palette.surface.withValues(alpha: 0.88),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: palette.accent.withValues(alpha: 0.28),
                                  ),
                                ),
                                child: Text(
                                  '📍 第 ${ann.blockIndex + 1} 段 · ${ann.badgeLabel}',
                                  style: TextStyle(
                                    fontSize: 11.4,
                                    fontWeight: FontWeight.w600,
                                    color: palette.textPrimary,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Vertical Floating Topic-Resonance Navigation Rail shown after tapping any
/// resonance anchor: lists `返回顶部` first followed by all resonance entries
/// in natural reading order, with a close (`×`) button.
class FloatingResonanceVerticalNav extends StatelessWidget {
  final DocWorkInsightModel insight;
  final int? activeBlockIndex;
  final ReaderPalette palette;
  final VoidCallback onScrollToTop;
  final ValueChanged<int> onJumpToBlock;
  final VoidCallback onClose;
  final bool compact;

  const FloatingResonanceVerticalNav({
    super.key,
    required this.insight,
    required this.activeBlockIndex,
    required this.palette,
    required this.onScrollToTop,
    required this.onJumpToBlock,
    required this.onClose,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final sorted = List<BlockWorkAnnotationModel>.from(insight.blockAnnotations)
      ..sort((a, b) => a.blockIndex.compareTo(b.blockIndex));
    if (sorted.isEmpty) return const SizedBox.shrink();

    const emerald = Color(0xFF059669);
    final emeraldSoft = const Color(0xFF10B981).withValues(
      alpha: palette.isDark ? 0.22 : 0.13,
    );
    final maxH = (MediaQuery.sizeOf(context).height * 0.52).clamp(180.0, 360.0);

    return SelectionContainer.disabled(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: compact ? 136 : 168,
          maxHeight: maxH,
        ),
        child: FrostedGlassSurface(
          key: const ValueKey('floating_resonance_vertical_nav'),
          palette: palette,
          blurSigma: 22,
          opacityBoost: 0.12,
          borderRadius: BorderRadius.circular(14),
          customBorderColor: palette.accent.withValues(alpha: 0.34),
          padding: const EdgeInsets.fromLTRB(8, 7, 8, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Top bar: label + Close button (`×`)
              Row(
                children: [
                  Icon(LucideIcons.zap, size: 12.5, color: palette.accent),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      '课题共鸣',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.2,
                        fontWeight: FontWeight.w800,
                        color: palette.accent,
                      ),
                    ),
                  ),
                  Tooltip(
                    message: '关闭共鸣导览条',
                    child: GestureDetector(
                      key: const ValueKey('resonance_vertical_nav_close_btn'),
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        ReaderHaptics.lightTap();
                        onClose();
                      },
                      child: Padding(
                        padding: const EdgeInsets.all(2),
                        child: Icon(
                          LucideIcons.x,
                          size: 13.5,
                          color: palette.textMuted,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),

              // 1st Entry (ALWAYS FIRST): 返回顶部
              InkWell(
                key: const ValueKey('resonance_nav_back_to_top'),
                borderRadius: BorderRadius.circular(8),
                onTap: () {
                  ReaderHaptics.selectionTick(bypassThrottle: true);
                  onScrollToTop();
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: activeBlockIndex == null
                        ? palette.accentSoft
                        : palette.surfaceElevated.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: activeBlockIndex == null
                          ? palette.accent.withValues(alpha: 0.42)
                          : palette.border.withValues(alpha: 0.7),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        LucideIcons.arrowUpToLine,
                        size: 12,
                        color: palette.accent,
                      ),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          '返回顶部',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: palette.accent,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Divider(
                  height: 1,
                  color: palette.border.withValues(alpha: 0.7),
                ),
              ),

              // All resonance items listed directly in vertical order
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < sorted.length; i++) ...[
                        if (i > 0) const SizedBox(height: 4),
                        Builder(
                          builder: (context) {
                            final ann = sorted[i];
                            final isActive =
                                activeBlockIndex == ann.blockIndex;
                            final label =
                                '第${ann.blockIndex + 1}段 · ${ann.badgeLabel}';
                            return Tooltip(
                              message: ann.insight,
                              child: InkWell(
                                key: ValueKey(
                                  'resonance_nav_item_${ann.blockIndex}',
                                ),
                                borderRadius: BorderRadius.circular(8),
                                onTap: () {
                                  ReaderHaptics.selectionTick(
                                    bypassThrottle: true,
                                  );
                                  onJumpToBlock(ann.blockIndex);
                                },
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 140),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7.5,
                                    vertical: 5.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isActive
                                        ? emeraldSoft
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: isActive
                                          ? emerald.withValues(alpha: 0.45)
                                          : Colors.transparent,
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Container(
                                        width: 5.5,
                                        height: 5.5,
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: isActive
                                              ? emerald
                                              : emerald.withValues(alpha: 0.45),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          label,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 11.4,
                                            fontWeight: isActive
                                                ? FontWeight.w800
                                                : FontWeight.w600,
                                            color: isActive
                                                ? emerald
                                                : palette.textPrimary,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// First-Class Block-Anchored Work/Research Resonance Card (expanded by default,
/// strictly non-selectable during cross-paragraph highlight drags!).
class BlockMarginWorkCapsule extends ConsumerStatefulWidget {
  final BlockWorkAnnotationModel annotation;
  final ArticleBlockModel block;
  final ReaderPalette palette;

  const BlockMarginWorkCapsule({
    super.key,
    required this.annotation,
    required this.block,
    required this.palette,
  });

  @override
  ConsumerState<BlockMarginWorkCapsule> createState() =>
      _BlockMarginWorkCapsuleState();
}

class _BlockMarginWorkCapsuleState
    extends ConsumerState<BlockMarginWorkCapsule> {
  bool _expanded = true;

  @override
  Widget build(BuildContext context) {
    final annotation = widget.annotation;
    final block = widget.block;
    final palette = widget.palette;

    return SelectionContainer.disabled(
      child: AnimatedSize(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        alignment: Alignment.topLeft,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: _expanded
              ? Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                  decoration: BoxDecoration(
                    color: const Color(0xFF10B981).withValues(
                      alpha: palette.isDark ? 0.14 : 0.08,
                    ),
                    borderRadius: BorderRadius.circular(11),
                    border: Border.all(
                      color: const Color(0xFF10B981).withValues(alpha: 0.32),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(LucideIcons.sparkles,
                              size: 12.5, color: Color(0xFF059669)),
                          const SizedBox(width: 5),
                          Expanded(
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => setState(() => _expanded = false),
                              child: Text(
                                '${annotation.badgeLabel} · ${annotation.topicTitle}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: Color(0xFF059669),
                                ),
                              ),
                            ),
                          ),
                          InkWell(
                            onTap: () async {
                              final quote =
                                  block.readableSentence.trim().isNotEmpty
                                      ? block.readableSentence.trim()
                                      : annotation.quoteSnippet;
                              try {
                                await ref
                                    .read(activeDocumentProvider.notifier)
                                    .createHighlight(
                                      text: quote,
                                      note:
                                          '【课题共鸣 · ${annotation.topicTitle}】${annotation.insight}',
                                      color: 'green',
                                      locationStart: block.charStart,
                                      locationEnd: block.charEnd,
                                      tags: const ['work_insight'],
                                    );
                                ReaderHaptics.confirmSuccess();
                                if (!context.mounted) return;
                                showSafeReaderToast(
                                  context,
                                  '✅ 已存为本篇翡翠绿划线批注',
                                );
                              } catch (e) {
                                if (!context.mounted) return;
                                final messenger =
                                    ScaffoldMessenger.maybeOf(context);
                                if (messenger != null) {
                                  messenger.showSnackBar(
                                    SnackBar(
                                      content: Text('保存划线失败：$e'),
                                      backgroundColor: palette.danger,
                                      duration:
                                          const Duration(milliseconds: 2500),
                                      behavior: SnackBarBehavior.floating,
                                    ),
                                  );
                                } else {
                                  showSafeReaderToast(context, '保存划线失败：$e');
                                }
                              }
                            },
                            child: const Padding(
                              padding: EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              child: Text(
                                '+ 批注',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: Color(0xFF059669),
                                ),
                              ),
                            ),
                          ),
                          InkWell(
                            onTap: () {
                              ref.read(rightInspectorTabProvider.notifier).state =
                                  'ai';
                              ref
                                      .read(pendingGhostReaderPromptProvider
                                          .notifier)
                                      .state =
                                  '围绕第 ${annotation.blockIndex + 1} 段（“${annotation.quoteSnippet}”）与我的课题《${annotation.topicTitle}》，请进一步展开具体的落地方案或潜在坑点。';
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 5, vertical: 2),
                              child: Text(
                                '追问 →',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: palette.accent,
                                ),
                              ),
                            ),
                          ),
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => setState(() => _expanded = false),
                            child: const Padding(
                              padding: EdgeInsets.only(left: 4),
                              child: Icon(LucideIcons.chevronUp,
                                  size: 13, color: Color(0xFF059669)),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 5),
                      Text(
                        annotation.insight,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.42,
                          color: palette.textPrimary,
                        ),
                      ),
                    ],
                  ),
                )
              : Align(
                  alignment: Alignment.centerLeft,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: () {
                      ReaderHaptics.selectionTick();
                      setState(() => _expanded = true);
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 9, vertical: 3.5),
                      decoration: BoxDecoration(
                        color: const Color(0xFF10B981).withValues(
                          alpha: palette.isDark ? 0.14 : 0.09,
                        ),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color:
                              const Color(0xFF10B981).withValues(alpha: 0.28),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(LucideIcons.sparkles,
                              size: 11.5, color: Color(0xFF059669)),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              '${annotation.badgeLabel} · ${annotation.topicTitle}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF059669),
                              ),
                            ),
                          ),
                          const SizedBox(width: 3),
                          const Icon(LucideIcons.chevronDown,
                              size: 11.5, color: Color(0xFF059669)),
                        ],
                      ),
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}
