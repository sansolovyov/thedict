const std = @import("std");
const Allocator = std.mem.Allocator;
const sqlite = @import("sqlite.zig");
const dict_db = @import("dict_db.zig");
const render = @import("render.zig");
const text = @import("text.zig");
const fs_util = @import("fs_util.zig");
const mdict = @import("importers/mdict.zig");
const slob = @import("importers/slob.zig");

pub const DictRecord = struct {
    id: []u8,
    path: []u8,
    title: []u8,
    short_title: []u8,
    description: []u8,
    source_format: []u8,
    enabled: bool,
    sort_order: i32,
    css_mode: render.CssMode,
    entry_count: i64,
    added_at: i64,

    pub fn deinit(self: *DictRecord, allocator: Allocator) void {
        allocator.free(self.id);
        allocator.free(self.path);
        allocator.free(self.title);
        allocator.free(self.short_title);
        allocator.free(self.description);
        allocator.free(self.source_format);
        self.* = undefined;
    }
};

const OpenDict = struct {
    record: DictRecord,
    reader: ?dict_db.Reader,

    fn deinit(self: *OpenDict, allocator: Allocator) void {
        if (self.reader) |*r| r.close();
        self.record.deinit(allocator);
    }
};

pub const Library = struct {
    allocator: Allocator,
    data_dir: []u8,
    dicts_dir: []u8,
    db: sqlite.Db,
    dicts: std.ArrayList(OpenDict),

    pub fn open(allocator: Allocator, data_dir: []const u8) !*Library {
        const lib = try allocator.create(Library);
        errdefer allocator.destroy(lib);

        const dir_copy = try allocator.dupe(u8, data_dir);
        errdefer allocator.free(dir_copy);

        const dicts_dir = try fs_util.joinPath(allocator, dir_copy, "dicts");
        errdefer allocator.free(dicts_dir);

        try fs_util.mkdirAll(allocator, dir_copy);
        try fs_util.mkdirAll(allocator, dicts_dir);

        const lib_db_path = try fs_util.joinPath(allocator, dir_copy, "library.db");
        defer allocator.free(lib_db_path);

        var db = try sqlite.Db.openReadWrite(allocator, lib_db_path);
        errdefer db.close();

        try db.exec(
            \\PRAGMA journal_mode = WAL;
            \\PRAGMA synchronous = NORMAL;
            \\CREATE TABLE IF NOT EXISTS dictionaries (
            \\    id            TEXT PRIMARY KEY,
            \\    path          TEXT NOT NULL,
            \\    title         TEXT NOT NULL,
            \\    short_title   TEXT NOT NULL,
            \\    description   TEXT NOT NULL DEFAULT '',
            \\    source_format TEXT NOT NULL DEFAULT '',
            \\    enabled       INTEGER NOT NULL DEFAULT 1,
            \\    sort_order    INTEGER NOT NULL DEFAULT 0,
            \\    css_mode      INTEGER NOT NULL DEFAULT 0,
            \\    entry_count   INTEGER NOT NULL DEFAULT 0,
            \\    added_at      INTEGER NOT NULL
            \\);
            \\CREATE TABLE IF NOT EXISTS history (
            \\    id            INTEGER PRIMARY KEY AUTOINCREMENT,
            \\    word          TEXT NOT NULL,
            \\    norm_key      TEXT NOT NULL UNIQUE,
            \\    dict_id       TEXT NOT NULL DEFAULT '',
            \\    looked_up_at  INTEGER NOT NULL
            \\);
            \\CREATE INDEX IF NOT EXISTS idx_history_time ON history(looked_up_at DESC);
            \\CREATE TABLE IF NOT EXISTS bookmarks (
            \\    id            INTEGER PRIMARY KEY AUTOINCREMENT,
            \\    word          TEXT NOT NULL,
            \\    norm_key      TEXT NOT NULL,
            \\    dict_id       TEXT NOT NULL DEFAULT '',
            \\    snippet       TEXT NOT NULL DEFAULT '',
            \\    created_at    INTEGER NOT NULL,
            \\    UNIQUE(norm_key, dict_id)
            \\);
            \\CREATE INDEX IF NOT EXISTS idx_bookmarks_time ON bookmarks(created_at DESC);
        );

        lib.* = .{
            .allocator = allocator,
            .data_dir = dir_copy,
            .dicts_dir = dicts_dir,
            .db = db,
            .dicts = .empty,
        };

        try lib.reloadDicts();
        return lib;
    }

    pub fn close(self: *Library) void {
        for (self.dicts.items) |*d| d.deinit(self.allocator);
        self.dicts.deinit(self.allocator);
        self.db.close();
        self.allocator.free(self.dicts_dir);
        self.allocator.free(self.data_dir);
        self.allocator.destroy(self);
    }

    pub fn reloadDicts(self: *Library) !void {
        for (self.dicts.items) |*d| d.deinit(self.allocator);
        self.dicts.clearRetainingCapacity();

        var stmt = try self.db.prepare(
            \\SELECT id, path, title, short_title, description, source_format,
            \\       enabled, sort_order, css_mode, entry_count, added_at
            \\FROM dictionaries
            \\ORDER BY sort_order ASC, added_at ASC;
        );
        defer stmt.deinit();

        while (try stmt.step()) {
            var rec = DictRecord{
                .id = try self.allocator.dupe(u8, stmt.columnText(0)),
                .path = try self.allocator.dupe(u8, stmt.columnText(1)),
                .title = try self.allocator.dupe(u8, stmt.columnText(2)),
                .short_title = try self.allocator.dupe(u8, stmt.columnText(3)),
                .description = try self.allocator.dupe(u8, stmt.columnText(4)),
                .source_format = try self.allocator.dupe(u8, stmt.columnText(5)),
                .enabled = stmt.columnInt(6) != 0,
                .sort_order = stmt.columnInt(7),
                .css_mode = render.CssMode.fromInt(stmt.columnInt(8)),
                .entry_count = stmt.columnInt64(9),
                .added_at = stmt.columnInt64(10),
            };
            errdefer rec.deinit(self.allocator);

            const full_path = try self.resolveDictPath(rec.path);
            defer self.allocator.free(full_path);

            const reader: ?dict_db.Reader = dict_db.Reader.open(self.allocator, full_path) catch null;
            try self.dicts.append(self.allocator, .{
                .record = rec,
                .reader = reader,
            });
        }
    }

    fn resolveDictPath(self: *const Library, stored_path: []const u8) ![]u8 {
        if (stored_path.len > 0 and stored_path[0] == '/') {
            return self.allocator.dupe(u8, stored_path);
        }
        return fs_util.joinPath(self.allocator, self.data_dir, stored_path);
    }

    fn nextUniqueId(self: *Library, base_slug: []const u8) ![]u8 {
        var candidate = try self.allocator.dupe(u8, base_slug);
        var suffix: usize = 2;
        while (true) {
            var exists = false;
            for (self.dicts.items) |d| {
                if (std.mem.eql(u8, d.record.id, candidate)) {
                    exists = true;
                    break;
                }
            }
            if (!exists) return candidate;
            self.allocator.free(candidate);
            candidate = try std.fmt.allocPrint(self.allocator, "{s}-{d}", .{ base_slug, suffix });
            suffix += 1;
        }
    }

    fn nextSortOrder(self: *const Library) i32 {
        var max_order: i32 = -1;
        for (self.dicts.items) |d| {
            if (d.record.sort_order > max_order) max_order = d.record.sort_order;
        }
        return max_order + 1;
    }

    /// Import an MDict (.mdx + optional .mdd / .css) into `data_dir/dicts/<id>.thedict` and register it.
    pub fn importMdictJson(
        self: *Library,
        mdx_path: []const u8,
        mdd_path: ?[]const u8,
        css_path: ?[]const u8,
    ) ![]u8 {
        const stem = fs_util.fileStem(mdx_path);
        const slug = try text.slugify(self.allocator, stem);
        defer self.allocator.free(slug);
        const dict_id = try self.nextUniqueId(slug);
        defer self.allocator.free(dict_id);

        const rel_path = try std.fmt.allocPrint(self.allocator, "dicts/{s}.thedict", .{dict_id});
        defer self.allocator.free(rel_path);
        const out_path = try fs_util.joinPath(self.allocator, self.data_dir, rel_path);
        defer self.allocator.free(out_path);

        fs_util.removeFile(self.allocator, out_path);
        errdefer fs_util.removeFile(self.allocator, out_path);

        try mdict.importToDictDb(self.allocator, mdx_path, mdd_path, css_path, dict_id, out_path);
        return try self.registerDictFile(rel_path, out_path, dict_id);
    }

    /// Import a Slob (.slob) file into `data_dir/dicts/<id>.thedict` and register it.
    pub fn importSlobJson(self: *Library, slob_path: []const u8) ![]u8 {
        const stem = fs_util.fileStem(slob_path);
        const slug = try text.slugify(self.allocator, stem);
        defer self.allocator.free(slug);
        const dict_id = try self.nextUniqueId(slug);
        defer self.allocator.free(dict_id);

        const rel_path = try std.fmt.allocPrint(self.allocator, "dicts/{s}.thedict", .{dict_id});
        defer self.allocator.free(rel_path);
        const out_path = try fs_util.joinPath(self.allocator, self.data_dir, rel_path);
        defer self.allocator.free(out_path);

        fs_util.removeFile(self.allocator, out_path);
        errdefer fs_util.removeFile(self.allocator, out_path);

        try slob.importToDictDb(self.allocator, slob_path, dict_id, out_path);
        return try self.registerDictFile(rel_path, out_path, dict_id);
    }

    /// Attach an existing `.thedict` file in-place without re-importing.
    pub fn attachDictJson(self: *Library, thedict_path: []const u8) ![]u8 {
        var r = try dict_db.Reader.open(self.allocator, thedict_path);
        var meta = try r.readMeta();
        r.close();
        defer meta.deinit(self.allocator);

        const base = if (meta.id.len > 0) meta.id else fs_util.fileStem(thedict_path);
        const slug = try text.slugify(self.allocator, base);
        defer self.allocator.free(slug);
        const dict_id = try self.nextUniqueId(slug);
        defer self.allocator.free(dict_id);

        return try self.registerDictFile(thedict_path, thedict_path, dict_id);
    }

    fn registerDictFile(
        self: *Library,
        stored_path: []const u8,
        full_path: []const u8,
        dict_id: []const u8,
    ) ![]u8 {
        var r = try dict_db.Reader.open(self.allocator, full_path);
        var meta = try r.readMeta();
        r.close();
        defer meta.deinit(self.allocator);

        const sort_order = self.nextSortOrder();
        const now = fs_util.unixTimestamp();

        var stmt = try self.db.prepare(
            \\INSERT OR REPLACE INTO dictionaries
            \\  (id, path, title, short_title, description, source_format, enabled, sort_order, css_mode, entry_count, added_at)
            \\VALUES (?1, ?2, ?3, ?4, ?5, ?6, 1, ?7, 0, ?8, ?9);
        );
        defer stmt.deinit();
        try stmt.bindText(1, dict_id);
        try stmt.bindText(2, stored_path);
        try stmt.bindText(3, meta.title);
        try stmt.bindText(4, meta.short_title);
        try stmt.bindText(5, meta.description);
        try stmt.bindText(6, meta.source_format);
        try stmt.bindInt(7, sort_order);
        try stmt.bindInt64(8, meta.entry_count);
        try stmt.bindInt64(9, now);
        try stmt.execStep();

        try self.reloadDicts();

        for (self.dicts.items) |d| {
            if (std.mem.eql(u8, d.record.id, dict_id)) {
                return try formatDictRecordJson(self.allocator, &d.record);
            }
        }
        return error.DictNotFound;
    }

    pub fn listDictionariesJson(self: *Library) ![]u8 {
        var out: std.Io.Writer.Allocating = .init(self.allocator);
        errdefer out.deinit();
        const w = &out.writer;

        try w.writeByte('[');
        for (self.dicts.items, 0..) |d, i| {
            if (i > 0) try w.writeByte(',');
            try writeDictRecordJson(w, &d.record);
        }
        try w.writeByte(']');
        return try out.toOwnedSlice();
    }

    pub fn setDictionaryEnabled(self: *Library, dict_id: []const u8, enabled: bool) !void {
        var stmt = try self.db.prepare("UPDATE dictionaries SET enabled = ?1 WHERE id = ?2;");
        defer stmt.deinit();
        try stmt.bindInt(1, if (enabled) 1 else 0);
        try stmt.bindText(2, dict_id);
        try stmt.execStep();
        try self.reloadDicts();
    }

    pub fn setDictionaryCssMode(self: *Library, dict_id: []const u8, mode: render.CssMode) !void {
        var stmt = try self.db.prepare("UPDATE dictionaries SET css_mode = ?1 WHERE id = ?2;");
        defer stmt.deinit();
        try stmt.bindInt(1, @intFromEnum(mode));
        try stmt.bindText(2, dict_id);
        try stmt.execStep();
        try self.reloadDicts();
    }

    pub fn setDictionaryOrder(self: *Library, ids: []const []const u8) !void {
        try self.db.exec("BEGIN TRANSACTION;");
        errdefer self.db.exec("ROLLBACK;") catch {};

        var stmt = try self.db.prepare("UPDATE dictionaries SET sort_order = ?1 WHERE id = ?2;");
        defer stmt.deinit();
        for (ids, 0..) |id, idx| {
            stmt.reset();
            try stmt.bindInt(1, @intCast(idx));
            try stmt.bindText(2, id);
            try stmt.execStep();
        }
        try self.db.exec("COMMIT;");
        try self.reloadDicts();
    }

    pub fn removeDictionary(self: *Library, dict_id: []const u8, delete_file: bool) !void {
        var path_to_delete: ?[]u8 = null;
        defer if (path_to_delete) |p| self.allocator.free(p);

        if (delete_file) {
            for (self.dicts.items) |d| {
                if (std.mem.eql(u8, d.record.id, dict_id)) {
                    path_to_delete = try self.resolveDictPath(d.record.path);
                    break;
                }
            }
        }

        // Close open handle before deleting file
        var stmt = try self.db.prepare("DELETE FROM dictionaries WHERE id = ?1;");
        defer stmt.deinit();
        try stmt.bindText(1, dict_id);
        try stmt.execStep();
        try self.reloadDicts();

        if (path_to_delete) |p| {
            fs_util.removeFile(self.allocator, p);
        }
    }

    const MergedHit = struct {
        word: []u8,
        norm_key: []u8,
        dict_id: []const u8,
        dict_title: []const u8,
        dict_order: i32,
        article_id: i64,
        snippet: []u8,
        exact: bool,
        kind: dict_db.HeadwordKind,

        fn deinit(self: *MergedHit, allocator: Allocator) void {
            allocator.free(self.word);
            allocator.free(self.norm_key);
            allocator.free(self.snippet);
        }
    };

    /// Search across all enabled dictionaries (or a single dictionary) and return ranked JSON hits.
    pub fn searchJson(
        self: *Library,
        query: []const u8,
        dict_id_filter: ?[]const u8,
        limit: u32,
    ) ![]u8 {
        const eff_limit: u32 = if (limit == 0) 40 else @min(limit, 200);
        const norm_q = try text.normalizeKey(self.allocator, query);
        defer self.allocator.free(norm_q);

        if (norm_q.len == 0) return try self.allocator.dupe(u8, "[]");

        var merged: std.ArrayList(MergedHit) = .empty;
        defer {
            for (merged.items) |*m| m.deinit(self.allocator);
            merged.deinit(self.allocator);
        }

        for (self.dicts.items) |*d| {
            if (!matchesFilter(d, dict_id_filter)) continue;
            const reader = &(d.reader orelse continue);

            const hits = try reader.searchPrefix(norm_q, eff_limit);
            defer self.allocator.free(hits);

            for (hits) |h| {
                try merged.append(self.allocator, .{
                    .word = h.word,
                    .norm_key = h.norm_key,
                    .dict_id = d.record.id,
                    .dict_title = d.record.short_title,
                    .dict_order = d.record.sort_order,
                    .article_id = h.article_id,
                    .snippet = h.snippet,
                    .exact = h.exact,
                    .kind = h.kind,
                });
            }
        }

        std.mem.sort(MergedHit, merged.items, {}, struct {
            fn lessThan(_: void, a: MergedHit, b: MergedHit) bool {
                if (a.exact != b.exact) return a.exact;
                if (a.kind != b.kind) return @intFromEnum(a.kind) < @intFromEnum(b.kind);
                const cmp = std.mem.order(u8, a.norm_key, b.norm_key);
                if (cmp != .eq) return cmp == .lt;
                return a.dict_order < b.dict_order;
            }
        }.lessThan);

        var out: std.Io.Writer.Allocating = .init(self.allocator);
        errdefer out.deinit();
        const w = &out.writer;

        try w.writeByte('[');
        const count = @min(merged.items.len, eff_limit);
        for (merged.items[0..count], 0..) |m, i| {
            if (i > 0) try w.writeByte(',');
            try w.writeAll("{\"word\":");
            try text.writeJsonString(w, m.word);
            try w.writeAll(",\"norm_key\":");
            try text.writeJsonString(w, m.norm_key);
            try w.writeAll(",\"dict_id\":");
            try text.writeJsonString(w, m.dict_id);
            try w.writeAll(",\"dict_title\":");
            try text.writeJsonString(w, m.dict_title);
            try w.print(",\"article_id\":{d},\"snippet\":", .{m.article_id});
            try text.writeJsonString(w, m.snippet);
            try w.print(",\"exact\":{s}}}", .{if (m.exact) "true" else "false"});
        }
        try w.writeByte(']');
        return try out.toOwnedSlice();
    }

    const LoadedSection = struct {
        dict_id: []const u8,
        dict_title: []const u8,
        headword: []u8,
        article_id: i64,
        snippet: []u8,
        html: []u8,
        css: []u8,
        css_mode: render.CssMode,
        bookmarked: bool,

        fn deinit(self: *LoadedSection, allocator: Allocator) void {
            allocator.free(self.headword);
            allocator.free(self.snippet);
            allocator.free(self.html);
            allocator.free(self.css);
        }
    };

    /// Look up `query` across enabled dictionaries (or one dictionary) and return JSON with combined rendered HTML.
    pub fn lookupHtmlJson(
        self: *Library,
        query: []const u8,
        dict_id_filter: ?[]const u8,
        theme: render.Theme,
        font_scale: f32,
    ) ![]u8 {
        const norm_q = try text.normalizeKey(self.allocator, query);
        defer self.allocator.free(norm_q);

        var loaded: std.ArrayList(LoadedSection) = .empty;
        defer {
            for (loaded.items) |*l| l.deinit(self.allocator);
            loaded.deinit(self.allocator);
        }

        if (norm_q.len > 0) {
            for (self.dicts.items) |*d| {
                if (!matchesFilter(d, dict_id_filter)) continue;
                const reader = &(d.reader orelse continue);

                const hits = try reader.lookupExact(norm_q);
                defer {
                    for (hits) |*h| @constCast(h).deinit(self.allocator);
                    self.allocator.free(hits);
                }
                if (hits.len == 0) continue;

                const css = try reader.getAllCss();
                defer self.allocator.free(css);

                for (hits) |h| {
                    var art = (try reader.getArticle(h.article_id)) orelse continue;
                    errdefer art.deinit(self.allocator);

                    const bookmarked = try self.isBookmarked(h.norm_key, d.record.id);
                    try loaded.append(self.allocator, .{
                        .dict_id = d.record.id,
                        .dict_title = d.record.title,
                        .headword = try self.allocator.dupe(u8, h.word),
                        .article_id = h.article_id,
                        .snippet = art.snippet,
                        .html = art.html,
                        .css = try self.allocator.dupe(u8, css),
                        .css_mode = d.record.css_mode,
                        .bookmarked = bookmarked,
                    });
                }
            }
        }

        return try self.buildLookupResponseJson(query, loaded.items, theme, font_scale);
    }

    pub fn renderArticleHtmlJson(
        self: *Library,
        dict_id: []const u8,
        article_id: i64,
        headword: []const u8,
        theme: render.Theme,
        font_scale: f32,
    ) ![]u8 {
        var loaded: std.ArrayList(LoadedSection) = .empty;
        defer {
            for (loaded.items) |*l| l.deinit(self.allocator);
            loaded.deinit(self.allocator);
        }

        for (self.dicts.items) |*d| {
            if (!std.mem.eql(u8, d.record.id, dict_id)) continue;
            const reader = &(d.reader orelse break);
            var art = (try reader.getArticle(article_id)) orelse break;
            errdefer art.deinit(self.allocator);

            const css = try reader.getAllCss();
            const norm = try text.normalizeKey(self.allocator, headword);
            defer self.allocator.free(norm);
            const bookmarked = try self.isBookmarked(norm, dict_id);

            try loaded.append(self.allocator, .{
                .dict_id = d.record.id,
                .dict_title = d.record.title,
                .headword = try self.allocator.dupe(u8, headword),
                .article_id = article_id,
                .snippet = art.snippet,
                .html = art.html,
                .css = css,
                .css_mode = d.record.css_mode,
                .bookmarked = bookmarked,
            });
            break;
        }

        return try self.buildLookupResponseJson(headword, loaded.items, theme, font_scale);
    }

    fn buildLookupResponseJson(
        self: *Library,
        query: []const u8,
        loaded: []const LoadedSection,
        theme: render.Theme,
        font_scale: f32,
    ) ![]u8 {
        const render_sections = try self.allocator.alloc(render.RenderSection, loaded.len);
        defer self.allocator.free(render_sections);

        for (loaded, 0..) |l, i| {
            render_sections[i] = .{
                .dict_id = l.dict_id,
                .dict_title = l.dict_title,
                .headword = l.headword,
                .html = l.html,
                .css = l.css,
                .css_mode = l.css_mode,
            };
        }

        const doc_html = try render.renderDocument(self.allocator, render_sections, theme, font_scale);
        defer self.allocator.free(doc_html);

        var out: std.Io.Writer.Allocating = .init(self.allocator);
        errdefer out.deinit();
        const w = &out.writer;

        try w.writeAll("{\"query\":");
        try text.writeJsonString(w, query);
        try w.print(",\"found\":{s},\"entries\":[", .{if (loaded.len > 0) "true" else "false"});
        for (loaded, 0..) |l, i| {
            if (i > 0) try w.writeByte(',');
            try w.writeAll("{\"dict_id\":");
            try text.writeJsonString(w, l.dict_id);
            try w.writeAll(",\"dict_title\":");
            try text.writeJsonString(w, l.dict_title);
            try w.writeAll(",\"headword\":");
            try text.writeJsonString(w, l.headword);
            try w.print(",\"article_id\":{d},\"snippet\":", .{l.article_id});
            try text.writeJsonString(w, l.snippet);
            try w.print(",\"bookmarked\":{s}}}", .{if (l.bookmarked) "true" else "false"});
        }
        try w.writeAll("],\"html\":");
        try text.writeJsonString(w, doc_html);
        try w.writeByte('}');

        return try out.toOwnedSlice();
    }

    pub fn getResource(self: *Library, dict_id: []const u8, resource_path: []const u8) !?dict_db.Resource {
        for (self.dicts.items) |*d| {
            if (!std.mem.eql(u8, d.record.id, dict_id)) continue;
            const reader = &(d.reader orelse return null);
            return try reader.getResource(resource_path);
        }
        return null;
    }

    // --- History & Bookmarks ---

    pub fn addHistory(self: *Library, word: []const u8, dict_id: []const u8) !void {
        const trimmed = std.mem.trim(u8, word, " \t\r\n");
        if (trimmed.len == 0) return;
        const norm = try text.normalizeKey(self.allocator, trimmed);
        defer self.allocator.free(norm);

        var stmt = try self.db.prepare(
            \\INSERT INTO history (word, norm_key, dict_id, looked_up_at)
            \\VALUES (?1, ?2, ?3, ?4)
            \\ON CONFLICT(norm_key) DO UPDATE SET
            \\  word = excluded.word,
            \\  dict_id = excluded.dict_id,
            \\  looked_up_at = excluded.looked_up_at;
        );
        defer stmt.deinit();
        try stmt.bindText(1, trimmed);
        try stmt.bindText(2, norm);
        try stmt.bindText(3, dict_id);
        try stmt.bindInt64(4, fs_util.unixTimestamp());
        try stmt.execStep();
    }

    pub fn listHistoryJson(self: *Library, limit: u32) ![]u8 {
        const eff_limit: i32 = @intCast(if (limit == 0) 50 else @min(limit, 500));
        var stmt = try self.db.prepare(
            "SELECT word, norm_key, dict_id, looked_up_at FROM history ORDER BY looked_up_at DESC LIMIT ?1;",
        );
        defer stmt.deinit();
        try stmt.bindInt(1, eff_limit);

        var out: std.Io.Writer.Allocating = .init(self.allocator);
        errdefer out.deinit();
        const w = &out.writer;

        try w.writeByte('[');
        var idx: usize = 0;
        while (try stmt.step()) : (idx += 1) {
            if (idx > 0) try w.writeByte(',');
            try w.writeAll("{\"word\":");
            try text.writeJsonString(w, stmt.columnText(0));
            try w.writeAll(",\"norm_key\":");
            try text.writeJsonString(w, stmt.columnText(1));
            try w.writeAll(",\"dict_id\":");
            try text.writeJsonString(w, stmt.columnText(2));
            try w.print(",\"looked_up_at\":{d}}}", .{stmt.columnInt64(3)});
        }
        try w.writeByte(']');
        return try out.toOwnedSlice();
    }

    pub fn clearHistory(self: *Library) !void {
        try self.db.exec("DELETE FROM history;");
    }

    fn isBookmarked(self: *Library, norm_key: []const u8, dict_id: []const u8) !bool {
        var stmt = try self.db.prepare(
            "SELECT 1 FROM bookmarks WHERE norm_key = ?1 AND (dict_id = ?2 OR dict_id = '') LIMIT 1;",
        );
        defer stmt.deinit();
        try stmt.bindText(1, norm_key);
        try stmt.bindText(2, dict_id);
        return try stmt.step();
    }

    /// Toggle bookmark; returns `true` if now bookmarked, `false` if removed.
    pub fn toggleBookmark(
        self: *Library,
        word: []const u8,
        dict_id: []const u8,
        snippet: []const u8,
    ) !bool {
        const trimmed = std.mem.trim(u8, word, " \t\r\n");
        if (trimmed.len == 0) return false;
        const norm = try text.normalizeKey(self.allocator, trimmed);
        defer self.allocator.free(norm);

        var del = try self.db.prepare(
            "DELETE FROM bookmarks WHERE norm_key = ?1 AND dict_id = ?2;",
        );
        defer del.deinit();
        try del.bindText(1, norm);
        try del.bindText(2, dict_id);
        try del.execStep();
        if (self.db.changes() > 0) return false;

        var ins = try self.db.prepare(
            "INSERT INTO bookmarks (word, norm_key, dict_id, snippet, created_at) VALUES (?1, ?2, ?3, ?4, ?5);",
        );
        defer ins.deinit();
        try ins.bindText(1, trimmed);
        try ins.bindText(2, norm);
        try ins.bindText(3, dict_id);
        try ins.bindText(4, snippet);
        try ins.bindInt64(5, fs_util.unixTimestamp());
        try ins.execStep();
        return true;
    }

    pub fn listBookmarksJson(self: *Library, limit: u32) ![]u8 {
        const eff_limit: i32 = @intCast(if (limit == 0) 200 else @min(limit, 1000));
        var stmt = try self.db.prepare(
            "SELECT word, norm_key, dict_id, snippet, created_at FROM bookmarks ORDER BY created_at DESC LIMIT ?1;",
        );
        defer stmt.deinit();
        try stmt.bindInt(1, eff_limit);

        var out: std.Io.Writer.Allocating = .init(self.allocator);
        errdefer out.deinit();
        const w = &out.writer;

        try w.writeByte('[');
        var idx: usize = 0;
        while (try stmt.step()) : (idx += 1) {
            if (idx > 0) try w.writeByte(',');
            try w.writeAll("{\"word\":");
            try text.writeJsonString(w, stmt.columnText(0));
            try w.writeAll(",\"norm_key\":");
            try text.writeJsonString(w, stmt.columnText(1));
            try w.writeAll(",\"dict_id\":");
            try text.writeJsonString(w, stmt.columnText(2));
            try w.writeAll(",\"snippet\":");
            try text.writeJsonString(w, stmt.columnText(3));
            try w.print(",\"created_at\":{d}}}", .{stmt.columnInt64(4)});
        }
        try w.writeByte(']');
        return try out.toOwnedSlice();
    }

    fn matchesFilter(d: *const OpenDict, filter: ?[]const u8) bool {
        if (filter) |f| {
            if (f.len > 0) return std.mem.eql(u8, d.record.id, f);
        }
        return d.record.enabled;
    }
};

fn formatDictRecordJson(allocator: Allocator, rec: *const DictRecord) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();
    try writeDictRecordJson(&out.writer, rec);
    return try out.toOwnedSlice();
}

fn writeDictRecordJson(w: *std.Io.Writer, rec: *const DictRecord) !void {
    try w.writeAll("{\"id\":");
    try text.writeJsonString(w, rec.id);
    try w.writeAll(",\"title\":");
    try text.writeJsonString(w, rec.title);
    try w.writeAll(",\"short_title\":");
    try text.writeJsonString(w, rec.short_title);
    try w.writeAll(",\"description\":");
    try text.writeJsonString(w, rec.description);
    try w.writeAll(",\"source_format\":");
    try text.writeJsonString(w, rec.source_format);
    try w.print(",\"enabled\":{s},\"sort_order\":{d},\"css_mode\":{d},\"entry_count\":{d},\"added_at\":{d}}}", .{
        if (rec.enabled) "true" else "false",
        rec.sort_order,
        @intFromEnum(rec.css_mode),
        rec.entry_count,
        rec.added_at,
    });
}
