//! The system calls that the runtime stub needs, straight on libc: files,
//! directories, the clock, random numbers, the path of the executable.
//!
//! The stub does not use `std.Io`. Its table of functions (`Io.Threaded`) keeps
//! every operation in the program, the network and child processes among
//! them, and costs 70 KB. These functions give the errors that os.zig reports:
//! `FileNotFound`, `AccessDenied`, `NotDir`, `IsDir`, `PathAlreadyExists`,
//! `DirNotEmpty`, `RenameAcrossMountPoints`, and `Unexpected` for the rest.
const std = @import("std");
const builtin = @import("builtin");
const c = std.c;
const Allocator = std.mem.Allocator;

pub const Error = error{
    FileNotFound,
    AccessDenied,
    NotDir,
    IsDir,
    PathAlreadyExists,
    DirNotEmpty,
    RenameAcrossMountPoints,
    OutOfMemory,
    Unexpected,
};

fn errnoInt() c_int {
    return c._errno().*;
}

fn errorOf(code: c_int) Error {
    const e: c.E = @fromBackingInt(@intCast(code));
    return switch (e) {
        .NOENT => error.FileNotFound,
        .ACCES, .PERM, .ROFS => error.AccessDenied,
        .NOTDIR => error.NotDir,
        .ISDIR => error.IsDir,
        .EXIST => error.PathAlreadyExists,
        .NOTEMPTY => error.DirNotEmpty,
        .XDEV => error.RenameAcrossMountPoints,
        .NOMEM => error.OutOfMemory,
        else => error.Unexpected,
    };
}

/// The error of the last call that failed.
fn fail() Error {
    return errorOf(errnoInt());
}

pub fn isInterrupted() bool {
    return errnoInt() == @backingInt(c.E.INTR);
}

/// A copy of the bytes with a zero at the end.
pub fn zstr(a: Allocator, bytes: []const u8) Allocator.Error![:0]u8 {
    const out = try a.allocSentinel(u8, bytes.len, 0);
    @memcpy(out, bytes);
    return out;
}

// Descriptors

pub const Fd = c_int;

pub const OpenMode = enum { read, write_truncate, write_append, write_exclusive, write_create };

/// Open a file. The new file has the mode `mode`, less the umask.
pub fn open(a: Allocator, path: []const u8, how: OpenMode, mode: c.mode_t) Error!Fd {
    const p = try zstr(a, path);
    defer a.free(p);
    const flags: c.O = switch (how) {
        .read => .{ .ACCMODE = .RDONLY, .CLOEXEC = true },
        .write_truncate => .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true },
        .write_append => .{ .ACCMODE = .WRONLY, .CREAT = true, .APPEND = true, .CLOEXEC = true },
        .write_exclusive => .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .CLOEXEC = true },
        .write_create => .{ .ACCMODE = .WRONLY, .CREAT = true, .CLOEXEC = true },
    };
    while (true) {
        const fd = c.open(p.ptr, flags, mode);
        if (fd >= 0) return fd;
        if (!isInterrupted()) return fail();
    }
}

pub fn close(fd: Fd) void {
    _ = c.close(fd);
}

/// Write all the bytes.
pub fn writeAll(fd: Fd, bytes: []const u8) Error!void {
    var rest = bytes;
    while (rest.len > 0) {
        const n = c.write(fd, rest.ptr, rest.len);
        if (n < 0) {
            if (isInterrupted()) continue;
            return fail();
        }
        rest = rest[@intCast(n)..];
    }
}

/// Read up to `buf.len` bytes. 0 at the end of the file.
pub fn read(fd: Fd, buf: []u8) Error!usize {
    while (true) {
        const n = c.read(fd, buf.ptr, buf.len);
        if (n >= 0) return @intCast(n);
        if (!isInterrupted()) return fail();
    }
}

/// Read until the buffer is full or the file ends, starting at `offset`.
pub fn preadAll(fd: Fd, buf: []u8, offset: u64) Error!usize {
    var done: usize = 0;
    while (done < buf.len) {
        const n = c.pread(fd, buf[done..].ptr, buf.len - done, @intCast(offset + done));
        if (n < 0) {
            if (isInterrupted()) continue;
            return fail();
        }
        if (n == 0) break;
        done += @intCast(n);
    }
    return done;
}

pub fn isTty(fd: Fd) bool {
    return c.isatty(fd) == 1;
}

/// The whole file, up to `limit` bytes.
pub fn readFileAlloc(a: Allocator, path: []const u8, limit: usize) Error![]u8 {
    const fd = try open(a, path, .read, 0);
    defer close(fd);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var chunk: [16384]u8 = undefined;
    while (true) {
        const n = try read(fd, &chunk);
        if (n == 0) break;
        if (out.items.len + n > limit) return error.Unexpected;
        try out.appendSlice(a, chunk[0..n]);
    }
    return out.toOwnedSlice(a);
}

// Information about a file

pub const Kind = enum { file, directory, link, other };

pub const Info = struct {
    kind: Kind,
    size: u64,
    /// The permission bits.
    mode: u32,
    /// Milliseconds since 1970.
    modified: i64,
    accessed: i64,
    changed: i64,
};

fn timeMs(ts: c.timespec) i64 {
    return @as(i64, ts.sec) * 1000 + @divFloor(@as(i64, ts.nsec), 1_000_000);
}

const linux = std.os.linux;

/// On Linux, `std.c` has no `stat`: the standard library uses the system
/// call. `statx` is in libc.
extern "c" fn statx(dirfd: c_int, path: [*:0]const u8, flags: c_int, mask: c_uint, buf: *linux.Statx) c_int;

fn kindOf(mode: u32) Kind {
    return switch (mode & 0o170000) {
        0o100000 => .file,
        0o040000 => .directory,
        0o120000 => .link,
        else => .other,
    };
}

fn statxMs(t: linux.statx_timestamp) i64 {
    return @as(i64, t.sec) * 1000 + @divFloor(@as(i64, t.nsec), 1_000_000);
}

fn infoOfStatx(st: linux.Statx) Info {
    const mode: u32 = st.mode;
    return .{
        .kind = kindOf(mode),
        .size = st.size,
        .mode = mode & 0o7777,
        .modified = statxMs(st.mtime),
        .accessed = statxMs(st.atime),
        .changed = statxMs(st.ctime),
    };
}

fn infoOfStat(st: c.Stat) Info {
    const mode: u32 = @intCast(st.mode);
    return .{
        .kind = kindOf(mode),
        .size = @intCast(st.size),
        .mode = mode & 0o7777,
        .modified = timeMs(st.mtime()),
        .accessed = timeMs(st.atime()),
        .changed = timeMs(st.ctime()),
    };
}

const statx_basic_stats = 0x7ff;
const at_empty_path = 0x1000;

pub fn stat(a: Allocator, path: []const u8, follow: bool) Error!Info {
    const p = try zstr(a, path);
    defer a.free(p);
    while (true) {
        if (builtin.os.tag == .linux) {
            var st: linux.Statx = undefined;
            const flags: c_int = if (follow) 0 else c.AT.SYMLINK_NOFOLLOW;
            if (statx(c.AT.FDCWD, p.ptr, flags, statx_basic_stats, &st) == 0) return infoOfStatx(st);
        } else {
            var st: c.Stat = undefined;
            const flags: c_uint = if (follow) 0 else c.AT.SYMLINK_NOFOLLOW;
            if (c.fstatat(c.AT.FDCWD, p.ptr, &st, flags) == 0) return infoOfStat(st);
        }
        if (!isInterrupted()) return fail();
    }
}

pub fn fstat(fd: Fd) Error!Info {
    if (builtin.os.tag == .linux) {
        var st: linux.Statx = undefined;
        if (statx(fd, "", at_empty_path, statx_basic_stats, &st) != 0) return fail();
        return infoOfStatx(st);
    }
    var st: c.Stat = undefined;
    if (c.fstat(fd, &st) != 0) return fail();
    return infoOfStat(st);
}

/// Whether a descriptor is an ordinary file or a directory, which never makes a write wait.
pub fn isFileOrDir(fd: Fd) bool {
    const info = fstat(fd) catch return false;
    return info.kind == .file or info.kind == .directory;
}

// Directories

/// The names in a directory, in the order that the system gives them.
pub fn listDir(a: Allocator, path: []const u8) Error![][]const u8 {
    const p = try zstr(a, path);
    defer a.free(p);
    const dir = c.opendir(p.ptr) orelse return fail();
    defer _ = c.closedir(dir);
    var names: std.ArrayList([]const u8) = .empty;
    errdefer names.deinit(a);
    while (true) {
        // A null can be the end or an error. Only errno tells, so clear it first.
        c._errno().* = 0;
        const entry = c.readdir(dir) orelse {
            if (errnoInt() != 0) return fail();
            break;
        };
        const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&entry.name)), 0);
        if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) continue;
        try names.append(a, try a.dupe(u8, name));
    }
    return names.toOwnedSlice(a);
}

pub fn mkdir(a: Allocator, path: []const u8, mode: c.mode_t) Error!void {
    const p = try zstr(a, path);
    defer a.free(p);
    if (c.mkdir(p.ptr, mode) != 0) return fail();
}

pub fn rmdir(a: Allocator, path: []const u8) Error!void {
    const p = try zstr(a, path);
    defer a.free(p);
    if (c.rmdir(p.ptr) != 0) return fail();
}

pub fn unlink(a: Allocator, path: []const u8) Error!void {
    const p = try zstr(a, path);
    defer a.free(p);
    if (c.unlink(p.ptr) != 0) return fail();
}

pub fn rename(a: Allocator, from: []const u8, to: []const u8) Error!void {
    const f = try zstr(a, from);
    defer a.free(f);
    const t = try zstr(a, to);
    defer a.free(t);
    if (c.rename(f.ptr, t.ptr) != 0) return fail();
}

pub fn symlink(a: Allocator, target: []const u8, link: []const u8) Error!void {
    const t = try zstr(a, target);
    defer a.free(t);
    const l = try zstr(a, link);
    defer a.free(l);
    if (c.symlink(t.ptr, l.ptr) != 0) return fail();
}

pub fn hardlink(a: Allocator, existing: []const u8, link: []const u8) Error!void {
    const e = try zstr(a, existing);
    defer a.free(e);
    const l = try zstr(a, link);
    defer a.free(l);
    if (c.link(e.ptr, l.ptr) != 0) return fail();
}

/// The target of a link, in `buf`.
pub fn readlink(a: Allocator, path: []const u8, buf: []u8) Error![]const u8 {
    const p = try zstr(a, path);
    defer a.free(p);
    const n = c.readlink(p.ptr, buf.ptr, buf.len);
    if (n < 0) return fail();
    return buf[0..@intCast(n)];
}

pub fn chmod(a: Allocator, path: []const u8, mode: c.mode_t, follow: bool) Error!void {
    const p = try zstr(a, path);
    defer a.free(p);
    const flags: c_uint = if (follow) 0 else c.AT.SYMLINK_NOFOLLOW;
    if (c.fchmodat(c.AT.FDCWD, p.ptr, mode, flags) != 0) return fail();
}

pub fn fchmod(fd: Fd, mode: c.mode_t) Error!void {
    if (c.fchmod(fd, mode) != 0) return fail();
}

/// Set the times, in milliseconds since 1970. A null leaves the time as it is.
pub fn setTimes(a: Allocator, path: []const u8, accessed: ?i64, modified: ?i64, follow: bool) Error!void {
    const p = try zstr(a, path);
    defer a.free(p);
    const omit: c.timespec = switch (builtin.os.tag) {
        .linux => .{ .sec = 0, .nsec = 0x3ffffffe },
        // On OpenBSD, -2 is UTIME_NOW.
        .openbsd => .{ .sec = 0, .nsec = -1 },
        else => .{ .sec = 0, .nsec = -2 },
    };
    const spec = struct {
        fn of(ms: ?i64, none: c.timespec) c.timespec {
            const v = ms orelse return none;
            return .{ .sec = @intCast(@divFloor(v, 1000)), .nsec = @intCast(@mod(v, 1000) * 1_000_000) };
        }
    }.of;
    const times = [2]c.timespec{ spec(accessed, omit), spec(modified, omit) };
    const flags: u32 = if (follow) 0 else c.AT.SYMLINK_NOFOLLOW;
    if (c.utimensat(c.AT.FDCWD, p.ptr, &times, flags) != 0) return fail();
}

pub const Access = enum { read, write, execute };

/// Whether this process may use the file in this way.
pub fn access(a: Allocator, path: []const u8, how: Access) Error!void {
    const p = try zstr(a, path);
    defer a.free(p);
    const mode: c_uint = switch (how) {
        .read => 4,
        .write => 2,
        .execute => 1,
    };
    if (c.faccessat(c.AT.FDCWD, p.ptr, mode, 0) != 0) return fail();
}

pub fn realpath(a: Allocator, path: []const u8) Error![]u8 {
    const p = try zstr(a, path);
    defer a.free(p);
    var buf: [4096]u8 = undefined;
    const r = c.realpath(p.ptr, &buf) orelse return fail();
    return a.dupe(u8, std.mem.sliceTo(r, 0));
}

pub fn getcwd(a: Allocator) Error![]u8 {
    var buf: [4096]u8 = undefined;
    const r = c.getcwd(&buf, buf.len) orelse return fail();
    return a.dupe(u8, std.mem.sliceTo(r, 0));
}

// The clock and random numbers

/// Milliseconds on a clock that only goes forward, or since 1970 (`real`).
pub fn nowMs(real: bool) i64 {
    var ts: c.timespec = undefined;
    _ = c.clock_gettime(if (real) .REALTIME else .MONOTONIC, &ts);
    return timeMs(ts);
}

pub fn randomBytes(buf: []u8) void {
    switch (builtin.os.tag) {
        .linux => {
            var done: usize = 0;
            while (done < buf.len) {
                const n: isize = @bitCast(std.os.linux.getrandom(buf[done..].ptr, buf.len - done, 0));
                if (n < 0) continue;
                done += @intCast(n);
            }
        },
        else => c.arc4random_buf(buf.ptr, buf.len),
    }
}

// The executable

extern "c" fn _NSGetExecutablePath(buf: [*]u8, size: *u32) c_int;

/// An openable path for the running executable, skipping `realpath` / `readlink`
/// when the OS already gives a path `open()` can follow directly.
pub fn selfPath(a: Allocator, argv0: []const u8) Error![]u8 {
    var buf: [4096]u8 = undefined;
    switch (builtin.os.tag) {
        .linux => return a.dupe(u8, "/proc/self/exe"),
        .macos, .ios, .tvos, .watchos, .visionos => {
            var size: u32 = buf.len;
            if (_NSGetExecutablePath(&buf, &size) == 0) return a.dupe(u8, std.mem.sliceTo(&buf, 0));
        },
        .freebsd, .dragonfly => {
            var mib = [4]c_int{ 1, 14, 12, -1 };
            var size: usize = buf.len;
            if (c.sysctl(&mib, 4, &buf, &size, null, 0) == 0 and size > 1) return a.dupe(u8, buf[0 .. size - 1]);
        },
        else => {},
    }
    return executablePath(a, argv0);
}

/// The path of the running program. `argv0` is the fallback for systems
/// that cannot say.
pub fn executablePath(a: Allocator, argv0: []const u8) Error![]u8 {
    var buf: [4096]u8 = undefined;
    switch (builtin.os.tag) {
        .linux => {
            const n = c.readlink("/proc/self/exe", &buf, buf.len);
            if (n > 0) return a.dupe(u8, buf[0..@intCast(n)]);
        },
        .macos, .ios, .tvos, .watchos, .visionos => {
            var size: u32 = buf.len;
            if (_NSGetExecutablePath(&buf, &size) == 0) return realpath(a, std.mem.sliceTo(&buf, 0)) catch a.dupe(u8, std.mem.sliceTo(&buf, 0));
        },
        .freebsd, .dragonfly => {
            var mib = [4]c_int{ 1, 14, 12, -1 };
            var size: usize = buf.len;
            if (c.sysctl(&mib, 4, &buf, &size, null, 0) == 0 and size > 1) return a.dupe(u8, buf[0 .. size - 1]);
        },
        else => {},
    }
    // A name with a slash is a path. Else look in PATH.
    if (std.mem.indexOfScalar(u8, argv0, '/') != null) return realpath(a, argv0);
    const path = std.mem.span(c.getenv("PATH") orelse return error.FileNotFound);
    var it = std.mem.splitScalar(u8, path, ':');
    while (it.next()) |dir| {
        if (dir.len == 0) continue;
        const candidate = try std.fmt.allocPrint(a, "{s}/{s}", .{ dir, argv0 });
        defer a.free(candidate);
        access(a, candidate, .execute) catch continue;
        return realpath(a, candidate) catch continue;
    }
    return error.FileNotFound;
}
