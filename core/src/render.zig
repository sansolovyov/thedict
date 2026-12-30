const std = @import("std");
const Allocator = std.mem.Allocator;
const text = @import("text.zig");
const pronunciation = @import("pronunciation.zig");

pub const Theme = enum(i32) {
    light = 0,
    dark = 1,
    sepia = 2,

    pub fn fromInt(v: i32) Theme {
        return switch (v) {
            1 => .dark,
            2 => .sepia,
            else => .light,
        };
    }

    pub fn attrName(self: Theme) []const u8 {
        return switch (self) {
            .light => "light",
            .dark => "dark",
            .sepia => "sepia",
        };
    }
};

pub const CssMode = enum(i32) {
    dict_with_theme = 0,
    unified = 1,
    dict_raw = 2,

    pub fn fromInt(v: i32) CssMode {
        return switch (v) {
            1 => .unified,
            2 => .dict_raw,
            else => .dict_with_theme,
        };
    }
};

pub const RenderSection = struct {
    dict_id: []const u8,
    dict_title: []const u8,
    headword: []const u8,
    html: []const u8,
    css: []const u8,
    css_mode: CssMode,
    lemma_for: ?[]const u8 = null,
    index_language: []const u8 = "",
};

/// Render one or more dictionary articles into a single self-contained HTML5 document
/// ready for `WKWebView`, Android `WebView`, or desktop browser preview.
pub fn renderDocument(
    allocator: Allocator,
    sections: []const RenderSection,
    theme: Theme,
    font_scale: f32,
) ![]u8 {
    return renderDocumentWithFooter(allocator, sections, &.{}, theme, font_scale);
}

/// Render dictionary articles with an optional bottom "Also a form of" lemma footer.
pub fn renderDocumentWithFooter(
    allocator: Allocator,
    sections: []const RenderSection,
    also_lemmas: []const []const u8,
    theme: Theme,
    font_scale: f32,
) ![]u8 {
    const clamped_scale: f32 = std.math.clamp(if (font_scale <= 0) 1.0 else font_scale, 0.7, 2.2);

    var out: std.Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();
    const w = &out.writer;

    const body_class = switch (theme) {
        .dark => "night night_mode",
        .sepia => "sepia",
        .light => "light",
    };

    try w.print(
        \\<!doctype html>
        \\<html lang="en" data-theme="{s}">
        \\<head>
        \\<meta charset="utf-8">
        \\<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=3, viewport-fit=cover">
        \\<style id="td-base">
        \\:root {{
        \\  color-scheme: {s};
        \\  --td-scale: {d:.2};
        \\  --td-bg: {s};
        \\  --td-surface: {s};
        \\  --td-fg: {s};
        \\  --td-fg-secondary: {s};
        \\  --td-fg-muted: {s};
        \\  --td-accent: {s};
        \\  --td-accent-soft: {s};
        \\  --td-accent-underline: {s};
        \\  --td-border: {s};
        \\  --td-quote-border: {s};
        \\  --td-serif: 'Iowan Old Style', 'New York', 'Source Serif 4', Charter, Georgia, 'Times New Roman', serif;
        \\  --td-sans: -apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Segoe UI', Roboto, sans-serif;
        \\  --td-mono: ui-monospace, 'SF Mono', Menlo, Consolas, monospace;
        \\}}
        \\* {{ box-sizing: border-box; }}
        \\html, body {{
        \\  margin: 0;
        \\  padding: 0;
        \\  background: var(--td-bg);
        \\  color: var(--td-fg);
        \\  font-family: var(--td-serif);
        \\  font-size: calc(16.5px * var(--td-scale));
        \\  line-height: 1.62;
        \\  -webkit-text-size-adjust: 100%;
        \\  word-wrap: break-word;
        \\  overflow-wrap: break-word;
        \\  font-kerning: normal;
        \\  font-variant-ligatures: common-ligatures;
        \\  hanging-punctuation: first;
        \\  text-rendering: optimizeLegibility;
        \\}}
        \\html[data-theme="dark"] body {{
        \\  -webkit-font-smoothing: antialiased;
        \\}}
        \\::selection {{
        \\  background: var(--td-accent-soft);
        \\}}
        \\.td-root {{
        \\  max-width: 700px;
        \\  margin: 0 auto;
        \\  padding: 14px 18px 44px;
        \\}}
        \\.td-dict-section {{
        \\  margin-bottom: 24px;
        \\  scroll-margin-top: 8px;
        \\}}
        \\.td-dict-section + .td-dict-section {{
        \\  padding-top: 20px;
        \\  border-top: 1px solid var(--td-border);
        \\}}
        \\.td-dict-header {{
        \\  display: flex;
        \\  align-items: center;
        \\  gap: 8px;
        \\  margin: 0 0 10px;
        \\  font-family: var(--td-sans);
        \\  font-size: 11px;
        \\  font-weight: 600;
        \\  letter-spacing: 0.08em;
        \\  text-transform: uppercase;
        \\  color: var(--td-fg-muted);
        \\}}
        \\.td-dict-badge {{
        \\  display: inline-block;
        \\  padding: 2px 8px;
        \\  border-radius: 999px;
        \\  background: var(--td-surface);
        \\  border: 1px solid var(--td-border);
        \\}}
        \\.td-lemma-badge {{
        \\  display: inline-block;
        \\  padding: 2px 8px;
        \\  border-radius: 999px;
        \\  background: var(--td-accent-soft);
        \\  color: var(--td-accent);
        \\  font-weight: 600;
        \\  letter-spacing: 0.02em;
        \\  text-transform: none;
        \\}}
        \\.td-also-lemmas {{
        \\  margin-top: 24px;
        \\  padding-top: 12px;
        \\  border-top: 1px solid var(--td-border);
        \\  font-family: var(--td-sans);
        \\  font-size: 13px;
        \\  color: var(--td-fg-muted);
        \\}}
        \\.td-also-lemmas a {{
        \\  color: var(--td-accent);
        \\  text-decoration: none;
        \\  font-weight: 600;
        \\}}
        \\.td-also-lemmas a:hover {{
        \\  text-decoration: underline;
        \\}}
        \\/* Quick Jump / Collapsible dictionary sections */
        \\summary.td-dict-header {{
        \\  list-style: none;
        \\  cursor: pointer;
        \\  user-select: none;
        \\  -webkit-user-select: none;
        \\}}
        \\summary.td-dict-header::-webkit-details-marker {{
        \\  display: none;
        \\}}
        \\details.td-dict-section:not([open]) > summary.td-dict-header {{
        \\  margin-bottom: 0;
        \\}}
        \\.td-dict-count {{
        \\  display: inline-flex;
        \\  align-items: center;
        \\  justify-content: center;
        \\  min-width: 18px;
        \\  height: 18px;
        \\  padding: 0 5px;
        \\  border-radius: 999px;
        \\  background: var(--td-accent-soft);
        \\  color: var(--td-accent);
        \\  font-size: 10px;
        \\  font-weight: 600;
        \\  letter-spacing: 0;
        \\  font-variant-numeric: tabular-nums;
        \\}}
        \\.td-dict-chevron {{
        \\  margin-left: auto;
        \\  width: 7px;
        \\  height: 7px;
        \\  border-right: 1.5px solid var(--td-fg-muted);
        \\  border-bottom: 1.5px solid var(--td-fg-muted);
        \\  transform: rotate(45deg);
        \\  transition: transform 0.16s ease;
        \\  flex-shrink: 0;
        \\}}
        \\details.td-dict-section:not([open]) > summary.td-dict-header .td-dict-chevron {{
        \\  transform: rotate(-45deg);
        \\}}
        \\.td-entry + .td-entry {{
        \\  margin-top: 16px;
        \\  padding-top: 14px;
        \\  border-top: 1px dashed var(--td-border);
        \\}}
        \\/* Pronunciation bar, speaker button, and LookUp-style tips pill */
        \\.td-pron-bar {{
        \\  display: flex;
        \\  flex-wrap: wrap;
        \\  align-items: flex-start;
        \\  gap: 8px;
        \\  margin: 4px 0 12px;
        \\  font-family: var(--td-sans);
        \\}}
        \\.td-pron-bar.td-pron-hidden {{
        \\  display: none;
        \\}}
        \\.td-pron-speak {{
        \\  display: inline-flex;
        \\  align-items: center;
        \\  justify-content: center;
        \\  width: 30px;
        \\  height: 30px;
        \\  padding: 0;
        \\  border-radius: 999px;
        \\  border: 1px solid var(--td-border);
        \\  background: var(--td-surface);
        \\  color: var(--td-accent);
        \\  cursor: pointer;
        \\  flex-shrink: 0;
        \\  user-select: none;
        \\  -webkit-user-select: none;
        \\  -webkit-touch-callout: none;
        \\  transition: transform 0.12s ease, background 0.15s ease, border-color 0.15s ease;
        \\}}
        \\.td-pron-speak:active {{
        \\  transform: scale(0.93);
        \\}}
        \\.td-pron-speak.td-pron-speaking {{
        \\  background: var(--td-accent);
        \\  border-color: var(--td-accent);
        \\  color: var(--td-bg);
        \\}}
        \\.td-pron-speak.td-pron-unavailable {{
        \\  opacity: 0.42;
        \\  color: var(--td-fg-muted);
        \\}}
        \\.td-pron-speak svg {{
        \\  width: 15px;
        \\  height: 15px;
        \\  display: block;
        \\}}
        \\.td-pron-tip {{
        \\  flex: 1 1 auto;
        \\  min-width: 0;
        \\}}
        \\.td-pron-pill {{
        \\  display: inline-flex;
        \\  flex-wrap: wrap;
        \\  align-items: center;
        \\  gap: 6px;
        \\  min-height: 30px;
        \\  padding: 4px 11px;
        \\  border-radius: 999px;
        \\  border: 1px solid var(--td-border);
        \\  background: var(--td-surface);
        \\  color: var(--td-fg-secondary);
        \\  font-size: 13px;
        \\  line-height: 1.3;
        \\  list-style: none;
        \\  cursor: pointer;
        \\  user-select: none;
        \\  -webkit-user-select: none;
        \\}}
        \\.td-pron-pill::-webkit-details-marker {{
        \\  display: none;
        \\}}
        \\.td-pron-label {{
        \\  font-size: 10px;
        \\  font-weight: 700;
        \\  letter-spacing: 0.05em;
        \\  text-transform: uppercase;
        \\  color: var(--td-accent);
        \\}}
        \\.td-pron-ipa {{
        \\  color: var(--td-fg);
        \\  font-weight: 500;
        \\}}
        \\.td-pron-sep {{
        \\  color: var(--td-fg-muted);
        \\}}
        \\.td-pron-respell {{
        \\  color: var(--td-fg-muted);
        \\  font-size: 12.5px;
        \\}}
        \\.td-pron-card {{
        \\  margin-top: 6px;
        \\  padding: 8px 12px;
        \\  border-radius: 10px;
        \\  border: 1px solid var(--td-border);
        \\  background: var(--td-surface);
        \\  font-size: 13px;
        \\  line-height: 1.45;
        \\  color: var(--td-fg-secondary);
        \\}}
        \\.td-pron-row + .td-pron-row {{
        \\  margin-top: 5px;
        \\  padding-top: 5px;
        \\  border-top: 1px solid var(--td-border);
        \\}}
        \\.td-pron-breakdown {{
        \\  font-size: 14px;
        \\  letter-spacing: 0.02em;
        \\  color: var(--td-fg);
        \\}}
        \\.td-pron-stress {{
        \\  font-weight: 700;
        \\  color: var(--td-accent);
        \\}}
        \\.td-pron-dot {{
        \\  margin: 0 3px;
        \\  color: var(--td-fg-muted);
        \\}}
        \\.td-pron-hint {{
        \\  margin-top: 4px;
        \\  font-size: 11px;
        \\  color: var(--td-fg-muted);
        \\}}
        \\/* Minimal universal media safety (applies in all modes including dict_raw) */
        \\.td-body img {{ max-width: 100%; height: auto; }}
        \\/* Non-raw themed defaults for dictionaries with custom CSS */
        \\.td-body:not(.td-raw) a {{ color: var(--td-accent); text-decoration: none; }}
        \\.td-body:not(.td-raw) a:hover {{ text-decoration: underline; }}
        \\.td-body:not(.td-raw) .w1913 {{
        \\  padding: 0 !important;
        \\  border-radius: 0 !important;
        \\  background-color: transparent !important;
        \\  font-size: calc(16.5px * var(--td-scale)) !important;
        \\}}
        \\/* Editorial typography for unstyled dictionaries (has_css == false) and Unified mode */
        \\.td-editorial {{
        \\  font-family: var(--td-serif);
        \\  color: var(--td-fg);
        \\}}
        \\.td-editorial .td-hw,
        \\.td-editorial .sd-hw,
        \\.td-editorial .hw,
        \\.td-editorial .headword,
        \\.td-editorial h1 {{
        \\  font-family: var(--td-serif);
        \\  font-size: 1.65em;
        \\  font-weight: 700;
        \\  line-height: 1.2;
        \\  letter-spacing: -0.015em;
        \\  color: var(--td-fg);
        \\  margin: 0 0 0.25em;
        \\}}
        \\.td-editorial h2 {{
        \\  font-size: 1.22em;
        \\  font-weight: 600;
        \\  line-height: 1.3;
        \\  color: var(--td-fg);
        \\  margin: 0.9em 0 0.35em;
        \\}}
        \\.td-editorial h3, .td-editorial h4 {{
        \\  font-size: 1.05em;
        \\  font-weight: 600;
        \\  line-height: 1.35;
        \\  color: var(--td-fg);
        \\  margin: 0.75em 0 0.3em;
        \\}}
        \\.td-editorial p {{ margin: 0.45em 0; }}
        \\.td-editorial a {{
        \\  color: var(--td-accent);
        \\  text-decoration: none;
        \\}}
        \\.td-editorial a[href^="entry://"] {{
        \\  text-decoration: underline;
        \\  text-decoration-color: var(--td-accent-underline);
        \\  text-underline-offset: 2px;
        \\  text-decoration-thickness: 1px;
        \\}}
        \\.td-editorial a:hover {{
        \\  text-decoration: underline;
        \\  text-decoration-color: var(--td-accent);
        \\}}
        \\/* Pronunciation / IPA */
        \\.td-editorial .sd-phonetic,
        \\.td-editorial .dsl-t,
        \\.td-editorial .pron,
        \\.td-editorial .ipa,
        \\.td-editorial .phonetic,
        \\.td-editorial .tr {{
        \\  font-family: var(--td-sans);
        \\  font-size: 0.9em;
        \\  color: var(--td-fg-muted);
        \\  letter-spacing: 0.01em;
        \\}}
        \\.td-editorial div.sd-phonetic {{ margin-bottom: 0.45em; }}
        \\/* Part-of-speech badges */
        \\.td-editorial .pos,
        \\.td-editorial .sd-pos,
        \\.td-editorial .part-of-speech,
        \\.td-editorial .gram {{
        \\  display: inline-block;
        \\  font-family: var(--td-sans);
        \\  font-size: 0.72em;
        \\  font-weight: 600;
        \\  font-style: normal;
        \\  letter-spacing: 0.06em;
        \\  text-transform: uppercase;
        \\  padding: 0.12em 0.5em;
        \\  border-radius: 4px;
        \\  background: var(--td-accent-soft);
        \\  color: var(--td-accent);
        \\  vertical-align: 0.08em;
        \\  margin-right: 0.35em;
        \\}}
        \\/* Abbreviations and domain labels */
        \\.td-editorial .sd-abr,
        \\.td-editorial .dsl-p,
        \\.td-editorial abbr {{
        \\  color: var(--td-fg-muted);
        \\  font-style: italic;
        \\  font-size: 0.92em;
        \\  text-decoration: none;
        \\}}
        \\/* Numbered sense lists */
        \\.td-editorial ul, .td-editorial ol {{
        \\  padding-left: 1.45em;
        \\  margin: 0.5em 0;
        \\}}
        \\.td-editorial li + li {{ margin-top: 0.45em; }}
        \\.td-editorial ol > li::marker {{
        \\  color: var(--td-accent);
        \\  font-family: var(--td-sans);
        \\  font-weight: 600;
        \\  font-size: 0.88em;
        \\  font-variant-numeric: tabular-nums;
        \\}}
        \\/* Examples and quotations */
        \\.td-editorial blockquote,
        \\.td-editorial .sd-ex,
        \\.td-editorial div.ex,
        \\.td-editorial .example,
        \\.td-editorial .quote,
        \\.td-editorial .cit {{
        \\  color: var(--td-fg-muted);
        \\  font-style: italic;
        \\  border-left: 2px solid var(--td-quote-border);
        \\  padding-left: 0.85em;
        \\  margin: 0.4em 0 0.55em 0.1em;
        \\  line-height: 1.52;
        \\}}
        \\.td-editorial span.ex,
        \\.td-editorial .dsl-ex {{
        \\  color: var(--td-fg-muted);
        \\  font-style: italic;
        \\}}
        \\/* Etymology and usage notes */
        \\.td-editorial .etym,
        \\.td-editorial .etymology,
        \\.td-editorial .note,
        \\.td-editorial .usage,
        \\.td-editorial aside {{
        \\  background: var(--td-surface);
        \\  border-radius: 6px;
        \\  padding: 0.55em 0.85em;
        \\  margin: 0.65em 0;
        \\  font-size: 0.92em;
        \\  color: var(--td-fg-secondary);
        \\  line-height: 1.54;
        \\}}
        \\.td-editorial .sd-co,
        \\.td-editorial .dsl-com {{
        \\  color: var(--td-fg-muted);
        \\  font-size: 0.92em;
        \\}}
        \\/* Editorial tables */
        \\.td-editorial table {{
        \\  display: block;
        \\  overflow-x: auto;
        \\  border-collapse: collapse;
        \\  max-width: 100%;
        \\  margin: 0.7em 0;
        \\  font-family: var(--td-sans);
        \\  font-size: 0.88em;
        \\  font-variant-numeric: tabular-nums;
        \\}}
        \\.td-editorial th, .td-editorial td {{
        \\  border: none;
        \\  border-bottom: 1px solid var(--td-border);
        \\  padding: 0.4em 0.65em;
        \\  text-align: left;
        \\}}
        \\.td-editorial th {{
        \\  background: var(--td-surface);
        \\  font-weight: 600;
        \\  color: var(--td-fg);
        \\}}
        \\/* Definition lists, dividers, inline code */
        \\.td-editorial dl {{ margin: 0.5em 0; }}
        \\.td-editorial dt {{ font-weight: 600; color: var(--td-fg); margin-top: 0.55em; }}
        \\.td-editorial dd {{ margin: 0.2em 0 0.4em 1.2em; color: var(--td-fg-secondary); }}
        \\.td-editorial hr {{ border: none; border-top: 1px solid var(--td-border); margin: 0.9em 0; }}
        \\.td-editorial code, .td-editorial kbd {{
        \\  font-family: var(--td-mono);
        \\  font-size: 0.88em;
        \\  background: var(--td-surface);
        \\  padding: 0.1em 0.35em;
        \\  border-radius: 4px;
        \\}}
        \\/* StarDict and ABBYY Lingvo DSL harmonization */
        \\.td-editorial .sd-plain,
        \\.td-editorial .sd-pango,
        \\.td-editorial .sd-xdxf {{ margin: 0.25em 0; }}
        \\.td-editorial .dsl-m {{ margin: 0.2em 0; }}
        \\.td-editorial .dsl-m0 {{ margin-left: 0; }}
        \\.td-editorial .dsl-m1 {{ margin-left: 0; }}
        \\.td-editorial .dsl-m2 {{ margin-left: 1.1em; }}
        \\.td-editorial .dsl-m3 {{ margin-left: 2.2em; }}
        \\.td-editorial .dsl-m4 {{ margin-left: 3.3em; }}
        \\.td-editorial .dsl-m5 {{ margin-left: 4.4em; }}
        \\.td-editorial .dsl-m6 {{ margin-left: 5.5em; }}
        \\.td-editorial .dsl-m7 {{ margin-left: 6.6em; }}
        \\.td-editorial .dsl-m8 {{ margin-left: 7.7em; }}
        \\.td-editorial .dsl-m9 {{ margin-left: 8.8em; }}
        \\.td-editorial .dsl-c {{ color: var(--td-accent); }}
        \\.td-editorial .dsl-stress {{ text-decoration: underline dotted; }}
        \\.td-editorial .dsl-subentry {{ font-weight: 700; color: var(--td-fg); margin: 0.75em 0 0.2em; }}
        \\.td-editorial .dsl-sound {{ text-decoration: none; margin: 0 0.2em; }}
        \\/* Unified mode preserves .td-editorial hierarchy without !important color flattening */
        \\.td-unified {{
        \\  font-family: var(--td-serif);
        \\  color: var(--td-fg);
        \\}}
        \\</style>
        \\
    , .{
        theme.attrName(),
        if (theme == .dark) "dark" else "light",
        clamped_scale,
        switch (theme) {
            .light => "#FFFFFF",
            .dark => "#141413",
            .sepia => "#F6F2E9",
        },
        switch (theme) {
            .light => "#F5F4F0",
            .dark => "#22211F",
            .sepia => "#ECE6D8",
        },
        switch (theme) {
            .light => "#1C1B18",
            .dark => "#ECE6DB",
            .sepia => "#201D18",
        },
        switch (theme) {
            .light => "#3A3832",
            .dark => "#C8C1B4",
            .sepia => "#3D382F",
        },
        switch (theme) {
            .light => "#6E6A61",
            .dark => "#9B9589",
            .sepia => "#6F685C",
        },
        switch (theme) {
            .light => "#8E3A1E",
            .dark => "#E2AC67",
            .sepia => "#8E3A1E",
        },
        switch (theme) {
            .light => "rgba(142, 58, 30, 0.09)",
            .dark => "rgba(226, 172, 103, 0.14)",
            .sepia => "rgba(142, 58, 30, 0.10)",
        },
        switch (theme) {
            .light => "rgba(142, 58, 30, 0.35)",
            .dark => "rgba(226, 172, 103, 0.42)",
            .sepia => "rgba(142, 58, 30, 0.35)",
        },
        switch (theme) {
            .light => "#E5E2DA",
            .dark => "#2E2C28",
            .sepia => "#E2DBCC",
        },
        switch (theme) {
            .light => "#D4CFC3",
            .dark => "#3F3C36",
            .sepia => "#CFC6B4",
        },
    });

    // Emit each dictionary's inline stylesheet once (unless css_mode == .unified)
    for (sections, 0..) |sec, idx| {
        if (sec.css_mode == .unified or sec.css.len == 0) continue;
        // Skip duplicate stylesheet from earlier section with the same dict_id
        var dup = false;
        for (sections[0..idx]) |prev| {
            if (std.mem.eql(u8, prev.dict_id, sec.dict_id)) {
                dup = true;
                break;
            }
        }
        if (dup) continue;

        try w.writeAll("<style data-dict-css=\"");
        try text.writeHtmlEscaped(w, sec.dict_id);
        try w.writeAll("\">\n");
        const rewritten_css = try rewriteCssUrls(allocator, sec.css, sec.dict_id);
        defer allocator.free(rewritten_css);
        const scope_sel = try formatDictScopeSelector(allocator, sec.dict_id);
        defer allocator.free(scope_sel);
        const scoped_css = try scopeDictionaryCss(
            allocator,
            rewritten_css,
            scope_sel,
            sec.css_mode == .dict_with_theme,
        );
        defer allocator.free(scoped_css);
        try w.writeAll(scoped_css);
        try w.writeAll("\n</style>\n");
    }

    try w.print("</head>\n<body class=\"{s}\" data-theme=\"{s}\">\n<main class=\"td-root\">\n", .{
        body_class,
        theme.attrName(),
    });

    if (sections.len == 0) {
        try w.writeAll("<p class=\"td-empty\" style=\"color:var(--td-fg-muted);font-family:var(--td-sans);\">No matching entries.</p>");
    } else {
        var group_count: usize = 0;
        {
            var gi: usize = 0;
            while (gi < sections.len) {
                group_count += 1;
                const cur_id = sections[gi].dict_id;
                gi += 1;
                while (gi < sections.len and std.mem.eql(u8, sections[gi].dict_id, cur_id)) : (gi += 1) {}
            }
        }
        const collapsible = group_count >= 2;

        var gi: usize = 0;
        while (gi < sections.len) {
            const first = sections[gi];
            var end = gi + 1;
            while (end < sections.len and std.mem.eql(u8, sections[end].dict_id, first.dict_id)) : (end += 1) {}
            const group = sections[gi..end];
            gi = end;

            if (collapsible) {
                try w.writeAll("<details open id=\"td-dict-");
            } else {
                try w.writeAll("<section id=\"td-dict-");
            }
            try text.writeHtmlEscaped(w, first.dict_id);
            try w.writeAll("\" class=\"td-dict-section\" data-dict-id=\"");
            try text.writeHtmlEscaped(w, first.dict_id);
            try w.print("\" data-entry-count=\"{d}\">\n", .{group.len});

            if (collapsible) {
                try w.writeAll("<summary class=\"td-dict-header\"><span class=\"td-dict-badge\">");
                try text.writeHtmlEscaped(w, first.dict_title);
                try w.writeAll("</span>");
                if (first.lemma_for) |lf| {
                    try w.writeAll("<span class=\"td-lemma-badge\">");
                    try text.writeHtmlEscaped(w, first.headword);
                    try w.writeAll(" ← ");
                    try text.writeHtmlEscaped(w, lf);
                    try w.writeAll("</span>");
                }
                if (group.len > 1) {
                    try w.print("<span class=\"td-dict-count\">{d}</span>", .{group.len});
                }
                try w.writeAll("<span class=\"td-dict-chevron\" aria-hidden=\"true\"></span></summary>\n");
            } else if (first.dict_title.len > 0) {
                try w.writeAll("<div class=\"td-dict-header\"><span class=\"td-dict-badge\">");
                try text.writeHtmlEscaped(w, first.dict_title);
                try w.writeAll("</span>");
                if (first.lemma_for) |lf| {
                    try w.writeAll("<span class=\"td-lemma-badge\">");
                    try text.writeHtmlEscaped(w, first.headword);
                    try w.writeAll(" ← ");
                    try text.writeHtmlEscaped(w, lf);
                    try w.writeAll("</span>");
                }
                if (group.len > 1) {
                    try w.print("<span class=\"td-dict-count\">{d}</span>", .{group.len});
                }
                try w.writeAll("</div>\n");
            }

            const is_unified = first.css_mode == .unified;
            const is_raw = first.css_mode == .dict_raw;
            var any_inline_style = false;
            if (!is_unified and !is_raw and first.css.len == 0) {
                for (group) |sec| {
                    if (hasInlineStyleTag(sec.html)) {
                        any_inline_style = true;
                        break;
                    }
                }
            }
            const use_editorial = is_unified or
                (first.css_mode == .dict_with_theme and first.css.len == 0 and !any_inline_style);

            const cls = if (is_raw)
                "td-body td-raw"
            else if (is_unified)
                "td-body td-editorial td-unified"
            else if (use_editorial)
                "td-body td-editorial"
            else
                "td-body";

            // Pre-clean all entries in this dictionary group so we can extract pronunciation
            // metadata (IPA + bundled audio URLs) and render the isolated `.td-pron-bar`.
            const cleaned_entries = try allocator.alloc([]u8, group.len);
            defer {
                for (cleaned_entries) |c| allocator.free(c);
                allocator.free(cleaned_entries);
            }
            @memset(cleaned_entries, &.{});
            for (group, 0..) |sec, ei| {
                cleaned_entries[ei] = try cleanBodyHtml(allocator, sec.html, sec.dict_id, is_unified);
            }

            var pron_info = try pronunciation.extractFromHtml(allocator, cleaned_entries[0], first.index_language);
            defer pron_info.deinit(allocator);

            const has_auto_hw = use_editorial and first.headword.len > 0 and !bodyHasHeading(cleaned_entries[0]);

            // When the dictionary renders its own heading (or in dict_raw), place `.td-pron-bar`
            // right above `.td-body` so dictionary CSS cannot override the pill's layout.
            if (first.headword.len > 0 and !has_auto_hw) {
                try writePronunciationBar(w, first.dict_id, first.headword, first.index_language, &pron_info);
            }

            try w.print("<div class=\"{s}\">\n", .{cls});

            for (group, 0..) |sec, ei| {
                if (group.len > 1) {
                    try w.writeAll("<div class=\"td-entry\">\n");
                }

                const cleaned = cleaned_entries[ei];

                if (use_editorial and sec.headword.len > 0 and !bodyHasHeading(cleaned)) {
                    try w.writeAll("<h1 class=\"td-hw\">");
                    try text.writeHtmlEscaped(w, sec.headword);
                    try w.writeAll("</h1>\n");
                    if (ei == 0) {
                        try writePronunciationBar(w, first.dict_id, first.headword, first.index_language, &pron_info);
                    }
                }

                try w.writeAll(cleaned);

                if (group.len > 1) {
                    try w.writeAll("\n</div>\n");
                }
            }

            if (collapsible) {
                try w.writeAll("\n</div>\n</details>\n");
            } else {
                try w.writeAll("\n</div>\n</section>\n");
            }
        }
    }

    if (also_lemmas.len > 0) {
        try w.writeAll("<footer class=\"td-also-lemmas\">Also a form of: ");
        for (also_lemmas, 0..) |lem, idx| {
            if (idx > 0) try w.writeAll(", ");
            try w.writeAll("<a href=\"entry://");
            try text.writeHtmlEscaped(w, lem);
            try w.writeAll("\">");
            try text.writeHtmlEscaped(w, lem);
            try w.writeAll("</a>");
        }
        try w.writeAll("</footer>\n");
    }

    try w.writeAll("</main>\n</body>\n</html>\n");
    return try out.toOwnedSlice();
}

/// Public wrapper around `cleanBodyHtml` used by `library.zig` to extract section metadata.
pub fn cleanBodyHtmlPublic(
    allocator: Allocator,
    html: []const u8,
    dict_id: []const u8,
    strip_inline_styles: bool,
) ![]u8 {
    return cleanBodyHtml(allocator, html, dict_id, strip_inline_styles);
}

fn writePronunciationBar(
    w: anytype,
    dict_id: []const u8,
    headword: []const u8,
    index_language: []const u8,
    info: *const pronunciation.PronunciationInfo,
) !void {
    const norm_lang = pronunciation.normalizeLanguageCode(index_language);
    const primary_audio: []const u8 = if (info.audio_urls.len > 0) info.audio_urls[0] else "";

    try w.writeAll("<div class=\"td-pron-bar\" data-dict-id=\"");
    try text.writeHtmlEscaped(w, dict_id);
    try w.writeAll("\" data-headword=\"");
    try text.writeHtmlEscaped(w, headword);
    try w.writeAll("\" data-lang=\"");
    try text.writeHtmlEscaped(w, norm_lang);
    try w.writeAll("\" data-audio=\"");
    try text.writeHtmlEscaped(w, primary_audio);
    try w.writeAll("\">");

    try w.writeAll("<button type=\"button\" class=\"td-pron-speak\" aria-label=\"Pronounce ");
    try text.writeHtmlEscaped(w, headword);
    try w.print("\" data-has-audio=\"{s}\">", .{if (primary_audio.len > 0) "true" else "false"});
    // Crisp inline speaker SVG (inherits currentColor)
    try w.writeAll(
        \\<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polygon points="11 5 6 9 2 9 2 15 6 15 11 19 11 5"/><path d="M15.54 8.46a5 5 0 0 1 0 7.07"/><path d="M19.07 4.93a10 10 0 0 1 0 14.14"/></svg>
    );
    try w.writeAll("</button>");

    if (info.items.len > 0) {
        const primary = info.items[0];
        try w.writeAll("<details class=\"td-pron-tip\"><summary class=\"td-pron-pill\">");
        if (primary.label) |lbl| {
            try w.writeAll("<span class=\"td-pron-label\">");
            try text.writeHtmlEscaped(w, lbl);
            try w.writeAll("</span>");
        }
        try w.writeAll("<span class=\"td-pron-ipa\">");
        try text.writeHtmlEscaped(w, primary.ipa);
        try w.writeAll("</span>");
        if (primary.respelling) |resp| {
            try w.writeAll("<span class=\"td-pron-sep\" aria-hidden=\"true\">·</span><span class=\"td-pron-respell\">");
            try text.writeHtmlEscaped(w, resp);
            try w.writeAll("</span>");
        }
        try w.writeAll("</summary><div class=\"td-pron-card\">");
        for (info.items) |item| {
            try w.writeAll("<div class=\"td-pron-row\">");
            if (item.label) |lbl| {
                try w.writeAll("<span class=\"td-pron-label\">");
                try text.writeHtmlEscaped(w, lbl);
                try w.writeAll("</span> ");
            }
            try w.writeAll("<span class=\"td-pron-breakdown\">");
            try pronunciation.writeBreakdownHtml(w, item.ipa, item.respelling);
            try w.writeAll("</span></div>");
        }
        try w.writeAll("<div class=\"td-pron-hint\">Hold speaker for slow pronunciation or voice settings</div>");
        try w.writeAll("</div></details>");
    }

    try w.writeAll("</div>\n");
}

/// Remove `<link rel="stylesheet" ...>` tags (whose CSS is already inlined by the engine),
/// normalize `bword://` links to `entry://`, and rewrite relative resource references
/// (images, audio, fonts, `sound://`, `file://`) to `thedict-res://<dict_id>/<path>`.
/// When `strip_inline_styles` is true (`CssMode.unified`), also removes `<style>` blocks,
/// inline `style`/`bgcolor` attributes, and `<font color/face/size>` attributes so that
/// `.td-editorial` can apply a consistent typographic hierarchy without `!important` overrides.
fn cleanBodyHtml(
    allocator: Allocator,
    html: []const u8,
    dict_id: []const u8,
    strip_inline_styles: bool,
) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, html.len + 64);

    var i: usize = 0;
    while (i < html.len) {
        if (html[i] == '<' and i + 1 < html.len and isTagStartChar(html[i + 1])) {
            // Preserve HTML comments verbatim
            if (std.mem.startsWith(u8, html[i..], "<!--")) {
                const end_comment = std.mem.indexOfPos(u8, html, i + 4, "-->") orelse html.len;
                const next_i = if (end_comment < html.len) end_comment + 3 else html.len;
                try out.appendSlice(allocator, html[i..next_i]);
                i = next_i;
                continue;
            }

            if (findTagEnd(html, i + 1)) |gt| {
                const tag = html[i + 1 .. gt];
                if (text.startsWithIgnoreCase(tag, "link") and
                    text.indexOfIgnoreCasePos(tag, 0, "stylesheet") != null)
                {
                    i = gt + 1;
                    continue;
                }
                if (strip_inline_styles and isTagName(tag, "style")) {
                    if (text.indexOfIgnoreCasePos(html, gt + 1, "</style>")) |end_style| {
                        i = end_style + "</style>".len;
                        continue;
                    }
                }
                // Closing tags or doctype/processing instructions need no attribute rewriting
                if (tag.len > 0 and (tag[0] == '/' or tag[0] == '!' or tag[0] == '?')) {
                    try out.appendSlice(allocator, html[i .. gt + 1]);
                    i = gt + 1;
                    continue;
                }

                try out.append(allocator, '<');
                try rewriteTagAttributes(allocator, &out, tag, dict_id, strip_inline_styles);
                try out.append(allocator, '>');
                i = gt + 1;
                continue;
            }
        }
        // Normalize stray bword:// outside tags if any
        if (i + 8 <= html.len and text.startsWithIgnoreCase(html[i..], "bword://")) {
            try out.appendSlice(allocator, "entry://");
            i += 8;
            continue;
        }
        try out.append(allocator, html[i]);
        i += 1;
    }

    return try out.toOwnedSlice(allocator);
}

fn isTagName(tag: []const u8, expected: []const u8) bool {
    if (tag.len < expected.len) return false;
    if (!std.ascii.eqlIgnoreCase(tag[0..expected.len], expected)) return false;
    if (tag.len == expected.len) return true;
    const next = tag[expected.len];
    return isHtmlSpace(next) or next == '/';
}

/// Returns true if `html` contains an inline `<style>` tag (outside HTML comments).
fn hasInlineStyleTag(html: []const u8) bool {
    var i: usize = 0;
    while (i < html.len) {
        if (html[i] == '<' and i + 1 < html.len) {
            if (std.mem.startsWith(u8, html[i..], "<!--")) {
                const end_comment = std.mem.indexOfPos(u8, html, i + 4, "-->") orelse return false;
                i = end_comment + 3;
                continue;
            }
            if (findTagEnd(html, i + 1)) |gt| {
                const tag = html[i + 1 .. gt];
                if (isTagName(tag, "style")) return true;
                i = gt + 1;
                continue;
            }
        }
        i += 1;
    }
    return false;
}

/// Returns true if `html` already renders a visible headword/heading (`<h1>`–`<h3>` or a
/// common headword class token like `td-hw`, `sd-hw`, `hw`, `headword`, `dsl-hw`, `entry-title`).
fn bodyHasHeading(html: []const u8) bool {
    var i: usize = 0;
    while (i < html.len) {
        if (html[i] == '<' and i + 1 < html.len) {
            if (std.mem.startsWith(u8, html[i..], "<!--")) {
                const end_comment = std.mem.indexOfPos(u8, html, i + 4, "-->") orelse return false;
                i = end_comment + 3;
                continue;
            }
            if (findTagEnd(html, i + 1)) |gt| {
                const tag = html[i + 1 .. gt];
                if (tag.len > 0 and tag[0] != '/' and tag[0] != '!' and tag[0] != '?') {
                    if (isTagName(tag, "h1") or isTagName(tag, "h2") or isTagName(tag, "h3")) {
                        return true;
                    }
                    if (tagHasHeadwordClass(tag)) return true;
                }
                i = gt + 1;
                continue;
            }
        }
        i += 1;
    }
    return false;
}

fn tagHasHeadwordClass(tag: []const u8) bool {
    var i: usize = 0;
    while (i < tag.len and !isHtmlSpace(tag[i]) and tag[i] != '/') : (i += 1) {}

    while (i < tag.len) {
        while (i < tag.len and (isHtmlSpace(tag[i]) or tag[i] == '/')) : (i += 1) {}
        if (i >= tag.len) break;

        const name_start = i;
        while (i < tag.len and !isHtmlSpace(tag[i]) and tag[i] != '=' and tag[i] != '/') : (i += 1) {}
        const attr_name = tag[name_start..i];

        while (i < tag.len and isHtmlSpace(tag[i])) : (i += 1) {}
        if (i >= tag.len or tag[i] != '=') continue;
        i += 1;
        while (i < tag.len and isHtmlSpace(tag[i])) : (i += 1) {}
        if (i >= tag.len) break;

        var val_start = i;
        var val_end = i;
        if (tag[i] == '"' or tag[i] == '\'') {
            const quote = tag[i];
            i += 1;
            val_start = i;
            while (i < tag.len and tag[i] != quote) : (i += 1) {}
            val_end = i;
            if (i < tag.len) i += 1;
        } else {
            val_start = i;
            while (i < tag.len and !isHtmlSpace(tag[i])) : (i += 1) {
                if (tag[i] == '/' and i + 1 == tag.len) break;
            }
            val_end = i;
        }

        if (std.ascii.eqlIgnoreCase(attr_name, "class")) {
            var it = std.mem.tokenizeAny(u8, tag[val_start..val_end], " \t\r\n");
            while (it.next()) |cls| {
                const hw_classes = [_][]const u8{
                    "td-hw", "sd-hw", "hw", "headword", "dsl-hw", "entry-title",
                };
                for (hw_classes) |hc| {
                    if (std.ascii.eqlIgnoreCase(cls, hc)) return true;
                }
            }
        }
    }
    return false;
}

/// Find the closing `>` of an HTML tag, ignoring `>` inside quoted attribute values.
fn findTagEnd(html: []const u8, start: usize) ?usize {
    var j = start;
    var quote: u8 = 0;
    while (j < html.len) : (j += 1) {
        const c = html[j];
        if (quote != 0) {
            if (c == quote) quote = 0;
        } else if (c == '"' or c == '\'') {
            quote = c;
        } else if (c == '>') {
            return j;
        }
    }
    return null;
}

fn rewriteTagAttributes(
    allocator: Allocator,
    out: *std.ArrayList(u8),
    tag: []const u8,
    dict_id: []const u8,
    strip_inline_styles: bool,
) !void {
    // Copy tag name first
    var i: usize = 0;
    while (i < tag.len and !isHtmlSpace(tag[i]) and tag[i] != '/') : (i += 1) {}
    const tag_name = tag[0..i];
    const is_font_tag = std.ascii.eqlIgnoreCase(tag_name, "font");
    try out.appendSlice(allocator, tag_name);

    while (i < tag.len) {
        // Scan leading whitespace or trailing '/'
        const ws_start = i;
        while (i < tag.len and (isHtmlSpace(tag[i]) or tag[i] == '/')) : (i += 1) {}
        const ws_end = i;
        if (i >= tag.len) {
            try out.appendSlice(allocator, tag[ws_start..ws_end]);
            break;
        }

        // Read attribute name
        const name_start = i;
        while (i < tag.len and !isHtmlSpace(tag[i]) and tag[i] != '=' and tag[i] != '/') : (i += 1) {}
        const attr_name = tag[name_start..i];

        // Skip whitespace before '='
        const eq_ws_start = i;
        while (i < tag.len and isHtmlSpace(tag[i])) : (i += 1) {}
        if (i >= tag.len or tag[i] != '=') {
            try out.appendSlice(allocator, tag[ws_start..ws_end]);
            try out.appendSlice(allocator, attr_name);
            try out.appendSlice(allocator, tag[eq_ws_start..i]);
            continue;
        }
        // Scan whitespace + '='
        i += 1;
        while (i < tag.len and isHtmlSpace(tag[i])) : (i += 1) {}
        const eq_ws_end = i;
        if (i >= tag.len) {
            try out.appendSlice(allocator, tag[ws_start..ws_end]);
            try out.appendSlice(allocator, attr_name);
            try out.appendSlice(allocator, tag[eq_ws_start..eq_ws_end]);
            break;
        }

        // Read attribute value
        var quote: u8 = 0;
        var val_start = i;
        var val_end = i;
        if (tag[i] == '"' or tag[i] == '\'') {
            quote = tag[i];
            i += 1;
            val_start = i;
            while (i < tag.len and tag[i] != quote) : (i += 1) {}
            val_end = i;
            if (i < tag.len) i += 1;
        } else {
            val_start = i;
            while (i < tag.len and !isHtmlSpace(tag[i])) : (i += 1) {
                if (tag[i] == '/' and i + 1 == tag.len) break;
            }
            val_end = i;
        }

        const skip_attr = strip_inline_styles and (std.ascii.eqlIgnoreCase(attr_name, "style") or
            std.ascii.eqlIgnoreCase(attr_name, "bgcolor") or
            (is_font_tag and (std.ascii.eqlIgnoreCase(attr_name, "color") or
                std.ascii.eqlIgnoreCase(attr_name, "face") or
                std.ascii.eqlIgnoreCase(attr_name, "size"))));
        if (skip_attr) continue;

        try out.appendSlice(allocator, tag[ws_start..ws_end]);
        try out.appendSlice(allocator, attr_name);
        try out.appendSlice(allocator, tag[eq_ws_start..eq_ws_end]);

        const raw_val = tag[val_start..val_end];
        const is_src = std.ascii.eqlIgnoreCase(attr_name, "src") or
            std.ascii.eqlIgnoreCase(attr_name, "poster");
        const is_href = std.ascii.eqlIgnoreCase(attr_name, "href");

        if (quote != 0) try out.append(allocator, quote);
        if (is_src) {
            try writeRewrittenSrc(allocator, out, raw_val, dict_id);
        } else if (is_href) {
            try writeRewrittenHref(allocator, out, raw_val, dict_id);
        } else {
            try out.appendSlice(allocator, raw_val);
        }
        if (quote != 0) try out.append(allocator, quote);
    }
}

fn writeRewrittenSrc(
    allocator: Allocator,
    out: *std.ArrayList(u8),
    raw_val: []const u8,
    dict_id: []const u8,
) !void {
    const trimmed = std.mem.trim(u8, raw_val, " \t\r\n");
    if (trimmed.len == 0 or isExternalOrSpecialUrl(trimmed)) {
        try out.appendSlice(allocator, raw_val);
        return;
    }
    try appendResourceUrl(allocator, out, dict_id, trimmed);
}

fn writeRewrittenHref(
    allocator: Allocator,
    out: *std.ArrayList(u8),
    raw_val: []const u8,
    dict_id: []const u8,
) !void {
    const trimmed = std.mem.trim(u8, raw_val, " \t\r\n");
    if (trimmed.len == 0) {
        try out.appendSlice(allocator, raw_val);
        return;
    }
    if (text.startsWithIgnoreCase(trimmed, "bword://")) {
        try out.appendSlice(allocator, "entry://");
        try out.appendSlice(allocator, trimmed[8..]);
        return;
    }
    if (text.startsWithIgnoreCase(trimmed, "sound://") or
        text.startsWithIgnoreCase(trimmed, "file://"))
    {
        try appendResourceUrl(allocator, out, dict_id, trimmed);
        return;
    }
    if (isExternalOrSpecialUrl(trimmed)) {
        try out.appendSlice(allocator, raw_val);
        return;
    }
    // Rewrite relative hrefs that point to media/font resources (e.g. <a href="audio/dog.mp3">)
    if (hasResourceExtension(trimmed)) {
        try appendResourceUrl(allocator, out, dict_id, trimmed);
        return;
    }
    try out.appendSlice(allocator, raw_val);
}

fn appendResourceUrl(
    allocator: Allocator,
    out: *std.ArrayList(u8),
    dict_id: []const u8,
    raw: []const u8,
) !void {
    var p = raw;
    if (text.startsWithIgnoreCase(p, "sound://")) {
        p = p[8..];
    } else if (text.startsWithIgnoreCase(p, "file://")) {
        p = p[7..];
    }

    // Strip leading '/', '\', './', '.\', '../', '..\'
    while (p.len > 0) {
        if (p[0] == '/' or p[0] == '\\') {
            p = p[1..];
        } else if (p.len >= 2 and p[0] == '.' and (p[1] == '/' or p[1] == '\\')) {
            p = p[2..];
        } else if (p.len >= 3 and p[0] == '.' and p[1] == '.' and (p[2] == '/' or p[2] == '\\')) {
            p = p[3..];
        } else break;
    }

    if (p.len == 0) {
        try out.appendSlice(allocator, raw);
        return;
    }

    try out.appendSlice(allocator, "thedict-res://");
    try out.appendSlice(allocator, dict_id);
    try out.append(allocator, '/');
    for (p) |c| {
        try out.append(allocator, if (c == '\\') '/' else c);
    }
}

/// Build the CSS scope selector for a dictionary's body container: `#td-dict-<escaped_id> .td-body`.
pub fn formatDictScopeSelector(allocator: Allocator, dict_id: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, "#td-dict-");
    for (dict_id) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c >= 0x80) {
            try out.append(allocator, c);
        } else {
            try out.append(allocator, '\\');
            try out.append(allocator, c);
        }
    }
    try out.appendSlice(allocator, " .td-body");
    return try out.toOwnedSlice(allocator);
}

/// Scope a dictionary stylesheet to `scope_selector` (e.g. `#td-dict-foo .td-body`) so that
/// no rule can leak onto `<html>`, `<body>`, header chrome, or sibling dictionaries.
///
/// - Preserves comments, quoted strings, `@charset`, `@import`, `@font-face`, `@keyframes`,
///   and `@-webkit-keyframes` untouched.
/// - Recursively scopes rules inside nested conditional/grouping at-rules (`@media`, `@supports`,
///   `@container`, `@layer`, `@document`).
/// - Rewrites bare `html`, `body`, `:root` to `scope_selector`, preserves theme-qualified
///   ancestor selectors (e.g. `body.night .w1913`, `.night_mode .w1913`, `[data-theme="dark"] .w1913`,
///   `body.td-theme-dark .foo`) ahead of `scope_selector`, and prefixes all other selectors with
///   `scope_selector`.
/// - When `strip_root_box_props` is true (`.dict_with_theme` mode), strips hard-coded
///   `background`, `background-color`, `color`, `margin*`, and `padding*` declarations from
///   rules targeting the root (`html`/`body`/`:root`) so the dictionary sits cleanly on TheDict's
///   Light / Sepia / Dark canvas while preserving all other styles and custom properties.
pub fn scopeDictionaryCss(
    allocator: Allocator,
    css: []const u8,
    scope_selector: []const u8,
    strip_root_box_props: bool,
) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, css.len + 128);
    try scopeCssBlock(allocator, &out, css, scope_selector, strip_root_box_props);
    return try out.toOwnedSlice(allocator);
}

fn scopeCssBlock(
    allocator: Allocator,
    out: *std.ArrayList(u8),
    css: []const u8,
    scope_selector: []const u8,
    strip_root_box_props: bool,
) !void {
    var i: usize = 0;
    while (i < css.len) {
        // Copy whitespace verbatim
        if (isHtmlSpace(css[i])) {
            try out.append(allocator, css[i]);
            i += 1;
            continue;
        }
        // Copy comments verbatim
        if (i + 1 < css.len and css[i] == '/' and css[i + 1] == '*') {
            const end = skipCssComment(css, i);
            try out.appendSlice(allocator, css[i..end]);
            i = end;
            continue;
        }
        // At-rule
        if (css[i] == '@') {
            const at_start = i;
            i += 1;
            const name_start = i;
            while (i < css.len and isCssIdentChar(css[i])) : (i += 1) {}
            const at_name = css[name_start..i];

            // Scan prelude until ';' or '{'
            const prelude_end = scanCssUntil(css, i, ";{");
            if (prelude_end >= css.len) {
                try out.appendSlice(allocator, css[at_start..]);
                break;
            }
            if (css[prelude_end] == ';') {
                try out.appendSlice(allocator, css[at_start .. prelude_end + 1]);
                i = prelude_end + 1;
                continue;
            }
            // Block at-rule: '{' ... matching '}'
            const block_open = prelude_end;
            const block_close = findMatchingBrace(css, block_open);
            if (isNestedGroupingAtRule(at_name)) {
                try out.appendSlice(allocator, css[at_start .. block_open + 1]);
                const inner = css[block_open + 1 .. block_close];
                try scopeCssBlock(allocator, out, inner, scope_selector, strip_root_box_props);
                if (block_close < css.len) {
                    try out.append(allocator, '}');
                    i = block_close + 1;
                } else {
                    i = css.len;
                }
            } else {
                // Opaque at-rule (@font-face, @keyframes, @-webkit-keyframes, @page, etc.)
                const end_pos = if (block_close < css.len) block_close + 1 else css.len;
                try out.appendSlice(allocator, css[at_start..end_pos]);
                i = end_pos;
            }
            continue;
        }

        // Qualified rule: selector list followed by '{ ... }'
        const sel_start = i;
        const brace_pos = scanCssUntil(css, i, "{};");
        if (brace_pos >= css.len) {
            try out.appendSlice(allocator, css[sel_start..]);
            break;
        }
        if (css[brace_pos] != '{') {
            // Stray ';' or '}' in malformed CSS: emit and advance
            try out.appendSlice(allocator, css[sel_start .. brace_pos + 1]);
            i = brace_pos + 1;
            continue;
        }
        const block_close = findMatchingBrace(css, brace_pos);
        const raw_selectors = css[sel_start..brace_pos];
        const raw_decls = css[brace_pos + 1 .. block_close];
        i = if (block_close < css.len) block_close + 1 else css.len;

        try emitScopedQualifiedRule(
            allocator,
            out,
            raw_selectors,
            raw_decls,
            scope_selector,
            strip_root_box_props,
        );
    }
}

fn emitScopedQualifiedRule(
    allocator: Allocator,
    out: *std.ArrayList(u8),
    raw_selectors: []const u8,
    raw_decls: []const u8,
    scope_selector: []const u8,
    strip_root_box_props: bool,
) !void {
    var root_sels: std.ArrayList([]u8) = .empty;
    defer {
        for (root_sels.items) |s| allocator.free(s);
        root_sels.deinit(allocator);
    }
    var normal_sels: std.ArrayList([]u8) = .empty;
    defer {
        for (normal_sels.items) |s| allocator.free(s);
        normal_sels.deinit(allocator);
    }

    // Split raw_selectors by top-level commas (ignoring (), [], quotes, comments)
    var part_start: usize = 0;
    var j: usize = 0;
    var paren_depth: usize = 0;
    var bracket_depth: usize = 0;
    while (j <= raw_selectors.len) {
        const at_end = j == raw_selectors.len;
        if (!at_end) {
            const c = raw_selectors[j];
            if (c == '/' and j + 1 < raw_selectors.len and raw_selectors[j + 1] == '*') {
                j = skipCssComment(raw_selectors, j);
                continue;
            }
            if (c == '"' or c == '\'') {
                j = skipCssString(raw_selectors, j);
                continue;
            }
            if (c == '(') {
                paren_depth += 1;
                j += 1;
                continue;
            }
            if (c == ')' and paren_depth > 0) {
                paren_depth -= 1;
                j += 1;
                continue;
            }
            if (c == '[') {
                bracket_depth += 1;
                j += 1;
                continue;
            }
            if (c == ']' and bracket_depth > 0) {
                bracket_depth -= 1;
                j += 1;
                continue;
            }
            if (c != ',' or paren_depth != 0 or bracket_depth != 0) {
                j += 1;
                continue;
            }
        }

        const slice = trimCssSelector(raw_selectors[part_start..j]);
        if (slice.len > 0) {
            const scoped = try scopeSingleSelector(allocator, slice, scope_selector);
            if (scoped.targets_root) {
                try root_sels.append(allocator, scoped.selector);
            } else {
                try normal_sels.append(allocator, scoped.selector);
            }
        }
        j += 1;
        part_start = j;
    }

    if (root_sels.items.len == 0 and normal_sels.items.len == 0) return;

    // Fast path: no stripping needed (or no root selectors) -> emit in original grouping
    if (!strip_root_box_props or root_sels.items.len == 0) {
        var first = true;
        for (root_sels.items) |s| {
            if (!first) try out.appendSlice(allocator, ", ");
            try out.appendSlice(allocator, s);
            first = false;
        }
        for (normal_sels.items) |s| {
            if (!first) try out.appendSlice(allocator, ", ");
            try out.appendSlice(allocator, s);
            first = false;
        }
        try out.appendSlice(allocator, " {");
        try out.appendSlice(allocator, raw_decls);
        try out.append(allocator, '}');
        return;
    }

    // Emit root-targeting selectors with root box/color properties stripped
    const filtered_decls = try stripRootBoxDeclarations(allocator, raw_decls);
    defer allocator.free(filtered_decls);
    if (std.mem.trim(u8, filtered_decls, " \t\r\n").len > 0) {
        for (root_sels.items, 0..) |s, idx| {
            if (idx > 0) try out.appendSlice(allocator, ", ");
            try out.appendSlice(allocator, s);
        }
        try out.appendSlice(allocator, " {");
        try out.appendSlice(allocator, filtered_decls);
        try out.append(allocator, '}');
    }

    // If the rule also had non-root selectors, emit them with full declarations
    if (normal_sels.items.len > 0) {
        if (std.mem.trim(u8, filtered_decls, " \t\r\n").len > 0) {
            try out.append(allocator, '\n');
        }
        for (normal_sels.items, 0..) |s, idx| {
            if (idx > 0) try out.appendSlice(allocator, ", ");
            try out.appendSlice(allocator, s);
        }
        try out.appendSlice(allocator, " {");
        try out.appendSlice(allocator, raw_decls);
        try out.append(allocator, '}');
    }
}

const ScopedSelector = struct {
    selector: []u8,
    targets_root: bool,
};

fn scopeSingleSelector(
    allocator: Allocator,
    sel: []const u8,
    scope_selector: []const u8,
) !ScopedSelector {
    // 1. Leading `[data-theme...]` attribute selector (lives on <html> or <body>)
    if (sel.len > 1 and sel[0] == '[' and text.startsWithIgnoreCase(sel[1..], "data-theme")) {
        const end_br = scanCssBracket(sel, 0);
        const prefix = sel[0..end_br];
        const rest = std.mem.trimStart(u8, sel[end_br..], " \t\r\n");
        return try scopeWithAncestorPrefix(allocator, prefix, rest, scope_selector);
    }

    // 2. Leading `html`
    if (startsWithKeyword(sel, "html")) {
        const after_html = sel[4..];
        if (after_html.len > 0 and isQualifierStart(after_html[0])) {
            const comp_end = scanCompoundEnd(sel, 0);
            const prefix = sel[0..comp_end];
            const rest = std.mem.trimStart(u8, sel[comp_end..], " \t\r\n");
            return try scopeWithAncestorPrefix(allocator, prefix, rest, scope_selector);
        }
        // Bare `html`: strip `html` and optional `>` / whitespace, then check for `body`
        const rest = stripOptionalChildCombinator(std.mem.trimStart(u8, after_html, " \t\r\n"));
        if (rest.len == 0) {
            return .{
                .selector = try allocator.dupe(u8, scope_selector),
                .targets_root = true,
            };
        }
        if (startsWithKeyword(rest, "body")) {
            return try scopeLeadingBody(allocator, rest, scope_selector);
        }
        return .{
            .selector = try std.fmt.allocPrint(allocator, "{s} {s}", .{ scope_selector, std.mem.trimStart(u8, after_html, " \t\r\n") }),
            .targets_root = false,
        };
    }

    // 3. Leading `body`
    if (startsWithKeyword(sel, "body")) {
        return try scopeLeadingBody(allocator, sel, scope_selector);
    }

    // 4. Leading `:root`
    if (startsWithKeyword(sel, ":root")) {
        const rest = std.mem.trimStart(u8, sel[5..], " \t\r\n");
        if (rest.len == 0) {
            return .{
                .selector = try allocator.dupe(u8, scope_selector),
                .targets_root = true,
            };
        }
        return .{
            .selector = try std.fmt.allocPrint(allocator, "{s} {s}", .{ scope_selector, rest }),
            .targets_root = false,
        };
    }

    // 5. Leading known <body> theme class (e.g. `.night .w1913`, `.night_mode .w1913`, `.td-theme-dark .foo`)
    const theme_classes = [_][]const u8{
        ".night_mode",
        ".night",
        ".td-theme-dark",
        ".td-theme-light",
        ".td-theme-sepia",
    };
    for (theme_classes) |tc| {
        if (startsWithKeyword(sel, tc)) {
            const comp_end = scanCompoundEnd(sel, 0);
            const prefix = sel[0..comp_end];
            const rest = std.mem.trimStart(u8, sel[comp_end..], " \t\r\n");
            return try scopeWithAncestorPrefix(allocator, prefix, rest, scope_selector);
        }
    }

    // 6. Standard selector -> prefix with `<scope_selector> `
    return .{
        .selector = try std.fmt.allocPrint(allocator, "{s} {s}", .{ scope_selector, sel }),
        .targets_root = false,
    };
}

fn scopeLeadingBody(
    allocator: Allocator,
    sel: []const u8,
    scope_selector: []const u8,
) !ScopedSelector {
    const after_body = sel[4..];
    if (after_body.len == 0) {
        return .{
            .selector = try allocator.dupe(u8, scope_selector),
            .targets_root = true,
        };
    }
    // `body.night ...`, `body.td-theme-dark ...`, `body[data-theme="dark"] ...`, `body#id ...`:
    // keep `body<qualifiers>` as an ancestor ahead of `scope_selector` so theme classes on <body> work.
    if (after_body[0] == '.' or after_body[0] == '[' or after_body[0] == '#') {
        const comp_end = scanCompoundEnd(sel, 0);
        const prefix = sel[0..comp_end];
        const rest = std.mem.trimStart(u8, sel[comp_end..], " \t\r\n");
        if (rest.len == 0) {
            return .{
                .selector = try std.fmt.allocPrint(allocator, "{s} {s}", .{ prefix, scope_selector }),
                .targets_root = true,
            };
        }
        return .{
            .selector = try std.fmt.allocPrint(allocator, "{s} {s} {s}", .{ prefix, scope_selector, rest }),
            .targets_root = false,
        };
    }
    // `body:hover`, `body::after`, `body:not(.x) p`
    if (after_body[0] == ':') {
        const comp_end = scanCompoundEnd(sel, 0);
        const pseudo = sel[4..comp_end];
        const rest = std.mem.trimStart(u8, sel[comp_end..], " \t\r\n");
        if (rest.len == 0) {
            return .{
                .selector = try std.fmt.allocPrint(allocator, "{s}{s}", .{ scope_selector, pseudo }),
                .targets_root = true,
            };
        }
        return .{
            .selector = try std.fmt.allocPrint(allocator, "{s}{s} {s}", .{ scope_selector, pseudo, rest }),
            .targets_root = false,
        };
    }
    // Bare `body` followed by whitespace or combinator (`body a`, `body > p`)
    const rest = std.mem.trimStart(u8, after_body, " \t\r\n");
    if (rest.len == 0) {
        return .{
            .selector = try allocator.dupe(u8, scope_selector),
            .targets_root = true,
        };
    }
    return .{
        .selector = try std.fmt.allocPrint(allocator, "{s} {s}", .{ scope_selector, rest }),
        .targets_root = false,
    };
}

fn scopeWithAncestorPrefix(
    allocator: Allocator,
    prefix: []const u8,
    rest_in: []const u8,
    scope_selector: []const u8,
) !ScopedSelector {
    if (rest_in.len == 0) {
        return .{
            .selector = try std.fmt.allocPrint(allocator, "{s} {s}", .{ prefix, scope_selector }),
            .targets_root = true,
        };
    }
    // If `rest` is `body` or `> body` (e.g. `html[data-theme="dark"] body` or `html[data-theme="dark"] body .foo`)
    const after_comb = stripOptionalChildCombinator(rest_in);
    if (startsWithKeyword(after_comb, "body")) {
        const body_scoped = try scopeLeadingBody(allocator, after_comb, scope_selector);
        defer allocator.free(body_scoped.selector);
        return .{
            .selector = try std.fmt.allocPrint(allocator, "{s} {s}", .{ prefix, body_scoped.selector }),
            .targets_root = body_scoped.targets_root,
        };
    }
    return .{
        .selector = try std.fmt.allocPrint(allocator, "{s} {s} {s}", .{ prefix, scope_selector, rest_in }),
        .targets_root = false,
    };
}

fn stripRootBoxDeclarations(allocator: Allocator, decls: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    var i: usize = 0;
    while (i < decls.len) {
        // Scan one declaration up to ';' (respecting comments, strings, parens)
        const decl_start = i;
        var paren_depth: usize = 0;
        while (i < decls.len) {
            const c = decls[i];
            if (c == '/' and i + 1 < decls.len and decls[i + 1] == '*') {
                i = skipCssComment(decls, i);
                continue;
            }
            if (c == '"' or c == '\'') {
                i = skipCssString(decls, i);
                continue;
            }
            if (c == '(') {
                paren_depth += 1;
                i += 1;
                continue;
            }
            if (c == ')' and paren_depth > 0) {
                paren_depth -= 1;
                i += 1;
                continue;
            }
            if (c == ';' and paren_depth == 0) {
                i += 1;
                break;
            }
            i += 1;
        }
        const decl = decls[decl_start..i];
        if (extractCssPropertyName(decl)) |prop| {
            if (isRootBoxProperty(prop)) continue;
        }
        try out.appendSlice(allocator, decl);
    }

    return try out.toOwnedSlice(allocator);
}

fn extractCssPropertyName(decl: []const u8) ?[]const u8 {
    var i: usize = 0;
    while (i < decl.len) {
        if (isHtmlSpace(decl[i])) {
            i += 1;
            continue;
        }
        if (decl[i] == '/' and i + 1 < decl.len and decl[i + 1] == '*') {
            i = skipCssComment(decl, i);
            continue;
        }
        break;
    }
    const name_start = i;
    while (i < decl.len and decl[i] != ':' and !isHtmlSpace(decl[i])) : (i += 1) {}
    const name_end = i;
    if (name_end == name_start) return null;
    while (i < decl.len) {
        if (isHtmlSpace(decl[i])) {
            i += 1;
            continue;
        }
        if (decl[i] == '/' and i + 1 < decl.len and decl[i + 1] == '*') {
            i = skipCssComment(decl, i);
            continue;
        }
        if (decl[i] == ':') return decl[name_start..name_end];
        return null;
    }
    return null;
}

fn isRootBoxProperty(prop: []const u8) bool {
    const blocked = [_][]const u8{
        "background",
        "background-color",
        "color",
        "margin",
        "margin-top",
        "margin-right",
        "margin-bottom",
        "margin-left",
        "padding",
        "padding-top",
        "padding-right",
        "padding-bottom",
        "padding-left",
    };
    for (blocked) |b| {
        if (std.ascii.eqlIgnoreCase(prop, b)) return true;
    }
    return false;
}

fn isNestedGroupingAtRule(name: []const u8) bool {
    const nested = [_][]const u8{
        "media",
        "supports",
        "container",
        "layer",
        "document",
        "-moz-document",
    };
    for (nested) |n| {
        if (std.ascii.eqlIgnoreCase(name, n)) return true;
    }
    return false;
}

fn trimCssSelector(raw: []const u8) []const u8 {
    var s = std.mem.trim(u8, raw, " \t\r\n");
    while (s.len >= 2 and s[0] == '/' and s[1] == '*') {
        const end = skipCssComment(s, 0);
        s = std.mem.trimStart(u8, s[end..], " \t\r\n");
    }
    while (s.len >= 2 and s[s.len - 2] == '*' and s[s.len - 1] == '/') {
        if (std.mem.lastIndexOf(u8, s[0 .. s.len - 2], "/*")) |open| {
            s = std.mem.trimEnd(u8, s[0..open], " \t\r\n");
        } else break;
    }
    return s;
}

fn startsWithKeyword(s: []const u8, kw: []const u8) bool {
    if (s.len < kw.len) return false;
    if (!std.ascii.eqlIgnoreCase(s[0..kw.len], kw)) return false;
    if (s.len == kw.len) return true;
    return !isCssIdentChar(s[kw.len]);
}

fn isCssIdentChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c >= 0x80;
}

fn isQualifierStart(c: u8) bool {
    return c == '.' or c == '#' or c == '[' or c == ':';
}

fn stripOptionalChildCombinator(s: []const u8) []const u8 {
    if (s.len > 0 and s[0] == '>') {
        return std.mem.trimStart(u8, s[1..], " \t\r\n");
    }
    return s;
}

fn scanCompoundEnd(s: []const u8, start: usize) usize {
    var i = start;
    while (i < s.len) {
        const c = s[i];
        if (isHtmlSpace(c) or c == '>' or c == '+' or c == '~' or c == ',') break;
        if (c == '[') {
            i = scanCssBracket(s, i);
            continue;
        }
        if (c == '(') {
            i = scanCssParen(s, i);
            continue;
        }
        i += 1;
    }
    return i;
}

fn scanCssBracket(s: []const u8, start: usize) usize {
    var i = start + 1;
    var depth: usize = 1;
    while (i < s.len and depth > 0) {
        const c = s[i];
        if (c == '"' or c == '\'') {
            i = skipCssString(s, i);
            continue;
        }
        if (c == '[') depth += 1 else if (c == ']') depth -= 1;
        i += 1;
    }
    return i;
}

fn scanCssParen(s: []const u8, start: usize) usize {
    var i = start + 1;
    var depth: usize = 1;
    while (i < s.len and depth > 0) {
        const c = s[i];
        if (c == '"' or c == '\'') {
            i = skipCssString(s, i);
            continue;
        }
        if (c == '(') depth += 1 else if (c == ')') depth -= 1;
        i += 1;
    }
    return i;
}

fn skipCssComment(s: []const u8, start: usize) usize {
    if (std.mem.indexOfPos(u8, s, start + 2, "*/")) |end| {
        return end + 2;
    }
    return s.len;
}

fn skipCssString(s: []const u8, start: usize) usize {
    const quote = s[start];
    var i = start + 1;
    while (i < s.len) : (i += 1) {
        if (s[i] == '\\' and i + 1 < s.len) {
            i += 1;
            continue;
        }
        if (s[i] == quote) return i + 1;
    }
    return s.len;
}

fn scanCssUntil(s: []const u8, start: usize, stop_chars: []const u8) usize {
    var i = start;
    var paren_depth: usize = 0;
    var bracket_depth: usize = 0;
    while (i < s.len) {
        const c = s[i];
        if (c == '/' and i + 1 < s.len and s[i + 1] == '*') {
            i = skipCssComment(s, i);
            continue;
        }
        if (c == '"' or c == '\'') {
            i = skipCssString(s, i);
            continue;
        }
        if (c == '(') {
            paren_depth += 1;
            i += 1;
            continue;
        }
        if (c == ')' and paren_depth > 0) {
            paren_depth -= 1;
            i += 1;
            continue;
        }
        if (c == '[') {
            bracket_depth += 1;
            i += 1;
            continue;
        }
        if (c == ']' and bracket_depth > 0) {
            bracket_depth -= 1;
            i += 1;
            continue;
        }
        if (paren_depth == 0 and bracket_depth == 0 and std.mem.indexOfScalar(u8, stop_chars, c) != null) {
            return i;
        }
        i += 1;
    }
    return s.len;
}

fn findMatchingBrace(s: []const u8, open_brace: usize) usize {
    var i = open_brace + 1;
    var depth: usize = 1;
    while (i < s.len) {
        const c = s[i];
        if (c == '/' and i + 1 < s.len and s[i + 1] == '*') {
            i = skipCssComment(s, i);
            continue;
        }
        if (c == '"' or c == '\'') {
            i = skipCssString(s, i);
            continue;
        }
        if (c == '{') {
            depth += 1;
        } else if (c == '}') {
            depth -= 1;
            if (depth == 0) return i;
        }
        i += 1;
    }
    return s.len;
}

/// Rewrite relative `url(...)` references inside dictionary CSS (e.g. `@font-face` fonts, background images)
/// to `url("thedict-res://<dict_id>/<path>")`.
fn rewriteCssUrls(allocator: Allocator, css: []const u8, dict_id: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, css.len + 64);

    var i: usize = 0;
    while (i < css.len) {
        if (i + 4 <= css.len and text.startsWithIgnoreCase(css[i..], "url(")) {
            const after_open = i + 4;
            var j = after_open;
            while (j < css.len and isHtmlSpace(css[j])) : (j += 1) {}
            var quote: u8 = 0;
            if (j < css.len and (css[j] == '"' or css[j] == '\'')) {
                quote = css[j];
                j += 1;
            }
            const val_start = j;
            while (j < css.len) : (j += 1) {
                if (quote != 0) {
                    if (css[j] == quote) break;
                } else {
                    if (css[j] == ')') break;
                }
            }
            const val_end = j;
            if (quote != 0 and j < css.len and css[j] == quote) j += 1;
            while (j < css.len and isHtmlSpace(css[j])) : (j += 1) {}

            if (j < css.len and css[j] == ')') {
                const raw_url = std.mem.trim(u8, css[val_start..val_end], " \t\r\n");
                if (raw_url.len > 0 and !isExternalOrSpecialUrl(raw_url)) {
                    try out.appendSlice(allocator, "url(\"");
                    try appendResourceUrl(allocator, &out, dict_id, raw_url);
                    try out.appendSlice(allocator, "\")");
                    i = j + 1;
                    continue;
                }
            }
        }
        try out.append(allocator, css[i]);
        i += 1;
    }

    return try out.toOwnedSlice(allocator);
}

fn isExternalOrSpecialUrl(url: []const u8) bool {
    if (url.len == 0) return true;
    if (url[0] == '#') return true;
    if (std.mem.startsWith(u8, url, "//")) return true;
    const schemes = [_][]const u8{
        "http://",
        "https://",
        "data:",
        "blob:",
        "about:",
        "javascript:",
        "mailto:",
        "tel:",
        "entry://",
        "thedict-res://",
    };
    for (schemes) |scheme| {
        if (text.startsWithIgnoreCase(url, scheme)) return true;
    }
    return false;
}

fn hasResourceExtension(url: []const u8) bool {
    // Strip query string / fragment before checking extension
    var path = url;
    if (std.mem.indexOfAny(u8, path, "?#")) |idx| path = path[0..idx];
    const exts = [_][]const u8{
        ".png",  ".jpg",  ".jpeg",  ".gif", ".bmp", ".webp", ".svg",
        ".mp3",  ".wav",  ".ogg",   ".m4a", ".aac", ".spx",  ".mp4",
        ".webm", ".woff", ".woff2", ".ttf", ".otf",
    };
    for (exts) |ext| {
        if (text.endsWithIgnoreCase(path, ext)) return true;
    }
    return false;
}

fn isTagStartChar(c: u8) bool {
    return std.ascii.isAlphabetic(c) or c == '/' or c == '!' or c == '?';
}

fn isHtmlSpace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\r' or c == '\n';
}

test "renderDocument strips external css link and injects inline css" {
    const gpa = std.testing.allocator;
    const html = try renderDocument(gpa, &.{.{
        .dict_id = "w1913",
        .dict_title = "Webster's 1913",
        .headword = "Abaft",
        .html = "<link rel=\"stylesheet\" href=\"webster1913.css\"/><div class=\"w1913\"><a href=\"bword://aft\">aft</a></div>",
        .css = ".w1913 .hw { font-size: 30px; }",
        .css_mode = .dict_with_theme,
    }}, .dark, 1.0);
    defer gpa.free(html);

    try std.testing.expect(std.mem.indexOf(u8, html, "data-theme=\"dark\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, ".w1913 .hw") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "<link") == null);
    try std.testing.expect(std.mem.indexOf(u8, html, "entry://aft") != null);
}

test "renderDocument rewrites relative image, audio, and font URLs to thedict-res://" {
    const gpa = std.testing.allocator;
    const body =
        \\<div class="entry">
        \\  <img src="images/diagram.png" alt="diagram">
        \\  <img src="\pics\sub\cat.jpg">
        \\  <img src="./local.svg">
        \\  <img src="data:image/png;base64,AAA=">
        \\  <img src="https://example.com/remote.png">
        \\  <audio controls src="audio/pron.mp3"></audio>
        \\  <a href="sound://audio/uk.wav">UK</a>
        \\  <a href="audio/us.ogg">US</a>
        \\  <a href="entry://stern">stern</a>
        \\  <a href="bword://aft">aft</a>
        \\  <a href="https://example.com">web</a>
        \\  <a href="#sense-2">sense 2</a>
        \\</div>
    ;
    const css =
        \\@font-face { font-family: 'DictFont'; src: url('fonts/dict.woff2') format('woff2'); }
        \\.icon { background-image: url(../icons/star.png); }
        \\.remote { background-image: url("https://cdn.example.com/bg.png"); }
        \\.inline { background-image: url(data:image/svg+xml;base64,BBB=); }
    ;

    const html = try renderDocument(gpa, &.{.{
        .dict_id = "oxford-en",
        .dict_title = "Oxford",
        .headword = "Cat",
        .html = body,
        .css = css,
        .css_mode = .dict_with_theme,
    }}, .light, 1.0);
    defer gpa.free(html);

    // Relative images & backslashes rewritten
    try std.testing.expect(std.mem.indexOf(u8, html, "src=\"thedict-res://oxford-en/images/diagram.png\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "src=\"thedict-res://oxford-en/pics/sub/cat.jpg\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "src=\"thedict-res://oxford-en/local.svg\"") != null);
    // Data & remote URLs preserved
    try std.testing.expect(std.mem.indexOf(u8, html, "src=\"data:image/png;base64,AAA=\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "src=\"https://example.com/remote.png\"") != null);
    // Audio src, sound://, and media href rewritten
    try std.testing.expect(std.mem.indexOf(u8, html, "src=\"thedict-res://oxford-en/audio/pron.mp3\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "href=\"thedict-res://oxford-en/audio/uk.wav\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "href=\"thedict-res://oxford-en/audio/us.ogg\"") != null);
    // Entry, bword->entry, external, and anchor links intact
    try std.testing.expect(std.mem.indexOf(u8, html, "href=\"entry://stern\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "href=\"entry://aft\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "href=\"https://example.com\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "href=\"#sense-2\"") != null);
    // CSS url(...) rewritten for fonts/images, preserved for https/data
    try std.testing.expect(std.mem.indexOf(u8, html, "url(\"thedict-res://oxford-en/fonts/dict.woff2\")") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "url(\"thedict-res://oxford-en/icons/star.png\")") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "url(\"https://cdn.example.com/bg.png\")") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "url(data:image/svg+xml;base64,BBB=)") != null);
}

test "cleanBodyHtml handles unescaped < with apostrophe before <img> and self-closing unquoted src" {
    const gpa = std.testing.allocator;

    const with_lt = try cleanBodyHtml(gpa, "<p>a < b; it's <img src=\"x.png\"></p>", "demo", false);
    defer gpa.free(with_lt);
    try std.testing.expectEqualStrings(
        "<p>a < b; it's <img src=\"thedict-res://demo/x.png\"></p>",
        with_lt,
    );

    const self_closing = try cleanBodyHtml(gpa, "<img src=diagram.png/><img src=images/chart.png/>", "demo", false);
    defer gpa.free(self_closing);
    try std.testing.expectEqualStrings(
        "<img src=thedict-res://demo/diagram.png/><img src=thedict-res://demo/images/chart.png/>",
        self_closing,
    );
}

test "renderDocument applies .td-editorial automatically when css is empty and skips when css is present" {
    const gpa = std.testing.allocator;

    // Case 1: has_css == false (css.len == 0, no inline <style>) -> .td-editorial + auto .td-hw
    const unstyled = try renderDocument(gpa, &.{.{
        .dict_id = "sd-plain",
        .dict_title = "Plain StarDict",
        .headword = "Abaft & Aft",
        .html = "<div class=\"sd-plain\">Toward the stern.</div>",
        .css = "",
        .css_mode = .dict_with_theme,
    }}, .light, 1.0);
    defer gpa.free(unstyled);

    try std.testing.expect(std.mem.indexOf(u8, unstyled, "<div class=\"td-body td-editorial\">") != null);
    try std.testing.expect(std.mem.indexOf(u8, unstyled, "<h1 class=\"td-hw\">Abaft &amp; Aft</h1>") != null);

    // Case 2: has_css == true -> keeps custom CSS, no .td-editorial, no synthetic .td-hw
    const styled = try renderDocument(gpa, &.{.{
        .dict_id = "custom",
        .dict_title = "Custom Dict",
        .headword = "Abaft",
        .html = "<div class=\"entry\">Toward the stern.</div>",
        .css = ".entry { font-family: Georgia; }",
        .css_mode = .dict_with_theme,
    }}, .light, 1.0);
    defer gpa.free(styled);

    try std.testing.expect(std.mem.indexOf(u8, styled, "<div class=\"td-body\">") != null);
    try std.testing.expect(std.mem.indexOf(u8, styled, "td-body td-editorial") == null);
    try std.testing.expect(std.mem.indexOf(u8, styled, "<h1 class=\"td-hw\">") == null);
    try std.testing.expect(std.mem.indexOf(u8, styled, "<style data-dict-css=\"custom\">") != null);

    // Case 3: css.len == 0 but inline <style> in HTML -> does not force .td-editorial
    const inline_styled = try renderDocument(gpa, &.{.{
        .dict_id = "inline",
        .dict_title = "Inline Styled",
        .headword = "Abaft",
        .html = "<style>.x{color:navy;}</style><div class=\"x\">Toward the stern.</div>",
        .css = "",
        .css_mode = .dict_with_theme,
    }}, .light, 1.0);
    defer gpa.free(inline_styled);

    try std.testing.expect(std.mem.indexOf(u8, inline_styled, "<div class=\"td-body\">") != null);
    try std.testing.expect(std.mem.indexOf(u8, inline_styled, "td-body td-editorial") == null);
}

test "renderDocument unified mode strips inline styles and preserves editorial hierarchy" {
    const gpa = std.testing.allocator;
    const html = try renderDocument(gpa, &.{.{
        .dict_id = "legacy",
        .dict_title = "Legacy MDict",
        .headword = "Serendipity",
        .html =
        \\<style>.def { color: red; }</style>
        \\<div class="hw" style="color: blue; font-family: Arial">Serendipity</div>
        \\<span class="pos" style="background: yellow">noun</span>
        \\<span class="ipa" bgcolor="#fff">/ˌsɛrənˈdɪpɪti/</span>
        \\<font color="green" face="Comic Sans" size="5">Finding good things by chance.</font>
        \\<a href="entry://luck" style="color: purple">luck</a>
        ,
        .css = ".hw { font-size: 99px; }",
        .css_mode = .unified,
    }}, .sepia, 1.15);
    defer gpa.free(html);

    // Uses editorial + unified classes, omits dictionary CSS
    try std.testing.expect(std.mem.indexOf(u8, html, "<div class=\"td-body td-editorial td-unified\">") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "data-dict-css=") == null);
    try std.testing.expect(std.mem.indexOf(u8, html, ".hw { font-size: 99px; }") == null);
    // Does not flatten everything with !important
    try std.testing.expect(std.mem.indexOf(u8, html, "color: inherit !important") == null);
    // Strips <style>, inline style, bgcolor, and <font> presentational attrs
    try std.testing.expect(std.mem.indexOf(u8, html, "color: red") == null);
    try std.testing.expect(std.mem.indexOf(u8, html, "color: blue") == null);
    try std.testing.expect(std.mem.indexOf(u8, html, "background: yellow") == null);
    try std.testing.expect(std.mem.indexOf(u8, html, "bgcolor=") == null);
    try std.testing.expect(std.mem.indexOf(u8, html, "Comic Sans") == null);
    try std.testing.expect(std.mem.indexOf(u8, html, "color: purple") == null);
    // Preserves semantic structure and entry:// link
    try std.testing.expect(std.mem.indexOf(u8, html, "<div class=\"hw\">Serendipity</div>") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "<span class=\"pos\">noun</span>") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "<a href=\"entry://luck\">luck</a>") != null);
    // Body already has class="hw" -> no duplicate .td-hw
    try std.testing.expect(std.mem.indexOf(u8, html, "<h1 class=\"td-hw\">") == null);
}

test "renderDocument dict_raw mode uses .td-raw and avoids editorial or app overrides" {
    const gpa = std.testing.allocator;
    const html = try renderDocument(gpa, &.{.{
        .dict_id = "rawdict",
        .dict_title = "Raw Dict",
        .headword = "Raw",
        .html = "<div class=\"w1913\"><p>Body</p></div>",
        .css = ".w1913 { padding: 24px; }",
        .css_mode = .dict_raw,
    }}, .light, 1.0);
    defer gpa.free(html);

    try std.testing.expect(std.mem.indexOf(u8, html, "<div class=\"td-body td-raw\">") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "td-editorial") != null); // defined in stylesheet
    try std.testing.expect(std.mem.indexOf(u8, html, "td-body td-editorial") == null); // NOT applied to body
    try std.testing.expect(std.mem.indexOf(u8, html, "<h1 class=\"td-hw\">") == null);
    try std.testing.expect(std.mem.indexOf(u8, html, "<style data-dict-css=\"rawdict\">") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, ".td-body:not(.td-raw) .w1913") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, ".td-body:not(.td-raw) a") != null);
}

test "renderDocument emits theme tokens for light, dark, and sepia" {
    const gpa = std.testing.allocator;
    const sec = RenderSection{
        .dict_id = "dsl-uk",
        .dict_title = "DSL",
        .headword = "cat",
        .html = "<div class=\"dsl-entry\"><div class=\"dsl-m dsl-m1\"><span class=\"dsl-t\">[kæt]</span> кіт</div></div>",
        .css = "",
        .css_mode = .dict_with_theme,
    };

    const light = try renderDocument(gpa, &.{sec}, .light, 1.0);
    defer gpa.free(light);
    try std.testing.expect(std.mem.indexOf(u8, light, "data-theme=\"light\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, light, "color-scheme: light;") != null);
    try std.testing.expect(std.mem.indexOf(u8, light, "--td-bg: #FFFFFF;") != null);
    try std.testing.expect(std.mem.indexOf(u8, light, "--td-accent: #8E3A1E;") != null);
    try std.testing.expect(std.mem.indexOf(u8, light, "<h1 class=\"td-hw\">cat</h1>") != null);

    const dark = try renderDocument(gpa, &.{sec}, .dark, 1.25);
    defer gpa.free(dark);
    try std.testing.expect(std.mem.indexOf(u8, dark, "data-theme=\"dark\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, dark, "color-scheme: dark;") != null);
    try std.testing.expect(std.mem.indexOf(u8, dark, "class=\"night night_mode\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, dark, "--td-bg: #141413;") != null);
    try std.testing.expect(std.mem.indexOf(u8, dark, "--td-accent: #E2AC67;") != null);
    try std.testing.expect(std.mem.indexOf(u8, dark, "--td-scale: 1.25;") != null);

    const sepia = try renderDocument(gpa, &.{sec}, .sepia, 0.9);
    defer gpa.free(sepia);
    try std.testing.expect(std.mem.indexOf(u8, sepia, "data-theme=\"sepia\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, sepia, "color-scheme: light;") != null);
    try std.testing.expect(std.mem.indexOf(u8, sepia, "--td-bg: #F6F2E9;") != null);
    try std.testing.expect(std.mem.indexOf(u8, sepia, "--td-quote-border: #CFC6B4;") != null);
}

test "renderDocument skips duplicate .td-hw when body already contains heading or headword class" {
    const gpa = std.testing.allocator;

    const xdxf = try renderDocument(gpa, &.{.{
        .dict_id = "sd-x",
        .dict_title = "XDXF",
        .headword = "Abaft",
        .html = "<div class=\"sd-xdxf\"><div class=\"sd-hw\">Abaft</div><span class=\"def\">Stern</span></div>",
        .css = "",
        .css_mode = .dict_with_theme,
    }}, .light, 1.0);
    defer gpa.free(xdxf);
    try std.testing.expect(std.mem.indexOf(u8, xdxf, "<h1 class=\"td-hw\">") == null);

    const h2_entry = try renderDocument(gpa, &.{.{
        .dict_id = "slob-plain",
        .dict_title = "Slob",
        .headword = "Anchor",
        .html = "<h2>Anchor</h2><p>A heavy device.</p>",
        .css = "",
        .css_mode = .dict_with_theme,
    }}, .light, 1.0);
    defer gpa.free(h2_entry);
    try std.testing.expect(std.mem.indexOf(u8, h2_entry, "<h1 class=\"td-hw\">") == null);
}

test "renderDocument single dictionary uses non-collapsible section and groups homographs" {
    const gpa = std.testing.allocator;

    // 1 dict, 1 entry -> plain <section>, no <details>, no count badge, no .td-entry wrapper
    const single = try renderDocument(gpa, &.{.{
        .dict_id = "w1913",
        .dict_title = "Webster's 1913",
        .headword = "Abaft",
        .html = "<p>Toward the stern.</p>",
        .css = "",
        .css_mode = .dict_with_theme,
    }}, .light, 1.0);
    defer gpa.free(single);

    try std.testing.expect(std.mem.indexOf(u8, single, "<section id=\"td-dict-w1913\" class=\"td-dict-section\" data-dict-id=\"w1913\" data-entry-count=\"1\">") != null);
    try std.testing.expect(std.mem.indexOf(u8, single, "<details") == null);
    try std.testing.expect(std.mem.indexOf(u8, single, "<summary") == null);
    try std.testing.expect(std.mem.indexOf(u8, single, "<span class=\"td-dict-count\">") == null);
    try std.testing.expect(std.mem.indexOf(u8, single, "<div class=\"td-entry\">") == null);
    try std.testing.expect(std.mem.indexOf(u8, single, "<script") == null);

    // 1 dict, 2 homographs -> grouped into 1 non-collapsible <section data-entry-count="2"> with 2 .td-entry blocks
    const homographs = try renderDocument(gpa, &.{
        .{
            .dict_id = "w1913",
            .dict_title = "Webster's 1913",
            .headword = "lead",
            .html = "<p>To guide.</p>",
            .css = "",
            .css_mode = .dict_with_theme,
        },
        .{
            .dict_id = "w1913",
            .dict_title = "Webster's 1913",
            .headword = "lead",
            .html = "<p>A heavy metal.</p>",
            .css = "",
            .css_mode = .dict_with_theme,
        },
    }, .light, 1.0);
    defer gpa.free(homographs);

    try std.testing.expect(std.mem.indexOf(u8, homographs, "<section id=\"td-dict-w1913\" class=\"td-dict-section\" data-dict-id=\"w1913\" data-entry-count=\"2\">") != null);
    try std.testing.expect(std.mem.indexOf(u8, homographs, "<details") == null);
    try std.testing.expect(std.mem.indexOf(u8, homographs, "<span class=\"td-dict-count\">2</span>") != null);
    // Anchor ID appears only once
    const first_id = std.mem.indexOf(u8, homographs, "id=\"td-dict-w1913\"").?;
    try std.testing.expect(std.mem.indexOfPos(u8, homographs, first_id + 1, "id=\"td-dict-w1913\"") == null);
    // Both homographs wrapped in .td-entry
    const first_entry = std.mem.indexOf(u8, homographs, "<div class=\"td-entry\">").?;
    try std.testing.expect(std.mem.indexOfPos(u8, homographs, first_entry + 1, "<div class=\"td-entry\">") != null);
}

test "renderDocument multi-dictionary emits collapsible details cards with unique anchors" {
    const gpa = std.testing.allocator;

    const html = try renderDocument(gpa, &.{
        .{
            .dict_id = "w1913",
            .dict_title = "Webster's 1913",
            .headword = "lead",
            .html = "<p>To guide.</p>",
            .css = ".w { color: red; }",
            .css_mode = .dict_with_theme,
        },
        .{
            .dict_id = "w1913",
            .dict_title = "Webster's 1913",
            .headword = "lead",
            .html = "<p>A heavy metal.</p>",
            .css = ".w { color: red; }",
            .css_mode = .dict_with_theme,
        },
        .{
            .dict_id = "oxford",
            .dict_title = "Oxford English",
            .headword = "lead",
            .html = "<p>Be in charge of.</p>",
            .css = "",
            .css_mode = .dict_with_theme,
        },
    }, .dark, 1.0);
    defer gpa.free(html);

    // Collapsible <details open> for both unique dicts
    try std.testing.expect(std.mem.indexOf(u8, html, "<details open id=\"td-dict-w1913\" class=\"td-dict-section\" data-dict-id=\"w1913\" data-entry-count=\"2\">") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "<details open id=\"td-dict-oxford\" class=\"td-dict-section\" data-dict-id=\"oxford\" data-entry-count=\"1\">") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "<section") == null);
    try std.testing.expect(std.mem.indexOf(u8, html, "<summary class=\"td-dict-header\"><span class=\"td-dict-badge\">Webster&#39;s 1913</span><span class=\"td-dict-count\">2</span><span class=\"td-dict-chevron\" aria-hidden=\"true\"></span></summary>") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "<summary class=\"td-dict-header\"><span class=\"td-dict-badge\">Oxford English</span><span class=\"td-dict-chevron\" aria-hidden=\"true\"></span></summary>") != null);
    // Stylesheet for w1913 emitted only once
    const first_css = std.mem.indexOf(u8, html, "data-dict-css=\"w1913\"").?;
    try std.testing.expect(std.mem.indexOfPos(u8, html, first_css + 1, "data-dict-css=\"w1913\"") == null);
    // Zero JS in render.zig output
    try std.testing.expect(std.mem.indexOf(u8, html, "<script") == null);
}

test "renderDocument emits isolated pronunciation bar with IPA pill, respelling, and audio attr" {
    const gpa = std.testing.allocator;

    const html = try renderDocument(gpa, &.{.{
        .dict_id = "en-dict",
        .dict_title = "English Dict",
        .headword = "serendipity",
        .html = "<div class=\"dsl-entry\"><span class=\"dsl-t\">[ˌsɛr.ənˈdɪp.ɪ.ti]</span> <a href=\"sound://audio/serendipity.mp3\">play</a></div>",
        .css = "",
        .css_mode = .dict_with_theme,
        .index_language = "English",
    }}, .light, 1.0);
    defer gpa.free(html);

    try std.testing.expect(std.mem.indexOf(u8, html, "class=\"td-pron-bar\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "data-lang=\"en\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "data-audio=\"thedict-res://en-dict/audio/serendipity.mp3\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "data-has-audio=\"true\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "<span class=\"td-pron-ipa\">[ˌsɛr.ənˈdɪp.ɪ.ti]</span>") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "<span class=\"td-pron-respell\">sehr-uhn-DIP-ih-tee</span>") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "<span class=\"td-pron-stress\">DIP</span>") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "<script") == null);
}

test "scopeDictionaryCss scopes body, element, @media, @font-face, @keyframes, and theme ancestors" {
    const gpa = std.testing.allocator;
    const scope = "#td-dict-freedict .td-body";

    const css =
        \\@charset "UTF-8";
        \\@import url("extra.css");
        \\/* FreeDict default + night rules */
        \\@font-face { font-family: 'DictFont'; src: url("fonts/a.woff2"); }
        \\@keyframes fadeIn { from { opacity: 0; } 50% { opacity: 0.5; } to { opacity: 1; } }
        \\@-webkit-keyframes pulse { 0% { opacity: 0; } 100% { opacity: 1; } }
        \\body {
        \\  background-color: white;
        \\  color: black;
        \\  margin: 1rem;
        \\  padding: 0;
        \\  font-family: sans-serif;
        \\}
        \\html, body { background: #000; line-height: 1.5; }
        \\:root { --dict-accent: maroon; background: red; }
        \\body a { color: #002bb8; }
        \\body > p { margin-bottom: 0.5em; }
        \\body.night .w1913, .night_mode .w1913, [data-theme="dark"] .w1913 { --fg: #ECE6DB; }
        \\body.td-theme-dark .entry { color: #eee; }
        \\.pron, a:visited { color: maroon; }
        \\tbody tr { border-bottom: 1px solid #ccc; }
        \\@media (prefers-color-scheme: dark) {
        \\  .w1913 { --bg: #1A1917; --fg: #ECE6DB; }
        \\  body { background: black; font-weight: 400; }
        \\}
        \\@supports (display: grid) {
        \\  .grid { display: grid; }
        \\}
    ;

    // 1. dict_with_theme mode (strip_root_box_props = true)
    const themed = try scopeDictionaryCss(gpa, css, scope, true);
    defer gpa.free(themed);

    // @charset, @import, @font-face, @keyframes untouched
    try std.testing.expect(std.mem.indexOf(u8, themed, "@charset \"UTF-8\";") != null);
    try std.testing.expect(std.mem.indexOf(u8, themed, "@import url(\"extra.css\");") != null);
    try std.testing.expect(std.mem.indexOf(u8, themed, "@font-face { font-family: 'DictFont'; src: url(\"fonts/a.woff2\"); }") != null);
    try std.testing.expect(std.mem.indexOf(u8, themed, "@keyframes fadeIn { from { opacity: 0; } 50% { opacity: 0.5; } to { opacity: 1; } }") != null);
    try std.testing.expect(std.mem.indexOf(u8, themed, "@-webkit-keyframes pulse { 0% { opacity: 0; } 100% { opacity: 1; } }") != null);

    // body/html/:root rewritten to scope and root box/color properties stripped (keeping font-family, line-height, --vars)
    try std.testing.expect(std.mem.indexOf(u8, themed, "#td-dict-freedict .td-body {") != null);
    try std.testing.expect(std.mem.indexOf(u8, themed, "font-family: sans-serif;") != null);
    try std.testing.expect(std.mem.indexOf(u8, themed, "line-height: 1.5;") != null);
    try std.testing.expect(std.mem.indexOf(u8, themed, "--dict-accent: maroon;") != null);
    try std.testing.expect(std.mem.indexOf(u8, themed, "background-color: white") == null);
    try std.testing.expect(std.mem.indexOf(u8, themed, "color: black") == null);
    try std.testing.expect(std.mem.indexOf(u8, themed, "margin: 1rem") == null);
    try std.testing.expect(std.mem.indexOf(u8, themed, "background: #000") == null);
    try std.testing.expect(std.mem.indexOf(u8, themed, "background: red") == null);

    // Descendant selectors from body, element selectors, and tbody (not matching body!)
    try std.testing.expect(std.mem.indexOf(u8, themed, "#td-dict-freedict .td-body a { color: #002bb8; }") != null);
    try std.testing.expect(std.mem.indexOf(u8, themed, "#td-dict-freedict .td-body > p { margin-bottom: 0.5em; }") != null);
    try std.testing.expect(std.mem.indexOf(u8, themed, "#td-dict-freedict .td-body .pron, #td-dict-freedict .td-body a:visited { color: maroon; }") != null);
    try std.testing.expect(std.mem.indexOf(u8, themed, "#td-dict-freedict .td-body tbody tr { border-bottom: 1px solid #ccc; }") != null);

    // Theme ancestor selectors preserved ahead of scope selector
    try std.testing.expect(std.mem.indexOf(u8, themed, "body.night #td-dict-freedict .td-body .w1913, .night_mode #td-dict-freedict .td-body .w1913, [data-theme=\"dark\"] #td-dict-freedict .td-body .w1913 { --fg: #ECE6DB; }") != null);
    try std.testing.expect(std.mem.indexOf(u8, themed, "body.td-theme-dark #td-dict-freedict .td-body .entry { color: #eee; }") != null);

    // Nested @media and @supports recursively scoped
    try std.testing.expect(std.mem.indexOf(u8, themed, "#td-dict-freedict .td-body .w1913 { --bg: #1A1917; --fg: #ECE6DB; }") != null);
    try std.testing.expect(std.mem.indexOf(u8, themed, "font-weight: 400;") != null);
    try std.testing.expect(std.mem.indexOf(u8, themed, "background: black") == null);
    try std.testing.expect(std.mem.indexOf(u8, themed, "#td-dict-freedict .td-body .grid { display: grid; }") != null);

    // 2. dict_raw mode (strip_root_box_props = false): still scoped, but keeps background/color/margin
    const raw = try scopeDictionaryCss(gpa, "body { background-color: black; color: #ddd; margin: 1rem; }\na { color: gold; }", scope, false);
    defer gpa.free(raw);
    try std.testing.expect(std.mem.indexOf(u8, raw, "#td-dict-freedict .td-body { background-color: black; color: #ddd; margin: 1rem; }") != null);
    try std.testing.expect(std.mem.indexOf(u8, raw, "#td-dict-freedict .td-body a { color: gold; }") != null);
}

test "renderDocument isolates multi-dictionary CSS in dict_with_theme and dict_raw modes" {
    const gpa = std.testing.allocator;

    const html = try renderDocument(gpa, &.{
        .{
            .dict_id = "webster1913",
            .dict_title = "Webster's 1913",
            .headword = "book",
            .html = "<div class=\"w1913\"><p>A collection of sheets.</p></div>",
            .css = ".w1913 { --fg: #201D18; } body.night .w1913 { --fg: #ECE6DB; }",
            .css_mode = .dict_with_theme,
        },
        .{
            .dict_id = "freedict-eng-fra",
            .dict_title = "FreeDict English - French",
            .headword = "book",
            .html = "<div class=\"entry\"><span class=\"orth\">book</span> <span class=\"pron\">bʊk</span></div>",
            .css = "body { background-color: black; color: #a0a0a0; margin: 1rem; }\n.pron { color: maroon; }",
            .css_mode = .dict_with_theme,
        },
        .{
            .dict_id = "raw-slob",
            .dict_title = "Raw Slob",
            .headword = "book",
            .html = "<div class=\"entry\">livre</div>",
            .css = "body { background-color: #112233; color: #ffffff; }",
            .css_mode = .dict_raw,
        },
    }, .light, 1.0);
    defer gpa.free(html);

    // Each dictionary's CSS is strictly scoped to its own #td-dict-<id> .td-body
    try std.testing.expect(std.mem.indexOf(u8, html, "#td-dict-webster1913 .td-body .w1913 { --fg: #201D18; }") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "body.night #td-dict-webster1913 .td-body .w1913 { --fg: #ECE6DB; }") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "#td-dict-freedict-eng-fra .td-body .pron { color: maroon; }") != null);
    // FreeDict's body { background-color: black; ... } stripped in dict_with_theme -> cannot leak onto page body!
    try std.testing.expect(std.mem.indexOf(u8, html, "background-color: black") == null);
    // Raw Slob keeps its background-color, scoped strictly to #td-dict-raw-slob .td-body
    try std.testing.expect(std.mem.indexOf(u8, html, "#td-dict-raw-slob .td-body { background-color: #112233; color: #ffffff; }") != null);
}
