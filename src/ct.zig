//! Macros run in the VM, at compile time (ADR 0006). A `Runner`
//! has a machine (vmrun.zig) with the core functions, the forms that came
//! before the macro call, and the functions of the macros that the program
//! defined so far. Forms that come later are compiled on top. A call of a
//! macro makes values of the argument forms, calls the function of the
//! macro at once (vm.callSync), and reads the result back as a form.
//!
//! While a macro runs, the host is not live (vmhost.zig): its output
//! goes to standard error, so the code does not depend on the terminal.
const std = @import("std");
const Allocator = std.mem.Allocator;
const reader = @import("reader.zig");
const Form = reader.Form;
const codec = @import("formcodec.zig");
const vm = @import("vm.zig");
const vmrun = @import("vmrun.zig");
const vmhost = @import("vmhost.zig");
const val = @import("rt/val.zig");
const hostcall = @import("rt/hostcall.zig");

pub const Error = error{ NoSuchMacro, MacroFailed, BadMacroResult, IntegerTooBig } || codec.DecodeError;

pub const MacroDef = struct { name: []const u8, function: Form };

/// Prefix for pre-compiled core macros in `core_code` (ADR 0010).
const core_macro_prefix = "%core-macro/";

/// Compile the core library and its macros into bytecode for `Runner.core_code`.
/// Each macro is compiled as a top-level `defn`, so decoding the bytecode
/// materializes its function object directly in `global_init`.
pub fn compileCore(gpa: Allocator, arena: Allocator, core_forms: []const Form, macro_defs: []const MacroDef) ![]u8 {
    try vmhost.reserve();
    const m = try vmrun.Machine.create(gpa);
    defer m.destroy();
    const all = try arena.alloc(Form, core_forms.len + macro_defs.len);
    @memcpy(all[0..core_forms.len], core_forms);
    for (macro_defs, 0..) |d, i| {
        std.debug.assert(d.function == .list and d.function.list.len >= 3 and
            d.function.list[0] == .symbol and std.mem.eql(u8, d.function.list[0].symbol, "fn"));
        const items = try arena.alloc(Form, d.function.list.len + 1);
        items[0] = .{ .symbol = "defn" };
        items[1] = .{ .symbol = try std.mem.concat(arena, u8, &.{ core_macro_prefix, d.name }) };
        @memcpy(items[2..], d.function.list[1..]);
        all[core_forms.len + i] = .{ .list = items };
    }
    const idx = m.compileMore(all, &.{}) orelse return error.MacroFailed;
    return m.encodeBytecode(arena, m.gen.fns.items[idx].fixed[0], &.{}, &.{});
}

pub const Runner = struct {
    gpa: Allocator,
    /// The forms that come before a macro call: the core library, already
    /// expanded. The definitions of the program are in `program`.
    core: []const Form,
    defs: std.ArrayList(MacroDef) = .empty,
    /// Macros added with `addMacro` that have not been compiled yet (compiled lazily on first use).
    pending: std.StringHashMapUnmanaged(Form) = .empty,
    /// The text of the last failure.
    message: []const u8 = "",
    /// What answers `%compiler` in a macro.
    compiler: ?*const fn (ctx: ?*anyopaque, query: []const u8, arg: []const u8) ?[]const u8 = null,
    compiler_ctx: ?*anyopaque = null,

    machine: ?*vmrun.Machine = null,
    /// `core` and its macros, compiled when clozy was built (ADR 0010). Empty: compile it.
    core_code: []const u8 = "",
    /// True once `core_code` (with its pre-compiled core macros) has been loaded into `machine`.
    core_macros_loaded: bool = false,
    /// How many forms of `core` the machine has.
    built_core: usize = 0,
    /// The definitions of the program that a macro can call, in the order of the program.
    /// They are compiled only when a macro that is used names one of them.
    program: std.ArrayList(Form) = .empty,
    /// How many forms of `program` the machine has.
    built_program: usize = 0,
    /// The names that the forms of `program` after `built_program` define.
    waiting: std.StringHashMapUnmanaged(void) = .empty,
    /// The symbols in the form of each definition of `program`, by the name that it defines.
    /// A macro reaches a definition through the functions that it calls.
    program_mentions: std.StringHashMapUnmanaged([]const []const u8) = .empty,
    /// The names that the machine has from `program`. The other names of the machine are
    /// the core library.
    program_defined: std.StringHashMapUnmanaged(void) = .empty,
    /// The symbols in the function of each macro that is used, by name of the macro.
    mentions: std.StringHashMapUnmanaged([]const []const u8) = .empty,
    /// The function of each compiled macro: an index in `machine.kept`.
    functions: std.StringHashMapUnmanaged(usize) = .empty,

    pub fn init(gpa: Allocator, core: []const Form) Runner {
        return .{ .gpa = gpa, .core = core };
    }

    pub fn deinit(r: *Runner) void {
        if (r.machine) |m| m.destroy();
        r.functions.deinit(r.gpa);
        r.pending.deinit(r.gpa);
        r.defs.deinit(r.gpa);
        r.program.deinit(r.gpa);
        r.waiting.deinit(r.gpa);
        r.program_defined.deinit(r.gpa);
        var pit = r.program_mentions.valueIterator();
        while (pit.next()) |names| r.gpa.free(names.*);
        r.program_mentions.deinit(r.gpa);
        var it = r.mentions.valueIterator();
        while (it.next()) |names| r.gpa.free(names.*);
        r.mentions.deinit(r.gpa);
    }

    /// Let the macros that are used from now on call the definition `form`, which
    /// defines `name`.
    pub fn addProgramForm(r: *Runner, name: []const u8, form: Form) Allocator.Error!void {
        var found: std.ArrayList([]const u8) = .empty;
        errdefer found.deinit(r.gpa);
        try r.collectMentions(form, &found);
        const owned = try found.toOwnedSlice(r.gpa);
        errdefer r.gpa.free(owned);
        const slot = try r.program_mentions.getOrPut(r.gpa, name);
        if (slot.found_existing) r.gpa.free(slot.value_ptr.*);
        slot.value_ptr.* = owned;
        try r.waiting.put(r.gpa, name, {});
        try r.program.append(r.gpa, form);
    }

    fn collectMentions(r: *Runner, f: Form, out: *std.ArrayList([]const u8)) Allocator.Error!void {
        switch (f) {
            .symbol => |name| try out.append(r.gpa, name),
            .list, .vector, .map, .set => |items| for (items) |x| try r.collectMentions(x, out),
            else => {},
        }
    }

    /// True when the macro `name` reaches a definition of the program that the machine
    /// does not have yet: it names the definition, or a function of the program that
    /// names it, and so on. The function of a macro that was compiled before, such as
    /// a macro of the core library, has no entry and names none.
    fn needsProgram(r: *Runner, name: []const u8) Allocator.Error!bool {
        if (r.pending.get(name)) |function| {
            var found: std.ArrayList([]const u8) = .empty;
            errdefer found.deinit(r.gpa);
            try r.collectMentions(function, &found);
            const owned = try found.toOwnedSlice(r.gpa);
            errdefer r.gpa.free(owned);
            const slot = try r.mentions.getOrPut(r.gpa, name);
            if (slot.found_existing) r.gpa.free(slot.value_ptr.*);
            slot.value_ptr.* = owned;
        }
        if (r.waiting.count() == 0) return false;
        const names = r.mentions.get(name) orelse return false;
        // Most macros name no function of the program. They need no list of the names.
        var reaches = false;
        for (names) |n| {
            if (r.waiting.contains(n)) return true;
            if (r.program_mentions.contains(n)) reaches = true;
        }
        if (!reaches) return false;
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        defer seen.deinit(r.gpa);
        var todo: std.ArrayList([]const u8) = .empty;
        defer todo.deinit(r.gpa);
        try todo.appendSlice(r.gpa, names);
        while (todo.pop()) |n| {
            if ((try seen.getOrPut(r.gpa, n)).found_existing) continue;
            if (r.waiting.contains(n)) return true;
            if (r.program_mentions.get(n)) |next| try todo.appendSlice(r.gpa, next);
        }
        return false;
    }

    /// Compile the definitions of the program that the machine does not have yet. A
    /// definition of a name of the core library is left out: the functions of the
    /// core library, which are compiled already, call that name too.
    fn compileProgram(r: *Runner, m: *vmrun.Machine, arena: Allocator) Error!void {
        var forms: std.ArrayList(Form) = .empty;
        for (r.program.items[r.built_program..]) |f| {
            const defined = f.list[1].symbol;
            if (m.gen.globals.contains(defined) and !r.program_defined.contains(defined)) continue;
            try forms.append(arena, f);
            try r.program_defined.put(r.gpa, defined, {});
        }
        r.waiting.clearRetainingCapacity();
        if (forms.items.len == 0) {
            r.built_program = r.program.items.len;
            return;
        }
        const idx = m.compileMore(forms.items, &.{}) orelse {
            r.message = try std.fmt.allocPrint(arena, "cannot compile the code before the macro: {s}", .{m.failureText()});
            return error.MacroFailed;
        };
        r.built_program = r.program.items.len;
        try r.runForms(m, idx);
    }

    /// A macro: `function` is the form of a function that takes the arguments of the macro.
    pub fn addMacro(r: *Runner, name: []const u8, function: Form) Allocator.Error!void {
        try r.defs.append(r.gpa, .{ .name = name, .function = function });
        try r.pending.put(r.gpa, name, function);
        _ = r.functions.remove(name);
    }

    /// Run a function of no arguments of the machine, with the host not live.
    fn runQuiet(r: *Runner, m: *vmrun.Machine, f: vm.Value, args: []const vm.Value) vm.Outcome {
        const saved_live = vmhost.live;
        const saved_hook = vmhost.compiler_hook;
        const saved_ctx = vmhost.compiler_ctx;
        vmhost.live = false;
        vmhost.compiler_hook = r.compiler;
        vmhost.compiler_ctx = r.compiler_ctx;
        defer {
            vmhost.live = saved_live;
            vmhost.compiler_hook = saved_hook;
            vmhost.compiler_ctx = saved_ctx;
        }
        return m.call(f, args);
    }

    /// Bring the machine up to date with `core`.
    fn ensureCore(r: *Runner, arena: Allocator) Error!*vmrun.Machine {
        if (r.machine == null) {
            vmhost.reserve() catch return error.OutOfMemory;
            r.machine = vmrun.Machine.create(r.gpa) catch return error.OutOfMemory;
            // A program can define a function again, and a macro that was compiled before must
            // call the new one.
            r.machine.?.gen.interactive = true;
        }
        const m = r.machine.?;
        if (!r.core_macros_loaded and r.core_code.len > 0) {
            const idx = m.loadMore(r.core_code) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                // The build made the bytes, so this is a fault of clozy.
                error.Damaged => @panic("the compiled core library is damaged"),
            };
            r.core_macros_loaded = true;
            try r.runForms(m, idx);
        }
        if (r.built_core < r.core.len) {
            const idx = m.compileMore(r.core[r.built_core..], &.{}) orelse {
                r.message = try std.fmt.allocPrint(arena, "cannot compile the code before the macro: {s}", .{m.failureText()});
                return error.MacroFailed;
            };
            r.built_core = r.core.len;
            try r.runForms(m, idx);
        }
        return m;
    }

    /// Run the function of no arguments that makes the definitions of some forms.
    fn runForms(r: *Runner, m: *vmrun.Machine, idx: u32) Error!void {
        switch (r.runQuiet(m, m.function(idx), &.{})) {
            .value => {},
            else => {
                r.message = "the code before the macro failed";
                return error.MacroFailed;
            },
        }
    }

    /// Return the compiled function value for macro `name`, compiling it lazily if pending.
    fn resolveMacro(r: *Runner, m: *vmrun.Machine, arena: Allocator, name: []const u8) Error!vm.Value {
        if (r.pending.getEntry(name)) |entry| {
            const stored_name = entry.key_ptr.*;
            const function = entry.value_ptr.*;
            const idx = m.compileMore(&.{function}, &.{}) orelse {
                r.message = try std.fmt.allocPrint(arena, "cannot compile the macro {s}: {s}", .{ stored_name, m.failureText() });
                return error.MacroFailed;
            };
            const f = switch (r.runQuiet(m, m.function(idx), &.{})) {
                .value => |x| x,
                else => {
                    r.message = "the macro cannot be made";
                    return error.MacroFailed;
                },
            };
            m.kept.appendBounded(f) catch return error.OutOfMemory;
            try r.functions.put(r.gpa, stored_name, m.kept.items.len - 1);
            _ = r.pending.remove(stored_name);
            return f;
        }
        if (r.functions.get(name)) |at| return m.kept.items[at];
        if (r.core_macros_loaded) {
            var buf: [256]u8 = undefined;
            const key = if (core_macro_prefix.len + name.len <= buf.len) blk: {
                @memcpy(buf[0..core_macro_prefix.len], core_macro_prefix);
                @memcpy(buf[core_macro_prefix.len..][0..name.len], name);
                break :blk buf[0 .. core_macro_prefix.len + name.len];
            } else try std.mem.concat(arena, u8, &.{ core_macro_prefix, name });
            if (m.gen.globals.get(key)) |gl| {
                const f = m.gen.global_init.items[gl.slot];
                if (f != 0) return f;
                if (gl.fn_idx) |idx| {
                    const created = m.function(idx);
                    m.gen.global_init.items[gl.slot] = created;
                    return created;
                }
            }
        }
        return error.NoSuchMacro;
    }

    /// Call the macro `name` with `args`. The result is a form in `arena`.
    pub fn expand(r: *Runner, arena: Allocator, name: []const u8, args: []const Form) Error!Form {
        const m = try r.ensureCore(arena);
        if (try r.needsProgram(name)) try r.compileProgram(m, arena);
        const f = try r.resolveMacro(m, arena, name);
        const values = try arena.alloc(vm.Value, args.len);
        for (args, values) |a, *v| v.* = m.gen.quoted(a) catch {
            if (std.mem.startsWith(u8, m.gen.failure, "IntegerTooBig")) return error.IntegerTooBig;
            return error.BadMacroResult;
        };
        const result = switch (r.runQuiet(m, f, values)) {
            .value => |x| x,
            .thrown => |x| {
                r.message = describe(arena, x);
                return error.MacroFailed;
            },
            .waits => {
                r.message = "a macro cannot wait";
                return error.MacroFailed;
            },
        };
        return toForm(arena, result) catch |err| switch (err) {
            error.NotCode => error.BadMacroResult,
            else => err,
        };
    }
};

const Encode = struct { x: vm.Value, out: vm.Value = 0 };

fn encodeInvoke(raw: ?*anyopaque) callconv(.c) void {
    const e: *Encode = @ptrCast(@alignCast(raw.?));
    e.out = hostcall.encodeToObject(e.x);
}

/// The form of a value, as the runtime writes it (formcodec). A value that
/// is not code, such as a function, makes the runtime throw: NotCode.
fn toForm(arena: Allocator, x: vm.Value) codec.DecodeError!Form {
    var e: Encode = .{ .x = x };
    var result: ?*const anyopaque = null;
    if (vm.clozy_native_call(encodeInvoke, &e, &result) != 0) return error.NotCode;
    var rd: codec.Reader = .{ .bytes = val.stringBytes(e.out) };
    return codec.decode(arena, &rd);
}

/// The text of an exception that a macro threw: its :message, or the value.
fn describe(arena: Allocator, x: vm.Value) []const u8 {
    const form = toForm(arena, x) catch return "the macro threw an exception";
    if (form == .map) {
        var i: usize = 0;
        while (i + 1 < form.map.len) : (i += 2) {
            if (form.map[i] == .keyword and std.mem.eql(u8, form.map[i].keyword, "message") and form.map[i + 1] == .string) return form.map[i + 1].string;
        }
    }
    return "the macro threw an exception";
}

test "a macro runs in the VM" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // Forms in the core language: no macros inside.
    const core = try reader.readAll(arena, "(defn pair [a b] (list a b))");
    const fns = try reader.readAll(arena, "(fn [x & more] (list 'if x (apply pair more)))");
    const bad = try reader.readAll(arena, "(fn [x] (+ \"no\" 1))");
    var r = Runner.init(std.testing.allocator, core);
    defer r.deinit();
    try r.addMacro("m", fns[0]);
    try r.addMacro("bad", bad[0]);
    const args = try reader.readAll(arena, "a b c");
    const out = try r.expand(arena, "m", args);
    try std.testing.expect(out == .list and out.list.len == 3);
    try std.testing.expectEqualStrings("if", out.list[0].symbol);
    try std.testing.expectEqualStrings("a", out.list[1].symbol);
    try std.testing.expect(out.list[2] == .list and out.list[2].list.len == 2);
    // Again, and a macro that fails.
    _ = try r.expand(arena, "m", args);
    try std.testing.expectError(error.MacroFailed, r.expand(arena, "bad", args));
    try std.testing.expectEqualStrings("ArityMismatch", r.message);
    try std.testing.expectError(error.NoSuchMacro, r.expand(arena, "nope", args));
}
