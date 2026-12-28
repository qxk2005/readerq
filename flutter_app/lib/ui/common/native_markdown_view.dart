import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/reader_models.dart';
import '../../theme/reader_theme.dart';
import 'native_latex_math.dart';

final RegExp _markdownTableSepLineRe = RegExp(
  r'^\s*(?:\|(?:(?:\s*:?-{2,}:?\s*)\|)+|(?:\s*:?-{2,}:?\s*\|)+\s*:?-{2,}:?\s*\|?)\s*$',
);

/// Returns `true` when [markdown] contains at least one GFM Markdown table block
/// (including single-column `| col |\n| --- |\n| val |` and multi-column tables).
bool containsMarkdownTable(String markdown) {
  if (!markdown.contains('|') || !markdown.contains('-')) return false;
  final lines = markdown.replaceAll('\r\n', '\n').split('\n');
  for (var i = 0; i + 1 < lines.length; i++) {
    if (lines[i].contains('|') && _markdownTableSepLineRe.hasMatch(lines[i + 1])) {
      return true;
    }
  }
  return false;
}

/// Returns `true` when a highlight quote should be rendered through [NativeMarkdownView]
/// (e.g. contains embedded images or GFM Markdown tables).
bool highlightMarkdownNeedsRichRender(String markdown) {
  return markdown.contains('![') || containsMarkdownTable(markdown);
}

/// Enriches a highlight's Markdown text with interleaved `![alt](url)` image markers
/// when the highlight spans one or more `image` blocks in [doc] whose URLs weren't yet embedded
/// (for instance, historical highlights where `SelectionArea` captured an image's `alt` caption text
/// like `图 2. AI 自我改进的五种类型。` without its `![](url)` link).
String enrichHighlightMarkdownWithDocumentImages(
  HighlightItem hl,
  DocumentFull? doc,
) {
  final raw = hl.text;
  if (raw.trim().isEmpty || doc == null) return raw;

  final blocks = hl.isAiBlogHighlight ? doc.blogBlocks : doc.blocks;
  if (blocks.isEmpty) return raw;

  String out = raw;
  for (var idx = 0; idx < blocks.length; idx++) {
    final b = blocks[idx];
    if (b.kind != 'image') continue;
    final src = b.src.trim();
    if (src.isEmpty) continue;
    if (out.contains(src)) continue;

    final alt = b.alt.trim();
    // 1. Exact caption line / substring match (e.g. `图 2. AI 自我改进的五种类型。`)
    if (alt.length >= 3 && out.contains(alt) && !out.contains('![$alt](')) {
      out = out.replaceFirst(alt, '\n![$alt]($src)\n');
      continue;
    }

    // 2. Offset range match (`[locationStart, locationEnd)` spans across this image block)
    final s = hl.locationStart;
    final e = hl.locationEnd;
    if (!hl.isAiBlogHighlight &&
        s != null &&
        e != null &&
        e > s &&
        b.charStart > s &&
        b.charStart < e) {
      // Try inserting right between the preceding & succeeding text blocks inside `out`
      String? prevTail;
      for (var p = idx - 1; p >= 0; p--) {
        if (blocks[p].kind != 'image' &&
            blocks[p].readableSentence.trim().isNotEmpty) {
          final t = blocks[p].readableSentence.trim();
          prevTail = t.length > 14 ? t.substring(t.length - 14) : t;
          break;
        }
      }
      if (prevTail != null && prevTail.isNotEmpty) {
        final pos = out.indexOf(prevTail);
        if (pos >= 0) {
          final insertAt = pos + prevTail.length;
          out =
              '${out.substring(0, insertAt)}\n![$alt]($src)\n${out.substring(insertAt)}';
          continue;
        }
      }
      out = '$out\n\n![$alt]($src)';
      continue;
    }

    // 3. Adjacent paragraph boundary match for captionless images (`prevTail` ... `nextHead`)
    if (alt.isEmpty && idx > 0 && idx + 1 < blocks.length) {
      final prevTxt = blocks[idx - 1].readableSentence.trim();
      final nextTxt = blocks[idx + 1].readableSentence.trim();
      if (prevTxt.length >= 8 && nextTxt.length >= 8) {
        final prevTail =
            prevTxt.length > 14 ? prevTxt.substring(prevTxt.length - 14) : prevTxt;
        final nextHead =
            nextTxt.length > 14 ? nextTxt.substring(0, 14) : nextTxt;
        final pIdx = out.indexOf(prevTail);
        final nIdx = pIdx >= 0
            ? out.indexOf(nextHead, pIdx + prevTail.length)
            : -1;
        if (pIdx >= 0 && nIdx >= pIdx + prevTail.length && (nIdx - (pIdx + prevTail.length)) <= 16) {
          final insertAt = pIdx + prevTail.length;
          out =
              '${out.substring(0, insertAt)}\n![]($src)\n${out.substring(insertAt)}';
        }
      }
    }
  }
  return out;
}

/// Pure Flutter 120Hz Streaming-Safe GFM Markdown + LaTeX Renderer.
/// Handles headings, horizontal rules, ordered/unordered lists (including CJK
/// indented continuation paragraphs), blockquotes, fenced code blocks (even
/// unclosed during live token streaming), GFM tables, links, inline code,
/// bold/italic (including CJK spacing quirks like `**标题（注解） **`), and `$...$`/`$$...$$` math.
class NativeMarkdownView extends StatelessWidget {
  final String markdown;
  final ReaderPalette palette;
  final double baseFontSize;
  final double lineHeight;
  final Color? textColorOverride;
  final bool selectable;
  final String? sourceUrl;
  final double maxImageHeight;
  final void Function(String url, String label)? onLinkTap;

  const NativeMarkdownView({
    super.key,
    required this.markdown,
    required this.palette,
    this.baseFontSize = 13.5,
    this.lineHeight = 1.56,
    this.textColorOverride,
    this.selectable = true,
    this.sourceUrl,
    this.maxImageHeight = 280.0,
    this.onLinkTap,
  });

  @override
  Widget build(BuildContext context) {
    final blocks = _parseMarkdownBlocks(markdown);
    if (blocks.isEmpty) {
      return const SizedBox.shrink();
    }

    final fgColor = textColorOverride ?? palette.textPrimary;
    final baseStyle = TextStyle(
      fontSize: baseFontSize,
      height: lineHeight,
      color: fgColor,
    );

    final column = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < blocks.length; i++) ...[
          if (i > 0) SizedBox(height: _spacingBefore(blocks[i - 1], blocks[i])),
          _buildBlockWidget(context, blocks[i], baseStyle, fgColor),
        ],
      ],
    );

    if (!selectable) return column;
    return SelectionArea(child: column);
  }

  double _spacingBefore(_MdBlock prev, _MdBlock curr) {
    if (curr is _HeadingBlock) return 12.0;
    if (curr is _DividerBlock || prev is _DividerBlock) return 10.0;
    if (prev is _ListItemBlock && curr is _ListItemBlock) return 6.0;
    return 8.0;
  }

  Widget _buildBlockWidget(
    BuildContext context,
    _MdBlock block,
    TextStyle baseStyle,
    Color fgColor,
  ) {
    switch (block) {
      case _HeadingBlock(:final level, :final text):
        final scale = switch (level) {
          1 => 1.32,
          2 => 1.20,
          3 => 1.11,
          4 => 1.04,
          _ => 1.0,
        };
        final style = baseStyle.copyWith(
          fontSize: baseFontSize * scale,
          fontWeight: FontWeight.w800,
          height: 1.36,
          color: fgColor,
        );
        return Text.rich(
          TextSpan(children: _parseInlineSpans(text, style)),
        );

      case _DividerBlock():
        return Divider(
          height: 8,
          thickness: 1,
          color: palette.border,
        );

      case _ParagraphBlock(:final text):
        return Text.rich(
          TextSpan(children: _parseInlineSpans(text, baseStyle)),
        );

      case _BlockquoteBlock(:final lines):
        final quoteText = lines.join('\n');
        final quoteStyle = baseStyle.copyWith(
          color: palette.textSecondary,
          fontStyle: FontStyle.normal,
        );
        return Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(11, 7, 10, 7),
          decoration: BoxDecoration(
            color: palette.accentSoft.withValues(alpha: 0.35),
            borderRadius: const BorderRadius.only(
              topRight: Radius.circular(8),
              bottomRight: Radius.circular(8),
            ),
            border: Border(
              left: BorderSide(color: palette.accent, width: 3),
            ),
          ),
          child: Text.rich(
            TextSpan(children: _parseInlineSpans(quoteText, quoteStyle)),
          ),
        );

      case _ListItemBlock(
          :final indentLevel,
          :final marker,
          :final isOrdered,
          :final lines
        ):
        final leftPad = (indentLevel * 14.0).clamp(0.0, 56.0);
        return Padding(
          padding: EdgeInsets.only(left: leftPad),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: isOrdered ? 24 : 16,
                child: Padding(
                  padding: EdgeInsets.only(top: isOrdered ? 0.5 : 1.0),
                  child: Text(
                    isOrdered ? marker : '•',
                    style: baseStyle.copyWith(
                      fontWeight: FontWeight.w700,
                      color: palette.accent,
                    ),
                  ),
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var idx = 0; idx < lines.length; idx++) ...[
                      if (idx > 0) const SizedBox(height: 3),
                      Text.rich(
                        TextSpan(
                          children: _parseInlineSpans(
                            lines[idx],
                            idx == 0
                                ? baseStyle
                                : baseStyle.copyWith(
                                    color: palette.textSecondary,
                                  ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        );

      case _CodeFenceBlock(:final language, :final code):
        return _CodeBlockCard(
          language: language,
          code: code,
          palette: palette,
          fontSize: (baseFontSize - 1.0).clamp(11.0, 16.0),
        );

      case _MathDisplayBlock(:final latex):
        return Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: palette.surfaceElevated.withValues(alpha: 0.6),
            borderRadius: BorderRadius.circular(8),
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Math.tex(
              latex,
              mathStyle: MathStyle.display,
              textStyle: baseStyle,
            ),
          ),
        );

      case _ImageMdBlock(:final alt, :final url):
        return _MarkdownInlineImageCard(
          alt: alt,
          url: url,
          palette: palette,
          sourceUrl: sourceUrl,
          maxImageHeight: maxImageHeight,
        );

      case _TableBlock(:final headers, :final rows):
        final colCount = [
          headers.length,
          for (final r in rows) r.length,
        ].fold<int>(0, (prev, n) => n > prev ? n : prev);
        if (colCount == 0) return const SizedBox.shrink();
        final showHeaderRow =
            headers.isNotEmpty && headers.any((h) => h.trim().isNotEmpty);
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Container(
            decoration: BoxDecoration(
              color: palette.surface,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: palette.border),
            ),
            clipBehavior: Clip.antiAlias,
            child: Table(
              defaultColumnWidth: const IntrinsicColumnWidth(),
              border: TableBorder.symmetric(
                inside: BorderSide(color: palette.border, width: 0.8),
              ),
              children: [
                if (showHeaderRow)
                  TableRow(
                    decoration: BoxDecoration(color: palette.surfaceElevated),
                    children: [
                      for (var c = 0; c < colCount; c++)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 7,
                          ),
                          child: Text.rich(
                            TextSpan(
                              children: _parseInlineSpans(
                                c < headers.length ? headers[c] : '',
                                baseStyle.copyWith(
                                  fontWeight: FontWeight.w700,
                                  fontSize: baseFontSize - 0.5,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                for (var rIdx = 0; rIdx < rows.length; rIdx++)
                  TableRow(
                    decoration: BoxDecoration(
                      color: rIdx.isOdd
                          ? palette.surfaceElevated.withValues(alpha: 0.32)
                          : palette.surface,
                    ),
                    children: [
                      for (var c = 0; c < colCount; c++)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          child: Text.rich(
                            TextSpan(
                              children: _parseInlineSpans(
                                c < rows[rIdx].length ? rows[rIdx][c] : '',
                                baseStyle.copyWith(fontSize: baseFontSize - 0.5),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        );
    }
  }

  // ---------------------------------------------------------------------------
  // Block Parser (Streaming-Tolerant)
  // ---------------------------------------------------------------------------

  static final RegExp _headingRe = RegExp(r'^\s{0,3}(#{1,6})\s+(.+?)\s*$');
  static final RegExp _imgLineRe = RegExp(r'^\s*!\[([^\]]*)\]\(([^)\s]+)\)\s*$');
  static final RegExp _inlineImgSplitRe = RegExp(r'!\[([^\]]*)\]\(([^)\s]+)\)');
  static final RegExp _hrRe = RegExp(r'^\s{0,3}(?:-\s*){3,}$|^\s{0,3}(?:\*\s*){3,}$|^\s{0,3}(?:_\s*){3,}$');
  static final RegExp _fenceRe = RegExp(r'^\s{0,3}(```+|~~~+)\s*([^\s`~]*)\s*$');
  static final RegExp _ulRe = RegExp(r'^(\s*)[-*+•]\s+(.+)$');
  static final RegExp _olRe = RegExp(r'^(\s*)(\d+[.)])\s+(.+)$');
  static final RegExp _tableSepRe = _markdownTableSepLineRe;

  List<String> _expandInlineImageLines(List<String> rawLines) {
    final out = <String>[];
    String? activeFenceChar;
    int activeFenceLen = 0;

    for (final line in rawLines) {
      final fenceMatch = _fenceRe.firstMatch(line);
      if (activeFenceChar == null && fenceMatch != null) {
        final marker = fenceMatch.group(1)!;
        activeFenceChar = marker[0];
        activeFenceLen = marker.length;
        out.add(line);
        continue;
      }
      if (activeFenceChar != null) {
        final closeCandidate = line.trim();
        if (closeCandidate.startsWith(activeFenceChar * activeFenceLen) &&
            closeCandidate.replaceAll(activeFenceChar, '').trim().isEmpty) {
          activeFenceChar = null;
          activeFenceLen = 0;
        }
        out.add(line);
        continue;
      }

      if (!line.contains('![') || _imgLineRe.hasMatch(line)) {
        out.add(line);
        continue;
      }

      final matches = _inlineImgSplitRe.allMatches(line).toList();
      if (matches.isEmpty) {
        out.add(line);
        continue;
      }

      var cursor = 0;
      for (final m in matches) {
        final before = line.substring(cursor, m.start).trim();
        if (before.isNotEmpty) out.add(before);
        out.add(line.substring(m.start, m.end).trim());
        cursor = m.end;
      }
      final tail = line.substring(cursor).trim();
      if (tail.isNotEmpty) out.add(tail);
    }
    return out;
  }

  List<_MdBlock> _parseMarkdownBlocks(String raw) {
    final normalized = raw.replaceAll('\r\n', '\n');
    final lines = _expandInlineImageLines(normalized.split('\n'));
    final blocks = <_MdBlock>[];

    var i = 0;
    while (i < lines.length) {
      final line = lines[i];
      final trimmed = line.trim();

      if (trimmed.isEmpty) {
        i++;
        continue;
      }

      // 1. Fenced code block (` ```lang `)
      final fenceMatch = _fenceRe.firstMatch(line);
      if (fenceMatch != null) {
        final fenceMarker = fenceMatch.group(1)!;
        final fenceChar = fenceMarker[0];
        final lang = fenceMatch.group(2) ?? '';
        final codeLines = <String>[];
        i++;
        while (i < lines.length) {
          final closeCandidate = lines[i].trim();
          if (closeCandidate.startsWith(fenceChar * fenceMarker.length) &&
              closeCandidate
                  .replaceAll(fenceChar, '')
                  .trim()
                  .isEmpty) {
            i++;
            break;
          }
          codeLines.add(lines[i]);
          i++;
        }
        blocks.add(_CodeFenceBlock(language: lang, code: codeLines.join('\n')));
        continue;
      }

      // 2. Display math block (`$$ ... $$` or `\[ ... \]`)
      if (trimmed.startsWith(r'$$') || trimmed.startsWith(r'\[')) {
        final isDollar = trimmed.startsWith(r'$$');
        final closeToken = isDollar ? r'$$' : r'\]';
        final afterOpen = trimmed.substring(2).trim();
        if (afterOpen.endsWith(closeToken) && afterOpen.length >= 2) {
          final inner =
              afterOpen.substring(0, afterOpen.length - 2).trim();
          if (inner.isNotEmpty) {
            blocks.add(_MathDisplayBlock(latex: inner));
          }
          i++;
          continue;
        }
        final mathLines = <String>[];
        if (afterOpen.isNotEmpty) mathLines.add(afterOpen);
        i++;
        while (i < lines.length) {
          final l = lines[i].trim();
          if (l.endsWith(closeToken)) {
            final beforeClose = l.substring(0, l.length - 2).trim();
            if (beforeClose.isNotEmpty) mathLines.add(beforeClose);
            i++;
            break;
          }
          mathLines.add(lines[i]);
          i++;
        }
        blocks.add(_MathDisplayBlock(latex: mathLines.join('\n').trim()));
        continue;
      }

      // 3. Horizontal rule (`---`, `***`)
      if (_hrRe.hasMatch(line)) {
        blocks.add(const _DividerBlock());
        i++;
        continue;
      }

      // 4. Heading (`#` .. `######`)
      final hMatch = _headingRe.firstMatch(line);
      if (hMatch != null) {
        blocks.add(
          _HeadingBlock(
            level: hMatch.group(1)!.length,
            text: hMatch.group(2)!,
          ),
        );
        i++;
        continue;
      }

      // 4.5. Standalone image (`![alt](url)`)
      final imgMatch = _imgLineRe.firstMatch(line);
      if (imgMatch != null) {
        blocks.add(
          _ImageMdBlock(
            alt: imgMatch.group(1)?.trim() ?? '',
            url: imgMatch.group(2)!.trim(),
          ),
        );
        i++;
        continue;
      }

      // 5. GFM Table (`| a | b |` followed by `|---|---|`)
      if (trimmed.contains('|') &&
          i + 1 < lines.length &&
          _tableSepRe.hasMatch(lines[i + 1])) {
        final headers = _splitTableRow(lines[i]);
        i += 2; // skip header + separator
        final rows = <List<String>>[];
        while (i < lines.length) {
          final rowTrim = lines[i].trim();
          if (rowTrim.isEmpty || !rowTrim.contains('|')) break;
          rows.add(_splitTableRow(lines[i]));
          i++;
        }
        blocks.add(_TableBlock(headers: headers, rows: rows));
        continue;
      }

      // 6. Blockquote (`> ...`)
      if (trimmed.startsWith('>')) {
        final qLines = <String>[];
        while (i < lines.length && lines[i].trim().startsWith('>')) {
          var q = lines[i].trim().substring(1);
          if (q.startsWith(' ')) q = q.substring(1);
          qLines.add(q);
          i++;
        }
        blocks.add(_BlockquoteBlock(lines: qLines));
        continue;
      }

      // 7. Ordered / Unordered List Item (with indented continuation lines!)
      final ulMatch = _ulRe.firstMatch(line);
      final olMatch = ulMatch == null ? _olRe.firstMatch(line) : null;
      if (ulMatch != null || olMatch != null) {
        final leadingSpaces = (ulMatch?.group(1) ?? olMatch!.group(1)!).length;
        final indentLevel = leadingSpaces ~/ 2;
        final isOrdered = olMatch != null;
        final marker = isOrdered ? olMatch.group(2)! : '•';
        final itemLines = <String>[
          (ulMatch != null ? ulMatch.group(2)! : olMatch!.group(3)!).trim(),
        ];
        i++;
        while (i < lines.length) {
          final nextLine = lines[i];
          final nextTrim = nextLine.trim();
          if (nextTrim.isEmpty) break;
          if (_headingRe.hasMatch(nextLine) ||
              _hrRe.hasMatch(nextLine) ||
              _fenceRe.hasMatch(nextLine) ||
              nextTrim.startsWith('>') ||
              _ulRe.hasMatch(nextLine) ||
              _olRe.hasMatch(nextLine)) {
            break;
          }
          // Continuation line (indented or tight paragraph directly below list item)
          if (nextLine.startsWith('  ') || nextLine.startsWith('\t')) {
            itemLines.add(nextTrim);
            i++;
          } else {
            break;
          }
        }
        blocks.add(
          _ListItemBlock(
            indentLevel: indentLevel,
            marker: marker,
            isOrdered: isOrdered,
            lines: itemLines,
          ),
        );
        continue;
      }

      // 8. Normal Paragraph (merge consecutive plain lines)
      final pLines = <String>[trimmed];
      i++;
      while (i < lines.length) {
        final next = lines[i];
        final nextTrim = next.trim();
        if (nextTrim.isEmpty ||
            _headingRe.hasMatch(next) ||
            _imgLineRe.hasMatch(next) ||
            _hrRe.hasMatch(next) ||
            _fenceRe.hasMatch(next) ||
            nextTrim.startsWith('>') ||
            nextTrim.startsWith(r'$$') ||
            nextTrim.startsWith(r'\[') ||
            _ulRe.hasMatch(next) ||
            _olRe.hasMatch(next) ||
            (nextTrim.contains('|') &&
                i + 1 < lines.length &&
                _tableSepRe.hasMatch(lines[i + 1]))) {
          break;
        }
        pLines.add(nextTrim);
        i++;
      }
      blocks.add(_ParagraphBlock(text: pLines.join('\n')));
    }

    return blocks;
  }

  List<String> _splitTableRow(String line) {
    var s = line.trim();
    if (s.startsWith('|')) s = s.substring(1);
    if (s.endsWith('|') && !s.endsWith(r'\|')) {
      s = s.substring(0, s.length - 1);
    }
    final cells = <String>[];
    final buf = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (s[i] == r'\' && i + 1 < s.length && s[i + 1] == '|') {
        buf.write('|');
        i++;
      } else if (s[i] == '|') {
        cells.add(buf.toString().trim());
        buf.clear();
      } else {
        buf.write(s[i]);
      }
    }
    cells.add(buf.toString().trim());
    return cells;
  }

  // ---------------------------------------------------------------------------
  // Inline Parser (Bold/Italic CJK-tolerant, Code, Strikethrough, Links, Math)
  // ---------------------------------------------------------------------------

  List<InlineSpan> _parseInlineSpans(String input, TextStyle style) {
    if (input.isEmpty) return const [];
    final spans = <InlineSpan>[];
    final buf = StringBuffer();

    void flushPlain() {
      if (buf.isNotEmpty) {
        spans.add(TextSpan(text: buf.toString(), style: style));
        buf.clear();
      }
    }

    var idx = 0;
    final len = input.length;

    while (idx < len) {
      // 1. Inline code `` `...` ``
      if (input[idx] == '`') {
        final closeIdx = input.indexOf('`', idx + 1);
        if (closeIdx > idx + 1) {
          flushPlain();
          final codeText = input.substring(idx + 1, closeIdx);
          spans.add(
            WidgetSpan(
              alignment: PlaceholderAlignment.baseline,
              baseline: TextBaseline.alphabetic,
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 2),
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: palette.surfaceElevated,
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(
                    color: palette.border.withValues(alpha: 0.8),
                  ),
                ),
                child: Text(
                  codeText,
                  style: style.copyWith(
                    fontSize: (style.fontSize ?? baseFontSize) * 0.90,
                    fontFamily: 'Menlo',
                    color: palette.accent,
                    height: 1.3,
                  ),
                ),
              ),
            ),
          );
          idx = closeIdx + 1;
          continue;
        }
      }

      // 2. Bold + Italic `***...***`
      if (idx + 2 < len && input.startsWith('***', idx)) {
        final closeIdx = input.indexOf('***', idx + 3);
        if (closeIdx > idx + 3) {
          final inner = input.substring(idx + 3, closeIdx).trim();
          if (inner.isNotEmpty) {
            flushPlain();
            spans.addAll(
              _parseInlineSpans(
                inner,
                style.copyWith(
                  fontWeight: FontWeight.w800,
                  fontStyle: FontStyle.italic,
                ),
              ),
            );
            idx = closeIdx + 3;
            continue;
          }
        }
      }

      // 3. Bold `**...**` (CJK spacing tolerant, e.g. `**童年记忆（概念起点） **`)
      if (idx + 1 < len && input.startsWith('**', idx)) {
        final closeIdx = input.indexOf('**', idx + 2);
        if (closeIdx > idx + 2) {
          final inner = input.substring(idx + 2, closeIdx).trim();
          if (inner.isNotEmpty) {
            flushPlain();
            spans.addAll(
              _parseInlineSpans(
                inner,
                style.copyWith(fontWeight: FontWeight.w700),
              ),
            );
            idx = closeIdx + 2;
            continue;
          }
        }
      }

      // 4. Strikethrough `~~...~~`
      if (idx + 1 < len && input.startsWith('~~', idx)) {
        final closeIdx = input.indexOf('~~', idx + 2);
        if (closeIdx > idx + 2) {
          final inner = input.substring(idx + 2, closeIdx);
          if (inner.trim().isNotEmpty) {
            flushPlain();
            spans.addAll(
              _parseInlineSpans(
                inner,
                style.copyWith(decoration: TextDecoration.lineThrough),
              ),
            );
            idx = closeIdx + 2;
            continue;
          }
        }
      }

      // 5. Italic `*...*` (avoid matching stray `*` in math/multiplication)
      if (input[idx] == '*' && (idx + 1 < len && input[idx + 1] != ' ')) {
        final closeIdx = input.indexOf('*', idx + 1);
        if (closeIdx > idx + 1 && input[closeIdx - 1] != ' ') {
          final inner = input.substring(idx + 1, closeIdx);
          if (!inner.contains('\n')) {
            flushPlain();
            spans.addAll(
              _parseInlineSpans(
                inner,
                style.copyWith(fontStyle: FontStyle.italic),
              ),
            );
            idx = closeIdx + 1;
            continue;
          }
        }
      }

      // 6. Markdown Link `[label](url)`
      if (input[idx] == '[') {
        final closeBracket = input.indexOf('](', idx + 1);
        if (closeBracket > idx + 1) {
          final closeParen = input.indexOf(')', closeBracket + 2);
          if (closeParen > closeBracket + 2) {
            final label = input.substring(idx + 1, closeBracket);
            final urlStr = input.substring(closeBracket + 2, closeParen).trim();
            if (!label.contains('\n') && !urlStr.contains(' ')) {
              flushPlain();
              if (urlStr.startsWith('rqcite://')) {
                final isExternal = urlStr == 'rqcite://external';
                final badgeColor = isExternal
                    ? const Color(0xFF6366F1)
                    : palette.accent;
                spans.add(
                  WidgetSpan(
                    alignment: PlaceholderAlignment.middle,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2.5),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(999),
                        onTap: onLinkTap == null
                            ? null
                            : () => onLinkTap!(urlStr, label),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6.5,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: badgeColor.withValues(
                              alpha: palette.isDark ? 0.22 : 0.13,
                            ),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: badgeColor.withValues(alpha: 0.55),
                              width: 0.9,
                            ),
                          ),
                          child: Text(
                            label,
                            style: TextStyle(
                              fontSize: (baseFontSize * 0.80).clamp(10.5, 12.5),
                              fontWeight: FontWeight.w700,
                              height: 1.2,
                              color: badgeColor,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
                idx = closeParen + 1;
                continue;
              }
              spans.add(
                TextSpan(
                  text: label,
                  style: style.copyWith(
                    color: palette.accent,
                    decoration: TextDecoration.underline,
                    decorationColor: palette.accent,
                  ),
                  recognizer: TapGestureRecognizer()
                    ..onTap = () {
                      if (onLinkTap != null) {
                        onLinkTap!(urlStr, label);
                        return;
                      }
                      final uri = Uri.tryParse(urlStr);
                      if (uri != null) {
                        launchUrl(uri, mode: LaunchMode.externalApplication);
                      }
                    },
                ),
              );
              idx = closeParen + 1;
              continue;
            }
          }
        }
      }

      // 7. Inline LaTeX Math `$...$` (currency-safe: `$100` stays plain text)
      if (input[idx] == r'$' &&
          (idx == 0 || input[idx - 1] != r'\') &&
          idx + 2 < len &&
          input[idx + 1] != r'$' &&
          input[idx + 1] != ' ') {
        final closeIdx = input.indexOf(r'$', idx + 1);
        if (closeIdx > idx + 1 && input[closeIdx - 1] != ' ') {
          final expr = input.substring(idx + 1, closeIdx);
          final looksLikePlainCurrency =
              RegExp(r'^\d+(?:[.,]\d+)?$').hasMatch(expr);
          if (!looksLikePlainCurrency && !expr.contains('\n')) {
            flushPlain();
            spans.add(
              WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: Math.tex(
                    expr,
                    mathStyle: MathStyle.text,
                    textStyle: style,
                  ),
                ),
              ),
            );
            idx = closeIdx + 1;
            continue;
          }
        }
      }

      buf.write(input[idx]);
      idx++;
    }

    flushPlain();
    return spans;
  }
}

sealed class _MdBlock {
  const _MdBlock();
}

class _HeadingBlock extends _MdBlock {
  final int level;
  final String text;
  const _HeadingBlock({required this.level, required this.text});
}

class _DividerBlock extends _MdBlock {
  const _DividerBlock();
}

class _ParagraphBlock extends _MdBlock {
  final String text;
  const _ParagraphBlock({required this.text});
}

class _BlockquoteBlock extends _MdBlock {
  final List<String> lines;
  const _BlockquoteBlock({required this.lines});
}

class _ListItemBlock extends _MdBlock {
  final int indentLevel;
  final String marker;
  final bool isOrdered;
  final List<String> lines;
  const _ListItemBlock({
    required this.indentLevel,
    required this.marker,
    required this.isOrdered,
    required this.lines,
  });
}

class _CodeFenceBlock extends _MdBlock {
  final String language;
  final String code;
  const _CodeFenceBlock({required this.language, required this.code});
}

class _MathDisplayBlock extends _MdBlock {
  final String latex;
  const _MathDisplayBlock({required this.latex});
}

class _TableBlock extends _MdBlock {
  final List<String> headers;
  final List<List<String>> rows;
  const _TableBlock({required this.headers, required this.rows});
}

class _ImageMdBlock extends _MdBlock {
  final String alt;
  final String url;
  const _ImageMdBlock({required this.alt, required this.url});
}

class _MarkdownInlineImageCard extends StatelessWidget {
  final String alt;
  final String url;
  final ReaderPalette palette;
  final String? sourceUrl;
  final double maxImageHeight;

  const _MarkdownInlineImageCard({
    required this.alt,
    required this.url,
    required this.palette,
    this.sourceUrl,
    this.maxImageHeight = 280.0,
  });

  static Map<String, String> _refererHeaders(
    String rawUrl,
    String? articleSourceUrl,
  ) {
    final lower = rawUrl.toLowerCase();
    if (lower.contains('qpic.cn') || lower.contains('qq.com')) {
      return const {
        'Referer': 'https://mp.weixin.qq.com/',
        'User-Agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)',
      };
    }
    if (lower.contains('zhimg.com') || lower.contains('zhihu.com')) {
      return const {
        'Referer': 'https://www.zhihu.com/',
        'User-Agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)',
      };
    }
    if (lower.contains('hdslb.com') || lower.contains('bilibili.com')) {
      return const {
        'Referer': 'https://www.bilibili.com/',
        'User-Agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)',
      };
    }
    if (articleSourceUrl != null && articleSourceUrl.startsWith('http')) {
      final uri = Uri.tryParse(articleSourceUrl);
      if (uri != null && uri.host.isNotEmpty) {
        return {
          'Referer': '${uri.scheme}://${uri.host}/',
          'User-Agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)',
        };
      }
    }
    return const {};
  }

  void _openZoom(BuildContext context, Map<String, String> headers) {
    showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.86),
      builder: (ctx) => Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              onTap: () => Navigator.of(ctx).pop(),
              child: InteractiveViewer(
                minScale: 0.6,
                maxScale: 5.0,
                child: Center(
                  child: CachedNetworkImage(
                    imageUrl: url,
                    httpHeaders: headers,
                    fit: BoxFit.contain,
                  ),
                ),
              ),
            ),
          ),
          if (alt.isNotEmpty)
            Positioned(
              left: 20,
              right: 20,
              bottom: 28,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.68),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    alt,
                    textAlign: TextAlign.center,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ),
          Positioned(
            top: 24,
            right: 24,
            child: ShadButton.secondary(
              width: 36,
              height: 36,
              padding: EdgeInsets.zero,
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Icon(LucideIcons.x, size: 16),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final headers = _refererHeaders(url, sourceUrl);
    return SelectionContainer.disabled(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            key: ValueKey('md_inline_img_tap_$url'),
            behavior: HitTestBehavior.opaque,
            onTap: () => _openZoom(context, headers),
            child: Stack(
              children: [
                Container(
                  decoration: BoxDecoration(
                    color: palette.surfaceElevated.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: palette.border.withValues(alpha: 0.75),
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: maxImageHeight),
                    child: CachedNetworkImage(
                      imageUrl: url,
                      httpHeaders: headers,
                      fit: BoxFit.contain,
                      placeholder: (_, __) => Container(
                        height: 104,
                        width: double.infinity,
                        color: palette.surfaceElevated,
                        alignment: Alignment.center,
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: palette.accent,
                          ),
                        ),
                      ),
                      errorWidget: (_, __, ___) => Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: palette.surfaceElevated,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              LucideIcons.image,
                              size: 14,
                              color: palette.accent,
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                alt.isNotEmpty ? alt : url,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: palette.textSecondary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  right: 7,
                  bottom: 7,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.56),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          LucideIcons.zoomIn,
                          size: 11,
                          color: Colors.white,
                        ),
                        SizedBox(width: 3),
                        Text(
                          '放大',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (alt.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              alt,
              style: TextStyle(fontSize: 11.5, color: palette.textMuted),
            ),
          ],
        ],
      ),
    );
  }
}

class _CodeBlockCard extends StatefulWidget {
  final String language;
  final String code;
  final ReaderPalette palette;
  final double fontSize;

  const _CodeBlockCard({
    required this.language,
    required this.code,
    required this.palette,
    required this.fontSize,
  });

  @override
  State<_CodeBlockCard> createState() => _CodeBlockCardState();
}

class _CodeBlockCardState extends State<_CodeBlockCard> {
  bool _copied = false;

  void _copyCode() {
    Clipboard.setData(ClipboardData(text: widget.code));
    setState(() => _copied = true);
    Future<void>.delayed(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: palette.surfaceElevated.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: palette.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            height: 28,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            color: palette.surfaceElevated.withValues(alpha: 0.7),
            child: Row(
              children: [
                Text(
                  widget.language.isEmpty ? 'code' : widget.language,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: palette.textMuted,
                  ),
                ),
                const Spacer(),
                InkWell(
                  borderRadius: BorderRadius.circular(5),
                  onTap: _copyCode,
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _copied ? LucideIcons.check : LucideIcons.copy,
                          size: 11.5,
                          color: _copied ? palette.accent : palette.textMuted,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          _copied ? '已复制' : '复制',
                          style: TextStyle(
                            fontSize: 11,
                            color: _copied ? palette.accent : palette.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(10),
            child: Text(
              widget.code,
              style: TextStyle(
                fontSize: widget.fontSize,
                height: 1.45,
                fontFamily: 'Menlo',
                color: palette.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
