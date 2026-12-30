import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import 'package:readerq/models/reader_models.dart';
import 'package:readerq/state/app_providers.dart';
import 'package:readerq/ui/agent/unified_agent_hub.dart';

class _FakeSettingsNotifier extends SettingsNotifier {
  _FakeSettingsNotifier(AppSettings initial) : super() {
    state = initial;
  }
}

void main() {
  group('sanitizeAgentDisplayMarkdown', () {
    test('replaces leaked full DSML-only history message with friendly notice', () {
      const leaked = '''< | DSML | calls>
< | DSML | invoke
name="read_document_blocks">
< | DSML | parameter name="document_id"
string="true">01m541jveh7wk06tg38zf37e01<
/ | DSML | parameter>
< | DSML | parameter name="keyword_focus"
string="true">软件护城河 复制边界 兼容性 权限
</ | DSML | parameter>
</ | DSML | invoke>
</ | DSML | calls>''';
      expect(sanitizeAgentDisplayMarkdown(leaked), kLeakedHistoryFallbackMessage);
      expect(sanitizeAgentDisplayMarkdown(leaked, forStreaming: true), isEmpty);
    });

    test('strips DSML and tool_call blocks while preserving normal prose', () {
      const mixed =
          '<think>内部思考</think>结论如下：<｜DSML｜calls><｜DSML｜invoke name="search_knowledge_base"></｜DSML｜invoke></｜DSML｜calls><tool_call>{"name":"read_document_blocks","arguments":{}}</tool_call>\n\n**关键洞见** 保留。';
      expect(sanitizeAgentDisplayMarkdown(mixed), '结论如下：\n\n**关键洞见** 保留。');
    });

    test('leaves normal markdown untouched', () {
      const md = '正常回复：`x < 2` 且不含任何协议标记。';
      expect(sanitizeAgentDisplayMarkdown(md), md);
    });
  });

  group('formatAgentEngineFooterLabel', () {
    test('accurately distinguishes all engine identifiers', () {
      expect(
        formatAgentEngineFooterLabel('codex_cli'),
        '⚡ 由本机 Codex 智能体 + MCP 驱动',
      );
      expect(
        formatAgentEngineFooterLabel('lan_gateway'),
        '⚡ 由 Mac Codex 局域网直连驱动',
      );
      expect(
        formatAgentEngineFooterLabel('tailscale_gateway'),
        '🌐 由 Mac Codex Tailscale 专网直连驱动',
      );
      expect(
        formatAgentEngineFooterLabel('desktop_gateway'),
        '🖥️ 由 Mac Codex 桌面网关远程驱动',
      );
      expect(
        formatAgentEngineFooterLabel('oss_relay_codex'),
        '☁️ 由 Mac Codex · OSS 加密中继驱动',
      );
      expect(
        formatAgentEngineFooterLabel('rust_builtin', builtinModel: 'deepseek-chat'),
        '🤖 由 ReaderQ 内置多轮工具智能体驱动（deepseek-chat）',
      );
      expect(
        formatAgentEngineFooterLabel('rust_builtin'),
        '🤖 由 ReaderQ 内置多轮工具智能体驱动',
      );
    });
  });

  group('resolveCodexStatusSummary', () {
    const baseSettings = AppSettings(
      openaiApiKey: 'sk-demo',
      openaiModel: 'deepseek-chat',
      agentMode: 'auto',
    );

    test('resolves desktop connected and fallback states', () {
      final connected = resolveCodexStatusSummary(
        probeData: {
          'is_desktop': true,
          'codex_available': true,
          'readwise_mcp_registered': true,
          'agent_mode': 'auto',
          'builtin_model': 'deepseek-chat',
          'builtin_ai_ready': true,
        },
        isProbing: false,
        probeError: null,
        settings: baseSettings,
      );
      expect(connected.kind, AgentCodexStatusKind.connected);
      expect(connected.pillLabel, '本机 Codex + MCP');
      expect(connected.settingsTabId, 'agent');
      expect(connected.settingsSectionId, 'agent_mcp');

      final fallback = resolveCodexStatusSummary(
        probeData: {
          'is_desktop': true,
          'codex_available': false,
          'readwise_mcp_registered': false,
          'agent_mode': 'auto',
          'builtin_model': 'deepseek-chat',
          'builtin_ai_ready': true,
        },
        isProbing: false,
        probeError: null,
        settings: baseSettings,
      );
      expect(fallback.kind, AgentCodexStatusKind.fallback);
      expect(fallback.pillLabel, 'Codex 离线 · 内置 deepseek-chat');
    });

    test('resolves mobile lan, tailscale, oss relay, and offline fallback states', () {
      final lan = resolveCodexStatusSummary(
        probeData: {
          'is_desktop': false,
          'active_channel': 'lan_direct',
          'latency_ms': 12,
          'agent_mode': 'auto',
          'builtin_model': 'deepseek-chat',
          'builtin_ai_ready': true,
        },
        isProbing: false,
        probeError: null,
        settings: baseSettings,
      );
      expect(lan.kind, AgentCodexStatusKind.connected);
      expect(lan.pillLabel, 'Mac Codex · 局域网 · 12ms');
      expect(lan.settingsTabId, 'gateway');
      expect(lan.settingsSectionId, 'gw_status');

      final ts = resolveCodexStatusSummary(
        probeData: {
          'is_desktop': false,
          'active_channel': 'tailscale_direct',
          'latency_ms': 38,
          'agent_mode': 'auto',
          'builtin_model': 'deepseek-chat',
          'builtin_ai_ready': true,
        },
        isProbing: false,
        probeError: null,
        settings: baseSettings,
      );
      expect(ts.kind, AgentCodexStatusKind.connected);
      expect(ts.pillLabel, 'Mac Codex · Tailscale · 38ms');

      final oss = resolveCodexStatusSummary(
        probeData: {
          'is_desktop': false,
          'active_channel': 'oss_relay',
          'mac_last_seen_secs': 9,
          'agent_mode': 'auto',
          'builtin_model': 'deepseek-chat',
          'builtin_ai_ready': true,
        },
        isProbing: false,
        probeError: null,
        settings: baseSettings,
      );
      expect(oss.kind, AgentCodexStatusKind.connected);
      expect(oss.pillLabel, 'Mac Codex · OSS 中继');

      final offline = resolveCodexStatusSummary(
        probeData: {
          'is_desktop': false,
          'active_channel': 'offline',
          'mac_last_seen_secs': 180,
          'agent_mode': 'auto',
          'builtin_model': 'deepseek-chat',
          'builtin_ai_ready': true,
        },
        isProbing: false,
        probeError: null,
        settings: baseSettings,
      );
      expect(offline.kind, AgentCodexStatusKind.fallback);
      expect(offline.pillLabel, 'Codex 离线 · 内置 deepseek-chat');
    });
  });

  group('UnifiedAgentHub status pill widget', () {
    testWidgets('shows pill, opens diagnostic sheet, and navigates to settings',
        (tester) async {
      final container = ProviderContainer(
        overrides: [
          settingsProvider.overrideWith(
            (ref) => _FakeSettingsNotifier(
              const AppSettings(
                openaiApiKey: 'sk-demo',
                openaiModel: 'deepseek-chat',
                agentMode: 'auto',
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: ShadApp(
            home: Scaffold(
              body: SizedBox(
                width: 420,
                height: 780,
                child: UnifiedAgentHub(isGlobalModal: true),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final pill = find.byKey(const ValueKey('agent_codex_status_pill'));
      expect(pill, findsOneWidget);

      await tester.tap(pill);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('agent_codex_diag_sheet')), findsOneWidget);
      expect(find.byKey(const ValueKey('agent_codex_diag_retest_btn')), findsOneWidget);
      final settingsBtn = find.byKey(const ValueKey('agent_codex_diag_settings_btn'));
      expect(settingsBtn, findsOneWidget);

      await tester.tap(settingsBtn);
      await tester.pumpAndSettle();

      expect(container.read(workspaceFilterProvider).navTab, 'settings');
      expect(container.read(pendingSettingsTargetProvider), isNotNull);
    });
  });
}
