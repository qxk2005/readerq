import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:readerq_ffi/readerq_ffi.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:super_sliver_list/super_sliver_list.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:webview_flutter_wkwebview/webview_flutter_wkwebview.dart';

import '../../models/reader_models.dart';
import '../../state/app_providers.dart';
import '../../theme/reader_theme.dart';

/// Triggered when tapping a timestamp (e.g. `02:15` or `[14:30]`) inside the article body or AI blog.
final videoSeekRequestProvider =
    StateProvider<({String docId, double seconds, int tick})?>((ref) => null);

/// Full-bleed cinema mode toggle (`铺满整屏观影` on unfolded `iPhone duo` / foldable / desktop / phone).
final duoVideoFullscreenProvider = StateProvider<bool>((ref) => false);

/// Tracks whether the shared `WKWebView` / `WebView` session currently has an active YouTube login.
final youtubeAccountSignedInProvider = StateProvider<bool>((ref) {
  final saved = ref.watch(settingsProvider.select((s) => s.youtubeCookie));
  return saved != null && saved.trim().isNotEmpty;
});

/// Optional secondary subtitle drawer toggle (`false` = pure Readwise article/transcript body by default!).
final videoShowBilingualSubtitlesProvider =
    StateProvider.family<bool, String>((ref, docId) => false);

class VideoEmbedSpec {
  final String provider; // 'youtube' | 'bilibili' | 'direct'
  final String rawUrl;
  final String? videoId;
  final String? coverUrl;

  const VideoEmbedSpec({
    required this.provider,
    required this.rawUrl,
    this.videoId,
    this.coverUrl,
  });

  static VideoEmbedSpec parse(DocumentMeta meta) {
    final raw = (meta.sourceUrl?.trim().isNotEmpty == true
            ? meta.sourceUrl!
            : (meta.url ?? ''))
        .trim();
    final lower = raw.toLowerCase();

    String? ytId;
    final uri = Uri.tryParse(raw);
    if (uri != null) {
      if (lower.contains('youtu.be/')) {
        final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
        if (segs.isNotEmpty) ytId = segs.first;
      } else if (lower.contains('youtube.com/watch')) {
        ytId = uri.queryParameters['v'];
      } else if (lower.contains('youtube.com/shorts/') ||
          lower.contains('youtube.com/embed/') ||
          lower.contains('youtube.com/live/')) {
        final idx = uri.pathSegments.indexWhere(
          (s) => s == 'shorts' || s == 'embed' || s == 'live',
        );
        if (idx >= 0 && idx + 1 < uri.pathSegments.length) {
          ytId = uri.pathSegments[idx + 1];
        }
      }
    }
    if (ytId != null && ytId.isNotEmpty) {
      final cleanId = ytId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
      return VideoEmbedSpec(
        provider: 'youtube',
        rawUrl: raw,
        videoId: cleanId,
        coverUrl: meta.imageUrl?.isNotEmpty == true
            ? meta.imageUrl
            : 'https://i.ytimg.com/vi/$cleanId/hqdefault.jpg',
      );
    }

    final bvMatch =
        RegExp(r'(BV[0-9A-Za-z]{10})', caseSensitive: true).firstMatch(raw);
    if (bvMatch != null || lower.contains('bilibili.com')) {
      return VideoEmbedSpec(
        provider: 'bilibili',
        rawUrl: raw,
        videoId: bvMatch?.group(1),
        coverUrl: meta.imageUrl,
      );
    }

    return VideoEmbedSpec(
      provider: 'direct',
      rawUrl: raw,
      coverUrl: meta.imageUrl,
    );
  }
}

const String _kMobileSafariUserAgent =
    'Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) '
    'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1';

WebViewController createInlineMediaWebViewController() {
  late final PlatformWebViewControllerCreationParams params;
  if (!kIsWeb &&
      (Platform.isIOS || Platform.isMacOS) &&
      WebViewPlatform.instance is WebKitWebViewPlatform) {
    params = WebKitWebViewControllerCreationParams(
      allowsInlineMediaPlayback: true,
      mediaTypesRequiringUserAction: const <PlaybackMediaTypes>{},
    );
  } else {
    params = const PlatformWebViewControllerCreationParams();
  }

  final ctrl = WebViewController.fromPlatformCreationParams(params);
  if (!kIsWeb &&
      Platform.isAndroid &&
      ctrl.platform is AndroidWebViewController) {
    (ctrl.platform as AndroidWebViewController)
        .setMediaPlaybackRequiresUserGesture(false);
  }
  return ctrl;
}

/// Keeps the active video's `WebViewController` alive across fold/unfold & fullscreen transitions
/// so switching between Outer Screen, Unfolded Left Cinema Stage, and Fullscreen NEVER interrupts playback!
class VideoPlayerSession {
  final String docId;
  final VideoEmbedSpec spec;
  final ValueNotifier<double> currentTimeSec = ValueNotifier<double>(0.0);
  final ValueNotifier<bool> isPlaying = ValueNotifier<bool>(false);
  final ValueNotifier<bool> isSignedIn = ValueNotifier<bool>(false);

  WebViewController? webController;
  bool webViewAvailable = false;
  Timer? _pollTimer;

  VideoPlayerSession({required this.docId, required this.spec}) {
    _initialize();
  }

  static bool get canUseNativeWebView {
    if (kIsWeb) return false;
    if (Platform.isWindows || Platform.isLinux) return false;
    return (Platform.isIOS || Platform.isAndroid || Platform.isMacOS) &&
        WebViewPlatform.instance != null;
  }

  void _initialize() {
    if (!canUseNativeWebView || spec.rawUrl.isEmpty) {
      webViewAvailable = false;
      return;
    }

    try {
      final ctrl = createInlineMediaWebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setBackgroundColor(const Color(0xFF000000))
        ..setUserAgent(_kMobileSafariUserAgent)
        ..addJavaScriptChannel(
          'ReaderQPlayer',
          onMessageReceived: _onJsMessage,
        )
        ..setNavigationDelegate(
          NavigationDelegate(
            onNavigationRequest: (req) {
              final u = req.url.toLowerCase();
              // Block native app-hijack URL schemes ("Open in YouTube / Bilibili App?")
              if (u.startsWith('vnd.youtube:') ||
                  u.startsWith('youtube:') ||
                  u.startsWith('bilibili:') ||
                  u.startsWith('intent:')) {
                return NavigationDecision.prevent;
              }
              return NavigationDecision.navigate;
            },
            onPageStarted: (_) => _injectPureCinemaDomEnhancer(),
            onPageFinished: (_) => _injectPureCinemaDomEnhancer(),
          ),
        );

      _loadInitialVideoTarget(ctrl);
      webController = ctrl;
      webViewAvailable = true;

      _pollTimer = Timer.periodic(const Duration(milliseconds: 350), (_) async {
        final c = webController;
        if (c == null) return;
        try {
          await c.runJavaScript('window.__rqTick && window.__rqTick();');
        } catch (_) {}
      });
    } catch (_) {
      webController = null;
      webViewAvailable = false;
    }
  }

  void _loadInitialVideoTarget(WebViewController ctrl) {
    if (spec.provider == 'youtube' && spec.videoId != null) {
      // First-party `m.youtube.com` watch URL:
      // 1) Zero "前往平台观看" embed blocks
      // 2) 100% shares WKWebView Google / YouTube Premium HttpOnly session cookies (ad-free + 1080p Premium!)
      // 3) Pure Cinema CSS pins `.html5-video-player` to 100% of our 16:9 viewport and hides all page clutter!
      ctrl.loadRequest(
        Uri.parse(
          'https://m.youtube.com/watch?v=${spec.videoId}&playsinline=1&autoplay=1',
        ),
      );
    } else if (spec.provider == 'bilibili' && spec.videoId != null) {
      final safeBv = spec.videoId!.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
      ctrl.loadRequest(
        Uri.parse(
          'https://player.bilibili.com/player.html?bvid=$safeBv&high_quality=1&danmaku=0&autoplay=1',
        ),
      );
    } else {
      final uri = Uri.tryParse(spec.rawUrl);
      if (uri != null) {
        ctrl.loadRequest(uri);
      }
    }
  }

  void _onJsMessage(JavaScriptMessage msg) {
    final raw = msg.message.trim();
    if (raw.isEmpty) return;
    if (raw.startsWith('{')) {
      try {
        final map = jsonDecode(raw) as Map<String, dynamic>;
        final t = (map['t'] as num?)?.toDouble();
        if (t != null && t >= 0 && t.isFinite) {
          if ((t - currentTimeSec.value).abs() >= 0.08) {
            currentTimeSec.value = t;
          }
        }
        final paused = map['paused'];
        if (paused is bool) {
          final playing = !paused;
          if (isPlaying.value != playing) {
            isPlaying.value = playing;
          }
        }
        final auth = map['loggedIn'];
        if (auth is bool && isSignedIn.value != auth) {
          isSignedIn.value = auth;
        }
      } catch (_) {}
      return;
    }
    final parsed = double.tryParse(raw);
    if (parsed != null && parsed >= 0 && parsed.isFinite) {
      currentTimeSec.value = parsed;
    }
  }

  Future<void> _injectPureCinemaDomEnhancer() async {
    final c = webController;
    if (c == null) return;
    final isYt = spec.provider == 'youtube';
    final isBili = spec.provider == 'bilibili';
    try {
      await c.runJavaScript('''
        (function() {
          function applyCinemaCss() {
            if ($isYt && !document.getElementById('rq-yt-pure-cinema')) {
              var st = document.createElement('style');
              st.id = 'rq-yt-pure-cinema';
              st.textContent = `
                html, body {
                  margin: 0 !important;
                  padding: 0 !important;
                  width: 100vw !important;
                  height: 100vh !important;
                  overflow: hidden !important;
                  background: #000 !important;
                  overscroll-behavior: none !important;
                }
                ytm-header,
                ytm-mobile-topbar-renderer,
                .mobile-topbar-header,
                #header-bar,
                ytm-pivot-bar-renderer,
                .player-placeholder-wrapper,
                #player-cinematics-container,
                ytm-slim-video-metadata-section-renderer,
                ytm-item-section-renderer,
                ytm-comment-teaser-renderer,
                .related-chips-slot-wrapper,
                ytm-mealbar-promo-renderer,
                ytm-upsell-dialog-renderer,
                ytm-companion-slot,
                ytm-promoted-sparkles-web-renderer,
                tp-yt-iron-overlay-backdrop,
                .open-app-button,
                .ytm-autonav-bar,
                a[href*="vnd.youtube"] {
                  display: none !important;
                  pointer-events: none !important;
                }
                #player-container-id {
                  position: fixed !important;
                  inset: 0 !important;
                  top: 0 !important;
                  left: 0 !important;
                  right: 0 !important;
                  bottom: 0 !important;
                  width: 100vw !important;
                  height: 100vh !important;
                  max-width: 100vw !important;
                  max-height: 100vh !important;
                  padding: 0 !important;
                  margin: 0 !important;
                  z-index: 9999 !important;
                  background: #000 !important;
                }
                #player-container-id > #player,
                #movie_player,
                #movie_player .html5-video-container {
                  position: absolute !important;
                  top: 0 !important;
                  left: 0 !important;
                  right: 0 !important;
                  bottom: 0 !important;
                  width: 100% !important;
                  height: 100% !important;
                  max-width: 100% !important;
                  max-height: 100% !important;
                  padding: 0 !important;
                  padding-bottom: 0 !important;
                  margin: 0 !important;
                  background: transparent !important;
                }
                #movie_player video.html5-main-video,
                #player-container-id video,
                video {
                  position: absolute !important;
                  top: 0px !important;
                  left: 0px !important;
                  width: 100% !important;
                  height: 100% !important;
                  max-width: 100% !important;
                  max-height: 100% !important;
                  object-fit: contain !important;
                  visibility: visible !important;
                  opacity: 1 !important;
                  transform: none !important;
                }
              `;
              (document.head || document.documentElement).appendChild(st);
              try { window.dispatchEvent(new Event('resize')); } catch (e) {}
            }
            if ($isBili && !document.getElementById('rq-bili-pure-cinema')) {
              var bst = document.createElement('style');
              bst.id = 'rq-bili-pure-cinema';
              bst.textContent = `
                html, body { margin: 0 !important; padding: 0 !important; background: #000 !important; overflow: hidden !important; }
                .bilibili-player-video-sendbar, .bpx-player-sending-bar, .m-navbar, .launch-app-btn { display: none !important; }
              `;
              (document.head || document.documentElement).appendChild(bst);
            }
            var vids = document.querySelectorAll('video');
            for (var i = 0; i < vids.length; i++) {
              var vd = vids[i];
              if (!vd.hasAttribute('playsinline')) vd.setAttribute('playsinline', '');
              if (!vd.hasAttribute('webkit-playsinline')) vd.setAttribute('webkit-playsinline', '');
              if (vd.style.getPropertyValue('top') !== '0px') {
                vd.style.setProperty('top', '0px', 'important');
              }
              if (vd.style.getPropertyValue('left') !== '0px') {
                vd.style.setProperty('left', '0px', 'important');
              }
              if (vd.style.getPropertyValue('width') !== '100%') {
                vd.style.setProperty('width', '100%', 'important');
              }
              if (vd.style.getPropertyValue('height') !== '100%') {
                vd.style.setProperty('height', '100%', 'important');
              }
              if (vd.readyState >= 2 || vd.currentTime > 0.05) {
                var thumb = document.getElementById('player-thumbnail-overlay');
                if (thumb && thumb.style.display !== 'none') {
                  thumb.style.display = 'none';
                }
              }
              if (!window.__rqAutoStarted && vd.readyState >= 1) {
                window.__rqAutoStarted = true;
                vd.muted = false;
                if (vd.paused && vd.play) {
                  vd.play().catch(function() {});
                }
              }
            }
          }

          applyCinemaCss();
          if (!window.__rqObserverInstalled) {
            window.__rqObserverInstalled = true;
            var obs = new MutationObserver(function() { applyCinemaCss(); });
            obs.observe(document.documentElement, { childList: true, subtree: true });
          }

          window.__rqSeekTo = function(sec) {
            var v = document.querySelector('video');
            if (v) {
              v.currentTime = sec;
              if (v.paused && v.play) { v.play().catch(function(){}); }
            }
          };

          window.__rqTogglePlay = function() {
            var v = document.querySelector('video');
            if (v) {
              if (v.paused) { v.play().catch(function(){}); }
              else { v.pause(); }
            }
          };

          window.__rqTick = function() {
            applyCinemaCss();
            var v = document.querySelector('video');
            var loggedIn = false;
            try {
              loggedIn = Boolean(
                (window.ytcfg && window.ytcfg.get && window.ytcfg.get('LOGGED_IN')) ||
                document.cookie.indexOf('SAPISID=') !== -1 ||
                document.cookie.indexOf('SESSDATA=') !== -1
              );
            } catch (e) {}
            if (window.ReaderQPlayer) {
              window.ReaderQPlayer.postMessage(JSON.stringify({
                t: (v && !isNaN(v.currentTime)) ? v.currentTime : -1,
                paused: v ? Boolean(v.paused) : true,
                loggedIn: loggedIn
              }));
            }
          };
        })();
      ''');
    } catch (_) {}
  }

  Future<void> seekTo(double seconds) async {
    final clamped = seconds.clamp(0.0, 86400.0);
    currentTimeSec.value = clamped;
    final c = webController;
    if (c != null && webViewAvailable) {
      try {
        await c.runJavaScript(
          'window.__rqSeekTo && window.__rqSeekTo($clamped);',
        );
      } catch (_) {}
    }
  }

  Future<void> togglePlayPause() async {
    final c = webController;
    if (c != null && webViewAvailable) {
      try {
        await c.runJavaScript(
          'window.__rqTogglePlay && window.__rqTogglePlay();',
        );
      } catch (_) {}
    }
  }

  Future<void> reloadWithFreshAuth() async {
    final c = webController;
    if (c != null && webViewAvailable) {
      final resumeAt = currentTimeSec.value;
      _loadInitialVideoTarget(c);
      if (resumeAt > 2.0) {
        Future<void>.delayed(const Duration(milliseconds: 1800), () {
          seekTo(resumeAt);
        });
      }
    }
  }

  void dispose() {
    _pollTimer?.cancel();
    _pollTimer = null;
    currentTimeSec.dispose();
    isPlaying.dispose();
    isSignedIn.dispose();
  }
}

class VideoPlayerCoordinator {
  VideoPlayerCoordinator._();
  static final VideoPlayerCoordinator instance = VideoPlayerCoordinator._();

  VideoPlayerSession? _activeSession;

  VideoPlayerSession obtainSession(DocumentMeta meta) {
    final existing = _activeSession;
    if (existing != null && existing.docId == meta.id) {
      return existing;
    }
    existing?.dispose();
    final created = VideoPlayerSession(
      docId: meta.id,
      spec: VideoEmbedSpec.parse(meta),
    );
    _activeSession = created;
    return created;
  }

  VideoPlayerSession? get currentSession => _activeSession;

  Future<void> reloadActivePlayer() async {
    await _activeSession?.reloadWithFreshAuth();
  }

  void releaseIfNot(String? keepDocId) {
    if (_activeSession != null && _activeSession!.docId != keepDocId) {
      _activeSession!.dispose();
      _activeSession = null;
    }
  }
}

String formatVideoTimecode(double sec) {
  final total = sec.isFinite && sec >= 0 ? sec.toInt() : 0;
  final hrs = total ~/ 3600;
  final mins = ((total % 3600) ~/ 60).toString().padLeft(2, '0');
  final secs = (total % 60).toString().padLeft(2, '0');
  return hrs > 0 ? '$hrs:$mins:$secs' : '$mins:$secs';
}

/// Pure 16:9 Cinema Video Viewport + Slim 36pt Minimalist Control Bar.
/// Zero developer button clutter — houses `YouTube 会员免广告登录` & optional subtitle tools inside a single `⋯` menu!
class VideoCinemaPlayerCard extends ConsumerStatefulWidget {
  final DocumentFull doc;
  final bool isFullScreenMode;
  final bool expandToFillParent;

  const VideoCinemaPlayerCard({
    super.key,
    required this.doc,
    this.isFullScreenMode = false,
    this.expandToFillParent = false,
  });

  @override
  ConsumerState<VideoCinemaPlayerCard> createState() =>
      _VideoCinemaPlayerCardState();
}

class _VideoCinemaPlayerCardState extends ConsumerState<VideoCinemaPlayerCard> {
  late VideoPlayerSession _session;

  @override
  void initState() {
    super.initState();
    _session = VideoPlayerCoordinator.instance.obtainSession(widget.doc.meta);
    _session.isSignedIn.addListener(_syncSignedInBadge);
  }

  @override
  void didUpdateWidget(covariant VideoCinemaPlayerCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.doc.meta.id != widget.doc.meta.id) {
      _session.isSignedIn.removeListener(_syncSignedInBadge);
      _session = VideoPlayerCoordinator.instance.obtainSession(widget.doc.meta);
      _session.isSignedIn.addListener(_syncSignedInBadge);
    }
  }

  @override
  void dispose() {
    _session.isSignedIn.removeListener(_syncSignedInBadge);
    super.dispose();
  }

  void _syncSignedInBadge() {
    if (!mounted) return;
    if (_session.isSignedIn.value &&
        !ref.read(youtubeAccountSignedInProvider)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          ref.read(youtubeAccountSignedInProvider.notifier).state = true;
        }
      });
    }
  }

  Future<void> _launchExternalBrowser() async {
    final uri = Uri.tryParse(_session.spec.rawUrl);
    if (uri != null) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
    final isSignedIn = ref.watch(youtubeAccountSignedInProvider);
    final showSubs =
        ref.watch(videoShowBilingualSubtitlesProvider(widget.doc.meta.id));

    ref.listen<({String docId, double seconds, int tick})?>(
      videoSeekRequestProvider,
      (_, next) {
        if (next != null && next.docId == widget.doc.meta.id) {
          _session.seekTo(next.seconds);
        }
      },
    );

    final Widget viewportContent =
        _session.webViewAvailable && _session.webController != null
            ? WebViewWidget(
                key: ValueKey('cinema_wv_${widget.doc.meta.id}'),
                controller: _session.webController!,
                gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
                  Factory<EagerGestureRecognizer>(
                    () => EagerGestureRecognizer(),
                  ),
                },
              )
            : _buildDesktopFallbackCover(palette);

    if (widget.isFullScreenMode) {
      return ColoredBox(
        color: Colors.black,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Center(
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: viewportContent,
              ),
            ),
            Positioned(
              top: MediaQuery.paddingOf(context).top + 10,
              left: 14,
              child: _buildFullscreenOverlayPill(
                icon: LucideIcons.minimize2,
                label: '退出大屏 · 返回正文伴读',
                onTap: () =>
                    ref.read(duoVideoFullscreenProvider.notifier).state = false,
              ),
            ),
            Positioned(
              top: MediaQuery.paddingOf(context).top + 10,
              right: 14,
              child: _buildFullscreenOverlayPill(
                icon: isSignedIn ? LucideIcons.badgeCheck : LucideIcons.userCheck,
                label: isSignedIn ? '会员免广告已就绪' : '登录会员免广告',
                onTap: () => showVideoAccountLoginSheet(
                  context,
                  ref,
                  initialProvider: _session.spec.provider,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // True 16:9 Cinema Stage — NEVER crushed into a narrow slit!
        ColoredBox(
          color: Colors.black,
          child: widget.expandToFillParent
              ? Expanded(child: viewportContent)
              : AspectRatio(
                  aspectRatio: 16 / 9,
                  child: viewportContent,
                ),
        ),

        // Ultra-slim 36pt Minimalist Control & Overflow Bar (zero visual clutter!)
        Container(
          height: 38,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(
            color: palette.surface,
            border: Border(
              bottom: BorderSide(color: palette.border),
            ),
          ),
          child: Row(
            children: [
              // Rewind 10s / Play-Pause / Forward 10s / Timecode
              _SlimIconAction(
                icon: LucideIcons.rotateCcw,
                tooltip: '后退 10 秒',
                palette: palette,
                onTap: () =>
                    _session.seekTo((_session.currentTimeSec.value - 10).clamp(0, 86400)),
              ),
              ValueListenableBuilder<bool>(
                valueListenable: _session.isPlaying,
                builder: (_, playing, __) => _SlimIconAction(
                  icon: playing ? LucideIcons.pause : LucideIcons.play,
                  tooltip: playing ? '暂停' : '播放',
                  palette: palette,
                  color: palette.accent,
                  onTap: _session.togglePlayPause,
                ),
              ),
              _SlimIconAction(
                icon: LucideIcons.rotateCw,
                tooltip: '快进 10 秒',
                palette: palette,
                onTap: () => _session.seekTo(_session.currentTimeSec.value + 10),
              ),
              const SizedBox(width: 2),
              Expanded(
                child: ValueListenableBuilder<double>(
                  valueListenable: _session.currentTimeSec,
                  builder: (_, sec, __) => Text(
                    formatVideoTimecode(sec),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontFeatures: const [FontFeature.tabularFigures()],
                      fontWeight: FontWeight.w600,
                      color: palette.textMuted,
                    ),
                  ),
                ),
              ),

              const SizedBox(width: 4),

              // Subtle 1-tap Fullscreen Theater Pill
              InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () =>
                    ref.read(duoVideoFullscreenProvider.notifier).state = true,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                  decoration: BoxDecoration(
                    color: palette.surfaceElevated,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: palette.border),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(LucideIcons.maximize2,
                          size: 11.5, color: palette.textPrimary),
                      const SizedBox(width: 3),
                      Text(
                        '大屏观影',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: palette.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              const SizedBox(width: 4),

              // Minimalist `⋯` Overflow Menu (YouTube Premium Login + Optional AI Bilingual Subtitles + External Link)
              PopupMenuButton<String>(
                tooltip: '视频播放与账号选项',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 180),
                color: palette.surface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(color: palette.border),
                ),
                onSelected: (action) async {
                  switch (action) {
                    case 'login':
                      await showVideoAccountLoginSheet(
                        context,
                        ref,
                        initialProvider: _session.spec.provider,
                      );
                      break;
                    case 'toggle_subs':
                      ref
                          .read(videoShowBilingualSubtitlesProvider(
                                  widget.doc.meta.id)
                              .notifier)
                          .update((v) => !v);
                      break;
                    case 'reload':
                      await _session.reloadWithFreshAuth();
                      break;
                    case 'external':
                      await _launchExternalBrowser();
                      break;
                  }
                },
                itemBuilder: (ctx) => [
                  PopupMenuItem<String>(
                    value: 'login',
                    child: Row(
                      children: [
                        Icon(
                          isSignedIn
                              ? LucideIcons.badgeCheck
                              : LucideIcons.userCheck,
                          size: 15,
                          color: isSignedIn
                              ? const Color(0xFF16A34A)
                              : palette.accent,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _session.spec.provider == 'bilibili'
                                ? (isSignedIn
                                    ? '哔哩哔哩大会员（已登录 · 切换账号）'
                                    : '登录哔哩哔哩大会员高清播放')
                                : (isSignedIn
                                    ? 'YouTube 会员免广告（已登录 · 管理）'
                                    : '登录 YouTube 会员账号（免广告）'),
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: palette.textPrimary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  PopupMenuItem<String>(
                    value: 'toggle_subs',
                    child: Row(
                      children: [
                        Icon(
                          LucideIcons.captions,
                          size: 15,
                          color: showSubs ? palette.accent : palette.textSecondary,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          showSubs ? '切回视频正文文稿阅读' : '导入 / AI 双语时间轴字幕',
                          style: TextStyle(
                            fontSize: 13,
                            color: palette.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  PopupMenuItem<String>(
                    value: 'reload',
                    child: Row(
                      children: [
                        Icon(LucideIcons.refreshCw,
                            size: 14, color: palette.textSecondary),
                        const SizedBox(width: 8),
                        Text(
                          '重新加载视频画面',
                          style: TextStyle(
                            fontSize: 13,
                            color: palette.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_session.spec.rawUrl.isNotEmpty)
                    PopupMenuItem<String>(
                      value: 'external',
                      child: Row(
                        children: [
                          Icon(LucideIcons.externalLink,
                              size: 14, color: palette.textSecondary),
                          const SizedBox(width: 8),
                          Text(
                            '在外部浏览器 / 官方客户端打开',
                            style: TextStyle(
                              fontSize: 13,
                              color: palette.textPrimary,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
                child: Container(
                  width: 30,
                  height: 28,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: palette.surfaceElevated,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: palette.border),
                  ),
                  child: Icon(
                    LucideIcons.ellipsis,
                    size: 15,
                    color: palette.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildFullscreenOverlayPill({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.black.withValues(alpha: 0.65),
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: Colors.white),
              const SizedBox(width: 6),
              Text(
                label,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopFallbackCover(ReaderPalette palette) {
    return Stack(
      fit: StackFit.expand,
      children: [
        if (_session.spec.coverUrl != null &&
            _session.spec.coverUrl!.isNotEmpty)
          Opacity(
            opacity: 0.42,
            child: CachedNetworkImage(
              imageUrl: _session.spec.coverUrl!,
              fit: BoxFit.cover,
              errorWidget: (_, __, ___) => const SizedBox.shrink(),
            ),
          ),
        Center(
          child: ShadButton(
            size: ShadButtonSize.sm,
            icon: const Icon(LucideIcons.externalLink, size: 15),
            onPressed: _launchExternalBrowser,
            child: const Text('在系统浏览器播放高清视频'),
          ),
        ),
      ],
    );
  }
}

class _SlimIconAction extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final ReaderPalette palette;
  final Color? color;
  final VoidCallback onTap;

  const _SlimIconAction({
    required this.icon,
    required this.tooltip,
    required this.palette,
    this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(4.5),
          child: Icon(
            icon,
            size: 14,
            color: color ?? palette.textSecondary,
          ),
        ),
      ),
    );
  }
}

/// Optional on-demand Bilingual Timecode Subtitle Drawer (ONLY shown when user chooses `导入 / AI 双语时间轴字幕` from `⋯`).
class VideoSubtitleCompanionDrawer extends ConsumerStatefulWidget {
  final DocumentFull doc;

  const VideoSubtitleCompanionDrawer({super.key, required this.doc});

  @override
  ConsumerState<VideoSubtitleCompanionDrawer> createState() =>
      _VideoSubtitleCompanionDrawerState();
}

class _VideoSubtitleCompanionDrawerState
    extends ConsumerState<VideoSubtitleCompanionDrawer> {
  final ListController _listCtrl = ListController();
  final ScrollController _scrollCtrl = ScrollController();
  List<SubtitleSegment> _segments = const [];
  bool _isLoading = true;
  bool _isTranslating = false;
  void Function()? _cancelTranslate;
  int _activeIdx = -1;

  @override
  void initState() {
    super.initState();
    _loadSubtitles();
    VideoPlayerCoordinator.instance
        .obtainSession(widget.doc.meta)
        .currentTimeSec
        .addListener(_onTick);
  }

  @override
  void dispose() {
    _cancelTranslate?.call();
    VideoPlayerCoordinator.instance.currentSession?.currentTimeSec
        .removeListener(_onTick);
    _listCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onTick() {
    final sec = VideoPlayerCoordinator.instance.currentSession?.currentTimeSec.value ?? 0.0;
    if (_segments.isEmpty) return;
    int found = -1;
    for (var i = 0; i < _segments.length; i++) {
      if (sec >= _segments[i].startSec && sec <= _segments[i].endSec + 1.0) {
        found = i;
        break;
      }
    }
    if (found != -1 && found != _activeIdx && mounted) {
      setState(() => _activeIdx = found);
      if (_listCtrl.isAttached && _scrollCtrl.hasClients) {
        _listCtrl.animateToItem(
          index: found,
          scrollController: _scrollCtrl,
          alignment: 0.32,
          duration: (_) => const Duration(milliseconds: 240),
          curve: (_) => Curves.easeOutCubic,
        );
      }
    }
  }

  Future<void> _loadSubtitles() async {
    if (!ReaderQCoreBridge.instance.isInitialized) {
      setState(() => _isLoading = false);
      return;
    }
    try {
      final raw = await ReaderQCoreBridge.instance
          .call('get_subtitles', {'id': widget.doc.meta.id}) as List<dynamic>;
      if (!mounted) return;
      setState(() {
        _segments = raw
            .map((e) => SubtitleSegment.fromJson(e as Map<String, dynamic>))
            .toList();
        _isLoading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _importSrtFile() async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        dialogTitle: '选择 .srt / .json 字幕文件',
        type: FileType.custom,
        allowedExtensions: const ['srt', 'json', 'vtt', 'txt'],
        withData: true,
      );
      if (picked == null || picked.files.isEmpty) return;
      final pf = picked.files.first;
      final content = pf.bytes != null
          ? utf8.decode(pf.bytes!, allowMalformed: true)
          : (pf.path != null ? await File(pf.path!).readAsString() : '');
      if (content.trim().isEmpty) return;
      final raw = await ReaderQCoreBridge.instance.call('save_subtitles_raw', {
        'id': widget.doc.meta.id,
        'content': content,
      }) as List<dynamic>;
      if (!mounted) return;
      setState(() {
        _segments = raw
            .map((e) => SubtitleSegment.fromJson(e as Map<String, dynamic>))
            .toList();
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('导入字幕失败：$e')));
    }
  }

  Future<void> _translateBilingual() async {
    if (_isTranslating) {
      _cancelTranslate?.call();
      return;
    }
    if (_segments.isEmpty) return;
    final task = ReaderQCoreBridge.instance.invokeStream(
      'translate_subtitles_bilingual',
      {'id': widget.doc.meta.id},
    );
    setState(() {
      _isTranslating = true;
      _cancelTranslate = task.cancel;
    });
    try {
      final res = await task.result as List<dynamic>;
      if (!mounted) return;
      setState(() {
        _segments = res
            .map((e) => SubtitleSegment.fromJson(e as Map<String, dynamic>))
            .toList();
        _isTranslating = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _isTranslating = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('双语翻译未完成：$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: palette.surfaceElevated,
            border: Border(bottom: BorderSide(color: palette.border)),
          ),
          child: Row(
            children: [
              Icon(LucideIcons.captions, size: 15, color: palette.accent),
              const SizedBox(width: 6),
              Text(
                '时间轴双语字幕 (${_segments.length})',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: palette.textPrimary,
                ),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: _importSrtFile,
                icon: Icon(LucideIcons.upload, size: 13, color: palette.accent),
                label: Text('导入 SRT',
                    style: TextStyle(fontSize: 12, color: palette.accent)),
              ),
              if (_segments.isNotEmpty)
                TextButton.icon(
                  onPressed: _translateBilingual,
                  icon: Icon(LucideIcons.languages,
                      size: 13, color: palette.accent),
                  label: Text(_isTranslating ? '取消翻译' : 'AI 双语翻译',
                      style: TextStyle(fontSize: 12, color: palette.accent)),
                ),
              IconButton(
                tooltip: '返回正文文稿',
                visualDensity: VisualDensity.compact,
                icon: Icon(LucideIcons.x, size: 15, color: palette.textSecondary),
                onPressed: () => ref
                    .read(videoShowBilingualSubtitlesProvider(widget.doc.meta.id)
                        .notifier)
                    .state = false,
              ),
            ],
          ),
        ),
        Expanded(
          child: _isLoading
              ? const Center(child: CircularProgressIndicator())
              : _segments.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '当前视频尚未导入独立 .srt 时间轴文件',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: palette.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              '可点击上方「导入 SRT」载入时间轴，或点击右上角「✕」直接阅读 Readwise 提取的视频正文文稿。',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  fontSize: 12.5, color: palette.textMuted),
                            ),
                          ],
                        ),
                      ),
                    )
                  : SuperListView.builder(
                      listController: _listCtrl,
                      controller: _scrollCtrl,
                      padding: const EdgeInsets.all(14),
                      itemCount: _segments.length,
                      itemBuilder: (ctx, idx) {
                        final seg = _segments[idx];
                        final active = idx == _activeIdx;
                        return InkWell(
                          borderRadius: BorderRadius.circular(10),
                          onTap: () => VideoPlayerCoordinator.instance
                              .currentSession
                              ?.seekTo(seg.startSec),
                          child: Container(
                            margin: const EdgeInsets.only(bottom: 6),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 10),
                            decoration: BoxDecoration(
                              color: active
                                  ? palette.accentSoft
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  seg.formattedStart,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: palette.accent,
                                  ),
                                ),
                                if (seg.en.isNotEmpty) ...[
                                  const SizedBox(height: 3),
                                  Text(
                                    seg.en,
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: active
                                          ? FontWeight.w700
                                          : FontWeight.w500,
                                      color: palette.textPrimary,
                                    ),
                                  ),
                                ],
                                if (seg.zh.isNotEmpty) ...[
                                  const SizedBox(height: 3),
                                  Text(
                                    seg.zh,
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      color: palette.textSecondary,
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
      ],
    );
  }
}

/// Persistent First-Party YouTube Premium / Bilibili Member Account Login Sheet.
/// Shares `WKWebsiteDataStore.default()` / native `WebView` cookies directly with the player
/// so signing into Google/YouTube Premium once enables ad-free 1080p playback across the whole app!
Future<void> showVideoAccountLoginSheet(
  BuildContext context,
  WidgetRef ref, {
  String initialProvider = 'youtube',
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    enableDrag: false,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _VideoMemberAccountLoginSheet(
      initialSite: initialProvider == 'bilibili' ? 'bilibili' : 'youtube',
    ),
  );
}

class _VideoMemberAccountLoginSheet extends ConsumerStatefulWidget {
  final String initialSite;

  const _VideoMemberAccountLoginSheet({required this.initialSite});

  @override
  ConsumerState<_VideoMemberAccountLoginSheet> createState() =>
      _VideoMemberAccountLoginSheetState();
}

class _VideoMemberAccountLoginSheetState
    extends ConsumerState<_VideoMemberAccountLoginSheet> {
  late String _site; // 'youtube' | 'bilibili'
  WebViewController? _authCtrl;
  bool _detectedSignedIn = false;
  String _currentUrl = '';

  static const String _ytLoginUrl =
      'https://accounts.google.com/ServiceLogin?service=youtube&uilel=3&passive=true&continue=https%3A%2F%2Fm.youtube.com%2F';
  static const String _ytAccountHomeUrl = 'https://m.youtube.com';
  static const String _biliLoginUrl =
      'https://passport.bilibili.com/h5-app/passport/login';

  @override
  void initState() {
    super.initState();
    _site = widget.initialSite;
    _detectedSignedIn = ref.read(youtubeAccountSignedInProvider);
    _initLoginWebView();
  }

  void _initLoginWebView() {
    if (!VideoPlayerSession.canUseNativeWebView) return;
    try {
      final startUrl = _site == 'bilibili'
          ? _biliLoginUrl
          : (_detectedSignedIn ? _ytAccountHomeUrl : _ytLoginUrl);

      final ctrl = createInlineMediaWebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setUserAgent(_kMobileSafariUserAgent)
        ..setNavigationDelegate(
          NavigationDelegate(
            onNavigationRequest: (req) {
              final lower = req.url.toLowerCase();
              if (lower.startsWith('vnd.youtube:') ||
                  lower.startsWith('youtube:') ||
                  lower.startsWith('bilibili:') ||
                  lower.startsWith('intent:')) {
                return NavigationDecision.prevent;
              }
              return NavigationDecision.navigate;
            },
            onPageStarted: (_) => _injectAuthScrollEnhancer(),
            onPageFinished: (url) async {
              if (!mounted) return;
              setState(() => _currentUrl = url);
              await _injectAuthScrollEnhancer();
              await _probeAuthStatus();
            },
          ),
        )
        ..loadRequest(Uri.parse(startUrl));

      _authCtrl = ctrl;
    } catch (_) {
      _authCtrl = null;
    }
  }

  /// Ensures compact bottom-sheet viewports (such as folded `iPhone duo` 466x678)
  /// can smoothly scroll all the way down to Google's "继续 / 尝试其他方式" buttons,
  /// and makes Google's floating blue downward-arrow button reliably scroll to the action bar!
  Future<void> _injectAuthScrollEnhancer() async {
    final c = _authCtrl;
    if (c == null) return;
    try {
      await c.runJavaScript('''
        (function() {
          if (!document.getElementById('rq-auth-scroll-fix')) {
            var st = document.createElement('style');
            st.id = 'rq-auth-scroll-fix';
            st.textContent = `
              html, body {
                overflow-y: auto !important;
                -webkit-overflow-scrolling: touch !important;
                height: auto !important;
                min-height: 100% !important;
                touch-action: pan-y pan-x !important;
              }
              body {
                padding-bottom: 96px !important;
              }
            `;
            (document.head || document.documentElement).appendChild(st);
          }
          if (!window.__rqDownArrowHooked) {
            window.__rqDownArrowHooked = true;
            document.addEventListener('click', function(ev) {
              var t = ev.target;
              if (!t || !t.closest) return;
              var btn = t.closest('[jsname="B34EJ"], [jscontroller*="scroll"], button, [role="button"]');
              if (!btn) return;
              // Detect Google's circular downward scroll-more indicator (contains an SVG arrow with no text label)
              var txt = (btn.innerText || btn.textContent || '').trim();
              if (txt.length === 0 && btn.querySelector('svg')) {
                var rect = btn.getBoundingClientRect();
                if (rect.width >= 28 && rect.width <= 84 && rect.bottom > window.innerHeight * 0.55) {
                  window.scrollBy({ top: 340, behavior: 'smooth' });
                  var scrollers = document.querySelectorAll('div, c-wiz, main, section');
                  for (var i = 0; i < scrollers.length; i++) {
                    var el = scrollers[i];
                    if (el.scrollHeight > el.clientHeight + 20) {
                      el.scrollBy({ top: 340, behavior: 'smooth' });
                    }
                  }
                }
              }
            }, true);
          }
        })();
      ''');
    } catch (_) {}
  }

  void _switchSite(String nextSite) {
    if (_site == nextSite) return;
    setState(() => _site = nextSite);
    final url = nextSite == 'bilibili' ? _biliLoginUrl : _ytLoginUrl;
    _authCtrl?.loadRequest(Uri.parse(url));
  }

  Future<void> _probeAuthStatus() async {
    final c = _authCtrl;
    if (c == null) return;
    try {
      final res = await c.runJavaScriptReturningResult('''
        (function() {
          var loggedIn = Boolean(
            (window.ytcfg && window.ytcfg.get && window.ytcfg.get('LOGGED_IN')) ||
            document.cookie.indexOf('SAPISID=') !== -1 ||
            document.cookie.indexOf('SESSDATA=') !== -1
          );
          return JSON.stringify({ loggedIn: loggedIn, cookie: document.cookie || '' });
        })()
      ''');
      var raw = res.toString().trim();
      if (raw.startsWith('"') && raw.endsWith('"')) {
        raw = jsonDecode(raw).toString();
      }
      final parsed = jsonDecode(raw) as Map<String, dynamic>;
      final signedIn = parsed['loggedIn'] == true;
      final cookieStr = (parsed['cookie'] ?? '').toString().trim();
      if (signedIn && mounted) {
        setState(() => _detectedSignedIn = true);
        ref.read(youtubeAccountSignedInProvider.notifier).state = true;
        final key =
            _site == 'bilibili' ? 'bilibili_cookie' : 'youtube_cookie';
        await ref.read(settingsProvider.notifier).updateMap({
          key: cookieStr.isNotEmpty ? cookieStr : 'session_active=1',
        });
      }
    } catch (_) {}
  }

  Future<void> _finishAndReloadPlayer() async {
    await _probeAuthStatus();
    await VideoPlayerCoordinator.instance.reloadActivePlayer();
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _signOutAllCookies() async {
    try {
      await WebViewCookieManager().clearCookies();
    } catch (_) {}
    ref.read(youtubeAccountSignedInProvider.notifier).state = false;
    await ref.read(settingsProvider.notifier).updateMap({
      'youtube_cookie': '',
      'bilibili_cookie': '',
    });
    if (!mounted) return;
    setState(() => _detectedSignedIn = false);
    _authCtrl?.loadRequest(
      Uri.parse(_site == 'bilibili' ? _biliLoginUrl : _ytLoginUrl),
    );
    await VideoPlayerCoordinator.instance.reloadActivePlayer();
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
    final screenSize = MediaQuery.sizeOf(context);
    final isCompactSheet = screenSize.height < 760 || screenSize.width < 520;
    final h = screenSize.height * (isCompactSheet ? 0.92 : 0.88);
    final bottomKeyboard = MediaQuery.viewInsetsOf(context).bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomKeyboard),
      child: Container(
        height: h,
        decoration: BoxDecoration(
          color: palette.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
          border: Border.all(color: palette.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Slim Single-Row Top Header Bar (never wraps onto 2 tall rows on folded outer screen!)
            Container(
              height: 48,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: palette.surfaceElevated,
                border: Border(bottom: BorderSide(color: palette.border)),
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(2.5),
                    decoration: BoxDecoration(
                      color: palette.surface,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: palette.border),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _buildSitePill(
                          label: isCompactSheet ? 'YouTube' : 'YouTube 会员',
                          selected: _site == 'youtube',
                          palette: palette,
                          onTap: () => _switchSite('youtube'),
                        ),
                        _buildSitePill(
                          label: '哔哩哔哩',
                          selected: _site == 'bilibili',
                          palette: palette,
                          onTap: () => _switchSite('bilibili'),
                        ),
                      ],
                    ),
                  ),
                  if (_detectedSignedIn && !isCompactSheet) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: const Color(0xFF16A34A).withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: const Text(
                        '✓ 已登录',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF16A34A),
                        ),
                      ),
                    ),
                  ],
                  const Spacer(),
                  if (_detectedSignedIn || _currentUrl.contains('youtube.com'))
                    IconButton(
                      tooltip: '重新打开登录入口 / 切换账号',
                      visualDensity: VisualDensity.compact,
                      onPressed: () =>
                          _authCtrl?.loadRequest(Uri.parse(_ytLoginUrl)),
                      icon: Icon(LucideIcons.userRoundPlus,
                          size: 15, color: palette.textSecondary),
                    ),
                  IconButton(
                    tooltip: '退出并清除登录态',
                    visualDensity: VisualDensity.compact,
                    onPressed: _signOutAllCookies,
                    icon: Icon(LucideIcons.logOut,
                        size: 15, color: palette.textMuted),
                  ),
                  const SizedBox(width: 2),
                  ShadButton(
                    size: ShadButtonSize.sm,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    onPressed: _finishAndReloadPlayer,
                    child: Text(isCompactSheet ? '完成' : '完成并应用'),
                  ),
                  const SizedBox(width: 2),
                  IconButton(
                    tooltip: '关闭弹窗',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icon(LucideIcons.x,
                        size: 16, color: palette.textSecondary),
                  ),
                ],
              ),
            ),

            // Helper Note (shown only on tall screens so folded 466x678 screen gets 100% viewport height for Google buttons!)
            if (!isCompactSheet)
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
                color: palette.background,
                child: Text(
                  _site == 'youtube'
                      ? '在下方直接登录您的 Google / YouTube Premium 账号，登录态将持久保存在本地安全沙盒，视频文章自动享受无广告与高码率播放。'
                      : '在下方登录哔哩哔哩账号后点击右上角「完成并应用」，即可开启高画质免弹窗播放。',
                  style: TextStyle(fontSize: 11.5, color: palette.textSecondary),
                ),
              ),

            // Interactive First-Party Login WebView with EagerGestureRecognizer (100% native touch scrolling & tap response!)
            Expanded(
              child: _authCtrl != null
                  ? WebViewWidget(
                      controller: _authCtrl!,
                      gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
                        Factory<EagerGestureRecognizer>(
                          () => EagerGestureRecognizer(),
                        ),
                      },
                    )
                  : Center(
                      child: Text(
                        '当前桌面端暂未挂载内嵌 WebView，请在移动端或 macOS 端登录。',
                        style: TextStyle(color: palette.textMuted),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSitePill({
    required String label,
    required bool selected,
    required ReaderPalette palette,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? palette.accent : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: selected ? palette.onAccent : palette.textSecondary,
          ),
        ),
      ),
    );
  }
}
