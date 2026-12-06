import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:readerq_ffi/readerq_ffi.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../services/reader_haptics.dart';
import '../../state/app_providers.dart';
import '../../theme/reader_theme.dart';
import '../common/masterpiece_glass.dart';

class AgentSettingsTab extends ConsumerStatefulWidget {
  const AgentSettingsTab({super.key});

  @override
  ConsumerState<AgentSettingsTab> createState() => _AgentSettingsTabState();
}

class _AgentSettingsTabState extends ConsumerState<AgentSettingsTab> {
  Map<String, dynamic>? _probeData;
  bool _isProbing = false;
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
  late final TextEditingController _imageBaseUrlCtrl;
  late final TextEditingController _imageApiKeyCtrl;
  late final TextEditingController _imageModelCtrl;

  String _agentMode = 'auto';
  bool _desktopGatewayEnabled = false;
  List<String> _watchDirs = [];
  bool _scanCodexHistory = true;
  bool _useExternalMcp = true;
  int _refreshHours = 6;
  bool _autoReadingHints = true;
  String _imageProvider = 'auto';
  bool _imageReuseAiConfig = true;
  bool _showMobileGatewayForm = false;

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
    _mobileGatewayUrlCtrl =
        TextEditingController(text: s.mobileGatewayUrl ?? '');
    _imageBaseUrlCtrl = TextEditingController(text: s.imageBaseUrl ?? '');
    _imageApiKeyCtrl = TextEditingController(text: s.imageApiKey ?? '');
    _imageModelCtrl = TextEditingController(text: s.imageModel);

    _agentMode = s.agentMode;
    _desktopGatewayEnabled = s.desktopGatewayEnabled;
    _watchDirs = List<String>.from(s.workWatchDirs);
    _scanCodexHistory = s.workScanCodexHistory;
    _useExternalMcp = s.workUseExternalMcp;
    _refreshHours = s.workRefreshIntervalHours;
    _autoReadingHints = s.workAutoReadingHints;
    _imageProvider = s.imageProvider;
    _imageReuseAiConfig = s.imageReuseAiConfig;
    _showMobileGatewayForm =
        (s.mobileGatewayUrl ?? '').trim().isNotEmpty ||
            s.agentMode == 'codex_only';

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _probeEnvironment();
    });
  }

  @override
  void dispose() {
    _codexPathCtrl.dispose();
    _codexModelCtrl.dispose();
    _gatewayPortCtrl.dispose();
    _gatewayTokenCtrl.dispose();
    _mobileGatewayUrlCtrl.dispose();
    _imageBaseUrlCtrl.dispose();
    _imageApiKeyCtrl.dispose();
    _imageModelCtrl.dispose();
    super.dispose();
  }

  Future<void> _probeEnvironment() async {
    if (_isProbing || !ReaderQCoreBridge.instance.isInitialized) return;
    setState(() => _isProbing = true);
    try {
      final task =
          ReaderQCoreBridge.instance.invokeStream('probe_codex_environment');
      final res = await task.result as Map<String, dynamic>?;
      if (!mounted) return;
      setState(() {
        _probeData = res;
        _isProbing = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _isProbing = false);
    }
  }

  Future<void> _testMacCodexBridge() async {
    if (_isTestingBridge) return;
    setState(() {
      _isTestingBridge = true;
      _bannerMsg = null;
    });
    try {
      await _saveAll(silent: true);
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
        if (ok && channel == 'lan_direct') {
          _bannerMsg = '⚡ 同网直连成功！已连通 Mac Codex 网关 ($url · 延迟 ${ms}ms)';
        } else if (ok && channel == 'oss_relay') {
          _bannerMsg =
              '☁️ 5G 异地加密中继在线！家中 Mac Codex 心跳活跃（${ageSecs ?? 0}s 前更新），随时可跨网调用';
        } else {
          _bannerMsg =
              '🌙 未检测到在线的 Mac Codex（可能已合盖休眠），当前已自动启用 0.2s 秒切内置 AI 引擎兜底';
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
      await _saveAll(silent: true);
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
            ? '✅ 已将 Readwise 官方 MCP (https://mcp2.readwise.io/mcp) 注册至本机 Codex，并已拉起浏览器 OAuth 授权登录！完成网页授权后即可直接跨全库检索。'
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
        await _saveAll(silent: true);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _bannerIsError = true;
        _bannerMsg = '选择目录失败：$e';
      });
    }
  }

  Future<void> _saveAll({bool silent = false}) async {
    if (_isSaving) return;
    setState(() {
      _isSaving = true;
      if (!silent) _bannerMsg = null;
    });
    try {
      final port = int.tryParse(_gatewayPortCtrl.text.trim()) ?? 17890;
      final updates = <String, String>{
        'agent_mode': _agentMode,
        'codex_cli_path': _codexPathCtrl.text.trim(),
        'codex_model': _codexModelCtrl.text.trim(),
        'desktop_gateway_enabled': _desktopGatewayEnabled.toString(),
        'desktop_gateway_port': port.clamp(1024, 65535).toString(),
        'desktop_gateway_token': _gatewayTokenCtrl.text.trim(),
        'mobile_gateway_url': _mobileGatewayUrlCtrl.text.trim(),
        'work_watch_dirs_json': jsonEncode(_watchDirs),
        'work_scan_codex_history': _scanCodexHistory.toString(),
        'work_use_external_mcp': _useExternalMcp.toString(),
        'work_refresh_interval_hours': _refreshHours.toString(),
        'work_auto_reading_hints': _autoReadingHints.toString(),
        'image_provider': _imageProvider,
        'image_reuse_ai_config': _imageReuseAiConfig.toString(),
        'image_base_url': _imageBaseUrlCtrl.text.trim(),
        'image_api_key': _imageApiKeyCtrl.text.trim(),
        'image_model': _imageModelCtrl.text.trim().isEmpty
            ? 'gpt-image-1'
            : _imageModelCtrl.text.trim(),
      };
      await ref.read(settingsProvider.notifier).updateMap(updates);
      await _probeEnvironment();
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        if (!silent) {
          _bannerIsError = false;
          _bannerMsg = '✅ 智能体、MCP 路由、工作感知目录与多源生图配置已保存生效！';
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

  Widget _sectionCard({
    required ReaderPalette palette,
    required IconData icon,
    required String title,
    required String subtitle,
    required Widget child,
    Widget? trailing,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: FrostedGlassSurface(
        palette: palette,
        borderRadius: BorderRadius.circular(16),
        blurSigma: 22,
        opacityBoost: 0.04,
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: palette.accentSoft,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Icon(icon, size: 16, color: palette.accent),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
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
                          fontSize: 12,
                          color: palette.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                if (trailing != null) trailing,
              ],
            ),
            const SizedBox(height: 14),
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
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: palette.textSecondary,
          ),
        ),
        const SizedBox(height: 5),
        ShadInput(
          controller: controller,
          obscureText: obscure,
          placeholder: Text(hint),
          suffix: onToggleObscure == null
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
                ),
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
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6.5),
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

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
    final codexAvailable = _probeData?['codex_available'] == true;
    final codexVersion = (_probeData?['version'] ?? '').toString();
    final codexPath = (_probeData?['codex_path'] ?? '').toString();
    final rwMcpReady = _probeData?['readwise_mcp_registered'] == true;
    final mcpList = (_probeData?['mcp_servers'] as List<dynamic>?) ?? const [];
    final mobileGwReachable = _probeData?['mobile_gateway_reachable'] == true;
    final ossRelayOnline = _probeData?['oss_relay_online'] == true;
    final gwRunning = _probeData?['gateway_running'] == true;
    final gwLanUrls =
        ((_probeData?['gateway_lan_urls'] as List<dynamic>?) ?? const [])
            .map((e) => e.toString())
            .toList();
    final discoveredLanUrl = (_probeData?['discovered_lan_url'] ?? '').toString();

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

        // 1. Codex Runtime & Readwise Official MCP Card
        _sectionCard(
          palette: palette,
          icon: LucideIcons.bot,
          title: _isDesktop ? 'Codex 智能体与 Readwise MCP' : '智能体引擎与远程网关',
          subtitle: _isDesktop
              ? '直连本机 Codex CLI 与 Readwise 官方远程 MCP 实现零向量可溯源问答'
              : '默认使用内置 Rust 智能体直连，可选接入桌面端 Codex 网关',
          trailing: IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: '刷新状态',
            onPressed: _isProbing ? null : _probeEnvironment,
            icon: _isProbing
                ? SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: palette.accent,
                    ),
                  )
                : Icon(LucideIcons.refreshCw,
                    size: 15, color: palette.textSecondary),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: palette.surfaceElevated.withValues(alpha: 0.56),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: palette.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (_isDesktop) ...[
                      Row(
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
                                  ? '已就绪：$codexVersion ($codexPath)'
                                  : '未检测到本机 codex 命令（自动启用内置智能体）',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: palette.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                rwMcpReady
                                    ? LucideIcons.databaseZap
                                    : LucideIcons.plugZap,
                                size: 14,
                                color: rwMcpReady
                                    ? const Color(0xFF10B981)
                                    : palette.accent,
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  rwMcpReady
                                      ? 'Readwise 官方 MCP 已挂载'
                                      : '尚未挂载 Readwise 官方 MCP',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: palette.textSecondary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (codexAvailable)
                            ShadButton.outline(
                              size: ShadButtonSize.sm,
                              onPressed: _isSettingUpMcp
                                  ? null
                                  : () => _setupReadwiseMcp(launchLogin: true),
                              child: Text(rwMcpReady ? '重新授权' : '注册并授权'),
                            ),
                        ],
                      ),
                      if (mcpList.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final m in mcpList)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 2.5),
                                decoration: BoxDecoration(
                                  color: palette.surface.withValues(alpha: 0.7),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(color: palette.border),
                                ),
                                child: Text(
                                  '🔌 ${(m as Map)['name']}',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: palette.textSecondary,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                      if (gwRunning && gwLanUrls.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            const Icon(LucideIcons.wifi,
                                size: 14, color: Color(0xFF10B981)),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                '跨端配对已广播：${gwLanUrls.first} + OSS 5G 异地中继',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: palette.textSecondary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ] else ...[
                      Row(
                        children: [
                          Icon(
                            mobileGwReachable
                                ? LucideIcons.zap
                                : (ossRelayOnline
                                    ? LucideIcons.cloud
                                    : LucideIcons.moon),
                            size: 15,
                            color: (mobileGwReachable || ossRelayOnline)
                                ? const Color(0xFF10B981)
                                : palette.accent,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              mobileGwReachable
                                  ? '⚡ 已直连 Mac Codex${discoveredLanUrl.isNotEmpty ? " ($discoveredLanUrl)" : ""}'
                                  : (ossRelayOnline
                                      ? '☁️ Mac Codex 异地中继在线（5G 免配置直调）'
                                      : '🌙 Mac 当前休眠离线（已 0.2s 秒切内置智能体兜底）'),
                              style: TextStyle(
                                fontSize: 12.6,
                                fontWeight: FontWeight.w600,
                                color: palette.textPrimary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          ShadButton.outline(
                            size: ShadButtonSize.sm,
                            onPressed:
                                _isTestingBridge ? null : _testMacCodexBridge,
                            child: Text(_isTestingBridge ? '检测中' : '测试连通'),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 7,
                runSpacing: 7,
                children: [
                  for (final opt in const [
                    ('auto', '双模自适应（推荐）'),
                    ('builtin_only', '仅内置智能体'),
                    ('codex_only', '仅 Codex / 网关'),
                  ])
                    _buildPillChoice(
                      palette: palette,
                      selected: _agentMode == opt.$1,
                      label: opt.$2,
                      onTap: () => setState(() {
                        _agentMode = opt.$1;
                        if (opt.$1 == 'codex_only') {
                          _showMobileGatewayForm = true;
                        }
                      }),
                    ),
                ],
              ),
              if (_isDesktop) ...[
                const SizedBox(height: 12),
                LayoutBuilder(
                  builder: (context, c) {
                    if (c.maxWidth < 520) {
                      return Column(
                        children: [
                          _buildInputField(
                            palette: palette,
                            label: 'Codex 可执行路径（留空自动探测）',
                            controller: _codexPathCtrl,
                            hint: '/opt/homebrew/bin/codex',
                          ),
                          const SizedBox(height: 10),
                          _buildInputField(
                            palette: palette,
                            label: 'Codex 模型覆盖（留空默认）',
                            controller: _codexModelCtrl,
                            hint: '如 gpt-5 / o3',
                          ),
                        ],
                      );
                    }
                    return Row(
                      children: [
                        Expanded(
                          child: _buildInputField(
                            palette: palette,
                            label: 'Codex 可执行路径（留空自动探测）',
                            controller: _codexPathCtrl,
                            hint: '/opt/homebrew/bin/codex',
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: _buildInputField(
                            palette: palette,
                            label: 'Codex 模型覆盖（留空默认）',
                            controller: _codexModelCtrl,
                            hint: '如 gpt-5 / o3',
                          ),
                        ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 8),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: _desktopGatewayEnabled,
                  onChanged: (v) => setState(() => _desktopGatewayEnabled = v),
                  title: Text(
                    '开启桌面端局域网 / Tailscale 网关',
                    style: TextStyle(
                      fontSize: 13.2,
                      fontWeight: FontWeight.w600,
                      color: palette.textPrimary,
                    ),
                  ),
                  subtitle: Text(
                    '允许手机或平板远程调用本机 Codex',
                    style:
                        TextStyle(fontSize: 11.8, color: palette.textSecondary),
                  ),
                ),
                if (_desktopGatewayEnabled)
                  Row(
                    children: [
                      SizedBox(
                        width: 120,
                        child: _buildInputField(
                          palette: palette,
                          label: '端口',
                          controller: _gatewayPortCtrl,
                          hint: '17890',
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _buildInputField(
                          palette: palette,
                          label: '网关密钥 (Token)',
                          controller: _gatewayTokenCtrl,
                          hint: '自定义访问密码',
                          obscure: _obscureGatewayToken,
                          onToggleObscure: () => setState(
                              () => _obscureGatewayToken = !_obscureGatewayToken),
                        ),
                      ),
                    ],
                  ),
              ] else ...[
                const SizedBox(height: 6),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: _showMobileGatewayForm,
                  onChanged: (v) => setState(() => _showMobileGatewayForm = v),
                  title: Text(
                    '配置远程桌面 Codex 网关（高阶可选）',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: palette.textPrimary,
                    ),
                  ),
                  subtitle: Text(
                    '通过局域网或 Tailscale 连回 Mac 上的 Codex',
                    style:
                        TextStyle(fontSize: 11.8, color: palette.textSecondary),
                  ),
                ),
                if (_showMobileGatewayForm) ...[
                  _buildInputField(
                    palette: palette,
                    label: '桌面端网关地址',
                    controller: _mobileGatewayUrlCtrl,
                    hint: 'http://192.168.1.100:17890',
                  ),
                  const SizedBox(height: 10),
                  _buildInputField(
                    palette: palette,
                    label: '网关访问密钥',
                    controller: _gatewayTokenCtrl,
                    hint: '与桌面端网关密码一致',
                    obscure: _obscureGatewayToken,
                    onToggleObscure: () => setState(
                        () => _obscureGatewayToken = !_obscureGatewayToken),
                  ),
                ],
              ],
            ],
          ),
        ),

        // 2. Research & Work Context Card
        _sectionCard(
          palette: palette,
          icon: LucideIcons.compass,
          title: '课题感知与正文灵犀导读',
          subtitle: '对契合活跃课题的文章自动生成折叠式共鸣微胶囊',
          trailing: _isDesktop
              ? ShadButton.outline(
                  size: ShadButtonSize.sm,
                  onPressed: _addWatchDirectory,
                  child: const Text('+ 只读目录'),
                )
              : null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_isDesktop) ...[
                if (_watchDirs.isNotEmpty) ...[
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final dir in _watchDirs)
                        Chip(
                          avatar: Icon(LucideIcons.folderLock,
                              size: 14, color: palette.accent),
                          label: Text(dir, style: const TextStyle(fontSize: 12)),
                          onDeleted: () {
                            setState(() => _watchDirs.remove(dir));
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                ],
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: _scanCodexHistory,
                  onChanged: (v) => setState(() => _scanCodexHistory = v),
                  title: Text(
                    '只读感知本机 ~/.codex 近期调研主题',
                    style:
                        TextStyle(fontSize: 13.2, color: palette.textPrimary),
                  ),
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: _useExternalMcp,
                  onChanged: (v) => setState(() => _useExternalMcp = v),
                  title: Text(
                    '联动外部协作 MCP（GitHub / Notion / 飞书等）',
                    style:
                        TextStyle(fontSize: 13.2, color: palette.textPrimary),
                  ),
                ),
              ],
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                value: _autoReadingHints,
                onChanged: (v) => setState(() => _autoReadingHints = v),
                title: Text(
                  '阅读正文开启「课题共鸣微胶囊」',
                  style: TextStyle(
                    fontSize: 13.2,
                    fontWeight: FontWeight.w600,
                    color: palette.textPrimary,
                  ),
                ),
                subtitle: Text(
                  '默认收起为单行微胶囊，点击才展开详情',
                  style:
                      TextStyle(fontSize: 11.8, color: palette.textSecondary),
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 7,
                runSpacing: 7,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    '后台刷新间隔：',
                    style:
                        TextStyle(fontSize: 12, color: palette.textSecondary),
                  ),
                  for (final h in const [3, 6, 12, 24])
                    _buildPillChoice(
                      palette: palette,
                      selected: _refreshHours == h,
                      label: '$h 小时',
                      onTap: () => setState(() => _refreshHours = h),
                    ),
                ],
              ),
            ],
          ),
        ),

        // 3. Vision & Adaptive SVG/Bitmap Image Engine Card
        _sectionCard(
          palette: palette,
          icon: LucideIcons.imagePlus,
          title: '视觉图解与生图引擎',
          subtitle: '架构图自动采用高清中文矢量，海报与封面调用生图模型并同步 OSS',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 7,
                runSpacing: 7,
                children: [
                  for (final p in [
                    ('auto', '智能自适应（推荐）'),
                    ('openai_image', 'OpenAI / Flux'),
                    ('gemini_imagen', 'Gemini Imagen'),
                    ('doubao_seedream', '豆包 Seedream'),
                    if (_isDesktop) ('codex_mcp', 'Codex 生图 MCP'),
                    ('svg_vector_only', '纯中文矢量（零消耗）'),
                  ])
                    _buildPillChoice(
                      palette: palette,
                      selected: _imageProvider == p.$1,
                      label: p.$2,
                      onTap: () => setState(() => _imageProvider = p.$1),
                    ),
                ],
              ),
              if (_imageProvider != 'svg_vector_only' &&
                  _imageProvider != 'codex_mcp') ...[
                const SizedBox(height: 8),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: _imageReuseAiConfig,
                  onChanged: (v) => setState(() => _imageReuseAiConfig = v),
                  title: Text(
                    '直接复用「API 与 AI 引擎」密钥配置',
                    style: TextStyle(
                      fontSize: 13.2,
                      fontWeight: FontWeight.w600,
                      color: palette.textPrimary,
                    ),
                  ),
                ),
                if (!_imageReuseAiConfig) ...[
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
                  const SizedBox(height: 10),
                ],
                _buildInputField(
                  palette: palette,
                  label: '生图模型 ID',
                  controller: _imageModelCtrl,
                  hint: 'gpt-image-1 / doubao-seedream-3-0-t2i-250415',
                ),
              ],
            ],
          ),
        ),

        Align(
          alignment: Alignment.centerRight,
          child: ShadButton(
            onPressed: _isSaving ? null : () => _saveAll(),
            icon: _isSaving
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white),
                  )
                : const Icon(LucideIcons.check, size: 15),
            child: Text(_isSaving ? '保存中…' : '保存智能体设置'),
          ),
        ),
      ],
    );
  }
}
