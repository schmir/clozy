//! The functions that every program has. A builtin is called with `fp`, the
//! address of its frame: word 0 is the function, the arguments follow. A
//! builtin never calls back into program code and never collects, so it can
//! keep objects in local variables while it allocates.
const std = @import("std");
const L = @import("layout.zig");
const heap = @import("heap.zig");
const err = @import("err.zig");
const sched = @import("sched.zig");
const hostcall = @import("hostcall.zig");
const strfns = @import("strfns.zig");
const names = @import("names.zig");
const hostops = @import("hostops.zig");
const v = @import("val.zig");
const vec = @import("vec.zig");
const hamt = @import("hamt.zig");
const hset = @import("hset.zig");
const regex = @import("regex.zig");
const json = @import("json.zig");
const reader = @import("reader.zig");
const utf8 = @import("utf8.zig");
const seq = @import("seq.zig");
const ops = @import("ops.zig");
const memory = @import("memory.zig");
const Value = v.Value;
const nil = v.nil;
const fatal = err.fatal;

fn argc() u32 {
    return heap.cells.argc;
}

fn arg(fp: u32, i: u32) Value {
    return v.word(fp + 8 + 8 * i).*;
}

fn argSlice(fp: u32) []const Value {
    const n = argc();
    if (n == 0) return &.{};
    const ptr: [*]const Value = @ptrCast(v.word(fp + 8));
    return ptr[0..n];
}

fn need(n: u32) void {
    if (argc() != n) fatal("ArityMismatch");
}

fn needRange(lo: u32, hi: u32) void {
    if (argc() < lo or argc() > hi) fatal("ArityMismatch");
}

fn needAtLeast(n: u32) void {
    if (argc() < n) fatal("ArityMismatch");
}

// Numbers

fn number(x: Value) i64 {
    if (!v.isFixnum(x)) fatal("TypeMismatch");
    return v.unfix(x);
}

fn checked(n: i64) Value {
    if (n > L.fix_max or n < L.fix_min) fatal("Overflow");
    return v.fix(n);
}

/// A number as an f64. An integer or a float; anything else is an error.
fn asFloat(x: Value) f64 {
    if (v.isFixnum(x)) return @floatFromInt(v.unfix(x));
    if (v.isFloat(x)) return v.floatOf(x);
    fatal("TypeMismatch");
}

/// Whether the operation is done on floats: one of the two is a float.
inline fn useFloat(a: Value, b: Value) bool {
    return !(v.isFixnum(a) and v.isFixnum(b));
}

pub fn add(a: Value, b: Value) Value {
    if (useFloat(a, b)) return v.newFloat(asFloat(a) + asFloat(b));
    const r = @addWithOverflow(number(a), number(b));
    if (r[1] != 0) fatal("Overflow");
    return checked(r[0]);
}

pub fn sub(a: Value, b: Value) Value {
    if (useFloat(a, b)) return v.newFloat(asFloat(a) - asFloat(b));
    const r = @subWithOverflow(number(a), number(b));
    if (r[1] != 0) fatal("Overflow");
    return checked(r[0]);
}

/// Two numbers that fit in 32 bits have a product that fits in an i64, so a
/// plain multiply is enough for them, without an overflow check.
pub fn mul(a: Value, b: Value) Value {
    if (useFloat(a, b)) return v.newFloat(asFloat(a) * asFloat(b));
    const x = number(a);
    const y = number(b);
    if (x == @as(i32, @truncate(x)) and y == @as(i32, @truncate(y))) return checked(x * y);
    const r = @mulWithOverflow(x, y);
    if (r[1] != 0) fatal("Overflow");
    return checked(r[0]);
}

/// Division: two integers that divide evenly give an integer, anything else
/// gives a float. clozy has no ratios.
fn divide(a: Value, b: Value) Value {
    if (!useFloat(a, b)) {
        const d = divisor(b);
        const n = number(a);
        if (@rem(n, d) == 0) return checked(@divTrunc(n, d));
    }
    return v.newFloat(asFloat(a) / asFloat(b));
}

pub fn lt(a: Value, b: Value) Value {
    if (useFloat(a, b)) return v.boolean(asFloat(a) < asFloat(b));
    return v.boolean(number(a) < number(b));
}
pub fn gt(a: Value, b: Value) Value {
    if (useFloat(a, b)) return v.boolean(asFloat(a) > asFloat(b));
    return v.boolean(number(a) > number(b));
}
pub fn le(a: Value, b: Value) Value {
    if (useFloat(a, b)) return v.boolean(asFloat(a) <= asFloat(b));
    return v.boolean(number(a) <= number(b));
}
pub fn ge(a: Value, b: Value) Value {
    if (useFloat(a, b)) return v.boolean(asFloat(a) >= asFloat(b));
    return v.boolean(number(a) >= number(b));
}
pub fn eq(a: Value, b: Value) Value {
    return v.boolean(ops.equal(a, b));
}
/// `==`: equal as numbers, so 1 and 1.0 are.
fn numEq(a: Value, b: Value) Value {
    if (useFloat(a, b)) return v.boolean(asFloat(a) == asFloat(b));
    return v.boolean(number(a) == number(b));
}

fn bAdd(fp: u32) callconv(.c) Value {
    var acc = v.fix(0);
    for (0..argc()) |i| acc = add(acc, arg(fp, @intCast(i)));
    return acc;
}

fn bMul(fp: u32) callconv(.c) Value {
    var acc = v.fix(1);
    for (0..argc()) |i| acc = mul(acc, arg(fp, @intCast(i)));
    return acc;
}

fn bSub(fp: u32) callconv(.c) Value {
    needAtLeast(1);
    if (argc() == 1) return sub(v.fix(0), arg(fp, 0));
    var acc = arg(fp, 0);
    for (1..argc()) |i| acc = sub(acc, arg(fp, @intCast(i)));
    return acc;
}

fn chainFn(comptime cmp: fn (Value, Value) Value) BuiltinFn {
    return &struct {
        fn f(fp: u32) callconv(.c) Value {
            needAtLeast(1);
            const args = argSlice(fp);
            for (0..args.len - 1) |i| {
                if (cmp(args[i], args[i + 1]) != v.true_) return v.false_;
            }
            return v.true_;
        }
    }.f;
}

fn bNot(fp: u32) callconv(.c) Value {
    need(1);
    return v.boolean(!v.truthy(arg(fp, 0)));
}

fn divisor(x: Value) i64 {
    const n = number(x);
    if (n == 0) fatal("DivideByZero");
    return n;
}

fn floatDivisor(x: Value) f64 {
    const d = asFloat(x);
    if (d == 0) fatal("DivideByZero");
    return d;
}

pub fn quot(a: Value, b: Value) Value {
    if (useFloat(a, b)) return v.newFloat(@trunc(asFloat(a) / floatDivisor(b)));
    return checked(@divTrunc(number(a), divisor(b)));
}

pub fn rem(a: Value, b: Value) Value {
    if (useFloat(a, b)) return v.newFloat(@rem(asFloat(a), floatDivisor(b)));
    return checked(@rem(number(a), divisor(b)));
}

fn bQuot(fp: u32) callconv(.c) Value {
    need(2);
    return quot(arg(fp, 0), arg(fp, 1));
}

fn bRem(fp: u32) callconv(.c) Value {
    need(2);
    return rem(arg(fp, 0), arg(fp, 1));
}

/// (/ x), (/ x y & more): see `divide`.
fn bDiv(fp: u32) callconv(.c) Value {
    needAtLeast(1);
    if (argc() == 1) return divide(v.fix(1), arg(fp, 0));
    var acc = arg(fp, 0);
    for (1..argc()) |i| acc = divide(acc, arg(fp, @intCast(i)));
    return acc;
}

// Predicates

fn isKindFn(comptime kind: u8) BuiltinFn {
    return &struct {
        fn f(fp: u32) callconv(.c) Value {
            need(1);
            return v.boolean(v.isKind(arg(fp, 0), kind));
        }
    }.f;
}

/// (read-string text) or (%read-string text eof): the first form of the text.
/// With `eof`, a text without a form gives that value, not an error.
fn bReadString(fp: u32) callconv(.c) Value {
    needRange(1, 2);
    return reader.readOne(stringArg(arg(fp, 0)), if (argc() == 2) arg(fp, 1) else null);
}

/// (%read-all text): a vector of all the forms of the text.
fn bReadAll(fp: u32) callconv(.c) Value {
    need(1);
    return reader.readAll(stringArg(arg(fp, 0)));
}

/// (%json-read text keywords?)
fn bJsonRead(fp: u32) callconv(.c) Value {
    need(2);
    return json.read(stringArg(arg(fp, 0)), v.truthy(arg(fp, 1)));
}

/// (%json-write value indent?)
fn bJsonWrite(fp: u32) callconv(.c) Value {
    need(2);
    return json.write(arg(fp, 0), v.truthy(arg(fp, 1)));
}

fn bIsNumber(fp: u32) callconv(.c) Value {
    need(1);
    return v.boolean(v.isFixnum(arg(fp, 0)) or v.isFloat(arg(fp, 0)));
}
fn bIsFloat(fp: u32) callconv(.c) Value {
    need(1);
    return v.boolean(v.isFloat(arg(fp, 0)));
}
fn bIsSeq(fp: u32) callconv(.c) Value {
    need(1);
    const k = v.kindOf(arg(fp, 0));
    return v.boolean(k == v.Kind.cons or k == v.Kind.vseq or k == v.Kind.empty_list);
}
fn bIsEmpty(fp: u32) callconv(.c) Value {
    need(1);
    if (!seq.isSeqable(arg(fp, 0))) fatal("TypeMismatch");
    return v.boolean(seq.isEmpty(arg(fp, 0)));
}

// Collections

fn bVector(fp: u32) callconv(.c) Value {
    return vec.fromSlice(argSlice(fp));
}

fn bVec(fp: u32) callconv(.c) Value {
    need(1);
    if (!seq.isSeqable(arg(fp, 0))) fatal("TypeMismatch");
    var out = vec.Buf.init(seq.count(arg(fp, 0)));
    var s = seq.seqOf(arg(fp, 0));
    while (s != nil) : (s = seq.next(s)) out.push(seq.first(s));
    return out.finish();
}

fn bHashMap(fp: u32) callconv(.c) Value {
    const args = argSlice(fp);
    if (args.len % 2 != 0) fatal("OddMap");
    if (hamt.fromPairs(args)) |m| return m;
    var out = hamt.empty();
    var i: usize = 0;
    while (i < args.len) : (i += 2) out = hamt.assoc(out, args[i], args[i + 1]);
    return out;
}

fn bList(fp: u32) callconv(.c) Value {
    if (argc() == 0) return seq.emptyList();
    var out = nil;
    var i = argc();
    while (i > 0) {
        i -= 1;
        out = seq.cons(arg(fp, i), out);
    }
    return out;
}

fn conj1(coll: Value, x: Value) Value {
    if (coll == nil) return seq.cons(x, nil);
    return switch (v.kindOf(coll)) {
        v.Kind.vector => vec.conj(coll, x),
        v.Kind.cons, v.Kind.vseq => seq.cons(x, coll),
        v.Kind.empty_list => seq.cons(x, nil),
        v.Kind.set => hset.add(coll, x),
        v.Kind.map => blk: {
            if (x == nil) break :blk coll;
            if (v.isKind(x, v.Kind.vector) and vec.count(x) == 2) break :blk hamt.assoc(coll, vec.nth(x, 0).?, vec.nth(x, 1).?);
            if (v.isKind(x, v.Kind.map)) {
                var out = coll;
                var s = seq.seqOf(x);
                while (s != nil) : (s = seq.next(s)) {
                    const e = seq.first(s);
                    out = hamt.assoc(out, vec.nth(e, 0).?, vec.nth(e, 1).?);
                }
                break :blk out;
            }
            if (ops.mapInstanceAsPlain(x)) |plain| break :blk conj1(coll, plain);
            fatal("TypeMismatch");
        },
        else => fatal("TypeMismatch"),
    };
}

fn bConj(fp: u32) callconv(.c) Value {
    if (argc() == 0) return vec.empty();
    var coll = arg(fp, 0);
    for (1..argc()) |i| coll = conj1(coll, arg(fp, @intCast(i)));
    return coll;
}

fn index(x: Value) usize {
    const n = number(x);
    if (n < 0) fatal("IndexOutOfBounds");
    return @intCast(n);
}

fn bAssoc(fp: u32) callconv(.c) Value {
    needAtLeast(3);
    if (argc() % 2 == 0) fatal("ArityMismatch");
    var coll = arg(fp, 0);
    var i: u32 = 1;
    while (i < argc()) : (i += 2) {
        const k = arg(fp, i);
        const x = arg(fp, i + 1);
        if (coll == nil) coll = hamt.empty();
        switch (v.kindOf(coll)) {
            v.Kind.map => coll = hamt.assoc(coll, k, x),
            v.Kind.vector => coll = vec.assoc(coll, index(k), x) orelse fatal("IndexOutOfBounds"),
            else => fatal("TypeMismatch"),
        }
    }
    return coll;
}

/// (hash-set & members)
fn bHashSet(fp: u32) callconv(.c) Value {
    var out = hset.empty();
    for (0..argc()) |i| out = hset.add(out, arg(fp, @intCast(i)));
    return out;
}

/// (set coll): the set of the items of a collection.
fn bSet(fp: u32) callconv(.c) Value {
    need(1);
    if (v.isKind(arg(fp, 0), v.Kind.set)) return arg(fp, 0);
    if (!seq.isSeqable(arg(fp, 0))) fatal("TypeMismatch");
    var out = hset.empty();
    var s = seq.seqOf(arg(fp, 0));
    while (s != nil) : (s = seq.next(s)) out = hset.add(out, seq.first(s));
    return out;
}

/// (disj set & members)
fn bDisj(fp: u32) callconv(.c) Value {
    needAtLeast(1);
    var coll = arg(fp, 0);
    if (coll == nil) return nil;
    if (!v.isKind(coll, v.Kind.set)) fatal("TypeMismatch");
    for (1..argc()) |i| coll = hset.remove(coll, arg(fp, @intCast(i)));
    return coll;
}

fn bDissoc(fp: u32) callconv(.c) Value {
    needAtLeast(1);
    var coll = arg(fp, 0);
    if (coll == nil) return nil;
    if (!v.isKind(coll, v.Kind.map)) fatal("TypeMismatch");
    for (1..argc()) |i| coll = hamt.dissoc(coll, arg(fp, @intCast(i)));
    return coll;
}

/// The value for a key, or `none`.
fn lookup(coll: Value, key: Value, none: Value) Value {
    if (!v.isObject(coll)) return none;
    return switch (v.kindOf(coll)) {
        v.Kind.map => hamt.get(coll, key) orelse none,
        v.Kind.set => if (hset.contains(coll, key)) key else none,
        v.Kind.vector => if (v.isFixnum(key) and v.unfix(key) >= 0) (vec.nth(coll, @intCast(v.unfix(key))) orelse none) else none,
        else => none,
    };
}

fn bGet(fp: u32) callconv(.c) Value {
    needRange(2, 3);
    return lookup(arg(fp, 0), arg(fp, 1), if (argc() == 3) arg(fp, 2) else nil);
}

fn bContains(fp: u32) callconv(.c) Value {
    need(2);
    const coll = arg(fp, 0);
    if (coll == nil) return v.false_;
    const key = arg(fp, 1);
    if (v.isKind(coll, v.Kind.map)) return v.boolean(hamt.get(coll, key) != null);
    if (v.isKind(coll, v.Kind.set)) return v.boolean(hset.contains(coll, key));
    if (v.isKind(coll, v.Kind.vector)) return v.boolean(v.isFixnum(key) and v.unfix(key) >= 0 and @as(usize, @intCast(v.unfix(key))) < vec.count(coll));
    if (v.isKind(coll, v.Kind.string)) {
        const n = number(key);
        return v.boolean(n >= 0 and @as(usize, @intCast(n)) < utf8.count(v.stringBytes(coll)));
    }
    fatal("TypeMismatch");
}

fn bCount(fp: u32) callconv(.c) Value {
    need(1);
    if (!seq.isSeqable(arg(fp, 0))) fatal("TypeMismatch");
    return v.fix(@intCast(seq.count(arg(fp, 0))));
}

fn bNth(fp: u32) callconv(.c) Value {
    needRange(2, 3);
    const coll = arg(fp, 0);
    const raw = number(arg(fp, 1));
    if (coll == nil) return if (argc() == 3) arg(fp, 2) else nil;
    if (!seq.isSeqable(coll)) fatal("TypeMismatch");
    if (raw >= 0) {
        const i: usize = @intCast(raw);
        if (v.isKind(coll, v.Kind.vector)) {
            if (vec.nth(coll, i)) |x| return x;
        } else {
            var s = seq.seqOf(coll);
            var n = i;
            while (s != nil) : (s = seq.next(s)) {
                if (n == 0) return seq.first(s);
                n -= 1;
            }
        }
    }
    if (argc() == 3) return arg(fp, 2);
    fatal("IndexOutOfBounds");
}

const Collector = struct { items: vec.Buf, keys: bool };

fn collectEntry(c: *Collector, key: Value, val: Value) void {
    c.items.push(if (c.keys) key else val);
}

fn keysOrVals(fp: u32, keys: bool) Value {
    need(1);
    const x = arg(fp, 0);
    if (x == nil) return nil;
    if (v.isKind(x, v.Kind.map)) {
        var c: Collector = .{ .items = vec.Buf.init(hamt.count(x)), .keys = keys };
        hamt.forEach(x, &c, collectEntry);
        return seq.listOfSlice(c.items.slice());
    }
    if (!seq.isSeqable(x)) fatal("TypeMismatch");
    var s = seq.seqOf(x);
    if (s == nil) return nil;
    var items = vec.Buf.init(seq.count(x));
    while (s != nil) : (s = seq.next(s)) {
        const e = seq.first(s);
        if (!v.isKind(e, v.Kind.vector) or vec.count(e) != 2) fatal("TypeMismatch");
        items.push(vec.nth(e, if (keys) 0 else 1).?);
    }
    return seq.listOfSlice(items.slice());
}

fn keysOrValsFn(comptime keys: bool) BuiltinFn {
    return &struct {
        fn f(fp: u32) callconv(.c) Value {
            return keysOrVals(fp, keys);
        }
    }.f;
}

fn bCons(fp: u32) callconv(.c) Value {
    need(2);
    if (!seq.isSeqable(arg(fp, 1))) fatal("TypeMismatch");
    return seq.cons(arg(fp, 0), seq.seqOf(arg(fp, 1)));
}

fn bSeq(fp: u32) callconv(.c) Value {
    need(1);
    if (!seq.isSeqable(arg(fp, 0))) fatal("TypeMismatch");
    return seq.seqOf(arg(fp, 0));
}

fn bFirst(fp: u32) callconv(.c) Value {
    return seq.first(bSeq(fp));
}

fn bNext(fp: u32) callconv(.c) Value {
    return seq.next(bSeq(fp));
}

fn bRest(fp: u32) callconv(.c) Value {
    const rest = seq.next(bSeq(fp));
    return if (rest == nil) seq.emptyList() else rest;
}

// Strings and output

fn bStr(fp: u32) callconv(.c) Value {
    return ops.renderToString(argSlice(fp), false, "", true);
}

fn bPrStr(fp: u32) callconv(.c) Value {
    return ops.renderToString(argSlice(fp), true, " ", false);
}

fn stringArg(x: Value) []const u8 {
    if (!v.isKind(x, v.Kind.string)) fatal("TypeMismatch");
    return v.stringBytes(x);
}

/// (subs s start) or (subs s start end): the characters from start up to end.
/// The numbers count characters, not bytes (see utf8.zig).
fn bSubs(fp: u32) callconv(.c) Value {
    needRange(2, 3);
    const s = stringArg(arg(fp, 0));
    const start = index(arg(fp, 1));
    const end_byte = if (argc() == 3) blk: {
        const end = index(arg(fp, 2));
        if (start > end) fatal("IndexOutOfBounds");
        break :blk utf8.offsetOf(s, end) orelse fatal("IndexOutOfBounds");
    } else s.len;
    const start_byte = utf8.offsetOf(s, start) orelse fatal("IndexOutOfBounds");
    if (start_byte > end_byte) fatal("IndexOutOfBounds");
    return v.newString(s[start_byte..end_byte]);
}

/// Where the namespace of the text of a symbol or keyword ends: at the first /,
/// as in Clojure. Null when there is no namespace: no /, or the symbol /.
fn namespaceEnd(text: []const u8) ?usize {
    if (std.mem.eql(u8, text, "/")) return null;
    return std.mem.indexOfScalar(u8, text, '/');
}

/// (name x): the name of a symbol or keyword without its namespace, or the string x.
fn bName(fp: u32) callconv(.c) Value {
    need(1);
    const x = arg(fp, 0);
    if (v.isKind(x, v.Kind.keyword) or v.isKind(x, v.Kind.symbol)) {
        const text = v.keywordBytes(x);
        const start = if (namespaceEnd(text)) |i| i + 1 else 0;
        return v.newString(text[start..]);
    }
    if (v.isKind(x, v.Kind.string)) return x;
    fatal("TypeMismatch");
}

/// The text ns/name for (symbol ns name) and (keyword ns name). A nil ns gives name.
fn qualifiedText(buf: []u8, ns: Value, name: Value) []const u8 {
    const n = stringArg(name);
    if (ns == nil) return n;
    return std.fmt.bufPrint(buf, "{s}/{s}", .{ stringArg(ns), n }) catch fatal("Overflow");
}

var gensym_counter: usize = 0;

/// (gensym) or (gensym prefix): a new symbol that no program has.
fn bGensym(fp: u32) callconv(.c) Value {
    needRange(0, 1);
    var buf: [128]u8 = undefined;
    const prefix: []const u8 = if (argc() == 1) stringArg(arg(fp, 0)) else "G__";
    gensym_counter += 1;
    const text = std.fmt.bufPrint(&buf, "{s}{d}", .{ prefix[0..@min(prefix.len, 100)], gensym_counter }) catch "G__";
    return v.symbol(text);
}

fn bSymbol(fp: u32) callconv(.c) Value {
    needRange(1, 2);
    var buf: [1024]u8 = undefined;
    if (argc() == 2) return v.symbol(qualifiedText(&buf, arg(fp, 0), arg(fp, 1)));
    const x = arg(fp, 0);
    if (v.isKind(x, v.Kind.symbol)) return x;
    if (v.isKind(x, v.Kind.keyword)) return v.symbol(v.keywordBytes(x));
    return v.symbol(stringArg(x));
}

fn bKeyword(fp: u32) callconv(.c) Value {
    needRange(1, 2);
    var buf: [1024]u8 = undefined;
    if (argc() == 2) return v.keyword(qualifiedText(&buf, arg(fp, 0), arg(fp, 1)));
    const x = arg(fp, 0);
    if (x == nil) return nil;
    if (v.isKind(x, v.Kind.keyword)) return x;
    if (v.isKind(x, v.Kind.symbol)) return v.keyword(v.keywordBytes(x));
    return v.keyword(stringArg(x));
}

fn bChan(fp: u32) callconv(.c) Value {
    needRange(0, 1);
    const cap: usize = if (argc() == 1) index(arg(fp, 0)) else 0;
    return sched.newChan(cap);
}

fn bClose(fp: u32) callconv(.c) Value {
    need(1);
    if (!sched.isChan(arg(fp, 0))) fatal("TypeMismatch");
    sched.close(arg(fp, 0));
    return nil;
}

fn bIsChan(fp: u32) callconv(.c) Value {
    need(1);
    return v.boolean(sched.isChan(arg(fp, 0)));
}

fn bAtom(fp: u32) callconv(.c) Value {
    need(1);
    const a = v.newObject(v.Kind.atom, 1);
    v.set(a, 0, arg(fp, 0));
    return a;
}

fn atomArg(x: Value) Value {
    if (!v.isKind(x, v.Kind.atom)) fatal("TypeMismatch");
    return x;
}

fn bDeref(fp: u32) callconv(.c) Value {
    need(1);
    return v.get(atomArg(arg(fp, 0)), 0);
}

fn bReset(fp: u32) callconv(.c) Value {
    need(2);
    v.set(atomArg(arg(fp, 0)), 0, arg(fp, 1));
    return arg(fp, 1);
}

fn bCompareAndSet(fp: u32) callconv(.c) Value {
    need(3);
    const a = atomArg(arg(fp, 0));
    if (!ops.equal(v.get(a, 0), arg(fp, 1))) return v.false_;
    v.set(a, 0, arg(fp, 2));
    return v.true_;
}

fn bMakeMultifn(fp: u32) callconv(.c) Value {
    need(2);
    const f = arg(fp, 0);
    if (!v.isKind(f, v.Kind.function)) fatal("TypeMismatch");
    const meta = v.get(f, 0);
    const arity: u32 = @intCast((meta >> 32) & 0x7fff_ffff);
    if (meta & L.native_flag != 0 or arity != L.any_arity) fatal("TypeMismatch");
    const m = v.newObject(v.Kind.multifn, 2);
    v.set(m, 0, f);
    v.set(m, 1, arg(fp, 1));
    return m;
}

fn bMultifnState(fp: u32) callconv(.c) Value {
    need(1);
    const x = arg(fp, 0);
    return if (v.isKind(x, v.Kind.multifn)) v.get(x, 1) else nil;
}

const BuiltinType = enum(usize) {
    object = 0,
    string,
    long,
    double,
    boolean,
    keyword,
    symbol,
    vector,
    map,
    set,
    list,
    function,
    atom,
    chan,
    multifn,
    type_desc,
};

const builtin_type_names = [_][]const u8{
    "Object",
    "String",
    "Long",
    "Double",
    "Boolean",
    "Keyword",
    "Symbol",
    "Vector",
    "Map",
    "Set",
    "List",
    "Fn",
    "Atom",
    "Chan",
    "MultiFn",
    "Type",
};

const builtin_type_keys = [_][]const u8{
    "object",
    "string",
    "long",
    "double",
    "boolean",
    "keyword",
    "symbol",
    "vector",
    "map",
    "set",
    "list",
    "fn",
    "atom",
    "chan",
    "multifn",
    "type",
};

var builtin_types: [builtin_type_names.len]Value = std.mem.zeroes([builtin_type_names.len]Value);
var builtin_types_rooted = false;

fn getBuiltinType(bt: BuiltinType) Value {
    if (!builtin_types_rooted) {
        builtin_types_rooted = true;
        heap.addVarRoot(&builtin_types);
    }
    const idx = @backingInt(bt);
    if (builtin_types[idx] == 0) {
        const t = v.newObject(v.Kind.type_desc, 6);
        v.set(t, 0, v.newString(builtin_type_names[idx]));
        v.set(t, 1, nil);
        v.setNum(t, 2, 0);
        v.set(t, 3, nil);
        v.set(t, 4, nil);
        v.setNum(t, 5, 0);
        builtin_types[idx] = t;
    }
    return builtin_types[idx];
}

fn typeOf(x: Value) Value {
    if (x == nil) return nil;
    if (v.isFixnum(x)) return getBuiltinType(.long);
    if (x == v.true_ or x == v.false_) return getBuiltinType(.boolean);
    if (!v.isObject(x)) return nil;
    return switch (v.kindOf(x)) {
        v.Kind.instance => v.get(x, 0),
        v.Kind.string => getBuiltinType(.string),
        v.Kind.float => getBuiltinType(.double),
        v.Kind.keyword => getBuiltinType(.keyword),
        v.Kind.symbol => getBuiltinType(.symbol),
        v.Kind.vector => getBuiltinType(.vector),
        v.Kind.map => getBuiltinType(.map),
        v.Kind.set => getBuiltinType(.set),
        v.Kind.empty_list, v.Kind.cons, v.Kind.vseq => getBuiltinType(.list),
        v.Kind.function => getBuiltinType(.function),
        v.Kind.atom => getBuiltinType(.atom),
        v.Kind.chan => getBuiltinType(.chan),
        v.Kind.multifn => getBuiltinType(.multifn),
        v.Kind.type_desc => getBuiltinType(.type_desc),
        else => nil,
    };
}

fn bType(fp: u32) callconv(.c) Value {
    need(1);
    return typeOf(arg(fp, 0));
}

fn bInstance(fp: u32) callconv(.c) Value {
    need(2);
    const t = arg(fp, 0);
    if (!v.isKind(t, v.Kind.type_desc)) fatal("TypeMismatch");
    const x = arg(fp, 1);
    if (x == nil) return v.false_;
    if (t == getBuiltinType(.object)) return v.true_;
    return v.boolean(typeOf(x) == t);
}

fn bBuiltinType(fp: u32) callconv(.c) Value {
    need(1);
    const k = arg(fp, 0);
    if (!v.isKind(k, v.Kind.keyword)) fatal("TypeMismatch");
    const name = v.keywordBytes(k);
    for (builtin_type_keys, 0..) |key, i| {
        if (std.mem.eql(u8, name, key)) return getBuiltinType(@fromBackingInt(@intCast(i)));
    }
    fatal("TypeMismatch");
}

fn bMakeType(fp: u32) callconv(.c) Value {
    needRange(3, 5);
    const name = arg(fp, 0);
    const fields = arg(fp, 1);
    const mut_mask = arg(fp, 2);
    const inline_impls = if (argc() >= 4) arg(fp, 3) else nil;
    const to_string = if (argc() == 5) arg(fp, 4) else nil;
    if (!v.isKind(name, v.Kind.string)) fatal("TypeMismatch");
    if (!v.isKind(fields, v.Kind.vector)) fatal("TypeMismatch");
    if (!v.isFixnum(mut_mask)) fatal("TypeMismatch");
    if (inline_impls != nil and !v.isKind(inline_impls, v.Kind.map)) fatal("TypeMismatch");
    const t = v.newObject(v.Kind.type_desc, 6);
    v.set(t, 0, name);
    v.set(t, 1, fields);
    v.set(t, 2, mut_mask);
    v.set(t, 3, inline_impls);
    v.set(t, 4, to_string);
    v.setNum(t, 5, 0);
    return t;
}

fn bTypeInlineImpls(fp: u32) callconv(.c) Value {
    need(1);
    const x = arg(fp, 0);
    return if (v.isKind(x, v.Kind.type_desc)) v.get(x, 3) else nil;
}

/// True for an instance of a type with toString and without IPrint. The printer
/// of the runtime writes the other instances (ADR 0023).
fn hasToString(x: Value) bool {
    return v.isKind(x, v.Kind.instance) and v.get(v.get(x, 0), 4) != nil and v.getNum(v.get(x, 0), 5) & L.Protocol.print == 0;
}

fn bStrTry(fp: u32) callconv(.c) Value {
    const args = argSlice(fp);
    for (args) |a| {
        if (hasToString(a)) return nil;
    }
    return ops.renderToString(args, false, "", true);
}

fn bJoinTry(fp: u32) callconv(.c) Value {
    needRange(1, 2);
    const sep: ?Value = if (argc() == 2) arg(fp, 0) else null;
    const coll = if (argc() == 2) arg(fp, 1) else arg(fp, 0);
    if (sep) |s| {
        if (hasToString(s)) return nil;
    }
    if (!seq.isSeqable(coll)) fatal("TypeMismatch");
    var s = seq.seqOf(coll);
    while (s != nil) : (s = seq.next(s)) {
        if (hasToString(seq.first(s))) return nil;
    }
    return strfns.join(sep, coll);
}

fn bFormatTry(fp: u32) callconv(.c) Value {
    if (argc() < 1) fatal("ArityMismatch");
    const args = argSlice(fp);
    for (args[1..]) |a| {
        if (hasToString(a)) return nil;
    }
    return bFormat(fp);
}

fn bToStringFn(fp: u32) callconv(.c) Value {
    need(1);
    const x = arg(fp, 0);
    if (!v.isKind(x, v.Kind.instance) or v.getNum(v.get(x, 0), 5) & L.Protocol.print != 0) return nil;
    return v.get(v.get(x, 0), 4);
}

fn bSetToString(fp: u32) callconv(.c) Value {
    need(2);
    const t = arg(fp, 0);
    if (!v.isKind(t, v.Kind.type_desc) or !v.isKind(v.get(t, 1), v.Kind.vector)) fatal("TypeMismatch");
    v.set(t, 4, arg(fp, 1));
    return nil;
}

/// (%flag-type! type i): the type implements the protocol with the number i.
/// The VM looks at these bits when a builtin gets an instance of the type.
fn bFlagType(fp: u32) callconv(.c) Value {
    need(2);
    const t = arg(fp, 0);
    const i = arg(fp, 1);
    if (!v.isKind(t, v.Kind.type_desc) or !v.isKind(v.get(t, 1), v.Kind.vector)) fatal("TypeMismatch");
    if (!v.isFixnum(i) or v.unfix(i) < 0 or v.unfix(i) > 30) fatal("TypeMismatch");
    v.setNum(t, 5, v.getNum(t, 5) | (@as(usize, 1) << @intCast(v.unfix(i))));
    return nil;
}

fn bNewInstance(fp: u32) callconv(.c) Value {
    if (argc() < 1) fatal("ArityMismatch");
    const t = arg(fp, 0);
    if (!v.isKind(t, v.Kind.type_desc)) fatal("TypeMismatch");
    const fields = v.get(t, 1);
    if (!v.isKind(fields, v.Kind.vector)) fatal("TypeMismatch");
    const n = vec.count(fields);
    if (argc() - 1 != n) fatal("ArityMismatch");
    const inst = v.newObject(v.Kind.instance, 1 + n);
    v.set(inst, 0, t);
    for (0..n) |i| v.set(inst, 1 + i, arg(fp, @intCast(1 + i)));
    return inst;
}

fn fieldIndex(t: Value, key: Value) usize {
    if (!v.isKind(key, v.Kind.keyword)) fatal("TypeMismatch");
    const fields = v.get(t, 1);
    if (!v.isKind(fields, v.Kind.vector)) fatal("NoSuchField");
    const n = vec.count(fields);
    for (0..n) |i| {
        if (vec.nth(fields, i).? == key) return i;
    }
    fatal("NoSuchField");
}

fn checkMutable(t: Value, idx: usize) void {
    const mask: u64 = @bitCast(v.unfix(v.get(t, 2)));
    if (idx >= 62 or (mask & (@as(u64, 1) << @intCast(idx))) == 0) fatal("ImmutableField");
}

fn bFieldGetIdx(fp: u32) callconv(.c) Value {
    need(2);
    const inst = arg(fp, 0);
    if (!v.isKind(inst, v.Kind.instance)) fatal("TypeMismatch");
    const i = index(arg(fp, 1));
    if (i >= v.wordsOf(inst) - 1) fatal("NoSuchField");
    return v.get(inst, 1 + i);
}

fn bFieldSetIdx(fp: u32) callconv(.c) Value {
    need(3);
    const inst = arg(fp, 0);
    if (!v.isKind(inst, v.Kind.instance)) fatal("TypeMismatch");
    const i = index(arg(fp, 1));
    if (i >= v.wordsOf(inst) - 1) fatal("NoSuchField");
    checkMutable(v.get(inst, 0), i);
    const val = arg(fp, 2);
    v.set(inst, 1 + i, val);
    return val;
}

fn bFieldGet(fp: u32) callconv(.c) Value {
    need(2);
    const inst = arg(fp, 0);
    if (!v.isKind(inst, v.Kind.instance)) fatal("TypeMismatch");
    const i = fieldIndex(v.get(inst, 0), arg(fp, 1));
    return v.get(inst, 1 + i);
}

fn bFieldSet(fp: u32) callconv(.c) Value {
    need(3);
    const inst = arg(fp, 0);
    if (!v.isKind(inst, v.Kind.instance)) fatal("TypeMismatch");
    const t = v.get(inst, 0);
    const i = fieldIndex(t, arg(fp, 1));
    checkMutable(t, i);
    const val = arg(fp, 2);
    v.set(inst, 1 + i, val);
    return val;
}

extern fn rt_defmacro(name: Value, f: Value) void;

/// (%defmacro name function): the program registers a macro for the compiler.
fn bDefmacro(fp: u32) callconv(.c) Value {
    need(2);
    rt_defmacro(arg(fp, 0), arg(fp, 1));
    return nil;
}

extern fn rt_closure(code: u32, arity: u32, ncaptures: u32) Value;

/// (%closure-at index arity): a function whose code is at `index` in the table
/// of functions. The host gives the index of a module that it loaded. An index
/// that is in range but has no function traps only when the closure is called.
fn bClosureAt(fp: u32) callconv(.c) Value {
    need(2);
    const at = number(arg(fp, 0));
    const arity = number(arg(fp, 1));
    if (at < 0 or at > std.math.maxInt(u32)) fatal("IndexOutOfBounds");
    if (arity < 0 or arity > std.math.maxInt(u32)) fatal("TypeMismatch");
    return rt_closure(@intCast(at), @intCast(arity), 0);
}

fn bThrow(fp: u32) callconv(.c) Value {
    need(1);
    err.throwValue(arg(fp, 0));
}

// The collector, for programs that want to look at it

fn bGc(fp: u32) callconv(.c) Value {
    // The frame of this call ends after its arguments, and everything that is alive is below.
    heap.collect(fp + 8 * (1 + argc()));
    return nil;
}

fn bGcCount(fp: u32) callconv(.c) Value {
    _ = fp;
    return v.fix(@intCast(heap.collections));
}

fn bLiveBytes(fp: u32) callconv(.c) Value {
    _ = fp;
    return v.fix(@intCast(heap.live_bytes));
}

fn bGcThreshold(fp: u32) callconv(.c) Value {
    need(1);
    const n = number(arg(fp, 0));
    if (n < 0) fatal("TypeMismatch");
    heap.setThreshold(@intCast(n));
    return nil;
}

fn bJoin(fp: u32) callconv(.c) Value {
    needRange(1, 2);
    if (argc() == 1) return strfns.join(null, arg(fp, 0));
    return strfns.join(arg(fp, 0), arg(fp, 1));
}

fn bSplit(fp: u32) callconv(.c) Value {
    needRange(2, 3);
    var limit: i64 = 0;
    if (argc() == 3) limit = number(arg(fp, 2));
    if (regex.isRegex(arg(fp, 1))) return regex.split(arg(fp, 1), stringArg(arg(fp, 0)), limit, arg(fp, 0));
    return strfns.splitOn(stringArg(arg(fp, 0)), stringArg(arg(fp, 1)), limit, arg(fp, 0));
}

fn trimmedFn(comptime left: bool, comptime right: bool) BuiltinFn {
    return &struct {
        fn f(fp: u32) callconv(.c) Value {
            need(1);
            return v.newString(strfns.trim(stringArg(arg(fp, 0)), left, right));
        }
    }.f;
}

fn bBlank(fp: u32) callconv(.c) Value {
    need(1);
    if (arg(fp, 0) == nil) return v.true_;
    return v.boolean(strfns.trim(stringArg(arg(fp, 0)), true, true).len == 0);
}

fn caseFn(comptime how: strfns.Case) BuiltinFn {
    return &struct {
        fn f(fp: u32) callconv(.c) Value {
            need(1);
            return strfns.mapCase(arg(fp, 0), how);
        }
    }.f;
}

fn bStartsWith(fp: u32) callconv(.c) Value {
    need(2);
    return v.boolean(std.mem.startsWith(u8, v.stringBytes(strfns.coerceString(arg(fp, 0))), stringArg(arg(fp, 1))));
}
fn bEndsWith(fp: u32) callconv(.c) Value {
    need(2);
    return v.boolean(std.mem.endsWith(u8, v.stringBytes(strfns.coerceString(arg(fp, 0))), stringArg(arg(fp, 1))));
}
fn bIncludes(fp: u32) callconv(.c) Value {
    need(2);
    return v.boolean(std.mem.indexOf(u8, stringArg(arg(fp, 0)), stringArg(arg(fp, 1))) != null);
}

fn clampedFrom(x: Value, max: usize) usize {
    const n = number(x);
    if (n < 0) return 0;
    return @min(@as(usize, @intCast(n)), max + 1);
}

/// (string/index-of s needle) or (string/index-of s needle from): the number
/// of the first character where needle starts, or nil. Numbers count characters.
fn bIndexOf(fp: u32) callconv(.c) Value {
    needRange(2, 3);
    const s = stringArg(arg(fp, 0));
    const needle = stringArg(arg(fp, 1));
    const chars = utf8.count(s);
    const from = if (argc() == 3) clampedFrom(arg(fp, 2), chars) else 0;
    if (from > chars) return nil;
    if (needle.len == 0) return v.fix(@intCast(from));
    const from_byte = utf8.offsetOf(s, from) orelse return nil;
    const i = std.mem.indexOfPos(u8, s, from_byte, needle) orelse return nil;
    return v.fix(@intCast(utf8.indexAt(s, i)));
}

fn bLastIndexOf(fp: u32) callconv(.c) Value {
    needRange(2, 3);
    const s = stringArg(arg(fp, 0));
    const needle = stringArg(arg(fp, 1));
    const chars = utf8.count(s);
    const from = if (argc() == 3) clampedFrom(arg(fp, 2), chars) else chars;
    if (needle.len == 0) return v.fix(@intCast(@min(from, chars)));
    const from_byte = utf8.offsetOf(s, @min(from, chars)) orelse s.len;
    const end = @min(s.len, from_byte +| needle.len);
    const i = std.mem.lastIndexOf(u8, s[0..end], needle) orelse return nil;
    return v.fix(@intCast(utf8.indexAt(s, i)));
}

/// (string/display-width s): the columns that the text takes on a terminal.
fn bDisplayWidth(fp: u32) callconv(.c) Value {
    need(1);
    return v.fix(@intCast(utf8.displayWidth(stringArg(arg(fp, 0)))));
}

/// (string/slice-width s columns): the longest start of the string that fits
/// in that many columns.
fn bSliceWidth(fp: u32) callconv(.c) Value {
    need(2);
    const s = stringArg(arg(fp, 0));
    return v.newString(s[0..utf8.fitWidth(s, @intCast(@max(number(arg(fp, 1)), 0)))]);
}

fn bTrimNewline(fp: u32) callconv(.c) Value {
    need(1);
    return v.newString(strfns.trimNewline(stringArg(arg(fp, 0))));
}

fn replaceFn(comptime all: bool) BuiltinFn {
    return &struct {
        fn f(fp: u32) callconv(.c) Value {
            need(3);
            if (regex.isRegex(arg(fp, 1))) return regex.replace(arg(fp, 1), strfns.coerceString(arg(fp, 0)), stringArg(arg(fp, 2)), all);
            return strfns.replace(arg(fp, 0), stringArg(arg(fp, 1)), stringArg(arg(fp, 2)), all);
        }
    }.f;
}
fn regexArg(x: Value) Value {
    if (!regex.isRegex(x)) fatal("TypeMismatch");
    return x;
}

fn bRePattern(fp: u32) callconv(.c) Value {
    need(1);
    return regex.pattern(arg(fp, 0));
}

fn bReFind(fp: u32) callconv(.c) Value {
    need(2);
    return regex.find(regexArg(arg(fp, 0)), stringArg(arg(fp, 1)));
}

fn bReMatches(fp: u32) callconv(.c) Value {
    need(2);
    return regex.matches(regexArg(arg(fp, 0)), stringArg(arg(fp, 1)));
}

fn bReSeq(fp: u32) callconv(.c) Value {
    need(2);
    return regex.all(regexArg(arg(fp, 0)), stringArg(arg(fp, 1)));
}

fn bReParts(fp: u32) callconv(.c) Value {
    need(3);
    return regex.parts(regexArg(arg(fp, 0)), stringArg(arg(fp, 1)), number(arg(fp, 2)));
}
fn bReverseString(fp: u32) callconv(.c) Value {
    need(1);
    return strfns.reverse(arg(fp, 0));
}
fn bGlobMatch(fp: u32) callconv(.c) Value {
    need(2);
    return v.boolean(strfns.globMatch(stringArg(arg(fp, 0)), stringArg(arg(fp, 1))));
}

fn bFormat(fp: u32) callconv(.c) Value {
    return strfns.format(argSlice(fp));
}

fn bParseLong(fp: u32) callconv(.c) Value {
    need(1);
    const n = std.fmt.parseInt(i64, stringArg(arg(fp, 0)), 10) catch return nil;
    if (n > L.fix_max or n < L.fix_min) return nil;
    return v.fix(n);
}

const SortEntry = extern struct {
    key: Value,
    value: Value,
};

fn sortBuffer(len: usize) []SortEntry {
    const object = v.newObject(v.Kind.vnode, len * 2);
    const entries: [*]SortEntry = @ptrCast(v.word(@as(usize, @intCast(object)) + 8));
    return entries[0..len];
}

fn mergeSort(entries: []SortEntry, scratch: []SortEntry) void {
    if (entries.len < 2) return;
    const middle = entries.len / 2;
    mergeSort(entries[0..middle], scratch);
    mergeSort(entries[middle..], scratch);
    const left = scratch[0..middle];
    @memcpy(left, entries[0..middle]);

    var i: usize = 0;
    var j = middle;
    var out: usize = 0;
    while (i < middle and j < entries.len) : (out += 1) {
        // Take the left entry first when keys are equal.
        if (strfns.compare(entries[j].key, left[i].key) < 0) {
            entries[out] = entries[j];
            j += 1;
        } else {
            entries[out] = left[i];
            i += 1;
        }
    }
    @memcpy(entries[out .. out + middle - i], left[i..]);
}

/// Sort a vector by its values or by a vector of precomputed keys.
fn bSortVector(fp: u32) callconv(.c) Value {
    needRange(1, 2);
    const values_ = arg(fp, 0);
    const keys = if (argc() == 2) arg(fp, 1) else values_;
    if (!v.isKind(values_, v.Kind.vector) or !v.isKind(keys, v.Kind.vector)) fatal("TypeMismatch");
    const count = vec.count(values_);
    if (vec.count(keys) != count) fatal("IndexOutOfBounds");
    if (count < 2) return values_;

    const entries = sortBuffer(count);
    for (entries, 0..) |*entry, item_index| {
        entry.* = .{ .key = vec.nth(keys, item_index).?, .value = vec.nth(values_, item_index).? };
    }
    mergeSort(entries, sortBuffer(count / 2));

    var result = vec.Buf.init(count);
    for (entries) |entry| result.push(entry.value);
    return result.finish();
}

fn bCompare(fp: u32) callconv(.c) Value {
    need(2);
    return v.fix(strfns.compare(arg(fp, 0), arg(fp, 1)));
}

/// (double x): a number as a float.
fn bDouble(fp: u32) callconv(.c) Value {
    need(1);
    if (v.isFloat(arg(fp, 0))) return arg(fp, 0);
    return v.newFloat(asFloat(arg(fp, 0)));
}

fn floatToFixnum(t: f64) Value {
    if (std.math.isNan(t) or std.math.isInf(t)) fatal("TypeMismatch");
    if (t >= 0x1p62 or t < -0x1p62) fatal("Overflow");
    return v.fix(@intFromFloat(t));
}

/// (int x): an integer from a number. A float is cut toward zero. A string
/// of one character gives the code point of the character.
fn bInt(fp: u32) callconv(.c) Value {
    need(1);
    const x = arg(fp, 0);
    if (v.isFixnum(x)) return x;
    if (v.isKind(x, v.Kind.string)) {
        const s = stringArg(x);
        if (utf8.count(s) != 1) fatal("TypeMismatch");
        return v.fix(utf8.decode(s) orelse fatal("TypeMismatch"));
    }
    return floatToFixnum(@trunc(asFloat(x)));
}

/// (char n): the string of one character for the code point n.
fn bChar(fp: u32) callconv(.c) Value {
    need(1);
    const n = number(arg(fp, 0));
    if (n < 0 or n > 0x10FFFF) fatal("TypeMismatch");
    var buf: [4]u8 = undefined;
    const len = std.unicode.utf8Encode(@intCast(n), &buf) catch fatal("TypeMismatch");
    return v.newString(buf[0..len]);
}

/// (parse-double s): the float that the text names, or nil.
fn bParseDouble(fp: u32) callconv(.c) Value {
    need(1);
    const f = std.fmt.parseFloat(f64, stringArg(arg(fp, 0))) catch return nil;
    return v.newFloat(f);
}

/// (%math op x & more): the functions of clojure.math.
fn bMath(fp: u32) callconv(.c) Value {
    needAtLeast(2);
    if (!v.isKind(arg(fp, 0), v.Kind.keyword)) fatal("TypeMismatch");
    const op = v.keywordBytes(arg(fp, 0));
    const x = asFloat(arg(fp, 1));
    const is = struct {
        fn name(a: []const u8, b: []const u8) bool {
            return std.mem.eql(u8, a, b);
        }
    }.name;
    if (is(op, "nan?")) return v.boolean(std.math.isNan(x));
    if (is(op, "infinite?")) return v.boolean(std.math.isInf(x));
    if (is(op, "pow")) {
        if (argc() != 3) fatal("ArityMismatch");
        return v.newFloat(std.math.pow(f64, x, asFloat(arg(fp, 2))));
    }
    if (argc() != 2) fatal("ArityMismatch");
    if (is(op, "round")) return floatToFixnum(@floor(x + 0.5));
    const r: f64 = if (is(op, "sqrt")) @sqrt(x) else if (is(op, "floor")) @floor(x) else if (is(op, "ceil")) @ceil(x) else if (is(op, "sin")) @sin(x) else if (is(op, "exp")) @exp(x) else if (is(op, "log")) @log(x) else fatal("TypeMismatch");
    return v.newFloat(r);
}

/// (hash x): a number that is the same for values that are equal.
fn bHash(fp: u32) callconv(.c) Value {
    need(1);
    return v.fix(ops.hash(arg(fp, 0)));
}

const BitOp = enum { @"and", @"or", xor };

/// The bit operations work on the 63 bits of an integer, with the sign.
fn bitFoldFn(comptime start: i64, comptime op: BitOp) BuiltinFn {
    return &struct {
        fn f(fp: u32) callconv(.c) Value {
            needAtLeast(1);
            const args = argSlice(fp);
            var acc = number(args[0]);
            if (args.len == 1) return v.fix(applyBit(op, start, acc));
            for (args[1..]) |a| acc = applyBit(op, acc, number(a));
            return v.fix(acc);
        }
    }.f;
}

inline fn applyBit(comptime op: BitOp, a: i64, b: i64) i64 {
    return switch (op) {
        .@"and" => a & b,
        .@"or" => a | b,
        .xor => a ^ b,
    };
}

pub fn bitAnd(a: Value, b: Value) Value {
    return v.fix(number(a) & number(b));
}
pub fn bitOr(a: Value, b: Value) Value {
    return v.fix(number(a) | number(b));
}
pub fn bitXor(a: Value, b: Value) Value {
    return v.fix(number(a) ^ number(b));
}

fn bBitNot(fp: u32) callconv(.c) Value {
    need(1);
    return v.fix(~number(arg(fp, 0)));
}

/// (bit-shift-left x n): the distance is taken modulo 64, as in Java. A result
/// that does not fit in an integer is an error.
pub fn shiftLeft(a: Value, b: Value) Value {
    const x = number(a);
    const n: u6 = @intCast(number(b) & 63);
    if (x == 0) return v.fix(0);
    if (n >= 63) fatal("Overflow");
    const r = @shlWithOverflow(x, @as(u6, n));
    if (r[1] != 0) fatal("Overflow");
    return checked(r[0]);
}

pub fn shiftRight(a: Value, b: Value) Value {
    const x = number(a);
    const n: u6 = @intCast(number(b) & 63);
    if (n >= 63) return v.fix(if (x < 0) -1 else 0);
    return v.fix(x >> n);
}

fn bBitShiftLeft(fp: u32) callconv(.c) Value {
    need(2);
    return shiftLeft(arg(fp, 0), arg(fp, 1));
}

fn bBitShiftRight(fp: u32) callconv(.c) Value {
    need(2);
    return shiftRight(arg(fp, 0), arg(fp, 1));
}

fn bIsInt(fp: u32) callconv(.c) Value {
    need(1);
    return v.boolean(v.isFixnum(arg(fp, 0)));
}

fn bIdentical(fp: u32) callconv(.c) Value {
    need(2);
    return v.boolean(arg(fp, 0) == arg(fp, 1));
}

fn bEmpty(fp: u32) callconv(.c) Value {
    need(1);
    const x = arg(fp, 0);
    if (v.isKind(x, v.Kind.vector)) return vec.empty();
    if (v.isKind(x, v.Kind.map)) return hamt.empty();
    if (v.isKind(x, v.Kind.set)) return hset.empty();
    if (v.isKind(x, v.Kind.cons) or v.isKind(x, v.Kind.vseq) or v.isKind(x, v.Kind.empty_list)) return seq.emptyList();
    return nil;
}

pub const BuiltinFn = *const fn (u32) callconv(.c) Value;
pub const Builtin = struct { name: []const u8, f: BuiltinFn };

fn hostFunction(comptime op: u32) BuiltinFn {
    return &struct {
        fn f(fp: u32) callconv(.c) Value {
            return hostcall.call(op, argSlice(fp));
        }
    }.f;
}

const host_table = blk: {
    var out: [hostops.list.len]Builtin = undefined;
    for (hostops.list, 0..) |op, i| out[i] = .{ .name = op.program, .f = hostFunction(i) };
    break :blk out;
};

pub const table = core_table ++ host_table;

comptime {
    if (core_table.len != names.core.len) @compileError("rt/names.zig does not match the table");
    for (core_table, names.core) |entry, name| {
        if (!std.mem.eql(u8, entry.name, name)) @compileError("rt/names.zig does not match the table: " ++ name);
    }
}

const core_table = [_]Builtin{
    .{ .name = "+", .f = &bAdd },
    .{ .name = "-", .f = &bSub },
    .{ .name = "*", .f = &bMul },
    .{ .name = "quot", .f = &bQuot },
    .{ .name = "rem", .f = &bRem },
    .{ .name = "<", .f = chainFn(lt) },
    .{ .name = ">", .f = chainFn(gt) },
    .{ .name = "<=", .f = chainFn(le) },
    .{ .name = ">=", .f = chainFn(ge) },
    .{ .name = "=", .f = chainFn(eq) },
    .{ .name = "not", .f = &bNot },
    .{ .name = "string?", .f = isKindFn(v.Kind.string) },
    .{ .name = "keyword?", .f = isKindFn(v.Kind.keyword) },
    .{ .name = "vector?", .f = isKindFn(v.Kind.vector) },
    .{ .name = "map?", .f = isKindFn(v.Kind.map) },
    .{ .name = "number?", .f = &bIsNumber },
    .{ .name = "fn?", .f = isKindFn(v.Kind.function) },
    .{ .name = "seq?", .f = &bIsSeq },
    .{ .name = "empty?", .f = &bIsEmpty },
    .{ .name = "vector", .f = &bVector },
    .{ .name = "%vector", .f = &bVector },
    .{ .name = "vec", .f = &bVec },
    .{ .name = "hash-map", .f = &bHashMap },
    .{ .name = "%hash-map", .f = &bHashMap },
    .{ .name = "list", .f = &bList },
    .{ .name = "%list", .f = &bList },
    .{ .name = "conj", .f = &bConj },
    .{ .name = "assoc", .f = &bAssoc },
    .{ .name = "dissoc", .f = &bDissoc },
    .{ .name = "get", .f = &bGet },
    .{ .name = "contains?", .f = &bContains },
    .{ .name = "count", .f = &bCount },
    .{ .name = "nth", .f = &bNth },
    .{ .name = "keys", .f = keysOrValsFn(true) },
    .{ .name = "vals", .f = keysOrValsFn(false) },
    .{ .name = "cons", .f = &bCons },
    .{ .name = "seq", .f = &bSeq },
    .{ .name = "first", .f = &bFirst },
    .{ .name = "rest", .f = &bRest },
    .{ .name = "next", .f = &bNext },
    .{ .name = "str", .f = &bStr },
    .{ .name = "pr-str", .f = &bPrStr },
    .{ .name = "subs", .f = &bSubs },
    .{ .name = "name", .f = &bName },
    .{ .name = "keyword", .f = &bKeyword },
    .{ .name = "symbol", .f = &bSymbol },
    .{ .name = "symbol?", .f = isKindFn(v.Kind.symbol) },
    .{ .name = "gensym", .f = &bGensym },
    .{ .name = "throw", .f = &bThrow },
    .{ .name = "%defmacro", .f = &bDefmacro },
    .{ .name = "%closure-at", .f = &bClosureAt },
    // For the map that a loaded file gives. A file can define its own `hash-map`
    // and `assoc`, but not these by accident.
    .{ .name = "%hash-map", .f = &bHashMap },
    .{ .name = "%assoc", .f = &bAssoc },
    .{ .name = "chan", .f = &bChan },
    .{ .name = "close!", .f = &bClose },
    .{ .name = "chan?", .f = &bIsChan },
    .{ .name = "atom", .f = &bAtom },
    .{ .name = "deref", .f = &bDeref },
    .{ .name = "reset!", .f = &bReset },
    .{ .name = "compare-and-set!", .f = &bCompareAndSet },
    .{ .name = "string/join", .f = &bJoin },
    .{ .name = "string/split", .f = &bSplit },
    .{ .name = "string/trim", .f = trimmedFn(true, true) },
    .{ .name = "string/triml", .f = trimmedFn(true, false) },
    .{ .name = "string/trimr", .f = trimmedFn(false, true) },
    .{ .name = "string/blank?", .f = &bBlank },
    .{ .name = "string/upper-case", .f = caseFn(.upper) },
    .{ .name = "string/lower-case", .f = caseFn(.lower) },
    .{ .name = "string/capitalize", .f = caseFn(.capitalize) },
    .{ .name = "string/starts-with?", .f = &bStartsWith },
    .{ .name = "string/ends-with?", .f = &bEndsWith },
    .{ .name = "string/includes?", .f = &bIncludes },
    .{ .name = "string/index-of", .f = &bIndexOf },
    .{ .name = "string/last-index-of", .f = &bLastIndexOf },
    .{ .name = "string/replace", .f = replaceFn(true) },
    .{ .name = "string/replace-first", .f = replaceFn(false) },
    .{ .name = "string/reverse", .f = &bReverseString },
    .{ .name = "string/glob-match?", .f = &bGlobMatch },
    .{ .name = "format", .f = &bFormat },
    .{ .name = "parse-long", .f = &bParseLong },
    .{ .name = "compare", .f = &bCompare },
    .{ .name = "int?", .f = &bIsInt },
    .{ .name = "empty", .f = &bEmpty },
    .{ .name = "gc", .f = &bGc },
    .{ .name = "gc-count", .f = &bGcCount },
    .{ .name = "live-bytes", .f = &bLiveBytes },
    .{ .name = "set-gc-threshold", .f = &bGcThreshold },
    .{ .name = "hash-set", .f = &bHashSet },
    .{ .name = "%hash-set", .f = &bHashSet },
    .{ .name = "set", .f = &bSet },
    .{ .name = "set?", .f = isKindFn(v.Kind.set) },
    .{ .name = "disj", .f = &bDisj },
    .{ .name = "%json-read", .f = &bJsonRead },
    .{ .name = "%json-write", .f = &bJsonWrite },
    .{ .name = "/", .f = &bDiv },
    .{ .name = "==", .f = chainFn(numEq) },
    .{ .name = "float?", .f = &bIsFloat },
    .{ .name = "double", .f = &bDouble },
    .{ .name = "float", .f = &bDouble },
    .{ .name = "int", .f = &bInt },
    .{ .name = "long", .f = &bInt },
    .{ .name = "char", .f = &bChar },
    .{ .name = "parse-double", .f = &bParseDouble },
    .{ .name = "%math", .f = &bMath },
    .{ .name = "read-string", .f = &bReadString },
    .{ .name = "%read-string", .f = &bReadString },
    .{ .name = "%read-all", .f = &bReadAll },
    .{ .name = "hash", .f = &bHash },
    .{ .name = "bit-and", .f = bitFoldFn(-1, .@"and") },
    .{ .name = "bit-or", .f = bitFoldFn(0, .@"or") },
    .{ .name = "bit-xor", .f = bitFoldFn(0, .xor) },
    .{ .name = "bit-not", .f = &bBitNot },
    .{ .name = "bit-shift-left", .f = &bBitShiftLeft },
    .{ .name = "bit-shift-right", .f = &bBitShiftRight },
    .{ .name = "string/trim-newline", .f = &bTrimNewline },
    .{ .name = "string/display-width", .f = &bDisplayWidth },
    .{ .name = "string/slice-width", .f = &bSliceWidth },
    .{ .name = "%sort-vector", .f = &bSortVector },
    .{ .name = "identical?", .f = &bIdentical },
    .{ .name = "volatile?", .f = isKindFn(v.Kind.atom) },
    .{ .name = "%make-multifn", .f = &bMakeMultifn },
    .{ .name = "%multifn-state", .f = &bMultifnState },
    .{ .name = "type", .f = &bType },
    .{ .name = "instance?", .f = &bInstance },
    .{ .name = "%builtin-type", .f = &bBuiltinType },
    .{ .name = "%make-type", .f = &bMakeType },
    .{ .name = "%type-inline-impls", .f = &bTypeInlineImpls },
    .{ .name = "%new-instance", .f = &bNewInstance },
    .{ .name = "%field-get-idx", .f = &bFieldGetIdx },
    .{ .name = "%field-set-idx!", .f = &bFieldSetIdx },
    .{ .name = "%field-get", .f = &bFieldGet },
    .{ .name = "%field-set!", .f = &bFieldSet },
    .{ .name = "%str", .f = &bStr },
    .{ .name = "%str-try", .f = &bStrTry },
    .{ .name = "%join-try", .f = &bJoinTry },
    .{ .name = "%string/join", .f = &bJoin },
    .{ .name = "%format-try", .f = &bFormatTry },
    .{ .name = "%format", .f = &bFormat },
    .{ .name = "%tostring-fn", .f = &bToStringFn },
    .{ .name = "%set-tostring!", .f = &bSetToString },
    .{ .name = "re-pattern", .f = &bRePattern },
    .{ .name = "re-find", .f = &bReFind },
    .{ .name = "re-matches", .f = &bReMatches },
    .{ .name = "re-seq", .f = &bReSeq },
    .{ .name = "%re-parts", .f = &bReParts },
    .{ .name = "%string/replace", .f = replaceFn(true) },
    .{ .name = "%string/replace-first", .f = replaceFn(false) },
    .{ .name = "%flag-type!", .f = &bFlagType },
};

var values: [table.len]Value = std.mem.zeroes([table.len]Value);
var registered = false;

/// The function of the runtime that has this name, or 0.
pub fn lookupFunction(name: []const u8) Value {
    for (table, 0..) |b, i| {
        if (!std.mem.eql(u8, b.name, name)) continue;
        if (!registered) {
            registered = true;
            heap.addVarRoot(&values);
        }
        if (values[i] == 0) {
            const f = v.newObject(v.Kind.function, 1);
            v.set(f, 0, L.native_flag | (@as(u64, L.any_arity) << 32) | i);
            values[i] = f;
        }
        return values[i];
    }
    return 0;
}

/// Call a value that is not a function: a vector, a map or a keyword.
pub fn callCollection(fp: u32, n: u32) Value {
    const f = v.word(fp).*;
    heap.cells.argc = n;
    switch (v.kindOf(f)) {
        v.Kind.keyword, v.Kind.symbol => {
            if (n < 1 or n > 2) fatal("ArityMismatch");
            return lookup(arg(fp, 0), f, if (n == 2) arg(fp, 1) else nil);
        },
        v.Kind.map, v.Kind.set => {
            if (n < 1 or n > 2) fatal("ArityMismatch");
            return lookup(f, arg(fp, 0), if (n == 2) arg(fp, 1) else nil);
        },
        v.Kind.vector => {
            if (n != 1) fatal("ArityMismatch");
            return vec.nth(f, index(arg(fp, 0))) orelse fatal("IndexOutOfBounds");
        },
        else => fatal("NotCallable"),
    }
}
