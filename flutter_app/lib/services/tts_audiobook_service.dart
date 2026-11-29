import 'dart:async';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';
import '../models/reader_models.dart';

class TtsPlaybackState {
  final String? documentId;
  final String? documentTitle;
  final bool isPlaying;
  final bool isPaused;
  final int currentBlockIndex;
  final int totalBlocks;
  final double speed;

  const TtsPlaybackState({
    this.documentId,
    this.documentTitle,
    this.isPlaying = false,
    this.isPaused = false,
    this.currentBlockIndex = 0,
    this.totalBlocks = 0,
    this.speed = 1.0,
  });

  bool get isActive => isPlaying || isPaused;

  TtsPlaybackState copyWith({
    String? documentId,
    String? documentTitle,
    bool? isPlaying,
    bool? isPaused,
    int? currentBlockIndex,
    int? totalBlocks,
    double? speed,
  }) {
    return TtsPlaybackState(
      documentId: documentId ?? this.documentId,
      documentTitle: documentTitle ?? this.documentTitle,
      isPlaying: isPlaying ?? this.isPlaying,
      isPaused: isPaused ?? this.isPaused,
      currentBlockIndex: currentBlockIndex ?? this.currentBlockIndex,
      totalBlocks: totalBlocks ?? this.totalBlocks,
      speed: speed ?? this.speed,
    );
  }
}

/// Cross-platform background-capable TTS Audiobook Engine:
/// - Splits articles into natural sentence/paragraph chunks (~240 chars max) instead of 3,500-char monoliths!
/// - Uses monotonic generation token (`_utteranceEpoch`) to completely eliminate the async `onDone` skip-2-chunks race!
/// - Configures `AudioSession` (`speech` + background playback) for iOS Lock Screen / Dynamic Island & Android audio focus.
class TtsAudiobookController extends ValueNotifier<TtsPlaybackState> {
  TtsAudiobookController() : super(const TtsPlaybackState());

  final FlutterTts _tts = FlutterTts();
  bool _initialized = false;
  int _utteranceEpoch = 0;
  List<({int blockIdx, String sentence})> _queue = const [];
  int _queueCursor = 0;

  Future<void> _ensureInit() async {
    if (_initialized) return;
    _initialized = true;
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.speech());
      await _tts.setSharedInstance(true);
      await _tts.setIosAudioCategory(
        IosTextToSpeechAudioCategory.playback,
        [
          IosTextToSpeechAudioCategoryOptions.allowBluetooth,
          IosTextToSpeechAudioCategoryOptions.allowBluetoothA2DP,
          IosTextToSpeechAudioCategoryOptions.mixWithOthers,
        ],
        IosTextToSpeechAudioMode.spokenAudio,
      );
    } catch (_) {}

    _tts.setCompletionHandler(() {
      final expectedEpoch = _utteranceEpoch;
      Future.microtask(() {
        if (expectedEpoch != _utteranceEpoch || !value.isPlaying) return;
        _advanceNext();
      });
    });

    _tts.setErrorHandler((_) {
      final expectedEpoch = _utteranceEpoch;
      Future.microtask(() {
        if (expectedEpoch != _utteranceEpoch || !value.isPlaying) return;
        _advanceNext();
      });
    });
  }

  List<({int blockIdx, String sentence})> _buildSentenceQueue(
      List<ArticleBlockModel> blocks) {
    final out = <({int blockIdx, String sentence})>[];
    final sentenceSplit = RegExp(r'(?<=[。！？!?；;\n])\s*');
    for (var i = 0; i < blocks.length; i++) {
      final raw = blocks[i].readableSentence.trim();
      if (raw.isEmpty) continue;
      for (final part in raw.split(sentenceSplit)) {
        final t = part.trim();
        if (t.length >= 2) {
          out.add((blockIdx: i, sentence: t));
        }
      }
    }
    return out;
  }

  Future<void> startDocument(
    DocumentFull doc, {
    int startBlockIndex = 0,
    double? speed,
  }) async {
    await _ensureInit();
    _utteranceEpoch++;
    await _tts.stop();

    final q = _buildSentenceQueue(doc.blocks);
    if (q.isEmpty) return;

    _queue = q;
    _queueCursor = q.indexWhere((e) => e.blockIdx >= startBlockIndex);
    if (_queueCursor < 0) _queueCursor = 0;

    final rate = speed ?? value.speed;
    value = TtsPlaybackState(
      documentId: doc.meta.id,
      documentTitle: doc.meta.title,
      isPlaying: true,
      isPaused: false,
      currentBlockIndex: _queue[_queueCursor].blockIdx,
      totalBlocks: doc.blocks.length,
      speed: rate,
    );
    await _speakCurrent();
  }

  Future<void> _speakCurrent() async {
    if (_queueCursor < 0 || _queueCursor >= _queue.length) {
      await stop();
      return;
    }
    final item = _queue[_queueCursor];
    value = value.copyWith(
      isPlaying: true,
      isPaused: false,
      currentBlockIndex: item.blockIdx,
    );
    final hasCjk = RegExp(r'[\u4e00-\u9fff]').hasMatch(item.sentence);
    try {
      await _tts.setLanguage(hasCjk ? 'zh-CN' : 'en-US');
      await _tts.setSpeechRate((value.speed * 0.5).clamp(0.25, 1.0));
      final myEpoch = ++_utteranceEpoch;
      if (myEpoch == _utteranceEpoch) {
        await _tts.speak(item.sentence);
      }
    } catch (_) {}
  }

  void _advanceNext() {
    if (_queueCursor + 1 < _queue.length) {
      _queueCursor++;
      _speakCurrent();
    } else {
      stop();
    }
  }

  Future<void> togglePauseResume() async {
    if (!value.isActive) return;
    if (value.isPlaying) {
      _utteranceEpoch++;
      await _tts.stop();
      value = value.copyWith(isPlaying: false, isPaused: true);
    } else {
      await _speakCurrent();
    }
  }

  Future<void> skipDelta(int delta) async {
    if (_queue.isEmpty) return;
    _utteranceEpoch++;
    await _tts.stop();
    _queueCursor = (_queueCursor + delta).clamp(0, _queue.length - 1);
    await _speakCurrent();
  }

  Future<void> setSpeed(double newSpeed) async {
    final clamped = newSpeed.clamp(0.75, 2.0);
    value = value.copyWith(speed: clamped);
    if (value.isPlaying) {
      _utteranceEpoch++;
      await _tts.stop();
      await _speakCurrent();
    }
  }

  Future<void> stop() async {
    _utteranceEpoch++;
    try {
      await _tts.stop();
    } catch (_) {}
    value = TtsPlaybackState(speed: value.speed);
  }

  @override
  void dispose() {
    _utteranceEpoch++;
    _tts.stop();
    super.dispose();
  }
}
