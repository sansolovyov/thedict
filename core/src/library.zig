const std = @import("std");
const Allocator = std.mem.Allocator;
const sqlite = @import("sqlite.zig");
const dict_db = @import("dict_db.zig");
const morphology = @import("morphology.zig");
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
        self.* = undefined;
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
            \\    sort_order    INTEGER NOT NULL DEFAULT 0
            \\);
            \\CREATE TABLE IF NOT EXISTS group_dictionaries (
            \\    group_id      TEXT NOT NULL REFERENCES groups(id) ON DELETE CASCADE,
            \\    dict_id       TEXT NOT NULL REFERENCES dictionaries(id) ON DELETE CASCADE,
            \\    sort_order    INTEGER NOT NULL DEFAULT 0,
            \\    PRIMARY KEY (group_id, dict_id)
            \\);
            \\CREATE INDEX IF NOT EXISTS idx_group_dicts_order ON group_dictionaries(group_id, sort_order ASC);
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
            rec.has_body_fts = if (reader) |r| r.has_body_fts else false;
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
            "SELECT id, name, icon, sort_order FROM groups ORDER BY sort_order ASC, rowid ASC;",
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

        try self.db.exec("BEGIN TRANSACTION;");
        errdefer self.db.exec("ROLLBACK;") catch {};

        if (exists) {
            var upd = try self.db.prepare("UPDATE groups SET name = ?1, icon = ?2 WHERE id = ?3;");
            defer upd.deinit();
            try upd.bindText(1, trimmed_name);
            try upd.bindText(2, icon);
            try upd.bindText(3, group_id);
            try upd.execStep();
        } else {
            var ins = try self.db.prepare(
                "INSERT INTO groups (id, name, icon, sort_order) VALUES (?1, ?2, ?3, ?4);",
            );
            defer ins.deinit();
            try ins.bindText(1, group_id);
            try ins.bindText(2, trimmed_name);
            try ins.bindText(3, icon);
            try ins.bindInt(4, self.nextGroupSortOrder());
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
        var stmt = try self.db.prepare("DELETE FROM groups WHERE id = ?1;");
        defer stmt.deinit();
        try stmt.bindText(1, group_id);
        try stmt.execStep();
        try self.reloadGroups();
    }

    pub fn setGroupOrder(self: *Library, ids: []const []const u8) !void {
        try self.db.exec("BEGIN TRANSACTION;");
        errdefer self.db.exec("ROLLBACK;") catch {};

        var stmt = try self.db.prepare("UPDATE groups SET sort_order = ?1 WHERE id = ?2;");
        defer stmt.deinit();
        for (ids, 0..) |id, idx| {
            stmt.reset();
            try stmt.bindInt(1, @intCast(idx));
            try stmt.bindText(2, id);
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

                const css = try reader.getAllCss();
                defer self.allocator.free(css);

                for (hits) |h| {
                    var art = (try reader.getArticle(h.article_id)) orelse continue;
                    errdefer art.deinit(self.allocator);

                    const bookmarked = try self.isBookmarked(h.norm_key, d.record.id);
                    try loaded.append(self.allocator, .{
                        .dict_id = d.record.id,
                        .dict_title = d.record.title,
                        .dict_short_title = if (d.record.short_title.len > 0) d.record.short_title else d.record.title,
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

                        const css = try reader.getAllCss();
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

            const css = try reader.getAllCss();
            const norm = try text.normalizeKey(self.allocator, headword);
            defer self.allocator.free(norm);
            const bookmarked = try self.isBookmarked(norm, dict_id);

            try loaded.append(self.allocator, .{
                .dict_id = d.record.id,
                .dict_title = d.record.title,
                .dict_short_title = if (d.record.short_title.len > 0) d.record.short_title else d.record.title,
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
            try w.print(",\"entry_count\":{d}}}", .{entry_count});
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
