import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:readerq_ffi/readerq_ffi.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/reader_models.dart';
import '../../services/reader_haptics.dart';
import '../../state/app_providers.dart';
import '../../theme/reader_theme.dart';
import '../common/masterpiece_glass.dart';
import '../common/native_markdown_view.dart';
import '../reader/inspector_panels.dart' show pendingGhostReaderPromptProvider;
import 'agent_visual_card.dart';

/// Trigger provider to launch Article Quest modal for a document from anywhere.
final pendingOpenQuestDocIdProvider = StateProvider<String?>((ref) => null);

final RegExp _dsmlCallsBlockRe = RegExp(
  r'<\s*[|｜]\s*DSML\s*[|｜]\s*(?:function_)?calls\s*>[\s\S]*?<\s*/\s*[|｜]\s*DSML\s*[|｜]\s*(?:function_)?calls\s*>',
  caseSensitive: false,
);
final RegExp _dsmlStartRe = RegExp(
  r'<\s*[|｜]\s*DSML\s*[|｜]',
  caseSensitive: false,
);
final RegExp _toolCallXmlBlockRe = RegExp(
  r'<tool_call>\s*[\s\S]*?</tool_call>',
  caseSensitive: false,
);
final RegExp _legacyDeepSeekToolRe = RegExp(
  r'<[|｜]tool[\u2581_]calls[\u2581_]begin[|｜]>[\s\S]*?(?:<[|｜]tool[\u2581_]calls[\u2581_]end[|｜]>|$)',
);
final RegExp _thinkBlockRe = RegExp(r'<think>[\s\S]*?</think>', caseSensitive: false);

const String kLeakedHistoryFallbackMessage =
    '⚠️ 该历史回复因旧版本模型工具调用协议泄露未能正常生成正文，请重新提问。';

/// Display-side safeguard that strips leaked DeepSeek DSML / `<tool_call>` / `<think>` markup.
String sanitizeAgentDisplayMarkdown(String raw, {bool forStreaming = false}) {
  final hasToolMarkup = _dsmlStartRe.hasMatch(raw) ||
      raw.toLowerCase().contains('<tool_call>') ||
      _legacyDeepSeekToolRe.hasMatch(raw);

  var cleaned = raw.replaceAll(_thinkBlockRe, '');
  final openThinkIdx = cleaned.toLowerCase().indexOf('<think>');
  if (openThinkIdx >= 0 && !cleaned.toLowerCase().contains('</think>', openThinkIdx)) {
    cleaned = cleaned.substring(0, openThinkIdx);
  }
  cleaned = cleaned.replaceAll(_dsmlCallsBlockRe, '');
  cleaned = cleaned.replaceAll(_toolCallXmlBlockRe, '');
  cleaned = cleaned.replaceAll(_legacyDeepSeekToolRe, '');

  final dsmlStartMatch = _dsmlStartRe.firstMatch(cleaned);
  if (dsmlStartMatch != null) {
    cleaned = cleaned.substring(0, dsmlStartMatch.start);
  }
  final openToolCallIdx = cleaned.toLowerCase().indexOf('<tool_call>');
  if (openToolCallIdx >= 0) {
    cleaned = cleaned.substring(0, openToolCallIdx);
  }

  cleaned = cleaned.trim();
  if (cleaned.isEmpty && hasToolMarkup && !forStreaming) {
    return kLeakedHistoryFallbackMessage;
  }
  return cleaned;
}

/// Maps persisted `engine_used` identifier to an accurate human-readable footer label.
String formatAgentEngineFooterLabel(String engineUsed, {String? builtinModel}) {
  final modelTrim = (builtinModel ?? '').trim();
  return switch (engineUsed) {
    'codex_cli' => '⚡ 由本机 Codex 智能体 + MCP 驱动',
    'lan_gateway' => '⚡ 由 Mac Codex 局域网直连驱动',
    'tailscale_gateway' => '🌐 由 Mac Codex Tailscale 专网直连驱动',
    'desktop_gateway' => '🖥️ 由 Mac Codex 桌面网关远程驱动',
    'oss_relay_codex' => '☁️ 由 Mac Codex · OSS 加密中继驱动',
    _ => modelTrim.isNotEmpty
        ? '🤖 由 ReaderQ 内置多轮工具智能体驱动（$modelTrim）'
        : '🤖 由 ReaderQ 内置多轮工具智能体驱动',
  };
}

enum AgentCodexStatusKind { connected, fallback, offline, probing }

class AgentCodexStatusSummary {
  final AgentCodexStatusKind kind;
  final String pillLabel;
  final String headline;
  final String channelSummary;
  final String settingsTabId;
  final String settingsSectionId;
  final bool isDesktop;
  final String modeLabel;
  final String builtinModel;
  final bool builtinAiReady;

  const AgentCodexStatusSummary({
    required this.kind,
    required this.pillLabel,
    required this.headline,
    required this.channelSummary,
    required this.settingsTabId,
    required this.settingsSectionId,
    required this.isDesktop,
    required this.modeLabel,
    required this.builtinModel,
    required this.builtinAiReady,
  });
}

String _formatAgentModeLabel(String mode) {
  return switch (mode) {
    'codex_only' => '仅使用 Codex',
    'builtin_only' => '仅使用内置引擎',
    _ => '双模自适应（Codex 优先，离线回落内置）',
  };
}

/// Computes unified pill label and diagnostic metadata for both Desktop and Mobile clients.
AgentCodexStatusSummary resolveCodexStatusSummary({
  required Map<String, dynamic>? probeData,
  required bool isProbing,
  required String? probeError,
  required AppSettings settings,
}) {
  final defaultIsDesktop = !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.linux);
  final isDesktop = probeData?['is_desktop'] is bool
      ? probeData!['is_desktop'] as bool
      : defaultIsDesktop;
  final settingsTabId = isDesktop ? 'agent' : 'gateway';
  final settingsSectionId = isDesktop ? 'agent_mcp' : 'gw_status';
  final mode = (probeData?['agent_mode'] as String?) ?? settings.agentMode;
  final modeLabel = _formatAgentModeLabel(mode);
  final builtinModel = ((probeData?['builtin_model'] as String?)?.trim().isNotEmpty == true)
      ? (probeData!['builtin_model'] as String).trim()
      : (settings.openaiModel.trim().isNotEmpty ? settings.openaiModel.trim() : 'gpt-4o-mini');
  final builtinAiReady = probeData?['builtin_ai_ready'] == true ||
      (settings.openaiApiKey != null && settings.openaiApiKey!.trim().isNotEmpty);

  if (mode == 'builtin_only') {
    return AgentCodexStatusSummary(
      kind: AgentCodexStatusKind.fallback,
      pillLabel: '内置 · $builtinModel',
      headline: '已锁定使用内置多轮智能体',
      channelSummary: '当前调度模式为「仅使用内置引擎」，不会连接 Codex。',
      settingsTabId: settingsTabId,
      settingsSectionId: settingsSectionId,
      isDesktop: isDesktop,
      modeLabel: modeLabel,
      builtinModel: builtinModel,
      builtinAiReady: builtinAiReady,
    );
  }

  if (isProbing && probeData == null) {
    return AgentCodexStatusSummary(
      kind: AgentCodexStatusKind.probing,
      pillLabel: '正在检测 Codex…',
      headline: '正在检测 Codex 连接状态',
      channelSummary: isDesktop ? '正在检测本机 Codex CLI 与 Readwise MCP…' : '正在探测局域网 / Tailscale / OSS 中继通道…',
      settingsTabId: settingsTabId,
      settingsSectionId: settingsSectionId,
      isDesktop: isDesktop,
      modeLabel: modeLabel,
      builtinModel: builtinModel,
      builtinAiReady: builtinAiReady,
    );
  }

  if (probeError != null && probeData == null) {
    return AgentCodexStatusSummary(
      kind: builtinAiReady ? AgentCodexStatusKind.fallback : AgentCodexStatusKind.offline,
      pillLabel: builtinAiReady ? 'Codex 探测失败 · 内置 $builtinModel' : 'Codex 未连接',
      headline: 'Codex 状态探测失败',
      channelSummary: probeError,
      settingsTabId: settingsTabId,
      settingsSectionId: settingsSectionId,
      isDesktop: isDesktop,
      modeLabel: modeLabel,
      builtinModel: builtinModel,
      builtinAiReady: builtinAiReady,
    );
  }

  if (probeData == null) {
    return AgentCodexStatusSummary(
      kind: builtinAiReady ? AgentCodexStatusKind.fallback : AgentCodexStatusKind.offline,
      pillLabel: builtinAiReady ? 'Codex 待检测 · 内置 $builtinModel' : 'Codex 待检测',
      headline: '尚未检测 Codex 连接状态',
      channelSummary: '点击「立即重测」即可实时探测可用通道。',
      settingsTabId: settingsTabId,
      settingsSectionId: settingsSectionId,
      isDesktop: isDesktop,
      modeLabel: modeLabel,
      builtinModel: builtinModel,
      builtinAiReady: builtinAiReady,
    );
  }

  if (isDesktop) {
    final codexOk = probeData['codex_available'] == true;
    final mcpOk = probeData['readwise_mcp_registered'] == true;
    if (codexOk) {
      return AgentCodexStatusSummary(
        kind: AgentCodexStatusKind.connected,
        pillLabel: mcpOk ? '本机 Codex + MCP' : '本机 Codex 已就绪',
        headline: '本机 Codex CLI 已连接',
        channelSummary: mcpOk
            ? 'Readwise MCP 已挂载，支持跨全库深度检索与原生生图。'
            : '本机 Codex 可用，但尚未检测到 Readwise MCP 挂载。',
        settingsTabId: settingsTabId,
        settingsSectionId: settingsSectionId,
        isDesktop: isDesktop,
        modeLabel: modeLabel,
        builtinModel: builtinModel,
        builtinAiReady: builtinAiReady,
      );
    }
    return AgentCodexStatusSummary(
      kind: (mode == 'codex_only' || !builtinAiReady)
          ? AgentCodexStatusKind.offline
          : AgentCodexStatusKind.fallback,
      pillLabel: builtinAiReady && mode != 'codex_only'
          ? 'Codex 离线 · 内置 $builtinModel'
          : 'Codex 未检测到',
      headline: '未检测到本机 Codex CLI',
      channelSummary: mode == 'codex_only'
          ? '当前为「仅使用 Codex」，请前往设置配置 Codex 路径。'
          : '当前将自动回落至内置多轮智能体（$builtinModel）。',
      settingsTabId: settingsTabId,
      settingsSectionId: settingsSectionId,
      isDesktop: isDesktop,
      modeLabel: modeLabel,
      builtinModel: builtinModel,
      builtinAiReady: builtinAiReady,
    );
  }

  // Mobile: LAN / Tailscale / OSS Relay / Offline Fallback
  final activeChannel = (probeData['active_channel'] ?? 'offline').toString();
  final latencyMs = (probeData['latency_ms'] as num?)?.toInt();
  final latencyText = latencyMs != null ? ' · ${latencyMs}ms' : '';
  final lastSeenSecs = (probeData['mac_last_seen_secs'] as num?)?.toInt();

  if (activeChannel == 'lan_direct') {
    return AgentCodexStatusSummary(
      kind: AgentCodexStatusKind.connected,
      pillLabel: 'Mac Codex · 局域网$latencyText',
      headline: '已直连 Mac Codex（局域网）',
      channelSummary: '通过同网局域网高速直连桌面端 Codex 网关。',
      settingsTabId: settingsTabId,
      settingsSectionId: settingsSectionId,
      isDesktop: isDesktop,
      modeLabel: modeLabel,
      builtinModel: builtinModel,
      builtinAiReady: builtinAiReady,
    );
  }
  if (activeChannel == 'tailscale_direct') {
    return AgentCodexStatusSummary(
      kind: AgentCodexStatusKind.connected,
      pillLabel: 'Mac Codex · Tailscale$latencyText',
      headline: '已直连 Mac Codex（Tailscale 专网）',
      channelSummary: '通过 Tailscale 加密专网连接桌面端 Codex 网关。',
      settingsTabId: settingsTabId,
      settingsSectionId: settingsSectionId,
      isDesktop: isDesktop,
      modeLabel: modeLabel,
      builtinModel: builtinModel,
      builtinAiReady: builtinAiReady,
    );
  }
  if (activeChannel == 'oss_relay') {
    final ageSuffix = lastSeenSecs != null ? '（心跳 ${lastSeenSecs}s 前）' : '';
    return AgentCodexStatusSummary(
      kind: AgentCodexStatusKind.connected,
      pillLabel: 'Mac Codex · OSS 中继',
      headline: '已连接 Mac Codex（5G OSS 加密中继）',
      channelSummary: '局域网/专网未直连，将通过阿里云 OSS 端到端加密中继调用 Mac Codex$ageSuffix。',
      settingsTabId: settingsTabId,
      settingsSectionId: settingsSectionId,
      isDesktop: isDesktop,
      modeLabel: modeLabel,
      builtinModel: builtinModel,
      builtinAiReady: builtinAiReady,
    );
  }

  final offlineHint = lastSeenSecs != null
      ? 'Mac 上次心跳距今 ${lastSeenSecs}s（已离线或休眠）'
      : '未探测到在线的 Mac Codex 网关或 OSS 中继心跳';
  return AgentCodexStatusSummary(
    kind: (mode == 'codex_only' || !builtinAiReady)
        ? AgentCodexStatusKind.offline
        : AgentCodexStatusKind.fallback,
    pillLabel: builtinAiReady && mode != 'codex_only'
        ? 'Codex 离线 · 内置 $builtinModel'
        : 'Codex 离线',
    headline: 'Mac Codex 当前未连接',
    channelSummary: mode == 'codex_only'
        ? '$offlineHint；当前模式为「仅使用 Codex」，任务将无法执行。'
        : '$offlineHint；当前将自动使用内置多轮智能体（$builtinModel）。',
    settingsTabId: settingsTabId,
    settingsSectionId: settingsSectionId,
    isDesktop: isDesktop,
    modeLabel: modeLabel,
    builtinModel: builtinModel,
    builtinAiReady: builtinAiReady,
  );
}

Future<void> showGlobalAgentHubDialog(
  BuildContext context, {
  String? initialPrompt,
}) async {
  await showReaderQFrostedBottomSheet<void>(
    context: context,
    maxWidth: 720,
    maxHeightFraction: 0.86,
    includeBottomSafePadding: false,
    surfaceKey: const ValueKey('global_agent_hub_sheet'),
    builder: (ctx) => UnifiedAgentHub(
      isGlobalModal: true,
      isSheet: true,
      initialPrompt: initialPrompt,
      onNavigateAway: () => Navigator.of(ctx).pop(),
    ),
  );
}

class UnifiedAgentHub extends ConsumerStatefulWidget {
  final bool isGlobalModal;
  final bool isSheet;
  final String? initialPrompt;
  final VoidCallback? onNavigateAway;

  const UnifiedAgentHub({
    super.key,
    this.isGlobalModal = false,
    this.isSheet = false,
    this.initialPrompt,
    this.onNavigateAway,
  });

  @override
  ConsumerState<UnifiedAgentHub> createState() => _UnifiedAgentHubState();
}

class _UnifiedAgentHubState extends ConsumerState<UnifiedAgentHub> {
  final TextEditingController _inputCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();

  List<AgentSessionModel> _sessions = const [];
  String? _activeSessionId;
  List<AgentMessageModel> _messages = [];
  String _scope = 'auto'; // auto | doc_only | global_library

  bool _isStreaming = false;
  String _streamingMarkdown = '';
  String? _streamingEngineCode;
  String? _streamingEngineLabel;
  List<AgentToolStepModel> _streamingSteps = [];
  void Function()? _cancelStream;
  StreamSubscription<Map<String, dynamic>>? _streamSub;
  bool _isGeneratingQuickAsset = false;

  Map<String, dynamic>? _codexProbeData;
  bool _isProbingCodex = false;
  String? _codexProbeError;
  final ValueNotifier<int> _probeTick = ValueNotifier<int>(0);

  AgentCitationModel? _inspectedCitation;

  @override
  void initState() {
    super.initState();
    if (widget.isGlobalModal) {
      _scope = 'global_library';
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _loadSessionsAndInitialMessages();
      unawaited(_probeCodexStatus());
    });
  }

  @override
  void dispose() {
    _cancelStream?.call();
    _streamSub?.cancel();
    _probeTick.dispose();
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _probeCodexStatus() async {
    if (_isProbingCodex || !ReaderQCoreBridge.instance.isInitialized) return;
    setState(() {
      _isProbingCodex = true;
      _codexProbeError = null;
    });
    _probeTick.value++;
    try {
      final raw = await ReaderQCoreBridge.instance
          .invokeStream('probe_codex_environment', {'force_auto_detect': false})
          .result;
      if (!mounted) return;
      setState(() {
        _codexProbeData =
            raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
        _isProbingCodex = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _codexProbeError = e.toString();
        _isProbingCodex = false;
      });
    }
    _probeTick.value++;
  }

  Future<void> _loadSessionsAndInitialMessages() async {
    if (!ReaderQCoreBridge.instance.isInitialized) return;
    final docId =
        widget.isGlobalModal ? null : ref.read(activeDocumentProvider).selectedId;
    try {
      final raw = await ReaderQCoreBridge.instance.call('list_agent_sessions', {
        'bound_doc_id': docId,
        'limit': 30,
      }) as List<dynamic>;
      if (!mounted) return;
      final list = raw
          .map((e) => AgentSessionModel.fromJson(e as Map<String, dynamic>))
          .toList();
      setState(() {
        _sessions = list;
      });

      // Consume pending prompt first if any!
      final pending = widget.initialPrompt ??
          ref.read(pendingGhostReaderPromptProvider);
      if (pending != null && pending.trim().isNotEmpty) {
        if (widget.initialPrompt == null) {
          ref.read(pendingGhostReaderPromptProvider.notifier).state = null;
        }
        _startNewSession();
        await _sendPrompt(pending.trim());
        return;
      }

      if (_activeSessionId == null && list.isNotEmpty) {
        // Pick most recent session bound to current doc, or leave fresh if none bound
        final matchDoc = docId == null
            ? list.first
            : list.where((s) => s.boundDocId == docId).firstOrNull;
        if (matchDoc != null) {
          await _selectSession(matchDoc.id);
        }
      }
    } catch (_) {}
  }

  Future<void> _selectSession(String sessionId) async {
    try {
      final raw = await ReaderQCoreBridge.instance.call(
        'list_agent_messages',
        {'session_id': sessionId},
      ) as List<dynamic>;
      if (!mounted) return;
      setState(() {
        _activeSessionId = sessionId;
        _messages = raw
            .map((e) => AgentMessageModel.fromJson(e as Map<String, dynamic>))
            .toList();
        _inspectedCitation = null;
      });
      _scrollToBottom();
    } catch (_) {}
  }

  void _startNewSession() {
    if (_isStreaming) return;
    setState(() {
      _activeSessionId = null;
      _messages = [];
      _inspectedCitation = null;
    });
  }

  Future<void> _deleteCurrentSession() async {
    final sid = _activeSessionId;
    if (sid == null || _isStreaming) return;
    await ReaderQCoreBridge.instance
        .call('delete_agent_session', {'session_id': sid});
    setState(() {
      _sessions = _sessions.where((s) => s.id != sid).toList();
      _activeSessionId = null;
      _messages = [];
    });
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent + 120,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _sendPrompt([String? overrideText]) async {
    final q = (overrideText ?? _inputCtrl.text).trim();
    if (q.isEmpty || _isStreaming) return;
    if (overrideText == null) _inputCtrl.clear();

    final sessionId = _activeSessionId ??
        'sess_${DateTime.now().toUtc().microsecondsSinceEpoch}';
    final activeDocId = ref.read(activeDocumentProvider).selectedId;
    final effectiveDocId = _scope == 'global_library' ? null : activeDocId;

    setState(() {
      _activeSessionId = sessionId;
      _inspectedCitation = null;
      _messages = [
        ..._messages,
        AgentMessageModel(
          id: 'tmp_u_${DateTime.now().millisecondsSinceEpoch}',
          sessionId: sessionId,
          role: 'user',
          content: q,
        ),
      ];
      _isStreaming = true;
      _streamingMarkdown = '';
      _streamingEngineCode = null;
      _streamingEngineLabel = null;
      _streamingSteps = [];
    });
    _scrollToBottom();

    try {
      final allowAutoVisual = ref.read(settingsProvider).agentAutoVisual;
      final task = ReaderQCoreBridge.instance.invokeStream('stream_agent_rag', {
        'session_id': sessionId,
        'document_id': effectiveDocId,
        'scope': _scope,
        'question': q,
        'allow_auto_visual': allowAutoVisual,
      });
      _cancelStream = task.cancel;

      _streamSub = task.events.listen((evt) {
        if (!mounted) return;
        final kind = (evt['event'] ?? '').toString();
        if (kind == 'engine_selected') {
          setState(() {
            _streamingEngineCode = evt['engine']?.toString();
            _streamingEngineLabel = evt['label']?.toString();
          });
        } else if (kind == 'chunk') {
          final cleaned = sanitizeAgentDisplayMarkdown(
            (evt['text'] ?? '').toString(),
            forStreaming: true,
          );
          if (cleaned.isNotEmpty) {
            setState(() {
              _streamingMarkdown = cleaned;
            });
            _scrollToBottom();
          }
        } else if (kind == 'tool_step') {
          final stepMap = evt['step'] as Map<String, dynamic>?;
          if (stepMap != null) {
            final step = AgentToolStepModel.fromJson(stepMap);
            setState(() {
              final idx =
                  _streamingSteps.indexWhere((s) => s.stepId == step.stepId);
              if (idx >= 0) {
                _streamingSteps[idx] = step;
              } else {
                _streamingSteps = [..._streamingSteps, step];
              }
            });
          }
        }
      });

      final finalRaw = await task.result as Map<String, dynamic>;
      if (!mounted) return;
      final assistantMsg = AgentMessageModel.fromJson(finalRaw);
      setState(() {
        _messages = [..._messages, assistantMsg];
        _isStreaming = false;
        _streamingMarkdown = '';
        _streamingEngineCode = null;
        _streamingEngineLabel = null;
        _streamingSteps = [];
      });
      unawaited(_refreshSessionsListSilently());
      _scrollToBottom();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _messages = [
          ..._messages,
          AgentMessageModel(
            id: 'err_${DateTime.now().millisecondsSinceEpoch}',
            sessionId: sessionId,
            role: 'assistant',
            content: '智能体执行遇到问题：$e',
            isError: true,
          ),
        ];
        _isStreaming = false;
        _streamingEngineCode = null;
        _streamingEngineLabel = null;
      });
    } finally {
      await _streamSub?.cancel();
      _streamSub = null;
      _cancelStream = null;
    }
  }

  Future<void> _refreshSessionsListSilently() async {
    final docId =
        widget.isGlobalModal ? null : ref.read(activeDocumentProvider).selectedId;
    try {
      final raw = await ReaderQCoreBridge.instance.call('list_agent_sessions', {
        'bound_doc_id': docId,
        'limit': 30,
      }) as List<dynamic>;
      if (!mounted) return;
      setState(() {
        _sessions = raw
            .map((e) => AgentSessionModel.fromJson(e as Map<String, dynamic>))
            .toList();
      });
    } catch (_) {}
  }

  Future<void> _generateArticleVisualDiagram() async {
    final doc = ref.read(activeDocumentProvider).doc;
    if (doc == null || _isGeneratingQuickAsset || _isStreaming) return;
    ReaderHaptics.lightTap();
    final sessionId = _activeSessionId ??
        'sess_${DateTime.now().toUtc().microsecondsSinceEpoch}';
    final userBubble = '🎨 请提炼《${doc.meta.title}》的核心概念架构并绘制超清中文逻辑图解';

    setState(() {
      _activeSessionId = sessionId;
      _inspectedCitation = null;
      _isGeneratingQuickAsset = true;
      _isStreaming = true;
      _streamingMarkdown = '';
      _streamingSteps = [
        const AgentToolStepModel(
          stepId: 'vis_analyze',
          toolName: 'analyze',
          label: '📖 正在启动视觉架构师，准备精读全文…',
          status: 'running',
        ),
      ];
      _messages = [
        ..._messages,
        AgentMessageModel(
          id: 'tmp_vis_u_${DateTime.now().millisecondsSinceEpoch}',
          sessionId: sessionId,
          role: 'user',
          content: userBubble,
        ),
      ];
    });
    _scrollToBottom();

    try {
      final task =
          ReaderQCoreBridge.instance.invokeStream('generate_visual_asset', {
        'document_id': doc.meta.id,
        'document_title': doc.meta.title,
        'session_id': sessionId,
        'user_bubble_text': userBubble,
        'asset_type': 'diagram',
        'title': '${doc.meta.title} · 核心概念架构图解',
        'context_text': doc.plainText.length > 4000
            ? doc.plainText.substring(0, 4000)
            : doc.plainText,
        'user_prompt': '提炼本文最核心的概念架构、因果链路与关键结论，绘制高清中文结构图解',
      });
      _cancelStream = task.cancel;
      await _streamSub?.cancel();
      _streamSub = task.events.listen((evt) {
        if (!mounted) return;
        if (evt['event'] == 'tool_step') {
          final stepMap = evt['step'] as Map<String, dynamic>?;
          if (stepMap != null) {
            final step = AgentToolStepModel.fromJson(stepMap);
            setState(() {
              final idx =
                  _streamingSteps.indexWhere((s) => s.stepId == step.stepId);
              if (idx >= 0) {
                _streamingSteps[idx] = step;
              } else {
                _streamingSteps = [..._streamingSteps, step];
              }
            });
            _scrollToBottom();
          }
        }
      });

      final res = await task.result as Map<String, dynamic>;
      if (!mounted) return;
      final asset = GeneratedAssetModel.fromJson(res);
      final finishedSteps = List<AgentToolStepModel>.from(_streamingSteps);
      setState(() {
        _isGeneratingQuickAsset = false;
        _isStreaming = false;
        _streamingSteps = [];
        _messages = [
          ..._messages,
          AgentMessageModel(
            id: 'vis_${asset.id}',
            sessionId: sessionId,
            role: 'assistant',
            content:
                '已通过 Codex image-2 为你生成《${doc.meta.title}》的全彩高清图解（支持放大预览、下载保存到本机/相册、存入划线笔记或复制 OSS 链接）：',
            toolSteps: finishedSteps,
            generatedAssets: [asset],
          ),
        ];
      });
      unawaited(_refreshSessionsListSilently());
      _scrollToBottom();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isGeneratingQuickAsset = false;
        _isStreaming = false;
        _streamingSteps = [];
        _messages = [
          ..._messages,
          AgentMessageModel(
            id: 'err_vis_${DateTime.now().millisecondsSinceEpoch}',
            sessionId: sessionId,
            role: 'assistant',
            content: '生成概念图解遇到问题：$e',
            isError: true,
          ),
        ];
      });
      _scrollToBottom();
    } finally {
      await _streamSub?.cancel();
      _streamSub = null;
      _cancelStream = null;
    }
  }

  Future<void> _jumpToCitationSource(AgentCitationModel cite) async {
    ReaderHaptics.lightTap();
    final curDocId = ref.read(activeDocumentProvider).selectedId;

    if (cite.documentId.isEmpty && cite.sourceUrl != null) {
      final uri = Uri.tryParse(cite.sourceUrl!);
      if (uri != null) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
      return;
    }

    if (cite.documentId == curDocId && curDocId != null) {
      ref.read(pendingJumpHighlightRequestProvider.notifier).state = (
        docId: cite.documentId,
        highlightId: cite.highlightId ?? '',
        isAiBlog: cite.sourceType == 'blog',
        quoteText: cite.quote,
        charOffset: cite.charStart,
        tick: DateTime.now().microsecondsSinceEpoch,
      );
    } else if (cite.documentId.isNotEmpty) {
      await ref.read(activeDocumentProvider.notifier).selectDocument(
        cite.documentId,
        jumpToOffset: cite.charStart,
        seedMeta: {
          'title': cite.documentTitle,
          if (cite.sourceUrl != null) 'source_url': cite.sourceUrl,
        },
      );
    }

    if (widget.isGlobalModal || widget.isSheet) {
      widget.onNavigateAway?.call();
    }
  }

  void _handleInlineMarkdownLinkTap(
    String url,
    String label,
    List<AgentCitationModel> citations,
  ) {
    if (url == 'rqcite://external') {
      showSafeReaderToast(
        context,
        '🌐 该段落包含智能体基于通用背景知识的推演补充（已与你的 Readwise 库内证据严格隔离）',
      );
      return;
    }
    if (url.startsWith('rqcite://')) {
      final cid = url.substring('rqcite://'.length).trim();
      final match = citations.where((c) => c.citeId == cid).firstOrNull;
      if (match != null) {
        ReaderHaptics.selectionTick();
        setState(() {
          _inspectedCitation =
              _inspectedCitation?.citeId == match.citeId ? null : match;
        });
      }
      return;
    }
    final uri = Uri.tryParse(url);
    if (uri != null) {
      launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
    final activeDoc = ref.watch(activeDocumentProvider).doc;

    ref.listen<String?>(pendingGhostReaderPromptProvider, (_, next) {
      if (!widget.isGlobalModal && next != null && next.trim().isNotEmpty) {
        ref.read(pendingGhostReaderPromptProvider.notifier).state = null;
        _sendPrompt(next.trim());
      }
    });

    return Column(
      children: [
        // Top Header: Session Switcher + Scope Capsule + New Chat
        Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 10, 9),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: palette.border)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(LucideIcons.sparkles, size: 16, color: palette.accent),
                  const SizedBox(width: 7),
                  Expanded(
                    child: PopupMenuButton<String>(
                      tooltip: '切换历史智能体会话',
                      color: palette.surface,
                      onSelected: (val) {
                        if (val == '__new__') {
                          _startNewSession();
                        } else {
                          _selectSession(val);
                        }
                      },
                      itemBuilder: (_) => [
                        const PopupMenuItem<String>(
                          value: '__new__',
                          child: Row(
                            children: [
                              Icon(LucideIcons.plus, size: 14),
                              SizedBox(width: 8),
                              Text('开启全新智能体会话',
                                  style: TextStyle(fontSize: 13)),
                            ],
                          ),
                        ),
                        if (_sessions.isNotEmpty) const PopupMenuDivider(),
                        for (final s in _sessions)
                          PopupMenuItem<String>(
                            value: s.id,
                            child: Text(
                              '${s.pinned ? "📌 " : ""}${s.title}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: s.id == _activeSessionId
                                    ? FontWeight.w700
                                    : FontWeight.w400,
                              ),
                            ),
                          ),
                      ],
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              _sessions
                                      .where((s) => s.id == _activeSessionId)
                                      .firstOrNull
                                      ?.title ??
                                  (widget.isGlobalModal
                                      ? '全库 RAG 智能体工作台'
                                      : 'ReaderQ 智能体导师'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: palette.textPrimary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(LucideIcons.chevronDown,
                              size: 14, color: palette.textSecondary),
                        ],
                      ),
                    ),
                  ),
                  if (_activeSessionId != null)
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: '清空删除此会话',
                      onPressed: _deleteCurrentSession,
                      icon: Icon(LucideIcons.trash2,
                          size: 14, color: palette.textMuted),
                    ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: '新对话',
                    onPressed: _startNewSession,
                    icon: Icon(LucideIcons.messageSquarePlus,
                        size: 15, color: palette.textSecondary),
                  ),
                  if (widget.isGlobalModal)
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: widget.onNavigateAway,
                      icon: Icon(LucideIcons.x,
                          size: 16, color: palette.textSecondary),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              // Live Codex Connection & Engine Status Pill
              _buildCodexStatusPill(palette),
              const SizedBox(height: 6),
              // Scope Selector Pills
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final sc in [
                      if (activeDoc != null && !widget.isGlobalModal)
                        ('auto', '全域协同（本文 + Readwise MCP）'),
                      if (activeDoc != null && !widget.isGlobalModal)
                        ('doc_only', '仅当前正文'),
                      ('global_library', '跨全库 RAG 检索'),
                    ])
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(999),
                          onTap: () => setState(() => _scope = sc.$1),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 9, vertical: 3.5),
                            decoration: BoxDecoration(
                              color: _scope == sc.$1
                                  ? palette.accentSoft
                                  : palette.surfaceElevated,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: _scope == sc.$1
                                    ? palette.accent.withValues(alpha: 0.55)
                                    : palette.border,
                              ),
                            ),
                            child: Text(
                              sc.$2,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: _scope == sc.$1
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: _scope == sc.$1
                                    ? palette.accent
                                    : palette.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),

        // Messages & Empty Quick-Start Stage
        Expanded(
          child: _messages.isEmpty && !_isStreaming
              ? _buildEmptyWelcome(palette, activeDoc)
              : ListView(
                  controller: _scrollCtrl,
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
                  children: [
                    for (final m in _messages)
                      _buildMessageBubble(palette, m),
                    if (_isStreaming) _buildStreamingBubble(palette),
                  ],
                ),
        ),

        // Interactive Citation Provenance Drawer (when user taps any `[📄1]` pill)
        if (_inspectedCitation != null)
          _buildCitationInspectorCard(palette, _inspectedCitation!),

        // Bottom Input Composer
        Container(
          padding: EdgeInsets.fromLTRB(
            12,
            7,
            12,
            8 +
                (widget.isSheet
                    ? (MediaQuery.paddingOf(context).bottom > 8
                        ? MediaQuery.paddingOf(context).bottom
                        : 8.0)
                    : 0),
          ),
          decoration: BoxDecoration(
            color: widget.isSheet
                ? palette.surfaceElevated.withValues(alpha: 0.45)
                : palette.surface,
            border: Border(top: BorderSide(color: palette.border)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      Builder(
                        builder: (context) {
                          final autoVisualOn =
                              ref.watch(settingsProvider).agentAutoVisual;
                          return Tooltip(
                            message: autoVisualOn
                                ? '已开启智能主动配图：遇到架构分层、工作流或对比矩阵时将自动调用 Codex image-2 绘制配套中文示意图'
                                : '默认仅在您提问要求画图/示意图时生图；点击开启后智能体将按回答复杂度主动配图',
                            child: InkWell(
                              borderRadius: BorderRadius.circular(999),
                              onTap: () {
                                ReaderHaptics.selectionTick();
                                unawaited(
                                  ref
                                      .read(settingsProvider.notifier)
                                      .updateMap({
                                    'agent_auto_visual':
                                        (!autoVisualOn).toString(),
                                  }),
                                );
                              },
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 160),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 9,
                                  vertical: 3.5,
                                ),
                                decoration: BoxDecoration(
                                  color: autoVisualOn
                                      ? palette.accentSoft
                                      : palette.surfaceElevated,
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: autoVisualOn
                                        ? palette.accent.withValues(alpha: 0.65)
                                        : palette.border,
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      LucideIcons.palette,
                                      size: 12.5,
                                      color: autoVisualOn
                                          ? palette.accent
                                          : palette.textSecondary,
                                    ),
                                    const SizedBox(width: 4.5),
                                    Text(
                                      autoVisualOn ? '按需配图 · 已开启' : '按需配图',
                                      style: TextStyle(
                                        fontSize: 11.2,
                                        fontWeight: autoVisualOn
                                            ? FontWeight.w700
                                            : FontWeight.w500,
                                        color: autoVisualOn
                                            ? palette.accent
                                            : palette.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                      if (activeDoc != null && !widget.isGlobalModal) ...[
                        const SizedBox(width: 6),
                        InkWell(
                          borderRadius: BorderRadius.circular(999),
                          onTap: _isGeneratingQuickAsset
                              ? null
                              : _generateArticleVisualDiagram,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 3.5,
                            ),
                            decoration: BoxDecoration(
                              color: palette.surfaceElevated,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(color: palette.border),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (_isGeneratingQuickAsset)
                                  SizedBox(
                                    width: 11,
                                    height: 11,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 1.8,
                                      color: palette.accent,
                                    ),
                                  )
                                else
                                  Icon(
                                    LucideIcons.imagePlus,
                                    size: 12.5,
                                    color: palette.accent,
                                  ),
                                const SizedBox(width: 4.5),
                                Text(
                                  '一键图解本文',
                                  style: TextStyle(
                                    fontSize: 11.2,
                                    fontWeight: FontWeight.w500,
                                    color: palette.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _inputCtrl,
                      minLines: 1,
                      maxLines: 4,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _sendPrompt(),
                      style:
                          TextStyle(fontSize: 13.5, color: palette.textPrimary),
                      decoration: InputDecoration(
                        hintText: activeDoc != null &&
                                _scope != 'global_library'
                            ? '向 Codex / Readwise 知识库提问（支持溯源与画图）…'
                            : '跨全库划线与历史文章提问（句句可溯源）…',
                        hintStyle:
                            TextStyle(fontSize: 12.5, color: palette.textMuted),
                        filled: true,
                        fillColor: palette.surfaceElevated,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 10),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(color: palette.border),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(color: palette.border),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  if (_isStreaming)
                    IconButton.filledTonal(
                      tooltip: '停止生成',
                      onPressed: () => _cancelStream?.call(),
                      icon: const Icon(LucideIcons.square, size: 15),
                    )
                  else
                    IconButton.filled(
                      style: IconButton.styleFrom(
                          backgroundColor: palette.accent),
                      onPressed: _sendPrompt,
                      icon: const Icon(LucideIcons.arrowUp,
                          size: 16, color: Colors.white),
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyWelcome(ReaderPalette palette, DocumentFull? doc) {
    final prompts = doc != null && _scope != 'global_library'
        ? <({IconData icon, String label, String prompt})>[
            (
              icon: LucideIcons.listTree,
              label: '提炼核心论点（带段落溯源）',
              prompt: '请提炼本文的核心论点、关键证据链与最重要结论，并为每处论据附上精确段落溯源角标。',
            ),
            (
              icon: LucideIcons.gitCompareArrows,
              label: '串联 Readwise 历史文章与高亮',
              prompt: '请检索我的 Readwise 历史文章与划线笔记，找出与本文观点相呼应或相冲突的过往积累并对比溯源。',
            ),
            (
              icon: LucideIcons.briefcase,
              label: '结合我的研究与工作课题深挖启发',
              prompt: '请结合我当前活跃的研究与工作课题，分析本文中哪些方法论、细节或结论能直接迁移应用到我的工作中？',
            ),
          ]
        : <({IconData icon, String label, String prompt})>[
            (
              icon: LucideIcons.library,
              label: '跨全库主题综述与原句溯源',
              prompt: '请结合我最近的研究与工作课题，检索我整个 Readwise 知识库与历史划线中最有价值的洞见并做带溯源的结构化综述。',
            ),
            (
              icon: LucideIcons.sparkles,
              label: '挖掘收藏库中未充分消化的高价值想法',
              prompt: '请检索我的划线笔记与收藏文档，帮我找出 3 组彼此存在深层联系但尚未串联起来的核心观点，并附上出处。',
            ),
          ];

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Container(
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            color: palette.surfaceElevated.withValues(alpha: 0.62),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: palette.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(LucideIcons.bot, size: 18, color: palette.accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Codex × Readwise MCP 可溯源智能体',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: palette.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '支持联动当前正文、历史划线与 Readwise 官方 MCP 跨库问答；点击回答中的 [📄1] 角标即可核验原句并一键跨篇闪烁定位。',
                style: TextStyle(
                  fontSize: 12,
                  height: 1.45,
                  color: palette.textSecondary,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        for (final p in prompts)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => _sendPrompt(p.prompt),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: palette.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: palette.border),
                ),
                child: Row(
                  children: [
                    Icon(p.icon, size: 15, color: palette.accent),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        p.label,
                        style: TextStyle(
                          fontSize: 12.8,
                          fontWeight: FontWeight.w600,
                          color: palette.textPrimary,
                        ),
                      ),
                    ),
                    Icon(LucideIcons.arrowUpRight,
                        size: 14, color: palette.textMuted),
                  ],
                ),
              ),
            ),
          ),
        if (doc != null && !widget.isGlobalModal) ...[
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _isGeneratingQuickAsset
                      ? null
                      : _generateArticleVisualDiagram,
                  icon: const Icon(LucideIcons.imagePlus, size: 14),
                  label: const Text('生成概念图解',
                      style: TextStyle(fontSize: 12)),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () {
                    ref.read(pendingOpenQuestDocIdProvider.notifier).state =
                        doc.meta.id;
                  },
                  icon: const Icon(LucideIcons.swords, size: 14),
                  label: const Text('文章闯关挑战',
                      style: TextStyle(fontSize: 12)),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildToolStepsTrace(
    ReaderPalette palette,
    List<AgentToolStepModel> steps, {
    bool initiallyExpanded = false,
  }) {
    if (steps.isEmpty) return const SizedBox.shrink();
    final runningCount = steps.where((s) => s.status == 'running').length;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: palette.surfaceElevated,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: palette.border),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: initiallyExpanded || runningCount > 0,
          tilePadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
          visualDensity: VisualDensity.compact,
          leading: runningCount > 0
              ? SizedBox(
                  width: 13,
                  height: 13,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: palette.accent),
                )
              : Icon(LucideIcons.cpu, size: 14, color: palette.accent),
          title: Text(
            runningCount > 0
                ? '智能体正在调用工具链 (${steps.length} 步)…'
                : '已完成 ${steps.length} 步工具与 MCP 协同检索',
            style: TextStyle(
              fontSize: 11.8,
              fontWeight: FontWeight.w600,
              color: palette.textSecondary,
            ),
          ),
          childrenPadding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
          children: [
            for (final s in steps)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      s.status == 'running'
                          ? LucideIcons.loader
                          : (s.status == 'error'
                              ? LucideIcons.circleAlert
                              : LucideIcons.check),
                      size: 12.5,
                      color: s.status == 'error'
                          ? const Color(0xFFEF4444)
                          : const Color(0xFF10B981),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '${s.label}${s.durationMs != null ? " (${s.durationMs}ms)" : ""}',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: palette.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Color _statusDotColor(AgentCodexStatusKind kind) {
    return switch (kind) {
      AgentCodexStatusKind.connected => const Color(0xFF10B981),
      AgentCodexStatusKind.fallback => const Color(0xFFF59E0B),
      AgentCodexStatusKind.offline => const Color(0xFFEF4444),
      AgentCodexStatusKind.probing => const Color(0xFF6B7280),
    };
  }

  Widget _buildCodexStatusPill(ReaderPalette palette) {
    final settings = ref.watch(settingsProvider);
    final summary = resolveCodexStatusSummary(
      probeData: _codexProbeData,
      isProbing: _isProbingCodex,
      probeError: _codexProbeError,
      settings: settings,
    );
    final dotColor = _statusDotColor(summary.kind);

    return Align(
      alignment: Alignment.centerLeft,
      child: InkWell(
        key: const ValueKey('agent_codex_status_pill'),
        borderRadius: BorderRadius.circular(999),
        onTap: () => _showCodexDiagnosticSheet(palette),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
          decoration: BoxDecoration(
            color: dotColor.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: dotColor.withValues(alpha: 0.38)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (summary.kind == AgentCodexStatusKind.probing)
                SizedBox(
                  width: 9,
                  height: 9,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.6,
                    color: dotColor,
                  ),
                )
              else
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: dotColor,
                    shape: BoxShape.circle,
                  ),
                ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  summary.pillLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: palette.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                LucideIcons.chevronRight,
                size: 12,
                color: palette.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDiagRow(
    ReaderPalette palette,
    String label,
    String value, {
    Color? valueColor,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 96,
            child: Text(
              label,
              style: TextStyle(fontSize: 12, color: palette.textMuted),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: valueColor ?? palette.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showCodexDiagnosticSheet(ReaderPalette palette) async {
    ReaderHaptics.selectionTick();
    await showReaderQFrostedBottomSheet<void>(
      context: context,
      maxWidth: 460,
      maxHeightFraction: 0.72,
      surfaceKey: const ValueKey('agent_codex_diag_sheet'),
      builder: (sheetCtx) => ValueListenableBuilder<int>(
        valueListenable: _probeTick,
        builder: (_, __, ___) {
          final settings = ref.read(settingsProvider);
          final summary = resolveCodexStatusSummary(
            probeData: _codexProbeData,
            isProbing: _isProbingCodex,
            probeError: _codexProbeError,
            settings: settings,
          );
          final dotColor = _statusDotColor(summary.kind);
          final data = _codexProbeData;
          final latencyMs = (data?['latency_ms'] as num?)?.toInt();
          final lastSeenSecs = (data?['mac_last_seen_secs'] as num?)?.toInt();
          final activeChannel = (data?['active_channel'] ?? 'offline').toString();
          final codexAvailable = data?['codex_available'] == true;
          final mcpOk = data?['readwise_mcp_registered'] == true;
          final gwRunning = data?['gateway_running'] == true;
          final ossOnline = data?['oss_relay_online'] == true;

          return Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          color: dotColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          summary.headline,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: palette.textPrimary,
                          ),
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        onPressed: () => Navigator.of(sheetCtx).pop(),
                        icon: Icon(
                          LucideIcons.x,
                          size: 16,
                          color: palette.textSecondary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    summary.channelSummary,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.45,
                      color: palette.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: palette.surfaceElevated,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: palette.border),
                    ),
                    child: Column(
                      children: [
                        _buildDiagRow(palette, '调度模式', summary.modeLabel),
                        if (summary.isDesktop) ...[
                          _buildDiagRow(
                            palette,
                            '本机 Codex',
                            codexAvailable
                                ? (data?['version']?.toString() ?? '已就绪')
                                : '未检测到',
                            valueColor: codexAvailable
                                ? const Color(0xFF10B981)
                                : const Color(0xFFF59E0B),
                          ),
                          _buildDiagRow(
                            palette,
                            'Readwise MCP',
                            mcpOk ? '已挂载' : '未挂载',
                            valueColor: mcpOk
                                ? const Color(0xFF10B981)
                                : palette.textSecondary,
                          ),
                          _buildDiagRow(
                            palette,
                            '桌面网关',
                            gwRunning ? '运行中' : '未运行',
                          ),
                        ] else ...[
                          _buildDiagRow(
                            palette,
                            '当前直连通道',
                            switch (activeChannel) {
                              'lan_direct' =>
                                '局域网直连${latencyMs != null ? " (${latencyMs}ms)" : ""}',
                              'tailscale_direct' =>
                                'Tailscale 专网${latencyMs != null ? " (${latencyMs}ms)" : ""}',
                              'oss_relay' => '5G OSS 加密中继',
                              _ => '未连接（离线）',
                            },
                            valueColor: activeChannel == 'offline'
                                ? const Color(0xFFEF4444)
                                : const Color(0xFF10B981),
                          ),
                          _buildDiagRow(
                            palette,
                            'OSS 5G 中继',
                            ossOnline
                                ? '在线${lastSeenSecs != null ? "（心跳 ${lastSeenSecs}s 前）" : ""}'
                                : (lastSeenSecs != null
                                    ? '离线（上次心跳 ${lastSeenSecs}s 前）'
                                    : '未检测到在线信标'),
                          ),
                        ],
                        _buildDiagRow(
                          palette,
                          '回落内置模型',
                          '${summary.builtinModel}（${summary.builtinAiReady ? "API Key 已就绪" : "未配置 Key"}）',
                          valueColor: summary.builtinAiReady
                              ? palette.textPrimary
                              : const Color(0xFFEF4444),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          key: const ValueKey('agent_codex_diag_retest_btn'),
                          onPressed: _isProbingCodex ? null : _probeCodexStatus,
                          icon: _isProbingCodex
                              ? SizedBox(
                                  width: 13,
                                  height: 13,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 1.8,
                                    color: palette.accent,
                                  ),
                                )
                              : const Icon(LucideIcons.refreshCw, size: 14),
                          label: Text(_isProbingCodex ? '检测中…' : '立即重测'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton.icon(
                          key: const ValueKey('agent_codex_diag_settings_btn'),
                          style: FilledButton.styleFrom(
                            backgroundColor: palette.accent,
                            foregroundColor: Colors.white,
                          ),
                          onPressed: () {
                            Navigator.of(sheetCtx).pop();
                            widget.onNavigateAway?.call();
                            ref.read(rightInspectorTabProvider.notifier).state =
                                null;
                            ref
                                .read(activeDocumentProvider.notifier)
                                .selectDocument(null);
                            ref
                                .read(pendingSettingsTargetProvider.notifier)
                                .state = (
                              tabId: summary.settingsTabId,
                              sectionId: summary.settingsSectionId,
                            );
                            ref
                                .read(workspaceFilterProvider.notifier)
                                .update((s) => s.copyWith(navTab: 'settings'));
                          },
                          icon: const Icon(LucideIcons.settings, size: 14),
                          label: const Text('前往智能体设置'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildMessageBubble(ReaderPalette palette, AgentMessageModel msg) {
    final isUser = msg.role == 'user';
    final settings = ref.watch(settingsProvider);
    if (isUser) {
      return Align(
        alignment: Alignment.centerRight,
        child: Container(
          margin: const EdgeInsets.only(bottom: 12, left: 28),
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9.5),
          decoration: BoxDecoration(
            color: palette.accent,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Text(
            msg.content,
            style: const TextStyle(
              fontSize: 13.5,
              height: 1.48,
              color: Colors.white,
            ),
          ),
        ),
      );
    }

    final displayMarkdown = sanitizeAgentDisplayMarkdown(msg.content);

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: msg.isError
            ? const Color(0xFFEF4444).withValues(alpha: 0.08)
            : palette.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: msg.isError
              ? const Color(0xFFEF4444).withValues(alpha: 0.4)
              : palette.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (msg.toolSteps.isNotEmpty)
            _buildToolStepsTrace(palette, msg.toolSteps),
          NativeMarkdownView(
            markdown: displayMarkdown,
            palette: palette,
            baseFontSize: 13.5,
            onLinkTap: (url, label) =>
                _handleInlineMarkdownLinkTap(url, label, msg.citations),
          ),
          for (final asset in msg.generatedAssets)
            AgentVisualCard(asset: asset, compact: !widget.isGlobalModal),
          if (msg.citations.isNotEmpty) ...[
            const SizedBox(height: 10),
            Divider(height: 1, color: palette.border),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final c in msg.citations)
                  InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => setState(() {
                      _inspectedCitation =
                          _inspectedCitation?.citeId == c.citeId ? null : c;
                    }),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: _inspectedCitation?.citeId == c.citeId
                            ? palette.accentSoft
                            : palette.surfaceElevated,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: _inspectedCitation?.citeId == c.citeId
                              ? palette.accent
                              : palette.border,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            c.verified
                                ? LucideIcons.badgeCheck
                                : LucideIcons.fileText,
                            size: 12,
                            color: c.verified
                                ? const Color(0xFF10B981)
                                : palette.accent,
                          ),
                          const SizedBox(width: 4),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 185),
                            child: Text(
                              '[${c.citeId}] ${c.documentTitle}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.2,
                                fontWeight: FontWeight.w600,
                                color: palette.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ],
          if (msg.engineUsed.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              formatAgentEngineFooterLabel(
                msg.engineUsed,
                builtinModel: settings.openaiModel,
              ),
              style: TextStyle(fontSize: 10.5, color: palette.textMuted),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildStreamingBubble(ReaderPalette palette) {
    final isCodexEngine = _streamingEngineCode != null &&
        _streamingEngineCode != 'rust_builtin';
    final badgeColor = _streamingEngineCode == null
        ? palette.textMuted
        : (isCodexEngine ? const Color(0xFF10B981) : const Color(0xFFF59E0B));
    final badgeText = _streamingEngineLabel?.trim().isNotEmpty == true
        ? '${isCodexEngine ? "⚡" : "🤖"} 本轮由 ${_streamingEngineLabel!.trim()} 驱动'
        : '⏳ 正在协商最佳智能体引擎…';

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: palette.accent.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: badgeColor.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: badgeColor.withValues(alpha: 0.35)),
              ),
              child: Text(
                badgeText,
                style: TextStyle(
                  fontSize: 10.8,
                  fontWeight: FontWeight.w600,
                  color: badgeColor,
                ),
              ),
            ),
          ),
          _buildToolStepsTrace(palette, _streamingSteps,
              initiallyExpanded: true),
          if (_streamingMarkdown.isEmpty)
            Row(
              children: [
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: palette.accent),
                ),
                const SizedBox(width: 8),
                Text(
                  '正在跨库检索并组织可溯源回答…',
                  style:
                      TextStyle(fontSize: 12.5, color: palette.textSecondary),
                ),
              ],
            )
          else
            NativeMarkdownView(
              markdown: _streamingMarkdown,
              palette: palette,
              baseFontSize: 13.5,
              selectable: false,
            ),
        ],
      ),
    );
  }

  Widget _buildCitationInspectorCard(
    ReaderPalette palette,
    AgentCitationModel cite,
  ) {
    return Container(
      margin: const EdgeInsets.fromLTRB(10, 0, 10, 8),
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: palette.surfaceElevated,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.accent.withValues(alpha: 0.65)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                cite.verified ? LucideIcons.shieldCheck : LucideIcons.quote,
                size: 14,
                color: const Color(0xFF10B981),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '溯源 [${cite.citeId}] · 《${cite.documentTitle}》${cite.blockIndex != null ? " · 第 ${cite.blockIndex! + 1} 段" : ""}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: palette.textPrimary,
                  ),
                ),
              ),
              InkWell(
                onTap: () => setState(() => _inspectedCitation = null),
                child: Icon(LucideIcons.x, size: 14, color: palette.textMuted),
              ),
            ],
          ),
          if (cite.quote.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              '“${cite.quote.trim()}”',
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                height: 1.45,
                color: palette.textSecondary,
                fontStyle: FontStyle.italic,
              ),
            ),
          ],
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: () => _jumpToCitationSource(cite),
                icon: const Icon(LucideIcons.locateFixed, size: 13),
                label: const Text(
                  '跳转原文并闪烁定位',
                  style: TextStyle(fontSize: 11.8),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
