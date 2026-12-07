import 'dart:async';

import 'package:flutter/material.dart';
import 'package:readerq_ffi/readerq_ffi.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../services/reader_haptics.dart';
import '../../theme/reader_theme.dart';

class SpecializedModelOption {
  final String id;
  final String title;
  final String subtitle;
  final String group;
  final String? badge;

  const SpecializedModelOption({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.group,
    this.badge,
  });
}

/// Searchable Combobox for local macOS/Desktop Codex CLI model selection (`~/.codex/models_cache.json`).
/// Includes pinned "Auto-select optimal model (Recommended)" empty-string option + live discovered models + custom input.
class CodexModelCombobox extends StatefulWidget {
  final ReaderPalette palette;
  final TextEditingController controller;
  final List<Map<String, dynamic>> discoveredModels;
  final String? effectiveDefaultModel;
  final bool isProbing;
  final VoidCallback onRefreshProbe;
  final ValueChanged<String>? onSelected;

  const CodexModelCombobox({
    super.key,
    required this.palette,
    required this.controller,
    required this.discoveredModels,
    required this.effectiveDefaultModel,
    required this.isProbing,
    required this.onRefreshProbe,
    this.onSelected,
  });

  @override
  State<CodexModelCombobox> createState() => _CodexModelComboboxState();
}

class _CodexModelComboboxState extends State<CodexModelCombobox> {
  final TextEditingController _searchCtrl = TextEditingController();
  bool _expanded = false;
  String _query = '';

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onCtrlChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onCtrlChanged);
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onCtrlChanged() {
    if (mounted) setState(() {});
  }

  List<SpecializedModelOption> _buildOptions() {
    final out = <SpecializedModelOption>[];
    for (final raw in widget.discoveredModels) {
      final id = (raw['id'] ?? '').toString().trim();
      if (id.isEmpty) continue;
      final display = (raw['display_name'] ?? id).toString().trim();
      final desc = (raw['description'] ?? '').toString().trim();
      final isDefault = widget.effectiveDefaultModel == id;
      out.add(
        SpecializedModelOption(
          id: id,
          title: display,
          subtitle: desc.isEmpty ? id : '$id · $desc',
          group: '本机 Codex 可用模型',
          badge: isDefault ? '默认优选' : null,
        ),
      );
    }
    return out;
  }

  void _commitValue(String val) {
    ReaderHaptics.selectionTick();
    widget.controller.text = val;
    widget.controller.selection = TextSelection.collapsed(offset: val.length);
    setState(() {
      _expanded = false;
      _query = '';
      _searchCtrl.clear();
    });
    widget.onSelected?.call(val);
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final current = widget.controller.text.trim();
    final options = _buildOptions();
    final defLabel = (widget.effectiveDefaultModel ?? '').trim();
    final filtered = options.where((o) {
      final q = _query.trim().toLowerCase();
      if (q.isEmpty) return true;
      return '${o.id} ${o.title} ${o.subtitle}'.toLowerCase().contains(q);
    }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Codex 模型选择（留空自动优选）',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: palette.textSecondary,
                ),
              ),
            ),
            GestureDetector(
              onTap: () => setState(() => _expanded = !_expanded),
              child: Text(
                options.isNotEmpty
                    ? '已读取 ${options.length} 个可用模型'
                    : '点击选择模型',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: palette.accent,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 5),
        ShadInput(
          controller: widget.controller,
          placeholder: Text(
            defLabel.isNotEmpty
                ? '✨ 自动优选可用模型（当前：$defLabel）'
                : '✨ 自动优选可用模型（推荐）',
          ),
          suffix: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (current.isNotEmpty)
                Tooltip(
                  message: '恢复自动优选默认模型',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: () => _commitValue(''),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        LucideIcons.rotateCcw,
                        size: 13.5,
                        color: palette.textMuted,
                      ),
                    ),
                  ),
                ),
              Tooltip(
                message: '刷新本机 ~/.codex 可用模型列表',
                child: InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: widget.isProbing ? null : widget.onRefreshProbe,
                  child: Padding(
                    padding: const EdgeInsets.all(5),
                    child: Icon(
                      LucideIcons.refreshCw,
                      size: 13.5,
                      color: widget.isProbing
                          ? palette.accent
                          : palette.textSecondary,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 2),
              InkWell(
                borderRadius: BorderRadius.circular(7),
                onTap: () => setState(() => _expanded = !_expanded),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: _expanded
                        ? palette.accentSoft
                        : palette.surfaceElevated,
                    borderRadius: BorderRadius.circular(7),
                    border: Border.all(
                      color: _expanded ? palette.accent : palette.border,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _expanded
                            ? '收起'
                            : (options.isNotEmpty
                                ? '选择 (${options.length})'
                                : '选择'),
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color:
                              _expanded ? palette.accent : palette.textSecondary,
                        ),
                      ),
                      const SizedBox(width: 3),
                      Icon(
                        _expanded
                            ? LucideIcons.chevronUp
                            : LucideIcons.chevronsUpDown,
                        size: 13,
                        color:
                            _expanded ? palette.accent : palette.textSecondary,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        if (_expanded) ...[
          const SizedBox(height: 8),
          Container(
            decoration: BoxDecoration(
              color: palette.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: palette.accent.withValues(alpha: 0.45)),
              boxShadow: [
                BoxShadow(
                  color: Colors.black
                      .withValues(alpha: palette.isDark ? 0.28 : 0.06),
                  blurRadius: 14,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
                  child: SizedBox(
                    height: 34,
                    child: ShadInput(
                      controller: _searchCtrl,
                      onChanged: (v) => setState(() => _query = v),
                      placeholder: Text(
                        '搜索 Codex 模型或直接输入自定义 slug…',
                        style:
                            TextStyle(fontSize: 12, color: palette.textMuted),
                      ),
                      style:
                          TextStyle(fontSize: 12.5, color: palette.textPrimary),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 6,
                      ),
                      prefix: Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: Icon(
                          LucideIcons.search,
                          size: 13.5,
                          color: palette.textMuted,
                        ),
                      ),
                    ),
                  ),
                ),
                Divider(height: 1, color: palette.border),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 270),
                  child: ListView(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    shrinkWrap: true,
                    children: [
                      // Pinned Auto-Select Optimal Option
                      if (_query.trim().isEmpty ||
                          '自动优选默认推荐 auto'.contains(_query.trim().toLowerCase()))
                        _buildOptionRow(
                          palette: palette,
                          selected: current.isEmpty || current == 'auto',
                          title: '✨ 自动优选可用模型（推荐）',
                          subtitle: defLabel.isNotEmpty
                              ? '自动匹配当前账号可用旗舰模型（当前：$defLabel）'
                              : '自动从 ~/.codex 匹配账号可用模型，避免权限报错',
                          badge: '推荐',
                          onTap: () => _commitValue(''),
                        ),
                      for (final opt in filtered)
                        _buildOptionRow(
                          palette: palette,
                          selected: current == opt.id,
                          title: opt.title,
                          subtitle: opt.subtitle,
                          badge: opt.badge,
                          onTap: () => _commitValue(opt.id),
                        ),
                      if (_query.trim().isNotEmpty &&
                          !options.any(
                              (o) => o.id.toLowerCase() == _query.trim().toLowerCase()))
                        _buildOptionRow(
                          palette: palette,
                          selected: false,
                          title: '使用自定义 Codex 模型：「${_query.trim()}」',
                          subtitle: '直接传入 codex exec -m 参数',
                          badge: '自定义',
                          onTap: () => _commitValue(_query.trim()),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildOptionRow({
    required ReaderPalette palette,
    required bool selected,
    required String title,
    required String subtitle,
    String? badge,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8.5),
        color: selected ? palette.accentSoft.withValues(alpha: 0.65) : null,
        child: Row(
          children: [
            Icon(
              selected ? LucideIcons.check : LucideIcons.sparkles,
              size: 14,
              color: selected ? palette.accent : palette.textMuted,
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.8,
                            fontWeight:
                                selected ? FontWeight.w700 : FontWeight.w600,
                            color: selected
                                ? palette.accent
                                : palette.textPrimary,
                          ),
                        ),
                      ),
                      if (badge != null) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: palette.accentSoft,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            badge,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: palette.accent,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 1.5),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.2,
                      color: palette.textSecondary,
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
}

/// Dynamic Searchable Combobox for Image Generation Model IDs (`gpt-image-1`, `FLUX`, `Imagen 3`, `Seedream`, + live `/models` image models).
class ImageModelCombobox extends StatefulWidget {
  final ReaderPalette palette;
  final TextEditingController modelController;
  final String imageProvider;
  final TextEditingController baseUrlController;
  final TextEditingController apiKeyController;
  final ValueChanged<String>? onModelSelected;

  const ImageModelCombobox({
    super.key,
    required this.palette,
    required this.modelController,
    required this.imageProvider,
    required this.baseUrlController,
    required this.apiKeyController,
    this.onModelSelected,
  });

  @override
  State<ImageModelCombobox> createState() => _ImageModelComboboxState();
}

class _ImageModelComboboxState extends State<ImageModelCombobox> {
  final TextEditingController _searchCtrl = TextEditingController();
  bool _expanded = false;
  bool _isLoadingRemote = false;
  String _query = '';
  List<String> _remoteImageModels = const [];
  Timer? _debounce;

  static const List<SpecializedModelOption> _curatedPresets = [
    // OpenAI
    SpecializedModelOption(
      id: 'gpt-image-1',
      title: 'gpt-image-1',
      subtitle: 'OpenAI 旗舰多模态高保真生图与排版模型',
      group: 'OpenAI 图像系列',
      badge: '推荐',
    ),
    SpecializedModelOption(
      id: 'gpt-image-1-mini',
      title: 'gpt-image-1-mini',
      subtitle: 'OpenAI 轻量高速高性价比生图模型',
      group: 'OpenAI 图像系列',
    ),
    SpecializedModelOption(
      id: 'dall-e-3',
      title: 'dall-e-3',
      subtitle: 'DALL·E 3 经典创意海报与概念插画模型',
      group: 'OpenAI 图像系列',
    ),
    // FLUX / Open Source
    SpecializedModelOption(
      id: 'black-forest-labs/FLUX.1.1-pro',
      title: 'black-forest-labs/FLUX.1.1-pro',
      subtitle: 'FLUX 1.1 Pro · 杂志级摄影光影与构图质感',
      group: 'FLUX 与先锋生图系列',
    ),
    SpecializedModelOption(
      id: 'black-forest-labs/FLUX.1-schnell',
      title: 'black-forest-labs/FLUX.1-schnell',
      subtitle: 'FLUX.1 Schnell · 亚秒级极速封面与插画生成',
      group: 'FLUX 与先锋生图系列',
    ),
    SpecializedModelOption(
      id: 'Kwai-Kolors/Kolors',
      title: 'Kwai-Kolors/Kolors',
      subtitle: '快手可图 Kolors · 国风与中文意境生图',
      group: 'FLUX 与先锋生图系列',
    ),
    // Gemini Imagen
    SpecializedModelOption(
      id: 'imagen-3.0-generate-002',
      title: 'imagen-3.0-generate-002',
      subtitle: 'Google Imagen 3 · 旗舰高细节写实与艺术生图',
      group: 'Google Imagen 系列',
      badge: 'Gemini 推荐',
    ),
    SpecializedModelOption(
      id: 'gemini-2.5-flash-image-preview',
      title: 'gemini-2.5-flash-image-preview',
      subtitle: 'Gemini 2.5 Flash 原生多模态生图预览版',
      group: 'Google Imagen 系列',
    ),
    // Doubao Seedream
    SpecializedModelOption(
      id: 'doubao-seedream-4-0-250828',
      title: 'doubao-seedream-4-0-250828',
      subtitle: '豆包 Seedream 4.0 · 最新超清中文海报与插画引擎',
      group: '豆包 Seedream / 火山方舟',
      badge: '豆包推荐',
    ),
    SpecializedModelOption(
      id: 'doubao-seedream-3-0-t2i-250415',
      title: 'doubao-seedream-3-0-t2i-250415',
      subtitle: '豆包 Seedream 3.0 · 稳定高质感文生图模型',
      group: '豆包 Seedream / 火山方舟',
    ),
  ];

  static bool _looksLikeImageModel(String id) {
    final low = id.toLowerCase();
    const tokens = [
      'image',
      'dall-e',
      'dalle',
      'flux',
      'imagen',
      'seedream',
      'kolors',
      'wanx',
      'ideogram',
      'recraft',
      'stable-diffusion',
      'sdxl',
      'midjourney',
      'hunyuan-dit',
      'cogview',
      'qwen-image',
    ];
    for (final t in tokens) {
      if (low.contains(t)) return true;
    }
    return false;
  }

  String get _effectiveBaseUrl {
    final v = widget.baseUrlController.text.trim();
    return v.isEmpty ? 'https://api.openai.com/v1' : v;
  }

  String get _effectiveApiKey => widget.apiKeyController.text.trim();

  @override
  void initState() {
    super.initState();
    widget.modelController.addListener(_onModelTextChanged);
    widget.baseUrlController.addListener(_scheduleProbe);
    widget.apiKeyController.addListener(_scheduleProbe);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _loadCachedAndProbe(silent: true);
      }
    });
  }

  @override
  void didUpdateWidget(covariant ImageModelCombobox oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.baseUrlController != widget.baseUrlController ||
        oldWidget.apiKeyController != widget.apiKeyController) {
      oldWidget.baseUrlController.removeListener(_scheduleProbe);
      oldWidget.apiKeyController.removeListener(_scheduleProbe);
      widget.baseUrlController.addListener(_scheduleProbe);
      widget.apiKeyController.addListener(_scheduleProbe);
      _loadCachedAndProbe(silent: true);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    widget.modelController.removeListener(_onModelTextChanged);
    widget.baseUrlController.removeListener(_scheduleProbe);
    widget.apiKeyController.removeListener(_scheduleProbe);
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onModelTextChanged() {
    if (mounted) setState(() {});
  }

  void _scheduleProbe() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 700), () {
      if (mounted) _loadCachedAndProbe(silent: true);
    });
  }

  Future<void> _loadCachedAndProbe({required bool silent}) async {
    if (!ReaderQCoreBridge.instance.isInitialized) return;
    final baseUrl = _effectiveBaseUrl;
    final apiKey = _effectiveApiKey;
    try {
      final cached = await ReaderQCoreBridge.instance.call(
        'get_cached_ai_models',
        {'base_url': baseUrl},
      );
      if (mounted && cached is Map<String, dynamic>) {
        _ingestRawModels(cached['models']);
      }
    } catch (_) {}

    if (apiKey.isEmpty || apiKey.contains('•')) return;
    if (!silent) setState(() => _isLoadingRemote = true);
    try {
      final task = ReaderQCoreBridge.instance.invokeStream('list_ai_models', {
        'base_url': baseUrl,
        'api_key': apiKey,
      });
      final res = await task.result;
      if (mounted && res is Map<String, dynamic>) {
        _ingestRawModels(res['models']);
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _isLoadingRemote = false);
    }
  }

  void _ingestRawModels(dynamic rawList) {
    if (rawList is! List) return;
    final discovered = <String>[];
    for (final item in rawList) {
      if (item is Map) {
        final id = (item['id'] ?? '').toString().trim();
        if (id.isNotEmpty && _looksLikeImageModel(id)) {
          if (!discovered.contains(id)) discovered.add(id);
        }
      }
    }
    if (mounted) {
      setState(() => _remoteImageModels = discovered);
    }
  }

  List<SpecializedModelOption> _orderedOptions() {
    final preferredGroup = switch (widget.imageProvider) {
      'openai_image' => 'OpenAI 图像系列',
      'gemini_imagen' => 'Google Imagen 系列',
      'doubao_seedream' => '豆包 Seedream / 火山方舟',
      _ => null,
    };

    final presetIds = _curatedPresets.map((e) => e.id.toLowerCase()).toSet();
    final remoteExtras = _remoteImageModels
        .where((id) => !presetIds.contains(id.toLowerCase()))
        .map(
          (id) => SpecializedModelOption(
            id: id,
            title: id,
            subtitle: '从当前 API 端点 /models 实时枚举到的图像模型',
            group: '当前端点可用生图模型',
            badge: '端点实测',
          ),
        )
        .toList();

    final sortedPresets = List<SpecializedModelOption>.from(_curatedPresets);
    if (preferredGroup != null) {
      sortedPresets.sort((a, b) {
        final aMatch = a.group == preferredGroup ? 0 : 1;
        final bMatch = b.group == preferredGroup ? 0 : 1;
        return aMatch.compareTo(bMatch);
      });
    }
    return [...remoteExtras, ...sortedPresets];
  }

  void _commitModel(String id) {
    ReaderHaptics.selectionTick();
    widget.modelController.text = id;
    widget.modelController.selection =
        TextSelection.collapsed(offset: id.length);
    setState(() {
      _expanded = false;
      _query = '';
      _searchCtrl.clear();
    });
    widget.onModelSelected?.call(id);
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final current = widget.modelController.text.trim();
    final allOpts = _orderedOptions();
    final q = _query.trim().toLowerCase();
    final filtered = allOpts.where((o) {
      if (q.isEmpty) return true;
      return '${o.id} ${o.title} ${o.subtitle} ${o.group}'
          .toLowerCase()
          .contains(q);
    }).toList();

    // Group preserving order
    final grouped = <String, List<SpecializedModelOption>>{};
    for (final o in filtered) {
      grouped.putIfAbsent(o.group, () => []).add(o);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '生图模型选择 (Image Model ID)',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: palette.textSecondary,
                ),
              ),
            ),
            GestureDetector(
              onTap: () => setState(() => _expanded = !_expanded),
              child: Text(
                _remoteImageModels.isNotEmpty
                    ? '端点发现 ${_remoteImageModels.length} 个 · 共 ${allOpts.length} 个可选'
                    : '内置 ${allOpts.length} 款主流生图模型可选',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: palette.accent,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 5),
        ShadInput(
          controller: widget.modelController,
          placeholder: const Text('选择生图模型，或输入火山方舟 ep-xxx / 自定义 ID'),
          suffix: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Tooltip(
                message: '从生图 API 端点刷新可用图像模型列表',
                child: InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: _isLoadingRemote
                      ? null
                      : () => _loadCachedAndProbe(silent: false),
                  child: Padding(
                    padding: const EdgeInsets.all(5),
                    child: Icon(
                      LucideIcons.refreshCw,
                      size: 13.5,
                      color: _isLoadingRemote
                          ? palette.accent
                          : palette.textSecondary,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 2),
              InkWell(
                borderRadius: BorderRadius.circular(7),
                onTap: () => setState(() => _expanded = !_expanded),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: _expanded
                        ? palette.accentSoft
                        : palette.surfaceElevated,
                    borderRadius: BorderRadius.circular(7),
                    border: Border.all(
                      color: _expanded ? palette.accent : palette.border,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _expanded ? '收起' : '选择 (${allOpts.length})',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color:
                              _expanded ? palette.accent : palette.textSecondary,
                        ),
                      ),
                      const SizedBox(width: 3),
                      Icon(
                        _expanded
                            ? LucideIcons.chevronUp
                            : LucideIcons.chevronsUpDown,
                        size: 13,
                        color:
                            _expanded ? palette.accent : palette.textSecondary,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        if (_expanded) ...[
          const SizedBox(height: 8),
          Container(
            decoration: BoxDecoration(
              color: palette.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: palette.accent.withValues(alpha: 0.45)),
              boxShadow: [
                BoxShadow(
                  color: Colors.black
                      .withValues(alpha: palette.isDark ? 0.28 : 0.06),
                  blurRadius: 14,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
                  child: SizedBox(
                    height: 34,
                    child: ShadInput(
                      controller: _searchCtrl,
                      onChanged: (v) => setState(() => _query = v),
                      placeholder: Text(
                        '搜索生图模型（如 gpt-image / flux / imagen / seedream / ep-）…',
                        style:
                            TextStyle(fontSize: 12, color: palette.textMuted),
                      ),
                      style:
                          TextStyle(fontSize: 12.5, color: palette.textPrimary),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 6,
                      ),
                      prefix: Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: Icon(
                          LucideIcons.search,
                          size: 13.5,
                          color: palette.textMuted,
                        ),
                      ),
                    ),
                  ),
                ),
                Divider(height: 1, color: palette.border),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 286),
                  child: ListView(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    shrinkWrap: true,
                    children: [
                      for (final entry in grouped.entries) ...[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                          child: Text(
                            entry.key,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              color: palette.textMuted,
                            ),
                          ),
                        ),
                        for (final opt in entry.value)
                          InkWell(
                            onTap: () => _commitModel(opt.id),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              color: current == opt.id
                                  ? palette.accentSoft.withValues(alpha: 0.65)
                                  : null,
                              child: Row(
                                children: [
                                  Icon(
                                    current == opt.id
                                        ? LucideIcons.check
                                        : LucideIcons.image,
                                    size: 14,
                                    color: current == opt.id
                                        ? palette.accent
                                        : palette.textMuted,
                                  ),
                                  const SizedBox(width: 9),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Flexible(
                                              child: Text(
                                                opt.title,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 12.6,
                                                  fontWeight: current == opt.id
                                                      ? FontWeight.w700
                                                      : FontWeight.w600,
                                                  color: current == opt.id
                                                      ? palette.accent
                                                      : palette.textPrimary,
                                                ),
                                              ),
                                            ),
                                            if (opt.badge != null) ...[
                                              const SizedBox(width: 6),
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 6,
                                                  vertical: 1.5,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: palette.accentSoft,
                                                  borderRadius:
                                                      BorderRadius.circular(999),
                                                ),
                                                child: Text(
                                                  opt.badge!,
                                                  style: TextStyle(
                                                    fontSize: 10,
                                                    fontWeight: FontWeight.w700,
                                                    color: palette.accent,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                        const SizedBox(height: 1.5),
                                        Text(
                                          opt.subtitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 11.2,
                                            color: palette.textSecondary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                      if (q.isNotEmpty &&
                          !allOpts.any((o) => o.id.toLowerCase() == q))
                        InkWell(
                          onTap: () => _commitModel(_query.trim()),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  LucideIcons.plus,
                                  size: 14,
                                  color: palette.accent,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    '使用自定义生图模型 / 接入点 ID：「${_query.trim()}」',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                      color: palette.accent,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
