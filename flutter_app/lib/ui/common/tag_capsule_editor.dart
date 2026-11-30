import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../models/reader_models.dart';
import '../../state/app_providers.dart';
import '../../theme/reader_theme.dart';

/// Controller for [TagCapsuleEditor] that holds selected capsule tags and
/// automatically converts any unsubmitted input text into a tag on save.
class TagCapsuleController extends ChangeNotifier {
  final List<String> _tags;
  final TextEditingController inputController = TextEditingController();

  TagCapsuleController({Iterable<String> initialTags = const []})
      : _tags = _dedupeClean(initialTags);

  List<String> get tags => List.unmodifiable(_tags);

  static String normalizeTagText(String raw) {
    var s = raw.trim();
    while (s.startsWith('#')) {
      s = s.substring(1).trim();
    }
    return s;
  }

  static List<String> _dedupeClean(Iterable<String> source) {
    final result = <String>[];
    final seenLower = <String>{};
    for (final raw in source) {
      final clean = normalizeTagText(raw);
      if (clean.isEmpty) continue;
      final key = clean.toLowerCase();
      if (seenLower.add(key)) {
        result.add(clean);
      }
    }
    return result;
  }

  bool containsTag(String candidate) {
    final key = normalizeTagText(candidate).toLowerCase();
    if (key.isEmpty) return false;
    return _tags.any((t) => t.toLowerCase() == key);
  }

  bool addTag(String raw) {
    final parts = raw.split(RegExp(r'[,，;；\n]'));
    var changed = false;
    for (final part in parts) {
      final clean = normalizeTagText(part);
      if (clean.isEmpty || containsTag(clean)) continue;
      _tags.add(clean);
      changed = true;
    }
    if (changed) {
      notifyListeners();
    }
    return changed;
  }

  void removeTag(String tag) {
    final key = normalizeTagText(tag).toLowerCase();
    final before = _tags.length;
    _tags.removeWhere((t) => t.toLowerCase() == key);
    if (_tags.length != before) {
      notifyListeners();
    }
  }

  void removeLastTag() {
    if (_tags.isEmpty) return;
    _tags.removeLast();
    notifyListeners();
  }

  /// Commits any pending text in [inputController] into [_tags] and returns
  /// the final deduplicated tag list (safe even if user taps Save directly!).
  List<String> finalizeTags() {
    final pending = inputController.text;
    if (pending.trim().isNotEmpty) {
      addTag(pending);
      inputController.clear();
    }
    return List<String>.from(_tags);
  }

  @override
  void dispose() {
    inputController.dispose();
    super.dispose();
  }
}

/// Capsule-based tag editor with:
/// - Selected removable `#标签 ×` pills
/// - Default 1-tap quick-pick pills ("本文标签 + 高频常用标签") when input is empty
/// - Real-time prefix/substring autocomplete across 100k+ library tags while typing
/// - 1-tap `[+ 新建标签]` creation, Enter-to-commit, Backspace-to-pop, and Save auto-commit
class TagCapsuleEditor extends ConsumerStatefulWidget {
  final TagCapsuleController controller;
  final List<String> contextTags;
  final String placeholder;

  const TagCapsuleEditor({
    super.key,
    required this.controller,
    this.contextTags = const [],
    this.placeholder = '输入标签名检索或回车生成胶囊...',
  });

  @override
  ConsumerState<TagCapsuleEditor> createState() => _TagCapsuleEditorState();
}

class _TagCapsuleEditorState extends ConsumerState<TagCapsuleEditor> {
  final FocusNode _inputFocusNode = FocusNode();
  bool _isFocused = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    widget.controller.inputController.addListener(_onInputTextChanged);
    _inputFocusNode.addListener(_onFocusChanged);
  }

  @override
  void didUpdateWidget(covariant TagCapsuleEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      oldWidget.controller.inputController.removeListener(_onInputTextChanged);
      widget.controller.addListener(_onControllerChanged);
      widget.controller.inputController.addListener(_onInputTextChanged);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    widget.controller.inputController.removeListener(_onInputTextChanged);
    _inputFocusNode.removeListener(_onFocusChanged);
    _inputFocusNode.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (mounted) setState(() {});
  }

  void _onFocusChanged() {
    if (mounted) {
      setState(() => _isFocused = _inputFocusNode.hasFocus);
    }
  }

  void _onInputTextChanged() {
    final text = widget.controller.inputController.text;
    // If user types a trailing delimiter (comma/semicolon), immediately turn into capsule!
    if (text.isNotEmpty && RegExp(r'[,，;；]$').hasMatch(text)) {
      final body = text.substring(0, text.length - 1);
      widget.controller.addTag(body);
      widget.controller.inputController.clear();
      return;
    }
    if (mounted) setState(() {});
  }

  void _commitCurrentInput() {
    final raw = widget.controller.inputController.text;
    if (raw.trim().isEmpty) return;
    widget.controller.addTag(raw);
    widget.controller.inputController.clear();
    _inputFocusNode.requestFocus();
  }

  void _pickSuggestion(String tagName) {
    widget.controller.addTag(tagName);
    widget.controller.inputController.clear();
    if (mounted) setState(() {});
  }

  List<({String name, int? count, bool isContext})> _buildMergedCatalog(
    List<TagStat> globalStats,
  ) {
    final byLower = <String, ({String name, int? count, bool isContext})>{};

    for (final raw in widget.contextTags) {
      final clean = TagCapsuleController.normalizeTagText(raw);
      if (clean.isEmpty) continue;
      byLower[clean.toLowerCase()] = (
        name: clean,
        count: null,
        isContext: true,
      );
    }

    for (final st in globalStats) {
      final clean = TagCapsuleController.normalizeTagText(st.name);
      if (clean.isEmpty) continue;
      final key = clean.toLowerCase();
      final existing = byLower[key];
      byLower[key] = (
        name: existing?.name ?? clean,
        count: st.totalCount,
        isContext: existing?.isContext ?? false,
      );
    }

    return byLower.values.toList();
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(paletteProvider);
    final tagStatsAsync = ref.watch(tagStatsProvider);
    final globalStats = tagStatsAsync.valueOrNull ?? const <TagStat>[];
    final catalog = _buildMergedCatalog(globalStats);

    final selectedTags = widget.controller.tags;
    final rawQuery = widget.controller.inputController.text;
    final cleanQuery = TagCapsuleController.normalizeTagText(rawQuery);
    final queryLower = cleanQuery.toLowerCase();

    // Unselected candidates
    final unselected = catalog
        .where((item) => !widget.controller.containsTag(item.name))
        .toList();

    List<({String name, int? count, bool isContext})> quickRecommendations =
        const [];
    List<({String name, int? count, bool isContext})> matchingSuggestions =
        const [];
    var hasExactCatalogMatch = false;

    if (queryLower.isEmpty) {
      // Context tags first, then top-used library tags (up to 10 pills)
      final sorted = [...unselected]..sort((a, b) {
          if (a.isContext != b.isContext) {
            return a.isContext ? -1 : 1;
          }
          return (b.count ?? 0).compareTo(a.count ?? 0);
        });
      quickRecommendations = sorted.take(10).toList();
    } else {
      hasExactCatalogMatch =
          catalog.any((c) => c.name.toLowerCase() == queryLower);
      final filtered = unselected
          .where((c) => c.name.toLowerCase().contains(queryLower))
          .toList()
        ..sort((a, b) {
          final aLow = a.name.toLowerCase();
          final bLow = b.name.toLowerCase();
          final aExact = aLow == queryLower;
          final bExact = bLow == queryLower;
          if (aExact != bExact) return aExact ? -1 : 1;

          final aPrefix = aLow.startsWith(queryLower);
          final bPrefix = bLow.startsWith(queryLower);
          if (aPrefix != bPrefix) return aPrefix ? -1 : 1;

          if (a.isContext != b.isContext) return a.isContext ? -1 : 1;
          return (b.count ?? 0).compareTo(a.count ?? 0);
        });
      matchingSuggestions = filtered.take(8).toList();
    }

    final showCreateNewChip = cleanQuery.isNotEmpty &&
        !hasExactCatalogMatch &&
        !widget.controller.containsTag(cleanQuery);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 1. Capsule + Inline Input Box
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _inputFocusNode.requestFocus(),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            width: double.infinity,
            constraints: const BoxConstraints(minHeight: 42),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: palette.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: _isFocused ? palette.accent : palette.border,
                width: _isFocused ? 1.5 : 1.0,
              ),
            ),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final tag in selectedTags)
                  _SelectedTagCapsule(
                    tag: tag,
                    palette: palette,
                    onRemove: () => widget.controller.removeTag(tag),
                  ),
                ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 130, maxWidth: 260),
                  child: IntrinsicWidth(
                    child: Focus(
                      onKeyEvent: (_, event) {
                        if (event is KeyDownEvent &&
                            event.logicalKey == LogicalKeyboardKey.backspace &&
                            widget.controller.inputController.text.isEmpty &&
                            selectedTags.isNotEmpty) {
                          widget.controller.removeLastTag();
                          return KeyEventResult.handled;
                        }
                        return KeyEventResult.ignored;
                      },
                      child: TextField(
                        controller: widget.controller.inputController,
                        focusNode: _inputFocusNode,
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) => _commitCurrentInput(),
                        style: TextStyle(
                          fontSize: 13,
                          color: palette.textPrimary,
                        ),
                        decoration: InputDecoration(
                          isDense: true,
                          border: InputBorder.none,
                          contentPadding:
                              const EdgeInsets.symmetric(vertical: 4),
                          hintText: selectedTags.isEmpty
                              ? widget.placeholder
                              : '继续添加标签...',
                          hintStyle: TextStyle(
                            fontSize: 12.5,
                            color: palette.textMuted,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),

        // 2. Autocomplete Matches while Typing
        if (cleanQuery.isNotEmpty &&
            (showCreateNewChip || matchingSuggestions.isNotEmpty)) ...[
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: palette.surfaceElevated,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: palette.border),
            ),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                if (showCreateNewChip)
                  InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: () => _pickSuggestion(cleanQuery),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: palette.accentSoft,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: palette.accent.withValues(alpha: 0.45),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(LucideIcons.plus, size: 12, color: palette.accent),
                          const SizedBox(width: 4),
                          Text(
                            '新建 "#$cleanQuery"',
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
                for (final item in matchingSuggestions)
                  _CandidateTagCapsule(
                    name: item.name,
                    count: item.count,
                    isContext: item.isContext,
                    palette: palette,
                    onTap: () => _pickSuggestion(item.name),
                  ),
              ],
            ),
          ),
        ]
        // 3. Default Quick-Pick Pills when Input is Empty ("本文标签 + 高频常用标签")
        else if (cleanQuery.isEmpty && quickRecommendations.isNotEmpty) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Icon(LucideIcons.sparkles, size: 12, color: palette.textMuted),
              const SizedBox(width: 4),
              Text(
                '点选常用或本文标签：',
                style: TextStyle(
                  fontSize: 11.5,
                  color: palette.textMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final item in quickRecommendations)
                _CandidateTagCapsule(
                  name: item.name,
                  count: item.count,
                  isContext: item.isContext,
                  palette: palette,
                  onTap: () => _pickSuggestion(item.name),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _SelectedTagCapsule extends StatelessWidget {
  final String tag;
  final ReaderPalette palette;
  final VoidCallback onRemove;

  const _SelectedTagCapsule({
    required this.tag,
    required this.palette,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(9, 4, 6, 4),
      decoration: BoxDecoration(
        color: palette.accentSoft,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: palette.accent.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '#$tag',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: palette.accent,
            ),
          ),
          const SizedBox(width: 4),
          InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: onRemove,
            child: Padding(
              padding: const EdgeInsets.all(2),
              child: Icon(
                LucideIcons.x,
                size: 12,
                color: palette.accent,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CandidateTagCapsule extends StatelessWidget {
  final String name;
  final int? count;
  final bool isContext;
  final ReaderPalette palette;
  final VoidCallback onTap;

  const _CandidateTagCapsule({
    required this.name,
    required this.count,
    required this.isContext,
    required this.palette,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: isContext
              ? palette.accentSoft.withValues(alpha: 0.55)
              : palette.surface,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: isContext
                ? palette.accent.withValues(alpha: 0.35)
                : palette.border,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '#$name',
              style: TextStyle(
                fontSize: 11.8,
                fontWeight: isContext ? FontWeight.w600 : FontWeight.w500,
                color: isContext ? palette.accent : palette.textSecondary,
              ),
            ),
            if (count != null && count! > 0) ...[
              const SizedBox(width: 4),
              Text(
                '$count',
                style: TextStyle(
                  fontSize: 10.5,
                  color: palette.textMuted,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
