import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:readerq_ffi/readerq_ffi.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../models/reader_models.dart';
import '../../services/reader_haptics.dart';
import '../../state/app_providers.dart';
import '../../theme/reader_theme.dart';
import '../common/masterpiece_glass.dart';
import '../common/safe_toast.dart';
import 'specialized_model_selectors.dart';

enum AgentSettingsPanelMode {
  aiCodexAndVision,
  agentMcpAndWork,
  remoteTailscaleGateway,
}

typedef SectionAnchorBuilder = Widget Function(String sectionId, Widget child);

class AgentSettingsTab extends ConsumerStatefulWidget {
  final AgentSettingsPanelMode mode;
  final SectionAnchorBuilder? wrapSection;
  final TextEditingController? sharedOpenaiBaseUrlCtrl;
  final TextEditingController? sharedOpenaiApiKeyCtrl;

  const AgentSettingsTab({
    super.key,
    this.mode = AgentSettingsPanelMode.agentMcpAndWork,
    this.wrapSection,
    this.sharedOpenaiBaseUrlCtrl,
    this.sharedOpenaiApiKeyCtrl,
  });

  @override
  ConsumerState<AgentSettingsTab> createState() => _AgentSettingsTabState();
}

class _AgentSettingsTabState extends ConsumerState<AgentSettingsTab> {
  Map<String, dynamic>? _probeData;
  bool _isProbing = false;
  bool _isAutoDetectingPath = false;
  bool _isTestingBridge = false;
  bool _isSettingUpMcp = false;
  bool _isSaving = false;
  String? _bannerMsg;
  bool _bannerIsError = false;
  bool _obscureGatewayToken = true;
  bool _obscureImageKey = true;

  late final TextEditingController _codexPathCtrl;
  late final TextEditingController _codexModelCtrl;
  late final TextEditingController _gatewayPortCtrl;
  late final TextEditingController _gatewayTokenCtrl;
  late final TextEditingController _mobileGatewayUrlCtrl;
  late final TextEditingController _tailscaleGatewayUrlCtrl;
  late final TextEditingController _imageBaseUrlCtrl;
  late final TextEditingController _imageApiKeyCtrl;
  late final TextEditingController _imageModelCtrl;
  late final TextEditingController _fallbackOpenaiBaseCtrl;
  late final TextEditingController _fallbackOpenaiKeyCtrl;

  String _agentMode = 'auto';
  bool _desktopGatewayEnabled = true;
  bool _ossRelayEnabled = true;
  List<String> _watchDirs = [];
  bool _scanCodexHistory = true;
  bool _useExternalMcp = true;
  int _refreshHours = 6;
  bool _autoReadingHints = true;
  String _imageProvider = 'auto';
  bool _imageReuseAiConfig = true;

  bool get _isDesktop =>
      !kIsWeb && (Platform.isMacOS || Platform.isWindows || Platform.isLinux);

  @override
  void initState() {
    super.initState();
    final s = ref.read(settingsProvider);
    _codexPathCtrl = TextEditingController(text: s.codexCliPath ?? '');
    _codexModelCtrl = TextEditingController(text: s.codexModel ?? '');
    _gatewayPortCtrl =
        TextEditingController(text: s.desktopGatewayPort.toString());
    _gatewayTokenCtrl =
        TextEditingController(text: s.desktopGatewayToken ?? '');
    _mobileGatewayUrlCtrl = TextEditingController(
      text: _cleanFakeTunUrl(s.mobileGatewayUrl ?? ''),
    );
    _tailscaleGatewayUrlCtrl =
        TextEditingController(text: s.tailscaleGatewayUrl ?? '');
    _imageBaseUrlCtrl = TextEditingController(text: s.imageBaseUrl ?? '');
    _imageApiKeyCtrl = TextEditingController(text: s.imageApiKey ?? '');
    _imageModelCtrl = TextEditingController(text: s.imageModel);
    _fallbackOpenaiBaseCtrl = TextEditingController(text: s.openaiBaseUrl);
    _fallbackOpenaiKeyCtrl =
        TextEditingController(text: s.openaiApiKey ?? '');

    _hydrateStateFromSettings(s);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _probeEnvironment();
    });
  }

  String _cleanFakeTunUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.contains('198.18.') || trimmed.contains('198.19.')) {
      return '';
    }
    return trimmed;
  }

  void _hydrateStateFromSettings(AppSettings s) {
    _agentMode = s.agentMode;
    _desktopGatewayEnabled = s.desktopGatewayEnabled;
    _ossRelayEnabled = s.ossRelayEnabled;
    _watchDirs = List<String>.from(s.workWatchDirs);
    _scanCodexHistory = s.workScanCodexHistory;
    _useExternalMcp = s.workUseExternalMcp;
    _refreshHours = s.workRefreshIntervalHours;
    _autoReadingHints = s.workAutoReadingHints;
    _imageProvider = s.imageProvider;
    _imageReuseAiConfig = s.imageReuseAiConfig;
  }

  @override
  void dispose() {
    _codexPathCtrl.dispose();
    _codexModelCtrl.dispose();
    _gatewayPortCtrl.dispose();
    _gatewayTokenCtrl.dispose();
    _mobileGatewayUrlCtrl.dispose();
    _tailscaleGatewayUrlCtrl.dispose();
    _imageBaseUrlCtrl.dispose();
    _imageApiKeyCtrl.dispose();
    _imageModelCtrl.dispose();
    _fallbackOpenaiBaseCtrl.dispose();
    _fallbackOpenaiKeyCtrl.dispose();
    super.dispose();
  }

  Future<void> _probeEnvironment({bool forceAutoDetect = false}) async {
    if (_isProbing || !ReaderQCoreBridge.instance.isInitialized) return;
    setState(() {
      _isProbing = true;
      if (forceAutoDetect) _isAutoDetectingPath = true;
    });
    try {
      final task = ReaderQCoreBridge.instance.invokeStream(
        'probe_codex_environment',
        {'auto_detect_binary': forceAutoDetect},
      );
      final res = await task.result as Map<String, dynamic>?;
      if (!mounted) return;
      setState(() {
        _probeData = res;
        _isProbing = false;
        _isAutoDetectingPath = false;
      });
      if (forceAutoDetect && res != null) {
        final detected =
            (res['auto_detected_codex_path'] ?? res['codex_path'] ?? '')
                .toString()
                .trim();
        final ver = (res['version'] ?? '').toString().trim();
        if (detected.isNotEmpty) {
          _codexPathCtrl.text = detected;
          await _saveScopedUpdates({
            'codex_cli_path': detected,
          }, toastMsg: '✅ 已自动探测并绑定 Codex：$detected ${ver.isNotEmpty ? "($ver)" : ""}');
        } else {
          setState(() {
            _bannerIsError = true;
            _bannerMsg =
                '未在系统常见路径（/opt/homebrew/bin、/usr/local/bin、~/.npm-global 等）检测到 codex，可点击「浏览」手动定位。';
          });
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isProbing = false;
        _isAutoDetectingPath = false;
      });
    }
  }

  Future<void> _browseCodexBinary() async {
    try {
      final res = await FilePicker.platform.pickFiles(
        dialogTitle: '选择本机 codex 可执行文件',
        type: FileType.any,
      );
      if (res == null || res.files.isEmpty) return;
      final picked = res.files.first.path?.trim() ?? '';
      if (picked.isEmpty) return;
      setState(() {
        _codexPathCtrl.text = picked;
      });
      await _saveScopedUpdates(
        {'codex_cli_path': picked},
        toastMsg: '已更新 Codex 可执行路径：$picked',
      );
      await _probeEnvironment();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _bannerIsError = true;
        _bannerMsg = '打开文件选择器失败：$e';
      });
    }
  }

  void _regenerateGatewayToken() {
    const chars = 'abcdef0123456789';
    final rnd = math.Random.secure();
    final suffix =
        List.generate(24, (_) => chars[rnd.nextInt(chars.length)]).join();
    setState(() {
      _gatewayTokenCtrl.text = 'rqgw_$suffix';
      _obscureGatewayToken = false;
    });
  }

  void _copyText(String text, String label) {
    if (text.trim().isEmpty) return;
    Clipboard.setData(ClipboardData(text: text.trim()));
    ReaderHaptics.selectionTick();
    showSafeReaderToast(context, '已复制$label：${text.trim()}');
  }

  Future<void> _testMacCodexBridge() async {
    if (_isTestingBridge) return;
    setState(() {
      _isTestingBridge = true;
      _bannerMsg = null;
    });
    try {
      await _saveCurrentModeFields(silent: true);
      final task =
          ReaderQCoreBridge.instance.invokeStream('test_mac_codex_bridge');
      final res = await task.result as Map<String, dynamic>?;
      if (!mounted) return;
      final ok = res?['ok'] == true;
      final channel = (res?['channel'] ?? '').toString();
      final ms = res?['latency_ms'] ?? 0;
      final url = (res?['url'] ?? '').toString();
      final ageSecs = res?['beacon_age_secs'];
      setState(() {
        _isTestingBridge = false;
        _bannerIsError = false;
        if (ok && channel == 'tailscale_direct') {
          _bannerMsg =
              '🌐 Tailscale 专网直连成功！已连通远程 Mac Codex ($url · 延迟 ${ms}ms)';
        } else if (ok && channel == 'lan_direct') {
          _bannerMsg = '⚡ 局域网直连成功！已连通 Mac Codex 网关 ($url · 延迟 ${ms}ms)';
        } else if (ok && channel == 'oss_relay') {
          _bannerMsg =
              '☁️ 阿里云 OSS 5G 加密中继在线！家中 Mac Codex 心跳活跃（${ageSecs ?? 0}s 前更新），随时可跨网调用';
        } else {
          _bannerMsg =
              '🌙 未检测到在线的 Mac Codex（可能已合盖休眠或网关未开启），当前已自动启用 0.2s 秒切内置 AI 引擎兜底';
        }
      });
      await _probeEnvironment();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isTestingBridge = false;
        _bannerIsError = true;
        _bannerMsg = '测试连接失败：$e';
      });
    }
  }

  Future<void> _setupReadwiseMcp({required bool launchLogin}) async {
    if (_isSettingUpMcp) return;
    setState(() {
      _isSettingUpMcp = true;
      _bannerMsg = null;
    });
    try {
      final task = ReaderQCoreBridge.instance.invokeStream(
        'setup_readwise_mcp',
        {'launch_oauth_login': launchLogin},
      );
      final res = await task.result as Map<String, dynamic>?;
      if (!mounted) return;
      setState(() {
        _isSettingUpMcp = false;
        _probeData = res?['probe'] as Map<String, dynamic>? ?? _probeData;
        _bannerIsError = false;
        _bannerMsg = launchLogin
            ? '✅ 已将 Readwise 官方 MCP (https://mcp2.readwise.io/mcp) 注册至本机 Codex，并已拉起浏览器 OAuth 授权登录！'
            : '✅ 已成功将 Readwise 官方 MCP 注册至本机 Codex！';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSettingUpMcp = false;
        _bannerIsError = true;
        _bannerMsg = '配置 Readwise MCP 失败：$e';
      });
    }
  }

  Future<void> _addWatchDirectory() async {
    try {
      final dir = await FilePicker.platform.getDirectoryPath(
        dialogTitle: '选择授权智能体只读感知的本地代码仓库或笔记目录',
      );
      if (dir == null || dir.trim().isEmpty) return;
      if (!_watchDirs.contains(dir.trim())) {
        setState(() {
          _watchDirs.add(dir.trim());
        });
        await _saveScopedUpdates({
          'work_watch_dirs_json': jsonEncode(_watchDirs),
        }, toastMsg: '已添加只读课题感知目录：${dir.trim()}');
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _bannerIsError = true;
        _bannerMsg = '选择目录失败：$e';
      });
    }
  }

  Future<void> _saveScopedUpdates(
    Map<String, String> updates, {
    String? toastMsg,
  }) async {
    await ref.read(settingsProvider.notifier).updateMap(updates);
    if (!mounted) return;
    if (toastMsg != null && toastMsg.isNotEmpty) {
      showSafeReaderToast(context, toastMsg);
    }
  }

  Future<void> _saveCurrentModeFields({bool silent = false}) async {
    if (_isSaving) return;
    setState(() {
      _isSaving = true;
      if (!silent) _bannerMsg = null;
    });
    try {
      final updates = <String, String>{};
      switch (widget.mode) {
        case AgentSettingsPanelMode.aiCodexAndVision:
          updates.addAll({
            'agent_mode': _agentMode,
            'codex_cli_path': _codexPathCtrl.text.trim(),
            'codex_model': _codexModelCtrl.text.trim(),
            'image_provider': _imageProvider,
            'image_reuse_ai_config': _imageReuseAiConfig.toString(),
            'image_base_url': _imageBaseUrlCtrl.text.trim(),
            'image_api_key': _imageApiKeyCtrl.text.trim(),
            'image_model': _imageModelCtrl.text.trim().isEmpty
                ? 'gpt-image-1'
                : _imageModelCtrl.text.trim(),
          });
          break;
        case AgentSettingsPanelMode.agentMcpAndWork:
          updates.addAll({
            'work_watch_dirs_json': jsonEncode(_watchDirs),
            'work_scan_codex_history': _scanCodexHistory.toString(),
            'work_use_external_mcp': _useExternalMcp.toString(),
            'work_refresh_interval_hours': _refreshHours.toString(),
            'work_auto_reading_hints': _autoReadingHints.toString(),
          });
          break;
        case AgentSettingsPanelMode.remoteTailscaleGateway:
          final port = int.tryParse(_gatewayPortCtrl.text.trim()) ?? 17890;
          updates.addAll({
            'desktop_gateway_enabled': _desktopGatewayEnabled.toString(),
            'desktop_gateway_port': port.clamp(1024, 65535).toString(),
            'desktop_gateway_token': _gatewayTokenCtrl.text.trim(),
            'mobile_gateway_url':
                _cleanFakeTunUrl(_mobileGatewayUrlCtrl.text.trim()),
            'tailscale_gateway_url': _tailscaleGatewayUrlCtrl.text.trim(),
            'oss_relay_enabled': _ossRelayEnabled.toString(),
          });
          break;
      }

      await ref.read(settingsProvider.notifier).updateMap(updates);
      if (widget.mode == AgentSettingsPanelMode.remoteTailscaleGateway &&
          _isDesktop) {
        await ReaderQCoreBridge.instance
            .invokeStream('ensure_desktop_gateway')
            .result;
      }
      await _probeEnvironment();
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        if (!silent) {
          _bannerIsError = false;
          _bannerMsg = switch (widget.mode) {
            AgentSettingsPanelMode.aiCodexAndVision =>
              '✅ Codex 引擎路径、模型覆盖与多源视觉生图配置已保存生效！',
            AgentSettingsPanelMode.agentMcpAndWork =>
              '✅ Readwise MCP 协同、只读调研目录与正文灵犀微胶囊配置已保存！',
            AgentSettingsPanelMode.remoteTailscaleGateway =>
              '✅ 局域网 / Tailscale 专网网关与 OSS 5G 加密中继配置已保存并广播！',
          };
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _bannerIsError = true;
        _bannerMsg = '保存失败：$e';
      });
    }
  }

  Widget _wrapAnchor(String id, Widget child) {
    if (widget.wrapSection != null) {
      return widget.wrapSection!(id, child);
    }
    return child;
  }

  Widget _sectionCard({
    required ReaderPalette palette,
    required IconData icon,
    required String title,
    required String subtitle,
    required Widget child,
    Widget? trailing,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: FrostedGlassSurface(
        palette: palette,
        borderRadius: BorderRadius.circular(16),
        blurSigma: 22,
        opacityBoost: 0.04,
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: palette.accentSoft,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(icon, size: 16.5, color: palette.accent),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w800,
                          color: palette.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.2,
                          color: palette.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                if (trailing != null) trailing,
              ],
            ),
            const SizedBox(height: 15),
            child,
          ],
        ),
      ),
    );
  }

  Widget _buildInputField({
    required ReaderPalette palette,
    required String label,
    required TextEditingController controller,
    required String hint,
    bool obscure = false,
    VoidCallback? onToggleObscure,
    Widget? trailingSuffix,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: palette.textSecondary,
          ),
        ),
        const SizedBox(height: 5),
        ShadInput(
          controller: controller,
          obscureText: obscure,
          placeholder: Text(hint),
          suffix: trailingSuffix ??
              (onToggleObscure == null
                  ? null
                  : GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: onToggleObscure,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Icon(
                          obscure ? LucideIcons.eye : LucideIcons.eyeOff,
                          size: 15,
                          color: palette.textMuted,
                        ),
                      ),
                    )),
        ),
      ],
    );
  }

  Widget _buildPillChoice({
    required ReaderPalette palette,
    required bool selected,
    required String label,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: () {
        ReaderHaptics.selectionTick();
        onTap();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 12.5, vertical: 6.5),
        decoration: BoxDecoration(
          color: selected
              ? palette.accentSoft
              : palette.surfaceElevated.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected
                ? palette.accent.withValues(alpha: 0.65)
                : palette.border,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? palette.accent : palette.textPrimary,
          ),
        ),
      ),
    );
  }

  Widget _buildEndpointRow({
    required ReaderPalette palette,
    required IconData icon,
    required Color dotColor,
    required String channelTitle,
    required String endpointText,
    required String descText,
    String? copyValue,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 9),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: palette.surfaceElevated.withValues(alpha: 0.58),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: palette.border),
      ),
      child: Row(
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: dotColor.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, size: 14.5, color: dotColor),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      channelTitle,
                      style: TextStyle(
                        fontSize: 12.6,
                        fontWeight: FontWeight.w700,
                        color: palette.textPrimary,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        endpointText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: palette.accent,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  descText,
                  style: TextStyle(
                    fontSize: 11.4,
                    color: palette.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          if (copyValue != null && copyValue.trim().isNotEmpty)
            ShadButton.outline(
              size: ShadButtonSize.sm,
              onPressed: () => _copyText(copyValue, channelTitle),
              icon: const Icon(LucideIcons.copy, size: 12.5),
              child: const Text('复制'),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AppSettings>(settingsProvider, (prev, next) {
      if (prev?.icloudAppliedMs != next.icloudAppliedMs) {
        setState(() {
          _hydrateStateFromSettings(next);
          _codexPathCtrl.text = next.codexCliPath ?? '';
          _codexModelCtrl.text = next.codexModel ?? '';
          _gatewayPortCtrl.text = next.desktopGatewayPort.toString();
          _gatewayTokenCtrl.text = next.desktopGatewayToken ?? '';
          _mobileGatewayUrlCtrl.text =
              _cleanFakeTunUrl(next.mobileGatewayUrl ?? '');
          _tailscaleGatewayUrlCtrl.text = next.tailscaleGatewayUrl ?? '';
          _imageBaseUrlCtrl.text = next.imageBaseUrl ?? '';
          _imageApiKeyCtrl.text = next.imageApiKey ?? '';
          _imageModelCtrl.text = next.imageModel;
          _fallbackOpenaiBaseCtrl.text = next.openaiBaseUrl;
          _fallbackOpenaiKeyCtrl.text = next.openaiApiKey ?? '';
        });
      }
    });

    final palette = ref.watch(paletteProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_bannerMsg != null)
          Container(
            margin: const EdgeInsets.only(bottom: 14),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: _bannerIsError
                  ? const Color(0xFFEF4444).withValues(alpha: 0.14)
                  : const Color(0xFF10B981).withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: _bannerIsError
                    ? const Color(0xFFEF4444).withValues(alpha: 0.45)
                    : const Color(0xFF10B981).withValues(alpha: 0.45),
              ),
            ),
            child: Text(
              _bannerMsg!,
              style: TextStyle(
                fontSize: 12.5,
                color: palette.textPrimary,
                height: 1.45,
              ),
            ),
          ),
        ...switch (widget.mode) {
          AgentSettingsPanelMode.aiCodexAndVision =>
            _buildAiCodexAndVisionCards(palette),
          AgentSettingsPanelMode.agentMcpAndWork =>
            _buildAgentMcpAndWorkCards(palette),
          AgentSettingsPanelMode.remoteTailscaleGateway =>
            _buildRemoteTailscaleGatewayCards(palette),
        },
      ],
    );
  }

  // ===========================================================================
  // Mode 1 (`③ AI 与模型引擎` 下半部): Codex CLI 引擎与模型 + 视觉生图模型
  // ===========================================================================
  List<Widget> _buildAiCodexAndVisionCards(ReaderPalette palette) {
    final codexAvailable = _probeData?['codex_available'] == true;
    final codexVersion = (_probeData?['version'] ?? '').toString();
    final codexPath = (_probeData?['codex_path'] ?? '').toString();
    final effectiveDefaultModel =
        (_probeData?['effective_default_model'] as String?)?.trim();
    final rawCodexModels =
        (_probeData?['codex_models'] as List<dynamic>?) ?? const [];
    final codexModels = rawCodexModels
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList();

    final effectiveImgBaseCtrl = _imageReuseAiConfig
        ? (widget.sharedOpenaiBaseUrlCtrl ?? _fallbackOpenaiBaseCtrl)
        : _imageBaseUrlCtrl;
    final effectiveImgKeyCtrl = _imageReuseAiConfig
        ? (widget.sharedOpenaiApiKeyCtrl ?? _fallbackOpenaiKeyCtrl)
        : _imageApiKeyCtrl;

    return [
      _wrapAnchor(
        'ai_codex',
        _sectionCard(
          palette: palette,
          icon: LucideIcons.terminal,
          title: 'Codex 智能体引擎与模型选择',
          subtitle: _isDesktop
              ? '调度本机 Codex CLI 执行多步深度溯源推理，自动枚举 ~/.codex 可用模型'
              : '配置智能体运行调度策略（双模自适应优先直连远程 Mac Codex，离线 0.2s 秒切内置模型）',
          trailing: IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: '重新探测 Codex 环境与模型',
            onPressed: _isProbing ? null : () => _probeEnvironment(),
            icon: _isProbing
                ? SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: palette.accent,
                    ),
                  )
                : Icon(
                    LucideIcons.refreshCw,
                    size: 15,
                    color: palette.textSecondary,
                  ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final opt in const [
                    ('auto', '双模自适应（推荐）'),
                    ('builtin_only', '仅内置推理引擎'),
                    ('codex_only', '仅 Codex / 远程网关'),
                  ])
                    _buildPillChoice(
                      palette: palette,
                      selected: _agentMode == opt.$1,
                      label: opt.$2,
                      onTap: () {
                        setState(() => _agentMode = opt.$1);
                        _saveScopedUpdates({'agent_mode': opt.$1});
                      },
                    ),
                ],
              ),
              if (_isDesktop) ...[
                const SizedBox(height: 14),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                  decoration: BoxDecoration(
                    color: palette.surfaceElevated.withValues(alpha: 0.56),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: palette.border),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        codexAvailable
                            ? LucideIcons.circleCheck
                            : LucideIcons.circleAlert,
                        size: 15,
                        color: codexAvailable
                            ? const Color(0xFF10B981)
                            : const Color(0xFFF59E0B),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          codexAvailable
                              ? '本机 Codex 已就绪：$codexVersion ($codexPath)'
                              : '尚未检测到可用的 codex 二进制文件，请点击下方「自动探测」',
                          style: TextStyle(
                            fontSize: 12.4,
                            fontWeight: FontWeight.w600,
                            color: palette.textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                // Codex Executable Path + Auto-Detect + Browse
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Codex 可执行路径（留空默认自动探测）',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: palette.textSecondary,
                        ),
                      ),
                    ),
                    ShadButton.outline(
                      size: ShadButtonSize.sm,
                      onPressed: _isAutoDetectingPath
                          ? null
                          : () => _probeEnvironment(forceAutoDetect: true),
                      icon: _isAutoDetectingPath
                          ? SizedBox(
                              width: 12,
                              height: 12,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.8,
                                color: palette.accent,
                              ),
                            )
                          : const Icon(LucideIcons.radar, size: 13),
                      child: Text(_isAutoDetectingPath ? '探测中…' : '自动探测'),
                    ),
                    const SizedBox(width: 6),
                    ShadButton.outline(
                      size: ShadButtonSize.sm,
                      onPressed: _browseCodexBinary,
                      icon: const Icon(LucideIcons.folderOpen, size: 13),
                      child: const Text('浏览…'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                ShadInput(
                  controller: _codexPathCtrl,
                  placeholder: const Text('/opt/homebrew/bin/codex（留空自动探测）'),
                  suffix: _codexPathCtrl.text.trim().isNotEmpty
                      ? Tooltip(
                          message: '清空并恢复系统自动探测',
                          child: InkWell(
                            onTap: () {
                              setState(() => _codexPathCtrl.clear());
                              _saveScopedUpdates({'codex_cli_path': ''});
                              _probeEnvironment();
                            },
                            child: Padding(
                              padding: const EdgeInsets.all(4),
                              child: Icon(
                                LucideIcons.x,
                                size: 14,
                                color: palette.textMuted,
                              ),
                            ),
                          ),
                        )
                      : null,
                ),
                const SizedBox(height: 14),
              ] else ...[
                const SizedBox(height: 14),
              ],
              CodexModelCombobox(
                palette: palette,
                controller: _codexModelCtrl,
                discoveredModels: codexModels,
                effectiveDefaultModel: effectiveDefaultModel,
                isProbing: _isProbing,
                onRefreshProbe: () => _probeEnvironment(),
                onSelected: (val) {
                  _saveScopedUpdates({'codex_model': val});
                },
              ),
            ],
          ),
        ),
      ),
      _wrapAnchor(
        'ai_image',
        _sectionCard(
          palette: palette,
          icon: LucideIcons.imagePlus,
          title: '视觉图解与多源生图模型引擎',
          subtitle:
              '默认优先调用 Codex 内置 image-2 直接生成全彩中文信息图与插画；亦可切换第三方生图模型并同步 OSS',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 7,
                runSpacing: 7,
                children: [
                  for (final p in [
                    ('auto', '智能自适应（Codex image-2 优先）'),
                    ('codex_mcp', '仅 Codex image-2 原生生图'),
                    ('openai_image', 'OpenAI / Flux'),
                    ('gemini_imagen', 'Gemini Imagen'),
                    ('doubao_seedream', '豆包 Seedream'),
                  ])
                    _buildPillChoice(
                      palette: palette,
                      selected: _imageProvider == p.$1 ||
                          (p.$1 == 'auto' &&
                              _imageProvider == 'svg_vector_only'),
                      label: p.$2,
                      onTap: () {
                        setState(() => _imageProvider = p.$1);
                        _saveScopedUpdates({'image_provider': p.$1});
                      },
                    ),
                ],
              ),
              if (_imageProvider != 'svg_vector_only' &&
                  _imageProvider != 'codex_mcp') ...[
                const SizedBox(height: 10),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: _imageReuseAiConfig,
                  onChanged: (v) {
                    setState(() => _imageReuseAiConfig = v);
                    _saveScopedUpdates(
                        {'image_reuse_ai_config': v.toString()});
                  },
                  title: Text(
                    '直接复用上方「OpenAI / DeepSeek 推理引擎」密钥配置',
                    style: TextStyle(
                      fontSize: 13.2,
                      fontWeight: FontWeight.w600,
                      color: palette.textPrimary,
                    ),
                  ),
                  subtitle: Text(
                    '开启后无需重复填写 Base URL 与 API Key，自动从同一网关拉取生图模型',
                    style: TextStyle(
                      fontSize: 11.8,
                      color: palette.textSecondary,
                    ),
                  ),
                ),
                if (!_imageReuseAiConfig) ...[
                  const SizedBox(height: 6),
                  _buildInputField(
                    palette: palette,
                    label: '独立生图接口 Base URL',
                    controller: _imageBaseUrlCtrl,
                    hint: 'https://api.openai.com/v1',
                  ),
                  const SizedBox(height: 10),
                  _buildInputField(
                    palette: palette,
                    label: '独立生图 API Key',
                    controller: _imageApiKeyCtrl,
                    hint: 'sk-...',
                    obscure: _obscureImageKey,
                    onToggleObscure: () =>
                        setState(() => _obscureImageKey = !_obscureImageKey),
                  ),
                  const SizedBox(height: 12),
                ],
                const SizedBox(height: 6),
                ImageModelCombobox(
                  palette: palette,
                  modelController: _imageModelCtrl,
                  imageProvider: _imageProvider,
                  baseUrlController: effectiveImgBaseCtrl,
                  apiKeyController: effectiveImgKeyCtrl,
                  onModelSelected: (modelId) {
                    _saveScopedUpdates({'image_model': modelId});
                  },
                ),
              ],
              const SizedBox(height: 16),
              Align(
                alignment: Alignment.centerRight,
                child: ShadButton(
                  onPressed:
                      _isSaving ? null : () => _saveCurrentModeFields(),
                  icon: const Icon(LucideIcons.save, size: 15),
                  child: Flexible(
                    child: Text(
                      _isSaving ? '保存中…' : '保存 Codex 与生图引擎配置',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ];
  }

  // ===========================================================================
  // Mode 2 (`④ 智能体与课题感知`): Readwise MCP + 本地只读目录 + 正文共鸣微胶囊
  // ===========================================================================
  List<Widget> _buildAgentMcpAndWorkCards(ReaderPalette palette) {
    final codexAvailable = _probeData?['codex_available'] == true;
    final rwMcpReady = _probeData?['readwise_mcp_registered'] == true;
    final mcpList = (_probeData?['mcp_servers'] as List<dynamic>?) ?? const [];

    return [
      _wrapAnchor(
        'agent_mcp',
        _sectionCard(
          palette: palette,
          icon: LucideIcons.databaseZap,
          title: _isDesktop
              ? 'Readwise 官方 MCP 与工具生态'
              : 'Readwise 零向量全库检索工具链',
          subtitle: _isDesktop
              ? '无需本地 Embedding 模型，直连 Readwise 官方远程 MCP 实现跨历史文章与高亮的精确溯源问答'
              : '内置直连 Readwise 官方检索 API 与本地 FTS5 毫秒级全文索引，问答句句可溯源',
          trailing: IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: '刷新 MCP 挂载状态',
            onPressed: _isProbing ? null : () => _probeEnvironment(),
            icon: Icon(
              LucideIcons.refreshCw,
              size: 15,
              color: palette.textSecondary,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_isDesktop) ...[
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
                  decoration: BoxDecoration(
                    color: palette.surfaceElevated.withValues(alpha: 0.56),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: palette.border),
                  ),
                  child: Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            rwMcpReady
                                ? LucideIcons.circleCheck
                                : LucideIcons.plugZap,
                            size: 16,
                            color: rwMcpReady
                                ? const Color(0xFF10B981)
                                : palette.accent,
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              rwMcpReady
                                  ? 'Readwise 官方远程 MCP (mcp2.readwise.io) 已挂载'
                                  : '尚未挂载 Readwise 官方远程 MCP',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: palette.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                      ShadButton.outline(
                        size: ShadButtonSize.sm,
                        onPressed: (!codexAvailable || _isSettingUpMcp)
                            ? null
                            : () => _setupReadwiseMcp(launchLogin: true),
                        child: Text(rwMcpReady ? '重新 OAuth 授权' : '一键注册并授权'),
                      ),
                    ],
                  ),
                ),
                if (mcpList.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(
                    '本机 Codex 已挂载 MCP 服务列表（${mcpList.length}）：',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: palette.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 7),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final m in mcpList)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 3.5,
                          ),
                          decoration: BoxDecoration(
                            color: palette.surface.withValues(alpha: 0.75),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: palette.border),
                          ),
                          child: Text(
                            '🔌 ${(m as Map)['name']}',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: palette.textSecondary,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ] else ...[
                Text(
                  '移动端已内置全功能 Rust 智能体工具链（本地十万级 FTS5 + Readwise 官方云端检索 + 活跃课题匹配）；当连通远程 Mac 网关时，亦可无缝调用桌面端挂载的全部 MCP 插件。',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.5,
                    color: palette.textSecondary,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      _wrapAnchor(
        'agent_topics',
        _sectionCard(
          palette: palette,
          icon: LucideIcons.compass,
          title: '研究课题感知与本地只读目录',
          subtitle: '自动感知你最近正在攻关的代码仓库、调研笔记与协作上下文，驱动首页课题情报雷达推荐',
          trailing: _isDesktop
              ? ShadButton.outline(
                  size: ShadButtonSize.sm,
                  onPressed: _addWatchDirectory,
                  icon: const Icon(LucideIcons.folderPlus, size: 13.5),
                  child: const Text('添加只读目录'),
                )
              : null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_isDesktop) ...[
                if (_watchDirs.isEmpty)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: palette.surfaceElevated.withValues(alpha: 0.48),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: palette.border),
                    ),
                    child: Text(
                      '暂未添加本地只读监听目录（可点击右上角添加常用的代码或 Obsidian/Markdown 笔记目录，智能体严格只读绝不修改源文件）',
                      style: TextStyle(
                        fontSize: 12,
                        color: palette.textMuted,
                      ),
                    ),
                  )
                else ...[
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final dir in _watchDirs)
                        Chip(
                          avatar: Icon(LucideIcons.folderLock,
                              size: 14, color: palette.accent),
                          label:
                              Text(dir, style: const TextStyle(fontSize: 12)),
                          onDeleted: () {
                            setState(() => _watchDirs.remove(dir));
                            _saveScopedUpdates({
                              'work_watch_dirs_json': jsonEncode(_watchDirs),
                            });
                          },
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 8),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: _scanCodexHistory,
                  onChanged: (v) {
                    setState(() => _scanCodexHistory = v);
                    _saveScopedUpdates(
                        {'work_scan_codex_history': v.toString()});
                  },
                  title: Text(
                    '只读感知本机 ~/.codex 近期调研与编程主题',
                    style: TextStyle(
                      fontSize: 13.2,
                      fontWeight: FontWeight.w600,
                      color: palette.textPrimary,
                    ),
                  ),
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: _useExternalMcp,
                  onChanged: (v) {
                    setState(() => _useExternalMcp = v);
                    _saveScopedUpdates(
                        {'work_use_external_mcp': v.toString()});
                  },
                  title: Text(
                    '联动外部协作 MCP（GitHub / Notion / 飞书等）感知近期工作重点',
                    style: TextStyle(
                      fontSize: 13.2,
                      fontWeight: FontWeight.w600,
                      color: palette.textPrimary,
                    ),
                  ),
                ),
              ] else ...[
                Text(
                  '活跃研究与工作课题可通过首页顶部的「🎯 课题看板」随时手动增删，或通过 iCloud / OSS 与桌面端自动感知结果保持实时同步。',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.5,
                    color: palette.textSecondary,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      _wrapAnchor(
        'agent_hints',
        _sectionCard(
          palette: palette,
          icon: LucideIcons.sparkles,
          title: '阅读正文课题共鸣导览',
          subtitle: '打开与当前研究高度契合的文章时，默认展开呈现文章顶部共鸣总览与关键段落洞察，并支持悬浮导览跳转',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                value: _autoReadingHints,
                onChanged: (v) {
                  setState(() => _autoReadingHints = v);
                  _saveScopedUpdates(
                      {'work_auto_reading_hints': v.toString()});
                },
                title: Text(
                  '阅读正文开启「课题共鸣」',
                  style: TextStyle(
                    fontSize: 13.3,
                    fontWeight: FontWeight.w600,
                    color: palette.textPrimary,
                  ),
                ),
                subtitle: Text(
                  '默认展开呈现并支持点击跳转与悬浮导航条切换，划词高亮与语音朗读自动跳过共鸣区',
                  style: TextStyle(
                    fontSize: 11.8,
                    color: palette.textSecondary,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    '课题画像后台刷新间隔：',
                    style: TextStyle(
                      fontSize: 12.3,
                      fontWeight: FontWeight.w600,
                      color: palette.textSecondary,
                    ),
                  ),
                  for (final h in const [3, 6, 12, 24])
                    _buildPillChoice(
                      palette: palette,
                      selected: _refreshHours == h,
                      label: '$h 小时',
                      onTap: () {
                        setState(() => _refreshHours = h);
                        _saveScopedUpdates(
                            {'work_refresh_interval_hours': h.toString()});
                      },
                    ),
                ],
              ),
              const SizedBox(height: 16),
              Align(
                alignment: Alignment.centerRight,
                child: ShadButton(
                  onPressed:
                      _isSaving ? null : () => _saveCurrentModeFields(),
                  icon: const Icon(LucideIcons.check, size: 15),
                  child: Text(_isSaving ? '保存中…' : '保存智能体与课题设置'),
                ),
              ),
            ],
          ),
        ),
      ),
    ];
  }

  // ===========================================================================
  // Mode 3 (`⑤ 远程网关与 Tailscale`): 独立跨端网络网关、Tailscale 专网与 OSS 5G 中继
  // ===========================================================================
  List<Widget> _buildRemoteTailscaleGatewayCards(ReaderPalette palette) {
    final gwRunning = _probeData?['gateway_running'] == true;
    final lanUrls =
        ((_probeData?['gateway_lan_urls'] as List<dynamic>?) ?? const [])
            .map((e) => e.toString())
            .where((u) => !u.contains('198.18.') && !u.contains('198.19.'))
            .toList();
    final tsUrls =
        ((_probeData?['gateway_tailscale_urls'] as List<dynamic>?) ?? const [])
            .map((e) => e.toString())
            .toList();
    final tsDnsName = (_probeData?['tailscale_dns_name'] ?? '').toString();
    final ossConfigured = _probeData?['oss_relay_configured'] == true;
    final mobileGwReachable = _probeData?['mobile_gateway_reachable'] == true;
    final activeChannel = (_probeData?['active_channel'] ?? '').toString();
    final ossRelayOnline = _probeData?['oss_relay_online'] == true;
    final discoveredLanUrl =
        (_probeData?['discovered_lan_url'] ?? '').toString();

    final primaryLan = lanUrls.isNotEmpty
        ? lanUrls.first
        : _cleanFakeTunUrl(_mobileGatewayUrlCtrl.text);
    final primaryTailscale = _tailscaleGatewayUrlCtrl.text.trim().isNotEmpty
        ? _tailscaleGatewayUrlCtrl.text.trim()
        : (tsUrls.isNotEmpty ? tsUrls.first : '');

    return [
      _wrapAnchor(
        'gw_status',
        _sectionCard(
          palette: palette,
          icon: LucideIcons.network,
          title: '跨设备三通道实时连通看板',
          subtitle: _isDesktop
              ? '自动识别真实物理局域网 IP 与 Tailscale 100.x 专网网卡（已自动剔除 Clash 198.18.x 虚拟网卡）'
              : '按「局域网高速直连 → Tailscale 专网直连 → 阿里云 OSS 5G 加密中继 → 内置引擎」零感切换',
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!_isDesktop)
                ShadButton.outline(
                  size: ShadButtonSize.sm,
                  onPressed: _isTestingBridge ? null : _testMacCodexBridge,
                  icon: const Icon(LucideIcons.zap, size: 13),
                  child: Text(_isTestingBridge ? '测速中…' : '测试连通与延迟'),
                )
              else
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: '重新扫描本机局域网与 Tailscale 网卡',
                  onPressed: _isProbing ? null : () => _probeEnvironment(),
                  icon: Icon(
                    LucideIcons.refreshCw,
                    size: 15,
                    color: palette.textSecondary,
                  ),
                ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildEndpointRow(
                palette: palette,
                icon: LucideIcons.wifi,
                dotColor: (_isDesktop ? gwRunning : (mobileGwReachable && activeChannel == 'lan_direct'))
                    ? const Color(0xFF10B981)
                    : palette.accent,
                channelTitle: '局域网直连 (LAN)',
                endpointText: primaryLan.isNotEmpty ? primaryLan : '待探测局域网网卡',
                descText: _isDesktop
                    ? (gwRunning
                        ? '监听已就绪 · 同一 Wi-Fi 下手机端 <5ms 零延迟直连'
                        : '桌面网关已关闭，开启下方开关即可监听')
                    : (mobileGwReachable && activeChannel == 'lan_direct'
                        ? '⚡ 当前已通过同 Wi-Fi 高速直连家中 Mac ($discoveredLanUrl)'
                        : '不在同一局域网时 1.4s 快速跳过，绝不阻塞请求'),
                copyValue: primaryLan,
              ),
              _buildEndpointRow(
                palette: palette,
                icon: LucideIcons.globe,
                dotColor: (primaryTailscale.isNotEmpty &&
                        (_isDesktop ? gwRunning : activeChannel == 'tailscale_direct'))
                    ? const Color(0xFF10B981)
                    : const Color(0xFF6366F1),
                channelTitle: 'Tailscale 专网',
                endpointText: primaryTailscale.isNotEmpty
                    ? primaryTailscale
                    : '未检测到本机 100.x 虚拟网卡（可在下方手动绑定）',
                descText: tsDnsName.isNotEmpty
                    ? '已识别 Tailscale MagicDNS：$tsDnsName · 异地 5G 点对点直连'
                    : '支持 Tailscale 100.64.0.0/10 虚拟 IP 或 .ts.net 域名异地直连',
                copyValue: primaryTailscale,
              ),
              _buildEndpointRow(
                palette: palette,
                icon: LucideIcons.shieldCheck,
                dotColor: (_ossRelayEnabled &&
                        (_isDesktop ? ossConfigured : ossRelayOnline))
                    ? const Color(0xFF10B981)
                    : palette.textMuted,
                channelTitle: 'OSS 5G 加密中继',
                endpointText: !_ossRelayEnabled
                    ? '已手动关闭'
                    : (_isDesktop
                        ? (ossConfigured
                            ? 'AES-256-GCM 心跳广播中（每 24s 自动续期）'
                            : '需先在「OSS 与加密保险箱」填入 Bucket 参数')
                        : (ossRelayOnline
                            ? '☁️ 远程 Mac 在线待命 · 无需安装组网软件即可 5G 调用'
                            : '远程 Mac 当前离线休眠（已启用 0.2s 内置引擎兜底）')),
                descText: '无需公网 IP 与端口映射，出门在外未开 Tailscale 时自动兜底接力',
              ),
            ],
          ),
        ),
      ),
      _wrapAnchor(
        'gw_tailscale',
        _sectionCard(
          palette: palette,
          icon: LucideIcons.waypoints,
          title: '局域网与 Tailscale 专网网关配置',
          subtitle: _isDesktop
              ? '管理本机 HTTP 智能体网关端口、访问 Token 与固定 Tailscale 域名广播'
              : '配置连接远程 Mac Codex 网关的 Tailscale 专网地址、局域网地址与鉴权密钥',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_isDesktop) ...[
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: _desktopGatewayEnabled,
                  onChanged: (v) =>
                      setState(() => _desktopGatewayEnabled = v),
                  title: Text(
                    '开启桌面端局域网 / Tailscale 智能体网关',
                    style: TextStyle(
                      fontSize: 13.4,
                      fontWeight: FontWeight.w700,
                      color: palette.textPrimary,
                    ),
                  ),
                  subtitle: Text(
                    '允许你的 iPhone duo、iPad 或 Android 设备远程调用本机 Codex 与 MCP 工具链',
                    style: TextStyle(
                      fontSize: 11.8,
                      color: palette.textSecondary,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    SizedBox(
                      width: 130,
                      child: _buildInputField(
                        palette: palette,
                        label: '网关监听端口',
                        controller: _gatewayPortCtrl,
                        hint: '17890',
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _buildInputField(
                        palette: palette,
                        label: '网关鉴权密钥 (Bearer Token)',
                        controller: _gatewayTokenCtrl,
                        hint: '自动生成高强度密钥',
                        obscure: _obscureGatewayToken,
                        trailingSuffix: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Tooltip(
                              message: _obscureGatewayToken ? '显示密钥' : '隐藏密钥',
                              child: InkWell(
                                onTap: () => setState(() =>
                                    _obscureGatewayToken =
                                        !_obscureGatewayToken),
                                child: Padding(
                                  padding: const EdgeInsets.all(4),
                                  child: Icon(
                                    _obscureGatewayToken
                                        ? LucideIcons.eye
                                        : LucideIcons.eyeOff,
                                    size: 14.5,
                                    color: palette.textMuted,
                                  ),
                                ),
                              ),
                            ),
                            Tooltip(
                              message: '复制网关密钥',
                              child: InkWell(
                                onTap: () => _copyText(
                                    _gatewayTokenCtrl.text, '网关密钥'),
                                child: Padding(
                                  padding: const EdgeInsets.all(4),
                                  child: Icon(
                                    LucideIcons.copy,
                                    size: 14,
                                    color: palette.textSecondary,
                                  ),
                                ),
                              ),
                            ),
                            Tooltip(
                              message: '重新生成随机密钥',
                              child: InkWell(
                                onTap: _regenerateGatewayToken,
                                child: Padding(
                                  padding: const EdgeInsets.all(4),
                                  child: Icon(
                                    LucideIcons.refreshCw,
                                    size: 14,
                                    color: palette.accent,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _buildInputField(
                  palette: palette,
                  label: '固定 Tailscale 专网地址 / MagicDNS（可选，自动通过 iCloud 与信标同步至手机）',
                  controller: _tailscaleGatewayUrlCtrl,
                  hint: tsUrls.isNotEmpty
                      ? tsUrls.first
                      : '如 http://100.88.12.34:17890 或 https://macbook.tailxxxx.ts.net',
                ),
              ] else ...[
                _buildInputField(
                  palette: palette,
                  label: 'Tailscale 专网网关地址（异地跨网优先直连）',
                  controller: _tailscaleGatewayUrlCtrl,
                  hint: '如 http://100.88.12.34:17890 或 https://mac.tailxxxx.ts.net',
                ),
                const SizedBox(height: 12),
                _buildInputField(
                  palette: palette,
                  label: '局域网网关地址（同 Wi-Fi 自动发现或手动指定）',
                  controller: _mobileGatewayUrlCtrl,
                  hint: '如 http://10.98.102.44:17890',
                ),
                const SizedBox(height: 12),
                _buildInputField(
                  palette: palette,
                  label: '网关鉴权密钥 (Bearer Token · 已支持 iCloud 自动同步)',
                  controller: _gatewayTokenCtrl,
                  hint: '与桌面端网关密钥一致',
                  obscure: _obscureGatewayToken,
                  onToggleObscure: () => setState(
                      () => _obscureGatewayToken = !_obscureGatewayToken),
                ),
              ],
            ],
          ),
        ),
      ),
      _wrapAnchor(
        'gw_oss_relay',
        _sectionCard(
          palette: palette,
          icon: LucideIcons.cloudCog,
          title: '阿里云 OSS 5G 免组网加密中继',
          subtitle: '当户外蜂窝网络未开启 Tailscale 时，通过自有 OSS 私有加密队列安全接力调用家中 Mac Codex',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                value: _ossRelayEnabled,
                onChanged: (v) => setState(() => _ossRelayEnabled = v),
                title: Text(
                  '启用阿里云 OSS 端到端加密信标与 5G 异地中继兜底',
                  style: TextStyle(
                    fontSize: 13.3,
                    fontWeight: FontWeight.w600,
                    color: palette.textPrimary,
                  ),
                ),
                subtitle: Text(
                  '所有指令与回答均使用本地派生的 AES-256-GCM 密钥加密传输，用完即焚自动清理临时队列对象',
                  style: TextStyle(
                    fontSize: 11.8,
                    color: palette.textSecondary,
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Align(
                alignment: Alignment.centerRight,
                child: ShadButton(
                  onPressed:
                      _isSaving ? null : () => _saveCurrentModeFields(),
                  icon: const Icon(LucideIcons.save, size: 15),
                  child: Flexible(
                    child: Text(
                      _isSaving ? '保存并同步网关…' : '保存远程网关与 Tailscale 配置',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ];
  }
}
