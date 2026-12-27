const std = @import("std");
const Allocator = std.mem.Allocator;
const sqlite = @import("sqlite.zig");
const compress = @import("compress.zig");
const text = @import("text.zig");

pub const SCHEMA_VERSION = "1";

pub const HeadwordKind = enum(i32) {
    primary = 0,
    alias = 1,
};

pub const DictMeta = struct {
    id: []u8,
    title: []u8,
    short_title: []u8,
    description: []u8,
    source_format: []u8,
    entry_count: i64,
    headword_count: i64,
    has_css: bool,

    pub fn deinit(self: *DictMeta, allocator: Allocator) void {
        allocator.free(self.id);
        allocator.free(self.title);
        allocator.free(self.short_title);
        allocator.free(self.description);
        allocator.free(self.source_format);
        self.* = undefined;
    }
};

pub const SearchHit = struct {
    word: []u8,
    norm_key: []u8,
    article_id: i64,
    snippet: []u8,
    exact: bool,
    kind: HeadwordKind,

    pub fn deinit(self: *SearchHit, allocator: Allocator) void {
        allocator.free(self.word);
        allocator.free(self.norm_key);
        allocator.free(self.snippet);
        self.* = undefined;
    }
};

pub const Article = struct {
    id: i64,
    html: []u8,
    snippet: []u8,

    pub fn deinit(self: *Article, allocator: Allocator) void {
        allocator.free(self.html);
        allocator.free(self.snippet);
        self.* = undefined;
    }
};

pub const Resource = struct {
    path: []u8,
    mime: []u8,
    data: []u8,

    pub fn deinit(self: *Resource, allocator: Allocator) void {
        allocator.free(self.path);
        allocator.free(self.mime);
        allocator.free(self.data);
        self.* = undefined;
    }
};

/// Streaming writer for creating a `.thedict` SQLite dictionary file.
pub const Writer = struct {
    allocator: Allocator,
    db: sqlite.Db,
    insert_article_stmt: sqlite.Stmt,
    insert_headword_stmt: sqlite.Stmt,
    insert_resource_stmt: sqlite.Stmt,
    entry_count: i64 = 0,
    headword_count: i64 = 0,
    has_css: bool = false,
    in_tx: bool = false,

    pub fn create(allocator: Allocator, path: []const u8) !Writer {
        var db = try sqlite.Db.openReadWrite(allocator, path);
        errdefer db.close();

        // Fast bulk-load settings; switched back to clean single-file mode on finish()
        try db.exec(
            \\PRAGMA page_size = 4096;
            \\PRAGMA journal_mode = OFF;
            \\PRAGMA synchronous = OFF;
            \\PRAGMA temp_store = MEMORY;
            \\PRAGMA cache_size = -32000;
            \\CREATE TABLE meta (
            \\    key   TEXT PRIMARY KEY,
            \\    value TEXT NOT NULL
            \\);
            \\CREATE TABLE articles (
            \\    id          INTEGER PRIMARY KEY,
            \\    body        BLOB NOT NULL,
            \\    compression INTEGER NOT NULL DEFAULT 1,
            \\    snippet     TEXT NOT NULL DEFAULT ''
            \\);
            \\CREATE TABLE headwords (
            \\    id          INTEGER PRIMARY KEY,
            \\    norm_key    TEXT NOT NULL,
            \\    display_key TEXT NOT NULL,
            \\    article_id  INTEGER NOT NULL,
            \\    kind        INTEGER NOT NULL DEFAULT 0
            \\);
            \\CREATE TABLE resources (
            \\    path        TEXT PRIMARY KEY,
            \\    mime        TEXT NOT NULL,
            \\    data        BLOB NOT NULL
            \\);
            \\BEGIN TRANSACTION;
        );

        var ins_art = try db.prepare(
            "INSERT INTO articles (body, compression, snippet) VALUES (?1, ?2, ?3);",
        );
        errdefer ins_art.deinit();

        var ins_hw = try db.prepare(
            "INSERT INTO headwords (norm_key, display_key, article_id, kind) VALUES (?1, ?2, ?3, ?4);",
        );
        errdefer ins_hw.deinit();

        var ins_res = try db.prepare(
            "INSERT OR REPLACE INTO resources (path, mime, data) VALUES (?1, ?2, ?3);",
        );
        errdefer ins_res.deinit();

        return .{
            .allocator = allocator,
            .db = db,
            .insert_article_stmt = ins_art,
            .insert_headword_stmt = ins_hw,
            .insert_resource_stmt = ins_res,
            .in_tx = true,
        };
    }

    pub fn deinit(self: *Writer) void {
        self.insert_article_stmt.deinit();
        self.insert_headword_stmt.deinit();
        self.insert_resource_stmt.deinit();
        if (self.in_tx) {
            self.db.exec("ROLLBACK;") catch {};
        }
        self.db.close();
        self.* = undefined;
    }

    /// Add an article HTML body (compressed with zlib if beneficial) and return its `article_id`.
    pub fn addArticle(self: *Writer, html: []const u8, primary_headword: []const u8) !i64 {
        const snippet = try text.extractSnippet(self.allocator, html, primary_headword, 160);
        defer self.allocator.free(snippet);

        var compression: i32 = 0;
        var payload: []const u8 = html;
        var compressed_owned: ?[]u8 = null;
        defer if (compressed_owned) |c| self.allocator.free(c);

        if (html.len >= 128) {
            if (compress.zlibCompress(self.allocator, html)) |comp| {
                if (comp.len < html.len) {
                    compressed_owned = comp;
                    payload = comp;
                    compression = 1;
                } else {
                    self.allocator.free(comp);
                }
            } else |_| {}
        }

        self.insert_article_stmt.reset();
        try self.insert_article_stmt.bindBlob(1, payload);
        try self.insert_article_stmt.bindInt(2, compression);
        try self.insert_article_stmt.bindText(3, snippet);
        try self.insert_article_stmt.execStep();

        self.entry_count += 1;
        return self.db.lastInsertRowId();
    }

    pub fn addHeadword(
        self: *Writer,
        display_key: []const u8,
        article_id: i64,
        kind: HeadwordKind,
    ) !void {
        const trimmed = std.mem.trim(u8, display_key, " \t\r\n");
        if (trimmed.len == 0) return;

        const norm = try text.normalizeKey(self.allocator, trimmed);
        defer self.allocator.free(norm);
        if (norm.len == 0) return;

        self.insert_headword_stmt.reset();
        try self.insert_headword_stmt.bindText(1, norm);
        try self.insert_headword_stmt.bindText(2, trimmed);
        try self.insert_headword_stmt.bindInt64(3, article_id);
        try self.insert_headword_stmt.bindInt(4, @intFromEnum(kind));
        try self.insert_headword_stmt.execStep();

        self.headword_count += 1;
    }

    pub fn addResource(self: *Writer, raw_path: []const u8, mime_opt: ?[]const u8, data: []const u8) !void {
        const norm_path = try text.normalizeResourcePath(self.allocator, raw_path);
        defer self.allocator.free(norm_path);
        if (norm_path.len == 0) return;

        const mime = mime_opt orelse text.guessMimeType(norm_path);
        if (std.ascii.eqlIgnoreCase(mime, "text/css") or text.endsWithIgnoreCase(norm_path, ".css")) {
            self.has_css = true;
        }

        self.insert_resource_stmt.reset();
        try self.insert_resource_stmt.bindText(1, norm_path);
        try self.insert_resource_stmt.bindText(2, mime);
        try self.insert_resource_stmt.bindBlob(3, data);
        try self.insert_resource_stmt.execStep();
    }

    pub fn setMeta(self: *Writer, key: []const u8, value: []const u8) !void {
        var stmt = try self.db.prepare("INSERT OR REPLACE INTO meta (key, value) VALUES (?1, ?2);");
        defer stmt.deinit();
        try stmt.bindText(1, key);
        try stmt.bindText(2, value);
        try stmt.execStep();
    }

    /// Finalize indexes, write summary metadata, commit transaction, and switch to read-friendly mode.
    pub fn finish(
        self: *Writer,
        id: []const u8,
        title: []const u8,
        short_title: []const u8,
        description: []const u8,
        source_format: []const u8,
    ) !void {
        try self.setMeta("schema_version", SCHEMA_VERSION);
        try self.setMeta("id", id);
        try self.setMeta("title", title);
        try self.setMeta("short_title", short_title);
        try self.setMeta("description", description);
        try self.setMeta("source_format", source_format);

        var num_buf: [32]u8 = undefined;
        const entry_str = std.fmt.bufPrint(&num_buf, "{d}", .{self.entry_count}) catch "0";
        try self.setMeta("entry_count", entry_str);

        const hw_str = std.fmt.bufPrint(&num_buf, "{d}", .{self.headword_count}) catch "0";
        try self.setMeta("headword_count", hw_str);
        try self.setMeta("has_css", if (self.has_css) "1" else "0");

        try self.db.exec(
            \\CREATE INDEX idx_headwords_norm ON headwords(norm_key, kind, id);
            \\COMMIT;
            \\ANALYZE;
            \\PRAGMA journal_mode = DELETE;
        );
        self.in_tx = false;
    }
};

/// Read-only handle to an opened `.thedict` SQLite dictionary file.
pub const Reader = struct {
    allocator: Allocator,
    db: sqlite.Db,

    pub fn open(allocator: Allocator, path: []const u8) !Reader {
        var db = try sqlite.Db.openReadOnly(allocator, path);
        errdefer db.close();
        try db.exec("PRAGMA query_only = ON;");
        return .{ .allocator = allocator, .db = db };
    }

    pub fn close(self: *Reader) void {
        self.db.close();
        self.* = undefined;
    }

    pub fn readMeta(self: *Reader) !DictMeta {
        var id: []u8 = try self.allocator.dupe(u8, "");
        errdefer self.allocator.free(id);
        var title: []u8 = try self.allocator.dupe(u8, "Untitled Dictionary");
        errdefer self.allocator.free(title);
        var short_title: []u8 = try self.allocator.dupe(u8, "");
        errdefer self.allocator.free(short_title);
        var description: []u8 = try self.allocator.dupe(u8, "");
        errdefer self.allocator.free(description);
        var source_format: []u8 = try self.allocator.dupe(u8, "native");
        errdefer self.allocator.free(source_format);
        var entry_count: i64 = 0;
        var headword_count: i64 = 0;
        var has_css = false;

        var stmt = try self.db.prepare("SELECT key, value FROM meta;");
        defer stmt.deinit();
        while (try stmt.step()) {
            const k = stmt.columnText(0);
            const v = stmt.columnText(1);
            if (std.mem.eql(u8, k, "id")) {
                self.allocator.free(id);
                id = try self.allocator.dupe(u8, v);
            } else if (std.mem.eql(u8, k, "title")) {
                self.allocator.free(title);
                title = try self.allocator.dupe(u8, v);
            } else if (std.mem.eql(u8, k, "short_title")) {
                self.allocator.free(short_title);
                short_title = try self.allocator.dupe(u8, v);
            } else if (std.mem.eql(u8, k, "description")) {
                self.allocator.free(description);
                description = try self.allocator.dupe(u8, v);
            } else if (std.mem.eql(u8, k, "source_format")) {
                self.allocator.free(source_format);
                source_format = try self.allocator.dupe(u8, v);
            } else if (std.mem.eql(u8, k, "entry_count")) {
                entry_count = std.fmt.parseInt(i64, v, 10) catch 0;
            } else if (std.mem.eql(u8, k, "headword_count")) {
                headword_count = std.fmt.parseInt(i64, v, 10) catch 0;
            } else if (std.mem.eql(u8, k, "has_css")) {
                has_css = std.mem.eql(u8, v, "1");
            }
        }

        if (short_title.len == 0) {
            self.allocator.free(short_title);
            short_title = try self.allocator.dupe(u8, title);
        }

        return .{
            .id = id,
            .title = title,
            .short_title = short_title,
            .description = description,
            .source_format = source_format,
            .entry_count = entry_count,
            .headword_count = headword_count,
            .has_css = has_css,
        };
    }

    /// Fast indexed prefix search returning up to `limit` hits with precomputed snippets.
    pub fn searchPrefix(self: *Reader, norm_prefix: []const u8, limit: u32) ![]SearchHit {
        if (norm_prefix.len == 0 or limit == 0) return &.{};

        const upper_opt = try text.prefixUpperBound(self.allocator, norm_prefix);
        defer if (upper_opt) |u| self.allocator.free(u);

        var hits: std.ArrayList(SearchHit) = .empty;
        errdefer {
            for (hits.items) |*h| h.deinit(self.allocator);
            hits.deinit(self.allocator);
        }

        // First collect exact matches (always ranked first), then prefix matches
        const sql_exact =
            \\SELECT h.display_key, h.norm_key, h.article_id, a.snippet, h.kind
            \\FROM headwords h
            \\JOIN articles a ON a.id = h.article_id
            \\WHERE h.norm_key = ?1
            \\ORDER BY h.kind ASC, h.id ASC
            \\LIMIT ?2;
        ;
        {
            var stmt = try self.db.prepare(sql_exact);
            defer stmt.deinit();
            try stmt.bindText(1, norm_prefix);
            try stmt.bindInt(2, @intCast(limit));
            while (try stmt.step()) {
                try hits.append(self.allocator, .{
                    .word = try self.allocator.dupe(u8, stmt.columnText(0)),
                    .norm_key = try self.allocator.dupe(u8, stmt.columnText(1)),
                    .article_id = stmt.columnInt64(2),
                    .snippet = try self.allocator.dupe(u8, stmt.columnText(3)),
                    .exact = true,
                    .kind = if (stmt.columnInt(4) == 0) .primary else .alias,
                });
            }
        }

        if (hits.items.len < limit) {
            const rem: i32 = @intCast(limit - hits.items.len);
            const sql_prefix = if (upper_opt != null)
                \\SELECT h.display_key, h.norm_key, h.article_id, a.snippet, h.kind
                \\FROM headwords h
                \\JOIN articles a ON a.id = h.article_id
                \\WHERE h.norm_key > ?1 AND h.norm_key < ?2
                \\ORDER BY h.norm_key ASC, h.kind ASC, h.id ASC
                \\LIMIT ?3;
            else
                \\SELECT h.display_key, h.norm_key, h.article_id, a.snippet, h.kind
                \\FROM headwords h
                \\JOIN articles a ON a.id = h.article_id
                \\WHERE h.norm_key > ?1
                \\ORDER BY h.norm_key ASC, h.kind ASC, h.id ASC
                \\LIMIT ?2;
            ;

            var stmt = try self.db.prepare(sql_prefix);
            defer stmt.deinit();
            try stmt.bindText(1, norm_prefix);
            if (upper_opt) |u| {
                try stmt.bindText(2, u);
                try stmt.bindInt(3, rem);
            } else {
                try stmt.bindInt(2, rem);
            }

            while (try stmt.step()) {
                try hits.append(self.allocator, .{
                    .word = try self.allocator.dupe(u8, stmt.columnText(0)),
                    .norm_key = try self.allocator.dupe(u8, stmt.columnText(1)),
                    .article_id = stmt.columnInt64(2),
                    .snippet = try self.allocator.dupe(u8, stmt.columnText(3)),
                    .exact = false,
                    .kind = if (stmt.columnInt(4) == 0) .primary else .alias,
                });
            }
        }

        return try hits.toOwnedSlice(self.allocator);
    }

    /// Look up exact matches for `norm_key` (deduplicated by `article_id`).
    pub fn lookupExact(self: *Reader, norm_key: []const u8) ![]SearchHit {
        if (norm_key.len == 0) return &.{};

        var hits: std.ArrayList(SearchHit) = .empty;
        errdefer {
            for (hits.items) |*h| h.deinit(self.allocator);
            hits.deinit(self.allocator);
        }

        var stmt = try self.db.prepare(
            \\SELECT h.display_key, h.norm_key, h.article_id, a.snippet, h.kind
            \\FROM headwords h
            \\JOIN articles a ON a.id = h.article_id
            \\WHERE h.norm_key = ?1
            \\ORDER BY h.kind ASC, h.id ASC
            \\LIMIT 16;
        );
        defer stmt.deinit();
        try stmt.bindText(1, norm_key);

        while (try stmt.step()) {
            const art_id = stmt.columnInt64(2);
            var dup = false;
            for (hits.items) |existing| {
                if (existing.article_id == art_id) {
                    dup = true;
                    break;
                }
            }
            if (dup) continue;

            try hits.append(self.allocator, .{
                .word = try self.allocator.dupe(u8, stmt.columnText(0)),
                .norm_key = try self.allocator.dupe(u8, stmt.columnText(1)),
                .article_id = art_id,
                .snippet = try self.allocator.dupe(u8, stmt.columnText(3)),
                .exact = true,
                .kind = if (stmt.columnInt(4) == 0) .primary else .alias,
            });
        }

        return try hits.toOwnedSlice(self.allocator);
    }

    pub fn getArticle(self: *Reader, article_id: i64) !?Article {
        var stmt = try self.db.prepare(
            "SELECT body, compression, snippet FROM articles WHERE id = ?1;",
        );
        defer stmt.deinit();
        try stmt.bindInt64(1, article_id);

        if (!(try stmt.step())) return null;

        const body = stmt.columnBlob(0);
        const compression = stmt.columnInt(1);
        const snippet = try self.allocator.dupe(u8, stmt.columnText(2));
        errdefer self.allocator.free(snippet);

        const html = switch (compression) {
            0 => try self.allocator.dupe(u8, body),
            1 => try compress.zlibDecompress(self.allocator, body),
            else => return error.UnsupportedCompression,
        };

        return .{
            .id = article_id,
            .html = html,
            .snippet = snippet,
        };
    }

    pub fn getResource(self: *Reader, raw_path: []const u8) !?Resource {
        const norm = try text.normalizeResourcePath(self.allocator, raw_path);
        defer self.allocator.free(norm);

        var stmt = try self.db.prepare(
            "SELECT path, mime, data FROM resources WHERE path = ?1;",
        );
        defer stmt.deinit();
        try stmt.bindText(1, norm);

        if (!(try stmt.step())) return null;

        return .{
            .path = try self.allocator.dupe(u8, stmt.columnText(0)),
            .mime = try self.allocator.dupe(u8, stmt.columnText(1)),
            .data = try self.allocator.dupe(u8, stmt.columnBlob(2)),
        };
    }

    /// Fetch all CSS stylesheets stored in this dictionary concatenated together.
    pub fn getAllCss(self: *Reader) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(self.allocator);

        var stmt = try self.db.prepare(
            "SELECT data FROM resources WHERE mime = 'text/css' OR path LIKE '%.css' ORDER BY path ASC;",
        );
        defer stmt.deinit();

        while (try stmt.step()) {
            const css = stmt.columnBlob(0);
            if (css.len > 0) {
                if (out.items.len > 0) try out.append(self.allocator, '\n');
                try out.appendSlice(self.allocator, css);
            }
        }
        return try out.toOwnedSlice(self.allocator);
    }
};

test "dict_db write, search, and read round-trip" {
    const gpa = std.testing.allocator;
    const tmp_path = "/tmp/thedict_unit_test.thedict";
    defer @import("fs_util.zig").removeFile(gpa, tmp_path);

    {
        var w = try Writer.create(gpa, tmp_path);
        defer w.deinit();

        const a1 = try w.addArticle(
            "<div class=\"entry\"><span class=\"def\">Toward the stern; aft; astern.</span></div>",
            "Abaft",
        );
        try w.addHeadword("Abaft", a1, .primary);
        try w.addHeadword("abaft-alias", a1, .alias);

        const a2 = try w.addArticle(
            "<div class=\"entry\"><span class=\"def\">To relinquish or give up completely.</span></div>",
            "Abandon",
        );
        try w.addHeadword("Abandon", a2, .primary);
        try w.addHeadword("abandoned", a2, .alias);

        try w.addResource("\\style.css", "text/css", ".entry { color: inherit; }");
        try w.finish("test-dict", "Test Dictionary", "Test", "Unit test dict", "native");
    }

    {
        var r = try Reader.open(gpa, tmp_path);
        defer r.close();

        var meta = try r.readMeta();
        defer meta.deinit(gpa);
        try std.testing.expectEqualStrings("Test Dictionary", meta.title);
        try std.testing.expectEqual(@as(i64, 2), meta.entry_count);
        try std.testing.expect(meta.has_css);

        const hits = try r.searchPrefix("aba", 10);
        defer {
            for (hits) |*h| @constCast(h).deinit(gpa);
            gpa.free(hits);
        }
        try std.testing.expectEqual(@as(usize, 4), hits.len);
        try std.testing.expectEqualStrings("Abaft", hits[0].word);
        try std.testing.expectEqualStrings("Toward the stern; aft; astern.", hits[0].snippet);

        var art = (try r.getArticle(hits[0].article_id)).?;
        defer art.deinit(gpa);
        try std.testing.expect(std.mem.indexOf(u8, art.html, "Toward the stern") != null);

        const css = try r.getAllCss();
        defer gpa.free(css);
        try std.testing.expectEqualStrings(".entry { color: inherit; }", css);
    }
}
