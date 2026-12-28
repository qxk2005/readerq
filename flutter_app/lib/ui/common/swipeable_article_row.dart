import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:readerq_ffi/readerq_ffi.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/reader_models.dart';
import '../../services/reader_haptics.dart';
import '../../state/app_providers.dart';
import 'masterpiece_glass.dart';
import 'tag_capsule_editor.dart';

/// Visual & behavioral descriptor for a single configurable article list swipe action.
class ArticleSwipeActionMeta {
  final String id;
  final String label;
  final String shortLabel;
  final String description;
  final IconData icon;
  final Color color;

  const ArticleSwipeActionMeta({
    required this.id,
    required this.label,
    required this.shortLabel,
    required this.description,
    required this.icon,
    required this.color,
  });
}

/// Resolves display metadata for any `ArticleListSwipeActionIds` entry.
/// When [currentLocation] is provided (e.g. `'trash'` or `'archive'`), labels adapt contextually.
ArticleSwipeActionMeta describeArticleSwipeAction(
  String actionId, {
  String? currentLocation,
}) {
  final loc = (currentLocation ?? '').trim().toLowerCase();
  return switch (actionId) {
    ArticleListSwipeActionIds.archive => const ArticleSwipeActionMeta(
        id: ArticleListSwipeActionIds.archive,
        label: '归档',
        shortLabel: '归档',
        description: '将文章移入归档（已在归档中时自动切换为移至收件箱）',
        icon: LucideIcons.archive,
        color: Color(0xFF10B981),
      ),
    ArticleListSwipeActionIds.trash => const ArticleSwipeActionMeta(
        id: ArticleListSwipeActionIds.trash,
        label: '删除',
        shortLabel: '删除',
        description: '移入垃圾箱并支持底部一键撤销（已在垃圾箱时切换为恢复）',
        icon: LucideIcons.trash2,
        color: Color(0xFFEF4444),
      ),
    ArticleListSwipeActionIds.later => const ArticleSwipeActionMeta(
        id: ArticleListSwipeActionIds.later,
        label: '稍后读',
        shortLabel: '稍后读',
        description: '移入稍后读队列（已在稍后读中时自动切换为移至收件箱）',
        icon: LucideIcons.clock,
        color: Color(0xFFF59E0B),
      ),
    ArticleListSwipeActionIds.inbox => ArticleSwipeActionMeta(
        id: ArticleListSwipeActionIds.inbox,
        label: loc == 'trash' ? '恢复至收件箱' : '移至收件箱',
        shortLabel: loc == 'trash' ? '恢复' : '收件箱',
        description: '放入收件箱优先阅读（已在收件箱中时自动切换为稍后读）',
        icon: LucideIcons.inbox,
        color: const Color(0xFF3B82F6),
      ),
    ArticleListSwipeActionIds.tags => const ArticleSwipeActionMeta(
        id: ArticleListSwipeActionIds.tags,
        label: '管理标签',
        shortLabel: '标签',
        description: '直接打开标签胶囊编辑器，为文章增删标签',
        icon: LucideIcons.tag,
        color: Color(0xFF8B5CF6),
      ),
    ArticleListSwipeActionIds.copyLink => const ArticleSwipeActionMeta(
        id: ArticleListSwipeActionIds.copyLink,
        label: '复制链接',
        shortLabel: '复制',
        description: '复制文章原始网址到剪贴板',
        icon: LucideIcons.link2,
        color: Color(0xFF06B6D4),
      ),
    ArticleListSwipeActionIds.openExternal => const ArticleSwipeActionMeta(
        id: ArticleListSwipeActionIds.openExternal,
        label: '打开原文',
        shortLabel: '原文',
        description: '在系统默认浏览器中打开原文网页',
        icon: LucideIcons.externalLink,
        color: Color(0xFF6366F1),
      ),
    _ => const ArticleSwipeActionMeta(
        id: ArticleListSwipeActionIds.more,
        label: '更多操作',
        shortLabel: '更多',
        description: '弹出快捷操作面板（含收件箱、稍后读、归档、标签、删除等）',
        icon: LucideIcons.ellipsis,
        color: Color(0xFF64748B),
      ),
  };
}

/// Shared coordinator ensuring at most ONE `SwipeableArticleRow` stays open within a list
/// and automatically closing any open drawer when the list starts scrolling.
class ArticleSwipeGroupController extends ValueNotifier<String?> {
  ArticleSwipeGroupController() : super(null);

  void open(String rowId) {
    if (value != rowId) value = rowId;
  }

  void closeIf(String rowId) {
    if (value == rowId) value = null;
  }

  void closeAll() {
    if (value != null) value = null;
  }
}

/// Provides an [ArticleSwipeGroupController] to descendant [SwipeableArticleRow] widgets
/// and automatically closes any expanded drawer when vertical scrolling starts.
class ArticleSwipeGroupScope extends StatefulWidget {
  final Widget child;
  final ArticleSwipeGroupController? controller;

  const ArticleSwipeGroupScope({
    super.key,
    required this.child,
    this.controller,
  });

  static ArticleSwipeGroupController? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<_InheritedSwipeGroupScope>()
        ?.controller;
  }

  @override
  State<ArticleSwipeGroupScope> createState() => _ArticleSwipeGroupScopeState();
}

class _ArticleSwipeGroupScopeState extends State<ArticleSwipeGroupScope> {
  ArticleSwipeGroupController? _ownedController;

  ArticleSwipeGroupController get _effectiveController =>
      widget.controller ?? (_ownedController ??= ArticleSwipeGroupController());

  @override
  void dispose() {
    _ownedController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = _effectiveController;
    return _InheritedSwipeGroupScope(
      controller: ctrl,
      child: NotificationListener<UserScrollNotification>(
        onNotification: (notif) {
          if (notif.direction != ScrollDirection.idle) {
            ctrl.closeAll();
          }
          return false;
        },
        child: widget.child,
      ),
    );
  }
}

class _InheritedSwipeGroupScope extends InheritedWidget {
  final ArticleSwipeGroupController controller;

  const _InheritedSwipeGroupScope({
    required this.controller,
    required super.child,
  });

  @override
  bool updateShouldNotify(covariant _InheritedSwipeGroupScope oldWidget) =>
      oldWidget.controller != controller;
}

/// Left-swipe reveal action drawer (iOS Mail / WeChat style):
/// - Swipe left to reveal 1–3 configurable action buttons on the right; tap a button to execute
/// - Never interferes with vertical scrolling or left-edge OS back gestures (rightward swipe from rest is ignored)
/// - Automatically closes other open rows in the same [ArticleSwipeGroupScope]
/// - Zero visual bleed behind transparent/glass rows when closed (`_offset == 0`)
class SwipeableArticleRow extends StatefulWidget {
  final String rowId;
  final bool enabled;
  final List<ArticleSwipeActionMeta> actions;
  final bool compact;
  final double borderRadius;
  final EdgeInsetsGeometry trayPadding;
  final void Function(String actionId) onActionTap;
  final Widget child;

  const SwipeableArticleRow({
    super.key,
    required this.rowId,
    required this.enabled,
    required this.actions,
    this.compact = false,
    this.borderRadius = 11.0,
    this.trayPadding = const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    required this.onActionTap,
    required this.child,
  });

  @override
  State<SwipeableArticleRow> createState() => _SwipeableArticleRowState();
}

class _SwipeableArticleRowState extends State<SwipeableArticleRow>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animCtrl;
  Animation<double>? _snapAnim;
  double _revealPx = 0.0;
  double _lastMaxTrayWidth = 180.0;
  bool _isDragging = false;
  ArticleSwipeGroupController? _groupCtrl;

  bool get _isOpen => _revealPx > 2.0;

  @override
  void initState() {
    super.initState();
    _animCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 210),
    )..addListener(() {
        final anim = _snapAnim;
        if (anim != null && mounted) {
          setState(() => _revealPx = anim.value);
        }
      });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextCtrl = ArticleSwipeGroupScope.maybeOf(context);
    if (_groupCtrl != nextCtrl) {
      _groupCtrl?.removeListener(_onGroupChanged);
      _groupCtrl = nextCtrl;
      _groupCtrl?.addListener(_onGroupChanged);
    }
  }

  @override
  void didUpdateWidget(covariant SwipeableArticleRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled || widget.actions.isEmpty) {
      if (_revealPx > 0) {
        _animCtrl.stop();
        _revealPx = 0;
        _groupCtrl?.closeIf(widget.rowId);
      }
    }
  }

  void _onGroupChanged() {
    final openId = _groupCtrl?.value;
    if (openId != widget.rowId && _revealPx > 0.5 && !_isDragging) {
      _animateTo(0.0);
    }
  }

  void _animateTo(double target, {bool hapticOnOpen = false}) {
    _animCtrl.stop();
    if ((target - _revealPx).abs() < 0.5) {
      setState(() => _revealPx = target);
      if (target <= 0.5) {
        _groupCtrl?.closeIf(widget.rowId);
      } else {
        _groupCtrl?.open(widget.rowId);
      }
      return;
    }
    if (target > 0.5) {
      _groupCtrl?.open(widget.rowId);
      if (hapticOnOpen) {
        ReaderHaptics.selectionTick(bypassThrottle: true);
      }
    } else {
      _groupCtrl?.closeIf(widget.rowId);
    }
    _snapAnim = Tween<double>(begin: _revealPx, end: target).animate(
      CurvedAnimation(parent: _animCtrl, curve: Curves.easeOutCubic),
    );
    _animCtrl.forward(from: 0.0);
  }

  double _computeTrayWidth(double rowWidth) {
    final count = widget.actions.length;
    if (count == 0) return 0.0;
    final perButton = widget.compact ? 54.0 : (count >= 3 ? 60.0 : 68.0);
    final desired = perButton * count;
    if (!rowWidth.isFinite || rowWidth <= 0) return desired;
    return math.min(desired, rowWidth * 0.74);
  }

  void _handleDragStart(DragStartDetails details) {
    if (!widget.enabled || widget.actions.isEmpty) return;
    _animCtrl.stop();
    _isDragging = true;
    if (_revealPx <= 0.5) {
      _groupCtrl?.closeAll();
    }
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    if (!widget.enabled || widget.actions.isEmpty || !_isDragging) return;
    final dx = details.delta.dx;
    // Ignore rightward drags when already closed so left-edge back navigation stays untouched.
    if (_revealPx <= 0.0 && dx > 0) return;

    final maxTray = _lastMaxTrayWidth;
    if (maxTray <= 0) return;

    var next = _revealPx - dx;
    if (next < 0) {
      next = 0;
    } else if (next > maxTray) {
      // Gentle rubber-band resistance beyond full reveal
      final extra = next - maxTray;
      next = maxTray + extra * 0.25;
    }
    if ((next - _revealPx).abs() >= 0.25) {
      setState(() => _revealPx = next);
    }
  }

  void _handleDragEnd(DragEndDetails details) {
    if (!_isDragging) return;
    _isDragging = false;
    final maxTray = _lastMaxTrayWidth;
    if (maxTray <= 0) {
      _animateTo(0.0);
      return;
    }
    final vx = details.velocity.pixelsPerSecond.dx;
    final bool shouldOpen;
    if (vx < -280.0) {
      shouldOpen = true;
    } else if (vx > 280.0) {
      shouldOpen = false;
    } else {
      shouldOpen = _revealPx >= maxTray * 0.40;
    }
    _animateTo(shouldOpen ? maxTray : 0.0, hapticOnOpen: shouldOpen);
  }

  void _handleDragCancel() {
    if (!_isDragging) return;
    _isDragging = false;
    final maxTray = _lastMaxTrayWidth;
    final shouldOpen = maxTray > 0 && _revealPx >= maxTray * 0.45;
    _animateTo(shouldOpen ? maxTray : 0.0);
  }

  @override
  void dispose() {
    _groupCtrl?.removeListener(_onGroupChanged);
    _groupCtrl?.closeIf(widget.rowId);
    _animCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled || widget.actions.isEmpty) {
      return widget.child;
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final trayWidth = _computeTrayWidth(constraints.maxWidth);
        _lastMaxTrayWidth = trayWidth;
        final visibleReveal = _revealPx.clamp(0.0, trayWidth + 28.0);
        final showTray = visibleReveal > 0.5;
        final resolvedPadding =
            widget.trayPadding.resolve(Directionality.of(context));
        final radius = BorderRadius.circular(widget.borderRadius);

        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          onHorizontalDragStart: _handleDragStart,
          onHorizontalDragUpdate: _handleDragUpdate,
          onHorizontalDragEnd: _handleDragEnd,
          onHorizontalDragCancel: _handleDragCancel,
          child: Stack(
            children: [
              if (showTray)
                Positioned.fill(
                  child: Padding(
                    padding: resolvedPadding,
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: ClipRRect(
                        borderRadius: radius,
                        child: SizedBox(
                          width: math.max(
                            0.0,
                            visibleReveal - resolvedPadding.right * 0.35,
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (var i = 0; i < widget.actions.length; i++)
                                Expanded(
                                  child: _SwipeDrawerActionButton(
                                    key: ValueKey(
                                      'swipe_action_${widget.rowId}_${widget.actions[i].id}',
                                    ),
                                    meta: widget.actions[i],
                                    compact: widget.compact,
                                    showLeftHairline: i > 0,
                                    onTap: () {
                                      final actionId = widget.actions[i].id;
                                      _animateTo(0.0);
                                      widget.onActionTap(actionId);
                                    },
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              Transform.translate(
                offset: Offset(-visibleReveal, 0),
                child: _isOpen
                    ? Stack(
                        children: [
                          AbsorbPointer(child: widget.child),
                          Positioned.fill(
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => _animateTo(0.0),
                            ),
                          ),
                        ],
                      )
                    : widget.child,
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SwipeDrawerActionButton extends StatelessWidget {
  final ArticleSwipeActionMeta meta;
  final bool compact;
  final bool showLeftHairline;
  final VoidCallback onTap;

  const _SwipeDrawerActionButton({
    super.key,
    required this.meta,
    required this.compact,
    required this.showLeftHairline,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          color: meta.color,
          border: showLeftHairline
              ? Border(
                  left: BorderSide(
                    color: Colors.white.withValues(alpha: 0.22),
                    width: 0.8,
                  ),
                )
              : null,
        ),
        padding: EdgeInsets.symmetric(
          horizontal: 4,
          vertical: compact ? 2 : 6,
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: compact
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(meta.icon, size: 13.5, color: Colors.white),
                    const SizedBox(width: 3),
                    Text(
                      meta.shortLabel,
                      maxLines: 1,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                        height: 1.1,
                      ),
                    ),
                  ],
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(meta.icon, size: 17, color: Colors.white),
                    const SizedBox(height: 4),
                    Text(
                      meta.shortLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                        height: 1.1,
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

/// Unified executor for all left-swipe actions across Companion List, Library List,
/// and RSS Feed List:
/// - Optimistic move (`archive` / `trash` / `later` / `inbox`) with floating 1-tap `撤销` SnackBar
/// - Seamless `triageOpenDocument` integration when acting on the currently open article
/// - Native Tag Editor sheet (`tags`), Clipboard copy (`copy_link`), External Browser (`open_external`),
///   and full frosted-glass More Actions sheet (`more`)
Future<void> executeArticleSwipeAction({
  required BuildContext context,
  required WidgetRef ref,
  required DocumentMeta doc,
  required String actionId,
  required FutureOr<void> Function(String targetLocation) onMoveLocation,
  FutureOr<void> Function(String restoreLocation)? onUndoMoveLocation,
}) async {
  switch (actionId) {
    case ArticleListSwipeActionIds.archive:
    case ArticleListSwipeActionIds.trash:
    case ArticleListSwipeActionIds.later:
    case ArticleListSwipeActionIds.inbox:
      final targetLoc = switch (actionId) {
        ArticleListSwipeActionIds.archive => 'archive',
        ArticleListSwipeActionIds.trash => 'trash',
        ArticleListSwipeActionIds.later => 'later',
        _ => 'new',
      };
      final prevLoc = doc.location.isEmpty ? 'new' : doc.location;
      // Capture ScaffoldMessenger BEFORE `onMoveLocation`, because removing the archived/trashed
      // row from the list immediately unmounts the row's BuildContext!
      final messenger = ScaffoldMessenger.maybeOf(context);
      await onMoveLocation(targetLoc);
      if (messenger == null || !messenger.mounted) return;
      final shortTitle = doc.title.trim().length > 18
          ? '${doc.title.trim().substring(0, 18)}…'
          : doc.title.trim();
      final verb = switch (targetLoc) {
        'archive' => '已归档',
        'trash' => '已移入垃圾箱',
        'later' => '已移至稍后读',
        _ => prevLoc == 'trash' ? '已恢复至收件箱' : '已移至收件箱',
      };
      messenger.clearSnackBars();
      messenger.showSnackBar(
        SnackBar(
          content: Text('$verb「$shortTitle」'),
          duration: const Duration(milliseconds: 3600),
          behavior: SnackBarBehavior.floating,
          action: prevLoc != targetLoc
              ? SnackBarAction(
                  label: '撤销',
                  onPressed: () {
                    ReaderHaptics.selectionTick(bypassThrottle: true);
                    if (onUndoMoveLocation != null) {
                      onUndoMoveLocation(prevLoc);
                    } else {
                      onMoveLocation(prevLoc);
                    }
                  },
                )
              : null,
        ),
      );
      return;

    case ArticleListSwipeActionIds.copyLink:
      final link = (doc.sourceUrl ?? doc.url ?? '').trim();
      if (link.isEmpty) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(
            content: Text('该文章暂无可复制的原文链接'),
            duration: Duration(milliseconds: 1400),
            behavior: SnackBarBehavior.floating,
          ),
        );
        return;
      }
      await Clipboard.setData(ClipboardData(text: link));
      ReaderHaptics.confirmSuccess();
      if (!context.mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(
          content: Text('已复制原文链接'),
          duration: Duration(milliseconds: 1200),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;

    case ArticleListSwipeActionIds.openExternal:
      final link = (doc.sourceUrl ?? doc.url ?? '').trim();
      final uri = Uri.tryParse(link);
      if (uri == null || !uri.hasScheme) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(
            content: Text('该文章暂无有效的外部链接'),
            duration: Duration(milliseconds: 1400),
            behavior: SnackBarBehavior.floating,
          ),
        );
        return;
      }
      ReaderHaptics.lightTap();
      await launchUrl(uri, mode: LaunchMode.externalApplication);
      return;

    case ArticleListSwipeActionIds.tags:
      await _showQuickDocumentTagEditor(
        context: context,
        ref: ref,
        doc: doc,
      );
      return;

    case ArticleListSwipeActionIds.more:
      await _showArticleMoreActionsSheet(
        context: context,
        ref: ref,
        doc: doc,
        onSelectAction: (chosenId) => executeArticleSwipeAction(
          context: context,
          ref: ref,
          doc: doc,
          actionId: chosenId,
          onMoveLocation: onMoveLocation,
          onUndoMoveLocation: onUndoMoveLocation,
        ),
      );
      return;
  }
}

Future<void> _showQuickDocumentTagEditor({
  required BuildContext context,
  required WidgetRef ref,
  required DocumentMeta doc,
}) async {
  final palette = ref.read(paletteProvider);
  final tagCtrl = TagCapsuleController(initialTags: doc.tags);

  final saved = await showShadDialog<bool>(
    context: context,
    builder: (dialogCtx) {
      return ShadDialog(
        title: const Text('管理文章标签'),
        description: Text(
          doc.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          ShadButton.outline(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: const Text('取消'),
          ),
          ShadButton(
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: const Text('保存标签'),
          ),
        ],
        child: Material(
          type: MaterialType.transparency,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '点选推荐、输入自动补全或回车新建标签',
                  style: TextStyle(
                    fontSize: 12,
                    color: palette.textSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                TagCapsuleEditor(
                  controller: tagCtrl,
                  contextTags: doc.tags,
                  placeholder: '输入 #标签 并回车添加…',
                ),
              ],
            ),
          ),
        ),
      );
    },
  );

  final nextTags = tagCtrl.finalizeTags();
  Future<void>.delayed(const Duration(milliseconds: 350), tagCtrl.dispose);
  if (saved != true || !context.mounted) return;

  final activeState = ref.read(activeDocumentProvider);
  if (activeState.doc?.meta.id == doc.id) {
    await ref
        .read(activeDocumentProvider.notifier)
        .updateDocumentMetadata(tags: nextTags);
  } else {
    final optimisticMeta = doc.copyWith(tags: nextTags);
    ref
        .read(documentListProvider.notifier)
        .replaceDocumentMetaOptimistic(optimisticMeta);
    if (ReaderQCoreBridge.instance.isInitialized) {
      try {
        final raw = await ReaderQCoreBridge.instance.call(
          'update_document_metadata',
          {'id': doc.id, 'tags': nextTags},
        ) as Map<String, dynamic>;
        final updated = DocumentMeta.fromJson(raw);
        ref
            .read(documentListProvider.notifier)
            .replaceDocumentMetaOptimistic(updated);
        unawaited(RealtimeSyncCoordinator.instance.flushOutboxNow());
      } catch (_) {}
    }
    ref.invalidate(tagStatsProvider);
  }

  ReaderHaptics.confirmSuccess();
  if (!context.mounted) return;
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
    const SnackBar(
      content: Text('已更新文章标签'),
      duration: Duration(milliseconds: 1200),
      behavior: SnackBarBehavior.floating,
    ),
  );
}

Future<void> _showArticleMoreActionsSheet({
  required BuildContext context,
  required WidgetRef ref,
  required DocumentMeta doc,
  required Future<void> Function(String actionId) onSelectAction,
}) async {
  ReaderHaptics.lightTap();
  final loc = doc.location.trim().toLowerCase();
  final candidateIds = <String>[
    if (loc != 'new') ArticleListSwipeActionIds.inbox,
    if (loc != 'later') ArticleListSwipeActionIds.later,
    if (loc != 'archive') ArticleListSwipeActionIds.archive,
    ArticleListSwipeActionIds.tags,
    ArticleListSwipeActionIds.copyLink,
    ArticleListSwipeActionIds.openExternal,
    if (loc != 'trash') ArticleListSwipeActionIds.trash,
  ];

  final chosen = await showModalBottomSheet<String>(
    context: context,
    useSafeArea: false,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.28),
    builder: (sheetCtx) {
      final palette = ref.read(paletteProvider);
      final settings = ref.read(settingsProvider);
      final mq = MediaQuery.of(sheetCtx);
      final bottomSafe = math.max(mq.padding.bottom, 12.0);
      return Align(
        alignment: Alignment.bottomCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: MasterpieceGlassScope(
            enabled: settings.isWallpaperEnabled,
            glassOpacity: settings.readerGlassOpacity.clamp(0.82, 0.95),
            wallpaperMode: settings.wallpaperMode,
            child: FrostedGlassSurface(
              key: ValueKey('article_swipe_more_sheet_${doc.id}'),
              palette: palette,
              blurSigma: 28,
              opacityBoost: 0.08,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(22),
              ),
              padding: EdgeInsets.fromLTRB(16, 10, 16, bottomSafe + 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: palette.textMuted.withValues(alpha: 0.36),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    doc.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: palette.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Divider(height: 1, color: palette.border),
                  const SizedBox(height: 6),
                  for (final id in candidateIds)
                    Builder(
                      builder: (_) {
                        final meta = describeArticleSwipeAction(
                          id,
                          currentLocation: doc.location,
                        );
                        final isDanger = id == ArticleListSwipeActionIds.trash;
                        return InkWell(
                          key: ValueKey('swipe_more_item_$id'),
                          borderRadius: BorderRadius.circular(10),
                          onTap: () => Navigator.of(sheetCtx).pop(id),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 11,
                            ),
                            child: Row(
                              children: [
                                Container(
                                  width: 28,
                                  height: 28,
                                  decoration: BoxDecoration(
                                    color: meta.color.withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Icon(
                                    meta.icon,
                                    size: 15,
                                    color: meta.color,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Text(
                                    meta.label,
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                      color: isDanger
                                          ? palette.danger
                                          : palette.textPrimary,
                                    ),
                                  ),
                                ),
                                Icon(
                                  LucideIcons.chevronRight,
                                  size: 14,
                                  color: palette.textMuted,
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );

  if (chosen == null || !context.mounted) return;
  await onSelectAction(chosen);
}
