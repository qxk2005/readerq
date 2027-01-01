import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:readerq/services/ios_duo_shell_service.dart';
import 'package:readerq/theme/reader_theme.dart';
import 'package:readerq/ui/common/masterpiece_glass.dart';
import 'package:readerq/ui/common/pane_split_handle.dart';
import 'package:readerq/ui/reader/inspector_panels.dart';
import 'package:readerq/ui/reader/unified_reading_paper.dart';

void main() {
  final palette = ReaderPalette.of('sepia');

  group('Desktop right inspector card alignment', () {
    testWidgets(
      'aligns top, bottom, radius, split gutter, and header divider with UnifiedTwoPaneReadingSheet in solid mode',
      (tester) async {
        const viewport = Size(1440, 900);
        tester.view.physicalSize = viewport;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final metrics = DockedReadingHeaderMetrics.compute(
          mq: const MediaQueryData(size: viewport),
          duoState: const DuoShellState(),
          hasRightPane: true,
        );
        expect(metrics.isDesktopWindow, isTrue);
        expect(metrics.sheetTop, 8.0);
        expect(metrics.sheetBottom, 10.0);
        expect(metrics.sheetLeft, 8.0);
        expect(metrics.sheetRight, 0.0);
        expect(metrics.sheetRadius, 18.0);

        await tester.pumpWidget(
          ProviderScope(
            child: ShadApp(
              theme: palette.toShadTheme(),
              home: MasterpieceGlassScope(
                enabled: false,
                glassOpacity: 0.85,
                readerGlassOpacity: 0.88,
                artwork: null,
                wallpaperMode: 'none',
                child: Scaffold(
                  backgroundColor: palette.background,
                  body: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: UnifiedTwoPaneReadingSheet(
                          key: const ValueKey('test_unified_sheet'),
                          palette: palette,
                          metrics: metrics,
                          child: DockedReadingPaperScope(
                            metrics: metrics,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                DockedReadingCompanionHeaderShell(
                                  palette: palette,
                                  metrics: metrics,
                                  barKey: const ValueKey('test_left_header'),
                                  child: const Text('探索待读'),
                                ),
                                const Expanded(child: SizedBox.expand()),
                              ],
                            ),
                          ),
                        ),
                      ),
                      PaneSplitCapsuleDivider(
                        palette: palette,
                        width: 10.0,
                        onDragDelta: (_) {},
                      ),
                      SizedBox(
                        width: 350,
                        child: FrostedReadingScrollSheet(
                          key: const ValueKey('test_right_sheet'),
                          palette: palette,
                          margin: EdgeInsets.fromLTRB(
                            0,
                            metrics.sheetTop,
                            8.0,
                            metrics.sheetBottom,
                          ),
                          borderRadius:
                              BorderRadius.circular(metrics.sheetRadius),
                          preserveCardFrameWhenOpaque: true,
                          child: InspectorPanels(
                            initialTab: 'notebook',
                            compactClose: true,
                            dockedDesktopCard: true,
                            onClose: () {},
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final leftClip = find.descendant(
          of: find.byKey(const ValueKey('test_unified_sheet')),
          matching: find.byType(ClipRRect),
        );
        final rightClip = find.descendant(
          of: find.byKey(const ValueKey('test_right_sheet')),
          matching: find.byType(ClipRRect),
        );

        final leftCardRect = tester.getRect(leftClip.first);
        final rightCardRect = tester.getRect(rightClip.first);

        // Exact top and bottom edge alignment across left+middle and right cards.
        expect(leftCardRect.top, 8.0);
        expect(rightCardRect.top, leftCardRect.top);
        expect(leftCardRect.bottom, viewport.height - 10.0);
        expect(rightCardRect.bottom, leftCardRect.bottom);
        expect(rightCardRect.height, leftCardRect.height);

        // Symmetric horizontal margins & centered 10px split gutter.
        expect(leftCardRect.left, 8.0);
        expect(rightCardRect.right, viewport.width - 8.0);
        expect(rightCardRect.left - leftCardRect.right, 10.0);

        // Matching 18px rounded corners on both cards.
        final leftClipWidget = tester.widget<ClipRRect>(leftClip.first);
        final rightClipWidget = tester.widget<ClipRRect>(rightClip.first);
        expect(leftClipWidget.borderRadius, BorderRadius.circular(18.0));
        expect(rightClipWidget.borderRadius, BorderRadius.circular(18.0));

        // Top horizontal dividers sit on the exact same vertical band (58..60px).
        final leftHeaderRect =
            tester.getRect(find.byKey(const ValueKey('test_left_header')));
        final rightSegmentedRect = tester.getRect(
          find.byKey(const ValueKey('inspector_segmented_tab_bar')),
        );
        expect(leftHeaderRect.bottom, 58.0);
        // Right segmented bar (38px) + 6px bottom padding = 58.0px!
        expect(rightSegmentedRect.bottom + 6.0, leftHeaderRect.bottom);
      },
    );

    testWidgets(
      'preserves full-bleed ColoredBox in solid mode when preserveCardFrameWhenOpaque is false',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: MasterpieceGlassScope(
              enabled: false,
              glassOpacity: 0.85,
              readerGlassOpacity: 0.88,
              artwork: null,
              wallpaperMode: 'none',
              child: Scaffold(
                body: FrostedReadingScrollSheet(
                  palette: palette,
                  margin: const EdgeInsets.fromLTRB(8, 6, 8, 10),
                  borderRadius: BorderRadius.circular(22),
                  preserveCardFrameWhenOpaque: false,
                  child: const SizedBox.expand(
                    key: ValueKey('mobile_child'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(ClipRRect), findsNothing);
        final childRect =
            tester.getRect(find.byKey(const ValueKey('mobile_child')));
        expect(childRect.top, 0.0);
        expect(childRect.left, 0.0);
      },
    );
  });
}
