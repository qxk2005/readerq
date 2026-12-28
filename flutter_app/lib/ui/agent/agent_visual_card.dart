import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:readerq_ffi/readerq_ffi.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../../models/reader_models.dart';
import '../../services/ios_duo_shell_service.dart';
import '../../services/ios_widget_bridge_service.dart';
import '../../services/reader_haptics.dart';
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
  static const MethodChannel _mediaSaverChannel =
      MethodChannel('ai.qiuyang.readerq/media_saver');

  String? _resolvedPngPath;
  String? _healedOssUrl;
  bool _isFetchingPng = false;
  bool _triedNetworkFallback = false;
  bool _isDownloading = false;
  bool _isSettingCover = false;
  bool? _localCoverOverrideState;
  bool _savingNote = false;
  bool _savedDone = false;

  @override
  void initState() {
    super.initState();
    _resolvePngAssetIfNeeded();
  }

  @override
  void didUpdateWidget(covariant AgentVisualCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.asset.id != widget.asset.id ||
        oldWidget.asset.localPath != widget.asset.localPath ||
        oldWidget.asset.ossUrl != widget.asset.ossUrl) {
      _resolvedPngPath = null;
      _healedOssUrl = null;
      _triedNetworkFallback = false;
      _localCoverOverrideState = null;
      _resolvePngAssetIfNeeded();
    }
  }

  bool _isUsableRemoteUrl(String? u) {
    if (u == null || u.trim().isEmpty) return false;
    final lower = u.trim().toLowerCase();
    return (lower.startsWith('https://') || lower.startsWith('http://')) &&
        !lower.contains('://null/') &&
        !lower.endsWith('.svg');
  }

  Future<void> _resolvePngAssetIfNeeded() async {
    final local = widget.asset.localPath;
    if (local != null &&
        local.isNotEmpty &&
        !local.toLowerCase().endsWith('.svg') &&
        File(local).existsSync()) {
      setState(() => _resolvedPngPath = local);
      // Still heal broken `https://null/...` OSS URL silently if present!
      if ((widget.asset.ossUrl ?? '').contains('://null/') &&
          ReaderQCoreBridge.instance.isInitialized) {
        unawaited(_ensureLocalPngFile());
      }
      return;
    }

    final oss = widget.asset.ossUrl;
    if (_isUsableRemoteUrl(oss)) {
      return;
    }

    if (ReaderQCoreBridge.instance.isInitialized) {
      await _ensureLocalPngFile();
    }
  }

  Future<String?> _ensureLocalPngFile() async {
    final cached = _resolvedPngPath;
    if (cached != null &&
        cached.isNotEmpty &&
        !cached.toLowerCase().endsWith('.svg') &&
        File(cached).existsSync() &&
        !((widget.asset.ossUrl ?? '').contains('://null/') &&
            _healedOssUrl == null)) {
      return cached;
    }

    if (!ReaderQCoreBridge.instance.isInitialized) {
      final local = widget.asset.localPath;
      if (local != null &&
          local.isNotEmpty &&
          !local.toLowerCase().endsWith('.svg') &&
          File(local).existsSync()) {
        return local;
      }
      return null;
    }

    if (mounted) {
      setState(() => _isFetchingPng = true);
    }
    try {
      final task = ReaderQCoreBridge.instance.invokeStream(
        'ensure_visual_asset_png',
        {
          'asset_id': widget.asset.id,
          'local_path': widget.asset.localPath ?? '',
          'oss_url': _healedOssUrl ?? widget.asset.ossUrl ?? '',
        },
      );
      final res = await task.result as Map<String, dynamic>?;
      final pngPath = res?['png_path']?.toString();
      final newOss = res?['oss_url']?.toString();
      if (mounted) {
        setState(() {
          if (newOss != null && _isUsableRemoteUrl(newOss)) {
            _healedOssUrl = newOss;
          }
          if (pngPath != null &&
              pngPath.isNotEmpty &&
              File(pngPath).existsSync()) {
            _resolvedPngPath = pngPath;
          }
          _isFetchingPng = false;
        });
      }
      if (pngPath != null &&
          pngPath.isNotEmpty &&
          File(pngPath).existsSync()) {
        return pngPath;
      }
    } catch (_) {}

    if (mounted) {
      setState(() => _isFetchingPng = false);
    }
    final local = widget.asset.localPath;
    if (local != null &&
        local.isNotEmpty &&
        !local.toLowerCase().endsWith('.svg') &&
        File(local).existsSync()) {
      return local;
    }
    return null;
  }

  String? _targetDocumentId() {
    final explicit = widget.asset.documentId?.trim();
    if (explicit != null && explicit.isNotEmpty) return explicit;
    return ref.read(activeDocumentProvider).selectedId;
  }

  bool _computeIsCurrentCover() {
    if (_localCoverOverrideState != null) {
      return _localCoverOverrideState!;
    }
    final targetId = _targetDocumentId();
    if (targetId == null || targetId.isEmpty) return false;

    String? currentDocImg;
    final activeDoc = ref.watch(activeDocumentProvider).doc;
    if (activeDoc != null && activeDoc.meta.id == targetId) {
      currentDocImg = activeDoc.meta.imageUrl;
    } else {
      final listItems = ref.watch(documentListProvider).items;
      for (final it in listItems) {
        if (it.id == targetId) {
          currentDocImg = it.imageUrl;
          break;
        }
      }
    }

    if (currentDocImg == null || currentDocImg.trim().isEmpty) return false;
    final cur = currentDocImg.trim();
    final effOss = (_healedOssUrl ?? widget.asset.ossUrl ?? '').trim();
    final effLocal = (_resolvedPngPath ?? widget.asset.localPath ?? '').trim();
    if (cur.contains(widget.asset.id)) return true;
    if (effOss.isNotEmpty && cur == effOss) return true;
    if (effLocal.isNotEmpty && cur == effLocal) return true;
    return false;
  }

  Future<void> _toggleArticleCover(
    BuildContext surfaceCtx, {
    required bool isCurrentlyCover,
  }) async {
    final docId = _targetDocumentId();
    if (docId == null || docId.isEmpty || _isSettingCover) return;

    setState(() => _isSettingCover = true);
    try {
      String? localPng = _resolvedPngPath ?? widget.asset.localPath;
      String? effOss = _healedOssUrl ?? widget.asset.ossUrl;
      if (!isCurrentlyCover &&
          !_isUsableRemoteUrl(effOss) &&
          (localPng == null || !File(localPng).existsSync())) {
        localPng = await _ensureLocalPngFile();
        effOss = _healedOssUrl ?? widget.asset.ossUrl;
      }

      final task = ReaderQCoreBridge.instance.invokeStream(
        'set_document_cover_asset',
        {
          'document_id': docId,
          'asset_id': widget.asset.id,
          'oss_url': effOss ?? '',
          'local_path': localPng ?? '',
          'restore_default': isCurrentlyCover,
        },
      );
      final res = await task.result as Map<String, dynamic>?;
      final savedUrl = res?['image_url'] as String?;
      final nowCustom = res?['is_custom_cover'] == true;

      if (savedUrl != null && _isUsableRemoteUrl(savedUrl)) {
        _healedOssUrl = savedUrl;
      }

      // 0ms optimistic update on active reader + home/library list + iOS widget + Readwise Cloud outbox!
      final activeDoc = ref.read(activeDocumentProvider).doc;
      if (activeDoc != null && activeDoc.meta.id == docId) {
        ref.read(documentListProvider.notifier).replaceDocumentMetaOptimistic(
              activeDoc.meta.copyWith(imageUrl: savedUrl),
            );
        unawaited(
          ref.read(activeDocumentProvider.notifier).reloadActiveMetaSilently(),
        );
      } else {
        final listItems = ref.read(documentListProvider).items;
        for (final it in listItems) {
          if (it.id == docId) {
            ref
                .read(documentListProvider.notifier)
                .replaceDocumentMetaOptimistic(
                  it.copyWith(imageUrl: savedUrl),
                );
            break;
          }
        }
      }
      ref.read(libraryRefreshTickProvider.notifier).state++;
      unawaited(RealtimeSyncCoordinator.instance.flushOutboxNow());
      unawaited(IosWidgetBridgeService.instance.refreshNow());
      ReaderHaptics.lightTap();

      if (mounted) {
        setState(() {
          _localCoverOverrideState = nowCustom;
          _isSettingCover = false;
        });
      }
      if (surfaceCtx.mounted) {
        showSafeReaderToast(
          surfaceCtx,
          nowCustom
              ? '🖼️ 已设为文章封面（已同步全平台与 Readwise 云端）'
              : '↩️ 已恢复文章默认封面',
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isSettingCover = false);
      }
      if (surfaceCtx.mounted) {
        showSafeReaderToast(surfaceCtx, '设置封面失败：$e');
      }
    }
  }

  String _buildSafeDownloadFileName() {
    final raw = widget.asset.title
        .replaceAll(RegExp(r'[\\/:*?"<>|\r\n\t]+'), '_')
        .replaceAll(RegExp(r'\s+'), '_')
        .trim();
    final clipped = raw.length > 36
        ? raw.substring(0, 36)
        : (raw.isEmpty ? widget.asset.id : raw);
    return 'ReaderQ_$clipped.png';
  }

  String? _defaultDesktopDownloadsDir() {
    if (Platform.isMacOS || Platform.isLinux) {
      final home = Platform.environment['HOME'];
      if (home != null && home.isNotEmpty) {
        final dir = Directory('$home/Downloads');
        if (dir.existsSync()) return dir.path;
      }
    } else if (Platform.isWindows) {
      final profile = Platform.environment['USERPROFILE'];
      if (profile != null && profile.isNotEmpty) {
        final dir = Directory('$profile\\Downloads');
        if (dir.existsSync()) return dir.path;
      }
    }
    return null;
  }

  Future<void> _downloadToDevice(BuildContext surfaceCtx) async {
    if (_isDownloading) return;
    setState(() => _isDownloading = true);
    try {
      final localPng = await _ensureLocalPngFile();
      if (localPng == null || !File(localPng).existsSync()) {
        if (surfaceCtx.mounted) {
          showSafeReaderToast(surfaceCtx, '暂未获取到可保存的 PNG 图像文件');
        }
        return;
      }

      if (Platform.isMacOS || Platform.isWindows || Platform.isLinux) {
        final chosenPath = await FilePicker.platform.saveFile(
          dialogTitle: '保存高清图解到本机',
          fileName: _buildSafeDownloadFileName(),
          initialDirectory: _defaultDesktopDownloadsDir(),
          type: FileType.custom,
          allowedExtensions: const ['png'],
        );
        if (chosenPath == null || chosenPath.trim().isEmpty) {
          return;
        }
        final destPath = chosenPath.toLowerCase().endsWith('.png')
            ? chosenPath
            : '$chosenPath.png';
        await File(localPng).copy(destPath);
        ReaderHaptics.lightTap();
        if (surfaceCtx.mounted) {
          showSafeReaderToast(surfaceCtx, '✅ 已保存高清图片至：$destPath');
        }
        return;
      }

      if (Platform.isIOS || Platform.isAndroid) {
        final safeFileName = _buildSafeDownloadFileName();
        final res = await _mediaSaverChannel.invokeMapMethod<String, dynamic>(
          'saveImageToPhotos',
          {'path': localPng, 'fileName': safeFileName},
        );
        if (res?['ok'] == true) {
          ReaderHaptics.lightTap();
          if (surfaceCtx.mounted) {
            showSafeReaderToast(surfaceCtx, '✅ 已保存高清图片至系统相册');
          }
          return;
        }
        if (Platform.isAndroid) {
          final bytes = await File(localPng).readAsBytes();
          final saved = await FilePicker.platform.saveFile(
            dialogTitle: '保存高清图解',
            fileName: safeFileName,
            type: FileType.custom,
            allowedExtensions: const ['png'],
            bytes: bytes,
          );
          if (saved != null && saved.isNotEmpty && surfaceCtx.mounted) {
            ReaderHaptics.lightTap();
            showSafeReaderToast(surfaceCtx, '✅ 已保存高清图片至本机');
          }
          return;
        }
        await Share.shareXFiles(
          [XFile(localPng, mimeType: 'image/png')],
          text: widget.asset.title,
        );
        return;
      }

      await Share.shareXFiles(
        [XFile(localPng, mimeType: 'image/png')],
        text: widget.asset.title,
      );
    } catch (e) {
      if (surfaceCtx.mounted) {
        showSafeReaderToast(surfaceCtx, '保存图片失败：$e');
      }
    } finally {
      if (mounted) {
        setState(() => _isDownloading = false);
      }
    }
  }

  Future<void> _saveToDocumentHighlight() async {
    final doc = ref.read(activeDocumentProvider).doc;
    if (doc == null || _savingNote) return;
    setState(() => _savingNote = true);
    try {
      final ossUrl = _healedOssUrl ?? widget.asset.ossUrl;
      final imgMd = _isUsableRemoteUrl(ossUrl)
          ? '![${widget.asset.title}]($ossUrl)'
          : (_resolvedPngPath != null
              ? '【本地高清图解】$_resolvedPngPath'
              : widget.asset.title);
      await ref.read(activeDocumentProvider.notifier).createHighlight(
            text: widget.asset.title,
            note: '$imgMd\n\n> ReaderQ Codex image-2 高清图解',
            color: 'green',
            tags: const ['visual_note'],
          );
      if (mounted) {
        setState(() {
          _savingNote = false;
          _savedDone = true;
        });
        showSafeReaderToast(context, '✅ 已存入本篇划线笔记');
      }
    } catch (_) {
      if (mounted) setState(() => _savingNote = false);
    }
  }

  void _openFullScreenPreview(BuildContext context, ReaderPalette palette) {
    showDialog<void>(
      context: context,
      useSafeArea: false,
      barrierColor: Colors.black.withValues(alpha: 0.78),
      builder: (ctx) {
        return Consumer(
          builder: (ctx, dialogRef, _) {
            final mq = MediaQuery.of(ctx);
            final duoSafe = dialogRef
                .read(duoShellStateProvider)
                .modalHorizontalSafePadding(mq);
            final hasDoc = _targetDocumentId() != null;
            final isCoverNow = _computeIsCurrentCover();

            return Dialog(
              backgroundColor: palette.surface,
              insetPadding: EdgeInsets.fromLTRB(
                18 + duoSafe.left,
                24,
                18 + duoSafe.right,
                24,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
                side: BorderSide(color: palette.border),
              ),
              child: ConstrainedBox(
                constraints:
                    const BoxConstraints(maxWidth: 1080, maxHeight: 820),
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 10),
                      child: Row(
                        children: [
                          Icon(LucideIcons.sparkles,
                              size: 16, color: palette.accent),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              widget.asset.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w700,
                                color: palette.textPrimary,
                              ),
                            ),
                          ),
                          if (hasDoc) ...[
                            const SizedBox(width: 6),
                            ShadButton.outline(
                              size: ShadButtonSize.sm,
                              onPressed: _isSettingCover
                                  ? null
                                  : () => _toggleArticleCover(
                                        ctx,
                                        isCurrentlyCover: isCoverNow,
                                      ),
                              icon: Icon(
                                isCoverNow
                                    ? LucideIcons.undo2
                                    : LucideIcons.imagePlus,
                                size: 13.5,
                                color: isCoverNow
                                    ? const Color(0xFF10B981)
                                    : palette.accent,
                              ),
                              child: Text(
                                isCoverNow ? '恢复原封面' : '设为封面',
                                style: TextStyle(
                                  fontSize: 12.2,
                                  fontWeight: FontWeight.w600,
                                  color: palette.textPrimary,
                                ),
                              ),
                            ),
                          ],
                          const SizedBox(width: 6),
                          ShadButton.outline(
                            size: ShadButtonSize.sm,
                            onPressed: _isDownloading
                                ? null
                                : () => _downloadToDevice(ctx),
                            icon: Icon(
                              LucideIcons.download,
                              size: 13.5,
                              color: palette.accent,
                            ),
                            child: Text(
                              (Platform.isIOS || Platform.isAndroid)
                                  ? '存入相册'
                                  : '下载图片',
                              style: TextStyle(
                                fontSize: 12.2,
                                fontWeight: FontWeight.w600,
                                color: palette.textPrimary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          IconButton(
                            visualDensity: VisualDensity.compact,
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
                        padding: const EdgeInsets.all(12),
                        child: InteractiveViewer(
                          minScale: 0.75,
                          maxScale: 5.0,
                          child: Center(
                            child: _buildPreviewBody(palette, null),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildPreviewBody(ReaderPalette palette, double? maxHeight) {
    final pngPath = _resolvedPngPath;
    if (pngPath != null && pngPath.isNotEmpty && File(pngPath).existsSync()) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(11),
        child: Image.file(
          File(pngPath),
          height: maxHeight,
          width: maxHeight == null ? null : double.infinity,
          fit: BoxFit.contain,
          filterQuality: FilterQuality.high,
        ),
      );
    }

    final ossUrl = _healedOssUrl ?? widget.asset.ossUrl;
    if (_isUsableRemoteUrl(ossUrl)) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(11),
        child: CachedNetworkImage(
          imageUrl: ossUrl!,
          height: maxHeight,
          width: maxHeight == null ? null : double.infinity,
          fit: BoxFit.contain,
          filterQuality: FilterQuality.high,
          placeholder: (_, __) => SizedBox(
            height: maxHeight ?? 180,
            child: Center(
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: palette.accent,
                ),
              ),
            ),
          ),
          errorWidget: (_, __, ___) {
            if (!_triedNetworkFallback) {
              _triedNetworkFallback = true;
              Future.microtask(_ensureLocalPngFile);
            }
            return SizedBox(
              height: maxHeight ?? 160,
              child: Center(
                child: Text(
                  '正在重连加载高清图解…',
                  style: TextStyle(fontSize: 12, color: palette.textSecondary),
                ),
              ),
            );
          },
        ),
      );
    }

    if (_isFetchingPng) {
      return SizedBox(
        height: maxHeight ?? 180,
        child: Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 15,
                height: 15,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: palette.accent),
              ),
              const SizedBox(width: 8),
              Text(
                '正在加载高清 PNG 图解…',
                style: TextStyle(fontSize: 12.2, color: palette.textSecondary),
              ),
            ],
          ),
        ),
      );
    }

    return Container(
      height: maxHeight ?? 150,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(12),
      child: Text(
        '视觉图解已就绪 (${ossUrl ?? widget.asset.localPath ?? ""})',
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 12, color: palette.textSecondary),
      ),
    );
  }

  String _badgeLabel() {
    switch (widget.asset.assetType) {
      case 'diagram':
        return 'Codex image-2 图解';
      case 'sketchnote':
        return '手绘视觉笔记';
      case 'cover':
        return '专属艺术封面';
      case 'quote_card':
        return '精选金句海报';
      default:
        return 'AI 高清图像';
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
    final previewHeight = widget.compact ? 200.0 : 250.0;
    final hasTargetDoc = _targetDocumentId() != null;
    final isCurrentCover = _computeIsCurrentCover();

    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: palette.surfaceElevated.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isCurrentCover
              ? const Color(0xFF10B981).withValues(alpha: 0.65)
              : palette.border,
        ),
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
                      _badgeLabel(),
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: palette.accent,
                      ),
                    ),
                  ),
                  if (isCurrentCover) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: const Color(0xFF10B981).withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: const Text(
                        '🖼️ 当前封面',
                        style: TextStyle(
                          fontSize: 10.8,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF10B981),
                        ),
                      ),
                    ),
                  ] else if (_isUsableRemoteUrl(
                      _healedOssUrl ?? widget.asset.ossUrl)) ...[
                    const SizedBox(width: 6),
                    Text(
                      '☁️ 已同步 OSS',
                      style:
                          TextStyle(fontSize: 11, color: palette.textSecondary),
                    ),
                  ],
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: '全屏高清缩放预览',
                    onPressed: () => _openFullScreenPreview(context, palette),
                    icon: Icon(LucideIcons.maximize2,
                        size: 14, color: palette.textSecondary),
                  ),
                  if (hasTargetDoc)
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: isCurrentCover
                          ? '已设为文章封面（点击恢复默认封面）'
                          : '将此图设为文章封面',
                      onPressed: _isSettingCover
                          ? null
                          : () => _toggleArticleCover(
                                context,
                                isCurrentlyCover: isCurrentCover,
                              ),
                      icon: _isSettingCover
                          ? SizedBox(
                              width: 13,
                              height: 13,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.8,
                                color: palette.accent,
                              ),
                            )
                          : Icon(
                              isCurrentCover
                                  ? LucideIcons.imagePlay
                                  : LucideIcons.imagePlus,
                              size: 14,
                              color: isCurrentCover
                                  ? const Color(0xFF10B981)
                                  : palette.textSecondary,
                            ),
                    ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: (Platform.isIOS || Platform.isAndroid)
                        ? '保存到系统相册'
                        : '下载保存高清图片到本机',
                    onPressed: _isDownloading
                        ? null
                        : () => _downloadToDevice(context),
                    icon: _isDownloading
                        ? SizedBox(
                            width: 13,
                            height: 13,
                            child: CircularProgressIndicator(
                              strokeWidth: 1.8,
                              color: palette.accent,
                            ),
                          )
                        : Icon(
                            LucideIcons.download,
                            size: 14,
                            color: palette.textSecondary,
                          ),
                  ),
                  if (widget.asset.documentId != null)
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: _savedDone ? '已存入本篇划线笔记' : '存入本篇划线笔记',
                      onPressed: _savedDone ? null : _saveToDocumentHighlight,
                      icon: Icon(
                        _savedDone
                            ? LucideIcons.check
                            : LucideIcons.bookmarkPlus,
                        size: 14,
                        color: _savedDone
                            ? const Color(0xFF10B981)
                            : palette.textSecondary,
                      ),
                    ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: '分享或复制 OSS 链接',
                    onPressed: () async {
                      final url = _healedOssUrl ?? widget.asset.ossUrl;
                      if (_isUsableRemoteUrl(url)) {
                        await Clipboard.setData(ClipboardData(text: url!));
                        if (context.mounted) {
                          showSafeReaderToast(context, '已复制 OSS 图床链接到剪贴板');
                        }
                        return;
                      }
                      final local = await _ensureLocalPngFile();
                      if (local != null && File(local).existsSync()) {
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
