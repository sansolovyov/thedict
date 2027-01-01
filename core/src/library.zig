const std = @import("std");
const Allocator = std.mem.Allocator;
const sqlite = @import("sqlite.zig");
const dict_db = @import("dict_db.zig");
const morphology = @import("morphology.zig");
const pronunciation = @import("pronunciation.zig");
const render = @import("render.zig");
const text = @import("text.zig");
const fs_util = @import("fs_util.zig");
const mdict = @import("importers/mdict.zig");
const slob = @import("importers/slob.zig");
const stardict = @import("importers/stardict.zig");
const dsl = @import("importers/dsl.zig");

pub const DictRecord = struct {
    id: []u8,
    path: []u8,
    title: []u8,
    short_title: []u8,
    description: []u8,
    source_format: []u8,
    index_language: []u8,
    enabled: bool,
    sort_order: i32,
    css_mode: render.CssMode,
    entry_count: i64,
    added_at: i64,
    has_body_fts: bool = false,

    pub fn deinit(self: *DictRecord, allocator: Allocator) void {
        allocator.free(self.id);
        allocator.free(self.path);
        allocator.free(self.title);
        allocator.free(self.short_title);
        allocator.free(self.description);
        allocator.free(self.source_format);
        allocator.free(self.index_language);
        self.* = undefined;
    }
};

pub const HistorySort = enum(i32) {
    recent = 0,
    most_looked_up = 1,

    pub fn fromInt(v: i32) HistorySort {
        return switch (v) {
            1 => .most_looked_up,
            else => .recent,
        };
    }
};

pub const GroupRecord = struct {
    id: []u8,
    name: []u8,
    icon: []u8,
    sort_order: i32,
    dict_ids: [][]u8,

    pub fn deinit(self: *GroupRecord, allocator: Allocator) void {
        allocator.free(self.id);
        allocator.free(self.name);
        allocator.free(self.icon);
        for (self.dict_ids) |d| allocator.free(d);
        allocator.free(self.dict_ids);
        self.* = undefined;
    }
};

const FilterScope = union(enum) {
    all_enabled,
    single_dict: []const u8,
    group: []const u8,
};

const TargetDict = struct {
    dict: *OpenDict,
    effective_order: i32,
};

const OpenDict = struct {
    record: DictRecord,
    reader: ?dict_db.Reader,

    fn deinit(self: *OpenDict, allocator: Allocator) void {
        if (self.reader) |*r| r.close();
        self.record.deinit(allocator);
    }
};

pub const LemmaPackRecord = struct {
    id: []u8,
    path: []u8,
    lang: []u8,
    title: []u8,
    source: []u8,
    enabled: bool,
    sort_order: i32,
    form_count: i64,
    added_at: i64,

    pub fn deinit(self: *LemmaPackRecord, allocator: Allocator) void {
        allocator.free(self.id);
        allocator.free(self.path);
        allocator.free(self.lang);
        allocator.free(self.title);
        allocator.free(self.source);
        self.* = undefined;
    }
};

const OpenLemmaPack = struct {
    record: LemmaPackRecord,
    reader: ?morphology.Reader,

    fn deinit(self: *OpenLemmaPack, allocator: Allocator) void {
        if (self.reader) |*r| r.close();
        self.record.deinit(allocator);
    }
};

pub const Library = struct {
    allocator: Allocator,
    data_dir: []u8,
    dicts_dir: []u8,
    lemmas_dir: []u8,
    db: sqlite.Db,
    dicts: std.ArrayList(OpenDict),
    lemma_packs: std.ArrayList(OpenLemmaPack),
    groups: std.ArrayList(GroupRecord),

    pub fn open(allocator: Allocator, data_dir: []const u8) !*Library {
        const lib = try allocator.create(Library);
        errdefer allocator.destroy(lib);

        const dir_copy = try allocator.dupe(u8, data_dir);
        errdefer allocator.free(dir_copy);

        const dicts_dir = try fs_util.joinPath(allocator, dir_copy, "dicts");
        errdefer allocator.free(dicts_dir);

        const lemmas_dir = try fs_util.joinPath(allocator, dir_copy, "lemmas");
        errdefer allocator.free(lemmas_dir);

        try fs_util.mkdirAll(allocator, dir_copy);
        try fs_util.mkdirAll(allocator, dicts_dir);
        try fs_util.mkdirAll(allocator, lemmas_dir);

        const lib_db_path = try fs_util.joinPath(allocator, dir_copy, "library.db");
        defer allocator.free(lib_db_path);

        var db = try sqlite.Db.openReadWrite(allocator, lib_db_path);
        errdefer db.close();

        try db.exec(
            \\PRAGMA journal_mode = WAL;
            \\PRAGMA synchronous = NORMAL;
            \\PRAGMA foreign_keys = ON;
            \\CREATE TABLE IF NOT EXISTS dictionaries (
            \\    id            TEXT PRIMARY KEY,
            \\    path          TEXT NOT NULL,
            \\    title         TEXT NOT NULL,
            \\    short_title   TEXT NOT NULL,
            \\    description   TEXT NOT NULL DEFAULT '',
            \\    source_format TEXT NOT NULL DEFAULT '',
            \\    index_language TEXT NOT NULL DEFAULT '',
            \\    enabled       INTEGER NOT NULL DEFAULT 1,
            \\    sort_order    INTEGER NOT NULL DEFAULT 0,
            \\    css_mode      INTEGER NOT NULL DEFAULT 0,
            \\    entry_count   INTEGER NOT NULL DEFAULT 0,
            \\    added_at      INTEGER NOT NULL
            \\);
            \\CREATE TABLE IF NOT EXISTS lemma_packs (
            \\    id            TEXT PRIMARY KEY,
            \\    path          TEXT NOT NULL,
            \\    lang          TEXT NOT NULL DEFAULT '',
            \\    title         TEXT NOT NULL,
            \\    source        TEXT NOT NULL DEFAULT '',
            \\    enabled       INTEGER NOT NULL DEFAULT 1,
            \\    sort_order    INTEGER NOT NULL DEFAULT 0,
            \\    form_count    INTEGER NOT NULL DEFAULT 0,
            \\    added_at      INTEGER NOT NULL
            \\);
            \\CREATE TABLE IF NOT EXISTS groups (
            \\    id            TEXT PRIMARY KEY,
            \\    name          TEXT NOT NULL,
            \\    icon          TEXT NOT NULL DEFAULT '',
            \\    sort_order    INTEGER NOT NULL DEFAULT 0,
            \\    updated_at    INTEGER NOT NULL DEFAULT 0,
            \\    deleted_at    INTEGER NOT NULL DEFAULT 0
            \\);
            \\CREATE TABLE IF NOT EXISTS group_dictionaries (
            \\    group_id      TEXT NOT NULL REFERENCES groups(id) ON DELETE CASCADE,
            \\    dict_id       TEXT NOT NULL,
            \\    sort_order    INTEGER NOT NULL DEFAULT 0,
            \\    PRIMARY KEY (group_id, dict_id)
            \\);
            \\CREATE INDEX IF NOT EXISTS idx_group_dicts_order ON group_dictionaries(group_id, sort_order ASC);
            \\CREATE TABLE IF NOT EXISTS history (
            \\    id            INTEGER PRIMARY KEY AUTOINCREMENT,
            \\    word          TEXT NOT NULL,
            \\    norm_key      TEXT NOT NULL UNIQUE,
            \\    dict_id       TEXT NOT NULL DEFAULT '',
            \\    looked_up_at  INTEGER NOT NULL,
            \\    lookup_count  INTEGER NOT NULL DEFAULT 1,
            \\    deleted_at    INTEGER NOT NULL DEFAULT 0
            \\);
            \\CREATE INDEX IF NOT EXISTS idx_history_time ON history(looked_up_at DESC);
            \\CREATE TABLE IF NOT EXISTS bookmarks (
            \\    id            INTEGER PRIMARY KEY AUTOINCREMENT,
            \\    word          TEXT NOT NULL,
            \\    norm_key      TEXT NOT NULL,
            \\    dict_id       TEXT NOT NULL DEFAULT '',
            \\    snippet       TEXT NOT NULL DEFAULT '',
            \\    note          TEXT NOT NULL DEFAULT '',
            \\    collection    TEXT NOT NULL DEFAULT '',
            \\    created_at    INTEGER NOT NULL,
            \\    updated_at    INTEGER NOT NULL DEFAULT 0,
            \\    deleted_at    INTEGER NOT NULL DEFAULT 0,
            \\    UNIQUE(norm_key, dict_id)
            \\);
            \\CREATE INDEX IF NOT EXISTS idx_bookmarks_time ON bookmarks(created_at DESC);
        );

        try migrateLibrarySchema(&db);

        lib.* = .{
            .allocator = allocator,
            .data_dir = dir_copy,
            .dicts_dir = dicts_dir,
            .lemmas_dir = lemmas_dir,
            .db = db,
            .dicts = .empty,
            .lemma_packs = .empty,
            .groups = .empty,
        };

        try lib.reloadDicts();
        try lib.reloadLemmaPacks();
        try lib.reloadGroups();
        return lib;
    }

    pub fn close(self: *Library) void {
        for (self.groups.items) |*g| g.deinit(self.allocator);
        self.groups.deinit(self.allocator);
        for (self.dicts.items) |*d| d.deinit(self.allocator);
        self.dicts.deinit(self.allocator);
        for (self.lemma_packs.items) |*p| p.deinit(self.allocator);
        self.lemma_packs.deinit(self.allocator);
        self.db.close();
        self.allocator.free(self.lemmas_dir);
        self.allocator.free(self.dicts_dir);
        self.allocator.free(self.data_dir);
        self.allocator.destroy(self);
    }

    pub fn reloadDicts(self: *Library) !void {
        for (self.dicts.items) |*d| d.deinit(self.allocator);
        self.dicts.clearRetainingCapacity();

        var stmt = try self.db.prepare(
            \\SELECT id, path, title, short_title, description, source_format,
            \\       index_language, enabled, sort_order, css_mode, entry_count, added_at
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
                .index_language = try self.allocator.dupe(u8, stmt.columnText(6)),
                .enabled = stmt.columnInt(7) != 0,
                .sort_order = stmt.columnInt(8),
                .css_mode = render.CssMode.fromInt(stmt.columnInt(9)),
                .entry_count = stmt.columnInt64(10),
                .added_at = stmt.columnInt64(11),
            };
            errdefer rec.deinit(self.allocator);

            const full_path = try self.resolveDictPath(rec.path);
            defer self.allocator.free(full_path);

            var reader: ?dict_db.Reader = dict_db.Reader.open(self.allocator, full_path) catch null;
            rec.has_body_fts = if (reader) |r| r.has_body_fts else false;
            // Lazily backfill index_language from `.thedict` meta for pre-existing dictionaries
            if (rec.index_language.len == 0) {
                if (reader) |*r| {
                    if (r.readMeta()) |m| {
                        var meta = m;
                        defer meta.deinit(self.allocator);
                        if (meta.index_language.len > 0) {
                            const next_lang = try self.allocator.dupe(u8, meta.index_language);
                            self.allocator.free(rec.index_language);
                            rec.index_language = next_lang;
                            if (self.db.prepare("UPDATE dictionaries SET index_language = ?1 WHERE id = ?2;")) |u_stmt| {
                                var upd = u_stmt;
                                defer upd.deinit();
                                upd.bindText(1, rec.index_language) catch {};
                                upd.bindText(2, rec.id) catch {};
                                upd.execStep() catch {};
                            } else |_| {}
                        }
                    } else |_| {}
                }
            }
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

    /// Import a StarDict (`.ifo` + sibling `.idx`, `.dict`/`.dict.dz`, optional `.syn` and `res/`)
    /// into `data_dir/dicts/<id>.thedict` and register it.
    pub fn importStardictJson(self: *Library, ifo_path: []const u8) ![]u8 {
        const stem = fs_util.fileStem(ifo_path);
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

        try stardict.importToDictDb(self.allocator, ifo_path, dict_id, out_path);
        return try self.registerDictFile(rel_path, out_path, dict_id);
    }

    /// Import an ABBYY Lingvo DSL dictionary (`.dsl` or `.dsl.dz`, plus optional `.ann`,
    /// `_abrv.dsl`, icon, and sibling media) into `data_dir/dicts/<id>.thedict` and register it.
    pub fn importDslJson(self: *Library, dsl_path: []const u8) ![]u8 {
        const stem = dsl.dslStem(dsl_path);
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

        try dsl.importToDictDb(self.allocator, dsl_path, dict_id, out_path);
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
            \\  (id, path, title, short_title, description, source_format, index_language, enabled, sort_order, css_mode, entry_count, added_at)
            \\VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, 1, ?8, 0, ?9, ?10);
        );
        defer stmt.deinit();
        try stmt.bindText(1, dict_id);
        try stmt.bindText(2, stored_path);
        try stmt.bindText(3, meta.title);
        try stmt.bindText(4, meta.short_title);
        try stmt.bindText(5, meta.description);
        try stmt.bindText(6, meta.source_format);
        try stmt.bindText(7, meta.index_language);
        try stmt.bindInt(8, sort_order);
        try stmt.bindInt64(9, meta.entry_count);
        try stmt.bindInt64(10, now);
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
        var del_gd = try self.db.prepare("DELETE FROM group_dictionaries WHERE dict_id = ?1;");
        defer del_gd.deinit();
        try del_gd.bindText(1, dict_id);
        try del_gd.execStep();

        var stmt = try self.db.prepare("DELETE FROM dictionaries WHERE id = ?1;");
        defer stmt.deinit();
        try stmt.bindText(1, dict_id);
        try stmt.execStep();
        try self.reloadDicts();
        try self.reloadGroups();

        if (path_to_delete) |p| {
            fs_util.removeFile(self.allocator, p);
        }
    }

    // --- Lemma Packs (Morphology) ---

    pub fn reloadLemmaPacks(self: *Library) !void {
        for (self.lemma_packs.items) |*p| p.deinit(self.allocator);
        self.lemma_packs.clearRetainingCapacity();

        var stmt = try self.db.prepare(
            \\SELECT id, path, lang, title, source, enabled, sort_order, form_count, added_at
            \\FROM lemma_packs
            \\ORDER BY sort_order ASC, added_at ASC;
        );
        defer stmt.deinit();

        while (try stmt.step()) {
            var rec = LemmaPackRecord{
                .id = try self.allocator.dupe(u8, stmt.columnText(0)),
                .path = try self.allocator.dupe(u8, stmt.columnText(1)),
                .lang = try self.allocator.dupe(u8, stmt.columnText(2)),
                .title = try self.allocator.dupe(u8, stmt.columnText(3)),
                .source = try self.allocator.dupe(u8, stmt.columnText(4)),
                .enabled = stmt.columnInt(5) != 0,
                .sort_order = stmt.columnInt(6),
                .form_count = stmt.columnInt64(7),
                .added_at = stmt.columnInt64(8),
            };
            errdefer rec.deinit(self.allocator);

            const full_path = try self.resolveDictPath(rec.path);
            defer self.allocator.free(full_path);

            const reader: ?morphology.Reader = morphology.Reader.open(self.allocator, full_path) catch null;
            try self.lemma_packs.append(self.allocator, .{
                .record = rec,
                .reader = reader,
            });
        }
    }

    fn nextUniqueLemmaPackId(self: *Library, base_slug: []const u8) ![]u8 {
        var candidate = try self.allocator.dupe(u8, base_slug);
        var suffix: usize = 2;
        while (true) {
            var exists = false;
            for (self.lemma_packs.items) |p| {
                if (std.mem.eql(u8, p.record.id, candidate)) {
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

    fn nextLemmaPackSortOrder(self: *const Library) i32 {
        var max_order: i32 = -1;
        for (self.lemma_packs.items) |p| {
            if (p.record.sort_order > max_order) max_order = p.record.sort_order;
        }
        return max_order + 1;
    }

    /// Import a TSV (`form\tlemma[\trank]`) into `data_dir/lemmas/<id>.lemma` and register it.
    pub fn importLemmasTsvJson(
        self: *Library,
        tsv_path: []const u8,
        lang: []const u8,
        title: []const u8,
    ) ![]u8 {
        const stem = fs_util.fileStem(tsv_path);
        const slug = try text.slugify(self.allocator, if (title.len > 0) title else stem);
        defer self.allocator.free(slug);
        const pack_id = try self.nextUniqueLemmaPackId(slug);
        defer self.allocator.free(pack_id);

        const rel_path = try std.fmt.allocPrint(self.allocator, "lemmas/{s}.lemma", .{pack_id});
        defer self.allocator.free(rel_path);
        const out_path = try fs_util.joinPath(self.allocator, self.data_dir, rel_path);
        defer self.allocator.free(out_path);

        fs_util.removeFile(self.allocator, out_path);
        errdefer fs_util.removeFile(self.allocator, out_path);

        try morphology.importTsvToLemmaDb(self.allocator, tsv_path, pack_id, lang, title, out_path);
        return try self.registerLemmaPackFile(rel_path, out_path, pack_id);
    }

    /// Attach an existing `.lemma` SQLite pack in-place without re-importing.
    pub fn attachLemmaPackJson(self: *Library, lemma_path: []const u8) ![]u8 {
        var r = try morphology.Reader.open(self.allocator, lemma_path);
        var meta = try r.readMeta();
        r.close();
        defer meta.deinit(self.allocator);

        const base = if (meta.id.len > 0) meta.id else fs_util.fileStem(lemma_path);
        const slug = try text.slugify(self.allocator, base);
        defer self.allocator.free(slug);
        const pack_id = try self.nextUniqueLemmaPackId(slug);
        defer self.allocator.free(pack_id);

        return try self.registerLemmaPackFile(lemma_path, lemma_path, pack_id);
    }

    fn registerLemmaPackFile(
        self: *Library,
        stored_path: []const u8,
        full_path: []const u8,
        pack_id: []const u8,
    ) ![]u8 {
        var r = try morphology.Reader.open(self.allocator, full_path);
        var meta = try r.readMeta();
        r.close();
        defer meta.deinit(self.allocator);

        const sort_order = self.nextLemmaPackSortOrder();
        const now = fs_util.unixTimestamp();

        var stmt = try self.db.prepare(
            \\INSERT OR REPLACE INTO lemma_packs
            \\  (id, path, lang, title, source, enabled, sort_order, form_count, added_at)
            \\VALUES (?1, ?2, ?3, ?4, ?5, 1, ?6, ?7, ?8);
        );
        defer stmt.deinit();
        try stmt.bindText(1, pack_id);
        try stmt.bindText(2, stored_path);
        try stmt.bindText(3, meta.lang);
        try stmt.bindText(4, meta.title);
        try stmt.bindText(5, meta.source);
        try stmt.bindInt(6, sort_order);
        try stmt.bindInt64(7, meta.form_count);
        try stmt.bindInt64(8, now);
        try stmt.execStep();

        try self.reloadLemmaPacks();

        for (self.lemma_packs.items) |p| {
            if (std.mem.eql(u8, p.record.id, pack_id)) {
                return try formatLemmaPackRecordJson(self.allocator, &p.record);
            }
        }
        return error.LemmaPackNotFound;
    }

    pub fn listLemmaPacksJson(self: *Library) ![]u8 {
        var out: std.Io.Writer.Allocating = .init(self.allocator);
        errdefer out.deinit();
        const w = &out.writer;

        try w.writeByte('[');
        for (self.lemma_packs.items, 0..) |p, i| {
            if (i > 0) try w.writeByte(',');
            try writeLemmaPackRecordJson(w, &p.record);
        }
        try w.writeByte(']');
        return try out.toOwnedSlice();
    }

    pub fn setLemmaPackEnabled(self: *Library, pack_id: []const u8, enabled: bool) !void {
        var stmt = try self.db.prepare("UPDATE lemma_packs SET enabled = ?1 WHERE id = ?2;");
        defer stmt.deinit();
        try stmt.bindInt(1, if (enabled) 1 else 0);
        try stmt.bindText(2, pack_id);
        try stmt.execStep();
        try self.reloadLemmaPacks();
    }

    pub fn removeLemmaPack(self: *Library, pack_id: []const u8, delete_file: bool) !void {
        var path_to_delete: ?[]u8 = null;
        defer if (path_to_delete) |p| self.allocator.free(p);

        if (delete_file) {
            for (self.lemma_packs.items) |p| {
                if (std.mem.eql(u8, p.record.id, pack_id)) {
                    path_to_delete = try self.resolveDictPath(p.record.path);
                    break;
                }
            }
        }

        var stmt = try self.db.prepare("DELETE FROM lemma_packs WHERE id = ?1;");
        defer stmt.deinit();
        try stmt.bindText(1, pack_id);
        try stmt.execStep();
        try self.reloadLemmaPacks();

        if (path_to_delete) |p| {
            fs_util.removeFile(self.allocator, p);
        }
    }

    /// Resolve normalized candidate lemmas for `norm_q` using enabled `.lemma` packs,
    /// built-in English fallback, phrasal head-word lemmatization, and optional `extra_lemmas`.
    fn resolveLemmas(
        self: *Library,
        norm_q: []const u8,
        extra_lemmas: []const []const u8,
    ) ![][]u8 {
        if (norm_q.len < 2 or text.isWildcardQuery(norm_q)) return &.{};

        var out: std.ArrayList([]u8) = .empty;
        errdefer {
            for (out.items) |s| self.allocator.free(s);
            out.deinit(self.allocator);
        }

        const cap = morphology.MAX_LEMMA_CANDIDATES;

        // 1. Enabled `.lemma` packs in sort_order
        for (self.lemma_packs.items) |*p| {
            if (!p.record.enabled) continue;
            const reader = &(p.reader orelse continue);
            try reader.lookupLemmas(self.allocator, norm_q, &out, cap);
            if (out.items.len >= cap) break;
        }

        // 2. Built-in English fallback for single ASCII words
        if (out.items.len < cap and std.mem.indexOfScalar(u8, norm_q, ' ') == null) {
            try morphology.resolveEnglishBuiltin(self.allocator, norm_q, &out, cap);
        }

        // 3. Phrasal head-word fallback for 2-3 word expressions (e.g. "gave up" -> "give up")
        if (out.items.len < cap) {
            if (std.mem.indexOfScalar(u8, norm_q, ' ')) |first_sp| {
                const head = norm_q[0..first_sp];
                const tail = norm_q[first_sp..]; // includes leading space
                var head_lemmas: std.ArrayList([]u8) = .empty;
                defer {
                    for (head_lemmas.items) |s| self.allocator.free(s);
                    head_lemmas.deinit(self.allocator);
                }
                for (self.lemma_packs.items) |*p| {
                    if (!p.record.enabled) continue;
                    const reader = &(p.reader orelse continue);
                    try reader.lookupLemmas(self.allocator, head, &head_lemmas, 4);
                    if (head_lemmas.items.len >= 4) break;
                }
                if (head_lemmas.items.len < 4) {
                    try morphology.resolveEnglishBuiltin(self.allocator, head, &head_lemmas, 4);
                }
                for (head_lemmas.items) |hl| {
                    const combined = try std.fmt.allocPrint(self.allocator, "{s}{s}", .{ hl, tail });
                    defer self.allocator.free(combined);
                    try morphology.appendUniqueCandidate(self.allocator, &out, norm_q, combined, cap);
                }
            }
        }

        // 4. Platform-supplied extra lemmas (e.g. Apple NLTagger(.lemma))
        for (extra_lemmas) |raw| {
            if (out.items.len >= cap) break;
            const norm_extra = try text.normalizeKey(self.allocator, raw);
            defer self.allocator.free(norm_extra);
            try morphology.appendUniqueCandidate(self.allocator, &out, norm_q, norm_extra, cap);
        }

        return try out.toOwnedSlice(self.allocator);
    }

    // --- Dictionary Groups ---

    pub fn reloadGroups(self: *Library) !void {
        for (self.groups.items) |*g| g.deinit(self.allocator);
        self.groups.clearRetainingCapacity();

        var g_stmt = try self.db.prepare(
            "SELECT id, name, icon, sort_order FROM groups WHERE deleted_at = 0 ORDER BY sort_order ASC, rowid ASC;",
        );
        defer g_stmt.deinit();

        var d_stmt = try self.db.prepare(
            "SELECT dict_id FROM group_dictionaries WHERE group_id = ?1 ORDER BY sort_order ASC, rowid ASC;",
        );
        defer d_stmt.deinit();

        while (try g_stmt.step()) {
            const gid = try self.allocator.dupe(u8, g_stmt.columnText(0));
            errdefer self.allocator.free(gid);
            const name = try self.allocator.dupe(u8, g_stmt.columnText(1));
            errdefer self.allocator.free(name);
            const icon = try self.allocator.dupe(u8, g_stmt.columnText(2));
            errdefer self.allocator.free(icon);
            const sort_order = g_stmt.columnInt(3);

            var dict_ids: std.ArrayList([]u8) = .empty;
            errdefer {
                for (dict_ids.items) |d| self.allocator.free(d);
                dict_ids.deinit(self.allocator);
            }

            d_stmt.reset();
            try d_stmt.bindText(1, gid);
            while (try d_stmt.step()) {
                const did = try self.allocator.dupe(u8, d_stmt.columnText(0));
                errdefer self.allocator.free(did);
                try dict_ids.append(self.allocator, did);
            }

            try self.groups.append(self.allocator, .{
                .id = gid,
                .name = name,
                .icon = icon,
                .sort_order = sort_order,
                .dict_ids = try dict_ids.toOwnedSlice(self.allocator),
            });
        }
    }

    fn nextUniqueGroupId(self: *Library, base_slug: []const u8) ![]u8 {
        const effective_base = if (base_slug.len > 0) base_slug else "group";
        var candidate = try self.allocator.dupe(u8, effective_base);
        var suffix: usize = 2;
        while (true) {
            var exists = false;
            for (self.groups.items) |g| {
                if (std.mem.eql(u8, g.id, candidate)) {
                    exists = true;
                    break;
                }
            }
            if (!exists) return candidate;
            self.allocator.free(candidate);
            candidate = try std.fmt.allocPrint(self.allocator, "{s}-{d}", .{ effective_base, suffix });
            suffix += 1;
        }
    }

    fn nextGroupSortOrder(self: *const Library) i32 {
        var max_order: i32 = -1;
        for (self.groups.items) |g| {
            if (g.sort_order > max_order) max_order = g.sort_order;
        }
        return max_order + 1;
    }

    fn hasDictId(self: *const Library, dict_id: []const u8) bool {
        for (self.dicts.items) |d| {
            if (std.mem.eql(u8, d.record.id, dict_id)) return true;
        }
        return false;
    }

    pub fn listGroupsJson(self: *Library) ![]u8 {
        var out: std.Io.Writer.Allocating = .init(self.allocator);
        errdefer out.deinit();
        const w = &out.writer;

        try w.writeByte('[');
        for (self.groups.items, 0..) |*g, i| {
            if (i > 0) try w.writeByte(',');
            try writeGroupRecordJson(w, g);
        }
        try w.writeByte(']');
        return try out.toOwnedSlice();
    }

    pub fn saveGroupJson(
        self: *Library,
        id_opt: ?[]const u8,
        name: []const u8,
        icon: []const u8,
        dict_ids: []const []const u8,
    ) ![]u8 {
        const trimmed_name = std.mem.trim(u8, name, " \t\r\n");
        if (trimmed_name.len == 0) return error.InvalidArgument;

        var group_id_owned: ?[]u8 = null;
        defer if (group_id_owned) |g| self.allocator.free(g);

        const group_id: []const u8 = if (id_opt) |provided| blk: {
            if (provided.len > 0) break :blk provided;
            const slug = try text.slugify(self.allocator, trimmed_name);
            defer self.allocator.free(slug);
            group_id_owned = try self.nextUniqueGroupId(slug);
            break :blk group_id_owned.?;
        } else blk: {
            const slug = try text.slugify(self.allocator, trimmed_name);
            defer self.allocator.free(slug);
            group_id_owned = try self.nextUniqueGroupId(slug);
            break :blk group_id_owned.?;
        };

        var exists = false;
        for (self.groups.items) |g| {
            if (std.mem.eql(u8, g.id, group_id)) {
                exists = true;
                break;
            }
        }

        const now = fs_util.unixTimestamp();

        try self.db.exec("BEGIN TRANSACTION;");
        errdefer self.db.exec("ROLLBACK;") catch {};

        if (exists) {
            var upd = try self.db.prepare("UPDATE groups SET name = ?1, icon = ?2, updated_at = ?3, deleted_at = 0 WHERE id = ?4;");
            defer upd.deinit();
            try upd.bindText(1, trimmed_name);
            try upd.bindText(2, icon);
            try upd.bindInt64(3, now);
            try upd.bindText(4, group_id);
            try upd.execStep();
        } else {
            var ins = try self.db.prepare(
                \\INSERT INTO groups (id, name, icon, sort_order, updated_at, deleted_at)
                \\VALUES (?1, ?2, ?3, ?4, ?5, 0)
                \\ON CONFLICT(id) DO UPDATE SET
                \\  name = excluded.name,
                \\  icon = excluded.icon,
                \\  sort_order = excluded.sort_order,
                \\  updated_at = excluded.updated_at,
                \\  deleted_at = 0;
            );
            defer ins.deinit();
            try ins.bindText(1, group_id);
            try ins.bindText(2, trimmed_name);
            try ins.bindText(3, icon);
            try ins.bindInt(4, self.nextGroupSortOrder());
            try ins.bindInt64(5, now);
            try ins.execStep();
        }

        {
            var del = try self.db.prepare("DELETE FROM group_dictionaries WHERE group_id = ?1;");
            defer del.deinit();
            try del.bindText(1, group_id);
            try del.execStep();
        }

        {
            var ins_dict = try self.db.prepare(
                "INSERT OR IGNORE INTO group_dictionaries (group_id, dict_id, sort_order) VALUES (?1, ?2, ?3);",
            );
            defer ins_dict.deinit();
            var order_idx: i32 = 0;
            for (dict_ids) |did| {
                if (!self.hasDictId(did)) continue;
                ins_dict.reset();
                try ins_dict.bindText(1, group_id);
                try ins_dict.bindText(2, did);
                try ins_dict.bindInt(3, order_idx);
                try ins_dict.execStep();
                if (self.db.changes() > 0) {
                    order_idx += 1;
                }
            }
        }

        try self.db.exec("COMMIT;");
        try self.reloadGroups();

        for (self.groups.items) |*g| {
            if (std.mem.eql(u8, g.id, group_id)) {
                return try formatGroupRecordJson(self.allocator, g);
            }
        }
        return error.GroupNotFound;
    }

    pub fn deleteGroup(self: *Library, group_id: []const u8) !void {
        const now = fs_util.unixTimestamp();
        try self.db.exec("BEGIN TRANSACTION;");
        errdefer self.db.exec("ROLLBACK;") catch {};

        {
            var del = try self.db.prepare("DELETE FROM group_dictionaries WHERE group_id = ?1;");
            defer del.deinit();
            try del.bindText(1, group_id);
            try del.execStep();
        }
        {
            var stmt = try self.db.prepare("UPDATE groups SET deleted_at = ?1, updated_at = ?1 WHERE id = ?2;");
            defer stmt.deinit();
            try stmt.bindInt64(1, now);
            try stmt.bindText(2, group_id);
            try stmt.execStep();
        }

        try self.db.exec("COMMIT;");
        try self.reloadGroups();
    }

    pub fn setGroupOrder(self: *Library, ids: []const []const u8) !void {
        const now = fs_util.unixTimestamp();
        try self.db.exec("BEGIN TRANSACTION;");
        errdefer self.db.exec("ROLLBACK;") catch {};

        var stmt = try self.db.prepare("UPDATE groups SET sort_order = ?1, updated_at = ?2 WHERE id = ?3 AND deleted_at = 0;");
        defer stmt.deinit();
        for (ids, 0..) |id, idx| {
            stmt.reset();
            try stmt.bindInt(1, @intCast(idx));
            try stmt.bindInt64(2, now);
            try stmt.bindText(3, id);
            try stmt.execStep();
        }
        try self.db.exec("COMMIT;");
        try self.reloadGroups();
    }

    const MergedHit = struct {
        word: []u8,
        norm_key: []u8,
        cp_len: usize = 0,
        dict_id: []const u8,
        dict_title: []const u8,
        dict_order: i32,
        article_id: i64,
        snippet: []u8,
        snippet_html: ?[]u8 = null,
        exact: bool,
        kind: dict_db.HeadwordKind,
        match_tier: dict_db.MatchTier,
        fuzzy_dist: u8,
        lemma_for: ?[]u8 = null,
        bm25: f64 = 0.0,

        fn deinit(self: *MergedHit, allocator: Allocator) void {
            allocator.free(self.word);
            allocator.free(self.norm_key);
            allocator.free(self.snippet);
            if (self.lemma_for) |lf| allocator.free(lf);
            if (self.snippet_html) |sh| allocator.free(sh);
        }
    };

    /// Search across all enabled dictionaries (or a single dictionary) and return ranked JSON hits.
    /// Automatically dispatches to wildcard mode when the query contains `*` or `?`.
    /// Otherwise runs exact + lemma + prefix search and falls back to FTS5 substring/fuzzy search.
    pub fn searchJson(
        self: *Library,
        query: []const u8,
        dict_id_filter: ?[]const u8,
        limit: u32,
    ) ![]u8 {
        return self.searchJsonWithLemmas(query, dict_id_filter, limit, &.{});
    }

    pub fn searchJsonWithLemmas(
        self: *Library,
        query: []const u8,
        dict_id_filter: ?[]const u8,
        limit: u32,
        extra_lemmas: []const []const u8,
    ) ![]u8 {
        const eff_limit: u32 = if (limit == 0) 40 else @min(limit, 200);
        const trimmed_q = std.mem.trim(u8, query, " \t\r\n");
        const norm_q = try text.normalizeKey(self.allocator, trimmed_q);
        defer self.allocator.free(norm_q);

        if (norm_q.len == 0) return try self.allocator.dupe(u8, "[]");

        const scope = parseFilter(dict_id_filter);
        const targets = try self.collectTargetDicts(scope);
        defer self.allocator.free(targets);

        if (text.isWildcardQuery(norm_q)) {
            return try self.searchWildcardJson(norm_q, scope, targets, eff_limit);
        }

        var merged: std.ArrayList(MergedHit) = .empty;
        defer {
            for (merged.items) |*m| m.deinit(self.allocator);
            merged.deinit(self.allocator);
        }

        // 1. Fast indexed exact + prefix search
        for (targets) |t| {
            const d = t.dict;
            const reader = &(d.reader orelse continue);

            const hits = try reader.searchPrefix(norm_q, eff_limit);
            var transferred = false;
            defer {
                if (!transferred) {
                    for (hits) |*h| @constCast(h).deinit(self.allocator);
                }
                self.allocator.free(hits);
            }

            try merged.ensureUnusedCapacity(self.allocator, hits.len);
            transferred = true;

            for (hits) |h| {
                merged.appendAssumeCapacity(.{
                    .word = h.word,
                    .norm_key = h.norm_key,
                    .dict_id = d.record.id,
                    .dict_title = d.record.short_title,
                    .dict_order = t.effective_order,
                    .article_id = h.article_id,
                    .snippet = h.snippet,
                    .exact = h.exact,
                    .kind = h.kind,
                    .match_tier = h.match_tier,
                    .fuzzy_dist = h.fuzzy_dist,
                });
            }
        }

        // 2. Morphology / Lemmatization tier (ranked exact < lemma < prefix < substring < fuzzy)
        const candidate_lemmas = try self.resolveLemmas(norm_q, extra_lemmas);
        defer {
            for (candidate_lemmas) |s| self.allocator.free(s);
            self.allocator.free(candidate_lemmas);
        }

        for (candidate_lemmas) |lem| {
            for (targets) |t| {
                const d = t.dict;
                const reader = &(d.reader orelse continue);

                const lem_hits = try reader.lookupExact(lem);
                var transferred = false;
                defer {
                    if (!transferred) {
                        for (lem_hits) |*h| @constCast(h).deinit(self.allocator);
                    }
                    self.allocator.free(lem_hits);
                }

                try merged.ensureUnusedCapacity(self.allocator, lem_hits.len);
                transferred = true;

                for (lem_hits) |h| {
                    var hit = h;
                    var dup = false;
                    for (merged.items) |existing| {
                        if (existing.article_id == hit.article_id and
                            std.mem.eql(u8, existing.dict_id, d.record.id) and
                            std.mem.eql(u8, existing.norm_key, hit.norm_key))
                        {
                            dup = true;
                            break;
                        }
                    }
                    if (dup) {
                        hit.deinit(self.allocator);
                        continue;
                    }
                    const lf = self.allocator.dupe(u8, trimmed_q) catch |err| {
                        hit.deinit(self.allocator);
                        return err;
                    };
                    merged.appendAssumeCapacity(.{
                        .word = hit.word,
                        .norm_key = hit.norm_key,
                        .dict_id = d.record.id,
                        .dict_title = d.record.short_title,
                        .dict_order = t.effective_order,
                        .article_id = hit.article_id,
                        .snippet = hit.snippet,
                        .exact = false,
                        .kind = hit.kind,
                        .match_tier = .lemma,
                        .fuzzy_dist = 0,
                        .lemma_for = lf,
                    });
                }
            }
        }

        // 3. Fallback to FTS5 substring / fuzzy search when still fewer than `eff_limit` hits
        if (merged.items.len < eff_limit) {
            const fallback_limit: u32 = @intCast(eff_limit - merged.items.len);
            for (targets) |t| {
                const d = t.dict;
                const reader = &(d.reader orelse continue);

                const fb_hits = try reader.searchFallback(norm_q, fallback_limit);
                var transferred = false;
                defer {
                    if (!transferred) {
                        for (fb_hits) |*h| @constCast(h).deinit(self.allocator);
                    }
                    self.allocator.free(fb_hits);
                }

                try merged.ensureUnusedCapacity(self.allocator, fb_hits.len);
                transferred = true;

                for (fb_hits) |h| {
                    var hit = h;
                    // Guard against duplicates
                    var dup = false;
                    for (merged.items) |existing| {
                        if (existing.article_id == hit.article_id and
                            std.mem.eql(u8, existing.dict_id, d.record.id) and
                            std.mem.eql(u8, existing.norm_key, hit.norm_key))
                        {
                            dup = true;
                            break;
                        }
                    }
                    if (dup) {
                        hit.deinit(self.allocator);
                        continue;
                    }
                    merged.appendAssumeCapacity(.{
                        .word = hit.word,
                        .norm_key = hit.norm_key,
                        .dict_id = d.record.id,
                        .dict_title = d.record.short_title,
                        .dict_order = t.effective_order,
                        .article_id = hit.article_id,
                        .snippet = hit.snippet,
                        .exact = hit.exact,
                        .kind = hit.kind,
                        .match_tier = hit.match_tier,
                        .fuzzy_dist = hit.fuzzy_dist,
                    });
                }
            }
        }

        std.mem.sort(MergedHit, merged.items, {}, struct {
            fn lessThan(_: void, a: MergedHit, b: MergedHit) bool {
                if (a.match_tier != b.match_tier) return @intFromEnum(a.match_tier) < @intFromEnum(b.match_tier);
                if (a.fuzzy_dist != b.fuzzy_dist) return a.fuzzy_dist < b.fuzzy_dist;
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
            try w.print(",\"exact\":{s}", .{if (m.exact) "true" else "false"});
            if (m.lemma_for) |lf| {
                try w.writeAll(",\"lemma_for\":");
                try text.writeJsonString(w, lf);
            }
            try w.writeByte('}');
        }
        try w.writeByte(']');
        return try out.toOwnedSlice();
    }

    fn searchWildcardJson(
        self: *Library,
        norm_q: []const u8,
        scope: FilterScope,
        targets: []const TargetDict,
        eff_limit: u32,
    ) ![]u8 {
        var merged: std.ArrayList(MergedHit) = .empty;
        defer {
            for (merged.items) |*m| m.deinit(self.allocator);
            merged.deinit(self.allocator);
        }

        for (targets) |t| {
            const d = t.dict;
            const reader = &(d.reader orelse continue);

            const hits = try reader.searchWildcard(norm_q, eff_limit);
            var transferred = false;
            defer {
                if (!transferred) {
                    for (hits) |*h| @constCast(h).deinit(self.allocator);
                }
                self.allocator.free(hits);
            }

            try merged.ensureUnusedCapacity(self.allocator, hits.len);
            transferred = true;

            for (hits) |h| {
                merged.appendAssumeCapacity(.{
                    .word = h.word,
                    .norm_key = h.norm_key,
                    .cp_len = text.utf8CodepointCount(h.norm_key),
                    .dict_id = d.record.id,
                    .dict_title = d.record.short_title,
                    .dict_order = t.effective_order,
                    .article_id = h.article_id,
                    .snippet = h.snippet,
                    .exact = h.exact,
                    .kind = h.kind,
                    .match_tier = h.match_tier,
                    .fuzzy_dist = h.fuzzy_dist,
                });
            }
        }

        std.mem.sort(MergedHit, merged.items, {}, struct {
            fn lessThan(_: void, a: MergedHit, b: MergedHit) bool {
                if (a.kind != b.kind) return @intFromEnum(a.kind) < @intFromEnum(b.kind);
                if (a.cp_len != b.cp_len) return a.cp_len < b.cp_len;
                const cmp = std.mem.order(u8, a.norm_key, b.norm_key);
                if (cmp != .eq) return cmp == .lt;
                return a.dict_order < b.dict_order;
            }
        }.lessThan);

        var out: std.Io.Writer.Allocating = .init(self.allocator);
        errdefer out.deinit();
        const w = &out.writer;

        // Deduplicate: by norm_key in multi-dict modes (All or Group), by (article_id, norm_key) in single-dict mode
        var seen_norm = std.StringHashMap(void).init(self.allocator);
        defer seen_norm.deinit();

        var selected_indices: std.ArrayList(usize) = .empty;
        defer selected_indices.deinit(self.allocator);

        const is_single_dict = scope == .single_dict;

        try w.writeByte('[');
        var emitted: usize = 0;
        for (merged.items, 0..) |m, idx| {
            if (emitted >= eff_limit) break;

            if (!is_single_dict) {
                const gop = try seen_norm.getOrPut(m.norm_key);
                if (gop.found_existing) continue;
            } else {
                var dup = false;
                for (selected_indices.items) |prev_idx| {
                    const prev = merged.items[prev_idx];
                    if (prev.article_id == m.article_id and std.mem.eql(u8, prev.norm_key, m.norm_key)) {
                        dup = true;
                        break;
                    }
                }
                if (dup) continue;
                try selected_indices.append(self.allocator, idx);
            }

            if (emitted > 0) try w.writeByte(',');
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
            emitted += 1;
        }
        try w.writeByte(']');
        return try out.toOwnedSlice();
    }

    /// Full-text search inside article bodies across enabled dictionaries (or a single dictionary)
    /// that have `articles_fts` built. Ranked by BM25 across dictionaries with `<mark>`-highlighted snippets.
    pub fn searchFullTextJson(
        self: *Library,
        query: []const u8,
        dict_id_filter: ?[]const u8,
        limit: u32,
    ) ![]u8 {
        const eff_limit: u32 = if (limit == 0) 40 else @min(limit, 100);
        const per_dict_limit: u32 = @min(eff_limit, 50);

        var merged: std.ArrayList(MergedHit) = .empty;
        defer {
            for (merged.items) |*m| m.deinit(self.allocator);
            merged.deinit(self.allocator);
        }

        const scope = parseFilter(dict_id_filter);
        const targets = try self.collectTargetDicts(scope);
        defer self.allocator.free(targets);

        const budget_ms: i64 = 250;
        const start_ms = fs_util.monotonicMillis();

        for (targets) |t| {
            const d = t.dict;
            const reader = &(d.reader orelse continue);
            if (!reader.has_body_fts) continue;

            if (merged.items.len > 0 and fs_util.monotonicMillis() - start_ms >= budget_ms) {
                break;
            }

            const hits = try reader.searchBody(query, per_dict_limit);
            var transferred = false;
            defer {
                if (!transferred) {
                    for (hits) |*h| @constCast(h).deinit(self.allocator);
                }
                self.allocator.free(hits);
            }

            try merged.ensureUnusedCapacity(self.allocator, hits.len);
            transferred = true;

            for (hits) |h| {
                merged.appendAssumeCapacity(.{
                    .word = h.word,
                    .norm_key = h.norm_key,
                    .dict_id = d.record.id,
                    .dict_title = d.record.short_title,
                    .dict_order = t.effective_order,
                    .article_id = h.article_id,
                    .snippet = h.snippet,
                    .snippet_html = h.snippet_html,
                    .exact = false,
                    .kind = h.kind,
                    .match_tier = .body,
                    .fuzzy_dist = 0,
                    .bm25 = h.bm25,
                });
            }
        }

        std.mem.sort(MergedHit, merged.items, {}, struct {
            fn lessThan(_: void, a: MergedHit, b: MergedHit) bool {
                if (a.bm25 != b.bm25) return a.bm25 < b.bm25;
                if (a.dict_order != b.dict_order) return a.dict_order < b.dict_order;
                return std.mem.order(u8, a.norm_key, b.norm_key) == .lt;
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
            if (m.snippet_html) |sh| {
                try w.writeAll(",\"snippet_html\":");
                try text.writeJsonString(w, sh);
            }
            try w.writeAll(",\"exact\":false,\"match_tier\":\"body\"}");
        }
        try w.writeByte(']');
        return try out.toOwnedSlice();
    }

    /// Deterministically select a random rich entry across dictionaries matching `dict_id_filter`
    /// (`null`/empty = enabled dicts, `"group:<id>"`, or `"<dict_id>"`).
    /// Returns JSON object or `"null"` if no matching dictionary has entries.
    pub fn randomEntryJson(
        self: *Library,
        dict_id_filter: ?[]const u8,
        seed: u64,
    ) ![]u8 {
        const scope = parseFilter(dict_id_filter);
        const targets = try self.collectTargetDicts(scope);
        defer self.allocator.free(targets);

        var candidates: std.ArrayList(*OpenDict) = .empty;
        defer candidates.deinit(self.allocator);

        for (targets) |t| {
            if (t.dict.record.entry_count > 0 and t.dict.reader != null) {
                try candidates.append(self.allocator, t.dict);
            }
        }
        if (candidates.items.len == 0) {
            return try self.allocator.dupe(u8, "null");
        }

        const start_idx: usize = @intCast(dict_db.splitMix64(seed) % @as(u64, @intCast(candidates.items.len)));
        const entry_seed = seed ^ 0x517cc1b727220a95;

        for (0..candidates.items.len) |offset| {
            const d = candidates.items[(start_idx + offset) % candidates.items.len];
            const reader = &(d.reader orelse continue);
            var hit = (try reader.randomEntry(entry_seed)) orelse continue;
            defer hit.deinit(self.allocator);

            var out: std.Io.Writer.Allocating = .init(self.allocator);
            errdefer out.deinit();
            const w = &out.writer;

            try w.writeAll("{\"word\":");
            try text.writeJsonString(w, hit.word);
            try w.writeAll(",\"norm_key\":");
            try text.writeJsonString(w, hit.norm_key);
            try w.writeAll(",\"dict_id\":");
            try text.writeJsonString(w, d.record.id);
            try w.writeAll(",\"dict_title\":");
            try text.writeJsonString(w, d.record.title);
            try w.writeAll(",\"dict_short_title\":");
            try text.writeJsonString(w, d.record.short_title);
            try w.print(",\"article_id\":{d},\"snippet\":", .{hit.article_id});
            try text.writeJsonString(w, hit.snippet);
            try w.writeByte('}');
            return try out.toOwnedSlice();
        }

        return try self.allocator.dupe(u8, "null");
    }

    /// Build the `articles_fts` body index in-place for unindexed matching dictionaries
    /// (single `dict_id` if provided, or all enabled dictionaries if `null`).
    /// Reports aggregate progress across all target dictionaries via `progress_cb`.
    pub fn buildFullTextIndex(
        self: *Library,
        dict_id_opt: ?[]const u8,
        progress_cb: ?dict_db.ProgressCallback,
        user_data: ?*anyopaque,
    ) !void {
        var targets: std.ArrayList(usize) = .empty;
        defer targets.deinit(self.allocator);

        const scope = parseFilter(dict_id_filter_or_null(dict_id_opt));
        const scoped_targets = try self.collectTargetDicts(scope);
        defer self.allocator.free(scoped_targets);

        var found_explicit = false;
        var grand_total: u64 = 0;

        for (scoped_targets) |t| {
            const d = t.dict;
            found_explicit = true;
            const already_indexed = if (d.reader) |r| r.has_body_fts else d.record.has_body_fts;
            if (already_indexed) continue;
            const idx: usize = (@intFromPtr(d) - @intFromPtr(self.dicts.items.ptr)) / @sizeOf(OpenDict);
            try targets.append(self.allocator, idx);
            if (d.record.entry_count > 0) {
                grand_total += @intCast(d.record.entry_count);
            }
        }

        if (scope == .single_dict and !found_explicit) {
            return error.DictNotFound;
        }
        if (targets.items.len == 0) return;

        var base_current: u64 = 0;
        for (targets.items) |idx| {
            const d = &self.dicts.items[idx];
            const full_path = try self.resolveDictPath(d.record.path);
            defer self.allocator.free(full_path);

            const dict_id_z = try self.allocator.allocSentinel(u8, d.record.id.len, 0);
            defer self.allocator.free(dict_id_z);
            @memcpy(dict_id_z[0..d.record.id.len], d.record.id);

            if (d.reader) |*r| {
                r.close();
                d.reader = null;
            }
            errdefer {
                if (d.reader == null) {
                    d.reader = dict_db.Reader.open(self.allocator, full_path) catch null;
                    d.record.has_body_fts = if (d.reader) |r| r.has_body_fts else false;
                }
            }

            const indexed = try dict_db.buildBodyFtsIndex(
                self.allocator,
                full_path,
                dict_id_z.ptr,
                base_current,
                if (grand_total > 0) grand_total else null,
                progress_cb,
                user_data,
            );
            base_current += indexed;

            d.reader = try dict_db.Reader.open(self.allocator, full_path);
            d.record.has_body_fts = d.reader.?.has_body_fts;
        }
    }

    /// Drop the `articles_fts` body index for `dict_id` and reclaim disk space.
    pub fn dropFullTextIndex(self: *Library, dict_id: []const u8) !void {
        for (self.dicts.items) |*d| {
            if (!std.mem.eql(u8, d.record.id, dict_id)) continue;
            const full_path = try self.resolveDictPath(d.record.path);
            defer self.allocator.free(full_path);

            if (d.reader) |*r| {
                r.close();
                d.reader = null;
            }
            errdefer {
                if (d.reader == null) {
                    d.reader = dict_db.Reader.open(self.allocator, full_path) catch null;
                    d.record.has_body_fts = if (d.reader) |r| r.has_body_fts else false;
                }
            }

            try dict_db.dropBodyFtsIndex(self.allocator, full_path);
            d.reader = try dict_db.Reader.open(self.allocator, full_path);
            d.record.has_body_fts = d.reader.?.has_body_fts;
            return;
        }
        return error.DictNotFound;
    }

    fn dict_id_filter_or_null(dict_id_opt: ?[]const u8) ?[]const u8 {
        if (dict_id_opt) |id| {
            if (id.len > 0) return id;
        }
        return null;
    }

    const LoadedSection = struct {
        dict_id: []const u8,
        dict_title: []const u8,
        dict_short_title: []const u8,
        index_language: []const u8,
        headword: []u8,
        article_id: i64,
        snippet: []u8,
        html: []u8,
        css: []u8,
        css_mode: render.CssMode,
        bookmarked: bool,
        lemma_for: ?[]u8 = null,

        fn deinit(self: *LoadedSection, allocator: Allocator) void {
            allocator.free(self.headword);
            allocator.free(self.snippet);
            allocator.free(self.html);
            allocator.free(self.css);
            if (self.lemma_for) |lf| allocator.free(lf);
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
        return self.lookupHtmlJsonWithLemmas(query, dict_id_filter, theme, font_scale, &.{});
    }

    pub fn lookupHtmlJsonWithLemmas(
        self: *Library,
        query: []const u8,
        dict_id_filter: ?[]const u8,
        theme: render.Theme,
        font_scale: f32,
        extra_lemmas: []const []const u8,
    ) ![]u8 {
        const trimmed_q = std.mem.trim(u8, query, " \t\r\n");
        const norm_q = try text.normalizeKey(self.allocator, trimmed_q);
        defer self.allocator.free(norm_q);

        var loaded: std.ArrayList(LoadedSection) = .empty;
        defer {
            for (loaded.items) |*l| l.deinit(self.allocator);
            loaded.deinit(self.allocator);
        }

        var resolved_lemmas: std.ArrayList([]u8) = .empty;
        defer {
            for (resolved_lemmas.items) |s| self.allocator.free(s);
            resolved_lemmas.deinit(self.allocator);
        }

        var also_lemmas: std.ArrayList([]u8) = .empty;
        defer {
            for (also_lemmas.items) |s| self.allocator.free(s);
            also_lemmas.deinit(self.allocator);
        }

        if (norm_q.len > 0) {
            const scope = parseFilter(dict_id_filter);
            const targets = try self.collectTargetDicts(scope);
            defer self.allocator.free(targets);

            for (targets) |t| {
                const d = t.dict;
                const reader = &(d.reader orelse continue);

                const hits = try reader.lookupExact(norm_q);
                defer {
                    for (hits) |*h| @constCast(h).deinit(self.allocator);
                    self.allocator.free(hits);
                }
                if (hits.len == 0) continue;

                const css = try reader.getCssForTheme(theme == .dark);
                defer self.allocator.free(css);

                for (hits) |h| {
                    var art = (try reader.getArticle(h.article_id)) orelse continue;
                    errdefer art.deinit(self.allocator);

                    const bookmarked = try self.isBookmarked(h.norm_key, d.record.id);
                    try loaded.append(self.allocator, .{
                        .dict_id = d.record.id,
                        .dict_title = d.record.title,
                        .dict_short_title = if (d.record.short_title.len > 0) d.record.short_title else d.record.title,
                        .index_language = d.record.index_language,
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

            const candidates = try self.resolveLemmas(norm_q, extra_lemmas);
            defer {
                for (candidates) |s| self.allocator.free(s);
                self.allocator.free(candidates);
            }

            if (loaded.items.len == 0) {
                // Fallback to lemmatized headwords when exact lookup found nothing
                for (candidates) |lem| {
                    var matched_any = false;
                    var display_lemma: ?[]u8 = null;
                    defer if (display_lemma) |dl| self.allocator.free(dl);

                    for (targets) |t| {
                        const d = t.dict;
                        const reader = &(d.reader orelse continue);

                        const hits = try reader.lookupExact(lem);
                        defer {
                            for (hits) |*h| @constCast(h).deinit(self.allocator);
                            self.allocator.free(hits);
                        }
                        if (hits.len == 0) continue;

                        const css = try reader.getCssForTheme(theme == .dark);
                        defer self.allocator.free(css);

                        for (hits) |h| {
                            var dup = false;
                            for (loaded.items) |existing| {
                                if (existing.article_id == h.article_id and
                                    std.mem.eql(u8, existing.dict_id, d.record.id))
                                {
                                    dup = true;
                                    break;
                                }
                            }
                            if (dup) continue;

                            var art = (try reader.getArticle(h.article_id)) orelse continue;
                            errdefer art.deinit(self.allocator);

                            const bookmarked = try self.isBookmarked(h.norm_key, d.record.id);
                            const hw_copy = try self.allocator.dupe(u8, h.word);
                            errdefer self.allocator.free(hw_copy);
                            const css_copy = try self.allocator.dupe(u8, css);
                            errdefer self.allocator.free(css_copy);
                            const lf_copy = try self.allocator.dupe(u8, trimmed_q);
                            errdefer self.allocator.free(lf_copy);

                            try loaded.append(self.allocator, .{
                                .dict_id = d.record.id,
                                .dict_title = d.record.title,
                                .dict_short_title = if (d.record.short_title.len > 0) d.record.short_title else d.record.title,
                                .index_language = d.record.index_language,
                                .headword = hw_copy,
                                .article_id = h.article_id,
                                .snippet = art.snippet,
                                .html = art.html,
                                .css = css_copy,
                                .css_mode = d.record.css_mode,
                                .bookmarked = bookmarked,
                                .lemma_for = lf_copy,
                            });
                            matched_any = true;
                            if (display_lemma == null) {
                                display_lemma = try self.allocator.dupe(u8, h.word);
                            }
                        }
                    }

                    if (matched_any) {
                        const label = display_lemma orelse lem;
                        try morphology.appendUniqueCandidate(self.allocator, &resolved_lemmas, norm_q, label, morphology.MAX_LEMMA_CANDIDATES);
                    }
                }
            } else if (candidates.len > 0) {
                // Exact match succeeded; check if valid alternate lemmas exist (e.g. "saw" -> "see")
                for (candidates) |lem| {
                    var found_word: ?[]u8 = null;
                    for (targets) |t| {
                        const d = t.dict;
                        const reader = &(d.reader orelse continue);
                        const hits = try reader.lookupExact(lem);
                        defer {
                            for (hits) |*h| @constCast(h).deinit(self.allocator);
                            self.allocator.free(hits);
                        }
                        if (hits.len > 0) {
                            found_word = try self.allocator.dupe(u8, hits[0].word);
                            break;
                        }
                    }
                    if (found_word) |fw| {
                        defer self.allocator.free(fw);
                        try morphology.appendUniqueCandidate(self.allocator, &also_lemmas, trimmed_q, fw, morphology.MAX_LEMMA_CANDIDATES);
                    }
                }
            }
        }

        return try self.buildLookupResponseJson(
            query,
            loaded.items,
            resolved_lemmas.items,
            also_lemmas.items,
            theme,
            font_scale,
        );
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

            const css = try reader.getCssForTheme(theme == .dark);
            const norm = try text.normalizeKey(self.allocator, headword);
            defer self.allocator.free(norm);
            const bookmarked = try self.isBookmarked(norm, dict_id);

            try loaded.append(self.allocator, .{
                .dict_id = d.record.id,
                .dict_title = d.record.title,
                .dict_short_title = if (d.record.short_title.len > 0) d.record.short_title else d.record.title,
                .index_language = d.record.index_language,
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

        return try self.buildLookupResponseJson(headword, loaded.items, &.{}, &.{}, theme, font_scale);
    }

    fn buildLookupResponseJson(
        self: *Library,
        query: []const u8,
        loaded: []const LoadedSection,
        resolved_lemmas: []const []u8,
        also_lemmas: []const []u8,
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
                .lemma_for = l.lemma_for,
                .index_language = l.index_language,
            };
        }

        const also_const = try self.allocator.alloc([]const u8, also_lemmas.len);
        defer self.allocator.free(also_const);
        for (also_lemmas, 0..) |s, i| also_const[i] = s;

        const doc_html = try render.renderDocumentWithFooter(
            self.allocator,
            render_sections,
            also_const,
            theme,
            font_scale,
        );
        defer self.allocator.free(doc_html);

        var out: std.Io.Writer.Allocating = .init(self.allocator);
        errdefer out.deinit();
        const w = &out.writer;

        try w.writeAll("{\"query\":");
        try text.writeJsonString(w, query);
        try w.print(",\"found\":{s},\"resolved_lemmas\":[", .{if (loaded.len > 0) "true" else "false"});
        for (resolved_lemmas, 0..) |lem, i| {
            if (i > 0) try w.writeByte(',');
            try text.writeJsonString(w, lem);
        }
        try w.writeAll("],\"also_lemmas\":[");
        for (also_lemmas, 0..) |lem, i| {
            if (i > 0) try w.writeByte(',');
            try text.writeJsonString(w, lem);
        }
        try w.writeAll("],\"entries\":[");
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
            try w.print(",\"bookmarked\":{s}", .{if (l.bookmarked) "true" else "false"});
            if (l.lemma_for) |lf| {
                try w.writeAll(",\"lemma_for\":");
                try text.writeJsonString(w, lf);
            }
            try w.writeByte('}');
        }
        try w.writeAll("],\"sections\":[");
        var gi: usize = 0;
        var sec_idx: usize = 0;
        while (gi < loaded.len) : (sec_idx += 1) {
            const first = loaded[gi];
            var end = gi + 1;
            while (end < loaded.len and std.mem.eql(u8, loaded[end].dict_id, first.dict_id)) : (end += 1) {}
            const entry_count = end - gi;
            gi = end;

            if (sec_idx > 0) try w.writeByte(',');
            try w.writeAll("{\"dict_id\":");
            try text.writeJsonString(w, first.dict_id);
            try w.writeAll(",\"dict_title\":");
            try text.writeJsonString(w, first.dict_title);
            try w.writeAll(",\"dict_short_title\":");
            try text.writeJsonString(w, first.dict_short_title);
            try w.writeAll(",\"anchor_id\":");
            const anchor_id = try std.fmt.allocPrint(self.allocator, "td-dict-{s}", .{first.dict_id});
            defer self.allocator.free(anchor_id);
            try text.writeJsonString(w, anchor_id);
            try w.print(",\"entry_count\":{d},\"index_language\":", .{entry_count});
            try text.writeJsonString(w, first.index_language);
            try w.writeAll(",\"headword\":");
            try text.writeJsonString(w, first.headword);
            const sec_cleaned = try render.cleanBodyHtmlPublic(self.allocator, first.html, first.dict_id, first.css_mode == .unified);
            defer self.allocator.free(sec_cleaned);
            var pron = try pronunciation.extractFromHtml(self.allocator, sec_cleaned, first.index_language);
            defer pron.deinit(self.allocator);
            try w.writeAll(",\"audio_urls\":[");
            for (pron.audio_urls, 0..) |au, aui| {
                if (aui > 0) try w.writeByte(',');
                try text.writeJsonString(w, au);
            }
            try w.writeAll("],\"pronunciations\":[");
            for (pron.items, 0..) |pi, pii| {
                if (pii > 0) try w.writeByte(',');
                try w.writeAll("{\"ipa\":");
                try text.writeJsonString(w, pi.ipa);
                if (pi.label) |lbl| {
                    try w.writeAll(",\"label\":");
                    try text.writeJsonString(w, lbl);
                }
                if (pi.respelling) |resp| {
                    try w.writeAll(",\"respelling\":");
                    try text.writeJsonString(w, resp);
                }
                try w.writeByte('}');
            }
            try w.writeAll("]}");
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
            \\INSERT INTO history (word, norm_key, dict_id, looked_up_at, lookup_count, deleted_at)
            \\VALUES (?1, ?2, ?3, ?4, 1, 0)
            \\ON CONFLICT(norm_key) DO UPDATE SET
            \\  word = excluded.word,
            \\  dict_id = excluded.dict_id,
            \\  looked_up_at = excluded.looked_up_at,
            \\  lookup_count = CASE WHEN history.deleted_at > 0 THEN 1 ELSE history.lookup_count + 1 END,
            \\  deleted_at = 0;
        );
        defer stmt.deinit();
        try stmt.bindText(1, trimmed);
        try stmt.bindText(2, norm);
        try stmt.bindText(3, dict_id);
        try stmt.bindInt64(4, fs_util.unixTimestamp());
        try stmt.execStep();
    }

    pub fn listHistoryJson(self: *Library, limit: u32) ![]u8 {
        return try self.listHistoryExJson(.recent, 0, limit);
    }

    pub fn listHistoryExJson(self: *Library, sort_mode: HistorySort, min_count: u32, limit: u32) ![]u8 {
        const eff_limit: i32 = @intCast(if (limit == 0) 50 else @min(limit, 500));
        const eff_min: i64 = @intCast(min_count);
        const sql = switch (sort_mode) {
            .recent => "SELECT word, norm_key, dict_id, looked_up_at, lookup_count FROM history WHERE deleted_at = 0 AND lookup_count >= ?1 ORDER BY looked_up_at DESC LIMIT ?2;",
            .most_looked_up => "SELECT word, norm_key, dict_id, looked_up_at, lookup_count FROM history WHERE deleted_at = 0 AND lookup_count >= ?1 ORDER BY lookup_count DESC, looked_up_at DESC LIMIT ?2;",
        };
        var stmt = try self.db.prepare(sql);
        defer stmt.deinit();
        try stmt.bindInt64(1, eff_min);
        try stmt.bindInt(2, eff_limit);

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
            try w.print(",\"looked_up_at\":{d},\"lookup_count\":{d}}}", .{
                stmt.columnInt64(3),
                stmt.columnInt64(4),
            });
        }
        try w.writeByte(']');
        return try out.toOwnedSlice();
    }

    pub fn deleteHistoryItem(self: *Library, norm_key: []const u8) !void {
        const trimmed = std.mem.trim(u8, norm_key, " \t\r\n");
        if (trimmed.len == 0) return;
        const norm = try text.normalizeKey(self.allocator, trimmed);
        defer self.allocator.free(norm);

        var stmt = try self.db.prepare(
            "UPDATE history SET deleted_at = ?1 WHERE (norm_key = ?2 OR norm_key = ?3) AND deleted_at = 0;",
        );
        defer stmt.deinit();
        try stmt.bindInt64(1, fs_util.unixTimestamp());
        try stmt.bindText(2, trimmed);
        try stmt.bindText(3, norm);
        try stmt.execStep();
    }

    pub fn clearHistory(self: *Library) !void {
        var stmt = try self.db.prepare("UPDATE history SET deleted_at = ?1 WHERE deleted_at = 0;");
        defer stmt.deinit();
        try stmt.bindInt64(1, fs_util.unixTimestamp());
        try stmt.execStep();
    }

    fn isBookmarked(self: *Library, norm_key: []const u8, dict_id: []const u8) !bool {
        var stmt = try self.db.prepare(
            "SELECT 1 FROM bookmarks WHERE norm_key = ?1 AND (dict_id = ?2 OR dict_id = '') AND deleted_at = 0 LIMIT 1;",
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
        const now = fs_util.unixTimestamp();

        var del = try self.db.prepare(
            "UPDATE bookmarks SET deleted_at = ?1, updated_at = ?1 WHERE norm_key = ?2 AND dict_id = ?3 AND deleted_at = 0;",
        );
        defer del.deinit();
        try del.bindInt64(1, now);
        try del.bindText(2, norm);
        try del.bindText(3, dict_id);
        try del.execStep();
        if (self.db.changes() > 0) return false;

        var ins = try self.db.prepare(
            \\INSERT INTO bookmarks (word, norm_key, dict_id, snippet, note, collection, created_at, updated_at, deleted_at)
            \\VALUES (?1, ?2, ?3, ?4, '', '', ?5, ?5, 0)
            \\ON CONFLICT(norm_key, dict_id) DO UPDATE SET
            \\  word = excluded.word,
            \\  snippet = CASE WHEN excluded.snippet != '' THEN excluded.snippet ELSE bookmarks.snippet END,
            \\  created_at = excluded.created_at,
            \\  updated_at = excluded.updated_at,
            \\  deleted_at = 0;
        );
        defer ins.deinit();
        try ins.bindText(1, trimmed);
        try ins.bindText(2, norm);
        try ins.bindText(3, dict_id);
        try ins.bindText(4, snippet);
        try ins.bindInt64(5, now);
        try ins.execStep();
        return true;
    }

    pub fn saveBookmark(
        self: *Library,
        word: []const u8,
        dict_id: []const u8,
        snippet: []const u8,
        note: []const u8,
        collection: []const u8,
    ) !void {
        const trimmed = std.mem.trim(u8, word, " \t\r\n");
        if (trimmed.len == 0) return error.InvalidArgument;
        const norm = try text.normalizeKey(self.allocator, trimmed);
        defer self.allocator.free(norm);
        const trimmed_col = std.mem.trim(u8, collection, " \t\r\n");
        const now = fs_util.unixTimestamp();

        var stmt = try self.db.prepare(
            \\INSERT INTO bookmarks (word, norm_key, dict_id, snippet, note, collection, created_at, updated_at, deleted_at)
            \\VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?7, 0)
            \\ON CONFLICT(norm_key, dict_id) DO UPDATE SET
            \\  word = excluded.word,
            \\  snippet = CASE WHEN excluded.snippet != '' THEN excluded.snippet ELSE bookmarks.snippet END,
            \\  note = excluded.note,
            \\  collection = excluded.collection,
            \\  created_at = CASE WHEN bookmarks.deleted_at > 0 OR bookmarks.created_at <= 0 THEN excluded.created_at ELSE bookmarks.created_at END,
            \\  updated_at = excluded.updated_at,
            \\  deleted_at = 0;
        );
        defer stmt.deinit();
        try stmt.bindText(1, trimmed);
        try stmt.bindText(2, norm);
        try stmt.bindText(3, dict_id);
        try stmt.bindText(4, snippet);
        try stmt.bindText(5, note);
        try stmt.bindText(6, trimmed_col);
        try stmt.bindInt64(7, now);
        try stmt.execStep();
    }

    pub fn listBookmarksJson(self: *Library, limit: u32) ![]u8 {
        return try self.listBookmarksExJson(null, limit);
    }

    pub fn listBookmarksExJson(self: *Library, collection_filter: ?[]const u8, limit: u32) ![]u8 {
        const eff_limit: i32 = @intCast(if (limit == 0) 200 else @min(limit, 1000));
        var stmt = if (collection_filter != null)
            try self.db.prepare(
                "SELECT word, norm_key, dict_id, snippet, note, collection, created_at, updated_at FROM bookmarks WHERE deleted_at = 0 AND collection = ?1 ORDER BY created_at DESC LIMIT ?2;",
            )
        else
            try self.db.prepare(
                "SELECT word, norm_key, dict_id, snippet, note, collection, created_at, updated_at FROM bookmarks WHERE deleted_at = 0 ORDER BY created_at DESC LIMIT ?1;",
            );
        defer stmt.deinit();

        if (collection_filter) |cf| {
            try stmt.bindText(1, cf);
            try stmt.bindInt(2, eff_limit);
        } else {
            try stmt.bindInt(1, eff_limit);
        }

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
            try w.writeAll(",\"note\":");
            try text.writeJsonString(w, stmt.columnText(4));
            try w.writeAll(",\"collection\":");
            try text.writeJsonString(w, stmt.columnText(5));
            try w.print(",\"created_at\":{d},\"updated_at\":{d}}}", .{
                stmt.columnInt64(6),
                stmt.columnInt64(7),
            });
        }
        try w.writeByte(']');
        return try out.toOwnedSlice();
    }

    pub fn listBookmarkCollectionsJson(self: *Library) ![]u8 {
        var stmt = try self.db.prepare(
            "SELECT collection, COUNT(*) FROM bookmarks WHERE deleted_at = 0 AND collection != '' GROUP BY collection ORDER BY collection COLLATE NOCASE ASC;",
        );
        defer stmt.deinit();

        var out: std.Io.Writer.Allocating = .init(self.allocator);
        errdefer out.deinit();
        const w = &out.writer;

        try w.writeByte('[');
        var idx: usize = 0;
        while (try stmt.step()) : (idx += 1) {
            if (idx > 0) try w.writeByte(',');
            try w.writeAll("{\"name\":");
            try text.writeJsonString(w, stmt.columnText(0));
            try w.print(",\"count\":{d}}}", .{stmt.columnInt64(1)});
        }
        try w.writeByte(']');
        return try out.toOwnedSlice();
    }

    // --- Cross-Device Sync Export & Deterministic Merge ---

    pub fn exportSyncStateJson(self: *Library, since_ts: i64) ![]u8 {
        const eff_since: i64 = if (since_ts > 0) since_ts else 0;
        const now = fs_util.unixTimestamp();

        var out: std.Io.Writer.Allocating = .init(self.allocator);
        errdefer out.deinit();
        const w = &out.writer;

        try w.print("{{\"schema_version\":1,\"exported_at\":{d},\"history\":[", .{now});
        {
            var stmt = try self.db.prepare(
                "SELECT word, norm_key, dict_id, looked_up_at, lookup_count, deleted_at FROM history WHERE MAX(looked_up_at, deleted_at) >= ?1 ORDER BY norm_key ASC;",
            );
            defer stmt.deinit();
            try stmt.bindInt64(1, eff_since);

            var idx: usize = 0;
            while (try stmt.step()) : (idx += 1) {
                if (idx > 0) try w.writeByte(',');
                try w.writeAll("{\"word\":");
                try text.writeJsonString(w, stmt.columnText(0));
                try w.writeAll(",\"norm_key\":");
                try text.writeJsonString(w, stmt.columnText(1));
                try w.writeAll(",\"dict_id\":");
                try text.writeJsonString(w, stmt.columnText(2));
                try w.print(",\"looked_up_at\":{d},\"lookup_count\":{d},\"deleted_at\":{d}}}", .{
                    stmt.columnInt64(3),
                    stmt.columnInt64(4),
                    stmt.columnInt64(5),
                });
            }
        }

        try w.writeAll("],\"bookmarks\":[");
        {
            var stmt = try self.db.prepare(
                "SELECT word, norm_key, dict_id, snippet, note, collection, created_at, updated_at, deleted_at FROM bookmarks WHERE MAX(created_at, updated_at, deleted_at) >= ?1 ORDER BY norm_key ASC, dict_id ASC;",
            );
            defer stmt.deinit();
            try stmt.bindInt64(1, eff_since);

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
                try w.writeAll(",\"note\":");
                try text.writeJsonString(w, stmt.columnText(4));
                try w.writeAll(",\"collection\":");
                try text.writeJsonString(w, stmt.columnText(5));
                try w.print(",\"created_at\":{d},\"updated_at\":{d},\"deleted_at\":{d}}}", .{
                    stmt.columnInt64(6),
                    stmt.columnInt64(7),
                    stmt.columnInt64(8),
                });
            }
        }

        try w.writeAll("],\"groups\":[");
        {
            var g_stmt = try self.db.prepare(
                "SELECT id, name, icon, sort_order, updated_at, deleted_at FROM groups WHERE MAX(updated_at, deleted_at) >= ?1 ORDER BY sort_order ASC, id ASC;",
            );
            defer g_stmt.deinit();
            try g_stmt.bindInt64(1, eff_since);

            var d_stmt = try self.db.prepare(
                "SELECT dict_id FROM group_dictionaries WHERE group_id = ?1 ORDER BY sort_order ASC, rowid ASC;",
            );
            defer d_stmt.deinit();

            var idx: usize = 0;
            while (try g_stmt.step()) : (idx += 1) {
                if (idx > 0) try w.writeByte(',');
                const gid = g_stmt.columnText(0);
                try w.writeAll("{\"id\":");
                try text.writeJsonString(w, gid);
                try w.writeAll(",\"name\":");
                try text.writeJsonString(w, g_stmt.columnText(1));
                try w.writeAll(",\"icon\":");
                try text.writeJsonString(w, g_stmt.columnText(2));
                try w.print(",\"sort_order\":{d},\"updated_at\":{d},\"deleted_at\":{d},\"dict_ids\":[", .{
                    g_stmt.columnInt(3),
                    g_stmt.columnInt64(4),
                    g_stmt.columnInt64(5),
                });

                d_stmt.reset();
                try d_stmt.bindText(1, gid);
                var didx: usize = 0;
                while (try d_stmt.step()) : (didx += 1) {
                    if (didx > 0) try w.writeByte(',');
                    try text.writeJsonString(w, d_stmt.columnText(0));
                }
                try w.writeAll("]}");
            }
        }

        try w.writeAll("]}");
        return try out.toOwnedSlice();
    }

    fn jsonFieldStr(obj: std.json.ObjectMap, key: []const u8) []const u8 {
        const val = obj.get(key) orelse return "";
        return switch (val) {
            .string => |s| s,
            else => "",
        };
    }

    fn jsonFieldInt64(obj: std.json.ObjectMap, key: []const u8, default: i64) i64 {
        const val = obj.get(key) orelse return default;
        return switch (val) {
            .integer => |n| n,
            .number_string => |s| std.fmt.parseInt(i64, s, 10) catch default,
            else => default,
        };
    }

    fn jsonFieldInt32(obj: std.json.ObjectMap, key: []const u8, default: i32) i32 {
        const v = jsonFieldInt64(obj, key, default);
        return std.math.cast(i32, v) orelse default;
    }

    pub fn mergeSyncStateJson(self: *Library, payload_json: []const u8) ![]u8 {
        const parsed = std.json.parseFromSlice(
            std.json.Value,
            self.allocator,
            payload_json,
            .{},
        ) catch return error.InvalidArgument;
        defer parsed.deinit();

        const root = switch (parsed.value) {
            .object => |obj| obj,
            else => return error.InvalidArgument,
        };

        var history_merged: usize = 0;
        var bookmarks_merged: usize = 0;
        var groups_merged: usize = 0;

        try self.db.exec("BEGIN TRANSACTION;");
        errdefer self.db.exec("ROLLBACK;") catch {};

        // 1. Merge history: LWW on looked_up_at, max(lookup_count), tombstone resurrection if looked_up_at > deleted_at
        if (root.get("history")) |hist_val| {
            if (hist_val == .array and hist_val.array.items.len > 0) {
                var sel = try self.db.prepare(
                    "SELECT word, dict_id, looked_up_at, lookup_count, deleted_at FROM history WHERE norm_key = ?1;",
                );
                defer sel.deinit();
                var ins = try self.db.prepare(
                    "INSERT INTO history (word, norm_key, dict_id, looked_up_at, lookup_count, deleted_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6);",
                );
                defer ins.deinit();
                var upd = try self.db.prepare(
                    "UPDATE history SET word = ?1, dict_id = ?2, looked_up_at = ?3, lookup_count = ?4, deleted_at = ?5 WHERE norm_key = ?6;",
                );
                defer upd.deinit();

                for (hist_val.array.items) |item_val| {
                    if (item_val != .object) continue;
                    const obj = item_val.object;
                    const rh_word = jsonFieldStr(obj, "word");
                    const rh_norm_key = jsonFieldStr(obj, "norm_key");
                    const rh_dict_id = jsonFieldStr(obj, "dict_id");
                    const rh_looked_up_at = jsonFieldInt64(obj, "looked_up_at", 0);
                    const rh_lookup_count = jsonFieldInt64(obj, "lookup_count", 1);
                    const rh_deleted_at = jsonFieldInt64(obj, "deleted_at", 0);

                    const norm_owned: ?[]u8 = if (rh_norm_key.len == 0 and rh_word.len > 0)
                        try text.normalizeKey(self.allocator, rh_word)
                    else
                        null;
                    defer if (norm_owned) |n| self.allocator.free(n);
                    const norm_key = if (rh_norm_key.len > 0) rh_norm_key else (norm_owned orelse continue);
                    if (norm_key.len == 0) continue;

                    const remote_count = @max(@as(i64, 1), rh_lookup_count);
                    const remote_deleted = if (rh_looked_up_at > rh_deleted_at) @as(i64, 0) else rh_deleted_at;

                    sel.reset();
                    try sel.bindText(1, norm_key);
                    if (try sel.step()) {
                        const local_word = try self.allocator.dupe(u8, sel.columnText(0));
                        defer self.allocator.free(local_word);
                        const local_dict = try self.allocator.dupe(u8, sel.columnText(1));
                        defer self.allocator.free(local_dict);
                        const local_looked_up = sel.columnInt64(2);
                        const local_count = @max(@as(i64, 1), sel.columnInt64(3));
                        const local_deleted = sel.columnInt64(4);

                        const merged_looked_up = @max(local_looked_up, rh_looked_up_at);
                        const max_deleted = @max(local_deleted, rh_deleted_at);
                        const final_deleted: i64 = if (merged_looked_up > max_deleted) 0 else max_deleted;
                        const merged_count = @max(local_count, remote_count);
                        const use_remote = rh_looked_up_at > local_looked_up;
                        const final_word = if (use_remote and rh_word.len > 0) rh_word else local_word;
                        const final_dict = if (use_remote) rh_dict_id else local_dict;

                        const changed = merged_looked_up != local_looked_up or
                            final_deleted != local_deleted or
                            merged_count != local_count or
                            !std.mem.eql(u8, final_word, local_word) or
                            !std.mem.eql(u8, final_dict, local_dict);

                        if (changed) {
                            upd.reset();
                            try upd.bindText(1, final_word);
                            try upd.bindText(2, final_dict);
                            try upd.bindInt64(3, merged_looked_up);
                            try upd.bindInt64(4, merged_count);
                            try upd.bindInt64(5, final_deleted);
                            try upd.bindText(6, norm_key);
                            try upd.execStep();
                            history_merged += 1;
                        }
                    } else {
                        ins.reset();
                        try ins.bindText(1, if (rh_word.len > 0) rh_word else norm_key);
                        try ins.bindText(2, norm_key);
                        try ins.bindText(3, rh_dict_id);
                        try ins.bindInt64(4, rh_looked_up_at);
                        try ins.bindInt64(5, remote_count);
                        try ins.bindInt64(6, remote_deleted);
                        try ins.execStep();
                        history_merged += 1;
                    }
                }
            }
        }

        // 2. Merge bookmarks: LWW on max(updated_at, created_at, deleted_at)
        if (root.get("bookmarks")) |bm_val| {
            if (bm_val == .array and bm_val.array.items.len > 0) {
                var sel = try self.db.prepare(
                    "SELECT created_at, updated_at, deleted_at, note, collection FROM bookmarks WHERE norm_key = ?1 AND dict_id = ?2;",
                );
                defer sel.deinit();
                var ins = try self.db.prepare(
                    "INSERT INTO bookmarks (word, norm_key, dict_id, snippet, note, collection, created_at, updated_at, deleted_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9);",
                );
                defer ins.deinit();
                var upd = try self.db.prepare(
                    "UPDATE bookmarks SET word = ?1, snippet = ?2, note = ?3, collection = ?4, created_at = ?5, updated_at = ?6, deleted_at = ?7 WHERE norm_key = ?8 AND dict_id = ?9;",
                );
                defer upd.deinit();

                for (bm_val.array.items) |item_val| {
                    if (item_val != .object) continue;
                    const obj = item_val.object;
                    const rb_word = jsonFieldStr(obj, "word");
                    const rb_norm_key = jsonFieldStr(obj, "norm_key");
                    const rb_dict_id = jsonFieldStr(obj, "dict_id");
                    const rb_snippet = jsonFieldStr(obj, "snippet");
                    const rb_note = jsonFieldStr(obj, "note");
                    const rb_collection = jsonFieldStr(obj, "collection");
                    const rb_created_at = jsonFieldInt64(obj, "created_at", 0);
                    const rb_updated_at = jsonFieldInt64(obj, "updated_at", 0);
                    const rb_deleted_at = jsonFieldInt64(obj, "deleted_at", 0);

                    const norm_owned: ?[]u8 = if (rb_norm_key.len == 0 and rb_word.len > 0)
                        try text.normalizeKey(self.allocator, rb_word)
                    else
                        null;
                    defer if (norm_owned) |n| self.allocator.free(n);
                    const norm_key = if (rb_norm_key.len > 0) rb_norm_key else (norm_owned orelse continue);
                    if (norm_key.len == 0) continue;

                    const remote_ver = @max(rb_updated_at, @max(rb_created_at, rb_deleted_at));
                    const remote_col = std.mem.trim(u8, rb_collection, " \t\r\n");

                    sel.reset();
                    try sel.bindText(1, norm_key);
                    try sel.bindText(2, rb_dict_id);
                    if (try sel.step()) {
                        const local_created = sel.columnInt64(0);
                        const local_updated = sel.columnInt64(1);
                        const local_deleted = sel.columnInt64(2);
                        const local_note = try self.allocator.dupe(u8, sel.columnText(3));
                        defer self.allocator.free(local_note);
                        const local_col = try self.allocator.dupe(u8, sel.columnText(4));
                        defer self.allocator.free(local_col);

                        const local_ver = @max(local_updated, @max(local_created, local_deleted));
                        const merged_created: i64 = if (local_created > 0 and rb_created_at > 0)
                            @min(local_created, rb_created_at)
                        else
                            @max(local_created, rb_created_at);

                        const remote_wins = remote_ver > local_ver or
                            (remote_ver == local_ver and ((rb_deleted_at > local_deleted) or
                            (rb_deleted_at == local_deleted and ((local_note.len == 0 and rb_note.len > 0) or
                            (local_col.len == 0 and remote_col.len > 0)))));

                        if (remote_wins) {
                            upd.reset();
                            try upd.bindText(1, if (rb_word.len > 0) rb_word else norm_key);
                            try upd.bindText(2, rb_snippet);
                            try upd.bindText(3, rb_note);
                            try upd.bindText(4, remote_col);
                            try upd.bindInt64(5, merged_created);
                            try upd.bindInt64(6, @max(rb_updated_at, remote_ver));
                            try upd.bindInt64(7, rb_deleted_at);
                            try upd.bindText(8, norm_key);
                            try upd.bindText(9, rb_dict_id);
                            try upd.execStep();
                            bookmarks_merged += 1;
                        }
                    } else {
                        ins.reset();
                        try ins.bindText(1, if (rb_word.len > 0) rb_word else norm_key);
                        try ins.bindText(2, norm_key);
                        try ins.bindText(3, rb_dict_id);
                        try ins.bindText(4, rb_snippet);
                        try ins.bindText(5, rb_note);
                        try ins.bindText(6, remote_col);
                        try ins.bindInt64(7, rb_created_at);
                        try ins.bindInt64(8, if (rb_updated_at > 0) rb_updated_at else remote_ver);
                        try ins.bindInt64(9, rb_deleted_at);
                        try ins.execStep();
                        bookmarks_merged += 1;
                    }
                }
            }
        }

        // 3. Merge dictionary groups: LWW on max(updated_at, deleted_at)
        if (root.get("groups")) |grp_val| {
            if (grp_val == .array and grp_val.array.items.len > 0) {
                var sel = try self.db.prepare("SELECT updated_at, deleted_at FROM groups WHERE id = ?1;");
                defer sel.deinit();
                var upsert = try self.db.prepare(
                    \\INSERT INTO groups (id, name, icon, sort_order, updated_at, deleted_at)
                    \\VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                    \\ON CONFLICT(id) DO UPDATE SET
                    \\  name = excluded.name,
                    \\  icon = excluded.icon,
                    \\  sort_order = excluded.sort_order,
                    \\  updated_at = excluded.updated_at,
                    \\  deleted_at = excluded.deleted_at;
                );
                defer upsert.deinit();
                var del_gd = try self.db.prepare("DELETE FROM group_dictionaries WHERE group_id = ?1;");
                defer del_gd.deinit();
                var ins_gd = try self.db.prepare(
                    "INSERT OR IGNORE INTO group_dictionaries (group_id, dict_id, sort_order) VALUES (?1, ?2, ?3);",
                );
                defer ins_gd.deinit();

                for (grp_val.array.items) |item_val| {
                    if (item_val != .object) continue;
                    const obj = item_val.object;
                    const rg_id = jsonFieldStr(obj, "id");
                    if (rg_id.len == 0) continue;
                    const rg_name = jsonFieldStr(obj, "name");
                    const rg_icon = jsonFieldStr(obj, "icon");
                    const rg_sort_order = jsonFieldInt32(obj, "sort_order", 0);
                    const rg_updated_at = jsonFieldInt64(obj, "updated_at", 0);
                    const rg_deleted_at = jsonFieldInt64(obj, "deleted_at", 0);
                    const remote_ver = @max(rg_updated_at, rg_deleted_at);

                    sel.reset();
                    try sel.bindText(1, rg_id);
                    var apply = true;
                    if (try sel.step()) {
                        const local_ver = @max(sel.columnInt64(0), sel.columnInt64(1));
                        if (remote_ver <= local_ver) {
                            apply = false;
                        }
                    }

                    if (apply) {
                        upsert.reset();
                        try upsert.bindText(1, rg_id);
                        try upsert.bindText(2, rg_name);
                        try upsert.bindText(3, rg_icon);
                        try upsert.bindInt(4, rg_sort_order);
                        try upsert.bindInt64(5, @max(rg_updated_at, remote_ver));
                        try upsert.bindInt64(6, rg_deleted_at);
                        try upsert.execStep();

                        del_gd.reset();
                        try del_gd.bindText(1, rg_id);
                        try del_gd.execStep();

                        if (rg_deleted_at == 0) {
                            if (obj.get("dict_ids")) |dids_val| {
                                if (dids_val == .array) {
                                    var order_idx: i32 = 0;
                                    for (dids_val.array.items) |dv| {
                                        if (dv != .string or dv.string.len == 0) continue;
                                        ins_gd.reset();
                                        try ins_gd.bindText(1, rg_id);
                                        try ins_gd.bindText(2, dv.string);
                                        try ins_gd.bindInt(3, order_idx);
                                        try ins_gd.execStep();
                                        if (self.db.changes() > 0) order_idx += 1;
                                    }
                                }
                            }
                        }
                        groups_merged += 1;
                    }
                }
            }
        }

        try self.db.exec("COMMIT;");
        if (groups_merged > 0) {
            try self.reloadGroups();
        }

        return try std.fmt.allocPrint(
            self.allocator,
            "{{\"history_merged\":{d},\"bookmarks_merged\":{d},\"groups_merged\":{d}}}",
            .{ history_merged, bookmarks_merged, groups_merged },
        );
    }

    fn parseFilter(filter: ?[]const u8) FilterScope {
        const f = filter orelse return .all_enabled;
        if (f.len == 0) return .all_enabled;
        if (std.mem.startsWith(u8, f, "group:")) {
            return .{ .group = f["group:".len..] };
        }
        return .{ .single_dict = f };
    }

    fn collectTargetDicts(self: *Library, scope: FilterScope) ![]TargetDict {
        var targets: std.ArrayList(TargetDict) = .empty;
        errdefer targets.deinit(self.allocator);

        switch (scope) {
            .all_enabled => {
                for (self.dicts.items) |*d| {
                    if (!d.record.enabled) continue;
                    try targets.append(self.allocator, .{
                        .dict = d,
                        .effective_order = d.record.sort_order,
                    });
                }
            },
            .single_dict => |dict_id| {
                for (self.dicts.items) |*d| {
                    if (std.mem.eql(u8, d.record.id, dict_id)) {
                        try targets.append(self.allocator, .{
                            .dict = d,
                            .effective_order = 0,
                        });
                        break;
                    }
                }
            },
            .group => |group_id| {
                for (self.groups.items) |g| {
                    if (!std.mem.eql(u8, g.id, group_id)) continue;
                    for (g.dict_ids, 0..) |did, idx| {
                        for (self.dicts.items) |*d| {
                            if (std.mem.eql(u8, d.record.id, did)) {
                                try targets.append(self.allocator, .{
                                    .dict = d,
                                    .effective_order = @intCast(idx),
                                });
                                break;
                            }
                        }
                    }
                    break;
                }
            },
        }
        return try targets.toOwnedSlice(self.allocator);
    }
};

fn hasTableColumn(db: *sqlite.Db, table: []const u8, col: []const u8) !bool {
    var sql_buf: [128]u8 = undefined;
    const sql = try std.fmt.bufPrint(&sql_buf, "PRAGMA table_info({s});", .{table});
    var stmt = try db.prepare(sql);
    defer stmt.deinit();
    while (try stmt.step()) {
        if (std.mem.eql(u8, stmt.columnText(1), col)) return true;
    }
    return false;
}

fn tableSchemaContains(db: *sqlite.Db, table: []const u8, needle: []const u8) !bool {
    var stmt = try db.prepare("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = ?1;");
    defer stmt.deinit();
    try stmt.bindText(1, table);
    if (try stmt.step()) {
        return std.mem.indexOf(u8, stmt.columnText(0), needle) != null;
    }
    return false;
}

fn migrateLibrarySchema(db: *sqlite.Db) !void {
    // 0. Dictionary language metadata
    if (!try hasTableColumn(db, "dictionaries", "index_language")) {
        try db.exec("ALTER TABLE dictionaries ADD COLUMN index_language TEXT NOT NULL DEFAULT '';");
    }

    // 1. Smart History columns
    if (!try hasTableColumn(db, "history", "lookup_count")) {
        try db.exec("ALTER TABLE history ADD COLUMN lookup_count INTEGER NOT NULL DEFAULT 1;");
    }
    if (!try hasTableColumn(db, "history", "deleted_at")) {
        try db.exec("ALTER TABLE history ADD COLUMN deleted_at INTEGER NOT NULL DEFAULT 0;");
    }
    try db.exec("CREATE INDEX IF NOT EXISTS idx_history_count ON history(lookup_count DESC, looked_up_at DESC);");

    // 2. Bookmarks notes, collections, and sync metadata
    if (!try hasTableColumn(db, "bookmarks", "note")) {
        try db.exec("ALTER TABLE bookmarks ADD COLUMN note TEXT NOT NULL DEFAULT '';");
    }
    if (!try hasTableColumn(db, "bookmarks", "collection")) {
        try db.exec("ALTER TABLE bookmarks ADD COLUMN collection TEXT NOT NULL DEFAULT '';");
    }
    if (!try hasTableColumn(db, "bookmarks", "updated_at")) {
        try db.exec("ALTER TABLE bookmarks ADD COLUMN updated_at INTEGER NOT NULL DEFAULT 0;");
        try db.exec("UPDATE bookmarks SET updated_at = created_at WHERE updated_at = 0;");
    }
    if (!try hasTableColumn(db, "bookmarks", "deleted_at")) {
        try db.exec("ALTER TABLE bookmarks ADD COLUMN deleted_at INTEGER NOT NULL DEFAULT 0;");
    }
    try db.exec("CREATE INDEX IF NOT EXISTS idx_bookmarks_collection ON bookmarks(collection, created_at DESC);");

    // 3. Groups sync metadata
    if (!try hasTableColumn(db, "groups", "updated_at")) {
        try db.exec("ALTER TABLE groups ADD COLUMN updated_at INTEGER NOT NULL DEFAULT 0;");
    }
    if (!try hasTableColumn(db, "groups", "deleted_at")) {
        try db.exec("ALTER TABLE groups ADD COLUMN deleted_at INTEGER NOT NULL DEFAULT 0;");
    }

    // 4. Drop FK on group_dictionaries.dict_id so synced groups can reference dicts not yet installed locally
    if (try tableSchemaContains(db, "group_dictionaries", "REFERENCES dictionaries")) {
        try db.exec("PRAGMA foreign_keys = OFF;");
        errdefer db.exec("PRAGMA foreign_keys = ON;") catch {};
        try db.exec(
            \\BEGIN TRANSACTION;
            \\CREATE TABLE group_dictionaries_new (
            \\    group_id      TEXT NOT NULL REFERENCES groups(id) ON DELETE CASCADE,
            \\    dict_id       TEXT NOT NULL,
            \\    sort_order    INTEGER NOT NULL DEFAULT 0,
            \\    PRIMARY KEY (group_id, dict_id)
            \\);
            \\INSERT OR IGNORE INTO group_dictionaries_new (group_id, dict_id, sort_order)
            \\    SELECT group_id, dict_id, sort_order FROM group_dictionaries;
            \\DROP TABLE group_dictionaries;
            \\ALTER TABLE group_dictionaries_new RENAME TO group_dictionaries;
            \\CREATE INDEX IF NOT EXISTS idx_group_dicts_order ON group_dictionaries(group_id, sort_order ASC);
            \\COMMIT;
        );
        try db.exec("PRAGMA foreign_keys = ON;");
    }
}

fn formatGroupRecordJson(allocator: Allocator, rec: *const GroupRecord) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();
    try writeGroupRecordJson(&out.writer, rec);
    return try out.toOwnedSlice();
}

fn writeGroupRecordJson(w: *std.Io.Writer, rec: *const GroupRecord) !void {
    try w.writeAll("{\"id\":");
    try text.writeJsonString(w, rec.id);
    try w.writeAll(",\"name\":");
    try text.writeJsonString(w, rec.name);
    try w.writeAll(",\"icon\":");
    try text.writeJsonString(w, rec.icon);
    try w.print(",\"sort_order\":{d},\"dict_ids\":[", .{rec.sort_order});
    for (rec.dict_ids, 0..) |did, i| {
        if (i > 0) try w.writeByte(',');
        try text.writeJsonString(w, did);
    }
    try w.writeAll("]}");
}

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
    try w.writeAll(",\"index_language\":");
    try text.writeJsonString(w, rec.index_language);
    try w.print(",\"enabled\":{s},\"sort_order\":{d},\"css_mode\":{d},\"entry_count\":{d},\"added_at\":{d},\"has_body_fts\":{s}}}", .{
        if (rec.enabled) "true" else "false",
        rec.sort_order,
        @intFromEnum(rec.css_mode),
        rec.entry_count,
        rec.added_at,
        if (rec.has_body_fts) "true" else "false",
    });
}

fn formatLemmaPackRecordJson(allocator: Allocator, rec: *const LemmaPackRecord) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();
    try writeLemmaPackRecordJson(&out.writer, rec);
    return try out.toOwnedSlice();
}

fn writeLemmaPackRecordJson(w: *std.Io.Writer, rec: *const LemmaPackRecord) !void {
    try w.writeAll("{\"id\":");
    try text.writeJsonString(w, rec.id);
    try w.writeAll(",\"lang\":");
    try text.writeJsonString(w, rec.lang);
    try w.writeAll(",\"title\":");
    try text.writeJsonString(w, rec.title);
    try w.writeAll(",\"source\":");
    try text.writeJsonString(w, rec.source);
    try w.print(",\"enabled\":{s},\"sort_order\":{d},\"form_count\":{d},\"added_at\":{d}}}", .{
        if (rec.enabled) "true" else "false",
        rec.sort_order,
        rec.form_count,
        rec.added_at,
    });
}

test "Library multi-dictionary search ranks exact > prefix > substring > fuzzy" {
    const gpa = std.testing.allocator;
    const base_dir = "/tmp/thedict_lib_search_rank_test";
    const d1_path = base_dir ++ "/dict1.thedict";
    const d2_path = base_dir ++ "/dict2.thedict";
    defer {
        fs_util.removeFile(gpa, d1_path);
        fs_util.removeFile(gpa, d2_path);
        fs_util.removeFile(gpa, base_dir ++ "/library.db");
        fs_util.removeFile(gpa, base_dir ++ "/library.db-wal");
        fs_util.removeFile(gpa, base_dir ++ "/library.db-shm");
    }

    try fs_util.mkdirAll(gpa, base_dir);

    // Dict 1 (higher priority sort_order = 0): has prefix + substring + fuzzy candidates
    {
        var w = try dict_db.Writer.create(gpa, d1_path);
        defer w.deinit();
        const a1 = try w.addArticle("<p>A sweet red fruit.</p>", "strawberry");
        try w.addHeadword("strawberry", a1, .primary);
        const a2 = try w.addArticle("<p>A bush with berries.</p>", "berrybush");
        try w.addHeadword("berrybush", a2, .primary);
        const a3 = try w.addArticle("<p>A small pulpy fruit (dict1).</p>", "berry");
        try w.addHeadword("berry", a3, .primary);
        const a4 = try w.addArticle("<p>A fortunate discovery.</p>", "serendipity");
        try w.addHeadword("serendipity", a4, .primary);
        try w.finish("dict-one", "Dict One", "D1", "", "native");
    }

    // Dict 2 (lower priority sort_order = 1): also has exact "berry" + substring "blueberry"
    {
        var w = try dict_db.Writer.create(gpa, d2_path);
        defer w.deinit();
        const a1 = try w.addArticle("<p>A small pulpy fruit (dict2).</p>", "berry");
        try w.addHeadword("berry", a1, .primary);
        const a2 = try w.addArticle("<p>A small blue fruit.</p>", "blueberry");
        try w.addHeadword("blueberry", a2, .primary);
        try w.finish("dict-two", "Dict Two", "D2", "", "native");
    }

    const lib = try Library.open(gpa, base_dir);
    defer lib.close();

    const j1 = try lib.attachDictJson(d1_path);
    gpa.free(j1);
    const j2 = try lib.attachDictJson(d2_path);
    gpa.free(j2);

    const Hit = struct {
        word: []const u8,
        dict_id: []const u8,
        exact: bool,
    };

    // Query "berry" -> exact (dict-one, dict-two) > prefix (berrybush) > substring (blueberry, strawberry)
    const search_json = try lib.searchJson("berry", null, 10);
    defer gpa.free(search_json);

    const parsed = try std.json.parseFromSlice([]Hit, gpa, search_json, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();

    try std.testing.expectEqual(@as(usize, 5), parsed.value.len);
    // Exact matches first, ordered by dict sort_order
    try std.testing.expectEqualStrings("berry", parsed.value[0].word);
    try std.testing.expectEqualStrings("dict-one", parsed.value[0].dict_id);
    try std.testing.expect(parsed.value[0].exact);

    try std.testing.expectEqualStrings("berry", parsed.value[1].word);
    try std.testing.expectEqualStrings("dict-two", parsed.value[1].dict_id);
    try std.testing.expect(parsed.value[1].exact);

    // Prefix match next
    try std.testing.expectEqualStrings("berrybush", parsed.value[2].word);
    try std.testing.expect(!parsed.value[2].exact);

    // Substring fallback matches last
    try std.testing.expectEqualStrings("blueberry", parsed.value[3].word);
    try std.testing.expectEqualStrings("strawberry", parsed.value[4].word);

    // Fuzzy typo query "serendipiy" -> returns "serendipity" even when prefix yields 0 hits
    const fuzzy_json = try lib.searchJson("serendipiy", null, 10);
    defer gpa.free(fuzzy_json);
    const fuzzy_parsed = try std.json.parseFromSlice([]Hit, gpa, fuzzy_json, .{ .ignore_unknown_fields = true });
    defer fuzzy_parsed.deinit();

    try std.testing.expectEqual(@as(usize, 1), fuzzy_parsed.value.len);
    try std.testing.expectEqualStrings("serendipity", fuzzy_parsed.value[0].word);
    try std.testing.expect(!fuzzy_parsed.value[0].exact);
}

test "Library wildcard search ranks primary > alias, shorter first, and deduplicates across dicts" {
    const gpa = std.testing.allocator;
    const base_dir = "/tmp/thedict_lib_wildcard_test";
    const d1_path = base_dir ++ "/dict1.thedict";
    const d2_path = base_dir ++ "/dict2.thedict";
    defer {
        fs_util.removeFile(gpa, d1_path);
        fs_util.removeFile(gpa, d2_path);
        fs_util.removeFile(gpa, base_dir ++ "/library.db");
        fs_util.removeFile(gpa, base_dir ++ "/library.db-wal");
        fs_util.removeFile(gpa, base_dir ++ "/library.db-shm");
    }

    try fs_util.mkdirAll(gpa, base_dir);

    // Dict 1 (sort_order = 0)
    {
        var w = try dict_db.Writer.create(gpa, d1_path);
        defer w.deinit();
        const a1 = try w.addArticle("<p>Feline (dict1)</p>", "cat");
        try w.addHeadword("cat", a1, .primary);
        const a2 = try w.addArticle("<p>Longer word</p>", "combat");
        try w.addHeadword("combat", a2, .primary);
        const a3 = try w.addArticle("<p>Headwear alias</p>", "hat");
        try w.addHeadword("hat", a3, .alias);
        try w.finish("wdict-one", "Wild Dict One", "WD1", "", "native");
    }

    // Dict 2 (sort_order = 1): duplicates "cat", adds "at" and "bat"
    {
        var w = try dict_db.Writer.create(gpa, d2_path);
        defer w.deinit();
        const a1 = try w.addArticle("<p>Feline (dict2)</p>", "cat");
        try w.addHeadword("cat", a1, .primary);
        const a2 = try w.addArticle("<p>Preposition</p>", "at");
        try w.addHeadword("at", a2, .primary);
        const a3 = try w.addArticle("<p>Flying mammal</p>", "bat");
        try w.addHeadword("bat", a3, .primary);
        try w.finish("wdict-two", "Wild Dict Two", "WD2", "", "native");
    }

    const lib = try Library.open(gpa, base_dir);
    defer lib.close();

    const j1 = try lib.attachDictJson(d1_path);
    gpa.free(j1);
    const j2 = try lib.attachDictJson(d2_path);
    gpa.free(j2);

    const Hit = struct {
        word: []const u8,
        dict_id: []const u8,
    };

    // All-dicts mode: "*at" -> primary shorter first ("at", "bat", "cat" from wdict-one, "combat"), then alias ("hat")
    // "cat" is deduplicated across dicts, keeping wdict-one (lower sort_order)
    const all_json = try lib.searchJson("*at", null, 10);
    defer gpa.free(all_json);
    const parsed = try std.json.parseFromSlice([]Hit, gpa, all_json, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();

    try std.testing.expectEqual(@as(usize, 5), parsed.value.len);
    try std.testing.expectEqualStrings("at", parsed.value[0].word);
    try std.testing.expectEqualStrings("bat", parsed.value[1].word);
    try std.testing.expectEqualStrings("cat", parsed.value[2].word);
    try std.testing.expectEqualStrings("wdict-one", parsed.value[2].dict_id);
    try std.testing.expectEqualStrings("combat", parsed.value[3].word);
    try std.testing.expectEqualStrings("hat", parsed.value[4].word);

    // Single-dict mode: only hits from wdict-two ("at", "bat", "cat")
    const d2_json = try lib.searchJson("*at", "wdict-two", 10);
    defer gpa.free(d2_json);
    const parsed_d2 = try std.json.parseFromSlice([]Hit, gpa, d2_json, .{ .ignore_unknown_fields = true });
    defer parsed_d2.deinit();

    try std.testing.expectEqual(@as(usize, 3), parsed_d2.value.len);
    try std.testing.expectEqualStrings("at", parsed_d2.value[0].word);
    try std.testing.expectEqualStrings("bat", parsed_d2.value[1].word);
    try std.testing.expectEqualStrings("cat", parsed_d2.value[2].word);
    try std.testing.expectEqualStrings("wdict-two", parsed_d2.value[2].dict_id);
}

test "Library lookupHtmlJson emits grouped sections metadata and collapsible HTML for multi-dict matches" {
    const gpa = std.testing.allocator;
    const base_dir = "/tmp/thedict_lib_toc_sections_test";
    const d1_path = base_dir ++ "/dict1.thedict";
    const d2_path = base_dir ++ "/dict2.thedict";
    defer {
        fs_util.removeFile(gpa, d1_path);
        fs_util.removeFile(gpa, d2_path);
        fs_util.removeFile(gpa, base_dir ++ "/library.db");
        fs_util.removeFile(gpa, base_dir ++ "/library.db-wal");
        fs_util.removeFile(gpa, base_dir ++ "/library.db-shm");
    }

    try fs_util.mkdirAll(gpa, base_dir);

    // Dict 1 (sort_order = 0): two homograph articles for "lead"
    {
        var w = try dict_db.Writer.create(gpa, d1_path);
        defer w.deinit();
        const a1 = try w.addArticle("<p>To guide or direct.</p>", "lead");
        try w.addHeadword("lead", a1, .primary);
        const a2 = try w.addArticle("<p>A heavy bluish-gray metal.</p>", "lead");
        try w.addHeadword("lead", a2, .primary);
        try w.finish("webster", "Webster's 1913", "Webster", "", "native");
    }

    // Dict 2 (sort_order = 1): one article for "lead"
    {
        var w = try dict_db.Writer.create(gpa, d2_path);
        defer w.deinit();
        const a1 = try w.addArticle("<p>Be in charge of.</p>", "lead");
        try w.addHeadword("lead", a1, .primary);
        try w.finish("oxford", "Oxford English Dictionary", "Oxford", "", "native");
    }

    const lib = try Library.open(gpa, base_dir);
    defer lib.close();

    const j1 = try lib.attachDictJson(d1_path);
    gpa.free(j1);
    const j2 = try lib.attachDictJson(d2_path);
    gpa.free(j2);

    const SectionMeta = struct {
        dict_id: []const u8,
        dict_title: []const u8,
        dict_short_title: []const u8,
        anchor_id: []const u8,
        entry_count: usize,
    };
    const EntryMeta = struct {
        dict_id: []const u8,
        headword: []const u8,
    };
    const LookupResp = struct {
        query: []const u8,
        found: bool,
        entries: []EntryMeta,
        sections: []SectionMeta,
        html: []const u8,
    };

    // All-dicts lookup -> 3 entries, 2 sections, collapsible <details> HTML
    const all_json = try lib.lookupHtmlJson("lead", null, .light, 1.0);
    defer gpa.free(all_json);
    const parsed = try std.json.parseFromSlice(LookupResp, gpa, all_json, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();

    try std.testing.expect(parsed.value.found);
    try std.testing.expectEqual(@as(usize, 3), parsed.value.entries.len);
    try std.testing.expectEqual(@as(usize, 2), parsed.value.sections.len);

    try std.testing.expectEqualStrings("webster", parsed.value.sections[0].dict_id);
    try std.testing.expectEqualStrings("Webster's 1913", parsed.value.sections[0].dict_title);
    try std.testing.expectEqualStrings("Webster", parsed.value.sections[0].dict_short_title);
    try std.testing.expectEqualStrings("td-dict-webster", parsed.value.sections[0].anchor_id);
    try std.testing.expectEqual(@as(usize, 2), parsed.value.sections[0].entry_count);

    try std.testing.expectEqualStrings("oxford", parsed.value.sections[1].dict_id);
    try std.testing.expectEqualStrings("Oxford English Dictionary", parsed.value.sections[1].dict_title);
    try std.testing.expectEqualStrings("Oxford", parsed.value.sections[1].dict_short_title);
    try std.testing.expectEqualStrings("td-dict-oxford", parsed.value.sections[1].anchor_id);
    try std.testing.expectEqual(@as(usize, 1), parsed.value.sections[1].entry_count);

    try std.testing.expect(std.mem.indexOf(u8, parsed.value.html, "<details open id=\"td-dict-webster\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, parsed.value.html, "<details open id=\"td-dict-oxford\"") != null);

    // Single-dict lookup -> 2 entries, 1 section, non-collapsible <section> HTML
    const single_json = try lib.lookupHtmlJson("lead", "webster", .light, 1.0);
    defer gpa.free(single_json);
    const parsed_single = try std.json.parseFromSlice(LookupResp, gpa, single_json, .{ .ignore_unknown_fields = true });
    defer parsed_single.deinit();

    try std.testing.expect(parsed_single.value.found);
    try std.testing.expectEqual(@as(usize, 2), parsed_single.value.entries.len);
    try std.testing.expectEqual(@as(usize, 1), parsed_single.value.sections.len);
    try std.testing.expectEqual(@as(usize, 2), parsed_single.value.sections[0].entry_count);
    try std.testing.expect(std.mem.indexOf(u8, parsed_single.value.html, "<section id=\"td-dict-webster\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, parsed_single.value.html, "<details") == null);

    // Not found -> empty entries and sections
    const missing_json = try lib.lookupHtmlJson("nonexistentword", null, .light, 1.0);
    defer gpa.free(missing_json);
    const parsed_missing = try std.json.parseFromSlice(LookupResp, gpa, missing_json, .{ .ignore_unknown_fields = true });
    defer parsed_missing.deinit();

    try std.testing.expect(!parsed_missing.value.found);
    try std.testing.expectEqual(@as(usize, 0), parsed_missing.value.entries.len);
    try std.testing.expectEqual(@as(usize, 0), parsed_missing.value.sections.len);
}

test "Library morphology search ranking, lookup fallback, also_lemmas footer, and lemma packs" {
    const gpa = std.testing.allocator;
    const base_dir = "/tmp/thedict_lib_morphology_test";
    const d1_path = base_dir ++ "/dict1.thedict";
    const tsv_path = base_dir ++ "/uk.tsv";
    defer {
        fs_util.removeFile(gpa, d1_path);
        fs_util.removeFile(gpa, tsv_path);
        fs_util.removeFile(gpa, base_dir ++ "/lemmas/ukrainian-lemmas.lemma");
        fs_util.removeFile(gpa, base_dir ++ "/library.db");
        fs_util.removeFile(gpa, base_dir ++ "/library.db-wal");
        fs_util.removeFile(gpa, base_dir ++ "/library.db-shm");
        fs_util.removeDir(gpa, base_dir ++ "/lemmas");
        fs_util.removeDir(gpa, base_dir ++ "/dicts");
        fs_util.removeDir(gpa, base_dir);
    }

    try fs_util.mkdirAll(gpa, base_dir);

    {
        var w = try dict_db.Writer.create(gpa, d1_path);
        defer w.deinit();
        const a_go = try w.addArticle("<p>To move or travel.</p>", "go");
        try w.addHeadword("go", a_go, .primary);
        const a_wentworth = try w.addArticle("<p>A surname.</p>", "wentworth");
        try w.addHeadword("wentworth", a_wentworth, .primary);
        const a_run = try w.addArticle("<p>To move swiftly on foot.</p>", "run");
        try w.addHeadword("run", a_run, .primary);
        const a_running = try w.addArticle("<p>The act of moving swiftly.</p>", "running");
        try w.addHeadword("running", a_running, .primary);
        const a_running_board = try w.addArticle("<p>A narrow footboard.</p>", "running board");
        try w.addHeadword("running board", a_running_board, .primary);
        const a_saw = try w.addArticle("<p>A toothed cutting tool.</p>", "saw");
        try w.addHeadword("saw", a_saw, .primary);
        const a_see = try w.addArticle("<p>To perceive with the eyes.</p>", "see");
        try w.addHeadword("see", a_see, .primary);
        const a_pity = try w.addArticle("<p>Вирушити кудись.</p>", "піти");
        try w.addHeadword("піти", a_pity, .primary);
        const a_myaso = try w.addArticle("<p>Харчовий продукт.</p>", "м'ясо");
        try w.addHeadword("м'ясо", a_myaso, .primary);
        const a_gehen = try w.addArticle("<p>To go (German).</p>", "gehen");
        try w.addHeadword("gehen", a_gehen, .primary);
        try w.finish("morph-dict", "Morph Test Dict", "Morph", "", "native");
    }

    try fs_util.writeFile(
        gpa,
        tsv_path,
        "пішла\tпіти\t0\nм’яса\tм'ясо\t0\n",
    );

    const lib = try Library.open(gpa, base_dir);
    defer lib.close();

    const j1 = try lib.attachDictJson(d1_path);
    gpa.free(j1);

    const Hit = struct {
        word: []const u8,
        exact: bool,
        lemma_for: ?[]const u8 = null,
    };

    // 1. "run" -> exact "run" before prefix "running"
    {
        const js = try lib.searchJson("run", null, 10);
        defer gpa.free(js);
        const parsed = try std.json.parseFromSlice([]Hit, gpa, js, .{ .ignore_unknown_fields = true });
        defer parsed.deinit();
        try std.testing.expect(parsed.value.len >= 2);
        try std.testing.expectEqualStrings("run", parsed.value[0].word);
        try std.testing.expect(parsed.value[0].exact);
        try std.testing.expectEqualStrings("running", parsed.value[1].word);
    }

    // 2. "runn" -> prefix "running" first (no lemma for partial prefix)
    {
        const js = try lib.searchJson("runn", null, 10);
        defer gpa.free(js);
        const parsed = try std.json.parseFromSlice([]Hit, gpa, js, .{ .ignore_unknown_fields = true });
        defer parsed.deinit();
        try std.testing.expect(parsed.value.len >= 1);
        try std.testing.expectEqualStrings("running", parsed.value[0].word);
        try std.testing.expect(parsed.value[0].lemma_for == null);
    }

    // 3. "running" -> exact "running", then lemma "run" (<- running), then prefix "running board"
    {
        const js = try lib.searchJson("running", null, 10);
        defer gpa.free(js);
        const parsed = try std.json.parseFromSlice([]Hit, gpa, js, .{ .ignore_unknown_fields = true });
        defer parsed.deinit();
        try std.testing.expectEqual(@as(usize, 3), parsed.value.len);
        try std.testing.expectEqualStrings("running", parsed.value[0].word);
        try std.testing.expect(parsed.value[0].exact);
        try std.testing.expectEqualStrings("run", parsed.value[1].word);
        try std.testing.expectEqualStrings("running", parsed.value[1].lemma_for.?);
        try std.testing.expectEqualStrings("running board", parsed.value[2].word);
        try std.testing.expect(parsed.value[2].lemma_for == null);
    }

    // 4. "went" -> lemma "go" (<- went) before prefix "wentworth"
    {
        const js = try lib.searchJson("went", null, 10);
        defer gpa.free(js);
        const parsed = try std.json.parseFromSlice([]Hit, gpa, js, .{ .ignore_unknown_fields = true });
        defer parsed.deinit();
        try std.testing.expectEqual(@as(usize, 2), parsed.value.len);
        try std.testing.expectEqualStrings("go", parsed.value[0].word);
        try std.testing.expectEqualStrings("went", parsed.value[0].lemma_for.?);
        try std.testing.expectEqualStrings("wentworth", parsed.value[1].word);
    }

    const LookupEntry = struct {
        headword: []const u8,
        lemma_for: ?[]const u8 = null,
    };
    const LookupResp = struct {
        query: []const u8,
        found: bool,
        resolved_lemmas: [][]const u8,
        also_lemmas: [][]const u8,
        entries: []LookupEntry,
        html: []const u8,
    };

    // 5. lookupHtmlJson("went") falls back to "go" with badge
    {
        const js = try lib.lookupHtmlJson("went", null, .light, 1.0);
        defer gpa.free(js);
        const parsed = try std.json.parseFromSlice(LookupResp, gpa, js, .{ .ignore_unknown_fields = true });
        defer parsed.deinit();
        try std.testing.expect(parsed.value.found);
        try std.testing.expectEqual(@as(usize, 1), parsed.value.resolved_lemmas.len);
        try std.testing.expectEqualStrings("go", parsed.value.resolved_lemmas[0]);
        try std.testing.expectEqual(@as(usize, 0), parsed.value.also_lemmas.len);
        try std.testing.expectEqualStrings("go", parsed.value.entries[0].headword);
        try std.testing.expectEqualStrings("went", parsed.value.entries[0].lemma_for.?);
        try std.testing.expect(std.mem.indexOf(u8, parsed.value.html, "td-lemma-badge") != null);
    }

    // 6. lookupHtmlJson("saw") finds exact "saw" and emits bottom footer "Also a form of: see"
    {
        const js = try lib.lookupHtmlJson("saw", null, .light, 1.0);
        defer gpa.free(js);
        const parsed = try std.json.parseFromSlice(LookupResp, gpa, js, .{ .ignore_unknown_fields = true });
        defer parsed.deinit();
        try std.testing.expect(parsed.value.found);
        try std.testing.expectEqual(@as(usize, 0), parsed.value.resolved_lemmas.len);
        try std.testing.expectEqual(@as(usize, 1), parsed.value.also_lemmas.len);
        try std.testing.expectEqualStrings("see", parsed.value.also_lemmas[0]);
        try std.testing.expect(std.mem.indexOf(u8, parsed.value.html, "td-also-lemmas") != null);
        try std.testing.expect(std.mem.indexOf(u8, parsed.value.html, "entry://see") != null);
    }

    // 7. Import Ukrainian TSV lemma pack, test Cyrillic + apostrophe normalization, disable/remove
    {
        const pack_json = try lib.importLemmasTsvJson(tsv_path, "uk", "Ukrainian Lemmas");
        defer gpa.free(pack_json);
        try std.testing.expect(std.mem.indexOf(u8, pack_json, "\"lang\":\"uk\"") != null);

        const uk_lookup = try lib.lookupHtmlJson("пішла", null, .light, 1.0);
        defer gpa.free(uk_lookup);
        const parsed_uk = try std.json.parseFromSlice(LookupResp, gpa, uk_lookup, .{ .ignore_unknown_fields = true });
        defer parsed_uk.deinit();
        try std.testing.expect(parsed_uk.value.found);
        try std.testing.expectEqualStrings("піти", parsed_uk.value.entries[0].headword);

        const apo_lookup = try lib.lookupHtmlJson("мʼяса", null, .light, 1.0);
        defer gpa.free(apo_lookup);
        const parsed_apo = try std.json.parseFromSlice(LookupResp, gpa, apo_lookup, .{ .ignore_unknown_fields = true });
        defer parsed_apo.deinit();
        try std.testing.expect(parsed_apo.value.found);
        try std.testing.expectEqualStrings("м'ясо", parsed_apo.value.entries[0].headword);

        try lib.setLemmaPackEnabled("ukrainian-lemmas", false);
        const disabled_lookup = try lib.lookupHtmlJson("пішла", null, .light, 1.0);
        defer gpa.free(disabled_lookup);
        const parsed_dis = try std.json.parseFromSlice(LookupResp, gpa, disabled_lookup, .{ .ignore_unknown_fields = true });
        defer parsed_dis.deinit();
        try std.testing.expect(!parsed_dis.value.found);

        try lib.removeLemmaPack("ukrainian-lemmas", true);
    }

    // 8. Platform extra_lemmas (e.g. Apple NLTagger fallback for German "gegangen" -> "gehen")
    {
        const extra = [_][]const u8{"gehen"};
        const js = try lib.lookupHtmlJsonWithLemmas("gegangen", null, .light, 1.0, &extra);
        defer gpa.free(js);
        const parsed = try std.json.parseFromSlice(LookupResp, gpa, js, .{ .ignore_unknown_fields = true });
        defer parsed.deinit();
        try std.testing.expect(parsed.value.found);
        try std.testing.expectEqualStrings("gehen", parsed.value.entries[0].headword);
        try std.testing.expectEqualStrings("gegangen", parsed.value.entries[0].lemma_for.?);
    }
}

test "Library buildFullTextIndex, searchFullTextJson, multi-dict BM25 merge, and dropFullTextIndex" {
    const gpa = std.testing.allocator;
    const base_dir = "/tmp/thedict_lib_fulltext_test";
    const d1_path = base_dir ++ "/dict1.thedict";
    const d2_path = base_dir ++ "/dict2.thedict";
    defer {
        fs_util.removeFile(gpa, d1_path);
        fs_util.removeFile(gpa, d2_path);
        fs_util.removeFile(gpa, base_dir ++ "/library.db");
        fs_util.removeFile(gpa, base_dir ++ "/library.db-wal");
        fs_util.removeFile(gpa, base_dir ++ "/library.db-shm");
        fs_util.removeDir(gpa, base_dir ++ "/dicts");
        fs_util.removeDir(gpa, base_dir);
    }

    try fs_util.mkdirAll(gpa, base_dir);

    {
        var w = try dict_db.Writer.create(gpa, d1_path);
        defer w.deinit();
        const a1 = try w.addArticle("<p>A celestial body orbiting a star, such as Mars or Venus.</p>", "planet");
        try w.addHeadword("planet", a1, .primary);
        const a2 = try w.addArticle("<p>A dense forest in a tropical region.</p>", "jungle");
        try w.addHeadword("jungle", a2, .primary);
        try w.finish("astro", "Astronomy Dict", "Astro", "", "native");
    }

    {
        var w = try dict_db.Writer.create(gpa, d2_path);
        defer w.deinit();
        const a1 = try w.addArticle("<p>Orbiting orbiting orbiting a star in a stable elliptical orbit.</p>", "satellite");
        try w.addHeadword("satellite", a1, .primary);
        try w.finish("space", "Space Dict", "Space", "", "native");
    }

    const lib = try Library.open(gpa, base_dir);
    defer lib.close();

    const j1 = try lib.attachDictJson(d1_path);
    gpa.free(j1);
    const j2 = try lib.attachDictJson(d2_path);
    gpa.free(j2);

    // Before building index, listDictionaries reports has_body_fts=false and fulltext search returns []
    const list_before = try lib.listDictionariesJson();
    defer gpa.free(list_before);
    try std.testing.expect(std.mem.indexOf(u8, list_before, "\"has_body_fts\":false") != null);

    const empty_ft = try lib.searchFullTextJson("orbiting", null, 10);
    defer gpa.free(empty_ft);
    try std.testing.expectEqualStrings("[]", empty_ft);

    // Build index across all enabled dictionaries with aggregate progress callback
    const Prog = struct {
        max_cur: u64 = 0,
        last_total: u64 = 0,
    };
    var prog = Prog{};
    const cb = struct {
        fn onProg(cur: u64, tot: u64, _: [*:0]const u8, ud: ?*anyopaque) callconv(.c) void {
            const p: *Prog = @ptrCast(@alignCast(ud.?));
            if (cur > p.max_cur) p.max_cur = cur;
            p.last_total = tot;
        }
    }.onProg;

    try lib.buildFullTextIndex(null, cb, &prog);
    try std.testing.expectEqual(@as(u64, 3), prog.max_cur);
    try std.testing.expectEqual(@as(u64, 3), prog.last_total);

    const list_after = try lib.listDictionariesJson();
    defer gpa.free(list_after);
    try std.testing.expect(std.mem.indexOf(u8, list_after, "\"has_body_fts\":false") == null);
    try std.testing.expect(std.mem.indexOf(u8, list_after, "\"has_body_fts\":true") != null);

    const FtHit = struct {
        word: []const u8,
        dict_id: []const u8,
        snippet: []const u8,
        snippet_html: []const u8,
        exact: bool,
        match_tier: []const u8,
    };

    // Multi-dict full-text search for "orbiting" finds both "satellite" and "planet"
    const ft_json = try lib.searchFullTextJson("orbiting", null, 10);
    defer gpa.free(ft_json);
    const parsed = try std.json.parseFromSlice([]FtHit, gpa, ft_json, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();

    try std.testing.expectEqual(@as(usize, 2), parsed.value.len);
    for (parsed.value) |h| {
        try std.testing.expect(!h.exact);
        try std.testing.expectEqualStrings("body", h.match_tier);
        try std.testing.expect(std.mem.indexOf(u8, h.snippet_html, "<mark>") != null);
    }

    // Filter to single dict "astro"
    const astro_json = try lib.searchFullTextJson("orbiting", "astro", 10);
    defer gpa.free(astro_json);
    const parsed_astro = try std.json.parseFromSlice([]FtHit, gpa, astro_json, .{ .ignore_unknown_fields = true });
    defer parsed_astro.deinit();
    try std.testing.expectEqual(@as(usize, 1), parsed_astro.value.len);
    try std.testing.expectEqualStrings("planet", parsed_astro.value[0].word);

    // Drop index on "astro" and verify only "space" remains indexed
    try lib.dropFullTextIndex("astro");
    const after_drop = try lib.searchFullTextJson("orbiting", null, 10);
    defer gpa.free(after_drop);
    const parsed_drop = try std.json.parseFromSlice([]FtHit, gpa, after_drop, .{ .ignore_unknown_fields = true });
    defer parsed_drop.deinit();
    try std.testing.expectEqual(@as(usize, 1), parsed_drop.value.len);
    try std.testing.expectEqualStrings("satellite", parsed_drop.value[0].word);
}

test "Library dictionary groups CRUD, ordering, disabled dict inclusion, wildcard dedup, and cascade delete" {
    const gpa = std.testing.allocator;
    const base_dir = "/tmp/thedict_lib_groups_test";
    const d1_path = base_dir ++ "/d1.thedict";
    const d2_path = base_dir ++ "/d2.thedict";
    const d3_path = base_dir ++ "/d3.thedict";
    defer {
        fs_util.removeFile(gpa, d1_path);
        fs_util.removeFile(gpa, d2_path);
        fs_util.removeFile(gpa, d3_path);
        fs_util.removeFile(gpa, base_dir ++ "/library.db");
        fs_util.removeFile(gpa, base_dir ++ "/library.db-wal");
        fs_util.removeFile(gpa, base_dir ++ "/library.db-shm");
        fs_util.removeDir(gpa, base_dir ++ "/dicts");
        fs_util.removeDir(gpa, base_dir);
    }

    try fs_util.mkdirAll(gpa, base_dir);

    // Dict 1 (global sort_order 0)
    {
        var w = try dict_db.Writer.create(gpa, d1_path);
        defer w.deinit();
        const a1 = try w.addArticle("<p>Common fruit (d1).</p>", "apple");
        try w.addHeadword("apple", a1, .primary);
        const a2 = try w.addArticle("<p>Feline (d1).</p>", "cat");
        try w.addHeadword("cat", a2, .primary);
        try w.finish("d1", "Dict One", "D1", "", "native");
    }

    // Dict 2 (global sort_order 1)
    {
        var w = try dict_db.Writer.create(gpa, d2_path);
        defer w.deinit();
        const a1 = try w.addArticle("<p>Common fruit (d2).</p>", "apple");
        try w.addHeadword("apple", a1, .primary);
        try w.finish("d2", "Dict Two", "D2", "", "native");
    }

    // Dict 3 (global sort_order 2, will be disabled globally)
    {
        var w = try dict_db.Writer.create(gpa, d3_path);
        defer w.deinit();
        const a1 = try w.addArticle("<p>Tech company (d3).</p>", "apple");
        try w.addHeadword("apple", a1, .primary);
        const a2 = try w.addArticle("<p>Unix command (d3).</p>", "cat");
        try w.addHeadword("cat", a2, .primary);
        try w.finish("d3", "Dict Three", "D3", "", "native");
    }

    const GroupJson = struct {
        id: []const u8,
        name: []const u8,
        icon: []const u8,
        sort_order: i32,
        dict_ids: [][]const u8,
    };
    const Hit = struct {
        word: []const u8,
        dict_id: []const u8,
    };
    const SectionMeta = struct {
        dict_id: []const u8,
    };
    const LookupResp = struct {
        found: bool,
        sections: []SectionMeta,
    };

    {
        const lib = try Library.open(gpa, base_dir);
        defer lib.close();

        const j1 = try lib.attachDictJson(d1_path);
        gpa.free(j1);
        const j2 = try lib.attachDictJson(d2_path);
        gpa.free(j2);
        const j3 = try lib.attachDictJson(d3_path);
        gpa.free(j3);

        // Disable d3 globally
        try lib.setDictionaryEnabled("d3", false);

        // "All" search excludes d3
        const all_json = try lib.searchJson("apple", null, 10);
        defer gpa.free(all_json);
        const all_parsed = try std.json.parseFromSlice([]Hit, gpa, all_json, .{ .ignore_unknown_fields = true });
        defer all_parsed.deinit();
        try std.testing.expectEqual(@as(usize, 2), all_parsed.value.len);
        try std.testing.expectEqualStrings("d1", all_parsed.value[0].dict_id);
        try std.testing.expectEqualStrings("d2", all_parsed.value[1].dict_id);

        // Create group "Tech" with [d3, d1] (includes disabled d3, custom order d3 before d1)
        const saved_json = try lib.saveGroupJson(null, "Tech", "cpu", &.{ "d3", "d1" });
        defer gpa.free(saved_json);
        const saved = try std.json.parseFromSlice(GroupJson, gpa, saved_json, .{ .ignore_unknown_fields = true });
        defer saved.deinit();
        try std.testing.expectEqualStrings("tech", saved.value.id);
        try std.testing.expectEqualStrings("Tech", saved.value.name);
        try std.testing.expectEqualStrings("cpu", saved.value.icon);
        try std.testing.expectEqual(@as(usize, 2), saved.value.dict_ids.len);
        try std.testing.expectEqualStrings("d3", saved.value.dict_ids[0]);
        try std.testing.expectEqualStrings("d1", saved.value.dict_ids[1]);

        // Group search includes disabled d3, respects group order (d3 before d1), excludes d2
        const grp_search = try lib.searchJson("apple", "group:tech", 10);
        defer gpa.free(grp_search);
        const grp_hits = try std.json.parseFromSlice([]Hit, gpa, grp_search, .{ .ignore_unknown_fields = true });
        defer grp_hits.deinit();
        try std.testing.expectEqual(@as(usize, 2), grp_hits.value.len);
        try std.testing.expectEqualStrings("d3", grp_hits.value[0].dict_id);
        try std.testing.expectEqualStrings("d1", grp_hits.value[1].dict_id);

        // Group lookup HTML returns sections in group order (d3 then d1)
        const grp_lookup = try lib.lookupHtmlJson("apple", "group:tech", .light, 1.0);
        defer gpa.free(grp_lookup);
        const grp_l_parsed = try std.json.parseFromSlice(LookupResp, gpa, grp_lookup, .{ .ignore_unknown_fields = true });
        defer grp_l_parsed.deinit();
        try std.testing.expect(grp_l_parsed.value.found);
        try std.testing.expectEqual(@as(usize, 2), grp_l_parsed.value.sections.len);
        try std.testing.expectEqualStrings("d3", grp_l_parsed.value.sections[0].dict_id);
        try std.testing.expectEqualStrings("d1", grp_l_parsed.value.sections[1].dict_id);

        // Wildcard search in group deduplicates "cat" by norm_key, keeping d3 (first in group)
        const wild_json = try lib.searchJson("*at", "group:tech", 10);
        defer gpa.free(wild_json);
        const wild_hits = try std.json.parseFromSlice([]Hit, gpa, wild_json, .{ .ignore_unknown_fields = true });
        defer wild_hits.deinit();
        try std.testing.expectEqual(@as(usize, 1), wild_hits.value.len);
        try std.testing.expectEqualStrings("cat", wild_hits.value[0].word);
        try std.testing.expectEqualStrings("d3", wild_hits.value[0].dict_id);

        // Unknown group yields empty results
        const empty_s = try lib.searchJson("apple", "group:unknown", 10);
        defer gpa.free(empty_s);
        try std.testing.expectEqualStrings("[]", empty_s);
        const empty_l = try lib.lookupHtmlJson("apple", "group:unknown", .light, 1.0);
        defer gpa.free(empty_l);
        const empty_l_parsed = try std.json.parseFromSlice(LookupResp, gpa, empty_l, .{ .ignore_unknown_fields = true });
        defer empty_l_parsed.deinit();
        try std.testing.expect(!empty_l_parsed.value.found);

        // Duplicate name gets unique slug "tech-2" and reordering works
        const saved2_json = try lib.saveGroupJson(null, "Tech", "folder", &.{"d2"});
        defer gpa.free(saved2_json);
        const saved2 = try std.json.parseFromSlice(GroupJson, gpa, saved2_json, .{ .ignore_unknown_fields = true });
        defer saved2.deinit();
        try std.testing.expectEqualStrings("tech-2", saved2.value.id);

        try lib.setGroupOrder(&.{ "tech-2", "tech" });
        const list_json = try lib.listGroupsJson();
        defer gpa.free(list_json);
        const listed = try std.json.parseFromSlice([]GroupJson, gpa, list_json, .{ .ignore_unknown_fields = true });
        defer listed.deinit();
        try std.testing.expectEqual(@as(usize, 2), listed.value.len);
        try std.testing.expectEqualStrings("tech-2", listed.value[0].id);
        try std.testing.expectEqualStrings("tech", listed.value[1].id);

        // Removing d3 cascades out of group_dictionaries
        try lib.removeDictionary("d3", false);
        const after_rm_json = try lib.listGroupsJson();
        defer gpa.free(after_rm_json);
        const after_rm = try std.json.parseFromSlice([]GroupJson, gpa, after_rm_json, .{ .ignore_unknown_fields = true });
        defer after_rm.deinit();
        try std.testing.expectEqual(@as(usize, 1), after_rm.value[1].dict_ids.len);
        try std.testing.expectEqualStrings("d1", after_rm.value[1].dict_ids[0]);

        // Update existing group name & dicts
        const upd_json = try lib.saveGroupJson("tech", "Engineering", "wrench", &.{ "d1", "d2" });
        defer gpa.free(upd_json);
        const upd = try std.json.parseFromSlice(GroupJson, gpa, upd_json, .{ .ignore_unknown_fields = true });
        defer upd.deinit();
        try std.testing.expectEqualStrings("tech", upd.value.id);
        try std.testing.expectEqualStrings("Engineering", upd.value.name);
        try std.testing.expectEqual(@as(usize, 2), upd.value.dict_ids.len);
    }

    // Reopen library to verify persistence & deleteGroup
    {
        const lib = try Library.open(gpa, base_dir);
        defer lib.close();

        const list_json = try lib.listGroupsJson();
        defer gpa.free(list_json);
        const listed = try std.json.parseFromSlice([]GroupJson, gpa, list_json, .{ .ignore_unknown_fields = true });
        defer listed.deinit();
        try std.testing.expectEqual(@as(usize, 2), listed.value.len);
        try std.testing.expectEqualStrings("Engineering", listed.value[1].name);

        try lib.deleteGroup("tech");
        const after_del = try lib.listGroupsJson();
        defer gpa.free(after_del);
        const listed_after = try std.json.parseFromSlice([]GroupJson, gpa, after_del, .{ .ignore_unknown_fields = true });
        defer listed_after.deinit();
        try std.testing.expectEqual(@as(usize, 1), listed_after.value.len);
        try std.testing.expectEqualStrings("tech-2", listed_after.value[0].id);
    }
}

test "Library schema migration preserves legacy history, bookmarks, and drops group_dictionaries dict FK" {
    const gpa = std.testing.allocator;
    const base_dir = "/tmp/thedict_lib_migration_test";
    const db_path = base_dir ++ "/library.db";
    defer {
        fs_util.removeFile(gpa, db_path);
        fs_util.removeFile(gpa, base_dir ++ "/library.db-wal");
        fs_util.removeFile(gpa, base_dir ++ "/library.db-shm");
        fs_util.removeDir(gpa, base_dir ++ "/dicts");
        fs_util.removeDir(gpa, base_dir ++ "/lemmas");
        fs_util.removeDir(gpa, base_dir);
    }

    try fs_util.mkdirAll(gpa, base_dir);

    // Seed an old-schema library.db without lookup_count, note, collection, updated_at, deleted_at
    {
        var db = try sqlite.Db.openReadWrite(gpa, db_path);
        defer db.close();
        try db.exec(
            \\CREATE TABLE dictionaries (
            \\    id TEXT PRIMARY KEY, path TEXT NOT NULL, title TEXT NOT NULL, short_title TEXT NOT NULL,
            \\    description TEXT NOT NULL DEFAULT '', source_format TEXT NOT NULL DEFAULT '',
            \\    enabled INTEGER NOT NULL DEFAULT 1, sort_order INTEGER NOT NULL DEFAULT 0,
            \\    css_mode INTEGER NOT NULL DEFAULT 0, entry_count INTEGER NOT NULL DEFAULT 0,
            \\    added_at INTEGER NOT NULL
            \\);
            \\CREATE TABLE groups (
            \\    id TEXT PRIMARY KEY, name TEXT NOT NULL, icon TEXT NOT NULL DEFAULT '',
            \\    sort_order INTEGER NOT NULL DEFAULT 0
            \\);
            \\CREATE TABLE group_dictionaries (
            \\    group_id TEXT NOT NULL REFERENCES groups(id) ON DELETE CASCADE,
            \\    dict_id TEXT NOT NULL REFERENCES dictionaries(id) ON DELETE CASCADE,
            \\    sort_order INTEGER NOT NULL DEFAULT 0,
            \\    PRIMARY KEY (group_id, dict_id)
            \\);
            \\CREATE TABLE history (
            \\    id INTEGER PRIMARY KEY AUTOINCREMENT, word TEXT NOT NULL, norm_key TEXT NOT NULL UNIQUE,
            \\    dict_id TEXT NOT NULL DEFAULT '', looked_up_at INTEGER NOT NULL
            \\);
            \\CREATE TABLE bookmarks (
            \\    id INTEGER PRIMARY KEY AUTOINCREMENT, word TEXT NOT NULL, norm_key TEXT NOT NULL,
            \\    dict_id TEXT NOT NULL DEFAULT '', snippet TEXT NOT NULL DEFAULT '',
            \\    created_at INTEGER NOT NULL, UNIQUE(norm_key, dict_id)
            \\);
            \\INSERT INTO history (word, norm_key, dict_id, looked_up_at) VALUES ('Serendipity', 'serendipity', 'd1', 1000);
            \\INSERT INTO bookmarks (word, norm_key, dict_id, snippet, created_at) VALUES ('Ephemeral', 'ephemeral', 'd1', 'Short-lived', 2000);
            \\INSERT INTO groups (id, name, icon, sort_order) VALUES ('eng', 'English', 'globe', 0);
        );
    }

    const lib = try Library.open(gpa, base_dir);
    defer lib.close();

    // Existing history row migrated with lookup_count = 1
    const HistRow = struct { word: []const u8, lookup_count: i64 };
    const h_json = try lib.listHistoryJson(10);
    defer gpa.free(h_json);
    const h_parsed = try std.json.parseFromSlice([]HistRow, gpa, h_json, .{ .ignore_unknown_fields = true });
    defer h_parsed.deinit();
    try std.testing.expectEqual(@as(usize, 1), h_parsed.value.len);
    try std.testing.expectEqualStrings("Serendipity", h_parsed.value[0].word);
    try std.testing.expectEqual(@as(i64, 1), h_parsed.value[0].lookup_count);

    // Existing bookmark row migrated with note="", collection="", updated_at=created_at
    const BmRow = struct { word: []const u8, note: []const u8, collection: []const u8, created_at: i64, updated_at: i64 };
    const b_json = try lib.listBookmarksJson(10);
    defer gpa.free(b_json);
    const b_parsed = try std.json.parseFromSlice([]BmRow, gpa, b_json, .{ .ignore_unknown_fields = true });
    defer b_parsed.deinit();
    try std.testing.expectEqual(@as(usize, 1), b_parsed.value.len);
    try std.testing.expectEqualStrings("Ephemeral", b_parsed.value[0].word);
    try std.testing.expectEqualStrings("", b_parsed.value[0].note);
    try std.testing.expectEqualStrings("", b_parsed.value[0].collection);
    try std.testing.expectEqual(@as(i64, 2000), b_parsed.value[0].updated_at);

    // Syncing a group referencing a dict_id not installed locally must succeed (FK dropped)
    const merge_res = try lib.mergeSyncStateJson(
        \\{"schema_version":1,"groups":[{"id":"remote-grp","name":"Remote","icon":"star","sort_order":1,"dict_ids":["uninstalled-dict"],"updated_at":5000,"deleted_at":0}]}
    );
    defer gpa.free(merge_res);
    try std.testing.expect(std.mem.indexOf(u8, merge_res, "\"groups_merged\":1") != null);
    try std.testing.expectEqual(@as(usize, 2), lib.groups.items.len);
}

test "Library smart history counts, sorting, deletion, and bookmark notes/collections" {
    const gpa = std.testing.allocator;
    const base_dir = "/tmp/thedict_lib_smart_hist_bm_test";
    defer {
        fs_util.removeFile(gpa, base_dir ++ "/library.db");
        fs_util.removeFile(gpa, base_dir ++ "/library.db-wal");
        fs_util.removeFile(gpa, base_dir ++ "/library.db-shm");
        fs_util.removeDir(gpa, base_dir ++ "/dicts");
        fs_util.removeDir(gpa, base_dir ++ "/lemmas");
        fs_util.removeDir(gpa, base_dir);
    }

    const lib = try Library.open(gpa, base_dir);
    defer lib.close();

    // Smart History: increment lookup_count on repeats
    try lib.addHistory("alpha", "d1");
    try lib.addHistory("beta", "d1");
    try lib.addHistory("beta", "d1");
    try lib.addHistory("beta", "d1");
    try lib.addHistory("gamma", "d1");
    try lib.addHistory("gamma", "d1");

    const HistRow = struct { word: []const u8, norm_key: []const u8, lookup_count: i64 };
    const freq_json = try lib.listHistoryExJson(.most_looked_up, 2, 10);
    defer gpa.free(freq_json);
    const freq = try std.json.parseFromSlice([]HistRow, gpa, freq_json, .{ .ignore_unknown_fields = true });
    defer freq.deinit();
    try std.testing.expectEqual(@as(usize, 2), freq.value.len);
    try std.testing.expectEqualStrings("beta", freq.value[0].word);
    try std.testing.expectEqual(@as(i64, 3), freq.value[0].lookup_count);
    try std.testing.expectEqualStrings("gamma", freq.value[1].word);
    try std.testing.expectEqual(@as(i64, 2), freq.value[1].lookup_count);

    // Delete single item & re-lookup resets count to 1
    try lib.deleteHistoryItem("beta");
    const after_del_json = try lib.listHistoryExJson(.most_looked_up, 1, 10);
    defer gpa.free(after_del_json);
    try std.testing.expect(std.mem.indexOf(u8, after_del_json, "\"beta\"") == null);

    try lib.addHistory("beta", "d1");
    const revived_json = try lib.listHistoryExJson(.most_looked_up, 1, 10);
    defer gpa.free(revived_json);
    const revived = try std.json.parseFromSlice([]HistRow, gpa, revived_json, .{ .ignore_unknown_fields = true });
    defer revived.deinit();
    var found_beta = false;
    for (revived.value) |item| {
        if (std.mem.eql(u8, item.norm_key, "beta")) {
            try std.testing.expectEqual(@as(i64, 1), item.lookup_count);
            found_beta = true;
        }
    }
    try std.testing.expect(found_beta);

    // Bookmarks with notes & collections
    try lib.saveBookmark("Ubiquitous", "d1", "Present everywhere", "Great IELTS C1 word", "IELTS");
    try lib.saveBookmark("Pragmatic", "d1", "Dealing with things sensibly", "Use in essays", "IELTS");
    try lib.saveBookmark("Monad", "d2", "A monoid in the category of endofunctors", "", "Tech");
    try lib.saveBookmark("Plain", "d1", "Uncategorized", "", "");

    const ColRow = struct { name: []const u8, count: i64 };
    const cols_json = try lib.listBookmarkCollectionsJson();
    defer gpa.free(cols_json);
    const cols = try std.json.parseFromSlice([]ColRow, gpa, cols_json, .{ .ignore_unknown_fields = true });
    defer cols.deinit();
    try std.testing.expectEqual(@as(usize, 2), cols.value.len);
    try std.testing.expectEqualStrings("IELTS", cols.value[0].name);
    try std.testing.expectEqual(@as(i64, 2), cols.value[0].count);
    try std.testing.expectEqualStrings("Tech", cols.value[1].name);
    try std.testing.expectEqual(@as(i64, 1), cols.value[1].count);

    const BmRow = struct { word: []const u8, note: []const u8, collection: []const u8 };
    const ielts_json = try lib.listBookmarksExJson("IELTS", 50);
    defer gpa.free(ielts_json);
    const ielts = try std.json.parseFromSlice([]BmRow, gpa, ielts_json, .{ .ignore_unknown_fields = true });
    defer ielts.deinit();
    try std.testing.expectEqual(@as(usize, 2), ielts.value.len);

    const uncat_json = try lib.listBookmarksExJson("", 50);
    defer gpa.free(uncat_json);
    const uncat = try std.json.parseFromSlice([]BmRow, gpa, uncat_json, .{ .ignore_unknown_fields = true });
    defer uncat.deinit();
    try std.testing.expectEqual(@as(usize, 1), uncat.value.len);
    try std.testing.expectEqualStrings("Plain", uncat.value[0].word);
}

test "Library sync export and deterministic merge (LWW, max lookup_count, tombstones)" {
    const gpa = std.testing.allocator;
    const dir_a = "/tmp/thedict_lib_sync_a";
    const dir_b = "/tmp/thedict_lib_sync_b";
    defer {
        for ([_][]const u8{ dir_a, dir_b }) |d| {
            const p1 = std.fmt.allocPrint(gpa, "{s}/library.db", .{d}) catch continue;
            defer gpa.free(p1);
            fs_util.removeFile(gpa, p1);
            const p2 = std.fmt.allocPrint(gpa, "{s}/library.db-wal", .{d}) catch continue;
            defer gpa.free(p2);
            fs_util.removeFile(gpa, p2);
            const p3 = std.fmt.allocPrint(gpa, "{s}/library.db-shm", .{d}) catch continue;
            defer gpa.free(p3);
            fs_util.removeFile(gpa, p3);
            const d1 = std.fmt.allocPrint(gpa, "{s}/dicts", .{d}) catch continue;
            defer gpa.free(d1);
            fs_util.removeDir(gpa, d1);
            const d2 = std.fmt.allocPrint(gpa, "{s}/lemmas", .{d}) catch continue;
            defer gpa.free(d2);
            fs_util.removeDir(gpa, d2);
            fs_util.removeDir(gpa, d);
        }
    }

    const lib_a = try Library.open(gpa, dir_a);
    defer lib_a.close();
    const lib_b = try Library.open(gpa, dir_b);
    defer lib_b.close();

    // Device A: lookup "ephemeral" x3, save bookmark with note
    try lib_a.addHistory("ephemeral", "d1");
    try lib_a.addHistory("ephemeral", "d1");
    try lib_a.addHistory("ephemeral", "d1");
    try lib_a.saveBookmark("ephemeral", "d1", "lasting a very short time", "Note A", "Vocab");

    // Device B: lookup "ephemeral" x1 and "lucid" x2
    try lib_b.addHistory("ephemeral", "d1");
    try lib_b.addHistory("lucid", "d2");
    try lib_b.addHistory("lucid", "d2");

    // Sync A -> B
    const export_a = try lib_a.exportSyncStateJson(0);
    defer gpa.free(export_a);
    const merge_b = try lib_b.mergeSyncStateJson(export_a);
    defer gpa.free(merge_b);
    try std.testing.expect(std.mem.indexOf(u8, merge_b, "\"history_merged\":1") != null);
    try std.testing.expect(std.mem.indexOf(u8, merge_b, "\"bookmarks_merged\":1") != null);

    // Re-applying same payload is idempotent (0 changes, count stays 3)
    const merge_b_again = try lib_b.mergeSyncStateJson(export_a);
    defer gpa.free(merge_b_again);
    try std.testing.expect(std.mem.indexOf(u8, merge_b_again, "\"history_merged\":0") != null);

    // Verify B now has ephemeral with lookup_count = 3 and bookmark Note A
    const HistRow = struct { norm_key: []const u8, lookup_count: i64 };
    const b_hist_json = try lib_b.listHistoryExJson(.most_looked_up, 1, 10);
    defer gpa.free(b_hist_json);
    const b_hist = try std.json.parseFromSlice([]HistRow, gpa, b_hist_json, .{ .ignore_unknown_fields = true });
    defer b_hist.deinit();
    try std.testing.expectEqual(@as(usize, 2), b_hist.value.len);
    try std.testing.expectEqualStrings("ephemeral", b_hist.value[0].norm_key);
    try std.testing.expectEqual(@as(i64, 3), b_hist.value[0].lookup_count);

    // Test tombstone delete vs newer resurrection via explicit timestamps
    const del_payload =
        \\{"schema_version":1,"history":[{"word":"lucid","norm_key":"lucid","dict_id":"d2","looked_up_at":100,"lookup_count":2,"deleted_at":9999999999}]}
    ;
    const m_del = try lib_b.mergeSyncStateJson(del_payload);
    defer gpa.free(m_del);
    const after_del = try lib_b.listHistoryJson(10);
    defer gpa.free(after_del);
    try std.testing.expect(std.mem.indexOf(u8, after_del, "\"lucid\"") == null);

    // Newer lookup resurrects deleted history item
    const revive_payload =
        \\{"schema_version":1,"history":[{"word":"lucid","norm_key":"lucid","dict_id":"d2","looked_up_at":10000000005,"lookup_count":4,"deleted_at":0}]}
    ;
    const m_rev = try lib_b.mergeSyncStateJson(revive_payload);
    defer gpa.free(m_rev);
    const after_rev = try lib_b.listHistoryJson(10);
    defer gpa.free(after_rev);
    try std.testing.expect(std.mem.indexOf(u8, after_rev, "\"lucid\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, after_rev, "\"lookup_count\":4") != null);

    // Malformed JSON returns error.InvalidArgument
    try std.testing.expectError(error.InvalidArgument, lib_b.mergeSyncStateJson("{not-json"));
}

test "Library exposes index_language, audio_urls, and pronunciations in lookup JSON" {
    const gpa = std.testing.allocator;
    const base_dir = "/tmp/thedict_lib_pron_test";
    const dict_path = base_dir ++ "/en_pron.thedict";
    defer {
        fs_util.removeFile(gpa, dict_path);
        fs_util.removeFile(gpa, base_dir ++ "/library.db");
        fs_util.removeFile(gpa, base_dir ++ "/library.db-wal");
        fs_util.removeFile(gpa, base_dir ++ "/library.db-shm");
    }

    try fs_util.mkdirAll(gpa, base_dir);
    {
        var w = try dict_db.Writer.create(gpa, dict_path);
        defer w.deinit();
        try w.setMeta("index_language", "English");
        try w.setMeta("contents_language", "Ukrainian");
        const a1 = try w.addArticle(
            "<div class=\"dsl-entry\"><span class=\"dsl-t\">[ˌsɛr.ənˈdɪp.ɪ.ti]</span> <a href=\"sound://audio/serendipity.mp3\">🔊</a> щаслива випадковість</div>",
            "serendipity",
        );
        try w.addHeadword("serendipity", a1, .primary);
        try w.finish("en-pron", "English-Ukrainian", "EN-UK", "", "dsl");
    }

    const lib = try Library.open(gpa, base_dir);
    defer lib.close();

    const attached = try lib.attachDictJson(dict_path);
    defer gpa.free(attached);
    try std.testing.expect(std.mem.indexOf(u8, attached, "\"index_language\":\"English\"") != null);

    const lookup_json = try lib.lookupHtmlJson("serendipity", null, .light, 1.0);
    defer gpa.free(lookup_json);
    try std.testing.expect(std.mem.indexOf(u8, lookup_json, "\"index_language\":\"English\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, lookup_json, "\"audio_urls\":[\"thedict-res://en-pron/audio/serendipity.mp3\"]") != null);
    try std.testing.expect(std.mem.indexOf(u8, lookup_json, "\"respelling\":\"sehr-uhn-DIP-ih-tee\"") != null);
}

test "Library randomEntryJson determinism, variety, empty library, and scope filtering" {
    const gpa = std.testing.allocator;
    const base_dir = "/tmp/thedict_lib_random_test";
    const dict_a = base_dir ++ "/dict_a.thedict";
    const dict_b = base_dir ++ "/dict_b.thedict";
    defer {
        fs_util.removeFile(gpa, dict_a);
        fs_util.removeFile(gpa, dict_b);
        fs_util.removeFile(gpa, base_dir ++ "/library.db");
        fs_util.removeFile(gpa, base_dir ++ "/library.db-wal");
        fs_util.removeFile(gpa, base_dir ++ "/library.db-shm");
        fs_util.removeDir(gpa, base_dir ++ "/dicts");
        fs_util.removeDir(gpa, base_dir ++ "/lemmas");
        fs_util.removeDir(gpa, base_dir);
    }

    try fs_util.mkdirAll(gpa, base_dir);
    const lib = try Library.open(gpa, base_dir);
    defer lib.close();

    // 1. Empty library -> "null"
    {
        const res = try lib.randomEntryJson(null, 12345);
        defer gpa.free(res);
        try std.testing.expectEqualStrings("null", res);
    }

    // Create two dictionaries
    {
        var w = try dict_db.Writer.create(gpa, dict_a);
        defer w.deinit();
        const a1 = try w.addArticle("<p>An atmospheric phenomenon of luminous bands in the polar sky.</p>", "aurora");
        try w.addHeadword("aurora", a1, .primary);
        const a2 = try w.addArticle("<p>A gentle, mild breeze blowing from the west in spring.</p>", "zephyr");
        try w.addHeadword("zephyr", a2, .primary);
        const a3 = try w.addArticle("<p>A deep, resonant, and harmonious sound echoing softly.</p>", "sonorous");
        try w.addHeadword("sonorous", a3, .primary);
        try w.finish("alpha", "Alpha Lexicon", "Alpha", "", "native");
    }
    {
        var w = try dict_db.Writer.create(gpa, dict_b);
        defer w.deinit();
        const b1 = try w.addArticle("<p>A botanical term for a flowering plant native to alpine meadows.</p>", "edelweiss");
        try w.addHeadword("edelweiss", b1, .primary);
        const b2 = try w.addArticle("<p>A perennial herb with aromatic leaves used in culinary dishes.</p>", "tarragon");
        try w.addHeadword("tarragon", b2, .primary);
        try w.finish("beta", "Beta Botanical", "Beta", "", "native");
    }

    const att_a = try lib.attachDictJson(dict_a);
    defer gpa.free(att_a);
    const att_b = try lib.attachDictJson(dict_b);
    defer gpa.free(att_b);

    const RandomRow = struct {
        word: []const u8,
        norm_key: []const u8,
        dict_id: []const u8,
        dict_title: []const u8,
        dict_short_title: []const u8,
        article_id: i64,
        snippet: []const u8,
    };

    // 2. Determinism for same seed
    const r1 = try lib.randomEntryJson(null, 9999);
    defer gpa.free(r1);
    const r2 = try lib.randomEntryJson(null, 9999);
    defer gpa.free(r2);
    try std.testing.expectEqualStrings(r1, r2);

    const parsed1 = try std.json.parseFromSlice(RandomRow, gpa, r1, .{});
    defer parsed1.deinit();
    try std.testing.expect(parsed1.value.word.len >= 3);
    try std.testing.expect(parsed1.value.snippet.len >= 24);
    try std.testing.expect(parsed1.value.dict_short_title.len > 0);

    // 3. Different seeds produce different words
    var seen_words = std.StringHashMap(void).init(gpa);
    defer {
        var it = seen_words.keyIterator();
        while (it.next()) |k| gpa.free(k.*);
        seen_words.deinit();
    }
    for (1..30) |s| {
        const rj = try lib.randomEntryJson(null, @intCast(s));
        defer gpa.free(rj);
        const p = try std.json.parseFromSlice(RandomRow, gpa, rj, .{});
        defer p.deinit();
        if (!seen_words.contains(p.value.word)) {
            try seen_words.put(try gpa.dupe(u8, p.value.word), {});
        }
    }
    try std.testing.expect(seen_words.count() >= 3);

    // 4. Single dictionary scope filter
    for (1..10) |s| {
        const rj = try lib.randomEntryJson("beta", @intCast(s));
        defer gpa.free(rj);
        const p = try std.json.parseFromSlice(RandomRow, gpa, rj, .{});
        defer p.deinit();
        try std.testing.expectEqualStrings("beta", p.value.dict_id);
        try std.testing.expectEqualStrings("Beta", p.value.dict_short_title);
    }

    // 5. Group scope filter (including globally disabled dict)
    try lib.setDictionaryEnabled("beta", false);
    const grp_ids = [_][]const u8{"beta"};
    const grp_json = try lib.saveGroupJson(null, "Flora", "leaf", &grp_ids);
    defer gpa.free(grp_json);

    const g_res = try lib.randomEntryJson("group:flora", 42);
    defer gpa.free(g_res);
    const gp = try std.json.parseFromSlice(RandomRow, gpa, g_res, .{});
    defer gp.deinit();
    try std.testing.expectEqualStrings("beta", gp.value.dict_id);
}
