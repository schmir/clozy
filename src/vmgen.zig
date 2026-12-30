//! The code generator of the VM (ADR 0001): a program in the core language
//! (ADR 0007) to the instructions of vm.zig.
//!
//! The input is what the expander gives, after the removal of unused
//! definitions: literals, names, if, do, let, loop, recur, fn (several
//! arities, a rest parameter, a name), def, defn, try, quote, and calls.
//!
//! Registers are allocated like a stack: locals first, temps above them.
//! A call puts its arguments in a window above the live registers, with
//! three header words below the window (see vm.zig). A builtin gets a
//! window with one free register below it, slot 0 of its frame.
//!
//! Names: a local, a captured value, the name of the fn itself, a global
//! (def, defn), or a builtin. A defn that is defined once gets a function
//! object before the program runs, and a call with a fixed number of
//! arguments goes straight to its proto. The other top-level forms run in
//! order in the main function.
//!
//! The collector runs at a poll: at the start of a function and before the
//! jump of a recur, when that code allocates itself.

const std = @import("std");
const reader = @import("reader.zig");
const vm = @import("vm.zig");
const rt_names = @import("rt/names.zig");
const val = @import("rt/val.zig");
const seq = @import("rt/seq.zig");
const vec = @import("rt/vec.zig");
const hamt = @import("rt/hamt.zig");
const hset = @import("rt/hset.zig");
const heap = @import("rt/heap.zig");

const Form = reader.Form;
const Ins = vm.Ins;

const Error = error{ Unsupported, OutOfMemory };

const nil_v: u64 = vm.nil;
const false_v: u64 = vm.false_;
const true_v: u64 = vm.true_;

/// The variables that a recur (or a self tail call) sets, and where it jumps.
const LoopCtx = struct {
    first: u16,
    n: u16,
    head: usize,
    /// Set when the body is (if cond ...) and cond is a cheap test. Then a
    /// recur tests cond itself and jumps into the right branch, so the loop
    /// has no extra jump back to the test.
    inv: ?struct { cond: Form, then_l: usize, else_l: usize, n_locals: usize } = null,
    in_then: bool = false,
    /// The body allocates, so a recur polls the collector.
    may_alloc: bool = false,
};

/// Where the value of a form in tail position goes: returned, or put in a
/// register followed by a jump to the end of a form that is not in tail
/// position.
const Tail = union(enum) {
    ret,
    /// recur_ok: the form is in tail position of a loop body, so a recur
    /// may be here. It is not for an if or let whose value is used.
    dst: struct { reg: u16, end: usize, recur_ok: bool = false },
};

const Ref = union(enum) { local: u16, up: u16, self };

/// The captured values of a fn. All its arities share them.
const Captures = struct {
    list: std.ArrayList(vm.Capture) = .empty,
    names: std.ArrayList([]const u8) = .empty,
};

/// One arity of a function, while it is compiled.
const Fn = struct {
    parent: ?*Fn,
    /// The name of a named fn: the function itself.
    self_name: ?[]const u8 = null,
    /// For a defn: the global name, the proto of this arity, and its
    /// function, for self tail calls and direct calls between arities.
    global: ?[]const u8 = null,
    proto: u32,
    caps: *Captures,
    code: std.ArrayList(Ins) = .empty,
    labels: std.ArrayList(usize) = .empty,
    fixups: std.ArrayList(struct { at: usize, label: usize }) = .empty,
    locals: std.ArrayList(struct { name: []const u8, reg: u16 }) = .empty,
    top: u16 = 0,
    max: u16 = 0,
    loop: ?*LoopCtx = null,
    fn_ctx: LoopCtx = undefined,
    /// A rest parameter: no self tail call.
    has_rest: bool = false,
    trys: std.ArrayList(struct { start: usize, end: usize, target: usize, reg: u16 }) = .empty,
    /// The place of each instruction of `code` (an index of `Gen.locs`, or `vm.no_loc`).
    locs: std.ArrayList(u32) = .empty,
};

const Global = struct {
    slot: u32,
    /// How many top-level forms define the name.
    defs: u32 = 0,
    /// A defn that is the only definition: its function.
    fn_idx: ?u32 = null,
};

pub const Gen = struct {
    arena: std.mem.Allocator,
    globals: std.StringHashMapUnmanaged(Global) = .empty,
    global_count: u32 = 0,
    /// The initial values of the globals: function objects of the defns.
    global_init: std.ArrayList(vm.Value) = .empty,
    global_names: std.ArrayList([]const u8) = .empty,
    protos: std.ArrayList(vm.Proto) = .empty,
    proto_names: std.ArrayList([]const u8) = .empty,
    fns: std.ArrayList(vm.FnInfo) = .empty,
    consts: std.ArrayList(u64) = .empty,
    builtin_consts: std.AutoHashMapUnmanaged(usize, u32) = .empty,
    /// What went wrong, for the message, and where (see failureText).
    failure: []const u8 = "",
    failure_at: ?reader.Location = null,
    /// Where the top-level form is that compiles now (formatted lazily on failure).
    at: ?reader.Location = null,
    /// Directory prefix stripped from file paths in `failureText`.
    cwd: []const u8 = "",
    /// The names that the program defines in its own code (from vm-dump). A
    /// loaded file does not share them: it has its own.
    own: std.StringHashMapUnmanaged(void) = .empty,
    /// The libraries that the program ran, which a loaded file shares.
    shared_ns: []const []const u8 = &.{},
    /// While a loaded file compiles: its own globals for names that the
    /// program defines itself. They come before the globals of the program.
    overrides: ?*std.StringHashMapUnmanaged(Global) = null,
    /// The number of globals of the program itself (vmrun.zig sets it after
    /// the program is compiled). A loaded file can share only these.
    program_globals: u32 = std.math.maxInt(u32),
    /// The position of each top-level form of the unit that compiles now.
    form_at: std.AutoHashMapUnmanaged(usize, ?reader.Location) = .empty,
    /// REPL: no direct calls and no early defn binding, so a redefinition takes effect.
    interactive: bool = false,
    /// Where each list of the source is, by the address of its items (from the
    /// expander). Without it, an instruction has the place of its top-level form.
    spans: ?*const std.AutoHashMapUnmanaged(usize, reader.Location) = null,
    /// The places of the instructions, for a stack trace. See vm.Loc.
    locs: std.ArrayList(vm.Loc) = .empty,
    files: std.ArrayList([]const u8) = .empty,
    loc_map: std.AutoHashMapUnmanaged(vm.Loc, u32) = .empty,
    file_map: std.StringHashMapUnmanaged(u32) = .empty,
    /// For each source, the offset of the start of each line, by the address of the source.
    line_starts: std.AutoHashMapUnmanaged(usize, []const u32) = .empty,
    /// The place of the instructions that are emitted now.
    cur_loc: u32 = vm.no_loc,

    /// A loaded file sees its own globals (overrides) and those of the
    /// program, not those of files that were loaded before it.
    fn lookup(g: *Gen, name: []const u8) ?Global {
        if (g.overrides) |o| if (o.get(name)) |gl| return gl;
        return g.programGlobal(name);
    }

    fn lookupPtr(g: *Gen, name: []const u8) ?*Global {
        if (g.overrides) |o| if (o.getPtr(name)) |gl| return gl;
        const gl = g.globals.getPtr(name) orelse return null;
        if (g.overrides != null and gl.slot >= g.program_globals) return null;
        return gl;
    }

    /// A global of the program. While a file loads, a global that a file
    /// loaded before gave is not one.
    fn programGlobal(g: *Gen, name: []const u8) ?Global {
        const gl = g.globals.get(name) orelse return null;
        if (g.overrides != null and gl.slot >= g.program_globals) return null;
        return gl;
    }

    /// A global for a name that a def or defn of the unit gives. Each loaded
    /// file has its own (the definitions of the libraries of the program are
    /// left out of it, see unit).
    fn defineGlobal(g: *Gen, name: []const u8) Error!*Global {
        const map = if (g.overrides) |o| o else &g.globals;
        if (map.getPtr(name)) |gl| return gl;
        if (g.global_count >= g.global_init.capacity) return g.fail("Unsupported: too many globals", .{});
        const slot = g.global_count;
        std.debug.assert(g.global_names.items.len == slot and g.global_init.items.len == slot);
        // Everything that can fail comes first, so that a failure changes nothing.
        try g.global_names.ensureUnusedCapacity(g.arena, 1);
        const entry = try map.getOrPut(g.arena, name);
        entry.value_ptr.* = .{ .slot = slot };
        g.global_names.appendAssumeCapacity(name);
        g.global_init.appendAssumeCapacity(0);
        g.global_count += 1;
        return entry.value_ptr;
    }

    /// Fail to compile. The text starts with the name of the error, as
    /// clozy names it (IntegerTooBig, RecurNotTail, BadForm, Unsupported).
    fn fail(g: *Gen, comptime fmt: []const u8, args: anytype) Error {
        g.failure = std.fmt.allocPrint(g.arena, fmt, args) catch "out of memory";
        g.failure_at = g.at;
        return error.Unsupported;
    }

    /// The text of a compile error, as clozy has it: "file:line:col: Name".
    pub fn failureText(g: *Gen) []const u8 {
        const at = g.failure_at orelse return g.failure;
        const lc = reader.lineCol(at.src, at.pos);
        return std.fmt.allocPrint(g.arena, "{s}:{d}:{d}: {s}", .{ at.displayFile(g.cwd), lc.line, lc.col, g.failure }) catch g.failure;
    }

    // ---- Registers, labels, code ----

    fn alloc(_: *Gen, f: *Fn) u16 {
        const r = f.top;
        f.top += 1;
        f.max = @max(f.max, f.top);
        return r;
    }

    fn newLabel(g: *Gen, f: *Fn) Error!usize {
        try f.labels.append(g.arena, std.math.maxInt(usize));
        return f.labels.items.len - 1;
    }

    fn place(_: *Gen, f: *Fn, l: usize) void {
        f.labels.items[l] = f.code.items.len;
    }

    fn emit(g: *Gen, f: *Fn, i: Ins) Error!void {
        try f.code.append(g.arena, i);
        try f.locs.append(g.arena, g.cur_loc);
    }

    /// The index in `locs` of a place in the source.
    fn locOf(g: *Gen, at: reader.Location) Error!u32 {
        const starts = g.line_starts.get(@intFromPtr(at.src.ptr)) orelse blk: {
            var list: std.ArrayList(u32) = .empty;
            try list.append(g.arena, 0);
            for (at.src, 0..) |c, i| if (c == '\n') try list.append(g.arena, @intCast(i + 1));
            try g.line_starts.put(g.arena, @intFromPtr(at.src.ptr), list.items);
            break :blk list.items;
        };
        const pos: u32 = @intCast(@min(at.pos, at.src.len));
        var lo: usize = 0;
        var hi: usize = starts.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (starts[mid] <= pos) lo = mid + 1 else hi = mid;
        }
        const file_name = at.displayFile(g.cwd);
        const file = g.file_map.get(file_name) orelse blk: {
            try g.files.append(g.arena, file_name);
            const n: u32 = @intCast(g.files.items.len - 1);
            try g.file_map.put(g.arena, file_name, n);
            break :blk n;
        };
        const loc: vm.Loc = .{ .file = file, .line = @intCast(lo), .col = pos - starts[lo - 1] + 1 };
        if (g.loc_map.get(loc)) |i| return i;
        try g.locs.append(g.arena, loc);
        const i: u32 = @intCast(g.locs.items.len - 1);
        try g.loc_map.put(g.arena, loc, i);
        return i;
    }

    /// The place of the list `items` if the expander kept it, else `cur_loc`.
    fn listLoc(g: *Gen, items: []const Form) Error!u32 {
        if (items.len == 0) return g.cur_loc;
        const spans = g.spans orelse return g.cur_loc;
        const at = spans.get(@intFromPtr(items.ptr)) orelse return g.cur_loc;
        return g.locOf(at);
    }

    /// The place of a top-level form that compiles now.
    fn setAt(g: *Gen, at: ?reader.Location) Error!void {
        g.at = at;
        g.cur_loc = if (at) |a| try g.locOf(a) else vm.no_loc;
    }

    fn emitJump(g: *Gen, f: *Fn, i: Ins, l: usize) Error!void {
        try f.fixups.append(g.arena, .{ .at = f.code.items.len, .label = l });
        try g.emit(f, i);
    }

    // ---- Names ----

    fn resolve(g: *Gen, f: *Fn, name: []const u8) Error!?Ref {
        var i = f.locals.items.len;
        while (i > 0) {
            i -= 1;
            if (eq(f.locals.items[i].name, name)) return .{ .local = f.locals.items[i].reg };
        }
        if (f.self_name) |s| if (eq(s, name)) return .self;
        for (f.caps.names.items, 0..) |n, k| {
            if (eq(n, name)) return .{ .up = @intCast(k) };
        }
        const p = f.parent orelse return null;
        const r = try g.resolve(p, name) orelse return null;
        try f.caps.list.append(g.arena, switch (r) {
            .local => |reg| .{ .kind = .local, .idx = reg },
            .up => |k| .{ .kind = .up, .idx = k },
            .self => .{ .kind = .self },
        });
        try f.caps.names.append(g.arena, name);
        return .{ .up = @intCast(f.caps.list.items.len - 1) };
    }

    /// True if the name is not a local, captured or self name here, so a
    /// special form, global or builtin of that name is meant.
    fn free(g: *Gen, f: *Fn, name: []const u8) Error!bool {
        return try g.resolve(f, name) == null;
    }

    fn localReg(g: *Gen, f: *Fn, form: Form) Error!?u16 {
        if (form != .symbol) return null;
        const r = try g.resolve(f, form.symbol) orelse return null;
        return if (r == .local) r.local else null;
    }

    // ---- Constants ----

    fn constIndex(g: *Gen, v: u64) Error!u32 {
        g.consts.appendBounded(v) catch return g.fail("Unsupported: too many constants", .{});
        return @intCast(g.consts.items.len - 1);
    }

    fn loadConst(g: *Gen, f: *Fn, dst: u16, v: u64) Error!void {
        try g.emit(f, .{ .h = vm.op_loadk, .a = dst, .x = @intCast(try g.constIndex(v)) });
    }

    fn builtinValue(g: *Gen, id: usize) Error!u32 {
        if (g.builtin_consts.get(id)) |k| return k;
        const k = try g.constIndex(vm.newBuiltinFunction(id));
        try g.builtin_consts.put(g.arena, id, k);
        return k;
    }

    /// The value of a quoted form, or of a literal that has no code in it.
    /// It is made now, on the heap of the runtime; the constants are a root.
    pub fn quoted(g: *Gen, form: Form) Error!u64 {
        return switch (form) {
            .nil => nil_v,
            .bool => |b| if (b) true_v else false_v,
            .int => |n| blk: {
                if (n > (1 << 62) - 1 or n < -(1 << 62)) return g.fail("IntegerTooBig", .{});
                break :blk vm.fix(n);
            },
            .float => |x| val.newFloat(x),
            .string => |s| val.newString(s),
            .keyword => |k| val.keyword(k),
            .symbol => |s| val.symbol(s),
            .list => |items| blk: {
                if (items.len == 0) break :blk seq.emptyList();
                const vals = try g.arena.alloc(u64, items.len);
                for (items, vals) |x, *o| o.* = try g.quoted(x);
                break :blk seq.listOfSlice(vals);
            },
            .vector => |items| blk: {
                var b = vec.Buf.init(items.len);
                for (items) |x| b.push(try g.quoted(x));
                break :blk b.finish();
            },
            .map => |items| blk: {
                var m = hamt.empty();
                var i: usize = 0;
                while (i < items.len) : (i += 2) m = hamt.assoc(m, try g.quoted(items[i]), try g.quoted(items[i + 1]));
                break :blk m;
            },
            .set => |items| blk: {
                var s = hset.empty();
                for (items) |x| s = hset.add(s, try g.quoted(x));
                break :blk s;
            },
        };
    }

    // ---- Expressions ----

    /// The register that holds the value of form. A local needs no code.
    /// Otherwise the value goes to a new temp; the caller frees it.
    fn operand(g: *Gen, f: *Fn, form: Form) Error!u16 {
        if (try g.localReg(f, form)) |r| return r;
        const t = g.alloc(f);
        try g.expr(f, form, t);
        return t;
    }

    fn expr(g: *Gen, f: *Fn, form: Form, dst: u16) Error!void {
        switch (form) {
            .int => |n| {
                if (n >= std.math.minInt(i32) and n <= std.math.maxInt(i32)) {
                    try g.emit(f, .{ .h = vm.op_loadi, .a = dst, .x = @intCast(n) });
                } else {
                    try g.loadConst(f, dst, try g.quoted(form));
                }
            },
            .nil, .bool, .float, .string, .keyword => try g.loadConst(f, dst, try g.quoted(form)),
            .symbol => |s| try g.symbolValue(f, s, dst),
            .list => |items| try g.listExpr(f, items, dst),
            .vector, .map, .set => |items| {
                if (isConstant(form)) return g.loadConst(f, dst, try g.quoted(form));
                const maker: []const u8 = switch (form) {
                    .vector => core_prefix ++ "%vector",
                    .map => core_prefix ++ "%hash-map",
                    else => core_prefix ++ "%hash-set",
                };
                try g.builtinCall(f, maker, items, dst);
            },
        }
    }

    fn symbolValue(g: *Gen, f: *Fn, s: []const u8, dst: u16) Error!void {
        if (try g.resolve(f, s)) |r| switch (r) {
            .local => |reg| if (reg != dst) try g.emit(f, .{ .h = vm.op_mov, .a = dst, .b = reg }),
            .up => |k| try g.emit(f, .{ .h = vm.op_getup, .a = dst, .b = k }),
            .self => try g.emit(f, .{ .h = vm.op_self, .a = dst }),
        } else if (g.lookup(s)) |gl| {
            try g.emit(f, .{ .h = vm.op_getg, .a = dst, .x = @intCast(gl.slot) });
        } else if (builtinId(s)) |id| {
            try g.emit(f, .{ .h = vm.op_loadk, .a = dst, .x = @intCast(try g.builtinValue(id)) });
        } else if (try g.preludeValue(s)) |k| {
            try g.emit(f, .{ .h = vm.op_loadk, .a = dst, .x = @intCast(k) });
        } else {
            try g.undefinedName(f, s, dst);
        }
    }

    /// The constant of a function of the prelude as a value, such as
    /// `println` or `apply`, when no global has the name.
    fn preludeValue(g: *Gen, name: []const u8) Error!?u32 {
        if (g.lookup(name) != null) return null;
        if (writeMode(name)) |mode| return try g.constIndex(vm.newWriteFunction(mode));
        const which = prelude_op_map.get(name) orelse return null;
        return try g.constIndex(vm.newPreludeFunction(which));
    }

    /// A name that nothing defines yet: a global without a value. Reading
    /// it throws UndefinedGlobal, unless code that runs later defines it
    /// (a macro can use a function that comes after it, as in clozy).
    fn undefinedName(g: *Gen, f: *Fn, s: []const u8, dst: u16) Error!void {
        const gl = try g.refGlobal(s);
        try g.emit(f, .{ .h = vm.op_getg, .a = dst, .x = @intCast(gl.slot) });
    }

    fn refGlobal(g: *Gen, name: []const u8) Error!Global {
        if (g.lookup(name)) |gl| return gl;
        // A name that a loaded file uses and nothing defines is its own.
        return (try g.defineGlobal(name)).*;
    }

    fn listExpr(g: *Gen, f: *Fn, items: []const Form, dst: u16) Error!void {
        if (items.len == 0) return g.loadConst(f, dst, seq.emptyList());
        const saved_loc = g.cur_loc;
        defer g.cur_loc = saved_loc;
        g.cur_loc = try g.listLoc(items);
        const args = items[1..];
        if (items[0] == .keyword and (args.len == 1 or args.len == 2)) {
            // (:k m) is (get m :k), (:k m d) is (get m :k d).
            const call: []const Form = if (args.len == 1) &.{ args[0], items[0] } else &.{ args[0], items[0], args[1] };
            return g.builtinCall(f, core_prefix ++ "get", call, dst);
        }
        if (items[0] == .symbol and try g.free(f, items[0].symbol)) {
            const h = items[0].symbol;
            if (eq(h, "if") or eq(h, "do") or eq(h, "let") or eq(h, "loop")) {
                const end = try g.newLabel(f);
                try g.tail(f, .{ .list = items }, .{ .dst = .{ .reg = dst, .end = end } });
                g.place(f, end);
                return;
            }
            if (eq(h, "quote")) return g.loadConst(f, dst, try g.quoted(args[0]));
            if (eq(h, "%maybe-global") and args.len == 1 and args[0] == .symbol) {
                // The value of the global, or nil when nothing defines it.
                if (g.lookup(args[0].symbol)) |gl| return g.emit(f, .{ .h = vm.op_getg_maybe, .a = dst, .x = @intCast(gl.slot) });
                if (try g.preludeValue(args[0].symbol)) |k| return g.emit(f, .{ .h = vm.op_loadk, .a = dst, .x = @intCast(k) });
                return g.loadConst(f, dst, nil_v);
            }
            if (eq(h, "fn")) return g.fnExpr(f, args, dst);
            if (eq(h, "try")) return g.tryExpr(f, args, dst);
            if (eq(h, "def") or eq(h, "def-")) return g.defExpr(f, args, dst);
            if (eq(h, "%defonce")) return g.defonceExpr(f, args, dst);
            if (eq(h, "defn") or eq(h, "defn-")) return g.defnExpr(f, args, dst);
            if (eq(h, "recur")) return g.fail("RecurNotTail", .{});
            if (eq(h, core_prefix ++ "take!") and args.len == 1) return g.waitCall(f, vm.op_take, args, dst, 0);
            if (eq(h, core_prefix ++ "put!") and args.len == 2) return g.waitCall(f, vm.op_put, args, dst, 0);
            if (eq(h, core_prefix ++ "yield") and args.len == 0) return g.waitCall(f, vm.op_yield, args, dst, 0);
            if (eq(h, core_prefix ++ "spawn") and args.len == 1) return g.waitCall(f, vm.op_spawn, args, dst, 0);
            if (eq(h, core_prefix ++ "sleep") and args.len == 1) return g.waitCall(f, vm.op_sleep, args, dst, 0);
            if (eq(h, core_prefix ++ "wait-fd") and args.len == 2) return g.waitCall(f, vm.op_waitfd, args, dst, 0);
            if (eq(h, core_prefix ++ "read-line") and args.len == 0) return g.waitCall(f, vm.op_readline, args, dst, 0);
            // print and the others, unless the program defines them (core.clj
            // defines print and println on top of %print and %println).
            if (writeMode(h)) |mode| if (g.lookup(h) == null) return g.waitCall(f, vm.op_write, args, dst, @as(i32, mode) | (@as(i32, @intCast(args.len)) << 8));
            if (eq(h, core_prefix ++ "apply") and args.len >= 2) return g.applyCall(f, args, dst);
            if ((eq(h, core_prefix ++ "+") or eq(h, core_prefix ++ "-")) and args.len == 2) return g.addSub(f, eq(h, core_prefix ++ "-"), args, dst);
            if (eq(h, core_prefix ++ "rem") and args.len == 2 and args[1] == .int and args[1].int > 0 and args[1].int <= std.math.maxInt(i32)) {
                const save = f.top;
                const a = try g.operand(f, args[0]);
                try g.emit(f, .{ .h = vm.op_remi, .a = dst, .b = a, .x = @intCast(args[1].int) });
                f.top = save;
                return;
            }
            if (try g.isJumpTest(f, .{ .list = items })) {
                // A test as a value: jump over the loads of the booleans.
                const no = try g.newLabel(f);
                const end = try g.newLabel(f);
                try g.condJump(f, .{ .list = items }, false, no);
                try g.loadConst(f, dst, true_v);
                try g.emitJump(f, .{ .h = vm.op_jmp }, end);
                g.place(f, no);
                try g.loadConst(f, dst, false_v);
                g.place(f, end);
                return;
            }
            if (g.lookup(h)) |gl| {
                if (g.directProto(gl, args.len)) |p| return g.callDirect(f, p, args, dst, false);
                return g.callValue(f, .{ .symbol = h }, args, dst);
            }
            if (builtinId(h) != null) return g.builtinCall(f, h, args, dst);
            return g.callValue(f, items[0], args, dst);
        }
        return g.callValue(f, items[0], args, dst);
    }

    /// The proto that a call of the global with n arguments goes to, when
    /// it is a defn with that fixed arity.
    fn directProto(g: *Gen, gl: Global, n: usize) ?u32 {
        if (g.interactive) return null;
        const idx = gl.fn_idx orelse return null;
        if (n > vm.max_fixed) return null;
        const p = g.fns.items[idx].fixed[n];
        return if (p == vm.no_proto) null else p;
    }

    fn addSub(g: *Gen, f: *Fn, sub: bool, args: []const Form, dst: u16) Error!void {
        const save = f.top;
        defer f.top = save;
        var a_form = args[0];
        var k = smallInt(args[1]);
        if (k == null and !sub) {
            if (smallInt(args[0])) |k0| {
                k = k0;
                a_form = args[1];
            }
        }
        if (k) |c| {
            const a = try g.operand(f, a_form);
            const delta: i32 = if (sub) -2 * @as(i32, c) else 2 * @as(i32, c);
            try g.emit(f, .{ .h = vm.op_addi, .a = dst, .b = a, .x = delta });
            return;
        }
        const a = try g.operand(f, args[0]);
        const b = try g.operand(f, args[1]);
        try g.emit(f, .{ .h = if (sub) vm.op_sub else vm.op_add, .a = dst, .b = a, .x = b });
    }

    // ---- Tail position ----

    fn tail(g: *Gen, f: *Fn, form: Form, t: Tail) Error!void {
        const saved_loc = g.cur_loc;
        defer g.cur_loc = saved_loc;
        if (form == .list) g.cur_loc = try g.listLoc(form.list);
        if (form == .list and form.list.len > 0 and form.list[0] == .symbol and try g.free(f, form.list[0].symbol)) {
            const items = form.list;
            const h = items[0].symbol;
            const args = items[1..];
            if (eq(h, "if")) {
                if (args.len < 2 or args.len > 3) return g.fail("BadForm", .{});
                const else_l = try g.newLabel(f);
                try g.condJump(f, args[0], false, else_l);
                try g.tail(f, args[1], t);
                g.place(f, else_l);
                return g.tail(f, if (args.len == 3) args[2] else .nil, t);
            }
            if (eq(h, "do")) return g.body(f, args, t);
            if (eq(h, "let")) return g.let(f, args, t);
            if (eq(h, "loop")) return g.loop(f, args, t);
            if (eq(h, "recur")) {
                if (t == .dst and !t.dst.recur_ok) return g.fail("RecurNotTail", .{});
                const ctx = f.loop orelse &f.fn_ctx;
                return g.recur(f, ctx, args);
            }
            if (t == .ret) if (g.lookup(h)) |gl| {
                if (g.directProto(gl, args.len)) |p| {
                    if (p == f.proto and !f.has_rest) return g.recur(f, &f.fn_ctx, args);
                    return g.callDirect(f, p, args, 0, true);
                }
            };
        }
        switch (t) {
            .ret => {
                const save = f.top;
                const r = try g.operand(f, form);
                try g.emit(f, .{ .h = vm.op_ret, .a = r });
                f.top = save;
            },
            .dst => |d| {
                try g.expr(f, form, d.reg);
                try g.emitJump(f, .{ .h = vm.op_jmp }, d.end);
            },
        }
    }

    fn body(g: *Gen, f: *Fn, forms: []const Form, t: Tail) Error!void {
        if (forms.len == 0) return g.tail(f, .nil, t);
        for (forms[0 .. forms.len - 1]) |x| {
            const save = f.top;
            const r = g.alloc(f);
            try g.expr(f, x, r);
            f.top = save;
        }
        return g.tail(f, forms[forms.len - 1], t);
    }

    fn let(g: *Gen, f: *Fn, args: []const Form, t: Tail) Error!void {
        if (args.len == 0 or args[0] != .vector) return g.fail("BadForm", .{});
        const v = args[0].vector;
        const save_top = f.top;
        const save_locals = f.locals.items.len;
        var i: usize = 0;
        while (i < v.len) : (i += 2) {
            if (v[i] != .symbol) return g.fail("BadForm", .{});
            const r = g.alloc(f);
            try g.expr(f, v[i + 1], r);
            try f.locals.append(g.arena, .{ .name = v[i].symbol, .reg = r });
        }
        try g.body(f, args[1..], t);
        f.locals.items.len = save_locals;
        f.top = save_top;
    }

    fn loop(g: *Gen, f: *Fn, args: []const Form, t: Tail) Error!void {
        if (args.len == 0 or args[0] != .vector) return g.fail("BadForm", .{});
        const v = args[0].vector;
        const save_top = f.top;
        const save_locals = f.locals.items.len;
        const first = f.top;
        // The values first, then the names: each value sees the names before it.
        var i: usize = 0;
        while (i < v.len) : (i += 2) {
            if (v[i] != .symbol) return g.fail("BadForm", .{});
            const r = g.alloc(f);
            try g.expr(f, v[i + 1], r);
            try f.locals.append(g.arena, .{ .name = v[i].symbol, .reg = r });
        }
        var ctx: LoopCtx = .{ .first = first, .n = @intCast(v.len / 2), .head = try g.newLabel(f) };
        for (args[1..]) |x| if (try g.mayAlloc(f, x)) {
            ctx.may_alloc = true;
        };
        g.place(f, ctx.head);
        const saved_loop = f.loop;
        f.loop = &ctx;
        // The tail of the loop body may recur, also when the loop is a value.
        var body_t = t;
        if (body_t == .dst) body_t.dst.recur_ok = true;
        try g.loopBody(f, &ctx, args[1..], body_t);
        f.loop = saved_loop;
        f.locals.items.len = save_locals;
        f.top = save_top;
    }

    /// The body of a loop or of a function. If it is (if cond a b) with a
    /// cheap cond, each recur tests cond again (see LoopCtx.inv).
    fn loopBody(g: *Gen, f: *Fn, ctx: *LoopCtx, forms: []const Form, t: Tail) Error!void {
        if (forms.len == 1 and isCallOf(forms[0], "if") and try g.free(f, "if")) {
            const args = forms[0].list[1..];
            if ((args.len == 2 or args.len == 3) and try g.cheapCond(f, args[0])) {
                ctx.inv = .{ .cond = args[0], .then_l = try g.newLabel(f), .else_l = try g.newLabel(f), .n_locals = f.locals.items.len };
                try g.condJump(f, args[0], false, ctx.inv.?.else_l);
                g.place(f, ctx.inv.?.then_l);
                ctx.in_then = true;
                try g.tail(f, args[1], t);
                g.place(f, ctx.inv.?.else_l);
                ctx.in_then = false;
                return g.tail(f, if (args.len == 3) args[2] else .nil, t);
            }
        }
        return g.body(f, forms, t);
    }

    /// Set the loop variables to the values of args and jump back. The
    /// moves are parallel: every arg sees the old values.
    ///
    /// An arg is computed straight into its variable when no arg that is
    /// not done yet reads that variable. When every pending arg is blocked,
    /// one goes to a temp; it is moved into its variable at the end.
    ///
    /// When an arg may have a side effect, the args are computed from left
    /// to right. Then an arg that a later arg reads goes to a temp.
    fn recur(g: *Gen, f: *Fn, ctx: *LoopCtx, args: []const Form) Error!void {
        if (args.len != ctx.n) return g.fail("BadForm", .{});
        const save = f.top;
        const n = args.len;
        const names = try g.arena.alloc([]const u8, n);
        const pending = try g.arena.alloc(bool, n);
        const temp = try g.arena.alloc(?u16, n);
        for (0..n) |j| {
            const reg = ctx.first + @as(u16, @intCast(j));
            names[j] = try g.varName(f, reg);
            // (recur ... x ...) where x is the variable itself: nothing to do.
            pending[j] = !(isSym(args[j], names[j]) and try g.localReg(f, args[j]) == reg);
            temp[j] = null;
        }
        var ordered = false;
        for (args) |a| if (!try g.pureForm(f, a)) {
            ordered = true;
        };
        if (ordered) {
            for (0..n) |j| {
                if (!pending[j]) continue;
                if (readByPending(args, names, pending, j)) {
                    const tmp = g.alloc(f);
                    try g.expr(f, args[j], tmp);
                    temp[j] = tmp;
                } else {
                    try g.expr(f, args[j], ctx.first + @as(u16, @intCast(j)));
                }
                pending[j] = false;
            }
        }
        while (!ordered) {
            var progress = false;
            var any = false;
            for (0..n) |j| {
                if (!pending[j]) continue;
                any = true;
                if (readByPending(args, names, pending, j)) continue;
                try g.expr(f, args[j], ctx.first + @as(u16, @intCast(j)));
                pending[j] = false;
                progress = true;
            }
            if (!any) break;
            if (!progress) {
                // A cycle. Prefer an arg that is not a plain name, so the
                // plain names stay single moves.
                var pick: ?usize = null;
                for (0..n) |j| if (pending[j] and args[j] != .symbol) {
                    pick = j;
                    break;
                };
                if (pick == null) for (0..n) |j| if (pending[j]) {
                    pick = j;
                    break;
                };
                const j = pick.?;
                const tmp = g.alloc(f);
                try g.expr(f, args[j], tmp);
                temp[j] = tmp;
                pending[j] = false;
            }
        }
        for (0..n) |j| if (temp[j]) |tmp| {
            try g.emit(f, .{ .h = vm.op_mov, .a = ctx.first + @as(u16, @intCast(j)), .b = tmp });
        };
        f.top = save;
        // The register operand is set to the size of the frame at the end.
        if (ctx.may_alloc) try g.emit(f, .{ .h = vm.op_poll });
        if (ctx.inv) |inv| {
            // The cond is read in the scope of the loop, not in the scope of
            // a let that shadows its names around this recur.
            const inner_locals = f.locals.items.len;
            f.locals.items.len = inv.n_locals;
            defer f.locals.items.len = inner_locals;
            if (ctx.in_then) {
                try g.condJump(f, inv.cond, true, inv.then_l);
                try g.emitJump(f, .{ .h = vm.op_jmp }, inv.else_l);
            } else {
                try g.condJump(f, inv.cond, false, inv.else_l);
                try g.emitJump(f, .{ .h = vm.op_jmp }, inv.then_l);
            }
        } else {
            try g.emitJump(f, .{ .h = vm.op_jmp }, ctx.head);
        }
    }

    /// True if form has no side effect, so recur may compute it in any order.
    fn pureForm(g: *Gen, f: *Fn, form: Form) Error!bool {
        switch (form) {
            .symbol, .nil, .bool, .int, .float, .string, .keyword => return true,
            .vector => |items| {
                for (items) |x| if (!try g.pureForm(f, x)) return false;
                return true;
            },
            .list => |items| {
                if (items.len == 0 or items[0] != .symbol) return false;
                const h = items[0].symbol;
                if (!try g.free(f, h)) return false;
                if (!(pureBuiltin(h) or eq(h, core_prefix ++ "+") or eq(h, core_prefix ++ "-") or eq(h, core_prefix ++ "*") or eq(h, core_prefix ++ "inc") or eq(h, core_prefix ++ "dec"))) return false;
                for (items[1..]) |x| if (!try g.pureForm(f, x)) return false;
                return true;
            },
            else => return false,
        }
    }

    fn varName(g: *Gen, f: *Fn, reg: u16) Error![]const u8 {
        var i = f.locals.items.len;
        while (i > 0) {
            i -= 1;
            if (f.locals.items[i].reg == reg) return f.locals.items[i].name;
        }
        return g.fail("Unsupported: no variable in register {d}", .{reg});
    }

    // ---- Conditions ----

    /// A test that is cheap to run again: a comparison of locals and small
    /// integers.
    fn cheapCond(g: *Gen, f: *Fn, c: Form) Error!bool {
        if (c != .list or c.list.len != 3 or c.list[0] != .symbol) return false;
        const h = c.list[0].symbol;
        if (!(eq(h, core_prefix ++ "<") or eq(h, core_prefix ++ ">") or eq(h, core_prefix ++ "="))) return false;
        if (!try g.free(f, h)) return false;
        if (eq(h, core_prefix ++ "=") and smallInt(c.list[1]) == null and smallInt(c.list[2]) == null) return false;
        for (c.list[1..]) |x| {
            if (smallInt(x) == null and try g.localReg(f, x) == null) return false;
        }
        return true;
    }

    /// True if condJump has its own instruction for c.
    fn isJumpTest(g: *Gen, f: *Fn, c: Form) Error!bool {
        if (c != .list or c.list.len < 2 or c.list[0] != .symbol) return false;
        const h = c.list[0].symbol;
        if (!try g.free(f, h)) return false;
        if (c.list.len == 2) return eq(h, core_prefix ++ "nil?") or eq(h, core_prefix ++ "not");
        if (c.list.len != 3) return false;
        if (eq(h, core_prefix ++ "<") or eq(h, core_prefix ++ ">")) return true;
        if (eq(h, core_prefix ++ "=")) return smallInt(c.list[1]) != null or smallInt(c.list[2]) != null or c.list[1] == .nil or c.list[2] == .nil;
        return false;
    }

    /// Jump to label l if the truth of c is `when`.
    fn condJump(g: *Gen, f: *Fn, c: Form, when: bool, l: usize) Error!void {
        const save = f.top;
        defer f.top = save;
        if (try g.isJumpTest(f, c)) {
            const h = c.list[0].symbol;
            if (c.list.len == 2) {
                if (eq(h, core_prefix ++ "not")) return g.condJump(f, c.list[1], !when, l);
                const r = try g.operand(f, c.list[1]);
                return g.emitJump(f, .{ .h = if (when) vm.op_jnil else vm.op_jnnil, .a = r }, l);
            }
            var a = c.list[1];
            var b = c.list[2];
            if (eq(h, core_prefix ++ ">")) {
                const tmp = a;
                a = b;
                b = tmp;
            }
            if (eq(h, core_prefix ++ "<") or eq(h, core_prefix ++ ">")) {
                const ra = try g.operand(f, a);
                if (smallInt(b)) |k| {
                    try g.emitJump(f, .{ .h = if (when) vm.op_jlti else vm.op_jnlti, .a = ra, .b = imm16(k) }, l);
                } else {
                    const rb = try g.operand(f, b);
                    try g.emitJump(f, .{ .h = if (when) vm.op_jlt else vm.op_jnlt, .a = ra, .b = rb }, l);
                }
                return;
            }
            // =
            if (smallInt(a) != null or a == .nil) {
                const tmp = a;
                a = b;
                b = tmp;
            }
            const ra = try g.operand(f, a);
            if (b == .nil) return g.emitJump(f, .{ .h = if (when) vm.op_jnil else vm.op_jnnil, .a = ra }, l);
            return g.emitJump(f, .{ .h = if (when) vm.op_jeqi else vm.op_jnei, .a = ra, .b = imm16(smallInt(b).?) }, l);
        }
        const r = try g.operand(f, c);
        try g.emitJump(f, .{ .h = if (when) vm.op_jt else vm.op_jf, .a = r }, l);
    }

    // ---- Calls ----

    /// Put args in a window above the live registers, with `below` free
    /// registers under it.
    fn windowWith(g: *Gen, f: *Fn, args: []const Form, below: u16) Error!u16 {
        const base = f.top + below;
        for (args, 0..) |a, i| {
            const r: u16 = base + @as(u16, @intCast(i));
            f.top = r + 1;
            f.max = @max(f.max, f.top);
            try g.expr(f, a, r);
        }
        f.max = @max(f.max, base + @as(u16, @intCast(args.len)));
        return base;
    }

    fn callDirect(g: *Gen, f: *Fn, proto: u32, args: []const Form, dst: u16, is_tail: bool) Error!void {
        const save = f.top;
        const base = try g.windowWith(f, args, vm.header);
        try g.emit(f, .{ .h = if (is_tail) vm.op_tcall else vm.op_call, .a = dst, .b = base, .x = @intCast(proto) });
        f.top = save;
    }

    fn callValue(g: *Gen, f: *Fn, callee: Form, args: []const Form, dst: u16) Error!void {
        const save = f.top;
        const c = try g.operand(f, callee);
        const base = try g.windowWith(f, args, vm.header);
        const nargs: i32 = @intCast(args.len);
        try g.emit(f, .{ .h = vm.op_callr, .a = dst, .b = base, .x = @as(i32, c) | (nargs << 16) });
        f.top = save;
    }

    /// (apply f a ... s): f, the arguments and s in registers; the VM
    /// spreads them into a window above.
    fn applyCall(g: *Gen, f: *Fn, args: []const Form, dst: u16) Error!void {
        const save = f.top;
        const base = try g.windowWith(f, args, 0);
        // The VM puts the spread arguments above these registers.
        f.max = @max(f.max, base + @as(u16, @intCast(args.len)) + vm.header + 64);
        try g.emit(f, .{ .h = vm.op_apply, .a = dst, .b = base, .x = @intCast(args.len) });
        f.top = save;
    }

    /// take!, put!, yield, spawn, sleep and print: like a builtin call, with
    /// their own instruction, which can make the thread wait.
    fn waitCall(g: *Gen, f: *Fn, h: vm.Handler, args: []const Form, dst: u16, x: i32) Error!void {
        const save = f.top;
        const base = try g.windowWith(f, args, 1);
        try g.emit(f, .{ .h = h, .a = dst, .b = base, .x = x });
        f.top = save;
    }

    fn builtinCall(g: *Gen, f: *Fn, name: []const u8, args: []const Form, dst: u16) Error!void {
        const id = builtinId(name) orelse return g.fail("Unsupported: unknown builtin {s}", .{name});
        const save = f.top;
        const base = try g.windowWith(f, args, 1);
        const argc: i32 = @intCast(args.len);
        try g.emit(f, .{ .h = vm.op_builtin, .a = dst, .b = base, .x = @as(i32, @intCast(id)) | (argc << 16) });
        f.top = save;
    }

    // ---- try ----

    /// (try body... (catch e handler...) (finally cleanup...)). The value
    /// goes to dst. A call in the body is never a tail call, because the
    /// frame must stay for the handler.
    fn tryExpr(g: *Gen, f: *Fn, args: []const Form, dst: u16) Error!void {
        var forms = args;
        var cleanup: ?[]const Form = null;
        if (forms.len > 0 and isCallOf(forms[forms.len - 1], "finally")) {
            cleanup = forms[forms.len - 1].list[1..];
            forms = forms[0 .. forms.len - 1];
        }
        var handler: ?[]const Form = null;
        if (forms.len > 0 and isCallOf(forms[forms.len - 1], "catch")) {
            handler = forms[forms.len - 1].list[1..];
            forms = forms[0 .. forms.len - 1];
        }
        if (cleanup) |fin| return g.tryFinally(f, forms, handler, fin, dst);
        return g.tryCatch(f, forms, handler, dst);
    }

    fn tryCatch(g: *Gen, f: *Fn, forms: []const Form, handler: ?[]const Form, dst: u16) Error!void {
        const end = try g.newLabel(f);
        const h = handler orelse {
            try g.body(f, forms, .{ .dst = .{ .reg = dst, .end = end } });
            g.place(f, end);
            return;
        };
        if (h.len == 0 or h[0] != .symbol) return g.fail("BadForm", .{});
        const save_top = f.top;
        const exc = g.alloc(f);
        const start = try g.newLabel(f);
        const stop = try g.newLabel(f);
        const target = try g.newLabel(f);
        g.place(f, start);
        try g.body(f, forms, .{ .dst = .{ .reg = dst, .end = end } });
        g.place(f, stop);
        g.place(f, target);
        const save_locals = f.locals.items.len;
        try f.locals.append(g.arena, .{ .name = h[0].symbol, .reg = exc });
        try g.body(f, h[1..], .{ .dst = .{ .reg = dst, .end = end } });
        f.locals.items.len = save_locals;
        g.place(f, end);
        try f.trys.append(g.arena, .{ .start = start, .end = stop, .target = target, .reg = exc });
        f.top = save_top;
    }

    /// The cleanup runs after the body (and the handler), and also when they
    /// throw: then it runs and the value is thrown again.
    fn tryFinally(g: *Gen, f: *Fn, forms: []const Form, handler: ?[]const Form, cleanup: []const Form, dst: u16) Error!void {
        const save_top = f.top;
        const exc = g.alloc(f);
        const tmp = g.alloc(f);
        const start = try g.newLabel(f);
        const stop = try g.newLabel(f);
        const target = try g.newLabel(f);
        const end = try g.newLabel(f);
        g.place(f, start);
        try g.tryCatch(f, forms, handler, dst);
        g.place(f, stop);
        try g.body(f, cleanup, .{ .dst = .{ .reg = tmp, .end = end } });
        g.place(f, target);
        const rethrow = try g.newLabel(f);
        try g.body(f, cleanup, .{ .dst = .{ .reg = tmp, .end = rethrow } });
        g.place(f, rethrow);
        // Throw again: (throw exc).
        const id = builtinId(core_prefix ++ "throw").?;
        try g.emit(f, .{ .h = vm.op_mov, .a = tmp + 2, .b = exc });
        f.max = @max(f.max, tmp + 3);
        try g.emit(f, .{ .h = vm.op_builtin, .a = tmp, .b = tmp + 2, .x = @as(i32, @intCast(id)) | (1 << 16) });
        g.place(f, end);
        try f.trys.append(g.arena, .{ .start = start, .end = stop, .target = target, .reg = exc });
        f.top = save_top;
    }

    // ---- Definitions ----

    /// (def x v) sets x; (def x) leaves it as it is (unbound or not).
    fn defExpr(g: *Gen, f: *Fn, args: []const Form, dst: u16) Error!void {
        if (args.len == 0 or args[0] != .symbol) return g.fail("BadForm", .{});
        const gl = g.lookup(args[0].symbol).?;
        if (args.len < 2) return g.loadConst(f, dst, nil_v);
        try g.expr(f, args[args.len - 1], dst);
        try g.emit(f, .{ .h = vm.op_setg, .a = dst, .x = @intCast(gl.slot) });
    }

    /// (%defonce x v): v runs and is set only when x is unbound.
    fn defonceExpr(g: *Gen, f: *Fn, args: []const Form, dst: u16) Error!void {
        if (args.len != 2 or args[0] != .symbol) return g.fail("BadForm", .{});
        const gl = g.lookup(args[0].symbol).?;
        const bound = try g.newLabel(f);
        const end = try g.newLabel(f);
        try g.emitJump(f, .{ .h = vm.op_jbound, .b = @intCast(gl.slot) }, bound);
        try g.expr(f, args[1], dst);
        try g.emit(f, .{ .h = vm.op_setg_once, .a = dst, .x = @intCast(gl.slot) });
        try g.emitJump(f, .{ .h = vm.op_jmp }, end);
        g.place(f, bound);
        try g.loadConst(f, dst, nil_v);
        g.place(f, end);
    }

    /// A defn that is not the only definition of its name: a closure, set
    /// where the form is.
    fn defnExpr(g: *Gen, f: *Fn, args: []const Form, dst: u16) Error!void {
        if (args.len < 2 or args[0] != .symbol) return g.fail("BadForm", .{});
        const name = args[0].symbol;
        const gl = g.lookup(name) orelse return g.fail("defn not at top level: {s}", .{name});
        const idx = try g.function(f, name, null, try defnArities(g.arena, args[1..]));
        try g.emit(f, .{ .h = vm.op_closure, .a = dst, .x = @intCast(idx) });
        try g.emit(f, .{ .h = vm.op_setg, .a = dst, .x = @intCast(gl.slot) });
    }

    fn fnExpr(g: *Gen, f: *Fn, args: []const Form, dst: u16) Error!void {
        var rest = args;
        var self_name: ?[]const u8 = null;
        if (rest.len > 0 and rest[0] == .symbol) {
            self_name = rest[0].symbol;
            rest = rest[1..];
        }
        const idx = try g.function(f, self_name, null, try defnArities(g.arena, rest));
        try g.emit(f, .{ .h = vm.op_closure, .a = dst, .x = @intCast(idx) });
    }

    // ---- Functions ----

    /// Compile a function: each arity is a proto. A defn that is defined
    /// once has its function number already (`global`); the others get a
    /// new one.
    fn function(g: *Gen, parent: ?*Fn, self_name: ?[]const u8, global: ?struct { name: []const u8, idx: u32 }, arities: []const []const Form) Error!u32 {
        const idx: u32 = if (global) |gl| gl.idx else blk: {
            try g.fns.append(g.arena, .{ .name = self_name orelse "fn" });
            break :blk @intCast(g.fns.items.len - 1);
        };
        const caps = try g.arena.create(Captures);
        caps.* = .{};
        // The protos first, so that the arities can call each other directly.
        const protos = try g.arena.alloc(u32, arities.len);
        for (arities, protos) |ar, *p| {
            if (ar.len == 0 or ar[0] != .vector) return g.fail("BadForm", .{});
            const params = ar[0].vector;
            var nfixed: usize = params.len;
            var has_rest = false;
            for (params, 0..) |x, i| if (isSym(x, "&")) {
                nfixed = i;
                has_rest = true;
            };
            p.* = @intCast(g.protos.items.len);
            try g.protos.append(g.arena, .{});
            const label = if (global) |gl| gl.name else self_name orelse "fn";
            try g.proto_names.append(g.arena, try std.fmt.allocPrint(g.arena, "{s}/{d}{s}", .{ label, nfixed, if (has_rest) "+" else "" }));
            if (has_rest) {
                g.fns.items[idx].rest_proto = p.*;
                g.fns.items[idx].rest_min = @intCast(nfixed);
            } else {
                if (nfixed > vm.max_fixed) return g.fail("Unsupported: more than {d} parameters", .{vm.max_fixed});
                g.fns.items[idx].fixed[nfixed] = p.*;
            }
        }
        for (arities, protos) |ar, p| {
            try g.arity(parent, self_name, if (global) |gl| gl.name else null, caps, p, ar[0].vector, ar[1..]);
        }
        g.fns.items[idx].captures = caps.list.items;
        g.setMeta(idx);
        return idx;
    }

    fn arity(g: *Gen, parent: ?*Fn, self_name: ?[]const u8, global: ?[]const u8, caps: *Captures, proto: u32, params: []const Form, forms: []const Form) Error!void {
        var f: Fn = .{ .parent = parent, .self_name = self_name, .global = global, .proto = proto, .caps = caps };
        var n: u16 = 0;
        for (params) |p| {
            if (isSym(p, "&")) {
                f.has_rest = true;
                continue;
            }
            if (p != .symbol) return g.fail("BadForm", .{});
            const r = g.alloc(&f);
            try f.locals.append(g.arena, .{ .name = p.symbol, .reg = r });
            n += 1;
        }
        f.fn_ctx = .{ .first = 0, .n = n, .head = try g.newLabel(&f) };
        for (forms) |x| if (try g.mayAlloc(&f, x)) {
            f.fn_ctx.may_alloc = true;
        };
        if (f.fn_ctx.may_alloc) try g.emit(&f, .{ .h = vm.op_poll });
        g.place(&f, f.fn_ctx.head);
        try g.loopBody(&f, &f.fn_ctx, forms, .ret);
        try g.finish(&f, proto, n);
    }

    fn finish(g: *Gen, f: *Fn, proto: u32, nparams: u16) Error!void {
        try g.dropJumpsToNext(f);
        // A frame has at least one register: the main function gets its
        // argument in register 0.
        f.max = @max(f.max, 1);
        for (f.code.items) |*i| if (i.h == vm.op_poll) {
            i.a = f.max;
        };
        for (f.fixups.items) |fx| {
            const target: isize = @intCast(f.labels.items[fx.label]);
            f.code.items[fx.at].x = @intCast(target - @as(isize, @intCast(fx.at)));
        }
        const trys = try g.arena.alloc(vm.TryEntry, f.trys.items.len);
        for (f.trys.items, trys) |t, *out| out.* = .{
            .start = @intCast(f.labels.items[t.start]),
            .end = @intCast(f.labels.items[t.end]),
            .target = @intCast(f.labels.items[t.target]),
            .reg = t.reg,
        };
        var lines: std.ArrayList(vm.LineEntry) = .empty;
        var last: ?u32 = null;
        for (f.locs.items, 0..) |loc, pc| {
            if (last != null and last.? == loc) continue;
            try lines.append(g.arena, .{ .pc = @intCast(pc), .loc = loc });
            last = loc;
        }
        g.protos.items[proto] = .{
            .code = f.code.items.ptr,
            .len = @intCast(f.code.items.len),
            .nregs = f.max,
            .arity = nparams,
            .trys = trys,
            .name = traceName(g.proto_names.items[proto]),
            .lines = lines.items,
        };
        try g.listing(proto, f.code.items);
    }

    /// Remove each jmp whose label is the next instruction, and move the
    /// labels and fixups to match.
    fn dropJumpsToNext(g: *Gen, f: *Fn) Error!void {
        const code = f.code.items;
        const drop = try g.arena.alloc(bool, code.len);
        @memset(drop, false);
        for (f.fixups.items) |fx| {
            if (code[fx.at].h == vm.op_jmp and f.labels.items[fx.label] == fx.at + 1) drop[fx.at] = true;
        }
        // newpos[k]: where instruction k goes. newpos[len] is the end.
        const newpos = try g.arena.alloc(usize, code.len + 1);
        var out: usize = 0;
        for (code, 0..) |ins, k| {
            newpos[k] = out;
            if (!drop[k]) {
                code[out] = ins;
                out += 1;
            }
        }
        newpos[code.len] = out;
        out = 0;
        for (f.locs.items, 0..) |loc, k| {
            if (drop[k]) continue;
            f.locs.items[out] = loc;
            out += 1;
        }
        f.locs.items.len = out;
        f.code.items.len = out;
        for (f.labels.items) |*l| {
            if (l.* != std.math.maxInt(usize)) l.* = newpos[l.*];
        }
        var keep: usize = 0;
        for (f.fixups.items) |fx| {
            if (drop[fx.at]) continue;
            f.fixups.items[keep] = .{ .at = newpos[fx.at], .label = fx.label };
            keep += 1;
        }
        f.fixups.items.len = keep;
    }

    /// True if the code of form allocates itself. A call of a function of
    /// the program with a fixed arity does not count: that function polls on
    /// its own. Any other call of a value may be a call of a builtin that
    /// allocates, or of a function that takes a rest list.
    fn mayAlloc(g: *Gen, f: *const Fn, form: Form) Error!bool {
        var shadow: std.ArrayList([]const u8) = .empty;
        return g.mayAllocIn(f, form, &shadow);
    }

    /// shadow has the names that the let and loop forms around form bind.
    fn mayAllocIn(g: *Gen, f: *const Fn, form: Form, shadow: *std.ArrayList([]const u8)) Error!bool {
        switch (form) {
            .vector, .map, .set => return !isConstant(form),
            .list => |items| {
                if (items.len == 0) return false;
                var args = items[1..];
                const saved = shadow.items.len;
                defer shadow.items.len = saved;
                if (items[0] == .symbol) {
                    const h = items[0].symbol;
                    // A caught throw has allocated its value (a runtime error is a map).
                    if (eq(h, "fn") or eq(h, core_prefix ++ "spawn") or eq(h, "try") or eq(h, core_prefix ++ "apply") or eq(h, "defn") or eq(h, "defn-") or writeMode(h) != null) return true;
                    if (eq(h, "quote")) return false;
                    if (eq(h, "let") or eq(h, "loop")) {
                        if (args.len == 0 or args[0] != .vector) return true;
                        const v = args[0].vector;
                        var i: usize = 0;
                        while (i + 1 < v.len) : (i += 2) {
                            if (try g.mayAllocIn(f, v[i + 1], shadow)) return true;
                            if (v[i] == .symbol) try shadow.append(g.arena, v[i].symbol);
                        }
                        args = args[1..];
                    } else if (isBound(f, shadow.items, h)) {
                        // A local can hold a builtin that allocates.
                        return true;
                    } else if (g.lookup(h)) |gl| {
                        if (g.directProto(gl, args.len) == null) return true;
                    } else if (eq(h, core_prefix ++ "read-line") or (builtinId(h) != null and !pureBuiltin(h))) {
                        return true;
                    }
                } else if (items[0] != .keyword) {
                    // A call of a value can be a builtin that allocates.
                    return true;
                }
                for (args) |a| if (try g.mayAllocIn(f, a, shadow)) return true;
                return false;
            },
            else => return false,
        }
    }

    // ---- Program ----

    /// Compile a program. Gives the proto of the main function.
    pub fn program(g: *Gen, forms: []const Form, positions: []const ?reader.Location) Error!u32 {
        return g.unit(forms, positions, "main");
    }

    /// Compile a file that the running program loads. Gives the number of
    /// its init function, which runs its forms. A definition of a name that
    /// the program has already is left out: the file shares it (ADR 0016).
    pub fn module(g: *Gen, forms: []const Form, positions: []const ?reader.Location) Error!u32 {
        var overrides: std.StringHashMapUnmanaged(Global) = .empty;
        g.overrides = &overrides;
        defer g.overrides = null;
        return g.wrap(try g.unit(forms, positions, "load-file"));
    }

    /// Compile more forms of the same program, such as the forms that come
    /// before a macro call. A definition sets its global again. Gives the
    /// number of a function that runs them.
    pub fn extend(g: *Gen, forms: []const Form, positions: []const ?reader.Location) Error!u32 {
        return g.wrap(try g.unit(forms, positions, "forms"));
    }

    /// Compile REPL forms into a proto ready for `vm.runMain`.
    pub fn replUnit(g: *Gen, forms: []const Form, positions: []const ?reader.Location) Error!u32 {
        return g.unit(forms, positions, "repl");
    }

    /// Reserve a global slot for `name` (used for REPL bindings like `*1`).
    pub fn reserveGlobal(g: *Gen, name: []const u8) Error!u32 {
        const gl = try g.refGlobal(name);
        return gl.slot;
    }

    /// A function with no arguments that runs the proto.
    pub fn wrap(g: *Gen, proto: u32) Error!u32 {
        try g.fns.append(g.arena, .{ .name = g.proto_names.items[proto] });
        const idx: u32 = @intCast(g.fns.items.len - 1);
        g.fns.items[idx].fixed[0] = proto;
        g.setMeta(idx);
        return idx;
    }

    /// Compile forms that run in order: the program, or a loaded file. Gives
    /// the proto that runs them.
    fn unit(g: *Gen, forms: []const Form, positions: []const ?reader.Location, label: []const u8) Error!u32 {
        // The top-level forms, with the forms of a top-level do in place. A
        // form keeps the position of its top-level form.
        var all: std.ArrayList(Form) = .empty;
        var all_at: std.ArrayList(?reader.Location) = .empty;
        for (forms, 0..) |form, i| {
            const n = all.items.len;
            try flattenDo(g.arena, &all, &.{form});
            const at: ?reader.Location = if (i < positions.len) positions[i] else null;
            try all_at.appendNTimes(g.arena, at, all.items.len - n);
        }
        var top: std.ArrayList(Form) = .empty;
        for (all.items, all_at.items) |form, at| {
            // A definition of a library that the program has: the program's.
            if (definedName(form)) |name| {
                if (g.overrides != null and g.programGlobal(name) != null and !g.own.contains(name)) continue;
            }
            try top.append(g.arena, form);
            try g.form_at.put(g.arena, formKey(form), at);
        }

        // The globals: each name that def or defn gives, also inside a
        // function or another form.
        const first_new = g.global_count;
        // The new globals are unbound (0). A defn that is the only definition is bound below.
        for (top.items) |form| try g.collectDefs(form);

        // A defn that is the only definition: its function number now, so
        // that calls can go straight to its protos.
        var defns: std.ArrayList(Form) = .empty;
        if (!g.interactive) {
            for (top.items) |form| {
                if (!isDefn(form)) continue;
                const gl = g.lookupPtr(form.list[1].symbol).?;
                if (gl.defs != 1 or gl.slot < first_new) continue;
                try g.fns.append(g.arena, .{ .name = form.list[1].symbol });
                gl.fn_idx = @intCast(g.fns.items.len - 1);
                try defns.append(g.arena, form);
            }
        }
        // The protos of all of them before any code, for direct calls.
        for (defns.items) |form| {
            try g.setAt(g.form_at.get(formKey(form)) orelse null);
            try g.reserveArities(form);
        }
        for (defns.items) |form| {
            const name = form.list[1].symbol;
            const gl = g.lookup(name).?;
            try g.setAt(g.form_at.get(formKey(form)) orelse null);
            try g.compileReserved(name, gl.fn_idx.?, try defnArities(g.arena, form.list[2..]));
            g.setMeta(gl.fn_idx.?);
            g.global_init.items[gl.slot] = vm.newFunction(&.{ .protos = &.{}, .fns = g.fns.items, .limit = 0 }, gl.fn_idx.?);
        }

        // The other top-level forms, in order.
        var body_forms: std.ArrayList(Form) = .empty;
        for (top.items) |form| {
            if (!g.interactive and isDefn(form)) {
                const gl = g.lookup(form.list[1].symbol).?;
                if (gl.fn_idx != null and gl.slot >= first_new) continue;
            }
            try body_forms.append(g.arena, form);
        }
        const proto: u32 = @intCast(g.protos.items.len);
        try g.protos.append(g.arena, .{});
        try g.proto_names.append(g.arena, label);
        const caps = try g.arena.create(Captures);
        caps.* = .{};
        var f: Fn = .{ .parent = null, .proto = proto, .caps = caps };
        _ = g.alloc(&f); // register 0: the argument of runMain
        f.fn_ctx = .{ .first = 0, .n = 0, .head = try g.newLabel(&f) };
        for (body_forms.items) |x| if (try g.mayAlloc(&f, x)) {
            f.fn_ctx.may_alloc = true;
        };
        if (f.fn_ctx.may_alloc) try g.emit(&f, .{ .h = vm.op_poll });
        g.place(&f, f.fn_ctx.head);
        for (body_forms.items, 0..) |x, i| {
            const last = i + 1 == body_forms.items.len;
            try g.setAt(g.form_at.get(formKey(x)) orelse null);
            try g.mainForm(&f, x, last);
        }
        if (body_forms.items.len == 0) try g.tail(&f, .nil, .ret);
        try g.finish(&f, proto, 1);
        return proto;
    }

    fn collectDefs(g: *Gen, form: Form) Error!void {
        switch (form) {
            .vector, .map, .set => |items| {
                for (items) |x| try g.collectDefs(x);
                return;
            },
            .list => {},
            else => return,
        }
        if (isCallOf(form, "quote")) return;
        if (definedName(form)) |name| (try g.defineGlobal(name)).defs += 1;
        for (form.list) |x| try g.collectDefs(x);
    }

    fn mainForm(g: *Gen, f: *Fn, x: Form, last: bool) Error!void {
        if (last) return g.tail(f, x, .ret);
        const save = f.top;
        const r = g.alloc(f);
        try g.expr(f, x, r);
        f.top = save;
    }

    /// Give each arity of a defn its proto and record it in the function.
    fn reserveArities(g: *Gen, form: Form) Error!void {
        const name = form.list[1].symbol;
        const idx = g.lookup(name).?.fn_idx.?;
        for (try defnArities(g.arena, form.list[2..])) |ar| {
            if (ar.len == 0 or ar[0] != .vector) return g.fail("BadForm", .{});
            const params = ar[0].vector;
            var nfixed: usize = params.len;
            var has_rest = false;
            for (params, 0..) |x, i| if (isSym(x, "&")) {
                nfixed = i;
                has_rest = true;
            };
            const p: u32 = @intCast(g.protos.items.len);
            try g.protos.append(g.arena, .{});
            try g.proto_names.append(g.arena, try std.fmt.allocPrint(g.arena, "{s}/{d}{s}", .{ name, nfixed, if (has_rest) "+" else "" }));
            if (has_rest) {
                g.fns.items[idx].rest_proto = p;
                g.fns.items[idx].rest_min = @intCast(nfixed);
            } else {
                if (nfixed > vm.max_fixed) return g.fail("Unsupported: more than {d} parameters", .{vm.max_fixed});
                g.fns.items[idx].fixed[nfixed] = p;
            }
        }
    }

    /// Compile the arities of a defn whose protos are reserved.
    fn compileReserved(g: *Gen, name: []const u8, idx: u32, arities: []const []const Form) Error!void {
        const caps = try g.arena.create(Captures);
        caps.* = .{};
        for (arities) |ar| {
            const params = ar[0].vector;
            var nfixed: usize = params.len;
            var has_rest = false;
            for (params, 0..) |x, i| if (isSym(x, "&")) {
                nfixed = i;
                has_rest = true;
            };
            // Not a pointer kept across the loop: compiling an arity adds the
            // functions inside it, which can move the list.
            const info = &g.fns.items[idx];
            const p = if (has_rest) info.rest_proto else info.fixed[nfixed];
            try g.arity(null, null, name, caps, p, params, ar[1..]);
        }
    }

    /// Word 1 of the function objects of fn idx (see FnInfo.meta).
    fn setMeta(g: *Gen, idx: u32) void {
        const f = &g.fns.items[idx];
        var count: usize = 0;
        var arity_n: u64 = 0;
        for (f.fixed, 0..) |p, n| if (p != vm.no_proto) {
            count += 1;
            arity_n = n;
        };
        if (f.rest_proto != vm.no_proto or count != 1) arity_n = @import("rt/layout.zig").any_arity;
        f.meta = @as(u64, idx) | (arity_n << 32);
    }

    pub var show_listing = false;

    fn listing(g: *Gen, idx: u32, code: []const Ins) Error!void {
        if (!show_listing) return;
        std.debug.print("{s} (proto {d}):\n", .{ g.proto_names.items[idx], idx });
        for (code, 0..) |i, k| {
            std.debug.print("  {d:>3}  {s:<8} a={d} b={d} x={d}\n", .{ k, opName(i.h), i.a, i.b, i.x });
        }
    }
};

fn flattenDo(a: std.mem.Allocator, out: *std.ArrayList(Form), forms: []const Form) Error!void {
    for (forms) |form| {
        if (isCallOf(form, "do")) {
            try flattenDo(a, out, form.list[1..]);
        } else {
            try out.append(a, form);
        }
    }
}

/// The name that a top-level form defines, if it is def or defn.
fn definedName(form: Form) ?[]const u8 {
    if (form != .list or form.list.len < 2 or form.list[0] != .symbol or form.list[1] != .symbol) return null;
    const h = form.list[0].symbol;
    for ([_][]const u8{ "def", "def-", "defn", "defn-", "%defonce" }) |d| {
        if (eq(h, d)) return form.list[1].symbol;
    }
    return null;
}

fn isDefn(form: Form) bool {
    return form == .list and form.list.len >= 3 and form.list[1] == .symbol and
        (isSym(form.list[0], "defn") or isSym(form.list[0], "defn-"));
}

/// The arities of a fn or defn after its name: ([params] body...) once, or
/// a list of them. A doc string or attribute map before them is skipped.
fn defnArities(a: std.mem.Allocator, rest_: []const Form) Error![]const []const Form {
    var rest = rest_;
    while (rest.len > 0 and (rest[0] == .string or rest[0] == .map)) rest = rest[1..];
    if (rest.len > 0 and rest[0] == .vector) {
        const one = try a.alloc([]const Form, 1);
        one[0] = rest;
        return one;
    }
    const out = try a.alloc([]const Form, rest.len);
    var n: usize = 0;
    for (rest) |x| {
        if (x == .list) {
            out[n] = x.list;
            n += 1;
        }
    }
    return out[0..n];
}

/// A key for a top-level form: the address of its items (forms of the
/// reader are not copied). An atom has no position.
/// The name of a function for a stack trace, from "name/2" or "name/1+". The code of a
/// file has no such suffix, and no name.
fn traceName(full: []const u8) []const u8 {
    const slash = std.mem.lastIndexOfScalar(u8, full, '/') orelse return "";
    var rest = full[slash + 1 ..];
    if (rest.len > 0 and rest[rest.len - 1] == '+') rest = rest[0 .. rest.len - 1];
    if (rest.len == 0) return "";
    for (rest) |c| if (c < '0' or c > '9') return "";
    return full[0..slash];
}

fn formKey(f: Form) usize {
    return switch (f) {
        .list, .vector, .map, .set => |items| @intFromPtr(items.ptr),
        else => 0,
    };
}

/// A literal that has no code in it: its value can be made once.
fn isConstant(form: Form) bool {
    return switch (form) {
        .nil, .bool, .int, .float, .string, .keyword => true,
        .vector, .map, .set => |items| for (items) |x| {
            if (!isConstant(x)) break false;
        } else true,
        else => false,
    };
}

const core_prefix = "clojure.core/";

/// The functions of the prelude that have an instruction, besides print.
const prelude_ops = [_]struct { []const u8, vm.Prelude }{
    .{ core_prefix ++ "apply", .apply },        .{ core_prefix ++ "take!", .take },
    .{ core_prefix ++ "put!", .put },           .{ core_prefix ++ "yield", .yield },
    .{ core_prefix ++ "spawn", .spawn },        .{ core_prefix ++ "sleep", .sleep },
    .{ core_prefix ++ "wait-fd", .wait_fd },    .{ core_prefix ++ "read-line", .read_line },
    .{ core_prefix ++ "%fn-arity", .fn_arity }, .{ core_prefix ++ "%call-rest", .call_rest },
};

/// print and the others: the mode of sched.writeTry.
const write_modes = [_]struct { []const u8, u8 }{
    .{ core_prefix ++ "print", 0 },        .{ core_prefix ++ "println", 1 },
    .{ core_prefix ++ "eprint", 2 },       .{ core_prefix ++ "eprintln", 3 },
    .{ core_prefix ++ "%print", 0 },       .{ core_prefix ++ "%println", 1 },
    .{ core_prefix ++ "%eprint", 2 },      .{ core_prefix ++ "%eprintln", 3 },
    .{ core_prefix ++ "%print-try", 8 },   .{ core_prefix ++ "%println-try", 9 },
    .{ core_prefix ++ "%eprint-try", 10 }, .{ core_prefix ++ "%eprintln-try", 11 },
    .{ core_prefix ++ "prn", 5 },
};

/// The names of the functions of the prelude: what a program has without
/// the core library.
pub const prelude_names = blk: {
    var out: [prelude_ops.len + write_modes.len][]const u8 = undefined;
    for (prelude_ops, 0..) |p, i| out[i] = p[0];
    for (write_modes, 0..) |m, i| out[prelude_ops.len + i] = m[0];
    break :blk out;
};

fn writeMode(h: []const u8) ?u8 {
    return write_mode_map.get(h);
}

const write_mode_map = std.StaticStringMap(u8).initComptime(write_modes);
const prelude_op_map = std.StaticStringMap(vm.Prelude).initComptime(prelude_ops);

fn opName(h: vm.Handler) []const u8 {
    inline for (comptime std.meta.declarations(vm)) |name| {
        if (comptime std.mem.startsWith(u8, name, "op_")) {
            if (h == @field(vm, name)) return name[3..];
        }
    }
    return "?";
}

/// The number of a builtin in builtins.table: the core builtins, then the
/// host functions (hostops.zig).
fn builtinId(name: []const u8) ?usize {
    return builtin_ids.get(name);
}

/// The numbers of the builtins by name, made at compile time: a lookup is
/// asked for each name that a program calls.
const builtin_ids = blk: {
    @setEvalBranchQuota(200_000);
    const hostops = @import("rt/hostops.zig").list;
    const KV = struct { []const u8, usize };
    var kvs: [rt_names.core.len + hostops.len]KV = undefined;
    // Names that already have a namespace prefix (string/, %string/, os/) skip core_prefix;
    // add any new namespaced builtin prefix here too.
    for (rt_names.core, 0..) |n, i| {
        const full = if (std.mem.startsWith(u8, n, "string/") or std.mem.startsWith(u8, n, "%string/")) n else core_prefix ++ n;
        kvs[i] = .{ full, i };
    }
    for (hostops, 0..) |op, i| {
        const full = if (std.mem.startsWith(u8, op.program, "os/")) op.program else core_prefix ++ op.program;
        kvs[rt_names.core.len + i] = .{ full, rt_names.core.len + i };
    }
    break :blk std.StaticStringMap(usize).initComptime(kvs);
};

/// Builtins that never allocate and never run program code. Arithmetic is not
/// here: it allocates a float. first, count, get, nth, contains? and = can
/// allocate a seq or run a hook, and so can map?, set? and seq?.
fn pureBuiltin(name: []const u8) bool {
    return pure_builtins.has(name);
}

const pure_builtins = blk: {
    const list = [_][]const u8{ "<", ">", "<=", ">=", "==", "not", "identical?", "string?", "keyword?", "vector?", "number?", "fn?", "int?", "symbol?", "float?" };
    var kvs: [list.len]struct { []const u8 } = undefined;
    for (list, 0..) |x, i| kvs[i] = .{core_prefix ++ x};
    break :blk std.StaticStringMap(void).initComptime(kvs);
};

/// True if name is a local of f or of a function around it, or is in shadow.
fn isBound(f: *const Fn, shadow: []const []const u8, name: []const u8) bool {
    for (shadow) |n| if (eq(n, name)) return true;
    var p: ?*const Fn = f;
    while (p) |x| : (p = x.parent) {
        for (x.locals.items) |l| if (eq(l.name, name)) return true;
        if (x.self_name) |n| if (eq(n, name)) return true;
        for (x.caps.names.items) |n| if (eq(n, name)) return true;
    }
    return false;
}

fn eq(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn isSym(f: Form, s: []const u8) bool {
    return f == .symbol and eq(f.symbol, s);
}

fn isCallOf(f: Form, name: []const u8) bool {
    return f == .list and f.list.len > 0 and isSym(f.list[0], name);
}

fn smallInt(f: Form) ?i16 {
    if (f != .int) return null;
    if (f.int < std.math.minInt(i16) or f.int > std.math.maxInt(i16)) return null;
    return @intCast(f.int);
}

fn imm16(v: i16) u16 {
    return @bitCast(v);
}

/// True if form contains the symbol. Shadowing is ignored, so the answer
/// may be true when it need not be. That is safe for recur.
fn mentions(form: Form, name: []const u8) bool {
    return switch (form) {
        .symbol => |s| eq(s, name),
        .list, .vector, .map, .set => |items| for (items) |x| {
            if (mentions(x, name)) break true;
        } else false,
        else => false,
    };
}

/// True if a pending arg other than j reads variable j.
fn readByPending(args: []const Form, names: []const []const u8, pending: []const bool, j: usize) bool {
    for (args, 0..) |a, k| {
        if (k != j and pending[k] and mentions(a, names[j])) return true;
    }
    return false;
}
