import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:readerq_ffi/readerq_ffi.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../models/reader_models.dart';
import '../../services/reader_haptics.dart';
import '../../state/app_providers.dart';
import '../common/masterpiece_glass.dart';
import 'agent_visual_card.dart';

Future<void> showVisualStudioDialog(
  BuildContext context, {
  required String documentId,
  required String documentTitle,
  String? selectedQuote,
  String? highlightId,
  String initialAssetType = 'diagram',
}) async {
  await showReaderQFrostedBottomSheet<void>(
    context: context,
    maxWidth: 640,
    maxHeightFraction: 0.85,
    surfaceKey: const ValueKey('visual_studio_sheet'),
    builder: (ctx) => _VisualStudioDialog(
      documentId: documentId,
      documentTitle: documentTitle,
      selectedQuote: selectedQuote,
      highlightId: highlightId,
      initialAssetType: initialAssetType,
    ),
  );
}

class _VisualStudioDialog extends ConsumerStatefulWidget {
  final String documentId;
  final String documentTitle;
  final String? selectedQuote;
  final String? highlightId;
  final String initialAssetType;

  const _VisualStudioDialog({
    required this.documentId,
    required this.documentTitle,
    this.selectedQuote,
    this.highlightId,
    required this.initialAssetType,
  });

  @override
  ConsumerState<_VisualStudioDialog> createState() =>
      _VisualStudioDialogState();
}

class _VisualStudioDialogState extends ConsumerState<_VisualStudioDialog> {
  late String _assetType;
  final TextEditingController _promptCtrl = TextEditingController();
  List<GeneratedAssetModel> _assets = const [];
  List<AgentToolStepModel> _liveSteps = [];
  StreamSubscription<Map<String, dynamic>>? _genSub;
  bool _isGenerating = false;
  String? _errorMsg;

  @override
  void initState() {
    super.initState();
    _assetType = widget.selectedQuote != null &&
            widget.selectedQuote!.trim().length <= 160 &&
            widget.initialAssetType == 'diagram'
        ? 'quote_card'
        : widget.initialAssetType;
    _loadExistingAssets();
  }

  @override
  void dispose() {
    _genSub?.cancel();
    _promptCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadExistingAssets() async {
    try {
      final raw = await ReaderQCoreBridge.instance.call(
        'list_generated_assets',
        {'document_id': widget.documentId, 'limit': 20},
      ) as List<dynamic>;
      if (!mounted) return;
      setState(() {
        _assets = raw
            .map((e) =>
                GeneratedAssetModel.fromJson(e as Map<String, dynamic>))
            .toList();
      });
    } catch (_) {}
  }

  Future<void> _generateNow() async {
    if (_isGenerating) return;
    setState(() {
      _isGenerating = true;
      _errorMsg = null;
      _liveSteps = [
        const AgentToolStepModel(
          stepId: 'vis_analyze',
          toolName: 'analyze',
          label: '📖 正在启动视觉引擎，提炼核心意象…',
          status: 'running',
        ),
      ];
    });

    try {
      final doc = ref.read(activeDocumentProvider).doc;
      final baseContext = (widget.selectedQuote != null &&
              widget.selectedQuote!.trim().isNotEmpty)
          ? widget.selectedQuote!.trim()
          : (doc != null
              ? (doc.plainText.length > 3600
                  ? doc.plainText.substring(0, 3600)
                  : doc.plainText)
              : widget.documentTitle);

      final task =
          ReaderQCoreBridge.instance.invokeStream('generate_visual_asset', {
        'document_id': widget.documentId,
        'highlight_id': widget.highlightId,
        'asset_type': _assetType,
        'title': widget.documentTitle,
        'context_text': baseContext,
        'user_prompt': _promptCtrl.text.trim(),
      });
      await _genSub?.cancel();
      _genSub = task.events.listen((evt) {
        if (!mounted) return;
        if (evt['event'] == 'tool_step') {
          final stepMap = evt['step'] as Map<String, dynamic>?;
          if (stepMap != null) {
            final step = AgentToolStepModel.fromJson(stepMap);
            setState(() {
              final idx =
                  _liveSteps.indexWhere((s) => s.stepId == step.stepId);
              if (idx >= 0) {
                _liveSteps[idx] = step;
              } else {
                _liveSteps = [..._liveSteps, step];
              }
            });
          }
        }
      });

      final res = await task.result as Map<String, dynamic>;
      if (!mounted) return;
      final created = GeneratedAssetModel.fromJson(res);

      // If user explicitly chose `文章艺术封面` (`cover`), automatically apply & sync as article cover!
      if (_assetType == 'cover') {
        final coverTask = ReaderQCoreBridge.instance.invokeStream(
          'set_document_cover_asset',
          {
            'document_id': widget.documentId,
            'asset_id': created.id,
            'oss_url': created.ossUrl ?? '',
            'local_path': created.localPath ?? '',
            'restore_default': false,
          },
        );
        final coverRes = await coverTask.result as Map<String, dynamic>?;
        final savedUrl = coverRes?['image_url'] as String?;
        final activeDoc = ref.read(activeDocumentProvider).doc;
        if (activeDoc != null && activeDoc.meta.id == widget.documentId) {
          ref
              .read(documentListProvider.notifier)
              .replaceDocumentMetaOptimistic(
                activeDoc.meta.copyWith(imageUrl: savedUrl),
              );
          unawaited(
            ref.read(activeDocumentProvider.notifier).reloadActiveMetaSilently(),
          );
        }
        ref.read(libraryRefreshTickProvider.notifier).state++;
      }

      setState(() {
        _isGenerating = false;
        _liveSteps = [];
        _assets = [created, ..._assets];
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isGenerating = false;
        _liveSteps = [];
        _errorMsg = '生成失败：$e';
      });
    } finally {
      await _genSub?.cancel();
      _genSub = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);

    const modes = <({String id, IconData icon, String label, String desc})>[
      (
        id: 'diagram',
        icon: LucideIcons.network,
        label: '概念架构图解',
        desc: '高清中文逻辑结构图'
      ),
      (
        id: 'quote_card',
        icon: LucideIcons.quote,
        label: '金句分享海报',
        desc: '杂志风精选摘录卡片'
      ),
      (
        id: 'sketchnote',
        icon: LucideIcons.penTool,
        label: '手绘视觉笔记',
        desc: '隐喻插画式知识速记'
      ),
      (
        id: 'cover',
        icon: LucideIcons.image,
        label: '文章艺术封面',
        desc: '生成并设为专属封面'
      ),
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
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
                child: Icon(LucideIcons.palette,
                    size: 16, color: palette.accent),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'AI 视觉图解工坊',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: palette.textPrimary,
                      ),
                    ),
                    Text(
                      '《${widget.documentTitle}》',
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
        Flexible(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
            children: [
              if (widget.selectedQuote != null &&
                  widget.selectedQuote!.trim().isNotEmpty)
                Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.all(11),
                  decoration: BoxDecoration(
                    color: palette.surfaceElevated.withValues(alpha: 0.62),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: palette.border),
                  ),
                  child: Text(
                    '已选原文：“${widget.selectedQuote!.trim()}”',
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.2,
                      color: palette.textSecondary,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                ),

              LayoutBuilder(
                builder: (context, constraints) {
                  final tileW =
                      ((constraints.maxWidth - 8.0) / 2.0).clamp(110.0, 320.0);
                  return Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final m in modes)
                        InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () {
                            ReaderHaptics.selectionTick();
                            setState(() => _assetType = m.id);
                          },
                          child: Container(
                            width: tileW,
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 10),
                            decoration: BoxDecoration(
                              color: _assetType == m.id
                                  ? palette.accentSoft
                                  : palette.surfaceElevated
                                      .withValues(alpha: 0.58),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: _assetType == m.id
                                    ? palette.accent
                                    : palette.border,
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(
                                      m.icon,
                                      size: 15,
                                      color: _assetType == m.id
                                          ? palette.accent
                                          : palette.textSecondary,
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        m.label,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 12.8,
                                          fontWeight: FontWeight.w700,
                                          color: palette.textPrimary,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  m.desc,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: palette.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: ShadInput(
                      controller: _promptCtrl,
                      placeholder: const Text('补充风格或重点说明（可选）…'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ShadButton(
                    onPressed: _isGenerating ? null : _generateNow,
                    icon: _isGenerating
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(LucideIcons.sparkles, size: 14),
                    child: Text(_isGenerating ? '绘制中' : '立即生成'),
                  ),
                ],
              ),
              if (_isGenerating && _liveSteps.isNotEmpty) ...[
                const SizedBox(height: 12),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: palette.surfaceElevated.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: palette.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final st in _liveSteps)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2.5),
                          child: Row(
                            children: [
                              if (st.status == 'running')
                                SizedBox(
                                  width: 12,
                                  height: 12,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 1.8,
                                    color: palette.accent,
                                  ),
                                )
                              else
                                Icon(
                                  st.status == 'error'
                                      ? LucideIcons.circleAlert
                                      : LucideIcons.circleCheck,
                                  size: 13,
                                  color: st.status == 'error'
                                      ? const Color(0xFFEF4444)
                                      : const Color(0xFF10B981),
                                ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  st.label,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: st.status == 'running'
                                        ? palette.textPrimary
                                        : palette.textSecondary,
                                    fontWeight: st.status == 'running'
                                        ? FontWeight.w600
                                        : FontWeight.w400,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ],
              if (_errorMsg != null) ...[
                const SizedBox(height: 10),
                Text(
                  _errorMsg!,
                  style: const TextStyle(
                      fontSize: 12.5, color: Color(0xFFEF4444)),
                ),
              ],
              if (_assets.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(
                  '已生成的视觉卡片 (${_assets.length})',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: palette.textSecondary,
                  ),
                ),
                for (final a in _assets) AgentVisualCard(asset: a),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
