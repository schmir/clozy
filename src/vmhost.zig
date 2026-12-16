//! The host of the runtime: the functions that src/rt declares as extern
//! (ADR 0012), for the VM (ADR 0001).
//!
//! "Linear memory" is one reserved region of host memory, 4 GB, because the
//! runtime keeps 32-bit offsets. The heap of the runtime is in it, and so are
//! the stacks of the green threads, which rt/sched.zig allocates.
//!
//! Host calls (files, processes, time) go to os.zig: the request bytes become
//! host values, and the result becomes reply bytes.
//!
//! While a macro runs, the host is not live: output goes to standard
//! error, standard input is empty, and the clock moves only for a sleep. So a macro gives the
//! same code each time. A test can also catch the output (`capture`).

const std = @import("std");
const memory = @import("rt/memory.zig");
const heap = @import("rt/heap.zig");
const hostops = @import("rt/hostops.zig");
const os = @import("os.zig");
const sys = @import("sys.zig");
const HValue = @import("hostvalue.zig").Value;
const vm = @import("vm.zig");

const region_bytes: usize = 4 << 30;
pub const default_heap_limit: usize = 1 << 30;

/// What the host allocates with, also the output that it captures.
pub const allocator = std.heap.c_allocator;
const gpa = allocator;
/// The environment that `getenv` and processes see.
pub var environ: ?*std.process.Environ.Map = null;
/// Raw process environment for lazy map creation (used by runtime_main.zig).
var raw_environ: ?std.process.Environ = null;
var owned_environ: ?std.process.Environ.Map = null;
var program_args: []const []const u8 = &.{};
var argv0: []const u8 = "";
var reply: std.ArrayList(u8) = .empty;
var scratch: ?std.heap.ArenaAllocator = null;
var ready = false;

/// The most that the heap may have, in bytes.
pub var heap_limit: usize = default_heap_limit;
/// False while a macro runs (see the top of the file).
pub var live = true;
/// When set, output goes here and not to the descriptors (tests). Standard
/// error goes to `capture_err` when that is set.
pub var capture: ?*std.ArrayList(u8) = null;
pub var capture_err: ?*std.ArrayList(u8) = null;
/// Standard input when the host is not live, or when output is captured.
pub var stdin_data: []const u8 = "";
var stdin_pos: usize = 0;

/// Standard input for a test, from its start.
pub fn setStdin(data: []const u8) void {
    stdin_data = data;
    stdin_pos = 0;
}
/// The clock when the host is not live, in milliseconds.
var clock_ms: i64 = 0;

/// What load-file gives: the number of the init function of the file, or
/// the text of the failure ("Name: more text").
pub const LoadResult = union(enum) { ok: u32, fail: []const u8 };
/// Compiles a file that the program loads. Only the compiler has one.
pub var load_hook: ?*const fn (ctx: ?*anyopaque, request: []const u8) LoadResult = null;
pub var load_ctx: ?*anyopaque = null;
/// Answers `%compiler` in a macro: a query and its argument give a string or null.
pub var compiler_hook: ?*const fn (ctx: ?*anyopaque, query: []const u8, arg: []const u8) ?[]const u8 = null;
pub var compiler_ctx: ?*anyopaque = null;

pub const Options = struct {
    environ: ?*std.process.Environ.Map = null,
    raw_environ: ?std.process.Environ = null,
    args: []const []const u8 = &.{},
    argv0: []const u8 = "",
};

/// Reserve the region and set up the heap, once for the process. The
/// runtime keeps its heap and threads in globals, so all programs and
/// macros of a process share one heap.
pub fn init(options: Options) !void {
    environ = options.environ;
    raw_environ = options.raw_environ;
    if (options.environ != null or options.raw_environ == null) {
        if (owned_environ) |*m| {
            m.deinit();
            owned_environ = null;
        }
    }
    program_args = options.args;
    argv0 = options.argv0;
    try reserve();
}

fn ensureEnviron() ?*std.process.Environ.Map {
    if (environ) |m| return m;
    const raw = raw_environ orelse return null;
    owned_environ = std.process.Environ.createMap(raw, gpa) catch oom();
    environ = &owned_environ.?;
    return environ;
}

/// Set up the memory and the heap, if that is not done yet.
pub fn reserve() !void {
    if (ready) return;
    ready = true;
    // CLOZY_HEAP_MAX sets the most that the heap may have, such as 512m or 2g.
    const heap_max: ?[]const u8 = if (environ) |m|
        m.get("CLOZY_HEAP_MAX")
    else if (raw_environ != null) blk: {
        const p = std.c.getenv("CLOZY_HEAP_MAX") orelse break :blk null;
        break :blk std.mem.span(p);
    } else null;
    if (heap_max) |t| if (parseSize(t)) |n| {
        heap_limit = n;
    };
    const region = std.c.mmap(null, region_bytes, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    if (region == std.c.MAP_FAILED) return error.OutOfMemory;
    memory.base = @intFromPtr(region);
    // Offset 0 is never an object. heap.zig starts after memory.size.
    memory.size = 65536;
    heap.init();
}

/// A size such as 512m, 2g, 64k or 1000000 (bytes), or null.
pub fn parseSize(text: []const u8) ?usize {
    if (text.len == 0) return null;
    const last = std.ascii.toLower(text[text.len - 1]);
    const unit: usize = switch (last) {
        'k' => 1 << 10,
        'm' => 1 << 20,
        'g' => 1 << 30,
        else => 1,
    };
    const digits = if (unit == 1) text else text[0 .. text.len - 1];
    const n = std.fmt.parseInt(usize, digits, 10) catch return null;
    return std.math.mul(usize, n, unit) catch null;
}

export fn host_memory_size() u32 {
    return @intCast(memory.size / 65536);
}

export fn host_memory_grow(pages: u32) i32 {
    const want = memory.size + @as(usize, pages) * 65536;
    if (want > region_bytes) return -1;
    memory.size = want;
    return 0;
}

export fn host_heap_limit() u64 {
    return heap_limit;
}

/// An error that the program cannot handle, such as no memory or a
/// deadlock: it ends the process, as in clozy before.
export fn host_fatal(ptr: [*]const u8, len: usize) void {
    sys.writeAll(2, "error: ") catch {};
    sys.writeAll(2, ptr[0..len]) catch {};
    sys.writeAll(2, "\n") catch {};
    std.process.exit(1);
}

/// A throw: back to the loop that runs the VM, which unwinds its frames.
export fn host_throw(value: u64) void {
    vm.thrown = value;
    vm.clozy_native_abort("throw");
}

/// -1 when the descriptor cannot take bytes now (the thread waits), else all
/// the bytes are written. A failed write (a closed pipe) ends the program.
export fn host_write(fd: i32, ptr: u32, len: u32) i32 {
    const bytes = @as([*]const u8, @ptrFromInt(memory.base + ptr))[0..len];
    if (capture) |out| {
        const dest = if (fd == 2) (capture_err orelse out) else out;
        if (live) dest.appendSlice(gpa, bytes) catch oom();
        return @intCast(len);
    }
    // A macro runs at compile time. Its output goes to standard error, so it
    // cannot change the standard output of the program (ADR 0006).
    if (!live) {
        sys.writeAll(2, bytes) catch {};
        return @intCast(len);
    }
    var pfd = [1]std.c.pollfd{.{ .fd = fd, .events = std.c.POLL.OUT, .revents = 0 }};
    if (std.c.poll(&pfd, 1, 0) == 0 and !sys.isFileOrDir(if (fd == 2) 2 else 1)) return -1;
    sys.writeAll(if (fd == 2) 2 else 1, bytes) catch std.process.exit(1);
    return @intCast(len);
}

/// The number of bytes read (0 at the end), or -1 when nothing can be read
/// now. Then the thread waits for the descriptor.
export fn host_read_native(fd: i32, ptr: [*]u8, cap: u32) i32 {
    if (!live or capture != null) {
        const rest = stdin_data[stdin_pos..];
        const n = @min(rest.len, cap);
        @memcpy(ptr[0..n], rest[0..n]);
        stdin_pos += n;
        return @intCast(n);
    }
    var pfd = [1]std.c.pollfd{.{ .fd = fd, .events = std.c.POLL.IN, .revents = 0 }};
    // Not ready, or a signal came first (EINTR): the thread waits.
    if (std.c.poll(&pfd, 1, 0) <= 0) return -1;
    const n = std.c.read(fd, ptr, cap);
    if (n < 0) {
        const e = std.c._errno().*;
        if (e == @backingInt(std.c.E.AGAIN) or e == @backingInt(std.c.E.INTR)) return -1;
        return 0;
    }
    return @intCast(n);
}

/// Wait for descriptors (entries of sched.zig: fd, events 1 read 2 write,
/// revents) for some milliseconds, or for ever with -1. Gives how many are
/// ready.
export fn host_wait_native(timeout: i32, ptr: [*]u8, n: u32) i32 {
    const Entry = extern struct { fd: i32, events: i32, revents: i32 };
    const entries: [*]align(1) Entry = @ptrCast(ptr);
    if (!live or capture != null) {
        // Everything is ready at once. Time goes by only for a sleep.
        for (0..n) |i| entries[i].revents = entries[i].events;
        if (n == 0 and timeout > 0) clock_ms += timeout;
        return @intCast(n);
    }
    var fds: [1024]std.c.pollfd = undefined;
    const count = @min(n, fds.len);
    for (0..count) |i| {
        var ev: i16 = 0;
        if (entries[i].events & 1 != 0) ev |= std.c.POLL.IN;
        if (entries[i].events & 2 != 0) ev |= std.c.POLL.OUT;
        fds[i] = .{ .fd = entries[i].fd, .events = ev, .revents = 0 };
    }
    // A signal ends poll early (EINTR) with nothing ready. Wait again for the
    // time that is left: the scheduler takes "nothing ready" for a deadlock.
    // A signal of clozy.signal makes its pipe ready, so the next poll sees it.
    const start = sys.nowMs(false);
    var left = timeout;
    var r: c_int = undefined;
    while (true) {
        r = std.c.poll(&fds, @intCast(count), left);
        if (r >= 0 or std.c._errno().* != @backingInt(std.c.E.INTR)) break;
        if (timeout >= 0) {
            const spent: i64 = sys.nowMs(false) - start;
            left = @intCast(@max(@as(i64, timeout) - spent, 0));
        }
    }
    for (0..count) |i| entries[i].revents = fds[i].revents;
    return @intCast(@max(r, 0));
}

export fn host_now() i64 {
    if (!live or capture != null) return clock_ms;
    return sys.nowMs(false);
}

// ---- Host calls ----

const op_builtins = blk: {
    var out: [hostops.list.len]os.Op = undefined;
    for (hostops.list, 0..) |op, i| out[i] = @field(os.Op, op.builtin);
    break :blk out;
};

const Rd = struct {
    bytes: []const u8,
    at: usize = 0,

    fn byte(r: *Rd) !u8 {
        if (r.at >= r.bytes.len) return error.BadReply;
        defer r.at += 1;
        return r.bytes[r.at];
    }

    fn len(r: *Rd) !usize {
        if (r.at + 4 > r.bytes.len) return error.BadReply;
        defer r.at += 4;
        return std.mem.readInt(u32, r.bytes[r.at..][0..4], .little);
    }

    fn take(r: *Rd, n: usize) ![]const u8 {
        if (r.at + n > r.bytes.len) return error.BadReply;
        defer r.at += n;
        return r.bytes[r.at..][0..n];
    }
};

fn decodeValue(a: std.mem.Allocator, r: *Rd) !HValue {
    switch (try r.byte()) {
        hostops.Tag.nil => return .nil,
        hostops.Tag.false_ => return .{ .bool = false },
        hostops.Tag.true_ => return .{ .bool = true },
        hostops.Tag.int => return .{ .int = std.mem.readInt(i64, (try r.take(8))[0..8], .little) },
        hostops.Tag.float => return .{ .float = @bitCast(std.mem.readInt(u64, (try r.take(8))[0..8], .little)) },
        hostops.Tag.string => return .{ .string = try a.dupe(u8, try r.take(try r.len())) },
        hostops.Tag.string_ref => {
            const ptr = try r.len();
            const n = try r.len();
            return .{ .string = @as([*]const u8, @ptrFromInt(memory.base + ptr))[0..n] };
        },
        hostops.Tag.keyword => return .{ .keyword = try a.dupe(u8, try r.take(try r.len())) },
        hostops.Tag.vector, hostops.Tag.set => {
            const items = try a.alloc(HValue, try r.len());
            for (items) |*item| item.* = try decodeValue(a, r);
            return .{ .vector = items };
        },
        hostops.Tag.map => {
            const items = try a.alloc(HValue, 2 * try r.len());
            for (items) |*item| item.* = try decodeValue(a, r);
            return .{ .map = items };
        },
        else => return error.BadReply,
    }
}

fn encodeLen(n: usize) !void {
    try reply.appendSlice(gpa, &std.mem.toBytes(@as(u32, @intCast(n))));
}

fn encodeValue(x: HValue) !void {
    switch (x) {
        .nil => try reply.append(gpa, hostops.Tag.nil),
        .bool => |b| try reply.append(gpa, if (b) hostops.Tag.true_ else hostops.Tag.false_),
        .int => |n| {
            try reply.append(gpa, hostops.Tag.int);
            try reply.appendSlice(gpa, &std.mem.toBytes(n));
        },
        .float => |f| {
            try reply.append(gpa, hostops.Tag.float);
            try reply.appendSlice(gpa, &std.mem.toBytes(f));
        },
        .string => |t| {
            try reply.append(gpa, hostops.Tag.string);
            try encodeLen(t.len);
            try reply.appendSlice(gpa, t);
        },
        .keyword => |t| {
            try reply.append(gpa, hostops.Tag.keyword);
            try encodeLen(t.len);
            try reply.appendSlice(gpa, t);
        },
        .vector => |items| {
            try reply.append(gpa, hostops.Tag.vector);
            try encodeLen(items.len);
            for (items) |item| try encodeValue(item);
        },
        .map => |items| {
            try reply.append(gpa, hostops.Tag.map);
            try encodeLen(items.len / 2);
            for (items) |item| try encodeValue(item);
        },
    }
}

fn replyFailure(name: []const u8, detail: HValue) i32 {
    reply.clearRetainingCapacity();
    reply.append(gpa, hostops.Tag.failure) catch oom();
    encodeValue(.{ .string = name }) catch oom();
    encodeValue(detail) catch oom();
    return @intCast(reply.items.len);
}

fn oom() noreturn {
    sys.writeAll(2, "error: OutOfMemory\n") catch {};
    std.process.exit(1);
}

/// Gives the length of the reply, which host_reply copies.
export fn host_call(op: u32, ptr: u32, len: u32) i32 {
    reply.clearRetainingCapacity();
    if (scratch == null) scratch = std.heap.ArenaAllocator.init(gpa);
    _ = scratch.?.reset(.retain_capacity);
    const a = scratch.?.allocator();
    if (op >= op_builtins.len) return replyFailure("Unsupported", .nil);
    const b = op_builtins[op];
    const request = @as([*]const u8, @ptrFromInt(memory.base + ptr))[0..len];
    if (b == .load_module) {
        // The arguments hold code, which host values cannot: the loader reads the bytes.
        const hook = load_hook orelse return replyFailure("Unsupported", .nil);
        switch (hook(load_ctx, request)) {
            .ok => |idx| {
                reply.clearRetainingCapacity();
                encodeValue(.{ .int = idx }) catch oom();
                return @intCast(reply.items.len);
            },
            .fail => |text| return replyFailure(text, .nil),
        }
    }
    var rd: Rd = .{ .bytes = request };
    const req = decodeValue(a, &rd) catch return replyFailure("IoFailed", .nil);
    if (req != .vector) return replyFailure("IoFailed", .nil);
    const items = req.vector;
    if (b == .compiler) {
        const hook = compiler_hook orelse return replyFailure("Unsupported", .nil);
        if (items.len != 2 or items[0] != .string or items[1] != .string) return replyFailure("TypeMismatch", .nil);
        const found: HValue = if (hook(compiler_ctx, items[0].string, items[1].string)) |answer| .{ .string = answer } else .nil;
        encodeValue(found) catch oom();
        return @intCast(reply.items.len);
    }
    if (b == .exit) {
        const code: i64 = if (items.len > 0 and items[0] == .int) items[0].int else 0;
        std.process.exit(@intCast(@as(u64, @bitCast(code)) & 0xff));
    }
    var detail: HValue = .nil;
    const env = switch (b) {
        .getenv, .os_environ, .os_setenv, .os_spawn => ensureEnviron(),
        else => environ,
    };
    const ctx: os.Ctx = .{ .environ = env, .args = program_args, .argv0 = argv0, .detail = &detail };
    if (os.call(ctx, a, b, items)) |result| {
        encodeValue(result) catch oom();
    } else |e| {
        return replyFailure(@errorName(e), detail);
    }
    return @intCast(reply.items.len);
}

export fn host_reply(ptr: u32) void {
    @memcpy(@as([*]u8, @ptrFromInt(memory.base + ptr))[0..reply.items.len], reply.items);
}

/// The length of the reply when it is one string, else -1.
export fn host_reply_string_len() i32 {
    const r = reply.items;
    if (r.len >= 5 and r[0] == hostops.Tag.string and std.mem.readInt(u32, r[1..5], .little) == r.len - 5) return @intCast(r.len - 5);
    return -1;
}

export fn host_reply_string(ptr: u32) void {
    const payload = reply.items[5..];
    @memcpy(@as([*]u8, @ptrFromInt(memory.base + ptr))[0..payload.len], payload);
}

test "sizes" {
    try std.testing.expectEqual(@as(?usize, 1000000), parseSize("1000000"));
    try std.testing.expectEqual(@as(?usize, 64 << 10), parseSize("64k"));
    try std.testing.expectEqual(@as(?usize, 512 << 20), parseSize("512M"));
    try std.testing.expectEqual(@as(?usize, 2 << 30), parseSize("2g"));
    try std.testing.expectEqual(@as(?usize, null), parseSize(""));
    try std.testing.expectEqual(@as(?usize, null), parseSize("g"));
    try std.testing.expectEqual(@as(?usize, null), parseSize("12x"));
}
