const std = @import("std");
const Allocator = std.mem.Allocator;
const compress = @import("../compress.zig");
const ripemd128 = @import("../ripemd128.zig");
const dict_db = @import("../dict_db.zig");
const text = @import("../text.zig");
const fs_util = @import("../fs_util.zig");

pub const Error = error{
    InvalidMdictHeader,
    UnsupportedEncryption,
    UnsupportedCompression,
    CorruptMdictFile,
    OutOfMemory,
};

const MdictHeader = struct {
    version: f32 = 2.0,
    encrypted: u8 = 0,
    is_utf16: bool = false,
    title: []u8,
    description: []u8,

    fn deinit(self: *MdictHeader, allocator: Allocator) void {
        allocator.free(self.title);
        allocator.free(self.description);
    }
};

const KeyEntry = struct {
    record_offset: u64,
    key: []u8,
};

const RecordBlockInfo = struct {
    comp_size: u64,
    decomp_size: u64,
};

const ParsedMdict = struct {
    header: MdictHeader,
    keys: []KeyEntry,
    record_blocks: []RecordBlockInfo,
    record_data_offset: usize,

    fn deinit(self: *ParsedMdict, allocator: Allocator) void {
        self.header.deinit(allocator);
        for (self.keys) |k| allocator.free(k.key);
        allocator.free(self.keys);
        allocator.free(self.record_blocks);
    }
};

const PendingRedirect = struct {
    alias: []u8,
    target_norm: []u8,

    fn deinit(self: *PendingRedirect, allocator: Allocator) void {
        allocator.free(self.alias);
        allocator.free(self.target_norm);
    }
};

/// Import an MDict `.mdx` file (plus optional `.mdd` resources and `.css` stylesheet) into a `.thedict` SQLite DB.
pub fn importToDictDb(
    allocator: Allocator,
    mdx_path: []const u8,
    mdd_path_opt: ?[]const u8,
    css_path_opt: ?[]const u8,
    dict_id: []const u8,
    out_db_path: []const u8,
) !void {
    const mdx_bytes = try fs_util.readFileAlloc(allocator, mdx_path, 512 * 1024 * 1024);
    defer allocator.free(mdx_bytes);

    var parsed = try parseMdict(allocator, mdx_bytes, false);
    defer parsed.deinit(allocator);

    var writer = try dict_db.Writer.create(allocator, out_db_path);
    defer writer.deinit();

    // Map normalized primary headwords -> article_id for resolving @@@LINK= redirects
    var primary_map = std.StringHashMap(i64).init(allocator);
    defer {
        var it = primary_map.keyIterator();
        while (it.next()) |k| allocator.free(k.*);
        primary_map.deinit();
    }

    var pending_redirects: std.ArrayList(PendingRedirect) = .empty;
    defer {
        for (pending_redirects.items) |*p| p.deinit(allocator);
        pending_redirects.deinit(allocator);
    }

    // Stream through record blocks so peak RAM stays tiny even for huge dictionaries
    var file_pos: usize = parsed.record_data_offset;
    var decomp_offset: u64 = 0;
    var key_idx: usize = 0;

    for (parsed.record_blocks) |rb| {
        const comp_len: usize = @intCast(rb.comp_size);
        if (file_pos + comp_len > mdx_bytes.len) return error.CorruptMdictFile;
        const block_raw = mdx_bytes[file_pos .. file_pos + comp_len];
        file_pos += comp_len;

        const block_data = try decompressBlock(allocator, block_raw, @intCast(rb.decomp_size));
        defer allocator.free(block_data);

        const block_start = decomp_offset;
        const block_end = block_start + block_data.len;
        decomp_offset = block_end;

        while (key_idx < parsed.keys.len) {
            const k = parsed.keys[key_idx];
            if (k.record_offset >= block_end) break;

            const rec_start: usize = @intCast(k.record_offset - block_start);
            const rec_end: usize = blk: {
                if (key_idx + 1 < parsed.keys.len) {
                    const next_off = parsed.keys[key_idx + 1].record_offset;
                    if (next_off <= block_end and next_off >= k.record_offset) {
                        break :blk @intCast(next_off - block_start);
                    }
                }
                break :blk block_data.len;
            };
            key_idx += 1;

            if (rec_start >= block_data.len or rec_end > block_data.len or rec_end < rec_start) {
                continue;
            }
            const raw_slice = block_data[rec_start..rec_end];

            const html_owned = try decodeRecordText(allocator, raw_slice, parsed.header.is_utf16);
            defer allocator.free(html_owned);

            const trimmed_body = std.mem.trim(u8, html_owned, " \t\r\n\x00");
            if (trimmed_body.len == 0) continue;

            if (text.startsWithIgnoreCase(trimmed_body, "@@@LINK=")) {
                const target_raw = std.mem.trim(u8, trimmed_body[8..], " \t\r\n\x00");
                if (target_raw.len > 0) {
                    const target_norm = try text.normalizeKey(allocator, target_raw);
                    if (target_norm.len > 0) {
                        try pending_redirects.append(allocator, .{
                            .alias = try allocator.dupe(u8, k.key),
                            .target_norm = target_norm,
                        });
                    } else {
                        allocator.free(target_norm);
                    }
                }
                continue;
            }

            const article_id = try writer.addArticle(trimmed_body, k.key);
            try writer.addHeadword(k.key, article_id, .primary);

            const norm = try text.normalizeKey(allocator, k.key);
            if (norm.len > 0) {
                const gop = try primary_map.getOrPut(norm);
                if (gop.found_existing) {
                    allocator.free(norm);
                } else {
                    gop.value_ptr.* = article_id;
                }
            } else {
                allocator.free(norm);
            }
        }
    }

    // Resolve @@@LINK redirects to existing articles
    for (pending_redirects.items) |redir| {
        if (primary_map.get(redir.target_norm)) |art_id| {
            try writer.addHeadword(redir.alias, art_id, .alias);
        }
    }

    // Auto-detect or load companion `.mdd` resource bundle
    var auto_mdd: ?[]u8 = null;
    defer if (auto_mdd) |p| allocator.free(p);
    const effective_mdd: ?[]const u8 = blk: {
        if (mdd_path_opt) |p| {
            if (p.len > 0 and fs_util.fileExists(allocator, p)) break :blk p;
        }
        const sibling = try fs_util.replaceExtension(allocator, mdx_path, ".mdd");
        if (fs_util.fileExists(allocator, sibling)) {
            auto_mdd = sibling;
            break :blk sibling;
        }
        allocator.free(sibling);
        break :blk null;
    };

    if (effective_mdd) |mdd_path| {
        try importMddResources(allocator, mdd_path, &writer);
    }

    // Auto-detect or load standalone companion `.css` file (if not already in `.mdd`)
    var auto_css: ?[]u8 = null;
    defer if (auto_css) |p| allocator.free(p);
    const effective_css: ?[]const u8 = blk: {
        if (css_path_opt) |p| {
            if (p.len > 0 and fs_util.fileExists(allocator, p)) break :blk p;
        }
        const sibling = try fs_util.replaceExtension(allocator, mdx_path, ".css");
        if (fs_util.fileExists(allocator, sibling)) {
            auto_css = sibling;
            break :blk sibling;
        }
        allocator.free(sibling);
        break :blk null;
    };

    if (effective_css) |css_path| {
        const css_bytes = try fs_util.readFileAlloc(allocator, css_path, 16 * 1024 * 1024);
        defer allocator.free(css_bytes);
        const css_name = std.fs.path.basename(css_path);
        try writer.addResource(css_name, "text/css", css_bytes);
    }

    const fallback_title = fs_util.fileStem(mdx_path);
    const title = if (parsed.header.title.len > 0) parsed.header.title else fallback_title;
    const short_title = text.makeShortTitle(title, 24);

    try writer.finish(dict_id, title, short_title, parsed.header.description, "mdict");
}

fn importMddResources(allocator: Allocator, mdd_path: []const u8, writer: *dict_db.Writer) !void {
    const mdd_bytes = try fs_util.readFileAlloc(allocator, mdd_path, 512 * 1024 * 1024);
    defer allocator.free(mdd_bytes);

    var parsed = try parseMdict(allocator, mdd_bytes, true);
    defer parsed.deinit(allocator);

    var file_pos: usize = parsed.record_data_offset;
    var decomp_offset: u64 = 0;
    var key_idx: usize = 0;

    for (parsed.record_blocks) |rb| {
        const comp_len: usize = @intCast(rb.comp_size);
        if (file_pos + comp_len > mdd_bytes.len) return error.CorruptMdictFile;
        const block_raw = mdd_bytes[file_pos .. file_pos + comp_len];
        file_pos += comp_len;

        const block_data = try decompressBlock(allocator, block_raw, @intCast(rb.decomp_size));
        defer allocator.free(block_data);

        const block_start = decomp_offset;
        const block_end = block_start + block_data.len;
        decomp_offset = block_end;

        while (key_idx < parsed.keys.len) {
            const k = parsed.keys[key_idx];
            if (k.record_offset >= block_end) break;

            const rec_start: usize = @intCast(k.record_offset - block_start);
            const rec_end: usize = blk: {
                if (key_idx + 1 < parsed.keys.len) {
                    const next_off = parsed.keys[key_idx + 1].record_offset;
                    if (next_off <= block_end and next_off >= k.record_offset) {
                        break :blk @intCast(next_off - block_start);
                    }
                }
                break :blk block_data.len;
            };
            key_idx += 1;

            if (rec_start >= block_data.len or rec_end > block_data.len or rec_end < rec_start) continue;
            try writer.addResource(k.key, null, block_data[rec_start..rec_end]);
        }
    }
}

fn parseMdict(allocator: Allocator, data: []const u8, is_mdd: bool) !ParsedMdict {
    if (data.len < 12) return error.InvalidMdictHeader;
    var pos: usize = 0;

    const header_len: usize = std.mem.readInt(u32, data[pos..][0..4], .big);
    pos += 4;
    if (pos + header_len + 4 > data.len) return error.InvalidMdictHeader;

    const header_utf16 = data[pos .. pos + header_len];
    pos += header_len;
    // Skip 4-byte header Adler32 checksum
    pos += 4;

    const header_utf8 = try utf16LeToUtf8(allocator, header_utf16);
    defer allocator.free(header_utf8);

    var header = try parseHeaderXml(allocator, header_utf8, is_mdd);
    errdefer header.deinit(allocator);

    if ((header.encrypted & 1) != 0) return error.UnsupportedEncryption;

    const is_v2 = header.version >= 2.0;
    const num_width: usize = if (is_v2) 8 else 4;

    // Key section header
    const key_header_bytes: usize = if (is_v2) 40 else 16;
    if (pos + key_header_bytes > data.len) return error.CorruptMdictFile;

    const num_key_blocks = readVarUint(data, &pos, num_width);
    const num_entries = readVarUint(data, &pos, num_width);
    const key_index_decomp_size: u64 = if (is_v2) readVarUint(data, &pos, num_width) else 0;
    const key_index_comp_size = readVarUint(data, &pos, num_width);
    const key_blocks_total_size = readVarUint(data, &pos, num_width);

    // v2 has a 4-byte Adler32 checksum after the key section header
    if (is_v2) {
        if (pos + 4 > data.len) return error.CorruptMdictFile;
        pos += 4;
    }

    // Key block info (index)
    const ki_comp_len: usize = @intCast(key_index_comp_size);
    if (pos + ki_comp_len > data.len) return error.CorruptMdictFile;
    const raw_key_index = data[pos .. pos + ki_comp_len];
    pos += ki_comp_len;

    const key_index_bytes = blk: {
        if (is_v2) {
            if ((header.encrypted & 2) != 0) {
                if (raw_key_index.len < 8) return error.CorruptMdictFile;
                const copy = try allocator.dupe(u8, raw_key_index);
                defer allocator.free(copy);
                var key_material: [8]u8 = undefined;
                @memcpy(key_material[0..4], copy[4..8]);
                @memcpy(key_material[4..8], &[_]u8{ 0x95, 0x36, 0x00, 0x00 });
                const key = ripemd128.hash(&key_material);
                fastDecrypt(copy[8..], &key);
                break :blk try decompressBlock(allocator, copy, @intCast(key_index_decomp_size));
            } else {
                break :blk try decompressBlock(allocator, raw_key_index, @intCast(key_index_decomp_size));
            }
        } else {
            break :blk try allocator.dupe(u8, raw_key_index);
        }
    };
    defer allocator.free(key_index_bytes);

    // Parse key block info table
    const KeyBlockInfo = struct { comp_size: u64, decomp_size: u64 };
    var kb_infos = try allocator.alloc(KeyBlockInfo, @intCast(num_key_blocks));
    defer allocator.free(kb_infos);

    var ki_pos: usize = 0;
    const char_width: usize = if (header.is_utf16) 2 else 1;
    const term_width: usize = if (is_v2) char_width else 0;

    for (0..@intCast(num_key_blocks)) |b| {
        if (ki_pos + num_width > key_index_bytes.len) return error.CorruptMdictFile;
        _ = readVarUint(key_index_bytes, &ki_pos, num_width); // entries in block

        // first key text
        const first_len: usize = if (is_v2) blk: {
            if (ki_pos + 2 > key_index_bytes.len) return error.CorruptMdictFile;
            const v = std.mem.readInt(u16, key_index_bytes[ki_pos..][0..2], .big);
            ki_pos += 2;
            break :blk v;
        } else blk: {
            if (ki_pos + 1 > key_index_bytes.len) return error.CorruptMdictFile;
            const v = key_index_bytes[ki_pos];
            ki_pos += 1;
            break :blk v;
        };
        ki_pos += first_len * char_width + term_width;

        // last key text
        const last_len: usize = if (is_v2) blk: {
            if (ki_pos + 2 > key_index_bytes.len) return error.CorruptMdictFile;
            const v = std.mem.readInt(u16, key_index_bytes[ki_pos..][0..2], .big);
            ki_pos += 2;
            break :blk v;
        } else blk: {
            if (ki_pos + 1 > key_index_bytes.len) return error.CorruptMdictFile;
            const v = key_index_bytes[ki_pos];
            ki_pos += 1;
            break :blk v;
        };
        ki_pos += last_len * char_width + term_width;

        if (ki_pos + num_width * 2 > key_index_bytes.len) return error.CorruptMdictFile;
        kb_infos[b] = .{
            .comp_size = readVarUint(key_index_bytes, &ki_pos, num_width),
            .decomp_size = readVarUint(key_index_bytes, &ki_pos, num_width),
        };
    }

    // Parse all key blocks
    const kb_section_start = pos;
    if (kb_section_start + @as(usize, @intCast(key_blocks_total_size)) > data.len) {
        return error.CorruptMdictFile;
    }

    var keys: std.ArrayList(KeyEntry) = .empty;
    errdefer {
        for (keys.items) |k| allocator.free(k.key);
        keys.deinit(allocator);
    }
    try keys.ensureTotalCapacity(allocator, @intCast(num_entries));

    for (kb_infos) |kb| {
        const comp_len: usize = @intCast(kb.comp_size);
        if (pos + comp_len > data.len) return error.CorruptMdictFile;
        const block_raw = data[pos .. pos + comp_len];
        pos += comp_len;

        const block = try decompressBlock(allocator, block_raw, @intCast(kb.decomp_size));
        defer allocator.free(block);

        var bp: usize = 0;
        while (bp + num_width < block.len) {
            const rec_offset = readVarUint(block, &bp, num_width);
            const key_utf8 = if (header.is_utf16) blk: {
                const start = bp;
                while (bp + 1 < block.len) : (bp += 2) {
                    if (block[bp] == 0 and block[bp + 1] == 0) break;
                }
                const slice = block[start..bp];
                if (bp + 2 <= block.len) bp += 2;
                break :blk try utf16LeToUtf8(allocator, slice);
            } else blk: {
                const start = bp;
                while (bp < block.len and block[bp] != 0) : (bp += 1) {}
                const slice = block[start..bp];
                if (bp < block.len) bp += 1;
                break :blk try allocator.dupe(u8, slice);
            };
            try keys.append(allocator, .{
                .record_offset = rec_offset,
                .key = key_utf8,
            });
        }
    }

    // Ensure position is aligned with end of key blocks section
    pos = kb_section_start + @as(usize, @intCast(key_blocks_total_size));

    // Record section header
    if (pos + num_width * 4 > data.len) return error.CorruptMdictFile;
    const num_rec_blocks = readVarUint(data, &pos, num_width);
    _ = readVarUint(data, &pos, num_width); // num_entries
    const rec_index_size = readVarUint(data, &pos, num_width);
    _ = readVarUint(data, &pos, num_width); // record_blocks_total_size

    const rec_index_start = pos;
    var rec_blocks = try allocator.alloc(RecordBlockInfo, @intCast(num_rec_blocks));
    errdefer allocator.free(rec_blocks);

    for (0..@intCast(num_rec_blocks)) |i| {
        if (pos + num_width * 2 > data.len) return error.CorruptMdictFile;
        rec_blocks[i] = .{
            .comp_size = readVarUint(data, &pos, num_width),
            .decomp_size = readVarUint(data, &pos, num_width),
        };
    }

    pos = rec_index_start + @as(usize, @intCast(rec_index_size));

    return .{
        .header = header,
        .keys = try keys.toOwnedSlice(allocator),
        .record_blocks = rec_blocks,
        .record_data_offset = pos,
    };
}

fn parseHeaderXml(allocator: Allocator, xml: []const u8, is_mdd: bool) !MdictHeader {
    var version: f32 = 2.0;
    if (findXmlAttr(xml, "GeneratedByEngineVersion")) |v_str| {
        version = std.fmt.parseFloat(f32, v_str) catch 2.0;
    }

    var encrypted: u8 = 0;
    if (findXmlAttr(xml, "Encrypted")) |e_str| {
        if (std.ascii.eqlIgnoreCase(e_str, "yes")) {
            encrypted = 1;
        } else if (std.ascii.eqlIgnoreCase(e_str, "no") or e_str.len == 0) {
            encrypted = 0;
        } else {
            encrypted = std.fmt.parseInt(u8, e_str, 10) catch 0;
        }
    }

    var is_utf16 = is_mdd;
    if (!is_mdd) {
        if (findXmlAttr(xml, "Encoding")) |enc| {
            if (text.startsWithIgnoreCase(enc, "utf-16") or text.startsWithIgnoreCase(enc, "utf16")) {
                is_utf16 = true;
            }
        }
    }

    const raw_title = findXmlAttr(xml, "Title") orelse "";
    const decoded_title = try text.decodeXmlEntities(allocator, raw_title);
    defer allocator.free(decoded_title);
    const clean_title = try text.stripHtmlTags(allocator, decoded_title);
    errdefer allocator.free(clean_title);

    const raw_desc = findXmlAttr(xml, "Description") orelse "";
    const decoded_desc = try text.decodeXmlEntities(allocator, raw_desc);
    defer allocator.free(decoded_desc);
    const clean_desc = try text.stripHtmlTags(allocator, decoded_desc);
    errdefer allocator.free(clean_desc);

    return .{
        .version = version,
        .encrypted = encrypted,
        .is_utf16 = is_utf16,
        .title = clean_title,
        .description = clean_desc,
    };
}

fn findXmlAttr(xml: []const u8, name: []const u8) ?[]const u8 {
    var i: usize = 0;
    while (i + name.len + 2 < xml.len) : (i += 1) {
        if (std.mem.eql(u8, xml[i .. i + name.len], name) and
            xml[i + name.len] == '=' and
            xml[i + name.len + 1] == '"')
        {
            if (i > 0 and std.ascii.isAlphanumeric(xml[i - 1])) continue;
            const start = i + name.len + 2;
            const end = std.mem.indexOfScalarPos(u8, xml, start, '"') orelse return null;
            return xml[start..end];
        }
    }
    return null;
}

fn readVarUint(data: []const u8, pos: *usize, width: usize) u64 {
    if (width == 8) {
        const v = std.mem.readInt(u64, data[pos.*..][0..8], .big);
        pos.* += 8;
        return v;
    } else {
        const v = std.mem.readInt(u32, data[pos.*..][0..4], .big);
        pos.* += 4;
        return v;
    }
}

fn fastDecrypt(buf: []u8, key: []const u8) void {
    var previous: u8 = 0x36;
    for (buf, 0..) |*b, i| {
        const orig = b.*;
        var t: u8 = (orig >> 4) | (orig << 4);
        t = t ^ previous ^ @as(u8, @truncate(i)) ^ key[i % key.len];
        previous = orig;
        b.* = t;
    }
}

fn decompressBlock(allocator: Allocator, block: []const u8, expected_decomp_len: usize) ![]u8 {
    if (block.len < 8) return error.CorruptMdictFile;
    const comp_type = block[0];
    const payload = block[8..];
    return switch (comp_type) {
        0 => try allocator.dupe(u8, payload),
        1 => try compress.lzo1xDecompress(allocator, payload, expected_decomp_len),
        2 => try compress.zlibDecompress(allocator, payload),
        else => error.UnsupportedCompression,
    };
}

fn decodeRecordText(allocator: Allocator, raw: []const u8, is_utf16: bool) ![]u8 {
    if (is_utf16) {
        return utf16LeToUtf8(allocator, raw);
    }
    // Strip trailing NUL bytes
    var end = raw.len;
    while (end > 0 and raw[end - 1] == 0) : (end -= 1) {}
    return allocator.dupe(u8, raw[0..end]);
}

fn utf16LeToUtf8(allocator: Allocator, bytes: []const u8) ![]u8 {
    const unit_count = bytes.len / 2;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, unit_count);

    var i: usize = 0;
    while (i < unit_count) : (i += 1) {
        const u = std.mem.readInt(u16, bytes[i * 2 ..][0..2], .little);
        if (u == 0) continue;
        var cp: u21 = u;
        if (u >= 0xD800 and u <= 0xDBFF and i + 1 < unit_count) {
            const low = std.mem.readInt(u16, bytes[(i + 1) * 2 ..][0..2], .little);
            if (low >= 0xDC00 and low <= 0xDFFF) {
                cp = 0x10000 + ((@as(u21, u - 0xD800) << 10) | @as(u21, low - 0xDC00));
                i += 1;
            }
        }
        var buf: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(cp, &buf) catch continue;
        try out.appendSlice(allocator, buf[0..n]);
    }
    return try out.toOwnedSlice(allocator);
}

test "mdict header xml parsing" {
    const gpa = std.testing.allocator;
    const xml =
        \\<Dictionary GeneratedByEngineVersion="2.0" Encrypted="No" Encoding="UTF-8" Title="Webster&#x27;s 1913" Description="&lt;b&gt;Desc&lt;/b&gt;" />
    ;
    var h = try parseHeaderXml(gpa, xml, false);
    defer h.deinit(gpa);
    try std.testing.expectEqual(@as(f32, 2.0), h.version);
    try std.testing.expectEqual(@as(u8, 0), h.encrypted);
    try std.testing.expect(!h.is_utf16);
    try std.testing.expectEqualStrings("Webster's 1913", h.title);
    try std.testing.expectEqualStrings("Desc", h.description);
}
