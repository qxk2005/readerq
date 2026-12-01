use crate::models::{ArticleBlock, Highlight, InlineSpan};
use ammonia::Builder;
use once_cell::sync::Lazy;
use regex::Regex;
use scraper::{ElementRef, Html, Node};
use std::collections::{HashMap, HashSet};
use url::Url;

static DISPLAY_MATH_DOLLAR_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"\$\$([\s\S]+?)\$\$").unwrap());
static DISPLAY_MATH_BRACKET_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"\\\[([\s\S]+?)\\\]").unwrap());
static INLINE_MATH_PAREN_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"\\\(([^\n]+?)\\\)").unwrap());
// Conservative single-$ math: forbids leading/trailing space and pure currency like "$10 to $50"
static INLINE_MATH_SINGLE_DOLLAR_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(r"(?P<pre>^|[^\\$\d])\$(?P<math>[^\s$][^$\n]{0,180}?[^\s$]|[^\s$\d])\$(?P<post>[^$\d]|$)").unwrap()
});
static MD_IMG_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"!\[([^\]]*)\]\(([^)]+)\)").unwrap());
static MD_HEADING_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"^(#{1,6})\s+(.+)$").unwrap());
static MD_UL_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"^[-*•]\s+(.+)$").unwrap());
static MD_OL_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"^(\d+)\.\s+(.+)$").unwrap());
static MD_LINK_INLINE_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"(\*\*[^*]+\*\*|\*[^*\n]+\*|`[^`\n]+`|\[[^\]]+\]\([^)]+\))").unwrap());
static THINK_BLOCK_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"(?s)<think>.*?</think>").unwrap());

/// UTF-16 code unit length (matches Dart String.length & JS DOM textContent.length).
#[inline]
pub fn utf16_len(s: &str) -> usize {
    s.encode_utf16().count()
}

pub fn strip_llm_think_blocks(input: &str) -> String {
    let cleaned = THINK_BLOCK_RE.replace_all(input, "");
    // Also strip an unclosed trailing <think>... during live streaming
    if let Some(idx) = cleaned.find("<think>") {
        if cleaned[idx..].find("</think>").is_none() {
            return cleaned[..idx].trim_end().to_string();
        }
    }
    cleaned.trim().to_string()
}

pub fn resolve_image_url(src: &str, base_url: Option<&str>) -> String {
    let trimmed = src.trim();
    if trimmed.is_empty() || trimmed.starts_with("data:") {
        return trimmed.to_string();
    }
    if trimmed.starts_with("//") {
        return format!("https:{trimmed}");
    }
    if trimmed.starts_with("http://") || trimmed.starts_with("https://") {
        return trimmed.to_string();
    }
    if let Some(base) = base_url {
        if let Ok(parsed_base) = Url::parse(base) {
            if let Ok(joined) = parsed_base.join(trimmed) {
                return joined.to_string();
            }
        }
    }
    trimmed.to_string()
}

/// Sanitize untrusted article HTML while preserving semantic reading elements.
pub fn sanitize_article_html(raw_html: &str) -> String {
    let mut tags: HashSet<&str> = [
        "article", "section", "div", "p", "span", "br", "hr", "h1", "h2", "h3", "h4", "h5", "h6",
        "blockquote", "pre", "code", "ul", "ol", "li", "strong", "b", "em", "i", "u", "s", "del",
        "mark", "sup", "sub", "a", "img", "figure", "figcaption", "table", "thead", "tbody", "tr",
        "th", "td",
    ]
    .into_iter()
    .collect();
    tags.insert("math");

    let mut tag_attrs: HashMap<&str, HashSet<&str>> = HashMap::new();
    tag_attrs.insert("a", ["href", "title"].into_iter().collect());
    tag_attrs.insert(
        "img",
        ["src", "data-src", "data-original", "alt", "title"]
            .into_iter()
            .collect(),
    );
    tag_attrs.insert("code", ["class"].into_iter().collect());
    tag_attrs.insert("pre", ["class"].into_iter().collect());

    Builder::new()
        .tags(tags)
        .tag_attributes(tag_attrs)
        .link_rel(Some("noopener noreferrer"))
        .clean(raw_html)
        .to_string()
}

/// Parse sanitized HTML into structured reading AST blocks with deterministic UTF-16 character offsets.
pub fn parse_html_to_blocks(raw_html: &str, base_url: Option<&str>) -> (String, Vec<ArticleBlock>) {
    if raw_html.trim().is_empty() {
        return (String::new(), Vec::new());
    }
    let clean = sanitize_article_html(raw_html);
    let doc = Html::parse_fragment(&clean);
    let mut blocks: Vec<ArticleBlock> = Vec::new();
    let mut full_utf16_cursor: usize = 0;
    let mut plain_buf = String::with_capacity(clean.len() / 2);

    fn push_plain(plain_buf: &mut String, cursor: &mut usize, text: &str) -> (usize, usize) {
        if !plain_buf.is_empty() && !text.is_empty() {
            plain_buf.push('\n');
            *cursor += 1;
        }
        let start = *cursor;
        plain_buf.push_str(text);
        *cursor += utf16_len(text);
        (start, *cursor)
    }

    /// Trims leading/trailing whitespace from `raw_text` (`base_offset == 0`) and re-anchors
    /// every `InlineSpan` so `plain_u16[sp.char_start .. sp.char_end] == sp.text.encode_utf16()`
    /// holds with 0-character drift!
    fn realign_trimmed_spans(
        raw_text: &str,
        trimmed: &str,
        block_start: usize,
        spans: Vec<InlineSpan>,
    ) -> Vec<InlineSpan> {
        let lead_bytes = raw_text.len().saturating_sub(raw_text.trim_start().len());
        let keep_start = utf16_len(&raw_text[..lead_bytes]);
        let trim_u16 = utf16_len(trimmed);
        let keep_end = keep_start + trim_u16;

        let mut out = Vec::with_capacity(spans.len());
        for mut sp in spans {
            let cs = sp.char_start.max(keep_start);
            let ce = sp.char_end.min(keep_end);
            if ce <= cs {
                continue;
            }
            if !sp.math && (cs > sp.char_start || ce < sp.char_end) {
                let u16_vec: Vec<u16> = sp.text.encode_utf16().collect();
                let rel_s = (cs - sp.char_start).min(u16_vec.len());
                let rel_e = (ce - sp.char_start).min(u16_vec.len());
                if rel_e <= rel_s {
                    continue;
                }
                if let Ok(sliced) = String::from_utf16(&u16_vec[rel_s..rel_e]) {
                    sp.text = sliced;
                }
            }
            sp.char_start = block_start + (cs - keep_start);
            sp.char_end = block_start + (ce - keep_start);
            out.push(sp);
        }
        out
    }

    fn collect_inline_spans(
        el: ElementRef,
        bold: bool,
        italic: bool,
        code: bool,
        link: Option<String>,
        base_offset: usize,
        local_cursor: &mut usize,
        out_text: &mut String,
        spans: &mut Vec<InlineSpan>,
    ) {
        for child in el.children() {
            match child.value() {
                Node::Text(t) => {
                    let normalized = collapse_inline_ws(&t.text, code);
                    if normalized.is_empty() {
                        continue;
                    }
                    append_text_with_math(
                        &normalized,
                        bold,
                        italic,
                        code,
                        link.clone(),
                        base_offset,
                        local_cursor,
                        out_text,
                        spans,
                    );
                }
                Node::Element(ce) => {
                    let tag = ce.name();
                    if tag == "br" {
                        out_text.push('\n');
                        let s = base_offset + *local_cursor;
                        *local_cursor += 1;
                        spans.push(InlineSpan {
                            text: "\n".to_string(),
                            bold,
                            italic,
                            code,
                            math: false,
                            link: None,
                            char_start: s,
                            char_end: base_offset + *local_cursor,
                        });
                        continue;
                    }
                    if let Some(child_ref) = ElementRef::wrap(child) {
                        let next_bold = bold || tag == "strong" || tag == "b";
                        let next_italic = italic || tag == "em" || tag == "i";
                        let next_code = code || tag == "code";
                        let is_math_code = tag == "code"
                            && ce
                                .attr("class")
                                .map(|c| c.contains("language-math") || c.contains("math-inline"))
                                .unwrap_or(false);
                        if is_math_code {
                            let latex = child_ref.text().collect::<String>();
                            if !latex.trim().is_empty() {
                                let s = base_offset + *local_cursor;
                                let ulen = utf16_len(latex.trim());
                                out_text.push_str(latex.trim());
                                *local_cursor += ulen;
                                spans.push(InlineSpan {
                                    text: latex.trim().to_string(),
                                    bold: false,
                                    italic: false,
                                    code: false,
                                    math: true,
                                    link: None,
                                    char_start: s,
                                    char_end: base_offset + *local_cursor,
                                });
                            }
                            continue;
                        }
                        let next_link = if tag == "a" {
                            ce.attr("href").map(|s| s.to_string()).or(link.clone())
                        } else {
                            link.clone()
                        };
                        collect_inline_spans(
                            child_ref,
                            next_bold,
                            next_italic,
                            next_code,
                            next_link,
                            base_offset,
                            local_cursor,
                            out_text,
                            spans,
                        );
                    }
                }
                _ => {}
            }
        }
    }

    fn walk_blocks(
        parent: ElementRef,
        base_url: Option<&str>,
        plain_buf: &mut String,
        cursor: &mut usize,
        blocks: &mut Vec<ArticleBlock>,
    ) {
        for child in parent.children() {
            match child.value() {
                Node::Text(t) => {
                    let trimmed = t.text.trim();
                    if !trimmed.is_empty() {
                        let (start, end) = push_plain(plain_buf, cursor, trimmed);
                        blocks.push(ArticleBlock::Paragraph {
                            text: trimmed.to_string(),
                            char_start: start,
                            char_end: end,
                            spans: vec![InlineSpan {
                                text: trimmed.to_string(),
                                bold: false,
                                italic: false,
                                code: false,
                                math: false,
                                link: None,
                                char_start: start,
                                char_end: end,
                            }],
                        });
                    }
                }
                Node::Element(el) => {
                    let Some(el_ref) = ElementRef::wrap(child) else {
                        continue;
                    };
                    let tag = el.name();
                    match tag {
                        "h1" | "h2" | "h3" | "h4" | "h5" | "h6" => {
                            let level = tag[1..].parse::<u8>().unwrap_or(2);
                            let mut local = 0usize;
                            let mut text = String::new();
                            let mut spans = Vec::new();
                            collect_inline_spans(
                                el_ref, false, false, false, None, 0, &mut local, &mut text,
                                &mut spans,
                            );
                            let trimmed = text.trim().to_string();
                            if !trimmed.is_empty() {
                                let (start, end) = push_plain(plain_buf, cursor, &trimmed);
                                let aligned_spans =
                                    realign_trimmed_spans(&text, &trimmed, start, spans);
                                blocks.push(ArticleBlock::Heading {
                                    level,
                                    text: trimmed,
                                    char_start: start,
                                    char_end: end,
                                    spans: aligned_spans,
                                });
                            }
                        }
                        "p" => {
                            // Extract embedded images inside <p> without polluting `plain_buf` text offsets!
                            for img in el_ref.select(&scraper::Selector::parse("img").unwrap()) {
                                let raw_src = img
                                    .value()
                                    .attr("src")
                                    .or_else(|| img.value().attr("data-src"))
                                    .or_else(|| img.value().attr("data-original"))
                                    .unwrap_or("");
                                let resolved = resolve_image_url(raw_src, base_url);
                                if !resolved.is_empty() {
                                    let alt = img.value().attr("alt").unwrap_or("").to_string();
                                    let img_anchor = *cursor;
                                    blocks.push(ArticleBlock::Image {
                                        src: resolved,
                                        alt,
                                        char_start: img_anchor,
                                        char_end: img_anchor,
                                    });
                                }
                            }
                            let mut local = 0usize;
                            let mut text = String::new();
                            let mut spans = Vec::new();
                            collect_inline_spans(
                                el_ref, false, false, false, None, 0, &mut local, &mut text,
                                &mut spans,
                            );
                            let trimmed = text.trim().to_string();
                            if !trimmed.is_empty() {
                                emit_paragraph_or_math_blocks(
                                    &text,
                                    &trimmed,
                                    spans,
                                    realign_trimmed_spans,
                                    plain_buf,
                                    cursor,
                                    blocks,
                                );
                            }
                        }
                        "blockquote" => {
                            let mut local = 0usize;
                            let mut text = String::new();
                            let mut spans = Vec::new();
                            collect_inline_spans(
                                el_ref, false, false, false, None, 0, &mut local, &mut text,
                                &mut spans,
                            );
                            let trimmed = text.trim().to_string();
                            if !trimmed.is_empty() {
                                let (start, end) = push_plain(plain_buf, cursor, &trimmed);
                                let aligned_spans =
                                    realign_trimmed_spans(&text, &trimmed, start, spans);
                                blocks.push(ArticleBlock::Blockquote {
                                    text: trimmed,
                                    char_start: start,
                                    char_end: end,
                                    spans: aligned_spans,
                                });
                            }
                        }
                        "pre" => {
                            let code_sel = scraper::Selector::parse("code").unwrap();
                            let (lang, is_math, code_str) =
                                if let Some(code_el) = el_ref.select(&code_sel).next() {
                                    let cls = code_el.value().attr("class").unwrap_or("");
                                    let is_m = cls.contains("language-math")
                                        || cls.contains("math-display");
                                    let language = cls
                                        .split_whitespace()
                                        .find_map(|c| c.strip_prefix("language-"))
                                        .map(|s| s.to_string());
                                    (language, is_m, code_el.text().collect::<String>())
                                } else {
                                    (None, false, el_ref.text().collect::<String>())
                                };
                            let trimmed = code_str.trim_end_matches('\n').to_string();
                            if !trimmed.is_empty() {
                                let (start, end) = push_plain(plain_buf, cursor, &trimmed);
                                if is_math {
                                    blocks.push(ArticleBlock::MathBlock {
                                        latex: trimmed,
                                        char_start: start,
                                        char_end: end,
                                    });
                                } else {
                                    blocks.push(ArticleBlock::CodeBlock {
                                        language: lang,
                                        code: trimmed,
                                        char_start: start,
                                        char_end: end,
                                    });
                                }
                            }
                        }
                        "ul" | "ol" => {
                            let ordered = tag == "ol";
                            let mut idx = 1usize;
                            for li_child in el_ref.children() {
                                if let Some(li_ref) = ElementRef::wrap(li_child) {
                                    if li_ref.value().name() == "li" {
                                        let mut local = 0usize;
                                        let mut text = String::new();
                                        let mut spans = Vec::new();
                                        collect_inline_spans(
                                            li_ref, false, false, false, None, 0, &mut local,
                                            &mut text, &mut spans,
                                        );
                                        let trimmed = text.trim().to_string();
                                        if !trimmed.is_empty() {
                                            let (start, end) =
                                                push_plain(plain_buf, cursor, &trimmed);
                                            let aligned_spans = realign_trimmed_spans(
                                                &text, &trimmed, start, spans,
                                            );
                                            blocks.push(ArticleBlock::ListItem {
                                                ordered,
                                                index: idx,
                                                text: trimmed,
                                                char_start: start,
                                                char_end: end,
                                                spans: aligned_spans,
                                            });
                                            idx += 1;
                                        }
                                    }
                                }
                            }
                        }
                        "img" => {
                            let raw_src = el
                                .attr("src")
                                .or_else(|| el.attr("data-src"))
                                .or_else(|| el.attr("data-original"))
                                .unwrap_or("");
                            let resolved = resolve_image_url(raw_src, base_url);
                            if !resolved.is_empty() {
                                let alt = el.attr("alt").unwrap_or("").to_string();
                                let img_anchor = *cursor;
                                blocks.push(ArticleBlock::Image {
                                    src: resolved,
                                    alt,
                                    char_start: img_anchor,
                                    char_end: img_anchor,
                                });
                            }
                        }
                        "table" => {
                            let tr_sel = scraper::Selector::parse("tr").unwrap();
                            let th_sel = scraper::Selector::parse("th").unwrap();
                            let td_sel = scraper::Selector::parse("td").unwrap();
                            let mut headers: Vec<String> = Vec::new();
                            let mut rows: Vec<Vec<String>> = Vec::new();
                            for tr in el_ref.select(&tr_sel) {
                                let ths: Vec<String> = tr
                                    .select(&th_sel)
                                    .map(|c| c.text().collect::<String>().trim().to_string())
                                    .collect();
                                if !ths.is_empty() && headers.is_empty() {
                                    headers = ths;
                                    continue;
                                }
                                let tds: Vec<String> = tr
                                    .select(&td_sel)
                                    .map(|c| c.text().collect::<String>().trim().to_string())
                                    .collect();
                                if !tds.is_empty() {
                                    rows.push(tds);
                                }
                            }
                            if !headers.is_empty() || !rows.is_empty() {
                                let flat = headers
                                    .iter()
                                    .cloned()
                                    .chain(rows.iter().flatten().cloned())
                                    .collect::<Vec<_>>()
                                    .join(" | ");
                                let (start, end) = push_plain(plain_buf, cursor, &flat);
                                blocks.push(ArticleBlock::Table {
                                    headers,
                                    rows,
                                    char_start: start,
                                    char_end: end,
                                });
                            }
                        }
                        "hr" => blocks.push(ArticleBlock::Divider),
                        _ => {
                            walk_blocks(el_ref, base_url, plain_buf, cursor, blocks);
                        }
                    }
                }
                _ => {}
            }
        }
    }

    walk_blocks(
        doc.root_element(),
        base_url,
        &mut plain_buf,
        &mut full_utf16_cursor,
        &mut blocks,
    );
    (plain_buf, blocks)
}

fn emit_paragraph_or_math_blocks(
    raw_text: &str,
    trimmed: &str,
    spans: Vec<InlineSpan>,
    realign: fn(&str, &str, usize, Vec<InlineSpan>) -> Vec<InlineSpan>,
    plain_buf: &mut String,
    cursor: &mut usize,
    blocks: &mut Vec<ArticleBlock>,
) {
    // Check standalone display math $$...$$ or \[...\]
    if (trimmed.starts_with("$$") && trimmed.ends_with("$$") && trimmed.len() > 4)
        || (trimmed.starts_with("\\[") && trimmed.ends_with("\\]") && trimmed.len() > 4)
    {
        let inner = trimmed[2..trimmed.len() - 2].trim().to_string();
        if !plain_buf.is_empty() {
            plain_buf.push('\n');
            *cursor += 1;
        }
        let start = *cursor;
        plain_buf.push_str(&inner);
        *cursor += utf16_len(&inner);
        blocks.push(ArticleBlock::MathBlock {
            latex: inner,
            char_start: start,
            char_end: *cursor,
        });
        return;
    }

    if !plain_buf.is_empty() {
        plain_buf.push('\n');
        *cursor += 1;
    }
    let start = *cursor;
    plain_buf.push_str(trimmed);
    *cursor += utf16_len(trimmed);
    let aligned_spans = realign(raw_text, trimmed, start, spans);
    blocks.push(ArticleBlock::Paragraph {
        text: trimmed.to_string(),
        char_start: start,
        char_end: *cursor,
        spans: aligned_spans,
    });
}

fn collapse_inline_ws(s: &str, preserve: bool) -> String {
    if preserve {
        return s.to_string();
    }
    let mut out = String::with_capacity(s.len());
    let mut prev_space = false;
    for ch in s.chars() {
        if ch.is_whitespace() {
            if !prev_space {
                out.push(' ');
                prev_space = true;
            }
        } else {
            out.push(ch);
            prev_space = false;
        }
    }
    out
}

fn append_text_with_math(
    text: &str,
    bold: bool,
    italic: bool,
    code: bool,
    link: Option<String>,
    base_offset: usize,
    local_cursor: &mut usize,
    out_text: &mut String,
    spans: &mut Vec<InlineSpan>,
) {
    if code || (!text.contains('$') && !text.contains("\\(")) {
        let s = base_offset + *local_cursor;
        let ulen = utf16_len(text);
        out_text.push_str(text);
        *local_cursor += ulen;
        spans.push(InlineSpan {
            text: text.to_string(),
            bold,
            italic,
            code,
            math: false,
            link,
            char_start: s,
            char_end: base_offset + *local_cursor,
        });
        return;
    }

    // Handle \( ... \) first, then safe single-$ math (never matching currency like "$10 to $50")
    let mut last = 0usize;
    for cap in INLINE_MATH_PAREN_RE.captures_iter(text) {
        let m = cap.get(0).unwrap();
        if m.start() > last {
            let plain_seg = &text[last..m.start()];
            let s = base_offset + *local_cursor;
            out_text.push_str(plain_seg);
            *local_cursor += utf16_len(plain_seg);
            spans.push(InlineSpan {
                text: plain_seg.to_string(),
                bold,
                italic,
                code,
                math: false,
                link: link.clone(),
                char_start: s,
                char_end: base_offset + *local_cursor,
            });
        }
        let latex = cap.get(1).unwrap().as_str().trim();
        let s = base_offset + *local_cursor;
        out_text.push_str(latex);
        *local_cursor += utf16_len(latex);
        spans.push(InlineSpan {
            text: latex.to_string(),
            bold: false,
            italic: false,
            code: false,
            math: true,
            link: None,
            char_start: s,
            char_end: base_offset + *local_cursor,
        });
        last = m.end();
    }
    if last > 0 {
        if last < text.len() {
            let tail = &text[last..];
            let s = base_offset + *local_cursor;
            out_text.push_str(tail);
            *local_cursor += utf16_len(tail);
            spans.push(InlineSpan {
                text: tail.to_string(),
                bold,
                italic,
                code,
                math: false,
                link,
                char_start: s,
                char_end: base_offset + *local_cursor,
            });
        }
        return;
    }

    // Safe single-$ check: reject if inner looks like currency/numbers without math operators/letters
    let mut pos = 0usize;
    for cap in INLINE_MATH_SINGLE_DOLLAR_RE.captures_iter(text) {
        let math_group = cap.name("math").unwrap();
        let candidate = math_group.as_str();
        let looks_like_currency = candidate
            .chars()
            .all(|c| c.is_ascii_digit() || c == ',' || c == '.');
        if looks_like_currency {
            continue;
        }
        let dollar_start = math_group.start() - 1;
        let dollar_end = math_group.end() + 1;
        if dollar_start > pos {
            let before = &text[pos..dollar_start];
            let s = base_offset + *local_cursor;
            out_text.push_str(before);
            *local_cursor += utf16_len(before);
            spans.push(InlineSpan {
                text: before.to_string(),
                bold,
                italic,
                code,
                math: false,
                link: link.clone(),
                char_start: s,
                char_end: base_offset + *local_cursor,
            });
        }
        let s = base_offset + *local_cursor;
        out_text.push_str(candidate);
        *local_cursor += utf16_len(candidate);
        spans.push(InlineSpan {
            text: candidate.to_string(),
            bold: false,
            italic: false,
            code: false,
            math: true,
            link: None,
            char_start: s,
            char_end: base_offset + *local_cursor,
        });
        pos = dollar_end;
    }

    let rem = &text[pos..];
    if !rem.is_empty() {
        let s = base_offset + *local_cursor;
        out_text.push_str(rem);
        *local_cursor += utf16_len(rem);
        spans.push(InlineSpan {
            text: rem.to_string(),
            bold,
            italic,
            code,
            math: false,
            link,
            char_start: s,
            char_end: base_offset + *local_cursor,
        });
    }
}

/// Parse Markdown (such as AI-generated blog articles) into the exact same ArticleBlock AST!
/// Preserves C/C++ `#endif` inside fenced code blocks, tables, math blocks, images, and inline styles.
pub fn parse_markdown_to_blocks(md: &str, base_url: Option<&str>) -> (String, Vec<ArticleBlock>) {
    let cleaned = strip_llm_think_blocks(md);
    if cleaned.is_empty() {
        return (String::new(), Vec::new());
    }

    let mut blocks: Vec<ArticleBlock> = Vec::new();
    let mut plain_buf = String::with_capacity(cleaned.len());
    let mut cursor = 0usize;

    fn push_md_text(plain_buf: &mut String, cursor: &mut usize, text: &str) -> (usize, usize) {
        if !plain_buf.is_empty() && !text.is_empty() {
            plain_buf.push('\n');
            *cursor += 1;
        }
        let s = *cursor;
        plain_buf.push_str(text);
        *cursor += utf16_len(text);
        (s, *cursor)
    }

    let lines: Vec<&str> = cleaned.lines().collect();
    let mut i = 0usize;
    while i < lines.len() {
        let line = lines[i];
        let trimmed = line.trim();

        if trimmed.is_empty() {
            i += 1;
            continue;
        }

        // Fenced code block ```lang ... ```
        if let Some(fence_rest) = trimmed.strip_prefix("```") {
            let lang = {
                let l = fence_rest.trim();
                if l.is_empty() {
                    None
                } else {
                    Some(l.to_string())
                }
            };
            i += 1;
            let mut code_lines = Vec::new();
            while i < lines.len() && !lines[i].trim_start().starts_with("```") {
                code_lines.push(lines[i]);
                i += 1;
            }
            if i < lines.len() {
                i += 1;
            }
            let code = code_lines.join("\n");
            let (s, e) = push_md_text(&mut plain_buf, &mut cursor, &code);
            if lang.as_deref() == Some("math") || lang.as_deref() == Some("latex") {
                blocks.push(ArticleBlock::MathBlock {
                    latex: code,
                    char_start: s,
                    char_end: e,
                });
            } else {
                blocks.push(ArticleBlock::CodeBlock {
                    language: lang,
                    code,
                    char_start: s,
                    char_end: e,
                });
            }
            continue;
        }

        // Display math block $$ ... $$
        if trimmed.starts_with("$$") {
            if trimmed.ends_with("$$") && trimmed.len() > 4 {
                let latex = trimmed[2..trimmed.len() - 2].trim().to_string();
                let (s, e) = push_md_text(&mut plain_buf, &mut cursor, &latex);
                blocks.push(ArticleBlock::MathBlock {
                    latex,
                    char_start: s,
                    char_end: e,
                });
                i += 1;
                continue;
            }
            i += 1;
            let mut math_lines = Vec::new();
            while i < lines.len() && !lines[i].trim().ends_with("$$") {
                math_lines.push(lines[i]);
                i += 1;
            }
            if i < lines.len() {
                let end_line = lines[i].trim().trim_end_matches("$$").trim();
                if !end_line.is_empty() {
                    math_lines.push(end_line);
                }
                i += 1;
            }
            let latex = math_lines.join("\n").trim().to_string();
            let (s, e) = push_md_text(&mut plain_buf, &mut cursor, &latex);
            blocks.push(ArticleBlock::MathBlock {
                latex,
                char_start: s,
                char_end: e,
            });
            continue;
        }

        if trimmed == "---" || trimmed == "***" || trimmed == "___" {
            blocks.push(ArticleBlock::Divider);
            i += 1;
            continue;
        }

        // Markdown table
        if trimmed.starts_with('|')
            && i + 1 < lines.len()
            && lines[i + 1].trim().starts_with('|')
            && lines[i + 1].contains("---")
        {
            let parse_row = |r: &str| -> Vec<String> {
                r.trim()
                    .trim_matches('|')
                    .split('|')
                    .map(|c| c.trim().to_string())
                    .collect()
            };
            let headers = parse_row(trimmed);
            i += 2;
            let mut rows = Vec::new();
            while i < lines.len() && lines[i].trim().starts_with('|') {
                rows.push(parse_row(lines[i]));
                i += 1;
            }
            let flat = headers
                .iter()
                .cloned()
                .chain(rows.iter().flatten().cloned())
                .collect::<Vec<_>>()
                .join(" | ");
            let (s, e) = push_md_text(&mut plain_buf, &mut cursor, &flat);
            blocks.push(ArticleBlock::Table {
                headers,
                rows,
                char_start: s,
                char_end: e,
            });
            continue;
        }

        // Image ![alt](url)
        if let Some(cap) = MD_IMG_RE.captures(trimmed) {
            if cap.get(0).unwrap().as_str() == trimmed {
                let alt = cap.get(1).unwrap().as_str().to_string();
                let src = resolve_image_url(cap.get(2).unwrap().as_str(), base_url);
                let (img_start, img_end) =
                    push_md_text(&mut plain_buf, &mut cursor, "\u{FFFC}");
                blocks.push(ArticleBlock::Image {
                    src,
                    alt,
                    char_start: img_start,
                    char_end: img_end,
                });
                i += 1;
                continue;
            }
        }

        // Heading
        if let Some(cap) = MD_HEADING_RE.captures(trimmed) {
            let level = cap.get(1).unwrap().as_str().len() as u8;
            let raw = cap.get(2).unwrap().as_str().trim();
            let base = if plain_buf.is_empty() {
                cursor
            } else {
                cursor + 1
            };
            let (clean_txt, spans) = parse_md_inline(raw, base);
            let (s, e) = push_md_text(&mut plain_buf, &mut cursor, &clean_txt);
            blocks.push(ArticleBlock::Heading {
                level,
                text: clean_txt,
                char_start: s,
                char_end: e,
                spans,
            });
            i += 1;
            continue;
        }

        // Blockquote
        if let Some(q) = trimmed.strip_prefix('>') {
            let raw = q.trim();
            let base = if plain_buf.is_empty() {
                cursor
            } else {
                cursor + 1
            };
            let (clean_txt, spans) = parse_md_inline(raw, base);
            let (s, e) = push_md_text(&mut plain_buf, &mut cursor, &clean_txt);
            blocks.push(ArticleBlock::Blockquote {
                text: clean_txt,
                char_start: s,
                char_end: e,
                spans,
            });
            i += 1;
            continue;
        }

        // Unordered list
        if let Some(cap) = MD_UL_RE.captures(trimmed) {
            let raw = cap.get(1).unwrap().as_str();
            let base = if plain_buf.is_empty() {
                cursor
            } else {
                cursor + 1
            };
            let (clean_txt, spans) = parse_md_inline(raw, base);
            let (s, e) = push_md_text(&mut plain_buf, &mut cursor, &clean_txt);
            blocks.push(ArticleBlock::ListItem {
                ordered: false,
                index: 0,
                text: clean_txt,
                char_start: s,
                char_end: e,
                spans,
            });
            i += 1;
            continue;
        }

        // Ordered list
        if let Some(cap) = MD_OL_RE.captures(trimmed) {
            let idx = cap.get(1).unwrap().as_str().parse::<usize>().unwrap_or(1);
            let raw = cap.get(2).unwrap().as_str();
            let base = if plain_buf.is_empty() {
                cursor
            } else {
                cursor + 1
            };
            let (clean_txt, spans) = parse_md_inline(raw, base);
            let (s, e) = push_md_text(&mut plain_buf, &mut cursor, &clean_txt);
            blocks.push(ArticleBlock::ListItem {
                ordered: true,
                index: idx,
                text: clean_txt,
                char_start: s,
                char_end: e,
                spans,
            });
            i += 1;
            continue;
        }

        // Normal paragraph
        let base = if plain_buf.is_empty() {
            cursor
        } else {
            cursor + 1
        };
        let (clean_txt, spans) = parse_md_inline(trimmed, base);
        let (s, e) = push_md_text(&mut plain_buf, &mut cursor, &clean_txt);
        blocks.push(ArticleBlock::Paragraph {
            text: clean_txt,
            char_start: s,
            char_end: e,
            spans,
        });
        i += 1;
    }

    let _ = (&*DISPLAY_MATH_DOLLAR_RE, &*DISPLAY_MATH_BRACKET_RE);
    (plain_buf, blocks)
}

fn parse_md_inline(raw: &str, base_offset: usize) -> (String, Vec<InlineSpan>) {
    let mut out = String::with_capacity(raw.len());
    let mut spans = Vec::new();
    let mut local = 0usize;
    let mut last = 0usize;

    for m in MD_LINK_INLINE_RE.find_iter(raw) {
        if m.start() > last {
            append_text_with_math(
                &raw[last..m.start()],
                false,
                false,
                false,
                None,
                base_offset,
                &mut local,
                &mut out,
                &mut spans,
            );
        }
        let tok = m.as_str();
        if tok.starts_with("**") && tok.ends_with("**") && tok.len() > 4 {
            let inner = &tok[2..tok.len() - 2];
            let s = base_offset + local;
            out.push_str(inner);
            local += utf16_len(inner);
            spans.push(InlineSpan {
                text: inner.to_string(),
                bold: true,
                italic: false,
                code: false,
                math: false,
                link: None,
                char_start: s,
                char_end: base_offset + local,
            });
        } else if tok.starts_with('*') && tok.ends_with('*') && tok.len() > 2 {
            let inner = &tok[1..tok.len() - 1];
            let s = base_offset + local;
            out.push_str(inner);
            local += utf16_len(inner);
            spans.push(InlineSpan {
                text: inner.to_string(),
                bold: false,
                italic: true,
                code: false,
                math: false,
                link: None,
                char_start: s,
                char_end: base_offset + local,
            });
        } else if tok.starts_with('`') && tok.ends_with('`') && tok.len() > 2 {
            let inner = &tok[1..tok.len() - 1];
            let s = base_offset + local;
            out.push_str(inner);
            local += utf16_len(inner);
            spans.push(InlineSpan {
                text: inner.to_string(),
                bold: false,
                italic: false,
                code: true,
                math: false,
                link: None,
                char_start: s,
                char_end: base_offset + local,
            });
        } else if let Some(bracket_end) = tok.find("](") {
            let label = &tok[1..bracket_end];
            let href = &tok[bracket_end + 2..tok.len() - 1];
            let s = base_offset + local;
            out.push_str(label);
            local += utf16_len(label);
            spans.push(InlineSpan {
                text: label.to_string(),
                bold: false,
                italic: false,
                code: false,
                math: false,
                link: Some(href.to_string()),
                char_start: s,
                char_end: base_offset + local,
            });
        }
        last = m.end();
    }

    if last < raw.len() {
        append_text_with_math(
            &raw[last..],
            false,
            false,
            false,
            None,
            base_offset,
            &mut local,
            &mut out,
            &mut spans,
        );
    }

    (out, spans)
}

/// Align highlight character offsets (`location_start`, `location_end`) against `plain_text` (UTF-16 units).
/// Preserves valid existing UTF-16 offsets (so duplicate short phrases stay at their exact second/third occurrence!)
/// and falls back to exact / stripped-alphanumeric fuzzy alignment for Readwise cloud highlights missing offsets.
pub fn align_highlights_to_plain_text(plain_text: &str, highlights: &mut [Highlight]) {
    if plain_text.is_empty() || highlights.is_empty() {
        return;
    }
    let plain_u16: Vec<u16> = plain_text.encode_utf16().collect();

    // Build alphanumeric stripped index once per article for O(N) fuzzy fallback
    let mut stripped_chars: Vec<char> = Vec::with_capacity(plain_text.len());
    let mut stripped_u16_start: Vec<usize> = Vec::with_capacity(plain_text.len());
    let mut stripped_u16_end: Vec<usize> = Vec::with_capacity(plain_text.len());
    let mut u16_pos = 0usize;
    for ch in plain_text.chars() {
        let ch_u16 = ch.len_utf16();
        if ch.is_alphanumeric() {
            for lc in ch.to_lowercase() {
                stripped_chars.push(lc);
                stripped_u16_start.push(u16_pos);
                stripped_u16_end.push(u16_pos + ch_u16);
            }
        }
        u16_pos += ch_u16;
    }
    let stripped_haystack: String = stripped_chars.iter().collect();

    // Precompute byte-offset -> char-index -> stripped-index mapping
    let mut stripped_byte_to_idx: HashMap<usize, usize> =
        HashMap::with_capacity(stripped_chars.len());
    let mut b_pos = 0usize;
    for (idx, ch) in stripped_chars.iter().enumerate() {
        stripped_byte_to_idx.insert(b_pos, idx);
        b_pos += ch.len_utf8();
    }

    for hl in highlights.iter_mut() {
        let clean_q = MD_IMG_RE.replace_all(&hl.text, "").trim().to_string();
        if clean_q.is_empty() {
            continue;
        }

        // 1. Verify existing UTF-16 offset first against exact `clean_q`!
        if let (Some(s), Some(e)) = (hl.location_start, hl.location_end) {
            if s >= 0 && e > s && (e as usize) <= plain_u16.len() {
                if let Ok(seg) = String::from_utf16(&plain_u16[s as usize..e as usize]) {
                    if seg == clean_q {
                        continue; // Exact UTF-16 position verified!
                    }
                }
            }
        }

        let hint_start = hl.location_start;

        // 2. Direct substring match -> pick occurrence closest to `location_start` (disambiguates repeated phrases & heals drifted offsets!)
        let mut best_direct: Option<(usize, usize, i64)> = None;
        let q_u16_len = utf16_len(&clean_q);
        for (byte_idx, _) in plain_text.match_indices(&clean_q) {
            let start_u16 = utf16_len(&plain_text[..byte_idx]);
            let end_u16 = start_u16 + q_u16_len;
            let dist = hint_start
                .map(|h| (start_u16 as i64 - h).abs())
                .unwrap_or(start_u16 as i64);
            if best_direct.map(|b| dist < b.2).unwrap_or(true) {
                best_direct = Some((start_u16, end_u16, dist));
                if hint_start.is_none() {
                    break;
                }
            }
        }
        if let Some((s_u16, e_u16, _)) = best_direct {
            hl.location_start = Some(s_u16 as i64);
            hl.location_end = Some(e_u16 as i64);
            continue;
        }

        // 3. Alphanumeric sequence match (handles cross-paragraph whitespace/image/punctuation diffs) -> closest to `location_start`
        let needle_chars: Vec<char> = clean_q
            .chars()
            .filter(|c| c.is_alphanumeric())
            .flat_map(|c| c.to_lowercase())
            .collect();
        if needle_chars.len() >= 3 {
            let needle: String = needle_chars.iter().collect();
            let leading_non_alnum: Vec<u16> = clean_q
                .chars()
                .take_while(|c| !c.is_alphanumeric())
                .collect::<String>()
                .encode_utf16()
                .collect();
            let trailing_non_alnum: Vec<u16> = clean_q
                .chars()
                .rev()
                .take_while(|c| !c.is_alphanumeric())
                .collect::<Vec<_>>()
                .into_iter()
                .rev()
                .collect::<String>()
                .encode_utf16()
                .collect();

            let mut best_fuzzy: Option<(usize, usize, i64)> = None;
            for (match_byte, _) in stripped_haystack.match_indices(&needle) {
                if let Some(&first_idx) = stripped_byte_to_idx.get(&match_byte) {
                    let last_idx = first_idx + needle_chars.len() - 1;
                    if last_idx < stripped_u16_end.len() {
                        let mut s_u16 = stripped_u16_start[first_idx];
                        let mut e_u16 = stripped_u16_end[last_idx];
                        // Extend cleanly over matching leading/trailing quotes or sentence periods (e.g. `。`, `”`, `》`)
                        if !leading_non_alnum.is_empty() && s_u16 >= leading_non_alnum.len() {
                            let cand_s = s_u16 - leading_non_alnum.len();
                            if plain_u16[cand_s..s_u16] == leading_non_alnum[..] {
                                s_u16 = cand_s;
                            }
                        }
                        if !trailing_non_alnum.is_empty()
                            && e_u16 + trailing_non_alnum.len() <= plain_u16.len()
                        {
                            let cand_e = e_u16 + trailing_non_alnum.len();
                            if plain_u16[e_u16..cand_e] == trailing_non_alnum[..] {
                                e_u16 = cand_e;
                            }
                        }
                        let dist = hint_start
                            .map(|h| (s_u16 as i64 - h).abs())
                            .unwrap_or(s_u16 as i64);
                        if best_fuzzy.map(|b| dist < b.2).unwrap_or(true) {
                            best_fuzzy = Some((s_u16, e_u16, dist));
                            if hint_start.is_none() {
                                break;
                            }
                        }
                    }
                }
            }
            if let Some((s_u16, e_u16, _)) = best_fuzzy {
                hl.location_start = Some(s_u16 as i64);
                hl.location_end = Some(e_u16 as i64);
            }
        }
    }
}
