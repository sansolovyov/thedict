const std = @import("std");
const Allocator = std.mem.Allocator;
const compress = @import("../compress.zig");
const dict_db = @import("../dict_db.zig");
const text = @import("../text.zig");
const fs_util = @import("../fs_util.zig");

pub const MAGIC = "!-1SLOB\x1f";

pub const Error = error{
    InvalidSlobMagic,
    CorruptSlobFile,
    UnsupportedSlobCompression,
    OutOfMemory,
};

const SlobRef = struct {
    key: []u8,
    bin_index: u32,
    item_index: u16,
};

const BlobKey = packed struct(u64) {
    bin_index: u32,
    item_index: u16,
    _pad: u16 = 0,
};

/// Import an Aard 2 `.slob` file (supports raw, `zlib`, and `lzma2` bins) into a `.thedict` SQLite DB.
pub fn importToDictDb(
    allocator: Allocator,
    slob_path: []const u8,
    dict_id: []const u8,
    out_db_path: []const u8,
) !void {
    const data = try fs_util.readFileAlloc(allocator, slob_path, 512 * 1024 * 1024);
    defer allocator.free(data);

    try importBytesToDictDb(allocator, data, fs_util.fileStem(slob_path), dict_id, out_db_path);
}

pub fn importBytesToDictDb(
    allocator: Allocator,
    data: []const u8,
    fallback_title: []const u8,
    dict_id: []const u8,
    out_db_path: []const u8,
) !void {
    if (data.len < MAGIC.len + 16 + 4) return error.InvalidSlobMagic;
    if (!std.mem.eql(u8, data[0..MAGIC.len], MAGIC)) return error.InvalidSlobMagic;

    var pos: usize = MAGIC.len;
    // Skip 16-byte UUID
    pos += 16;

    const encoding = try readTinyText(data, &pos);
    _ = encoding; // UTF-8 in standard slob files

    const compression = try readTinyText(data, &pos);
    const comp_kind: enum { none, zlib, lzma2 } = blk: {
        if (compression.len == 0) break :blk .none;
        if (std.mem.eql(u8, compression, "zlib")) break :blk .zlib;
        if (std.mem.eql(u8, compression, "lzma2")) break :blk .lzma2;
        return error.UnsupportedSlobCompression;
    };

    // Tags
    if (pos >= data.len) return error.CorruptSlobFile;
    const tag_count = data[pos];
    pos += 1;

    var label: []const u8 = "";
    var description: []const u8 = "";
    for (0..tag_count) |_| {
        const k = std.mem.trimEnd(u8, try readTinyText(data, &pos), "\x00");
        const v = std.mem.trimEnd(u8, try readTinyText(data, &pos), "\x00");
        if (std.mem.eql(u8, k, "label") and v.len > 0) label = v;
        if (std.mem.eql(u8, k, "description") and v.len > 0) description = v;
    }

    // Content types
    if (pos >= data.len) return error.CorruptSlobFile;
    const ct_count = data[pos];
    pos += 1;

    var content_types = try allocator.alloc([]const u8, ct_count);
    defer allocator.free(content_types);
    for (0..ct_count) |i| {
        content_types[i] = try readText(data, &pos);
    }

    // blob_count (u32), store_offset (u64), file_size (u64), ref_count (u32)
    if (pos + 4 + 8 + 8 + 4 > data.len) return error.CorruptSlobFile;
    _ = readInt(u32, data, &pos); // blob_count
    const store_offset: usize = @intCast(readInt(u64, data, &pos));
    _ = readInt(u64, data, &pos); // file_size
    const ref_count: usize = readInt(u32, data, &pos);

    if (pos + ref_count * 8 > data.len) return error.CorruptSlobFile;
    const ref_positions_offset = pos;
    const refs_data_offset = ref_positions_offset + ref_count * 8;

    // Parse all refs and group by bin_index so we decompress each bin at most once!
    var refs = try allocator.alloc(SlobRef, ref_count);
    defer {
        for (refs) |r| allocator.free(r.key);
        allocator.free(refs);
    }
    for (refs) |*r| r.* = .{ .key = &.{}, .bin_index = 0, .item_index = 0 };

    for (0..ref_count) |i| {
        const rel_off: usize = @intCast(
            std.mem.readInt(u64, data[ref_positions_offset + i * 8 ..][0..8], .big),
        );
        var rp = refs_data_offset + rel_off;
        const key_slice = try readText(data, &rp);
        if (rp + 4 + 2 + 2 > data.len) return error.CorruptSlobFile;
        const bin_idx = readInt(u32, data, &rp);
        const item_idx = readInt(u16, data, &rp);
        _ = try readText(data, &rp); // fragment

        refs[i] = .{
            .key = try allocator.dupe(u8, key_slice),
            .bin_index = bin_idx,
            .item_index = item_idx,
        };
    }

    // Sort refs by (bin_index, item_index) so sequential bin decompression is O(bins)
    std.mem.sort(SlobRef, refs, {}, struct {
        fn lessThan(_: void, a: SlobRef, b: SlobRef) bool {
            if (a.bin_index != b.bin_index) return a.bin_index < b.bin_index;
            return a.item_index < b.item_index;
        }
    }.lessThan);

    // Parse store header
    if (store_offset + 4 > data.len) return error.CorruptSlobFile;
    var sp = store_offset;
    const bin_count: usize = readInt(u32, data, &sp);
    if (sp + bin_count * 8 > data.len) return error.CorruptSlobFile;
    const bin_positions_offset = sp;
    const bins_data_offset = bin_positions_offset + bin_count * 8;

    var writer = try dict_db.Writer.create(allocator, out_db_path);
    defer writer.deinit();

    var blob_to_article = std.AutoHashMap(u64, i64).init(allocator);
    defer blob_to_article.deinit();

    // Process refs grouped by bin_index
    var r_idx: usize = 0;
    while (r_idx < refs.len) {
        const current_bin = refs[r_idx].bin_index;
        var r_end = r_idx + 1;
        while (r_end < refs.len and refs[r_end].bin_index == current_bin) : (r_end += 1) {}

        if (current_bin >= bin_count) {
            r_idx = r_end;
            continue;
        }

        const bin_rel: usize = @intCast(
            std.mem.readInt(u64, data[bin_positions_offset + @as(usize, current_bin) * 8 ..][0..8], .big),
        );
        var bp = bins_data_offset + bin_rel;
        if (bp + 4 > data.len) return error.CorruptSlobFile;
        const item_count: usize = readInt(u32, data, &bp);
        if (bp + item_count + 4 > data.len) return error.CorruptSlobFile;

        const ct_ids = data[bp .. bp + item_count];
        bp += item_count;

        const comp_len: usize = readInt(u32, data, &bp);
        if (bp + comp_len > data.len) return error.CorruptSlobFile;
        const comp_bytes = data[bp .. bp + comp_len];

        const decomp = switch (comp_kind) {
            .none => try allocator.dupe(u8, comp_bytes),
            .zlib => try compress.zlibDecompress(allocator, comp_bytes),
            .lzma2 => try compress.lzma2Decompress(allocator, comp_bytes),
        };
        defer allocator.free(decomp);

        // Index item slices inside decompressed bin.
        // Standard SLOB decompressed bin begins with item_count big-endian u32 offsets
        // relative to data_start = item_count * 4, followed by [u32 big-endian len][bytes] items.
        const data_start = item_count * 4;
        if (decomp.len < data_start) return error.CorruptSlobFile;

        var item_slices = try allocator.alloc([]const u8, item_count);
        defer allocator.free(item_slices);
        for (0..item_count) |item_i| {
            const item_off: usize = std.mem.readInt(u32, decomp[item_i * 4 ..][0..4], .big);
            if (item_off > decomp.len - data_start) return error.CorruptSlobFile;
            var p = data_start + item_off;
            if (decomp.len - p < 4) return error.CorruptSlobFile;
            const len: usize = readInt(u32, decomp, &p);
            if (decomp.len - p < len) return error.CorruptSlobFile;
            item_slices[item_i] = decomp[p .. p + len];
        }

        // Write each ref in this bin
        for (refs[r_idx..r_end]) |ref| {
            if (ref.item_index >= item_count) continue;
            const ct_id = ct_ids[ref.item_index];
            const raw_mime = if (ct_id < content_types.len) content_types[ct_id] else "application/octet-stream";
            const mime = stripMimeParams(raw_mime);
            const item_bytes = item_slices[ref.item_index];

            if (isArticleMime(mime)) {
                const bk: u64 = @bitCast(BlobKey{
                    .bin_index = ref.bin_index,
                    .item_index = ref.item_index,
                });
                if (blob_to_article.get(bk)) |art_id| {
                    try writer.addHeadword(ref.key, art_id, .alias);
                } else {
                    const art_id = try writer.addArticle(item_bytes, ref.key);
                    try blob_to_article.put(bk, art_id);
                    try writer.addHeadword(ref.key, art_id, .primary);
                }
            } else {
                try writer.addResource(ref.key, mime, item_bytes);
            }
        }

        r_idx = r_end;
    }

    const title = if (label.len > 0) label else fallback_title;
    const short_title = text.makeShortTitle(title, 24);
    try writer.finish(dict_id, title, short_title, description, "slob");
}

fn stripMimeParams(mime: []const u8) []const u8 {
    if (std.mem.indexOfScalar(u8, mime, ';')) |semi| {
        return std.mem.trim(u8, mime[0..semi], " \t");
    }
    return std.mem.trim(u8, mime, " \t");
}

fn isArticleMime(mime: []const u8) bool {
    return std.ascii.eqlIgnoreCase(mime, "text/html") or
        std.ascii.eqlIgnoreCase(mime, "application/xhtml+xml") or
        std.ascii.eqlIgnoreCase(mime, "text/plain");
}

fn readTinyText(data: []const u8, pos: *usize) Error![]const u8 {
    if (pos.* >= data.len) return error.CorruptSlobFile;
    const len: usize = data[pos.*];
    pos.* += 1;
    if (pos.* + len > data.len) return error.CorruptSlobFile;
    const s = data[pos.* .. pos.* + len];
    pos.* += len;
    return s;
}

fn readText(data: []const u8, pos: *usize) Error![]const u8 {
    if (pos.* + 2 > data.len) return error.CorruptSlobFile;
    const len: usize = std.mem.readInt(u16, data[pos.*..][0..2], .big);
    pos.* += 2;
    if (pos.* + len > data.len) return error.CorruptSlobFile;
    const s = data[pos.* .. pos.* + len];
    pos.* += len;
    return s;
}

fn readInt(comptime T: type, data: []const u8, pos: *usize) T {
    const size = @sizeOf(T);
    const v = std.mem.readInt(T, data[pos.*..][0..size], .big);
    pos.* += size;
    return v;
}

fn appendInt(comptime T: type, list: *std.ArrayList(u8), allocator: Allocator, val: T) !void {
    var buf: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &buf, val, .big);
    try list.appendSlice(allocator, &buf);
}

fn appendTinyText(list: *std.ArrayList(u8), allocator: Allocator, s: []const u8) !void {
    try list.append(allocator, @intCast(s.len));
    try list.appendSlice(allocator, s);
}

fn appendText(list: *std.ArrayList(u8), allocator: Allocator, s: []const u8) !void {
    try appendInt(u16, list, allocator, @intCast(s.len));
    try list.appendSlice(allocator, s);
}

test "slob importer handles zlib bins, css resources, and alias refs" {
    const gpa = std.testing.allocator;

    // Build a minimal valid zlib-compressed .slob file in memory
    var slob_buf: std.ArrayList(u8) = .empty;
    defer slob_buf.deinit(gpa);

    try slob_buf.appendSlice(gpa, MAGIC);
    try slob_buf.appendNTimes(gpa, 0x42, 16); // UUID
    try appendTinyText(&slob_buf, gpa, "utf-8");
    try appendTinyText(&slob_buf, gpa, "zlib");

    // Tags: label (NUL-padded as in standard SLOB), description
    try slob_buf.append(gpa, 2);
    try appendTinyText(&slob_buf, gpa, "label");
    try appendTinyText(&slob_buf, gpa, "Mini Slob Dict\x00\x00\x00\x00");
    try appendTinyText(&slob_buf, gpa, "description");
    try appendTinyText(&slob_buf, gpa, "A synthetic Slob test dictionary\x00\x00");

    // Content types: 0 = text/html, 1 = text/css
    try slob_buf.append(gpa, 2);
    try appendText(&slob_buf, gpa, "text/html;charset=utf-8");
    try appendText(&slob_buf, gpa, "text/css");

    // Build refs payload: 3 refs (2 keys sharing item 0, 1 css key -> item 1)
    var refs_data: std.ArrayList(u8) = .empty;
    defer refs_data.deinit(gpa);
    var ref_offsets: [3]u64 = undefined;

    ref_offsets[0] = refs_data.items.len;
    try appendText(&refs_data, gpa, "Serendipity");
    try appendInt(u32, &refs_data, gpa, 0);
    try appendInt(u16, &refs_data, gpa, 0);
    try appendText(&refs_data, gpa, "");

    ref_offsets[1] = refs_data.items.len;
    try appendText(&refs_data, gpa, "serendipitous");
    try appendInt(u32, &refs_data, gpa, 0);
    try appendInt(u16, &refs_data, gpa, 0);
    try appendText(&refs_data, gpa, "");

    ref_offsets[2] = refs_data.items.len;
    try appendText(&refs_data, gpa, "theme.css");
    try appendInt(u32, &refs_data, gpa, 0);
    try appendInt(u16, &refs_data, gpa, 1);
    try appendText(&refs_data, gpa, "");

    // Build 1 zlib bin with 2 items (spec-compliant: item_count * u32 big-endian offset table + payloads)
    var raw_bin: std.ArrayList(u8) = .empty;
    defer raw_bin.deinit(gpa);
    const art_html = "<div class=\"entry\"><span class=\"def\">Finding valuable things not sought for.</span></div>";
    const css_body = ".entry { font-style: normal; }";
    try appendInt(u32, &raw_bin, gpa, 0); // offset of item 0
    try appendInt(u32, &raw_bin, gpa, @intCast(4 + art_html.len)); // offset of item 1
    try appendInt(u32, &raw_bin, gpa, @intCast(art_html.len));
    try raw_bin.appendSlice(gpa, art_html);
    try appendInt(u32, &raw_bin, gpa, @intCast(css_body.len));
    try raw_bin.appendSlice(gpa, css_body);

    const comp_bin = try compress.zlibCompress(gpa, raw_bin.items);
    defer gpa.free(comp_bin);

    // Header numeric fields
    try appendInt(u32, &slob_buf, gpa, 2); // blob_count
    const store_offset_pos = slob_buf.items.len;
    try appendInt(u64, &slob_buf, gpa, 0); // placeholder store_offset
    const file_size_pos = slob_buf.items.len;
    try appendInt(u64, &slob_buf, gpa, 0); // placeholder file_size

    // Refs section
    try appendInt(u32, &slob_buf, gpa, 3);
    for (ref_offsets) |off| try appendInt(u64, &slob_buf, gpa, off);
    try slob_buf.appendSlice(gpa, refs_data.items);

    // Store section
    const store_offset: u64 = slob_buf.items.len;
    std.mem.writeInt(u64, slob_buf.items[store_offset_pos..][0..8], store_offset, .big);

    try appendInt(u32, &slob_buf, gpa, 1); // bin_count
    try appendInt(u64, &slob_buf, gpa, 0); // bin 0 offset
    try appendInt(u32, &slob_buf, gpa, 2); // item_count in bin 0
    try slob_buf.append(gpa, 0); // item 0 -> text/html
    try slob_buf.append(gpa, 1); // item 1 -> text/css
    try appendInt(u32, &slob_buf, gpa, @intCast(comp_bin.len));
    try slob_buf.appendSlice(gpa, comp_bin);

    std.mem.writeInt(u64, slob_buf.items[file_size_pos..][0..8], slob_buf.items.len, .big);

    const out_path = "/tmp/thedict_slob_test.thedict";
    defer fs_util.removeFile(gpa, out_path);

    try importBytesToDictDb(gpa, slob_buf.items, "fallback", "mini-slob", out_path);

    var r = try dict_db.Reader.open(gpa, out_path);
    defer r.close();

    var meta = try r.readMeta();
    defer meta.deinit(gpa);
    try std.testing.expectEqualStrings("Mini Slob Dict", meta.title);
    try std.testing.expectEqualStrings("A synthetic Slob test dictionary", meta.description);
    try std.testing.expectEqualStrings("slob", meta.source_format);
    try std.testing.expectEqual(@as(i64, 1), meta.entry_count);
    try std.testing.expectEqual(@as(i64, 2), meta.headword_count);
    try std.testing.expect(meta.has_css);

    const hits = try r.lookupExact("serendipitous");
    defer {
        for (hits) |*h| @constCast(h).deinit(gpa);
        gpa.free(hits);
    }
    try std.testing.expectEqual(@as(usize, 1), hits.len);
    try std.testing.expectEqualStrings("Finding valuable things not sought for.", hits[0].snippet);

    const css = try r.getAllCss();
    defer gpa.free(css);
    try std.testing.expectEqualStrings(css_body, css);
}
