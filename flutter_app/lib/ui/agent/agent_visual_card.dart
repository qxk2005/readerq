import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:share_plus/share_plus.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../models/reader_models.dart';
import '../../state/app_providers.dart';
import '../../theme/reader_theme.dart';

/// Safe cross-surface toast helper that works inside both `ShadApp` 3-pane desktop shells
/// (without an ancestor Material `Scaffold`) and mobile bottom sheets.
void showSafeReaderToast(BuildContext context, String message) {
  final shadToaster = ShadToaster.maybeOf(context);
  if (shadToaster != null) {
    shadToaster.show(ShadToast(description: Text(message)));
    return;
  }
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger != null) {
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 2),
      ),
    );
  }
}

class AgentVisualCard extends ConsumerStatefulWidget {
  final GeneratedAssetModel asset;
  final bool compact;

  const AgentVisualCard({
    super.key,
    required this.asset,
    this.compact = false,
  });

  @override
  ConsumerState<AgentVisualCard> createState() => _AgentVisualCardState();
}

class _AgentVisualCardState extends ConsumerState<AgentVisualCard> {
  WebViewController? _svgWebCtrl;
  bool _savingNote = false;
  bool _savedDone = false;

  @override
  void initState() {
    super.initState();
    _initSvgIfNeeded();
  }

  @override
  void didUpdateWidget(covariant AgentVisualCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.asset.id != widget.asset.id) {
      _svgWebCtrl = null;
      _initSvgIfNeeded();
    }
  }

  void _initSvgIfNeeded() {
    final svg = widget.asset.svgMarkup;
    if (widget.asset.renderFormat == 'svg' &&
        svg != null &&
        svg.trim().isNotEmpty) {
      final ctrl = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setBackgroundColor(Colors.transparent)
        ..loadHtmlString(_wrapResponsiveSvgHtml(svg));
      _svgWebCtrl = ctrl;
    }
  }

  String _wrapResponsiveSvgHtml(String svg) {
    return '''
<!DOCTYPE html>
<html>
<head>
<meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=3.0">
<style>
  html, body {
    margin: 0;
    padding: 0;
    background: transparent;
    display: flex;
    align-items: center;
    justify-content: center;
    overflow: hidden;
  }
  svg {
    width: 100%;
    height: auto;
    max-height: 100vh;
    border-radius: 12px;
  }
</style>
</head>
<body>
$svg
</body>
</html>
''';
  }

  Future<void> _saveToDocumentHighlight() async {
    final doc = ref.read(activeDocumentProvider).doc;
    if (doc == null || _savingNote) return;
    setState(() => _savingNote = true);
    try {
      final imgMd = widget.asset.ossUrl != null && widget.asset.ossUrl!.isNotEmpty
          ? '![${widget.asset.title}](${widget.asset.ossUrl})'
          : (widget.asset.localPath != null
              ? '【本地生成图解】${widget.asset.localPath}'
              : widget.asset.title);
      await ref.read(activeDocumentProvider.notifier).createHighlight(
            text: widget.asset.title,
            note: '$imgMd\n\n> 智能体视觉图解（${widget.asset.renderFormat.toUpperCase()}）',
            color: 'green',
            tags: const ['visual_note'],
          );
      if (mounted) {
        setState(() {
          _savingNote = false;
          _savedDone = true;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _savingNote = false);
    }
  }

  void _openFullScreenPreview(BuildContext context, ReaderPalette palette) {
    showDialog<void>(
      context: context,
      builder: (ctx) {
        return Dialog(
          backgroundColor: palette.surface,
          insetPadding: const EdgeInsets.all(20),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 960, maxHeight: 760),
            child: Column(
              children: [
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  child: Row(
                    children: [
                      Icon(LucideIcons.sparkles,
                          size: 16, color: palette.accent),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          widget.asset.title,
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            color: palette.textPrimary,
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.of(ctx).pop(),
                        icon: Icon(LucideIcons.x,
                            size: 18, color: palette.textSecondary),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: palette.border),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: InteractiveViewer(
                      maxScale: 4.0,
                      child: Center(child: _buildPreviewBody(palette, 640)),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildPreviewBody(ReaderPalette palette, double height) {
    final localPath = widget.asset.localPath;
    if (widget.asset.renderFormat == 'bitmap') {
      if (localPath != null &&
          localPath.isNotEmpty &&
          File(localPath).existsSync()) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Image.file(
            File(localPath),
            height: height,
            fit: BoxFit.contain,
          ),
        );
      }
      if (widget.asset.ossUrl != null && widget.asset.ossUrl!.isNotEmpty) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: CachedNetworkImage(
            imageUrl: widget.asset.ossUrl!,
            height: height,
            fit: BoxFit.contain,
          ),
        );
      }
    }

    if (_svgWebCtrl != null) {
      return SizedBox(
        height: height,
        width: double.infinity,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: WebViewWidget(controller: _svgWebCtrl!),
        ),
      );
    }

    return Container(
      height: 140,
      alignment: Alignment.center,
      child: Text(
        '视觉图解已生成 (${widget.asset.ossUrl ?? widget.asset.localPath ?? ""})',
        style: TextStyle(fontSize: 12.5, color: palette.textSecondary),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
    final previewHeight = widget.compact ? 210.0 : 270.0;

    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: palette.surfaceElevated,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          GestureDetector(
            onTap: () => _openFullScreenPreview(context, palette),
            child: _buildPreviewBody(palette, previewHeight),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: palette.accentSoft,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      widget.asset.renderFormat == 'svg'
                          ? '高清中文矢量 SVG'
                          : 'AI 视觉图像',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: palette.accent,
                      ),
                    ),
                  ),
                  if (widget.asset.ossUrl != null) ...[
                    const SizedBox(width: 6),
                    Text(
                      '☁️ 已同步 OSS',
                      style: TextStyle(fontSize: 11, color: palette.textMuted),
                    ),
                  ],
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: '放大查看',
                    onPressed: () => _openFullScreenPreview(context, palette),
                    icon: Icon(LucideIcons.maximize2,
                        size: 14, color: palette.textSecondary),
                  ),
                  if (ref.watch(activeDocumentProvider).doc != null)
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: _savedDone ? '已存入本篇划线笔记' : '存入本篇划线笔记',
                      onPressed:
                          _savedDone ? null : _saveToDocumentHighlight,
                      icon: Icon(
                        _savedDone ? LucideIcons.check : LucideIcons.bookmarkPlus,
                        size: 14,
                        color: _savedDone
                            ? const Color(0xFF10B981)
                            : palette.textSecondary,
                      ),
                    ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: '分享或复制链接',
                    onPressed: () async {
                      final url = widget.asset.ossUrl;
                      final local = widget.asset.localPath;
                      if (url != null && url.isNotEmpty) {
                        await Clipboard.setData(ClipboardData(text: url));
                        if (context.mounted) {
                          showSafeReaderToast(context, '已复制 OSS 图床链接到剪贴板');
                        }
                      } else if (local != null && File(local).existsSync()) {
                        await Share.shareXFiles([XFile(local)],
                            text: widget.asset.title);
                      }
                    },
                    icon: Icon(LucideIcons.share2,
                        size: 14, color: palette.textSecondary),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}
