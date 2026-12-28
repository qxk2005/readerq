import 'dart:async';
import 'dart:io';
import 'dart:ui'
    show
        DisplayFeature,
        DisplayFeatureState,
        DisplayFeatureType,
        PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph, Selectable;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:readerq/main.dart';
import 'package:readerq/models/reader_models.dart';
import 'package:readerq/services/ios_duo_shell_service.dart';
import 'package:readerq/services/reader_haptics.dart';
import 'package:readerq/services/tts_audiobook_service.dart';
import 'package:readerq/state/app_providers.dart';
import 'package:readerq/theme/reader_theme.dart';
import 'package:readerq/ui/agent/work_radar_sheet.dart';
import 'package:readerq/ui/common/masterpiece_glass.dart';
import 'package:readerq/ui/common/native_latex_math.dart';
import 'package:readerq/ui/common/native_markdown_view.dart';
import 'package:readerq/ui/common/pane_split_handle.dart';
import 'package:readerq/ui/feeds/rss_feeds_view.dart';
import 'package:readerq/ui/home/home_feed_view.dart';
import 'package:readerq/ui/library/document_list_pane.dart';
import 'package:readerq/ui/reader/article_info_helpers.dart';
import 'package:readerq/ui/reader/duo_article_companion_cover.dart';
import 'package:readerq/ui/reader/inspector_panels.dart';
import 'package:readerq/ui/reader/native_reading_pane.dart';
import 'package:readerq/ui/reader/reading_companion_list.dart';
import 'package:readerq/ui/reader/reading_more_grid_sheet.dart';
import 'package:readerq/ui/settings/ai_model_combobox.dart';
import 'package:readerq/ui/settings/settings_view.dart';
import 'package:readerq/ui/settings/specialized_model_selectors.dart';
import 'package:readerq/ui/video/video_studio_pane.dart';
import 'package:readerq_ffi/readerq_ffi.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

void main() {
  test('All 4 ReaderQ palettes maintain high contrast (no white-on-white)', () {
    for (final id in ['light', 'dark', 'sepia', 'zen']) {
      final p = ReaderPalette.of(id);
      expect(p.accent, isNot(equals(p.onAccent)));
      expect(p.accent, isNot(equals(p.accentSoft)));
      expect(p.accentSoft.a, closeTo(1.0, 0.001));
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

    // Verify real-time state sync endpoint over live Rust async FFI
    final rtRes = await ReaderQCoreBridge.instance
        .invokeStream('sync_realtime_state')
        .result as Map<String, dynamic>;
    expect(rtRes['updated_docs'], equals(0));

    // Verify widget deep-link 0ms stub seeding + NYT Newspaper Widget anti-spam diversity cap
    for (var i = 1; i <= 4; i++) {
      await ReaderQCoreBridge.instance.call('seed_document_stub', {
        'id': 'rss_leiphone_$i',
        'title': '雷峰网测试文章 $i',
        'site_name': '雷峰网',
        'source_url': 'https://leiphone.com/post/$i',
        'location': 'feed',
      });
    }
    await ReaderQCoreBridge.instance.call('seed_document_stub', {
      'id': 'curated_inbox_1',
      'title': '收件箱精选好文 1',
      'site_name': 'substack.com',
      'source_url': 'https://substack.com/p/1',
      'location': 'new',
    });
    await ReaderQCoreBridge.instance.call('seed_document_stub', {
      'id': 'curated_later_2',
      'title': '稍后读深度好文 2',
      'site_name': 'vitalik.eth.limo',
      'source_url': 'https://vitalik.eth.limo/general/2',
      'location': 'later',
    });
    await ReaderQCoreBridge.instance.call('seed_document_stub', {
      'id': 'curated_other_3',
      'title': '独立博客长文 3',
      'site_name': 'turingpost.com',
      'source_url': 'https://turingpost.com/p/3',
      'location': 'new',
    });
    await ReaderQCoreBridge.instance.call('seed_document_stub', {
      'id': 'curated_other_4',
      'title': '工程架构评述 4',
      'site_name': '404media.co',
      'source_url': 'https://404media.co/p/4',
      'location': 'later',
    });

    final widgetBriefing = await ReaderQCoreBridge.instance
        .call('get_widget_briefing') as Map<String, dynamic>;
    expect(widgetBriefing['theme'], equals('light'));
    expect(widgetBriefing['reading_items'], isA<List>());
    final latestItems = (widgetBriefing['latest_items'] as List)
        .cast<Map<String, dynamic>>();
    expect(latestItems, isNotEmpty);
    // Curated `new` / `later` articles rank ahead of RSS `feed`, and `雷峰网` is capped at <= 2 slots!
    final firstFourSites =
        latestItems.take(4).map((e) => e['site_name']).toSet();
    expect(firstFourSites.contains('雷峰网'), isFalse);
    final leiphoneCount =
        latestItems.where((e) => e['site_name'] == '雷峰网').length;
    expect(leiphoneCount, lessThanOrEqualTo(2));

    // Verify `create_highlight` + `update_highlight` + `delete_highlight` over `html_z` column & real-time outbox
    final createdHls = await ReaderQCoreBridge.instance.call(
      'create_highlight',
      {
        'document_id': 'curated_inbox_1',
        'text': '小群体中的信任和道德期待，不能直接放大为陌生人社会规则',
        'note': '制度需要每一代重新解释',
        'color': 'yellow',
        'location_start': 10,
        'location_end': 37,
        'tags': ['制度', '政治哲学'],
      },
    ) as List<dynamic>;
    expect(createdHls.length, equals(1));
    final firstHl = HighlightItem.fromJson(createdHls.first as Map<String, dynamic>);
    expect(firstHl.note, equals('制度需要每一代重新解释'));
    expect(firstHl.tags, containsAll(['制度', '政治哲学']));

    final updatedHls = await ReaderQCoreBridge.instance.call(
      'update_highlight',
      {
        'id': firstHl.id,
        'note': '更新后的深度批注',
        'color': 'green',
        'tags': ['制度'],
      },
    ) as List<dynamic>;
    expect((updatedHls.first as Map<String, dynamic>)['color'], equals('green'));

    // Verify default Offline Documents settings (`offlineInbox == true`, others `false`) & `get_offline_and_sync_status`
    final settingsRaw = await ReaderQCoreBridge.instance.call('get_settings')
        as Map<String, dynamic>;
    final parsedSettings = AppSettings.fromJson(settingsRaw);
    expect(parsedSettings.offlineInbox, isTrue);
    expect(parsedSettings.offlineLater, isFalse);
    expect(parsedSettings.offlineArchive, isFalse);
    expect(parsedSettings.offlineFeed, isFalse);

    final offlineStatus = await ReaderQCoreBridge.instance
        .call('get_offline_and_sync_status') as Map<String, dynamic>;
    expect(offlineStatus['local_total_docs'], equals(8));
    expect(offlineStatus['local_highlights'], equals(1));
    expect((offlineStatus['outbox_pending'] as num).toInt(), greaterThanOrEqualTo(1));
    final buckets = offlineStatus['buckets'] as Map<String, dynamic>;
    expect((buckets['inbox'] as Map)['total_meta'], equals(2));
    expect((buckets['later'] as Map)['total_meta'], equals(2));
    expect((buckets['feed'] as Map)['total_meta'], equals(4));

    final clearedRes = await ReaderQCoreBridge.instance.call(
      'clear_bucket_offline_bodies',
      {'bucket': 'later'},
    ) as Map<String, dynamic>;
    expect(clearedRes['cleared'], equals(0));

    // Verify Global Recently-Highlighted Sorting + Pure Curated vs RSS Isolation:
    // 1) Unhighlighted RSS `feed` items do NOT pollute `location: 'all'`, and `curated_inbox_1` (highlighted) is #1
    var allCurated = (await ReaderQCoreBridge.instance.call('query_documents', {
      'location': 'all',
      'prioritize_inbox': true,
      'limit': 20,
    }) as List)
        .cast<Map<String, dynamic>>();
    expect(allCurated.length, equals(4));
    expect(allCurated.first['id'], equals('curated_inbox_1'));
    expect(allCurated.any((d) => (d['id'] as String).startsWith('rss_')), isFalse);

    // 2) Highlighting a `later` article (`curated_later_2`) floats it to #1 ahead of unread `new` Inbox items!
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await ReaderQCoreBridge.instance.call('create_highlight', {
      'document_id': 'curated_later_2',
      'text': 'Vitalik 数字极简主义实验精要',
      'note': '稍后读划线应立即排到全局最前',
      'color': 'blue',
    });
    allCurated = (await ReaderQCoreBridge.instance.call('query_documents', {
      'location': 'all',
      'prioritize_inbox': true,
      'limit': 20,
    }) as List)
        .cast<Map<String, dynamic>>();
    expect(allCurated.first['id'], equals('curated_later_2'));

    final wbAfterLaterHl = await ReaderQCoreBridge.instance
        .call('get_widget_briefing') as Map<String, dynamic>;
    final wbReading =
        (wbAfterLaterHl['reading_items'] as List).cast<Map<String, dynamic>>();
    expect(wbReading.first['id'], equals('curated_later_2'));

    // 3) Highlighting an RSS `feed` article (`rss_leiphone_3`) automatically surfaces it at #1 in both `all` and `feed`!
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await ReaderQCoreBridge.instance.call('create_highlight', {
      'document_id': 'rss_leiphone_3',
      'text': 'RSS 深度好文划线摘录',
      'note': '划过线的 RSS 自动浮现到馆藏首位',
      'color': 'yellow',
    });
    allCurated = (await ReaderQCoreBridge.instance.call('query_documents', {
      'location': 'all',
      'prioritize_inbox': true,
      'limit': 20,
    }) as List)
        .cast<Map<String, dynamic>>();
    expect(allCurated.length, equals(5));
    expect(allCurated.first['id'], equals('rss_leiphone_3'));

    final feedList = (await ReaderQCoreBridge.instance.call('query_documents', {
      'location': 'feed',
      'limit': 20,
    }) as List)
        .cast<Map<String, dynamic>>();
    expect(feedList.length, equals(4));
    expect(feedList.first['id'], equals('rss_leiphone_3'));

    // 4) Updating an older highlight (`curated_inbox_1`) promotes that article back to #1; archiving removes it from active list!
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await ReaderQCoreBridge.instance.call('update_highlight', {
      'id': firstHl.id,
      'note': '二次补充批注后重回榜首',
      'color': 'purple',
      'tags': ['制度'],
    });
    allCurated = (await ReaderQCoreBridge.instance.call('query_documents', {
      'location': 'all',
      'prioritize_inbox': true,
      'limit': 20,
    }) as List)
        .cast<Map<String, dynamic>>();
    expect(allCurated.first['id'], equals('curated_inbox_1'));

    await ReaderQCoreBridge.instance.call('move_documents', {
      'ids': ['curated_inbox_1'],
      'location': 'archive',
    });
    allCurated = (await ReaderQCoreBridge.instance.call('query_documents', {
      'location': 'all',
      'prioritize_inbox': true,
      'limit': 20,
    }) as List)
        .cast<Map<String, dynamic>>();
    expect(allCurated.any((d) => d['id'] == 'curated_inbox_1'), isFalse);

    // 5) Deterministic OSS `-src<fnv1a32>-` captionless image highlight anchor matching
    const rawImgSrc = 'https://mmbiz.qpic.cn/mmbiz_png/demo_chart_01/640?wx_fmt=png';
    final fpHex = DocumentHighlightAnchorMap.fnv1a32Hex(rawImgSrc);
    final ossImgUrl =
        'https://mybucket.oss-cn-hangzhou.aliyuncs.com/readerq/images/doc1/170000-src$fpHex-a1b2.png';
    final mockDoc = DocumentFull(
      meta: DocumentMeta.fromJson({
        'id': 'img_doc_1',
        'title': '图片摘录实时高亮测试',
        'category': 'article',
        'location': 'new',
        'word_count': 100,
        'reading_progress': 0.1,
        'last_activity_at': '2026-12-02T01:00:00.000Z',
        'highlights_count': 1,
        'has_body': true,
        'has_blog': false,
        'has_subtitles': false,
        'tags': const <String>[],
      }),
      plainText: '第一段导语',
      blocks: const [
        ArticleBlockModel(
          kind: 'paragraph',
          text: '第一段导语',
          charStart: 0,
          charEnd: 5,
        ),
        ArticleBlockModel(
          kind: 'image',
          src: rawImgSrc,
          alt: '',
          charStart: 5,
          charEnd: 5,
        ),
      ],
      blogBlocks: const [],
      highlights: [
        HighlightItem(
          id: 'hl_img_1',
          documentId: 'img_doc_1',
          text: '![]($ossImgUrl)',
          note: '图表核心结论',
          color: 'blue',
          createdAt: '2026-12-02T01:00:00.000Z',
          tags: const [],
        ),
      ],
    );
    final resolvedMap = DocumentHighlightAnchorMap.resolve(mockDoc);
    expect(resolvedMap.imageBlockHighlights[1]?.id, equals('hl_img_1'));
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
    expect(find.byKey(const ValueKey('sidebar_brand_logo_btn')), findsOneWidget);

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
    expect(find.byKey(const ValueKey('sidebar_brand_logo_btn')), findsOneWidget);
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

    // Switch to 文库 tab and verify Official Reader unified row strips raw URLs/notes
    // while rendering cleaned summary prose, author, remaining reading time, and grey tag pills
    await tester.tap(find.text('文库').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.textContaining('第1篇深度长标题测试'), findsWidgets);
    expect(find.textContaining('https://www.404media.co/manifestos'), findsNothing);
    expect(find.textContaining('截断备注噪声文本'), findsNothing);
    expect(find.textContaining('Wisereads 第168期独立中文阅读评论'), findsWidgets);
    expect(find.textContaining('Owen Zanzal'), findsWidgets);
    expect(find.textContaining('3min left'), findsOneWidget);
    expect(find.text('AI架构'), findsWidgets);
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

  testWidgets(
      'Unfolded Archive exits to left 标准列表 + right transparent frosted-glass 请选择下一篇您喜爱的文章 with 1-tap Undo, while Folded Archive exits to 探索',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(951, 669);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const doc1 = DocumentMeta(
      id: 'duo_triage_1',
      title: '十人公司与智能体群：读懂 Spawn 的组织实验',
      author: '小牛',
      category: 'article',
      location: 'new',
      wordCount: 1500,
      readingTime: '2 mins',
      readingProgress: 0.66,
      lastActivityAt: '2026-12-01T01:00:00Z',
      highlightsCount: 1,
      hasBody: true,
      hasBlog: false,
      hasSubtitles: false,
      tags: ['AI原生组织'],
    );
    const doc2 = DocumentMeta(
      id: 'duo_triage_2',
      title: '第二篇待读深度好文：文明为什么需要一代代重新解释',
      author: 'Joseph Heath',
      category: 'article',
      location: 'new',
      wordCount: 2400,
      readingTime: '4 mins',
      readingProgress: 0.0,
      lastActivityAt: '2026-12-01T00:30:00Z',
      highlightsCount: 0,
      hasBody: true,
      hasBlog: false,
      hasSubtitles: false,
      tags: [],
    );

    final fullDoc1 = DocumentFull(
      meta: doc1,
      plainText: '一家公司的 AI 支出越高，就越先进吗？',
      blocks: const [
        ArticleBlockModel(
          kind: 'paragraph',
          text: '一家公司的 AI 支出越高，就越先进吗？',
          charStart: 0,
          charEnd: 20,
        ),
      ],
      blogBlocks: const [],
      highlights: const [],
    );

    late WidgetRef capturedRef;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreBootstrapProvider.overrideWith((ref) async => {'ok': true}),
          libraryStatsProvider.overrideWith((ref) async => const LibraryStats(
                totalDocuments: 2,
                totalHighlights: 1,
                totalTags: 1,
              )),
          tagStatsProvider.overrideWith((ref) async => const []),
          duoShellStateProvider.overrideWith(
            (ref) => const DuoShellState(
              isVerticalBarActive: true,
              verticalBarEdge: 'trailing',
              isUnfolded: true,
              sceneWidth: 951,
              sceneHeight: 669,
            ),
          ),
          documentListProvider.overrideWith(
            (ref) => _SeededDocumentListNotifier(ref, const [doc1, doc2]),
          ),
          activeDocumentProvider.overrideWith(
            (ref) => _SeededActiveDocumentNotifier(ref, {'duo_triage_1': fullDoc1}),
          ),
        ],
        child: MediaQuery(
          data: const MediaQueryData(
            size: Size(951, 669),
            padding: EdgeInsets.only(right: 74, bottom: 12),
          ),
          child: Consumer(
            builder: (context, ref, _) {
              capturedRef = ref;
              return const ReaderQApp();
            },
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // Open doc1 on unfolded inner screen
    await capturedRef.read(activeDocumentProvider.notifier).selectDocument('duo_triage_1');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('一家公司的 AI 支出越高'), findsOneWidget);

    // 1. Clicking 稍后读 (`later`) updates status in-place WITHOUT exiting the open article
    await triageOpenDocument(
      capturedRef,
      doc: doc1,
      targetLocation: 'later',
      isSplitTwoPaneStage: true,
    );
    await tester.pump();
    expect(capturedRef.read(activeDocumentProvider).selectedId, equals('duo_triage_1'));
    expect(capturedRef.read(activeDocumentProvider).doc?.meta.location, equals('later'));

    // 2. Clicking 归档 (`archive`) on unfolded inner screen while in `home` (`探索待读 / 课题列表`)
    //    preserves `navTab == 'home'` + `HomeReadingCompanionPane` on left (NEVER hijacks to `library`!),
    //    and renders right transparent frosted-glass "请选择下一篇您喜爱的文章" + "撤销归档" capsule!
    await triageOpenDocument(
      capturedRef,
      doc: doc1.copyWith(location: 'later'),
      targetLocation: 'archive',
      isSplitTwoPaneStage: true,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(capturedRef.read(activeDocumentProvider).selectedId, isNull);
    expect(capturedRef.read(workspaceFilterProvider).navTab, equals('home'));
    expect(
      capturedRef.read(homeCompanionRetainedAfterTriageProvider),
      isTrue,
    );
    expect(find.byKey(const ValueKey('home_reading_companion_pane')), findsOneWidget);
    expect(find.text('请选择下一篇您喜爱的文章'), findsOneWidget);
    expect(find.textContaining('撤销归档 · 回到《十人公司与智能体群'), findsOneWidget);
    // Remaining unread doc2 is visible in the left `探索待读` list ready to tap!
    expect(find.textContaining('第二篇待读深度好文'), findsOneWidget);
    // Archived doc1 is immediately removed from the left list
    expect(find.byKey(const ValueKey('home_companion_duo_triage_1')), findsNothing);

    // 3. Tapping 撤销归档 restores doc1 back to `later` and reopens it cleanly in `home`!
    await tester.tap(find.textContaining('撤销归档 · 回到《十人公司与智能体群'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(capturedRef.read(activeDocumentProvider).selectedId, equals('duo_triage_1'));
    expect(capturedRef.read(workspaceFilterProvider).navTab, equals('home'));
    expect(
      capturedRef.read(homeCompanionRetainedAfterTriageProvider),
      isFalse,
    );
    expect(find.text('请选择下一篇您喜爱的文章'), findsNothing);

    // 3b. Archiving while in `library` preserves `library` (`DocumentListPane`)
    capturedRef
        .read(workspaceFilterProvider.notifier)
        .update((s) => s.copyWith(navTab: 'library'));
    await tester.pump();
    await triageOpenDocument(
      capturedRef,
      doc: doc1,
      targetLocation: 'archive',
      isSplitTwoPaneStage: true,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(capturedRef.read(workspaceFilterProvider).navTab, equals('library'));
    expect(
      capturedRef.read(homeCompanionRetainedAfterTriageProvider),
      isFalse,
    );
    expect(find.text('请选择下一篇您喜爱的文章'), findsOneWidget);

    // 4. Clicking 归档 (`archive`) when folded (`isSplitTwoPaneStage: false`) routes to `home` (`探索`)
    await triageOpenDocument(
      capturedRef,
      doc: doc1,
      targetLocation: 'archive',
      isSplitTwoPaneStage: false,
    );
    await tester.pump();
    expect(capturedRef.read(activeDocumentProvider).selectedId, isNull);
    expect(capturedRef.read(workspaceFilterProvider).navTab, equals('home'));
    expect(
      capturedRef.read(homeCompanionRetainedAfterTriageProvider),
      isFalse,
    );
  });

  testWidgets(
      'YouTube Video Article renders 16:9 Cinema Stage + clean transcript body (zero setup clutter) and supports Unfolded Fullscreen & timestamp seek',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(951, 669);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const ytMeta = DocumentMeta(
      id: 'yt_notion_3',
      url: 'https://www.youtube.com/watch?v=Notion3Demo',
      sourceUrl: 'https://www.youtube.com/watch?v=Notion3Demo',
      title: "Notion 3.0 Explained | Top Features & What's Coming Soon!",
      author: 'The Organized Notebook',
      siteName: 'youtube.com',
      category: 'video',
      location: 'new',
      wordCount: 1800,
      readingTime: '8 mins',
      readingProgress: 0.12,
      lastActivityAt: '2026-12-01T04:00:00Z',
      highlightsCount: 0,
      hasBody: true,
      hasBlog: false,
      hasSubtitles: false,
      tags: ['youtube', 'notion'],
    );

    const transcriptLine = '在 02:15 处详细演示了 Notion 3.0 的多智能体数据库工作流与自动化触发器。';
    final fullVideoDoc = DocumentFull(
      meta: ytMeta,
      plainText: transcriptLine,
      blocks: const [
        ArticleBlockModel(
          kind: 'paragraph',
          text: transcriptLine,
          charStart: 0,
          charEnd: transcriptLine.length,
        ),
      ],
      blogBlocks: const [],
      highlights: const [],
    );

    late WidgetRef capturedRef;

    // 1. Unfolded `iPhone duo` Inner Screen (951x669): Left = 视频影院 (16:9) + Right = Full Transcript
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreBootstrapProvider.overrideWith((ref) async => {'ok': true}),
          libraryStatsProvider.overrideWith((ref) async => const LibraryStats(
                totalDocuments: 1,
                totalHighlights: 0,
                totalTags: 2,
              )),
          tagStatsProvider.overrideWith((ref) async => const []),
          duoShellStateProvider.overrideWith(
            (ref) => const DuoShellState(
              isVerticalBarActive: true,
              verticalBarEdge: 'trailing',
              isUnfolded: true,
              sceneWidth: 951,
              sceneHeight: 669,
            ),
          ),
          documentListProvider.overrideWith(
            (ref) => _SeededDocumentListNotifier(ref, const [ytMeta]),
          ),
          activeDocumentProvider.overrideWith(
            (ref) =>
                _SeededActiveDocumentNotifier(ref, {'yt_notion_3': fullVideoDoc}),
          ),
        ],
        child: MediaQuery(
          data: const MediaQueryData(
            size: Size(951, 669),
            padding: EdgeInsets.only(right: 74, bottom: 12),
          ),
          child: Consumer(
            builder: (context, ref, _) {
              capturedRef = ref;
              return const ReaderQApp();
            },
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    await capturedRef
        .read(activeDocumentProvider.notifier)
        .selectDocument('yt_notion_3');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // Left page shows `视频影院` + exactly ONE `VideoCinemaPlayerCard` (no duplicate player on right!)
    expect(find.text('视频影院'), findsOneWidget);
    expect(find.byType(VideoCinemaPlayerCard), findsOneWidget);
    // Right page shows real transcript text WITHOUT old clutter buttons!
    expect(find.textContaining('Notion 3.0 的多智能体数据库工作流'), findsOneWidget);
    expect(find.text('尚未加载视频时间轴字幕'), findsNothing);
    expect(find.text('登录提取字幕凭证'), findsNothing);

    // Tapping `大屏观影` expands to full-bleed inner-screen theater!
    await tester.tap(find.text('大屏观影'));
    await tester.pump();
    expect(capturedRef.read(duoVideoFullscreenProvider), isTrue);
    expect(find.text('退出大屏 · 返回正文伴读'), findsOneWidget);

    // Exit fullscreen back to split companion + transcript view
    await tester.tap(find.text('退出大屏 · 返回正文伴读'));
    await tester.pump();
    expect(capturedRef.read(duoVideoFullscreenProvider), isFalse);
    expect(find.text('视频影院'), findsOneWidget);
    expect(find.textContaining('Notion 3.0 的多智能体数据库工作流'), findsOneWidget);

    // Clean up singleton video session at end of test
    VideoPlayerCoordinator.instance.releaseIfNot(null);
  });

  testWidgets(
      'Review module is replaced by 1st-class RSS Directory Tree workspace across folded & unfolded screens',
      (WidgetTester tester) async {
    const seededTree = RssDirectoryTree(
      totalArticles: 3,
      totalUnread: 2,
      totalSources: 2,
      hasMoreCloudHistory: true,
      groups: [
        RssFeedGroupNode(
          groupKey: 'blog',
          label: '媒体专栏与博客',
          totalCount: 2,
          unreadCount: 1,
          sourceCount: 1,
          feeds: [
            RssFeedSourceNode(
              feedKey: 'feed::blog::雷峰网',
              title: '雷峰网',
              domain: 'leiphone.com',
              groupKey: 'blog',
              totalCount: 2,
              unreadCount: 1,
              latestActivityAt: '2026-12-02T11:00:00Z',
            ),
          ],
        ),
        RssFeedGroupNode(
          groupKey: 'video',
          label: '视频频道订阅',
          totalCount: 1,
          unreadCount: 1,
          sourceCount: 1,
          feeds: [
            RssFeedSourceNode(
              feedKey: 'feed::video::andrej karpathy',
              title: 'Andrej Karpathy',
              domain: 'youtube.com',
              groupKey: 'video',
              totalCount: 1,
              unreadCount: 1,
              latestActivityAt: '2026-12-02T10:00:00Z',
            ),
          ],
        ),
      ],
    );

    const rssDocs = [
      DocumentMeta(
        id: 'rss_doc_1',
        title: 'AI 芯片新架构深度剖析',
        siteName: '雷峰网',
        sourceUrl: 'https://www.leiphone.com/news/1',
        category: 'rss',
        location: 'feed',
        wordCount: 2400,
        readingProgress: 0.0,
        lastActivityAt: '2026-12-02T11:00:00Z',
        highlightsCount: 0,
        hasBody: false,
        hasBlog: false,
        hasSubtitles: false,
        tags: [],
      ),
    ];

    late WidgetRef capturedRef;
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreBootstrapProvider.overrideWith((ref) async => {'ok': true}),
          libraryStatsProvider.overrideWith((ref) async => const LibraryStats(
                totalDocuments: 3,
                totalHighlights: 0,
                totalTags: 0,
              )),
          tagStatsProvider.overrideWith((ref) async => const []),
          rssWorkspaceProvider.overrideWith(
            (ref) => _SeededRssWorkspaceNotifier(ref, seededTree, rssDocs),
          ),
          documentListProvider.overrideWith(
            (ref) => _SeededDocumentListNotifier(ref, const []),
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

    // Bottom navigation bar has `订阅` and NO `回顾`!
    expect(find.text('订阅'), findsOneWidget);
    expect(find.text('回顾'), findsNothing);
    // Home page does NOT have the duplicate `馆藏精选` / `RSS 订阅` pill
    expect(find.text('馆藏精选'), findsNothing);

    // Tap `订阅` tab on folded / compact phone -> opens 2-level RSS Directory Tree!
    await tester.tap(find.text('订阅'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));

    expect(find.text('目录树 2'), findsOneWidget);
    expect(find.textContaining('媒体专栏与博客'), findsOneWidget);
    expect(find.textContaining('视频频道订阅'), findsOneWidget);
    expect(find.text('雷峰网'), findsOneWidget);
    expect(find.text('Andrej Karpathy'), findsOneWidget);

    // Tap `雷峰网` in the Directory Tree -> switches to stream view showing its article!
    await tester.tap(find.text('雷峰网'));
    await tester.pump();
    expect(find.text('AI 芯片新架构深度剖析'), findsOneWidget);

    // Switch to unfolded wide screen (951x669) -> both left RSS Directory Tree and right Stream render simultaneously!
    tester.view.physicalSize = const Size(951 * 3, 669 * 3);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('RSS 订阅目录树'), findsOneWidget);
    expect(find.text('Andrej Karpathy'), findsOneWidget);
    expect(find.text('AI 芯片新架构深度剖析'), findsOneWidget);
    expect(capturedRef.read(workspaceFilterProvider).navTab, equals('feeds'));
  });

  testWidgets(
      '2-Column ReadingMoreGridSheet, 3-tier ReaderHaptics & 1-step-at-a-time < Back stack preserve open reading & settings state',
      (WidgetTester tester) async {
    final recordedHaptics = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') {
        recordedHaptics.add((call.arguments ?? '').toString());
      }
      return null;
    });
    ReaderHaptics.debugForceMobileInTests = true;
    ReaderHaptics.enabled = true;
    addTearDown(() {
      ReaderHaptics.debugForceMobileInTests = false;
      ReaderHaptics.enabled = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    const docMeta = DocumentMeta(
      id: 'duo_step_doc_1',
      title: '折叠屏人机工学与触觉交互设计深读',
      author: 'Design Lab',
      siteName: 'design.example',
      category: 'article',
      location: 'new',
      wordCount: 520,
      readingProgress: 0.25,
      lastActivityAt: '2026-12-02T06:00:00.000Z',
      highlightsCount: 2,
      hasBody: true,
      hasBlog: true,
      hasSubtitles: false,
      tags: ['交互设计'],
    );
    const fullDoc = DocumentFull(
      meta: docMeta,
      plainText: '线性马达的微刻度震动能够为精细选区提供物理棘轮般的反馈。',
      blocks: [
        ArticleBlockModel(
          kind: 'paragraph',
          text: '线性马达的微刻度震动能够为精细选区提供物理棘轮般的反馈。',
          charStart: 0,
          charEnd: 28,
        ),
      ],
      blogMarkdown: '# 深度博客\n\n双列图标面板让高频文章状态触手可及。',
      blogBlocks: [
        ArticleBlockModel(
          kind: 'paragraph',
          text: '双列图标面板让高频文章状态触手可及。',
          charStart: 0,
          charEnd: 18,
        ),
      ],
      highlights: [],
    );

    tester.view.physicalSize = const Size(466 * 3, 678 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    late WidgetRef capturedRef;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreBootstrapProvider.overrideWith((ref) async => {'ok': true}),
          libraryStatsProvider.overrideWith((ref) async => const LibraryStats(
                totalDocuments: 10,
                totalHighlights: 2,
                totalTags: 1,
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
            (ref) => _SeededDocumentListNotifier(ref, const [docMeta]),
          ),
          activeDocumentProvider.overrideWith(
            (ref) => _SeededActiveDocumentNotifier(
              ref,
              {'duo_step_doc_1': fullDoc},
            ),
          ),
        ],
        child: MediaQuery(
          data: const MediaQueryData(
            size: Size(466, 678),
            padding: EdgeInsets.only(right: 74, bottom: 12),
          ),
          child: Consumer(
            builder: (context, ref, _) {
              capturedRef = ref;
              return const ReaderQApp();
            },
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // Open the article on folded iPhone duo outer screen
    await capturedRef
        .read(activeDocumentProvider.notifier)
        .selectDocument('duo_step_doc_1');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(capturedRef.read(activeDocumentProvider).selectedId, 'duo_step_doc_1');

    // Verify MasterpieceStageBackground spans 100% of the screen (`466x678`, including right vertical bar!)
    // and FrostedReadingScrollSheet wraps the reading column!
    expect(find.byType(MasterpieceStageBackground), findsOneWidget);
    final bgSize = tester.getSize(find.byType(MasterpieceStageBackground));
    expect(bgSize.width, closeTo(466.0, 0.5));
    expect(bgSize.height, closeTo(678.0, 0.5));
    expect(find.byType(FrostedReadingScrollSheet), findsOneWidget);

    // 1) Emit `toggle_more_sheet` -> opens 2-column Liquid Glass More Panel with `归档本文` & `移至稍后读` side-by-side at top!
    IosDuoShellService.instance.debugEmitCommand('toggle_more_sheet');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(capturedRef.read(isReadingMoreSheetOpenProvider), isTrue);

    final archiveTileRect =
        tester.getRect(find.byKey(const ValueKey('more_grid_archive')));
    final laterTileRect =
        tester.getRect(find.byKey(const ValueKey('more_grid_later')));
    expect((archiveTileRect.top - laterTileRect.top).abs(), lessThan(1.0));
    expect(archiveTileRect.left, lessThan(laterTileRect.left));
    expect(find.text('归档本文'), findsOneWidget);
    expect(find.text('移至稍后读'), findsOneWidget);
    expect(find.text('文章标签'), findsOneWidget);
    expect(find.text('点选划线'), findsOneWidget);
    expect(find.textContaining('毛玻璃 85%'), findsOneWidget);
    expect(find.byKey(const ValueKey('more_grid_cycle_artwork')), findsOneWidget);

    // Tapping theme swatch inside More sheet triggers selection haptic WITHOUT closing the sheet!
    recordedHaptics.clear();
    await tester.tap(find.byKey(const ValueKey('more_grid_theme_sepia')));
    await tester.pump();
    expect(recordedHaptics, contains('HapticFeedbackType.selectionClick'));
    expect(capturedRef.read(isReadingMoreSheetOpenProvider), isTrue);

    // 2) Pressing `<` (`back`) while More sheet is open closes ONLY the More sheet and keeps the article open!
    IosDuoShellService.instance.debugEmitCommand('back');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(capturedRef.read(isReadingMoreSheetOpenProvider), isFalse);
    expect(capturedRef.read(activeDocumentProvider).selectedId, 'duo_step_doc_1');

    // 3) Multi-layer step-back unwind: `blog` -> `ai` inspector -> `picker` -> step back 1 by 1!
    capturedRef.read(duoReaderViewModeProvider.notifier).state = 'blog';
    capturedRef.read(rightInspectorTabProvider.notifier).state = 'ai';
    capturedRef.read(duoReaderPickerModeProvider.notifier).state = true;
    await tester.pump();

    // 1st `<`: exits picker mode only
    IosDuoShellService.instance.debugEmitCommand('back');
    await tester.pump();
    expect(capturedRef.read(duoReaderPickerModeProvider), isFalse);
    expect(capturedRef.read(rightInspectorTabProvider), 'ai');
    expect(capturedRef.read(duoReaderViewModeProvider), 'blog');
    expect(capturedRef.read(activeDocumentProvider).selectedId, 'duo_step_doc_1');

    // 2nd `<`: closes AI inspector only
    IosDuoShellService.instance.debugEmitCommand('back');
    await tester.pump();
    expect(capturedRef.read(rightInspectorTabProvider), isNull);
    expect(capturedRef.read(duoReaderViewModeProvider), 'blog');
    expect(capturedRef.read(activeDocumentProvider).selectedId, 'duo_step_doc_1');

    // 3rd `<`: steps back from `blog` to `reader` (`原文精读`), still keeping article open!
    IosDuoShellService.instance.debugEmitCommand('back');
    await tester.pump();
    expect(capturedRef.read(duoReaderViewModeProvider), 'reader');
    expect(capturedRef.read(activeDocumentProvider).selectedId, 'duo_step_doc_1');

    // 4) Switch to `settings` while reading -> `<` in Settings restores the open article!
    IosDuoShellService.instance
        .debugEmitCommand('select_tab', {'tab': 'settings'});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(capturedRef.read(workspaceFilterProvider).navTab, 'settings');
    expect(capturedRef.read(activeDocumentProvider).selectedId, isNull);

    IosDuoShellService.instance.debugEmitCommand('back');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(capturedRef.read(activeDocumentProvider).selectedId, 'duo_step_doc_1');

    // 5) Muting `ReaderHaptics.enabled = false` suppresses vibrations cleanly; enabling fires medium/success confirm on archive!
    recordedHaptics.clear();
    ReaderHaptics.enabled = false;
    ReaderHaptics.lightTap();
    expect(recordedHaptics, isEmpty);

    ReaderHaptics.enabled = true;
    IosDuoShellService.instance
        .debugEmitCommand('move_doc', {'location': 'archive'});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(recordedHaptics, contains('HapticFeedbackType.mediumImpact'));
    expect(capturedRef.read(activeDocumentProvider).selectedId, isNull);
  });

  testWidgets(
      'iPhone duo unfolded split: white-line-free GallerySplitStage defaults to wide 36:64 reader, supports drag & double-tap reset, snaps 50:50 when half-folded, and restores wide ratio when flat',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(951, 669);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    expect(const AppSettings().unfoldedReaderSplitRatio, closeTo(0.36, 0.001));
    expect(const AppSettings().unfoldedRssSplitRatio, closeTo(0.34, 0.001));
    expect(
      DuoShellState.fromMap({
        'isVerticalBarActive': true,
        'verticalBarEdge': 'trailing',
        'isUnfolded': true,
        'isHalfFolded': true,
        'hingeStatus': 'partiallyOpen',
        'width': 951.0,
        'height': 669.0,
      }).isHalfFolded,
      isTrue,
    );

    const sampleMeta = DocumentMeta(
      id: 'duo_split_doc_1',
      title: '【Harness 工程中文课程】R11｜初始化代理操作手册',
      author: 'WalkingLab',
      category: 'article',
      location: 'new',
      wordCount: 1600,
      readingProgress: 1.0,
      lastActivityAt: '2026-12-02T10:00:00Z',
      highlightsCount: 1,
      hasBody: true,
      hasBlog: false,
      hasSubtitles: false,
      tags: ['AI智能体工程', 'Harness工程中文课程'],
    );
    const sampleDoc = DocumentFull(
      meta: sampleMeta,
      plainText: '初始化代理操作手册\n准备 AGENTS.md 等根指令，说明仓库用途与工作边界。',
      blocks: [
        ArticleBlockModel(
          kind: 'heading',
          level: 2,
          text: '初始化代理操作手册',
          charStart: 0,
          charEnd: 9,
        ),
        ArticleBlockModel(
          kind: 'paragraph',
          text: '准备 AGENTS.md 等根指令，说明仓库用途与工作边界。',
          charStart: 10,
          charEnd: 40,
        ),
      ],
      blogBlocks: [],
      highlights: [],
    );

    final shellStateProvider = StateProvider<DuoShellState>(
      (ref) => const DuoShellState(
        isVerticalBarActive: true,
        verticalBarEdge: 'trailing',
        isUnfolded: true,
        isHalfFolded: false,
        hingeStatus: 'fullyOpen',
        sceneWidth: 951,
        sceneHeight: 669,
      ),
    );

    late WidgetRef capturedRef;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreBootstrapProvider.overrideWith((ref) async => {'ok': true}),
          duoShellStateProvider.overrideWith(
            (ref) => ref.watch(shellStateProvider),
          ),
          libraryStatsProvider.overrideWith(
            (ref) async => const LibraryStats(
              totalDocuments: 1,
              totalHighlights: 1,
              totalTags: 2,
            ),
          ),
          tagStatsProvider.overrideWith((ref) async => const []),
          documentListProvider.overrideWith(
            (ref) => _SeededDocumentListNotifier(ref, const [sampleMeta]),
          ),
          activeDocumentProvider.overrideWith(
            (ref) => _SeededActiveDocumentNotifier(
              ref,
              {'duo_split_doc_1': sampleDoc},
            ),
          ),
        ],
        child: MediaQuery(
          data: const MediaQueryData(
            size: Size(951, 669),
            padding: EdgeInsets.only(right: 76, bottom: 12),
          ),
          child: Consumer(
            builder: (ctx, ref, _) {
              capturedRef = ref;
              return const ReaderQApp();
            },
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    await capturedRef
        .read(activeDocumentProvider.notifier)
        .selectDocument('duo_split_doc_1');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 1) Flat unfolded (`180°`): GallerySplitStage active, right reading pane is significantly wider than left companion!
    expect(find.byType(GallerySplitStage), findsOneWidget);
    final handleFinder = find.byKey(const ValueKey('duo_reader_split_handle'));
    expect(handleFinder, findsOneWidget);

    final flatCompanionW =
        tester.getSize(find.byType(DuoArticleCompanionPane)).width;
    final flatReaderW = tester
        .getSize(find.byKey(const ValueKey('frosted_reading_scroll_sheet')))
        .width;
    expect(flatCompanionW, closeTo(312.1, 6.0));
    expect(flatReaderW, greaterThan(flatCompanionW + 180.0));

    // 2) Manual horizontal drag widens left companion smoothly (`1:1`), and double-tap resets to golden 36:64!
    await tester.drag(handleFinder, const Offset(90.0, 0.0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    final draggedCompanionW =
        tester.getSize(find.byType(DuoArticleCompanionPane)).width;
    expect(draggedCompanionW, closeTo(flatCompanionW + 90.0, 8.0));

    // Reset via double-tap on the floating capsule
    final capsuleCenter = tester.getCenter(handleFinder);
    await tester.tapAt(capsuleCenter);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(capsuleCenter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final resetCompanionW =
        tester.getSize(find.byType(DuoArticleCompanionPane)).width;
    expect(resetCompanionW, closeTo(flatCompanionW, 4.0));

    // 3) Fold into Half-Folded (`partiallyOpen`) posture -> automatically snaps to physical 50:50 center crease (`475.5pt`)!
    capturedRef.read(shellStateProvider.notifier).state = const DuoShellState(
      isVerticalBarActive: true,
      verticalBarEdge: 'trailing',
      isUnfolded: true,
      isHalfFolded: true,
      hingeStatus: 'partiallyOpen',
      hingeAngleDegrees: 118.0,
      sceneWidth: 951,
      sceneHeight: 669,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));

    final halfFoldHandleCenter = tester.getCenter(handleFinder);
    expect(halfFoldHandleCenter.dx, closeTo(951.0 * 0.5, 2.0));

    // 4) Unfold flat again (`fullyOpen`, 180°) -> automatically restores wide 36:64 content ratio!
    capturedRef.read(shellStateProvider.notifier).state = const DuoShellState(
      isVerticalBarActive: true,
      verticalBarEdge: 'trailing',
      isUnfolded: true,
      isHalfFolded: false,
      hingeStatus: 'fullyOpen',
      hingeAngleDegrees: 180.0,
      sceneWidth: 951,
      sceneHeight: 669,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));

    final restoredCompanionW =
        tester.getSize(find.byType(DuoArticleCompanionPane)).width;
    final restoredReaderW = tester
        .getSize(find.byKey(const ValueKey('frosted_reading_scroll_sheet')))
        .width;
    expect(restoredCompanionW, closeTo(flatCompanionW, 4.0));
    expect(restoredReaderW, greaterThan(restoredCompanionW + 180.0));
  });

  testWidgets(
      'iPhone duo portrait unfolded (669x951): left primary rail & docked RSS directory tree / library list span full height (0..951) and HomeFeedView scrolls unclipped to bottom edge',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(669, 951);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final sampleDocs = List<DocumentMeta>.generate(
      8,
      (i) => DocumentMeta(
        id: 'portrait_doc_$i',
        sourceUrl: 'https://sspai.com/post/$i',
        title: '竖屏展开通底卡片验证文章 $i',
        author: '少数派',
        category: 'rss',
        location: 'feed',
        wordCount: 1500,
        readingProgress: 0.2,
        lastActivityAt: '2026-12-02T12:00:00Z',
        highlightsCount: 1,
        hasBody: true,
        hasBlog: false,
        hasSubtitles: false,
        tags: const ['测试'],
      ),
    );

    const sampleTree = RssDirectoryTree(
      totalArticles: 120,
      totalUnread: 42,
      totalSources: 2,
      hasMoreCloudHistory: false,
      groups: [
        RssFeedGroupNode(
          groupKey: 'blog',
          label: '媒体专栏与博客',
          totalCount: 120,
          unreadCount: 42,
          sourceCount: 2,
          feeds: [
            RssFeedSourceNode(
              feedKey: 'domain::sspai.com',
              title: '少数派',
              domain: 'sspai.com',
              groupKey: 'blog',
              totalCount: 80,
              unreadCount: 30,
              latestActivityAt: '2026-12-02T12:00:00Z',
            ),
            RssFeedSourceNode(
              feedKey: 'domain::ifanr.com',
              title: '爱范儿',
              domain: 'ifanr.com',
              groupKey: 'blog',
              totalCount: 40,
              unreadCount: 12,
              latestActivityAt: '2026-12-02T11:00:00Z',
            ),
          ],
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreBootstrapProvider.overrideWith((ref) async => {'ok': true}),
          // Portrait unfolded (`669x951`): `verticalBarEdge == none`, native bottom bar hidden
          duoShellStateProvider.overrideWith(
            (ref) => const DuoShellState(
              isVerticalBarActive: false,
              verticalBarEdge: 'none',
              isUnfolded: false,
              sceneWidth: 669,
              sceneHeight: 951,
            ),
          ),
          libraryStatsProvider.overrideWith(
            (ref) async => const LibraryStats(
              totalDocuments: 8,
              totalHighlights: 8,
              totalTags: 1,
            ),
          ),
          tagStatsProvider.overrideWith((ref) async => const []),
          documentListProvider.overrideWith(
            (ref) => _SeededDocumentListNotifier(ref, sampleDocs),
          ),
          rssWorkspaceProvider.overrideWith(
            (ref) => _SeededRssWorkspaceNotifier(ref, sampleTree, sampleDocs),
          ),
          activeDocumentProvider.overrideWith(
            (ref) => _SeededActiveDocumentNotifier(
              ref,
              {
                'portrait_doc_0': DocumentFull(
                  meta: sampleDocs.first,
                  plainText: '测试竖屏展开正文第一段内容。',
                  blocks: const [
                    ArticleBlockModel(
                      kind: 'paragraph',
                      text: '测试竖屏展开正文第一段内容。',
                      charStart: 0,
                      charEnd: 14,
                    ),
                  ],
                  blogBlocks: const [],
                  highlights: const [],
                ),
              },
            ),
          ),
        ],
        child: const MediaQuery(
          data: MediaQueryData(
            size: Size(669, 951),
            padding: EdgeInsets.only(top: 50, bottom: 34),
          ),
          child: ReaderQApp(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    // 1) Home (`探索馆藏`) viewport reaches 100% physical bottom (`y == 951.0`, zero SafeArea bottom chop at `917.0`!)
    //    and starts flush right against the full-height `64pt` primary left rail (`x == 64.0`, `top == 0.0`)!
    final homeRect = tester.getRect(find.byType(HomeFeedView));
    expect(homeRect.left, equals(64.0));
    expect(homeRect.top, equals(0.0));
    expect(homeRect.bottom, equals(951.0));
    expect(find.byType(BottomNavigationBar), findsNothing);

    // 2) Switch to `订阅` (`RssFeedsWorkspaceView`) -> dual-pane RSS Directory Tree docks flush at `x == 64.0`
    //    and spans full height (`0.0 .. 951.0`) with zero gap!
    await tester.tap(find.text('订阅').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    final rssRect = tester.getRect(find.byType(RssFeedsWorkspaceView));
    expect(rssRect.left, equals(64.0));
    expect(rssRect.top, equals(0.0));
    expect(rssRect.bottom, equals(951.0));
    expect(find.text('RSS 订阅目录树'), findsOneWidget);

    // 2b) 1-tap collapse button hides RSS directory tree and reveals `目录树` expand capsule in stream header!
    await tester.tap(find.byKey(const ValueKey('collapse_rss_tree_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('RSS 订阅目录树'), findsNothing);
    expect(find.byKey(const ValueKey('expand_rss_tree_btn')), findsOneWidget);

    // Re-expand via `目录树` capsule, then drag left past narrow minimum (`-260px`) to verify gesture snap-collapse!
    await tester.tap(find.byKey(const ValueKey('expand_rss_tree_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('RSS 订阅目录树'), findsOneWidget);

    await tester.drag(
      find.byKey(const ValueKey('rss_directory_split_handle')),
      const Offset(-260.0, 0.0),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('RSS 订阅目录树'), findsNothing);
    expect(find.byKey(const ValueKey('expand_rss_tree_btn')), findsOneWidget);

    // 3) Switch to `文库` (`DocumentListPane`) -> docked list also spans full height (`0.0 .. 951.0`) flush at `x == 64.0`!
    await tester.tap(find.text('文库').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    final libRect = tester.getRect(find.byType(DocumentListPane));
    expect(libRect.left, equals(64.0));
    expect(libRect.top, equals(0.0));
    expect(libRect.bottom, equals(951.0));

    // 4) Open an article in portrait unfolded (`669x951`) -> reading sheet docks flush (`left == 64.0, top == 0.0, bottom == 951.0`)
    //    and top quick-action capsules dodge the top-right `138pt` system clock zone (`right <= 535.0`)!
    await tester.tap(find.textContaining('竖屏展开通底卡片验证文章 0').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    final sheetRect =
        tester.getRect(find.byKey(const ValueKey('frosted_reading_scroll_sheet')));
    expect(sheetRect.left, equals(64.0));
    expect(sheetRect.top, equals(0.0));
    expect(sheetRect.bottom, equals(951.0));

    final moreBtnRect =
        tester.getRect(find.byKey(const ValueKey('mobile_reader_more_btn')));
    expect(moreBtnRect.right, lessThanOrEqualTo(669.0 - 130.0));
  });

  testWidgets(
      'AI Blog isolates original highlights without random bleed, resolves multi-image caption selections, and enriches mixed thumbnails',
      (WidgetTester tester) async {
    const p1 = '人们用“递归自我改进”来指代从 AI 提升人类研究者的生产力（类型 5）。';
    const fig2Alt = '图 2. AI 自我改进的五种类型。';
    const fig3Alt = '图 3. 算力扩展曲线。';
    const p2 = '我们在类型 1 和类型 2 上取得了真正的进展：强大的模型可以训练较小的模型。';
    const plain = '$p1\n\n$p2';
    final p2Start = plain.indexOf(p2);

    final b0 = ArticleBlockModel(
      kind: 'paragraph',
      text: p1,
      charStart: 0,
      charEnd: p1.length,
    );
    final img1 = ArticleBlockModel(
      kind: 'image',
      src: 'https://noahpinion.blog/img/fig2.png',
      alt: fig2Alt,
      charStart: p1.length + 1,
      charEnd: p1.length + 2,
    );
    final img2 = ArticleBlockModel(
      kind: 'image',
      src: 'https://noahpinion.blog/img/fig3.png',
      alt: fig3Alt,
      charStart: p1.length + 2,
      charEnd: p1.length + 3,
    );
    final b3 = ArticleBlockModel(
      kind: 'paragraph',
      text: p2,
      charStart: p2Start,
      charEnd: plain.length,
    );

    const blogPara1 = '这是刚生成的 AI 深度解读博客第一段，绝对不应被原文偏移量误染成黄色高亮。';
    const blogPara2 = '第二段包含值得单独划线的洞察结论：治理闭环优先于单纯堆叠算力。';
    const blogMd = '$blogPara1\n\n$blogPara2';
    final blogB0 = ArticleBlockModel(
      kind: 'paragraph',
      text: blogPara1,
      charStart: 0,
      charEnd: blogPara1.length,
    );
    final blogB1 = ArticleBlockModel(
      kind: 'paragraph',
      text: blogPara2,
      charStart: blogMd.indexOf(blogPara2),
      charEnd: blogMd.length,
    );

    final doc = DocumentFull(
      meta: const DocumentMeta(
        id: 'doc_blog_and_mixed_img',
        title: '智能爆炸在哪里？',
        sourceUrl: 'https://noahpinion.blog/p/singularity',
        category: 'article',
        location: 'new',
        wordCount: 2035,
        readingProgress: 0.2,
        lastActivityAt: '2026-12-03T00:00:00Z',
        highlightsCount: 2,
        hasBody: true,
        hasBlog: true,
        hasSubtitles: false,
        tags: ['translate_readerq'],
      ),
      plainText: plain,
      blogMarkdown: blogMd,
      blocks: [b0, img1, img2, b3],
      blogBlocks: [blogB0, blogB1],
      highlights: [
        // Original article highlight at offset 0..p1.length (previously caused random highlight on blogB0!)
        HighlightItem(
          id: 'hl_orig_caption_mixed',
          documentId: 'doc_blog_and_mixed_img',
          text: '$p1\n$fig2Alt\n$p2',
          note: '',
          color: 'yellow',
          locationStart: 0,
          locationEnd: p1.length,
          createdAt: '2026-12-03T00:01:00Z',
          tags: const ['分类分级'],
        ),
        // AI Blog highlight tagged with `ai_blog`
        const HighlightItem(
          id: 'hl_blog_only',
          documentId: 'doc_blog_and_mixed_img',
          text: '治理闭环优先于单纯堆叠算力。',
          note: 'AI博客核心金句',
          color: 'green',
          createdAt: '2026-12-03T00:02:00Z',
          tags: ['治理', HighlightItem.kAiBlogHighlightTag],
        ),
      ],
    );

    // 1. Original anchor map resolves ONLY `hl_orig_caption_mixed` (never `hl_blog_only`),
    //    while AI Blog anchor map has ZERO ranges on `blogB0` and anchors ONLY `hl_blog_only` on `blogB1`!
    final origAnchors = DocumentHighlightAnchorMap.resolve(doc);
    final blogAnchors = DocumentHighlightAnchorMap.resolveAiBlog(doc);
    expect(blogAnchors.rangesOverlappingBlock(blogB0), isEmpty);
    expect(blogAnchors.rangesOverlappingBlock(blogB1).length, equals(1));
    expect(
      blogAnchors.rangesOverlappingBlock(blogB1).first.hl.id,
      equals('hl_blog_only'),
    );
    expect(
      origAnchors.rangesOverlappingBlock(b0).any((r) => r.hl.id == 'hl_blog_only'),
      isFalse,
    );

    // 2. Drag-selecting text + 2 captioned images + text resolves BOTH interleaved images!
    final selectionHit =
        DocumentHighlightAnchorMap.resolveSelectionAcrossAstBlocks(
      blocks: doc.blocks,
      plainText: doc.plainText,
      snippet: '$p1\n$fig2Alt\n$fig3Alt\n$p2',
    );
    expect(selectionHit.firstBlockIdx, equals(0));
    expect(selectionHit.lastBlockIdx, equals(3));
    expect(selectionHit.interleavedImages.length, equals(2));
    expect(
      selectionHit.interleavedImages.first.src,
      equals('https://noahpinion.blog/img/fig2.png'),
    );

    // 3. Historical mixed highlight (`hl_orig_caption_mixed`) enriches `fig2Alt` into zoomable `![alt](url)` thumbnail!
    final enriched = enrichHighlightMarkdownWithDocumentImages(
      doc.highlights.first,
      doc,
    );
    expect(
      enriched,
      contains('![$fig2Alt](https://noahpinion.blog/img/fig2.png)'),
    );

    // 4. NativeMarkdownView renders single-newline & inline `![alt](url)` as tappable zoom thumbnails
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NativeMarkdownView(
            markdown: enriched,
            palette: ReaderPalette.of('sepia'),
            sourceUrl: doc.meta.sourceUrl,
            maxImageHeight: 160,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(
      find.byKey(
        const ValueKey('md_inline_img_tap_https://noahpinion.blog/img/fig2.png'),
      ),
      findsOneWidget,
    );
  });

  testWidgets(
      'Unfolded RSS split ratio persists across article archive, left/right cards align at bottom:12, and narrow 本文标签 never wraps vertically',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(951, 669);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const rssDoc = DocumentMeta(
      id: 'rss_doc_ratio_test',
      title: 'New Windows 11 Build 27686 Canary Channel',
      author: 'emanueldas',
      siteName: 'itstechbased.com',
      sourceUrl: 'https://itstechbased.com/win11-27686',
      summary: 'Windows 11 Insider Preview Build 27686 在 Canary 频道发布，包含多项沙盒与存储改进。',
      category: 'rss',
      location: 'feed',
      wordCount: 1200,
      readingTime: '3 mins',
      readingProgress: 1.0,
      lastActivityAt: '2026-12-03T01:00:00Z',
      highlightsCount: 0,
      hasBody: true,
      hasBlog: false,
      hasSubtitles: false,
      tags: ['技术'],
    );
    final fullRssDoc = DocumentFull(
      meta: rssDoc,
      plainText: 'Build 27686 核心变化在于运行时交互沙盒。',
      blocks: const [
        ArticleBlockModel(
          kind: 'paragraph',
          text: 'Build 27686 核心变化在于运行时交互沙盒。',
          charStart: 0,
          charEnd: 26,
        ),
      ],
      blogBlocks: const [],
      highlights: const [],
    );

    const rssTree = RssDirectoryTree(
      totalArticles: 10,
      totalUnread: 10,
      totalSources: 1,
      groups: [
        RssFeedGroupNode(
          groupKey: 'blog',
          label: '媒体专栏与博客',
          totalCount: 10,
          unreadCount: 10,
          sourceCount: 1,
          feeds: [
            RssFeedSourceNode(
              feedKey: 'domain:itstechbased.com',
              title: 'Tech Based',
              domain: 'itstechbased.com',
              groupKey: 'blog',
              totalCount: 10,
              unreadCount: 10,
              latestActivityAt: '2026-12-03T01:00:00Z',
            ),
          ],
        ),
      ],
    );

    late WidgetRef capturedRef;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreBootstrapProvider.overrideWith((ref) async => {'ok': true}),
          libraryStatsProvider.overrideWith((ref) async => const LibraryStats(
                totalDocuments: 1,
                totalHighlights: 0,
                totalTags: 1,
              )),
          tagStatsProvider.overrideWith((ref) async => const []),
          duoShellStateProvider.overrideWith(
            (ref) => const DuoShellState(
              isVerticalBarActive: true,
              verticalBarEdge: 'trailing',
              isUnfolded: true,
              isHalfFolded: false,
              sceneWidth: 951,
              sceneHeight: 669,
            ),
          ),
          rssWorkspaceProvider.overrideWith(
            (ref) => _SeededRssWorkspaceNotifier(ref, rssTree, const [rssDoc]),
          ),
          documentListProvider.overrideWith(
            (ref) => _SeededDocumentListNotifier(ref, const [rssDoc]),
          ),
          activeDocumentProvider.overrideWith(
            (ref) => _SeededActiveDocumentNotifier(
              ref,
              {'rss_doc_ratio_test': fullRssDoc},
            ),
          ),
        ],
        child: MediaQuery(
          data: const MediaQueryData(
            size: Size(951, 669),
            padding: EdgeInsets.only(right: 74, bottom: 12),
          ),
          child: Consumer(
            builder: (context, ref, _) {
              capturedRef = ref;
              return const ReaderQApp();
            },
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // Switch to `feeds` (RSS 订阅) and drag RSS directory split handle narrower (~230pt, far narrower than 50:50!)
    capturedRef.read(workspaceFilterProvider.notifier).state =
        const WorkspaceFilter(navTab: 'feeds', location: 'feed');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));

    final rssHandleFinder =
        find.byKey(const ValueKey('rss_directory_split_handle'));
    expect(rssHandleFinder, findsOneWidget);
    await tester.drag(rssHandleFinder, const Offset(-72, 0));
    await tester.pump();
    final narrowedHandleX = tester.getCenter(rssHandleFinder).dx;
    expect(narrowedHandleX, lessThan(260.0));

    // Open the RSS article -> `RssFeedsWorkspaceView` unmounts and `DuoArticleCompanionPane` + `NativeReadingPane` mount
    await capturedRef
        .read(activeDocumentProvider.notifier)
        .selectDocument('rss_doc_ratio_test');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // Verify Left Companion Card & Right Reading Sheet visible glass bottoms align pixel-for-pixel (`bottom == 669 - 12 = 657.0`)!
    final leftGlassBottom = tester
        .getRect(
          find
              .descendant(
                of: find.byKey(
                    const ValueKey('duo_companion_bottom_aligned_card')),
                matching: find.byType(FrostedGlassSurface),
              )
              .first,
        )
        .bottom;
    final rightGlassBottom = tester
        .getRect(
          find
              .descendant(
                of: find.byKey(const ValueKey('frosted_reading_scroll_sheet')),
                matching: find.byType(ClipRRect),
              )
              .first,
        )
        .bottom;
    expect(leftGlassBottom, closeTo(657.0, 0.5));
    expect(rightGlassBottom, closeTo(657.0, 0.5));
    expect(leftGlassBottom, closeTo(rightGlassBottom, 0.5));

    // Drag the reader companion split handle very narrow (-95pt) and verify `本文标签` stays horizontal (height < 28pt)!
    final readerHandleFinder =
        find.byKey(const ValueKey('duo_reader_split_handle'));
    await tester.drag(readerHandleFinder, const Offset(-95, 0));
    await tester.pump();
    final tagHeadingRect = tester.getRect(find.text('本文标签'));
    expect(tagHeadingRect.height, lessThan(28.0));
    expect(tester.takeException(), isNull);

    // Archive the RSS article -> returns to `RssFeedsWorkspaceView` and MUST preserve `narrowedHandleX` (NOT reset to 50:50!)
    await triageOpenDocument(
      capturedRef,
      doc: rssDoc,
      targetLocation: 'archive',
      isSplitTwoPaneStage: true,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(capturedRef.read(activeDocumentProvider).selectedId, isNull);
    expect(capturedRef.read(workspaceFilterProvider).navTab, equals('feeds'));
    final restoredHandleX = tester
        .getCenter(find.byKey(const ValueKey('rss_directory_split_handle')))
        .dx;
    expect(restoredHandleX, closeTo(narrowedHandleX, 2.0));
    expect(restoredHandleX, lessThan(260.0));
  });

  testWidgets(
      'Tapping reader highlight opens Frosted Quick Bottom Sheet for live note/color edit, and 全部高亮 scrolls InspectorPanels directly to target card',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(951, 669);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const targetQuote = '产品经理职业晋升阶梯通常分为两条主要发展路径';
    const bodyText = '导言段落。\n\n$targetQuote，即个人贡献者与管理序列。';
    final p2Start = bodyText.indexOf(targetQuote);

    final highlights = <HighlightItem>[
      for (var i = 1; i <= 24; i++)
        HighlightItem(
          id: 'hl_$i',
          documentId: 'doc_30_hls',
          text: '前置测试划线条目编号 #$i —— 用于撑开划线笔记列表高度以验证精准滚动定位能力。',
          note: '前置批注 $i',
          color: 'yellow',
          createdAt: '2026-12-03T00:00:00Z',
          tags: const [],
        ),
      HighlightItem(
        id: 'hl_25_target',
        documentId: 'doc_30_hls',
        text: targetQuote,
        note: '原始批注',
        color: 'yellow',
        locationStart: p2Start,
        locationEnd: p2Start + targetQuote.length,
        createdAt: '2026-12-03T00:25:00Z',
        tags: const ['职业发展'],
      ),
      for (var i = 26; i <= 30; i++)
        HighlightItem(
          id: 'hl_$i',
          documentId: 'doc_30_hls',
          text: '后续测试划线条目 #$i',
          note: '',
          color: 'blue',
          createdAt: '2026-12-03T00:30:00Z',
          tags: const [],
        ),
    ];

    final fullDoc = DocumentFull(
      meta: DocumentMeta(
        id: 'doc_30_hls',
        title: '产品经理能力模型全解',
        category: 'article',
        location: 'new',
        wordCount: 3000,
        readingProgress: 0.0,
        lastActivityAt: '2026-12-03T01:00:00Z',
        highlightsCount: highlights.length,
        hasBody: true,
        hasBlog: true,
        hasSubtitles: false,
        tags: const [],
      ),
      plainText: bodyText,
      blocks: [
        const ArticleBlockModel(
          kind: 'paragraph',
          text: '导言段落。',
          charStart: 0,
          charEnd: 5,
        ),
        ArticleBlockModel(
          kind: 'paragraph',
          text: '$targetQuote，即个人贡献者与管理序列。',
          charStart: p2Start,
          charEnd: bodyText.length,
        ),
      ],
      blogBlocks: const [],
      highlights: highlights,
    );

    late WidgetRef capturedRef;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreBootstrapProvider.overrideWith((ref) async => {'ok': true}),
          libraryStatsProvider.overrideWith((ref) async => const LibraryStats(
                totalDocuments: 1,
                totalHighlights: 30,
                totalTags: 1,
              )),
          tagStatsProvider.overrideWith((ref) async => const []),
          duoShellStateProvider.overrideWith(
            (ref) => const DuoShellState(
              isVerticalBarActive: true,
              verticalBarEdge: 'trailing',
              isUnfolded: true,
              sceneWidth: 951,
              sceneHeight: 669,
            ),
          ),
          documentListProvider.overrideWith(
            (ref) => _SeededDocumentListNotifier(ref, [fullDoc.meta]),
          ),
          activeDocumentProvider.overrideWith(
            (ref) => _SeededActiveDocumentNotifier(
              ref,
              {'doc_30_hls': fullDoc},
            ),
          ),
        ],
        child: MediaQuery(
          data: const MediaQueryData(
            size: Size(951, 669),
            padding: EdgeInsets.only(right: 74, bottom: 12),
          ),
          child: Consumer(
            builder: (context, ref, _) {
              capturedRef = ref;
              return const ReaderQApp();
            },
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    await capturedRef
        .read(activeDocumentProvider.notifier)
        .selectDocument('doc_30_hls');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // Tap the highlighted text span inside `NativeReadingPane` -> opens `highlight_quick_bottom_sheet` (NOT InspectorPanels yet!)
    final richTextFinder = find.byWidgetPredicate(
      (w) =>
          w is RichText &&
          w.text.toPlainText().contains(targetQuote),
    );
    expect(richTextFinder, findsOneWidget);
    final rect = tester.getRect(richTextFinder);
    await tester.tapAt(Offset(rect.left + 28, rect.top + 10));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(
      find.byKey(const ValueKey('highlight_quick_bottom_sheet')),
      findsOneWidget,
    );
    expect(capturedRef.read(rightInspectorTabProvider), isNull);

    // Change color to green & update note inside the quick bottom sheet
    await tester.tap(find.byKey(const ValueKey('quick_sheet_color_green')));
    await tester.pump();
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('quick_sheet_note_input')),
        matching: find.byType(EditableText),
      ),
      '在半屏抽屉直接修改后的批注',
    );
    await tester.pump();

    // Tap `全部高亮` -> auto-saves note/color, closes sheet, opens `划线笔记`, and scrolls straight to `insp_hl_hl_25_target`!
    await tester.tap(
      find.byKey(const ValueKey('quick_sheet_all_highlights_btn')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump();

    final updatedHl25 = capturedRef
        .read(activeDocumentProvider)
        .doc!
        .highlights
        .firstWhere((h) => h.id == 'hl_25_target');
    expect(updatedHl25.note, equals('在半屏抽屉直接修改后的批注'));
    expect(updatedHl25.color, equals('green'));

    expect(capturedRef.read(rightInspectorTabProvider), equals('notebook'));
    expect(find.byKey(const ValueKey('nb_filter_all')), findsOneWidget);
    expect(find.byKey(const ValueKey('nb_filter_blog')), findsOneWidget);

    // Item #25 (`insp_hl_hl_25_target`) MUST be scrolled into view, while item #1 is scrolled off-screen!
    final card25Finder = find.byKey(const ValueKey('insp_hl_hl_25_target'));
    expect(card25Finder, findsOneWidget);
    final card25Rect = tester.getRect(card25Finder);
    expect(card25Rect.top, greaterThan(40.0));
    expect(card25Rect.top, lessThan(560.0));
    expect(find.byKey(const ValueKey('insp_hl_hl_1')), findsNothing);

    // Flush flash timers cleanly before teardown
    await tester.pump(const Duration(milliseconds: 2600));
  });

  testWidgets(
      'Unfolded iPhone duo 4-block full-width-space (\\u3000) selection opens Frosted Create Sheet and applies 0ms optimistic yellow highlight + AI·2 + list badge',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(951, 669);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const b0 = '别人抄不走、卷不动、可终身增值的核心壁垒，彻底跳出低水平重复的行业内耗。';
    const b1 = '一、绝大多数设计师的致命问题：工作无复利';
    const b2 = '很多设计师看似每天很忙、不停接单、不停落地，实则一直在做「无效重复劳动」。';
    const b3 = '\u3000\u3000\u3000\u3000没有沉淀、没有归档、没有模型、没有标准化。';
    const b4 = '\u3000\u3000\u3000\u3000\u3000\u3000我总结了行业三大无复利陷阱：';
    const b5 = '案例只存美图，不存逻辑';

    final blocks = <ArticleBlockModel>[];
    final plainBuf = StringBuffer();
    void pushBlock(String kind, String text, {int level = 2, bool ordered = false, int listIdx = 1}) {
      if (plainBuf.isNotEmpty) plainBuf.write('\n\n');
      final cs = plainBuf.length;
      plainBuf.write(text);
      final ce = plainBuf.length;
      blocks.add(
        ArticleBlockModel(
          kind: kind,
          level: level,
          text: text,
          ordered: ordered,
          listIndex: listIdx,
          charStart: cs,
          charEnd: ce,
        ),
      );
    }

    pushBlock('paragraph', b0);
    pushBlock('heading', b1, level: 2);
    pushBlock('paragraph', b2);
    pushBlock('paragraph', b3);
    pushBlock('paragraph', b4);
    pushBlock('list_item', b5, ordered: true, listIdx: 1);

    final plainText = plainBuf.toString();

    // 1. Direct unit check on exact `SelectionArea` unseparated concatenation (no `\n`, no `\u3000`!) + `1.` list bullet
    const rawUnseparatedSelection =
        '一、绝大多数设计师的致命问题：工作无复利很多设计师看似每天很忙、不停接单、不停落地，实则一直在做「无效重复劳动」。没有沉淀、没有归档、没有模型、没有标准化。我总结了行业三大无复利陷阱：';
    final resolved4 = DocumentHighlightAnchorMap.resolveSelectionAcrossAstBlocks(
      blocks: blocks,
      plainText: plainText,
      snippet: rawUnseparatedSelection,
    );
    expect(resolved4.firstBlockIdx, equals(1));
    expect(resolved4.lastBlockIdx, equals(4));
    expect(resolved4.start, equals(blocks[1].charStart));
    expect(resolved4.end, equals(blocks[4].charEnd));

    final resolvedWithList =
        DocumentHighlightAnchorMap.resolveSelectionAcrossAstBlocks(
      blocks: blocks,
      plainText: plainText,
      snippet: '${rawUnseparatedSelection}1.案例只存美图，不存逻辑',
    );
    expect(resolvedWithList.firstBlockIdx, equals(1));
    expect(resolvedWithList.lastBlockIdx, equals(5));

    final existingHl = HighlightItem(
      id: 'hl_existing_1',
      documentId: 'woshipm_doc',
      text: b0,
      note: '',
      color: 'yellow',
      locationStart: blocks[0].charStart,
      locationEnd: blocks[0].charEnd,
      createdAt: '2026-12-04T00:10:00Z',
      tags: const [],
    );

    final fullDoc = DocumentFull(
      meta: const DocumentMeta(
        id: 'woshipm_doc',
        title: '家装设计师核心护城河：为什么越做越轻松的设计师都有资产思维',
        author: '设计师阿泽',
        siteName: 'woshipm.com',
        sourceUrl: 'https://www.woshipm.com/pmd/6123456.html',
        category: 'article',
        location: 'new',
        wordCount: 2800,
        readingProgress: 0.25,
        lastActivityAt: '2026-12-04T00:20:00Z',
        highlightsCount: 1,
        hasBody: true,
        hasBlog: true,
        hasSubtitles: false,
        tags: ['技术'],
      ),
      plainText: plainText,
      blocks: blocks,
      blogBlocks: const [],
      highlights: [existingHl],
    );

    late WidgetRef capturedRef;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreBootstrapProvider.overrideWith((ref) async => {'ok': true}),
          libraryStatsProvider.overrideWith((ref) async => const LibraryStats(
                totalDocuments: 1,
                totalHighlights: 1,
                totalTags: 2,
              )),
          tagStatsProvider.overrideWith((ref) async => const [
                TagStat(
                  key: '邱洋有感',
                  name: '邱洋有感',
                  documentCount: 4,
                  highlightCount: 8,
                  totalCount: 12,
                ),
                TagStat(
                  key: '技术',
                  name: '技术',
                  documentCount: 3,
                  highlightCount: 5,
                  totalCount: 8,
                ),
              ]),
          duoShellStateProvider.overrideWith(
            (ref) => const DuoShellState(
              isVerticalBarActive: true,
              verticalBarEdge: 'trailing',
              isUnfolded: true,
              sceneWidth: 951,
              sceneHeight: 669,
            ),
          ),
          documentListProvider.overrideWith(
            (ref) => _SeededDocumentListNotifier(ref, [fullDoc.meta]),
          ),
          activeDocumentProvider.overrideWith(
            (ref) => _SeededActiveDocumentNotifier(
              ref,
              {'woshipm_doc': fullDoc},
            ),
          ),
        ],
        child: MediaQuery(
          data: const MediaQueryData(
            size: Size(951, 669),
            padding: EdgeInsets.only(right: 74, bottom: 12),
          ),
          child: Consumer(
            builder: (context, ref, _) {
              capturedRef = ref;
              return const ReaderQApp();
            },
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // Switch left pane to `标准列表` (`library`) and open `woshipm_doc` (matching Screenshot 1–3!)
    capturedRef.read(workspaceFilterProvider.notifier).state =
        const WorkspaceFilter(navTab: 'library', location: 'all');
    await capturedRef
        .read(activeDocumentProvider.notifier)
        .selectDocument('woshipm_doc');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // Pin `notebook` on this client so the test also exercises 0ms `AI·1` -> `AI·2` badge refresh!
    await capturedRef
        .read(settingsProvider.notifier)
        .togglePinnedReaderAction(
          ReaderTopBarActionIds.notebook,
          isCompactDefault: true,
        );
    await tester.pump();

    expect(find.text('AI·1'), findsOneWidget);
    expect(
      capturedRef.read(documentListProvider).items.single.highlightsCount,
      equals(1),
    );

    // Drag-select across blocks 1..4 in `SelectionArea`!
    final block1Rect = tester.getRect(
      find.byWidgetPredicate(
        (w) => w is RichText && w.text.toPlainText().contains('绝大多数设计师的致命问题'),
      ),
    );
    final block4Rect = tester.getRect(
      find.byWidgetPredicate(
        (w) => w is RichText && w.text.toPlainText().contains('我总结了行业三大无复利陷阱'),
      ),
    );
    final gesture = await tester.startGesture(
      Offset(block1Rect.left + 4, block1Rect.top + 8),
    );
    await tester.pump(const Duration(milliseconds: 550)); // long-press selection start
    await gesture.moveTo(Offset(block4Rect.right - 2, block4Rect.bottom - 4));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('添加批注划线'), findsOneWidget);
    await tester.tap(find.text('添加批注划线'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // Verify the upgraded Frosted Glass Bottom Sheet opens (with clean `\n\n` paragraph breaks!)
    final createSheetFinder =
        find.byKey(const ValueKey('create_highlight_bottom_sheet'));
    expect(createSheetFinder, findsOneWidget);

    // Enter note + add `#邱洋有感` & `#技术` tags
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('create_sheet_note_input')),
        matching: find.byType(EditableText),
      ),
      '复利资产沉淀是破局关键',
    );
    await tester.pump();
    await tester.tap(
      find.descendant(
        of: createSheetFinder,
        matching: find.textContaining('#邱洋有感'),
      ),
    );
    await tester.pump();
    await tester.tap(
      find.descendant(
        of: createSheetFinder,
        matching: find.textContaining('#技术'),
      ),
    );
    await tester.pump();

    // Tap `保存划线` -> on the VERY FIRST FRAME (`tester.pump()` with 0ms duration!), highlight MUST already be active!
    await tester.tap(find.byKey(const ValueKey('create_sheet_save_btn')));
    await tester.pump(); // Frame 1 (0ms, while bottom sheet is still animating out!)

    final updatedDoc = capturedRef.read(activeDocumentProvider).doc!;
    expect(updatedDoc.highlights.length, equals(2));
    final createdHl = updatedDoc.highlights
        .firstWhere((h) => h.id != 'hl_existing_1');
    expect(createdHl.note, equals('复利资产沉淀是破局关键'));
    expect(createdHl.tags, containsAll(<String>['邱洋有感', '技术']));
    // Multi-paragraph breaks preserved cleanly instead of run-on concatenation!
    expect(createdHl.text, contains('\n\n'));
    expect(createdHl.text, contains('没有沉淀、没有归档、没有模型、没有标准化。'));

    // Top bar `AI·2` and left list card `highlightsCount == 2` updated in 0ms!
    expect(find.text('AI·2'), findsOneWidget);
    expect(
      capturedRef.read(documentListProvider).items.single.highlightsCount,
      equals(2),
    );

    // Verify all 4 selected blocks in the reader have painted yellow highlight `backgroundColor` on Frame 1,
    // while leading `\u3000` indentation spaces remain unhighlighted!
    RichText findBlockRichText(String needle) {
      return tester.widget<RichText>(
        find.descendant(
          of: find.byType(NativeReadingPane),
          matching: find.byWidgetPredicate(
            (w) => w is RichText && w.text.toPlainText().contains(needle),
          ),
        ),
      );
    }

    bool hasHighlightedSubstring(InlineSpan root, String target) {
      bool found = false;
      root.visitChildren((span) {
        if (span is TextSpan &&
            (span.text ?? '').contains(target) &&
            span.style?.backgroundColor != null) {
          found = true;
          return false;
        }
        return true;
      });
      return found;
    }

    bool leadingIndentIsUnhighlighted(InlineSpan root) {
      TextSpan? firstLeaf;
      root.visitChildren((span) {
        if (span is TextSpan && (span.text ?? '').isNotEmpty) {
          firstLeaf = span;
          return false;
        }
        return true;
      });
      return firstLeaf != null &&
          firstLeaf!.text!.startsWith('\u3000') &&
          firstLeaf!.style?.backgroundColor == null;
    }

    expect(
      hasHighlightedSubstring(
        findBlockRichText('绝大多数设计师的致命问题').text,
        '绝大多数设计师的致命问题',
      ),
      isTrue,
    );
    expect(
      hasHighlightedSubstring(
        findBlockRichText('无效重复劳动').text,
        '无效重复劳动',
      ),
      isTrue,
    );
    final rt3 = findBlockRichText('没有沉淀、没有归档');
    expect(hasHighlightedSubstring(rt3.text, '没有沉淀、没有归档'), isTrue);
    expect(leadingIndentIsUnhighlighted(rt3.text), isTrue);

    final rt4 = findBlockRichText('我总结了行业三大无复利陷阱');
    expect(hasHighlightedSubstring(rt4.text, '我总结了行业三大无复利陷阱'), isTrue);
    expect(leadingIndentIsUnhighlighted(rt4.text), isTrue);

    // Settle remaining sheet & controller disposal timers cleanly
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets(
      'Neural TTS Smart Narrator sanitizes code/math/URLs, preserves paragraph prosody, hot-swaps voices via Floating Picker, and syncs 原文/AI博客',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(951, 669);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // 1. Unit verify `TtsSmartNarratorSanitizer` keeps natural multi-sentence paragraphs intact while skipping code/math/URLs
    final mixedBlocks = <ArticleBlockModel>[
      const ArticleBlockModel(
        kind: 'heading',
        level: 2,
        text: '一、智能体工程的上下文演化',
        charStart: 0,
        charEnd: 13,
      ),
      const ArticleBlockModel(
        kind: 'paragraph',
        text:
            '第一句阐述核心背景。第二句连接上下文逻辑，保持呼吸韵律！详情参见 [官方文档](https://docs.example.com/agent/v2) 或 https://raw.example.com/dump.json。',
        charStart: 15,
        charEnd: 120,
      ),
      const ArticleBlockModel(
        kind: 'code_block',
        code: 'fn main() { println!("never read code aloud!"); }',
        charStart: 122,
        charEnd: 171,
      ),
      const ArticleBlockModel(
        kind: 'math_block',
        latex: r'\int_0^\infty e^{-x^2} dx',
        charStart: 173,
        charEnd: 198,
      ),
      const ArticleBlockModel(
        kind: 'paragraph',
        text: '总结段落收尾。',
        charStart: 200,
        charEnd: 207,
      ),
    ];

    final narrationQueue =
        TtsSmartNarratorSanitizer.buildNaturalQueue(mixedBlocks);
    // Code block & math block skipped; paragraph 1 kept whole (NOT chopped into 3 robotic fragments!)
    expect(narrationQueue.length, equals(3));
    expect(narrationQueue[0].utterance, equals('一、智能体工程的上下文演化。'));
    expect(narrationQueue[1].blockIdx, equals(1));
    expect(narrationQueue[1].utterance, contains('第一句阐述核心背景。第二句连接上下文逻辑'));
    expect(narrationQueue[1].utterance, contains('官方文档'));
    expect(narrationQueue[1].utterance, isNot(contains('https://')));
    expect(narrationQueue[2].blockIdx, equals(4));

    // 2. End-to-end UI verification on unfolded `iPhone duo`: top `听书` chip -> Floating Mini Bar -> Voice Picker -> AI博客 TTS
    const blogP1 = '这是 AI 深度解读博客的第一自然段，支持超拟人音色朗读与段落同步高亮。';
    final fullDoc = DocumentFull(
      meta: const DocumentMeta(
        id: 'tts_neural_doc',
        title: '超拟人有声阅读体验测试专刊',
        author: 'ReaderQ Audio Lab',
        siteName: 'readerq.ai',
        imageUrl: 'https://images.woshipm.com/2026/12/cover_pencils.jpg',
        category: 'article',
        location: 'new',
        wordCount: 900,
        readingProgress: 0.0,
        lastActivityAt: '2026-12-04T06:00:00Z',
        highlightsCount: 0,
        hasBody: true,
        hasBlog: true,
        hasSubtitles: false,
        tags: [],
      ),
      plainText: '一、智能体工程的上下文演化\n\n总结段落收尾。',
      blocks: mixedBlocks,
      blogMarkdown: blogP1,
      blogBlocks: const [
        ArticleBlockModel(
          kind: 'paragraph',
          text: blogP1,
          charStart: 0,
          charEnd: blogP1.length,
        ),
      ],
      highlights: const [],
    );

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
              isUnfolded: true,
              sceneWidth: 951,
              sceneHeight: 669,
            ),
          ),
          documentListProvider.overrideWith(
            (ref) => _SeededDocumentListNotifier(ref, [fullDoc.meta]),
          ),
          activeDocumentProvider.overrideWith(
            (ref) => _SeededActiveDocumentNotifier(
              ref,
              {'tts_neural_doc': fullDoc},
            ),
          ),
        ],
        child: MediaQuery(
          data: const MediaQueryData(
            size: Size(951, 669),
            padding: EdgeInsets.only(right: 74, bottom: 12),
          ),
          child: Consumer(
            builder: (context, ref, _) {
              capturedRef = ref;
              return const ReaderQApp();
            },
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    await capturedRef
        .read(activeDocumentProvider.notifier)
        .selectDocument('tts_neural_doc');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // Default provider is `edge` (`晓晓`)! Tap top `听书` capsule chip -> activates reader TTS
    expect(find.text('听书'), findsOneWidget);
    await tester.tap(find.text('听书'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));

    final ttsCtrl = capturedRef.read(ttsControllerProvider);
    expect(ttsCtrl.value.isPlaying, isTrue);
    expect(ttsCtrl.value.sourceMode, equals('reader'));
    expect(ttsCtrl.value.activeProvider, equals('edge'));
    expect(ttsCtrl.value.voiceBadgeText, equals('晓晓'));
    expect(
      ttsCtrl.activeCoverUrl,
      equals('https://images.woshipm.com/2026/12/cover_pencils.jpg'),
    );
    expect(ttsCtrl.totalEstimatedSeconds, greaterThan(10.0));

    // Verify Lock Screen continuous timeline scrubber jump (`seekToArticleSecond`) jumps directly to final paragraph!
    await ttsCtrl.seekToArticleSecond(ttsCtrl.totalEstimatedSeconds - 0.5);
    await tester.pump();
    expect(ttsCtrl.value.currentBlockIndex, equals(4));

    // Tap `floating_tts_voice_btn` -> opens Frosted Voice Picker Sheet -> switch to `云希`
    final voiceBtn = find.byKey(const ValueKey('floating_tts_voice_btn'));
    expect(voiceBtn, findsOneWidget);
    await tester.tap(voiceBtn);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(
      find.byKey(const ValueKey('tts_voice_picker_sheet')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('tts_voice_opt_zh-CN-YunxiNeural')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(ttsCtrl.value.activeVoice, equals('zh-CN-YunxiNeural'));
    expect(ttsCtrl.value.voiceBadgeText, equals('云希'));

    // Switch to `AI博客` tab -> top button shows `听书` for blog mode -> tap to read AI Blog!
    await tester.tap(find.text('AI博客'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('听书'), findsOneWidget);
    await tester.tap(find.text('听书'));
    await tester.pump();
    expect(ttsCtrl.value.sourceMode, equals('blog'));
    expect(find.textContaining('AI博客 1 / 1'), findsOneWidget);

    await ttsCtrl.stop();
    await tester.pump(const Duration(milliseconds: 200));
  });

  testWidgets(
      'Agentic RAG inline rqcite provenance pills and TopicResonanceHeaderCard render & dispatch cleanly',
      (tester) async {
    String? tappedCiteUrl;
    int? jumpedBlock;
    final palette = ReaderPalette.of('light');

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                NativeMarkdownView(
                  markdown:
                      '多头注意力显著提升了长程表征能力 [📄1](rqcite://1)。\n\n[🌐库外补充](rqcite://external) 现代推理框架进一步结合了 PagedAttention。',
                  palette: palette,
                  onLinkTap: (url, _) => tappedCiteUrl = url,
                ),
                TopicResonanceHeaderCard(
                  insight: const DocWorkInsightModel(
                    documentId: 'doc_1',
                    profileHash: 'abc123',
                    relevanceScore: 91,
                    matchedTopics: ['可溯源智能体研发'],
                    topSummary: '本文提出的多阶段核验可直接增强你的 RAG 溯源准确率。',
                    actionableTakeaway: '参考第 3 段实现客户端字符偏移复核。',
                    blockAnnotations: [
                      BlockWorkAnnotationModel(
                        blockIndex: 2,
                        topicId: 't1',
                        topicTitle: '可溯源智能体研发',
                        badgeLabel: '架构借鉴',
                        insight: '零向量核验核心细节',
                        quoteSnippet: '原句校验',
                      ),
                    ],
                    updatedAt: '2026-12-06T12:00:00Z',
                  ),
                  palette: palette,
                  onJumpToBlock: (bi) => jumpedBlock = bi,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('📄1'), findsOneWidget);
    expect(find.text('🌐库外补充'), findsOneWidget);
    expect(find.textContaining('关联度 91%'), findsOneWidget);
    // First-class resonance card is expanded by default!
    expect(find.text('📍 第 3 段 · 架构借鉴'), findsOneWidget);

    await tester.tap(find.text('📄1'));
    await tester.pump();
    expect(tappedCiteUrl, equals('rqcite://1'));

    // Clicking anchor directly dispatches jump!
    await tester.tap(find.text('📍 第 3 段 · 架构借鉴'));
    await tester.pump();
    expect(jumpedBlock, equals(2));

    // Can still collapse and re-expand cleanly when tapping header
    await tester.tap(find.textContaining('关联度 91%'));
    await tester.pumpAndSettle();
    expect(find.text('📍 第 3 段 · 架构借鉴'), findsNothing);
    await tester.tap(find.textContaining('关联度 91%'));
    await tester.pumpAndSettle();
    expect(find.text('📍 第 3 段 · 架构借鉴'), findsOneWidget);
  });

  testWidgets(
      'iPhone duo 466x678 outer screen renders WorkTopics Frosted Sheet at full 378pt safe width (zero double-SafeArea) with single-row 3-pill toolbar',
      (tester) async {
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

    late BuildContext hostCtx;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          duoShellStateProvider.overrideWith(
            (ref) => const DuoShellState(
              isVerticalBarActive: true,
              verticalBarEdge: 'trailing',
              isUnfolded: false,
              sceneWidth: 466,
              sceneHeight: 678,
            ),
          ),
        ],
        child: MaterialApp(
          home: Builder(
            builder: (ctx) {
              hostCtx = ctx;
              return const Scaffold(body: SizedBox.expand());
            },
          ),
        ),
      ),
    );
    await tester.pump();

    showWorkTopicsBoardDialog(hostCtx);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    final sheetRect =
        tester.getRect(find.byKey(const ValueKey('work_topics_board_sheet')));
    // Exact bounds: left = 8pt, right = 466 - 80 = 386pt -> width = 378pt (NEVER crushed to 266pt!)
    expect(sheetRect.left, closeTo(8.0, 0.5));
    expect(sheetRect.right, closeTo(386.0, 0.5));
    expect(sheetRect.width, closeTo(378.0, 0.5));

    // All 3 compact pills sit on the exact same horizontal row!
    final y1 = tester.getCenter(find.text('新建课题')).dy;
    final y2 = tester.getCenter(find.text('智能感知')).dy;
    final y3 = tester.getCenter(find.text('库外寻源')).dy;
    expect((y1 - y2).abs(), lessThan(1.0));
    expect((y2 - y3).abs(), lessThan(1.0));
  });

  testWidgets(
      'iPhone duo outer/inner screen keeps Highlight Create Sheet & 保存划线 >= 80pt clear of right vertical bar with keyboard open',
      (tester) async {
    tester.view.physicalSize = const Size(556, 804);
    tester.view.devicePixelRatio = 1.0;
    tester.view.viewPadding = const FakeViewPadding(right: 76, bottom: 12);
    tester.view.padding = FakeViewPadding.zero; // keyboard open zeroes padding
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.view.resetViewPadding();
      tester.view.resetPadding();
      tester.view.resetViewInsets();
    });

    const pText = '为什么 AI 不把前面的问题带给人？这是个通用交互设计痛点。';
    final fullDoc = DocumentFull(
      meta: DocumentMeta.fromJson({
        'id': 'duo_safe_doc',
        'title': 'iPhone duo 折叠屏划线避让回归测试',
        'author': 'ReaderQ',
        'category': 'article',
        'location': 'new',
        'word_count': 120,
        'reading_progress': 0.1,
        'highlights_count': 0,
        'has_body': true,
        'has_blog': false,
        'has_subtitles': false,
        'tags': const <String>[],
      }),
      plainText: pText,
      blocks: const [
        ArticleBlockModel(
          kind: 'paragraph',
          text: pText,
          charStart: 0,
          charEnd: pText.length,
        ),
      ],
      blogBlocks: const [],
      highlights: const [],
    );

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
              sceneWidth: 556,
              sceneHeight: 804,
            ),
          ),
          documentListProvider.overrideWith(
            (ref) => _SeededDocumentListNotifier(ref, [fullDoc.meta]),
          ),
          activeDocumentProvider.overrideWith(
            (ref) => _SeededActiveDocumentNotifier(
              ref,
              {'duo_safe_doc': fullDoc},
            ),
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

    capturedRef.read(workspaceFilterProvider.notifier).state =
        const WorkspaceFilter(navTab: 'library', location: 'all');
    await capturedRef
        .read(activeDocumentProvider.notifier)
        .selectDocument('duo_safe_doc');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // Activate point-to-point picker mode and tap block twice to open Highlight Create Sheet
    capturedRef.read(duoReaderPickerModeProvider.notifier).state = true;
    await tester.pump();

    final paraFinder = find.byWidgetPredicate(
      (w) => w is RichText && w.text.toPlainText().contains('通用交互设计痛点'),
    );
    expect(paraFinder, findsOneWidget);
    await tester.tap(paraFinder, warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(paraFinder, warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final createSheet = find.byKey(const ValueKey('create_highlight_bottom_sheet'));
    final saveBtn = find.byKey(const ValueKey('create_sheet_save_btn'));
    expect(createSheet, findsOneWidget);
    expect(saveBtn, findsOneWidget);

    // Modal route depth > 0 -> tells AppDelegate.swift `isModalOpen: true` (hides + / ⋯ / AI面板, keeps only `<`)
    expect(capturedRef.read(modalRouteDepthProvider), greaterThan(0));

    // Both the sheet surface and `保存划线` button MUST keep >= 80pt clearance from the 556pt right edge!
    final sheetRect = tester.getRect(createSheet);
    final saveBtnRect = tester.getRect(saveBtn);
    expect(sheetRect.right, lessThanOrEqualTo(556.0 - 80.0 + 0.01));
    expect(saveBtnRect.right, lessThanOrEqualTo(556.0 - 80.0 + 0.01));
    expect(sheetRect.left, greaterThanOrEqualTo(8.0 - 0.01));

    // Verify 180° left-hand (`leading`) vertical bar symmetry as well
    const leadingDuo = DuoShellState(
      isVerticalBarActive: true,
      verticalBarEdge: 'leading',
      isUnfolded: false,
      sceneWidth: 556,
      sceneHeight: 804,
    );
    final leadingSafe = leadingDuo.modalHorizontalSafePadding(
      const MediaQueryData(
        size: Size(556, 804),
        viewPadding: EdgeInsets.only(left: 76, bottom: 12),
      ),
    );
    expect(leadingSafe.left, equals(80.0));
    expect(leadingSafe.right, equals(8.0));
  });

  testWidgets(
      'SettingsView Mail-client 2-level vertical sidebar + 3rd-level anchors, unified AI Engine comboboxes, and dedicated Tailscale tab work across Desktop & Compact screens',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 860);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreBootstrapProvider.overrideWith((ref) async => {'ok': true}),
          libraryStatsProvider.overrideWith((ref) async => const LibraryStats(
                totalDocuments: 108420,
                totalHighlights: 112650,
                totalTags: 1226,
              )),
        ],
        child: const ReaderQApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    // Switch primary left rail to Settings (`设置`)
    await tester.tap(find.text('设置').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.byType(SettingsView), findsOneWidget);
    // Verify all 8 mail-client 2nd-level categories exist in the vertical sidebar
    expect(find.text('同步与离线'), findsWidgets);
    expect(find.text('账号与数据源'), findsOneWidget);
    expect(find.text('AI 与模型引擎'), findsOneWidget);
    expect(find.text('智能体与课题感知'), findsOneWidget);
    expect(find.text('远程网关与 Tailscale'), findsOneWidget);
    expect(find.text('OSS 与加密保险箱'), findsOneWidget);

    // Click `AI 与模型引擎` -> expands 3rd-level sub-sections & renders unified LLM + Codex + Image Comboboxes
    await tester.tap(find.text('AI 与模型引擎'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 280));

    expect(find.text('Codex 路径探测与模型选择'), findsOneWidget);
    expect(find.text('视觉图解与生图模型引擎'), findsOneWidget);
    expect(find.text('自动探测'), findsOneWidget);
    expect(find.byType(CodexModelCombobox), findsOneWidget);
    expect(find.byType(ImageModelCombobox), findsOneWidget);

    // Click `远程网关与 Tailscale` -> renders dedicated 3-channel board & Tailscale config
    await tester.tap(find.text('远程网关与 Tailscale'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 280));

    expect(find.text('跨设备三通道实时连通看板'), findsOneWidget);
    expect(find.text('局域网与 Tailscale 专网网关配置'), findsOneWidget);
  });

  testWidgets(
      'NativeReadingPane supports one-sided 图+文 & 文+图 drag selection, 0ms mixed highlight badge, and OSS-upgraded image matching',
      (WidgetTester tester) async {
    const metaLine = '36 分钟';
    const imgUrl = 'https://cdn.openrouter.ai/hero_openrouter.jpg';
    const leadPara =
        '在创办 OpenRouter 之前，Alex Atallah 最广为人知的身份，是 NFT 交易平台 OpenSea 的联合创始人。';
    const tailPara = '如今，Alex 把这套经验带到了 OpenRouter，扮演模型生态总路由器。';
    const plain = '$metaLine\n\n$leadPara\n\n$tailPara';

    final leadStart = plain.indexOf(leadPara);
    final tailStart = plain.indexOf(tailPara);

    final bMeta = ArticleBlockModel(
      kind: 'paragraph',
      text: metaLine,
      charStart: 0,
      charEnd: metaLine.length,
    );
    final bHeroImg = ArticleBlockModel(
      kind: 'image',
      src: imgUrl,
      alt: '',
      charStart: metaLine.length + 1,
      charEnd: metaLine.length + 2,
    );
    final bLead = ArticleBlockModel(
      kind: 'paragraph',
      text: leadPara,
      charStart: leadStart,
      charEnd: leadStart + leadPara.length,
    );
    final bTail = ArticleBlockModel(
      kind: 'paragraph',
      text: tailPara,
      charStart: tailStart,
      charEnd: plain.length,
    );
    final bTailImg = ArticleBlockModel(
      kind: 'image',
      src: 'https://cdn.openrouter.ai/router_arch.png',
      alt: 'OpenRouter 多模型总路由架构',
      charStart: plain.length,
      charEnd: plain.length,
    );

    final blocks = [bMeta, bHeroImg, bLead, bTail, bTailImg];

    // 1. One-sided `图片 + 下方半句文字` selection resolves exact partial text slice AND includes the leading image!
    const partialLead = '在创办 OpenRouter 之前，Alex Atallah 最广为人知的身份';
    final hitImgThenText =
        DocumentHighlightAnchorMap.resolveSelectionAcrossAstBlocks(
      blocks: blocks,
      plainText: plain,
      snippet: '\n![]($imgUrl)\n$partialLead',
    );
    expect(hitImgThenText.firstBlockIdx, equals(1));
    expect(hitImgThenText.lastBlockIdx, equals(2));
    expect(hitImgThenText.interleavedImages.length, equals(1));
    expect(hitImgThenText.interleavedImages.first.src, equals(imgUrl));
    expect(hitImgThenText.textStart, equals(leadStart));
    expect(hitImgThenText.textEnd, equals(leadStart + partialLead.length));

    // 2. One-sided `上方文字 + 下方图片` selection includes the trailing image!
    final hitTextThenImg =
        DocumentHighlightAnchorMap.resolveSelectionAcrossAstBlocks(
      blocks: blocks,
      plainText: plain,
      snippet:
          '$tailPara\n![OpenRouter 多模型总路由架构](https://cdn.openrouter.ai/router_arch.png)\n',
    );
    expect(hitTextThenImg.firstBlockIdx, equals(3));
    expect(hitTextThenImg.lastBlockIdx, equals(4));
    expect(hitTextThenImg.interleavedImages.length, equals(1));
    expect(
      hitTextThenImg.interleavedImages.first.src,
      equals('https://cdn.openrouter.ai/router_arch.png'),
    );

    // 3. Even after silent background OSS upload rewrites the image URL to `-src<fnv1a>-`,
    //    `DocumentHighlightAnchorMap.resolveForContent` still lights up BOTH the image card and the text!
    final fpHex = DocumentHighlightAnchorMap.fnv1a32Hex(imgUrl);
    final ossRewrittenHl = HighlightItem(
      id: 'hl_mixed_oss_1',
      documentId: 'doc_openrouter',
      text:
          '![](https://qq-markdown-images.oss-cn-guangzhou.aliyuncs.com/readerq/highlights/2026-src$fpHex-hero.jpg)\n\n$partialLead',
      note: 'OpenRouter 创业背景图文摘录',
      color: 'yellow',
      locationStart: bHeroImg.charStart,
      locationEnd: leadStart + partialLead.length,
      createdAt: '2026-12-07T06:00:00Z',
      tags: const [],
    );
    final resolvedMap = DocumentHighlightAnchorMap.resolveForContent(
      plainText: plain,
      blocks: blocks,
      highlights: [ossRewrittenHl],
    );
    expect(resolvedMap.rangesOverlappingBlock(bLead).length, equals(1));
    expect(
      resolvedMap.highlightForImageBlock(1, bHeroImg, [ossRewrittenHl])?.id,
      equals('hl_mixed_oss_1'),
    );

    // 4. Live widget mouse drag from Image Card directly into the paragraph below selects BOTH and highlights in 0ms!
    final seededDoc = DocumentFull(
      meta: const DocumentMeta(
        id: 'doc_openrouter',
        title: '对话OpenRouter CEO：Harness 正在取代超级 App',
        category: 'rss',
        location: 'new',
        wordCount: 820,
        readingProgress: 0.1,
        lastActivityAt: '2026-12-07T06:00:00Z',
        highlightsCount: 0,
        hasBody: true,
        hasBlog: false,
        hasSubtitles: false,
        tags: [],
      ),
      plainText: plain,
      blocks: blocks,
      blogBlocks: const [],
      highlights: const [],
    );

    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late _SeededActiveDocumentNotifier activeNotifier;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreBootstrapProvider.overrideWith((ref) async => {'ok': true}),
          libraryStatsProvider.overrideWith((ref) async => const LibraryStats(
                totalDocuments: 1,
                totalHighlights: 0,
                totalTags: 0,
              )),
          documentListProvider.overrideWith(
              (ref) => _SeededDocumentListNotifier(ref, [seededDoc.meta])),
          activeDocumentProvider.overrideWith((ref) {
            activeNotifier = _SeededActiveDocumentNotifier(
              ref,
              {'doc_openrouter': seededDoc},
            );
            activeNotifier.selectDocument('doc_openrouter');
            return activeNotifier;
          }),
        ],
        child: const ReaderQApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    final imgFinder = find.byKey(
      ValueKey('selectable_img_${bHeroImg.charStart}_$imgUrl'),
    );
    expect(imgFinder, findsOneWidget);
    final imgRect = tester.getRect(imgFinder);
    final leadFinder = find.textContaining('在创办 OpenRouter 之前');
    expect(leadFinder, findsOneWidget);
    final leadRect = tester.getRect(leadFinder);

    final dragGesture = await tester.startGesture(
      imgRect.center,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    for (var step = 1; step <= 6; step++) {
      await dragGesture.moveTo(
        Offset.lerp(imgRect.center, leadRect.center, step / 6)!,
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    await dragGesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));

    // Releasing the mouse drag automatically opens `_ReaderSelectionToolbar`!
    final yellowDot =
        find.byKey(const ValueKey('selection_toolbar_color_yellow'));
    expect(yellowDot, findsOneWidget);
    await tester.tap(yellowDot);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));

    final savedHls = activeNotifier.state.doc!.highlights;
    expect(savedHls.length, equals(1));
    expect(savedHls.first.text, contains('![]($imgUrl)'));
    expect(savedHls.first.text, contains('在创办 OpenRouter 之前'));
    expect(find.text('图文融合已高亮 · 查看批注'), findsOneWidget);
  });

  testWidgets(
      'macOS mixed selection previews and saves only the selected text and image',
      (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 1020));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    const coverUrl = 'https://example.com/cover.png';
    const figureUrl = 'https://example.com/figure.png';
    const caption = 'Fusion API';
    const intro = 'This introduction is outside the selection.';
    const before = 'Skip this prefix. Start the excerpt here.';
    const after = 'End the excerpt here. Skip this suffix.';
    const plain = '$intro\n\n$before\n\n$after';

    ArticleBlockModel paragraph(String text) => ArticleBlockModel(
          kind: 'paragraph',
          text: text,
          charStart: plain.indexOf(text),
          charEnd: plain.indexOf(text) + text.length,
        );

    final figureOffset = plain.indexOf(before) + before.length;
    final doc = DocumentFull(
      meta: const DocumentMeta(
        id: 'mixed_selection',
        title: 'Mixed selection',
        category: 'article',
        location: 'new',
        wordCount: 40,
        readingProgress: 0,
        lastActivityAt: '',
        highlightsCount: 0,
        hasBody: true,
        hasBlog: false,
        hasSubtitles: false,
        tags: [],
      ),
      plainText: plain,
      blocks: [
        const ArticleBlockModel(kind: 'image', src: coverUrl, alt: caption),
        paragraph(intro),
        paragraph(before),
        ArticleBlockModel(
          kind: 'image',
          src: figureUrl,
          alt: caption,
          charStart: figureOffset,
          charEnd: figureOffset,
        ),
        paragraph(after),
      ],
      blogBlocks: const [],
      highlights: const [],
    );

    late _SeededActiveDocumentNotifier notifier;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreBootstrapProvider.overrideWith((ref) async => {'ok': true}),
          tagStatsProvider.overrideWith((ref) async => const []),
          documentListProvider.overrideWith(
            (ref) => _SeededDocumentListNotifier(ref, [doc.meta]),
          ),
          activeDocumentProvider.overrideWith((ref) {
            notifier = _SeededActiveDocumentNotifier(ref, {doc.meta.id: doc});
            notifier.selectDocument(doc.meta.id);
            return notifier;
          }),
        ],
        child: const ReaderQApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    Offset beforeCharacter(String text, int index) {
      final richText = find.byWidgetPredicate(
        (widget) => widget is RichText && widget.text.toPlainText() == text,
      );
      final render = tester.renderObject<RenderParagraph>(richText);
      final box = render.getBoxesForSelection(
        TextSelection(baseOffset: index, extentOffset: index + 1),
      ).single.toRect();
      return render.localToGlobal(box.centerLeft + const Offset(0.1, 0));
    }

    final from = beforeCharacter(before, before.indexOf('Start'));
    final to = beforeCharacter(after, after.indexOf(' Skip'));
    final gesture =
        await tester.startGesture(from, kind: PointerDeviceKind.mouse);
    for (var step = 1; step <= 8; step++) {
      await gesture.moveTo(Offset.lerp(from, to, step / 8)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump();
    await tester.tap(find.text('添加批注划线'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    const expected = 'Start the excerpt here.\n\n'
        '![$caption]($figureUrl)\n\nEnd the excerpt here.';
    final sheet = find.byKey(const ValueKey('create_highlight_bottom_sheet'));
    final preview = tester.widget<NativeMarkdownView>(find.descendant(
      of: sheet,
      matching: find.byType(NativeMarkdownView),
    ));
    expect(preview.markdown, expected);

    await tester.tap(find.text('保存划线'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final highlight = notifier.state.doc!.highlights.single;
    expect(highlight.text, expected);
    expect(highlight.locationStart, plain.indexOf('Start'));
    expect(highlight.locationEnd, plain.indexOf(' Skip this suffix'));
    expect(find.text('图文融合已高亮 · 查看批注'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 400));
  }, variant: const TargetPlatformVariant({TargetPlatform.macOS}));

  testWidgets(
      'Whole-table annotation and quick highlight editor render actual Table widgets',
      (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 1020));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    const intro = '按照 Yuan Tian 等人的研究，区分过程失败与内容失败。';
    const tableFlat =
        '执行轨迹中的失败表现 | 典型症状 | 过程失败 | 无限循环、工具调用受阻 | 内容失败 | 运行正常结束但补丁质量差';
    const outro = '3. 自建、购买还是 Fork（2026 年版）';
    const plain = '$intro\n\n$tableFlat\n\n$outro';

    final tableStart = plain.indexOf(tableFlat);
    final tableEnd = tableStart + tableFlat.length;
    final tableBlock = ArticleBlockModel(
      kind: 'table',
      headers: const ['执行轨迹中的失败表现', '典型症状'],
      rows: const [
        ['过程失败', '无限循环、工具调用受阻'],
        ['内容失败', '运行正常结束但补丁质量差'],
      ],
      charStart: tableStart,
      charEnd: tableEnd,
    );

    final doc = DocumentFull(
      meta: const DocumentMeta(
        id: 'table_annotate_doc',
        title: '表格整表标注验证',
        category: 'article',
        location: 'new',
        wordCount: 80,
        readingProgress: 0,
        lastActivityAt: '',
        highlightsCount: 0,
        hasBody: true,
        hasBlog: false,
        hasSubtitles: false,
        tags: [],
      ),
      plainText: plain,
      blocks: [
        ArticleBlockModel(
          kind: 'paragraph',
          text: intro,
          charStart: 0,
          charEnd: intro.length,
        ),
        tableBlock,
        ArticleBlockModel(
          kind: 'paragraph',
          text: outro,
          charStart: plain.indexOf(outro),
          charEnd: plain.length,
        ),
      ],
      blogBlocks: const [],
      highlights: const [],
    );

    // 1. Verify 1-column & multi-column GFM detection + serialization
    const singleColMd = '| 执行轨迹中的失败表现 |\n| --- |\n| 过程失败：无限循环 |';
    expect(containsMarkdownTable(singleColMd), isTrue);
    expect(highlightMarkdownNeedsRichRender(singleColMd), isTrue);
    final expectedTableMd = DocumentHighlightAnchorMap.tableMarkdown(tableBlock);
    expect(containsMarkdownTable(expectedTableMd), isTrue);

    late _SeededActiveDocumentNotifier notifier;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreBootstrapProvider.overrideWith((ref) async => {'ok': true}),
          tagStatsProvider.overrideWith((ref) async => const []),
          documentListProvider.overrideWith(
            (ref) => _SeededDocumentListNotifier(ref, [doc.meta]),
          ),
          activeDocumentProvider.overrideWith((ref) {
            notifier = _SeededActiveDocumentNotifier(ref, {doc.meta.id: doc});
            notifier.selectDocument(doc.meta.id);
            return notifier;
          }),
        ],
        child: const ReaderQApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    // 2. Tap `标注整表` -> create highlight sheet renders an actual Table inside NativeMarkdownView
    final annotateBtn = find.byKey(ValueKey('annotate_table_btn_$tableStart'));
    expect(annotateBtn, findsOneWidget);
    await tester.tap(annotateBtn);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final createSheet =
        find.byKey(const ValueKey('create_highlight_bottom_sheet'));
    expect(createSheet, findsOneWidget);
    expect(find.text('创建表格摘录与批注'), findsOneWidget);
    final createMd = tester.widget<NativeMarkdownView>(find.descendant(
      of: createSheet,
      matching: find.byType(NativeMarkdownView),
    ));
    expect(createMd.markdown, expectedTableMd);
    expect(
      find.descendant(of: createSheet, matching: find.byType(Table)),
      findsOneWidget,
    );

    // Save highlight with a note
    await tester.enterText(
      find.byKey(const ValueKey('create_sheet_note_input')),
      '这张表清晰区分了过程与内容失败',
    );
    await tester.tap(find.byKey(const ValueKey('create_sheet_save_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    final savedHl = notifier.state.doc!.highlights.single;
    expect(savedHl.text, expectedTableMd);
    expect(savedHl.note, '这张表清晰区分了过程与内容失败');

    // 3. Table in reader now shows `已摘录表格 · 查看批注`; tapping opens quick edit sheet with rendered Table
    final badge = find.text('已摘录表格 · 查看批注');
    expect(badge, findsOneWidget);
    await tester.tap(badge);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final quickSheet =
        find.byKey(const ValueKey('highlight_quick_bottom_sheet'));
    expect(quickSheet, findsOneWidget);
    expect(
      find.descendant(of: quickSheet, matching: find.byType(Table)),
      findsOneWidget,
    );

    // 4. Jump to `全部高亮` -> inspector highlight card & edit dialog BOTH render the Table natively!
    await tester.tap(find.byKey(const ValueKey('quick_sheet_all_highlights_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    final inspector = find.byType(InspectorPanels);
    expect(inspector, findsOneWidget);
    expect(
      find.descendant(of: inspector, matching: find.byType(Table)),
      findsOneWidget,
    );

    await tester.tap(
      find.descendant(of: inspector, matching: find.text('编辑')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final editDialog = find.byType(ShadDialog);
    expect(editDialog, findsOneWidget);
    expect(
      find.descendant(of: editDialog, matching: find.byType(Table)),
      findsOneWidget,
    );
    await tester.tap(find.descendant(of: editDialog, matching: find.text('取消')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
  });

  testWidgets(
      'Cross-paragraph drag selection across a table preserves text and whole Markdown table',
      (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 1020));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    const before = 'Skip prefix. Start before table.';
    const tableFlat = 'Metric | Value | Latency | 12ms | Throughput | 400rps';
    const after = 'End after table. Skip suffix.';
    const plain = '$before\n\n$tableFlat\n\n$after';
    final tableStart = plain.indexOf(tableFlat);
    final tableBlock = ArticleBlockModel(
      kind: 'table',
      headers: const ['Metric', 'Value'],
      rows: const [
        ['Latency', '12ms'],
        ['Throughput', '400rps'],
      ],
      charStart: tableStart,
      charEnd: tableStart + tableFlat.length,
    );

    final doc = DocumentFull(
      meta: const DocumentMeta(
        id: 'mixed_table_selection',
        title: 'Mixed table selection',
        category: 'article',
        location: 'new',
        wordCount: 50,
        readingProgress: 0,
        lastActivityAt: '',
        highlightsCount: 0,
        hasBody: true,
        hasBlog: false,
        hasSubtitles: false,
        tags: [],
      ),
      plainText: plain,
      blocks: [
        ArticleBlockModel(
          kind: 'paragraph',
          text: before,
          charStart: 0,
          charEnd: before.length,
        ),
        tableBlock,
        ArticleBlockModel(
          kind: 'paragraph',
          text: after,
          charStart: plain.indexOf(after),
          charEnd: plain.length,
        ),
      ],
      blogBlocks: const [],
      highlights: const [],
    );

    late _SeededActiveDocumentNotifier notifier;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreBootstrapProvider.overrideWith((ref) async => {'ok': true}),
          tagStatsProvider.overrideWith((ref) async => const []),
          documentListProvider.overrideWith(
            (ref) => _SeededDocumentListNotifier(ref, [doc.meta]),
          ),
          activeDocumentProvider.overrideWith((ref) {
            notifier = _SeededActiveDocumentNotifier(ref, {doc.meta.id: doc});
            notifier.selectDocument(doc.meta.id);
            return notifier;
          }),
        ],
        child: const ReaderQApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    Offset beforeCharacter(String text, int index) {
      final richText = find.byWidgetPredicate(
        (widget) => widget is RichText && widget.text.toPlainText() == text,
      );
      final render = tester.renderObject<RenderParagraph>(richText);
      final box = render
          .getBoxesForSelection(
            TextSelection(baseOffset: index, extentOffset: index + 1),
          )
          .single
          .toRect();
      return render.localToGlobal(box.centerLeft + const Offset(0.1, 0));
    }

    final from = beforeCharacter(before, before.indexOf('Start'));
    final to = beforeCharacter(after, after.indexOf(' Skip'));
    final gesture =
        await tester.startGesture(from, kind: PointerDeviceKind.mouse);
    for (var step = 1; step <= 10; step++) {
      await gesture.moveTo(Offset.lerp(from, to, step / 10)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump();

    await tester.tap(find.text('添加批注划线'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final expected =
        'Start before table.\n\n${DocumentHighlightAnchorMap.tableMarkdown(tableBlock)}\n\nEnd after table.';
    final sheet = find.byKey(const ValueKey('create_highlight_bottom_sheet'));
    final preview = tester.widget<NativeMarkdownView>(find.descendant(
      of: sheet,
      matching: find.byType(NativeMarkdownView),
    ));
    expect(preview.markdown, expected);
    expect(
      find.descendant(of: sheet, matching: find.byType(Table)),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('create_sheet_save_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(notifier.state.doc!.highlights.single.text, expected);
    expect(find.text('表格融合已高亮 · 查看批注'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 400));
  }, variant: const TargetPlatformVariant({TargetPlatform.macOS}));

  test('ReaderSelectionEdgeAutoScrollSolver triggers smoothly at top and bottom hot zones', () {
    const vp = Rect.fromLTWH(0, 100, 400, 700); // top=100, bottom=800

    // Middle of viewport -> no scroll
    expect(
      ReaderSelectionEdgeAutoScrollSolver.computeVelocityPxPerSec(
        viewportGlobalRect: vp,
        edgeGlobalY: 450,
        pointerGlobalY: 470,
        dragOriginY: 300,
        dragMinY: 300,
        dragMaxY: 450,
        scrollPixels: 400,
        minScrollExtent: 0,
        maxScrollExtent: 2000,
      ),
      equals(0.0),
    );

    // Dragging downward near bottom: finger at 760 (even while selection edge is 720!) -> positive scroll velocity
    final downSlow = ReaderSelectionEdgeAutoScrollSolver.computeVelocityPxPerSec(
      viewportGlobalRect: vp,
      edgeGlobalY: 720,
      pointerGlobalY: 750,
      dragOriginY: 400,
      dragMinY: 400,
      dragMaxY: 720,
      scrollPixels: 400,
      minScrollExtent: 0,
      maxScrollExtent: 2000,
    );
    final downFast = ReaderSelectionEdgeAutoScrollSolver.computeVelocityPxPerSec(
      viewportGlobalRect: vp,
      edgeGlobalY: 770,
      pointerGlobalY: 798,
      dragOriginY: 400,
      dragMinY: 400,
      dragMaxY: 770,
      scrollPixels: 400,
      minScrollExtent: 0,
      maxScrollExtent: 2000,
    );
    expect(downSlow, greaterThan(0));
    expect(downFast, greaterThan(downSlow));

    // Dragging upward near top: selection edge at 150 -> negative scroll velocity (scroll up)
    final upSlow = ReaderSelectionEdgeAutoScrollSolver.computeVelocityPxPerSec(
      viewportGlobalRect: vp,
      edgeGlobalY: 165,
      pointerGlobalY: 190,
      dragOriginY: 400,
      dragMinY: 165,
      dragMaxY: 400,
      scrollPixels: 800,
      minScrollExtent: 0,
      maxScrollExtent: 2000,
    );
    final upFast = ReaderSelectionEdgeAutoScrollSolver.computeVelocityPxPerSec(
      viewportGlobalRect: vp,
      edgeGlobalY: 105,
      pointerGlobalY: 130,
      dragOriginY: 400,
      dragMinY: 105,
      dragMaxY: 400,
      scrollPixels: 800,
      minScrollExtent: 0,
      maxScrollExtent: 2000,
    );
    expect(upSlow, lessThan(0));
    expect(upFast, lessThan(upSlow));

    // Horizontal wiggle on last visible line (not dragged down and outside hard bottom 38px) -> does not accidentally scroll
    expect(
      ReaderSelectionEdgeAutoScrollSolver.computeVelocityPxPerSec(
        viewportGlobalRect: vp,
        edgeGlobalY: 735,
        pointerGlobalY: 735,
        dragOriginY: 735,
        dragMinY: 735,
        dragMaxY: 735,
        scrollPixels: 400,
        minScrollExtent: 0,
        maxScrollExtent: 2000,
      ),
      equals(0.0),
    );

    // At scroll limits -> stops cleanly
    expect(
      ReaderSelectionEdgeAutoScrollSolver.computeVelocityPxPerSec(
        viewportGlobalRect: vp,
        edgeGlobalY: 790,
        pointerGlobalY: 800,
        dragOriginY: 400,
        dragMinY: 400,
        dragMaxY: 790,
        scrollPixels: 2000,
        minScrollExtent: 0,
        maxScrollExtent: 2000,
      ),
      equals(0.0),
    );
    expect(
      ReaderSelectionEdgeAutoScrollSolver.computeVelocityPxPerSec(
        viewportGlobalRect: vp,
        edgeGlobalY: 105,
        pointerGlobalY: 110,
        dragOriginY: 400,
        dragMinY: 105,
        dragMaxY: 400,
        scrollPixels: 0,
        minScrollExtent: 0,
        maxScrollExtent: 2000,
      ),
      equals(0.0),
    );
  });

  testWidgets(
      'Dragging selection edge near bottom and top edges auto-scrolls smoothly in both directions (macOS mouse)',
      (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final paragraphs = List.generate(
      28,
      (i) =>
          '第 ${i + 1} 段正文内容：跨段落划词选择时，拖拽选区边界靠近屏幕底部或顶部边缘应顺滑触发自动滚动以选中更多段落。',
    );
    final plainBuf = StringBuffer();
    final blocks = <ArticleBlockModel>[];
    for (var i = 0; i < paragraphs.length; i++) {
      if (i > 0) plainBuf.write('\n\n');
      final start = plainBuf.length;
      plainBuf.write(paragraphs[i]);
      blocks.add(
        ArticleBlockModel(
          kind: 'paragraph',
          text: paragraphs[i],
          charStart: start,
          charEnd: plainBuf.length,
        ),
      );
    }

    final doc = DocumentFull(
      meta: const DocumentMeta(
        id: 'edge_autoscroll_doc',
        title: '边缘自动滚动测试',
        category: 'article',
        location: 'new',
        wordCount: 900,
        readingProgress: 0,
        lastActivityAt: '',
        highlightsCount: 0,
        hasBody: true,
        hasBlog: false,
        hasSubtitles: false,
        tags: [],
      ),
      plainText: plainBuf.toString(),
      blocks: blocks,
      blogBlocks: const [],
      highlights: const [],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreBootstrapProvider.overrideWith((ref) async => {'ok': true}),
          tagStatsProvider.overrideWith((ref) async => const []),
          documentListProvider.overrideWith(
            (ref) => _SeededDocumentListNotifier(ref, [doc.meta]),
          ),
          activeDocumentProvider.overrideWith((ref) {
            final n = _SeededActiveDocumentNotifier(ref, {doc.meta.id: doc});
            n.selectDocument(doc.meta.id);
            return n;
          }),
        ],
        child: const ReaderQApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    final readerPane = find.byType(NativeReadingPane);
    final scrollFinder = find
        .descendant(of: readerPane, matching: find.byType(CustomScrollView))
        .first;
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: scrollFinder, matching: find.byType(Scrollable)).first,
    );
    final vpRect = tester.getRect(scrollFinder);
    expect(scrollable.position.pixels, closeTo(0, 1.0));

    // 1. Drag downward into the bottom inner hot zone (still INSIDE viewport, 28px above bottom!)
    final startPos = Offset(vpRect.center.dx, vpRect.top + 220);
    final bottomHotPos = Offset(vpRect.center.dx, vpRect.bottom - 28);
    final downGesture =
        await tester.startGesture(startPos, kind: PointerDeviceKind.mouse);
    for (var s = 1; s <= 6; s++) {
      await downGesture.moveTo(Offset.lerp(startPos, bottomHotPos, s / 6)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    // Hold steady in the bottom hot zone for ~12 frames -> must auto-scroll down smoothly!
    for (var f = 0; f < 12; f++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    final scrolledDownPixels = scrollable.position.pixels;
    expect(scrolledDownPixels, greaterThan(60.0));

    // Release -> scrolling must stop immediately (no runaway drift)
    await downGesture.up();
    await tester.pump(const Duration(milliseconds: 40));
    final pixelsAtRelease = scrollable.position.pixels;
    await tester.pump(const Duration(milliseconds: 120));
    expect(scrollable.position.pixels, closeTo(pixelsAtRelease, 1.0));

    // 2. Scroll down to middle and drag UPWARD into the top inner hot zone (28px below top!)
    scrollable.position.jumpTo(700.0);
    await tester.pump(const Duration(milliseconds: 30));
    final beforeUpPixels = scrollable.position.pixels;
    expect(beforeUpPixels, closeTo(700.0, 1.0));

    final upStart = Offset(vpRect.center.dx, vpRect.bottom - 180);
    final topHotPos = Offset(vpRect.center.dx, vpRect.top + 28);
    final upGesture =
        await tester.startGesture(upStart, kind: PointerDeviceKind.mouse);
    for (var s = 1; s <= 6; s++) {
      await upGesture.moveTo(Offset.lerp(upStart, topHotPos, s / 6)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    for (var f = 0; f < 12; f++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    final scrolledUpPixels = scrollable.position.pixels;
    expect(scrolledUpPixels, lessThan(beforeUpPixels - 60.0));

    await upGesture.up();
    await tester.pump(const Duration(milliseconds: 40));
    final pixelsAtUpRelease = scrollable.position.pixels;
    await tester.pump(const Duration(milliseconds: 120));
    expect(scrollable.position.pixels, closeTo(pixelsAtUpRelease, 1.0));
  }, variant: const TargetPlatformVariant({TargetPlatform.macOS}));

  testWidgets(
      'Dragging Android selection start/end handles near top and bottom edges auto-scrolls smoothly',
      (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final paragraphs = List.generate(
      30,
      (i) =>
          'Paragraph ${i + 1}: Long-press to start selection on mobile and drag either start or end handle toward the viewport edge to smoothly scroll and capture more paragraphs.',
    );
    final plainBuf = StringBuffer();
    final blocks = <ArticleBlockModel>[];
    for (var i = 0; i < paragraphs.length; i++) {
      if (i > 0) plainBuf.write('\n\n');
      final start = plainBuf.length;
      plainBuf.write(paragraphs[i]);
      blocks.add(
        ArticleBlockModel(
          kind: 'paragraph',
          text: paragraphs[i],
          charStart: start,
          charEnd: plainBuf.length,
        ),
      );
    }

    final doc = DocumentFull(
      meta: const DocumentMeta(
        id: 'android_handle_autoscroll_doc',
        title: '移动端手柄滚动测试',
        category: 'article',
        location: 'new',
        wordCount: 900,
        readingProgress: 0,
        lastActivityAt: '',
        highlightsCount: 0,
        hasBody: true,
        hasBlog: false,
        hasSubtitles: false,
        tags: [],
      ),
      plainText: plainBuf.toString(),
      blocks: blocks,
      blogBlocks: const [],
      highlights: const [],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreBootstrapProvider.overrideWith((ref) async => {'ok': true}),
          tagStatsProvider.overrideWith((ref) async => const []),
          documentListProvider.overrideWith(
            (ref) => _SeededDocumentListNotifier(ref, [doc.meta]),
          ),
          activeDocumentProvider.overrideWith((ref) {
            final n = _SeededActiveDocumentNotifier(ref, {doc.meta.id: doc});
            n.selectDocument(doc.meta.id);
            return n;
          }),
        ],
        child: const ShadApp(
          home: Scaffold(
            body: NativeReadingPane(hideTopToolbar: true),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    final readerPane = find.byType(NativeReadingPane);
    final scrollFinder = find
        .descendant(of: readerPane, matching: find.byType(CustomScrollView))
        .first;
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: scrollFinder, matching: find.byType(Scrollable)).first,
    );
    final vpRect = tester.getRect(scrollFinder);

    // Scroll to the middle of the article so we can test BOTH downward and upward handle drags!
    scrollable.position.jumpTo(700.0);
    await tester.pump(const Duration(milliseconds: 50));
    final initialPixels = scrollable.position.pixels;

    // Long-press a visible paragraph in the middle of the viewport to summon Android selection handles
    Offset visibleParagraphCenter() {
      final matches = find.descendant(
        of: scrollFinder,
        matching: find.byWidgetPredicate(
          (w) => w is RichText && w.text.toPlainText().startsWith('Paragraph '),
        ),
      );
      for (final elem in matches.evaluate()) {
        final box = elem.renderObject as RenderBox?;
        if (box == null || !box.hasSize) continue;
        final c = box.localToGlobal(box.size.center(Offset.zero));
        if (c.dy >= vpRect.top + 180 && c.dy <= vpRect.bottom - 180) {
          return c;
        }
      }
      return Offset(vpRect.center.dx, vpRect.center.dy);
    }

    await tester.longPressAt(visibleParagraphCenter());
    await tester.pump(const Duration(milliseconds: 100));

    final selectionArea = tester.state<SelectionAreaState>(
      find.descendant(of: readerPane, matching: find.byType(SelectionArea)).first,
    );
    final reg = selectionArea.selectableRegion;
    final endpoints = reg.selectionEndpoints;
    expect(endpoints.length, greaterThanOrEqualTo(2));

    // Convert selection endpoints to global coordinates (Android handle teardrop sits ~14px below baseline)
    final regBox = reg.context.findRenderObject()! as RenderBox;
    final endHandleGlobal =
        regBox.localToGlobal(endpoints.last.point) + const Offset(6, 12);

    // 1. Grab the END handle and drag it down to 26px inside the bottom of the viewport
    final endDrag = await tester.startGesture(endHandleGlobal);
    final bottomTarget = Offset(vpRect.center.dx, vpRect.bottom - 26);
    for (var s = 1; s <= 8; s++) {
      await endDrag.moveTo(Offset.lerp(endHandleGlobal, bottomTarget, s / 8)!);
      await tester.pump(const Duration(milliseconds: 20));
    }
    for (var f = 0; f < 14; f++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    final afterDownPixels = scrollable.position.pixels;
    expect(afterDownPixels, greaterThan(initialPixels + 80.0));
    await endDrag.up();
    await tester.pump(const Duration(milliseconds: 60));

    // Verify zero drift after lifting finger
    final afterDownStop = scrollable.position.pixels;
    await tester.pump(const Duration(milliseconds: 120));
    expect(scrollable.position.pixels, closeTo(afterDownStop, 1.0));

    // 2. Start a fresh selection in the middle, grab the START handle and drag UP near top edge!
    reg.clearSelection();
    await tester.pump(const Duration(milliseconds: 40));
    scrollable.position.jumpTo(900.0);
    await tester.pump(const Duration(milliseconds: 40));
    final beforeUpPixels = scrollable.position.pixels;

    await tester.longPressAt(visibleParagraphCenter());
    await tester.pump(const Duration(milliseconds: 100));
    final startEndpoints = reg.selectionEndpoints;
    expect(startEndpoints.length, greaterThanOrEqualTo(2));
    final startHandleGlobal =
        regBox.localToGlobal(startEndpoints.first.point) + const Offset(-6, 12);

    final startDrag = await tester.startGesture(startHandleGlobal);
    final topTarget = Offset(vpRect.center.dx, vpRect.top + 26);
    for (var s = 1; s <= 8; s++) {
      await startDrag.moveTo(Offset.lerp(startHandleGlobal, topTarget, s / 8)!);
      await tester.pump(const Duration(milliseconds: 20));
    }
    for (var f = 0; f < 14; f++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    final afterUpPixels = scrollable.position.pixels;
    expect(afterUpPixels, lessThan(beforeUpPixels - 80.0));
    await startDrag.up();
    await tester.pump(const Duration(milliseconds: 60));

    // Verify zero drift after lifting finger (shields against Flutter 3.27 start-handle stop bug!)
    final afterUpStop = scrollable.position.pixels;
    await tester.pump(const Duration(milliseconds: 120));
    expect(scrollable.position.pixels, closeTo(afterUpStop, 1.0));
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  testWidgets(
      'Live 图文 drag selection: image lights up with text-selection color only after crossing its midline, and stays lit when fully spanned',
      (WidgetTester tester) async {
    const metaLine = '36 分钟 · 这是一段位于图片上方的元信息文字';
    const imgUrl = 'https://cdn.openrouter.ai/hero_openrouter.jpg';
    const leadPara =
        '在创办 OpenRouter 之前，Alex Atallah 最广为人知的身份，是 NFT 交易平台 OpenSea 的联合创始人。';
    const plain = '$metaLine\n$leadPara';
    final leadStart = plain.indexOf(leadPara);
    final blocks = [
      ArticleBlockModel(
        kind: 'paragraph',
        text: metaLine,
        charStart: 0,
        charEnd: metaLine.length,
      ),
      ArticleBlockModel(
        kind: 'image',
        src: imgUrl,
        alt: '',
        charStart: metaLine.length + 1,
        charEnd: metaLine.length + 1,
      ),
      ArticleBlockModel(
        kind: 'paragraph',
        text: leadPara,
        charStart: leadStart,
        charEnd: plain.length,
      ),
    ];
    final seededDoc = DocumentFull(
      meta: const DocumentMeta(
        id: 'doc_probe',
        title: '图文拖选探针',
        category: 'rss',
        location: 'new',
        wordCount: 120,
        readingProgress: 0.0,
        lastActivityAt: '2026-12-07T06:00:00Z',
        highlightsCount: 0,
        hasBody: true,
        hasBlog: false,
        hasSubtitles: false,
        tags: [],
      ),
      plainText: plain,
      blocks: blocks,
      blogBlocks: const [],
      highlights: const [],
    );

    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreBootstrapProvider.overrideWith((ref) async => {'ok': true}),
          libraryStatsProvider.overrideWith((ref) async => const LibraryStats(
                totalDocuments: 1,
              )),
          documentListProvider.overrideWith(
              (ref) => _SeededDocumentListNotifier(ref, [seededDoc.meta])),
          activeDocumentProvider.overrideWith((ref) {
            final n = _SeededActiveDocumentNotifier(
              ref,
              {'doc_probe': seededDoc},
            );
            n.selectDocument('doc_probe');
            return n;
          }),
        ],
        child: const ReaderQApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    final imgFinder = find.byKey(
      ValueKey('selectable_img_${metaLine.length + 1}_$imgUrl'),
    );
    expect(imgFinder, findsOneWidget);
    final imgSelectable = tester
        .renderObjectList(find.descendant(
          of: imgFinder,
          matching: find.byWidgetPredicate((_) => true),
        ))
        .whereType<Selectable>()
        .first;

    final imgRect = tester.getRect(imgFinder);
    final metaRect = tester.getRect(find.textContaining('36 分钟'));
    final leadRect = tester.getRect(find.textContaining('在创办 OpenRouter 之前'));
    final from = metaRect.centerLeft + const Offset(6, 0);

    Future<void> dragTo(TestGesture g, Offset start, Offset target) async {
      for (var step = 1; step <= 6; step++) {
        await g.moveTo(Offset.lerp(start, target, step / 6)!);
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    final g = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
    await tester.pump();

    // 1. Drag edge only brushes the image's upper quarter -> image NOT selected yet
    final upperQuarter = Offset(imgRect.center.dx, imgRect.top + imgRect.height * 0.25);
    await dragTo(g, from, upperQuarter);
    expect(imgSelectable.value.hasSelection, isFalse);

    // 2. Cross the vertical midline -> whole image lights up live (before release!)
    final lowerThird = Offset(imgRect.center.dx, imgRect.top + imgRect.height * 0.68);
    await dragTo(g, upperQuarter, lowerThird);
    expect(imgSelectable.value.hasSelection, isTrue);

    // 3. Back above the midline -> deselects again
    await dragTo(g, lowerThird, upperQuarter);
    expect(imgSelectable.value.hasSelection, isFalse);

    // 4. Fully span text-above -> text-below -> selected, and stays selected after release
    await dragTo(g, upperQuarter, leadRect.center);
    expect(imgSelectable.value.hasSelection, isTrue);
    await g.up();
    await tester.pump();
    expect(imgSelectable.value.hasSelection, isTrue);
    await tester.pump(const Duration(milliseconds: 600));
  });

  testWidgets(
      'Home reading mode hides weekday/masterpiece header, renders thumbnail+title companion list flush-merged with right reading paper, and toggles Codex noise purification',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1360, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const doc1Meta = DocumentMeta(
      id: 'woshipm_doc_1',
      sourceUrl: 'https://www.woshipm.com/ai/612345.html',
      siteName: 'woshipm.com',
      title: '对话OpenRouter CEO：Harness 正在取代超级 App，未来所有软件都只是 Agent 的后台工具',
      author: 'Z Finance',
      summary: '深入访谈 OpenRouter 联合创始人，拆解多模型路由、Agent 基础设施与模型竞争格局。',
      category: 'article',
      location: 'new',
      wordCount: 987,
      readingTime: '4 mins',
      readingProgress: 0.1,
      lastActivityAt: '2026-12-07T00:00:00Z',
      highlightsCount: 2,
      hasBody: true,
      hasBlog: false,
      hasSubtitles: false,
      tags: ['AI', '智能路由'],
    );
    const doc2Meta = DocumentMeta(
      id: 'doc_clean_2',
      sourceUrl: 'https://every.to/chain-of-thought/software-ate-the-world',
      siteName: 'every.to',
      title: '软件曾吞噬世界，如今却快要饿死',
      author: 'Andrew Wilkinson',
      summary: '从功能商品化与 AI 入口重构出发，分析软件行业利润池迁移趋势。',
      category: 'article',
      location: 'new',
      wordCount: 1500,
      readingTime: '6 mins',
      readingProgress: 0.0,
      lastActivityAt: '2026-12-06T00:00:00Z',
      highlightsCount: 0,
      hasBody: true,
      hasBlog: false,
      hasSubtitles: false,
      tags: ['商业模式', 'AI趋势', '软件经济'],
    );

    const p1 = '在创办 OpenRouter 之前，Alex Atallah 最广为人知的身份是 OpenSea 联合创始人。';
    const p2 = '软件行业正在经历前所未有的估值重构。';
    final seededFull = DocumentFull(
      meta: doc1Meta,
      plainText: p1,
      blocks: const [
        ArticleBlockModel(
          kind: 'paragraph',
          text: p1,
          charStart: 0,
          charEnd: p1.length,
        ),
      ],
      blogBlocks: const [],
      highlights: const [],
      hasNoiseHint: false,
      cleanedRemovedCount: 18,
    );
    final seededFull2 = DocumentFull(
      meta: doc2Meta,
      plainText: p2,
      blocks: const [
        ArticleBlockModel(
          kind: 'paragraph',
          text: p2,
          charStart: 0,
          charEnd: p2.length,
        ),
      ],
      blogBlocks: const [],
      highlights: const [],
    );

    late _SeededActiveDocumentNotifier activeNotifier;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreBootstrapProvider.overrideWith((ref) async => {'ok': true}),
          libraryStatsProvider.overrideWith(
            (ref) async => const LibraryStats(
              totalDocuments: 2,
              totalHighlights: 2,
              totalTags: 0,
            ),
          ),
          tagStatsProvider.overrideWith((ref) async => const []),
          documentListProvider.overrideWith(
            (ref) => _SeededDocumentListNotifier(ref, const [doc1Meta, doc2Meta]),
          ),
          activeDocumentProvider.overrideWith((ref) {
            activeNotifier = _SeededActiveDocumentNotifier(
              ref,
              {
                'woshipm_doc_1': seededFull,
                'doc_clean_2': seededFull2,
              },
            );
            return activeNotifier;
          }),
        ],
        child: const MediaQuery(
          data: MediaQueryData(size: Size(1360, 900)),
          child: ReaderQApp(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    // 1. Before opening an article on `探索` (`home`), weekday & exhibition header are visible
    expect(find.byType(HomeFeedView), findsOneWidget);
    expect(find.textContaining('今天 · 星期'), findsOneWidget);

    // 2. Open article -> weekday & masterpiece header hide; left pane switches to `HomeReadingCompanionPane`!
    await activeNotifier.selectDocument('woshipm_doc_1');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.byType(HomeFeedView), findsNothing);
    expect(find.textContaining('今天 · 星期'), findsNothing);
    expect(find.byKey(const ValueKey('home_reading_companion_pane')), findsOneWidget);
    expect(find.byType(ReadingCompanionArticleTile), findsNWidgets(2));
    // Cluttered dark `正在阅读` top pill removed in favor of calm elevated highlight card!
    expect(find.text('正在阅读'), findsNothing);

    // 3. Superhuman-style unified two-pane rounded reading sheet (`UnifiedTwoPaneReadingSheet`):
    // - Both left header and right toolbar live inside ONE unified sheet with exact matching top/bottom Y
    //   separated only by a 1px vertical hairline!
    // - First article row starts strictly below the continuous horizontal header divider (`>= bottom + 2.0`).
    // - Unselected rows are 100% cardless (zero `FrostedGlassSurface` boxes), while the selected row renders
    //   a calm elevated warm-accent highlight block symmetrically inset inside the left pane!
    final unifiedSheetFinder =
        find.byKey(const ValueKey('unified_docked_reading_paper'));
    expect(unifiedSheetFinder, findsOneWidget);
    expect(
      find.descendant(
        of: unifiedSheetFinder,
        matching: find.byKey(const ValueKey('home_reading_companion_pane')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: unifiedSheetFinder,
        matching: find.byKey(const ValueKey('frosted_reading_scroll_sheet')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('home_reading_companion_pane')),
        matching: find.byType(FrostedGlassSurface),
      ),
      findsNothing,
    );

    final leftHeaderRect = tester.getRect(
      find.byKey(const ValueKey('home_companion_header_bar')),
    );
    final rightToolbarRect = tester.getRect(
      find.byKey(const ValueKey('reader_sticky_toolbar')),
    );
    expect(leftHeaderRect.top, closeTo(rightToolbarRect.top, 0.5));
    expect(leftHeaderRect.bottom, closeTo(rightToolbarRect.bottom, 0.5));
    expect(leftHeaderRect.width, closeTo(420.0, 1.0));
    expect(rightToolbarRect.left - leftHeaderRect.right, closeTo(1.0, 0.5));
    // Official Readwise Reader elements inside unified compact 3-line rows:
    // clean 1-line summary excerpt, author, remaining reading time, and budgeted inline tag pills!
    expect(find.textContaining('深入访谈 OpenRouter 联合创始人'), findsOneWidget);
    expect(find.textContaining('Z Finance'), findsWidgets);
    expect(find.textContaining('4min left'), findsOneWidget);
    expect(find.text('AI'), findsOneWidget);
    expect(find.text('商业模式'), findsOneWidget);

    final selectedSurfaceFinder =
        find.byKey(const ValueKey('companion_selected_surface_woshipm_doc_1'));
    final selectedSurfaceRect = tester.getRect(selectedSurfaceFinder);
    final unselectedSurfaceFinder =
        find.byKey(const ValueKey('companion_unselected_surface_doc_clean_2'));
    final unselectedSurfaceRect = tester.getRect(unselectedSurfaceFinder);
    // Reading progress bar sits INSIDE both selected & unselected cards (always visible, never hidden on active row!)
    expect(
      find.descendant(
        of: selectedSurfaceFinder,
        matching: find.byKey(const ValueKey('companion_progress_bar_woshipm_doc_1')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: unselectedSurfaceFinder,
        matching: find.byKey(const ValueKey('companion_progress_bar_doc_clean_2')),
      ),
      findsOneWidget,
    );
    expect(
      selectedSurfaceRect.top,
      greaterThanOrEqualTo(rightToolbarRect.bottom + 2.0),
    );
    expect(selectedSurfaceRect.right, closeTo(leftHeaderRect.right - 8.0, 0.5));
    expect(
      unselectedSurfaceRect.right,
      closeTo(leftHeaderRect.right - 8.0, 0.5),
    );

    final selectedContainer =
        tester.widget<AnimatedContainer>(selectedSurfaceFinder);
    final selectedDeco = selectedContainer.decoration! as BoxDecoration;
    expect(selectedDeco.color, isNot(equals(Colors.transparent)));

    final unselectedContainer =
        tester.widget<AnimatedContainer>(unselectedSurfaceFinder);
    final unselectedDeco = unselectedContainer.decoration! as BoxDecoration;
    expect(unselectedDeco.color, equals(Colors.transparent));

    // 3b. Compact 3-line height (<= 96px matching 54x54 cover) + 0.000px hover jitter
    // + 400ms dwell floating preview card beside the hovered row!
    final firstTileFinder =
        find.byKey(const ValueKey('home_companion_woshipm_doc_1'));
    final secondTileFinder =
        find.byKey(const ValueKey('home_companion_doc_clean_2'));
    final idleFirstRect = tester.getRect(firstTileFinder);
    final idleSecondRect = tester.getRect(secondTileFinder);
    final idleUnselectedSurfaceHeight = unselectedSurfaceRect.height;
    expect(idleFirstRect.height, inInclusiveRange(104.0, 120.0));
    expect(idleSecondRect.height, inInclusiveRange(104.0, 120.0));

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await tester.pump();
    await mouse.moveTo(idleSecondRect.center);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));

    final hoveredSecondRect = tester.getRect(secondTileFinder);
    final hoveredUnselectedSurfaceRect =
        tester.getRect(unselectedSurfaceFinder);
    expect(hoveredSecondRect.height, closeTo(idleSecondRect.height, 0.01));
    expect(hoveredSecondRect.top, closeTo(idleSecondRect.top, 0.01));
    expect(
      hoveredUnselectedSurfaceRect.height,
      closeTo(idleUnselectedSurfaceHeight, 0.01),
    );
    final hoveredContainer =
        tester.widget<AnimatedContainer>(unselectedSurfaceFinder);
    final hoveredDeco = hoveredContainer.decoration! as BoxDecoration;
    expect(hoveredDeco.color, isNot(equals(Colors.transparent)));
    expect(
      find.byKey(const ValueKey('companion_hover_actions_doc_clean_2')),
      findsOneWidget,
    );
    // Before 400ms dwell completes, preview popover MUST NOT flash during quick sweeps!
    final previewCardFinder =
        find.byKey(const ValueKey('companion_hover_preview_card_doc_clean_2'));
    expect(previewCardFinder, findsNothing);

    // After >= 400ms dwell, frosted hover preview card appears cleanly to the right of the tile
    // with full metadata (word count, summary, tags) and STILL 0.000px list row jitter!
    await tester.pump(const Duration(milliseconds: 220));
    await tester.pump(const Duration(milliseconds: 180));
    expect(previewCardFinder, findsOneWidget);
    final previewRect = tester.getRect(previewCardFinder);
    expect(previewRect.left, greaterThanOrEqualTo(hoveredSecondRect.right));
    expect(
      find.descendant(
        of: previewCardFinder,
        matching: find.textContaining('1.5k 字'),
      ),
      findsOneWidget,
    );
    // All unwrapped tags (including ones elided on the compact 1-line row) appear in full inside hover card!
    expect(
      find.descendant(
        of: previewCardFinder,
        matching: find.text('软件经济'),
      ),
      findsOneWidget,
    );
    expect(
      tester.getRect(secondTileFinder).height,
      closeTo(idleSecondRect.height, 0.01),
    );

    await mouse.moveTo(Offset.zero);
    await mouse.removePointer();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(previewCardFinder, findsNothing);

    // 3c. Switching selection between articles MUST also produce 0.000px vertical jitter!
    await activeNotifier.selectDocument('doc_clean_2');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    final afterSelectFirstRect = tester.getRect(firstTileFinder);
    final afterSelectSecondRect = tester.getRect(secondTileFinder);
    expect(afterSelectFirstRect.height, closeTo(idleFirstRect.height, 0.01));
    expect(afterSelectFirstRect.top, closeTo(idleFirstRect.top, 0.01));
    expect(afterSelectSecondRect.height, closeTo(idleSecondRect.height, 0.01));
    expect(afterSelectSecondRect.top, closeTo(idleSecondRect.top, 0.01));

    // Switch back to `woshipm_doc_1` for noise-cleaning verification
    await activeNotifier.selectDocument('woshipm_doc_1');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    // 4. Tap `净化正文` capsule -> switches to `已净 18 处` + shows inline purified banner; tap again toggles back!
    final cleanBtn = find.byKey(const ValueKey('reader_clean_noise_btn'));
    expect(cleanBtn, findsOneWidget);
    expect(find.text('净化正文'), findsOneWidget);

    await tester.tap(cleanBtn);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(activeNotifier.state.doc!.isCleaned, isTrue);
    expect(find.text('已净 18 处'), findsOneWidget);
    expect(find.byKey(const ValueKey('reader_inline_clean_banner')), findsOneWidget);

    await tester.tap(cleanBtn);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(activeNotifier.state.doc!.isCleaned, isFalse);
    expect(find.text('恢复纯净版'), findsOneWidget);
  });

  test('Highlight create/update/delete roll back optimistic state immediately on persistence failure', () async {
    final existingHl = HighlightItem(
      id: 'hl_existing_1',
      documentId: 'doc_rollback_1',
      text: 'Alex Atallah：同一个模型由不同服务商部署，效果也会明显不同。',
      note: '原批注',
      color: 'yellow',
      locationStart: 0,
      locationEnd: 33,
      createdAt: '2026-12-07T09:00:00Z',
      tags: const ['readerq'],
    );
    final meta = DocumentMeta(
      id: 'doc_rollback_1',
      title: '对话OpenRouter CEO',
      author: 'Z Finance',
      category: 'article',
      location: 'new',
      siteName: 'woshipm.com',
      wordCount: 987,
      readingTime: '4 mins',
      createdAt: '2026-12-07T08:00:00Z',
      readingProgress: 0.25,
      highlightsCount: 1,
      lastHighlightedAt: '2026-12-07T09:00:00Z',
      lastActivityAt: '2026-12-07T09:00:00Z',
      hasBody: true,
      hasBlog: false,
      hasSubtitles: false,
      tags: const ['智能路由'],
    );
    final fullDoc = DocumentFull(
      meta: meta,
      plainText:
          'Alex Atallah：同一个模型由不同服务商部署，效果也会明显不同。\n\nHarry Stebbings：一个Token并不等于另一个Token。\n\nAlex Atallah：我认同。OpenRouter会帮助用户发现更好的服务商。',
      blocks: const [
        ArticleBlockModel(
          kind: 'paragraph',
          text: 'Alex Atallah：同一个模型由不同服务商部署，效果也会明显不同。',
          charStart: 0,
          charEnd: 33,
        ),
        ArticleBlockModel(
          kind: 'paragraph',
          text: 'Harry Stebbings：一个Token并不等于另一个Token。',
          charStart: 35,
          charEnd: 70,
        ),
        ArticleBlockModel(
          kind: 'paragraph',
          text: 'Alex Atallah：我认同。OpenRouter会帮助用户发现更好的服务商。',
          charStart: 72,
          charEnd: 112,
        ),
      ],
      blogBlocks: const [],
      highlights: [existingHl],
    );

    final container = ProviderContainer(
      overrides: [
        documentListProvider.overrideWith(
          (ref) => _SeededDocumentListNotifier(ref, [meta]),
        ),
        activeDocumentProvider.overrideWith(
          (ref) => _FailingBridgeActiveDocumentNotifier(
            ref,
            fullDoc,
            failMethods: const {
              'create_highlight',
              'update_highlight',
              'delete_highlight',
            },
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    final notifier = container.read(activeDocumentProvider.notifier);

    // 1. Failing createHighlight must roll back the optimistic highlight & restore highlightsCount to 1!
    await expectLater(
      () => notifier.createHighlight(
        text: 'Harry Stebbings：一个Token并不等于另一个Token。\n\nAlex Atallah：我认同。OpenRouter会帮助用户发现更好的服务商。',
        color: 'yellow',
        locationStart: 35,
        locationEnd: 112,
      ),
      throwsA(isA<StateError>()),
    );
    final afterCreateFail = container.read(activeDocumentProvider).doc!;
    expect(afterCreateFail.highlights.length, 1);
    expect(afterCreateFail.highlights.first.id, 'hl_existing_1');
    expect(afterCreateFail.meta.highlightsCount, 1);
    expect(
      container.read(documentListProvider).items.first.highlightsCount,
      1,
    );

    // 2. Failing updateHighlight must restore original note & color!
    await expectLater(
      () => notifier.updateHighlight(
        highlightId: 'hl_existing_1',
        note: '错误的新批注',
        color: 'pink',
        tags: const ['broken'],
      ),
      throwsA(isA<StateError>()),
    );
    final afterUpdateFail = container.read(activeDocumentProvider).doc!;
    expect(afterUpdateFail.highlights.first.note, '原批注');
    expect(afterUpdateFail.highlights.first.color, 'yellow');

    // 3. Failing deleteHighlight must restore the highlight & highlightsCount!
    await expectLater(
      () => notifier.deleteHighlight('hl_existing_1'),
      throwsA(isA<StateError>()),
    );
    final afterDeleteFail = container.read(activeDocumentProvider).doc!;
    expect(afterDeleteFail.highlights.length, 1);
    expect(afterDeleteFail.highlights.first.id, 'hl_existing_1');
    expect(afterDeleteFail.meta.highlightsCount, 1);
  });

  testWidgets(
      'BlockMarginWorkCapsule stays non-selectable in both collapsed and expanded states so multi-paragraph highlight skips green insight text',
      (WidgetTester tester) async {
    const blocks = [
      ArticleBlockModel(
        kind: 'paragraph',
        text: 'Harry Stebbings：Fireworks的Lin曾纠正我：“一个Token并不等于另一个Token。”',
        charStart: 0,
        charEnd: 56,
      ),
      ArticleBlockModel(
        kind: 'paragraph',
        text: 'Alex Atallah：我认同。OpenRouter会帮助用户发现更好的服务商。',
        charStart: 58,
        charEnd: 99,
      ),
    ];
    const annotation = BlockWorkAnnotationModel(
      blockIndex: 1,
      topicId: 'topic_routing',
      topicTitle: '智能路由',
      badgeLabel: '实验启发',
      insight: '可以在基准评测里记录不同供应商的吞吐与首字延迟方差。',
      quoteSnippet: 'Alex Atallah：我认同。',
    );
    final palette = ReaderPalette.of('sepia');

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: SelectionArea(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(blocks[0].text),
                  BlockMarginWorkCapsule(
                    annotation: annotation,
                    block: blocks[1],
                    palette: palette,
                  ),
                  Text(blocks[1].text),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // Expanded by default: BOTH header and green insight body must live inside SelectionContainer.disabled (registrar == null)
    final pillFinder = find.text('实验启发 · 智能路由');
    expect(pillFinder, findsOneWidget);
    final insightBodyFinder =
        find.text('可以在基准评测里记录不同供应商的吞吐与首字延迟方差。');
    expect(insightBodyFinder, findsOneWidget);

    final expandedDisabledContainer = tester.widget<SelectionContainer>(
      find
          .ancestor(
            of: insightBodyFinder,
            matching: find.byType(SelectionContainer),
          )
          .first,
    );
    expect(expandedDisabledContainer.registrar, isNull);

    // Collapse green insight box and verify collapsed pill is ALSO excluded from SelectionArea
    await tester.tap(pillFinder);
    await tester.pumpAndSettle();
    expect(insightBodyFinder, findsNothing);
    final disabledContainerFinder = find.ancestor(
      of: pillFinder,
      matching: find.byType(SelectionContainer),
    );
    expect(disabledContainerFinder, findsWidgets);
    final collapsedContainer =
        tester.widget<SelectionContainer>(disabledContainerFinder.first);
    expect(collapsedContainer.registrar, isNull);

    // Multi-paragraph selection concatenated across the skipped green capsule resolves cleanly
    final resolved = DocumentHighlightAnchorMap.resolveSelectionAcrossAstBlocks(
      blocks: blocks,
      plainText: '${blocks[0].text}\n\n${blocks[1].text}',
      snippet: '${blocks[0].text}${blocks[1].text}',
    );
    expect(resolved.firstBlockIdx, 0);
    expect(resolved.lastBlockIdx, 1);
    expect(resolved.start, 0);
    expect(resolved.end, 99);
  });

  testWidgets(
      'iPhone duo top bar defaults to 原文精读/AI博客/听书 only, pin buttons in ReadingMoreGridSheet live-toggle top bar and hide bar at 0 pins',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(951, 669);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final meta = DocumentMeta(
      id: 'doc_pin_test',
      title: '可定制置顶顶部栏测试文章',
      author: 'ReaderQ',
      category: 'article',
      location: 'new',
      siteName: 'woshipm.com',
      wordCount: 800,
      readingTime: '3 mins',
      createdAt: '2026-12-08T08:00:00Z',
      readingProgress: 0.2,
      highlightsCount: 0,
      lastHighlightedAt: '',
      lastActivityAt: '2026-12-08T08:00:00Z',
      hasBody: true,
      hasBlog: true,
      hasSubtitles: false,
      tags: const ['效率'],
    );
    final fullDoc = DocumentFull(
      meta: meta,
      plainText: '正文测试段落。',
      blocks: const [
        ArticleBlockModel(
          kind: 'paragraph',
          text: '正文测试段落。',
          charStart: 0,
          charEnd: 7,
        ),
      ],
      blogBlocks: const [
        ArticleBlockModel(
          kind: 'paragraph',
          text: 'AI 博客段落。',
          charStart: 0,
          charEnd: 8,
        ),
      ],
      highlights: const [],
    );

    late WidgetRef capturedRef;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          duoShellStateProvider.overrideWith(
            (ref) => const DuoShellState(
              isVerticalBarActive: true,
              verticalBarEdge: 'trailing',
              isUnfolded: true,
              sceneWidth: 951,
              sceneHeight: 669,
            ),
          ),
          documentListProvider.overrideWith(
            (ref) => _SeededDocumentListNotifier(ref, [meta]),
          ),
          activeDocumentProvider.overrideWith(
            (ref) => _SeededActiveDocumentNotifier(ref, {meta.id: fullDoc}),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) {
                capturedRef = ref;
                return const NativeReadingPane(hideTopToolbar: true);
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await capturedRef.read(activeDocumentProvider.notifier).selectDocument(meta.id);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // 1. Default iPhone duo top bar shows ONLY 3 items: 精读, AI博客, 听书 (no 原网页/划线/净化/闯关/归档/AI笔记!)
    expect(find.byKey(const ValueKey('duo_pinned_quick_capsule_bar')), findsOneWidget);
    expect(find.byKey(const ValueKey('top_pinned_view_reader')), findsOneWidget);
    expect(find.byKey(const ValueKey('top_pinned_view_blog')), findsOneWidget);
    expect(find.byKey(const ValueKey('top_pinned_tts')), findsOneWidget);
    expect(find.byKey(const ValueKey('top_pinned_view_web')), findsNothing);
    expect(find.byKey(const ValueKey('top_pinned_picker')), findsNothing);
    expect(find.byKey(const ValueKey('duo_reader_clean_noise_btn')), findsNothing);
    expect(find.byKey(const ValueKey('top_pinned_archive')), findsNothing);
    expect(find.byKey(const ValueKey('top_pinned_notebook')), findsNothing);

    // 2. Open ReadingMoreGridSheet and tap pin on `归档本文` & `智能净化` -> stays open & top bar updates live!
    unawaited(
      showReadingMoreGridSheet(
        context: tester.element(find.byType(NativeReadingPane)),
        ref: capturedRef,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.textContaining('已置顶 3 项'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('more_grid_pin_archive')));
    await tester.pump();
    expect(find.textContaining('已置顶 4 项'), findsOneWidget);
    expect(find.byKey(const ValueKey('top_pinned_archive')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('more_grid_pin_clean_noise')));
    await tester.pump();
    expect(find.textContaining('已置顶 5 项'), findsOneWidget);
    expect(find.byKey(const ValueKey('duo_reader_clean_noise_btn')), findsOneWidget);

    // 3. Unpin all 5 items -> top bar collapses completely so 100% space goes to reading!
    for (final id in const [
      'archive',
      'clean_noise',
      'tts',
      'view_reader',
      'view_blog',
    ]) {
      final pinFinder = find.byKey(ValueKey('more_grid_pin_$id'));
      await tester.ensureVisible(pinFinder);
      await tester.pump();
      await tester.tap(pinFinder);
      await tester.pump();
    }
    expect(find.textContaining('已置顶 0 项'), findsOneWidget);
    expect(find.byKey(const ValueKey('duo_pinned_quick_capsule_bar')), findsNothing);

    // 4. Tap `恢复默认` -> instantly restores the 3 compact default actions!
    final resetFinder = find.byKey(const ValueKey('more_grid_reset_pins'));
    await tester.ensureVisible(resetFinder);
    await tester.pump();
    await tester.tap(resetFinder);
    await tester.pump();
    expect(find.textContaining('已置顶 3 项'), findsOneWidget);
    expect(find.byKey(const ValueKey('top_pinned_view_reader')), findsOneWidget);
    expect(find.byKey(const ValueKey('top_pinned_view_blog')), findsOneWidget);
    expect(find.byKey(const ValueKey('top_pinned_tts')), findsOneWidget);
    expect(find.byKey(const ValueKey('top_pinned_archive')), findsNothing);

    // Close dialog cleanly
    Navigator.of(tester.element(find.byType(NativeReadingPane)), rootNavigator: true).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
  });

  testWidgets(
      '5+ paragraph selection uses 1600px cacheExtent and safe toolbar positioning never crashes or overflows right bar on iPhone duo',
      (WidgetTester tester) async {
    // 1. Verify geometry solver for short, scrolled-top, full-screen 5+ paragraph, and NaN anchors
    const overlaySize = Size(393, 852);
    const childSize = Size(290, 68);
    // iPhone duo safe bounds (reserving 76pt right vertical bar + 10pt margin = right edge 307)
    const duoSafeBounds = Rect.fromLTRB(10, 108, 307, 816);

    // 1a. Short selection -> above anchor
    final shortPos = computeSafeSelectionToolbarPosition(
      anchorAbove: const Offset(150, 320),
      anchorBelow: const Offset(150, 360),
      overlaySize: overlaySize,
      childSize: childSize,
      safeBounds: duoSafeBounds,
    );
    expect(shortPos.dy, closeTo(320 - 68 - 8, 0.01));
    expect(shortPos.dx + childSize.width, lessThanOrEqualTo(duoSafeBounds.right));

    // 1b. Start scrolled off-screen (-400), end visible at y=500 -> docks cleanly below end anchor
    final midPos = computeSafeSelectionToolbarPosition(
      anchorAbove: const Offset(150, -400),
      anchorBelow: const Offset(150, 500),
      overlaySize: overlaySize,
      childSize: childSize,
      safeBounds: duoSafeBounds,
    );
    expect(midPos.dy, closeTo(510, 0.01));
    expect(midPos.dx + childSize.width, lessThanOrEqualTo(duoSafeBounds.right));

    // 1c. 5+ paragraphs spanning entire viewport (-500..960) -> docks cleanly at bottom-safe thumb zone!
    final fullScreenPos = computeSafeSelectionToolbarPosition(
      anchorAbove: const Offset(150, -500),
      anchorBelow: const Offset(150, 960),
      overlaySize: overlaySize,
      childSize: childSize,
      safeBounds: duoSafeBounds,
    );
    expect(fullScreenPos.dy, greaterThanOrEqualTo(duoSafeBounds.top));
    expect(fullScreenPos.dy + childSize.height, lessThanOrEqualTo(duoSafeBounds.bottom));
    expect(fullScreenPos.dy, greaterThan(650)); // Bottom thumb zone!
    expect(fullScreenPos.dx, greaterThanOrEqualTo(duoSafeBounds.left));
    expect(fullScreenPos.dx + childSize.width, lessThanOrEqualTo(duoSafeBounds.right));

    // 1d. NaN / non-finite anchors -> still docks safely at bottom thumb zone without throwing!
    final nanPos = computeSafeSelectionToolbarPosition(
      anchorAbove: const Offset(double.nan, double.infinity),
      anchorBelow: const Offset(double.negativeInfinity, double.nan),
      overlaySize: overlaySize,
      childSize: childSize,
      safeBounds: duoSafeBounds,
    );
    expect(nanPos.dx.isFinite, isTrue);
    expect(nanPos.dy.isFinite, isTrue);
    expect(nanPos.dy + childSize.height, lessThanOrEqualTo(duoSafeBounds.bottom));

    // 2. Verify NativeReadingPane CustomScrollView sets cacheExtent >= 1600 to keep 5+ paragraphs alive!
    final blocks = List<ArticleBlockModel>.generate(
      12,
      (i) => ArticleBlockModel(
        kind: 'paragraph',
        text: '第 ${i + 1} 段：这是用于验证跨 5 个以上段落划线不会触发卸载空指针灰屏的正文内容。',
        charStart: i * 40,
        charEnd: i * 40 + 36,
      ),
    );
    final meta = DocumentMeta(
      id: 'doc_long_sel',
      title: '长文跨多段划线测试',
      author: 'ReaderQ',
      category: 'article',
      location: 'new',
      siteName: 'woshipm.com',
      wordCount: 1500,
      readingTime: '5 mins',
      createdAt: '2026-12-08T10:00:00Z',
      readingProgress: 0.1,
      highlightsCount: 0,
      lastHighlightedAt: '',
      lastActivityAt: '2026-12-08T10:00:00Z',
      hasBody: true,
      hasBlog: false,
      hasSubtitles: false,
      tags: const [],
    );
    final fullDoc = DocumentFull(
      meta: meta,
      plainText: blocks.map((b) => b.text).join('\n\n'),
      blocks: blocks,
      blogBlocks: const [],
      highlights: const [],
    );

    late WidgetRef capturedRef;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          duoShellStateProvider.overrideWith(
            (ref) => const DuoShellState(
              isVerticalBarActive: true,
              verticalBarEdge: 'trailing',
              isUnfolded: false,
              sceneWidth: 393,
              sceneHeight: 852,
            ),
          ),
          documentListProvider.overrideWith(
            (ref) => _SeededDocumentListNotifier(ref, [meta]),
          ),
          activeDocumentProvider.overrideWith(
            (ref) => _SeededActiveDocumentNotifier(ref, {meta.id: fullDoc}),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) {
                capturedRef = ref;
                return const NativeReadingPane(hideTopToolbar: true);
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await capturedRef.read(activeDocumentProvider.notifier).selectDocument(meta.id);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    final scrollView = tester.widget<CustomScrollView>(
      find.descendant(
        of: find.byType(NativeReadingPane),
        matching: find.byType(CustomScrollView),
      ),
    );
    expect(scrollView.cacheExtent, greaterThanOrEqualTo(1600.0));
  });

  testWidgets(
      'TTS renders distinct Acoustic Spotlight card on active block, detaches follow on manual scroll, resumes on TTS bar tap, and sidebar uses ReaderQ brand icon',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final blocks = List<ArticleBlockModel>.generate(
      14,
      (i) => ArticleBlockModel(
        kind: 'paragraph',
        text: '第 ${i + 1} 段正文：用于测试声波聚焦朗读高亮卡片、手动滑动暂离跟读与控制条一键恢复跟读功能。',
        charStart: i * 45,
        charEnd: i * 45 + 42,
      ),
    );
    final meta = DocumentMeta(
      id: 'doc_tts_spotlight',
      title: '朗读聚焦与跟读控制测试',
      author: 'ReaderQ',
      category: 'article',
      location: 'new',
      siteName: 'woshipm.com',
      wordCount: 1600,
      readingTime: '6 mins',
      createdAt: '2026-12-08T10:30:00Z',
      readingProgress: 0.1,
      highlightsCount: 0,
      lastHighlightedAt: '',
      lastActivityAt: '2026-12-08T10:30:00Z',
      hasBody: true,
      hasBlog: false,
      hasSubtitles: false,
      tags: const [],
    );
    final fullDoc = DocumentFull(
      meta: meta,
      plainText: blocks.map((b) => b.text).join('\n\n'),
      blocks: blocks,
      blogBlocks: const [],
      highlights: const [],
    );

    final ttsCtrl = TtsAudiobookController();
    addTearDown(ttsCtrl.dispose);

    late WidgetRef capturedRef;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreBootstrapProvider.overrideWith((ref) async => {'ok': true}),
          ttsControllerProvider.overrideWith((ref) => ttsCtrl),
          documentListProvider.overrideWith(
            (ref) => _SeededDocumentListNotifier(ref, [meta]),
          ),
          activeDocumentProvider.overrideWith(
            (ref) => _SeededActiveDocumentNotifier(ref, {meta.id: fullDoc}),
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

    // 1. Sidebar top-left logo uses official ReaderQ brand icon image instead of plain 'Q' text!
    final logoBtn = find.byKey(const ValueKey('sidebar_brand_logo_btn'));
    expect(logoBtn, findsOneWidget);
    final logoImage = tester.widget<Image>(
      find.descendant(of: logoBtn, matching: find.byType(Image)),
    );
    expect(
      (logoImage.image as AssetImage).assetName,
      equals('assets/brand/readerq_icon.png'),
    );

    // 2. Open document in library tab and activate TTS on block 1 (`第 2 段`)
    capturedRef.read(workspaceFilterProvider.notifier).state =
        const WorkspaceFilter(navTab: 'library', location: 'all');
    await capturedRef.read(activeDocumentProvider.notifier).selectDocument(meta.id);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    ttsCtrl.value = TtsPlaybackState(
      isPlaying: true,
      isBuffering: false,
      documentId: meta.id,
      documentTitle: meta.title,
      sourceMode: 'reader',
      currentBlockIndex: 1,
      totalBlocks: blocks.length,
      speed: 1.0,
      activeProvider: 'edge',
      activeVoice: 'zh-CN-XiaoxiaoNeural',
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // Distinct Acoustic Spotlight card renders on block 1 with non-selectable `正在朗读 · 第 2 段` badge!
    final spotlightFinder =
        find.byKey(const ValueKey('tts_speaking_spotlight_block_1'));
    expect(spotlightFinder, findsOneWidget);
    final badgeFinder = find.text('正在朗读 · 第 2 段');
    expect(badgeFinder, findsOneWidget);
    final badgeSelectionContainer = tester.widget<SelectionContainer>(
      find.ancestor(of: badgeFinder, matching: find.byType(SelectionContainer)).first,
    );
    expect(badgeSelectionContainer.registrar, isNull);
    expect(capturedRef.read(ttsFollowScrollActiveProvider), isTrue);
    expect(find.byKey(const ValueKey('floating_tts_refocus_btn')), findsNothing);

    // 3. Manual scroll gesture detaches TTS follow and lights up `回跟读` on the floating control bar!
    final readerScroll = find.descendant(
      of: find.byType(NativeReadingPane),
      matching: find.byType(CustomScrollView),
    );
    await tester.drag(readerScroll, const Offset(0, -240));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));

    expect(capturedRef.read(ttsFollowScrollActiveProvider), isFalse);
    final refocusBtn = find.byKey(const ValueKey('floating_tts_refocus_btn'));
    expect(refocusBtn, findsOneWidget);

    // 4. Tap `回跟读` on the floating TTS control bar -> immediately re-engages follow & fires refocus!
    final prevTick = capturedRef.read(ttsRefocusRequestProvider);
    await tester.tap(refocusBtn);
    await tester.pumpAndSettle();

    expect(capturedRef.read(ttsFollowScrollActiveProvider), isTrue);
    expect(capturedRef.read(ttsRefocusRequestProvider), greaterThan(prevTick));
    expect(find.byKey(const ValueKey('floating_tts_refocus_btn')), findsNothing);
  });

  test('ArticleTagRecommender & formatSummaryBlocks produce clean structured recommendations and paragraphs', () {
    const denseSummary =
        '10 月 10 日消息，阶跃星辰最新旗舰基座模型 Step 5 Preview 登顶 OpenRouter Trending 榜，并位列日榜全球第二，成为近期全球开发者社区最受关注的旗舰模型之一。据官方消息，这款模型即将于 10 月 15 日正式开源。（OpenRouter LLM 排行榜 Trending 榜单最新结果）（OpenRouter LLM 排行榜日榜最新结果）作为面向全球开发者的大模型聚合平台，OpenRouter 汇集了全球前沿推理服务商。它在推理延迟与吞吐稳定性上提供了直接的评测基准。模型采用稀疏 MoE 架构，兼顾速度与性价比。';

    final blocks = formatSummaryBlocks(denseSummary);
    expect(blocks.length, greaterThanOrEqualTo(4));
    expect(
      blocks.where((b) => b.kind == SummaryBlockKind.caption).length,
      equals(2),
    );
    expect(
      blocks.where((b) => b.kind == SummaryBlockKind.paragraph).length,
      greaterThanOrEqualTo(2),
    );

    final doc = DocumentFull(
      meta: const DocumentMeta(
        id: 'doc-step5',
        title: '阶跃 Step 5 Preview 登上 OpenRouter 全球第一，10月15日开源！',
        summary: denseSummary,
        author: '雷锋网',
        siteName: 'leiphone.com',
        location: 'feed',
        category: 'rss',
        tags: ['已打标签'],
        wordCount: 820,
        readingProgress: 0.4,
        highlightsCount: 1,
        hasBody: true,
        hasSubtitles: false,
        hasBlog: false,
        lastActivityAt: '2026-12-08T10:00:00Z',
      ),
      plainText:
          '阶跃官方公众号显示，Step 5 Preview 兼顾了旗舰级综合智能、效率与成本。模型采用稀疏 MoE 架构，对 AI编程、软件工程和智能路由做了优化。OpenRouter 路由生态正在加速演进。',
      blocks: const [
        ArticleBlockModel(
          kind: 'heading',
          text: '开源模型与智能路由的新基准',
          charStart: 0,
          charEnd: 12,
        ),
      ],
      blogBlocks: const [],
      highlights: const [
        HighlightItem(
          id: 'hl-step5-1',
          documentId: 'doc-step5',
          text: 'Step 5 Preview 登榜',
          note: '',
          color: 'yellow',
          tags: ['模型评测', '已打标签'],
          createdAt: '2026-12-08T10:00:00Z',
        ),
      ],
    );

    final libraryTags = const [
      TagStat(
        key: 'openrouter',
        name: 'OpenRouter',
        documentCount: 8,
        highlightCount: 3,
        totalCount: 11,
      ),
      TagStat(
        key: 'ai',
        name: 'AI',
        documentCount: 40,
        highlightCount: 12,
        totalCount: 52,
      ),
    ];
    final workTopics = const [
      WorkTopicModel(
        id: 'wt-1',
        title: '智能路由',
        description: '大模型路由与推理优化',
        keywords: ['OpenRouter', '推理服务商'],
        status: 'active',
        updatedAt: '2026-12-08T00:00:00Z',
      ),
    ];

    final bundle = ArticleTagRecommender.recommendLocal(
      doc: doc,
      libraryTags: libraryTags,
      workTopics: workTopics,
    );

    // Excludes already-applied tag
    expect(
      [...bundle.existingTags, ...bundle.newTags].map((e) => e.tag),
      isNot(contains('已打标签')),
    );
    // Includes existing library / highlight tags
    expect(
      bundle.existingTags.map((e) => e.tag),
      containsAll(['模型评测', 'OpenRouter']),
    );
    // Includes fresh suggested tags (e.g. work topic / MoE / 开源模型 / Step 5)
    expect(bundle.newTags, isNotEmpty);
    expect(
      bundle.newTags.map((e) => e.tag),
      anyOf(contains('智能路由'), contains('MoE'), contains('开源模型')),
    );

    // AI JSON parser handles fenced JSON cleanly
    final parsedAi = ArticleTagRecommender.parseAiTagResponse(
      content: '```json\n{"existing":["OpenRouter"],"new_tags":["稀疏MoE","阶跃星辰"]}\n```',
      appliedTags: const ['已打标签'],
      libraryTags: libraryTags,
    );
    expect(parsedAi.existingTags.map((e) => e.tag), contains('OpenRouter'));
    expect(parsedAi.newTags.map((e) => e.tag), containsAll(['稀疏MoE', '阶跃星辰']));
  });

  testWidgets(
      'Launch splash omits 10万级 jargon, Compact Settings renders continuous horizontal-bar Scroll-Spy, and Inspector header & smart tags stay uncrowded',
      (WidgetTester tester) async {
    // 1. Launch splash during bootstrap loading has ReaderQ brand icon & zero `10万级` text
    tester.view.physicalSize = const Size(390, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final pendingBootstrap = Completer<Map<String, dynamic>>();
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('test_scope_splash'),
        overrides: [
          coreBootstrapProvider.overrideWith((ref) => pendingBootstrap.future),
        ],
        child: const ReaderQApp(),
      ),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('readerq_launch_splash')), findsOneWidget);
    expect(find.text('ReaderQ'), findsOneWidget);
    expect(find.textContaining('10万级'), findsNothing);

    // Complete bootstrap so timer/future settles cleanly
    pendingBootstrap.complete({'ok': true});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // 2. Compact SettingsView renders top horizontal bar + continuous sections directly (no 2-step tree)
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('test_scope_compact_settings'),
        overrides: [
          coreBootstrapProvider.overrideWith((ref) async => {'ok': true}),
          libraryStatsProvider.overrideWith((ref) async => const LibraryStats(
                totalDocuments: 30029,
                totalHighlights: 27717,
                totalTags: 520,
              )),
        ],
        child: ShadApp(
          home: Scaffold(
            body: SizedBox(
              width: 390,
              height: 780,
              child: const SettingsView(),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.byKey(const ValueKey('compact_continuous_settings')), findsOneWidget);
    expect(find.byKey(const ValueKey('compact_settings_horizontal_tabs')), findsOneWidget);
    expect(find.text('设置目录'), findsNothing);
    // All primary categories appear in the continuous scroll stream without secondary click!
    expect(find.text('同步与离线'), findsWidgets);
    expect(find.text('账号与数据源'), findsWidgets);
    expect(find.text('AI 与模型引擎'), findsWidgets);

    // Tap a horizontal tab pill -> smooth jumps cleanly without exceptions
    final aiTabPill = find.descendant(
      of: find.byKey(const ValueKey('compact_settings_horizontal_tabs')),
      matching: find.text('AI 与模型引擎'),
    );
    expect(aiTabPill, findsOneWidget);
    await tester.tap(aiTabPill);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // 3. InspectorPanels: Desktop compactClose uses icon button (no `返回正文`), renders smart tags + formatted summary
    final infoDoc = DocumentFull(
      meta: const DocumentMeta(
        id: 'doc-inspector-polish',
        title: '阶跃 Step 5 Preview 登上 OpenRouter 全球第一',
        summary:
            '阶跃星辰发布最新模型 Step 5 Preview。该模型登顶 OpenRouter Trending 榜。（OpenRouter 排行榜最新结果）作为面向全球开发者的聚合平台，它显著降低了多模型路由成本。开源社区反响热烈。',
        author: '雷锋网',
        siteName: 'leiphone.com',
        location: 'inbox',
        category: 'rss',
        tags: [],
        wordCount: 520,
        readingProgress: 0.5,
        highlightsCount: 1,
        hasBody: true,
        hasSubtitles: false,
        hasBlog: false,
        lastActivityAt: '2026-12-08T10:00:00Z',
      ),
      plainText: 'Step 5 Preview 采用稀疏 MoE 架构，重点优化 AI编程 与智能路由场景。',
      blocks: const [],
      blogBlocks: const [],
      highlights: const [
        HighlightItem(
          id: 'hl-info-1',
          documentId: 'doc-inspector-polish',
          text: 'Step 5 Preview',
          note: '',
          color: 'yellow',
          tags: ['模型评测'],
          createdAt: '2026-12-08T10:00:00Z',
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('test_scope_inspector_polish'),
        overrides: [
          tagStatsProvider.overrideWith((ref) async => const [
                TagStat(
                  key: 'openrouter',
                  name: 'OpenRouter',
                  documentCount: 12,
                  highlightCount: 4,
                  totalCount: 16,
                ),
              ]),
          activeWorkTopicsListProvider.overrideWith((ref) async => const [
                WorkTopicModel(
                  id: 'wt-route',
                  title: '智能路由',
                  description: '多模型路由',
                  keywords: ['OpenRouter'],
                  status: 'active',
                  updatedAt: '2026-12-08T00:00:00Z',
                ),
              ]),
          cachedDocWorkInsightProvider('doc-inspector-polish')
              .overrideWith((ref) async => null),
          activeDocumentProvider.overrideWith((ref) {
            final n = _SeededActiveDocumentNotifier(
              ref,
              {'doc-inspector-polish': infoDoc},
            );
            n.state = ActiveDocumentState(
              selectedId: 'doc-inspector-polish',
              doc: infoDoc,
              isLoadingBody: false,
            );
            return n;
          }),
        ],
        child: ShadApp(
          home: Scaffold(
            body: SizedBox(
              width: 350,
              height: 780,
              child: InspectorPanels(
                initialTab: 'info',
                compactClose: true,
                onClose: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.byKey(const ValueKey('inspector_compact_close_btn')), findsOneWidget);
    expect(find.text('返回正文'), findsNothing);
    expect(find.byKey(const ValueKey('article_smart_tag_suggestions')), findsOneWidget);
    expect(find.byKey(const ValueKey('article_ai_refine_tags_btn')), findsOneWidget);
    expect(find.text('已有标签推荐'), findsOneWidget);
    expect(find.text('建议新增标签'), findsOneWidget);
    expect(find.byType(FormattedSummaryView), findsOneWidget);

    // Tap suggested existing tag `OpenRouter` -> applied to doc.meta.tags immediately!
    await tester.tap(find.text('OpenRouter'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('#OpenRouter'), findsOneWidget);
  });

  testWidgets(
      'First-class Topic Resonance defaults expanded, opens vertical floating nav with 返回顶部 first & close button, and stays excluded from TTS',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(980, 760);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final blocks = List<ArticleBlockModel>.generate(
      14,
      (i) => ArticleBlockModel(
        kind: 'paragraph',
        text: '第 ${i + 1} 段正文内容：OpenRouter 正在成为多模型智能路由基础设施。',
        charStart: i * 40,
        charEnd: i * 40 + 38,
      ),
    );
    final doc = DocumentFull(
      meta: const DocumentMeta(
        id: 'doc-resonance-firstclass',
        title: '对话 OpenRouter CEO：智能路由演进',
        author: 'Z Finance',
        siteName: 'woshipm.com',
        location: 'new',
        category: 'article',
        tags: [],
        wordCount: 980,
        readingProgress: 0.0,
        highlightsCount: 0,
        hasBody: true,
        hasSubtitles: false,
        hasBlog: false,
        lastActivityAt: '2026-12-08T11:00:00Z',
      ),
      plainText: blocks.map((b) => b.text).join('\n\n'),
      blocks: blocks,
      blogBlocks: const [],
      highlights: const [],
    );

    const insight = DocWorkInsightModel(
      documentId: 'doc-resonance-firstclass',
      profileHash: 'hash_resonance',
      relevanceScore: 96,
      matchedTopics: ['智能路由'],
      topSummary: '为智能路由提供任务分层、服务商动态选择与结果成本评估思路。',
      actionableTakeaway: '建立分任务类型的回放集，对比固定模型与动态路由。',
      blockAnnotations: [
        // Deliberately unsorted to verify automatic reading-order sorting!
        BlockWorkAnnotationModel(
          blockIndex: 10,
          topicId: 't_route',
          topicTitle: '智能路由',
          badgeLabel: '避坑指南',
          insight: '避免仅按单次调用价格决策，需计入失败重试总成本。',
          quoteSnippet: '第 11 段正文内容',
        ),
        BlockWorkAnnotationModel(
          blockIndex: 2,
          topicId: 't_route',
          topicTitle: '智能路由',
          badgeLabel: '架构借鉴',
          insight: '可将任务先分为规划编排与确定性执行两层。',
          quoteSnippet: '第 3 段正文内容',
        ),
      ],
      updatedAt: '2026-12-08T11:00:00Z',
    );

    // 1. TTS queue strictly contains ONLY article body blocks, zero resonance text!
    final ttsQueue = TtsSmartNarratorSanitizer.buildNaturalQueue(doc.blocks);
    final allUtterances = ttsQueue.map((e) => e.utterance).join('\n');
    expect(allUtterances, contains('OpenRouter 正在成为多模型智能路由基础设施'));
    expect(allUtterances, isNot(contains('为智能路由提供任务分层')));
    expect(allUtterances, isNot(contains('避免仅按单次调用价格决策')));
    expect(allUtterances, isNot(contains('可将任务先分为规划编排')));

    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('test_scope_resonance_nav'),
        overrides: [
          activeDocumentProvider.overrideWith((ref) {
            final n = _SeededActiveDocumentNotifier(
              ref,
              {'doc-resonance-firstclass': doc},
            );
            n.state = ActiveDocumentState(
              selectedId: 'doc-resonance-firstclass',
              doc: doc,
              isLoadingBody: false,
            );
            return n;
          }),
        ],
        child: ShadApp(
          home: Scaffold(
            body: NativeReadingPane(
              initialWorkInsight: insight,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));

    // 2. Top TopicResonanceHeaderCard AND inline green BlockMarginWorkCapsule are expanded by default!
    expect(find.byKey(const ValueKey('topic_resonance_header_card')), findsOneWidget);
    expect(find.text('为智能路由提供任务分层、服务商动态选择与结果成本评估思路。'), findsOneWidget);
    expect(find.text('📍 第 3 段 · 架构借鉴'), findsOneWidget);
    expect(find.text('📍 第 11 段 · 避坑指南'), findsOneWidget);
    expect(find.text('可将任务先分为规划编排与确定性执行两层。'), findsOneWidget);

    // Floating vertical nav is hidden until user taps a resonance jump anchor
    expect(find.byKey(const ValueKey('floating_resonance_vertical_nav')), findsNothing);

    // 3. Tap resonance anchor -> opens vertical floating nav with `返回顶部` FIRST + all entries listed!
    await tester.tap(find.text('📍 第 11 段 · 避坑指南'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.byKey(const ValueKey('floating_resonance_vertical_nav')), findsOneWidget);
    final backTopFinder = find.byKey(const ValueKey('resonance_nav_back_to_top'));
    final firstItemFinder = find.byKey(const ValueKey('resonance_nav_item_2'));
    final secondItemFinder = find.byKey(const ValueKey('resonance_nav_item_10'));
    expect(backTopFinder, findsOneWidget);
    expect(firstItemFinder, findsOneWidget);
    expect(secondItemFinder, findsOneWidget);

    // Verify vertical order: 返回顶部 < 第3段 · 架构借鉴 < 第11段 · 避坑指南
    expect(
      tester.getTopLeft(backTopFinder).dy,
      lessThan(tester.getTopLeft(firstItemFinder).dy),
    );
    expect(
      tester.getTopLeft(firstItemFinder).dy,
      lessThan(tester.getTopLeft(secondItemFinder).dy),
    );

    // 4. Tap `返回顶部` -> smoothly returns to top without error; tap `×` -> closes floating nav!
    await tester.tap(backTopFinder);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 360));
    expect(find.byKey(const ValueKey('floating_resonance_vertical_nav')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('resonance_vertical_nav_close_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.byKey(const ValueKey('floating_resonance_vertical_nav')), findsNothing);

    // 5. While analyzing in background, TopicResonanceProgressCard shows live expectation & stays non-selectable
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('test_scope_resonance_progress'),
        overrides: [
          activeDocumentProvider.overrideWith((ref) {
            final n = _SeededActiveDocumentNotifier(
              ref,
              {'doc-resonance-firstclass': doc},
            );
            n.state = ActiveDocumentState(
              selectedId: 'doc-resonance-firstclass',
              doc: doc,
              isLoadingBody: false,
            );
            return n;
          }),
        ],
        child: ShadApp(
          home: Scaffold(
            body: NativeReadingPane(
              initialAnalyzingWorkInsight: true,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.byKey(const ValueKey('topic_resonance_progress_card')), findsOneWidget);
    expect(find.textContaining('课题共鸣生成中'), findsOneWidget);

    // 6. When ready while scrolled down, FloatingResonanceReadyBanner prompts user to refresh on demand
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('test_scope_resonance_ready_banner'),
        overrides: [
          activeDocumentProvider.overrideWith((ref) {
            final n = _SeededActiveDocumentNotifier(
              ref,
              {'doc-resonance-firstclass': doc},
            );
            n.state = ActiveDocumentState(
              selectedId: 'doc-resonance-firstclass',
              doc: doc,
              isLoadingBody: false,
            );
            return n;
          }),
        ],
        child: ShadApp(
          home: Scaffold(
            body: NativeReadingPane(
              initialPendingReadyWorkInsight: insight,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.byKey(const ValueKey('floating_resonance_ready_banner')), findsOneWidget);
    expect(find.textContaining('课题共鸣已就绪 · 命中 2 处'), findsOneWidget);
    expect(find.byKey(const ValueKey('topic_resonance_header_card')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('resonance_ready_refresh_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const ValueKey('floating_resonance_ready_banner')), findsNothing);
    expect(find.byKey(const ValueKey('topic_resonance_header_card')), findsOneWidget);
    expect(find.byKey(const ValueKey('floating_resonance_vertical_nav')), findsOneWidget);
  });

  testWidgets(
      '课题严选 switches between active topics, including topics with no articles',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const recDoc1 = DocumentMeta(
      id: 'rec_1',
      title: '从700亿的OpenRouter，看我没做起来的IoT中转梦',
      author: '菜根老谭',
      siteName: 'woshipm.com',
      location: 'feed',
      category: 'rss',
      tags: [],
      wordCount: 391,
      readingProgress: 0.2,
      highlightsCount: 0,
      hasBody: true,
      hasSubtitles: false,
      hasBlog: false,
      lastActivityAt: '2026-12-08T10:00:00Z',
    );
    const recDoc2 = DocumentMeta(
      id: 'rec_2',
      title: '闭源和开源正在撞上',
      author: '雷锋网',
      siteName: 'leiphone.com',
      location: 'feed',
      category: 'rss',
      tags: [],
      wordCount: 520,
      readingProgress: 0.0,
      highlightsCount: 0,
      hasBody: true,
      hasSubtitles: false,
      hasBlog: false,
      lastActivityAt: '2026-12-08T09:00:00Z',
    );
    const unrelatedLibraryDoc = DocumentMeta(
      id: 'lib_unrelated_1',
      title: '杀死一只知更鸟（无关完整文库文章）',
      author: '哈珀·李',
      siteName: 'read.local',
      location: 'later',
      category: 'epub',
      tags: [],
      wordCount: 12000,
      readingProgress: 0.5,
      highlightsCount: 19,
      hasBody: true,
      hasSubtitles: false,
      hasBlog: false,
      lastActivityAt: '2026-11-07T00:00:00Z',
    );

    const recs = [
      WorkRecommendationModel(
        document: recDoc1,
        matchedTopicId: 't_route',
        matchedTopicTitle: '智能路由',
        score: 83,
        reason: 'OpenRouter 路由实践',
      ),
      WorkRecommendationModel(
        document: recDoc2,
        matchedTopicId: 't_route',
        matchedTopicTitle: '智能路由',
        score: 51,
        reason: '模型生态演进',
      ),
    ];
    final aggregationDoc = DocumentMeta.fromJson({
      'id': 'rec_3',
      'title': '模型聚合平台的商业机制',
      'location': 'later',
    });
    final groups = <WorkRadarTopicArticles>[
      (
        topic: const WorkTopicModel(
          id: 't_route',
          title: '智能路由',
          description: '',
          updatedAt: '',
        ),
        articles: recs,
      ),
      (
        topic: const WorkTopicModel(
          id: 't_aggregation',
          title: '模型聚合平台商业模式',
          description: '',
          updatedAt: '',
        ),
        articles: [
          WorkRecommendationModel(
            document: aggregationDoc,
            matchedTopicId: 't_aggregation',
            matchedTopicTitle: '模型聚合平台商业模式',
            score: 37,
            reason: '聚合平台定价',
          ),
          const WorkRecommendationModel(
            document: recDoc2,
            matchedTopicId: 't_aggregation',
            matchedTopicTitle: '模型聚合平台商业模式',
            score: 31,
            reason: '同时命中另一个课题',
          ),
        ],
      ),
      (
        topic: const WorkTopicModel(
          id: 't_empty',
          title: '业务token',
          description: '',
          updatedAt: '',
        ),
        articles: const [],
      ),
    ];
    expect(
      workRadarArticles(groups, null).map((rec) => rec.document.id),
      ['rec_1', 'rec_3', 'rec_2'],
    );

    final fullRec1 = DocumentFull(
      meta: recDoc1,
      plainText: 'OpenRouter 内容',
      blocks: const [],
      blogBlocks: const [],
      highlights: const [],
    );

    late WidgetRef capturedRef;
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('test_scope_work_radar_companion_only'),
        overrides: [
          homeCompanionSourceModeProvider.overrideWith((ref) => 'work_radar'),
          workRadarRecommendationsProvider.overrideWith((ref) async => groups),
          documentListProvider.overrideWith(
            (ref) => _SeededDocumentListNotifier(ref, const [unrelatedLibraryDoc]),
          ),
          activeDocumentProvider.overrideWith((ref) {
            final n = _SeededActiveDocumentNotifier(ref, {'rec_1': fullRec1});
            n.state = ActiveDocumentState(
              selectedId: 'rec_1',
              doc: fullRec1,
              isLoadingBody: false,
            );
            return n;
          }),
        ],
        child: ShadApp(
          home: Scaffold(
            body: Consumer(
              builder: (ctx, ref, _) {
                capturedRef = ref;
                return HomeReadingCompanionPane(
                  onOpenDocument: (_) {},
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // Header clearly indicates `课题严选`
    expect(find.text('课题严选'), findsOneWidget);
    // The overview interleaves the topics and lists the shared article once.
    expect(find.textContaining('从700亿的OpenRouter'), findsOneWidget);
    expect(find.textContaining('闭源和开源正在撞上'), findsOneWidget);
    expect(find.text('模型聚合平台的商业机制'), findsOneWidget);
    expect(find.textContaining('杀死一只知更鸟'), findsNothing);
    expect(find.textContaining('已经到底了 · 共 3 篇课题严选'), findsOneWidget);

    final picker = find.byKey(const ValueKey('work_radar_topic_picker'));
    await tester.tap(picker);
    await tester.pumpAndSettle();
    expect(find.text('智能路由'), findsOneWidget);
    await tester.tap(find.widgetWithText(
      CheckedPopupMenuItem<String>,
      '模型聚合平台商业模式',
    ));
    await tester.pumpAndSettle();
    expect(find.text('模型聚合平台的商业机制'), findsOneWidget);
    expect(find.textContaining('闭源和开源正在撞上'), findsOneWidget);
    expect(find.textContaining('从700亿的OpenRouter'), findsNothing);
    expect(capturedRef.read(activeDocumentProvider).selectedId, 'rec_1');

    await tester.tap(picker);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(CheckedPopupMenuItem<String>, '业务token'));
    await tester.pumpAndSettle();
    expect(find.text('此课题暂无严选待读文章'), findsOneWidget);
    expect(find.text('模型聚合平台的商业机制'), findsNothing);

    // End-of-list footer + Return-to-Explore CTA are visible
    expect(find.byKey(const ValueKey('home_companion_end_of_list_footer')), findsOneWidget);
    final returnBtn = find.byKey(const ValueKey('home_companion_return_to_explore_btn'));
    expect(returnBtn, findsOneWidget);

    // Tapping `返回探索页面查看更多` exits reading cleanly back to Explore!
    await tester.tap(returnBtn);
    await tester.pump();
    expect(capturedRef.read(activeDocumentProvider).selectedId, isNull);
    expect(capturedRef.read(homeCompanionRetainedAfterTriageProvider), isFalse);
  });

  test(
      'ArticleListSwipeActionIds parses JSON, enforces 3-slot cap, and adapts per location',
      () {
    expect(
      ArticleListSwipeActionIds.parseStoredJson(null),
      equals(['archive', 'trash', 'more']),
    );
    expect(
      ArticleListSwipeActionIds.parseStoredJson(
        '["later","archive","archive","invalid","trash","copy_link"]',
      ),
      equals(['later', 'archive', 'trash']),
    );
    expect(
      ArticleListSwipeActionIds.resolveForLocation(
        const ['archive', 'trash', 'more'],
        'archive',
      ),
      equals(['inbox', 'trash', 'more']),
    );
    expect(
      ArticleListSwipeActionIds.resolveForLocation(
        const ['archive', 'trash', 'more'],
        'trash',
      ),
      equals(['inbox', 'more']),
    );
    expect(
      ArticleListSwipeActionIds.resolveForLocation(
        const ['later', 'inbox', 'more'],
        'new',
      ),
      equals(['later', 'more']),
    );

    final parsed = AppSettings.fromJson({
      'list_swipe_enabled': false,
      'list_swipe_actions': '["inbox","tags"]',
    });
    expect(parsed.listSwipeEnabled, isFalse);
    expect(parsed.listSwipeActions, equals(['inbox', 'tags']));
  });

  testWidgets(
      'Article list left-swipe drawer reveals Archive/Delete/More, supports 1-tap Undo, and opens More sheet',
      (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 820));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    const doc1 = DocumentMeta(
      id: 'swipe_doc_1',
      title: 'AI 智能体 Harness 终极指南',
      author: 'Ksenia Se',
      siteName: 'turingpost.com',
      sourceUrl: 'https://turingpost.com/p/harness',
      category: 'article',
      location: 'new',
      wordCount: 3100,
      readingTime: '12 mins',
      readingProgress: 0.25,
      lastActivityAt: '2026-12-23T08:00:00Z',
      highlightsCount: 3,
      hasBody: true,
      hasBlog: false,
      hasSubtitles: false,
      tags: ['AI'],
    );
    const doc2 = DocumentMeta(
      id: 'swipe_doc_2',
      title: '什么是循环工程与上下文管理',
      author: 'Orkes',
      siteName: 'orkes.io',
      sourceUrl: 'https://orkes.io/blog/loop',
      category: 'article',
      location: 'new',
      wordCount: 1800,
      readingTime: '7 mins',
      readingProgress: 0.4,
      lastActivityAt: '2026-12-22T08:00:00Z',
      highlightsCount: 1,
      hasBody: true,
      hasBlog: false,
      hasSubtitles: false,
      tags: [],
    );

    final movedCalls = <(List<String>, String)>[];
    late _SwipeTrackingDocumentListNotifier listNotifier;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreBootstrapProvider.overrideWith((ref) async => {'ok': true}),
          tagStatsProvider.overrideWith((ref) async => const []),
          documentListProvider.overrideWith((ref) {
            listNotifier = _SwipeTrackingDocumentListNotifier(
              ref,
              const [doc1, doc2],
              movedCalls,
            );
            return listNotifier;
          }),
        ],
        child: const ShadApp(
          home: ScaffoldMessenger(
            child: Scaffold(
              body: DocumentListPane(),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // 1. Left-swipe doc1 -> reveals Archive, Delete, and More buttons
    final row1 = find.byKey(const ValueKey('swipe_full_swipe_doc_1'));
    expect(row1, findsOneWidget);
    await tester.drag(row1, const Offset(-190, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 280));

    final archiveBtn =
        find.byKey(const ValueKey('swipe_action_swipe_doc_1_archive'));
    final trashBtn =
        find.byKey(const ValueKey('swipe_action_swipe_doc_1_trash'));
    final moreBtn =
        find.byKey(const ValueKey('swipe_action_swipe_doc_1_more'));
    expect(archiveBtn, findsOneWidget);
    expect(trashBtn, findsOneWidget);
    expect(moreBtn, findsOneWidget);

    // 2. Tap More -> opens frosted More Actions sheet with Later & Copy Link
    await tester.tap(moreBtn);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.byKey(const ValueKey('article_swipe_more_sheet_swipe_doc_1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('swipe_more_item_later')),
      findsOneWidget,
    );
    // Tap Later inside More sheet -> moves doc1 to later & shows Undo SnackBar
    await tester.tap(find.byKey(const ValueKey('swipe_more_item_later')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(movedCalls.last.$1, equals(['swipe_doc_1']));
    expect(movedCalls.last.$2, equals('later'));
    expect(find.text('撤销'), findsOneWidget);

    // 3. Left-swipe doc2 and tap Archive -> optimistically removes doc2 and shows Undo
    final row2 = find.byKey(const ValueKey('swipe_full_swipe_doc_2'));
    await tester.drag(row2, const Offset(-190, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 280));
    await tester.tap(
      find.byKey(const ValueKey('swipe_action_swipe_doc_2_archive')),
    );
    await tester.pumpAndSettle();
    expect(movedCalls.last.$1, equals(['swipe_doc_2']));
    expect(movedCalls.last.$2, equals('archive'));
    expect(listNotifier.state.items.any((d) => d.id == 'swipe_doc_2'), isFalse);
    expect(find.text('撤销'), findsOneWidget);

    // Tap Undo -> moves doc2 back to 'new'
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(movedCalls.last.$1, equals(['swipe_doc_2']));
    expect(movedCalls.last.$2, equals('new'));
  });

  testWidgets(
      'SettingsView configures article list left-swipe buttons, order, toggle, and reset',
      (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late WidgetRef capturedRef;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreBootstrapProvider.overrideWith((ref) async => {'ok': true}),
          libraryStatsProvider.overrideWith(
            (ref) async => const LibraryStats(
              totalDocuments: 12,
              totalHighlights: 10,
              totalTags: 5,
              coldStorageBytes: 1024,
              cachedBodiesCount: 12,
              byLocation: {'new': 4, 'later': 3, 'archive': 5},
            ),
          ),
        ],
        child: ShadApp(
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) {
                capturedRef = ref;
                return const SettingsView();
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    // Switch to `外观排版与语音朗读` tab
    await tester.tap(find.text('外观排版与语音朗读').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    final swipeCard = find.byKey(const ValueKey('settings_list_swipe_card'));
    await tester.ensureVisible(swipeCard);
    await tester.pump(const Duration(milliseconds: 150));
    expect(swipeCard, findsOneWidget);
    expect(
      capturedRef.read(settingsProvider).listSwipeActions,
      equals(['archive', 'trash', 'more']),
    );

    // Remove `more` slot, then add `later` from action pool
    final removeMore = find.byKey(const ValueKey('swipe_slot_remove_more'));
    await tester.ensureVisible(removeMore);
    await tester.tap(removeMore);
    await tester.pump(const Duration(milliseconds: 120));
    expect(
      capturedRef.read(settingsProvider).listSwipeActions,
      equals(['archive', 'trash']),
    );

    final addLater = find.byKey(const ValueKey('swipe_pool_action_later'));
    await tester.ensureVisible(addLater);
    await tester.tap(addLater);
    await tester.pump(const Duration(milliseconds: 120));
    expect(
      capturedRef.read(settingsProvider).listSwipeActions,
      equals(['archive', 'trash', 'later']),
    );

    // Reorder `later` one step left
    final moveLeft = find.byKey(const ValueKey('swipe_slot_left_later'));
    await tester.ensureVisible(moveLeft);
    await tester.tap(moveLeft);
    await tester.pump(const Duration(milliseconds: 120));
    expect(
      capturedRef.read(settingsProvider).listSwipeActions,
      equals(['archive', 'later', 'trash']),
    );

    // Toggle master switch off -> disables swipe globally
    final masterSwitch =
        find.byKey(const ValueKey('settings_list_swipe_enabled_switch'));
    await tester.ensureVisible(masterSwitch);
    await tester.tap(masterSwitch);
    await tester.pump(const Duration(milliseconds: 120));
    expect(capturedRef.read(settingsProvider).listSwipeEnabled, isFalse);

    // Tap Reset -> restores enabled=true and default ['archive', 'trash', 'more']
    final resetBtn =
        find.byKey(const ValueKey('settings_list_swipe_reset_btn'));
    await tester.ensureVisible(resetBtn);
    await tester.tap(resetBtn);
    await tester.pump(const Duration(milliseconds: 150));
    expect(capturedRef.read(settingsProvider).listSwipeEnabled, isTrue);
    expect(
      capturedRef.read(settingsProvider).listSwipeActions,
      equals(['archive', 'trash', 'more']),
    );
  });
}

class _SwipeTrackingDocumentListNotifier extends _SeededDocumentListNotifier {
  final List<(List<String>, String)> recordedMoves;
  _SwipeTrackingDocumentListNotifier(
    super.ref,
    super.seeded,
    this.recordedMoves,
  );

  @override
  Future<void> moveDocumentsOptimistic(
      List<String> ids, String targetLocation) async {
    recordedMoves.add((List<String>.from(ids), targetLocation));
    await super.moveDocumentsOptimistic(ids, targetLocation);
  }
}

class _FailingBridgeActiveDocumentNotifier extends ActiveDocumentNotifier {
  final Set<String> failMethods;
  _FailingBridgeActiveDocumentNotifier(
    super.ref,
    DocumentFull initialDoc, {
    required this.failMethods,
  }) {
    state = ActiveDocumentState(
      selectedId: initialDoc.meta.id,
      doc: initialDoc,
      isLoadingBody: false,
    );
  }

  @override
  bool get isCoreBridgeReady => true;

  @override
  Future<dynamic> callCoreBridge(
    String method,
    Map<String, dynamic> payload,
  ) async {
    if (failMethods.contains(method)) {
      throw StateError('constraint failed');
    }
    return const <dynamic>[];
  }
}

class _SeededActiveDocumentNotifier extends ActiveDocumentNotifier {
  final Ref _testRef;
  final Map<String, DocumentFull> _docs;
  _SeededActiveDocumentNotifier(this._testRef, this._docs) : super(_testRef);

  @override
  Future<void> selectDocument(
    String? docId, {
    int? jumpToOffset,
    Map<String, dynamic>? seedMeta,
  }) async {
    if (docId == null || docId.isEmpty || docId.startsWith('sample_')) {
      state = const ActiveDocumentState();
      return;
    }
    _testRef.read(lastArchivedDocProvider.notifier).state = null;
    final found = _docs[docId];
    state = ActiveDocumentState(
      selectedId: docId,
      doc: found,
      isLoadingBody: false,
      pendingJumpHighlightCharOffset: jumpToOffset,
    );
  }

  @override
  Future<HighlightItem?> createHighlight({
    required String text,
    String note = '',
    String color = 'yellow',
    int? locationStart,
    int? locationEnd,
    List<String> tags = const [],
  }) async {
    final created = await super.createHighlight(
      text: text,
      note: note,
      color: color,
      locationStart: locationStart,
      locationEnd: locationEnd,
      tags: tags,
    );
    final cur = state.doc;
    if (cur != null) {
      _docs[cur.meta.id] = cur;
    }
    return created;
  }

  @override
  Future<void> updateHighlight({
    required String highlightId,
    String? text,
    required String note,
    required String color,
    required List<String> tags,
  }) async {
    await super.updateHighlight(
      highlightId: highlightId,
      text: text,
      note: note,
      color: color,
      tags: tags,
    );
    final cur = state.doc;
    if (cur != null) {
      _docs[cur.meta.id] = cur;
    }
  }

  @override
  Future<void> deleteHighlight(String highlightId) async {
    await super.deleteHighlight(highlightId);
    final cur = state.doc;
    if (cur != null) {
      _docs[cur.meta.id] = cur;
    }
  }

  @override
  Future<DocumentFull?> cleanActiveArticleNoise({bool force = false}) async {
    final cur = state.doc;
    if (cur == null) return null;
    final cleaned = cur.copyWith(
      isCleaned: true,
      hasCleanCache: true,
      cleanInspected: true,
      cleanedRemovedCount:
          cur.cleanedRemovedCount > 0 ? cur.cleanedRemovedCount : 5,
      cleanSummaryReason: '已剔除顶部站点导航栏与页脚备案信息',
    );
    _docs[cur.meta.id] = cleaned;
    state = state.copyWith(
      doc: cleaned,
      isCleaningNoise: false,
      cleaningStatusLabel: null,
    );
    return cleaned;
  }

  @override
  Future<DocumentFull?> toggleActiveArticleCleanMode(bool active) async {
    final cur = state.doc;
    if (cur == null) return null;
    final toggled = cur.copyWith(isCleaned: active);
    _docs[cur.meta.id] = toggled;
    state = state.copyWith(doc: toggled);
    return toggled;
  }

  @override
  Future<DocumentMeta?> updateDocumentMetadata({
    String? title,
    String? author,
    String? summary,
    String? notes,
    List<String>? tags,
  }) async {
    final cur = state.doc;
    if (cur == null) return null;
    final nextMeta = cur.meta.copyWith(
      title: title,
      author: author,
      summary: summary,
      notes: notes,
      tags: tags,
    );
    final nextDoc = cur.copyWith(meta: nextMeta);
    _docs[cur.meta.id] = nextDoc;
    state = state.copyWith(doc: nextDoc);
    return nextMeta;
  }
}

class _SeededDocumentListNotifier extends DocumentListNotifier {
  final Ref _testRef;
  _SeededDocumentListNotifier(this._testRef, List<DocumentMeta> seeded)
      : super(_testRef) {
    state = DocumentListState(
      items: seeded,
      isLoading: false,
      hasMore: false,
    );
  }

  @override
  Future<void> refresh({bool forceCloudFeed = false}) async {}

  @override
  Future<void> moveDocumentsOptimistic(
      List<String> ids, String targetLocation) async {
    final idSet = ids.toSet();
    final filterLoc = _testRef.read(workspaceFilterProvider).location;
    final shouldRemoveFromList = filterLoc == 'all'
        ? (targetLocation == 'archive' || targetLocation == 'trash')
        : filterLoc != targetLocation;
    if (shouldRemoveFromList) {
      state = state.copyWith(
        items: state.items.where((d) => !idSet.contains(d.id)).toList(),
      );
    } else {
      state = state.copyWith(
        items: state.items
            .map((d) =>
                idSet.contains(d.id) ? d.copyWith(location: targetLocation) : d)
            .toList(),
      );
    }
  }
}

class _SeededRssWorkspaceNotifier extends RssWorkspaceNotifier {
  _SeededRssWorkspaceNotifier(
    super.ref,
    RssDirectoryTree seededTree,
    List<DocumentMeta> seededDocs,
  ) {
    state = RssWorkspaceState(
      tree: seededTree,
      items: seededDocs,
      isLoading: false,
      hasMore: false,
    );
  }

  @override
  Future<void> reloadLocal({bool silent = false}) async {
    state = state.copyWith(isLoading: false);
  }
}
