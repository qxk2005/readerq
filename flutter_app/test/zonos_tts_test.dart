import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:readerq/models/reader_models.dart';
import 'package:readerq/services/tts_audiobook_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ZONOS3-Mini local TTS integration', () {
    test('catalog exposes 8 preset voices with expected defaults', () {
      expect(TtsVoiceCatalog.zonosVoices.length, 8);
      expect(
        TtsVoiceCatalog.defaultVoiceForProvider('zonos_local'),
        'Meilin_zh-energetic_F_1',
      );
      expect(
        TtsVoiceCatalog.providerShortLabel('zonos_local'),
        '本地真人',
      );
      expect(
        TtsVoiceCatalog.displayVoiceName('zonos_local', 'Meilin_zh-energetic_F_1'),
        '美琳',
      );
      expect(
        TtsVoiceCatalog.presetsForProvider('zonos_local'),
        hasLength(8),
      );
    });

    test('AppSettings parses zonos voice and mirror url with safe defaults', () {
      final def = AppSettings.fromJson({});
      expect(def.ttsZonosVoice, 'Meilin_zh-energetic_F_1');
      expect(def.ttsZonosMirrorUrl, isNull);

      final custom = AppSettings.fromJson({
        'tts_provider': 'zonos_local',
        'tts_zonos_voice': 'Haoran_zh-energetic_M_1',
        'tts_zonos_mirror_url': 'https://cdn.example.com/zonos',
      });
      expect(custom.ttsProvider, 'zonos_local');
      expect(custom.ttsZonosVoice, 'Haoran_zh-energetic_M_1');
      expect(custom.ttsZonosMirrorUrl, 'https://cdn.example.com/zonos');
    });

    test('controller gracefully falls back from zonos_local to edge on desktop', () {
      final ctrl = TtsAudiobookController();
      addTearDown(ctrl.dispose);
      ctrl.syncSettings(
        const AppSettings(
          ttsProvider: 'zonos_local',
          ttsZonosVoice: 'Haoran_zh-energetic_M_1',
        ),
      );
      final isMobile = Platform.isAndroid || Platform.isIOS;
      if (isMobile) {
        expect(ctrl.value.activeProvider, 'zonos_local');
        expect(ctrl.value.activeVoice, 'Haoran_zh-energetic_M_1');
      } else {
        expect(ctrl.value.activeProvider, 'edge');
        expect(ctrl.value.activeVoice, 'zh-CN-XiaoxiaoNeural');
      }
    });
  });
}
