const std = @import("std");
const Allocator = std.mem.Allocator;
const flate = std.compress.flate;
const lzma2 = std.compress.lzma2;

pub const Error = error{
    DecompressionFailed,
    DecompressedTooLarge,
    CompressionFailed,
    CorruptLzoStream,
    OutOfMemory,
};

pub const DEFAULT_MAX_DECOMPRESSED_BYTES: usize = 512 * 1024 * 1024;

/// Compress `input` into a zlib (RFC 1950) stream. Caller owns the returned slice.
pub fn zlibCompress(allocator: Allocator, input: []const u8) Error![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();
    try out.ensureUnusedCapacity(64);

    const window = try allocator.alloc(u8, flate.max_window_len);
    defer allocator.free(window);

    var comp = flate.Compress.init(&out.writer, window, .zlib, .level_4) catch
        return error.CompressionFailed;
    comp.writer.writeAll(input) catch return error.CompressionFailed;
    comp.finish() catch return error.CompressionFailed;

    return try out.toOwnedSlice();
}

/// Decompress a zlib (RFC 1950) stream. Caller owns the returned slice.
pub fn zlibDecompress(allocator: Allocator, compressed: []const u8) Error![]u8 {
    var in_reader: std.Io.Reader = .fixed(compressed);
    var out: std.Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();

    const window = try allocator.alloc(u8, flate.max_window_len);
    defer allocator.free(window);

    var dec = flate.Decompress.init(&in_reader, .zlib, window);
    _ = dec.reader.streamRemaining(&out.writer) catch return error.DecompressionFailed;

    return try out.toOwnedSlice();
}

/// Compress `input` into a gzip (RFC 1952) stream. Caller owns the returned slice.
pub fn gzipCompress(allocator: Allocator, input: []const u8) Error![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();
    try out.ensureUnusedCapacity(64);

    const window = try allocator.alloc(u8, flate.max_window_len);
    defer allocator.free(window);

    var comp = flate.Compress.init(&out.writer, window, .gzip, .level_4) catch
        return error.CompressionFailed;
    comp.writer.writeAll(input) catch return error.CompressionFailed;
    comp.finish() catch return error.CompressionFailed;

    return try out.toOwnedSlice();
}

/// Decompress a gzip (RFC 1952) or dictzip (`.dict.dz`) stream with a default size limit.
/// Caller owns the returned slice.
pub fn gzipDecompress(allocator: Allocator, compressed: []const u8) Error![]u8 {
    return gzipDecompressBounded(allocator, compressed, DEFAULT_MAX_DECOMPRESSED_BYTES);
}

/// Decompress a gzip (RFC 1952) or dictzip (`.dict.dz`) stream, rejecting outputs larger than `max_bytes`.
/// Caller owns the returned slice.
pub fn gzipDecompressBounded(allocator: Allocator, compressed: []const u8, max_bytes: usize) Error![]u8 {
    var in_reader: std.Io.Reader = .fixed(compressed);
    var out: std.Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();

    const window = try allocator.alloc(u8, flate.max_window_len);
    defer allocator.free(window);

    var dec = flate.Decompress.init(&in_reader, .gzip, window);
    var chunk: [16 * 1024]u8 = undefined;
    while (true) {
        const n = dec.reader.readSliceShort(&chunk) catch return error.DecompressionFailed;
        if (n == 0) break;
        if (n > max_bytes - out.written().len) return error.DecompressedTooLarge;
        out.writer.writeAll(chunk[0..n]) catch return error.OutOfMemory;
    }

    return try out.toOwnedSlice();
}

/// Decompress a raw LZMA2 stream (used by Slob `.slob` files). Caller owns the returned slice.
pub fn lzma2Decompress(allocator: Allocator, compressed: []const u8) Error![]u8 {
    var decode = lzma2.Decode.init(allocator) catch return error.OutOfMemory;
    defer decode.deinit(allocator);

    var in_reader: std.Io.Reader = .fixed(compressed);
    var out: std.Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();

    _ = decode.decompress(&in_reader, &out) catch return error.DecompressionFailed;
    return try out.toOwnedSlice();
}

/// Decompress an LZO1X stream (occasionally used in older MDict files).
/// `expected_len` is the uncompressed size from the MDict block header.
pub fn lzo1xDecompress(allocator: Allocator, src: []const u8, expected_len: usize) Error![]u8 {
    if (src.len == 0) return error.CorruptLzoStream;
    var out = try allocator.alloc(u8, expected_len);
    errdefer allocator.free(out);

    var ip: usize = 0;
    var op: usize = 0;
    var t: usize = 0;

    if (src[ip] > 17) {
        t = @as(usize, src[ip]) - 17;
        ip += 1;
        if (t < 4) {
            if (ip + t > src.len or op + t > out.len) return error.CorruptLzoStream;
            @memcpy(out[op .. op + t], src[ip .. ip + t]);
            ip += t;
            op += t;
            t = 0;
        } else {
            if (ip + t > src.len or op + t > out.len) return error.CorruptLzoStream;
            @memcpy(out[op .. op + t], src[ip .. ip + t]);
            ip += t;
            op += t;
            // first_literal_run
            if (ip >= src.len) return error.CorruptLzoStream;
            t = src[ip];
            ip += 1;
            if (t >= 16) {
                // fall straight into match handling below
            } else {
                // M1 match
                if (ip >= src.len) return error.CorruptLzoStream;
                const dist = 1 + 0x0800 + (t >> 2) + (@as(usize, src[ip]) << 2);
                ip += 1;
                if (dist > op or op + 3 > out.len) return error.CorruptLzoStream;
                for (0..3) |_| {
                    out[op] = out[op - dist];
                    op += 1;
                }
                t = src[ip - 2] & 3;
                if (ip + t > src.len or op + t > out.len) return error.CorruptLzoStream;
                @memcpy(out[op .. op + t], src[ip .. ip + t]);
                ip += t;
                op += t;
                t = 0;
            }
        }
    }

    while (true) {
        if (t == 0) {
            if (ip >= src.len) return error.CorruptLzoStream;
            t = src[ip];
            ip += 1;
        }
        if (t < 16) {
            if (t == 0) {
                while (ip < src.len and src[ip] == 0) {
                    t += 255;
                    ip += 1;
                }
                if (ip >= src.len) return error.CorruptLzoStream;
                t += 15 + @as(usize, src[ip]);
                ip += 1;
            }
            const lit_len = t + 3;
            if (ip + lit_len > src.len or op + lit_len > out.len) return error.CorruptLzoStream;
            @memcpy(out[op .. op + lit_len], src[ip .. ip + lit_len]);
            ip += lit_len;
            op += lit_len;

            if (ip >= src.len) return error.CorruptLzoStream;
            t = src[ip];
            ip += 1;
            if (t < 16) {
                if (ip >= src.len) return error.CorruptLzoStream;
                const dist = 1 + 0x0800 + (t >> 2) + (@as(usize, src[ip]) << 2);
                ip += 1;
                if (dist > op or op + 3 > out.len) return error.CorruptLzoStream;
                for (0..3) |_| {
                    out[op] = out[op - dist];
                    op += 1;
                }
                const tail = src[ip - 2] & 3;
                if (ip + tail > src.len or op + tail > out.len) return error.CorruptLzoStream;
                @memcpy(out[op .. op + tail], src[ip .. ip + tail]);
                ip += tail;
                op += tail;
                t = 0;
                continue;
            }
        }

        // Match loop
        while (true) {
            var m_len: usize = 0;
            var dist: usize = 0;
            var next_lit: usize = 0;

            if (t >= 64) {
                if (ip >= src.len) return error.CorruptLzoStream;
                dist = 1 + ((t >> 2) & 7) + (@as(usize, src[ip]) << 3);
                ip += 1;
                m_len = (t >> 5) - 1 + 2;
                next_lit = t & 3;
            } else if (t >= 32) {
                m_len = t & 31;
                if (m_len == 0) {
                    while (ip < src.len and src[ip] == 0) {
                        m_len += 255;
                        ip += 1;
                    }
                    if (ip >= src.len) return error.CorruptLzoStream;
                    m_len += 31 + @as(usize, src[ip]);
                    ip += 1;
                }
                m_len += 2;
                if (ip + 2 > src.len) return error.CorruptLzoStream;
                const lo = src[ip];
                const hi = src[ip + 1];
                ip += 2;
                dist = 1 + (lo >> 2) + (@as(usize, hi) << 6);
                next_lit = lo & 3;
            } else if (t >= 16) {
                dist = (t & 8) << 11;
                m_len = t & 7;
                if (m_len == 0) {
                    while (ip < src.len and src[ip] == 0) {
                        m_len += 255;
                        ip += 1;
                    }
                    if (ip >= src.len) return error.CorruptLzoStream;
                    m_len += 7 + @as(usize, src[ip]);
                    ip += 1;
                }
                m_len += 2;
                if (ip + 2 > src.len) return error.CorruptLzoStream;
                const lo = src[ip];
                const hi = src[ip + 1];
                ip += 2;
                dist += (lo >> 2) + (@as(usize, hi) << 6);
                if (dist == 0) {
                    // End of stream marker
                    if (op != expected_len) {
                        return allocator.realloc(out, op) catch error.OutOfMemory;
                    }
                    return out;
                }
                dist += 0x4000;
                next_lit = lo & 3;
            } else {
                if (ip >= src.len) return error.CorruptLzoStream;
                dist = 1 + (t >> 2) + (@as(usize, src[ip]) << 2);
                ip += 1;
                m_len = 2;
                next_lit = t & 3;
            }

            if (dist > op or op + m_len > out.len) return error.CorruptLzoStream;
            for (0..m_len) |_| {
                out[op] = out[op - dist];
                op += 1;
            }

            if (next_lit > 0) {
                if (ip + next_lit > src.len or op + next_lit > out.len) return error.CorruptLzoStream;
                @memcpy(out[op .. op + next_lit], src[ip .. ip + next_lit]);
                ip += next_lit;
                op += next_lit;
                if (ip >= src.len) return error.CorruptLzoStream;
                t = src[ip];
                ip += 1;
            } else {
                t = 0;
                break;
            }
        }
    }
}

test "zlib compress and decompress round-trip" {
    const gpa = std.testing.allocator;
    const unit = "<div class=\"entry\"><h1>Abaft</h1><p>Toward the stern; aft; astern.</p></div>";
    const sample = unit ++ unit ++ unit ++ unit ++ unit ++ unit ++ unit ++ unit;

    const compressed = try zlibCompress(gpa, sample);
    defer gpa.free(compressed);
    try std.testing.expect(compressed.len < sample.len);

    const restored = try zlibDecompress(gpa, compressed);
    defer gpa.free(restored);
    try std.testing.expectEqualStrings(sample, restored);
}

test "lzma2 decompress" {
    const gpa = std.testing.allocator;
    const compressed = &[_]u8{ 0x01, 0x00, 0x05, 'H', 'e', 'l', 'l', 'o', '\n', 0x00 };
    const restored = try lzma2Decompress(gpa, compressed);
    defer gpa.free(restored);
    try std.testing.expectEqualStrings("Hello\n", restored);
}

test "gzip compress and decompress round-trip" {
    const gpa = std.testing.allocator;
    const sample = "StarDict dictzip test payload with repeated text text text text.";
    const compressed = try gzipCompress(gpa, sample);
    defer gpa.free(compressed);
    try std.testing.expectEqual(@as(u8, 0x1f), compressed[0]);
    try std.testing.expectEqual(@as(u8, 0x8b), compressed[1]);

    const restored = try gzipDecompress(gpa, compressed);
    defer gpa.free(restored);
    try std.testing.expectEqualStrings(sample, restored);
}

test "gzipDecompressBounded enforces max_bytes limit" {
    const gpa = std.testing.allocator;
    const payload = try gpa.alloc(u8, 64 * 1024);
    defer gpa.free(payload);
    @memset(payload, 'A');

    const compressed = try gzipCompress(gpa, payload);
    defer gpa.free(compressed);
    // Highly compressible payload: compressed size is tiny compared to 64 KiB
    try std.testing.expect(compressed.len < 1024);

    // Rejects when decompressed output exceeds max_bytes
    try std.testing.expectError(
        error.DecompressedTooLarge,
        gzipDecompressBounded(gpa, compressed, 4096),
    );
    try std.testing.expectError(
        error.DecompressedTooLarge,
        gzipDecompressBounded(gpa, compressed, payload.len - 1),
    );

    // Succeeds when max_bytes matches exact decompressed length
    const exact = try gzipDecompressBounded(gpa, compressed, payload.len);
    defer gpa.free(exact);
    try std.testing.expectEqualSlices(u8, payload, exact);
}
