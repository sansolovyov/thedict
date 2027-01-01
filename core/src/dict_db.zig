const std = @import("std");
const Allocator = std.mem.Allocator;
const sqlite = @import("sqlite.zig");
const compress = @import("compress.zig");
const text = @import("text.zig");
const fs_util = @import("fs_util.zig");

pub const SCHEMA_VERSION = "1";

pub const HeadwordKind = enum(i32) {
    primary = 0,
    alias = 1,
};

pub const MatchTier = enum(u8) {
    exact = 0,
    lemma = 1,
    prefix = 2,
    substring = 3,
    fuzzy = 4,
    wildcard = 5,
    body = 6,
};

pub const ProgressCallback = *const fn (
    current: u64,
    total: u64,
    dict_id: [*:0]const u8,
    user_data: ?*anyopaque,
) callconv(.c) void;

pub const DictMeta = struct {
    id: []u8,
    title: []u8,
    short_title: []u8,
    description: []u8,
    source_format: []u8,
    index_language: []u8,
    contents_language: []u8,
    entry_count: i64,
    headword_count: i64,
    has_css: bool,

    pub fn deinit(self: *DictMeta, allocator: Allocator) void {
        allocator.free(self.id);
        allocator.free(self.title);
        allocator.free(self.short_title);
        allocator.free(self.description);
        allocator.free(self.source_format);
        allocator.free(self.index_language);
        allocator.free(self.contents_language);
        self.* = undefined;
    }
};

pub const SearchHit = struct {
    word: []u8,
    norm_key: []u8,
    article_id: i64,
    snippet: []u8,
    snippet_html: ?[]u8 = null,
    exact: bool,
    kind: HeadwordKind,
    match_tier: MatchTier = .prefix,
    fuzzy_dist: u8 = 0,
    bm25: f64 = 0.0,

    pub fn deinit(self: *SearchHit, allocator: Allocator) void {
        allocator.free(self.word);
        allocator.free(self.norm_key);
        allocator.free(self.snippet);
        if (self.snippet_html) |sh| allocator.free(sh);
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
            \\CREATE INDEX idx_headwords_article ON headwords(article_id, kind, id);
            \\CREATE VIRTUAL TABLE headwords_fts USING fts5(
            \\    norm_key,
            \\    content='headwords',
            \\    content_rowid='id',
            \\    tokenize='trigram'
            \\);
            \\INSERT INTO headwords_fts(headwords_fts) VALUES('rebuild');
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
    has_fts: bool = false,
    has_body_fts: bool = false,

    pub fn open(allocator: Allocator, path: []const u8) !Reader {
        var db = try sqlite.Db.openReadOnly(allocator, path);
        errdefer db.close();
        try db.exec("PRAGMA query_only = ON;");

        var has_fts = false;
        if (db.prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'headwords_fts' LIMIT 1;")) |s| {
            var stmt = s;
            defer stmt.deinit();
            has_fts = stmt.step() catch false;
        } else |_| {}

        var has_body_fts = false;
        if (db.prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'articles_fts' LIMIT 1;")) |s| {
            var stmt = s;
            defer stmt.deinit();
            has_body_fts = stmt.step() catch false;
        } else |_| {}

        return .{
            .allocator = allocator,
            .db = db,
            .has_fts = has_fts,
            .has_body_fts = has_body_fts,
        };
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
        var index_language: []u8 = try self.allocator.dupe(u8, "");
        errdefer self.allocator.free(index_language);
        var contents_language: []u8 = try self.allocator.dupe(u8, "");
        errdefer self.allocator.free(contents_language);
        var entry_count: i64 = 0;
        var headword_count: i64 = 0;
        var has_css = false;

        var stmt = try self.db.prepare("SELECT key, value FROM meta;");
        defer stmt.deinit();
        while (try stmt.step()) {
            const k = stmt.columnText(0);
            const v = stmt.columnText(1);
            if (std.mem.eql(u8, k, "id")) {
                const next = try self.allocator.dupe(u8, v);
                self.allocator.free(id);
                id = next;
            } else if (std.mem.eql(u8, k, "title")) {
                const next = try self.allocator.dupe(u8, v);
                self.allocator.free(title);
                title = next;
            } else if (std.mem.eql(u8, k, "short_title")) {
                const next = try self.allocator.dupe(u8, v);
                self.allocator.free(short_title);
                short_title = next;
            } else if (std.mem.eql(u8, k, "description")) {
                const next = try self.allocator.dupe(u8, v);
                self.allocator.free(description);
                description = next;
            } else if (std.mem.eql(u8, k, "source_format")) {
                const next = try self.allocator.dupe(u8, v);
                self.allocator.free(source_format);
                source_format = next;
            } else if (std.mem.eql(u8, k, "index_language")) {
                const next = try self.allocator.dupe(u8, v);
                self.allocator.free(index_language);
                index_language = next;
            } else if (std.mem.eql(u8, k, "contents_language")) {
                const next = try self.allocator.dupe(u8, v);
                self.allocator.free(contents_language);
                contents_language = next;
            } else if (std.mem.eql(u8, k, "entry_count")) {
                entry_count = std.fmt.parseInt(i64, v, 10) catch 0;
            } else if (std.mem.eql(u8, k, "headword_count")) {
                headword_count = std.fmt.parseInt(i64, v, 10) catch 0;
            } else if (std.mem.eql(u8, k, "has_css")) {
                has_css = std.mem.eql(u8, v, "1");
            }
        }

        if (short_title.len == 0) {
            const next = try self.allocator.dupe(u8, title);
            self.allocator.free(short_title);
            short_title = next;
        }

        return .{
            .id = id,
            .title = title,
            .short_title = short_title,
            .description = description,
            .source_format = source_format,
            .index_language = index_language,
            .contents_language = contents_language,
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
                    .match_tier = .exact,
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
                    .match_tier = .prefix,
                });
            }
        }

        return try hits.toOwnedSlice(self.allocator);
    }

    /// Fallback search using FTS5 trigram index (substring + typo-tolerant fuzzy matches),
    /// or `instr()` scan for legacy `.thedict` files without `headwords_fts` or very short queries.
    /// Excludes exact and prefix matches (which are returned by `searchPrefix`).
    pub fn searchFallback(self: *Reader, norm_query: []const u8, limit: u32) ![]SearchHit {
        if (norm_query.len == 0 or limit == 0) return &.{};

        const upper_opt = try text.prefixUpperBound(self.allocator, norm_query);
        defer if (upper_opt) |u| self.allocator.free(u);

        var hits: std.ArrayList(SearchHit) = .empty;
        errdefer {
            for (hits.items) |*h| h.deinit(self.allocator);
            hits.deinit(self.allocator);
        }

        var seen_ids = std.AutoHashMap(i64, void).init(self.allocator);
        defer seen_ids.deinit();

        const q_cp_len = text.utf8CodepointCount(norm_query);

        // Tier A: Substring match (FTS5 trigram phrase when available and len >= 3, else instr())
        if (self.has_fts and q_cp_len >= 3) {
            const fts_phrase = try buildFtsPhrase(self.allocator, norm_query);
            defer self.allocator.free(fts_phrase);

            const sql = if (upper_opt != null)
                \\SELECT h.id, h.display_key, h.norm_key, h.article_id, a.snippet, h.kind
                \\FROM headwords_fts f
                \\JOIN headwords h ON h.id = f.rowid
                \\JOIN articles a ON a.id = h.article_id
                \\WHERE headwords_fts MATCH ?1
                \\  AND NOT (h.norm_key >= ?2 AND h.norm_key < ?3)
                \\ORDER BY h.kind ASC, length(h.norm_key) ASC, h.norm_key ASC
                \\LIMIT ?4;
            else
                \\SELECT h.id, h.display_key, h.norm_key, h.article_id, a.snippet, h.kind
                \\FROM headwords_fts f
                \\JOIN headwords h ON h.id = f.rowid
                \\JOIN articles a ON a.id = h.article_id
                \\WHERE headwords_fts MATCH ?1
                \\  AND h.norm_key < ?2
                \\ORDER BY h.kind ASC, length(h.norm_key) ASC, h.norm_key ASC
                \\LIMIT ?3;
            ;

            var stmt = try self.db.prepare(sql);
            defer stmt.deinit();
            try stmt.bindText(1, fts_phrase);
            try stmt.bindText(2, norm_query);
            if (upper_opt) |u| {
                try stmt.bindText(3, u);
                try stmt.bindInt(4, @intCast(limit));
            } else {
                try stmt.bindInt(3, @intCast(limit));
            }

            while (try stmt.step()) {
                const hw_id = stmt.columnInt64(0);
                try seen_ids.put(hw_id, {});
                try hits.append(self.allocator, .{
                    .word = try self.allocator.dupe(u8, stmt.columnText(1)),
                    .norm_key = try self.allocator.dupe(u8, stmt.columnText(2)),
                    .article_id = stmt.columnInt64(3),
                    .snippet = try self.allocator.dupe(u8, stmt.columnText(4)),
                    .exact = false,
                    .kind = if (stmt.columnInt(5) == 0) .primary else .alias,
                    .match_tier = .substring,
                });
            }
        } else if (q_cp_len >= 2) {
            const sql = if (upper_opt != null)
                \\SELECT h.id, h.display_key, h.norm_key, h.article_id, a.snippet, h.kind
                \\FROM headwords h
                \\JOIN articles a ON a.id = h.article_id
                \\WHERE instr(h.norm_key, ?1) > 0
                \\  AND NOT (h.norm_key >= ?1 AND h.norm_key < ?2)
                \\ORDER BY h.kind ASC, length(h.norm_key) ASC, h.norm_key ASC
                \\LIMIT ?3;
            else
                \\SELECT h.id, h.display_key, h.norm_key, h.article_id, a.snippet, h.kind
                \\FROM headwords h
                \\JOIN articles a ON a.id = h.article_id
                \\WHERE instr(h.norm_key, ?1) > 0
                \\  AND h.norm_key < ?1
                \\ORDER BY h.kind ASC, length(h.norm_key) ASC, h.norm_key ASC
                \\LIMIT ?2;
            ;

            var stmt = try self.db.prepare(sql);
            defer stmt.deinit();
            try stmt.bindText(1, norm_query);
            if (upper_opt) |u| {
                try stmt.bindText(2, u);
                try stmt.bindInt(3, @intCast(limit));
            } else {
                try stmt.bindInt(2, @intCast(limit));
            }

            while (try stmt.step()) {
                const hw_id = stmt.columnInt64(0);
                try seen_ids.put(hw_id, {});
                try hits.append(self.allocator, .{
                    .word = try self.allocator.dupe(u8, stmt.columnText(1)),
                    .norm_key = try self.allocator.dupe(u8, stmt.columnText(2)),
                    .article_id = stmt.columnInt64(3),
                    .snippet = try self.allocator.dupe(u8, stmt.columnText(4)),
                    .exact = false,
                    .kind = if (stmt.columnInt(5) == 0) .primary else .alias,
                    .match_tier = .substring,
                });
            }
        }

        // Tier B: FTS5 trigram OR fuzzy match (typo tolerance) when still under limit
        if (self.has_fts and hits.items.len < limit and q_cp_len >= 4) {
            if (try buildTrigramOrQuery(self.allocator, norm_query)) |or_query| {
                defer self.allocator.free(or_query);

                const sql = if (upper_opt != null)
                    \\SELECT h.id, h.display_key, h.norm_key, h.article_id, a.snippet, h.kind
                    \\FROM headwords_fts f
                    \\JOIN headwords h ON h.id = f.rowid
                    \\JOIN articles a ON a.id = h.article_id
                    \\WHERE headwords_fts MATCH ?1
                    \\  AND NOT (h.norm_key >= ?2 AND h.norm_key < ?3)
                    \\ORDER BY bm25(headwords_fts) ASC
                    \\LIMIT 64;
                else
                    \\SELECT h.id, h.display_key, h.norm_key, h.article_id, a.snippet, h.kind
                    \\FROM headwords_fts f
                    \\JOIN headwords h ON h.id = f.rowid
                    \\JOIN articles a ON a.id = h.article_id
                    \\WHERE headwords_fts MATCH ?1
                    \\  AND h.norm_key < ?2
                    \\ORDER BY bm25(headwords_fts) ASC
                    \\LIMIT 64;
                ;

                var stmt = try self.db.prepare(sql);
                defer stmt.deinit();
                try stmt.bindText(1, or_query);
                try stmt.bindText(2, norm_query);
                if (upper_opt) |u| {
                    try stmt.bindText(3, u);
                }

                const max_dist: u8 = if (q_cp_len <= 5) 1 else 2;
                const fuzzy_start = hits.items.len;

                while (try stmt.step()) {
                    const hw_id = stmt.columnInt64(0);
                    if (seen_ids.contains(hw_id)) continue;

                    const cand_norm = stmt.columnText(2);
                    const dist = editDistanceBounded(norm_query, cand_norm, max_dist) orelse continue;
                    if (dist == 0 or dist > max_dist) continue;

                    try seen_ids.put(hw_id, {});
                    try hits.append(self.allocator, .{
                        .word = try self.allocator.dupe(u8, stmt.columnText(1)),
                        .norm_key = try self.allocator.dupe(u8, cand_norm),
                        .article_id = stmt.columnInt64(3),
                        .snippet = try self.allocator.dupe(u8, stmt.columnText(4)),
                        .exact = false,
                        .kind = if (stmt.columnInt(5) == 0) .primary else .alias,
                        .match_tier = .fuzzy,
                        .fuzzy_dist = dist,
                    });
                }

                if (hits.items.len > fuzzy_start) {
                    std.mem.sort(SearchHit, hits.items[fuzzy_start..], {}, struct {
                        fn lessThan(_: void, a: SearchHit, b: SearchHit) bool {
                            if (a.fuzzy_dist != b.fuzzy_dist) return a.fuzzy_dist < b.fuzzy_dist;
                            if (a.kind != b.kind) return @intFromEnum(a.kind) < @intFromEnum(b.kind);
                            return std.mem.order(u8, a.norm_key, b.norm_key) == .lt;
                        }
                    }.lessThan);
                    if (hits.items.len > limit) {
                        for (hits.items[limit..]) |*extra| extra.deinit(self.allocator);
                        hits.shrinkRetainingCapacity(limit);
                    }
                }
            }
        }

        return try hits.toOwnedSlice(self.allocator);
    }

    const WildcardCandidate = struct {
        id: i64,
        norm_key: []u8,
        cp_len: usize,
        kind: HeadwordKind,
    };

    fn wildcardCandidateLessThan(_: void, a: WildcardCandidate, b: WildcardCandidate) bool {
        if (a.kind != b.kind) return @intFromEnum(a.kind) < @intFromEnum(b.kind);
        if (a.cp_len != b.cp_len) return a.cp_len < b.cp_len;
        const cmp = std.mem.order(u8, a.norm_key, b.norm_key);
        if (cmp != .eq) return cmp == .lt;
        return a.id < b.id;
    }

    fn compactWildcardCandidates(
        allocator: Allocator,
        candidates: *std.ArrayList(WildcardCandidate),
        keep_count: usize,
    ) void {
        if (candidates.items.len <= keep_count) return;
        std.mem.sort(WildcardCandidate, candidates.items, {}, wildcardCandidateLessThan);
        for (candidates.items[keep_count..]) |c| allocator.free(c.norm_key);
        candidates.shrinkRetainingCapacity(keep_count);
    }

    /// Wildcard search (`*` = 0+ codepoints, `?` = 1 Unicode codepoint) using a 3-tier SQLite plan:
    /// - Path A: leading literal prefix -> covering-index range scan + `GLOB`
    /// - Path B: leading wildcard with >=3-char literal segment + FTS5 -> FTS5 trigram pre-filter + `GLOB`
    /// - Path C: leading wildcard without 3+ literal or no FTS5 -> covering-index scan + `length()` short-circuit
    /// Uses two-phase lookup: filters on covering index `(norm_key, kind, id)` first, then fetches
    /// `display_key`, `article_id`, and `snippet` by PK only for the final `<= limit` winners.
    pub fn searchWildcard(self: *Reader, norm_query: []const u8, limit: u32) ![]SearchHit {
        if (norm_query.len == 0 or limit == 0) return &.{};

        var pat = (try text.parseWildcardPattern(self.allocator, norm_query)) orelse return &.{};
        defer pat.deinit(self.allocator);

        var candidates: std.ArrayList(WildcardCandidate) = .empty;
        defer {
            for (candidates.items) |c| self.allocator.free(c.norm_key);
            candidates.deinit(self.allocator);
        }

        const keep_count: usize = @max(@as(usize, limit) * 2, 64);
        const compact_threshold: usize = keep_count * 4;
        const budget_ms: i64 = 150;
        const start_ms = fs_util.monotonicMillis();
        const min_len_i64: i64 = @intCast(pat.min_cp_len);

        if (pat.leading_literal.len > 0) {
            // Path A: index range scan on leading literal prefix + GLOB
            const upper_opt = try text.prefixUpperBound(self.allocator, pat.leading_literal);
            defer if (upper_opt) |u| self.allocator.free(u);

            const sql = if (upper_opt != null)
                if (pat.has_star)
                    \\SELECT id, norm_key, kind
                    \\FROM headwords
                    \\WHERE norm_key >= ?1 AND norm_key < ?2
                    \\  AND length(norm_key) >= ?3
                    \\  AND norm_key GLOB ?4;
                else
                    \\SELECT id, norm_key, kind
                    \\FROM headwords
                    \\WHERE norm_key >= ?1 AND norm_key < ?2
                    \\  AND length(norm_key) = ?3
                    \\  AND norm_key GLOB ?4;
            else if (pat.has_star)
                \\SELECT id, norm_key, kind
                \\FROM headwords
                \\WHERE norm_key >= ?1
                \\  AND length(norm_key) >= ?2
                \\  AND norm_key GLOB ?3;
            else
                \\SELECT id, norm_key, kind
                \\FROM headwords
                \\WHERE norm_key >= ?1
                \\  AND length(norm_key) = ?2
                \\  AND norm_key GLOB ?3;
            ;

            var stmt = try self.db.prepare(sql);
            defer stmt.deinit();
            try stmt.bindText(1, pat.leading_literal);
            if (upper_opt) |u| {
                try stmt.bindText(2, u);
                try stmt.bindInt64(3, min_len_i64);
                try stmt.bindText(4, pat.glob_pattern);
            } else {
                try stmt.bindInt64(2, min_len_i64);
                try stmt.bindText(3, pat.glob_pattern);
            }

            try collectWildcardCandidates(
                self.allocator,
                &stmt,
                &candidates,
                keep_count,
                compact_threshold,
                start_ms,
                budget_ms,
            );
        } else if (self.has_fts and pat.best_segments.len > 0) {
            // Path B: FTS5 trigram AND pre-filter on >=3-codepoint literal segments + GLOB
            const fts_query = try buildFtsAndQuery(self.allocator, pat.best_segments);
            defer self.allocator.free(fts_query);

            const sql = if (pat.has_star)
                \\SELECT h.id, h.norm_key, h.kind
                \\FROM headwords_fts f
                \\JOIN headwords h ON h.id = f.rowid
                \\WHERE headwords_fts MATCH ?1
                \\  AND length(h.norm_key) >= ?2
                \\  AND h.norm_key GLOB ?3;
            else
                \\SELECT h.id, h.norm_key, h.kind
                \\FROM headwords_fts f
                \\JOIN headwords h ON h.id = f.rowid
                \\WHERE headwords_fts MATCH ?1
                \\  AND length(h.norm_key) = ?2
                \\  AND h.norm_key GLOB ?3;
            ;

            var stmt = try self.db.prepare(sql);
            defer stmt.deinit();
            try stmt.bindText(1, fts_query);
            try stmt.bindInt64(2, min_len_i64);
            try stmt.bindText(3, pat.glob_pattern);

            try collectWildcardCandidates(
                self.allocator,
                &stmt,
                &candidates,
                keep_count,
                compact_threshold,
                start_ms,
                budget_ms,
            );
        } else {
            // Path C: covering-index scan on idx_headwords_norm with length() short-circuit
            const sql = if (pat.has_star)
                \\SELECT id, norm_key, kind
                \\FROM headwords
                \\WHERE length(norm_key) >= ?1
                \\  AND norm_key GLOB ?2;
            else
                \\SELECT id, norm_key, kind
                \\FROM headwords
                \\WHERE length(norm_key) = ?1
                \\  AND norm_key GLOB ?2;
            ;

            var stmt = try self.db.prepare(sql);
            defer stmt.deinit();
            try stmt.bindInt64(1, min_len_i64);
            try stmt.bindText(2, pat.glob_pattern);

            try collectWildcardCandidates(
                self.allocator,
                &stmt,
                &candidates,
                keep_count,
                compact_threshold,
                start_ms,
                budget_ms,
            );
        }

        if (candidates.items.len == 0) return &.{};

        std.mem.sort(WildcardCandidate, candidates.items, {}, wildcardCandidateLessThan);
        const top_n = @min(candidates.items.len, limit);

        var hits: std.ArrayList(SearchHit) = .empty;
        errdefer {
            for (hits.items) |*h| h.deinit(self.allocator);
            hits.deinit(self.allocator);
        }
        try hits.ensureTotalCapacity(self.allocator, top_n);

        // Phase 2: fetch display_key, article_id, snippet by PK for final winners only
        var fetch_stmt = try self.db.prepare(
            \\SELECT h.display_key, h.norm_key, h.article_id, a.snippet, h.kind
            \\FROM headwords h
            \\JOIN articles a ON a.id = h.article_id
            \\WHERE h.id = ?1;
        );
        defer fetch_stmt.deinit();

        for (candidates.items[0..top_n]) |cand| {
            fetch_stmt.reset();
            try fetch_stmt.bindInt64(1, cand.id);
            if (try fetch_stmt.step()) {
                hits.appendAssumeCapacity(.{
                    .word = try self.allocator.dupe(u8, fetch_stmt.columnText(0)),
                    .norm_key = try self.allocator.dupe(u8, fetch_stmt.columnText(1)),
                    .article_id = fetch_stmt.columnInt64(2),
                    .snippet = try self.allocator.dupe(u8, fetch_stmt.columnText(3)),
                    .exact = false,
                    .kind = if (fetch_stmt.columnInt(4) == 0) .primary else .alias,
                    .match_tier = .wildcard,
                });
            }
        }

        return try hits.toOwnedSlice(self.allocator);
    }

    fn collectWildcardCandidates(
        allocator: Allocator,
        stmt: *sqlite.Stmt,
        candidates: *std.ArrayList(WildcardCandidate),
        keep_count: usize,
        compact_threshold: usize,
        start_ms: i64,
        budget_ms: i64,
    ) !void {
        var matched: usize = 0;
        while (try stmt.step()) {
            const id = stmt.columnInt64(0);
            const norm = stmt.columnText(1);
            const kind: HeadwordKind = if (stmt.columnInt(2) == 0) .primary else .alias;

            try candidates.append(allocator, .{
                .id = id,
                .norm_key = try allocator.dupe(u8, norm),
                .cp_len = text.utf8CodepointCount(norm),
                .kind = kind,
            });
            matched += 1;

            if (candidates.items.len >= compact_threshold) {
                compactWildcardCandidates(allocator, candidates, keep_count);
            }
            if ((matched & 1023) == 0 and fs_util.monotonicMillis() - start_ms >= budget_ms) {
                break;
            }
        }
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

    /// Fetch all CSS stylesheets stored in this dictionary concatenated together,
    /// with base stylesheets ordered before dark-mode alternate stylesheets.
    pub fn getAllCss(self: *Reader) ![]u8 {
        return self.getCssForTheme(true);
    }

    /// Fetch CSS stylesheets stored in this dictionary filtered for the active theme.
    /// - When `is_dark == false` (Light / Sepia), dark-only alternate stylesheets
    ///   (e.g. `night.css`, `dark.css`, `*-night.css`, `*_dark.css`) are skipped.
    /// - When `is_dark == true` (Dark), base stylesheets are emitted first and dark
    ///   alternate stylesheets are appended after them so they cleanly override base rules
    ///   regardless of alphabetical path order.
    pub fn getCssForTheme(self: *Reader, is_dark: bool) ![]u8 {
        var base_css: std.ArrayList(u8) = .empty;
        errdefer base_css.deinit(self.allocator);
        var dark_css: std.ArrayList(u8) = .empty;
        defer dark_css.deinit(self.allocator);

        var stmt = try self.db.prepare(
            "SELECT path, data FROM resources WHERE mime = 'text/css' OR path LIKE '%.css' ORDER BY path ASC;",
        );
        defer stmt.deinit();

        while (try stmt.step()) {
            const path = stmt.columnText(0);
            const css = stmt.columnBlob(1);
            if (css.len == 0) continue;

            if (isDarkStylesheetPath(path)) {
                if (!is_dark) continue;
                if (dark_css.items.len > 0) try dark_css.append(self.allocator, '\n');
                try dark_css.appendSlice(self.allocator, css);
            } else {
                if (base_css.items.len > 0) try base_css.append(self.allocator, '\n');
                try base_css.appendSlice(self.allocator, css);
            }
        }

        if (dark_css.items.len > 0) {
            if (base_css.items.len > 0) try base_css.append(self.allocator, '\n');
            try base_css.appendSlice(self.allocator, dark_css.items);
        }

        return try base_css.toOwnedSlice(self.allocator);
    }

    /// Full-text search inside article bodies using the `articles_fts` FTS5 table.
    /// Returns hits ranked by BM25 with both plain (`snippet`) and `<mark>`-highlighted (`snippet_html`)
    /// context snippets. Returns an empty slice if `articles_fts` is not built yet.
    pub fn searchBody(self: *Reader, raw_query: []const u8, limit: u32) ![]SearchHit {
        if (!self.has_body_fts or limit == 0) return &.{};

        const fts_query = (try buildBodyFtsQuery(self.allocator, raw_query)) orelse return &.{};
        defer self.allocator.free(fts_query);

        var hits: std.ArrayList(SearchHit) = .empty;
        errdefer {
            for (hits.items) |*h| h.deinit(self.allocator);
            hits.deinit(self.allocator);
        }

        const sql =
            \\SELECT
            \\    f.rowid,
            \\    bm25(articles_fts) AS rank,
            \\    snippet(articles_fts, 0, char(1), char(2), '…', 24),
            \\    h.display_key,
            \\    h.norm_key
            \\FROM articles_fts f
            \\JOIN headwords h ON h.id = (
            \\    SELECT id FROM headwords
            \\    WHERE article_id = f.rowid
            \\    ORDER BY kind ASC, id ASC
            \\    LIMIT 1
            \\)
            \\WHERE articles_fts MATCH ?1
            \\ORDER BY rank ASC
            \\LIMIT ?2;
        ;

        var stmt = try self.db.prepare(sql);
        defer stmt.deinit();
        try stmt.bindText(1, fts_query);
        try stmt.bindInt(2, @intCast(limit));

        while (try stmt.step()) {
            const article_id = stmt.columnInt64(0);
            const rank = stmt.columnDouble(1);
            const raw_snip = stmt.columnText(2);
            const display_key = stmt.columnText(3);
            const norm_key = stmt.columnText(4);

            const formatted = try formatMarkedSnippet(self.allocator, raw_snip);
            errdefer {
                self.allocator.free(formatted.plain);
                self.allocator.free(formatted.html);
            }

            try hits.append(self.allocator, .{
                .word = try self.allocator.dupe(u8, display_key),
                .norm_key = try self.allocator.dupe(u8, norm_key),
                .article_id = article_id,
                .snippet = formatted.plain,
                .snippet_html = formatted.html,
                .exact = false,
                .kind = .primary,
                .match_tier = .body,
                .bm25 = rank,
            });
        }

        return try hits.toOwnedSlice(self.allocator);
    }

    fn queryRandomCandidate(self: *Reader, sql: []const u8, start_id: ?i64) !?SearchHit {
        var stmt = try self.db.prepare(sql);
        defer stmt.deinit();
        if (start_id) |sid| {
            try stmt.bindInt64(1, sid);
        }
        if (try stmt.step()) {
            const word = try self.allocator.dupe(u8, stmt.columnText(0));
            errdefer self.allocator.free(word);
            const norm_key = try self.allocator.dupe(u8, stmt.columnText(1));
            errdefer self.allocator.free(norm_key);
            const article_id = stmt.columnInt64(2);
            const snippet = try self.allocator.dupe(u8, stmt.columnText(3));
            errdefer self.allocator.free(snippet);
            const kind: HeadwordKind = if (stmt.columnInt(4) == 0) .primary else .alias;
            return SearchHit{
                .word = word,
                .norm_key = norm_key,
                .article_id = article_id,
                .snippet = snippet,
                .exact = true,
                .kind = kind,
                .match_tier = .exact,
            };
        }
        return null;
    }

    /// Deterministic O(log N) random headword lookup seeded by `seed` (SplitMix64).
    /// Prefers rich primary headwords (`kind = 0`, `length(snippet) >= 24`, `length(display_key) >= 3`),
    /// wrapping around to `id >= 1`, and relaxing constraints for tiny dictionaries.
    pub fn randomEntry(self: *Reader, seed: u64) !?SearchHit {
        var max_id: i64 = 0;
        {
            var stmt = try self.db.prepare("SELECT MAX(id) FROM headwords;");
            defer stmt.deinit();
            if (try stmt.step()) {
                max_id = stmt.columnInt64(0);
            }
        }
        if (max_id <= 0) return null;

        const mixed = splitMix64(seed);
        const target_id: i64 = @intCast((mixed % @as(u64, @intCast(max_id))) + 1);

        const sql_rich_from =
            \\SELECT h.display_key, h.norm_key, h.article_id, a.snippet, h.kind
            \\FROM headwords h
            \\JOIN articles a ON a.id = h.article_id
            \\WHERE h.id >= ?1 AND h.kind = 0 AND length(a.snippet) >= 24 AND length(h.display_key) >= 3
            \\ORDER BY h.id ASC
            \\LIMIT 1;
        ;
        if (try self.queryRandomCandidate(sql_rich_from, target_id)) |hit| return hit;

        const sql_rich_wrap =
            \\SELECT h.display_key, h.norm_key, h.article_id, a.snippet, h.kind
            \\FROM headwords h
            \\JOIN articles a ON a.id = h.article_id
            \\WHERE h.id >= 1 AND h.kind = 0 AND length(a.snippet) >= 24 AND length(h.display_key) >= 3
            \\ORDER BY h.id ASC
            \\LIMIT 1;
        ;
        if (try self.queryRandomCandidate(sql_rich_wrap, null)) |hit| return hit;

        const sql_any_from =
            \\SELECT h.display_key, h.norm_key, h.article_id, a.snippet, h.kind
            \\FROM headwords h
            \\JOIN articles a ON a.id = h.article_id
            \\WHERE h.id >= ?1
            \\ORDER BY h.id ASC
            \\LIMIT 1;
        ;
        if (try self.queryRandomCandidate(sql_any_from, target_id)) |hit| return hit;

        const sql_any_wrap =
            \\SELECT h.display_key, h.norm_key, h.article_id, a.snippet, h.kind
            \\FROM headwords h
            \\JOIN articles a ON a.id = h.article_id
            \\WHERE h.id >= 1
            \\ORDER BY h.id ASC
            \\LIMIT 1;
        ;
        return try self.queryRandomCandidate(sql_any_wrap, null);
    }
};

/// SplitMix64 mixing function for fast deterministic seeded selection.
pub fn splitMix64(seed: u64) u64 {
    var z = seed +% 0x9e3779b97f4a7c15;
    z = (z ^ (z >> 30)) *% 0xbf58476d1ce4e5b9;
    z = (z ^ (z >> 27)) *% 0x94d049bb133111eb;
    return z ^ (z >> 31);
}

/// Returns true when `path`'s basename identifies a dark-mode-only alternate stylesheet
/// (case-insensitive): `night.css`, `dark.css`, or ending with `-night.css`, `_night.css`,
/// `-dark.css`, `_dark.css`.
pub fn isDarkStylesheetPath(path: []const u8) bool {
    var base = path;
    if (std.mem.lastIndexOfAny(u8, base, "/\\")) |sep| {
        base = base[sep + 1 ..];
    }
    if (std.ascii.eqlIgnoreCase(base, "night.css") or
        std.ascii.eqlIgnoreCase(base, "dark.css"))
    {
        return true;
    }
    const suffixes = [_][]const u8{
        "-night.css",
        "_night.css",
        "-dark.css",
        "_dark.css",
    };
    for (suffixes) |suf| {
        if (text.endsWithIgnoreCase(base, suf)) return true;
    }
    return false;
}

/// Build (or rebuild) the `articles_fts` FTS5 full-text index in-place for an existing `.thedict` file.
/// Ensures `idx_headwords_article` exists so body hits can resolve their primary headword in O(log N).
/// Returns the number of articles indexed.
pub fn buildBodyFtsIndex(
    allocator: Allocator,
    path: []const u8,
    dict_id_z: [*:0]const u8,
    base_current: u64,
    grand_total_opt: ?u64,
    progress_cb: ?ProgressCallback,
    user_data: ?*anyopaque,
) !u64 {
    var db = try sqlite.Db.openReadWrite(allocator, path);
    defer db.close();

    var local_total: u64 = 0;
    {
        var cnt_stmt = try db.prepare("SELECT COUNT(*) FROM articles;");
        defer cnt_stmt.deinit();
        if (try cnt_stmt.step()) {
            const c = cnt_stmt.columnInt64(0);
            if (c > 0) local_total = @intCast(c);
        }
    }

    const eff_total: u64 = grand_total_opt orelse local_total;
    if (progress_cb) |cb| {
        cb(base_current, eff_total, dict_id_z, user_data);
    }

    try db.exec(
        \\PRAGMA journal_mode = OFF;
        \\PRAGMA synchronous = OFF;
        \\PRAGMA temp_store = MEMORY;
        \\PRAGMA cache_size = -32000;
        \\BEGIN TRANSACTION;
    );
    errdefer db.exec("ROLLBACK;") catch {};

    try db.exec(
        \\CREATE INDEX IF NOT EXISTS idx_headwords_article ON headwords(article_id, kind, id);
        \\DROP TABLE IF EXISTS articles_fts;
        \\CREATE VIRTUAL TABLE articles_fts USING fts5(
        \\    body_text,
        \\    tokenize = 'unicode61 remove_diacritics 1'
        \\);
    );

    var sel = try db.prepare("SELECT id, body, compression FROM articles ORDER BY id ASC;");
    defer sel.deinit();

    var ins = try db.prepare("INSERT INTO articles_fts (rowid, body_text) VALUES (?1, ?2);");
    defer ins.deinit();

    var processed: u64 = 0;
    while (try sel.step()) {
        const art_id = sel.columnInt64(0);
        const body = sel.columnBlob(1);
        const compression = sel.columnInt(2);

        var html_owned: ?[]u8 = null;
        defer if (html_owned) |h| allocator.free(h);

        const html: []const u8 = switch (compression) {
            0 => body,
            1 => blk: {
                const dec = try compress.zlibDecompress(allocator, body);
                html_owned = dec;
                break :blk dec;
            },
            else => continue,
        };

        const plain = try text.extractPlainText(allocator, html);
        defer allocator.free(plain);

        if (plain.len > 0) {
            ins.reset();
            try ins.bindInt64(1, art_id);
            try ins.bindText(2, plain);
            try ins.execStep();
        }

        processed += 1;
        if (progress_cb) |cb| {
            if ((processed & 255) == 0) {
                cb(base_current + processed, eff_total, dict_id_z, user_data);
            }
        }
    }

    try db.exec(
        \\INSERT INTO articles_fts(articles_fts) VALUES('optimize');
        \\INSERT OR REPLACE INTO meta (key, value) VALUES ('has_body_fts', '1');
        \\COMMIT;
        \\PRAGMA journal_mode = DELETE;
    );

    if (progress_cb) |cb| {
        cb(base_current + processed, eff_total, dict_id_z, user_data);
    }

    return processed;
}

/// Drop the `articles_fts` table from a `.thedict` file and reclaim disk space via `VACUUM`.
pub fn dropBodyFtsIndex(allocator: Allocator, path: []const u8) !void {
    var db = try sqlite.Db.openReadWrite(allocator, path);
    defer db.close();

    try db.exec(
        \\DROP TABLE IF EXISTS articles_fts;
        \\INSERT OR REPLACE INTO meta (key, value) VALUES ('has_body_fts', '0');
        \\VACUUM;
        \\PRAGMA journal_mode = DELETE;
    );
}

const FormattedSnippet = struct {
    plain: []u8,
    html: []u8,
};

/// Convert an FTS5 snippet using `\x01` / `\x02` sentinels into both a clean plain-text
/// snippet and an HTML-escaped `<mark>...</mark>` snippet.
fn formatMarkedSnippet(allocator: Allocator, raw: []const u8) !FormattedSnippet {
    var plain: std.ArrayList(u8) = .empty;
    errdefer plain.deinit(allocator);
    try plain.ensureTotalCapacity(allocator, raw.len);

    var html_out: std.Io.Writer.Allocating = .init(allocator);
    errdefer html_out.deinit();
    const hw = &html_out.writer;

    var in_mark = false;
    for (raw) |c| {
        if (c == 0x01) {
            if (!in_mark) {
                try hw.writeAll("<mark>");
                in_mark = true;
            }
            continue;
        }
        if (c == 0x02) {
            if (in_mark) {
                try hw.writeAll("</mark>");
                in_mark = false;
            }
            continue;
        }
        try plain.append(allocator, c);
        switch (c) {
            '&' => try hw.writeAll("&amp;"),
            '<' => try hw.writeAll("&lt;"),
            '>' => try hw.writeAll("&gt;"),
            '"' => try hw.writeAll("&quot;"),
            '\'' => try hw.writeAll("&#39;"),
            else => try hw.writeByte(c),
        }
    }
    if (in_mark) {
        try hw.writeAll("</mark>");
    }

    return .{
        .plain = try plain.toOwnedSlice(allocator),
        .html = try html_out.toOwnedSlice(),
    };
}

fn hasWordChar(s: []const u8) bool {
    for (s) |c| {
        if (std.ascii.isAlphanumeric(c) or c >= 0x80) return true;
    }
    return false;
}

/// Build a safe FTS5 MATCH expression from user input for `articles_fts`:
/// - Requires at least 2 Unicode codepoints.
/// - Preserves balanced quoted phrases (`"solar system"`).
/// - Wraps every token in quotes so FTS5 operators (`NOT`, `OR`, `AND`, `NEAR`, `+`, `-`, `:`, `*`)
///   never trigger SQLite FTS5 syntax errors.
/// - Adds prefix wildcard `*` to the last unquoted token when its length >= 3 codepoints.
fn buildBodyFtsQuery(allocator: Allocator, raw_query: []const u8) !?[]u8 {
    const trimmed = std.mem.trim(u8, raw_query, " \t\r\n");
    if (text.utf8CodepointCount(trimmed) < 2) return null;

    const Token = struct {
        slice: []const u8,
        quoted_phrase: bool,
    };
    var tokens: std.ArrayList(Token) = .empty;
    defer tokens.deinit(allocator);

    var i: usize = 0;
    while (i < trimmed.len and tokens.items.len < 12) {
        while (i < trimmed.len and (trimmed[i] == ' ' or trimmed[i] == '\t' or trimmed[i] == '\r' or trimmed[i] == '\n')) : (i += 1) {}
        if (i >= trimmed.len) break;

        if (trimmed[i] == '"') {
            if (std.mem.indexOfScalarPos(u8, trimmed, i + 1, '"')) |close_q| {
                const inner = std.mem.trim(u8, trimmed[i + 1 .. close_q], " \t\r\n");
                if (inner.len > 0 and hasWordChar(inner)) {
                    try tokens.append(allocator, .{ .slice = inner, .quoted_phrase = true });
                }
                i = close_q + 1;
                continue;
            }
            // Unclosed quote: skip the quote char and parse the rest normally
            i += 1;
            continue;
        }

        const start = i;
        while (i < trimmed.len and trimmed[i] != ' ' and trimmed[i] != '\t' and trimmed[i] != '\r' and trimmed[i] != '\n' and trimmed[i] != '"') : (i += 1) {}
        const tok = trimmed[start..i];
        if (tok.len > 0 and hasWordChar(tok)) {
            try tokens.append(allocator, .{ .slice = tok, .quoted_phrase = false });
        }
    }

    if (tokens.items.len == 0) return null;

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    for (tokens.items, 0..) |tok, idx| {
        if (idx > 0) try out.append(allocator, ' ');
        try out.append(allocator, '"');
        for (tok.slice) |c| {
            if (c == '"') try out.append(allocator, '"');
            try out.append(allocator, c);
        }
        try out.append(allocator, '"');

        const is_last = idx + 1 == tokens.items.len;
        if (is_last and !tok.quoted_phrase and text.utf8CodepointCount(tok.slice) >= 3) {
            try out.append(allocator, '*');
        }
    }

    return try out.toOwnedSlice(allocator);
}

fn buildFtsPhrase(allocator: Allocator, s: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.append(allocator, '"');
    for (s) |c| {
        if (c == '"') try out.append(allocator, '"');
        try out.append(allocator, c);
    }
    try out.append(allocator, '"');
    return try out.toOwnedSlice(allocator);
}

fn buildFtsAndQuery(allocator: Allocator, segments: []const []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    for (segments, 0..) |seg, idx| {
        if (idx > 0) try out.append(allocator, ' ');
        try out.append(allocator, '"');
        for (seg) |c| {
            if (c == '"') try out.append(allocator, '"');
            try out.append(allocator, c);
        }
        try out.append(allocator, '"');
    }
    return try out.toOwnedSlice(allocator);
}

/// Build an FTS5 `OR` query of overlapping 3-codepoint trigrams from `s` (up to 16 trigrams).
fn buildTrigramOrQuery(allocator: Allocator, s: []const u8) !?[]u8 {
    var offsets: [65]usize = undefined;
    var cp_count: usize = 0;
    var i: usize = 0;
    while (i < s.len and cp_count < 64) {
        offsets[cp_count] = i;
        cp_count += 1;
        const n = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        i += @min(n, s.len - i);
    }
    offsets[cp_count] = i;

    if (cp_count < 3) return null;

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    const max_trigrams = @min(cp_count - 2, 16);
    var emitted: usize = 0;
    for (0..max_trigrams) |t| {
        const tri = s[offsets[t]..offsets[t + 3]];
        if (emitted > 0) try out.appendSlice(allocator, " OR ");
        try out.append(allocator, '"');
        for (tri) |c| {
            if (c == '"') try out.append(allocator, '"');
            try out.append(allocator, c);
        }
        try out.append(allocator, '"');
        emitted += 1;
    }

    if (emitted == 0) {
        out.deinit(allocator);
        return null;
    }
    return try out.toOwnedSlice(allocator);
}

/// Bounded Levenshtein edit distance on UTF-8 codepoints (returns null if > `max_dist`).
fn editDistanceBounded(a: []const u8, b: []const u8, max_dist: u8) ?u8 {
    var acps: [64]u21 = undefined;
    var bcps: [64]u21 = undefined;
    const alen = decodeCodepoints(a, &acps) orelse return null;
    const blen = decodeCodepoints(b, &bcps) orelse return null;

    const diff = if (alen > blen) alen - blen else blen - alen;
    if (diff > max_dist) return null;

    var prev: [65]u8 = undefined;
    var curr: [65]u8 = undefined;
    for (0..blen + 1) |j| prev[j] = @intCast(j);

    for (0..alen) |i| {
        curr[0] = @intCast(i + 1);
        var row_min: u8 = curr[0];
        for (0..blen) |j| {
            const cost: u8 = if (acps[i] == bcps[j]) 0 else 1;
            const del = prev[j + 1] +| 1;
            const ins = curr[j] +| 1;
            const sub = prev[j] +| cost;
            const v = @min(@min(del, ins), sub);
            curr[j + 1] = v;
            if (v < row_min) row_min = v;
        }
        if (row_min > max_dist) return null;
        @memcpy(prev[0 .. blen + 1], curr[0 .. blen + 1]);
    }

    return if (prev[blen] <= max_dist) prev[blen] else null;
}

fn decodeCodepoints(s: []const u8, buf: *[64]u21) ?usize {
    var count: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        if (count >= buf.len) return null;
        const n = std.unicode.utf8ByteSequenceLength(s[i]) catch return null;
        if (i + n > s.len) return null;
        buf[count] = std.unicode.utf8Decode(s[i .. i + n]) catch return null;
        count += 1;
        i += n;
    }
    return count;
}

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

test "dict_db FTS5 fallback finds substring and fuzzy typo matches" {
    const gpa = std.testing.allocator;
    const tmp_path = "/tmp/thedict_fts5_test.thedict";
    defer @import("fs_util.zig").removeFile(gpa, tmp_path);

    {
        var w = try Writer.create(gpa, tmp_path);
        defer w.deinit();

        const words = [_]struct { hw: []const u8, def: []const u8 }{
            .{ .hw = "berry", .def = "A small pulpy fruit." },
            .{ .hw = "berrybush", .def = "A bush bearing berries." },
            .{ .hw = "strawberry", .def = "A sweet red fruit." },
            .{ .hw = "blueberry", .def = "A small blue fruit." },
            .{ .hw = "New York", .def = "A city in the United States." },
            .{ .hw = "Serendipity", .def = "Finding valuable things by chance." },
        };
        for (words) |item| {
            const aid = try w.addArticle(item.def, item.hw);
            try w.addHeadword(item.hw, aid, .primary);
        }
        try w.finish("fts-dict", "FTS Dict", "FTS", "", "native");
    }

    var r = try Reader.open(gpa, tmp_path);
    defer r.close();
    try std.testing.expect(r.has_fts);

    // Substring match via FTS5 trigram: "berry" excludes exact/prefix ("berry", "berrybush")
    // and finds "blueberry", "strawberry"
    const sub_hits = try r.searchFallback("berry", 10);
    defer {
        for (sub_hits) |*h| @constCast(h).deinit(gpa);
        gpa.free(sub_hits);
    }
    try std.testing.expectEqual(@as(usize, 2), sub_hits.len);
    try std.testing.expectEqual(MatchTier.substring, sub_hits[0].match_tier);
    try std.testing.expectEqualStrings("blueberry", sub_hits[0].word);
    try std.testing.expectEqualStrings("strawberry", sub_hits[1].word);

    // Word inside phrase: "york" -> "New York"
    const phrase_hits = try r.searchFallback("york", 10);
    defer {
        for (phrase_hits) |*h| @constCast(h).deinit(gpa);
        gpa.free(phrase_hits);
    }
    try std.testing.expectEqual(@as(usize, 1), phrase_hits.len);
    try std.testing.expectEqualStrings("New York", phrase_hits[0].word);
    try std.testing.expectEqual(MatchTier.substring, phrase_hits[0].match_tier);

    // Typo / fuzzy match: "serendipiy" -> "Serendipity" (edit distance 1)
    const fuzzy_hits = try r.searchFallback("serendipiy", 10);
    defer {
        for (fuzzy_hits) |*h| @constCast(h).deinit(gpa);
        gpa.free(fuzzy_hits);
    }
    try std.testing.expectEqual(@as(usize, 1), fuzzy_hits.len);
    try std.testing.expectEqualStrings("Serendipity", fuzzy_hits[0].word);
    try std.testing.expectEqual(MatchTier.fuzzy, fuzzy_hits[0].match_tier);
    try std.testing.expectEqual(@as(u8, 1), fuzzy_hits[0].fuzzy_dist);
}

test "dict_db searchWildcard covers prefix, FTS5, covering-index, UTF-8 Cyrillic, and edge cases" {
    const gpa = std.testing.allocator;
    const tmp_path = "/tmp/thedict_wildcard_test.thedict";
    defer fs_util.removeFile(gpa, tmp_path);

    {
        var w = try Writer.create(gpa, tmp_path);
        defer w.deinit();

        const words = [_]struct { hw: []const u8, kind: HeadwordKind }{
            .{ .hw = "foobar", .kind = .primary },
            .{ .hw = "fooxxxbar", .kind = .primary },
            .{ .hw = "foobaz", .kind = .primary },
            .{ .hw = "action", .kind = .primary },
            .{ .hw = "nation", .kind = .primary },
            .{ .hw = "serendipity", .kind = .primary },
            .{ .hw = "cat", .kind = .primary },
            .{ .hw = "bat", .kind = .primary },
            .{ .hw = "hat", .kind = .alias },
            .{ .hw = "at", .kind = .primary },
            .{ .hw = "crane", .kind = .primary },
            .{ .hw = "slate", .kind = .primary },
            .{ .hw = "apple", .kind = .primary },
            .{ .hw = "Café", .kind = .primary },
            .{ .hw = "Їжак", .kind = .primary },
            .{ .hw = "їжк", .kind = .primary },
            .{ .hw = "їжаак", .kind = .primary },
            .{ .hw = "кі", .kind = .primary },
            .{ .hw = "слово", .kind = .primary },
            .{ .hw = "foo[1]bar", .kind = .primary },
            .{ .hw = "foo2bar", .kind = .primary },
        };
        for (words) |item| {
            const aid = try w.addArticle("<p>Definition</p>", item.hw);
            try w.addHeadword(item.hw, aid, item.kind);
        }
        try w.finish("wild-dict", "Wild Dict", "Wild", "", "native");
    }

    var r = try Reader.open(gpa, tmp_path);
    defer r.close();
    try std.testing.expect(r.has_fts);

    // Path A: leading literal prefix "foo*bar" (also tests ** collapsing via "foo**bar")
    {
        const hits = try r.searchWildcard("foo**bar", 10);
        defer {
            for (hits) |*h| @constCast(h).deinit(gpa);
            gpa.free(hits);
        }
        try std.testing.expectEqual(@as(usize, 4), hits.len);
        // Shorter first: foobar (6), foo2bar (7), foo[1]bar (9), fooxxxbar (9)
        try std.testing.expectEqualStrings("foobar", hits[0].word);
        try std.testing.expectEqualStrings("foo2bar", hits[1].word);
        try std.testing.expectEqualStrings("foo[1]bar", hits[2].word);
        try std.testing.expectEqualStrings("fooxxxbar", hits[3].word);
        try std.testing.expectEqual(MatchTier.wildcard, hits[0].match_tier);
    }

    // Path B: leading wildcard with >=3-char segment "*tion" (FTS5 trigram pre-filter)
    {
        const hits = try r.searchWildcard("*tion", 10);
        defer {
            for (hits) |*h| @constCast(h).deinit(gpa);
            gpa.free(hits);
        }
        try std.testing.expectEqual(@as(usize, 2), hits.len);
        try std.testing.expectEqualStrings("action", hits[0].word);
        try std.testing.expectEqualStrings("nation", hits[1].word);
    }

    // Path C: leading wildcard without 3-char segment "?at" (primary before alias, alphabetical)
    {
        const hits = try r.searchWildcard("?at", 10);
        defer {
            for (hits) |*h| @constCast(h).deinit(gpa);
            gpa.free(hits);
        }
        try std.testing.expectEqual(@as(usize, 3), hits.len);
        try std.testing.expectEqualStrings("bat", hits[0].word);
        try std.testing.expectEqualStrings("cat", hits[1].word);
        try std.testing.expectEqualStrings("hat", hits[2].word);
    }

    // Path C: Wordle-style "?????" (5 Unicode codepoints, includes Cyrillic "слово"!)
    {
        const hits = try r.searchWildcard("?????", 10);
        defer {
            for (hits) |*h| @constCast(h).deinit(gpa);
            gpa.free(hits);
        }
        try std.testing.expectEqual(@as(usize, 5), hits.len);
        try std.testing.expectEqualStrings("apple", hits[0].word);
        try std.testing.expectEqualStrings("crane", hits[1].word);
        try std.testing.expectEqualStrings("slate", hits[2].word);
        try std.testing.expectEqualStrings("слово", hits[3].word);
        try std.testing.expectEqualStrings("їжаак", hits[4].word);
    }

    // Multi-byte UTF-8 Cyrillic '?' matches exactly 1 codepoint (not 1 byte)
    {
        const hits = try r.searchWildcard("їж?к", 10);
        defer {
            for (hits) |*h| @constCast(h).deinit(gpa);
            gpa.free(hits);
        }
        try std.testing.expectEqual(@as(usize, 1), hits.len);
        try std.testing.expectEqualStrings("Їжак", hits[0].word);
    }

    // "????" matches 4-codepoint "Café" and "Їжак", NOT 2-codepoint 4-byte "кі"
    {
        const hits = try r.searchWildcard("????", 10);
        defer {
            for (hits) |*h| @constCast(h).deinit(gpa);
            gpa.free(hits);
        }
        try std.testing.expectEqual(@as(usize, 2), hits.len);
        try std.testing.expectEqualStrings("Café", hits[0].word);
        try std.testing.expectEqualStrings("Їжак", hits[1].word);
    }

    // Literal '[' escaping in SQLite GLOB: "foo[1]*" matches only "foo[1]bar", NOT "foo1bar" or "foo2bar"
    {
        const hits = try r.searchWildcard("foo[1]*", 10);
        defer {
            for (hits) |*h| @constCast(h).deinit(gpa);
            gpa.free(hits);
        }
        try std.testing.expectEqual(@as(usize, 1), hits.len);
        try std.testing.expectEqualStrings("foo[1]bar", hits[0].word);
    }

    // Degenerate *-only pattern returns empty slice
    {
        const hits = try r.searchWildcard("***", 10);
        defer gpa.free(hits);
        try std.testing.expectEqual(@as(usize, 0), hits.len);
    }

    // Legacy fallback when has_fts == false still works via covering index
    {
        r.has_fts = false;
        const hits = try r.searchWildcard("*tion", 10);
        defer {
            for (hits) |*h| @constCast(h).deinit(gpa);
            gpa.free(hits);
        }
        try std.testing.expectEqual(@as(usize, 2), hits.len);
        try std.testing.expectEqualStrings("action", hits[0].word);
        try std.testing.expectEqualStrings("nation", hits[1].word);
    }
}

test "dict_db buildBodyFtsIndex, searchBody, BM25, snippets, diacritics, and dropBodyFtsIndex" {
    const gpa = std.testing.allocator;
    const tmp_path = "/tmp/thedict_body_fts_test.thedict";
    defer fs_util.removeFile(gpa, tmp_path);

    {
        var w = try Writer.create(gpa, tmp_path);
        defer w.deinit();

        const a1 = try w.addArticle(
            "<style>.x{color:red}</style><div class=\"entry\"><p>A small European café serving espresso &amp; pastries in the solar system.</p></div>",
            "Bistro",
        );
        try w.addHeadword("Bistro", a1, .primary);
        try w.addHeadword("bistro-alias", a1, .alias);

        const a2 = try w.addArticle(
            "<div class=\"entry\"><p>Espresso espresso espresso! Strong Italian coffee brewed under pressure.</p></div>",
            "Espresso",
        );
        try w.addHeadword("Espresso", a2, .primary);

        const a3 = try w.addArticle(
            "<div class=\"entry\"><p>Невеликий колючий ссавець — їжак, що живе у лісах.</p></div>",
            "Hedgehog",
        );
        try w.addHeadword("Hedgehog", a3, .primary);

        const a4 = try w.addArticle(
            "<div class=\"entry\"><p>Programming in C++ and foo-bar notation for NOT OR AND tests.</p></div>",
            "Syntax",
        );
        try w.addHeadword("Syntax", a4, .primary);

        try w.finish("body-dict", "Body Dict", "Body", "", "native");
    }

    // Initially has_body_fts is false (not built at import time)
    {
        var r = try Reader.open(gpa, tmp_path);
        defer r.close();
        try std.testing.expect(!r.has_body_fts);
        const empty_hits = try r.searchBody("espresso", 10);
        defer gpa.free(empty_hits);
        try std.testing.expectEqual(@as(usize, 0), empty_hits.len);
    }

    // Build body FTS index on demand with progress callback
    const ProgressState = struct {
        calls: usize = 0,
        last_current: u64 = 0,
        last_total: u64 = 0,
    };
    var pstate = ProgressState{};
    const cb = struct {
        fn onProgress(current: u64, total: u64, _: [*:0]const u8, ud: ?*anyopaque) callconv(.c) void {
            const st: *ProgressState = @ptrCast(@alignCast(ud.?));
            st.calls += 1;
            st.last_current = current;
            st.last_total = total;
        }
    }.onProgress;

    const indexed = try buildBodyFtsIndex(gpa, tmp_path, "body-dict", 0, null, cb, &pstate);
    try std.testing.expectEqual(@as(u64, 4), indexed);
    try std.testing.expect(pstate.calls >= 2);
    try std.testing.expectEqual(@as(u64, 4), pstate.last_current);
    try std.testing.expectEqual(@as(u64, 4), pstate.last_total);

    {
        var r = try Reader.open(gpa, tmp_path);
        defer r.close();
        try std.testing.expect(r.has_body_fts);

        // BM25 ranking: "espresso" appears 3 times in Espresso vs 1 time in Bistro -> Espresso ranks first
        {
            const hits = try r.searchBody("espresso", 10);
            defer {
                for (hits) |*h| @constCast(h).deinit(gpa);
                gpa.free(hits);
            }
            try std.testing.expectEqual(@as(usize, 2), hits.len);
            try std.testing.expectEqualStrings("Espresso", hits[0].word);
            try std.testing.expectEqualStrings("Bistro", hits[1].word);
            try std.testing.expectEqual(MatchTier.body, hits[0].match_tier);
            try std.testing.expect(!hits[0].exact);
            try std.testing.expect(hits[0].snippet_html != null);
            try std.testing.expect(std.mem.indexOf(u8, hits[0].snippet_html.?, "<mark>") != null);
            try std.testing.expect(std.mem.indexOf(u8, hits[0].snippet_html.?, "</mark>") != null);
            // Plain snippet must not contain sentinel bytes or <mark>
            try std.testing.expect(std.mem.indexOf(u8, hits[0].snippet, "<mark>") == null);
            try std.testing.expect(std.mem.indexOfScalar(u8, hits[0].snippet, 0x01) == null);
        }

        // Latin diacritics folded (remove_diacritics 1): "cafe" matches "café" and HTML entities are escaped
        {
            const hits = try r.searchBody("cafe", 10);
            defer {
                for (hits) |*h| @constCast(h).deinit(gpa);
                gpa.free(hits);
            }
            try std.testing.expectEqual(@as(usize, 1), hits.len);
            try std.testing.expectEqualStrings("Bistro", hits[0].word);
            try std.testing.expect(std.mem.indexOf(u8, hits[0].snippet_html.?, "&amp;") != null);
        }

        // Ukrainian Cyrillic: "їжак" matches, "іжак" does NOT merge with "їжак" under remove_diacritics 1
        {
            const hits_yi = try r.searchBody("їжак", 10);
            defer {
                for (hits_yi) |*h| @constCast(h).deinit(gpa);
                gpa.free(hits_yi);
            }
            try std.testing.expectEqual(@as(usize, 1), hits_yi.len);
            try std.testing.expectEqualStrings("Hedgehog", hits_yi[0].word);

            const hits_i = try r.searchBody("іжак", 10);
            defer {
                for (hits_i) |*h| @constCast(h).deinit(gpa);
                gpa.free(hits_i);
            }
            try std.testing.expectEqual(@as(usize, 0), hits_i.len);
        }

        // Quoted phrase query & prefix on last token
        {
            const hits = try r.searchBody("\"solar system\"", 10);
            defer {
                for (hits) |*h| @constCast(h).deinit(gpa);
                gpa.free(hits);
            }
            try std.testing.expectEqual(@as(usize, 1), hits.len);
            try std.testing.expectEqualStrings("Bistro", hits[0].word);

            const pref_hits = try r.searchBody("espres", 10);
            defer {
                for (pref_hits) |*h| @constCast(h).deinit(gpa);
                gpa.free(pref_hits);
            }
            try std.testing.expectEqual(@as(usize, 2), pref_hits.len);
        }

        // Special FTS5 syntax chars & operators never error
        const tricky = [_][]const u8{
            "c++",
            "foo-bar",
            "NOT OR AND",
            "\"unclosed quote",
            "+++ --- ???",
            "a",
        };
        for (tricky) |q| {
            const hits = try r.searchBody(q, 10);
            defer {
                for (hits) |*h| @constCast(h).deinit(gpa);
                gpa.free(hits);
            }
        }
    }

    // Drop body FTS index and verify has_body_fts resets to false
    try dropBodyFtsIndex(gpa, tmp_path);
    {
        var r = try Reader.open(gpa, tmp_path);
        defer r.close();
        try std.testing.expect(!r.has_body_fts);
    }
}

test "dict_db getCssForTheme filters dark alternate stylesheets and orders them after base CSS" {
    const gpa = std.testing.allocator;
    const tmp_path = "/tmp/thedict_css_theme_test.thedict";
    defer @import("fs_util.zig").removeFile(gpa, tmp_path);

    // Classifier unit checks
    try std.testing.expect(isDarkStylesheetPath("~/css/night.css"));
    try std.testing.expect(isDarkStylesheetPath("dark.css"));
    try std.testing.expect(isDarkStylesheetPath("styles/aard-night.css"));
    try std.testing.expect(isDarkStylesheetPath("styles\\THEME_DARK.CSS"));
    try std.testing.expect(isDarkStylesheetPath("dict_night.css"));
    try std.testing.expect(isDarkStylesheetPath("dict-dark.css"));
    try std.testing.expect(!isDarkStylesheetPath("~/css/default.css"));
    try std.testing.expect(!isDarkStylesheetPath("webster1913.css"));
    try std.testing.expect(!isDarkStylesheetPath("midnight.css"));
    try std.testing.expect(!isDarkStylesheetPath("darkmode/style.css"));

    {
        var w = try Writer.create(gpa, tmp_path);
        defer w.deinit();

        const aid = try w.addArticle("<p>A written work.</p>", "A written work.");
        try w.addHeadword("Book", aid, .primary);
        // Note: "css/dark.css" sorts alphabetically BEFORE "css/default.css",
        // while "css/night.css" sorts AFTER "css/default.css".
        try w.addResource("css/dark.css", "text/css", "a { color: gold; }");
        try w.addResource("css/default.css", "text/css", "body { background: white; color: black; }");
        try w.addResource("css/night.css", "text/css", "body { background: black; color: #ddd; }");
        try w.addResource("css/aard-night.css", "text/css", ".pron { color: orangered; }");
        try w.addResource("css/midnight.css", "text/css", ".note { font-style: italic; }");
        try w.finish("css-theme-test", "CSS Theme Test", "CSS", "", "slob");
    }

    var r = try Reader.open(gpa, tmp_path);
    defer r.close();

    // Light / Sepia (is_dark == false): only base stylesheets (default.css + midnight.css), NO dark alternates
    const light_css = try r.getCssForTheme(false);
    defer gpa.free(light_css);
    try std.testing.expect(std.mem.indexOf(u8, light_css, "background: white") != null);
    try std.testing.expect(std.mem.indexOf(u8, light_css, ".note { font-style: italic; }") != null);
    try std.testing.expect(std.mem.indexOf(u8, light_css, "background: black") == null);
    try std.testing.expect(std.mem.indexOf(u8, light_css, "color: gold") == null);
    try std.testing.expect(std.mem.indexOf(u8, light_css, "orangered") == null);

    // Dark (is_dark == true): base stylesheets FIRST, dark alternates AFTER (even though dark.css < default.css)
    const dark_css = try r.getCssForTheme(true);
    defer gpa.free(dark_css);
    const default_pos = std.mem.indexOf(u8, dark_css, "background: white").?;
    const midnight_pos = std.mem.indexOf(u8, dark_css, ".note { font-style: italic; }").?;
    const dark_pos = std.mem.indexOf(u8, dark_css, "color: gold").?;
    const night_pos = std.mem.indexOf(u8, dark_css, "background: black").?;
    const aard_night_pos = std.mem.indexOf(u8, dark_css, "orangered").?;
    try std.testing.expect(default_pos < dark_pos);
    try std.testing.expect(midnight_pos < dark_pos);
    try std.testing.expect(default_pos < night_pos);
    try std.testing.expect(midnight_pos < aard_night_pos);
}

test "dict_db Reader.randomEntry determinism, rich preference, and tiny fallback" {
    const gpa = std.testing.allocator;
    const rich_path = "/tmp/thedict_random_rich_test.thedict";
    const tiny_path = "/tmp/thedict_random_tiny_test.thedict";
    const empty_path = "/tmp/thedict_random_empty_test.thedict";
    defer {
        fs_util.removeFile(gpa, rich_path);
        fs_util.removeFile(gpa, tiny_path);
        fs_util.removeFile(gpa, empty_path);
    }

    // 1. Empty dictionary -> null
    {
        var w = try Writer.create(gpa, empty_path);
        defer w.deinit();
        try w.finish("empty", "Empty", "Empty", "", "native");
    }
    {
        var r = try Reader.open(gpa, empty_path);
        defer r.close();
        try std.testing.expect((try r.randomEntry(42)) == null);
    }

    // 2. Rich dictionary with a mix of rich primary entries, short entries, and aliases
    {
        var w = try Writer.create(gpa, rich_path);
        defer w.deinit();

        const words = [_]struct { word: []const u8, body: []const u8 }{
            .{ .word = "alacrity", .body = "<p>Brisk and cheerful readiness to act or respond quickly.</p>" },
            .{ .word = "ephemeral", .body = "<p>Lasting for a very short time; transitory and fleeting.</p>" },
            .{ .word = "halcyon", .body = "<p>Denoting a period of time in the past that was idyllically happy and peaceful.</p>" },
            .{ .word = "luminous", .body = "<p>Full of or shedding light; bright or shining, especially in the dark.</p>" },
            .{ .word = "mellifluous", .body = "<p>Sweet or musical; pleasant and smooth to hear.</p>" },
            .{ .word = "serendipity", .body = "<p>The occurrence of finding valuable or agreeable things not sought for.</p>" },
        };
        for (words) |entry| {
            const aid = try w.addArticle(entry.body, entry.word);
            try w.addHeadword(entry.word, aid, .primary);
        }
        // Short word + alias should be skipped when rich entries exist
        const short_aid = try w.addArticle("<p>An interjection.</p>", "oh");
        try w.addHeadword("oh", short_aid, .primary);
        try w.addHeadword("serendipitous", 6, .alias);

        try w.finish("rich", "Rich Test", "Rich", "", "native");
    }
    {
        var r = try Reader.open(gpa, rich_path);
        defer r.close();

        var hit1 = (try r.randomEntry(20260101)).?;
        defer hit1.deinit(gpa);
        var hit2 = (try r.randomEntry(20260101)).?;
        defer hit2.deinit(gpa);

        // Deterministic for identical seed
        try std.testing.expectEqualStrings(hit1.word, hit2.word);
        try std.testing.expectEqual(hit1.article_id, hit2.article_id);
        try std.testing.expectEqual(HeadwordKind.primary, hit1.kind);
        try std.testing.expect(hit1.word.len >= 3);
        try std.testing.expect(hit1.snippet.len >= 24);

        // Different seeds produce varied results and never pick "oh" or alias
        var distinct = std.StringHashMap(void).init(gpa);
        defer {
            var it = distinct.keyIterator();
            while (it.next()) |k| gpa.free(k.*);
            distinct.deinit();
        }
        for (0..32) |i| {
            var h = (try r.randomEntry(@intCast(i + 1))).?;
            defer h.deinit(gpa);
            try std.testing.expect(!std.mem.eql(u8, h.word, "oh"));
            try std.testing.expectEqual(HeadwordKind.primary, h.kind);
            if (!distinct.contains(h.word)) {
                try distinct.put(try gpa.dupe(u8, h.word), {});
            }
        }
        try std.testing.expect(distinct.count() >= 3);
    }

    // 3. Tiny dictionary with only short word & short snippet still returns a hit via fallback
    {
        var w = try Writer.create(gpa, tiny_path);
        defer w.deinit();
        const aid = try w.addArticle("<p>Ok.</p>", "ok");
        try w.addHeadword("ok", aid, .primary);
        try w.finish("tiny", "Tiny", "Tiny", "", "native");
    }
    {
        var r = try Reader.open(gpa, tiny_path);
        defer r.close();
        var hit = (try r.randomEntry(7)).?;
        defer hit.deinit(gpa);
        try std.testing.expectEqualStrings("ok", hit.word);
    }
}
