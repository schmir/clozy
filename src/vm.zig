//! The register VM that runs programs (ADR 0001). vmgen.zig writes its code.
//!
//! The VM runs on the runtime of src/rt. Values are the tagged u64 of
//! layout.zig. An object value is an offset in "linear memory", which is one
//! region of host memory (see vmhost.zig).
//!
//! The register stack is in that region too: each green thread has its
//! stack there (rt/sched.zig). So the collector scans the registers of all
//! frames. Frame
//! headers hold host addresses, which the collector ignores: they are not in
//! the heap.
//!
//! Exceptions: a throw in the runtime jumps back to the scheduler loop
//! (setjmp/longjmp in src/native_jump.c). The loop walks the VM frames and
//! looks for a try range in the proto of each frame. A try costs nothing
//! when nothing is thrown.
//!
//! Green threads: each thread of rt/sched.zig has its registers on its own
//! stack there. A wait instruction that must wait returns from the dispatch
//! chain to the scheduler loop, and the thread resumes later at the same
//! instruction. Builtins never call back into the VM, so the native stack is
//! empty at a switch.

const std = @import("std");
const L = @import("rt/layout.zig");
const memory = @import("rt/memory.zig");
const heap = @import("rt/heap.zig");
const builtins = @import("rt/builtins.zig");
const ops = @import("rt/ops.zig");
const strfns = @import("rt/strfns.zig");
const sched = @import("rt/sched.zig");
const err = @import("rt/err.zig");
const seq = @import("rt/seq.zig");
const val = @import("rt/val.zig");

pub const Value = u64;
pub const nil: Value = L.nil;
pub const false_: Value = L.false_;
pub const true_: Value = L.true_;

pub inline fn fix(n: i64) Value {
    return (@as(u64, @bitCast(n)) << 1) | 1;
}
pub inline fn unfix(v: Value) i64 {
    return @as(i64, @bitCast(v)) >> 1;
}
pub inline fn isFix(v: Value) bool {
    return v & 1 == 1;
}
pub inline fn isObject(v: Value) bool {
    return v & 7 == 0 and v != 0;
}
/// Word i of an object, counting the header as word 0.
pub inline fn word(obj: Value, i: usize) *u64 {
    return @ptrFromInt(memory.base + obj + 8 * i);
}
/// The offset in linear memory of a register.
pub inline fn offsetOf(p: [*]Value) u32 {
    return @intCast(@intFromPtr(p) - memory.base);
}

pub const Handler = *const fn (ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value;

/// One instruction: the handler and its operands. The meaning of a, b and x
/// depends on the handler.
pub const Ins = struct {
    h: Handler,
    a: u16 = 0,
    b: u16 = 0,
    x: i32 = 0,
};

/// Where a closure takes a captured value from: a register of the function
/// that makes the closure, or a captured value of that function.
pub const Capture = struct {
    kind: enum(u8) { local, up, self },
    idx: u16 = 0,
};

/// A function of the program: a proto for each number of arguments, and
/// maybe one with a rest parameter. All of them share the captured values.
/// A function object has the number of its FnInfo in word 1; a builtin as a
/// value has native_flag and the number of the builtin there.
pub const max_fixed = 20;
pub const no_proto = std.math.maxInt(u32);
pub const FnInfo = struct {
    fixed: [max_fixed + 1]u32 = @splat(no_proto),
    /// The proto with the rest parameter, and the number of arguments before it.
    rest_proto: u32 = no_proto,
    rest_min: u32 = 0,
    captures: []const Capture = &.{},
    name: []const u8 = "fn",
    /// Word 1 of its function objects, as layout.zig has it for the runtime:
    /// the number of this FnInfo in the low 32 bits (the code), then the
    /// arity, or any_arity when there is more than one or a rest parameter.
    meta: u64 = 0,
};
pub const native_flag: u64 = L.native_flag;

/// Instructions [start, end) of a proto are in a try. On a throw, the value
/// goes to register reg and the code goes on at target.
pub const TryEntry = struct { start: u32, end: u32, target: u32, reg: u16 };

const empty_code: [0]Ins = .{};

/// A place in the source: an index of `Vm.files`, a line and a column (from 1).
pub const Loc = struct { file: u32, line: u32, col: u32 };
/// The instructions from `pc` on have the place `loc` (an index of `Vm.locs`, or
/// `no_loc`), up to the next entry.
pub const LineEntry = struct { pc: u32, loc: u32 };
pub const no_loc: u32 = std.math.maxInt(u32);

pub const Proto = struct {
    code: [*]const Ins = &empty_code,
    len: u32 = 0,
    nregs: u32 = 0,
    arity: u32 = 0,
    /// The inner try comes first.
    trys: []const TryEntry = &.{},
    /// The name of the function for a stack trace. Empty for the code of a file.
    name: []const u8 = "",
    /// Sorted by pc. Empty when there is no debug information.
    lines: []const LineEntry = &.{},
};

/// A frame has three header words below register 0: return ip, caller fp,
/// and the closure (nil for a direct call).
pub const header = 3;

pub const Vm = struct {
    protos: []Proto,
    /// The indexes of the protos that have code, sorted by the address of the
    /// code, for `protoOf`. It is for the protos table that has the address
    /// `proto_order_ptr` and the length `proto_order_len` (the address is 0
    /// when the index is not valid).
    proto_order: []u32 = &.{},
    proto_order_ptr: usize = 0,
    proto_order_len: usize = 0,
    /// The end of the arguments of the builtin that runs, when they are above
    /// the registers of the frame (0 otherwise). A call of program code from
    /// the builtin (`callSync`) must not overwrite them.
    builtin_end: usize = 0,
    fns: []const FnInfo = &.{},
    /// The values of the names that def and defn give. A root of the collector.
    globals: []Value = &.{},
    /// For bytecode-loaded programs, the `FnInfo` index of each global `defn`
    /// (`no_proto` if not a pre-bound `defn`), materialized lazily on first read.
    global_fns: []const u32 = &.{},
    /// The name of each global, for UndefinedGlobal.
    global_names: []const []const u8 = &.{},
    /// The places and file names that `Proto.lines` point to.
    locs: []const Loc = &.{},
    files: []const []const u8 = &.{},
    limit: usize,
    /// Constants table. A 0 entry is materialized lazily by `const_loader` on first `op_loadk`.
    consts: []Value = &.{},
    const_loader: ?*const fn (ctx: ?*anyopaque, vm: *Vm, idx: usize) Value = null,
    const_ctx: ?*anyopaque = null,
    /// The slow paths. A fast handler reaches them through this table, so
    /// LLVM cannot inline them, and the fast handler needs no stack frame.
    slow: Slow = .{},
    /// The instruction that called into the runtime last, and its frame.
    /// A throw from the runtime unwinds from here.
    cur_ip: [*]const Ins = undefined,
    cur_fp: [*]Value = undefined,
    /// Set by a wait instruction that leaves the dispatch chain.
    suspended: bool = false,
    /// The call that a slow path of a call works on.
    call: CallSite = .{},
};

/// The value of the last throw.
pub var thrown: Value = nil;

pub const Slow = struct {
    add: Handler = slow_add,
    sub: Handler = slow_sub,
    addi: Handler = slow_addi,
    remi: Handler = slow_remi,
    jlt: Handler = CompareJump(true, false).slow,
    jnlt: Handler = CompareJump(false, false).slow,
    jlti: Handler = CompareJump(true, true).slow,
    jnlti: Handler = CompareJump(false, true).slow,
    overflow: Handler = slow_overflow,
    not_fn: Handler = slow_not_fn,
    call_builtin: Handler = slow_call_builtin,
    call_rest: Handler = slow_call_rest,
    apply: Handler = slow_apply,
    unbound: Handler = slow_unbound,
    loadk: Handler = slow_loadk,
};

fn slow_overflow(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    vm.cur_ip = ip;
    vm.cur_fp = fp;
    err.fatal("StackOverflow");
}

/// A call of a value that is not a function object, or with a number of
/// arguments that the function does not take. A keyword, map or set is
/// called as get, a vector as nth. The call is in vm.call.
fn slow_not_fn(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    vm.cur_ip = ip;
    vm.cur_fp = fp;
    const call = vm.call;
    const c = call.c;
    if (isObject(c)) {
        const kind = word(c, 0).* & 0xff;
        if (kind == L.Kind.function) err.fatal("ArityMismatch");
        // A multimethod: call its dispatch function with the same arguments.
        if (kind == L.Kind.multifn) return invoke(ip, fp, vm, word(c, 1).*, call.args, call.n);
        // An instance with the IFn protocol is called by its -invoke method.
        if (protocolsOf(c) & P.invoke != 0) {
            if (globalByName(vm, "clojure.core/%inst-invoke")) |f| {
                var a: [5]Value = undefined;
                if (call.n > 4) err.fatal("ArityMismatch");
                a[0] = c;
                for (0..call.n) |k| a[1 + k] = call.args[k];
                return hookCall(ip, fp, vm, f, a[0 .. 1 + call.n]);
            }
        }
        // An instance with the ILookup protocol is called as get.
        if (protocolsOf(c) & P.lookup != 0) {
            if (call.n < 1 or call.n > 2) err.fatal("ArityMismatch");
            var a: [3]Value = undefined;
            a[0] = c;
            for (0..call.n) |k| a[1 + k] = call.args[k];
            if (hookTarget(vm, get_hook)) |f| return hookCall(ip, fp, vm, f, a[0 .. 1 + call.n]);
        }
        // A keyword or symbol called with an ILookup instance is get of the
        // instance, as in the direct call (:a x).
        if ((kind == L.Kind.keyword or kind == L.Kind.symbol) and call.n >= 1 and call.n <= 2 and protocolsOf(call.args[0]) & P.lookup != 0) {
            var a: [3]Value = undefined;
            a[0] = call.args[0];
            a[1] = c;
            if (call.n == 2) a[2] = call.args[1];
            if (hookTarget(vm, get_hook)) |f| return hookCall(ip, fp, vm, f, a[0 .. 1 + call.n]);
        }
        const get_id = comptime builtinNumber("get");
        const nth_id = comptime builtinNumber("nth");
        const getter: ?usize = if (kind == L.Kind.keyword or kind == L.Kind.symbol or kind == L.Kind.map or kind == L.Kind.set) get_id else if (kind == L.Kind.vector) nth_id else null;
        if (getter) |id| {
            // A frame above the arguments: slot 0, then the arguments of get or nth.
            const frame = call.args + call.n;
            if (@intFromPtr(frame + call.n + 2) > vm.limit) err.fatal("StackOverflow");
            if (kind == L.Kind.keyword or kind == L.Kind.symbol) {
                if (call.n < 1 or call.n > 2) err.fatal("ArityMismatch");
                frame[1] = call.args[0];
                frame[2] = c;
                if (call.n == 2) frame[3] = call.args[1];
            } else {
                // A vector takes one argument, a map or set one or two (as clozy).
                const max: usize = if (kind == L.Kind.vector) 1 else 2;
                if (call.n < 1 or call.n > max) err.fatal("ArityMismatch");
                frame[1] = c;
                for (0..call.n) |k| frame[2 + k] = call.args[k];
            }
            heap.cells.argc = @intCast(call.n + 1);
            vm.builtin_end = @intFromPtr(frame + call.n + 2);
            fp[ip[0].a] = builtins.table[id].f(offsetOf(frame));
            vm.builtin_end = 0;
            return next(ip + 1, fp, vm);
        }
    }
    err.fatal("NotAFunction");
}

fn builtinNumber(comptime name: []const u8) usize {
    const names = @import("rt/names.zig").core;
    inline for (names, 0..) |n, i| {
        if (comptime std.mem.eql(u8, n, name)) return i;
    }
    @compileError("no builtin " ++ name);
}

pub inline fn next(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    return @call(.always_tail, ip[0].h, .{ ip, fp, vm });
}

pub inline fn rel(ip: [*]const Ins, off: isize) [*]const Ins {
    return @ptrFromInt(@as(usize, @bitCast(@as(isize, @bitCast(@intFromPtr(ip))) + off * @sizeOf(Ins))));
}

// ---- Cold paths: the generic functions of the runtime ----

noinline fn collect(top: [*]Value) void {
    heap.collect(offsetOf(top));
}

// ---- Instructions ----

pub fn op_loadi(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    fp[i.a] = fix(i.x);
    return next(ip + 1, fp, vm);
}

/// a = constant number x.
pub fn op_loadk(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    const v = vm.consts[@intCast(i.x)];
    if (v == 0) return @call(.always_tail, vm.slow.loadk, .{ ip, fp, vm });
    fp[i.a] = v;
    return next(ip + 1, fp, vm);
}

fn slow_loadk(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const idx: usize = @intCast(ip[0].x);
    const loader = vm.const_loader orelse err.fatal("Damaged");
    const v = loader(vm.const_ctx, vm, idx);
    vm.consts[idx] = v;
    fp[ip[0].a] = v;
    return next(ip + 1, fp, vm);
}

pub fn op_mov(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    fp[i.a] = fp[i.b];
    return next(ip + 1, fp, vm);
}

// A fast handler has no calls, so it needs no stack frame. Its slow path is
// a tail call to a second handler, which calls the runtime.

/// a = b + reg x
pub fn op_add(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    const l = fp[i.b];
    const r = fp[@intCast(i.x)];
    if (l & r & 1 == 0) return @call(.always_tail, vm.slow.add, .{ ip, fp, vm });
    const s = @addWithOverflow(@as(i64, @bitCast(l)), @as(i64, @bitCast(r - 1)));
    if (s[1] != 0) return @call(.always_tail, vm.slow.add, .{ ip, fp, vm });
    fp[i.a] = @bitCast(s[0]);
    return next(ip + 1, fp, vm);
}
fn slow_add(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    vm.cur_ip = ip;
    vm.cur_fp = fp;
    fp[i.a] = builtins.add(fp[i.b], fp[@intCast(i.x)]);
    return next(ip + 1, fp, vm);
}

/// a = b - reg x
pub fn op_sub(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    const l = fp[i.b];
    const r = fp[@intCast(i.x)];
    if (l & r & 1 == 0) return @call(.always_tail, vm.slow.sub, .{ ip, fp, vm });
    const s = @subWithOverflow(@as(i64, @bitCast(l)), @as(i64, @bitCast(r - 1)));
    if (s[1] != 0) return @call(.always_tail, vm.slow.sub, .{ ip, fp, vm });
    fp[i.a] = @bitCast(s[0]);
    return next(ip + 1, fp, vm);
}
fn slow_sub(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    vm.cur_ip = ip;
    vm.cur_fp = fp;
    fp[i.a] = builtins.sub(fp[i.b], fp[@intCast(i.x)]);
    return next(ip + 1, fp, vm);
}

/// a = b + constant; x is the constant shifted left by one.
pub fn op_addi(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    const l = fp[i.b];
    if (!isFix(l)) return @call(.always_tail, vm.slow.addi, .{ ip, fp, vm });
    const s = @addWithOverflow(@as(i64, @bitCast(l)), @as(i64, i.x));
    if (s[1] != 0) return @call(.always_tail, vm.slow.addi, .{ ip, fp, vm });
    fp[i.a] = @bitCast(s[0]);
    return next(ip + 1, fp, vm);
}
fn slow_addi(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    vm.cur_ip = ip;
    vm.cur_fp = fp;
    fp[i.a] = builtins.add(fp[i.b], fix(i.x >> 1));
    return next(ip + 1, fp, vm);
}

/// a = rem(b, constant x), with x > 0.
pub fn op_remi(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    const l = fp[i.b];
    if (!isFix(l)) return @call(.always_tail, vm.slow.remi, .{ ip, fp, vm });
    fp[i.a] = fix(@rem(unfix(l), @as(i64, i.x)));
    return next(ip + 1, fp, vm);
}
fn slow_remi(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    vm.cur_ip = ip;
    vm.cur_fp = fp;
    fp[i.a] = builtins.rem(fp[i.b], fix(i.x));
    return next(ip + 1, fp, vm);
}

pub fn op_jmp(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    return next(rel(ip, ip[0].x), fp, vm);
}

/// The compare-and-jump handlers. `want` is the result of a < b that
/// takes the jump; `imm` says that b is the constant in field b.
fn CompareJump(comptime want: bool, comptime imm: bool) type {
    return struct {
        const slow_name = (if (want) "jlt" else "jnlt") ++ (if (imm) "i" else "");
        inline fn right(i: Ins, fp: [*]Value) Value {
            return if (imm) fix(@as(i16, @bitCast(i.b))) else fp[i.b];
        }
        fn fast(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
            const i = ip[0];
            const l = fp[i.a];
            const r = right(i, fp);
            if (l & r & 1 == 0) return @call(.always_tail, @field(vm.slow, slow_name), .{ ip, fp, vm });
            const lt = @as(i64, @bitCast(l)) < @as(i64, @bitCast(r));
            const off: isize = if (lt == want) i.x else 1;
            return next(rel(ip, off), fp, vm);
        }
        fn slow(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
            const i = ip[0];
            vm.cur_ip = ip;
            vm.cur_fp = fp;
            const lt = builtins.lt(fp[i.a], right(i, fp)) == true_;
            const off: isize = if (lt == want) i.x else 1;
            return next(rel(ip, off), fp, vm);
        }
    };
}

/// Jump by x if a < b.
pub const op_jlt = CompareJump(true, false).fast;
/// Jump by x if not a < b.
pub const op_jnlt = CompareJump(false, false).fast;
/// Jump by x if a < constant b (b is a small signed integer).
pub const op_jlti = CompareJump(true, true).fast;
/// Jump by x if not a < constant b.
pub const op_jnlti = CompareJump(false, true).fast;

/// True when the value x is = to the fixnum k. Equal bits are equal values for a
/// fixnum. A value that is not a fixnum is not = to one, except an instance of
/// a type with IEquiv, which decides (ADR 0023).
inline fn equalsFixnum(ip: [*]const Ins, fp: [*]Value, vm: *Vm, x: Value, k: Value) bool {
    if (x == k) return true;
    if (!isObject(x)) return false;
    vm.cur_ip = ip;
    vm.cur_fp = fp;
    return ops.equal(x, k);
}

/// Jump by x if a = constant b.
pub fn op_jeqi(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    const off: isize = if (equalsFixnum(ip, fp, vm, fp[i.a], fix(@as(i16, @bitCast(i.b))))) i.x else 1;
    return next(rel(ip, off), fp, vm);
}

pub fn op_jnei(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    const off: isize = if (!equalsFixnum(ip, fp, vm, fp[i.a], fix(@as(i16, @bitCast(i.b))))) i.x else 1;
    return next(rel(ip, off), fp, vm);
}

/// Jump by x if a is nil.
pub fn op_jnil(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    const off: isize = if (fp[i.a] == nil) i.x else 1;
    return next(rel(ip, off), fp, vm);
}

pub fn op_jnnil(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    const off: isize = if (fp[i.a] != nil) i.x else 1;
    return next(rel(ip, off), fp, vm);
}

/// Jump by x if a is truthy.
pub fn op_jt(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    const v = fp[i.a];
    const off: isize = if (v != nil and v != false_) i.x else 1;
    return next(rel(ip, off), fp, vm);
}

/// Jump by x if a is nil or false.
pub fn op_jf(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    const v = fp[i.a];
    const off: isize = if (v == nil or v == false_) i.x else 1;
    return next(rel(ip, off), fp, vm);
}

/// Run the collector if the heap asks for it. Register a is the end of
/// the frame; the registers below it and all older frames are the roots.
pub fn op_poll(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    if (heap.cells.gc_pending != 0) collect(fp + ip[0].a);
    return next(ip + 1, fp, vm);
}

/// The protocols that builtins can hand over to an instance (ADR 0023). The
/// number of a protocol is its place in %flagged in core.clj, and a type has
/// the bit of each protocol that it implements (%flag-type!).
const P = L.Protocol;

const Hook = struct { name: []const u8, mask: u32 };

/// Builtins that an instance can take over. When the first argument of a call
/// is an instance of a type with a bit of the mask (for `=` any argument, for
/// `cons` the second), the call goes to the core function %inst-NAME with the
/// same arguments, and that function uses the protocols of the type. `apply`
/// is not a builtin, but it takes over in the same way when its last argument
/// is a Seqable instance (%inst-apply).
const hooked = [_]Hook{
    .{ .name = "map?", .mask = P.map },
    .{ .name = "set?", .mask = P.set },
    .{ .name = "seq?", .mask = P.seqable },
    .{ .name = "seq", .mask = P.seqable },
    .{ .name = "first", .mask = P.seqable },
    .{ .name = "rest", .mask = P.seqable },
    .{ .name = "next", .mask = P.seqable },
    .{ .name = "empty?", .mask = P.seqable | P.counted },
    .{ .name = "vec", .mask = P.seqable },
    .{ .name = "set", .mask = P.seqable },
    .{ .name = "cons", .mask = P.seqable },
    .{ .name = "count", .mask = P.counted | P.seqable },
    .{ .name = "get", .mask = P.lookup },
    .{ .name = "contains?", .mask = P.lookup },
    .{ .name = "assoc", .mask = P.associative },
    .{ .name = "dissoc", .mask = P.map },
    .{ .name = "keys", .mask = P.map | P.seqable },
    .{ .name = "vals", .mask = P.map | P.seqable },
    .{ .name = "conj", .mask = P.collection },
    .{ .name = "empty", .mask = P.collection },
    .{ .name = "disj", .mask = P.set },
    .{ .name = "nth", .mask = P.indexed },
    .{ .name = "deref", .mask = P.deref },
};

/// The index in `hooked` plus 1 of each builtin, or 0.
const hook_of = blk: {
    const names = @import("rt/names.zig").core;
    @setEvalBranchQuota(100_000);
    var t: [names.len]u8 = @splat(0);
    for (hooked, 0..) |h, k| {
        for (names, 0..) |n, i| {
            if (std.mem.eql(u8, n, h.name)) t[i] = k + 1;
        }
    }
    break :blk t;
};

const cons_hook = hookIndex("cons");
const get_hook = hookIndex("get");

fn hookIndex(comptime name: []const u8) usize {
    for (hooked, 0..) |h, k| if (std.mem.eql(u8, h.name, name)) return k;
    @compileError("no hook " ++ name);
}

/// The bits of the protocols that the type of v implements, or 0 when v is not
/// an instance.
fn protocolsOf(v: Value) u32 {
    if (!isObject(v) or word(v, 0).* & 0xff != L.Kind.instance) return 0;
    return @intCast(val.getNum(val.get(v, 0), 5));
}

/// True when the call of the hooked builtin h (an index plus 1 in `hook_of`)
/// has an instance to take over.
fn wantsHook(h: usize, args: []const Value) bool {
    const mask = hooked[h - 1].mask;
    const at: usize = if (h - 1 == cons_hook) 1 else 0;
    return args.len > at and protocolsOf(args[at]) & mask != 0;
}

/// The function value of the global with this name, or null.
fn globalByName(vm: *Vm, name: []const u8) ?Value {
    for (vm.global_names, 0..) |g, slot| {
        if (!std.mem.eql(u8, g, name)) continue;
        var v = vm.globals[slot];
        if (v == 0 and slot < vm.global_fns.len and vm.global_fns[slot] != no_proto) {
            v = newFunction(vm, vm.global_fns[slot]);
            vm.globals[slot] = v;
        }
        return if (v == 0) null else v;
    }
    return null;
}

/// The function %inst-NAME for the hook h (an index of `hooked`), or null.
fn hookTarget(vm: *Vm, h: usize) ?Value {
    const names = comptime blk: {
        var n: [hooked.len][]const u8 = undefined;
        for (hooked, 0..) |x, k| n[k] = "clojure.core/%inst-" ++ x.name;
        break :blk n;
    };
    return globalByName(vm, names[h]);
}

/// Call f with the arguments, above the registers of the running function.
/// The result goes to register a of the instruction at ip, as for any call.
inline fn hookCall(ip: [*]const Ins, fp: [*]Value, vm: *Vm, f: Value, args: []const Value) Value {
    const p = protoOf(vm, ip) orelse err.fatal("Damaged");
    const frame = fp + p.nregs + header;
    if (@intFromPtr(frame + args.len + 1) > vm.limit) err.fatal("StackOverflow");
    for (args, 0..) |x, k| frame[k] = x;
    return invoke(ip, fp, vm, f, frame, args.len);
}

/// a = builtin number (x & 0xffff) with (x >> 16) arguments in registers
/// b, b+1, ... Register b-1 is slot 0 of the frame that the builtin sees.
/// A builtin never collects (ADR 0003), so no poll is needed here.
pub fn op_builtin(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    const id: u32 = @intCast(i.x & 0xffff);
    heap.cells.argc = @intCast(i.x >> 16);
    vm.cur_ip = ip;
    vm.cur_fp = fp;
    const h = if (id < hook_of.len) hook_of[id] else 0;
    if (h != 0) {
        const n: usize = @intCast(i.x >> 16);
        const args = (fp + i.b)[0..n];
        if (wantsHook(h, args)) {
            if (hookTarget(vm, h - 1)) |f| return hookCall(ip, fp, vm, f, args);
        }
    }
    fp[i.a] = builtins.table[id].f(offsetOf(fp + i.b - 1));
    return next(ip + 1, fp, vm);
}

/// Direct call of proto x. The arguments are in registers b, b+1, ...
/// The result goes to register a of the caller.
pub fn op_call(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    const p = &vm.protos[@intCast(i.x)];
    const nfp = fp + i.b;
    if (@intFromPtr(nfp + p.nregs) > vm.limit) return @call(.always_tail, vm.slow.overflow, .{ ip, fp, vm });
    (nfp - 3)[0] = @intFromPtr(ip + 1);
    (nfp - 2)[0] = @intFromPtr(fp);
    (nfp - 1)[0] = nil;
    return next(p.code, nfp, vm);
}

/// Tail call of proto x. The arguments are in registers b, b+1, ... They
/// move to register 0 and up, and the frame is used again.
pub fn op_tcall(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    const p = &vm.protos[@intCast(i.x)];
    if (@intFromPtr(fp + p.nregs) > vm.limit) return @call(.always_tail, vm.slow.overflow, .{ ip, fp, vm });
    for (0..p.arity) |k| fp[k] = fp[i.b + k];
    (fp - 1)[0] = nil;
    return next(p.code, fp, vm);
}

/// A call: the value, where its arguments are (registers of the caller),
/// and how many there are.
/// `rest` is 0, or the value for the rest parameter in place of a list of the
/// extra arguments (%call-rest).
pub const CallSite = struct { c: Value = nil, args: [*]Value = undefined, n: usize = 0, rest: Value = 0 };

/// Call c with n arguments at args. Three registers below args are free for
/// the header. The result goes to register a of the instruction at ip. A
/// slow path finds the call in vm.call.
inline fn invoke(ip: [*]const Ins, fp: [*]Value, vm: *Vm, c: Value, args: [*]Value, n: usize) Value {
    if (!isObject(c) or word(c, 0).* & 0xff != L.Kind.function) {
        vm.call = .{ .c = c, .args = args, .n = n };
        return @call(.always_tail, vm.slow.not_fn, .{ ip, fp, vm });
    }
    const w = word(c, 1).*;
    if (w & native_flag != 0) {
        vm.call = .{ .c = c, .args = args, .n = n };
        return @call(.always_tail, vm.slow.call_builtin, .{ ip, fp, vm });
    }
    const f = &vm.fns[@intCast(w & 0xffff_ffff)];
    const pi: u32 = if (n <= max_fixed) f.fixed[n] else no_proto;
    if (pi == no_proto) {
        vm.call = .{ .c = c, .args = args, .n = n };
        if (f.rest_proto == no_proto or n < f.rest_min) return @call(.always_tail, vm.slow.not_fn, .{ ip, fp, vm });
        return @call(.always_tail, vm.slow.call_rest, .{ ip, fp, vm });
    }
    const p = &vm.protos[pi];
    if (@intFromPtr(args + p.nregs) > vm.limit) return @call(.always_tail, vm.slow.overflow, .{ ip, fp, vm });
    (args - 3)[0] = @intFromPtr(ip + 1);
    (args - 2)[0] = @intFromPtr(fp);
    (args - 1)[0] = c;
    return next(p.code, args, vm);
}

/// A builtin as a value, called.
fn slow_call_builtin(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    vm.cur_ip = ip;
    vm.cur_fp = fp;
    const call = vm.call;
    const w = word(call.c, 1).*;
    const id: usize = @intCast(w & 0xffff_ffff);
    heap.cells.argc = @intCast(call.n);
    if (w & write_flag != 0) {
        // print and the others as a value: they can make the thread wait.
        // The call instruction runs again when the thread goes on.
        const r = sched.writeTry(offsetOf(call.args - 1), @intCast(id));
        if (r == 0) return suspendHere(ip, fp, vm);
        fp[ip[0].a] = r;
        return next(ip + 1, fp, vm);
    }
    if (w & prelude_flag != 0) return @call(.always_tail, slow_call_prelude, .{ ip, fp, vm });
    const h = if (id < hook_of.len) hook_of[id] else 0;
    if (h != 0 and call.n >= 1) {
        const args = call.args[0..call.n];
        if (wantsHook(h, args)) {
            if (hookTarget(vm, h - 1)) |f| return hookCall(ip, fp, vm, f, args);
        }
    }
    vm.builtin_end = @intFromPtr(call.args + call.n);
    fp[ip[0].a] = builtins.table[id].f(offsetOf(call.args - 1));
    vm.builtin_end = 0;
    return next(ip + 1, fp, vm);
}

/// take!, apply and the other functions of the prelude, called as values.
/// They do what their instructions do; one that must wait runs again when
/// the thread goes on.
fn slow_call_prelude(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const call = vm.call;
    const which: Prelude = @fromBackingInt(@intCast(word(call.c, 1).* & 0xff));
    const frame = offsetOf(call.args - 1);
    const a = call.args;
    const r: Value = switch (which) {
        .apply => {
            if (call.n < 2) err.fatal("ArityMismatch");
            // An instance takes over with all the arguments, so this comes
            // before the arguments move.
            if (protocolsOf(a[call.n - 1]) & P.seqable != 0) {
                if (globalByName(vm, "clojure.core/%inst-apply")) |h| return hookCall(ip, fp, vm, h, a[0..call.n]);
            }
            // The fixed arguments move down by one; the items of the last follow.
            const f = a[0];
            var n: usize = 0;
            for (1..call.n - 1) |k| {
                a[n] = a[k];
                n += 1;
            }
            var it = seq.seqOf(a[call.n - 1]);
            while (it != nil) : (it = seq.next(it)) {
                if (@intFromPtr(a + n + 1) > vm.limit) err.fatal("StackOverflow");
                a[n] = seq.first(it);
                n += 1;
            }
            return invoke(ip, fp, vm, f, a, n);
        },
        .take => blk: {
            if (call.n != 1) err.fatal("ArityMismatch");
            break :blk sched.takeTry(frame, a[0]);
        },
        .put => blk: {
            if (call.n != 2) err.fatal("ArityMismatch");
            break :blk sched.putTry(frame, a[0], a[1]);
        },
        .yield => blk: {
            if (call.n != 0) err.fatal("ArityMismatch");
            break :blk sched.yieldTry(frame);
        },
        .spawn => blk: {
            if (call.n != 1) err.fatal("ArityMismatch");
            break :blk sched.resultChan(sched.spawn(frame, a[0]));
        },
        .sleep => blk: {
            if (call.n != 1) err.fatal("ArityMismatch");
            break :blk sched.sleepTry(frame, a[0]);
        },
        .wait_fd => blk: {
            if (call.n != 2) err.fatal("ArityMismatch");
            break :blk sched.waitFdTry(frame, a[0], a[1]);
        },
        .read_line => blk: {
            if (call.n != 0) err.fatal("ArityMismatch");
            break :blk sched.readLineTry(frame);
        },
        // (%fn-arity f): the list (highest fixed arity, or -1; number of
        // arguments before the rest parameter, or -1) of a function of the
        // program, and nil for any other value.
        .fn_arity => blk: {
            if (call.n != 1) err.fatal("ArityMismatch");
            const c = a[0];
            if (!isObject(c) or word(c, 0).* & 0xff != L.Kind.function or word(c, 1).* & native_flag != 0) break :blk nil;
            const info = &vm.fns[@intCast(word(c, 1).* & 0xffff_ffff)];
            var highest: i64 = -1;
            for (info.fixed, 0..) |p, n| {
                if (p != no_proto) highest = @intCast(n);
            }
            const rest_min: i64 = if (info.rest_proto != no_proto) info.rest_min else -1;
            break :blk seq.listOfSlice(&.{ fix(highest), fix(rest_min) });
        },
        // (%call-rest f args rest): call f, which has a rest parameter, with the
        // items of args and with rest as the rest parameter. args has as many
        // items as f has before its rest parameter.
        .call_rest => {
            if (call.n != 3) err.fatal("ArityMismatch");
            const f = a[0];
            const items = a[1];
            const rest = a[2];
            if (!isObject(f) or word(f, 0).* & 0xff != L.Kind.function or word(f, 1).* & native_flag != 0) err.fatal("ArityMismatch");
            const info = &vm.fns[@intCast(word(f, 1).* & 0xffff_ffff)];
            if (info.rest_proto == no_proto) err.fatal("ArityMismatch");
            var n: usize = 0;
            var it = seq.seqOf(items);
            while (it != nil) : (it = seq.next(it)) {
                if (@intFromPtr(a + n + 1) > vm.limit) err.fatal("StackOverflow");
                a[n] = seq.first(it);
                n += 1;
            }
            if (n != info.rest_min) err.fatal("ArityMismatch");
            vm.call = .{ .c = f, .args = a, .n = n, .rest = rest };
            return @call(.always_tail, slow_call_rest, .{ ip, fp, vm });
        },
    };
    if (r == 0) return suspendHere(ip, fp, vm);
    fp[ip[0].a] = r;
    return next(ip + 1, fp, vm);
}

/// A call that goes to the rest parameter: the extra arguments become a
/// list (nil when there are none).
fn slow_call_rest(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    vm.cur_ip = ip;
    vm.cur_fp = fp;
    const call = vm.call;
    const f = &vm.fns[@intCast(word(call.c, 1).* & 0xffff_ffff)];
    const m = f.rest_min;
    if (@intFromPtr(call.args + m + 1) > vm.limit) return @call(.always_tail, vm.slow.overflow, .{ ip, fp, vm });
    call.args[m] = if (call.rest != 0) call.rest else if (call.n > m) seq.listOfSlice(call.args[m..call.n]) else nil;
    const p = &vm.protos[f.rest_proto];
    if (@intFromPtr(call.args + p.nregs) > vm.limit) return @call(.always_tail, vm.slow.overflow, .{ ip, fp, vm });
    (call.args - 3)[0] = @intFromPtr(ip + 1);
    (call.args - 2)[0] = @intFromPtr(fp);
    (call.args - 1)[0] = call.c;
    return next(p.code, call.args, vm);
}

/// Call of the value in register (x & 0xffff) with (x >> 16) arguments in
/// registers b, b+1, ...
pub fn op_callr(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    return invoke(ip, fp, vm, fp[@intCast(i.x & 0xffff)], fp + i.b, @intCast(i.x >> 16));
}

/// (apply f a ... s): registers b, b+1, ... hold f, the arguments and the
/// sequence s; x is the number of those registers. The arguments and the
/// items of s go to a new window above them, and f is called there.
pub fn op_apply(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    return @call(.always_tail, vm.slow.apply, .{ ip, fp, vm });
}

fn slow_apply(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    const regs: usize = @intCast(i.x);
    const args = fp + i.b + regs + header;
    var n: usize = 0;
    if (@intFromPtr(args + regs) > vm.limit) return @call(.always_tail, vm.slow.overflow, .{ ip, fp, vm });
    for (1..regs - 1) |k| {
        args[n] = fp[i.b + k];
        n += 1;
    }
    vm.cur_ip = ip;
    vm.cur_fp = fp;
    if (protocolsOf(fp[i.b + regs - 1]) & P.seqable != 0) {
        if (globalByName(vm, "clojure.core/%inst-apply")) |f| return hookCall(ip, fp, vm, f, (fp + i.b)[0..regs]);
    }
    var s = seq.seqOf(fp[i.b + regs - 1]);
    while (s != nil) : (s = seq.next(s)) {
        if (@intFromPtr(args + n + 1) > vm.limit) err.fatal("StackOverflow");
        args[n] = seq.first(s);
        n += 1;
    }
    return invoke(ip, fp, vm, fp[i.b], args, n);
}

/// a = the closure of the running function (for a named fn).
pub fn op_self(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    fp[ip[0].a] = (fp - 1)[0];
    return next(ip + 1, fp, vm);
}

/// a = global x. A global that nothing has defined yet is 0 (unbound);
/// reading it throws UndefinedGlobal, as in clozy.
pub fn op_getg(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    const v = vm.globals[@intCast(i.x)];
    if (v == 0) return @call(.always_tail, vm.slow.unbound, .{ ip, fp, vm });
    fp[i.a] = v;
    return next(ip + 1, fp, vm);
}

fn slow_unbound(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const slot: usize = @intCast(ip[0].x);
    if (slot < vm.global_fns.len) {
        const fn_idx = vm.global_fns[slot];
        if (fn_idx != no_proto) {
            const f = newFunction(vm, fn_idx);
            vm.globals[slot] = f;
            fp[ip[0].a] = f;
            return next(ip + 1, fp, vm);
        }
    }
    vm.cur_ip = ip;
    vm.cur_fp = fp;
    @import("rt/runtime.zig").rt_undefined(vm.global_names[slot]);
    unreachable;
}

/// a = global x, or nil when it is unbound (%maybe-global).
pub fn op_getg_maybe(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    const slot: usize = @intCast(i.x);
    var v = vm.globals[slot];
    if (v == 0 and slot < vm.global_fns.len) {
        const fn_idx = vm.global_fns[slot];
        if (fn_idx != no_proto) {
            v = newFunction(vm, fn_idx);
            vm.globals[slot] = v;
        }
    }
    fp[i.a] = if (v == 0) nil else v;
    return next(ip + 1, fp, vm);
}

/// global x = a when x is unbound (defonce). a = nil otherwise.
pub fn op_setg_once(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    const slot: usize = @intCast(i.x);
    const g = &vm.globals[slot];
    const bound = g.* != 0 or (slot < vm.global_fns.len and vm.global_fns[slot] != no_proto);
    if (!bound) g.* = fp[i.a] else fp[i.a] = nil;
    return next(ip + 1, fp, vm);
}

/// Jump by x if global b is bound (for defonce: do not run its value).
pub fn op_jbound(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    const slot: usize = i.b;
    const bound = vm.globals[slot] != 0 or (slot < vm.global_fns.len and vm.global_fns[slot] != no_proto);
    const off: isize = if (bound) i.x else 1;
    return next(rel(ip, off), fp, vm);
}

/// global x = a
pub fn op_setg(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    vm.globals[@intCast(i.x)] = fp[i.a];
    return next(ip + 1, fp, vm);
}

pub fn op_ret(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const v = fp[ip[0].a];
    const rip_raw = (fp - 3)[0];
    if (rip_raw == 0) return v;
    const rip: [*]const Ins = @ptrFromInt(rip_raw);
    const cfp: [*]Value = @ptrFromInt((fp - 2)[0]);
    cfp[(rip - 1)[0].a] = v;
    return next(rip, cfp, vm);
}

/// a = a new closure of function x (an FnInfo), a function object on the
/// heap of the runtime, with the values that the function captures.
pub fn op_closure(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    const f = &vm.fns[@intCast(i.x)];
    const n = f.captures.len;
    const obj: Value = heap.allocZ(L.Kind.function, 1 + n, false);
    word(obj, 1).* = f.meta;
    for (f.captures, 0..) |c, k| {
        word(obj, 2 + k).* = switch (c.kind) {
            .local => fp[c.idx],
            .up => word((fp - 1)[0], 2 + @as(usize, c.idx)).*,
            .self => (fp - 1)[0],
        };
    }
    fp[i.a] = obj;
    return next(ip + 1, fp, vm);
}

/// A function object with no captured values, for a defn. Made before the
/// program runs.
pub fn newFunction(vm: *const Vm, fn_idx: usize) Value {
    const obj: Value = heap.allocZ(L.Kind.function, 1, false);
    word(obj, 1).* = vm.fns[fn_idx].meta;
    return obj;
}

/// Set with native_flag: print or one of the others, with the mode of
/// sched.writeTry in the low bits.
pub const write_flag: u64 = 1 << 62;

/// Set with native_flag: a function of the prelude (Prelude) other than print.
pub const prelude_flag: u64 = 1 << 61;
pub const Prelude = enum(u8) { apply, take, put, yield, spawn, sleep, wait_fd, read_line, fn_arity, call_rest };

/// apply, take! or another function of the prelude as a value.
pub fn newPreludeFunction(which: Prelude) Value {
    const obj: Value = heap.allocZ(L.Kind.function, 1, false);
    word(obj, 1).* = native_flag | prelude_flag | @backingInt(which);
    return obj;
}

/// print and the others as a value.
pub fn newWriteFunction(mode: u8) Value {
    const obj: Value = heap.allocZ(L.Kind.function, 1, false);
    word(obj, 1).* = native_flag | write_flag | mode;
    return obj;
}

/// A builtin as a value.
pub fn newBuiltinFunction(id: usize) Value {
    const obj: Value = heap.allocZ(L.Kind.function, 1, false);
    word(obj, 1).* = native_flag | id;
    return obj;
}

/// a = captured value number b of the running closure.
pub fn op_getup(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    fp[i.a] = word((fp - 1)[0], 2 + @as(usize, i.b)).*;
    return next(ip + 1, fp, vm);
}

// ---- Green threads ----

/// Leave the dispatch chain: the thread waits. It goes on at this
/// instruction, which asks the runtime again.
inline fn suspendHere(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    vm.cur_ip = ip;
    vm.cur_fp = fp;
    vm.suspended = true;
    return 0;
}

/// a = (take! b). The window has one free register below it, like a builtin.
pub fn op_take(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    vm.cur_ip = ip;
    vm.cur_fp = fp;
    const r = sched.takeTry(offsetOf(fp + i.b - 1), fp[i.b]);
    if (r == 0) return suspendHere(ip, fp, vm);
    fp[i.a] = r;
    return next(ip + 1, fp, vm);
}

/// a = (put! b b+1)
pub fn op_put(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    vm.cur_ip = ip;
    vm.cur_fp = fp;
    const r = sched.putTry(offsetOf(fp + i.b - 1), fp[i.b], fp[i.b + 1]);
    if (r == 0) return suspendHere(ip, fp, vm);
    fp[i.a] = r;
    return next(ip + 1, fp, vm);
}

/// a = (yield)
pub fn op_yield(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    const r = sched.yieldTry(offsetOf(fp + i.b - 1));
    if (r == 0) return suspendHere(ip, fp, vm);
    fp[i.a] = r;
    return next(ip + 1, fp, vm);
}

/// a = (print ...) and the others: x is the mode of sched.writeTry and the
/// number of arguments << 8. Writing can make the thread wait.
pub fn op_write(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    vm.cur_ip = ip;
    vm.cur_fp = fp;
    heap.cells.argc = @intCast(i.x >> 8);
    const r = sched.writeTry(offsetOf(fp + i.b - 1), @intCast(i.x & 0xff));
    if (r == 0) return suspendHere(ip, fp, vm);
    fp[i.a] = r;
    return next(ip + 1, fp, vm);
}

/// a = (wait-fd b b+1)
pub fn op_waitfd(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    vm.cur_ip = ip;
    vm.cur_fp = fp;
    const r = sched.waitFdTry(offsetOf(fp + i.b - 1), fp[i.b], fp[i.b + 1]);
    if (r == 0) return suspendHere(ip, fp, vm);
    fp[i.a] = r;
    return next(ip + 1, fp, vm);
}

/// a = (read-line)
pub fn op_readline(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    vm.cur_ip = ip;
    vm.cur_fp = fp;
    const r = sched.readLineTry(offsetOf(fp + i.b - 1));
    if (r == 0) return suspendHere(ip, fp, vm);
    fp[i.a] = r;
    return next(ip + 1, fp, vm);
}

/// a = (sleep b)
pub fn op_sleep(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    vm.cur_ip = ip;
    vm.cur_fp = fp;
    const r = sched.sleepTry(offsetOf(fp + i.b - 1), fp[i.b]);
    if (r == 0) return suspendHere(ip, fp, vm);
    fp[i.a] = r;
    return next(ip + 1, fp, vm);
}

/// a = (spawn b): a new thread runs the function in b. a is the channel
/// that gets its result.
pub fn op_spawn(ip: [*]const Ins, fp: [*]Value, vm: *Vm) Value {
    const i = ip[0];
    vm.cur_ip = ip;
    vm.cur_fp = fp;
    const id = sched.spawn(offsetOf(fp + i.b - 1), fp[i.b]);
    fp[i.a] = sched.resultChan(id);
    return next(ip + 1, fp, vm);
}

/// All instruction handlers in a fixed order, for portable bytecode encoding
/// and decoding (bytecode.zig).
pub const handlers = [_]Handler{
    op_loadi, op_loadk,   op_mov,        op_add,       op_sub,    op_addi,
    op_remi,  op_jmp,     op_jlt,        op_jnlt,      op_jlti,   op_jnlti,
    op_jeqi,  op_jnei,    op_jnil,       op_jnnil,     op_jt,     op_jf,
    op_poll,  op_builtin, op_call,       op_tcall,     op_callr,  op_apply,
    op_self,  op_getg,    op_getg_maybe, op_setg_once, op_jbound, op_setg,
    op_ret,   op_closure, op_getup,      op_take,      op_put,    op_yield,
    op_write, op_waitfd,  op_readline,   op_sleep,     op_spawn,
};

pub fn handlerOp(h: Handler) ?u8 {
    for (handlers, 0..) |cand, i| {
        if (cand == h) return @intCast(i);
    }
    return null;
}

comptime {
    @setEvalBranchQuota(10000);
    for (std.meta.declarations(@This())) |name| {
        if (std.mem.startsWith(u8, name, "op_")) {
            const h: Handler = @field(@This(), name);
            var found = false;
            for (handlers) |cand| {
                if (cand == h) found = true;
            }
            if (!found) @compileError("vm.handlers is missing " ++ name);
        }
    }
}

const VThread = struct { started: bool = false, ip: [*]const Ins = undefined, fp: [*]Value = undefined };
var vthreads: [sched.max_threads]VThread = @splat(.{});
var high_vthread: usize = 0;

pub extern fn clozy_native_call(call: *const fn (?*anyopaque) callconv(.c) void, ctx: ?*anyopaque, result: *?*const anyopaque) c_int;
pub extern fn clozy_native_abort(result: ?*const anyopaque) noreturn;

const Run = struct { vm: *Vm, ip: [*]const Ins, fp: [*]Value, result: Value = 0 };

fn runInvoke(raw: ?*anyopaque) callconv(.c) void {
    const r: *Run = @ptrCast(@alignCast(raw.?));
    r.result = r.ip[0].h(r.ip, r.fp, r.vm);
}

fn protoAddressLess(protos: []const Proto, a: u32, b: u32) bool {
    return @intFromPtr(protos[a].code) < @intFromPtr(protos[b].code);
}

/// Make the index of `protoOf` again. It gives false when there is no memory.
fn buildProtoOrder(vm: *Vm) bool {
    const a = std.heap.page_allocator;
    if (vm.proto_order.len != 0) a.free(vm.proto_order);
    vm.proto_order = &.{};
    vm.proto_order_ptr = 0;
    var n: usize = 0;
    for (vm.protos) |p| n += @intFromBool(p.len != 0);
    const order = a.alloc(u32, n) catch return false;
    var k: usize = 0;
    for (vm.protos, 0..) |p, i| {
        if (p.len == 0) continue;
        order[k] = @intCast(i);
        k += 1;
    }
    std.sort.pdq(u32, order, @as([]const Proto, vm.protos), protoAddressLess);
    vm.proto_order = order;
    vm.proto_order_ptr = @intFromPtr(vm.protos.ptr) | 1;
    vm.proto_order_len = vm.protos.len;
    return true;
}

/// The proto whose code has ip. A throw asks for one proto per frame, and
/// core has many protos, so this searches an index and does not scan.
fn protoOf(vm: *Vm, ip: [*]const Ins) ?*const Proto {
    if (vm.proto_order_ptr != (@intFromPtr(vm.protos.ptr) | 1) or vm.proto_order_len != vm.protos.len) {
        if (!buildProtoOrder(vm)) return protoOfScan(vm, ip);
    }
    const at = @intFromPtr(ip);
    // The last proto with code that starts at or before ip.
    var lo: usize = 0;
    var hi: usize = vm.proto_order.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (@intFromPtr(vm.protos[vm.proto_order[mid]].code) <= at) lo = mid + 1 else hi = mid;
    }
    if (lo == 0) return null;
    const p = &vm.protos[vm.proto_order[lo - 1]];
    return if (at < @intFromPtr(p.code) + p.len * @sizeOf(Ins)) p else null;
}

fn protoOfScan(vm: *Vm, ip: [*]const Ins) ?*const Proto {
    for (vm.protos) |*p| {
        const a = @intFromPtr(p.code);
        if (@intFromPtr(ip) >= a and @intFromPtr(ip) < a + p.len * @sizeOf(Ins)) return p;
    }
    return null;
}

/// Find the try that takes the value that was thrown at ip in frame fp.
/// A caller is at the call instruction, which is before its return ip.
fn unwind(vm: *Vm, ip0: [*]const Ins, fp0: [*]Value) ?struct { ip: [*]const Ins, fp: [*]Value } {
    var ip = ip0;
    var fp = fp0;
    while (true) {
        const p = protoOf(vm, ip) orelse return null;
        const at: u32 = @intCast((@intFromPtr(ip) - @intFromPtr(p.code)) / @sizeOf(Ins));
        for (p.trys) |t| {
            if (at >= t.start and at < t.end) {
                fp[t.reg] = thrown;
                return .{ .ip = p.code + t.target, .fp = fp };
            }
        }
        const rip = (fp - 3)[0];
        if (rip == 0) return null;
        ip = @as([*]const Ins, @ptrFromInt(rip)) - 1;
        fp = @ptrFromInt((fp - 2)[0]);
    }
}

/// The proto that runs a thread of c: c called with no arguments.
fn threadProto(vm: *Vm, c: Value) u32 {
    if (!isObject(c) or word(c, 0).* & 0xff != L.Kind.function) return no_proto;
    const w = word(c, 1).*;
    if (w & native_flag != 0) return no_proto;
    const f = &vm.fns[@intCast(w & 0xffff_ffff)];
    if (f.fixed[0] != no_proto) return f.fixed[0];
    if (f.rest_proto != no_proto and f.rest_min == 0) return f.rest_proto;
    return no_proto;
}

/// Set up the first frame of a thread at the offset `base` of its stack.
/// Word 0 of the stack is not used by the frame.
fn firstFrame(base: usize, closure: Value) [*]Value {
    const fp: [*]Value = @ptrFromInt(memory.base + base + 8 + header * 8);
    (fp - 3)[0] = 0;
    (fp - 2)[0] = 0;
    (fp - 1)[0] = closure;
    return fp;
}

pub const Outcome = union(enum) { value: Value, thrown: Value, waits };

/// The VM that runs now, if any: a synchronous call goes above its frames.
pub var running: ?*Vm = null;

// The calls that led to an uncaught error, from the innermost. Only the first
// and the last `trace_part` frames are kept, so a deep recursion costs no memory.
// A tail call has no frame of its own, so it is not in the trace.
const trace_part = 16;
const Frame = struct { proto: *const Proto, pc: u32 };
var trace_head: [trace_part]Frame = undefined;
var trace_last: [trace_part]Frame = undefined;
var trace_count: usize = 0;
var trace_vm: ?*Vm = null;

/// Remember the frames of the thread that stopped at ip in frame fp.
fn captureTrace(vm: *Vm, ip0: [*]const Ins, fp0: [*]Value) void {
    var ip = ip0;
    var fp = fp0;
    trace_vm = vm;
    trace_count = 0;
    while (true) {
        const p = protoOf(vm, ip) orelse return;
        const frame: Frame = .{ .proto = p, .pc = @intCast((@intFromPtr(ip) - @intFromPtr(p.code)) / @sizeOf(Ins)) };
        if (trace_count < trace_part) trace_head[trace_count] = frame;
        trace_last[trace_count % trace_part] = frame;
        trace_count += 1;
        const rip = (fp - 3)[0];
        if (rip == 0) return;
        ip = @as([*]const Ins, @ptrFromInt(rip)) - 1;
        fp = @ptrFromInt((fp - 2)[0]);
    }
}

/// The entry of `lines` for the instruction pc: the last one that starts at or before it.
fn locAt(p: *const Proto, pc: u32) ?u32 {
    var lo: usize = 0;
    var hi: usize = p.lines.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (p.lines[mid].pc <= pc) lo = mid + 1 else hi = mid;
    }
    if (lo == 0) return null;
    const loc = p.lines[lo - 1].loc;
    return if (loc == no_loc) null else loc;
}

/// A line of a trace, made without std.fmt: it would make the runtime larger.
const Line = struct {
    buf: [1024]u8 = undefined,
    len: usize = 0,

    fn str(l: *Line, text: []const u8) void {
        const n = @min(text.len, l.buf.len - l.len);
        @memcpy(l.buf[l.len..][0..n], text[0..n]);
        l.len += n;
    }

    fn num(l: *Line, x: usize) void {
        var digits: [20]u8 = undefined;
        var i: usize = digits.len;
        var n = x;
        while (true) {
            i -= 1;
            digits[i] = '0' + @as(u8, @intCast(n % 10));
            n /= 10;
            if (n == 0) break;
        }
        l.str(digits[i..]);
    }

    fn write(l: *Line, sink: Sink) void {
        l.str("\n");
        sink(l.buf[0..l.len]);
    }
};

fn printFrame(vm: *Vm, f: Frame, sink: Sink) void {
    var line: Line = .{};
    line.str("  at");
    const named = f.proto.name.len > 0;
    if (named) {
        line.str(" ");
        line.str(f.proto.name);
    }
    if (locAt(f.proto, f.pc)) |i| {
        const l = vm.locs[i];
        line.str(if (named) " (" else " ");
        line.str(vm.files[l.file]);
        line.str(":");
        line.num(l.line);
        line.str(":");
        line.num(l.col);
        if (named) line.str(")");
    } else if (!named) {
        line.str(" ?");
    }
    line.write(sink);
}

/// Where a trace goes: a function that takes the bytes of a line.
pub const Sink = *const fn ([]const u8) void;

fn stderrSink(bytes: []const u8) void {
    @import("sys.zig").writeAll(2, bytes) catch {};
}

/// Write the calls that led to the last uncaught error, one line for each
/// frame, and forget them. Nothing when there are none.
pub fn printTrace(sink: Sink) void {
    const vm = trace_vm orelse return;
    const n = trace_count;
    trace_count = 0;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        if (i >= trace_part and i < n -| trace_part) {
            var line: Line = .{};
            line.str("  ... ");
            line.num(n - 2 * trace_part);
            line.str(" more");
            line.write(sink);
            i = n - trace_part - 1;
            continue;
        }
        printFrame(vm, if (i < trace_part) trace_head[i] else trace_last[i % trace_part], sink);
    }
}

/// As clozy: "error: message" for a runtime error, else "uncaught: value". Then
/// the calls that led to it, if there are any.
pub fn printUncaught(x: Value) void {
    const text = val.stringBytes(@import("rt/runtime.zig").rt_describe(x));
    stderrSink(text);
    stderrSink("\n");
    printTrace(stderrSink);
}

/// Run proto idx with one argument as the main thread, and the threads
/// that it spawns, until the main thread ends. Gives its result, or what it
/// threw.
pub fn runMain(vm: *Vm, idx: usize, arg: Value) Outcome {
    sched.restart();
    trace_count = 0;
    for (vthreads[0..high_vthread]) |*t| t.started = false;
    while (true) {
        const id_i = sched.pick();
        if (id_i < 0) break;
        const id: usize = @intCast(id_i);
        if (id + 1 > high_vthread) high_vthread = id + 1;
        vm.limit = memory.base + heap.cells.limit;
        const t = &vthreads[id];
        if (!t.started) {
            t.started = true;
            if (id == 0) {
                t.fp = firstFrame(sched.mainStack(), nil);
                t.fp[0] = arg;
                t.ip = vm.protos[idx].code;
                vm.limit = memory.base + heap.cells.limit;
            } else {
                const base = sched.threadStart();
                var c = word(base, 0).*;
                // A multimethod runs its dispatch function.
                if (isObject(c) and word(c, 0).* & 0xff == L.Kind.multifn) c = word(c, 1).*;
                const pi = threadProto(vm, c);
                if (pi == no_proto) {
                    // Not std.debug.print: clozy and the stub give it no Io (ADR 0013).
                    var buf: [64]u8 = undefined;
                    const text = std.fmt.bufPrint(&buf, "thread {d}: not a function of no arguments\n", .{id}) catch "thread: not a function of no arguments\n";
                    @import("sys.zig").writeAll(2, text) catch {};
                    sched.done(nil);
                    t.started = false;
                    continue;
                }
                t.fp = firstFrame(base, c);
                if (pi == vm.fns[@intCast(word(c, 1).* & 0xffff_ffff)].rest_proto) t.fp[0] = nil;
                t.ip = vm.protos[pi].code;
            }
        }
        // Run the thread until it waits, ends, or does not catch a throw.
        while (true) {
            vm.suspended = false;
            var run: Run = .{ .vm = vm, .ip = t.ip, .fp = t.fp };
            var result: ?*const anyopaque = null;
            const saved_running = running;
            running = vm;
            ops.plain_hook = &plainOfInstance;
            strfns.compare_hook = &compareInstances;
            ops.equiv_hook = &equivInstances;
            ops.hash_hook = &hashInstanceValue;
            ops.print_hook = &printInstance;
            ops.to_string_hook = &toStringInstance;
            const outer = heap.native_hi == 0;
            if (outer) heap.native_hi = @intFromPtr(&run) + @sizeOf(Run);
            const threw = clozy_native_call(runInvoke, &run, &result) != 0;
            if (outer) heap.native_hi = 0;
            running = saved_running;
            if (threw) {
                if (unwind(vm, vm.cur_ip, vm.cur_fp)) |to| {
                    vm.builtin_end = 0;
                    t.ip = to.ip;
                    t.fp = to.fp;
                    continue;
                }
                // The main thread ends the program. Another thread dies alone.
                captureTrace(vm, vm.cur_ip, vm.cur_fp);
                if (id == 0) return .{ .thrown = thrown };
                printUncaught(thrown);
                sched.done(nil);
                t.started = false;
                break;
            }
            if (vm.suspended) {
                t.ip = vm.cur_ip;
                t.fp = vm.cur_fp;
                break;
            }
            sched.done(run.result);
            t.started = false;
            break;
        }
    }
    return .{ .value = sched.mainResult() };
}

/// The runtime error with this name, as a throw of the runtime makes it.
fn errorValue(comptime name: []const u8) Value {
    const S = struct {
        fn invoke(_: ?*anyopaque) callconv(.c) void {
            err.fatal(name);
        }
    };
    var result: ?*const anyopaque = null;
    _ = clozy_native_call(S.invoke, null, &result);
    return thrown;
}

/// How many calls of callCore are active. A method of a type that prints or
/// compares itself through the same method would use all of the native stack.
var core_depth: u32 = 0;
const max_core_depth = 200;

/// Call the core function with this name, with the runtime waiting for it, as
/// plainOfInstance does.
fn callCore(name: []const u8, args: []const Value) Value {
    const vm = running orelse err.fatal("Unsupported: a type with a protocol of the runtime is used while no program runs");
    const f = globalByName(vm, name) orelse err.fatal("Damaged");
    if (core_depth >= max_core_depth) err.fatal("Unsupported: the methods of a type call the runtime too deep");
    core_depth += 1;
    heap.native_scan += 1;
    const r = callSync(vm, f, args);
    heap.native_scan -= 1;
    core_depth -= 1;
    switch (r) {
        .value => |y| return y,
        .thrown => |t| err.throwValue(t),
        .waits => err.fatal("Unsupported: a method of a type waits in a runtime function"),
    }
}

fn printInstance(x: Value, readable: bool) Value {
    const r = callCore("clojure.core/%inst-print", &.{ x, if (readable) true_ else false_ });
    if (!isObject(r) or word(r, 0).* & 0xff != L.Kind.string) err.fatal("TypeMismatch");
    return r;
}

fn toStringInstance(x: Value) Value {
    const r = callCore("clojure.core/%inst-tostring", &.{x});
    if (!isObject(r) or word(r, 0).* & 0xff != L.Kind.string) err.fatal("TypeMismatch");
    return r;
}

fn equivInstances(a: Value, b: Value) bool {
    const r = callCore("clojure.core/%inst-equiv", &.{ a, b });
    return r != nil and r != false_;
}

fn hashInstanceValue(x: Value) u32 {
    const r = callCore("clojure.core/%inst-hash", &.{x});
    if (!val.isFixnum(r)) err.fatal("TypeMismatch");
    return @truncate(@as(u64, @bitCast(val.unfix(r))));
}

fn compareInstances(a: Value, b: Value) i64 {
    const y = callCore("clojure.core/%inst-compare", &.{ a, b });
    if (val.isFixnum(y)) return std.math.sign(val.unfix(y));
    if (val.isFloat(y)) {
        const t = val.floatOf(y);
        if (std.math.isNan(t)) err.fatal("TypeMismatch");
        return if (t < 0) -1 else if (t > 0) 1 else 0;
    }
    err.fatal("TypeMismatch");
}

/// The map or set with the items of an instance of a map type or a set type
/// (ADR 0023). The printer, = and hash of the runtime call it, because they
/// cannot call the methods of the type themselves. It runs the core function
/// %inst-plain. The collector can run in the call. It reads the native stack
/// then, for the objects that the runtime code that called holds in Zig
/// variables (`heap.native_scan`).
fn plainOfInstance(x: Value) Value {
    const vm = running orelse err.fatal("Unsupported: a map or set type is used while no program runs");
    const f = globalByName(vm, "clojure.core/%inst-plain") orelse err.fatal("Damaged");
    heap.native_scan += 1;
    const r = callSync(vm, f, &.{x});
    heap.native_scan -= 1;
    switch (r) {
        .value => |y| return y,
        .thrown => |t| err.throwValue(t),
        .waits => err.fatal("Unsupported: a map or set type waits in a runtime function"),
    }
}

/// Call the function f with args now, on the stack of the thread that runs,
/// above its frames (or at the start of the main stack when nothing runs).
/// The scheduler does not see it: the call cannot wait (it gives .waits).
/// The compiler calls macros so, also while a program runs (load-file).
/// Call the global function with this name, as callSync does.
pub fn callGlobal(vm: *Vm, name: []const u8, args: []const Value) Outcome {
    const f = globalByName(vm, name) orelse return .{ .thrown = errorValue("Damaged") };
    return callSync(vm, f, args);
}

pub fn callSync(vm: *Vm, f: Value, args: []const Value) Outcome {
    ops.plain_hook = &plainOfInstance;
    strfns.compare_hook = &compareInstances;
    ops.equiv_hook = &equivInstances;
    ops.hash_hook = &hashInstanceValue;
    ops.print_hook = &printInstance;
    ops.to_string_hook = &toStringInstance;
    const base: [*]Value = blk: {
        if (running) |r| {
            const p = protoOf(r, r.cur_ip) orelse break :blk r.cur_fp + 256;
            const regs = r.cur_fp + p.nregs;
            break :blk if (r.builtin_end > @intFromPtr(regs)) @as([*]Value, @ptrFromInt(r.builtin_end)) else regs;
        }
        // Nothing runs: the main stack, which the collector must scan.
        const main_base = sched.mainStack();
        sched.setLimit(0);
        break :blk @ptrFromInt(memory.base + main_base + 8);
    };
    if (heap.cells.limit != 0) vm.limit = memory.base + heap.cells.limit;
    if (vm.limit == 0) vm.limit = @intFromPtr(base) + (1 << 20);
    const fp = base + header;
    if (@intFromPtr(fp + args.len + 1) > vm.limit) return .{ .thrown = errorValue("StackOverflow") };
    (fp - 3)[0] = 0;
    (fp - 2)[0] = 0;
    (fp - 1)[0] = f;
    var c = f;
    if (isObject(c) and word(c, 0).* & 0xff == L.Kind.multifn) c = word(c, 1).*;
    if (!isObject(c) or word(c, 0).* & 0xff != L.Kind.function or word(c, 1).* & native_flag != 0) return .{ .thrown = errorValue("NotAFunction") };
    const info = &vm.fns[@intCast(word(c, 1).* & 0xffff_ffff)];
    (fp - 1)[0] = c;
    for (args, 0..) |x, i| fp[i] = x;
    var pi: u32 = if (args.len <= max_fixed) info.fixed[args.len] else no_proto;
    if (pi == no_proto) {
        if (info.rest_proto == no_proto or args.len < info.rest_min) return .{ .thrown = errorValue("ArityMismatch") };
        pi = info.rest_proto;
        fp[info.rest_min] = if (args.len > info.rest_min) seq.listOfSlice(fp[info.rest_min..args.len]) else nil;
    }
    if (@intFromPtr(fp + vm.protos[pi].nregs) > vm.limit) return .{ .thrown = errorValue("StackOverflow") };
    var ip: [*]const Ins = vm.protos[pi].code;
    var at = fp;
    const saved = .{ running, vm.cur_ip, vm.cur_fp, vm.suspended, vm.builtin_end };
    defer {
        running = saved[0];
        vm.cur_ip = saved[1];
        vm.cur_fp = saved[2];
        vm.suspended = saved[3];
        vm.builtin_end = saved[4];
    }
    while (true) {
        vm.suspended = false;
        var run: Run = .{ .vm = vm, .ip = ip, .fp = at };
        var result: ?*const anyopaque = null;
        running = vm;
        const outer = heap.native_hi == 0;
        if (outer) heap.native_hi = @intFromPtr(&run) + @sizeOf(Run);
        const threw = clozy_native_call(runInvoke, &run, &result) != 0;
        if (outer) heap.native_hi = 0;
        if (threw) {
            if (unwind(vm, vm.cur_ip, vm.cur_fp)) |to| {
                vm.builtin_end = 0;
                ip = to.ip;
                at = to.fp;
                continue;
            }
            return .{ .thrown = thrown };
        }
        if (vm.suspended) return .waits;
        return .{ .value = run.result };
    }
}
