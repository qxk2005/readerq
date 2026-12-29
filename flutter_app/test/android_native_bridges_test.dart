import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:readerq/services/ios_duo_shell_service.dart';
import 'package:readerq/services/ios_widget_bridge_service.dart';
import 'package:readerq/services/tts_audiobook_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Android/Cross-platform native bridge contracts', () {
    const duoChannel = MethodChannel('ai.qiuyang.readerq/duo_shell');
    const widgetChannel = MethodChannel('ai.qiuyang.readerq/widget_sync');
    const nowPlayingChannel = MethodChannel('ai.qiuyang.readerq/now_playing');
    const mediaSaverChannel = MethodChannel('ai.qiuyang.readerq/media_saver');

    tearDown(() {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(duoChannel, null);
      messenger.setMockMethodCallHandler(widgetChannel, null);
      messenger.setMockMethodCallHandler(nowPlayingChannel, null);
      messenger.setMockMethodCallHandler(mediaSaverChannel, null);
    });

    test('duo_shell dispatches open_doc with view=blog and seed_meta', () async {
      final received = <DuoNativeCommand>[];
      final sub = IosDuoShellService.instance.commands.listen(received.add);
      addTearDown(sub.cancel);

      IosDuoShellService.instance.debugEmitCommand('open_doc', {
        'id': 'doc_android_42',
        'view': 'blog',
        'seed_meta': {'id': 'doc_android_42', 'title': 'Android Deep Link 测试'},
      });

      await Future<void>.delayed(Duration.zero);
      expect(received, hasLength(1));
      expect(received.first.action, 'open_doc');
      expect(received.first.payload['id'], 'doc_android_42');
      expect(received.first.payload['view'], 'blog');
      expect(
        (received.first.payload['seed_meta'] as Map)['title'],
        'Android Deep Link 测试',
      );
    });

    test('duo_shell deduplicates seq deep links and sends ackDeepLink',
        () async {
      final ackedSeqs = <int>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(duoChannel, (call) async {
        if (call.method == 'ackDeepLink') {
          final args = call.arguments as Map<dynamic, dynamic>;
          ackedSeqs.add((args['seq'] as num).toInt());
        }
        return null;
      });

      final received = <DuoNativeCommand>[];
      final sub = IosDuoShellService.instance.commands.listen(received.add);
      addTearDown(sub.cancel);

      // Use a high seq so it stays strictly greater than any prior test in same isolate
      const seq = 90001;
      IosDuoShellService.instance.debugEmitCommand('open_doc', {
        'id': 'doc_dedup_1',
        'seq': seq,
      });
      IosDuoShellService.instance.debugEmitCommand('open_doc', {
        'id': 'doc_dedup_1',
        'seq': seq,
      });

      await Future<void>.delayed(Duration.zero);
      expect(received, hasLength(1));
      expect(ackedSeqs, contains(seq));
    });

    test('widget_sync mock channel accepts full briefing snapshot payload',
        () async {
      Map<dynamic, dynamic>? captured;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(widgetChannel, (call) async {
        if (call.method == 'updateNewspaperSnapshot') {
          captured = call.arguments as Map<dynamic, dynamic>;
          return true;
        }
        return null;
      });

      final ok = await widgetChannel.invokeMethod<bool>(
        'updateNewspaperSnapshot',
        {
          'generated_at_epoch': 1766900000,
          'theme': 'system',
          'in_progress_count': 3,
          'inbox_count': 12,
          'reading_items': [
            {
              'id': 'r1',
              'title': '正在精读文章',
              'reading_progress': 0.42,
              'highlights_count': 5,
            }
          ],
          'latest_items': [
            {
              'id': 'l1',
              'title': '最新入库文章',
              'site_name': 'Example Blog',
            }
          ],
        },
      );

      expect(ok, isTrue);
      expect(captured?['in_progress_count'], 3);
      expect((captured?['reading_items'] as List).first['id'], 'r1');
    });

    test('widget_sync supports getWidgetStatus parsing and requestPinWidget',
        () async {
      final pinnedSizes = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(widgetChannel, (call) async {
        if (call.method == 'getWidgetStatus') {
          return {
            'pinSupported': true,
            'installedMini': 1,
            'installedCompact': 2,
            'installedFull': 1,
            'installedBroadsheet': 1,
            'installedTotal': 5,
          };
        }
        if (call.method == 'requestPinWidget') {
          final args = call.arguments as Map<dynamic, dynamic>;
          pinnedSizes.add(args['size']?.toString() ?? '');
          return {'ok': true, 'reason': 'requested'};
        }
        return null;
      });

      final rawStatus = await widgetChannel
          .invokeMapMethod<String, dynamic>('getWidgetStatus');
      final status = AndroidWidgetStatus.fromMap(rawStatus!);
      expect(status.pinSupported, isTrue);
      expect(status.installedMini, 1);
      expect(status.installedCompact, 2);
      expect(status.installedFull, 1);
      expect(status.installedBroadsheet, 1);
      expect(status.installedTotal, 5);

      for (final size in ['mini', 'compact', 'full', 'broadsheet']) {
        final res = await widgetChannel.invokeMapMethod<String, dynamic>(
          'requestPinWidget',
          {'size': size},
        );
        expect(res?['ok'], isTrue);
      }
      expect(pinnedSizes, ['mini', 'compact', 'full', 'broadsheet']);
    });

    test('media_saver mock channel returns ok payload with gallery uri',
        () async {
      String? capturedFileName;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(mediaSaverChannel, (call) async {
        if (call.method == 'saveImageToPhotos') {
          final args = call.arguments as Map<dynamic, dynamic>;
          capturedFileName = args['fileName']?.toString();
          return {'ok': true, 'uri': 'content://media/external/images/media/1'};
        }
        return null;
      });

      final res = await mediaSaverChannel.invokeMapMethod<String, dynamic>(
        'saveImageToPhotos',
        {'path': '/tmp/sample.png', 'fileName': 'ReaderQ_test.png'},
      );
      expect(res?['ok'], isTrue);
      expect(capturedFileName, 'ReaderQ_test.png');
    });

    test('now_playing bridge mock accepts updateNowPlaying and playback calls',
        () async {
      final calls = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(nowPlayingChannel, (call) async {
        calls.add(call.method);
        return true;
      });

      await nowPlayingChannel.invokeMethod('updateNowPlaying', {
        'docId': 'd1',
        'title': '测试朗读标题',
        'artist': 'ReaderQ · 晓晓',
        'isPlaying': true,
        'rate': 1.25,
        'totalDurationSec': 120.0,
        'chunkStartSec': 10.0,
      });
      await nowPlayingChannel.invokeMethod('pausePlayback');
      await nowPlayingChannel.invokeMethod('resumePlayback', {'rate': 1.25});
      await nowPlayingChannel.invokeMethod('clearNowPlaying');

      expect(calls, [
        'updateNowPlaying',
        'pausePlayback',
        'resumePlayback',
        'clearNowPlaying',
      ]);
    });

    test('TtsAudiobookController handles stop and speed updates safely',
        () async {
      final ctrl = TtsAudiobookController();
      addTearDown(ctrl.dispose);

      await ctrl.setSpeed(1.5);
      expect(ctrl.value.speed, 1.5);
      await ctrl.stop();
      expect(ctrl.value.isActive, isFalse);
      expect(ctrl.value.isPlaying, isFalse);
    });
  });
}
