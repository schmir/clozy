//! Running programs on the VM (ADR 0001): a `Machine` is a code generator
//! and a VM with their tables.
//!
//! The runtime keeps its heap and its threads in globals of the process, so
//! all machines of a process share one heap: the program, and each set of
//! macros (ct.zig). The constants and globals of every machine are roots of
//! the collector.
//!
//! Packed programs store compiled bytecode (bytecode.zig). The runtime stub
//! (`runtime_main.zig`) loads and runs bytecode directly without this file or
//! the code generator. `--with-compiler` loads bytecode into a `Machine` so
//! `load-file` can compile additional modules on top.
const std = @import("std");
const reader = @import("reader.zig");
const vm = @import("vm.zig");
const vmgen = @import("vmgen.zig");
const vmhost = @import("vmhost.zig");
const bytecode = @import("bytecode.zig");
const heap = @import("rt/heap.zig");
const sched = @import("rt/sched.zig");
const Form = reader.Form;
const Gen = vmgen.Gen;

comptime {
    // The exports of the runtime that builtins.zig calls (rt_closure, ...).
    _ = @import("rt/runtime.zig");
}

/// A program in the core language, and what a file that it loads needs.
pub const Program = struct {
    forms: []const Form,
    /// Where each form is in the source, formatted lazily on compile errors.
    positions: []const ?reader.Location = &.{},
    /// Directory prefix stripped from file paths in compile errors.
    cwd: []const u8 = "",
    /// The names that the program defines in its own code. A loaded file
    /// has its own copy of these.
    own: []const []const u8 = &.{},
    /// The libraries that the program ran. A loaded file shares them.
    namespaces: []const []const u8 = &.{},
    /// Where each list of the source is, for the places of a stack trace.
    spans: ?*const std.AutoHashMapUnmanaged(usize, reader.Location) = null,
};

pub const Machine = struct {
    arena_state: std.heap.ArenaAllocator,
    rooms: []align(std.heap.page_size_min) u64,
    gen: Gen,
    vm: vm.Vm,
    /// Values that the owner keeps alive, such as the functions of macros.
    kept: std.ArrayList(vm.Value),
    /// Lazy constant decoder for bytecode-loaded machines (`loadBytecode` / `loadBytecodeLazy`).
    lazy_consts: bytecode.LazyConsts = .{},
    /// Compiler metadata deferred by `loadBytecodeLazy`, hydrated on first `load-file`.
    pending_meta: ?bytecode.PendingMeta = null,

    const const_cap = 1 << 18;
    const global_cap = 1 << 15;
    const kept_cap = 1 << 12;
    const room_words = const_cap + global_cap + kept_cap;

    /// A machine. The constants and globals have a fixed room, so that a
    /// file that is loaded while the program runs can add to them: the
    /// slices of the VM never move. The rooms are mapped lazily so untouched
    /// pages are never zero-filled or faulted in.
    pub fn create(gpa: std.mem.Allocator) !*Machine {
        const m = try gpa.create(Machine);
        errdefer gpa.destroy(m);
        const bytes = room_words * @sizeOf(u64);
        const raw = std.c.mmap(null, bytes, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
        if (raw == std.c.MAP_FAILED) return error.OutOfMemory;
        const rooms: []align(std.heap.page_size_min) u64 = @as([*]align(std.heap.page_size_min) u64, @ptrCast(@alignCast(raw)))[0..room_words];
        const const_room = rooms[0..const_cap];
        const global_room = rooms[const_cap..][0..global_cap];
        const kept_room = rooms[const_cap + global_cap ..][0..kept_cap];
        m.arena_state = .init(gpa);
        m.rooms = rooms;
        const a = m.arena_state.allocator();
        m.gen = .{
            .arena = a,
            .consts = .initBuffer(const_room),
            .global_init = .initBuffer(global_room),
        };
        m.vm = .{
            .protos = &.{},
            .globals = global_room,
            .limit = 0,
            .consts = const_room,
        };
        m.kept = .initBuffer(kept_room);
        m.lazy_consts = .{};
        m.pending_meta = null;
        errdefer {
            m.arena_state.deinit();
            _ = std.c.munmap(@ptrCast(rooms.ptr), bytes);
        }
        try addRoots(m);
        return m;
    }

    pub fn destroy(m: *Machine) void {
        removeRoots(m);
        const gpa = m.arena_state.child_allocator;
        m.arena_state.deinit();
        _ = std.c.munmap(@ptrCast(m.rooms.ptr), m.rooms.len * @sizeOf(u64));
        gpa.destroy(m);
    }

    /// The tables of the VM after the generator added to them.
    fn sync(m: *Machine) void {
        m.vm.protos = m.gen.protos.items;
        m.vm.fns = m.gen.fns.items;
        m.vm.global_names = m.gen.global_names.items;
        m.vm.locs = m.gen.locs.items;
        m.vm.files = m.gen.files.items;
    }

    /// Compile a program. Gives the proto of its main function, or null
    /// with the text of the compile error in `failureText`.
    pub fn compile(m: *Machine, program: Program) ?u32 {
        for (program.own) |n| m.gen.own.put(m.gen.arena, n, {}) catch return null;
        m.gen.shared_ns = program.namespaces;
        m.gen.cwd = program.cwd;
        m.gen.spans = program.spans;
        const proto = m.gen.program(program.forms, program.positions) catch return null;
        m.gen.program_globals = m.gen.global_count;
        m.sync();
        return proto;
    }

    /// Compile forms of a file that the program loads (see Gen.module).
    /// Gives the number of its init function.
    pub fn compileModule(m: *Machine, forms: []const Form, positions: []const ?reader.Location) ?u32 {
        const idx = m.gen.module(forms, positions) catch return null;
        m.sync();
        return idx;
    }

    /// Compile more forms of the same program (see Gen.extend). Gives the
    /// number of a function that runs them.
    pub fn compileMore(m: *Machine, forms: []const Form, positions: []const ?reader.Location) ?u32 {
        const idx = m.gen.extend(forms, positions) catch return null;
        m.sync();
        return idx;
    }

    /// Compile REPL forms into a proto for `eval`. On a compile failure,
    /// remove the protos, functions, and globals that it added.
    pub fn compileRepl(m: *Machine, forms: []const Form, positions: []const ?reader.Location) ?u32 {
        m.gen.failure = "";
        m.gen.failure_at = null;
        const saved_protos = m.gen.protos.items.len;
        const saved_proto_names = m.gen.proto_names.items.len;
        const saved_fns = m.gen.fns.items.len;
        const saved_globals = m.gen.global_count;
        const proto = m.gen.replUnit(forms, positions) catch {
            m.gen.protos.shrinkRetainingCapacity(saved_protos);
            m.vm.proto_order_ptr = 0;
            m.gen.proto_names.shrinkRetainingCapacity(saved_proto_names);
            m.gen.fns.shrinkRetainingCapacity(saved_fns);
            if (m.gen.global_count > saved_globals) {
                var to_remove: std.ArrayList([]const u8) = .empty;
                defer to_remove.deinit(m.arena_state.child_allocator);
                var it = m.gen.globals.iterator();
                while (it.next()) |e| {
                    if (e.value_ptr.slot >= saved_globals) {
                        to_remove.append(m.arena_state.child_allocator, e.key_ptr.*) catch {};
                    }
                }
                for (to_remove.items) |name| _ = m.gen.globals.remove(name);
                @memset(m.gen.global_init.items[saved_globals..m.gen.global_count], 0);
                m.gen.global_init.items.len = saved_globals;
                m.gen.global_names.items.len = saved_globals;
                m.gen.global_count = saved_globals;
            }
            return null;
        };
        m.sync();
        return proto;
    }

    /// Reserve a global slot initialized to `initial` (used for REPL bindings `*1`, `*2`, `*3`, `*e`).
    pub fn defineGlobal(m: *Machine, name: []const u8, initial: vm.Value) !u32 {
        const slot = try m.gen.reserveGlobal(name);
        m.gen.global_init.items[slot] = initial;
        m.sync();
        return slot;
    }

    /// Run a compiled proto as the main thread and return its outcome.
    pub fn eval(m: *Machine, proto: u32) vm.Outcome {
        return vm.runMain(&m.vm, proto, vm.nil);
    }

    pub fn failureText(m: *Machine) []const u8 {
        return m.gen.failureText();
    }

    /// A function object of the function `idx`.
    pub fn function(m: *Machine, idx: u32) vm.Value {
        return vm.newFunction(&m.vm, idx);
    }

    /// Run the main function of the program and the threads that it spawns.
    /// Gives the exit code: 1 when the main thread does not catch a throw.
    pub fn run(m: *Machine, main_proto: u32) u8 {
        return switch (vm.runMain(&m.vm, main_proto, vm.nil)) {
            .value => 0,
            .thrown => |x| blk: {
                vm.printUncaught(x);
                break :blk 1;
            },
            .waits => 1,
        };
    }

    /// Call a function now (see vm.callSync).
    pub fn call(m: *Machine, f: vm.Value, args: []const vm.Value) vm.Outcome {
        return vm.callSync(&m.vm, f, args);
    }

    /// Serialize this compiled machine to portable bytecode (bytecode.zig).
    pub fn encodeBytecode(
        m: *const Machine,
        a: std.mem.Allocator,
        main_proto: u32,
        own: []const []const u8,
        namespaces: []const []const u8,
    ) bytecode.EncodeError![]u8 {
        const n_globals = m.gen.global_count;
        const globals = try a.alloc(bytecode.GlobalMeta, n_globals);
        for (0..n_globals) |i| {
            const init_val = m.gen.global_init.items[i];
            const fn_idx: ?u32 = if (init_val != 0) @intCast(vm.word(init_val, 1).* & 0xffff_ffff) else null;
            globals[i] = .{
                .name = m.gen.global_names.items[i],
                .defs = 0,
                .fn_idx = fn_idx,
            };
        }
        var it = m.gen.globals.iterator();
        while (it.next()) |e| {
            const gl = e.value_ptr.*;
            globals[gl.slot].defs = gl.defs;
            globals[gl.slot].fn_idx = gl.fn_idx;
        }
        return bytecode.encode(a, .{
            .main_proto = main_proto,
            .protos = m.gen.protos.items,
            .fns = m.gen.fns.items,
            .consts = m.gen.consts.items,
            .globals = globals,
            .own = own,
            .namespaces = namespaces,
            .locs = m.gen.locs.items,
            .files = m.gen.files.items,
        });
    }

    /// Load the bytecode of compileMore into this empty machine. Gives the
    /// number of a function that runs it, as compileMore does.
    pub fn loadMore(m: *Machine, data: []const u8) bytecode.DecodeError!u32 {
        const proto = try m.loadBytecode(data);
        // A machine that compiled the forms of a unit shares nothing.
        m.gen.program_globals = std.math.maxInt(u32);
        const idx = m.gen.wrap(proto) catch return error.OutOfMemory;
        m.sync();
        return idx;
    }

    /// The machine must be empty: the bytecode numbers its constants, globals,
    /// and protos from 0.
    fn loadDecoded(m: *Machine, d: bytecode.Decoded) bytecode.DecodeError!void {
        std.debug.assert(m.gen.protos.items.len == 0 and m.gen.consts.items.len == 0 and m.gen.global_init.items.len == 0);
        if (d.n_consts > m.gen.consts.capacity or d.n_globals > m.gen.global_init.capacity) return error.Damaged;
        m.gen.protos = .fromOwnedSlice(d.protos);
        m.gen.fns = .fromOwnedSlice(d.fns);
        m.gen.global_names = .fromOwnedSlice(d.global_names);
        m.gen.locs = .fromOwnedSlice(d.locs);
        m.gen.files = .fromOwnedSlice(d.files);
        // The rooms are fresh anonymous mmap pages, so they are zero (not loaded
        // yet), and pages that the program does not use are never touched.
        m.gen.consts.items.len = d.n_consts;
        m.gen.global_init.items.len = d.n_globals;
        m.lazy_consts = d.lazy_consts;
        m.vm.const_loader = bytecode.LazyConsts.load;
        m.vm.const_ctx = &m.lazy_consts;
        m.vm.global_fns = d.global_fns;
        m.gen.global_count = d.n_globals;
        m.gen.program_globals = m.gen.global_count;
        m.sync();
    }

    fn hydrateMeta(m: *Machine, global_meta: []const bytecode.GlobalMeta, own: []const []const u8, namespaces: []const []const u8) std.mem.Allocator.Error!void {
        const a = m.gen.arena;
        try m.gen.proto_names.appendNTimes(a, "", m.gen.protos.items.len);
        try m.gen.globals.ensureUnusedCapacity(a, @intCast(global_meta.len));
        for (global_meta, 0..) |g, slot| {
            m.gen.globals.putAssumeCapacity(g.name, .{
                .slot = @intCast(slot),
                .defs = g.defs,
                .fn_idx = g.fn_idx,
            });
        }
        try m.gen.own.ensureUnusedCapacity(a, @intCast(own.len));
        for (own) |name| m.gen.own.putAssumeCapacity(name, {});
        m.gen.shared_ns = namespaces;
    }

    /// Load compiled bytecode into this empty machine so it can run and
    /// compile more modules with `load-file`.
    pub fn loadBytecode(m: *Machine, data: []const u8) bytecode.DecodeError!u32 {
        const d = try bytecode.decode(m.gen.arena, data);
        try m.loadDecoded(d);
        try m.hydrateMeta(d.global_meta, d.own, d.namespaces);
        return d.main_proto;
    }

    /// Load compiled bytecode for running a `--with-compiler` program, deferring
    /// compiler-only metadata (`globals`, `own`, `shared_ns`, `proto_names`)
    /// until `ensureCompilerMeta` is called on the first `load-file`.
    /// `data` must stay alive until `ensureCompilerMeta` finishes.
    pub fn loadBytecodeLazy(m: *Machine, data: []const u8) bytecode.DecodeError!u32 {
        const d = try bytecode.decodeFast(m.gen.arena, data);
        try m.loadDecoded(d);
        m.pending_meta = d.pending_meta;
        return d.main_proto;
    }

    /// Hydrate compiler metadata deferred by `loadBytecodeLazy`.
    pub fn ensureCompilerMeta(m: *Machine) bytecode.DecodeError!void {
        const pm = m.pending_meta orelse return;
        const meta = try bytecode.decodeMeta(m.gen.arena, pm);
        try m.hydrateMeta(meta.global_meta, meta.own, meta.namespaces);
        m.pending_meta = null;
    }
};

// ---- Roots ----

var machines: std.ArrayList(*Machine) = .empty;
var next_hook: ?*const fn () void = null;
var hooked = false;

fn addRoots(m: *Machine) !void {
    if (!hooked) {
        hooked = true;
        // The hook of sched.zig first: mainStack sets it up. Ours calls it.
        _ = sched.mainStack();
        next_hook = heap.root_hook;
        heap.root_hook = &markRoots;
    }
    try machines.append(std.heap.c_allocator, m);
}

fn removeRoots(m: *Machine) void {
    for (machines.items, 0..) |x, i| if (x == m) {
        _ = machines.swapRemove(i);
        return;
    };
}

/// The roots of the machines: the constants and globals in use, and the
/// kept values. Then the roots of sched.zig (the threads that wait).
fn markRoots() void {
    for (machines.items) |m| {
        for (m.gen.consts.items) |x| heap.markValue(x);
        for (m.gen.global_init.items) |x| heap.markValue(x);
        for (m.kept.items) |x| heap.markValue(x);
    }
    if (next_hook) |next| next();
}

// ---- Errors ----

pub fn fail(msg: []const u8) u8 {
    return bytecode.fail(msg);
}

pub fn failFmt(gpa: std.mem.Allocator, comptime fmt: []const u8, args: anytype) u8 {
    const msg = std.fmt.allocPrint(gpa, fmt, args) catch return 1;
    defer gpa.free(msg);
    return fail(msg);
}

/// The same strings, as plain slices.
pub fn plainArgs(arena: std.mem.Allocator, argv: []const [:0]const u8) ![]const []const u8 {
    return bytecode.plainArgs(arena, argv);
}

test "compiled bytecode survives a round trip and runs the same" {
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try vmhost.init(.{});

    const src =
        \\(defn f
        \\  ([x] (f x 10))
        \\  ([x y] (clojure.core/+ x y))
        \\  ([x y & more] (clojure.core/+ x y (clojure.core/count more))))
        \\(defn make [k] (fn [x] (clojure.core/+ k x)))
        \\(def g (make 5))
        \\(def c [1 1.5 ##Inf :kw 'sym "hi" '() '(a b) {:k 2} #{3 4}])
        \\(clojure.core/println (f 3) (f 3 4) (f 1 2 3 4) (g 7) (clojure.core/apply clojure.core/+ [1 2 3]) (clojure.core/count c) (try (clojure.core/throw :boom) (catch e e)))
    ;
    const forms = try reader.readAll(a, src);
    const bc = blk: {
        const m = try Machine.create(gpa);
        defer m.destroy();
        const main_proto = m.compile(.{ .forms = forms, .own = &.{ "f", "make", "g", "c" }, .namespaces = &.{"clojure.core"} }).?;
        break :blk try m.encodeBytecode(a, main_proto, &.{ "f", "make", "g", "c" }, &.{"clojure.core"});
    };

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(vmhost.allocator);
    vmhost.capture = &out;
    defer vmhost.capture = null;

    const m2 = try Machine.create(gpa);
    defer m2.destroy();
    const main2 = try m2.loadBytecode(bc);
    try std.testing.expectEqual(@as(u8, 0), m2.run(main2));
    try std.testing.expectEqualStrings("13 7 5 12 6 10 :boom\n", out.items);
    try std.testing.expect(m2.gen.own.contains("f"));
    // The names of the functions are in the bytecode, for a stack trace.
    var named = false;
    for (m2.vm.protos) |p| {
        if (std.mem.eql(u8, p.name, "f")) named = true;
    }
    try std.testing.expect(named);
    try std.testing.expectEqualStrings("clojure.core", m2.gen.shared_ns[0]);
    try std.testing.expectError(error.Damaged, bytecode.decode(a, "not bytecode"));

    // A damaged constant fails the decode, before the program uses it.
    {
        const d = try bytecode.decodeFast(a, bc);
        try std.testing.expect(d.n_consts > 0);
        const at = @intFromPtr(d.lazy_consts.const_bytes.ptr) - @intFromPtr(bc.ptr);
        const bad = try a.dupe(u8, bc);
        bad[at] = 0xff;
        try std.testing.expectError(error.Damaged, bytecode.decodeFast(a, bad));
        try std.testing.expectError(error.Damaged, bytecode.decode(a, bad));
    }

    // Lazy load runs without populating compiler maps or decoding constants/globals, then hydrates on demand.
    out.clearRetainingCapacity();
    const m3 = try Machine.create(gpa);
    defer m3.destroy();
    const main3 = try m3.loadBytecodeLazy(bc);
    try std.testing.expectEqual(@as(usize, 0), m3.gen.globals.count());
    try std.testing.expectEqual(@as(usize, 0), m3.gen.own.count());
    for (m3.gen.consts.items) |c| try std.testing.expectEqual(@as(u64, 0), c);
    for (m3.gen.global_init.items) |g| try std.testing.expectEqual(@as(u64, 0), g);
    try std.testing.expectEqual(@as(u8, 0), m3.run(main3));
    try std.testing.expectEqualStrings("13 7 5 12 6 10 :boom\n", out.items);
    try m3.ensureCompilerMeta();
    try std.testing.expect(m3.gen.own.contains("f"));
    try std.testing.expect(m3.gen.globals.contains("f"));
    try std.testing.expectEqualStrings("clojure.core", m3.gen.shared_ns[0]);
}
