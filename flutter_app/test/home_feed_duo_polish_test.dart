import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:readerq/models/reader_models.dart';
import 'package:readerq/state/app_providers.dart';
import 'package:readerq/theme/reader_theme.dart';
import 'package:readerq/ui/agent/work_radar_sheet.dart';
import 'package:readerq/ui/common/masterpiece_glass.dart';
import 'package:readerq/ui/home/home_feed_view.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

class _SeededDocListNotifier extends DocumentListNotifier {
  _SeededDocListNotifier(super.ref, List<DocumentMeta> docs) {
    state = DocumentListState(
      items: docs,
      isLoading: false,
      hasMore: false,
    );
  }

  @override
  Future<void> refresh({bool forceCloudFeed = false}) async {}
}

DocumentMeta _makeDoc(int index, {String? title}) => DocumentMeta(
      id: 'duo_doc_$index',
      title: title ?? '第$index篇精选文章：深度解析软件利润重塑',
      author: '作者$index',
      siteName: 'example$index.com',
      location: 'new',
      category: 'article',
      tags: const [],
      wordCount: 1600,
      readingProgress: 0.25,
      highlightsCount: index % 3,
      hasBody: true,
      hasSubtitles: false,
      hasBlog: false,
      lastActivityAt: '2026-12-30T08:00:00Z',
    );

void main() {
  testWidgets(
    'iPhone Duo narrow masterpiece home unifies header, baseline, radii, and single-card pagination',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(382, 1180);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final palette = ReaderPalette.of('sepia');
      final artwork = MasterpieceGalleryCatalog.builtInArtworks.firstWhere(
        (art) => art.title == '雾海上的旅人',
      );
      final docs = List<DocumentMeta>.generate(8, (i) => _makeDoc(i + 1));
      final groups = <WorkRadarTopicArticles>[
        (
          topic: const WorkTopicModel(
            id: 't_router',
            title: '智能路由',
            description: '',
            updatedAt: '',
          ),
          articles: [
            WorkRecommendationModel(
              document: _makeDoc(
                101,
                title: 'OpenRouter: 周调用量308万亿 Token',
              ),
              matchedTopicId: 't_router',
              matchedTopicTitle: '智能路由',
              score: 83,
              reason: '来自 RSS 订阅流',
            ),
            WorkRecommendationModel(
              document: _makeDoc(
                102,
                title: 'Token 消耗量曲线与推理路由策略',
              ),
              matchedTopicId: 't_router',
              matchedTopicTitle: '智能路由',
              score: 46,
              reason: '来自 RSS 订阅流',
            ),
          ],
        ),
        (
          topic: const WorkTopicModel(
            id: 't_model',
            title: '模型聚合',
            description: '',
            updatedAt: '',
          ),
          articles: const [],
        ),
      ];

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            paletteProvider.overrideWith((ref) => palette),
            settingsProvider.overrideWith(
              (ref) => SettingsNotifier()
                ..state = const AppSettings(
                  homeFoldedColumns: 1,
                  homeUnfoldedColumns: 3,
                ),
            ),
            activeWorkTopicCountProvider.overrideWith((ref) async => 2),
            workRadarRecommendationsProvider
                .overrideWith((ref) async => groups),
            documentListProvider.overrideWith(
              (ref) => _SeededDocListNotifier(ref, docs),
            ),
          ],
          child: ShadApp(
            home: Scaffold(
              body: MasterpieceGlassScope(
                enabled: true,
                glassOpacity: 0.85,
                artwork: artwork,
                child: const HomeFeedView(),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      final now = DateTime.now();
      final dateFinder = find.text('${now.month}月${now.day}日');
      expect(dateFinder, findsOneWidget);
      expect(find.text('课题严选'), findsOneWidget);
      expect(find.text('今日精选'), findsOneWidget);
      expect(find.text('探索馆藏'), findsOneWidget);

      // Section headers no longer wear ivory pill backgrounds in masterpiece mode.
      final ivoryPillFill = palette.glassFill(0.86);
      for (final title in ['课题严选', '今日精选', '探索馆藏']) {
        final ivoryContainers = find.ancestor(
          of: find.text(title),
          matching: find.byWidgetPredicate((w) {
            if (w is! Container || w.decoration is! BoxDecoration) return false;
            return (w.decoration as BoxDecoration).color == ivoryPillFill;
          }),
        );
        expect(ivoryContainers, findsNothing, reason: '$title 不应包裹米白胶囊背景');
      }

      // Single-line topic header hides redundant inline `管理课题 (2) ›` text.
      expect(find.text('管理课题 (2) ›'), findsNothing);
      final picker = find.byKey(const ValueKey('work_radar_topic_picker'));
      expect(picker, findsOneWidget);

      // Both narrow carousels use full-width PageView + dot indicator.
      final radarPager = find.byKey(const ValueKey('work_radar_narrow_pager'));
      final heroPager = find.byKey(const ValueKey('home_hero_narrow_pager'));
      expect(radarPager, findsOneWidget);
      expect(heroPager, findsOneWidget);
      expect(
        find.byKey(const ValueKey('work_radar_page_indicator')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('home_hero_page_indicator')),
        findsOneWidget,
      );

      // Unified 16pt left baseline across top date, section titles, and cards.
      expect(tester.getTopLeft(dateFinder).dx, closeTo(16.0, 0.5));
      expect(tester.getTopLeft(find.text('课题严选')).dx, closeTo(16.0, 0.5));
      expect(tester.getTopLeft(find.text('今日精选')).dx, closeTo(16.0, 0.5));

      final radarCardFinder = find.descendant(
        of: radarPager,
        matching: find.byType(FrostedGlassSurface),
      );
      expect(radarCardFinder, findsOneWidget);
      final radarCardRect = tester.getRect(radarCardFinder);
      expect(radarCardRect.left, closeTo(16.0, 0.5));
      expect(radarCardRect.right, closeTo(366.0, 0.5));
      expect(radarCardRect.width, closeTo(350.0, 0.5));
      final radarCardSurface =
          tester.widget<FrostedGlassSurface>(radarCardFinder);
      expect(
        radarCardSurface.borderRadius,
        equals(BorderRadius.circular(kHomeCardCornerRadius)),
      );

      // Match-score badge uses full pill radius (999).
      final scoreContainerFinder = find.ancestor(
        of: find.text('83%'),
        matching: find.byType(Container),
      );
      final scoreContainer = tester.widget<Container>(scoreContainerFinder.first);
      expect(
        (scoreContainer.decoration as BoxDecoration).borderRadius,
        equals(BorderRadius.circular(kHomePillCornerRadius)),
      );

      // Hero poster card spans full width (350pt) and uses unified 18pt radius.
      final heroClipFinder = find.descendant(
        of: heroPager,
        matching: find.byType(ClipRRect),
      );
      expect(heroClipFinder, findsOneWidget);
      final heroRect = tester.getRect(heroClipFinder);
      expect(heroRect.left, closeTo(16.0, 0.5));
      expect(heroRect.right, closeTo(366.0, 0.5));
      expect(heroRect.width, closeTo(350.0, 0.5));
      final heroClip = tester.widget<ClipRRect>(heroClipFinder);
      expect(
        heroClip.borderRadius,
        equals(BorderRadius.circular(kHomeCardCornerRadius)),
      );

      // Grid story card also uses unified 18pt radius.
      final gridCardFinder = find.byWidgetPredicate(
        (w) =>
            w is FrostedGlassSurface &&
            w.borderRadius == BorderRadius.circular(kHomeCardCornerRadius) &&
            w.blurSigma == 22,
      );
      expect(gridCardFinder, findsWidgets);

      // Swiping advances both narrow pagers cleanly to the 2nd card.
      await tester.drag(radarPager, const Offset(-300, 0));
      await tester.pumpAndSettle();
      expect(find.textContaining('Token 消耗量曲线'), findsOneWidget);

      await tester.drag(heroPager, const Offset(-300, 0));
      await tester.pumpAndSettle();
      expect(find.text('第2篇精选文章：深度解析软件利润重塑'), findsOneWidget);

      // Topic dropdown menu includes the consolidated `管理课题 (2)` entry.
      await tester.tap(picker);
      await tester.pumpAndSettle();
      expect(find.text('管理课题 (2)'), findsOneWidget);
    },
  );
}
