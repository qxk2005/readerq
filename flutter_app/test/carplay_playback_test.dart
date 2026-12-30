import 'package:flutter_test/flutter_test.dart';
import 'package:readerq/models/reader_models.dart';
import 'package:readerq/services/tts_audiobook_service.dart';

DocumentFull _makeDoc({
  required String id,
  required String title,
  int paragraphCount = 5,
  bool withBlog = false,
  double readingProgress = 0.0,
}) {
  final blocks = List.generate(
    paragraphCount,
    (i) => ArticleBlockModel(
      kind: 'paragraph',
      text: '第 ${i + 1} 段正文内容，用于验证 CarPlay 连续播放与断点续听进度计算。',
    ),
  );
  final blogBlocks = withBlog
      ? List.generate(
          paragraphCount,
          (i) => ArticleBlockModel(
            kind: 'paragraph',
            text: '第 ${i + 1} 段 AI 博客讲解，模拟双版本切换体验。',
          ),
        )
      : const <ArticleBlockModel>[];

  return DocumentFull(
    meta: DocumentMeta(
      id: id,
      title: title,
      category: 'article',
      location: 'later',
      wordCount: 500,
      readingProgress: readingProgress,
      lastActivityAt: '2026-12-29T12:00:00Z',
      hasBody: true,
      hasBlog: withBlog,
      hasSubtitles: false,
      highlightsCount: 0,
      tags: const [],
    ),
    plainText: blocks.map((b) => b.text).join('\n'),
    blocks: blocks,
    blogBlocks: blogBlocks,
    highlights: const [],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('smart mode prefers AI blog and toggleSourceMode preserves progress',
      () async {
    final doc1 = _makeDoc(id: 'doc_blog', title: '有博客文章', withBlog: true);
    final doc2 = _makeDoc(id: 'doc_plain', title: '纯原文文章', withBlog: false);
    final docs = {'doc_blog': doc1, 'doc_plain': doc2};

    final reported = <(String, double)>[];
    final ctrl = TtsAudiobookController(
      onLoadDocumentById: (id) async => docs[id],
      onPersistReadingProgress: (id, p) async => reported.add((id, p)),
    );
    addTearDown(ctrl.dispose);

    final ok = await ctrl.playFromPlaylist(
      queue: const [
        TtsQueueEntry(
          id: 'doc_blog',
          title: '有博客文章',
          hasBlog: true,
          preferredSourceMode: 'smart',
        ),
        TtsQueueEntry(
          id: 'doc_plain',
          title: '纯原文文章',
          hasBlog: false,
          preferredSourceMode: 'smart',
        ),
      ],
      index: 0,
      autoAdvance: true,
    );

    expect(ok, isTrue);
    expect(ctrl.value.sourceMode, 'blog');
    expect(ctrl.value.canToggleSourceMode, isTrue);
    expect(ctrl.value.hasNextInQueue, isTrue);
    expect(ctrl.upNextQueue.length, 1);
    expect(ctrl.upNextQueue.first.id, 'doc_plain');

    // Move to mid-article then toggle source mode -> keeps approximate position
    await ctrl.skipDelta(2);
    expect(ctrl.value.currentBlockIndex, 2);

    final toggled = await ctrl.toggleSourceMode();
    expect(toggled, isTrue);
    expect(ctrl.value.sourceMode, 'reader');
    expect(ctrl.value.currentBlockIndex, 2);

    // Next article falls back to reader mode since it has no blogBlocks
    final advanced = await ctrl.playNextInQueue();
    expect(advanced, isTrue);
    expect(ctrl.value.documentId, 'doc_plain');
    expect(ctrl.value.sourceMode, 'reader');
    expect(ctrl.value.canToggleSourceMode, isFalse);
    expect(ctrl.value.hasNextInQueue, isFalse);
    expect(reported.any((e) => e.$1 == 'doc_blog' && e.$2 >= 0.5), isTrue);
  });

  test('resumeProgress seeks to saved paragraph and cycleSpeed wraps cleanly',
      () async {
    final doc = _makeDoc(
      id: 'resume_doc',
      title: '断点续听测试',
      paragraphCount: 5,
      readingProgress: 0.5,
    );
    final reported = <(String, double)>[];
    final ctrl = TtsAudiobookController(
      onLoadDocumentById: (id) async => doc,
      onPersistReadingProgress: (id, p) async => reported.add((id, p)),
    );
    addTearDown(ctrl.dispose);

    await ctrl.playFromPlaylist(
      queue: const [
        TtsQueueEntry(
          id: 'resume_doc',
          title: '断点续听测试',
          readingProgress: 0.5,
        ),
      ],
      index: 0,
    );

    // 0.5 * (5 - 1) == 2
    expect(ctrl.value.currentBlockIndex, 2);
    expect(reported.isNotEmpty, isTrue);
    expect(reported.first.$1, 'resume_doc');
    expect(reported.first.$2, closeTo(0.6, 0.01));

    // Speed cycle: 1.0 -> 1.25 -> 1.5 -> 1.75 -> 2.0 -> 0.75 -> 1.0
    final expected = [1.25, 1.5, 1.75, 2.0, 0.75, 1.0];
    for (final rate in expected) {
      final actual = await ctrl.cycleSpeed();
      expect(actual, closeTo(rate, 0.001));
      expect(ctrl.value.speed, closeTo(rate, 0.001));
    }
  });
}
