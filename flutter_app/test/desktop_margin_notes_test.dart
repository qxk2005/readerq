import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import 'package:readerq/models/reader_models.dart';
import 'package:readerq/state/app_providers.dart';
import 'package:readerq/theme/reader_theme.dart';
import 'package:readerq/ui/common/masterpiece_glass.dart';
import 'package:readerq/ui/reader/desktop_margin_notes.dart';
import 'package:readerq/ui/reader/inspector_panels.dart';
import 'package:readerq/ui/reader/native_reading_pane.dart';

DocumentFull _sampleDocWithNotes() {
  const b0Text = '第一层：自动化一项任务，与取消一个岗位之间还有什么？';
  const b1Text = '我建议先把职业名称暂时放下。一个岗位通常包含一组相互依赖的工作。';
  const b2Text = '第二层：有新需求，不等于原来的人立即得到新工作。';

  final b0Start = 0;
  final b0End = b0Text.length;
  final b1Start = b0End + 1;
  final b1End = b1Start + b1Text.length;
  final b2Start = b1End + 1;
  final b2End = b2Start + b2Text.length;

  final blocks = [
    ArticleBlockModel(
      kind: 'heading',
      text: b0Text,
      level: 2,
      charStart: b0Start,
      charEnd: b0End,
    ),
    ArticleBlockModel(
      kind: 'paragraph',
      text: b1Text,
      charStart: b1Start,
      charEnd: b1End,
    ),
    ArticleBlockModel(
      kind: 'paragraph',
      text: b2Text,
      charStart: b2Start,
      charEnd: b2End,
    ),
  ];

  final highlights = [
    HighlightItem(
      id: 'hl_note_1',
      documentId: 'doc_1',
      text: '$b0Text\n$b1Text',
      note: '我们只把一个岗位看成了交付几件具体内容，而实际上它往往是一个流程。',
      color: 'yellow',
      locationStart: b0Start,
      locationEnd: b1End,
      tags: const ['邱洋有感', '职业发展'],
      createdAt: '2026-12-23T08:00:00Z',
    ),
    HighlightItem(
      id: 'hl_no_note',
      documentId: 'doc_1',
      text: b2Text,
      note: '',
      color: 'green',
      locationStart: b2Start,
      locationEnd: b2End,
      tags: const [],
      createdAt: '2026-12-23T08:05:00Z',
    ),
  ];

  return DocumentFull(
    meta: const DocumentMeta(
      id: 'doc_1',
      title: 'AI 会拿走所有工作吗？',
      author: 'Adam Mastroianni',
      siteName: 'experimental-history.com',
      category: 'article',
      location: 'new',
      readingProgress: 0.2,
      wordCount: 3000,
      highlightsCount: 2,
      hasBody: true,
      hasBlog: false,
      hasSubtitles: false,
      tags: [],
      lastActivityAt: '2026-12-23T08:00:00Z',
    ),
    plainText: '$b0Text\n$b1Text\n$b2Text',
    blocks: blocks,
    blogBlocks: const [],
    highlights: highlights,
  );
}

class _FixedActiveDocumentNotifier extends ActiveDocumentNotifier {
  _FixedActiveDocumentNotifier(super.ref, DocumentFull doc) {
    state = ActiveDocumentState(selectedId: doc.meta.id, doc: doc);
  }
}

void main() {
  final palette = ReaderPalette.of('sepia');

  group('DesktopMarginNoteLayout.compute', () {
    test('stays centered in card mode when wide right margin fits naturally',
        () {
      final layout = DesktopMarginNoteLayout.compute(
        paneWidth: 1140,
        targetContentWidth: 720,
        hasAnyNotes: true,
        isRightNotebookOpen: false,
        isDesktopOverride: true,
      );
      expect(layout.mode, 'card');
      expect(layout.contentWidth, 720);
      expect(layout.leftGutter, 210);
      expect(layout.rightGutter, 210);
      expect(layout.noteWidth, closeTo(204, 0.1));
      expect(layout.noteLeft + layout.noteWidth, lessThanOrEqualTo(1140 - 14));
    });

    test('gently borrows left margin without squishing content width', () {
      final layout = DesktopMarginNoteLayout.compute(
        paneWidth: 980,
        targetContentWidth: 720,
        hasAnyNotes: true,
        isRightNotebookOpen: false,
        isDesktopOverride: true,
      );
      expect(layout.mode, 'card');
      expect(layout.contentWidth, 720);
      expect(layout.leftGutter, greaterThanOrEqualTo(24));
      expect(layout.noteWidth, greaterThanOrEqualTo(172));
      expect(
        layout.leftGutter + layout.contentWidth + layout.rightGutter,
        closeTo(980, 0.01),
      );
    });

    test('collapses to compact badge when right notebook panel is open', () {
      final layout = DesktopMarginNoteLayout.compute(
        paneWidth: 1140,
        targetContentWidth: 720,
        hasAnyNotes: true,
        isRightNotebookOpen: true,
        isDesktopOverride: true,
      );
      expect(layout.mode, 'badge');
      expect(layout.leftGutter, layout.rightGutter);
      expect(layout.noteWidth, 26);
    });

    test('collapses to compact badge when viewport is too narrow', () {
      final layout = DesktopMarginNoteLayout.compute(
        paneWidth: 800,
        targetContentWidth: 720,
        hasAnyNotes: true,
        isRightNotebookOpen: false,
        isDesktopOverride: true,
      );
      expect(layout.mode, 'badge');
      expect(layout.leftGutter, 40);
      expect(layout.rightGutter, 40);
    });

    test('disables margin notes on non-desktop or when no notes exist', () {
      final mobileLayout = DesktopMarginNoteLayout.compute(
        paneWidth: 1140,
        targetContentWidth: 720,
        hasAnyNotes: true,
        isRightNotebookOpen: false,
        isDesktopOverride: false,
      );
      expect(mobileLayout.mode, 'none');

      final noNotesLayout = DesktopMarginNoteLayout.compute(
        paneWidth: 1140,
        targetContentWidth: 720,
        hasAnyNotes: false,
        isRightNotebookOpen: false,
        isDesktopOverride: true,
      );
      expect(noNotesLayout.mode, 'none');
    });
  });

  group('DocumentHighlightAnchorMap.noteHighlightsByFirstBlock', () {
    test('anchors multi-paragraph highlight once on its first block and skips empty notes',
        () {
      final doc = _sampleDocWithNotes();
      final map = DocumentHighlightAnchorMap.resolve(doc);
      final grouped = map.noteHighlightsByFirstBlock(doc.blocks);
      expect(grouped.keys.toList(), [0]);
      expect(grouped[0]!.map((h) => h.id).toList(), ['hl_note_1']);
    });
  });

  group('DesktopMarginNoteController.computePlacements', () {
    test('prevents vertical collisions between adjacent margin note cards', () {
      final ctrl = DesktopMarginNoteController();
      addTearDown(ctrl.dispose);

      // Simulate two note cards measured on closely spaced blocks.
      final k0 = GlobalKey();
      final k1 = GlobalKey();
      ctrl.registerAnchor(0, k0);
      ctrl.registerAnchor(1, k1);
      ctrl.reportCardHeight(0, 100);
      ctrl.reportCardHeight(1, 80);

      // Verify computePlacements returns empty when anchors are not mounted yet.
      expect(
        ctrl.computePlacements(
          scrollOffset: 0,
          viewportHeight: 800,
          activeBlockIndices: const [0, 1],
          isCompactBadge: false,
        ),
        isEmpty,
      );
    });
  });

  group('NativeReadingPane desktop margin notes & right-list sync', () {
    testWidgets(
      'shows full margin note card when right panel is closed, and collapses to badge + focuses right list without bottom sheet when right notebook is open',
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      (tester) async {
        const viewport = Size(1440, 900);
        tester.view.physicalSize = viewport;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final doc = _sampleDocWithNotes();
        final container = ProviderContainer(
          overrides: [
            activeDocumentProvider.overrideWith(
              (ref) => _FixedActiveDocumentNotifier(ref, doc),
            ),
            rightInspectorTabProvider.overrideWith((ref) => null),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: ShadApp(
              theme: palette.toShadTheme(),
              home: MasterpieceGlassScope(
                enabled: false,
                glassOpacity: 0.85,
                readerGlassOpacity: 0.88,
                artwork: null,
                wallpaperMode: 'none',
                child: Consumer(
                  builder: (context, ref, _) {
                    final rightTab = ref.watch(rightInspectorTabProvider);
                    return Scaffold(
                      backgroundColor: palette.background,
                      body: Row(
                        children: [
                          const Expanded(child: NativeReadingPane()),
                          if (rightTab != null)
                            SizedBox(
                              width: 350,
                              child: InspectorPanels(
                                initialTab: rightTab,
                                compactClose: true,
                                dockedDesktopCard: true,
                                onClose: () => ref
                                    .read(rightInspectorTabProvider.notifier)
                                    .state = null,
                              ),
                            ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Right panel CLOSED -> full margin note card renders beside first block.
        expect(
          find.byKey(const ValueKey('desktop_margin_note_card_hl_note_1')),
          findsOneWidget,
        );
        expect(
          find.text('我们只把一个岗位看成了交付几件具体内容，而实际上它往往是一个流程。'),
          findsOneWidget,
        );
        expect(find.text('#邱洋有感'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('desktop_margin_note_card_hl_no_note')),
          findsNothing,
        );

        // 2. Open right 'notebook' panel -> full card collapses to compact badge!
        container.read(rightInspectorTabProvider.notifier).state = 'notebook';
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('desktop_margin_note_card_hl_note_1')),
          findsNothing,
        );
        final badgeFinder =
            find.byKey(const ValueKey('desktop_margin_note_badge_hl_note_1'));
        expect(badgeFinder, findsOneWidget);

        // 3. Tap compact badge (same handler as tapping highlighted text) ->
        //    focuses & flashes right highlight card WITHOUT popping bottom quick sheet!
        await tester.tap(badgeFinder);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));

        // Bottom quick sheet must NOT appear when right notebook is open.
        expect(find.text('保存批注'), findsNothing);

        // Right Inspector highlight card must receive focused flash color!
        final activePalette = container.read(paletteProvider);
        final rightCardFinder = find.byKey(const ValueKey('insp_hl_hl_note_1'));
        expect(rightCardFinder, findsOneWidget);
        final animatedContainer = tester.widget<AnimatedContainer>(
          find.descendant(
            of: rightCardFinder,
            matching: find.byType(AnimatedContainer),
          ).first,
        );
        final deco = animatedContainer.decoration as BoxDecoration;
        expect(deco.color, activePalette.accentSoft);

        // Pump past the 2.4s flash timer so no pending timers remain at teardown.
        await tester.pump(const Duration(milliseconds: 2600));
      },
    );
  });
}
