const std = @import("std");
const Allocator = std.mem.Allocator;

pub const SQLITE_OK: c_int = 0;
pub const SQLITE_ROW: c_int = 100;
pub const SQLITE_DONE: c_int = 101;

pub const SQLITE_OPEN_READONLY: c_int = 0x00000001;
pub const SQLITE_OPEN_READWRITE: c_int = 0x00000002;
pub const SQLITE_OPEN_CREATE: c_int = 0x00000004;
pub const SQLITE_OPEN_FULLMUTEX: c_int = 0x00010000;

pub const SQLITE_NULL: c_int = 5;

// Use an opaque pointer (1-byte aligned) rather than a function pointer because
// SQLITE_TRANSIENT is sentinel `(void(*)(void*))-1`, which violates function
// pointer alignment on aarch64.
const DestructorFn = ?*const anyopaque;
const SQLITE_TRANSIENT: DestructorFn = @ptrFromInt(std.math.maxInt(usize));

pub const sqlite3 = opaque {};
pub const sqlite3_stmt = opaque {};

extern "c" fn sqlite3_open_v2(
    filename: [*:0]const u8,
    ppDb: *?*sqlite3,
    flags: c_int,
    zVfs: ?[*:0]const u8,
) c_int;
extern "c" fn sqlite3_close_v2(db: *sqlite3) c_int;
extern "c" fn sqlite3_exec(
    db: *sqlite3,
    sql: [*:0]const u8,
    callback: ?*const fn (?*anyopaque, c_int, [*c][*c]u8, [*c][*c]u8) callconv(.c) c_int,
    arg: ?*anyopaque,
    errmsg: ?*?[*]u8,
) c_int;
extern "c" fn sqlite3_free(ptr: ?*anyopaque) void;
extern "c" fn sqlite3_busy_timeout(db: *sqlite3, ms: c_int) c_int;
extern "c" fn sqlite3_errmsg(db: *sqlite3) [*:0]const u8;
extern "c" fn sqlite3_last_insert_rowid(db: *sqlite3) i64;
extern "c" fn sqlite3_changes(db: *sqlite3) c_int;

extern "c" fn sqlite3_prepare_v2(
    db: *sqlite3,
    zSql: [*]const u8,
    nByte: c_int,
    ppStmt: *?*sqlite3_stmt,
    pzTail: ?*?[*]const u8,
) c_int;
extern "c" fn sqlite3_finalize(stmt: *sqlite3_stmt) c_int;
extern "c" fn sqlite3_step(stmt: *sqlite3_stmt) c_int;
extern "c" fn sqlite3_reset(stmt: *sqlite3_stmt) c_int;
extern "c" fn sqlite3_clear_bindings(stmt: *sqlite3_stmt) c_int;

extern "c" fn sqlite3_bind_null(stmt: *sqlite3_stmt, idx: c_int) c_int;
extern "c" fn sqlite3_bind_int(stmt: *sqlite3_stmt, idx: c_int, val: c_int) c_int;
extern "c" fn sqlite3_bind_int64(stmt: *sqlite3_stmt, idx: c_int, val: i64) c_int;
extern "c" fn sqlite3_bind_text(
    stmt: *sqlite3_stmt,
    idx: c_int,
    val: [*]const u8,
    n: c_int,
    destructor: DestructorFn,
) c_int;
extern "c" fn sqlite3_bind_blob(
    stmt: *sqlite3_stmt,
    idx: c_int,
    val: ?*const anyopaque,
    n: c_int,
    destructor: DestructorFn,
) c_int;

extern "c" fn sqlite3_column_type(stmt: *sqlite3_stmt, col: c_int) c_int;
extern "c" fn sqlite3_column_int(stmt: *sqlite3_stmt, col: c_int) c_int;
extern "c" fn sqlite3_column_int64(stmt: *sqlite3_stmt, col: c_int) i64;
extern "c" fn sqlite3_column_double(stmt: *sqlite3_stmt, col: c_int) f64;
extern "c" fn sqlite3_column_text(stmt: *sqlite3_stmt, col: c_int) ?[*]const u8;
extern "c" fn sqlite3_column_blob(stmt: *sqlite3_stmt, col: c_int) ?*const anyopaque;
extern "c" fn sqlite3_column_bytes(stmt: *sqlite3_stmt, col: c_int) c_int;

pub const Error = error{
    SqliteOpenFailed,
    SqliteExecFailed,
    SqlitePrepareFailed,
    SqliteBindFailed,
    SqliteStepFailed,
    OutOfMemory,
};

pub const Db = struct {
    handle: *sqlite3,

    pub fn openReadWrite(allocator: Allocator, path: []const u8) Error!Db {
        return open(allocator, path, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX);
    }

    pub fn openReadOnly(allocator: Allocator, path: []const u8) Error!Db {
        return open(allocator, path, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX);
    }

    pub fn open(allocator: Allocator, path: []const u8, flags: c_int) Error!Db {
        const zpath = try allocator.allocSentinel(u8, path.len, 0);
        @memcpy(zpath[0..path.len], path);
        defer allocator.free(zpath);

        var handle: ?*sqlite3 = null;
        const rc = sqlite3_open_v2(zpath.ptr, &handle, flags, null);
        if (rc != SQLITE_OK or handle == null) {
            if (handle) |h| _ = sqlite3_close_v2(h);
            return error.SqliteOpenFailed;
        }
        _ = sqlite3_busy_timeout(handle.?, 5000);
        return .{ .handle = handle.? };
    }

    pub fn close(self: *Db) void {
        _ = sqlite3_close_v2(self.handle);
        self.* = undefined;
    }

    pub fn errmsg(self: *const Db) []const u8 {
        return std.mem.span(sqlite3_errmsg(self.handle));
    }

    pub fn exec(self: *Db, sql: [:0]const u8) Error!void {
        var err_ptr: ?[*]u8 = null;
        const rc = sqlite3_exec(self.handle, sql.ptr, null, null, &err_ptr);
        if (err_ptr) |p| sqlite3_free(p);
        if (rc != SQLITE_OK) return error.SqliteExecFailed;
    }

    pub fn prepare(self: *Db, sql: []const u8) Error!Stmt {
        var stmt: ?*sqlite3_stmt = null;
        const rc = sqlite3_prepare_v2(
            self.handle,
            sql.ptr,
            @intCast(sql.len),
            &stmt,
            null,
        );
        if (rc != SQLITE_OK or stmt == null) {
            return error.SqlitePrepareFailed;
        }
        return .{ .handle = stmt.? };
    }

    pub fn lastInsertRowId(self: *const Db) i64 {
        return sqlite3_last_insert_rowid(self.handle);
    }

    pub fn changes(self: *const Db) i32 {
        return @intCast(sqlite3_changes(self.handle));
    }
};

pub const Stmt = struct {
    handle: *sqlite3_stmt,

    pub fn deinit(self: *Stmt) void {
        _ = sqlite3_finalize(self.handle);
        self.* = undefined;
    }

    pub fn reset(self: *Stmt) void {
        _ = sqlite3_reset(self.handle);
        _ = sqlite3_clear_bindings(self.handle);
    }

    pub fn bindNull(self: *Stmt, idx: c_int) Error!void {
        if (sqlite3_bind_null(self.handle, idx) != SQLITE_OK) return error.SqliteBindFailed;
    }

    pub fn bindInt(self: *Stmt, idx: c_int, val: i32) Error!void {
        if (sqlite3_bind_int(self.handle, idx, @intCast(val)) != SQLITE_OK) return error.SqliteBindFailed;
    }

    pub fn bindInt64(self: *Stmt, idx: c_int, val: i64) Error!void {
        if (sqlite3_bind_int64(self.handle, idx, val) != SQLITE_OK) return error.SqliteBindFailed;
    }

    pub fn bindText(self: *Stmt, idx: c_int, val: []const u8) Error!void {
        const ptr: [*]const u8 = if (val.len == 0) "" else val.ptr;
        if (sqlite3_bind_text(self.handle, idx, ptr, @intCast(val.len), SQLITE_TRANSIENT) != SQLITE_OK) {
            return error.SqliteBindFailed;
        }
    }

    pub fn bindBlob(self: *Stmt, idx: c_int, val: []const u8) Error!void {
        const ptr: ?*const anyopaque = if (val.len == 0) @ptrCast("") else @ptrCast(val.ptr);
        if (sqlite3_bind_blob(self.handle, idx, ptr, @intCast(val.len), SQLITE_TRANSIENT) != SQLITE_OK) {
            return error.SqliteBindFailed;
        }
    }

    pub fn step(self: *Stmt) Error!bool {
        const rc = sqlite3_step(self.handle);
        return switch (rc) {
            SQLITE_ROW => true,
            SQLITE_DONE => false,
            else => error.SqliteStepFailed,
        };
    }

    pub fn execStep(self: *Stmt) Error!void {
        _ = try self.step();
    }

    pub fn columnIsNull(self: *const Stmt, col: c_int) bool {
        return sqlite3_column_type(self.handle, col) == SQLITE_NULL;
    }

    pub fn columnInt(self: *const Stmt, col: c_int) i32 {
        return @intCast(sqlite3_column_int(self.handle, col));
    }

    pub fn columnInt64(self: *const Stmt, col: c_int) i64 {
        return sqlite3_column_int64(self.handle, col);
    }

    pub fn columnDouble(self: *const Stmt, col: c_int) f64 {
        return sqlite3_column_double(self.handle, col);
    }

    pub fn columnText(self: *const Stmt, col: c_int) []const u8 {
        const n = sqlite3_column_bytes(self.handle, col);
        if (n <= 0) return "";
        const ptr = sqlite3_column_text(self.handle, col) orelse return "";
        return ptr[0..@intCast(n)];
    }

    pub fn columnBlob(self: *const Stmt, col: c_int) []const u8 {
        const n = sqlite3_column_bytes(self.handle, col);
        if (n <= 0) return "";
        const ptr = sqlite3_column_blob(self.handle, col) orelse return "";
        return @as([*]const u8, @ptrCast(ptr))[0..@intCast(n)];
    }
};

test "sqlite in-memory round-trip" {
    const gpa = std.testing.allocator;
    var db = try Db.openReadWrite(gpa, ":memory:");
    defer db.close();

    try db.exec("CREATE TABLE kv (k TEXT PRIMARY KEY, v BLOB);");

    var ins = try db.prepare("INSERT INTO kv (k, v) VALUES (?1, ?2);");
    defer ins.deinit();
    try ins.bindText(1, "hello");
    try ins.bindBlob(2, "world");
    try ins.execStep();

    var sel = try db.prepare("SELECT v FROM kv WHERE k = ?1;");
    defer sel.deinit();
    try sel.bindText(1, "hello");
    try std.testing.expect(try sel.step());
    try std.testing.expectEqualStrings("world", sel.columnBlob(0));
    try std.testing.expect(!(try sel.step()));
}
