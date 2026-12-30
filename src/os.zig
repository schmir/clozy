//! Operating-system primitives: the program arguments, the environment, the
//! process, files and directories. The namespace babashka.fs (src/fs.clj) is
//! written on top of these.
//!
//! A path is a string. A time is a number of milliseconds since 1970. A
//! failure raises an error that `catch` gets as a map with :type, :error
//! and :message. For a failure with a path, the map has :path too.
//!
//! These functions never wait for a slow disk in a way that lets other
//! threads run: a file is read or written in one call.
const std = @import("std");
const builtin = @import("builtin");
const build_options = @import("build_options");
const sys = @import("sys.zig");
const Allocator = std.mem.Allocator;
const Value = @import("hostvalue.zig").Value;

/// The functions that this file does. The names are those in rt/hostops.zig.
pub const Op = enum {
    command_line_args,
    clozy_version,
    exit,
    getenv,
    slurp,
    spit,
    os_check_io_opts,
    os_environ,
    os_setenv,
    os_cwd,
    os_pid,
    os_arch,
    os_name,
    os_clock,
    os_time,
    os_tty,
    os_exe,
    os_random_hex,
    os_stat,
    os_lstat,
    os_list_dir,
    os_realpath,
    os_mkdir,
    os_mkdirs,
    os_create_file,
    os_rename,
    os_remove,
    os_rm_rf,
    os_chmod,
    os_set_times,
    os_symlink,
    os_readlink,
    os_hardlink,
    os_copy_file,
    os_access,
    os_spawn,
    os_read_fd,
    os_close_fd,
    os_wait_pid,
    os_kill,
    os_signal_watch,
    os_signal_fd,
    os_signal_read,
    os_signal_reset,
    os_signal_ignore,
    os_write_fd,
    os_columns,
    /// Done by the compiler (main.zig), not here.
    load_module,
    /// Done by the compiler while a macro runs (expand.zig), not here.
    compiler,
};

pub const Error = error{
    ArityMismatch,
    TypeMismatch,
    Unsupported,
    IndexOutOfBounds,
    OutOfMemory,
    FileNotFound,
    AccessDenied,
    NotDir,
    IsDir,
    FileExists,
    DirNotEmpty,
    /// A rename between two file systems.
    CrossDevice,
    IoFailed,
};

/// What the functions need from the VM.
pub const Ctx = struct {
    environ: ?*std.process.Environ.Map,
    /// The name that the program was started with, for systems that cannot tell the path of the executable.
    argv0: []const u8 = "",
    args: []const []const u8,
    /// The path that the last failure was about, for the error value.
    detail: *Value,
};

pub fn call(ctx: Ctx, a: Allocator, b: Op, args: []const Value) Error!Value {
    ctx.detail.* = .nil;
    return switch (b) {
        .command_line_args => commandLineArgs(ctx, a, args),
        .clozy_version => constant(args, build_options.version),
        .getenv => getenv(ctx, a, args),
        .os_environ => environ(ctx, a, args),
        .os_setenv => setenv(ctx, args),
        .os_cwd => cwd(ctx, a, args),
        .os_pid => pid(args),
        .os_arch => constant(args, @tagName(builtin.cpu.arch)),
        .os_name => constant(args, @tagName(builtin.os.tag)),
        .os_clock => clock(args, false),
        .os_time => clock(args, true),
        .os_tty => tty(args),
        .os_exe => exe(ctx, a, args),
        .os_random_hex => randomHex(a, args),
        .slurp => slurp(ctx, a, args),
        .spit => spit(ctx, a, args),
        .os_check_io_opts => checkIoOpts(args),
        .os_stat => stat(ctx, a, args, true),
        .os_lstat => stat(ctx, a, args, false),
        .os_list_dir => listDir(ctx, a, args),
        .os_realpath => realpath(ctx, a, args),
        .os_mkdir => mkdir(ctx, a, args, false),
        .os_mkdirs => mkdir(ctx, a, args, true),
        .os_create_file => createFile(ctx, a, args),
        .os_rename => rename(ctx, a, args),
        .os_remove => remove(ctx, a, args),
        .os_rm_rf => rmRf(ctx, a, args),
        .os_chmod => chmod(ctx, a, args),
        .os_set_times => setTimes(ctx, a, args),
        .os_symlink => symlink(ctx, a, args),
        .os_readlink => readlink(ctx, a, args),
        .os_hardlink => hardlink(ctx, a, args),
        .os_copy_file => copyFile(ctx, a, args),
        .os_access => access(ctx, a, args),
        .os_spawn => spawn(ctx, a, args),
        .os_read_fd => readFd(a, args),
        .os_close_fd => closeFd(args),
        .os_wait_pid => waitPid(args),
        .os_kill => kill(args),
        .os_signal_watch => signalSet(args, .watch),
        .os_signal_fd => signalFd(args),
        .os_signal_read => signalRead(a, args),
        .os_signal_reset => signalSet(args, .reset),
        .os_signal_ignore => signalSet(args, .ignore),
        .os_write_fd => writeFd(args),
        .os_columns => columns(args),
        // The host does `exit` itself.
        .exit => unreachable,
        .load_module => unreachable,
        .compiler => unreachable,
    };
}

// Helpers

fn text(v: Value) Error![]const u8 {
    return switch (v) {
        .string => |s| s,
        else => error.TypeMismatch,
    };
}

fn own(a: Allocator, bytes: []const u8) Error!Value {
    if (bytes.len == 0) return .{ .string = "" };
    return .{ .string = try a.dupe(u8, bytes) };
}

/// Note the path of a failure, and give the error for `err`.
fn fail(ctx: Ctx, a: Allocator, err: anyerror, path: []const u8) Error {
    ctx.detail.* = .{ .string = a.dupe(u8, path) catch "" };
    return switch (err) {
        error.FileNotFound => error.FileNotFound,
        error.AccessDenied, error.PermissionDenied => error.AccessDenied,
        error.NotDir => error.NotDir,
        error.IsDir => error.IsDir,
        error.PathAlreadyExists => error.FileExists,
        error.DirNotEmpty => error.DirNotEmpty,
        error.RenameAcrossMountPoints => error.CrossDevice,
        error.OutOfMemory => error.OutOfMemory,
        else => error.IoFailed,
    };
}

fn isMissing(err: anyerror) bool {
    return err == error.FileNotFound or err == error.NotDir;
}

/// Add a key (a keyword) and a value to the items of a map.
fn put(a: Allocator, m: *std.ArrayList(Value), key: []const u8, v: Value) Error!void {
    try m.append(a, .{ .keyword = key });
    try m.append(a, v);
}

fn constant(args: []const Value, s: []const u8) Error!Value {
    if (args.len != 0) return error.ArityMismatch;
    return .{ .string = s };
}

// The program

fn commandLineArgs(ctx: Ctx, a: Allocator, args: []const Value) Error!Value {
    if (args.len != 0) return error.ArityMismatch;
    var items: std.ArrayList(Value) = .empty;
    for (ctx.args) |arg| try items.append(a, try own(a, arg));
    return .{ .vector = items.items };
}

fn getenv(ctx: Ctx, a: Allocator, args: []const Value) Error!Value {
    if (args.len != 1) return error.ArityMismatch;
    const name = try text(args[0]);
    const map = ctx.environ orelse return .nil;
    const found = map.get(name) orelse return .nil;
    return own(a, found);
}

fn environ(ctx: Ctx, a: Allocator, args: []const Value) Error!Value {
    if (args.len != 0) return error.ArityMismatch;
    var items: std.ArrayList(Value) = .empty;
    const map = ctx.environ orelse return .{ .map = &.{} };
    var it = map.iterator();
    while (it.next()) |entry| {
        try items.append(a, try own(a, entry.key_ptr.*));
        try items.append(a, try own(a, entry.value_ptr.*));
    }
    return .{ .map = items.items };
}

/// (os/setenv name value). With nil as the value, the variable is removed.
fn setenv(ctx: Ctx, args: []const Value) Error!Value {
    if (args.len != 2) return error.ArityMismatch;
    const name = try text(args[0]);
    const map = ctx.environ orelse return error.IoFailed;
    if (args[1] == .nil) {
        _ = map.swapRemove(name);
    } else {
        try map.put(name, try text(args[1]));
    }
    return .nil;
}

fn cwd(ctx: Ctx, a: Allocator, args: []const Value) Error!Value {
    if (args.len != 0) return error.ArityMismatch;
    const path = sys.getcwd(a) catch |e| return fail(ctx, a, e, ".");
    return .{ .string = path };
}

fn pid(args: []const Value) Error!Value {
    if (args.len != 0) return error.ArityMismatch;
    const id = switch (builtin.os.tag) {
        .linux => std.os.linux.getpid(),
        else => std.c.getpid(),
    };
    return .{ .int = @intCast(id) };
}

/// (os/clock): milliseconds on a clock that only goes forward. Use it for
/// the time something took. (os/time): milliseconds since 1970.
fn clock(args: []const Value, real: bool) Error!Value {
    if (args.len != 0) return error.ArityMismatch;
    return .{ .int = sys.nowMs(real) };
}

/// (os/tty? 0), (os/tty? 1) or (os/tty? 2): whether standard input, output or error is a terminal.
fn tty(args: []const Value) Error!Value {
    if (args.len != 1) return error.ArityMismatch;
    if (args[0] != .int) return error.TypeMismatch;
    if (args[0].int < 0 or args[0].int > 2) return error.IndexOutOfBounds;
    return .{ .bool = sys.isTty(@intCast(args[0].int)) };
}

fn exe(ctx: Ctx, a: Allocator, args: []const Value) Error!Value {
    if (args.len != 0) return error.ArityMismatch;
    const path = sys.executablePath(a, ctx.argv0) catch |e| return fail(ctx, a, e, "");
    return .{ .string = path };
}

/// (os/random-hex n): n random hexadecimal digits.
fn randomHex(a: Allocator, args: []const Value) Error!Value {
    if (args.len != 1) return error.ArityMismatch;
    if (args[0] != .int) return error.TypeMismatch;
    if (args[0].int < 0 or args[0].int > 4096) return error.IndexOutOfBounds;
    const n: usize = @intCast(args[0].int);
    if (n == 0) return .{ .string = "" };
    const bytes = try a.alloc(u8, (n + 1) / 2);
    defer a.free(bytes);
    sys.randomBytes(bytes);
    const out = try a.alloc(u8, n);
    const digits = "0123456789abcdef";
    for (out, 0..) |*o, i| {
        const byte = bytes[i / 2];
        o.* = digits[if (i % 2 == 0) byte >> 4 else byte & 0xf];
    }
    return .{ .string = out };
}

// Reading and writing whole files

fn checkEncoding(v: Value) Error!void {
    const enc = try text(v);
    if (!std.ascii.eqlIgnoreCase(enc, "utf-8") and !std.ascii.eqlIgnoreCase(enc, "utf8")) {
        return error.Unsupported;
    }
}

fn parseIoOpts(opts: []const Value, allow_append: bool) Error!bool {
    if (opts.len % 2 != 0) return error.ArityMismatch;
    var append = false;
    var i: usize = 0;
    while (i < opts.len) : (i += 2) {
        if (opts[i] != .keyword) return error.TypeMismatch;
        if (allow_append and std.mem.eql(u8, opts[i].keyword, "append")) {
            append = opts[i + 1].truthy();
        } else if (std.mem.eql(u8, opts[i].keyword, "encoding")) {
            try checkEncoding(opts[i + 1]);
        } else {
            return error.TypeMismatch;
        }
    }
    return append;
}

/// (os/check-io-opts append? & opts): check the options as slurp (append?
/// false) or spit (append? true) does, and return nil. clozy.io calls it so a
/// Reader or a Writer accepts the same options as a path.
fn checkIoOpts(args: []const Value) Error!Value {
    if (args.len < 1) return error.ArityMismatch;
    _ = try parseIoOpts(args[1..], args[0].truthy());
    return .nil;
}

/// (slurp path & opts): the contents of the file, as a string.
/// Accepts :encoding "UTF-8".
fn slurp(ctx: Ctx, a: Allocator, args: []const Value) Error!Value {
    if (args.len < 1) return error.ArityMismatch;
    _ = try parseIoOpts(args[1..], false);
    const path = try text(args[0]);
    const bytes = sys.readFileAlloc(a, path, 1 << 30) catch |e| return fail(ctx, a, e, path);
    if (bytes.len == 0) return .{ .string = "" };
    return .{ .string = bytes };
}

/// (spit path content & opts): write content to path. Supports :append and :encoding "UTF-8".
/// The content is what `str` makes of it.
fn spit(ctx: Ctx, a: Allocator, args: []const Value) Error!Value {
    if (args.len < 2) return error.ArityMismatch;
    const append = try parseIoOpts(args[2..], true);
    const path = try text(args[0]);
    var temp: std.ArrayList(u8) = .empty;
    defer temp.deinit(a);
    const bytes: []const u8 = switch (args[1]) {
        .string => |s| s,
        .nil => "",
        else => blk: {
            try args[1].print(a, &temp, false);
            break :blk temp.items;
        },
    };
    try writeFile(ctx, a, path, bytes, append);
    return .nil;
}

fn writeFile(ctx: Ctx, a: Allocator, path: []const u8, bytes: []const u8, append: bool) Error!void {
    const fd = sys.open(a, path, if (append) .write_append else .write_truncate, 0o666) catch |e| return fail(ctx, a, e, path);
    defer sys.close(fd);
    sys.writeAll(fd, bytes) catch |e| return fail(ctx, a, e, path);
}

// Files and directories

fn typeName(kind: sys.Kind) []const u8 {
    return switch (kind) {
        .file => "file",
        .directory => "directory",
        .link => "link",
        .other => "other",
    };
}

/// (os/stat path) and (os/lstat path), which does not follow a link. A map
/// with :type (:file, :directory, :link or :other), :size, :mode (the
/// permission bits as a number), :modified, :accessed and :changed (in
/// milliseconds), or nil when there is no such file.
fn stat(ctx: Ctx, a: Allocator, args: []const Value, follow: bool) Error!Value {
    if (args.len != 1) return error.ArityMismatch;
    const path = try text(args[0]);
    const st = sys.stat(a, path, follow) catch |e| {
        if (isMissing(e)) return .nil;
        return fail(ctx, a, e, path);
    };
    var m: std.ArrayList(Value) = .empty;
    try put(a, &m, "type", .{ .keyword = typeName(st.kind) });
    try put(a, &m, "size", .{ .int = @intCast(@min(st.size, std.math.maxInt(i64))) });
    try put(a, &m, "mode", .{ .int = st.mode });
    try put(a, &m, "modified", .{ .int = st.modified });
    try put(a, &m, "accessed", .{ .int = st.accessed });
    try put(a, &m, "changed", .{ .int = st.changed });
    return .{ .map = m.items };
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}

/// (os/list-dir path): the names in the directory, sorted, as a vector.
fn listDir(ctx: Ctx, a: Allocator, args: []const Value) Error!Value {
    if (args.len != 1) return error.ArityMismatch;
    const path = try text(args[0]);
    const names = sys.listDir(a, path) catch |e| return fail(ctx, a, e, path);
    std.mem.sort([]const u8, names, {}, lessThan);
    const items = try a.alloc(Value, names.len);
    for (names, items) |n, *item| item.* = .{ .string = n };
    return .{ .vector = items };
}

fn realpath(ctx: Ctx, a: Allocator, args: []const Value) Error!Value {
    if (args.len != 1) return error.ArityMismatch;
    const path = try text(args[0]);
    const real = sys.realpath(a, path) catch |e| return fail(ctx, a, e, path);
    return .{ .string = real };
}

/// A mode: a number, or an octal string such as "755".
fn modeOf(v: Value) Error!std.c.mode_t {
    const mode: u32 = switch (v) {
        .int => |n| if (n < 0 or n > 0o7777) return error.IndexOutOfBounds else @intCast(n),
        .string => |s| std.fmt.parseInt(u32, s, 8) catch return error.TypeMismatch,
        else => return error.TypeMismatch,
    };
    return @intCast(mode);
}

/// (os/mkdir path [mode]) makes one directory. (os/mkdirs path) makes the
/// parents too, and does nothing when the directory is there.
fn mkdir(ctx: Ctx, a: Allocator, args: []const Value, parents: bool) Error!Value {
    if (args.len < 1 or args.len > 2) return error.ArityMismatch;
    const path = try text(args[0]);
    const given = args.len == 2 and args[1] != .nil;
    const mode: std.c.mode_t = if (given) try modeOf(args[1]) else 0o777;
    if (parents) {
        makePath(a, path) catch |e| return fail(ctx, a, e, path);
        if (given) sys.chmod(a, path, mode, true) catch |e| return fail(ctx, a, e, path);
    } else {
        sys.mkdir(a, path, mode) catch |e| return fail(ctx, a, e, path);
    }
    return .nil;
}

/// Make a directory and the ones above it that are not there.
fn makePath(a: Allocator, path: []const u8) sys.Error!void {
    var end: usize = 0;
    while (end < path.len) {
        end = std.mem.indexOfScalarPos(u8, path, end + 1, '/') orelse path.len;
        const part = path[0..end];
        if (part.len == 0 or std.mem.eql(u8, part, "/")) continue;
        sys.mkdir(a, part, 0o777) catch |e| switch (e) {
            error.PathAlreadyExists => {
                // It is there. It must be a directory.
                const st = try sys.stat(a, part, true);
                if (st.kind != .directory) return if (end < path.len) error.NotDir else error.PathAlreadyExists;
            },
            else => return e,
        };
    }
}

/// (os/create-file path [mode]) makes an empty file. It fails when the file is there.
fn createFile(ctx: Ctx, a: Allocator, args: []const Value) Error!Value {
    if (args.len < 1 or args.len > 2) return error.ArityMismatch;
    const path = try text(args[0]);
    const mode: std.c.mode_t = if (args.len == 2 and args[1] != .nil) try modeOf(args[1]) else 0o666;
    const fd = sys.open(a, path, .write_exclusive, mode) catch |e| return fail(ctx, a, e, path);
    sys.close(fd);
    return .nil;
}

fn rename(ctx: Ctx, a: Allocator, args: []const Value) Error!Value {
    if (args.len != 2) return error.ArityMismatch;
    const from = try text(args[0]);
    const to = try text(args[1]);
    sys.rename(a, from, to) catch |e| return fail(ctx, a, e, from);
    return .nil;
}

/// (os/remove path) deletes a file, a link, or an empty directory. It does not follow a link.
fn remove(ctx: Ctx, a: Allocator, args: []const Value) Error!Value {
    if (args.len != 1) return error.ArityMismatch;
    const path = try text(args[0]);
    const st = sys.stat(a, path, false) catch |e| return fail(ctx, a, e, path);
    if (st.kind == .directory) {
        sys.rmdir(a, path) catch |e| return fail(ctx, a, e, path);
    } else {
        sys.unlink(a, path) catch |e| return fail(ctx, a, e, path);
    }
    return .nil;
}

/// Delete what is at `path`, and what is below it.
fn deleteTree(a: Allocator, path: []const u8) sys.Error!void {
    const st = sys.stat(a, path, false) catch |e| {
        if (isMissing(e)) return;
        return e;
    };
    if (st.kind != .directory) return sys.unlink(a, path);
    const names = try sys.listDir(a, path);
    defer {
        for (names) |n| a.free(n);
        a.free(names);
    }
    for (names) |n| {
        const child = try std.fmt.allocPrint(a, "{s}/{s}", .{ path, n });
        defer a.free(child);
        try deleteTree(a, child);
    }
    try sys.rmdir(a, path);
}

/// (os/rm-rf path) deletes a directory and what is in it. Nothing is wrong
/// with a path that is not there. The root and the empty path are refused.
fn rmRf(ctx: Ctx, a: Allocator, args: []const Value) Error!Value {
    if (args.len != 1) return error.ArityMismatch;
    const path = try text(args[0]);
    if (path.len == 0 or std.mem.eql(u8, path, "/")) return fail(ctx, a, error.AccessDenied, path);
    deleteTree(a, path) catch |e| return fail(ctx, a, e, path);
    return .nil;
}

fn chmod(ctx: Ctx, a: Allocator, args: []const Value) Error!Value {
    if (args.len < 2 or args.len > 3) return error.ArityMismatch;
    const path = try text(args[0]);
    const follow = args.len < 3 or args[2].truthy();
    sys.chmod(a, path, try modeOf(args[1]), follow) catch |e| return fail(ctx, a, e, path);
    return .nil;
}

/// (os/set-times path accessed modified): times in milliseconds, or nil to leave one as it is.
fn setTimes(ctx: Ctx, a: Allocator, args: []const Value) Error!Value {
    if (args.len < 3 or args.len > 4) return error.ArityMismatch;
    const path = try text(args[0]);
    const follow = args.len < 4 or args[3].truthy();
    var accessed: ?i64 = null;
    var modified: ?i64 = null;
    if (args[1] != .nil) {
        if (args[1] != .int) return error.TypeMismatch;
        accessed = args[1].int;
    }
    if (args[2] != .nil) {
        if (args[2] != .int) return error.TypeMismatch;
        modified = args[2].int;
    }
    sys.setTimes(a, path, accessed, modified, follow) catch |e| return fail(ctx, a, e, path);
    return .nil;
}

/// (os/symlink target link): `link` is a new symbolic link to the text `target`.
fn symlink(ctx: Ctx, a: Allocator, args: []const Value) Error!Value {
    if (args.len != 2) return error.ArityMismatch;
    const target = try text(args[0]);
    const link = try text(args[1]);
    sys.symlink(a, target, link) catch |e| return fail(ctx, a, e, link);
    return .nil;
}

fn readlink(ctx: Ctx, a: Allocator, args: []const Value) Error!Value {
    if (args.len != 1) return error.ArityMismatch;
    const path = try text(args[0]);
    var buf: [4096]u8 = undefined;
    const target = sys.readlink(a, path, &buf) catch |e| return fail(ctx, a, e, path);
    return own(a, target);
}

/// (os/hardlink existing link)
fn hardlink(ctx: Ctx, a: Allocator, args: []const Value) Error!Value {
    if (args.len != 2) return error.ArityMismatch;
    const existing = try text(args[0]);
    const link = try text(args[1]);
    sys.hardlink(a, existing, link) catch |e| return fail(ctx, a, e, link);
    return .nil;
}

/// (os/copy-file from to replace?) copies the contents and the permissions.
/// Without `replace?`, a file that is there is an error.
fn copyFile(ctx: Ctx, a: Allocator, args: []const Value) Error!Value {
    if (args.len < 2 or args.len > 3) return error.ArityMismatch;
    const from = try text(args[0]);
    const to = try text(args[1]);
    const replace = args.len == 3 and args[2].truthy();
    if (!replace) {
        if (sys.stat(a, to, false)) |_| {
            return fail(ctx, a, error.PathAlreadyExists, to);
        } else |_| {}
    }
    copyContents(a, from, to) catch |e| return fail(ctx, a, e, from);
    return .nil;
}

fn copyContents(a: Allocator, from: []const u8, to: []const u8) sys.Error!void {
    const source = try sys.open(a, from, .read, 0);
    defer sys.close(source);
    const info = try sys.fstat(source);
    if (info.kind == .directory) return error.IsDir;
    const dest = try sys.open(a, to, .write_truncate, @intCast(info.mode));
    defer sys.close(dest);
    var chunk: [16384]u8 = undefined;
    while (true) {
        const n = try sys.read(source, &chunk);
        if (n == 0) break;
        try sys.writeAll(dest, chunk[0..n]);
    }
    // The mode that the system gives a new file is the mode less the umask.
    try sys.fchmod(dest, @intCast(info.mode));
}

/// (os/access path :read), :write or :execute: whether this process may.
fn access(ctx: Ctx, a: Allocator, args: []const Value) Error!Value {
    if (args.len != 2) return error.ArityMismatch;
    const path = try text(args[0]);
    if (args[1] != .keyword) return error.TypeMismatch;
    const kind = args[1].keyword;
    const how: sys.Access = if (std.mem.eql(u8, kind, "read"))
        .read
    else if (std.mem.eql(u8, kind, "write"))
        .write
    else if (std.mem.eql(u8, kind, "execute"))
        .execute
    else
        return error.TypeMismatch;
    sys.access(a, path, how) catch |e| {
        if (isMissing(e) or e == error.AccessDenied) return .{ .bool = false };
        return fail(ctx, a, e, path);
    };
    return .{ .bool = true };
}

// Child processes
//
// A program starts a child with `os/spawn` and gets two pipes back, as
// descriptor numbers. The pipes do not block: `os/read-fd` gives :again when
// nothing can be read, and the caller waits with `wait-fd`, so the other
// green threads go on. `os/wait-pid` does not block either.

const posix_c = struct {
    extern "c" fn fork() c_int;
    extern "c" fn pipe(fds: *[2]c_int) c_int;
    extern "c" fn fcntl(fd: c_int, cmd: c_int, ...) c_int;
    extern "c" fn open(path: [*:0]const u8, flags: c_int, ...) c_int;
    extern "c" fn close(fd: c_int) c_int;
    extern "c" fn dup2(old: c_int, new: c_int) c_int;
    extern "c" fn setsid() c_int;
    extern "c" fn chdir(path: [*:0]const u8) c_int;
    extern "c" fn execve(path: [*:0]const u8, argv: [*:null]const ?[*:0]const u8, envp: [*:null]const ?[*:0]const u8) c_int;
    extern "c" fn _exit(code: c_int) noreturn;
    extern "c" fn waitpid(pid: c_int, status: ?*c_int, options: c_int) c_int;
    extern "c" fn kill(pid: c_int, sig: c_int) c_int;
    extern "c" fn read(fd: c_int, buf: [*]u8, n: usize) isize;
    extern "c" fn write(fd: c_int, buf: [*]const u8, n: usize) isize;
};

const f_setfd = 2;
const f_getfl = 3;
const f_setfl = 4;
const fd_cloexec = 1;
const wnohang = 1;
const o_nonblock: c_int = switch (builtin.os.tag) {
    .linux => 0o4000,
    else => 4,
};

fn errnoValue() c_int {
    return std.c._errno().*;
}

fn setNonblocking(fd: c_int) void {
    const flags = posix_c.fcntl(fd, f_getfl);
    if (flags >= 0) _ = posix_c.fcntl(fd, f_setfl, flags | o_nonblock);
}

fn setCloexec(fd: c_int) void {
    _ = posix_c.fcntl(fd, f_setfd, @as(c_int, fd_cloexec));
}

fn closeAll(fds: []const c_int) void {
    for (fds) |fd| if (fd >= 0) {
        _ = posix_c.close(fd);
    };
}

/// A pipe whose ends close on exec.
fn makePipe() Error![2]c_int {
    var fds: [2]c_int = undefined;
    if (posix_c.pipe(&fds) != 0) return error.IoFailed;
    setCloexec(fds[0]);
    setCloexec(fds[1]);
    return fds;
}

fn fdNumber(v: Value) Error!c_int {
    if (v != .int or v.int < 0 or v.int > std.math.maxInt(c_int)) return error.TypeMismatch;
    return @intCast(v.int);
}

/// The file to run: `program` when it has a slash, else the first match in
/// the directories of PATH that is a file with the execute bit.
fn findProgram(ctx: Ctx, a: Allocator, program: []const u8, env: ?*const std.process.Environ.Map) Error![:0]const u8 {
    if (std.mem.indexOfScalar(u8, program, '/') != null) return dupeZ(a, program);
    const path = if (env) |m| m.get("PATH") orelse "" else "";
    var it = std.mem.splitScalar(u8, path, ':');
    while (it.next()) |dir| {
        if (dir.len == 0) continue;
        const candidate = std.fmt.allocPrintSentinel(a, "{s}/{s}", .{ dir, program }, 0) catch return error.OutOfMemory;
        const st = sys.stat(a, candidate, true) catch continue;
        if (st.kind == .directory) continue;
        sys.access(a, candidate, .execute) catch continue;
        return candidate;
    }
    ctx.detail.* = .{ .string = try a.dupe(u8, program) };
    return error.FileNotFound;
}

/// (os/spawn args opts): start a program in a session of its own, so it has
/// no controlling terminal, and so (os/kill (- pid) sig) reaches what it
/// starts. `args` is a vector of strings, the program first, found through
/// PATH of the environment. `opts` is a map with these keys, all optional:
///   :env  a map of the whole environment of the child. Default: the
///         environment of this process.
///   :cwd  the directory the child runs in.
///   :in   nil (default): the child reads /dev/null. :inherit: it shares
///         standard input. :pipe: the child reads a pipe, and the result has
///         the write end (see os/write-fd).
///   :out, :err
///         :pipe (default): a pipe that the result has. :inherit: the child
///         shares the standard output or error. :null: /dev/null.
/// The result is {:pid n} and the descriptors of the pipes: :in, :out, :err.
/// The descriptors do not block. Give them back with os/close-fd.
fn spawn(ctx: Ctx, a: Allocator, args: []const Value) Error!Value {
    if (args.len < 1 or args.len > 2) return error.ArityMismatch;
    if (args[0] != .vector or args[0].vector.len == 0) return error.TypeMismatch;
    var cwd_path: ?[:0]const u8 = null;
    var in_mode: StreamMode = .devnull;
    var out_mode: StreamMode = .pipe;
    var err_mode: StreamMode = .pipe;
    var env_map: std.process.Environ.Map = .init(a);
    var have_env = false;
    if (args.len == 2) {
        const opts = switch (args[1]) {
            .map => |m| m,
            .nil => &[_]Value{},
            else => return error.TypeMismatch,
        };
        var i: usize = 0;
        while (i + 1 < opts.len) : (i += 2) {
            if (opts[i] != .keyword) return error.TypeMismatch;
            const key = opts[i].keyword;
            const val = opts[i + 1];
            if (std.mem.eql(u8, key, "cwd")) {
                if (val != .nil) cwd_path = try dupeZ(a, try text(val));
            } else if (std.mem.eql(u8, key, "env")) {
                if (val != .map) return error.TypeMismatch;
                have_env = true;
                var j: usize = 0;
                while (j + 1 < val.map.len) : (j += 2) {
                    try env_map.put(try text(val.map[j]), try text(val.map[j + 1]));
                }
            } else if (std.mem.eql(u8, key, "in")) {
                in_mode = try streamMode(val, .devnull);
            } else if (std.mem.eql(u8, key, "out")) {
                out_mode = try streamMode(val, .pipe);
            } else if (std.mem.eql(u8, key, "err")) {
                err_mode = try streamMode(val, .pipe);
            } else return error.TypeMismatch;
        }
    }
    const env_source: ?*const std.process.Environ.Map = if (have_env) &env_map else ctx.environ;

    // Everything the child needs is made before the fork: the child may
    // call only functions that are safe in a signal handler.
    const argv_items = args[0].vector;
    const program = try findProgram(ctx, a, try text(argv_items[0]), env_source);
    const child_argv = try a.alloc(?[*:0]const u8, argv_items.len + 1);
    child_argv[0] = program.ptr;
    for (argv_items[1..], 1..) |item, i| child_argv[i] = (try dupeZ(a, try text(item))).ptr;
    child_argv[argv_items.len] = null;
    var envp_list: std.ArrayList(?[*:0]const u8) = .empty;
    if (env_source) |m| {
        var it = m.iterator();
        while (it.next()) |e| {
            const entry = std.fmt.allocPrintSentinel(a, "{s}={s}", .{ e.key_ptr.*, e.value_ptr.* }, 0) catch return error.OutOfMemory;
            try envp_list.append(a, entry.ptr);
        }
    }
    try envp_list.append(a, null);
    const envp: [*:null]const ?[*:0]const u8 = @ptrCast(envp_list.items.ptr);

    if (cwd_path) |dir| {
        const st = sys.stat(a, dir, true) catch |e| return fail(ctx, a, e, dir);
        if (st.kind != .directory) {
            ctx.detail.* = .{ .string = try a.dupe(u8, dir) };
            return error.NotDir;
        }
    }

    var in_pipe = [2]c_int{ -1, -1 };
    var out_pipe = [2]c_int{ -1, -1 };
    var err_pipe = [2]c_int{ -1, -1 };
    if (in_mode == .pipe) in_pipe = try makePipe();
    errdefer closeAll(&in_pipe);
    if (out_mode == .pipe) out_pipe = try makePipe();
    errdefer closeAll(&out_pipe);
    if (err_mode == .pipe) err_pipe = try makePipe();
    errdefer closeAll(&err_pipe);
    // The child writes errno here when it cannot start the program. The end
    // closes on exec, so a program that starts leaves the pipe empty.
    const status_pipe = try makePipe();
    errdefer closeAll(&status_pipe);
    var null_fd: c_int = -1;
    if (in_mode == .devnull or out_mode == .devnull or err_mode == .devnull) {
        null_fd = posix_c.open("/dev/null", 2);
        if (null_fd < 0) return error.IoFailed;
    }
    defer if (null_fd >= 0) {
        _ = posix_c.close(null_fd);
    };

    const child_pid = posix_c.fork();
    if (child_pid < 0) return error.IoFailed;
    if (child_pid == 0) {
        // The child.
        _ = posix_c.setsid();
        childStream(in_mode, in_pipe[0], null_fd, 0);
        childStream(out_mode, out_pipe[1], null_fd, 1);
        childStream(err_mode, err_pipe[1], null_fd, 2);
        // A program that writes to a closed pipe must get the signal. This process may ignore it
        // (see writeFd), and a signal that is ignored stays ignored in the child.
        setSignalAction(.PIPE, posix.SIG.DFL);
        if (cwd_path) |dir| if (posix_c.chdir(dir.ptr) != 0) childFail(status_pipe[1]);
        _ = posix_c.execve(program.ptr, @ptrCast(child_argv.ptr), envp);
        childFail(status_pipe[1]);
    }

    closeAll(&.{ in_pipe[0], out_pipe[1], err_pipe[1], status_pipe[1] });
    var code: c_int = 0;
    var got: usize = 0;
    while (got < @sizeOf(c_int)) {
        const n = posix_c.read(status_pipe[0], @as([*]u8, @ptrCast(&code)) + got, @sizeOf(c_int) - got);
        if (n < 0 and errnoValue() == @backingInt(std.c.E.INTR)) continue;
        if (n <= 0) break;
        got += @intCast(n);
    }
    _ = posix_c.close(status_pipe[0]);
    if (got == @sizeOf(c_int)) {
        // The program did not start. Collect the child.
        _ = posix_c.waitpid(child_pid, null, 0);
        closeAll(&.{ in_pipe[1], out_pipe[0], err_pipe[0] });
        ctx.detail.* = .{ .string = try a.dupe(u8, try text(argv_items[0])) };
        return switch (@as(std.c.E, @fromBackingInt(@intCast(code)))) {
            .NOENT => error.FileNotFound,
            .ACCES, .PERM => error.AccessDenied,
            .NOTDIR => error.NotDir,
            else => error.IoFailed,
        };
    }
    var items: std.ArrayList(Value) = .empty;
    try put(a, &items, "pid", .{ .int = child_pid });
    if (in_pipe[1] >= 0) {
        setNonblocking(in_pipe[1]);
        try put(a, &items, "in", .{ .int = in_pipe[1] });
    }
    if (out_pipe[0] >= 0) {
        setNonblocking(out_pipe[0]);
        try put(a, &items, "out", .{ .int = out_pipe[0] });
    }
    if (err_pipe[0] >= 0) {
        setNonblocking(err_pipe[0]);
        try put(a, &items, "err", .{ .int = err_pipe[0] });
    }
    return .{ .map = items.items };
}

/// What the child has for one of its standard streams.
const StreamMode = enum { pipe, inherit, devnull };

fn streamMode(val: Value, default: StreamMode) Error!StreamMode {
    switch (val) {
        .nil => return default,
        .keyword => |k| {
            if (std.mem.eql(u8, k, "pipe")) return .pipe;
            if (std.mem.eql(u8, k, "inherit")) return .inherit;
            if (std.mem.eql(u8, k, "null")) return .devnull;
            return error.TypeMismatch;
        },
        else => return error.TypeMismatch,
    }
}

/// In the child: put the right file on the descriptor `target`.
fn childStream(mode: StreamMode, pipe_end: c_int, null_fd: c_int, target: c_int) void {
    switch (mode) {
        .pipe => _ = posix_c.dup2(pipe_end, target),
        .devnull => _ = posix_c.dup2(null_fd, target),
        .inherit => {},
    }
}

/// (os/write-fd fd text offset): write what is left of the text, from byte
/// `offset`, to the pipe of a child. Gives :done when all the text is written,
/// a new offset when a part is, :again when the pipe is full (wait with
/// `(wait-fd fd 2)`), and :closed when the child closed its end.
///
/// A write to a closed pipe gives the signal SIGPIPE, which would end this
/// program. It is ignored for the length of the call.
fn writeFd(args: []const Value) Error!Value {
    if (args.len != 3) return error.ArityMismatch;
    const fd = try fdNumber(args[0]);
    const bytes = try text(args[1]);
    if (args[2] != .int or args[2].int < 0) return error.TypeMismatch;
    const offset: usize = @intCast(args[2].int);
    if (offset >= bytes.len) return .{ .keyword = "done" };
    setSignalAction(.PIPE, posix.SIG.IGN);
    defer setSignalAction(.PIPE, posix.SIG.DFL);
    while (true) {
        const n = posix_c.write(fd, bytes[offset..].ptr, bytes.len - offset);
        if (n >= 0) {
            const next = offset + @as(usize, @intCast(n));
            if (next >= bytes.len) return .{ .keyword = "done" };
            return .{ .int = @intCast(next) };
        }
        const e = errnoValue();
        if (e == @backingInt(std.c.E.INTR)) continue;
        if (e == @backingInt(std.c.E.AGAIN)) return .{ .keyword = "again" };
        if (e == @backingInt(std.c.E.PIPE)) return .{ .keyword = "closed" };
        return error.IoFailed;
    }
}

/// In the child: tell the parent why, and stop.
fn childFail(status_fd: c_int) noreturn {
    const code: c_int = errnoValue();
    _ = posix_c.write(status_fd, @ptrCast(&code), @sizeOf(c_int));
    posix_c._exit(127);
}

/// (os/read-fd fd): up to 64 KiB from a descriptor of os/spawn, as a string.
/// Gives :again when nothing can be read now, and nil at the end.
fn readFd(a: Allocator, args: []const Value) Error!Value {
    if (args.len != 1) return error.ArityMismatch;
    const fd = try fdNumber(args[0]);
    const buf = try a.alloc(u8, 1 << 16);
    while (true) {
        const n = posix_c.read(fd, buf.ptr, buf.len);
        if (n > 0) return .{ .string = buf[0..@intCast(n)] };
        if (n == 0) return .nil;
        const e = errnoValue();
        if (e == @backingInt(std.c.E.INTR)) continue;
        if (e == @backingInt(std.c.E.AGAIN)) return .{ .keyword = "again" };
        return error.IoFailed;
    }
}

/// (os/close-fd fd)
fn closeFd(args: []const Value) Error!Value {
    if (args.len != 1) return error.ArityMismatch;
    _ = posix_c.close(try fdNumber(args[0]));
    return .nil;
}

/// (os/wait-pid pid): nil while the child runs. Then its exit code, or 128
/// plus the number of the signal that ended it, as a shell says. A child is
/// collected once: asking again is an error.
fn waitPid(args: []const Value) Error!Value {
    if (args.len != 1) return error.ArityMismatch;
    const child_pid = try fdNumber(args[0]);
    var status: c_int = 0;
    while (true) {
        const r = posix_c.waitpid(child_pid, &status, wnohang);
        if (r == 0) return .nil;
        if (r < 0) {
            if (errnoValue() == @backingInt(std.c.E.INTR)) continue;
            return error.IoFailed;
        }
        break;
    }
    const bits: u32 = @bitCast(status);
    const signal = bits & 0x7f;
    if (signal == 0) return .{ .int = (bits >> 8) & 0xff };
    return .{ .int = 128 + @as(i64, signal) };
}

/// (os/kill pid sig): send a signal. A negative pid is a process group.
fn kill(args: []const Value) Error!Value {
    if (args.len != 2) return error.ArityMismatch;
    if (args[0] != .int or args[1] != .int) return error.TypeMismatch;
    const child_pid = std.math.cast(c_int, args[0].int) orelse return error.TypeMismatch;
    const sig = std.math.cast(c_int, args[1].int) orelse return error.TypeMismatch;
    if (posix_c.kill(child_pid, sig) != 0) return .{ .bool = false };
    return .{ .bool = true };
}

fn dupeZ(a: Allocator, bytes: []const u8) Allocator.Error![:0]u8 {
    const out = try a.allocSentinel(u8, bytes.len, 0);
    @memcpy(out, bytes);
    return out;
}

// Signals
//
// A signal handler may do almost nothing, so the handler of clozy writes the
// number of the signal to a pipe and returns. The program waits for that pipe
// with `wait-fd`, so a signal reaches it as an ordinary event of the
// scheduler, and the handler of the program runs as a green thread (see
// src/signal.clj).

const posix = std.posix;

/// The write end of the pipe of the signal handler, -1 before the first use.
var signal_write: c_int = -1;
var signal_read: c_int = -1;

fn signalHandler(sig: posix.SIG) callconv(.c) void {
    const saved = errnoValue();
    const byte: u8 = @intCast(@backingInt(sig));
    // A full pipe drops the signal: a pending one is not lost, as the
    // pipe holds many.
    _ = posix_c.write(signal_write, @ptrCast(&byte), 1);
    std.c._errno().* = saved;
}

const signal_names = [_][]const u8{ "HUP", "INT", "QUIT", "USR1", "USR2", "PIPE", "ALRM", "TERM", "CHLD", "WINCH", "CONT" };

fn lowerName(comptime name: []const u8) []const u8 {
    comptime {
        var out: [name.len]u8 = undefined;
        for (name, 0..) |c, i| out[i] = std.ascii.toLower(c);
        const final = out;
        return &final;
    }
}

/// The signal of a keyword such as :int or :term, or of a number.
fn signalOf(v: Value) Error!posix.SIG {
    switch (v) {
        .int => |n| {
            if (n < 1 or n > 64 or n == 9 or n == 19) return error.IndexOutOfBounds;
            return @fromBackingInt(@intCast(@as(u32, @intCast(n))));
        },
        .keyword => |k| {
            inline for (signal_names) |name| {
                if (std.mem.eql(u8, k, comptime lowerName(name))) return @field(posix.SIG, name);
            }
            return error.IndexOutOfBounds;
        },
        else => return error.TypeMismatch,
    }
}

fn ensureSignalPipe() Error!void {
    if (signal_write >= 0) return;
    const fds = try makePipe();
    setNonblocking(fds[0]);
    setNonblocking(fds[1]);
    signal_read = fds[0];
    signal_write = fds[1];
}

const SignalAction = enum { watch, reset, ignore };

fn setSignalAction(sig: posix.SIG, handler: anytype) void {
    var act: posix.Sigaction = .{
        .handler = .{ .handler = handler },
        .mask = posix.sigemptyset(),
        .flags = posix.SA.RESTART,
    };
    posix.sigaction(sig, &act, null);
}

/// (os/signal-watch sig): from now on a signal goes to the pipe of
/// os/signal-fd. (os/signal-reset sig) gives it its default action again.
/// (os/signal-ignore sig) drops it. `sig` is a keyword (:hup :int :quit
/// :usr1 :usr2 :pipe :alrm :term :chld :winch :cont) or a number. All three
/// give the number.
fn signalSet(args: []const Value, action: SignalAction) Error!Value {
    if (args.len != 1) return error.ArityMismatch;
    const sig = try signalOf(args[0]);
    var act: posix.Sigaction = .{
        .handler = .{ .handler = switch (action) {
            .watch => signalHandler,
            .reset => posix.SIG.DFL,
            .ignore => posix.SIG.IGN,
        } },
        .mask = posix.sigemptyset(),
        .flags = posix.SA.RESTART,
    };
    if (action == .watch) try ensureSignalPipe();
    posix.sigaction(sig, &act, null);
    return .{ .int = @backingInt(sig) };
}

/// (os/signal-fd): the descriptor to wait for with `wait-fd`.
fn signalFd(args: []const Value) Error!Value {
    if (args.len != 0) return error.ArityMismatch;
    try ensureSignalPipe();
    return .{ .int = signal_read };
}

/// (os/signal-read): the numbers of the signals that came since the last
/// call, in order. Does not wait.
fn signalRead(a: Allocator, args: []const Value) Error!Value {
    if (args.len != 0) return error.ArityMismatch;
    try ensureSignalPipe();
    var items: std.ArrayList(Value) = .empty;
    var buf: [64]u8 = undefined;
    while (true) {
        const n = posix_c.read(signal_read, &buf, buf.len);
        if (n <= 0) break;
        for (buf[0..@intCast(n)]) |b| try items.append(a, .{ .int = b });
    }
    return .{ .vector = items.items };
}

// The terminal

const Winsize = extern struct { rows: u16, cols: u16, xpixel: u16, ypixel: u16 };

extern "c" fn ioctl(fd: c_int, request: c_ulong, ...) c_int;

const tiocgwinsz: c_ulong = switch (builtin.os.tag) {
    .linux => 0x5413,
    else => 0x40087468,
};

/// (os/columns fd): the number of columns of the terminal that the descriptor
/// (1 or 2) is, or nil when it is not a terminal or the size is not known.
fn columns(args: []const Value) Error!Value {
    if (args.len != 1) return error.ArityMismatch;
    if (args[0] != .int or args[0].int < 0 or args[0].int > 2) return error.IndexOutOfBounds;
    var size: Winsize = undefined;
    if (ioctl(@intCast(args[0].int), tiocgwinsz, &size) != 0 or size.cols == 0) return .nil;
    return .{ .int = size.cols };
}
