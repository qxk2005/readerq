import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:readerq_ffi/readerq_ffi.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:super_sliver_list/super_sliver_list.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/reader_models.dart';
import '../../services/ios_duo_shell_service.dart';
import '../../state/app_providers.dart';
import '../../theme/reader_theme.dart';
import '../agent/unified_agent_hub.dart';
import '../common/masterpiece_glass.dart';
import '../common/native_markdown_view.dart';
import '../common/tag_capsule_editor.dart';
import 'article_info_helpers.dart';
import 'duo_article_companion_cover.dart';

/// Shared trigger allowing text-selection "AI 解释" in `NativeReadingPane`
/// to dispatch a contextual prompt directly into GhostReader AI.
final pendingGhostReaderPromptProvider = StateProvider<String?>((ref) => null);

/// 3-in-1 Contextual Inspector Panel:
/// - `'info'`: Full document metadata, progress, URL launcher, summary & notes
/// - `'notebook'`: Current document highlights OR 100k+ global FTS5 highlight search
/// - `'ai'`: GhostReader contextual streaming AI tutor with automatic stream cancellation on doc switch
class InspectorPanels extends ConsumerStatefulWidget {
  final String initialTab;
  final bool isSheet;
  final bool compactClose;
  final bool dockedDesktopCard;
  final VoidCallback? onClose;

  const InspectorPanels({
    super.key,
    this.initialTab = 'notebook',
    this.isSheet = false,
    this.compactClose = false,
    this.dockedDesktopCard = false,
    this.onClose,
  });

  @override
  ConsumerState<InspectorPanels> createState() => _InspectorPanelsState();
}

class _InspectorPanelsState extends ConsumerState<InspectorPanels> {
  late String _activeTab;
  String? _boundDocId;

  // Notebook global search state (used when no doc is open or global toggle is active)
  final TextEditingController _hlSearchCtrl = TextEditingController();
  final ScrollController _hlScrollCtrl = ScrollController();
  final ListController _hlListCtrl = ListController();
  Timer? _hlDebounce;
  Timer? _hlFlashTimer;
  String _hlSearchQuery = '';
  String _hlSourceFilter = 'all'; // 'all' | 'reader' | 'blog'
  String? _flashingHighlightId;
  bool _forceGlobalNotebook = false;
  List<HighlightItem> _globalHighlights = const [];
  bool _isLoadingGlobalHls = false;
  bool _hasMoreGlobalHls = true;

  static const List<({String id, String label, IconData icon})> _tabs = [
    (id: 'info', label: '文章信息', icon: LucideIcons.info),
    (id: 'notebook', label: '划线笔记', icon: LucideIcons.notebookPen),
    (id: 'ai', label: '智能体', icon: LucideIcons.sparkles),
  ];

  @override
  void initState() {
    super.initState();
    final providerTab = ref.read(rightInspectorTabProvider);
    _activeTab = (!widget.isSheet &&
            providerTab != null &&
            _isValidTab(providerTab))
        ? providerTab
        : (_isValidTab(widget.initialTab) ? widget.initialTab : 'notebook');
    _boundDocId = ref.read(activeDocumentProvider).selectedId;
    _hlScrollCtrl.addListener(_onHighlightListScroll);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_boundDocId == null) {
        _fetchGlobalHighlights(reset: true);
      }
      _consumePendingAiPromptIfAny();
      _consumePendingFocusHighlightIfAny();
    });
  }

  @override
  void didUpdateWidget(covariant InspectorPanels oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialTab != widget.initialTab &&
        _isValidTab(widget.initialTab)) {
      _activeTab = widget.initialTab;
    }
    final latestDocId = ref.read(activeDocumentProvider).selectedId;
    if (latestDocId != _boundDocId) {
      _handleDocSwitched(latestDocId);
    }
  }

  @override
  void dispose() {
    _hlDebounce?.cancel();
    _hlFlashTimer?.cancel();
    _hlScrollCtrl.removeListener(_onHighlightListScroll);
    _hlListCtrl.dispose();
    _hlScrollCtrl.dispose();
    _hlSearchCtrl.dispose();
    super.dispose();
  }

  void _consumePendingFocusHighlightIfAny() {
    final targetId = ref.read(pendingFocusHighlightIdProvider);
    if (targetId == null || targetId.isEmpty) return;
    ref.read(pendingFocusHighlightIdProvider.notifier).state = null;

    setState(() {
      _activeTab = 'notebook';
      _forceGlobalNotebook = false;
      _hlSourceFilter = 'all';
      if (_hlSearchQuery.isNotEmpty) {
        _hlSearchQuery = '';
        _hlSearchCtrl.clear();
      }
      _flashingHighlightId = targetId;
    });

    _hlFlashTimer?.cancel();
    _hlFlashTimer = Timer(const Duration(milliseconds: 2400), () {
      if (mounted) {
        setState(() => _flashingHighlightId = null);
      }
    });

    void tryJumpToTarget({required int attempt}) {
      if (!mounted) return;
      final doc = ref.read(activeDocumentProvider).doc;
      if (doc == null) return;
      final idx = doc.highlights.indexWhere((h) => h.id == targetId);
      if (idx < 0) return;
      if (_hlListCtrl.isAttached && _hlScrollCtrl.hasClients) {
        if (_hlScrollCtrl.position.maxScrollExtent > 0.5) {
          _hlListCtrl.animateToItem(
            index: idx,
            scrollController: _hlScrollCtrl,
            alignment: 0.14,
            duration: (_) => const Duration(milliseconds: 280),
            curve: (_) => Curves.easeOutCubic,
          );
        }
        WidgetsBinding.instance.ensureVisualUpdate();
      } else if (attempt < 6) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          tryJumpToTarget(attempt: attempt + 1);
        });
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      tryJumpToTarget(attempt: 0);
    });
  }

  bool _isValidTab(String tab) =>
      tab == 'info' || tab == 'notebook' || tab == 'ai';

  void _handleDocSwitched(String? nextDocId) {
    setState(() {
      _boundDocId = nextDocId;
    });
    if (nextDocId == null || _forceGlobalNotebook) {
      _fetchGlobalHighlights(reset: true);
    }
  }

  void _consumePendingAiPromptIfAny() {
    final pending = ref.read(pendingGhostReaderPromptProvider);
    if (pending != null && pending.trim().isNotEmpty) {
      if (_activeTab != 'ai') {
        setState(() => _activeTab = 'ai');
      }
    }
  }

  void _onHighlightListScroll() {
    if (!_hlScrollCtrl.hasClients) return;
    final doc = ref.read(activeDocumentProvider).doc;
    final isGlobalMode = doc == null || _forceGlobalNotebook;
    if (!isGlobalMode) return;
    final pos = _hlScrollCtrl.position;
    if (pos.pixels >= pos.maxScrollExtent - 320) {
      _fetchGlobalHighlights(reset: false);
    }
  }

  Future<void> _fetchGlobalHighlights({required bool reset}) async {
    if (!ReaderQCoreBridge.instance.isInitialized) return;
    if (_isLoadingGlobalHls) return;
    if (!reset && !_hasMoreGlobalHls) return;

    setState(() => _isLoadingGlobalHls = true);
    final offset = reset ? 0 : _globalHighlights.length;
    try {
      final raw = await ReaderQCoreBridge.instance.call('query_highlights', {
        'search': _hlSearchQuery.trim().isEmpty ? null : _hlSearchQuery.trim(),
        'limit': 80,
        'offset': offset,
      }) as List<dynamic>;
      if (!mounted) return;
      final fetched = raw
          .map((e) => HighlightItem.fromJson(e as Map<String, dynamic>))
          .toList();
      setState(() {
        _globalHighlights =
            reset ? fetched : [..._globalHighlights, ...fetched];
        _hasMoreGlobalHls = fetched.length >= 80;
        _isLoadingGlobalHls = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() => _isLoadingGlobalHls = false);
      }
    }
  }

  void _onHighlightSearchChanged(String val) {
    setState(() => _hlSearchQuery = val);
    final doc = ref.read(activeDocumentProvider).doc;
    if (doc == null || _forceGlobalNotebook) {
      _hlDebounce?.cancel();
      _hlDebounce = Timer(const Duration(milliseconds: 220), () {
        if (mounted) _fetchGlobalHighlights(reset: true);
      });
    }
  }

  Future<void> _openHighlightEditDialog(
    HighlightItem hl,
    ReaderPalette palette,
  ) async {
    final openDocForContext = ref.read(activeDocumentProvider).doc;
    final noteCtrl = TextEditingController(text: hl.note);
    final tagCapsuleCtrl = TagCapsuleController(initialTags: hl.displayTags);
    final contextTags = <String>[
      ...?openDocForContext?.meta.tags,
      ...?openDocForContext?.highlights.expand((h) => h.displayTags),
    ];
    String selectedColor = hl.color.isEmpty ? 'yellow' : hl.color;

    const colorChoices = [
      ('yellow', Color(0xFFEAB308), '琥珀黄'),
      ('green', Color(0xFF10B981), '翡翠绿'),
      ('blue', Color(0xFF3B82F6), '晴空蓝'),
      ('purple', Color(0xFFA855F7), '丁香紫'),
      ('red', Color(0xFFF43F5E), '珊瑚红'),
      ('orange', Color(0xFFF97316), '暖阳橙'),
    ];

    final saved = await showShadDialog<bool>(
      context: context,
      builder: (ctx) {
        final mq = MediaQuery.of(ctx);
        final duoSafe = ref
            .read(duoShellStateProvider)
            .insideSafeAreaHorizontalPadding(mq);
        final maxBodyH = mq.size.height * 0.54;
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final enrichedQuote = enrichHighlightMarkdownWithDocumentImages(
              hl,
              openDocForContext,
            );
            final hasRichQuote =
                highlightMarkdownNeedsRichRender(enrichedQuote);
            final selectedAccentColor = colorChoices
                    .where((c) => c.$1 == selectedColor)
                    .firstOrNull
                    ?.$2 ??
                palette.accent;
            return Padding(
              padding: duoSafe,
              child: ShadDialog(
              title: const Text('编辑划线与批注'),
              description: hasRichQuote
                  ? null
                  : Text(
                      hl.text,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
              actions: [
                ShadButton.outline(
                  onPressed: () => Navigator.of(ctx).pop(false),
                  child: const Text('取消'),
                ),
                ShadButton(
                  onPressed: () => Navigator.of(ctx).pop(true),
                  child: const Text('保存修改'),
                ),
              ],
              child: Material(
                type: MaterialType.transparency,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: maxBodyH.clamp(220.0, 480.0),
                  ),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (hasRichQuote) ...[
                          Container(
                            width: double.infinity,
                            constraints: const BoxConstraints(maxHeight: 200),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color:
                                  palette.surfaceElevated.withValues(alpha: 0.65),
                              borderRadius: BorderRadius.circular(10),
                              border: Border(
                                left: BorderSide(
                                  color: selectedAccentColor,
                                  width: 3.5,
                                ),
                              ),
                            ),
                            child: SingleChildScrollView(
                              child: NativeMarkdownView(
                                markdown: enrichedQuote,
                                palette: palette,
                                baseFontSize: 12.6,
                                lineHeight: 1.48,
                                selectable: false,
                                sourceUrl: openDocForContext?.meta.sourceUrl ??
                                    openDocForContext?.meta.url ??
                                    hl.sourceUrl,
                                maxImageHeight: 140,
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                        ],
                        Text(
                          '标记颜色',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: palette.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 10,
                          children: colorChoices.map((c) {
                            final isSelected = selectedColor == c.$1;
                            return Tooltip(
                              message: c.$3,
                              child: GestureDetector(
                                onTap: () =>
                                    setDialogState(() => selectedColor = c.$1),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 120),
                                  width: 28,
                                  height: 28,
                                  decoration: BoxDecoration(
                                    color: c.$2,
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: isSelected
                                          ? palette.textPrimary
                                          : Colors.transparent,
                                      width: 2.4,
                                    ),
                                  ),
                                  child: isSelected
                                      ? const Icon(
                                          LucideIcons.check,
                                          size: 14,
                                          color: Colors.white,
                                        )
                                      : null,
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          '读书批注',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: palette.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        ShadInput(
                          controller: noteCtrl,
                          minLines: 2,
                          maxLines: 4,
                          placeholder: const Text('写下你的思考、联想或启发...'),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          '标签胶囊（点选推荐、输入自动补全或回车新建）',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: palette.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        TagCapsuleEditor(
                          controller: tagCapsuleCtrl,
                          contextTags: contextTags,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              ),
            );
          },
        );
      },
    );

    final newNote = noteCtrl.text.trim();
    final newTags = hl.mergeUserTags(tagCapsuleCtrl.finalizeTags());
    Future<void>.delayed(const Duration(milliseconds: 350), () {
      noteCtrl.dispose();
      tagCapsuleCtrl.dispose();
    });

    if (saved != true || !mounted) return;

    final openDoc = ref.read(activeDocumentProvider).doc;
    if (openDoc != null && openDoc.meta.id == hl.documentId) {
      await ref.read(activeDocumentProvider.notifier).updateHighlight(
            highlightId: hl.id,
            note: newNote,
            color: selectedColor,
            tags: newTags,
          );
    } else {
      await ReaderQCoreBridge.instance.call('update_highlight', {
        'id': hl.id,
        'note': newNote,
        'color': selectedColor,
        'tags': newTags,
      });
    }
    if (mounted) {
      ref.invalidate(tagStatsProvider);
    }

    if (_forceGlobalNotebook || openDoc == null) {
      await _fetchGlobalHighlights(reset: true);
    }
  }

  Future<void> _deleteHighlightItem(HighlightItem hl) async {
    final openDoc = ref.read(activeDocumentProvider).doc;
    if (openDoc != null && openDoc.meta.id == hl.documentId) {
      await ref.read(activeDocumentProvider.notifier).deleteHighlight(hl.id);
    } else {
      await ReaderQCoreBridge.instance.call('delete_highlight', {'id': hl.id});
      ref.read(libraryRefreshTickProvider.notifier).state++;
    }
    if (_forceGlobalNotebook || openDoc == null) {
      await _fetchGlobalHighlights(reset: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
    final activeState = ref.watch(activeDocumentProvider);
    final doc = activeState.doc;

    // Reactively reset & cancel stream when selectedId changes!
    ref.listen<String?>(
      activeDocumentProvider.select((s) => s.selectedId),
      (prev, next) {
        if (prev != next) {
          _handleDocSwitched(next);
        }
      },
    );

    // Sync external tab switch requests (e.g. "AI 解释" button)
    ref.listen<String?>(rightInspectorTabProvider, (prev, next) {
      if (next != null && _isValidTab(next) && next != _activeTab) {
        setState(() => _activeTab = next);
      }
    });

    ref.listen<String?>(pendingGhostReaderPromptProvider, (prev, next) {
      if (next != null && next.trim().isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _consumePendingAiPromptIfAny();
        });
      }
    });

    ref.listen<String?>(pendingFocusHighlightIdProvider, (prev, next) {
      if (next != null && next.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _consumePendingFocusHighlightIfAny();
        });
      }
    });

    ref.listen<int>(libraryRefreshTickProvider, (_, __) {
      if (doc == null || _forceGlobalNotebook) {
        _fetchGlobalHighlights(reset: true);
      }
    });

    final glassActive =
        MasterpieceGlassScope.isActive(context) && !widget.isSheet;
    final duoState = ref.watch(duoShellStateProvider);

    return ColoredBox(
      color: (glassActive || widget.dockedDesktopCard)
          ? Colors.transparent
          : palette.sidebarBg,
      child: SafeArea(
        left: widget.isSheet,
        right: widget.isSheet,
        top: widget.isSheet,
        bottom: widget.isSheet,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 1. Segmented 3-Tab Switcher Header (generous spacing on desktop & narrow screens)
            Padding(
              padding: widget.isSheet
                  ? const EdgeInsets.fromLTRB(12, 10, 12, 10)
                  : widget.dockedDesktopCard
                      ? const EdgeInsets.fromLTRB(12, 6, 12, 6)
                      : duoState.outerTopBarClearancePadding(
                          baseLeft: 12,
                          baseRight: 12,
                          top: 10,
                          bottom: 10,
                          barClearance: 78,
                        ),
              child: LayoutBuilder(
                builder: (context, headerConstraints) {
                  final tightHeader = headerConstraints.maxWidth < 310;
                  return Row(
                    children: [
                      Expanded(
                        child: Container(
                          key: const ValueKey('inspector_segmented_tab_bar'),
                          height: 38,
                          padding: const EdgeInsets.all(3),
                          decoration: BoxDecoration(
                            color: palette.surfaceElevated,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: palette.border),
                          ),
                          child: Row(
                            children: _tabs.map((tab) {
                              final selected = _activeTab == tab.id;
                              return Expanded(
                                child: GestureDetector(
                                  onTap: () {
                                    setState(() => _activeTab = tab.id);
                                    if (!widget.isSheet) {
                                      ref
                                          .read(
                                            rightInspectorTabProvider.notifier,
                                          )
                                          .state = tab.id;
                                    }
                                  },
                                  behavior: HitTestBehavior.opaque,
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 140),
                                    padding: EdgeInsets.symmetric(
                                      horizontal: tightHeader ? 3 : 6,
                                    ),
                                    decoration: BoxDecoration(
                                      color: selected
                                          ? palette.surface
                                          : Colors.transparent,
                                      borderRadius: BorderRadius.circular(7),
                                      boxShadow: selected
                                          ? [
                                              BoxShadow(
                                                color: Colors.black.withValues(
                                                  alpha: palette.isDark
                                                      ? 0.25
                                                      : 0.06,
                                                ),
                                                blurRadius: 4,
                                                offset: const Offset(0, 1),
                                              ),
                                            ]
                                          : const [],
                                    ),
                                    alignment: Alignment.center,
                                    child: Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Icon(
                                          tab.icon,
                                          size: tightHeader ? 12.5 : 13.5,
                                          color: selected
                                              ? palette.accent
                                              : palette.textMuted,
                                        ),
                                        SizedBox(width: tightHeader ? 3 : 5),
                                        Flexible(
                                          child: Text(
                                            tab.label,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize:
                                                  tightHeader ? 11.5 : 12.3,
                                              fontWeight: selected
                                                  ? FontWeight.w700
                                                  : FontWeight.w500,
                                              color: selected
                                                  ? palette.textPrimary
                                                  : palette.textSecondary,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                      ),
                      if (widget.onClose != null) ...[
                        const SizedBox(width: 8),
                        if (widget.compactClose)
                          Tooltip(
                            message: '收起右侧栏',
                            child: GestureDetector(
                              key: const ValueKey('inspector_compact_close_btn'),
                              behavior: HitTestBehavior.opaque,
                              onTap: widget.onClose,
                              child: Container(
                                width: 34,
                                height: 34,
                                decoration: BoxDecoration(
                                  color: palette.surfaceElevated,
                                  borderRadius: BorderRadius.circular(9),
                                  border: Border.all(color: palette.border),
                                ),
                                alignment: Alignment.center,
                                child: Icon(
                                  LucideIcons.panelRightClose,
                                  size: 16,
                                  color: palette.textSecondary,
                                ),
                              ),
                            ),
                          )
                        else
                          Tooltip(
                            message: '返回正文',
                            child: GestureDetector(
                              key: const ValueKey('inspector_back_to_reader_btn'),
                              behavior: HitTestBehavior.opaque,
                              onTap: widget.onClose,
                              child: Container(
                                height: 36,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 9,
                                ),
                                decoration: BoxDecoration(
                                  color: palette.accentSoft,
                                  borderRadius: BorderRadius.circular(9),
                                  border: Border.all(
                                    color: palette.accent.withValues(
                                      alpha: 0.35,
                                    ),
                                  ),
                                ),
                                alignment: Alignment.center,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      LucideIcons.chevronLeft,
                                      size: 14,
                                      color: palette.accent,
                                    ),
                                    const SizedBox(width: 2),
                                    Text(
                                      '正文',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: palette.accent,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                      ] else if (widget.isSheet) ...[
                        const SizedBox(width: 8),
                        ShadButton.ghost(
                          width: 32,
                          height: 32,
                          padding: EdgeInsets.zero,
                          onPressed: () => Navigator.of(context).maybePop(),
                          child: Icon(
                            LucideIcons.x,
                            size: 16,
                            color: palette.textSecondary,
                          ),
                        ),
                      ],
                    ],
                  );
                },
              ),
            ),
            Divider(
              height: widget.dockedDesktopCard ? 2 : 1,
              thickness: 1,
              color: palette.border,
            ),

            // 2. Active Tab Body
            Expanded(
              child: switch (_activeTab) {
                'info' => _buildInfoTab(doc, palette),
                'ai' => UnifiedAgentHub(
                    isSheet: widget.isSheet,
                    onNavigateAway: widget.isSheet
                        ? () => Navigator.of(context).maybePop()
                        : widget.onClose,
                  ),
                _ => _buildNotebookTab(doc, palette),
              },
            ),
          ],
        ),
      ),
    );
  }

  // ===========================================================================
  // TAB 1: DOCUMENT INFO ('info')
  // ===========================================================================
  Widget _buildInfoTab(DocumentFull? doc, ReaderPalette palette) {
    if (doc == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.info, size: 28, color: palette.textMuted),
              const SizedBox(height: 10),
              Text(
                '暂未打开任何文档',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: palette.textPrimary,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '在左侧选择一篇文章后，可在此查看完整元数据、导读摘要与源站链接。',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: palette.textMuted),
              ),
            ],
          ),
        ),
      );
    }

    final meta = doc.meta;
    final sourceLink = meta.sourceUrl ?? meta.url;
    final progressPct = (meta.readingProgress.clamp(0.0, 1.0) * 100).round();

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(
                meta.title,
                style: TextStyle(
                  fontSize: 16,
                  height: 1.4,
                  fontWeight: FontWeight.w700,
                  color: palette.textPrimary,
                ),
              ),
            ),
            const SizedBox(width: 8),
            ShadButton.outline(
              size: ShadButtonSize.sm,
              onPressed: () => showDocumentMetadataEditorDialog(
                context: context,
                ref: ref,
                meta: meta,
                palette: palette,
              ),
              icon: const Padding(
                padding: EdgeInsets.only(right: 4),
                child: Icon(LucideIcons.pencil, size: 12.5),
              ),
              child: const Text('编辑元数据'),
            ),
          ],
        ),
        const SizedBox(height: 12),

        // Interactive Document Tags Card (always visible even when 0 tags!)
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: palette.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: palette.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(LucideIcons.tags, size: 13.5, color: palette.accent),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '本文标签',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: palette.textPrimary,
                      ),
                    ),
                  ),
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => showDocumentMetadataEditorDialog(
                      context: context,
                      ref: ref,
                      meta: meta,
                      palette: palette,
                      focusTagsInitially: true,
                    ),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: palette.accentSoft,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            LucideIcons.plus,
                            size: 11.5,
                            color: palette.accent,
                          ),
                          const SizedBox(width: 3),
                          Text(
                            '加标签',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: palette.accent,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (meta.tags.isEmpty)
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => showDocumentMetadataEditorDialog(
                    context: context,
                    ref: ref,
                    meta: meta,
                    palette: palette,
                    focusTagsInitially: true,
                  ),
                  child: Text(
                    '暂未给本文打标签，点击此处添加 #标签...',
                    style: TextStyle(fontSize: 12, color: palette.textMuted),
                  ),
                )
              else
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: meta.tags.map((t) {
                    return Container(
                      padding: const EdgeInsets.fromLTRB(9, 4, 6, 4),
                      decoration: BoxDecoration(
                        color: palette.accentSoft,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: palette.accent.withValues(alpha: 0.32),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '#$t',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: palette.accent,
                            ),
                          ),
                          const SizedBox(width: 4),
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () {
                              final next = meta.tags
                                  .where((e) =>
                                      e.toLowerCase() != t.toLowerCase())
                                  .toList();
                              ref
                                  .read(activeDocumentProvider.notifier)
                                  .updateDocumentMetadata(tags: next);
                            },
                            child: Icon(
                              LucideIcons.x,
                              size: 11.5,
                              color: palette.accent.withValues(alpha: 0.8),
                            ),
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                ),
              ArticleSmartTagSuggestions(
                doc: doc,
                palette: palette,
                onApplyTag: (tag) {
                  final clean = tag.trim();
                  if (clean.isEmpty) return;
                  if (meta.tags
                      .any((e) => e.toLowerCase() == clean.toLowerCase())) {
                    return;
                  }
                  ref
                      .read(activeDocumentProvider.notifier)
                      .updateDocumentMetadata(tags: [...meta.tags, clean]);
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // Key-Value Metadata Card
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: palette.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: palette.border),
          ),
          child: Column(
            children: [
              _InfoMetaRow(
                label: '来源站点',
                value: meta.displayDomain,
                palette: palette,
              ),
              if (meta.author != null && meta.author!.trim().isNotEmpty)
                _InfoMetaRow(
                  label: '作者',
                  value: meta.author!.trim(),
                  palette: palette,
                ),
              _InfoMetaRow(
                label: '内容类型',
                value: meta.isVideo ? '视频 / 字幕精读' : meta.category,
                palette: palette,
              ),
              _InfoMetaRow(
                label: '全文字数',
                value: '${meta.wordCount} 字',
                palette: palette,
              ),
              _InfoMetaRow(
                label: '阅读进度',
                value: '$progressPct%',
                palette: palette,
              ),
              _InfoMetaRow(
                label: '划线数量',
                value: '${doc.highlights.length} 条',
                palette: palette,
                isLast: meta.publishedDate == null,
              ),
              if (meta.publishedDate != null &&
                  meta.publishedDate!.trim().isNotEmpty)
                _InfoMetaRow(
                  label: '发布日期',
                  value: meta.publishedDate!.split('T').first,
                  palette: palette,
                  isLast: true,
                ),
            ],
          ),
        ),

        // Source URL Launcher
        if (sourceLink != null && sourceLink.trim().isNotEmpty) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: palette.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: palette.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '原始网页地址',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: palette.textMuted,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  sourceLink,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: palette.accent,
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: ShadButton.outline(
                        size: ShadButtonSize.sm,
                        onPressed: () async {
                          final uri = Uri.tryParse(sourceLink);
                          if (uri != null) {
                            await launchUrl(
                              uri,
                              mode: LaunchMode.externalApplication,
                            );
                          }
                        },
                        icon: const Padding(
                          padding: EdgeInsets.only(right: 5),
                          child: Icon(LucideIcons.externalLink, size: 13),
                        ),
                        child: const Text('浏览器打开'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    ShadButton.ghost(
                      size: ShadButtonSize.sm,
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: sourceLink));
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('已复制原始链接'),
                            duration: Duration(seconds: 1),
                          ),
                        );
                      },
                      icon: const Icon(LucideIcons.copy, size: 13),
                      child: const Text('复制'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],

        // Summary
        if (meta.summary != null && meta.summary!.trim().isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(
            '导读摘要',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: palette.textSecondary,
            ),
          ),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: palette.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: palette.border),
            ),
            child: FormattedSummaryView(
              summary: meta.summary!.trim(),
              palette: palette,
              selectable: true,
            ),
          ),
        ],

        // Document Notes
        if (meta.notes != null && meta.notes!.trim().isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(
            '文档全局笔记',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: palette.textSecondary,
            ),
          ),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: palette.accentSoft,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: palette.accent.withValues(alpha: 0.3)),
            ),
            child: SelectableText(
              meta.notes!.trim(),
              style: TextStyle(
                fontSize: 13,
                height: 1.55,
                color: palette.textPrimary,
              ),
            ),
          ),
        ],
      ],
    );
  }

  // ===========================================================================
  // TAB 2: NOTEBOOK HIGHLIGHTS ('notebook')
  // ===========================================================================
  Widget _buildNotebookTab(DocumentFull? doc, ReaderPalette palette) {
    final isGlobalMode = doc == null || _forceGlobalNotebook;

    final int readerCount = doc == null
        ? 0
        : doc.highlights.where((h) => !h.isAiBlogHighlight).length;
    final int blogCount = doc == null
        ? 0
        : doc.highlights.where((h) => h.isAiBlogHighlight).length;

    final List<HighlightItem> displayedHighlights;
    if (isGlobalMode) {
      displayedHighlights = _globalHighlights;
    } else {
      final bySource = switch (_hlSourceFilter) {
        'reader' => doc.highlights.where((h) => !h.isAiBlogHighlight).toList(),
        'blog' => doc.highlights.where((h) => h.isAiBlogHighlight).toList(),
        _ => doc.highlights,
      };
      final q = _hlSearchQuery.trim().toLowerCase();
      displayedHighlights = q.isEmpty
          ? bySource
          : bySource.where((h) {
              return h.text.toLowerCase().contains(q) ||
                  h.note.toLowerCase().contains(q) ||
                  h.displayTags.any((t) => t.toLowerCase().contains(q));
            }).toList();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: 35,
                child: ShadInput(
                  controller: _hlSearchCtrl,
                  placeholder: Text(
                    isGlobalMode
                        ? '检索全库 10 万+ 划线与批注...'
                        : '筛选本文划线、批注或标签...',
                    style: TextStyle(fontSize: 12.5, color: palette.textMuted),
                  ),
                  style: TextStyle(fontSize: 12.5, color: palette.textPrimary),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  prefix: Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Icon(
                      LucideIcons.search,
                      size: 14,
                      color: palette.textMuted,
                    ),
                  ),
                  suffix: _hlSearchQuery.isNotEmpty
                      ? GestureDetector(
                          onTap: () {
                            _hlSearchCtrl.clear();
                            _onHighlightSearchChanged('');
                          },
                          child: Icon(
                            LucideIcons.x,
                            size: 13,
                            color: palette.textMuted,
                          ),
                        )
                      : null,
                  onChanged: _onHighlightSearchChanged,
                ),
              ),
              if (doc != null) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (isGlobalMode)
                      Text(
                        '全库高亮结果 (${displayedHighlights.length})',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: palette.textMuted,
                        ),
                      )
                    else
                      Wrap(
                        spacing: 5,
                        runSpacing: 4,
                        children: [
                          _NotebookSourceFilterChip(
                            key: const ValueKey('nb_filter_all'),
                            label: '全部 ${doc.highlights.length}',
                            selected: _hlSourceFilter == 'all',
                            palette: palette,
                            onTap: () =>
                                setState(() => _hlSourceFilter = 'all'),
                          ),
                          _NotebookSourceFilterChip(
                            key: const ValueKey('nb_filter_reader'),
                            label: '原文 $readerCount',
                            icon: LucideIcons.bookOpen,
                            selected: _hlSourceFilter == 'reader',
                            palette: palette,
                            onTap: () =>
                                setState(() => _hlSourceFilter = 'reader'),
                          ),
                          _NotebookSourceFilterChip(
                            key: const ValueKey('nb_filter_blog'),
                            label: 'AI博客 $blogCount',
                            icon: LucideIcons.sparkles,
                            selected: _hlSourceFilter == 'blog',
                            palette: palette,
                            onTap: () =>
                                setState(() => _hlSourceFilter = 'blog'),
                          ),
                        ],
                      ),
                    InkWell(
                      borderRadius: BorderRadius.circular(6),
                      onTap: () {
                        setState(() {
                          _forceGlobalNotebook = !_forceGlobalNotebook;
                        });
                        if (_forceGlobalNotebook) {
                          _fetchGlobalHighlights(reset: true);
                        }
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        child: Text(
                          _forceGlobalNotebook ? '切回本文划线' : '切换全库检索',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: palette.accent,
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
        Divider(height: 1, thickness: 1, color: palette.border),
        Expanded(
          child: (_isLoadingGlobalHls && displayedHighlights.isEmpty)
              ? Center(
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: palette.accent,
                    ),
                  ),
                )
              : displayedHighlights.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              LucideIcons.highlighter,
                              size: 26,
                              color: palette.textMuted,
                            ),
                            const SizedBox(height: 10),
                            Text(
                              isGlobalMode ? '未检索到匹配的划线笔记' : '当前分类尚无划线笔记',
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                color: palette.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '在原文或 AI 博客中拖拽选中文字，或开启顶部「划线」模式即可摘录金句与图表。',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: palette.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  : SuperListView.builder(
                      listController: _hlListCtrl,
                      controller: _hlScrollCtrl,
                      padding: const EdgeInsets.all(12),
                      itemCount: displayedHighlights.length,
                      itemBuilder: (context, index) {
                        final hl = displayedHighlights[index];
                        return Padding(
                          padding: EdgeInsets.only(
                            bottom: index == displayedHighlights.length - 1
                                ? 0
                                : 10,
                          ),
                          child: _InspectorHighlightCard(
                            key: ValueKey('insp_hl_${hl.id}'),
                            hl: hl,
                            doc: isGlobalMode ? null : doc,
                            isFocusedFlash: _flashingHighlightId == hl.id,
                            showDocSource: isGlobalMode,
                            palette: palette,
                            onJump: () {
                              if (doc == null ||
                                  doc.meta.id != hl.documentId) {
                                ref
                                    .read(activeDocumentProvider.notifier)
                                    .selectDocument(
                                      hl.documentId,
                                      jumpToOffset: hl.isAiBlogHighlight
                                          ? null
                                          : hl.locationStart,
                                    );
                              }
                              ref
                                  .read(
                                    pendingJumpHighlightRequestProvider
                                        .notifier,
                                  )
                                  .state = (
                                docId: hl.documentId,
                                highlightId: hl.id,
                                isAiBlog: hl.isAiBlogHighlight,
                                quoteText: hl.text,
                                charOffset: hl.locationStart,
                                tick: DateTime.now().microsecondsSinceEpoch,
                              );
                              if (widget.isSheet) {
                                Navigator.of(context).maybePop();
                              }
                              widget.onClose?.call();
                            },
                            onEdit: () => _openHighlightEditDialog(hl, palette),
                            onDelete: () => _deleteHighlightItem(hl),
                          ),
                        );
                      },
                    ),
        ),
      ],
    );
  }
}

class _InfoMetaRow extends StatelessWidget {
  final String label;
  final String value;
  final ReaderPalette palette;
  final bool isLast;

  const _InfoMetaRow({
    required this.label,
    required this.value,
    required this.palette,
    this.isLast = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.only(bottom: isLast ? 0 : 8, top: 4),
      decoration: BoxDecoration(
        border: isLast
            ? null
            : Border(
                bottom: BorderSide(
                  color: palette.border.withValues(alpha: 0.6),
                  width: 0.7,
                ),
              ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 72,
            child: Text(
              label,
              style: TextStyle(fontSize: 12, color: palette.textMuted),
            ),
          ),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: palette.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _NotebookSourceFilterChip extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool selected;
  final ReaderPalette palette;
  final VoidCallback onTap;

  const _NotebookSourceFilterChip({
    super.key,
    required this.label,
    this.icon,
    required this.selected,
    required this.palette,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final fg = selected ? palette.onAccent : palette.textSecondary;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 8.5, vertical: 3.5),
        decoration: BoxDecoration(
          color: selected ? palette.accent : palette.surfaceElevated,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected ? palette.accent : palette.border,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon!, size: 11, color: fg),
              const SizedBox(width: 3.5),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                color: fg,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _InspectorHighlightCard extends StatelessWidget {
  final HighlightItem hl;
  final DocumentFull? doc;
  final bool isFocusedFlash;
  final bool showDocSource;
  final ReaderPalette palette;
  final VoidCallback onJump;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  const _InspectorHighlightCard({
    super.key,
    required this.hl,
    this.doc,
    this.isFocusedFlash = false,
    required this.showDocSource,
    required this.palette,
    required this.onJump,
    required this.onEdit,
    required this.onDelete,
  });

  Color _barColor(String name) {
    switch (name) {
      case 'green':
        return const Color(0xFF10B981);
      case 'blue':
        return const Color(0xFF3B82F6);
      case 'purple':
        return const Color(0xFFA855F7);
      case 'red':
      case 'pink':
        return const Color(0xFFF43F5E);
      case 'orange':
        return const Color(0xFFF97316);
      case 'yellow':
      default:
        return const Color(0xFFEAB308);
    }
  }

  @override
  Widget build(BuildContext context) {
    final barCol = _barColor(hl.color);
    final renderedMarkdown = enrichHighlightMarkdownWithDocumentImages(hl, doc);
    final hasRichMarkdown = highlightMarkdownNeedsRichRender(renderedMarkdown);
    final displayTags = hl.displayTags;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 240),
      decoration: BoxDecoration(
        color: isFocusedFlash ? palette.accentSoft : palette.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isFocusedFlash ? palette.accent : palette.border,
          width: isFocusedFlash ? 1.8 : 1.0,
        ),
        boxShadow: isFocusedFlash
            ? [
                BoxShadow(
                  color: palette.accent.withValues(alpha: 0.22),
                  blurRadius: 12,
                  offset: const Offset(0, 3),
                ),
              ]
            : null,
      ),
      clipBehavior: Clip.antiAlias,
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(width: 4, color: barCol),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(11, 10, 10, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if ((showDocSource &&
                            hl.documentTitle != null &&
                            hl.documentTitle!.trim().isNotEmpty) ||
                        hl.isAiBlogHighlight) ...[
                      Row(
                        children: [
                          if (showDocSource &&
                              hl.documentTitle != null &&
                              hl.documentTitle!.trim().isNotEmpty)
                            Expanded(
                              child: GestureDetector(
                                onTap: onJump,
                                child: Text(
                                  hl.documentTitle!.trim(),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: palette.accent,
                                  ),
                                ),
                              ),
                            )
                          else
                            const Spacer(),
                          if (hl.isAiBlogHighlight)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6.5,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: palette.accentSoft,
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: palette.accent.withValues(alpha: 0.30),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    LucideIcons.sparkles,
                                    size: 10.5,
                                    color: palette.accent,
                                  ),
                                  const SizedBox(width: 3),
                                  Text(
                                    'AI博客',
                                    style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w700,
                                      color: palette.accent,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 5),
                    ],
                    if (hasRichMarkdown)
                      NativeMarkdownView(
                        markdown: renderedMarkdown,
                        palette: palette,
                        baseFontSize: 13,
                        lineHeight: 1.5,
                        sourceUrl: doc?.meta.sourceUrl ??
                            doc?.meta.url ??
                            hl.sourceUrl,
                        maxImageHeight: 164,
                      )
                    else
                      SelectableText(
                        renderedMarkdown,
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.5,
                          color: palette.textPrimary,
                        ),
                      ),
                    if (hl.note.trim().isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          color: palette.surfaceElevated,
                          borderRadius: BorderRadius.circular(7),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(top: 2, right: 6),
                              child: Icon(
                                LucideIcons.cornerDownRight,
                                size: 12,
                                color: palette.accent,
                              ),
                            ),
                            Expanded(
                              child: SelectableText(
                                hl.note.trim(),
                                style: TextStyle(
                                  fontSize: 12,
                                  height: 1.45,
                                  color: palette.textSecondary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    if (displayTags.isNotEmpty) ...[
                      const SizedBox(height: 7),
                      Wrap(
                        spacing: 5,
                        runSpacing: 4,
                        children: displayTags.map((t) {
                          return Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: palette.accentSoft,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              '#$t',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: palette.accent,
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                    ],
                    const SizedBox(height: 6),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        _CardIconAction(
                          icon: LucideIcons.locateFixed,
                          label: '定位段落',
                          color: palette.accent,
                          onTap: onJump,
                        ),
                        const SizedBox(width: 6),
                        _CardIconAction(
                          icon: LucideIcons.pencil,
                          label: '编辑',
                          color: palette.textSecondary,
                          onTap: onEdit,
                        ),
                        const SizedBox(width: 6),
                        _CardIconAction(
                          icon: LucideIcons.copy,
                          label: '复制',
                          color: palette.textSecondary,
                          onTap: () {
                            final formatted = hl.note.trim().isNotEmpty
                                ? '「${hl.text}」\n批注：${hl.note.trim()}'
                                : hl.text;
                            Clipboard.setData(ClipboardData(text: formatted));
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('已复制划线内容'),
                                duration: Duration(seconds: 1),
                              ),
                            );
                          },
                        ),
                        const SizedBox(width: 6),
                        _CardIconAction(
                          icon: LucideIcons.trash2,
                          label: '删除',
                          color: palette.danger,
                          onTap: onDelete,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CardIconAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  const _CardIconAction({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: label,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(5),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 12.5, color: color),
              const SizedBox(width: 3),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
