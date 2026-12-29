const std = @import("std");
const Allocator = std.mem.Allocator;
const text = @import("text.zig");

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
};

/// Render one or more dictionary articles into a single self-contained HTML5 document
/// ready for `WKWebView`, Android `WebView`, or desktop browser preview.
pub fn renderDocument(
    allocator: Allocator,
    sections: []const RenderSection,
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
        \\  --td-fg-muted: {s};
        \\  --td-accent: {s};
        \\  --td-border: {s};
        \\  --td-serif: 'Iowan Old Style', 'Source Serif 4', Charter, Georgia, 'Times New Roman', serif;
        \\  --td-sans: -apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Segoe UI', Roboto, sans-serif;
        \\}}
        \\* {{ box-sizing: border-box; }}
        \\html, body {{
        \\  margin: 0;
        \\  padding: 0;
        \\  background: var(--td-bg);
        \\  color: var(--td-fg);
        \\  font-family: var(--td-serif);
        \\  font-size: calc(16px * var(--td-scale));
        \\  line-height: 1.58;
        \\  -webkit-text-size-adjust: 100%;
        \\  word-wrap: break-word;
        \\  overflow-wrap: break-word;
        \\}}
        \\.td-root {{
        \\  max-width: 760px;
        \\  margin: 0 auto;
        \\  padding: 12px 16px 40px;
        \\}}
        \\.td-dict-section {{
        \\  margin-bottom: 24px;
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
        \\/* Clean defaults for unstyled / unified dictionaries */
        \\.td-body a {{ color: var(--td-accent); text-decoration: none; }}
        \\.td-body a:hover {{ text-decoration: underline; }}
        \\.td-body h1, .td-body h2, .td-body h3 {{ color: var(--td-fg); margin: 0.4em 0; }}
        \\.td-body p {{ margin: 0.45em 0; }}
        \\.td-body ul, .td-body ol {{ padding-left: 1.4em; margin: 0.5em 0; }}
        \\.td-body table {{ border-collapse: collapse; max-width: 100%; }}
        \\.td-body td, .td-body th {{ border: 1px solid var(--td-border); padding: 4px 8px; }}
        \\.td-body img {{ max-width: 100%; height: auto; }}
        \\.td-unified {{
        \\  font-family: var(--td-serif) !important;
        \\  color: var(--td-fg) !important;
        \\}}
        \\.td-unified * {{
        \\  background-color: transparent !important;
        \\  color: inherit !important;
        \\}}
        \\.td-unified a {{ color: var(--td-accent) !important; }}
        \\/* Let dictionary containers sit flush inside app shell */
        \\.td-body .w1913 {{
        \\  padding: 0 !important;
        \\  border-radius: 0 !important;
        \\  background-color: transparent !important;
        \\  font-size: calc(16px * var(--td-scale)) !important;
        \\}}
        \\/* Clean defaults for StarDict plain/XDXF/Pango entries */
        \\.td-body .sd-hw {{ font-size: 1.25em; font-weight: 700; margin-bottom: 0.25em; }}
        \\.td-body .sd-phonetic {{ color: var(--td-fg-muted); font-family: var(--td-sans); margin-bottom: 0.35em; }}
        \\.td-body .sd-ex {{ color: var(--td-fg-muted); font-style: italic; margin: 0.25em 0 0.25em 1em; }}
        \\.td-body .sd-co {{ color: var(--td-fg-muted); font-size: 0.92em; }}
        \\.td-body .sd-abr {{ color: var(--td-fg-muted); font-style: italic; }}
        \\/* Clean defaults for ABBYY Lingvo DSL entries */
        \\.td-body .dsl-m {{ margin: 0.15em 0; }}
        \\.td-body .dsl-m0 {{ margin-left: 0; }}
        \\.td-body .dsl-m1 {{ margin-left: 0; }}
        \\.td-body .dsl-m2 {{ margin-left: 1.1em; }}
        \\.td-body .dsl-m3 {{ margin-left: 2.2em; }}
        \\.td-body .dsl-m4 {{ margin-left: 3.3em; }}
        \\.td-body .dsl-m5 {{ margin-left: 4.4em; }}
        \\.td-body .dsl-m6 {{ margin-left: 5.5em; }}
        \\.td-body .dsl-m7 {{ margin-left: 6.6em; }}
        \\.td-body .dsl-m8 {{ margin-left: 7.7em; }}
        \\.td-body .dsl-m9 {{ margin-left: 8.8em; }}
        \\.td-body .dsl-t {{ color: var(--td-fg-muted); font-family: var(--td-sans); }}
        \\.td-body .dsl-p {{ color: var(--td-fg-muted); font-style: italic; font-size: 0.92em; text-decoration: none; }}
        \\.td-body .dsl-ex {{ color: var(--td-fg-muted); font-style: italic; }}
        \\.td-body .dsl-com {{ color: var(--td-fg-muted); font-size: 0.94em; }}
        \\.td-body .dsl-c {{ color: var(--td-accent); }}
        \\.td-body .dsl-stress {{ text-decoration: underline dotted; }}
        \\.td-body .dsl-subentry {{ font-weight: 700; margin-top: 0.6em; }}
        \\.td-body .dsl-sound {{ text-decoration: none; margin: 0 0.2em; }}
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
            .light => "#E5E2DA",
            .dark => "#2E2C28",
            .sepia => "#E2DBCC",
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
        try w.writeAll(rewritten_css);
        try w.writeAll("\n</style>\n");
    }

    try w.print("</head>\n<body class=\"{s}\" data-theme=\"{s}\">\n<main class=\"td-root\">\n", .{
        body_class,
        theme.attrName(),
    });

    if (sections.len == 0) {
        try w.writeAll("<p class=\"td-empty\" style=\"color:var(--td-fg-muted);font-family:var(--td-sans);\">No matching entries.</p>");
    } else {
        for (sections) |sec| {
            try w.writeAll("<section class=\"td-dict-section\" data-dict-id=\"");
            try text.writeHtmlEscaped(w, sec.dict_id);
            try w.writeAll("\">\n");

            if (sections.len > 1 or sec.dict_title.len > 0) {
                try w.writeAll("<div class=\"td-dict-header\"><span class=\"td-dict-badge\">");
                try text.writeHtmlEscaped(w, sec.dict_title);
                try w.writeAll("</span></div>\n");
            }

            const cls = if (sec.css_mode == .unified) "td-body td-unified" else "td-body";
            try w.print("<div class=\"{s}\">\n", .{cls});

            const cleaned = try cleanBodyHtml(allocator, sec.html, sec.dict_id, sec.css_mode == .unified);
            defer allocator.free(cleaned);
            try w.writeAll(cleaned);

            try w.writeAll("\n</div>\n</section>\n");
        }
    }

    try w.writeAll("</main>\n</body>\n</html>\n");
    return try out.toOwnedSlice();
}

/// Remove `<link rel="stylesheet" ...>` tags (whose CSS is already inlined by the engine),
/// normalize `bword://` links to `entry://`, and rewrite relative resource references
/// (images, audio, fonts, `sound://`, `file://`) to `thedict-res://<dict_id>/<path>`.
fn cleanBodyHtml(
    allocator: Allocator,
    html: []const u8,
    dict_id: []const u8,
    strip_inline_style_tags: bool,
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
                if (strip_inline_style_tags and text.startsWithIgnoreCase(tag, "style")) {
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
                try rewriteTagAttributes(allocator, &out, tag, dict_id);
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
) !void {
    // Copy tag name first
    var i: usize = 0;
    while (i < tag.len and !isHtmlSpace(tag[i]) and tag[i] != '/') : (i += 1) {}
    try out.appendSlice(allocator, tag[0..i]);

    while (i < tag.len) {
        // Copy leading whitespace or trailing '/'
        const ws_start = i;
        while (i < tag.len and (isHtmlSpace(tag[i]) or tag[i] == '/')) : (i += 1) {}
        try out.appendSlice(allocator, tag[ws_start..i]);
        if (i >= tag.len) break;

        // Read attribute name
        const name_start = i;
        while (i < tag.len and !isHtmlSpace(tag[i]) and tag[i] != '=' and tag[i] != '/') : (i += 1) {}
        const attr_name = tag[name_start..i];
        try out.appendSlice(allocator, attr_name);

        // Skip whitespace before '='
        const eq_ws_start = i;
        while (i < tag.len and isHtmlSpace(tag[i])) : (i += 1) {}
        if (i >= tag.len or tag[i] != '=') {
            try out.appendSlice(allocator, tag[eq_ws_start..i]);
            continue;
        }
        // Copy whitespace + '='
        i += 1;
        while (i < tag.len and isHtmlSpace(tag[i])) : (i += 1) {}
        try out.appendSlice(allocator, tag[eq_ws_start..i]);
        if (i >= tag.len) break;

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
        ".png",   ".jpg",  ".jpeg", ".gif",  ".bmp", ".webp", ".svg",
        ".mp3",   ".wav",  ".ogg",  ".m4a",  ".aac", ".spx",
        ".mp4",   ".webm", ".woff", ".woff2", ".ttf", ".otf",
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
