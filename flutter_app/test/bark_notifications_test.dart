import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import 'package:readerq/models/reader_models.dart';
import 'package:readerq/services/icloud_config_sync_service.dart';
import 'package:readerq/state/app_providers.dart';
import 'package:readerq/theme/reader_theme.dart';
import 'package:readerq/ui/settings/settings_view.dart';

class _TestSettingsNotifier extends SettingsNotifier {
  _TestSettingsNotifier(AppSettings initial) : super() {
    state = initial;
  }

  @override
  Future<void> updateMap(
    Map<String, String> updates, {
    bool syncToIcloud = true,
  }) async {
    state = state.copyWith(
      barkEnabled: updates['bark_enabled'] == null
          ? state.barkEnabled
          : updates['bark_enabled'] == 'true',
      barkServerUrl: updates['bark_server_url'] ?? state.barkServerUrl,
      barkDeviceKey: updates['bark_device_key'] ?? state.barkDeviceKey,
      barkGroup: updates['bark_group'] ?? state.barkGroup,
      barkIsArchive: updates['bark_is_archive'] == null
          ? state.barkIsArchive
          : updates['bark_is_archive'] == 'true',
      barkNotifyBlogComplete: updates['bark_notify_blog_complete'] == null
          ? state.barkNotifyBlogComplete
          : updates['bark_notify_blog_complete'] == 'true',
      barkNotifyBlogError: updates['bark_notify_blog_error'] == null
          ? state.barkNotifyBlogError
          : updates['bark_notify_blog_error'] == 'true',
      barkNotifySyncError: updates['bark_notify_sync_error'] == null
          ? state.barkNotifySyncError
          : updates['bark_notify_sync_error'] == 'true',
      barkNotifyInMobileForeground:
          updates['bark_notify_in_mobile_foreground'] == null
              ? state.barkNotifyInMobileForeground
              : updates['bark_notify_in_mobile_foreground'] == 'true',
      barkCompleteLevel:
          updates['bark_complete_level'] ?? state.barkCompleteLevel,
      barkCompleteSound:
          updates['bark_complete_sound'] ?? state.barkCompleteSound,
      barkErrorLevel: updates['bark_error_level'] ?? state.barkErrorLevel,
      barkErrorSound: updates['bark_error_sound'] ?? state.barkErrorSound,
      barkIcon: updates['bark_icon'] ?? state.barkIcon,
      barkCustomUrl: updates['bark_custom_url'] ?? state.barkCustomUrl,
    );
  }
}

void main() {
  group('AppSettings Bark serialization', () {
    test('defaults match design contract', () {
      const s = AppSettings();
      expect(s.barkEnabled, isFalse);
      expect(s.barkServerUrl, isNull);
      expect(s.barkDeviceKey, isNull);
      expect(s.barkGroup, 'ReaderQ');
      expect(s.barkIsArchive, isTrue);
      expect(s.barkNotifyBlogComplete, isTrue);
      expect(s.barkNotifyBlogError, isTrue);
      expect(s.barkNotifySyncError, isTrue);
      expect(s.barkNotifyInMobileForeground, isFalse);
      expect(s.barkCompleteLevel, 'active');
      expect(s.barkCompleteSound, 'minuet');
      expect(s.barkErrorLevel, 'timeSensitive');
      expect(s.barkErrorSound, 'alarm');
      expect(s.barkIcon, isNull);
      expect(s.barkCustomUrl, isNull);
    });

    test('fromJson and copyWith round-trip all bark fields', () {
      final parsed = AppSettings.fromJson({
        'bark_enabled': true,
        'bark_server_url': 'https://example.workers.dev/secret123',
        'bark_device_key': 'key_abc',
        'bark_group': 'MyReaderQ',
        'bark_is_archive': false,
        'bark_notify_blog_complete': 'true',
        'bark_notify_blog_error': '0',
        'bark_notify_sync_error': true,
        'bark_notify_in_mobile_foreground': '1',
        'bark_complete_level': 'passive',
        'bark_complete_sound': 'chime',
        'bark_error_level': 'critical',
        'bark_error_sound': 'horn',
        'bark_icon': 'https://example.com/icon.png',
        'bark_custom_url': 'readerq://home',
      });
      expect(parsed.barkEnabled, isTrue);
      expect(parsed.barkServerUrl, 'https://example.workers.dev/secret123');
      expect(parsed.barkDeviceKey, 'key_abc');
      expect(parsed.barkGroup, 'MyReaderQ');
      expect(parsed.barkIsArchive, isFalse);
      expect(parsed.barkNotifyBlogComplete, isTrue);
      expect(parsed.barkNotifyBlogError, isFalse);
      expect(parsed.barkNotifySyncError, isTrue);
      expect(parsed.barkNotifyInMobileForeground, isTrue);
      expect(parsed.barkCompleteLevel, 'passive');
      expect(parsed.barkCompleteSound, 'chime');
      expect(parsed.barkErrorLevel, 'critical');
      expect(parsed.barkErrorSound, 'horn');
      expect(parsed.barkIcon, 'https://example.com/icon.png');
      expect(parsed.barkCustomUrl, 'readerq://home');

      final updated = parsed.copyWith(
        barkEnabled: false,
        barkGroup: 'Updated',
      );
      expect(updated.barkEnabled, isFalse);
      expect(updated.barkGroup, 'Updated');
      expect(updated.barkServerUrl, parsed.barkServerUrl);
    });
  });

  group('IcloudConfigSyncService Bark secret & pref merge', () {
    test('serializes bark secrets and preferences and performs non-destructive merge', () {
      const local = AppSettings(
        barkEnabled: false,
        barkServerUrl: 'https://worker.example.com/local_secret',
        barkDeviceKey: 'local_key',
        barkGroup: 'ReaderQ',
      );
      final map = IcloudConfigSyncService.instance.settingsToSyncMap(local);
      expect(map['bark_server_url'], 'https://worker.example.com/local_secret');
      expect(map['bark_device_key'], 'local_key');
      expect(map['bark_enabled'], 'false');
      expect(map['bark_group'], 'ReaderQ');
      expect(IcloudConfigSyncService.instance.hasAnyLocalSecrets(local), isTrue);

      // Cloud envelope with newer prefs and missing device_key MUST NOT wipe local key
      final updates =
          IcloudConfigSyncService.instance.computeNonDestructiveMergeUpdates(
        local: local,
        envelope: {
          'updated_at_ms': 1000,
          'updated_at_iso': '2026-12-28T00:00:00Z',
          'device_name': 'Mac',
          'settings': {
            'bark_enabled': 'true',
            'bark_server_url': 'https://worker.example.com/cloud_secret',
            'bark_device_key': '',
            'bark_group': 'CloudGroup',
            'bark_notify_in_mobile_foreground': 'true',
          },
        },
      );
      expect(updates, isNotNull);
      expect(updates!['bark_enabled'], 'true');
      expect(updates['bark_server_url'], 'https://worker.example.com/cloud_secret');
      expect(updates.containsKey('bark_device_key'), isFalse);
      expect(updates['bark_group'], 'CloudGroup');
      expect(updates['bark_notify_in_mobile_foreground'], 'true');
    });
  });

  group('SettingsView Bark notifications category', () {
    testWidgets('shows 通知与推送 category on wide desktop and renders Bark controls',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final palette = ReaderPalette.of('light');
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsProvider.overrideWith(
              (ref) => _TestSettingsNotifier(const AppSettings()),
            ),
            libraryStatsProvider.overrideWith(
              (ref) async => const LibraryStats(
                totalDocuments: 0,
                totalHighlights: 0,
                totalTags: 0,
                coldStorageBytes: 0,
                cachedBodiesCount: 0,
                pendingOutboxCount: 0,
                byLocation: {},
                byCategory: {},
              ),
            ),
          ],
          child: ShadApp(
            theme: palette.toShadTheme(),
            materialThemeBuilder: (_, __) => palette.toMaterialTheme(),
            home: const Scaffold(body: SettingsView()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('通知与推送'), findsWidgets);
      await tester.tap(find.text('通知与推送').first);
      await tester.pumpAndSettle();

      expect(find.text('Bark 服务器与密钥配置'), findsWidgets);
      expect(find.text('启用 Bark 多端推送通知'), findsOneWidget);
      expect(find.text('发送测试推送'), findsOneWidget);
      expect(find.text('AI 博客生成完成通知'), findsOneWidget);
      expect(find.text('后台 / 离线 / OSS 同步异常通知'), findsOneWidget);
      expect(find.text('手机端前台时也推送'), findsOneWidget);
    });

    testWidgets('shows 通知与推送 controls on compact narrow screen and matches search',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final palette = ReaderPalette.of('light');
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsProvider.overrideWith(
              (ref) => _TestSettingsNotifier(const AppSettings()),
            ),
            libraryStatsProvider.overrideWith(
              (ref) async => const LibraryStats(
                totalDocuments: 0,
                totalHighlights: 0,
                totalTags: 0,
                coldStorageBytes: 0,
                cachedBodiesCount: 0,
                pendingOutboxCount: 0,
                byLocation: {},
                byCategory: {},
              ),
            ),
          ],
          child: ShadApp(
            theme: palette.toShadTheme(),
            materialThemeBuilder: (_, __) => palette.toMaterialTheme(),
            home: const Scaffold(body: SettingsView()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(EditableText).first, 'bark');
      await tester.pumpAndSettle();

      expect(find.text('通知与推送'), findsWidgets);
      expect(find.text('Bark 服务器与密钥配置'), findsWidgets);
    });
  });
}
