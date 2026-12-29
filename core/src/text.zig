const std = @import("std");
const Allocator = std.mem.Allocator;

/// Normalize a headword/query for case-insensitive, diacritic-folded prefix lookup.
/// Handles ASCII, Latin-1/Latin-Extended diacritics, and Cyrillic upper->lower folding.
pub fn normalizeKey(allocator: Allocator, input: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, input.len);

    var prev_space = true;
    var i: usize = 0;
    while (i < input.len) {
        const cp_len = std.unicode.utf8ByteSequenceLength(input[i]) catch {
            i += 1;
            continue;
        };
        if (i + cp_len > input.len) break;
        const cp = std.unicode.utf8Decode(input[i .. i + cp_len]) catch {
            i += 1;
            continue;
        };
        i += cp_len;

        // Skip combining diacritical marks (U+0300..U+036F)
        if (cp >= 0x0300 and cp <= 0x036F) continue;

        if (cp == ' ' or cp == '\t' or cp == '\r' or cp == '\n' or cp == 0x00A0) {
            if (!prev_space) {
                try out.append(allocator, ' ');
                prev_space = true;
            }
            continue;
        }
        prev_space = false;

        const folded = foldCodepoint(cp);
        var buf: [4]u8 = undefined;
        const enc_len = std.unicode.utf8Encode(folded, &buf) catch continue;
        try out.appendSlice(allocator, buf[0..enc_len]);
    }

    // Trim trailing space
    while (out.items.len > 0 and out.items[out.items.len - 1] == ' ') {
        _ = out.pop();
    }

    return try out.toOwnedSlice(allocator);
}

fn foldCodepoint(cp: u21) u21 {
    if (cp >= 'A' and cp <= 'Z') return cp + 32;
    // Cyrillic uppercase А-Я (U+0410..U+042F) -> а-я
    if (cp >= 0x0410 and cp <= 0x042F) return cp + 0x20;
    // Cyrillic extensions (Ё, Є, І, Ї, Ґ)
    return switch (cp) {
        0x0401 => 0x0451, // Ё -> ё
        0x0404 => 0x0454, // Є -> є
        0x0406 => 0x0456, // І -> і
        0x0407 => 0x0457, // Ї -> ї
        0x0490 => 0x0491, // Ґ -> ґ
        // Typographic & Ukrainian apostrophes -> ASCII apostrophe
        0x2018, 0x2019, 0x02BC, 0x02BB => '\'',
        // Common Latin-1 & Latin-Extended-A accented letters -> base ASCII
        0x00C0...0x00C5, 0x00E0...0x00E5, 0x0100...0x0105 => 'a',
        0x00C7, 0x00E7, 0x0106...0x010D => 'c',
        0x010E...0x0111 => 'd',
        0x00C8...0x00CB, 0x00E8...0x00EB, 0x0112...0x011B => 'e',
        0x011C...0x0123 => 'g',
        0x0124...0x0127 => 'h',
        0x00CC...0x00CF, 0x00EC...0x00EF, 0x0128...0x0131 => 'i',
        0x0134...0x0135 => 'j',
        0x0136...0x0137 => 'k',
        0x0139...0x0142 => 'l',
        0x00D1, 0x00F1, 0x0143...0x0148 => 'n',
        0x00D2...0x00D6, 0x00D8, 0x00F2...0x00F6, 0x00F8, 0x014C...0x0151 => 'o',
        0x0154...0x0159 => 'r',
        0x015A...0x0161 => 's',
        0x0162...0x0167 => 't',
        0x00D9...0x00DC, 0x00F9...0x00FC, 0x0168...0x0173 => 'u',
        0x0174...0x0175 => 'w',
        0x00DD, 0x00FD, 0x00FF, 0x0176...0x0178 => 'y',
        0x0179...0x017E => 'z',
        else => cp,
    };
}

/// Count UTF-8 codepoints in `s`.
pub fn utf8CodepointCount(s: []const u8) usize {
    var count: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const n = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        i += @min(n, s.len - i);
        count += 1;
    }
    return count;
}

/// Return `true` if a normalized query contains wildcard metacharacters (`*` or `?`).
pub fn isWildcardQuery(norm_query: []const u8) bool {
    return std.mem.indexOfAny(u8, norm_query, "*?") != null;
}

pub const WildcardPattern = struct {
    /// Normalized pattern with consecutive `*` collapsed (UTF-8).
    normalized: []u8,
    /// SQLite `GLOB`-ready pattern (`[` escaped as `[[]`).
    glob_pattern: []u8,
    /// Longest literal prefix before the first `*` or `?` (slice into `normalized`).
    leading_literal: []const u8,
    /// Contiguous literal segments with >= 3 UTF-8 codepoints (slices into `normalized`),
    /// sorted longest-first and capped at 4 distinct segments for FTS5 trigram pre-filtering.
    best_segments: [][]const u8,
    /// Whether the pattern contains at least one `*`.
    has_star: bool,
    /// Minimum UTF-8 codepoint length (count of non-`*` codepoints: literals + `?`).
    /// When `!has_star`, this is the exact required codepoint length.
    min_cp_len: usize,

    pub fn deinit(self: *WildcardPattern, allocator: Allocator) void {
        allocator.free(self.normalized);
        allocator.free(self.glob_pattern);
        allocator.free(self.best_segments);
        self.* = undefined;
    }
};

/// Parse a normalized wildcard query into metadata and a SQLite `GLOB` pattern.
/// - Collapses consecutive `*` (`**` -> `*`).
/// - Returns `null` for degenerate patterns containing only `*` and spaces (e.g. `*`, `***`).
/// - Escapes literal `[` as `[[]` so SQLite `GLOB` never interprets character classes.
pub fn parseWildcardPattern(allocator: Allocator, norm_query: []const u8) !?WildcardPattern {
    if (norm_query.len == 0) return null;

    var normalized_list: std.ArrayList(u8) = .empty;
    errdefer normalized_list.deinit(allocator);
    try normalized_list.ensureTotalCapacity(allocator, norm_query.len);

    var prev_star = false;
    var has_meaningful = false;
    for (norm_query) |c| {
        if (c == '*') {
            if (!prev_star) {
                try normalized_list.append(allocator, '*');
                prev_star = true;
            }
        } else {
            prev_star = false;
            if (c != ' ') has_meaningful = true;
            try normalized_list.append(allocator, c);
        }
    }

    if (!has_meaningful) {
        normalized_list.deinit(allocator);
        return null;
    }

    const normalized = try normalized_list.toOwnedSlice(allocator);
    errdefer allocator.free(normalized);

    var glob_list: std.ArrayList(u8) = .empty;
    errdefer glob_list.deinit(allocator);
    try glob_list.ensureTotalCapacity(allocator, normalized.len);
    for (normalized) |c| {
        if (c == '[') {
            try glob_list.appendSlice(allocator, "[[]");
        } else {
            try glob_list.append(allocator, c);
        }
    }
    const glob_pattern = try glob_list.toOwnedSlice(allocator);
    errdefer allocator.free(glob_pattern);

    const first_wild = std.mem.indexOfAny(u8, normalized, "*?") orelse normalized.len;
    const leading_literal = normalized[0..first_wild];

    var has_star = false;
    var min_cp_len: usize = 0;

    const SegInfo = struct {
        slice: []const u8,
        cp_len: usize,
    };
    var segs: std.ArrayList(SegInfo) = .empty;
    defer segs.deinit(allocator);

    var seg_start: usize = 0;
    var seg_cp: usize = 0;
    var i: usize = 0;
    while (i < normalized.len) {
        const b = normalized[i];
        if (b == '*' or b == '?') {
            if (seg_cp >= 3) {
                const seg_slice = normalized[seg_start..i];
                var dup = false;
                for (segs.items) |existing| {
                    if (std.mem.eql(u8, existing.slice, seg_slice)) {
                        dup = true;
                        break;
                    }
                }
                if (!dup) {
                    try segs.append(allocator, .{ .slice = seg_slice, .cp_len = seg_cp });
                }
            }
            if (b == '*') {
                has_star = true;
            } else {
                min_cp_len += 1;
            }
            i += 1;
            seg_start = i;
            seg_cp = 0;
            continue;
        }
        const n = std.unicode.utf8ByteSequenceLength(b) catch 1;
        const step = @min(n, normalized.len - i);
        i += step;
        min_cp_len += 1;
        seg_cp += 1;
    }
    if (seg_cp >= 3) {
        const seg_slice = normalized[seg_start..normalized.len];
        var dup = false;
        for (segs.items) |existing| {
            if (std.mem.eql(u8, existing.slice, seg_slice)) {
                dup = true;
                break;
            }
        }
        if (!dup) {
            try segs.append(allocator, .{ .slice = seg_slice, .cp_len = seg_cp });
        }
    }

    // Sort longest segments first so FTS5 intersects the most selective trigrams first
    std.mem.sort(SegInfo, segs.items, {}, struct {
        fn lessThan(_: void, a: SegInfo, b: SegInfo) bool {
            if (a.cp_len != b.cp_len) return a.cp_len > b.cp_len;
            return std.mem.order(u8, a.slice, b.slice) == .lt;
        }
    }.lessThan);

    const seg_count = @min(segs.items.len, 4);
    const best_segments = try allocator.alloc([]const u8, seg_count);
    for (0..seg_count) |idx| {
        best_segments[idx] = segs.items[idx].slice;
    }

    return .{
        .normalized = normalized,
        .glob_pattern = glob_pattern,
        .leading_literal = leading_literal,
        .best_segments = best_segments,
        .has_star = has_star,
        .min_cp_len = min_cp_len,
    };
}

/// Compute the exclusive upper bound for a SQLite `norm_key >= prefix AND norm_key < upper` range scan.
/// Returns `null` if no upper bound exists (empty prefix or all 0xFF bytes).
pub fn prefixUpperBound(allocator: Allocator, prefix: []const u8) !?[]u8 {
    if (prefix.len == 0) return null;
    var i: usize = prefix.len;
    while (i > 0) {
        i -= 1;
        if (prefix[i] < 0xFF) {
            const buf = try allocator.alloc(u8, i + 1);
            @memcpy(buf[0..i], prefix[0..i]);
            buf[i] = prefix[i] + 1;
            return buf;
        }
    }
    return null;
}

/// Extract a clean 1-line plain-text snippet (~max_bytes UTF-8) from HTML for Redict-style search results.
/// Skips `<style>`, `<script>`, `<head>`, and hidden `<h1 class="title">` elements, decodes common HTML entities,
/// and strips a duplicate leading headword if present.
pub fn extractSnippet(
    allocator: Allocator,
    html: []const u8,
    headword: []const u8,
    max_bytes: usize,
) ![]u8 {
    // Prefer starting from `.def` or `.sense-text` or `.senses` if present (gives crisp definition preview!)
    const start_slice = blk: {
        const markers = [_][]const u8{
            "class=\"def\"",
            "class=\"sense-text\"",
            "class=\"senses\"",
        };
        for (markers) |marker| {
            if (std.mem.indexOf(u8, html, marker)) |pos| {
                if (std.mem.indexOfScalarPos(u8, html, pos, '>')) |gt| {
                    break :blk html[gt + 1 ..];
                }
            }
        }
        break :blk html;
    };

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, @min(max_bytes + 16, 256));

    var i: usize = 0;
    var prev_space = true;
    var skip_until_close: ?[]const u8 = null;

    while (i < start_slice.len and out.items.len < max_bytes) {
        if (skip_until_close) |close_tag| {
            if (indexOfIgnoreCasePos(start_slice, i, close_tag)) |end_pos| {
                i = end_pos + close_tag.len;
                skip_until_close = null;
                continue;
            } else break;
        }

        const c = start_slice[i];
        if (c == '<') {
            const tag_end = std.mem.indexOfScalarPos(u8, start_slice, i + 1, '>') orelse break;
            const tag_body = start_slice[i + 1 .. tag_end];
            if (startsWithIgnoreCase(tag_body, "style")) {
                skip_until_close = "</style>";
            } else if (startsWithIgnoreCase(tag_body, "script")) {
                skip_until_close = "</script>";
            } else if (startsWithIgnoreCase(tag_body, "head")) {
                skip_until_close = "</head>";
            } else if (!prev_space and isBlockTag(tag_body)) {
                try out.append(allocator, ' ');
                prev_space = true;
            }
            i = tag_end + 1;
            continue;
        }

        if (c == '&') {
            if (std.mem.indexOfScalarPos(u8, start_slice, i + 1, ';')) |semi| {
                if (semi - i <= 12) {
                    const ent = start_slice[i + 1 .. semi];
                    var num_buf: [4]u8 = undefined;
                    if (decodeEntityBuf(ent, &num_buf)) |decoded| {
                        if (std.mem.eql(u8, decoded, " ")) {
                            if (!prev_space) {
                                try out.append(allocator, ' ');
                                prev_space = true;
                            }
                        } else {
                            try out.appendSlice(allocator, decoded);
                            prev_space = false;
                        }
                        i = semi + 1;
                        continue;
                    }
                }
            }
        }

        if (c == ' ' or c == '\t' or c == '\r' or c == '\n') {
            if (!prev_space) {
                try out.append(allocator, ' ');
                prev_space = true;
            }
            i += 1;
            continue;
        }

        const cp_len = std.unicode.utf8ByteSequenceLength(c) catch {
            i += 1;
            continue;
        };
        if (i + cp_len > start_slice.len) break;
        if (out.items.len + cp_len > max_bytes) break;
        try out.appendSlice(allocator, start_slice[i .. i + cp_len]);
        prev_space = false;
        i += cp_len;
    }

    var text = std.mem.trim(u8, out.items, " \t\r\n");

    // Strip leading headword repetition if fallback scanned from top of entry
    if (headword.len > 0 and text.len > headword.len + 2 and startsWithIgnoreCase(text, headword)) {
        const after = std.mem.trimStart(u8, text[headword.len..], " \t:;,-—–.");
        if (after.len >= 8) text = after;
    }

    const res = try allocator.dupe(u8, text);
    out.deinit(allocator);
    return res;
}

fn isBlockTag(tag_body: []const u8) bool {
    const trimmed = std.mem.trimStart(u8, tag_body, "/ \t");
    const blocks = [_][]const u8{ "p", "div", "br", "li", "tr", "td", "h1", "h2", "h3", "h4", "hr", "dd", "dt" };
    for (blocks) |b| {
        if (startsWithIgnoreCase(trimmed, b)) {
            if (trimmed.len == b.len or trimmed[b.len] == ' ' or trimmed[b.len] == '/' or trimmed[b.len] == '\t') {
                return true;
            }
        }
    }
    return false;
}

fn decodeEntityBuf(ent: []const u8, num_buf: *[4]u8) ?[]const u8 {
    if (ent.len >= 2 and ent[0] == '#') {
        const cp_opt: ?u21 = if (ent.len >= 3 and (ent[1] == 'x' or ent[1] == 'X'))
            std.fmt.parseInt(u21, ent[2..], 16) catch null
        else
            std.fmt.parseInt(u21, ent[1..], 10) catch null;
        if (cp_opt) |cp| {
            if (cp == 0x00A0 or cp == ' ' or cp == '\t' or cp == '\n') return " ";
            const n = std.unicode.utf8Encode(cp, num_buf) catch return null;
            return num_buf[0..n];
        }
        return null;
    }
    if (std.mem.eql(u8, ent, "amp")) return "&";
    if (std.mem.eql(u8, ent, "lt")) return "<";
    if (std.mem.eql(u8, ent, "gt")) return ">";
    if (std.mem.eql(u8, ent, "quot")) return "\"";
    if (std.mem.eql(u8, ent, "apos")) return "'";
    if (std.mem.eql(u8, ent, "nbsp")) return " ";
    if (std.mem.eql(u8, ent, "mdash")) return "—";
    if (std.mem.eql(u8, ent, "ndash")) return "–";
    if (std.mem.eql(u8, ent, "lsquo")) return "‘";
    if (std.mem.eql(u8, ent, "rsquo")) return "’";
    if (std.mem.eql(u8, ent, "ldquo")) return "“";
    if (std.mem.eql(u8, ent, "rdquo")) return "”";
    return null;
}

/// Produce a compact, word-boundary-safe short title suitable for horizontal filter pills.
pub fn makeShortTitle(title: []const u8, max_bytes: usize) []const u8 {
    var t = std.mem.trim(u8, title, " \t\r\n");
    const suffixes = [_][]const u8{
        " Unabridged Dictionary",
        " Dictionary",
        " Unabridged",
    };
    for (suffixes) |suf| {
        if (t.len > max_bytes and endsWithIgnoreCase(t, suf) and t.len - suf.len >= 4) {
            t = std.mem.trimEnd(u8, t[0 .. t.len - suf.len], " \t-:,");
        }
    }
    if (t.len <= max_bytes) return t;
    // Truncate cleanly at last space before max_bytes
    if (std.mem.lastIndexOfScalar(u8, t[0..max_bytes], ' ')) |sp| {
        if (sp >= 4) return t[0..sp];
    }
    // Otherwise step back to a UTF-8 codepoint boundary
    var end = max_bytes;
    while (end > 0 and (t[end] & 0xC0) == 0x80) : (end -= 1) {}
    return t[0..end];
}

pub fn startsWithIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (haystack.len < needle.len) return false;
    return std.ascii.eqlIgnoreCase(haystack[0..needle.len], needle);
}

pub fn indexOfIgnoreCasePos(haystack: []const u8, start: usize, needle: []const u8) ?usize {
    if (needle.len == 0) return start;
    if (start + needle.len > haystack.len) return null;
    var i = start;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) return i;
    }
    return null;
}

pub fn writeJsonString(writer: *std.Io.Writer, s: []const u8) !void {
    try writer.writeByte('"');
    for (s) |c| {
        switch (c) {
            '"' => try writer.writeAll("\\\""),
            '\\' => try writer.writeAll("\\\\"),
            '\n' => try writer.writeAll("\\n"),
            '\r' => try writer.writeAll("\\r"),
            '\t' => try writer.writeAll("\\t"),
            0x08 => try writer.writeAll("\\b"),
            0x0C => try writer.writeAll("\\f"),
            else => {
                if (c < 0x20) {
                    try writer.print("\\u{x:0>4}", .{c});
                } else {
                    try writer.writeByte(c);
                }
            },
        }
    }
    try writer.writeByte('"');
}

pub fn writeHtmlEscaped(writer: *std.Io.Writer, s: []const u8) !void {
    for (s) |c| {
        switch (c) {
            '&' => try writer.writeAll("&amp;"),
            '<' => try writer.writeAll("&lt;"),
            '>' => try writer.writeAll("&gt;"),
            '"' => try writer.writeAll("&quot;"),
            '\'' => try writer.writeAll("&#39;"),
            else => try writer.writeByte(c),
        }
    }
}

pub fn guessMimeType(path: []const u8) []const u8 {
    if (endsWithIgnoreCase(path, ".css")) return "text/css";
    if (endsWithIgnoreCase(path, ".js")) return "application/javascript";
    if (endsWithIgnoreCase(path, ".html") or endsWithIgnoreCase(path, ".htm")) return "text/html";
    if (endsWithIgnoreCase(path, ".png")) return "image/png";
    if (endsWithIgnoreCase(path, ".jpg") or endsWithIgnoreCase(path, ".jpeg")) return "image/jpeg";
    if (endsWithIgnoreCase(path, ".gif")) return "image/gif";
    if (endsWithIgnoreCase(path, ".bmp")) return "image/bmp";
    if (endsWithIgnoreCase(path, ".webp")) return "image/webp";
    if (endsWithIgnoreCase(path, ".svg")) return "image/svg+xml";
    if (endsWithIgnoreCase(path, ".woff2")) return "font/woff2";
    if (endsWithIgnoreCase(path, ".woff")) return "font/woff";
    if (endsWithIgnoreCase(path, ".ttf")) return "font/ttf";
    if (endsWithIgnoreCase(path, ".otf")) return "font/otf";
    if (endsWithIgnoreCase(path, ".mp3")) return "audio/mpeg";
    if (endsWithIgnoreCase(path, ".ogg") or endsWithIgnoreCase(path, ".spx")) return "audio/ogg";
    if (endsWithIgnoreCase(path, ".wav")) return "audio/wav";
    if (endsWithIgnoreCase(path, ".m4a")) return "audio/mp4";
    if (endsWithIgnoreCase(path, ".aac")) return "audio/aac";
    return "application/octet-stream";
}

pub fn endsWithIgnoreCase(haystack: []const u8, suffix: []const u8) bool {
    if (haystack.len < suffix.len) return false;
    return std.ascii.eqlIgnoreCase(haystack[haystack.len - suffix.len ..], suffix);
}

/// Normalize resource paths from MDict (`\webster1913.css` or `/foo/bar.png`) -> `webster1913.css`
pub fn normalizeResourcePath(allocator: Allocator, raw: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    var started = false;
    for (raw) |c| {
        const ch = if (c == '\\') '/' else std.ascii.toLower(c);
        if (!started and (ch == '/' or ch == '.')) continue;
        started = true;
        try out.append(allocator, ch);
    }
    return try out.toOwnedSlice(allocator);
}

/// Generate a filesystem-safe slug from a dictionary title or filename.
pub fn slugify(allocator: Allocator, input: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var prev_dash = true;
    for (input) |c| {
        if (std.ascii.isAlphanumeric(c)) {
            try out.append(allocator, std.ascii.toLower(c));
            prev_dash = false;
        } else if (!prev_dash and out.items.len > 0) {
            try out.append(allocator, '-');
            prev_dash = true;
        }
        if (out.items.len >= 48) break;
    }
    while (out.items.len > 0 and out.items[out.items.len - 1] == '-') {
        _ = out.pop();
    }
    if (out.items.len == 0) {
        try out.appendSlice(allocator, "dictionary");
    }
    return try out.toOwnedSlice(allocator);
}

/// Extract full clean plain text from an entire article HTML body for FTS5 indexing.
/// Unlike `extractSnippet`, scans from byte 0 (never skips content before `.def`),
/// strips `<style>`, `<script>`, `<head>`, and `<!-- ... -->` comments, inserts spaces
/// across block-level tags, decodes HTML entities, and collapses whitespace while
/// preserving original case and diacritics for readable FTS5 snippets.
pub fn extractPlainText(allocator: Allocator, html: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, @min(html.len, 1024));

    var i: usize = 0;
    var prev_space = true;
    var skip_until_close: ?[]const u8 = null;

    while (i < html.len) {
        if (skip_until_close) |close_tag| {
            if (indexOfIgnoreCasePos(html, i, close_tag)) |end_pos| {
                i = end_pos + close_tag.len;
                skip_until_close = null;
                continue;
            } else break;
        }

        const c = html[i];
        if (c == '<') {
            // HTML comment: <!-- ... -->
            if (i + 4 <= html.len and std.mem.eql(u8, html[i .. i + 4], "<!--")) {
                if (std.mem.indexOfPos(u8, html, i + 4, "-->")) |end_comment| {
                    i = end_comment + 3;
                    continue;
                } else break;
            }

            const tag_end = std.mem.indexOfScalarPos(u8, html, i + 1, '>') orelse break;
            const tag_body = html[i + 1 .. tag_end];
            if (startsWithIgnoreCase(tag_body, "style")) {
                skip_until_close = "</style>";
            } else if (startsWithIgnoreCase(tag_body, "script")) {
                skip_until_close = "</script>";
            } else if (startsWithIgnoreCase(tag_body, "head")) {
                skip_until_close = "</head>";
            } else if (!prev_space and isBlockTag(tag_body)) {
                try out.append(allocator, ' ');
                prev_space = true;
            }
            i = tag_end + 1;
            continue;
        }

        if (c == '&') {
            if (std.mem.indexOfScalarPos(u8, html, i + 1, ';')) |semi| {
                if (semi - i <= 12) {
                    const ent = html[i + 1 .. semi];
                    var num_buf: [4]u8 = undefined;
                    if (decodeEntityBuf(ent, &num_buf)) |decoded| {
                        if (std.mem.eql(u8, decoded, " ")) {
                            if (!prev_space) {
                                try out.append(allocator, ' ');
                                prev_space = true;
                            }
                        } else {
                            try out.appendSlice(allocator, decoded);
                            prev_space = false;
                        }
                        i = semi + 1;
                        continue;
                    }
                }
            }
        }

        if (c == ' ' or c == '\t' or c == '\r' or c == '\n') {
            if (!prev_space) {
                try out.append(allocator, ' ');
                prev_space = true;
            }
            i += 1;
            continue;
        }

        const cp_len = std.unicode.utf8ByteSequenceLength(c) catch {
            i += 1;
            continue;
        };
        if (i + cp_len > html.len) break;
        // Treat UTF-8 NBSP (U+00A0 = 0xC2 0xA0) as space
        if (cp_len == 2 and html[i] == 0xC2 and html[i + 1] == 0xA0) {
            if (!prev_space) {
                try out.append(allocator, ' ');
                prev_space = true;
            }
            i += 2;
            continue;
        }
        try out.appendSlice(allocator, html[i .. i + cp_len]);
        prev_space = false;
        i += cp_len;
    }

    while (out.items.len > 0 and out.items[out.items.len - 1] == ' ') {
        _ = out.pop();
    }

    return try out.toOwnedSlice(allocator);
}

/// Strip simple XML/HTML tags from metadata values (e.g. MDict Title/Description).
pub fn stripHtmlTags(allocator: Allocator, html: []const u8) ![]u8 {
    return extractPlainText(allocator, html);
}

/// Decode XML character entities in MDict header attributes (`&lt;`, `&quot;`, `&#x27;`, etc.).
pub fn decodeXmlEntities(allocator: Allocator, input: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var i: usize = 0;
    while (i < input.len) {
        if (input[i] == '&') {
            if (std.mem.indexOfScalarPos(u8, input, i + 1, ';')) |semi| {
                if (semi - i <= 12) {
                    const ent = input[i + 1 .. semi];
                    var num_buf: [4]u8 = undefined;
                    if (decodeEntityBuf(ent, &num_buf)) |d| {
                        try out.appendSlice(allocator, d);
                        i = semi + 1;
                        continue;
                    }
                }
            }
        }
        try out.append(allocator, input[i]);
        i += 1;
    }
    return try out.toOwnedSlice(allocator);
}

test "normalizeKey folds accents and Cyrillic" {
    const gpa = std.testing.allocator;
    const k1 = try normalizeKey(gpa, "  Café  ");
    defer gpa.free(k1);
    try std.testing.expectEqualStrings("cafe", k1);

    const k2 = try normalizeKey(gpa, "Їжак");
    defer gpa.free(k2);
    try std.testing.expectEqualStrings("їжак", k2);

    const k3 = try normalizeKey(gpa, "Naïve   Art");
    defer gpa.free(k3);
    try std.testing.expectEqualStrings("naive art", k3);

    // Ukrainian / typographic apostrophes normalize to ASCII apostrophe
    const k4 = try normalizeKey(gpa, "М’ясо");
    defer gpa.free(k4);
    const k5 = try normalizeKey(gpa, "мʼясо");
    defer gpa.free(k5);
    const k6 = try normalizeKey(gpa, "м'ясо");
    defer gpa.free(k6);
    try std.testing.expectEqualStrings("м'ясо", k4);
    try std.testing.expectEqualStrings(k4, k5);
    try std.testing.expectEqualStrings(k4, k6);
}

test "extractSnippet prefers .def and strips tags" {
    const gpa = std.testing.allocator;
    const html =
        \\<div class="w1913"><div class="entry"><div class="hw">Abaft</div>
        \\<div class="senses"><div class="sense"><span class="def">Toward&#160;the stern; &amp; aft.</span></div></div>
        \\</div></div>
    ;
    const snip = try extractSnippet(gpa, html, "Abaft", 120);
    defer gpa.free(snip);
    try std.testing.expectEqualStrings("Toward the stern; & aft.", snip);
    try std.testing.expectEqualStrings("Webster's 1913", makeShortTitle("Webster's 1913 Unabridged Dictionary", 24));
}

test "extractPlainText scans full HTML including content before .def and strips comments/styles" {
    const gpa = std.testing.allocator;
    const html =
        \\<style>.x { color: red; }</style>
        \\<!-- hidden comment -->
        \\<div class="entry"><div class="hw">Café</div><div class="etym">From French</div>
        \\<p class="def">A small&nbsp;restaurant &amp; coffeehouse.</p><script>alert(1)</script></div>
    ;
    const plain = try extractPlainText(gpa, html);
    defer gpa.free(plain);
    try std.testing.expectEqualStrings("Café From French A small restaurant & coffeehouse.", plain);
}

test "wildcard detection and pattern parsing" {
    const gpa = std.testing.allocator;

    try std.testing.expect(!isWildcardQuery("serendipity"));
    try std.testing.expect(isWildcardQuery("s*dipity"));
    try std.testing.expect(isWildcardQuery("?at"));

    // normalizeKey preserves * and ? while folding accents and Cyrillic
    const k1 = try normalizeKey(gpa, "S*DÍP?TY");
    defer gpa.free(k1);
    try std.testing.expectEqualStrings("s*dip?ty", k1);

    const k2 = try normalizeKey(gpa, "ЇЖ?К*");
    defer gpa.free(k2);
    try std.testing.expectEqualStrings("їж?к*", k2);

    // Degenerate *-only patterns return null
    try std.testing.expect((try parseWildcardPattern(gpa, "*")) == null);
    try std.testing.expect((try parseWildcardPattern(gpa, "***")) == null);
    try std.testing.expect((try parseWildcardPattern(gpa, "* *")) == null);

    // Collapsing ** -> *, extracting leading literal and FTS segments
    var p1 = (try parseWildcardPattern(gpa, "foo***bar*baz")).?;
    defer p1.deinit(gpa);
    try std.testing.expectEqualStrings("foo*bar*baz", p1.normalized);
    try std.testing.expectEqualStrings("foo*bar*baz", p1.glob_pattern);
    try std.testing.expectEqualStrings("foo", p1.leading_literal);
    try std.testing.expect(p1.has_star);
    try std.testing.expectEqual(@as(usize, 9), p1.min_cp_len);
    try std.testing.expectEqual(@as(usize, 3), p1.best_segments.len);

    // Escaping literal '[' for SQLite GLOB
    var p2 = (try parseWildcardPattern(gpa, "foo[1]*")).?;
    defer p2.deinit(gpa);
    try std.testing.expectEqualStrings("foo[[]1]*", p2.glob_pattern);
    try std.testing.expectEqualStrings("foo[1]", p2.leading_literal);

    // Fixed-length Wordle pattern with Cyrillic UTF-8
    var p3 = (try parseWildcardPattern(gpa, "їж?к")).?;
    defer p3.deinit(gpa);
    try std.testing.expect(!p3.has_star);
    try std.testing.expectEqual(@as(usize, 4), p3.min_cp_len);
    try std.testing.expectEqualStrings("їж", p3.leading_literal);
    try std.testing.expectEqual(@as(usize, 0), p3.best_segments.len);
}
