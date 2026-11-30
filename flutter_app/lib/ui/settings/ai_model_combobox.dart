import 'dart:async';

import 'package:flutter/material.dart';
import 'package:readerq_ffi/readerq_ffi.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../theme/reader_theme.dart';

class AiDiscoveredModel {
  final String id;
  final String? ownedBy;
  final String? displayName;

  const AiDiscoveredModel({
    required this.id,
    this.ownedBy,
    this.displayName,
  });

  factory AiDiscoveredModel.fromJson(Map<String, dynamic> j) {
    return AiDiscoveredModel(
      id: (j['id'] ?? '').toString().trim(),
      ownedBy: (j['owned_by'] as String?)?.trim(),
      displayName: (j['display_name'] as String?)?.trim(),
    );
  }
}

class AiModelCatalogHelper {
  static const List<String> _nonChatTokens = [
    'embedding',
    'text-embed',
    'embed-',
    'bge-',
    'm3e-',
    'jina-embeddings',
    'whisper',
    'tts-',
    'tts_',
    'cosyvoice',
    'speech',
    'sensevoice',
    'paraformer',
    'canary-tts',
    'playai-tts',
    'dall-e',
    'dalle',
    'flux',
    'stable-diffusion',
    'sdxl',
    'midjourney',
    'imagen',
    'kolors',
    'ideogram',
    'recraft',
    'sora',
    'kling',
    'veo',
    'wanx',
    'cogvideo',
    'seedance',
    'hailuo',
    'rerank',
    'moderation',
    'babbage-002',
    'davinci-002',
  ];

  static final RegExp _openaiReasoningRe =
      RegExp(r'(^|/|-)(o1|o3|o4)($|-)');

  static const List<String> seriesOrder = [
    'DeepSeek 系列',
    'OpenAI / GPT 系列',
    'Anthropic / Claude 系列',
    'Google / Gemini 系列',
    'Qwen / 通义系列',
    'GLM / 智谱系列',
    'Kimi / Moonshot 系列',
    'xAI / Grok 系列',
    '豆包 / 火山系列',
    'MiniMax 系列',
    'Meta / Llama 系列',
    'Mistral 系列',
    '其他可用模型',
  ];

  static bool isNonChatModel(String modelId) {
    final low = modelId.trim().toLowerCase();
    if (low.isEmpty) return true;
    for (final tok in _nonChatTokens) {
      if (low.contains(tok)) return true;
    }
    return false;
  }

  static String classifySeries(AiDiscoveredModel m) {
    final low = m.id.toLowerCase();
    final owner = (m.ownedBy ?? '').toLowerCase();
    if (low.contains('deepseek') || owner.contains('deepseek')) {
      return 'DeepSeek 系列';
    }
    if (low.contains('gpt-') ||
        low.contains('chatgpt-') ||
        _openaiReasoningRe.hasMatch(low)) {
      return 'OpenAI / GPT 系列';
    }
    if (low.contains('claude') || owner.contains('anthropic')) {
      return 'Anthropic / Claude 系列';
    }
    if (low.contains('gemini') || low.contains('gemma')) {
      return 'Google / Gemini 系列';
    }
    if (low.contains('qwen') || low.contains('qwq') || low.contains('qvq')) {
      return 'Qwen / 通义系列';
    }
    if (low.contains('glm')) {
      return 'GLM / 智谱系列';
    }
    if (low.contains('kimi') || low.contains('moonshot')) {
      return 'Kimi / Moonshot 系列';
    }
    if (low.contains('grok') || owner.contains('xai')) {
      return 'xAI / Grok 系列';
    }
    if (low.contains('doubao') || low.startsWith('ep-')) {
      return '豆包 / 火山系列';
    }
    if (low.contains('minimax') || low.contains('abab')) {
      return 'MiniMax 系列';
    }
    if (low.contains('llama')) {
      return 'Meta / Llama 系列';
    }
    if (low.contains('mistral') ||
        low.contains('mixtral') ||
        low.contains('codestral') ||
        low.contains('pixtral')) {
      return 'Mistral 系列';
    }
    return '其他可用模型';
  }

  static bool matchesQuery(AiDiscoveredModel m, String rawQuery) {
    final q = rawQuery.trim().toLowerCase();
    if (q.isEmpty) return true;
    final parts = q.split(RegExp(r'\s+')).where((p) => p.isNotEmpty);
    final hay =
        '${m.id} ${m.displayName ?? ''} ${m.ownedBy ?? ''}'.toLowerCase();
    for (final p in parts) {
      if (!hay.contains(p)) return false;
    }
    return true;
  }
}

enum _RowKind { pinnedCurrent, sectionHeader, modelItem, customCommit }

class _DropdownFlatRow {
  final _RowKind kind;
  final String? title;
  final int? count;
  final AiDiscoveredModel? model;
  final String? customModelId;

  const _DropdownFlatRow.pinned(this.model)
      : kind = _RowKind.pinnedCurrent,
        title = null,
        count = null,
        customModelId = null;

  const _DropdownFlatRow.header(this.title, this.count)
      : kind = _RowKind.sectionHeader,
        model = null,
        customModelId = null;

  const _DropdownFlatRow.item(this.model)
      : kind = _RowKind.modelItem,
        title = null,
        count = null,
        customModelId = null;

  const _DropdownFlatRow.custom(this.customModelId)
      : kind = _RowKind.customCommit,
        title = null,
        count = null,
        model = null;
}

/// Dynamic URL-enumerated AI Model Combobox:
/// - Free manual input in `ShadInput` + expandable searchable grouped model selector
/// - Instant SQLite cached hydration + silent auto-fetch + 650ms debounced re-fetch on URL/Key edit
/// - Graceful non-blocking degradation when a custom relay does not expose `/models`
class AiModelCombobox extends StatefulWidget {
  final ReaderPalette palette;
  final TextEditingController modelController;
  final TextEditingController baseUrlController;
  final TextEditingController apiKeyController;
  final ValueChanged<String>? onModelSelected;

  const AiModelCombobox({
    super.key,
    required this.palette,
    required this.modelController,
    required this.baseUrlController,
    required this.apiKeyController,
    this.onModelSelected,
  });

  @override
  State<AiModelCombobox> createState() => _AiModelComboboxState();
}

class _AiModelComboboxState extends State<AiModelCombobox>
    with SingleTickerProviderStateMixin {
  final TextEditingController _filterCtrl = TextEditingController();
  late final AnimationController _spinCtrl;

  List<AiDiscoveredModel> _allModels = const [];
  bool _isLoading = false;
  bool _isExpanded = false;
  bool _showAllRawModels = false;
  String _filterQuery = '';
  String? _subtleNote;
  bool _fromCacheOnly = false;

  Timer? _debounceTimer;
  int _fetchGeneration = 0;
  String _lastSourceSignature = '';
  String _lastBaseUrlForCache = '';

  String get _effectiveBaseUrl {
    final v = widget.baseUrlController.text.trim();
    return v.isEmpty ? 'https://api.openai.com/v1' : v;
  }

  String get _effectiveApiKey => widget.apiKeyController.text.trim();

  @override
  void initState() {
    super.initState();
    _spinCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
    widget.baseUrlController.addListener(_onEndpointOrKeyChanged);
    widget.apiKeyController.addListener(_onEndpointOrKeyChanged);
    widget.modelController.addListener(_onModelTextChanged);

    _lastBaseUrlForCache = _effectiveBaseUrl;
    _lastSourceSignature = '$_effectiveBaseUrl::$_effectiveApiKey';

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _loadCachedModelsSync(_effectiveBaseUrl);
      if (_canAutoProbe(_effectiveBaseUrl, _effectiveApiKey)) {
        _fetchRemoteModels(silent: true);
      } else if (_effectiveApiKey.isEmpty && _allModels.isEmpty) {
        setState(() {
          _subtleNote = '填写 Key 后自动枚举模型，或直接输入';
        });
      }
    });
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    widget.baseUrlController.removeListener(_onEndpointOrKeyChanged);
    widget.apiKeyController.removeListener(_onEndpointOrKeyChanged);
    widget.modelController.removeListener(_onModelTextChanged);
    _filterCtrl.dispose();
    _spinCtrl.dispose();
    super.dispose();
  }

  void _onModelTextChanged() {
    if (mounted) setState(() {});
  }

  bool _canAutoProbe(String baseUrl, String apiKey) {
    final low = baseUrl.toLowerCase();
    if (!low.startsWith('http://') && !low.startsWith('https://')) {
      return false;
    }
    final uri = Uri.tryParse(baseUrl);
    if (uri == null || uri.host.trim().isEmpty) return false;
    final isLocalHost = uri.host == 'localhost' ||
        uri.host == '127.0.0.1' ||
        uri.host.startsWith('192.168.') ||
        uri.host.startsWith('10.');
    if (isLocalHost) return true;
    return apiKey.isNotEmpty && !apiKey.contains('•');
  }

  void _onEndpointOrKeyChanged() {
    final nextBase = _effectiveBaseUrl;
    final nextKey = _effectiveApiKey;
    final sig = '$nextBase::$nextKey';
    if (sig == _lastSourceSignature) return;
    _lastSourceSignature = sig;

    if (nextBase != _lastBaseUrlForCache) {
      _lastBaseUrlForCache = nextBase;
      _loadCachedModelsSync(nextBase);
    }

    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 650), () {
      if (!mounted) return;
      if (_canAutoProbe(nextBase, nextKey)) {
        _fetchRemoteModels(silent: true);
      } else if (nextKey.isEmpty && _allModels.isEmpty) {
        setState(() {
          _subtleNote = '填写 Key 后自动枚举模型，或直接输入';
        });
      }
    });
  }

  Future<void> _loadCachedModelsSync(String baseUrl) async {
    if (!ReaderQCoreBridge.instance.isInitialized) return;
    try {
      final res = await ReaderQCoreBridge.instance.call(
        'get_cached_ai_models',
        {'base_url': baseUrl},
      );
      if (!mounted || baseUrl != _effectiveBaseUrl) return;
      if (res is Map<String, dynamic>) {
        final parsed = _extractModelList(res);
        setState(() {
          _allModels = parsed;
          _fromCacheOnly = parsed.isNotEmpty;
          if (parsed.isNotEmpty) {
            _subtleNote = null;
          }
        });
      }
    } catch (_) {
      // Ignore cache misses silently
    }
  }

  List<AiDiscoveredModel> _extractModelList(Map<String, dynamic> map) {
    final raw = map['models'];
    if (raw is! List) return const [];
    final out = <AiDiscoveredModel>[];
    for (final item in raw) {
      if (item is Map<String, dynamic>) {
        final m = AiDiscoveredModel.fromJson(item);
        if (m.id.isNotEmpty) out.add(m);
      } else if (item is Map) {
        final m = AiDiscoveredModel.fromJson(Map<String, dynamic>.from(item));
        if (m.id.isNotEmpty) out.add(m);
      }
    }
    return out;
  }

  Future<void> _fetchRemoteModels({required bool silent}) async {
    if (!ReaderQCoreBridge.instance.isInitialized) return;
    final baseUrl = _effectiveBaseUrl;
    final apiKey = _effectiveApiKey;
    final uri = Uri.tryParse(baseUrl);
    if (uri == null || uri.host.trim().isEmpty) {
      if (!silent && mounted) {
        setState(() {
          _subtleNote = '请先填写有效的 API Base URL';
        });
      }
      return;
    }

    final gen = ++_fetchGeneration;
    setState(() {
      _isLoading = true;
      if (!silent) _subtleNote = null;
    });
    _spinCtrl.repeat();

    try {
      final task = ReaderQCoreBridge.instance.invokeStream(
        'list_ai_models',
        {
          'base_url': baseUrl,
          'api_key': apiKey,
        },
      );
      final res = await task.result as Map<String, dynamic>;
      if (!mounted || gen != _fetchGeneration) return;
      final models = _extractModelList(res);
      setState(() {
        _isLoading = false;
        _fromCacheOnly = false;
        if (models.isNotEmpty) {
          _allModels = models;
          _subtleNote = null;
        } else if (_allModels.isEmpty) {
          _subtleNote = '端点返回空模型列表，可直接手动输入';
        }
      });
    } catch (e) {
      if (!mounted || gen != _fetchGeneration) return;
      final msg = e.toString();
      setState(() {
        _isLoading = false;
        if (_allModels.isEmpty) {
          if (apiKey.isEmpty || msg.contains('API Key')) {
            _subtleNote = '填写有效 Key 后可自动枚举，或直接输入';
          } else {
            _subtleNote = '当前端点不支持自动枚举，可直接手动输入';
          }
        }
      });
    } finally {
      if (mounted && gen == _fetchGeneration) {
        _spinCtrl.stop();
        _spinCtrl.reset();
      }
    }
  }

  void _selectModel(String id) {
    final trimmed = id.trim();
    if (trimmed.isEmpty) return;
    widget.modelController.text = trimmed;
    widget.modelController.selection =
        TextSelection.collapsed(offset: trimmed.length);
    widget.onModelSelected?.call(trimmed);
    setState(() {
      _isExpanded = false;
      _filterCtrl.clear();
      _filterQuery = '';
    });
  }

  List<AiDiscoveredModel> get _chatFilteredModels {
    if (_showAllRawModels) return _allModels;
    final filtered = _allModels
        .where((m) => !AiModelCatalogHelper.isNonChatModel(m.id))
        .toList();
    // If all models on a specialized endpoint matched non-chat heuristic, don't hide everything!
    return filtered.isEmpty ? _allModels : filtered;
  }

  List<_DropdownFlatRow> _buildFlatRows(String currentModel) {
    final basePool = _chatFilteredModels;
    final matched = basePool
        .where((m) => AiModelCatalogHelper.matchesQuery(m, _filterQuery))
        .toList()
      ..sort((a, b) => a.id.toLowerCase().compareTo(b.id.toLowerCase()));

    final rows = <_DropdownFlatRow>[];

    // 1. Pinned active model at very top when browsing without filter
    if (_filterQuery.trim().isEmpty && currentModel.isNotEmpty) {
      AiDiscoveredModel? activeObj;
      for (final m in _allModels) {
        if (m.id == currentModel) {
          activeObj = m;
          break;
        }
      }
      rows.add(
        _DropdownFlatRow.pinned(
          activeObj ?? AiDiscoveredModel(id: currentModel),
        ),
      );
    }

    // 2. Grouped series sections
    final grouped = <String, List<AiDiscoveredModel>>{};
    for (final m in matched) {
      final series = AiModelCatalogHelper.classifySeries(m);
      grouped.putIfAbsent(series, () => []).add(m);
    }

    for (final series in AiModelCatalogHelper.seriesOrder) {
      final items = grouped[series];
      if (items == null || items.isEmpty) continue;
      rows.add(_DropdownFlatRow.header(series, items.length));
      for (final item in items) {
        rows.add(_DropdownFlatRow.item(item));
      }
    }

    // 3. Quick custom model commit row if typing an unlisted ID in the search box
    final qTrim = _filterQuery.trim();
    if (qTrim.isNotEmpty &&
        !_allModels.any((m) => m.id.toLowerCase() == qTrim.toLowerCase())) {
      rows.add(_DropdownFlatRow.custom(qTrim));
    }

    return rows;
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final currentModel = widget.modelController.text.trim();
    final chatCount = _allModels
        .where((m) => !AiModelCatalogHelper.isNonChatModel(m.id))
        .length;
    final hiddenNonChatCount = _allModels.length - chatCount;
    final visibleBadgeCount =
        _showAllRawModels || chatCount == 0 ? _allModels.length : chatCount;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Header row: Label + live discovery status
        Row(
          children: [
            Expanded(
              child: Text(
                '推理模型名称 (Model ID)',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: palette.textPrimary,
                ),
              ),
            ),
            if (_isLoading)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 11,
                    height: 11,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.8,
                      color: palette.accent,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Text(
                    '正在枚举端点模型...',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: palette.accent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              )
            else if (_allModels.isNotEmpty)
              GestureDetector(
                onTap: () => setState(() => _isExpanded = !_isExpanded),
                child: Text(
                  _fromCacheOnly
                      ? '已缓存 $visibleBadgeCount 个模型'
                      : '已发现 $visibleBadgeCount 个可用模型',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: palette.accent,
                  ),
                ),
              )
            else if (_subtleNote != null)
              Flexible(
                child: Text(
                  _subtleNote!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: palette.textMuted,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),

        // Combobox Input: Free typing + Refresh + Expand/Collapse selector
        ShadInput(
          controller: widget.modelController,
          placeholder: const Text('输入模型 ID，或点击右侧展开端点模型列表'),
          suffix: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Tooltip(
                message: '从当前 API Base URL 重新拉取模型列表',
                child: InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: _isLoading
                      ? null
                      : () => _fetchRemoteModels(silent: false),
                  child: Padding(
                    padding: const EdgeInsets.all(5),
                    child: RotationTransition(
                      turns: _spinCtrl,
                      child: Icon(
                        LucideIcons.refreshCw,
                        size: 14,
                        color:
                            _isLoading ? palette.accent : palette.textSecondary,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 2),
              InkWell(
                borderRadius: BorderRadius.circular(7),
                onTap: () {
                  final nextExpanded = !_isExpanded;
                  setState(() => _isExpanded = nextExpanded);
                  if (nextExpanded && _allModels.isEmpty && !_isLoading) {
                    _fetchRemoteModels(silent: false);
                  }
                },
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: _isExpanded
                        ? palette.accentSoft
                        : palette.surfaceElevated,
                    borderRadius: BorderRadius.circular(7),
                    border: Border.all(
                      color: _isExpanded ? palette.accent : palette.border,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _isExpanded
                            ? '收起'
                            : (_allModels.isNotEmpty
                                ? '选择 ($visibleBadgeCount)'
                                : '选择'),
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: _isExpanded
                              ? palette.accent
                              : palette.textSecondary,
                        ),
                      ),
                      const SizedBox(width: 3),
                      Icon(
                        _isExpanded
                            ? LucideIcons.chevronUp
                            : LucideIcons.chevronsUpDown,
                        size: 13,
                        color: _isExpanded
                            ? palette.accent
                            : palette.textSecondary,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),

        // Expandable Searchable Grouped Dropdown Panel
        if (_isExpanded) ...[
          const SizedBox(height: 8),
          _buildDropdownPanel(
            palette: palette,
            currentModel: currentModel,
            hiddenNonChatCount: hiddenNonChatCount,
          ),
        ],
      ],
    );
  }

  Widget _buildDropdownPanel({
    required ReaderPalette palette,
    required String currentModel,
    required int hiddenNonChatCount,
  }) {
    final rows = _buildFlatRows(currentModel);

    return Container(
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.accent.withValues(alpha: 0.45)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: palette.isDark ? 0.28 : 0.06),
            blurRadius: 14,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Search & Filter Toolbar
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: 35,
                  child: ShadInput(
                    controller: _filterCtrl,
                    onChanged: (v) => setState(() => _filterQuery = v),
                    placeholder: Text(
                      _allModels.isEmpty
                          ? '输入关键字或自定义模型名称...'
                          : '搜索筛选模型（如 deepseek / gpt / claude / r1）...',
                      style: TextStyle(fontSize: 12, color: palette.textMuted),
                    ),
                    style: TextStyle(fontSize: 12.5, color: palette.textPrimary),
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
                    suffix: _filterQuery.isNotEmpty
                        ? GestureDetector(
                            onTap: () {
                              _filterCtrl.clear();
                              setState(() => _filterQuery = '');
                            },
                            child: Icon(
                              LucideIcons.x,
                              size: 14,
                              color: palette.textMuted,
                            ),
                          )
                        : null,
                  ),
                ),
                if (hiddenNonChatCount > 0) ...[
                  const SizedBox(height: 7),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _showAllRawModels
                              ? '正在显示全部 ${_allModels.length} 个原始模型（含向量/语音/生图）'
                              : '已自动隐藏 $hiddenNonChatCount 个向量/语音/生图非对话模型',
                          style: TextStyle(
                            fontSize: 11,
                            color: palette.textMuted,
                          ),
                        ),
                      ),
                      GestureDetector(
                        onTap: () => setState(
                            () => _showAllRawModels = !_showAllRawModels),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: _showAllRawModels
                                ? palette.accentSoft
                                : palette.surfaceElevated,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: _showAllRawModels
                                  ? palette.accent
                                  : palette.border,
                            ),
                          ),
                          child: Text(
                            _showAllRawModels ? '仅看对话模型' : '显示全部原始模型',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: _showAllRawModels
                                  ? palette.accent
                                  : palette.textSecondary,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          Divider(height: 1, color: palette.border),

          // Body: Loading / Empty fallback / Virtualized grouped list
          if (_isLoading && _allModels.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
              child: Center(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: palette.accent,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      '正在从当前 Base URL 遍历可用模型...',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: palette.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            )
          else if (_allModels.isEmpty && rows.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 22, horizontal: 16),
              child: Column(
                children: [
                  Text(
                    _subtleNote ?? '暂未拉取到模型列表，您可以直接在上方输入框填写任意 Model ID',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.45,
                      color: palette.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 10),
                  ShadButton.outline(
                    size: ShadButtonSize.sm,
                    icon: const Icon(LucideIcons.refreshCw, size: 13),
                    onPressed: () => _fetchRemoteModels(silent: false),
                    child: const Text('重试拉取 /models 列表'),
                  ),
                ],
              ),
            )
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 296),
              child: Scrollbar(
                child: ListView.builder(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  shrinkWrap: true,
                  itemCount: rows.length,
                  itemBuilder: (context, index) {
                    final row = rows[index];
                    switch (row.kind) {
                      case _RowKind.pinnedCurrent:
                        final m = row.model!;
                        return _buildModelTile(
                          palette: palette,
                          model: m,
                          isSelected: true,
                          pinnedBadge: '当前使用',
                        );
                      case _RowKind.sectionHeader:
                        return Container(
                          padding: const EdgeInsets.fromLTRB(12, 9, 12, 4),
                          child: Row(
                            children: [
                              Text(
                                row.title!,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.2,
                                  color: palette.textMuted,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5.5,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: palette.surfaceElevated,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  '${row.count}',
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                    color: palette.textMuted,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      case _RowKind.modelItem:
                        final m = row.model!;
                        return _buildModelTile(
                          palette: palette,
                          model: m,
                          isSelected: m.id == currentModel,
                        );
                      case _RowKind.customCommit:
                        final customId = row.customModelId!;
                        return InkWell(
                          onTap: () => _selectModel(customId),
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
                                    '直接使用自定义模型 ID：「$customId」',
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
                        );
                    }
                  },
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildModelTile({
    required ReaderPalette palette,
    required AiDiscoveredModel model,
    required bool isSelected,
    String? pinnedBadge,
  }) {
    final subtitle = model.displayName ??
        (model.ownedBy != null &&
                model.ownedBy!.isNotEmpty &&
                model.ownedBy != 'system' &&
                model.ownedBy != 'custom'
            ? model.ownedBy
            : null);

    return InkWell(
      onTap: () => _selectModel(model.id),
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected
              ? palette.accentSoft.withValues(alpha: 0.72)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            Icon(
              isSelected ? LucideIcons.check : LucideIcons.cpu,
              size: 14,
              color: isSelected ? palette.accent : palette.textMuted,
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
                          model.id,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight:
                                isSelected ? FontWeight.w700 : FontWeight.w500,
                            color: isSelected
                                ? palette.accent
                                : palette.textPrimary,
                          ),
                        ),
                      ),
                      if (pinnedBadge != null) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: palette.accent.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            pinnedBadge,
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
                  if (subtitle != null && subtitle.isNotEmpty) ...[
                    const SizedBox(height: 1.5),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: palette.textMuted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
