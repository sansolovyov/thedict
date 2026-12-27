const std = @import("std");

/// Pure Zig implementation of RIPEMD-128 (used for MDict v2 key-index decryption).
pub fn hash(data: []const u8) [16]u8 {
    var h0: u32 = 0x67452301;
    var h1: u32 = 0xEFCDAB89;
    var h2: u32 = 0x98BADCFE;
    var h3: u32 = 0x10325476;

    const bit_len: u64 = @as(u64, data.len) * 8;
    var offset: usize = 0;
    while (offset + 64 <= data.len) : (offset += 64) {
        compress(&h0, &h1, &h2, &h3, data[offset..][0..64]);
    }

    var tail: [128]u8 = @splat(0);
    const rem = data.len - offset;
    @memcpy(tail[0..rem], data[offset..]);
    tail[rem] = 0x80;

    const pad_len: usize = if (rem < 56) 64 else 128;
    std.mem.writeInt(u64, tail[pad_len - 8 ..][0..8], bit_len, .little);
    compress(&h0, &h1, &h2, &h3, tail[0..64]);
    if (pad_len == 128) {
        compress(&h0, &h1, &h2, &h3, tail[64..128]);
    }

    var out: [16]u8 = undefined;
    std.mem.writeInt(u32, out[0..4], h0, .little);
    std.mem.writeInt(u32, out[4..8], h1, .little);
    std.mem.writeInt(u32, out[8..12], h2, .little);
    std.mem.writeInt(u32, out[12..16], h3, .little);
    return out;
}

inline fn rotl(x: u32, n: u5) u32 {
    return std.math.rotl(u32, x, n);
}

inline fn f(j: usize, x: u32, y: u32, z: u32) u32 {
    return if (j < 16)
        x ^ y ^ z
    else if (j < 32)
        (x & y) | (~x & z)
    else if (j < 48)
        (x | ~y) ^ z
    else
        (x & z) | (y & ~z);
}

const r_left = [64]usize{
    0,  1,  2,  3,  4,  5,  6,  7,  8,  9,  10, 11, 12, 13, 14, 15,
    7,  4,  13, 1,  10, 6,  15, 3,  12, 0,  9,  5,  2,  14, 11, 8,
    3,  10, 14, 4,  9,  15, 8,  1,  2,  7,  0,  6,  13, 11, 5,  12,
    1,  9,  11, 10, 0,  8,  12, 4,  13, 3,  7,  15, 14, 5,  6,  2,
};

const r_right = [64]usize{
    5,  14, 7,  0,  9,  2,  11, 4,  13, 6,  15, 8,  1,  10, 3,  12,
    6,  11, 3,  7,  0,  13, 5,  10, 14, 15, 8,  12, 4,  9,  1,  2,
    15, 5,  1,  3,  7,  14, 6,  9,  11, 8,  12, 2,  10, 0,  4,  13,
    8,  6,  4,  1,  3,  11, 15, 0,  5,  12, 2,  13, 9,  7,  10, 14,
};

const s_left = [64]u5{
    11, 14, 15, 12, 5,  8,  7,  9,  11, 13, 14, 15, 6,  7,  9,  8,
    7,  6,  8,  13, 11, 9,  7,  15, 7,  12, 15, 9,  11, 7,  13, 12,
    11, 13, 6,  7,  14, 9,  13, 15, 14, 8,  13, 6,  5,  12, 7,  5,
    11, 12, 14, 15, 14, 15, 9,  8,  9,  14, 5,  6,  8,  6,  5,  12,
};

const s_right = [64]u5{
    8,  9,  9,  11, 13, 15, 15, 5,  7,  7,  8,  11, 14, 14, 12, 6,
    9,  13, 15, 7,  12, 8,  9,  11, 7,  7,  12, 7,  6,  15, 13, 11,
    9,  7,  15, 11, 8,  6,  6,  14, 12, 13, 5,  14, 13, 13, 7,  5,
    15, 5,  8,  11, 14, 14, 6,  14, 6,  9,  12, 9,  12, 5,  15, 8,
};

const k_left = [4]u32{ 0x00000000, 0x5A827999, 0x6ED9EBA1, 0x8F1BBCDC };
const k_right = [4]u32{ 0x50A28BE6, 0x5C4DD124, 0x6D703EF3, 0x00000000 };

fn compress(h0: *u32, h1: *u32, h2: *u32, h3: *u32, block: *const [64]u8) void {
    var x: [16]u32 = undefined;
    for (0..16) |i| {
        x[i] = std.mem.readInt(u32, block[i * 4 ..][0..4], .little);
    }

    var al = h0.*;
    var bl = h1.*;
    var cl = h2.*;
    var dl = h3.*;

    var ar = h0.*;
    var br = h1.*;
    var cr = h2.*;
    var dr = h3.*;

    for (0..64) |j| {
        const tl = rotl(al +% f(j, bl, cl, dl) +% x[r_left[j]] +% k_left[j / 16], s_left[j]);
        al = dl;
        dl = cl;
        cl = bl;
        bl = tl;

        const tr = rotl(ar +% f(63 - j, br, cr, dr) +% x[r_right[j]] +% k_right[j / 16], s_right[j]);
        ar = dr;
        dr = cr;
        cr = br;
        br = tr;
    }

    const t = h1.* +% cl +% dr;
    h1.* = h2.* +% dl +% ar;
    h2.* = h3.* +% al +% br;
    h3.* = h0.* +% bl +% cr;
    h0.* = t;
}

test "ripemd128 standard test vectors" {
    const h_empty = hash("");
    try std.testing.expectEqualStrings(
        "cdf26213a150dc3ecb610f18f6b38b46",
        &std.fmt.bytesToHex(h_empty, .lower),
    );
    const h_abc = hash("abc");
    try std.testing.expectEqualStrings(
        "c14a12199c66e4ba84636b0f69144c77",
        &std.fmt.bytesToHex(h_abc, .lower),
    );
}
