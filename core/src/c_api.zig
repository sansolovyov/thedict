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

export fn thedict_import_lemmas_tsv(
    lib: ?*TheDictLibrary,
    tsv_path: ?[*:0]const u8,
    lang: ?[*:0]const u8,
    title: ?[*:0]const u8,
    err_out: ?*?[*:0]u8,
) ?[*:0]u8 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const path = optSpan(tsv_path) orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const json = l.importLemmasTsvJson(path, optSpan(lang) orelse "", optSpan(title) orelse "") catch |err| {
        setErr(err_out, err);
        return null;
    };
    defer c_allocator.free(json);
    return dupCString(json);
}

export fn thedict_attach_lemma_pack(
    lib: ?*TheDictLibrary,
    lemma_db_path: ?[*:0]const u8,
    err_out: ?*?[*:0]u8,
) ?[*:0]u8 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const path = optSpan(lemma_db_path) orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const json = l.attachLemmaPackJson(path) catch |err| {
        setErr(err_out, err);
        return null;
    };
    defer c_allocator.free(json);
    return dupCString(json);
}

export fn thedict_list_lemma_packs(lib: ?*TheDictLibrary, err_out: ?*?[*:0]u8) ?[*:0]u8 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const json = l.listLemmaPacksJson() catch |err| {
        setErr(err_out, err);
        return null;
    };
    defer c_allocator.free(json);
    return dupCString(json);
}

export fn thedict_set_lemma_pack_enabled(
    lib: ?*TheDictLibrary,
    pack_id: ?[*:0]const u8,
    enabled: i32,
    err_out: ?*?[*:0]u8,
) i32 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return -1;
    };
    const id = optSpan(pack_id) orelse {
        setErr(err_out, error.InvalidArgument);
        return -1;
    };
    l.setLemmaPackEnabled(id, enabled != 0) catch |err| {
        setErr(err_out, err);
        return -1;
    };
    return 0;
}

export fn thedict_remove_lemma_pack(
    lib: ?*TheDictLibrary,
    pack_id: ?[*:0]const u8,
    delete_file: i32,
    err_out: ?*?[*:0]u8,
) i32 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return -1;
    };
    const id = optSpan(pack_id) orelse {
        setErr(err_out, error.InvalidArgument);
        return -1;
    };
    l.removeLemmaPack(id, delete_file != 0) catch |err| {
        setErr(err_out, err);
        return -1;
    };
    return 0;
}

export fn thedict_list_groups(lib: ?*TheDictLibrary, err_out: ?*?[*:0]u8) ?[*:0]u8 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const json = l.listGroupsJson() catch |err| {
        setErr(err_out, err);
        return null;
    };
    defer c_allocator.free(json);
    return dupCString(json);
}

export fn thedict_save_group(
    lib: ?*TheDictLibrary,
    group_id: ?[*:0]const u8,
    name: ?[*:0]const u8,
    icon: ?[*:0]const u8,
    dict_ids: ?[*]const [*:0]const u8,
    dict_count: usize,
    err_out: ?*?[*:0]u8,
) ?[*:0]u8 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const n = optSpan(name) orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const ic = optSpan(icon) orelse "";
    var slices: [][]const u8 = &.{};
    if (dict_count > 0) {
        const raw_ids = dict_ids orelse {
            setErr(err_out, error.InvalidArgument);
            return null;
        };
        slices = c_allocator.alloc([]const u8, dict_count) catch |err| {
            setErr(err_out, err);
            return null;
        };
        for (0..dict_count) |i| {
            slices[i] = std.mem.span(raw_ids[i]);
        }
    }
    defer if (dict_count > 0) c_allocator.free(slices);

    const json = l.saveGroupJson(optSpan(group_id), n, ic, slices) catch |err| {
        setErr(err_out, err);
        return null;
    };
    defer c_allocator.free(json);
    return dupCString(json);
}

export fn thedict_delete_group(
    lib: ?*TheDictLibrary,
    group_id: ?[*:0]const u8,
    err_out: ?*?[*:0]u8,
) i32 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return -1;
    };
    const id = optSpan(group_id) orelse {
        setErr(err_out, error.InvalidArgument);
        return -1;
    };
    l.deleteGroup(id) catch |err| {
        setErr(err_out, err);
        return -1;
    };
    return 0;
}

export fn thedict_set_group_order(
    lib: ?*TheDictLibrary,
    group_ids: ?[*]const [*:0]const u8,
    count: usize,
    err_out: ?*?[*:0]u8,
) i32 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return -1;
    };
    if (count == 0) return 0;
    const raw_ids = group_ids orelse {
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
    l.setGroupOrder(slices) catch |err| {
        setErr(err_out, err);
        return -1;
    };
    return 0;
}

fn collectExtraLemmas(
    extra_lemmas: ?[*]const ?[*:0]const u8,
    extra_lemma_count: usize,
) ![]const []const u8 {
    if (extra_lemma_count == 0) return &.{};
    const raw = extra_lemmas orelse return &.{};
    var list: std.ArrayList([]const u8) = .empty;
    errdefer list.deinit(c_allocator);
    try list.ensureTotalCapacity(c_allocator, extra_lemma_count);
    for (0..extra_lemma_count) |i| {
        if (optSpan(raw[i])) |s| {
            list.appendAssumeCapacity(s);
        }
    }
    return try list.toOwnedSlice(c_allocator);
}

export fn thedict_search(
    lib: ?*TheDictLibrary,
    query: ?[*:0]const u8,
    dict_id_filter: ?[*:0]const u8,
    limit: u32,
    err_out: ?*?[*:0]u8,
) ?[*:0]u8 {
    return thedict_search_ex(lib, query, dict_id_filter, limit, null, 0, err_out);
}

export fn thedict_search_ex(
    lib: ?*TheDictLibrary,
    query: ?[*:0]const u8,
    dict_id_filter: ?[*:0]const u8,
    limit: u32,
    extra_lemmas: ?[*]const ?[*:0]const u8,
    extra_lemma_count: usize,
    err_out: ?*?[*:0]u8,
) ?[*:0]u8 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const q = optSpan(query) orelse "";
    const extras = collectExtraLemmas(extra_lemmas, extra_lemma_count) catch |err| {
        setErr(err_out, err);
        return null;
    };
    defer if (extras.len > 0) c_allocator.free(extras);

    const json = l.searchJsonWithLemmas(q, optSpan(dict_id_filter), limit, extras) catch |err| {
        setErr(err_out, err);
        return null;
    };
    defer c_allocator.free(json);
    return dupCString(json);
}

export fn thedict_search_fulltext(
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
    const json = l.searchFullTextJson(q, optSpan(dict_id_filter), limit) catch |err| {
        setErr(err_out, err);
        return null;
    };
    defer c_allocator.free(json);
    return dupCString(json);
}

export fn thedict_random_entry(
    lib: ?*TheDictLibrary,
    dict_id_filter: ?[*:0]const u8,
    seed: u64,
    err_out: ?*?[*:0]u8,
) ?[*:0]u8 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const json = l.randomEntryJson(optSpan(dict_id_filter), seed) catch |err| {
        setErr(err_out, err);
        return null;
    };
    defer c_allocator.free(json);
    return dupCString(json);
}

export fn thedict_build_fulltext_index(
    lib: ?*TheDictLibrary,
    dict_id: ?[*:0]const u8,
    progress_cb: ?td.dict_db.ProgressCallback,
    user_data: ?*anyopaque,
    err_out: ?*?[*:0]u8,
) i32 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return -1;
    };
    l.buildFullTextIndex(optSpan(dict_id), progress_cb, user_data) catch |err| {
        setErr(err_out, err);
        return -1;
    };
    return 0;
}

export fn thedict_drop_fulltext_index(
    lib: ?*TheDictLibrary,
    dict_id: ?[*:0]const u8,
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
    l.dropFullTextIndex(id) catch |err| {
        setErr(err_out, err);
        return -1;
    };
    return 0;
}

export fn thedict_lookup_html(
    lib: ?*TheDictLibrary,
    query: ?[*:0]const u8,
    dict_id_filter: ?[*:0]const u8,
    theme: i32,
    font_scale: f32,
    err_out: ?*?[*:0]u8,
) ?[*:0]u8 {
    return thedict_lookup_html_ex(lib, query, dict_id_filter, theme, font_scale, null, 0, err_out);
}

export fn thedict_lookup_html_ex(
    lib: ?*TheDictLibrary,
    query: ?[*:0]const u8,
    dict_id_filter: ?[*:0]const u8,
    theme: i32,
    font_scale: f32,
    extra_lemmas: ?[*]const ?[*:0]const u8,
    extra_lemma_count: usize,
    err_out: ?*?[*:0]u8,
) ?[*:0]u8 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const q = optSpan(query) orelse "";
    const extras = collectExtraLemmas(extra_lemmas, extra_lemma_count) catch |err| {
        setErr(err_out, err);
        return null;
    };
    defer if (extras.len > 0) c_allocator.free(extras);

    const json = l.lookupHtmlJsonWithLemmas(q, optSpan(dict_id_filter), td.Theme.fromInt(theme), font_scale, extras) catch |err| {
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
    return thedict_list_history_ex(lib, 0, 0, limit, err_out);
}

export fn thedict_list_history_ex(
    lib: ?*TheDictLibrary,
    sort_mode: i32,
    min_count: u32,
    limit: u32,
    err_out: ?*?[*:0]u8,
) ?[*:0]u8 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const json = l.listHistoryExJson(td.library.HistorySort.fromInt(sort_mode), min_count, limit) catch |err| {
        setErr(err_out, err);
        return null;
    };
    defer c_allocator.free(json);
    return dupCString(json);
}

export fn thedict_delete_history_item(
    lib: ?*TheDictLibrary,
    norm_key: ?[*:0]const u8,
    err_out: ?*?[*:0]u8,
) i32 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return -1;
    };
    const key = optSpan(norm_key) orelse {
        setErr(err_out, error.InvalidArgument);
        return -1;
    };
    l.deleteHistoryItem(key) catch |err| {
        setErr(err_out, err);
        return -1;
    };
    return 0;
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

export fn thedict_save_bookmark(
    lib: ?*TheDictLibrary,
    word: ?[*:0]const u8,
    dict_id: ?[*:0]const u8,
    snippet: ?[*:0]const u8,
    note: ?[*:0]const u8,
    collection: ?[*:0]const u8,
    err_out: ?*?[*:0]u8,
) i32 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return -1;
    };
    const w = optSpan(word) orelse {
        setErr(err_out, error.InvalidArgument);
        return -1;
    };
    const d = optSpan(dict_id) orelse "";
    const s = optSpan(snippet) orelse "";
    const n = optSpan(note) orelse "";
    const c = optSpan(collection) orelse "";
    l.saveBookmark(w, d, s, n, c) catch |err| {
        setErr(err_out, err);
        return -1;
    };
    return 0;
}

export fn thedict_list_bookmarks(
    lib: ?*TheDictLibrary,
    limit: u32,
    err_out: ?*?[*:0]u8,
) ?[*:0]u8 {
    return thedict_list_bookmarks_ex(lib, null, limit, err_out);
}

export fn thedict_list_bookmarks_ex(
    lib: ?*TheDictLibrary,
    collection_filter: ?[*:0]const u8,
    limit: u32,
    err_out: ?*?[*:0]u8,
) ?[*:0]u8 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const filter: ?[]const u8 = if (collection_filter) |p| std.mem.span(p) else null;
    const json = l.listBookmarksExJson(filter, limit) catch |err| {
        setErr(err_out, err);
        return null;
    };
    defer c_allocator.free(json);
    return dupCString(json);
}

export fn thedict_list_bookmark_collections(
    lib: ?*TheDictLibrary,
    err_out: ?*?[*:0]u8,
) ?[*:0]u8 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const json = l.listBookmarkCollectionsJson() catch |err| {
        setErr(err_out, err);
        return null;
    };
    defer c_allocator.free(json);
    return dupCString(json);
}

export fn thedict_export_sync_state(
    lib: ?*TheDictLibrary,
    since_ts: i64,
    err_out: ?*?[*:0]u8,
) ?[*:0]u8 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const json = l.exportSyncStateJson(since_ts) catch |err| {
        setErr(err_out, err);
        return null;
    };
    defer c_allocator.free(json);
    return dupCString(json);
}

export fn thedict_merge_sync_state(
    lib: ?*TheDictLibrary,
    payload_json: ?[*:0]const u8,
    err_out: ?*?[*:0]u8,
) ?[*:0]u8 {
    if (err_out) |o| o.* = null;
    const l = lib orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const payload = optSpan(payload_json) orelse {
        setErr(err_out, error.InvalidArgument);
        return null;
    };
    const json = l.mergeSyncStateJson(payload) catch |err| {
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

    // Full-text index build + search + drop via C ABI
    const build_rc = thedict_build_fulltext_index(lib, null, null, null, &err);
    try std.testing.expectEqual(@as(i32, 0), build_rc);
    try std.testing.expect(err == null);

    const ft = thedict_search_fulltext(lib, "привіт", null, 10, &err);
    try std.testing.expect(err == null and ft != null);
    defer thedict_free_string(ft);
    const ft_str = std.mem.span(ft.?);
    try std.testing.expect(std.mem.indexOf(u8, ft_str, "\"word\":\"hello\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, ft_str, "<mark>привіт</mark>") != null);
    try std.testing.expect(std.mem.indexOf(u8, ft_str, "\"match_tier\":\"body\"") != null);

    const drop_rc = thedict_drop_fulltext_index(lib, "sample", &err);
    try std.testing.expectEqual(@as(i32, 0), drop_rc);
    try std.testing.expect(err == null);
}

test "C ABI morphology lemma packs and *_ex extra_lemmas" {
    const base_dir = "/tmp/thedict_c_abi_morph_test";
    const dsl_path = base_dir ++ "/morph.dsl";
    const tsv_path = base_dir ++ "/uk.tsv";
    defer {
        td.fs_util.removeFile(c_allocator, dsl_path);
        td.fs_util.removeFile(c_allocator, tsv_path);
        td.fs_util.removeFile(c_allocator, base_dir ++ "/dicts/morph.thedict");
        td.fs_util.removeFile(c_allocator, base_dir ++ "/lemmas/uk-pack.lemma");
        td.fs_util.removeFile(c_allocator, base_dir ++ "/library.db");
        td.fs_util.removeFile(c_allocator, base_dir ++ "/library.db-wal");
        td.fs_util.removeFile(c_allocator, base_dir ++ "/library.db-shm");
        td.fs_util.removeDir(c_allocator, base_dir ++ "/dicts");
        td.fs_util.removeDir(c_allocator, base_dir ++ "/lemmas");
        td.fs_util.removeDir(c_allocator, base_dir);
    }

    try td.fs_util.mkdirAll(c_allocator, base_dir);
    try td.fs_util.writeFile(
        c_allocator,
        dsl_path,
        "#NAME \"Morph DSL\"\n\ngo\n\t[m1]to move[/m]\nпіти\n\t[m1]to go[/m]\ngehen\n\t[m1]to go[/m]\n",
    );
    try td.fs_util.writeFile(c_allocator, tsv_path, "пішла\tпіти\t0\n");

    var err: ?[*:0]u8 = null;
    const lib = thedict_open(base_dir, &err);
    try std.testing.expect(err == null and lib != null);
    defer thedict_close(lib);

    const imp = thedict_import_dsl(lib, dsl_path, &err);
    try std.testing.expect(err == null and imp != null);
    thedict_free_string(imp);

    const pack = thedict_import_lemmas_tsv(lib, tsv_path, "uk", "uk-pack", &err);
    try std.testing.expect(err == null and pack != null);
    defer thedict_free_string(pack);
    try std.testing.expect(std.mem.indexOf(u8, std.mem.span(pack.?), "\"form_count\":1") != null);

    const packs = thedict_list_lemma_packs(lib, &err);
    try std.testing.expect(err == null and packs != null);
    defer thedict_free_string(packs);
    try std.testing.expect(std.mem.indexOf(u8, std.mem.span(packs.?), "\"id\":\"uk-pack\"") != null);

    // Search via pack
    const uk_search = thedict_search(lib, "пішла", null, 10, &err);
    try std.testing.expect(err == null and uk_search != null);
    defer thedict_free_string(uk_search);
    try std.testing.expect(std.mem.indexOf(u8, std.mem.span(uk_search.?), "\"lemma_for\":\"пішла\"") != null);

    // Lookup via extra_lemmas (simulating Apple NLTagger fallback)
    const extras = [_]?[*:0]const u8{"gehen"};
    const de_lookup = thedict_lookup_html_ex(lib, "gegangen", null, 0, 1.0, &extras, extras.len, &err);
    try std.testing.expect(err == null and de_lookup != null);
    defer thedict_free_string(de_lookup);
    try std.testing.expect(std.mem.indexOf(u8, std.mem.span(de_lookup.?), "\"headword\":\"gehen\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, std.mem.span(de_lookup.?), "\"lemma_for\":\"gegangen\"") != null);

    try std.testing.expectEqual(@as(i32, 0), thedict_set_lemma_pack_enabled(lib, "uk-pack", 0, &err));
    try std.testing.expectEqual(@as(i32, 0), thedict_remove_lemma_pack(lib, "uk-pack", 1, &err));
}

test "C ABI dictionary groups CRUD and scoped search/lookup" {
    const base_dir = "/tmp/thedict_c_abi_groups_test";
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
        "#NAME \"C ABI Group Dict\"\n#INDEX_LANGUAGE \"English\"\n#CONTENTS_LANGUAGE \"Ukrainian\"\n\nhello\n\t[m1][trn]привіт[/trn][/m]\n",
    );

    var err: ?[*:0]u8 = null;
    const lib = thedict_open(base_dir, &err);
    try std.testing.expect(err == null and lib != null);
    defer thedict_close(lib);

    const imp = thedict_import_dsl(lib, dsl_path, &err);
    try std.testing.expect(err == null and imp != null);
    defer thedict_free_string(imp);

    // Disable dict globally; group should still find it
    try std.testing.expectEqual(@as(i32, 0), thedict_set_dictionary_enabled(lib, "sample", 0, &err));

    const dict_ids = [_][*:0]const u8{"sample"};
    const saved = thedict_save_group(lib, null, "English", "globe", &dict_ids, dict_ids.len, &err);
    try std.testing.expect(err == null and saved != null);
    defer thedict_free_string(saved);
    try std.testing.expect(std.mem.indexOf(u8, std.mem.span(saved.?), "\"id\":\"english\"") != null);

    const listed = thedict_list_groups(lib, &err);
    try std.testing.expect(err == null and listed != null);
    defer thedict_free_string(listed);
    try std.testing.expect(std.mem.indexOf(u8, std.mem.span(listed.?), "\"name\":\"English\"") != null);

    const search = thedict_search(lib, "hel", "group:english", 10, &err);
    try std.testing.expect(err == null and search != null);
    defer thedict_free_string(search);
    try std.testing.expect(std.mem.indexOf(u8, std.mem.span(search.?), "\"word\":\"hello\"") != null);

    const lookup = thedict_lookup_html(lib, "hello", "group:english", 0, 1.0, &err);
    try std.testing.expect(err == null and lookup != null);
    defer thedict_free_string(lookup);
    try std.testing.expect(std.mem.indexOf(u8, std.mem.span(lookup.?), "\"found\":true") != null);

    // Random entry respects group scope (even when dict is globally disabled)
    const rand_grp = thedict_random_entry(lib, "group:english", 12345, &err);
    try std.testing.expect(err == null and rand_grp != null);
    defer thedict_free_string(rand_grp);
    try std.testing.expect(std.mem.indexOf(u8, std.mem.span(rand_grp.?), "\"word\":\"hello\"") != null);

    // Global scope has no enabled dicts -> "null"
    const rand_empty = thedict_random_entry(lib, null, 12345, &err);
    try std.testing.expect(err == null and rand_empty != null);
    defer thedict_free_string(rand_empty);
    try std.testing.expectEqualStrings("null", std.mem.span(rand_empty.?));

    const order_ids = [_][*:0]const u8{"english"};
    try std.testing.expectEqual(@as(i32, 0), thedict_set_group_order(lib, &order_ids, order_ids.len, &err));
    try std.testing.expectEqual(@as(i32, 0), thedict_delete_group(lib, "english", &err));

    const empty_list = thedict_list_groups(lib, &err);
    try std.testing.expect(err == null and empty_list != null);
    defer thedict_free_string(empty_list);
    try std.testing.expectEqualStrings("[]", std.mem.span(empty_list.?));
}

test "C ABI smart history, bookmark notes/collections, and sync state" {
    const base_dir = "/tmp/thedict_c_abi_smart_sync_test";
    defer {
        td.fs_util.removeFile(c_allocator, base_dir ++ "/library.db");
        td.fs_util.removeFile(c_allocator, base_dir ++ "/library.db-wal");
        td.fs_util.removeFile(c_allocator, base_dir ++ "/library.db-shm");
        td.fs_util.removeDir(c_allocator, base_dir ++ "/dicts");
        td.fs_util.removeDir(c_allocator, base_dir ++ "/lemmas");
        td.fs_util.removeDir(c_allocator, base_dir);
    }

    var err: ?[*:0]u8 = null;
    const lib = thedict_open(base_dir, &err);
    try std.testing.expect(err == null and lib != null);
    defer thedict_close(lib);

    // Smart history
    try std.testing.expectEqual(@as(i32, 0), thedict_add_history(lib, "Eloquent", "d1", &err));
    try std.testing.expectEqual(@as(i32, 0), thedict_add_history(lib, "Eloquent", "d1", &err));
    try std.testing.expectEqual(@as(i32, 0), thedict_add_history(lib, "Rare", "d1", &err));

    const freq = thedict_list_history_ex(lib, 1, 2, 10, &err);
    try std.testing.expect(err == null and freq != null);
    defer thedict_free_string(freq);
    const freq_str = std.mem.span(freq.?);
    try std.testing.expect(std.mem.indexOf(u8, freq_str, "\"lookup_count\":2") != null);
    try std.testing.expect(std.mem.indexOf(u8, freq_str, "Rare") == null);

    try std.testing.expectEqual(@as(i32, 0), thedict_delete_history_item(lib, "rare", &err));

    // Bookmarks with notes & collections
    try std.testing.expectEqual(@as(i32, 0), thedict_save_bookmark(lib, "Eloquent", "d1", "Fluent", "Nice word", "IELTS", &err));
    const bm_ielts = thedict_list_bookmarks_ex(lib, "IELTS", 10, &err);
    try std.testing.expect(err == null and bm_ielts != null);
    defer thedict_free_string(bm_ielts);
    const bm_str = std.mem.span(bm_ielts.?);
    try std.testing.expect(std.mem.indexOf(u8, bm_str, "\"note\":\"Nice word\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bm_str, "\"collection\":\"IELTS\"") != null);

    const cols = thedict_list_bookmark_collections(lib, &err);
    try std.testing.expect(err == null and cols != null);
    defer thedict_free_string(cols);
    try std.testing.expect(std.mem.indexOf(u8, std.mem.span(cols.?), "\"name\":\"IELTS\"") != null);

    // Sync export & merge
    const exported = thedict_export_sync_state(lib, 0, &err);
    try std.testing.expect(err == null and exported != null);
    defer thedict_free_string(exported);
    try std.testing.expect(std.mem.indexOf(u8, std.mem.span(exported.?), "\"schema_version\":1") != null);

    const merged = thedict_merge_sync_state(
        lib,
        "{\"schema_version\":1,\"bookmarks\":[{\"word\":\"Synced\",\"norm_key\":\"synced\",\"dict_id\":\"d1\",\"snippet\":\"S\",\"note\":\"From remote\",\"collection\":\"Remote\",\"created_at\":100,\"updated_at\":200,\"deleted_at\":0}]}",
        &err,
    );
    try std.testing.expect(err == null and merged != null);
    defer thedict_free_string(merged);
    try std.testing.expect(std.mem.indexOf(u8, std.mem.span(merged.?), "\"bookmarks_merged\":1") != null);
}
