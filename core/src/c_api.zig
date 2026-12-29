const std = @import("std");
const td = @import("thedict");

const c_allocator = std.heap.c_allocator;

pub const TheDictLibrary = td.Library;

fn dupCString(s: []const u8) ?[*:0]u8 {
    const buf = c_allocator.allocSentinel(u8, s.len, 0) catch return null;
    @memcpy(buf[0..s.len], s);
    return buf.ptr;
}

fn setErr(err_out: ?*?[*:0]u8, err: anyerror) void {
    if (err_out) |out| {
        out.* = dupCString(@errorName(err));
    }
}

fn optSpan(ptr: ?[*:0]const u8) ?[]const u8 {
    const p = ptr orelse return null;
    const s = std.mem.span(p);
    return if (s.len == 0) null else s;
}

export fn thedict_open(data_dir: ?[*:0]const u8, err_out: ?*?[*:0]u8) ?*TheDictLibrary {
    if (err_out) |o| o.* = null;
    const dir = optSpan(data_dir) orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    return td.Library.open(c_allocator, dir) catch |err| {
        setErr(err_out, err);
        return null;
    };
}

export fn thedict_close(lib: ?*TheDictLibrary) void {
    const l = lib orelse return;
    l.close();
}

export fn thedict_free_string(str: ?[*:0]u8) void {
    const s = str orelse return;
    const slice = std.mem.span(s);
    c_allocator.free(slice.ptr[0 .. slice.len + 1]);
}

export fn thedict_free_bytes(data: ?[*]u8, len: usize) void {
    const p = data orelse return;
    c_allocator.free(p[0..len]);
}

export fn thedict_import_mdict(
    lib: ?*TheDictLibrary,
    mdx_path: ?[*:0]const u8,
    mdd_path: ?[*:0]const u8,
    css_path: ?[*:0]const u8,
    err_out: ?*?[*:0]u8,
) ?[*:0]u8 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const mdx = optSpan(mdx_path) orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const json = l.importMdictJson(mdx, optSpan(mdd_path), optSpan(css_path)) catch |err| {
        setErr(err_out, err);
        return null;
    };
    defer c_allocator.free(json);
    return dupCString(json);
}

export fn thedict_import_slob(
    lib: ?*TheDictLibrary,
    slob_path: ?[*:0]const u8,
    err_out: ?*?[*:0]u8,
) ?[*:0]u8 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const path = optSpan(slob_path) orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const json = l.importSlobJson(path) catch |err| {
        setErr(err_out, err);
        return null;
    };
    defer c_allocator.free(json);
    return dupCString(json);
}

export fn thedict_import_stardict(
    lib: ?*TheDictLibrary,
    ifo_path: ?[*:0]const u8,
    err_out: ?*?[*:0]u8,
) ?[*:0]u8 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const path = optSpan(ifo_path) orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const json = l.importStardictJson(path) catch |err| {
        setErr(err_out, err);
        return null;
    };
    defer c_allocator.free(json);
    return dupCString(json);
}

export fn thedict_import_dsl(
    lib: ?*TheDictLibrary,
    dsl_path: ?[*:0]const u8,
    err_out: ?*?[*:0]u8,
) ?[*:0]u8 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const path = optSpan(dsl_path) orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const json = l.importDslJson(path) catch |err| {
        setErr(err_out, err);
        return null;
    };
    defer c_allocator.free(json);
    return dupCString(json);
}

export fn thedict_attach_dict(
    lib: ?*TheDictLibrary,
    thedict_path: ?[*:0]const u8,
    err_out: ?*?[*:0]u8,
) ?[*:0]u8 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const path = optSpan(thedict_path) orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const json = l.attachDictJson(path) catch |err| {
        setErr(err_out, err);
        return null;
    };
    defer c_allocator.free(json);
    return dupCString(json);
}

export fn thedict_list_dictionaries(lib: ?*TheDictLibrary, err_out: ?*?[*:0]u8) ?[*:0]u8 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const json = l.listDictionariesJson() catch |err| {
        setErr(err_out, err);
        return null;
    };
    defer c_allocator.free(json);
    return dupCString(json);
}

export fn thedict_set_dictionary_enabled(
    lib: ?*TheDictLibrary,
    dict_id: ?[*:0]const u8,
    enabled: i32,
    err_out: ?*?[*:0]u8,
) i32 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return -1;
    };
    const id = optSpan(dict_id) orelse {
        setErr(err_out, error.InvalidArgument);
        return -1;
    };
    l.setDictionaryEnabled(id, enabled != 0) catch |err| {
        setErr(err_out, err);
        return -1;
    };
    return 0;
}

export fn thedict_set_dictionary_css_mode(
    lib: ?*TheDictLibrary,
    dict_id: ?[*:0]const u8,
    css_mode: i32,
    err_out: ?*?[*:0]u8,
) i32 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return -1;
    };
    const id = optSpan(dict_id) orelse {
        setErr(err_out, error.InvalidArgument);
        return -1;
    };
    l.setDictionaryCssMode(id, td.CssMode.fromInt(css_mode)) catch |err| {
        setErr(err_out, err);
        return -1;
    };
    return 0;
}

export fn thedict_set_dictionary_order(
    lib: ?*TheDictLibrary,
    dict_ids: ?[*]const [*:0]const u8,
    count: usize,
    err_out: ?*?[*:0]u8,
) i32 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return -1;
    };
    if (count == 0) return 0;
    const raw_ids = dict_ids orelse {
        setErr(err_out, error.InvalidArgument);
        return -1;
    };
    const slices = c_allocator.alloc([]const u8, count) catch |err| {
        setErr(err_out, err);
        return -1;
    };
    defer c_allocator.free(slices);
    for (0..count) |i| {
        slices[i] = std.mem.span(raw_ids[i]);
    }
    l.setDictionaryOrder(slices) catch |err| {
        setErr(err_out, err);
        return -1;
    };
    return 0;
}

export fn thedict_remove_dictionary(
    lib: ?*TheDictLibrary,
    dict_id: ?[*:0]const u8,
    delete_file: i32,
    err_out: ?*?[*:0]u8,
) i32 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return -1;
    };
    const id = optSpan(dict_id) orelse {
        setErr(err_out, error.InvalidArgument);
        return -1;
    };
    l.removeDictionary(id, delete_file != 0) catch |err| {
        setErr(err_out, err);
        return -1;
    };
    return 0;
}

export fn thedict_search(
    lib: ?*TheDictLibrary,
    query: ?[*:0]const u8,
    dict_id_filter: ?[*:0]const u8,
    limit: u32,
    err_out: ?*?[*:0]u8,
) ?[*:0]u8 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const q = optSpan(query) orelse "";
    const json = l.searchJson(q, optSpan(dict_id_filter), limit) catch |err| {
        setErr(err_out, err);
        return null;
    };
    defer c_allocator.free(json);
    return dupCString(json);
}

export fn thedict_lookup_html(
    lib: ?*TheDictLibrary,
    query: ?[*:0]const u8,
    dict_id_filter: ?[*:0]const u8,
    theme: i32,
    font_scale: f32,
    err_out: ?*?[*:0]u8,
) ?[*:0]u8 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const q = optSpan(query) orelse "";
    const json = l.lookupHtmlJson(q, optSpan(dict_id_filter), td.Theme.fromInt(theme), font_scale) catch |err| {
        setErr(err_out, err);
        return null;
    };
    defer c_allocator.free(json);
    return dupCString(json);
}

export fn thedict_render_article_html(
    lib: ?*TheDictLibrary,
    dict_id: ?[*:0]const u8,
    article_id: i64,
    headword: ?[*:0]const u8,
    theme: i32,
    font_scale: f32,
    err_out: ?*?[*:0]u8,
) ?[*:0]u8 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const id = optSpan(dict_id) orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const hw = optSpan(headword) orelse "";
    const json = l.renderArticleHtmlJson(id, article_id, hw, td.Theme.fromInt(theme), font_scale) catch |err| {
        setErr(err_out, err);
        return null;
    };
    defer c_allocator.free(json);
    return dupCString(json);
}

export fn thedict_get_resource(
    lib: ?*TheDictLibrary,
    dict_id: ?[*:0]const u8,
    resource_path: ?[*:0]const u8,
    data_out: ?*?[*]u8,
    len_out: ?*usize,
    mime_out: ?*?[*:0]u8,
    err_out: ?*?[*:0]u8,
) i32 {
    if (err_out) |o| o.* = null;
    if (data_out) |o| o.* = null;
    if (len_out) |o| o.* = 0;
    if (mime_out) |o| o.* = null;

    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return -1;
    };
    const id = optSpan(dict_id) orelse {
        setErr(err_out, error.InvalidArgument);
        return -1;
    };
    const path = optSpan(resource_path) orelse {
        setErr(err_out, error.InvalidArgument);
        return -1;
    };

    var res = (l.getResource(id, path) catch |err| {
        setErr(err_out, err);
        return -1;
    }) orelse return 1;
    defer res.deinit(c_allocator);

    const bytes = c_allocator.dupe(u8, res.data) catch |err| {
        setErr(err_out, err);
        return -1;
    };
    if (data_out) |o| o.* = bytes.ptr else c_allocator.free(bytes);
    if (len_out) |o| o.* = res.data.len;
    if (mime_out) |o| o.* = dupCString(res.mime);
    return 0;
}

export fn thedict_add_history(
    lib: ?*TheDictLibrary,
    word: ?[*:0]const u8,
    dict_id: ?[*:0]const u8,
    err_out: ?*?[*:0]u8,
) i32 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return -1;
    };
    const w = optSpan(word) orelse "";
    const d = optSpan(dict_id) orelse "";
    l.addHistory(w, d) catch |err| {
        setErr(err_out, err);
        return -1;
    };
    return 0;
}

export fn thedict_list_history(
    lib: ?*TheDictLibrary,
    limit: u32,
    err_out: ?*?[*:0]u8,
) ?[*:0]u8 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const json = l.listHistoryJson(limit) catch |err| {
        setErr(err_out, err);
        return null;
    };
    defer c_allocator.free(json);
    return dupCString(json);
}

export fn thedict_clear_history(lib: ?*TheDictLibrary, err_out: ?*?[*:0]u8) i32 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return -1;
    };
    l.clearHistory() catch |err| {
        setErr(err_out, err);
        return -1;
    };
    return 0;
}

export fn thedict_toggle_bookmark(
    lib: ?*TheDictLibrary,
    word: ?[*:0]const u8,
    dict_id: ?[*:0]const u8,
    snippet: ?[*:0]const u8,
    err_out: ?*?[*:0]u8,
) i32 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return -1;
    };
    const w = optSpan(word) orelse "";
    const d = optSpan(dict_id) orelse "";
    const s = optSpan(snippet) orelse "";
    const added = l.toggleBookmark(w, d, s) catch |err| {
        setErr(err_out, err);
        return -1;
    };
    return if (added) 1 else 0;
}

export fn thedict_list_bookmarks(
    lib: ?*TheDictLibrary,
    limit: u32,
    err_out: ?*?[*:0]u8,
) ?[*:0]u8 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const json = l.listBookmarksJson(limit) catch |err| {
        setErr(err_out, err);
        return null;
    };
    defer c_allocator.free(json);
    return dupCString(json);
}

test "C ABI lifecycle, history, and bookmarks" {
    const tmp_dir = "/tmp/thedict_c_abi_test";
    defer {
        td.fs_util.removeFile(c_allocator, tmp_dir ++ "/library.db");
        td.fs_util.removeFile(c_allocator, tmp_dir ++ "/library.db-wal");
        td.fs_util.removeFile(c_allocator, tmp_dir ++ "/library.db-shm");
    }

    var err: ?[*:0]u8 = null;
    const lib = thedict_open(tmp_dir, &err);
    try std.testing.expect(err == null);
    try std.testing.expect(lib != null);
    defer thedict_close(lib);

    try std.testing.expectEqual(@as(i32, 0), thedict_add_history(lib, "Abaft", "w1913", &err));
    const hist = thedict_list_history(lib, 10, &err);
    try std.testing.expect(hist != null);
    defer thedict_free_string(hist);
    try std.testing.expect(std.mem.indexOf(u8, std.mem.span(hist.?), "Abaft") != null);

    try std.testing.expectEqual(@as(i32, 1), thedict_toggle_bookmark(lib, "Abaft", "w1913", "Toward the stern", &err));
    try std.testing.expectEqual(@as(i32, 0), thedict_toggle_bookmark(lib, "Abaft", "w1913", "Toward the stern", &err));
}

test "C ABI thedict_import_stardict" {
    const base_dir = "/tmp/thedict_c_abi_stardict_test";
    const ifo_path = base_dir ++ "/sample.ifo";
    const idx_path = base_dir ++ "/sample.idx";
    const dict_path = base_dir ++ "/sample.dict";
    defer {
        td.fs_util.removeFile(c_allocator, ifo_path);
        td.fs_util.removeFile(c_allocator, idx_path);
        td.fs_util.removeFile(c_allocator, dict_path);
        td.fs_util.removeFile(c_allocator, base_dir ++ "/dicts/sample.thedict");
        td.fs_util.removeFile(c_allocator, base_dir ++ "/library.db");
        td.fs_util.removeFile(c_allocator, base_dir ++ "/library.db-wal");
        td.fs_util.removeFile(c_allocator, base_dir ++ "/library.db-shm");
        td.fs_util.removeDir(c_allocator, base_dir ++ "/dicts");
        td.fs_util.removeDir(c_allocator, base_dir);
    }

    try td.fs_util.mkdirAll(c_allocator, base_dir);
    const body = "Toward the stern.";
    try td.fs_util.writeFile(c_allocator, dict_path, body);

    var idx_buf: [6 + 4 + 4]u8 = undefined;
    @memcpy(idx_buf[0..5], "Abaft");
    idx_buf[5] = 0;
    std.mem.writeInt(u32, idx_buf[6..10], 0, .big);
    std.mem.writeInt(u32, idx_buf[10..14], @intCast(body.len), .big);
    try td.fs_util.writeFile(c_allocator, idx_path, &idx_buf);

    try td.fs_util.writeFile(
        c_allocator,
        ifo_path,
        "StarDict's dict ifo file\nversion=2.4.2\nwordcount=1\nidxfilesize=14\nbookname=C ABI StarDict\nsametypesequence=m\n",
    );

    var err: ?[*:0]u8 = null;
    const lib = thedict_open(base_dir, &err);
    try std.testing.expect(err == null and lib != null);
    defer thedict_close(lib);

    const imp = thedict_import_stardict(lib, ifo_path, &err);
    try std.testing.expect(err == null and imp != null);
    defer thedict_free_string(imp);
    try std.testing.expect(std.mem.indexOf(u8, std.mem.span(imp.?), "C ABI StarDict") != null);

    // Wildcard search via C ABI
    const wild = thedict_search(lib, "ab?ft", null, 10, &err);
    try std.testing.expect(err == null and wild != null);
    defer thedict_free_string(wild);
    try std.testing.expect(std.mem.indexOf(u8, std.mem.span(wild.?), "Abaft") != null);

    const empty_wild = thedict_search(lib, "***", null, 10, &err);
    try std.testing.expect(err == null and empty_wild != null);
    defer thedict_free_string(empty_wild);
    try std.testing.expectEqualStrings("[]", std.mem.span(empty_wild.?));

    // Lookup HTML via C ABI includes sections metadata and anchor ID
    const lookup = thedict_lookup_html(lib, "Abaft", null, 0, 1.0, &err);
    try std.testing.expect(err == null and lookup != null);
    defer thedict_free_string(lookup);
    const lookup_str = std.mem.span(lookup.?);
    try std.testing.expect(std.mem.indexOf(u8, lookup_str, "\"sections\":[{") != null);
    try std.testing.expect(std.mem.indexOf(u8, lookup_str, "\"anchor_id\":\"td-dict-sample\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, lookup_str, "id=\\\"td-dict-sample\\\"") != null);
}

test "C ABI thedict_import_dsl" {
    const base_dir = "/tmp/thedict_c_abi_dsl_test";
    const dsl_path = base_dir ++ "/sample.dsl";
    defer {
        td.fs_util.removeFile(c_allocator, dsl_path);
        td.fs_util.removeFile(c_allocator, base_dir ++ "/dicts/sample.thedict");
        td.fs_util.removeFile(c_allocator, base_dir ++ "/library.db");
        td.fs_util.removeFile(c_allocator, base_dir ++ "/library.db-wal");
        td.fs_util.removeFile(c_allocator, base_dir ++ "/library.db-shm");
        td.fs_util.removeDir(c_allocator, base_dir ++ "/dicts");
        td.fs_util.removeDir(c_allocator, base_dir);
    }

    try td.fs_util.mkdirAll(c_allocator, base_dir);
    try td.fs_util.writeFile(
        c_allocator,
        dsl_path,
        "#NAME \"C ABI Lingvo DSL\"\n#INDEX_LANGUAGE \"English\"\n#CONTENTS_LANGUAGE \"Ukrainian\"\n\nhello\n\t[m1][trn]привіт[/trn][/m]\n",
    );

    var err: ?[*:0]u8 = null;
    const lib = thedict_open(base_dir, &err);
    try std.testing.expect(err == null and lib != null);
    defer thedict_close(lib);

    const imp = thedict_import_dsl(lib, dsl_path, &err);
    try std.testing.expect(err == null and imp != null);
    defer thedict_free_string(imp);
    try std.testing.expect(std.mem.indexOf(u8, std.mem.span(imp.?), "C ABI Lingvo DSL") != null);
    try std.testing.expect(std.mem.indexOf(u8, std.mem.span(imp.?), "\"source_format\":\"dsl\"") != null);
}
