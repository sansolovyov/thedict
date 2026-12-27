const std = @import("std");
const Allocator = std.mem.Allocator;
const compress = @import("../compress.zig");
const dict_db = @import("../dict_db.zig");
const text = @import("../text.zig");
const fs_util = @import("../fs_util.zig");

pub const Error = error{
    InvalidIfo,
    MissingIdxFile,
    MissingDictFile,
    CorruptIdxFile,
    CorruptDictFile,
    CorruptSynFile,
    OutOfMemory,
};

const IfoMeta = struct {
    bookname: []u8,
    description: []u8,
    sametypesequence: []u8,
    idxoffsetbits: u8 = 32,

    fn deinit(self: *IfoMeta, allocator: Allocator) void {
        allocator.free(self.bookname);
        allocator.free(self.description);
        allocator.free(self.sametypesequence);
    }
};

const IdxEntry = struct {
    word: []const u8,
    offset: u64,
    size: u32,
};

const SpanKey = struct {
    offset: u64,
    size: u32,
};

/// Import a StarDict dictionary (`.ifo` + sibling `.idx`/`.idx.gz` + `.dict`/`.dict.dz`
/// + optional `.syn`/`.syn.gz` + optional `res/` directory) into a `.thedict` SQLite DB.
pub fn importToDictDb(
    allocator: Allocator,
    ifo_path: []const u8,
    dict_id: []const u8,
    out_db_path: []const u8,
) !void {
    const ifo_bytes = try fs_util.readFileAlloc(allocator, ifo_path, 4 * 1024 * 1024);
    defer allocator.free(ifo_bytes);

    var ifo = try parseIfo(allocator, ifo_bytes);
    defer ifo.deinit(allocator);

    // Load .idx (or .idx.gz)
    const idx_bytes = try loadCompanionFile(allocator, ifo_path, ".idx", ".idx.gz", 256 * 1024 * 1024) orelse
        return error.MissingIdxFile;
    defer allocator.free(idx_bytes);

    // Load .dict (or .dict.dz)
    const dict_bytes = try loadCompanionFile(allocator, ifo_path, ".dict", ".dict.dz", 512 * 1024 * 1024) orelse
        return error.MissingDictFile;
    defer allocator.free(dict_bytes);

    // Parse .idx entries
    const entries = try parseIdx(allocator, idx_bytes, ifo.idxoffsetbits);
    defer allocator.free(entries);

    var writer = try dict_db.Writer.create(allocator, out_db_path);
    defer writer.deinit();

    // Map idx entry index -> article_id (for .syn resolution)
    var idx_to_article = try allocator.alloc(i64, entries.len);
    defer allocator.free(idx_to_article);
    @memset(idx_to_article, 0);

    // Deduplicate identical (offset, size) spans pointing to the same article body
    var span_to_article = std.AutoHashMap(SpanKey, i64).init(allocator);
    defer span_to_article.deinit();

    for (entries, 0..) |entry, i| {
        if (entry.offset > dict_bytes.len or entry.size > dict_bytes.len - entry.offset) {
            return error.CorruptDictFile;
        }
        const off: usize = @intCast(entry.offset);
        const raw = dict_bytes[off .. off + entry.size];

        const span_key = SpanKey{ .offset = entry.offset, .size = entry.size };
        if (span_to_article.get(span_key)) |existing_id| {
            idx_to_article[i] = existing_id;
            try writer.addHeadword(entry.word, existing_id, .alias);
            continue;
        }

        const html = try formatRecordToHtml(allocator, raw, ifo.sametypesequence);
        defer allocator.free(html);

        const trimmed = std.mem.trim(u8, html, " \t\r\n");
        if (trimmed.len == 0) continue;

        const article_id = try writer.addArticle(trimmed, entry.word);
        idx_to_article[i] = article_id;
        try span_to_article.put(span_key, article_id);
        try writer.addHeadword(entry.word, article_id, .primary);
    }

    // Optional .syn (or .syn.gz)
    if (try loadCompanionFile(allocator, ifo_path, ".syn", ".syn.gz", 128 * 1024 * 1024)) |syn_bytes| {
        defer allocator.free(syn_bytes);
        try importSynonyms(syn_bytes, idx_to_article, &writer);
    }

    // Optional sibling res/ directory
    const base_dir = std.fs.path.dirname(ifo_path) orelse ".";
    const res_dir = try fs_util.joinPath(allocator, base_dir, "res");
    defer allocator.free(res_dir);

    const res_files = try fs_util.listFilesRecursive(allocator, res_dir);
    defer {
        for (res_files) |*rf| rf.deinit(allocator);
        allocator.free(res_files);
    }
    for (res_files) |rf| {
        const res_data = fs_util.readFileAlloc(allocator, rf.full_path, 32 * 1024 * 1024) catch continue;
        defer allocator.free(res_data);
        try writer.addResource(rf.rel_path, null, res_data);
    }

    // Optional sibling `<stem>.css` next to `.ifo` (e.g. Webster's 1913 StarDict)
    const sibling_css = try fs_util.replaceExtension(allocator, ifo_path, ".css");
    defer allocator.free(sibling_css);
    if (fs_util.fileExists(allocator, sibling_css)) {
        if (fs_util.readFileAlloc(allocator, sibling_css, 4 * 1024 * 1024)) |css_data| {
            defer allocator.free(css_data);
            try writer.addResource(std.fs.path.basename(sibling_css), "text/css", css_data);
        } else |_| {}
    }

    // Fallback: common generic sibling stylesheet names if no CSS was imported yet
    if (!writer.has_css) {
        const fallback_names = [_][]const u8{ "article-style.css", "style.css" };
        for (fallback_names) |name| {
            const candidate = try fs_util.joinPath(allocator, base_dir, name);
            defer allocator.free(candidate);
            if (fs_util.fileExists(allocator, candidate)) {
                if (fs_util.readFileAlloc(allocator, candidate, 4 * 1024 * 1024)) |css_data| {
                    defer allocator.free(css_data);
                    try writer.addResource(name, "text/css", css_data);
                    break;
                } else |_| {}
            }
        }
    }

    const fallback_title = fs_util.fileStem(ifo_path);
    const title = if (ifo.bookname.len > 0) ifo.bookname else fallback_title;
    const short_title = text.makeShortTitle(title, 24);
    try writer.finish(dict_id, title, short_title, ifo.description, "stardict");
}

fn loadCompanionFile(
    allocator: Allocator,
    ifo_path: []const u8,
    plain_ext: []const u8,
    gz_ext: []const u8,
    max_bytes: usize,
) !?[]u8 {
    const plain_path = try fs_util.replaceExtension(allocator, ifo_path, plain_ext);
    defer allocator.free(plain_path);
    if (fs_util.fileExists(allocator, plain_path)) {
        return try fs_util.readFileAlloc(allocator, plain_path, max_bytes);
    }

    const gz_path = try fs_util.replaceExtension(allocator, ifo_path, gz_ext);
    defer allocator.free(gz_path);
    if (fs_util.fileExists(allocator, gz_path)) {
        const comp = try fs_util.readFileAlloc(allocator, gz_path, max_bytes);
        defer allocator.free(comp);
        return try compress.gzipDecompressBounded(allocator, comp, max_bytes);
    }

    return null;
}

fn parseIfo(allocator: Allocator, data: []const u8) !IfoMeta {
    var content = data;
    // Strip optional UTF-8 BOM
    if (std.mem.startsWith(u8, content, "\xEF\xBB\xBF")) {
        content = content[3..];
    }

    var lines = std.mem.splitScalar(u8, content, '\n');
    const first_line = std.mem.trim(u8, lines.next() orelse return error.InvalidIfo, " \t\r");
    if (!std.mem.eql(u8, first_line, "StarDict's dict ifo file")) {
        return error.InvalidIfo;
    }

    var bookname: []u8 = try allocator.dupe(u8, "");
    errdefer allocator.free(bookname);
    var description: []u8 = try allocator.dupe(u8, "");
    errdefer allocator.free(description);
    var sametypesequence: []u8 = try allocator.dupe(u8, "");
    errdefer allocator.free(sametypesequence);
    var idxoffsetbits: u8 = 32;

    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0) continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq], " \t");
        const val = std.mem.trim(u8, line[eq + 1 ..], " \t");

        if (std.mem.eql(u8, key, "bookname")) {
            const dec = try text.decodeXmlEntities(allocator, val);
            defer allocator.free(dec);
            const next = try text.stripHtmlTags(allocator, dec);
            allocator.free(bookname);
            bookname = next;
        } else if (std.mem.eql(u8, key, "description")) {
            const dec = try text.decodeXmlEntities(allocator, val);
            defer allocator.free(dec);
            const next = try text.stripHtmlTags(allocator, dec);
            allocator.free(description);
            description = next;
        } else if (std.mem.eql(u8, key, "sametypesequence")) {
            const next = try allocator.dupe(u8, val);
            allocator.free(sametypesequence);
            sametypesequence = next;
        } else if (std.mem.eql(u8, key, "idxoffsetbits")) {
            if (std.mem.eql(u8, val, "64")) {
                idxoffsetbits = 64;
            } else if (std.mem.eql(u8, val, "32")) {
                idxoffsetbits = 32;
            } else {
                return error.InvalidIfo;
            }
        }
    }

    return .{
        .bookname = bookname,
        .description = description,
        .sametypesequence = sametypesequence,
        .idxoffsetbits = idxoffsetbits,
    };
}

fn parseIdx(allocator: Allocator, data: []const u8, offset_bits: u8) ![]IdxEntry {
    var entries: std.ArrayList(IdxEntry) = .empty;
    errdefer entries.deinit(allocator);

    const offset_width: usize = if (offset_bits == 64) 8 else 4;
    var pos: usize = 0;

    while (pos < data.len) {
        const nul = std.mem.indexOfScalarPos(u8, data, pos, 0) orelse return error.CorruptIdxFile;
        const word = data[pos..nul];
        pos = nul + 1;

        if (pos + offset_width + 4 > data.len) return error.CorruptIdxFile;
        const offset: u64 = if (offset_width == 8)
            std.mem.readInt(u64, data[pos..][0..8], .big)
        else
            std.mem.readInt(u32, data[pos..][0..4], .big);
        pos += offset_width;

        const size = std.mem.readInt(u32, data[pos..][0..4], .big);
        pos += 4;

        try entries.append(allocator, .{
            .word = word,
            .offset = offset,
            .size = size,
        });
    }

    return try entries.toOwnedSlice(allocator);
}

fn importSynonyms(syn_bytes: []const u8, idx_to_article: []const i64, writer: *dict_db.Writer) !void {
    var pos: usize = 0;
    while (pos < syn_bytes.len) {
        const nul = std.mem.indexOfScalarPos(u8, syn_bytes, pos, 0) orelse return error.CorruptSynFile;
        const syn_word = syn_bytes[pos..nul];
        pos = nul + 1;

        if (pos + 4 > syn_bytes.len) return error.CorruptSynFile;
        const orig_idx = std.mem.readInt(u32, syn_bytes[pos..][0..4], .big);
        pos += 4;

        if (orig_idx < idx_to_article.len) {
            const art_id = idx_to_article[orig_idx];
            if (art_id > 0) {
                try writer.addHeadword(syn_word, art_id, .alias);
            }
        }
    }
}

/// Convert a raw StarDict `.dict` record slice into clean HTML according to `sametypesequence`
/// (or per-field type tags when `sametypesequence` is empty).
pub fn formatRecordToHtml(
    allocator: Allocator,
    raw: []const u8,
    sametypesequence: []const u8,
) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();
    const w = &out.writer;

    if (sametypesequence.len > 0) {
        var pos: usize = 0;
        for (sametypesequence, 0..) |type_id, idx| {
            if (pos >= raw.len) break;
            const is_last = (idx + 1 == sametypesequence.len);
            const payload = extractField(raw, &pos, type_id, is_last);
            try emitFieldHtml(w, type_id, payload);
        }
    } else {
        // No sametypesequence: each field is prefixed by a 1-byte type identifier
        var pos: usize = 0;
        while (pos < raw.len) {
            const type_id = raw[pos];
            pos += 1;
            const payload = extractField(raw, &pos, type_id, false);
            try emitFieldHtml(w, type_id, payload);
        }
    }

    return try out.toOwnedSlice();
}

fn extractField(raw: []const u8, pos: *usize, type_id: u8, is_last: bool) []const u8 {
    if (isUpperType(type_id)) {
        if (is_last) {
            const slice = raw[pos.*..];
            pos.* = raw.len;
            return slice;
        }
        if (pos.* + 4 > raw.len) {
            pos.* = raw.len;
            return "";
        }
        const len: usize = std.mem.readInt(u32, raw[pos.*..][0..4], .big);
        pos.* += 4;
        const end = @min(pos.* + len, raw.len);
        const slice = raw[pos.*..end];
        pos.* = end;
        return slice;
    }

    if (is_last) {
        var end = raw.len;
        while (end > pos.* and raw[end - 1] == 0) : (end -= 1) {}
        const slice = raw[pos.*..end];
        pos.* = raw.len;
        return slice;
    }

    const nul = std.mem.indexOfScalarPos(u8, raw, pos.*, 0) orelse raw.len;
    const slice = raw[pos.*..nul];
    pos.* = if (nul < raw.len) nul + 1 else raw.len;
    return slice;
}

fn isUpperType(type_id: u8) bool {
    return type_id >= 'A' and type_id <= 'Z';
}

fn emitFieldHtml(w: *std.Io.Writer, type_id: u8, payload: []const u8) !void {
    if (payload.len == 0 or isUpperType(type_id)) return;

    switch (type_id) {
        'h' => {
            try w.writeAll(payload);
        },
        't' => {
            try w.writeAll("<div class=\"sd-phonetic\">/");
            try text.writeHtmlEscaped(w, payload);
            try w.writeAll("/</div>");
        },
        'g' => {
            try w.writeAll("<div class=\"sd-pango\">");
            try writeWithLineBreaks(w, payload, false);
            try w.writeAll("</div>");
        },
        'x' => {
            try w.writeAll("<div class=\"sd-xdxf\">");
            try writeXdxfAsHtml(w, payload);
            try w.writeAll("</div>");
        },
        else => {
            // 'm', 'l', and any other text type -> escaped plain text with <br>
            try w.writeAll("<div class=\"sd-plain\">");
            try writeWithLineBreaks(w, payload, true);
            try w.writeAll("</div>");
        },
    }
}

fn writeWithLineBreaks(w: *std.Io.Writer, s: []const u8, escape_html: bool) !void {
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        if (c == '\r') {
            if (i + 1 < s.len and s[i + 1] == '\n') i += 1;
            try w.writeAll("<br>");
            i += 1;
            continue;
        }
        if (c == '\n') {
            try w.writeAll("<br>");
            i += 1;
            continue;
        }
        if (escape_html) {
            try text.writeHtmlEscaped(w, s[i .. i + 1]);
        } else {
            try w.writeByte(c);
        }
        i += 1;
    }
}

/// Convert common XDXF tags (`<k>`, `<tr>`, `<kref>`, `<ex>`, `<co>`, `<dtrn>`, `<abr>`, `<c>`)
/// into clean HTML while preserving inline text and converting newlines to `<br>`.
fn writeXdxfAsHtml(w: *std.Io.Writer, xdxf: []const u8) !void {
    var i: usize = 0;
    while (i < xdxf.len) {
        if (xdxf[i] == '<') {
            if (std.mem.indexOfScalarPos(u8, xdxf, i + 1, '>')) |gt| {
                const tag = std.mem.trim(u8, xdxf[i + 1 .. gt], " \t");
                if (std.ascii.eqlIgnoreCase(tag, "k")) {
                    try w.writeAll("<div class=\"sd-hw\">");
                    i = gt + 1;
                    continue;
                } else if (std.ascii.eqlIgnoreCase(tag, "/k")) {
                    try w.writeAll("</div>");
                    i = gt + 1;
                    continue;
                } else if (std.ascii.eqlIgnoreCase(tag, "tr")) {
                    try w.writeAll("<span class=\"sd-phonetic\">[");
                    i = gt + 1;
                    continue;
                } else if (std.ascii.eqlIgnoreCase(tag, "/tr")) {
                    try w.writeAll("]</span>");
                    i = gt + 1;
                    continue;
                } else if (std.ascii.eqlIgnoreCase(tag, "dtrn")) {
                    try w.writeAll("<span class=\"def\">");
                    i = gt + 1;
                    continue;
                } else if (std.ascii.eqlIgnoreCase(tag, "/dtrn")) {
                    try w.writeAll("</span>");
                    i = gt + 1;
                    continue;
                } else if (std.ascii.eqlIgnoreCase(tag, "ex")) {
                    try w.writeAll("<div class=\"sd-ex\">");
                    i = gt + 1;
                    continue;
                } else if (std.ascii.eqlIgnoreCase(tag, "/ex")) {
                    try w.writeAll("</div>");
                    i = gt + 1;
                    continue;
                } else if (std.ascii.eqlIgnoreCase(tag, "co")) {
                    try w.writeAll("<span class=\"sd-co\">");
                    i = gt + 1;
                    continue;
                } else if (std.ascii.eqlIgnoreCase(tag, "/co")) {
                    try w.writeAll("</span>");
                    i = gt + 1;
                    continue;
                } else if (std.ascii.eqlIgnoreCase(tag, "abr")) {
                    try w.writeAll("<i class=\"sd-abr\">");
                    i = gt + 1;
                    continue;
                } else if (std.ascii.eqlIgnoreCase(tag, "/abr")) {
                    try w.writeAll("</i>");
                    i = gt + 1;
                    continue;
                } else if (std.ascii.eqlIgnoreCase(tag, "c") or text.startsWithIgnoreCase(tag, "c ")) {
                    try w.writeAll("<span>");
                    i = gt + 1;
                    continue;
                } else if (std.ascii.eqlIgnoreCase(tag, "/c")) {
                    try w.writeAll("</span>");
                    i = gt + 1;
                    continue;
                } else if (std.ascii.eqlIgnoreCase(tag, "kref") or text.startsWithIgnoreCase(tag, "kref ")) {
                    if (text.indexOfIgnoreCasePos(xdxf, gt + 1, "</kref>")) |close_pos| {
                        const target = std.mem.trim(u8, xdxf[gt + 1 .. close_pos], " \t\r\n");
                        try w.writeAll("<a href=\"entry://");
                        try text.writeHtmlEscaped(w, target);
                        try w.writeAll("\">");
                        try text.writeHtmlEscaped(w, target);
                        try w.writeAll("</a>");
                        i = close_pos + "</kref>".len;
                        continue;
                    }
                }
                // Pass through standard HTML tags (b, i, br, p, sup, sub, etc.)
                try w.writeAll(xdxf[i .. gt + 1]);
                i = gt + 1;
                continue;
            }
        }
        if (xdxf[i] == '\r') {
            if (i + 1 < xdxf.len and xdxf[i + 1] == '\n') i += 1;
            try w.writeAll("<br>");
            i += 1;
            continue;
        }
        if (xdxf[i] == '\n') {
            try w.writeAll("<br>");
            i += 1;
            continue;
        }
        try w.writeByte(xdxf[i]);
        i += 1;
    }
}

// --- Unit Tests ---

fn appendBe32(list: *std.ArrayList(u8), allocator: Allocator, v: u32) !void {
    var buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &buf, v, .big);
    try list.appendSlice(allocator, &buf);
}

fn appendBe64(list: *std.ArrayList(u8), allocator: Allocator, v: u64) !void {
    var buf: [8]u8 = undefined;
    std.mem.writeInt(u64, &buf, v, .big);
    try list.appendSlice(allocator, &buf);
}

/// Build a valid dictzip-style gzip buffer (RFC 1952 with FEXTRA `RA` subfield) for testing `.dict.dz`.
fn buildDictzipTestPayload(allocator: Allocator, plain: []const u8) ![]u8 {
    const gz = try compress.gzipCompress(allocator, plain);
    defer allocator.free(gz);
    // Standard gzip header is 10 bytes: [ID1, ID2, CM, FLG, MTIME(4), XFL, OS]
    // Inject FEXTRA (0x04) with a minimal 12-byte dictzip "RA" subfield
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, gz[0..3]);
    try out.append(allocator, gz[3] | 0x04); // set FEXTRA flag
    try out.appendSlice(allocator, gz[4..10]);
    // XLEN = 12 (little-endian u16): "RA", len=8, ver=1, chlen=58315, chcnt=1, chunk0_len=0
    const ra_extra = [_]u8{
        12, 0, // XLEN = 12
        'R', 'A', // SI1, SI2
        8, 0, // subfield length = 8
        1, 0, // version = 1
        0xCB, 0xE3, // chunk length = 58315
        1, 0, // chunk count = 1
        0, 0, // chunk 0 compressed length (unused by full-stream gzip decompressor)
    };
    try out.appendSlice(allocator, &ra_extra);
    try out.appendSlice(allocator, gz[10..]);
    return try out.toOwnedSlice(allocator);
}

test "stardict formatRecordToHtml handles m, h, x, g, and per-record types" {
    const gpa = std.testing.allocator;

    const plain_html = try formatRecordToHtml(gpa, "Line 1 <tag>\nLine 2 & more", "m");
    defer gpa.free(plain_html);
    try std.testing.expectEqualStrings("<div class=\"sd-plain\">Line 1 &lt;tag&gt;<br>Line 2 &amp; more</div>", plain_html);

    const pango_html = try formatRecordToHtml(gpa, "<b>Bold</b>\n<i>Italic</i>", "g");
    defer gpa.free(pango_html);
    try std.testing.expectEqualStrings("<div class=\"sd-pango\"><b>Bold</b><br><i>Italic</i></div>", pango_html);

    const xdxf_html = try formatRecordToHtml(
        gpa,
        "<k>Abaft</k><tr>əˈbɑːft</tr><dtrn>Toward the stern</dtrn> See <kref>aft</kref>.",
        "x",
    );
    defer gpa.free(xdxf_html);
    try std.testing.expect(std.mem.indexOf(u8, xdxf_html, "<div class=\"sd-hw\">Abaft</div>") != null);
    try std.testing.expect(std.mem.indexOf(u8, xdxf_html, "<span class=\"def\">Toward the stern</span>") != null);
    try std.testing.expect(std.mem.indexOf(u8, xdxf_html, "<a href=\"entry://aft\">aft</a>") != null);

    // Empty sametypesequence: per-field type byte ('t' + NUL + 'm' + NUL)
    const multi_raw = "təˈbɑːft\x00mToward the stern\x00";
    const multi_html = try formatRecordToHtml(gpa, multi_raw, "");
    defer gpa.free(multi_html);
    try std.testing.expect(std.mem.indexOf(u8, multi_html, "<div class=\"sd-phonetic\">/əˈbɑːft/</div>") != null);
    try std.testing.expect(std.mem.indexOf(u8, multi_html, "<div class=\"sd-plain\">Toward the stern</div>") != null);
}

test "stardict importer handles 32-bit .idx, uncompressed .dict, .syn, res/, and HTML rendering" {
    const gpa = std.testing.allocator;
    const Library = @import("../library.zig").Library;
    const base_dir = "/tmp/thedict_stardict_32_test";
    const src_dir = base_dir ++ "/src";
    const res_dir = src_dir ++ "/res";
    const res_audio_dir = res_dir ++ "/audio";
    const lib_dir = base_dir ++ "/lib";
    const ifo_path = src_dir ++ "/mini.ifo";
    const idx_path = src_dir ++ "/mini.idx";
    const dict_path = src_dir ++ "/mini.dict";
    const syn_path = src_dir ++ "/mini.syn";
    const img_path = res_dir ++ "/diagram.png";
    const audio_path = res_audio_dir ++ "/abaft.mp3";

    defer {
        fs_util.removeFile(gpa, ifo_path);
        fs_util.removeFile(gpa, idx_path);
        fs_util.removeFile(gpa, dict_path);
        fs_util.removeFile(gpa, syn_path);
        fs_util.removeFile(gpa, img_path);
        fs_util.removeFile(gpa, audio_path);
        fs_util.removeFile(gpa, lib_dir ++ "/dicts/mini.thedict");
        fs_util.removeFile(gpa, lib_dir ++ "/library.db");
        fs_util.removeFile(gpa, lib_dir ++ "/library.db-wal");
        fs_util.removeFile(gpa, lib_dir ++ "/library.db-shm");
        fs_util.removeDir(gpa, res_audio_dir);
        fs_util.removeDir(gpa, res_dir);
        fs_util.removeDir(gpa, src_dir);
        fs_util.removeDir(gpa, lib_dir ++ "/dicts");
        fs_util.removeDir(gpa, lib_dir);
        fs_util.removeDir(gpa, base_dir);
    }

    try fs_util.mkdirAll(gpa, res_audio_dir);
    try fs_util.mkdirAll(gpa, lib_dir);

    // Build .dict + .idx (32-bit offsets)
    var dict_buf: std.ArrayList(u8) = .empty;
    defer dict_buf.deinit(gpa);
    var idx_buf: std.ArrayList(u8) = .empty;
    defer idx_buf.deinit(gpa);

    const art0 = "<div class=\"entry\"><span class=\"def\">Toward the stern; aft.</span><img src=\"diagram.png\"><audio src=\"audio/abaft.mp3\"></audio><a href=\"bword://stern\">stern</a></div>";
    const off0: u32 = @intCast(dict_buf.items.len);
    try dict_buf.appendSlice(gpa, art0);
    try idx_buf.appendSlice(gpa, "Abaft");
    try idx_buf.append(gpa, 0);
    try appendBe32(&idx_buf, gpa, off0);
    try appendBe32(&idx_buf, gpa, @intCast(art0.len));

    const art1 = "<div class=\"entry\"><span class=\"def\">The rear part of a ship.</span></div>";
    const off1: u32 = @intCast(dict_buf.items.len);
    try dict_buf.appendSlice(gpa, art1);
    try idx_buf.appendSlice(gpa, "Stern");
    try idx_buf.append(gpa, 0);
    try appendBe32(&idx_buf, gpa, off1);
    try appendBe32(&idx_buf, gpa, @intCast(art1.len));

    // Build .syn mapping "astern" -> index 0 ("Abaft")
    var syn_buf: std.ArrayList(u8) = .empty;
    defer syn_buf.deinit(gpa);
    try syn_buf.appendSlice(gpa, "astern");
    try syn_buf.append(gpa, 0);
    try appendBe32(&syn_buf, gpa, 0);

    const ifo_text = try std.fmt.allocPrint(
        gpa,
        \\StarDict's dict ifo file
        \\version=2.4.2
        \\wordcount=2
        \\synwordcount=1
        \\idxfilesize={d}
        \\bookname=Mini StarDict
        \\sametypesequence=h
        \\description=Synthetic <b>StarDict</b> test
        \\
    ,
        .{idx_buf.items.len},
    );
    defer gpa.free(ifo_text);

    try fs_util.writeFile(gpa, ifo_path, ifo_text);
    try fs_util.writeFile(gpa, idx_path, idx_buf.items);
    try fs_util.writeFile(gpa, dict_path, dict_buf.items);
    try fs_util.writeFile(gpa, syn_path, syn_buf.items);
    try fs_util.writeFile(gpa, img_path, "\x89PNG\r\n\x1a\nFAKEPNG");
    try fs_util.writeFile(gpa, audio_path, "ID3FAKEMP3");

    const lib = try Library.open(gpa, lib_dir);
    defer lib.close();

    const imported_json = try lib.importStardictJson(ifo_path);
    defer gpa.free(imported_json);
    try std.testing.expect(std.mem.indexOf(u8, imported_json, "\"title\":\"Mini StarDict\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, imported_json, "\"source_format\":\"stardict\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, imported_json, "\"entry_count\":2") != null);

    // Search via synonym "astern"
    const search_json = try lib.searchJson("astern", null, 10);
    defer gpa.free(search_json);
    try std.testing.expect(std.mem.indexOf(u8, search_json, "\"word\":\"astern\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, search_json, "Toward the stern; aft.") != null);

    // Lookup and verify rendered HTML rewrites media URLs + keeps entry:// links
    const lookup_json = try lib.lookupHtmlJson("astern", null, .light, 1.0);
    defer gpa.free(lookup_json);
    const parsed = try std.json.parseFromSlice(
        struct { found: bool, html: []const u8 },
        gpa,
        lookup_json,
        .{ .ignore_unknown_fields = true },
    );
    defer parsed.deinit();
    try std.testing.expect(parsed.value.found);
    try std.testing.expect(std.mem.indexOf(u8, parsed.value.html, "src=\"thedict-res://mini/diagram.png\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, parsed.value.html, "src=\"thedict-res://mini/audio/abaft.mp3\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, parsed.value.html, "href=\"entry://stern\"") != null);

    // Fetch resources directly via Library.getResource
    var img_res = (try lib.getResource("mini", "diagram.png")).?;
    defer img_res.deinit(gpa);
    try std.testing.expectEqualStrings("image/png", img_res.mime);
    try std.testing.expectEqualStrings("\x89PNG\r\n\x1a\nFAKEPNG", img_res.data);

    var audio_res = (try lib.getResource("mini", "audio/abaft.mp3")).?;
    defer audio_res.deinit(gpa);
    try std.testing.expectEqualStrings("audio/mpeg", audio_res.mime);
    try std.testing.expectEqualStrings("ID3FAKEMP3", audio_res.data);
}

test "stardict importer handles 64-bit .idx, .dict.dz (dictzip), .syn, and XDXF" {
    const gpa = std.testing.allocator;
    const base_dir = "/tmp/thedict_stardict_64_dz_test";
    const ifo_path = base_dir ++ "/xdxf64.ifo";
    const idx_path = base_dir ++ "/xdxf64.idx";
    const dz_path = base_dir ++ "/xdxf64.dict.dz";
    const syn_path = base_dir ++ "/xdxf64.syn";
    const out_db = base_dir ++ "/xdxf64.thedict";

    defer {
        fs_util.removeFile(gpa, ifo_path);
        fs_util.removeFile(gpa, idx_path);
        fs_util.removeFile(gpa, dz_path);
        fs_util.removeFile(gpa, syn_path);
        fs_util.removeFile(gpa, out_db);
        fs_util.removeDir(gpa, base_dir);
    }

    try fs_util.mkdirAll(gpa, base_dir);

    var dict_plain: std.ArrayList(u8) = .empty;
    defer dict_plain.deinit(gpa);
    var idx_buf: std.ArrayList(u8) = .empty;
    defer idx_buf.deinit(gpa);

    const rec0 = "<k>Serendipity</k><tr>ˌsɛrənˈdɪpɪti</tr><dtrn>Finding valuable things by chance.</dtrn><ex>A stroke of serendipity.</ex> See <kref>luck</kref>.";
    const off0: u64 = dict_plain.items.len;
    try dict_plain.appendSlice(gpa, rec0);
    try idx_buf.appendSlice(gpa, "Serendipity");
    try idx_buf.append(gpa, 0);
    try appendBe64(&idx_buf, gpa, off0);
    try appendBe32(&idx_buf, gpa, @intCast(rec0.len));

    const dz_bytes = try buildDictzipTestPayload(gpa, dict_plain.items);
    defer gpa.free(dz_bytes);

    var syn_buf: std.ArrayList(u8) = .empty;
    defer syn_buf.deinit(gpa);
    try syn_buf.appendSlice(gpa, "serendipitous");
    try syn_buf.append(gpa, 0);
    try appendBe32(&syn_buf, gpa, 0);

    const ifo_text = try std.fmt.allocPrint(
        gpa,
        \\StarDict's dict ifo file
        \\version=3.0.0
        \\wordcount=1
        \\synwordcount=1
        \\idxfilesize={d}
        \\idxoffsetbits=64
        \\bookname=XDXF 64-bit Dict
        \\sametypesequence=x
        \\
    ,
        .{idx_buf.items.len},
    );
    defer gpa.free(ifo_text);

    try fs_util.writeFile(gpa, ifo_path, ifo_text);
    try fs_util.writeFile(gpa, idx_path, idx_buf.items);
    try fs_util.writeFile(gpa, dz_path, dz_bytes);
    try fs_util.writeFile(gpa, syn_path, syn_buf.items);

    try importToDictDb(gpa, ifo_path, "xdxf64", out_db);

    var r = try dict_db.Reader.open(gpa, out_db);
    defer r.close();

    var meta = try r.readMeta();
    defer meta.deinit(gpa);
    try std.testing.expectEqualStrings("XDXF 64-bit Dict", meta.title);
    try std.testing.expectEqualStrings("stardict", meta.source_format);
    try std.testing.expectEqual(@as(i64, 1), meta.entry_count);
    try std.testing.expectEqual(@as(i64, 2), meta.headword_count);

    const hits = try r.lookupExact("serendipitous");
    defer {
        for (hits) |*h| @constCast(h).deinit(gpa);
        gpa.free(hits);
    }
    try std.testing.expectEqual(@as(usize, 1), hits.len);
    try std.testing.expect(std.mem.startsWith(u8, hits[0].snippet, "Finding valuable things by chance."));

    var art = (try r.getArticle(hits[0].article_id)).?;
    defer art.deinit(gpa);
    try std.testing.expect(std.mem.indexOf(u8, art.html, "<a href=\"entry://luck\">luck</a>") != null);
    try std.testing.expect(std.mem.indexOf(u8, art.html, "<div class=\"sd-hw\">Serendipity</div>") != null);
}

test "stardict importer auto-detects sibling <stem>.css next to .ifo" {
    const gpa = std.testing.allocator;
    const base_dir = "/tmp/thedict_stardict_css_test";
    const ifo_path = base_dir ++ "/webster1913.ifo";
    const idx_path = base_dir ++ "/webster1913.idx";
    const dict_path = base_dir ++ "/webster1913.dict";
    const css_path = base_dir ++ "/webster1913.css";
    const out_db = base_dir ++ "/webster1913.thedict";

    defer {
        fs_util.removeFile(gpa, ifo_path);
        fs_util.removeFile(gpa, idx_path);
        fs_util.removeFile(gpa, dict_path);
        fs_util.removeFile(gpa, css_path);
        fs_util.removeFile(gpa, out_db);
        fs_util.removeDir(gpa, base_dir);
    }

    try fs_util.mkdirAll(gpa, base_dir);

    const rec = "<div class=\"hw\">Webster</div><p>A dictionary.</p>";
    var idx_buf: std.ArrayList(u8) = .empty;
    defer idx_buf.deinit(gpa);
    try idx_buf.appendSlice(gpa, "Webster");
    try idx_buf.append(gpa, 0);
    try appendBe32(&idx_buf, gpa, 0);
    try appendBe32(&idx_buf, gpa, @intCast(rec.len));

    const ifo_text = try std.fmt.allocPrint(
        gpa,
        \\StarDict's dict ifo file
        \\version=2.4.2
        \\wordcount=1
        \\idxfilesize={d}
        \\bookname=Webster 1913
        \\sametypesequence=h
        \\
    ,
        .{idx_buf.items.len},
    );
    defer gpa.free(ifo_text);

    const css_body = ".hw { font-family: Georgia, serif; font-size: 1.4em; }\n";
    try fs_util.writeFile(gpa, ifo_path, ifo_text);
    try fs_util.writeFile(gpa, idx_path, idx_buf.items);
    try fs_util.writeFile(gpa, dict_path, rec);
    try fs_util.writeFile(gpa, css_path, css_body);

    try importToDictDb(gpa, ifo_path, "webster1913", out_db);

    var r = try dict_db.Reader.open(gpa, out_db);
    defer r.close();

    var meta = try r.readMeta();
    defer meta.deinit(gpa);
    try std.testing.expect(meta.has_css);

    const combined_css = try r.getAllCss();
    defer gpa.free(combined_css);
    try std.testing.expect(std.mem.indexOf(u8, combined_css, ".hw { font-family: Georgia, serif;") != null);
}
