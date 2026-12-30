import 'dart:async';
import 'dart:io';

import 'package:audio_session/audio_session.dart' as audio_sess;
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:readerq_ffi/readerq_ffi.dart';

import '../models/reader_models.dart';

class TtsVoicePreset {
  final String id;
  final String provider; // edge | openai_tts | doubao_tts | zonos_local | system_offline
  final String name;
  final String subtitle;
  final String badge;

  const TtsVoicePreset({
    required this.id,
    required this.provider,
    required this.name,
    required this.subtitle,
    required this.badge,
  });
}

class TtsVoiceCatalog {
  static const List<TtsVoicePreset> edgeVoices = [
    TtsVoicePreset(
      id: 'zh-CN-XiaoxiaoNeural',
      provider: 'edge',
      name: '晓晓 · 温暖知性女声',
      subtitle: '旗舰多情感播音女声，中英混读自然流畅',
      badge: '推荐',
    ),
    TtsVoicePreset(
      id: 'zh-CN-YunxiNeural',
      provider: 'edge',
      name: '云希 · 清朗阳光男声',
      subtitle: '富有叙事呼吸感，适合科技与人物长文',
      badge: '热门',
    ),
    TtsVoicePreset(
      id: 'zh-CN-YunjianNeural',
      provider: 'edge',
      name: '云健 · 沉稳磁性男声',
      subtitle: '浑厚播音腔，适合深度商业与硬核评论',
      badge: '播音',
    ),
    TtsVoicePreset(
      id: 'zh-CN-XiaoyiNeural',
      provider: 'edge',
      name: '晓伊 · 灵动亲切女声',
      subtitle: '轻快自然，适合随笔与产品洞察文章',
      badge: '轻快',
    ),
    TtsVoicePreset(
      id: 'en-US-AvaMultilingualNeural',
      provider: 'edge',
      name: 'Ava · 国际多语种女声',
      subtitle: '英文原刊与重度中英混排技术文章首选',
      badge: '双语',
    ),
    TtsVoicePreset(
      id: 'en-US-AndrewMultilingualNeural',
      provider: 'edge',
      name: 'Andrew · 国际多语种男声',
      subtitle: '温润美式播客质感，支持多语种无缝切换',
      badge: '双语',
    ),
  ];

  static const List<TtsVoicePreset> openaiVoices = [
    TtsVoicePreset(
      id: 'nova',
      provider: 'openai_tts',
      name: 'Nova · 自然柔和女声',
      subtitle: 'OpenAI 超拟人清晰女声',
      badge: 'OpenAI',
    ),
    TtsVoicePreset(
      id: 'coral',
      provider: 'openai_tts',
      name: 'Coral · 表现力播客女声',
      subtitle: 'gpt-4o-mini-tts 新一代情感音色',
      badge: 'OpenAI',
    ),
    TtsVoicePreset(
      id: 'alloy',
      provider: 'openai_tts',
      name: 'Alloy · 中性平衡播音',
      subtitle: '通用稳健中英双语声线',
      badge: 'OpenAI',
    ),
    TtsVoicePreset(
      id: 'onyx',
      provider: 'openai_tts',
      name: 'Onyx · 醇厚低沉男声',
      subtitle: '深沉纪录片旁白质感',
      badge: 'OpenAI',
    ),
    TtsVoicePreset(
      id: 'FunAudioLLM/CosyVoice2-0.5B:claire',
      provider: 'openai_tts',
      name: 'Claire · 温柔女声 (CosyVoice2)',
      subtitle: '硅基流动 SiliconFlow 预置超拟人女声',
      badge: '硅基流动',
    ),
    TtsVoicePreset(
      id: 'FunAudioLLM/CosyVoice2-0.5B:alex',
      provider: 'openai_tts',
      name: 'Alex · 沉稳男声 (CosyVoice2)',
      subtitle: '硅基流动 SiliconFlow 预置超拟人男声',
      badge: '硅基流动',
    ),
  ];

  static const List<TtsVoicePreset> doubaoVoices = [
    TtsVoicePreset(
      id: 'zh_female_vv_uranus_bigtts',
      provider: 'doubao_tts',
      name: 'Vivi · 超拟人双语女声',
      subtitle: '豆包 Seed-TTS 2.0 旗舰中英自然声线',
      badge: '豆包 2.0',
    ),
    TtsVoicePreset(
      id: 'zh_female_cancan_mars_bigtts',
      provider: 'doubao_tts',
      name: '灿灿 · 灵动情感女声',
      subtitle: '字节豆包经典超拟人抑扬顿挫女声',
      badge: '豆包大模型',
    ),
    TtsVoicePreset(
      id: 'zh_female_shuangkuaisisi_moon_bigtts',
      provider: 'doubao_tts',
      name: '爽快思思 · 播客主理人女声',
      subtitle: '口语节奏极自然，中英混读流畅',
      badge: '播客',
    ),
    TtsVoicePreset(
      id: 'zh_male_M392_conversation_wvae_bigtts',
      provider: 'doubao_tts',
      name: '醇厚男声 · 深度长文主讲',
      subtitle: '沉稳松弛对谈风，久听不累',
      badge: '男声',
    ),
    TtsVoicePreset(
      id: 'BV700_V2_streaming',
      provider: 'doubao_tts',
      name: '灿灿 V1 · 标准版多情感',
      subtitle: '兼容 volcano_tts V1 集群音色编码',
      badge: 'V1 兼容',
    ),
  ];

  static bool get isZonosSupportedPlatform =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  static const List<TtsVoicePreset> zonosVoices = [
    TtsVoicePreset(
      id: 'Meilin_zh-energetic_F_1',
      provider: 'zonos_local',
      name: '美琳 · 中文自然女声',
      subtitle: '明朗自然普通话女声，离线中英混读首选',
      badge: '中文推荐',
    ),
    TtsVoicePreset(
      id: 'Haoran_zh-energetic_M_1',
      provider: 'zonos_local',
      name: '浩然 · 中文清朗男声',
      subtitle: '清亮叙事男声，适合科技与商业精读',
      badge: '中文男声',
    ),
    TtsVoicePreset(
      id: 'Savannah_en-American_F_1',
      provider: 'zonos_local',
      name: 'Savannah · 美式自然女声',
      subtitle: '标准美式播客质感，英文原刊首选',
      badge: '英文推荐',
    ),
    TtsVoicePreset(
      id: 'Wyatt_en-American_M_1',
      provider: 'zonos_local',
      name: 'Wyatt · 美式醇厚男声',
      subtitle: '沉稳松弛美式男声，久听不累',
      badge: '英文男声',
    ),
    TtsVoicePreset(
      id: 'Imogen_en-British_F_1',
      provider: 'zonos_local',
      name: 'Imogen · 英伦知性女声',
      subtitle: '温雅英式发音，适合随笔与文化评论',
      badge: '英伦女声',
    ),
    TtsVoicePreset(
      id: 'Rupert_en-British_M_1',
      provider: 'zonos_local',
      name: 'Rupert · 英伦绅士男声',
      subtitle: '醇正英音叙事，富有书评层次感',
      badge: '英伦男声',
    ),
    TtsVoicePreset(
      id: 'Thaddeus_en-announcervoice_M_1',
      provider: 'zonos_local',
      name: 'Thaddeus · 磁性播音男声',
      subtitle: '浑厚电台旁白声线，适合深度长文',
      badge: '播音',
    ),
    TtsVoicePreset(
      id: 'Willow_en-asrm_F_1',
      provider: 'zonos_local',
      name: 'Willow · 轻柔叙事女声',
      subtitle: '安静舒缓声线，适合夜间沉浸伴读',
      badge: '轻柔',
    ),
  ];

  static List<TtsVoicePreset> presetsForProvider(String provider) {
    return switch (provider) {
      'openai_tts' || 'openai' => openaiVoices,
      'doubao_tts' => doubaoVoices,
      'zonos_local' => zonosVoices,
      'edge' => edgeVoices,
      _ => const [],
    };
  }

  static String defaultVoiceForProvider(String provider) {
    return switch (provider) {
      'openai_tts' || 'openai' => 'nova',
      'doubao_tts' => 'zh_female_vv_uranus_bigtts',
      'zonos_local' => 'Meilin_zh-energetic_F_1',
      'system_offline' || 'system' => 'system_enhanced',
      _ => 'zh-CN-XiaoxiaoNeural',
    };
  }

  static String providerShortLabel(String provider) {
    return switch (provider) {
      'openai_tts' || 'openai' => 'AI 语音',
      'doubao_tts' => '豆包语音',
      'zonos_local' => '本地真人',
      'system_offline' || 'system' => '离线高阶',
      _ => 'Edge 真人',
    };
  }

  static String displayVoiceName(String provider, String voiceId) {
    if (provider == 'system_offline' || provider == 'system') {
      return '系统高阶语音';
    }
    for (final list in [edgeVoices, openaiVoices, doubaoVoices, zonosVoices]) {
      for (final p in list) {
        if (p.id == voiceId) {
          return p.name.split(' · ').first;
        }
      }
    }
    if (voiceId.contains(':')) {
      return voiceId.split(':').last;
    }
    return voiceId
        .replaceAll('zh-CN-', '')
        .replaceAll('en-US-', '')
        .replaceAll('Neural', '');
  }
}

/// Smart Narrator Text Sanitizer:
/// - Keeps whole natural paragraphs (~160..380 chars) intact so neural TTS models preserve
///   human-like sentence-to-sentence prosody, pitch contour, and breathing!
/// - Automatically skips `code_block`, `math_block`, `divider`, and `image` blocks.
/// - Strips Markdown image/link URLs, bare `https://...` links, and raw LaTeX commands.
class TtsSmartNarratorSanitizer {
  static final RegExp _mdImgRe = RegExp(r'!\[[^\]]*\]\([^)]+\)');
  static final RegExp _mdLinkRe = RegExp(r'\[([^\]]+)\]\([^)]+\)');
  static final RegExp _bareUrlRe = RegExp(r'https?://\S+');
  static final RegExp _displayLatexRe = RegExp(r'\$\$[\s\S]*?\$\$');
  static final RegExp _inlineLatexCmdRe = RegExp(r'\\[a-zA-Z]+(\{[^}]*\})?');
  static final RegExp _markdownDecorRe = RegExp(r'[*_`~#>{}|]{2,}');
  static final RegExp _multiWsRe = RegExp(r'\s+');
  static final RegExp _sentenceBoundaryRe = RegExp(r'(?<=[。！？!?；;\n])\s*');

  static const int maxUtteranceChars = 380;

  static String cleanBlockForNarration(ArticleBlockModel b) {
    if (b.kind == 'code_block' ||
        b.kind == 'math_block' ||
        b.kind == 'divider' ||
        b.kind == 'image' ||
        b.kind == 'work_insight' ||
        b.kind == 'resonance') {
      return '';
    }

    String raw = b.text;
    if (raw.trim().isEmpty && b.kind == 'table') {
      final parts = <String>[
        if (b.headers.isNotEmpty) b.headers.join('，'),
        ...b.rows.map((r) => r.join('，')),
      ];
      raw = parts.join('。');
    }
    if (raw.trim().isEmpty) return '';

    var s = raw
        .replaceAll(_mdImgRe, ' ')
        .replaceAllMapped(_mdLinkRe, (m) => m.group(1) ?? '')
        .replaceAll(_bareUrlRe, ' ')
        .replaceAll(_displayLatexRe, ' ')
        .replaceAll(_inlineLatexCmdRe, ' ')
        .replaceAll(_markdownDecorRe, ' ')
        .replaceAll('`', '')
        .replaceAll('\u3000', ' ')
        .replaceAll(_multiWsRe, ' ')
        .trim();

    if (s.length < 2) return '';

    if (b.kind == 'heading') {
      final lastCh = s[s.length - 1];
      if (!'。！？!?：:；;'.contains(lastCh)) {
        s = '$s。';
      }
    }
    return s;
  }

  static List<({int blockIdx, String utterance})> buildNaturalQueue(
    List<ArticleBlockModel> blocks,
  ) {
    final out = <({int blockIdx, String utterance})>[];

    for (var i = 0; i < blocks.length; i++) {
      final cleaned = cleanBlockForNarration(blocks[i]);
      if (cleaned.isEmpty) continue;

      if (cleaned.length <= maxUtteranceChars) {
        out.add((blockIdx: i, utterance: cleaned));
        continue;
      }

      // Only split ultra-long paragraphs along natural sentence punctuation while grouping up to ~340 chars
      final sentences = cleaned.split(_sentenceBoundaryRe);
      final buf = StringBuffer();
      for (final part in sentences) {
        final t = part.trim();
        if (t.isEmpty) continue;
        if (buf.isNotEmpty && buf.length + t.length > 340) {
          out.add((blockIdx: i, utterance: buf.toString().trim()));
          buf.clear();
        }
        if (t.length > maxUtteranceChars) {
          // Hard slice if a single run-on sentence has zero punctuation
          var offset = 0;
          while (offset < t.length) {
            final end = (offset + 320).clamp(0, t.length);
            out.add((blockIdx: i, utterance: t.substring(offset, end).trim()));
            offset = end;
          }
        } else {
          if (buf.isNotEmpty) buf.write(' ');
          buf.write(t);
        }
      }
      if (buf.isNotEmpty) {
        out.add((blockIdx: i, utterance: buf.toString().trim()));
      }
    }
    return out;
  }
}

class TtsQueueEntry {
  final String id;
  final String title;
  final String author;
  final String siteName;
  final bool hasBlog;
  final double readingProgress;
  final String imageUrl;
  final String sourceUrl;
  final String preferredSourceMode; // 'smart' | 'blog' | 'reader'

  const TtsQueueEntry({
    required this.id,
    required this.title,
    this.author = '',
    this.siteName = '',
    this.hasBlog = false,
    this.readingProgress = 0.0,
    this.imageUrl = '',
    this.sourceUrl = '',
    this.preferredSourceMode = 'smart',
  });

  factory TtsQueueEntry.fromMap(
    Map<dynamic, dynamic> map, {
    String preferredSourceMode = 'smart',
  }) {
    return TtsQueueEntry(
      id: (map['id'] ?? '').toString(),
      title: (map['title'] ?? '').toString(),
      author: (map['author'] ?? '').toString(),
      siteName: (map['site_name'] ?? '').toString(),
      hasBlog: map['has_blog'] == true || map['has_blog'] == 1,
      readingProgress: (map['reading_progress'] as num?)?.toDouble() ?? 0.0,
      imageUrl: (map['image_url'] ?? '').toString(),
      sourceUrl: (map['source_url'] ?? '').toString(),
      preferredSourceMode: preferredSourceMode,
    );
  }

  TtsQueueEntry copyWith({double? readingProgress}) {
    return TtsQueueEntry(
      id: id,
      title: title,
      author: author,
      siteName: siteName,
      hasBlog: hasBlog,
      readingProgress: readingProgress ?? this.readingProgress,
      imageUrl: imageUrl,
      sourceUrl: sourceUrl,
      preferredSourceMode: preferredSourceMode,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'title': title,
      'author': author,
      'site_name': siteName,
      'has_blog': hasBlog,
      'reading_progress': readingProgress,
      'image_url': imageUrl,
      'source_url': sourceUrl,
      'preferred_source_mode': preferredSourceMode,
    };
  }
}

class TtsPlaybackState {
  final String? documentId;
  final String? documentTitle;
  final String? documentAuthor;
  final String sourceMode; // 'reader' | 'blog'
  final bool isPlaying;
  final bool isPaused;
  final bool isBuffering;
  final int currentBlockIndex;
  final int totalBlocks;
  final double speed;
  final String activeProvider;
  final String activeVoice;
  final bool usingOfflineFallback;
  final bool canToggleSourceMode;
  final int queueIndex;
  final int queueLength;

  const TtsPlaybackState({
    this.documentId,
    this.documentTitle,
    this.documentAuthor,
    this.sourceMode = 'reader',
    this.isPlaying = false,
    this.isPaused = false,
    this.isBuffering = false,
    this.currentBlockIndex = 0,
    this.totalBlocks = 0,
    this.speed = 1.0,
    this.activeProvider = 'edge',
    this.activeVoice = 'zh-CN-XiaoxiaoNeural',
    this.usingOfflineFallback = false,
    this.canToggleSourceMode = false,
    this.queueIndex = -1,
    this.queueLength = 0,
  });

  bool get isActive => isPlaying || isPaused || isBuffering;

  bool get hasNextInQueue => queueIndex >= 0 && queueIndex + 1 < queueLength;

  bool get hasPreviousInQueue => queueIndex > 0;

  String get voiceBadgeText =>
      TtsVoiceCatalog.displayVoiceName(activeProvider, activeVoice);

  TtsPlaybackState copyWith({
    String? documentId,
    String? documentTitle,
    String? documentAuthor,
    String? sourceMode,
    bool? isPlaying,
    bool? isPaused,
    bool? isBuffering,
    int? currentBlockIndex,
    int? totalBlocks,
    double? speed,
    String? activeProvider,
    String? activeVoice,
    bool? usingOfflineFallback,
    bool? canToggleSourceMode,
    int? queueIndex,
    int? queueLength,
  }) {
    return TtsPlaybackState(
      documentId: documentId ?? this.documentId,
      documentTitle: documentTitle ?? this.documentTitle,
      documentAuthor: documentAuthor ?? this.documentAuthor,
      sourceMode: sourceMode ?? this.sourceMode,
      isPlaying: isPlaying ?? this.isPlaying,
      isPaused: isPaused ?? this.isPaused,
      isBuffering: isBuffering ?? this.isBuffering,
      currentBlockIndex: currentBlockIndex ?? this.currentBlockIndex,
      totalBlocks: totalBlocks ?? this.totalBlocks,
      speed: speed ?? this.speed,
      activeProvider: activeProvider ?? this.activeProvider,
      activeVoice: activeVoice ?? this.activeVoice,
      usingOfflineFallback: usingOfflineFallback ?? this.usingOfflineFallback,
      canToggleSourceMode: canToggleSourceMode ?? this.canToggleSourceMode,
      queueIndex: queueIndex ?? this.queueIndex,
      queueLength: queueLength ?? this.queueLength,
    );
  }
}

typedef _SynthesizedChunkAudio = ({
  String audioPath,
  String provider,
  String voice,
  bool fallbackUsed,
});

/// 3-Tier Human-Like Neural Audiobook Controller:
/// - Tier 1: Microsoft Edge Neural TTS (`zh-CN-XiaoxiaoNeural` / `YunxiNeural`, free out-of-the-box in China)
/// - Tier 2: Custom Cloud LLM Speech (`OpenAI /v1/audio/speech` compatible + `火山引擎·豆包超拟人语音`)
/// - Tier 3: Automatic offline fallback to enhanced system voices (`Premium` / `Enhanced` Siri voices)
/// - 2-Paragraph Lookahead Prefetching + 256MB Rust LRU Disk Cache for 0ms gapless paragraph transitions
/// - Native iOS/macOS `MPNowPlayingInfoCenter` & `MPRemoteCommandCenter` (Lock Screen, Dynamic Island & AirPods)
class TtsAudiobookController extends ValueNotifier<TtsPlaybackState> {
  final Future<void> Function(Map<String, String> updates)? onPersistSettings;
  final Future<void> Function(String docId, double progress)?
      onPersistReadingProgress;
  final Future<DocumentFull?> Function(String docId)? onLoadDocumentById;

  TtsAudiobookController({
    this.onPersistSettings,
    this.onPersistReadingProgress,
    this.onLoadDocumentById,
  }) : super(const TtsPlaybackState());

  static const MethodChannel _nowPlayingChannel =
      MethodChannel('ai.qiuyang.readerq/now_playing');
  static const List<double> _speedCycleSteps = [
    1.0,
    1.25,
    1.5,
    1.75,
    2.0,
    0.75,
  ];

  AudioPlayer? _audioPlayer;
  AudioPlayer? _previewPlayer;
  StreamSubscription<void>? _playerCompleteSub;
  final FlutterTts _fallbackTts = FlutterTts();

  bool _initialized = false;
  bool _disposed = false;
  int _utteranceEpoch = 0;
  Map<String, String>? _bestSystemZhVoice;
  Map<String, String>? _bestSystemEnVoice;

  String _configuredProvider = 'edge';
  String _configuredVoice = 'zh-CN-XiaoxiaoNeural';
  String _configuredZonosVoice = 'Meilin_zh-energetic_F_1';
  String _configuredWallpaperId = 'vermeer_pearl';
  int? _deviceMemoryMb;

  String? _activeDocCoverUrl;
  String? _activeDocSourceUrl;
  bool _nativePlayerPausedMidChunk = false;

  DocumentFull? _activeDoc;
  List<TtsQueueEntry> _playlistQueue = const [];
  int _playlistIndex = -1;
  bool _autoAdvanceQueue = false;
  bool _persistProgress = true;
  String? _lastReportedDocId;
  double _lastReportedProgress = -1.0;

  List<TtsQueueEntry> get playlistQueue => List.unmodifiable(_playlistQueue);
  int get playlistIndex => _playlistIndex;
  List<TtsQueueEntry> get upNextQueue =>
      (_playlistIndex >= 0 && _playlistIndex + 1 < _playlistQueue.length)
          ? List.unmodifiable(_playlistQueue.sublist(_playlistIndex + 1))
          : const [];

  List<({int blockIdx, String utterance})> _queue = const [];
  List<double> _chunkEstSecs = const [];
  List<double> _chunkStartSecs = const [];
  double _totalArticleDurationSec = 60.0;
  int _queueCursor = 0;

  final Map<int, Future<_SynthesizedChunkAudio?>> _prefetchTasks = {};
  final List<void Function()> _inFlightCancelFns = [];

  bool get _isFlutterTestEnv =>
      !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');

  bool get _isApplePlatform =>
      !kIsWeb && (Platform.isIOS || Platform.isMacOS);

  bool get _usesNativeNowPlayingBridge =>
      !kIsWeb && (Platform.isIOS || Platform.isMacOS || Platform.isAndroid);

  void syncSettings(AppSettings settings) {
    final rawProv = settings.ttsProvider.trim().isEmpty
        ? 'edge'
        : settings.ttsProvider.trim();
    // Gracefully run Edge on desktop terminals if iCloud synced `zonos_local` from mobile,
    // without overwriting the user's persisted mobile preference.
    final nextProv =
        (rawProv == 'zonos_local' && !TtsVoiceCatalog.isZonosSupportedPlatform)
            ? 'edge'
            : rawProv;
    final zonosVoice = settings.ttsZonosVoice.trim().isEmpty
        ? 'Meilin_zh-energetic_F_1'
        : settings.ttsZonosVoice.trim();
    final nextVoice = nextProv == 'zonos_local'
        ? zonosVoice
        : (settings.ttsVoice.trim().isEmpty ||
                rawProv == 'zonos_local' && nextProv != 'zonos_local'
            ? TtsVoiceCatalog.defaultVoiceForProvider(nextProv)
            : settings.ttsVoice.trim());
    final changedVoiceOrProv =
        nextProv != _configuredProvider || nextVoice != _configuredVoice;

    _configuredProvider = nextProv;
    _configuredVoice = nextVoice;
    _configuredZonosVoice = zonosVoice;
    _configuredWallpaperId = settings.wallpaperId.trim().isEmpty
        ? 'vermeer_pearl'
        : settings.wallpaperId.trim();

    if (!value.isActive) {
      value = value.copyWith(
        speed: settings.ttsSpeed,
        activeProvider: nextProv,
        activeVoice: nextVoice,
      );
    } else if (changedVoiceOrProv) {
      // Clear prefetched chunks from previous voice and hot-swap on next / current paragraph!
      _cancelPrefetchQueue();
      value = value.copyWith(
        activeProvider: nextProv,
        activeVoice: nextVoice,
      );
      if (value.isPlaying) {
        unawaited(_restartCurrentWithNewVoice());
      }
    }
  }

  Future<void> _restartCurrentWithNewVoice() async {
    _utteranceEpoch++;
    await _stopEnginesOnly();
    await _speakCurrent();
  }

  Future<void> switchVoiceAndProvider({
    required String provider,
    required String voice,
  }) async {
    _configuredProvider = provider;
    _configuredVoice = voice;
    if (provider == 'zonos_local') {
      _configuredZonosVoice = voice;
    }
    _cancelPrefetchQueue();

    value = value.copyWith(
      activeProvider: provider,
      activeVoice: voice,
      usingOfflineFallback: provider == 'system_offline' || provider == 'system',
    );

    unawaited(
      onPersistSettings?.call({
        'tts_provider': provider,
        if (provider == 'zonos_local') 'tts_zonos_voice': voice else 'tts_voice': voice,
      }),
    );

    if (value.isActive && value.isPlaying) {
      _utteranceEpoch++;
      await _stopEnginesOnly();
      await _speakCurrent();
    }
  }

  Future<void> _ensureInit() async {
    if (_initialized) return;
    _initialized = true;

    if (_isFlutterTestEnv) return;

    if (_usesNativeNowPlayingBridge) {
      _nowPlayingChannel.setMethodCallHandler((call) async {
        if (call.method == 'onChunkComplete') {
          final expectedEpoch = _utteranceEpoch;
          Future.microtask(() {
            if (_disposed ||
                expectedEpoch != _utteranceEpoch ||
                !value.isPlaying) {
              return;
            }
            _nativePlayerPausedMidChunk = false;
            _advanceNext();
          });
          return null;
        }
        if (call.method == 'onRemoteCommand') {
          final args = call.arguments;
          final action = (args is Map) ? args['action']?.toString() : null;
          switch (action) {
            case 'play':
              if (value.isPaused) await togglePauseResume();
              break;
            case 'pause':
              if (value.isPlaying || value.isBuffering) {
                await togglePauseResume();
              }
              break;
            case 'toggle':
              await togglePauseResume();
              break;
            case 'next':
              await skipDelta(1);
              break;
            case 'previous':
              await skipDelta(-1);
              break;
            case 'seekPosition':
              final pos = (args is Map)
                  ? (args['positionSeconds'] as num?)?.toDouble()
                  : null;
              if (pos != null) {
                await seekToArticleSecond(pos);
              }
              break;
            case 'setRate':
              final rate = (args is Map)
                  ? (args['rate'] as num?)?.toDouble()
                  : null;
              if (rate != null) {
                await setSpeed(rate);
              }
              break;
            case 'cycleSpeed':
              await cycleSpeed();
              break;
            case 'nextArticle':
              await playNextInQueue();
              break;
            case 'toggleSourceMode':
              await toggleSourceMode();
              break;
          }
          return null;
        }
        if (call.method == 'onMemoryWarning') {
          if (ReaderQCoreBridge.instance.isInitialized) {
            unawaited(
              ReaderQCoreBridge.instance
                  .call('unload_local_tts_model')
                  .catchError((_) => null),
            );
          }
          return null;
        }
        return null;
      });
      if (_isApplePlatform) {
        unawaited(
          _nowPlayingChannel
              .invokeMethod<int>('getDeviceMemoryMb')
              .then((mb) {
                if (mb != null && mb > 0) _deviceMemoryMb = mb;
              })
              .catchError((_) => null),
        );
      }
    } else {
      // Windows & Linux audio focus + `audioplayers` playback
      try {
        final session = await audio_sess.AudioSession.instance;
        await session.configure(
          const audio_sess.AudioSessionConfiguration(
            androidAudioAttributes: audio_sess.AndroidAudioAttributes(
              contentType: audio_sess.AndroidAudioContentType.speech,
              usage: audio_sess.AndroidAudioUsage.media,
            ),
            androidAudioFocusGainType: audio_sess.AndroidAudioFocusGainType.gain,
            androidWillPauseWhenDucked: true,
          ),
        );
      } catch (_) {}

      try {
        final player = AudioPlayer();
        await player.setReleaseMode(ReleaseMode.stop);
        _playerCompleteSub = player.onPlayerComplete.listen((_) {
          final expectedEpoch = _utteranceEpoch;
          Future.microtask(() {
            if (_disposed ||
                expectedEpoch != _utteranceEpoch ||
                !value.isPlaying) {
              return;
            }
            _advanceNext();
          });
        });
        _audioPlayer = player;
      } catch (_) {}
    }

    try {
      await _fallbackTts.setSharedInstance(true);
      if (!_usesNativeNowPlayingBridge && !_isApplePlatform && Platform.isIOS) {
        // On Apple platforms `NowPlayingAudioBridge` manages `.playback` + `.longFormAudio` exclusively!
        await _fallbackTts.setIosAudioCategory(
          IosTextToSpeechAudioCategory.playback,
          const [],
          IosTextToSpeechAudioMode.spokenAudio,
        );
      }
      _fallbackTts.setCompletionHandler(() {
        final expectedEpoch = _utteranceEpoch;
        Future.microtask(() {
          if (_disposed ||
              expectedEpoch != _utteranceEpoch ||
              !value.isPlaying) {
            return;
          }
          _advanceNext();
        });
      });
      _fallbackTts.setErrorHandler((_) {
        final expectedEpoch = _utteranceEpoch;
        Future.microtask(() {
          if (_disposed ||
              expectedEpoch != _utteranceEpoch ||
              !value.isPlaying) {
            return;
          }
          _advanceNext();
        });
      });
      unawaited(_discoverPremiumSystemVoices());
    } catch (_) {}
  }

  Future<void> _discoverPremiumSystemVoices() async {
    try {
      final rawVoices = await _fallbackTts.getVoices;
      if (rawVoices is! List) return;

      int scoreVoice(Map<dynamic, dynamic> v, String targetLocalePrefix) {
        final locale = (v['locale'] ?? '').toString().toLowerCase();
        if (!locale.startsWith(targetLocalePrefix)) return -1;
        final name = (v['name'] ?? '').toString().toLowerCase();
        final identifier = (v['identifier'] ?? '').toString().toLowerCase();
        final quality = (v['quality'] ?? '').toString().toLowerCase();
        var score = 10;
        if (locale == 'zh-cn' || locale == 'en-us') score += 15;
        if (quality.contains('premium') || identifier.contains('premium')) {
          score += 100;
        } else if (quality.contains('enhanced') ||
            identifier.contains('enhanced')) {
          score += 75;
        }
        if (identifier.contains('siri') || name.contains('siri')) score += 60;
        if (name.contains('tingting') ||
            name.contains('婷婷') ||
            name.contains('yue') ||
            name.contains('ava') ||
            name.contains('samantha')) {
          score += 20;
        }
        if (identifier.contains('compact') || identifier.contains('super-compact')) {
          score -= 30;
        }
        return score;
      }

      int bestZhScore = -1;
      int bestEnScore = -1;
      for (final item in rawVoices) {
        if (item is! Map) continue;
        final name = (item['name'] ?? '').toString();
        final locale = (item['locale'] ?? '').toString();
        if (name.isEmpty || locale.isEmpty) continue;

        final zhScore = scoreVoice(item, 'zh');
        if (zhScore > bestZhScore) {
          bestZhScore = zhScore;
          _bestSystemZhVoice = {'name': name, 'locale': locale};
        }
        final enScore = scoreVoice(item, 'en');
        if (enScore > bestEnScore) {
          bestEnScore = enScore;
          _bestSystemEnVoice = {'name': name, 'locale': locale};
        }
      }
    } catch (_) {}
  }

  void _cancelPrefetchQueue() {
    _prefetchTasks.clear();
    for (final cancelFn in _inFlightCancelFns) {
      cancelFn();
    }
    _inFlightCancelFns.clear();
  }

  Future<void> _stopEnginesOnly() async {
    _nativePlayerPausedMidChunk = false;
    if (_isFlutterTestEnv) return;
    if (_usesNativeNowPlayingBridge) {
      try {
        await _nowPlayingChannel.invokeMethod('stopPlayback');
      } catch (_) {}
    } else {
      try {
        await _audioPlayer?.stop();
      } catch (_) {}
    }
    try {
      await _fallbackTts.stop();
    } catch (_) {}
  }

  Future<void> _syncNowPlayingCenter() async {
    if (!_usesNativeNowPlayingBridge || _isFlutterTestEnv) return;
    try {
      if (!value.isActive) {
        await _nowPlayingChannel.invokeMethod('clearNowPlaying');
        return;
      }
      final voiceLabel = TtsVoiceCatalog.displayVoiceName(
        value.activeProvider,
        value.activeVoice,
      );
      final cleanAuthor = value.documentAuthor?.trim() ?? '';
      final authorPart = cleanAuthor.isNotEmpty ? '$cleanAuthor · ' : '';
      final safeCursor =
          _queue.isEmpty ? 0 : _queueCursor.clamp(0, _queue.length - 1);
      final chunkStart =
          safeCursor < _chunkStartSecs.length ? _chunkStartSecs[safeCursor] : 0.0;
      final chunkEst =
          safeCursor < _chunkEstSecs.length ? _chunkEstSecs[safeCursor] : 10.0;

      await _nowPlayingChannel.invokeMethod('updateNowPlaying', {
        'docId': value.documentId ?? 'doc',
        'title': value.documentTitle ?? 'ReaderQ 精读朗读',
        'artist': '${authorPart}ReaderQ · $voiceLabel',
        'authorOnly': cleanAuthor.isNotEmpty ? cleanAuthor : 'ReaderQ',
        'album':
            '${value.sourceMode == "blog" ? "AI博客" : "精读"} 段落 ${value.currentBlockIndex + 1} / ${value.totalBlocks}',
        'isPlaying': value.isPlaying,
        'rate': value.speed,
        'totalDurationSec': _totalArticleDurationSec,
        'chunkStartSec': chunkStart,
        'chunkEstSec': chunkEst,
        'coverUrl': _activeDocCoverUrl ?? '',
        'sourceUrl': _activeDocSourceUrl ?? '',
        'wallpaperId': _configuredWallpaperId,
      });
    } catch (_) {}
  }

  Future<_SynthesizedChunkAudio?> _ensureChunkSynthesized(
    int queueIndex, {
    required String provider,
    required String voice,
  }) {
    if (queueIndex < 0 || queueIndex >= _queue.length) {
      return Future.value(null);
    }
    if (provider == 'system_offline' ||
        provider == 'system' ||
        !ReaderQCoreBridge.instance.isInitialized ||
        _isFlutterTestEnv) {
      return Future.value(null);
    }
    final existing = _prefetchTasks[queueIndex];
    if (existing != null) return existing;

    final utterance = _queue[queueIndex].utterance;
    final task = ReaderQCoreBridge.instance.invokeStream(
      'synthesize_tts_chunk',
      {
        'text': utterance,
        'provider': provider,
        'voice': voice,
        'allow_edge_fallback': provider != 'zonos_local',
        if (_deviceMemoryMb != null) 'device_memory_mb': _deviceMemoryMb,
      },
    );
    final cancelFn = task.cancel;
    _inFlightCancelFns.add(cancelFn);

    final fut = task.result.then<_SynthesizedChunkAudio?>((raw) {
      _inFlightCancelFns.remove(cancelFn);
      if (raw is! Map) return null;
      final audioPath = (raw['audio_path'] ?? '').toString();
      if (audioPath.isEmpty) return null;
      return (
        audioPath: audioPath,
        provider: (raw['provider'] ?? provider).toString(),
        voice: (raw['voice'] ?? voice).toString(),
        fallbackUsed: raw['fallback_used'] == true,
      );
    }).catchError((_) {
      _inFlightCancelFns.remove(cancelFn);
      _prefetchTasks.remove(queueIndex);
      return null;
    });

    _prefetchTasks[queueIndex] = fut;
    return fut;
  }

  void _triggerLookaheadPrefetch(int fromIndex) {
    final prov = _configuredProvider;
    final voice = _configuredVoice;
    if (prov == 'system_offline' ||
        prov == 'system' ||
        !ReaderQCoreBridge.instance.isInitialized ||
        _isFlutterTestEnv) {
      return;
    }
    final lookaheadOffsets = prov == 'zonos_local' ? const [1] : const [1, 2];
    for (final delta in lookaheadOffsets) {
      final nextIdx = fromIndex + delta;
      if (nextIdx >= 0 && nextIdx < _queue.length) {
        unawaited(
          _ensureChunkSynthesized(nextIdx, provider: prov, voice: voice),
        );
      }
    }
  }

  void _rebuildTimelineAnchors(List<({int blockIdx, String utterance})> q) {
    final estList = <double>[];
    final startList = <double>[];
    double cumulative = 0.0;
    for (final chunk in q) {
      startList.add(cumulative);
      final est = (chunk.utterance.length / 4.2).clamp(2.2, 120.0);
      estList.add(est);
      cumulative += est;
    }
    _chunkEstSecs = estList;
    _chunkStartSecs = startList;
    _totalArticleDurationSec = cumulative < 5.0 ? 5.0 : cumulative;
  }

  void _reportListeningProgress({bool force = false, bool completed = false}) {
    if (!_persistProgress) return;
    final docId = value.documentId;
    if (docId == null || docId.isEmpty || _queue.isEmpty) return;

    final double progress;
    if (completed) {
      progress = 1.0;
    } else if (_queueCursor <= 0) {
      progress = 0.0;
    } else {
      progress = ((_queueCursor + 1) / _queue.length).clamp(0.0, 0.99);
    }

    if (!force &&
        _lastReportedDocId == docId &&
        (progress - _lastReportedProgress).abs() < 0.03) {
      return;
    }

    _lastReportedDocId = docId;
    _lastReportedProgress = progress;

    if (_playlistIndex >= 0 &&
        _playlistIndex < _playlistQueue.length &&
        _playlistQueue[_playlistIndex].id == docId) {
      final updated = List<TtsQueueEntry>.from(_playlistQueue);
      updated[_playlistIndex] =
          updated[_playlistIndex].copyWith(readingProgress: progress);
      _playlistQueue = updated;
    }

    final cb = onPersistReadingProgress;
    if (cb != null) {
      unawaited(cb(docId, progress).catchError((_) {}));
    }
  }

  Future<void> startDocument(
    DocumentFull doc, {
    int startBlockIndex = 0,
    double? speed,
    String sourceMode = 'reader',
    double? resumeProgress,
    List<TtsQueueEntry>? playlistQueue,
    int? playlistIndex,
    bool autoAdvanceQueue = false,
    bool persistProgress = true,
  }) async {
    await _ensureInit();
    _utteranceEpoch++;
    _cancelPrefetchQueue();
    await _stopEnginesOnly();
    await stopPreview();

    final useBlog = sourceMode == 'blog' && doc.blogBlocks.isNotEmpty;
    final activeBlocks = useBlog ? doc.blogBlocks : doc.blocks;
    final effectiveMode = useBlog ? 'blog' : 'reader';

    final q = TtsSmartNarratorSanitizer.buildNaturalQueue(activeBlocks);
    if (q.isEmpty) return;

    if (playlistQueue != null) {
      _playlistQueue = List<TtsQueueEntry>.from(playlistQueue);
      _playlistIndex = (playlistIndex ??
              _playlistQueue.indexWhere((e) => e.id == doc.meta.id))
          .clamp(-1, _playlistQueue.length - 1);
      _autoAdvanceQueue = autoAdvanceQueue;
    } else if (_playlistQueue.isEmpty ||
        !_playlistQueue.any((e) => e.id == doc.meta.id)) {
      _playlistQueue = const [];
      _playlistIndex = -1;
      _autoAdvanceQueue = false;
    }

    _activeDoc = doc;
    _persistProgress = persistProgress;
    _lastReportedDocId = null;
    _lastReportedProgress = -1.0;

    // Resolve cover image URL: `meta.imageUrl` -> fallback to 1st `http` image block in article!
    String? coverUrl = doc.meta.imageUrl?.trim();
    if (coverUrl == null || !coverUrl.toLowerCase().startsWith('http')) {
      coverUrl = doc.blocks
          .where(
            (b) =>
                b.kind == 'image' &&
                b.src.trim().toLowerCase().startsWith('http'),
          )
          .map((b) => b.src.trim())
          .firstOrNull;
    }
    _activeDocCoverUrl = coverUrl;
    _activeDocSourceUrl = doc.meta.sourceUrl ?? doc.meta.url;

    _rebuildTimelineAnchors(q);

    _queue = q;
    if (startBlockIndex == 0 &&
        resumeProgress != null &&
        resumeProgress > 0.02 &&
        resumeProgress < 0.96 &&
        q.length > 1) {
      _queueCursor =
          (resumeProgress * (q.length - 1)).round().clamp(0, q.length - 1);
    } else {
      _queueCursor = q.indexWhere((e) => e.blockIdx >= startBlockIndex);
      if (_queueCursor < 0) _queueCursor = 0;
    }

    final rate = (speed ?? value.speed).clamp(0.75, 2.0);
    final canToggle = doc.blocks.isNotEmpty && doc.blogBlocks.isNotEmpty;
    value = TtsPlaybackState(
      documentId: doc.meta.id,
      documentTitle: doc.meta.title,
      documentAuthor: doc.meta.author ?? doc.meta.displayDomain,
      sourceMode: effectiveMode,
      isPlaying: true,
      isPaused: false,
      isBuffering: false,
      currentBlockIndex: _queue[_queueCursor].blockIdx,
      totalBlocks: activeBlocks.length,
      speed: rate,
      activeProvider: _configuredProvider,
      activeVoice: _configuredVoice,
      usingOfflineFallback:
          _configuredProvider == 'system_offline' || _configuredProvider == 'system',
      canToggleSourceMode: canToggle,
      queueIndex: _playlistIndex,
      queueLength: _playlistQueue.length,
    );
    await _speakCurrent();
  }

  String _resolveSourceModeForEntry(TtsQueueEntry entry, DocumentFull doc) {
    final hasBlog = doc.blogBlocks.isNotEmpty;
    final hasBody = doc.blocks.isNotEmpty;
    return switch (entry.preferredSourceMode) {
      'blog' => hasBlog ? 'blog' : 'reader',
      'reader' => hasBody ? 'reader' : (hasBlog ? 'blog' : 'reader'),
      _ => hasBlog ? 'blog' : 'reader',
    };
  }

  Future<bool> playFromPlaylist({
    required List<TtsQueueEntry> queue,
    required int index,
    bool autoAdvance = true,
  }) async {
    if (queue.isEmpty || index < 0 || index >= queue.length) return false;
    _playlistQueue = List<TtsQueueEntry>.from(queue);
    _autoAdvanceQueue = autoAdvance;
    return playQueueIndex(index);
  }

  Future<bool> playQueueIndex(
    int index, {
    bool skipForwardOnError = true,
  }) async {
    final loader = onLoadDocumentById;
    if (loader == null || _playlistQueue.isEmpty) return false;
    if (index < 0 || index >= _playlistQueue.length) return false;

    final maxAttempts = skipForwardOnError ? 4 : 1;
    var cursor = index;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      if (cursor < 0 || cursor >= _playlistQueue.length) break;
      final entry = _playlistQueue[cursor];
      try {
        final doc = await loader(entry.id);
        if (doc != null) {
          final mode = _resolveSourceModeForEntry(entry, doc);
          final blocks = mode == 'blog' ? doc.blogBlocks : doc.blocks;
          final queue = TtsSmartNarratorSanitizer.buildNaturalQueue(blocks);
          if (queue.isNotEmpty) {
            final resume = entry.readingProgress > 0.02 &&
                    entry.readingProgress < 0.96
                ? entry.readingProgress
                : (doc.meta.readingProgress > 0.02 &&
                        doc.meta.readingProgress < 0.96
                    ? doc.meta.readingProgress
                    : null);
            await startDocument(
              doc,
              sourceMode: mode,
              resumeProgress: resume,
              playlistQueue: _playlistQueue,
              playlistIndex: cursor,
              autoAdvanceQueue: _autoAdvanceQueue,
            );
            return true;
          }
        }
      } catch (_) {}
      if (!skipForwardOnError) break;
      cursor++;
    }
    return false;
  }

  Future<bool> playNextInQueue() async {
    if (!value.hasNextInQueue) return false;
    _reportListeningProgress(force: true);
    final ok = await playQueueIndex(_playlistIndex + 1);
    if (!ok) {
      await stop();
    }
    return ok;
  }

  Future<bool> playPreviousInQueue() async {
    if (!value.hasPreviousInQueue) return false;
    _reportListeningProgress(force: true);
    return playQueueIndex(_playlistIndex - 1, skipForwardOnError: false);
  }

  Future<bool> toggleSourceMode() async {
    final doc = _activeDoc;
    if (doc == null || !value.canToggleSourceMode || !value.isActive) {
      return false;
    }
    final nextMode = value.sourceMode == 'blog' ? 'reader' : 'blog';
    final nextBlocks = nextMode == 'blog' ? doc.blogBlocks : doc.blocks;
    final nextQueue = TtsSmartNarratorSanitizer.buildNaturalQueue(nextBlocks);
    if (nextQueue.isEmpty) return false;

    final ratio = _queue.length <= 1
        ? 0.0
        : (_queueCursor / (_queue.length - 1)).clamp(0.0, 1.0);
    final wasPaused = value.isPaused;

    _utteranceEpoch++;
    _cancelPrefetchQueue();
    await _stopEnginesOnly();

    _queue = nextQueue;
    _queueCursor =
        (ratio * (nextQueue.length - 1)).round().clamp(0, nextQueue.length - 1);
    _rebuildTimelineAnchors(nextQueue);

    value = value.copyWith(
      sourceMode: nextMode,
      currentBlockIndex: _queue[_queueCursor].blockIdx,
      totalBlocks: nextBlocks.length,
    );

    if (wasPaused) {
      unawaited(_syncNowPlayingCenter());
    } else {
      await _speakCurrent();
    }
    return true;
  }

  Future<double> cycleSpeed() async {
    final cur = value.speed;
    int matchIdx = -1;
    for (var i = 0; i < _speedCycleSteps.length; i++) {
      if ((_speedCycleSteps[i] - cur).abs() < 0.06) {
        matchIdx = i;
        break;
      }
    }
    final next = _speedCycleSteps[(matchIdx + 1) % _speedCycleSteps.length];
    await setSpeed(next);
    return next;
  }

  Future<void> _speakCurrent() async {
    if (_disposed) return;
    if (_queueCursor < 0 || _queueCursor >= _queue.length) {
      await stop();
      return;
    }

    final myEpoch = ++_utteranceEpoch;
    final item = _queue[_queueCursor];
    final targetProv = _configuredProvider;
    final targetVoice = _configuredVoice;

    final wantsCloudNeural = targetProv != 'system_offline' &&
        targetProv != 'system' &&
        ReaderQCoreBridge.instance.isInitialized &&
        !_isFlutterTestEnv;

    value = value.copyWith(
      isPlaying: true,
      isPaused: false,
      isBuffering: wantsCloudNeural,
      currentBlockIndex: item.blockIdx,
      activeProvider: targetProv,
      activeVoice: targetVoice,
    );
    _reportListeningProgress();
    unawaited(_syncNowPlayingCenter());

    if (_isFlutterTestEnv) {
      return;
    }

    // Kick off current + next 2 paragraphs concurrently on Rust Tokio!
    final canPlayNeuralAudio =
        wantsCloudNeural && (_usesNativeNowPlayingBridge || _audioPlayer != null);
    if (canPlayNeuralAudio) {
      final curTask = _ensureChunkSynthesized(
        _queueCursor,
        provider: targetProv,
        voice: targetVoice,
      );
      _triggerLookaheadPrefetch(_queueCursor);

      final synthesized = await curTask;
      if (_disposed || myEpoch != _utteranceEpoch) return;

      if (synthesized != null && File(synthesized.audioPath).existsSync()) {
        final isOfflineLocalTakeover =
            synthesized.provider == 'zonos_local' && synthesized.fallbackUsed;
        value = value.copyWith(
          isPlaying: true,
          isPaused: false,
          isBuffering: false,
          activeProvider: synthesized.provider,
          activeVoice: synthesized.voice,
          usingOfflineFallback: isOfflineLocalTakeover,
        );
        try {
          final clampedRate = value.speed.clamp(0.75, 2.0);
          if (_usesNativeNowPlayingBridge) {
            _nativePlayerPausedMidChunk = false;
            await _syncNowPlayingCenter();
            await _nowPlayingChannel.invokeMethod('playFile', {
              'path': synthesized.audioPath,
              'rate': clampedRate,
            });
          } else {
            await _audioPlayer!.setPlaybackRate(clampedRate);
            await _audioPlayer!.play(DeviceFileSource(synthesized.audioPath));
          }
          return;
        } catch (_) {
          if (_disposed || myEpoch != _utteranceEpoch) return;
        }
      }
    }

    // Seamless offline / network-failure fallback: enhanced system voice!
    if (_disposed || myEpoch != _utteranceEpoch) return;
    value = value.copyWith(
      isPlaying: true,
      isPaused: false,
      isBuffering: false,
      usingOfflineFallback: true,
    );
    unawaited(_syncNowPlayingCenter());
    await _speakWithSystemFallback(item.utterance, myEpoch);
  }

  Future<void> _speakWithSystemFallback(String utterance, int expectedEpoch) async {
    final hasCjk = RegExp(r'[\u4e00-\u9fff]').hasMatch(utterance);
    try {
      if (hasCjk && _bestSystemZhVoice != null) {
        await _fallbackTts.setVoice(_bestSystemZhVoice!);
      } else if (!hasCjk && _bestSystemEnVoice != null) {
        await _fallbackTts.setVoice(_bestSystemEnVoice!);
      } else {
        await _fallbackTts.setLanguage(hasCjk ? 'zh-CN' : 'en-US');
      }
      await _fallbackTts.setSpeechRate((value.speed * 0.5).clamp(0.25, 1.0));
      if (!_disposed && expectedEpoch == _utteranceEpoch) {
        await _fallbackTts.speak(utterance);
      }
    } catch (_) {}
  }

  void _advanceNext() {
    if (_queueCursor + 1 < _queue.length) {
      _queueCursor++;
      unawaited(_speakCurrent());
    } else {
      _reportListeningProgress(force: true, completed: true);
      if (_autoAdvanceQueue && value.hasNextInQueue) {
        unawaited(playNextInQueue());
      } else {
        unawaited(stop());
      }
    }
  }

  Future<void> togglePauseResume() async {
    if (!value.isActive) return;
    if (value.isPlaying || value.isBuffering) {
      _utteranceEpoch++;
      if (!_isFlutterTestEnv) {
        if (!value.usingOfflineFallback) {
          if (_usesNativeNowPlayingBridge) {
            _nativePlayerPausedMidChunk = value.isPlaying;
            try {
              await _nowPlayingChannel.invokeMethod('pausePlayback');
            } catch (_) {}
          } else if (_audioPlayer != null) {
            try {
              await _audioPlayer!.pause();
            } catch (_) {}
          }
        } else {
          try {
            await _fallbackTts.stop();
          } catch (_) {}
        }
      }
      value = value.copyWith(
        isPlaying: false,
        isPaused: true,
        isBuffering: false,
      );
      _reportListeningProgress(force: true);
      unawaited(_syncNowPlayingCenter());
    } else {
      if (!_isFlutterTestEnv && !value.usingOfflineFallback) {
        if (_usesNativeNowPlayingBridge && _nativePlayerPausedMidChunk) {
          try {
            _utteranceEpoch++;
            _nativePlayerPausedMidChunk = false;
            value = value.copyWith(isPlaying: true, isPaused: false);
            await _nowPlayingChannel.invokeMethod('resumePlayback', {
              'rate': value.speed.clamp(0.75, 2.0),
            });
            _triggerLookaheadPrefetch(_queueCursor);
            unawaited(_syncNowPlayingCenter());
            return;
          } catch (_) {}
        } else if (!_usesNativeNowPlayingBridge &&
            _audioPlayer != null &&
            _audioPlayer!.state == PlayerState.paused) {
          try {
            _utteranceEpoch++;
            value = value.copyWith(isPlaying: true, isPaused: false);
            await _audioPlayer!.setPlaybackRate(value.speed.clamp(0.75, 2.0));
            await _audioPlayer!.resume();
            _triggerLookaheadPrefetch(_queueCursor);
            return;
          } catch (_) {}
        }
      }
      await _speakCurrent();
    }
  }

  /// Lock Screen scrubber target handler: maps continuous article seconds -> exact paragraph index!
  Future<void> seekToArticleSecond(double targetSec) async {
    if (_queue.isEmpty) return;
    final clamped = targetSec.clamp(0.0, _totalArticleDurationSec);
    int targetIdx = 0;
    for (var i = 0; i < _chunkStartSecs.length; i++) {
      final end = _chunkStartSecs[i] + _chunkEstSecs[i];
      if (clamped < end || i == _chunkStartSecs.length - 1) {
        targetIdx = i;
        break;
      }
    }
    _utteranceEpoch++;
    await _stopEnginesOnly();
    _queueCursor = targetIdx;
    await _speakCurrent();
  }

  double get totalEstimatedSeconds => _totalArticleDurationSec;
  String? get activeCoverUrl => _activeDocCoverUrl;

  Future<void> skipDelta(int delta) async {
    if (_queue.isEmpty) return;
    _utteranceEpoch++;
    await _stopEnginesOnly();
    _queueCursor = (_queueCursor + delta).clamp(0, _queue.length - 1);
    await _speakCurrent();
  }

  Future<void> setSpeed(double newSpeed) async {
    final clamped = newSpeed.clamp(0.75, 2.0);
    value = value.copyWith(speed: clamped);
    unawaited(
      onPersistSettings?.call({'tts_speed': clamped.toStringAsFixed(2)}),
    );
    if (_isFlutterTestEnv) return;

    if (value.isPlaying) {
      if (!value.usingOfflineFallback) {
        if (_usesNativeNowPlayingBridge) {
          try {
            await _nowPlayingChannel.invokeMethod('setPlaybackRate', {
              'rate': clamped,
            });
            return;
          } catch (_) {}
        } else if (_audioPlayer != null) {
          try {
            await _audioPlayer!.setPlaybackRate(clamped);
            return;
          } catch (_) {}
        }
      }
      _utteranceEpoch++;
      await _stopEnginesOnly();
      await _speakCurrent();
    }
  }

  /// One-tap voice audition in Settings or Floating Voice Picker!
  Future<({bool ok, String message})> previewVoice({
    required String provider,
    required String voice,
    Map<String, dynamic>? extraOverrides,
  }) async {
    await _ensureInit();
    await stopPreview();
    if (value.isPlaying) {
      await togglePauseResume();
    }

    const sampleText =
        '真正的深度阅读，是在静谧专注中让思想产生跨时空的共鸣。Welcome to ReaderQ Neural Audiobook.';

    if (provider == 'system_offline' || provider == 'system') {
      try {
        if (_bestSystemZhVoice != null) {
          await _fallbackTts.setVoice(_bestSystemZhVoice!);
        } else {
          await _fallbackTts.setLanguage('zh-CN');
        }
        await _fallbackTts.setSpeechRate((value.speed * 0.5).clamp(0.25, 1.0));
        await _fallbackTts.speak(sampleText);
        return (ok: true, message: '正在使用系统离线高阶音色试听');
      } catch (e) {
        return (ok: false, message: '系统语音试听失败：$e');
      }
    }

    if (!ReaderQCoreBridge.instance.isInitialized) {
      return (ok: false, message: '核心引擎尚未就绪');
    }

    try {
      final task = ReaderQCoreBridge.instance.invokeStream(
        'test_tts_connection',
        {
          'provider': provider,
          'voice': provider == 'zonos_local' && voice.trim().isEmpty
              ? _configuredZonosVoice
              : voice,
          'text': sampleText,
          if (_deviceMemoryMb != null) 'device_memory_mb': _deviceMemoryMb,
          if (extraOverrides != null) ...extraOverrides,
        },
      );
      final res = await task.result as Map<String, dynamic>?;
      final audioPath = (res?['audio_path'] ?? '').toString();
      if (audioPath.isEmpty || !File(audioPath).existsSync()) {
        return (ok: false, message: '未获取到试听音频文件');
      }
      if (_usesNativeNowPlayingBridge) {
        await _nowPlayingChannel.invokeMethod('playFile', {
          'path': audioPath,
          'rate': value.speed.clamp(0.75, 2.0),
        });
      } else {
        _previewPlayer ??= AudioPlayer();
        await _previewPlayer!.setReleaseMode(ReleaseMode.stop);
        await _previewPlayer!.setPlaybackRate(value.speed.clamp(0.75, 2.0));
        await _previewPlayer!.play(DeviceFileSource(audioPath));
      }
      return (
        ok: true,
        message:
            '✅ 连接成功，正在试听「${TtsVoiceCatalog.displayVoiceName(provider, voice)}」',
      );
    } catch (e) {
      return (ok: false, message: e.toString());
    }
  }

  Future<void> stopPreview() async {
    if (_isFlutterTestEnv) return;
    if (_usesNativeNowPlayingBridge && !value.isActive) {
      try {
        await _nowPlayingChannel.invokeMethod('stopPlayback');
      } catch (_) {}
    }
    try {
      await _previewPlayer?.stop();
    } catch (_) {}
  }

  Future<void> stop() async {
    _reportListeningProgress(force: true);
    _utteranceEpoch++;
    _cancelPrefetchQueue();
    await _stopEnginesOnly();
    _activeDocCoverUrl = null;
    _activeDocSourceUrl = null;
    _activeDoc = null;
    _playlistQueue = const [];
    _playlistIndex = -1;
    _autoAdvanceQueue = false;
    value = TtsPlaybackState(
      speed: value.speed,
      activeProvider: _configuredProvider,
      activeVoice: _configuredVoice,
    );
    unawaited(_syncNowPlayingCenter());
  }

  @override
  void dispose() {
    _disposed = true;
    _utteranceEpoch++;
    _cancelPrefetchQueue();
    _playerCompleteSub?.cancel();
    if (!_isFlutterTestEnv) {
      _audioPlayer?.dispose();
      _previewPlayer?.dispose();
      _fallbackTts.stop();
    }
    super.dispose();
  }
}
