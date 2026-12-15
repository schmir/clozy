//! Portable binary bytecode format for packed programs (`clozy build`).
//!
//! Stores compiled VM protos, functions, constants, globals, and optional
//! compiler metadata (`own`, `namespaces` for `--with-compiler` / `load-file`).
//! Instructions are stored using opcode indices into `vm.handlers` rather than
//! native handler addresses, so bytecode built on one platform runs on any
//! 64-bit target stub (`--target`).
//!
//! This file does not import the compiler (`vmgen.zig`, `reader.zig`,
//! `expand.zig`), so `clozy-rt` only ships the VM, runtime, and this loader.
const std = @import("std");
const Allocator = std.mem.Allocator;
const vm = @import("vm.zig");
const vmhost = @import("vmhost.zig");
const sys = @import("sys.zig");
const L = @import("rt/layout.zig");
const val = @import("rt/val.zig");
const seq = @import("rt/seq.zig");
const vec = @import("rt/vec.zig");
const hamt = @import("rt/hamt.zig");
const hset = @import("rt/hset.zig");
const heap = @import("rt/heap.zig");
const sched = @import("rt/sched.zig");

comptime {
    // The exports of the runtime that builtins.zig calls (rt_closure, ...).
    _ = @import("rt/runtime.zig");
}

pub const magic = "CLZYBC03";

const ValTag = enum(u8) {
    nil = 0,
    false_ = 1,
    true_ = 2,
    int = 3,
    float = 4,
    string = 5,
    keyword = 6,
    symbol = 7,
    empty_list = 8,
    list = 9,
    vector = 10,
    map = 11,
    set = 12,
    builtin_fn = 13,
    write_fn = 14,
    prelude_fn = 15,
    user_fn = 16,
};

pub const GlobalMeta = struct {
    name: []const u8,
    defs: u32,
    fn_idx: ?u32,
};

pub const EncodeInput = struct {
    main_proto: u32,
    protos: []const vm.Proto,
    fns: []const vm.FnInfo,
    consts: []const vm.Value,
    globals: []const GlobalMeta,
    own: []const []const u8 = &.{},
    namespaces: []const []const u8 = &.{},
    /// The places that `protos[i].lines` point to, and their file names (for a stack trace).
    locs: []const vm.Loc = &.{},
    files: []const []const u8 = &.{},
};

pub const EncodeError = error{ OutOfMemory, Unsupported };

const Encoder = struct {
    a: Allocator,
    out: std.ArrayList(u8) = .empty,

    fn u8_(e: *Encoder, x: u8) EncodeError!void {
        try e.out.append(e.a, x);
    }

    fn u16_(e: *Encoder, x: u16) EncodeError!void {
        var b: [2]u8 = undefined;
        std.mem.writeInt(u16, &b, x, .little);
        try e.out.appendSlice(e.a, &b);
    }

    fn u32_(e: *Encoder, x: u32) EncodeError!void {
        var b: [4]u8 = undefined;
        std.mem.writeInt(u32, &b, x, .little);
        try e.out.appendSlice(e.a, &b);
    }

    fn i32_(e: *Encoder, x: i32) EncodeError!void {
        var b: [4]u8 = undefined;
        std.mem.writeInt(i32, &b, x, .little);
        try e.out.appendSlice(e.a, &b);
    }

    fn i64_(e: *Encoder, x: i64) EncodeError!void {
        var b: [8]u8 = undefined;
        std.mem.writeInt(i64, &b, x, .little);
        try e.out.appendSlice(e.a, &b);
    }

    fn u64_(e: *Encoder, x: u64) EncodeError!void {
        var b: [8]u8 = undefined;
        std.mem.writeInt(u64, &b, x, .little);
        try e.out.appendSlice(e.a, &b);
    }

    fn bytes(e: *Encoder, s: []const u8) EncodeError!void {
        try e.u32_(@intCast(s.len));
        try e.out.appendSlice(e.a, s);
    }

    fn encodeValue(e: *Encoder, x: vm.Value) EncodeError!void {
        if (x == L.nil) return e.u8_(@backingInt(ValTag.nil));
        if (x == L.false_) return e.u8_(@backingInt(ValTag.false_));
        if (x == L.true_) return e.u8_(@backingInt(ValTag.true_));
        if (val.isFixnum(x)) {
            try e.u8_(@backingInt(ValTag.int));
            return e.i64_(val.unfix(x));
        }
        if (!val.isObject(x)) return error.Unsupported;
        switch (val.kindOf(x)) {
            L.Kind.float => {
                try e.u8_(@backingInt(ValTag.float));
                return e.u64_(val.get(x, 0));
            },
            L.Kind.string => {
                try e.u8_(@backingInt(ValTag.string));
                return e.bytes(val.stringBytes(x));
            },
            L.Kind.keyword => {
                try e.u8_(@backingInt(ValTag.keyword));
                return e.bytes(val.keywordBytes(x));
            },
            L.Kind.symbol => {
                try e.u8_(@backingInt(ValTag.symbol));
                return e.bytes(val.keywordBytes(x));
            },
            L.Kind.empty_list => return e.u8_(@backingInt(ValTag.empty_list)),
            L.Kind.cons => {
                try e.u8_(@backingInt(ValTag.list));
                var n: u32 = 0;
                var cur = x;
                while (cur != L.nil and val.kindOf(cur) == L.Kind.cons) : (cur = val.get(cur, 1)) n += 1;
                try e.u32_(n);
                cur = x;
                while (cur != L.nil and val.kindOf(cur) == L.Kind.cons) : (cur = val.get(cur, 1)) {
                    try e.encodeValue(val.get(cur, 0));
                }
            },
            L.Kind.vector => {
                try e.u8_(@backingInt(ValTag.vector));
                const n = vec.count(x);
                try e.u32_(@intCast(n));
                for (0..n) |i| try e.encodeValue(vec.nth(x, i).?);
            },
            L.Kind.map => {
                try e.u8_(@backingInt(ValTag.map));
                try e.u32_(@intCast(hamt.count(x)));
                const Ctx = struct {
                    enc: *Encoder,
                    err: ?EncodeError = null,
                    fn visit(self: *@This(), k: vm.Value, v: vm.Value) void {
                        if (self.err != null) return;
                        self.enc.encodeValue(k) catch |err| {
                            self.err = err;
                            return;
                        };
                        self.enc.encodeValue(v) catch |err| {
                            self.err = err;
                        };
                    }
                };
                var ctx: Ctx = .{ .enc = e };
                hamt.forEach(x, &ctx, Ctx.visit);
                if (ctx.err) |err| return err;
            },
            L.Kind.set => {
                try e.u8_(@backingInt(ValTag.set));
                try e.u32_(@intCast(hset.count(x)));
                const Ctx = struct {
                    enc: *Encoder,
                    err: ?EncodeError = null,
                    fn visit(self: *@This(), item: vm.Value) void {
                        if (self.err != null) return;
                        self.enc.encodeValue(item) catch |err| {
                            self.err = err;
                        };
                    }
                };
                var ctx: Ctx = .{ .enc = e };
                hset.forEach(x, &ctx, Ctx.visit);
                if (ctx.err) |err| return err;
            },
            L.Kind.function => {
                const w = vm.word(x, 1).*;
                if (w & vm.native_flag != 0) {
                    if (w & vm.write_flag != 0) {
                        try e.u8_(@backingInt(ValTag.write_fn));
                        return e.u8_(@intCast(w & 0xff));
                    }
                    if (w & vm.prelude_flag != 0) {
                        try e.u8_(@backingInt(ValTag.prelude_fn));
                        return e.u8_(@intCast(w & 0xff));
                    }
                    try e.u8_(@backingInt(ValTag.builtin_fn));
                    return e.u32_(@intCast(w & 0xffff_ffff));
                }
                try e.u8_(@backingInt(ValTag.user_fn));
                return e.u32_(@intCast(w & 0xffff_ffff));
            },
            else => return error.Unsupported,
        }
    }
};

/// Serialize a compiled program to portable bytecode.
pub fn encode(a: Allocator, input: EncodeInput) EncodeError![]u8 {
    var total_ins: u32 = 0;
    var total_trys: u32 = 0;
    for (input.protos) |p| {
        total_ins += p.len;
        total_trys += @intCast(p.trys.len);
    }
    var total_caps: u32 = 0;
    for (input.fns) |f| total_caps += @intCast(f.captures.len);

    var e: Encoder = .{ .a = a };
    try e.out.appendSlice(a, magic);
    try e.u32_(input.main_proto);
    try e.u32_(@intCast(input.protos.len));
    try e.u32_(total_ins);
    try e.u32_(total_trys);
    try e.u32_(@intCast(input.fns.len));
    try e.u32_(total_caps);
    try e.u32_(@intCast(input.consts.len));
    try e.u32_(@intCast(input.globals.len));
    try e.u32_(@intCast(input.own.len));
    try e.u32_(@intCast(input.namespaces.len));

    for (input.protos) |p| {
        try e.u32_(p.len);
        try e.u32_(p.nregs);
        try e.u32_(p.arity);
        try e.u32_(@intCast(p.trys.len));
        for (p.code[0..p.len]) |ins| {
            const op = vm.handlerOp(ins.h) orelse return error.Unsupported;
            try e.u8_(op);
            try e.u16_(ins.a);
            try e.u16_(ins.b);
            try e.i32_(ins.x);
        }
        for (p.trys) |t| {
            try e.u32_(t.start);
            try e.u32_(t.end);
            try e.u32_(t.target);
            try e.u16_(t.reg);
        }
    }

    for (input.fns) |f| {
        try e.u32_(f.rest_proto);
        try e.u32_(f.rest_min);
        try e.u64_(f.meta);
        var fixed_count: u8 = 0;
        for (f.fixed) |p| if (p != vm.no_proto) {
            fixed_count += 1;
        };
        try e.u8_(fixed_count);
        for (f.fixed, 0..) |p, arity| if (p != vm.no_proto) {
            try e.u8_(@intCast(arity));
            try e.u32_(p);
        };
        try e.u16_(@intCast(f.captures.len));
        for (f.captures) |c| {
            try e.u8_(@backingInt(c.kind));
            try e.u16_(c.idx);
        }
    }

    // Encode constants into a separate buffer preceded by a [n_consts]u32
    // offset table so the VM can materialize each constant lazily on first op_loadk.
    var const_enc: Encoder = .{ .a = a };
    const const_offsets = try a.alloc(u32, input.consts.len);
    for (input.consts, 0..) |c, i| {
        const_offsets[i] = @intCast(const_enc.out.items.len);
        try const_enc.encodeValue(c);
    }
    try e.u32_(@intCast(const_enc.out.items.len));
    for (const_offsets) |off| try e.u32_(off);
    try e.out.appendSlice(a, const_enc.out.items);

    // The debug information: the file names, the places, and for each proto its
    // name and its table of lines. It comes before the globals, which are the
    // last part, so that the metadata of the compiler can be read from there.
    try e.u32_(@intCast(input.files.len));
    for (input.files) |name| try e.bytes(name);
    try e.u32_(@intCast(input.locs.len));
    for (input.locs) |l| {
        try e.u32_(l.file);
        try e.u32_(l.line);
        try e.u32_(l.col);
    }
    var total_lines: u32 = 0;
    for (input.protos) |p| total_lines += @intCast(p.lines.len);
    try e.u32_(total_lines);
    for (input.protos) |p| {
        try e.bytes(p.name);
        try e.u32_(@intCast(p.lines.len));
        for (p.lines) |l| {
            try e.u32_(l.pc);
            try e.u32_(l.loc);
        }
    }

    for (input.globals) |g| {
        try e.bytes(g.name);
        try e.u32_(g.defs);
        try e.u32_(g.fn_idx orelse vm.no_proto);
    }

    for (input.own) |name| try e.bytes(name);
    for (input.namespaces) |ns| try e.bytes(ns);

    return e.out.items;
}

pub const DecodeError = error{ Damaged, OutOfMemory };

/// Unparsed compiler metadata tail of a bytecode blob, decoded lazily on the
/// first `load-file` call in a `--with-compiler` program.
pub const PendingMeta = struct {
    bytes: []const u8,
    globals_offset: usize,
    n_globals: u32,
    n_fns: u32,
    n_own: u32,
    n_namespaces: u32,
};

pub const CompilerMeta = struct {
    global_meta: []GlobalMeta,
    own: [][]const u8,
    namespaces: [][]const u8,
};

/// Offset table into the encoded constants section, allowing each constant to
/// be materialized on demand by `vm.op_loadk` without decoding unused constants.
pub const LazyConsts = struct {
    offsets_bytes: []const u8 = &.{},
    const_bytes: []const u8 = &.{},
    n_consts: u32 = 0,

    pub fn load(ctx: ?*anyopaque, v: *vm.Vm, idx: usize) vm.Value {
        const self: *const LazyConsts = @ptrCast(@alignCast(ctx.?));
        return self.decodeAt(v.fns, idx) catch @import("rt/err.zig").fatal("Damaged");
    }

    pub fn decodeAt(self: *const LazyConsts, fns: []const vm.FnInfo, idx: usize) DecodeError!vm.Value {
        if (idx >= self.n_consts) return error.Damaged;
        const start: usize = std.mem.readInt(u32, self.offsets_bytes[idx * 4 ..][0..4], .little);
        const end: usize = if (idx + 1 < self.n_consts)
            std.mem.readInt(u32, self.offsets_bytes[(idx + 1) * 4 ..][0..4], .little)
        else
            self.const_bytes.len;
        var d: Decoder = .{
            .a = std.heap.c_allocator,
            .bytes = self.const_bytes[start..end],
            .fns = fns,
        };
        const out = try d.decodeValue();
        if (d.at != d.bytes.len) return error.Damaged;
        return out;
    }
};

pub const Decoded = struct {
    main_proto: u32,
    protos: []vm.Proto,
    fns: []vm.FnInfo,
    n_consts: u32,
    lazy_consts: LazyConsts,
    n_globals: u32,
    global_fns: []u32,
    global_names: [][]const u8,
    global_meta: []GlobalMeta,
    own: [][]const u8,
    namespaces: [][]const u8,
    pending_meta: PendingMeta,
    locs: []vm.Loc,
    files: [][]const u8,
};

fn toEnum(comptime E: type, x: u8) DecodeError!E {
    if (x >= @typeInfo(E).@"enum".field_names.len) return error.Damaged;
    return @fromBackingInt(@intCast(x));
}

const Decoder = struct {
    a: Allocator,
    bytes: []const u8,
    at: usize = 0,
    fns: []const vm.FnInfo = &.{},

    fn take(d: *Decoder, n: usize) DecodeError![]const u8 {
        if (n > d.bytes.len - d.at) return error.Damaged;
        const out = d.bytes[d.at..][0..n];
        d.at += n;
        return out;
    }

    fn u8_(d: *Decoder) DecodeError!u8 {
        return (try d.take(1))[0];
    }

    fn u16_(d: *Decoder) DecodeError!u16 {
        const s = try d.take(2);
        return std.mem.readInt(u16, s[0..2], .little);
    }

    fn u32_(d: *Decoder) DecodeError!u32 {
        const s = try d.take(4);
        return std.mem.readInt(u32, s[0..4], .little);
    }

    fn i32_(d: *Decoder) DecodeError!i32 {
        const s = try d.take(4);
        return std.mem.readInt(i32, s[0..4], .little);
    }

    fn i64_(d: *Decoder) DecodeError!i64 {
        const s = try d.take(8);
        return std.mem.readInt(i64, s[0..8], .little);
    }

    fn u64_(d: *Decoder) DecodeError!u64 {
        const s = try d.take(8);
        return std.mem.readInt(u64, s[0..8], .little);
    }

    fn slice(d: *Decoder) DecodeError![]const u8 {
        const n = try d.u32_();
        return d.take(n);
    }

    /// Read past one encoded value and fail with Damaged where decodeValue
    /// would. It allocates nothing.
    fn checkValue(d: *Decoder) DecodeError!void {
        switch (try toEnum(ValTag, try d.u8_())) {
            .nil, .false_, .true_, .empty_list => {},
            .int, .float => _ = try d.take(8),
            .string, .keyword, .symbol => _ = try d.slice(),
            .list, .vector, .set => for (0..try d.u32_()) |_| try d.checkValue(),
            .map => for (0..try d.u32_()) |_| {
                try d.checkValue();
                try d.checkValue();
            },
            .builtin_fn => _ = try d.u32_(),
            .write_fn => _ = try d.u8_(),
            .prelude_fn => _ = try toEnum(vm.Prelude, try d.u8_()),
            .user_fn => if (try d.u32_() >= d.fns.len) return error.Damaged,
        }
    }

    fn decodeValue(d: *Decoder) DecodeError!vm.Value {
        const tag = try toEnum(ValTag, try d.u8_());
        return switch (tag) {
            .nil => L.nil,
            .false_ => L.false_,
            .true_ => L.true_,
            .int => val.fix(try d.i64_()),
            .float => val.newFloat(@bitCast(try d.u64_())),
            .string => val.newString(try d.slice()),
            .keyword => val.keyword(try d.slice()),
            .symbol => val.symbol(try d.slice()),
            .empty_list => seq.emptyList(),
            .list => blk: {
                const n = try d.u32_();
                var stack_buf: [64]vm.Value = undefined;
                const items = if (n <= stack_buf.len) stack_buf[0..n] else try d.a.alloc(vm.Value, n);
                defer if (n > stack_buf.len) d.a.free(items);
                for (items) |*slot| slot.* = try d.decodeValue();
                break :blk seq.listOfSlice(items);
            },
            .vector => blk: {
                const n = try d.u32_();
                var b = vec.Buf.init(n);
                for (0..n) |_| b.push(try d.decodeValue());
                break :blk b.finish();
            },
            .map => blk: {
                const n = try d.u32_();
                var m = hamt.empty();
                for (0..n) |_| {
                    const k = try d.decodeValue();
                    const v = try d.decodeValue();
                    m = hamt.assoc(m, k, v);
                }
                break :blk m;
            },
            .set => blk: {
                const n = try d.u32_();
                var s = hset.empty();
                for (0..n) |_| s = hset.add(s, try d.decodeValue());
                break :blk s;
            },
            .builtin_fn => vm.newBuiltinFunction(try d.u32_()),
            .write_fn => vm.newWriteFunction(try d.u8_()),
            .prelude_fn => vm.newPreludeFunction(try toEnum(vm.Prelude, try d.u8_())),
            .user_fn => blk: {
                const idx = try d.u32_();
                if (idx >= d.fns.len) return error.Damaged;
                break :blk vm.newFunction(&.{ .protos = &.{}, .fns = d.fns, .limit = 0 }, idx);
            },
        };
    }
};

/// Deserialize portable bytecode into VM tables and runtime heap values.
/// `a` holds the decoded instruction, proto, function, and metadata slices;
/// runtime values are allocated on the runtime heap (`vmhost.reserve` must have
/// run first).
pub fn decode(a: Allocator, data: []const u8) DecodeError!Decoded {
    return decodeMode(a, data, true);
}

/// Deserialize portable bytecode into VM tables, for a program that only
/// runs. The metadata of the compiler (`global_meta`, `own`, `namespaces`)
/// stays empty, and `global_names` are slices of `data`, so `data` must live
/// as long as the result. Before `load-file` compiles, call `decodeMeta` with
/// `Decoded.pending_meta`.
pub fn decodeFast(a: Allocator, data: []const u8) DecodeError!Decoded {
    return decodeMode(a, data, false);
}

/// Decode the compiler-only metadata tail deferred by `decodeFast`.
pub fn decodeMeta(a: Allocator, meta: PendingMeta) DecodeError!CompilerMeta {
    var d: Decoder = .{ .a = a, .bytes = meta.bytes, .at = meta.globals_offset };
    const global_meta = try a.alloc(GlobalMeta, meta.n_globals);
    for (0..meta.n_globals) |i| {
        const raw_name = try d.slice();
        const defs = try d.u32_();
        const fn_idx_raw = try d.u32_();
        const fn_idx: ?u32 = if (fn_idx_raw == vm.no_proto) null else blk: {
            if (fn_idx_raw >= meta.n_fns) return error.Damaged;
            break :blk fn_idx_raw;
        };
        global_meta[i] = .{ .name = try a.dupe(u8, raw_name), .defs = defs, .fn_idx = fn_idx };
    }
    const own = try a.alloc([]const u8, meta.n_own);
    for (0..meta.n_own) |i| own[i] = try a.dupe(u8, try d.slice());
    const namespaces = try a.alloc([]const u8, meta.n_namespaces);
    for (0..meta.n_namespaces) |i| namespaces[i] = try a.dupe(u8, try d.slice());
    if (d.at != d.bytes.len) return error.Damaged;
    return .{ .global_meta = global_meta, .own = own, .namespaces = namespaces };
}

fn decodeMode(a: Allocator, data: []const u8, comptime with_meta: bool) DecodeError!Decoded {
    var d: Decoder = .{ .a = a, .bytes = data };
    const hdr = try d.take(magic.len);
    if (!std.mem.eql(u8, hdr, magic)) return error.Damaged;

    const main_proto = try d.u32_();
    const n_protos = try d.u32_();
    const total_ins = try d.u32_();
    const total_trys = try d.u32_();
    const n_fns = try d.u32_();
    const total_caps = try d.u32_();
    const n_consts = try d.u32_();
    const n_globals = try d.u32_();
    const n_own = try d.u32_();
    const n_namespaces = try d.u32_();

    if (main_proto >= n_protos) return error.Damaged;

    const protos = try a.alloc(vm.Proto, n_protos);
    const ins_buf = try a.alloc(vm.Ins, total_ins);
    const trys_buf = try a.alloc(vm.TryEntry, total_trys);
    var ins_at: usize = 0;
    var trys_at: usize = 0;

    for (protos) |*p| {
        const ph = try d.take(16);
        const len = std.mem.readInt(u32, ph[0..4], .little);
        const nregs = std.mem.readInt(u32, ph[4..8], .little);
        const arity = std.mem.readInt(u32, ph[8..12], .little);
        const trys_len = std.mem.readInt(u32, ph[12..16], .little);
        if (len > total_ins - ins_at or trys_len > total_trys - trys_at) return error.Damaged;
        const code = ins_buf[ins_at..][0..len];
        ins_at += len;
        const ins_bytes = try d.take(@as(usize, len) * 9);
        var at_ins: usize = 0;
        for (code) |*ins| {
            const op = ins_bytes[at_ins];
            if (op >= vm.handlers.len) return error.Damaged;
            ins.* = .{
                .h = vm.handlers[op],
                .a = std.mem.readInt(u16, ins_bytes[at_ins + 1 ..][0..2], .little),
                .b = std.mem.readInt(u16, ins_bytes[at_ins + 3 ..][0..2], .little),
                .x = std.mem.readInt(i32, ins_bytes[at_ins + 5 ..][0..4], .little),
            };
            at_ins += 9;
        }
        const trys = trys_buf[trys_at..][0..trys_len];
        trys_at += trys_len;
        const try_bytes = try d.take(@as(usize, trys_len) * 14);
        var at_try: usize = 0;
        for (trys) |*t| {
            t.* = .{
                .start = std.mem.readInt(u32, try_bytes[at_try..][0..4], .little),
                .end = std.mem.readInt(u32, try_bytes[at_try + 4 ..][0..4], .little),
                .target = std.mem.readInt(u32, try_bytes[at_try + 8 ..][0..4], .little),
                .reg = std.mem.readInt(u16, try_bytes[at_try + 12 ..][0..2], .little),
            };
            at_try += 14;
        }
        p.* = .{
            .code = code.ptr,
            .len = len,
            .nregs = nregs,
            .arity = arity,
            .trys = trys,
        };
    }
    if (ins_at != total_ins or trys_at != total_trys) return error.Damaged;

    const fns = try a.alloc(vm.FnInfo, n_fns);
    const caps_buf = try a.alloc(vm.Capture, total_caps);
    var caps_at: usize = 0;

    for (fns) |*f| {
        f.* = .{};
        const fh = try d.take(17);
        f.rest_proto = std.mem.readInt(u32, fh[0..4], .little);
        f.rest_min = std.mem.readInt(u32, fh[4..8], .little);
        f.meta = std.mem.readInt(u64, fh[8..16], .little);
        const fixed_count = fh[16];
        const fixed_bytes = try d.take(@as(usize, fixed_count) * 5);
        var at_fixed: usize = 0;
        for (0..fixed_count) |_| {
            const arity = fixed_bytes[at_fixed];
            const proto = std.mem.readInt(u32, fixed_bytes[at_fixed + 1 ..][0..4], .little);
            if (arity > vm.max_fixed or proto >= n_protos) return error.Damaged;
            f.fixed[arity] = proto;
            at_fixed += 5;
        }
        if (f.rest_proto != vm.no_proto and f.rest_proto >= n_protos) return error.Damaged;
        const cap_count = try d.u16_();
        if (cap_count > total_caps - caps_at) return error.Damaged;
        const caps = caps_buf[caps_at..][0..cap_count];
        caps_at += cap_count;
        const cap_bytes = try d.take(@as(usize, cap_count) * 3);
        var at_cap: usize = 0;
        for (caps) |*c| {
            const kind = try toEnum(@TypeOf(c.kind), cap_bytes[at_cap]);
            c.* = .{ .kind = kind, .idx = std.mem.readInt(u16, cap_bytes[at_cap + 1 ..][0..2], .little) };
            at_cap += 3;
        }
        f.captures = caps;
    }
    if (caps_at != total_caps) return error.Damaged;
    d.fns = fns;

    const const_bytes_len = try d.u32_();
    const const_offsets_bytes = try d.take(@as(usize, n_consts) * 4);
    const const_bytes = try d.take(const_bytes_len);
    // Check each constant now, without making it, so that damage stops the
    // program at the start and not when it first uses the constant.
    var cd: Decoder = .{ .a = a, .bytes = const_bytes, .fns = fns };
    for (0..n_consts) |i| {
        const off = std.mem.readInt(u32, const_offsets_bytes[i * 4 ..][0..4], .little);
        if (off != cd.at) return error.Damaged;
        try cd.checkValue();
    }
    if (cd.at != const_bytes.len) return error.Damaged;

    // The debug information. The names are slices of `data`, or copies when the
    // metadata is kept (then `data` need not live as long as the result).
    const n_files = try d.u32_();
    if (n_files > d.bytes.len - d.at) return error.Damaged;
    const files = try a.alloc([]const u8, n_files);
    for (files) |*name| {
        const raw = try d.slice();
        name.* = if (with_meta) try a.dupe(u8, raw) else raw;
    }
    const n_locs = try d.u32_();
    const loc_bytes = try d.take(@as(usize, n_locs) * 12);
    const locs = try a.alloc(vm.Loc, n_locs);
    for (locs, 0..) |*l, i| {
        l.* = .{
            .file = std.mem.readInt(u32, loc_bytes[i * 12 ..][0..4], .little),
            .line = std.mem.readInt(u32, loc_bytes[i * 12 + 4 ..][0..4], .little),
            .col = std.mem.readInt(u32, loc_bytes[i * 12 + 8 ..][0..4], .little),
        };
        if (l.file >= n_files) return error.Damaged;
    }
    const total_lines = try d.u32_();
    if (total_lines > (d.bytes.len - d.at) / 8) return error.Damaged;
    const lines_buf = try a.alloc(vm.LineEntry, total_lines);
    var lines_at: usize = 0;
    for (protos) |*p| {
        const raw_name = try d.slice();
        p.name = if (with_meta) try a.dupe(u8, raw_name) else raw_name;
        const n = try d.u32_();
        if (n > total_lines - lines_at) return error.Damaged;
        const line_bytes = try d.take(@as(usize, n) * 8);
        const lines = lines_buf[lines_at..][0..n];
        lines_at += n;
        for (lines, 0..) |*l, i| {
            l.* = .{
                .pc = std.mem.readInt(u32, line_bytes[i * 8 ..][0..4], .little),
                .loc = std.mem.readInt(u32, line_bytes[i * 8 + 4 ..][0..4], .little),
            };
            if (l.loc != vm.no_loc and l.loc >= n_locs) return error.Damaged;
        }
        p.lines = lines;
    }
    if (lines_at != total_lines) return error.Damaged;

    const globals_offset = d.at;
    const global_fns = try a.alloc(u32, n_globals);
    const global_names = try a.alloc([]const u8, n_globals);
    const global_meta = if (with_meta) try a.alloc(GlobalMeta, n_globals) else &.{};
    for (0..n_globals) |i| {
        const raw_name = try d.slice();
        const defs = try d.u32_();
        const fn_idx_raw = try d.u32_();
        const fn_idx: ?u32 = if (fn_idx_raw == vm.no_proto) null else blk: {
            if (fn_idx_raw >= n_fns) return error.Damaged;
            break :blk fn_idx_raw;
        };
        const name = if (with_meta) try a.dupe(u8, raw_name) else raw_name;
        global_names[i] = name;
        global_fns[i] = fn_idx_raw;
        if (with_meta) {
            global_meta[i] = .{ .name = name, .defs = defs, .fn_idx = fn_idx };
        }
    }

    const own = if (with_meta) try a.alloc([]const u8, n_own) else &.{};
    for (0..n_own) |i| {
        const s = try d.slice();
        if (with_meta) own[i] = try a.dupe(u8, s);
    }
    const namespaces = if (with_meta) try a.alloc([]const u8, n_namespaces) else &.{};
    for (0..n_namespaces) |i| {
        const s = try d.slice();
        if (with_meta) namespaces[i] = try a.dupe(u8, s);
    }

    if (d.at != d.bytes.len) return error.Damaged;
    return .{
        .main_proto = main_proto,
        .protos = protos,
        .fns = fns,
        .n_consts = n_consts,
        .lazy_consts = .{
            .offsets_bytes = const_offsets_bytes,
            .const_bytes = const_bytes,
            .n_consts = n_consts,
        },
        .n_globals = n_globals,
        .global_fns = global_fns,
        .global_names = global_names,
        .global_meta = global_meta,
        .own = own,
        .namespaces = namespaces,
        .locs = locs,
        .files = files,
        .pending_meta = .{
            .bytes = data,
            .globals_offset = globals_offset,
            .n_globals = n_globals,
            .n_fns = n_fns,
            .n_own = n_own,
            .n_namespaces = n_namespaces,
        },
    };
}

pub fn fail(msg: []const u8) u8 {
    sys.writeAll(2, msg) catch {};
    return 1;
}

/// The same strings, as plain slices.
pub fn plainArgs(arena: Allocator, argv: []const [:0]const u8) ![]const []const u8 {
    const out = try arena.alloc([]const u8, argv.len);
    for (argv, out) |x, *o| o.* = x;
    return out;
}

/// Run a packed program from compiled bytecode (used by `clozy-rt`).
/// Registers the decoded constant and global tables as heap roots directly
/// without allocating fixed-size compiler tables or importing `vmgen.zig`.
pub fn run(gpa: Allocator, data: []const u8, options: vmhost.Options) !u8 {
    try vmhost.init(options);
    // The process exits immediately after `run` returns, so skip arena teardown.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    const a = arena_state.allocator();
    const loaded = decodeMode(a, data, false) catch |err| switch (err) {
        error.Damaged => return fail("the program is damaged.\n"),
        error.OutOfMemory => return error.OutOfMemory,
    };
    const consts = try a.alloc(vm.Value, loaded.n_consts);
    @memset(consts, 0);
    const globals = try a.alloc(vm.Value, loaded.n_globals);
    @memset(globals, 0);
    if (consts.len > 0) heap.addVarRoot(consts);
    if (globals.len > 0) heap.addVarRoot(globals);
    _ = sched.mainStack();
    var lazy_consts = loaded.lazy_consts;
    var v: vm.Vm = .{
        .protos = loaded.protos,
        .fns = loaded.fns,
        .globals = globals,
        .global_fns = loaded.global_fns,
        .global_names = loaded.global_names,
        .locs = loaded.locs,
        .files = loaded.files,
        .limit = 0,
        .consts = consts,
        .const_loader = LazyConsts.load,
        .const_ctx = &lazy_consts,
    };
    return switch (vm.runMain(&v, loaded.main_proto, vm.nil)) {
        .value => 0,
        .thrown => |x| blk: {
            vm.printUncaught(x);
            break :blk 1;
        },
        .waits => 1,
    };
}
