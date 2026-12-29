const std = @import("std");
const Allocator = std.mem.Allocator;

const c = struct {
    pub const FILE = opaque {};
    pub extern "c" fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*FILE;
    pub extern "c" fn fclose(stream: *FILE) c_int;
    pub extern "c" fn fread(ptr: [*]u8, size: usize, nmemb: usize, stream: *FILE) usize;
    pub extern "c" fn fwrite(ptr: [*]const u8, size: usize, nmemb: usize, stream: *FILE) usize;
    pub extern "c" fn fseek(stream: *FILE, offset: c_long, whence: c_int) c_int;
    pub extern "c" fn ftell(stream: *FILE) c_long;
    pub extern "c" fn unlink(path: [*:0]const u8) c_int;
    pub extern "c" fn rmdir(path: [*:0]const u8) c_int;
    pub extern "c" fn mkdir(path: [*:0]const u8, mode: u32) c_int;
    pub extern "c" fn symlink(target: [*:0]const u8, linkpath: [*:0]const u8) c_int;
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

pub fn monotonicMillis() i64 {
    var ts: std.c.timespec = undefined;
    if (std.c.clock_gettime(std.c.CLOCK.MONOTONIC, &ts) == 0) {
        return @as(i64, @intCast(ts.sec)) * 1000 + @divTrunc(@as(i64, @intCast(ts.nsec)), 1_000_000);
    }
    return c.time(null) * 1000;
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

pub fn removeDir(allocator: Allocator, path: []const u8) void {
    const zpath = dupeZ(allocator, path) catch return;
    defer allocator.free(zpath);
    _ = c.rmdir(zpath.ptr);
}

/// Write `data` to `path`, creating or truncating the file.
pub fn writeFile(allocator: Allocator, path: []const u8, data: []const u8) Error!void {
    const zpath = try dupeZ(allocator, path);
    defer allocator.free(zpath);

    const f = c.fopen(zpath.ptr, "wb") orelse return error.IoFailed;
    defer _ = c.fclose(f);

    if (data.len > 0) {
        const written = c.fwrite(data.ptr, 1, data.len, f);
        if (written != data.len) return error.IoFailed;
    }
}

pub const RelativeFile = struct {
    rel_path: []u8,
    full_path: []u8,

    pub fn deinit(self: *RelativeFile, allocator: Allocator) void {
        allocator.free(self.rel_path);
        allocator.free(self.full_path);
        self.* = undefined;
    }
};

pub const MAX_RECURSION_DEPTH: usize = 16;

/// Recursively list all regular files under `root_dir`, bounded to `MAX_RECURSION_DEPTH`.
/// Returns an empty slice if `root_dir` does not exist or cannot be opened as a directory.
pub fn listFilesRecursive(allocator: Allocator, root_dir: []const u8) ![]RelativeFile {
    return listFilesRecursiveMaxDepth(allocator, root_dir, MAX_RECURSION_DEPTH);
}

pub fn listFilesRecursiveMaxDepth(
    allocator: Allocator,
    root_dir: []const u8,
    max_depth: usize,
) ![]RelativeFile {
    var results: std.ArrayList(RelativeFile) = .empty;
    errdefer {
        for (results.items) |*item| item.deinit(allocator);
        results.deinit(allocator);
    }
    try collectFilesRecursive(allocator, root_dir, "", &results, 0, max_depth);
    return try results.toOwnedSlice(allocator);
}

fn collectFilesRecursive(
    allocator: Allocator,
    dir_path: []const u8,
    rel_prefix: []const u8,
    results: *std.ArrayList(RelativeFile),
    depth: usize,
    max_depth: usize,
) !void {
    if (depth > max_depth) return;

    const zdir = try dupeZ(allocator, dir_path);
    defer allocator.free(zdir);

    const dir = std.c.opendir(zdir.ptr) orelse return;
    defer _ = std.c.closedir(dir);

    while (std.c.readdir(dir)) |ent| {
        const name_ptr: [*:0]const u8 = @ptrCast(&ent.name);
        const name = std.mem.span(name_ptr);
        if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) continue;

        const child_full = try joinPath(allocator, dir_path, name);
        defer allocator.free(child_full);

        const child_rel = if (rel_prefix.len == 0)
            try allocator.dupe(u8, name)
        else
            try joinPath(allocator, rel_prefix, name);
        defer allocator.free(child_rel);

        // Try opening as directory first to avoid relying on d_type (which may be DT_UNKNOWN)
        const zchild = try dupeZ(allocator, child_full);
        defer allocator.free(zchild);
        if (std.c.opendir(zchild.ptr)) |sub| {
            _ = std.c.closedir(sub);
            if (depth < max_depth) {
                try collectFilesRecursive(allocator, child_full, child_rel, results, depth + 1, max_depth);
            }
        } else {
            try results.append(allocator, .{
                .rel_path = try allocator.dupe(u8, child_rel),
                .full_path = try allocator.dupe(u8, child_full),
            });
        }
    }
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

test "listFilesRecursive enforces recursion depth cap and survives symlink loops" {
    const gpa = std.testing.allocator;
    const base_dir = "/tmp/thedict_fs_util_depth_test";
    const d1 = base_dir ++ "/d1";
    const d2 = d1 ++ "/d2";
    const d3 = d2 ++ "/d3";
    const f0 = base_dir ++ "/root.txt";
    const f1 = d1 ++ "/l1.txt";
    const f2 = d2 ++ "/l2.txt";
    const f3 = d3 ++ "/l3.txt";
    const loop_link = d1 ++ "/loop";

    defer {
        removeFile(gpa, loop_link);
        removeFile(gpa, f3);
        removeFile(gpa, f2);
        removeFile(gpa, f1);
        removeFile(gpa, f0);
        removeDir(gpa, d3);
        removeDir(gpa, d2);
        removeDir(gpa, d1);
        removeDir(gpa, base_dir);
    }

    try mkdirAll(gpa, d3);
    try writeFile(gpa, f0, "0");
    try writeFile(gpa, f1, "1");
    try writeFile(gpa, f2, "2");
    try writeFile(gpa, f3, "3");

    // Depth cap of 1 should include root.txt (depth 0) and d1/l1.txt (depth 1),
    // but exclude d1/d2/l2.txt (depth 2) and d1/d2/d3/l3.txt (depth 3).
    {
        const files = try listFilesRecursiveMaxDepth(gpa, base_dir, 1);
        defer {
            for (files) |*rf| rf.deinit(gpa);
            gpa.free(files);
        }
        try std.testing.expectEqual(@as(usize, 2), files.len);
        var saw_root = false;
        var saw_l1 = false;
        for (files) |rf| {
            if (std.mem.eql(u8, rf.rel_path, "root.txt")) saw_root = true;
            if (std.mem.eql(u8, rf.rel_path, "d1/l1.txt")) saw_l1 = true;
            try std.testing.expect(std.mem.indexOf(u8, rf.rel_path, "l2.txt") == null);
            try std.testing.expect(std.mem.indexOf(u8, rf.rel_path, "l3.txt") == null);
        }
        try std.testing.expect(saw_root);
        try std.testing.expect(saw_l1);
    }

    // Add a cyclic symlink (d1/loop -> base_dir) and verify bounded traversal terminates cleanly.
    const ztarget = try dupeZ(gpa, base_dir);
    defer gpa.free(ztarget);
    const zlink = try dupeZ(gpa, loop_link);
    defer gpa.free(zlink);
    try std.testing.expectEqual(@as(c_int, 0), c.symlink(ztarget.ptr, zlink.ptr));

    const loop_files = try listFilesRecursiveMaxDepth(gpa, base_dir, 3);
    defer {
        for (loop_files) |*rf| rf.deinit(gpa);
        gpa.free(loop_files);
    }
    try std.testing.expect(loop_files.len > 0);
}
