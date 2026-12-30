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
static DSML_CALLS_BLOCK_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(
        r"(?is)<\s*[|｜]\s*DSML\s*[|｜]\s*(?:function_)?calls\s*>[\s\S]*?<\s*/\s*[|｜]\s*DSML\s*[|｜]\s*(?:function_)?calls\s*>",
    )
    .unwrap()
});
static DSML_START_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"(?i)<\s*[|｜]\s*DSML\s*[|｜]").unwrap());
static TOOL_CALL_XML_BLOCK_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"(?is)<tool_call>\s*[\s\S]*?</tool_call>").unwrap());
static DEEPSEEK_LEGACY_TOOL_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(
        r"(?s)<[|｜]tool[\u{2581}_]calls[\u{2581}_]begin[|｜]>[\s\S]*?(?:<[|｜]tool[\u{2581}_]calls[\u{2581}_]end[|｜]>|$)",
    )
    .unwrap()
});

/// UTF-16 code unit length (matches Dart String.length & JS DOM textContent.length).
#[inline]
pub fn utf16_len(s: &str) -> usize {
    s.encode_utf16().count()
}

/// Strip reasoning `<think>` blocks and leaked raw LLM tool-call markup (DeepSeek DSML, `<tool_call>`, legacy tool tokens).
pub fn strip_llm_control_and_tool_markup(input: &str) -> String {
    let mut cleaned = THINK_BLOCK_RE.replace_all(input, "").into_owned();
    // Strip unclosed trailing <think>... during live streaming
    if let Some(idx) = cleaned.find("<think>") {
        if cleaned[idx..].find("</think>").is_none() {
            cleaned.truncate(idx);
        }
    }
    cleaned = DSML_CALLS_BLOCK_RE.replace_all(&cleaned, "").into_owned();
    cleaned = TOOL_CALL_XML_BLOCK_RE
        .replace_all(&cleaned, "")
        .into_owned();
    cleaned = DEEPSEEK_LEGACY_TOOL_RE
        .replace_all(&cleaned, "")
        .into_owned();
    // Strip unclosed trailing DSML or <tool_call> fragments during live streaming
    if let Some(m) = DSML_START_RE.find(&cleaned) {
        cleaned.truncate(m.start());
    }
    if let Some(idx) = cleaned.to_ascii_lowercase().find("<tool_call>") {
        cleaned.truncate(idx);
    }
    cleaned.trim().to_string()
}

pub fn strip_llm_think_blocks(input: &str) -> String {
    strip_llm_control_and_tool_markup(input)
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

static COUNTER_NOISE_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(
        r"(?i)^\s*\d+[\d,\.\s]*(?:k|w|万)?\s*(?:浏览|次浏览|阅读|人阅读|收藏|人收藏|点赞|赞|评论|条评论|分享|views?|likes?|bookmarks?|comments?)\s*$"
    )
    .unwrap()
});

static READING_DURATION_ONLY_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(r"(?i)^\s*(?:预计阅读|阅读时长[:：]?\s*)?\d+\s*(?:分钟|min|mins|minutes)\s*$")
        .unwrap()
});

fn fnv1a32_hex(raw: &str) -> String {
    let mut h: u32 = 0x811c9dc5;
    for &b in raw.trim().as_bytes() {
        h ^= b as u32;
        h = h.wrapping_mul(0x01000193);
    }
    format!("{:08x}", h)
}

pub fn block_char_range(block: &ArticleBlock) -> Option<(usize, usize)> {
    match block {
        ArticleBlock::Heading {
            char_start,
            char_end,
            ..
        }
        | ArticleBlock::Paragraph {
            char_start,
            char_end,
            ..
        }
        | ArticleBlock::Blockquote {
            char_start,
            char_end,
            ..
        }
        | ArticleBlock::ListItem {
            char_start,
            char_end,
            ..
        }
        | ArticleBlock::CodeBlock {
            char_start,
            char_end,
            ..
        }
        | ArticleBlock::MathBlock {
            char_start,
            char_end,
            ..
        }
        | ArticleBlock::Table {
            char_start,
            char_end,
            ..
        } => Some((*char_start, *char_end)),
        ArticleBlock::Image { .. } | ArticleBlock::Divider => None,
    }
}

pub fn block_plain_text(block: &ArticleBlock) -> String {
    match block {
        ArticleBlock::Heading { text, .. }
        | ArticleBlock::Paragraph { text, .. }
        | ArticleBlock::Blockquote { text, .. }
        | ArticleBlock::ListItem { text, .. } => text.clone(),
        ArticleBlock::CodeBlock { code, .. } => code.clone(),
        ArticleBlock::MathBlock { latex, .. } => latex.clone(),
        ArticleBlock::Image { alt, .. } => alt.clone(),
        ArticleBlock::Table { headers, rows, .. } => headers
            .iter()
            .cloned()
            .chain(rows.iter().flatten().cloned())
            .collect::<Vec<_>>()
            .join(" | "),
        ArticleBlock::Divider => String::new(),
    }
}

fn block_link_stats(block: &ArticleBlock) -> (usize, usize) {
    let spans = match block {
        ArticleBlock::Heading { spans, .. }
        | ArticleBlock::Paragraph { spans, .. }
        | ArticleBlock::Blockquote { spans, .. }
        | ArticleBlock::ListItem { spans, .. } => Some(spans.as_slice()),
        _ => None,
    };
    let Some(spans) = spans else {
        return (0, 0);
    };
    let mut link_count = 0usize;
    let mut linked_chars = 0usize;
    let mut prev_link: Option<&str> = None;
    for sp in spans {
        if let Some(l) = sp.link.as_deref() {
            let trimmed = sp.text.trim();
            if !trimmed.is_empty() {
                linked_chars += trimmed.chars().count();
                if prev_link != Some(l) {
                    link_count += 1;
                    prev_link = Some(l);
                }
            }
        } else if !sp.text.trim().is_empty() {
            prev_link = None;
        }
    }
    (link_count, linked_chars)
}

/// Identifies block indices in `raw_blocks` that overlap any user highlight (text OR image).
/// These blocks are strictly protected so noise cleaning can NEVER delete highlighted content.
pub fn protected_highlight_block_indices(
    raw_plain: &str,
    raw_blocks: &[ArticleBlock],
    highlights: &[Highlight],
) -> HashSet<usize> {
    let mut protected = HashSet::new();
    if raw_blocks.is_empty() || highlights.is_empty() {
        return protected;
    }

    let mut aligned: Vec<Highlight> = highlights
        .iter()
        .filter(|h| !h.tags.iter().any(|t| t.trim().eq_ignore_ascii_case("ai_blog")))
        .cloned()
        .collect();
    if aligned.is_empty() {
        return protected;
    }

    align_highlights_to_plain_text(raw_plain, &mut aligned);

    // Collect highlighted image URLs & `-src<fnv1a>-` fingerprints
    let mut hl_img_urls: HashSet<String> = HashSet::new();
    let mut hl_img_fps: HashSet<String> = HashSet::new();
    for hl in &aligned {
        for cap in MD_IMG_RE.captures_iter(&hl.text) {
            if let Some(m) = cap.get(2) {
                let u = m.as_str().trim();
                if !u.is_empty() {
                    hl_img_urls.insert(u.to_string());
                    if let Some(pos) = u.find("-src") {
                        let rest = &u[pos + 4..];
                        if rest.len() >= 9 && rest.as_bytes()[8] == b'-' {
                            hl_img_fps.insert(rest[..8].to_ascii_lowercase());
                        }
                    }
                }
            }
        }
    }

    for (idx, block) in raw_blocks.iter().enumerate() {
        match block {
            ArticleBlock::Image { src, .. } => {
                let s = src.trim();
                if !s.is_empty() {
                    let fp = fnv1a32_hex(s);
                    if hl_img_urls.contains(s) || hl_img_fps.contains(&fp) {
                        protected.insert(idx);
                    }
                }
            }
            _ => {
                if let Some((bs, be)) = block_char_range(block) {
                    if be > bs {
                        for hl in &aligned {
                            if let (Some(hs), Some(he)) = (hl.location_start, hl.location_end) {
                                if hs >= 0 && he > hs {
                                    let h_s = hs as usize;
                                    let h_e = he as usize;
                                    if bs < h_e && be > h_s {
                                        protected.insert(idx);
                                        break;
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    protected
}

/// Rebuilds `(plain_text, blocks)` excluding `remove_set`, shifting every block and `InlineSpan`
/// UTF-16 offset cleanly with zero drift.
pub fn rebuild_blocks_excluding_indices(
    raw_blocks: &[ArticleBlock],
    remove_set: &HashSet<usize>,
) -> (String, Vec<ArticleBlock>) {
    let mut plain_buf = String::new();
    let mut cursor = 0usize;
    let mut out_blocks: Vec<ArticleBlock> = Vec::with_capacity(raw_blocks.len());

    fn push_rebuilt_plain(plain_buf: &mut String, cursor: &mut usize, text: &str) -> (usize, usize) {
        if !plain_buf.is_empty() && !text.is_empty() {
            plain_buf.push('\n');
            *cursor += 1;
        }
        let start = *cursor;
        plain_buf.push_str(text);
        *cursor += utf16_len(text);
        (start, *cursor)
    }

    fn shift_spans(old_start: usize, new_start: usize, spans: &[InlineSpan]) -> Vec<InlineSpan> {
        spans
            .iter()
            .map(|sp| {
                let rel_s = sp.char_start.saturating_sub(old_start);
                let rel_e = sp.char_end.saturating_sub(old_start);
                InlineSpan {
                    text: sp.text.clone(),
                    bold: sp.bold,
                    italic: sp.italic,
                    code: sp.code,
                    math: sp.math,
                    link: sp.link.clone(),
                    char_start: new_start + rel_s,
                    char_end: new_start + rel_e,
                }
            })
            .collect()
    }

    for (idx, block) in raw_blocks.iter().enumerate() {
        if remove_set.contains(&idx) {
            continue;
        }
        match block {
            ArticleBlock::Heading {
                level,
                text,
                char_start,
                spans,
                ..
            } => {
                let (s, e) = push_rebuilt_plain(&mut plain_buf, &mut cursor, text);
                out_blocks.push(ArticleBlock::Heading {
                    level: *level,
                    text: text.clone(),
                    char_start: s,
                    char_end: e,
                    spans: shift_spans(*char_start, s, spans),
                });
            }
            ArticleBlock::Paragraph {
                text,
                char_start,
                spans,
                ..
            } => {
                let (s, e) = push_rebuilt_plain(&mut plain_buf, &mut cursor, text);
                out_blocks.push(ArticleBlock::Paragraph {
                    text: text.clone(),
                    char_start: s,
                    char_end: e,
                    spans: shift_spans(*char_start, s, spans),
                });
            }
            ArticleBlock::Blockquote {
                text,
                char_start,
                spans,
                ..
            } => {
                let (s, e) = push_rebuilt_plain(&mut plain_buf, &mut cursor, text);
                out_blocks.push(ArticleBlock::Blockquote {
                    text: text.clone(),
                    char_start: s,
                    char_end: e,
                    spans: shift_spans(*char_start, s, spans),
                });
            }
            ArticleBlock::ListItem {
                ordered,
                index,
                text,
                char_start,
                spans,
                ..
            } => {
                let (s, e) = push_rebuilt_plain(&mut plain_buf, &mut cursor, text);
                out_blocks.push(ArticleBlock::ListItem {
                    ordered: *ordered,
                    index: *index,
                    text: text.clone(),
                    char_start: s,
                    char_end: e,
                    spans: shift_spans(*char_start, s, spans),
                });
            }
            ArticleBlock::CodeBlock { language, code, .. } => {
                let (s, e) = push_rebuilt_plain(&mut plain_buf, &mut cursor, code);
                out_blocks.push(ArticleBlock::CodeBlock {
                    language: language.clone(),
                    code: code.clone(),
                    char_start: s,
                    char_end: e,
                });
            }
            ArticleBlock::MathBlock { latex, .. } => {
                let (s, e) = push_rebuilt_plain(&mut plain_buf, &mut cursor, latex);
                out_blocks.push(ArticleBlock::MathBlock {
                    latex: latex.clone(),
                    char_start: s,
                    char_end: e,
                });
            }
            ArticleBlock::Image { src, alt, .. } => {
                out_blocks.push(ArticleBlock::Image {
                    src: src.clone(),
                    alt: alt.clone(),
                    char_start: cursor,
                    char_end: cursor,
                });
            }
            ArticleBlock::Table { headers, rows, .. } => {
                let flat = headers
                    .iter()
                    .cloned()
                    .chain(rows.iter().flatten().cloned())
                    .collect::<Vec<_>>()
                    .join(" | ");
                let (s, e) = push_rebuilt_plain(&mut plain_buf, &mut cursor, &flat);
                out_blocks.push(ArticleBlock::Table {
                    headers: headers.clone(),
                    rows: rows.clone(),
                    char_start: s,
                    char_end: e,
                });
            }
            ArticleBlock::Divider => {
                if !out_blocks.is_empty() && !matches!(out_blocks.last(), Some(ArticleBlock::Divider))
                {
                    out_blocks.push(ArticleBlock::Divider);
                }
            }
        }
    }

    while matches!(out_blocks.last(), Some(ArticleBlock::Divider)) {
        out_blocks.pop();
    }

    // Safety fallback: never wipe out the entire article!
    if out_blocks.is_empty() && !raw_blocks.is_empty() {
        return rebuild_blocks_excluding_indices(raw_blocks, &HashSet::new());
    }

    (plain_buf, out_blocks)
}

fn is_logo_or_ad_banner_image(src: &str, alt: &str, idx: usize, total: usize) -> bool {
    let sl = src.to_ascii_lowercase();
    let al = alt.trim().to_lowercase();
    if idx <= 90
        && (sl.contains("/logo.")
            || sl.contains("/images/logo")
            || sl.ends_with("logo.png")
            || sl.ends_with("logo.svg")
            || sl.contains("site-logo")
            || sl.ends_with("/vip.svg")
            || sl.contains("appdownload")
            || sl.contains("avatar_")
            || sl.contains("/tag/")
            || al == "logo")
    {
        return true;
    }
    if (idx <= 90 || idx + 45 >= total)
        && (sl.contains("qrcode")
            || sl.contains("qr_code")
            || sl.contains("wx_qr")
            || sl.contains("appdownload")
            || al == "公众号"
            || al == "视频号"
            || al.contains("二维码")
            || al.contains("扫码关注")
            || al.contains("下载app"))
    {
        return true;
    }
    false
}

fn is_duplicate_title_block(text: &str, doc_title: &str) -> bool {
    let norm = |s: &str| -> String {
        s.chars()
            .filter(|c| !c.is_whitespace())
            .flat_map(|c| c.to_lowercase())
            .collect()
    };
    let nt = norm(text);
    let ndt = norm(doc_title);
    if ndt.chars().count() < 6 || nt.chars().count() < ndt.chars().count() {
        return false;
    }
    if nt == ndt {
        return true;
    }
    if let Some(rest) = nt.strip_prefix(&ndt) {
        return rest.starts_with('|')
            || rest.starts_with('-')
            || rest.starts_with('—')
            || rest.starts_with('_')
            || rest.starts_with('丨');
    }
    false
}

fn is_portal_header_chrome_line(
    text: &str,
    idx: usize,
    total: usize,
    links: usize,
    linked_chars: usize,
) -> bool {
    let t = text.trim();
    if t.is_empty() {
        return false;
    }
    let char_len = t.chars().count();

    // ICP / telecom license / copyright footer lines
    if (idx + 60 >= total || idx <= 10)
        && (t.contains("ICP备")
            || t.contains("公网安备")
            || t.contains("增值电信业务经营许可证")
            || t.contains("广播电视节目制作经营许可证")
            || (t.contains("版权所有") && (t.contains("©") || t.contains("公司")))
            || t.starts_with("旗下品牌:")
            || t.starts_with("旗下品牌："))
    {
        return true;
    }

    // Portal header menus, VIP modals, login modals & article metadata counters (can span 0..90 on scraped portals!)
    if idx <= 90 {
        if matches!(
            t,
            "首页"
                | "分类浏览"
                | "培训课程"
                | "活动讲座"
                | "企业培训"
                | "问答"
                | "AI社区"
                | "摸鱼"
                | "客户端"
                | "APP"
                | "APP下载"
                | "搜索"
                | "发布"
                | "登录"
                | "注册"
                | "登录 / 注册"
                | "注册 | 登录"
                | "立即登录"
                | "点我注册"
                | "首次使用？"
                | "投稿"
                | "起点课堂会员权益"
                | "会员专属社群"
                | "荣耀标识"
                | "开通会员"
        ) {
            return true;
        }
        if t.contains("userInfo.member")
            || t.contains("即可获得以下权益")
            || t.contains("起点课堂会员")
            || t.contains("体系课特权")
            || t.contains("行业大会特权")
            || t.contains("专项技能课")
            || t.contains("职场软技能直播")
            || t.contains("求职辅导直播")
            || t.contains("专业技能直播")
            || (t.contains("注册 | 登录") && char_len <= 160)
            || (t.contains("首次使用？") && t.contains("点我注册"))
        {
            return true;
        }
        if links >= 3
            && linked_chars * 10 >= char_len.max(1) * 5
            && (t.starts_with("培训课程")
                || t.starts_with("分类浏览")
                || t.contains("篇文章")
                || t.contains("查看更多")
                || t.contains("特训营")
                || t.contains("私教课"))
        {
            return true;
        }
        if COUNTER_NOISE_RE.is_match(t) {
            return true;
        }
    }

    // Footer markers (about site, partners, friend links, policy links, follow QR labels)
    if idx + 80 >= total {
        if matches!(
            t,
            "友情链接"
                | "合作伙伴"
                | "隐私政策"
                | "投稿须知"
                | "意见反馈"
                | "帮助中心"
                | "相关推荐"
                | "相关阅读"
                | "推荐阅读"
                | "延伸阅读"
                | "公众号"
                | "视频号"
        ) {
            return true;
        }
        if t.starts_with("关于 ") && (t.contains("平台") || t.contains("woshipm") || t.contains("学习、交流")) {
            return true;
        }
    }

    // Promo / QR follow / reprint boilerplate near article boundaries
    if (idx <= 12 || idx + 35 >= total)
        && char_len <= 120
        && (t.contains("长按识别二维码")
            || t.contains("扫码关注公众号")
            || t.contains("点击上方蓝字关注")
            || t.contains("未经许可，禁止转载")
            || t.contains("未经许可禁止转载")
            || t.contains("添加微信领取")
            || t.contains("回复关键词领取"))
    {
        return true;
    }

    false
}

/// Fast O(N) detector deciding whether an article exhibits scraped web-chrome / ad / menu clutter
/// worth purifying via Codex Agent on open.
pub fn detect_article_noise_hint(raw_blocks: &[ArticleBlock], doc_title: &str) -> bool {
    let total = raw_blocks.len();
    if total < 4 {
        return false;
    }

    let mut score = 0usize;
    let mut consecutive_short_link_items = 0usize;

    for (idx, block) in raw_blocks.iter().enumerate() {
        match block {
            ArticleBlock::Image { src, alt, .. } => {
                if is_logo_or_ad_banner_image(src, alt, idx, total) {
                    score += 2;
                }
            }
            _ => {
                let text = block_plain_text(block);
                let trimmed = text.trim();
                if trimmed.is_empty() {
                    continue;
                }
                if idx <= 80 && is_duplicate_title_block(trimmed, doc_title) {
                    score += 1;
                }
                let (links, linked_chars) = block_link_stats(block);
                if is_portal_header_chrome_line(trimmed, idx, total, links, linked_chars) {
                    score += 2;
                }

                let char_len = trimmed.chars().count();
                let is_pure_short_link_li = matches!(block, ArticleBlock::ListItem { ordered: false, .. })
                    && char_len <= 24
                    && links >= 1
                    && linked_chars * 10 >= char_len.max(1) * 7;
                if (idx <= 55 || idx + 80 >= total) && is_pure_short_link_li {
                    consecutive_short_link_items += 1;
                    if consecutive_short_link_items == 4 {
                        score += 2;
                    }
                } else {
                    consecutive_short_link_items = 0;
                }
            }
        }
        if score >= 2 {
            return true;
        }
    }

    false
}

/// Deterministic surgical boundary-aware fallback cleaner (used ONLY if Codex & cloud LLM are offline).
/// Sweeps contiguous portal headers (0..body_start) and portal footers (footer_start..total) cleanly
/// instead of leaving fragmented VIP/APP/QR crumbs behind.
pub fn heuristic_clean_noise_indices(
    raw_blocks: &[ArticleBlock],
    doc_title: &str,
    protected: &HashSet<usize>,
) -> Vec<usize> {
    let total = raw_blocks.len();
    if total < 4 {
        return Vec::new();
    }

    let mut candidate: HashSet<usize> = HashSet::new();
    let mut header_chrome_hits = 0usize;
    let mut last_header_anchor: Option<usize> = None;
    let header_scan_limit = (total * 45 / 100).min(95);

    // 1. Direct chrome, logo, counter, and duplicate-title detection
    for (idx, block) in raw_blocks.iter().enumerate() {
        if protected.contains(&idx) {
            continue;
        }
        match block {
            ArticleBlock::Image { src, alt, .. } => {
                if is_logo_or_ad_banner_image(src, alt, idx, total) {
                    candidate.insert(idx);
                    if idx <= header_scan_limit {
                        header_chrome_hits += 1;
                        last_header_anchor = Some(idx);
                    }
                }
            }
            _ => {
                let text = block_plain_text(block);
                let trimmed = text.trim();
                if trimmed.is_empty() {
                    continue;
                }
                if idx <= header_scan_limit && is_duplicate_title_block(trimmed, doc_title) {
                    candidate.insert(idx);
                    if idx > 0 && header_chrome_hits >= 2 {
                        last_header_anchor = Some(idx);
                    }
                    continue;
                }
                let (links, linked_chars) = block_link_stats(block);
                if is_portal_header_chrome_line(trimmed, idx, total, links, linked_chars) {
                    candidate.insert(idx);
                    if idx <= header_scan_limit {
                        header_chrome_hits += 1;
                        last_header_anchor = Some(idx);
                    }
                    continue;
                }
                // Bare "36 分钟" or ISO date right next to scraped header chrome / counters
                if idx <= header_scan_limit
                    && (READING_DURATION_ONLY_RE.is_match(trimmed)
                        || (trimmed.len() == 10
                            && trimmed.chars().nth(4) == Some('-')
                            && trimmed.chars().nth(7) == Some('-')))
                    && header_chrome_hits >= 2
                {
                    candidate.insert(idx);
                    last_header_anchor = Some(idx);
                }
            }
        }
    }

    // 2. Header boundary sweep: when >= 3 portal chrome blocks precede a header boundary anchor
    //    (e.g. nav menu + VIP modal + login modal + duplicate title + view counters), sweep ALL blocks
    //    from `0..=anchor` (stopping before any genuine long prose paragraph > 95 chars with low link density!).
    if header_chrome_hits >= 3 {
        if let Some(anchor) = last_header_anchor {
            let mut safe_end = anchor;
            for k in 0..=anchor {
                if protected.contains(&k) {
                    safe_end = k.saturating_sub(1);
                    break;
                }
                let text = block_plain_text(&raw_blocks[k]);
                let trimmed = text.trim();
                let clen = trimmed.chars().count();
                let (links, linked_chars) = block_link_stats(&raw_blocks[k]);
                let is_long_prose = matches!(
                    raw_blocks[k],
                    ArticleBlock::Paragraph { .. } | ArticleBlock::Blockquote { .. }
                ) && clen >= 95
                    && linked_chars * 10 < clen * 4
                    && !is_portal_header_chrome_line(trimmed, k, total, links, linked_chars);
                if is_long_prose {
                    safe_end = k.saturating_sub(1);
                    break;
                }
            }
            for k in 0..=safe_end {
                if !protected.contains(&k) {
                    candidate.insert(k);
                }
            }
            // Also sweep immediate trailing metadata counters right after `safe_end` (author, date, views, mins)
            let mut cursor = safe_end + 1;
            let max_trail = (safe_end + 10).min(total);
            while cursor < max_trail {
                if protected.contains(&cursor) {
                    break;
                }
                match &raw_blocks[cursor] {
                    ArticleBlock::Image { src, alt, .. }
                        if is_logo_or_ad_banner_image(src, alt, cursor, total) =>
                    {
                        candidate.insert(cursor);
                        cursor += 1;
                    }
                    b => {
                        let t = block_plain_text(b);
                        let tr = t.trim();
                        let clen = tr.chars().count();
                        let (links, linked_chars) = block_link_stats(b);
                        let is_meta_crumb = tr.is_empty()
                            || COUNTER_NOISE_RE.is_match(tr)
                            || READING_DURATION_ONLY_RE.is_match(tr)
                            || is_portal_header_chrome_line(tr, cursor, total, links, linked_chars)
                            || (clen <= 16
                                && (tr.len() == 10 && tr.chars().nth(4) == Some('-')))
                            || (clen <= 18 && links >= 1 && linked_chars * 10 >= clen.max(1) * 7);
                        if is_meta_crumb {
                            candidate.insert(cursor);
                            cursor += 1;
                        } else {
                            break;
                        }
                    }
                }
            }
        }
    }

    // 3. Footer boundary sweep: find earliest unmistakable portal footer marker in the last 45%
    //    and sweep everything from that marker to `total - 1` (never crossing a protected highlight!).
    let footer_min_idx = (total * 55 / 100).max(2);
    let mut footer_cut: Option<usize> = None;
    for idx in footer_min_idx..total {
        let text = block_plain_text(&raw_blocks[idx]);
        let trimmed = text.trim();
        let is_footer_start = matches!(
            trimmed,
            "合作伙伴" | "友情链接" | "相关推荐" | "相关阅读" | "推荐阅读"
        ) || trimmed.starts_with("旗下品牌:")
            || trimmed.starts_with("旗下品牌：")
            || trimmed.contains("ICP备")
            || trimmed.contains("公网安备")
            || (trimmed == "关于"
                && idx + 1 < total
                && block_plain_text(&raw_blocks[idx + 1]).contains("平台"));
        if is_footer_start {
            footer_cut = Some(idx);
            break;
        }
    }
    if let Some(cut) = footer_cut {
        // Only sweep down if no protected highlight sits inside `cut..total`
        let has_prot_after = (cut..total).any(|k| protected.contains(&k));
        if !has_prot_after {
            for k in cut..total {
                candidate.insert(k);
            }
        }
    }

    // 4. Contiguous unordered link-directory clusters (>= 4 short linked list items in header/footer)
    let mut run_start: Option<usize> = None;
    for idx in 0..=total {
        let is_nav_li = if idx < total && (idx <= 55 || idx + 110 >= total) {
            match &raw_blocks[idx] {
                ArticleBlock::ListItem {
                    ordered: false,
                    text,
                    ..
                } => {
                    let t = text.trim();
                    let clen = t.chars().count();
                    let (links, linked_chars) = block_link_stats(&raw_blocks[idx]);
                    (clen <= 36 && links >= 1 && linked_chars * 10 >= clen.max(1) * 6)
                        || candidate.contains(&idx)
                }
                _ => false,
            }
        } else {
            false
        };

        if is_nav_li {
            if run_start.is_none() {
                run_start = Some(idx);
            }
        } else if let Some(st) = run_start.take() {
            if idx - st >= 4 {
                for k in st..idx {
                    if !protected.contains(&k) {
                        candidate.insert(k);
                    }
                }
            }
        }
    }

    let mut sorted: Vec<usize> = candidate.into_iter().collect();
    sorted.sort_unstable();
    sorted
}

/// Formats `raw_blocks` into a compact indexed outline for Codex surgical noise cleaning.
pub fn format_blocks_outline_for_cleaner(
    raw_blocks: &[ArticleBlock],
    protected: &HashSet<usize>,
) -> String {
    let mut out = String::with_capacity(raw_blocks.len() * 64);
    for (idx, block) in raw_blocks.iter().enumerate() {
        let prot_tag = if protected.contains(&idx) {
            " [PROTECTED_HIGHLIGHT]"
        } else {
            ""
        };
        match block {
            ArticleBlock::Image { src, alt, .. } => {
                let short_src: String = src.chars().rev().take(56).collect::<Vec<_>>().into_iter().rev().collect();
                let short_alt: String = alt.trim().chars().take(40).collect();
                out.push_str(&format!(
                    "[{idx}] image{prot_tag} alt=\"{short_alt}\" src=\"...{short_src}\"\n"
                ));
            }
            ArticleBlock::Divider => {
                out.push_str(&format!("[{idx}] divider{prot_tag}\n"));
            }
            _ => {
                let kind = match block {
                    ArticleBlock::Heading { level, .. } => format!("h{level}"),
                    ArticleBlock::Paragraph { .. } => "p".to_string(),
                    ArticleBlock::Blockquote { .. } => "quote".to_string(),
                    ArticleBlock::ListItem { ordered: true, .. } => "oli".to_string(),
                    ArticleBlock::ListItem { ordered: false, .. } => "uli".to_string(),
                    ArticleBlock::CodeBlock { .. } => "code".to_string(),
                    ArticleBlock::MathBlock { .. } => "math".to_string(),
                    ArticleBlock::Table { .. } => "table".to_string(),
                    _ => "block".to_string(),
                };
                let text = block_plain_text(block).replace('\n', " ");
                let trimmed = text.trim();
                let clen = trimmed.chars().count();
                let (links, linked_chars) = block_link_stats(block);
                let preview: String = if clen <= 110 {
                    trimmed.to_string()
                } else {
                    let head: String = trimmed.chars().take(74).collect();
                    let tail: String = trimmed
                        .chars()
                        .rev()
                        .take(26)
                        .collect::<Vec<_>>()
                        .into_iter()
                        .rev()
                        .collect();
                    format!("{head} … {tail}")
                };
                if links > 0 {
                    out.push_str(&format!(
                        "[{idx}] {kind}(len={clen},links={links},link_chars={linked_chars}){prot_tag}: {preview}\n"
                    ));
                } else {
                    out.push_str(&format!("[{idx}] {kind}(len={clen}){prot_tag}: {preview}\n"));
                }
            }
        }
    }
    out
}

#[cfg(test)]
mod noise_clean_tests {
    use super::*;

    #[test]
    fn test_woshipm_noise_detection_and_lossless_block_rebuild() {
        let sample_html = r#"
            <div>对话OpenRouter CEO：Harness 正在取代超级 App | 人人都是产品经理</div>
            <p><img src="https://image.woshipm.com/fp/images/logo.png" alt="人人都是产品经理" /></p>
            <ul>
                <li><a href="https://www.woshipm.com/">首页</a></li>
                <li><a>培训课程</a> <a href="https://qidianla.com/a">名师辅导课</a> <a href="https://qidianla.com/b">AI产品经理特训营</a> <a href="https://qidianla.com/c">查看更多</a></li>
                <li><a>分类浏览</a> <a href="https://woshipm.com/1">业界动态 31502篇文章</a> <a href="https://woshipm.com/2">产品设计 19591篇文章</a> <a href="https://woshipm.com/3">产品运营 15377篇文章</a></li>
                <li><a href="https://woshipm.com/act">活动讲座</a></li>
                <li><a href="https://woshipm.com/qa">问答</a></li>
            </ul>
            <div><a href="https://api.woshipm.com/search">搜索</a></div>
            <div>APP <img src="https://image.woshipm.com/build/img/footer-appdownload.png" /></div>
            <div><img src="https://image.woshipm.com/VIP.svg" /></div>
            <div>起点课堂会员权益</div>
            <div>注册 | 登录</div>
            <div>登录人人都是产品经理即可获得以下权益</div>
            <h2>对话OpenRouter CEO：Harness 正在取代超级 App</h2>
            <p>872 浏览</p>
            <p>2 收藏</p>
            <p>36 分钟</p>
            <p><img src="https://image.woshipm.com/2026/09/openrouter-hero.png" alt="OpenRouter CEO" /></p>
            <p>在创办 OpenRouter 之前，Alex Atallah 最广为人知的身份，是 <strong>OpenSea</strong> 的联合创始人。</p>
            <p>如今，Alex 把这套经验带到了 OpenRouter，连接不同模型与推理服务商。</p>
            <div>合作伙伴</div>
            <ul>
                <li><a href="https://pm265.com">PM265</a></li>
                <li><a href="https://pmbaobao.com">产品经理导航</a></li>
                <li><a href="https://qidianla.com">起点课堂</a></li>
                <li><a href="https://zbj.com">猪八戒网</a></li>
                <li><a href="https://imooc.com">慕课网</a></li>
            </ul>
            <p>©2010-2024 - 人人都是产品经理 - 粤ICP备14037330号 版权所有 © 深圳聚力创想信息科技有限公司</p>
        "#;

        let title = "对话OpenRouter CEO：Harness 正在取代超级 App";
        let (raw_plain, raw_blocks) = parse_html_to_blocks(sample_html, Some("https://www.woshipm.com"));
        assert!(detect_article_noise_hint(&raw_blocks, title));

        // Add a user highlight on a paragraph + intentionally also test protecting a block
        let mut hls = vec![Highlight {
            id: "hl_1".to_string(),
            document_id: "doc_1".to_string(),
            text: "OpenSea 的联合创始人".to_string(),
            note: String::new(),
            color: "yellow".to_string(),
            location_start: None,
            location_end: None,
            created_at: String::new(),
            updated_at: String::new(),
            readwise_highlight_id: None,
            tags: Vec::new(),
            document_title: None,
            document_author: None,
            source_url: None,
            category: None,
            fsrs_stability: 0.0,
            fsrs_difficulty: 5.0,
            fsrs_due_at: None,
            fsrs_reps: 0,
            fsrs_lapses: 0,
            fsrs_state: 0,
        }];

        let protected = protected_highlight_block_indices(&raw_plain, &raw_blocks, &hls);
        assert_eq!(protected.len(), 1);

        let remove_vec = heuristic_clean_noise_indices(&raw_blocks, title, &protected);
        let remove_set: HashSet<usize> = remove_vec.into_iter().collect();
        assert!(!remove_set.is_empty());

        let (clean_plain, clean_blocks) = rebuild_blocks_excluding_indices(&raw_blocks, &remove_set);
        assert!(!clean_plain.contains("培训课程"));
        assert!(!clean_plain.contains("分类浏览"));
        assert!(!clean_plain.contains("起点课堂会员权益"));
        assert!(!clean_plain.contains("注册 | 登录"));
        assert!(!clean_plain.contains("872 浏览"));
        assert!(!clean_plain.contains("合作伙伴"));
        assert!(!clean_plain.contains("粤ICP备"));
        assert!(!clean_plain.contains("猪八戒网"));
        assert!(clean_plain.contains("在创办 OpenRouter 之前"));
        assert!(clean_plain.contains("如今，Alex 把这套经验带到了 OpenRouter"));

        // Verify hero image is preserved while site logo is removed
        let imgs: Vec<&str> = clean_blocks
            .iter()
            .filter_map(|b| match b {
                ArticleBlock::Image { src, .. } => Some(src.as_str()),
                _ => None,
            })
            .collect();
        assert_eq!(imgs, vec!["https://image.woshipm.com/2026/09/openrouter-hero.png"]);

        // Verify zero UTF-16 span drift on rebuilt blocks and highlight re-alignment!
        let clean_u16: Vec<u16> = clean_plain.encode_utf16().collect();
        for b in &clean_blocks {
            if let ArticleBlock::Paragraph { spans, .. } = b {
                for sp in spans {
                    let sliced = String::from_utf16(&clean_u16[sp.char_start..sp.char_end]).unwrap();
                    assert_eq!(sliced, sp.text);
                }
            }
        }
        align_highlights_to_plain_text(&clean_plain, &mut hls);
        let hs = hls[0].location_start.unwrap() as usize;
        let he = hls[0].location_end.unwrap() as usize;
        assert_eq!(
            String::from_utf16(&clean_u16[hs..he]).unwrap(),
            "OpenSea 的联合创始人"
        );
    }

    #[test]
    fn test_strip_llm_control_and_tool_markup_dsml_and_tool_call() {
        let leaked_spaced = "已完成初步检索。\n< | DSML | calls>\n< | DSML | invoke name=\"read_document_blocks\">\n< | DSML | parameter name=\"document_id\" string=\"true\">01m541jveh7wk06tg38zf37e01</ | DSML | parameter>\n</ | DSML | invoke>\n</ | DSML | calls>";
        assert_eq!(
            strip_llm_control_and_tool_markup(leaked_spaced),
            "已完成初步检索。"
        );

        let leaked_fullwidth = "<think>内部推演</think>结论如下：<｜DSML｜calls><｜DSML｜invoke name=\"search_knowledge_base\"><｜DSML｜parameter name=\"query\" string=\"true\">壁垒</｜DSML｜parameter></｜DSML｜invoke></｜DSML｜calls>";
        assert_eq!(
            strip_llm_control_and_tool_markup(leaked_fullwidth),
            "结论如下："
        );

        let streaming_partial = "正文前段内容\n<｜DSML｜invoke name=\"read_document_blocks\">";
        assert_eq!(
            strip_llm_control_and_tool_markup(streaming_partial),
            "正文前段内容"
        );

        let qwen_tool = "开始分析<tool_call>{\"name\":\"read_document_blocks\",\"arguments\":{\"document_id\":\"d1\"}}</tool_call>结束。";
        assert_eq!(
            strip_llm_control_and_tool_markup(qwen_tool),
            "开始分析结束。"
        );

        let legacy_ds = "摘要文字<｜tool▁calls▁begin｜>read_document_blocks<｜tool▁calls▁end｜>";
        assert_eq!(
            strip_llm_control_and_tool_markup(legacy_ds),
            "摘要文字"
        );

        let normal_md = "正常 Markdown：`const a = 1 < 2;` 以及 ```rust\nfn main() {}\n```";
        assert_eq!(strip_llm_think_blocks(normal_md), normal_md);
    }
}
