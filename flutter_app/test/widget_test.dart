import 'dart:io';
import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:readerq/main.dart';
import 'package:readerq/models/reader_models.dart';
import 'package:readerq/services/ios_duo_shell_service.dart';
import 'package:readerq/state/app_providers.dart';
import 'package:readerq/theme/reader_theme.dart';
import 'package:readerq/ui/common/masterpiece_glass.dart';
import 'package:readerq/ui/common/native_latex_math.dart';
import 'package:readerq/ui/reader/native_reading_pane.dart';
import 'package:readerq/ui/settings/ai_model_combobox.dart';
import 'package:readerq_ffi/readerq_ffi.dart';

void main() {
  test('All 4 ReaderQ palettes maintain high contrast (no white-on-white)', () {
    for (final id in ['light', 'dark', 'sepia', 'zen']) {
      final p = ReaderPalette.of(id);
      expect(p.accent, isNot(equals(p.onAccent)));
      expect(p.background, isNot(equals(p.textPrimary)));
      expect(p.glassFill(0.82).a, closeTo(0.82, 0.01));
    }
    expect(
      MasterpieceGalleryCatalog.dailyArtwork(DateTime(2026, 11, 30)).id,
      equals('vermeer_pearl'),
    );
    expect(MasterpieceGalleryCatalog.builtInArtworks.length, equals(8));
    expect(
      AppSettings.fromJson({'home_unfolded_columns': 6}).homeUnfoldedColumns,
      equals(6),
    );
    expect(
      AppSettings.fromJson({'home_unfolded_columns': 9}).homeUnfoldedColumns,
      equals(6),
    );
  });

  test('Rust FFI Core initializes SQLite WAL + FTS5 and executes queries',
      () async {
    final tmpDir = await Directory.systemTemp.createTemp('readerq_ffi_test');
    final dbPath = '${tmpDir.path}/ffi_test.db';
    final initInfo = await ReaderQCoreBridge.instance.init(dbPath);
    expect(initInfo['db_path'], equals(dbPath));

    final statsRaw = await ReaderQCoreBridge.instance.call('get_library_stats')
        as Map<String, dynamic>;
    final stats = LibraryStats.fromJson(statsRaw);
    expect(stats.totalDocuments, equals(0));

    final cachedModels = await ReaderQCoreBridge.instance.call(
      'get_cached_ai_models',
      {'base_url': 'https://tokenwell.net/v1'},
    ) as Map<String, dynamic>;
    expect(cachedModels['endpoint'], equals('https://tokenwell.net/v1/models'));
    expect(cachedModels['models'], isA<List>());
  });

  test('AiModelCatalogHelper filters non-chat models and groups model families',
      () {
    expect(AiModelCatalogHelper.isNonChatModel('text-embedding-3-large'), isTrue);
    expect(AiModelCatalogHelper.isNonChatModel('whisper-large-v3'), isTrue);
    expect(AiModelCatalogHelper.isNonChatModel('dall-e-3'), isTrue);
    expect(AiModelCatalogHelper.isNonChatModel('deepseek-v4-flash'), isFalse);
    expect(AiModelCatalogHelper.isNonChatModel('claude-3-7-sonnet'), isFalse);
    expect(AiModelCatalogHelper.isNonChatModel('o3-mini'), isFalse);

    expect(
      AiModelCatalogHelper.classifySeries(
        const AiDiscoveredModel(id: 'deepseek-v4-flash'),
      ),
      equals('DeepSeek 系列'),
    );
    expect(
      AiModelCatalogHelper.classifySeries(
        const AiDiscoveredModel(id: 'o3-mini'),
      ),
      equals('OpenAI / GPT 系列'),
    );
    expect(
      AiModelCatalogHelper.classifySeries(
        const AiDiscoveredModel(id: 'claude-sonnet-4-20250514'),
      ),
      equals('Anthropic / Claude 系列'),
    );
    expect(
      AiModelCatalogHelper.matchesQuery(
        const AiDiscoveredModel(
          id: 'deepseek-v4-flash',
          ownedBy: 'deepseek',
        ),
        'deepseek flash',
      ),
      isTrue,
    );
  });

  testWidgets(
      'AdaptiveWorkspaceShell & NativeLatexMath render across Phone, Foldable Hinge, and Desktop/iPad',
      (WidgetTester tester) async {
    List<Override> buildTestOverrides({
      DuoShellState duoShell = const DuoShellState(),
    }) =>
        [
          coreBootstrapProvider.overrideWith((ref) async => {'ok': true}),
          libraryStatsProvider.overrideWith((ref) async => const LibraryStats(
                totalDocuments: 108420,
                totalHighlights: 112650,
                totalTags: 1226,
              )),
          tagStatsProvider.overrideWith((ref) async => const [
                TagStat(
                  key: 'ai',
                  name: 'AI',
                  documentCount: 420,
                  highlightCount: 980,
                  totalCount: 1400,
                ),
              ]),
          duoShellStateProvider.overrideWithValue(duoShell),
        ];

    // 1. Compact Phone (iPhone / OPPO ColorOS 390x844) -> 5-tab capsule bottom bar
    await tester.pumpWidget(
      ProviderScope(
        overrides: buildTestOverrides(),
        child: const MediaQuery(
          data: MediaQueryData(size: Size(390, 844)),
          child: ReaderQApp(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('首页'), findsWidgets);
    expect(find.text('文库'), findsWidgets);
    expect(find.text('禅读'), findsWidgets);

    // 2. Foldable Dual-Screen Hinge (Surface Duo / Find N 840x900 with center hinge)
    await tester.pumpWidget(
      ProviderScope(
        overrides: buildTestOverrides(),
        child: const MediaQuery(
          data: MediaQueryData(
            size: Size(840, 900),
            displayFeatures: [
              DisplayFeature(
                bounds: Rect.fromLTWH(414, 0, 12, 900),
                type: DisplayFeatureType.hinge,
                state: DisplayFeatureState.postureFlat,
              ),
            ],
          ),
          child: ReaderQApp(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Q'), findsOneWidget);

    // 3. Wide Desktop / iPad Pro (1360x900) + NativeLatexMath formula rendering
    await tester.pumpWidget(
      ProviderScope(
        overrides: buildTestOverrides(),
        child: MediaQuery(
          data: const MediaQueryData(size: Size(1360, 900)),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Column(
              children: [
                Expanded(child: const ReaderQApp()),
                Math.tex(r'\frac{\alpha + \beta}{\sqrt{x^2 + 1}} = \sum_{i=1}^{n} w_i'),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Q'), findsOneWidget);
    expect(find.text('∑'), findsOneWidget);

    // 4. iPhone duo Outer Cover Screen (466x678, trailing Liquid Glass Vertical Bar):
    //    Suppresses bottom capsule bar & left rail so right system vertical bar owns 100% of navigation!
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('duo_outer'),
        overrides: buildTestOverrides(
          duoShell: const DuoShellState(
            isVerticalBarActive: true,
            verticalBarEdge: 'trailing',
            isUnfolded: false,
            sceneWidth: 466,
            sceneHeight: 678,
          ),
        ),
        child: const MediaQuery(
          data: MediaQueryData(
            size: Size(466, 678),
            padding: EdgeInsets.only(right: 74, bottom: 16),
          ),
          child: ReaderQApp(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Q'), findsNothing);
    expect(find.text('禅读'), findsNothing);

    // 5. iPhone duo Unfolded Inner Book Screen (951x669, trailing Liquid Glass Vertical Bar):
    //    Book two-page split without duplicate left rail!
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('duo_inner'),
        overrides: buildTestOverrides(
          duoShell: const DuoShellState(
            isVerticalBarActive: true,
            verticalBarEdge: 'trailing',
            isUnfolded: true,
            sceneWidth: 951,
            sceneHeight: 669,
          ),
        ),
        child: const MediaQuery(
          data: MediaQueryData(
            size: Size(951, 669),
            padding: EdgeInsets.only(right: 74, bottom: 12),
          ),
          child: ReaderQApp(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Q'), findsNothing);
  });

  testWidgets(
      'HomeFeedView & DocumentListPane omit messy summary excerpts while rendering 3-line titles cleanly',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1360, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final sampleDocs = List<DocumentMeta>.generate(
      10,
      (i) => DocumentMeta(
        id: 'doc_$i',
        sourceUrl: 'https://www.404media.co/article-$i',
        title:
            '第${i + 1}篇深度长标题测试：资深工程师为何也会用错 AI——从软件流水线转向设计与验证的完整中文导读',
        author: 'Owen Zanzal',
        category: 'article',
        location: 'new',
        wordCount: 3200,
        readingTime: '4 mins',
        summary:
            'Wisereads 第168期独立中文阅读评论。原文: https://www.404media.co/manifestos-fear-and-loathing-$i',
        notes: '截断备注噪声文本_$i',
        readingProgress: i == 0 ? 0.35 : 0.0,
        lastActivityAt: '2026-12-01T00:00:00Z',
        highlightsCount: i == 0 ? 2 : 0,
        hasBody: true,
        hasBlog: false,
        hasSubtitles: false,
        tags: const ['AI架构'],
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreBootstrapProvider.overrideWith((ref) async => {'ok': true}),
          libraryStatsProvider.overrideWith((ref) async => const LibraryStats(
                totalDocuments: 6,
                totalHighlights: 2,
                totalTags: 1,
              )),
          tagStatsProvider.overrideWith((ref) async => const []),
          documentListProvider.overrideWith(
            (ref) => _SeededDocumentListNotifier(ref, sampleDocs),
          ),
        ],
        child: const MediaQuery(
          data: MediaQueryData(size: Size(1360, 900)),
          child: ReaderQApp(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    // Both 今日精选 Hero cards and 探索馆藏 Grid cards render titles without messy summary URLs
    expect(find.text('今日精选'), findsOneWidget);
    expect(find.byType(HorizontalEdgeFadeMask), findsWidgets);
    expect(find.byType(ShaderMask), findsWidgets);
    expect(find.text('探索馆藏'), findsOneWidget);
    expect(find.textContaining('第1篇深度长标题测试'), findsOneWidget);
    expect(find.textContaining('第7篇深度长标题测试'), findsOneWidget);
    expect(find.textContaining('https://www.404media.co/manifestos'), findsNothing);
    expect(find.textContaining('Wisereads 第168期独立中文阅读评论'), findsNothing);
    expect(find.textContaining('截断备注噪声文本'), findsNothing);

    // Switch to 文库 tab and verify _FullDocumentCard also omits messy summary excerpts
    await tester.tap(find.text('文库').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.textContaining('第1篇深度长标题测试'), findsWidgets);
    expect(find.textContaining('https://www.404media.co/manifestos'), findsNothing);
    expect(find.textContaining('Wisereads 第168期独立中文阅读评论'), findsNothing);
  });

  test(
      'DocumentHighlightAnchorMap heals drifted offsets without bleeding into preceding heading and matches OSS images',
      () {
    const headingText = '三、效率涨了十倍，岗位是多还是少？再看需求';
    const paraText =
        '电视降价，已有电视的人大多不会因此买二十台。反过来，如果定制软件足够便宜，一家机构可能会把过去舍不得做的对账、巡检和内部工具都做出来。价格下降会带来多少新增购买，就是采访里说的需求弹性。';
    const plain = '$headingText\n$paraText';
    const hStart = 0;
    const hEnd = headingText.length;
    const pStart = hEnd + 1;
    const pEnd = pStart + paraText.length;

    const headingBlock = ArticleBlockModel(
      kind: 'heading',
      level: 3,
      text: headingText,
      charStart: hStart,
      charEnd: hEnd,
    );
    const paraBlock = ArticleBlockModel(
      kind: 'paragraph',
      text: paraText,
      charStart: pStart,
      charEnd: pEnd,
    );
    const imgBlock = ArticleBlockModel(
      kind: 'image',
      src: 'https://turingpost.com/original-demand.png',
      alt: '同样的效率提升，需求扩张得快慢不同，岗位总量就可能走向不同方向。',
      charStart: pEnd,
      charEnd: pEnd,
    );

    final doc = DocumentFull(
      meta: const DocumentMeta(
        id: 'doc_anchor_test',
        title: '测试文章',
        category: 'article',
        location: 'new',
        wordCount: 500,
        readingProgress: 0,
        lastActivityAt: '2026-12-01T00:00:00Z',
        highlightsCount: 2,
        hasBody: true,
        hasBlog: false,
        hasSubtitles: false,
        tags: [],
      ),
      plainText: plain,
      blocks: const [headingBlock, paraBlock, imgBlock],
      blogBlocks: const [],
      highlights: const [
        HighlightItem(
          id: 'hl_text_drifted',
          documentId: 'doc_anchor_test',
          text: paraText,
          note: '需求的弹性',
          color: 'yellow',
          locationStart: pStart - 5,
          locationEnd: pEnd - 5,
          createdAt: '2026-12-01T00:00:00Z',
          tags: [],
        ),
        HighlightItem(
          id: 'hl_oss_img',
          documentId: 'doc_anchor_test',
          text:
              '![同样的效率提升，需求扩张得快慢不同，岗位总量就可能走向不同方向。](https://bucket.oss-cn-shanghai.aliyuncs.com/highlights/123.png)',
          note: '',
          color: 'blue',
          locationStart: pEnd + 4,
          locationEnd: pEnd + 5,
          createdAt: '2026-12-01T00:00:01Z',
          tags: [],
        ),
      ],
    );

    final anchorMap = DocumentHighlightAnchorMap.resolve(doc);
    // Preceding heading ("？再看需求") must have ZERO overlap!
    expect(anchorMap.rangesOverlappingBlock(headingBlock), isEmpty);
    // Paragraph must match exact `[pStart, pEnd)` through the final period `。`!
    final paraHits = anchorMap.rangesOverlappingBlock(paraBlock);
    expect(paraHits.length, equals(1));
    expect(paraHits.first.start, equals(pStart));
    expect(paraHits.first.end, equals(pEnd));
    // OSS-rewritten standalone image highlight matches image block index 2 cleanly!
    expect(
      anchorMap.highlightForImageBlock(2, imgBlock, doc.highlights)?.id,
      equals('hl_oss_img'),
    );
  });
}

class _SeededDocumentListNotifier extends DocumentListNotifier {
  _SeededDocumentListNotifier(super.ref, List<DocumentMeta> seeded) {
    state = DocumentListState(
      items: seeded,
      isLoading: false,
      hasMore: false,
    );
  }

  @override
  Future<void> refresh() async {}
}
