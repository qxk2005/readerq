import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:readerq/main.dart';
import 'package:readerq/models/reader_models.dart';
import 'package:readerq/services/ios_duo_shell_service.dart';
import 'package:readerq/state/app_providers.dart';

class _TestDocumentListNotifier extends DocumentListNotifier {
  _TestDocumentListNotifier(super.ref, List<DocumentMeta> seeded) {
    state = DocumentListState(
      items: seeded,
      isLoading: false,
      hasMore: false,
    );
  }

  @override
  Future<void> refresh({bool forceCloudFeed = false}) async {}
}

class _TestActiveDocumentNotifier extends ActiveDocumentNotifier {
  final Map<String, DocumentFull> _docs;
  _TestActiveDocumentNotifier(super.ref, this._docs);

  @override
  Future<void> selectDocument(
    String? docId, {
    int? jumpToOffset,
    Map<String, dynamic>? seedMeta,
  }) async {
    if (docId == null || docId.isEmpty) {
      state = const ActiveDocumentState();
      return;
    }
    state = ActiveDocumentState(
      selectedId: docId,
      doc: _docs[docId],
      isLoadingBody: false,
      pendingJumpHighlightCharOffset: jumpToOffset,
    );
  }
}

DocumentFull _buildLongArticle() {
  final blocks = <ArticleBlockModel>[];
  final sb = StringBuffer();
  for (var i = 0; i < 24; i++) {
    final text = '第 ${i + 1} 段正文：iPhone duo 外屏全宽阅读与纯滚动沉浸隐藏验证文本，用于确保垂直滚动超过 28pt 并测试轻点呼出微条。';
    final start = sb.length;
    sb.write(text);
    final end = sb.length;
    sb.write('\n\n');
    blocks.add(
      ArticleBlockModel(
        kind: 'paragraph',
        text: text,
        charStart: start,
        charEnd: end,
      ),
    );
  }
  return DocumentFull(
    meta: DocumentMeta.fromJson({
      'id': 'duo_fw_doc',
      'title': 'iPhone duo 外屏全宽沉浸阅读测试',
      'author': 'ReaderQ',
      'category': 'article',
      'location': 'new',
      'word_count': 960,
      'reading_progress': 0.0,
      'highlights_count': 0,
      'has_body': true,
      'has_blog': false,
      'has_subtitles': false,
      'tags': const <String>[],
    }),
    plainText: sb.toString(),
    blocks: blocks,
    blogBlocks: const [],
    highlights: const [],
  );
}

void main() {
  group('DuoShellState outer full-width helpers', () {
    test('outerTopBarClearancePadding adapts to trailing, leading, and unfolded', () {
      const trailingOuter = DuoShellState(
        isVerticalBarActive: true,
        verticalBarEdge: 'trailing',
        isUnfolded: false,
        sceneWidth: 466,
        sceneHeight: 678,
      );
      expect(
        trailingOuter.outerTopBarClearancePadding(),
        const EdgeInsets.fromLTRB(12, 8, 78, 7),
      );

      const leadingOuter = DuoShellState(
        isVerticalBarActive: true,
        verticalBarEdge: 'leading',
        isUnfolded: false,
        sceneWidth: 466,
        sceneHeight: 678,
      );
      expect(
        leadingOuter.outerTopBarClearancePadding(baseLeft: 12, baseRight: 12, top: 10, bottom: 10),
        const EdgeInsets.fromLTRB(78, 10, 12, 10),
      );

      const unfolded = DuoShellState(
        isVerticalBarActive: true,
        verticalBarEdge: 'trailing',
        isUnfolded: true,
        sceneWidth: 951,
        sceneHeight: 669,
      );
      expect(
        unfolded.outerTopBarClearancePadding(baseLeft: 12, baseRight: 12, top: 10, bottom: 10),
        const EdgeInsets.fromLTRB(12, 10, 12, 10),
      );
    });

    test('outerSheetHorizontalPadding expands when keyboard is closed on outer screen', () {
      const outer = DuoShellState(
        isVerticalBarActive: true,
        verticalBarEdge: 'trailing',
        isUnfolded: false,
        sceneWidth: 466,
        sceneHeight: 678,
      );
      const mq = MediaQueryData(
        size: Size(466, 678),
        viewPadding: EdgeInsets.only(right: 76, bottom: 12),
      );
      expect(
        outer.outerSheetHorizontalPadding(mq, keyboardVisible: false),
        const EdgeInsets.symmetric(horizontal: 8.0),
      );
      expect(
        outer.outerSheetHorizontalPadding(mq, keyboardVisible: true),
        outer.modalHorizontalSafePadding(mq),
      );
    });
  });

  testWidgets(
      'iPhone duo outer screen expands Reader & Inspector full width, keeps top clearance & browse rail, and toggles immersive chrome on scroll/tap',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(466, 678);
    tester.view.devicePixelRatio = 1.0;
    tester.view.viewPadding = const FakeViewPadding(right: 76, bottom: 12);
    tester.view.padding = const FakeViewPadding(right: 76, bottom: 12);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.view.resetViewPadding();
      tester.view.resetPadding();
    });

    final fullDoc = _buildLongArticle();
    late WidgetRef capturedRef;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreBootstrapProvider.overrideWith((ref) async => {'ok': true}),
          libraryStatsProvider.overrideWith((ref) async => const LibraryStats(
                totalDocuments: 1,
                totalHighlights: 0,
                totalTags: 0,
              )),
          tagStatsProvider.overrideWith((ref) async => const []),
          duoShellStateProvider.overrideWith(
            (ref) => const DuoShellState(
              isVerticalBarActive: true,
              verticalBarEdge: 'trailing',
              isUnfolded: false,
              sceneWidth: 466,
              sceneHeight: 678,
            ),
          ),
          documentListProvider.overrideWith(
            (ref) => _TestDocumentListNotifier(ref, [fullDoc.meta]),
          ),
          activeDocumentProvider.overrideWith(
            (ref) => _TestActiveDocumentNotifier(ref, {'duo_fw_doc': fullDoc}),
          ),
        ],
        child: Consumer(
          builder: (context, ref, _) {
            capturedRef = ref;
            return const ReaderQApp();
          },
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // 1. Browse home screen keeps the dedicated 76pt right vertical-bar column.
    final homeFeedRect = tester.getRect(find.byKey(const PageStorageKey<String>('readerq_home_feed_scroll')));
    expect(homeFeedRect.right, closeTo(466.0 - 76.0, 0.5));

    // 2. Open article on outer screen -> sheet spans full width (`>= 450pt`, 6pt margins).
    await capturedRef.read(activeDocumentProvider.notifier).selectDocument('duo_fw_doc');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    final sheetFinder = find.byKey(const ValueKey('frosted_reading_scroll_sheet'));
    expect(sheetFinder, findsOneWidget);
    final sheetRect = tester.getRect(sheetFinder);
    expect(sheetRect.width, closeTo(466.0, 0.5));
    expect(sheetRect.left, closeTo(0.0, 0.5));
    expect(sheetRect.right, closeTo(466.0, 0.5));
    final cardRect = tester.getRect(
      find.descendant(of: sheetFinder, matching: find.byType(ClipRRect)).first,
    );
    expect(cardRect.left, closeTo(6.0, 0.5));
    expect(cardRect.right, closeTo(460.0, 0.5));
    expect(cardRect.width, closeTo(454.0, 0.5));

    // Top pinned capsule bar clears right 78pt clock/Dynamic Island zone.
    final topCapsuleContainer = tester.widget<Container>(
      find.byKey(const ValueKey('duo_pinned_quick_capsule_bar')),
    );
    final topInsets = topCapsuleContainer.padding as EdgeInsets;
    expect(topInsets.right, equals(78.0));

    // 3. Scroll down past 28pt -> hides chrome and reveals edge handle.
    expect(capturedRef.read(duoOuterImmersiveChromeHiddenProvider), isFalse);
    final articleScroll = find.byType(CustomScrollView).first;
    await tester.drag(articleScroll, const Offset(0, -160));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));

    expect(capturedRef.read(duoOuterImmersiveChromeHiddenProvider), isTrue);
    final handleFinder = find.byKey(const ValueKey('duo_outer_edge_reveal_handle'));
    expect(handleFinder, findsOneWidget);

    // 4. Scrolling back UP does NOT auto-reveal chrome (pure scroll-hide + tap-reveal).
    await tester.drag(articleScroll, const Offset(0, 120));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(capturedRef.read(duoOuterImmersiveChromeHiddenProvider), isTrue);

    // 5. Tapping the subtle edge reveal handle brings chrome back.
    await tester.tap(handleFinder);
    await tester.pump();
    expect(capturedRef.read(duoOuterImmersiveChromeHiddenProvider), isFalse);
    expect(handleFinder, findsNothing);

    // 6. Tapping article body toggles chrome hidden and back visible.
    final paraFinder = find.byWidgetPredicate(
      (w) => w is RichText && w.text.toPlainText().contains('第 1 段正文'),
    );
    await tester.tap(paraFinder.first);
    await tester.pump();
    expect(capturedRef.read(duoOuterImmersiveChromeHiddenProvider), isTrue);

    await tester.tap(paraFinder.first);
    await tester.pump();
    expect(capturedRef.read(duoOuterImmersiveChromeHiddenProvider), isFalse);

    // 7. Switching to in-pane Inspector (AI / Notebook) stays full width with 78pt top bar clearance.
    capturedRef.read(rightInspectorTabProvider.notifier).state = 'ai';
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    final inspectorSheetRect = tester.getRect(sheetFinder);
    expect(inspectorSheetRect.width, greaterThanOrEqualTo(450.0));
    final inspectorHeaderPadding = tester.widget<Padding>(
      find.ancestor(
        of: find.byKey(const ValueKey('inspector_segmented_tab_bar')),
        matching: find.byWidgetPredicate(
          (w) =>
              w is Padding &&
              w.padding is EdgeInsets &&
              (w.padding as EdgeInsets).right == 78.0,
        ),
      ).first,
    );
    expect((inspectorHeaderPadding.padding as EdgeInsets).right, equals(78.0));
  });
}
