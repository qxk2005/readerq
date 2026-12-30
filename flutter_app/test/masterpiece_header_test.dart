import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:readerq/ui/common/masterpiece_glass.dart';

void main() {
  final sampleArtwork = MasterpieceGalleryCatalog.builtInArtworks.firstWhere(
    (art) => art.title == '雾海上的旅人',
  );

  group('MasterpieceExhibitionHeader', () {
    for (final compact in [true, false]) {
      testWidgets(
        'hides artwork copy and uses safe-area padding (compact=$compact)',
        (tester) async {
          var enteredAppreciation = 0;
          var cycledArtwork = 0;
          var openedFilters = 0;
          var openedTopics = 0;
          var openedAgent = 0;

          await tester.pumpWidget(
            MaterialApp(
              home: MediaQuery(
                data: const MediaQueryData(
                  padding: EdgeInsets.only(top: 59),
                ),
                child: Scaffold(
                  body: MasterpieceExhibitionHeader(
                    artwork: sampleArtwork,
                    horizontalPad: 14,
                    compact: compact,
                    hasActiveFilters: false,
                    hasActiveTopics: false,
                    accentColor: const Color(0xFFB45309),
                    onCycleNextArtwork: () => cycledArtwork++,
                    onOpenFilterSheet: () => openedFilters++,
                    onEnterAppreciationMode: () => enteredAppreciation++,
                    onOpenWorkTopics: () => openedTopics++,
                    onOpenAgentHub: () => openedAgent++,
                  ),
                ),
              ),
            ),
          );

          final now = DateTime.now();
          expect(find.textContaining('今天 · '), findsOneWidget);
          expect(find.text('${now.month}月${now.day}日'), findsOneWidget);

          // 4 quick icon buttons remain visible.
          expect(find.byIcon(Icons.track_changes_rounded), findsOneWidget);
          expect(find.byIcon(Icons.auto_awesome_outlined), findsOneWidget);
          expect(find.byIcon(Icons.palette_outlined), findsOneWidget);
          expect(find.byIcon(Icons.tune_rounded), findsOneWidget);

          // All artwork placard copy is removed in feed mode.
          expect(find.text(sampleArtwork.title), findsNothing);
          expect(find.textContaining(sampleArtwork.artist), findsNothing);
          expect(find.text(sampleArtwork.museumNote), findsNothing);
          expect(find.text('轻点画面，看全图与赏析'), findsNothing);

          // Top padding equals safe area top inset (59) + compact/regular window gap (44/56).
          final headerPaddingFinder = find.descendant(
            of: find.byType(MasterpieceExhibitionHeader),
            matching: find.byWidgetPredicate(
              (w) =>
                  w is Padding &&
                  w.padding is EdgeInsets &&
                  (w.padding as EdgeInsets).bottom == 10,
            ),
          );
          final paddingWidget = tester.widget<Padding>(headerPaddingFinder);
          final insets = paddingWidget.padding as EdgeInsets;
          expect(insets.top, compact ? 103.0 : 115.0);

          // Tapping the palette icon cycles artwork without entering appreciation mode.
          await tester.tap(find.byIcon(Icons.palette_outlined));
          await tester.pump();
          expect(cycledArtwork, 1);
          expect(enteredAppreciation, 0);

          // Tapping the date header area enters full appreciation mode.
          await tester.tap(find.text('${now.month}月${now.day}日'));
          await tester.pump();
          expect(enteredAppreciation, 1);
          expect(openedFilters, 0);
          expect(openedTopics, 0);
          expect(openedAgent, 0);
        },
      );
    }
  });

  group('MasterpieceFullAppreciationView', () {
    testWidgets('preserves full artwork placard and exits on tap', (
      tester,
    ) async {
      var exited = 0;
      var cycled = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MasterpieceFullAppreciationView(
              artwork: sampleArtwork,
              horizontalPad: 14,
              onExit: () => exited++,
              onCycleNextArtwork: () => cycled++,
            ),
          ),
        ),
      );

      expect(find.text(sampleArtwork.title), findsOneWidget);
      expect(
        find.text('${sampleArtwork.artist} · ${sampleArtwork.year}'),
        findsOneWidget,
      );
      expect(find.text(sampleArtwork.museumNote), findsOneWidget);
      expect(find.text('轻点画面任意处，返回阅读流'), findsOneWidget);

      await tester.tap(find.text('轻点画面任意处，返回阅读流'));
      await tester.pump();
      expect(exited, 1);
      expect(cycled, 0);
    });
  });
}
