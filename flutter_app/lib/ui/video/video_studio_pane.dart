import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../common/native_latex_math.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:readerq_ffi/readerq_ffi.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:super_sliver_list/super_sliver_list.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../models/reader_models.dart';
import '../../state/app_providers.dart';
import '../../theme/reader_theme.dart';

enum _SubtitleLangMode { bilingual, enOnly, zhOnly }

enum _StudioRightTab { subtitles, aiBlog }

class _VideoEmbedSpec {
  final String provider; // 'youtube' | 'bilibili' | 'direct'
  final String rawUrl;
  final String? videoId;
  final String? coverUrl;

  const _VideoEmbedSpec({
    required this.provider,
    required this.rawUrl,
    this.videoId,
    this.coverUrl,
  });

  static _VideoEmbedSpec parse(DocumentMeta meta) {
    final raw = (meta.sourceUrl?.trim().isNotEmpty == true
            ? meta.sourceUrl!
            : (meta.url ?? ''))
        .trim();
    final lower = raw.toLowerCase();

    // YouTube detection: watch?v=, youtu.be/, shorts/, embed/
    String? ytId;
    final uri = Uri.tryParse(raw);
    if (uri != null) {
      if (lower.contains('youtu.be/')) {
        final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
        if (segs.isNotEmpty) ytId = segs.first;
      } else if (lower.contains('youtube.com/watch')) {
        ytId = uri.queryParameters['v'];
      } else if (lower.contains('youtube.com/shorts/') ||
          lower.contains('youtube.com/embed/')) {
        final idx = uri.pathSegments
            .indexWhere((s) => s == 'shorts' || s == 'embed');
        if (idx >= 0 && idx + 1 < uri.pathSegments.length) {
          ytId = uri.pathSegments[idx + 1];
        }
      }
    }
    if (ytId != null && ytId.isNotEmpty) {
      return _VideoEmbedSpec(
        provider: 'youtube',
        rawUrl: raw,
        videoId: ytId,
        coverUrl: meta.imageUrl?.isNotEmpty == true
            ? meta.imageUrl
            : 'https://i.ytimg.com/vi/$ytId/hqdefault.jpg',
      );
    }

    // Bilibili detection: BV... or av...
    final bvMatch =
        RegExp(r'(BV[0-9A-Za-z]{10})', caseSensitive: true).firstMatch(raw);
    if (bvMatch != null || lower.contains('bilibili.com')) {
      return _VideoEmbedSpec(
        provider: 'bilibili',
        rawUrl: raw,
        videoId: bvMatch?.group(1),
        coverUrl: meta.imageUrl,
      );
    }

    return _VideoEmbedSpec(
      provider: 'direct',
      rawUrl: raw,
      coverUrl: meta.imageUrl,
    );
  }
}

/// 6-Platform Adaptive Video Studio:
/// - Foldable Tabletop (`isTabletop == true`) or narrow portrait (`width < 820`): Vertical Split
///   (Top = Video Player + Cinema Subtitle Overlay, Bottom = Bilingual Lyrics / AI Video Blog)
/// - Wide Desktop / iPad / Unfolded (`width >= 820 && !isTabletop`): Resizable Horizontal Split
///   (Left = Video Player + Cinema Subtitle Overlay, Right = 120Hz Apple Music-style Synced Bilingual Lyrics)
class VideoStudioPane extends ConsumerStatefulWidget {
  final DocumentFull doc;
  final bool isTabletop;

  const VideoStudioPane({
    super.key,
    required this.doc,
    this.isTabletop = false,
  });

  @override
  ConsumerState<VideoStudioPane> createState() => _VideoStudioPaneState();
}

class _VideoStudioPaneState extends ConsumerState<VideoStudioPane> {
  /// High-frequency timecode notifier: updates NEVER call `setState`, so `WebViewWidget` NEVER rebuilds!
  final ValueNotifier<double> currentTimeSec = ValueNotifier<double>(0.0);
  final ValueNotifier<int> _activeSegmentIndex = ValueNotifier<int>(-1);

  final ListController _lyricListController = ListController();
  final ScrollController _lyricScrollController = ScrollController();

  WebViewController? _webController;
  bool _webViewAvailable = false;
  String? _webInitError;

  Timer? _timecodePollTimer;
  Timer? _simulatedClockTimer;
  bool _simulatedPlaying = false;

  List<SubtitleSegment> _segments = const [];
  bool _isLoadingSubtitles = true;
  bool _isTranslating = false;
  void Function()? _cancelTranslateFn;
  String? _subtitleError;

  double _horizontalSplitRatio = 0.48;
  bool _autoScrollLyrics = true;
  bool _showCinemaOverlay = true;
  _SubtitleLangMode _langMode = _SubtitleLangMode.bilingual;
  _StudioRightTab _rightTab = _StudioRightTab.subtitles;
  String _searchQuery = '';
  final TextEditingController _searchCtrl = TextEditingController();

  late _VideoEmbedSpec _embedSpec;

  bool get _canUseNativeWebView {
    if (kIsWeb) return false;
    if (Platform.isWindows || Platform.isLinux) return false;
    return (Platform.isIOS || Platform.isAndroid || Platform.isMacOS) &&
        WebViewPlatform.instance != null;
  }

  @override
  void initState() {
    super.initState();
    _embedSpec = _VideoEmbedSpec.parse(widget.doc.meta);
    currentTimeSec.addListener(_onTimecodeUpdated);
    _initVideoPlayer();
    _loadSubtitles();
  }

  @override
  void didUpdateWidget(covariant VideoStudioPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.doc.meta.id != widget.doc.meta.id) {
      _cancelTranslateFn?.call();
      _cancelTranslateFn = null;
      _stopTimers();
      currentTimeSec.value = 0.0;
      _activeSegmentIndex.value = -1;
      _embedSpec = _VideoEmbedSpec.parse(widget.doc.meta);
      _initVideoPlayer();
      _loadSubtitles();
    }
  }

  @override
  void dispose() {
    _cancelTranslateFn?.call();
    _stopTimers();
    currentTimeSec.removeListener(_onTimecodeUpdated);
    currentTimeSec.dispose();
    _activeSegmentIndex.dispose();
    _lyricListController.dispose();
    _lyricScrollController.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _stopTimers() {
    _timecodePollTimer?.cancel();
    _timecodePollTimer = null;
    _simulatedClockTimer?.cancel();
    _simulatedClockTimer = null;
    _simulatedPlaying = false;
  }

  void _onTimecodeUpdated() {
    final t = currentTimeSec.value;
    if (_segments.isEmpty) {
      if (_activeSegmentIndex.value != -1) {
        _activeSegmentIndex.value = -1;
      }
      return;
    }

    // Binary search for active segment at `t`
    int found = -1;
    int low = 0;
    int high = _segments.length - 1;
    while (low <= high) {
      final mid = (low + high) >> 1;
      final seg = _segments[mid];
      if (t < seg.startSec) {
        high = mid - 1;
      } else if (t > seg.endSec) {
        low = mid + 1;
      } else {
        found = mid;
        break;
      }
    }
    // Keep most recent started subtitle if between two tightly spaced lines (< 1.4s gap)
    if (found == -1 && high >= 0 && high < _segments.length) {
      final prev = _segments[high];
      if (t >= prev.startSec && (t - prev.endSec) <= 1.4) {
        found = high;
      }
    }

    if (found != _activeSegmentIndex.value) {
      _activeSegmentIndex.value = found;
      if (found >= 0 &&
          _autoScrollLyrics &&
          _rightTab == _StudioRightTab.subtitles &&
          _searchQuery.isEmpty &&
          _lyricListController.isAttached &&
          _lyricScrollController.hasClients) {
        _lyricListController.animateToItem(
          index: found,
          scrollController: _lyricScrollController,
          alignment: 0.36,
          duration: (_) => const Duration(milliseconds: 280),
          curve: (_) => Curves.easeOutCubic,
        );
      }
    }
  }

  void _initVideoPlayer() {
    if (!_canUseNativeWebView || _embedSpec.rawUrl.isEmpty) {
      setState(() {
        _webController = null;
        _webViewAvailable = false;
        _webInitError = null;
      });
      return;
    }

    try {
      final ctrl = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setBackgroundColor(const Color(0xFF000000))
        ..addJavaScriptChannel(
          'ReaderQPlayer',
          onMessageReceived: (JavaScriptMessage msg) {
            final parsed = double.tryParse(msg.message.trim());
            if (parsed != null && parsed >= 0 && parsed.isFinite) {
              if ((parsed - currentTimeSec.value).abs() >= 0.08) {
                currentTimeSec.value = parsed;
              }
            }
          },
        )
        ..setNavigationDelegate(
          NavigationDelegate(
            onPageFinished: (_) => _injectHtml5TimecodeBridge(),
          ),
        );

      if (_embedSpec.provider == 'youtube' && _embedSpec.videoId != null) {
        ctrl.loadHtmlString(
          _buildYouTubeEmbedHtml(_embedSpec.videoId!),
          baseUrl: 'https://www.youtube-nocookie.com',
        );
      } else if (_embedSpec.provider == 'bilibili' &&
          _embedSpec.videoId != null) {
        ctrl.loadHtmlString(
          _buildBilibiliEmbedHtml(_embedSpec.videoId!),
          baseUrl: 'https://player.bilibili.com',
        );
      } else {
        final uri = Uri.tryParse(_embedSpec.rawUrl);
        if (uri != null) {
          ctrl.loadRequest(uri);
        }
      }

      setState(() {
        _webController = ctrl;
        _webViewAvailable = true;
        _webInitError = null;
      });

      // Fallback lightweight JS poll (updates ValueNotifier only — zero widget tree rebuilds!)
      _timecodePollTimer =
          Timer.periodic(const Duration(milliseconds: 300), (_) async {
        final c = _webController;
        if (!mounted || c == null) return;
        try {
          final res = await c.runJavaScriptReturningResult(
            '(window.__rqGetTime ? window.__rqGetTime() : (document.querySelector("video") ? document.querySelector("video").currentTime : -1))',
          );
          final parsed = double.tryParse(res.toString().replaceAll('"', ''));
          if (parsed != null && parsed >= 0 && parsed.isFinite) {
            if ((parsed - currentTimeSec.value).abs() >= 0.08) {
              currentTimeSec.value = parsed;
            }
          }
        } catch (_) {}
      });
    } catch (e) {
      setState(() {
        _webController = null;
        _webViewAvailable = false;
        _webInitError = e.toString();
      });
    }
  }

  Future<void> _injectHtml5TimecodeBridge() async {
    final c = _webController;
    if (c == null) return;
    try {
      await c.runJavaScript('''
        (function() {
          if (window.__rqBridgeInstalled) return;
          window.__rqBridgeInstalled = true;
          window.__rqSeekTo = window.__rqSeekTo || function(sec) {
            var v = document.querySelector('video');
            if (v) { v.currentTime = sec; v.play && v.play(); }
          };
          window.__rqTogglePlay = window.__rqTogglePlay || function() {
            var v = document.querySelector('video');
            if (v) { if (v.paused) v.play(); else v.pause(); }
          };
          setInterval(function() {
            var t = -1;
            if (window.__rqGetTime) {
              t = window.__rqGetTime();
            } else {
              var v = document.querySelector('video');
              if (v && !isNaN(v.currentTime)) t = v.currentTime;
            }
            if (t >= 0 && window.ReaderQPlayer) {
              window.ReaderQPlayer.postMessage(String(t));
            }
          }, 220);
        })();
      ''');
    } catch (_) {}
  }

  String _buildYouTubeEmbedHtml(String videoId) {
    final safeId = videoId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
    return '''
<!DOCTYPE html>
<html>
<head>
  <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no">
  <style>
    html, body { margin: 0; padding: 0; width: 100%; height: 100%; background: #000; overflow: hidden; }
    #player { width: 100%; height: 100%; border: 0; }
  </style>
</head>
<body>
  <div id="player"></div>
  <script>
    var ytPlayer = null;
    var tag = document.createElement('script');
    tag.src = "https://www.youtube.com/iframe_api";
    var firstScriptTag = document.getElementsByTagName('script')[0];
    firstScriptTag.parentNode.insertBefore(tag, firstScriptTag);

    function onYouTubeIframeAPIReady() {
      ytPlayer = new YT.Player('player', {
        videoId: '$safeId',
        playerVars: {
          'playsinline': 1,
          'rel': 0,
          'modestbranding': 1,
          'iv_load_policy': 3
        },
        events: {
          'onReady': function() {
            setInterval(function() {
              if (ytPlayer && ytPlayer.getCurrentTime) {
                var t = ytPlayer.getCurrentTime();
                if (typeof t === 'number' && !isNaN(t) && window.ReaderQPlayer) {
                  window.ReaderQPlayer.postMessage(String(t));
                }
              }
            }, 200);
          }
        }
      });
    }

    window.__rqGetTime = function() {
      if (ytPlayer && ytPlayer.getCurrentTime) return ytPlayer.getCurrentTime() || 0;
      var v = document.querySelector('video');
      return v ? v.currentTime : -1;
    };
    window.__rqSeekTo = function(sec) {
      if (ytPlayer && ytPlayer.seekTo) {
        ytPlayer.seekTo(sec, true);
        if (ytPlayer.playVideo) ytPlayer.playVideo();
        return;
      }
      var v = document.querySelector('video');
      if (v) { v.currentTime = sec; v.play(); }
    };
    window.__rqTogglePlay = function() {
      if (ytPlayer && ytPlayer.getPlayerState) {
        var st = ytPlayer.getPlayerState();
        if (st === 1) ytPlayer.pauseVideo();
        else ytPlayer.playVideo();
        return;
      }
      var v = document.querySelector('video');
      if (v) { if (v.paused) v.play(); else v.pause(); }
    };
  </script>
</body>
</html>
''';
  }

  String _buildBilibiliEmbedHtml(String bvid) {
    final safeBv = bvid.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
    return '''
<!DOCTYPE html>
<html>
<head>
  <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0">
  <style>
    html, body, iframe { margin: 0; padding: 0; width: 100%; height: 100%; background: #000; border: 0; overflow: hidden; }
  </style>
</head>
<body>
  <iframe id="bili" src="https://player.bilibili.com/player.html?bvid=$safeBv&high_quality=1&danmaku=0&autoplay=0" allowfullscreen="true" allow="autoplay; fullscreen"></iframe>
</body>
</html>
''';
  }

  Future<void> _loadSubtitles() async {
    if (!ReaderQCoreBridge.instance.isInitialized) {
      setState(() => _isLoadingSubtitles = false);
      return;
    }
    setState(() {
      _isLoadingSubtitles = true;
      _subtitleError = null;
    });
    try {
      final raw = await ReaderQCoreBridge.instance.call('get_subtitles', {
        'id': widget.doc.meta.id,
      }) as List<dynamic>;
      if (!mounted) return;
      final parsed = raw
          .map((e) => SubtitleSegment.fromJson(e as Map<String, dynamic>))
          .toList();
      setState(() {
        _segments = parsed;
        _isLoadingSubtitles = false;
      });
      _onTimecodeUpdated();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoadingSubtitles = false;
        _subtitleError = e.toString();
      });
    }
  }

  Future<void> _seekTo(double seconds) async {
    final clamped = seconds.clamp(0.0, 86400.0);
    currentTimeSec.value = clamped;
    final c = _webController;
    if (c != null && _webViewAvailable) {
      try {
        await c.runJavaScript(
          'if (window.__rqSeekTo) { window.__rqSeekTo($clamped); } else { var v = document.querySelector("video"); if (v) { v.currentTime = $clamped; v.play(); } }',
        );
      } catch (_) {}
    }
  }

  Future<void> _togglePlayPause() async {
    final c = _webController;
    if (c != null && _webViewAvailable) {
      try {
        await c.runJavaScript(
          'if (window.__rqTogglePlay) { window.__rqTogglePlay(); }',
        );
      } catch (_) {}
      return;
    }
    // Simulated timeline clock for external player companion mode (e.g., Windows)
    setState(() => _simulatedPlaying = !_simulatedPlaying);
    _simulatedClockTimer?.cancel();
    if (_simulatedPlaying) {
      _simulatedClockTimer =
          Timer.periodic(const Duration(milliseconds: 200), (_) {
        if (!mounted || !_simulatedPlaying) return;
        currentTimeSec.value = currentTimeSec.value + 0.2;
      });
    }
  }

  Future<void> _importSubtitleFile() async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        dialogTitle: '选择 .srt / .json 字幕文件',
        type: FileType.custom,
        allowedExtensions: const ['srt', 'json', 'vtt', 'txt'],
        withData: true,
      );
      if (picked == null || picked.files.isEmpty) return;
      final pf = picked.files.first;
      String content = '';
      if (pf.bytes != null) {
        content = utf8.decode(pf.bytes!, allowMalformed: true);
      } else if (pf.path != null) {
        content = await File(pf.path!).readAsString();
      }
      if (content.trim().isEmpty) return;
      await _saveRawSubtitleText(content);
    } catch (e) {
      _showToast('导入字幕文件失败：$e', isError: true);
    }
  }

  Future<void> _saveRawSubtitleText(String content) async {
    try {
      final raw = await ReaderQCoreBridge.instance.call('save_subtitles_raw', {
        'id': widget.doc.meta.id,
        'content': content,
      }) as List<dynamic>;
      if (!mounted) return;
      final parsed = raw
          .map((e) => SubtitleSegment.fromJson(e as Map<String, dynamic>))
          .toList();
      setState(() {
        _segments = parsed;
        _subtitleError = null;
      });
      ref.read(libraryRefreshTickProvider.notifier).state++;
      _showToast('成功解析并导入 ${parsed.length} 条时间轴字幕');
    } catch (e) {
      _showToast('解析字幕失败：$e', isError: true);
    }
  }

  Future<void> _openPasteSubtitleDialog() async {
    final palette = ref.read(paletteProvider);
    final pasteCtrl = TextEditingController();
    final submitted = await showDialog<String>(
      context: context,
      builder: (ctx) {
        return Dialog(
          backgroundColor: palette.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: palette.border),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Padding(
              padding: const EdgeInsets.all(22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(LucideIcons.fileText,
                          size: 18, color: palette.accent),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '粘贴 SRT / JSON / 时间轴文本',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: palette.textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '支持标准 .srt 字幕、JSON 数组或 [01:24] 括号时间戳格式，自动压缩落盘至本地冷存储。',
                    style: TextStyle(fontSize: 12.5, color: palette.textMuted),
                  ),
                  const SizedBox(height: 14),
                  ShadInput(
                    controller: pasteCtrl,
                    minLines: 8,
                    maxLines: 12,
                    placeholder: const Text(
                      '1\n00:00:01,000 --> 00:00:04,500\nWelcome to deep reading.\n欢迎来到深度阅读工作台。',
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      ShadButton.outline(
                        size: ShadButtonSize.sm,
                        onPressed: () => Navigator.of(ctx).pop(),
                        child: const Text('取消'),
                      ),
                      const SizedBox(width: 10),
                      ShadButton(
                        size: ShadButtonSize.sm,
                        icon: const Icon(LucideIcons.check, size: 15),
                        onPressed: () =>
                            Navigator.of(ctx).pop(pasteCtrl.text.trim()),
                        child: const Text('解析并保存字幕'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
    pasteCtrl.dispose();
    if (submitted != null && submitted.isNotEmpty) {
      await _saveRawSubtitleText(submitted);
    }
  }

  Future<void> _translateBilingualSubtitles() async {
    if (_isTranslating) {
      _cancelTranslateFn?.call();
      return;
    }
    if (_segments.isEmpty) {
      _showToast('请先导入或粘贴原始视频字幕后再执行双语翻译', isError: true);
      return;
    }
    final task = ReaderQCoreBridge.instance.invokeStream(
      'translate_subtitles_bilingual',
      {'id': widget.doc.meta.id},
    );
    setState(() {
      _isTranslating = true;
      _cancelTranslateFn = task.cancel;
      _subtitleError = null;
    });
    try {
      final res = await task.result as List<dynamic>;
      if (!mounted) return;
      final updated = res
          .map((e) => SubtitleSegment.fromJson(e as Map<String, dynamic>))
          .toList();
      setState(() {
        _segments = updated;
        _isTranslating = false;
        _cancelTranslateFn = null;
        _langMode = _SubtitleLangMode.bilingual;
      });
      ref.read(libraryRefreshTickProvider.notifier).state++;
      _showToast('AI 中英双语字幕生成完成（共 ${updated.length} 条）');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isTranslating = false;
        _cancelTranslateFn = null;
      });
      _showToast('AI 双语翻译未完成：$e', isError: true);
    }
  }

  Future<void> _saveSubtitleHighlight(SubtitleSegment seg) async {
    final lines = <String>[
      if (seg.en.trim().isNotEmpty) seg.en.trim(),
      if (seg.zh.trim().isNotEmpty) seg.zh.trim(),
    ];
    if (lines.isEmpty) return;
    final quote = '[${seg.formattedStart}] ${lines.join('\n')}';
    try {
      await ref.read(activeDocumentProvider.notifier).createHighlight(
            text: quote,
            note: '视频金句摘录 @ ${seg.formattedStart}',
            color: 'yellow',
          );
      _showToast('已划线收藏 [${seg.formattedStart}] 字幕金句');
    } catch (e) {
      _showToast('保存划线失败：$e', isError: true);
    }
  }

  Future<void> _openAuthCookieSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _SecureCookieVaultSheet(
        initialProvider:
            _embedSpec.provider == 'bilibili' ? 'bilibili' : 'youtube',
        canEmbedWebView: _canUseNativeWebView,
      ),
    );
  }

  Future<void> _launchExternalUrl() async {
    final raw = _embedSpec.rawUrl;
    if (raw.isEmpty) return;
    final uri = Uri.tryParse(raw);
    if (uri != null) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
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
        duration: const Duration(seconds: 3),
      ),
    );
  }

  String _formatDuration(double sec) {
    final total = sec.isFinite && sec >= 0 ? sec.toInt() : 0;
    final hrs = total ~/ 3600;
    final mins = ((total % 3600) ~/ 60).toString().padLeft(2, '0');
    final secs = (total % 60).toString().padLeft(2, '0');
    return hrs > 0 ? '$hrs:$mins:$secs' : '$mins:$secs';
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
    final settings = ref.watch(settingsProvider);

    return ColoredBox(
      color: palette.background,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isVertical = widget.isTabletop || constraints.maxWidth < 820;

          if (isVertical) {
            return Column(
              children: [
                Expanded(
                  flex: widget.isTabletop ? 1 : 4,
                  child: _buildVideoPlayerStage(
                    palette,
                    isCompact: true,
                  ),
                ),
                Container(
                  height: widget.isTabletop ? 6 : 1,
                  color: palette.border,
                ),
                Expanded(
                  flex: widget.isTabletop ? 1 : 6,
                  child: _buildStudioPane(palette, settings),
                ),
              ],
            );
          }

          // Wide screen resizable horizontal split (>= 820 && !isTabletop)
          final totalW = constraints.maxWidth;
          const handleW = 8.0;
          final leftW = ((totalW - handleW) * _horizontalSplitRatio)
              .clamp(300.0, totalW - 360.0);

          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: leftW,
                child: _buildVideoPlayerStage(palette, isCompact: false),
              ),
              MouseRegion(
                cursor: SystemMouseCursors.resizeColumn,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onHorizontalDragUpdate: (details) {
                    setState(() {
                      _horizontalSplitRatio =
                          ((_horizontalSplitRatio * totalW + details.delta.dx) /
                                  totalW)
                              .clamp(0.30, 0.68);
                    });
                  },
                  child: Container(
                    width: handleW,
                    color: palette.background,
                    alignment: Alignment.center,
                    child: Container(
                      width: 2,
                      height: 42,
                      decoration: BoxDecoration(
                        color: palette.border,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                ),
              ),
              Expanded(
                child: _buildStudioPane(palette, settings),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildVideoPlayerStage(ReaderPalette palette,
      {required bool isCompact}) {
    return Container(
      color: const Color(0xFF070709),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Video viewport + Cinema Subtitle Overlay
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (_webViewAvailable && _webController != null)
                  RepaintBoundary(
                    child: WebViewWidget(controller: _webController!),
                  )
                else
                  _buildExternalPlayerCard(palette),

                // Cinema Bilingual Subtitle Overlay (rebuilds ONLY on _activeSegmentIndex changes!)
                if (_showCinemaOverlay)
                  Positioned(
                    left: 16,
                    right: 16,
                    bottom: 14,
                    child: IgnorePointer(
                      child: ValueListenableBuilder<int>(
                        valueListenable: _activeSegmentIndex,
                        builder: (context, activeIdx, _) {
                          if (activeIdx < 0 || activeIdx >= _segments.length) {
                            return const SizedBox.shrink();
                          }
                          final seg = _segments[activeIdx];
                          return Center(
                            child: Container(
                              constraints: const BoxConstraints(maxWidth: 680),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.76),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.14),
                                ),
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (seg.en.isNotEmpty &&
                                      _langMode != _SubtitleLangMode.zhOnly)
                                    Text(
                                      seg.en,
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        height: 1.35,
                                      ),
                                    ),
                                  if (seg.zh.isNotEmpty &&
                                      _langMode != _SubtitleLangMode.enOnly) ...[
                                    if (seg.en.isNotEmpty &&
                                        _langMode ==
                                            _SubtitleLangMode.bilingual)
                                      const SizedBox(height: 3),
                                    Text(
                                      seg.zh,
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        color: Color(0xFFFDE047),
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w500,
                                        height: 1.35,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
              ],
            ),
          ),

          // Transport & Auth Cookie Toolbar
          Container(
            padding: EdgeInsets.symmetric(
              horizontal: isCompact ? 10 : 14,
              vertical: 8,
            ),
            decoration: BoxDecoration(
              color: palette.surface,
              border: Border(top: BorderSide(color: palette.border)),
            ),
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: '后退 10 秒',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => _seekTo(currentTimeSec.value - 10),
                      icon: Icon(LucideIcons.rotateCcw,
                          size: 16, color: palette.textSecondary),
                    ),
                    IconButton(
                      tooltip: '播放 / 暂停',
                      visualDensity: VisualDensity.compact,
                      onPressed: _togglePlayPause,
                      icon: Icon(
                        _simulatedPlaying
                            ? LucideIcons.pause
                            : LucideIcons.play,
                        size: 17,
                        color: palette.accent,
                      ),
                    ),
                    IconButton(
                      tooltip: '快进 10 秒',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => _seekTo(currentTimeSec.value + 10),
                      icon: Icon(LucideIcons.rotateCw,
                          size: 16, color: palette.textSecondary),
                    ),
                    const SizedBox(width: 4),
                    ValueListenableBuilder<double>(
                      valueListenable: currentTimeSec,
                      builder: (context, sec, _) {
                        return Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: palette.surfaceElevated,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            _formatDuration(sec),
                            style: TextStyle(
                              fontSize: 12,
                              fontFeatures: const [
                                FontFeature.tabularFigures()
                              ],
                              fontWeight: FontWeight.w600,
                              color: palette.textPrimary,
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ShadButton.outline(
                      size: ShadButtonSize.sm,
                      icon: Icon(
                        LucideIcons.captions,
                        size: 14,
                        color: _showCinemaOverlay
                            ? palette.accent
                            : palette.textMuted,
                      ),
                      onPressed: () => setState(
                          () => _showCinemaOverlay = !_showCinemaOverlay),
                      child: Text(_showCinemaOverlay ? '影院字幕开' : '影院字幕关'),
                    ),
                    ShadButton.outline(
                      size: ShadButtonSize.sm,
                      icon: const Icon(LucideIcons.keyRound, size: 14),
                      onPressed: _openAuthCookieSheet,
                      child: const Text('登录提取字幕凭证'),
                    ),
                    if (_embedSpec.rawUrl.isNotEmpty)
                      ShadButton.ghost(
                        size: ShadButtonSize.sm,
                        icon: const Icon(LucideIcons.externalLink, size: 14),
                        onPressed: _launchExternalUrl,
                        child: const Text('原网页'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Graceful Windows / Desktop / Unregistered-WebView preview & companion player card
  Widget _buildExternalPlayerCard(ReaderPalette palette) {
    final maxEnd =
        _segments.isNotEmpty ? _segments.last.endSec.clamp(10.0, 86400.0) : 600.0;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (_embedSpec.coverUrl != null && _embedSpec.coverUrl!.isNotEmpty)
          Opacity(
            opacity: 0.32,
            child: CachedNetworkImage(
              imageUrl: _embedSpec.coverUrl!,
              fit: BoxFit.cover,
              errorWidget: (_, __, ___) => const SizedBox.shrink(),
            ),
          ),
        Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xAA09090C), Color(0xEE09090C)],
            ),
          ),
          padding: const EdgeInsets.all(24),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 56,
                    height: 56,
                    decoration: BoxDecoration(
                      color: palette.accent.withValues(alpha: 0.22),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: palette.accent.withValues(alpha: 0.6),
                      ),
                    ),
                    child: Icon(
                      LucideIcons.tvMinimalPlay,
                      color: Colors.white,
                      size: 26,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    widget.doc.meta.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    Platform.isWindows
                        ? 'Windows 桌面伴读模式：点击下方在外部浏览器开启高清播放，右侧双语歌词可独立计时跟读'
                        : (_webInitError != null
                            ? '当前环境未挂载内嵌 WebView，可使用外部播放器与伴读时间轴'
                            : '点击打开原始视频链接，或导入字幕开启双语精读'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Color(0xFFA1A1AA),
                      fontSize: 12.5,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      if (_embedSpec.rawUrl.isNotEmpty)
                        ShadButton(
                          size: ShadButtonSize.sm,
                          icon: const Icon(LucideIcons.externalLink, size: 15),
                          onPressed: _launchExternalUrl,
                          child: const Text('在系统浏览器播放视频'),
                        ),
                      ShadButton.secondary(
                        size: ShadButtonSize.sm,
                        icon: Icon(
                          _simulatedPlaying
                              ? LucideIcons.pause
                              : LucideIcons.play,
                          size: 15,
                        ),
                        onPressed: _togglePlayPause,
                        child: Text(_simulatedPlaying ? '暂停伴读计时' : '启动字幕伴读计时'),
                      ),
                    ],
                  ),
                  if (_segments.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    ValueListenableBuilder<double>(
                      valueListenable: currentTimeSec,
                      builder: (context, sec, _) {
                        return SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 3,
                            thumbShape: const RoundSliderThumbShape(
                                enabledThumbRadius: 6),
                          ),
                          child: Slider(
                            value: sec.clamp(0.0, maxEnd),
                            min: 0.0,
                            max: maxEnd,
                            activeColor: palette.accent,
                            inactiveColor: Colors.white24,
                            onChanged: (v) => _seekTo(v),
                          ),
                        );
                      },
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildStudioPane(ReaderPalette palette, AppSettings settings) {
    final activeState = ref.watch(activeDocumentProvider);
    final effectiveDoc = activeState.doc?.meta.id == widget.doc.meta.id
        ? activeState.doc!
        : widget.doc;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Top Segmented Tab & Action Header
        Container(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          decoration: BoxDecoration(
            color: palette.surface,
            border: Border(bottom: BorderSide(color: palette.border)),
          ),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              // Mode Tabs: Bilingual Lyrics vs AI Video Blog
              Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: palette.surfaceElevated,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildModePill(
                      palette: palette,
                      selected: _rightTab == _StudioRightTab.subtitles,
                      icon: LucideIcons.listMusic,
                      label: '120Hz 双语字幕 (${_segments.length})',
                      onTap: () =>
                          setState(() => _rightTab = _StudioRightTab.subtitles),
                    ),
                    const SizedBox(width: 4),
                    _buildModePill(
                      palette: palette,
                      selected: _rightTab == _StudioRightTab.aiBlog,
                      icon: LucideIcons.sparkles,
                      label: 'AI 视频深度博客',
                      onTap: () =>
                          setState(() => _rightTab = _StudioRightTab.aiBlog),
                    ),
                  ],
                ),
              ),

              if (_rightTab == _StudioRightTab.subtitles)
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ShadButton.outline(
                      size: ShadButtonSize.sm,
                      icon: const Icon(LucideIcons.upload, size: 14),
                      onPressed: _importSubtitleFile,
                      child: const Text('导入 SRT/JSON'),
                    ),
                    ShadButton.outline(
                      size: ShadButtonSize.sm,
                      icon: const Icon(LucideIcons.clipboardPaste, size: 14),
                      onPressed: _openPasteSubtitleDialog,
                      child: const Text('粘贴字幕'),
                    ),
                    ShadButton(
                      size: ShadButtonSize.sm,
                      icon: _isTranslating
                          ? const SizedBox(
                              width: 13,
                              height: 13,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(LucideIcons.languages, size: 14),
                      onPressed: _translateBilingualSubtitles,
                      child: Text(
                        _isTranslating ? '取消翻译' : 'AI 生成中英双语字幕',
                      ),
                    ),
                  ],
                )
              else
                Wrap(
                  spacing: 6,
                  children: [
                    ShadButton(
                      size: ShadButtonSize.sm,
                      icon: activeState.isGeneratingBlog
                          ? const SizedBox(
                              width: 13,
                              height: 13,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(LucideIcons.sparkles, size: 14),
                      onPressed: activeState.isGeneratingBlog
                          ? null
                          : () => ref
                              .read(activeDocumentProvider.notifier)
                              .generateAiBlog(
                                force: effectiveDoc.blogMarkdown != null,
                              ),
                      child: Text(
                        activeState.isGeneratingBlog
                            ? '正在重构深度长文...'
                            : (effectiveDoc.blogMarkdown?.isNotEmpty == true
                                ? '重新生成 AI 博客'
                                : '一键生成 AI 视频博客'),
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),

        // Sub-toolbar for lyrics filter & auto-scroll
        if (_rightTab == _StudioRightTab.subtitles && _segments.isNotEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: palette.background,
              border: Border(bottom: BorderSide(color: palette.border)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 34,
                    child: ShadInput(
                      controller: _searchCtrl,
                      placeholder: const Text('检索字幕关键词...'),
                      prefix: Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: Icon(LucideIcons.search,
                            size: 14, color: palette.textMuted),
                      ),
                      onChanged: (v) =>
                          setState(() => _searchQuery = v.trim().toLowerCase()),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                _buildLangChip(palette, _SubtitleLangMode.bilingual, '中英'),
                const SizedBox(width: 4),
                _buildLangChip(palette, _SubtitleLangMode.enOnly, '原文'),
                const SizedBox(width: 4),
                _buildLangChip(palette, _SubtitleLangMode.zhOnly, '中文'),
                const SizedBox(width: 8),
                IconButton(
                  tooltip: _autoScrollLyrics ? '歌词自动跟随已开启' : '歌词自动跟随已暂停',
                  visualDensity: VisualDensity.compact,
                  onPressed: () =>
                      setState(() => _autoScrollLyrics = !_autoScrollLyrics),
                  icon: Icon(
                    LucideIcons.locateFixed,
                    size: 16,
                    color: _autoScrollLyrics
                        ? palette.accent
                        : palette.textMuted,
                  ),
                ),
              ],
            ),
          ),

        // Main Pane Body
        Expanded(
          child: _rightTab == _StudioRightTab.subtitles
              ? _buildLyricsList(palette, settings)
              : _buildAiVideoBlogView(palette, settings, activeState,
                  effectiveDoc),
        ),
      ],
    );
  }

  Widget _buildModePill({
    required ReaderPalette palette,
    required bool selected,
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? palette.surface : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
          boxShadow: selected
              ? [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.06),
                    blurRadius: 4,
                    offset: const Offset(0, 1),
                  ),
                ]
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 14,
              color: selected ? palette.accent : palette.textSecondary,
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? palette.textPrimary : palette.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLangChip(
      ReaderPalette palette, _SubtitleLangMode mode, String label) {
    final active = _langMode == mode;
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: () => setState(() => _langMode = mode),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: active ? palette.accentSoft : palette.surfaceElevated,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: active ? palette.accent : palette.border,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            color: active ? palette.accent : palette.textSecondary,
          ),
        ),
      ),
    );
  }

  Widget _buildLyricsList(ReaderPalette palette, AppSettings settings) {
    if (_isLoadingSubtitles) {
      return Center(
        child: CircularProgressIndicator(color: palette.accent),
      );
    }

    if (_segments.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 54,
                  height: 54,
                  decoration: BoxDecoration(
                    color: palette.accentSoft,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(LucideIcons.captions,
                      size: 26, color: palette.accent),
                ),
                const SizedBox(height: 16),
                Text(
                  '尚未加载视频时间轴字幕',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: palette.textPrimary,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _subtitleError ??
                      '支持直接导入 .srt / .json 字幕文件、粘贴时间轴文本，或配置登录 Cookie 凭证提取后一键生成 AI 中英双语精读字幕。',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.55,
                    color: palette.textSecondary,
                  ),
                ),
                const SizedBox(height: 18),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    ShadButton(
                      size: ShadButtonSize.sm,
                      icon: const Icon(LucideIcons.upload, size: 14),
                      onPressed: _importSubtitleFile,
                      child: const Text('导入 .srt / .json 文件'),
                    ),
                    ShadButton.outline(
                      size: ShadButtonSize.sm,
                      icon: const Icon(LucideIcons.clipboardPaste, size: 14),
                      onPressed: _openPasteSubtitleDialog,
                      child: const Text('粘贴字幕文本'),
                    ),
                    ShadButton.outline(
                      size: ShadButtonSize.sm,
                      icon: const Icon(LucideIcons.keyRound, size: 14),
                      onPressed: _openAuthCookieSheet,
                      child: const Text('登录提取字幕凭证'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }

    final indexedVisible = <({int originalIdx, SubtitleSegment seg})>[];
    for (var i = 0; i < _segments.length; i++) {
      final s = _segments[i];
      if (_searchQuery.isEmpty ||
          s.en.toLowerCase().contains(_searchQuery) ||
          s.zh.toLowerCase().contains(_searchQuery)) {
        indexedVisible.add((originalIdx: i, seg: s));
      }
    }

    return CustomScrollView(
      controller: _lyricScrollController,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 72),
          sliver: SuperSliverList.builder(
            listController:
                _searchQuery.isEmpty ? _lyricListController : null,
            itemCount: indexedVisible.length,
            itemBuilder: (context, idx) {
              final entry = indexedVisible[idx];
              return ValueListenableBuilder<int>(
                valueListenable: _activeSegmentIndex,
                builder: (context, activeOriginalIdx, _) {
                  final isActive = activeOriginalIdx == entry.originalIdx;
                  return _LyricSegmentRow(
                    seg: entry.seg,
                    isActive: isActive,
                    palette: palette,
                    fontSize: settings.fontSize,
                    langMode: _langMode,
                    onSeek: () => _seekTo(entry.seg.startSec),
                    onSaveHighlight: () => _saveSubtitleHighlight(entry.seg),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildAiVideoBlogView(
    ReaderPalette palette,
    AppSettings settings,
    ActiveDocumentState activeState,
    DocumentFull effectiveDoc,
  ) {
    if (activeState.isGeneratingBlog) {
      final partial = activeState.streamingBlogMarkdown ?? '';
      return SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: palette.accentSoft,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: palette.accent,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'AI 正在根据视频字幕与正文流式撰写深度解读博客...',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: palette.accent,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            SelectableText(
              partial.isEmpty ? '正在连接推理模型...' : partial,
              style: TextStyle(
                fontSize: settings.fontSize,
                height: settings.lineHeight,
                color: palette.textPrimary,
              ),
            ),
          ],
        ),
      );
    }

    if (effectiveDoc.blogBlocks.isEmpty &&
        (effectiveDoc.blogMarkdown == null ||
            effectiveDoc.blogMarkdown!.trim().isEmpty)) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(LucideIcons.sparkles, size: 36, color: palette.accent),
                const SizedBox(height: 14),
                Text(
                  '将视频转化为结构化深度长文',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: palette.textPrimary,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '基于已提取的时间轴字幕或摘要，由 AI 提炼核心论点、章节逻辑、对比表格与数学公式，自动持久化并同步至阿里云 OSS。',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.55,
                    color: palette.textSecondary,
                  ),
                ),
                const SizedBox(height: 18),
                ShadButton(
                  icon: const Icon(LucideIcons.sparkles, size: 15),
                  onPressed: () => ref
                      .read(activeDocumentProvider.notifier)
                      .generateAiBlog(force: true),
                  child: const Text('开始生成 AI 视频解读博客'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (effectiveDoc.blogBlocks.isEmpty) {
      return SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: SelectableText(
          effectiveDoc.blogMarkdown ?? '',
          style: TextStyle(
            fontSize: settings.fontSize,
            height: settings.lineHeight,
            color: palette.textPrimary,
          ),
        ),
      );
    }

    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(22, 18, 22, 64),
          sliver: SuperSliverList.builder(
            itemCount: effectiveDoc.blogBlocks.length,
            itemBuilder: (context, idx) {
              return _SimpleBlogBlockView(
                block: effectiveDoc.blogBlocks[idx],
                palette: palette,
                settings: settings,
              );
            },
          ),
        ),
      ],
    );
  }
}

class _LyricSegmentRow extends StatelessWidget {
  final SubtitleSegment seg;
  final bool isActive;
  final ReaderPalette palette;
  final double fontSize;
  final _SubtitleLangMode langMode;
  final VoidCallback onSeek;
  final VoidCallback onSaveHighlight;

  const _LyricSegmentRow({
    required this.seg,
    required this.isActive,
    required this.palette,
    required this.fontSize,
    required this.langMode,
    required this.onSeek,
    required this.onSaveHighlight,
  });

  @override
  Widget build(BuildContext context) {
    final showEn =
        seg.en.trim().isNotEmpty && langMode != _SubtitleLangMode.zhOnly;
    final showZh =
        seg.zh.trim().isNotEmpty && langMode != _SubtitleLangMode.enOnly;

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onSeek,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            decoration: BoxDecoration(
              color: isActive ? palette.cardSelectedBg : Colors.transparent,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: isActive
                    ? palette.accent.withValues(alpha: 0.55)
                    : Colors.transparent,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Timecode badge
                Container(
                  margin: const EdgeInsets.only(top: 2, right: 12),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                  decoration: BoxDecoration(
                    color: isActive ? palette.accent : palette.surfaceElevated,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    seg.formattedStart,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontFeatures: const [FontFeature.tabularFigures()],
                      fontWeight: FontWeight.w700,
                      color: isActive ? palette.onAccent : palette.textMuted,
                    ),
                  ),
                ),

                // Bilingual Lyric Content
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (showEn)
                        Text(
                          seg.en,
                          style: TextStyle(
                            fontSize: isActive ? fontSize + 1.0 : fontSize - 0.5,
                            height: 1.48,
                            fontWeight:
                                isActive ? FontWeight.w700 : FontWeight.w500,
                            color: isActive
                                ? palette.textPrimary
                                : palette.textPrimary.withValues(alpha: 0.84),
                          ),
                        ),
                      if (showZh) ...[
                        if (showEn) const SizedBox(height: 5),
                        Text(
                          seg.zh,
                          style: TextStyle(
                            fontSize:
                                isActive ? fontSize : (fontSize - 1.2).clamp(12, 26),
                            height: 1.5,
                            fontWeight:
                                isActive ? FontWeight.w600 : FontWeight.w400,
                            color: isActive
                                ? palette.accent
                                : palette.textSecondary,
                          ),
                        ),
                      ],
                      if (!showEn && !showZh)
                        Text(
                          seg.en.isNotEmpty ? seg.en : seg.zh,
                          style: TextStyle(
                            fontSize: fontSize - 1,
                            color: palette.textSecondary,
                          ),
                        ),
                    ],
                  ),
                ),

                // Save Quote Highlight Action
                IconButton(
                  tooltip: '收藏此句至划线笔记',
                  visualDensity: VisualDensity.compact,
                  onPressed: onSaveHighlight,
                  icon: Icon(
                    LucideIcons.highlighter,
                    size: 15,
                    color: isActive ? palette.accent : palette.textMuted,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SimpleBlogBlockView extends StatelessWidget {
  final ArticleBlockModel block;
  final ReaderPalette palette;
  final AppSettings settings;

  const _SimpleBlogBlockView({
    required this.block,
    required this.palette,
    required this.settings,
  });

  @override
  Widget build(BuildContext context) {
    final baseFont = settings.fontFamily == 'sans' ? null : 'Georgia';
    switch (block.kind) {
      case 'heading':
        final scale = block.level == 1
            ? 1.42
            : (block.level == 2 ? 1.24 : 1.10);
        return Padding(
          padding: const EdgeInsets.only(top: 18, bottom: 8),
          child: SelectableText(
            block.text,
            style: TextStyle(
              fontSize: settings.fontSize * scale,
              fontWeight: FontWeight.w800,
              height: 1.35,
              color: palette.textPrimary,
              fontFamily: baseFont,
            ),
          ),
        );
      case 'blockquote':
        return Container(
          margin: const EdgeInsets.symmetric(vertical: 8),
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          decoration: BoxDecoration(
            color: palette.surfaceElevated.withValues(alpha: 0.65),
            borderRadius: const BorderRadius.horizontal(
              right: Radius.circular(8),
            ),
            border: Border(
              left: BorderSide(color: palette.accent, width: 3.5),
            ),
          ),
          child: SelectableText(
            block.text,
            style: TextStyle(
              fontSize: settings.fontSize - 0.5,
              height: settings.lineHeight,
              fontStyle: FontStyle.italic,
              color: palette.textSecondary,
            ),
          ),
        );
      case 'code_block':
        return Container(
          margin: const EdgeInsets.symmetric(vertical: 10),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: palette.surfaceElevated,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: palette.border),
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SelectableText(
              block.code,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: (settings.fontSize - 2).clamp(12.0, 20.0),
                height: 1.5,
                color: palette.textPrimary,
              ),
            ),
          ),
        );
      case 'math_block':
        return Container(
          margin: const EdgeInsets.symmetric(vertical: 12),
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
          alignment: Alignment.center,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Math.tex(
              block.latex,
              mathStyle: MathStyle.display,
              textStyle: TextStyle(
                fontSize: settings.fontSize + 1,
                color: palette.textPrimary,
              ),
              onErrorFallback: (_) => SelectableText(
                block.latex,
                style: TextStyle(
                  fontFamily: 'monospace',
                  color: palette.textSecondary,
                ),
              ),
            ),
          ),
        );
      case 'table':
        return Container(
          margin: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            border: Border.all(color: palette.border),
            borderRadius: BorderRadius.circular(8),
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              headingRowColor:
                  WidgetStatePropertyAll(palette.surfaceElevated),
              columns: block.headers
                  .map(
                    (h) => DataColumn(
                      label: Text(
                        h,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: palette.textPrimary,
                        ),
                      ),
                    ),
                  )
                  .toList(),
              rows: block.rows
                  .map(
                    (r) => DataRow(
                      cells: List.generate(
                        block.headers.length,
                        (i) => DataCell(
                          Text(
                            i < r.length ? r[i] : '',
                            style: TextStyle(color: palette.textSecondary),
                          ),
                        ),
                      ),
                    ),
                  )
                  .toList(),
            ),
          ),
        );
      case 'list_item':
        final bullet = block.ordered ? '${block.listIndex}.' : '•';
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 24,
                child: Text(
                  bullet,
                  style: TextStyle(
                    fontSize: settings.fontSize,
                    fontWeight: FontWeight.w700,
                    color: palette.accent,
                  ),
                ),
              ),
              Expanded(
                child: SelectableText(
                  block.text,
                  style: TextStyle(
                    fontSize: settings.fontSize,
                    height: settings.lineHeight,
                    color: palette.textPrimary,
                    fontFamily: baseFont,
                  ),
                ),
              ),
            ],
          ),
        );
      case 'divider':
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 14),
          child: Divider(color: palette.border),
        );
      default:
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: SelectableText(
            block.text,
            style: TextStyle(
              fontSize: settings.fontSize,
              height: settings.lineHeight,
              color: palette.textPrimary,
              fontFamily: baseFont,
            ),
          ),
        );
    }
  }
}

/// Modal Sheet for In-App Secure Auth Cookie Extraction (`m.youtube.com` / `m.bilibili.com`)
/// + Manual Cookie Paste Box across all 6 platforms.
class _SecureCookieVaultSheet extends ConsumerStatefulWidget {
  final String initialProvider;
  final bool canEmbedWebView;

  const _SecureCookieVaultSheet({
    required this.initialProvider,
    required this.canEmbedWebView,
  });

  @override
  ConsumerState<_SecureCookieVaultSheet> createState() =>
      _SecureCookieVaultSheetState();
}

class _SecureCookieVaultSheetState
    extends ConsumerState<_SecureCookieVaultSheet> {
  late String _site; // 'youtube' | 'bilibili'
  late final TextEditingController _cookieCtrl;
  WebViewController? _authWebCtrl;
  bool _showManualPaste = false;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _site = widget.initialProvider == 'bilibili' ? 'bilibili' : 'youtube';
    final settings = ref.read(settingsProvider);
    _cookieCtrl = TextEditingController(
      text: _site == 'bilibili'
          ? (settings.bilibiliCookie ?? '')
          : (settings.youtubeCookie ?? ''),
    );
    _showManualPaste = !widget.canEmbedWebView;
    _initAuthWebView();
  }

  void _initAuthWebView() {
    if (!widget.canEmbedWebView) return;
    try {
      final targetUrl = _site == 'bilibili'
          ? 'https://m.bilibili.com'
          : 'https://m.youtube.com';
      final ctrl = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..loadRequest(Uri.parse(targetUrl));
      _authWebCtrl = ctrl;
    } catch (_) {
      _authWebCtrl = null;
      _showManualPaste = true;
    }
  }

  void _switchSite(String nextSite) {
    if (_site == nextSite) return;
    final settings = ref.read(settingsProvider);
    setState(() {
      _site = nextSite;
      _cookieCtrl.text = nextSite == 'bilibili'
          ? (settings.bilibiliCookie ?? '')
          : (settings.youtubeCookie ?? '');
    });
    if (_authWebCtrl != null) {
      final url = nextSite == 'bilibili'
          ? 'https://m.bilibili.com'
          : 'https://m.youtube.com';
      _authWebCtrl!.loadRequest(Uri.parse(url));
    }
  }

  Future<void> _captureFromWebViewAndSave() async {
    final c = _authWebCtrl;
    if (c == null) return;
    setState(() => _isSaving = true);
    try {
      final res = await c.runJavaScriptReturningResult('document.cookie');
      var cookieStr = res.toString().trim();
      if (cookieStr.startsWith('"') && cookieStr.endsWith('"')) {
        cookieStr = jsonDecode(cookieStr).toString();
      }
      if (cookieStr.trim().isEmpty) {
        if (!mounted) return;
        setState(() {
          _isSaving = false;
          _showManualPaste = true;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('未检测到可读会话 Cookie，请确认已在网页登录或使用下方手动粘贴框。'),
          ),
        );
        return;
      }
      _cookieCtrl.text = cookieStr;
      await _persistCookie(cookieStr);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _showManualPaste = true;
      });
    }
  }

  Future<void> _persistCookie(String rawCookie) async {
    setState(() => _isSaving = true);
    final key = _site == 'bilibili' ? 'bilibili_cookie' : 'youtube_cookie';
    await ref.read(settingsProvider.notifier).updateMap({
      key: rawCookie.trim(),
      if (_site != 'youtube' &&
          ref.read(settingsProvider).youtubeCookie != null)
        'youtube_cookie': ref.read(settingsProvider).youtubeCookie!,
    });
    if (!mounted) return;
    setState(() => _isSaving = false);
    Navigator.of(context).pop();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '已安全保存 ${_site == 'bilibili' ? 'Bilibili' : 'YouTube'} 字幕凭证至本地与加密保险箱配置',
        ),
      ),
    );
  }

  @override
  void dispose() {
    _cookieCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
    final mediaH = MediaQuery.sizeOf(context).height;

    return Container(
      height: mediaH * 0.84,
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 14, 10),
            child: Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(LucideIcons.shieldCheck,
                        size: 18, color: palette.accent),
                    const SizedBox(width: 8),
                    Text(
                      '登录提取字幕凭证（本地安全沙盒）',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                        color: palette.textPrimary,
                      ),
                    ),
                  ],
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ShadButton.outline(
                      size: ShadButtonSize.sm,
                      backgroundColor:
                          _site == 'youtube' ? palette.accentSoft : null,
                      onPressed: () => _switchSite('youtube'),
                      child: const Text('YouTube'),
                    ),
                    const SizedBox(width: 6),
                    ShadButton.outline(
                      size: ShadButtonSize.sm,
                      backgroundColor:
                          _site == 'bilibili' ? palette.accentSoft : null,
                      onPressed: () => _switchSite('bilibili'),
                      child: const Text('Bilibili'),
                    ),
                    if (_authWebCtrl != null) ...[
                      const SizedBox(width: 6),
                      ShadButton.ghost(
                        size: ShadButtonSize.sm,
                        onPressed: () => setState(
                            () => _showManualPaste = !_showManualPaste),
                        child: Text(_showManualPaste ? '返回网页登录' : '手动粘贴 Cookie'),
                      ),
                    ],
                    IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      icon: Icon(LucideIcons.x,
                          size: 18, color: palette.textSecondary),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Divider(height: 1, color: palette.border),
          Expanded(
            child: (_authWebCtrl != null && !_showManualPaste)
                ? Column(
                    children: [
                      Expanded(
                        child: WebViewWidget(controller: _authWebCtrl!),
                      ),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: palette.surfaceElevated,
                          border:
                              Border(top: BorderSide(color: palette.border)),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                '在上方登录 ${_site == 'bilibili' ? 'm.bilibili.com' : 'm.youtube.com'} 后，点击右侧按钮提取当前会话凭证。',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: palette.textSecondary,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            ShadButton(
                              size: ShadButtonSize.sm,
                              enabled: !_isSaving,
                              icon: const Icon(LucideIcons.download, size: 14),
                              onPressed: _captureFromWebViewAndSave,
                              child: const Text('提取并保存 Cookie'),
                            ),
                          ],
                        ),
                      ),
                    ],
                  )
                : SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '粘贴 ${_site == 'bilibili' ? 'Bilibili (SESSDATA=...)' : 'YouTube (Cookie Header / Netscape)'} 凭证',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: palette.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '凭证仅保存在本地 SQLite 数据库，可通过设置页「端到端 AES-256-GCM 保险箱」加密同步至你的全平台设备。',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: palette.textMuted,
                          ),
                        ),
                        const SizedBox(height: 12),
                        ShadInput(
                          controller: _cookieCtrl,
                          minLines: 6,
                          maxLines: 10,
                          placeholder: Text(
                            _site == 'bilibili'
                                ? 'SESSDATA=xxx; bili_jct=yyy; DedeUserID=zzz'
                                : 'VISITOR_INFO1_LIVE=xxx; SID=yyy; __Secure-1PSID=zzz',
                          ),
                        ),
                        const SizedBox(height: 16),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            ShadButton.outline(
                              size: ShadButtonSize.sm,
                              onPressed: () async {
                                final clip =
                                    await Clipboard.getData('text/plain');
                                if (clip?.text != null) {
                                  _cookieCtrl.text = clip!.text!;
                                }
                              },
                              icon: const Icon(LucideIcons.clipboard, size: 14),
                              child: const Text('从剪贴板粘贴'),
                            ),
                            const SizedBox(width: 10),
                            ShadButton(
                              size: ShadButtonSize.sm,
                              enabled: !_isSaving,
                              icon: const Icon(LucideIcons.save, size: 14),
                              onPressed: () =>
                                  _persistCookie(_cookieCtrl.text),
                              child: const Text('保存字幕凭证'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
