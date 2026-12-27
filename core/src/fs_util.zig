const std = @import("std");
const Allocator = std.mem.Allocator;

const c = struct {
    pub const FILE = opaque {};
    pub extern "c" fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*FILE;
    pub extern "c" fn fclose(stream: *FILE) c_int;
    pub extern "c" fn fread(ptr: [*]u8, size: usize, nmemb: usize, stream: *FILE) usize;
    pub extern "c" fn fseek(stream: *FILE, offset: c_long, whence: c_int) c_int;
    pub extern "c" fn ftell(stream: *FILE) c_long;
    pub extern "c" fn unlink(path: [*:0]const u8) c_int;
    pub extern "c" fn mkdir(path: [*:0]const u8, mode: u32) c_int;
    pub extern "c" fn time(tloc: ?*i64) i64;
};

const SEEK_SET: c_int = 0;
const SEEK_END: c_int = 2;

pub const Error = error{
    FileNotFound,
    IoFailed,
    FileTooLarge,
    OutOfMemory,
};

pub fn unixTimestamp() i64 {
    return c.time(null);
}

pub fn dupeZ(allocator: Allocator, s: []const u8) Allocator.Error![:0]u8 {
    const buf = try allocator.allocSentinel(u8, s.len, 0);
    @memcpy(buf[0..s.len], s);
    return buf;
}

pub fn fileExists(allocator: Allocator, path: []const u8) bool {
    const zpath = dupeZ(allocator, path) catch return false;
    defer allocator.free(zpath);
    const f = c.fopen(zpath.ptr, "rb") orelse return false;
    _ = c.fclose(f);
    return true;
}

pub fn removeFile(allocator: Allocator, path: []const u8) void {
    const zpath = dupeZ(allocator, path) catch return;
    defer allocator.free(zpath);
    _ = c.unlink(zpath.ptr);
}

pub fn mkdirAll(allocator: Allocator, dir_path: []const u8) !void {
    if (dir_path.len == 0) return;
    var buf = try allocator.alloc(u8, dir_path.len + 1);
    defer allocator.free(buf);

    var i: usize = 0;
    while (i < dir_path.len) : (i += 1) {
        buf[i] = dir_path[i];
        if (dir_path[i] == '/' and i > 0) {
            buf[i] = 0;
            _ = c.mkdir(@ptrCast(buf.ptr), 0o755);
            buf[i] = '/';
        }
    }
    buf[dir_path.len] = 0;
    _ = c.mkdir(@ptrCast(buf.ptr), 0o755);
}

/// Read an entire file into memory. Caller owns the returned slice.
pub fn readFileAlloc(allocator: Allocator, path: []const u8, max_bytes: usize) Error![]u8 {
    const zpath = try dupeZ(allocator, path);
    defer allocator.free(zpath);

    const f = c.fopen(zpath.ptr, "rb") orelse return error.FileNotFound;
    defer _ = c.fclose(f);

    if (c.fseek(f, 0, SEEK_END) != 0) return error.IoFailed;
    const raw_len = c.ftell(f);
    if (raw_len < 0) return error.IoFailed;
    const len: usize = @intCast(raw_len);
    if (len > max_bytes) return error.FileTooLarge;
    if (c.fseek(f, 0, SEEK_SET) != 0) return error.IoFailed;

    const buf = try allocator.alloc(u8, len);
    errdefer allocator.free(buf);

    if (len > 0) {
        var total: usize = 0;
        while (total < len) {
            const n = c.fread(buf.ptr + total, 1, len - total, f);
            if (n == 0) return error.IoFailed;
            total += n;
        }
    }
    return buf;
}

/// Join two path segments with `/`. Caller owns the returned slice.
pub fn joinPath(allocator: Allocator, a: []const u8, b: []const u8) ![]u8 {
    if (a.len == 0) return allocator.dupe(u8, b);
    if (a[a.len - 1] == '/') {
        return std.fmt.allocPrint(allocator, "{s}{s}", .{ a, b });
    }
    return std.fmt.allocPrint(allocator, "{s}/{s}", .{ a, b });
}

/// Return the base filename without directory or last extension.
pub fn fileStem(path: []const u8) []const u8 {
    const base = std.fs.path.basename(path);
    if (std.mem.lastIndexOfScalar(u8, base, '.')) |dot| {
        if (dot > 0) return base[0..dot];
    }
    return base;
}

/// Replace the extension of `path` with `new_ext` (including leading dot, e.g. ".mdd").
pub fn replaceExtension(allocator: Allocator, path: []const u8, new_ext: []const u8) ![]u8 {
    const dir = std.fs.path.dirname(path);
    const stem = fileStem(path);
    if (dir) |d| {
        return std.fmt.allocPrint(allocator, "{s}/{s}{s}", .{ d, stem, new_ext });
    }
    return std.fmt.allocPrint(allocator, "{s}{s}", .{ stem, new_ext });
}
