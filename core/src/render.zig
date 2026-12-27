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
        try w.writeAll(sec.css);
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

            const cleaned = try cleanBodyHtml(allocator, sec.html, sec.css_mode == .unified);
            defer allocator.free(cleaned);
            try w.writeAll(cleaned);

            try w.writeAll("\n</div>\n</section>\n");
        }
    }

    try w.writeAll("</main>\n</body>\n</html>\n");
    return try out.toOwnedSlice();
}

/// Remove `<link rel="stylesheet" ...>` tags (whose CSS is already inlined by the engine)
/// and normalize `bword://` links to `entry://` so all platforms handle one scheme.
fn cleanBodyHtml(allocator: Allocator, html: []const u8, strip_inline_style_tags: bool) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, html.len);

    var i: usize = 0;
    while (i < html.len) {
        if (html[i] == '<') {
            if (std.mem.indexOfScalarPos(u8, html, i + 1, '>')) |gt| {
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
            }
        }
        // Normalize bword:// -> entry://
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
