const std = @import("std");
const Allocator = std.mem.Allocator;
const flate = std.compress.flate;
const compress = @import("../compress.zig");
const dict_db = @import("../dict_db.zig");
const text = @import("../text.zig");
const fs_util = @import("../fs_util.zig");

const c = struct {
    pub const FILE = opaque {};
    pub extern "c" fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*FILE;
    pub extern "c" fn fclose(stream: *FILE) c_int;
    pub extern "c" fn fread(ptr: [*]u8, size: usize, nmemb: usize, stream: *FILE) usize;
};

pub const Error = error{
    InvalidDsl,
    UnsupportedEncoding,
    DecompressionFailed,
    LineTooLong,
    FileNotFound,
    IoFailed,
    FileTooLarge,
    OutOfMemory,
};

pub const MAX_HW_VARIANTS: usize = 16;
const MAX_LINE_BYTES: usize = 16 * 1024 * 1024;
const MAX_COMPRESSED_DSL_BYTES: usize = 256 * 1024 * 1024;
const READ_CHUNK_BYTES: usize = 64 * 1024;

const Encoding = enum {
    utf8,
    utf16le,
    utf16be,
};

const DslMeta = struct {
    name: []u8,
    index_language: []u8,
    contents_language: []u8,
    icon_file: []u8,

    fn initEmpty(allocator: Allocator) !DslMeta {
        const name = try allocator.dupe(u8, "");
        errdefer allocator.free(name);
        const idx_lang = try allocator.dupe(u8, "");
        errdefer allocator.free(idx_lang);
        const cnt_lang = try allocator.dupe(u8, "");
        errdefer allocator.free(cnt_lang);
        const icon = try allocator.dupe(u8, "");
        return .{
            .name = name,
            .index_language = idx_lang,
            .contents_language = cnt_lang,
            .icon_file = icon,
        };
    }

    fn deinit(self: *DslMeta, allocator: Allocator) void {
        allocator.free(self.name);
        allocator.free(self.index_language);
        allocator.free(self.contents_language);
        allocator.free(self.icon_file);
        self.* = undefined;
    }
};

/// Return the base dictionary stem for a `.dsl` or `.dsl.dz` path.
pub fn dslStem(path: []const u8) []const u8 {
    const base = std.fs.path.basename(path);
    if (base.len > 7 and text.endsWithIgnoreCase(base, ".dsl.dz")) {
        return base[0 .. base.len - 7];
    }
    if (base.len > 4 and text.endsWithIgnoreCase(base, ".dsl")) {
        return base[0 .. base.len - 4];
    }
    return fs_util.fileStem(path);
}

const GzipState = struct {
    compressed: []u8,
    window: []u8,
    in_reader: std.Io.Reader,
    dec: flate.Decompress,

    fn create(allocator: Allocator, compressed: []u8) !*GzipState {
        const state = try allocator.create(GzipState);
        errdefer allocator.destroy(state);

        const window = try allocator.alloc(u8, flate.max_window_len);
        errdefer allocator.free(window);

        state.compressed = compressed;
        state.window = window;
        state.in_reader = .fixed(state.compressed);
        state.dec = flate.Decompress.init(&state.in_reader, .gzip, state.window);
        return state;
    }

    fn destroy(self: *GzipState, allocator: Allocator) void {
        allocator.free(self.window);
        allocator.free(self.compressed);
        allocator.destroy(self);
    }
};

const ByteSource = union(enum) {
    file: *c.FILE,
    gzip: *GzipState,

    fn open(allocator: Allocator, path: []const u8) !ByteSource {
        const zpath = try fs_util.dupeZ(allocator, path);
        defer allocator.free(zpath);

        const f = c.fopen(zpath.ptr, "rb") orelse return error.FileNotFound;
        var magic: [2]u8 = .{ 0, 0 };
        const n = c.fread(&magic, 1, 2, f);
        _ = c.fclose(f);

        const is_gzip = (n == 2 and magic[0] == 0x1f and magic[1] == 0x8b) or
            text.endsWithIgnoreCase(path, ".dz") or
            text.endsWithIgnoreCase(path, ".gz");

        if (is_gzip) {
            const comp = try fs_util.readFileAlloc(allocator, path, MAX_COMPRESSED_DSL_BYTES);
            errdefer allocator.free(comp);
            const state = try GzipState.create(allocator, comp);
            return .{ .gzip = state };
        }

        const rf = c.fopen(zpath.ptr, "rb") orelse return error.FileNotFound;
        return .{ .file = rf };
    }

    fn deinit(self: *ByteSource, allocator: Allocator) void {
        switch (self.*) {
            .file => |f| _ = c.fclose(f),
            .gzip => |g| g.destroy(allocator),
        }
        self.* = undefined;
    }

    fn read(self: *ByteSource, dst: []u8) !usize {
        return switch (self.*) {
            .file => |f| c.fread(dst.ptr, 1, dst.len, f),
            .gzip => |g| g.dec.reader.readSliceShort(dst) catch return error.DecompressionFailed,
        };
    }
};

/// Streaming line reader for UTF-8, UTF-16LE, and UTF-16BE `.dsl` / `.dsl.dz` files.
const DslLineReader = struct {
    allocator: Allocator,
    source: ByteSource,
    encoding: Encoding,
    buf: []u8,
    pos: usize = 0,
    len: usize = 0,
    eof: bool = false,
    pending_cr: bool = false,

    fn open(allocator: Allocator, path: []const u8) !DslLineReader {
        var source = try ByteSource.open(allocator, path);
        errdefer source.deinit(allocator);

        const buf = try allocator.alloc(u8, READ_CHUNK_BYTES);
        errdefer allocator.free(buf);

        var r = DslLineReader{
            .allocator = allocator,
            .source = source,
            .encoding = .utf8,
            .buf = buf,
        };

        // Prime initial buffer to detect BOM
        try r.refill();
        if (r.len >= 3 and r.buf[0] == 0xEF and r.buf[1] == 0xBB and r.buf[2] == 0xBF) {
            r.encoding = .utf8;
            r.pos = 3;
        } else if (r.len >= 2 and r.buf[0] == 0xFF and r.buf[1] == 0xFE) {
            r.encoding = .utf16le;
            r.pos = 2;
        } else if (r.len >= 2 and r.buf[0] == 0xFE and r.buf[1] == 0xFF) {
            r.encoding = .utf16be;
            r.pos = 2;
        } else {
            r.encoding = .utf8;
        }

        return r;
    }

    fn deinit(self: *DslLineReader) void {
        self.allocator.free(self.buf);
        self.source.deinit(self.allocator);
        self.* = undefined;
    }

    fn refill(self: *DslLineReader) !void {
        if (self.eof) return;
        const rem = self.len - self.pos;
        if (rem > 0 and self.pos > 0) {
            std.mem.copyForwards(u8, self.buf[0..rem], self.buf[self.pos..self.len]);
        }
        self.pos = 0;
        self.len = rem;

        while (self.len < self.buf.len) {
            const n = try self.source.read(self.buf[self.len..]);
            if (n == 0) {
                self.eof = true;
                break;
            }
            self.len += n;
            // For streaming, one chunk is enough to proceed
            if (self.len >= 4) break;
        }
    }

    fn nextByte(self: *DslLineReader) !?u8 {
        if (self.pos >= self.len) {
            try self.refill();
            if (self.pos >= self.len) return null;
        }
        const b = self.buf[self.pos];
        self.pos += 1;
        return b;
    }

    fn nextU16(self: *DslLineReader) !?u16 {
        if (self.len - self.pos < 2) {
            try self.refill();
            if (self.len - self.pos < 2) return null;
        }
        const b0 = self.buf[self.pos];
        const b1 = self.buf[self.pos + 1];
        self.pos += 2;
        return switch (self.encoding) {
            .utf16le => (@as(u16, b1) << 8) | b0,
            .utf16be => (@as(u16, b0) << 8) | b1,
            .utf8 => unreachable,
        };
    }

    /// Read the next line (normalized without trailing `\r`/`\n`) as valid UTF-8 into `out`.
    /// Returns `false` on EOF.
    fn nextLine(self: *DslLineReader, out: *std.ArrayList(u8)) !bool {
        out.clearRetainingCapacity();

        if (self.encoding == .utf8) {
            var read_any = false;
            while (true) {
                const b_opt = try self.nextByte();
                if (b_opt == null) {
                    if (!read_any) return false;
                    break;
                }
                const b = b_opt.?;
                if (self.pending_cr) {
                    self.pending_cr = false;
                    if (b == '\n') continue;
                }
                read_any = true;
                if (b == '\n') break;
                if (b == '\r') {
                    self.pending_cr = true;
                    break;
                }
                if (out.items.len >= MAX_LINE_BYTES) return error.LineTooLong;
                try out.append(self.allocator, b);
            }
            if (!std.unicode.utf8ValidateSlice(out.items)) {
                return error.UnsupportedEncoding;
            }
            return true;
        }

        // UTF-16LE / UTF-16BE
        var read_any = false;
        while (true) {
            const u_opt = try self.nextU16();
            if (u_opt == null) {
                if (!read_any) return false;
                break;
            }
            const unit = u_opt.?;
            if (self.pending_cr) {
                self.pending_cr = false;
                if (unit == '\n') continue;
            }
            read_any = true;
            if (unit == '\n') break;
            if (unit == '\r') {
                self.pending_cr = true;
                break;
            }

            var cp: u21 = undefined;
            if (unit >= 0xD800 and unit <= 0xDBFF) {
                // High surrogate
                if (try self.nextU16()) |low| {
                    if (low >= 0xDC00 and low <= 0xDFFF) {
                        cp = 0x10000 + ((@as(u21, unit - 0xD800) << 10) | @as(u21, low - 0xDC00));
                    } else {
                        cp = 0xFFFD;
                    }
                } else {
                    cp = 0xFFFD;
                }
            } else if (unit >= 0xDC00 and unit <= 0xDFFF) {
                cp = 0xFFFD;
            } else {
                cp = @intCast(unit);
            }

            var enc_buf: [4]u8 = undefined;
            const enc_len = std.unicode.utf8Encode(cp, &enc_buf) catch continue;
            if (out.items.len + enc_len > MAX_LINE_BYTES) return error.LineTooLong;
            try out.appendSlice(self.allocator, enc_buf[0..enc_len]);
        }
        return true;
    }
};

/// Import an ABBYY Lingvo DSL dictionary (`.dsl` or `.dsl.dz`, plus optional `.ann`,
/// `_abrv.dsl`, `.bmp`/`.png` icon, and sibling media resources) into a `.thedict` SQLite DB.
pub fn importToDictDb(
    allocator: Allocator,
    dsl_path: []const u8,
    dict_id: []const u8,
    out_db_path: []const u8,
) !void {
    const base_dir = std.fs.path.dirname(dsl_path) orelse ".";
    const stem = dslStem(dsl_path);

    // Load optional companion `_abrv.dsl` / `_abrv.dsl.dz`
    var abrv_map = std.StringHashMap([]u8).init(allocator);
    defer {
        var it = abrv_map.iterator();
        while (it.next()) |e| {
            allocator.free(e.key_ptr.*);
            allocator.free(e.value_ptr.*);
        }
        abrv_map.deinit();
    }
    try loadCompanionAbbreviations(allocator, base_dir, stem, &abrv_map);

    // Load optional companion `.ann` description
    const ann_desc = try loadCompanionAnnotation(allocator, base_dir, stem);
    defer if (ann_desc) |d| allocator.free(d);

    var reader = try DslLineReader.open(allocator, dsl_path);
    defer reader.deinit();

    var writer = try dict_db.Writer.create(allocator, out_db_path);
    defer writer.deinit();

    var meta = try DslMeta.initEmpty(allocator);
    defer meta.deinit(allocator);

    var referenced_media = std.StringHashMap(void).init(allocator);
    defer {
        var it = referenced_media.keyIterator();
        while (it.next()) |k| allocator.free(k.*);
        referenced_media.deinit();
    }

    var line_buf: std.ArrayList(u8) = .empty;
    defer line_buf.deinit(allocator);

    var headwords: std.ArrayList([]u8) = .empty;
    defer {
        for (headwords.items) |hw| allocator.free(hw);
        headwords.deinit(allocator);
    }

    var body_lines: std.ArrayList([]u8) = .empty;
    defer {
        for (body_lines.items) |bl| allocator.free(bl);
        body_lines.deinit(allocator);
    }

    var in_header = true;
    var in_body = false;

    while (try reader.nextLine(&line_buf)) {
        const line = line_buf.items;

        if (in_header) {
            const trimmed = std.mem.trim(u8, line, " \t");
            if (trimmed.len == 0) continue;
            if (trimmed[0] == '#') {
                try parseHeaderDirective(allocator, trimmed, &meta);
                continue;
            }
            in_header = false;
        }

        // Blank line flushes an active article
        if (std.mem.trim(u8, line, " \t").len == 0) {
            if (headwords.items.len > 0 and body_lines.items.len > 0) {
                try flushArticle(allocator, &writer, headwords.items, body_lines.items, &abrv_map, &referenced_media);
                clearOwnedList(allocator, &headwords);
                clearOwnedList(allocator, &body_lines);
                in_body = false;
            }
            continue;
        }

        const is_indented = (line[0] == ' ' or line[0] == '\t');
        if (is_indented) {
            if (headwords.items.len == 0) continue;
            in_body = true;
            try body_lines.append(allocator, try allocator.dupe(u8, line));
        } else {
            // Non-indented line: if we were reading a body, flush previous article first
            if (in_body) {
                if (headwords.items.len > 0 and body_lines.items.len > 0) {
                    try flushArticle(allocator, &writer, headwords.items, body_lines.items, &abrv_map, &referenced_media);
                }
                clearOwnedList(allocator, &headwords);
                clearOwnedList(allocator, &body_lines);
                in_body = false;
            }
            try headwords.append(allocator, try allocator.dupe(u8, line));
        }
    }

    if (headwords.items.len > 0 and body_lines.items.len > 0) {
        try flushArticle(allocator, &writer, headwords.items, body_lines.items, &abrv_map, &referenced_media);
    }

    // Import companion icon & media resources
    try importCompanionResources(allocator, base_dir, stem, meta.icon_file, &referenced_media, &writer);

    if (meta.index_language.len > 0) {
        try writer.setMeta("index_language", meta.index_language);
    }
    if (meta.contents_language.len > 0) {
        try writer.setMeta("contents_language", meta.contents_language);
    }

    const title = if (meta.name.len > 0) meta.name else stem;
    const short_title = text.makeShortTitle(title, 24);
    const description = ann_desc orelse "";
    try writer.finish(dict_id, title, short_title, description, "dsl");
}

fn clearOwnedList(allocator: Allocator, list: *std.ArrayList([]u8)) void {
    for (list.items) |item| allocator.free(item);
    list.clearRetainingCapacity();
}

fn parseHeaderDirective(allocator: Allocator, line: []const u8, meta: *DslMeta) !void {
    if (text.startsWithIgnoreCase(line, "#NAME")) {
        const val = extractDirectiveValue(line["#NAME".len..]);
        if (val.len > 0) {
            const next = try allocator.dupe(u8, val);
            allocator.free(meta.name);
            meta.name = next;
        }
    } else if (text.startsWithIgnoreCase(line, "#INDEX_LANGUAGE")) {
        const val = extractDirectiveValue(line["#INDEX_LANGUAGE".len..]);
        if (val.len > 0) {
            const next = try allocator.dupe(u8, val);
            allocator.free(meta.index_language);
            meta.index_language = next;
        }
    } else if (text.startsWithIgnoreCase(line, "#CONTENTS_LANGUAGE")) {
        const val = extractDirectiveValue(line["#CONTENTS_LANGUAGE".len..]);
        if (val.len > 0) {
            const next = try allocator.dupe(u8, val);
            allocator.free(meta.contents_language);
            meta.contents_language = next;
        }
    } else if (text.startsWithIgnoreCase(line, "#ICON_FILE")) {
        const val = extractDirectiveValue(line["#ICON_FILE".len..]);
        if (val.len > 0) {
            const next = try allocator.dupe(u8, val);
            allocator.free(meta.icon_file);
            meta.icon_file = next;
        }
    }
}

fn extractDirectiveValue(rest: []const u8) []const u8 {
    const trimmed = std.mem.trim(u8, rest, " \t\r\n");
    if (trimmed.len >= 2 and trimmed[0] == '"' and trimmed[trimmed.len - 1] == '"') {
        return trimmed[1 .. trimmed.len - 1];
    }
    return trimmed;
}

fn loadCompanionAnnotation(allocator: Allocator, base_dir: []const u8, stem: []const u8) !?[]u8 {
    const ann_name = try std.fmt.allocPrint(allocator, "{s}.ann", .{stem});
    defer allocator.free(ann_name);
    const ann_path = try fs_util.joinPath(allocator, base_dir, ann_name);
    defer allocator.free(ann_path);

    if (!fs_util.fileExists(allocator, ann_path)) return null;

    var r = DslLineReader.open(allocator, ann_path) catch return null;
    defer r.deinit();

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var line_buf: std.ArrayList(u8) = .empty;
    defer line_buf.deinit(allocator);

    while (r.nextLine(&line_buf) catch false) {
        const trimmed = std.mem.trim(u8, line_buf.items, " \t");
        if (trimmed.len == 0) continue;
        if (out.items.len > 0) try out.append(allocator, '\n');
        try out.appendSlice(allocator, trimmed);
        if (out.items.len >= 16 * 1024) break;
    }

    if (out.items.len == 0) {
        out.deinit(allocator);
        return null;
    }
    return try out.toOwnedSlice(allocator);
}

fn loadCompanionAbbreviations(
    allocator: Allocator,
    base_dir: []const u8,
    stem: []const u8,
    abrv_map: *std.StringHashMap([]u8),
) !void {
    const candidates = [_][]const u8{ "_abrv.dsl", "_abrv.dsl.dz" };
    for (candidates) |suffix| {
        const fname = try std.fmt.allocPrint(allocator, "{s}{s}", .{ stem, suffix });
        defer allocator.free(fname);
        const full_path = try fs_util.joinPath(allocator, base_dir, fname);
        defer allocator.free(full_path);

        if (!fs_util.fileExists(allocator, full_path)) continue;

        var r = DslLineReader.open(allocator, full_path) catch continue;
        defer r.deinit();

        var line_buf: std.ArrayList(u8) = .empty;
        defer line_buf.deinit(allocator);

        var cur_keys: std.ArrayList([]u8) = .empty;
        defer {
            for (cur_keys.items) |k| allocator.free(k);
            cur_keys.deinit(allocator);
        }

        var in_header = true;
        var saw_body = false;

        while (r.nextLine(&line_buf) catch false) {
            const line = line_buf.items;
            if (in_header) {
                const trimmed = std.mem.trim(u8, line, " \t");
                if (trimmed.len == 0 or trimmed[0] == '#') continue;
                in_header = false;
            }
            if (std.mem.trim(u8, line, " \t").len == 0) {
                clearOwnedList(allocator, &cur_keys);
                saw_body = false;
                continue;
            }
            if (line[0] == ' ' or line[0] == '\t') {
                saw_body = true;
                const val_plain = try stripDslMarkupPlain(allocator, std.mem.trim(u8, line, " \t"));
                defer allocator.free(val_plain);
                if (val_plain.len == 0) continue;

                for (cur_keys.items) |key| {
                    if (!abrv_map.contains(key)) {
                        const k_dup = try allocator.dupe(u8, key);
                        errdefer allocator.free(k_dup);
                        const v_dup = try allocator.dupe(u8, val_plain);
                        errdefer allocator.free(v_dup);
                        try abrv_map.put(k_dup, v_dup);
                    }
                }
            } else {
                if (saw_body) {
                    clearOwnedList(allocator, &cur_keys);
                    saw_body = false;
                }
                const unesc = try unescapeDsl(allocator, std.mem.trim(u8, line, " \t"));
                if (unesc.len > 0) {
                    try cur_keys.append(allocator, unesc);
                } else {
                    allocator.free(unesc);
                }
            }
        }
        return;
    }
}

fn importCompanionResources(
    allocator: Allocator,
    base_dir: []const u8,
    stem: []const u8,
    icon_file: []const u8,
    referenced_media: *const std.StringHashMap(void),
    writer: *dict_db.Writer,
) !void {
    // 1. Companion `<stem>.dsl.files/` and `res/` directories
    const dsl_files_name = try std.fmt.allocPrint(allocator, "{s}.dsl.files", .{stem});
    defer allocator.free(dsl_files_name);

    const media_dirs = [_][]const u8{ dsl_files_name, "res" };
    for (media_dirs) |sub| {
        const dir_path = try fs_util.joinPath(allocator, base_dir, sub);
        defer allocator.free(dir_path);

        const files = try fs_util.listFilesRecursive(allocator, dir_path);
        defer {
            for (files) |*rf| rf.deinit(allocator);
            allocator.free(files);
        }
        for (files) |rf| {
            const data = fs_util.readFileAlloc(allocator, rf.full_path, 32 * 1024 * 1024) catch continue;
            defer allocator.free(data);
            try writer.addResource(rf.rel_path, null, data);
        }
    }

    // 2. Icon from `#ICON_FILE`, or sibling `<stem>.bmp` / `<stem>.png`
    if (icon_file.len > 0 and isSafeRelPath(icon_file)) {
        const icon_path = try fs_util.joinPath(allocator, base_dir, icon_file);
        defer allocator.free(icon_path);
        if (fs_util.readFileAlloc(allocator, icon_path, 4 * 1024 * 1024)) |data| {
            defer allocator.free(data);
            try writer.addResource(icon_file, null, data);
        } else |_| {}
    } else {
        const icon_exts = [_][]const u8{ ".png", ".bmp" };
        for (icon_exts) |ext| {
            const fname = try std.fmt.allocPrint(allocator, "{s}{s}", .{ stem, ext });
            defer allocator.free(fname);
            const icon_path = try fs_util.joinPath(allocator, base_dir, fname);
            defer allocator.free(icon_path);
            if (fs_util.fileExists(allocator, icon_path)) {
                if (fs_util.readFileAlloc(allocator, icon_path, 4 * 1024 * 1024)) |data| {
                    defer allocator.free(data);
                    try writer.addResource(fname, null, data);
                    break;
                } else |_| {}
            }
        }
    }

    // 3. Sibling media files explicitly referenced by `[s]...[/s]`
    var it = referenced_media.keyIterator();
    while (it.next()) |key_ptr| {
        const rel = key_ptr.*;
        if (!isSafeRelPath(rel)) continue;
        const cand = try fs_util.joinPath(allocator, base_dir, rel);
        defer allocator.free(cand);
        if (!fs_util.fileExists(allocator, cand)) continue;
        const data = fs_util.readFileAlloc(allocator, cand, 32 * 1024 * 1024) catch continue;
        defer allocator.free(data);
        try writer.addResource(rel, null, data);
    }
}

fn isSafeRelPath(p: []const u8) bool {
    if (p.len == 0) return false;
    if (p[0] == '/' or p[0] == '\\') return false;
    if (std.mem.indexOf(u8, p, "..") != null) return false;
    return true;
}

fn flushArticle(
    allocator: Allocator,
    writer: *dict_db.Writer,
    raw_headwords: []const []u8,
    body_lines: []const []u8,
    abrv_map: *const std.StringHashMap([]u8),
    referenced_media: *std.StringHashMap(void),
) !void {
    var expanded: std.ArrayList([]u8) = .empty;
    defer {
        for (expanded.items) |h| allocator.free(h);
        expanded.deinit(allocator);
    }

    for (raw_headwords) |raw_hw| {
        const variants = try expandHeadwordVariants(allocator, raw_hw);
        defer {
            for (variants) |v| allocator.free(v);
            allocator.free(variants);
        }
        for (variants) |v| {
            try appendUniqueString(allocator, &expanded, v);
        }
    }

    if (expanded.items.len == 0) return;
    const primary_hw = expanded.items[0];

    var subentries: std.ArrayList([]u8) = .empty;
    defer {
        for (subentries.items) |s| allocator.free(s);
        subentries.deinit(allocator);
    }

    const html = try formatBodyToHtml(
        allocator,
        body_lines,
        primary_hw,
        abrv_map,
        referenced_media,
        &subentries,
    );
    defer allocator.free(html);

    const trimmed_html = std.mem.trim(u8, html, " \t\r\n");
    if (trimmed_html.len == 0) return;

    const article_id = try writer.addArticle(trimmed_html, primary_hw);
    try writer.addHeadword(primary_hw, article_id, .primary);
    for (expanded.items[1..]) |alias_hw| {
        try writer.addHeadword(alias_hw, article_id, .alias);
    }

    for (subentries.items) |sub_raw| {
        const sub_variants = try expandHeadwordVariants(allocator, sub_raw);
        defer {
            for (sub_variants) |v| allocator.free(v);
            allocator.free(sub_variants);
        }
        for (sub_variants) |v| {
            try writer.addHeadword(v, article_id, .alias);
        }
    }
}

fn appendUniqueString(allocator: Allocator, list: *std.ArrayList([]u8), s: []const u8) !void {
    const trimmed = std.mem.trim(u8, s, " \t\r\n");
    if (trimmed.len == 0) return;
    for (list.items) |existing| {
        if (std.mem.eql(u8, existing, trimmed)) return;
    }
    try list.append(allocator, try allocator.dupe(u8, trimmed));
}

const HwSegmentKind = enum {
    literal,
    unsorted,
    optional,
};

const HwSegment = struct {
    kind: HwSegmentKind,
    text: []u8,
};

/// Expand a DSL headword line handling `{{comments}}`, `\` escapes, `{unsorted}` parts,
/// and `(optional)` alternatives (capped at `MAX_HW_VARIANTS`).
/// The first returned entry is the canonical display form.
pub fn expandHeadwordVariants(allocator: Allocator, raw_line: []const u8) ![][]u8 {
    const no_comments = try stripDslComments(allocator, raw_line);
    defer allocator.free(no_comments);

    var segments: std.ArrayList(HwSegment) = .empty;
    defer {
        for (segments.items) |seg| allocator.free(seg.text);
        segments.deinit(allocator);
    }

    var lit: std.ArrayList(u8) = .empty;
    defer lit.deinit(allocator);

    var i: usize = 0;
    while (i < no_comments.len) {
        const ch = no_comments[i];
        if (ch == '\\' and i + 1 < no_comments.len) {
            try lit.append(allocator, no_comments[i + 1]);
            i += 2;
            continue;
        }
        if (ch == '{') {
            if (findUnescapedClose(no_comments, i + 1, '}')) |close| {
                if (lit.items.len > 0) {
                    try segments.append(allocator, .{ .kind = .literal, .text = try lit.toOwnedSlice(allocator) });
                }
                const inner = try unescapeDsl(allocator, no_comments[i + 1 .. close]);
                try segments.append(allocator, .{ .kind = .unsorted, .text = inner });
                i = close + 1;
                continue;
            }
        }
        if (ch == '(') {
            if (findUnescapedClose(no_comments, i + 1, ')')) |close| {
                if (lit.items.len > 0) {
                    try segments.append(allocator, .{ .kind = .literal, .text = try lit.toOwnedSlice(allocator) });
                }
                const inner = try unescapeDsl(allocator, no_comments[i + 1 .. close]);
                try segments.append(allocator, .{ .kind = .optional, .text = inner });
                i = close + 1;
                continue;
            }
        }
        try lit.append(allocator, ch);
        i += 1;
    }
    if (lit.items.len > 0) {
        try segments.append(allocator, .{ .kind = .literal, .text = try lit.toOwnedSlice(allocator) });
    }

    // Count optional groups and check for unsorted parts
    var opt_count: usize = 0;
    var has_unsorted = false;
    for (segments.items) |seg| {
        if (seg.kind == .optional) opt_count += 1;
        if (seg.kind == .unsorted) has_unsorted = true;
    }

    // Cap optional expansion to at most 4 groups (2^4 = 16 variants)
    const active_opts: usize = @min(opt_count, 4);
    const total_masks: usize = @as(usize, 1) << @intCast(active_opts);

    var results: std.ArrayList([]u8) = .empty;
    errdefer {
        for (results.items) |r| allocator.free(r);
        results.deinit(allocator);
    }

    // Generate full forms first (all optional parts included first so results[0] is canonical)
    var step: usize = 0;
    while (step < total_masks and results.items.len < MAX_HW_VARIANTS) : (step += 1) {
        const mask = (total_masks - 1) - step;
        const built = try buildHeadwordMask(allocator, segments.items, mask, true);
        defer allocator.free(built);
        try appendUniqueString(allocator, &results, built);
    }

    // If `{unsorted}` segments were present, also emit variants with `{...}` omitted
    if (has_unsorted) {
        var ustep: usize = 0;
        while (ustep < total_masks and results.items.len < MAX_HW_VARIANTS) : (ustep += 1) {
            const mask = (total_masks - 1) - ustep;
            const built = try buildHeadwordMask(allocator, segments.items, mask, false);
            defer allocator.free(built);
            try appendUniqueString(allocator, &results, built);
        }
    }

    return try results.toOwnedSlice(allocator);
}

fn buildHeadwordMask(
    allocator: Allocator,
    segments: []const HwSegment,
    opt_mask: usize,
    include_unsorted: bool,
) ![]u8 {
    var raw: std.ArrayList(u8) = .empty;
    defer raw.deinit(allocator);

    var opt_idx: usize = 0;
    for (segments) |seg| {
        switch (seg.kind) {
            .literal => try raw.appendSlice(allocator, seg.text),
            .unsorted => if (include_unsorted) try raw.appendSlice(allocator, seg.text),
            .optional => {
                const include = if (opt_idx < 4)
                    ((opt_mask >> @intCast(opt_idx)) & 1) != 0
                else
                    true;
                opt_idx += 1;
                if (include) {
                    // Strip nested `{}` inside optional groups if any
                    for (seg.text) |c_ch| {
                        if (c_ch == '{' or c_ch == '}') continue;
                        try raw.append(allocator, c_ch);
                    }
                }
            },
        }
    }

    // Collapse repeated spaces and trim
    var clean: std.ArrayList(u8) = .empty;
    errdefer clean.deinit(allocator);
    var prev_space = true;
    for (raw.items) |ch| {
        if (ch == ' ' or ch == '\t') {
            if (!prev_space) {
                try clean.append(allocator, ' ');
                prev_space = true;
            }
        } else {
            try clean.append(allocator, ch);
            prev_space = false;
        }
    }
    while (clean.items.len > 0 and clean.items[clean.items.len - 1] == ' ') {
        _ = clean.pop();
    }
    return try clean.toOwnedSlice(allocator);
}

fn findUnescapedClose(s: []const u8, start: usize, close_ch: u8) ?usize {
    var i = start;
    while (i < s.len) {
        if (s[i] == '\\' and i + 1 < s.len) {
            i += 2;
            continue;
        }
        if (s[i] == close_ch) return i;
        i += 1;
    }
    return null;
}

fn stripDslComments(allocator: Allocator, input: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var i: usize = 0;
    while (i < input.len) {
        if (input[i] == '\\' and i + 1 < input.len) {
            try out.append(allocator, input[i]);
            try out.append(allocator, input[i + 1]);
            i += 2;
            continue;
        }
        if (i + 1 < input.len and input[i] == '{' and input[i + 1] == '{') {
            if (std.mem.indexOfPos(u8, input, i + 2, "}}")) |end| {
                i = end + 2;
                continue;
            } else {
                break;
            }
        }
        try out.append(allocator, input[i]);
        i += 1;
    }
    return try out.toOwnedSlice(allocator);
}

fn unescapeDsl(allocator: Allocator, input: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var i: usize = 0;
    while (i < input.len) {
        if (input[i] == '\\' and i + 1 < input.len) {
            try out.append(allocator, input[i + 1]);
            i += 2;
        } else {
            try out.append(allocator, input[i]);
            i += 1;
        }
    }
    return try out.toOwnedSlice(allocator);
}

fn stripDslMarkupPlain(allocator: Allocator, input: []const u8) ![]u8 {
    const no_comments = try stripDslComments(allocator, input);
    defer allocator.free(no_comments);

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var i: usize = 0;
    while (i < no_comments.len) {
        if (no_comments[i] == '\\' and i + 1 < no_comments.len) {
            try out.append(allocator, no_comments[i + 1]);
            i += 2;
            continue;
        }
        if (no_comments[i] == '[') {
            if (findUnescapedClose(no_comments, i + 1, ']')) |end| {
                i = end + 1;
                continue;
            }
        }
        try out.append(allocator, no_comments[i]);
        i += 1;
    }
    const trimmed = std.mem.trim(u8, out.items, " \t\r\n");
    const res = try allocator.dupe(u8, trimmed);
    out.deinit(allocator);
    return res;
}

const TagKind = enum {
    b,
    i,
    u,
    sup,
    sub,
    stress,
    c,
    p,
    trn,
    ex,
    com,
    t,
    opt,
    lang,
    notrs,

    fn closeHtml(self: TagKind) []const u8 {
        return switch (self) {
            .b => "</b>",
            .i => "</i>",
            .u => "</u>",
            .sup => "</sup>",
            .sub => "</sub>",
            .t => "]</span>",
            .stress, .c, .p, .trn, .ex, .com, .opt, .lang, .notrs => "</span>",
        };
    }
};

/// Render DSL article body lines into semantic HTML.
pub fn formatBodyToHtml(
    allocator: Allocator,
    body_lines: []const []const u8,
    primary_headword: []const u8,
    abrv_map: ?*const std.StringHashMap([]u8),
    referenced_media: ?*std.StringHashMap(void),
    subentries_out: ?*std.ArrayList([]u8),
) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();
    const w = &out.writer;

    try w.writeAll("<div class=\"dsl-entry\">");

    var tag_stack: std.ArrayList(TagKind) = .empty;
    defer tag_stack.deinit(allocator);
    var in_m = false;
    var in_plain_line = false;

    for (body_lines) |raw_line| {
        const stripped = try stripDslComments(allocator, std.mem.trimStart(u8, raw_line, " \t"));
        defer allocator.free(stripped);

        const line = std.mem.trimEnd(u8, stripped, " \t\r\n");
        if (line.len == 0) continue;

        // Subentry line `@ ...` or closing `@`
        if (line[0] == '@') {
            try closeInlineTags(w, &tag_stack);
            if (in_m) {
                try w.writeAll("</div>");
                in_m = false;
            }
            if (in_plain_line) {
                try w.writeAll("</div>");
                in_plain_line = false;
            }
            const sub_text = std.mem.trim(u8, line[1..], " \t@");
            if (sub_text.len > 0) {
                const sub_plain = try unescapeDsl(allocator, sub_text);
                defer allocator.free(sub_plain);
                if (subentries_out) |subs| {
                    try subs.append(allocator, try allocator.dupe(u8, sub_text));
                }
                try w.writeAll("<div class=\"dsl-subentry\">");
                try text.writeHtmlEscaped(w, sub_plain);
                try w.writeAll("</div>");
            }
            continue;
        }

        const starts_with_m = startsWithMarginTag(line);
        if (!starts_with_m) {
            if (in_m) {
                try w.writeAll("<br>");
            } else {
                if (in_plain_line) {
                    try closeInlineTags(w, &tag_stack);
                    try w.writeAll("</div>");
                }
                try w.writeAll("<div class=\"dsl-line\">");
                in_plain_line = true;
            }
        } else if (in_plain_line) {
            try closeInlineTags(w, &tag_stack);
            try w.writeAll("</div>");
            in_plain_line = false;
        }

        try renderInlineDsl(
            allocator,
            w,
            line,
            primary_headword,
            abrv_map,
            referenced_media,
            &tag_stack,
            &in_m,
        );
    }

    try closeInlineTags(w, &tag_stack);
    if (in_m) try w.writeAll("</div>");
    if (in_plain_line) try w.writeAll("</div>");
    try w.writeAll("</div>");

    return try out.toOwnedSlice();
}

fn startsWithMarginTag(line: []const u8) bool {
    if (line.len >= 4 and line[0] == '[' and (line[1] == 'm' or line[1] == 'M') and
        line[2] >= '0' and line[2] <= '9' and line[3] == ']')
    {
        return true;
    }
    return false;
}

fn closeInlineTags(w: *std.Io.Writer, stack: *std.ArrayList(TagKind)) !void {
    while (stack.items.len > 0) {
        const top = stack.pop().?;
        try w.writeAll(top.closeHtml());
    }
}

fn closeMatchingTag(w: *std.Io.Writer, stack: *std.ArrayList(TagKind), target: TagKind) !void {
    var idx = stack.items.len;
    while (idx > 0) {
        idx -= 1;
        if (stack.items[idx] == target) {
            while (stack.items.len > idx) {
                const top = stack.pop().?;
                try w.writeAll(top.closeHtml());
            }
            return;
        }
    }
    // Stray closing tag: ignore safely
}

fn renderInlineDsl(
    allocator: Allocator,
    w: *std.Io.Writer,
    line: []const u8,
    primary_headword: []const u8,
    abrv_map: ?*const std.StringHashMap([]u8),
    referenced_media: ?*std.StringHashMap(void),
    stack: *std.ArrayList(TagKind),
    in_m: *bool,
) !void {
    var i: usize = 0;
    while (i < line.len) {
        const ch = line[i];

        // Backslash escape
        if (ch == '\\' and i + 1 < line.len) {
            try text.writeHtmlEscaped(w, line[i + 1 .. i + 2]);
            i += 2;
            continue;
        }

        // Tilde -> primary headword substitution
        if (ch == '~') {
            try text.writeHtmlEscaped(w, primary_headword);
            i += 1;
            continue;
        }

        // Shorthand reference <<word>>
        if (ch == '<' and i + 1 < line.len and line[i + 1] == '<') {
            if (findRefClose(line, i + 2)) |end| {
                const inner_raw = line[i + 2 .. end];
                const target = try stripDslMarkupPlain(allocator, inner_raw);
                defer allocator.free(target);
                if (target.len > 0) {
                    try w.writeAll("<a class=\"dsl-ref\" href=\"entry://");
                    try text.writeHtmlEscaped(w, target);
                    try w.writeAll("\">");
                    try text.writeHtmlEscaped(w, target);
                    try w.writeAll("</a>");
                }
                i = end + 2;
                continue;
            }
        }

        // DSL tag [...]
        if (ch == '[') {
            if (findUnescapedClose(line, i + 1, ']')) |close| {
                const raw_tag = std.mem.trim(u8, line[i + 1 .. close], " \t");
                if (try handleDslTag(
                    allocator,
                    w,
                    line,
                    raw_tag,
                    close + 1,
                    abrv_map,
                    referenced_media,
                    stack,
                    in_m,
                )) |next_i| {
                    i = next_i;
                    continue;
                }
                // Unknown tag: emit literally (escaped)
                try text.writeHtmlEscaped(w, line[i .. close + 1]);
                i = close + 1;
                continue;
            }
        }

        try text.writeHtmlEscaped(w, line[i .. i + 1]);
        i += 1;
    }
}

fn findRefClose(line: []const u8, start: usize) ?usize {
    var i = start;
    while (i + 1 < line.len) {
        if (line[i] == '\\' and i + 1 < line.len) {
            i += 2;
            continue;
        }
        if (line[i] == '>' and line[i + 1] == '>') return i;
        i += 1;
    }
    return null;
}

fn handleDslTag(
    allocator: Allocator,
    w: *std.Io.Writer,
    line: []const u8,
    tag: []const u8,
    after_tag: usize,
    abrv_map: ?*const std.StringHashMap([]u8),
    referenced_media: ?*std.StringHashMap(void),
    stack: *std.ArrayList(TagKind),
    in_m: *bool,
) !?usize {
    if (tag.len == 0) return null;

    // Closing tags
    if (tag[0] == '/') {
        const name = std.mem.trim(u8, tag[1..], " \t");
        if (std.ascii.eqlIgnoreCase(name, "m")) {
            try closeInlineTags(w, stack);
            if (in_m.*) {
                try w.writeAll("</div>");
                in_m.* = false;
            }
            return after_tag;
        }
        const kind_opt: ?TagKind = if (std.ascii.eqlIgnoreCase(name, "b"))
            .b
        else if (std.ascii.eqlIgnoreCase(name, "i"))
            .i
        else if (std.ascii.eqlIgnoreCase(name, "u"))
            .u
        else if (std.ascii.eqlIgnoreCase(name, "sup"))
            .sup
        else if (std.ascii.eqlIgnoreCase(name, "sub"))
            .sub
        else if (std.mem.eql(u8, name, "'"))
            .stress
        else if (std.ascii.eqlIgnoreCase(name, "c"))
            .c
        else if (std.ascii.eqlIgnoreCase(name, "p"))
            .p
        else if (std.ascii.eqlIgnoreCase(name, "trn"))
            .trn
        else if (std.ascii.eqlIgnoreCase(name, "ex"))
            .ex
        else if (std.ascii.eqlIgnoreCase(name, "com"))
            .com
        else if (std.ascii.eqlIgnoreCase(name, "t"))
            .t
        else if (std.mem.eql(u8, name, "*"))
            .opt
        else if (std.ascii.eqlIgnoreCase(name, "lang"))
            .lang
        else if (std.ascii.eqlIgnoreCase(name, "!trs"))
            .notrs
        else if (std.ascii.eqlIgnoreCase(name, "ref") or
            std.ascii.eqlIgnoreCase(name, "url") or
            std.ascii.eqlIgnoreCase(name, "s"))
            return after_tag // stray closing tag for self-contained tags
        else
            null;

        if (kind_opt) |kind| {
            try closeMatchingTag(w, stack, kind);
            return after_tag;
        }
        return null;
    }

    // Margin tags [m0]..[m9]
    if (tag.len == 2 and (tag[0] == 'm' or tag[0] == 'M') and tag[1] >= '0' and tag[1] <= '9') {
        try closeInlineTags(w, stack);
        if (in_m.*) {
            try w.writeAll("</div>");
        }
        try w.print("<div class=\"dsl-m dsl-m{c}\">", .{tag[1]});
        in_m.* = true;
        return after_tag;
    }

    if (std.ascii.eqlIgnoreCase(tag, "br")) {
        try w.writeAll("<br>");
        return after_tag;
    }

    // Simple opening tags
    if (std.ascii.eqlIgnoreCase(tag, "b")) {
        try w.writeAll("<b>");
        try stack.append(allocator, .b);
        return after_tag;
    }
    if (std.ascii.eqlIgnoreCase(tag, "i")) {
        try w.writeAll("<i>");
        try stack.append(allocator, .i);
        return after_tag;
    }
    if (std.ascii.eqlIgnoreCase(tag, "u")) {
        try w.writeAll("<u>");
        try stack.append(allocator, .u);
        return after_tag;
    }
    if (std.ascii.eqlIgnoreCase(tag, "sup")) {
        try w.writeAll("<sup>");
        try stack.append(allocator, .sup);
        return after_tag;
    }
    if (std.ascii.eqlIgnoreCase(tag, "sub")) {
        try w.writeAll("<sub>");
        try stack.append(allocator, .sub);
        return after_tag;
    }
    if (std.mem.eql(u8, tag, "'")) {
        try w.writeAll("<span class=\"dsl-stress\">");
        try stack.append(allocator, .stress);
        return after_tag;
    }
    if (std.ascii.eqlIgnoreCase(tag, "trn")) {
        try w.writeAll("<span class=\"def dsl-trn\">");
        try stack.append(allocator, .trn);
        return after_tag;
    }
    if (std.ascii.eqlIgnoreCase(tag, "ex")) {
        try w.writeAll("<span class=\"dsl-ex\">");
        try stack.append(allocator, .ex);
        return after_tag;
    }
    if (std.ascii.eqlIgnoreCase(tag, "com")) {
        try w.writeAll("<span class=\"dsl-com\">");
        try stack.append(allocator, .com);
        return after_tag;
    }
    if (std.ascii.eqlIgnoreCase(tag, "t")) {
        try w.writeAll("<span class=\"dsl-t\">[");
        try stack.append(allocator, .t);
        return after_tag;
    }
    if (std.mem.eql(u8, tag, "*")) {
        try w.writeAll("<span class=\"dsl-opt\">");
        try stack.append(allocator, .opt);
        return after_tag;
    }
    if (std.ascii.eqlIgnoreCase(tag, "!trs")) {
        try w.writeAll("<span class=\"dsl-notrs\">");
        try stack.append(allocator, .notrs);
        return after_tag;
    }

    // Color tag [c] or [c color]
    if (std.ascii.eqlIgnoreCase(tag, "c")) {
        try w.writeAll("<span class=\"dsl-c\">");
        try stack.append(allocator, .c);
        return after_tag;
    }
    if (tag.len >= 3 and (tag[0] == 'c' or tag[0] == 'C') and tag[1] == ' ') {
        const color_raw = std.mem.trim(u8, tag[2..], " \t");
        if (sanitizeCssColor(color_raw)) |safe_color| {
            try w.writeAll("<span class=\"dsl-c\" style=\"color:");
            try w.writeAll(safe_color);
            try w.writeAll("\">");
        } else {
            try w.writeAll("<span class=\"dsl-c\">");
        }
        try stack.append(allocator, .c);
        return after_tag;
    }

    // Language tag [lang id=... / name="..."]
    if (std.ascii.eqlIgnoreCase(tag, "lang") or text.startsWithIgnoreCase(tag, "lang ")) {
        if (extractLangCode(tag)) |code| {
            try w.writeAll("<span class=\"dsl-lang\" lang=\"");
            try text.writeHtmlEscaped(w, code);
            try w.writeAll("\">");
        } else {
            try w.writeAll("<span class=\"dsl-lang\">");
        }
        try stack.append(allocator, .lang);
        return after_tag;
    }

    // Label tag [p]...[/p] with optional `_abrv.dsl` tooltip
    if (std.ascii.eqlIgnoreCase(tag, "p")) {
        if (text.indexOfIgnoreCasePos(line, after_tag, "[/p]")) |close_p| {
            const abbr_raw = line[after_tag..close_p];
            const abbr_plain = try stripDslMarkupPlain(allocator, abbr_raw);
            defer allocator.free(abbr_plain);

            if (abrv_map) |map| {
                if (map.get(abbr_plain)) |expansion| {
                    try w.writeAll("<abbr class=\"dsl-p\" title=\"");
                    try text.writeHtmlEscaped(w, expansion);
                    try w.writeAll("\">");
                    try text.writeHtmlEscaped(w, abbr_plain);
                    try w.writeAll("</abbr>");
                    return close_p + "[/p]".len;
                }
            }
            try w.writeAll("<span class=\"dsl-p\">");
            try text.writeHtmlEscaped(w, abbr_plain);
            try w.writeAll("</span>");
            return close_p + "[/p]".len;
        }
        try w.writeAll("<span class=\"dsl-p\">");
        try stack.append(allocator, .p);
        return after_tag;
    }

    // Cross-reference [ref]...[/ref] or [ref dict="..."]...[/ref]
    if (std.ascii.eqlIgnoreCase(tag, "ref") or text.startsWithIgnoreCase(tag, "ref ")) {
        if (text.indexOfIgnoreCasePos(line, after_tag, "[/ref]")) |close_ref| {
            const inner_raw = line[after_tag..close_ref];
            const target = try stripDslMarkupPlain(allocator, inner_raw);
            defer allocator.free(target);
            if (target.len > 0) {
                try w.writeAll("<a class=\"dsl-ref\" href=\"entry://");
                try text.writeHtmlEscaped(w, target);
                try w.writeAll("\">");
                try text.writeHtmlEscaped(w, target);
                try w.writeAll("</a>");
            }
            return close_ref + "[/ref]".len;
        }
        return after_tag;
    }

    // External URL [url]...[/url]
    if (std.ascii.eqlIgnoreCase(tag, "url")) {
        if (text.indexOfIgnoreCasePos(line, after_tag, "[/url]")) |close_url| {
            const url_raw = std.mem.trim(u8, line[after_tag..close_url], " \t");
            if (text.startsWithIgnoreCase(url_raw, "http://") or text.startsWithIgnoreCase(url_raw, "https://")) {
                try w.writeAll("<a class=\"dsl-url\" href=\"");
                try text.writeHtmlEscaped(w, url_raw);
                try w.writeAll("\">");
                try text.writeHtmlEscaped(w, url_raw);
                try w.writeAll("</a>");
            } else {
                try text.writeHtmlEscaped(w, url_raw);
            }
            return close_url + "[/url]".len;
        }
        return after_tag;
    }

    // Media / sound [s]filename[/s]
    if (std.ascii.eqlIgnoreCase(tag, "s")) {
        if (text.indexOfIgnoreCasePos(line, after_tag, "[/s]")) |close_s| {
            const raw_file = std.mem.trim(u8, line[after_tag..close_s], " \t");
            const file_unesc = try unescapeDsl(allocator, raw_file);
            defer allocator.free(file_unesc);
            if (file_unesc.len > 0) {
                if (referenced_media) |media| {
                    if (!media.contains(file_unesc)) {
                        try media.put(try allocator.dupe(u8, file_unesc), {});
                    }
                }
                if (isImageFilename(file_unesc)) {
                    try w.writeAll("<img class=\"dsl-img\" src=\"");
                    try text.writeHtmlEscaped(w, file_unesc);
                    try w.writeAll("\" alt=\"\">");
                } else {
                    try w.writeAll("<a class=\"dsl-sound\" href=\"sound://");
                    try text.writeHtmlEscaped(w, file_unesc);
                    try w.writeAll("\">&#128266;</a>");
                }
            }
            return close_s + "[/s]".len;
        }
        return after_tag;
    }

    return null;
}

fn isImageFilename(name: []const u8) bool {
    const exts = [_][]const u8{ ".png", ".jpg", ".jpeg", ".gif", ".bmp", ".webp", ".svg" };
    for (exts) |ext| {
        if (text.endsWithIgnoreCase(name, ext)) return true;
    }
    return false;
}

fn sanitizeCssColor(raw: []const u8) ?[]const u8 {
    if (raw.len == 0 or raw.len > 24) return null;
    if (raw[0] == '#') {
        if (raw.len != 4 and raw.len != 7) return null;
        for (raw[1..]) |ch| {
            if (!std.ascii.isHex(ch)) return null;
        }
        return raw;
    }
    // Named CSS/Lingvo colors: ASCII letters only
    for (raw) |ch| {
        if (!std.ascii.isAlphabetic(ch)) return null;
    }
    return raw;
}

fn extractLangCode(tag: []const u8) ?[]const u8 {
    if (text.indexOfIgnoreCasePos(tag, 0, "id=")) |pos| {
        const rest = tag[pos + 3 ..];
        var end: usize = 0;
        while (end < rest.len and std.ascii.isDigit(rest[end])) : (end += 1) {}
        const id_str = rest[0..end];
        if (std.mem.eql(u8, id_str, "1033")) return "en";
        if (std.mem.eql(u8, id_str, "1058")) return "uk";
        if (std.mem.eql(u8, id_str, "1049")) return "ru";
        if (std.mem.eql(u8, id_str, "1031")) return "de";
        if (std.mem.eql(u8, id_str, "1036")) return "fr";
        if (std.mem.eql(u8, id_str, "1034") or std.mem.eql(u8, id_str, "3082")) return "es";
        if (std.mem.eql(u8, id_str, "1040")) return "it";
        if (std.mem.eql(u8, id_str, "1045")) return "pl";
    }
    if (text.indexOfIgnoreCasePos(tag, 0, "name=\"")) |pos| {
        const start = pos + 6;
        if (std.mem.indexOfScalarPos(u8, tag, start, '"')) |end| {
            const name = tag[start..end];
            if (std.ascii.eqlIgnoreCase(name, "English")) return "en";
            if (std.ascii.eqlIgnoreCase(name, "Ukrainian")) return "uk";
            if (std.ascii.eqlIgnoreCase(name, "Russian")) return "ru";
            if (std.ascii.eqlIgnoreCase(name, "German")) return "de";
            if (std.ascii.eqlIgnoreCase(name, "French")) return "fr";
            if (std.ascii.eqlIgnoreCase(name, "Spanish")) return "es";
            if (std.ascii.eqlIgnoreCase(name, "Italian")) return "it";
            if (std.ascii.eqlIgnoreCase(name, "Polish")) return "pl";
        }
    }
    return null;
}

// --- Unit Tests ---

fn encodeUtf16(allocator: Allocator, utf8: []const u8, endian: std.builtin.Endian, with_bom: bool) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    if (with_bom) {
        if (endian == .little) {
            try out.appendSlice(allocator, &[_]u8{ 0xFF, 0xFE });
        } else {
            try out.appendSlice(allocator, &[_]u8{ 0xFE, 0xFF });
        }
    }
    var view = try std.unicode.Utf8View.init(utf8);
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| {
        if (cp <= 0xFFFF) {
            var buf: [2]u8 = undefined;
            std.mem.writeInt(u16, &buf, @intCast(cp), endian);
            try out.appendSlice(allocator, &buf);
        } else {
            const v = cp - 0x10000;
            const hi: u16 = @intCast(0xD800 + (v >> 10));
            const lo: u16 = @intCast(0xDC00 + (v & 0x3FF));
            var buf: [4]u8 = undefined;
            std.mem.writeInt(u16, buf[0..2], hi, endian);
            std.mem.writeInt(u16, buf[2..4], lo, endian);
            try out.appendSlice(allocator, &buf);
        }
    }
    return try out.toOwnedSlice(allocator);
}

fn buildDictzipTestPayload(allocator: Allocator, plain: []const u8) ![]u8 {
    const gz = try compress.gzipCompress(allocator, plain);
    defer allocator.free(gz);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, gz[0..3]);
    try out.append(allocator, gz[3] | 0x04);
    try out.appendSlice(allocator, gz[4..10]);
    const ra_extra = [_]u8{
        12,   0,
        'R',  'A',
        8,    0,
        1,    0,
        0xCB, 0xE3,
        1,    0,
        0,    0,
    };
    try out.appendSlice(allocator, &ra_extra);
    try out.appendSlice(allocator, gz[10..]);
    return try out.toOwnedSlice(allocator);
}

test "dslStem strips .dsl.dz and .dsl case-insensitively" {
    try std.testing.expectEqualStrings("en-uk", dslStem("/tmp/en-uk.dsl.dz"));
    try std.testing.expectEqualStrings("en-uk", dslStem("/tmp/en-uk.DSL.DZ"));
    try std.testing.expectEqualStrings("en-uk", dslStem("/tmp/en-uk.dsl"));
    try std.testing.expectEqualStrings("other", dslStem("/tmp/other.txt"));
}

test "dsl expandHeadwordVariants handles unsorted, optional, escapes, and cap" {
    const gpa = std.testing.allocator;

    // {unsorted} + (optional)
    const v1 = try expandHeadwordVariants(gpa, "{to }col(o)ur{{comment}}");
    defer {
        for (v1) |s| gpa.free(s);
        gpa.free(v1);
    }
    try std.testing.expectEqualStrings("to colour", v1[0]);
    var saw_to_colur = false;
    var saw_colour = false;
    var saw_colur = false;
    for (v1) |s| {
        if (std.mem.eql(u8, s, "to colur")) saw_to_colur = true;
        if (std.mem.eql(u8, s, "colour")) saw_colour = true;
        if (std.mem.eql(u8, s, "colur")) saw_colur = true;
    }
    try std.testing.expect(saw_to_colur and saw_colour and saw_colur);

    // Escaped parentheses/braces remain literal
    const v2 = try expandHeadwordVariants(gpa, "foo \\(bar\\) \\{baz\\}");
    defer {
        for (v2) |s| gpa.free(s);
        gpa.free(v2);
    }
    try std.testing.expectEqual(@as(usize, 1), v2.len);
    try std.testing.expectEqualStrings("foo (bar) {baz}", v2[0]);

    // Combinatorial cap at 16
    const v3 = try expandHeadwordVariants(gpa, "(a)(b)(c)(d)(e)(f)word");
    defer {
        for (v3) |s| gpa.free(s);
        gpa.free(v3);
    }
    try std.testing.expect(v3.len <= MAX_HW_VARIANTS);
}

test "dsl formatBodyToHtml renders tags, abrv tooltips, refs, media, tilde, and survives malformed tags" {
    const gpa = std.testing.allocator;

    var abrv = std.StringHashMap([]u8).init(allocator_or: {
        break :allocator_or gpa;
    });
    defer {
        var it = abrv.iterator();
        while (it.next()) |e| {
            gpa.free(e.key_ptr.*);
            gpa.free(e.value_ptr.*);
        }
        abrv.deinit();
    }
    try abrv.put(try gpa.dupe(u8, "n."), try gpa.dupe(u8, "noun"));

    var media = std.StringHashMap(void).init(gpa);
    defer {
        var it = media.keyIterator();
        while (it.next()) |k| gpa.free(k.*);
        media.deinit();
    }

    const lines = [_][]const u8{
        "\t[m1][t]kæt[/t] [p]n.[/p] [b][trn]кіт[/trn][/b] [c darkgreen](тварина)[/c][/m]",
        "\t[m2][ex]A black ~ [i]crossed[/i] the road.[/ex] [com]See <<feline>> or [ref]kitten[/ref][/com][/m]",
        "\t[m2][s]cat.wav[/s] [s]cat.png[/s] [sup]1[/sup][sub]a[/sub] [lang id=1058]кішка[/lang] [*][u]note[/u][/*]",
        // Malformed / cross-nested / unclosed tags + stray closing tag
        "\t[m1][b][i]cross[/b][/i] [/u] [unknown_tag] [b]unclosed",
    };

    const html = try formatBodyToHtml(gpa, &lines, "cat", &abrv, &media, null);
    defer gpa.free(html);

    try std.testing.expect(std.mem.indexOf(u8, html, "<div class=\"dsl-m dsl-m1\">") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "<span class=\"dsl-t\">[kæt]</span>") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "<abbr class=\"dsl-p\" title=\"noun\">n.</abbr>") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "<span class=\"def dsl-trn\">кіт</span>") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "style=\"color:darkgreen\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "A black cat <i>crossed</i> the road.") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "<a class=\"dsl-ref\" href=\"entry://feline\">feline</a>") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "<a class=\"dsl-ref\" href=\"entry://kitten\">kitten</a>") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "<a class=\"dsl-sound\" href=\"sound://cat.wav\">") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "<img class=\"dsl-img\" src=\"cat.png\" alt=\"\">") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "<span class=\"dsl-lang\" lang=\"uk\">кішка</span>") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "<b><i>cross</i></b>") != null);
    try std.testing.expect(std.mem.indexOf(u8, html, "[unknown_tag]") != null);
    try std.testing.expect(std.mem.endsWith(u8, html, "<b>unclosed</b></div></div>"));
    try std.testing.expect(media.contains("cat.wav"));
    try std.testing.expect(media.contains("cat.png"));
}

test "dsl importer handles UTF-16LE with BOM, companion .ann, _abrv.dsl, icon, media, and Cyrillic" {
    const gpa = std.testing.allocator;
    const Library = @import("../library.zig").Library;
    const base_dir = "/tmp/thedict_dsl_utf16le_test";
    const src_dir = base_dir ++ "/src";
    const lib_dir = base_dir ++ "/lib";
    const dsl_path = src_dir ++ "/en_uk.dsl";
    const ann_path = src_dir ++ "/en_uk.ann";
    const abrv_path = src_dir ++ "/en_uk_abrv.dsl";
    const icon_path = src_dir ++ "/en_uk.bmp";
    const wav_path = src_dir ++ "/cat.wav";

    defer {
        fs_util.removeFile(gpa, dsl_path);
        fs_util.removeFile(gpa, ann_path);
        fs_util.removeFile(gpa, abrv_path);
        fs_util.removeFile(gpa, icon_path);
        fs_util.removeFile(gpa, wav_path);
        fs_util.removeFile(gpa, lib_dir ++ "/dicts/en-uk.thedict");
        fs_util.removeFile(gpa, lib_dir ++ "/library.db");
        fs_util.removeFile(gpa, lib_dir ++ "/library.db-wal");
        fs_util.removeFile(gpa, lib_dir ++ "/library.db-shm");
        fs_util.removeDir(gpa, src_dir);
        fs_util.removeDir(gpa, lib_dir ++ "/dicts");
        fs_util.removeDir(gpa, lib_dir);
        fs_util.removeDir(gpa, base_dir);
    }

    try fs_util.mkdirAll(gpa, src_dir);
    try fs_util.mkdirAll(gpa, lib_dir);

    const dsl_utf8 =
        "#NAME \"Англо-український словник\"\n" ++
        "#INDEX_LANGUAGE \"English\"\n" ++
        "#CONTENTS_LANGUAGE \"Ukrainian\"\n" ++
        "\n" ++
        "cat\n" ++
        "kitty\n" ++
        "\t[m1][p]ім.[/p] [trn]кіт, кішка[/trn] [s]cat.wav[/s][/m]\n" ++
        "\t[m2][ex]a black ~[/ex] — чорний кіт; див. <<їжак>>[/m]\n" ++
        "\n" ++
        "їжак\n" ++
        "\t[m1][trn]hedgehog[/trn] (café, über)[/m]\n";
    const dsl_utf16le = try encodeUtf16(gpa, dsl_utf8, .little, true);
    defer gpa.free(dsl_utf16le);
    try fs_util.writeFile(gpa, dsl_path, dsl_utf16le);

    const ann_utf16le = try encodeUtf16(gpa, "Навчальний словник для тесту.", .little, true);
    defer gpa.free(ann_utf16le);
    try fs_util.writeFile(gpa, ann_path, ann_utf16le);

    const abrv_utf8 =
        "#NAME \"Abbreviations\"\n" ++
        "\n" ++
        "ім.\n" ++
        "\tіменник\n";
    try fs_util.writeFile(gpa, abrv_path, abrv_utf8);
    try fs_util.writeFile(gpa, icon_path, "BMFAKEBMP");
    try fs_util.writeFile(gpa, wav_path, "RIFFFAKEWAV");

    const lib = try Library.open(gpa, lib_dir);
    defer lib.close();

    const imported_json = try lib.importDslJson(dsl_path);
    defer gpa.free(imported_json);
    try std.testing.expect(std.mem.indexOf(u8, imported_json, "\"title\":\"Англо-український словник\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, imported_json, "\"source_format\":\"dsl\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, imported_json, "\"entry_count\":2") != null);
    try std.testing.expect(std.mem.indexOf(u8, imported_json, "Навчальний словник") != null);

    // Search by alias "kitty"
    const search_json = try lib.searchJson("kitty", null, 10);
    defer gpa.free(search_json);
    try std.testing.expect(std.mem.indexOf(u8, search_json, "\"word\":\"kitty\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, search_json, "кіт, кішка") != null);

    // Search Ukrainian headword "ЇЖАК" (case-insensitive Cyrillic)
    const uk_search = try lib.searchJson("ЇЖАК", null, 10);
    defer gpa.free(uk_search);
    try std.testing.expect(std.mem.indexOf(u8, uk_search, "\"word\":\"їжак\"") != null);

    // Lookup HTML verifies sound:// -> thedict-res:// rewrite, entry:// ref, and abrv title
    const lookup_json = try lib.lookupHtmlJson("cat", null, .light, 1.0);
    defer gpa.free(lookup_json);
    const parsed = try std.json.parseFromSlice(
        struct { found: bool, html: []const u8 },
        gpa,
        lookup_json,
        .{ .ignore_unknown_fields = true },
    );
    defer parsed.deinit();
    try std.testing.expect(parsed.value.found);
    try std.testing.expect(std.mem.indexOf(u8, parsed.value.html, "title=\"іменник\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, parsed.value.html, "href=\"thedict-res://en-uk/cat.wav\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, parsed.value.html, "href=\"entry://їжак\"") != null);

    // Verify icon (.bmp) and audio (.wav) stored as resources
    var bmp = (try lib.getResource("en-uk", "en_uk.bmp")).?;
    defer bmp.deinit(gpa);
    try std.testing.expectEqualStrings("image/bmp", bmp.mime);
    try std.testing.expectEqualStrings("BMFAKEBMP", bmp.data);

    var wav = (try lib.getResource("en-uk", "cat.wav")).?;
    defer wav.deinit(gpa);
    try std.testing.expectEqualStrings("audio/wav", wav.mime);
    try std.testing.expectEqualStrings("RIFFFAKEWAV", wav.data);
}

test "dsl importer handles UTF-16BE and dictzip .dsl.dz streaming" {
    const gpa = std.testing.allocator;
    const base_dir = "/tmp/thedict_dsl_dz_be_test";
    const dz_path = base_dir ++ "/demo.dsl.dz";
    const out_db = base_dir ++ "/demo.thedict";

    defer {
        fs_util.removeFile(gpa, dz_path);
        fs_util.removeFile(gpa, out_db);
        fs_util.removeDir(gpa, base_dir);
    }

    try fs_util.mkdirAll(gpa, base_dir);

    const dsl_utf8 =
        "#NAME \"Dictzip UTF-16BE Demo\"\n" ++
        "#INDEX_LANGUAGE \"French\"\n" ++
        "#CONTENTS_LANGUAGE \"English\"\n" ++
        "\n" ++
        "{le }café(s)\n" ++
        "\t[m1][trn]coffee; café[/trn][/m]\n" ++
        "\t@ café au lait\n" ++
        "\t[m2][trn]coffee with milk[/trn][/m]\n";
    const dsl_be = try encodeUtf16(gpa, dsl_utf8, .big, true);
    defer gpa.free(dsl_be);

    const dz_bytes = try buildDictzipTestPayload(gpa, dsl_be);
    defer gpa.free(dz_bytes);
    try fs_util.writeFile(gpa, dz_path, dz_bytes);

    try importToDictDb(gpa, dz_path, "demo", out_db);

    var r = try dict_db.Reader.open(gpa, out_db);
    defer r.close();

    var meta = try r.readMeta();
    defer meta.deinit(gpa);
    try std.testing.expectEqualStrings("Dictzip UTF-16BE Demo", meta.title);
    try std.testing.expectEqualStrings("dsl", meta.source_format);
    try std.testing.expectEqual(@as(i64, 1), meta.entry_count);

    // Lookup via diacritic-folded unsorted + optional variant "cafe" and subentry "cafe au lait"
    const hits1 = try r.lookupExact("cafe");
    defer {
        for (hits1) |*h| @constCast(h).deinit(gpa);
        gpa.free(hits1);
    }
    try std.testing.expectEqual(@as(usize, 1), hits1.len);

    const hits2 = try r.lookupExact("cafe au lait");
    defer {
        for (hits2) |*h| @constCast(h).deinit(gpa);
        gpa.free(hits2);
    }
    try std.testing.expectEqual(@as(usize, 1), hits2.len);
}

test "dsl importer handles UTF-8 BOM, #ICON_FILE, .dsl.files/, and rejects invalid UTF-8" {
    const gpa = std.testing.allocator;
    const base_dir = "/tmp/thedict_dsl_utf8_bom_test";
    const files_dir = base_dir ++ "/sample.dsl.files";
    const dsl_path = base_dir ++ "/sample.dsl";
    const bad_path = base_dir ++ "/bad.dsl";
    const icon_path = base_dir ++ "/custom_icon.png";
    const img_path = files_dir ++ "/pic.png";
    const out_db = base_dir ++ "/sample.thedict";
    const bad_db = base_dir ++ "/bad.thedict";

    defer {
        fs_util.removeFile(gpa, dsl_path);
        fs_util.removeFile(gpa, bad_path);
        fs_util.removeFile(gpa, icon_path);
        fs_util.removeFile(gpa, img_path);
        fs_util.removeFile(gpa, out_db);
        fs_util.removeFile(gpa, bad_db);
        fs_util.removeDir(gpa, files_dir);
        fs_util.removeDir(gpa, base_dir);
    }

    try fs_util.mkdirAll(gpa, files_dir);
    try fs_util.writeFile(gpa, icon_path, "\x89PNGICON");
    try fs_util.writeFile(gpa, img_path, "\x89PNGPIC");

    const bom_dsl =
        "\xEF\xBB\xBF#NAME \"UTF-8 BOM Dict\"\r\n" ++
        "#ICON_FILE \"custom_icon.png\"\r\n" ++
        "\r\n" ++
        "м'ясо\r\n" ++
        "  [m1][trn]meat[/trn] [s]pic.png[/s][/m]\r\n";
    try fs_util.writeFile(gpa, dsl_path, bom_dsl);

    try importToDictDb(gpa, dsl_path, "sample", out_db);

    var r = try dict_db.Reader.open(gpa, out_db);
    defer r.close();

    var meta = try r.readMeta();
    defer meta.deinit(gpa);
    try std.testing.expectEqualStrings("UTF-8 BOM Dict", meta.title);

    var icon = (try r.getResource("custom_icon.png")).?;
    defer icon.deinit(gpa);
    try std.testing.expectEqualStrings("image/png", icon.mime);
    try std.testing.expectEqualStrings("\x89PNGICON", icon.data);

    var pic = (try r.getResource("pic.png")).?;
    defer pic.deinit(gpa);
    try std.testing.expectEqualStrings("\x89PNGPIC", pic.data);

    // Invalid UTF-8 without BOM -> error.UnsupportedEncoding
    try fs_util.writeFile(gpa, bad_path, "#NAME \"Bad\"\n\n\xFF\xFE\x80\n\t[m1]body[/m]\n");
    try std.testing.expectError(
        error.UnsupportedEncoding,
        importToDictDb(gpa, bad_path, "bad", bad_db),
    );
}
