const std = @import("std");
const Allocator = std.mem.Allocator;
const sqlite = @import("sqlite.zig");
const text = @import("text.zig");
const fs_util = @import("fs_util.zig");

pub const SCHEMA_VERSION = "1";
pub const MAX_LEMMA_CANDIDATES: usize = 6;
pub const MAX_TSV_BYTES: usize = 256 * 1024 * 1024;

pub const LemmaPackMeta = struct {
    id: []u8,
    lang: []u8,
    title: []u8,
    source: []u8,
    form_count: i64,

    pub fn deinit(self: *LemmaPackMeta, allocator: Allocator) void {
        allocator.free(self.id);
        allocator.free(self.lang);
        allocator.free(self.title);
        allocator.free(self.source);
        self.* = undefined;
    }
};

/// Streaming writer for creating a compact `.lemma` SQLite morphology pack (`WITHOUT ROWID`).
pub const Writer = struct {
    allocator: Allocator,
    db: sqlite.Db,
    insert_stmt: sqlite.Stmt,
    form_count: i64 = 0,
    in_tx: bool = false,

    pub fn create(allocator: Allocator, path: []const u8) !Writer {
        var db = try sqlite.Db.openReadWrite(allocator, path);
        errdefer db.close();

        try db.exec(
            \\PRAGMA page_size = 4096;
            \\PRAGMA journal_mode = OFF;
            \\PRAGMA synchronous = OFF;
            \\PRAGMA temp_store = MEMORY;
            \\PRAGMA cache_size = -16000;
            \\CREATE TABLE meta (
            \\    key   TEXT PRIMARY KEY,
            \\    value TEXT NOT NULL
            \\);
            \\CREATE TABLE lemmas (
            \\    form  TEXT NOT NULL,
            \\    lemma TEXT NOT NULL,
            \\    rank  INTEGER NOT NULL DEFAULT 0,
            \\    PRIMARY KEY (form, lemma)
            \\) WITHOUT ROWID;
            \\BEGIN TRANSACTION;
        );

        var ins = try db.prepare(
            "INSERT OR REPLACE INTO lemmas (form, lemma, rank) VALUES (?1, ?2, ?3);",
        );
        errdefer ins.deinit();

        return .{
            .allocator = allocator,
            .db = db,
            .insert_stmt = ins,
            .in_tx = true,
        };
    }

    pub fn deinit(self: *Writer) void {
        self.insert_stmt.deinit();
        if (self.in_tx) {
            self.db.exec("ROLLBACK;") catch {};
        }
        self.db.close();
        self.* = undefined;
    }

    pub fn addPair(self: *Writer, raw_form: []const u8, raw_lemma: []const u8, rank: i32) !void {
        const norm_form = try text.normalizeKey(self.allocator, raw_form);
        defer self.allocator.free(norm_form);
        if (norm_form.len == 0) return;

        const norm_lemma = try text.normalizeKey(self.allocator, raw_lemma);
        defer self.allocator.free(norm_lemma);
        if (norm_lemma.len == 0) return;

        if (std.mem.eql(u8, norm_form, norm_lemma)) return;

        self.insert_stmt.reset();
        try self.insert_stmt.bindText(1, norm_form);
        try self.insert_stmt.bindText(2, norm_lemma);
        try self.insert_stmt.bindInt(3, rank);
        try self.insert_stmt.execStep();
        self.form_count += 1;
    }

    pub fn setMeta(self: *Writer, key: []const u8, value: []const u8) !void {
        var stmt = try self.db.prepare("INSERT OR REPLACE INTO meta (key, value) VALUES (?1, ?2);");
        defer stmt.deinit();
        try stmt.bindText(1, key);
        try stmt.bindText(2, value);
        try stmt.execStep();
    }

    pub fn finish(
        self: *Writer,
        id: []const u8,
        lang: []const u8,
        title: []const u8,
        source: []const u8,
    ) !void {
        try self.setMeta("schema_version", SCHEMA_VERSION);
        try self.setMeta("id", id);
        try self.setMeta("lang", lang);
        try self.setMeta("title", title);
        try self.setMeta("source", source);

        var num_buf: [32]u8 = undefined;
        const count_str = std.fmt.bufPrint(&num_buf, "{d}", .{self.form_count}) catch "0";
        try self.setMeta("form_count", count_str);

        try self.db.exec(
            \\COMMIT;
            \\ANALYZE;
            \\PRAGMA journal_mode = DELETE;
        );
        self.in_tx = false;
    }
};

/// Read-only handle to an opened `.lemma` SQLite morphology pack.
pub const Reader = struct {
    allocator: Allocator,
    db: sqlite.Db,

    pub fn open(allocator: Allocator, path: []const u8) !Reader {
        var db = try sqlite.Db.openReadOnly(allocator, path);
        errdefer db.close();
        try db.exec(
            \\PRAGMA query_only = ON;
            \\PRAGMA cache_size = -2000;
        );
        return .{ .allocator = allocator, .db = db };
    }

    pub fn close(self: *Reader) void {
        self.db.close();
        self.* = undefined;
    }

    pub fn readMeta(self: *Reader) !LemmaPackMeta {
        var id: []u8 = try self.allocator.dupe(u8, "");
        errdefer self.allocator.free(id);
        var lang: []u8 = try self.allocator.dupe(u8, "");
        errdefer self.allocator.free(lang);
        var title: []u8 = try self.allocator.dupe(u8, "Lemma Pack");
        errdefer self.allocator.free(title);
        var source: []u8 = try self.allocator.dupe(u8, "tsv");
        errdefer self.allocator.free(source);
        var form_count: i64 = 0;

        var stmt = try self.db.prepare("SELECT key, value FROM meta;");
        defer stmt.deinit();
        while (try stmt.step()) {
            const k = stmt.columnText(0);
            const v = stmt.columnText(1);
            if (std.mem.eql(u8, k, "id")) {
                const next = try self.allocator.dupe(u8, v);
                self.allocator.free(id);
                id = next;
            } else if (std.mem.eql(u8, k, "lang")) {
                const next = try self.allocator.dupe(u8, v);
                self.allocator.free(lang);
                lang = next;
            } else if (std.mem.eql(u8, k, "title")) {
                const next = try self.allocator.dupe(u8, v);
                self.allocator.free(title);
                title = next;
            } else if (std.mem.eql(u8, k, "source")) {
                const next = try self.allocator.dupe(u8, v);
                self.allocator.free(source);
                source = next;
            } else if (std.mem.eql(u8, k, "form_count")) {
                form_count = std.fmt.parseInt(i64, v, 10) catch 0;
            }
        }

        return .{
            .id = id,
            .lang = lang,
            .title = title,
            .source = source,
            .form_count = form_count,
        };
    }

    /// Append unique normalized candidate lemmas for `norm_form` into `out_list` (up to `max_results` total).
    pub fn lookupLemmas(
        self: *Reader,
        allocator: Allocator,
        norm_form: []const u8,
        out_list: *std.ArrayList([]u8),
        max_results: usize,
    ) !void {
        if (norm_form.len == 0 or out_list.items.len >= max_results) return;

        var stmt = try self.db.prepare(
            \\SELECT lemma FROM lemmas
            \\WHERE form = ?1
            \\ORDER BY rank ASC, lemma ASC
            \\LIMIT ?2;
        );
        defer stmt.deinit();
        try stmt.bindText(1, norm_form);
        try stmt.bindInt(2, @intCast(max_results));

        while (try stmt.step()) {
            if (out_list.items.len >= max_results) break;
            const lem = stmt.columnText(0);
            try appendUniqueCandidate(allocator, out_list, norm_form, lem, max_results);
        }
    }
};

/// Import a UTF-8 TSV file (`form\tlemma[\trank]`) into a `.lemma` SQLite pack.
/// Blank lines and lines starting with `#` are skipped.
pub fn importTsvToLemmaDb(
    allocator: Allocator,
    tsv_path: []const u8,
    pack_id: []const u8,
    lang: []const u8,
    title: []const u8,
    out_path: []const u8,
) !void {
    const raw = try fs_util.readFileAlloc(allocator, tsv_path, MAX_TSV_BYTES);
    defer allocator.free(raw);

    // Strip optional UTF-8 BOM
    const data = if (raw.len >= 3 and raw[0] == 0xEF and raw[1] == 0xBB and raw[2] == 0xBF)
        raw[3..]
    else
        raw;

    var writer = try Writer.create(allocator, out_path);
    defer writer.deinit();

    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |line_raw| {
        const line = std.mem.trim(u8, line_raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;

        const tab1 = std.mem.indexOfScalar(u8, line, '\t') orelse continue;
        const form = std.mem.trim(u8, line[0..tab1], " \t");
        const rest = line[tab1 + 1 ..];

        var lemma: []const u8 = undefined;
        var rank: i32 = 0;
        if (std.mem.indexOfScalar(u8, rest, '\t')) |tab2| {
            lemma = std.mem.trim(u8, rest[0..tab2], " \t");
            const rank_str = std.mem.trim(u8, rest[tab2 + 1 ..], " \t");
            rank = std.fmt.parseInt(i32, rank_str, 10) catch 0;
        } else {
            lemma = std.mem.trim(u8, rest, " \t");
        }

        if (form.len == 0 or lemma.len == 0) continue;
        try writer.addPair(form, lemma, rank);
    }

    const eff_title = if (title.len > 0) title else fs_util.fileStem(tsv_path);
    try writer.finish(pack_id, lang, eff_title, "tsv");
}

pub fn appendUniqueCandidate(
    allocator: Allocator,
    out_list: *std.ArrayList([]u8),
    norm_form: []const u8,
    candidate: []const u8,
    max_results: usize,
) !void {
    if (out_list.items.len >= max_results) return;
    if (candidate.len == 0 or std.mem.eql(u8, candidate, norm_form)) return;
    for (out_list.items) |existing| {
        if (std.mem.eql(u8, existing, candidate)) return;
    }
    try out_list.append(allocator, try allocator.dupe(u8, candidate));
}

fn isAsciiAlpha(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| {
        if (c < 'a' or c > 'z') return false;
    }
    return true;
}

fn isDoubleConsonantEnd(stem: []const u8) bool {
    if (stem.len < 3) return false;
    const c1 = stem[stem.len - 1];
    const c2 = stem[stem.len - 2];
    if (c1 != c2) return false;
    return switch (c1) {
        'b', 'd', 'f', 'g', 'l', 'm', 'n', 'p', 'r', 's', 't', 'z' => true,
        else => false,
    };
}

const IrregularPair = struct {
    form: []const u8,
    lemma: []const u8,
};

/// Compact built-in English irregular morphology table (verbs, nouns, adjectives/adverbs).
/// Verified against dictionary headwords at query time.
const EN_IRREGULARS = [_]IrregularPair{
    // be / have / do / modals
    .{ .form = "am", .lemma = "be" },
    .{ .form = "are", .lemma = "be" },
    .{ .form = "is", .lemma = "be" },
    .{ .form = "was", .lemma = "be" },
    .{ .form = "were", .lemma = "be" },
    .{ .form = "been", .lemma = "be" },
    .{ .form = "being", .lemma = "be" },
    .{ .form = "has", .lemma = "have" },
    .{ .form = "had", .lemma = "have" },
    .{ .form = "having", .lemma = "have" },
    .{ .form = "does", .lemma = "do" },
    .{ .form = "did", .lemma = "do" },
    .{ .form = "done", .lemma = "do" },
    .{ .form = "would", .lemma = "will" },
    .{ .form = "could", .lemma = "can" },
    .{ .form = "should", .lemma = "shall" },
    .{ .form = "might", .lemma = "may" },
    // irregular adjectives & adverbs
    .{ .form = "better", .lemma = "good" },
    .{ .form = "better", .lemma = "well" },
    .{ .form = "best", .lemma = "good" },
    .{ .form = "best", .lemma = "well" },
    .{ .form = "worse", .lemma = "bad" },
    .{ .form = "worst", .lemma = "bad" },
    .{ .form = "farther", .lemma = "far" },
    .{ .form = "farthest", .lemma = "far" },
    .{ .form = "further", .lemma = "far" },
    .{ .form = "furthest", .lemma = "far" },
    .{ .form = "less", .lemma = "little" },
    .{ .form = "least", .lemma = "little" },
    .{ .form = "more", .lemma = "much" },
    .{ .form = "more", .lemma = "many" },
    .{ .form = "most", .lemma = "much" },
    .{ .form = "most", .lemma = "many" },
    .{ .form = "elder", .lemma = "old" },
    .{ .form = "eldest", .lemma = "old" },
    // irregular nouns
    .{ .form = "men", .lemma = "man" },
    .{ .form = "women", .lemma = "woman" },
    .{ .form = "children", .lemma = "child" },
    .{ .form = "feet", .lemma = "foot" },
    .{ .form = "teeth", .lemma = "tooth" },
    .{ .form = "geese", .lemma = "goose" },
    .{ .form = "mice", .lemma = "mouse" },
    .{ .form = "lice", .lemma = "louse" },
    .{ .form = "oxen", .lemma = "ox" },
    .{ .form = "people", .lemma = "person" },
    .{ .form = "cacti", .lemma = "cactus" },
    .{ .form = "fungi", .lemma = "fungus" },
    .{ .form = "nuclei", .lemma = "nucleus" },
    .{ .form = "radii", .lemma = "radius" },
    .{ .form = "stimuli", .lemma = "stimulus" },
    .{ .form = "alumni", .lemma = "alumnus" },
    .{ .form = "syllabi", .lemma = "syllabus" },
    .{ .form = "analyses", .lemma = "analysis" },
    .{ .form = "axes", .lemma = "axis" },
    .{ .form = "axes", .lemma = "axe" },
    .{ .form = "bases", .lemma = "basis" },
    .{ .form = "bases", .lemma = "base" },
    .{ .form = "crises", .lemma = "crisis" },
    .{ .form = "diagnoses", .lemma = "diagnosis" },
    .{ .form = "hypotheses", .lemma = "hypothesis" },
    .{ .form = "parentheses", .lemma = "parenthesis" },
    .{ .form = "syntheses", .lemma = "synthesis" },
    .{ .form = "theses", .lemma = "thesis" },
    .{ .form = "criteria", .lemma = "criterion" },
    .{ .form = "phenomena", .lemma = "phenomenon" },
    .{ .form = "data", .lemma = "datum" },
    .{ .form = "media", .lemma = "medium" },
    .{ .form = "bacteria", .lemma = "bacterium" },
    .{ .form = "curricula", .lemma = "curriculum" },
    .{ .form = "memoranda", .lemma = "memorandum" },
    .{ .form = "strata", .lemma = "stratum" },
    .{ .form = "indices", .lemma = "index" },
    .{ .form = "appendices", .lemma = "appendix" },
    .{ .form = "matrices", .lemma = "matrix" },
    .{ .form = "vertices", .lemma = "vertex" },
    .{ .form = "formulae", .lemma = "formula" },
    .{ .form = "antennae", .lemma = "antenna" },
    .{ .form = "larvae", .lemma = "larva" },
    .{ .form = "leaves", .lemma = "leaf" },
    .{ .form = "leaves", .lemma = "leave" },
    .{ .form = "lives", .lemma = "life" },
    .{ .form = "lives", .lemma = "live" },
    .{ .form = "knives", .lemma = "knife" },
    .{ .form = "wives", .lemma = "wife" },
    .{ .form = "wolves", .lemma = "wolf" },
    .{ .form = "thieves", .lemma = "thief" },
    .{ .form = "shelves", .lemma = "shelf" },
    .{ .form = "halves", .lemma = "half" },
    .{ .form = "calves", .lemma = "calf" },
    .{ .form = "loaves", .lemma = "loaf" },
    .{ .form = "elves", .lemma = "elf" },
    .{ .form = "selves", .lemma = "self" },
    // irregular verbs
    .{ .form = "arose", .lemma = "arise" },
    .{ .form = "arisen", .lemma = "arise" },
    .{ .form = "awoke", .lemma = "awake" },
    .{ .form = "awoken", .lemma = "awake" },
    .{ .form = "bore", .lemma = "bear" },
    .{ .form = "borne", .lemma = "bear" },
    .{ .form = "born", .lemma = "bear" },
    .{ .form = "beaten", .lemma = "beat" },
    .{ .form = "became", .lemma = "become" },
    .{ .form = "began", .lemma = "begin" },
    .{ .form = "begun", .lemma = "begin" },
    .{ .form = "bent", .lemma = "bend" },
    .{ .form = "bound", .lemma = "bind" },
    .{ .form = "bit", .lemma = "bite" },
    .{ .form = "bitten", .lemma = "bite" },
    .{ .form = "bled", .lemma = "bleed" },
    .{ .form = "blew", .lemma = "blow" },
    .{ .form = "blown", .lemma = "blow" },
    .{ .form = "broke", .lemma = "break" },
    .{ .form = "broken", .lemma = "break" },
    .{ .form = "bred", .lemma = "breed" },
    .{ .form = "brought", .lemma = "bring" },
    .{ .form = "built", .lemma = "build" },
    .{ .form = "burnt", .lemma = "burn" },
    .{ .form = "bought", .lemma = "buy" },
    .{ .form = "caught", .lemma = "catch" },
    .{ .form = "chose", .lemma = "choose" },
    .{ .form = "chosen", .lemma = "choose" },
    .{ .form = "clung", .lemma = "cling" },
    .{ .form = "came", .lemma = "come" },
    .{ .form = "crept", .lemma = "creep" },
    .{ .form = "dealt", .lemma = "deal" },
    .{ .form = "dug", .lemma = "dig" },
    .{ .form = "dove", .lemma = "dive" },
    .{ .form = "drew", .lemma = "draw" },
    .{ .form = "drawn", .lemma = "draw" },
    .{ .form = "dreamt", .lemma = "dream" },
    .{ .form = "drank", .lemma = "drink" },
    .{ .form = "drunk", .lemma = "drink" },
    .{ .form = "drove", .lemma = "drive" },
    .{ .form = "driven", .lemma = "drive" },
    .{ .form = "ate", .lemma = "eat" },
    .{ .form = "eaten", .lemma = "eat" },
    .{ .form = "fell", .lemma = "fall" },
    .{ .form = "fallen", .lemma = "fall" },
    .{ .form = "fed", .lemma = "feed" },
    .{ .form = "felt", .lemma = "feel" },
    .{ .form = "fought", .lemma = "fight" },
    .{ .form = "found", .lemma = "find" },
    .{ .form = "fled", .lemma = "flee" },
    .{ .form = "flung", .lemma = "fling" },
    .{ .form = "flew", .lemma = "fly" },
    .{ .form = "flown", .lemma = "fly" },
    .{ .form = "forbade", .lemma = "forbid" },
    .{ .form = "forbidden", .lemma = "forbid" },
    .{ .form = "forgot", .lemma = "forget" },
    .{ .form = "forgotten", .lemma = "forget" },
    .{ .form = "forgave", .lemma = "forgive" },
    .{ .form = "forgiven", .lemma = "forgive" },
    .{ .form = "froze", .lemma = "freeze" },
    .{ .form = "frozen", .lemma = "freeze" },
    .{ .form = "got", .lemma = "get" },
    .{ .form = "gotten", .lemma = "get" },
    .{ .form = "gave", .lemma = "give" },
    .{ .form = "given", .lemma = "give" },
    .{ .form = "went", .lemma = "go" },
    .{ .form = "gone", .lemma = "go" },
    .{ .form = "goes", .lemma = "go" },
    .{ .form = "ground", .lemma = "grind" },
    .{ .form = "grew", .lemma = "grow" },
    .{ .form = "grown", .lemma = "grow" },
    .{ .form = "hung", .lemma = "hang" },
    .{ .form = "heard", .lemma = "hear" },
    .{ .form = "hid", .lemma = "hide" },
    .{ .form = "hidden", .lemma = "hide" },
    .{ .form = "held", .lemma = "hold" },
    .{ .form = "kept", .lemma = "keep" },
    .{ .form = "knelt", .lemma = "kneel" },
    .{ .form = "knew", .lemma = "know" },
    .{ .form = "known", .lemma = "know" },
    .{ .form = "laid", .lemma = "lay" },
    .{ .form = "led", .lemma = "lead" },
    .{ .form = "leapt", .lemma = "leap" },
    .{ .form = "learnt", .lemma = "learn" },
    .{ .form = "left", .lemma = "leave" },
    .{ .form = "lent", .lemma = "lend" },
    .{ .form = "lay", .lemma = "lie" },
    .{ .form = "lain", .lemma = "lie" },
    .{ .form = "lit", .lemma = "light" },
    .{ .form = "lost", .lemma = "lose" },
    .{ .form = "made", .lemma = "make" },
    .{ .form = "meant", .lemma = "mean" },
    .{ .form = "met", .lemma = "meet" },
    .{ .form = "paid", .lemma = "pay" },
    .{ .form = "proven", .lemma = "prove" },
    .{ .form = "rang", .lemma = "ring" },
    .{ .form = "rung", .lemma = "ring" },
    .{ .form = "rode", .lemma = "ride" },
    .{ .form = "ridden", .lemma = "ride" },
    .{ .form = "rose", .lemma = "rise" },
    .{ .form = "risen", .lemma = "rise" },
    .{ .form = "ran", .lemma = "run" },
    .{ .form = "said", .lemma = "say" },
    .{ .form = "saw", .lemma = "see" },
    .{ .form = "seen", .lemma = "see" },
    .{ .form = "sought", .lemma = "seek" },
    .{ .form = "sold", .lemma = "sell" },
    .{ .form = "sent", .lemma = "send" },
    .{ .form = "shook", .lemma = "shake" },
    .{ .form = "shaken", .lemma = "shake" },
    .{ .form = "shone", .lemma = "shine" },
    .{ .form = "shot", .lemma = "shoot" },
    .{ .form = "shown", .lemma = "show" },
    .{ .form = "shrank", .lemma = "shrink" },
    .{ .form = "shrunk", .lemma = "shrink" },
    .{ .form = "sang", .lemma = "sing" },
    .{ .form = "sung", .lemma = "sing" },
    .{ .form = "sank", .lemma = "sink" },
    .{ .form = "sunk", .lemma = "sink" },
    .{ .form = "sat", .lemma = "sit" },
    .{ .form = "slept", .lemma = "sleep" },
    .{ .form = "slid", .lemma = "slide" },
    .{ .form = "slung", .lemma = "sling" },
    .{ .form = "slit", .lemma = "slit" },
    .{ .form = "smelt", .lemma = "smell" },
    .{ .form = "sown", .lemma = "sow" },
    .{ .form = "spoke", .lemma = "speak" },
    .{ .form = "spoken", .lemma = "speak" },
    .{ .form = "sped", .lemma = "speed" },
    .{ .form = "spelt", .lemma = "spell" },
    .{ .form = "spent", .lemma = "spend" },
    .{ .form = "spilt", .lemma = "spill" },
    .{ .form = "spun", .lemma = "spin" },
    .{ .form = "spat", .lemma = "spit" },
    .{ .form = "spoilt", .lemma = "spoil" },
    .{ .form = "sprang", .lemma = "spring" },
    .{ .form = "sprung", .lemma = "spring" },
    .{ .form = "stood", .lemma = "stand" },
    .{ .form = "stole", .lemma = "steal" },
    .{ .form = "stolen", .lemma = "steal" },
    .{ .form = "stuck", .lemma = "stick" },
    .{ .form = "stung", .lemma = "sting" },
    .{ .form = "stank", .lemma = "stink" },
    .{ .form = "stunk", .lemma = "stink" },
    .{ .form = "strode", .lemma = "stride" },
    .{ .form = "stridden", .lemma = "stride" },
    .{ .form = "struck", .lemma = "strike" },
    .{ .form = "strung", .lemma = "string" },
    .{ .form = "strove", .lemma = "strive" },
    .{ .form = "striven", .lemma = "strive" },
    .{ .form = "swore", .lemma = "swear" },
    .{ .form = "sworn", .lemma = "swear" },
    .{ .form = "swept", .lemma = "sweep" },
    .{ .form = "swollen", .lemma = "swell" },
    .{ .form = "swam", .lemma = "swim" },
    .{ .form = "swum", .lemma = "swim" },
    .{ .form = "swung", .lemma = "swing" },
    .{ .form = "took", .lemma = "take" },
    .{ .form = "taken", .lemma = "take" },
    .{ .form = "taught", .lemma = "teach" },
    .{ .form = "tore", .lemma = "tear" },
    .{ .form = "torn", .lemma = "tear" },
    .{ .form = "told", .lemma = "tell" },
    .{ .form = "thought", .lemma = "think" },
    .{ .form = "threw", .lemma = "throw" },
    .{ .form = "thrown", .lemma = "throw" },
    .{ .form = "trod", .lemma = "tread" },
    .{ .form = "trodden", .lemma = "tread" },
    .{ .form = "understood", .lemma = "understand" },
    .{ .form = "undertook", .lemma = "undertake" },
    .{ .form = "undertaken", .lemma = "undertake" },
    .{ .form = "woke", .lemma = "wake" },
    .{ .form = "woken", .lemma = "wake" },
    .{ .form = "wore", .lemma = "wear" },
    .{ .form = "worn", .lemma = "wear" },
    .{ .form = "wove", .lemma = "weave" },
    .{ .form = "woven", .lemma = "weave" },
    .{ .form = "wept", .lemma = "weep" },
    .{ .form = "won", .lemma = "win" },
    .{ .form = "wound", .lemma = "wind" },
    .{ .form = "withdrew", .lemma = "withdraw" },
    .{ .form = "withdrawn", .lemma = "withdraw" },
    .{ .form = "withheld", .lemma = "withhold" },
    .{ .form = "withstood", .lemma = "withstand" },
    .{ .form = "wrung", .lemma = "wring" },
    .{ .form = "wrote", .lemma = "write" },
    .{ .form = "written", .lemma = "write" },
};

/// Generate candidate English lemmas using built-in irregulars and conservative suffix rules.
/// Candidates are intended to be validated against actual dictionary headwords via `lookupExact`.
pub fn resolveEnglishBuiltin(
    allocator: Allocator,
    norm_form: []const u8,
    out_list: *std.ArrayList([]u8),
    max_results: usize,
) !void {
    if (norm_form.len < 2 or out_list.items.len >= max_results) return;
    if (!isAsciiAlpha(norm_form)) return;

    // 1. Irregular table
    for (EN_IRREGULARS) |pair| {
        if (std.mem.eql(u8, pair.form, norm_form)) {
            try appendUniqueCandidate(allocator, out_list, norm_form, pair.lemma, max_results);
        }
    }

    // 2. Conservative regular suffix rules
    var buf: [128]u8 = undefined;
    const n = norm_form.len;
    if (n + 4 > buf.len) return;

    // -ies -> -y (cities -> city, tries -> try)
    if (n > 4 and std.mem.endsWith(u8, norm_form, "ies")) {
        @memcpy(buf[0 .. n - 3], norm_form[0 .. n - 3]);
        buf[n - 3] = 'y';
        try appendUniqueCandidate(allocator, out_list, norm_form, buf[0 .. n - 2], max_results);
    }

    // -ves -> -f / -fe (wolves -> wolf, knives -> knife)
    if (n > 4 and std.mem.endsWith(u8, norm_form, "ves")) {
        @memcpy(buf[0 .. n - 3], norm_form[0 .. n - 3]);
        buf[n - 3] = 'f';
        try appendUniqueCandidate(allocator, out_list, norm_form, buf[0 .. n - 2], max_results);
        buf[n - 2] = 'e';
        try appendUniqueCandidate(allocator, out_list, norm_form, buf[0 .. n - 1], max_results);
    }

    // -es / -s plurals and 3rd-person singular
    if (n > 4 and (std.mem.endsWith(u8, norm_form, "ches") or
        std.mem.endsWith(u8, norm_form, "shes") or
        std.mem.endsWith(u8, norm_form, "sses") or
        std.mem.endsWith(u8, norm_form, "xes") or
        std.mem.endsWith(u8, norm_form, "zes") or
        std.mem.endsWith(u8, norm_form, "oes")))
    {
        try appendUniqueCandidate(allocator, out_list, norm_form, norm_form[0 .. n - 2], max_results);
    }
    if (n > 3 and std.mem.endsWith(u8, norm_form, "s") and
        !std.mem.endsWith(u8, norm_form, "ss") and
        !std.mem.endsWith(u8, norm_form, "us") and
        !std.mem.endsWith(u8, norm_form, "is"))
    {
        try appendUniqueCandidate(allocator, out_list, norm_form, norm_form[0 .. n - 1], max_results);
    }

    // -ing present participles / gerunds
    if (n >= 5 and std.mem.endsWith(u8, norm_form, "ying")) {
        @memcpy(buf[0 .. n - 4], norm_form[0 .. n - 4]);
        buf[n - 4] = 'i';
        buf[n - 3] = 'e';
        try appendUniqueCandidate(allocator, out_list, norm_form, buf[0 .. n - 2], max_results);
    }
    if (n >= 5 and std.mem.endsWith(u8, norm_form, "ing")) {
        const stem = norm_form[0 .. n - 3];
        if (isDoubleConsonantEnd(stem)) {
            try appendUniqueCandidate(allocator, out_list, norm_form, stem[0 .. stem.len - 1], max_results);
        }
        try appendUniqueCandidate(allocator, out_list, norm_form, stem, max_results);
        @memcpy(buf[0..stem.len], stem);
        buf[stem.len] = 'e';
        try appendUniqueCandidate(allocator, out_list, norm_form, buf[0 .. stem.len + 1], max_results);
        if (stem.len >= 3 and std.mem.endsWith(u8, stem, "ck")) {
            try appendUniqueCandidate(allocator, out_list, norm_form, stem[0 .. stem.len - 1], max_results);
        }
    }

    // -ied / -ed past tense and past participle
    if (n >= 5 and std.mem.endsWith(u8, norm_form, "ied")) {
        @memcpy(buf[0 .. n - 3], norm_form[0 .. n - 3]);
        buf[n - 3] = 'y';
        try appendUniqueCandidate(allocator, out_list, norm_form, buf[0 .. n - 2], max_results);
    } else if (n >= 4 and std.mem.endsWith(u8, norm_form, "ed")) {
        const stem = norm_form[0 .. n - 2];
        if (isDoubleConsonantEnd(stem)) {
            try appendUniqueCandidate(allocator, out_list, norm_form, stem[0 .. stem.len - 1], max_results);
        }
        try appendUniqueCandidate(allocator, out_list, norm_form, stem, max_results);
        try appendUniqueCandidate(allocator, out_list, norm_form, norm_form[0 .. n - 1], max_results);
        if (stem.len >= 3 and std.mem.endsWith(u8, stem, "ck")) {
            try appendUniqueCandidate(allocator, out_list, norm_form, stem[0 .. stem.len - 1], max_results);
        }
    }

    // -ier / -er comparatives
    if (n > 4 and std.mem.endsWith(u8, norm_form, "ier")) {
        @memcpy(buf[0 .. n - 3], norm_form[0 .. n - 3]);
        buf[n - 3] = 'y';
        try appendUniqueCandidate(allocator, out_list, norm_form, buf[0 .. n - 2], max_results);
    } else if (n > 4 and std.mem.endsWith(u8, norm_form, "er")) {
        const stem = norm_form[0 .. n - 2];
        if (isDoubleConsonantEnd(stem)) {
            try appendUniqueCandidate(allocator, out_list, norm_form, stem[0 .. stem.len - 1], max_results);
        }
        try appendUniqueCandidate(allocator, out_list, norm_form, stem, max_results);
        try appendUniqueCandidate(allocator, out_list, norm_form, norm_form[0 .. n - 1], max_results);
    }

    // -iest / -est superlatives
    if (n > 5 and std.mem.endsWith(u8, norm_form, "iest")) {
        @memcpy(buf[0 .. n - 4], norm_form[0 .. n - 4]);
        buf[n - 4] = 'y';
        try appendUniqueCandidate(allocator, out_list, norm_form, buf[0 .. n - 3], max_results);
    } else if (n > 5 and std.mem.endsWith(u8, norm_form, "est")) {
        const stem = norm_form[0 .. n - 3];
        if (isDoubleConsonantEnd(stem)) {
            try appendUniqueCandidate(allocator, out_list, norm_form, stem[0 .. stem.len - 1], max_results);
        }
        try appendUniqueCandidate(allocator, out_list, norm_form, stem, max_results);
        @memcpy(buf[0..stem.len], stem);
        buf[stem.len] = 'e';
        try appendUniqueCandidate(allocator, out_list, norm_form, buf[0 .. stem.len + 1], max_results);
    }
}

test "built-in English irregular and regular lemmatization" {
    const gpa = std.testing.allocator;

    const expectContains = struct {
        fn check(alloc: Allocator, word: []const u8, expected: []const u8) !void {
            var list: std.ArrayList([]u8) = .empty;
            defer {
                for (list.items) |s| alloc.free(s);
                list.deinit(alloc);
            }
            try resolveEnglishBuiltin(alloc, word, &list, MAX_LEMMA_CANDIDATES);
            for (list.items) |s| {
                if (std.mem.eql(u8, s, expected)) return;
            }
            return error.ExpectedLemmaNotFound;
        }
    }.check;

    try expectContains(gpa, "went", "go");
    try expectContains(gpa, "better", "good");
    try expectContains(gpa, "mice", "mouse");
    try expectContains(gpa, "saw", "see");
    try expectContains(gpa, "running", "run");
    try expectContains(gpa, "making", "make");
    try expectContains(gpa, "dying", "die");
    try expectContains(gpa, "cities", "city");
    try expectContains(gpa, "knives", "knife");
    try expectContains(gpa, "stopped", "stop");
    try expectContains(gpa, "tried", "try");
    try expectContains(gpa, "bigger", "big");
    try expectContains(gpa, "happiest", "happy");
    try expectContains(gpa, "panicking", "panic");
}

test "TSV import and WITHOUT ROWID .lemma pack lookup with Cyrillic and diacritics" {
    const gpa = std.testing.allocator;
    const base_dir = "/tmp/thedict_morphology_test";
    const tsv_path = base_dir ++ "/sample.tsv";
    const db_path = base_dir ++ "/sample.lemma";
    defer {
        fs_util.removeFile(gpa, tsv_path);
        fs_util.removeFile(gpa, db_path);
        fs_util.removeDir(gpa, base_dir);
    }

    try fs_util.mkdirAll(gpa, base_dir);
    try fs_util.writeFile(
        gpa,
        tsv_path,
        "# Sample multilingual lemma TSV\n" ++
            "пішла\tпіти\t0\n" ++
            "книжки\tкнижка\t0\n" ++
            "м’яса\tм'ясо\t0\n" ++
            "Häuser\tHaus\t0\n" ++
            "saw\tsee\t0\n" ++
            "leaves\tleaf\t0\n" ++
            "leaves\tleave\t1\n",
    );

    try importTsvToLemmaDb(gpa, tsv_path, "sample", "uk", "Sample Lemmas", db_path);

    var reader = try Reader.open(gpa, db_path);
    defer reader.close();

    var meta = try reader.readMeta();
    defer meta.deinit(gpa);
    try std.testing.expectEqualStrings("sample", meta.id);
    try std.testing.expectEqualStrings("uk", meta.lang);
    try std.testing.expectEqualStrings("Sample Lemmas", meta.title);
    try std.testing.expectEqual(@as(i64, 7), meta.form_count);

    // Ukrainian apostrophe normalization
    {
        const norm = try text.normalizeKey(gpa, "мʼяса");
        defer gpa.free(norm);
        var out: std.ArrayList([]u8) = .empty;
        defer {
            for (out.items) |s| gpa.free(s);
            out.deinit(gpa);
        }
        try reader.lookupLemmas(gpa, norm, &out, 6);
        try std.testing.expectEqual(@as(usize, 1), out.items.len);
        try std.testing.expectEqualStrings("м'ясо", out.items[0]);
    }

    // German diacritic folding
    {
        const norm = try text.normalizeKey(gpa, "Häuser");
        defer gpa.free(norm);
        var out: std.ArrayList([]u8) = .empty;
        defer {
            for (out.items) |s| gpa.free(s);
            out.deinit(gpa);
        }
        try reader.lookupLemmas(gpa, norm, &out, 6);
        try std.testing.expectEqual(@as(usize, 1), out.items.len);
        try std.testing.expectEqualStrings("haus", out.items[0]);
    }

    // Multi-lemma rank ordering
    {
        var out: std.ArrayList([]u8) = .empty;
        defer {
            for (out.items) |s| gpa.free(s);
            out.deinit(gpa);
        }
        try reader.lookupLemmas(gpa, "leaves", &out, 6);
        try std.testing.expectEqual(@as(usize, 2), out.items.len);
        try std.testing.expectEqualStrings("leaf", out.items[0]);
        try std.testing.expectEqualStrings("leave", out.items[1]);
    }
}
